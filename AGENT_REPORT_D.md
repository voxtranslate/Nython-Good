# AGENT_REPORT_D - round 92: the language and its OS layer in real life

Branch `worktree-agent-ae6d97986e609b593` (worktree reset to 6510199 first: it had been created at an old commit).
No C++ edited. Everything below was run with `./build/nython-cli` (copied from the lead's build) on both engines.

## What was built
* `examples/apps/` - 14 realistic programs (80-250 lines each) + `expected/` outputs: `http_api`, `async_chat`, `ws_broadcast`,
  `sqlite_inventory`, `log_analyzer`, `file_organizer`, `cli_tool`, `mapreduce`, `prodcons`, `nytorch_train`, `adventure`,
  `plugins_app`, `config_pipeline`, and the unittest suite `calc_lib.py` + `test_calc.py`. Twelve are Python-language and print
  byte-for-byte what CPython 3.12 prints (verified live by the runner when a host python3 exists); `ws_broadcast` and
  `nytorch_train` are Nython-only (their outputs are identical on both engines).
* `examples/vm_audit148.ny` (112 checks, ~35 s) runs every app as a child process on both engines: exit 0, ends with OK, equals
  the recorded output, interpreter == VM, == host python3. `examples/vm_audit149.ny` (61): what the apps found (below) + nyx
  on a scratch project. `examples/vm_audit150.ny` (18, ~8 s): soak - 40 concurrent HTTP clients, 150 asyncio connections,
  20,000-item queue through 8 threads, 20k-row sqlite, 60 child processes, no fd/thread/zombie/memory leak.
* `tools/ide_realsession.py` - a realistic headless IDE session (open, type a function, save, Ctrl+F5 the unittest suite and read
  `OK (skipped=1, expected failures=1)`, syntax error -> Problems -> Ctrl+Z, `nyx` run-the-tests / who-calls / write-tests from the
  terminal, run two apps from the editor): 18 checks pass.

## Results (app -> engines passing -> bugs found / fixed / open)
| app | interp | vm | CPython-identical | found -> fixed |
|---|---|---|---|---|
| 1 http_api (ThreadingMixIn server, 8 clients, keep-alive, urllib errors) | ok | ok | yes | none |
| 2 async_chat (start_server, 3 clients, broadcast) | ok | ok | yes | asyncio polls I/O far less often than CPython (open, C++, below) |
| 3 ws_broadcast (websocket_asyncio, 200 KB frame, ping, close code) | ok | ok | n/a | none |
| 4 sqlite_inventory (migrations, txns, CSV, window fn, UDF) | ok | ok | yes | none |
| 5 log_analyzer (50k lines, re, Counter, datetime, csv) | ok | ok | yes | correct but 45x slower than CPython (perf list) |
| 6 file_organizer (pathlib/shutil/hashlib/zip/tar) | ok | ok | yes | none |
| 7 cli_tool (argparse subcommands, pipelines, SIGTERM/SIGINT/SIGUSR1/SIGKILL) | ok | ok | yes | none |
| 8 mapreduce (Pool, Process, Queue, Pipe, shared Value/Array, futures) | ok | ok | yes | none |
| 9 prodcons (Queue, Condition, Barrier, Semaphore, RLock, local) | ok | ok | yes | none |
| 10 nytorch_train (MLP 100% test acc, CNN, save/load, curves identical) | ok | ok | n/a | none |
| 11 adventure (dataclass, Enum/Flag, match, Protocol, singledispatch) | ok | ok | yes | none |
| 12 plugins_app (importlib, relative imports, reload, entry points) | ok | ok | yes | **fixed**: `pkgutil.iter_modules/walk_packages` found nothing in a package of .py files (`importlib.machinery.SOURCE_SUFFIXES` lacked ".py") |
| 13 config_pipeline (tomllib/configparser/json/argparse/logging rotation) | ok | ok | yes | **fixed**: no `logging.handlers`/`logging.config` (see below) |
| 14 unittest suite via `nython -m unittest` | ok | ok | yes | **fixed**: no `unittest.mock`/`unittest.util`; `assertRaisesRegex("expected )")` used the legacy regex builtin (a bad pattern was a literal, not re.error) |

## Library fixes (all in lib/, all run on both engines; regression sets vm_audit75/76/77/83/87/89/94/96/99/105/107/110/116/117/127/131/132 re-run green)
* `lib/logging.ny` -> `lib/logging/__init__.ny` (git mv) + `handlers.ny` (CPython 3.12's, unchanged: Rotating/TimedRotating/Watched/Queue/
  QueueListener/Memory/Socket/Datagram/SysLog/HTTP/SMTP/NTEventLog...) + `config.ny` (dictConfig, fileConfig; one line patched,
  `eval("{}")` workaround). Verified: QueueHandler, MemoryHandler, rotation, TCP SocketHandler against a receiver, UDP SysLogHandler,
  WatchedFileHandler, dictConfig, fileConfig.
* `lib/unittest.ny` -> `lib/unittest/__init__.ny` + `__main__.ny` (`-m unittest` still works) + `util.ny` + `mock.ny` (CPython's; two
  patches: `_Call.__getattribute__` used `tuple.__dict__`/`tuple.__getattribute__`, `_io` -> `io`). Mock/MagicMock/patch/patch.object/
  patch.dict/autospec/PropertyMock/mock_open(direct use)/call/ANY verified. unittest's regex matching now uses `re`.
* `importlib.machinery.SOURCE_SUFFIXES = [".ny", ".py"]` (pkgutil, inspect.getmodulename, walk_packages).
* `lib/builtins.ny`: `import builtins` as a program's FIRST import gave a module of 4 names (`builtins.len` AttributeError) - it now
  binds the names in the module's own namespace too.
* `lib/io.ny` `StringIO.readline` was quadratic (40,000 lines: 11.5 s -> 0.6 s) so was `csv.reader(StringIO)` (20k rows 4.3 s -> 0.6 s).
* `lib/nyxai/testgen.ny` (nyx "write tests for f"): parameter types are probed per combination (a `str` parameter next to another
  unknown no longer gets `int`), a None default stays None, and a module's own exception classes are bound in the generated test
  (before: `assertRaises(CalcError)` NameError). nyx checked on a scratch project: explain, review (finds Parser.atom complexity 14 at the right
  line), call hierarchy, rename (scope-aware, both files, `HistoryTests` untouched), generate tests (13->7 sensible tests, pass under CPython too),
  run the tests (reports `FAIL test_calc.py ... line 30, in test_table ... 2 != 3`).

## C++-level bugs found (NOT fixed - for agent C / lead). Each: program, expected, actual (interpreter and --vm agree unless said)
1. **`eval("{}")` (and `compile("{}", "<s>", "eval")`) is a SyntaxError.** `print(eval("{}"))` -> expected `{}`; actual SyntaxError: invalid syntax.
   (`eval("{'a': 1}")`, `eval("{1}")`, `eval(" {}")` work; `"{}  "` with trailing spaces also fails.) Breaks `logging.config.fileConfig` (worked around in lib).
2. **`tuple.__dict__` -> AttributeError "'builtin_function_or_method' object has no attribute '__dict__'"** (same for list/dict/str...), and
   **`tuple.__getattribute__(self, name)` / `list.__getattribute__` do not see a builtin subclass instance's own fields**:
   `class T(tuple):\n def __init__(s, v=(), n=None): s._n = n\n def __getattribute__(s, a): return tuple.__getattribute__(s, a)\n def __getattr__(s, a): return "G"`
   then `T((1,), "x")._n` -> expected `x`, actual `G`. (`object.__getattribute__(self, a)` works for fields but not for the base's methods: `object.__getattribute__(b, "__len__")` fails for list/dict/str subclasses.)
3. **Patching builtins has no effect** (documented in lib/builtins.ny): `import builtins; builtins.open = fake; open("x")` still calls the real open;
   `mock.patch("builtins.input"/"builtins.open"/"builtins.print")` - the most common idiom in test suites - does nothing. Suggest one "builtins overridden" flag
   consulted when a name falls through to the builtin table.
4. **asyncio I/O fairness**: `await asyncio.sleep(0)` in a loop lets the server see a client's data only after ~25 iterations (CPython: 3, /tmp repro in report text:
   start_server handler reading a line; client writes; count `sleep(0)` iterations until the handler ran). Orders of "who closes first" differ from CPython at that granularity
   (examples/apps/async_chat.ny was written to be insensitive to it).
5. **Traceback line of a one-line `def`**: `class T(unittest.TestCase):\n    def test_b(self): self.assertEqual(1, 2)` under `-m unittest`:
   the frame prints `File "test_e.py", line 1743` (a line of lib/unittest) instead of line 3.
6. **String indexing is O(length) per call** (character index -> byte offset): `s.find("\n", pos)` / `s[a:b]` / `self.text.find(...)` on a 400 KB ASCII string
   cost ~50 us each, so any scanner over a big string is quadratic (found via StringIO; fixed there only). Suggest an ASCII flag / last-index cache in NyStr.
7. `object.__getattribute__(listsubclass_instance, "__len__")` -> missing (see 2).

## Performance observations (> 10x slower than CPython 3.12, realistic workloads; interpreter / vm, seconds; CPython in brackets)
* `datetime`: `datetime(2024,3,9,1,2,3)` 14-20 us (0.1), `+timedelta` 33-46 us (0.4), `strftime` 130-150 us (1.6), `strptime("%d/%b/%Y:%H:%M:%S %z")` 230-330 us (7.7).
  `examples/apps/log_analyzer.ny` with 50,000 lines: 34 s interp / 26 s VM (CPython 0.76 s); generation 12 s/10.7 s, parse 23 s/16 s. A native strftime/strptime/datetime core is the fix.
* `re`: every `match/search/sub/findall/group` costs 10-13 us (0.5): ~3 us is the native `_re_exec` call, the rest is the Python-level Match object; `m.group(1)` 2-4 us (0.1).
* file iteration: `for line in f` / `readlines()` ~7-12 us per line (0.1), `f.write` per call ~10 us (0.24): 100k lines write+read 1.6-2 s (CPython 0.02).
* `random.random()` 5 us (0.04), `random.randint` 10 us; 100k randint 1.07 s (0.047).
* `csv.writer.writerow` 55 us/row (1.4); `csv.reader` was 214 us/row (now 30 us after the StringIO fix; 0.6).
* sqlite3: 50,000 `executemany` inserts + a query 2.55 s / 2.95 s (0.05) - 50x.
* `sorted(200k ints)` 0.20/0.14 (0.006), `Counter(200k words)` 0.22/0.13 (0.010), json.loads 20k records 0.14/0.17 (0.019), json.dumps VM 0.17 (interp 0.029, py 0.018).
* VM is 2.7x slower than the interpreter on `sum(i*j for i in range(1200) for j in range(1200))` (1.29 s vs 0.47 s) - generator expression in the VM.
* A native builtin call costs ~3 us on the interpreter / 4-8 us on the VM (`_re_exec("a",0,"a",0,None,1)`, `os.getpid()` 3.6 us VM).
Fine (<= 10x): http/asyncio/threads/processes/zlib/hashlib/base64/recursion/object creation/string formatting.

## Not done
* Not run: the full `tools/sweep.py` (only the audits touching the changed libs), Windows/Wine.
* `tools/api_baseline.json` not rewritten (api_diff --check passes; the new names could be baselined with `--write-baseline`).
* mock: `patch("builtins.X")` unusable (C++ item 3); `mock_open` works when used directly.
* nyx test generation cannot call methods of a class whose constructor needs arguments ("no tests for Parser.expr: the function could not be run").
* Example assets: `examples/apps/*.ny` are the apps; run each with `nython-cli [--vm] examples/apps/<name>.ny`; the unittest app with
  `cd examples/apps && nython-cli [--vm] -m unittest test_calc`.
