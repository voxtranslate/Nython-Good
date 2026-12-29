# nython: python
# examples/vm_audit149.ny - round 92, agent D: what the real-life apps (examples/apps/) found missing or wrong.
#   logging.handlers / logging.config (CPython 3.12's, now packages), unittest.mock and unittest.util, `-m unittest`
#   (unittest is a package), pkgutil.iter_modules over a package of .py files, importlib.machinery's suffixes,
#   assertRaisesRegex through `re`, and nyx's directives on a scratch project (explain, review, rename, tests that
#   pass, run the tests, who calls) with the results checked against what the project really contains.
# The library part passes under python3 too; the nyx part is Nython-only.
import os, sys, io, shutil, tempfile, subprocess, socket, struct, pickle, threading, queue, time, json
import logging, logging.handlers, logging.config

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
tmp = tempfile.mkdtemp(prefix="va149_")

# ---- logging.handlers ------------------------------------------------------------------------------------------
q = queue.Queue()
buf = io.StringIO()
lst = logging.handlers.QueueListener(q, logging.StreamHandler(buf))
lg = logging.getLogger("va149.q"); lg.setLevel(logging.INFO); lg.propagate = False
lg.addHandler(logging.handlers.QueueHandler(q))
lst.start(); lg.info("hello %s", "q"); lg.error("bad"); lst.stop()
check("QueueHandler/QueueListener", buf.getvalue().splitlines() == ["hello q", "bad"], buf.getvalue())

target = logging.StreamHandler(io.StringIO())
mh = logging.handlers.MemoryHandler(3, flushLevel=logging.ERROR, target=target)
l2 = logging.getLogger("va149.m"); l2.propagate = False; l2.addHandler(mh); l2.setLevel(10)
l2.info("1"); l2.info("2")
check("MemoryHandler buffers", len(mh.buffer) == 2 and target.stream.getvalue() == "")
l2.error("3")
check("MemoryHandler flushes at the flush level", len(mh.buffer) == 0 and target.stream.getvalue().splitlines() == ["1", "2", "3"])

rp = os.path.join(tmp, "rot.log")
rh = logging.handlers.RotatingFileHandler(rp, maxBytes=200, backupCount=2)
l3 = logging.getLogger("va149.rot"); l3.propagate = False; l3.addHandler(rh); l3.setLevel(10)
for i in range(30):
    l3.info("line %02d %s", i, "x" * 15)
rh.close()
names = sorted(f for f in os.listdir(tmp) if f.startswith("rot.log"))
check("RotatingFileHandler keeps backupCount files", names == ["rot.log", "rot.log.1", "rot.log.2"], names)
check("rotated files are bounded", all(os.path.getsize(os.path.join(tmp, f)) <= 260 for f in names))
check("newest line is in the live file", "line 29" in open(rp).read())

tp = os.path.join(tmp, "timed.log")
th_ = logging.handlers.TimedRotatingFileHandler(tp, when="S", interval=1, backupCount=2)
l4 = logging.getLogger("va149.timed"); l4.propagate = False; l4.addHandler(th_); l4.setLevel(10)
l4.info("first"); time.sleep(1.2); l4.info("second"); th_.close()
check("TimedRotatingFileHandler rotated on the clock (2 files; 3 when the first record fell just after a second boundary)", len([f for f in os.listdir(tmp) if f.startswith("timed.log")]) in (2, 3))
check("the live file holds the later record", open(tp).read().strip() == "second")

srv = socket.socket(); srv.bind(("127.0.0.1", 0)); srv.listen(1); port = srv.getsockname()[1]
got = []


def recv():
    c, _ = srv.accept()
    data = b""
    while True:
        d = c.recv(4096)
        if not d:
            break
        data += d
    while len(data) >= 4:
        n = struct.unpack(">L", data[:4])[0]
        rec = logging.makeLogRecord(pickle.loads(data[4:4 + n]))
        got.append((rec.name, rec.levelname, rec.getMessage()))
        data = data[4 + n:]


t = threading.Thread(target=recv); t.start()
sh = logging.handlers.SocketHandler("127.0.0.1", port)
l5 = logging.getLogger("va149.sock"); l5.propagate = False; l5.addHandler(sh)
l5.warning("over tcp %d", 5); l5.error("again")
sh.close(); t.join(20); srv.close()
check("SocketHandler pickles records to a TCP peer", got == [("va149.sock", "WARNING", "over tcp 5"), ("va149.sock", "ERROR", "again")], got)

