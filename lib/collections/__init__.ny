# nython: module    (a package: collections.abc is lib/collections/abc.ny)
# nython: python    (Python's binding rule: a name a function binds is its local - round 85)
# lib/collections/__init__.ny - Python's collections (round 77).
#
#     from collections import deque, Counter, defaultdict, OrderedDict, namedtuple
#     from collections.abc import Mapping, Sequence     (the ABCs: abc.ny)
#
# deque         a ring buffer: O(1) append/appendleft/pop/popleft and
#               indexing, maxlen (the far end drops off), rotate, extendleft
# Counter       counts: most_common, elements, update/subtract, total, + - & |
# defaultdict   a dict whose missing keys are made by default_factory
# OrderedDict   a dict with move_to_end and popitem(last=)
# namedtuple    a tuple subclass with named fields (_make, _asdict,
#               _replace, _fields, _field_defaults, __match_args__, defaults=)
# ChainMap      several mappings searched in order; writes go to the first
# UserDict / UserList   wrappers to subclass
#
# They were native stubs that returned an empty list whatever they were
# given (deque([1, 2]) was []).
#
# As in CPython, they are collections.abc's virtual subclasses: deque and
# UserList are MutableSequences, OrderedDict, defaultdict, Counter, UserDict
# and ChainMap MutableMappings, a namedtuple class a Sequence (they are
# registered rather than derived from the ABCs, so making one does not go
# through ABCMeta).


def _reprs(items):
    return ", ".join([repr(x) for x in items])


# ── deque ────────────────────────────────────────────────────────────────────
class deque:
    # A circular buffer: _buf holds _n items from _head, wrapping around;
    # it doubles when full, so every end operation is O(1) amortised.
    def __init__(self, iterable=None, maxlen=None):
        if maxlen != None and maxlen < 0:
            raise ValueError("maxlen must be non-negative")
        self.maxlen = maxlen
        self._buf = [None] * 8
        self._head = 0
        self._n = 0
        if iterable != None:
            for x in iterable:
                self.append(x)

    def _grow(self):
        var cap = len(self._buf)
        var nb = [None] * (cap * 2)
        for i in range(self._n):
            nb[i] = self._buf[(self._head + i) % cap]
        self._buf = nb
        self._head = 0

    def _slot(self, i):
        var n = self._n
        if i < 0:
            i = i + n
        if i < 0 or i >= n:
            raise IndexError("deque index out of range")
        return (self._head + i) % len(self._buf)

    def append(self, x):
        if self.maxlen == 0:
            return None
        if self.maxlen != None and self._n == self.maxlen:
            self.popleft()
        if self._n == len(self._buf):
            self._grow()
        self._buf[(self._head + self._n) % len(self._buf)] = x
        self._n = self._n + 1
        return None

    def appendleft(self, x):
        if self.maxlen == 0:
            return None
        if self.maxlen != None and self._n == self.maxlen:
            self.pop()
        if self._n == len(self._buf):
            self._grow()
        self._head = (self._head - 1) % len(self._buf)
        self._buf[self._head] = x
        self._n = self._n + 1
        return None

    def pop(self):
        if self._n == 0:
            raise IndexError("pop from an empty deque")
        var s = (self._head + self._n - 1) % len(self._buf)
        var x = self._buf[s]
        self._buf[s] = None
        self._n = self._n - 1
        return x

    def popleft(self):
        if self._n == 0:
            raise IndexError("pop from an empty deque")
        var x = self._buf[self._head]
        self._buf[self._head] = None
        self._head = (self._head + 1) % len(self._buf)
        self._n = self._n - 1
        return x

    def extend(self, iterable):
        for x in list(iterable):
            self.append(x)
        return None

    def extendleft(self, iterable):
        for x in list(iterable):
            self.appendleft(x)
        return None

    def rotate(self, n=1):
        if self._n == 0:
            return None
        n = n % self._n
        for i in range(n):
            self.appendleft(self.pop())
        return None

    def clear(self):
        self._buf = [None] * 8
        self._head = 0
        self._n = 0
        return None

    def copy(self):
        return deque(self.to_list(), self.maxlen)

    def count(self, x):
        var c = 0
        for y in self.to_list():
            if y == x:
                c = c + 1
        return c

    def index(self, x, start=0, stop=None):
        var items = self.to_list()
        var end = len(items) if stop == None else stop
        for i in range(start, end):
            if items[i] == x:
                return i
        raise ValueError(repr(x) + " is not in deque")

    def insert(self, i, x):
        if self.maxlen != None and self._n == self.maxlen:
            raise IndexError("deque already at its maximum size")
        var items = self.to_list()
        items.insert(i, x)
        self._reset(items)
        return None

    def remove(self, x):
        var items = self.to_list()
        for i in range(len(items)):
            if items[i] == x:
                items.pop(i)
                self._reset(items)
                return None
        raise ValueError(repr(x) + " is not in deque")

    def reverse(self):
        var items = self.to_list()
        items.reverse()
        self._reset(items)
        return None

    def _reset(self, items):
        self.clear()
        for x in items:
            if self._n == len(self._buf):
                self._grow()
            self._buf[self._n] = x
            self._n = self._n + 1

    def to_list(self):
        var cap = len(self._buf)
        return [self._buf[(self._head + i) % cap] for i in range(self._n)]

    def __len__(self):
        return self._n

    def __bool__(self):
        return self._n > 0

    def __getitem__(self, i):
        return self._buf[self._slot(i)]

    def __setitem__(self, i, x):
        self._buf[self._slot(i)] = x

    def __delitem__(self, i):
        var items = self.to_list()
        items.pop(i)
        self._reset(items)

    def __iter__(self):
        return iter(self.to_list())

    def __reversed__(self):
        var items = self.to_list()
        items.reverse()
        return iter(items)

    def __contains__(self, x):
        return x in self.to_list()

    def __eq__(self, other):
        return isinstance(other, deque) and self.to_list() == other.to_list()

    def __ne__(self, other):
        return not self.__eq__(other)

    def __add__(self, other):
        var d = deque(self.to_list(), self.maxlen)
        d.extend(other)
        return d

    def __repr__(self):
        if self.maxlen == None:
            return "deque([" + _reprs(self.to_list()) + "])"
        return "deque([" + _reprs(self.to_list()) + "], maxlen=" + str(self.maxlen) + ")"


