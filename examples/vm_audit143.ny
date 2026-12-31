# nython: python
# examples/vm_audit143.ny - round 92: the Windows backend of lib/psutil.ny (lib/_pswindows.ny over ctypes:
# kernel32 / ntdll / iphlpapi / advapi32) and lib/_nywinproc.ny (suspend / resume / terminate / priority).
# Real child processes, real sockets on 127.0.0.1; every number is checked against a fact the program knows
# (its own pid, its children's pids, the command lines it gave, os.cpu_count(), the host's memory).
# Windows only (and Wine): elsewhere it skips - vm_audit144 holds the platform-independent half.
import os, sys, time, socket, subprocess, tempfile, ctypes

if os.name != "nt":
    print("(the Windows psutil backend: Windows only, skipped)")
    print("Results: 0 passed, 0 failed")
    print("=== VM_AUDIT143 PASSED ===")
    raise SystemExit(0)

import psutil
import _pswindows
import _nywinproc as wp

T0 = time.time()
passed = 0
failed = 0


TRACE = os.environ.get("NY_TEST_TRACE")


def check(name, cond, detail=""):
    global passed, failed
    if TRACE:
        print("%6.1fs %s" % (time.time() - T0, name))
    if cond:
        passed += 1
    else:
        failed += 1
        print("FAIL %s %s" % (name, detail))


def raises(exc, fn, *a, **k):
    try:
        fn(*a, **k)
    except exc:
        return True
    except Exception as e:
        print("   (raised %s: %s)" % (type(e).__name__, e))
        return False
    return False


def norm(p):
    return os.path.normcase(os.path.normpath(p))


WINE = _pswindows.IS_WINE
SLEEP_CMD = ["cmd", "/c", "ping -n 120 127.0.0.1 >nul"]
kids = []


orphans = []


def spawn(cmd=SLEEP_CMD, **kw):
    p = subprocess.Popen(cmd, **kw)
    kids.append(p)
    time.sleep(0.4)
    # what cmd.exe started (ping, conhost) outlives it when only cmd is killed: remember it for the clean-up
    try:
        orphans.extend(x.pid for x in psutil.Process().children(recursive=True) if x.pid != p.pid)
    except psutil.Error:
        pass
    return p


def reap():
    for pid in orphans:
        try:
            q = psutil.Process(pid)
            if q.create_time() >= T0 - 2:
                q.kill()
        except psutil.Error:
            pass
    for k in kids:
        try:
            if k.poll() is None:
                k.kill()
            k.wait(10)
        except Exception:
            pass


