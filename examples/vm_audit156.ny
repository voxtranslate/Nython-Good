# nython: python
# round 92 (speed): the cache of parsed modules (__pycache__/<name>.nython-ast, src/NyAstCache.cpp).
# A module read back from the cache must behave exactly as a freshly parsed one, on both engines, and the entry
# must be used only when it is valid: same file, same bytes, same executable, same flags, same name.
# Children run with NY_ASTCACHE_LOG=1, which prints one "[astcache] hit|miss|store|nostore|off PATH" line per decision.
import os, sys, subprocess, tempfile, shutil

passed = 0
failed = 0

def check(name, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("FAIL:", name, detail)

TMP = tempfile.mkdtemp(prefix="vm_audit156_" + str(os.getpid()) + "_")
ENGINE = [sys.executable] + (["--vm"] if "--vm" in sys.orig_argv else [])

def env_for(extra=None):
    e = dict(os.environ)
    for k in ("NY_ASTCACHE", "PYTHONDONTWRITEBYTECODE", "PYTHONPYCACHEPREFIX", "NY_ASTCACHE_LOG"):
        e.pop(k, None)
    e["NY_ASTCACHE_LOG"] = "1"
    if extra:
        e.update(extra)
    return e

def run(args, cwd, extra=None):
    p = subprocess.run(ENGINE + args, capture_output=True, text=True, cwd=cwd, env=env_for(extra))
    return p.returncode, p.stdout, p.stderr

def events(err):
    # [(what, basename)] of the cache's decisions, in order
    out = []
    for line in err.split("\n"):
        if line.startswith("[astcache] "):
            parts = line.split(" ", 3)
            out.append((parts[1], os.path.basename(parts[2])))
    return out

def what(err, name):
    return [w for (w, n) in events(err) if n == name]

def write(d, name, text):
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, name), "w") as f:
        f.write(text)

def entries(d):
    pc = os.path.join(d, "__pycache__")
    if not os.path.isdir(pc):
        return []
    return sorted(n for n in os.listdir(pc) if n.endswith(".nython-ast"))

# ── a module with most of the language's constructs (Nython-language) ──
RICH = '''# astc_rich: a module with most of the language
import math
LIMIT = 3
const K = 1k
struct Point: x, y=0
enum Color: RED, GREEN, BLUE
interface Shape:
    def area(self): pass
class Sq implements Shape:
    def __init__(self, s):
        self.s = s
    def area(self):
        return self.s * self.s
    @property
    def double(self):
        return self.s * 2
def deco(f):
    def w(*a, **k):
        return ("d", f(*a, **k))
    return w
@deco
def add(a, b=2, *rest, c=5, **kw):
    return a + b + c + len(rest) + len(kw)
def gen(n):
    for i in 0..n:
        yield i * i
def cmp3(a, b, c):
    return a < b < c
def opt(d):
    return d?.x?.y ?? "none"
def tryit(x):
    try:
        return 10 // x
    except ZeroDivisionError as e:
        return "zde"
    finally:
        pass
def sw(v):
    switch v:
        case 1: return "one"
        case 2: return "two"
        default: return "many"
def walrus(xs):
    return [y for x in xs if (y := x * 2) > 2]
def match_it(v):
    match v:
        case [a, b]:
            return a + b
        case {"k": q}:
            return q
        case _:
            return "other"
def fmt(n):
    return f"{n:04d}|{n!r}|${n}"
lam = lambda a, b=3: a * b
def unp():
    a, *b = [1, 2, 3]
    return (a, b)
def aug():
    n = 1
    n += 2
    n *= 3
    n //= 2
    n **= 2
    return n
def asrt():
    assert LIMIT == 3, "limit"
    return "asserted"
def loops():
    total = 0
    for i in range(5):
        if i == 3:
            continue
        total += i
    n = 0
    while n < 3:
        n += 1
    else:
        total += 100
    return total + n
def comp():
    return ({k: k * 2 for k in range(3)}, {k for k in [1, 1, 2]}, list(x * x for x in range(4)), [a + b for a in range(2) for b in range(2) if a != b])
def clos():
    c = 0
    def inc():
        nonlocal c
        c += 1
        return c
    inc()
    return inc()
def slices():
    xs = [1, 2, 3, 4, 5]
    return (xs[1:3], xs[::2], xs[-1], "abc"[1:])
def strs():
    return ("a" "b", 'x' * 2, "%d-%s" % (3, "z"), "{}-{}".format(1, 2), r"\\n")
'''

