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
# OrderedDict, defaultdict and Counter are dict subclasses and ChainMap a
# MutableMapping, as in CPython (round 88); deque and UserList are
# registered MutableSequences, UserDict a MutableMapping, a namedtuple class
# a Sequence (registered rather than derived from the ABCs, so making one
# does not go through ABCMeta).


def _reprs(items):
    return ", ".join([repr(x) for x in items])


import collections.abc as _collections_abc
from operator import itemgetter as _itemgetter
from itertools import chain as _chain, repeat as _repeat, starmap as _starmap
from reprlib import recursive_repr as _recursive_repr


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
        cap = len(self._buf)
        nb = [None] * (cap * 2)
        for i in range(self._n):
            nb[i] = self._buf[(self._head + i) % cap]
        self._buf = nb
        self._head = 0

    def _slot(self, i):
        n = self._n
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
        s = (self._head + self._n - 1) % len(self._buf)
        x = self._buf[s]
        self._buf[s] = None
        self._n = self._n - 1
        return x

    def popleft(self):
        if self._n == 0:
            raise IndexError("pop from an empty deque")
        x = self._buf[self._head]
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
        c = 0
        for y in self.to_list():
            if y == x:
                c = c + 1
        return c

    def index(self, x, start=0, stop=None):
        items = self.to_list()
        end = len(items) if stop == None else stop
        for i in range(start, end):
            if items[i] == x:
                return i
        raise ValueError(repr(x) + " is not in deque")

    def insert(self, i, x):
        if self.maxlen != None and self._n == self.maxlen:
            raise IndexError("deque already at its maximum size")
        items = self.to_list()
        items.insert(i, x)
        self._reset(items)
        return None

    def remove(self, x):
        items = self.to_list()
        for i in range(len(items)):
            if items[i] == x:
                items.pop(i)
                self._reset(items)
                return None
        raise ValueError(repr(x) + " is not in deque")

    def reverse(self):
        items = self.to_list()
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
        cap = len(self._buf)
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
        items = self.to_list()
        items.pop(i)
        self._reset(items)

    def __iter__(self):
        return iter(self.to_list())

    def __reversed__(self):
        items = self.to_list()
        items.reverse()
        return iter(items)

    def __contains__(self, x):
        return x in self.to_list()

    def __eq__(self, other):
        return isinstance(other, deque) and self.to_list() == other.to_list()

    def __ne__(self, other):
        return not self.__eq__(other)

    def __add__(self, other):
        d = deque(self.to_list(), self.maxlen)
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
            v = self.data[k]
            del self.data[k]
            return v
        if len(default) > 0:
            return default[0]
        raise KeyError(k)

    def popitem(self):
        if len(self.data) == 0:
            raise KeyError("popitem(): dictionary is empty")
        k = list(self.data.keys())[len(self.data) - 1]
        v = self.data[k]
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
        new = self.copy()
        new.update(other)
        return new

    def __ror__(self, other):
        if not (isinstance(other, dict) or isinstance(other, _DictWrapper)):
            return NotImplemented
        new = self.copy()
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


# ── OrderedDict, defaultdict, Counter: dict subclasses ──────────────────────
# (round 88) As CPython's, real subclasses of dict over round 77's
# builtin-subclass machinery: an instance holds its dict as the payload
# (_ny_payload(self)), so isinstance(x, dict), dict's methods called on them,
# json, {**x}, dict(x) and == take them as dicts. While a class keeps dict's
# __getitem__/__setitem__/__delitem__/__contains__, x[k], x[k] = v, del x[k]
# and k in x are the engines' own on the payload, and a missing key calls the
# class's __missing__ (CPython's dict_subscript: get() and `in` do not).
# (They were wrappers over self.data: no dicts to isinstance, json or **.)


def _mm_update(self, other, kwds):
    # MutableMapping.update as CPython's mutablemapping_update: each pair
    # stored through self[key] = value (a subclass's __setitem__ sees it)
    if type(other) is dict:
        for key, value in other.items():
            self[key] = value
    elif hasattr(other, "keys"):
        for key in other.keys():
            self[key] = other[key]
    elif hasattr(other, "items"):
        for key, value in other.items():
            self[key] = value
    else:
        for key, value in other:
            self[key] = value
    for key, value in kwds.items():
        self[key] = value