# ── dict-like wrappers ───────────────────────────────────────────────────────
class _DictWrapper:
    # The dict protocol over self.data (a Nython dict, ordered)
    def __getitem__(self, k):
        if k in self.data:
            return self.data[k]
        return self.__missing__(k)

    def __missing__(self, k):
        raise KeyError(k)

    def __setitem__(self, k, v):
        self.data[k] = v

    def __delitem__(self, k):
        if not (k in self.data):
            raise KeyError(k)
        del self.data[k]

    def __contains__(self, k):
        return k in self.data

    def __len__(self):
        return len(self.data)

    def __bool__(self):
        return len(self.data) > 0

    def __iter__(self):
        # (round 88: the live dict's iterator - a change in the loop is
        # CPython's RuntimeError; it walked a copy of the keys)
        return iter(self.data)

    def __reversed__(self):
        # (round 88: reversed(Counter(...)) read it as a sequence, c[0], c[1] ...)
        return reversed(self.data)

    def __eq__(self, other):
        if isinstance(other, _DictWrapper):
            return self.data == other.data
        return self.data == other

    def __ne__(self, other):
        return not self.__eq__(other)

    def keys(self):
        return self.data.keys()

    def values(self):
        return self.data.values()

    def items(self):
        return self.data.items()

    def get(self, k, default=None):
        if k in self.data:
            return self.data[k]
        return default

    def setdefault(self, k, default=None):
        if not (k in self.data):
            self.data[k] = default
        return self.data[k]

    def pop(self, k, *default):
        if k in self.data:
            var v = self.data[k]
            del self.data[k]
            return v
        if len(default) > 0:
            return default[0]
        raise KeyError(k)

    def popitem(self):
        if len(self.data) == 0:
            raise KeyError("popitem(): dictionary is empty")
        var k = list(self.data.keys())[len(self.data) - 1]
        var v = self.data[k]
        del self.data[k]
        return (k, v)

    def update(self, other=None, **kw):
        if other != None:
            if hasattr(other, "keys"):
                for k in other.keys():
                    self[k] = other[k]
            else:
                for kv in other:
                    self[kv[0]] = kv[1]
        for k in kw:
            self[k] = kw[k]
        return None

    def clear(self):
        self.data.clear()   # (round 88: the dict itself - a live iterator sees it)
        return None

    def to_dict(self):
        return dict(self.data)

    # | and |= (PEP 584) as CPython's OrderedDict / defaultdict / UserDict:
    # a copy updated from the other mapping, |= in place (round 88: none of
    # the wrappers had them)
    def __or__(self, other):
        if not (isinstance(other, dict) or isinstance(other, _DictWrapper)):
            return NotImplemented
        var new = self.copy()
        new.update(other)
        return new

    def __ror__(self, other):
        if not (isinstance(other, dict) or isinstance(other, _DictWrapper)):
            return NotImplemented
        var new = self.copy()
        new.clear()
        new.update(other)
        new.update(self)
        return new

    def __ior__(self, other):
        self.update(other)
        return self

    @classmethod
    def fromkeys(cls, iterable, value=None):
        # dict.fromkeys for the wrappers (round 88: OrderedDict.fromkeys was
        # missing); the first key object of equal ones stays
        d = cls()
        for k in iterable:
            d[k] = value
        return d


