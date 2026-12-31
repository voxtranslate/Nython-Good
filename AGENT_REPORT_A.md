# Round 92, agent A - the operating-system services layer (nyinit, nycgroup, ionice, background limits)

Branch `worktree-agent-a1c756666a4a14db5` (own worktree; it was created off an older commit, so I `git reset --hard 6510199` first,
as the rules say). Commits 2e24b06 .. 3809dbc + the report commit. Not pushed. No C++ changed (no rebuild): everything is Nython.

## What exists now

### `lib/nyinit/` - a service manager (`nython -m nyinit`), Python-language subset, both engines
Files: `config.ny` (TOML/JSON -> validated `ServiceSpec`), `service.ny` (one service's state machine), `supervisor.ny`
(ordering, reload, persistence, orphans, control protocol), `control.ny` (server + `Client`), `health.ny`, `logs.ny`, `limiter.ny`,
`cli.ny`, `__main__.ny`, `__init__.ny`.
* Definitions: `[service.NAME]` with `command` (argv, no shell; `shell = true` + string optional), `cwd` (default: the config's dir),
  `env`, `${VAR}`/`${VAR:-default}`/`${config_dir}` expansion, `type = simple|oneshot`, `restart = never|on-failure|always`,
  `restart_delay/backoff_factor/max_delay/jitter`, `max_restarts` in `restart_window` (then `failed`), `stable_after` (resets the
  backoff), `success_codes`, `after`/`requires`, `autostart`, `stop_signal`/`stop_timeout`, `start_timeout`/`ready_delay`,
  `[health]` (tcp | http GET | command; interval/timeout/retries/start_period/expect_status), `[limits]`, `[log]`. Unknown keys,
  cycles, missing deps, bad sizes/signals are `ConfigError`s naming the service and key.
* Semantics: starts in topological order (graphlib), a dependant waits for READY (health passes / `ready_delay` / oneshot exited
  OK); `requires` also cascades start/stop/restart and fails the dependant when the dependency fails; stops in reverse order;
  stop = stop_signal to the whole process GROUP, then SIGKILL of the group after `stop_timeout`; a leader that exits on its own has
  its leftover group ended; restarts wait for the old group to be empty; unhealthy -> restart (policy applies); health checks run on
  probe threads so a hung check never blocks the supervisor.
* Output: stdout/stderr captured into `<runtime>/logs/NAME.log` (+ `.err.log` if `merge_stderr = false`), rotated by size with
  exact splitting (no file ever exceeds `max_bytes`), `logs` verb tails them. Measured 7 MB/s sustained, no loss.
* Daemon: `nyinit daemon CONFIG` (double-fork detach, waits until the socket answers; `-f` foreground), `nyinit run CONFIG`
  (foreground; exits 0/1 when everything has finished, or on SIGTERM/SIGINT cleanly), `nyinit check CONFIG`,
  `nyinit ctl [-d DIR|-c CONFIG] list|status|start|stop|restart|logs|events|reload|ping|shutdown [NAME]` (start/stop/restart wait
  by default, `--no-wait`, `--json`). Control: unix socket 0600 (POSIX) or 127.0.0.1 TCP + token (`control.json`, 0600), one JSON
  line each way. `state.json` (atomic) holds pids with creation times; SIGHUP/`ctl reload` apply a diff (+added -removed ~changed,
  unchanged processes untouched, bad file refused). A user `stop` is remembered across daemon restarts; a crashed supervisor's stale
  groups are ended by the next one (pid + create_time, zombie-aware, never a reused pid); a second daemon on the same dir is refused.
  `subreaper = true` (Linux prctl) adopts orphaned grandchildren and reaps their zombies.
* Limits per service: `cpu_percent`, `memory`(+`memory_action`), `pids_max`, `io_max`, `nice` (whole group, PRIO_PGRP), `ionice`
  (`idle`, `be:4`...), `cgroup = auto|yes|no`. cgroup v2 when `nycgroup.available()` (the service puts ITSELF into its group before
  `exec` -> no race), else nysys's Governor for cpu/memory; `status` says per limit which backend enforced it (`limit_backend`) and
  what could not be applied (`limit_notes`); `cgroup = yes` without cgroups refuses to start the service.
* `nyinit limit PID --cpu P --memory SIZE [--for S]`, `nyinit limits`, `nyinit unlimit PID` (`nyinit.limiter`): a DETACHED
  governor process that keeps the limit after the command returns, ends on target exit / duration / SIGTERM, always SIGCONTs, refuses
  pid 1/self/ancestors, one record per pid in `~/.nyinit/limits` (`NYINIT_LIMIT_DIR`). This is the fix for "`limit_process` blocks and forgets".

### Python API (small; documented in `lib/nyinit/__init__.ny`)
```python
import nyinit
cfg = nyinit.load("s.toml")            # or nyinit.parse(text, "toml"|"json"), nyinit.from_dict({...})
sup = nyinit.Supervisor(cfg, runtime_dir=None, subreaper=False)     # config may also be a path or a dict
sup.start(name=None)  sup.stop(name=None, wait=False)  sup.restart(name, wait=False)
sup.wait_ready(name, timeout)  sup.wait_state(name, states, timeout)  sup.wait_for(cond, timeout)   # tick for you
sup.status(name=None) -> dict | [dict]    sup.logs(name, lines, stream)    sup.summary()    sup.events
sup.reload(cfg=None) -> {"added","removed","changed","unchanged"}
sup.start_background() / sup.tick() / sup.run(until_idle=False)    sup.shutdown() -> [names killed hard]
nyinit.ControlServer(sup).start(); nyinit.Client(runtime_dir).call("status", name="web")
from nyinit import limiter;  limiter.start(pid, cpu=30, memory="512M", duration=None); limiter.listing(); limiter.stop(pid)
```
Status dict keys: name,state,want,type,pid,ready,unhealthy,restarts,failures,spawns,last_exit,last_error,uptime,next_restart_in,
backoffs,after,requires,command,log,limits,limit_backend,limit_notes,health{ok,detail,checks,ok_streak,fail_streak},cgroup,cgroup_usage.

### `lib/nycgroup.ny` - cgroup v2
`status()` (mounted/version/controllers/base/writable/available/reason), `available()`, `Hierarchy(root=None, base=None, fake=False)`
(`create("a/b")` enables controllers down the path, `prepare_base(move_self=)`, `check()`), `Group` (set/get cpu.max incl. percent,
memory.max/high, pids.max, io.max; cpu_stat/memory_current/memory_stat/memory_events/pids_current/usage; procs/add_pid/populated;
kill (cgroup.kill or SIGKILL), remove (recursive, retries)), pure parsers, `make_fake_tree(dir)` (a tree of files that behaves like
the kernel's protocol - used by the tests). Finds the cgroup2 mount from mountinfo (hybrid layouts too). `available()` means "can make
groups AND a limit controller is delegated" - False in this sandbox: cgroup2 is mounted and `mkdir` works, but no cpu/memory/pids/io
controller is delegated (they sit in the v1 hierarchies, which are not driven). Every failure is a `CgroupError` naming the file.

### `psutil.Process.ionice()` (lib/psutil.ny, only that part + the constants)
Real ioprio_get/ioprio_set through ctypes `syscall` (x86_64, i386, aarch64, arm, riscv64 numbers), psutil 7.2's exact semantics and
messages, NoSuchProcess/AccessDenied from errno; `IOPRIO_CLASS_*` are now `IOPriority` IntEnum members like psutil. `psutil_diff` still
99/99 + 44/44 names, 0 value groups differ; vm_audit134 99/99 on both engines; `api_diff --check` ok.

## Tests (all pass on BOTH engines, run from the repo root; POSIX only, they print a skip line on Windows)
`./build/nython-cli [--vm] examples/vm_audit140.ny` -> 101 passed (~27 s): config parsing/errors, start/stop/SIGKILL escalation, backoff
numbers (0.05,0.1,0.2,0.4), cap, jitter band + seeded reproducibility, stable reset, policies, dependency start/stop ORDER (trace file),
requires/after, oneshot gating, tcp/http/command health gating, hung check, unhealthy restart, group kills with grandchildren, TERM-proof
grandchild, leader killed from outside, log rotation, nice/ionice, and "no service process or live child left" via psutil.
`vm_audit141.ny` -> 86 passed (~25 s): the real CLI as subprocesses - detach, every ctl verb, protocol errors, state file, reload (ctl and
SIGHUP), refused second daemon, SIGTERM shutdown with nothing left, restart remembering a user stop, SIGKILL crash recovery, `ctl shutdown`,
subreaper, `run` exit codes/SIGTERM/SIGINT, TCP+token control, and examples/services (webstack up/healthy/restart/shutdown, jobs pipeline).
`vm_audit142.ny` -> 100 passed (~19 s): nycgroup parsers + fake tree + the KERNEL (real mkdir/move pid/rmdir in the writable cgroup2 here),
ionice round trips (BE 0-7, IDLE, RT as root) and errors, nyinit over the fake cgroup tree (wrapper puts the pid in `cgroup.procs` before exec,
limits files written, group removed), `cgroup = yes` refusal, governor holding a busy child to ~25% (measured), memory cap kill, background
`limit/limits/unlimit` (survives its caller, duration, follows target out, memory kill, refusals).
Not run by me: the full `tools/sweep.py` (only the checks above + `pyfront_libcheck`, `py_drop_var --check`, `ny_classcheck`, `cbp.py check`).

## Not done / honest gaps
* Kernel-ENFORCED cgroup limits (cpu.max throttling, memory.max OOM) were NOT exercised: this host delegates no controllers
  (`status()` says why). The file protocol and the placement trick are tested on the stand-in tree and the real mkdir/procs/rmdir
  on the kernel; cgroup v1 is detected but not driven.
* Windows: code paths exist (TCP control, os_kill job kill, no signals/limits) but nothing was run there (no Wine build here).
  `daemon` cannot detach there (use `run`); `limit` refuses.
* A service must stay in the foreground; a grandchild that `setsid`s escapes the group kill (it is only reaped by the subreaper).
* os_spawn's process table in the runtime is never trimmed (a few bytes per spawn) - a service restarting forever grows it.
* Idle daemon costs ~3% of a core (20 Hz tick, measured 2.6-3.7% with 3 services; `[supervisor] tick` is configurable, a longer one was not measured).
* Another agent adds a Windows backend to psutil.ny: my edits there are the IOPriority block, the ionice method and the `_ioprio_*`
  helpers just before `_libc()`; no other part touched.

## Hooks for others (I did not touch nysys.ny / nyx)
* nysys: `limit_process` could call `nyinit.limiter.start(pid, cpu=, memory=)` (non-blocking, persistent) and `unlimit` -> `limiter.stop`.
* nyx tools worth adding (risk class "system"): `service_start/stop/restart` -> `Supervisor.dispatch`-equivalent via `nyinit.Client(dir).call(...)`,
  `service_status/list/logs` (read), `limit_process` -> `limiter.start`. The `nyinit.Client` needs only the runtime dir.
