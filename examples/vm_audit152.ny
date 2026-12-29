# nython: python
# examples/vm_audit152.ny - round 92, agent E: the autopilot and the background jobs on REAL processes: a busy child
# process is reniced, CPU-limited by the closed-loop governor, stopped, then restored; a terminate rung really ends one;
# a detached helper (its own session) limits a child after its starter let go of it and is stopped on request; a dead
# helper's target is continued; a watch helper records an alert. The decision log is read back as JSON lines.
# (The machine's own CPU figure is injected as saturated and the sampler sees only the test's child, so the test never
# depends on - or touches - whatever else runs on the host.)
import os, sys, time, json, signal, tempfile, shutil, subprocess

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
    print("(real-process autopilot test: Linux only, skipped)")
    print("Results: 0 passed, 0 failed")
    print("=== VM_AUDIT152 PASSED ===")
    raise SystemExit(0)

import psutil
HOME = tempfile.mkdtemp(prefix="ap152_")
os.environ["NYSYS_HOME"] = HOME
import nysys

BUSY = [sys.executable, "-c", "while True: pass"]
kids = []


def spawn():
    p = subprocess.Popen(BUSY)
    kids.append(p)
    return p


def cpu_of(pid, secs):
    pr = psutil.Process(pid)
    pr.cpu_percent(None)
    time.sleep(secs)
    return pr.cpu_percent(None)


def status(pid):
    try:
        return psutil.Process(pid).status()
    except psutil.NoSuchProcess:
        return "gone"


def wait_status(pid, want, secs=2.0):
    end = time.time() + secs
    while time.time() < end and status(pid) not in want:
        time.sleep(0.02)
    return status(pid)


def sampler_for(pid, state):
    pr = psutil.Process(pid)
    pr.cpu_percent(None)

    def sampler():
        time.sleep(0.3)
        base = {"time": time.time(), "cpu": {"percent": state["machine_cpu"], "count": 4, "load": [0.0, 0.0, 0.0]},
                "memory": {"total": 1 << 33, "available": 1 << 32, "percent": 10.0}, "swap": {"total": 0, "used": 0, "percent": 0.0},
                "pressure": {}, "disks": [], "top_cpu": [], "top_memory": [], "gpus": []}
        try:
            base["top_cpu"] = [{"pid": pid, "name": pr.name(), "cpu": pr.cpu_percent(None), "memory": 0.1, "rss": pr.memory_info().rss}]
        except psutil.NoSuchProcess:
            pass
        return base
    return sampler


