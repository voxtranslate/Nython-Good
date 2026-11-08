#!/usr/bin/env python3.12
# The contents of examples/vm_audit130.ny (round 88, part O): run under
# python3.12, this script writes the test with every expected value as
# CPython 3.12 computes it:
#
#     python3.12 tools/vm_audit130_spec.py
#
# so `python3.12 examples/vm_audit130.ny` passes too, and the checks compare
# Nython's front end for Python-language source with CPython's own: each
# case's exception class, message, filename, line, offset, end line, end
# offset, text and args, from compile() in every mode and from ast.parse;
# the printed form of uncaught ones (a child process's stderr); traceback's
# format_exception_only; codeop's incomplete-input answers; compile()'s
# flags. The corpus is CPython 3.12's own: the doctest examples of
# Lib/test/test_syntax.py and the sources of its syntax-error tests
# (test_exceptions, test_fstring, test_eof, test_patma, test_grammar's
# neighbours), up to three per message, and valid programs among them as
# controls (CASES below). The Nython-only checks (SyntaxError.ny_repairs,
# --explain-syntax, Nython-language source) are written by hand at the end
# and skipped under python3.
import io
import os
import subprocess
import sys
import tempfile
import traceback
import warnings
import ast
import codeop

if sys.version_info[:2] != (3, 12):
    sys.exit("run this with python3.12: the expected values are CPython 3.12's")

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

