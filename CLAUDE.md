# CLAUDE.md — Nython Project Context

> **Resuming work in a new session? Read `HANDOFF.md` first.**
> This file describes the project as designed. `HANDOFF.md` describes it as it
> currently *is* — build instructions for the headless environment, the traps
> that have cost real time (two IDE files, dead code that looks live), the
> outstanding work in priority order, and how to verify a change.

## What is Nython

Nython is a Python-like interpreted language implemented in C++20, with its own lexer, parser, bytecode compiler, and virtual machine. Version **v0.2.1**.

## Repository Layout

```
nython/
├── src/                      ← C++ source files
│   ├── main.cpp              ← entry point, REPL, IDE launcher
│   ├── builtins/             ← 12 builtin dispatch modules
│   │   ├── core.cpp          ← print, len, str, int, type, range, ...
│   │   ├── math.cpp          ← abs, sqrt, sin, cos, pow, ...
│   │   ├── string.cpp        ← string_split, string_find, string_lower, ...
│   │   ├── io.cpp            ← file I/O, read_file, write_file, ...
│   │   ├── os.cpp            ← os_listdir, os_mkdir, os_exec, ...
│   │   ├── data.cpp          ← json_encode, json_decode, ...
│   │   ├── tensor.cpp        ← tensor ops for nytorch
│   │   ├── network.cpp       ← http_get, http_post, sockets
│   │   ├── audio.cpp         ← audio builtins (stubs)
│   │   ├── threading.cpp     ← thread_create, thread_sleep, mutex_*
│   │   ├── lang.cpp          ← lang_define_token, lang_eval, ...
│   │   ├── text.cpp          ← editor text services: symbols, syntax check,
│   │   │                        Myers diff, workspace search, folding, format,
│   │   │                        completion index (keeps the IDE's hot paths native)
│   │   └── gui.cpp           ← SDL3 GUI backend (38 gui_* functions)
│   └── ...                   ← Lexer, Parser, Value, GarbageCollector, etc.
├── include/                  ← C++ headers
│   ├── NythonExecutor.hpp    ← main executor, callBuiltin dispatch chain
│   ├── VirtualMachine.hpp    ← bytecode VM (~3800+ lines)
│   ├── Value.hpp             ← Value type system
│   ├── builtins/             ← 12 dispatch headers (gui.hpp, core.hpp, ...)
│   └── ...
├── lib/                      ← Nython standard libraries
│   ├── gui.ny                ← GUI widget library (150+ classes)
│   │                            NOTE: nython_ide.ny does NOT import this
│   ├── nyimgui.ny            ← immediate-mode core (after Dear ImGui)
│   ├── gui_motion.ny         ← easing curves, Flex layout solver, fuzzy match
│   ├── gui_piecetable.ny     ← piece-table buffer, operation-based undo
│   ├── icons.ny              ← 460 Codicon name → codepoint (class Icons_Codicon)
│   ├── ide_commands.ny       ← :cmd / >expr / @agent command line
│   ├── ide_toolchain.ny      ← real compile/run bridge for the IDE
│   ├── ide_selection.ny      ← multi-cursor selection model
│   ├── ide_inspector.ny      ← universal value inspector
│   ├── stdlib.ny             ← standard library
│   ├── argparse.ny, collections.ny, asyncio/, socket.ny, ssl.ny,
│   │   select.ny, selectors.ny, signal.ny, websocket.ny, threading.ny,
│   │   socketserver.ny, hashlib.ny, hmac.ny, base64.ny, secrets.ny
│   │                         ← Python's modules (round 77; `# nython: module`
│   │                            files run in a scope of their own)
│   ├── http/, urllib/        ← packages: http.client/server/cookiejar,
│   │                            urllib.request/parse/error
│   ├── nytorch.ny            ← ML framework entry point
│   ├── nytorch/              ← 17 nytorch sub-modules
│   └── ...                   ← network.ny, thread.ny, os.ny, etc.
├── nython_ide.ny             ← THE SHIPPED IDE ← --ide loads this. One class,
│                                NythonIDE, split across a chain of files:
├── ide_core.ny               ←   documents, command registry, _exec dispatcher
├── ide_ops.ny                ←   jobs, find, Quick Input, run, settings, watcher
├── ide_paint.ny              ←   theme + every painter (allocation-free)
├── ide_views.ny              ←   Explorer/Search/SCM/Debug/Extensions/Outline/AI
├── ide_tools.ny              ←   Code::Blocks side: build targets, bookmarks,
│                                folding, snippets, keymaps, wizard, tools
├── ide_live.ny               ←   live debugging + the PROFILE panel (round 81)
├── ide_agent.ny              ←   the programming agent: @ask/@explain/... + AGENT view (round 82),
│                                its chat, call hierarchy, Quick Fix, Explain Problem (round 90)
├── ide_cb.ny                 ←   Code::Blocks' features: call tips, occurrences, macros,
│                                line commands, Export HTML, Compare files (round 90)
├── lib/nyx/                  ← nyx: the directive agent (`nython -m nyx "..."`): planner,
│                                tools, gate + journal + undo, optional Claude backend (round 91)
├── lib/ide_pty.ny            ← the terminal's interactive shell on a pty (round 91)
├── ide_editor.ny             ← EditorBuffer, SyntaxHighlighter
├── ide_icons.ny              ← icon set: Codicon glyphs, vector fallback
├── ide_project.ny            ← workspace / project model
├── ide_workshop.ny           ← language workshop panel
├── lib/ide_workbench.ny      ← CommandRegistry, HitMap, QuickInput, LineEdit, ...
├── lib/ide_scm.ny            ← GitRepo + LineDiff (Myers) for Source Control
├── lib/ide_debugger.ny       ← record-and-replay debugger over `--trace`
├── lib/ide_debugserver.ny    ← live debug server (`nython --debug-port N`, DAP)
├── lib/ide_debugclient.ny    ← the IDE's side of it
├── lib/ide_profile.ny        ← cProfile dump → table, callers, flame graph
├── lib/aiagent.ny            ← NyxAI / NyxAgent: the offline programming agent (round 82)
├── lib/nyxai/                ← its parts: facts, index (BM25F), rules, review, testgen, docgen
├── tools/                    ← ide_driver.py / ide_e2e.py (drive the real IDE
│                                headlessly), ide_lint.py, ide_memprobe.py,
│                                nyshot.py (frame capture → PNG), sweep.py
├── assets/fonts/codicon.ttf  ← VS Code icon font (CC BY 4.0, licence beside it)
├── examples/nython_ide.ny    ← a v3 DEMO, not shipped — see IDE_FILES.md
├── examples/                 ← 356 example scripts
├── examples/gui_tests/       ← test_13 … test_27, GUI/IDE/language regressions
├── tests/                    ← test suites
├── thirdparty/sdl3-stub/     ← headless SDL3/SDL3_ttf/SDL3_image stand-in;
│                                Makefile uses it automatically when no real
│                                SDL3 is found (see "Development environment")
├── HANDOFF.md                ← START HERE when resuming
├── FIXES_v0.2.1.md           ← round-by-round log: every bug and why
├── GC_NOTES.md               ← memory management: refcounting + cycle collector (round 75)
├── MEMORY_NOTES.md           ← writing Nython the runtime can afford
├── IDE_FILES.md              ← which IDE file is real (this has bitten before)
├── nython.cbp                ← Code::Blocks project (SDL3 pre-configured)
├── Makefile                  ← Linux build (real SDL3 or the headless stub)
├── SDL3_SETUP.md             ← Step-by-step SDL3 setup guide
└── CLAUDE.md                 ← this file
```

## Build System

### Linux (Makefile)
```bash
make cli        # Build CLI binary (SDL3 required)
make            # Build IDE binary (SDL3 required)
./build/nython-cli --ide   # Launch IDE
```

Real SDL3 is used when found (`sdl3-config`/`pkg-config`, or the usual header
paths); otherwise the Makefile falls back automatically to the headless stub
under `thirdparty/sdl3-stub/` (see "Development environment" below) — no
manual step needed either way. Install real SDL3 with:
```bash
apt install libsdl3-dev libsdl3-ttf-dev libsdl3-image-dev
```
Force one or the other with `NYTHON_SDL_STUB=1` (stub) / `=0` (real, fails
loudly if not found) if auto-detection picks the wrong one.

### Windows (Code::Blocks)
- `.cbp` is pre-configured with SDL3 include/lib paths to `C:\SDL3\`
- Link libraries: `ws2_32`, `SDL3`, `SDL3_ttf`, `SDL3_image`
- Copy `SDL3.dll`, `SDL3_ttf.dll`, `SDL3_image.dll` next to `nython.exe`
- See `SDL3_SETUP.md` for detailed instructions
- The `.cbp` lists its units: **a new `src/**.cpp` must be added to it** (seven
  were missing after round 74 and the Windows build could not link).
- Command strings (`os_exec`, `os_run("...")`, `os_spawn("...")`, the IDE's git,
  build and tool commands) run through a POSIX `sh` when one is found - Git for
  Windows' (Source Control needs git anyway), MSYS2's, or `NY_SH` - else
  through `cmd.exe`. `os_shell()` says which.
- Tested from Linux without Windows: `tools/cross_windows.sh deps && tools/cross_windows.sh build`
  cross-compiles with MinGW against SDL3 built for Windows; `build-win/nywin`
  runs it under Wine and `python3 tools/sweep.py --bin build-win/nywin` sweeps it.
  The build takes its units, flags and libraries from `nython.cbp` itself
  (`tools/cbp.py`), so it builds exactly what Code::Blocks builds.
  `ARCH=i686` builds and runs the **32-bit** edition (w64devkit i686, 32-bit
  MSYS2) into `build-win32/`.
- **`python3 tools/cbp.py check`** (every sweep runs it) fails when a
  `src/**.cpp` is not a `<Unit>` of `nython.cbp` - a unit missing there links
  on Linux and fails only in Code::Blocks (it happened twice).
- `long` is 32 bits on Windows: never cast a Nython integer through `long`
  (use `int64_t`/`long long`, `intValue()`, `bigint_to_i64()`).
- 32-bit builds: `size_t` is 32 bits (never `>> 32` a `size_t`; keep hashes
  `uint64_t`) and there is no `unsigned __int128`.
- Write `"??="` in C++ string literals as `"?\?="` (a trigraph otherwise:
  a warning on every file that includes the line).
- Never use `__builtin_frame_address` in code that can be inlined into the
  engines (use `nycoro::stack_position()`). On Windows x64 it gives a large
  function a frame pointer whose XMM-save unwind info GCC records wrongly,
  so exceptions corrupt XMM registers or crash; `tools/pe_unwind_check.py`
  (run by the 64-bit cross build) rejects any such function.
- The project targets Vista (`_WIN32_WINNT=0x0600`): a newer Win32 API must be
  looked up with `GetProcAddress` (see `stack_limits` in `src/NyCoro.cpp`).
- It links with an 8 MB main stack (`-Wl,--stack,8388608`), as Linux gives;
  the PE default of 2 MB made deep recursion and nested generators stop early.

### Development environment (no SDL3 available)

Most dev/CI containers have no SDL3 and can't install it. The headless stub
committed at `thirdparty/sdl3-stub/` provides the SDL/SDL_ttf/SDL_image
surface `src/builtins/gui.cpp` actually calls, so everything builds and every
GUI/IDE test runs without a display — the Makefile picks it automatically.

```bash
rm -rf build && make cli && make        # ~2-3 minutes total
cp build/nython-cli ./ny_test
NY_STUB_AUTOQUIT=120 ./build/nython --ide    # IDE runs and exits cleanly
```

`NY_STUB_AUTOQUIT=<n>` makes the stub deliver one quit event after *n* empty
polls so event loops terminate; `NY_STUB_DPI_SCALE=<f>` fakes a HiDPI display,
following macOS/Wayland's model (`NY_STUB_DPI_MODE=points`, the default) or
Windows/X11's (`=pixels`). Full detail in `HANDOFF.md`.

### Real SDL3 in a container (round 75)

The stub is not the only option: `tools/build_sdl3.sh` builds the real SDL3,
SDL3_ttf (with HarfBuzz, as releases are) and SDL3_image into `/opt/sdl3`, and
the IDE then runs on a real X server, Xvfb, or SDL's offscreen driver - with
the same scripted-input / frame-capture test harness as the stub
(`src/builtins/gui_harness.cpp`), so the whole e2e suite runs against it:

```bash
tools/build_sdl3.sh
PKG_CONFIG_PATH=/opt/sdl3/lib/pkgconfig make cli BUILD=build-sdl NYTHON_SDL_STUB=0
PKG_CONFIG_PATH=/opt/sdl3/lib/pkgconfig make     BUILD=build-sdl NYTHON_SDL_STUB=0
Xvfb :99 -screen 0 1920x1080x24 &
NY_IDE_BINARY=build-sdl/nython NY_IDE_ENV="SDL_VIDEODRIVER=x11 DISPLAY=:99" python3 tools/ide_e2e.py
```

`NY_REAL_PIXELS=1` makes each `snap` also write a PNG of the real rendering.

### Key build flags
- `-DNYTHON_WITH_IDE=1` (default) — no-arg launch opens IDE; `=0` opens REPL
- SDL3 is unconditional — `NYTHON_HAS_SDL3` flag removed; guards removed from `gui.cpp`

## Architecture

### Builtin dispatch chain (NythonExecutor.hpp callBuiltin)
```
callBuiltin("gui_create_window", args, ctx)
  → dispatch_core()       → UNDEFINED (not handled)
  → dispatch_tensor()     → UNDEFINED
  → ...
  → dispatch_gui()        → Value(handle)  ← matches "gui_" prefix
```

Each `dispatch_*` function returns `UNDEFINED_VALUE` if it doesn't handle the name, and the chain continues to the next module.

### GUI pipeline
```
nython_ide.ny                     ← IDE application (2,110 lines)
  └── import "lib/gui.ny"        ← Widget library (12,932 lines, 150+ classes)
       ├── import nytorch         ← Registers tensor builtins (fast, no classes)
       └── calls gui_*()          ← 38 native functions
            └── src/builtins/gui.cpp  ← SDL3 always active
                 └── SDL3 API calls (SDL_CreateWindow, SDL_RenderFillRect, ...)
```

### SDL3 API usage (no OpenGL)
- `SDL_CreateWindow(title, w, h, flags)` — no x,y in constructor
- `SDL_CreateRenderer(win, NULL)` — no driver index or flags
- `SDL_FRect` (float) for all rendering, not `SDL_Rect` (int)
- `SDL_RenderLine`, `SDL_RenderPoint` — float coordinates
- `SDL_RenderTexture` replaces `SDL_RenderCopy`
- `SDL_DestroySurface` replaces `SDL_FreeSurface`
- `SDL_SetRenderVSync(ren, 1)` — replaces `SDL_RENDERER_PRESENTVSYNC`
- Event types: `SDL_EVENT_QUIT`, `SDL_EVENT_KEY_DOWN`, `SDL_EVENT_MOUSE_MOTION`, etc.
- `ev.key.key` not `ev.key.keysym.sym`
- `TTF_RenderText_Blended(font, text, 0, color)` — extra length param
- `TTF_GetStringSize(font, text, 0, &w, &h)` — replaces `TTF_SizeUTF8`
- `TTF_OpenFont(path, (float)size)` — size is float
- `IMG_Init()` not needed in SDL3_image

### Window constructor
```python
# gui.ny — Window(width, height, title)
var w = Window(1600, 960, "NythonIDE v3.0")
w.run(callback)   # callback(renderer, event) — custom render loop
```
- `x` and `y` default to `-1` (centered)
- `run(callback)` sends `"idle"` events when no SDL events (continuous redraw)
- Without SDL3: `create()` returns `false`, prints message, exits gracefully

### Event modifiers
```python
# Event class has ctrl, shift, alt booleans
if event.key == "p" and event.ctrl:
    spotlight.visible = true
```
SDL3 backend passes modifiers via `SDL_GetModState()`.

## Key Patterns & Gotchas

### Stale object files
At least one "bug" (SIGABRT) was caused by stale `.o` files. Always `make clean && make` after header changes.

### Header-only changes need forced recompile
After editing `NythonExecutor.hpp`: `touch src/main.cpp` then rebuild.

### Kwargs must be explicitly forwarded
Collecting kwargs at the call site is insufficient — they must be passed through to `callBuiltin` or they are silently dropped (e.g., `sorted(key=, reverse=)` bug).

### Closures capture by reference
Like JavaScript, closures in loops see the final value. Use factory functions for per-iteration capture:
```python
# BAD: all closures see i=4
while i < 5:
    def fn(): return i * i
    ...

# GOOD: each closure gets its own n
def make_fn(n):
    def inner(): return n * n
    return inner
```

### GarbageCollector lock bug (fixed)
Lines 77 and 228 in `GarbageCollector.cpp` had temporary locks that were immediately destroyed. Fixed to named variables (`gc_lock`, `dealloc_lock`).
The old `GarbageCollector` itself was removed in round 76 (unused since
round 75's `NyGC`/`VMGC`).

### IDE import weight
`nython_ide.ny` must NOT import `"lib/nytorch.ny"` (loads 220+ classes, causes OOM). The builtins are already registered via `gui.ny`'s bare `import nytorch`.

### Widget constructor signatures
These were aligned to match how the IDE calls them:

| Widget | Constructor |
|--------|-------------|
| Window | `(width, height, title)` |
| ActivityBar | `(x, y, w, h)` + `add_item(icon, label, active)` |
| Spotlight | `(x, y, w, h)` + `add_item(label, id)` |
| AutoComplete | `(x_or_w, y=0, w=0, h=0)` — works with 1 or 4 args |
| TabBar.add_tab | `(name, filename="", path="")` — works with 1 arg |
| TextInput | `(x, y, w, h, placeholder="")` — placeholder optional |
| FileTree | `(x, y, w, h)` + `add_node(path, label, depth, expanded, type)` + `node_count` |

## Test Suites (24 suites, all passing)

| Suite | Tests | Category |
|-------|-------|----------|
| test_vm | 12 | Core VM |
| test_vm2 | 48 | Core VM |
| test_vm3 | 27 | Core VM |
| test_vm4 | 57 | Core VM |
| test_vm_extended | 30 | Core VM |
| test_vm_stress | 37 | Core VM |
| vm_audit22 | 88 | Advanced patterns |
| vm_audit23 | 66 | Advanced patterns |
| vm_audit24 | 49 | Advanced patterns |
| vm_audit25 | 80 | Advanced patterns |
| vm_audit26 | 88 | Closures, generators, inheritance, walrus, etc. |
| vm_audit27 | 84 | enumerate start=, *args/**kwargs, try/else, string methods, isinstance, __repr__, callable classes, dict.items, chained comparisons |
| test_stdlib | 94 | Standard library |
| test_os | 25 | OS operations |
| test_gui | 1053 | GUI widget class logic |
| test_ide_smoke | 40 | IDE widget constructors |
| test_nytorch9 | — | ML agents |
| test_nytorch10 | — | ML distributed |
| test_nytorch11 | — | ML vision |
| test_nytorch12 | — | ML reinforcement |
| test_nytorch13 | 110 | ML LLM |
| test_nytorch14 | 151 | ML optimization |
| test_nytorch15 | 184 | ML cognitive |
| test_nytorch16 | 153 | ML pipeline |
| test_nytorch17 | 199 | ML device-agnostic |
| vm_audit42 | 73 | IDE workbench model: registry, chords, when-clauses, QuickInput, LineEdit |
| vm_audit43 | 52 | EditorBuffer undo groups/indentation/final newline, LineDiff, GitRepo |
| vm_audit44 | 50 | record-and-replay debugger, including a real `--trace` recording; Windows file names given the IDE's spelling (`alias_paths`) |
| vm_audit45 | 45 | JSON codec, print call form, list pop/insert, deep equality, file_mtime |
| vm_audit46 | 252 | OS layer: paths, files, file objects, typed errors, os_run/os_spawn, env, time, full-width ints, sys.argv |
| vm_audit47 | 153 | nytorch: kernels, autograd, Module/optimizers, XOR and a toy CNN, checked against PyTorch numbers and finite differences; one definition per class name |
| vm_audit48 | 143 | threads and synchronisation: mutex/rwlock/condition/semaphore/barrier/latch/atomics/channels/queues/futures/pools, deadlock detection, no lock convoys (rwlock too, round 76) |
| vm_audit49 | 52 | async/await: tasks, gather, wait_for, cancellation, deterministic order; tasks are coroutines (no OS thread per task, blocking inside a generator, per-task exception state) |
| vm_audit50 | 51 | `lib/thread.ny` over the native runtime |
| vm_audit51 | 55 | native editor text services (symbols, syntax check, diff, search, folding, format, completion index, TODO tags where a comment's text starts) |
| vm_audit60 | 284 | Python values and builtins: dicts, ints, formatting, operators, tuples, strings (same results under python3) |
| vm_audit61 | 33 | Nython-only value behaviour |
| vm_audit62 | 29 | tensor type promotion: integer results for integer-closed ops (NumPy's rule), floats otherwise, exact 64-bit sums |
| vm_audit55 | 4059 | memory: refcounting frees at once, cycles (self, pair, ring, closure over its instance, bound method on its instance, self-containing list/dict) collected, `__del__` once + resurrection, nothing reachable freed (2000-node graph), loops do not grow the heap, threads collecting concurrently, `weakref` |
| vm_audit52 | — | exceptions as objects: typed except across calls, finally/raise, with protocol, NameError/AttributeError/TypeError |
| vm_audit53 | — | classes: C3 MRO, super(), class bodies, properties, the operator and object protocols |
| vm_audit54 | — | comprehensions, match patterns, walrus, unpacking, generators, calls (`**d`, arity) |
| vm_audit56 | 120 | lazy generators: infinite ones with islice/take/zip/any, side-effect order, send/throw/close/GeneratorExit/finally, StopIteration.value, `yield from` (600 deep), genexps, `__iter__` generators, unpacking, errors, threads (same results under python3) |
| vm_audit57 | 212 | strict reads (AttributeError/KeyError), getattr/hasattr/setattr/delattr/get/setdefault, `?.` `?[` `??` `??=`, `undefined`, var/let/const/global/nonlocal scope rules in every context, suffix literals (round 75) |
| vm_audit63 | 59 | round 76: const/nonlocal/global checks (static, SyntaxError), lambda closures and defaults, print's argument order, error columns, lazy iterators |
| vm_audit64 | 26 | round 76: objects used as dict keys freed (cycles through keys too), suspended-generator cycles collected with their finally blocks run, bound builtin members freed |
| vm_audit65 | 149 | round 77: bytes/bytearray (literals, escapes, codecs, methods, bytearray mutation), builtin types as namespaces (same results under python3) |
| vm_audit66 | 33 | round 77: signals - handlers, SIGINT as KeyboardInterrupt, interrupted waits resuming (PEP 475), signal channels |
| vm_audit67 | 44 | round 77: modules with their own scope, from-imports, packages, async with/for/generators, asyncio, VM closures per call |
| vm_audit68 | 32 | round 77: sockets - TCP/UDP/IPv6/AF_UNIX, timeouts, makefile, select/selectors, errors, colorless I/O in tasks |
| vm_audit69 | 40 | round 77: sets and frozensets - typed keys, API, operators, subset comparisons |
| vm_audit70 | 79 | round 77: http.client/server, urllib, cookies, WebSockets (RFC 6455), TLS with a throwaway CA, network/webserver/sockets/clientserver libraries, math, hashlib |
| vm_audit71 | 97 | round 77: the command line on each engine (-c/-m/-i/-, sys.argv, SystemExit statuses, the prompt), argparse against python3's output, sys.stdin/stdout/stderr, print(file=), a running program's stdin (os_spawn(stdin=true), input requests), locals/globals/vars/dir, kwargs order |
| vm_audit72 | 56 | round 77: Python compatibility, passes under python3 too - starred displays, annotations, f"{x=}", slice objects, eval/exec/compile, complex, per-execution classes, collections, object/issubclass, __setattr__/__delattr__, threading.local, docstrings, positional-only parameters, keyword module names |
| vm_audit73 | 292 | round 77: itertools, functools, operator, heapq, bisect, copy, contextlib |
| vm_audit75 | 1004 | round 77: string, textwrap, pprint, csv, statistics, fractions, struct, calendar, uuid |
| vm_audit76 | 273 | round 77: fnmatch, glob, shutil, tempfile, pathlib, subprocess, platform, getpass, logging, unittest, queue |
| vm_audit77 | 274 | round 77: json, random (CPython's sequences for a seed), datetime, time, io, open(newline=) |
| vm_audit78 | 147 | round 77: re - Python's syntax and messages over a native engine immune to catastrophic backtracking (selective memoization) |
| vm_audit79 | 43 | round 77: class machinery, passes under python3 - annotations, PEP 487 (__init_subclass__, __set_name__), __new__, PEP 560/604 generics and unions, metaclasses, NotImplemented and reflected operators, __mro__/__bases__/__subclasses__ |
| vm_audit80 | 15 | round 77: type() gives type objects (type(5) is int, type(obj) is its class, x.__class__), equal to their legacy names on Nython; typeof(x) is the name |
| vm_audit74 | 124 | round 77: abc (ABCMeta, register, subclass hooks), numbers, collections.abc (all 26 ABCs, mixins, builtin registrations), singledispatch on ABCs and annotations |
| vm_audit81 | 116 | round 77: enum (EnumType metaclass, auto, Flag boundaries, functional API) and dataclasses (every parameter, field, KW_ONLY, InitVar, frozen) |
| vm_audit82 | 140 | round 77: typing (Union, generics, TypeVar, Protocol, NamedTuple, TypedDict, get_type_hints, check_type), types, inspect (signature, bind, getsource), keyword |
| vm_audit83 | 158 | round 77: weakref (callbacks, proxies, weak dicts, finalize), warnings (filters, catch_warnings, -W), traceback (real tracebacks, chains), linecache, atexit |
| vm_audit84 | 212 | round 77: Python's syntax (passes under python3) - soft Nython keywords (`new = 1`, `def f(ref):`, `obj.self`), imports/del/class bases/lambda parameters in every form, expression statements evaluated (`{}["x"]`), assignment and for/with targets, unpack counts, augmented in-place dunders and `@=`, chained comparisons, literals (`\N{...}`), decorators (PEP 614), match, exception groups and `except*` (PEP 654) |
| vm_audit85 | 73 | round 77: classes deriving from builtin types hold a value (int/float/str/bytes/bytearray/list/dict/set/frozenset/tuple, `int.__new__(cls, v)`), `__getattribute__`, a live `obj.__dict__`, a metaclass's `__prepare__` (passes under python3) |
| vm_audit86 | 65 | round 77: every class statement its own class, `isinstance(x, object)`, `__eq__` without `__hash__`, property/staticmethod/classmethod objects, dir/vars, two-argument super, bound/builtin method types and reprs, type objects for None/functions/builtins/generators/iterators, dict methods before keys (63 pass under python3) |
| vm_audit88 | 86 | round 78: the data model - walrus arguments, name mangling, methods bound whatever their first parameter, non-callables, `super(...)` as a proxy value, builtin values' dunders (`(5).__add__`, NotImplemented), `f.__call__`, `type(module)`, data descriptors over instance fields, implicit static/class methods in `C.__dict__`, hashed keys compared with `__eq__`, protocol results checked, `class C(*bases)`, `{x}` statements, `except*` flow (passes under python3) |
| vm_audit89 | 62 | round 78: frame objects (sys._getframe, inspect.stack/currentframe/getframeinfo/getargvalues, traceback frames with locals, gi_frame, logging's caller info), weak references to functions/classes/sets/builtin subclasses, coroutine objects driven by hand (send/throw/close, cr_*, never-awaited warning), async generator objects (passes under python3) |
| vm_audit87 | 73 | round 77: `in`/ordering TypeErrors, exceptions' str/repr/args and fields (OSError errno/filename, Unicode errors, SyntaxError), runtime errors with their fields, `iter(f, sentinel)`, generator attributes, `__format__`, `os.stat_result`, live `exec` namespaces, recursive reprs (72 pass under python3) |
| vm_audit90 | 65 | round 78: lazy `range` (CPython's rangeobject.c: big ints, len/OverflowError, indexing, slicing to a range, O(1) `in`, index/count, ==/hash, repr, read-only start/stop/step, `sum` in O(1)), live dict views (set operations, comparisons, isdisjoint, `.mapping`, reversed, "dictionary changed size during iteration"), lazy zip/map/filter/enumerate/reversed (`zip(strict=True)`) - 63 pass under python3 |
| vm_audit91 | 104 | round 79: `sys.settrace`/`setprofile` events in CPython's order (calls, lines, returns, exceptions, generators, c_calls), `f_trace`, PEP 667 `f_locals` write-through, bdb/pdb scripted sessions, cProfile/pstats counts, timeit, trace, cmd, code/codeop, reprlib, class `__qualname__`, async staticmethods (passes under python3.11; 101 under 3.13) |
| vm_audit92 | 49 | round 79: `text_defuse` and the debugger's "Why?" slicer (`why_value`/`why_not`) over a real `--trace` recording (Nython-only) |
| vm_audit93 | 176 | round 79: zlib (native DEFLATE, CPython-made streams read and Nython-made ones read by CPython, the opt-in optimal parse), binascii, gzip, zipfile, tarfile, pickle byte-identical to CPython at protocols 0-5, copyreg, array, `__slots__`, `__class__` assignment (passes under python3) |
| vm_audit94 | 162 | round 79: difflib (byte-identical to CPython, plus patience/histogram diffs), shlex, configparser, tomllib (+ dumps), html, xml (an expat-compatible parser in Nython, ElementTree, minidom), ipaddress, graphlib, contextvars per task, concurrent.futures (threads and real processes), zoneinfo, mimetypes - generated from `tools/vm_audit94_spec.py` (152 pass under python3; 10 test Nython-only additions) |
| vm_audit95 | 2050 | round 79: decimal - the API and 1,981 vectors with CPython's results and flags at precisions 9/16/34 (passes under python3) |
| vm_audit96 | 116 | round 80: the gaps rounds 78-79 found - two interpreter crashes, object's members on every class, except <expression>, numeric keys across int/float/Fraction/Decimal, dataclass(slots=True), sys.modules/__import__/importlib, relative imports, sys's facts, sys.excepthook and -O, exec/eval namespaces, a live os.environ, threading._register_atexit, str.maketrans/translate, `${` in a Python-mode file (passes under python3) |
| vm_audit97 | 262 | round 80: os.fspath/PathLike, scandir, real file descriptors, ids, posixpath/ntpath/genericpath/stat/pwd/grp, codecs (every error handler, cp437/cp1252/utf-16/32/idna/punycode, bytes codecs), multiprocessing (Process, queues, pipes, locks across processes, shared Value/Array/SharedMemory, Pool with work stealing, Manager), ProcessPoolExecutor over pickle (passes under python3; 240 under Wine, POSIX-only checks skipped) |
| vm_audit99 | 125 | round 81: `except E as e` unbinds e, a live `globals()`/`locals()`/`vars()` and the real `__main__` module, `__spec__`/`__loader__`, `sys.meta_path`/`sys.path_hooks` in the import statement, attribute hooks assigned later, live list iterators, "P() takes no arguments", CPython's default repr, `frame.f_lineno` jumps and pdb's `jump`, `sys.getrefcount`/`stdlib_module_names`/`displayhook`, `-OO`, 3000 frames deep, exec with dict-subclass and mapping namespaces, live `f_globals`, "Set changed size during iteration", CPython's function reprs, the `__class__` cell (passes under python3) |
| vm_audit98 | 72 | round 80: the specializing VM's every fast path and its deoptimization (class/method/global/builtin changes after specialization, `__class__` reassignment, big-int overflow, polymorphic sites, descriptors, slots, generators, threads, tracing mid-loop) - passes on both engines, under python3 and with `NY_QUICKEN=0` |
| vm_audit100 | 114 | round 81: the self-optimizing interpreter's every cache and its fallback (globals/builtins rebound or shadowed, functions replaced, class attributes and methods changed in a class or a base or deleted, fields shadowing them, `__class__` reassigned, `__get__` added later, big-int overflow, `exec`, closures, generators, recursion, threads, return/break/continue through try/finally/with, builtin values' methods, tracing and profiling mid-loop) - passes on both engines, under python3 and with `NY_ASTSPEC=0` |
| vm_audit102 | 51 | round 81 follow-ups: a lambda put in a class bound when read as a value, `del C.m` (an override, then the base's), `list.pop`'s integer index (`__index__`, TypeError), UnboundLocalError (both engines, CPython's message; NyScope flags reads of names a function binds), set iterators noticing a size change (passes under python3) |
| vm_audit104 | 113 | round 82: asyncio's loop API (run_until_complete/run_forever/stop/close, call_soon/later/at, Handle/TimerHandle, executors, exception handlers, debug), transports and protocols over TCP/UDP/Unix (Server, flow control, BufferedProtocol), streams on StreamReaderProtocol, subprocesses (communicate, pipelines, SubprocessProtocol, signals to children), add_signal_handler and asyncio.run's Ctrl+C, TLS and start_tls, 3.12's cancellation (cancel(msg), cancelling/uncancel, wait_for/timeout), eager tasks, Barrier, Queue.shutdown, structured-concurrency reports (passes under python3.11-3.13) |
| vm_audit103 | 43 | round 82: exceptions travelling by the pending flag on the interpreter and their fallbacks - raised and caught in the same function, in callers, from every expression context, through builtin callbacks, generators, threads, `with` suppression, finally ordering and replacement, tracebacks, `sys.settrace` exception events, `__context__`/`__cause__`, `except*`; loop targets over enumerate/zip/items/lists/generators/objects with their counts checked, starred and nested targets (passes under python3 and with `NY_ASTSPEC=0`) |
| vm_audit101 | 125 | round 81: the live debug server driven over its socket (`--debug-port`, DAP messages: breakpoints with conditions/hit counts/log messages, stepping, pause, stack/scopes/variables by reference, evaluate, setVariable, raised/uncaught exceptions, `--connect`, stdin/argv untouched) and its ring buffer (stepBack/reverseContinue/seek, Why? over the live history); the Profile view's reader on real `-m cProfile [--stacks]` dumps (Nython-only) |
| vm_audit106 | 27 | round 82 follow-ups: TaskGroup exception groups (children's errors then the body's), wait() refusing coroutines, CancelledError() with empty args, the ThreadPoolExecutor default executor, create_server(None) on every family it can open, sock_sendfile/sendfile/os.sendfile, connect_read_pipe/connect_write_pipe, sys.set_asyncgen_hooks and shutdown_asyncgens, the `gc` module, unretrieved task/future exceptions reported, native objects freed (passes under python3) |
| vm_audit107 | 22 | round 82 follow-ups (2): `import name` finds `.py` modules, `__init__.py` packages and `.py` namespace packages (`.ny` first, so a `.py` never shadows a library module), `-m name.py`, quoted imports from any directory, `threading.Lock` released by another thread (Python's ownerless lock) and its errors, threading seen from asyncio tasks (get_ident/current_thread/local), `_thread` (passes under python3) |
| vm_audit110 | 264 | round 83, part C: sqlite3 over libsqlite3 loaded at run time (every DB-API path, transactions incl. `autocommit=`, user functions/aggregates/window functions/collations, authorizer/progress/trace, Row, blobs, backup, iterdump text, adapters/converters, callbacks from several threads, one connection shared by threads), dbm (dumb, sqlite3)/shelve, the email package (CPython's exact strings: parse/generate round trips, the default policy's EmailMessage/MIMEPart API, MIME classes, utils, headers), quopri/uu/mailbox/mailcap/netrc/cgi/cgitb, plistlib and audioop/wave/aifc/sunau byte-identical to CPython's, wsgiref and xmlrpc over HTTP, smtplib/poplib/imaplib/ftplib/telnetlib/LMTP against servers on localhost, and over TLS; the engine fixes they needed (passes under python3.11/3.12) |
| vm_audit105 | 118 | round 82: lib/aiagent.ny's NyxAgent on a fixture workspace - `ny_facts`, call/import graphs, BM25F rankings (definitions over uses, call-graph neighbours, incremental, JSON round trip), the rule engine (closure, stratified negation, why), explain/doc/review/fix at exact lines, generated tests that run and pass (doctests, boundaries, a shrunk counterexample, a hang, a .py module under python3), completion MRR before/after training, GitHubLearner over a local http.server (Nython-only) |
| vm_audit109 | 255 | round 83 (part B): errno, fcntl, termios/tty/pty (os.fork/forkpty/openpty/waitpid/exec*), resource, syslog, mmap, cmath (CPython's special values), colorsys, sched, getopt, optparse (help text identical), fileinput, filecmp, gettext (.mo files, plurals), readline/rlcompleter, site/sysconfig, webbrowser, zipimport/zipapp (`nython app.pyz`), encodings, stringprep, bz2 (byte-identical to libbz2), lzma (liblzma at run time, a native decoder without it), faulthandler (both engines' stacks, a real SIGSEGV), tracemalloc, locale; module.__dict__, comprehension lists freed on the VM (passes under python3) |
| vm_audit111 | 55 | round 83 (structures by value without libffi: round 84): ctypes - type's own members (`type.__new__/__call__/__setattr__` in metaclasses), simple types, structures (bit fields, packing, anonymous, byte order), unions, arrays, pointers, libc calls (strlen/labs/strtod/sprintf/div, errcheck), callbacks (qsort, a double callback, a struct by value), errno, util/wintypes, the built-in caller without libffi (passes under python3) |
| vm_audit116 | 34 | round 84 (part 0): module AttributeError text, `{}.append` on the interpreter, BaseException's members as values, instance `__module__`/`__weakref__`, builtins' docstrings, a finally body seeing its exception, strict and starred comprehension targets, `sys.audit`/`addaudithook` events, VM comprehension targets freed, True/None spelled by the program's language (passes under python3) |
| vm_audit117 | 33 | round 84: the functions CPython implements in C are builtins (types, reprs, no binding through a class, `__self__`, natives' module names), PEP 562 module `__getattr__`/`__dir__` and from-imports, int() via `__index__`/`__trunc__`, float() overflow, an unbound name with a method of that name, PEP 701 f-strings (passes under python3.12; 32 under 3.11) |
| vm_audit108 | 224 | round 83: ast (the real parser's tree: dump of a corpus with positions, f-string parts, unparse round trips, literal_eval, visitors/transformers, compile of a tree, SyntaxErrors), tokenize/token (3.12 f-string tokens, detect_encoding, untokenize), symtable, dis/opcode (Nython's VM bytecode, the adaptive view on the VM), marshal bytes, pickletools.dis/optimize text, pydoc, pyclbr, tabnanny, py_compile, compileall, modulefinder, this, multi-line string lines; generated from CPython 3.12's values (`tools/gen_vm_audit108.py`; 206 under python3.12, 191 under 3.11) |
| vm_audit112 | 136 | round 84 (part A): memoryview and the buffer protocol (PEP 3118/688) - views of bytes/bytearray/array/mmap/ctypes/memoryview/`__buffer__` classes, attributes, casts, N-dim shapes and strides, every native format, slicing and slice assignment, ==/hash, CPython's messages, exports blocking resizes (BufferError), bytes-like arguments everywhere (struct/zlib/bz2/lzma/binascii/hashlib/io/files/sockets/os/wave/sqlite3/pickle), readinto into views, ctypes from_buffer, bytes % args (PEP 461) (passes under python3.12; 132 under 3.11) |
| vm_audit113 | 389 | round 84 (part B): unicodedata (every property over a sample, NormalizationTest-14.0.0, ucd_3_2_0, aliases and named sequences), str by the database (full case mapping, final sigma, casefold, title, the is* predicates, Unicode whitespace and line breaks, int/float/complex/Decimal of Unicode digits), PEP 3131 identifiers, re's Unicode classes, the CJK codecs (every one, every error handler, incremental, streams), utf-7, the single-byte code pages, idna's nameprep, email charsets, mbcs/oem/code_page_* on Windows (392 there, run under Wine); generated from python3.11's values (`tools/vm_audit113_spec.py`; the 380 shared checks pass under python3.11) |
| vm_audit114 | 215 | round 84 (part C): tkinter/ttk/turtle over Nython's own Tk (the Tcl subset, widgets, geometry managers, events and bindings, variables, images, fonts, ttk styles, dialogs, turtle) driven through the scripted-input harness (python3: skipped without tkinter) |
| vm_audit115 | 611 | round 84 (part D): curses without ncurses - ten programs under a pty on xterm-256color and vt100 compared cell for cell with CPython+ncurses through the VT emulator, terminfo against infocmp, tparm, byte counts (585 under python3.11 with ncurses) |
| vm_audit118 | 155 | round 85, part E: the rest of posix (statvfs, sysconf/pathconf/confstr, ids, the scheduler, eventfd/memfd/pidfd, splice, copy_file_range, xattrs, posix_spawn, wait3/wait4/waitid, register_at_fork, popen, spawn*, fwalk, a posix module), time's clocks, signal's masks/waits/set_wakeup_fd, socket's ancillary data/send_fds/interfaces/constants, select.epoll, sys's int digit limit and unraisablehook, gc.get_objects/referents/referrers, ssl.RAND_*, hashlib.scrypt (RFC 7914), locale's catalogs - values asked of the host's python3 (passes under python3) |
| vm_audit119 | 85 | round 85 (part F): Python's binding rule in a Python-language file - every binding form, UnboundLocalError, closures/nonlocal, class bodies, comprehensions, generators, decorators, exec/eval/compile/ast from the file; Nython-only: a `.ny` file keeps Nython's rule, the def-line opt-in, `-W nython-scope` / `NY_SCOPE_WARN`, `--scope-report` (63 pass under python3) |
| vm_audit120 | 19 | round 85 (main session): exceptions the runtime catches and carries on from are freed (for loops, list()/sorted()/unpacking, `__getitem__` iteration, hasattr/getattr/next defaults, `__getattribute__` -> `__getattr__`, yield from, a generator closed inside an except clause), weak references to generators and WeakSets of them (passes under python3) |
| vm_audit121 | 109 | round 86 (part G): CPython's audit events - a child under a recording hook, one case per group (builtins, code/function objects, restricted attributes, sys, os, the C modules, shutil/subprocess/socket/ctypes/... ), CPython 3.12's records filtered by tools/audit_events.json per version; a raising hook aborts the call; nothing before a hook; input()'s result on a pty; Nython-only: lib/nyaudit.ny, `--audit-policy`, `--audit-log`, derive (89 pass under python3.11, 91 under 3.12, 89 under 3.13) |
| vm_audit122 | 169 | round 86 (part H): nylsp, the Language Server driven as an editor drives it (stdio JSON-RPC): lifecycle and errors, position encodings, incremental sync, diagnostics (syntax with recovery, NyScope, unbound reads, undefined names/modules, NyxAI rules), completion/resolve, hover, signature help, definition/references across files, scope-correct rename in .ny and .py files, symbols, folding, formatting, semantic tokens and deltas, code actions, inlay hints, cancellation, progress (Nython-only) |
| vm_audit123 | 242 | round 86, part I: HPACK (RFC 7541 Appendix C byte for byte, the Huffman code, size updates, decoder errors, Nython's SmartIndexing on a header corpus), HTTP/2 frames byte for byte with hyperframe, two H2Connections in memory (SETTINGS, CONTINUATION, padding, flow control, RST_STREAM, GOAWAY, PING, push refused, malformed field blocks, connection/stream errors, RFC 9218), the RFC 9218 scheduler's order, h2.client/h2.server over localhost (multiplexing, flow control stopping and resuming, resets, graceful GOAWAY, TLS with ALPN h2), http.client/urllib with http2= (Nython-only), permessage-deflate (RFC 7692's examples, negotiation, takeover, window bits, RSV1, a bomb), websocket.ny (Nython-only) and websocket_asyncio.ny round trips (233 pass under python3) |
| vm_audit124 | 219 | round 86 (part J): a Python-language probe as a `.py` module, a `# nython: python` module and exec(compile(src, "x.py")) - `is` identity, + with no str/non-str or list/tuple mixing, no int iterated anywhere, dict keys not attributes (d.a, getattr, hasattr, setattr, d.a = v), list.sort() None, assignment past a list's end, sum of strs, literal spellings and `elseif` as names, exec'd code's rule; every file: sorted/min/max/list.sort ordering's TypeErrors, `[1, 2]["0"]`, seq * non-int / list + int / str index / unpacking messages; Nython-only: Nython code unchanged, an int iterated by every consumer, `--python-compat-report` (151 pass under python3) |
| vm_audit125 | 14 | round 86 (main session): program text is never read as a path - f-string and `${...}` fields naming a file or a directory in the working directory (one read the file, one hung the parser), `f"{...}"`, ast.parse of such fields, the editor's syntax check; os.read/os.write and subprocess move bytes as they are (Windows' standard descriptors in binary, subprocess pipes untranslated; text mode reads universal newlines) (11 pass under python3) |
| vm_audit126 | 63 | round 87, part K: input() with replaced sys.stdin/stdout, assigned `__defaults__`/`__kwdefaults__`/`__bases__` (CPython's checks), tempfile.mkstemp's descriptor, sendmsg/recvmsg addresses, the `*`/`**` messages, dict keys and `super` in Python-language source (a .py child on the same engine), class names and reprs with their module, TLS handshakes cancelled by asyncio.run, and what tools/difftest.py found (operators of non-numbers, in-place operator messages, `1 // 'a'`, slices of non-subscriptables, dict(seq), yield from send, lambda qualnames, an instance's `__name__`) (passes under python3) |
| vm_audit127 | 159 | round 87 (part L): the standard-library modules still missing - doctest (`-m doctest` and the in-process reports byte for byte as CPython 3.11's, every flag, finder/parser/runner/checker, unittest suites), `compile(..., "single")`, sre_parse/sre_compile/sre_constants, pipes, imp, xdrlib, nntplib against a local server, smtpd/asyncore/asynchat driven by smtplib, pyexpat, pydoc_data, crypt, spwd, ossaudiodev, lib2to3, `__future__`; Nython-only: +HYPOTHESIS, the native crypt, nis, turtledemo (generated by `tools/vm_audit127_spec.py`; the 143 shared checks pass under python3.11) |
| vm_audit128 | 91 | round 87, part M: PEP 440 / 508 against packaging on 1,233 versions (str, segments, flags, order, equality), specifiers' contains / filter, markers in two environments, requirements; PubGrub on pub's examples with its explanations word for word; wheels written, read, RECORD-checked (a corrupt one refused), installed and uninstalled; a localhost index (PEP 503 HTML and PEP 691 JSON by content negotiation, yanked files, PEP 658 metadata, hashes); `-m venv` (layout, pyvenv.cfg, activation scripts, the environment's interpreter, ensurepip); `-m pip` install / list / show / freeze / check / download / uninstall, requirement files with markers and hashes, sdists built by in-tree and isolated PEP 517 backends, an unsatisfiable install explained, `lock` for three platforms and `sync`; importlib.metadata; site (.pth files, sitecustomize, -S, the user site with --system-site-packages, `-m site`); msvcrt / winreg / winsound / _winapi under Wine (56 pass under python3.11-3.13, 120 under Wine (both engines)) |
| vm_audit129 | 170 | round 88, part N: dict keys are objects - the first key object stays (True, 2.0, -0.0, builtin subclasses' instances, objects with __eq__/__hash__, Fraction, tuples/frozensets holding them) through every read-out (iteration, views, popitem, copies, |, **, repr, ==, sorted/min/max, unpacking, json, pickle byte for byte, copy, collections); sets' and dict views' choice of object (CPython's set_intersection, _PyDictView_Intersect); the collectors see key objects; in-place set/dict operators; "keys changed during iteration"; builtin subclasses in Python-language source (L(2), 1 + S(), abs/ord/comparison messages, "s" % [1], max/list of an int subclass with __getitem__); the stateful tester's minimal programs; collections' Counter/OrderedDict/defaultdict as dict subclasses (dict's methods, json, `**`, ==, copy, pickle byte for byte, reprs, `|`, odict views, move_to_end/popitem, the Counter API, `__missing__` by `d[k]` only), ChainMap's KeysView/ItemsView/ValuesView, a dict subclass's own dunders, super() in a method fetched from its class (passes under python3.11/3.12/3.13) |
| vm_audit130 | 1417 | round 88, part O: Python-language source rejected exactly where CPython 3.12 rejects it - 705 sources from CPython's own syntax-error tests (625 rejected, 394 distinct messages, 80 valid controls) in exec/eval/single: compile()'s class, msg, filename, lineno, offset, end_lineno, end_offset, text and args, ast.parse's (3 skipped on Nython: compiler-only targets its tree builder lacks; the PEP 695 ones run since part 4), exec/eval; the printed form of 20 uncaught ones and 3 imported modules' (a child's stderr), traceback.format_exception_only, codeop.compile_command's incomplete input, compile() flags, 20 sources with CRLF / CR line endings; Nython-only: SyntaxError.ny_repairs, `--explain-syntax [--json]`, Nython-language source (its constructs kept, CPython's message for an error of both languages), the IDE's Problems view, nylsp's quick fixes, the cache of checked sources (generated by `tools/vm_audit130_spec.py`; 1404 pass under python3.12; 1441 on Nython; passes under Wine) |
| vm_audit131 | 451 | round 88, part P: fine-grained error locations (PEP 657) - 97 failing programs as child processes, their tracebacks byte for byte with python3.12 (the C printer's marker lines), the same in-process through lib/traceback (traceback.py's), extract_tb's spans, co_positions()[tb_lasti // 2]; code objects (co_positions/co_lines/co_linetable/co_firstlineno of functions, lambdas, generators, genexps, class bodies, modules, compile()), f_lasti/tb_lasti, dis/inspect positions, -X no_debug_ranges / PYTHONNODEBUGRANGES, sys._xoptions, absolute `__file__`, unittest/logging/doctest/excepthook/print_exc output; Nython-only: the footer, -X ny_tb_values (generated by `tools/vm_audit131_spec.py`; the CPython-shaped checks pass under python3.12) |
| vm_audit132 | 63 | round 91: nyx - the offline planner (clauses, pronouns, descriptions resolved by retrieval), scope-aware rename across files, least-cost syntax repair, docstrings, class/function creation, generated tests, the gate's modes, diffs, parse guard, journal and undo (refused when a file changed since), audit events and a denying policy, and the Claude backend against a local server (headers, request shape, tool-use loop, is_error, one user message of tool results) (Nython-only) |
| vm_audit133 | 617 | round 91: nytorch against PyTorch 2.16 - 617 cases whose expected values (float64) PyTorch computed: unary/binary functions and gradients, indexing and assignment, scans/sort/search, gather/scatter, shape ops, reductions, linalg (inv/det/cholesky/qr/eigh/svd/solve/pinv/matrix_exp with gradients), in-place ops, autograd (grad, Function, hooks, jacobian/hessian/hvp, vmap, checkpoint), F (pad modes, interpolate, conv_transpose, unfold/fold, sdpa, grid_sample, losses), modules with deterministic weights (conv/norm/attention/transformer/RNN), every optimizer and scheduler's iterates, data utilities (generated by `tools/vm_audit133_spec.py`) |
| vm_audit134 | 99 | round 91, part 3: lib/psutil.ny - CPU, memory, disks, network (addresses, stats, connections mapped to pids), sensors, users, and `Process` (identity, oneshot, tree, memory, threads, fds, io, rlimit, signals, wait), `Popen`, `process_iter`, `wait_procs`; Python-language source that passes under python3 with the real psutil too |
| vm_audit135 | 83 | round 91, part 3: lib/nysys.ny - EWMA/Schmitt/PI controllers with their numbers, the monitor's alerts, snapshot/advice, the safety refusals, the governor holding a busy child near 30%, memory caps, tree kills, and nyx's resource directives (Nython-only) |
| vm_audit136 | 38 | round 91, part 4: PEP 695 - generic functions/classes/methods, `__type_params__`, lazy bounds/constraints, TypeVarTuple/ParamSpec, `type` statements and TypeAliasType, scopes; passes under python3.12 |
| vm_audit137 | 31 | round 91, part 4: sys.monitoring (tools, callbacks, PY_START/PY_RETURN/LINE/RAISE/CALL, DISABLE and restart, local events, no recursion through callbacks) and calendar's Month/Day; passes under python3.12 |
| vm_audit138 | 9 | round 91, part 4: a class implementing several interfaces is each of them (Nython-language) |
| vm_audit139 | 12 | round 91, part 5: the free-variable NameError, UnboundLocalError unchanged, environment variables beginning with `__` (os.environ, env=, putenv); passes under python3 |
| vm_audit140-142 | 101/86/100 | round 92 (A): nyinit (supervisor, daemon + ctl, reload, crash recovery, limits), nycgroup on a fake tree, ionice, governor on a busy child |
| vm_audit143-144 | 167/98 | round 92 (B): the Windows psutil backend (Wine only) and the platform-independent psutil API |
| vm_audit145-147 | 38/61/50 | round 92 (C): language extensions on the VM, postfix operators, NameError text, builtin-type members, asyncio fairness, complex formats (146/147 pass under python3.12) |
| vm_audit148-150 | 112/61/18 | round 92 (D): 14 real applications on both engines vs CPython, nyx on a scratch project, soak test |
| vm_audit151-153 | 96/45/105 | round 92 (E): Autopilot on a fake and on a real machine, nyx real-task suite |
| vm_audit154 | 10 | round 92: nyx drives a real nyinit daemon |
| vm_audit155 | 71 | round 92 (speed): the learned dispatcher table (`NY_DISPATCH_VERIFY`), and every library fast path against the general path - datetime's constructor and strftime, csv.writerow, file write/iteration (passes under python3) |
| vm_audit156 | 39 | round 92 (speed): the cache of parsed modules - cold/warm/off give one output (a Nython-language module with most constructs, a Python-language one keeping Python's binding rule), edits seen at once, `-O` entries not reused, `-B` / `PYTHONDONTWRITEBYTECODE` / `PYTHONPYCACHEPREFIX`, damaged entries ignored and rewritten, a moved tree a hit with its tracebacks naming the new place, syntax errors never cached, quoted imports, parser temporaries (Nython-only) |
| vm_audit157 | 101 | round 93 (speed): re's Match (pos/endpos as given and worked out when read, group/[]/start/end/span direct paths, every IndexError), a tokenizer calling match(text, pos) per token over non-ASCII text (the subject decoded once: it was quadratic), the subject cache with two texts of one length, itemgetter/attrgetter/any `__call__` object as the key of sorted/min/max/list.sort (once per element, base class, super(), staticmethod, property, exceptions), json.loads' direct path and its fallbacks (a replaced `json._default_decoder`, a patched `JSONDecoder.raw_decode` / `JSONEncoder.iterencode`, BOM, errors with their fields) (passes under python3) |
| vm_audit158 | 251 | round 93b (speed): the index of a long string - len, s[i] (negative too), s[a:b] and stepped slices, find/rfind/count/index/startswith/endswith with bounds, over one- to four-byte characters at the sizes around 63/64/65 and 511/512/513, a tokenizer loop, two texts of one length, grown and edited texts, every IndexError (passes under python3) |
| tools/ide_e2e.py | — | the real IDE driven headlessly (run with python3) |

Run all: `python3 tools/sweep.py` — every `examples/test_*.ny`, `examples/*_test.ny`
(the older feature suites, stdlib_test/stdlib_v2_test included since round 75),
`examples/vm_audit*.ny` and `examples/gui_tests/test_*.ny`, on both engines,
failing on "N failed" output as well as on the exit code.

## Language changes since this file was written

These entries are now **fixed**; they are listed so old notes are not trusted:

- ~~C-style negative modulo~~ — now floor-modulo, `-7 % 3 == 2`, consistent with
  floor `//` on both engines.
- ~~32-bit integer overflow~~ — results were computed at full width and then
  truncated by a cast to `(int)`. `100000 * 100000` is now correct.
- `**` no longer demotes exact integers to double below 2^63.
- ~~EOF errors report `stdin:1:1`~~ — the lexer's `End` token always carried the
  right position; the parser just discarded it once it read past the last real
  token. Fixed in `Lexer::next()`/`curr()` (HANDOFF 5.6, closed).
- ~~`id()`/`hash()` as global functions~~ — registered as recognised builtins but
  never actually dispatched on either engine (`id(x)` read `undefined`/`0`
  regardless of `x`). The *method* form `obj.id()` (object protocol) already
  worked; the bare function form didn't.
- ~~VM: `//=` `**=` `&=` `|=` `^=` `<<=` `>>=`~~ — only `+= -= *= /= %=` were
  wired to an opcode; the rest silently NOP'd, so e.g. `x //= 5` replaced `x`
  with `5` (the divisor) instead of `x // 5`.
- ~~VM: `isinstance(x, list)`~~ (the bare builtin, not the string `"list"`) —
  always read `false`; only `isinstance(x, "list")` worked.
- ~~VM: `case _:`~~ — compiled as a comparison against an undefined variable
  named `_` instead of an always-match wildcard, so it never ran.
- ~~VM: `import nytorch_classes`~~ was a no-op — the native `tensor_*` ops
  were registered, but the Nython-level class library (`Tensor`, …) was never
  actually loaded, unlike on the interpreter.
- ~~VM: typed `except` / `try`/`else`~~ — only the first `except` clause was
  ever compiled, regardless of its declared type; `else` wasn't compiled at
  all. See HANDOFF 5.9.
- ~~VM: `int(s)` never raised~~ — `int("abc")` silently returned `0` instead
  of a catchable `ValueError`, and the base argument / `0x`/`0b`/`0o` prefix
  auto-detection were never implemented.

### Added

| Feature | Notes |
|---|---|
| `1..5` / `1...5` | half-open and inclusive ranges; `a..b..step` |
| `is` / `is not` | membership: `1 is int`, `1 is Object`, `c is Base` (walks the chain) - Nython-language source only; identity, as CPython's, in Python-language source (round 86) |
| `import X as Y` | binds a namespace; `from "m" import n` also works |
| `catch` | alias for `except`, matching the existing `throw`/`raise` alias |
| Located errors | `file:line:column`, source line, caret — both engines, including EOF. |
| `NameError` / `ImportError` | undefined calls and missing modules were silent |
| Object protocol | `class_name`, `to_string`, `id`, `hash`, `is_a`, `instance_of`, `equals_to`, `fields`, … — both engines |
| `--profile` | real per-function counts and self/total time |
| `gui_hash_id` | native FNV-1a for immediate-mode widget identity |
| `gui_display_scale` | HiDPI content scale |
| `print(a, b, sep=, end=)` | the call form, both engines (round 73) |
| `fuzzy_score` / `fuzzy_positions` / `fuzzy_rank` | best-alignment fuzzy matching, native, both engines |
| `file_mtime(path)` | ms since epoch, -1 if missing (folders too) |
| `--trace OUT file.ny` | statement-level recording for the IDE's debugger |
| `--profile` allocations | per function: objects and strings kept (`NY_PROFILE_SORT=alloc`); `NY_PROFILE_OUT=f nython --ide` profiles the IDE |
| `a?.b` `a?.m(x)` `a?[k]` `a?.[k]` `f?.(x)` | optional chaining (round 75): none when the receiver is none/undefined **or** the member/key/index is missing; the rest of the chain is skipped, arguments included. A present link and every plain step after it stay strict (`a?.b.c` raises if `a.b` is none). Not assignable. |
| `a ?? b`, `t ??= v` | null coalescing (round 75): `b` only when `a` is none or undefined (lazy); `??=` assigns only when `t` is none/undefined or, for an attribute/key, missing; object and index evaluated once |
| `delattr`, `del obj.x` | remove an attribute (AttributeError if absent); `getattr`/`hasattr`/`setattr` work on every kind of value, as in Python |
| `global x` | a real declaration now: creates the module variable and skips an enclosing function's `x` (round 75) |
| suffix literals | `1k == 1000` (int), `2.5k == 2500`, `1.1k == 1100`; a float only when fractional (`1m == 0.001`, `1500m == 1.5`) |
| `NY_LENIENT_READS=log` | porting aid: a missing attribute/key read prints `[lenient-read] file:line: ...` once and yields none instead of raising |

### Known limitations

- ~~**Containers are never reclaimed by the interpreter**~~ — **resolved
  (round 75)**: reference counting plus a generational cycle collector on
  both engines (the VM leaked every reference cycle). Lists, dicts,
  strings, functions, bound methods, instances and scopes are freed, cycles
  included; `__del__` runs once; `gc_collect()`/`gc_stats()`/`weakref()`.
  200k container literals: 598 MB → 11 MB. See `GC_NOTES.md`.
- ~~The VM has no tuple type~~ — **resolved (round 74)**: real tuples on both engines.
- ~~`len()` counts characters but `s[i]` / `s[a:b]` index bytes~~ — **resolved
  (round 74)**: indexing, slicing and `len` all count UTF-8 characters.
- ~~`1.+(2, 3)` evaluates to `none`~~ — **resolved (round 74)**: operators as members.
- ~~Integer `/` differs between engines~~ — **resolved (round 71)**: `/` is
  always true division (float), `//`/`\` are floor division (int) on both
  engines. See "Round 71 fixes" below.
- ~~Interpreter generators are still eager~~ — **resolved (round 75)**:
  generator bodies run on stackful coroutines (`NyCoro`/`NyGen`), lazily,
  with the whole protocol (send/throw/close, `yield from`, StopIteration.value)
  on both engines; generator expressions are lazy on both. See HANDOFF §0l.
  Still open there: a generator dropped mid-iteration is finalized when its
  loop/consumer ends or at program exit, not the moment its last reference
  goes (that needs the interpreter's reference counting).
- Video builtins are stubs (need ffmpeg).
- ~~`@property` doesn't work on the VM~~ — **resolved (round 74)**: VM class
  bodies run (properties with setters, static/class methods, decorators).
- ~~Reading a missing attribute gives `none`~~ — **ruled and done (round
  75)**: reading a missing attribute raises AttributeError and a missing
  dict key KeyError, as in Python, on both engines (so do `none.x`,
  `none[k]`, `none.m()`); absence is handled on purpose with `getattr(o, n,
  d)` / `hasattr` / `d.get(k, d)` / `k in d` / `o?.x` / `d?[k]` / `x ?? d`.
  Every library, the IDE and the tests were migrated (HANDOFF §0m).
- ~~A plain `x = ...` rebinds a global — to be ruled on~~ — **ruled (round
  75)**: kept. Inside a function a plain assignment rebinds the nearest
  existing binding (enclosing functions, then the module); if there is none
  it creates a local. `var`/`let`/`const` (equivalent, function-scoped)
  declare a local that shadows any outer name for the rest of that function
  from the point it runs; `global` names the module's variable, `nonlocal`
  the enclosing function's. for-loop targets, parameters, comprehension
  variables and `except ... as` are local declarations too. Round 85:
  Python-language source (.py, `# nython: python`, the ported lib modules)
  follows Python's rule instead - see "Round 85, part F".
- ~~Interpreter lambdas capture loop variables by value~~ — **resolved
  (round 76)**: lambdas close over their scope by reference, as `def` does
  (`[lambda: i for i in range(3)]` gives 2, 2, 2, as Python), and a lambda
  can call itself through the name it is assigned to.

## Session Workflow

1. **Read `HANDOFF.md`** — environment, traps, outstanding work.
2. Build (`rm -rf build && make cli && make`), copy the CLI binary to
   `./ny_test` (some GUI tests shell out to it — see HANDOFF §2). No SDL3
   install needed; `thirdparty/sdl3-stub/` is used automatically when no real
   SDL3 is found.
3. Run the full sweep on **both engines** before changing anything, so any
   failure afterwards is attributable. Grep the *output* for `N failed`, not
   just the exit code — see HANDOFF §2/§3.
4. Reproduce a defect minimally, trace it to source, fix **both engines
   together**, and add a test asserting values rather than termination.
5. Re-run the sweep and compare divergence *sets* against
   `/tmp/obuild/nython_orig`, not counts:
   `python3 tools/sweep.py --base /tmp/obuild/nython_orig` does both engines
   and prints regressions and fixes as sets. For IDE changes also run
   `python3 tools/ide_lint.py`, `python3 tools/ide_e2e.py` and
   `python3 tools/ide_memprobe.py --check`.
6. Package to `/mnt/user-data/outputs/`.
7. State plainly what was not done. A green suite that hides an unadopted module
   or a one-engine feature is worse than an honest gap.

## Bug fixes — GUI & IDE audit (multi-session)

### src/builtins/gui.cpp
- **`gui_get_error()` / `gui_sdl_version()` always returned `none`**: Root cause — the `evalCall` path in `NythonExecutor.hpp` only routes through `callBuiltin` when the function is registered in `registerBuiltins()`. Unregistered `gui_*` names evaluated to `NONE_VALUE` callee and fell through to `return NONE_VALUE` without ever calling `callBuiltin`/`dispatch_gui`. Fixed by registering `gui_get_error`, `gui_sdl_version`, `gui_create_window`, `gui_load_font`, `gui_measure_text`, `gui_load_image`, `gui_poll_events`, `gui_video_time`, `gui_video_duration` in `registerBuiltins()`. Also added `evalCall` fallback for underscore-prefixed module functions.
- **`ensure_sdl_for_window()`** — removed `SDL_HINT_RENDER_DRIVER "direct3d11"` pre-init hint that caused `SDL_CreateWindow` to silently fail on systems without D3D11.
- **`SDL_WINDOW_HIGH_PIXEL_DENSITY`** removed from window flags — caused `SDL_CreateWindow` to return NULL on some Windows 11 GPU drivers.
- **Software renderer fallback** added: if default renderer fails, tries `"software"` renderer.
- Added `gui_sdl_version()` builtin — returns SDL3 runtime version string (e.g. `"3.2.4"`).
- Added `examples/check_sdl.ny` — diagnostic script to verify SDL3 DLLs and runtime.
- **Removed `SDL_VIDEODRIVER` hint** that forced wayland/x11/offscreen on Windows, preventing window creation.
- **`SDL_WINDOW_HIGH_PIXEL_DENSITY`** flag added to all windows for proper HiDPI.
- **`SDL_HINT_RENDER_DRIVER`** set per-platform (direct3d11 on Windows, metal on macOS).
- **`SDL_Quit()`** called when last window destroyed.
- **`gui_draw_text`**: removed `if(text.empty()) return` guard that skipped space characters.
- **`gui_draw_line`**: fixed thickness — was always offsetting Y (broke vertical/diagonal lines). Now offsets perpendicular to the line direction using `(-dy/len, dx/len)`.
- **`gui_poll_events` wheel**: `ev.wheel.x/y` (scroll amount) was used as cursor position. Fixed to `ev.wheel.mouse_x/y` for position. Added `SDL_MOUSEWHEEL_FLIPPED` correction.
- **`gui_load_font`**: ignored bold/italic — all fonts loaded as regular. Now accepts 4 args `(family, size, bold, italic)`, tries bold-specific font files first, then calls `TTF_SetFontStyle` for synthesis.
- **Key names lowercase + normalised**: `SDL_GetKeyName` returns `"Return"`, `"Escape"`, `"Backspace"`, `"Up"` etc. All widgets expect lowercase `"enter"`, `"escape"`, `"backspace"`, `"up"`. Key names are now lowercased and normalised (`"return"→"enter"`, `"page up"→"pageup"`, etc.) — **keyboards were completely broken before this fix**.
- **`-DNYTHON_WITH_IDE=1`** added to both Release and Debug targets in `nython.cbp`.

### lib/gui.ny
- **`Font.load()` never called**: `Font.__init__` now auto-calls `self.load()`. Added `ensure_loaded()` lazy-retry for fonts built before SDL/TTF was ready. `Renderer.draw_text()` calls `font.ensure_loaded()` before use.
- **`Font.load()` ignored bold/italic**: now passes `self.bold, self.italic` to `gui_load_font`.
- **`"wheel"` vs `"scroll"` event mismatch**: C++ emits `"wheel"` but all 20+ widget scroll handlers check `"scroll"`. Fixed by normalising in `Window._process_event()` and `Window.run()`.
- **`ToastManager.__init__`**: required `window_w` arg but IDE called `ToastManager()` with no args → crash. Made `window_w` required but callers now pass `1600`.
- **`ToastManager.update()`**: `new_count` declared but never incremented → all toasts dropped every frame.
- **`ToastManager.show()`**: `self.toasts[self.count] = t` dict-style assignment on list. Changed to append.
- **`Widget.add_child()`**: `self.children[self.child_count] = widget` dict-style assignment on list. Fixed to append.
- **`Widget.remove_child()`**: `new_count` never incremented → child_count zeroed after any remove.
- **`Panel.add()`, `VBox.add()`, `HBox.add()`**: same dict-style index assignment bugs. All fixed to append.
- **`Card.handle_event()`**: no visibility guard — forwarded events to children even when hidden.
- **Per-frame Font allocations eliminated**: `Toast`, `Modal`/`Dialog`, `VideoPlayer`, `Image`, `ActivityBar` all cached fonts as instance attributes instead of constructing new Font objects every draw call.

### nython_ide.ny
- **`ToastManager(1600)`**: was `ToastManager()` — crash on `window_w` access.
- **Panel tab strip fonts**: `Font(...)` created every frame in `_draw_panel_tab_strip` → cached as `self._font_panel_tab/bold`.
- **Status bar fonts**: `Font(...)` created every frame in `_draw_status_bar` → cached as `self._font_status/bold`.

- **`enumerate(lst, start=N)` kwarg form fixed**: Root cause was two-part —
  (1) `NythonExecutor.hpp` kw_builtins set didn't include `"enumerate"`, so `start=` was silently dropped before reaching callBuiltin; (2) a duplicate `globals_["enumerate"]` in VirtualMachine.hpp (line ~4346) overwrote the correct version that had start-support. Both fixed: `enumerate` added to kw_builtins with `start` key extraction; both VM enumerate definitions updated with full positional + kwarg start support.
- **vm_audit27 added**: 84 tests covering the above plus *args/**kwargs, try/else, string .replace()/.count()/.join(), isinstance with inheritance, __repr__, callable classes (__call__), dict.items()/keys()/values(), chained comparisons, lambda multi-arg, map+filter, method chaining, sorted key=/reverse=, recursion, string %, dict.get(), `in` operator.

## Round 71 fixes (see `HANDOFF.md` §0b for full detail)

**Division, ruled**: `/` is always true division (float — `10 / 2 == 5.0`);
`//` and `\` are floor division (int — `10 // 2 == 10 \ 2 == 5`). This
resolves the "Integer `/` differs between engines" known limitation above —
it's no longer a divergence, the VM's `op_div()` was wrong and is fixed.

**Dead operators, now wired up on both engines** (verified with
`examples/vm_audit35.ny`, diffed interpreter-vs-VM):
- `instanceof` — alias for `is`.
- `===` / `!==` — strict equality/inequality (previously corrupted the VM
  stack as an unhandled NOP).
- `xor` / `^^` — logical xor (same previous VM stack corruption).
- `>>>=` — treated as `>>=` (Nython ints are arbitrary-width, no fixed sign
  bit to distinguish logical vs arithmetic shift).
- `~=` — bitwise-complement-assign: `x ~= y` means `x = ~y`.
- `++` / `--` postfix — now actually mutate on the VM (were a no-op there).
- `\` (RevDiv) — was unreachable at the lexer level; now floor-divides.

**New language constructs**:
- `enum Name: A, B, C` — members are ordinals (or explicit values); compiles
  to a bound name→value map on both engines.
- `namespace Name: ...` / `module Name: ...` (module is a pure alias) — now
  binds its own name on the interpreter (`ns.member` used to read `none`);
  now compiles on the VM at all (used to be a silently-dropped subtree).
- `interface Name: ...` + `class C implements Name` — interface now
  registers as a real type on both engines, so `implements` + `is`/
  `isinstance` chain-walking sees it (interpreter used to no-op interface
  declarations entirely; VM used to drop the subtree).
- `struct Point: x, y=0` — desugars at parse time to a class with a
  synthesized `__init__` that assigns each field via `self.field = field`.
- `new A()` / `new A` — construct an instance, distinct from `A` (the class
  value) and `A()` (call with no `new`, equivalent to `new A()` for a
  zero-arg constructor).

**Also fixed**: hex/octal/binary integer literals (`0xFF`/`0o17`/`0b1010`)
always evaluated to `0` on the VM (`std::stoll` stopping at the prefix
letter) — found incidentally, not part of the operator/keyword work above.

## Round 71b: IDE terminal command line

`nython_ide.ny`'s terminal panel now runs real commands instead of a
four-word stub. `lib/ide_commands.ny` (`:cmd` / `>expr` / `@agent`) and
`lib/ide_toolchain.ny` (the real popen-based compile/run bridge) are wired
into `NythonIDE.__init__`/`_term_run`. See `HANDOFF.md` §5.3 for the full
command list and what is still unverified (no headless keyboard injection
to exercise it end-to-end).

## Round 71c: operation-based undo and multi-cursor editing

Two more `HANDOFF.md` §5.3 modules wired into the shipped IDE:

- **`EditorBuffer` (`ide_editor.ny`) undo is now operation-based**, not a
  whole-document snapshot per keystroke. `insert_char`/`delete_char_back`/
  `insert_newline` record a handful of scalars and replay them through
  `_apply_inverse` (the same pop-apply-push technique `lib/gui_piecetable.
  ny`'s `PieceTable` demonstrates), instead of `nython_ide.ny` copying
  `buf.get_all_text()` before every character. Undo is now per-tab; `_redo()`
  (previously a hardcoded stub) actually works, bound to Ctrl+Y / Ctrl+Shift+Z.
- **Real multi-cursor editing** via `lib/ide_selection.ny`'s `SelectionModel`:
  Alt+Click / Ctrl+Alt+Down / Ctrl+Alt+Up add extra carets; typing/backspace/
  enter apply to all of them. The existing single-selection code is untouched.

See `HANDOFF.md` §5.3 for the full design rationale (why a full `PieceTable`
storage swap was rejected in favor of adopting its technique instead) and
documented limitations (multi-caret edits aren't one undo step; arrow keys
move only the primary caret).

## Round 72: nytorch gets real autograd, and a genuine VM closure bug

`lib/nytorch/autograd.ny` is new — a `Variable` class implementing actual
reverse-mode automatic differentiation (dynamic computation graph +
`.backward()` via reverse topological sort), scoped to scalars and 1D
tensors. Nothing in nytorch had this before; every optimizer in
`optimizers.ny` takes `grads` as an argument the caller must already have
computed by hand. `LinearVar` + `mse_loss` + `SGDVar` show it end to end —
`examples/vm_audit38.ny` trains one for 50 SGD steps and asserts the loss
collapses to `0.0`, verified against hand-derived AND numerical
(finite-difference) gradients on both engines.

Building it found two real bugs:
- **VM**: a closure stored in an instance attribute and invoked as
  `obj.attr()` (exactly the shape `out._backward_fn = _bw; ...;
  node._backward_fn()` uses) silently lost every captured variable —
  `vm_call_method`'s "bare FUNCTION held in an attribute" path called
  `exec_code(held.code, args, obj)` without `held.closure_env`, unlike every
  other call path. The interpreter never had this bug.
- **`activations.ny`**: `Tensor.relu()`/`.sigmoid()`/`.gelu()`/`.silu()`/
  `.swish()`/`.elu()`/`.softmax()` each call a bare global function of the
  *same name* as the method — which resolves back to the method itself, not
  the builtin (the interpreter's own `RecursionError` message names this
  exact gotcha). All seven were silently wrong on both engines; only
  `Tensor.tanh()` had already dodged it via its builtin's other name,
  `tanh_fn`.

Same round, follow-up: `LinearLayerVar`/`MLPVar`/`softmax_cross_entropy`/
`AdamVar` extend the engine to real multi-layer networks — `select()`/
`stack_vars()` stand in for a weight matrix nytorch doesn't have (n
independent `LinearVar` units combined into one vector), and
`examples/vm_audit39.ny` trains one on XOR (unsolvable by a single linear
layer) to loss 0.00046, byte-identical on both engines. See `HANDOFF.md`
§0c for full detail, including the init fix this needed and how it was
confirmed not to be a gradient bug first.

Also new: `lib/nytorch/agent_learn.ny`'s `CodingAgent` — an online-learning
agent built on the same autograd engine. Tokenises real Nython source with
the real keyword vocabulary, trains a small next-token-category model one
gradient step per adjacent pair (genuine online learning, not a deferred
batch retrain), and its perplexity on code it was never trained on
measurably improves after training on *different* code — real structural
generalisation, verified in `examples/vm_audit40.ny`. Building it surfaced
a real, quantified finding: `KnowledgeBase` is independently and
incompatibly defined **three times** inside `nytorch/` alone (plus a
fourth in `lib/aiagent.ny`) — import order silently picks whichever was
defined last, and a caller written against a different one gets `none`
back from every call instead of an error. Ten class names collide this way
across `nytorch/`. See `HANDOFF.md` §5.10 for the full list — not fixed
here, `agent_learn.ny` just doesn't add to it (`AgentKnowledge`, not
`KnowledgeBase`).

Final follow-up: real 2D matrix support. `Variable` gained optional
`rows`/`cols` shape metadata over its existing flat `.data`, and
`matmul`/`add_bias_row`/`select_row` are real batched matrix ops with
hand-verified backward rules — `LinearMatVar`/`MLPMatVar` are the
real-weight-matrix counterparts to `LinearLayerVar`/`MLPVar`, closing the
"real ND tensors... absent" gap as a pure Nython addition rather than a
native `tensor.cpp` change (too risky given ~15,000 existing lines depend
on the current representation). `examples/vm_audit41.ny` trains
`MLPMatVar([2,6,2])` on XOR with the whole batch going through each layer
as one matmul call, not four separate forward passes. Along the way, a
numerical-gradient-check false alarm (0.16 diff, traced to XOR's `(0,0)`
point landing exactly on relu's non-differentiable point at zero, given
zero-initialized bias) turned out not to be a bug — confirmed by printing
the pre-activations and by re-checking with inputs that avoid that one
coincidental point, which alone resolved it. See `HANDOFF.md` §0c for
the full trace.

## Round 73: the IDE to VS Code standard, verified by driving it

The shipped IDE was rewritten around VS Code's model and then exercised end to
end by a headless driver, which found and fixed real defects in the IDE, the
runtime and both engines. Full detail in `HANDOFF.md` §0d; the short list:

- **IDE**: command registry (~150 VS Code ids, chords, when-clauses) behind
  menus, palette, context menus, status bar and keys; Quick Input with `>`
  `:` `@` `#`; document model with dirty tracking and Save/Don't Save/Cancel;
  grouped undo (typing runs, typing over a selection, multi-caret edits,
  comment/move-line/indent conversions are one step each); text fields with
  a real caret and selection (`LineEdit`); per-file indentation detection,
  Spaces/Tabs picker and conversion, tabs rendered at tab stops; workspace
  file watching (explorer refresh, reload of clean editors, save-conflict
  dialog); Source Control on git with Myers gutter bars and a diff view; a
  record-and-replay debugger (breakpoints, step in/over/out, step back,
  reverse continue, variables, call stack, watch); Extensions = the lib
  catalog. The final newline is an empty last line, as in VS Code.
- **Verification**: `tools/ide_e2e.py` (scenarios through real input, plus a
  dead-click audit of every clickable in the editor, views and panels),
  `tools/ide_lint.py` (unknown members, reserved words, dead commands and
  click targets), `tools/ide_memprobe.py` (memory kept per frame/key/scroll).
- **Runtime, both engines**: one JSON codec (`include/NyJson.hpp`; the
  interpreter's was unescaped and flat); `print(a, b, sep=, end=)`;
  `list.pop(i)` (VM ignored `i`), `insert` with negative index; deep `==`/`!=`
  on the interpreter (nested lists were never equal, all maps were equal);
  `true == 1` on the VM; `map.clear()` (turned maps into lists); the uncaught
  exception is now in `--trace` recordings; `launch_ide` reports syntax
  errors instead of terminating; background jobs whose output ended in a
  newline never finished (os_exec strips it).
- **Memory** (IDE, per `ide_memprobe.py`): idle 3.45 → 0 KB/frame, typing
  787 → ~40 KB/key, scrolling 161 → ~7 KB/event, hover 40 → 0.

## Round 74: the OS layer (see `HANDOFF.md` §0f)

- **One implementation per os/io/time builtin, both engines.** The VM's own
  copies were deleted; it reaches the interpreter's through the bridge.
  Files: `src/builtins/os.cpp` (files, paths, env), `os_time.cpp`,
  `os_proc.cpp`; helpers in `include/builtins/os.hpp`; conventions in
  `include/NyRuntime.hpp`; the startup prelude (file objects, `open()`) in
  `include/NyPrelude.hpp`.
- Legacy names keep their return-value contract; the new `os_*` names raise
  typed errors (FileNotFoundError, IsADirectoryError, FileExistsError, ...)
  that the bridge turns into VM exceptions.
- **Builtin kwargs**: names in `kwmap_builtins` (evalCall) get their keyword
  arguments as one trailing map, as the VM's CALL_KW already did; read them
  with `nyos::Args`.
- New: `open()` file objects, `os_run(cmd, cwd=, env=, input=, timeout=)`
  (argv list = no shell), `os_spawn`/`os_poll`/`os_wait`/`os_kill`, `os_walk`,
  `os_glob`, `os_rmtree`/`os_copytree`/`os_move`, `os_stat`, `os_mkstemp`,
  path normpath/relpath/split/splitext/expanduser/..., `time_strftime`/
  `gmtime`/`strptime`/`time_iso`/`monotonic`/`time_ns`, `sys.argv`,
  `__name__`, `__file__`, `import os` / `time.time()` namespaces.
- Interpreter integers: `int()`, `//`, `//=`, `**=`, `abs()`, unary `-`, `~`
  no longer truncate to 32 bits.

## Round 74: threads, synchronisation and async (see `HANDOFF.md` §0g)

- One concurrency runtime for both engines: `include/NyConc.hpp`,
  `src/NyConc.cpp` (engine adapters: `threading.cpp`, `src/VMConc.cpp`).
- One process-wide GIL (FIFO ticket lock, 5 ms hand-over). It is off
  until the first thread starts. A due hand-over waits while the thread holds
  a Nython lock (at most one more interval) and happens right after its last
  unlock, and a released mutex wakes one waiter to compete for it instead of
  being handed to a thread still waiting for the GIL - no lock convoys
  (round 75; `thread_wait_count()` measures it). **Any native code that blocks must release
  it**: wrap the wait in `nyconc::GilRelease unlocked;` and touch no engine
  state inside it.
- `async def` / `await`; channels with `select`; futures, pools, task
  groups; `DeadlockError` / `LockOrderError` instead of hangs.

## Round 74: nytorch (see `HANDOFF.md` §0h)

- One tensor kernel library for both engines: `include/NyTensor.hpp`,
  `src/builtins/nytensor.cpp` (interpreter: `dispatch_nt` first in the
  callBuiltin chain; VM: `register_nt_natives()`). Tensors are flat lists
  plus a shape; float64; broadcasting, axis reductions, batched matmul,
  conv/pool/norm, seeded RNG, save/load v2.
- `lib/nytorch/`: Tensor + autograd (`tensor.ny`), Module/Sequential
  (`module.ny`), layers, losses, optimizers, data; every model class now
  computes (no random-output stubs).
- **One definition per class name under `lib/`**: `python3
  tools/ny_classcheck.py` fails on duplicates (a later same-named class
  silently replaces the earlier one). Run it after adding a class.

## Round 74: Python values and builtins (see `HANDOFF.md` §0i)

- Shared value libraries for both engines: `NyBigInt`, `NyStr`,
  `NyFormat`, `NyOrderedMap`, `builtins/pycore.cpp`.
- Dicts keep insertion order with typed keys; ints are exact at any size;
  one formatter (f-strings with specs, `format`, `str.format`, `%`);
  tuples; UTF-8 character indexing; IndexError/KeyError on out-of-range.
- Arithmetic on unsupported types raises TypeError (it used to give none /
  1). Reading a missing dict key raises KeyError since round 75 (§0m).
- VM natives receive keyword arguments as a trailing map marked
  `class_name "__kwargs__"` (`take_kwargs()`); OS builtins read the same
  map with `nyos::Args`.

## Round 74: the language engines (see `HANDOFF.md` §0j)

- **Exceptions are objects on both engines**: builtin exceptions are real
  classes (`ZeroDivisionError` is an `ArithmeticError`); typed `except`
  catches errors raised in called functions and by the runtime; an
  unmatched `except` passes the error on after `finally`; `with` passes
  `(type, value, tb)` to `__exit__` and a true return suppresses.
- **Errors that used to be silent**: undefined names raise NameError;
  calling a missing method raises AttributeError; a call that does not fit
  the parameters raises TypeError (Python's messages).
- **Classes**: C3 MRO over every base, `super()`, class bodies on the VM
  (`@property`/setter, `@staticmethod`/`@classmethod`), defaults evaluated at
  definition, the operator/object protocols (`__eq__` in containers,
  `__iter__`, `__radd__`, …), `__mro__`/`__bases__`.
- **VM name resolution is lexical** (it used to search every frame).
- **Syntax**: match patterns (`|`, guards, sequence/mapping/class/`as`),
  walrus in `if`/`while`, raw strings, general decorators, starred and
  nested unpacking, several `for`/`if` clauses in comprehensions, `@`.
- Divergence battery (286 programs, interpreter / VM / python3 all agree):
  87 at f284623 → 262 now.

## Round 75: real SDL3 and HiDPI (see `HANDOFF.md` §0n)

- **Real SDL3** builds (`tools/build_sdl3.sh`, `make BUILD=build-sdl
  NYTHON_SDL_STUB=0`) and passes the whole e2e suite on X11, at 1× and at
  200%; the test harness gives the real backend the stub's event scripts and
  display-list capture, plus real-pixel PNGs.
- **HiDPI, both of SDL3's models**: windows can be sized in layout units
  (`Window.layout_units`, `gui_create_window` flag 16) - the same workbench on
  a 200% Windows/X11 panel (twice the points) and a Retina Mac (twice the
  pixels per point). Draw at the window's display scale (`Window.scale()`,
  predicted by `gui_display_scale() * gui_display_density()`), not the
  content scale. `"scale"` events (`Window.on_scale`) report a move to a
  monitor of another scale; the IDE rebuilds its metrics and fonts.
- The e2e suite is scale-independent (`R()`/`D()` in `tools/ide_e2e.py`) and
  passes in full at 2× in both stub models.
- Legacy flat tensor ops follow NumPy's promotion rule: integer inputs stay
  integers through `+ - *`, dot, sum, max/min, abs/neg/sign, `relu`.

## Round 75: memory management on both engines (see `HANDOFF.md` §0k, `GC_NOTES.md`)

- **Interpreter**: exact reference counting (`Collectable::gc_rc`, counted by
  every `Value` copy through `TValue::o`) plus a generational cycle collector
  (trial deletion, `src/NyGC.cpp`). Strings, functions, bound methods and
  instances are heap objects (`include/NyHeap.hpp`) that erase their
  side-table entries when freed; scopes are counted (`CtxReaper` releases).
- **VM**: `shared_ptr` counts as before, plus a cycle collector over
  weak_ptr-registered containers (`src/VMGC.cpp`); deep chains are freed
  iteratively (a 30k-node list used to crash the VM when dropped).
- `__del__` runs once, at the next statement/instruction boundary, never
  inside a decrement; cyclic garbage is finalized first (PEP 442).
- Full collections also run when the heap has doubled since the last one
  (`mallinfo2`), then `malloc_trim`: memory stays within ~2x what is live.
- **A pointer kept outside a `Value` must hold a reference** (`nygc::incref`)
  or be erased when the object dies - a freed address is reused at once, and
  a stale entry then describes a different object. Collections run only at
  safe points; counts are touched only with the GIL held.
- Builtins (both engines): `gc_collect`, `gc_enable`/`gc_disable`/
  `gc_is_enabled`, `gc_set_threshold`/`gc_get_threshold`, `gc_stats`,
  `gc_live_objects`, `mem_rss_kb`, `mem_peak_rss_kb`, `weakref`.
- `make asan` → `build-asan/nython-cli` (ASan + UBSan + LSan).

## Round 75: lazy generators (see `HANDOFF.md` §0l)

- **Interpreter**: a generator function's body runs on a stackful coroutine
  (`include/NyCoro.hpp`, `src/NyCoro.cpp`: mmap'd 1 MB stacks committed as
  touched, guard page, pooled; x86-64/AArch64 register switch, ucontext
  elsewhere, pooled Windows fibers - tested under Wine only) driven by `src/NyGen.cpp`
  (`include/NyGen.hpp`); the hooks in `NythonExecutor.hpp` are small and
  marked `nygen`. `NY_GEN_STACK_KB` sets the stack size.
- **Both engines**: `send`/`throw`/`close` with GeneratorExit and finally at the
  paused yield; StopIteration.value; `yield from` delegates all four and
  evaluates to the subgenerator's return value; StopIteration escaping a body
  is RuntimeError; "generator already executing"; lazy generator expressions;
  `zip`/`map`/`filter`/`enumerate` over a generator and `iter()` are lazy
  (over lists too since round 78); new `islice` and `take(n, it)`;
  `any`/`all`/`next`/`in` stop early; `a, b = gen()` unpacks.
- **Rules**: a started generator is resumed only by the thread that started
  it (RuntimeError, both engines); a generator a `for` loop or a consuming
  builtin made itself is closed when that consumer is done (as CPython's
  reference counting would); every generator still paused at program end is
  closed, oldest first. The VM raises RecursionError at 1000 frames (it
  crashed with SIGSEGV at ~1400).

## Round 75: strict reads, optional chaining, declarations, suffix literals (see `HANDOFF.md` §0m)

- **Missing reads raise, on both engines**: `obj.missing` → AttributeError
  (instances, classes, none, dicts read with `.`, str/list/int/functions...),
  `d[missing]` → KeyError, `none[k]`/`5[0]` → TypeError, `none.m()` /
  `"s".nosuch()` → AttributeError, `none.x = v` → AttributeError. A builtin
  value's method read as a value is bound (`f = xs.append`), from one table
  both engines share (`include/NyMembers.hpp`).
- **Absence on purpose**: `getattr`/`hasattr`/`setattr`/`delattr` for every
  value, `d.get`/`setdefault`/`in`; `a?.b`, `a?.m(x)`, `a?[k]`, `a?.[k]`,
  `f?.(x)` (none when the receiver is none/undefined or the member is
  missing; the rest of the chain is skipped); `a ?? b`; `t ??= v`. The C
  ternary still parses (`c ? .5 : 1`, `c ? [1] : [2]`: `?[` is optional
  indexing only when glued to its receiver). AST: `OptChainNode`/`HoleNode`
  (`ASTNodes.hpp`); VM ops `JUMP_IF_NONE_KEEP`, `JUMP_IF_MISSING_KEEP`,
  `JUMP_IF_NOT_NONE_OR_POP`, `LOAD_ATTR_OPT`, `LOAD_SUBSCR_OPT`,
  `CHECK_MEMBER`, `DUP_TOP_TWO`.
- **`undefined`** is a value distinct from none on both engines (the VM
  compiled the literal to nothing); the runtime never produces it for
  absence. `??`/`?.` treat it as absent. `del x` unbinds `x` (NameError
  after).
- **Scope ruling**: plain assignment rebinds the nearest binding, `var`/
  `let`/`const` declare a local, `global x` creates/targets the module
  variable (`LOAD_GLOBAL_NAME`/`STORE_GLOBAL_NAME` on the VM).
- **Suffix literals** are ints when whole (`1k`, `2.5k`, `1.1k`), floats
  when fractional (`1m`), decided on the digits in the lexer.
- **Migration**: every read the libraries, the IDE and the tests made of a
  missing attribute/key was found with `NY_LENIENT_READS=log` (both engines,
  every example and test, the whole IDE e2e) plus two static scans, and fixed
  idiomatically (`.get`, `?.`, attributes initialised in `__init__`).
  `tools/ny_attrcheck.py` finds `self.x` reads of attributes set only lazily;
  `tools/ide_e2e.py` now fails on AttributeError/KeyError/NameError/TypeError
  or `[lenient-read]` in the IDE log.

## Round 76: the "Not done" lists closed (see `HANDOFF.md` §0o)

- **Static scope checks, both engines** (`src/NyScope.cpp`, run by
  `Parser::parse`): `const` is enforced (assign/augment/delete/redeclare/
  unpack/loop over it is a SyntaxError before the program runs);
  `nonlocal x` needs an enclosing function binding x; a walrus,
  `except ... as` and `with ... as` of a `global` name bind the module's.
- **Interpreter**: lambdas close over their scope by reference (self-
  recursion, Python's late binding; defaults evaluated when made);
  `print(a(), b())` evaluates every argument first; IndexError reads
  `list index out of range`.
- **Error columns**: every syntax error said column 2 (`Location::reset`
  ignored its column); tokens are located where they start, a column counts
  characters, and the caret is placed by characters.
- **Lazy iterators** print as Python's (`<zip object at ...>`), have no
  `send`/`throw`, and `isinstance(x, "generator")` is true for them; `type()`
  stays "generator" (Nython's dict is the type "map").
- **rwlock competitive succession**: a released lock wakes one writer heir
  or every reader, and is taken only by a running thread (6 writers x 3000:
  33,922 thread sleeps -> 144). New `rwlock_waiting_writers`.
- **Async tasks are coroutines** on their loop's thread (`NyCoro`), not OS
  threads: no thread per task (2000 tasks: 2002 threads -> 1), switches
  3-12x faster; a task blocking inside a generator relays out through it
  (`nyconc::relay_requested`/`relay_park`). The interpreter's per-thread
  state is swapped for threads and tasks (`InterpEngine::State`): a bare
  `raise` could re-raise another thread's exception.
- **Memory**: objects used as dict keys are freed (`nygc::KeyTable`, and in
  `VMGC.cpp`), cycles through keys included; a cycle through a suspended
  generator is collected, its finally blocks run first (both engines); bound
  builtin members are heap objects (`nyheap::BMember`); the old
  `GarbageCollector` and the unused `Evaluator.hpp` are removed;
  `mem_rss_kb` works on Windows.

## Round 77: bytes, the network stack, the CLI, Python compatibility (see `HANDOFF.md` §0p)

- **bytes/bytearray** (`include/NyBytes.hpp`), Python string escapes,
  builtin types as namespaces (`str.upper(s)`, `int.from_bytes`).
- **Signals**: `signal` module, SIGINT -> KeyboardInterrupt (status 130),
  handlers at safe points and inside blocking waits (PEP 475).
- **Network**: one non-blocking socket table (`src/builtins/net.cpp`) behind
  `lib/socket.ny`/`select`/`selectors`; TLS loaded at run time
  (`src/builtins/tls.cpp`, `lib/ssl.ny`); `lib/http/` (client, server,
  cookiejar), `lib/urllib/`, `lib/websocket.ny` (RFC 6455), hashlib/hmac/
  base64/secrets; network.ny, webserver.ny, sockets.ny, clientserver.ny are
  real. Blocking calls release the GIL; in async tasks they park the task
  (colorless I/O). `nython -m http.server` serves a directory.
- **Async**: `async with/for`, async generators, `lib/asyncio.ny`.
- **Modules**: `import name` runs a `.ny` file in its own scope (classes
  named `m.Class`), `from m import ...`, packages, NYTHONPATH. **Sets** are
  a real type; **math** is Python's module on both engines.
- **CLI** (`src/main.cpp`): `-c/-m/-i/-q/-u/-E/-`, `--vm` for every form,
  `--check`; the prompt shows reprs and keeps `_`; **SystemExit is real**
  (`exit()` raises it). `sys.stdin/stdout/stderr`; `print(*xs, file=,
  flush=)`; `lib/argparse.ny` is Python's algorithm with Python's help
  layout.
- **Python compatibility**: each execution of a class statement makes a
  new class (re-runs are `Name#n`, shown as Name); `[*a]`, `{**d}`,
  `[x, *y] = s`; annotations; `f"{x=}"`; slice objects reaching
  `__getitem__`; `eval`/`exec`/`compile`; complex numbers and `2j`;
  `object`; `__setattr__`/`__delattr__`; docstrings and `help()`;
  `locals/globals/vars/dir`; `**kwargs` in call order; `lib/collections.ny`
  (deque, Counter, defaultdict, OrderedDict, namedtuple, ChainMap).
- **Program input in the IDE**: `os_spawn(cmd, stdin=true)` +
  `os_proc_write`/`os_proc_close_stdin`; with `NY_INPUT_REQUEST` set a
  program announces each stdin read (`nyconc::INPUT_REQUEST_MARK` on
  stdout). Run shows the pending prompt with an input line in the Output
  panel (focus `"stdin"`), the Terminal forwards lines to a running
  command, Ctrl+D ends input.
- **Gotchas**: `C.__dict__` is a copy (an instance's is live since
  vm_audit85); a prelude name (`slice`, `object`,
  `complex`, `help`) shadows the old placeholder builtin of that name.
- **Classes** (vm_audit79): annotations are kept (`__annotations__`);
  `__new__`, `__init_subclass__` with class keywords, `__set_name__`,
  `__class_getitem__`, `__mro_entries__`, `list[int]`/`X | Y`;
  **metaclasses** (`type.__new__` adopts the class the statement built;
  M's dunders, methods and properties reach the class; `type(n, b, ns)`);
  `NotImplemented` and the reflected-operator protocol; full
  `__mro__`/`__bases__`, `__subclasses__()`. A module function stored as a
  class attribute is bound as a method (wrap it in `staticmethod`, as
  CPython's own code does).
- **`type(x)` gives type objects** (vm_audit80): `type(5) is int`,
  `type(obj) is its class`, `(5).__class__`; a type object `==` its name,
  Python's or the legacy one (`type(x) == "list"`, `"string"`, `"map"`), so
  old code keeps working - but `str(type(x))` is `"<class 'int'>"`. Use
  `typeof(x)` for Nython's name as a string. `int is int` is identity.
- **Classes and objects** (vm_audit86): each class statement its own class
  (`Name#n` for a second one); property/staticmethod/classmethod are objects
  (`C.__dict__["p"].fget`); type objects for None, functions, methods,
  builtins, generators and iterators (`type(f) is types.FunctionType`, still
  `== "function"`); a plain dict's methods (`get`, `keys`, `pop`...) win over
  its keys, other names still read keys.
- **Values and errors** (vm_audit87): `1 in 5` and `1 < "a"` raise
  TypeError; exceptions print and carry fields as CPython (`e.errno`,
  `e.filename` on native OSErrors; no legacy `e.msg` any more - use
  `str(e)` or `e.args`); `os.stat()` is an `os.stat_result`; `exec(src, ns)`
  runs with `ns` as live globals.
- **Class-machinery modules** (vm_audit74, 81-83): abc, numbers,
  collections.abc (collections is a package now), enum, dataclasses,
  typing (+ `check_type`), types, inspect (+ `signature_diff`), keyword,
  weakref, warnings (+ `deprecated`, `-W`), traceback, linecache, atexit.
  Engines: `f.__code__`/`__defaults__`/`__qualname__`, real tracebacks
  (`e.__traceback__`, `__context__`/`__cause__`, `sys.exc_info()`, Python's
  "Traceback (most recent call last):" before the `[Nython]`/`[VMError]`
  line), weakref callbacks, data descriptors, `__index__`, `__hash__ =
  None`, metaclass `__setattr__`, dunder names in `__dict__`, module scopes
  from a builtins snapshot.
- **Builtin subclasses, `__getattribute__`, `__dict__`, `__prepare__`**
  (vm_audit85): `class MyInt(int)` ... instances hold their value in the
  hidden field `__ny_payload__`; the prelude's mirror class of the type
  (`_NyB_int` ..., loaded on first need, `nyrt::builtin_mirror`) stands where
  the type is in the MRO; builtins are given the value except
  `nyrt::payload_transparent`'s. `__getattribute__` is dispatched once a
  class defines one; `obj.__dict__`/`vars(obj)` is a live
  `_NyInstanceDict`; `__prepare__`'s mapping gets each binding of the body
  through `__setitem__` (`Context::storeHook` / `CallFrame::prep_ns`).
  enum's `_EnumDict`, NamedTuple and namedtuple as real tuples use them.
- **Standard library** (vm_audit73, 75-78): json, random, datetime, time,
  io, string, textwrap, pprint, csv, statistics, fractions, struct,
  calendar, uuid, fnmatch, glob, shutil, tempfile, pathlib, subprocess,
  platform, getpass, logging, unittest, queue, itertools, functools,
  operator, heapq, bisect, copy, contextlib, re (a native engine with
  selective memoization - no catastrophic backtracking).
- **Python's syntax** (vm_audit84): Nython's extra keywords are soft - a
  keyword only where its construct starts (`new A()`, `var x`, `unless c:`),
  a name elsewhere (`new = old + 1`, `def f(ref):`, `print = log`); only
  elseif/super and the literals stay reserved (`keyword.nyhardkwlist`).
  A statement starting with `{` is a block only when it is not an
  expression; `x = 1, 2` and `return a, b` are tuples; unpacking checks
  counts; every augmented operator tries its in-place dunder; comparisons
  chain at one level; `except*` and ExceptionGroup (prelude); `\N{name}`
  escapes and `lib/unicodedata.ny` (`src/NyUniNames.cpp`).

## Round 78: lazy range, dict views, lazy builtins (see `HANDOFF.md` §0q)

- `range` is a type (the prelude's class, CPython's semantics, ints of any
  size); `d.keys()/values()/items()` are live `dict_keys`/`dict_values`/
  `dict_items` views (set operations on keys/items, `.mapping`, a
  RuntimeError when the dict changes size under an iterator - `for k in d`
  too); `zip`/`map`/`filter`/`enumerate`/`reversed` are lazy iterators over
  every iterable. Both engines make them natively and take native paths
  for 64-bit ranges and views (`include/NyRange.hpp`); `for i in range(n)`
  and `for k, v in d.items()` make no object at all (interpreter `evalFor`,
  VM opcode `FOR_PREP` and in-place loop iterators); `sum(range(...))` is
  O(1).
- **Porting**: a result that was indexed or kept as a list needs `list(...)`
  (`list(d.keys())[0]`, `list(zip(a, b))`). Nython's own `a..b`,
  `d.entries()`, the flat `keys(d)`/`values(d)`/`items(d)` stay lists, and
  the flat natives (`random_sample`, `json_encode`...) still take a range or
  view as its list (`nyrt::takes_range_objects`).

## Round 78: frames, weak references, coroutine objects (see `HANDOFF.md` §0q)

- **Frame objects, made only when asked for** (`sys._getframe`, inspect,
  traceback, `tb_frame`, `gi_frame`): the prelude's `_NyFrame`, kept in the
  frame's record (`PyFrame::fobj` / `CallFrame::fobj`); live `f_locals` /
  `f_lineno` / `f_back` while the call runs, the last ones after. logging's
  `%(funcName)s`/`%(lineno)d`/stack_info come from them.
- **Weak references** to functions, bound methods, classes, sets,
  frozensets and builtin-subclass instances (VM functions carry an identity
  cell in `VMVal::iter`).
- **Coroutine objects**: an async def call gives `_NyCoroutine`
  (`coroutine`) over the runtime's handle; `send`/`throw`/`close` drive it
  by hand (`async_coro_drive` in NyConc.cpp), `__await__` generators are
  run (`_ny_drive_await`), unawaited ones warn. Async generators give
  `async_generator` objects with awaitable asend/athrow/aclose.

## Round 78: the data-model gaps (see `HANDOFF.md` §0q3)

- **Parser, both engines**: `f(x := 1)` is positional; **name mangling**
  (`__name` in a class body is `_Class__name`, CPython's `_Py_Mangle`,
  `Parser::mangle_stack_`); `class C(*bases)`; `{x}` alone is a set
  display; `return`/`break`/`continue` in `except*` are SyntaxErrors.
- **Every class-body function is a method** whatever its first parameter
  is called (VM `VMCode::bind_first`); `__new__` implicitly static,
  `__init_subclass__`/`__class_getitem__` implicitly class methods.
- **`super(...)` is a proxy value**; the legacy `super(args)` constructor
  shorthand and the VM's bare `super()` statement are gone.
- Calling a non-callable is a TypeError; builtin values' dunders are
  values (`(5).__add__("x")` is NotImplemented, `_NyV_int`/`_NyV_float`);
  `f.__call__`; `type(module)` is `types.ModuleType`; data descriptors
  win over instance fields; objects with `__hash__` are compared with
  `__eq__` among same-hash keys; `__str__`/`__len__`/`__bool__`/
  `__hash__`/`__iter__` results are checked; `object()` takes no
  attributes.

## Round 79: tracing, debugging, profiling (see `HANDOFF.md` §0r3)

- `sys.settrace`/`setprofile` (and `threading.`'s) on both engines with
  CPython's events; unused they cost one thread-local byte test
  (`nytrace::t_hooks`, `include/NyPyTrace.hpp`) per statement/instruction
  and call. **Any new hot path must keep it at one test.**
- exec/eval code runs in a frame of its own on the interpreter too; elif and
  except clauses carry their own line; classes have `__qualname__`;
  `frame.f_locals` writes through (PEP 667).
- `lib/`: bdb, pdb (`breakpoint()`, `PYTHONBREAKPOINT`), cProfile, profile,
  pstats, timeit, trace, cmd, code, codeop, reprlib.
- The IDE debugger answers "Why does x have this value?" / "Why didn't this
  line run?" (dynamic slicing over `--trace` + `text_defuse`).

## Round 79: binary data and serialization (see `HANDOFF.md` §0r)

- **zlib without a system zlib**: `src/builtins/nyzlib.cpp` (inflate,
  deflate after zlib's algorithm, crc32/adler32), reached through the
  hashing bridge (`_zlib_*`); `lib/zlib.ny` is Python's API.
  `zlib.compress_optimal()` is Nython's opt-in Zopfli-style optimal parse.
- `lib/`: binascii, gzip, zipfile, tarfile, pickle (byte-identical to
  CPython for builtin values, protocols 0-5), copyreg, array.
- `__slots__` (the prelude's lazily loaded `#@ slots` chunk: member
  descriptors, dictless instances) and `obj.__class__ = Other` (CPython's
  layout errors) on both engines; `object.__reduce_ex__`/`__getstate__`.
- Prelude mirror chunks run in the program's globals: call builtins there
  through names a program cannot rebind (`_ny_b_list`, ...).

## Round 79: text formats and utilities (see `HANDOFF.md` §0r2)

- `lib/`: decimal, difflib (+ Nython-only patience/histogram diffs),
  shlex, configparser, tomllib (+ `dumps`), html, xml (`xml.parsers.expat`
  is written in Nython), ipaddress, graphlib, contextvars, concurrent.futures,
  zoneinfo, mimetypes. Most are CPython's pure-Python code, adapted.
- **Modules are live namespaces** (both engines): `mod.x = v` is seen by the
  module's own code, a module's `global` rebinding by its importers.
- contextvars: each asyncio task starts in a copy of its creator's context
  (`Task::ctx_data` in `src/NyConc.cpp`).
- Lexer: `"a" f"{x}"` concatenates; comment-only lines never open/close a
  block; `x--y` is `x - (-y)`. str methods take keyword arguments.

## Round 80: the correctness gaps (see `HANDOFF.md` §0s)

- **`sys.modules`** is the engines' registry as a real dict (import asks it
  first; `del sys.modules[m]` reloads; an object put there is what `import`
  binds); `__import__`; **`lib/importlib/`** (import_module, reload, util,
  machinery, abc, resources), `lib/pkgutil.ny`, `lib/runpy.ny`; `sys.path`
  is searched; modules get
  `__package__`/`__path__`; **relative imports** (`from . import a`, `from
  ..m import x`: the parser keeps the dots, the engines resolve them against
  `__package__`).
- **sys**: `version_info` (3.12, the language level; Nython's own version is
  `sys.implementation.version`), `hash_info`, `float_info`, `int_info`,
  `flags`, `get/setrecursionlimit` (one limit, `nyrt::recursion_limit`),
  `getsizeof`, `intern`, `get/setswitchinterval` (the GIL's, settable),
  `prefix`...; `__debug__`; **`-O`** drops asserts. **`sys.excepthook`**: a
  program's own hook reports an uncaught exception instead of the engines
  (the prelude's `_ny_format_uncaught` gives None, then nothing more is
  printed).
- **object's members reach every class** (`P.__eq__`, `Base.__init__(self)`
  with no `__init__` in Base): looked for only where a class lookup failed
  (`objectMember` / `object_member`; the prelude's `_NyObjectExtra` holds
  the ones object's body must not, or every class would seem to define
  `__eq__`/`__hash__`/`__repr__`).
- **`except <expression>:`** (the parser lowers such clauses onto the
  prelude's `_ny_exc_match`); a name bound to a tuple of classes works too.
- **Prelude code resolves the real builtins** whatever a program rebinds
  (`list = 5` at top level): the interpreter's prelude runs in
  `prelude_ctx_`, the VM's code is tagged `VMCode::prelude_code` and does not
  see the main frame.
- **`${...}`** interpolates in Nython source only: never in raw strings,
  bytes, f-strings, nor in quoted strings of a `.py` file, a `# nython:
  module` library module or a file marked `# nython: python`.
- `os.environ` writes through (putenv/unsetenv); `threading._register_atexit`
  (ThreadPoolExecutor uses it); `str.maketrans`/`translate`; numeric keys
  agree across int/float/Fraction/Decimal; `dataclass(slots=True)` rebuilds
  the class; ImportError/AttributeError/NameError `name=` fields; two
  interpreter segfaults fixed (classmethod(GenericAlias) as
  `__class_getitem__`, a builtin's bound method as a class attribute).

## Round 80: the OS layer, codecs, multiprocessing (see `HANDOFF.md` §0s2)

- The rest of Python's os is a lazily loaded prelude chunk (`#@ os`) plus
  native `src/builtins/os_fd.cpp`: fspath/PathLike, scandir, real file
  descriptors, ids, chown/mkfifo, the path constants; posixpath/ntpath/
  genericpath/stat/pwd/grp in `lib/`. One os module per program.
- One codec table for `str.encode`/`bytes.decode` and `lib/codecs.ny`
  (`include/NyCodecs.hpp`): every error handler, cp437/cp1252/utf-16/32,
  idna/punycode, the bytes codecs.
- `lib/multiprocessing/` (spawn only; locks through a lock server, shared
  memory by mmap/CreateFileMapping, a work-stealing Pool);
  ProcessPoolExecutor sends pickle.

## Round 80: a specializing VM (see `HANDOFF.md` §0s3)

- The VM quickens (PEP 659 / Brunthaler 2010): generic instructions
  rewrite themselves into specialized forms with inline caches and
  deoptimize on a failed guard; polymorphic caches at call/store sites;
  invalidation by one process-wide type epoch. 3.15x faster
  (`python3 tools/bench/run.py`). `NY_QUICKEN=0` turns it off.
- **Write VM class tables only through their wrappers** (`class_vars_`'s
  `find_mut`/`all_mut`/`operator[]`, `EpochMap`/`EpochSet`/`EpochCache`/
  `EpochFlag`), or caches go stale. `VMVal` is not an aggregate.
- `call_stack_` is a `FrameStack` (frames reused); exceptions inside the
  run loop travel without a C++ throw (`fast_exc_pending`).

## Round 81: live debugging and the Profile view (see `HANDOFF.md` §0t3)

- **`nython [--vm] --debug-port N file.ny`** runs the program under
  `lib/ide_debugserver.ny` (`DebugServer(bdb.Bdb)`): a local socket, the
  Debug Adapter Protocol's framing and messages (breakpoints with
  conditions/hit counts/log messages, continue/next/stepIn/stepOut, pause
  from the socket thread, stackTrace/scopes/variables by reference,
  evaluate, setVariable, raised/uncaught exceptions, exceptionInfo). The
  program's stdin/stdout/argv stay its own. `-m ide_debugserver --connect
  H:P` calls a listening client instead.
- **Step back on a live program**: the trace function keeps the last 2000
  statements (`--ring N`, `--no-ring`) as `--trace` events; `stepBack`,
  `reverseContinue`, `nython/seek` replay them (lib/ide_debugger.ny's
  `DebugSession.load_lines`) and `nython/whyValue` / `nython/whyNot` run the
  round-79 slicer over them. Containers are rendered when the history is
  read (the ring keeps each step's bindings, not copies).
- The trace function's hot path reads the frame through `_ny_frame_sync`
  (f_lineno / f_locals' native layer) and takes the file and function from
  the call event; the server writes module variables through the namespace
  the program was exec'd in (or the module object) - written when
  `f_globals`/`globals()` were copies; they are live views since part A.
- **IDE**: `ide_live.ny` (`IDELive`, between IDETools and NythonIDE) - Run
  with Live Debugging (Alt+F5), Pause (F6), the expandable Variables tree,
  Set Value (double-click), exception-breakpoint checkboxes; and the PROFILE
  panel: `-m cProfile --stacks` read by `lib/ide_profile.ny`, a sortable
  table, callers/callees, an icicle flame graph.
- **cProfile `stacks=True` / `--stacks`** (Nython's addition) keeps the
  calling context tree; `dump_stats` appends it as a `{"cct": ...}` line that
  `pstats` skips.

## Round 81: the semantic gaps round 80 left (see `HANDOFF.md` §0t)

- `except E as e:` unbinds `e` when the clause ends (both engines).
- `globals()` is the module's live namespace (the prelude's `_NyGlobalsDict`
  view: `globals()["x"] = 1` binds x; `globals() is globals()`), and so are
  `locals()`/`vars()` at module level, `vars(module)`, `f.__globals__`;
  `sys.modules["__main__"]` binds globals on setattr; `exec(src, globals())`
  runs in that module; a dict subclass as exec's namespace, or any mapping
  as its locals, gets the bindings through its `__setitem__`. `import
  builtins` is lib/builtins.ny whatever sits beside the script.
- Modules have `__spec__`/`__loader__` (made when first read); the import
  statement honours `sys.meta_path` and `sys.path_hooks` (a program's own
  finders only - the default entries stand for the native search).
- `P(1)` for a class without `__init__`/`__new__` is "P() takes no
  arguments"; object's `__init__`/`__new__` given arguments raise as
  CPython's. The default repr is `<__main__.P object at 0x...>`.
- A trace function can set `frame.f_lineno` (pdb's `jump`); `f.__code__ is
  frame.f_code`.
- Lists iterate live on the VM (no copy per loop); the interpreter's loop
  sees appends.
- Deep recursion runs on extension stacks past a thread's own stack:
  `sys.setrecursionlimit(5000)` then 3000 frames works on both engines.
- `sys.getrefcount`, `sys.stdlib_module_names`, `sys.displayhook` (the
  prompt honours a program's own), `-OO`.
- Also: `frame.f_globals` is the live globals() view; a set changed in size
  during a loop raises "Set changed size during iteration"; functions show
  as `<function Qualname at 0x...>`; `__class__` in a method is its class.

## Round 81: a self-optimizing interpreter (see `HANDOFF.md` §0t2)

- The tree-walking interpreter's nodes keep what they observed (Würthinger
  et al., DLS 2012): literal values, operator codes, a name's depth and slot
  (tried first, the scopes before it still searched), a field's slot, plain
  calls with the arguments on the C++ stack, polymorphic inline caches for
  method calls and attribute stores on instances and for class attributes,
  a builtin value's own methods straight from its table; `return`/`break`
  through `try`/`with` set the pending flag instead of throwing. 3.09x faster
  (`python3 tools/bench/run.py --engine interp`). `NY_ASTSPEC=0` turns it off.
- **Anything that changes a class calls `specInvalidate()`** (the epoch the
  caches are valid for): writes to `class_vars_`, `class_ctx_map_`,
  `mro_cache_`, `slot_flags_`, function kind tags, hook caches. A new step
  before the class walk or a builtin kind's method table in `getAttrValue` /
  `callMethod` / `evalCall` must be mirrored in the fast path that skips it.
- A `Value` has no `Token` any more (`Value::token_default()`); heap objects
  carry kind flags (`nygc::F_KSTR/F_KINST/F_KFUNC/F_KCONT`) that
  `heapKind`/`contOf` read instead of the side tables.

## Round 82: NyxAI, a programming agent (see `HANDOFF.md` §0u)

- `lib/aiagent.ny`'s **`NyxAgent`** answers from the workspace's code -
  offline, deterministic, no model: `ask` (BM25F retrieval with cited
  file:line snippets), `explain` (facts, call graph, inferences), `test`
  (writes and runs a unittest module: boundary/random inputs in a child
  process, doctests, shrunk counterexamples), `doc` (Args/Returns/Raises from
  the facts), `review` (10 rules that analyse the program) and `fix` (the
  mechanical fixes as a diff). The parts are `lib/nyxai/` (facts, index,
  rules, review, testgen, docgen - `# nython: module` files); the round-72
  class names (NyxAI, CodeKnowledgeBase, ReasoningEngine, GitHubLearner ...)
  work on them.
- **`ny_facts(source)`** (`src/builtins/text.cpp`): per-function facts from
  the real parser - parameters (kinds, defaults, annotations), returns,
  raises, calls, reads/writes, globals, except clauses, McCabe complexity,
  fall-off-the-end; classes, imports, unreachable code, bare excepts,
  `== None`.
- **Completion**: `lib/nytorch/agent_learn.ny`'s `CompletionRanker` (an
  online n-gram + cache model with the round-72 category MLP) re-ranks the
  IDE's completion list once the agent has indexed the workspace.
- **IDE** (`ide_agent.ny`, `IDEAgent` between IDELive and NythonIDE):
  `@ask/@explain/@test/@doc/@review/@fix` in the Terminal, "Agent: ..." in
  the palette, the AGENT view (links, Apply/Discard for a fix or a
  docstring); e2e `agent`.
- `nython -m unittest test_x` runs a test module (`lib/unittest.ny`).

## Round 82: asyncio's missing half (see `HANDOFF.md` §0u2)

- `lib/asyncio/` is a package (`__init__.ny` + re-exporting submodules:
  `asyncio.subprocess`, `events`, `protocols`, `transports`, `streams`, ...).
- **An event loop object is a persistent native loop** (`async_loop_new`,
  `async_loop_run/stop/close/spawn/call` in `src/NyConc.cpp`): callbacks and
  tasks can be put on it before it runs and from any thread; runs leave what
  is unfinished for the next one; `stop()` ends a run after the ready batch.
  A `call_soon` callback is one *ephemeral* native task (freed once run).
- Transports read in a task that parks on the reactor and write
  non-blocking with a buffer and a writer task (flow control at the
  high/low water marks); streams are CPython's code over
  `StreamReaderProtocol`. Subprocess pipes are waited for on the reactor
  (`os_proc_fds`); on Windows they are polled. Signals: a Nython handler
  schedules the loop callback. TLS: the socket is wrapped by `lib/ssl.ny`.
- **Write internal tasks with `_spawn_internal`** (detached: freed when
  done) and never call `task_done`/`task_cancel` on their handles - use
  `_cancel_handle`. A Task object detaches its native task when collected.
- Engine fixes found on the way: the GC sampled the heap (mallinfo2) at
  every safe point - many suspended tasks were quadratic (NyGC/VMGC); the
  VM's `break`/`continue` out of an except clause left the exception "being
  handled" (an endless `__context__` chain); a finished task now lets go of
  its coroutine's arguments.

## Round 83, part A: Python's language-tooling modules (see `HANDOFF.md` §0v2)

- `lib/`: ast, token, tokenize, symtable, dis, opcode, marshal,
  pickletools, pydoc, pyclbr, tabnanny, py_compile, compileall,
  modulefinder, this, antigravity.
- **`ast.parse` is the real parser's tree**: `_ny_ast` (text.cpp,
  `AstExporter`) runs `Parser::parseAst` in *ast mode* (`ast_mode_`:
  Python's shape where the parser would desugar - `PyAstNode` -, spans per
  node in `ast_spans_`/`ast_outer_`, no mangling or scope checks).
  **Anything new the parser desugars needs its ast-mode branch** or
  ast.parse shows Nython's lowering. `compile(tree, ...)` on both engines
  goes to the prelude's `_ny_compile_ast` (the tree's unparsed source, each
  statement on its tree's line).
- **Tokens carry an end** (`Token::end_row/end_col`) and a multi-line
  string token is located at its first line (statement lines, tracebacks,
  line events and `--trace` of a docstring or a multi-line string
  statement were its last line).
- **`dis`/`opcode` describe Nython's VM bytecode** (`_ny_vm_code(f |
  source | code, adaptive)` on both engines; `_ny_vm_code(None)` the
  instruction set; offsets are instruction indexes); `dis(f,
  adaptive=True)` on the VM shows the quickened instructions.
- Engine fixes found on the way: a bound method stored in a class stays
  bound (interpreter); a type word bound to something else (a parameter
  `object`) is that value in `is` (both); `float.fromhex` without `0x`
  (both); a prelude function's plain assignment rebinds a program global
  of that name on the interpreter - **always `var` in prelude functions**
  (`_NyModuleType.__repr__` clobbered a program's `f`).
- `python3.12 tools/gen_vm_audit108.py` regenerates examples/vm_audit108.ny
  from CPython 3.12's values.

## Round 82 follow-ups (see `HANDOFF.md` §0u4, §0u5)

- `import name` also finds `name.py` / `name/__init__.py`, after every
  directory's `.ny` (`nyrt::module_exts`); quoted imports are also looked
  for in the library directories and the installation's root.
- **`threading.Lock` is Python's ownerless lock** (`pylock_create`): another
  thread may release it; it is outside DeadlockError/LockOrderError
  checking. `mutex_create` keeps Nython's owned, checked mutex.
- In an asyncio task, threading's ident/current_thread/local are the loop
  thread's (`thread_os_id()`); `thread_id()` is the task's record.
- `lib/gc.ny`, `lib/_thread.ny`; `f.fileno()` is the OS descriptor.

## Round 82, part A: the interpreter's remaining costs (see `HANDOFF.md` §0u3)

- **Python exceptions travel by the pending flag** on the interpreter
  (`FlowState::pending == kPendExc`, the string in `FlowState::exc` -
  CPython's error indicator): a `raise`, an `assert`, and the KeyError /
  IndexError / AttributeError / ZeroDivisionError / a builtin's error
  raised under an evaluator that checks the flag (`evalP`, the `pend`
  argument of `evalNode` and the evaluators it dispatches to) go back to
  the `try` without a C++ throw. A statement may leave by it where a
  return may (`canPend`: the function's own statements); a frame hands it
  on by the flag only when its call site asked (`runFunctionBody(pend)`).
  Everything else (builtins calling back, generator bodies, threads,
  `exec`, the prelude's callbacks) still throws. The exceptions benchmark:
  4.9G -> 1.1G instructions, 3x faster.
- **Rules**: an evaluator given `pend` must check `raisedBy(v)` right
  after each child it evaluated with `pend` and return before doing
  anything else, and must **return None whenever it leaves an exception
  pending** (`raisedBy` reads the flag only for a None result, CPython's
  NULL-then-`PyErr_Occurred()`); a construct that runs user code while a
  flag is set takes it out first (`takeExc`) and puts it back (`pendExc`);
  code that evaluates statements in a caller's scope (`exec`, `lang_eval`)
  runs under `SuspendFast`. `flow()` reads a constant-initialized
  per-thread pointer (`t_flow_`): never put a `thread_local` with a
  constructor in a hot inline function (its guard and constructor land at
  every use, and GCC stopped inlining `pendingSet` over it).
- `for a, b in enumerate(...)` / `zip(...)` bind the targets from the
  iterator's parts (no tuple per step); a for statement's targets are
  unpacked as Python does on both engines (exactly that many values,
  CPython's ValueError; objects and strings iterated) - the VM's
  `UNPACK_SEQ` has a strict form (`kUnpackStrict`).
- Startup: the parser reads tokens by reference (`Parser::token()` /
  `ILexer` / `IParser` return `const Token&`; `Parser`/`Lexer` are
  `final`), the keyword tables are walked by reference, the VM and its
  builtin bridge share one parse of the prelude
  (`VirtualMachine::shared_prelude_ast`): `-c pass` 2.5x (interpreter) and
  4x (VM) fewer instructions.

## Round 83, part B: system and command-line modules (see `HANDOFF.md` §0v)

- `lib/`: errno, fcntl, termios, tty, pty, resource, syslog, mmap,
  faulthandler, tracemalloc, locale, gettext, getopt, optparse, fileinput,
  filecmp, sched, cmath, colorsys, readline, rlcompleter, site,
  sysconfig, webbrowser, zipimport, zipapp, encodings (a package),
  stringprep, bz2, lzma. POSIX-only ones raise ModuleNotFoundError on
  Windows. `os.fork/forkpty/openpty/login_tty/waitpid/W*/exec*/_exit`.
- Natives behind one entry point (`include/builtins/sysmods.hpp`):
  `nysysmods.cpp` (errno table, constants, fcntl/termios/pty/resource/
  syslog/locale calls), `nymmap.cpp`, `nybz2.cpp` (bzip2 byte-identical to
  libbz2), `nylzma.cpp` (liblzma by dlopen, else a native .xz/.lzma
  decoder; `NY_NO_LIBLZMA=1`), `nycmath.cpp`, `nyfault.cpp`
  (faulthandler's async-signal-safe dumps over `nyconc::Engine::
  walk_frames`; tracemalloc via replaced `operator new/delete`, one byte
  test when off), `nyreadline.cpp` (readline over the prompt's editor).
- **The process keeps LC_NUMERIC "C"** whatever a program's setlocale says
  (the engines format floats with the C library).
- `nython app.pyz` / `nython dir` runs its `__main__` (zipimport's
  `_run_main`); `module.__dict__` is the live `vars(module)` (both engines).
- Gotcha: both engines are built in either mode (the interpreter's host
  object is a VirtualMachine), so "which engine runs" is told by which one
  has frames (`nyfault.cpp`), not by the runner pointer.

## Round 83, part C: sqlite3, email, the mail/network protocols, data formats (see `HANDOFF.md` §0v3)

- **`sqlite3`** over libsqlite3 loaded at run time (`src/builtins/nysqlite.cpp`,
  natives `_sql_*`; `NY_LIBSQLITE3`; ImportError naming the library when it is
  absent): `lib/_sqlite3.ny` is CPython's C module written in Nython (the whole
  DB-API, transactions as 3.12 - `autocommit=` too -, user functions/
  aggregates/window functions/collations, authorizer/progress/trace, Row,
  Blob, backup, serialize, adapters/converters, CPython's messages);
  `lib/sqlite3/` is CPython's package. **SQLite's callbacks never call into an
  engine**: a connection's SQLite calls run on a NyCoro coroutine that a
  callback suspends; the native returns the request, `_sqlite3.ny` calls the
  function as ordinary Nython code and resumes it (`_sql_resume`). **Every
  SQLite call that can take a connection's mutex runs with the GIL released**
  (`nogil(...)`): a thread paused in a callback holds that mutex while it
  needs the GIL. Cursors take statements out of the cache and give them back
  once reset (Nython's GIL can change hands between lookup and step).
- `dbm` (3.13's: dbm.sqlite3, dbm.dumb, whichdb), `shelve`.
- **`email`** (CPython 3.12's package, file for file), `quopri`, `uu`,
  `mailbox`, `mailcap`; `smtplib`, `poplib`, `imaplib`, `ftplib`,
  `telnetlib`, `xmlrpc`, `wsgiref`, `cgi`, `cgitb`, `netrc`; `plistlib`;
  `audioop` (the C module in Nython), `wave`, `aifc`, `sunau`, `chunk`,
  `sndhdr`, `imghdr` - outputs byte-identical to CPython 3.12's.
- Engines (both): a class with a `__new__` of its own does not get Nython's
  `def init` constructor alias (Python classes use `init` as an ordinary
  method); a module that is not found is not marked imported (a second
  `try: import m` bound nothing); `float(b"1.5")`. VM: builtin methods of
  list/set/dict subclasses store a builtin-subclass argument as given.
- Ported CPython modules that use `errno`/`locale`/`tokenize`/`ast`/`pydoc`
  do so when present; `sys.audit` is called only where the runtime has it.

## Round 83: ctypes, type's own members (see `HANDOFF.md` §0v4)

- **`ctypes`** (`lib/ctypes/` + `util`, `wintypes`; natives `_ffi_*` in
  `src/builtins/ffi.cpp`): CPython's object model - every instance is a view
  of native memory (`_b_addr`, `_b_base_`, `_objects`); simple types with
  CPython's aliases, Structure/Union (bit fields as GCC lays them out, MSVC's
  rule on Windows; `_pack_`, `_anonymous_`, byte order), arrays (`T * n`),
  pointers, `cast`/`byref`/`memmove`/`string_at`, CDLL/PyDLL (WinDLL/OleDLL),
  function pointers with `restype`/`argtypes`/`errcheck`, structures by
  value, `CFUNCTYPE` callbacks, `use_errno`.
- **Calls go through libffi loaded at run time**; without it a built-in
  caller relies on the calling conventions' separate integer/float register
  files (SysV x86-64/AArch64: one prototype for every scalar signature,
  variadic too; Win64: one per int/float mask of four arguments; i686 stack
  words) and pools of callback trampolines. `NY_FFI_NO_LIBFFI=1` forces it;
  `_ffi_backend()` says which runs.
- **`nyconc::register_extension(name, handler)`** adds a native to both
  engines through the concurrency runtime's dispatcher (`Args::is_bytes/
  as_bytes`, `Ret::bytes()`, `Engine::unbox_num`); a native that calls back
  into an engine from a thread that released the GIL re-takes it with
  `nyconc::GilReacquire`.
- `type.__new__/__init__/__call__/__setattr__/__delattr__/__getattribute__/
  __prepare__/mro/__subclasses__/__instancecheck__/__subclasscheck__` read
  from the builtin type (`nyrt::type_own_member` → the prelude's
  `_ny_type_m_*`). On the VM `type` is a NATIVE value (`__native__:type`).
- A metaclass's arithmetic/bitwise operators apply to its classes (`C * 3`).
- The parser no longer rewrites `sizeof(x)` to `len(x)`: the builtin
  `sizeof` is an alias of `len`, a program's own `sizeof` is called.

## Round 84, part 0: the semantic gaps rounds 82-83 found (see `HANDOFF.md` §0w)

- **True/False/None follow the program's language**: `True`/`None` when the
  main program is a `.py` file or marked `# nython: python`, Nython's
  `true`/`none` otherwise (`NYTHON_SPELLING=python|nython` overrides; one
  setting per process, `nypy::python_spelling()` in NyFormat.hpp). Code
  that compares `str(flag)` with a spelling should compare the values.