class _NyODictIter:
    # CPython's odict iterator (Objects/odictobject.c): the keys in order;
    # while a next key remains, a key added or removed since it began is
    # "OrderedDict mutated during iteration" (and the end), a size change
    # "OrderedDict changed size during iteration" (it keeps raising). The
    # keys are listed once: any change to them is an error before they are
    # read. The state is the hidden field __ny_odstate__ (not in __dict__),
    # which the OrderedDict bumps when a key comes or goes.
    def __init__(self, od, rev):
        self.od = od
        self.state = getattr(od, "__ny_odstate__", 0)
        self.size = len(od)
        self.keys = list(_ny_payload(od))
        if rev:
            self.keys.reverse()
        self.i = 0

    def __iter__(self):
        return self

    def __next__(self):
        if self.i >= len(self.keys):
            raise StopIteration
        if getattr(self.od, "__ny_odstate__", 0) != self.state:
            self.i = len(self.keys)
            raise RuntimeError("OrderedDict mutated during iteration")
        if self.size != len(self.od):
            self.size = -1
            raise RuntimeError("OrderedDict changed size during iteration")
        k = self.keys[self.i]
        self.i = self.i + 1
        return k


# an OrderedDict's views are CPython's odict_keys/odict_values/odict_items:
# the dict views over its dict, under their own names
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
    object.__setattr__(v, "_ny_mapping", _ny_payload(od))
    return v


def _od_bump(od):
    od.__ny_odstate__ = getattr(od, "__ny_odstate__", 0) + 1


class OrderedDict(dict):
    'Dictionary that remembers insertion order'

    def __init__(self, other=(), /, **kwds):
        _mm_update(self, other, kwds)

    def __setitem__(self, key, value):
        p = _ny_payload(self)
        if key not in p:
            _od_bump(self)
        p[key] = value

    def __delitem__(self, key):
        p = _ny_payload(self)
        del p[key]
        _od_bump(self)

    def __iter__(self):
        return _NyODictIter(self, False)

    def __reversed__(self):
        return _NyODictIter(self, True)

    def clear(self):
        _ny_payload(self).clear()
        _od_bump(self)

    def popitem(self, last=True):
        p = _ny_payload(self)
        if not p:
            raise KeyError('dictionary is empty')
        key = next(reversed(p)) if last else next(iter(p))
        value = p.pop(key)
        _od_bump(self)
        return key, value

    def move_to_end(self, key, last=True):
        p = _ny_payload(self)
        stored = _ny_dict_key(p, key)       # KeyError(key) when absent; the key object stays
        end = next(reversed(p)) if last else next(iter(p))
        if end == stored:
            return                           # already there: no change (CPython)
        value = p.pop(stored)
        if last:
            p[stored] = value
        else:
            rest = list(p.items())
            p.clear()
            p[stored] = value
            for k, v in rest:
                p[k] = v
        _od_bump(self)

    def keys(self):
        return _ny_odict_view(_odict_keys, self)

    def values(self):
        return _ny_odict_view(_odict_values, self)

    def items(self):
        return _ny_odict_view(_odict_items, self)

    def pop(self, key, *args):
        if len(args) > 1:
            raise TypeError("pop expected at most 2 arguments, got " + str(len(args) + 1))
        p = _ny_payload(self)
        if key in p:
            value = p.pop(key)
            _od_bump(self)
            return value
        if args:
            return args[0]
        raise KeyError(key)

    def setdefault(self, key, default=None):
        p = _ny_payload(self)
        if key in p:
            return p[key]
        self[key] = default
        return default

    def __repr__(self):
        if not self:
            return '%s()' % (self.__class__.__name__,)
        return '%s(%r)' % (self.__class__.__name__, dict(self.items()))

    def __reduce__(self):
        # CPython's odict_reduce: the class, no arguments, the instance's
        # state (None without attributes), the items set again
        d = vars(self)
        state = dict(d) if d else None
        return self.__class__, (), state, None, iter(self.items())

    def copy(self):
        return self.__class__(self)

    @classmethod
    def fromkeys(cls, iterable, value=None):
        self = cls()
        for key in iterable:
            self[key] = value
        return self

    def __eq__(self, other):
        # order matters between two OrderedDicts only
        if isinstance(other, OrderedDict):
            p, q = _ny_payload(self), _ny_payload(other)
            return p == q and list(p) == list(q)
        if isinstance(other, dict):
            return _ny_payload(self) == _ny_payload(other)
        return NotImplemented

    def __ne__(self, other):
        r = self.__eq__(other)
        return r if r is NotImplemented else not r

    def __ior__(self, other):
        _mm_update(self, other, {})
        return self

    def __or__(self, other):
        if not isinstance(other, dict):
            return NotImplemented
        new = self.__class__(self)
        _mm_update(new, other, {})
        return new

    def __ror__(self, other):
        if not isinstance(other, dict):
            return NotImplemented
        new = self.__class__(other)
        _mm_update(new, self, {})
        return new