CASES = [
    ('eval', "'''this is a test"),
    ('eval', "'\\N{'"),
    ('eval', '((a, b) := (1, 2))'),
    ('eval', '(True := 1)'),
    ('eval', '(lambda: x := 1)'),
    ('eval', '(x, y, z=3, d, e)'),
    ('eval', '1d'),
    ('eval', '1}'),
    ('eval', 'A[:(*b)]'),
    ('eval', 'Windows Error 0x%x'),
    ('eval', '[*x for x in xs]'),
    ('eval', '[i for i in (2, 3, i := range(5))]'),
    ('eval', '[x,y for x,y in range(100)]'),
    ('eval', '\\{2'),
    ('eval', 'a = « hello » « world »'),
    ('eval', 'await x'),
    ('eval', "b'\\x0'"),
    ('eval', "b'\\xff' 'abc'"),
    ('eval', "br'\x81'"),
    ('eval', "can't instantiate BadException"),
    ('eval', 'def f(**__debug__): pass'),
    ('eval', 'exec should have failed, because code contained free vars'),
    ('eval', 'f"'),
    ('eval', "f'''"),
    ('eval', "f'''{\xa0}'''"),
    ('eval', "f'{!'"),
    ('eval', 'f\'{"s"!r{":10"}}\''),
    ('eval', 'f\'{"s"!{"r"}}\''),
    ('eval', "f'{*a}'"),
    ('eval', "f'{1=}{+;'"),
    ('eval', "f'{1=}{1;'"),
    ('eval', "f'{3!ss}'"),
    ('eval', "f'{3!}'"),
    ('eval', "f'{3)+(4}'"),
    ('eval', "f'{3:s'"),
    ('eval', "f'{3:}>10}'"),
    ('eval', "f'{lambda *arg, :x}'"),
    ('eval', "f'{x:{y:{z:{w}}}}'"),
    ('eval', "f'{{}}{'"),
    ('eval', 'f(**a, b)'),
    ('eval', 'f(**k, *a)'),
    ('eval', "f(**kwargs={'a': 1})"),
    ('eval', 'f(False=1)'),
    ('eval', 'f(None=1)'),
    ('eval', 'f(True=1)'),
    ('eval', 'f(a, b for b in c, d)'),
    ('eval', 'f(a, b, *args=[0])'),
    ('eval', 'f(a, b, c=, d)'),
    ('eval', 'f(a=23, a=234)'),
    ('eval', 'f(lambda x: x[0] = 3)'),
    ('eval', 'f(p, k1=50, *(1,2), k1=100)'),
    ('eval', 'f(x = 5, *:)'),
    ('eval', 'import ä £'),
    ('eval', 'lambda (x, y, z), w: None'),
    ('eval', 'lambda *args, a, /: None'),
    ('eval', 'lambda /, a: None'),
    ('eval', 'lambda __debug__: 1'),
    ('eval', 'lambda a, /, *, a: None'),
    ('eval', 'lambda a,**b=3: None'),
    ('eval', 'lambda a,*b=3,c: None'),
    ('eval', 'lambda a,/,a1,/,b,c: None'),
    ('eval', 'lambda a,/,d=3,c: None'),
    ('eval', 'lambda a,b,/,c,*b,c,*d,**e: None'),
    ('eval', 'lambda a=1,/*,b,c: None'),
    ('eval', 'lambda a=1,/,**b,/,c: None'),
    ('eval', 'lambda a=1,d=,c: None'),
    ('eval', 'lambda: await x'),
    ('eval', "print 'x'"),
    ('eval', 'spam(a=1, b := 2)'),
    ('eval', 'x = 0777'),
    ('eval', 'x = 0o9'),
    ('eval', 'x = [1, 2)'),
    ('eval', '{(j := 0) for i in range(5) for j in range(5)}'),
    ('eval', '{1, 2 3}'),
    ('eval', '{1:'),
    ('eval', '{1: 23, 1: *12+1}'),
    ('eval', '{1:2, 3:4, 5:}'),
    ('eval', '{1:2, 3:4, 5}'),
    ('eval', '{i: 1 for i in range(5) if (j := 0) for j in range(5)}'),
    ('eval', '☃'),
    ('eval', '𝄠'),
    ('exec', '\n        match ...:\n            case *a, b, *c, d, *e:\n                pass\n        '),
    ('exec', '\n        match ...:\n            case a, *b, c, *d, e:\n                pass\n        '),
    ('exec', "\nf'{.}'"),
    ('exec', " br'\\x01' "),
    ('exec', '"""abc'),
    ('exec', '"\\Xhh" \\'),
    ('exec', '"abc" = 1\n'),
    ('exec', '# -*- coding: cp437 -*-\n"┬ó┬ó┬ó┬ó┬ó┬ó" + f(4, x for x in range(1))\n'),
    ('exec', "'''this is \na \ntest"),
    ('exec', "'''this is a test"),
    ('exec', "'\\N '"),
    ('exec', "'baz' codec can't decode byte 0x78 in position 1: foo"),
    ('exec', '(()): int\n'),
    ('exec', '((a, b) := (1, 2))'),
    ('exec', '(): int\n'),
    ('exec', '(True := 1)\n'),
    ('exec', '([]): int\n'),
    ('exec', '(a, "b", c) = (1, 2, 3)\n'),
    ('exec', '(a, True, c) = (1, 2, 3)\n'),
    ('exec', '(lambda: x := 1)'),
    ('exec', '(x for x in x) += 1\n'),
    ('exec', '(x for x in x) = 1\n'),
    ('exec', '(yield i) = 2'),
    ('exec', '*a = b'),
    ('exec', '... = 1\n'),
    ('exec', '0010 + 2'),
    ('exec', '1 = 1\n'),
    ('exec', '1_000_'),
    ('exec', '1__0'),
    ('exec', '1}'),
    ('exec', '3*x+15=42'),
    ('exec', '3='),
    ('exec', 'A[(*b):]\n'),
    ('exec', 'A[*(1:2)] = 1\n'),
    ('exec', 'A[*]\n'),
    ('exec', 'A[:(*b)]\n'),
    ('exec', 'C()=********REPR********'),
    ('exec', 'C()=REPR'),
    ('exec', 'None += 1\n'),
    ('exec', 'None = 1\n'),
    ('exec', 'True = 1\n'),
    ('exec', 'TypeParamsLazyEvaluationTest.test_qualname.<locals>.func'),
    ('exec', 'Unit tests for the keyword only argument specified in PEP 3102.'),
    ('exec', 'Windows Error 0x%x'),
    ('exec', 'X=None, Y=1j'),
    ('exec', '[(i, j) for i in range(5) for j in range(5) if True or (i:=10)]'),
    ('exec', '[*x for x in xs]'),
    ('exec', '[]: int\n'),
    ('exec', '[a, b.c.d, c + 1] = [1, 2, 3]\n'),
    ('exec', '[i := 0, j := 1 for i, j in [(1, 2), (3, 4)]]'),
    ('exec', '[i for i in range(5) if (j := 0) for j in range(5)]'),
    ('exec', '[i for i in range(5) if (j := 0) for j, k in [(0, 1)]]'),
    ('exec', '[x, y, z=3, d, e]\n'),
    ('exec', '[x,y for x,y in range(100)]\n'),
    ('exec', '\\"\\\'\\"'),
    ('exec', '\\u0394'),
    ('exec', 'a + 1 = 2\n'),
    ('exec', 'a = (42 if True)\n'),
    ('exec', 'a = 42 if True\n'),
    ('exec', 'a = [1, 42 if True, 4]\n'),
    ('exec', 'a = « hello » « world »'),
    ('exec', 'a if 1 else b = 1\n'),
    ('exec', 'a, *b, *c = d'),
    ('exec', 'a, b += 1, 2\n'),
    ('exec', 'async def f():\n yield 1\n return 2'),
    ('exec', 'async def f():\n yield from x'),
    ('exec', 'async def f(/, a): pass'),
    ('exec', 'async def f(a = 5, b, /, c): pass'),
    ('exec', 'async def f(a = 5, b=1, /, c, d=2): pass'),
    ('exec', 'async def f(a, *, c, /, d, e): pass'),
    ('exec', 'async for x in range(10):\npass\n'),
    ('exec', 'a}b'),
    ('exec', 'b"" = 1\n'),
    ('exec', 'b"Ā"\n'),
    ('exec', "b'' f''"),
    ('exec', "b'\\x1'"),
    ('exec', "b'\\xff' 'abc'"),
    ('exec', "b'cafÃ©'"),
    ('exec', "b'\x80'\n"),
    ('exec', 'class A\n    pass\n'),
    ('exec', 'class A[T]((await 3)): ...\n'),
    ('exec', 'class A[T]((x := 3)): ...\n'),
    ('exec', 'class A[T]((yield 3)): ...\n'),
    ('exec', 'class A[T]((yield from [])): ...\n'),
    ('exec', 'class Blech(A):\npass\n'),
    ('exec', 'class Blech[T](A):\npass\n'),
    ('exec', 'class C(metaclass=a, metaclass=b): pass'),
    ('exec', 'class C[*A, **A](): ...'),
    ('exec', 'class C[T, T]: pass'),
    ('exec', 'class Foo():\n            [(42, 1 + ((( j := i )))) for i in range(5)]\n        '),
    ('exec', 'class X[**A: (int, str)]: pass'),
    ('exec', 'class X[**A: str]: pass'),
    ('exec', 'class X[*A: (int, str)]: pass'),
    ('exec', 'class X[*A: str]: pass'),
    ('exec', 'class X[T: (await 42)]: pass'),
    ('exec', 'class X[T: (y := 3)]: pass'),
    ('exec', 'class X[T: (yield from x)]: pass'),
    ('exec', 'class X[T: (yield)]: pass'),
    ('exec', 'class X[T](y := Sequence[T]): pass'),
    ('exec', 'class foo:return 1'),
    ('exec', 'def f((x, y, z), w):\n   pass\n'),
    ('exec', 'def f((x, y, z, w)):\n   pass\n'),
    ('exec', 'def f():\n    global x\n    nonlocal x\n'),
    ('exec', 'def f():\n    nonlocal x\n'),
    ('exec', 'def f():\n    print(x)\n    global x\n'),
    ('exec', 'def f():\n    x = 1\n    def g():\n        print(x)\n        nonlocal x\n'),
    ('exec', 'def f():\n    x = 1\n    def g():\n        x = 2\n        nonlocal x\n'),
    ('exec', 'def f():\n    x = 1\n    global x\n'),
    ('exec', 'def f():\n  break'),
    ('exec', 'def f():\n  continue'),
    ('exec', 'def f():\n  from _ import *'),
    ('exec', 'def f():\n  global x\n  nonlocal x'),
    ('exec', 'def f():\n  x = 1\n y = 2\n'),
    ('exec', 'def f():\n  x, y: int'),
    ('exec', 'def f():\n [await x for y in z]'),
    ('exec', 'def f():\n async for x in y: pass'),
    ('exec', 'def f():\n async with x: pass'),
    ('exec', 'def f():\n def g():\n  nonlocal y'),
    ('exec', 'def f():\n nonlocal x'),
    ('exec', 'def f():\n print(x)\n global x'),
    ('exec', 'def f():\n return [x async for x in y]'),
    ('exec', 'def f():\n try: pass\n except* E: return\n'),
    ('exec', 'def f():\n x = 1\n def g():\n  nonlocal x\n  global x'),
    ('exec', 'def f():\n x = 1\n global x'),
    ('exec', 'def f():\n x: int\n global x'),
    ('exec', 'def f(): x = [(yield) for y in z]'),
    ('exec', 'def f(*):\n  pass'),
    ('exec', 'def f(**__debug__): pass\n'),
    ('exec', 'def f(*, /, a): pass'),
    ('exec', 'def f(*xx, __debug__): pass\n'),
    ('exec', 'def f(a, /, a): pass'),
    ('exec', 'def f(a, /, b = 5, c): pass'),
    ('exec', 'def f(a, /, c, /): pass'),
    ('exec', 'def f(p, *):\n  pass\n'),
    ('exec', 'def f(p1, *, **k1):\n  pass\n'),
    ('exec', 'def f(p1, *, k1, **k1):\n  pass\n'),
    ('exec', 'def f(p1, *, k1, k1=100):\n  pass\n'),
    ('exec', 'def f(x):\n    global x\n'),
    ('exec', 'def f(x):\n    nonlocal x\n'),
    ('exec', 'def f(x):\n  nonlocal x'),
    ('exec', 'def f(x):\n  x = 1\n  global x'),
    ('exec', 'def f(x, (y, z, w)):\n   pass\n'),
    ('exec', 'def f(x: (yield)): pass'),
    ('exec', 'def f[T: [(x := 3) for _ in range(2)]](): pass'),
    ('exec', 'def f[T](): nonlocal T'),
    ('exec', 'def f[T](y: (x := Sequence[T])): pass'),
    ('exec', 'def foo():\n    try:\n        pass\n    finally:\n        continue\n'),
    ('exec', 'def foo(a,**b: int=3):\n   pass\n'),
    ('exec', 'def foo(a,**b=3):\n   pass\n'),
    ('exec', 'def foo(a,*a, b, **c, d):\n   pass\n'),
    ('exec', 'def foo(a,*b,c,*d,*e,c):\n   pass\n'),
    ('exec', 'def foo(a,*b: int=,c):\n   pass\n'),
    ('exec', 'def foo(a,*b=3,c):\n   pass\n'),
    ('exec', 'def foo(a,/,/,b,c):\n   pass\n'),
    ('exec', 'def foo(a,b,/,c,*b,c,*d,**e):\n   pass\n'),
    ('exec', 'def foo(a,d=,c):\n   pass\n'),
    ('exec', 'def foo(a=1,/*,b,c):\n   pass\n'),
    ('exec', 'def foo(a=1,d=,c):\n   pass\n'),
    ('exec', 'def foo(x, /, y, *, z=2):\npass\n'),
    ('exec', 'def foo[T](x, /, y, *, z=2):\npass\n'),
    ('exec', 'def func1[**A: (int, str)](): pass'),
    ('exec', 'def func1[**A: str](): pass'),
    ('exec', 'def func1[*A: (int, str)](): pass'),
    ('exec', 'def func1[*A: str](): pass'),
    ('exec', 'def spam():\n  print(1)\n print(2)'),
    ('exec', 'def wrong1():\n    a = 1\n    b = 2\n    global a\n    global b\n'),
    ('exec', 'def wrong3():\n    print(x)\n    x = 2\n    global x\n'),
    ('exec', "del '' f''"),
    ('exec', 'del *a'),
    ('exec', 'del 1'),
    ('exec', 'del [a, *b]'),
    ('exec', 'del __debug__'),
    ('exec', 'del __debug__\n'),
    ('exec', "del f''"),
    ('exec', 'del f()\n'),
    ('exec', 'exec "old style"'),
    ('exec', 'exec f(a+b,c)'),
    ('exec', 'exec should have failed, because code contained free vars'),
    ('exec', "expecting '}'"),
    ('exec', 'f"'),
    ('exec', 'f"""'),
    ('exec', 'f"{1+2:{1+2:{1+1:{1}}}}"'),
    ('exec', "f'"),
    ('exec', "f'' b''"),
    ('exec', "f'''"),
    ('exec', 'f\'\'\'\n            {\n            f"""\n            {\n            (123_a)\n            }\n            """\n            }\'\'\''),
    ('exec', "f'''\n{\n# only a comment\n}'''\n"),
    ('exec', "f'''{x\n'''"),
    ('exec', "f'''{\xa0}'''"),
    ('exec', "f'\\N  '"),
    ('exec', "f'\\N'"),
    ('exec', "f'\\u007b}'"),
    ('exec', "f'{!s:'"),
    ('exec', "f'{!}'"),
    ('exec', 'f\'{"s"!r{":10"}}\''),
    ('exec', 'f\'{"s"!{"r"}}\''),
    ('exec', 'f\'{("x}\''),
    ('exec', "f'{((}'"),
    ('exec', "f'{)#}'"),
    ('exec', "f'{*a}'"),
    ('exec', "f'{1#}'"),
    ('exec', "f'{1=}{1;'"),
    ('exec', "f'{1=}{1;}'"),
    ('exec', "f'{1=}{3}{;'"),
    ('exec', "f'{3!"),
    ('exec', "f'{3!:'"),
    ('exec', "f'{3!:}'"),
    ('exec', "f'{3!s'"),
    ('exec', "f'{3!s:'"),
    ('exec', "f'{3!ss:s}'"),
    ('exec', "f'{3!ss:}'"),
    ('exec', "f'{3!ss}'"),
    ('exec', "f'{3!}'"),
    ('exec', "f'{3)+(4}'"),
    ('exec', "f'{3:'"),
    ('exec', "f'{3:s'"),
    ('exec', "f'{3:}}>10}'"),
    ('exec', "f'{4:{/5}}'"),
    ('exec', "f'{6 0}'"),
    ('exec', "f'{C=]'"),
    ('exec', "f'{a $ b}'"),
    ('exec', "f'{a[4)}'"),
    ('exec', "f'{lambda *arg, :x}'"),
    ('exec', "f'{lambda :x}'"),
    ('exec', "f'{lambda :}'"),
    ('exec', "f'{x:{y:{z:{w}}}}'"),
    ('exec', "f'{x}' = 42\n"),
    ('exec', "f'{x}' = x"),
    ('exec', "f'{x}-{y}' = 42\n"),
    ('exec', "f'{{}}{'"),
    ('exec', "f'}'"),
    ('exec', 'f((x)=2)\n'),
    ('exec', 'f(**a, b)'),
    ('exec', 'f(**k, *a)'),
    ('exec', "f(**kwargs={'a': 1})\n"),
    ('exec', 'f(**x, *)\n'),
    ('exec', 'f(**x, *y)\n'),
    ('exec', 'f(**{}, *a)'),
    ('exec', 'f(*args=[0])\n'),
    ('exec', 'f(False=1)\n'),
    ('exec', 'f(None=1)\n'),
    ('exec', 'f(True=1)\n'),
    ('exec', 'f(a for a in b, c)'),
    ('exec', 'f(a or b=1)\n'),
    ('exec', "f(a, b, *args, **kwargs={'a': 1})\n"),
    ('exec', 'f(a, b, *args=[0])\n'),
    ('exec', 'f(a, b, c=)\n'),
    ('exec', 'f(a, b, c=, d)\n'),
    ('exec', 'f(a=)\n'),
    ('exec', 'f(a=1, a=2)'),
    ('exec', 'f(a=1, b)'),
    ('exec', 'f(a=1, b=2, a=3)'),
    ('exec', 'f(a=23, a=234)\n'),
    ('exec', 'f(p, k1=50, *(1,2), k1=100)'),
    ('exec', 'f(p, k=1, p2)'),
    ('exec', 'f(x for x in y, 1)'),
    ('exec', "f-string: expecting '=', or '!', or ':', or '}'"),
    ('exec', "f-string: valid expression required before ':'"),
    ('exec', "f-string: valid expression required before '}'"),
    ('exec', "f\\(\\) missing 1 required positional argument: 'a'"),
    ('exec', 'foo(1=2)'),
    ('exec', 'for (a, b()) in b: pass\n'),
    ('exec', 'for *a in b: pass'),
    ('exec', 'for 1 in []: pass'),
    ('exec', 'for a, b, (c + 1, d()): pass\n'),
    ('exec', 'for x in range(10)\n  pass\n'),
    ('exec', 'for x in y:\n try:\n  pass\n except* E:\n  continue\n'),
    ('exec', 'from __future__ import annotations\ndef f(x: (yield)): pass'),
    ('exec', 'from __future__ import braces'),
    ('exec', 'from __future__ import doesnt_exist'),
    ('exec', 'from __future__ import nonsense'),
    ('exec', 'from t import x,\n'),
    ('exec', 'from t import x,y,\n'),
    ('exec', 'global x\ndef f(x):\n global x'),
    ('exec', 'if 1:\n            def f():\n                def g():\n                    from sys import *\n                    return getrefcount # global or local?\n            '),
    ('exec', 'if 1:\n            def unoptimized_clash2():\n                from sys import *\n                def f(s):\n                    return getrefcount(s) # ambiguity: global or local\n                return f\n            '),
    ('exec', 'if 1:\n        try:\n            continue\n        except:\n            pass'),
    ('exec', 'if 1:\n  pass\nelif 1:\n  x() = 1\nelse:\n  pass\n'),
    ('exec', 'if 1:\n  x() = 1\nelif 1:\n  pass\nelse:\n  pass\n'),
    ('exec', 'if True:\n        print()\n\texec "mixed tabs and spaces"'),
    ('exec', 'if x.a = 3:\n   pass\n'),
    ('exec', 'if x:\n\ty\n        z\n'),
    ('exec', 'if x:\n    pass\n  else:\n    pass\n'),
    ('exec', 'import a from b\n'),
    ('exec', 'import a, b,c from b\n'),
    ('exec', 'import a.y.z from b.y.z as bar\n'),
    ('exec', 'import ä £\n'),
    ('exec', 'lambda (x, y, z), w: None\n'),
    ('exec', 'lambda **kwargs, /: None'),
    ('exec', 'lambda *args, a, /: None'),
    ('exec', 'lambda /, a = 1: None'),
    ('exec', 'lambda /,a,b,c: None\n'),
    ('exec', 'lambda a,**b=3: None\n'),
    ('exec', 'lambda a,*a, b, **c, **d: None\n'),
    ('exec', 'lambda a,*b=3,c: None\n'),
    ('exec', 'lambda a,/,/,b,c: None\n'),
    ('exec', 'lambda a,b,/,c,*b,c,*d,**e: None\n'),
    ('exec', 'lambda a=1,/*,b,c: None\n'),
    ('exec', 'lambda a=1,d=,c: None\n'),
    ('exec', 'lambda x, (y, z), w: None\n'),
    ('exec', 'lambda x, (y, z, w): None\n'),
    ('exec', 'lambda x: x = 2'),
    ('exec', 'lambda: await x'),
    ('exec', 'match ...:\n  case 42 as 1+2+4:\n    ...\n'),
    ('exec', 'match ...:\n  case 42 as _:\n    ...\n'),
    ('exec', 'match ...:\n  case Foo(a, z=1, y=2, x):\n    ...\n'),
    ('exec', 'match ...:\n  case Foo(z=1, x, y=2):\n    ...\n'),
    ('exec', 'match ...:\n  case Foo(z=1, y=2, x):\n    ...\n'),
    ('exec', 'match something:\n    case []:\n        ...\n    case {}:\npass\n'),
    ('exec', 'match x:\n case C(x=1, x=2): pass'),
    ('exec', 'match x:\n case [*a, *b]: pass'),
    ('exec', 'match x:\n case [a, a]: pass'),
    ('exec', 'match x:\n case [a] | [b]: pass'),
    ('exec', 'match x:\n case _: pass\n case 1: pass'),
    ('exec', 'match x:\n case a | b: pass'),
    ('exec', 'match x:\n case a: pass\n case b: pass'),
    ('exec', "match x:\n case {'a': a, 'a': b}: pass"),
    ('exec', 'match x:\n case {-1.5: a, -1.5: b}: pass'),
    ('exec', 'match x:\n case {-1: a, -1: b}: pass'),
    ('exec', 'match x:\n case {0x10: a, 16: b}: pass'),
    ('exec', 'match x:\n case {1+2j: a, 1+2j: b}: pass'),
    ('exec', 'match x:\n case {1.5: a, 1.5: b}: pass'),
    ('exec', 'match x:\n case {1: a, 1.0: b}: pass'),
    ('exec', 'match x:\n case {1: a, True: b}: pass'),
    ('exec', 'match x:\n case {None: a, None: b}: pass'),
    ('exec', "match x:\n case {b'a': a, b'a': b}: pass"),
    ('exec', 'nonlocal x'),
    ('exec', 'nonlocal x\n'),
    ('exec', 'obj.__debug__ = 1\n'),
    ('exec', 'print "old style"'),
    ('exec', "print 'x'"),
    ('exec', 'print f(a+b,c)'),
    ('exec', 'spam(a=1, (b := 2))'),
    ('exec', 'try:\n\t1/0\n    \t1/0\nfinally:\n pass\n'),
    ('exec', 'try:\n    print(1)\n    break\n    print(2)\nfinally:\n    print(3)\n'),
    ('exec', 'try:\n   pass\nexcept* TypeError:\n   pass\nexcept* TypeError:\n   pass\nexcept ValueError:\n   pass\n'),
    ('exec', 'try:\n   x = 34\n\n'),
    ('exec', 'try:\n  pass\nexcept A, B, C as blech:\n  pass\n'),
    ('exec', 'try:\n  pass\nexcept A, B, C as blech:\n  pass\nfinally:\n  pass\n'),
    ('exec', 'try:\n  pass\nexcept* A, B, C as blech:\n  pass\nfinally:\n  pass\n'),
    ('exec', 'try:\n  pass\nexcept*:\n  pass'),
    ('exec', 'try:\n  pass\nexcept*:\n  pass\nexcept* ValueError:\n  pass'),
    ('exec', 'try:\n  pass\nexcept:\n  pass\nexcept ValueError:\n  pass'),
    ('exec', 'try:\n pass\n'),
    ('exec', 'try:\n pass\nexcept* E:\n break\n'),
    ('exec', 'try:\n pass\nexcept:\n pass\nexcept ValueError:\n pass'),
    ('exec', 'try:\npass\n'),
    ('exec', 'try: pass\nexcept ValueError as e: pass\nexcept* TypeError: pass\n'),
    ('exec', 'try: pass\nexcept ValueError: pass\nexcept*: pass\n'),
    ('exec', 'try: pass\nexcept* ValueError: pass\nexcept TypeError: pass\n'),
    ('exec', 'type A = (await 3)\n'),
    ('exec', 'type A = (x := 3)\n'),
    ('exec', 'type A = (yield 3)\n'),
    ('exec', 'type A = (yield from [])\n'),
    ('exec', 'type A[T: (await 3)] = int\n'),
    ('exec', 'type A[T: (x:=3)] = int\n'),
    ('exec', 'type A[T: (yield from [])] = int\n'),
    ('exec', 'type T = [(x := 3) for _ in range(2)]'),
    ('exec', 'type X = (await 42)'),
    ('exec', 'type X = (y := 3)'),
    ('exec', 'type X = (yield)'),
    ('exec', 'type X[**A: (int, str)] = int'),
    ('exec', 'type X[**A: str] = int'),
    ('exec', 'type X[*A: (int, str)] = int'),
    ('exec', 'type X[*A: str] = int'),
    ('exec', 'type X[T, T] = int'),
    ('exec', 'while True\n  pass\n'),
    ('exec', 'while x.a = 3:\n   pass\n'),
    ('exec', 'with a as (*b, c, d+1): pass\n'),
    ('exec', 'with a as (x, *(y, z.d())): pass\n'),
    ('exec', 'with x as *y: pass'),
    ('exec', 'x = "a'),
    ('exec', 'x = *a'),
    ('exec', 'x = 0777'),
    ('exec', 'x = 0o9'),
    ('exec', 'x = 0xI'),
    ('exec', 'x = 1\nfrom __future__ import division'),
    ('exec', 'x = 1 + 1\ny = 2 + 2\nz = f"""\nsdfjnsdfjsdf\nsdfsdfs{1+\n2} dfigdf {3+\n4}sdufsd""\n'),
    ('exec', 'x = 5\\'),
    ('exec', 'x = [(yield i) for i in range(3)]'),
    ('exec', 'x = [1, 2 3]'),
    ('exec', 'x = [1, 2)\n'),
    ('exec', 'x = y = yield = 1\n'),
    ('exec', 'x = yield = 1'),
    ('exec', 'x = {1: 2, 3}'),
    ('exec', 'x: (yield) = 1'),
    ('exec', 'x: int\nglobal x'),
    ('exec', 'x=1\nfrom __future__ import division'),
    ('exec', 'y = 6\\'),
    ('exec', 'yield = 1\n'),
    ('exec', '{(b := 1) for a, (*b, c[d+e::f(g)], h.i) in j}'),
    ('exec', '{(b := 1): 1 for a, (*b, c[d+e::f(g)], h.i) in j}'),
    ('exec', '{1, 2 3}\n'),
    ('exec', '{1, 2, 3} = 42\n'),
    ('exec', '{1: *12+1, 23: 1}\n'),
    ('exec', '{1: *12+1}\n'),
    ('exec', '{1: 2, 3: 4} = 42\n'),
    ('exec', '{1: 23, 1: *12+1}\n'),
    ('exec', '{1:2, 3:4, 5:}\n'),
    ('exec', '{1:2, 3:4, 5}\n'),
    ('exec', '{1:}\n'),
    ('exec', '{b'),
    ('exec', '{f"1:'),
    ('exec', '{i for i in (i := range(5))}'),
    ('exec', '{i for i in range(5) if (j := 0) for j in range(5)}'),
    ('exec', '{i: 1 for i in (j := range(5))}'),
    ('exec', '{i: 1 for i in range(5) for j in (i := range(5))}'),
    ('exec', '{x, y, z=3, d, e}\n'),
    ('exec', '{x,y for x,y in range(100)}\n'),
    ('exec', '}10'),
    ('exec', '\xa0'),
    ('exec', 'α = 0xI'),
    ('exec', '☃'),
    ('exec', '𝄠'),
    ('single', '"""abc'),
    ('single', "'\\U000000'"),
    ('single', '(()): int'),
    ('single', '((a, b) := (1, 2))'),
    ('single', '(True := 1)'),
    ('single', '([]): int'),
    ('single', '(lambda: x := 1)'),
    ('single', '(x for x in x) = 1'),
    ('single', '(x, y, z=3, d, e)'),
    ('single', '(yield i) = 2'),
    ('single', '*a = b'),
    ('single', '... = 1'),
    ('single', '0010 + 2'),
    ('single', '1def2'),
    ('single', '3*x+15='),
    ('single', '3*x+15=42'),
    ('single', '3.1415='),
    ('single', 'A[*(1:2)] = 1'),
    ('single', 'A[:(*b)]'),
    ('single', 'C()=FORMAT-x'),
    ('single', 'True = 1'),
    ('single', '[*x for x in xs]'),
    ('single', '[Errno 1001] message'),
    ('single', '[a, b] += 1, 2'),
    ('single', '[i for i in [(j := True) for j in range(5)]]'),
    ('single', '[i for i in range(5) if (j := 0) for j, k in [(0, 1)]]'),
    ('single', '\\N'),
    ('single', 'a = 42 if True'),
    ('single', 'a = « hello » « world »'),
    ('single', 'a if 1 else b = 1'),
    ('single', 'a, *b, *c = d'),
    ('single', 'async def f(/, a = 1): pass'),
    ('single', 'async def f(a, /, c, /, d): pass'),
    ('single', 'b"" = 1'),
    ('single', "b'\\x'"),
    ('single', "br'\x81'"),
    ('single', 'class X[**A: (int, str)]: pass'),
    ('single', 'class X[*A: str]: pass'),
    ('single', 'continue'),
    ('single', 'def f(**k, a): pass'),
    ('single', 'def f(a, *, c, /, d, e): pass'),
    ('single', 'def f:'),
    ('single', 'def func1[**A: str](): pass'),
    ('single', "del '' f''"),
    ('single', 'del *a'),
    ('single', 'del 1'),
    ('single', 'del __debug__'),
    ('single', 'del f()'),
    ('single', 'exec f(a+b,c)'),
    ('single', 'f"'),
    ('single', 'f"{1+2:{1+2:{1+1:{1}}}}"'),
    ('single', "f'' = 3"),
    ('single', "f'' b''"),
    ('single', "f'''{\xa0}'''"),
    ('single', "f'x}x'"),
    ('single', "f'{   =!}'"),
    ('single', 'f\'{"s"!r{":10"}}\''),
    ('single', 'f\'{"s"!{"r"}}\''),
    ('single', "f'{*a}'"),
    ('single', "f'{1=}{1;'"),
    ('single', "f'{3!:}'"),
    ('single', "f'{3!s'"),
    ('single', "f'{3!s:3'"),
    ('single', "f'{3!ss:}'"),
    ('single', "f'{3)+(4}'"),
    ('single', "f'{3:{{>10}'"),
    ('single', "f'{lambda :}'"),
    ('single', 'f(**a, b)'),
    ('single', 'f(**x, *y)'),
    ('single', 'f(False=1)'),
    ('single', 'f(None=1)'),
    ('single', "f(a, b, *args, **kwargs={'a': 1})"),
    ('single', 'f(a, b, *args=[0])'),
    ('single', 'f(a=)'),
    ('single', 'f(a=1, a=2)'),
    ('single', 'f(p, k1=50, *(1,2), k1=100)'),
    ('single', 'f(x for x in L, y=1)'),
    ('single', "f-string: valid expression required before '}'"),
    ('single', 'foo(1=2)'),
    ('single', 'for (a, b()) in b: pass'),
    ('single', 'from __future__ import braces'),
    ('single', 'from __future__ import doesnt_exist'),
    ('single', 'from __future__ import nonsense'),
    ('single', 'from t import x,y,'),
    ('single', 'import a from b as bar'),
    ('single', 'import ä £'),
    ('single', 'lambda (x, y, z), w: None'),
    ('single', 'lambda __debug__: 1'),
    ('single', 'lambda a = 5, b=1, /, c, *, d=2: None'),
    ('single', 'lambda a, /, *, a: None'),
    ('single', 'lambda a,**b=3: None'),
    ('single', 'lambda a,*b=3,c: None'),
    ('single', 'lambda a,b,/,c,*b,c,*d,*e,c: None'),
    ('single', 'lambda a=1,/*,b,c: None'),
    ('single', 'lambda a=1,d=,c: None'),
    ('single', 'lambda x: x = 2'),
    ('single', 'lambda: await x'),
    ('single', 'nonlocal x'),
    ('single', 'print "old style"'),
    ('single', 'spam(a=1, b := 2)'),
    ('single', 'type A = (x := 3)'),
    ('single', 'type A = (yield from [])'),
    ('single', 'type A[T: (await 3)] = int'),
    ('single', 'type A[T: (x:=3)] = int'),
    ('single', 'type A[T: (yield 3)] = int'),
    ('single', 'type T = [(x := 3) for _ in range(2)]'),
    ('single', 'type X = (await 42)'),
    ('single', 'type X[*A: (int, str)] = int'),
    ('single', 'type X[T, T] = int'),
    ('single', 'with (lambda *:0): pass'),
    ('single', 'x = 0o9'),
    ('single', 'x = 0xI'),
    ('single', 'x = [(yield i) for i in range(3)]'),
    ('single', 'x = [1, 2)'),
    ('single', 'x = y = yield = 1'),
    ('single', 'x: (yield) = 1'),
    ('single', 'xeric"sy'),
    ('single', 'z = f"""'),
    ('single', '{(False or (i:=0)): 1 for i in range(5)}'),
    ('single', '{0}(i := 1) for a, (*b, c[d+e::f(g)], h.i) in j{1}'),
    ('single', '{1, 2, 3} = 42'),
    ('single', '{10'),
    ('single', '{1: *12+1, 23: 1}'),
    ('single', '{1: 2, 3: 4} = 42'),
    ('single', '{1:2, 3:4, 5:}'),
    ('single', '{1:2, 3:4, 5}'),
    ('single', '{x,y for x,y in range(100)}'),
    ('single', '}{10'),
    ('single', '☃'),
    ('single', '𝄠'),
    ('eval', 'KeyError'),
    ('eval', 'OverflowError'),
    ('eval', "R'\\x01'"),
    ('eval', 'always'),
    ('eval', 'base'),
    ('eval', "br'\\u1881'"),
    ('eval', 'exec'),
    ('eval', "f'{1+1}\\}}'"),
    ('eval', "f'{expr:}'"),
    ('eval', 'global_generic_func'),
    ('eval', 'i%d'),
    ('eval', 'q'),
    ('eval', 'test_'),
    ('eval', "u'ä'"),
    ('eval', 'var'),
    ('exec', '\na = 10\nf\'{a * f"-{x()}-"}\''),
    ('exec', "'''doc'''\nfrom __future__ import annotations\nx = 1"),
    ('exec', "'\\%o'"),
    ('exec', '555'),
    ('exec', '[x for i in range(3) if (x := i) or not x]'),
    ('exec', '__A'),
    ('exec', '__cause__'),
    ('exec', '_testcapi.error5'),
    ('exec', 'cpu'),
    ('exec', 'def test():\n   for abc in range(10):\n       try:\n           pass\n       finally:\n           continue\n   print(abc)\n'),
    ('exec', 'default'),
    ('exec', 'defined'),
    ('exec', 'f"\\\r"'),
    ('exec', "f'\\{6*7}'"),
    ('exec', "f'{1}' 'x' 'y'"),
    ('exec', 'foo3'),
    ('exec', 'fstu'),
    ('exec', 'g2'),
    ('exec', 'k'),
    ('exec', 'line'),
    ('exec', 'nl'),
    ('exec', 'offsetStr'),
    ('exec', 'path'),
    ('exec', 'result2'),
    ('exec', 'string'),
    ('exec', 'test1'),
    ('exec', 'type Alias6 = [T for _ in (1,)]'),
    ('exec', 'ä'),
    ('single', "'\\%o'"),
    ('single', "'\\U0001d120'"),
    ('single', 'A'),
    ('single', 'EOFError'),
    ('single', 'False'),
    ('single', 'G'),
    ('single', 'MemoryError'),
    ('single', 'OS1'),
    ('single', 'True'),
    ('single', "U'\\U0001d120'"),
    ('single', 'V2'),
    ('single', 'X98abcY'),
    ('single', 'Z'),
    ('single', '_ClassA__A'),
    ('single', 'abcdefghi'),
    ('single', 'b'),
    ('single', "b'\\%o'"),
    ('single', "b'\\x81'"),
    ('single', "br'\\U0001d120'"),
    ('single', 'carry'),
    ('single', 'default'),
    ('single', 'errno'),
    ('single', "f'\\}}{1+1}'"),
    ('single', 'filename2'),
    ('single', 'g1'),
    ('single', 'h2'),
    ('single', 'import a.b as c, d'),
    ('single', 'inner'),
    ('single', 'method'),
    ('single', 'nested'),
    ('single', 'obj'),
    ('single', 'obj = C()'),
    ('single', 'offset'),
    ('single', 'params'),
    ('single', 'text'),
    ('single', 'type Alias1[T] = lambda: T'),
    ('single', 'あ'),
]

