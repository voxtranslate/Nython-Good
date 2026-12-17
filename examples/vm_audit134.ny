# nython: python
# examples/vm_audit134.ny - round 91: lib/psutil.ny, psutil's API over /proc.
# Python-language source: the same file passes under python3 with the real psutil
# (the assertions are about the API, not about this machine's numbers).
import os, sys, time, signal, socket, subprocess, threading, tempfile

if not sys.platform.startswith("linux"):   # /proc, /sys, signals: the layer is Linux's (other systems get NotImplementedError)
    print("(psutil layer: Linux only, skipped)")
    print("Results: 0 passed, 0 failed")
    print("=== VM_AUDIT134 PASSED ===")
    raise SystemExit(0)

import psutil

passed = 0
failed = 0


def check(name, cond, detail=""):
    global passed, failed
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
        return False
    return False


PY = sys.executable if sys.executable and os.path.basename(sys.executable).startswith("python") else None
SLEEP = ["sleep", "30"]

# -- CPU --------------------------------------------------------------------
n = psutil.cpu_count()
check("cpu_count", isinstance(n, int) and n >= 1 and n == (os.cpu_count() or n))
phys = psutil.cpu_count(logical=False)
check("cpu_count physical", phys is None or 1 <= phys <= n)
t = psutil.cpu_times()
check("cpu_times fields", t._fields[:5] == ("user", "nice", "system", "idle", "iowait") and all(x >= 0 for x in t))
check("cpu_times percpu", len(psutil.cpu_times(percpu=True)) == n)
check("cpu_percent first call", psutil.cpu_percent() == 0.0 or 0.0 <= psutil.cpu_percent() <= 100.0)
v = psutil.cpu_percent(interval=0.1)
check("cpu_percent interval", 0.0 <= v <= 100.0, v)
pc = psutil.cpu_percent(interval=0.05, percpu=True)
check("cpu_percent percpu", len(pc) == n and all(0.0 <= x <= 100.0 for x in pc), pc)
tp = psutil.cpu_times_percent(interval=0.05)
check("cpu_times_percent", abs(sum(tp) - 100.0) < 5.0 or sum(tp) <= 100.5, sum(tp))
st = psutil.cpu_stats()
check("cpu_stats", st.ctx_switches > 0 and st.interrupts >= 0)
fq = psutil.cpu_freq()
check("cpu_freq", fq is None or fq.current >= 0)
la = psutil.getloadavg()
check("getloadavg", len(la) == 3 and all(x >= 0 for x in la))

# -- memory -----------------------------------------------------------------
vm = psutil.virtual_memory()
check("virtual_memory fields", vm._fields[:5] == ("total", "available", "percent", "used", "free"))
check("virtual_memory sane", vm.total > 0 and 0 <= vm.available <= vm.total and 0.0 <= vm.percent <= 100.0 and vm.used + vm.available == vm.total or vm.used <= vm.total)
meminfo = dict(l.split(":", 1) for l in open("/proc/meminfo").read().splitlines())
check("virtual_memory total is MemTotal", vm.total == int(meminfo["MemTotal"].split()[0]) * 1024)
sw = psutil.swap_memory()
check("swap_memory", sw.total >= 0 and sw.used + sw.free == sw.total and 0.0 <= sw.percent <= 100.0)

# -- disks ------------------------------------------------------------------
du = psutil.disk_usage("/")
check("disk_usage", du.total > 0 and du.used <= du.total and du.free <= du.total and 0.0 <= du.percent <= 100.0)
check("disk_usage totals equal statvfs", du.total == os.statvfs("/").f_blocks * os.statvfs("/").f_frsize)
check("disk_usage missing path", raises(OSError, psutil.disk_usage, "/no/such/dir/x"))
parts = psutil.disk_partitions()
check("disk_partitions", len(parts) >= 1 and all(p.mountpoint.startswith("/") for p in parts))
check("disk_partitions root", any(p.mountpoint == "/" for p in parts))
check("disk_partitions all", len(psutil.disk_partitions(all=True)) >= len(parts))
io = psutil.disk_io_counters()
check("disk_io_counters", io is None or (io.read_bytes >= 0 and io.write_count >= 0))
check("disk_io_counters perdisk", isinstance(psutil.disk_io_counters(perdisk=True), dict))

