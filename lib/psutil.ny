# nython: module    (import it by name: it runs in a module scope of its own)
# nython: python    (Python's binding rule: a name a function binds is its local - round 85)
# lib/psutil.ny - psutil's API over /proc and /sys, written in the Python subset
# both engines and CPython run (round 91).
#
#     import psutil
#     psutil.cpu_percent(interval=0.5), psutil.virtual_memory().percent
#     p = psutil.Process(); p.memory_info().rss, p.cpu_percent(0.1), p.children()
#     for q in psutil.process_iter(["pid", "name"]): ...
#     psutil.net_connections(), psutil.disk_usage("/"), psutil.net_if_addrs()
#
# The API follows psutil 7.2 (names, tuples, exceptions, the identity check
# that turns a reused pid into NoSuchProcess); `__version__` is the API level,
# as sys.version_info is the language level.  Linux is complete; other
# systems get the POSIX parts that need no /proc (pids through `ps`, disk
# usage, signals, nice) and NotImplementedError for the rest - said, not
# faked.  The same file runs under CPython: tools/psutil_diff.py compares it
# with the real psutil value by value.

import os
import sys
import time
import errno
import enum
import signal
import socket
import struct
import functools
import collections
import contextlib
import subprocess

__version__ = "7.2.2"
version_info = (7, 2, 2)

LINUX = sys.platform.startswith("linux")
POSIX = os.name == "posix"
WINDOWS = os.name == "nt"
MACOS = sys.platform == "darwin"
FREEBSD = sys.platform.startswith("freebsd")
OPENBSD = sys.platform.startswith("openbsd")
NETBSD = sys.platform.startswith("netbsd")
BSD = FREEBSD or OPENBSD or NETBSD
SUNOS = sys.platform.startswith(("sunos", "solaris"))
AIX = sys.platform.startswith("aix")

STATUS_RUNNING = "running"
STATUS_SLEEPING = "sleeping"
STATUS_DISK_SLEEP = "disk-sleep"
STATUS_STOPPED = "stopped"
STATUS_TRACING_STOP = "tracing-stop"
STATUS_ZOMBIE = "zombie"
STATUS_DEAD = "dead"
STATUS_WAKE_KILL = "wake-kill"
STATUS_WAKING = "waking"
STATUS_IDLE = "idle"
STATUS_LOCKED = "locked"
STATUS_WAITING = "waiting"
STATUS_SUSPENDED = "suspended"
STATUS_PARKED = "parked"

CONN_ESTABLISHED = "ESTABLISHED"
CONN_SYN_SENT = "SYN_SENT"
CONN_SYN_RECV = "SYN_RECV"
CONN_FIN_WAIT1 = "FIN_WAIT1"
CONN_FIN_WAIT2 = "FIN_WAIT2"
CONN_TIME_WAIT = "TIME_WAIT"
CONN_CLOSE = "CLOSE"
CONN_CLOSE_WAIT = "CLOSE_WAIT"
CONN_LAST_ACK = "LAST_ACK"
CONN_LISTEN = "LISTEN"
CONN_CLOSING = "CLOSING"
CONN_NONE = "NONE"

class NicDuplex(enum.IntEnum):
    NIC_DUPLEX_FULL = 2
    NIC_DUPLEX_HALF = 1
    NIC_DUPLEX_UNKNOWN = 0


globals().update(NicDuplex.__members__)

class IOPriority(enum.IntEnum):
    IOPRIO_CLASS_NONE = 0
    IOPRIO_CLASS_RT = 1
    IOPRIO_CLASS_BE = 2
    IOPRIO_CLASS_IDLE = 3


globals().update(IOPriority.__members__)

RLIM_INFINITY = -1
RLIMIT_AS = 9
RLIMIT_CORE = 4
RLIMIT_CPU = 0
RLIMIT_DATA = 2
RLIMIT_FSIZE = 1
RLIMIT_MEMLOCK = 8
RLIMIT_NOFILE = 7
RLIMIT_NPROC = 6
RLIMIT_RSS = 5
RLIMIT_STACK = 3
RLIMIT_LOCKS = 10
RLIMIT_SIGPENDING = 11
RLIMIT_MSGQUEUE = 12
RLIMIT_NICE = 13
RLIMIT_RTPRIO = 14
RLIMIT_RTTIME = 15

POWER_TIME_UNKNOWN = -1
POWER_TIME_UNLIMITED = -2
PROCFS_PATH = "/proc"
OSX = MACOS

AF_LINK = getattr(socket, "AF_PACKET", -1)

_STATUSES = {
    "R": STATUS_RUNNING, "S": STATUS_SLEEPING, "D": STATUS_DISK_SLEEP, "T": STATUS_STOPPED,
    "t": STATUS_TRACING_STOP, "Z": STATUS_ZOMBIE, "X": STATUS_DEAD, "x": STATUS_DEAD,
    "K": STATUS_WAKE_KILL, "W": STATUS_WAKING, "I": STATUS_IDLE, "P": STATUS_PARKED,
}
_TCP_STATUSES = {
    "01": CONN_ESTABLISHED, "02": CONN_SYN_SENT, "03": CONN_SYN_RECV, "04": CONN_FIN_WAIT1,
    "05": CONN_FIN_WAIT2, "06": CONN_TIME_WAIT, "07": CONN_CLOSE, "08": CONN_CLOSE_WAIT,
    "09": CONN_LAST_ACK, "0A": CONN_LISTEN, "0B": CONN_CLOSING,
}


# ── exceptions ──────────────────────────────────────────────────────────────
class Error(Exception):
    __module__ = "psutil"

    def __init__(self, msg=""):
        Exception.__init__(self, msg)
        self.msg = msg

    def __repr__(self):
        ret = "psutil.%s %s" % (self.__class__.__name__, self.msg)
        return ret.strip()

    __str__ = __repr__


class NoSuchProcess(Error):
    __module__ = "psutil"

    def __init__(self, pid, name=None, msg=None):
        Error.__init__(self, msg)
        self.pid = pid
        self.name = name
        self.msg = msg or "process no longer exists"

    def __reduce__(self):
        return (self.__class__, (self.pid, self.name, self.msg))


class ZombieProcess(NoSuchProcess):
    __module__ = "psutil"

    def __init__(self, pid, name=None, ppid=None, msg=None):
        NoSuchProcess.__init__(self, pid, name, msg)
        self.ppid = ppid
        self.msg = msg or "PID still exists but it's a zombie"

    def __reduce__(self):
        return (self.__class__, (self.pid, self.name, self.ppid, self.msg))


class AccessDenied(Error):
    __module__ = "psutil"

    def __init__(self, pid=None, name=None, msg=None):
        Error.__init__(self, msg)
        self.pid = pid
        self.name = name
        self.msg = msg or ""

    def __reduce__(self):
        return (self.__class__, (self.pid, self.name, self.msg))


class TimeoutExpired(Error):
    __module__ = "psutil"

    def __init__(self, seconds, pid=None, name=None):
        Error.__init__(self, "timeout after %s seconds" % seconds)
        self.seconds = seconds
        self.pid = pid
        self.name = name

    def __reduce__(self):
        return (self.__class__, (self.seconds, self.pid, self.name))


