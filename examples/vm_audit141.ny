# nython: python
# examples/vm_audit141.ny - round 92, part A: nyinit as a daemon.  The real command line (`nython -m nyinit
# daemon / run / ctl / check`) driven as subprocesses: detaching, the control socket (unix and TCP with a
# token), every ctl verb, the state file, reload (SIGHUP and ctl), SIGTERM shutdown with no process left,
# crash recovery (SIGKILL of the daemon, stale groups ended by the next one), a refused second daemon,
# stopped-by-the-user surviving a restart, `run` exit codes, and the zombie-reaping subreaper.
import os
import sys
import json
import time
import socket
import shutil
import signal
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
    print("=== VM_AUDIT141 PASSED ===")
    sys.exit(0)

import psutil
import nyinit
from nyinit.control import ControlServer, Client, CtlError

EXE = sys.executable
ENGINE = ["--vm"] if "--vm" in open("/proc/self/cmdline").read().split("\0") else []
TMP = tempfile.mkdtemp(prefix="vm141_")
SEEN = []


def ny(*args, timeout=60):
    r = subprocess.run([EXE] + ENGINE + ["-m", "nyinit"] + list(args), capture_output=True, text=True, timeout=timeout)
    return r.returncode, r.stdout, r.stderr


DAEMON_DIRS = []


def _cleanup():
    # a test that dies half way must not leave supervisors (and their services) behind
    for d in DAEMON_DIRS:
        try:
            if Client(d, timeout=3.0).alive():
                subprocess.run([EXE] + ENGINE + ["-m", "nyinit", "ctl", "-d", d, "shutdown"], capture_output=True, timeout=60)
        except Exception:
            pass


import atexit
atexit.register(_cleanup)


def gone(pid):
    try:
        return psutil.Process(pid).status() == psutil.STATUS_ZOMBIE
    except psutil.NoSuchProcess:
        return True


def wait_until(fn, timeout=20.0, step=0.1):
    end = time.time() + timeout
    while time.time() < end:
        v = fn()
        if v:
            return v
        time.sleep(step)
    return fn()


def ctl_json(rt, *args):
    rc, out, er = ny("ctl", "-d", rt, "--json", *args)
    return rc, (json.loads(out) if out.strip() else None), er


def states(cl):
    return {s["name"]: s for s in cl.call("status")["services"]}


CFG = """
[supervisor]
runtime_dir = "rt"
subreaper = true

[service.web]
command = ["sh", "-c", "echo web-started; sleep 60 & wait"]
stop_timeout = 2
restart = "on-failure"
restart_delay = 0.1

[service.worker]
command = ["sh", "-c", "echo worker-started; sleep 60"]
requires = ["web"]
stop_timeout = 2

[service.job]
type = "oneshot"
command = ["sh", "-c", "echo job-ran"]
after = ["web"]
"""
cfgdir = os.path.join(TMP, "a")
DAEMON_DIRS.extend([os.path.join(cfgdir, "rt"), os.path.join(cfgdir, "zrt"), os.path.join(TMP, "svc", ".nyinit")])
os.makedirs(cfgdir)
cfg = os.path.join(cfgdir, "services.toml")
rt = os.path.join(cfgdir, "rt")
open(cfg, "w").write(CFG)

# ── check ───────────────────────────────────────────────────────────────────
rc, out, er = ny("check", cfg)
check("check: ok and the order", rc == 0 and "3 service(s) ok" in out and out.index("web") < out.index("worker"), out)
bad = os.path.join(cfgdir, "bad.toml")
open(bad, "w").write('[service.a]\ncommand = ["x"]\nafter = ["b"]\n[service.b]\ncommand = ["x"]\nafter = ["a"]\n')
rc, out, er = ny("check", bad)
check("check: a cycle is exit 2 with the reason", rc == 2 and "dependency cycle" in er, er)
rc, out, er = ny("bogus")
check("usage: unknown command is exit 2", rc == 2 and "usage" in er.lower())
rc, out, er = ny("ctl", "-d", os.path.join(TMP, "nothing"), "list")
check("ctl: no supervisor is a clear error", rc == 1 and "no supervisor is running" in er, er)

