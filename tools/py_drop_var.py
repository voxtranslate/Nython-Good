#!/usr/bin/env python3
# Round 88, part O: Python-language library modules (`# nython: python` in
# the leading comment block) are checked by CPython 3.12's front end now
# (include/NyPyFront.hpp), which rejects Nython's `var x = ...` declaration.
# In such a file `var` adds nothing - Python's binding rule (round 85)
# already makes a name a function binds its local - so the declaration
# becomes the plain assignment:
#
#     python3 tools/py_drop_var.py            # list what would change
#     python3 tools/py_drop_var.py --write    # rewrite the files
#     python3 tools/py_drop_var.py --check    # fail when one is left (a sweep row)
#
# Only `var` that starts a statement line (followed by a name or a target
# in parentheses/brackets) is touched; .ny files that are not marked
# `# nython: python` keep theirs. With python3.12 on the PATH each rewritten
# file is compiled by it (it must be accepted).
import os
import re
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
VAR = re.compile(r"^(\s*)var\s+(?=[A-Za-z_(\[])")


def python_marked(code):
    for line in code.split("\n"):
        s = line.strip()
        if not s:
            continue
        if not s.startswith("#"):
            return False
        m = re.search(r"nython:\s*([A-Za-z_-]+)", s)
        if m and m.group(1) == "python":
            return True
    return False


def rewrite(code):
    out, n = [], 0
    in_triple = None
    for line in code.split("\n"):
        if in_triple is None:
            m = VAR.match(line)
            if m:
                line = m.group(1) + line[m.end():]
                n += 1
        # (a `var` line inside a triple-quoted string is text: track them)
        for q in ('"""', "'''"):
            c = line.count(q)
            if in_triple is None and c % 2 == 1:
                in_triple = q
            elif in_triple == q and c % 2 == 1:
                in_triple = None
        out.append(line)
    return "\n".join(out), n


def main():
    write = "--write" in sys.argv
    check = "--check" in sys.argv
    py312 = shutil.which("python3.12")
    left = []
    total = 0
    for d, dirs, files in os.walk(os.path.join(ROOT, "lib")):
        for f in sorted(files):
            if not (f.endswith(".ny") or f.endswith(".py")):
                continue
            p = os.path.join(d, f)
            try:
                code = open(p, encoding="utf-8").read()
            except (OSError, UnicodeDecodeError):
                continue
            if not (f.endswith(".py") or python_marked(code)):
                continue
            new, n = rewrite(code)
            if not n:
                continue
            total += n
            rel = os.path.relpath(p, ROOT)
            left.append((rel, n))
            if write:
                open(p, "w", encoding="utf-8").write(new)
                if py312:
                    r = subprocess.run([py312, "-c", "import sys; compile(open(sys.argv[1]).read(), sys.argv[1], 'exec')", p],
                                       capture_output=True, text=True)
                    if r.returncode:
                        print("python3.12 rejects", rel, r.stderr.strip().splitlines()[-1])
    for rel, n in left:
        print(f"{rel}: {n} var declaration(s)" + (" rewritten" if write else ""))
    print(f"{len(left)} files, {total} declarations")
    if check and left and not write:
        sys.exit(1)


if __name__ == "__main__":
    main()
