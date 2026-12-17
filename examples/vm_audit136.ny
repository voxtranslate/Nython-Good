# nython: python
# examples/vm_audit136.ny - round 91, part 4: PEP 695 type parameters and `type` statements.
# Python-language source (3.12 syntax); the same checks pass under python3.12.
import sys, typing
from typing import TypeVar, ParamSpec, TypeVarTuple, Generic, TypeAliasType

passed = 0
failed = 0


def check(name, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("FAIL %s %s" % (name, detail))


def raises(exc, fn, *a):
    try:
        fn(*a)
    except exc:
        return True
    except Exception:
        return False
    return False


# -- functions ---------------------------------------------------------------------
def ident[T](x: T) -> T:
    return x


check("generic function runs", ident(3) == 3 and ident("a") == "a")
tp = ident.__type_params__
check("__type_params__", len(tp) == 1 and isinstance(tp[0], TypeVar) and tp[0].__name__ == "T", tp)
check("annotations see the parameter", ident.__annotations__["x"] is tp[0] and ident.__annotations__["return"] is tp[0])
check("repr has no variance prefix (inferred)", repr(tp[0]) == "T" and tp[0].__infer_variance__)
check("variance flags", tp[0].__covariant__ is False and tp[0].__contravariant__ is False)


def bounded[T: int](x: T) -> T:
    return x


T1 = bounded.__type_params__[0]
check("bound is read lazily", T1.__bound__ is int and T1.__constraints__ == ())


def constrained[T: (int, str)](x: T) -> T:
    return x


T2 = constrained.__type_params__[0]
check("constraints", T2.__constraints__ == (int, str) and T2.__bound__ is None, (T2.__constraints__, T2.__bound__))


def later[T: Later](x: T):
    return x


class Later:
    pass


check("a bound may name a class defined later", later.__type_params__[0].__bound__ is Later)


def many[T, *Ts, **P](a: T, *args: *Ts):
    return (a, args)


ps = many.__type_params__
check("TypeVar, TypeVarTuple, ParamSpec", isinstance(ps[0], TypeVar) and isinstance(ps[1], TypeVarTuple) and isinstance(ps[2], ParamSpec), ps)
check("names", [p.__name__ for p in ps] == ["T", "Ts", "P"])
check("call through", many(1, 2, 3) == (1, (2, 3)))


async def agen[T](x: T) -> T:
    return x


check("async def with parameters", agen.__type_params__[0].__name__ == "T")


def deco(f):
    f.decorated = True
    return f


@deco
def decorated[T](x: T) -> T:
    return x


check("a decorator applies to the generic function", decorated.decorated and decorated.__type_params__[0].__name__ == "T" and decorated(5) == 5)

# -- classes ------------------------------------------------------------------------
class Box[T]:
    def __init__(self, v: T):
        self.v = v

    def get(self) -> T:
        return self.v

    def map[U](self, f: "typing.Callable[[T], U]") -> "Box[U]":
        return Box(f(self.v))


b = Box(2)
check("generic class", b.get() == 2 and b.map(lambda x: x * 3).get() == 6)
check("class __type_params__", len(Box.__type_params__) == 1 and Box.__type_params__[0].__name__ == "T")
check("Generic is a base", Generic in Box.__mro__)
check("subscription", Box[int].__origin__ is Box and Box[int].__args__ == (int,))
check("method's own parameter", Box.map.__type_params__[0].__name__ == "U")
check("__parameters__", Box.__parameters__ == (Box.__type_params__[0],))


class Pair[K, V]:
    def __init__(self, k: K, v: V):
        self.k, self.v = k, v


check("two parameters", [p.__name__ for p in Pair.__type_params__] == ["K", "V"] and Pair[int, str].__args__ == (int, str))


class Base:
    base = True


class Child[T](Base):
    pass


check("explicit bases are kept", Child.base and Base in Child.__mro__ and Generic in Child.__mro__)
check("the name binds the class", Box.__name__ == "Box" and Box.__qualname__ == "Box")

# -- type statements -------------------------------------------------------------------
type Num = int | float
check("type statement", isinstance(Num, TypeAliasType) and Num.__name__ == "Num" and repr(Num) == "Num")
check("__value__", Num.__value__ == (int | float))
check("no type parameters", Num.__type_params__ == ())

type Missing = ThisIsDefinedLater
check("evaluated lazily", raises(NameError, lambda: Missing.__value__))
ThisIsDefinedLater = 42
check("and then it works", Missing.__value__ == 42)

type ListOf[T] = list[T]
check("generic alias", ListOf.__type_params__[0].__name__ == "T" and ListOf[int].__origin__ is ListOf and ListOf[int].__args__ == (int,))
check("alias value", ListOf.__value__ == list[ListOf.__type_params__[0]])
check("subscripting a plain alias is an error", raises(TypeError, lambda: Num[int]))
check("an alias is not callable", raises(TypeError, lambda: Num()))
check("in a union", (Num | None) == typing.Union[Num, None])
check("module", Num.__module__ == "__main__")

# -- the functional form --------------------------------------------------------------------
Alias = TypeAliasType("Alias", list[int])
check("TypeAliasType()", Alias.__name__ == "Alias" and Alias.__value__ == list[int])
V = TypeVar("V", infer_variance=True)
check("TypeVar(infer_variance=True)", V.__infer_variance__ and repr(V) == "V")
check("infer_variance with variance is an error", raises(ValueError, lambda: TypeVar("W", covariant=True, infer_variance=True)))

# -- scopes -------------------------------------------------------------------------------------
def outer():
    def inner[S](x: S) -> S:
        return x
    return inner(7), inner.__type_params__[0].__name__


check("inside a function", outer() == (7, "S"))


class Holder:
    def m[Q](self, x: Q) -> Q:
        return x


check("a method with parameters", Holder().m(4) == 4 and Holder.m.__type_params__[0].__name__ == "Q")

print("Results: %d passed, %d failed" % (passed, failed))
if failed:
    print("=== VM_AUDIT136 FAILED ===")
else:
    print("=== VM_AUDIT136 PASSED ===")