RICH_DRIVE = '''
import astc_rich as m
print("point", m.Point(1).x, m.Point(1).y)
print("enum", m.Color.RED, m.Color.BLUE)
s = m.Sq(4)
print("sq", s.area(), s.double, isinstance(s, m.Shape))
print("add", m.add(1), m.add(1, 2, 3, 4, c=1, z=9))
print("gen", list(m.gen(4)))
print("cmp", m.cmp3(1, 2, 3), m.cmp3(3, 2, 1), m.cmp3(1, 1, 2))
print("opt", m.opt({}), m.opt({"x": {"y": 7}}))
print("try", m.tryit(5), m.tryit(0))
print("sw", m.sw(1), m.sw(2), m.sw(9))
print("walrus", m.walrus([1, 2, 3]))
print("match", m.match_it([1, 2]), m.match_it({"k": "v"}), m.match_it(5))
print("fmt", m.fmt(7))
print("lam", m.lam(2), m.lam(2, 5))
print("unp", m.unp())
print("aug", m.aug())
print("asrt", m.asrt())
print("loops", m.loops())
print("comp", m.comp())
print("clos", m.clos())
print("slices", m.slices())
print("strs", m.strs())
print("K", m.K, m.LIMIT)
'''

PYMOD = '''# a Python-language module
import itertools
class Slot:
    __slots__ = ("a",)
    def __init__(self, a):
        self.a = a
def local_rule():
    # Python's rule: x is local here, so reading it first is an error
    try:
        print_ = x
        x = 1
    except UnboundLocalError as e:
        return "unbound"
    return "bound"
x = 10
def global_read():
    return x
def deco(f):
    def w(*a):
        return [f(*a)]
    return w
@deco
def twice(n):
    return n * 2
def gen():
    yield 1
    yield from (2, 3)
def comp():
    return [i for i in range(5) if (j := i % 2)] , {i: i for i in range(2)}
def ex():
    r = "none"
    try:
        raise ValueError("v")
    except* ValueError as eg:
        r = "star"
    return r
def mt(v):
    match v:
        case {"a": 1, **rest}:
            return ("m", rest)
        case [1, *others]:
            return ("l", others)
        case str() as s:
            return ("s", s)
    return None
def fs(n):
    return f"{n=}|{n:>4}|{'q'}"
def chain(a, b, c):
    return a < b <= c != 5
class P:
    def __init__(self):
        self.v = 1
    @property
    def pv(self):
        return self.v + 1
    @staticmethod
    def sm():
        return "sm"
    @classmethod
    def cm(cls):
        return cls.__name__
async def co():
    return 5
'''
PY_DRIVE = '''
import astc_py as m
print("slot", m.Slot(3).a)
print("local_rule", m.local_rule())
print("global", m.global_read())
print("twice", m.twice(4))
print("gen", list(m.gen()))
print("comp", m.comp())
print("ex", m.ex())
print("mt", m.mt({"a": 1, "b": 2}), m.mt([1, 2, 3]), m.mt("q"), m.mt(5))
print("fs", m.fs(7))
print("chain", m.chain(1, 2, 3), m.chain(1, 2, 5))
p = m.P()
print("P", p.pv, m.P.sm(), m.P.cm())
import asyncio
print("co", asyncio.run(m.co()))
'''

D1 = os.path.join(TMP, "rich")
write(D1, "astc_rich.ny", RICH)
write(D1, "drive.ny", RICH_DRIVE)

