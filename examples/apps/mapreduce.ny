# nython: python
# Map-reduce word count with multiprocessing.Pool (chunked map, imap_unordered, starmap), shared Value/Array,
# a Process + Queue + Pipe pipeline, and concurrent.futures Process/ThreadPool executors with as_completed.
import multiprocessing as mp
import concurrent.futures as cf
import collections, os, sys, time

TEXT = ("the quick brown fox jumps over the lazy dog " * 40 + "pack my box with five dozen liquor jugs " * 25 +
        "how vexingly quick daft zebras jump " * 30).split()


def count_chunk(words):
    c = collections.Counter(words)
    return dict(c)


def merge(dicts):
    out = collections.Counter()
    for d in dicts:
        out.update(d)
    return out


def square(x):
    return x * x


def add(a, b):
    return a + b


def slow_id(x):
    time.sleep(0.01 * (5 - x % 5))
    return x


def is_prime(n):
    if n < 2:
        return False
    i = 2
    while i * i <= n:
        if n % i == 0:
            return False
        i += 1
    return True


def producer(q, n):
    for i in range(n):
        q.put(("item", i))
    q.put(None)


def stage2(conn_in, conn_out):
    while True:
        x = conn_in.recv()
        if x is None:
            conn_out.send(None)
            break
        conn_out.send(x * 10)


def bump(counter, arr, lock, n):
    for i in range(n):
        with lock:
            counter.value += 1
            arr[i % len(arr)] += 1


def main():
    # --- Pool map-reduce
    chunks = [TEXT[i:i + 100] for i in range(0, len(TEXT), 100)]
    with mp.Pool(3) as pool:
        partial = pool.map(count_chunk, chunks)
        total = merge(partial)
        print("chunks:", len(chunks), "words:", sum(total.values()), "distinct:", len(total))
        print("top:", sorted(total.items(), key=lambda kv: (-kv[1], kv[0]))[:4])
        print("map squares:", pool.map(square, range(10)))
        print("starmap:", pool.starmap(add, [(1, 2), (3, 4), (5, 6)]))
        print("imap_unordered sorted:", sorted(pool.imap_unordered(slow_id, range(10))))
        print("imap ordered:", list(pool.imap(square, range(5), chunksize=2)))
        r = pool.apply_async(add, (40, 2))
        print("apply_async:", r.get(timeout=60))
        primes = [n for n, p in zip(range(2, 400), pool.map(is_prime, range(2, 400), chunksize=25)) if p]
        print("primes < 400:", len(primes), primes[-3:])

    # --- Process + Queue
    q = mp.Queue()
    p = mp.Process(target=producer, args=(q, 5))
    p.start()
    got = []
    while True:
        m = q.get(timeout=60)
        if m is None:
            break
        got.append(m)
    p.join()
    print("queue:", got, "exitcode:", p.exitcode)

    # --- Pipe pipeline
    a_in, a_out = mp.Pipe()
    b_in, b_out = mp.Pipe()
    w = mp.Process(target=stage2, args=(a_out, b_in))
    w.start()
    for i in (1, 2, 3):
        a_in.send(i)
    a_in.send(None)
    res = []
    while True:
        x = b_out.recv()
        if x is None:
            break
        res.append(x)
    w.join()
    print("pipe:", res)

    # --- shared memory + lock across processes
    counter = mp.Value("i", 0)
    arr = mp.Array("i", 4)
    lock = mp.Lock()
    ps = [mp.Process(target=bump, args=(counter, arr, lock, 50)) for _ in range(4)]
    for p in ps:
        p.start()
    for p in ps:
        p.join()
    print("shared counter:", counter.value, "array:", list(arr))

    # --- concurrent.futures
    with cf.ProcessPoolExecutor(max_workers=3) as ex:
        futs = {ex.submit(square, n): n for n in range(8)}
        done = sorted((futs[f], f.result()) for f in cf.as_completed(futs))
        print("process pool:", done[:3], "...", done[-1])
        print("ex.map:", list(ex.map(add, [1, 2, 3], [10, 20, 30])))
    with cf.ThreadPoolExecutor(max_workers=4) as ex:
        order = []
        futs = [ex.submit(slow_id, n) for n in range(6)]
        for f in cf.as_completed(futs):
            order.append(f.result())
        print("thread pool results:", sorted(order))
        f = ex.submit(lambda: 1 / 0)
        try:
            f.result()
        except ZeroDivisionError as e:
            print("exception propagated:", e)
        print("exception():", type(f.exception()).__name__)
    print("OK")


if __name__ == "__main__":
    main()
