# nython: module    (import it by name: it runs in a module scope of its own)
# nython: python    (Python's binding rule: a name a function binds is its local - round 85)
# lib/nysys.ny - what the AI agents see of the machine, and how they act on it
# (round 91, part 3).  Written in the subset CPython runs too; it needs psutil
# (lib/psutil.ny, or the real one) and nothing else.
#
#     import nysys
#     mon = nysys.ResourceMonitor();  mon.poll()          # alerts, as data
#     nysys.snapshot()                                     # one JSON-able dict
#     gov = nysys.Governor(); gov.limit_cpu(pid, 30)       # cpulimit, closed loop
#     gov.cap_memory(pid, 2 << 30, action="term")          # RSS ceiling
#     nysys.advise(nysys.snapshot())                       # suggested actions
#
# Where the ideas come from (each is a published technique, here composed):
#
#  * Detection: an EWMA control chart (Roberts 1959; Lucas & Saccucci 1990)
#    with an exponentially weighted variance (Finch 2009), one chart per
#    metric, and a Schmitt-trigger (two-threshold) alarm so a metric that
#    hovers at the limit raises one alert, not a stream.
#  * Pressure, not utilisation: Linux's pressure stall information (PSI,
#    Weiner, "PSI - Pressure Stall Information", kernel 4.20; the signal
#    Facebook's oomd acts on) says when work is *waiting*, which a CPU or
#    memory percentage does not.  The monitor reads /proc/pressure/*.
#  * Actuation: SIGSTOP/SIGCONT duty cycling (the cpulimit technique) with the
#    duty cycle chosen by a PI controller with back-calculation anti-windup
#    (Astrom & Hagglund, PID Controllers, 1995) over the measured CPU time of
#    the whole process tree, instead of cpulimit's open-loop slices - the
#    achieved rate converges to the target whatever the machine's load.
#  * Safety is part of the design, not a flag: pid 1, this process and its
#    ancestors are refused; every stopped process is continued when its limit
#    is released, when the governor closes, and at interpreter exit.
#
# The controllers (`Ewma`, `Schmitt`, `PI`) are pure and are tested without a
# machine (vm_audit134); the governor takes its clock/sleep as parameters.

import os
import sys
import time
import json
import signal
import atexit
import collections

try:
    import psutil
except ImportError:
    psutil = None


class Refused(Exception):
    """The action would touch a process nysys never touches."""


def _need_psutil():
    if psutil is None:
        raise ImportError("nysys needs psutil (lib/psutil.ny)")
    return psutil


# ── pure controllers ─────────────────────────────────────────────────────────

class Ewma:
    """An EWMA control chart: mean and variance both exponentially weighted
    (Finch 2009's incremental form).  `update(x)` returns the z-score of x
    against the history *before* x, or None while warming up."""

    def __init__(self, alpha=0.2, warmup=5):
        self.alpha = alpha
        self.warmup = warmup
        self.n = 0
        self.mean = 0.0
        self.var = 0.0

    def update(self, x):
        z = None
        if self.n >= self.warmup:
            sd = self.var ** 0.5
            # a floor on the deviation: a flat history must not make every
            # wobble an anomaly (1% of the level, at least 1e-9)
            floor = max(abs(self.mean) * 0.01, 1e-9)
            z = (x - self.mean) / max(sd, floor)
        if self.n == 0:
            self.mean = float(x)
        else:
            d = x - self.mean
            incr = self.alpha * d
            self.mean += incr
            self.var = (1.0 - self.alpha) * (self.var + d * incr)
        self.n += 1
        return z


class Schmitt:
    """A two-threshold alarm: raised above `high`, cleared only below `low`."""

    def __init__(self, high, low=None):
        self.high = high
        self.low = high * 0.9 if low is None else low
        self.on = False

    def update(self, x):
        """Returns "raised" / "cleared" on a change, else None."""
        if not self.on and x >= self.high:
            self.on = True
            return "raised"
        if self.on and x <= self.low:
            self.on = False
            return "cleared"
        return None