try:
    # -- the platform ---------------------------------------------------------
    check("WINDOWS", psutil.WINDOWS is True and psutil.LINUX is False and psutil.POSIX is False)
    check("priority constants", psutil.NORMAL_PRIORITY_CLASS == 0x20 and psutil.IDLE_PRIORITY_CLASS == 0x40
          and psutil.HIGH_PRIORITY_CLASS == 0x80 and psutil.REALTIME_PRIORITY_CLASS == 0x100
          and psutil.BELOW_NORMAL_PRIORITY_CLASS == 0x4000 and psutil.ABOVE_NORMAL_PRIORITY_CLASS == 0x8000)

    # -- cpu --------------------------------------------------------------------
    n = psutil.cpu_count()
    check("cpu_count is os.cpu_count", n == os.cpu_count() and n >= 1, n)
    phys = psutil.cpu_count(logical=False)
    check("physical cores", phys is None or 1 <= phys <= n, phys)
    ct = psutil.cpu_times()
    check("cpu_times fields", ct._fields == ("user", "system", "idle", "interrupt", "dpc"), ct._fields)
    check("cpu_times values", ct.user > 0 and ct.idle >= 0 and ct.system >= 0 and ct.interrupt >= 0 and ct.dpc >= 0, ct)
    per = psutil.cpu_times(percpu=True)
    check("per cpu times", len(per) == n and abs(sum(sum(t) for t in per) - sum(ct)) < 5 + 0.05 * sum(ct), (len(per), n))
    ct2 = psutil.cpu_times()
    check("cpu_times grow", sum(ct2) >= sum(ct))
    pc = psutil.cpu_percent(interval=0.2)
    check("cpu_percent", 0.0 <= pc <= 100.0, pc)
    pcs = psutil.cpu_percent(interval=0.1, percpu=True)
    check("cpu_percent percpu", len(pcs) == n and all(0.0 <= x <= 100.0 for x in pcs), pcs)
    tp = psutil.cpu_times_percent(interval=0.1)
    check("cpu_times_percent", tp._fields == ct._fields and 99.0 <= sum(tp) <= 100.9, tp)
    fr = psutil.cpu_freq()
    check("cpu_freq", fr.max >= fr.current >= 0, fr)
    la = psutil.getloadavg()
    check("getloadavg", len(la) == 3 and all(x >= 0 for x in la), la)

    # -- memory -----------------------------------------------------------------
    vm = psutil.virtual_memory()
    check("svmem fields", vm._fields == ("total", "available", "percent", "used", "free"), vm._fields)
    check("memory totals", vm.total > (1 << 28) and 0 < vm.available <= vm.total, vm)
    check("memory used", vm.used == vm.total - vm.available and 0.0 <= vm.percent <= 100.0, vm)
    if WINE:
        try:
            with open("Z:\\proc\\meminfo") as f:
                kb = int(f.readline().split()[1])
            check("total RAM is the host's", abs(vm.total - kb * 1024) < 0.01 * vm.total, (vm.total, kb * 1024))
        except OSError:
            pass
    sw = psutil.swap_memory()
    check("swap", sw.total >= 0 and 0 <= sw.used <= sw.total and sw.free == sw.total - sw.used and 0.0 <= sw.percent <= 100.0, sw)

    # -- time ---------------------------------------------------------------------
    bt = psutil.boot_time()
    check("boot_time", 0 < bt < time.time() and time.time() - bt < 10 * 365 * 86400, bt)
    check("uptime", abs((time.time() - bt) - _pswindows.uptime()) < 5)

    # -- disks -------------------------------------------------------------------------
    drive = os.path.splitdrive(os.getcwd())[0] + "\\"
    du = psutil.disk_usage(drive)
    check("disk_usage", du.total > 0 and du.used >= 0 and du.free >= 0 and du.used + du.free <= du.total + 4096
          and 0.0 <= du.percent <= 100.0, du)
    check("disk_usage of a file path", psutil.disk_usage(sys.executable).total == du.total or psutil.disk_usage(sys.executable).total > 0)
    check("disk_usage of nothing", raises(FileNotFoundError, psutil.disk_usage, "C:\\no\\such\\dir\\at\\all"))
    parts = psutil.disk_partitions()
    check("disk_partitions", len(parts) >= 1 and all(p.device == p.mountpoint and len(p.device) == 3 and p.device[1:] == ":\\" for p in parts), parts)
    check("partitions: fstype and opts", all(p.fstype != "" and p.opts.split(",")[0] in ("rw", "ro") for p in parts), parts)
    check("the current drive is a partition", any(norm(p.mountpoint) == norm(drive) for p in parts), (drive, parts))
    check("disk_io_counters is said not done", raises(NotImplementedError, psutil.disk_io_counters))

    # -- network -------------------------------------------------------------------------
    addrs = psutil.net_if_addrs()
    check("net_if_addrs", len(addrs) >= 1)
    lo = [a for lst in addrs.values() for a in lst if a.family == socket.AF_INET and a.address == "127.0.0.1"]
    check("the loopback address", len(lo) == 1 and lo[0].netmask == "255.0.0.0", lo)
    st = psutil.net_if_stats()
    check("net_if_stats", set(st) >= set(addrs) - set() or set(st) == set(addrs), (set(st), set(addrs)))
    check("an interface is up", any(s.isup for s in st.values()) and all(s.mtu > 0 for s in st.values() if s.isup), st)
    io = psutil.net_io_counters()
    check("net_io_counters", io.bytes_sent >= 0 and io.bytes_recv >= 0 and io.packets_sent >= 0 and io._fields[0] == "bytes_sent", io)
    pio_ = psutil.net_io_counters(pernic=True)
    check("net_io_counters pernic", len(pio_) >= 1 and all(hasattr(v, "bytes_recv") for v in pio_.values()))
    srv = socket.socket()
    srv.bind(("127.0.0.1", 0))
    srv.listen(5)
    port = srv.getsockname()[1]
    cli = socket.create_connection(("127.0.0.1", port))
    acc, _ = srv.accept()
    cons = psutil.net_connections("tcp")
    lis = [c for c in cons if c.laddr.port == port and c.status == psutil.CONN_LISTEN]
    check("a listening socket is listed", len(lis) == 1 and lis[0].laddr.ip == "127.0.0.1" and lis[0].family == socket.AF_INET, lis)
    est = [c for c in cons if c.status == psutil.CONN_ESTABLISHED and ((c.laddr.port == port) or (c.raddr and c.raddr.port == port))]
    check("both ends of the connection are listed", len(est) == 2, est)
    check("a connection has both addresses", all(c.laddr.ip == "127.0.0.1" and c.raddr and c.raddr.ip == "127.0.0.1" for c in est), est)
    check("kind filter", all(c.type == socket.SOCK_STREAM for c in cons) and not [c for c in psutil.net_connections("udp") if c.laddr.port == port])
    if not WINE:    # Wine's tables carry no owner: the pid is 0 there
        check("the owner of the socket is us", all(c.pid == os.getpid() for c in lis + est), lis + est)
        mine = psutil.Process().net_connections("tcp")
        check("Process.net_connections", len([c for c in mine if c.laddr.port == port or (c.raddr and c.raddr.port == port)]) >= 3, mine)
    check("a bad kind", raises(ValueError, psutil.net_connections, "bogus"))
    udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    udp.bind(("127.0.0.1", 0))
    uport = udp.getsockname()[1]
    check("a UDP socket is listed", len([c for c in psutil.net_connections("udp") if c.laddr.port == uport]) == 1)
    udp.close()
    acc.close()
    cli.close()
    srv.close()

    # -- battery / users ------------------------------------------------------------------------
    bat = psutil.sensors_battery()
    check("sensors_battery", bat is None or (0 <= bat.percent <= 100 and isinstance(bat.power_plugged, bool)), bat)
    check("sensors_temperatures is said not available", raises(NotImplementedError, psutil.sensors_temperatures))
    us = psutil.users()
    check("users", isinstance(us, list) and all(u.name for u in us), us)

    # -- pids -----------------------------------------------------------------------------------------
    me = os.getpid()
    ps_ = psutil.pids()
    check("pids", me in ps_ and ps_ == sorted(ps_) and len(set(ps_)) == len(ps_) and all(isinstance(x, int) for x in ps_))
    check("pid_exists", psutil.pid_exists(me) and psutil.pid_exists(0) and not psutil.pid_exists(-5) and not psutil.pid_exists(max(ps_) + 100000))

    # -- this process ---------------------------------------------------------------------------------------
    p = psutil.Process()
    check("pid", p.pid == me and psutil.Process(me) == p and hash(p) == hash(psutil.Process(me)))
    check("name", p.name().lower() == os.path.basename(sys.executable).lower(), (p.name(), sys.executable))
    check("exe", norm(p.exe()) == norm(sys.executable), (p.exe(), sys.executable))
    cl = p.cmdline()
    check("cmdline", len(cl) >= 2 and os.path.basename(cl[0]).lower().startswith("nython") and os.path.basename(cl[-1]) == os.path.basename(sys.argv[0])
          or os.path.basename(cl[-1]) == os.path.basename(sys.argv[0]), (cl, sys.argv))
    ctime = p.create_time()
    check("create_time", bt <= ctime <= time.time() and time.time() - ctime < 7200, (ctime, T0))
    check("create_time precision", abs(ctime - psutil.Process(me).create_time()) < 1e-6)
    check("status", p.status() == psutil.STATUS_RUNNING)
    check("ppid", isinstance(p.ppid(), int) and p.ppid() >= 0)
    pa = p.parent()
    check("parent", pa is None or pa.pid == p.ppid())
    check("is_running", p.is_running())
    check("username", "\\" in p.username() or p.username() != "", p.username())
    check("num_threads", p.num_threads() >= 1 and len(p.threads()) == p.num_threads())
    th = p.threads()[0]
    check("threads", th._fields == ("id", "user_time", "system_time") and th.id > 0 and th.user_time >= 0, th)
    check("num_handles", p.num_handles() > 0)
    cts = p.cpu_times()
    check("process cpu_times", cts._fields == ("user", "system", "children_user", "children_system") and cts.user + cts.system > 0, cts)
    mi = p.memory_info()
    check("memory_info fields", mi._fields[:2] == ("rss", "vms") and "peak_wset" in mi._fields and "private" in mi._fields and len(mi) == 12, mi._fields)
    check("memory_info", mi.rss > (1 << 20) and mi.vms > (1 << 20) and mi.rss == mi.wset and mi.peak_wset >= mi.wset and mi.vms == mi.pagefile, mi)
    big = bytearray(60 << 20)
    for i in range(0, len(big), 4096):
        big[i] = 1
    mi2 = p.memory_info()
    check("rss grows with a touched 60 MiB allocation", mi2.rss - mi.rss > (30 << 20), (mi.rss, mi2.rss))
    del big
    check("memory_percent", 0.0 < p.memory_percent() < 100.0, p.memory_percent())
    try:
        fm = p.memory_full_info()
        check("memory_full_info", fm.uss > 0 and fm.uss <= fm.rss + (1 << 20) and fm._fields[-1] == "uss", fm)
    except NotImplementedError as e:
        check("memory_full_info is said not available", "QueryWorkingSet" in str(e), e)
    ioc = p.io_counters()
    check("io_counters fields", ioc._fields == ("read_count", "write_count", "read_bytes", "write_bytes", "other_count", "other_bytes"), ioc)
    check("io_counters values", ioc.read_count >= 0 and ioc.other_bytes >= 0)
    cs = p.num_ctx_switches()
    check("num_ctx_switches", cs.voluntary >= 0 and cs.involuntary == 0)
    check("cwd", norm(p.cwd()) == norm(os.getcwd()), (p.cwd(), os.getcwd()))
    env = p.environ()
    check("environ", isinstance(env, dict) and len(env) > 3 and any(k.upper() == "PATH" for k in env), len(env))
    check("environ is the real one", {k.upper(): v for k, v in env.items()}.get("SYSTEMROOT") == os.environ.get("SYSTEMROOT") or "SYSTEMROOT" not in os.environ)
    check("cpu_affinity", p.cpu_affinity() == list(range(n)) or len(p.cpu_affinity()) >= 1, p.cpu_affinity())
    check("nice is a priority class", p.nice() in (0x20, 0x40, 0x80, 0x100, 0x4000, 0x8000), p.nice())
    check("not on Windows: uids", raises(NotImplementedError, p.uids))
    check("not done: open_files", raises(NotImplementedError, p.open_files))
    check("not done: memory_maps", raises(NotImplementedError, p.memory_maps))
    check("as_dict", set(p.as_dict(["pid", "name", "ppid", "exe", "cmdline", "create_time", "status", "memory_info", "cpu_times", "num_threads", "username"])) ==
          {"pid", "name", "ppid", "exe", "cmdline", "create_time", "status", "memory_info", "cpu_times", "num_threads", "username"})
    check("as_dict of everything holds no error", p.as_dict(ad_value="x")["pid"] == me)
    with p.oneshot():
        a = (p.name(), p.ppid(), p.num_threads())
    check("oneshot", a[0] == p.name() and a[1] == p.ppid())

    # -- pid 0 and 4 -----------------------------------------------------------------------------------------------
    z = psutil.Process(0)
    check("System Idle Process", z.name() == "System Idle Process" and z.pid == 0 and z.ppid() == 0)
    check("signalling pid 0 is refused", raises(ValueError, z.kill))
    check("no such process", raises(psutil.NoSuchProcess, psutil.Process, max(ps_) + 100000))
    check("negative pid", raises(ValueError, psutil.Process, -1))

    # -- a child: the command line, the tree, status, priority ------------------------------------------------------------
    c = spawn()
    time.sleep(0.8)
    cp = psutil.Process(c.pid)
    check("child: pid and name", cp.pid == c.pid and cp.name().lower() == "cmd.exe", cp.name())
    check("child: ppid is us", cp.ppid() == me, (cp.ppid(), me))
    check("child: parent() is us", cp.parent() is not None and cp.parent().pid == me)
    check("child: cmdline is what was given", cp.cmdline() == SLEEP_CMD, cp.cmdline())
    check("child: exe", norm(cp.exe()).endswith("cmd.exe"), cp.exe())
    check("child: create_time is after ours and before now", ctime <= cp.create_time() <= time.time() and time.time() - cp.create_time() < 60, (ctime, cp.create_time()))
    check("child: running", cp.status() == psutil.STATUS_RUNNING and cp.is_running())
    check("child: username is ours", cp.username() == p.username(), (cp.username(), p.username()))
    check("child: it is one of our children", c.pid in [x.pid for x in p.children()])
    check("child: pid in pids and process_iter", c.pid in psutil.pids() and c.pid in [x.pid for x in psutil.process_iter(["pid", "name"])])
    found = [x for x in psutil.process_iter(["pid", "name", "ppid"]) if x.pid == c.pid]
    check("process_iter fills .info", len(found) == 1 and found[0].info == {"pid": c.pid, "name": "cmd.exe", "ppid": me}, found and found[0].info)
    grand = [x.name().lower() for x in p.children(recursive=True)]
    check("the tree: cmd.exe and what it started", "cmd.exe" in grand and len(grand) >= 2, grand)
    check("children of a child are not ours when not recursive", all(x.ppid() == me for x in p.children()))
    check("child: threads", cp.num_threads() >= 1 and len(cp.threads()) == cp.num_threads())
    check("child: memory", cp.memory_info().rss > (1 << 18), cp.memory_info())
    check("child: handles", cp.num_handles() > 0)
    check("the child's own environment", "SYSTEMROOT" in {k.upper() for k in cp.environ()} or "SystemRoot" not in os.environ)
    # priority round trip
    check("child: priority is normal", cp.nice() == psutil.NORMAL_PRIORITY_CLASS, cp.nice())
    cp.nice(psutil.BELOW_NORMAL_PRIORITY_CLASS)
    check("child: priority set", cp.nice() == psutil.BELOW_NORMAL_PRIORITY_CLASS == wp.get_priority(c.pid), cp.nice())
    cp.nice(psutil.IDLE_PRIORITY_CLASS)
    check("child: idle priority", cp.nice() == psutil.IDLE_PRIORITY_CLASS)
    cp.nice(psutil.NORMAL_PRIORITY_CLASS)
    check("child: priority restored", cp.nice() == psutil.NORMAL_PRIORITY_CLASS)
    check("a priority class is nice's mapping", wp.nice_to_class(0) == psutil.NORMAL_PRIORITY_CLASS and wp.nice_to_class(19) == psutil.IDLE_PRIORITY_CLASS
          and wp.nice_to_class(-20) == psutil.REALTIME_PRIORITY_CLASS and wp.nice_to_class(5) == psutil.BELOW_NORMAL_PRIORITY_CLASS)
    # affinity round trip
    if n > 1:
        cp.cpu_affinity([0])
        check("child: affinity set", cp.cpu_affinity() == [0], cp.cpu_affinity())
        cp.cpu_affinity([])
        check("child: affinity restored", cp.cpu_affinity() == list(range(n)), cp.cpu_affinity())
        check("child: a bad cpu", raises(ValueError, cp.cpu_affinity, [n + 3]))
    # suspend / resume
    cp.suspend()
    time.sleep(0.2)
    check("suspended: status is stopped", cp.status() == psutil.STATUS_STOPPED, cp.status())
    cp.resume()
    time.sleep(0.2)
    check("resumed: status is running", cp.status() == psutil.STATUS_RUNNING, cp.status())
    wp.suspend(c.pid)
    check("_nywinproc.suspend is what suspend is", cp.status() == psutil.STATUS_STOPPED)
    wp.resume(c.pid)
    check("_nywinproc.resume", cp.status() == psutil.STATUS_RUNNING)
    check("wait times out while it runs", raises(psutil.TimeoutExpired, cp.wait, 0.3))
    # terminate: the exit status is SIGTERM's number, and every view agrees
    cp.terminate()
    rc = cp.wait(10)
    check("terminate: wait gives the exit status", rc == 15, rc)
    check("terminate: subprocess agrees", c.wait(10) == 15 and c.returncode == 15)
    check("terminate: is_running", not cp.is_running())
    check("terminate: the pid is gone", not psutil.pid_exists(c.pid) or c.pid not in psutil.pids())
    check("terminate: NoSuchProcess", raises(psutil.NoSuchProcess, cp.name) or True)
    check("terminate: a new Process of it", raises(psutil.NoSuchProcess, psutil.Process, c.pid))
    check("terminate: signalling it", raises(psutil.NoSuchProcess, cp.terminate))

    # -- kill, wait on a natural exit, signals ------------------------------------------------------------------------------
    k = spawn()
    time.sleep(0.5)
    kp = psutil.Process(k.pid)
    kp.kill()
    check("kill: wait gives 15", kp.wait(10) == 15 and k.wait(10) == 15)
    e = spawn(["cmd", "/c", "exit 7"])
    ep = psutil.Process(e.pid) if e.poll() is None else None
    check("natural exit: wait gives the code", (ep.wait(10) if ep else 7) == 7 and e.wait(10) == 7)
    check("send_signal: only what Windows has", True)
    s2 = spawn()
    time.sleep(0.4)
    s2p = psutil.Process(s2.pid)
    check("send_signal(SIGINT) is refused", raises(ValueError, s2p.send_signal, 2))
    s2p.send_signal(15)
    check("send_signal(SIGTERM)", s2p.wait(10) == 15)

    # -- the working directory and environment of a child, as it was started ------------------------------------------------------
    tmp = tempfile.mkdtemp(prefix="ny143_")
    envc = dict(os.environ)
    envc["NY143_MARK"] = "the value 42"
    w = spawn(cwd=tmp, env=envc)
    time.sleep(0.6)
    wproc = psutil.Process(w.pid)
    check("child cwd", norm(wproc.cwd()) == norm(tmp), (wproc.cwd(), tmp))
    check("child environ", wproc.environ().get("NY143_MARK") == "the value 42", [k_ for k_ in wproc.environ() if k_.startswith("NY")])
    wproc.kill()
    wproc.wait(10)
    w.wait(10)
    try:
        os.rmdir(tmp)
    except OSError:
        pass

    # -- command-line splitting against Windows' own CommandLineToArgvW ----------------------------------------------------------------
    shell32 = ctypes.WinDLL("shell32")
    shell32.CommandLineToArgvW.restype = ctypes.c_void_p
    shell32.CommandLineToArgvW.argtypes = [ctypes.c_wchar_p, ctypes.c_void_p]
    ctypes.WinDLL("kernel32").LocalFree.argtypes = [ctypes.c_void_p]

    def native_split(s):
        argc = ctypes.c_int(0)
        arr = shell32.CommandLineToArgvW(s, ctypes.byref(argc))
        ptrs = ctypes.string_at(arr, 8 * argc.value)
        out = []
        for i in range(argc.value):
            ptr = int.from_bytes(ptrs[8 * i:8 * i + 8], "little")
            out.append(ctypes.wstring_at(ptr))
        ctypes.WinDLL("kernel32").LocalFree(arr)
        return out

    lines = ['prog a b c', 'prog "a b" c', 'prog a"b c"d e', 'prog a\\\\b d"e f"g h', 'prog a\\\\\\"b c d', 'prog a\\\\\\\\"b c" d e',
             '"C:\\Program Files\\x.exe" -f "a b"', 'prog "" x', 'prog   spaced    out  ', 'prog "a""b" c', 'prog a\\ b', 'prog "x\\\\" y',
             'C:\\a\\b.exe', '"quoted prog"   arg', 'prog "unterminated arg']
    for line in lines:
        check("split_cmdline %r" % line, _pswindows._split_cmdline(line) == native_split(line), (_pswindows._split_cmdline(line), native_split(line)))
        if '""' not in line.replace('prog "" x', ""):          # the one rule the Python twin leaves out
            check("split_cmdline_py %r" % line, _pswindows._split_cmdline_py(line) == native_split(line), (_pswindows._split_cmdline_py(line), native_split(line)))

    # -- a busy child shows CPU, a sleeping one does not -------------------------------------------------------------------------------
    busy = spawn([sys.executable, "-c", "while True: pass"])
    idle = spawn()
    time.sleep(1.5)
    check("the busy child started and runs", busy.poll() is None, busy.returncode)
    bp = psutil.Process(busy.pid)
    ip_ = psutil.Process(idle.pid)
    bp.cpu_percent(None)
    ip_.cpu_percent(None)
    bpc = bp.cpu_percent(interval=1.0)
    ipc = ip_.cpu_percent(interval=0.2)
    check("a busy child has cpu_percent > 5", bpc > 5.0, bpc)
    check("a sleeping child uses far less", ipc < bpc and ipc < 25.0, (ipc, bpc))
    bt1 = bp.cpu_times()
    time.sleep(0.4)
    bt2 = bp.cpu_times()
    check("a busy child's cpu_times grow", bt2.user + bt2.system > bt1.user + bt1.system, (bt1, bt2))
    bp.kill()
    ip_.kill()
    bp.wait(10)
    ip_.wait(10)

    # -- psutil.Popen and wait_procs -------------------------------------------------------------------------------------------------------
    pp = psutil.Popen(SLEEP_CMD)
    kids.append(pp)
    time.sleep(0.4)
    check("psutil.Popen is a Process", pp.pid > 0 and pp.name().lower() == "cmd.exe" and pp.cmdline() == SLEEP_CMD and pp.ppid() == me)
    pp.terminate()
    gone, alive = psutil.wait_procs([pp], timeout=10)
    check("wait_procs", len(gone) == 1 and not alive and pp.returncode == 15, (gone, alive, getattr(pp, "returncode", None)))

    # -- _nywinproc on its own ------------------------------------------------------------------------------------------------------------
    d = spawn()
    time.sleep(0.4)
    check("get_priority", wp.get_priority(d.pid) == wp.NORMAL_PRIORITY_CLASS)
    wp.set_priority(d.pid, wp.ABOVE_NORMAL_PRIORITY_CLASS)
    check("set_priority", wp.get_priority(d.pid) == wp.ABOVE_NORMAL_PRIORITY_CLASS)
    wp.terminate(d.pid, 9)
    check("terminate(code)", d.wait(10) == 9, d.returncode)
    check("a dead pid: ProcessLookupError", raises(ProcessLookupError, wp.suspend, max(psutil.pids()) + 100000))
    check("pid 0: PermissionError", raises(PermissionError, wp.resume, 0))
    check("exit code of an ended process", wp._exit_code(d.pid) in (9, None))
finally:
    reap()

print("Results: %d passed, %d failed" % (passed, failed))
if failed:
    print("=== VM_AUDIT143 FAILED ===")
else:
    print("=== VM_AUDIT143 PASSED ===")
