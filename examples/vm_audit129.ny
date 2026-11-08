# vm_audit129.ny - dict keys are objects (round 88, part N).
# nython: python    (this file is Python-language source: it runs under python3 too)
#
# A dict stores each key as its canonical text (NyStr.hpp's key_of_*), which
# is what makes d[1] find a key True and d[2] find 2.0. Every place keys came
# back out rebuilt them from that text: {True: 'a', 2.0: 'b'} printed as
# {1: 'a', 2: 'b'}, an int or str subclass's instance came back as a plain
# int or str, a tuple holding True as (1, ...), and on the VM a frozenset key
# came back as None. A dict now keeps, for each entry, the key object first
# stored for it - only when the text would not give it back (NyOrderedMap's
# okeys_), so a dict of str or int keys costs nothing more - and gives it
# back everywhere a key comes out, with CPython's rules for which object
# stays (the first one inserted; a set intersection's smaller operand's;
# a dict view intersection's as _PyDictView_Intersect picks it).
#
#  1. literals, assignment, update, setdefault, fromkeys: the first key stays
#  2. every place keys come out: iteration, views, popitem, copies, |, **,
#     repr, ==, sorted/min/max, unpacking, zip/enumerate
#  3. builtin subclasses' instances and objects with __eq__/__hash__ as keys
#  4. -0.0 / 0 / False, big numbers, NaN
#  5. json, pickle (byte for byte as CPython), copy, deepcopy
#  6. collections: OrderedDict, defaultdict, Counter, ChainMap; dict subclasses
#  7. sets and frozensets, and the dict views' set operations with them
#  8. the collectors see the key objects (freed with the dict, cycles through
#     a key collected)
#  9. builtin subclasses in Python-language source (HANDOFF §0z6's list)
# 10. what tools/difftest.py --stateful found, as its minimal programs
# 11. collections' Counter, OrderedDict, defaultdict as dict subclasses, ChainMap's
#     views; a dict subclass's own dunders; super() in a method fetched from its class
#
#     ./build/nython-cli examples/vm_audit129.ny
#     ./build/nython-cli --vm examples/vm_audit129.ny
#     python3 examples/vm_audit129.ny

import sys, json, pickle, copy, collections, gc, weakref
from fractions import Fraction

NYTHON = sys.implementation.name == "nython"
results = []

def check(name, got, want):
    results.append([name, repr(got) == repr(want), got, want])

def raises(f):
    try:
        f()
    except Exception as e:
        return type(e).__name__ + ": " + str(e)
    return "no exception"

def val(f):
    # f()'s value, or its exception as text (a check that fails does not
    # stop the others)
    try:
        return f()
    except Exception as e:
        return type(e).__name__ + ": " + str(e)

def show(x):
    # the repr and the type of each key (element) - what CPython gives back
    return [repr(x), [type(k).__name__ for k in x]]

class I(int): pass
class S(str): pass
class F(float): pass
class T(tuple): pass
class B(bytes): pass
class FS(frozenset): pass
class E:
    # equal to the number it holds and hashed as it is
    def __init__(self, v):
        self.v = v
    def __eq__(self, o):
        return (o.v if isinstance(o, E) else o) == self.v
    def __hash__(self):
        return hash(self.v)
    def __repr__(self):
        return "E(%r)" % (self.v,)

# ── 1. the first key object stays ───────────────────────────────────────────
check("1.1 a literal keeps True and 2.0", show({True: 'a', 2.0: 'b'}), ["{True: 'a', 2.0: 'b'}", ['bool', 'float']])
check("1.2 ... and finds them by 1 and 2", [{True: 'a'}[1], {2.0: 'b'}[2], {1: 'c'}[True], {2: 'd'}[2.0]], ['a', 'b', 'c', 'd'])
check("1.3 {1: 'a', True: 'b'}: the first key, the last value", show({1: 'a', True: 'b'}), ["{1: 'b'}", ['int']])
check("1.4 {True: 'a', 1: 'b', 1.0: 'c'}", show({True: 'a', 1: 'b', 1.0: 'c'}), ["{True: 'c'}", ['bool']])
d = {1: 'a'}
d[True] = 'b'
check("1.5 d[True] = v on a key 1 keeps 1", show(d), ["{1: 'b'}", ['int']])
d = {True: 'a'}
d[1] = 'b'
d[1.0] = 'c'
check("1.6 d[1] = v on a key True keeps True", show(d), ["{True: 'c'}", ['bool']])
d = {1: 'x'}
d.update({True: 'y', 2.0: 'z'})
check("1.7 update keeps the key there and adds 2.0", show(d), ["{1: 'y', 2.0: 'z'}", ['int', 'float']])
d = {}
d.setdefault(True, []).append(1)
d.setdefault(1, []).append(2)
check("1.8 setdefault: the first key, one list", show(d), ["{True: [1, 2]}", ['bool']])
check("1.9 dict.fromkeys([1.0, 2])", show(dict.fromkeys([1.0, 2])), ["{1.0: None, 2: None}", ['float', 'int']])
check("1.10 dict.fromkeys([1.0, 1, True])", show(dict.fromkeys([1.0, 1, True])), ["{1.0: None}", ['float']])
check("1.11 a comprehension", show({k: 0 for k in [True, 1, 1.0]}), ["{True: 0}", ['bool']])
check("1.12 dict(pairs)", show(dict([(True, 1), (1, 2)])), ["{True: 2}", ['bool']])
check("1.13 dict(zip(...))", show(dict(zip([2.0, 2], 'ab'))), ["{2.0: 'b'}", ['float']])
d = {1.0: 'a'}
del d[1]
d[1] = 'b'
check("1.14 deleted, then stored again: the new key", show(d), ["{1: 'b'}", ['int']])
d = {1.0: 'a'}
check("1.15 pop(True) of a key 1.0", [d.pop(True), show(d)], ['a', ['{}', []]])
d = {True: 1}
check("1.16 popitem gives the key object", [d.popitem(), d], [(True, 1), {}])
check("1.17 a tuple holding True", show({(True, 1): 2}), ["{(True, 1): 2}", ['tuple']])
check("1.18 ... its items' types", [type(x).__name__ for x in list({(True, 1.0): 2})[0]], ['bool', 'float'])
check("1.19 a frozenset holding True", show({frozenset({True}): 1}), ["{frozenset({True}): 1}", ['frozenset']])
check("1.20 a frozenset key is a frozenset (it read back as None on the VM)", [type(list({frozenset({1, 2}): 0})[0]).__name__, sorted(list({frozenset({1, 2}): 0})[0])], ['frozenset', [1, 2]])
check("1.21 str and int keys as they were", show({'a': 1, 2: 'b', 'c': 3}), ["{'a': 1, 2: 'b', 'c': 3}", ['str', 'int', 'str']])