class PI:
    """A PI controller with output limits and back-calculation anti-windup:
    when the output saturates, the integrator is pulled back by the excess."""

    def __init__(self, kp, ki, lo=0.0, hi=1.0, kb=1.0, bias=0.0):
        self.kp = kp
        self.ki = ki
        self.lo = lo
        self.hi = hi
        self.kb = kb
        self.bias = bias
        self.integral = 0.0

    def update(self, error, dt):
        raw = self.bias + self.kp * error + self.integral
        out = min(max(raw, self.lo), self.hi)
        self.integral += (self.ki * error + self.kb * (out - raw)) * dt
        return out


# ── reading the machine ──────────────────────────────────────────────────────

def pressure():
    """PSI: {"cpu": {"some": {"avg10": ..}}, "memory": {"some":.., "full":..},
    "io": ..}; {} where the kernel has none."""
    out = {}
    for res in ("cpu", "memory", "io", "irq"):
        path = "/proc/pressure/" + res
        try:
            with open(path) as f:
                text = f.read()
        except OSError:
            continue
        d = {}
        for line in text.splitlines():
            parts = line.split()
            if not parts:
                continue
            vals = {}
            for kv in parts[1:]:
                k, _, v = kv.partition("=")
                vals[k] = float(v)
            d[parts[0]] = vals
        out[res] = d
    return out


def gpus():
    """GPUs through nvidia-smi where it exists: a list of dicts."""
    import shutil
    import subprocess
    exe = shutil.which("nvidia-smi")
    if not exe:
        return []
    try:
        r = subprocess.run([exe, "--query-gpu=name,memory.used,memory.total,utilization.gpu,temperature.gpu",
                            "--format=csv,noheader,nounits"], capture_output=True, text=True, timeout=10)
    except Exception:
        return []
    out = []
    if r.returncode != 0:
        return out
    for line in r.stdout.splitlines():
        f = [x.strip() for x in line.split(",")]
        if len(f) >= 5:
            out.append({"name": f[0], "memory_used_mb": float(f[1]), "memory_total_mb": float(f[2]),
                        "utilization": float(f[3]), "temperature": float(f[4])})
    return out


def _protected_pids():
    """Processes nysys never signals: init, this process, its ancestors."""
    ps = _need_psutil()
    keep = {0, 1, os.getpid()}
    try:
        for p in ps.Process().parents():
            keep.add(p.pid)
    except Exception:
        pass
    return keep


def _check_target(pid, allow_self=False):
    if pid in _protected_pids():
        raise Refused("refusing to touch process %d (init, this process or one of its ancestors)" % pid)


def top_processes(sort="cpu", limit=10, interval=0.3):
    """The busiest processes: [{"pid", "name", "cpu", "memory", "rss", "user"}]."""
    ps = _need_psutil()
    procs = []
    for p in ps.process_iter(["pid", "name", "username"]):
        try:
            p.cpu_percent(None)
            procs.append(p)
        except (ps.NoSuchProcess, ps.AccessDenied):
            pass
    time.sleep(interval)
    rows = []
    for p in procs:
        try:
            with p.oneshot():
                rows.append({"pid": p.pid, "name": p.info.get("name") or p.name(), "user": p.info.get("username"),
                             "cpu": p.cpu_percent(None), "memory": round(p.memory_percent(), 2),
                             "rss": p.memory_info().rss})
        except (ps.NoSuchProcess, ps.AccessDenied, ps.ZombieProcess):
            pass
    key = "cpu" if sort == "cpu" else ("rss" if sort in ("memory", "rss", "ram") else sort)
    rows.sort(key=lambda r: r[key], reverse=True)
    return rows[:limit]