# ── result tuples ───────────────────────────────────────────────────────────
scputimes = collections.namedtuple("scputimes", ["user", "nice", "system", "idle", "iowait", "irq", "softirq", "steal", "guest", "guest_nice"])
scpustats = collections.namedtuple("scpustats", ["ctx_switches", "interrupts", "soft_interrupts", "syscalls"])
scpufreq = collections.namedtuple("scpufreq", ["current", "min", "max"])
svmem = collections.namedtuple("svmem", ["total", "available", "percent", "used", "free", "active", "inactive", "buffers", "cached", "shared", "slab"])
sswap = collections.namedtuple("sswap", ["total", "used", "free", "percent", "sin", "sout"])
sdiskusage = collections.namedtuple("sdiskusage", ["total", "used", "free", "percent"])
sdiskpart = collections.namedtuple("sdiskpart", ["device", "mountpoint", "fstype", "opts"])
sdiskio = collections.namedtuple("sdiskio", ["read_count", "write_count", "read_bytes", "write_bytes", "read_time", "write_time", "read_merged_count", "write_merged_count", "busy_time"])
snetio = collections.namedtuple("snetio", ["bytes_sent", "bytes_recv", "packets_sent", "packets_recv", "errin", "errout", "dropin", "dropout"])
suser = collections.namedtuple("suser", ["name", "terminal", "host", "started", "pid"])
snicaddr = collections.namedtuple("snicaddr", ["family", "address", "netmask", "broadcast", "ptp"])
snicstats = collections.namedtuple("snicstats", ["isup", "duplex", "speed", "mtu", "flags"])
sconn = collections.namedtuple("sconn", ["fd", "family", "type", "laddr", "raddr", "status", "pid"])
pconn = collections.namedtuple("pconn", ["fd", "family", "type", "laddr", "raddr", "status"])
addr = collections.namedtuple("addr", ["ip", "port"])
shwtemp = collections.namedtuple("shwtemp", ["label", "current", "high", "critical"])
sfan = collections.namedtuple("sfan", ["label", "current"])
sbattery = collections.namedtuple("sbattery", ["percent", "secsleft", "power_plugged"])
pcputimes = collections.namedtuple("pcputimes", ["user", "system", "children_user", "children_system", "iowait"])
pmem = collections.namedtuple("pmem", ["rss", "vms", "shared", "text", "lib", "data", "dirty"])
pfullmem = collections.namedtuple("pfullmem", ["rss", "vms", "shared", "text", "lib", "data", "dirty", "uss", "pss", "swap"])
pmmap_grouped = collections.namedtuple("pmmap_grouped", ["path", "rss", "size", "pss", "shared_clean", "shared_dirty", "private_clean", "private_dirty", "referenced", "anonymous", "swap"])
pmmap_ext = collections.namedtuple("pmmap_ext", ["addr", "perms", "path", "rss", "size", "pss", "shared_clean", "shared_dirty", "private_clean", "private_dirty", "referenced", "anonymous", "swap"])
popenfile = collections.namedtuple("popenfile", ["path", "fd", "position", "mode", "flags"])
pthread = collections.namedtuple("pthread", ["id", "user_time", "system_time"])
puids = collections.namedtuple("puids", ["real", "effective", "saved"])
pgids = collections.namedtuple("pgids", ["real", "effective", "saved"])
pheap = collections.namedtuple("pheap", ["heap_used", "mmap_used"])
pio = collections.namedtuple("pio", ["read_count", "write_count", "read_bytes", "write_bytes", "read_chars", "write_chars"])
pionice = collections.namedtuple("pionice", ["ioclass", "value"])
pctxsw = collections.namedtuple("pctxsw", ["voluntary", "involuntary"])


# ── helpers ─────────────────────────────────────────────────────────────────
def _need_linux(what):
    if not LINUX:
        raise NotImplementedError("psutil: %s is only implemented on Linux in this build" % what)


def _read(path, mode="r"):
    with open(path, mode) as f:
        return f.read()


def _readbytes(path):
    with open(path, "rb") as f:
        return f.read()


def _usage_percent(used, total, round_=None):
    try:
        ret = (float(used) / total) * 100
    except ZeroDivisionError:
        return 0.0
    if round_ is not None:
        return round(ret, round_)
    return ret


_CLK_TCK = None
_PAGESIZE = None


def _clk_tck():
    global _CLK_TCK
    if _CLK_TCK is None:
        _CLK_TCK = os.sysconf("SC_CLK_TCK")
    return _CLK_TCK


def _pagesize():
    global _PAGESIZE
    if _PAGESIZE is None:
        _PAGESIZE = os.sysconf("SC_PAGE_SIZE")
    return _PAGESIZE


# ── CPU ─────────────────────────────────────────────────────────────────────
def cpu_count(logical=True):
    if logical:
        if LINUX:
            try:
                n = 0
                with open("/proc/cpuinfo") as f:
                    for line in f:
                        if line.lower().startswith("processor"):
                            n += 1
                if n:
                    return n
            except OSError:
                pass
        return os.cpu_count()
    if not LINUX:
        return None
    seen = set()
    try:
        with open("/proc/cpuinfo") as f:
            phys = core = None
            for line in f:
                line = line.strip()
                if not line:
                    if phys is not None and core is not None:
                        seen.add((phys, core))
                    phys = core = None
                elif line.startswith("physical id"):
                    phys = line.split(":", 1)[1].strip()
                elif line.startswith("core id"):
                    core = line.split(":", 1)[1].strip()
            if phys is not None and core is not None:
                seen.add((phys, core))
    except OSError:
        return None
    if seen:
        return len(seen)
    # sockets / virtual machines that list no ids: count thread siblings
    try:
        cores = set()
        for name in os.listdir("/sys/devices/system/cpu"):
            if name.startswith("cpu") and name[3:].isdigit():
                p = "/sys/devices/system/cpu/%s/topology/core_cpus_list" % name
                if not os.path.exists(p):
                    p = "/sys/devices/system/cpu/%s/topology/thread_siblings_list" % name
                cores.add(_read(p).strip())
        return len(cores) or None
    except OSError:
        return None


def _parse_cpu_line(fields):
    vals = [float(x) / _clk_tck() for x in fields]
    while len(vals) < 10:
        vals.append(0.0)
    return scputimes(*vals[:10])


def cpu_times(percpu=False):
    _need_linux("cpu_times")
    total = None
    per = []
    with open("/proc/stat") as f:
        for line in f:
            if line.startswith("cpu"):
                parts = line.split()
                if parts[0] == "cpu":
                    total = _parse_cpu_line(parts[1:])
                else:
                    per.append(_parse_cpu_line(parts[1:]))
    if percpu:
        return per
    return total


def _cpu_tot_time(times):
    tot = sum(times)
    tot -= times.guest
    tot -= times.guest_nice
    return tot


def _cpu_busy_time(times):
    busy = _cpu_tot_time(times)
    busy -= times.idle
    busy -= times.iowait
    return busy


def _calculate_percent(t1, t2):
    t1_all = _cpu_tot_time(t1)
    t1_busy = _cpu_busy_time(t1)
    t2_all = _cpu_tot_time(t2)
    t2_busy = _cpu_busy_time(t2)
    if t2_busy <= t1_busy:
        return 0.0
    busy_delta = t2_busy - t1_busy
    all_delta = t2_all - t1_all
    try:
        busy_perc = (busy_delta / all_delta) * 100
    except ZeroDivisionError:
        return 0.0
    return round(busy_perc, 1)


_last_cpu_times = None
_last_per_cpu_times = None


def cpu_percent(interval=None, percpu=False):
    global _last_cpu_times, _last_per_cpu_times
    if interval is not None and interval <= 0:
        raise ValueError("interval is not positive (got %r)" % interval)
    if percpu:
        if interval:
            t1 = cpu_times(True)
            time.sleep(interval)
            t2 = cpu_times(True)
        else:
            t2 = cpu_times(True)
            t1 = _last_per_cpu_times
            _last_per_cpu_times = t2
            if t1 is None:
                return [0.0 for _ in t2]
        return [_calculate_percent(a, b) for a, b in zip(t1, t2)]
    if interval:
        t1 = cpu_times()
        time.sleep(interval)
        t2 = cpu_times()
        return _calculate_percent(t1, t2)
    t2 = cpu_times()
    t1 = _last_cpu_times
    _last_cpu_times = t2
    if t1 is None:
        return 0.0
    return _calculate_percent(t1, t2)


_last_cpu_times_percent = None


def cpu_times_percent(interval=None, percpu=False):
    global _last_cpu_times_percent
    if interval is not None and interval <= 0:
        raise ValueError("interval is not positive (got %r)" % interval)

    def calc(t1, t2):
        nums = []
        times_delta = [b - a for a, b in zip(t1, t2)]
        all_delta = _cpu_tot_time(scputimes(*times_delta))
        for field in scputimes._fields:
            field_delta = getattr(scputimes(*times_delta), field)
            try:
                field_perc = (100 * field_delta) / all_delta
            except ZeroDivisionError:
                field_perc = 0.0
            field_perc = round(field_perc, 1)
            field_perc = min(max(0.0, field_perc), 100.0)
            nums.append(field_perc)
        return scputimes(*nums)

    if percpu:
        t1 = cpu_times(True)
        if interval:
            time.sleep(interval)
        t2 = cpu_times(True)
        return [calc(a, b) for a, b in zip(t1, t2)]
    if interval:
        t1 = cpu_times()
        time.sleep(interval)
    else:
        t1 = _last_cpu_times_percent or cpu_times()
    t2 = cpu_times()
    _last_cpu_times_percent = t2
    return calc(t1, t2)


def cpu_stats():
    _need_linux("cpu_stats")
    ctx = intr = soft = 0
    with open("/proc/stat") as f:
        for line in f:
            if line.startswith("ctxt"):
                ctx = int(line.split()[1])
            elif line.startswith("intr"):
                intr = int(line.split()[1])
            elif line.startswith("softirq"):
                soft = int(line.split()[1])
    return scpustats(ctx, intr, soft, 0)


