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
import fnmatch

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

# Not every signal exists on every system (Windows has no SIGSTOP/SIGCONT): stopping and
# continuing go through psutil's suspend()/resume(), which each system implements its way.
_SIGSTOP = getattr(signal, "SIGSTOP", "stop")
_SIGCONT = getattr(signal, "SIGCONT", "cont")
_SIGNALS = {"term": signal.SIGTERM, "kill": getattr(signal, "SIGKILL", signal.SIGTERM), "int": signal.SIGINT,
            "stop": _SIGSTOP, "cont": _SIGCONT}
for _n in ("hup", "quit", "usr1", "usr2"):
    if hasattr(signal, "SIG" + _n.upper()):
        _SIGNALS[_n] = getattr(signal, "SIG" + _n.upper())


def _send(proc, sig):
    """One signal to one psutil.Process; stop/cont by suspend()/resume()."""
    if sig == _SIGSTOP:
        proc.suspend()
    elif sig == _SIGCONT:
        proc.resume()
    else:
        proc.send_signal(sig)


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
        _send(v, s)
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
                _send(q, sig)
            except (psutil.NoSuchProcess, psutil.AccessDenied, ProcessLookupError, PermissionError):
                pass

    def _cont(self, lim):
        procs = self._procs(lim)
        if procs:
            self._signal(procs, _SIGCONT)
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
        self._signal(procs, _SIGCONT)
        lim.stopped = False
        if run_for > 0:
            self.sleep(run_for)
        if lim.duty < 0.999:
            procs = self._procs(lim)
            if procs is None:
                return False
            self._signal(procs, _SIGSTOP)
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
                self._signal(procs[::-1], _SIGNALS[cap["action"]])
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


# ── state on disk: events, background jobs ──────────────────────────────────

def home_dir(create=True):
    """Where nysys keeps its state: $NYSYS_HOME, else ~/.nython/nysys."""
    d = os.environ.get("NYSYS_HOME") or os.path.join(os.path.expanduser("~"), ".nython", "nysys")
    if create:
        try:
            os.makedirs(d, exist_ok=True)
        except OSError:
            pass
    return d


def _append_jsonl(path, obj):
    try:
        d = os.path.dirname(path)
        if d:
            os.makedirs(d, exist_ok=True)
        with open(path, "a") as f:
            f.write(json.dumps(obj, sort_keys=True) + "\n")
        return True
    except OSError:
        return False


def read_jsonl(path, since=None, kinds=None, limit=None):
    """The lines of a JSON-lines log as dicts (a damaged line is skipped); only
    those after `since` (a time) and of the given kinds."""
    out = []
    try:
        with open(path) as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    d = json.loads(line)
                except ValueError:
                    continue
                if not isinstance(d, dict):
                    continue
                if since is not None and d.get("t", 0) < since:
                    continue
                if kinds is not None and d.get("kind") not in kinds:
                    continue
                out.append(d)
    except OSError:
        return []
    if limit is not None:
        out = out[-limit:]
    return out


def events_path():
    return os.path.join(home_dir(), "events.jsonl")


def record_event(kind, **data):
    """Appends one event (a kill, a renice, a limit, a job, an alert) to the machine's
    event log, which `what_changed()` reads back."""
    d = {"t": round(time.time(), 3), "kind": kind}
    d.update(data)
    _append_jsonl(events_path(), d)
    return d


def decision_log_path():
    return os.path.join(home_dir(), "autopilot.jsonl")


def what_changed(minutes=60, now=None, paths=None):
    """What happened to the machine in the last `minutes`, from the event log and the
    autopilot's decision log: [(time, kind, text)] oldest first, plus a metrics summary
    from the autopilot's `sample` lines ({metric: {first, last, min, max, n}})."""
    now = time.time() if now is None else now
    since = now - minutes * 60.0
    rows = []
    samples = []
    for path in (paths or [events_path(), decision_log_path()]):
        for d in read_jsonl(path, since=since):
            k = d.get("kind")
            if k == "sample":
                samples.append(d)
                continue
            rows.append((d.get("t", 0), k, _event_text(d)))
    rows.sort(key=lambda r: r[0])
    metrics = {}
    for d in sorted(samples, key=lambda x: x.get("t", 0)):
        for m, v in (d.get("metrics") or {}).items():
            e = metrics.get(m)
            if e is None:
                metrics[m] = {"first": v, "last": v, "min": v, "max": v, "n": 1}
            else:
                e["last"] = v
                e["min"] = min(e["min"], v)
                e["max"] = max(e["max"], v)
                e["n"] += 1
    return {"since": since, "events": rows, "metrics": metrics}