def snapshot(top=5, interval=0.2):
    """The machine as one JSON-able dict - what an agent reasons over."""
    ps = _need_psutil()
    vm = ps.virtual_memory()
    sw = ps.swap_memory()
    snap = {
        "time": time.time(),
        "cpu": {"percent": ps.cpu_percent(interval), "count": ps.cpu_count(), "load": list(ps.getloadavg())},
        "memory": {"total": vm.total, "available": vm.available, "percent": vm.percent},
        "swap": {"total": sw.total, "used": sw.used, "percent": sw.percent},
        "pressure": pressure(),
        "disks": [],
        "top_cpu": top_processes("cpu", top, interval),
        "top_memory": top_processes("memory", top, 0.0),
        "gpus": gpus(),
    }
    for part in ps.disk_partitions():
        try:
            u = ps.disk_usage(part.mountpoint)
        except OSError:
            continue
        snap["disks"].append({"mount": part.mountpoint, "fstype": part.fstype, "percent": u.percent,
                              "free": u.free, "total": u.total, "opts": part.opts})
    try:
        b = ps.sensors_battery()
    except Exception:
        b = None
    if b is not None:
        snap["battery"] = {"percent": b.percent, "plugged": b.power_plugged}
    return snap


# ── the monitor ──────────────────────────────────────────────────────────────

Alert = collections.namedtuple("Alert", ["metric", "kind", "value", "z", "message"])


class ResourceMonitor:
    """Samples the machine and says when something is *unusual* (an EWMA chart
    per metric) or *over a limit* (a Schmitt trigger per limit).  `poll()` is
    one sample and returns the alerts it raised - data, so an agent can act."""

    def __init__(self, limits=None, alpha=0.2, warmup=5, zlimit=3.5, sampler=None):
        self.limits = {"cpu": 90.0, "memory": 90.0, "swap": 50.0, "pressure.cpu": 40.0,
                       "pressure.memory": 10.0, "pressure.io": 40.0}
        if limits:
            self.limits.update(limits)
        self.alpha = alpha
        self.warmup = warmup
        self.zlimit = zlimit
        self.sampler = sampler or self._sample
        self.charts = {}
        self.triggers = {}
        self.history = []

    def _sample(self):
        ps = _need_psutil()
        m = {"cpu": ps.cpu_percent(None), "memory": ps.virtual_memory().percent, "swap": ps.swap_memory().percent}
        for res, d in pressure().items():
            some = d.get("some")
            if some is not None:
                m["pressure." + res] = some.get("avg10", 0.0)
        return m

    def poll(self):
        sample = self.sampler()
        self.history.append(sample)
        if len(self.history) > 600:
            del self.history[0]
        alerts = []
        for metric, value in sample.items():
            chart = self.charts.get(metric)
            if chart is None:
                chart = self.charts[metric] = Ewma(self.alpha, self.warmup)
            before = chart.mean
            z = chart.update(value)
            if z is not None and abs(z) >= self.zlimit:
                alerts.append(Alert(metric, "anomaly", value, round(z, 2),
                                    "%s is %.1f, %.1f sigma %s its recent level (%.1f)" % (
                                        metric, value, abs(z), "above" if z > 0 else "below", before)))
            lim = self.limits.get(metric)
            if lim is not None:
                trig = self.triggers.get(metric)
                if trig is None:
                    trig = self.triggers[metric] = Schmitt(lim)
                change = trig.update(value)
                if change == "raised":
                    alerts.append(Alert(metric, "limit", value, z, "%s reached %.1f (limit %.1f)" % (metric, value, lim)))
                elif change == "cleared":
                    alerts.append(Alert(metric, "recovered", value, z, "%s back to %.1f" % (metric, value)))
        return alerts

    def watch(self, seconds, every=1.0):
        """Polls for `seconds`; every alert raised, in order."""
        out = []
        end = time.monotonic() + seconds
        self.poll()
        while time.monotonic() < end:
            time.sleep(every)
            out.extend(self.poll())
        return out


# ── the governor ─────────────────────────────────────────────────────────────

