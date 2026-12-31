#!/usr/bin/env python3.12
# The contents of examples/vm_audit131.ny (round 88, part P): run under
# python3.12 (the language level is 3.12; 3.11 and 3.13 draw some marker
# lines differently), this script runs every program of the corpus below the
# way the test will - as a child process (CPython's own printer, Python/
# traceback.c) and in-process through lib/traceback's TracebackException
# (traceback.py) - and writes the test with what python3.12 printed and the
# positions it gave, so the checks compare Nython with CPython:
#
#     python3.12 tools/vm_audit131_spec.py
#
# The test passes under python3.12 too (`python3.12 examples/vm_audit131.ny`);
# the Nython-only checks (the footer, -X ny_tb_values) are skipped there.
import os
import sys
import subprocess
import tempfile
import traceback

if sys.version_info[:2] != (3, 12):
    sys.exit("run this with python3.12 (the language level the expectations are taken from)")

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

# ── the corpus: (name, program) - each ends with an uncaught exception ───────
# Programs a .py file Nython runs as Python-language source; every message
# is one both engines spell as CPython does (the positions are the subject).
C = []
def case(name, src):
    C.append((name, src))

# binary operators of every kind
for op in ["+", "-", "*", "/", "//", "%", "**", "<<", ">>", "&", "|", "^", "@"]:
    case("binop " + op, "def f(a, b):\n    return a " + op + " b\nf(1, None)\n")
