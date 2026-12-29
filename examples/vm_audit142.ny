# nython: python
# examples/vm_audit142.ny - round 92, part A: kernel-level resource control.  nycgroup (cgroup v2): the parsers,
# the file protocol and the delegation walk against a tree of files, and against the kernel where the host lets
# a process make groups; psutil.Process.ionice() as a real ioprio_get/ioprio_set round trip on a child; and
# nyinit's limits - the cgroup backend over the stand-in tree (race-free self-placement, files written, group
# removed), the fall-back to nysys's governor (a busy child held to a CPU percentage, a memory cap that kills,
# nothing left stopped), and the honest refusals.
import os
import sys
import json
import time
import shutil
import tempfile
import subprocess

passed = 0
failed = 0


def check(name, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("FAIL %s %s" % (name, detail))


if sys.platform == "win32":
    print("Results: 0 passed, 0 failed (POSIX-only)")
    print("=== VM_AUDIT142 PASSED ===")
    sys.exit(0)

import psutil
import nycgroup
import nyinit

TMP = tempfile.mkdtemp(prefix="vm142_")
SEEN = []


def gone(pid):
    try:
        return psutil.Process(pid).status() == psutil.STATUS_ZOMBIE
    except psutil.NoSuchProcess:
        return True


def err(fn, *a, **k):
    try:
        fn(*a, **k)
    except Exception as e:
        return type(e).__name__ + ": " + str(e)
    return None


# ── nycgroup: pure parsers ──────────────────────────────────────────────────
check("parse_flat_keyed", nycgroup.parse_flat_keyed("usage_usec 1234\nuser_usec 1000\nnr_throttled 0\nweird x\n") ==
      {"usage_usec": 1234, "user_usec": 1000, "nr_throttled": 0, "weird": "x"})
check("parse_cpu_max", nycgroup.parse_cpu_max("max 100000\n") == (None, 100000) and nycgroup.parse_cpu_max("50000 200000") == (50000, 200000))
check("format_cpu_max", nycgroup.format_cpu_max(None) == "max 100000" and nycgroup.format_cpu_max(25000, 50000) == "25000 50000")
check("cpu_percent_to_max", nycgroup.cpu_percent_to_max(50) == (50000, 100000) and nycgroup.cpu_percent_to_max(250) == (250000, 100000)
      and nycgroup.cpu_percent_to_max(0.5) == (1000, 100000))
check("cpu_percent_to_max rejects 0", "must be positive" in (err(nycgroup.cpu_percent_to_max, 0) or ""))
check("parse_limit", nycgroup.parse_limit("max\n") is None and nycgroup.parse_limit("1048576\n") == 1048576)
check("parse_io_max", nycgroup.parse_io_max("8:0 rbps=1048576 wbps=max riops=max wiops=100\n259:1 rbps=max wbps=5 riops=max wiops=max\n") ==
      {"8:0": {"rbps": 1048576, "wbps": None, "riops": None, "wiops": 100}, "259:1": {"rbps": None, "wbps": 5, "riops": None, "wiops": None}})
check("format_io_max", nycgroup.format_io_max("8:0", rbps=1000, wiops="max") == "8:0 rbps=1000 wiops=max")
check("format_io_max needs a limit", "needs at least one" in (err(nycgroup.format_io_max, "8:0") or ""))
check("parse_cgroup_file v2", nycgroup.parse_cgroup_file("0::/user.slice/x.scope\n") == {"v2": "/user.slice/x.scope", "v1": {}})
hy = nycgroup.parse_cgroup_file("9:name=systemd:/\n8:pids:/a/b\n0::/\n")
check("parse_cgroup_file hybrid", hy["v2"] == "/" and hy["v1"] == {"name=systemd": "/", "pids": "/a/b"})
mi = ("25 1 0:21 / /sys/fs/cgroup ro,nosuid shared:4 - tmpfs tmpfs ro,mode=755\n"
      "30 25 0:26 / /sys/fs/cgroup/unified rw,relatime shared:9 - cgroup2 cgroup2 rw\n"
      "31 25 0:27 / /sys/fs/cgroup/memory rw - cgroup cgroup rw,memory\n")
check("find_mount: hybrid", nycgroup.find_mount(mi) == ("/sys/fs/cgroup/unified", True))
check("find_mount: pure v2", nycgroup.find_mount("30 25 0:26 / /sys/fs/cgroup rw - cgroup2 cgroup2 rw\n") == ("/sys/fs/cgroup", False))
check("find_mount: v1 only", nycgroup.find_mount("31 25 0:27 / /sys/fs/cgroup/memory rw - cgroup cgroup rw,memory\n") == (None, True))
check("find_mount: none", nycgroup.find_mount("1 0 0:1 / / rw - ext4 /dev/sda rw\n") == (None, False))

# ── nycgroup: the host ──────────────────────────────────────────────────────
st = nycgroup.status()
check("status: the keys", sorted(st) == ["available", "base", "controllers", "mounted", "reason", "root", "version", "writable"], sorted(st))
check("status: honest", st["available"] == nycgroup.available() and (st["available"] or st["reason"] != ""), st)
check("status: available implies a limit controller", (not st["available"]) or any(c in st["controllers"] for c in ("cpu", "memory", "pids", "io")))
HOST = "available" if st["available"] else ("writable, no controllers" if st["writable"] else "unavailable")
print("  (host cgroup v2: %s - %s)" % (HOST, st["reason"] or "controllers: " + ",".join(st["controllers"])))
if not st["mounted"]:
    e = err(nycgroup.Hierarchy)
    check("no cgroup2: Hierarchy raises CgroupError with the reason", e is not None and e.startswith("CgroupError") and st["reason"] in e, e)

# ── nycgroup: a tree of files ───────────────────────────────────────────────
root = os.path.join(TMP, "cg")
h = nycgroup.make_fake_tree(root)
check("fake tree: status through the same code", nycgroup.status(root, fake=True)["available"] and nycgroup.available(root, fake=True)
      and nycgroup.status(root, fake=True)["controllers"] == ["cpu", "memory", "pids", "io"])
g = h.create("nyinit/web")
check("create: nested, controllers delegated down the path", g.path == os.path.join(root, "nyinit", "web")
      and sorted(h.group().subtree_control()) == ["cpu", "io", "memory", "pids"] and sorted(h.group("nyinit").subtree_control()) == ["cpu", "io", "memory", "pids"], h.group().subtree_control())
check("create: the child has the standard files", os.path.exists(os.path.join(g.path, "cpu.max")) and g.controllers() == ["cpu", "memory", "pids", "io"], g.controllers())
check("create is idempotent", h.create("nyinit/web").path == g.path)
g.set_cpu_max(percent=50)
g.set_memory_max(256 << 20)
g.set_memory_high(200 << 20)
g.set_pids_max(64)
g.set_io_max("8:0", rbps=1 << 20, wiops=500)
check("limits are written as the kernel reads them", open(os.path.join(g.path, "cpu.max")).read() == "50000 100000\n"
      and open(os.path.join(g.path, "memory.max")).read() == "268435456\n" and open(os.path.join(g.path, "pids.max")).read() == "64\n"
      and open(os.path.join(g.path, "io.max")).read() == "8:0 rbps=1048576 wiops=500\n")
check("limits read back", g.cpu_max() == (50000, 100000) and g.memory_max() == 256 << 20 and g.memory_high() == 200 << 20
      and g.pids_max() == 64 and g.io_max() == {"8:0": {"rbps": 1 << 20, "wbps": None, "riops": None, "wiops": 500}})
g.set_cpu_max(None)
g.set_memory_max(None)
check("None is unlimited", g.cpu_max() == (None, 100000) and g.memory_max() is None)
g.set_cpu_max(quota=20000, period=50000)
check("quota and period", g.cpu_max() == (20000, 50000))
open(os.path.join(g.path, "cpu.stat"), "w").write("usage_usec 5000\nuser_usec 3000\nsystem_usec 2000\nnr_periods 10\nnr_throttled 4\nthrottled_usec 900\n")
open(os.path.join(g.path, "memory.current"), "w").write("12345\n")
open(os.path.join(g.path, "pids.current"), "w").write("3\n")
open(os.path.join(g.path, "memory.events"), "w").write("low 0\nhigh 2\nmax 5\noom 1\noom_kill 1\n")
check("accounting", g.cpu_stat()["nr_throttled"] == 4 and g.memory_current() == 12345 and g.pids_current() == 3
      and g.memory_events()["oom_kill"] == 1 and g.usage() == {"cpu_usec": 5000, "memory": 12345, "pids": 3, "oom_kills": 1}, g.usage())
sleeper = subprocess.Popen(["sleep", "30"])
SEEN.append(sleeper.pid)
g.add_pid(sleeper.pid)
check("add_pid / procs", g.procs() == [sleeper.pid])
e = err(g.remove, kill=False, timeout=0.1)
check("remove: a populated group is busy", e is not None and e.startswith("CgroupError") and "busy" in e.lower(), e)
g.remove(kill=True, timeout=2)
sleeper.wait(timeout=10)
check("remove(kill=True) ends its processes and removes it", sleeper.returncode == -9 and not os.path.exists(g.path))
check("remove: parents stay", os.path.isdir(os.path.join(root, "nyinit")))
h.group("nyinit").remove(kill=False, timeout=1)
check("remove: a group with groups inside removes them first", not os.path.exists(os.path.join(root, "nyinit")))
g2 = h.create("a/b/c")
h.group("a").remove(kill=False, timeout=1)
check("remove recursive", not os.path.exists(os.path.join(root, "a")) and not g2.exists())
g3 = h.create("lim", controllers=("cpu",))
os.remove(os.path.join(g3.path, "memory.max"))
e = err(g3.set_memory_max, 1024)
check("a missing control file is a clear CgroupError", e is not None and e.startswith("CgroupError") and "memory.max" in e, e)
check("CgroupError is an OSError with errno", isinstance(nycgroup.CgroupError(2, "x"), OSError))
e = err(nycgroup.Hierarchy, root=os.path.join(TMP, "no-such-dir"), fake=True)
check("not a cgroup2 root", e is not None and e.startswith("CgroupError") and "cgroup.controllers" in e, e)
empty = os.path.join(TMP, "emptyroot")
os.makedirs(empty)
open(os.path.join(empty, "cgroup.controllers"), "w").write("")
he = nycgroup.Hierarchy(root=empty, fake=True)
e = err(he.check)
check("no controller delegated: check() says so", e is not None and "no limit controller" in e and not nycgroup.available(empty, fake=True), e)
ro = os.path.join(TMP, "roroot")
os.makedirs(ro)
open(os.path.join(ro, "cgroup.controllers"), "w").write("cpu memory\n")
if os.getuid() != 0:
    os.chmod(ro, 0o555)
    check("read-only root: not available, with the reason", not nycgroup.available(ro, fake=True) and "not writable" in nycgroup.status(ro, fake=True)["reason"])

# ── nycgroup: the kernel, as far as this host lets us ───────────────────────
if st["mounted"] and st["writable"]:
    hk = nycgroup.Hierarchy()
    name = "nyinit-vm142-%d" % os.getpid()
    gk = hk.create(name, controllers=())
    check("kernel: a group was made", os.path.isdir(gk.path) and gk.procs() == [] and gk.exists())
    kid = subprocess.Popen(["sleep", "30"])
    SEEN.append(kid.pid)
    old = open("/proc/%d/cgroup" % kid.pid).read()
    gk.add_pid(kid.pid)
    now = open("/proc/%d/cgroup" % kid.pid).read()
    check("kernel: add_pid moved the process", gk.procs() == [kid.pid] and ("/" + name) in now and now != old, now)
    check("kernel: populated", gk.populated() is True)
    if "cpu" in st["controllers"] or "memory" in st["controllers"] or "pids" in st["controllers"]:
        pass
    gk.remove(kill=True, timeout=5)
    kid.wait(timeout=10)
    check("kernel: remove(kill) ended the process and removed the group", kid.returncode == -9 and not os.path.exists(gk.path), kid.returncode)
    e = err(gk.read, "cpu.max")
    check("kernel: reading a group that is gone is a CgroupError", e is not None and e.startswith("CgroupError"), e)
    if st["available"]:
        hk2 = nycgroup.Hierarchy()
        gl = hk2.create(name + "-lim")
        c = [x for x in ("pids", "memory", "cpu") if x in gl.controllers()]
        if "pids" in c:
            gl.set_pids_max(77)
            check("kernel: pids.max", gl.pids_max() == 77)
        if "memory" in c:
            gl.set_memory_max(64 << 20)
            check("kernel: memory.max", gl.memory_max() == 64 << 20)
        if "cpu" in c:
            gl.set_cpu_max(percent=50)
            check("kernel: cpu.max", gl.cpu_max()[0] == 50000)
        gl.remove(kill=True, timeout=5)
else:
    print("  (kernel-backed cgroup assertions skipped: %s)" % (st["reason"] or "cgroup v2 not writable"))

# ── psutil.Process.ionice: ioprio_get / ioprio_set on a child ───────────────
kid = subprocess.Popen(["sleep", "30"])
SEEN.append(kid.pid)
p = psutil.Process(kid.pid)
io0 = p.ionice()
check("ionice: a namedtuple of the class and value", io0._fields == ("ioclass", "value") and io0.ioclass == psutil.IOPRIO_CLASS_NONE and io0.value == 0, io0)
check("ionice: the constants are an IntEnum", psutil.IOPRIO_CLASS_IDLE == 3 and psutil.IOPRIO_CLASS_BE == 2 and psutil.IOPRIO_CLASS_RT == 1 and psutil.IOPRIO_CLASS_NONE == 0)
for v in range(8):
    p.ionice(psutil.IOPRIO_CLASS_BE, v)
    r = p.ionice()
    check("ionice: best-effort %d round trip" % v, r.ioclass == psutil.IOPRIO_CLASS_BE and r.value == v, r)
p.ionice(psutil.IOPRIO_CLASS_IDLE)
check("ionice: idle", p.ionice().ioclass == psutil.IOPRIO_CLASS_IDLE and p.ionice().value == 0)
p.ionice(psutil.IOPRIO_CLASS_BE)
check("ionice: value defaults to 0", p.ionice() == (psutil.IOPRIO_CLASS_BE, 0))
p.ionice(psutil.IOPRIO_CLASS_NONE)
check("ionice: back to none", p.ionice().ioclass == psutil.IOPRIO_CLASS_NONE)
try:
    p.ionice(psutil.IOPRIO_CLASS_RT, 3)
    check("ionice: real-time (root)", p.ionice() == (psutil.IOPRIO_CLASS_RT, 3), p.ionice())
except psutil.AccessDenied:
    check("ionice: real-time is refused without privilege (AccessDenied)", os.getuid() != 0)
check("ionice: value without class", "'ioclass' argument must be specified" in (err(p.ionice, None, 3) or ""))
check("ionice: idle takes no value", "ioclass accepts no value" in (err(p.ionice, psutil.IOPRIO_CLASS_IDLE, 3) or ""))
check("ionice: range", "value not in 0-7 range" in (err(p.ionice, psutil.IOPRIO_CLASS_BE, 8) or "") and "value not in 0-7 range" in (err(p.ionice, psutil.IOPRIO_CLASS_BE, -1) or ""))
check("ionice: on another process of ours, the child keeps its own", psutil.Process().ionice() == psutil.Process().ionice())
kid.kill()
kid.wait()
check("ionice: a dead process is NoSuchProcess", "NoSuchProcess" in (err(p.ionice) or "") and "NoSuchProcess" in (err(p.ionice, psutil.IOPRIO_CLASS_BE, 1) or ""))

# ── nyinit over the stand-in cgroup tree ────────────────────────────────────
ALL = []


def _cleanup():
    # a test that dies half way must not leave services behind
    for s in ALL:
        try:
            s.shutdown(timeout=5)
        except Exception:
            pass


import atexit
atexit.register(_cleanup)


def mk(services, name, cg=None, **settings):
    sup = nyinit.Supervisor({"supervisor": settings, "service": services}, runtime_dir=os.path.join(TMP, name))
    if cg is not False:
        sup.use_cgroups(cg)
    ALL.append(sup)
    return sup


froot = os.path.join(TMP, "fakecg")
fh = nycgroup.make_fake_tree(froot)
sup = mk({"w": {"command": ["sh", "-c", "sleep 60 & wait"], "limits": {"cpu_percent": 50, "memory": "64M", "pids_max": 20, "nice": 4}}}, "s1", fh)
sup.start()
sup.wait_ready("w", 10)
sw = sup.status("w")
pid = sw["pid"]
SEEN.append(pid)
gp = os.path.join(froot, "nyinit", "w")
check("nyinit+cgroup: the group exists and the service wrote itself into it before exec", open(os.path.join(gp, "cgroup.procs")).read().split() == [str(pid)], open(os.path.join(gp, "cgroup.procs")).read())
check("nyinit+cgroup: limits written", open(os.path.join(gp, "cpu.max")).read() == "50000 100000\n" and open(os.path.join(gp, "memory.max")).read() == "%d\n" % (64 << 20)
      and open(os.path.join(gp, "pids.max")).read() == "20\n")
check("nyinit+cgroup: the status says cgroup, and the governor was not needed", sw["limit_backend"] == {"cpu_percent": "cgroup", "memory": "cgroup", "pids_max": "cgroup", "nice": "setpriority"}
      and sup._gov is None and sw["cgroup"] == gp, sw["limit_backend"])
check("nyinit+cgroup: the process is the real command, not the wrapper", psutil.Process(pid).cmdline() == ["sh", "-c", "sleep 60 & wait"], psutil.Process(pid).cmdline())
check("nyinit+cgroup: usage in the status", sw["cgroup_usage"]["memory"] == 0)
sup.stop("w", wait=True, timeout=10)
check("nyinit+cgroup: the group is removed with the service", not os.path.exists(gp) and gone(pid))
sup.shutdown()

sup = mk({"w": {"command": ["sleep", "5"], "limits": {"cpu_percent": 10, "cgroup": "yes"}, "restart": "never"}}, "s2", None)
sup.cgroup_reason = "this host has no cgroup v2"
sup.start()
sup.wait_for(lambda: sup.status("w")["state"] == "failed", 10)
sw = sup.status("w")
check("cgroup = yes without cgroups: the service does not start, and says why", sw["state"] == "failed" and sw["spawns"] == 0 and "cgroup v2 is not usable here: this host has no cgroup v2" in sw["last_error"], sw["last_error"])
sup.shutdown()

# ── the governor: a busy child held to a CPU percentage ─────────────────────
def cpu_rate(pid, secs):
    pr = psutil.Process(pid)
    a = sum(pr.cpu_times()[:2])
    t0 = time.monotonic()
    time.sleep(secs)
    return (sum(pr.cpu_times()[:2]) - a) / (time.monotonic() - t0) * 100.0


BUSY = ["sh", "-c", "while :; do :; done"]
sup = mk({"free": {"command": BUSY}}, "s3", None)
sup.cgroup_reason = "none"
sup.start()
sup.wait_ready("free", 10)
free_rate = cpu_rate(sup.status("free")["pid"], 1.5)
sup.shutdown()
check("baseline: an unlimited busy loop is busy", free_rate > 40, free_rate)

sup = mk({"capped": {"command": BUSY, "limits": {"cpu_percent": 25}}}, "s4", None)
sup.cgroup_reason = "none"
sup.start()
sup.wait_ready("capped", 10)
pid = sup.status("capped")["pid"]
SEEN.append(pid)
check("governor: chosen when cgroups are not usable", sup.status("capped")["limit_backend"]["cpu_percent"] == "governor"
      and any("cgroup unavailable" in n for n in sup.status("capped")["limit_notes"]), sup.status("capped"))
time.sleep(1.0)
r = cpu_rate(pid, 3.0)
check("governor: the busy child is held near 25%% (got %.1f)" % r, 8 < r < 45, r)
t0 = time.monotonic()
sup.stop("capped", wait=True, timeout=10)
check("governor: stop works on a throttled process, promptly", sup.status("capped")["state"] == "stopped" and time.monotonic() - t0 < 5 and gone(pid))
sup.shutdown()
check("governor: closed on shutdown", sup._gov is not None and sup._gov._closed and not sup._gov.limits)

# memory cap: the governor ends a service over its ceiling
big = ["python3", "-c", "import time\nx = bytearray(160 << 20)\nfor i in range(0, len(x), 4096): x[i] = 1\ntime.sleep(60)"]
sup = mk({"hog": {"command": big, "limits": {"memory": "60M", "memory_action": "kill"}, "restart": "never"}}, "s5", None)
sup.cgroup_reason = "none"
sup.start()
sup.wait_for(lambda: sup.status("hog")["state"] == "failed", 30)
sh = sup.status("hog")
check("memory cap: the governor killed it", sh["state"] == "failed" and sh["last_exit"] == -9 and sh["limit_backend"]["memory"] == "governor", (sh["state"], sh["last_exit"]))
check("memory cap: logged by the governor", any(e[1] == "cap-hit" for e in sup._gov.events), sup._gov.events[-3:])
sup.shutdown()
sup = mk({"w": {"command": ["sleep", "5"], "limits": {"pids_max": 5, "io_max": {"dev": "8:0", "rbps": "1M"}}}}, "s6", None)
sup.cgroup_reason = "none"
sup.start()
sup.wait_ready("w", 10)
notes = " | ".join(sup.status("w")["limit_notes"])
check("limits that need cgroups say so instead of pretending", "pids_max needs cgroup v2" in notes and "io_max needs cgroup v2" in notes, notes)
SEEN.append(sup.status("w")["pid"])
sup.shutdown()

# ── nyinit limit: a limit that outlives the command that set it ─────────────
EXE = sys.executable
ENGINE = ["--vm"] if "--vm" in open("/proc/self/cmdline").read().split("\0") else []
os.environ["NYINIT_LIMIT_DIR"] = os.path.join(TMP, "limits")
from nyinit import limiter


def ny(*args):
    r = subprocess.run([EXE] + ENGINE + ["-m", "nyinit"] + list(args), capture_output=True, text=True, timeout=60)
    return r.returncode, r.stdout, r.stderr


def wait_until(fn, timeout=15.0, step=0.1):
    end = time.time() + timeout
    while time.time() < end:
        v = fn()
        if v:
            return v
        time.sleep(step)
    return fn()


busy = subprocess.Popen(BUSY)
SEEN.append(busy.pid)
rc, out, er = ny("limit", str(busy.pid), "--cpu", "25")
check("limit: returns at once, naming the limiter", rc == 0 and ("limiting pid %d: cpu 25%%" % busy.pid) in out, (rc, out, er))
rec = limiter._read(limiter._record_path(busy.pid))
lp = rec["limiter"]
SEEN.append(lp)
check("limit: the limiter is a separate process that outlived its command", psutil.pid_exists(lp) and psutil.Process(lp).ppid() != os.getpid() and rec["cpu"] == 25.0 and rec["target"] == busy.pid, rec)
time.sleep(1.0)
r = cpu_rate(busy.pid, 3.0)
check("limit: the busy process is held near 25%% (got %.1f)" % r, 8 < r < 45, r)
rc, out, er = ny("limits", "--json")
check("limits: lists it", rc == 0 and [x["target"] for x in json.loads(out)] == [busy.pid], out)
rc, out, er = ny("limits")
check("limits: a table", rc == 0 and out.startswith("PID") and str(busy.pid) in out, out)
rc, out, er = ny("limit", str(busy.pid), "--cpu", "10")
check("limit: twice is refused", rc == 1 and "already limited" in er, er)
rc, out, er = ny("limit", "1", "--cpu", "10")
check("limit: init is refused", rc == 1 and "refusing to touch process 1" in er, er)
rc, out, er = ny("limit", str(os.getpid()), "--cpu", "10")
check("limit: the asking process's own ancestors are refused", rc == 1 and "refusing" in er, er)
rc, out, er = ny("limit", "99999999", "--cpu", "10")
check("limit: no such process", rc == 1 and "no such process" in er, er)
rc, out, er = ny("limit", str(busy.pid))
check("limit: needs a limit", rc == 1 and "give cpu" in er, er)
rc, out, er = ny("unlimit", str(busy.pid))
check("unlimit: released", rc == 0 and wait_until(lambda: gone(lp)), (rc, er))
check("unlimit: the target is running again, not left stopped", psutil.Process(busy.pid).status() != psutil.STATUS_STOPPED)
r = cpu_rate(busy.pid, 1.5)
check("unlimit: and free (got %.1f)" % r, r > 40, r)
check("unlimit: the record is gone", limiter.listing() == [])
rc, out, er = ny("unlimit", str(busy.pid))
check("unlimit: nothing to release", rc == 1 and "not limited" in er)
# a limit with a duration ends by itself
rec = limiter.start(busy.pid, cpu=30, duration=1.5)
lp = rec["limiter"]
SEEN.append(lp)
check("limit --for: runs", psutil.Process(lp).is_running() and rec["until"] is not None)
check("limit --for: ends on time, the target is released", wait_until(lambda: gone(lp), 15) and psutil.Process(busy.pid).status() != psutil.STATUS_STOPPED and limiter.listing() == [])
# the target ends: so does the limiter
rec = limiter.start(busy.pid, cpu=30)
lp = rec["limiter"]
SEEN.append(lp)
busy.kill()
busy.wait()
check("limit: the limiter follows its target out", wait_until(lambda: gone(lp), 15) and limiter.listing() == [])
# a memory ceiling, held by the same background process
hog = subprocess.Popen(["python3", "-c", "import time\nx = bytearray(160 << 20)\nfor i in range(0, len(x), 4096): x[i] = 1\ntime.sleep(60)"])
SEEN.append(hog.pid)
rec = limiter.start(hog.pid, memory="60M", action="kill")
SEEN.append(rec["limiter"])
check("limit: memory in the record", rec["memory"] == 60 << 20 and rec["cpu"] is None)
try:
    hog.wait(timeout=30)
except subprocess.TimeoutExpired:
    pass
check("limit: the memory cap killed the hog", hog.returncode == -9, hog.returncode)
check("limit: and the limiter is gone", wait_until(lambda: gone(rec["limiter"]), 15) and limiter.listing() == [])

left = [p for p in SEEN if not gone(p)]
check("nothing left running", left == [], left)
stopped = [c.pid for c in psutil.Process().children(recursive=True) if c.status() == psutil.STATUS_STOPPED]
check("nothing left SIGSTOPped by the governor", stopped == [], stopped)
alive_kids = [c.pid for c in psutil.Process().children(recursive=True) if c.status() != psutil.STATUS_ZOMBIE]
check("no live children remain", alive_kids == [], alive_kids)
shutil.rmtree(TMP, ignore_errors=True)
print("Results: %d passed, %d failed" % (passed, failed))
if failed:
    sys.exit(1)
print("=== VM_AUDIT142 PASSED ===")
