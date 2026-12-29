# nython: module    (import it by name: it runs in a module scope of its own)
# nython: python    (Python's binding rule: a name a function binds is its local - round 92)
# lib/nyinit/cli.ny - `nython -m nyinit ...`
#
#   nyinit check  CONFIG                    validate; print the start order
#   nyinit run    CONFIG [-d DIR]           foreground; ends when every service has finished (oneshots), or on SIGTERM/SIGINT
#   nyinit daemon CONFIG [-d DIR] [-f]      detach (POSIX) and supervise; -f stays in the foreground
#   nyinit ctl [-d DIR | -c CONFIG] VERB [NAME] [-n LINES] [--no-wait] [--json] [--timeout S]
#       VERB: list status start stop restart logs events reload ping shutdown
#
# DIR is the runtime directory (control socket, state.json, logs/); default: `.nyinit` beside CONFIG
# (`runtime_dir` in [supervisor]) - ctl finds it from -d, $NYINIT_DIR, -c CONFIG, or ./.nyinit.

import os
import sys
import json
import time

from nyinit import config as _config
from nyinit.config import ConfigError
from nyinit.supervisor import Supervisor, AlreadyRunning, SupervisorError
from nyinit.control import ControlServer, Client, CtlError

USAGE = """usage: nython -m nyinit COMMAND ...

  check  CONFIG                   validate a configuration and print the start order
  run    CONFIG [-d DIR]          supervise in the foreground; exits when everything has finished or on SIGTERM
         [--no-control] [--no-subreaper] [--keep-running]
  daemon CONFIG [-d DIR] [-f]     detach and supervise (-f: stay in the foreground)
  ctl    [-d DIR | -c CONFIG] VERB [NAME] [-n LINES] [--no-wait] [--json] [--timeout S]
         VERB is one of: list status start stop restart logs events reload ping shutdown
  limit  PID [--cpu PERCENT] [--memory SIZE] [--action term|kill|stop] [--for SECONDS]
                                  limit any process in the background (detached governor); returns at once
  limits                          the limits in force      unlimit PID   release one
"""


def _err(msg):
    sys.stderr.write("nyinit: %s\n" % msg)


def _opts(argv, flags, valued):
    """A tiny parser: returns (positionals, options)."""
    pos = []
    opt = {}
    i = 0
    while i < len(argv):
        a = argv[i]
        if a in flags:
            opt[a] = True
        elif a in valued:
            i += 1
            if i >= len(argv):
                raise SystemExit("nyinit: option %s needs a value" % a)
            opt[a] = argv[i]
        elif a.startswith("-") and len(a) > 1:
            raise SystemExit("nyinit: unknown option %s\n%s" % (a, USAGE))
        else:
            pos.append(a)
        i += 1
    return pos, opt


def _runtime_dir(opt, pos_config=None):
    if opt.get("-d"):
        return os.path.abspath(opt["-d"])
    if os.environ.get("NYINIT_DIR"):
        return os.path.abspath(os.environ["NYINIT_DIR"])
    cfg = opt.get("-c") or pos_config
    if cfg:
        return _config.load(cfg).runtime_dir()
    return os.path.abspath(".nyinit")


def _alive(pid):
    """A live (not zombie) process with this pid."""
    from nyinit.supervisor import _pid_identity
    return bool(pid) and _pid_identity(pid) is not None