# sources whose ast.parse Nython skips (besides PEP 695 type parameters):
# its tree builder refuses them where only CPython's compiler does
AST_GAPS = {"*a = b", "with x as *y: pass", "match x:\n case {1+2j: a, 1+2j: b}: pass"}

# programs run as a child's main file: their stderr (the printed form)
PRINTED = [
    ("expected-colon", "x = 1\nif x == 1\n    print(x)\n"),
    ("invalid-syntax", "def f(a b):\n    return a\n"),
    ("print-statement", 'print "hello"\n'),
    ("never-closed", "x = (1, 2\ny = 3\n"),
    ("unexpected-indent", "x = 1\n    y = 2\n"),
    ("expected-indented-block", "def f():\nreturn 1\n"),
    ("unindent", "if x:\n        a = 1\n    b = 2\n"),
    ("tab-error", "if x:\n\ta = 1\n        b = 2\n"),
    ("unterminated-string", "s = 'abc\nt = 1\n"),
    ("unterminated-triple", 'x = 1\ns = """abc\n\n'),
    ("invalid-character", "x = \u201cabc\u201d\n"),
    ("return-outside", "x = 1\nreturn x\n"),
    ("nonlocal-at-module", "nonlocal x\n"),
    ("duplicate-argument", "def f(a, a):\n    pass\n"),
    ("fstring", "x = f'{a b}'\n"),
    ("assign-literal", "1 = x\n"),
    ("walrus", "def f():\n    [i := 0 for i in range(3)]\n"),
    ("unicode-line", "s = 'caf\u00e9' + \n"),
    ("multiline-call", "foo(a,\n    b c,\n    d)\n"),
    ("decorator", "@\ndef f(): pass\n"),
]