class UserDict(_DictWrapper):
    def __init__(self, data=None, **kw):
        self.data = {}
        self.update(data, **kw)

    def copy(self):
        return UserDict(dict(self.data))

    def __repr__(self):
        return repr(self.data)


class _NyODictIter:
    # (round 88) CPython's odict iterator (Objects/odictobject.c): the keys in
    # order; while a next key remains, a key added or removed since it began
    # is "OrderedDict mutated during iteration" (and the end), a size change
    # "OrderedDict changed size during iteration" (it keeps raising). The
    # keys are listed once: any change to them is an error before they are read.
    def __init__(self, od, rev):
        self.od = od
        self.state = getattr(od, "_ny_state", 0)
        self.size = len(od.data)
        self.keys = list(od.data)
        if rev:
            self.keys.reverse()
        self.i = 0

    def __iter__(self):
        return self

    def __next__(self):
        if self.i >= len(self.keys):
            raise StopIteration
        if getattr(self.od, "_ny_state", 0) != self.state:
            self.i = len(self.keys)
            raise RuntimeError("OrderedDict mutated during iteration")
        if self.size != len(self.od.data):
            self.size = -1
            raise RuntimeError("OrderedDict changed size during iteration")
        k = self.keys[self.i]
        self.i = self.i + 1
        return k


# (round 88) an OrderedDict's views are CPython's odict_keys/odict_values/
# odict_items: the dict views over the wrapped dict, under their own names
class odict_keys(dict_keys):
    def __repr__(self):
        return "odict_keys(" + repr(list(self)) + ")"


class odict_values(dict_values):
    def __repr__(self):
        return "odict_values(" + repr(list(self)) + ")"


class odict_items(dict_items):
    def __repr__(self):
        return "odict_items(" + repr(list(self)) + ")"


# (CPython's collections module has no such names: the classes keep their
# names, the module only private ones)
_odict_keys = odict_keys
_odict_values = odict_values
_odict_items = odict_items
del odict_keys, odict_values, odict_items


def _ny_odict_view(cls, od):
    v = object.__new__(cls)
    object.__setattr__(v, "_ny_mapping", od.data)
    return v


