# nython: module    (import it by name: it runs in a module scope of its own)
# nython: python    (Python's binding rule: a name a function binds is its local - round 92)
# lib/nyinit/limiter.ny - limits on a process that is not a service: a detached governor that outlives
# the command that asked for it (nysys's `limit_process` blocks the caller and is forgotten when it
# returns).  Each limit is one background process running nysys.Governor on the target's tree; it ends
# when the target exits, after `duration`, or on SIGTERM (`unlimit`), always continuing what it had
# stopped.  Records live in the registry directory (NYINIT_LIMIT_DIR, default ~/.nyinit/limits) as
# <pid>.json so any later command - or agent - can list and end them.
#
#     import nyinit.limiter as lim
#     rec = lim.start(pid, cpu=30, memory="512M")      # returns at once, the limit keeps running
#     lim.listing()                                    # [record, ...] (dead ones pruned)
#     lim.stop(pid)                                    # releases the target
#
# Linux/macOS only (the governor duty-cycles with SIGSTOP/SIGCONT).

import os
import sys
import json
import time
import signal

from nyinit.config import parse_size, ConfigError


class LimitError(Exception):
    pass


def registry_dir():
    d = os.environ.get("NYINIT_LIMIT_DIR")
    if not d:
        d = os.path.join(os.path.expanduser("~"), ".nyinit", "limits")
    os.makedirs(d, exist_ok=True)
    return d


def _record_path(pid, rdir=None):
    return os.path.join(rdir or registry_dir(), "%d.json" % pid)


def _alive(pid):
    from nyinit.supervisor import _pid_identity
    return pid is not None and pid > 0 and _pid_identity(pid) is not None


def _read(path):
    try:
        with open(path, "r") as f:
            return json.loads(f.read())
    except (OSError, ValueError):
        return None


def listing(rdir=None):
    """Live limits; a record whose limiter or target is gone is removed."""
    rdir = rdir or registry_dir()
    out = []
    for n in sorted(os.listdir(rdir)):
        if not n.endswith(".json"):
            continue
        p = os.path.join(rdir, n)
        rec = _read(p)
        if not rec or not _alive(rec.get("limiter")) or not _alive(rec.get("target")):
            try:
                os.remove(p)
            except OSError:
                pass
            continue
        out.append(rec)
    return out


def _engine_args():
    try:
        with open("/proc/self/cmdline", "r") as f:
            return ["--vm"] if "--vm" in f.read().split("\0") else []
    except OSError:
        return []


def start(pid, cpu=None, memory=None, action="kill", duration=None, tree=True, rdir=None, timeout=20.0):
    """Limit `pid` (and its descendants) to `cpu` percent of one core and/or `memory` bytes of RSS
    ("512M" works).  Returns the record once the limiter is running.  Raises LimitError for a target
    that is protected (init, this process and its ancestors), gone, or already limited."""
    if sys.platform == "win32":
        raise LimitError("process limits need SIGSTOP/SIGCONT: not available on Windows")
    if cpu is None and memory is None:
        raise LimitError("give cpu (percent) and/or memory")
    if cpu is not None and not float(cpu) > 0:
        raise LimitError("cpu must be positive")
    mem = parse_size(memory, "memory") if memory is not None else None
    import nysys
    try:
        nysys._check_target(pid)
    except nysys.Refused as e:
        raise LimitError(str(e))
    if not _alive(pid):
        raise LimitError("no such process: %d" % pid)
    rdir = rdir or registry_dir()
    existing = _read(_record_path(pid, rdir))
    if existing and _alive(existing.get("limiter")):
        raise LimitError("process %d is already limited (limiter %d); unlimit it first" % (pid, existing["limiter"]))
    argv = [sys.executable] + _engine_args() + ["-m", "nyinit", "_limiter", str(pid), "--dir", rdir,
                                                "--action", action, "--tree" if tree else "--no-tree"]
    if cpu is not None:
        argv += ["--cpu", repr(float(cpu))]
    if mem is not None:
        argv += ["--memory", str(mem)]
    if duration is not None:
        argv += ["--for", repr(float(duration))]
    limiter = os_spawn(argv, raw_output=True)
    end = time.time() + timeout
    while time.time() < end:
        rec = _read(_record_path(pid, rdir))
        if rec and rec.get("limiter") == limiter:
            return rec
        if os_poll(limiter) is not None:
            r = os_proc_read(limiter)
            msg = r["stderr"] or r["stdout"]
            raise LimitError("the limiter exited: %s" % (msg.decode() if isinstance(msg, bytes) else msg).strip())
        time.sleep(0.05)
    raise LimitError("the limiter did not start in %gs" % timeout)


def stop(pid, rdir=None, timeout=10.0):
    """End the limit on `pid`: the limiter continues the target and exits.  False when none was active."""
    rec = _read(_record_path(pid, rdir))
    if not rec:
        return False
    lp = rec.get("limiter")
    if _alive(lp):
        try:
            os.kill(lp, signal.SIGTERM)
        except OSError:
            pass
        end = time.time() + timeout
        while time.time() < end and _alive(lp):
            time.sleep(0.05)
        if _alive(lp):
            try:
                os.kill(lp, signal.SIGKILL)
            except OSError:
                pass
            try:
                os.kill(pid, signal.SIGCONT)
            except OSError:
                pass
    try:
        os.remove(_record_path(pid, rdir))
    except OSError:
        pass
    return True


def run_limiter(pid, rdir, cpu=None, memory=None, action="kill", duration=None, tree=True):
    """The limiter process itself (`nyinit _limiter`)."""
    import nysys
    stopping = []

    def on_term(signum, frame):
        stopping.append(signum)
    signal.signal(signal.SIGTERM, on_term)
    signal.signal(signal.SIGINT, on_term)
    gov = nysys.Governor()
    try:
        if cpu is not None:
            gov.limit_cpu(pid, cpu, tree=tree)
        if memory is not None:
            gov.cap_memory(pid, memory, action=action, tree=tree)
    except Exception as e:
        sys.stderr.write("%s\n" % e)
        return 1
    rec = {"target": pid, "limiter": os.getpid(), "cpu": cpu, "memory": memory, "action": action,
           "tree": tree, "started": time.time(), "until": (time.time() + duration) if duration else None}
    path = _record_path(pid, rdir)
    tmp = path + ".%d.tmp" % os.getpid()
    with open(tmp, "w") as f:
        f.write(json.dumps(rec))
    os.replace(tmp, path)
    end = time.monotonic() + duration if duration else None
    try:
        while not stopping and (gov.limits or gov.caps) and (end is None or time.monotonic() < end):
            gov.step()
    finally:
        gov.close()
        cur = _read(path)
        if cur and cur.get("limiter") == os.getpid():
            try:
                os.remove(path)
            except OSError:
                pass
    return 0
