# nython: module    (import it by name: it runs in a module scope of its own)
# nython: python    (Python's binding rule: a name a function binds is its local - round 92)
# lib/nyinit/config.ny - service definitions: TOML or JSON -> validated ServiceSpec objects.
#
#     [supervisor]                       # optional
#     runtime_dir = ".nyinit"            # control socket, state file, logs (relative to this file)
#     subreaper = true                   # adopt and reap orphaned grandchildren (Linux)
#     [supervisor.vars]                  # extra ${NAME} for commands, env and cwd
#
#     [service.web]
#     command = ["python3", "-m", "http.server", "${PORT}"]      # argv: no shell  (or shell = true + a string)
#     cwd = "."   (default: the directory of this file)   env = { PORT = "8080" }   type = "simple"      # or "oneshot"
#     restart = "on-failure"             # never | on-failure | always
#     restart_delay = 1.0  backoff_factor = 2.0  max_delay = 30  jitter = 0.1
#     max_restarts = 10  restart_window = 60  stable_after = 10  # more than 10 restarts in 60 s: failed
#     after = ["db"]  requires = ["migrate"]  autostart = true
#     stop_signal = "TERM"  stop_timeout = 10                    # then SIGKILL to the whole process group
#     start_timeout = 30  ready_delay = 0                        # without a health check: ready after this
#     [service.web.health]               # readiness gate for dependants, and liveness afterwards
#     type = "http"  port = 8080  path = "/"  interval = 1  timeout = 2  retries = 3  start_period = 0
#     [service.web.limits]
#     cpu_percent = 50  memory = "256M"  memory_action = "kill"  nice = 5  ionice = "idle"  pids_max = 100
#     cgroup = "auto"                    # auto (cgroup v2 when this host allows it, else the governor) | yes | no
#     [service.web.log]
#     max_bytes = "1M"  backups = 3  merge_stderr = true
#
# `after` orders (start later, stop earlier); `requires` is `after` plus: the dependant is not started
# unless the dependency is ready, is stopped when it is stopped or has failed, and `start`/`restart`
# act on it too.  A dependency is *ready* when its health check passes (or, with none, when it has run
# for `ready_delay`), and for a oneshot when it exited with a success code.

import os
import re
import sys
import json
import signal
import shlex

try:
    import tomllib
except ImportError:
    tomllib = None


class ConfigError(ValueError):
    """A service definition that cannot be used; the message names the service and the key."""


RESTART_POLICIES = ("never", "on-failure", "always")
SERVICE_TYPES = ("simple", "oneshot")
HEALTH_TYPES = ("tcp", "http", "command")

_SERVICE_KEYS = {
    "command": None, "shell": False, "cwd": None, "env": {}, "env_inherit": True, "type": "simple",
    "restart": "never", "restart_delay": 1.0, "backoff_factor": 2.0, "max_delay": 30.0, "jitter": 0.1,
    "max_restarts": 10, "restart_window": 60.0, "stable_after": 10.0, "success_codes": [0],
    "after": [], "requires": [], "autostart": True, "stop_signal": "TERM", "stop_timeout": 10.0,
    "start_timeout": 30.0, "ready_delay": 0.0, "restart_on_unhealthy": True, "health": None,
    "limits": None, "log": None, "description": "",
}
_HEALTH_KEYS = {"type": None, "host": "127.0.0.1", "port": None, "path": "/", "url": None, "command": None,
                "interval": 1.0, "timeout": 2.0, "retries": 3, "start_period": 0.0, "expect_status": [200],
                "success_threshold": 1}
_LIMIT_KEYS = {"cpu_percent": None, "memory": None, "memory_action": "kill", "nice": None, "ionice": None,
               "pids_max": None, "io_max": None, "cgroup": "auto"}
_LOG_KEYS = {"file": None, "max_bytes": 1 << 20, "backups": 3, "merge_stderr": True}
_SUPERVISOR_KEYS = {"runtime_dir": ".nyinit", "log_dir": None, "state_file": None, "subreaper": True,
                    "vars": {}, "tick": 0.05, "stop_timeout": None}

_SIZE_UNITS = {"": 1, "b": 1, "k": 1 << 10, "kb": 1 << 10, "kib": 1 << 10, "m": 1 << 20, "mb": 1 << 20,
               "mib": 1 << 20, "g": 1 << 30, "gb": 1 << 30, "gib": 1 << 30, "t": 1 << 40, "tb": 1 << 40}
