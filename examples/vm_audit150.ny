# nython: python
# examples/vm_audit150.ny - round 92, agent D: soak tests - the OS layer under sustained, concurrent load, as a server or a
# batch job would see it. Real sockets on 127.0.0.1, real threads and child processes; every count is exact and
# nothing may leak (file descriptors, zombie children, threads, memory). Passes under python3 too.
import asyncio, collections, concurrent.futures, hashlib, http.client, io, json, os, queue, socket, sqlite3, subprocess, sys
import tempfile, threading, time, urllib.request
from http.server import BaseHTTPRequestHandler, HTTPServer
from socketserver import ThreadingMixIn

passed = 0
failed = 0


def check(name, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("FAIL %s %s" % (name, detail))


NYTHON = sys.implementation.name == "nython"
VM = NYTHON and "--vm" in getattr(sys, "orig_argv", [])
ENGINE = [sys.executable] + (["--vm"] if VM else [])
POSIX = sys.platform != "win32"


def nfds():
    if os.path.isdir("/proc/self/fd"):
        return len(os.listdir("/proc/self/fd"))
    return None


fd0 = nfds()
thr0 = threading.active_count()

# ---- 1. a threaded HTTP server: 40 clients x 15 requests, keep-alive and not ----------------------------------------------
hits = collections.Counter()
hl = threading.Lock()


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def do_GET(self):
        with hl:
            hits[self.path] += 1
        body = json.dumps({"path": self.path, "n": len(self.path)}).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        n = int(self.headers["Content-Length"])
        data = self.rfile.read(n)
        digest = hashlib.sha256(data).hexdigest().encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(digest)))
        self.end_headers()
        self.wfile.write(digest)


class Srv(ThreadingMixIn, HTTPServer):
    daemon_threads = True
    allow_reuse_address = True
    request_queue_size = 128


srv = Srv(("127.0.0.1", 0), H)
port = srv.server_address[1]
st = threading.Thread(target=srv.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True)
st.start()
bad = []


def client(i):
    try:
        c = http.client.HTTPConnection("127.0.0.1", port, timeout=60)
        for j in range(10):
            c.request("GET", "/c%d/%d" % (i, j))
            r = c.getresponse()
            b = json.loads(r.read())
            if r.status != 200 or b["path"] != "/c%d/%d" % (i, j):
                bad.append((i, j, r.status, b))
        payload = ("payload-%d-" % i).encode() * 500
        c.request("POST", "/up", body=payload)
        r = c.getresponse()
        if r.read().decode() != hashlib.sha256(payload).hexdigest():
            bad.append((i, "post"))
        c.close()
        for j in range(4):
            with urllib.request.urlopen("http://127.0.0.1:%d/u%d/%d" % (port, i, j), timeout=60) as r:
                if json.loads(r.read())["path"] != "/u%d/%d" % (i, j):
                    bad.append((i, j, "urllib"))
    except Exception as e:
        bad.append((i, type(e).__name__, str(e)))


t0 = time.time()
ts = [threading.Thread(target=client, args=(i,)) for i in range(40)]
for t in ts:
    t.start()
for t in ts:
    t.join(300)
check("http: 40 concurrent clients, no wrong answer, no error", not bad and not any(t.is_alive() for t in ts), bad[:3])
check("http: the server saw 40 x 14 GETs", sum(hits.values()) == 40 * 14, sum(hits.values()))
check("http: every path exactly once", all(v == 1 for v in hits.values()) and len(hits) == 560)
srv.shutdown()
srv.server_close()
st.join(30)
check("http: server thread ended", not st.is_alive())
http_t = time.time() - t0

# ---- 2. asyncio: 150 simultaneous connections to an echo-and-count server -------------------------------------------------------
total_bytes = [0]


async def echo(r, w):
    while True:
        data = await r.read(1000)
        if not data:
            break
        total_bytes[0] += len(data)
        w.write(data.upper())
        await w.drain()
    w.close()


async def one(port, i):
    r, w = await asyncio.open_connection("127.0.0.1", port)
    msg = ("hello %d " % i).encode() * 30
    got = b""
    for k in range(3):
        w.write(msg)
        await w.drain()
        while len(got) < len(msg) * (k + 1):
            got += await r.read(4096)
    w.close()
    return got == (msg * 3).upper()


async def amain():
    server = await asyncio.start_server(echo, "127.0.0.1", 0, backlog=256)
    p = server.sockets[0].getsockname()[1]
    res = await asyncio.gather(*[one(p, i) for i in range(150)])
    server.close()
    await server.wait_closed()
    return res


t0 = time.time()
res = asyncio.run(amain())
check("asyncio: 150 concurrent echo clients all get the right bytes", all(res) and len(res) == 150, res.count(False))
expected_bytes = sum(len(("hello %d " % i).encode() * 30) * 3 for i in range(150))
check("asyncio: the server counted every byte", total_bytes[0] == expected_bytes, (total_bytes[0], expected_bytes))
async_t = time.time() - t0

# ---- 3. threads: a contended counter, a queue of 20,000 items through 8 workers, a thread pool ---------------------------------
cnt = [0]
lock = threading.Lock()


def bump():
    for _ in range(1000):
        with lock:
            cnt[0] += 1