# ── 2. everywhere keys come out ─────────────────────────────────────────────
d = {True: 'a', 2.0: 'b', 'c': 3}
check("2.1 iteration", [type(k).__name__ for k in d], ['bool', 'float', 'str'])
check("2.2 list(d)", list(d), [True, 2.0, 'c'])
check("2.3 keys() / items()", [list(d.keys()), list(d.items())], [[True, 2.0, 'c'], [(True, 'a'), (2.0, 'b'), ('c', 3)]])
check("2.4 the views' reprs", [repr({True: 'a'}.keys()), repr({True: 'a'}.items())], ["dict_keys([True])", "dict_items([(True, 'a')])"])
check("2.5 for k, v in d.items()", [(type(k).__name__, v) for k, v in d.items()], [('bool', 'a'), ('float', 'b'), ('str', 3)])
check("2.6 reversed(d)", list(reversed({True: 0, 2.0: 1})), [2.0, True])
check("2.7 next(iter(d))", repr(next(iter({2.0: 1}))), '2.0')
check("2.8 d.copy() / dict(d) / {**d}", [show(d.copy()), show(dict(d)), show({**d})], [show(d)] * 3)
check("2.9 {**a, **b}: a's key objects", [show({**{True: 1}, **{1: 2}}), show({**{1: 2}, **{True: 1}})], [["{True: 2}", ['bool']], ["{1: 1}", ['int']]])
check("2.10 a | b: a's key objects", [show({True: 1} | {1: 2}), show({1: 2} | {True: 1})], [["{True: 2}", ['bool']], ["{1: 1}", ['int']]])
e = {1: 'x'}
e |= {True: 'y', 2.0: 'z'}
check("2.11 |= as update", show(e), ["{1: 'y', 2.0: 'z'}", ['int', 'float']])
check("2.12 str() / repr()", [str({True: 1, -0.0: 2}), repr({2.0: None})], ["{True: 1, -0.0: 2}", "{2.0: None}"])
check("2.13 == compares keys by value", [{True: 1} == {1.0: 1}, {I(1): 1} == {1: 1}, {True: 1} != {1: 2}], [True, True, True])
check("2.14 sorted(d)", sorted({2.0: 1, True: 2, 0.5: 3}), [0.5, True, 2.0])
check("2.15 max / min of a dict", [repr(max({True: 0, 0.5: 1})), repr(min({2.0: 0, 3: 1}))], ['True', '2.0'])
a, b = {True: 'a', 2.0: 'b'}
check("2.16 unpacking a dict", [repr(a), repr(b)], ['True', '2.0'])
check("2.17 [*d] / tuple(d) / set(d)", [[*{True: 0}], tuple({2.0: 0}), show(set({True: 1, 2.0: 2}))], [[True], (2.0,), ["{True, 2.0}", ['bool', 'float']]])
check("2.18 enumerate / zip", [list(enumerate({True: 0})), list(zip({1.0: 0}, 'x'))], [[(0, True)], [(1.0, 'x')]])
check("2.19 a comprehension over a dict", [repr(k) for k in {True: 0, 2.0: 1}], ['True', '2.0'])
check("2.20 values() unchanged", list({True: 'a', 2.0: 'b'}.values()), ['a', 'b'])
check("2.21 in / get by an equal key", [1 in {True: 0}, {2.0: 'x'}.get(2), 2 in {2.0: 1}.keys()], [True, 'x', True])

# ── 3. subclass instances and objects with __eq__/__hash__ ──────────────────
check("3.1 an int subclass's instance", show({I(5): 1}), ["{5: 1}", ['I']])
check("3.2 a str subclass's instance, found by the str", [show({S("x"): 1}), {S("x"): 1}["x"]], [["{'x': 1}", ['S']], 1])
check("3.3 float / tuple / bytes / frozenset subclasses", [show({F(2.5): 0}), show({T((1, 2)): 1}), show({B(b'a'): 1}), show({FS({1}): 2})],
      [["{2.5: 0}", ['F']], ["{(1, 2): 1}", ['T']], ["{b'a': 1}", ['B']], ["{FS({1}): 2}", ['FS']]])
check("3.4 a tuple holding an I", type(list({(I(1), 2): 0})[0][0]).__name__, 'I')
check("3.5 a plain key first, then the subclass's: the plain one stays", show({1: 'a', I(1): 'b'}), ["{1: 'b'}", ['int']])
check("3.6 the subclass's first", show({I(1): 'a', 1: 'b', True: 'c'}), ["{1: 'c'}", ['I']])
check("3.7 E(1) and 1 are one key (E's __eq__/__hash__)", [show({1: 'a', E(1): 'b'}), show({E(1): 'a', 1: 'b'})], [["{1: 'b'}", ['int']], ["{E(1): 'b'}", ['E']]])
e1 = E(7)
e2 = E(7)
d1 = {e1: 'first'}
d2 = {e2: 'second'}
check("3.8 equal objects in two dicts: each dict its own", [list(d1)[0] is e1, list(d2)[0] is e2, d1[e2], d2[e1]], [True, True, 'first', 'second'])
check("3.9 Fraction(1) as a key", [show({Fraction(1): 'x'}), {Fraction(1): 'x'}[1], show({1: 'x', Fraction(1): 'y'})],
      [["{Fraction(1, 1): 'x'}", ['Fraction']], 'x', ["{1: 'y'}", ['int']]])
check("3.10 complex(1, 0) and 1", [show({complex(1, 0): 'x', 1: 'y'}), show({1: 'x', complex(1, 0): 'y'})],
      [["{(1+0j): 'y'}", ['complex']], ["{1: 'y'}", ['int']]])
s1 = S("k")
check("3.11 the very object comes back", list({s1: 0})[0] is s1, True)
check("3.12 a str subclass key in **kwargs is still a str", (lambda **kw: kw["a"])(**{S("a"): 5}), 5)

# ── 4. -0.0, 0, False; big numbers; NaN ─────────────────────────────────────
check("4.1 -0.0, 0 and False are one key (the first)", [show({-0.0: 1, 0: 2, False: 3}), show({False: 1, 0.0: 2})],
      [["{-0.0: 3}", ['float']], ["{False: 2}", ['bool']]])
check("4.2 2**64 and float(2**64)", [show({2 ** 64: 'a', float(2 ** 64): 'b'}), show({float(2 ** 64): 1})],
      [["{18446744073709551616: 'b'}", ['int']], ["{1.8446744073709552e+19: 1}", ['float']]])
check("4.3 a big int subclass", show({I(2 ** 64): 1}), ["{18446744073709551616: 1}", ['I']])
nan = float('nan')
check("4.4 a NaN key is found by itself", [{nan: 1}[nan], nan in {nan: 1}, len({nan: 1, nan: 2})], [1, True, 1])
check("4.5 a NaN key's repr and type", show({nan: 0}), ["{nan: 0}", ['float']])

# ── 5. json, pickle, copy ───────────────────────────────────────────────────
check("5.1 json.dumps writes True / 2.0 / None / -0.0 keys as CPython",
      json.dumps({True: 1, 2.0: 2, None: 3, -0.0: 4, 1.5: 5}), '{"true": 1, "2.0": 2, "null": 3, "-0.0": 4, "1.5": 5}')
check("5.2 json.dumps of subclass keys", json.dumps({I(5): 1, F(2.5): 2, S('k'): 3}), '{"5": 1, "2.5": 2, "k": 3}')
check("5.3 json.dumps sort_keys with a bool key", json.dumps({2: 'b', True: 'a'}, sort_keys=True), '{"true": "a", "2": "b"}')
check("5.4 pickle protocol 2, byte for byte", pickle.dumps({True: 1, 2.0: 'b', -0.0: 3}, 2),
      b'\x80\x02}q\x00(\x88K\x01G@\x00\x00\x00\x00\x00\x00\x00X\x01\x00\x00\x00bq\x01G\x80\x00\x00\x00\x00\x00\x00\x00K\x03u.')