class defaultdict(dict):
    '''defaultdict(default_factory=None, /, [...]) --> dict with default factory

The default factory is called without arguments to produce
a new value when a key is not present, in __getitem__ only.
A defaultdict compares equal to a dict with the same items.
All remaining arguments are treated the same as if they were
passed to the dict constructor, including keyword arguments.
'''

    def __init__(self, default_factory=None, /, *args, **kwds):
        if default_factory is not None and not callable(default_factory):
            raise TypeError("first argument must be callable or None")
        self.default_factory = default_factory
        super().__init__(*args, **kwds)

    def __missing__(self, key):
        factory = self.default_factory
        if factory is None:
            raise KeyError(key)
        value = factory()
        self[key] = value
        return value

    def __repr__(self):
        factory = self.default_factory
        return '%s(%s, %s)' % (type(self).__name__, "None" if factory is None else repr(factory),
                               repr(_ny_payload(self)))

    def copy(self):
        return type(self)(self.default_factory, self)

    __copy__ = copy

    def __reduce__(self):
        # CPython's defdict_reduce: the factory as the argument (none without
        # one), the items set again
        args = () if self.default_factory is None else (self.default_factory,)
        return type(self), args, None, None, iter(self.items())

    # | as CPython's defdict_or: the left operand's items (or the right's,
    # reflected) in a defaultdict of this one's class and factory
    def __or__(self, other):
        if not isinstance(other, dict):
            return NotImplemented
        new = type(self)(self.default_factory, self)
        new.update(other)
        return new

    def __ror__(self, other):
        if not isinstance(other, dict):
            return NotImplemented
        new = type(self)(self.default_factory, other)
        new.update(self)
        return new


def _count_elements(mapping, iterable):
    # Tally elements from the iterable (CPython's C helper: dict's own get
    # and item store when the class keeps them)
    if type(mapping) is Counter:
        p = _ny_payload(mapping)
        p_get = p.get
        for elem in iterable:
            p[elem] = p_get(elem, 0) + 1
        return
    mapping_get = mapping.get
    for elem in iterable:
        mapping[elem] = mapping_get(elem, 0) + 1