class OrderedDict(_DictWrapper):
    def keys(self):
        return _ny_odict_view(_odict_keys, self)

    def values(self):
        return _ny_odict_view(_odict_values, self)

    def items(self):
        return _ny_odict_view(_odict_items, self)

    def __init__(self, data=None, **kw):
        self.data = {}
        self._ny_state = 0      # bumped when a key is added or removed (_NyODictIter)
        self.update(data, **kw)

    def __iter__(self):
        return _NyODictIter(self, False)

    def _ny_bump(self):
        self._ny_state = getattr(self, "_ny_state", 0) + 1

    def __setitem__(self, k, v):
        if not (k in self.data):
            self._ny_bump()
        self.data[k] = v

    def __delitem__(self, k):
        if not (k in self.data):
            raise KeyError(k)
        self._ny_bump()
        del self.data[k]

    def pop(self, k, *default):
        if k in self.data:
            self._ny_bump()
        return _DictWrapper.pop(self, k, *default)

    def setdefault(self, k, default=None):
        if not (k in self.data):
            self._ny_bump()
        return _DictWrapper.setdefault(self, k, default)

    def clear(self):
        self._ny_bump()
        self.data.clear()
        return None

    def move_to_end(self, key, last=True):
        if not (key in self.data):
            raise KeyError(key)
        self._ny_bump()
        var v = self.data[key]
        del self.data[key]
        if last:
            self.data[key] = v
        else:
            var rest = self.data
            self.data = {}
            self.data[key] = v
            for k in rest:
                self.data[k] = rest[k]
        return None

    def popitem(self, last=True):
        if len(self.data) == 0:
            raise KeyError("dictionary is empty")
        self._ny_bump()
        var ks = list(self.data.keys())
        var k = ks[len(ks) - 1] if last else ks[0]
        var v = self.data[k]
        del self.data[k]
        return (k, v)

    def copy(self):
        return OrderedDict(dict(self.data))

    def __eq__(self, other):
        if isinstance(other, OrderedDict):
            return list(self.data.items()) == list(other.data.items())
        if isinstance(other, _DictWrapper):
            return self.data == other.data
        return self.data == other

    def __reversed__(self):
        return _NyODictIter(self, True)   # round 88

    def __reduce__(self):
        # (round 88) CPython's: the class, no arguments, the items set again
        return self.__class__, (), None, None, iter(self.data.items())

    def __repr__(self):
        if len(self.data) == 0:
            return "OrderedDict()"
        return "OrderedDict(" + repr(self.data) + ")"


class defaultdict(_DictWrapper):
    def __init__(self, default_factory=None, data=None, **kw):
        if default_factory != None and not callable(default_factory):
            raise TypeError("first argument must be callable or None")
        self.default_factory = default_factory
        self.data = {}
        self.update(data, **kw)

    def __missing__(self, k):
        if self.default_factory == None:
            raise KeyError(k)
        var f = self.default_factory
        var v = f()
        self.data[k] = v
        return v

    def copy(self):
        return defaultdict(self.default_factory, dict(self.data))

    def __reduce__(self):
        # (round 88) CPython's defdict_reduce: the factory as the argument
        # (none without one), the items set again
        var args = () if self.default_factory is None else (self.default_factory,)
        return type(self), args, None, None, iter(self.data.items())

    def __repr__(self):
        var fname = "None"
        if self.default_factory != None:
            fname = getattr(self.default_factory, "__name__", repr(self.default_factory))
            if fname in ["list", "dict", "set", "int", "float", "str", "tuple"]:
                fname = "<class '" + fname + "'>"
        return "defaultdict(" + fname + ", " + repr(self.data) + ")"


class _NyCountKey:
    # most_common's sort key: the higher count first, then the first seen
    # (sorted is stable; CPython sorts by the count with reverse=True)
    def __init__(self, c, i):
        self.c = c
        self.i = i
    def __lt__(self, o):
        if self.c == o.c:
            return self.i < o.i
        return o.c < self.c


