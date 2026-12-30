# nython: python
# round 92 (speed): the learned dispatcher table, and the library fast paths written beside it. Every fast path must
# give exactly what the general path gives, so this file compares the two (and CPython's known values).
import os, sys, io, csv, datetime, tempfile, time, re, random, json

passed = 0
failed = 0

def check(name, cond):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("FAIL:", name)

# ── datetime.strftime fast path vs the general path (formats with %f/%z/%Z take the general one) ──
d = datetime.datetime(2024, 1, 2, 3, 4, 5, 678)
check("strftime ymd", d.strftime("%Y-%m-%d %H:%M:%S") == "2024-01-02 03:04:05")
check("strftime names", d.strftime("%a %b %d %j %U %w %y %%") == "Tue Jan 02 002 00 2 24 %")
check("strftime A B p I", d.strftime("%A %B %p %I") == "Tuesday January AM 03")
check("strftime %f", d.strftime("%f") == "000678")
check("strftime %Y%%f", d.strftime("%Y%%f") == "2024%f")
check("strftime plain", d.strftime("plain") == "plain")
check("strftime empty", d.strftime("") == "")
check("date.strftime", datetime.date(2024, 12, 31).strftime("%Y-%m-%d %j %a") == "2024-12-31 366 Tue")
check("date.strftime time fields are zero", datetime.date(2024, 12, 31).strftime("%H:%M:%S") == "00:00:00")
check("strftime utc %z", datetime.datetime(2024, 3, 5, tzinfo=datetime.timezone.utc).strftime("%Y %z %Z") == "2024 +0000 UTC")
check("strftime leap", datetime.datetime(2000, 2, 29, 23, 59, 59).strftime("%j %d") == "060 29")
check("strftime year 1", datetime.datetime(1, 1, 1).strftime("%m/%d") == "01/01")
try:
    d.strftime(5)
    check("strftime non-str", False)
except TypeError:
    check("strftime non-str", True)

# ── datetime constructor fast path: the same values and the same errors as the checked path ──
D = datetime.datetime
x = D(2024, 1, 2, 3, 4, 5, 999999)
check("ctor fields", (x.year, x.month, x.day, x.hour, x.minute, x.second, x.microsecond, x.fold) == (2024, 1, 2, 3, 4, 5, 999999, 0))
check("ctor tz none", x.tzinfo is None)
check("ctor fold 1", D(2024, 1, 2, fold=1).fold == 1)
check("ctor tz kept", D(2024, 1, 2, tzinfo=datetime.timezone.utc).tzinfo is datetime.timezone.utc)
check("ctor leap day", D(2024, 2, 29).day == 29)
for args, msg in [((2023, 2, 29), "day is out of range for month"), ((2024, 13, 1), "month must be in 1..12"),
                  ((0, 1, 1), "year 0 is out of range"), ((2024, 1, 2, 24), "hour must be in 0..23"),
                  ((2024, 1, 2, 3, 60), "minute must be in 0..59"), ((2024, 1, 2, 3, 4, 60), "second must be in 0..59"),
                  ((2024, 1, 2, 3, 4, 5, 1000000), "microsecond must be in 0..999999")]:
    try:
        D(*args)
        check("ctor error " + msg, False)
    except ValueError as e:
        check("ctor error " + msg, str(e) == msg)
try:
    D(2024, 1, 2, fold=2)
    check("ctor fold 2", False)
except ValueError as e:
    check("ctor fold 2", "fold" in str(e))
try:
    D(2024.0, 1, 1)
    check("ctor float year", False)
except TypeError:
    check("ctor float year", True)
check("ctor bool year is checked path", D(True, 1, 1).year == 1)
check("ctor subclass", type(D(2024, 1, 2)) is D)

# ── csv.writer fast path vs the general path ──
def written(rows, **kw):
    out = io.StringIO()
    w = csv.writer(out, **kw)
    for r in rows:
        w.writerow(r)
    return out.getvalue()

