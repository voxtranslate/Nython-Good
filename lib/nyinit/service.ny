# nython: module    (import it by name: it runs in a module scope of its own)
# nython: python    (Python's binding rule: a name a function binds is its local - round 92)
# lib/nyinit/service.ny - one supervised service: the process, its state machine, restart policy
# with exponential backoff and jitter, stop escalation over the whole process group, health,
# resource limits, captured output.  Everything happens in `tick(now)`, called by the Supervisor
# with its lock held; nothing here blocks (health checks run on probe threads, stops are deadlines).
#
# States
#   stopped   no process, not wanted (or just stopped)      waiting   wanted, dependencies not ready
#   running   process alive (ready=True once healthy)       stopping  stop signal sent / draining
#   backoff   crashed; restart scheduled at next_start      exited    ran to completion with a success code
#   failed    gave up: restart limit, failing exit with policy never, a failed dependency, a start error

import os
import sys
import time
import signal

from nyinit.logs import RotatingLog, as_bytes, tail_lines
from nyinit.health import Probe

WINDOWS = sys.platform == "win32"
LINUX = sys.platform.startswith("linux")
ACTIVE = ("running", "stopping")
SIGKILL = getattr(signal, "SIGKILL", 9)      # Windows has no SIGKILL/SIGCONT: os_kill ends the job
SIGCONT = getattr(signal, "SIGCONT", 18)


class SpawnError(Exception):
    pass


# ── processes and groups ─────────────────────────────────────────────────────

class Child:
    """A process started with os_spawn: it leads a process group of its own, its output is piped
    (stderr merged into stdout when `merge`), and the runtime reaps it."""

    def __init__(self, cmd, cwd=None, env=None, env_inherit=True, merge=True):
        kw = {"raw_output": True, "merge": bool(merge)}
        if cwd:
            kw["cwd"] = cwd
        if env:
            kw["env"] = dict(env)
        if not env_inherit:
            kw["env_replace"] = True
        self.pid = os_spawn(cmd, **kw)
        self.pgid = self.pid
        self.returncode = None

    def read(self):
        r = os_proc_read(self.pid)
        return as_bytes(r["stdout"]), as_bytes(r["stderr"])

    def poll(self):
        if self.returncode is None:
            self.returncode = os_poll(self.pid)
        return self.returncode


def group_members(pgid):
    """[(pid, state)] of the processes of group `pgid` (state "Z" is a zombie: dead, not yet reaped)."""
    out = []
    if LINUX:
        try:
            names = os.listdir("/proc")
        except OSError:
            names = []
        for n in names:
            if not n.isdigit():
                continue
            try:
                with open("/proc/%s/stat" % n, "r") as f:
                    s = f.read()
            except OSError:
                continue
            rest = s[s.rfind(")") + 2:].split()
            if len(rest) > 3 and int(rest[2]) == pgid:
                out.append((int(n), rest[0]))
        return out
    if not WINDOWS:
        try:
            os.killpg(pgid, 0)
            out.append((pgid, "S"))
        except OSError:
            pass
    return out


def live_members(pgid):
    return [p for p, st in group_members(pgid) if st != "Z"]


def signal_group(pgid, sig, pid=None):
    """Send `sig` to a process group (a Windows job through os_kill).  Never to pid <= 1, nor to our own group."""
    if pgid is None or pgid <= 1:
        return False
    if WINDOWS:
        return bool(os_kill(pid or pgid, sig))
    if pgid == os.getpgrp():
        return False
    try:
        os.killpg(pgid, sig)
        return True
    except (ProcessLookupError, PermissionError):
        return False


def describe_exit(code):
    if code is None:
        return "no exit status"
    if code < 0:
        try:
            return "killed by signal %s" % signal.Signals(-code).name
        except ValueError:
            return "killed by signal %d" % -code
    return "exit status %d" % code


# ── the service ──────────────────────────────────────────────────────────────