class Counter(_DictWrapper):
    # counts of hashable things; a missing count is 0
    def __init__(self, iterable=None, **kw):
        self.data = {}
        self.update(iterable, **kw)

    def __missing__(self, k):
        return 0

    def __delitem__(self, k):
        # (round 88) CPython's: a missing element is no KeyError
        if k in self.data:
            del self.data[k]

    @classmethod
    def fromkeys(cls, iterable, v=None):
        raise NotImplementedError("Counter.fromkeys() is undefined.  Use Counter(iterable) instead.")

    def update(self, iterable=None, **kw):
        if iterable != None:
            if hasattr(iterable, "keys") and not self.data:
                # (round 88: CPython's fast path - an empty Counter takes a
                # mapping's items as they are, counts or not)
                for k in iterable.keys():
                    self.data[k] = iterable[k]
            elif hasattr(iterable, "keys"):
                for k in iterable.keys():
                    self.data[k] = iterable[k] + self.data.get(k, 0)   # (CPython's order: count + old)
            else:
                for x in iterable:
                    self.data[x] = self.data.get(x, 0) + 1
        for k in kw:
            self.data[k] = kw[k] + self.data.get(k, 0)
        return None

    def subtract(self, iterable=None, **kw):
        if iterable != None:
            if hasattr(iterable, "keys"):
                for k in iterable.keys():
                    self.data[k] = self.data.get(k, 0) - iterable[k]
            else:
                for x in iterable:
                    self.data[x] = self.data.get(x, 0) - 1
        for k in kw:
            self.data[k] = self.data.get(k, 0) - kw[k]
        return None

    def most_common(self, n=None):
        # by count, highest first; equal counts keep first-seen order
        var items = list(self.data.items())
        # (round 88: by the count alone, as CPython's sorted(key=itemgetter(1),
        # reverse=True) - a count need not be a number)
        var order = sorted(range(len(items)), key=lambda i: _NyCountKey(items[i][1], i))
        var out = [(items[i][0], items[i][1]) for i in order]
        if n != None:
            return out[0:n]
        return out

    def elements(self):
        var out = []
        for k in self.data:
            for i in range(self.data[k]):
                out.append(k)
        return iter(out)

    def total(self):
        var t = 0
        for k in self.data:
            t = t + self.data[k]
        return t

    def copy(self):
        return Counter(dict(self.data))

    def __reduce__(self):
        # (round 88) CPython's: the class and its counts as a dict
        return self.__class__, (dict(self.data),)

    def _positive(self, d):
        var c = Counter()
        for k in d:
            if d[k] > 0:
                c.data[k] = d[k]
        return c

    def __add__(self, other):
        if not isinstance(other, Counter):
            return NotImplemented   # (round 88: CPython's - the other operand's reflected method then)
        var d = {}
        for k in self.data:
            d[k] = self.data[k]
        for k in other.data:
            d[k] = d.get(k, 0) + other.data[k]
        return self._positive(d)

    def __sub__(self, other):
        if not isinstance(other, Counter):
            return NotImplemented   # (round 88: CPython's - the other operand's reflected method then)
        var d = {}
        for k in self.data:
            d[k] = self.data[k] - other.data.get(k, 0)
        return self._positive(d)

    def __or__(self, other):
        if isinstance(other, dict):
            # (round 88) dict.__ror__ answers in CPython (a Counter is a
            # dict): a plain dict, this Counter's counts updated from other
            var u = dict(self.data)
            u.update(other)
            return u
        if not isinstance(other, Counter):
            return NotImplemented   # (round 88: CPython's - the other operand's reflected method then)
        var d = {}
        for k in self.data:
            d[k] = self.data[k]
        for k in other.data:
            d[k] = max(d.get(k, 0), other.data[k])
        return self._positive(d)

    def __and__(self, other):
        if not isinstance(other, Counter):
            return NotImplemented   # (round 88: CPython's - the other operand's reflected method then)
        var d = {}
        for k in self.data:
            if k in other.data:
                d[k] = min(self.data[k], other.data[k])
        return self._positive(d)

    def __ror__(self, other):
        # (round 88) a Counter is a dict in CPython: dict | Counter is the
        # dict's union, a plain dict
        if isinstance(other, dict):
            var d = dict(other)
            d.update(self.data)
            return d
        return NotImplemented

    # (round 88) in place, as CPython's Counter's: over the other mapping's
    # items (any mapping), then the counts that are not positive dropped
    def _keep_positive(self):
        var gone = [k for k in self.data if not self.data[k] > 0]
        for k in gone:
            del self.data[k]
        return self

    def __ior__(self, other):
        for k, n in other.items():
            if n > self[k]:
                self.data[k] = n
        return self._keep_positive()

    def __iand__(self, other):
        for k in list(self.data):
            n = other[k]
            if n < self.data[k]:
                self.data[k] = n
        return self._keep_positive()

    def __iadd__(self, other):
        for k, n in other.items():
            self.data[k] = self[k] + n
        return self._keep_positive()

    def __isub__(self, other):
        for k, n in other.items():
            self.data[k] = self[k] - n
        return self._keep_positive()

    def __repr__(self):
        if len(self.data) == 0:
            return "Counter()"
        # (round 88: CPython's - most_common's order, the counts as they are
        # when they cannot be ordered)
        try:
            items = self.most_common()
        except TypeError:
            items = list(self.data.items())
        return "Counter({" + ", ".join([repr(kv[0]) + ": " + repr(kv[1]) for kv in items]) + "})"