def _event_text(d):
    k = d.get("kind")
    if k in ("decision", "undo", "skipped"):
        who = "%s (pid %s)" % (d.get("name", "?"), d.get("pid", "?"))
        if k == "decision":
            return "autopilot %s %s%s: %s" % (d.get("action"), who, " [dry run]" if d.get("dry_run") else "", d.get("rule", ""))
        if k == "undo":
            return "autopilot restored %s%s: %s" % (who, " [dry run]" if d.get("dry_run") else "", d.get("detail", ""))
        return "autopilot skipped %s on %s: %s" % (d.get("action"), who, d.get("reason", ""))
    if k == "signal":
        return "%s %s at %.1f" % (d.get("signal"), d.get("change"), d.get("value", 0.0))
    parts = []
    for key in sorted(d):
        if key not in ("t", "kind"):
            parts.append("%s=%s" % (key, d[key]))
    return "%s %s" % (k, " ".join(parts))


# ── identity of a process, and one place that acts on it ─────────────────────

def _proc_identity(pid):
    """(pid, create_time) - a pid alone can be reused by another process."""
    ps = _need_psutil()
    try:
        return (pid, round(ps.Process(pid).create_time(), 2))
    except Exception:
        return None


class Actuator:
    """What the autopilot does to a process: the real one (psutil, the Governor for CPU
    limits).  A test replaces it with an object that has the same methods."""

    def __init__(self, governor=None):
        self.governor = governor
        self._started = False

    def info(self, pid):
        ps = _need_psutil()
        try:
            p = ps.Process(pid)
            with p.oneshot():
                try:
                    cmd = p.cmdline()
                except Exception:
                    cmd = []
                return {"pid": pid, "name": p.name(), "cmdline": cmd, "ppid": p.ppid(),
                        "create_time": round(p.create_time(), 2), "nice": p.nice()}
        except (ps.NoSuchProcess, ps.AccessDenied, ps.ZombieProcess):
            return None

    def renice(self, pid, nice):
        return set_priority(pid, nice)

    def limit_cpu(self, pid, percent):
        _check_target(pid)
        if self.governor is None:
            self.governor = Governor()
        self.governor.limit_cpu(pid, percent)
        if not self._started:
            self.governor.start()
            self._started = True

    def unlimit(self, pid):
        if self.governor is not None:
            self.governor.release(pid)

    def stop(self, pid):
        _check_target(pid)
        _send(_need_psutil().Process(pid), _SIGSTOP)

    def cont(self, pid):
        _send(_need_psutil().Process(pid), _SIGCONT)

    def terminate(self, pid):
        _check_target(pid)
        _send(_need_psutil().Process(pid), signal.SIGTERM)

    def close(self):
        if self.governor is not None:
            self.governor.close()


# ── the policy: what the autopilot may touch, and how ───────────────────────

DEFAULT_PROTECTED_NAMES = [
    "init", "systemd", "systemd-*", "sshd", "sshd-*", "launchd", "kthreadd", "dbus-daemon", "dbus-broker",
    "login", "getty", "agetty", "udevd", "systemd-udevd", "journald", "xorg", "xwayland", "gnome-shell",
    "kwin*", "plasmashell", "explorer.exe", "winlogon.exe", "csrss.exe", "services.exe", "lsass.exe",
    "wininit.exe", "smss.exe", "dwm.exe", "svchost.exe", "system", "registry", "containerd*", "dockerd",
    "kubelet", "nyinit*", "nyinitd*",
]
# Substrings of a command line that mark one of our own: the IDE, nyx, nysys's helpers, the supervisor.
DEFAULT_PROTECTED_CMDLINE = ["nython_ide", " --ide", "-m nyx", "-m nysys", "-m nyinit", "nysys_helper"]