def cpu_freq(percpu=False):
    _need_linux("cpu_freq")
    base = "/sys/devices/system/cpu"
    out = []
    try:
        names = sorted([n for n in os.listdir(base) if n.startswith("cpu") and n[3:].isdigit()], key=lambda n: int(n[3:]))
    except OSError:
        names = []
    for n in names:
        d = "%s/%s/cpufreq" % (base, n)
        if not os.path.isdir(d):
            continue
        try:
            cur = int(_read(d + "/scaling_cur_freq")) / 1000.0
        except (OSError, ValueError):
            try:
                cur = int(_read(d + "/cpuinfo_cur_freq")) / 1000.0
            except (OSError, ValueError):
                continue
        try:
            mn = int(_read(d + "/scaling_min_freq")) / 1000.0
            mx = int(_read(d + "/scaling_max_freq")) / 1000.0
        except (OSError, ValueError):
            mn = mx = 0.0
        out.append(scpufreq(cur, mn, mx))
    if not out:
        try:
            with open("/proc/cpuinfo") as f:
                for line in f:
                    if line.lower().startswith("cpu mhz"):
                        out.append(scpufreq(float(line.split(":")[1]), 0.0, 0.0))
        except (OSError, ValueError):
            pass
    if not out:
        return [] if percpu else None
    if percpu:
        return out
    return scpufreq(sum(x.current for x in out) / len(out), min(x.min for x in out), max(x.max for x in out))


def getloadavg():
    return os.getloadavg()


# ── memory ──────────────────────────────────────────────────────────────────
def _meminfo():
    mi = {}
    with open("/proc/meminfo") as f:
        for line in f:
            k, _, v = line.partition(":")
            parts = v.split()
            if parts:
                n = int(parts[0])
                if len(parts) > 1 and parts[1].lower() == "kb":
                    n *= 1024
                mi[k] = n
    return mi


def virtual_memory():
    _need_linux("virtual_memory")
    mi = _meminfo()
    total = mi.get("MemTotal", 0)
    free = mi.get("MemFree", 0)
    buffers = mi.get("Buffers", 0)
    cached = mi.get("Cached", 0) + mi.get("SReclaimable", 0)
    shared = mi.get("Shmem", 0)
    slab = mi.get("Slab", 0)
    active = mi.get("Active", 0)
    inactive = mi.get("Inactive", 0)
    if "MemAvailable" in mi:
        avail = mi["MemAvailable"]
    else:
        avail = free + cached
    avail = min(avail, total)
    used = total - avail
    percent = _usage_percent((total - avail), total, round_=1)
    return svmem(total, avail, percent, used, free, active, inactive, buffers, cached, shared, slab)


def swap_memory():
    _need_linux("swap_memory")
    mi = _meminfo()
    total = mi.get("SwapTotal", 0)
    free = mi.get("SwapFree", 0)
    used = total - free
    percent = _usage_percent(used, total, round_=1)
    sin = sout = 0
    try:
        with open("/proc/vmstat") as f:
            for line in f:
                if line.startswith("pswpin"):
                    sin = int(line.split()[1]) * _pagesize()
                elif line.startswith("pswpout"):
                    sout = int(line.split()[1]) * _pagesize()
    except OSError:
        pass
    return sswap(total, used, free, percent, sin, sout)


# ── disks ───────────────────────────────────────────────────────────────────
def disk_usage(path):
    st = os.statvfs(path)
    total = st.f_blocks * st.f_frsize
    avail_to_root = st.f_bfree * st.f_frsize
    avail_to_user = st.f_bavail * st.f_frsize
    used = total - avail_to_root
    total_user = used + avail_to_user
    usage_percent_user = _usage_percent(used, total_user, round_=1)
    return sdiskusage(total, used, avail_to_user, usage_percent_user)


def _unescape_mount(s):
    if "\\" not in s:
        return s
    out = []
    i = 0
    while i < len(s):
        if s[i] == "\\" and i + 3 < len(s) + 0 and s[i + 1:i + 4].isdigit():
            out.append(chr(int(s[i + 1:i + 4], 8)))
            i += 4
        else:
            out.append(s[i])
            i += 1
    return "".join(out)


def disk_partitions(all=False):
    _need_linux("disk_partitions")
    fstypes = set()
    with open("/proc/filesystems") as f:
        for line in f:
            line = line.strip()
            if not line.startswith("nodev"):
                fstypes.add(line)
    path = "/proc/self/mounts" if os.path.exists("/proc/self/mounts") else "/etc/mtab"
    ret = []
    with open(path) as f:
        for line in f:
            if not line.strip():
                continue
            fields = line.split()
            device, mountpoint, fstype, opts = fields[0], fields[1], fields[2], fields[3]
            mountpoint = _unescape_mount(mountpoint)
            if not all:
                if device == "none":
                    device = ""
                if device == "" or fstype not in fstypes:
                    continue
            ret.append(sdiskpart(device, mountpoint, fstype, opts))
    return ret


def _is_physical_disk(name):
    return os.path.exists("/sys/block/%s" % name) and not name.startswith(("loop", "ram", "dm-", "zram", "md"))


def disk_io_counters(perdisk=False, nowrap=True):
    _need_linux("disk_io_counters")
    rows = {}
    with open("/proc/diskstats") as f:
        for line in f:
            f_ = line.split()
            if len(f_) < 14:
                continue
            name = f_[2]
            if not _is_physical_disk(name) and perdisk is False:
                continue
            if perdisk and not os.path.exists("/sys/block/%s" % name) and not _has_sys_part(name):
                continue
            nums = [int(x) for x in f_[3:]]
            while len(nums) < 11:
                nums.append(0)
            reads, rmerged, rsect, rtime, writes, wmerged, wsect, wtime = nums[0], nums[1], nums[2], nums[3], nums[4], nums[5], nums[6], nums[7]
            busy = nums[9]
            rows[name] = sdiskio(reads, writes, rsect * 512, wsect * 512, rtime, wtime, rmerged, wmerged, busy)
    if perdisk:
        return rows
    if not rows:
        return None
    return sdiskio(*[sum(r[i] for r in rows.values()) for i in range(9)])


def _has_sys_part(name):
    try:
        for d in os.listdir("/sys/block"):
            if name.startswith(d) and os.path.exists("/sys/block/%s/%s" % (d, name)):
                return True
    except OSError:
        pass
    return False


# ── network ─────────────────────────────────────────────────────────────────
def net_io_counters(pernic=False, nowrap=True):
    _need_linux("net_io_counters")
    rows = {}
    with open("/proc/net/dev") as f:
        lines = f.readlines()
    for line in lines[2:]:
        colon = line.rfind(":")
        name = line[:colon].strip()
        f_ = line[colon + 1:].split()
        rx_bytes, rx_packets, rx_errs, rx_drop = int(f_[0]), int(f_[1]), int(f_[2]), int(f_[3])
        tx_bytes, tx_packets, tx_errs, tx_drop = int(f_[8]), int(f_[9]), int(f_[10]), int(f_[11])
        rows[name] = snetio(tx_bytes, rx_bytes, tx_packets, rx_packets, rx_errs, tx_errs, rx_drop, tx_drop)
    if pernic:
        return rows
    if not rows:
        return None
    return snetio(*[sum(r[i] for r in rows.values()) for i in range(8)])


def _ioctl_addr(s, name, req):
    import fcntl
    r = fcntl.ioctl(s.fileno(), req, struct.pack("256s", name.encode()[:15]))
    return socket.inet_ntoa(r[20:24])


def _ipv6_ifaces():
    out = {}
    try:
        with open("/proc/net/if_inet6") as f:
            for line in f:
                h, idx, plen, scope, flags, name = line.split()
                packed = bytes.fromhex(h)
                a = socket.inet_ntop(socket.AF_INET6, packed)
                if int(scope, 16) == 0x20:
                    a += "%" + name
                mask = (0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF << (128 - int(plen, 16))) & 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF
                out.setdefault(name, []).append((a, socket.inet_ntop(socket.AF_INET6, mask.to_bytes(16, "big"))))
    except OSError:
        pass
    return out


def _if_flags(s, name):
    import fcntl
    try:
        r = fcntl.ioctl(s.fileno(), 0x8913, struct.pack("256s", name.encode()[:15]))
        return struct.unpack("H", r[16:18])[0]
    except OSError:
        try:
            return int(_read("/sys/class/net/%s/flags" % name).strip(), 16)
        except (OSError, ValueError):
            return 0