class Service:
    def __init__(self, spec, sup):
        self.spec = spec
        self.sup = sup
        self.name = spec.name
        self.state = "stopped"
        self.want = "down"
        self.persist_want = "down"      # what a restart of the daemon restores
        self.child = None
        self.pid = None
        self.pgid = None
        self.started_at = None
        self.started_wall = None
        self.stopped_wall = None
        self.spawns = 0
        self.restarts = 0               # automatic restarts performed
        self.failures = 0               # consecutive failures (the backoff exponent)
        self.restart_times = []
        self.next_start = None
        self.last_exit = None
        self.last_error = ""
        self.last_backoff = None
        self.backoffs = []
        self.ready = False
        self.unhealthy = False
        self.failed_by_dep = False
        self.restart_pending = False
        self.stop_requested = False
        self.stop_reason = ""
        self.stop_failure = False
        self.stop_deadline = None
        self.stop_killed = False
        self.kill_deadline = None
        self.pending_exit = None
        self.exit_time = None
        self.create_time = None
        self.ready_at = None
        self.dep_stop = False
        self.probe = None
        self.cg = None
        self.limit_notes = []
        self.limit_backend = {}
        self.stale_pids = []
        self.removed = False
        self.log_main = None
        self.log_err = None
        self._make_logs()

    # -- logs --
    def _make_logs(self):
        lg = self.spec.log
        path = lg["file"]
        if path:
            path = path if os.path.isabs(path) else os.path.join(self.sup.config_dir, path)
        else:
            path = os.path.join(self.sup.log_dir, self.name + ".log")
        self.log_path = path
        self.log_main = RotatingLog(path, lg["max_bytes"], lg["backups"])
        self.log_err = None
        if not lg["merge_stderr"]:
            self.log_err = RotatingLog(os.path.splitext(path)[0] + ".err.log", lg["max_bytes"], lg["backups"])

    def logs(self, lines=50, stream="all"):
        paths = []
        if stream in ("all", "out", "stdout"):
            paths += self.log_main.files()
        if stream in ("all", "err", "stderr") and self.log_err is not None:
            paths += self.log_err.files()
        return tail_lines(paths, lines)

    def _pump(self):
        if self.child is None:
            return
        out, err = self.child.read()
        if out:
            self.log_main.write(out)
        if err:
            (self.log_err or self.log_main).write(err)

    # -- predicates the Supervisor and the dependants ask --
    def active(self):
        return self.child is not None or self.pending_exit is not None or self.state == "stopping"

    def is_ready(self):
        return (self.state == "running" and self.ready) or self.state == "exited"

    def settled(self):
        """For `after`: it will not become ready by itself (or already is)."""
        return self.is_ready() or self.state == "failed" or (self.want == "down" and not self.active())

    def going_down(self):
        return self.want == "down" or self.restart_pending

    # -- user intents (called with the supervisor lock held) --
    def user_start(self, now):
        self.want = "up"
        self.persist_want = "up"
        self.restart_pending = False
        if self.state in ("failed", "exited", "stopped", "waiting"):
            if self.state in ("failed", "exited"):
                self.state = "stopped"
            self.failures = 0
            self.restart_times = []
            self.failed_by_dep = False
        elif self.state == "backoff":
            self.next_start = now
            self.failures = 0

    def user_stop(self, now):
        self.want = "down"
        self.persist_want = "down"
        self.restart_pending = False
        if self.state in ("backoff", "waiting", "failed", "exited"):
            self.state = "stopped"
            self.failed_by_dep = False

    def user_restart(self, now):
        self.want = "up"
        self.persist_want = "up"
        self.failures = 0
        self.restart_times = []
        self.failed_by_dep = False
        if self.child is not None or self.state == "stopping":
            self.restart_pending = True
        elif self.state in ("failed", "exited"):
            self.state = "stopped"
        elif self.state == "backoff":
            self.next_start = now

    def shutdown_intent(self):
        """The daemon is ending: stop without changing what a restart restores."""
        self.want = "down"
        self.restart_pending = False
        if self.state in ("backoff", "waiting", "failed", "exited"):
            self.state = "stopped"

    # -- the clock --
    def tick(self, now):
        if self.child is not None:
            self._pump()
            if self.pending_exit is None:
                code = self.child.poll()
                if code is not None:
                    self._pump()
                    self._on_leader_exit(code, now)
        if self.pending_exit is not None:
            self._drain(now)
            if self.pending_exit is not None:
                self.state = "stopping"
                return
        st = self.state
        if st == "running":
            self._tick_running(now)
        elif st == "stopping":
            self._tick_stopping(now)
        elif st in ("stopped", "waiting", "backoff") or (st == "failed" and self.failed_by_dep):
            self._tick_idle(now)

    def _tick_idle(self, now):
        if self.want != "up":
            if self.state in ("waiting", "backoff"):
                self.state = "stopped"
            return
        if self.state == "backoff" and now < self.next_start:
            return
        dep = self.sup.deps_status(self)
        if dep == "ready":
            self.failed_by_dep = False
            self._spawn(now)
        elif dep.startswith("failed"):
            self.state = "failed"
            self.failed_by_dep = True
            self.last_error = "dependency %s failed" % dep.split(":", 1)[1]
        elif self.state != "backoff":
            self.failed_by_dep = False
            self.state = "waiting"

    def _tick_running(self, now):
        spec = self.spec
        if (self.want == "down" or self.restart_pending) and not self.stop_requested:
            if self.sup.dependants_down(self):
                self.begin_stop(now, "restart" if self.restart_pending else "stop requested")
            return
        for r in spec.requires:
            if self.sup.services[r].state == "failed":
                self.dep_stop = True
                self.begin_stop(now, "dependency %s failed" % r)
                return
        if spec.type == "oneshot":
            return
        age = now - self.started_at
        if not self.ready:
            if self.probe is not None:
                if self.probe.ok_streak >= spec.health["success_threshold"]:
                    self._become_ready(now)
                elif age > spec.start_timeout:
                    self.begin_stop(now, "not ready within %gs (%s)" % (spec.start_timeout, self.probe.last), failure=True)
            elif age >= spec.ready_delay:
                self._become_ready(now)
            return
        if self.probe is not None:
            if self.probe.fail_streak >= spec.health["retries"]:
                self.unhealthy = True
                if spec.restart_on_unhealthy:
                    self.begin_stop(now, "unhealthy: %s" % self.probe.last, failure=True)
                    return
            elif self.unhealthy and self.probe.ok_streak >= spec.health["success_threshold"]:
                self.unhealthy = False
        if self.failures and age >= spec.stable_after:
            self.failures = 0

    def _become_ready(self, now):
        self.ready = True
        self.ready_at = now
        self.sup.event(self.name, "ready")
        self._apply_tree_priorities()

    def _tick_stopping(self, now):
        if self.pending_exit is not None:
            return          # _drain decides
        if self.child is not None and not self.stop_killed and now >= self.stop_deadline:
            self._escalate(now)
        elif self.child is not None and self.sup._gov is not None and not WINDOWS:
            # the governor may have stopped it (SIGSTOP) in the instant before its limit was released:
            # a stopped process does not see the stop signal
            signal_group(self.pgid, SIGCONT)

    def _escalate(self, now):
        signal_group(self.pgid, SIGKILL, self.pid)
        self.stop_killed = True
        self.kill_deadline = now + 5.0
        self.sup.event(self.name, "SIGKILL after %gs" % self.spec.stop_timeout)

    # -- starting --
    def _command(self):
        spec = self.spec
        cmd = spec.command
        if self.cg is not None and not WINDOWS:
            procs = os.path.join(self.cg.path, "cgroup.procs")
            if spec.shell:
                return ["/bin/sh", "-c", 'echo $$ > "$0" 2>/dev/null; exec /bin/sh -c "$1"', procs, cmd]
            return ["/bin/sh", "-c", 'echo $$ > "$0" 2>/dev/null; exec "$@"', procs] + list(cmd)
        return cmd

    def _prepare_cgroup(self):
        """The cgroup for this service's cpu/memory/pids/io limits, or None (limit_notes say why)."""
        lim = self.spec.limits
        self.cg = None
        wants = [k for k in ("cpu_percent", "memory", "pids_max", "io_max") if lim.get(k) is not None]
        self.limit_backend = {}
        if not wants or lim.get("cgroup", "auto") == "no":
            return
        mode = lim.get("cgroup", "auto")
        h = self.sup.cgroup_hierarchy()
        if h is None:
            why = self.sup.cgroup_reason
            if mode == "yes":
                raise SpawnError("limits.cgroup = yes but cgroup v2 is not usable here: %s" % why)
            self.limit_notes.append("cgroup unavailable (%s)" % why)
            return
        try:
            g = h.create("nyinit/" + self.name)
            if lim.get("cpu_percent") is not None:
                g.set_cpu_max(percent=lim["cpu_percent"])
                self.limit_backend["cpu_percent"] = "cgroup"
            if lim.get("memory") is not None:
                g.set_memory_max(lim["memory"])
                self.limit_backend["memory"] = "cgroup"
            if lim.get("pids_max") is not None:
                g.set_pids_max(lim["pids_max"])
                self.limit_backend["pids_max"] = "cgroup"
            if lim.get("io_max") is not None:
                io = lim["io_max"]
                g.set_io_max(io["dev"], io.get("rbps"), io.get("wbps"), io.get("riops"), io.get("wiops"))
                self.limit_backend["io_max"] = "cgroup"
            self.cg = g
        except OSError as e:
            self.cg = None
            self.limit_backend = {}
            if mode == "yes":
                raise SpawnError("limits.cgroup = yes: %s" % e)
            self.limit_notes.append("cgroup not used (%s)" % e)

    def _spawn(self, now):
        spec = self.spec
        self.limit_notes = []
        self.unhealthy = False
        if self.state == "backoff":
            self.restart_times.append(now)
            self.restarts += 1
        try:
            self._prepare_cgroup()
            env = dict(spec.env)
            env["NYINIT_SERVICE"] = self.name
            child = Child(self._command(), spec.cwd, env, spec.env_inherit, spec.log["merge_stderr"])
        except (OSError, SpawnError) as e:
            self.last_error = "cannot start: %s" % e
            self.sup.event(self.name, self.last_error)
            self._release_cgroup()
            self.last_exit = 127
            self.stopped_wall = time.time()
            self._after_exit(127, now, now, self.last_error)
            return
        self.spawns += 1
        self.child = child
        self.pid = child.pid
        self.pgid = child.pgid
        self.started_at = now
        self.create_time = self.sup.identity(child.pid)
        self.started_wall = time.time()
        self.stopped_wall = None
        self.ready = False
        self.stop_requested = False
        self.stop_failure = False
        self.stop_reason = ""
        self.stop_killed = False
        self.dep_stop = False
        self.restart_pending = False
        self.next_start = None
        self.last_error = ""
        self.state = "running"
        self.sup.event(self.name, "started pid %d" % child.pid)
        self._apply_limits(child.pid)
        if spec.health is not None and spec.type == "simple":
            self.probe = Probe(self.name, spec.health, spec.cwd, None)
        else:
            self.probe = None
        self.sup.dirty = True

    def _apply_limits(self, pid):
        lim = self.spec.limits
        if not lim or WINDOWS:
            return
        gov = None
        if lim.get("cpu_percent") is not None and "cpu_percent" not in self.limit_backend:
            gov = self.sup.governor()
            if gov is None:
                self.limit_notes.append("cpu_percent not applied (the governor needs psutil)")
            else:
                try:
                    gov.limit_cpu(pid, lim["cpu_percent"], tree=True)
                    self.limit_backend["cpu_percent"] = "governor"
                except Exception as e:
                    self.limit_notes.append("cpu_percent not applied: %s" % e)
        if lim.get("memory") is not None and "memory" not in self.limit_backend:
            gov = self.sup.governor()
            if gov is None:
                self.limit_notes.append("memory not applied (the governor needs psutil)")
            else:
                try:
                    gov.cap_memory(pid, lim["memory"], action=lim.get("memory_action", "kill"), tree=True)
                    self.limit_backend["memory"] = "governor"
                except Exception as e:
                    self.limit_notes.append("memory not applied: %s" % e)
        if lim.get("pids_max") is not None and "pids_max" not in self.limit_backend:
            self.limit_notes.append("pids_max needs cgroup v2 (not applied)")
        if lim.get("io_max") is not None and "io_max" not in self.limit_backend:
            self.limit_notes.append("io_max needs cgroup v2 (not applied)")
        if lim.get("nice") is not None:
            try:
                os.setpriority(os.PRIO_PGRP, self.pgid, lim["nice"])
                self.limit_backend["nice"] = "setpriority"
            except OSError as e:
                self.limit_notes.append("nice not applied: %s" % e)
        if lim.get("ionice") is not None:
            self._apply_ionice([pid])

    def _apply_ionice(self, pids):
        lim = self.spec.limits
        try:
            import psutil
        except ImportError:
            self.limit_notes.append("ionice not applied (needs psutil)")
            return
        cls, val = lim["ionice"]
        for pid in pids:
            try:
                psutil.Process(pid).ionice(cls, val)
                self.limit_backend["ionice"] = "ioprio"
            except Exception as e:
                if "ionice not applied" not in " ".join(self.limit_notes):
                    self.limit_notes.append("ionice not applied: %s" % e)

    def _apply_tree_priorities(self):
        """Children forked before a limit reached them: bring the whole group in line."""
        lim = self.spec.limits
        if not lim or self.pgid is None or WINDOWS:
            return
        members = live_members(self.pgid)
        if lim.get("ionice") is not None and len(members) > 1:
            self._apply_ionice(members)
        if lim.get("nice") is not None and len(members) > 1:
            try:
                os.setpriority(os.PRIO_PGRP, self.pgid, lim["nice"])
            except OSError:
                pass

    # -- stopping --
    def begin_stop(self, now, reason, failure=False):
        if self.child is None or self.stop_requested:
            return
        self.sup.release_limits(self)
        self.stop_requested = True
        self.stop_reason = reason
        self.stop_failure = failure
        self.stop_deadline = now + self.spec.stop_timeout
        self.stop_killed = False
        self.ready = False
        self.state = "stopping"
        if self.probe is not None:
            self.probe.stop()
        self.sup.event(self.name, "stopping (%s)" % reason)
        sig = self.spec.stop_signal
        signal_group(self.pgid, sig, self.pid)
        if not WINDOWS:
            signal_group(self.pgid, SIGCONT)
        if self.spec.stop_timeout <= 0:
            self._escalate(now)

    def _on_leader_exit(self, code, now):
        self.pending_exit = code
        self.exit_time = now
        if self.probe is not None:
            self.probe.stop()
        self.sup.release_limits(self)
        if not self.stop_requested:
            # it ended by itself: whatever it left behind is ended with it
            if live_members(self.pgid):
                self.stop_deadline = now + self.spec.stop_timeout
                self.stop_killed = False
                signal_group(self.pgid, self.spec.stop_signal, self.pid)
                if not WINDOWS:
                    signal_group(self.pgid, SIGCONT)
                self.sup.event(self.name, "leader exited (%s); ending the rest of its group" % describe_exit(code))

    def _drain(self, now):
        members = [] if WINDOWS else live_members(self.pgid)
        if members:
            if not self.stop_killed and now >= (self.stop_deadline if self.stop_deadline is not None else now):
                signal_group(self.pgid, SIGKILL)
                self.stop_killed = True
                self.kill_deadline = now + 5.0
                self.sup.event(self.name, "SIGKILL to %d leftover process(es)" % len(members))
                return
            if not self.stop_killed or now < self.kill_deadline:
                return
            self.last_error = "processes survived SIGKILL: %s" % members
        code = self.pending_exit
        self.pending_exit = None
        self._finish_exit(code, now)

    def _release_cgroup(self):
        if self.cg is not None:
            try:
                self.cg.remove(kill=True, timeout=1.0)
            except OSError as e:
                self.limit_notes.append("cgroup left behind: %s" % e)
            self.cg = None

    def _finish_exit(self, code, now):
        self._pump()
        self.child = None
        started = self.started_at if self.started_at is not None else now
        self._release_cgroup()
        self.stopped_wall = time.time()
        self.last_exit = code
        self.ready = False
        self.sup.event(self.name, "exited: %s" % describe_exit(code))
        self.sup.dirty = True
        self._after_exit(code, started, now)

    def _after_exit(self, code, started, now, why=None):
        spec = self.spec
        stopped_clean = self.stop_requested and not self.stop_failure
        was_dep = self.dep_stop
        self.stop_requested = False
        self.stop_killed = False
        self.dep_stop = False
        self.restart_pending = False
        if was_dep:
            self.state = "failed"
            self.failed_by_dep = True
            self.last_error = "stopped: a required dependency failed"
            return
        if stopped_clean:
            self.failures = 0
            self.state = "stopped"
            return
        if now - started >= spec.stable_after:
            self.failures = 0
        success = code in spec.success_codes and not self.stop_failure
        reason = self.stop_reason if self.stop_failure else ""
        self.stop_failure = False
        self.stop_reason = ""
        if success:
            self.failures = 0
            if spec.restart == "always":
                self._schedule_restart(now, "exited %s" % describe_exit(code))
            else:
                self.state = "exited"
            return
        self.failures += 1
        self.last_error = why or (describe_exit(code) + ((" (%s)" % reason) if reason else ""))
        if spec.restart in ("on-failure", "always"):
            self._schedule_restart(now, self.last_error)
        else:
            self.state = "failed"

    def _schedule_restart(self, now, why):
        spec = self.spec
        if spec.restart_window > 0:
            self.restart_times = [t for t in self.restart_times if now - t < spec.restart_window]
        if spec.max_restarts and len(self.restart_times) >= spec.max_restarts:
            self.state = "failed"
            self.last_error = "restart limit reached (%d restarts within %gs); last: %s" % (
                spec.max_restarts, spec.restart_window, why)
            self.sup.event(self.name, self.last_error)
            return
        delay = spec.restart_delay * (spec.backoff_factor ** max(self.failures - 1, 0))
        delay = min(delay, spec.max_delay)
        if spec.jitter:
            delay *= 1.0 + self.sup.rng.uniform(-spec.jitter, spec.jitter)
        delay = max(delay, 0.0)
        self.next_start = now + delay
        self.last_backoff = delay
        self.backoffs.append(round(delay, 4))
        if len(self.backoffs) > 50:
            del self.backoffs[0]
        self.state = "backoff"
        self.sup.event(self.name, "restart in %.2fs (%s)" % (delay, why))

    # -- reporting --
    def info(self, now):
        spec = self.spec
        d = {"name": self.name, "state": self.state, "want": self.want, "type": spec.type,
             "pid": self.pid if self.child is not None else None, "ready": self.is_ready(),
             "unhealthy": self.unhealthy, "restarts": self.restarts, "failures": self.failures,
             "spawns": self.spawns, "last_exit": self.last_exit, "last_error": self.last_error,
             "uptime": (now - self.started_at) if (self.child is not None and self.started_at is not None) else None,
             "next_restart_in": max(self.next_start - now, 0.0) if (self.state == "backoff" and self.next_start is not None) else None,
             "last_backoff": self.last_backoff, "backoffs": list(self.backoffs),
             "after": list(spec.after), "requires": list(spec.requires),
             "command": spec.command, "log": self.log_path, "description": spec.description,
             "limits": dict(spec.limits), "limit_backend": dict(self.limit_backend),
             "limit_notes": list(self.limit_notes), "stop_reason": self.stop_reason,
             "health": self.probe.snapshot() if self.probe is not None else None}
        if self.cg is not None:
            d["cgroup"] = self.cg.path
            d["cgroup_usage"] = self.cg.usage()
        return d