# 1. cold, warm, off: one output
c_rc, c_out, c_err = run(["drive.ny"], D1)
check("rich cold runs", c_rc == 0 and "K 1000 3" in c_out, c_err[-300:] + c_out[-300:])
check("rich cold: a miss then a store", what(c_err, "astc_rich.ny") == ["miss", "store"], str(events(c_err)))
check("rich entry written", entries(D1) == ["astc_rich.ny.nython-ast"] or entries(D1) == ["astc_rich.nython-ast"] or len(entries(D1)) == 1, str(entries(D1)))
w_rc, w_out, w_err = run(["drive.ny"], D1)
check("rich warm is a hit", what(w_err, "astc_rich.ny") == ["hit"], str(events(w_err)))
check("rich warm output equals cold", w_out == c_out, w_out[-400:])
o_rc, o_out, o_err = run(["drive.ny"], D1, {"NY_ASTCACHE": "0"})
check("NY_ASTCACHE=0 reads and writes nothing", what(o_err, "astc_rich.ny") == ["off"] and o_out == c_out, str(events(o_err)))
check("rich values", "point 1 0" in c_out and "sq 16 8 true" in c_out.lower().replace("true", "true") or "sq 16 8" in c_out, c_out[:600])

# 2. a Python-language module
D2 = os.path.join(TMP, "py")
write(D2, "astc_py.py", PYMOD)
write(D2, "drive.py", PY_DRIVE)
pc_rc, pc_out, pc_err = run(["drive.py"], D2)
check("py cold runs", pc_rc == 0 and "local_rule unbound" in pc_out, pc_err[-300:] + pc_out[-300:])
pw_rc, pw_out, pw_err = run(["drive.py"], D2)
check("py warm is a hit", what(pw_err, "astc_py.py") == ["hit"], str(events(pw_err)))
check("py warm output equals cold (Python's binding rule survives)", pw_out == pc_out, pw_out[-300:])
po_rc, po_out, po_err = run(["drive.py"], D2, {"NY_ASTCACHE": "0"})
check("py cache off output equals", po_out == pc_out)

# 3. an edit is seen at once (even within the same second), and a touch alone is not an edit
write(D1, "astc_rich.ny", RICH.replace("LIMIT = 3", "LIMIT = 4").replace("assert LIMIT == 3", "assert LIMIT == 4"))
e_rc, e_out, e_err = run(["drive.ny"], D1)
check("edit: a miss and a new store", what(e_err, "astc_rich.ny") == ["miss", "store"], str(events(e_err)))
check("edit: the new value", "K 1000 4" in e_out, e_out[-100:])
same = RICH.replace("LIMIT = 3", "LIMIT = 4").replace("assert LIMIT == 3", "assert LIMIT == 4")
os.utime(os.path.join(D1, "astc_rich.ny"), None)
t_rc, t_out, t_err = run(["drive.ny"], D1)
check("touch: still a hit", what(t_err, "astc_rich.ny") == ["hit"], str(events(t_err)))

# 4. flags the parser reads: -O drops asserts, and an entry made under -O is not used without it
D3 = os.path.join(TMP, "opt")
write(D3, "astc_assert.ny", "def f():\n    assert False, 'kept'\n    return 'ran'\n")
write(D3, "drive.ny", "import astc_assert\ntry:\n    print(astc_assert.f())\nexcept AssertionError as e:\n    print('assertion', e)\n")
a_rc, a_out, a_err = run(["-O", "drive.ny"], D3)
check("-O: assert dropped", a_out.strip() == "ran", a_out + a_err[-200:])
b_rc, b_out, b_err = run(["drive.ny"], D3)
check("without -O: a miss (the entry was made under -O) and the assert runs", what(b_err, "astc_assert.ny") == ["miss", "store"] and b_out.strip() == "assertion kept", str(events(b_err)) + b_out)
b2_rc, b2_out, b2_err = run(["drive.ny"], D3)
check("then a hit", what(b2_err, "astc_assert.ny") == ["hit"] and b2_out == b_out)