check("5.5 pickle protocol 0", pickle.dumps({True: 1}, 0), b'(dp0\nI01\nI1\ns.')
check("5.6 pickle protocol 4, a tuple key", pickle.dumps({(True, 1.0): None}, 4),
      b'\x80\x04\x95\x11\x00\x00\x00\x00\x00\x00\x00}\x94\x88G?\xf0\x00\x00\x00\x00\x00\x00\x86\x94Ns.')
check("5.7 pickle round trip", show(pickle.loads(pickle.dumps({True: 'a', 2.0: 'b', (False, 1): 'c'}))),
      ["{True: 'a', 2.0: 'b', (False, 1): 'c'}", ['bool', 'float', 'tuple']])
check("5.8 copy.copy / copy.deepcopy", [show(copy.copy({True: 1})), show(copy.deepcopy({True: 1, 2.0: 2}))],
      [["{True: 1}", ['bool']], ["{True: 1, 2.0: 2}", ['bool', 'float']]])
check("5.9 deepcopy of a subclass key", type(list(copy.deepcopy({I(3): 0}))[0]).__name__, 'I')

# ── 6. collections and dict subclasses ──────────────────────────────────────
od_repr = "OrderedDict([(True, 2)])" if sys.version_info < (3, 12) else "OrderedDict({True: 2})"   # (3.12's repr)
check("6.1 OrderedDict", show(collections.OrderedDict([(True, 1), (1, 2)])), [od_repr, ['bool']])
dd = collections.defaultdict(int)
dd[True] += 1
dd[1] += 1
check("6.2 defaultdict", [list(dd.items()), type(list(dd)[0]).__name__], [[(True, 2)], 'bool'])
check("6.3 Counter", [list(collections.Counter([1.0, 1, True]).items()), type(list(collections.Counter([1.0, 1, True]))[0]).__name__], [[(1.0, 3)], 'float'])
cm = collections.ChainMap({True: 1}, {1: 2, 2.0: 3})
check("6.4 ChainMap iterates its maps' keys (the last map's first)", [repr(k) for k in cm], ['1', '2.0'])
check("6.5 ChainMap lookups", [cm[1], cm[2], cm[True]], [1, 3, 1])
class D2(dict): pass
dz = D2({True: 1})
dz[1] = 2
check("6.6 a dict subclass's instance", [show(dz), type(dz).__name__], [["{True: 2}", ['bool']], 'D2'])

# ── 7. sets, frozensets, and the views' set operations ──────────────────────
check("7.1 a set keeps its first element", [show({True, 1}), show({1, True}), show(set([1.0, 1])), show(frozenset([1.0, 1]))],
      [["{True}", ['bool']], ["{1}", ['int']], ["{1.0}", ['float']], ["frozenset({1.0})", ['float']]])
check("7.2 | keeps the left one", [show({1} | {True}), show({True} | {1}), show({1}.union([True, 2.0]))],
      [["{1}", ['int']], ["{True}", ['bool']], ["{1, 2.0}", ['int', 'float']]])
check("7.3 & keeps the smaller set's (the right one if as big)",
      [show({1} & {True}), show({True} & {1}), show({1, 2} & {True}), show({True} & {1, 2})],
      [["{True}", ['bool']], ["{1}", ['int']], ["{True}", ['bool']], ["{True}", ['bool']]])
check("7.4 & of two sets of two and three", show({True, 2} & {1, 2, 3}), ["{True, 2}", ['bool', 'int']])
check("7.5 intersection(iterable) keeps the iterable's", [show({1, 2}.intersection([True, 2.0])), show({1.0}.intersection([1]))],
      [["{True, 2.0}", ['bool', 'float']], ["{1}", ['int']]])
s = {1, 2}
s &= {True}
t = {1}
t &= {True, 5}
u = {1, 2}
u.intersection_update([2.0])
check("7.6 &= / intersection_update", [show(s), show(t), show(u)], [["{True}", ['bool']], ["{1}", ['int']], ["{2.0}", ['float']]])
s = {1, 2}
s ^= {True, 3}
t = {1}
t.symmetric_difference_update([True, 2.0])
check("7.7 ^= / symmetric_difference_update", [sorted(s), show(t)], [[2, 3], ["{2.0}", ['float']]])
check("7.8 a frozenset member", show({frozenset({True})}), ["{frozenset({True})}", ['frozenset']])
check("7.9 subclass members", [show({I(1), 1}), show({S('a')}), show({1} | {F(1.0)})], [["{1}", ['I']], ["{'a'}", ['S']], ["{1}", ['int']]])
check("7.10 keys() & a set at least as big: the view's keys", [show({True: 1}.keys() & {1}), show({1} & {True: 1}.keys()), show({1: 2}.keys() & {True})],
      [["{True}", ['bool']], ["{True}", ['bool']], ["{1}", ['int']]])
check("7.11 keys() & keys(): the smaller view's", [show({True: 1, 2: 0}.keys() & {1: 1}.keys()), show({1: 1}.keys() & {True: 1, 2: 0}.keys())],
      [["{1}", ['int']], ["{1}", ['int']]])
check("7.12 keys() & a list / items() & a set", [show({True: 1}.keys() & [1, 1.0]), show({1: 1}.items() & {(True, 1)})],
      [["{1}", ['int']], ["{(1, 1)}", ['tuple']]])
check("7.13 keys() | - ^", [show({1: 0}.keys() | {True}), show({True} | {1: 0}.keys()), show({1: 0, 2: 0}.keys() - {True}), show({1: 0}.keys() ^ {True, 3})],
      [["{1}", ['int']], ["{True}", ['bool']], ["{2}", ['int']], ["{3}", ['int']]])
check("7.14 keys() == / <= a set", [{True: 0, 2.0: 1}.keys() == {1, 2}, {True: 0}.keys() <= {1, 3}], [True, True])

# ── 8. the collectors see the key objects ───────────────────────────────────
k = F(1.0)
w = weakref.ref(k)
d = {k: 'v'}
del k
check("8.1 a key object kept by the dict alone", [w() is not None, type(list(d)[0]).__name__], [True, 'F'])
del d
gc.collect()
check("8.2 ... freed with the dict", w() is None, True)
k = F(2.0)
w = weakref.ref(k)
d = {k: 'v'}
k.back = d          # a cycle through the key object
del k, d
gc.collect()
check("8.3 a cycle through a key object is collected", w() is None, True)
k = F(3.0)
w = weakref.ref(k)
d = {3: 'x'}
d[k] = 'y'          # an entry there already: the dict does not keep k
del k
gc.collect()
check("8.4 a key object not stored is not kept", [w() is None, show(d)], [True, ["{3: 'y'}", ['int']]])
d = {F(4.0): 1}
del d[4]
check("8.5 a deleted entry's key object goes", show(d), ['{}', []])

