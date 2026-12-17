#!/usr/bin/env python3
# Round 88, part O: every Python-language file of the installation's
# library (lib/: `.py`, and `.ny` marked `# nython: python` in its leading
# comment block) passes CPython 3.12's front end - checked through
# `nython --explain-syntax --json`, which runs the front end on each file
# whatever its directory. The engines trust these files (src/Lexer.cpp,
# NY_PYFRONT: they skip the front end's pass for the installation's own
# library, which this check - a row of tools/sweep.py - proves needless):
#
#     python3 tools/pyfront_libcheck.py [--bin build/nython-cli]
#
# Status 1, with each file's errors, when one does not pass.
import json
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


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


def files():
    out = []
    for d, dirs, names in os.walk(os.path.join(ROOT, "lib")):
        dirs[:] = sorted(x for x in dirs if x not in ("__pycache__", "site-packages"))
        for f in sorted(names):
            if not (f.endswith(".py") or f.endswith(".ny")):
                continue
            p = os.path.join(d, f)
            if f.endswith(".py"):
                out.append(p)
                continue
            try:
                with open(p, encoding="utf-8") as fh:
                    if python_marked(fh.read()):
                        out.append(p)
            except (OSError, UnicodeDecodeError):
                pass
    return out


def main():
    binary = os.path.join(ROOT, "build", "nython-cli")
    if "--bin" in sys.argv:
        binary = sys.argv[sys.argv.index("--bin") + 1]
    fs = files()
    bad = []
    seen = 0
    for i in range(0, len(fs), 40):
        chunk = fs[i:i + 40]
        r = subprocess.run([binary, "--explain-syntax", "--json"] + chunk, capture_output=True, text=True, cwd=ROOT)
        for line in r.stdout.splitlines():
            try:
                j = json.loads(line)
            except ValueError:
                continue
            seen += 1
            if j.get("language") != "python":
                bad.append((j["file"], "not read as Python-language source"))
            for e in j.get("errors", []):
                bad.append((j["file"], "%s:%s: %s: %s" % (e.get("lineno"), e.get("offset"), e.get("type"), e.get("msg"))))
    if seen != len(fs):
        bad.append(("(nython)", "%d of %d files reported" % (seen, len(fs))))
    for f, m in bad:
        print(os.path.relpath(f, ROOT) + ": " + m)
    print("pyfront_libcheck: %d Python-language library files, %d not passing CPython 3.12's front end"
          % (len(fs), len(set(f for f, m in bad))))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
