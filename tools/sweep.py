#!/usr/bin/env python3
"""sweep.py - run every test file on both engines and compare to a baseline.

    python3 tools/sweep.py                          # this build, both engines
    python3 tools/sweep.py --base /tmp/obuild/nython_orig

A run fails when it exits non-zero, times out, or prints "N failed" with N > 0,
"FAILED" or a "FAIL " line - the exit code alone hides most test failures
(HANDOFF.md §2). With --base, the same files are run on the baseline binary
and only the DIFFERENCE is reported: files that pass there and fail here
(regressions) and the reverse (fixes). Comparing sets, not counts, keeps a
fix from masking a new failure.
"""
import glob
import os
import re
import shutil
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FAIL_RE = re.compile(r"(?<![\w-])([1-9]\d*) failed|FAILED|^FAIL |\bFAIL \[", re.M)


def files():
    out = sorted(glob.glob(os.path.join(REPO, "examples", "test_*.ny")))
    # The older *_test.ny suites (stdlib_test, stdlib_v2_test, the v3..v14
    # feature suites, ...) sat outside the sweep and rotted unseen; they are
    # swept like every other suite.
    out += sorted(glob.glob(os.path.join(REPO, "examples", "*_test.ny")))
    out += sorted(glob.glob(os.path.join(REPO, "examples", "vm_audit*.ny")))
    out += sorted(glob.glob(os.path.join(REPO, "examples", "gui_tests", "test_*.ny")))
    return out


