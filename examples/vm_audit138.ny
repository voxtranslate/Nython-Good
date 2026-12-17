# examples/vm_audit138.ny - round 91, part 4: a class implementing several interfaces is each of them
# (the interpreter walked only the first base: `C() is B` was false for `class C implements A, B`).
var passed = 0
var failed = 0

def check(name, cond):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("FAIL " + name)

interface A:
    def a(self): pass
interface B:
    def b(self): pass
interface Z:
    def z(self): pass

class C implements A, B:
    def a(self): return 1
    def b(self): return 2

class D implements B, A:
    pass

class E(C):
    pass

class F(D) implements Z:
    pass

check("first interface", C() is A)
check("second interface", C() is B)
check("not an unrelated one", not (C() is Z))
check("order does not matter", D() is A and D() is B)
check("isinstance, both", isinstance(C(), A) and isinstance(C(), B))
check("through a base class", E() is A and E() is B)
check("a base's interfaces and its own", F() is A and F() is B and F() is Z)
check("is not", (C() is not Z) and not (C() is not B))
check("__mro__ lists the interfaces", [c.__name__ for c in C.__mro__] == ["C", "A", "B", "object"])
check("__mro__ keeps the written order", [c.__name__ for c in D.__mro__] == ["D", "B", "A", "object"])
check("__bases__ of an implementing class", [c.__name__ for c in C.__bases__] == ["A", "B"])
check("methods still work", C().a() == 1 and C().b() == 2)

print("Results: " + str(passed) + " passed, " + str(failed) + " failed")
if failed > 0:
    print("=== VM_AUDIT138 FAILED ===")
else:
    print("=== VM_AUDIT138 PASSED ===")
