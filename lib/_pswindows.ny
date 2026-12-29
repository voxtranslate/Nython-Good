# nython: module    (import it by name: it runs in a module scope of its own)
# nython: python    (Python's binding rule: a name a function binds is its local - round 85)
# lib/_pswindows.ny - psutil's Windows backend (round 92): the system-wide
# functions and Process' methods over kernel32 / ntdll / psapi / iphlpapi /
# advapi32, called through ctypes.  lib/psutil.ny's last lines call
# `install(sys.modules["psutil"])` on Windows, which replaces the Linux-only
# functions and Process methods by these, the way psutil's own _pswindows.py
# stands behind its API; the result tuples are psutil's Windows ones
# (scputimes(user, system, idle, interrupt, dpc), svmem(total, available,
# percent, used, free), pmem with its twelve fields, ...).
#
# What is covered, and how (the numbers were checked against facts the
# process knows: its own pid, its children's pids, os.cpu_count(), the host's
# memory; examples/vm_audit143.ny asserts them):
#   system   cpu_count (logical, physical), cpu_times / cpu_percent (per cpu:
#            NtQuerySystemInformation), cpu_freq, virtual_memory, swap_memory
#            (the page files), disk_usage, disk_partitions, net_io_counters
#            (GetIfTable2), net_if_addrs / net_if_stats (GetAdaptersAddresses),
#            net_connections (GetExtendedTcpTable / UdpTable), boot_time,
#            users (WTS), sensors_battery, pids, pid_exists, process_iter,
#            getloadavg (an EWMA of the runnable threads: Windows has no load
#            average, psutil emulates one the same way from a queue length)
#   Process  name, exe, cmdline, create_time, ppid / parent / children,
#            status (running / stopped when every thread is suspended),
#            username, cwd, environ (the PEB of an x64 process), nice (the
#            priority classes), cpu_times / cpu_percent, cpu_affinity,
#            memory_info / memory_full_info (uss), memory_percent,
#            num_threads / threads, num_handles, num_ctx_switches,
#            io_counters, net_connections, suspend / resume (NtSuspendProcess),
#            terminate / kill, send_signal (SIGTERM, CTRL_C_EVENT,
#            CTRL_BREAK_EVENT), wait (the exit code), is_running
# Not covered (NotImplementedError, never made-up data): disk_io_counters,
# cpu_stats, sensors_temperatures / fans, Process.open_files / memory_maps,
# environ / cwd of a 32-bit (WOW64) process, uids / gids / terminal /
# num_fds / rlimit / cpu_num (POSIX concepts: psutil has no such methods on
# Windows either).

import os
import sys
import time
import errno
import struct
import socket
import ctypes
import collections

if os.name != "nt":
    raise ImportError("_pswindows is for Windows")

import _nywinproc as _wp

P = None            # the psutil module, set by install()

# ── constants ───────────────────────────────────────────────────────────────
ABOVE_NORMAL_PRIORITY_CLASS = _wp.ABOVE_NORMAL_PRIORITY_CLASS
BELOW_NORMAL_PRIORITY_CLASS = _wp.BELOW_NORMAL_PRIORITY_CLASS
HIGH_PRIORITY_CLASS = _wp.HIGH_PRIORITY_CLASS
IDLE_PRIORITY_CLASS = _wp.IDLE_PRIORITY_CLASS
NORMAL_PRIORITY_CLASS = _wp.NORMAL_PRIORITY_CLASS
REALTIME_PRIORITY_CLASS = _wp.REALTIME_PRIORITY_CLASS

PROCESS_TERMINATE = 0x0001
PROCESS_VM_READ = 0x0010
PROCESS_SET_INFORMATION = 0x0200
PROCESS_QUERY_INFORMATION = 0x0400
PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
SYNCHRONIZE = 0x00100000
STILL_ACTIVE = 259
WAIT_TIMEOUT = 0x102
WAIT_OBJECT_0 = 0
INFINITE = 0xFFFFFFFF
ERROR_ACCESS_DENIED = 5
ERROR_INVALID_PARAMETER = 87
ERROR_INSUFFICIENT_BUFFER = 122
ERROR_NOT_ENOUGH_MEMORY = 8

_FILETIME_EPOCH = 11644473600          # seconds from 1601 to 1970
_TICKS = 1e7                           # 100 ns

# ── result tuples (psutil's Windows shapes) ─────────────────────────────────
scputimes = collections.namedtuple("scputimes", ["user", "system", "idle", "interrupt", "dpc"])
svmem = collections.namedtuple("svmem", ["total", "available", "percent", "used", "free"])
pmem = collections.namedtuple("pmem", ["rss", "vms", "num_page_faults", "peak_wset", "wset", "peak_paged_pool", "paged_pool",
                                       "peak_nonpaged_pool", "nonpaged_pool", "pagefile", "peak_pagefile", "private"])
pfullmem = collections.namedtuple("pfullmem", list(pmem._fields) + ["uss"])
pcputimes = collections.namedtuple("pcputimes", ["user", "system", "children_user", "children_system"])
pio = collections.namedtuple("pio", ["read_count", "write_count", "read_bytes", "write_bytes", "other_count", "other_bytes"])
pctxsw = collections.namedtuple("pctxsw", ["voluntary", "involuntary"])
pthread = collections.namedtuple("pthread", ["id", "user_time", "system_time"])
scpustats = collections.namedtuple("scpustats", ["ctx_switches", "interrupts", "soft_interrupts", "syscalls"])

# ── DLLs ────────────────────────────────────────────────────────────────────
_k32 = ctypes.WinDLL("kernel32", use_last_error=True)
_nt = ctypes.WinDLL("ntdll", use_last_error=True)
_psapi = None
_ip = None
_adv = None
_wts = None
_u32 = ctypes.c_uint32
_i32 = ctypes.c_int32
_vp = ctypes.c_void_p
_u64 = ctypes.c_uint64
_sz = ctypes.c_size_t
_wch = ctypes.c_wchar_p


def _sig(fn, res, *args):
    fn.restype = res
    fn.argtypes = list(args)
    return fn


_sig(_k32.OpenProcess, _vp, _u32, _i32, _u32)
_sig(_k32.CloseHandle, _i32, _vp)
_sig(_k32.GetExitCodeProcess, _i32, _vp, _vp)
_sig(_k32.WaitForSingleObject, _u32, _vp, _u32)
_sig(_k32.GetSystemTimes, _i32, _vp, _vp, _vp)
_sig(_k32.ReadProcessMemory, _i32, _vp, _vp, _vp, _sz, _vp)
_sig(_k32.QueryFullProcessImageNameW, _i32, _vp, _u32, _vp, _vp)
_sig(_k32.GetProcessAffinityMask, _i32, _vp, _vp, _vp)
_sig(_k32.SetProcessAffinityMask, _i32, _vp, _sz)
_sig(_k32.IsWow64Process, _i32, _vp, _vp)
_sig(_k32.GetTickCount64, _u64)
_sig(_k32.GlobalMemoryStatusEx, _i32, _vp)
_sig(_k32.GetDiskFreeSpaceExW, _i32, _wch, _vp, _vp, _vp)
_sig(_k32.GetLogicalDriveStringsW, _u32, _u32, _vp)
_sig(_k32.GetDriveTypeW, _u32, _wch)
_sig(_k32.GetVolumeInformationW, _i32, _wch, _vp, _u32, _vp, _vp, _vp, _vp, _u32)
_sig(_k32.SetErrorMode, _u32, _u32)
_sig(_k32.GetSystemPowerStatus, _i32, _vp)
_sig(_k32.GetLastError, _u32)
_sig(_nt.NtQuerySystemInformation, _i32, _u32, _vp, _u32, _vp)
_sig(_nt.NtQueryInformationProcess, _i32, _vp, _u32, _vp, _u32, _vp)


