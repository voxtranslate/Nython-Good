# nython: module    (import it by name: it runs in a module scope of its own)
# nython: python    (Python's binding rule: a name a function binds is its local - round 85)
# lib/_collections_abc.ny - CPython's internal name for collections.abc
# (what os, typing and collections import): the same module's classes,
# defined in lib/collections/abc.ny so that they are named
# collections.abc.Mapping ... as CPython names them.

from collections.abc import *
from collections.abc import __all__, GenericAlias, EllipsisType, _check_methods, _CallableGenericAlias, _is_param_expr, _type_repr

# round 92: the type objects CPython's _collections_abc binds at its top (its ABC registrations
# use them; programs import them: `from _collections_abc import dict_keys`)
bytes_iterator = type(iter(b''))
bytearray_iterator = type(iter(bytearray()))
dict_keyiterator = type(iter({}.keys()))
dict_valueiterator = type(iter({}.values()))
dict_itemiterator = type(iter({}.items()))
list_iterator = type(iter([]))
list_reverseiterator = type(iter(reversed([])))
range_iterator = type(iter(range(0)))
longrange_iterator = type(iter(range(1 << 1000)))
set_iterator = type(iter(set()))
str_iterator = type(iter(""))
tuple_iterator = type(iter(()))
zip_iterator = type(iter(zip()))
dict_keys = type({}.keys())
dict_values = type({}.values())
dict_items = type({}.items())
mappingproxy = __import__("types").MappingProxyType
def _gen():
    yield
generator = type(_gen())
del _gen
async def _coro(): pass
_c = _coro()
coroutine = type(_c)
_c.close()
del _coro, _c
async def _agen():
    yield
async_generator = type(_agen())
del _agen
from types import FunctionType