- `sys.audit`/`sys.addaudithook` (PEP 578): exec/compile/import/open/
  builtins.input from the runtime, the library modules' own. **An engine
  audit point tests `nyrt::audit_on()` first** (one byte) and calls the
  prelude's `_ny_audit_fire` only then.
- Builtins' `__doc__` are CPython's (`lib/_nydocs.ny`, generated by
  `tools/gen_builtin_docs.py`, imported on first use); BaseException's
  `__init__/__str__/__repr__` are values (`_NyExcExtra`); an instance's
  `__module__`/`__weakref__`; "module 'm' has no attribute 'x'".
- A finally body run while an exception propagates sees it (exc_info, bare
  raise, `__context__`; VM opcode `FIN_EXC_OF`); comprehension targets
  unpack strictly and may be starred (`_ny_star_iter`); the VM deletes a
  comprehension's targets unless something made inside it may read them.

## Round 84: C-implemented functions as builtins, PEP 562, PEP 701 (see `HANDOFF.md` §0w2)

- `include/NyBuiltinFns.hpp` (generated: `python3 tools/gen_builtin_fns.py >
  include/NyBuiltinFns.hpp`) names, per module, the functions CPython
  implements in C; when such a module has run the engines call the
  prelude's `_ny_seal_cmodule`, which makes each plain function bound under
  one of those names a builtin (`_ny_mark_builtin`: static, type
  builtin_function_or_method). A natively implemented library function
  needs no staticmethod wrapper any more.