case("binop spaced", "def f(a):\n    return a  //  None\nf(1)\n")
case("binop tight", "def f(a):\n    return a**None\nf(1)\n")
case("binop left nested", "def f(d):\n    return d[\"a\"][\"b\"] + 1\nf({\"a\": {\"b\": None}})\n")
case("binop right nested", "def f(x):\n    return 1 + x.y\nclass O:\n    y = None\nf(O())\n")
case("binop chain", "def f(a, b, c):\n    return a + b + c\nf(1, 2, None)\n")
case("binop chain first", "def f(a, b, c):\n    return a * b + c\nf(None, 2, 3)\n")
case("binop parens", "def f(a, b, c):\n    return (a + b) * c\nf(1, 2, None)\n")
case("binop parens right", "def f(a, b, c):\n    return a * (b - c)\nf(2, None, 1)\n")
case("compare lt", "def f(a, b):\n    return a < b\nf(1, \"x\")\n")
case("compare ge", "def f(a, b):\n    return a >= b\nf([], 1)\n")
case("compare in", "def f(a, b):\n    return a in b\nf(1, 2)\n")
case("zero division", "def f(a):\n    return 10 / a\nf(0)\n")
case("zero modulo", "def f(a):\n    x = 7\n    return x % a\nf(0)\n")
case("zero floordiv statement", "x = 0\ny = 5 // x\n")
case("unary minus", "def f(a):\n    return -a\nf(None)\n")
case("unary invert", "def f(a):\n    return ~a + 1\nf(\"s\")\n")
case("augmented", "def f(a):\n    a += None\n    return a\nf(1)\n")
case("augmented attr", "class O:\n    n = 1\ndef f(o):\n    o.n -= \"x\"\nf(O())\n")
# subscripts
case("subscript key", "def f(d):\n    return d[\"k\"]\nf({})\n")
case("subscript spaced", "def f(d):\n    return d [ 'k' ]\nf({})\n")
case("subscript index", "def f(xs):\n    return xs[5]\nf([1, 2])\n")
case("subscript nested", "def f(m):\n    return m[0][3]\nf([[1]])\n")
case("subscript nested key", "def f(d):\n    return d[\"a\"][\"b\"][\"c\"]\nf({\"a\": {\"b\": {}}})\n")
case("subscript of None", "def f(x):\n    return x[0]\nf(None)\n")
case("subscript in expr", "def f(d):\n    return 1 + d[\"x\"] * 2\nf({})\n")
case("subscript tuple", "x = (1, 2)\ny = x[5]\n")
case("subscript expr index", "def f(xs, i):\n    return xs[i + 1]\nf([1], 0)\n")
case("subscript store", "def f(t):\n    t[0] = 1\nf((1, 2))\n")
# attribute access
case("attribute of None", "def g(o):\n    return o.attr.other\ng(None)\n")
case("attribute second", "class O:\n    attr = None\ndef g(o):\n    return o.attr.other\ng(O())\n")
case("attribute store", "def g(o):\n    o.x = 1\ng(None)\n")
case("attribute in call", "def g(o):\n    return len(o.items)\ng(None)\n")
case("method of None", "def g(o):\n    return o.run(1, 2)\ng(None)\n")
case("method missing", "def g(s):\n    return s.nosuch()\ng(\"text\")\n")
case("attribute whole line", "def f(a):\n    a.x\nf(1)\n")
# calls
case("call in return", "def g():\n    raise ValueError(1)\ndef f():\n    return g()\nf()\n")
case("call statement", "def g():\n    raise ValueError(1)\ndef f():\n    g()\nf()\n")
case("call nested arg", "def g(x):\n    raise KeyError(x)\ndef f():\n    return str(g(5))\nf()\n")
case("call in binop", "def k():\n    raise ValueError(\"bad\")\ndef m():\n    v = k() + 1\n    return v\nm()\n")
case("call builtin", "import math\ndef g(a):\n    return math.sqrt(a)\ng(-1)\n")
case("call len", "def g(a):\n    return 1 + len(a)\ng(5)\n")
case("call int", "def g(s):\n    return int(s) * 2\ng(\"xyz\")\n")
case("call not callable", "def g(f):\n    return f(1)\ng(None)\n")
case("call method raises", "class C:\n    def m(self, x):\n        return x / 0\ndef g(c):\n    return c.m(1)\ng(C())\n")
case("call kwargs", "def h(a, b=1):\n    return a + b\ndef g():\n    return h(1, b=\"x\")\ng()\n")
case("call deep", "def a(n):\n    return b(n) + 1\ndef b(n):\n    return c(n) * 2\ndef c(n):\n    return n[0]\na(5)\n")
case("raise statement", "def f():\n    raise ValueError(\"bad value\")\nf()\n")
case("raise in expression stmt", "def f(x):\n    if x:\n        raise TypeError(\"x is \" + str(x))\nf(3)\n")
case("assert", "def f(x):\n    assert x > 1, \"too small\"\nf(0)\n")
case("recursion repeated", "def r(n):\n    if n == 0:\n        return 1 + None\n    return r(n - 1)\nr(6)\n")
# comprehensions, generators and lambdas
case("list comprehension", "def f(xs):\n    return [1 / x for x in xs]\nprint(f([1, 0]))\n")
case("dict comprehension", "def f(xs):\n    return {x: x[0] for x in xs}\nf([1])\n")
case("set comprehension", "def f(xs):\n    return {x + 1 for x in xs}\nf([None])\n")
case("generator expression", "def f(xs):\n    return sum(1 / x for x in xs)\nf([1, 0])\n")
case("generator function", "def gen(xs):\n    for x in xs:\n        yield x * None\ndef f():\n    return list(gen([1]))\nf()\n")
case("lambda", "g = (lambda x: x.foo)\nval = g(None)\n")
case("lambda key", "def f(xs):\n    return sorted(xs, key=lambda x: x[1])\nf([(1,), (2, 3)])\n")
case("lambda arg", "f = lambda a, b: a + b\nprint(f(1, \"2\"))\n")
# multi-line expressions
case("multi-line call", "def h(a, b):\n    return a + b\nr = h(1,\n      \"x\")\n")
case("multi-line binop", "def f(a):\n    return (a +\n            None)\nf(1)\n")
case("multi-line binop comment", "def f(a):\n    return (a # c\n     + None)\nf(1)\n")
case("multi-line second line", "def f(a):\n    return max(1,\n               a + None)\nf(1)\n")
case("multi-line subscript", "def f(d):\n    return d[\n        \"k\"]\nf({})\n")
case("multi-line method chain", "def f(s):\n    return (s\n            .upper()\n            .nosuch())\nf(\"a\")\n")
case("multi-line dict arg", "def f(d):\n    return g({\n        \"a\": d[\"x\"],\n    })\ndef g(x):\n    return x\nf({})\n")
# unicode and tabs
case("unicode string before", "def f(a):\n    x = '\u6f22\u5b57\u6f22\u5b57'; return a + None\nf(1)\n")
case("unicode identifier", "def f(\u6f22\u5b57):\n    return \u6f22\u5b57 + None\nf(1)\n")
case("unicode accented", "def f(caf\u00e9):\n    return caf\u00e9 * None\nf(1)\n")
case("unicode in segment", "def f(d):\n    return d['\u00e9t\u00e9'] + 1\nf({'\u00e9t\u00e9': None})\n")
case("emoji string", "def f(a):\n    s = '\U0001F600\U0001F600'\n    return s + a\nf(1)\n")
case("tab indented", "def f(a):\n\treturn a + None\nf(1)\n")
case("tab inside", "def f(a):\n    return\ta  +\tNone\nf(1)\n")
case("trailing spaces", "def f(a):\n    return a + None   \nf(1)\n")
case("no final newline", "def f(a):\n    return a + None\nf(1)")
# statements
case("unpack", "def g(a):\n    x, y = a\ng(5)\n")
case("unpack count", "def g(a):\n    x, y = a\ng([1, 2, 3])\n")
case("for over int", "def f(n):\n    for x in n:\n        pass\nf(5)\n")
case("name error", "def f():\n    return undefined_thing_xyz + 1\nf()\n")
case("class body", "class C:\n    x = 1 + None\n")
case("method chain", "class C:\n    def m(self):\n        return self.n.bit_length()\n    n = None\nC().m()\n")
case("module level", "a = 1\nb = a + \"x\"\n")
case("with statement", "def f():\n    with open(\"/nonexistent/x\") as fh:\n        return fh.read()\nf()\n")
# chained exceptions
case("chained from", "def f(d):\n    try:\n        return d[\"k\"]\n    except KeyError as e:\n        raise ValueError(\"no k\") from e\nf({})\n")
case("chained during", "def f(d):\n    try:\n        return d[\"k\"]\n    except KeyError:\n        return 1 / 0\nf({})\n")