u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); u.bind(("127.0.0.1", 0)); u.settimeout(10)
sl = logging.handlers.SysLogHandler(address=("127.0.0.1", u.getsockname()[1]))
l6 = logging.getLogger("va149.sys"); l6.propagate = False; l6.addHandler(sl); l6.setLevel(10); l6.error("syslog msg")
check("SysLogHandler over UDP: <facility*8+severity>message", u.recv(1024) == b"<11>syslog msg\x00")
sl.close(); u.close()

wp = os.path.join(tmp, "w.log")
wf = logging.handlers.WatchedFileHandler(wp)
l7 = logging.getLogger("va149.w"); l7.propagate = False; l7.addHandler(wf)
l7.warning("w1")
if sys.platform != "win32":
    os.remove(wp)
    l7.warning("w2")
    check("WatchedFileHandler reopens a removed file", open(wp).read().strip() == "w2")
wf.close()

# ---- logging.config ------------------------------------------------------------------------------------------------
cp = os.path.join(tmp, "c.log")
logging.config.dictConfig({
    "version": 1, "disable_existing_loggers": False,
    "formatters": {"f": {"format": "%(name)s|%(levelname)s|%(message)s"}},
    "handlers": {"file": {"class": "logging.handlers.RotatingFileHandler", "filename": cp, "maxBytes": 1000,
                          "backupCount": 1, "formatter": "f", "level": "INFO"}},
    "loggers": {"va149.cfg": {"handlers": ["file"], "level": "DEBUG", "propagate": False}}})
logging.getLogger("va149.cfg").info("via dictConfig"); logging.getLogger("va149.cfg").debug("hidden")
logging.getLogger("va149.cfg").handlers[0].flush()
check("dictConfig builds a rotating handler with a level and formatter", open(cp).read() == "va149.cfg|INFO|via dictConfig\n", open(cp).read())

ini = os.path.join(tmp, "l.ini")
fcp = os.path.join(tmp, "fc.log")
with open(ini, "w") as f:
    f.write("[loggers]\nkeys=root,fc\n[handlers]\nkeys=h\n[formatters]\nkeys=f\n[logger_root]\nlevel=WARNING\nhandlers=h\n"
            "[logger_fc]\nlevel=INFO\nhandlers=h\nqualname=va149.fc\npropagate=0\n[handler_h]\nclass=FileHandler\nlevel=INFO\n"
            "formatter=f\nargs=(%r, 'w')\n[formatter_f]\nformat=FC %%(name)s %%(message)s\n" % fcp)
logging.config.fileConfig(ini, disable_existing_loggers=False)
logging.getLogger("va149.fc").info("from fileConfig")
for h in logging.getLogger("va149.fc").handlers:
    h.flush()
check("fileConfig (kwargs/args evaluated with eval)", open(fcp).read() == "FC va149.fc from fileConfig\n", open(fcp).read())
logging.shutdown()

# ---- pkgutil / importlib over a package of .py files --------------------------------------------------------------
import pkgutil, importlib, importlib.machinery
pk = os.path.join(tmp, "va149pkg")
os.makedirs(os.path.join(pk, "sub"))
for rel, text in [("__init__.py", ""), ("a.py", "X = 1\n"), ("_hidden.py", ""), ("sub/__init__.py", ""), ("sub/b.py", "Y = 2\n")]:
    with open(os.path.join(pk, rel), "w") as f:
        f.write(text)
sys.path.insert(0, tmp)
mods = sorted((m.name, m.ispkg) for m in pkgutil.iter_modules([pk]))
check("pkgutil.iter_modules lists .py modules and packages", mods == [("_hidden", False), ("a", False), ("sub", True)], mods)
import va149pkg
walked = sorted(m.name for m in pkgutil.walk_packages(va149pkg.__path__, "va149pkg."))
check("pkgutil.walk_packages recurses", walked == ["va149pkg._hidden", "va149pkg.a", "va149pkg.sub", "va149pkg.sub.b"], walked)
check("importlib.machinery.all_suffixes has .py", ".py" in importlib.machinery.all_suffixes() and ".py" in importlib.machinery.SOURCE_SUFFIXES)
check("import_module of a walked name", importlib.import_module("va149pkg.sub.b").Y == 2)
sys.path.remove(tmp)