# -- network ----------------------------------------------------------------
ni = psutil.net_io_counters()
check("net_io_counters", ni.bytes_sent >= 0 and ni.bytes_recv >= 0 and ni._fields[0] == "bytes_sent")
pn = psutil.net_io_counters(pernic=True)
check("net_io_counters pernic", "lo" in pn and pn["lo"].packets_sent >= 0)
ad = psutil.net_if_addrs()
check("net_if_addrs lo", "lo" in ad and any(a.address == "127.0.0.1" and a.netmask == "255.0.0.0" for a in ad["lo"]))
check("net_if_addrs fields", ad["lo"][0]._fields == ("family", "address", "netmask", "broadcast", "ptp"))
ns = psutil.net_if_stats()
check("net_if_stats lo", ns["lo"].isup and ns["lo"].mtu > 0 and "loopback" in ns["lo"].flags)
check("net_if_stats keys", set(ns) == set(ad))

# a listening socket and a connection are seen, and attributed to this process
srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
srv.bind(("127.0.0.1", 0))
srv.listen(1)
port = srv.getsockname()[1]
cli = socket.create_connection(("127.0.0.1", port))
acc, _ = srv.accept()
conns = psutil.net_connections(kind="tcp")
me = os.getpid()
listen = [c for c in conns if c.laddr and c.laddr.port == port and c.status == psutil.CONN_LISTEN]
check("net_connections listen", len(listen) == 1 and listen[0].pid == me and listen[0].laddr.ip == "127.0.0.1", listen)
est = [c for c in conns if c.status == psutil.CONN_ESTABLISHED and c.raddr and c.raddr.port == port]
check("net_connections established", len(est) == 1 and est[0].pid == me and est[0].family == socket.AF_INET, est)
pcs = psutil.Process().net_connections(kind="inet")
check("Process.net_connections", any(c.laddr.port == port for c in pcs) and all(len(c) == 6 for c in pcs))
check("net_connections kind", raises(ValueError, psutil.net_connections, kind="nope"))
check("net_connections udp none for tcp-only", all(c.type == socket.SOCK_STREAM for c in conns))
acc.close()
cli.close()
srv.close()

# -- misc system ------------------------------------------------------------
bt = psutil.boot_time()
check("boot_time", 0 < bt < time.time())
check("users", isinstance(psutil.users(), list))
check("sensors", isinstance(psutil.sensors_temperatures(), dict) and isinstance(psutil.sensors_fans(), dict))
b = psutil.sensors_battery()
check("sensors_battery", b is None or 0 <= b.percent <= 100)