- A module's own `__getattr__`/`__dir__` (PEP 562) are honoured on both
  engines; the installation's lib/ is searched before the importer's
  ancestor directories; f-strings may nest their own quotes (PEP 701 - the
  lexer copies replacement fields as written).
- Interpreter: `knownName` counts only top-level functions and classes (a
  method named like an unbound name made the read `undefined`).

## Round 84: ctypes structures by value everywhere, Windows gaps (see `HANDOFF.md` §0w1)

- The built-in ffi caller (no libffi) passes and returns structures by
  value as each ABI says (`sysv_classify`, `aapcs_hfa`, `struct_layout` in
  `src/builtins/ffi.cpp`); only AArch64 HFAs and structures in variadic
  calls still need libffi (`need_libffi` names the structure). Windows
  callbacks: Win64 trampolines per float mask of the four register
  arguments, i686 stdcall trampolines per word count.
- `socket.AF_UNIX` exists only where the platform has it: read it with
  `getattr(socket, "AF_UNIX", None)`.

## Round 84, part A: memoryview and the buffer protocol, bytes % args (see `HANDOFF.md` §0x)

- **`memoryview`** on both engines after CPython's memoryobject.c: a view is
  native memory (address, format, itemsize, shape, strides) read and written
  by the `_mv_*` natives (`src/builtins/nybuffer.cpp`, both engines through
  `nyconc::register_extension`); a managed buffer (`_NyMBuf`) holds one
  export for every view made from it and gives it back when the last view
  is released or collected. The whole 3.12 API: casts, N-dim shapes and
  strides, every native format, slicing and slice assignment, ==/hash,
  tolist/tobytes/hex/toreadonly, release and `with`, CPython's messages.