def net_if_addrs():
    _need_linux("net_if_addrs")
    ret = {}
    v6 = _ipv6_ifaces()
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        for _, name in socket.if_nameindex():
            lst = []
            try:
                ip = _ioctl_addr(s, name, 0x8915)
                try:
                    mask = _ioctl_addr(s, name, 0x891b)
                except OSError:
                    mask = None
                try:
                    brd = _ioctl_addr(s, name, 0x8919)
                except OSError:
                    brd = None
                flags = 0
                try:
                    flags = int(_read("/sys/class/net/%s/flags" % name).strip(), 16)
                except (OSError, ValueError):
                    pass
                if not flags & 0x2:
                    brd = None
                ptp = None
                if flags & 0x10:
                    try:
                        ptp = _ioctl_addr(s, name, 0x8913)
                    except OSError:
                        ptp = None
                    brd = None
                lst.append(snicaddr(socket.AF_INET, ip, mask, brd, ptp))
            except OSError:
                pass
            for a, m in v6.get(name, []):
                lst.append(snicaddr(socket.AF_INET6, a, m, None, None))
            try:
                mac = _read("/sys/class/net/%s/address" % name).strip()
                if mac:
                    bc = None
                    try:
                        bc = _read("/sys/class/net/%s/broadcast" % name).strip()
                    except OSError:
                        pass
                    if not _if_flags(s, name) & 0x2:
                        bc = None
                    lst.append(snicaddr(AF_LINK, mac.replace(":", "-") if WINDOWS else mac, None, bc, None))
            except OSError:
                pass
            ret[name] = lst
    finally:
        s.close()
    return ret


_IFF = ["up", "broadcast", "debug", "loopback", "pointopoint", "notrailers", "running", "noarp", "promisc", "allmulti", "master", "slave", "multicast", "portsel", "automedia", "dynamic"]


def net_if_stats():
    _need_linux("net_if_stats")
    ret = {}
    sk = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    for _, name in socket.if_nameindex():
        base = "/sys/class/net/%s" % name
        flags = _if_flags(sk, name)
        try:
            operstate = _read(base + "/operstate").strip()
        except OSError:
            operstate = "unknown"
        isup = bool(flags & 0x1) and operstate != "down"
        try:
            mtu = int(_read(base + "/mtu").strip())
        except (OSError, ValueError):
            mtu = 0
        try:
            speed = int(_read(base + "/speed").strip())
            if speed < 0:
                speed = 0
        except (OSError, ValueError):
            speed = 0
        try:
            d = _read(base + "/duplex").strip()
        except OSError:
            d = ""
        duplex = {"full": NicDuplex.NIC_DUPLEX_FULL, "half": NicDuplex.NIC_DUPLEX_HALF}.get(d, NicDuplex.NIC_DUPLEX_UNKNOWN)
        fl = ",".join(n for i, n in enumerate(_IFF) if flags & (1 << i))
        ret[name] = snicstats(isup, duplex, speed, mtu, fl)
    sk.close()
    return ret


def _hex_addr(h, family):
    ip, _, port = h.partition(":")
    port = int(port, 16)
    if family == socket.AF_INET:
        ip = socket.inet_ntoa(struct.pack("<I", int(ip, 16)))
    else:
        b = bytes.fromhex(ip)
        b = b"".join(b[i:i + 4][::-1] for i in range(0, 16, 4))
        ip = socket.inet_ntop(socket.AF_INET6, b)
    return addr(ip, port)


def _inode_pids():
    m = {}
    try:
        pids_ = [int(x) for x in os.listdir("/proc") if x.isdigit()]
    except OSError:
        return m
    for pid in pids_:
        try:
            for fd in os.listdir("/proc/%d/fd" % pid):
                try:
                    link = os.readlink("/proc/%d/fd/%s" % (pid, fd))
                except OSError:
                    continue
                if link.startswith("socket:["):
                    m.setdefault(int(link[8:-1]), []).append((pid, int(fd)))
        except OSError:
            continue
    return m


# AF_UNIX exists only where the platform has it (Windows': no); -1 never matches
_AF_UNIX = getattr(socket, "AF_UNIX", -1)

_CONN_KINDS = {
    "all": ([socket.AF_INET, socket.AF_INET6, _AF_UNIX], [socket.SOCK_STREAM, socket.SOCK_DGRAM]),
    "tcp": ([socket.AF_INET, socket.AF_INET6], [socket.SOCK_STREAM]),
    "tcp4": ([socket.AF_INET], [socket.SOCK_STREAM]),
    "tcp6": ([socket.AF_INET6], [socket.SOCK_STREAM]),
    "udp": ([socket.AF_INET, socket.AF_INET6], [socket.SOCK_DGRAM]),
    "udp4": ([socket.AF_INET], [socket.SOCK_DGRAM]),
    "udp6": ([socket.AF_INET6], [socket.SOCK_DGRAM]),
    "unix": ([_AF_UNIX], [socket.SOCK_STREAM, socket.SOCK_DGRAM]),
    "inet": ([socket.AF_INET, socket.AF_INET6], [socket.SOCK_STREAM, socket.SOCK_DGRAM]),
    "inet4": ([socket.AF_INET], [socket.SOCK_STREAM, socket.SOCK_DGRAM]),
    "inet6": ([socket.AF_INET6], [socket.SOCK_STREAM, socket.SOCK_DGRAM]),
}


def _connections(kind, only_pid=None):
    if kind not in _CONN_KINDS:
        raise ValueError("invalid %r kind argument; choose between %s" % (kind, ", ".join(repr(x) for x in _CONN_KINDS)))
    families, types = _CONN_KINDS[kind]
    inodes = _inode_pids()
    res = []
    tables = [("/proc/net/tcp", socket.AF_INET, socket.SOCK_STREAM), ("/proc/net/tcp6", socket.AF_INET6, socket.SOCK_STREAM),
              ("/proc/net/udp", socket.AF_INET, socket.SOCK_DGRAM), ("/proc/net/udp6", socket.AF_INET6, socket.SOCK_DGRAM)]
    for path, family, typ in tables:
        if family not in families or typ not in types:
            continue
        try:
            with open(path) as f:
                lines = f.readlines()[1:]
        except OSError:
            continue
        for line in lines:
            f_ = line.split()
            if len(f_) < 10:
                continue
            laddr = _hex_addr(f_[1], family)
            raddr = _hex_addr(f_[2], family)
            status = _TCP_STATUSES.get(f_[3], CONN_NONE) if typ == socket.SOCK_STREAM else CONN_NONE
            if not raddr.port and raddr.ip in ("0.0.0.0", "::"):
                raddr = ()
            inode = int(f_[9])
            for pid, fd in (inodes.get(inode) or [(None, -1)]):
                if only_pid is not None and pid != only_pid:
                    continue
                res.append((fd, family, typ, laddr, raddr, status, pid))
    if _AF_UNIX in families:
        try:
            with open("/proc/net/unix") as f:
                lines = f.readlines()[1:]
        except OSError:
            lines = []
        for line in lines:
            f_ = line.split(None, 7)
            if len(f_) < 7:
                continue
            typ = {1: socket.SOCK_STREAM, 2: socket.SOCK_DGRAM, 5: socket.SOCK_SEQPACKET}.get(int(f_[4]), None)
            if typ is None or (typ not in types and typ != socket.SOCK_SEQPACKET):
                continue
            path = f_[7].strip() if len(f_) > 7 else ""
            inode = int(f_[6])
            for pid, fd in (inodes.get(inode) or [(None, -1)]):
                if only_pid is not None and pid != only_pid:
                    continue
                res.append((fd, _AF_UNIX, typ, path, "", CONN_NONE, pid))
    return res


def net_connections(kind="inet"):
    _need_linux("net_connections")
    return [sconn(*c) for c in _connections(kind)]


# ── sensors, boot time, users ───────────────────────────────────────────────
def sensors_temperatures(fahrenheit=False):
    _need_linux("sensors_temperatures")
    ret = {}
    base = "/sys/class/hwmon"
    try:
        hw = sorted(os.listdir(base))
    except OSError:
        hw = []
    for h in hw:
        d = "%s/%s" % (base, h)
        try:
            name = _read(d + "/name").strip()
        except OSError:
            name = ""
        for fn in sorted(os.listdir(d)):
            if fn.startswith("temp") and fn.endswith("_input"):
                stem = d + "/" + fn[:-6]
                try:
                    cur = int(_read(stem + "_input")) / 1000.0
                except (OSError, ValueError):
                    continue

                def opt(suffix):
                    try:
                        return int(_read(stem + suffix)) / 1000.0
                    except (OSError, ValueError):
                        return None
                label = ""
                try:
                    label = _read(stem + "_label").strip()
                except OSError:
                    pass
                hi, crit = opt("_max"), opt("_crit")
                if fahrenheit:
                    cur = cur * 1.8 + 32
                    hi = hi * 1.8 + 32 if hi is not None else None
                    crit = crit * 1.8 + 32 if crit is not None else None
                ret.setdefault(name, []).append(shwtemp(label, cur, hi, crit))
    return ret


