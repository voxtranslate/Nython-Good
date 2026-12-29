# nython: python
# Config pipeline: defaults -> TOML file -> INI file -> JSON overlay -> environment -> argparse overrides,
# each layer merged deeply; the result is written back as JSON and INI and re-read; logging goes to a
# rotating file (RotatingFileHandler) plus a memory handler; interpolation, type coercion and errors.
import argparse, configparser, copy, io, json, logging, logging.handlers, os, sys, tempfile
try:
    import tomllib
except ImportError:                     # pragma: no cover
    tomllib = None

tmp = tempfile.mkdtemp(prefix="cfg_")
log_path = os.path.join(tmp, "app.log")

# ---- logging: rotating file + an in-memory capture of the same records ---------------------------------
logger = logging.getLogger("pipeline")
logger.setLevel(logging.DEBUG)
logger.propagate = False
fh = logging.handlers.RotatingFileHandler(log_path, maxBytes=600, backupCount=3)
fh.setFormatter(logging.Formatter("%(levelname)s:%(name)s:%(message)s"))
logger.addHandler(fh)
mem = io.StringIO()
sh = logging.StreamHandler(mem)
sh.setLevel(logging.WARNING)
sh.setFormatter(logging.Formatter("[%(levelname)s] %(message)s"))
logger.addHandler(sh)


def deep_merge(base, over):
    out = copy.deepcopy(base)
    for k, v in over.items():
        if isinstance(v, dict) and isinstance(out.get(k), dict):
            out[k] = deep_merge(out[k], v)
        else:
            out[k] = copy.deepcopy(v)
    return out


def coerce(s):
    for conv in (int, float):
        try:
            return conv(s)
        except ValueError:
            pass
    if s.lower() in ("true", "yes", "on"):
        return True
    if s.lower() in ("false", "no", "off"):
        return False
    return s


DEFAULTS = {"server": {"host": "localhost", "port": 8000, "tls": False}, "db": {"url": "sqlite://", "pool": 5},
            "features": ["a"], "name": "demo"}

toml_text = '''
name = "from-toml"
features = ["a", "b"]

[server]
port = 9090
tls = true

[db]
url = "postgres://db.internal/app"
pool = 10

[[jobs]]
id = 1
cron = "0 * * * *"

[[jobs]]
id = 2
cron = "*/5 * * * *"
'''
ini_text = '''
[server]
host = %(base)s.example.com
port = 8443

[paths]
root = /srv/app
data = %(root)s/data
logs = ${root}/logs

[DEFAULT]
base = eu1
'''
json_text = '{"db": {"pool": 20}, "features": ["z"], "extra": {"nested": {"deep": [1, 2, 3]}}}'

cfg = copy.deepcopy(DEFAULTS)
logger.info("defaults loaded")
if tomllib:
    t = tomllib.loads(toml_text)
    print("toml jobs:", t["jobs"])
    cfg = deep_merge(cfg, t)
    logger.info("toml merged: %d keys", len(t))
else:
    cfg = deep_merge(cfg, {"name": "from-toml", "features": ["a", "b"], "server": {"port": 9090, "tls": True},
                           "db": {"url": "postgres://db.internal/app", "pool": 10}, "jobs": []})

cp = configparser.ConfigParser(interpolation=configparser.ExtendedInterpolation()) if False else configparser.ConfigParser()
cp.read_string(ini_text)
ini = {s: {k: coerce(v) for k, v in cp.items(s) if s != "DEFAULT"} for s in cp.sections()}
print("ini server:", ini["server"], "| paths.data:", cp["paths"]["data"], "| base visible in all sections:", cp["paths"]["base"])
cfg = deep_merge(cfg, {"server": ini["server"]})
cfg = deep_merge(cfg, json.loads(json_text))
logger.debug("json merged")

os.environ["APP_SERVER__PORT"] = "7777"
os.environ["APP_DB__POOL"] = "3"
os.environ["APP_NAME"] = "env-name"
for k, v in sorted(os.environ.items()):
    if k.startswith("APP_"):
        path = k[4:].lower().split("__")
        node = cfg
        for p in path[:-1]:
            node = node.setdefault(p, {})
        node[path[-1]] = coerce(v)
        logger.info("env override %s", k)

parser = argparse.ArgumentParser()
parser.add_argument("--set", action="append", default=[], metavar="KEY=VALUE")
parser.add_argument("--no-tls", action="store_true")
parser.add_argument("--verbose", "-v", action="count", default=0)
args = parser.parse_args(["--set", "server.host=override.local", "--set", "db.pool=99", "--set", "features=none", "-vv", "--no-tls"])
for item in args.set:
    k, _, v = item.partition("=")
    node = cfg
    parts = k.split(".")
    for p in parts[:-1]:
        node = node[p]
    node[parts[-1]] = coerce(v)
if args.no_tls:
    cfg["server"]["tls"] = False
if args.verbose > 1:
    logger.warning("verbose level %d requested", args.verbose)
try:
    cfg["server"]["port"] = int("not-a-port")
except ValueError as e:
    logger.error("bad port: %s", e)

print("final config:")
print(json.dumps(cfg, indent=2, sort_keys=True))

# ---- write back as JSON and INI, re-read, compare ---------------------------------------------------------
jpath = os.path.join(tmp, "out.json")
with open(jpath, "w") as f:
    json.dump(cfg, f, sort_keys=True)
with open(jpath) as f:
    back = json.load(f)
print("json round trip equal:", back == cfg)
out_ini = configparser.ConfigParser()
for section in ("server", "db"):
    out_ini[section] = {k: str(v) for k, v in cfg[section].items()}
buf = io.StringIO()
out_ini.write(buf)
print(buf.getvalue().strip().replace("\n\n", "\n"))
re_ini = configparser.ConfigParser()
re_ini.read_string(buf.getvalue())
print("ini typed reads:", re_ini.getint("server", "port"), re_ini.getboolean("server", "tls"), re_ini.get("db", "url"),
      re_ini.getint("db", "missing", fallback=-1))

# ---- generate enough log traffic to rotate -----------------------------------------------------------------
for i in range(40):
    logger.info("tick %03d %s", i, "x" * 20)
for h in logger.handlers:
    h.flush()
files = sorted(f for f in os.listdir(tmp) if f.startswith("app.log"))
print("log files:", files)
sizes_ok = all(os.path.getsize(os.path.join(tmp, f)) <= 700 for f in files)
print("each file near the 600-byte limit:", sizes_ok)
last = open(log_path).read().strip().splitlines()
print("current log tail:", last[-1])
oldest = open(os.path.join(tmp, "app.log.3")).read().splitlines()[0]
print("oldest kept is a log line:", oldest.startswith("INFO:pipeline:"))
print("warnings captured:", mem.getvalue().strip().splitlines())
logger.removeHandler(fh)
fh.close()
for f in os.listdir(tmp):
    os.remove(os.path.join(tmp, f))
os.rmdir(tmp)
print("OK")
