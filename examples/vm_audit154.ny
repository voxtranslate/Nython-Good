# nython: python
# examples/vm_audit154.ny - round 92, lead: nyx drives a real nyinit supervisor (service list/status/restart/stop/logs
# through `nython -m nyx` against a running daemon) and the services are really started and stopped.
import os, sys, json, time, subprocess, tempfile, shutil, signal

passed = 0
failed = 0


def check(name, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("FAIL %s %s" % (name, detail))


if not sys.platform.startswith("linux"):
    print("(nyinit control socket tests: Linux only, skipped)")
    print("Results: 0 passed, 0 failed")
    print("=== VM_AUDIT154 PASSED ===")
    raise SystemExit(0)

NY = os.environ.get("NY_BIN") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "build", "nython-cli")
ENG = ["--vm"] if sys.implementation.name and os.environ.get("NY_VM") == "1" else []
d = tempfile.mkdtemp(prefix="ny154_")
cfg = os.path.join(d, "svc.toml")
with open(cfg, "w") as f:
    f.write('''[service.sleeper]
command = ["sleep", "300"]
restart = "never"

[service.chatty]
command = ["sh", "-c", "echo hello-from-chatty; sleep 300"]
restart = "never"
''')
env = dict(os.environ, NYINIT_DIR=os.path.join(d, ".nyinit"))
import nyinit
CL = nyinit.Client(os.path.join(d, ".nyinit"))


def ny(*args, timeout=60):
    return subprocess.run([NY] + list(args), capture_output=True, text=True, timeout=timeout, cwd=d, env=env)


def nyx(directive):
    r = ny("-m", "nyx", "--yes", directive)
    return r.stdout + r.stderr


try:
    r = ny("-m", "nyinit", "daemon", cfg)
    check("daemon started", r.returncode == 0 and "supervisor started" in r.stdout, r.stdout + r.stderr)
    time.sleep(2.5)
    out = nyx("list services")
    check("nyx lists both services", "sleeper" in out and "chatty" in out, out[-300:])
    check("they are running", out.count('"state": "running"') >= 2 or out.count("running") >= 2, out[-400:])
    st = CL.call("list")
    pid = None
    if isinstance(st, list):
        for s in st:
            if s["name"] == "sleeper":
                pid = s["pid"]
    check("the sleeper has a real pid", isinstance(pid, int) and pid > 1, st)
    out = nyx("restart service sleeper")
    check("nyx restarts it", "sleeper" in out and "error" not in out.lower(), out[-300:])
    time.sleep(1.5)
    st2 = CL.call("list")
    pid2 = [s["pid"] for s in st2 if s["name"] == "sleeper"][0]
    check("the pid changed", pid2 != pid and pid2 > 1, (pid, pid2))
    try:
        os.kill(pid, 0)
        old_alive = True
    except OSError:
        old_alive = False
    check("the old process is gone", not old_alive)
    out = nyx("show logs of service chatty")
    check("nyx reads the log", "hello-from-chatty" in out, out[-300:])
    out = nyx("stop service sleeper")
    time.sleep(1.0)
    st3 = CL.call("list")
    check("stopped by nyx", [s["state"] for s in st3 if s["name"] == "sleeper"][0] != "running", st3)
    check("the other one still runs", [s["state"] for s in st3 if s["name"] == "chatty"][0] == "running", st3)
finally:
    ny("-m", "nyinit", "ctl", "shutdown")
    time.sleep(1.0)
    shutil.rmtree(d, ignore_errors=True)
print("Results: %d passed, %d failed" % (passed, failed))
if failed:
    print("=== VM_AUDIT154 FAILED ===")
else:
    print("=== VM_AUDIT154 PASSED ===")
