# nython: module    (import it by name: it runs in a module scope of its own)
# nython: python    (Python's binding rule: a name a function binds is its local - round 92)
# lib/nycgroup.ny - Linux control groups, version 2 (round 92).  Written in the subset CPython runs too.
#
#     import nycgroup
#     nycgroup.available()                 # can this process enforce limits with cgroup v2?
#     h = nycgroup.Hierarchy()             # the real one (or Hierarchy(root=dir) for a tree of files)
#     g = h.create("nyinit/web")           # a child group below this process's own group
#     g.set_cpu_max(percent=50); g.set_memory_max(256 << 20); g.set_pids_max(100)
#     g.add_pid(child.pid)                 # move a process in
#     g.cpu_stat(), g.memory_current(), g.pids_current(), g.memory_events()
#     g.kill(); g.remove()
#
# Honesty first.  Most containers mount cgroup v2 read-only, or give a process no controllers to
# hand out, or still run the v1 hierarchies; then `available()` is False and `status()` says why
# (`mounted`, `version`, `writable`, `controllers`, `reason`).  Nothing here pretends: a limit that
# cannot be set raises `CgroupError` naming the file and the kernel's answer.  The logic (parsing,
# the file protocol, the controller delegation walk) is tested against a tree of ordinary files
# (`Hierarchy(root=dir, fake=True)` makes the control files a kernel would) and, where the host
# allows it, against the kernel.
#
# The delegation rule (cgroup-v2 "no internal processes"): a group that has processes cannot give
# controllers to its children, except the root.  `Hierarchy.create` enables the controllers a
# limit needs along the path it makes; if a parent on the way has processes, the kernel's EBUSY
# comes back as a CgroupError - `prepare_base(move_self=True)` is the (opt-in) way out: it moves
# this process into a leaf `supervisor` below its group first, as systemd's delegation docs advise.

import os
import sys
import errno

LIMIT_CONTROLLERS = ("cpu", "memory", "pids", "io")
DEFAULT_PERIOD = 100000

_STANDARD_FILES = {      # what a kernel puts in a new group (for the file-tree stand-in)
    "cgroup.procs": "",
    "cgroup.controllers": "",
    "cgroup.subtree_control": "",
    "cgroup.events": "populated 0\nfrozen 0\n",
    "cpu.max": "max %d\n" % DEFAULT_PERIOD,
    "cpu.stat": "usage_usec 0\nuser_usec 0\nsystem_usec 0\nnr_periods 0\nnr_throttled 0\nthrottled_usec 0\n",
    "memory.max": "max\n",
    "memory.high": "max\n",
    "memory.current": "0\n",
    "memory.events": "low 0\nhigh 0\nmax 0\noom 0\noom_kill 0\noom_group_kill 0\n",
    "memory.stat": "anon 0\nfile 0\n",
    "pids.max": "max\n",
    "pids.current": "0\n",
    "io.max": "",
    "io.stat": "",
}


class CgroupError(OSError):
    """A cgroup operation the host did not allow, with the file and the kernel's answer."""


# ── parsing (pure) ───────────────────────────────────────────────────────────

def parse_flat_keyed(text):
    """`cpu.stat`, `memory.events`, `memory.stat`, `cgroup.events`: "key value" lines -> {key: int}."""
    out = {}
    for line in text.splitlines():
        parts = line.split()
        if len(parts) == 2:
            try:
                out[parts[0]] = int(parts[1])
            except ValueError:
                out[parts[0]] = parts[1]
    return out


def parse_cpu_max(text):
    """"max 100000" / "50000 100000" -> (quota_us or None for max, period_us)."""
    parts = text.split()
    if not parts:
        raise ValueError("empty cpu.max")
    quota = None if parts[0] == "max" else int(parts[0])
    period = int(parts[1]) if len(parts) > 1 else DEFAULT_PERIOD
    return quota, period


def format_cpu_max(quota, period=DEFAULT_PERIOD):
    return "%s %d" % ("max" if quota is None else str(int(quota)), int(period))