def _fmt_uptime(s):
    if s is None:
        return "-"
    s = int(s)
    if s < 120:
        return "%ds" % s
    if s < 7200:
        return "%dm%02ds" % (s // 60, s % 60)
    return "%dh%02dm" % (s // 3600, (s % 3600) // 60)


def format_table(rows):
    out = ["%-16s %-9s %7s %-5s %8s %6s %8s" % ("NAME", "STATE", "PID", "READY", "RESTARTS", "EXIT", "UPTIME")]
    for r in rows:
        out.append("%-16s %-9s %7s %-5s %8s %6s %8s" % (
            r["name"][:16], r["state"], r["pid"] if r["pid"] else "-", "yes" if r["ready"] else "no",
            r["restarts"], "-" if r["last_exit"] is None else r["last_exit"], _fmt_uptime(r["uptime"])))
    return "\n".join(out)


def format_status(s):
    lines = ["%s - %s" % (s["name"], s["state"])]
    for k in ("description", "type", "want", "pid", "ready", "unhealthy", "uptime", "restarts", "failures",
              "last_exit", "last_error", "next_restart_in", "after", "requires", "log"):
        v = s.get(k)
        if v in (None, "", []) and k not in ("ready",):
            continue
        lines.append("  %-16s %s" % (k, _fmt_uptime(v) if k == "uptime" else v))
    lines.append("  %-16s %s" % ("command", s["command"] if isinstance(s["command"], str) else " ".join(s["command"])))
    if s.get("health"):
        h = s["health"]
        lines.append("  %-16s %s %s (%d checks, %d passing in a row)" % ("health", h["type"], h["detail"], h["checks"], h["ok_streak"]))
    if s.get("limit_backend"):
        lines.append("  %-16s %s" % ("limits via", s["limit_backend"]))
    for n in s.get("limit_notes", []):
        lines.append("  %-16s %s" % ("note", n))
    return "\n".join(lines)


# ── commands ─────────────────────────────────────────────────────────────────

def cmd_check(argv):
    pos, opt = _opts(argv, (), ())
    if len(pos) != 1:
        _err("check needs CONFIG")
        return 2
    try:
        cfg = _config.load(pos[0])
    except ConfigError as e:
        _err(str(e))
        return 2
    print("%s: %d service(s) ok" % (pos[0], len(cfg.services)))
    for n in cfg.order():
        s = cfg.services[n]
        print("  %-16s %-7s %s%s" % (n, s.type, "autostart" if s.autostart else "manual",
                                    ("  after " + ", ".join(s.deps())) if s.deps() else ""))
    return 0


def _daemonize(runtime_dir, logfile):
    """Classic double fork.  Returns True in the detached child, False in the original process (which
    has waited for the supervisor's control socket to answer)."""
    sys.stdout.flush()
    sys.stderr.flush()
    pid = os.fork()
    if pid > 0:
        client = Client(runtime_dir, timeout=3.0)
        end = time.time() + 20.0
        while time.time() < end:
            if client.alive():
                return False
            time.sleep(0.1)
        _err("the supervisor did not come up in 20s (see %s)" % logfile)
        raise SystemExit(1)
    os.setsid()
    if os.fork() > 0:
        os._exit(0)
    os.chdir("/")
    devnull = os.open(os.devnull, os.O_RDWR)
    out = os.open(logfile, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o644)
    os.dup2(devnull, 0)
    os.dup2(out, 1)
    os.dup2(out, 2)
    return True


def _supervise(cfg_path, opt, until_idle, detach_log=None):
    cfg = _config.load(cfg_path)
    runtime_dir = os.path.abspath(opt["-d"]) if opt.get("-d") else cfg.runtime_dir()
    sup = Supervisor(cfg, runtime_dir=runtime_dir)
    want_reaper = bool(cfg.settings.get("subreaper")) and not opt.get("--no-subreaper")
    if want_reaper:
        sup.enable_subreaper()
    try:
        rec = sup.recover()
    except AlreadyRunning as e:
        _err(str(e))
        return 2
    sup.install_signal_handlers()
    server = None
    if not opt.get("--no-control"):
        server = ControlServer(sup)
        server.start()
    try:
        sup.start()
        code = sup.run(until_idle=until_idle)
    finally:
        if server is not None:
            server.stop()
    return code


def cmd_run(argv):
    pos, opt = _opts(argv, ("--no-control", "--no-subreaper", "--keep-running"), ("-d",))
    if len(pos) != 1:
        _err("run needs CONFIG")
        return 2
    try:
        return _supervise(pos[0], opt, until_idle=not opt.get("--keep-running"))
    except (ConfigError, SupervisorError) as e:
        _err(str(e))
        return 2


def cmd_daemon(argv):
    pos, opt = _opts(argv, ("-f", "--foreground", "--no-subreaper"), ("-d", "--log"))
    if len(pos) != 1:
        _err("daemon needs CONFIG")
        return 2
    try:
        cfg = _config.load(pos[0])
    except ConfigError as e:
        _err(str(e))
        return 2
    runtime_dir = os.path.abspath(opt["-d"]) if opt.get("-d") else cfg.runtime_dir()
    os.makedirs(runtime_dir, exist_ok=True)
    opt["-d"] = runtime_dir
    cfg_path = os.path.abspath(pos[0])
    if not (opt.get("-f") or opt.get("--foreground")):
        if sys.platform == "win32" or not hasattr(os, "fork"):
            _err("daemon cannot detach on this platform: use `run`")
            return 2
        if Client(runtime_dir, timeout=2.0).alive():
            _err("a supervisor is already running for %s" % runtime_dir)
            return 2
        logfile = opt.get("--log") or os.path.join(runtime_dir, "nyinit.log")
        if not _daemonize(runtime_dir, logfile):
            info = Client(runtime_dir).info()
            print("nyinit: supervisor started, pid %s, control %s" % (info.get("pid"), info.get("path") or "%s:%s" % (info["host"], info["port"])))
            return 0
    try:
        return _supervise(cfg_path, opt, until_idle=False)
    except (ConfigError, SupervisorError) as e:
        _err(str(e))
        return 2


def cmd_ctl(argv):
    pos, opt = _opts(argv, ("--no-wait", "--json"), ("-d", "-c", "-n", "--timeout", "--stream"))
    if not pos:
        _err("ctl needs a verb\n" + USAGE)
        return 2
    verb = pos[0]
    name = pos[1] if len(pos) > 1 else None
    try:
        client = Client(_runtime_dir(opt), timeout=float(opt.get("--timeout", 60.0)))
        wait = not opt.get("--no-wait")
        timeout = float(opt.get("--timeout", 30.0))
        if verb in ("start", "stop", "restart", "logs", "status") and verb in ("restart", "logs") and not name:
            _err("%s needs a service name" % verb)
            return 2
        if verb == "list":
            res = client.call("list")
            print(json.dumps(res) if opt.get("--json") else format_table(res))
        elif verb == "status":
            res = client.call("status", name=name)
            if opt.get("--json"):
                print(json.dumps(res, default=str))
            elif name:
                print(format_status(res))
            else:
                s = res["supervisor"]
                print("supervisor pid %s, up %s, %d service(s)%s" % (s["pid"], _fmt_uptime(s["uptime"]), s["services"],
                                                                 ", subreaper" if s["subreaper"] else ""))
                print(format_table([{"name": x["name"], "state": x["state"], "pid": x["pid"], "ready": x["ready"],
                                     "restarts": x["restarts"], "last_exit": x["last_exit"], "uptime": x["uptime"]}
                                    for x in res["services"]]))
        elif verb in ("start", "stop", "restart"):
            res = client.call(verb, name=name, wait=wait, timeout=timeout, **({} if verb != "x" else {}))
            if opt.get("--json"):
                print(json.dumps(res))
            else:
                key = {"start": "started", "stop": "stopped", "restart": "restarted"}[verb]
                st = client.call("list")
                states = {r["name"]: r["state"] for r in st}
                print(", ".join("%s: %s" % (n, states.get(n, "?")) for n in res[key]))
                if verb != "stop" and wait:
                    bad = [n for n in res[key] if states.get(n) == "failed"]
                    if bad:
                        return 1
        elif verb == "logs":
            res = client.call("logs", name=name, lines=int(opt.get("-n", 50)), stream=opt.get("--stream", "all"))
            for ln in res["lines"]:
                print(ln)
        elif verb == "events":
            res = client.call("events", lines=int(opt.get("-n", 50)))
            for e in res:
                print("%s %-12s %s" % (time.strftime("%H:%M:%S", time.localtime(e["time"])), e["service"], e["text"]))
        elif verb == "reload":
            res = client.call("reload")
            print(json.dumps(res) if opt.get("--json") else "reloaded: +%s -%s ~%s" % (
                ",".join(res["added"]) or "-", ",".join(res["removed"]) or "-", ",".join(res["changed"]) or "-"))
        elif verb == "ping":
            print(json.dumps(client.call("ping")))
        elif verb == "shutdown":
            info = client.info()
            client.call("shutdown")
            end = time.time() + timeout
            while time.time() < end and (client.alive() or _alive(info.get("pid"))):
                time.sleep(0.1)
            if client.alive() or _alive(info.get("pid")):
                _err("the supervisor is still shutting down")
                return 1
            print("nyinit: supervisor %s stopped" % info.get("pid"))
        else:
            _err("unknown verb %r\n%s" % (verb, USAGE))
            return 2
    except (CtlError, ConfigError) as e:
        _err(str(e))
        return 1
    return 0


def cmd_limit(argv):
    from nyinit import limiter
    pos, opt = _opts(argv, ("--no-tree",), ("--cpu", "--memory", "--action", "--for"))
    if len(pos) != 1 or not pos[0].isdigit():
        _err("limit needs a PID")
        return 2
    try:
        rec = limiter.start(int(pos[0]), cpu=float(opt["--cpu"]) if "--cpu" in opt else None, memory=opt.get("--memory"),
                            action=opt.get("--action", "kill"), duration=float(opt["--for"]) if "--for" in opt else None,
                            tree=not opt.get("--no-tree"))
    except (limiter.LimitError, ConfigError, ValueError) as e:
        _err(str(e))
        return 1
    what = []
    if rec["cpu"] is not None:
        what.append("cpu %g%%" % rec["cpu"])
    if rec["memory"] is not None:
        what.append("memory %d bytes -> %s" % (rec["memory"], rec["action"]))
    print("limiting pid %d: %s (limiter pid %d)" % (rec["target"], ", ".join(what), rec["limiter"]))
    return 0


def cmd_limits(argv):
    from nyinit import limiter
    rows = limiter.listing()
    if "--json" in argv:
        print(json.dumps(rows))
        return 0
    print("%-8s %-8s %-8s %-14s %s" % ("PID", "LIMITER", "CPU%", "MEMORY", "UNTIL"))
    for r in rows:
        print("%-8s %-8s %-8s %-14s %s" % (r["target"], r["limiter"], r["cpu"] if r["cpu"] is not None else "-",
                                           r["memory"] if r["memory"] is not None else "-",
                                           time.strftime("%H:%M:%S", time.localtime(r["until"])) if r["until"] else "-"))
    return 0


def cmd_unlimit(argv):
    from nyinit import limiter
    if len(argv) != 1 or not argv[0].isdigit():
        _err("unlimit needs a PID")
        return 2
    if limiter.stop(int(argv[0])):
        print("released pid %s" % argv[0])
        return 0
    _err("process %s is not limited" % argv[0])
    return 1


def cmd_limiter(argv):
    """Internal: the detached process behind `limit`."""
    from nyinit import limiter
    pos, opt = _opts(argv, ("--tree", "--no-tree"), ("--dir", "--cpu", "--memory", "--action", "--for"))
    return limiter.run_limiter(int(pos[0]), opt["--dir"], float(opt["--cpu"]) if "--cpu" in opt else None,
                               int(opt["--memory"]) if "--memory" in opt else None, opt.get("--action", "kill"),
                               float(opt["--for"]) if "--for" in opt else None, not opt.get("--no-tree"))


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    if not argv or argv[0] in ("-h", "--help", "help"):
        sys.stdout.write(USAGE)
        return 0 if argv else 2
    cmd = argv[0]
    rest = argv[1:]
    table = {"check": cmd_check, "run": cmd_run, "daemon": cmd_daemon, "ctl": cmd_ctl, "limit": cmd_limit,
             "limits": cmd_limits, "unlimit": cmd_unlimit, "_limiter": cmd_limiter}
    if cmd not in table:
        _err("unknown command %r\n%s" % (cmd, USAGE))
        return 2
    return table[cmd](rest)