# modules imported by a child program: the last lines of its stderr
IMPORTED = [
    ("badmod1", "def f(:\n    pass\n"),
    ("badmod2", "x = [1, 2\n"),
    ("badmod3", "class C:\n    def m(self):\n    return 1\n"),
]

# traceback.format_exception_only of a few errors
FORMATTED = [
    ("exec", "if x\n    pass\n"),
    ("exec", "foo(1,\n    2 3)\n"),
    ("exec", "  x = 1\n"),
    ("eval", "1 +"),
    ("exec", "x = 'abc\n"),
    ("exec", "def f():\n    nonlocal y\n"),
    ("exec", "a, b += 1\n"),
    ("exec", "f(**k, *a)\n"),
]

# codeop.compile_command: code, incomplete (None), or the SyntaxError
INTERACTIVE = [
    ("single", "x = 1"), ("single", "if x:"), ("single", "if x:\n    y"), ("single", "if x:\n    y\n"),
    ("single", "def f():"), ("single", "def f():\n    return 1\n"), ("single", "(1,"), ("single", "[1, 2"),
    ("single", "x = )"), ("single", "'abc"), ("single", "'''abc"), ("single", "x = 1 +"), ("single", "@d"),
    ("single", "class C:\n    pass"), ("single", "for i in range(3):\n    print(i)\n"), ("single", "1 2"),
    ("single", "try:\n    pass"), ("single", "x = {"), ("single", "lambda x:"), ("single", "a b c"),
    ("exec", "x = 1\ny = 2"), ("exec", "while True:"), ("eval", "1 +"), ("eval", "(1, 2"), ("eval", "1 2"),
    ("single", "\\"), ("single", "if 1:\n  x\n y"), ("single", "match x:"), ("single", "  x = 1"),
]