_SIGNALS = {"term": signal.SIGTERM, "kill": signal.SIGKILL, "int": signal.SIGINT, "hup": signal.SIGHUP,
            "stop": signal.SIGSTOP, "cont": signal.SIGCONT, "quit": signal.SIGQUIT,
            "usr1": signal.SIGUSR1, "usr2": signal.SIGUSR2}


def kill_process(pid, sig="term", tree=False):
    """Signals a process (by name: term kill int hup stop cont ...) after the
    safety check; `tree=True` takes its descendants too (children first)."""
    ps = _need_psutil()
    _check_target(pid)
    s = _SIGNALS.get(sig) if isinstance(sig, str) else sig
    if s is None:
        raise ValueError("unknown signal %r" % (sig,))
    p = ps.Process(pid)
    victims = p.children(recursive=True)[::-1] + [p] if tree else [p]
    for v in victims:
        if v.pid in _protected_pids():
            raise Refused("refusing to touch process %d" % v.pid)
        v.send_signal(s)
    return [v.pid for v in victims]


def set_priority(pid, nice):
    """The niceness of a process (lower is more important); returns the old one."""
    ps = _need_psutil()
    _check_target(pid)
    p = ps.Process(pid)
    old = p.nice()
    p.nice(int(nice))
    return old


class _Limit:
    def __init__(self, pid, target, tree):
        self.pid = pid
        self.target = target
        self.tree = tree
        self.pi = PI(kp=0.004, ki=0.02, lo=0.02, hi=1.0, bias=min(max(target / 100.0, 0.02), 1.0))
        self.last_cpu = None
        self.last_t = None
        self.measured = 0.0
        self.duty = self.pi.bias
        self.stopped = False
        self.cpu_total = 0.0