# ── 9. builtin subclasses in Python-language source (§0z6) ──────────────────
class L(list): pass
class DS(dict): pass
check("9.1 L(2): an int is not iterable here", raises(lambda: L(2)), "TypeError: 'int' object is not iterable")
check("9.2 DS(2)", raises(lambda: DS(2)), "TypeError: 'int' object is not iterable")
check("9.3 L('ab') / L(range(2)) still iterate", val(lambda: [L('ab'), L(range(2))]), [['a', 'b'], [0, 1]])
check("9.4 1 + S('1')", raises(lambda: 1 + S('1')), "TypeError: unsupported operand type(s) for +: 'int' and 'S'")
check("9.5 S('1') + 1", raises(lambda: S('1') + 1), 'TypeError: can only concatenate str (not "int") to str')
check("9.6 1 + L()", raises(lambda: 1 + L()), "TypeError: unsupported operand type(s) for +: 'int' and 'L'")
check("9.7 S + str and L + list still work", val(lambda: [S('a') + 'b', L([1]) + [2], 'a' + S('b'), [1] + L([2])]), ['ab', [1, 2], 'ab', [1, 2]])
check("9.8 abs(S('s'))", raises(lambda: abs(S('s'))), "TypeError: bad operand type for abs(): 'S'")
check("9.9 ord(L())", raises(lambda: ord(L())), "TypeError: ord() expected string of length 1, but L found")
check("9.10 comparisons name the subclass", [raises(lambda: L() < 1), raises(lambda: S('a') < 1)],
      ["TypeError: '<' not supported between instances of 'L' and 'int'", "TypeError: '<' not supported between instances of 'S' and 'int'"])
check("9.11 '%' with a non-tuple sequence: a mapping, nothing converted", [val(lambda: 's' % [1]), val(lambda: 's' % range(2)), val(lambda: 's' % L([1])), val(lambda: '%s' % [1])], ['s', 's', 's', '[1]'])
check("9.12 '%(a)s' % [1]", raises(lambda: '%(a)s' % [1]), "TypeError: list indices must be integers or slices, not str")
check("9.13 '%' with a tuple or a str still counts", [raises(lambda: 's' % (1,)), raises(lambda: 's' % 'x')],
      ["TypeError: not all arguments converted during string formatting"] * 2)
class C1(int):
    def __getitem__(self, i):
        if i >= 3:
            raise IndexError(i)
        return i * 10
check("9.14 max of int subclass instances with __getitem__ compares the ints", val(lambda: [max(C1(1), C1(2)), type(max(C1(1), C1(2))).__name__]), [2, 'C1'])
check("9.15 list(C1(1)) uses __getitem__", val(lambda: list(C1(1))), [0, 10, 20])
class G:
    def __getitem__(self, i):
        if i >= 2:
            raise IndexError
        return [5, 1][i]
check("9.16 max's message names the class", raises(lambda: max(G(), 3)), "TypeError: '>' not supported between instances of 'int' and 'G'")

# ── 10. what the stateful tester found (minimal programs) ───────────────────
# tools/difftest.py --stateful's findings, reduced (ddmin over the operations,
# then the keys), each with the check it became.
def _ior(a, b):
    a |= b
    return a
def _iand(a, b):
    a &= b
    return a
s1 = {'b'}
_ior(s1, {'b', b'a'})
check("10.1 s |= t changes s itself (an alias sees it)", sorted(map(repr, s1)), ["'b'", "b'a'"])
k4 = F(1.0)
s0 = {k4}
s1 = {k4, b'a'}
_iand(s1, s0)
check("10.2 s &= t changes s itself", show(s1), ["{1.0}", ['F']])
s = {1, 2}
t = s
t -= {1}
u = s
u ^= {2, 5}
check("10.3 -= and ^= too", [s is t, s is u, sorted(s)], [True, True, [5]])
d2 = {I(1): 1}
alias = d2
d2 |= {I(1): 0, 2: 'x'}
check("10.4 d |= e changes d itself, keeping its key object", [alias is d2, show(alias), list(alias.values())], [True, ["{1: 0, 2: 'x'}", ['I', 'int']], [0, 'x']])
d2 |= [(3, 'p')]
check("10.5 d |= pairs (CPython's dict_ior takes any update argument)", list(d2.items())[-1], (3, 'p'))
fs = frozenset({1})
fs_alias = fs
fs |= {2}
check("10.6 a frozenset's |= makes a new one", [fs_alias is fs, sorted(fs), sorted(fs_alias)], [False, [1, 2], [1]])
def keys_changed(d, k):
    seen = []
    for x in d:
        seen.append(x)
        d.pop(x)
        d[k] = 0
    return seen
check("10.7 a key deleted and another added in a loop: 'keys changed'", raises(lambda: keys_changed({b'a': 0}, b'a')), "RuntimeError: dictionary keys changed during iteration")
def keys_changed_iter():
    d = {1: 0}
    it = iter(d)
    next(it)
    del d[1]
    d[2] = 0
    return next(it)
check("10.8 ... and through an iterator object", raises(keys_changed_iter), "RuntimeError: dictionary keys changed during iteration")
def size_changed(d):
    for x in d:
        d[x + 100] = 0
check("10.9 a size change is still its own error", raises(lambda: size_changed({1: 0})), "RuntimeError: dictionary changed size during iteration")
check("10.10 pickle of a float subclass key (a NameError before)", [pickle.dumps({F(1.0): 0}, 2), show(pickle.loads(pickle.dumps({F(1.0): 0})))],
      [b'\x80\x02}q\x00c__main__\nF\nq\x01G?\xf0\x00\x00\x00\x00\x00\x00\x85q\x02\x81q\x03K\x00s.', ["{1.0: 0}", ['F']]])
check("10.11 KeyError of a subclass's instance shows its repr", [raises(lambda: {}[I(0)]), raises(lambda: {}[FS({1})]), str(KeyError(I(3)))],
      ["KeyError: 0", "KeyError: FS({1})", "3"])
check("10.12 a program's class named like a Nython builtin (E) is in globals()", ['E' in globals(), pickle.dumps(E(1), 2)],
      [True, b'\x80\x02c__main__\nE\nq\x00)\x81q\x01}q\x02X\x01\x00\x00\x00vq\x03K\x01sb.'])
check("10.13 Counter(mapping) copies an empty Counter's counts; most_common is stable",
      [list(collections.Counter({1: 'w'}).items()), collections.Counter('abracadabra').most_common(2), repr(collections.Counter({1: 'w', 2: 3}))],
      [[(1, 'w')], [('a', 5), ('b', 2)], "Counter({1: 'w', 2: 3})"])
check("10.14 pickle of a Counter, byte for byte", pickle.dumps(collections.Counter({True: 2, 'a': 1}), 2),
      b'\x80\x02ccollections\nCounter\nq\x00}q\x01(\x88K\x02X\x01\x00\x00\x00aq\x02K\x01u\x85q\x03Rq\x04.')
check("10.15 OrderedDict.fromkeys keeps the first key object", list(collections.OrderedDict.fromkeys([1.0, 1, True])), [1.0])
check("10.16 x is x of a NaN", [nan is nan, nan == nan], [True, False])
check("10.17 a frozenset subclass key survives deepcopy and pickle", [show(copy.deepcopy({FS({1}): 0})), show(pickle.loads(pickle.dumps({FS({1}): 0})))],
      [["{FS({1}): 0}", ['FS']], ["{FS({1}): 0}", ['FS']]])
check("10.18 ... and pickles as CPython's set_reduce", [pickle.dumps({FS({1}): []}, 0), pickle.dumps(FS({1}), 2)],
      [b'(dp0\nc__main__\nFS\np1\n((lp2\nI1\natp3\nRp4\n(lp5\ns.', b'\x80\x02c__main__\nFS\nq\x00]q\x01K\x01a\x85q\x02Rq\x03.'])