# the library's printers - unittest, logging, doctest, sys.excepthook,
# traceback.print_exc - each a program run as a child (stdout and stderr)
LIB = {}
LIB["unittest"] = (
    "import unittest\n"
    "def helper(d):\n"
    "    return d[\"a\"][\"b\"] + 1\n"
    "class T(unittest.TestCase):\n"
    "    def test_error(self):\n"
    "        helper({\"a\": {\"b\": None}})\n"
    "    def test_fail(self):\n"
    "        self.assertEqual([1, 2, 3], [1, 2, 4])\n"
    "    def test_ok(self):\n"
    "        self.assertTrue(True)\n"
    "if __name__ == \"__main__\":\n"
    "    unittest.main()\n")
LIB["logging exc_info"] = (
    "import logging, sys\n"
    "logging.basicConfig(stream=sys.stdout, format=\"%(levelname)s:%(message)s\")\n"
    "def f(d):\n"
    "    return d[\"k\"] * 2\n"
    "try:\n"
    "    f({})\n"
    "except KeyError:\n"
    "    logging.exception(\"failed\")\n")
LIB["doctest"] = (
    "def f(d):\n"
    "    \"\"\"\n"
    "    >>> f({\"a\": {\"b\": None}})\n"
    "    2\n"
    "    \"\"\"\n"
    "    return d[\"a\"][\"b\"] + 1\n"
    "if __name__ == \"__main__\":\n"
    "    import doctest\n"
    "    doctest.testmod()\n")
LIB["sys.excepthook"] = (
    "import sys\n"
    "def f(a):\n"
    "    return a + None\n"
    "try:\n"
    "    f(1)\n"
    "except TypeError:\n"
    "    sys.excepthook(*sys.exc_info())\n"
    "print(\"after\")\n")
LIB["traceback.print_exc"] = (
    "import traceback\n"
    "def f(a):\n"
    "    return [a][3]\n"
    "try:\n"
    "    f(1)\n"
    "except IndexError:\n"
    "    traceback.print_exc()\n")
LIB["print_stack / extract_stack"] = (
    "import traceback\n"
    "def g():\n"
    "    traceback.print_stack(limit=2)\n"
    "    s = traceback.extract_stack()[-1]\n"
    "    print(s.lineno, s.end_lineno, s.colno, s.end_colno)\n"
    "def f():\n"
    "    return g() or 1\n"
    "f()\n")