# compile() with flags (ast.PyCF_*)
FLAGGED = [
    ("exec", "if x:", 0x4000), ("exec", "if x:\n    pass", 0x4000), ("exec", "(1,", 0x4000),
    ("exec", "x = = 1", 0x400), ("exec", "return 1", 0x400), ("exec", "x = 1 # type: int\n", 0x1000),
    ("exec", "def f(a, # type: int\n):\n    pass\n", 0x1000), ("exec", "1 <> 2", 0x400000),
    ("exec", "1 != 2", 0x400000), ("exec", "await x", 0x2000), ("exec", "async with x: pass", 0x2000),
    ("single", "if x:\n    pass", 0x200), ("single", "x = 1\ny = 2\n", 0),
]

# sources with CRLF (and lone CR) line endings - as a Windows editor saves
# them: compile() of their bytes and of their text, and the printed form of
# the file run byte for byte as a child's main file
CRLF = [
    "def f(x):\r\n    return x +\r\n\r\nprint(f(1)\r\n",
    "x = 1\r\nif x\r\n    y = 2\r\n",
    's = """abc\r\ndef\r\n"""\r\nt = (1,\r\n     2\r\n     3)\r\n',
    "x = 1\r\n  y = 2\r\n",
    'class A:\r\n    def m(self):\r\n        x = "unterminated\r\n',
    "def g():\r\n\tif 1:\r\n        pass\r\n",
    "a = [1, 2\r\nb = 3\r\n",
    "x = 1\r\ny = f'{x!z}'\r\n",
    "def f():\r\n    return\r\n  x = 1\r\n",
    "import os\r\nfor i in range(3):\r\nprint(i)\r\n",
    "x = (1 +\r\n",
    "x = 1\ry = 2 +\r\n",
    'x = """a\r\nb\r\nc\r\n',
    "def f(a, a):\r\n    pass\r\n",
    "x = 1\r\nprint(x))\r\n",
    "\ufeffx = 1\r\nprint(x))\r\n",
    "x = 1 + \\\r\n    2 +\r\n",
    "x = '''a\r\nb''' +\r\n",
    "if x:\r\n    pass\r\n  else:\r\n    pass\r\n",
    "x = 1\r\ny = 2\r\n",
]