class H:
    def __init__(self, n):
        self.n = n
    def __repr__(self):
        return "H%d" % self.n
check("10.19 KeyError of an object shows its __repr__", raises(lambda: {}[H(2)]), "KeyError: H2")
od = collections.OrderedDict([(1, 'a')])
od_alias = od
od |= {True: 'b', 3: 'c'}
check("10.20 OrderedDict |= in place, | of a dict and an OrderedDict", [od_alias is od, list(od.items()), type(od | {4: 'd'}).__name__, list(({0: 'z'} | od).items())[0]],
      [True, [(1, 'b'), (3, 'c')], 'OrderedDict', (0, 'z')])
e = {}
e.update(collections.Counter([1.0, 1, True]))
check("10.21 dict.update of a mapping that is no dict reads its keys", show(e), ["{1.0: 3}", ['float']])
c = collections.Counter('aab')
c_alias = c
c |= collections.Counter('bbb')
check("10.22 Counter |= in place (a multiset union)", [c_alias is c, sorted(c.items())], [True, [('a', 2), ('b', 3)]])
class DS2(dict): pass
class SS(set): pass
def in_fn(a, b):
    a |= b
    return a
d = {}
r = in_fn(d, DS2({S('b'): 1}))
check("10.23 d |= <dict subclass> in a function: d's own __ior__ first", [r is d, show(d)], [True, ["{'b': 1}", ['S']]])
s = {1}
r = in_fn(s, SS({True, 2}))
check("10.24 s |= <set subclass>: in place", [r is s, sorted(s)], [True, [1, 2]])
check("10.25 pickle of a dict with an object key (the VM wrote None)", list(pickle.loads(pickle.dumps({H(3): 0})).keys())[0].n, 3)
c = collections.Counter('ab')
c |= {'a': 5, 'z': 0}
check("10.26 Counter |= a plain dict", sorted(c.items()), [('a', 5), ('b', 1)])
check("10.27 reversed(Counter(...))", list(reversed(collections.Counter([2.0, 2.0, 'x']))), ['x', 2.0])
def grow_counter():
    c = collections.Counter('a')
    for k in c:
        c['new'] = 1
check("10.28 a Counter changed in a loop", raises(grow_counter), "RuntimeError: dictionary changed size during iteration")
def od_mutated():
    o = collections.OrderedDict.fromkeys('ab')
    for k in o:
        o['z'] = 1
def od_last_popped():
    o = collections.OrderedDict.fromkeys('b')
    seen = []
    for k in o:
        seen.append(k)
        o.pop(k)
    return seen
check("10.29 OrderedDict iterates as CPython's odict iterator", [raises(od_mutated), od_last_popped(), list(reversed(collections.OrderedDict.fromkeys('xyz')))],
      ["RuntimeError: OrderedDict mutated during iteration", ['b'], ['z', 'y', 'x']])
check("10.30 defaultdict / OrderedDict pickle byte for byte", [pickle.dumps(collections.defaultdict(int, {True: 2}), 2), pickle.dumps(collections.OrderedDict([(2.0, 1)]), 2)],
      [b'\x80\x02ccollections\ndefaultdict\nq\x00c__builtin__\nlong\nq\x01\x85q\x02Rq\x03\x88K\x02s.', b'\x80\x02ccollections\nOrderedDict\nq\x00)Rq\x01G@\x00\x00\x00\x00\x00\x00\x00K\x01s.'])
r = collections.Counter([1, 1]) | collections.OrderedDict.fromkeys([1])
check("10.31 Counter | OrderedDict is OrderedDict's (Counter declines)", [type(r).__name__, list(r.items())], ['OrderedDict', [(1, None)]])
check("10.32 dict | Counter is a dict", [type({'x': 1} | collections.Counter('a')).__name__, ({'x': 1} | collections.Counter('a'))], ['dict', {'x': 1, 'a': 1}])

c = collections.Counter([0])
check("10.33 Counter | dict is dict's reflected union; del of a missing element", [type(c | {0: 5}).__name__, c | {0: 5, 1: 2}, val(lambda: c.__delitem__(99))], ['dict', {0: 5, 1: 2}, None])

check("10.34 a list subclass's += / extend / a set subclass's update refuse an int here",
      [raises(lambda: L('s').__iadd__(1)), raises(lambda: L().extend(2)), raises(lambda: SS().update(3))],
      ["TypeError: 'int' object is not iterable"] * 3)
class LtOnly(str):
    def __lt__(self, o):
        raise AssertionError("max asked __lt__")
check("10.35 max asks item > best (__gt__ - here str's), not __lt__", [max(LtOnly('a'), LtOnly('b')), type(max(LtOnly('a'), LtOnly('b'))).__name__], ['b', 'LtOnly'])
check("10.36 an int subclass against a frozenset names the subclass", raises(lambda: I(1) < frozenset()), "TypeError: '<' not supported between instances of 'I' and 'frozenset'")
check("10.37 an int subclass still orders against floats and Fractions", [I(1) < 1.5, I(2) > Fraction(3, 2), F(2.5) >= I(2)], [True, True, True])
d = {1.0: 0, 2: []}
check("10.38 items ^ items cancels equal pairs before hashing them (dictitems_xor)",
      [sorted(d.items() ^ {2: [], 3: 'x'}.items()), d.items() ^ d.items(), raises(lambda: {1: []}.items() ^ {1: [0]}.items()), sorted({True: 1}.items() ^ {1: 1.0, 2: 2}.items())],
      [[(1.0, 0), (3, 'x')], set(), "TypeError: unhashable type: 'list'", [(2, 2)]])

# ── 11. collections' Counter, OrderedDict, defaultdict are dict subclasses;
#        ChainMap is a MutableMapping (round 88 follow-up) ────────────────────
from collections import Counter, OrderedDict, defaultdict, ChainMap
from collections.abc import KeysView, ItemsView, ValuesView, MutableMapping
import types

cc = Counter("abracadabra")
od = OrderedDict([(1, 'a'), (2.0, 'b'), ('x', 'c')])
dd = defaultdict(list, {1: [1]})
check("11.1 isinstance / issubclass dict, the MRO, MutableMapping",
      [[isinstance(x, dict) for x in (cc, od, dd)], [issubclass(t, dict) for t in (Counter, OrderedDict, defaultdict)],
       [[k.__name__ for k in t.__mro__] for t in (Counter, OrderedDict, defaultdict)],
       [isinstance(x, MutableMapping) for x in (cc, od, dd, ChainMap())]],
      [[True] * 3, [True] * 3, [['Counter', 'dict', 'object'], ['OrderedDict', 'dict', 'object'], ['defaultdict', 'dict', 'object']], [True] * 4])
check("11.2 dict's own methods on them (dict.__getitem__ calls __missing__)",
      [dict.__getitem__(cc, 'a'), dict.__getitem__(od, 1), dict.__getitem__(dd, 1), dict.__getitem__(cc, 'zz'),
       list(dict.keys(od)), dict.get(dd, 1), dict.get(cc, 'zz')],
      [5, 'a', [1], 0, [1, 2.0, 'x'], [1], None])
check("11.3 json.dumps of each as a dict",
      [json.dumps(Counter("aab")), json.dumps(OrderedDict([("b", 1), ("a", 2)])), json.dumps(defaultdict(int, x=1)),
       json.dumps(Counter("cab"), sort_keys=True), json.dumps({"k": OrderedDict(z=[Counter("q")])})],
      ['{"a": 2, "b": 1}', '{"b": 1, "a": 2}', '{"x": 1}', '{"a": 1, "b": 1, "c": 1}', '{"k": {"z": [{"q": 1}]}}'])
