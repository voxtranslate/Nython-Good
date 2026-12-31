# nython: python
# A plugin system: a package tree written to a temp dir, discovered with pkgutil, imported with importlib
# (relative imports, subpackages, a registry filled by decorators at import time), loaded from an explicit
# file path, hot-reloaded after the source changes, entry points through importlib.metadata, and a
# broken plugin that must not take the host down.
import importlib, importlib.util, importlib.metadata, pkgutil, sys, os, tempfile, textwrap, shutil

root = tempfile.mkdtemp(prefix="plug_")
sys.path.insert(0, root)


def write(rel, text):
    path = os.path.join(root, *rel.split("/"))
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(textwrap.dedent(text).lstrip("\n"))
    return path


write("hostapp/__init__.py", '''
    """host application"""
    REGISTRY = {}
    __all__ = ["REGISTRY", "register", "run"]

    def register(name, priority=0):
        def deco(fn):
            REGISTRY[name] = (priority, fn)
            return fn
        return deco

    def run(text):
        for name, (pri, fn) in sorted(REGISTRY.items(), key=lambda kv: (kv[1][0], kv[0])):
            text = fn(text)
        return text

    def __getattr__(name):
        if name == "VERSION":
            return "1.2.3"
        raise AttributeError("module 'hostapp' has no attribute %r" % name)
''')
write("hostapp/plugins/__init__.py", '''
    from .. import register
    PLUGIN_API = 2
''')
write("hostapp/plugins/upper.py", '''
    from .. import register
    from . import PLUGIN_API

    @register("upper", priority=10)
    def up(text):
        return text.upper()

    API = PLUGIN_API
''')
write("hostapp/plugins/exclaim.py", '''
    from .. import register
    from .util.helpers import bang

    @register("exclaim", priority=20)
    def ex(text):
        return bang(text)
''')
write("hostapp/plugins/util/__init__.py", "")
write("hostapp/plugins/util/helpers.py", '''
    from ... import REGISTRY

    def bang(s):
        return s + "!" * (1 + len(REGISTRY) % 2)
''')
write("hostapp/plugins/broken.py", '''
    from .. import register
    raise RuntimeError("plugin failed to initialise")
''')
write("hostapp/plugins/_private.py", "raise SystemExit('never imported')\n")

import hostapp
import hostapp.plugins

# ---- discovery: pkgutil over the package path ----------------------------------------------------------
found = sorted(m.name for m in pkgutil.iter_modules(hostapp.plugins.__path__) if not m.name.startswith("_"))
print("discovered:", found)
loaded, failed = [], []
for name in found:
    try:
        importlib.import_module("hostapp.plugins." + name)
        loaded.append(name)
    except Exception as e:
        failed.append((name, type(e).__name__, str(e)))
print("loaded:", loaded)
print("failed:", failed)
print("registry:", sorted(hostapp.REGISTRY))
print("run:", hostapp.run("hi"))
print("lazy attr:", hostapp.VERSION)
try:
    hostapp.NOPE
except AttributeError as e:
    print("AttributeError:", e)
print("sys.modules keeps good, drops broken:", "hostapp.plugins.upper" in sys.modules, "hostapp.plugins.broken" in sys.modules)
print("relative import chain:", sys.modules["hostapp.plugins.util.helpers"].__name__, sys.modules["hostapp.plugins.upper"].__package__)
print("API via relative import:", sys.modules["hostapp.plugins.upper"].API)

# ---- load from an explicit file path -------------------------------------------------------------------
p = write("external/shout.py", '''
    import hostapp
    @hostapp.register("shout", priority=5)
    def s(text):
        return text + "?"
''')
spec = importlib.util.spec_from_file_location("ext_shout", p)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
print("spec name:", spec.name, "registered:", sorted(hostapp.REGISTRY), "->", hostapp.run("hey"))
print("find_spec present/absent:", importlib.util.find_spec("hostapp.plugins.upper") is not None,
      importlib.util.find_spec("hostapp.plugins.nonexistent") is None)

# ---- hot reload ---------------------------------------------------------------------------------------
write("hostapp/plugins/upper.py", '''
    from .. import register
    from . import PLUGIN_API

    @register("upper", priority=10)
    def up(text):
        return "<" + text.upper() + ">"

    API = PLUGIN_API + 1
''')
importlib.invalidate_caches()
up = importlib.reload(sys.modules["hostapp.plugins.upper"])
print("after reload:", hostapp.run("hi"), up.API)

# ---- entry points via importlib.metadata ------------------------------------------------------------------
write("hostapp_extras-0.1.dist-info/METADATA", "Metadata-Version: 2.1\nName: hostapp-extras\nVersion: 0.1\n")
write("hostapp_extras-0.1.dist-info/entry_points.txt", "[hostapp.plugins]\nupper_ep = hostapp.plugins.upper:up\nshout_ep = ext_shout:s\n\n[console_scripts]\nhostapp-run = hostapp:run\n")
sys.modules["ext_shout"] = mod
eps = importlib.metadata.entry_points(group="hostapp.plugins")
print("entry points:", sorted((e.name, e.value) for e in eps))
fn = {e.name: e for e in eps}["upper_ep"].load()
print("ep load:", fn("abc"))
print("console script:", [(e.name, e.group) for e in importlib.metadata.entry_points(group="console_scripts") if e.name == "hostapp-run"])
print("dist:", importlib.metadata.version("hostapp-extras"), importlib.metadata.metadata("hostapp-extras")["Name"])

# ---- cleanup -----------------------------------------------------------------------------------------
for name in [n for n in sys.modules if n == "hostapp" or n.startswith("hostapp.")]:
    del sys.modules[name]
sys.path.remove(root)
shutil.rmtree(root)
try:
    importlib.import_module("hostapp")
except ModuleNotFoundError as e:
    print("gone:", e.name)
print("OK")