class Governor:
    """Closed-loop resource limits.

    `limit_cpu(pid, percent)` keeps the process (and, with tree=True, its
    descendants) at `percent` of one core by cutting it into slices of
    `period` seconds, running for duty*period and stopped for the rest.  The
    duty cycle is a PI controller's output on the error between `percent` and
    the CPU time the tree used in the last window - the achieved rate tracks
    the target whatever the load.

    `cap_memory(pid, rss_bytes, action=...)` acts when the tree's resident
    memory stays above the ceiling for `grace` consecutive samples (a Schmitt
    trigger, so a spike is not a kill): "stop" freezes it, "term"/"kill" end it.

    `step()` runs one period of every rule; `run(seconds)` loops; `start()`
    runs it on a thread.  `release(pid)` and `close()` continue whatever is
    stopped; so does interpreter exit."""

    def __init__(self, period=0.1, sleep=time.sleep, clock=time.monotonic):
        self.period = period
        self.sleep = sleep
        self.clock = clock
        self.limits = {}
        self.caps = {}
        self.events = []
        self._thread = None
        self._running = False
        self._closed = False
        atexit.register(self.close)

    # -- rules --
    def limit_cpu(self, pid, percent, tree=True):
        _need_psutil()
        _check_target(pid)
        if not 0 < percent:
            raise ValueError("percent must be positive")
        psutil.Process(pid)    # NoSuchProcess now, not later
        self.limits[pid] = _Limit(pid, float(percent), tree)
        self._log("limit", pid, "cpu %.0f%%" % percent)

    def cap_memory(self, pid, rss_bytes, action="term", grace=3, tree=True):
        _need_psutil()
        _check_target(pid)
        if action not in ("stop", "term", "kill"):
            raise ValueError("action is stop, term or kill")
        psutil.Process(pid)
        self.caps[pid] = {"limit": rss_bytes, "action": action, "tree": tree, "grace": grace, "over": 0}
        self._log("cap", pid, "rss %d bytes -> %s" % (rss_bytes, action))

    def release(self, pid):
        lim = self.limits.pop(pid, None)
        self.caps.pop(pid, None)
        if lim is not None:
            self._cont(lim)
            self._log("release", pid, "")
            return True
        return False

    def close(self):
        if self._closed:
            return
        self._closed = True
        self.stop()
        for pid in list(self.limits):
            self.release(pid)
        try:
            atexit.unregister(self.close)
        except Exception:
            pass

    def _log(self, kind, pid, text):
        self.events.append((time.time(), kind, pid, text))
        if len(self.events) > 500:
            del self.events[0]

    # -- one period --
    def _procs(self, lim):
        try:
            p = psutil.Process(lim.pid)
            return [p] + (p.children(recursive=True) if lim.tree else [])
        except psutil.NoSuchProcess:
            return None

    def _signal(self, procs, sig):
        for q in procs:
            try:
                q.send_signal(sig)
            except (psutil.NoSuchProcess, psutil.AccessDenied, ProcessLookupError, PermissionError):
                pass

    def _cont(self, lim):
        procs = self._procs(lim)
        if procs:
            self._signal(procs, signal.SIGCONT)
        lim.stopped = False

    def _cpu_used(self, procs):
        total = 0.0
        for q in procs:
            try:
                t = q.cpu_times()
                total += t.user + t.system
            except (psutil.NoSuchProcess, psutil.AccessDenied):
                pass
        return total

    def _slice(self, lim):
        """One duty cycle of one limit.  False once the process is gone."""
        procs = self._procs(lim)
        if procs is None:
            return False
        now = self.clock()
        used = self._cpu_used(procs)
        if lim.last_t is not None and now > lim.last_t:
            dt = now - lim.last_t
            lim.measured = max(used - lim.last_cpu, 0.0) / dt * 100.0
            lim.duty = lim.pi.update((lim.target - lim.measured) / 100.0, dt)
        lim.last_cpu, lim.last_t = used, now
        run_for = lim.duty * self.period
        self._signal(procs, signal.SIGCONT)
        lim.stopped = False
        if run_for > 0:
            self.sleep(run_for)
        if lim.duty < 0.999:
            procs = self._procs(lim)
            if procs is None:
                return False
            self._signal(procs, signal.SIGSTOP)
            lim.stopped = True
            self.sleep(max(self.period - run_for, 0.0))
        return True

    def _check_cap(self, pid, cap):
        try:
            p = psutil.Process(pid)
            procs = [p] + (p.children(recursive=True) if cap["tree"] else [])
        except psutil.NoSuchProcess:
            return False
        rss = 0
        for q in procs:
            try:
                rss += q.memory_info().rss
            except (psutil.NoSuchProcess, psutil.AccessDenied):
                pass
        if rss > cap["limit"]:
            cap["over"] += 1
            if cap["over"] >= cap["grace"]:
                self._signal(procs[::-1], {"stop": signal.SIGSTOP, "term": signal.SIGTERM, "kill": signal.SIGKILL}[cap["action"]])
                self._log("cap-hit", pid, "rss %d over %d: %s" % (rss, cap["limit"], cap["action"]))
                return cap["action"] == "stop"
        else:
            cap["over"] = 0
        return True

    def step(self):
        """One period of every rule; returns the pids still governed."""
        for pid in list(self.caps):
            if not self._check_cap(pid, self.caps[pid]):
                self.caps.pop(pid, None)
        if not self.limits:
            self.sleep(self.period)
        for pid in list(self.limits):
            if not self._slice(self.limits[pid]):
                self.limits.pop(pid, None)
                self._log("gone", pid, "")
        return sorted(set(self.limits) | set(self.caps))

    def run(self, seconds):
        end = self.clock() + seconds
        try:
            while self.clock() < end and (self.limits or self.caps):
                self.step()
        finally:
            for lim in self.limits.values():
                self._cont(lim)

    def rate(self, pid):
        """The CPU% the limit measured for pid in its last window."""
        lim = self.limits.get(pid)
        return None if lim is None else lim.measured

    def start(self):
        import threading
        if self._thread is not None:
            return
        self._running = True

        def loop():
            while self._running:
                self.step()
        self._thread = threading.Thread(target=loop, daemon=True)
        self._thread.start()

    def stop(self):
        self._running = False
        t, self._thread = self._thread, None
        if t is not None:
            t.join(timeout=2.0)
        for lim in list(self.limits.values()):
            self._cont(lim)