_POLICY_DEFAULTS = {
    "dry_run": True,                       # decide and log, touch nothing, until told otherwise
    "interval": 5.0,                       # seconds between samples (thread mode)
    "allow_actions": ["renice", "limit_cpu", "stop"],      # terminate must be asked for by name
    "deny_actions": [],
    "allow_names": [],                     # globs; empty = any process that is not protected
    "deny_names": [],
    "protected_names": DEFAULT_PROTECTED_NAMES,
    "protected_cmdline": DEFAULT_PROTECTED_CMDLINE,
    "protected_pids": [],
    "ladders": {"cpu": ["renice", "limit_cpu", "stop", "terminate"], "memory": ["stop", "terminate"]},
    "cpu_high": 85.0, "cpu_low": 70.0,                     # machine CPU %, Schmitt trigger
    "memory_high": 90.0, "memory_low": 80.0,
    "psi_cpu_high": 40.0, "psi_cpu_low": 25.0,             # pressure stall, % of the last 10 s
    "psi_memory_high": 10.0, "psi_memory_low": 5.0,
    "runaway_cpu": None,                   # a single process above this % of a core is a signal by itself
    "min_culprit_cpu": 50.0,               # a culprit of machine CPU pressure uses at least this much
    "min_culprit_memory": 5.0,             # ... of memory pressure, at least this % of memory
    "up_samples": 2,                       # signal on this many samples in a row before the first action
    "patience": 3,                         # samples an action gets to relieve the signal before the next rung
    "release_samples": 3,                  # signal off this many samples in a row before undoing
    "relapse_backoff": 2.0,                # each relapse doubles the wait before the next release
    "max_release_samples": 120,
    "relapse_memory": 900.0,               # seconds a released offender is remembered
    "nice_value": 10,
    "limit_percent": 50.0,
    "cooldown": 30.0,                      # seconds before the same action may be taken on the same process again
    "max_actions": 10, "rate_window": 60.0,
    "sample_every": 60.0,                  # a metrics line in the log this often (0: never)
}


class Policy:
    """Everything the autopilot is allowed to do, as data (JSON in, JSON out).

    Unknown fields are an error: a misspelt "allow_action" must not silently leave the
    default.  `dry_run` is True unless said otherwise."""

    def __init__(self, **kw):
        for k, v in _POLICY_DEFAULTS.items():
            self.__dict__[k] = _copy(v)
        for k, v in kw.items():
            self.set(k, v)

    def set(self, key, value):
        if key not in _POLICY_DEFAULTS:
            raise ValueError("unknown policy field %r (known: %s)" % (key, ", ".join(sorted(_POLICY_DEFAULTS))))
        self.__dict__[key] = _copy(value)

    def to_dict(self):
        return dict((k, _copy(self.__dict__[k])) for k in _POLICY_DEFAULTS)

    @classmethod
    def from_dict(cls, d):
        return cls(**d)

    @classmethod
    def load(cls, path):
        with open(path) as f:
            return cls.from_dict(json.load(f))

    def save(self, path):
        d = os.path.dirname(path)
        if d:
            os.makedirs(d, exist_ok=True)
        with open(path, "w") as f:
            json.dump(self.to_dict(), f, indent=1, sort_keys=True)

    # -- questions --
    def action_allowed(self, action):
        """(True, "") or (False, why)."""
        if action in self.deny_actions:
            return False, "action %s is in deny_actions" % action
        if action not in self.allow_actions:
            return False, "action %s is not in allow_actions" % action
        return True, ""

    def protected_reason(self, pid, name, cmdline=None):
        """Why this process is never touched, or ""."""
        if pid in self.protected_pids:
            return "pid %s is in protected_pids" % pid
        low = (name or "").lower()
        for g in self.protected_names:
            if fnmatch.fnmatchcase(low, g.lower()):
                return "name %s matches protected %s" % (name, g)
        cmd = cmdline if isinstance(cmdline, str) else " ".join(cmdline or [])
        for frag in self.protected_cmdline:
            if frag and frag in cmd:
                return "command line contains protected %r" % frag
        for g in self.deny_names:
            if fnmatch.fnmatchcase(low, g.lower()):
                return "name %s matches deny_names %s" % (name, g)
        if self.allow_names:
            for g in self.allow_names:
                if fnmatch.fnmatchcase(low, g.lower()):
                    return ""
            return "name %s is not in allow_names" % name
        return ""