# ── the daemon ──────────────────────────────────────────────────────────────
t0 = time.time()
rc, out, er = ny("daemon", cfg)
check("daemon: detaches, prints the pid", rc == 0 and "supervisor started, pid" in out, (rc, out, er))
info = json.loads(open(os.path.join(rt, "control.json")).read())
dpid = info["pid"]
check("daemon: control.json", info["kind"] == "unix" and os.path.exists(info["path"]) and (os.stat(info["path"]).st_mode & 0o777) == 0o600, info)
check("daemon: control file private", (os.stat(os.path.join(rt, "control.json")).st_mode & 0o777) == 0o600)
dp = psutil.Process(dpid)
check("daemon: detached (own session, not our child)", os.getsid(dpid) != os.getsid(0) and dp.ppid() != os.getpid(), (os.getsid(dpid), dp.ppid()))
cl = Client(rt, timeout=30)
check("ping", cl.call("ping")["pid"] == dpid and cl.alive())
check("daemon: its output goes to a log", os.path.exists(os.path.join(rt, "nyinit.log")))
check("daemon: ready quickly", time.time() - t0 < 25, time.time() - t0)

ok = wait_until(lambda: states(cl)["worker"]["state"] == "running" and states(cl)["job"]["state"] == "exited")
st = states(cl)
check("services come up in order: web, then worker/job", ok and st["web"]["state"] == "running" and st["job"]["last_exit"] == 0, {k: v["state"] for k, v in st.items()})
SEEN.extend([v["pid"] for v in st.values() if v["pid"]])
check("service logs are written", cl.call("logs", name="web")["lines"] == ["web-started"] and cl.call("logs", name="job")["lines"] == ["job-ran"])
check("the daemon is the service's parent", psutil.Process(st["web"]["pid"]).ppid() == dpid)

rc, out, er = ny("ctl", "-d", rt, "list")
check("ctl list: a table", rc == 0 and out.startswith("NAME") and "web" in out and "running" in out and "exited" in out, out)
rc, out, er = ny("ctl", "-d", rt, "status", "web")
check("ctl status NAME", rc == 0 and out.startswith("web - running") and "pid" in out and "sleep 60" in out, out)
rc, out, er = ny("ctl", "-c", cfg, "status")
check("ctl status (found from -c CONFIG)", rc == 0 and out.startswith("supervisor pid %d" % dpid) and "subreaper" in out, out)
rc, js, er = ctl_json(rt, "list")
check("ctl --json", rc == 0 and sorted(r["name"] for r in js) == ["job", "web", "worker"])
rc, out, er = ny("ctl", "-d", rt, "logs", "web", "-n", "5")
check("ctl logs", rc == 0 and out == "web-started\n", out)
rc, out, er = ny("ctl", "-d", rt, "events", "-n", "100")
check("ctl events", rc == 0 and "started pid" in out and "ready" in out, out)

# state file
sf = json.loads(open(os.path.join(rt, "state.json")).read())
check("state file: supervisor and services", sf["supervisor"]["pid"] == dpid and sf["services"]["web"]["pid"] == st["web"]["pid"]
      and sf["services"]["web"]["state"] == "running" and sf["services"]["web"]["create_time"] is not None, sf["services"]["web"])
check("state file: no half-written temp file", not os.path.exists(os.path.join(rt, "state.json.tmp")))

# stop / start / restart over the socket
wpid = st["worker"]["pid"]
rc, out, er = ny("ctl", "-d", rt, "stop", "worker")
check("ctl stop waits for the stop", rc == 0 and "worker: stopped" in out and gone(wpid), out)
rc, out, er = ny("ctl", "-d", rt, "start", "worker")
st = states(cl)
check("ctl start waits for ready", rc == 0 and "worker: running" in out and st["worker"]["pid"] != wpid, out)
SEEN.append(st["worker"]["pid"])
wpid, webpid = st["worker"]["pid"], st["web"]["pid"]
rc, out, er = ny("ctl", "-d", rt, "restart", "web")
st = states(cl)
check("ctl restart: web and what requires it", rc == 0 and st["web"]["pid"] != webpid and st["worker"]["pid"] != wpid
      and st["web"]["state"] == "running" and wait_until(lambda: states(cl)["worker"]["state"] == "running"), out)
SEEN.extend([webpid, wpid, st["web"]["pid"], st["worker"]["pid"]])
check("restart: the old group is gone", gone(webpid) and gone(wpid))
rc, out, er = ny("ctl", "-d", rt, "restart", "nosuch")
check("ctl: unknown service is an error", rc == 1 and "no such service: nosuch" in er, er)
rc, out, er = ny("ctl", "-d", rt, "frobnicate")
check("ctl: unknown verb", rc == 2)

