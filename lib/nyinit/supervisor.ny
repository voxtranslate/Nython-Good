# nython: module    (import it by name: it runs in a module scope of its own)
# nython: python    (Python's binding rule: a name a function binds is its local - round 92)
# lib/nyinit/supervisor.ny - the Supervisor: owns the services, ticks their state machines,
# orders starts and stops by dependency, applies reloads, persists state, reaps orphans.
#
#     import nyinit
#     sup = nyinit.Supervisor(nyinit.load("services.toml"))     # or a dict, or a path
#     sup.start()                          # every autostart service (+ what they require), in order
#     sup.wait_ready("web", timeout=20)    # ticks for you when no background thread runs
#     sup.status("web")["state"]           # "running"
#     sup.stop("web", wait=True); sup.shutdown()
#
# One lock guards everything; `tick()` takes it.  Embed with `start_background()` (a ticker thread)
# or call `tick()` yourself; the daemon runs `run()` on the main thread and a ControlServer beside it.

import os
import sys
import json
import time
import random
import signal
import threading
import collections

from nyinit import config as _config
from nyinit.config import Config, ConfigError
from nyinit.service import Service, signal_group, live_members, group_members, describe_exit

WINDOWS = sys.platform == "win32"
LINUX = sys.platform.startswith("linux")
TERMINAL = ("stopped", "exited", "failed")


class SupervisorError(Exception):
    pass


class AlreadyRunning(SupervisorError):
    pass


_ct_cache = {}


def _pid_identity(pid):
    """The creation time of a live process (with its pid it survives pid reuse), else None."""
    try:
        import psutil
        p = psutil.Process(pid)
        if p.status() == psutil.STATUS_ZOMBIE:
            raise psutil.NoSuchProcess(pid)       # dead, only not reaped yet
        ct = p.create_time()
    except Exception:
        _ct_cache.pop(pid, None)
        return None
    _ct_cache[pid] = ct
    return ct


def _pid_identity_cached(pid):
    return _ct_cache.get(pid) or _pid_identity(pid)