def sensors_fans():
    _need_linux("sensors_fans")
    ret = {}
    base = "/sys/class/hwmon"
    try:
        hw = sorted(os.listdir(base))
    except OSError:
        hw = []
    for h in hw:
        d = "%s/%s" % (base, h)
        try:
            name = _read(d + "/name").strip()
        except OSError:
            name = ""
        for fn in sorted(os.listdir(d)):
            if fn.startswith("fan") and fn.endswith("_input"):
                try:
                    ret.setdefault(name, []).append(sfan("", int(_read(d + "/" + fn))))
                except (OSError, ValueError):
                    pass
    return ret


def sensors_battery():
    _need_linux("sensors_battery")
    base = "/sys/class/power_supply"
    try:
        names = sorted(os.listdir(base))
    except OSError:
        return None
    for n in names:
        d = "%s/%s" % (base, n)
        try:
            if _read(d + "/type").strip() != "Battery":
                continue
            percent = int(_read(d + "/capacity"))
            status = _read(d + "/status").strip().lower()
        except (OSError, ValueError):
            continue
        plugged = status in ("charging", "full")
        secs = POWER_TIME_UNLIMITED if plugged else None
        try:
            if not plugged:
                now = int(_read(d + "/energy_now"))
                power = int(_read(d + "/power_now"))
                if power:
                    secs = int(3600.0 * now / power)
        except (OSError, ValueError):
            pass
        if secs is None:
            secs = POWER_TIME_UNKNOWN
        return sbattery(percent, secs, plugged)
    return None


_boot_time_cache = None


def boot_time():
    _need_linux("boot_time")
    with open("/proc/stat") as f:
        for line in f:
            if line.startswith("btime"):
                return float(line.split()[1])
    raise RuntimeError("line 'btime' not found in /proc/stat")


def users():
    _need_linux("users")
    ret = []
    for path in ("/var/run/utmp", "/run/utmp"):
        if os.path.exists(path):
            break
    else:
        return ret
    size = 384
    data = _readbytes(path)
    for off in range(0, len(data) - size + 1, size):
        rec = data[off:off + size]
        ut_type, ut_pid = struct.unpack_from("<ii", rec, 0)
        if ut_type != 7:
            continue
        line = rec[8:40].split(b"\0")[0].decode("utf-8", "replace")
        user = rec[44:76].split(b"\0")[0].decode("utf-8", "replace")
        host = rec[76:332].split(b"\0")[0].decode("utf-8", "replace")
        sec = struct.unpack_from("<i", rec, 340)[0]
        if user == "":
            continue
        ret.append(suser(user, line or None, host or None, float(sec), ut_pid))
    return ret


# ── processes ───────────────────────────────────────────────────────────────
def pids():
    if LINUX:
        return sorted(int(x) for x in os.listdir("/proc") if x.isdigit())
    out = subprocess.run(["ps", "-A", "-o", "pid="], capture_output=True, text=True).stdout
    return sorted(int(x) for x in out.split())


def pid_exists(pid):
    if pid < 0:
        return False
    if pid == 0:
        return 0 in pids()
    try:
        os.kill(pid, 0)
    except OSError as err:
        if err.errno == errno.ESRCH:
            return False
        if err.errno == errno.EPERM:
            return True
        raise
    if LINUX:
        # a zombie still has a /proc entry; a pid of another namespace does not
        return os.path.exists("/proc/%d" % pid)
    return True


def _wrap_exceptions(fn):
    @functools.wraps(fn)
    def wrapper(self, *args, **kwargs):
        try:
            return fn(self, *args, **kwargs)
        except PermissionError:
            raise AccessDenied(self.pid, self._name)
        except (FileNotFoundError, ProcessLookupError):
            if not os.path.exists("/proc/%d" % self.pid):
                raise NoSuchProcess(self.pid, self._name)
            if self._zombie():
                raise ZombieProcess(self.pid, self._name, self._ppid)
            raise
        except OSError as err:
            if err.errno == errno.ESRCH:
                raise NoSuchProcess(self.pid, self._name)
            if err.errno in (errno.EPERM, errno.EACCES):
                raise AccessDenied(self.pid, self._name)
            raise
    return wrapper


def _terminal_map():
    ret = {}
    for pattern in ("/dev/tty", "/dev/pts"):
        base = "/dev" if pattern == "/dev/tty" else "/dev/pts"
        try:
            names = os.listdir(base)
        except OSError:
            continue
        for n in names:
            path = "%s/%s" % (base, n)
            if base == "/dev" and not n.startswith("tty"):
                continue
            try:
                ret[os.stat(path).st_rdev] = path
            except OSError:
                pass
    return ret