# the protocol itself
def raw(rt_dir, payload):
    inf = json.loads(open(os.path.join(rt_dir, "control.json")).read())
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(10)
    s.connect(inf["path"])
    s.sendall(payload)
    buf = b""
    while b"\n" not in buf:
        c = s.recv(4096)
        if not c:
            break
        buf += c
    s.close()
    return json.loads(buf.decode())
r = raw(rt, b"this is not json\n")
check("protocol: bad JSON gets an error line", r["ok"] is False and "bad request" in r["error"], r)
r = raw(rt, b'{"op": "nope"}\n')
check("protocol: unknown op", r["ok"] is False and "unknown operation" in r["error"], r)
r = raw(rt, b'[1, 2]\n')
check("protocol: a request must be an object", r["ok"] is False)
r = raw(rt, b'{"op": "ping"}\n')
check("protocol: one JSON line each way", r["ok"] is True and r["result"]["pong"] is True)
try:
    cl.call("logs")
    check("logs without a name", False)
except CtlError as e:
    check("logs without a name", "needs a service name" in str(e))

# stop one for good: the choice is remembered across a restart of the daemon
ny("ctl", "-d", rt, "stop", "worker")
sf = json.loads(open(os.path.join(rt, "state.json")).read())
wait_until(lambda: json.loads(open(os.path.join(rt, "state.json")).read())["services"]["worker"]["want"] == "down")
check("state file: a user stop is remembered", json.loads(open(os.path.join(rt, "state.json")).read())["services"]["worker"]["want"] == "down")

# ── reload ──────────────────────────────────────────────────────────────────
st = states(cl)
webpid = st["web"]["pid"]
CFG2 = CFG.replace('"echo job-ran"', '"echo job-ran-again"') + """
[service.extra]
command = ["sleep", "60"]
"""
CFG2 = CFG2.replace('command = ["sh", "-c", "echo worker-started; sleep 60"]', 'command = ["sh", "-c", "echo worker-started; sleep 60"]\nautostart = false')
open(cfg, "w").write(CFG2)
rc, out, er = ny("ctl", "-d", rt, "reload")
check("reload: reports added and changed", rc == 0 and "+extra" in out and "~worker,job" in out, out)
st = states(cl)
check("reload: the unchanged service keeps its process", st["web"]["pid"] == webpid)
check("reload: a new service starts", wait_until(lambda: states(cl)["extra"]["state"] == "running"))
SEEN.append(states(cl)["extra"]["pid"])
check("reload: a changed oneshot runs again with its new definition", wait_until(lambda: states(cl)["job"]["state"] == "exited" and cl.call("logs", name="job")["lines"][-1] == "job-ran-again"), cl.call("logs", name="job"))
open(cfg, "w").write("this is [not valid")
rc, out, er = ny("ctl", "-d", rt, "reload")
check("reload: a bad file is refused, nothing changes", rc == 1 and "ConfigError" not in er and er.strip() != "" and states(cl)["web"]["pid"] == webpid, er)
CFG3 = CFG2.split("[service.worker]")[0] + CFG2[CFG2.index("[service.job]"):]
open(cfg, "w").write(CFG3)
os.kill(dpid, signal.SIGHUP)
check("reload by SIGHUP: a removed service is stopped and forgotten", wait_until(lambda: "worker" not in states(cl) and "extra" in states(cl)), list(states(cl)))
check("reload: web is still the same process", states(cl)["web"]["pid"] == webpid)
open(cfg, "w").write(CFG)
check("reload: back to the original", cl.call("reload")["added"] == ["worker"] and wait_until(lambda: "extra" not in states(cl)))

# ── a second daemon is refused ──────────────────────────────────────────────
rc, out, er = ny("daemon", cfg)
check("second daemon: refused", rc == 2 and "already running" in er, (rc, er))
rc, out, er = ny("run", cfg, "--no-subreaper")
check("run on a busy state file: refused", rc == 2 and "already owns" in er, (rc, er))

# ── SIGTERM: clean shutdown, nothing left ───────────────────────────────────
ny("ctl", "-d", rt, "stop", "worker")
st = states(cl)
pids = [v["pid"] for v in st.values() if v["pid"]]
SEEN.extend(pids)
members = []
for p in pids:
    members.extend(psutil.Process(p).children(recursive=True) and [c.pid for c in psutil.Process(p).children(recursive=True)] or [])
