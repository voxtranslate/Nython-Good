# nython: python
# examples/vm_audit140.ny - round 92, part A: nyinit's supervisor core.  Real child processes: configuration
# parsing and errors, start/stop with SIGKILL escalation, the restart policy (backoff numbers, the window,
# jitter, the stable reset), dependency order (start and reverse stop), requires/after, oneshot gating,
# health-gated readiness (tcp, http, command), a hung health check, unhealthy restarts, process-group kills
# with grandchildren, log rotation, nice/ionice, and "nothing left behind", checked with psutil.
import os
import sys
import json
import time
import socket
import shutil
import tempfile
import subprocess

passed = 0
failed = 0


def check(name, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("FAIL %s %s" % (name, detail))


if sys.platform == "win32":
    print("Results: 0 passed, 0 failed (POSIX-only)")
    print("=== VM_AUDIT140 PASSED ===")
    sys.exit(0)

import psutil
import nyinit
from nyinit import config as ncfg
from nyinit.logs import RotatingLog, LineSplitter, tail_lines
from nyinit.service import group_members, live_members

TMP = tempfile.mkdtemp(prefix="vm140_")
_n = [0]
SEEN = []          # every service pid started, to prove nothing is left at the end


def gone(pid):
    try:
        return psutil.Process(pid).status() == psutil.STATUS_ZOMBIE
    except psutil.NoSuchProcess:
        return True


ALL = []


def _cleanup():
    # a test that dies half way must not leave services behind
    for s in ALL:
        try:
            s.shutdown(timeout=5)
        except Exception:
            pass


import atexit
atexit.register(_cleanup)


def mk(services, tag=None, subreaper=False, **settings):
    _n[0] += 1
    rt = os.path.join(TMP, "rt%d" % _n[0])
    sup = nyinit.Supervisor({"supervisor": settings, "service": services}, runtime_dir=rt,
                            rng=__import__("random").Random(7), subreaper=subreaper)
    sup.dir = rt
    ALL.append(sup)
    return sup


def note_pids(sup):
    for s in sup.services.values():
        if s.pid:
            SEEN.append(s.pid)


def fin(sup):
    note_pids(sup)
    sup.shutdown()


def err(fn, *a):
    try:
        fn(*a)
    except Exception as e:
        return type(e).__name__ + ": " + str(e)
    return None


SLEEP = ["sleep", "30"]

# ── configuration ───────────────────────────────────────────────────────────
toml = """
[supervisor]
runtime_dir = "rt"
[supervisor.vars]
PORT = "8123"

[service.db]
command = ["sleep", "30"]
stop_signal = "SIGINT"
stop_timeout = 2
limits = { memory = "64M", cpu_percent = 25, nice = 3, ionice = "be:5" }

[service.web]
command = "python3 -m http.server ${PORT} --bind 127.0.0.1"
env = { A = "1", B = "x${PORT}" }
requires = ["db"]
after = ["migrate"]
restart = "on-failure"
[service.web.health]
type = "http"
port = 8123
path = "/"
interval = 0.5

[service.migrate]
type = "oneshot"
command = ["true"]
after = ["db"]
log = { max_bytes = "2k", backups = 1, merge_stderr = false }
"""
cfg = ncfg.parse(toml, "toml", os.path.join(TMP, "x.toml"))
check("toml: three services", sorted(cfg.services) == ["db", "migrate", "web"])
check("toml: start order, dependencies first", cfg.order() == ["db", "migrate", "web"], cfg.order())
check("toml: string command is split without a shell", cfg.services["web"].command == ["python3", "-m", "http.server", "8123", "--bind", "127.0.0.1"])
check("toml: ${VAR} in env", cfg.services["web"].env == {"A": "1", "B": "x8123"})
check("toml: signal names", cfg.services["db"].stop_signal == 2)
check("toml: size strings", cfg.services["db"].limits["memory"] == 64 << 20 and cfg.services["migrate"].log["max_bytes"] == 2048)
check("toml: ionice parsed", cfg.services["db"].limits["ionice"] == [2, 5])
check("toml: health defaults", cfg.services["web"].health["retries"] == 3 and cfg.services["web"].health["expect_status"] == [200])
check("toml: runtime dir beside the file", cfg.runtime_dir() == os.path.join(TMP, "rt"))
as_json = json.dumps({"service": {"a": {"command": ["true"]}, "b": {"command": ["true"], "after": ["a"], "restart": "always"}}})
jc = ncfg.parse(as_json, "json")
check("json: same model", jc.order() == ["a", "b"] and jc.services["b"].restart == "always")
check("from_dict", ncfg.from_dict({"service": {"a": {"command": "echo hi"}}}).services["a"].command == ["echo", "hi"])
for label, d, frag in [
        ("unknown key", {"service": {"a": {"command": ["x"], "comand": 1}}}, "unknown key 'comand'"),
        ("no command", {"service": {"a": {}}}, "command is required"),
        ("cycle", {"service": {"a": {"command": ["x"], "after": ["b"]}, "b": {"command": ["x"], "requires": ["a"]}}}, "dependency cycle"),
        ("missing dep", {"service": {"a": {"command": ["x"], "requires": ["nope"]}}}, "'nope', which is not defined"),
        ("bad restart", {"service": {"a": {"command": ["x"], "restart": "sometimes"}}}, "restart is one of"),
        ("bad signal", {"service": {"a": {"command": ["x"], "stop_signal": "BOGUS"}}}, "unknown signal"),
        ("bad size", {"service": {"a": {"command": ["x"], "limits": {"memory": "lots"}}}}, "not a size"),
        ("bad name", {"service": {"a b": {"command": ["x"]}}}, "service name"),
        ("undefined var", {"service": {"a": {"command": ["${NOPE_NOT_SET}"]}}}, "NOPE_NOT_SET"),
        ("shell needs string", {"service": {"a": {"command": ["x"], "shell": True}}}, "one string"),
        ("health needs port", {"service": {"a": {"command": ["x"], "health": {"type": "tcp"}}}}, "needs port"),
        ("self dependency", {"service": {"a": {"command": ["x"], "after": ["a"]}}}, "depends on itself"),
        ("top-level typo", {"servise": {}}, "unknown top-level key")]:
    m = err(ncfg.from_dict, d)
    check("error: " + label, m is not None and m.startswith("ConfigError") and frag in m, m)
check("error: toml syntax", "ConfigError" in (err(ncfg.parse, "a = = 1", "toml") or ""))
check("parse_size", ncfg.parse_size("1.5G") == 3 << 29 and ncfg.parse_size("64KiB") == 65536 and ncfg.parse_size(7) == 7)

# ── RotatingLog (exact split) and tailing ───────────────────────────────────
ld = os.path.join(TMP, "rl")
rl = RotatingLog(os.path.join(ld, "a.log"), max_bytes=100, backups=2)
rl.write(b"x" * 250)
sizes = {os.path.basename(p): os.path.getsize(p) for p in rl.files()}
check("rotating log: split at the limit", sizes == {"a.log.2": 100, "a.log.1": 100, "a.log": 50}, sizes)
rl.write("y" * 120)
check("rotating log: backups capped", sorted(os.listdir(ld)) == ["a.log", "a.log.1", "a.log.2"] and rl.rotations == 3, sorted(os.listdir(ld)))
check("rotating log: no file over max", all(os.path.getsize(p) <= 100 for p in rl.files()))
rl0 = RotatingLog(os.path.join(ld, "b.log"), max_bytes=10, backups=0)
rl0.write(b"0123456789abc")
check("rotating log: no backups keeps the newest", open(os.path.join(ld, "b.log"), "rb").read() == b"abc" and os.listdir(ld).count("b.log.1") == 0)
sp = LineSplitter()
check("line splitter", sp.feed(b"ab\ncd") == ["ab"] and sp.feed(b"e\nf\n") == ["cde", "f"] and sp.flush() == [])
open(os.path.join(ld, "t.log"), "w").write("1\n2\n3\n4\n")
check("tail_lines", tail_lines([os.path.join(ld, "t.log")], 2) == ["3", "4"])

# ── start, ready, stop; escalation to SIGKILL ───────────────────────────────
sup = mk({"s": {"command": SLEEP}})
sup.start()
check("start: ready", sup.wait_ready("s", 10) and sup.status("s")["state"] == "running")
pid = sup.status("s")["pid"]
check("start: a live process of our own", pid and psutil.Process(pid).is_running() and psutil.Process(pid).ppid() == os.getpid())
check("start: a process group of its own", os.getpgid(pid) == pid)
check("start: NYINIT_SERVICE in its environment", psutil.Process(pid).environ().get("NYINIT_SERVICE") == "s")
sup.stop("s", wait=True, timeout=10)
st = sup.status("s")
check("stop: stopped, no pid", st["state"] == "stopped" and st["pid"] is None and gone(pid))
check("stop: a clean stop is not a failure", st["failures"] == 0 and st["last_exit"] == -15, st["last_exit"])
SEEN.append(pid)
fin(sup)

stubborn = "trap '' TERM; while :; do sleep 0.1; done"
sup = mk({"s": {"command": ["sh", "-c", stubborn], "stop_timeout": 0.6}})
sup.start()
sup.wait_ready("s", 10)
pid = sup.status("s")["pid"]
t0 = time.monotonic()
sup.stop("s", wait=True, timeout=10)
dt = time.monotonic() - t0
check("escalation: SIGKILL after stop_timeout", sup.status("s")["last_exit"] == -9 and 0.5 <= dt < 5.0, "%s %.2f" % (sup.status("s")["last_exit"], dt))
check("escalation: the process is gone", gone(pid))
SEEN.append(pid)
fin(sup)

# a service that handles its stop signal and exits 0 on SIGINT
sup = mk({"s": {"command": ["sh", "-c", "trap 'exit 0' INT; while :; do sleep 0.1; done"], "stop_signal": "INT"}})
sup.start()
sup.wait_ready("s", 10)
sup.stop("s", wait=True, timeout=10)
check("stop_signal: the configured signal is sent", sup.status("s")["last_exit"] == 0 and sup.status("s")["state"] == "stopped")
fin(sup)

# a service that cannot be started
sup = mk({"s": {"command": ["/nonexistent/xyz"], "restart": "never"}})
sup.start()
sup.wait_for(lambda: sup.status("s")["state"] == "failed", 10)
st = sup.status("s")
check("bad command: failed with a reason", st["state"] == "failed" and "cannot start" in st["last_error"] and st["last_exit"] == 127, st["last_error"])
fin(sup)
sup = mk({"s": {"command": ["sleep", "1"], "cwd": "/nonexistent_dir_vm140"}})
sup.start()
sup.wait_for(lambda: sup.status("s")["state"] == "failed", 10)
check("bad cwd: failed", sup.status("s")["state"] == "failed" and "cannot start" in sup.status("s")["last_error"])
fin(sup)

# ── restart policy ──────────────────────────────────────────────────────────
sup = mk({"c": {"command": ["sh", "-c", "exit 3"], "restart": "on-failure", "restart_delay": 0.05,
                "backoff_factor": 2.0, "jitter": 0, "max_restarts": 4, "restart_window": 60}})
sup.start()
sup.wait_for(lambda: sup.status("c")["state"] == "failed", 20)
st = sup.status("c")
check("backoff: delays double", st["backoffs"] == [0.05, 0.1, 0.2, 0.4], st["backoffs"])
check("backoff: counts", st["restarts"] == 4 and st["spawns"] == 5, "%s %s" % (st["restarts"], st["spawns"]))
check("backoff: gives up with a reason", st["state"] == "failed" and "restart limit reached (4 restarts" in st["last_error"] and st["last_exit"] == 3, st["last_error"])
check("backoff: the failure count", st["failures"] == 5)
sup.start("c")
check("start after giving up: a clean slate", sup.status("c")["failures"] == 0 and sup.wait_for(lambda: sup.status("c")["spawns"] >= 6, 10))
fin(sup)

sup = mk({"c": {"command": ["sh", "-c", "exit 1"], "restart": "on-failure", "restart_delay": 0.1,
                "backoff_factor": 10, "max_delay": 0.3, "jitter": 0, "max_restarts": 3}})
sup.start()
sup.wait_for(lambda: sup.status("c")["state"] == "failed", 20)
check("backoff: max_delay caps", sup.status("c")["backoffs"] == [0.1, 0.3, 0.3], sup.status("c")["backoffs"])
fin(sup)

import random
def jitter_run(seed):
    s = nyinit.Supervisor({"service": {"c": {"command": ["sh", "-c", "exit 1"], "restart": "on-failure", "restart_delay": 0.1,
                                            "backoff_factor": 1.0, "jitter": 0.5, "max_restarts": 4}}},
                          runtime_dir=os.path.join(TMP, "j%d" % seed), rng=random.Random(seed))
    s.start()
    s.wait_for(lambda: s.status("c")["state"] == "failed", 20)
    b = s.status("c")["backoffs"]
    s.shutdown()
    return b
b1, b2, b3 = jitter_run(1), jitter_run(1), jitter_run(2)
check("jitter: inside the band", len(b1) == 4 and all(0.05 <= x <= 0.15 for x in b1), b1)
check("jitter: spread, not constant", len(set(b1)) > 1, b1)
check("jitter: reproducible with a seeded generator", b1 == b2 and b1 != b3, "%s %s" % (b1, b3))

sup = mk({"c": {"command": ["sh", "-c", "sleep 0.4; exit 1"], "restart": "on-failure", "restart_delay": 0.05,
                "backoff_factor": 4.0, "jitter": 0, "stable_after": 0.3, "max_restarts": 3}})
sup.start()
sup.wait_for(lambda: sup.status("c")["state"] == "failed", 30)
check("stable_after: a run that lasted resets the backoff", sup.status("c")["backoffs"] == [0.05, 0.05, 0.05], sup.status("c")["backoffs"])
fin(sup)

sup = mk({"n": {"command": ["sh", "-c", "exit 0"], "restart": "never"}, "f": {"command": ["sh", "-c", "exit 2"], "restart": "never"},
          "o": {"command": ["sh", "-c", "exit 4"], "restart": "on-failure", "success_codes": [4]},
          "a": {"command": ["sh", "-c", "exit 0"], "restart": "always", "restart_delay": 0.05, "jitter": 0, "max_restarts": 0}})
sup.start()
sup.wait_for(lambda: sup.status("a")["restarts"] >= 3 and sup.status("f")["state"] == "failed" and sup.status("n")["state"] == "exited", 20)
check("policy never: exit 0 is exited", sup.status("n")["state"] == "exited" and sup.status("n")["restarts"] == 0)
check("policy never: exit 2 is failed", sup.status("f")["state"] == "failed" and sup.status("f")["last_exit"] == 2)
check("success_codes: 4 is a success", sup.status("o")["state"] == "exited" and sup.status("o")["restarts"] == 0)
check("policy always: restarts on success too", sup.status("a")["restarts"] >= 3)
sup.stop("a", wait=True)
check("policy always: a user stop stays stopped", sup.status("a")["state"] == "stopped" and sup.wait_for(lambda: False, 0.4) is False and sup.status("a")["state"] == "stopped")
fin(sup)

# ── dependencies: order of start and of stop ────────────────────────────────
trace = os.path.join(TMP, "order.txt")
def tracer(n):
    return ["sh", "-c", "echo start-%s >> %s; trap 'echo stop-%s >> %s; exit 0' TERM; while :; do sleep 0.05; done" % (n, trace, n, trace)]
sup = mk({"c": {"command": tracer("c"), "requires": ["b"]}, "b": {"command": tracer("b"), "after": ["a"], "ready_delay": 0.3},
          "a": {"command": tracer("a"), "ready_delay": 0.3}})
sup.start()
check("order: ready", sup.wait_ready("c", 20))
lines = open(trace).read().split()
check("order: dependencies start first", lines == ["start-a", "start-b", "start-c"], lines)
sup.stop(wait=True, timeout=20)
lines = open(trace).read().split()
check("order: dependants stop first", lines[3:] == ["stop-c", "stop-b", "stop-a"], lines)
fin(sup)

# requires brings its dependencies up, stop takes dependants down with it
sup = mk({"a": {"command": SLEEP, "autostart": False}, "b": {"command": SLEEP, "requires": ["a"], "autostart": False}, "z": {"command": SLEEP}})
sup.start()
sup.wait_ready("z", 10)
check("autostart=false is left alone", sup.status("a")["state"] == "stopped" and sup.status("b")["state"] == "stopped")
sup.start("b")
check("start NAME starts its requirements", sup.wait_ready("b", 10) and sup.status("a")["state"] == "running")
sup.stop("a", wait=True, timeout=10)
check("stop NAME stops what requires it", sup.status("b")["state"] == "stopped" and sup.status("z")["state"] == "running")
sup.start("b")
sup.wait_ready("b", 10)
pa, pb = sup.status("a")["pid"], sup.status("b")["pid"]
sup.restart("a", wait=True, timeout=20)
check("restart NAME restarts what requires it", sup.status("a")["pid"] != pa and sup.wait_ready("b", 10) and sup.status("b")["pid"] != pb)
SEEN.extend([pa, pb])
fin(sup)

# requires a failing service: never started; `after` only: started anyway
sup = mk({"bad": {"command": ["sh", "-c", "exit 1"]}, "needs": {"command": SLEEP, "requires": ["bad"]},
          "polite": {"command": SLEEP, "after": ["bad"]}})
sup.start()
sup.wait_for(lambda: sup.status("needs")["state"] == "failed" and sup.status("polite")["state"] == "running", 15)
st = sup.status("needs")
check("requires: a failed dependency fails the dependant, which never started", st["state"] == "failed" and st["spawns"] == 0 and "dependency bad failed" in st["last_error"], st)
check("after: ordering only, a failed dependency does not block", sup.status("polite")["state"] == "running")
fin(sup)

# a required service that fails later takes its dependant down
sup = mk({"base": {"command": ["sh", "-c", "sleep 0.8; exit 1"], "ready_delay": 0.1}, "top": {"command": SLEEP, "requires": ["base"]}})
sup.start()
sup.wait_ready("top", 10)
sup.wait_for(lambda: sup.status("top")["state"] == "failed", 15)
check("requires: a dependency that fails later stops the dependant", sup.status("top")["state"] == "failed" and sup.status("base")["state"] == "failed" and sup.status("top")["pid"] is None)
fin(sup)

# oneshot gating: the dependant sees the migration's result
flag = os.path.join(TMP, "migrated")
sup = mk({"migrate": {"type": "oneshot", "command": ["sh", "-c", "sleep 0.5; touch %s" % flag]},
          "web": {"command": ["sh", "-c", "test -f %s && sleep 30" % flag], "requires": ["migrate"]}})
sup.start()
sup.wait_for(lambda: sup.status("migrate")["state"] == "running", 5)
check("oneshot: the dependant waits", sup.status("web")["state"] == "waiting" and sup.status("web")["spawns"] == 0)
check("oneshot: then runs", sup.wait_ready("web", 15) and sup.status("migrate")["state"] == "exited" and sup.status("migrate")["ready"])
check("oneshot: it is not restarted when it succeeds", sup.status("migrate")["spawns"] == 1)
fin(sup)
sup = mk({"migrate": {"type": "oneshot", "command": ["sh", "-c", "exit 5"]}, "web": {"command": SLEEP, "requires": ["migrate"]}})
sup.start()
sup.wait_for(lambda: sup.status("web")["state"] == "failed", 10)
check("oneshot: a failing one blocks its dependants", sup.status("migrate")["state"] == "failed" and sup.status("web")["spawns"] == 0)
fin(sup)

# ── health: readiness gating ────────────────────────────────────────────────
def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p

port = free_port()
late = ["python3", "-c", "import socket,time\ntime.sleep(0.8)\ns=socket.socket();s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1)\ns.bind(('127.0.0.1',%d));s.listen(5)\ntime.sleep(60)" % port]
sup = mk({"db": {"command": late, "health": {"type": "tcp", "port": port, "interval": 0.1, "timeout": 0.5}},
          "app": {"command": SLEEP, "requires": ["db"]}})
sup.start()
sup.wait_for(lambda: sup.status("db")["state"] == "running", 5)
sup.wait_for(lambda: False, 0.4)
check("tcp health: running but not ready, the dependant waits", sup.status("db")["state"] == "running" and not sup.status("db")["ready"]
      and sup.status("app")["state"] == "waiting" and sup.status("app")["spawns"] == 0)
check("tcp health: ready once the port answers", sup.wait_ready("db", 10) and sup.wait_ready("app", 10))
h = sup.status("db")["health"]
check("tcp health: the status shows the checks", h["ok"] is True and h["checks"] >= 2 and "open" in h["detail"], h)
fin(sup)

port = free_port()
www = os.path.join(TMP, "www")
os.makedirs(www)
open(os.path.join(www, "index.html"), "w").write("hi")
sup = mk({"web": {"command": ["python3", "-m", "http.server", str(port), "--bind", "127.0.0.1", "--directory", www],
                  "health": {"type": "http", "port": port, "path": "/index.html", "interval": 0.2}},
          "proxy": {"command": SLEEP, "requires": ["web"]}})
sup.start()
check("http health: GET 200 makes it ready", sup.wait_ready("proxy", 20) and sup.status("web")["health"]["detail"] == "http 200", sup.status("web")["health"])
fin(sup)
sup = mk({"web": {"command": ["python3", "-m", "http.server", str(port), "--bind", "127.0.0.1", "--directory", www],
                  "health": {"type": "http", "port": port, "path": "/missing", "interval": 0.2, "retries": 2}, "start_timeout": 1.5,
                  "restart": "never"}})
sup.start()
sup.wait_for(lambda: sup.status("web")["state"] == "failed", 15)
st = sup.status("web")
check("http health: a 404 never becomes ready; start_timeout kills it", st["state"] == "failed" and "not ready within" in st["last_error"] and "404" in st["last_error"], st["last_error"])
fin(sup)

hf = os.path.join(TMP, "healthy")
sup = mk({"svc": {"command": SLEEP, "restart": "on-failure", "restart_delay": 0.05, "jitter": 0,
                  "health": {"type": "command", "command": ["test", "-f", hf], "interval": 0.1, "retries": 2, "timeout": 2}}})
sup.start()
sup.wait_for(lambda: False, 0.5)
check("command health: not ready while the check fails", sup.status("svc")["state"] == "running" and not sup.status("svc")["ready"])
open(hf, "w").write("1")
check("command health: ready when it passes", sup.wait_ready("svc", 10))
pid1 = sup.status("svc")["pid"]
os.remove(hf)
sup.wait_for(lambda: sup.status("svc")["spawns"] >= 2, 15)
check("unhealthy: the failing check restarts it (policy applies)", sup.status("svc")["spawns"] >= 2 and sup.status("svc")["pid"] != pid1)
SEEN.append(pid1)
check("unhealthy: the stop killed the old process", gone(pid1))
fin(sup)

# a check that hangs never blocks the supervisor
sup = mk({"h": {"command": SLEEP, "health": {"type": "command", "command": ["sleep", "20"], "interval": 0.1, "timeout": 5}},
          "other": {"command": SLEEP}})
t0 = time.monotonic()
sup.start()
sup.wait_ready("other", 10)
check("hung health check: other services still start at once", time.monotonic() - t0 < 3.0 and sup.status("h")["state"] == "running" and not sup.status("h")["ready"])
sup.stop("h", wait=True, timeout=10)
check("hung health check: stop is not held up", sup.status("h")["state"] == "stopped")
fin(sup)

# ── process groups ──────────────────────────────────────────────────────────
sup = mk({"g": {"command": ["sh", "-c", "sleep 60 & sleep 61 & sleep 62 & wait"]}})
sup.start()
sup.wait_ready("g", 10)
sup.wait_for(lambda: len(live_members(sup.status("g")["pid"])) >= 4, 10)
pid = sup.status("g")["pid"]
kids = [p for p in live_members(pid)]
check("group: the leader and three grandchildren", len(kids) == 4, kids)
sup.stop("g", wait=True, timeout=10)
check("group: stop ends every process of the group", all(gone(p) for p in kids) and live_members(pid) == [], [(p, gone(p)) for p in kids])
SEEN.extend(kids)
fin(sup)

# a grandchild that ignores TERM is killed with the group after the grace
sup = mk({"g": {"command": ["sh", "-c", "(trap '' TERM; sleep 60) & wait"], "stop_timeout": 0.7}})
sup.start()
sup.wait_ready("g", 10)
sup.wait_for(lambda: len(live_members(sup.status("g")["pid"])) >= 3, 10)
pid = sup.status("g")["pid"]
kids = live_members(pid)
t0 = time.monotonic()
sup.stop("g", wait=True, timeout=10)
check("group: a TERM-proof grandchild dies by SIGKILL after the grace", all(gone(p) for p in kids) and 0.6 <= time.monotonic() - t0 < 6, kids)
SEEN.extend(kids)
fin(sup)

# the leader exits on its own: what it left behind goes too
sup = mk({"g": {"command": ["sh", "-c", "sleep 60 & echo $! > %s; exit 0" % os.path.join(TMP, "gc.pid")], "stop_timeout": 1}})
sup.start()
sup.wait_for(lambda: sup.status("g")["state"] in ("exited", "failed"), 15)
gc = int(open(os.path.join(TMP, "gc.pid")).read())
check("group: leader exited 0", sup.status("g")["state"] == "exited" and sup.status("g")["last_exit"] == 0)
check("group: the orphaned grandchild was ended", gone(gc), gc)
SEEN.append(gc)
fin(sup)

# a leader killed from outside: the restart waits for the group to be empty
sup = mk({"g": {"command": ["sh", "-c", "sleep 60 & wait"], "restart": "on-failure", "restart_delay": 0.05, "jitter": 0}})
sup.start()
sup.wait_for(lambda: len(live_members(sup.status("g")["pid"] or 1)) >= 2, 10)
pid = sup.status("g")["pid"]
kids = live_members(pid)
os.kill(pid, 9)
sup.wait_for(lambda: sup.status("g")["spawns"] >= 2, 15)
check("group: SIGKILL of the leader: restarted, and the old grandchildren are gone", all(gone(p) for p in kids) and sup.status("g")["pid"] != pid, kids)
SEEN.extend(kids)
fin(sup)

# ── logs ────────────────────────────────────────────────────────────────────
sup = mk({"l": {"command": ["sh", "-c", "i=0; while [ $i -lt 40 ]; do echo line-$i-xxxxxxxxxx; i=$((i+1)); done; echo oops >&2"],
                "log": {"max_bytes": 200, "backups": 2}}})
sup.start()
sup.wait_for(lambda: sup.status("l")["state"] == "exited", 15)
lg = sup.services["l"].log_main
files = lg.files()
check("logs: rotated by size, backups capped", len(files) == 3 and all(os.path.getsize(p) <= 200 for p in files) and lg.rotations >= 3, [(os.path.basename(p), os.path.getsize(p)) for p in files])
tail = sup.logs("l", 5)
check("logs: tail returns the newest lines, merged stderr last", tail[-1] == "oops" and tail[-2] == "line-39-xxxxxxxxxx" and len(tail) == 5, tail)
fin(sup)
sup = mk({"l": {"command": ["sh", "-c", "echo to-out; echo to-err >&2"], "log": {"merge_stderr": False}}})
sup.start()
sup.wait_for(lambda: sup.status("l")["state"] == "exited", 15)
check("logs: stderr kept apart on request", sup.logs("l", 5, "out") == ["to-out"] and sup.logs("l", 5, "err") == ["to-err"] and sup.logs("l", 5) == ["to-out", "to-err"], sup.logs("l", 5))
check("logs: file names", os.path.exists(os.path.join(sup.log_dir, "l.log")) and os.path.exists(os.path.join(sup.log_dir, "l.err.log")))
fin(sup)
sup = mk({"l": {"command": "echo $((6*7)); echo $NYINIT_SERVICE", "shell": True}})
sup.start()
sup.wait_for(lambda: sup.status("l")["state"] == "exited", 15)
check("shell = true runs a string through sh", sup.logs("l", 5) == ["42", "l"], sup.logs("l", 5))
fin(sup)
cdir = os.path.join(TMP, "cwd")
os.makedirs(cdir)
sup = mk({"l": {"command": ["sh", "-c", "pwd; echo $FOO"], "cwd": cdir, "env": {"FOO": "bar"}}})
sup.start()
sup.wait_for(lambda: sup.status("l")["state"] == "exited", 15)
check("cwd and env", sup.logs("l", 5) == [os.path.realpath(cdir), "bar"], sup.logs("l", 5))
fin(sup)

# ── nice / ionice ───────────────────────────────────────────────────────────
sup = mk({"p": {"command": ["sh", "-c", "sleep 60 & wait"], "limits": {"nice": 7, "ionice": "idle"}}})
sup.start()
sup.wait_ready("p", 10)
sup.wait_for(lambda: len(live_members(sup.status("p")["pid"])) >= 2, 10)
pid = sup.status("p")["pid"]
members = live_members(pid)
check("limits: nice reaches the whole group", all(psutil.Process(m).nice() == 7 for m in members), [(m, psutil.Process(m).nice()) for m in members])
check("limits: ionice idle on the leader", psutil.Process(pid).ionice().ioclass == psutil.IOPRIO_CLASS_IDLE)
check("limits: the status says how", sup.status("p")["limit_backend"].get("nice") == "setpriority" and sup.status("p")["limit_backend"].get("ionice") == "ioprio", sup.status("p")["limit_backend"])
SEEN.extend(members)
fin(sup)

# ── nothing left behind ─────────────────────────────────────────────────────
left = [p for p in SEEN if not gone(p)]
check("no service process outlived its supervisor", left == [], left)
me = psutil.Process()
alive_kids = [c.pid for c in me.children(recursive=True) if c.status() != psutil.STATUS_ZOMBIE]
check("no live child processes of the test remain", alive_kids == [], alive_kids)
check("every pid recorded", len(SEEN) > 20, len(SEEN))

shutil.rmtree(TMP, ignore_errors=True)
print("Results: %d passed, %d failed" % (passed, failed))
if failed:
    sys.exit(1)
print("=== VM_AUDIT140 PASSED ===")