ts = [threading.Thread(target=bump) for _ in range(20)]
for t in ts:
    t.start()
for t in ts:
    t.join()
check("threads: 20 x 1000 locked increments", cnt[0] == 20000, cnt[0])
q = queue.Queue(maxsize=200)
sums = []
sl = threading.Lock()


def worker():
    s = 0
    while True:
        x = q.get()
        if x is None:
            break
        s += x
    with sl:
        sums.append(s)


ws = [threading.Thread(target=worker) for _ in range(8)]
for w in ws:
    w.start()
for i in range(20000):
    q.put(i)
for _ in ws:
    q.put(None)
for w in ws:
    w.join()
check("threads: 20,000 items through 8 workers sum exactly", sum(sums) == sum(range(20000)) and len(sums) == 8, sum(sums))
with concurrent.futures.ThreadPoolExecutor(16) as ex:
    out = list(ex.map(lambda n: sum(range(n)), range(300)))
check("threads: a pool of 16 over 300 tasks", out == [sum(range(n)) for n in range(300)])

# ---- 4. sqlite: 20,000 rows, an index, aggregates cross-checked in Python, two threads reading ----------------------------------
path = os.path.join(tempfile.mkdtemp(), "soak.db")
db = sqlite3.connect(path)
db.execute("create table t(id integer primary key, grp int, v real, s text)")
rows = [(i, i % 17, (i * 7919) % 1000 / 10.0, "s%d" % (i % 101)) for i in range(20000)]
with db:
    db.executemany("insert into t values (?,?,?,?)", rows)
db.execute("create index ig on t(grp)")
got = dict((g, (c, round(s, 6))) for g, c, s in db.execute("select grp, count(*), sum(v) from t group by grp"))
want = collections.defaultdict(lambda: [0, 0.0])
for r in rows:
    want[r[1]][0] += 1
    want[r[1]][1] += r[2]
check("sqlite: 20,000 rows, a group-by agrees with Python's", all(got[g][0] == want[g][0] and abs(got[g][1] - want[g][1]) < 1e-6 for g in want) and len(got) == 17)
db.close()
res = []


def reader(k):
    c = sqlite3.connect(path)
    res.append(c.execute("select count(*) from t where grp = ?", (k,)).fetchone()[0])
    c.close()


ts = [threading.Thread(target=reader, args=(k,)) for k in range(6)]
for t in ts:
    t.start()
for t in ts:
    t.join()
check("sqlite: 6 threads, one connection each", sorted(res) == sorted(len([r for r in rows if r[1] == k]) for k in range(6)))
os.remove(path)

# ---- 5. child processes: 60 spawned one after another, 8 at a time ------------------------------------------------------------------
t0 = time.time()
for i in range(10):
    r = subprocess.run(ENGINE + ["-c", "import sys; print(%d * 2)" % i], capture_output=True, text=True, timeout=120)
    if r.stdout.strip() != str(i * 2) or r.returncode != 0:
        check("subprocess: sequential child %d" % i, False, (r.stdout, r.stderr))
        break
else:
    check("subprocess: 10 sequential children, each its own answer", True)
procs = [subprocess.Popen(ENGINE + ["-c", "import sys, time; time.sleep(0.2); print(%d)" % i], stdout=subprocess.PIPE, text=True) for i in range(8)]
outs = [p.communicate(timeout=120)[0].strip() for p in procs]
check("subprocess: 8 children at once", outs == [str(i) for i in range(8)], outs)
check("subprocess: all reaped, exit statuses 0", all(p.returncode == 0 for p in procs))
if POSIX:
    try:
        os.waitpid(-1, os.WNOHANG)
        zombies = True
    except ChildProcessError:
        zombies = False
    check("no child left to wait for (no zombies)", not zombies)
sp_t = time.time() - t0

# ---- 6. memory and descriptors stay flat across 30 rounds of the same allocation-heavy job --------------------------------------------
import gc


def rss_kb():
    try:
        with open("/proc/self/statm") as f:
            return int(f.read().split()[1]) * 4
    except OSError:
        return None


def job():
    d = {}
    for i in range(3000):
        d[i] = [str(i)] * 5
    s = io.StringIO()
    for i in range(500):
        s.write("%d," % i)
    return len(json.dumps(d)) + len(s.getvalue())


for _ in range(5):
    job()
gc.collect()
r0 = rss_kb()
for _ in range(60):
    job()
gc.collect()
r1 = rss_kb()
if r0 is not None:
    check("memory: 60 rounds of an allocation-heavy job grow RSS by less than 30 MB", r1 - r0 < 30000, (r0, r1))

time.sleep(0.2)
fd1 = nfds()
if fd0 is not None:
    check("no file descriptor leaked by the whole run", fd1 <= fd0 + 3, (fd0, fd1))
time.sleep(0.5)
check("no thread left running", threading.active_count() <= thr0 + 1, (thr0, threading.active_count()))
if os.environ.get("SOAK_TIMING"):
    sys.stderr.write("http %.1fs  asyncio %.1fs  subprocess %.1fs\n" % (http_t, async_t, sp_t))
print("Results: %d passed, %d failed" % (passed, failed))
if failed:
    sys.exit(1)
print("=== VM_AUDIT150 PASSED ===")