os.kill(dpid, signal.SIGTERM)
check("SIGTERM: the daemon exits", wait_until(lambda: gone(dpid), 30), dpid)
check("SIGTERM: every service process is gone", all(gone(p) for p in pids + members), [p for p in pids + members if not gone(p)])
check("SIGTERM: socket and control file removed", not os.path.exists(info["path"]) and not os.path.exists(os.path.join(rt, "control.json")))
sf = json.loads(open(os.path.join(rt, "state.json")).read())
check("SIGTERM: final state written, intent kept", all(s["pid"] is None for s in sf["services"].values()) and sf["services"]["web"]["want"] == "up", sf["services"]["web"])

# ── a restart: the user's stop survives; autostart does the rest ────────────
open(cfg, "w").write(CFG)
rc, out, er = ny("daemon", cfg)
cl = Client(rt, timeout=30)
if rc != 0:
    print("DEBUG daemon restart", rc, out, er, open(os.path.join(rt, "nyinit.log")).read()[-800:])
dpid2 = cl.call("ping")["pid"]
check("restart of the daemon: a new process", rc == 0 and dpid2 != dpid)
wait_until(lambda: states(cl)["web"]["state"] == "running")
st = states(cl)
check("restart of the daemon: web up, worker stays stopped (the user's choice)", st["web"]["state"] == "running" and st["worker"]["state"] == "stopped" and st["worker"]["want"] == "down", {k: v["state"] for k, v in st.items()})
ny("ctl", "-d", rt, "start", "worker")
check("...until started by hand", states(cl)["worker"]["state"] == "running")
SEEN.extend([v["pid"] for v in states(cl).values() if v["pid"]])

# ── a crash: SIGKILL the daemon, the next one ends the stale groups ─────────
st = states(cl)
old = [v["pid"] for v in st.values() if v["pid"]]
oldgrp = [c.pid for p in old for c in psutil.Process(p).children(recursive=True)]
os.kill(dpid2, signal.SIGKILL)
wait_until(lambda: gone(dpid2))
check("crash: the services survive their supervisor (own groups)", any(not gone(p) for p in old), old)
rc, out, er = ny("daemon", cfg)
cl = Client(rt, timeout=30)
check("crash: the next daemon starts over the stale state", rc == 0 and cl.alive(), (rc, er))
check("crash: the stale services were ended", wait_until(lambda: all(gone(p) for p in old + oldgrp)), [p for p in old + oldgrp if not gone(p)])
ev = cl.call("events", lines=200)
check("crash: and it says so", any("ending stale process group" in e["text"] for e in ev), [e["text"] for e in ev][:5])
wait_until(lambda: states(cl)["web"]["state"] == "running")
check("crash: fresh services run", states(cl)["web"]["state"] == "running" and states(cl)["web"]["pid"] not in old)
SEEN.extend([v["pid"] for v in states(cl).values() if v["pid"]] + old + oldgrp)

# ── ctl shutdown ────────────────────────────────────────────────────────────
dpid3 = cl.call("ping")["pid"]
pids = [v["pid"] for v in states(cl).values() if v["pid"]]
rc, out, er = ny("ctl", "-d", rt, "shutdown")
check("ctl shutdown: waits until the supervisor is gone", rc == 0 and "stopped" in out and gone(dpid3) and all(gone(p) for p in pids), (rc, out, er, gone(dpid3), [(p, gone(p)) for p in pids]))

# ── the zombie-reaping subreaper ────────────────────────────────────────────
zcfg = os.path.join(cfgdir, "z.toml")
zrt = os.path.join(cfgdir, "zrt")
open(zcfg, "w").write("""
[supervisor]
runtime_dir = "zrt"
subreaper = true
[service.z]
command = ["sh", "-c", "(sleep 30 &) ; sleep 0.2; exit 0"]
restart = "always"
restart_delay = 0.3
""")
rc, out, er = ny("daemon", zcfg)
zc = Client(zrt, timeout=30)
zpid = zc.call("ping")["pid"]
time.sleep(2.0)
dz = psutil.Process(zpid)
check("subreaper: and the daemon says it is one", zc.call("status")["supervisor"]["subreaper"] is True)
check("restart=always keeps respawning", zc.call("status", name="z")["restarts"] >= 3, zc.call("status", name="z")["restarts"])
ny("ctl", "-d", zrt, "stop", "z")
time.sleep(2.6)
kids = dz.children()
check("subreaper: the adopted orphans were reaped (no zombies left)", [k.pid for k in kids if k.status() == psutil.STATUS_ZOMBIE] == [], [(k.pid, k.status()) for k in kids])
ny("ctl", "-d", zrt, "shutdown")
check("subreaper: shutdown is clean", wait_until(lambda: gone(zpid)))