def run_one(binary, path, vm, timeout):
    cmd = [binary] + (["--vm"] if vm else []) + [path]
    env = dict(os.environ, NY_STUB_AUTOQUIT="40")
    try:
        p = subprocess.run(cmd, cwd=REPO, capture_output=True, text=True, errors="replace",
                           timeout=timeout, env=env, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        return "timeout", ""
    text = p.stdout + p.stderr
    if FAIL_RE.search(text):
        return "fail", text
    if p.returncode != 0:
        return "exit%d" % p.returncode, text
    return "ok", text


def sweep(binary, timeout, jobs):
    # A file's two engines run one after the other: many suites write fixed
    # paths under /tmp, and running both engines of one file at once made
    # them read each other's files (a different suite failed each sweep).
    # Files still run in parallel.
    def both(f):
        return [((f, vm), run_one(binary, f, vm, timeout)) for vm in (False, True)]
    with ThreadPoolExecutor(max_workers=jobs) as ex:
        res = [r for pair in ex.map(both, files()) for r in pair]
    return {(os.path.relpath(f, REPO), "vm" if vm else "interp"): r for (f, vm), r in res}


def main(argv):
    base = None
    binary = os.path.join(REPO, "build", "nython-cli")
    timeout = 180
    jobs = 4
    verbose = False
    i = 0
    while i < len(argv):
        if argv[i] == "--base":
            base = argv[i + 1]
            i += 1
        elif argv[i] == "--bin":
            binary = argv[i + 1]
            i += 1
        elif argv[i] == "--timeout":
            timeout = int(argv[i + 1])
            i += 1
        elif argv[i] == "-j":
            jobs = int(argv[i + 1])
            i += 1
        elif argv[i] == "-v":
            verbose = True
        i += 1
    # The Windows build is defined by nython.cbp's unit list: a source file
    # it does not list links on Linux and fails only in Code::Blocks.
    cbp = subprocess.run([sys.executable, os.path.join(REPO, "tools", "cbp.py"), "check"],
                         capture_output=True, text=True)
    cur = sweep(binary, timeout, jobs)
    cur[("nython.cbp", "units")] = ("ok" if cbp.returncode == 0 else "fail", cbp.stdout)
    # round 85: no name CPython's modules have that Nython had may disappear
    # (tools/api_diff.py --check against tools/api_baseline.json; skipped
    # without python3, or for a binary of another platform than the baseline's)
    baseline = os.path.join(REPO, "tools", "api_baseline.json")
    if shutil.which("python3") and os.path.exists(baseline):
        api = subprocess.run([shutil.which("python3"), os.path.join(REPO, "tools", "api_diff.py"), "--check", baseline,
                              "--bin", binary, "-j", str(jobs)], capture_output=True, text=True, errors="replace")
        cur[("tools/api_baseline.json", "api")] = ("ok" if api.returncode == 0 else "fail", api.stdout + api.stderr)
    # round 91: nytorch's PyTorch API coverage may not shrink
    # (tools/nytorch_api_diff.py --check against tools/nytorch_api_baseline.json)
    nb = os.path.join(REPO, "tools", "nytorch_api_baseline.json")
    if shutil.which("python3") and os.path.exists(nb):
        nyt = subprocess.run([shutil.which("python3"), os.path.join(REPO, "tools", "nytorch_api_diff.py"), "--check", nb,
                              "--bin", binary], capture_output=True, text=True, errors="replace")
        cur[("tools/nytorch_api_baseline.json", "api")] = ("ok" if nyt.returncode == 0 else "fail", nyt.stdout + nyt.stderr)
    # round 91: lib/psutil.ny keeps psutil's public names and the values that
    # do not depend on the machine (tools/psutil_diff.py; skipped when the host
    # python3 has no psutil; not for the Windows build: the layer is Linux's)
    if "win" not in os.path.basename(binary).lower() and shutil.which("python3") and subprocess.run([shutil.which("python3"), "-c", "import psutil"], capture_output=True).returncode == 0:
        pd = subprocess.run([shutil.which("python3"), os.path.join(REPO, "tools", "psutil_diff.py"), "--bin", binary],
                            capture_output=True, text=True, errors="replace")
        cur[("tools/psutil_diff.py", "api")] = ("ok" if pd.returncode == 0 else "fail", pd.stdout + pd.stderr)
    # round 88: the engines trust the installation's Python-language library
    # files to pass CPython 3.12's front end (src/Lexer.cpp, NY_PYFRONT):
    # each must (tools/pyfront_libcheck.py), and none may use Nython's `var`
    # (tools/py_drop_var.py --check)
    lc = subprocess.run([sys.executable, os.path.join(REPO, "tools", "pyfront_libcheck.py"), "--bin", binary],
                        capture_output=True, text=True, errors="replace")
    cur[("lib/ (Python-language)", "pyfront")] = ("ok" if lc.returncode == 0 else "fail", lc.stdout + lc.stderr)
    dv = subprocess.run([sys.executable, os.path.join(REPO, "tools", "py_drop_var.py"), "--check"],
                        capture_output=True, text=True, errors="replace")
    cur[("lib/ (Python-language)", "var")] = ("ok" if dv.returncode == 0 else "fail", dv.stdout + dv.stderr)
    bad = sorted(k for k, v in cur.items() if v[0] != "ok")
    print("%d runs, %d not ok" % (len(cur), len(bad)))
    for k in bad:
        print("  %-55s %-6s %s" % (k[0], k[1], cur[k][0]))
        if verbose:
            tail = "\n".join(cur[k][1].strip().split("\n")[-6:])
            print("      " + tail.replace("\n", "\n      "))
    if base:
        old = sweep(base, timeout, jobs)
        reg = sorted(k for k in cur if cur[k][0] != "ok" and old.get(k, ("ok",))[0] == "ok")
        fix = sorted(k for k in cur if cur[k][0] == "ok" and old.get(k, ("ok",))[0] != "ok")
        print("\nregressions (ok on base, not ok now): %d" % len(reg))
        for k in reg:
            print("  %-55s %-6s %s" % (k[0], k[1], cur[k][0]))
            tail = "\n".join(cur[k][1].strip().split("\n")[-6:])
            print("      " + tail.replace("\n", "\n      "))
        print("fixed (not ok on base, ok now): %d" % len(fix))
        for k in fix:
            print("  %-55s %-6s was %s" % (k[0], k[1], old[k][0]))
        return 1 if reg else 0
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