class Counter(dict):
    '''Dict subclass for counting hashable items.  Sometimes called a bag
    or multiset.  Elements are stored as dictionary keys and their counts
    are stored as dictionary values.
    '''

    def __init__(self, iterable=None, /, **kwds):
        super().__init__()
        self.update(iterable, **kwds)

    def __missing__(self, key):
        'The count of elements not in the Counter is zero.'
        return 0

    def total(self):
        'Sum of the counts'
        return sum(self.values())

    def most_common(self, n=None):
        '''List the n most common elements and their counts from the most
        common to the least.  If n is None, then list all element counts.
        '''
        if n is None:
            return sorted(self.items(), key=_itemgetter(1), reverse=True)
        import heapq
        return heapq.nlargest(n, self.items(), key=_itemgetter(1))

    def elements(self):
        '''Iterator over elements repeating each as many times as its count.'''
        return _chain.from_iterable(_starmap(_repeat, self.items()))

    @classmethod
    def fromkeys(cls, iterable, v=None):
        raise NotImplementedError(
            'Counter.fromkeys() is undefined.  Use Counter(iterable) instead.')

    def update(self, iterable=None, /, **kwds):
        '''Like dict.update() but add counts instead of replacing them.'''
        if iterable is not None:
            if isinstance(iterable, _collections_abc.Mapping):
                if self:
                    self_get = self.get
                    for elem, count in iterable.items():
                        self[elem] = count + self_get(elem, 0)
                else:
                    super().update(iterable)    # fast path when counter is empty
            else:
                _count_elements(self, iterable)
        if kwds:
            self.update(kwds)

    def subtract(self, iterable=None, /, **kwds):
        '''Like dict.update() but subtracts counts instead of replacing them.'''
        if iterable is not None:
            self_get = self.get
            if isinstance(iterable, _collections_abc.Mapping):
                for elem, count in iterable.items():
                    self[elem] = self_get(elem, 0) - count
            else:
                for elem in iterable:
                    self[elem] = self_get(elem, 0) - 1
        if kwds:
            self.subtract(kwds)

    def copy(self):
        'Return a shallow copy.'
        return self.__class__(self)

    def __reduce__(self):
        return self.__class__, (dict(self),)

    def __delitem__(self, elem):
        'Like dict.__delitem__() but does not raise KeyError for missing values.'
        if elem in self:
            super().__delitem__(elem)

    def __repr__(self):
        if not self:
            return f'{self.__class__.__name__}()'
        try:
            # dict() preserves the ordering returned by most_common()
            d = dict(self.most_common())
        except TypeError:
            # handle case where values are not orderable
            d = dict(self)
        return f'{self.__class__.__name__}({d!r})'

    def __eq__(self, other):
        'True if all counts agree. Missing counts are treated as zero.'
        if not isinstance(other, Counter):
            if isinstance(other, dict):
                # Nython: what CPython's reflected dict.__eq__ answers once
                # this has returned NotImplemented (the engines do not ask a
                # plain dict for it)
                return _ny_payload(self) == _ny_payload(other)
            return NotImplemented
        return all(self[e] == other[e] for c in (self, other) for e in c)

    def __ne__(self, other):
        'True if any counts disagree. Missing counts are treated as zero.'
        if not isinstance(other, Counter):
            if isinstance(other, dict):
                return _ny_payload(self) != _ny_payload(other)   # Nython: as __eq__
            return NotImplemented
        return not self == other

    def __le__(self, other):
        'True if all counts in self are a subset of those in other.'
        if not isinstance(other, Counter):
            return NotImplemented
        return all(self[e] <= other[e] for c in (self, other) for e in c)

    def __lt__(self, other):
        'True if all counts in self are a proper subset of those in other.'
        if not isinstance(other, Counter):
            return NotImplemented
        return self <= other and self != other

    def __ge__(self, other):
        'True if all counts in self are a superset of those in other.'
        if not isinstance(other, Counter):
            return NotImplemented
        return all(self[e] >= other[e] for c in (self, other) for e in c)

    def __gt__(self, other):
        'True if all counts in self are a proper superset of those in other.'
        if not isinstance(other, Counter):
            return NotImplemented
        return self >= other and self != other

    def __add__(self, other):
        '''Add counts from two counters.'''
        if not isinstance(other, Counter):
            return NotImplemented
        result = Counter()
        for elem, count in self.items():
            newcount = count + other[elem]
            if newcount > 0:
                result[elem] = newcount
        for elem, count in other.items():
            if elem not in self and count > 0:
                result[elem] = count
        return result

    def __sub__(self, other):
        ''' Subtract count, but keep only results with positive counts.'''
        if not isinstance(other, Counter):
            return NotImplemented
        result = Counter()
        for elem, count in self.items():
            newcount = count - other[elem]
            if newcount > 0:
                result[elem] = newcount
        for elem, count in other.items():
            if elem not in self and count < 0:
                result[elem] = 0 - count
        return result

    def __or__(self, other):
        '''Union is the maximum of value in either of the input counters.'''
        if not isinstance(other, Counter):
            if type(other) is dict:
                # Nython: CPython's reflected dict.__or__ (dict_or(self,
                # other): a plain dict of this one's items updated from
                # other), which the engines do not ask a plain dict for
                u = dict(self)
                u.update(other)
                return u
            return NotImplemented
        result = Counter()
        for elem, count in self.items():
            other_count = other[elem]
            newcount = other_count if count < other_count else count
            if newcount > 0:
                result[elem] = newcount
        for elem, count in other.items():
            if elem not in self and count > 0:
                result[elem] = count
        return result

    def __and__(self, other):
        ''' Intersection is the minimum of corresponding counts.'''
        if not isinstance(other, Counter):
            return NotImplemented
        result = Counter()
        for elem, count in self.items():
            other_count = other[elem]
            newcount = count if count < other_count else other_count
            if newcount > 0:
                result[elem] = newcount
        return result

    def __pos__(self):
        'Adds an empty counter, effectively stripping negative and zero counts'
        result = Counter()
        for elem, count in self.items():
            if count > 0:
                result[elem] = count
        return result

    def __neg__(self):
        '''Subtracts from an empty counter.  Strips positive and zero counts,
        and flips the sign on negative counts.
        '''
        result = Counter()
        for elem, count in self.items():
            if count < 0:
                result[elem] = 0 - count
        return result

    def _keep_positive(self):
        '''Internal method to strip elements with a negative or zero count'''
        nonpositive = [elem for elem, count in self.items() if not count > 0]
        for elem in nonpositive:
            del self[elem]
        return self

    def __iadd__(self, other):
        '''Inplace add from another counter, keeping only positive counts.'''
        for elem, count in other.items():
            self[elem] += count
        return self._keep_positive()

    def __isub__(self, other):
        '''Inplace subtract counter, but keep only results with positive counts.'''
        for elem, count in other.items():
            self[elem] -= count
        return self._keep_positive()

    def __ior__(self, other):
        '''Inplace union is the maximum of value from either counter.'''
        for elem, other_count in other.items():
            count = self[elem]
            if other_count > count:
                self[elem] = other_count
        return self._keep_positive()

    def __iand__(self, other):
        '''Inplace intersection is the minimum of corresponding counts.'''
        for elem, count in self.items():
            other_count = other[elem]
            if other_count < count:
                self[elem] = other_count
        return self._keep_positive()