class Supervisor:
    def __init__(self, config, runtime_dir=None, rng=None, clock=None, subreaper=None, governor=None):
        if isinstance(config, str):
            config = _config.load(config)
        elif isinstance(config, dict):
            config = _config.from_dict(config)
        self.config = config
        self.runtime_dir = os.path.abspath(runtime_dir or config.runtime_dir())
        self.config_dir = config.dir
        ld = config.settings.get("log_dir")
        self.log_dir = os.path.abspath(ld if ld and os.path.isabs(ld) else os.path.join(config.dir if ld else self.runtime_dir, ld or "logs"))
        sf = config.settings.get("state_file")
        self.state_path = os.path.abspath(sf if sf and os.path.isabs(sf) else os.path.join(config.dir if sf else self.runtime_dir, sf or "state.json"))
        os.makedirs(self.runtime_dir, exist_ok=True)
        os.makedirs(self.log_dir, exist_ok=True)
        self.rng = rng or random.Random()
        self.clock = clock or time.monotonic
        self.lock = threading.RLock()
        self.events = collections.deque(maxlen=500)
        self.dirty = True
        self.services = {}
        self.order = []
        self.started_wall = time.time()
        self.pid = os.getpid()
        self.shutdown_requested = False
        self.shutdown_reason = ""
        self.reload_requested = False
        self._loop_active = False
        self._ticker = None
        self._ticker_stop = threading.Event()
        self._gov = governor
        self._gov_failed = False
        self._cg = None
        self._cg_tried = False
        self.cgroup_reason = "not probed"
        self._subreaper = False
        self._zombies = {}
        self._last_reap = 0.0
        self._last_state = ""
        self._last_save = 0.0
        self._restored_want = {}
        self.stale_killed = []
        self._build(config)
        if subreaper:
            self.enable_subreaper()

    # ── construction ────────────────────────────────────────────────────────
    def _build(self, config):
        self.order = config.order()
        for name in self.order:
            self.services[name] = Service(config.services[name], self)

    def identity(self, pid):
        return _pid_identity(pid)

    def event(self, name, text):
        self.events.append((time.time(), name, text))
        self.dirty = True

    def enable_subreaper(self):
        """Orphaned descendants of a service reparent to this process (Linux PR_SET_CHILD_SUBREAPER),
        so they are reaped here instead of lingering as zombies or surviving as orphans."""
        if not LINUX:
            return False
        try:
            import ctypes
            libc = ctypes.CDLL(None, use_errno=True)
            if libc.prctl(36, 1, 0, 0, 0) == 0:
                self._subreaper = True
        except Exception:
            self._subreaper = False
        return self._subreaper

    # ── helpers the services call ───────────────────────────────────────────
    def governor(self):
        if self._gov is None and not self._gov_failed:
            try:
                import nysys
                self._gov = nysys.Governor()
                self._gov.start()
            except Exception as e:
                self._gov_failed = True
                self.event("supervisor", "no governor: %s" % e)
        return self._gov

    def cgroup_hierarchy(self):
        if not self._cg_tried:
            self._cg_tried = True
            try:
                import nycgroup
                st = nycgroup.status()
                if st["available"]:
                    self._cg = nycgroup.Hierarchy()
                    try:
                        self._cg.prepare_base()
                    except OSError as e:
                        self.cgroup_reason = "cannot delegate controllers: %s" % e
                        self._cg = None
                else:
                    self.cgroup_reason = st["reason"]
            except Exception as e:
                self.cgroup_reason = "%s" % e
                self._cg = None
        return self._cg

    def use_cgroups(self, hierarchy):
        """Use this nycgroup.Hierarchy (a real one, or a stand-in tree) for the services' limits."""
        self._cg = hierarchy
        self._cg_tried = True

    def release_limits(self, svc):
        if self._gov is not None and svc.pid is not None:
            try:
                self._gov.release(svc.pid)
            except Exception:
                pass

    def dependants(self, name):
        return [s for s in self.services.values() if name in s.spec.after or name in s.spec.requires]

    def requirers(self, name):
        """Services that (transitively) require `name`."""
        out = []
        todo = [name]
        while todo:
            n = todo.pop()
            for s in self.services.values():
                if n in s.spec.requires and s.name not in out and s.name != name:
                    out.append(s.name)
                    todo.append(s.name)
        return out

    def requirements(self, name):
        """What `name` (transitively) requires."""
        out = []
        todo = [name]
        while todo:
            n = todo.pop()
            for r in self.services[n].spec.requires:
                if r not in out and r != name:
                    out.append(r)
                    todo.append(r)
        return out

    def dependants_down(self, svc):
        """True when every dependant that is going down has stopped (a service stops after them)."""
        for d in self.dependants(svc.name):
            if d.going_down() and d.active():
                return False
        return True

    def deps_status(self, svc):
        """"ready", "wait" or "failed:<name>" for what `svc` is waiting on."""
        for n in svc.spec.requires:
            d = self.services[n]
            if d.is_ready():
                continue
            if d.state == "failed":
                return "failed:" + n
            return "wait"
        for n in svc.spec.after:
            if n in svc.spec.requires:
                continue
            d = self.services[n]
            if d.is_ready() or d.settled():
                continue
            return "wait"
        return "ready"

    # ── intents ─────────────────────────────────────────────────────────────
    def _get(self, name):
        try:
            return self.services[name]
        except KeyError:
            raise SupervisorError("no such service: %s" % name)

    def start(self, name=None):
        """Want `name` up (and what it requires).  No name: every autostart service.  Returns the
        names whose intent changed.  Does not wait: see wait_ready()."""
        with self.lock:
            now = self.clock()
            if name is None:
                names = [n for n in self.order if self.services[n].spec.autostart
                         and self._restored_want.get(n) != "down"]
            else:
                names = [name]
                self._get(name)
            todo = []
            for n in names:
                for r in self.requirements(n) + [n]:
                    if r not in todo:
                        todo.append(r)
            for n in self.order:
                if n in todo:
                    self.services[n].user_start(now)
            self.dirty = True
            return todo

    def stop(self, name=None, wait=False, timeout=None):
        """Want `name` down, after everything that requires it.  No name: every service."""
        with self.lock:
            now = self.clock()
            if name is None:
                names = list(self.order)
            else:
                self._get(name)
                names = [name] + self.requirers(name)
            for n in names:
                self.services[n].user_stop(now)
            self.dirty = True
        if wait:
            self.wait_stopped(names, timeout)
        return names

    def restart(self, name, wait=False, timeout=None):
        """Stop `name` (after what requires it, which restarts too) and start it again.  With `wait`,
        returns once the new process is ready."""
        with self.lock:
            now = self.clock()
            self._get(name)
            names = [name] + [n for n in self.requirers(name) if self.services[n].want == "up" or self.services[n].active()]
            before = {n: self.services[n].spawns for n in names}
            for n in names:
                self.services[n].user_restart(now)
            self.dirty = True
        if wait:
            self.wait_for(lambda: all(self.services[n].spawns > before[n] or self.services[n].want == "down" for n in names), timeout)
            self.wait_ready(name, timeout)
        return names

    # ── the clock ───────────────────────────────────────────────────────────
    def tick(self):
        with self.lock:
            now = self.clock()
            for name in list(self.order):
                svc = self.services.get(name)
                if svc is None:
                    continue
                svc.tick(now)
                if svc.removed and not svc.active() and svc.state in TERMINAL:
                    del self.services[name]
                    self.order.remove(name)
            if self._subreaper:
                self._reap_orphans(now)
            self._maybe_save(now)

    def idle(self):
        """Nothing is running, starting or about to: every service is terminal and not wanted up."""
        with self.lock:
            for s in self.services.values():
                if s.active():
                    return False
                if s.state in ("exited", "failed"):
                    continue
                if s.state == "stopped" and s.want == "down":
                    continue
                return False
            return True

    def start_background(self, interval=0.05):
        if self._ticker is not None:
            return
        self._ticker_stop.clear()

        def loop():
            while not self._ticker_stop.is_set():
                try:
                    self.tick()
                except Exception as e:
                    self.event("supervisor", "tick failed: %s: %s" % (type(e).__name__, e))
                self._ticker_stop.wait(interval)
        self._ticker = threading.Thread(target=loop, daemon=True, name="nyinit-ticker")
        self._ticker.start()

    def stop_background(self):
        t, self._ticker = self._ticker, None
        self._ticker_stop.set()
        if t is not None:
            t.join(timeout=2.0)

    # ── waiting (ticks for you when nothing else does) ──────────────────────
    def wait_for(self, cond, timeout=30.0, poll=0.02):
        end = time.monotonic() + (timeout if timeout is not None else 1e9)
        while True:
            with self.lock:
                if cond():
                    return True
            if time.monotonic() >= end:
                return False
            if self._ticker is None and not self._loop_active:
                self.tick()
            time.sleep(poll)

    def wait_state(self, name, states, timeout=30.0):
        svc = self._get(name)
        return self.wait_for(lambda: svc.state in states, timeout)

    def wait_ready(self, name, timeout=30.0):
        """True once `name` is ready (healthy / ran its delay / the oneshot succeeded); False on a
        failed or stopped service or the timeout."""
        svc = self._get(name)

        def cond():
            return svc.is_ready() or svc.state in ("failed",) or (svc.state == "stopped" and svc.want == "down")
        self.wait_for(cond, timeout)
        return svc.is_ready()

    def wait_stopped(self, names, timeout=30.0):
        if isinstance(names, str):
            names = [names]
        svcs = [self._get(n) for n in names]
        return self.wait_for(lambda: all((not s.active()) and s.state in TERMINAL + ("waiting", "backoff") for s in svcs), timeout)

    # ── reporting ───────────────────────────────────────────────────────────
    def status(self, name=None):
        with self.lock:
            now = self.clock()
            if name is not None:
                return self._get(name).info(now)
            return [self.services[n].info(now) for n in self.order]

    def summary(self):
        with self.lock:
            counts = collections.Counter(s.state for s in self.services.values())
            return {"pid": self.pid, "uptime": time.time() - self.started_wall, "config": self.config.path,
                    "runtime_dir": self.runtime_dir, "log_dir": self.log_dir, "services": len(self.services),
                    "states": dict(counts), "subreaper": self._subreaper, "cgroup": self._cg is not None,
                    "cgroup_reason": None if self._cg is not None else self.cgroup_reason,
                    "shutting_down": self.shutdown_requested}

    def logs(self, name, lines=50, stream="all"):
        return self._get(name).logs(lines, stream)

    # ── reload ──────────────────────────────────────────────────────────────
    def reload(self, config=None):
        """Apply a new configuration: services that are new start (if autostart), removed ones stop
        and go, changed ones restart with the new definition, the rest are left alone.  Returns
        {"added", "removed", "changed", "unchanged"}.  A bad file raises ConfigError and changes nothing."""
        with self.lock:
            if config is None:
                if not self.config.path:
                    raise SupervisorError("this supervisor has no configuration file to reload")
                config = _config.load(self.config.path)
            elif isinstance(config, str):
                config = _config.load(config)
            elif isinstance(config, dict):
                config = _config.from_dict(config)
            now = self.clock()
            old = self.services
            added = [n for n in config.order() if n not in old]
            removed = [n for n in self.order if n not in config.services]
            changed = []
            unchanged = []
            for n in self.order:
                if n in config.services:
                    (unchanged if old[n].spec.same_as(config.services[n]) else changed).append(n)
            self.config = config
            self.order = config.order()
            for n in removed:
                svc = old[n]
                svc.removed = True
                svc.user_stop(now)
                self.order.append(n)
            for n in changed:
                svc = old[n]
                spec = config.services[n]
                svc.spec = spec
                if svc.active():
                    svc.user_restart(now)
                elif svc.want == "up":
                    svc.user_start(now)
                svc._make_logs()
            for n in added:
                self.services[n] = Service(config.services[n], self)
            for n in added:
                if config.services[n].autostart:
                    self.start_one_new(n, now)
            self.dirty = True
            self.event("supervisor", "reload: +%d -%d ~%d" % (len(added), len(removed), len(changed)))
            return {"added": added, "removed": removed, "changed": changed, "unchanged": unchanged}

    def start_one_new(self, name, now):
        for r in self.requirements(name) + [name]:
            svc = self.services[r]
            if svc.want != "up":
                svc.user_start(now)

    # ── persistence and recovery ────────────────────────────────────────────
    def _snapshot(self):
        svcs = {}
        for n in self.order:
            s = self.services[n]
            svcs[n] = {"state": s.state, "want": s.persist_want, "pid": s.pid if s.child is not None else None,
                       "pgid": s.pgid if s.child is not None else None,
                       "create_time": s.create_time if s.child is not None else None,
                       "restarts": s.restarts, "failures": s.failures, "spawns": s.spawns,
                       "last_exit": s.last_exit, "last_error": s.last_error,
                       "started": s.started_wall, "stopped": s.stopped_wall}
        return {"version": 1, "supervisor": {"pid": self.pid, "create_time": _pid_identity_cached(self.pid),
                                             "started": self.started_wall, "config": self.config.path,
                                             "runtime_dir": self.runtime_dir},
                "services": svcs}

    def save_state(self):
        with self.lock:
            snap = self._snapshot()
            text = json.dumps(snap, indent=1, sort_keys=True)
            tmp = self.state_path + ".tmp"
            with open(tmp, "w") as f:
                f.write(text)
            os.replace(tmp, self.state_path)
            self._last_state = text
            self._last_save = time.monotonic()
            self.dirty = False
            return snap

    def _maybe_save(self, now):
        if not self.dirty and time.monotonic() - self._last_save < 2.0:
            return
        if time.monotonic() - self._last_save < 0.1:
            return
        try:
            self.save_state()
        except OSError:
            pass

    def read_state(self):
        try:
            with open(self.state_path, "r") as f:
                return json.loads(f.read())
        except (OSError, ValueError):
            return None

    def recover(self):
        """Before starting: refuse when another supervisor owns this state file; end services a crashed
        supervisor left behind (the process group of each recorded live pid, identified by pid and
        creation time, so a reused pid is never touched); restore what the user had stopped."""
        st = self.read_state()
        if not st:
            return {"stale": [], "restored": {}}
        sp = st.get("supervisor", {})
        opid, oct_ = sp.get("pid"), sp.get("create_time")
        if opid and opid != self.pid and oct_ is not None and _pid_identity(opid) == oct_:
            raise AlreadyRunning("a supervisor (pid %d) already owns %s" % (opid, self.state_path))
        stale = []
        for name, rec in st.get("services", {}).items():
            pid, pgid, ct = rec.get("pid"), rec.get("pgid"), rec.get("create_time")
            if pid and ct is not None and _pid_identity(pid) == ct:
                stale.append((name, pid, pgid or pid))
            if name in self.services and rec.get("want") == "down":
                self._restored_want[name] = "down"
        for name, pid, pgid in stale:
            self.event(name, "ending stale process group %d left by a previous supervisor" % pgid)
            signal_group(pgid, signal.SIGTERM)
            signal_group(pgid, signal.SIGCONT)
        end = time.monotonic() + 3.0
        while stale and time.monotonic() < end:
            if not any(live_members(g) for _, _, g in stale):
                break
            time.sleep(0.05)
        for name, pid, pgid in stale:
            if live_members(pgid):
                signal_group(pgid, signal.SIGKILL)
        self.stale_killed = [(n, p) for n, p, g in stale]
        return {"stale": self.stale_killed, "restored": dict(self._restored_want)}

    # ── orphans ─────────────────────────────────────────────────────────────
    def _reap_orphans(self, now):
        t = time.monotonic()
        if t - self._last_reap < 0.5:
            return
        self._last_reap = t
        try:
            import psutil
            kids = psutil.Process().children()
        except Exception:
            return
        leaders = set(s.child.pid for s in self.services.values() if s.child is not None)
        seen = set()
        for k in kids:
            try:
                if k.status() != "zombie" or k.pid in leaders:
                    continue
            except Exception:
                continue
            seen.add(k.pid)
            first = self._zombies.setdefault(k.pid, t)
            if t - first >= 1.0:
                try:
                    os.waitpid(k.pid, os.WNOHANG)
                except OSError:
                    pass
                self._zombies.pop(k.pid, None)
        for pid in list(self._zombies):
            if pid not in seen:
                del self._zombies[pid]

    # ── shutdown and the foreground loop ────────────────────────────────────
    def request_shutdown(self, reason="requested"):
        self.shutdown_requested = True
        self.shutdown_reason = reason

    def shutdown(self, timeout=None):
        """Stop every service (dependants first), end what is left of their groups, release limits and
        cgroups, write the state.  Returns the names of services that had to be killed hard."""
        with self.lock:
            self.shutdown_requested = True
            for s in self.services.values():
                s.shutdown_intent()
        longest = max([s.spec.stop_timeout for s in self.services.values()] or [0.0])
        limit = timeout if timeout is not None else (longest * 2 + 10.0)
        self.stop_background()
        self.wait_for(lambda: not any(s.active() for s in self.services.values()), limit)
        hard = []
        with self.lock:
            for s in self.services.values():
                if s.active():
                    hard.append(s.name)
                    signal_group(s.pgid, signal.SIGKILL, s.pid)
        if hard:
            self.wait_for(lambda: not any(s.active() for s in self.services.values()), 5.0)
        with self.lock:
            for s in self.services.values():
                s._release_cgroup()
                if s.probe is not None:
                    s.probe.stop()
        if self._gov is not None:
            try:
                self._gov.close()
            except Exception:
                pass
        if self._subreaper:
            self._last_reap = 0.0
            self._reap_orphans(self.clock())
        try:
            self.save_state()
        except OSError:
            pass
        return hard

    def run(self, until_idle=False, poll=None):
        """The foreground loop: tick until shutdown is requested (or, with `until_idle`, until every
        service is finished).  Ends by shutting down; returns 1 if a service had failed, else 0."""
        poll = poll or self.config.settings.get("tick") or 0.05
        self._loop_active = True
        failed = False
        try:
            while not self.shutdown_requested:
                if self.reload_requested:
                    self.reload_requested = False
                    try:
                        self.reload()
                    except Exception as e:
                        self.event("supervisor", "reload failed: %s" % e)
                self.tick()
                if until_idle and self.idle():
                    break
                time.sleep(poll)
            failed = any(s.state == "failed" for s in self.services.values())
        finally:
            self._loop_active = False
            self.shutdown()
        return 1 if failed else 0

    def install_signal_handlers(self):
        """SIGTERM/SIGINT: shut down cleanly; SIGHUP: reload.  Main thread only."""
        def on_term(signum, frame):
            self.request_shutdown("signal %d" % signum)

        def on_hup(signum, frame):
            self.reload_requested = True
        signal.signal(signal.SIGTERM, on_term)
        signal.signal(signal.SIGINT, on_term)
        if hasattr(signal, "SIGHUP"):
            signal.signal(signal.SIGHUP, on_hup)

    # ── the control protocol ────────────────────────────────────────────────
    def dispatch(self, req):
        """One request (a dict from the control socket) -> a JSON-able result.  Raises on a bad request."""
        op = req.get("op")
        name = req.get("name")
        wait = bool(req.get("wait", False))
        timeout = float(req.get("timeout", 30.0))
        if op == "ping":
            return {"pong": True, "pid": self.pid}
        if op == "list":
            return [{"name": s["name"], "state": s["state"], "pid": s["pid"], "ready": s["ready"],
                     "restarts": s["restarts"], "last_exit": s["last_exit"], "uptime": s["uptime"]}
                    for s in self.status()]
        if op == "status":
            return self.status(name) if name else {"supervisor": self.summary(), "services": self.status()}
        if op == "start":
            names = self.start(name)
            if wait:
                for n in names:
                    self.wait_ready(n, timeout)
            return {"started": names, "status": [self.status(n)["state"] for n in names]}
        if op == "stop":
            names = self.stop(name, wait=wait, timeout=timeout)
            return {"stopped": names, "states": {n: self.services[n].state for n in names if n in self.services}}
        if op == "restart":
            if not name:
                raise SupervisorError("restart needs a service name")
            names = self.restart(name, wait=wait, timeout=timeout)
            return {"restarted": names, "state": self.services[name].state}
        if op == "logs":
            if not name:
                raise SupervisorError("logs needs a service name")
            return {"lines": self.logs(name, int(req.get("lines", 50)), req.get("stream", "all"))}
        if op == "events":
            n = int(req.get("lines", 50))
            return [{"time": t, "service": s, "text": x} for t, s, x in list(self.events)[-n:]]
        if op == "reload":
            return self.reload()
        if op == "shutdown":
            self.request_shutdown("control")
            return {"shutting_down": True}
        raise SupervisorError("unknown operation %r" % (op,))