check("11.4 {**x} and dict(x) keep the key objects",
      [show({**od}), show(dict(od)), dict(dd), {**cc} == dict(cc), type({**od}).__name__],
      [show({1: 'a', 2.0: 'b', 'x': 'c'}), show({1: 'a', 2.0: 'b', 'x': 'c'}), {1: [1]}, True, 'dict'])
od2 = OrderedDict([('x', 'c'), (1, 'a'), (2, 'b')])
check("11.5 == with dicts either way; two OrderedDicts compare in order",
      [od == {1: 'a', 2: 'b', 'x': 'c'}, {1: 'a', 2: 'b', 'x': 'c'} == od, dd == {1: [1]}, {1: [1]} == dd,
       cc == dict(cc), dict(cc) == cc, od == od2, od != od2, od == OrderedDict(od), od == dict(od2), dict(od) != od2],
      [True, True, True, True, True, True, False, True, True, True, False])
check("11.6 Counter's comparisons (missing counts are zero) and its == with a dict",
      [Counter(a=1) == Counter(a=1, b=0), Counter(a=1) != Counter(a=2), Counter(a=1) == {'a': 1}, {'a': 1} == Counter(a=1),
       Counter(a=1) != {'a': 1}, Counter(a=1) < Counter(a=2), Counter(a=1) <= Counter(a=1), Counter(a=2) > Counter(a=1, b=0),
       Counter(a=1) >= Counter(b=-1), raises(lambda: Counter(a=1) < {'a': 2}).split(":")[0]],
      [True, True, True, True, False, True, True, True, True, 'TypeError'])

class MyC(Counter): pass
class MyOD(OrderedDict): pass
class MyDD(defaultdict): pass
ODREPR = (lambda d: "OrderedDict(%r)" % (d,)) if sys.version_info >= (3, 12) else (lambda d: "OrderedDict(%r)" % (list(d.items()),))
check("11.7 reprs, a subclass's by its name",
      [repr(cc), repr(od), repr(dd), repr(OrderedDict()), repr(defaultdict()), repr(Counter()), repr(MyC("aa")),
       repr(MyDD(int, a=1)), repr(MyOD()), repr(defaultdict(MyC)).startswith("defaultdict(<class '")],
      ["Counter({'a': 5, 'b': 2, 'r': 2, 'c': 1, 'd': 1})", ODREPR({1: 'a', 2.0: 'b', 'x': 'c'}), "defaultdict(<class 'list'>, {1: [1]})",
       'OrderedDict()', 'defaultdict(None, {})', 'Counter()', "MyC({'a': 2})", "MyDD(<class 'int'>, {'a': 1})", 'MyOD()', True])
odattr = OrderedDict(a=1)
odattr.tag = 5
check("11.8 copy / deepcopy / x.copy(): the class, the items, the factory, an OrderedDict's attributes",
      [[(type(y).__name__, dict(y)) for y in (copy.copy(cc), copy.copy(od), copy.copy(dd), copy.deepcopy(cc), copy.deepcopy(od), copy.deepcopy(dd))],
       [copy.copy(dd).default_factory is list, copy.deepcopy(dd).default_factory is list],
       (lambda y: (y[1].append(2), dd[1])[1])(copy.deepcopy(dd)),
       [(type(y).__name__, dict(y)) for y in (cc.copy(), od.copy(), dd.copy(), MyC("ab").copy(), MyOD(a=1).copy(), MyDD(int, b=2).copy())],
       [copy.copy(odattr).tag, copy.deepcopy(odattr).tag, pickle.loads(pickle.dumps(odattr)).tag]],
      [[('Counter', dict(cc)), ('OrderedDict', dict(od)), ('defaultdict', {1: [1]})] * 2, [True, True], [1],
       [('Counter', dict(cc)), ('OrderedDict', dict(od)), ('defaultdict', {1: [1]}), ('MyC', {'a': 1, 'b': 1}), ('MyOD', {'a': 1}), ('MyDD', {'b': 2})],
       [5, 5, 5]])
PICKLES = [
    [b'ccollections\nCounter\np0\n((dp1\nVa\np2\nI2\nsVb\np3\nI1\nstp4\nRp5\n.', b'ccollections\nOrderedDict\np0\n(tRp1\nI1\nI2\ns.', b'ccollections\ndefaultdict\np0\n(c__builtin__\nlong\np1\ntp2\nRp3\nI01\nI2\ns.', b'ccollections\ndefaultdict\np0\n(tRp1\nI1\nI2\ns.'],
    [b'ccollections\nCounter\nq\x00(}q\x01(X\x01\x00\x00\x00aq\x02K\x02X\x01\x00\x00\x00bq\x03K\x01utq\x04Rq\x05.', b'ccollections\nOrderedDict\nq\x00)Rq\x01K\x01K\x02s.', b'ccollections\ndefaultdict\nq\x00(c__builtin__\nlong\nq\x01tq\x02Rq\x03I01\nK\x02s.', b'ccollections\ndefaultdict\nq\x00)Rq\x01K\x01K\x02s.'],
    [b'\x80\x02ccollections\nCounter\nq\x00}q\x01(X\x01\x00\x00\x00aq\x02K\x02X\x01\x00\x00\x00bq\x03K\x01u\x85q\x04Rq\x05.', b'\x80\x02ccollections\nOrderedDict\nq\x00)Rq\x01K\x01K\x02s.', b'\x80\x02ccollections\ndefaultdict\nq\x00c__builtin__\nlong\nq\x01\x85q\x02Rq\x03\x88K\x02s.', b'\x80\x02ccollections\ndefaultdict\nq\x00)Rq\x01K\x01K\x02s.'],
    [b'\x80\x03ccollections\nCounter\nq\x00}q\x01(X\x01\x00\x00\x00aq\x02K\x02X\x01\x00\x00\x00bq\x03K\x01u\x85q\x04Rq\x05.', b'\x80\x03ccollections\nOrderedDict\nq\x00)Rq\x01K\x01K\x02s.', b'\x80\x03ccollections\ndefaultdict\nq\x00cbuiltins\nint\nq\x01\x85q\x02Rq\x03\x88K\x02s.', b'\x80\x03ccollections\ndefaultdict\nq\x00)Rq\x01K\x01K\x02s.'],
]
check("11.9 pickle at protocols 0-3 byte for byte as CPython's reduce output",
      [[pickle.dumps(Counter("aab"), p), pickle.dumps(OrderedDict([(1, 2)]), p), pickle.dumps(defaultdict(int, {True: 2}), p),
        pickle.dumps(defaultdict(None, {1: 2}), p)] for p in range(4)] + [pickle.dumps(odattr, 2)],
      PICKLES + [b'\x80\x02ccollections\nOrderedDict\nq\x00)Rq\x01X\x01\x00\x00\x00aq\x02K\x01s}q\x03X\x03\x00\x00\x00tagq\x04K\x05sb.'])
check("11.10 pickle at protocols 4-5 round trips; unpickled objects",
      [[(type(y).__name__, dict(y)) for y in (pickle.loads(pickle.dumps(x, p)) for x in (cc, od, dd))] for p in (4, 5)],
      [[('Counter', dict(cc)), ('OrderedDict', dict(od)), ('defaultdict', {1: [1]})]] * 2)