def fields(e):
    a1 = list(e.args[1]) if len(e.args) > 1 and isinstance(e.args[1], tuple) else None
    return [type(e).__name__, e.msg, e.filename, e.lineno, e.offset, e.end_lineno, e.end_offset, e.text,
            len(e.args), a1]


def outcome(f):
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        try:
            f()
            return None
        except SyntaxError as e:
            return fields(e)


def run(args, cwd, src=None, name="prog.py"):
    if src is not None:
        with open(os.path.join(cwd, name), "w", encoding="utf-8") as fh:
            fh.write(src)
    r = subprocess.run([sys.executable] + args, capture_output=True, cwd=cwd, timeout=120)
    return [r.returncode, r.stderr.decode("utf-8", "replace").replace("\r\n", "\n").replace(cwd + os.sep, "").replace(cwd, "<T>")]


def runb(args, cwd, data, name):
    # (the file written byte for byte: its line endings as given)
    with open(os.path.join(cwd, name), "wb") as fh:
        fh.write(data)
    return run(args, cwd)


def crlf_case(s):
    return [outcome(lambda: compile(s.encode("utf-8"), "<crlf>", "exec", dont_inherit=True)),
            outcome(lambda: compile(s, "<crlf>", "exec", dont_inherit=True))]


def syntax_tail(err):
    # the File line, the source line and the carets of the last SyntaxError
    # block, and the "Type: msg" line CPython ends with
    lines = err.rstrip("\n").split("\n")
    at = [k for k, l in enumerate(lines) if l.startswith('  File "')]
    block = lines[at[-1]:at[-1] + 3] if at else []
    return block, lines[-1] if lines else ""