check("csv plain", written([["a", 1, 2.5]]) == "a,1,2.5\r\n")
check("csv tuple", written([("t", 1)]) == "t,1\r\n")
check("csv special comma", written([["x,y", "b"]]) == '"x,y",b\r\n')
check("csv quote doubled", written([['q"t', "b"]]) == '"q""t",b\r\n')
check("csv newline", written([["n\nl", "b"]]) == '"n\nl",b\r\n')
check("csv empty field", written([["a", "", "b"]]) == "a,,b\r\n")
check("csv single empty", written([[""]]) == '""\r\n')
check("csv empty row", written([[]]) == "\r\n")
check("csv None", written([["a", None]]) == "a,\r\n")
check("csv bool", written([[True, False]]) == "True,False\r\n")
check("csv bigint", written([[10**20]]) == "100000000000000000000\r\n")
check("csv inf nan", written([[float("inf"), 1e16]]) == "inf,1e+16\r\n")
check("csv ';' delimiter", written([["a", 1]], delimiter=";") == "a;1\r\n")
check("csv '.' delimiter number", written([[1.5, 12]], delimiter=".") == '"1.5".12\r\n')
check("csv QUOTE_ALL", written([["a", 1]], quoting=csv.QUOTE_ALL) == '"a","1"\r\n')
check("csv lineterminator", written([["a"]], lineterminator="\n") == "a\n")
check("csv generator row", written([iter(["a", "b"])]) == "a,b\r\n")
check("csv unicode", written([["é", 3]]) == "é,3\r\n")
w = csv.writer(io.StringIO())
for bad in (5, None):
    try:
        w.writerow(bad)
        check("csv non-iterable", False)
    except csv.Error:
        check("csv non-iterable", True)

# ── a real file: write / iterate / readline / write with newline translation ──
path = tempfile.mktemp()
with open(path, "w") as f:
    for i in range(50):
        check("file write returns len", f.write("line %d\n" % i) == len("line %d\n" % i)) if i < 3 else f.write("line %d\n" % i)
with open(path) as f:
    lines = [ln for ln in f]
check("file iterate", len(lines) == 50 and lines[0] == "line 0\n" and lines[49] == "line 49\n")
with open(path, "rb") as f:
    rows = [ln for ln in f]
check("file iterate binary", len(rows) == 50 and rows[1] == b"line 1\n")
with open(path) as f:
    check("file readline", f.readline() == "line 0\n" and next(f) == "line 1\n" and f.readline() == "line 2\n")
f = open(path)
f.close()
try:
    next(f)
    check("closed iterate", False)
except ValueError:
    check("closed iterate", True)
try:
    f.write("x")
    check("closed write", False)
except ValueError:
    check("closed write", True)
with open(path, "w", newline="") as f:
    f.write("a\nb\n")
with open(path, "rb") as f:
    check("newline='' untouched", f.read() == b"a\nb\n")
with open(path, "w", newline="\r\n") as f:
    f.write("a\nb\n")
with open(path, "rb") as f:
    check("newline='\\r\\n' translated", f.read() == b"a\r\nb\r\n")
with open(path, "wb") as f:
    check("binary write", f.write(b"xyz") == 3)
try:
    with open(path, "w") as f:
        f.write(b"bytes")
    check("text write of bytes", False)
except TypeError:
    check("text write of bytes", True)
os.remove(path)

# ── the dispatcher table: natives of every dispatcher answer the same as before ──
check("table: time_now", abs(time.time() - time.time()) < 1.0 and time.time() > 1.6e9)
check("table: len/abs/min", len([1, 2]) == 2 and abs(-3) == 3 and min(3, 1) == 1)
check("table: json", json.loads(json.dumps({"a": [1, 2.5, None]})) == {"a": [1, 2.5, None]})
check("table: re", re.search(r"(\d+)-(\w+)", "abc 123-xyz").groups() == ("123", "xyz"))
check("table: random seeded", (random.seed(7), random.random())[1] == (random.seed(7), random.random())[1])
check("table: os", os.path.join("a", "b") == "a/b" or os.sep == "\\")
check("table: sorted", sorted([3, 1, 2], reverse=True) == [3, 2, 1])
check("table: a name the table does not list still works", callable(getattr(os, "getcwd", None)) and os.getcwd() != "")

# the table is a speed-up only: with it switched off by the verifier a child gives the same answers
code = "import time, json, re, os; print(len(str(time.time())) > 5, json.dumps([1]), bool(re.match('a', 'a')), os.path.basename('/a/b'))"
exe = sys.executable if sys.implementation.name != "nython" else os.environ.get("NY_BIN", "./build/nython-cli")
if sys.implementation.name == "nython" and os.path.exists(exe):
    import subprocess
    a = subprocess.run([exe, "-c", code], capture_output=True, text=True)
    env = dict(os.environ)
    env["NY_DISPATCH_VERIFY"] = "1"
    b = subprocess.run([exe, "-c", code], capture_output=True, text=True, env=env)
    check("verify mode: same output", a.stdout == b.stdout and a.returncode == 0 and b.returncode == 0)
    check("verify mode: no mismatch reported", "dispatch-mismatch" not in b.stderr)

print("Results: %d passed, %d failed" % (passed, failed))
if failed == 0:
    print("=== VM_AUDIT155 PASSED ===")
else:
    sys.exit(1)