_VAR = re.compile(r"\$\{([A-Za-z_][A-Za-z0-9_.]*)(?::-([^}]*))?\}")
_NAME = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9_.@-]*$")


def parse_size(value, what="size"):
    """512, "512", "256M", "1.5G", "64KiB" -> bytes."""
    if isinstance(value, bool):
        raise ConfigError("%s: not a size: %r" % (what, value))
    if isinstance(value, (int, float)):
        return int(value)
    m = re.match(r"^\s*([0-9]*\.?[0-9]+)\s*([A-Za-z]*)\s*$", str(value))
    if not m or m.group(2).lower() not in _SIZE_UNITS:
        raise ConfigError("%s: not a size: %r (use 1048576, \"256M\", \"1.5G\")" % (what, value))
    return int(float(m.group(1)) * _SIZE_UNITS[m.group(2).lower()])


def parse_signal(value, what="signal"):
    """"TERM", "SIGTERM", 15 -> the signal number."""
    if isinstance(value, int) and not isinstance(value, bool):
        if value < 1:
            raise ConfigError("%s: not a signal: %r" % (what, value))
        return value
    name = str(value).upper()
    if not name.startswith("SIG"):
        name = "SIG" + name
    sig = getattr(signal, name, None)
    if sig is None or not name.isupper() or name.startswith("SIG_"):
        raise ConfigError("%s: unknown signal %r" % (what, value))
    return int(sig)


def _num(v, what, lo=None, hi=None, integer=False):
    if isinstance(v, bool) or not isinstance(v, (int, float)):
        raise ConfigError("%s: expected a number, got %r" % (what, v))
    if integer and int(v) != v:
        raise ConfigError("%s: expected an integer, got %r" % (what, v))
    if lo is not None and v < lo:
        raise ConfigError("%s: must be >= %s, got %r" % (what, lo, v))
    if hi is not None and v > hi:
        raise ConfigError("%s: must be <= %s, got %r" % (what, hi, v))
    return int(v) if integer else v


def _strlist(v, what):
    if isinstance(v, str):
        v = [v]
    if not isinstance(v, (list, tuple)) or not all(isinstance(x, str) for x in v):
        raise ConfigError("%s: expected a list of names, got %r" % (what, v))
    return list(v)


def _expand(text, env, what):
    def sub(m):
        key = m.group(1)
        if key in env:
            return str(env[key])
        if m.group(2) is not None:
            return m.group(2)
        raise ConfigError("%s: ${%s} is not defined (add it to env, [supervisor.vars] or the environment)" % (what, key))
    return _VAR.sub(sub, text)


def _check_keys(d, allowed, what):
    if not isinstance(d, dict):
        raise ConfigError("%s: expected a table, got %r" % (what, d))
    for k in d:
        if k not in allowed:
            raise ConfigError("%s: unknown key %r (known: %s)" % (what, k, ", ".join(sorted(allowed))))


def _parse_ionice(v, what):
    """"idle", "be", "be:4", "rt:2", "none", or [class, value] -> (class, value)."""
    classes = {"none": 0, "rt": 1, "realtime": 1, "be": 2, "best-effort": 2, "idle": 3}
    if isinstance(v, (list, tuple)) and len(v) == 2:
        return int(v[0]), int(v[1])
    if isinstance(v, int) and not isinstance(v, bool):
        return v, 0
    name, _, val = str(v).lower().partition(":")
    if name not in classes:
        raise ConfigError("%s: ionice is none, rt, be or idle (optionally :0-7), got %r" % (what, v))
    value = int(val) if val else (0 if classes[name] in (0, 3) else 4)
    if classes[name] in (0, 3) and value:
        raise ConfigError("%s: ionice class %s takes no value" % (what, name))
    if not 0 <= value <= 7:
        raise ConfigError("%s: ionice value must be 0-7" % what)
    return classes[name], value