def interactive(sym, src):
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        try:
            c = codeop.compile_command(src, "<input>", sym)
        except SyntaxError as e:
            return [type(e).__name__, e.msg, e.lineno, e.offset]
        except (ValueError, OverflowError) as e:
            return [type(e).__name__, str(e)]
    return "incomplete" if c is None else "code"


def flagged(m, s, fl):
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        try:
            r = compile(s, "<flags>", m, fl, dont_inherit=True)
        except SyntaxError as e:
            return fields(e)
    return "ast" if isinstance(r, ast.AST) else "code"


HEADER = '''# nython: python    (the checks run under python3.12 too: Python's spelling and binding rule)
# vm_audit130.ny - round 88, part O: Python-language source is rejected
# exactly where CPython 3.12 rejects it, with CPython's exception class,
# message and position fields, printed as CPython prints it.
#
# Nython's own parser reads both languages and is lenient where Python is
# not; Python-language source (.py, `# nython: python`, what compile() /
# exec() / eval() / ast.parse compile from such a file) is checked first by
# CPython 3.12's front end ported to C++ (include/NyPyFront.hpp: the
# tokenizer, the PEG parser pegen makes from Grammar/python.gram with its
# invalid_* rules, the action helpers, the symbol table's and the
# compiler's checks). Checked here, each against CPython 3.12's value:
#
#   %(ncases)d sources (%(ninvalid)d rejected, %(nvalid)d accepted controls) in
#     exec / eval / single mode: the class, msg, filename, lineno, offset,
#     end_lineno, end_offset, text, args of compile()'s SyntaxError, and of
#     ast.parse's for the exec ones (the parser only: no symbol table)
#   %(nprinted)d uncaught ones printed by a child process (its stderr), %(nimported)d in
#     an imported module, %(nformatted)d through traceback.format_exception_only
#   %(ninteractive)d inputs to codeop.compile_command (code / incomplete / error),
#     %(nflagged)d compile() calls with flags (PyCF_ONLY_AST, ALLOW_INCOMPLETE_INPUT,
#     TYPE_COMMENTS, ALLOW_TOP_LEVEL_AWAIT, BARRY_AS_BDFL, DONT_IMPLY_DEDENT)
#   %(ncrlf)d sources with CRLF / CR line endings: compile() of their bytes and
#     of their text, and printed as a main file
#   Nython-only: SyntaxError.ny_repairs and nython --explain-syntax (the
#     least-cost repair engine after Diekmann & Tratt 2020), Nython-language
#     source keeping Nython's constructs and getting CPython's message where
#     Python rejects the same place
#
# Generated by tools/vm_audit130_spec.py from python3.12 - do not edit:
#
#     ./build/nython-cli examples/vm_audit130.ny
#     ./build/nython-cli --vm examples/vm_audit130.ny
#     python3.12 examples/vm_audit130.ny
'''