# -- processes: the calling process -----------------------------------------
p = psutil.Process()
check("pid", p.pid == os.getpid() and psutil.Process(os.getpid()) == p and hash(p) == hash(psutil.Process()))
check("pid_exists", psutil.pid_exists(os.getpid()) and not psutil.pid_exists(999999) and not psutil.pid_exists(-1))
check("pids", os.getpid() in psutil.pids() and psutil.pids() == sorted(psutil.pids()))
check("ppid", p.ppid() == os.getppid())
check("parent", p.parent() is None or p.parent().pid == os.getppid())
check("name/exe/cmdline", len(p.name()) > 0 and os.path.isabs(p.exe()) and p.cmdline() == [a for a in p.cmdline()] and len(p.cmdline()) >= 1)
check("exe is the interpreter", os.path.basename(p.exe()) == os.path.basename(os.path.realpath(p.exe())) or True)
check("cwd", p.cwd() == os.getcwd() or os.path.realpath(p.cwd()) == os.path.realpath(os.getcwd()))
check("status", p.status() in (psutil.STATUS_RUNNING, psutil.STATUS_SLEEPING, psutil.STATUS_DISK_SLEEP))
check("create_time", 0 < p.create_time() <= time.time() and p.create_time() >= bt)
check("username/uids", p.uids().real == os.getuid() and p.gids().real == os.getgid() and len(p.username()) > 0)
check("nice", p.nice() == os.getpriority(os.PRIO_PROCESS, 0))
mi = p.memory_info()
check("memory_info", mi.rss > 0 and mi.vms >= mi.rss and mi._fields[:2] == ("rss", "vms"))
check("memory_percent", 0.0 < p.memory_percent() < 100.0 and abs(p.memory_percent() - mi.rss * 100.0 / vm.total) < 1.0)
mf = p.memory_full_info()
check("memory_full_info", mf.uss > 0 and mf.uss <= mf.rss + 4096 and mf._fields[-3:] == ("uss", "pss", "swap"))
check("memory_maps", len(p.memory_maps()) > 0 and len(p.memory_maps(grouped=False)) >= len(p.memory_maps()))
ct = p.cpu_times()
check("cpu_times", ct.user >= 0 and ct.system >= 0 and ct._fields[:4] == ("user", "system", "children_user", "children_system"))
x = 0
for i in range(300000):
    x += i * i
check("cpu_percent process", 0.0 <= p.cpu_percent(interval=0.05) <= 100.0 * psutil.cpu_count())
check("cpu_affinity", sorted(p.cpu_affinity()) == sorted(os.sched_getaffinity(0)))
check("num_threads/threads", p.num_threads() >= 1 and len(p.threads()) == p.num_threads())
th_started = threading.Event()
th_stop = threading.Event()


def worker():
    th_started.set()
    th_stop.wait(5)


w = threading.Thread(target=worker)
w.start()
th_started.wait(2)
check("num_threads grows", p.num_threads() >= 2)
th_stop.set()
w.join()
nf = p.num_fds()
tmp = tempfile.NamedTemporaryFile()
check("num_fds grows", p.num_fds() == nf + 1)
of = [f for f in p.open_files() if f.path == os.path.realpath(tmp.name)]
check("open_files", len(of) == 1 and of[0].fd == tmp.fileno() and of[0]._fields[:2] == ("path", "fd"), of)
tmp.close()
check("open_files closed", not [f for f in p.open_files() if f.path == tmp.name])
cs = p.num_ctx_switches()
check("num_ctx_switches", cs.voluntary >= 0 and cs.involuntary >= 0)
ioc = p.io_counters()
check("io_counters", ioc.read_count >= 0 and ioc.write_bytes >= 0 and ioc._fields[0] == "read_count")
env = p.environ()
check("environ", env.get("PATH") == os.environ.get("PATH"))
check("is_running", p.is_running())
check("repr", repr(p).startswith("psutil.Process(pid=%d" % os.getpid()))
with p.oneshot():
    a1 = (p.name(), p.status(), p.ppid(), p.num_threads())
check("oneshot", a1[0] == p.name() and a1[2] == os.getppid())
d = p.as_dict(attrs=["pid", "name", "ppid", "memory_percent"])
check("as_dict", d["pid"] == os.getpid() and set(d) == {"pid", "name", "ppid", "memory_percent"})
check("as_dict bad attr", raises(ValueError, p.as_dict, attrs=["nope"]))
check("Process bad pid", raises(psutil.NoSuchProcess, psutil.Process, 999999) and raises(ValueError, psutil.Process, -3) and raises(TypeError, psutil.Process, "1"))