def _dll(name):
    return ctypes.WinDLL(name, use_last_error=True)


def _psapi_dll():
    global _psapi
    if _psapi is None:
        _psapi = _dll("psapi")
        _sig(_psapi.K32QueryWorkingSet if hasattr(_psapi, "K32QueryWorkingSet") else _psapi.QueryWorkingSet, _i32, _vp, _vp, _u32)
    return _psapi


def _ip_dll():
    global _ip
    if _ip is None:
        _ip = _dll("iphlpapi")
        _sig(_ip.GetAdaptersAddresses, _u32, _u32, _u32, _vp, _vp, _vp)
        _sig(_ip.GetExtendedTcpTable, _u32, _vp, _vp, _i32, _u32, _i32, _u32)
        _sig(_ip.GetExtendedUdpTable, _u32, _vp, _vp, _i32, _u32, _i32, _u32)
        _sig(_ip.GetIfTable2, _u32, _vp)
        _sig(_ip.FreeMibTable, None, _vp)
    return _ip


def _adv_dll():
    global _adv
    if _adv is None:
        _adv = _dll("advapi32")
        _sig(_adv.OpenProcessToken, _i32, _vp, _u32, _vp)
        _sig(_adv.GetTokenInformation, _i32, _vp, _u32, _vp, _u32, _vp)
        _sig(_adv.LookupAccountSidW, _i32, _vp, _vp, _vp, _vp, _vp, _vp, _vp)
    return _adv


def _detect_wine():
    try:
        return hasattr(ctypes.WinDLL("ntdll"), "wine_get_version")
    except OSError:
        return False


IS_WINE = _detect_wine()          # running under Wine: what Wine does not model reads as zero or absent


def _last_error():
    return ctypes.get_last_error()


def _buf(n):
    return ctypes.create_string_buffer(n)


def _ref(x):
    return ctypes.byref(x)


# ── exceptions ──────────────────────────────────────────────────────────────
def _wrap_exceptions(fn):
    """The Windows twin of psutil's wrapper: the OSErrors this module raises
    (PermissionError, ProcessLookupError) become AccessDenied / NoSuchProcess."""
    def wrapper(self, *args, **kwargs):
        try:
            return fn(self, *args, **kwargs)
        except PermissionError:
            raise P.AccessDenied(self.pid, self._name)
        except ProcessLookupError:
            raise P.NoSuchProcess(self.pid, self._name)
    wrapper.__name__ = fn.__name__
    wrapper.__doc__ = fn.__doc__
    wrapper.__wrapped__ = fn
    return wrapper


def _win_error(what, err=None):
    if err is None:
        err = _last_error()
    if err == ERROR_ACCESS_DENIED:
        return PermissionError(errno.EACCES, "%s: access denied" % what)
    if err == ERROR_INVALID_PARAMETER:
        return ProcessLookupError(errno.ESRCH, "%s: no such process" % what)
    e = OSError(0, "%s failed: Win32 error %d" % (what, err))
    return e


def _nt_error(what, status):
    status &= 0xFFFFFFFF
    if status == 0xC0000022:
        return PermissionError(errno.EACCES, "%s: access denied" % what)
    if status in (0xC000000B, 0xC0000008):          # invalid cid / handle
        return ProcessLookupError(errno.ESRCH, "%s: no such process" % what)
    return OSError(0, "%s failed: NTSTATUS 0x%08X" % (what, status))


def _open(pid, access):
    if pid == 0:
        raise PermissionError(errno.EACCES, "pid 0: access denied")
    h = _k32.OpenProcess(access, 0, pid)
    if not h:
        raise _win_error("OpenProcess(%d)" % pid)
    return h


def _close(h):
    _k32.CloseHandle(h)


# ── the process snapshot (NtQuerySystemInformation(SystemProcessInformation)) ─
class _Info:
    """One process of a snapshot: the fields psutil's proc_info gives."""

    def __init__(self, raw, off, base):
        (nxt, nth, wsp, hardfaults, _hw, _cycle, create, user, kernel, nlen, nmax, nptr, prio, pid, ppid, handles, session,
         _key, peak_vs, vs, pagefaults, peak_ws, ws, qpp_peak, qpp, qnp_peak, qnp, pagefile, peak_pagefile, private) = (
            struct.unpack_from("<II qII Q qqq HH4xQ i4x QQ II Q QQ I4x QQQQQQQQQ", raw, off))
        self.next_offset = nxt
        self.num_threads = nth
        self.create = create
        self.user_100ns = user
        self.kernel_100ns = kernel
        self.pid = pid
        self.ppid = ppid
        self.handles = handles
        self.session = session
        self.base_priority = prio
        self.mem = (pagefaults, peak_ws, ws, qpp_peak, qpp, qnp_peak, qnp, pagefile, peak_pagefile, private)
        self.virtual_size = vs
        self.io = struct.unpack_from("<6q", raw, off + 208)
        if pid == 0:
            self.name = "System Idle Process"
        elif nlen and nptr:
            start = nptr - base
            self.name = raw[start:start + nlen].decode("utf-16-le", "replace")
        else:
            self.name = "System" if pid == 4 else ""
        self._raw = raw
        self._thread_off = off + 256

    def threads(self):
        """[(tid, user_100ns, kernel_100ns, ctx_switches, state, wait_reason)]"""
        out = []
        raw = self._raw
        for i in range(self.num_threads):
            o = self._thread_off + i * 80
            kern, user = struct.unpack_from("<qq", raw, o)
            tid, = struct.unpack_from("<Q", raw, o + 48)
            ctx, state, reason = struct.unpack_from("<III", raw, o + 64)
            out.append((tid, user, kern, ctx, state, reason))
        return out


def _snapshot():
    """{pid: _Info} of every process, from one NtQuerySystemInformation call."""
    size = 1 << 18
    while True:
        buf = _buf(size)
        need = _u32(0)
        status = _nt.NtQuerySystemInformation(5, buf, size, _ref(need)) & 0xFFFFFFFF
        if status == 0:
            break
        if status in (0xC0000004, 0xC0000023, 0x80000005):     # length mismatch / buffer too small / overflow
            size = max(size * 2, need.value + (1 << 16))
            continue
        raise _nt_error("NtQuerySystemInformation(SystemProcessInformation)", status)
    base = ctypes.addressof(buf)
    raw = buf.raw
    out = {}
    off = 0
    while True:
        info = _Info(raw, off, base)
        out[info.pid] = info
        if info.next_offset == 0:
            break
        off += info.next_offset
    return out


def _exited(info):
    """An ended process another one still holds a handle to stays in the
    snapshot with no threads (Windows' zombie); the System entries have
    none either."""
    return info.num_threads == 0 and info.pid > 4


def _info(pid):
    info = _snapshot().get(pid)
    if info is None or _exited(info):
        raise ProcessLookupError(errno.ESRCH, "no such process (pid %d)" % pid)
    return info


def _unix_time(filetime):
    return filetime / _TICKS - _FILETIME_EPOCH


