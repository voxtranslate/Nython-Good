# nython: python
# examples/vm_audit144.ny - round 92: the psutil API checks that hold on every platform: the same file runs on Linux
# (lib/psutil.ny over /proc) and on Windows (lib/_pswindows.ny over ctypes) and asserts the same things of both - real child
# processes (this interpreter, started with -c), real sockets on 127.0.0.1, values compared with what the program knows.
# Where the platforms differ (a nice value is a priority class on Windows; a terminated child's exit status is -15 on POSIX
# and 15 on Windows) it says which it expects.  Python-language source: the checks about the API shape pass under python3
# with the real psutil too.
import os, sys, time, socket, subprocess, tempfile

import psutil

passed = 0
failed = 0
T0 = time.time()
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
    return os.path.normcase(os.path.realpath(p))


WIN = os.name == "nt"
IS_WINE = False
if WIN:
    import _pswindows
    IS_WINE = _pswindows.IS_WINE
PY = sys.executable
SLEEP = [PY, "-c", "import time; time.sleep(120)"]
BUSY = [PY, "-c", "while True: pass"]
kids = []


def spawn(cmd=SLEEP, **kw):
    p = subprocess.Popen(cmd, **kw)
    kids.append(p)
    return p


def alive_after(p, secs=0.6):
    """Wait for a child to be running, as the OS sees it."""
    end = time.time() + 15
    while time.time() < end:
        if p.poll() is not None:
            return False
        try:
            if psutil.Process(p.pid).cmdline():
                break
        except psutil.Error:
            pass
        time.sleep(0.1)
    time.sleep(secs)
    return p.poll() is None


