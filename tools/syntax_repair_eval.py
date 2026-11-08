#!/usr/bin/env python3
# Round 88, part O: how often the least-cost repair engine's first-ranked
# repair (nython --explain-syntax; include/NyPyFront.hpp repair()) restores
# a program, measured as Diekmann & Tratt measure CPCT+: valid programs are
# mutated by one token - one deleted, or one inserted - and a mutant counts
# when CPython 3.12 rejects it. A repair is right when the token list of the
# repaired text is the original's (names, numbers and strings compared by
# kind: the engine inserts placeholders for those).
#
#     python3 tools/syntax_repair_eval.py                  # 600 mutants of the host's Lib
#     python3 tools/syntax_repair_eval.py -n 2000 --seed 7 --files 'lib/**/*.py'
#     python3 tools/syntax_repair_eval.py --bin build/nython-cli --kind delete -v
#
# It prints, per kind of mutation: mutants, first-ranked right, any reported
# repair right, no repair, the median and largest time per file.
import argparse
import glob
import io
import json
import os
import random
import subprocess
import sys
import sysconfig
import tempfile
import tokenize
import warnings

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SKIP = {tokenize.NL, tokenize.COMMENT, tokenize.ENCODING, tokenize.ENDMARKER}
LOOSE = {tokenize.NAME, tokenize.NUMBER, tokenize.STRING}
KEYWORDS = {"False", "None", "True", "and", "as", "assert", "async", "await", "break", "class", "continue", "def",
            "del", "elif", "else", "except", "finally", "for", "from", "global", "if", "import", "in", "is",
            "lambda", "nonlocal", "not", "or", "pass", "raise", "return", "try", "while", "with", "yield"}
INSERTS = [":", ",", "(", ")", "[", "]", "{", "}", "=", ".", "+", "*", "if", "in", "for", "not", "def", "return",
           "x", "1", "'s'", "else", "import", "lambda", "->", "**", ";", "@"]


def toks(text):
    out = []
    try:
        for t in tokenize.generate_tokens(io.StringIO(text).readline):
            if t.type in SKIP or t.type in (tokenize.FSTRING_MIDDLE,):
                continue
            kind = t.type
            if kind == tokenize.NAME and t.string in KEYWORDS:
                out.append(("KW", t.string))
            elif kind in LOOSE:
                out.append((kind, ""))
            elif kind in (tokenize.INDENT, tokenize.DEDENT, tokenize.NEWLINE):
                out.append((kind, ""))
            else:
                out.append((kind, t.string))
    except (tokenize.TokenError, SyntaxError, IndentationError):
        return None
    return out


def rejected(text, fn):
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        try:
            compile(text, fn, "exec", dont_inherit=True)
        except SyntaxError:
            return True
        except Exception:
            return False
    return False


def apply(text, edits):
    lines = text.split("\n")
    # (positions are characters; edits at one place apply in order)
    order = sorted(range(len(edits)), key=lambda i: (edits[i]["line"], edits[i]["col"], i), reverse=True)
    for i in order:
        e = edits[i]
        ln = e["line"] - 1
        if ln < 0 or ln >= len(lines):
            return None
        l = lines[ln]
        c = e["col"]
        if e["kind"] == "insert":
            lines[ln] = l[:c] + e["text"] + l[c:]
        else:
            if l[c:c + len(e["text"])] != e["text"]:
                return None
            lines[ln] = l[:c] + l[c + len(e["text"]):]
    return "\n".join(lines)


