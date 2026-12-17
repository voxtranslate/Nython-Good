# nython: python
# examples/vm_audit139.ny - round 91, part 5: CPython's NameError for a free variable read before the
# enclosing function binds it, and environment variables whose names begin with "__" (os.environ lost
# them: they read as internal map markers). Passes under python3 too.
import os, sys, subprocess

passed = 0
failed = 0


def check(name, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("FAIL %s %s" % (name, detail))


def msg(fn):
    try:
        fn()
    except Exception as e:
        return type(e).__name__ + ": " + str(e)
    return None


FREE = "NameError: cannot access free variable '%s' where it is not associated with a value in enclosing scope"


def outer1():
    def inner():
        return x
    r = msg(inner)
    x = 1
    return r, inner()


r, v = outer1()
check("a closure read before the enclosing binding", r == FREE % "x", r)
check("and after it", v == 1)


def outer2():
    def a():
        def b():
            return y
        return b
    f = a()
    r = msg(f)
    y = 2
    return r, f()


r, v = outer2()
check("two levels deep", r == FREE % "y" and v == 2, r)


def outer3():
    def inner():
        return z
    r = msg(inner)
    del_target = 3
    return r


check("a name nobody binds is still a plain NameError", msg(outer3) is None and "is not defined" in (msg(lambda: undefined_name_xyz) or ""))


def outer4():
    def inner():
        return w
    w = 5
    del w
    return msg(inner)


check("after del", outer4() == FREE % "w", outer4())


def outer5():
    def inner():
        return q
    return msg(inner)


check("a module name read by the closure is not free", outer5().startswith("NameError: name 'q' is not defined"), outer5())


def local_case():
    r = msg(lambda: None)
    try:
        print(loc_v)
    except UnboundLocalError as e:
        r = str(e)
    loc_v = 1
    return r


check("UnboundLocalError keeps its own message", local_case() == "cannot access local variable 'loc_v' where it is not associated with a value")

# -- environment variables beginning with "__" ----------------------------------------------------
code = ("import os; print(os.environ.get('__NY_AUDIT139'), '__NY_AUDIT139' in os.environ,"
        " sorted(k for k in os.environ if k.startswith('__NY_AUDIT139')), os.getenv('__NY_AUDIT139'))")
env = dict(os.environ)
env["__NY_AUDIT139"] = "dunder"
env["_NY_AUDIT139"] = "single"
out = subprocess.run([sys.executable, "-c", code], env=env, capture_output=True, text=True)
check("os.environ holds a name beginning with __", out.stdout.strip().replace("true", "True") == "dunder True ['__NY_AUDIT139'] dunder", out.stdout + out.stderr)
code2 = "import os; print(os.environ['__NY_AUDIT139'] + os.environ['_NY_AUDIT139'])"
out = subprocess.run([sys.executable, "-c", code2], env=env, capture_output=True, text=True)
check("subprocess's env= passes it on", out.stdout.strip() == "dundersingle", out.stdout + out.stderr)
os.environ["__NY_AUDIT139_B"] = "set"
check("writing one", os.environ["__NY_AUDIT139_B"] == "set" and os.getenv("__NY_AUDIT139_B") == "set")
out = subprocess.run([sys.executable, "-c", "import os; print(os.environ.get('__NY_AUDIT139_B'))"], capture_output=True, text=True)
check("a child inherits what was set", out.stdout.strip() == "set", out.stdout)
del os.environ["__NY_AUDIT139_B"]
check("deleting it", "__NY_AUDIT139_B" not in os.environ and os.getenv("__NY_AUDIT139_B") is None)

print("Results: %d passed, %d failed" % (passed, failed))
if failed:
    print("=== VM_AUDIT139 FAILED ===")
else:
    print("=== VM_AUDIT139 PASSED ===")