def cpu_percent_to_max(percent, period=DEFAULT_PERIOD):
    """A percentage of one CPU (100 = one core, 250 = two and a half) -> (quota_us, period_us).
    The kernel's minimum quota is 1000 us."""
    if percent <= 0:
        raise ValueError("cpu percent must be positive")
    quota = int(round(percent * period / 100.0))
    return max(quota, 1000), period


def parse_limit(text):
    """memory.max / memory.high / pids.max: "max" -> None, else an int."""
    text = text.strip()
    return None if text == "max" else int(text)


def parse_io_max(text):
    """io.max lines "8:0 rbps=1048576 wbps=max riops=max wiops=max" -> {"8:0": {"rbps": 1048576, "wbps": None, ...}}."""
    out = {}
    for line in text.splitlines():
        parts = line.split()
        if not parts:
            continue
        d = {"rbps": None, "wbps": None, "riops": None, "wiops": None}
        for kv in parts[1:]:
            k, _, v = kv.partition("=")
            d[k] = None if v == "max" else int(v)
        out[parts[0]] = d
    return out


def format_io_max(dev, rbps=None, wbps=None, riops=None, wiops=None):
    """The line to write to io.max.  Only the given limits are in it (the kernel keeps the others);
    the string "max" removes a limit."""
    parts = [dev]
    for key, val in (("rbps", rbps), ("wbps", wbps), ("riops", riops), ("wiops", wiops)):
        if val is not None:
            parts.append("%s=%s" % (key, "max" if val == "max" else int(val)))
    if len(parts) == 1:
        raise ValueError("io.max needs at least one of rbps, wbps, riops, wiops")
    return " ".join(parts)


def parse_cgroup_file(text):
    """/proc/<pid>/cgroup -> {"v2": path or None, "v1": {controller-list: path}}."""
    out = {"v2": None, "v1": {}}
    for line in text.splitlines():
        parts = line.split(":", 2)
        if len(parts) != 3:
            continue
        if parts[0] == "0" and parts[1] == "":
            out["v2"] = parts[2]
        else:
            out["v1"][parts[1]] = parts[2]
    return out


def find_mount(mountinfo_text):
    """The mount point of a cgroup2 filesystem in /proc/self/mountinfo text, or None.  Also tells a
    hybrid layout (v1 controllers mounted too).  -> (path or None, has_v1)"""
    path = None
    v1 = False
    for line in mountinfo_text.splitlines():
        left, sep, right = line.partition(" - ")
        if not sep:
            continue
        fields = left.split()
        rest = right.split()
        if not rest or len(fields) < 5:
            continue
        if rest[0] == "cgroup2":
            if path is None:
                path = fields[4].replace("\\040", " ")
        elif rest[0] == "cgroup":
            v1 = True
    return path, v1


def _read(path):
    with open(path, "r") as f:
        return f.read()


def _write(path, text):
    # no O_CREAT: a control file that is not there means the controller is not enabled
    try:
        fd = os.open(path, os.O_WRONLY | os.O_TRUNC)
    except OSError as e:
        raise CgroupError(e.errno, "cannot open %s: %s" % (path, os.strerror(e.errno)), path)
    try:
        data = (text.rstrip("\n") + "\n").encode()
        try:
            os.write(fd, data)
        except OSError as e:
            raise CgroupError(e.errno, "writing %r to %s: %s" % (text.strip(), path, os.strerror(e.errno)), path)
    finally:
        os.close(fd)


# ── detection ────────────────────────────────────────────────────────────────