class Process:
    """A process of this machine, by pid (the calling process by default)."""

    def __init__(self, pid=None):
        if pid is None:
            pid = os.getpid()
        else:
            if not isinstance(pid, int):
                raise TypeError("pid must be an integer (got %r)" % (pid,))
            if pid < 0:
                raise ValueError("pid must be a positive integer (got %s)" % pid)
            try:
                _ = pid.bit_length()
            except AttributeError:
                pass
        self._pid = pid
        self._name = None
        self._exe = None
        self._create_time = None
        self._gone = False
        self._pid_reused = False
        self._ppid = None
        self._cache = None
        self._last_sys_cpu_times = None
        self._last_proc_cpu_times = None
        self._proc_name_cache = None
        if not pid_exists(pid) and pid != 0:
            raise NoSuchProcess(pid, msg="process PID not found")
        try:
            self._ident = (self._pid, self.create_time())
        except AccessDenied:
            self._ident = (self._pid, None)
        except ZombieProcess:
            self._ident = (self._pid, None)

    @property
    def pid(self):
        return self._pid

    def __str__(self):
        info = {"pid": self._pid}
        if self._name:
            info["name"] = self._name
        with self.oneshot():
            if self._pid_reused:
                info["status"] = "terminated + PID reused"
            else:
                try:
                    info["name"] = self.name()
                    info["status"] = self.status()
                except ZombieProcess:
                    info["status"] = "zombie"
                except NoSuchProcess:
                    info["status"] = "terminated"
                except AccessDenied:
                    pass
            if self._create_time is not None:
                info["started"] = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(self._create_time))
        return "psutil.Process(%s)" % ", ".join("%s=%r" % (k, v) for k, v in info.items())

    __repr__ = __str__

    def __eq__(self, other):
        if not isinstance(other, Process):
            return NotImplemented
        if self._pid_reused or other._pid_reused:
            return False
        return self._ident == other._ident

    def __ne__(self, other):
        return not self == other

    def __hash__(self):
        return hash(self._ident)

    def _zombie(self):
        try:
            return self._stat()[0] == "Z"
        except OSError:
            return False

    # -- one-shot reads: /proc/PID/stat parsed once per `with oneshot()` ----
    @contextlib.contextmanager
    def oneshot(self):
        if self._cache is not None:
            yield
            return
        self._cache = {}
        try:
            yield
        finally:
            self._cache = None

    def _cached(self, key, fn):
        if self._cache is not None:
            if key not in self._cache:
                self._cache[key] = fn()
            return self._cache[key]
        return fn()

    def _stat_fields(self):
        data = _read("/proc/%d/stat" % self._pid)
        rpar = data.rfind(")")
        name = data[data.find("(") + 1:rpar]
        rest = data[rpar + 2:].split()
        return name, rest

    def _stat(self):
        def load():
            name, rest = self._stat_fields()
            return [rest[0], name] + rest[1:]
        return self._cached("stat", load)

    @_wrap_exceptions
    def name(self):
        _need_linux("Process.name")
        st = self._stat()
        name = st[1]
        if len(name) >= 15:
            try:
                cmdline = self.cmdline()
            except (AccessDenied, ZombieProcess):
                cmdline = []
            if cmdline:
                extended = cmdline[0].split(" ")[0] if cmdline[0] else ""
                extended = os.path.basename(extended)
                if extended.startswith(name):
                    name = extended
        self._name = name
        return name

    @_wrap_exceptions
    def exe(self):
        _need_linux("Process.exe")
        try:
            path = os.readlink("/proc/%d/exe" % self._pid)
        except FileNotFoundError:
            if not os.path.exists("/proc/%d" % self._pid):
                raise NoSuchProcess(self._pid, self._name)
            return ""
        except OSError as err:
            if err.errno in (errno.EACCES, errno.EPERM):
                raise AccessDenied(self._pid, self._name)
            raise
        path = path.replace("\x00", "")
        if path.endswith(" (deleted)") and not os.path.exists(path):
            path = path[:-10]
        return path

    @_wrap_exceptions
    def cmdline(self):
        _need_linux("Process.cmdline")
        data = _readbytes("/proc/%d/cmdline" % self._pid).decode("utf-8", "surrogateescape")
        if not data:
            return []
        sep = "\x00" if data.endswith("\x00") else " "
        if data.endswith(sep):
            data = data[:-1]
        parts = data.split(sep)
        if sep == " " and len(parts) == 1:
            return parts
        return parts

    @_wrap_exceptions
    def environ(self):
        _need_linux("Process.environ")
        raw = _readbytes("/proc/%d/environ" % self._pid).decode("utf-8", "surrogateescape")
        ret = {}
        for item in raw.split("\x00"):
            if "=" in item:
                k, _, v = item.partition("=")
                ret[k] = v
        return ret

    @_wrap_exceptions
    def _raw_create_time(self):
        _need_linux("Process.create_time")
        name, rest = self._stat_fields()
        return int(rest[19]) / _clk_tck() + boot_time()

    def create_time(self, monotonic=False):
        if self._create_time is None:
            self._create_time = self._raw_create_time()
        if monotonic:
            return self._create_time - boot_time()
        return self._create_time

    @_wrap_exceptions
    def status(self):
        _need_linux("Process.status")
        letter = self._stat()[0]
        return _STATUSES.get(letter, "?")

    @_wrap_exceptions
    def ppid(self):
        _need_linux("Process.ppid")
        self._ppid = int(self._stat()[2])
        return self._ppid

    def parent(self):
        ppid = self.ppid()
        if ppid is not None:
            try:
                return Process(ppid)
            except NoSuchProcess:
                return None
        return None

    def parents(self):
        ret = []
        p = self
        while True:
            pp = p.parent()
            if pp is None:
                break
            ret.append(pp)
            if pp.pid == 0 or pp.pid == p.pid:
                break
            p = pp
        return ret

    def children(self, recursive=False):
        ppid_map = collections.defaultdict(list)
        for p in pids():
            try:
                with open("/proc/%d/stat" % p) as f:
                    data = f.read()
                ppid = int(data[data.rfind(")") + 2:].split()[1])
                ppid_map[ppid].append(p)
            except (OSError, ValueError, IndexError):
                continue
        ret = []
        if not recursive:
            for pid in ppid_map.get(self.pid, []):
                try:
                    child = Process(pid)
                    if child.create_time() >= self.create_time():
                        ret.append(child)
                except (NoSuchProcess, ZombieProcess):
                    pass
        else:
            seen = set()
            stack = [self.pid]
            while stack:
                pid = stack.pop()
                if pid in seen:
                    continue
                seen.add(pid)
                for child_pid in ppid_map.get(pid, []):
                    try:
                        child = Process(child_pid)
                        if child.create_time() >= self.create_time():
                            ret.append(child)
                            stack.append(child_pid)
                    except (NoSuchProcess, ZombieProcess):
                        pass
        return ret

    def _status_fields(self):
        out = {}
        with open("/proc/%d/status" % self._pid) as f:
            for line in f:
                k, _, v = line.partition(":")
                out[k] = v.strip()
        return out

    @_wrap_exceptions
    def uids(self):
        _need_linux("Process.uids")
        f = self._status_fields()["Uid"].split()
        return puids(int(f[0]), int(f[1]), int(f[2]))

    @_wrap_exceptions
    def gids(self):
        _need_linux("Process.gids")
        f = self._status_fields()["Gid"].split()
        return pgids(int(f[0]), int(f[1]), int(f[2]))

    def username(self):
        uid = self.uids().real
        try:
            import pwd
            return pwd.getpwuid(uid).pw_name
        except (KeyError, ImportError):
            return str(uid)

    @_wrap_exceptions
    def terminal(self):
        tty_nr = int(self._stat()[5])
        if tty_nr <= 0:
            return None
        return _terminal_map().get(tty_nr)

    @_wrap_exceptions
    def cwd(self):
        _need_linux("Process.cwd")
        try:
            return os.readlink("/proc/%d/cwd" % self._pid)
        except FileNotFoundError:
            if not os.path.exists("/proc/%d" % self._pid):
                raise NoSuchProcess(self._pid, self._name)
            return ""

    @_wrap_exceptions
    def nice(self, value=None):
        if value is None:
            return int(self._stat()[17])
        if self._pid == 0:
            raise AccessDenied(self._pid, self._name)
        os.setpriority(os.PRIO_PROCESS, self._pid, value)

    @_wrap_exceptions
    def ionice(self, ioclass=None, value=None):
        """Get or set the I/O priority (Linux: ioprio_get / ioprio_set through
        the syscall, as psutil's C extension does).  `ionice()` returns
        `pionice(ioclass, value)`; `ionice(ioclass, value)` sets it."""
        _need_linux("Process.ionice")
        if ioclass is None:
            if value is not None:
                raise ValueError("'ioclass' argument must be specified")
            cls, val = _ioprio_get(self._pid, self._name)
            return pionice(IOPriority(cls), val)
        if value is None:
            value = 0
        if value and ioclass in (IOPriority.IOPRIO_CLASS_IDLE, IOPriority.IOPRIO_CLASS_NONE):
            raise ValueError("%r ioclass accepts no value" % (IOPriority(ioclass),))
        if value < 0 or value > 7:
            raise ValueError("value not in 0-7 range")
        _ioprio_set(self._pid, self._name, int(ioclass), int(value))

    @_wrap_exceptions
    def cpu_times(self):
        _need_linux("Process.cpu_times")
        st = self._stat()
        t = _clk_tck()
        utime, stime, cutime, cstime = float(st[12]) / t, float(st[13]) / t, float(st[14]) / t, float(st[15]) / t
        iowait = float(st[40]) / t if len(st) > 40 else 0.0
        return pcputimes(utime, stime, cutime, cstime, iowait)

    def cpu_percent(self, interval=None):
        blocking = interval is not None and interval > 0.0
        if interval is not None and interval < 0:
            raise ValueError("interval is not positive (got %r)" % interval)
        num_cpus = cpu_count() or 1

        def timer():
            return sum(cpu_times())

        if blocking:
            st1 = timer()
            pt1 = self.cpu_times()
            time.sleep(interval)
            st2 = timer()
            pt2 = self.cpu_times()
        else:
            st1 = self._last_sys_cpu_times
            pt1 = self._last_proc_cpu_times
            st2 = timer()
            pt2 = self.cpu_times()
            if st1 is None or pt1 is None:
                self._last_sys_cpu_times = st2
                self._last_proc_cpu_times = pt2
                return 0.0
            self._last_sys_cpu_times = st2
            self._last_proc_cpu_times = pt2
        delta_proc = (pt2.user - pt1.user) + (pt2.system - pt1.system)
        delta_time = st2 - st1
        if delta_time <= 0:
            return 0.0
        try:
            overall_cpus_percent = (delta_proc / delta_time) * 100
        except ZeroDivisionError:
            return 0.0
        single_cpu_percent = overall_cpus_percent * num_cpus
        return round(single_cpu_percent, 1)

    @_wrap_exceptions
    def cpu_num(self):
        return int(self._stat()[37])

    @_wrap_exceptions
    def cpu_affinity(self, cpus=None):
        _need_linux("Process.cpu_affinity")
        if cpus is None:
            return sorted(os.sched_getaffinity(self._pid))
        allowed = list(range(len(cpu_times(percpu=True))))
        if not cpus:
            cpus = allowed
        for c in cpus:
            if c not in allowed:
                raise ValueError("invalid CPU number %r; choose between %s" % (c, allowed))
        os.sched_setaffinity(self._pid, set(cpus))

    @_wrap_exceptions
    def memory_info(self):
        _need_linux("Process.memory_info")
        f = _read("/proc/%d/statm" % self._pid).split()
        ps = _pagesize()
        vms, rss, shared, text, lib, data, dirty = [int(x) * ps for x in f[:7]]
        return pmem(rss, vms, shared, text, lib, data, dirty)

    @_wrap_exceptions
    def memory_full_info(self):
        base = self.memory_info()
        uss = pss = swap = 0
        try:
            with open("/proc/%d/smaps_rollup" % self._pid) as f:
                for line in f:
                    if line.startswith("Private_"):
                        uss += int(line.split()[1]) * 1024
                    elif line.startswith("Pss:"):
                        pss = int(line.split()[1]) * 1024
                    elif line.startswith("Swap:"):
                        swap = int(line.split()[1]) * 1024
        except FileNotFoundError:
            for m in self._smaps():
                uss += m["Private_Clean"] + m["Private_Dirty"]
                pss += m["Pss"]
                swap += m["Swap"]
        return pfullmem(*(tuple(base) + (uss, pss, swap)))

    def memory_percent(self, memtype="rss"):
        valid = pfullmem._fields
        if memtype not in valid:
            raise ValueError("invalid memtype %r; valid types are %r" % (memtype, valid))
        fun = self.memory_info if memtype in pmem._fields else self.memory_full_info
        value = getattr(fun(), memtype)
        total = virtual_memory().total
        return value * 100.0 / total

    def _smaps(self):
        out = []
        cur = None
        with open("/proc/%d/smaps" % self._pid) as f:
            for line in f:
                first = line.split(None, 5)
                if len(first) >= 5 and "-" in first[0] and ":" not in first[0]:
                    cur = {"addr": first[0], "perms": first[1], "path": first[5].strip() if len(first) > 5 else "",
                           "Rss": 0, "Size": 0, "Pss": 0, "Shared_Clean": 0, "Shared_Dirty": 0, "Private_Clean": 0,
                           "Private_Dirty": 0, "Referenced": 0, "Anonymous": 0, "Swap": 0}
                    out.append(cur)
                elif cur is not None:
                    k, _, v = line.partition(":")
                    if k in cur:
                        cur[k] = int(v.split()[0]) * 1024
        return out

    @_wrap_exceptions
    def memory_maps(self, grouped=True):
        _need_linux("Process.memory_maps")
        maps = self._smaps()
        keys = ["Rss", "Size", "Pss", "Shared_Clean", "Shared_Dirty", "Private_Clean", "Private_Dirty", "Referenced", "Anonymous", "Swap"]
        if not grouped:
            return [pmmap_ext(m["addr"], m["perms"], m["path"] or "[anon]", *[m[k] for k in keys]) for m in maps]
        by = {}
        order = []
        for m in maps:
            p = m["path"] or "[anon]"
            if p not in by:
                by[p] = dict.fromkeys(keys, 0)
                order.append(p)
            for k in keys:
                by[p][k] += m[k]
        return [pmmap_grouped(p, *[by[p][k] for k in keys]) for p in order]

    @_wrap_exceptions
    def num_threads(self):
        return int(self._stat()[18])

    @_wrap_exceptions
    def threads(self):
        _need_linux("Process.threads")
        out = []
        t = _clk_tck()
        for tid in sorted(int(x) for x in os.listdir("/proc/%d/task" % self._pid)):
            try:
                data = _read("/proc/%d/task/%d/stat" % (self._pid, tid))
            except OSError:
                continue
            rest = data[data.rfind(")") + 2:].split()
            out.append(pthread(tid, float(rest[11]) / t, float(rest[12]) / t))
        return out

    @_wrap_exceptions
    def num_fds(self):
        _need_linux("Process.num_fds")
        return len(os.listdir("/proc/%d/fd" % self._pid))

    @_wrap_exceptions
    def num_ctx_switches(self):
        f = self._status_fields()
        return pctxsw(int(f.get("voluntary_ctxt_switches", 0)), int(f.get("nonvoluntary_ctxt_switches", 0)))

    @_wrap_exceptions
    def io_counters(self):
        _need_linux("Process.io_counters")
        d = {}
        with open("/proc/%d/io" % self._pid) as f:
            for line in f:
                k, _, v = line.partition(":")
                d[k] = int(v)
        return pio(d["syscr"], d["syscw"], d["read_bytes"], d["write_bytes"], d["rchar"], d["wchar"])

    @_wrap_exceptions
    def open_files(self):
        _need_linux("Process.open_files")
        out = []
        for fd in sorted(os.listdir("/proc/%d/fd" % self._pid), key=int):
            try:
                path = os.readlink("/proc/%d/fd/%s" % (self._pid, fd))
            except OSError:
                continue
            if path.startswith("/") and os.path.isfile(path):
                position = mode = flags = 0
                try:
                    with open("/proc/%d/fdinfo/%s" % (self._pid, fd)) as f:
                        pos = f.readline().split()[1]
                        flags = int(f.readline().split()[1], 8)
                        position = int(pos)
                except (OSError, IndexError, ValueError):
                    pass
                acc = flags & 0o3
                mode = {0: "r", 1: "w", 2: "r+"}.get(acc, "r")
                if flags & os.O_APPEND:
                    mode = "a" if acc == 1 else "a+"
                out.append(popenfile(path, int(fd), position, mode, flags))
        return out

    def net_connections(self, kind="inet"):
        _need_linux("Process.net_connections")
        if not pid_exists(self._pid):
            raise NoSuchProcess(self._pid, self._name)
        return [pconn(*c[:6]) for c in _connections(kind, only_pid=self._pid)]

    connections = net_connections

    @_wrap_exceptions
    def rlimit(self, resource_, limits=None):
        _need_linux("Process.rlimit")
        import resource
        if limits is None:
            return resource.prlimit(self._pid, resource_)
        return resource.prlimit(self._pid, resource_, limits)

    # -- signals and lifecycle ---------------------------------------------
    def _raise_if_pid_reused(self):
        if self._pid_reused:
            raise NoSuchProcess(self._pid, self._name, "process no longer exists and its PID has been reused")
        if self._ident[1] is None or self._pid == 0:
            return
        try:
            ct = self._raw_create_time()
        except ZombieProcess:
            return
        if (self._pid, ct) != self._ident:
            self._pid_reused = True
            raise NoSuchProcess(self._pid, self._name, "process no longer exists and its PID has been reused")

    def is_running(self):
        if self._gone or self._pid_reused:
            return False
        try:
            self._raise_if_pid_reused()
            if self._ident[1] is None and not pid_exists(self._pid):
                self._gone = True
                return False
            return True
        except ZombieProcess:
            return True
        except NoSuchProcess:
            self._gone = True
            return False

    def send_signal(self, sig):
        if self._pid == 0:
            raise ValueError("preventing sending signal to process with PID 0 as it would affect every process in the process group of the calling process (os.getpid()) instead of PID 0")
        self._raise_if_pid_reused()
        try:
            os.kill(self._pid, sig)
        except ProcessLookupError:
            self._gone = True
            raise NoSuchProcess(self._pid, self._name)
        except PermissionError:
            raise AccessDenied(self._pid, self._name)

    def suspend(self):
        self.send_signal(signal.SIGSTOP)

    def resume(self):
        self.send_signal(signal.SIGCONT)

    def terminate(self):
        self.send_signal(signal.SIGTERM)

    def kill(self):
        self.send_signal(signal.SIGKILL)

    def wait(self, timeout=None):
        if timeout is not None and not timeout >= 0:
            raise ValueError("timeout must be a positive integer")
        deadline = None if timeout is None else time.monotonic() + timeout
        is_child = False
        try:
            is_child = self.ppid() == os.getpid()
        except (NoSuchProcess, ZombieProcess):
            pass
        interval = 0.0001
        while True:
            if is_child:
                try:
                    pid, status = os.waitpid(self._pid, os.WNOHANG)
                except ChildProcessError:
                    return None
                if pid == self._pid:
                    if os.WIFEXITED(status):
                        return os.WEXITSTATUS(status)
                    if os.WIFSIGNALED(status):
                        return -os.WTERMSIG(status)
                    return status
            else:
                if not pid_exists(self._pid) or self._zombie_or_gone():
                    return None
            if deadline is not None and time.monotonic() >= deadline:
                raise TimeoutExpired(timeout, self._pid, self._name)
            time.sleep(interval)
            interval = min(interval * 2, 0.04)

    def _zombie_or_gone(self):
        try:
            self._raise_if_pid_reused()
        except NoSuchProcess:
            return True
        return False

    def as_dict(self, attrs=None, ad_value=None):
        valid_names = _PROCESS_ATTRS
        if attrs is not None:
            if not isinstance(attrs, (list, tuple, set, frozenset)):
                raise TypeError("invalid attrs type %s" % type(attrs))
            attrs = set(attrs)
            invalid = attrs - valid_names
            if invalid:
                raise ValueError("invalid attr name%s %s" % ("s" if len(invalid) > 1 else "", ", ".join(map(repr, invalid))))
        ret = {}
        with self.oneshot():
            for name in (attrs if attrs is not None else valid_names):
                if name == "pid":
                    ret[name] = self._pid
                    continue
                try:
                    ret[name] = getattr(self, name)()
                except (AccessDenied, ZombieProcess):
                    ret[name] = ad_value
                except NotImplementedError:
                    ret[name] = ad_value
                except NoSuchProcess:
                    ret[name] = ad_value
        return ret


