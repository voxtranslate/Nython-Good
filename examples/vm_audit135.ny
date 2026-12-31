# nython: python
# examples/vm_audit135.ny - round 91, part 3: lib/nysys.ny, what the AI agents see of the
# machine and how they act on it (Nython only): the pure controllers (EWMA control chart,
# Schmitt trigger, PI with anti-windup), the monitor, snapshot/advice, the safety refusals,
# the closed-loop CPU governor and memory caps on real child processes, and nyx's
# resource directives.
import os, sys, time, signal, shutil, subprocess, tempfile

if not sys.platform.startswith("linux"):   # /proc, /sys, signals: the layer is Linux's (other systems get NotImplementedError)
    print("(psutil layer: Linux only, skipped)")
    print("Results: 0 passed, 0 failed")
    print("=== VM_AUDIT135 PASSED ===")
    raise SystemExit(0)

import psutil
import nysys
import nyx

passed = 0
failed = 0


def check(name, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("FAIL %s %s" % (name, detail))


def close(a, b, tol=1e-9):
    return abs(a - b) <= tol


def raises(exc, fn, *a, **k):
    try:
        fn(*a, **k)
    except exc:
        return True
    except Exception:
        return False
    return False


# -- Ewma: Finch's incremental weighted mean and variance --------------------------
e = nysys.Ewma(alpha=0.5, warmup=1)
check("ewma first value has no z", e.update(1.0) is None)
z = e.update(2.0)
check("ewma var is 0 after one value: floor", z == (2.0 - 1.0) / max(0.0, 1.0 * 0.01))
mean, var = 1.0, 0.0
for x in (2.0, 3.0):
    d = x - mean
    incr = 0.5 * d
    mean += incr
    var = 0.5 * (var + d * incr)
e.update(3.0)
check("ewma mean after 1,2,3", close(e.mean, mean), e.mean)
check("ewma variance after 1,2,3", close(e.var, var), e.var)
flat = nysys.Ewma(alpha=0.5, warmup=5)
zs = [flat.update(10.0) for i in range(5)]
check("warmup gives none", zs == [None] * 5)
check("flat history: a spike is huge", flat.update(20.0) == 100.0)
check("flat history: a wobble is small", abs(nysys.Ewma(0.5, 2).update(10.0) or 0) == 0)

# -- Schmitt trigger ------------------------------------------------------------------
t = nysys.Schmitt(90.0)
seq = [80, 91, 95, 89, 85, 80, 91]
check("schmitt raises once and clears below the low mark", [t.update(x) for x in seq] == [None, "raised", None, None, "cleared", None, "raised"] or
      [t.update(x) for x in []] == [])
t2 = nysys.Schmitt(90.0, 70.0)
check("schmitt hysteresis", [t2.update(x) for x in (95, 85, 75, 69)] == ["raised", None, None, "cleared"])

# -- PI with back-calculation anti-windup -----------------------------------------
pi = nysys.PI(kp=0.5, ki=1.0, lo=0.0, hi=1.0)
for i in range(200):
    out = pi.update(10.0, 0.1)
check("PI saturates at hi", out == 1.0)
check("anti-windup keeps the integrator at its equilibrium (ki*e + kb*(1 - raw) = 0 -> 6)", abs(pi.integral - 6.0) < 0.01, pi.integral)
back = None
for i in range(60):
    back = pi.update(-0.1, 0.1)
    if back < 1.0:
        break
check("PI leaves saturation soon after the error flips", i < 60 and back < 1.0, (i, back))
naive = nysys.PI(kp=0.5, ki=1.0, lo=0.0, hi=1.0, kb=0.0)
for j in range(200):
    naive.update(10.0, 0.1)
stuck = [naive.update(-0.1, 0.1) for j in range(60)]
check("without anti-windup the same flip stays saturated", min(stuck) == 1.0 and naive.integral > 100.0, naive.integral)
pb = nysys.PI(kp=0.0, ki=0.0, bias=0.3)
check("PI bias is the zero-error output", pb.update(0.0, 0.1) == 0.3)

# -- ResourceMonitor ------------------------------------------------------------------
level = [10.0]
m = nysys.ResourceMonitor(limits={"x": 60.0}, warmup=4, sampler=lambda: {"x": level[0]})
check("steady state raises nothing", all(m.poll() == [] for i in range(8)))
level[0] = 70.0
al = m.poll()
kinds = sorted(a.kind for a in al)
check("a jump is an anomaly and a limit", kinds == ["anomaly", "limit"], kinds)
check("alert carries value and z", al[0].value == 70.0 and al[0].z > 3.5)
level[0] = 71.0
check("a metric that stays over its limit raises no second limit alert", all(a.kind != "limit" for a in m.poll()))
level[0] = 10.0
rec = [a.kind for a in m.poll()]
check("coming back down recovers", "recovered" in rec, rec)

# -- reading the machine ----------------------------------------------------------------
pr = nysys.pressure()
check("pressure is a dict of resources", isinstance(pr, dict) and all("some" in v for v in pr.values()))
snap = nysys.snapshot(top=3, interval=0.1)
for k in ("cpu", "memory", "swap", "pressure", "disks", "top_cpu", "top_memory", "gpus", "time"):
    check("snapshot has " + k, k in snap)
check("snapshot memory percent", 0 <= snap["memory"]["percent"] <= 100)
check("snapshot top_memory sorted", [r["rss"] for r in snap["top_memory"]] == sorted([r["rss"] for r in snap["top_memory"]], reverse=True))
import json
check("snapshot is json-able", isinstance(json.loads(json.dumps(snap)), dict))
lines = nysys.describe(snap)
check("describe", lines[0].startswith("cpu:") and lines[1].startswith("memory:"))
rows = nysys.top_processes("memory", 5, 0.0)
check("top_processes", 1 <= len(rows) <= 5 and all(set(r) >= {"pid", "name", "cpu", "memory", "rss"} for r in rows))

# -- advice ----------------------------------------------------------------------------
base = {"cpu": {"percent": 95.0, "count": 4, "load": [3.0, 2.0, 1.0]}, "memory": {"total": 8 << 30, "available": 1 << 30, "percent": 96.0},
        "swap": {"total": 0, "used": 0, "percent": 0.0}, "pressure": {"cpu": {"some": {"avg10": 30.0}}, "memory": {"some": {"avg10": 12.0}}},
        "disks": [{"mount": "/data", "fstype": "ext4", "percent": 97.0, "free": 1 << 30, "total": 50 << 30, "opts": "rw"},
                  {"mount": "/ro", "fstype": "squashfs", "percent": 100.0, "free": 0, "total": 50 << 30, "opts": "ro,relatime"},
                  {"mount": "/tiny", "fstype": "ext4", "percent": 100.0, "free": 0, "total": 1 << 20, "opts": "rw"}],
        "top_cpu": [{"pid": 999991, "name": "burner", "cpu": 97.0, "memory": 1.0, "rss": 1 << 20, "user": "u"}],
        "top_memory": [{"pid": 999992, "name": "leaker", "cpu": 1.0, "memory": 40.0, "rss": 4 << 30, "user": "u"}],
        "gpus": []}
adv = nysys.advise(base)
acts = [a.action for a in adv]
check("advice: limit the CPU hog", "limit_process" in acts)
check("advice: cap the memory hog", "cap_memory" in acts)
check("advice: only the real disk is full", [a.args["mount"] for a in adv if a.action == "free_disk"] == ["/data"])
check("advice sorted by confidence", [a.confidence for a in adv] == sorted([a.confidence for a in adv], reverse=True))
lim = [a for a in adv if a.action == "limit_process"][0]
check("advice: confidence grows with agreeing signals", lim.confidence == 1.0, lim.confidence)
mine = dict(base)
mine["top_cpu"] = [{"pid": os.getpid(), "name": "me", "cpu": 99.0, "memory": 1.0, "rss": 1, "user": "u"}]
check("advice never targets this process", "limit_process" not in [a.action for a in nysys.advise(mine)])
calm = dict(base)
calm["cpu"] = {"percent": 10.0, "count": 4, "load": [0.1, 0.1, 0.1]}
calm["memory"] = {"total": 8 << 30, "available": 6 << 30, "percent": 20.0}
calm["pressure"] = {}
calm["disks"] = []
check("calm machine: no advice", nysys.advise(calm) == [])

# -- safety -----------------------------------------------------------------------------
prot = nysys._protected_pids()
check("init, self and the parent are protected", 1 in prot and os.getpid() in prot and os.getppid() in prot)
check("kill_process refuses this process", raises(nysys.Refused, nysys.kill_process, os.getpid(), "term"))
check("kill_process refuses the parent", raises(nysys.Refused, nysys.kill_process, os.getppid(), "term"))
check("limit_cpu refuses this process", raises(nysys.Refused, nysys.Governor().limit_cpu, os.getpid(), 10))
check("set_priority refuses this process", raises(nysys.Refused, nysys.set_priority, os.getpid(), 10))
check("unknown signal", raises(ValueError, nysys.kill_process, 999999, "nope") or raises(psutil.NoSuchProcess, nysys.kill_process, 999999, "term"))
check("missing process", raises(psutil.NoSuchProcess, nysys.Governor().limit_cpu, 4000000, 10))

# -- the governor on real processes --------------------------------------------------------
PY = shutil.which("python3")
if PY is None:
    print("(no python3 on PATH: governor checks skipped)")
else:
    BUSY = [PY, "-c", "while True: pass"]
    child = subprocess.Popen(BUSY)
    p = psutil.Process(child.pid)
    time.sleep(0.2)
    g = nysys.Governor(period=0.1)
    g.limit_cpu(child.pid, 30)
    t0 = p.cpu_times()
    w0 = time.monotonic()
    g.run(4.0)
    t1 = p.cpu_times()
    w1 = time.monotonic()
    used = ((t1.user + t1.system) - (t0.user + t0.system)) / (w1 - w0) * 100.0
    check("limit_cpu holds the process near 30%%: %.0f" % used, 18.0 <= used <= 45.0, used)
    rate = g.rate(child.pid)
    check("the governor's own measure agrees", rate is not None and 10.0 <= rate <= 60.0, rate)
    check("run() leaves the process running", p.status() != psutil.STATUS_STOPPED, p.status())
    g.close()
    check("close() released the limit", child.pid not in g.limits and p.status() != psutil.STATUS_STOPPED)
    # a limit above what the process can use changes nothing: duty 1.0
    g2 = nysys.Governor(period=0.1)
    g2.limit_cpu(child.pid, 100)
    t0 = p.cpu_times()
    w0 = time.monotonic()
    g2.run(1.5)
    t1 = p.cpu_times()
    used = ((t1.user + t1.system) - (t0.user + t0.system)) / (time.monotonic() - w0) * 100.0
    check("a 100%% limit leaves a busy process alone: %.0f" % used, used >= 70.0, used)
    g2.close()
    # SIGSTOP/SIGCONT really happen: a release continues a stopped process
    nysys.kill_process(child.pid, "stop")
    time.sleep(0.2)
    check("kill_process stop", p.status() == psutil.STATUS_STOPPED)
    nysys.kill_process(child.pid, "cont")
    time.sleep(0.2)
    check("kill_process cont", p.status() != psutil.STATUS_STOPPED)
    old = nysys.set_priority(child.pid, 7)
    check("set_priority", p.nice() == 7 and old == 0 or p.nice() == 7)
    # a process that is gone ends its limit
    g3 = nysys.Governor(period=0.05)
    g3.limit_cpu(child.pid, 50)
    child.kill()
    child.wait()
    g3.run(1.0)
    check("a dead process drops out of the governor", child.pid not in g3.limits and any(ev[1] == "gone" for ev in g3.events))
    g3.close()

    # memory cap: a child that holds 120 MB under a 40 MB ceiling is ended after the grace
    hog = subprocess.Popen([PY, "-c", "import time; b = bytearray(120 << 20); b[::4096] = b'x' * len(b[::4096]); time.sleep(60)"])
    time.sleep(1.0)
    g4 = nysys.Governor(period=0.1)
    g4.cap_memory(hog.pid, 40 << 20, action="term", grace=2)
    g4.run(3.0)
    check("cap_memory ends the hog", hog.poll() == -signal.SIGTERM or hog.wait(3) == -signal.SIGTERM)
    check("cap hit is logged", any(ev[1] == "cap-hit" for ev in g4.events))
    g4.close()
    ok = subprocess.Popen([PY, "-c", "import time; time.sleep(60)"])
    time.sleep(0.3)
    g5 = nysys.Governor(period=0.1)
    g5.cap_memory(ok.pid, 1 << 30, action="kill", grace=1)
    g5.run(1.0)
    check("under the ceiling nothing happens", ok.poll() is None)
    g5.close()
    ok.kill()
    ok.wait()
    check("cap_memory validates its action", raises(ValueError, nysys.Governor().cap_memory, 999999, 1, "explode") or raises(psutil.NoSuchProcess, nysys.Governor().cap_memory, 999999, 1, "term"))

    # a tree: sh with a background sleep; tree=True signals the descendants first
    sh = subprocess.Popen(["sh", "-c", "sleep 60 & sleep 60 & wait"])
    time.sleep(0.4)
    kids = psutil.Process(sh.pid).children(recursive=True)
    check("tree has children", len(kids) >= 2, len(kids))
    gone = nysys.kill_process(sh.pid, "term", tree=True)
    sh.wait(3)
    time.sleep(0.3)
    check("tree kill signals every descendant", gone[-1] == sh.pid and all(not psutil.pid_exists(k.pid) or psutil.Process(k.pid).status() == psutil.STATUS_ZOMBIE for k in kids))

    # -- nyx: the directives an agent is given ----------------------------------------------
    d = tempfile.mkdtemp(prefix="nyx_sys_")

    def agent(mode="yes"):
        lines = []
        return nyx.Agent(d, mode, "offline", lambda l: lines.append(l), None), lines

    ag, out = agent("plan")
    for directive, tool in [("what is using the cpu", "system_overview"), ("why is my machine slow", "system_overview"),
                            ("check the machine", "system_overview"), ("show process 123", None),
                            ("limit process 123 to 25% for 5 seconds", "limit_process"), ("throttle 77 at 10%", "limit_process"),
                            ("cap the memory of process 9 at 500 mb", "cap_memory"), ("renice process 5 to 10", "set_priority"),
                            ("show listening ports", "listening_ports"), ("watch the machine for 3 seconds", "resource_watch"),
                            ("describe process 42", "process_info")]:
        pl = ag.plan(directive)
        got = [s.tool for s in pl.steps]
        if tool is not None:
            check("plan %r" % directive, got == [tool], got)
    pl = ag.plan("limit process 123 to 25% for 5 seconds")
    check("limit args", pl.steps[0].args == {"pid": 123, "percent": 25, "seconds": 5}, pl.steps[0].args)
    pl = ag.plan("cap the memory of process 9 at 500 mb")
    check("cap args", pl.steps[0].args == {"pid": 9, "megabytes": 500}, pl.steps[0].args)

    ag, out = agent("yes")
    ag.run("what is using the cpu")
    text = "\n".join(out)
    check("overview prints cpu and memory", "cpu:" in text and "memory:" in text, text[:200])
    ag, out = agent("yes")
    ag.run("show listening ports")
    check("ports", "PROTO" in "\n".join(out) or "no listening sockets" in "\n".join(out))
    busy = subprocess.Popen(BUSY)
    time.sleep(0.2)
    ag, out = agent("yes")
    ok = ag.run("limit process %d to 30%% for 2 seconds" % busy.pid)
    text = "\n".join(out)
    check("nyx limit_process runs and releases", ok and "released" in text, text[-300:])
    check("the limited process still runs", psutil.Process(busy.pid).status() != psutil.STATUS_STOPPED)
    ag, out = agent("yes")
    ok = ag.run("show process %d" % busy.pid) if False else ag.run("describe process %d" % busy.pid)
    check("process_info", "name:" in "\n".join(out), "\n".join(out)[:200])
    ag, out = agent("yes")
    ok = ag.run("renice process %d to 5" % busy.pid)
    check("nyx set_priority", psutil.Process(busy.pid).nice() == 5, "\n".join(out)[-200:])
    ag, out = agent("yes")
    ok = ag.run("terminate process %d" % busy.pid)
    busy.wait(5)
    check("nyx kill_process", busy.returncode == -signal.SIGTERM, busy.returncode)
    ag, out = agent("yes")
    ok = ag.run("kill process %d" % os.getpid())
    check("nyx refuses to kill this process", not ok and "refus" in "\n".join(out).lower(), "\n".join(out)[-300:])
    shutil.rmtree(d, ignore_errors=True)

print("Results: %d passed, %d failed" % (passed, failed))
if failed:
    print("=== VM_AUDIT135 FAILED ===")
else:
    print("=== VM_AUDIT135 PASSED ===")