check("11.11 | (PEP 584): the class each answers with",
      [[(type(r).__name__, list(r.items())) for r in (od | {3: 'd'}, {3: 'd'} | od)],
       [(type(r).__name__, dict(r), r.default_factory) for r in (dd | {2: [2]}, {2: [2]} | dd)],
       [(type(r).__name__, dict(r)) for r in (Counter(a=1) | Counter(a=2, b=1), Counter(a=1) | {'b': 5}, {'b': 5} | Counter(a=1))],
       raises(lambda: od | 5).split(":")[0]],
      [[('OrderedDict', [(1, 'a'), (2.0, 'b'), ('x', 'c'), (3, 'd')]), ('OrderedDict', [(3, 'd'), (1, 'a'), (2.0, 'b'), ('x', 'c')])],
       [('defaultdict', {1: [1], 2: [2]}, list), ('defaultdict', {2: [2], 1: [1]}, list)],
       [('Counter', {'a': 2, 'b': 1}), ('dict', {'a': 1, 'b': 5}), ('dict', {'b': 5, 'a': 1})], 'TypeError'])
def ior_t():
    o = OrderedDict(a=1)
    alias = o
    o |= [('b', 2)]
    d2 = defaultdict(int, a=1)
    d2 |= {'c': 3}
    return [list(alias.items()), o is alias, type(d2).__name__, dict(d2)]
check("11.12 |= in place", ior_t(), [[('a', 1), ('b', 2)], True, 'defaultdict', {'a': 1, 'c': 3}])
check("11.13 an OrderedDict's views are odict_keys / odict_values / odict_items",
      [repr(od.keys()), repr(od.values()), repr(od.items()), type(od.keys()).__name__, list(reversed(od.keys())),
       list(reversed(od.items())), type(cc.keys()).__name__, repr(Counter("ab").items())],
      ["odict_keys([1, 2.0, 'x'])", "odict_values(['a', 'b', 'c'])", "odict_items([(1, 'a'), (2.0, 'b'), ('x', 'c')])", 'odict_keys',
       ['x', 2.0, 1], [('x', 'c'), (2.0, 'b'), (1, 'a')], 'dict_keys', "dict_items([('a', 1), ('b', 1)])"])
def mte():
    o = OrderedDict([(1, 'a'), (2, 'b'), (3, 'c')])
    o.move_to_end(1)
    r1 = list(o)
    o.move_to_end(3, last=False)
    r2 = list(o)
    o.move_to_end(True)
    r3 = list(o.items())
    o.move_to_end(2.0, False)
    return [r1, r2, r3, list(o.items()), [type(k).__name__ for k in o]]
def popi():
    o = OrderedDict([(1, 'a'), (2, 'b'), (3, 'c')])
    return [o.popitem(), o.popitem(last=False), list(o.items()), o.popitem(), len(o)]
check("11.14 move_to_end / popitem(last=) keep the key objects",
      [mte(), raises(lambda: OrderedDict().move_to_end('q')), popi(), raises(lambda: OrderedDict().popitem())],
      [[[2, 3, 1], [3, 2, 1], [(3, 'c'), (2, 'b'), (1, 'a')], [(2, 'b'), (3, 'c'), (1, 'a')], ['int', 'int', 'int']],
       "KeyError: 'q'", [(3, 'c'), (1, 'a'), [(2, 'b')], (2, 'b'), 0], "KeyError: 'dictionary is empty'"])
def sub():
    x = Counter(a=4, b=2, c=0, d=-2)
    x.subtract(Counter(a=1, b=2, c=3, d=4))
    y = Counter("abc")
    y.subtract("aax")
    z = Counter(a=1)
    z.subtract({'a': 5})
    return [dict(x), dict(y), dict(z)]
def iops():
    x = Counter(a=3, b=1)
    x += Counter(a=1, b=-2)
    y = Counter(a=3, b=1)
    y -= Counter(a=1, b=2)
    z = Counter(a=3, b=1)
    z |= Counter(a=1, b=2, c=4)
    w = Counter(a=3, b=1)
    w &= Counter(a=1, b=2)
    return [dict(x), dict(y), dict(z), dict(w)]
check("11.15 Counter: most_common, elements, subtract, total, + - & unary, in place",
      [cc.most_common(), cc.most_common(2), Counter("aabbc").most_common(1), Counter().most_common(3),
       sorted(cc.elements()), list(Counter(a=2, b=0, c=-1).elements()), sub(), [cc.total(), Counter().total(), Counter(a=-2, b=5).total()],
       [dict(r) for r in (Counter(a=3, b=1) + Counter(a=1, b=2), Counter(a=3, b=1) - Counter(a=1, b=2), Counter(a=3, b=1) & Counter(a=1, b=2),
                          +Counter(a=1, b=-1, c=0), -Counter(a=1, b=-1, c=0))], iops()],
      [[('a', 5), ('b', 2), ('r', 2), ('c', 1), ('d', 1)], [('a', 5), ('b', 2)], [('a', 2)], [],
       ['a', 'a', 'a', 'a', 'a', 'b', 'b', 'c', 'd', 'r', 'r'], ['a', 'a'],
       [{'a': 3, 'b': 0, 'c': -3, 'd': -6}, {'a': -1, 'b': 1, 'c': 1, 'x': -1}, {'a': -4}], [11, 0, 3],
       [{'a': 4, 'b': 3}, {'a': 2}, {'a': 1, 'b': 1}, {'a': 1}, {'b': 1}], [{'a': 4}, {'a': 2}, {'a': 3, 'b': 2, 'c': 4}, {'a': 1, 'b': 1}]])
def missing_t():
    d = defaultdict(list)
    r = [d.get('a'), 'a' in d, len(d)]
    d['a'].append(1)
    r += [dict(d), 'a' in d, d.setdefault('b', 7), dict(d)]
    k = Counter()
    r += [k['z'], 'z' in k, k.get('z'), len(k)]
    n = defaultdict(None)
    try:
        n['q']
    except KeyError as e:
        r.append(('KeyError', e.args))
    n.default_factory = int
    r += [n['q'], dict(n), defaultdict().default_factory]
    return r
check("11.16 __missing__ is called by d[k] only (not get, not in)", missing_t(),
      [None, False, 0, {'a': [1]}, True, 7, {'a': [1], 'b': 7}, 0, False, None, 0, ('KeyError', ('q',)), 0, {'q': 0}, None])
class Zero(dict):
    def __missing__(self, k):
        return k * 2
class Own(dict):
    def __getitem__(self, k):
        return 42
    def __setitem__(self, k, v):
        dict.__setitem__(self, k, v * 10)
    def __contains__(self, k):
        return k == 'yes'
    def __delitem__(self, k):
        log129.append(('del', k))
log129 = []
class Late(dict):
    pass
def subs():
    z = Zero(a=1)
    o = Own()
    o['a'] = 1
    r = [z['a'], z[5], 5 in z, z.get(5), o['zz'], dict(o), 'yes' in o, 'a' in o]
    del o['a']
    r.append(log129)
    l = Late()
    r.append(raises(lambda: l['k']))
    Late.__missing__ = lambda self, k: 'late'
    r.append(l['k'])
    Late.__getitem__ = lambda self, k: 'own'
    r.append(l['k'])
    m = MyDD(list)
    m['x'].append(1)
    r.append(dict(m))
    return r