# ── advice ───────────────────────────────────────────────────────────────────

Suggestion = collections.namedtuple("Suggestion", ["action", "args", "reason", "confidence"])


def advise(snap):
    """Deterministic rules over a snapshot -> [Suggestion].  The reasons are
    sentences an agent can show the user; confidence is how many independent
    signals agree (pressure stalls and utilisation, a hog that is also the
    biggest, ...)."""
    out = []
    cpu = snap["cpu"]["percent"]
    mem = snap["memory"]["percent"]
    cpu_psi = snap.get("pressure", {}).get("cpu", {}).get("some", {}).get("avg10", 0.0)
    mem_psi = snap.get("pressure", {}).get("memory", {}).get("some", {}).get("avg10", 0.0)
    protected = _protected_pids()
    hogs = [r for r in snap["top_cpu"] if r["pid"] not in protected]
    if cpu >= 85 and hogs and hogs[0]["cpu"] >= 50:
        h = hogs[0]
        conf = 0.5 + (0.25 if cpu_psi >= 20 else 0.0) + (0.25 if h["cpu"] >= 90 else 0.0)
        out.append(Suggestion("limit_process", {"pid": h["pid"], "percent": 50},
                              "%s (pid %d) uses %.0f%% of a core while the machine is %.0f%% busy" % (h["name"], h["pid"], h["cpu"], cpu),
                              conf))
    mhogs = [r for r in snap["top_memory"] if r["pid"] not in protected]
    if (mem >= 90 or mem_psi >= 10) and mhogs:
        h = mhogs[0]
        conf = 0.5 + (0.25 if mem_psi >= 10 else 0.0) + (0.25 if mem >= 95 else 0.0)
        out.append(Suggestion("cap_memory", {"pid": h["pid"], "rss": int(h["rss"] * 0.8)},
                              "%s (pid %d) holds %.1f%% of memory; memory is %.0f%% used, stalls %.1f%%" % (h["name"], h["pid"], h["memory"], mem, mem_psi),
                              conf))
    for d in snap["disks"]:
        if d["percent"] >= 95 and d["total"] >= (1 << 30) and "ro" not in d.get("opts", "").split(","):
            out.append(Suggestion("free_disk", {"mount": d["mount"]}, "%s is %.0f%% full" % (d["mount"], d["percent"]), 0.6))
    b = snap.get("battery")
    if b and not b["plugged"] and b["percent"] <= 15:
        out.append(Suggestion("save_power", {}, "battery at %d%% and not charging" % b["percent"], 0.7))
    out.sort(key=lambda s: -s.confidence)
    return out


def describe(snap):
    """A snapshot as the lines nyx prints."""
    lines = ["cpu: %.1f%% of %d, load %.2f %.2f %.2f" % ((snap["cpu"]["percent"], snap["cpu"]["count"]) + tuple(snap["cpu"]["load"])),
             "memory: %.1f%% of %.1f GB" % (snap["memory"]["percent"], snap["memory"]["total"] / 1073741824.0)]
    if snap["swap"]["total"]:
        lines.append("swap: %.1f%%" % snap["swap"]["percent"])
    for res, d in sorted(snap.get("pressure", {}).items()):
        some = d.get("some")
        if some:
            lines.append("pressure %s: %.2f%% stalled (10 s)" % (res, some.get("avg10", 0.0)))
    for d in snap["disks"][:6]:
        lines.append("disk %s: %.0f%% of %.1f GB" % (d["mount"], d["percent"], d["total"] / 1073741824.0))
    for g in snap["gpus"]:
        lines.append("gpu %s: %.0f%%, %d/%d MB" % (g["name"], g["utilization"], g["memory_used_mb"], g["memory_total_mb"]))
    return lines