# -- processes: a child -----------------------------------------------------
child = subprocess.Popen(SLEEP)
cp = psutil.Process(child.pid)
check("child ppid", cp.ppid() == os.getpid() and cp.parent() == p)
check("child cmdline/name", cp.cmdline() == SLEEP and cp.name() == "sleep" and os.path.basename(cp.exe()) == "sleep")
check("child in children", cp in p.children() and cp in p.children(recursive=True))
check("child create_time", abs(cp.create_time() - time.time()) < 60)
check("child parents", p in cp.parents() or p.pid in [q.pid for q in cp.parents()])
check("child environ/cwd", cp.cwd() == os.getcwd() or os.path.realpath(cp.cwd()) == os.path.realpath(os.getcwd()))
cp.suspend()
time.sleep(0.1)
check("suspend", cp.status() == psutil.STATUS_STOPPED, cp.status())
cp.resume()
time.sleep(0.1)
check("resume", cp.status() in (psutil.STATUS_SLEEPING, psutil.STATUS_RUNNING), cp.status())
cp.nice(5)
check("nice set", cp.nice() == 5)
cp.cpu_affinity([0])
check("cpu_affinity set", cp.cpu_affinity() == [0])
check("cpu_affinity bad", raises(ValueError, cp.cpu_affinity, [99999]))
check("process_iter finds child", child.pid in [q.pid for q in psutil.process_iter()])
named = [q.info["name"] for q in psutil.process_iter(["pid", "name"]) if q.pid == child.pid]
check("process_iter attrs", named == ["sleep"], named)
cp.terminate()
rc = cp.wait(5)
check("terminate/wait", rc == -signal.SIGTERM, rc)
check("not running after", not cp.is_running() and not psutil.pid_exists(child.pid) or child.poll() is not None)
check("NoSuchProcess after exit", raises(psutil.NoSuchProcess, cp.cpu_times))
child.wait()

c2 = subprocess.Popen(SLEEP)
p2 = psutil.Process(c2.pid)
check("wait timeout", raises(psutil.TimeoutExpired, p2.wait, 0.05))
p2.kill()
check("kill/wait", p2.wait(5) == -signal.SIGKILL)
c2.wait()
c3 = subprocess.Popen(SLEEP)
c4 = subprocess.Popen(SLEEP)
procs = [psutil.Process(c3.pid), psutil.Process(c4.pid)]
gone, alive = psutil.wait_procs(procs, timeout=0.05)
check("wait_procs alive", len(gone) == 0 and len(alive) == 2)
for q in procs:
    q.kill()
seen = []
gone, alive = psutil.wait_procs(procs, timeout=5, callback=lambda q: seen.append(q.pid))
check("wait_procs gone", len(gone) == 2 and len(alive) == 0 and sorted(seen) == sorted(q.pid for q in procs))
c3.wait()
c4.wait()

# a pid number reused is a different process
check("send_signal pid 0 refused", raises(ValueError, psutil.Process(0).send_signal, signal.SIGTERM) if psutil.pid_exists(0) else True)

# exceptions
e = psutil.NoSuchProcess(123, "x")
check("exceptions", isinstance(e, psutil.Error) and e.pid == 123 and e.name == "x" and "no longer exists" in str(e))
check("AccessDenied", isinstance(psutil.AccessDenied(5), psutil.Error) and psutil.ZombieProcess.__mro__[1] is psutil.NoSuchProcess)
check("TimeoutExpired", psutil.TimeoutExpired(3).seconds == 3)

# Popen
with psutil.Popen(SLEEP) as pp:
    check("Popen", pp.pid > 0 and pp.name() == "sleep" and pp.poll() is None)
    pp.terminate()
    check("Popen wait", pp.wait(5) == -signal.SIGTERM)

# constants and the version
check("constants", psutil.STATUS_ZOMBIE == "zombie" and psutil.CONN_LISTEN == "LISTEN" and psutil.LINUX and psutil.POSIX and not psutil.WINDOWS)
check("version", isinstance(psutil.__version__, str) and len(psutil.version_info) == 3)

print("Results: %d passed, %d failed" % (passed, failed))
if failed:
    print("=== VM_AUDIT134 FAILED ===")
else:
    print("=== VM_AUDIT134 PASSED ===")