def status(root=None, fake=False):
    """What this host allows, as data: mounted, root, version ("2" / "hybrid" / "1" / None),
    controllers (usable below the base group), base, writable, available, reason."""
    st = {"mounted": False, "root": None, "version": None, "controllers": [], "base": None,
          "writable": False, "available": False, "reason": ""}
    if not sys.platform.startswith("linux") and root is None:
        st["reason"] = "cgroups are a Linux feature (%s)" % sys.platform
        return st
    v1 = False
    if root is None:
        try:
            root, v1 = find_mount(_read("/proc/self/mountinfo"))
        except OSError:
            root = None
        if root is None:
            st["version"] = "1" if v1 else None
            st["reason"] = ("cgroup v1 only: this layer drives cgroup v2" if v1
                            else "no cgroup2 filesystem is mounted")
            return st
    if not os.path.exists(os.path.join(root, "cgroup.controllers")):
        st["reason"] = "%s is not a cgroup2 mount (no cgroup.controllers)" % root
        return st
    st["mounted"] = True
    st["root"] = root
    st["version"] = "hybrid" if v1 else "2"
    base = root if fake else _own_base(root)
    st["base"] = base
    try:
        st["controllers"] = _read(os.path.join(base, "cgroup.controllers")).split()
    except OSError:
        st["controllers"] = []
    st["writable"] = os.access(base, os.W_OK)
    usable = [c for c in st["controllers"] if c in LIMIT_CONTROLLERS]
    if not st["writable"]:
        st["reason"] = "%s is not writable by this process (no delegation, or a read-only mount)" % base
    elif not usable:
        st["reason"] = "no limit controller (cpu/memory/pids/io) is delegated to %s" % base
    else:
        st["available"] = True
    return st


def _own_base(root):
    try:
        info = parse_cgroup_file(_read("/proc/self/cgroup"))
        rel = info["v2"]
    except OSError:
        rel = None
    if not rel or rel == "/":
        return root
    return os.path.normpath(os.path.join(root, rel.lstrip("/")))


def available(root=None, fake=False):
    """True when this process can create groups below its own and the kernel lets them be limited."""
    try:
        return bool(status(root, fake)["available"])
    except Exception:
        return False


def version():
    return status()["version"]


# ── groups ───────────────────────────────────────────────────────────────────