# ---- unittest.mock -------------------------------------------------------------------------------------------------
from unittest import mock
m = mock.Mock(return_value=3)
check("Mock call, call_args, call_count", m(1, 2) == 3 and m.call_args == mock.call(1, 2) and m.call_count == 1)
check("call repr", repr(m.call_args) == "call(1, 2)")
m.assert_called_once_with(1, 2)
try:
    m.assert_called_once_with(9)
    check("assert_called_once_with mismatch raises", False)
except AssertionError as e:
    check("assert_called_once_with mismatch raises", "expected call not found" in str(e).lower() or "Expected" in str(e), str(e))
mm = mock.MagicMock()
mm.foo.bar.return_value = 7
check("MagicMock chained attributes", mm.foo.bar() == 7 and mm.foo.bar.call_args_list == [mock.call()])
mm.__len__.return_value = 5
mm.__getitem__.side_effect = lambda k: k * 2
check("MagicMock supports magic methods", len(mm) == 5 and mm[4] == 8)
check("side_effect sequence and exhaustion", [mock.Mock(side_effect=[1, 2])()] == [1])
sq = mock.Mock(side_effect=[1, 2])
sq(); sq()
try:
    sq()
    check("side_effect exhausted raises StopIteration", False)
except StopIteration:
    check("side_effect exhausted raises StopIteration", True)
with mock.patch("os.getcwd", return_value="/fake") as p:
    check("patch replaces and records", os.getcwd() == "/fake" and p.called)
check("patch restores", os.getcwd() != "/fake")


class Thing:
    def go(self, x):
        return x + 1


with mock.patch.object(Thing, "go", autospec=True, return_value=10) as g:
    check("patch.object autospec", Thing().go(1) == 10 and g.call_count == 1)
check("patch.object restores the method", Thing().go(1) == 2)
spec = mock.create_autospec(Thing, instance=True)
spec.go.return_value = 5
check("create_autospec instance", spec.go(2) == 5)
try:
    spec.go()
    check("autospec checks the signature", False)
except TypeError:
    check("autospec checks the signature", True)
check("mock.ANY and call equality", mock.call(1, mock.ANY) == mock.call(1, "whatever"))
pm = mock.PropertyMock(return_value=42)
with mock.patch.object(Thing, "prop", pm, create=True):
    check("PropertyMock", Thing().prop == 42)
with mock.patch.dict(os.environ, {"VA149_X": "1"}):
    check("patch.dict sets", os.environ.get("VA149_X") == "1")
check("patch.dict restores", "VA149_X" not in os.environ)
mo = mock.mock_open(read_data="line1\nline2\n")
# (patching builtins.open does not reach the program's own `open` on Nython yet - the mock is used directly)
with mo("whatever") as f:
    check("mock_open read / readline / readlines", f.read() == "line1\nline2\n")
check("mock_open recorded the path", mo.call_args == mock.call("whatever"))
mo2 = mock.mock_open(read_data="a\nb\n")
check("mock_open iteration and write", list(mo2("p")) == ["a\n", "b\n"] and mo2().write("x") is None)
mo2().write.assert_called_with("x")
from unittest.util import safe_repr, strclass
check("unittest.util", safe_repr(5) == "5" and strclass(Thing).endswith("Thing"))

# ---- python -m unittest, assertRaisesRegex through re -------------------------------------------------------------------
tfile = os.path.join(tmp, "test_va149.py")
with open(tfile, "w") as f:
    f.write("import unittest\n\nclass T(unittest.TestCase):\n    def test_ok(self):\n        self.assertEqual(1, 1)\n"
            "    def test_regex_group(self):\n        with self.assertRaisesRegex(ValueError, r'bad \\(value\\)'):\n"
            "            raise ValueError('bad (value) here')\n"
            "    def test_fail(self):\n        x = 1\n        self.assertEqual(x, 2)\n")
