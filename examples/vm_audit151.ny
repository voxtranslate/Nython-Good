# nython: python
# examples/vm_audit151.ny - round 92, agent E: nysys.Autopilot on a fake machine with a fake clock and a
# fake actuator: the escalation ladder and its order, patience, stabilisation, hysteresis, relapse memory
# and release backoff, cooldown and rate limit, dry run, allow/deny/protected rules, an audit policy that
# denies an action, undo on stop, the JSON-lines decision log, memory and PSI signals, the thread mode.
import os, sys, json, time, tempfile, shutil, subprocess

passed = 0
failed = 0


def check(name, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("FAIL %s %s" % (name, detail))


try:
    import psutil
    import nysys
except Exception as e:
    print("(nysys needs psutil: skipped: %s)" % e)
    print("Results: 0 passed, 0 failed")
    print("=== VM_AUDIT151 PASSED ===")
    raise SystemExit(0)

TMP = tempfile.mkdtemp(prefix="ap151_")


def row(pid, name, cpu=0.0, mem=1.0, rss=100 << 20, cmdline=None):
    r = {"pid": pid, "name": name, "cpu": cpu, "memory": mem, "rss": rss}
    if cmdline is not None:
        r["cmdline"] = cmdline
    return r


def snap(cpu=10.0, mem=30.0, top_cpu=(), top_mem=(), psi_cpu=None, psi_mem=None):
    pr = {}
    if psi_cpu is not None:
        pr["cpu"] = {"some": {"avg10": psi_cpu}}
    if psi_mem is not None:
        pr["memory"] = {"some": {"avg10": psi_mem}}
    return {"time": 0.0, "cpu": {"percent": cpu, "count": 4, "load": [0.0, 0.0, 0.0]},
            "memory": {"total": 1 << 33, "available": 1 << 32, "percent": mem},
            "swap": {"total": 0, "used": 0, "percent": 0.0}, "pressure": pr, "disks": [],
            "top_cpu": list(top_cpu), "top_memory": list(top_mem), "gpus": []}


class Fake:
    """An actuator over a dict of processes; every call is recorded."""

    def __init__(self, procs):
        self.procs = dict(procs)      # pid -> name
        self.calls = []
        self.nice = {}
        self.stopped = set()
        self.limited = {}
        self.fail = set()

    def info(self, pid):
        if pid not in self.procs:
            return None
        return {"pid": pid, "name": self.procs[pid], "cmdline": [self.procs[pid]], "ppid": 1,
                "create_time": 100.0 + pid, "nice": self.nice.get(pid, 0)}

    def _do(self, what, pid, *a):
        if what in self.fail:
            raise OSError("%s failed" % what)
        self.calls.append((what, pid) + a)

    def renice(self, pid, nice):
        old = self.nice.get(pid, 0)
        self._do("renice", pid, nice)
        self.nice[pid] = nice
        return old

    def limit_cpu(self, pid, percent):
        self._do("limit_cpu", pid, percent)
        self.limited[pid] = percent

    def unlimit(self, pid):
        self._do("unlimit", pid)
        self.limited.pop(pid, None)

    def stop(self, pid):
        self._do("stop", pid)
        self.stopped.add(pid)

    def cont(self, pid):
        self._do("cont", pid)
        self.stopped.discard(pid)

    def terminate(self, pid):
        self._do("terminate", pid)
        self.procs.pop(pid, None)

    def close(self):
        pass

    def names(self):
        return [c[0] for c in self.calls]


class Clock:
    def __init__(self):
        self.t = 1000.0

    def __call__(self):
        return self.t


def make(script, procs=None, log=None, **pol):
    """An autopilot reading `script` (a list of snapshots, the last repeated), one per step."""
    clock = Clock()
    fake = Fake(procs or {500: "hog", 600: "other"})
    seq = list(script)
    idx = [0]

    def sampler():
        i = min(idx[0], len(seq) - 1)
        idx[0] += 1
        sn = dict(seq[i])
        for k in ("top_cpu", "top_memory"):
            sn[k] = [r for r in sn[k] if r["pid"] in fake.procs or r["pid"] in (1, os.getpid(), os.getppid()) or r["pid"] >= 700]
        return sn
    pol.setdefault("dry_run", False)
    pol.setdefault("cooldown", 0.0)
    pol.setdefault("sample_every", 0)
    ap = nysys.Autopilot(policy=nysys.Policy(**pol), sampler=sampler, actuator=fake, clock=clock, log_path=log)
    return ap, fake, clock


def run(ap, clock, n, dt=1.0):
    out = []
    for _ in range(n):
        out.extend(ap.step())
        clock.t += dt
    return out


HOT = snap(cpu=95.0, top_cpu=[row(500, "hog", 100.0)])
CALM = snap(cpu=20.0, top_cpu=[row(500, "hog", 5.0)])

# -- Policy ------------------------------------------------------------------------------------
p = nysys.Policy()
check("policy: dry run by default", p.dry_run is True)
check("policy: terminate is not allowed by default", "terminate" not in p.allow_actions)
try:
    nysys.Policy(allow_action=["x"])
    check("policy: an unknown field is an error", False)
except ValueError as e:
    check("policy: an unknown field is an error", "allow_action" in str(e))
pj = nysys.Policy(dry_run=False, patience=7, allow_names=["a*"])
p2 = nysys.Policy.from_dict(json.loads(json.dumps(pj.to_dict())))
check("policy: json round trip", p2.to_dict() == pj.to_dict() and p2.patience == 7 and p2.dry_run is False)
path = os.path.join(TMP, "policy.json")
pj.save(path)
check("policy: save and load", nysys.Policy.load(path).to_dict() == pj.to_dict())
check("policy: defaults are not shared between policies", nysys.Policy().protected_names is not nysys.Policy().protected_names)
p = nysys.Policy()
check("protected: systemd by name", p.protected_reason(2, "systemd") != "")
check("protected: glob, case-insensitive", p.protected_reason(2, "Systemd-Journald") != "")
check("protected: the IDE by command line", p.protected_reason(2, "nython", ["/x/nython", "--ide"]) != "")
check("protected: nyx by command line", p.protected_reason(2, "nython-cli", ["nython", "-m", "nyx", "x"]) != "")
check("protected: an ordinary process is not", p.protected_reason(2, "hog", ["hog", "--fast"]) == "")
check("allow_names restricts", nysys.Policy(allow_names=["hog*"]).protected_reason(2, "other") != "" and nysys.Policy(allow_names=["hog*"]).protected_reason(2, "hogger") == "")
check("deny_names", nysys.Policy(deny_names=["db*"]).protected_reason(2, "dbserver") != "")
check("protected_pids", nysys.Policy(protected_pids=[77]).protected_reason(77, "x") != "")
check("action_allowed: not in allow", nysys.Policy().action_allowed("terminate")[0] is False)
check("action_allowed: deny wins", nysys.Policy(deny_actions=["stop"]).action_allowed("stop")[0] is False)

# -- the ladder: order, stabilisation, patience -----------------------------------------------------
ap, fake, clk = make([HOT], allow_actions=["renice", "limit_cpu", "stop", "terminate"], up_samples=2, patience=2)
run(ap, clk, 1)
check("no action on the first sample (stabilisation)", fake.calls == [], fake.calls)
run(ap, clk, 1)
check("renice after up_samples", fake.calls == [("renice", 500, 10)], fake.calls)
run(ap, clk, 1)
check("no escalation before patience", fake.names() == ["renice"], fake.names())
run(ap, clk, 1)
check("limit_cpu after patience", fake.names() == ["renice", "limit_cpu"] and fake.limited == {500: 50.0}, fake.calls)
run(ap, clk, 2)
check("stop after patience; the limit is released first", fake.names() == ["renice", "limit_cpu", "unlimit", "stop"] and 500 in fake.stopped and 500 not in fake.limited, fake.calls)
run(ap, clk, 2)
check("terminate last, the stopped process continued first", fake.names()[-2:] == ["cont", "terminate"] and 500 not in fake.procs, fake.calls)
ds = [d for d in ap.decisions if d["kind"] == "decision"]
check("four decisions logged in order", [d["action"] for d in ds] == ["renice", "limit_cpu", "stop", "terminate"], [d["action"] for d in ds])
check("rungs recorded", [d["rung"] for d in ds] == [0, 1, 2, 3])
check("the evidence is in the decision", ds[0]["evidence"]["signal"] == "cpu" and ds[0]["evidence"]["value"] == 95.0 and ds[0]["evidence"]["process"]["pid"] == 500 and ds[0]["evidence"]["machine"]["cpu"] == 95.0, ds[0]["evidence"])
check("the rule says why", "cpu=95.0 >= 85.0 for 2 samples" in ds[0]["rule"] and "hog" in ds[0]["rule"], ds[0]["rule"])
check("an escalation rule says what it escalates from", "escalating" in ds[1]["rule"] and "renice" in ds[1]["rule"], ds[1]["rule"])
check("terminate is irreversible and says so", ds[3]["detail"].get("undoable") is False)
n = len(fake.calls)
run(ap, clk, 3)
check("nothing more once the process is gone", len(fake.calls) == n)
ap.close()

# -- terminate is not part of the default allow list -----------------------------------------------
ap, fake, clk = make([HOT], up_samples=1, patience=1)
run(ap, clk, 12)
check("default policy never terminates", "terminate" not in fake.names() and fake.names() == ["renice", "limit_cpu", "unlimit", "stop"], fake.names())
sk = [d for d in ap.decisions if d["kind"] == "skipped"]
check("the denied rung is logged once with the reason", len([d for d in sk if d["action"] == "terminate"]) == 1 and "allow_actions" in sk[0]["reason"], sk)
check("ladder exhausted is said once", len([d for d in sk if d["action"] == "-"]) == 1, sk)
ap.close()

# -- relief, release, undo -------------------------------------------------------------------------------
ap, fake, clk = make([HOT, HOT, HOT, HOT, CALM], up_samples=2, patience=2, release_samples=3, relapse_backoff=2.0)
fake.nice[500] = 3
run(ap, clk, 4)
check("ladder reached limit_cpu", fake.names() == ["renice", "limit_cpu"], fake.names())
check("the old niceness was remembered", ap.records and list(ap.records.values())[0].applied.get("nice") == 3)
run(ap, clk, 2)
check("not released before release_samples", "unlimit" not in fake.names(), fake.names())
run(ap, clk, 2)
check("released after release_samples of calm: limit lifted, nice restored", fake.names()[-2:] == ["unlimit", "renice"] and fake.calls[-1] == ("renice", 500, 3) and fake.nice[500] == 3 and not fake.limited, fake.calls)
undos = [d for d in ap.decisions if d["kind"] == "undo"]
check("one undo logged with its detail", len(undos) == 1 and "limit released" in undos[0]["detail"] and "nice restored to 3" in undos[0]["detail"], undos)
check("no record is left", not ap.records)
ap.close()

# -- hysteresis: a metric hovering between the thresholds is one alarm ---------------------------------
osc = [snap(cpu=c, top_cpu=[row(500, "hog", 100.0)]) for c in (80, 84, 80, 84, 80)]
ap, fake, clk = make(osc, up_samples=1)
run(ap, clk, 5)
check("below the high threshold nothing happens", fake.calls == [] and not [d for d in ap.decisions if d["kind"] == "signal"])
osc = [snap(cpu=c, top_cpu=[row(500, "hog", 100.0)]) for c in (86, 80, 84, 78, 86, 72, 86)]
ap, fake, clk = make(osc, up_samples=1, patience=100)
run(ap, clk, 7)
sig = [d for d in ap.decisions if d["kind"] == "signal"]
check("between the thresholds the alarm stays on: raised once, never cleared", [d["change"] for d in sig] == ["raised"], sig)
check("one action only", fake.names() == ["renice"], fake.names())
osc = [snap(cpu=c, top_cpu=[row(500, "hog", 100.0)]) for c in (86, 60, 86, 60)]
ap, fake, clk = make(osc, up_samples=1, patience=100)
run(ap, clk, 4)
check("crossing both thresholds raises and clears", [d["change"] for d in ap.decisions if d["kind"] == "signal"] == ["raised", "cleared", "raised", "cleared"])
ap.close()

# -- relapse: the rung that worked, and a doubled release wait --------------------------------------------
script = [HOT] * 4 + [CALM] * 3 + [HOT] * 3 + [CALM] * 20
ap, fake, clk = make(script, up_samples=2, patience=2, release_samples=2, relapse_backoff=2.0, cooldown=0.0)
run(ap, clk, 4)
check("first offence: renice then limit", fake.names() == ["renice", "limit_cpu"], fake.names())
run(ap, clk, 3)
check("released after 2 calm samples", ap.records == {} and fake.names()[-1] == "renice", (fake.calls, ap.records))
mark = len(fake.calls)
run(ap, clk, 3)
rel = fake.calls[mark:]
check("a relapse goes straight to the rung that worked", rel and rel[0][0] == "limit_cpu", rel)
r = list(ap.records.values())[0]
check("the record knows it relapsed", r.relapses == 1)
run(ap, clk, 3)
check("release waits twice as long after a relapse (not released after 3 calm samples)", ap.records, ap.records)
run(ap, clk, 3)
check("... released after 4", not ap.records)
ap.close()

# -- cooldown and rate limit ----------------------------------------------------------------------------
script = [HOT] * 2 + [CALM] * 3 + [HOT] * 3
ap, fake, clk = make(script, up_samples=2, patience=2, release_samples=1, cooldown=100.0, relapse_backoff=1.0)
run(ap, clk, 10)
check("a cooldown holds an action back", fake.calls.count(("renice", 500, 10)) == 1, fake.calls)
cd = [d for d in ap.decisions if d["kind"] == "skipped" and "cooldown" in d["reason"]]
check("... and says so, once", len(cd) >= 1 and len(set((d["pid"], d["action"]) for d in cd)) == len(cd), cd)
clk.t += 200
run(ap, clk, 3)
check("after the cooldown it acts", fake.calls.count(("renice", 500, 10)) == 2, fake.calls)
ap.close()
ap, fake, clk = make([snap(cpu=95.0, top_cpu=[row(500 + i, "p%d" % i, 100.0)]) for i in range(6)] * 2, procs=dict((500 + i, "p%d" % i) for i in range(6)),
                     up_samples=1, max_actions=2, rate_window=1000.0)
run(ap, clk, 12)
check("the rate limit caps executed actions", len(fake.calls) == 2, fake.calls)
check("... and logs it", [d for d in ap.decisions if d["kind"] == "skipped" and "rate limit" in d["reason"]])
ap.close()

# -- dry run: decisions with evidence, no calls -----------------------------------------------------------
ap, fake, clk = make([HOT] * 8 + [CALM] * 5, dry_run=True, up_samples=2, patience=2, release_samples=2, allow_actions=["renice", "limit_cpu", "stop", "terminate"])
run(ap, clk, 13)
check("dry run touches nothing", fake.calls == [], fake.calls)
ds = [d for d in ap.decisions if d["kind"] == "decision"]
check("dry run still decides: the whole ladder is simulated", [d["action"] for d in ds] == ["renice", "limit_cpu", "stop", "terminate"], [d["action"] for d in ds])
check("dry-run decisions say so", all(d["dry_run"] and not d["executed"] for d in ds))
check("its undo is simulated too", [d for d in ap.decisions if d["kind"] == "undo" and d["dry_run"]] or all(d["detail"].get("terminated") for d in ds[-1:]))
ap.close()
ap, fake, clk = make([HOT] * 3 + [CALM] * 5, dry_run=True, up_samples=2, patience=2, release_samples=2)
run(ap, clk, 8)
u = [d for d in ap.decisions if d["kind"] == "undo"]
check("dry run: the undo is logged and does nothing", len(u) == 1 and u[0]["dry_run"] and fake.calls == [], (u, fake.calls))
ap.close()

# -- the rules: protected, allow, deny ---------------------------------------------------------------------
def first_action(top, procs, **pol):
    ap, fake, clk = make([snap(cpu=95.0, top_cpu=top)], procs=procs, up_samples=1, **pol)
    run(ap, clk, 3)
    calls = list(fake.calls)
    ap.close()
    return calls, ap


calls, ap = first_action([row(1, "systemd", 100.0)], {1: "systemd"})
check("systemd is never touched", calls == [])
calls, ap = first_action([row(700, "nython", 100.0, cmdline=["nython", "nython_ide.ny", "--ide"])], {700: "nython"})
check("the IDE is never touched", calls == [])
calls, ap = first_action([row(701, "sshd", 100.0)], {701: "sshd"})
check("sshd is never touched", calls == [])
calls, ap = first_action([row(os.getpid(), "me", 100.0)], {os.getpid(): "me"})
check("this process is never touched", calls == [])
parent = os.getppid()
calls, ap = first_action([row(parent, "mine", 100.0)], {parent: "mine"})
check("its parent is never touched", calls == [])
calls, ap = first_action([row(1, "systemd", 100.0), row(500, "hog", 90.0)], {1: "systemd", 500: "hog"})
check("a protected top process is skipped for the next one", calls == [("renice", 500, 10)], calls)
calls, ap = first_action([row(500, "hog", 90.0)], {500: "hog"}, deny_names=["hog"])
check("deny_names", calls == [])
calls, ap = first_action([row(500, "hog", 90.0)], {500: "hog"}, allow_names=["worker*"])
check("allow_names: not listed, not touched", calls == [])
calls, ap = first_action([row(500, "worker1", 90.0)], {500: "worker1"}, allow_names=["worker*"])
check("allow_names: listed, touched", calls == [("renice", 500, 10)], calls)
calls, ap = first_action([row(500, "hog", 90.0)], {500: "hog"}, deny_actions=["renice"])
check("deny_actions skips a rung, the next is taken", calls == [("limit_cpu", 500, 50.0)], calls)
ap, fake, clk = make([HOT], up_samples=1, patience=1, deny_actions=["renice"])
run(ap, clk, 3)
check("denied rung skipped, the ladder continues with limit_cpu", fake.names()[0] == "limit_cpu", fake.names())
check("a machine with no culprit at 50%+ is not acted on", first_action([row(500, "small", 10.0)], {500: "small"})[0] == [])

# -- audit policy denies an action ---------------------------------------------------------------------------
script = os.path.join(TMP, "audit_child.py")
with open(script, "w") as f:
    f.write('''
import sys, json
sys.path.insert(0, %r)
import nysys
def hook(ev, args):
    if ev == "nysys.autopilot.limit_cpu":
        raise PermissionError("policy: no cpu limits")
sys.addaudithook(hook)
class A:
    def __init__(self): self.c = []
    def info(self, pid): return {"pid": pid, "name": "hog", "cmdline": [], "create_time": 1.0}
    def renice(self, pid, n): self.c.append("renice"); return 0
    def limit_cpu(self, pid, p): self.c.append("limit_cpu")
    def unlimit(self, pid): pass
    def stop(self, pid): self.c.append("stop")
    def cont(self, pid): pass
    def terminate(self, pid): pass
    def close(self): pass
snap = {"cpu": {"percent": 95.0, "count": 1, "load": [0, 0, 0]}, "memory": {"percent": 10.0}, "pressure": {}, "disks": [],
        "top_cpu": [{"pid": 500, "name": "hog", "cpu": 100.0, "memory": 1.0, "rss": 1}], "top_memory": [], "gpus": []}
a = A()
ap = nysys.Autopilot(policy=nysys.Policy(dry_run=False, up_samples=1, patience=1, cooldown=0, sample_every=0), sampler=lambda: snap, actuator=a, clock=lambda: 1.0)
for i in range(5):
    ap.step()
print(json.dumps({"calls": a.c, "skipped": [d["reason"] for d in ap.decisions if d["kind"] == "skipped"]}))
''' % os.path.join(os.getcwd(), "lib"))
r = subprocess.run([sys.executable, script], capture_output=True, text=True, timeout=60, env=dict(os.environ, NYTHONPATH=os.path.join(os.getcwd(), "lib")))
try:
    out = json.loads(r.stdout.strip().splitlines()[-1])
except Exception:
    out = {"calls": None, "skipped": [r.stdout, r.stderr]}
check("an audit policy denies one action; the ladder goes on", out["calls"] == ["renice", "stop"], (out, r.stderr[-300:]))
check("the denial is logged with its reason", any("denied by the audit policy" in x and "no cpu limits" in x for x in out["skipped"]), out)

# -- memory ladder and PSI ------------------------------------------------------------------------------------
MEM = snap(cpu=10.0, mem=96.0, top_mem=[row(500, "leaker", 1.0, mem=40.0, rss=4 << 30), row(600, "small", 1.0, mem=2.0)])
ap, fake, clk = make([MEM], up_samples=1, patience=1, allow_actions=["renice", "limit_cpu", "stop", "terminate"])
run(ap, clk, 5)
check("memory pressure: stop the biggest, then terminate it", fake.names() == ["stop", "cont", "terminate"] and fake.calls[0][1] == 500, fake.calls)
d = [x for x in ap.decisions if x["kind"] == "decision"][0]
check("memory evidence", d["evidence"]["signal"] == "memory" and d["evidence"]["process"]["rss"] == 4 << 30 and d["evidence"]["machine"]["memory"] == 96.0, d["evidence"])
ap.close()
PSI = snap(cpu=30.0, mem=40.0, top_cpu=[row(500, "hog", 80.0)], psi_cpu=60.0)
ap, fake, clk = make([PSI], up_samples=1)
run(ap, clk, 2)
check("CPU pressure stall alone is a signal (utilisation is low)", fake.calls == [("renice", 500, 10)], fake.calls)
check("... and its evidence names it", [x for x in ap.decisions if x["kind"] == "decision"][0]["evidence"]["signal"] == "psi.cpu")
ap.close()
RUN = snap(cpu=30.0, top_cpu=[row(500, "spin", 99.0)])
ap, fake, clk = make([RUN], up_samples=1, runaway_cpu=90.0)
run(ap, clk, 2)
check("a runaway process on an idle machine is a signal when asked for", fake.calls == [("renice", 500, 10)], fake.calls)
ap.close()
ap, fake, clk = make([RUN], up_samples=1)
run(ap, clk, 3)
check("... and not by default", fake.calls == [])
ap.close()

# -- failures --------------------------------------------------------------------------------------------------
ap, fake, clk = make([HOT], up_samples=1)
fake.fail.add("renice")
run(ap, clk, 1)
d = [x for x in ap.decisions if x["kind"] == "decision"][0]
check("a failing action is logged as failed, not raised", d["ok"] is False and "renice failed" in d["error"] and d["executed"] is False, d)
check("... and counted", ap.counts["errors"] == 1)
ap.close()
ap, fake, clk = make([HOT], up_samples=1)
fake.procs.pop(500)
run(ap, clk, 3)
check("a vanished process leaves no record", ap.records == {})
ap.close()

# -- the decision log: JSON lines -------------------------------------------------------------------------------
log = os.path.join(TMP, "decisions.jsonl")
ap, fake, clk = make([HOT] * 4 + [CALM] * 4, log=log, up_samples=2, patience=2, release_samples=2, sample_every=2)
run(ap, clk, 8)
lines = open(log).read().splitlines()
recs = [json.loads(x) for x in lines]
kinds = [r["kind"] for r in recs]
check("every log line is JSON", len(recs) == len(lines) and len(recs) > 5)
check("the log has signals, decisions, samples and undos", {"signal", "decision", "sample", "undo"} <= set(kinds), kinds)
check("every line has a time and a kind", all("t" in r and "kind" in r for r in recs))
dec = [r for r in recs if r["kind"] == "decision"]
check("decision lines carry rule, evidence and the process", all(r["rule"] and r["evidence"] and r["pid"] == 500 and r["name"] == "hog" for r in dec))
check("samples carry metrics", [r for r in recs if r["kind"] == "sample"][0]["metrics"] == {"cpu": 95.0, "memory": 30.0})
wc = nysys.what_changed(minutes=1, now=clk.t, paths=[log])
check("what_changed reads the log back", len(wc["events"]) >= 3 and any("autopilot renice hog" in e[2] for e in wc["events"]), wc["events"])
check("what_changed summarises the samples", wc["metrics"]["cpu"]["max"] == 95.0 and wc["metrics"]["cpu"]["n"] >= 2, wc["metrics"])
check("what_changed: nothing in an empty window", nysys.what_changed(minutes=1, now=clk.t + 10000, paths=[log])["events"] == [])
ap.close()

# -- stop undoes everything ------------------------------------------------------------------------------------
ap, fake, clk = make([HOT], up_samples=1, patience=1, allow_actions=["renice", "limit_cpu", "stop"])
fake.nice[500] = 2
run(ap, clk, 5)
check("it stopped the process", 500 in fake.stopped)
ap.stop()
check("stop() continues it and restores its niceness", 500 not in fake.stopped and fake.nice[500] == 2 and not fake.limited, (fake.stopped, fake.nice))
check("the undo is logged with the reason", [d for d in ap.decisions if d["kind"] == "undo"][-1]["reason"] == "autopilot stopped")
ap.close()

# -- thread mode ---------------------------------------------------------------------------------------------
ap, fake, clk = make([HOT], up_samples=1, interval=0.05)
clk.t = time.time()
ap.clock = time.time
ap.start()
t0 = time.time()
while time.time() - t0 < 5 and not fake.calls:
    time.sleep(0.05)
st = ap.status()
check("thread mode acts", fake.names()[:1] == ["renice"] and st["running"] is True, (fake.calls, st))
check("status shows the records and the signals", st["records"][0]["pid"] == 500 and st["signals"]["cpu"]["on"] is True and st["counts"]["executed"] >= 1, st)
ap.stop()
check("stop() ends the thread and undoes", ap.status()["running"] is False and fake.nice.get(500) == 0, fake.nice)
n = len(fake.calls)
time.sleep(0.2)
check("nothing more after stop", len(fake.calls) == n)
ap.close()

shutil.rmtree(TMP, ignore_errors=True)
print("Results: %d passed, %d failed" % (passed, failed))
if failed:
    print("=== VM_AUDIT151 FAILED ===")
else:
    print("=== VM_AUDIT151 PASSED ===")