# ── ChainMap ─────────────────────────────────────────────────────────────────
class ChainMap:
    def __init__(self, *maps):
        self.maps = list(maps) if len(maps) > 0 else [{}]

    def __getitem__(self, k):
        for m in self.maps:
            if k in m:
                return m[k]
        raise KeyError(k)

    def get(self, k, default=None):
        for m in self.maps:
            if k in m:
                return m[k]
        return default

    def __setitem__(self, k, v):
        self.maps[0][k] = v

    def __delitem__(self, k):
        if not (k in self.maps[0]):
            raise KeyError(k)
        del self.maps[0][k]

    def __contains__(self, k):
        for m in self.maps:
            if k in m:
                return True
        return False

    def keys(self):
        var seen = {}
        var out = []
        var rev = list(self.maps)
        rev.reverse()
        for m in rev:
            for k in m:
                if not (k in seen):
                    seen[k] = True
                    out.append(k)
        return out

    def __iter__(self):
        return iter(self.keys())

    def __len__(self):
        return len(self.keys())

    def items(self):
        return [(k, self[k]) for k in self.keys()]

    def values(self):
        return [self[k] for k in self.keys()]

    def new_child(self, m=None):
        return ChainMap(*([m if m != None else {}] + self.maps))

    @property
    def parents(self):
        return ChainMap(*self.maps[1:])

    def __repr__(self):
        return "ChainMap(" + ", ".join([repr(m) for m in self.maps]) + ")"


# ── UserList ─────────────────────────────────────────────────────────────────
class UserList:
    def __init__(self, initlist=None):
        self.data = list(initlist) if initlist != None else []

    def append(self, x):
        self.data.append(x)

    def extend(self, xs):
        for x in xs:
            self.data.append(x)

    def insert(self, i, x):
        self.data.insert(i, x)

    def pop(self, i=-1):
        return self.data.pop(i)

    def remove(self, x):
        self.data.remove(x)

    def index(self, x):
        return self.data.index(x)

    def count(self, x):
        return self.data.count(x)

    def sort(self, key=None, reverse=False):
        self.data = sorted(self.data, key=key, reverse=reverse)

    def reverse(self):
        self.data.reverse()

    def __len__(self):
        return len(self.data)

    def __getitem__(self, i):
        return self.data[i]

    def __setitem__(self, i, v):
        self.data[i] = v

    def __iter__(self):
        return iter(self.data)

    def __contains__(self, x):
        return x in self.data

    def __eq__(self, other):
        if isinstance(other, UserList):
            return self.data == other.data
        return self.data == other

    def __repr__(self):
        return repr(self.data)