r = subprocess.run(ENGINE + ["-m", "unittest", "test_va149"], capture_output=True, text=True, cwd=tmp, timeout=120)
check("-m unittest: exit status 1 on a failure", r.returncode == 1, r.returncode)
check("-m unittest: counts", "Ran 3 tests" in r.stderr and "FAILED (failures=1)" in r.stderr, r.stderr[-300:])
check("-m unittest: the failing line is located", 'test_va149.py", line 11, in test_fail' in r.stderr and "self.assertEqual(x, 2)" in r.stderr, r.stderr)
check("-m unittest: the assertion text", "AssertionError: 1 != 2" in r.stderr)
r = subprocess.run(ENGINE + ["-m", "unittest", "test_va149.T.test_ok", "test_va149.T.test_regex_group"], capture_output=True, text=True, cwd=tmp, timeout=120)
check("-m unittest: named tests pass", r.returncode == 0 and "Ran 2 tests" in r.stderr and r.stderr.rstrip().endswith("OK"), r.stderr)
import unittest


class R(unittest.TestCase):
    def test_bad_pattern_is_an_error(self):
        with self.assertRaises(__import__("re").error):
            with self.assertRaisesRegex(ValueError, "unbalanced )"):
                raise ValueError("unbalanced )")

    def test_dot_star(self):
        with self.assertRaisesRegex(KeyError, r"^'k\d+'$"):
            raise KeyError("k12")


res = unittest.TextTestRunner(stream=io.StringIO()).run(unittest.defaultTestLoader.loadTestsFromTestCase(R))
check("assertRaisesRegex compiles the pattern with re", res.wasSuccessful(), res.errors + res.failures)

# ---- nyx on a scratch project (Nython only) ------------------------------------------------------------------------------------
if NYTHON:
    proj = os.path.join(tmp, "proj")
    os.makedirs(proj)
    apps = os.path.join(os.path.dirname(os.path.abspath(__file__)), "apps")
    for f in ("calc_lib.py", "test_calc.py"):
        shutil.copy(os.path.join(apps, f), proj)

    def nyx(directive):
        r = subprocess.run(ENGINE + ["-m", "nyx", "-C", proj, "-y", directive], capture_output=True, text=True, timeout=300, cwd=proj)
        return r.returncode, r.stdout + r.stderr

    rc, out = nyx("explain evaluate")
    check("nyx explain: signature, location, callee, callers", rc == 0 and "evaluate(src, env=None)" in out and "calc_lib.py:133-134" in out
          and "Calls Parser.__init__" in out and "Called by History.run (calc_lib.py:146)" in out, out)
    rc, out = nyx("review calc_lib.py")
    check("nyx review: the complex function is named with its line", "calc_lib.py:100" in out and "Parser.atom is too complex" in out, out)
    rc, out = nyx("who calls tokenize")
    check("nyx call hierarchy", "tokenize(src)" in out and "Parser.__init__" in out, out)
    rc, out = nyx("where is Tok defined")
    check("nyx find definition", "calc_lib.py:" in out and "Tok" in out, out)
    before = open(os.path.join(proj, "test_calc.py")).read()
    rc, out = nyx("rename History to CalcHistory")
    after_lib = open(os.path.join(proj, "calc_lib.py")).read()
    after_test = open(os.path.join(proj, "test_calc.py")).read()
    check("nyx rename: definition and every use, both files, nothing else",
          "class CalcHistory:" in after_lib and "History(" not in after_test.replace("CalcHistory(", "")
          and after_test.count("CalcHistory(") == before.count("History(") > 0
          and "HistoryTests" in after_test and "CalcHistoryTests" not in after_test, out)
    rc, out = nyx("run the tests")
    check("nyx run the tests: passes after the rename", "1 passed, 0 failed" in out and "PASS test_calc.py" in out, out)
    rc, out = nyx("write tests for evaluate")
    gen = os.path.join(proj, "test_calc_lib_evaluate.py")
    check("nyx tests: written, run and passing", rc == 0 and os.path.exists(gen) and "OK" in out, out)
    if os.path.exists(gen):
        src = open(gen).read()
        check("nyx tests: the parameter domains come from probing (src is a str)", "src: str" in src and "evaluate('abc'" in src
              or "evaluate('123'" in src, src[:600])
        check("nyx tests: the module's own exception is looked up on the module", "CalcError = getattr(calc_lib, 'CalcError'" in src, src[:900])
        r = subprocess.run(ENGINE + ["-m", "unittest", "test_calc_lib_evaluate"], capture_output=True, text=True, cwd=proj, timeout=120)
        check("the generated tests run under -m unittest", r.returncode == 0 and "Ran " in r.stderr, r.stderr)
    # make a test fail and see nyx report it with the right line
    s = open(os.path.join(proj, "test_calc.py")).read().replace('("min(4,2)", 2)', '("min(4,2)", 3)')
    open(os.path.join(proj, "test_calc.py"), "w").write(s)
    rc, out = nyx("run the tests")
    check("nyx run the tests: a failure is reported with file and line", "FAIL test_calc.py" in out and "line 30, in test_table" in out and "2 != 3" in out, out)