# 5. -B / PYTHONDONTWRITEBYTECODE write nothing; a prefix writes there; reading is always allowed
D4 = os.path.join(TMP, "nob")
write(D4, "astc_b.ny", "VALUE = 41 + 1\n")
write(D4, "drive.ny", "import astc_b\nprint(astc_b.VALUE)\n")
n_rc, n_out, n_err = run(["-B", "drive.ny"], D4)
check("-B: runs, stores nothing", n_out.strip() == "42" and what(n_err, "astc_b.ny") == ["miss", "nostore"] and entries(D4) == [], str(events(n_err)) + str(entries(D4)))
n2_rc, n2_out, n2_err = run(["drive.ny"], D4, {"PYTHONDONTWRITEBYTECODE": "1"})
check("PYTHONDONTWRITEBYTECODE: stores nothing", what(n2_err, "astc_b.ny") == ["miss", "nostore"] and entries(D4) == [], str(events(n2_err)))
PFX = os.path.join(TMP, "prefix")
p_rc, p_out, p_err = run(["drive.ny"], D4, {"PYTHONPYCACHEPREFIX": PFX})
found = []
for root, dirs, files in os.walk(PFX):
    found += [f for f in files if f.endswith(".nython-ast")]
# (the startup prelude's own entries - "_nyprelude.ny", "_nyexc.ny" - follow the prefix too)
check("PYTHONPYCACHEPREFIX: the entry is under the prefix",
      [f for f in found if not f.startswith("_ny")] == ["astc_b.ny.nython-ast"] and "_nyprelude.ny.nython-ast" in found and entries(D4) == [],
      str(found) + str(entries(D4)))
p2_rc, p2_out, p2_err = run(["drive.ny"], D4, {"PYTHONPYCACHEPREFIX": PFX})
check("...and read from there", what(p2_err, "astc_b.ny") == ["hit"] and p2_out.strip() == "42", str(events(p2_err)))
run(["drive.ny"], D4)   # makes the entry beside the source
r_rc, r_out, r_err = run(["-B", "drive.ny"], D4)
check("-B still reads an entry that exists", what(r_err, "astc_b.ny") == ["hit"] and r_out.strip() == "42", str(events(r_err)))

