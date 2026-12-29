# Agent E (round 92): the AI integrated with, and in control of, the machine's resources

Branch `worktree-agent-a45c56a9441e91d22` (rebased onto 6510199 first: the worktree had been created on an older commit). Only Nython
files were touched: `lib/nysys.ny`, `lib/nyx/{tools,planner,__main__}.ny`, three tests, this file. No C++.

## What was built
**`nysys.Autopilot`** (lib/nysys.ny) - a closed MAPE-K loop (Kephart & Chess 2003): `step()` (foreground, testable), `start()/stop()`
(thread), `status()`, `undo_all()`. Inputs replaceable: `sampler`, `actuator`, `clock`, `log_path`.
- Signals: Schmitt triggers on machine CPU %, memory %, PSI cpu/memory (oomd's signal), optional per-process "runaway" CPU.
- Stabilisation (K8s HPA style): act after `up_samples`, undo after `release_samples`; escalation ladder renice -> limit_cpu (the PI
  Governor) -> stop -> terminate, each rung only after `patience` samples without relief; memory ladder stop -> terminate (oomd's
  biggest-RSS victim). `terminate` is not in the default `allow_actions`.
- **Original element**: relapse memory + exponential backoff of the *release* (an offender that returns restarts on the rung that worked,
  and the wait before the next release doubles, capped) - tested in vm_audit151.
- `Policy` (JSON in/out, unknown field = error): allow/deny actions and names, protected names/command lines/pids (init, systemd, sshd,
  IDE, nyx, nysys helpers, nyinit, this process and its ancestors), **dry_run default True**, cooldown per (action, pid), global rate limit.
- Every action first raises `sys.audit("nysys.autopilot.<action>", pid, name, dry_run)` (a lib/nyaudit policy can deny it; the ladder
  goes on). Everything is undone on `stop()`/`close()`/exit (nice restored, SIGCONT, limits released). JSON-lines decision log: signal,
  decision (rule + evidence: metric values and the process row), skipped (with reason, once), undo, sample.
- Governor fixes: no SIGSTOP-after-release race (a slice in flight is cancelled and awaited); Windows-safe signal table (stop/cont
  through psutil `suspend()/resume()`, `getattr(signal, ...)`), so `import nysys` works where there is no SIGSTOP (checked: imports and the
  pure parts run under Wine with the Windows build).
- **Background jobs** (`spawn_job/list_jobs/stop_job/job_log`): detached helpers (fork+setsid+exec; `subprocess.Popen(start_new_session=)`
  is silently ignored by the engine - see gaps) that outlive nyx: kinds `limit`, `watch`, `autopilot`. State in `$NYSYS_HOME` (default
  `~/.nython/nysys`): `jobs/*.json|log`, `events.jsonl`, `autopilot.jsonl`. A helper killed with SIGKILL is detected on the next listing and its
  target is continued ("orphaned"). `python -m nysys job|jobs|stop|log|snapshot|advise|changed|disk|autopilot`.
- `what_changed(minutes)`, `record_event`, `listening_ports()`, `power_report()`, `watch_threshold()`, `metric_value()`.
- **free_disk**: `disk_candidates()` (pycache, build dirs, nyx index/journal, logs, ~/.cache, trash, old tmp; never through symlinks or
  mounts; sizes, regenerable/review) and `free_disk()` (deletes only after the exact typed phrase `DELETE n ITEMS`, re-classifies every
  path at deletion time, refuses links and look-alikes).

**nyx**: new tools `autopilot_start/stop/status/policy`, `jobs`, `stop_job`, `watch_alert` (foreground or background), `what_changed`,
`disk_candidates`, `free_disk` (gate + typed phrase; small text files are journaled so `nyx --undo` restores them, folders cannot be),
`save_power`, `kill_hog`, `listening_ports` (with process names; `port=`), `largest_files`, `unused`, `append_file`, `delete_lines`,
`git_branch`, `service`; `limit_process` gained `background`, `by` and `name`. **"The biggest hog" / "firefox" are guesses**: `kill_hog` and
limiting by `by`/`name` name the process and require a typed `y` in *every* mode except plan (a first draft killed in `yes` mode - caught
before running). ~80 new phrasings (see vm_audit153 and `nyx` `/help`).
Real bugs found by the QA and fixed: `--policy` crashed (`nyaudit.load_policy` does not exist); `replace_in_files` and `search` on a
single file always found nothing (`fs_search` walks folders only); `fix X` reported success when the file still did not parse; `fix` could
insert a `_` placeholder silently (now says so); "what is wrong with X" resolved to an unrelated function; "check disk space" ran a
syntax check; `time_iso` was fed milliseconds.

## Tests (all pass on both engines)
- `examples/vm_audit151.ny` 96 checks - Autopilot on a fake machine/clock/actuator (~15 s).
- `examples/vm_audit152.ny` 45 checks - real busy children: renice -> governor limit (measured ~20-30 %) -> SIGSTOP -> restored; real SIGTERM
  rung; stop() undo; dry run; Refused on protected pids; detached helper in its own session limiting a child and stopped on request;
  killed helper -> target continued; watch helper alert; autopilot helper (~27 s). The sampler sees only the test's child.
- `examples/vm_audit153.ny` 105 checks - nyx on a scratch git project: results verified (renames keep strings, programs still run, generated
  tests run, unrepairable file untouched, parse guard, modes plan/ask/auto/yes, undo from another process, audit-policy denial, commit,
  jobs, autopilot directives, ports, alerts, typed-confirmation disk clean-up with symlink/look-alike refusals) (~35 s).
- Updated vm_audit135 (`show listening ports` is now the `listening_ports` tool). 132/135 pass. pyfront_libcheck, py_drop_var, ny_classcheck clean.
  vm_audit135's "a 100% limit leaves a busy process alone" is load-sensitive (needs >=70 % of a core; fails at load > 6).

## What the lead must wire / decide
- `nyinit` (agent A): `nyx` tool `service` and the planner phrases ("list services", "restart service X") call, if `import nyinit` works,
  `nyinit.client()|connect()|default_supervisor()|Supervisor.connect()` then `.list()/status(name)/start(name)/stop(name)/restart(name)`.
  Adapt `_nyinit_client()` / `t_service` in lib/nyx/tools.ny to Supervisor's real API; untested (nyinit had no `__init__` yet).
- `nycgroup` (A): not used; a cgroup rung (memory.high/cpu.max) between limit_cpu and stop would be the natural next ladder step.
- B's Windows psutil / `_nywinproc`: nysys needs only `Process.suspend()/resume()/nice()/terminate()`; `spawn_job` has a Windows branch
  (Popen with DETACHED_PROCESS|CREATE_NEW_PROCESS_GROUP) and `_job_main` uses SIGTERM (Windows: stop_job falls back to the kill after `wait`). Untested on Windows.
- Add `nysys`/`nyx` to the lead's sweep: the three new tests.

## Not done / honest gaps
- Engine: `subprocess.Popen(start_new_session=True)` is ignored (child stays in the parent's session) - C++ owner; worked around with fork/setsid/exec.
- renice back to a lower value needs privilege on Linux (RLIMIT_NICE): unprivileged, the undo of a renice is logged as failed.
- No cgroup/ionice/GPU actuation; autopilot's `free_disk`/`save_power` advice is not auto-acted (by design: only suggested; nyx executes with confirmation).
- A SIGKILLed autopilot/limit helper can leave a target stopped until the next `list_jobs()` (nothing runs in between).
- Not parsed (fall back to a question to the index, listed in vm_audit153): "make the code faster", "convert X to python", "move F to file", "add type
  hints", "remove unused imports", "extract a function", "split a file", "update the readme", "install X", "push to origin" (outward-facing: deliberately
  absent), "kill all python processes" and "restart the machine" (deliberately absent), "limit memory of process N to X" (use "cap the memory of process N at X mb"),
  `def f(x:` is not repairable by the least-cost repair engine (reported as needing a human).
- The Claude backend was not exercised (no key); it sees the new tools through the shared registry.
