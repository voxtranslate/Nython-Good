# examples/vm_audit145.ny - round 92: the language's open items. Nython-language; passes on both engines.
#  - str(NameError) is CPython's text ("did you mean" belongs to the uncaught-error display only)
#  - dynamic language extensions (lang_define_*) on the VM as on the interpreter: prefix and infix words,
#    symbolic prefix/infix/POSTFIX operators, macros, rewrite rules, lang_eval's values and scope
#  - `block:` is a plain suite (no scope of its own - ruled: no Nython compound statement opens one)
#  - PEP 696 defaults next to a PEP 695 bound, itertools.batched(strict=)
var passed = 0
var failed = 0

def check(name, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("FAIL " + name + " " + str(detail))

# ── NameError's text ─────────────────────────────────────────────────────────
def name_error_text(fn):
    try:
        fn()
    except NameError as e:
        return str(e)
    return None

def read_prnt():
    prnt(1)

def read_total():
    return totl_count + 1

total_count = 1
check("NameError text for a near miss of a builtin", name_error_text(read_prnt) == "name 'prnt' is not defined",
      name_error_text(read_prnt))
check("NameError text for a near miss of a global", name_error_text(read_total) == "name 'totl_count' is not defined",
      name_error_text(read_total))
try:
    zzz_undefined_name
except NameError as e:
    check("NameError.name", e.name == "zzz_undefined_name")

# ── block: has no scope of its own ───────────────────────────────────────────
var bv = 0
block:
    bv = 42
    var inner_in_block = 7
check("block assigns the enclosing variable", bv == 42)
check("a var declared in block: stays visible after it (function-scoped, as in if/while)", inner_in_block == 7)

def f_block():
    var a = 1
    block:
        var a = 2
        var b = 3
    return [a, b]
check("block in a function shares the function's scope", f_block() == [2, 3], f_block())

# ── dynamic language extensions ──────────────────────────────────────────────
def add_(a, b): return a + b
def mul_(a, b): return a * b
def twice(x): return x * 2
def neg_(x): return -x
def bang(x): return str(x) + "!"
seen = []
def note(*words):
    seen.append(list(words))
    return len(words)

lang_define_token("plus")
lang_define_infix("plus_rule", "plus", add_)
lang_define_token("double")
lang_define_prefix("double_rule", "double", twice)
lang_define_token("emit")
lang_define_macro("emit_rule", "emit", note)
lang_define_operator("<+>", "infix", 50, add_)
lang_define_operator("<*>", "infix", 60, mul_)
lang_define_operator("~~", "prefix", 90, neg_)
lang_define_operator("!?", "postfix", 90, bang)

check("an infix word", lang_eval("1 plus 2", true) == 3, lang_eval("1 plus 2", true))
check("a prefix word", lang_eval("double 21", true) == 42)
check("an infix symbol", lang_eval("3 <+> 4", true) == 7)
check("a second infix symbol", lang_eval("3 <*> 4", true) == 12)
check("a prefix symbol", lang_eval("~~ 5", true) == -5)
check("a postfix symbol", lang_eval("6 !?", true) == "6!")
check("a postfix symbol chains", lang_eval("6 !? !?", true) == "6!!")
check("a postfix after an infix operand", lang_eval("(1 plus 2) !?", true) == "3!")
check("an infix chain is left to right", lang_eval("1 <+> 2 <+> 3", true) == 6)
lang_eval("emit hello world", true)
check("a macro gets its words", seen == [["hello", "world"]], seen)

x = 10
check("lang_eval sees the program's variables", lang_eval("x plus 5", true) == 15)
lang_eval("y_from_eval = x <+> 1", true)
check("lang_eval statements bind in the program", y_from_eval == 11)

lang_define_rule("sq_rule", "rewrite", "", "SQUARE\\((\\w+)\\)", "($1 * $1)")
check("a rewrite rule", lang_eval("SQUARE(7)", true) == 49)
check("a rewrite rule over a variable", lang_eval("SQUARE(x)", true) == 100)

check("lang_list_operators has the postfix one",
      len([o for o in lang_list_operators() if o["symbol"] == "!?" and o["arity"] == "postfix"]) == 1)

# an error in the evaluated code reaches the caller with raise, and is none without it
var caught = false
try:
    lang_eval("1 / 0", true)
except ZeroDivisionError:
    caught = true
check("raise=true raises", caught)
check("raise=false gives none", lang_eval("1 / 0", false) is none)

# a handler's error is the program's error
def boom(a, b): raise ValueError("handler failed")
lang_define_operator("<!>", "infix", 50, boom)
var herr = ""
try:
    lang_eval("1 <!> 2", true)
except ValueError as e:
    herr = str(e)
check("a handler's exception propagates", herr == "handler failed", herr)

lang_remove_operator("<*>")
var removed = false
try:
    lang_eval("3 <*> 4", true)
except BaseException as e:
    removed = true
check("a removed operator is gone", removed)
check("the others still work", lang_eval("3 <+> 4", true) == 7)

# ── PEP 695 bound with a PEP 696 default; itertools.batched(strict=) ─────────
class Box[U: int = str]:
    pass
check("bound beside a default", U.__bound__ is int and U.__default__ is str and U.has_default())
def pf[T = int](v): return v
check("a default alone", T.__default__ is int and T.__bound__ is none)

import itertools
check("batched strict, complete", list(itertools.batched("abcdef", 2, strict=true)) == [("a", "b"), ("c", "d"), ("e", "f")])
var inc = ""
try:
    list(itertools.batched("abcde", 2, strict=true))
except ValueError as e:
    inc = str(e)
check("batched strict, incomplete", inc == "batched(): incomplete batch", inc)
check("batched not strict", list(itertools.batched("abcde", 2)) == [("a", "b"), ("c", "d"), ("e",)])

# ── patching a builtin: builtins._ny_patch_target (what mock.patch("builtins.X") assigns through) ──
import builtins
import sys
var T = builtins._ny_patch_target
var orig_len = len
var orig_input = input
def fake_input(prompt=""): return "typed"
T.input = fake_input
check("a patched builtin is seen by the program", input("p") == "typed")
check("...and by loaded modules", sys.modules["json"].__dict__.get("input") is fake_input if "json" in sys.modules else true)
check("builtins.input reads the patch", builtins.input == fake_input)
T.input = orig_input
check("restoring unbinds it", input != fake_input and "input" not in globals() and builtins.input != fake_input)
T.len = lambda x: 42
check("len patched", len([1]) == 42)
T.len = orig_len
check("len restored", len([1]) == 1)
check("__dict__ of the target lists the builtins", "open" in T.__dict__)

print("Results: " + str(passed) + " passed, " + str(failed) + " failed")
if failed > 0:
    print("=== VM_AUDIT145 FAILED ===")
else:
    print("=== VM_AUDIT145 PASSED ===")
