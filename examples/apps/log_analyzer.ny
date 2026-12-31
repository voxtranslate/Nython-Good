# nython: python
# Log analyzer: generates a deterministic 50,000-line access log, parses it with re, aggregates with
# collections.Counter / defaultdict, bins by hour with datetime, and writes + re-reads a csv report.
import re, csv, io, os, sys, time, tempfile, datetime
from collections import Counter, defaultdict

N = int(os.environ.get("LOG_LINES", "50000"))
state = 12345


def rnd(n):
    global state
    state = (state * 1103515245 + 12345) & 0x7FFFFFFF
    return (state >> 8) % n


PATHS = ["/", "/index.html", "/api/users", "/api/items", "/static/app.js", "/static/app.css", "/login", "/logout", "/search", "/admin"]
CODES = [200] * 70 + [301] * 5 + [304] * 10 + [404] * 8 + [500] * 3 + [403] * 4
METHODS = ["GET"] * 8 + ["POST"] * 2
AGENTS = ["Mozilla/5.0", "curl/8.0", "Googlebot/2.1", "python-requests/2.31"]
base = datetime.datetime(2024, 3, 9, 0, 0, 0)

t0 = time.time()
lines = []
for i in range(N):
    ts = base + datetime.timedelta(seconds=i * 86400 // N + rnd(3))
    ip = "10.%d.%d.%d" % (rnd(4), rnd(16), rnd(250) + 1)
    line = '%s - - [%s] "%s %s HTTP/1.1" %d %d "%s" %dms' % (
        ip, ts.strftime("%d/%b/%Y:%H:%M:%S +0000"), METHODS[rnd(len(METHODS))], PATHS[rnd(len(PATHS))],
        CODES[rnd(len(CODES))], rnd(50000), AGENTS[rnd(len(AGENTS))], rnd(900) + 1)
    lines.append(line)
t_gen = time.time() - t0

pat = re.compile(r'^(?P<ip>\S+) \S+ \S+ \[(?P<ts>[^\]]+)\] "(?P<method>[A-Z]+) (?P<path>\S+) [^"]*" (?P<status>\d{3}) (?P<size>\d+) "(?P<agent>[^"]*)" (?P<ms>\d+)ms$')

t0 = time.time()
by_status = Counter()
by_path = Counter()
by_ip = Counter()
by_hour = Counter()
bytes_by_path = defaultdict(int)
slow = []
bad = 0
lat_sum = 0
for line in lines:
    m = pat.match(line)
    if not m:
        bad += 1
        continue
    d = m.groupdict()
    by_status[d["status"]] += 1
    by_path[d["path"]] += 1
    by_ip[d["ip"]] += 1
    ts = datetime.datetime.strptime(d["ts"], "%d/%b/%Y:%H:%M:%S %z")
    by_hour[ts.hour] += 1
    bytes_by_path[d["path"]] += int(d["size"])
    ms = int(d["ms"])
    lat_sum += ms
    if ms > 895:
        slow.append((ms, d["path"], d["ip"]))
t_parse = time.time() - t0

print("lines:", len(lines), "unparsed:", bad)
print("status:", sorted(by_status.items()))
print("top paths:", by_path.most_common(3))
print("top ips:", sorted(by_ip.most_common(3), key=lambda kv: (-kv[1], kv[0])))
print("distinct ips:", len(by_ip))
print("hours 0-5:", [by_hour[h] for h in range(6)], "total:", sum(by_hour.values()))
print("mean latency: %.3f ms" % (lat_sum / len(lines)))
print("slow requests:", len(slow), "worst:", sorted(slow, reverse=True)[:2])
err = sum(c for s, c in by_status.items() if s.startswith("5"))
print("5xx rate: %.4f" % (err / len(lines)))

buf = io.StringIO()
w = csv.writer(buf, lineterminator="\n")
w.writerow(["path", "hits", "bytes", "avg_bytes"])
for p, c in by_path.most_common():
    w.writerow([p, c, bytes_by_path[p], "%.1f" % (bytes_by_path[p] / c)])
rep = buf.getvalue().splitlines()
print("report rows:", len(rep) - 1)
print(rep[0]); print(rep[1])
tmp = tempfile.mkdtemp()
fn = os.path.join(tmp, "report.csv")
with open(fn, "w", newline="") as f:
    f.write(buf.getvalue())
with open(fn, newline="") as f:
    back = list(csv.DictReader(f))
print("csv round trip:", len(back), back[0]["path"], sum(int(r["hits"]) for r in back))
# also write and re-scan the raw log through a file (I/O path)
lf = os.path.join(tmp, "access.log")
with open(lf, "w") as f:
    f.write("\n".join(lines) + "\n")
cnt = 0
with open(lf) as f:
    for line in f:
        if " 500 " in line:
            cnt += 1
print("500s via file scan:", cnt, "size:", os.path.getsize(lf))
os.remove(fn); os.remove(lf); os.rmdir(tmp)
if os.environ.get("LOG_TIMING"):
    sys.stderr.write("gen %.2fs parse %.2fs\n" % (t_gen, t_parse))
print("OK")