# ── pids ────────────────────────────────────────────────────────────────────
def pids():
    return sorted(pid for pid, info in _snapshot().items() if not _exited(info))


def pid_exists(pid):
    if pid < 0:
        return False
    if pid == 0:
        return True
    h = _k32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid)
    if not h:
        err = _last_error()
        if err == ERROR_INVALID_PARAMETER:
            return False
        if err == ERROR_ACCESS_DENIED:
            return True
        return pid in _snapshot()
    try:
        code = _u32(0)
        if not _k32.GetExitCodeProcess(h, _ref(code)):
            return pid in _snapshot()
        return code.value == STILL_ACTIVE
    finally:
        _close(h)


# ── CPU ─────────────────────────────────────────────────────────────────────
def cpu_count(logical=True):
    if logical:
        n = None
        try:
            fn = _sig(_k32.GetActiveProcessorCount, _u32, ctypes.c_uint16)
            n = fn(0xFFFF)
        except (AttributeError, OSError):
            n = 0
        return n or os.cpu_count()
    return _physical_cores()


_physical_cache = []


def _physical_cores():
    if _physical_cache:
        return _physical_cache[0]
    n = None
    try:
        fn = _sig(_k32.GetLogicalProcessorInformationEx, _i32, _u32, _vp, _vp)
        size = _u32(0)
        fn(0, None, _ref(size))                        # RelationProcessorCore
        if size.value:
            buf = _buf(size.value)
            if fn(0, buf, _ref(size)):
                raw = buf.raw
                off = 0
                n = 0
                while off + 8 <= size.value:
                    rel, rsize = struct.unpack_from("<II", raw, off)
                    if rsize == 0:
                        break
                    if rel == 0:
                        n += 1
                    off += rsize
                if n == 0:
                    n = None
    except (AttributeError, OSError):
        n = None
    _physical_cache.append(n)
    return n


def _per_cpu_raw():
    ncpu = max(cpu_count() or 1, 1)
    size = 48 * (ncpu + 8)
    buf = _buf(size)
    ret = _u32(0)
    status = _nt.NtQuerySystemInformation(8, buf, size, _ref(ret)) & 0xFFFFFFFF
    if status != 0:
        raise _nt_error("NtQuerySystemInformation(SystemProcessorPerformanceInformation)", status)
    n = ret.value // 48
    raw = buf.raw
    return [struct.unpack_from("<5q", raw, 48 * i) for i in range(n)]


def _times_of(rec):
    idle, kernel, user, dpc, intr = rec
    # the kernel's time includes idle, interrupt and DPC time: split it
    return scputimes(user / _TICKS, max(kernel - idle - dpc - intr, 0) / _TICKS, idle / _TICKS, intr / _TICKS, dpc / _TICKS)


def cpu_times(percpu=False):
    recs = _per_cpu_raw()
    if percpu:
        return [_times_of(r) for r in recs]
    tot = [0, 0, 0, 0, 0]
    for r in recs:
        for i in range(5):
            tot[i] += r[i]
    return _times_of(tot)


def _cpu_tot_time(times):
    return sum(times)


def _cpu_busy_time(times):
    return sum(times) - times.idle


def cpu_stats():
    raise NotImplementedError("psutil: cpu_stats is not implemented on Windows in this build")


def cpu_freq(percpu=False):
    pw = ctypes.WinDLL("powrprof")
    _sig(pw.CallNtPowerInformation, _i32, _i32, _vp, _u32, _vp, _u32)
    n = cpu_count() or 1
    buf = _buf(24 * n)
    st = pw.CallNtPowerInformation(11, None, 0, buf, 24 * n) & 0xFFFFFFFF      # ProcessorInformation
    if st != 0:
        raise NotImplementedError("psutil: cpu_freq: CallNtPowerInformation failed (0x%08X)" % st)
    raw = buf.raw
    out = []
    for i in range(n):
        _num, maxmhz, curmhz, _limit, _mi, _ci = struct.unpack_from("<6I", raw, 24 * i)
        out.append(P.scpufreq(float(curmhz), 0.0, float(maxmhz)))
    if percpu:
        return out
    return P.scpufreq(sum(x.current for x in out) / len(out), 0.0, max(x.max for x in out))


_load = [None, None, 0.0, 0.0, 0.0]
_load_cpu = [None]


def _runnable():
    """How many threads are ready or running: the snapshot's thread states;
    on a system that does not report them (Wine) the CPU time the machine
    spent busy since the last call, times the number of CPUs (the same
    quantity averaged: the mean number of threads on a processor)."""
    ready = 0
    reported = False
    for info in _snapshot().values():
        if info.pid == 0:
            continue
        for t in info.threads():
            if t[4] or t[5]:
                reported = True
            if t[4] in (1, 2, 3):           # ready, running, standby
                ready += 1
    if reported:
        return float(ready)
    t2 = cpu_times()
    t1 = _load_cpu[0]
    _load_cpu[0] = t2
    if t1 is None:
        t1 = scputimes(0.0, 0.0, 0.0, 0.0, 0.0)
    busy = _cpu_busy_time(t2) - _cpu_busy_time(t1)
    total = _cpu_tot_time(t2) - _cpu_tot_time(t1)
    if total <= 0:
        return 0.0
    return busy / total * (cpu_count() or 1)


def getloadavg():
    """psutil's emulation: an exponentially weighted average, over 1, 5 and 15
    minutes, of the number of runnable threads (Windows keeps no load
    average).  Sampled when asked: the first call has no history and answers
    the instantaneous load for all three."""
    now = time.monotonic()
    ready = _runnable()
    if _load[0] is None:
        _load[0] = now
        _load[2] = _load[3] = _load[4] = float(ready)
    else:
        dt = max(now - _load[0], 0.0)
        _load[0] = now
        for i, period in ((2, 60.0), (3, 300.0), (4, 900.0)):
            a = 1.0 - pow(2.718281828459045, -dt / period)
            _load[i] = _load[i] + a * (ready - _load[i])
    return (round(_load[2], 2), round(_load[3], 2), round(_load[4], 2))


# ── memory ──────────────────────────────────────────────────────────────────
def _memstatus():
    buf = _buf(64)
    struct.pack_into("<I", buf, 0, 64)
    if not _k32.GlobalMemoryStatusEx(buf):
        raise _win_error("GlobalMemoryStatusEx")
    # dwLength, dwMemoryLoad, TotalPhys, AvailPhys, TotalPageFile, AvailPageFile, TotalVirtual, AvailVirtual, AvailExtendedVirtual
    _len, load, tphys, aphys, tpage, apage, tvirt, avirt, _ext = struct.unpack_from("<IIQQQQQQQ", buf.raw, 0)
    return load, tphys, aphys, tpage, apage


def virtual_memory():
    load, total, avail, _tp, _ap = _memstatus()
    used = total - avail
    percent = round(P._usage_percent(used, total), 1)
    return svmem(total, avail, percent, used, avail)


def _swap_from_commit():
    """Page-file size and use estimated from the commit limit and charge
    (GlobalMemoryStatusEx): the part of the committed memory that physical
    memory does not hold is in the page file."""
    _load, tphys, aphys, tpage, apage = _memstatus()
    total = max(tpage - tphys, 0)
    used = max(min((tpage - apage) - (tphys - aphys), total), 0)
    if total < (1 << 20):             # a page file under a MiB is no page file
        total = used = 0
    return P.sswap(total, used, total - used, round(P._usage_percent(used, total), 1) if total else 0.0, 0, 0)