def _copy(v):
    if isinstance(v, dict):
        return dict((k, _copy(x)) for k, x in v.items())
    if isinstance(v, (list, tuple)):
        return [_copy(x) for x in v]
    return v


# ── the autopilot ───────────────────────────────────────────────────────────

class _Sig:
    """One signal: a number read off the snapshot, a Schmitt trigger over it, and where the
    culprit comes from (`kind`: cpu or memory - it picks the ladder)."""

    def __init__(self, name, kind, getter, high, low, pick):
        self.name = name
        self.kind = kind
        self.getter = getter
        self.trigger = Schmitt(high, low)
        self.high = high
        self.low = low
        self.pick = pick
        self.value = None


class _Rec:
    """What the autopilot did to one process, and so what it must undo."""

    def __init__(self, key, pid, name, sig, relapses=0):
        self.key = key
        self.pid = pid
        self.name = name
        self.sig = sig
        self.rung = -1                # index in the ladder of the last action taken (-1: none yet)
        self.applied = {}             # what to undo: nice (old value), limit, stopped
        self.over = 0                 # consecutive samples as the culprit of an active signal
        self.since_action = 0
        self.clear = 0                # consecutive samples with the signal off
        self.relapses = relapses
        self.effective = 0            # the rung that was in force when the signal cleared
        self.start_rung = 0
        self.terminated = False
        self.acted = []               # [(t, action)]