- **Loaded on first need**: the class is in the startup prelude, its members
  and the helpers are the mirror chunk `"buffer"`
  (`src/NyPreludeBuffer.cpp`, `builtin_mirror_chunk`), loaded by the first
  view or non-bytes buffer argument through `_ny_load_chunk` (parsing it at
  every start cost 6 ms, 18%). A helper a library calls before a view exists
  needs a stub in NyPrelude.hpp, as `_ny_bytes_like` has.
- **Exporters**: bytes/bytearray natively (`_ny_buf_export`/`_unexport`/
  `_exports`/`_addr`), everything else by `__buffer__` (PEP 688): array.array
  (now native C values in a bytearray), mmap, ctypes (3.12's PEP 3118
  formats), shared_memory, PickleBuffer, memoryview, a program's classes.
- **An exported bytearray keeps its size and storage**: resizing raises
  `BufferError: Existing exports of data: object cannot be re-sized`
  (interpreter `nyheap::Bytes::exports`, VM `VMVal::ba_exports()`;
  `nypy::ba_resize_check`/`ba_assign`); same-size writes go in place. The
  same for array ("cannot resize an array that is exporting buffers"), mmap
  close/resize, BytesIO with a live `getbuffer()`, SharedMemory.close.
- **Every bytes-like argument takes a buffer**: the engines' bytes
  constructors, operators and methods (`_ny_buffer_bytes`), struct, zlib,
  bz2, lzma, gzip, binascii, base64, hashlib, hmac, io, files, sockets, os,
  mmap, array, ctypes `from_buffer`/`from_buffer_copy`, pickle, sqlite3
  (`Binary = memoryview`), wave/aifc/sunau; `readinto`/`recv_into` write
  straight into the buffer's memory (`file_readinto`, `_net_recv_into`);
  new `os.readv/writev/pread/pwrite/preadv/pwritev` (POSIX),
  `socket.recvfrom_into`.