def swap_memory():
    """The page files: total and used from SystemPageFileInformation."""
    size = 1 << 12
    while True:
        buf = _buf(size)
        ret = _u32(0)
        st = _nt.NtQuerySystemInformation(18, buf, size, _ref(ret)) & 0xFFFFFFFF
        if st == 0:
            break
        if st in (0xC0000004, 0xC0000023):
            size *= 2
            continue
        if st == 0xC0000003:            # no such information class (Wine): the commit charge tells less
            return _swap_from_commit()
        raise _nt_error("NtQuerySystemInformation(SystemPageFileInformation)", st)
    raw = buf.raw
    page = 4096
    total_pages = used_pages = 0
    off = 0
    while True:
        nxt, tsize, inuse, _peak = struct.unpack_from("<IIII", raw, off)
        total_pages += tsize
        used_pages += inuse
        if nxt == 0:
            break
        off += nxt
    total = total_pages * page
    used = used_pages * page
    return P.sswap(total, used, total - used, round(P._usage_percent(used, total), 1) if total else 0.0, 0, 0)


# ── disks ───────────────────────────────────────────────────────────────────
def disk_usage(path):
    if isinstance(path, bytes):
        path = os.fsdecode(path)
    avail = _u64(0)
    total = _u64(0)
    free = _u64(0)
    path = os.fspath(path)
    ok = _k32.GetDiskFreeSpaceExW(path, _ref(avail), _ref(total), _ref(free))
    if not ok and _last_error() == 267 and os.path.isfile(path):     # ERROR_DIRECTORY: a file's disk is its folder's
        ok = _k32.GetDiskFreeSpaceExW(os.path.dirname(os.path.abspath(path)), _ref(avail), _ref(total), _ref(free))
    if not ok:
        err = _last_error()
        if err in (2, 3):
            raise FileNotFoundError(errno.ENOENT, "No such file or directory", path)
        raise _win_error("GetDiskFreeSpaceExW(%s)" % path, err)
    used = total.value - free.value
    return P.sdiskusage(total.value, used, avail.value, round(P._usage_percent(used, total.value), 1))


_DRIVE_TYPES = {2: "removable", 3: "fixed", 4: "remote", 5: "cdrom", 6: "ramdisk"}


def disk_partitions(all=False):
    old = _k32.SetErrorMode(1)            # SEM_FAILCRITICALERRORS: no "insert a disk" dialog
    try:
        buf = ctypes.create_unicode_buffer(512)
        n = _k32.GetLogicalDriveStringsW(511, buf)
        drives = [d for d in buf[:n].split("\0") if d]
        ret = []
        for drive in drives:
            dtype = _k32.GetDriveTypeW(drive)
            if dtype in (0, 1) and not all:
                continue
            fsname = ctypes.create_unicode_buffer(64)
            flags = _u32(0)
            ok = _k32.GetVolumeInformationW(drive, None, 0, None, None, _ref(flags), fsname, 64)
            if not ok:
                if not all:
                    continue         # no disk in the drive
                fs = ""
                opts = ""
            else:
                fs = fsname.value
                opts = "ro" if (flags.value & 0x00080000) else "rw"
            kind = _DRIVE_TYPES.get(dtype, "")
            if kind:
                opts = opts + "," + kind if opts else kind
            if not all and dtype == 5 and not ok:
                continue
            ret.append(P.sdiskpart(drive, drive, fs, opts))
        return ret
    finally:
        _k32.SetErrorMode(old)


def disk_io_counters(perdisk=False, nowrap=True):
    raise NotImplementedError("psutil: disk_io_counters needs IOCTL_DISK_PERFORMANCE, which is not implemented on Windows in this build")


# ── network ─────────────────────────────────────────────────────────────────
def net_io_counters(pernic=False, nowrap=True):
    ip = _ip_dll()
    pp = _vp(0)
    rc = ip.GetIfTable2(_ref(pp))
    if rc != 0:
        raise OSError(0, "GetIfTable2 failed: Win32 error %d" % rc)
    try:
        count, = struct.unpack("<I", ctypes.string_at(pp.value, 4))
        rows = ctypes.string_at(pp.value + 8, count * 1352)
    finally:
        ip.FreeMibTable(pp)
    ret = {}
    for i in range(count):
        o = i * 1352
        alias = rows[o + 28:o + 28 + 514].decode("utf-16-le", "ignore").split("\0")[0]
        (in_oct, in_ucast, in_nucast, in_disc, in_err) = struct.unpack_from("<5Q", rows, o + 1208)
        (out_oct, out_ucast, out_nucast, out_disc, out_err) = struct.unpack_from("<5Q", rows, o + 1280)
        ret[alias] = P.snetio(out_oct, in_oct, out_ucast + out_nucast, in_ucast + in_nucast, in_err, out_err, in_disc, out_disc)
    if pernic:
        return ret
    tot = [0] * 8
    for v in ret.values():
        for i in range(8):
            tot[i] += v[i]
    return P.snetio(*tot)


def _adapters():
    """[(friendly_name, ifindex, oper_status, mtu, speed_bps, mac_bytes, [(family, address, prefix_len)])]"""
    ip = _ip_dll()
    size = _u32(1 << 15)
    flags = 0x0002 | 0x0004 | 0x0008                                 # SKIP_ANYCAST | SKIP_MULTICAST | SKIP_DNS_SERVER
    for _ in range(4):
        buf = _buf(size.value)
        rc = ip.GetAdaptersAddresses(0, flags, None, buf, _ref(size))
        if rc == 0:
            break
        if rc == ERROR_ACCESS_DENIED or rc == ERROR_INSUFFICIENT_BUFFER or rc == ERROR_NOT_ENOUGH_MEMORY:
            continue
        if rc == 232 or rc == 11:       # ERROR_NO_DATA
            return []
        raise OSError(0, "GetAdaptersAddresses failed: Win32 error %d" % rc)
    else:
        raise OSError(0, "GetAdaptersAddresses: buffer kept growing")
    base = ctypes.addressof(buf)
    mem = ctypes.string_at(base, size.value)
    out = []

    def ptr_off(p):
        return p - base

    off = 0
    while True:
        ifindex, = struct.unpack_from("<I", mem, off + 4)
        nxt, = struct.unpack_from("<Q", mem, off + 8)
        first_uni, = struct.unpack_from("<Q", mem, off + 24)
        fname_p, = struct.unpack_from("<Q", mem, off + 72)
        mac = mem[off + 80:off + 80 + struct.unpack_from("<I", mem, off + 88)[0]]
        mtu, iftype, oper = struct.unpack_from("<III", mem, off + 96)
        tx_speed, = struct.unpack_from("<Q", mem, off + 184)
        name = ctypes.wstring_at(fname_p) if fname_p else ""
        addrs = []
        up = first_uni
        while up:
            uo = ptr_off(up)
            sa_p, sa_len = struct.unpack_from("<Qi", mem, uo + 16)
            prefix = mem[uo + 56]
            nxt_u, = struct.unpack_from("<Q", mem, uo + 8)
            so = ptr_off(sa_p)
            fam, = struct.unpack_from("<H", mem, so)
            if fam == 2:
                addrs.append((socket.AF_INET, socket.inet_ntoa(mem[so + 4:so + 8]), prefix))
            elif fam == 23:
                scope, = struct.unpack_from("<I", mem, so + 24)
                addrs.append((socket.AF_INET6, socket.inet_ntop(socket.AF_INET6, mem[so + 8:so + 24]), prefix))
            up = nxt_u
        out.append((name, ifindex, oper, mtu, tx_speed, mac, addrs, iftype))
        if not nxt:
            break
        off = ptr_off(nxt)
    return out