# ── the test itself (written after the generated tables) ───────────────────
BODY_TEXT = r'''import os
import sys
import subprocess
import tempfile
import traceback
import inspect
import dis

NYTHON = sys.implementation.name == "nython"
CPY312 = (not NYTHON) and sys.version_info[:2] == (3, 12)
SHAPED = NYTHON or CPY312
VM = NYTHON and "--vm" in getattr(sys, "orig_argv", [])
WIN = sys.platform == "win32"
results = []

def check(name, got, want):
    results.append([name, repr(got) == repr(want), got, want])

def engine():
    return [sys.executable] + (["--vm"] if VM else [])

home = os.getcwd()
T = os.path.realpath(tempfile.mkdtemp(prefix="ny131_"))

def norm(s):
    s = s.replace("\r\n", "\n")
    for d in [T + os.sep, T + "/"]:
        s = s.replace(d, "<D>/")
    return s.replace(T, "<D>")

def tb_text(err):
    # Nython's report of an uncaught exception as CPython's: its own last
    # line ("[Nython] Uncaught exception - T: m", the VM's "[VMError] T: m")
    # as "T: m", the "  at file:line" footer left out (checked below)
    out = []
    for ln in err.splitlines(True):
        if ln.startswith("[Nython] Uncaught exception \u2014 "):
            ln = ln[len("[Nython] Uncaught exception \u2014 "):]
        elif ln.startswith("\x1b[31m[VMError] "):
            ln = ln[len("\x1b[31m[VMError] "):].replace("\x1b[0m", "")
        elif NYTHON and ln.startswith("  at "):
            continue
        out.append(ln)
    return "".join(out)

def child(args, env=None, cwd=None):
    e = dict(os.environ)
    e.pop("NY_TB_VALUES", None)
    e.pop("PYTHONNODEBUGRANGES", None)
    if env:
        e.update(env)
    r = subprocess.run(engine() + args, cwd=cwd or T, capture_output=True, env=e, timeout=120)
    return [r.returncode, r.stdout.decode("utf-8", "replace").replace("\r\n", "\n"),
            r.stderr.decode("utf-8", "replace").replace("\r\n", "\n")]

def run_case(path, src):
    code = compile(src, path, "exec")
    ns = {"__name__": "__main__"}
    try:
        exec(code, ns)
    except BaseException as e:
        return e
    return None

# ── the corpus: printed tracebacks, FrameSummary spans, co_positions ─────────
paths = {}
if SHAPED:
    for i, (name, src) in enumerate(CORPUS):
        fn = "c%03d.py" % i
        p = os.path.join(T, fn)
        paths[name] = p
        with open(p, "w", encoding="utf-8") as f:
            f.write(src)
        r = child([fn])
        check("uncaught: " + name, tb_text(norm(r[2])), CHILD[name])
        e = run_case(p, src)
        if e is None:
            check("raised: " + name, None, "an exception")
            continue
        tb = e.__traceback__.tb_next
        check("format_exception: " + name, norm("".join(traceback.format_exception(type(e), e, tb))), INPROC[name])
        check("extract_tb spans: " + name, [(fs.lineno, fs.end_lineno, fs.colno, fs.end_colno) for fs in traceback.extract_tb(tb)], SPANS[name])
        last = tb
        while last is not None and last.tb_next is not None:
            last = last.tb_next
        pos = None
        if last is not None and last.tb_lasti >= 0:
            ps = list(last.tb_frame.f_code.co_positions())
            if last.tb_lasti // 2 < len(ps):
                pos = tuple(ps[last.tb_lasti // 2])
        check("co_positions()[tb_lasti // 2]: " + name, pos, LASTI_POS[name])
        e = None
        tb = None
        last = None

    # the same program as a Nython-language file: the same positions
    if NYTHON:
        for name in ["binop left nested", "subscript key", "attribute of None", "call in binop", "multi-line binop", "unicode identifier"]:
            i = [n for n, s in CORPUS].index(name)
            src = CORPUS[i][1]
            fn = "n%03d.ny" % i
            with open(os.path.join(T, fn), "w", encoding="utf-8") as f:
                f.write(src)
            r = child([fn])
            check("uncaught, a .ny file: " + name, tb_text(norm(r[2])), CHILD[name].replace("c%03d.py" % i, fn))

# ── the library's printers (unittest, logging, doctest, sys.excepthook ...) ─
import re
_LIB_OWN = re.compile(r'^( *)File "[^"\n]*doctest\.(?:py|ny)", line \d+, in [^\n]*\n(?:\1  [^\n]*\n)*?(?=\1File|\1[A-Za-z]|$)', re.M)
def libnorm(s):
    # the run time of unittest's summary; doctest's own frames (its
    # exec of the example: CPython's doctest.py, Nython's lib/doctest.ny)
    s = re.sub(r"Ran (\d+) tests? in [0-9.]+s", r"Ran \1 tests in <t>s", s)
    return _LIB_OWN.sub("", s)
if SHAPED:
    for k, name in enumerate(LIB_RUNS):
        fn = "lib%02d.py" % k
        with open(os.path.join(T, fn), "w", encoding="utf-8") as f:
            f.write(LIB_SRC[name])
        r = child([fn])
        check("the library's printer: " + name, [libnorm(norm(r[1])), libnorm(tb_text(norm(r[2])))], LIB_RUNS[name])

# ── code objects ─────────────────────────────────────────────────────────────
def well_formed(code):
    ps = list(code.co_positions())
    ok = len(ps) > 0
    for p in ps:
        ok = ok and isinstance(p, tuple) and len(p) == 4
        for v in p:
            ok = ok and (v is None or type(v) is int)
    ls = list(code.co_lines())
    at = 0
    for st, en, ln in ls:
        ok = ok and st == at and en > st and (ln is None or type(ln) is int)
        at = en
    ok = ok and at == 2 * len(ps) and isinstance(code.co_linetable, bytes)
    return ok

def f1(a, b):
    return a[b] + 1
c = f1.__code__
check("a function's co_positions() / co_lines() / co_linetable", well_formed(c), True)
check("co_firstlineno is the def line", c.co_firstlineno, f1.__code__.co_firstlineno)
P1 = set(c.co_positions())
L1 = c.co_firstlineno + 1
check("the subscript's span is a position", (L1, L1, 11, 15) in P1, True)
check("the binary operation's span is a position", (L1, L1, 11, 19) in P1, True)
check("the operands' spans", [(L1, L1, 11, 12) in P1, (L1, L1, 13, 14) in P1, (L1, L1, 18, 19) in P1], [True, True, True])
check("co_lines() name the body's line", L1 in [ln for st, en, ln in c.co_lines()], True)

lam = lambda x: x.foo + 1
check("a lambda's positions", well_formed(lam.__code__), True)
LL = lam.__code__.co_firstlineno
check("... the attribute's span", (LL, LL, 16, 21) in set(lam.__code__.co_positions()), True)

def gen(xs):
    for x in xs:
        yield x * 2
g = gen([1])
check("a generator's code (gi_code)", well_formed(g.gi_code), True)
GL = gen.__code__.co_firstlineno + 2
check("... the yield's operand", (GL, GL, 14, 19) in set(g.gi_code.co_positions()), True)
g.close()

ge = (y + 1 for y in [1])
check("a generator expression's code", well_formed(ge.gi_code), True)
ge.close()

fc = sys._getframe().f_code
check("the module's code (frame.f_code)", well_formed(fc), True)
check("... its co_name", fc.co_name, "<module>")

class K:
    kf = sys._getframe().f_code
check("a class body's code", well_formed(K.kf), True)

cc = compile("a + b * c", "<s>", "eval")
check("a compile() result's positions", (1, 1, 4, 9) in set(cc.co_positions()), True)
check("... the whole expression", (1, 1, 0, 9) in set(cc.co_positions()), True)
cx = compile("x = 1\ny = x[0]\n", "<s>", "exec")
check("... over two lines", [(1 in [l for s, e, l in cx.co_lines()]), (2 in [l for s, e, l in cx.co_lines()])], [True, True])

def f_lasti():
    fr = sys._getframe()
    return [fr.f_lasti, fr.f_lineno, fr.f_code]
la = f_lasti()
lp = list(la[2].co_positions())
check("f_lasti is an instruction of the frame's line", la[0] >= 0 and la[0] // 2 < len(lp) and lp[la[0] // 2][0] == la[1], True)

def f_tb():
    try:
        return {}["missing"]
    except KeyError as e:
        return e.__traceback__
tb = f_tb()
TL = f_tb.__code__.co_firstlineno + 2
check("tb_lasti locates the failing subscript", list(tb.tb_frame.f_code.co_positions())[tb.tb_lasti // 2], (TL, TL, 15, 28))
check("tb_lineno", tb.tb_lineno, TL)

# ── dis and inspect ─────────────────────────────────────────────────────────
check("dis.Positions", [dis.Positions(1, 2, 3, 4).lineno, dis.Positions(1, 2, 3, 4).end_col_offset], [1, 4])
ins = list(dis.get_instructions(f1))
check("dis.Instruction.positions", all(isinstance(i.positions, dis.Positions) for i in ins), True)
check("... one locates the binary operation", any(tuple(i.positions) == (L1, L1, 11, 19) for i in ins), True)
check("... and the subscript", any(tuple(i.positions) == (L1, L1, 11, 15) for i in ins), True)

def f_info():
    return inspect.getframeinfo(sys._getframe())
fi = f_info()
check("inspect.getframeinfo().positions", [type(fi.positions).__name__, fi.positions.lineno == fi.lineno], ["Positions", True])
ti = inspect.getframeinfo(tb)
check("inspect.Traceback.positions", [type(ti).__name__, tuple(ti.positions)], ["Traceback", (TL, TL, 15, 28)])
check("... its lineno", ti.lineno, TL)
check("inspect.getframeinfo of a traceback: the line", ti.code_context, ["        return {}[\"missing\"]\n"])
tb = None

# ── -X no_debug_ranges / PYTHONNODEBUGRANGES ────────────────────────────────
if SHAPED:
    for name in NDR:
        i = [n for n, s in CORPUS].index(name)
        fn = "c%03d.py" % i
        r1 = child(["-X", "no_debug_ranges", fn])
        r2 = child([fn], env={"PYTHONNODEBUGRANGES": "1"})
        check("-X no_debug_ranges: " + name, [tb_text(norm(r1[2])), tb_text(norm(r2[2]))], NDR[name])
    with open(os.path.join(T, "ndr.py"), "w") as f:
        f.write("def f(a, b):\n    return a[b] + 1\nprint([p[2:] for p in f.__code__.co_positions()][-3:])\n")
    check("-X no_debug_ranges: co_positions() has no columns", child(["-X", "no_debug_ranges", "ndr.py"])[1], NDR_POSITIONS)
    with open(os.path.join(T, "xo.py"), "w") as f:
        f.write("import sys\nprint(sys._xoptions)\n")
    check("sys._xoptions", child(["-X", "no_debug_ranges", "-X", "a=b", "xo.py"])[1], "{'no_debug_ranges': True, 'a': 'b'}\n")

# ── __file__ ─────────────────────────────────────────────────────────────────
os.makedirs(os.path.join(T, "sub"), exist_ok=True)
with open(os.path.join(T, "sub", "main1.py"), "w") as f:
    f.write("import sys\nimport modx\nprint(__file__)\nprint(sys.argv[0])\nprint(sys.path[0])\nprint(modx.__file__)\n")
with open(os.path.join(T, "sub", "modx.py"), "w") as f:
    f.write("X = 1\n")
def abs_as_cpython(cwd, p):
    # CPython's _Py_abspath: the working directory joined, not normalised
    # (GetFullPathName's on Windows)
    if WIN:
        return os.path.abspath(os.path.join(cwd, p))
    return p if p.startswith("/") else cwd + "/" + p
for arg in [os.path.join("sub", "main1.py"), "./sub/../sub/main1.py"]:
    r = child([arg])
    want_dir = os.path.join(T, "sub")
    check("__file__, argv[0], path[0], a module's __file__: " + arg, r[1].splitlines(),
          [abs_as_cpython(T, arg), arg, want_dir, os.path.join(want_dir, "modx.py")])
r = child(["main1.py"], cwd=os.path.join(T, "sub"))
check("... run from its own directory", r[1].splitlines(),
      [os.path.join(T, "sub", "main1.py"), "main1.py", os.path.join(T, "sub"), os.path.join(T, "sub", "modx.py")])
r = child(["-c", "import modx; print(modx.__file__)"], cwd=os.path.join(T, "sub"))
check("-c: a module beside the working directory", r[1], os.path.join(T, "sub", "modx.py") + "\n")

# ── the footer names the program's frame (the interpreter's own report; the
# VM's "[VMError]" line has none) ─────────────────────────────────────────────
def footer(err):
    return [l for l in err.splitlines() if l.startswith("  at ")]
if NYTHON:
    FT = not VM
    with open(os.path.join(T, "ft1.py"), "w") as f:
        f.write("x = 1\nfh = open('/nonexistent/dir/f.txt')\n")
    r = child(["ft1.py"])
    check("footer: an error raised in the prelude's open()", footer(r[2]), ["  at " + os.path.join(T, "ft1.py") + ":2"] if FT else [])
    with open(os.path.join(T, "ft2.py"), "w") as f:
        f.write("def f(n):\n    return sorted(n, key=lambda v: v.k)\nf([1, 2])\n")
    r = child(["ft2.py"])
    check("footer: the innermost frame of the program", footer(r[2]), ["  at " + os.path.join(T, "ft2.py") + ":2"] if FT else [])
    with open(os.path.join(T, "ft3.py"), "w") as f:
        f.write("import json\njson.loads('{bad')\n")
    r = child(["ft3.py"])
    check("footer: the program's line, past library frames", footer(r[2]), ["  at " + os.path.join(T, "ft3.py") + ":2"] if FT else [])
    check("footer: never the prelude's stdin", any(l.startswith("  at stdin:") for l in r[2].splitlines()), False)

# ── Nython's addition: the operands' values (-X ny_tb_values) ──────────────
VAL_SRC = 'def f(d):\n    return d["a"]["b"] + 1\nf({"a": {"b": None}})\n'
VAL_WANT = ('    return d["a"]["b"] + 1\n'
            '           ~~~~~~~~~~~~^~~\n'
            '           |             |\n'
            '           None          1\n')
def value_lines(err, after):
    # the source line `after` and what follows it up to the next entry
    ls = err.splitlines(True)
    for k, l in enumerate(ls):
        if l == after:
            out = [l]
            for m in ls[k + 1:]:
                if m.startswith("  File ") or not m.startswith("    "):
                    break
                out.append(m)
            return "".join(out)
    return None
if NYTHON:
    with open(os.path.join(T, "v1.py"), "w") as f:
        f.write(VAL_SRC)
    check("NY_TB_VALUES=1: the operands under the marker line", value_lines(child(["v1.py"], env={"NY_TB_VALUES": "1"})[2], '    return d["a"]["b"] + 1\n'), VAL_WANT)
    check("-X ny_tb_values: the same", value_lines(child(["-X", "ny_tb_values", "v1.py"])[2], '    return d["a"]["b"] + 1\n'), VAL_WANT)
    check("... off by default", value_lines(child(["v1.py"])[2], '    return d["a"]["b"] + 1\n'), '    return d["a"]["b"] + 1\n           ~~~~~~~~~~~~^~~\n')
    with open(os.path.join(T, "v2.py"), "w") as f:
        f.write("def f(a, b):\n    total = a\n    return total + b\nf(1, 'x')\n")
    check("a variable's value names it and where it was assigned", value_lines(child(["v2.py"], env={"NY_TB_VALUES": "1"})[2], "    return total + b\n"),
          "    return total + b\n"
          "           ~~~~~~^~~\n"
          "           |       |\n"
          "           |       b = 'x'  (parameter of f)\n"
          "           total = 1  (line 2)\n")
    with open(os.path.join(T, "v3.py"), "w") as f:
        f.write("def f(xs, i):\n    return xs[i]\nf(list(range(100)), 200)\n")
    check("a subscript's container and index; a long value abbreviated", value_lines(child(["v3.py"], env={"NY_TB_VALUES": "1"})[2], "    return xs[i]\n"),
          "    return xs[i]\n"
          "           ~~^^^\n"
          "           |  |\n"
          "           |  i = 200  (parameter of f)\n"
          "           xs = [0, 1, 2, 3, 4, 5, ...]  (parameter of f)\n")
    with open(os.path.join(T, "v4.py"), "w") as f:
        f.write("class O:\n    pass\ndef f(o):\n    return o.missing.x\nf(O())\n")
    r = value_lines(child(["v4.py"], env={"NY_TB_VALUES": "1"})[2], "    return o.missing.x\n")
    check("an attribute's object", r is not None and "o = <__main__.O object at" in r and r.splitlines()[1] == "           ^^^^^^^^^", True)
    with open(os.path.join(T, "v5.py"), "w") as f:
        f.write("import traceback\ndef f(a):\n    return a - None\ntry:\n    f(5)\nexcept TypeError as e:\n"
                "    print(''.join(traceback.TracebackException.from_exception(e, show_values=True).format()), end='')\n"
                "    print('--')\n"
                "    print(''.join(traceback.TracebackException.from_exception(e, show_values=False).format()), end='')\n")
    r = child(["v5.py"], env={"NY_TB_VALUES": "1"})
    check("TracebackException(show_values=True)", value_lines(r[1].split("--")[0], "    return a - None\n"),
          "    return a - None\n"
          "           ~~^~~~~~\n"
          "           |   |\n"
          "           |   None\n"
          "           a = 5  (parameter of f)\n")
    check("... show_values=False", value_lines(r[1].split("--")[1], "    return a - None\n"), "    return a - None\n           ~~^~~~~~\n")
    with open(os.path.join(T, "v6.py"), "w") as f:
        f.write("def g(x):\n    return x.y\ncount = [0]\nclass P:\n    @property\n    def y(self):\n        count[0] += 1\n        raise AttributeError('y')\ntry:\n    g(P())\nexcept AttributeError:\n    pass\nprint(count[0])\n")
    check("capturing evaluates nothing again (no side effects)", child(["v6.py"], env={"NY_TB_VALUES": "1"})[1], "1\n")

os.chdir(home)
import shutil
shutil.rmtree(T, ignore_errors=True)

pass_n = 0
fail_n = 0
for r in results:
    if r[1]:
        pass_n += 1
    else:
        fail_n += 1
        print("FAIL " + r[0] + ": got " + repr(r[2]) + " want " + repr(r[3]))
if not SHAPED:
    print("(not python3.12: the CPython-shaped checks were skipped)")
print("Results: " + str(pass_n) + " passed, " + str(fail_n) + " failed")
if fail_n == 0:
    print("=== VM_AUDIT131 PASSED ===")
'''

