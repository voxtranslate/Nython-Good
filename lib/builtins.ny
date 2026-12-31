# nython: module    (import it by name: it runs in a module scope of its own)
# nython: python    (Python's binding rule: a name a function binds is its local - round 85)
# lib/builtins.ny - the builtins module (round 80): every builtin function,
# type, exception and constant by name, as CPython's
#
#     import builtins
#     builtins.len is len; builtins.open; builtins.ValueError
#     builtins.print = my_print      # does not change the builtin (see below)
#
# The values are the runtime's own (the same objects the names give
# everywhere: f_builtins, sys._getframe().f_builtins). Not here: assigning
# to builtins.name does not rebind the builtin seen by other modules
# (Nython's builtins are not looked up through this module).
# (the registry itself, not sys.modules: sys's own setup imports this module
# for sys.modules["builtins"] before it has the attribute - round 84)
_ny_me = _ny_modules()[__name__]
_ny_g = _ny_ns = globals()
# round 92: ~1,600 names, bound in the registry's module and in the namespace (a program that
# imports builtins before anything else is given the namespace, not the registry's placeholder).
# The namespace is bound through its module object: `_ny_g[k] = v` is a Python-level __setitem__
# (3 us a name, 5 of the 11 ms `import sys` took); the names are filtered once, not per name.
_ny_o = getattr(_ny_g, "__ny_globals_of__", None)
_ny_items = _ny_builtins_dict()
for _ny_k in ("__name__", "__file__", "__doc__", "__package__", "__path__"):
    _ny_items.pop(_ny_k, None)
if _ny_o is None:
    for _ny_k, _ny_v in _ny_items.items():
        setattr(_ny_me, _ny_k, _ny_v)
        _ny_g[_ny_k] = _ny_v
else:
    _ny_same = _ny_o is _ny_me
    for _ny_k, _ny_v in _ny_items.items():
        setattr(_ny_me, _ny_k, _ny_v)
        if not _ny_same:
            setattr(_ny_o, _ny_k, _ny_v)
    del _ny_same
del _ny_items
setattr(_ny_me, "__import__", __import__)
setattr(_ny_me, "__debug__", __debug__)
_ny_g["__import__"] = __import__
_ny_g["__debug__"] = __debug__
del _ny_k, _ny_v

# round 92: patching a builtin for the program and every loaded module (mock.patch("builtins.open"),
# ("builtins.input"), ("builtins.print")). Nython's names are not looked up through this module, so
# assigning builtins.open changes nothing; setting an attribute of _ny_patch_target binds the value
# in the namespace of every module in sys.modules (a module global is found before the builtin
# table), and setting the runtime's own value back unbinds it. Modules imported while a patch is
# active do not see it (the patch is bound in what was loaded).
import sys as _ny_sys

_ny_original = {}
_ny_patched = {}


def _ny_namespaces():
    out = []
    for m in list(_ny_sys.modules.values()):
        if m is None or m is _ny_me or m is _ny_ns:
            continue
        try:
            d = m.__dict__
        except Exception:
            continue
        if isinstance(d, dict):
            out.append(d)
    return out


class _NyBuiltinsPatchTarget:
    def __setattr__(self, name, value):
        known = _ny_builtins_dict()
        setattr(_ny_me, name, value)
        _ny_ns[name] = value
        if name not in known and name not in _ny_original:
            return
        if name not in _ny_original:
            _ny_original[name] = known[name]
        orig = _ny_original[name]
        prev = _ny_patched.get(name, orig)
        for d in _ny_namespaces():
            cur = d.get(name, d)
            if value is orig:
                if cur is prev and name in d:
                    del d[name]
            elif cur is d or cur is prev:
                d[name] = value
        if value is orig:
            _ny_patched.pop(name, None)
        else:
            _ny_patched[name] = value

    def __delattr__(self, name):
        if name in _ny_patched:
            self.__setattr__(name, _ny_original[name])
        else:
            delattr(_ny_me, name)

    def __getattr__(self, name):
        return getattr(_ny_me, name)

    @property
    def __dict__(self):
        return _ny_me.__dict__


_ny_patch_target = _NyBuiltinsPatchTarget()