class ServiceSpec:
    """One validated service definition.  `to_dict()` is canonical (a reload compares them)."""

    def __init__(self, name, d, config_dir=".", variables=None):
        if not isinstance(name, str) or not _NAME.match(name):
            raise ConfigError("service name %r: use letters, digits, _ . @ -" % (name,))
        what = "service %s" % name
        _check_keys(d, _SERVICE_KEYS, what)
        self.name = name
        full = dict(_SERVICE_KEYS)
        full.update(d)
        if full["command"] is None:
            raise ConfigError("%s: command is required" % what)
        self.shell = bool(full["shell"])
        env = {}
        if not isinstance(full["env"], dict):
            raise ConfigError("%s: env must be a table" % what)
        scope = dict(os.environ)
        scope.update(variables or {})
        scope["config_dir"] = config_dir
        scope["name"] = name
        for k, v in full["env"].items():
            env[str(k)] = _expand(str(v), scope, "%s env.%s" % (what, k))
        scope.update(env)
        cmd = full["command"]
        if self.shell:
            if not isinstance(cmd, str):
                raise ConfigError("%s: with shell = true, command is one string" % what)
            self.command = _expand(cmd, scope, what + " command")
        else:
            if isinstance(cmd, str):
                try:
                    cmd = shlex.split(cmd)
                except ValueError as e:
                    raise ConfigError("%s: command: %s" % (what, e))
            if not isinstance(cmd, (list, tuple)) or not cmd or not all(isinstance(x, str) for x in cmd):
                raise ConfigError("%s: command is a non-empty list of strings (argv, no shell)" % what)
            self.command = [_expand(x, scope, what + " command") for x in cmd]
        self.env = env
        self.env_inherit = bool(full["env_inherit"])
        cwd = full["cwd"]
        if cwd is None:
            self.cwd = os.path.abspath(config_dir)      # relative commands and files are the configuration's own
        else:
            cwd = _expand(str(cwd), scope, what + " cwd")
            self.cwd = os.path.normpath(cwd if os.path.isabs(cwd) else os.path.join(config_dir, cwd))
        if full["type"] not in SERVICE_TYPES:
            raise ConfigError("%s: type is one of %s, got %r" % (what, ", ".join(SERVICE_TYPES), full["type"]))
        self.type = full["type"]
        if full["restart"] not in RESTART_POLICIES:
            raise ConfigError("%s: restart is one of %s, got %r" % (what, ", ".join(RESTART_POLICIES), full["restart"]))
        self.restart = full["restart"]
        self.restart_delay = float(_num(full["restart_delay"], what + " restart_delay", 0))
        self.backoff_factor = float(_num(full["backoff_factor"], what + " backoff_factor", 1))
        self.max_delay = float(_num(full["max_delay"], what + " max_delay", 0))
        self.jitter = float(_num(full["jitter"], what + " jitter", 0, 1))
        self.max_restarts = _num(full["max_restarts"], what + " max_restarts", 0, integer=True)
        self.restart_window = float(_num(full["restart_window"], what + " restart_window", 0))
        self.stable_after = float(_num(full["stable_after"], what + " stable_after", 0))
        codes = full["success_codes"]
        if isinstance(codes, int):
            codes = [codes]
        self.success_codes = [_num(c, what + " success_codes", integer=True) for c in codes]
        self.after = _strlist(full["after"], what + " after")
        self.requires = _strlist(full["requires"], what + " requires")
        self.autostart = bool(full["autostart"])
        self.stop_signal = parse_signal(full["stop_signal"], what + " stop_signal")
        self.stop_timeout = float(_num(full["stop_timeout"], what + " stop_timeout", 0))
        self.start_timeout = float(_num(full["start_timeout"], what + " start_timeout", 0))
        self.ready_delay = float(_num(full["ready_delay"], what + " ready_delay", 0))
        self.restart_on_unhealthy = bool(full["restart_on_unhealthy"])
        self.description = str(full["description"])
        self.health = self._health(full["health"], what + " health", scope)
        self.limits = self._limits(full["limits"], what + " limits")
        self.log = self._log(full["log"], what + " log")

    @staticmethod
    def _health(h, what, scope):
        if h is None:
            return None
        _check_keys(h, _HEALTH_KEYS, what)
        full = dict(_HEALTH_KEYS)
        full.update(h)
        if full["type"] is None:
            full["type"] = "http" if (full["url"] or full["path"] != "/") else ("command" if full["command"] else "tcp")
        if full["type"] not in HEALTH_TYPES:
            raise ConfigError("%s: type is one of %s, got %r" % (what, ", ".join(HEALTH_TYPES), full["type"]))
        out = {"type": full["type"], "host": str(full["host"]), "path": str(full["path"]),
               "interval": float(_num(full["interval"], what + " interval", 0.01)),
               "timeout": float(_num(full["timeout"], what + " timeout", 0.01)),
               "retries": _num(full["retries"], what + " retries", 1, integer=True),
               "start_period": float(_num(full["start_period"], what + " start_period", 0)),
               "success_threshold": _num(full["success_threshold"], what + " success_threshold", 1, integer=True)}
        exp = full["expect_status"]
        out["expect_status"] = [int(exp)] if isinstance(exp, int) else [int(x) for x in exp]
        if full["type"] in ("tcp", "http"):
            port = full["port"]
            if full["url"]:
                url = _expand(str(full["url"]), scope, what + " url")
                m = re.match(r"^http://([^/:]+)(?::([0-9]+))?(/.*)?$", url)
                if not m:
                    raise ConfigError("%s: url must be http://host[:port]/path, got %r" % (what, url))
                out["host"] = m.group(1)
                port = int(m.group(2) or 80)
                out["path"] = m.group(3) or "/"
            if port is None:
                raise ConfigError("%s: a %s check needs port (or url)" % (what, full["type"]))
            if isinstance(port, str):
                port = int(_expand(port, scope, what + " port"))
            out["port"] = _num(port, what + " port", 1, 65535, integer=True)
        else:
            cmd = full["command"]
            if isinstance(cmd, str):
                cmd = shlex.split(cmd)
            if not isinstance(cmd, (list, tuple)) or not cmd:
                raise ConfigError("%s: a command check needs command (argv)" % what)
            out["command"] = [_expand(str(x), scope, what + " command") for x in cmd]
        return out

    @staticmethod
    def _limits(lim, what):
        if lim is None:
            return {}
        _check_keys(lim, _LIMIT_KEYS, what)
        out = {}
        if lim.get("cpu_percent") is not None:
            out["cpu_percent"] = float(_num(lim["cpu_percent"], what + " cpu_percent", 0.1))
        if lim.get("memory") is not None:
            out["memory"] = parse_size(lim["memory"], what + " memory")
        action = lim.get("memory_action", "kill")
        if action not in ("term", "kill", "stop"):
            raise ConfigError("%s: memory_action is term, kill or stop, got %r" % (what, action))
        out["memory_action"] = action
        if lim.get("nice") is not None:
            out["nice"] = _num(lim["nice"], what + " nice", -20, 19, integer=True)
        if lim.get("ionice") is not None:
            out["ionice"] = list(_parse_ionice(lim["ionice"], what + " ionice"))
        if lim.get("pids_max") is not None:
            out["pids_max"] = _num(lim["pids_max"], what + " pids_max", 1, integer=True)
        if lim.get("io_max") is not None:
            io = lim["io_max"]
            _check_keys(io, {"dev", "rbps", "wbps", "riops", "wiops"}, what + " io_max")
            if "dev" not in io:
                raise ConfigError("%s io_max: dev (\"major:minor\") is required" % what)
            out["io_max"] = {k: (str(v) if k == "dev" else parse_size(v, what + " io_max." + k)) for k, v in io.items()}
        cg = lim.get("cgroup", "auto")
        if cg is True:
            cg = "yes"
        if cg is False:
            cg = "no"
        if cg not in ("auto", "yes", "no"):
            raise ConfigError("%s: cgroup is auto, yes or no, got %r" % (what, cg))
        out["cgroup"] = cg
        return out

    @staticmethod
    def _log(lg, what):
        full = dict(_LOG_KEYS)
        if lg is not None:
            _check_keys(lg, _LOG_KEYS, what)
            full.update(lg)
        return {"file": full["file"], "max_bytes": parse_size(full["max_bytes"], what + " max_bytes"),
                "backups": _num(full["backups"], what + " backups", 0, integer=True),
                "merge_stderr": bool(full["merge_stderr"])}

    def to_dict(self):
        return {"name": self.name, "command": self.command, "shell": self.shell, "cwd": self.cwd,
                "env": dict(self.env), "env_inherit": self.env_inherit, "type": self.type,
                "restart": self.restart, "restart_delay": self.restart_delay,
                "backoff_factor": self.backoff_factor, "max_delay": self.max_delay, "jitter": self.jitter,
                "max_restarts": self.max_restarts, "restart_window": self.restart_window,
                "stable_after": self.stable_after, "success_codes": list(self.success_codes),
                "after": list(self.after), "requires": list(self.requires), "autostart": self.autostart,
                "stop_signal": self.stop_signal, "stop_timeout": self.stop_timeout,
                "start_timeout": self.start_timeout, "ready_delay": self.ready_delay,
                "restart_on_unhealthy": self.restart_on_unhealthy, "health": self.health,
                "limits": self.limits, "log": self.log, "description": self.description}

    def same_as(self, other):
        return json.dumps(self.to_dict(), sort_keys=True) == json.dumps(other.to_dict(), sort_keys=True)

    def deps(self):
        """Every name this service waits for (after + requires), in order, once."""
        seen = []
        for n in self.after + self.requires:
            if n not in seen:
                seen.append(n)
        return seen

    def __repr__(self):
        return "<ServiceSpec %s %s>" % (self.name, self.command)