_PROCESS_ATTRS = frozenset(["pid", "ppid", "name", "exe", "cmdline", "status", "username", "create_time", "terminal", "cwd", "uids", "gids",
                            "nice", "cpu_times", "cpu_num", "cpu_affinity", "memory_info", "memory_full_info", "memory_percent", "num_threads", "threads",
                            "num_fds", "num_ctx_switches", "io_counters", "open_files", "net_connections", "environ", "memory_maps"])


class Popen(Process):
    """subprocess.Popen whose object is also a Process."""

    def __init__(self, *args, **kwargs):
        self.__subproc = subprocess.Popen(*args, **kwargs)
        self._init_proc = False
        Process.__init__(self, self.__subproc.pid)

    def __enter__(self):
        return self

    def __exit__(self, *args, **kwargs):
        self.__subproc.__exit__(*args, **kwargs)

    def __getattribute__(self, name):
        try:
            return object.__getattribute__(self, name)
        except AttributeError:
            try:
                return object.__getattribute__(self.__subproc, name)
            except AttributeError:
                raise AttributeError("%s instance has no attribute '%s'" % (self.__class__.__name__, name))

    def wait(self, timeout=None):
        if self.__subproc.returncode is not None:
            return self.__subproc.returncode
        try:
            return self.__subproc.wait(timeout)
        except subprocess.TimeoutExpired:
            raise TimeoutExpired(timeout, self.pid, self._name)


