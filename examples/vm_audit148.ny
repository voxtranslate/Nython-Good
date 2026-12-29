# nython: python
# examples/vm_audit148.ny - round 92, agent D: the language and its OS layer in real life.
# Fourteen realistic programs (examples/apps/) are run as child processes on BOTH engines; each must exit 0,
# print "OK" last, print exactly what the recorded output says (CPython 3.12's for the Python-compatible
# ones, the interpreter's for the Nython-only two), and print the same on the interpreter and on the VM.
# Where a host python3 is present the Python-compatible apps are also run under it and compared live.
import os, re, shutil, subprocess, sys, time

passed = 0
failed = 0


def check(name, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("FAIL %s %s" % (name, detail))


NYTHON = sys.implementation.name == "nython"
HERE = os.path.dirname(os.path.abspath(__file__))
APPS = os.path.join(HERE, "apps")
WIN = sys.platform == "win32"
if not NYTHON:
    print("vm_audit148 drives Nython's two engines; nothing to do under CPython")
    print("Results: 0 passed, 0 failed")
    print("=== VM_AUDIT148 PASSED ===")
    sys.exit(0)
ENGINES = [("interp", []), ("vm", ["--vm"])]
HOST = None
if NYTHON:
    for cand in ("python3.12", "python3.13", "python3.11", "python3"):
        p = shutil.which(cand)
        if p:
            HOST = p
            break


def run(engine_args, argv, env_extra=None, timeout=240, exe=None):
    env = dict(os.environ)
    env.update(env_extra or {})
    cmd = [exe or sys.executable] + engine_args + argv
    t0 = time.time()
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, cwd=APPS, env=env)
    return r.returncode, r.stdout, r.stderr, time.time() - t0


def expected(name):
    with open(os.path.join(APPS, "expected", name + ".txt"), newline="") as f:
        return f.read().replace("\r\n", "\n")


# name, file, env, python-compatible (host python3 can run it), compare with the recorded output on Windows too
APPLIST = [
    ("http_api", "http_api.ny", {}, True, True),
    ("async_chat", "async_chat.ny", {}, True, True),
    ("ws_broadcast", "ws_broadcast.ny", {}, False, True),
    ("sqlite_inventory", "sqlite_inventory.ny", {}, True, True),
    ("log_analyzer", "log_analyzer.ny", {"LOG_LINES": "3000"}, True, True),
    ("file_organizer", "file_organizer.ny", {}, True, not WIN),
    ("cli_tool", "cli_tool.ny", {}, True, not WIN),
    ("mapreduce", "mapreduce.ny", {}, True, True),
    ("prodcons", "prodcons.ny", {}, True, True),
    ("nytorch_train", "nytorch_train.ny", {}, False, not WIN),
    ("adventure", "adventure.ny", {}, True, True),
    ("plugins_app", "plugins_app.ny", {}, True, True),
    ("config_pipeline", "config_pipeline.ny", {}, True, not WIN),
]

for name, fn, env, compat, compare in APPLIST:
    exp = expected(name)
    outs = {}
    for ename, eargs in ENGINES:
        try:
            rc, out, err, dt = run(eargs, [fn], env)
        except subprocess.TimeoutExpired:
            check("%s on %s: finished in time" % (name, ename), False)
            continue
        out = out.replace("\r\n", "\n")
        outs[ename] = out
        check("%s on %s: exit status 0" % (name, ename), rc == 0, "rc=%r stderr=%s" % (rc, err[-400:]))
        check("%s on %s: ends with OK" % (name, ename), out.rstrip().endswith("OK"), out[-300:])
        if compare:
            check("%s on %s: output is the recorded one" % (name, ename), out == exp,
                  "\n--- got\n%s\n--- want\n%s" % (out[:1500], exp[:1500]) if out != exp else "")
    if len(outs) == 2:
        check("%s: both engines print the same" % name, outs["interp"] == outs["vm"])
    if NYTHON and HOST and compat and compare:
        try:
            rc, out, err, dt = run([], [fn], env, exe=HOST)
            check("%s: host python3 prints the recorded output too" % name, rc == 0 and out.replace("\r\n", "\n") == exp,
                  "rc=%r" % rc)
        except subprocess.TimeoutExpired:
            check("%s: host python3 finished" % name, False)

# 14. the unittest suite, run the way a user does: nython -m unittest test_calc
exp = expected("test_calc")
for ename, eargs in ENGINES:
    rc, out, err, dt = run(eargs, ["-m", "unittest", "test_calc"] if NYTHON else ["-m", "unittest", "test_calc"])
    text = re.sub(r"in [0-9.]+s", "in Xs", err.replace("\r\n", "\n"))
    # the progress line may order tests differently only in how skips/expected failures are drawn: compare the tail
    check("test_calc on %s: exit status 0" % ename, rc == 0, "rc=%r %s" % (rc, text[-500:]))
    check("test_calc on %s: 18 tests, OK (skipped=1, expected failures=1)" % ename,
          "Ran 18 tests" in text and text.rstrip().endswith("OK (skipped=1, expected failures=1)"), text[-500:])
    check("test_calc on %s: the summary is CPython's" % ename, text.split("\n", 1)[1] == exp.split("\n", 1)[1], text)
    check("test_calc on %s: the progress line has 16 dots, x and s" % ename,
          sorted(text.split("\n")[0]) == sorted(exp.split("\n")[0]), text.split("\n")[0])
    rc, out, err, dt = run(eargs, ["-m", "unittest", "-v", "test_calc.EvaluateTests.test_table"])
    check("test_calc on %s: a single test by dotted name, verbose" % ename,
          rc == 0 and "test_table (test_calc.EvaluateTests.test_table)" in err and "ok" in err, err[-300:])

print("Results: %d passed, %d failed" % (passed, failed))
if failed:
    sys.exit(1)
print("=== VM_AUDIT148 PASSED ===")