def mutants(path, rnd, per_file, kind):
    try:
        text = open(path, encoding="utf-8").read()
    except (OSError, UnicodeDecodeError):
        return []
    if rejected(text, path) or len(text) > 400000:
        return []
    good = toks(text)
    if good is None:
        return []
    cands = []
    try:
        for t in tokenize.generate_tokens(io.StringIO(text).readline):
            if t.type in (tokenize.OP, tokenize.NAME, tokenize.NUMBER, tokenize.STRING) and t.start[0] == t.end[0]:
                cands.append(t)
    except (tokenize.TokenError, SyntaxError):
        return []
    if not cands:
        return []
    lines = text.split("\n")
    out = []
    tries = 0
    while len(out) < per_file and tries < per_file * 20:
        tries += 1
        t = rnd.choice(cands)
        ln, c0 = t.start[0] - 1, t.start[1]
        l = lines[ln]
        k = kind if kind != "both" else rnd.choice(["delete", "insert"])
        if k == "delete":
            nl = l[:c0] + l[t.end[1]:]
            desc = "delete %r at %d:%d" % (t.string, ln + 1, c0)
        else:
            x = rnd.choice(INSERTS)
            nl = l[:c0] + x + " " + l[c0:]
            desc = "insert %r at %d:%d" % (x, ln + 1, c0)
        m = "\n".join(lines[:ln] + [nl] + lines[ln + 1:])
        if rejected(m, path):
            out.append((k, desc, m))
    return [(path, k, d, m, good) for k, d, m in out]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=os.path.join(ROOT, "build", "nython-cli"))
    ap.add_argument("--args", default="--explain-syntax --json")
    ap.add_argument("--files", default=None, help="a glob of valid Python files (default: the host's Lib)")
    ap.add_argument("-n", type=int, default=600, help="mutants")
    ap.add_argument("--per-file", type=int, default=3)
    ap.add_argument("--seed", type=int, default=88)
    ap.add_argument("--kind", default="both", choices=["delete", "insert", "both"])
    ap.add_argument("-v", action="store_true")
    a = ap.parse_args()
    rnd = random.Random(a.seed)
    if a.files:
        files = sorted(glob.glob(a.files, recursive=True))
    else:
        lib = sysconfig.get_paths()["stdlib"]
        files = sorted(glob.glob(os.path.join(lib, "*.py")) + glob.glob(os.path.join(lib, "*", "*.py")))
        files = [f for f in files if "/test" not in f and "lib2to3" not in f and "site-packages" not in f]
    rnd.shuffle(files)
    muts = []
    for f in files:
        if len(muts) >= a.n:
            break
        muts += mutants(f, rnd, a.per_file, a.kind)
    muts = muts[:a.n]
    tmp = tempfile.mkdtemp(prefix="nyrep")
    paths = []
    for i, (src, k, d, m, good) in enumerate(muts):
        p = os.path.join(tmp, "m%05d.py" % i)
        open(p, "w", encoding="utf-8").write(m)
        paths.append(p)
    results = {}
    for i in range(0, len(paths), 50):
        chunk = paths[i:i + 50]
        r = subprocess.run([a.bin] + a.args.split() + chunk, capture_output=True, text=True)
        for line in r.stdout.splitlines():
            try:
                j = json.loads(line)
            except ValueError:
                continue
            results[j["file"]] = j
    stats = {}
    times = []
    for p, (src, k, d, m, good) in zip(paths, muts):
        st = stats.setdefault(k, [0, 0, 0, 0])
        st[0] += 1
        j = results.get(p)
        if j is None or not j["errors"]:
            st[3] += 1
            continue
        if "ms" in j:
            times.append(j["ms"])
        reps = j["errors"][0]["repairs"]
        if not reps:
            st[3] += 1
            if a.v:
                print("no repair:", d, os.path.relpath(src), j["errors"][0]["msg"])
            continue
        right = [toks(apply(m, r["edits"]) or "") == good for r in reps]
        if right[0]:
            st[1] += 1
        if any(right):
            st[2] += 1
        if a.v and not right[0]:
            print("first wrong:", d, os.path.relpath(src), "->", reps[0]["describe"],
                  "(right: %s)" % ", ".join(r["describe"] for r, ok in zip(reps, right) if ok) if any(right) else "")
    total = [0, 0, 0, 0]
    print("%-8s %8s %14s %14s %10s" % ("mutation", "mutants", "first right", "any right", "no repair"))
    for k in sorted(stats):
        st = stats[k]
        total = [x + y for x, y in zip(total, st)]
        print("%-8s %8d %8d %4.1f%% %8d %4.1f%% %10d" % (k, st[0], st[1], 100.0 * st[1] / max(st[0], 1), st[2],
                                                      100.0 * st[2] / max(st[0], 1), st[3]))
    print("%-8s %8d %8d %4.1f%% %8d %4.1f%% %10d" % ("all", total[0], total[1], 100.0 * total[1] / max(total[0], 1),
                                                  total[2], 100.0 * total[2] / max(total[0], 1), total[3]))
    if times:   # (the harness reports them; nython --explain-syntax does not)
        times.sort()
        print("time per file: median %.1f ms, 95th %.1f ms, largest %.1f ms" %
              (times[len(times) // 2], times[int(len(times) * 0.95)], times[-1]))


if __name__ == "__main__":
    main()