class Group:
    """One cgroup directory.  Every method reads or writes the kernel's own control files."""

    def __init__(self, path, hierarchy=None):
        self.path = path
        self.hierarchy = hierarchy

    def __repr__(self):
        return "<Group %s>" % self.path

    @property
    def name(self):
        return os.path.basename(self.path)

    def _file(self, name):
        return os.path.join(self.path, name)

    def read(self, name):
        try:
            return _read(self._file(name))
        except OSError as e:
            raise CgroupError(e.errno, "cannot read %s: %s" % (self._file(name), os.strerror(e.errno)), self._file(name))

    def write(self, name, text):
        _write(self._file(name), text)

    def exists(self):
        return os.path.isdir(self.path)

    # controllers
    def controllers(self):
        """Controllers this group may hand to its children."""
        return self.read("cgroup.controllers").split()

    def subtree_control(self):
        return [t[1:] if t.startswith("+") else t for t in self.read("cgroup.subtree_control").split()]

    def enable(self, *names):
        """Give `names` to the children of this group (`+cpu +memory`).  The kernel refuses when this
        group has processes of its own (the no-internal-processes rule): CgroupError(EBUSY)."""
        have = set(self.subtree_control())
        want = [n for n in names if n not in have]
        if not want:
            return
        self.write("cgroup.subtree_control", " ".join("+" + n for n in want))
        if self.hierarchy is not None and self.hierarchy.fake:
            cur = set(self.subtree_control())
            _write_fake(self._file("cgroup.subtree_control"), " ".join(sorted(cur | set(want))))

    # processes
    def procs(self):
        text = self.read("cgroup.procs")
        return [int(t) for t in text.split() if t.isdigit()]

    def add_pid(self, pid):
        """Move a process into this group (the whole thread group; the kernel checks permission)."""
        fd = None
        try:
            fd = os.open(self._file("cgroup.procs"), os.O_WRONLY | os.O_APPEND)
            os.write(fd, ("%d\n" % pid).encode())
        except OSError as e:
            raise CgroupError(e.errno, "moving pid %d into %s: %s" % (pid, self.path, os.strerror(e.errno)), self.path)
        finally:
            if fd is not None:
                os.close(fd)

    def populated(self):
        try:
            return bool(parse_flat_keyed(self.read("cgroup.events")).get("populated"))
        except CgroupError:
            return bool(self.procs())

    # limits
    def set_cpu_max(self, quota=None, period=DEFAULT_PERIOD, percent=None):
        """`cpu.max`: `percent` (100 = one core) or `quota` microseconds per `period`; neither = unlimited."""
        if percent is not None:
            quota, period = cpu_percent_to_max(percent, period)
        self.write("cpu.max", format_cpu_max(quota, period))

    def cpu_max(self):
        return parse_cpu_max(self.read("cpu.max"))

    def set_memory_max(self, nbytes=None):
        """Hard limit: the OOM killer acts inside the group when it is reached.  None = "max"."""
        self.write("memory.max", "max" if nbytes is None else str(int(nbytes)))

    def memory_max(self):
        return parse_limit(self.read("memory.max"))

    def set_memory_high(self, nbytes=None):
        """Throttle limit: reclaim pressure above it, no kill."""
        self.write("memory.high", "max" if nbytes is None else str(int(nbytes)))

    def memory_high(self):
        return parse_limit(self.read("memory.high"))

    def set_pids_max(self, n=None):
        self.write("pids.max", "max" if n is None else str(int(n)))

    def pids_max(self):
        return parse_limit(self.read("pids.max"))

    def set_io_max(self, dev, rbps=None, wbps=None, riops=None, wiops=None):
        """`dev` is "major:minor" (see /proc/partitions); "max" removes a single limit."""
        self.write("io.max", format_io_max(dev, rbps, wbps, riops, wiops))

    def io_max(self):
        return parse_io_max(self.read("io.max"))

    # accounting
    def cpu_stat(self):
        return parse_flat_keyed(self.read("cpu.stat"))

    def memory_current(self):
        return int(self.read("memory.current").strip())

    def memory_stat(self):
        return parse_flat_keyed(self.read("memory.stat"))

    def memory_events(self):
        return parse_flat_keyed(self.read("memory.events"))

    def pids_current(self):
        return int(self.read("pids.current").strip())

    def usage(self):
        """Everything a status line needs, tolerant of a missing controller (None)."""
        out = {}
        for key, fn in (("cpu_usec", lambda: self.cpu_stat().get("usage_usec")),
                        ("memory", self.memory_current), ("pids", self.pids_current),
                        ("oom_kills", lambda: self.memory_events().get("oom_kill"))):
            try:
                out[key] = fn()
            except (CgroupError, ValueError):
                out[key] = None
        return out

    # lifetime
    def kill(self):
        """End every process in the group: `cgroup.kill` (5.14+, atomic) or SIGKILL to each pid."""
        import signal
        if os.path.exists(self._file("cgroup.kill")) and not (self.hierarchy is not None and self.hierarchy.fake):
            try:
                self.write("cgroup.kill", "1")
                return
            except CgroupError:
                pass
        for pid in self.procs():
            if not _pid_live(pid):
                continue
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass

    def remove(self, kill=True, timeout=2.0):
        """rmdir the group (it must be empty: with `kill` its processes are ended first, and a group
        that is still emptying is retried for `timeout` seconds).  Children groups are removed first."""
        import time
        for child in self.children():
            child.remove(kill=kill, timeout=timeout)
        if kill and self.exists():
            self.kill()
        end = time.monotonic() + timeout
        while True:
            try:
                if self.hierarchy is not None and self.hierarchy.fake:
                    _remove_fake(self.path)
                else:
                    os.rmdir(self.path)
                return
            except FileNotFoundError:
                return
            except OSError as e:
                if e.errno in (errno.EBUSY, errno.ENOTEMPTY) and time.monotonic() < end:
                    time.sleep(0.02)
                    continue
                raise CgroupError(e.errno, "removing %s: %s" % (self.path, os.strerror(e.errno)), self.path)

    def children(self):
        out = []
        try:
            names = sorted(os.listdir(self.path))
        except OSError:
            return out
        for n in names:
            p = os.path.join(self.path, n)
            if os.path.isdir(p):
                out.append(Group(p, self.hierarchy))
        return out


def _write_fake(path, text):
    with open(path, "w") as f:
        f.write(text + "\n")


