# nython: python
# Producers/consumers: queue.Queue pipeline with a sentinel, a hand-rolled bounded buffer on Condition,
# priority queue, dining philosophers (ordered locks: deadlock-free), Barrier phases, Semaphore limiting,
# Event shutdown, RLock re-entrancy, thread-local state.  Every result is deterministic.
import threading, queue, time

# ---- 1. queue pipeline: 3 producers -> 4 consumers -> totals ---------------------------------------
q = queue.Queue(maxsize=10)
results = []
rlock = threading.Lock()
N_PROD, PER = 3, 200
SENT = object()


def producer(pid):
    for i in range(PER):
        q.put((pid, i))


def consumer():
    local = 0
    while True:
        item = q.get()
        if item is SENT:
            q.task_done()
            break
        pid, i = item
        local += pid * 1000 + i
        q.task_done()
    with rlock:
        results.append(local)


prods = [threading.Thread(target=producer, args=(p,)) for p in range(N_PROD)]
cons = [threading.Thread(target=consumer) for _ in range(4)]
for t in prods + cons:
    t.start()
for t in prods:
    t.join()
for _ in cons:
    q.put(SENT)
q.join()
for t in cons:
    t.join()
expected = sum(p * 1000 + i for p in range(N_PROD) for i in range(PER))
print("pipeline total:", sum(results), "expected:", expected, "consumers:", len(results))


# ---- 2. bounded buffer on a Condition --------------------------------------------------------------
class Bounded:
    def __init__(self, cap):
        self.buf = []
        self.cap = cap
        self.cond = threading.Condition()
        self.max_seen = 0

    def put(self, x):
        with self.cond:
            while len(self.buf) >= self.cap:
                self.cond.wait()
            self.buf.append(x)
            self.max_seen = max(self.max_seen, len(self.buf))
            self.cond.notify_all()

    def get(self):
        with self.cond:
            while not self.buf:
                self.cond.wait()
            x = self.buf.pop(0)
            self.cond.notify_all()
            return x


b = Bounded(3)
out = []


def bp():
    for i in range(100):
        b.put(i)


def bc():
    for _ in range(100):
        out.append(b.get())


t1, t2 = threading.Thread(target=bp), threading.Thread(target=bc)
t1.start(); t2.start(); t1.join(); t2.join()
print("bounded: in order:", out == list(range(100)), "never over capacity:", b.max_seen <= 3)

# ---- 3. priority queue --------------------------------------------------------------------------
pq = queue.PriorityQueue()
for pri, name in [(3, "low"), (1, "urgent"), (2, "normal"), (1, "also-urgent")]:
    pq.put((pri, name))
print("priority order:", [pq.get()[1] for _ in range(4)])
lq = queue.LifoQueue()
for i in range(3):
    lq.put(i)
print("lifo:", [lq.get() for _ in range(3)])
try:
    queue.Queue().get(timeout=0.05)
except queue.Empty:
    print("get timeout -> Empty")
try:
    f = queue.Queue(1)
    f.put(1)
    f.put(2, block=False)
except queue.Full:
    print("put nonblocking -> Full")

# ---- 4. dining philosophers: resources ordered, so no deadlock ---------------------------------------
forks = [threading.Lock() for _ in range(5)]
meals = [0] * 5


def philosopher(i):
    a, b2 = sorted((i, (i + 1) % 5))
    for _ in range(30):
        with forks[a]:
            with forks[b2]:
                meals[i] += 1


ph = [threading.Thread(target=philosopher, args=(i,)) for i in range(5)]
for t in ph:
    t.start()
for t in ph:
    t.join(timeout=60)
print("philosophers done:", not any(t.is_alive() for t in ph), "meals:", meals)

# ---- 5. barrier phases + semaphore limiting ------------------------------------------------------
bar = threading.Barrier(4)
phase_log = []
plock = threading.Lock()


def phased(i):
    for ph_no in range(3):
        with plock:
            phase_log.append((ph_no, i))
        bar.wait()


ts = [threading.Thread(target=phased, args=(i,)) for i in range(4)]
for t in ts:
    t.start()
for t in ts:
    t.join()
print("barrier phases ordered:", [p for p, _ in phase_log] == sorted(p for p, _ in phase_log), len(phase_log))

sem = threading.Semaphore(2)
active = [0]
peak = [0]


def limited():
    with sem:
        with plock:
            active[0] += 1
            peak[0] = max(peak[0], active[0])
        time.sleep(0.02)
        with plock:
            active[0] -= 1


ts = [threading.Thread(target=limited) for _ in range(8)]
for t in ts:
    t.start()
for t in ts:
    t.join()
print("semaphore peak concurrency:", peak[0])

# ---- 6. Event shutdown, RLock, thread-local --------------------------------------------------------
stop = threading.Event()
ticks = [0]


def ticker():
    while not stop.wait(0.01):
        ticks[0] += 1


t = threading.Thread(target=ticker)
t.start()
time.sleep(0.1)
stop.set()
t.join(timeout=10)
print("ticker stopped:", not t.is_alive(), "ticked:", ticks[0] > 2)

rl = threading.RLock()


def rec(n):
    with rl:
        return 1 if n == 0 else 1 + rec(n - 1)


print("rlock depth:", rec(20))
loc = threading.local()
seen = {}


def tl(i):
    loc.x = i * 10
    time.sleep(0.01)
    seen[i] = loc.x


ts = [threading.Thread(target=tl, args=(i,)) for i in range(5)]
for t in ts:
    t.start()
for t in ts:
    t.join()
print("thread-local:", sorted(seen.items()))
print("main thread:", threading.current_thread() is threading.main_thread(), "active:", threading.active_count())
print("OK")