# ── namedtuple ───────────────────────────────────────────────────────────────
class _NamedTupleBase(tuple):
    # An instance is a tuple of the values in field order (round 77: a real
    # tuple subclass - isinstance(p, tuple), hashing, ordering, slicing,
    # JSON as an array), its fields read by name through properties.
    def __new__(cls, *args, **kw):
        var fields = cls._fields
        if len(args) > len(fields):
            raise TypeError(cls._typename + "() takes " + str(len(fields)) + " positional arguments but " + str(len(args)) + " were given")
        var vals = list(args)
        for i in range(len(args), len(fields)):
            var f = fields[i]
            if f in kw:
                vals.append(kw[f])
            elif f in cls._field_defaults:
                vals.append(cls._field_defaults[f])
            else:
                raise TypeError(cls._typename + "() missing required argument: '" + f + "'")
        for k in kw:
            if not (k in fields):
                raise TypeError(cls._typename + "() got an unexpected keyword argument '" + k + "'")
            var at = fields.index(k)
            if at < len(args):
                raise TypeError(cls._typename + "() got multiple values for argument '" + k + "'")
        return tuple.__new__(cls, vals)

    def __repr__(self):
        var parts = []
        for i in range(len(self._fields)):
            parts.append(self._fields[i] + "=" + repr(self[i]))
        return self._typename + "(" + ", ".join(parts) + ")"

    def _asdict(self):
        var d = {}
        for i in range(len(self._fields)):
            d[self._fields[i]] = self[i]
        return d

    def _replace(self, **kw):
        var d = self._asdict()
        for k in kw:
            if not (k in d):
                raise ValueError("Got unexpected field names: " + repr([k]))
            d[k] = kw[k]
        return self._make([d[f] for f in self._fields])

    def __getnewargs__(self):
        return tuple(self)


def _nt_field(i):
    # the property reading field i
    def get(self):
        return self[i]
    return property(get)


def namedtuple(typename, field_names, defaults=None, rename=False, module=None):
    # field_names: a list, or a string "x y" / "x, y"
    var names = field_names
    if isinstance(field_names, "str"):
        names = field_names.replace(",", " ").split()
    names = [str(n) for n in names]
    var seen = {}
    for i in range(len(names)):
        var n = names[i]
        var bad = not n.isidentifier() or n.startswith("_") or n in seen
        if bad and rename:
            names[i] = "_" + str(i)
        elif bad:
            raise ValueError("Invalid field name: " + repr(n))
        seen[names[i]] = True
    var field_defaults = {}
    if defaults != None:
        var dl = list(defaults)
        if len(dl) > len(names):
            raise TypeError("Got more default values than field names")
        for j in range(len(dl)):
            field_defaults[names[len(names) - len(dl) + j]] = dl[j]

    class _NT(_NamedTupleBase):
        pass
    # (round 85) the class is named typename (it showed as _NT), in the
    # module that made it unless module= says otherwise, as CPython's
    _NT.__name__ = typename
    _NT.__qualname__ = typename
    if module is None:
        try:
            import sys as _nt_sys
            module = _nt_sys._getframe(1).f_globals.get("__name__", "__main__")
        except (AttributeError, ValueError):
            module = None
    if module is not None:
        _NT.__module__ = module
    _NT.__doc__ = typename + "(" + ", ".join(names) + ")"
    _NT._typename = typename
    _NT._fields = tuple(names)
    _NT._field_defaults = field_defaults
    _NT.__match_args__ = tuple(names)
    for i in range(len(names)):
        setattr(_NT, names[i], _nt_field(i))

    def _make(iterable):
        return tuple.__new__(_NT, iterable)
    _NT._make = staticmethod(_make)
    return _NT


# ── collections.abc ──────────────────────────────────────────────────────────
# Python's types are dict / tuple subclasses or derive from the ABCs; these
# are registered (round 77).
import collections.abc as _collections_abc
_collections_abc.MutableSequence.register(deque)
_collections_abc.MutableSequence.register(UserList)
_collections_abc.MutableMapping.register(_DictWrapper)
_collections_abc.MutableMapping.register(ChainMap)
_collections_abc.Sequence.register(_NamedTupleBase)