# ── ChainMap ─────────────────────────────────────────────────────────────────
class ChainMap(_collections_abc.MutableMapping):
    ''' A ChainMap groups multiple dicts (or other mappings) together
    to create a single, updateable view.

    (round 88: CPython's, a MutableMapping - keys()/items()/values() are
    its KeysView/ItemsView/ValuesView over the ChainMap; they were lists)
    '''

    def __init__(self, *maps):
        self.maps = list(maps) or [{}]          # always at least one map

    def __missing__(self, key):
        raise KeyError(key)

    def __getitem__(self, key):
        for mapping in self.maps:
            try:
                return mapping[key]             # can't use 'key in mapping' with defaultdict
            except KeyError:
                pass
        return self.__missing__(key)            # support subclasses that define __missing__

    def get(self, key, default=None):
        return self[key] if key in self else default

    def __len__(self):
        return len(set().union(*self.maps))     # reuses stored hash values if possible

    def __iter__(self):
        d = {}
        for mapping in map(dict.fromkeys, reversed(self.maps)):
            d |= mapping                        # reuses stored hash values if possible
        return iter(d)

    def __contains__(self, key):
        return any(key in m for m in self.maps)

    def __bool__(self):
        return any(self.maps)

    @_recursive_repr()
    def __repr__(self):
        return f'{self.__class__.__name__}({", ".join(map(repr, self.maps))})'

    @classmethod
    def fromkeys(cls, iterable, *args):
        'Create a ChainMap with a single dict created from the iterable.'
        return cls(dict.fromkeys(iterable, *args))

    def copy(self):
        'New ChainMap or subclass with a new copy of maps[0] and refs to maps[1:]'
        return self.__class__(self.maps[0].copy(), *self.maps[1:])

    __copy__ = copy

    def new_child(self, m=None, **kwargs):      # like Django's Context.push()
        '''New ChainMap with a new map followed by all previous maps.
        If no map is provided, an empty dict is used.
        Keyword arguments update the map or new empty dict.
        '''
        if m is None:
            m = kwargs
        elif kwargs:
            m.update(kwargs)
        return self.__class__(m, *self.maps)

    @property
    def parents(self):                          # like Django's Context.pop()
        'New ChainMap from maps[1:].'
        return self.__class__(*self.maps[1:])

    def __setitem__(self, key, value):
        self.maps[0][key] = value

    def __delitem__(self, key):
        try:
            del self.maps[0][key]
        except KeyError:
            raise KeyError(f'Key not found in the first mapping: {key!r}')

    def popitem(self):
        'Remove and return an item pair from maps[0]. Raise KeyError is maps[0] is empty.'
        try:
            return self.maps[0].popitem()
        except KeyError:
            raise KeyError('No keys found in the first mapping.')

    def pop(self, key, *args):
        'Remove *key* from maps[0] and return its value. Raise KeyError if *key* not in maps[0].'
        try:
            return self.maps[0].pop(key, *args)
        except KeyError:
            raise KeyError(f'Key not found in the first mapping: {key!r}')

    def clear(self):
        'Clear maps[0], leaving maps[1:] intact.'
        self.maps[0].clear()

    def __ior__(self, other):
        self.maps[0].update(other)
        return self

    def __or__(self, other):
        if not isinstance(other, _collections_abc.Mapping):
            return NotImplemented
        m = self.copy()
        m.maps[0].update(other)
        return m

    def __ror__(self, other):
        if not isinstance(other, _collections_abc.Mapping):
            return NotImplemented
        m = dict(other)
        for child in reversed(self.maps):
            m.update(child)
        return self.__class__(m)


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
        fields = cls._fields
        if len(args) > len(fields):
            raise TypeError(cls._typename + "() takes " + str(len(fields)) + " positional arguments but " + str(len(args)) + " were given")
        vals = list(args)
        for i in range(len(args), len(fields)):
            f = fields[i]
            if f in kw:
                vals.append(kw[f])
            elif f in cls._field_defaults:
                vals.append(cls._field_defaults[f])
            else:
                raise TypeError(cls._typename + "() missing required argument: '" + f + "'")
        for k in kw:
            if not (k in fields):
                raise TypeError(cls._typename + "() got an unexpected keyword argument '" + k + "'")
            at = fields.index(k)
            if at < len(args):
                raise TypeError(cls._typename + "() got multiple values for argument '" + k + "'")
        return tuple.__new__(cls, vals)

    def __repr__(self):
        parts = []
        for i in range(len(self._fields)):
            parts.append(self._fields[i] + "=" + repr(self[i]))
        return self._typename + "(" + ", ".join(parts) + ")"

    def _asdict(self):
        d = {}
        for i in range(len(self._fields)):
            d[self._fields[i]] = self[i]
        return d

    def _replace(self, **kw):
        d = self._asdict()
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
    names = field_names
    if isinstance(field_names, "str"):
        names = field_names.replace(",", " ").split()
    names = [str(n) for n in names]
    seen = {}
    for i in range(len(names)):
        n = names[i]
        bad = not n.isidentifier() or n.startswith("_") or n in seen
        if bad and rename:
            names[i] = "_" + str(i)
        elif bad:
            raise ValueError("Invalid field name: " + repr(n))
        seen[names[i]] = True
    field_defaults = {}
    if defaults != None:
        dl = list(defaults)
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

    # round 92: a classmethod, as CPython's - a subclass's _replace/_make make
    # a subclass instance (urllib.parse's ParseResult._replace(...).geturl())
    def _make(cls, iterable):
        result = tuple.__new__(cls, iterable)
        if len(result) != len(cls._fields):
            raise TypeError("Expected " + str(len(cls._fields)) + " arguments, got " + str(len(result)))
        return result
    _NT._make = classmethod(_make)
    return _NT


# ── collections.abc ──────────────────────────────────────────────────────────
# Python's types are dict / tuple subclasses or derive from the ABCs; these
# are registered (round 77).
_collections_abc.MutableSequence.register(deque)
_collections_abc.MutableSequence.register(UserList)
_collections_abc.MutableMapping.register(_DictWrapper)
_collections_abc.Sequence.register(_NamedTupleBase)