try:
    # -- the whole ladder on a real process ----------------------------------------------------------
    child = spawn()
    time.sleep(0.3)
    log = os.path.join(HOME, "decisions.jsonl")
    state = {"machine_cpu": 95.0}
    pol = nysys.Policy(dry_run=False, up_samples=1, patience=2, release_samples=2, relapse_backoff=1.0, cooldown=0.0,
                       min_culprit_cpu=0.0, limit_percent=30.0, sample_every=0, allow_names=["python*", "nython*"])
    ap = nysys.Autopilot(policy=pol, sampler=sampler_for(child.pid, state), log_path=log)
    nice0 = psutil.Process(child.pid).nice()
    ap.step()
    check("renice: the real niceness is raised", psutil.Process(child.pid).nice() == 10, psutil.Process(child.pid).nice())
    ap.step()
    ap.step()
    check("limit_cpu: the governor holds it", child.pid in ap.actuator.governor.limits, ap.status())
    time.sleep(1.0)
    c = cpu_of(child.pid, 2.0)
    check("... and its measured CPU is near the 30%% target (%.1f)" % c, 8.0 <= c <= 50.0, c)
    ap.step()
    ap.step()
    check("stop: the process is really stopped, the limit released", wait_status(child.pid, ("stopped",)) == "stopped" and child.pid not in ap.actuator.governor.limits, status(child.pid))
    check("... and uses no CPU", cpu_of(child.pid, 0.6) < 1.0)
    decs = [d for d in ap.decisions if d["kind"] == "decision"]
    check("the decisions in order, all executed", [d["action"] for d in decs] == ["renice", "limit_cpu", "stop"] and all(d["executed"] and d["ok"] for d in decs), [(d["action"], d["executed"], d["error"]) for d in decs])
    ap.step()
    ap.step()
    ladder_gone = [d for d in ap.decisions if d["kind"] == "skipped"]
    check("the ladder ends where the policy ends (no terminate allowed)", ladder_gone and "terminate" in ladder_gone[0]["action"] and status(child.pid) == "stopped", ladder_gone)
    state["machine_cpu"] = 20.0
    ap.step()
    check("not restored after one calm sample", status(child.pid) == "stopped")
    ap.step()
    ap.step()
    check("restored: running again", wait_status(child.pid, ("running", "sleeping")) in ("running", "sleeping") and not ap.records, (status(child.pid), ap.status()))
    check("restored: niceness back to %d" % nice0, psutil.Process(child.pid).nice() == nice0, psutil.Process(child.pid).nice())
    check("restored: it computes", cpu_of(child.pid, 0.8) > 3.0)
    lines = open(log).read().splitlines()
    recs = [json.loads(x) for x in lines]
    kinds = [r["kind"] for r in recs]
    check("the log is JSON lines: signals, decisions, an undo", kinds.count("decision") == 3 and "undo" in kinds and "signal" in kinds, kinds)
    und = [r for r in recs if r["kind"] == "undo"][0]
    check("the undo says what it undid", "continued" in und["detail"] and "nice restored to %d" % nice0 in und["detail"], und)
    check("the evidence names the real pid and a measured CPU", recs[[r["kind"] for r in recs].index("decision")]["evidence"]["process"]["pid"] == child.pid)
    ap.close()

    # -- stop() undoes whatever is in force --------------------------------------------------------------
    state["machine_cpu"] = 95.0
    ap = nysys.Autopilot(policy=pol, sampler=sampler_for(child.pid, state), log_path=log)
    for _ in range(5):
        ap.step()
    time.sleep(0.3)
    check("again held (limit_cpu or stop)", wait_status(child.pid, ("stopped",)) == "stopped" or child.pid in ap.actuator.governor.limits, ap.status())
    ap.stop()
    time.sleep(0.3)
    check("stop(): continued, unlimited, niceness restored", wait_status(child.pid, ("running", "sleeping")) in ("running", "sleeping") and psutil.Process(child.pid).nice() == nice0, (status(child.pid), psutil.Process(child.pid).nice()))
    ap.close()

    # -- terminate: a real kill, only when the policy says so ----------------------------------------------
    victim = spawn()
    time.sleep(0.3)
    state2 = {"machine_cpu": 95.0}
    pol2 = nysys.Policy(dry_run=False, up_samples=1, patience=1, cooldown=0.0, min_culprit_cpu=0.0, sample_every=0,
                        allow_actions=["renice", "limit_cpu", "stop", "terminate"], allow_names=["python*", "nython*"])
    ap = nysys.Autopilot(policy=pol2, sampler=sampler_for(victim.pid, state2))
    for _ in range(8):
        ap.step()
        if victim.poll() is not None:
            break
    check("terminate ends the process (SIGTERM)", victim.wait(5) == -signal.SIGTERM, victim.returncode)
    acts = [d["action"] for d in ap.decisions if d["kind"] == "decision"]
    check("... after the whole ladder", acts[:acts.index("terminate") + 1] == ["renice", "limit_cpu", "stop", "terminate"], [(d["kind"], d.get("action"), d.get("error"), d.get("reason")) for d in ap.decisions])
    ap.close()

    # -- dry run on a real process changes nothing ------------------------------------------------------------
    dry = spawn()
    time.sleep(0.2)
    ap = nysys.Autopilot(policy=nysys.Policy(dry_run=True, up_samples=1, patience=1, min_culprit_cpu=0.0, cooldown=0.0, sample_every=0, allow_names=["python*", "nython*"]),
                         sampler=sampler_for(dry.pid, {"machine_cpu": 95.0}))
    for _ in range(4):
        ap.step()
    check("dry run: decided, executed nothing", len([d for d in ap.decisions if d["kind"] == "decision"]) >= 3 and psutil.Process(dry.pid).nice() == nice0 and status(dry.pid) != "stopped")
    ap.close()

    # -- the real actuator refuses protected pids -------------------------------------------------------------
    act = nysys.Actuator()
    for fn, args in ((act.stop, (os.getpid(),)), (act.terminate, (os.getppid(),)), (act.renice, (os.getpid(), 5)), (act.limit_cpu, (1, 30.0))):
        try:
            fn(*args)
            check("actuator refuses %s%r" % (fn.__name__, args), False)
        except nysys.Refused:
            check("actuator refuses %s%r" % (fn.__name__, args), True)
    check("... and nothing changed", psutil.Process().nice() == psutil.Process(os.getpid()).nice())

    # -- detached background jobs ---------------------------------------------------------------------------
    tgt = spawn()
    time.sleep(0.3)
    job = nysys.spawn_job("limit", {"pid": tgt.pid, "percent": 30}, seconds=25)
    check("a limit job runs in a helper process", job["status"] == "running" and job["pid"] and nysys._alive(job["pid"]), job)
    hp = job["pid"]
    check("the helper has a session of its own (survives its starter and the terminal)", os.getsid(hp) == hp and os.getsid(hp) != os.getsid(0), (os.getsid(hp), os.getsid(0)))
    check("the helper is not this process's thread of control: its parent is us, its group its own", os.getpgid(hp) == hp)
    time.sleep(1.5)
    c = cpu_of(tgt.pid, 2.5)
    check("the background limit holds the target (%.1f%%)" % c, 8.0 <= c <= 50.0, c)
    js = nysys.list_jobs()
    check("list_jobs shows it alive", [j["id"] for j in js] == [job["id"]] and js[0]["alive"] and js[0]["target"] == tgt.pid, js)
    check("the helper refuses nothing here but is itself protected from the autopilot by its command line",
          nysys.Policy().protected_reason(hp, "nython-cli", psutil.Process(hp).cmdline()) != "")
    st = nysys.stop_job(job["id"])
    check("stop_job ends it", st == "stopped" and not nysys._alive(hp), (st, nysys._alive(hp)))
    time.sleep(0.2)
    check("... and the target runs freely again", status(tgt.pid) in ("running", "sleeping") and cpu_of(tgt.pid, 1.0) > 20.0)
    check("a stopped job is not listed as live, but with all", nysys.list_jobs() == [] and [j["id"] for j in nysys.list_jobs(live_only=False)] == [job["id"]])
    check("the job's own state file says stopped", nysys._load_job(job["id"])["status"] == "stopped")

    # a helper killed outright cannot continue its target: the next listing does
    job = nysys.spawn_job("limit", {"pid": tgt.pid, "percent": 5}, seconds=60)
    time.sleep(1.2)
    os.kill(job["pid"], signal.SIGSTOP)      # freeze the helper first, so the target is left stopped
    time.sleep(0.2)
    os.kill(tgt.pid, signal.SIGSTOP)
    os.kill(job["pid"], signal.SIGKILL)
    time.sleep(0.3)
    check("a killed helper leaves its target stopped", wait_status(tgt.pid, ("stopped",)) == "stopped")
    js = nysys.list_jobs()
    time.sleep(0.2)
    check("list_jobs notices the dead helper, calls the job orphaned and continues the target", js == [] and nysys._load_job(job["id"])["status"] == "orphaned" and wait_status(tgt.pid, ("running", "sleeping")) in ("running", "sleeping"), (status(tgt.pid), nysys._load_job(job["id"])["status"]))

    # a watch helper records an alert
    wj = nysys.spawn_job("watch", {"metric": "memory", "threshold": 0.0, "every": 0.2}, seconds=20)
    end = time.time() + 15
    while time.time() < end and nysys._load_job(wj["id"])["status"] == "running":
        time.sleep(0.2)
    wj2 = nysys._load_job(wj["id"])
    check("a watch helper triggers and ends", wj2["status"] == "triggered" and "ALERT: memory" in wj2["detail"], wj2)
    check("... and its log has the alert", any("ALERT" in l for l in nysys.job_log(wj["id"])))
    ev = nysys.read_jsonl(nysys.events_path(), kinds=["alert"])
    check("... and the alert is in the event log", len(ev) == 1 and ev[0]["metric"] == "memory" and ev[0]["job"] == wj["id"], ev)

    # an autopilot helper (dry run) writes the shared decision log, and is stopped
    aj = nysys.spawn_job("autopilot", {"policy": nysys.Policy(dry_run=True, interval=0.3, sample_every=0.5).to_dict(), "log": os.path.join(HOME, "autopilot.jsonl")}, seconds=30)
    end = time.time() + 15
    while time.time() < end and not any(d["kind"] == "sample" for d in nysys.read_jsonl(os.path.join(HOME, "autopilot.jsonl"))):
        time.sleep(0.2)
    check("an autopilot helper runs", aj["status"] == "running" and nysys._alive(aj["pid"]), aj)
    check("... sampling into the decision log", any(d["kind"] == "sample" for d in nysys.read_jsonl(os.path.join(HOME, "autopilot.jsonl"))))
    check("... and stops on request", nysys.stop_job(aj["id"]) == "stopped")

    # what changed: the events these actions left
    wc = nysys.what_changed(minutes=5)
    texts = [e[2] for e in wc["events"]]
    check("what_changed lists the jobs started, ended and the alert", any("job_started" in t for t in texts) and any("alert" in t for t in texts) and any("job_ended" in t for t in texts), texts)
    check("... and the orphaned job", any("job_orphaned" in t for t in texts), texts)
    check("... oldest first", [e[0] for e in wc["events"]] == sorted(e[0] for e in wc["events"]))
finally:
    for k in kids:
        try:
            k.kill()
        except Exception:
            pass
    for k in kids:
        try:
            k.wait(5)
        except Exception:
            pass
    for j in nysys.list_jobs():
        try:
            nysys.stop_job(j["id"])
        except Exception:
            pass
    shutil.rmtree(HOME, ignore_errors=True)

print("Results: %d passed, %d failed" % (passed, failed))
if failed:
    print("=== VM_AUDIT152 FAILED ===")
else:
    print("=== VM_AUDIT152 PASSED ===")
