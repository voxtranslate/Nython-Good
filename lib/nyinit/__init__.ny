# nython: module    (import it by name: it runs in a module scope of its own)
# nython: python    (Python's binding rule: a name a function binds is its local - round 92)
# lib/nyinit/__init__.ny - nyinit, a service manager (round 92): supervised services from TOML or JSON
# definitions, dependency order, restart policy with backoff, health-gated readiness, process-group
# stops, resource limits (cgroup v2 when the host allows it, else nysys's governor), rotating logs, a
# control socket, persisted state.  `nython -m nyinit` is the command line; this is the API:
#
#     import nyinit
#     cfg = nyinit.load("services.toml")              # or nyinit.parse(text, "toml"), nyinit.from_dict({...})
#     sup = nyinit.Supervisor(cfg, runtime_dir="/run/me")
#     sup.start()                                      # autostart services, dependencies first
#     sup.wait_ready("web", timeout=20)                # True / False; ticks for you
#     sup.status("web")  /  sup.status()  /  sup.logs("web", 20)
#     sup.restart("web", wait=True);  sup.stop("web", wait=True)
#     sup.reload(new_cfg_or_None)                      # diff: +added -removed ~changed
#     sup.start_background()                           # a ticker thread (else call sup.tick() or run())
#     sup.shutdown()                                   # dependants first; no process left
#     nyinit.Client(runtime_dir).call("status")        # the same through a running daemon's socket
#     from nyinit import limiter; limiter.start(pid, cpu=30, memory="512M")   # a limit on any process that outlives the caller

__version__ = "0.2.1"

from nyinit.config import Config, ServiceSpec, ConfigError, load, parse, from_dict, parse_size, parse_signal
from nyinit.supervisor import Supervisor, SupervisorError, AlreadyRunning
from nyinit.service import Service, SpawnError, describe_exit, group_members, live_members
from nyinit.control import ControlServer, Client, CtlError
from nyinit.logs import RotatingLog


def main(argv=None):
    from nyinit.cli import main as _main
    return _main(argv)