check("11.17 a dict subclass's own dunders are still asked (and one added later)", subs(),
      [1, 10, False, None, 42, {'a': 10}, True, False, [('del', 'a')], "KeyError: 'k'", 'late', 'own', {'x': [1]}])
class SupA:
    def m(self, key):
        return "A-m"
class SupB(SupA):
    def m(self, key):
        return super().m(key)
def frz():
    from importlib.metadata._collections import FreezableDefaultDict
    f = FreezableDefaultDict(list)
    f[0].append('1')
    f.freeze()
    return [f[1], len(f)]
check("11.18 super() in a method fetched from its class and called with the instance",
      [getattr(SupB, "m")(SupB(), 1), types.MethodType(SupB.m, SupB())(1), frz()], ["A-m", "A-m", [[], 1]])
cm = ChainMap({'a': 1, 'b': 2}, {'b': 3, 'c': 4})
check("11.19 ChainMap's keys()/items()/values() are KeysView/ItemsView/ValuesView over it",
      [[type(cm.keys()).__name__, type(cm.items()).__name__, type(cm.values()).__name__],
       [isinstance(cm.keys(), KeysView), isinstance(cm.items(), ItemsView), isinstance(cm.values(), ValuesView)],
       [repr(cm.keys()), repr(cm.items()), repr(cm.values())],
       [list(cm.keys()), list(cm.items()), list(cm.values()), len(cm), list(cm), 'c' in cm.keys(), ('b', 2) in cm.items(), 4 in cm.values()],
       [cm.keys() & {'a', 'z'}, cm.get('c'), repr(cm.new_child({'z': 0})), repr(cm.parents), repr(cm | {'q': 1}), type({'q': 1} | cm).__name__]],
      [['KeysView', 'ItemsView', 'ValuesView'], [True, True, True],
       ["KeysView(ChainMap({'a': 1, 'b': 2}, {'b': 3, 'c': 4}))", "ItemsView(ChainMap({'a': 1, 'b': 2}, {'b': 3, 'c': 4}))",
        "ValuesView(ChainMap({'a': 1, 'b': 2}, {'b': 3, 'c': 4}))"],
       [['b', 'c', 'a'], [('b', 2), ('c', 4), ('a', 1)], [2, 4, 1], 3, ['b', 'c', 'a'], True, True, True],
       [{'a'}, 4, "ChainMap({'z': 0}, {'a': 1, 'b': 2}, {'b': 3, 'c': 4})", "ChainMap({'b': 3, 'c': 4})",
        "ChainMap({'a': 1, 'b': 2, 'q': 1}, {'b': 3, 'c': 4})", 'ChainMap']])
def cm_mut():
    m = ChainMap({}, {'a': 1})
    m['b'] = 2
    r = [m.maps]
    try:
        del m['a']
    except KeyError as e:
        r.append(str(e))
    r.append(m.pop('b'))
    r.append(m.setdefault('c', 3))
    m.update(d=4)
    r.append(m.maps)
    return r
check("11.20 ChainMap's writes go to the first mapping", cm_mut(),
      [[{'c': 3, 'd': 4}, {'a': 1}], '"Key not found in the first mapping: \'a\'"', 2, 3, [{'c': 3, 'd': 4}, {'a': 1}]])
def mut_iter():
    r = []
    o = OrderedDict(a=1, b=2)
    try:
        for k in o:
            o['c'] = 3
    except RuntimeError as e:
        r.append(str(e))
    o = OrderedDict(a=1, b=2)
    try:
        for k in o:
            del o['b']
            o['z'] = 0
    except RuntimeError as e:
        r.append(str(e))
    d = Counter(a=1, b=2)
    try:
        for k in d:
            d['c'] += 1
    except RuntimeError as e:
        r.append(str(e))
    return r
check("11.21 constructors, key objects, fromkeys, pop/setdefault, changes during iteration",
      [[dict(Counter({'a': 2})), dict(Counter(a=1, b=2)), dict(Counter(Counter("aab"))), dict(Counter([1, True, 1.0]))],
       list(Counter([True, 1, 1.0]).items()), list(OrderedDict([(True, 'a'), (1, 'b')]).items()), list(OrderedDict.fromkeys([2.0, 2]).items()),
       [list(OrderedDict.fromkeys('ab', 0).items()), type(MyOD.fromkeys('a')).__name__, dict(defaultdict.fromkeys('ab')), type(defaultdict.fromkeys('a')).__name__],
       raises(lambda: Counter.fromkeys('ab')), [OrderedDict(a=1).pop('a'), OrderedDict().pop('a', 9)], raises(lambda: OrderedDict().pop('a')),
       [OrderedDict(a=1).setdefault('a', 2), OrderedDict().setdefault('b', 2)], [len(cc), bool(Counter()), bool(od), len(dd)],
       [list(cc)[:3], list(od), [k for k in dd]], mut_iter()],
      [[{'a': 2}, {'a': 1, 'b': 2}, {'a': 2, 'b': 1}, {1: 3}], [(True, 3)], [(True, 'b')], [(2.0, None)],
       [[('a', 0), ('b', 0)], 'MyOD', {'a': None, 'b': None}, 'defaultdict'],
       'NotImplementedError: Counter.fromkeys() is undefined.  Use Counter(iterable) instead.', [1, 9], "KeyError: 'a'", [1, 2], [5, False, True, 1],
       [['a', 'b', 'r'], [1, 2.0, 'x'], [1]],
       ['OrderedDict mutated during iteration', 'OrderedDict mutated during iteration', 'dictionary changed size during iteration']])
check("11.22 Counter[str] & co., default_factory, a bad factory, dict methods, update",
      [repr(Counter[str]), repr(OrderedDict[str, int]), repr(defaultdict[str, list]), defaultdict(list).default_factory is list,
       raises(lambda: defaultdict(5)), dict((lambda k: (k.__delitem__('zz'), k)[1])(Counter(a=1))),
       [cc.get('a'), sorted(cc.keys())[:2], list(OrderedDict(a=1).items()), list(dd.values()), Counter("ab").popitem()],
       dict((lambda k: (k.update("aa"), k.update({'a': 1, 'z': 2}), k.update(q=1), k)[3])(Counter("a"))),
       [type(next(iter(Counter([True])))).__name__, type(next(iter(OrderedDict([(2.0, 1)])))).__name__]],
      ['collections.Counter[str]', 'collections.OrderedDict[str, int]', 'collections.defaultdict[str, list]', True,
       'TypeError: first argument must be callable or None', {'a': 1}, [5, ['a', 'b'], [('a', 1)], [[1]], ('b', 1)],
       {'a': 4, 'z': 2, 'q': 1}, ['bool', 'float']])

import itertools
check("11.23 elements() of a count that is no int, repeat(x, None): CPython's TypeError (it repeated forever)",
      [raises(lambda: list(Counter({'a': None}).elements())), raises(lambda: list(itertools.repeat(1, None))),
       raises(lambda: itertools.repeat(1, times=None)), list(itertools.repeat(2, 2)), list(itertools.islice(itertools.repeat(3), 2))],
      ["TypeError: 'NoneType' object cannot be interpreted as an integer"] * 3 + [[2, 2], [3, 3]])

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
    print("=== VM_AUDIT129 PASSED ===")