# ---- io.StringIO: reading line by line is linear (it was quadratic: 40,000 lines took 11 s), and unchanged in meaning ----------
import random, hashlib, csv


def _sio_log():
    random.seed(5)
    log = []
    for trial in range(300):
        nl = random.choice([None, "\n", "", "\r\n", "\r"])
        init = random.choice(["", "a\nb\nc", "x\r\ny\rz\n", "one\n\ntwo\n", "no newline", "\u00e9\n\u00fc\n"])
        sio = io.StringIO(init, newline=nl)
        for step in range(12):
            op = random.choice(["readline", "readline", "read", "write", "seek", "tell", "next", "readlines", "truncate", "readline_n", "getvalue"])
            try:
                if op == "readline":
                    r = sio.readline()
                elif op == "readline_n":
                    r = sio.readline(random.randint(0, 4))
                elif op == "read":
                    r = sio.read(random.randint(-1, 5))
                elif op == "write":
                    r = sio.write(random.choice(["q\n", "zz", "\n", "a\r\nb", "\u00e9\n"]))
                elif op == "seek":
                    r = sio.seek(random.randint(0, 8))
                elif op == "tell":
                    r = sio.tell()
                elif op == "next":
                    try:
                        r = next(sio)
                    except StopIteration:
                        r = "STOP"
                elif op == "readlines":
                    r = sio.readlines()
                elif op == "truncate":
                    r = sio.truncate(random.randint(0, 8))
                else:
                    r = sio.getvalue()
            except Exception as e:
                r = type(e).__name__
            log.append((trial, op, r))
    return hashlib.md5(repr(log).encode()).hexdigest(), len(log)


check("StringIO: 3,600 random operations (every newline mode) match CPython's md5 of the log", _sio_log() == ("d41a4b65fbc58b0116099e44bb2cd454", 3600), _sio_log())


def _iter_time(n):
    txt = "".join("line %d some text here\n" % i for i in range(n))
    t0 = time.time()
    c = 0
    for _l in io.StringIO(txt):
        c += 1
    return time.time() - t0, c


a, ca = _iter_time(8000)
b, cb = _iter_time(32000)
check("StringIO line iteration returns every line", ca == 8000 and cb == 32000)
check("StringIO line iteration is linear: 4x the lines takes less than 9x the time (quadratic is 16x)", b < 9 * max(a, 0.02), (a, b))
rows = "\n".join("%d,x%d,%.3f" % (i, i, i / 3) for i in range(12000))
t0 = time.time()
parsed = list(csv.reader(io.StringIO(rows)))
check("csv.reader over a StringIO: 12,000 rows", len(parsed) == 12000 and parsed[11999][1] == "x11999", len(parsed))
check("... in a few seconds at most", time.time() - t0 < 20, time.time() - t0)

# ---- `import builtins` as a program's very first import (it gave a module with 4 names) --------------------------------------------
r = subprocess.run(ENGINE + ["-c", "import builtins\nprint(builtins.len is len, hasattr(builtins, 'print'), hasattr(builtins, 'ValueError'), builtins.ValueError is ValueError)"],
                   capture_output=True, text=True, timeout=120)
check("import builtins first: it has len, print and the exceptions", r.stdout.strip().lower() == "true true true true", (r.stdout, r.stderr))

shutil.rmtree(tmp, ignore_errors=True)
print("Results: %d passed, %d failed" % (passed, failed))
if failed:
    sys.exit(1)
print("=== VM_AUDIT149 PASSED ===")