- **`bytes % args` / `bytearray % args`** (PEP 461): `nypy::
  bytes_percent_format` (NyBytes.hpp, numbers shared with str's `%`), both
  engines, CPython's conversions and errors.

## Round 84, part B: the Unicode database, str, the CJK codecs (see `HANDOFF.md` §0x2)

- **`include/NyUniData.hpp`** (`nyucd::`): Unicode 14.0.0 (CPython 3.11's),
  one record per code point through a three-level trie, generated by
  `tools/gen_unicodedata.py` from python3's own database (76 KB where
  CPython's layout of the same data is 222 KB). `lib/unicodedata.ny` is
  complete (normalize/is_normalized as CPython's, ucd_3_2_0, aliases and
  named sequences; Nython's `stream_safe`). **Regenerate the tables with
  python3.11** (another Python has another Unicode version).
- **str's methods read it on both engines** (include/NyStr.hpp): full case
  mappings, final sigma, casefold, the is* predicates as CPython's;
  `int()`/`float()` of a str take Unicode digits and spaces
  (`nypy::uni_to_ascii`). Keep an ASCII path inline in any new str method.
- The lexer NFKC-normalizes non-ASCII identifiers (PEP 3131); a `.py` /
  Python-mode file gets CPython's "invalid character" SyntaxError.
- **The CJK codecs** are CPython's cjkcodecs ported (`src/builtins/nycjk.cpp`,
  `_ny_mbc`), tables derived from python3's codecs by
  `tools/gen_cjk_codecs.py` (encoding maps are the decoding maps' inverses
  plus differences, DEFLATEd); `lib/_multibytecodec.ny`, `lib/_codecs_*.ny`,
  CPython's `lib/encodings/` modules. `python3 tools/check_cjk_codecs.py`
  compares every codec with python3 (`--quick` without the all-code-point
  encodes). utf-7 is native; mbcs/oem/code_page_* on Windows.
- A bound method kept as a class attribute stays bound on the interpreter
  (`class Codec: encode = codec.encode`), as on the VM.

## Round 84, part C: tkinter, ttk, turtle (see `HANDOFF.md` §0x3)

- `lib/_tkinter/` is Tk written in Nython over the `gui_*` natives (a Tcl
  subset, Tk's core and event loop, pack/grid/place after Tk's C, the
  classic and ttk widgets, photo images, dialogs); `lib/tkinter/` is
  CPython's package over it, `lib/turtle.ny` CPython's turtle.py. Tests
  drive it with `_ny_drive`/`_ny_queue`/`_ny_snapshot`.
- `abs()`/`round()` of a builtin subclass with its own `__abs__`/`__round__`
  call it; the interpreter forgets a handled exception when its clause ends.

## Round 84, part D: curses (see `HANDOFF.md` §0x4)

- `src/builtins/nycurses.cpp` (`_curses_*`): terminfo (both formats,
  built-in xterm-256color/vt100), tparm, ncurses' screen model and
  tty_update.c's algorithm, input/mouse/SIGWINCH; `lib/_curses.ny`,
  `lib/_curses_panel.ny`, `lib/curses/`. `lib/_nyvt.ny` is a VT/xterm
  emulator (the test compares screens with CPython+ncurses through it).
- **Ported Python code and the scope rule**: two round 84 agents hit
  Nython's rule that a plain assignment in a function rebinds a module name
  of the same name (tkinter's `W` became a widget path); write `var` for
  locals in ported modules. (Round 85: the ported modules are now
  Python-language and bind as CPython does - see below.)

## Round 86, part H: nylsp, a Language Server (see `HANDOFF.md` §0z2)

- `nython -m nylsp` (stdio; `--tcp PORT`) serves LSP 3.17 to any editor:
  `lib/nylsp/` (protocol, workspace, server) over the native `_ny_lsp(op, ...)`
  (`src/builtins/nylsp.cpp`: the real parser in ast mode and the engines'
  own parse, a binding analysis mirroring NyScope for both binding rules, a
  piece table, semantic tokens). Diagnostics, completion, hover, signature
  help, definition/references, scope-correct rename by each file's binding
  rule, symbols, folding, formatting, semantic tokens with deltas, code
  actions, inlay hints, cancellation, progress.
- **Error recovery by indentation islands** keeps the analyses working on
  code that does not parse (a line being typed): the statement around the
  error is replaced, keeping the line count, by `pass` or `if 1:` so the
  blocks around it survive.
- nylsp.cpp includes only the parser/lexer/NyScope headers: keep it so (it
  compiles in seconds).

## Round 86 (main session): program text is never a path (see `HANDOFF.md` §0z5)

- **`SourceCode(string)` takes a file name**: a string naming no regular file
  is read as text, so program text passed there was read as a *file* when it
  named one (an f-string field `{x}` beside a file `x` ran that file; `{lib}`
  beside a directory hung the parser; `{...}` hung on Windows). **Program
  text goes through `SourceCode::from_text(text, name)`**, always.
- Windows: os.read/os.write on fds 0-2 are binary for the call (CPython's
  standard descriptors are binary); nylsp reads stdin in a thread there
  (select takes sockets only); nyaudit's path patterns are case-folded and
  absolute on both sides.

## Round 85 (main session): what native code catches, generators, Windows (see `HANDOFF.md` §0y3)

- **An exception native code catches and carries on from is forgotten**
  (interpreter): `excSwallowed(flow, type)` / `forgetRaised(flow, false)` at
  every site that swallows one (loops and consumers ending an iterator,
  hasattr/getattr/next defaults, `__getattribute__` -> `__getattr__`,
  yield from, close()). **New code in the interpreter that catches a
  Python exception and does not re-raise it must forget it** the same way,
  or the ring keeps it (and every frame its traceback holds) until 256 more
  exceptions are raised. Generators' own exceptions go through
  `rememberRaised` (never `exc_instance_map_[...] = v` directly).
- Generators can be weakly referenced (both engines) and are hashable by
  identity (interpreter; the VM was).
- `bytes.partition`/`rpartition` return the separator object passed in.
- The scripted-input harness seeks back to its offset after EOF: the
  Windows C runtime does not read lines appended to a file that was empty
  at EOF (`_ny_drive` delivered nothing under Wine).

## Round 85, part F: Python's binding rule for Python-language source

- **Python-language source binds names as CPython does, on both engines**: a
  `.py` file, a file whose leading comment block says `# nython: python`,
  code `compile()`/`exec()`/`eval()` compile when called from such a file
  (a code object keeps its rule: `_NyCode._ny_pyrule`; code named after a
  source file - `compile(src, "prog.ny", ...)`, as runpy/pdb/cProfile run a
  program - is that file's language, `nython::scope::code_rule`), and ast
  trees compiled (lib/ast.ny is Python-language). A name a function binds
  anywhere (assignment, augmented assignment, for/with/except-as, `del`,
  import, def/class, walrus - one in a comprehension binds in the function -,
  match captures) is its local unless declared global/nonlocal; reading it
  unbound is UnboundLocalError. `.ny` files keep Nython's rule.
- **Decided once, in the static scope pass** (`src/NyScope.cpp`, CPython's
  symtable pass): each read, assignment and del of such a local is marked
  `VariableNode::py_bind = 1`; the interpreter reads it from the function's
  own scope only (`readPyLocal`, the node's slot cache at depth 0), binds it
  there (`assignName`) and deletes it there (`evalDelete`); the VM emits
  `LOAD_LOCAL` / `DEFINE_NAME` / `DELETE_LOCAL` (round 85 ops, after
  FIN_EXC_OF). exec without namespaces in a Python-language function runs in
  a scope of its own (its top-level writes `py_bind = 2`): it reads the
  function's variables but cannot change them (CPython).
- A Nython function opts in with `# nython: python` on its def line (its
  nested functions too).
- **Census**: `python3 tools/ny_scopecheck.py` (over `nython --scope-report
  files...`, a hidden flag: the parser's own analysis) lists every place the
  two rules disagree, classified (a) rebinding meant / (b) clobber / (c)
  unclear; `--fix` adds the `global`/`nonlocal` case (a) needs, `--fix-locals`
  a `var` for case (b). lib/ and the IDE: 68 cases, all in CPython-ported
  modules where CPython means a local (one live bug: `_parseaddr`'s
  `quote = False` replaced the module's quote()). The 435 CPython-ported
  `# nython: module` files are marked `# nython: python` (a second line);
  Nython's own (`_tkinter/`, `nyxai/`, `_nyvt`, `ide_debugserver`,
  `websocket`, the generated `_nydocs`, `html/entities`) and every
  non-module library stay Nython-language.
- **Warnings for Nython code**: `-W nython-scope[:filter]` or
  `NY_SCOPE_WARN=1|all|<path substring>` prints, when a Nython-language file
  is parsed, each function assignment/augmentation/del that rebinds a module
  (or enclosing function) variable without a declaration, and each read of
  a name before a local binding of it ("1": files outside the library).
- Not done: CPython's "cannot access free variable" message (a closure read
  of an enclosing local not yet bound falls back to the module's name or a
  NameError); what exec'd code binds in a function is not in a later
  `locals()` there (3.13's PEP 667 behaviour, not 3.12's). See `HANDOFF.md`
  §0y2.

## Round 85, part E: the names CPython's system modules have (see `HANDOFF.md` §0y)

- **`python3 tools/api_diff.py [-m mod] [-v]`** lists, per module of lib/
  CPython also has (and os/sys/time/gc/math/builtins/posix), the public
  names CPython 3.11/3.12 have that either engine lacks, by kind, with the
  coverage (82.5% -> 94.1% of 9676 names this round). `--check
  tools/api_baseline.json` (a sweep row) fails when a name that was there
  disappears; **rewrite the baseline** (`--write-baseline`) after adding names.
- The rest of posixmodule.c is `src/builtins/os_posix.cpp` (`_ny_os_call`
  ops) and the prelude's "posix" chunk, `src/NyPreludePosix.cpp` (its own
  unit: editing it rebuilds one file); `lib/posix.ny` re-exports os's own
  objects; os natives show `__module__` "posix".
- sys.set_int_max_str_digits is enforced (NyBigInt.hpp `int_digits_check_*`
  at int(str) and an int's str/repr/format on both engines); the engines'
  "Exception ignored in" reports go to a program's sys.unraisablehook.
- subprocess starts children with posix_spawn where that means the same as
  fork + exec (`NY_SPAWN_FORK=1` forces fork).

## Round 86, part G: CPython's audit events, and audit policies (see `HANDOFF.md` §0z)

- `tools/gen_audit_events.py` -> `tools/audit_events.json`: CPython's 191
  audit events (the docs' `audit-event` directives for 3.11/3.12/3.13, the
  host Pythons' Lib, probes under a recording hook): args, raised_from,
  versions, and the `nython` column (where Nython raises each, or why not).
- **Both engines raise them with CPython's names and arguments**: id,
  input/result, compile (bytes), exec (the code object), settrace/setprofile,
  time.sleep, the restricted attributes (object.__getattr__/__setattr__/
  __delattr__), function.__new__ (`types.FunctionType(compile(...), g)` works),
  code.replace (new), the frame/traceback/coroutine/async-generator ones, sys's,
  every audited os function, and the library modules' (shutil, subprocess,
  socket, ctypes, sqlite3, glob, pathlib, tempfile, urllib, http.client, ...).
- **An engine audit point**: `nyrt::audit_on()` first (one byte), and
  nothing when the caller is the prelude (`preludeCaller(ctx)` / VM
  `prelude_running()`): the prelude stands where CPython's C code does. The
  engines' own identity for reprs is `_ny_id` / `vm_identity`, not `id()`.
  A native reached through the VM's bridge raises into the VM's hooks
  (`NythonExecutor::auditForward`).
- **What only a hooked program needs is the prelude chunk "audit"**
  (`src/NyPreludeAudit.cpp`: the events' argument helpers, the excepthook/
  unraisablehook events, code.replace, types.FunctionType), loaded by the
  first `sys.addaudithook` before the hook is listed: anything that tests
  `_ny_audit_hooks` / `audit_on()` finds it (`-c pass`: +1.6% instructions
  over round 85 for the inline guards and stubs; +3.75% before). **A new
  event whose arguments need a helper**: `if _ny_audit_hooks:
  _ny_audit_fire(...)`, not `_ny_sys_audit(..., helper(x))` (that runs the
  helper with no hook, and the helper may not be loaded).
- **`lib/nyaudit.ny`**: allow/deny/log rules over event globs and argument
  patterns, default-deny capable, frozen once installed, `granted()` for a
  block, a policy file format, `derive(log)`; `nython --audit-policy FILE`,
  `nython --audit-log FILE` (JSON lines), `nython -m nyaudit derive LOG`.
- `sys.audit` checks nothing while no hook exists, as CPython's.
## Round 86, part I: HTTP/2, HPACK, WebSocket compression (see `HANDOFF.md` §0z3)

- Beyond CPython's library, with the python-hyper packages' API shapes:
  **`lib/hpack.ny`** (RFC 7541), **`lib/h2/`** (RFC 9113: `h2.connection`'s
  sans-I/O H2Connection and its events, `h2.frame` = hyperframe's frames,
  settings/errors/exceptions/config, `h2.priority` = RFC 9218,
  `h2.client`/`h2.server` over asyncio with TLS ALPN "h2" or prior-knowledge
  h2c, `h2.sync` for http.client), **`lib/permessage_deflate.ny`** (RFC 7692)
  used by `lib/websocket.ny` (deflate negotiated by default, as the
  websockets package) and the new **`lib/websocket_asyncio.ny`**
  (`async with connect()/serve()`). `http.client.HTTPSConnection(...,
  http2=True)`, `HTTPConnection(..., http2="prior_knowledge")`,
  `urlopen(..., http2=...)` speak HTTP/2 when it is agreed (opt-in).
- The sans-I/O modules (hpack, h2 except client/server/sync/_aio,
  permessage_deflate, websocket_asyncio) are written in the subset CPython
  runs: vm_audit123 loads them in python3 through a `sys.meta_path` finder.
- Innovations: HPACK admission control (`SmartIndexing`: short credentials
  never indexed, a second-hit doorkeeper for one-hit wonders, RFC 7541
  7.1.2's per-name penalty; `compression_report()`), an RFC 9218 scheduler
  whose non-incremental queue is one round-robin member (no starvation
  either way), 8-bit deflate windows served by a 9-bit compressor.
- Engines: an `__await__` returning a coroutine's own `__await__()` is
  awaited as that coroutine (prelude `_ny_await_iter`; it deadlocked when
  the coroutine waited for another task); a lazily loaded prelude chunk is
  waited for by a second thread while the first loads it (`ensureMirror` /
  `load_mirror`: threads saw memoryview without members).
## Round 86, part J: Python-language source behaves as CPython where Nython is lenient (see `HANDOFF.md` §0z4)

- **In Python-language source** (.py, `# nython: python`, code compiled
  from one, ast trees, a def opting in) valid Python means what CPython
  makes of it: `is` is identity (`1 is int` False); + joins no str with a
  non-str and no list with a tuple (CPython's TypeErrors; `sum(["a",
  "b"])` too); an int is not iterable (for, comprehensions, list, iter,
  sorted, enumerate, zip, yield from ...); a plain dict's keys are not its
  attributes (`d.a`, getattr/hasattr/setattr, `d.a = v`: AttributeError);
  `xs.sort()`/`reverse()` give None; `xs[len(xs)] = v` is an IndexError;
  `true`/`false`/`none`/`null`/`undefined`/`elseif` are ordinary names. `.ny`
  code keeps every one of these conveniences.
- **Mechanism**: NyScope sets `Node::py_src` (a byte in padding) on every
  node under Python's rule and `FunctionNode/LambdaNode::py_rule`; the
  interpreter reads the node's flag (or `pyCode()` in builtins: the
  running lambda's rule, else `cur_stmt()`'s), the VM `VMCode::py` (the
  top frame's: `vm_py()`), **only on the lenient paths** - no hot path
  tests it, and no specialized VM form handles a lenient case, so
  quickening keeps the distinction. **A new leniency must test the flag on
  its slow path the same way** (`opcRule(opc, py_src)` into binaryOp, `pyDictKeyRead`
  after a successful read, `lookup_attr(..., py)`). **Keep a hot callee at
  six register arguments** (`this` and a returned Value's hidden pointer
  count): a seventh goes on the stack, and binaryOp's gave evalBinary a
  frame pointer (+0.26% on fib) - hence `opcRule`.
- **Every file** (both engines): sorted/min/max/list.sort raise CPython's
  TypeError for values Python cannot order (they ordered by type name,
  then text); `[1, 2]["0"]` is a TypeError; CPython's messages for seq *
  non-int, list + int, `"abc"[1.0]`, `a, b = 2`.
- **An int is iterable wherever Nython code iterates** (every consumer of
  an iterable, `*n`, yield from), not by `in` or unpacking; both engines.
- The 65 Python-language library files that spelled `none`/`true`/`false`
  were rewritten to `None`/`True`/`False` (4,709 tokens). In a
  Python-language test file tell the engine by `sys.implementation.name`
  (`true` is a NameError there).
- **`nython --python-compat-report FILE...`**: a static portability lint -
  each Nython-language construct whose meaning differs from Python's
  (concat, int-iter, is-type, dict-attr, literal, sort-value, binding),
  after Python 2.6's `-3` warnings.

## Transcripts

- `/mnt/transcripts/journal.txt` — catalog of all session transcripts
- `/mnt/transcripts/2026-03-26-22-45-41-nython-v021-gui-sdl3-full-session.txt` — latest full session

## IDE Launch Fix (multi-session debug)

**Root cause 1 — LangWorkshopPanel defined after `var ide = NythonIDE()`**
`_build_layout()` tried to instantiate LangWorkshopPanel before the class was defined.
Fixed by moving LangWorkshopPanel before the launch block.

**Root cause 2 — Compound boolean expression with outer parens**
Line 762 of nython_ide.ny:
```python
# BROKEN — Nython parser can't handle (A and B) or C before a colon:
if (string_find(lower, "debug") >= 0 and string_find(lower, "session") >= 0) or string_find(lower, "breakpoint") >= 0:
```
The Nython parser sees `if (expr)` as complete, then hits `or` after `)` and throws
`SyntaxError: Unexpected token: :`. The error was caught silently by `evalImport()`'s
try/catch, making the IDE appear to "return immediately" with no output.
Fixed by removing the outer parentheses.

**Root cause 3 — Nython lexer `optimize()` out-of-bounds**
`optimize()` in Lexer.cpp accessed `tk[i+1]` without checking `i < nb-1`.
For large files (15K+ lines from combined imports), corrupted Dedent tokens.
Fixed: all `i < nb` guards changed to `i < nb-1` before any `tk[i+1]` access.

**Root cause 4 — Unicode characters in string literals**
Em-dashes (—), arrows (→), box-drawing chars (═─│), emoji in string literals
caused the Nython lexer to error. All replaced with ASCII equivalents.

**File split for parser depth limit:**
- `nython_ide.ny` — NythonIDE class + launch (imports the two below)
- `ide_editor.ny` — EditorBuffer, SyntaxHighlighter, RichEditor, OutputConsole
- `ide_workshop.ny` — LangWorkshopPanel

## Round 87, part K: the semantic gaps round 86 found, a differential tester (see `HANDOFF.md` §0z6)

- **`input()`** uses `sys.stdin.readline()` / `sys.stdout.write()` when
  either is not the stream sys starts with (the prelude's `_ny_input`,
  CPython's off-terminal path); None is "input(): lost sys.stdin".
- **`f.__defaults__` / `__kwdefaults__` assigned are what calls use**:
  interpreter `fn_default_mask_` + `paramHasDefault(defs, i, callee_ptr,
  node)` in every binder (one test while nothing was assigned); VM a
  function's own defaults vector rewritten in place, `fn_defaults_set_` (by
  `func_key`) for one made without, read through `fn_defaults_of(fn)`. **A new
  binder must ask `paramHasDefault` / `fn_defaults_of`, not the AST.**
- **`C.__bases__` assigned** rebuilds the MRO (both engines) after
  `lib/_nybases.ny`'s CPython checks (a layout model checked against CPython:
  507 assignments, 0 differences); `C.__base__`; `int.x = v` is CPython's
  "cannot set 'x' attribute of immutable type 'int'".
- **tempfile.mkstemp returns an OS descriptor** (os.open O_EXCL 0o600, bytes
  paths); **socket.sendmsg takes an address** (`_net_sendmsg` /
  `_net_recvmsg` in net.cpp, recvmsg gives the sender).
- **`*x` / `**x` errors are CPython's** ("Value after * must be an iterable",
  "f() argument after ** must be a mapping", "keywords must be strings",
  "got multiple values for keyword argument"; the callee named by the
  prelude's `_ny_function_str`). The starred displays' helpers
  (`_ny_list_cat`, `_ny_set_cat`) are natives; NyScope renames them `_py` in
  Python-language scopes (an int is no iterable there). VM: `f(*x)` alone is
  CALL_EX count bit 4 (x checked there, after the keywords).
- **Python-language source**: `d.f()` / `del d.k` / `delattr(d, "k")` on a
  plain dict's key are AttributeErrors (part J did reads and stores); `super`
  is a name unless `(` follows (the lexer), and a `super(...)` that sees a
  binding of the name calls it (NyScope `super_calls`); the builtin `super`
  called by its name works on both engines (`superBuiltin`,
  `super_proxy_of`). `del` of a main-program global that hid a builtin shows
  the builtin again (interpreter).
- **Messages name a class by its `__name__`** (`msgClassName` /
  `nyrt::message_class_name(shown_class_name(...))`: a module's class is
  keyed "pkg.mod.C"), **except a class of the installation's library**,
  which keeps "module.Class" as the C type it stands for does
  ('array.array', 'decimal.Decimal'); reprs by `__module__` +
  `__qualname__`, nested classes too (`VMCode::module_name`, the class
  context's module on the interpreter).
- **asyncio**: a server's TLS handshake is a task of the loop (asyncio.run
  cancels it). **NyConc**: anything that puts a task on a loop's ready queue
  clears the loop thread's `blocked_forever`, as `make_ready` does (a false
  DeadlockError under Wine otherwise).
- **What difftest found** (both engines): `& | ^ << >>` of non-numbers and
  the VM's list `- | & ^` are TypeErrors (they gave 0 / set operations); an
  augmented assignment's TypeError names `op=` (interpreter `augRethrow` in
  evalAugAssignment; **the VM compiles an augmented assignment's operator
  with arg 2** - `binop_aug` - arg 1 keeps its older meaning); `1 // 'a'`,
  `x // [2]` are divisions (the lexer took `//` for a comment: in Nython
  source a quote, `[`, `{` or `~` after it now makes it an operator, in
  Python-language source it always is one); `x[a:b]` of a value without
  `slice` is "not subscriptable"; dict(seq), tuple.index, getattr's name,
  isinstance/issubclass of a number, a value sent through `yield from` to
  an iterator without send(): CPython's errors.
- **`python3 tools/difftest.py`**: differential testing of both engines
  against CPython - generated programs (classes, closures, comprehensions,
  exceptions, generators, operators on mixed types ...), every observation a
  tagged line, disagreements reduced by delta debugging to minimal programs
  (`--run P`, `--reduce P`, `--lang ny` for interpreter-vs-VM).

## Round 87, part L: the standard-library modules still missing (see `HANDOFF.md` §0z7)

- New in lib/: **doctest** (CPython 3.12's, reports byte for byte),
  `__future__`, **sre_parse/sre_compile/sre_constants** (over `re._parser`
  / `_compiler` / `_constants` / `_casefix`: **re is a package now**,
  lib/re/__init__.ny, its submodules loaded on first use), `_sre`, **pipes**,
  **imp**, **xdrlib**, **nntplib**, **asyncore**, **asynchat**, **smtpd**,
  **pyexpat** (round 79's parser moved there from xml/parsers/expat.ny;
  `errors`/`model` are modules), **pydoc_data** (generated:
  `python3 tools/gen_pydoc_topics.py`; pydoc's Helper is CPython's now),
  **crypt**/`_crypt`, **spwd**, **nis**, **ossaudiodev**, **lib2to3**,
  **turtledemo**.
- **`compile(src, name, "single")` shows expression statements' values**
  through `sys.displayhook` on both engines (include/NySingleMode.hpp: exec
  of a "single" code object rewrites its top-level expression statements,
  in compound statements too, into `_ny_single_display(e)`).
- **Modules have `__doc__`** (the docstring or None; the program's too,
  `sys.modules["__main__"].__doc__`), nested classes of an imported module
  are named `module.Class` (their `__module__`), instances of the prelude's
  builtin classes (property, range ...) have no `__module__`, and `this` is
  an ordinary name in Python-language source - all on both engines.
- **doctest's `+HYPOTHESIS`** (Nython's): property checking of an example
  with generated inputs (`# invariant:`, `# given:`, `# assume:` comments)
  and Hypothesis-style shrinking of the choice sequence. Not registered
  until used, so OPTIONFLAGS_BY_NAME stays CPython's; a module run by
  CPython too registers it first (`doctest.register_optionflag`).
- **crypt(3)**: libcrypt loaded at run time (`NY_LIBCRYPT`,
  `NY_NO_LIBCRYPT=1`), else src/builtins/nycrypt.cpp's own SHA-512/256-crypt
  and MD5-crypt (libxcrypt's hashes and failure token "*0"). The same file
  has spwd's C-library calls and nis over libnsl loaded at run time
  (`NY_LIBNSL`).
- Modules removed in 3.12 (asyncore, asynchat, smtpd) call
  `warnings._deprecated(..., _version=(3, 11, ...))`: Nython's version_info
  is 3.12, where `_deprecated` raises RuntimeError.
- lib2to3 writes its grammar pickle beside Grammar.txt at first use
  (`lib/lib2to3/*.pickle`, git-ignored).
- `python3 tools/vm_audit127_spec.py` regenerates examples/vm_audit127.ny
  from the host python3 (3.11: it has every module but nis).

## Round 87, part M: Windows' own modules, venv, nypip (see `HANDOFF.md` §0z8)

- **`msvcrt`, `winreg`, `winsound`, `_winapi`** are `lib/*.ny` over
  `src/builtins/nywin.cpp` (Windows only; POSIX gets CPython's
  ModuleNotFoundError). Handles are ints, unsigned in Python (`_u`) and
  signed to the natives (`_s`). Newer-than-Vista calls go through
  GetProcAddress; winmm is loaded at run time (the .cbp's link libraries are
  unchanged).
- **Virtual environments** (`nython -m venv`): `src/NySite.cpp`'s
  `nyrt::site_init` finds pyvenv.cfg beside or above the program's
  *unresolved* path (POSIX: `bin/nython` is a symlink; Windows: a copy whose
  pyvenv.cfg `home` names the installation). **Locate the standard library
  from `nyrt::base_executable()` when set, never from `executable_path()`**
  (the environment's launcher). Existing site-packages directories are
  appended to `library_dirs()` (after the standard library;
  `nyrt::stdlib_dirs()` is the list without them); `site` runs at startup
  only when one holds a `.pth` file or sitecustomize/usercustomize
  (`SiteState::run_site`, the prelude's `_ny_site_startup` from the engines'
  audit-startup hook).
- **`-m pkg`** gives the main module `__package__` (`nyrt::main_package()`),
  so `from . import x` in a `__main__` works.
- **nypip** (`nython -m pip`, `lib/nypip/`, `lib/pip/` its alias; `nython -m
  ensurepip`): wheels (PEP 427, RECORD checked), sdists by PEP 517 in a
  subprocess run with `-S` and the build requirements on NYTHONPATH,
  `--find-links`, PEP 503/691 indexes over verified HTTPS, requirement files,
  uninstall / list / show / freeze / check / download / wheel, `lock` (PEP
  751 layout, several platforms) / `sync`. **Version sets in the PubGrub
  resolver are bit masks over the candidates**, never intervals (PEP 440 is
  no interval algebra); a requirement nothing matches forbids its depender
  outright. `lib/nypip/_packaging/` is packaging 24.0 (keep it verbatim
  except "Nython:" changes: sys_tags pure-Python only, the marker
  environment's python_version from sys.version_info - Nython's
  `platform.python_version()` is 0.2.1). nypip and pubgrub are written in
  the subset CPython runs (vm_audit128 loads them under python3).
- `importlib.metadata` is CPython 3.12's; the engines' `_NyNativeFinder`
  ("path") is given `PathFinder.find_distributions`.
- `tools/gen_vm_audit128_pep440.py` regenerates the PEP 440/508 table from the
  host's `packaging`.

## Round 87 (main session): the merge, errno on Windows (see `HANDOFF.md` §0z9)

- On Windows errno's socket names are the Windows Sockets codes (CPython's
  errnomodule.c rule: `errno.EADDRINUSE == 10048`), so a socket error's
  `e.errno` compares equal to them; the redefinitions are local to the
  table in src/builtins/nysysmods.cpp.
- A `--base` sweep needs a base binary that finds its library: build the
  base commit in a checkout of it (or symlink its binary from there), never
  a copy of the binary alone.

## Round 88, part N: dict keys are objects (see `HANDOFF.md` §0z10)

- **A dict keeps the key object first stored for an entry** when its canonical
  text (NyStr.hpp's `key_of_*`) would not give it back - a bool, a float equal
  to an int (2.0, -0.0), a builtin subclass's instance, an object another
  stands for (Fraction(1) is 1's key), a tuple/frozenset holding one: the map's
  `okeys_` (NyOrderedMap.hpp), null for every map that never held such a key,
  so str/int keys cost one pointer test and the map is still 88 bytes.
  CPython's rule: an existing entry keeps its key object and takes the value.
  **Keep work on `okeys_` out of line** (`okeys_copy`/`okeys_free`/
  `kill_slot_keyed`): a map's copy, move and destructor are inlined into every
  VM call frame (a `unique_ptr` there cost deltablue 2% of its instructions).
- **Writing a dict key from a Value**: `dictSet` (interpreter) / `dict_put`
  (VM), or `put_keyed(text, v, canon ? nullptr : &key)` after
  `dictKey(k, &canon)` / `vkey(k, &canon)`; copying an entry dict to dict:
  `dictCopyEntry` / `dict_copy_entry` (`put_from`). A bare `(*m)[dictKey(k)] =
  v` loses the key object.
- **Reading a key back**: `keyOut(map, text)` / `vm_key_out(map, text)`, never
  `keyValue(text)` / `vm_key_value(text)` alone (those rebuild 1 for True).
- Natives that walk a dict's texts themselves must look at `map.okeys()` (the
  json fast path declines such a dict; the VM bridge carries them across).
- Sets and dict views keep CPython's choice of object: an intersection takes the
  smaller set's elements (the right one's when as big), `keys() & set` follows
  `_PyDictView_Intersect`; `s |= t` & co. and `d |= x` change the object in
  place on both engines.
- **collections' Counter, OrderedDict and defaultdict are dict subclasses**
  (round 77's mirrors; ChainMap a MutableMapping with CPython's views). Both
  engines do `d[k]`, `d[k] = v`, `del d[k]` and `k in d` of a dict subclass
  natively while its class keeps dict's dunders (the mirror's), a miss calling
  `__missing__` (`dictPayloadFlags` / `dict_payload_flags`, per class and
  epoch: a dunder assigned to the class later is seen). `_ny_dict_key(d, k)`
  is the key object d holds for k. Write a library dict subclass's internals
  on `_ny_payload(self)` (the interpreter answers it before the builtin chain).
- Interpreter: zero-argument `super()` takes the class whose body defines the
  running method, found in self's MRO (`runningMethodClass`), before
  `owner_stack_` (a method fetched from its class and called saw the caller's).
- `_ny_caller_py()`: whether the nearest code outside the prelude is
  Python-language source (a mirror's way to give a Python caller CPython's
  errors: `L(2)` of a list subclass).
- `python3 tools/difftest.py --stateful` - state-machine differential testing
  of dicts/sets/views over a key universe of ==/hash equivalence classes,
  steered to classes a container holds; first failure per program; shrinks the
  operations, then the keys. Run it after touching dict/set/view code.

## Round 88, part O: Python's syntax errors as CPython raises them, least-cost repairs (see `HANDOFF.md` §0z11)

- **Python-language source is checked by CPython 3.12's own front end**
  (`include/NyPyFront.hpp`, `src/pyfront/`, `src/NyPyFront.cpp`,
  `src/NyPyParser.cpp`) before Nython's parser reads it: the Lexer runs it
  (`Lexer::tokenize`, a file's own bytes), with the mode and flags
  compile()/exec()/eval()/ast.parse set through `nypyfront::ModeScope`;
  `nypyfront::Suppress` turns it off for a tool's own lenient parse. The
  error carries CPython's fields to both engines (`py` encoded by
  NyExcTypes.hpp `ny_syntax_encode`; hidden `\x01ny_source`/`\x01ny_mode`).
  **Program text goes in without SourceCode's trailing NUL** (it is one
  for CPython: "source code string cannot contain null bytes").
- **Licence**: CPython-derived code (src/pyfront/, NyPyFront.*, NyPyParser.cpp,
  lib/'s ported CPython modules) carries CPython's licence -
  `thirdparty/cpython/LICENSE` (3.12.3's, verbatim); a new CPython-derived
  file says so in its header.
- **`src/pyfront/parser.inc` is generated** (`tools/gen_pyfront.py
  Python-3.12.x/`): never edit it; the hand-ported files keep CPython's
  structure so a later CPython can be diffed in.
- **Nython-language source**: Nython's error is replaced by CPython's only
  when CPython's first pass got at least as far (`nypyfront::common_error`).
- **Python-language lib files cannot use `var`** (CPython rejects it):
  `python3 tools/py_drop_var.py --check` fails while one is left; `--write`
  rewrites them (idempotent - run it after a merge).
- `lib/codeop.ny` is CPython 3.12's logic over the real
  PyCF_ALLOW_INCOMPLETE_INPUT / PyCF_DONT_IMPLY_DEDENT.
- **The repair engine** (`nypyfront::repair()`, `src/pyfront/repair.inc`;
  Diekmann & Tratt 2020's CPCT+ over the PEG parser): `SyntaxError.ny_repairs`,
  `nython --explain-syntax [--json] FILE...`, nylsp quick fixes,
  `ny_check_syntax(lines, path)` for a .py buffer, the native
  `_ny_syntax_repairs`. Ranking uses `src/pyfront/bigrams.inc`
  (`python3.12 tools/gen_pyfront_bigrams.py`); accuracy:
  `python3.12 tools/syntax_repair_eval.py --bin build/nython-cli`.
- **The installation's own library is trusted** (no front-end pass:
  `nyrt::installation_library_file`, src/NySite.cpp) because
  `python3 tools/pyfront_libcheck.py` (a sweep row) proves every
  Python-language file of lib/ passes it: a new or edited lib module must
  pass too. `NY_PYFRONT=all` checks lib/ as well, `NY_PYFRONT=0` nothing.
  User files keep the check (~6-8 ms per 1,000 lines), once per module:
  **the cache of checked sources** (`__pycache__/<name>.nython-pyfront`,
  size + hash + the front end's version; written only by an import -
  `nypyfront::CacheScope` -, never for the main file, text or a failing
  file; `-B`, `PYTHONDONTWRITEBYTECODE`, `sys.dont_write_bytecode`,
  `PYTHONPYCACHEPREFIX`, `sys.pycache_prefix` as for .pyc). **Raise
  `kCacheRevision` (src/NyPyFront.cpp) when what the front end accepts
  changes**, or stale entries let a now-invalid module through. Do not include
  NyRuntime.hpp in src/Lexer.cpp (it costs `read_token` its inlining).
- The SyntaxError helpers of the prelude are the chunk "syntax"
  (src/NyPreludeSyntax.cpp), loaded by their stubs on first use: keep code
  only a SyntaxError needs there (`-c pass` is within 0.5% of round 87).
- Windows: in the ported C, `NULL` is MinGW-w64's `long long` constant
  (glibc's `__null` is a long), so `PegAny` (src/pyfront/shim.h) takes
  every integer type through one template; keep pointer-sized values out
  of `long` there (`PyLong_FromVoidPtr` goes through `long long`).
  `tools/cross_windows.sh` rebuilds src/NyPy*.cpp when src/pyfront changes.

## Round 88, part P: fine-grained error locations, code positions, absolute `__file__` (see `HANDOFF.md` §0z12)

- **Every node has a source span** in what was padding (`Node::sp_col` /
  `sp_ecol` / `sp_dl` / `sp_el`, `hasSpan()`, `spLine()` ...: CPython's
  coordinates, 1-based lines, 0-based UTF-8 byte columns, end exclusive),
  recorded by the parser's spanned functions (`NY_AST_SPANNED`) and parse
  loops (`NY_LOOP_SPAN`) outside ast mode - not for the prelude ("stdin")
  nor under `-X no_debug_ranges`. **A parse function that builds a node
  outside the spanned wrappers (a loop, a desugaring) gives it a span with
  `nodeSpan(n, t0)`** or tracebacks mark its parent. Spans only: the parser
  detects and words syntax errors as before.
- **The VM's code objects carry CPython 3.12's co_linetable**
  (include/NyLineTable.hpp encodes/decodes Objects/locations.md's format):
  the compiler gives each instruction its node's span (`Compiler::PosScope`
  in `visit()`/`store()`, a node without a span its parent's).
  **An instruction emitted for a node outside `visit()`/`store()` (a
  helper's call, a desugared form) takes the span of the `PosScope` around
  it**; give it its own where CPython's instruction has another span
  (STORE_* the target's, a method call's name load `o.m`). `tb_lasti` is
  2 * the instruction index.
- **The interpreter's traceback entries are located without a run-time
  cost**: `evalNode`'s `FaultNote` runs only while a C++ exception unwinds
  (the innermost node it leaves is `faultSlot()`); the pending-flag path
  notes its node where it pends (`noteFault`) and a frame handing one back
  leaves its call node in `PyFrame::site`. **New code that raises by the
  pending flag outside `evalP`'s dispatch calls `noteFault(node)`.**
  `tb_lasti`/`f_lasti` are computed when read, from the VM compiler's table
  of the same function (`_ny_code_lt`).
- **A traceback object has four fields** (tb_next, `_ny_ln` - the line and
  the position in one int -, `_ny_loc`, `_ny_frame`; `tb_lineno` /
  `tb_lasti` are the prelude's properties over `_ny_ln`): a fifth field
  takes an instance's fields out of their inline chunk, two allocations per
  entry on every raise. **What reads or draws positions lives in the prelude
  chunk "positions"** (src/NyPreludePositions.cpp), loaded by stubs: keep
  new helpers of that kind there, not in the startup prelude (the engines'
  uncaught report, `_ny_format_exc` and sys.excepthook's body are there too).
- **File names are interned**: `Location::filename` is a `FileName`
  (include/Location.hpp), a pointer into a never-freed, mutex-guarded table
  that reads as a std::string (`str()`, `c_str()`, conversion, ==); a token
  copies a pointer. Read it with `Token::fileNameRef()` / `.str()`, not
  `fileName()` (a copy), on any path that runs per token or per call; pass
  `.str()` to fmt::format.
- `co_positions()` / `co_lines()` / `co_linetable` / `co_firstlineno` on
  every code object both engines make, `dis.Instruction.positions`,
  `inspect.getframeinfo().positions`; marker lines (`~~~^~~~`) in the
  engines' uncaught report (CPython's C printer's rules, the prelude's
  `_ny_tb_lines`) and in lib/traceback.ny (traceback.py's), so doctest,
  unittest (now CPython's `_exc_info_to_string`: frames, the runner's levels
  skipped), logging and the debug server have them. `-X no_debug_ranges` /
  `PYTHONNODEBUGRANGES=1` turn them off; `sys._xoptions` holds every `-X`.
- **`__file__` is absolute** for the main script and every module (CPython's
  `_Py_abspath`: the working directory joined, not normalised;
  `nyrt::abs_file_path`), `sys.argv[0]` as given, `sys.path[0]` the
  script's real directory (`nyrt::real_dir_of`). Tests that print a path
  normalise it.
- The interpreter's "  at file:line" footer is the traceback's innermost
  frame outside the installation's library (`nyrt::in_installation_lib`),
  never the prelude's "stdin:N". The VM prints none, as before.
- **Operand values in tracebacks (Nython's addition, opt-in)**: `-X
  ny_tb_values`, `NY_TB_VALUES=1`, `TracebackException(...,
  show_values=True)` print the failing operation's operands under the
  marker line, captured as the exception left the operation (interpreter:
  `OperandNote` guards that only unwinding runs; VM: the `nytrace::VALUES`
  bit of the per-instruction hook byte) - nothing is evaluated again. The
  IDE's live debugger runs programs with it (the Debug view shows them).

## Round 88 (main session): the merge (see `HANDOFF.md` §0z13)

- Python-language library files (`.py`, `# nython: python`) go through
  CPython 3.12's front end (part O) and must not contain Nython's `var`:
  after merging a branch that touches one, run `python3 tools/py_drop_var.py
  --write`, then `--check` and `python3 tools/pyfront_libcheck.py` (both are
  sweep rows).
- The uncaught-exception printer, sys.excepthook's body and the traceback
  marker lines live in the lazily loaded "positions" chunk
  (src/NyPreludePositions.cpp), SyntaxError's lines and repairs in the
  "syntax" chunk (src/NyPreludeSyntax.cpp): edit them there, keep only stubs
  in NyPrelude.hpp, and list a new chunk's name beside theirs in both
  engines' chunk-name exemptions.

## Round 89 (main session): the IDE audited from its snapshots (see `HANDOFF.md` §0z14)

- **The Language Workshop** (`ide_workshop.ny`) is the panel's model; the IDE
  draws it (`ide_paint.ny _draw_workshop`) and routes "@ws.*" clicks
  (`_ws_click`), keys (`_ws_key`) and the inputs "ws0".."ws4" through its own
  field system. **A panel's content is drawn by the IDE with `self.th` and
  `dp()`**, never by a widget with colours, fonts or positions of its own.
- **Dynamic language extensions** (interpreter): prefix words
  (`lang_define_prefix`) and symbols (`lang_define_operator`, infix or prefix)
  are parsed and lexed; `Lexer::scan_dynop()` runs before the built-in tokens
  while `DynamicLangRegistry::symbolic_ops` is non-zero (one relaxed load per
  token). `lang_eval(code, true)` raises what the code raised.
- **`ny_check_syntax(lines, path)` names the text after its file** (never
  "stdin": that is the prelude's name, which skips CPython's diagnosis); pass
  the path wherever a buffer is checked.
- **Parser errors read `token()`, never `next()`** (it advances: a message
  and its location built from two `next()` calls named different tokens).
- **TODO tags** count where a comment's text starts only (text.cpp
  `todos_in`).
- **`_elide(text, font, w)`** (ide_paint.ny) for any label that can be wider
  than its column.
- **Problems are underlined in the editor** (`_doc_marks` / `_draw_marks`);
  anything that changes `self.problems` must go through `_count_problems()`
  (it moves `problems_ver`, which the marks cache is keyed on).
- **The Makefile builds without `-Weffc++`** (as nython.cbp); `make EFFC=1`
  turns it on. Keep the build at 0 warnings under `-Wall -Wextra -Wpedantic`:
  one statement per line after an `if`, no unused `static` functions in
  headers (`inline` if only some units use them).
- e2e `workshop`: the panel, examples, Register/Run of every kind, errors,
  removal, typing and Tab, the TODO rule, the Build's error position.
- **Windows** (checked under Wine with `tools/cross_windows.sh`): a recording
  (and `__file__`) names files absolute with backslashes; anything comparing
  a recorded file with the IDE's paths goes through
  `DebugSession.alias_paths` (or `_dbg_canon_path`). `os.startfile` exists
  on Windows. Run Wine 9.0 without `TMPDIR` (it aborts at startup when set);
  the IDE e2e runs against the Windows build with
  `NY_IDE_BINARY=build-win/nywin NY_IDE_ENV="SDL_VIDEODRIVER=windows"` on
  Xvfb (Git for Windows is absent there: `scm` fails by design).

## Round 90 (main session): a responsive IDE, the whole language, Code::Blocks, the agent (see `HANDOFF.md` §0z15)

- **`ide_cb.ny`** (`IDECodeBlocks`, between `IDEAgent` and `NythonIDE`; listed
  in `tools/ide_lint.py`'s chain): call tips, occurrence highlights with
  bindings told apart, macros (Ctrl+Alt+R / Ctrl+Alt+P), sort / dedupe / trim
  lines, Export as HTML, Compare files / with Saved, Open Containing Folder.
  Painter hooks are stubs in `IDEPaint` (`_occ_refresh`, `_draw_occ_marks`,
  `_draw_cb_overlays`) overridden there: **an override of a method NythonIDE
  itself defines would be shadowed** - hook such methods from nython_ide.ny.
- **The highlighter and completion take the language from the runtime**
  (`SyntaxHighlighter.load_language()`: `_ny_keywords()`,
  `_ny_builtins_dict()`); **.py files are the `python` language mode**
  (`_code_lang(lang)` for "a language the engines run" - use it, not
  `lang == "nython"`); docstring bodies via `_ml_rows`.
- **The agent**: the AGENT view's chat (field "agent", `_agent_route`
  intent routing with pronouns), Show Call Hierarchy (Shift+Alt+H, `@calls`),
  Quick Fix (Ctrl+., the light bulb) with `_ny_syntax_repairs`' least-cost
  repairs, Explain Problem (edit-distance suggestions), hover summaries.
- Completion offers an exact keyword/definition first (`ac_index_rank`
  excludes only the document's word being typed); Enter after a whole word
  types a new line.
- e2e: `language`, `codeblocks`, `agentchat`; their positions come from the
  hit map (`ide.hitmap()`), not fixed coordinates.

## Round 92: five agents finish the OS layer and sweep the language (see `HANDOFF.md` §0z20, `AGENT_REPORT_*.md`)

- **`nython -m nyinit`** (lib/nyinit/): a service manager (dependencies, restart policy, health gating, group kills, rotating logs,
  daemon + control socket, `limit` detached governors); API `nyinit.Supervisor` / `nyinit.Client(dir).call(op, **args)`.
  `lib/nycgroup.ny` (cgroup v2, only the logic is testable in a sandbox), `Process.ionice()`.
- **`nysys.Autopilot`** (closed-loop resource control under a `Policy`: dry-run default, protected names, escalation ladder, undo,
  decision log) and background jobs (`spawn_job`); nyx has ~20 more tools (`service` drives nyinit, `free_disk` needs a typed
  `DELETE n ITEMS`).
- **Windows**: `lib/_pswindows.ny` (psutil over ctypes), `lib/_nywinproc.ny`; verified under Wine only.
- **Engines** (C): dynamic language extensions run on the VM, symbolic postfix operators, `str(NameError)` as CPython's, asyncio I/O
  fairness; **`mock.patch("builtins.X")` goes through `builtins._ny_patch_target`** (assigning `builtins.open = f` changes nothing).
- 14 real applications in `examples/apps/` run by vm_audit148; **the honest weak spot is speed** (datetime/re/files/sqlite 10-100x slower
  than CPython; per native call 3-8 us).
- Tests: vm_audit140-154 (new rows below). Multi-agent workflow: each agent in its own git worktree on its own branch, notes in
  `AGENT_REPORT_<x>.md`, the lead merges; never run two `make` in one build directory.

## Round 92 (speed): the builtin dispatcher table and library fast paths (see `HANDOFF.md` §0z21)

- **`callBuiltin` tried ~22 dispatchers in turn**, each a cascade of `name == "..."` string compares (~1,500 names): a native such
  as `time_now()` cost 23,000 instructions (3 us) before it ran. **`include/NyDispatchTable.hpp` + `src/NyDispatchData.cpp`** map a
  builtin's name to the dispatcher that took it on every call of the corpus; `callBuiltin` tries that one first and falls back to the
  whole chain when it answers UNDEFINED. `time_now()` 23,154 -> 4,343 instructions.
- **The table is generated, never edited**: `NY_DISPATCH_LOG=file` logs (name, winner) once per process while a corpus runs (the
  whole `tools/sweep.py`), `python3 tools/gen_dispatch_table.py LOG... > src/NyDispatchData.cpp` folds the logs (a name two
  dispatchers took is left out). **Regenerate it after adding a builtin or moving a name between dispatchers** - an unlisted
  name is merely slow, but a listed name moved to an EARLIER dispatcher would be answered by the old one. `NY_DISPATCH_VERIFY=1`
  turns the shortcut off and prints `[dispatch-mismatch]` when the chain's winner is not the table's; run the examples under it
  after such a change. Dispatcher ids are the numbers in `NythonExecutor::dispatchById` (chain order; 22 = re, 23 = sqlite).
- Library fast paths (each equal to the general path, vm_audit155): `datetime.datetime(...)` of in-range ints stores at once
  (20 -> 10 us); `date/datetime.strftime` without `%f %z %Z %:z` goes straight to the native formatter (140 -> 10 us);
  `csv.writer.writerow` of a list/tuple of plain str/int/float fields (35 -> 18 us, the rest is StringIO.write);
  `NythonFile.write` of a str and `NythonFile.__next__` skip their checks (file write+iterate 18 -> 6 us per line).

## Round 92 (speed): the cache of parsed modules (see `HANDOFF.md` §0z22)

- **An import no longer lexes and parses an unchanged file**: `src/NyAstCache.cpp` (`nyast::Probe`) writes the tree
  `Parser::parse()` returned to `__pycache__/<name>.nython-ast` (beside `.nython-pyfront`, same directory and writing rules:
  `-B`, `PYTHONDONTWRITEBYTECODE`, `sys.dont_write_bytecode`, `PYTHONPYCACHEPREFIX`, only inside an import's `CacheScope`)
  and reads it back. Hooked in both engines' module loaders and quoted imports (`runModuleFile`, the quoted-import branch of
  `evalImport`, the VM's `load_module_file` and its quoted branch); never the main file, `exec`, `-c` or the prelude.
  `import re, datetime, json, csv, os, tempfile, collections, logging`: 1,054M -> 700M instructions (interpreter), 981M -> 626M
  (VM); the import part of the wall time -30% / -36%. What remains is the modules' own top-level execution.
- **An entry is valid for**: the file's size and content hash (not its mtime), the build (`__DATE__ __TIME__` of Lexer.cpp,
  Parser.cpp, NyScope.cpp and NyAstCache.cpp: the IDE binary and the CLI share entries, any rebuild invalidates them),
  `nypyfront::cache_revision()`, `-O`, `-X no_debug_ranges`, the program's spelling of True/None, and a hash of its payload.
  **Not used** while a language extension is registered (`DynamicLangRegistry::version() != 0`), while NyScope warnings are
  collected (`-W nython-scope`), or with `NY_ASTCACHE=0`. A moved/copied tree is a hit: the tokens' file name is rewritten to
  the current path. `NY_ASTCACHE_LOG=1` prints `[astcache] hit|miss|store|nostore|off PATH` per decision.
- **What is stored is what the parser made**: every node type's persistent fields are listed once, in the `F()` overloads of
  NyAstCache.cpp, read by Writer, Reader and Cov (so writing and reading cannot disagree). The interpreter's inline caches
  (`io.skip(...)`) are not stored. Shared sub-nodes stay shared (back-references). The parser's temporaries' counters
  (`__dec3__`, `__cmp5__` ...) are file-level in Parser.cpp (`counters`/`bump_counters`) and moved past the entry's.
- **When you add a field to a node (ASTNodes.hpp) or a node type**: list it in `F()` (persist it, or `io.skip` it with a reason)
  and in `NY_NODE_TYPES`/`make()`; then run `nython --ast-cache-coverage` (the bytes no field accounts for: padding only) and
  `nython --ast-cache-check FILES...` (hidden flags: each file is parsed, written, read back, and the VM's compilation of the two
  must be identical text; 1,349 of the repository's files pass) - the sweep alone cannot see a forgotten field.
  **When what the parser/NyScope/Lexer accepts or builds changes**: rebuilding is enough (the build id); when only the
  CPython front end's verdicts change, raise `kCacheRevision`.
- **Side effects of `Parser::parse` that a hit must reproduce**: the counters above, and NyScope's `py_files()` registry
  (`register_python_file`, recorded in the entry). A new global written by parsing/NyScope needs the same treatment.
- **The startup prelude is cached the same way** (`Probe::for_text`): the exception-class stub, the prelude and every lazily
  loaded mirror chunk have no file, so their entries live in the installation's library directory - the first directory of
  `nyrt::stdlib_dirs()` that holds `stdlib.ny` - as `__pycache__/_nyexc.ny.nython-ast`, `_nyprelude.ny.nython-ast` and
  `_nymirror_<chunk>.ny.nython-ast` (the key is the text's hash; the program's spelling of True/None is left out of it, so a
  `.py` and a `.ny` program share the entry; `PYTHONPYCACHEPREFIX`, `-B`, `NY_ASTCACHE=0` apply as for modules; a library
  directory that cannot be written just parses as before). `-c pass`: 188M -> 62M instructions on the interpreter, 214M -> 88M
  on the VM (parsing the prelude was two thirds of every start). **A new place that parses program-independent text at start
  goes through `Probe::for_text`, never through the lexer directly.**
- **Other start-up costs found by the same profile** (callgrind, `-c pass` and `import sys`): `DECLARE_ENUM_WITH_TYPE`'s name
  maps were `static` in the header - built from the enumerator list by a stringstream in each of ~90 translation units at every
  start (a fifth of the instructions) - now `inline` (one per program); `lib/builtins.ny` bound its ~1,600 names through the
  Python-level `globals()[k] = v` (3 us a name) - `import sys` 11.5 -> 5 ms - and now sets them on the module object; the
  prelude's tree is never freed at exit.
- **Tests that look at `__pycache__`**: a `.ny` import now leaves one too. vm_audit130 (the pyfront cache) runs with
  `NY_ASTCACHE=0`; nypip's uninstall removes `.nython-ast` with the module; vm_audit153 gives nyx a private temp dir.

## Round 93 (speed): re, json, sorted (see `HANDOFF.md` §0z23)

- **A match loop over one text was quadratic**: `pattern.match(text, pos)` once per token. Two causes, both fixed: the
  `Match` was built with `len(string)` (a scan of the whole text when it is not ASCII: `nypy::u8_len`) and the native
  decoded the whole text to code points on every call. `Match` now keeps `_pe` (None, or the `(pos, endpos)` as given) and
  works `pos`/`endpos` out when they are read; src/builtins/nyre.cpp decodes a long (>= 512 bytes) non-ASCII subject once
  (`decode_subject`: one cached entry, found by size and `memcmp`, never by address, so no lifetime question). 120,000
  non-ASCII characters tokenized: 17 s -> 0.5 s (interpreter), 14 s -> 1.7 s (VM). **A native that takes a str must not
  scan or decode it per call when callers pass the same long text again and again.**
- `Match.group(g=0, *rest)`, `__getitem__`, `start`/`end`/`span` take the common call straight (`try: if g >= 0:
  self._d[self._p._t + g]`; a name, a float or an out-of-range group raises inside the try and takes the checked path);
  `Match` holds four attributes, not six (`_t` is the pattern's). `search` + two `group()`: 165K -> 105K instructions.
- **`prepareCallable(fn)`** (NythonExecutor.hpp): an object whose class defines `__call__` as a plain method becomes that
  method bound to it, once, for `sorted` / `min` / `max` (src/builtins/pycore.cpp) and `list.sort`: a call through
  `callFunctionValue` -> `callMethod(inst, "__call__")` cost ~9,000 instructions more than a lambda's. `key=itemgetter(1)`
  17,400 -> 9,200 instructions per element. A `__call__` that is a staticmethod, a property or a descriptor is left to the
  general path. Any new native that calls one callable per element should do the same.
- `operator.itemgetter`/`attrgetter` read one precomputed field in the one-name case (`_i`, `_plain`/`_n`).
- **`json.loads` with no options** (lib/json/__init__.ny) scans through `_json_scan` itself, behind one guard
  (`_default_decoder is _DD0 and JSONDecoder.raw_decode == _RAW0`); the BOM check moved into the failure path (a BOM never
  starts a document, so the scan fails there). 83.6K -> 41.9K instructions for a small document. `decode()` and
  `encode()` compared `self.__class__.raw_decode` with `JSONDecoder.raw_decode` read again - a method with itself - so a
  patched class method was ignored (CPython calls it): they compare with the function the class was defined with
  (`_ORIG_RAW_DECODE`, `_ORIG_ITERENCODE`).
- **Measure Nython code by instruction counts, not wall time**: the same binary varies 40% from run to run here.
  `valgrind --tool=callgrind` on N and on 1 iterations, difference / N (a script in the scratchpad did it; the numbers in
  HANDOFF §0z23 are such counts).
- Found and not done (HANDOFF §0z23): `len(s)`, `s[i]`, `s[a:b]`, `s.find(x, i)` are O(n) per call (240,000 characters:
  5-10 us ASCII, 350-600 us non-ASCII), so a loop indexing a long str is quadratic; instantiating a class costs ~8,000
  instructions plus ~2,200 per `self.x = v`; the VM copies a str argument per native call.

## Round 93b (speed): the index of a long string (see `HANDOFF.md` §0z24)

- `len(s)`, `s[i]`, `s[a:b]`, `find`/`count`/`startswith` counted characters from the start of the text on every call; they
  now use a `nypy::StrIndex` (NyStr.hpp: ASCII flag, character count, byte offset of every 64th character) - kept with the
  string on the interpreter (`nyheap::Str::ix`, `strIx(v)` / `strChars(v)`, texts of 512 bytes or more), found by content
  (`shared_index`, one entry, size + `memcmp`) on the VM and in natives. 240,000-character `s[i]`: 355 us -> 0.4 us
  (interpreter, non-ASCII), 442 -> 14.5 us (VM, the copy of the string it makes per operation remains).
- **A str is immutable and its index belongs to it**: anything that would change `Str::s` in place must drop `ix`. New str
  helpers take an optional `const StrIndex*` last and build an `IxRef` at their start; a short non-ASCII text has none.
- `callMethod` no longer copies a str's text for each method call.

## Round 91 (main session, part 4): the language's open items (see `HANDOFF.md` §0z19)

- **PEP 695 / 646 syntax** (`def f[T]`, `class A[T]`, `type X[T] = ...`, `*args: *Ts`): the
  parser binds the type parameters as plain names *before* the statement
  (`typing._ny_tparam`), sets `__type_params__` after it, appends `Generic[...]` to a
  class's bases; `type` statements are lazy `typing.TypeAliasType`s. They **leak into the
  enclosing scope** (a documented deviation). `ast.parse` has `type_params` and `TypeAlias`.
- **`sys.monitoring`** (PEP 669) is `lib/_sysmonitoring.ny` over `sys.settrace`/`setprofile`,
  reached through the prelude's `sys.__getattr__`; INSTRUCTION/JUMP/BRANCH cannot fire.
- `class C implements A, B` is both on the interpreter now; `calendar.Month`/`Day` (3.12).
- **A native that builds a map from arbitrary strings stores `nypy::key_of_str(key)`** (a raw `__x` key is an internal marker and is hidden: `os.environ` lost `__*` variables) and reads keys with `nypy::key_payload`.
- NameError for a closure reading a name its enclosing function binds later is CPython's "cannot access free variable" (`VariableNode::free_read`).
- Header edits recompile ~85 units: batch them, one `make` at a time.
- Tests: vm_audit136 (PEP 695, passes under python3.12), vm_audit137 (sys.monitoring, calendar;
  passes under python3.12), vm_audit138 (interfaces, Nython-language), vm_audit139 (free variables, `__` environment variables; passes under python3).

## Round 91 (main session, part 3): the OS resources layer, psutil and nysys (see `HANDOFF.md` §0z18)

- **`lib/psutil.ny`**: psutil 7.2's API (Linux complete) over /proc, /sys and ioctl,
  in the subset CPython runs; `python3 tools/psutil_diff.py` compares it with the
  host's real psutil (public names and machine-independent values; a sweep row).
  `import psutil` finds it unless the real one is installed first on the path.
- **`lib/nysys.ny`**: what the agents see and how they act - an EWMA control-chart
  `ResourceMonitor` with Schmitt alarms, PSI (`/proc/pressure`), a `Governor` that holds a
  process tree to a CPU percentage by SIGSTOP/SIGCONT duty cycling steered by a PI
  controller with anti-windup, memory caps, `snapshot()`/`advise()`. **Never signal a
  process without `_check_target`** (init, this process and its ancestors are refused),
  and anything that stops a process must continue it on every exit path.
- nyx tools: `system_overview`, `process_info`, `disk_usage`, `net_connections`,
  `resource_watch` (read); `limit_process`, `cap_memory`, `set_priority`, `kill_process`
  (system). **A planner rule for a new domain goes before the generic "what is X" /
  "check X" rules.**
- Tests: vm_audit134 (psutil; passes under python3 with the real psutil), vm_audit135 (nysys, nyx's resource directives).

## Round 91 (main session, part 2): nytorch after PyTorch (see `HANDOFF.md` §0z17)

- `python3 tools/nytorch_api_diff.py [-v]` lists the public PyTorch names nytorch lacks
  (634 / 636 covered, from 258); `--check tools/nytorch_api_baseline.json` is a sweep row.
  `python3 tools/vm_audit133_spec.py` (with PyTorch importable) regenerates
  `examples/vm_audit133.ny`: one expression per case, evaluated by PyTorch and by nytorch.
- New: `lib/nytorch/{torch_ops,linalg,optim_api,nn_functional,nn_modules,torch_api}.ny`
  (loaded by `core.ny`), natives `nt_cumulate/cumarg/argsort/scatter/linalg` and 25 more
  unary functions in `src/builtins/nytensor.cpp`.
- **`Tensor.slice` is `slice_dim`**: a class with a `slice` method loses `x[a:b]`. A
  function attached to a class makes a bare `slice(...)` call that class's method - use
  `_o_slice`. A function stored on a class is bound (namespaces keep plain functions as
  instance attributes). **`x.grad` is a Tensor** over the list in `x._g`: kernels and
  optimizers use `_g`. Module parameters are in registration order; `Sequential` keys are
  `0.weight`. `torch.nn`, `torch.optim`, `torch.autograd`, `torch.func`, `torch.linalg`
  are namespace objects (`torch.nn.Linear`, `torch.nn.functional`, ...).
- Not done: second-order autograd (`create_graph`: hessian/hvp use finite differences of the
  exact gradient), real dtypes (float64 with int/bool tags), sparse/complex/fft/jit/CUDA.

## Round 91 (main session): nyx, the terminal's shell (see `HANDOFF.md` §0z16)

- **`nython -m nyx "directive"`** (`lib/nyx/`; `nyx <directive>` in the IDE's
  terminal): plans a directive (offline, deterministically, resolving names,
  pronouns and descriptions against the project) and runs tools through a
  gate: modes ask/auto/yes/plan, risk classes, the audit event
  `nyx.tool.<name>` (a `lib/nyaudit.ny` policy can deny it), diffs shown
  before writes, **a write that breaks a parsing file is refused**, every
  change set journaled in `.nyx/journal.json` (`nyx --undo`). `--backend
  claude` lets Claude choose the tool calls (raw Messages API, same tools).
  **A new tool goes in `lib/nyx/tools.ny`'s `build_registry()` with its risk
  class; anything that writes goes through `Session.write`.**
- **The terminal's `shell`** (`lib/ide_pty.ny`, methods in `ide_cb.ny`): a
  real shell on a pty drawn from `lib/_nyvt.ny`; `_pty_key` forwards what the
  IDE does not reserve (`_pty_reserved`). `PtyShell` is POSIX only.
- The file walker (`walk` in text.cpp) skips symbolic links to directories.
- **Not done in round 91**: the language's open items (three sub-agents were lost to the usage limit; the psutil layer was done in part 3).
- e2e: `nyx`, `pty`.