# ── `run` ───────────────────────────────────────────────────────────────────
r1 = os.path.join(cfgdir, "r1.toml")
open(r1, "w").write('[service.a]\ntype = "oneshot"\ncommand = ["sh", "-c", "echo a-ran"]\n[service.b]\ntype = "oneshot"\ncommand = ["sh", "-c", "echo b-ran"]\nafter = ["a"]\n')
rc, out, er = ny("run", r1)
check("run: oneshots done, exit 0", rc == 0, (rc, er))
check("run: their output is in the logs", open(os.path.join(cfgdir, ".nyinit", "logs", "a.log")).read() == "a-ran\n" and open(os.path.join(cfgdir, ".nyinit", "logs", "b.log")).read() == "b-ran\n")
r2 = os.path.join(cfgdir, "r2.toml")
open(r2, "w").write('[service.a]\ntype = "oneshot"\ncommand = ["sh", "-c", "exit 4"]\n[service.b]\ntype = "oneshot"\ncommand = ["true"]\nrequires = ["a"]\n')
rc, out, er = ny("run", r2)
check("run: a failed oneshot is exit 1", rc == 1, (rc, er))
r3 = os.path.join(cfgdir, "r3.toml")
open(r3, "w").write('[service.s]\ncommand = ["sh", "-c", "sleep 60 & wait"]\nstop_timeout = 2\n')
p = subprocess.Popen([EXE] + ENGINE + ["-m", "nyinit", "run", r3, "--no-subreaper"], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
rc3 = os.path.join(cfgdir, ".nyinit")
wait_until(lambda: os.path.exists(os.path.join(rc3, "control.json")) and Client(rc3, timeout=10).alive())
c3 = Client(rc3, timeout=10)
spid = wait_until(lambda: c3.call("status", name="s")["pid"])
sub = [c.pid for c in psutil.Process(spid).children(recursive=True)]
p.send_signal(signal.SIGTERM)
code = p.wait(timeout=30)
check("run: SIGTERM ends it, exit 0", code == 0, code)
check("run: SIGTERM stopped the service and its group", gone(spid) and all(gone(c) for c in sub))
SEEN.extend([spid] + sub)
p = subprocess.Popen([EXE] + ENGINE + ["-m", "nyinit", "run", r3, "--no-subreaper"], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
wait_until(lambda: os.path.exists(os.path.join(rc3, "control.json")) and Client(rc3, timeout=10).alive())
spid = wait_until(lambda: Client(rc3, timeout=10).call("status", name="s")["pid"])
p.send_signal(signal.SIGINT)
code = p.wait(timeout=30)
check("run: SIGINT likewise", code == 0 and gone(spid), (code, spid))
SEEN.append(spid)

# ── examples/services: the web stack, the pipeline, the limits ──────────────
here = os.path.dirname(os.path.abspath(__file__))
sdir = os.path.join(TMP, "svc")
shutil.copytree(os.path.join(here, "services"), sdir)
wrapper = os.path.join(TMP, "nyx.sh")
open(wrapper, "w").write('#!/bin/sh\nexec "%s" %s "$@"\n' % (EXE, " ".join(ENGINE)))
os.chmod(wrapper, 0o755)
os.environ["NYTHON"] = wrapper
sp = socket.socket()
sp.bind(("127.0.0.1", 0))
wport = sp.getsockname()[1]
sp.close()
wc = open(os.path.join(sdir, "webstack.toml")).read().replace("8080", str(wport))
open(os.path.join(sdir, "webstack.toml"), "w").write(wc)
rc, out, er = ny("check", os.path.join(sdir, "webstack.toml"))
check("examples: webstack checks out, in order", rc == 0 and out.index("migrate") < out.index("web  ") < out.index("worker"), out)
rc, out, er = ny("daemon", os.path.join(sdir, "webstack.toml"))
srt = os.path.join(sdir, ".nyinit")
sc = Client(srt, timeout=30)
check("examples: the daemon is up", rc == 0 and sc.alive(), (rc, out, er))
ok = wait_until(lambda: states(sc)["worker"]["state"] == "running" and states(sc)["worker"]["ready"], 40)
ss = states(sc)
SEEN.extend([v["pid"] for v in ss.values() if v["pid"]])
check("examples: migrate ran, web is healthy, worker is up", ok and ss["migrate"]["state"] == "exited" and ss["web"]["ready"] and ss["web"]["health"]["detail"] == "http 200"
      and os.path.exists(os.path.join(sdir, "data", "schema.txt")), {k: v["state"] for k, v in ss.items()})
check("examples: the worker really talks to the web server", wait_until(lambda: any("worker: fetch" in l and "bytes from" in l for l in sc.call("logs", name="worker")["lines"]), 20), sc.call("logs", name="worker"))
check("examples: limits applied (nice via the group, ionice idle)", psutil.Process(ss["worker"]["pid"]).nice() == 10 and psutil.Process(ss["worker"]["pid"]).ionice().ioclass == psutil.IOPRIO_CLASS_IDLE)
webp = ss["web"]["pid"]
wk = ss["worker"]["pid"]
rc, out, er = ny("ctl", "-d", srt, "restart", "web")
ss = states(sc)
check("examples: restart web restarts the worker that requires it", rc == 0 and ss["web"]["pid"] != webp and wait_until(lambda: states(sc)["worker"]["state"] == "running" and states(sc)["worker"]["pid"] != wk, 30))
SEEN.extend([webp, wk])
os.kill(psutil.Process(states(sc)["web"]["pid"]).pid, signal.SIGKILL)
check("examples: a crashed web is restarted by its policy (and the worker rides it out or restarts)", wait_until(lambda: states(sc)["web"]["restarts"] >= 1 and states(sc)["web"]["state"] == "running", 30), states(sc)["web"]["state"])
pids = [v["pid"] for v in states(sc).values() if v["pid"]]
rc, out, er = ny("ctl", "-d", srt, "shutdown")
check("examples: shutdown", rc == 0 and all(gone(p) for p in pids))
SEEN.extend(pids)
jrt = os.path.join(sdir, ".nyinit")
rc, out, er = ny("run", os.path.join(sdir, "jobs.toml"))
check("examples: jobs.toml runs the pipeline", rc == 0 and open(os.path.join(jrt, "logs", "report.log")).read() == "report: A B C\n", (rc, er))
rc, out, er = ny("check", os.path.join(sdir, "limited.toml"))
check("examples: limited.toml checks out", rc == 0 and "burner" in out and "hog" in out, er)

# ── TCP control with a token (what Windows uses) ────────────────────────────
sup = nyinit.Supervisor({"service": {"t": {"command": ["sleep", "30"]}}}, runtime_dir=os.path.join(TMP, "tcp"))
srv = ControlServer(sup, mode="tcp")
tinfo = srv.start()
sup.start_background()
check("tcp control: a port and a token", tinfo["kind"] == "tcp" and tinfo["port"] > 0 and len(tinfo["token"]) == 32 and tinfo["path"] is None)
check("tcp control: file private", (os.stat(os.path.join(TMP, "tcp", "control.json")).st_mode & 0o777) == 0o600)
tc = Client(os.path.join(TMP, "tcp"), timeout=10)
check("tcp control: the client works", tc.call("ping")["pid"] == os.getpid())
check("tcp control: start and see it", tc.call("start", name="t", wait=True, timeout=10)["status"] == ["running"])
s = socket.create_connection(("127.0.0.1", tinfo["port"]), 5)
s.sendall(b'{"op": "shutdown"}\n')
buf = s.recv(4096)
s.close()
check("tcp control: no token, no service", json.loads(buf)["ok"] is False and "bad token" in json.loads(buf)["error"] and not sup.shutdown_requested, buf)
tpid = tc.call("status", name="t")["pid"]
SEEN.append(tpid)
sup.shutdown()
srv.stop()
check("tcp control: shutdown", gone(tpid) and not os.path.exists(os.path.join(TMP, "tcp", "control.json")))

left = [p for p in SEEN if not gone(p)]
check("no service process outlived the test", left == [], left)
check("recorded pids", len(SEEN) > 15, len(SEEN))
alive_kids = [c.pid for c in psutil.Process().children(recursive=True) if c.status() != psutil.STATUS_ZOMBIE]
check("no live children of the test remain", alive_kids == [], alive_kids)
shutil.rmtree(TMP, ignore_errors=True)
print("Results: %d passed, %d failed" % (passed, failed))
if failed:
    sys.exit(1)
print("=== VM_AUDIT141 PASSED ===")