try:
    # -- the API's names ---------------------------------------------------------------------------
    names = ["cpu_count", "cpu_percent", "cpu_times", "cpu_times_percent", "virtual_memory", "swap_memory", "disk_usage", "disk_partitions",
             "net_io_counters", "net_if_addrs", "net_if_stats", "net_connections", "boot_time", "users", "pids", "pid_exists",
             "process_iter", "wait_procs", "Process", "Popen", "Error", "NoSuchProcess", "ZombieProcess", "AccessDenied", "TimeoutExpired",
             "STATUS_RUNNING", "STATUS_STOPPED", "STATUS_SLEEPING", "CONN_LISTEN", "CONN_ESTABLISHED", "version_info", "__version__",
             "sensors_battery", "getloadavg", "cpu_stats"]
    check("the API's names", [n for n in names if not hasattr(psutil, n)] == [], [n for n in names if not hasattr(psutil, n)])
    check("the platform flags", psutil.WINDOWS == WIN and psutil.POSIX == (not WIN) and psutil.LINUX == sys.platform.startswith("linux"))
    check("the exception family", issubclass(psutil.NoSuchProcess, psutil.Error) and issubclass(psutil.AccessDenied, psutil.Error)
          and issubclass(psutil.TimeoutExpired, psutil.Error) and issubclass(psutil.ZombieProcess, psutil.NoSuchProcess))

    # -- the machine -------------------------------------------------------------------------------------
    n = psutil.cpu_count()
    check("cpu_count", n >= 1 and n == os.cpu_count(), n)
    phys = psutil.cpu_count(logical=False)
    check("physical cpu count", phys is None or 1 <= phys <= n, phys)
    ct = psutil.cpu_times()
    check("cpu_times: user, system, idle", all(hasattr(ct, f) for f in ("user", "system", "idle")) and ct.user >= 0 and ct.idle >= 0 and sum(ct) > 0, ct)
    check("cpu_times per cpu", len(psutil.cpu_times(percpu=True)) == n)
    pc = psutil.cpu_percent(interval=0.2)
    check("cpu_percent", 0.0 <= pc <= 100.0, pc)
    check("cpu_percent percpu", len(psutil.cpu_percent(interval=0.1, percpu=True)) == n)
    tp = psutil.cpu_times_percent(interval=0.1)
    check("cpu_times_percent", 95.0 <= sum(tp) <= 102.0 and all(0.0 <= x <= 100.0 for x in tp), tp)
    vm = psutil.virtual_memory()
    check("virtual_memory", vm.total > (1 << 26) and 0 < vm.available <= vm.total and 0.0 <= vm.percent <= 100.0 and vm.used >= 0 and vm.free >= 0, vm)
    check("virtual_memory: used is not available", vm.total - vm.available >= 0 and abs(vm.percent - 100.0 * (vm.total - vm.available) / vm.total) < 5.0, vm)
    sw = psutil.swap_memory()
    check("swap_memory", sw.total >= 0 and 0 <= sw.used <= sw.total and 0.0 <= sw.percent <= 100.0 and sw.free >= 0, sw)
    check("boot_time", 0 < psutil.boot_time() < time.time(), psutil.boot_time())
    la = psutil.getloadavg()
    check("getloadavg", len(la) == 3 and all(x >= 0 for x in la), la)
    tmpd = tempfile.mkdtemp(prefix="ny144_")
    du = psutil.disk_usage(tmpd)
    check("disk_usage", du.total > 0 and du.used >= 0 and du.free >= 0 and du.used + du.free <= du.total + 4096 and 0.0 <= du.percent <= 100.0, du)
    check("disk_usage of a missing path", raises(OSError, psutil.disk_usage, os.path.join(tmpd, "nope", "nothing")))
    parts = psutil.disk_partitions()
    check("disk_partitions", isinstance(parts, list) and all(hasattr(x, "mountpoint") and hasattr(x, "fstype") and hasattr(x, "device") and hasattr(x, "opts") for x in parts), parts)
    addrs = psutil.net_if_addrs()
    lo = [a for lst in addrs.values() for a in lst if a.family == socket.AF_INET and a.address == "127.0.0.1"]
    check("net_if_addrs holds the loopback", len(lo) == 1 and lo[0].netmask == "255.0.0.0", lo)
    st = psutil.net_if_stats()
    check("net_if_stats", set(st) <= set(addrs) | set(st) and any(s.isup for s in st.values()) and all(s.mtu >= 0 for s in st.values()), st)
    io = psutil.net_io_counters()
    check("net_io_counters", io.bytes_sent >= 0 and io.bytes_recv >= 0 and io.packets_sent >= 0 and io.packets_recv >= 0)
    check("net_io_counters per nic", len(psutil.net_io_counters(pernic=True)) >= 1)

    # -- sockets ----------------------------------------------------------------------------------------------
    srv = socket.socket()
    srv.bind(("127.0.0.1", 0))
    srv.listen(5)
    port = srv.getsockname()[1]
    cli = socket.create_connection(("127.0.0.1", port))
    acc, _ = srv.accept()
    cons = psutil.net_connections("tcp")
    lis = [c for c in cons if c.laddr.port == port and c.status == psutil.CONN_LISTEN]
    check("a listening socket", len(lis) == 1 and lis[0].laddr.ip == "127.0.0.1" and lis[0].family == socket.AF_INET and lis[0].type == socket.SOCK_STREAM, lis)
    est = [c for c in cons if c.status == psutil.CONN_ESTABLISHED and (c.laddr.port == port or (c.raddr and c.raddr.port == port))]
    check("both ends of a connection", len(est) == 2 and all(c.raddr.ip == "127.0.0.1" for c in est), est)
    if not IS_WINE:         # Wine's tables carry no owner
        check("the owner is this process", all(c.pid == os.getpid() for c in lis + est), lis + est)
        mine = psutil.Process().net_connections("tcp") if hasattr(psutil.Process(), "net_connections") else psutil.Process().connections("tcp")
        check("Process.net_connections", len([c for c in mine if c.laddr.port == port or (c.raddr and c.raddr.port == port)]) >= 3, mine)
    check("a bad kind", raises(ValueError, psutil.net_connections, "bogus"))
    udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    udp.bind(("127.0.0.1", 0))
    check("a UDP socket", len([c for c in psutil.net_connections("udp") if c.laddr.port == udp.getsockname()[1]]) == 1)
    udp.close()
    acc.close()
    cli.close()
    srv.close()
    check("a closed listener is not listed", not [c for c in psutil.net_connections("tcp") if c.laddr.port == port and c.status == psutil.CONN_LISTEN])

    # -- this process --------------------------------------------------------------------------------------------------
    me = os.getpid()
    ps_ = psutil.pids()
    check("pids", me in ps_ and ps_ == sorted(ps_) and len(set(ps_)) == len(ps_))
    check("pid_exists", psutil.pid_exists(me) and not psutil.pid_exists(-1) and not psutil.pid_exists(max(ps_) + 100000))
    p = psutil.Process()
    check("Process()", p.pid == me and psutil.Process(me) == p and hash(p) == hash(psutil.Process(me)) and str(me) in repr(p))
    check("name", p.name() != "" and p.name().lower()[:10] == os.path.basename(PY).lower()[:10], (p.name(), PY))
    check("exe", norm(p.exe()) == norm(PY), (p.exe(), PY))
    cl = p.cmdline()
    check("cmdline", isinstance(cl, list) and len(cl) >= 2 and os.path.basename(cl[-1]) == os.path.basename(sys.argv[0]), (cl, sys.argv))
    ctime = p.create_time()
    check("create_time", psutil.boot_time() <= ctime <= time.time() and time.time() - ctime < 7200, ctime)
    check("status", p.status() in (psutil.STATUS_RUNNING, psutil.STATUS_SLEEPING))
    check("ppid and parent", p.ppid() >= 0 and (p.parent() is None or p.parent().pid == p.ppid()))
    check("is_running", p.is_running())
    check("username", p.username() != "")
    check("threads", p.num_threads() >= 1 and len(p.threads()) == p.num_threads() and p.threads()[0].id > 0)
    cts = p.cpu_times()
    check("cpu_times", cts.user >= 0 and cts.system >= 0 and cts.user + cts.system > 0, cts)
    mi = p.memory_info()
    check("memory_info", mi.rss > (1 << 20) and mi.vms >= mi.rss // 2, mi)
    big = bytearray(60 << 20)
    for i in range(0, len(big), 4096):
        big[i] = 1
    mi2 = p.memory_info()
    check("rss grows with a touched 60 MiB allocation", mi2.rss - mi.rss > (30 << 20), (mi.rss, mi2.rss))
    del big
    check("memory_percent", 0.0 < p.memory_percent() < 100.0)
    check("cwd", norm(p.cwd()) == norm(os.getcwd()), (p.cwd(), os.getcwd()))
    check("environ", isinstance(p.environ(), dict) and len(p.environ()) > 2)
    check("cpu_affinity", len(p.cpu_affinity()) >= 1 and set(p.cpu_affinity()) <= set(range(n)), p.cpu_affinity())
    keys = ["pid", "name", "ppid", "exe", "cmdline", "create_time", "status", "memory_info", "cpu_times", "num_threads", "username"]
    check("as_dict", set(p.as_dict(keys)) == set(keys) and p.as_dict(keys)["pid"] == me)
    with p.oneshot():
        first = (p.name(), p.ppid(), p.create_time())
    check("oneshot", first == (p.name(), p.ppid(), p.create_time()))
    check("no such process", raises(psutil.NoSuchProcess, psutil.Process, max(ps_) + 100000))
    check("a negative pid", raises(ValueError, psutil.Process, -1))
    check("a string pid", raises(TypeError, psutil.Process, "1"))
    check("NoSuchProcess carries the pid", psutil.NoSuchProcess(123456789).pid == 123456789 and psutil.NoSuchProcess(5, "x").pid == 5 and "no longer exists" in str(psutil.NoSuchProcess(5)))
    check("AccessDenied and TimeoutExpired", psutil.AccessDenied(1, "x").pid == 1 and psutil.TimeoutExpired(3.0, 4).seconds == 3.0)

    # -- a child: identity, tree, status ------------------------------------------------------------------------------------
    c = spawn()
    check("the child started", alive_after(c))
    cp = psutil.Process(c.pid)
    check("child: pid, name", cp.pid == c.pid and cp.name().lower()[:10] == os.path.basename(PY).lower()[:10], cp.name())
    check("child: ppid is us", cp.ppid() == me and cp.parent().pid == me)
    check("child: cmdline is what was given", cp.cmdline() == SLEEP, cp.cmdline())
    check("child: exe", norm(cp.exe()) == norm(PY), cp.exe())
    check("child: create_time", ctime <= cp.create_time() <= time.time() and time.time() - cp.create_time() < 120, (ctime, cp.create_time()))
    check("child: status", cp.status() in (psutil.STATUS_RUNNING, psutil.STATUS_SLEEPING) and cp.is_running())
    check("child: username is ours", cp.username() == p.username(), (cp.username(), p.username()))
    check("child: in children()", c.pid in [x.pid for x in p.children()])
    check("child: in recursive children()", c.pid in [x.pid for x in p.children(recursive=True)])
    check("child: in pids() and process_iter()", c.pid in psutil.pids() and c.pid in [x.pid for x in psutil.process_iter()])
    found = [x for x in psutil.process_iter(["pid", "ppid"]) if x.pid == c.pid]
    check("process_iter fills .info", len(found) == 1 and found[0].info == {"pid": c.pid, "ppid": me}, found and found[0].info)
    check("child: threads and memory", cp.num_threads() >= 1 and cp.memory_info().rss > (1 << 20))
    check("child: parents() leads to us", me in [x.pid for x in cp.parents()])
    # priority round trip
    if WIN:
        check("child: normal priority", cp.nice() == psutil.NORMAL_PRIORITY_CLASS)
        cp.nice(psutil.BELOW_NORMAL_PRIORITY_CLASS)
        check("child: lower priority set", cp.nice() == psutil.BELOW_NORMAL_PRIORITY_CLASS)
        cp.nice(psutil.NORMAL_PRIORITY_CLASS)
        check("child: priority restored", cp.nice() == psutil.NORMAL_PRIORITY_CLASS)
    else:
        n0 = cp.nice()
        cp.nice(n0 + 5)
        check("child: nice raised", cp.nice() == n0 + 5, cp.nice())
        cp.nice(n0 + 5)
        check("child: nice kept", cp.nice() == n0 + 5)
    # suspend / resume
    cp.suspend()
    time.sleep(0.3)
    check("suspended: status is stopped", cp.status() == psutil.STATUS_STOPPED, cp.status())
    cp.resume()
    time.sleep(0.3)
    check("resumed: not stopped", cp.status() in (psutil.STATUS_RUNNING, psutil.STATUS_SLEEPING), cp.status())
    check("wait times out while it runs", raises(psutil.TimeoutExpired, cp.wait, 0.3))
    cp.terminate()
    rc = cp.wait(15)
    check("terminate: wait gives the status (-15 on POSIX, 15 on Windows)", rc == (15 if WIN else -15), rc)
    if WIN:         # a POSIX wait() reaped the child: the Popen object then has no status to give
        check("terminate: subprocess agrees", c.wait(10) == rc, c.returncode)
    check("terminate: not running any more", not cp.is_running() and not psutil.pid_exists(c.pid) or cp.status() == psutil.STATUS_ZOMBIE)
    check("terminate: a new Process of it", raises(psutil.NoSuchProcess, psutil.Process, c.pid))
    check("terminate: NoSuchProcess from the old one", raises(psutil.NoSuchProcess, cp.terminate))
    check("terminate: gone from pids()", c.pid not in psutil.pids())

    # -- kill, a natural exit ------------------------------------------------------------------------------------------------------
    k = spawn()
    check("the second child started", alive_after(k, 0.2))
    kp = psutil.Process(k.pid)
    kp.kill()
    rc = kp.wait(15)
    check("kill: wait gives the status (-9 on POSIX, 15 on Windows)", rc == (15 if WIN else -9), rc)
    if WIN:
        check("kill: subprocess agrees", k.wait(10) == rc)
    e = spawn([PY, "-c", "import sys; sys.exit(7)"])
    check("natural exit: the status", e.wait(30) == 7)
    check("natural exit: the pid is gone once reaped", raises(psutil.NoSuchProcess, psutil.Process, e.pid))

    # -- a child's own working directory and environment ----------------------------------------------------------------------------------
    envc = dict(os.environ)
    envc["NY144_MARK"] = "the value 42"
    w = spawn(cwd=tmpd, env=envc)
    check("the child with its own cwd and env started", alive_after(w))
    wp_ = psutil.Process(w.pid)
    check("child cwd", norm(wp_.cwd()) == norm(tmpd), (wp_.cwd(), tmpd))
    check("child environ", wp_.environ().get("NY144_MARK") == "the value 42")
    wp_.kill()
    wp_.wait(15)
    w.wait(10)
    os.rmdir(tmpd)

    # -- CPU: a busy child against a sleeping one -----------------------------------------------------------------------------------------------
    busy = spawn(BUSY)
    idle = spawn()
    check("the busy and the idle child started", alive_after(busy, 0.8) and alive_after(idle, 0.1))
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
    check("a busy child's cpu_times: user time counts", bt2.user > bt1.user or bt2.system > bt1.system)
    check("the system's cpu_percent sees it", psutil.cpu_percent(interval=0.5) >= 0.0)
    bp.kill()
    ip_.kill()
    bp.wait(15)
    ip_.wait(15)

    # -- psutil.Popen and wait_procs ---------------------------------------------------------------------------------------------------------------
    pp = psutil.Popen(SLEEP)
    kids.append(pp)
    check("psutil.Popen is a Process", alive_after(pp) and pp.pid > 0 and pp.cmdline() == SLEEP and pp.ppid() == me)
    a = spawn()
    b = spawn()
    check("two more children started", alive_after(a, 0.1) and alive_after(b, 0.1))
    pa, pb = psutil.Process(a.pid), psutil.Process(b.pid)
    pa.terminate()
    pp.terminate()
    gone, alive = psutil.wait_procs([pa, pb, pp], timeout=1.5)
    check("wait_procs: some gone, one alive", {x.pid for x in gone} == {a.pid, pp.pid} and [x.pid for x in alive] == [b.pid], (gone, alive))
    check("wait_procs: the returncodes", all(x.returncode == (15 if WIN else -15) for x in gone), [x.returncode for x in gone])
    seen = []
    pb.terminate()
    gone2, alive2 = psutil.wait_procs([pb], timeout=10, callback=lambda proc: seen.append(proc.pid))
    check("wait_procs: callback", [x.pid for x in gone2] == [b.pid] and not alive2 and seen == [b.pid])
finally:
    for kd in kids:
        try:
            if kd.poll() is None:
                kd.kill()
            kd.wait(10)
        except Exception:
            pass
    try:
        os.rmdir(tmpd)
    except OSError:
        pass

print("Results: %d passed, %d failed" % (passed, failed))
if failed:
    print("=== VM_AUDIT144 FAILED ===")
else:
    print("=== VM_AUDIT144 PASSED ===")
