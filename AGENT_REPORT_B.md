# Agent B, round 92: the OS layer on Windows (psutil's Windows backend)

## What was built
- `lib/_pswindows.ny` - psutil's Windows backend over ctypes (kernel32, ntdll, psapi, iphlpapi, advapi32, wtsapi32,
  powrprof, shell32). `psutil.ny` ends with `if WINDOWS: import _pswindows; _pswindows.install(sys.modules[__name__])`,
  which replaces the Linux-only functions, the result namedtuples (psutil's Windows shapes: `scputimes(user, system, idle,
  interrupt, dpc)`, `svmem(total, available, percent, used, free)`, 12-field `pmem`, `pcputimes`, `pio` with
  `other_count/other_bytes`...) and Process' methods. Only that hook was added to psutil.ny (agent A's `ionice` untouched).
- `lib/_nywinproc.ny` - no psutil dependency: `suspend(pid)` / `resume(pid)` (NtSuspendProcess/NtResumeProcess),
  `terminate(pid, code=15)`, `get_priority` / `set_priority` (priority classes), `nice_to_class(nice)`.
  Raises PermissionError / ProcessLookupError like os.kill.
- `lib/socket.ny`: 60 Winsock constants Windows' socket module has and the native table lacked (AI_*, EAI_*, NI_*,
  IPPROTO_*, IP_TOS, SO_RCVTIMEO ...; values come from the MinGW-w64 headers by a C program run under Wine).
  api_diff socket coverage on Windows 99 -> 159 names (the rest are Linux-only: CAN/TIPC/NETLINK...).

## Covered (all run under Wine, numbers checked against facts the test knows)
system: cpu_count (logical + physical via GetLogicalProcessorInformationEx), cpu_times/percpu/cpu_percent/cpu_times_percent
(SystemProcessorPerformanceInformation, kernel time split into system/interrupt/dpc), cpu_freq, getloadavg (EWMA of
runnable threads), virtual_memory (total matches the host's MemTotal within 1%), swap_memory (page files), disk_usage,
disk_partitions, net_io_counters (GetIfTable2), net_if_addrs/net_if_stats (GetAdaptersAddresses), net_connections tcp/udp
v4/v6 (GetExtendedTcp/UdpTable), boot_time, users (WTS), sensors_battery, pids/pid_exists/process_iter/wait_procs.
Process: name, exe, cmdline (NtQueryInformationProcess class 60, PEB fallback; split by shell32's CommandLineToArgvW),
create_time, ppid/parent(s)/children(recursive), status (stopped when every thread is suspended), username, cwd, environ
(PEB of an x64 process), nice (priority classes; psutil.*_PRIORITY_CLASS constants), cpu_times/cpu_percent, cpu_affinity
(get/set), memory_info/memory_full_info(uss)/memory_percent, num_threads/threads, num_handles, num_ctx_switches,
io_counters, net_connections, suspend/resume, terminate/kill (exit status 15), send_signal (SIGTERM, CTRL_C/BREAK),
wait (the real exit code, also for non-children), is_running, as_dict, oneshot, Popen.
Not covered -> NotImplementedError with a message (never made-up data): disk_io_counters, cpu_stats,
sensors_temperatures/fans, Process.open_files/memory_maps, environ/cwd of a 32-bit (WOW64) process; uids/gids/terminal/
num_fds/rlimit/cpu_num (POSIX concepts, psutil lacks them on Windows too).

## Wine-only limitations (real Windows reports these; the code reads them, the Wine numbers are what Wine models)
- Wine reports no thread states: `status()` therefore probes with SuspendThread/ResumeThread when no thread of the process
  reports a state (never on our own pid); getloadavg falls back to busy-CPU x ncpu; io_counters/num_page_faults/pools/private
  are 0; `QueryWorkingSet` is a stub so `memory_full_info` raises NotImplementedError there (uss path is written from the
  docs, untested on real Windows); SystemPageFileInformation is missing so swap_memory estimates from the commit charge
  (0/0 when that gives < 1 MiB); GetExtendedTcpTable has no owner pid (0) so per-pid connections are empty under Wine
  (`_pswindows.IS_WINE` lets tests skip that); Wine has no pid 0 entry (Process(0) is special-cased).
- UNTESTED on real Windows: everything. Struct layouts (SYSTEM_PROCESS_INFORMATION, MIB_IF_ROW2, IP_ADAPTER_ADDRESSES, PEB
  offsets for x64) follow the documented layouts and gave sane values under Wine (pids, ppids, names, cmdlines, create times,
  RAM) - but a Wine pass is not a Windows pass.

## Tests
- `examples/vm_audit143.ny` (167 checks, Windows/Wine only; skips elsewhere): real children (`cmd /c ping`, nython `-c`),
  names/ppid/cmdline/exe/create_time, tree, suspend->stopped->resume, priority + affinity round trips, terminate/kill ->
  exit status 15 agreed by subprocess, natural exit code 7, cwd/environ of a child, busy-vs-idle cpu_percent, command-line
  splitting vs the real CommandLineToArgvW, memory growth with a touched 60 MiB allocation, sockets, `_nywinproc`.
- `examples/vm_audit144.ny` (98 checks, every platform; 97 of them also pass under python3 with the real psutil - the one
  that differs was loosened): the same API on Linux and Windows with real children and sockets.
- Results: Wine: vm_audit143 167/0 on both engines (6 consecutive runs), vm_audit144 98/0 on both engines.
  Linux: vm_audit144 97/0 on both engines, vm_audit143 skips, vm_audit134 99/0.
  Under Wine also pass: vm_audit45, 46, 48, 50, 66, 68, 71, 76, 77, 97, 109, 118, 125, 139 (the OS-layer suites).
  Lib checks: pyfront_libcheck 629 files OK, py_drop_var --check, ny_classcheck, cbp check OK.
- Run: `export DISPLAY=:99; build-win/nywin examples/vm_audit143.ny` (wrapper `build-win/nywin` of this worktree; lib is found
  at `build-win/../lib`). Tests kill the whole process tree they start (cmd.exe leaves ping.exe behind inside Wine's server).

## Hook for agent E (nysys.ny, not edited)
- `Governor._signal(procs, signal.SIGSTOP/SIGCONT)` -> on Windows call `q.suspend()` / `q.resume()` (psutil's, now NtSuspendProcess)
  or `_nywinproc.suspend(pid)/resume(pid)`; `signal.SIGSTOP/SIGCONT` do not exist there.
- `p.nice(int(nice))` (nysys.py ~line 357): on Windows nice() reads/writes a priority class (0x20 normal...); map with
  `_nywinproc.nice_to_class(nice)` and compare with `psutil.NORMAL_PRIORITY_CLASS`.
- `import nysys` and `nysys.snapshot()` already work under Wine with this backend.

## Found, not fixed
- lib/psutil.ny `Error.__str__` prints "psutil.NoSuchProcess process no longer exists" (real psutil 7.2.2:
  "process no longer exists (pid=N)"). Linux-side, left alone.
- vm_audit134 still skips on Windows (could now run in part); the terminal pty shell (`lib/ide_pty.ny`) stays POSIX-only
  (ConPTY would be the Windows route - not started).
- psutil.ny's `ionice` on Windows (IoPriority via NtSetInformationProcess) is agent A's.
- Windows api_diff residue (lib-level): pathlib's errno constants (EBADF ELOOP ENOENT ENOTDIR), shutil `nt`.
- A POSIX psutil `wait()` reaps a child, so the Popen object then has no status (same as real psutil); on Windows both agree.