def _pid_live(pid):
    """A process that exists and is not a zombie (a kernel drops dead processes from cgroup.procs)."""
    try:
        with open("/proc/%d/stat" % pid, "r") as f:
            s = f.read()
    except OSError:
        return False
    return s[s.rfind(")") + 2:s.rfind(")") + 3] != "Z"


def _remove_fake(path):
    # a tree of files: an "empty" group is one whose cgroup.procs has no live pid and which has no group inside
    procs = os.path.join(path, "cgroup.procs")
    if os.path.exists(procs) and [p for p in _read(procs).split() if p.isdigit() and _pid_live(int(p))]:
        raise OSError(errno.EBUSY, "Device or resource busy")
    for n in os.listdir(path):
        p = os.path.join(path, n)
        if os.path.isdir(p):
            raise OSError(errno.ENOTEMPTY, "Directory not empty")
    for n in os.listdir(path):
        os.remove(os.path.join(path, n))
    os.rmdir(path)


class Hierarchy:
    """A cgroup2 tree: the real one below this process's own group, or `root=dir` (with `fake=True`
    a tree of ordinary files that behaves as far as the file protocol goes - for tests)."""

    def __init__(self, root=None, base=None, fake=False):
        self.fake = fake
        st = status(root, fake)
        if not st["mounted"]:
            raise CgroupError(errno.ENOSYS, "cgroup v2 is not available: " + st["reason"])
        self.root = st["root"]
        self.base = base or st["base"]
        self.info = st

    def group(self, rel=""):
        return Group(os.path.normpath(os.path.join(self.base, rel)) if rel else self.base, self)

    def check(self):
        """Raise CgroupError unless limits can be enforced here."""
        if not self.info["writable"]:
            raise CgroupError(errno.EROFS, "cgroup: " + self.info["reason"])
        if not [c for c in self.info["controllers"] if c in LIMIT_CONTROLLERS]:
            raise CgroupError(errno.ENOTSUP, "cgroup: " + (self.info["reason"] or "no limit controller delegated"))

    def create(self, rel, controllers=("cpu", "memory", "pids", "io")):
        """Make the group `rel` (slash separated, below the base), enabling `controllers` that the
        parent has on the way down.  Returns the Group; an existing group is reused."""
        cur = self.group()
        parts = [p for p in rel.split("/") if p]
        for i, part in enumerate(parts):
            avail = [c for c in controllers if c in cur.controllers()] if self._has(cur, "cgroup.controllers") else []
            if avail:
                cur.enable(*avail)
            path = os.path.join(cur.path, part)
            if not os.path.isdir(path):
                try:
                    os.mkdir(path)
                except OSError as e:
                    raise CgroupError(e.errno, "creating %s: %s" % (path, os.strerror(e.errno)), path)
                if self.fake:
                    _populate_fake(path, [c for c in avail])
            cur = Group(path, self)
        return cur

    def _has(self, group, name):
        return os.path.exists(os.path.join(group.path, name))

    def prepare_base(self, move_self=False):
        """Give the base group's children the limit controllers.  With `move_self`, first move this
        process into a leaf `supervisor` (the no-internal-processes rule needs the base empty)."""
        base = self.group()
        if move_self:
            leaf = self.create("supervisor", controllers=())
            leaf.add_pid(os.getpid())
        avail = [c for c in LIMIT_CONTROLLERS if c in base.controllers()]
        if avail:
            base.enable(*avail)
        return avail


def _populate_fake(path, controllers):
    for name, content in _STANDARD_FILES.items():
        if name == "cgroup.controllers":
            content = " ".join(controllers) + ("\n" if controllers else "")
        p = os.path.join(path, name)
        if not os.path.exists(p):
            with open(p, "w") as f:
                f.write(content)


def make_fake_tree(root, controllers=("cpu", "memory", "pids", "io")):
    """Build the root of a stand-in hierarchy in directory `root` (for tests)."""
    os.makedirs(root, exist_ok=True)
    _populate_fake(root, list(controllers))
    return Hierarchy(root=root, base=root, fake=True)