def _prefix_to_netmask(family, prefix):
    if family == socket.AF_INET:
        bits = (0xFFFFFFFF << (32 - prefix)) & 0xFFFFFFFF if prefix else 0
        return socket.inet_ntoa(struct.pack(">I", bits))
    bits = ((1 << 128) - 1) ^ ((1 << (128 - prefix)) - 1) if prefix else 0
    return socket.inet_ntop(socket.AF_INET6, bits.to_bytes(16, "big"))


def net_if_addrs():
    ret = {}
    for name, _idx, _oper, _mtu, _spd, mac, addrs, _t in _adapters():
        lst = ret.setdefault(name, [])
        if mac:
            lst.append(P.snicaddr(P.AF_LINK, "-".join("%02X" % b for b in mac), None, None, None))
        for fam, address, prefix in addrs:
            lst.append(P.snicaddr(fam, address, _prefix_to_netmask(fam, prefix), None, None))
    return ret


def net_if_stats():
    ret = {}
    for name, _idx, oper, mtu, spd, _mac, _addrs, _t in _adapters():
        speed = 0 if spd in (0, 0xFFFFFFFFFFFFFFFF) else int(spd // 1000000)
        ret[name] = P.snicstats(oper == 1, P.NIC_DUPLEX_UNKNOWN, speed, mtu, "")
    return ret


_TCP_STATE = {1: "CLOSE", 2: "LISTEN", 3: "SYN_SENT", 4: "SYN_RECV", 5: "ESTABLISHED", 6: "FIN_WAIT1", 7: "FIN_WAIT2",
              8: "CLOSE_WAIT", 9: "CLOSING", 10: "LAST_ACK", 11: "TIME_WAIT", 12: "CLOSE"}


def _table(fn, family, cls):
    ip = _ip_dll()
    size = _u32(1 << 14)
    for _ in range(8):
        buf = _buf(size.value)
        rc = fn(buf, _ref(size), 0, family, cls, 0)
        if rc == 0:
            return buf.raw
        if rc == ERROR_INSUFFICIENT_BUFFER:
            size = _u32(size.value * 2 if size.value < 1 << 20 else size.value)
            continue
        raise OSError(0, "GetExtended*Table failed: Win32 error %d" % rc)
    return b"\0\0\0\0"


def _port(v):
    return ((v & 0xFF) << 8) | ((v >> 8) & 0xFF)


def _connections(kind, only_pid=None):
    if kind not in P._CONN_KINDS:
        raise ValueError("invalid %r kind argument; choose between %s" % (kind, ", ".join(repr(x) for x in P._CONN_KINDS)))
    families, types = P._CONN_KINDS[kind]
    ip = _ip_dll()
    res = []

    def addr_of(a, port):
        return P.addr(a, port)

    if socket.SOCK_STREAM in types:
        if socket.AF_INET in families:
            raw = _table(ip.GetExtendedTcpTable, 2, 5)
            n, = struct.unpack_from("<I", raw, 0)
            for i in range(n):
                state, la, lp, ra, rp, pid = struct.unpack_from("<IIIIII", raw, 4 + 24 * i)
                if only_pid is not None and pid != only_pid:
                    continue
                laddr = addr_of(socket.inet_ntoa(struct.pack("<I", la)), _port(lp))
                raddr = addr_of(socket.inet_ntoa(struct.pack("<I", ra)), _port(rp)) if state != 2 and (ra or rp) else ()
                res.append((-1, socket.AF_INET, socket.SOCK_STREAM, laddr, raddr, _TCP_STATE.get(state, "NONE"), pid))
        if socket.AF_INET6 in families:
            raw = _table(ip.GetExtendedTcpTable, 23, 5)
            n, = struct.unpack_from("<I", raw, 0)
            for i in range(n):
                o = 4 + 56 * i
                la = raw[o:o + 16]
                lp = struct.unpack_from("<I", raw, o + 20)[0]
                ra = raw[o + 24:o + 40]
                rp = struct.unpack_from("<I", raw, o + 44)[0]
                state, pid = struct.unpack_from("<II", raw, o + 48)
                if only_pid is not None and pid != only_pid:
                    continue
                laddr = addr_of(socket.inet_ntop(socket.AF_INET6, la), _port(lp))
                raddr = addr_of(socket.inet_ntop(socket.AF_INET6, ra), _port(rp)) if state != 2 and (any(ra) or rp) else ()
                res.append((-1, socket.AF_INET6, socket.SOCK_STREAM, laddr, raddr, _TCP_STATE.get(state, "NONE"), pid))
    if socket.SOCK_DGRAM in types:
        if socket.AF_INET in families:
            raw = _table(ip.GetExtendedUdpTable, 2, 1)
            n, = struct.unpack_from("<I", raw, 0)
            for i in range(n):
                la, lp, pid = struct.unpack_from("<III", raw, 4 + 12 * i)
                if only_pid is not None and pid != only_pid:
                    continue
                res.append((-1, socket.AF_INET, socket.SOCK_DGRAM, addr_of(socket.inet_ntoa(struct.pack("<I", la)), _port(lp)), (), "NONE", pid))
        if socket.AF_INET6 in families:
            raw = _table(ip.GetExtendedUdpTable, 23, 1)
            n, = struct.unpack_from("<I", raw, 0)
            for i in range(n):
                o = 4 + 28 * i
                la = raw[o:o + 16]
                lp = struct.unpack_from("<I", raw, o + 20)[0]
                pid = struct.unpack_from("<I", raw, o + 24)[0]
                if only_pid is not None and pid != only_pid:
                    continue
                res.append((-1, socket.AF_INET6, socket.SOCK_DGRAM, addr_of(socket.inet_ntop(socket.AF_INET6, la), _port(lp)), (), "NONE", pid))
    return res


def net_connections(kind="inet"):
    return [P.sconn(*c) for c in _connections(kind)]


# ── misc system ─────────────────────────────────────────────────────────────
_boot = []


def boot_time():
    # the tick count is the time since boot, sleep included
    return time.time() - _k32.GetTickCount64() / 1000.0


def uptime():
    return _k32.GetTickCount64() / 1000.0


def sensors_temperatures(fahrenheit=False):
    raise NotImplementedError("psutil: sensors_temperatures is not available on Windows")


def sensors_fans():
    raise NotImplementedError("psutil: sensors_fans is not available on Windows")


def sensors_battery():
    buf = _buf(12)
    if not _k32.GetSystemPowerStatus(buf):
        raise _win_error("GetSystemPowerStatus")
    ac, flag, pct, _sys, life, _full = struct.unpack_from("<BBBBII", buf.raw, 0)
    if flag == 128 or flag == 255 and pct == 255:        # no system battery / status unknown
        return None
    plugged = ac == 1
    if pct > 100:
        return None
    if plugged:
        secs = P.POWER_TIME_UNLIMITED
    elif life == 0xFFFFFFFF:
        secs = P.POWER_TIME_UNKNOWN
    else:
        secs = life
    return P.sbattery(pct, secs, plugged)


def users():
    """Logged-on sessions (wtsapi32): name, session station, host None, started, pid None."""
    wts = ctypes.WinDLL("wtsapi32", use_last_error=True)
    _sig(wts.WTSEnumerateSessionsW, _i32, _vp, _u32, _u32, _vp, _vp)
    _sig(wts.WTSQuerySessionInformationW, _i32, _vp, _u32, _i32, _vp, _vp)
    _sig(wts.WTSFreeMemory, None, _vp)
    pinfo = _vp(0)
    count = _u32(0)
    if not wts.WTSEnumerateSessionsW(None, 0, 1, _ref(pinfo), _ref(count)):
        raise NotImplementedError("psutil: users: WTSEnumerateSessionsW failed (Win32 error %d)" % _last_error())
    ret = []
    try:
        raw = ctypes.string_at(pinfo.value, 24 * count.value)
        for i in range(count.value):
            sid, station_p, state = struct.unpack_from("<IxxxxQI", raw, 24 * i)
            if state not in (0, 1):             # active, connected
                continue
            pbuf = _vp(0)
            nbytes = _u32(0)
            if not wts.WTSQuerySessionInformationW(None, sid, 5, _ref(pbuf), _ref(nbytes)):     # WTSUserName
                continue
            try:
                name = ctypes.wstring_at(pbuf.value)
            finally:
                wts.WTSFreeMemory(pbuf)
            if not name:
                continue
            station = ctypes.wstring_at(station_p) if station_p else ""
            ret.append(P.suser(name, station or None, None, boot_time(), None))
    finally:
        wts.WTSFreeMemory(pinfo)
    return ret


# ── Process ─────────────────────────────────────────────────────────────────
def _split_cmdline(s):
    """The arguments of a command line, by Windows' own CommandLineToArgvW
    (shell32), as psutil does it; _split_cmdline_py is the same rules in
    Python, for a system without it."""
    if not s.strip():
        return []
    try:
        sh = ctypes.WinDLL("shell32", use_last_error=True)
        _sig(sh.CommandLineToArgvW, _vp, _wch, _vp)
        _sig(_k32.LocalFree, _vp, _vp)
        argc = _i32(0)
        arr = sh.CommandLineToArgvW(s, _ref(argc))
        if not arr:
            return _split_cmdline_py(s)
        try:
            ptrs = ctypes.string_at(arr, 8 * argc.value)
            return [ctypes.wstring_at(struct.unpack_from("<Q", ptrs, 8 * i)[0]) for i in range(argc.value)]
        finally:
            _k32.LocalFree(arr)
    except (OSError, AttributeError):
        return _split_cmdline_py(s)


def _split_cmdline_py(s):
    """CommandLineToArgvW's rules (the program name is read without escapes);
    a `""` inside quotes (its odd rule) is not modelled."""
    args = []
    i = 0
    n = len(s)
    # the program name: up to the first space outside quotes
    while i < n and s[i] in " \t":
        i += 1
    if i >= n:
        return []
    if s[i] == '"':
        j = s.find('"', i + 1)
        if j < 0:
            j = n
        args.append(s[i + 1:j])
        i = j + 1
    else:
        j = i
        while j < n and s[j] not in " \t":
            j += 1
        args.append(s[i:j])
        i = j
    while True:
        while i < n and s[i] in " \t":
            i += 1
        if i >= n:
            break
        cur = []
        inq = False
        while i < n:
            c = s[i]
            if c == "\\":
                k = i
                while k < n and s[k] == "\\":
                    k += 1
                nb = k - i
                if k < n and s[k] == '"':
                    cur.append("\\" * (nb // 2))
                    if nb % 2:
                        cur.append('"')
                        i = k + 1
                    else:
                        i = k
                else:
                    cur.append("\\" * nb)
                    i = k
                continue
            if c == '"':
                if inq and i + 1 < n and s[i + 1] == '"':
                    cur.append('"')
                    i += 2
                    continue
                inq = not inq
                i += 1
                continue
            if c in " \t" and not inq:
                break
            cur.append(c)
            i += 1
        args.append("".join(cur))
    return args


def _read_mem(h, address, size):
    buf = _buf(size)
    got = _sz(0)
    if not _k32.ReadProcessMemory(h, address, buf, size, _ref(got)):
        raise _win_error("ReadProcessMemory", _last_error())
    return buf.raw[:got.value]


def _is_wow64(h):
    flag = _i32(0)
    if _k32.IsWow64Process(h, _ref(flag)):
        return bool(flag.value)
    return False


def _peb_params(pid):
    """(handle, address of the RTL_USER_PROCESS_PARAMETERS) of an x64 process."""
    h = _open(pid, PROCESS_QUERY_INFORMATION | PROCESS_VM_READ)
    try:
        if _is_wow64(h):
            raise NotImplementedError("psutil: this information of a 32-bit (WOW64) process is not implemented")
        pbi = _buf(48)
        ret = _u32(0)
        st = _nt.NtQueryInformationProcess(h, 0, pbi, 48, _ref(ret))
        if st & 0xFFFFFFFF:
            raise _nt_error("NtQueryInformationProcess(ProcessBasicInformation)", st)
        peb, = struct.unpack_from("<Q", pbi.raw, 8)
        params, = struct.unpack_from("<Q", _read_mem(h, peb + 0x20, 8), 0)
        return h, params
    except BaseException:
        _close(h)
        raise


def _read_ustr(h, address):
    ln, _mx, ptr = struct.unpack("<HHxxxxQ", _read_mem(h, address, 16))
    if not ln or not ptr:
        return ""
    return _read_mem(h, ptr, ln).decode("utf-16-le", "replace")


def _cmdline_string(pid):
    h = _open(pid, PROCESS_QUERY_LIMITED_INFORMATION)
    try:
        # ProcessCommandLineInformation (60): any process, 64- or 32-bit, Windows 8.1+
        size = 4096
        for _ in range(6):
            buf = _buf(size)
            ret = _u32(0)
            st = _nt.NtQueryInformationProcess(h, 60, buf, size, _ref(ret)) & 0xFFFFFFFF
            if st == 0:
                ln, _mx, ptr = struct.unpack_from("<HHxxxxQ", buf.raw, 0)
                if not ln:
                    return ""
                start = ptr - ctypes.addressof(buf)
                return buf.raw[start:start + ln].decode("utf-16-le", "replace")
            if st in (0xC0000004, 0xC0000023, 0x80000005):
                size = max(ret.value + 16, size * 2)
                continue
            break
    finally:
        _close(h)
    # fall back to the PEB (needs more access, x64 targets only)
    h, params = _peb_params(pid)
    try:
        return _read_ustr(h, params + 0x70)
    finally:
        _close(h)


def _exe_path(pid):
    h = _open(pid, PROCESS_QUERY_LIMITED_INFORMATION)
    try:
        size = 32768
        buf = ctypes.create_unicode_buffer(size)
        n = _u32(size)
        if not _k32.QueryFullProcessImageNameW(h, 0, buf, _ref(n)):
            raise _win_error("QueryFullProcessImageNameW(%d)" % pid)
        return buf.value
    finally:
        _close(h)


def _username_of(pid):
    adv = _adv_dll()
    h = _open(pid, PROCESS_QUERY_LIMITED_INFORMATION)
    try:
        tok = _vp(0)
        if not adv.OpenProcessToken(h, 8, _ref(tok)):          # TOKEN_QUERY
            raise _win_error("OpenProcessToken(%d)" % pid)
        try:
            need = _u32(0)
            adv.GetTokenInformation(tok, 1, None, 0, _ref(need))       # TokenUser
            buf = _buf(max(need.value, 64))
            if not adv.GetTokenInformation(tok, 1, buf, len(buf), _ref(need)):
                raise _win_error("GetTokenInformation(%d)" % pid)
            sid, = struct.unpack_from("<Q", buf.raw, 0)
            nlen = _u32(256)
            dlen = _u32(256)
            name = ctypes.create_unicode_buffer(256)
            dom = ctypes.create_unicode_buffer(256)
            use = _u32(0)
            if not adv.LookupAccountSidW(None, sid, name, _ref(nlen), dom, _ref(dlen), _ref(use)):
                raise _win_error("LookupAccountSidW")
            return "%s\\%s" % (dom.value, name.value) if dom.value else name.value
        finally:
            _close(tok)
    finally:
        _close(h)


def _suspended(info):
    """Whether every thread is suspended.  Windows reports each thread's state
    (Waiting) and wait reason (Suspended) in the snapshot; a system that does
    not report them (all zero: Wine) is asked thread by thread through
    SuspendThread's previous count, which is undone at once."""
    th = info.threads()
    if not th:
        return False
    if not any(t[4] or t[5] for t in th):
        return _suspended_by_probe(info.pid, th)
    for t in th:
        if not (t[4] == 5 and t[5] == 5):            # Waiting, Suspended
            return False
    return True


def _suspended_by_probe(pid, th):
    if pid == os.getpid():
        return False                  # a thread of ours cannot be suspended to look
    _sig(_k32.OpenThread, _vp, _u32, _i32, _u32)
    _sig(_k32.SuspendThread, _u32, _vp)
    _sig(_k32.ResumeThread, _u32, _vp)
    for t in th:
        h = _k32.OpenThread(0x0002, 0, t[0])                  # THREAD_SUSPEND_RESUME
        if not h:
            return False
        try:
            prev = _k32.SuspendThread(h)
            if prev == 0xFFFFFFFF:
                return False
            _k32.ResumeThread(h)
            if prev == 0:
                return False
        finally:
            _close(h)
    return True


class _WinProcess:
    """Process' Windows methods: install() copies them onto psutil.Process."""

    def _info_cached(self):
        return self._cached("info", lambda: _info(self._pid))

    @_wrap_exceptions
    def name(self):
        if self._pid == 0:
            self._name = "System Idle Process"          # (Wine's snapshot has no such entry)
            return self._name
        n = self._info_cached().name
        self._name = n
        return n

    @_wrap_exceptions
    def exe(self):
        if self._pid in (0, 4):
            return ""
        try:
            path = _exe_path(self._pid)
        except ProcessLookupError:
            raise
        self._exe = path
        return path

    @_wrap_exceptions
    def cmdline(self):
        if self._pid in (0, 4):
            return []
        return _split_cmdline(_cmdline_string(self._pid))

    @_wrap_exceptions
    def environ(self):
        h, params = _peb_params(self._pid)
        try:
            env_ptr, = struct.unpack("<Q", _read_mem(h, params + 0x80, 8))
            env_size, = struct.unpack("<Q", _read_mem(h, params + 0x3F0, 8))
            if not env_ptr or not env_size:
                raise NotImplementedError("psutil: environ: the environment block's size is not known")
            data = _read_mem(h, env_ptr, env_size).decode("utf-16-le", "replace")
        finally:
            _close(h)
        out = {}
        for entry in data.split("\0"):
            if not entry:
                break
            k, sep, v = entry.partition("=")
            if k == "" and sep:
                # "=C:=C:\\dir": a drive's current directory, the name starts with "="
                k2, _, v2 = v.partition("=")
                out["=" + k2] = v2
            elif sep:
                out[k] = v
        return out

    @_wrap_exceptions
    def cwd(self):
        h, params = _peb_params(self._pid)
        try:
            path = _read_ustr(h, params + 0x38)
            if len(path) > 3 and path.endswith("\\"):
                path = path[:-1]
            return path
        finally:
            _close(h)

    def _raw_create_time(self):
        if self._pid in (0, 4):
            return boot_time()
        try:
            info = _info(self._pid)
        except ProcessLookupError:
            raise P.NoSuchProcess(self._pid, self._name)
        return _unix_time(info.create)

    @_wrap_exceptions
    def status(self):
        info = self._info_cached()
        if self._pid != 0 and _suspended(info):
            return P.STATUS_STOPPED
        return P.STATUS_RUNNING

    @_wrap_exceptions
    def ppid(self):
        if self._pid == 0:
            self._ppid = 0
            return 0
        self._ppid = self._info_cached().ppid
        return self._ppid

    def children(self, recursive=False):
        snap = _snapshot()
        by_parent = collections.defaultdict(list)
        for pid, info in snap.items():
            if pid != info.ppid:
                by_parent[info.ppid].append(pid)
        mine = self.create_time()
        ret = []
        seen = set()
        stack = [self._pid]
        while stack:
            pid = stack.pop()
            if pid in seen:
                continue
            seen.add(pid)
            for cpid in by_parent.get(pid, []):
                try:
                    child = P.Process(cpid)
                    # a child is created after its parent (an orphan's ppid can be reused)
                    if child.create_time() >= mine:
                        ret.append(child)
                        if recursive:
                            stack.append(cpid)
                except (P.NoSuchProcess, P.ZombieProcess):
                    pass
            if not recursive:
                break
        return ret

    @_wrap_exceptions
    def username(self):
        if self._pid in (0, 4):
            return "NT AUTHORITY\\SYSTEM"
        return _username_of(self._pid)

    @_wrap_exceptions
    def nice(self, value=None):
        if value is None:
            return _wp.get_priority(self._pid)
        if self._pid == 0:
            raise P.AccessDenied(self._pid, self._name)
        _wp.set_priority(self._pid, value)

    @_wrap_exceptions
    def cpu_times(self):
        info = self._info_cached()
        return pcputimes(info.user_100ns / _TICKS, info.kernel_100ns / _TICKS, 0.0, 0.0)

    @_wrap_exceptions
    def cpu_affinity(self, cpus=None):
        if cpus is None:
            h = _open(self._pid, PROCESS_QUERY_LIMITED_INFORMATION)
            try:
                proc_mask = _sz(0)
                sys_mask = _sz(0)
                if not _k32.GetProcessAffinityMask(h, _ref(proc_mask), _ref(sys_mask)):
                    raise _win_error("GetProcessAffinityMask(%d)" % self._pid)
                return [i for i in range(64) if proc_mask.value >> i & 1]
            finally:
                _close(h)
        allowed = list(range(cpu_count() or 1))
        if not cpus:
            cpus = allowed
        mask = 0
        for c in cpus:
            if c not in allowed:
                raise ValueError("invalid CPU number %r; choose between %s" % (c, allowed))
            mask |= 1 << c
        h = _open(self._pid, PROCESS_SET_INFORMATION | PROCESS_QUERY_LIMITED_INFORMATION)
        try:
            if not _k32.SetProcessAffinityMask(h, mask):
                raise _win_error("SetProcessAffinityMask(%d)" % self._pid)
        finally:
            _close(h)

    @_wrap_exceptions
    def memory_info(self):
        t = self._info_cached().mem
        # (page faults, peak ws, ws, peak paged, paged, peak nonpaged, nonpaged, pagefile, peak pagefile, private)
        return pmem(t[2], t[7], *t)

    @_wrap_exceptions
    def memory_full_info(self):
        base = self.memory_info()
        return pfullmem(*(tuple(base) + (self._uss(),)))

    def _uss(self):
        ps = _psapi_dll()
        fn = ps.K32QueryWorkingSet if hasattr(ps, "K32QueryWorkingSet") else ps.QueryWorkingSet
        h = _open(self._pid, PROCESS_QUERY_INFORMATION | PROCESS_VM_READ)
        try:
            size = 1 << 16
            for _ in range(12):
                buf = _buf(size)
                if fn(h, buf, size):
                    raw = buf.raw
                    n, = struct.unpack_from("<Q", raw, 0)
                    private = 0
                    for i in range(n):
                        flags, = struct.unpack_from("<Q", raw, 8 + 8 * i)
                        if (flags >> 5) & 7 <= 1:           # ShareCount
                            private += 1
                    return private * 4096
                n, = struct.unpack_from("<Q", buf.raw, 0)
                size = max(size * 2, 8 + 8 * (n + 256))
            raise NotImplementedError("psutil: memory_full_info: QueryWorkingSet is not available here (Win32 error %d)" % _last_error())
        finally:
            _close(h)

    @_wrap_exceptions
    def num_threads(self):
        return self._info_cached().num_threads

    @_wrap_exceptions
    def threads(self):
        return [pthread(t[0], t[1] / _TICKS, t[2] / _TICKS) for t in self._info_cached().threads()]

    @_wrap_exceptions
    def num_handles(self):
        return self._info_cached().handles

    @_wrap_exceptions
    def num_ctx_switches(self):
        return pctxsw(sum(t[3] for t in self._info_cached().threads()), 0)

    @_wrap_exceptions
    def io_counters(self):
        i = self._info_cached().io
        return pio(i[0], i[1], i[3], i[4], i[2], i[5])

    def net_connections(self, kind="inet"):
        if not pid_exists(self._pid):
            raise P.NoSuchProcess(self._pid, self._name)
        return [P.pconn(*c[:6]) for c in _connections(kind, only_pid=self._pid)]

    connections = net_connections

    def open_files(self):
        raise NotImplementedError("psutil: Process.open_files is not implemented on Windows in this build")

    def memory_maps(self, grouped=True):
        raise NotImplementedError("psutil: Process.memory_maps is not implemented on Windows in this build")

    def uids(self):
        raise NotImplementedError("psutil: uids is a POSIX concept: not available on Windows")

    def gids(self):
        raise NotImplementedError("psutil: gids is a POSIX concept: not available on Windows")

    def terminal(self):
        raise NotImplementedError("psutil: terminal is a POSIX concept: not available on Windows")

    def num_fds(self):
        raise NotImplementedError("psutil: num_fds is a POSIX concept: use num_handles on Windows")

    def rlimit(self, resource_, limits=None):
        raise NotImplementedError("psutil: rlimit is a POSIX concept: not available on Windows")

    def cpu_num(self):
        raise NotImplementedError("psutil: Process.cpu_num is not available on Windows")

    # -- lifecycle ---------------------------------------------------------
    def send_signal(self, sig):
        if self._pid == 0:
            raise ValueError("preventing sending signal to process with PID 0 as it would affect every process in the process group of the calling process (os.getpid()) instead of PID 0")
        self._raise_if_pid_reused()
        import signal
        if sig == signal.SIGTERM:
            try:
                _wp.terminate(self._pid, 15)
            except ProcessLookupError:
                self._gone = True
                raise P.NoSuchProcess(self._pid, self._name)
            except PermissionError:
                raise P.AccessDenied(self._pid, self._name)
        elif sig in (signal.CTRL_C_EVENT, signal.CTRL_BREAK_EVENT):
            os.kill(self._pid, sig)
        else:
            raise ValueError("only SIGTERM, CTRL_C_EVENT and CTRL_BREAK_EVENT signals are supported on Windows")

    @_wrap_exceptions
    def suspend(self):
        self._raise_if_pid_reused()
        _wp.suspend(self._pid)

    @_wrap_exceptions
    def resume(self):
        self._raise_if_pid_reused()
        _wp.resume(self._pid)

    def terminate(self):
        self.send_signal(15)

    def kill(self):
        self.send_signal(15)

    def wait(self, timeout=None):
        if timeout is not None and not timeout >= 0:
            raise ValueError("timeout must be a positive integer")
        if self._pid == 0:
            raise P.AccessDenied(self._pid, self._name)
        ms = INFINITE if timeout is None else min(int(timeout * 1000), 0xFFFFFFFE)
        h = _k32.OpenProcess(SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION, 0, self._pid)
        if not h:
            err = _last_error()
            if err == ERROR_INVALID_PARAMETER:
                return None                      # it is gone (and not ours to learn the status of)
            if err == ERROR_ACCESS_DENIED:
                # not ours to watch: poll as psutil does
                deadline = None if timeout is None else time.monotonic() + timeout
                while pid_exists(self._pid):
                    if deadline is not None and time.monotonic() >= deadline:
                        raise P.TimeoutExpired(timeout, self._pid, self._name)
                    time.sleep(0.02)
                return None
            raise _win_error("OpenProcess(%d)" % self._pid, err)
        try:
            r = _k32.WaitForSingleObject(h, ms)
            if r == WAIT_TIMEOUT:
                raise P.TimeoutExpired(timeout, self._pid, self._name)
            code = _u32(0)
            if not _k32.GetExitCodeProcess(h, _ref(code)):
                return None
            if code.value == STILL_ACTIVE:
                return None
            return code.value
        finally:
            _close(h)


def _copy_attrs():
    return [n for n in dir(_WinProcess) if not n.startswith("__")]


def install(psmod):
    """Replace psutil's Linux-only pieces by this module's."""
    global P
    P = psmod
    for name in ("ABOVE_NORMAL_PRIORITY_CLASS", "BELOW_NORMAL_PRIORITY_CLASS", "HIGH_PRIORITY_CLASS", "IDLE_PRIORITY_CLASS",
                 "NORMAL_PRIORITY_CLASS", "REALTIME_PRIORITY_CLASS"):
        setattr(psmod, name, globals()[name])
    for name in ("scputimes", "svmem", "pmem", "pfullmem", "pcputimes", "pio", "pctxsw", "pthread", "scpustats"):
        setattr(psmod, name, globals()[name])
    for name in ("pids", "pid_exists", "cpu_count", "cpu_times", "_cpu_tot_time", "_cpu_busy_time", "cpu_stats", "cpu_freq", "getloadavg",
                 "virtual_memory", "swap_memory", "disk_usage", "disk_partitions", "disk_io_counters", "net_io_counters",
                 "net_if_addrs", "net_if_stats", "net_connections", "_connections", "boot_time", "sensors_temperatures",
                 "sensors_fans", "sensors_battery", "users"):
        setattr(psmod, name, globals()[name])
    # the generic Process methods that do not apply keep their names but say so
    for name in _copy_attrs():
        fn = _WinProcess.__dict__.get(name)
        if fn is None:
            continue
        setattr(psmod.Process, name, fn)