# ── run them ─────────────────────────────────────────────────────────────────
D = tempfile.mkdtemp(prefix="ny131spec_")
def norm(s):
    return s.replace(D + os.sep, "<D>/").replace(D, "<D>")

child = {}
inproc = {}
spans = {}
lasti_pos = {}
for i, (name, src) in enumerate(C):
    fn = "c%03d.py" % i
    p = os.path.join(D, fn)
    with open(p, "w", encoding="utf-8") as f:
        f.write(src)
    r = subprocess.run([sys.executable, fn], cwd=D, capture_output=True)
    child[name] = norm(r.stderr.decode("utf-8"))
    # in-process: what the test's run_case() does
    code = compile(src, p, "exec")
    ns = {"__name__": "__main__"}
    e = None
    try:
        exec(code, ns)
    except BaseException as ex:
        e = ex
    tb = e.__traceback__.tb_next
    inproc[name] = norm("".join(traceback.format_exception(type(e), e, tb)))
    spans[name] = [(fs.lineno, fs.end_lineno, fs.colno, fs.end_colno) for fs in traceback.extract_tb(tb)]
    last = tb
    while last.tb_next is not None:
        last = last.tb_next
    pos = list(last.tb_frame.f_code.co_positions())[last.tb_lasti // 2]
    lasti_pos[name] = pos
    del e

# -X no_debug_ranges / PYTHONNODEBUGRANGES
ndr = {}
for name in ["binop left nested", "subscript key", "call in return", "multi-line call"]:
    i = [n for n, s in C].index(name)
    fn = "c%03d.py" % i
    r1 = subprocess.run([sys.executable, "-X", "no_debug_ranges", fn], cwd=D, capture_output=True)
    env = dict(os.environ)
    env["PYTHONNODEBUGRANGES"] = "1"
    r2 = subprocess.run([sys.executable, fn], cwd=D, capture_output=True, env=env)
    ndr[name] = [norm(r1.stderr.decode("utf-8")), norm(r2.stderr.decode("utf-8"))]
src_ndr = "def f(a, b):\n    return a[b] + 1\nprint([p[2:] for p in f.__code__.co_positions()][-3:])\n"
with open(os.path.join(D, "ndr.py"), "w") as f:
    f.write(src_ndr)
r = subprocess.run([sys.executable, "-X", "no_debug_ranges", "ndr.py"], cwd=D, capture_output=True, text=True)
ndr_positions = r.stdout

# the library's printers
import re
_LIB_OWN = re.compile(r'^( *)File "[^"\n]*doctest\.(?:py|ny)", line \d+, in [^\n]*\n(?:\1  [^\n]*\n)*?(?=\1File|\1[A-Za-z]|$)', re.M)
def libnorm(s):
    s = re.sub(r"Ran (\d+) tests? in [0-9.]+s", r"Ran \1 tests in <t>s", s)
    return _LIB_OWN.sub("", s)
lib_runs = {}
for k, name in enumerate(LIB):
    fn = "lib%02d.py" % k
    with open(os.path.join(D, fn), "w", encoding="utf-8") as f:
        f.write(LIB[name])
    r = subprocess.run([sys.executable, fn], cwd=D, capture_output=True)
    lib_runs[name] = [libnorm(norm(r.stdout.decode("utf-8"))), libnorm(norm(r.stderr.decode("utf-8")))]

import shutil
shutil.rmtree(D, ignore_errors=True)

HEADER = '''# nython: python    (the checks run under python3.12 too: Python's spelling and binding rule)
# vm_audit131.ny - round 88, part P: fine-grained error locations (PEP 657)
# and code positions (PEP 626) on both engines.
#
#   Tracebacks mark the failing expression under its source line as CPython
#   3.12 does - the C printer's rules for an uncaught exception, traceback.
#   py's for lib/traceback (TracebackException, format_exception,
#   print_exc, extract_tb's FrameSummary colno / end_colno / end_lineno):
#   "~~~^~~~" for a binary operation, "~~^^^^" for a subscript, "^^^^" for
#   the rest, none for a whole line, multi-line expressions, wide characters.
#   The corpus is a child process each (byte for byte, paths normalised) and
#   the same program in this process; the failing frame's
#   co_positions()[tb_lasti // 2] is CPython's span (Nython's instructions
#   are its own, the spans of the right expressions).
#   Code objects: co_positions(), co_lines() (PEP 626), co_linetable,
#   co_firstlineno for functions, lambdas, comprehensions, generators, class
#   bodies, modules and compile() results, frame.f_code, f_lasti, tb_lasti;
#   dis.Instruction.positions / dis.Positions; inspect.getframeinfo().
#   positions; inspect.Traceback. -X no_debug_ranges / PYTHONNODEBUGRANGES.
#   __file__ of the main script and of a module absolute (sys.argv[0] as
#   given, sys.path[0] the script's directory).
#   Nython-only: the "  at file:line" footer names the program's frame (not
#   the prelude's "stdin:1132"); -X ny_tb_values / NY_TB_VALUES=1 and
#   TracebackException(show_values=True) - the failing operation's operands
#   under the marker line (round 88's addition).
#
# Generated by tools/vm_audit131_spec.py from python3.12's output; the
# CPython-shaped checks pass under python3.12, the Nython-only ones are
# skipped there (and everything is skipped under another Python).
#
#     ./build/nython-cli examples/vm_audit131.ny
#     ./build/nython-cli --vm examples/vm_audit131.ny
#     python3.12 examples/vm_audit131.ny
'''

BODY = BODY_TEXT

out = [HEADER, "\n", "CORPUS = " + repr(C) + "\n\n",
       "CHILD = " + repr(child) + "\n\n",
       "INPROC = " + repr(inproc) + "\n\n",
       "SPANS = " + repr(spans) + "\n\n",
       "LASTI_POS = " + repr(lasti_pos) + "\n\n",
       "NDR = " + repr(ndr) + "\n\n",
       "NDR_POSITIONS = " + repr(ndr_positions) + "\n\n",
       "LIB_SRC = " + repr(LIB) + "\n\n",
       "LIB_RUNS = " + repr(lib_runs) + "\n\n",
       BODY]
dst = os.path.join(ROOT, "examples", "vm_audit131.ny")
with open(dst, "w", encoding="utf-8") as f:
    f.write("".join(out))
print("wrote", dst, len(C), "programs")