_pmap = {}


def process_iter(attrs=None, ad_value=None):
    global _pmap
    now = pids()
    for pid in list(_pmap):
        if pid not in now:
            del _pmap[pid]
    for pid in now:
        proc = _pmap.get(pid)
        if proc is not None and proc.is_running():
            pass
        else:
            try:
                proc = Process(pid)
            except (NoSuchProcess, ZombieProcess):
                continue
            _pmap[pid] = proc
        if attrs is not None:
            try:
                proc.info = proc.as_dict(attrs=attrs, ad_value=ad_value)
            except NoSuchProcess:
                continue
        yield proc


def wait_procs(procs, timeout=None, callback=None):
    def check_gone(proc, timeout):
        try:
            returncode = proc.wait(timeout=timeout)
        except (TimeoutExpired, subprocess.TimeoutExpired):
            pass
        else:
            if returncode is not None or not proc.is_running():
                proc.returncode = returncode
                gone.add(proc)
                if callback is not None:
                    callback(proc)

    if timeout is not None and not timeout >= 0:
        raise ValueError("timeout must be a positive integer, got %s" % timeout)
    gone = set()
    alive = set(procs)
    if callback is not None and not callable(callback):
        raise TypeError("callback %r is not a callable" % callback)
    deadline = None if timeout is None else time.monotonic() + timeout
    while alive:
        if timeout is not None and timeout <= 0:
            break
        max_timeout = 1.0 / len(alive)
        if timeout is not None:
            timeout = min((deadline - time.monotonic()), max_timeout)
            if timeout <= 0:
                break
            max_timeout = min(max_timeout, timeout)
        for proc in alive:
            check_gone(proc, max_timeout)
        alive = alive - gone
    if alive:
        for proc in alive:
            check_gone(proc, 0)
        alive = alive - gone
    return (list(gone), list(alive))


PSUTIL_DEBUG = bool(os.environ.get("PSUTIL_DEBUG"))


def debug(msg):
    """If PSUTIL_DEBUG is set, print a debug message to stderr."""
    if PSUTIL_DEBUG:
        sys.stderr.write("psutil-debug> %s\n" % (msg,))



# ── ioprio (Linux): the syscalls through ctypes ─────────────────────────────
_IOPRIO_WHO_PROCESS = 1
_IOPRIO_CLASS_SHIFT = 13
_IOPRIO_SYSCALLS = {          # machine -> (ioprio_set, ioprio_get)
    "x86_64": (251, 252), "amd64": (251, 252),
    "i386": (289, 290), "i686": (289, 290), "x86": (289, 290),
    "aarch64": (30, 31), "arm64": (30, 31), "riscv64": (30, 31),
    "armv7l": (314, 315), "armv8l": (314, 315),
}
_ioprio_state = []


def _ioprio_calls():
    if not _ioprio_state:
        import ctypes
        import platform
        nums = _IOPRIO_SYSCALLS.get(platform.machine().lower())
        if nums is None:
            raise NotImplementedError("psutil: ionice: no ioprio syscall numbers for %s" % platform.machine())
        libc = ctypes.CDLL(None, use_errno=True)
        libc.syscall.restype = ctypes.c_long
        _ioprio_state.append((ctypes, libc, nums))
    return _ioprio_state[0]


def _ioprio_error(pid, name, err):
    if err == errno.ESRCH:
        raise NoSuchProcess(pid, name)
    if err in (errno.EPERM, errno.EACCES):
        raise AccessDenied(pid, name)
    raise OSError(err, os.strerror(err))


def _ioprio_get(pid, name):
    ctypes, libc, nums = _ioprio_calls()
    ctypes.set_errno(0)
    r = libc.syscall(ctypes.c_long(nums[1]), ctypes.c_long(_IOPRIO_WHO_PROCESS), ctypes.c_long(pid))
    if r < 0:
        _ioprio_error(pid, name, ctypes.get_errno())
    return int(r) >> _IOPRIO_CLASS_SHIFT, int(r) & ((1 << _IOPRIO_CLASS_SHIFT) - 1)


def _ioprio_set(pid, name, ioclass, value):
    ctypes, libc, nums = _ioprio_calls()
    ctypes.set_errno(0)
    r = libc.syscall(ctypes.c_long(nums[0]), ctypes.c_long(_IOPRIO_WHO_PROCESS), ctypes.c_long(pid),
                     ctypes.c_long((ioclass << _IOPRIO_CLASS_SHIFT) | value))
    if r < 0:
        _ioprio_error(pid, name, ctypes.get_errno())


def _libc():
    import ctypes
    return ctypes, ctypes.CDLL(None)


def heap_info():
    """Low-level statistics of the C heap allocator (glibc): bytes allocated
    by malloc/free (`heap_used`) and by mmap or large mallocs (`mmap_used`)."""
    ctypes, libc = _libc()

    class _MallInfo2(ctypes.Structure):
        _fields_ = [(n, ctypes.c_size_t) for n in (
            "arena", "ordblks", "smblks", "hblks", "hblkhd", "usmblks",
            "fsmblks", "uordblks", "fordblks", "keepcost")]
    fn = getattr(libc, "mallinfo2", None)
    if fn is None:
        raise NotImplementedError("platform lacks mallinfo2")
    fn.restype = _MallInfo2
    info = fn()
    return pheap(info.uordblks, info.hblkhd)


def heap_trim():
    """Ask the C allocator to give free heap memory back to the system."""
    ctypes, libc = _libc()
    fn = getattr(libc, "malloc_trim", None)
    if fn is None:
        raise NotImplementedError("platform lacks malloc_trim")
    fn(0)


def test():
    """Print a ps-like table of the processes."""
    print("%-10s %5s %5s %6s %6s %s" % ("USER", "PID", "PPID", "%MEM", "STATUS", "COMMAND"))
    for p in process_iter(["pid", "ppid", "username", "name", "status", "memory_percent", "cmdline"], ad_value=""):
        i = p.info
        cmd = " ".join(i["cmdline"] or []) or "[%s]" % i["name"]
        print("%-10s %5s %5s %6.1f %6s %s" % ((i["username"] or "")[:10], i["pid"], i["ppid"], i["memory_percent"] or 0.0, (i["status"] or "")[:6], cmd[:60]))


if WINDOWS:
    # round 92: the Windows backend (lib/_pswindows.ny) replaces the Linux-only functions and Process methods
    import _pswindows
    _pswindows.install(sys.modules[__name__])


if __name__ == "__main__":
    test()