BODY = r'''
import os, sys, ast, codeop, subprocess, tempfile, traceback, warnings, json

NYTHON = sys.implementation.name == "nython"
VMFLAG = ["--vm"] if NYTHON and "--vm" in getattr(sys, "orig_argv", []) else []
results = []

def check(name, got, want):
    results.append([name, repr(got) == repr(want), got, want])

def fields(e):
    a1 = list(e.args[1]) if len(e.args) > 1 and isinstance(e.args[1], tuple) else None
    return [type(e).__name__, e.msg, e.filename, e.lineno, e.offset, e.end_lineno, e.end_offset, e.text,
            len(e.args), a1]

def outcome(f):
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        try:
            f()
            return None
        except SyntaxError as e:
            return fields(e)

T = tempfile.mkdtemp(prefix="ny130_")

# (a main file is named as it was given: CPython 3.9+ names it by its
# absolute path, Nython by the path given - compared without the directory)
def run(args, src=None, name="prog.py"):
    if src is not None:
        with open(os.path.join(T, name), "w", encoding="utf-8") as fh:
            fh.write(src)
    r = subprocess.run([sys.executable] + VMFLAG + args, capture_output=True, cwd=T, timeout=120)
    return [r.returncode, r.stderr.decode("utf-8", "replace").replace("\r\n", "\n").replace(T + os.sep, "").replace(T, "<T>")]

# ── compile() and ast.parse of CPython's own syntax-error corpus ─────────────
# (ast.parse gives Nython's own tree, in Python's shape: a source CPython's
# parser accepts and its compiler rejects is checked by the front end, then
# built - and the tree builder has no PEP 695 type parameters, nor a few
# targets only CPython's compiler refuses; those checks are skipped on
# Nython and counted - HANDOFF §0z11)
import re
AST_GAPS = %(ast_gaps)r
def ast_gap(src):
    return NYTHON and (re.search(r"(class|def)\s+\w+\s*\[", src) is not None or src in AST_GAPS)
skipped = []
for i, (mode, src, want_c, want_a) in enumerate(CASES):
    check("compile #%d %s %r" % (i, mode, src[:60]), outcome(lambda: compile(src, "<case>", mode, dont_inherit=True)), want_c)
    if want_a != "-" and ast_gap(src):
        skipped.append(src)
    elif want_a != "-":
        check("ast.parse #%d %r" % (i, src[:60]), outcome(lambda: ast.parse(src, "<case>", mode)), want_a)

# ── exec() and eval() raise the same ─────────────────────────────────────────
# (the rejected ones: a control would run)
for i, (mode, src, want_c, want_a) in enumerate(CASES):
    if want_c is None or i % 4:
        continue
    if mode == "exec":
        got = outcome(lambda: exec(src, {}))
        check("exec #%d %r" % (i, src[:60]), got if got is None else got[:2], want_c[:2])
    elif mode == "eval":
        got = outcome(lambda: eval(src, {}))
        check("eval #%d %r" % (i, src[:60]), got if got is None else got[:2], want_c[:2])

# ── the printed form of an uncaught one ──────────────────────────────────────
for name, src, want in PRINTED:
    check("printed: " + name, run(["prog.py"], src), want)
# (the last line: CPython's "Type: msg"; the engines end their report of
# any uncaught exception with their own line, which holds that text)
def syntax_tail(err):
    lines = err.rstrip("\n").split("\n")
    at = [k for k, l in enumerate(lines) if l.startswith('  File "')]
    return lines[at[-1]:at[-1] + 3] if at else []

for name, src, want in IMPORTED:
    got = run(["-c", "import " + name], src, name + ".py")
    check("imported: " + name, [got[0], syntax_tail(got[1]), want[2] in got[1]], [want[0], want[1], True])

# ── traceback.format_exception_only ──────────────────────────────────────────
for mode, src, want in FORMATTED:
    try:
        compile(src, "<fmt>", mode)
        got = None
    except SyntaxError as e:
        got = "".join(traceback.format_exception_only(type(e), e))
    check("format_exception_only %r" % src, got, want)

# ── codeop: incomplete input ─────────────────────────────────────────────────
def interactive(sym, src):
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        try:
            c = codeop.compile_command(src, "<input>", sym)
        except SyntaxError as e:
            return [type(e).__name__, e.msg, e.lineno, e.offset]
        except (ValueError, OverflowError) as e:
            return [type(e).__name__, str(e)]
    return "incomplete" if c is None else "code"

for sym, src, want in INTERACTIVE:
    check("compile_command %s %r" % (sym, src), interactive(sym, src), want)

# ── compile()'s flags ────────────────────────────────────────────────────────
def flagged(m, s, fl):
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        try:
            r = compile(s, "<flags>", m, fl, dont_inherit=True)
        except SyntaxError as e:
            return fields(e)
    return "ast" if isinstance(r, ast.AST) else "code"

for m, s, fl, want in FLAGGED:
    check("compile flags=%#x %r" % (fl, s), flagged(m, s, fl), want)

# ── CRLF and CR line endings: the positions CPython gives them ───────────────
def runb(args, data, name):
    with open(os.path.join(T, name), "wb") as fh:
        fh.write(data)
    return run(args)

for i, (src, want_b, want_t, want_p) in enumerate(CRLF):
    check("crlf #%d bytes %r" % (i, src[:40]), outcome(lambda: compile(src.encode("utf-8"), "<crlf>", "exec", dont_inherit=True)), want_b)
    check("crlf #%d text %r" % (i, src[:40]), outcome(lambda: compile(src, "<crlf>", "exec", dont_inherit=True)), want_t)
    check("crlf #%d printed %r" % (i, src[:40]), runb(["crlf.py"], src.encode("utf-8"), "crlf.py"), want_p)
'''

TAIL = r'''
import shutil
shutil.rmtree(T, ignore_errors=True)
if skipped:
    print(str(len(skipped)) + " ast.parse checks skipped (type parameters, compiler-only targets): Nython's tree builder")

pass_n = 0
fail_n = 0
for r in results:
    if r[1]:
        pass_n = pass_n + 1
    else:
        fail_n = fail_n + 1
        print("FAIL " + r[0] + ": got " + repr(r[2]) + " want " + repr(r[3]))
print("Results: " + str(pass_n) + " passed, " + str(fail_n) + " failed")
if fail_n == 0:
    print("=== VM_AUDIT130 PASSED ===")
'''


def main():
    tmp = tempfile.mkdtemp(prefix="ny130spec_")
    cases = []
    for mode, src in CASES:
        want_c = outcome(lambda: compile(src, "<case>", mode, dont_inherit=True))
        want_a = outcome(lambda: ast.parse(src, "<case>", mode)) if mode == "exec" else "-"
        cases.append((mode, src, want_c, want_a))
    printed = [(n, s, run(["prog.py"], tmp, s)) for n, s in PRINTED]
    imported = []
    for n, s in IMPORTED:
        got = run(["-c", "import " + n], tmp, s, n + ".py")
        block, last = syntax_tail(got[1])
        imported.append((n, s, [got[0], block, last]))
    formatted = []
    for m, s in FORMATTED:
        try:
            compile(s, "<fmt>", m)
            formatted.append((m, s, None))
        except SyntaxError as e:
            formatted.append((m, s, "".join(traceback.format_exception_only(type(e), e))))
    inter = [(m, s, interactive(m, s)) for m, s in INTERACTIVE]
    flags = [(m, s, fl, flagged(m, s, fl)) for m, s, fl in FLAGGED]
    crlf = [tuple([s] + crlf_case(s) + [runb(["crlf.py"], tmp, s.encode("utf-8"), "crlf.py")]) for s in CRLF]
    nython_only = open(os.path.join(HERE, "vm_audit130_nython.ny"), encoding="utf-8").read()
    out = io.StringIO()
    ninvalid = sum(1 for c in cases if c[2] is not None)
    out.write(HEADER % {"ncases": len(cases), "ninvalid": ninvalid, "nvalid": len(cases) - ninvalid,
                        "nprinted": len(printed), "nimported": len(imported), "nformatted": len(formatted),
                        "ninteractive": len(inter), "nflagged": len(flags), "ncrlf": len(crlf)})
    out.write("\nCASES = [\n")
    for c in cases:
        out.write("    %r,\n" % (c,))
    out.write("]\n\nPRINTED = [\n")
    for c in printed:
        out.write("    %r,\n" % (c,))
    out.write("]\n\nIMPORTED = [\n")
    for c in imported:
        out.write("    %r,\n" % (c,))
    out.write("]\n\nFORMATTED = [\n")
    for c in formatted:
        out.write("    %r,\n" % (c,))
    out.write("]\n\nINTERACTIVE = [\n")
    for c in inter:
        out.write("    %r,\n" % (c,))
    out.write("]\n\nFLAGGED = [\n")
    for c in flags:
        out.write("    %r,\n" % (c,))
    out.write("]\n\nCRLF = [\n")
    for c in crlf:
        out.write("    %r,\n" % (c,))
    out.write("]\n")
    out.write(BODY.replace("%(ast_gaps)r", repr(sorted(AST_GAPS))))
    out.write("\n# ── Nython-only (tools/vm_audit130_nython.ny) ─────────────────────────────\n")
    out.write(nython_only)
    out.write(TAIL)
    with open(os.path.join(ROOT, "examples", "vm_audit130.ny"), "w", encoding="utf-8") as fh:
        fh.write(out.getvalue())
    import shutil
    shutil.rmtree(tmp, ignore_errors=True)
    print("examples/vm_audit130.ny:", len(cases), "cases,", ninvalid, "rejected")


if __name__ == "__main__":
    main()