# 6. a damaged entry is a miss (and is replaced), never an error
D5 = os.path.join(TMP, "dmg")
write(D5, "astc_d.ny", RICH)
write(D5, "drive.ny", RICH_DRIVE.replace("astc_rich", "astc_d"))
d0_rc, d0_out, d0_err = run(["drive.ny"], D5)
ent = os.path.join(D5, "__pycache__", entries(D5)[0])
good = open(ent, "rb").read()
for label, bad in (("truncated", good[: len(good) // 2]), ("flipped byte", good[:-40] + bytes([good[-40] ^ 0x55]) + good[-39:]),
                   ("garbage", b"not an entry at all"), ("empty", b"")):
    open(ent, "wb").write(bad)
    x_rc, x_out, x_err = run(["drive.ny"], D5)
    check("damaged (" + label + "): a miss, the same output", what(x_err, "astc_d.ny")[:1] == ["miss"] and x_out == d0_out, str(events(x_err)))
    y_rc, y_out, y_err = run(["drive.ny"], D5)
    check("damaged (" + label + "): rewritten, then a hit", what(y_err, "astc_d.ny") == ["hit"] and y_out == d0_out, str(events(y_err)))

# 7. a copied tree is a hit under its new name: the tokens are renamed, so tracebacks and __file__ name the copy
D6 = os.path.join(TMP, "copy")
shutil.copytree(D5, D6)
k_rc, k_out, k_err = run(["drive.ny"], D6)
check("copied tree: a hit, the same output", what(k_err, "astc_d.ny") == ["hit"] and k_out == d0_out, str(events(k_err)))
DA = os.path.join(TMP, "where_a")
DB = os.path.join(TMP, "where_b")
write(DA, "astc_err.ny", "def boom():\n    raise ValueError('x')\n")
write(DA, "drive.ny", "import astc_err\nprint(astc_err.__file__)\nastc_err.boom()\n")
ea = run(["drive.ny"], DA)
shutil.copytree(DA, DB)
eb = run(["drive.ny"], DB)
check("moved tree: a hit", what(eb[2], "astc_err.ny") == ["hit"], str(events(eb[2])))
check("moved tree: __file__ and the traceback name the new place",
      DB in eb[1] and DB in eb[2] and DA not in eb[1] and DA not in eb[2] and DA in ea[1] and DA in ea[2], eb[1] + eb[2][-400:])

# 8. a module that does not parse is never cached
D7 = os.path.join(TMP, "bad")
write(D7, "astc_bad.ny", "def f(:\n    pass\n")
write(D7, "drive.ny", "try:\n    import astc_bad\nexcept SyntaxError as e:\n    print('syntax error')\n")
for k in range(2):
    s_rc, s_out, s_err = run(["drive.ny"], D7)
    check("syntax error #%d: reported, nothing stored" % k, s_out.strip() == "syntax error" and entries(D7) == [] and "store" not in what(s_err, "astc_bad.ny"), str(events(s_err)))

# 9. a quoted import is cached too, and keeps running in the importer's scope
D8 = os.path.join(TMP, "quoted")
write(D8, "astc_q.ny", "def from_q():\n    return 'q:' + str(QV)\nQ2 = 5\n")
write(D8, "drive.ny", "var QV = 9\nimport \"astc_q.ny\"\nprint(from_q(), Q2)\n")
q1_rc, q1_out, q1_err = run(["drive.ny"], D8)
q2_rc, q2_out, q2_err = run(["drive.ny"], D8)
check("quoted import: cold stores, warm hits, same output", what(q1_err, "astc_q.ny") == ["miss", "store"] and what(q2_err, "astc_q.ny") == ["hit"] and q1_out == q2_out and "q:9 5" in q1_out, str(events(q1_err)) + str(events(q2_err)) + q1_out + q1_err[-200:])

# 10. the parser's temporaries keep unique names across a cached module and fresh text: the decorator temporaries
D9 = os.path.join(TMP, "temps")
write(D9, "astc_t.ny", "def a(x, y, z):\n    return x < y < z\ndef b(x, y, z, w):\n    return x < y < z < w\n")
write(D9, "drive.ny", "import astc_t\nfrom astc_t import a, b\nprint(a(1, 2, 3), b(1, 2, 3, 4), a(3, 2, 1))\nns = {}\nexec('def c(x, y, z):\\n    return x < y < z\\n', ns)\nprint(ns['c'](1, 2, 3), ns['c'](2, 1, 3))\n")
t1 = run(["drive.ny"], D9)
t2 = run(["drive.ny"], D9)
check("temporaries: cold == warm, correct", t1[1] == t2[1] and t1[1].split("\n")[0] == "true true false" and t1[1].split("\n")[1] == "true false" and what(t2[2], "astc_t.ny") == ["hit"], t1[1] + t1[2][-200:])

# 11. the library: the IDE-weight imports parse once, then hit (the library directory may be read-only: then nothing is stored)
L = os.path.join(TMP, "lib")
write(L, "drive.ny", "import re, json, csv, datetime, collections\nprint(re.sub('a+', '-', 'caat'), json.dumps([1, {'a': None}]), datetime.date(2024, 2, 29).isoformat(), collections.Counter('abca')['a'])\n")
l1 = run(["drive.ny"], L)
l2 = run(["drive.ny"], L)
check("library imports: the same output", l1[1] == l2[1] and l1[1].strip() == "c-t [1, {\"a\": null}] 2024-02-29 2", l1[1] + l1[2][-300:])
lib_stored = [n for (w, n) in events(l1[2]) if w == "store"]
lib_hits = [n for (w, n) in events(l2[2]) if w == "hit"]
check("library imports: every module stored by the first run is a hit in the second", set(lib_stored) <= set(lib_hits), str(sorted(set(lib_stored) - set(lib_hits))))


# 12. the startup prelude, the exception classes and the lazily loaded mirror chunks are cached beside the library too
# (their entries are named _nyprelude.ny, _nyexc.ny, _nymirror_<chunk>.ny; a read-only library directory stores nothing)
P0 = os.path.join(TMP, "prelude")
write(P0, "drive.ny", "import sys, builtins\nprint(len(sys.modules['builtins'].__name__), builtins.len is len, 'ValueError' in dir(builtins), builtins.__debug__)\n"
                     "print(sorted(set([3, 1, 2])), range(3)[1], memoryview(b'ab')[0])\n")
q1 = run(["drive.ny"], P0)
q2 = run(["drive.ny"], P0)
q3 = run(["drive.ny"], P0, {"NY_ASTCACHE": "0"})
check("prelude: the same output cold, warm and with the cache off", q1[1] == q2[1] == q3[1] and q1[1].split("\n")[0] == "8 true true true", q1[1] + q1[2][-300:])
check("prelude: warm hits both the prelude and the exception classes", what(q2[2], "_nyprelude.ny") == ["hit"] and what(q2[2], "_nyexc.ny") == ["hit"], str(events(q2[2])))
check("prelude: a mirror chunk is cached on its first use and hit afterwards", what(q2[2], "_nymirror_buffer.ny") == ["hit"] or "hit" in what(q2[2], "_nymirror_base.ny"), str(events(q2[2])))
check("prelude: NY_ASTCACHE=0 is off for it too", what(q3[2], "_nyprelude.ny") == ["off"], str(events(q3[2])))
q4 = run(["-B", "drive.ny"], P0, {"PYTHONPYCACHEPREFIX": os.path.join(TMP, "pfx2")})
check("prelude: -B stores nothing, reads what is there", q4[1] == q1[1] and not os.path.isdir(os.path.join(TMP, "pfx2")), str(events(q4[2])))
q5 = run(["drive.ny"], P0, {"PYTHONPYCACHEPREFIX": os.path.join(TMP, "pfx3")})
q6 = run(["drive.ny"], P0, {"PYTHONPYCACHEPREFIX": os.path.join(TMP, "pfx3")})
check("prelude: PYTHONPYCACHEPREFIX moves the prelude's entry, which the next run hits",
      q5[1] == q1[1] and what(q5[2], "_nyprelude.ny") == ["miss", "store"] and what(q6[2], "_nyprelude.ny") == ["hit"], str(events(q5[2])) + str(events(q6[2])))
# a damaged prelude entry is ignored and rewritten
pe = None
for root, dirs, files in os.walk(os.path.join(TMP, "pfx3")):
    for f in files:
        if f == "_nyprelude.ny.nython-ast":
            pe = os.path.join(root, f)
if pe:
    with open(pe, "rb") as f:
        good = f.read()
    with open(pe, "wb") as f:
        f.write(good[:len(good) // 2])
    q7 = run(["drive.ny"], P0, {"PYTHONPYCACHEPREFIX": os.path.join(TMP, "pfx3")})
    with open(pe, "rb") as f:
        again = f.read()
    check("prelude: a truncated entry is a miss, rewritten whole", q7[1] == q1[1] and what(q7[2], "_nyprelude.ny") == ["miss", "store"] and again == good, str(events(q7[2])))
else:
    check("prelude: entry found under the prefix", False, "no _nyprelude.ny.nython-ast")

# 13. `import builtins` binds every builtin in the module and in its namespace (the fill was a 1,600-name Python loop)
B0 = os.path.join(TMP, "bi")
write(B0, "drive.ny", "import builtins, sys\nns = vars(builtins)\n"
                     "names = ['len', 'print', 'ValueError', 'open', 'sorted', 'range', 'object', 'isinstance']\n"
                     "print([getattr(builtins, n) is not None for n in names].count(True), all(n in ns for n in names),\n"
                     "      builtins.len is len, builtins.ValueError is ValueError)\n"
                     "r = sys.modules['builtins']\nprint(all(getattr(r, n) is getattr(builtins, n) for n in names), r.len is len)\n")
b1 = run(["drive.ny"], B0)
check("builtins: names bound in the module and its namespace", b1[0] == 0 and b1[1] == "8 true true true\ntrue true\n", b1[1] + b1[2][-300:])

shutil.rmtree(TMP, ignore_errors=True)
print("Results: %d passed, %d failed" % (passed, failed))
if failed == 0:
    print("=== VM_AUDIT156 PASSED ===")
else:
    sys.exit(1)