class Config:
    """The whole file: `settings` ([supervisor]), `services` (name -> ServiceSpec, file order),
    `path` (None for an in-memory one) and `dir`."""

    def __init__(self, data, path=None):
        if not isinstance(data, dict):
            raise ConfigError("the configuration must be a table")
        for k in data:
            if k not in ("supervisor", "service", "services"):
                raise ConfigError("unknown top-level key %r (use [supervisor] and [service.NAME])" % k)
        self.path = path
        self.dir = os.path.dirname(os.path.abspath(path)) if path else os.getcwd()
        sup = data.get("supervisor", {})
        _check_keys(sup, _SUPERVISOR_KEYS, "supervisor")
        self.settings = dict(_SUPERVISOR_KEYS)
        self.settings.update(sup)
        variables = {str(k): str(v) for k, v in dict(self.settings["vars"]).items()}
        raw = data.get("service", data.get("services", {}))
        if not isinstance(raw, dict):
            raise ConfigError("[service.NAME] tables expected")
        self.services = {}
        for name, d in raw.items():
            self.services[name] = ServiceSpec(name, d, self.dir, variables)
        for spec in self.services.values():
            for dep in spec.deps():
                if dep not in self.services:
                    raise ConfigError("service %s: depends on %r, which is not defined" % (spec.name, dep))
                if dep == spec.name:
                    raise ConfigError("service %s depends on itself" % spec.name)
        self.order()      # a cycle is a ConfigError now, not at start

    def order(self):
        """Names in start order (dependencies first; ties keep file order)."""
        import graphlib
        ts = graphlib.TopologicalSorter()
        for name, spec in self.services.items():
            ts.add(name, *spec.deps())
        try:
            order = list(ts.static_order())
        except graphlib.CycleError as e:
            cycle = e.args[1] if len(e.args) > 1 else []
            raise ConfigError("dependency cycle: " + " -> ".join(cycle))
        # static_order is not stable for independent nodes: keep file order among them
        rank = {n: i for i, n in enumerate(self.services)}
        depth = {}
        for n in order:
            depth[n] = 1 + max([depth[d] for d in self.services[n].deps()] or [0])
        return sorted(order, key=lambda n: (depth[n], rank[n]))

    def runtime_dir(self):
        d = self.settings["runtime_dir"]
        return os.path.normpath(d if os.path.isabs(d) else os.path.join(self.dir, d))

    def to_dict(self):
        return {"supervisor": {k: v for k, v in self.settings.items()},
                "service": {n: s.to_dict() for n, s in self.services.items()}}


def parse(text, fmt="toml", path=None):
    """Parse configuration text ("toml" or "json")."""
    if fmt == "toml":
        if tomllib is None:
            raise ConfigError("TOML needs the tomllib module")
        try:
            data = tomllib.loads(text)
        except Exception as e:
            raise ConfigError("%s: %s" % (path or "<toml>", e))
    elif fmt == "json":
        try:
            data = json.loads(text)
        except ValueError as e:
            raise ConfigError("%s: %s" % (path or "<json>", e))
    else:
        raise ConfigError("format is toml or json")
    return Config(data, path)


def load(path):
    """Read a .toml / .json (or by content) configuration file."""
    try:
        with open(path, "r") as f:
            text = f.read()
    except OSError as e:
        raise ConfigError("cannot read %s: %s" % (path, e))
    fmt = "json" if (path.lower().endswith(".json") or text.lstrip().startswith("{")) else "toml"
    return parse(text, fmt, os.path.abspath(path))


def from_dict(data, path=None):
    """A Config from a plain dict (the same shape as the file)."""
    return Config(data, path)