class Autopilot:
    """A closed-loop controller: every `interval` seconds it takes a snapshot of the machine,
    reads the signals, and - under an explicit Policy - acts on the process that causes the
    pressure, one rung of an escalation ladder at a time, and undoes what it did once the
    pressure has gone.  It is a controller of *processes*, in the loop MAPE-K sense (Kephart &
    Chess, "The Vision of Autonomic Computing", 2003: Monitor, Analyse, Plan, Execute over a
    shared Knowledge): the monitor is `snapshot()`, the analysis the signals below, the plan
    the ladder and the Policy, the execution the Actuator, the knowledge the records and log.

    How the techniques compose (each one is a published, named idea):

     * Detection - Schmitt-trigger signals (two thresholds: one alarm, not a stream) on the
       machine's CPU and memory use and on Linux's pressure stall information (PSI, Weiner
       2018; the signal Facebook's oomd and systemd-oomd act on rather than a utilisation
       percentage: it says that work is *waiting*).  An optional per-process "runaway" signal
       (cpulimit's case: one process spinning on a machine with cores to spare).
     * Stabilisation - an action needs `up_samples` consecutive samples with the signal on,
       and the undo needs `release_samples` with it off: Kubernetes' HPA stabilisation window
       (scale up fast, scale down slowly) so a metric hovering at its limit does not make the
       controller flap.
     * Escalation ladder - the gentlest action first (renice), then cpulimit's SIGSTOP/SIGCONT
       duty cycle (the Governor, PI-controlled), then a plain stop, then terminate: a rung is
       climbed only when the signal is still on `patience` samples after the one before
       (the K-sample rule), and terminate is taken only if the Policy allows it by name.
       Memory pressure has its own ladder (stop, terminate): as oomd, the victim is the
       biggest unprotected process by resident memory.
     * Relapse memory and backoff (an addition: Jacobson's congestion probing and Metcalfe &
       Boggs' exponential backoff, applied to *releasing*): an offender that returns after its
       restriction was lifted is put back directly on the rung that had worked, and the wait
       before the next release doubles, so a process that always relapses is held for
       progressively longer with a handful of probes instead of flapping every few samples.
     * Safety is structural: protected pids/names/command lines are never touched (init,
       systemd, sshd, the IDE, nyx, nysys's helpers, this process and its ancestors); dry-run
       is the default; per-action cooldowns and a global rate limit bound the damage of a
       wrong decision; `sys.audit("nysys.autopilot.<action>", ...)` fires before each action,
       so a lib/nyaudit policy can deny it; everything is undone on `stop()`/exit.
     * Every decision is a JSON line carrying its evidence (the metric values and the rule
       that fired), so the log is the explanation.

    Use: `Autopilot(policy=Policy(dry_run=False), log_path=...)`, then `step()` (foreground,
    once - tests) or `start()`/`stop()` (a thread).  `sampler`, `actuator` and `clock` can be
    replaced (the tests run it on a fake machine with a fake clock)."""

    def __init__(self, policy=None, sampler=None, actuator=None, clock=time.time, log_path=None, sleep=None):
        self.policy = policy or Policy()
        self.sampler = sampler or (lambda: snapshot(top=8, interval=0.2))
        self.actuator = actuator or Actuator()
        self.clock = clock
        self.log_path = log_path
        self.records = {}               # key -> _Rec
        self.history = {}               # key -> {"effective", "relapses", "t"} of released offenders
        self.decisions = []             # the last 1000, as logged
        self.counts = {"decisions": 0, "executed": 0, "skipped": 0, "undone": 0, "errors": 0}
        self._signals = self._build_signals()
        self._acted = {}                # (action, pid) -> time, for cooldowns
        self._recent = []               # times of executed actions, for the rate limit
        self._skipped = set()           # (key, action, reason) already logged: log a skip once
        self._last_sample = None
        self._thread = None
        self._stop_evt = None
        self._closed = False
        self._prot = set()
        atexit.register(self._atexit)

    # -- signals --
    def _build_signals(self):
        p = self.policy
        sigs = [
            _Sig("cpu", "cpu", lambda s: s["cpu"]["percent"], p.cpu_high, p.cpu_low,
                 lambda s: [r for r in s.get("top_cpu", []) if r["cpu"] >= p.min_culprit_cpu]),
            _Sig("memory", "memory", lambda s: s["memory"]["percent"], p.memory_high, p.memory_low,
                 lambda s: [r for r in s.get("top_memory", []) if r["memory"] >= p.min_culprit_memory]),
            _Sig("psi.cpu", "cpu", lambda s: _psi(s, "cpu"), p.psi_cpu_high, p.psi_cpu_low,
                 lambda s: [r for r in s.get("top_cpu", []) if r["cpu"] >= p.min_culprit_cpu]),
            _Sig("psi.memory", "memory", lambda s: _psi(s, "memory"), p.psi_memory_high, p.psi_memory_low,
                 lambda s: [r for r in s.get("top_memory", []) if r["memory"] >= p.min_culprit_memory]),
        ]
        if p.runaway_cpu:
            sigs.append(_Sig("runaway", "cpu", lambda s: max([r["cpu"] for r in s.get("top_cpu", [])] or [0.0]),
                             p.runaway_cpu, p.runaway_cpu * 0.7,
                             lambda s: [r for r in s.get("top_cpu", []) if r["cpu"] >= p.runaway_cpu * 0.7]))
        return sigs

    # -- the log --
    def _log(self, kind, now, **kw):
        d = {"t": round(now, 3), "kind": kind}
        d.update(kw)
        self.decisions.append(d)
        if len(self.decisions) > 1000:
            del self.decisions[0]
        if self.log_path:
            _append_jsonl(self.log_path, d)
        return d

    def _skip(self, now, rec, action, reason, **kw):
        k = (rec.key, action, reason.split(":")[0])
        if k in self._skipped:
            return None
        self._skipped.add(k)
        self.counts["skipped"] += 1
        return self._log("skipped", now, pid=rec.pid, name=rec.name, action=action, reason=reason,
                         dry_run=self.policy.dry_run, signal=rec.sig.name, **kw)

    # -- one tick --
    def step(self):
        """One sample, one round of decisions.  Returns the log entries it made."""
        now = self.clock()
        mark = len(self.decisions)
        snap = self.sampler()
        out = []
        p = self.policy
        machine = {"cpu": snap["cpu"]["percent"], "memory": snap["memory"]["percent"],
                   "psi_cpu": _psi(snap, "cpu"), "psi_memory": _psi(snap, "memory")}
        if p.sample_every and (self._last_sample is None or now - self._last_sample >= p.sample_every):
            self._last_sample = now
            self._log("sample", now, metrics={"cpu": machine["cpu"], "memory": machine["memory"]})
        active = []
        for sg in self._signals:
            v = sg.getter(snap)
            sg.value = v
            if v is None:
                continue
            change = sg.trigger.update(v)
            if change:
                self._log("signal", now, signal=sg.name, change=change, value=v, high=sg.high, low=sg.low)
            if sg.trigger.on:
                active.append(sg)
        self._prot = _protected_pids()
        considered = set()
        for sg in active:
            row = self._culprit(sg, snap)
            if row is None:
                continue
            ident = self._identity(row)
            key = ident
            if key in considered:
                continue
            considered.add(key)
            rec = self.records.get(key)
            if rec is None:
                relapses = 0
                h = self.history.get(key)
                if h is not None and now - h["t"] <= p.relapse_memory:
                    relapses = h["relapses"] + 1
                rec = _Rec(key, row["pid"], row["name"], sg, relapses)
                if relapses:
                    rec.start_rung = h["effective"]
                self.records[key] = rec
            rec.sig = sg
            rec.clear = 0
            rec.over += 1
            self._drive(rec, row, sg, machine, now)
        # signals that are off: count towards release
        for key, rec in list(self.records.items()):
            if rec.sig.trigger.on:
                continue
            if rec.clear == 0:
                rec.effective = max(rec.rung, 0)
            rec.clear += 1
            rec.over = 0
            wait = min(p.release_samples * (p.relapse_backoff ** rec.relapses), p.max_release_samples)
            if rec.clear >= wait:
                self._release(rec, now, "signal %s off for %d samples" % (rec.sig.name, rec.clear))
        # forget records of processes that are gone
        for key, rec in list(self.records.items()):
            if rec.terminated or self.actuator.info(rec.pid) is None:
                self.records.pop(key, None)
                self.history[key] = {"effective": rec.effective, "relapses": rec.relapses, "t": now}
        out = self.decisions[mark:] if len(self.decisions) > mark else []
        return out

    def _identity(self, row):
        info = self.actuator.info(row["pid"])
        if info is not None:
            return (row["pid"], info.get("create_time"))
        return (row["pid"], None)

    def _culprit(self, sg, snap):
        """The first row of the signal's candidates that policy lets us touch."""
        for row in sg.pick(snap):
            cmd = row.get("cmdline")
            if cmd is None:
                info = self.actuator.info(row["pid"])
                cmd = info["cmdline"] if info else []
            if row["pid"] in self._prot:
                continue
            why = self.policy.protected_reason(row["pid"], row.get("name", ""), cmd)
            if why:
                continue
            return row
        return None

    # -- climbing --
    def _drive(self, rec, row, sg, machine, now):
        p = self.policy
        ladder = [a for a in p.ladders.get(sg.kind, [])]
        if not ladder:
            return
        if rec.rung < 0:
            if rec.over < p.up_samples:
                return
            idx = min(rec.start_rung, len(ladder) - 1)
        else:
            rec.since_action += 1
            if rec.since_action < p.patience:
                return
            idx = rec.rung + 1
        # the next rung the policy allows
        while idx < len(ladder):
            ok, why = p.action_allowed(ladder[idx])
            if ok:
                break
            self._skip(now, rec, ladder[idx], why)
            idx += 1
        if idx >= len(ladder):
            self._skip(now, rec, "-", "ladder exhausted: nothing left the policy allows")
            return
        action = ladder[idx]
        evidence = {"signal": sg.name, "value": sg.value, "high": sg.high, "low": sg.low, "machine": machine,
                    "process": {k: row[k] for k in ("pid", "name", "cpu", "memory", "rss") if k in row},
                    "over_samples": rec.over, "since_action": rec.since_action, "relapses": rec.relapses}
        if rec.rung < 0:
            rule = "%s=%.1f >= %.1f for %d samples; culprit %s (pid %d) at %.0f%% cpu / %.1f%% memory; rung %d of %s" % (
                sg.name, sg.value, sg.high, rec.over, rec.name, rec.pid, row.get("cpu", 0.0), row.get("memory", 0.0), idx + 1, "/".join(ladder))
        else:
            rule = "%s still %.1f (>= %.1f) %d samples after %s; escalating to rung %d of %s" % (
                sg.name, sg.value, sg.low, rec.since_action, ladder[rec.rung] if rec.rung < len(ladder) else "?", idx + 1, "/".join(ladder))
        done = self._act(rec, action, idx, evidence, rule, now)
        if done:
            rec.rung = idx
            rec.since_action = 0

    def _act(self, rec, action, idx, evidence, rule, now):
        """Takes one action unless cooldown, rate limit or an audit policy says no; True when
        the rung counts as taken (executed, or skipped for good)."""
        p = self.policy
        last = self._acted.get((action, rec.pid))
        if last is not None and now - last < p.cooldown:
            self._skip(now, rec, action, "cooldown: %s on pid %d was taken %.0f s ago (cooldown %.0f s)" % (action, rec.pid, now - last, p.cooldown))
            return False
        self._recent = [t for t in self._recent if now - t < p.rate_window]
        if len(self._recent) >= p.max_actions:
            self._skip(now, rec, action, "rate limit: %d actions in the last %.0f s" % (len(self._recent), p.rate_window))
            return False
        try:
            sys.audit("nysys.autopilot." + action, rec.pid, rec.name, bool(p.dry_run))
        except Exception as e:
            self._skip(now, rec, action, "denied by the audit policy: %s" % e)
            return True
        self._skipped = set(k for k in self._skipped if k[0] != rec.key)
        err = None
        executed = False
        detail = {}
        if not p.dry_run:
            try:
                detail = self._execute(rec, action)
                executed = True
            except Refused as e:
                err = "refused: %s" % e
            except Exception as e:
                err = "%s: %s" % (type(e).__name__, e)
                if "NoSuchProcess" in type(e).__name__:
                    rec.terminated = True
        else:
            detail = self._simulate(rec, action)
        if err:
            self.counts["errors"] += 1
        self.counts["decisions"] += 1
        if executed:
            self.counts["executed"] += 1
            self._recent.append(now)
            self._acted[(action, rec.pid)] = now
        elif p.dry_run:
            self._acted[(action, rec.pid)] = now
        rec.acted.append((now, action))
        self._log("decision", now, pid=rec.pid, name=rec.name, action=action, rung=idx, dry_run=bool(p.dry_run),
                  executed=executed, ok=err is None, error=err, rule=rule, evidence=evidence, detail=detail,
                  signal=rec.sig.name)
        return True

    def _execute(self, rec, action):
        a = self.actuator
        p = self.policy
        if action == "renice":
            old = a.renice(rec.pid, p.nice_value)
            if "nice" not in rec.applied:
                rec.applied["nice"] = old
            return {"nice_from": old, "nice_to": p.nice_value}
        if action == "limit_cpu":
            a.limit_cpu(rec.pid, p.limit_percent)
            rec.applied["limit"] = p.limit_percent
            return {"limit_percent": p.limit_percent}
        if action == "stop":
            if "limit" in rec.applied:
                a.unlimit(rec.pid)
                rec.applied.pop("limit")
            a.stop(rec.pid)
            rec.applied["stopped"] = True
            return {"stopped": True}
        if action == "terminate":
            if "limit" in rec.applied:
                a.unlimit(rec.pid)
                rec.applied.pop("limit")
            if rec.applied.get("stopped"):
                a.cont(rec.pid)       # a stopped process cannot act on SIGTERM until it is continued
                rec.applied.pop("stopped")
            a.terminate(rec.pid)
            rec.terminated = True
            return {"terminated": True, "undoable": False}
        raise ValueError("unknown action %r" % action)

    def _simulate(self, rec, action):
        if action == "renice":
            rec.applied.setdefault("nice", None)
            return {"nice_to": self.policy.nice_value}
        if action == "limit_cpu":
            rec.applied["limit"] = self.policy.limit_percent
            return {"limit_percent": self.policy.limit_percent}
        if action == "stop":
            rec.applied.pop("limit", None)
            rec.applied["stopped"] = True
            return {"stopped": True}
        return {"terminated": True, "undoable": False}

    # -- undoing --
    def _release(self, rec, now, why):
        """Undoes what was done to rec's process (reverse order); keeps what it learnt."""
        p = self.policy
        done = []
        errs = []
        a = self.actuator
        live = not p.dry_run
        steps = []
        if rec.applied.get("stopped"):
            steps.append(("continued", lambda: a.cont(rec.pid)))
        if "limit" in rec.applied:
            steps.append(("limit released", lambda: a.unlimit(rec.pid)))
        if "nice" in rec.applied and rec.applied["nice"] is not None:
            steps.append(("nice restored to %s" % rec.applied["nice"], lambda: a.renice(rec.pid, rec.applied["nice"])))
        elif "nice" in rec.applied:
            steps.append(("nice restored", None))
        for text, fn in steps:
            if fn is None or not live:
                done.append(text)
                continue
            try:
                fn()
                done.append(text)
            except Exception as e:
                errs.append("%s failed: %s: %s" % (text, type(e).__name__, e))
        if rec.terminated:
            done.append("terminated process cannot be restored")
        if steps or rec.terminated or rec.rung >= 0:
            self.counts["undone"] += 1
            self._log("undo", now, pid=rec.pid, name=rec.name, dry_run=bool(p.dry_run), detail="; ".join(done) or "nothing to undo",
                      errors=errs, reason=why, signal=rec.sig.name, relapses=rec.relapses)
        rec.applied = {}
        self.records.pop(rec.key, None)
        if rec.rung >= 0:
            self.history[rec.key] = {"effective": rec.effective, "relapses": rec.relapses, "t": now}
        self._skipped = set(k for k in self._skipped if k[0] != rec.key)

    def undo_all(self, why="stopped"):
        now = self.clock()
        for rec in list(self.records.values()):
            self._release(rec, now, why)

    # -- running --
    def start(self):
        import threading
        if self._thread is not None:
            return
        self._stop_evt = threading.Event()

        def loop():
            while not self._stop_evt.is_set():
                try:
                    self.step()
                except Exception as e:
                    self.counts["errors"] += 1
                    self._log("error", self.clock(), error="%s: %s" % (type(e).__name__, e))
                self._stop_evt.wait(self.policy.interval)
        self._thread = threading.Thread(target=loop, daemon=True)
        self._thread.start()

    def stop(self, undo=True):
        """Stops the thread; by default undoes everything it changed."""
        t, self._thread = self._thread, None
        if t is not None:
            self._stop_evt.set()
            t.join(timeout=self.policy.interval + 5.0)
        if undo:
            self.undo_all("autopilot stopped")

    def close(self):
        if self._closed:
            return
        self._closed = True
        self.stop(True)
        try:
            self.actuator.close()
        except Exception:
            pass
        try:
            atexit.unregister(self._atexit)
        except Exception:
            pass

    def _atexit(self):
        if self.records and not self._closed:
            try:
                self.undo_all("interpreter exit")
            except Exception:
                pass

    def status(self):
        recs = []
        for rec in self.records.values():
            recs.append({"pid": rec.pid, "name": rec.name, "signal": rec.sig.name, "rung": rec.rung,
                         "applied": _copy(rec.applied), "over": rec.over, "clear": rec.clear, "relapses": rec.relapses})
        return {"running": self._thread is not None, "dry_run": bool(self.policy.dry_run),
                "signals": dict((s.name, {"value": s.value, "on": s.trigger.on, "high": s.high, "low": s.low}) for s in self._signals),
                "records": recs, "counts": dict(self.counts),
                "last": self.decisions[-5:]}


def _psi(snap, res):
    d = snap.get("pressure", {}).get(res, {}).get("some")
    return None if not d else d.get("avg10", 0.0)
