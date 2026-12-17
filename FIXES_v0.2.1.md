# Nython v0.2.1 — SDL3 window creation fix

## The reported symptom

```
bin\Release\nython.exe
[Nython] Window creation failed (SDL3 none is loaded).
[Nython] SDL_CreateWindow returned NULL with no error message.
[Nython] Possible causes:
[Nython]   1. GPU drivers outdated - update them and reboot
[Nython]   2. Running inside Remote Desktop or VM without GPU
[Nython]   3. SDL3.dll is 32-bit but nython.exe is 64-bit
[Nython]   4. Missing Windows system DLL (run: dxdiag)
```

**All four of those "possible causes" were wrong.** Your GPU drivers, Remote
Desktop, DLL bitness and system DLLs were never the problem. SDL was never
even called.

## Root cause

`launch_ide()` in `src/main.cpp` executed `nython_ide.ny` through the bytecode
VM:

```cpp
if (ast) vm2->run(ast);
```

The bytecode VM (`include/VirtualMachine.hpp`) registers its own small table of
native functions — `print`, `len`, `time_ms`, `json_encode`, and so on. It
contains **zero** `gui_*` entries (`grep -c "gui_" include/VirtualMachine.hpp`
returns 0) and no `lang_*` entries either. It knows nothing about the module
dispatch chain in `NythonExecutor::callBuiltin`, which is where `dispatch_gui`
lives.

So inside the IDE every `gui_*` name resolved to nothing and evaluated to
`none`:

* `gui_create_window(...)` returned `none` **without ever reaching
  `SDL_CreateWindow`**, so `Window.create()` returned `false`.
* `gui_get_error()` returned `none`, so `lib/gui.ny` skipped its "Cannot open
  window: <real reason>" branch.
* `gui_sdl_version()` returned `none`, which is what printed the literal text
  `SDL3 none is loaded` — that "none" was a missing builtin, not a missing DLL.

The interpreter path was always fine. `run_file()` uses `NythonExecutor`, which
is why `nython.exe examples/check_sdl.ny` reported SDL 3.x correctly while the
no-argument IDE launch failed. That discrepancy was the whole bug.

## Fixes applied

### 1. `src/main.cpp` — the actual fix

`launch_ide()` now executes the IDE through `NythonExecutor`, the same engine
`run_file()` already used, so the full builtin dispatch chain (`dispatch_gui`,
`dispatch_lang`, `dispatch_tensor`, ...) is available:

```cpp
if (ast) {
    NythonExecutor exec((Runnable*)vm2.get());
    exec.execute(ast);
}
```

This fixes the entire class of bug, not just the window: every `gui_*` and
`lang_*` call in the IDE (the Lang Workshop panel included) was affected.

### 2. `src/builtins/gui.cpp` — make failures self-describing

* `gui_create_window` with fewer than 6 arguments used to `return NONE_VALUE`
  silently, leaving `g_sdl_error` empty and producing a phantom
  "SDL_CreateWindow returned NULL" report. It now sets a real error message.
* Non-positive window dimensions are caught and reported, then clamped to
  640x480 instead of being handed to SDL as-is.
* Window-creation errors now include the active video driver and the requested
  size, e.g.
  `SDL_CreateWindow failed with no SDL error [video driver: dummy, size 1600x960]`.
  A driver of `none` or `dummy` is the real signature of a headless/RDP session.
* `SDL_ShowWindow` + `SDL_RaiseWindow` are called after renderer setup.

### 3. `lib/gui.ny` — stop blaming the graphics driver

`Window.run()` now distinguishes the two failure modes. If
`gui_sdl_version()` returns `none`, the GUI builtins were never dispatched and
SDL was never called, so the message says exactly that instead of sending you
to `dxdiag`. The GPU-driver advice is only printed in the one case where it is
actually plausible: SDL was reached, returned NULL, and set no error text.

## Verification

Reproduced and verified on Linux by compiling the full interpreter against a
stub SDL3 whose `SDL_CreateWindow` returns `NULL` with an empty error string —
which reproduced your output byte for byte, including `SDL3 none is loaded`.

Instrumenting `Window.run()` in the failing build showed the smoking gun:

```
[DBG] w=1600 h=960 t=NythonIDE v3.0     <- dimensions were always fine
[DBG] direct ver=none                    <- gui_sdl_version()  -> none
[DBG] time_ms=1.78555e+09                <- VM native, works
[DBG] json=[1,2]                         <- VM native, works
[DBG] poll=none                          <- gui_poll_events()  -> none
[DBG] lang_version=none                  <- lang_* broken too
```

After the fix, the same probe reports `gui_sdl_version=user-data`,
`type()=builtin`, and `SDL_CreateWindow` is genuinely called.

* With a failing SDL stub the IDE now prints the true reason and the video
  driver.
* With a working SDL stub the IDE creates its window and runs its event loop
  with no errors.
* 12 assorted example scripts still pass; the `gui_tests` diagnostics and
  `examples/check_sdl.ny` still pass.
* Both `-DNYTHON_WITH_IDE=1` and `-DNYTHON_WITH_IDE=0` compile.

## What was NOT changed

Only these three files differ from your original archive:

```
lib/gui.ny
src/builtins/gui.cpp
src/main.cpp
```

Every other file in the archive is byte-identical to what you sent.

## Rebuilding on Windows

No project or build-flag changes are needed — `nython.cbp` already compiles
`src/builtins/gui.cpp` and links `SDL3`, `SDL3_ttf`, `SDL3_image`. Just rebuild:

Code::Blocks: **Build > Rebuild** (a plain Build may not pick up `main.cpp`).

Make sure `SDL3.dll`, `SDL3_ttf.dll`, `SDL3_image.dll`, `nython_ide.ny` and the
`lib\` folder sit next to `nython.exe`, then run `nython.exe` with no arguments.

---

# Round 2 — black window, frozen frame rate, container bugs

Reported after the first fix: *"the IDE is launching but it takes time and the
window is black."*

Those were **two separate bugs**, and neither was solved by threading.

## Bug A — bound methods lost `self` (this was the black window)

`nython_ide.ny` passes `self._main_loop` to `win.run(...)`. Reading a method off
an instance as a *value* returned the bare function with no instance attached,
so at call time every argument shifted left by one:

```
obj.m(a, b)          ->  self=obj, x=a,   y=b      (correct)
f = obj.m;  f(a, b)  ->  self=a,   x=b,   y=none   (silently wrong)
```

Inside `_main_loop`, `self` was therefore the **Renderer**. `self._frame_count + 1`
evaluated to `none`, and `self.handle_event(...)` / `self.draw(renderer)` resolved
to attributes that do not exist on a Renderer, so every panel silently no-op'd.
`__init__` had in fact run to completion — all 72 assignments were verified.

Measured over 20 seconds before the fix: **0 fill_rect, 0 lines, 0 text renders,
0 fonts opened.** The window was black because nothing was ever drawn. Nothing
errored, because attribute reads on the wrong `self` just yield `none`.

Fixed in `include/NythonExecutor.hpp`:

* `makeBoundMethod(fn, self)` captures the instance when a method is read off it.
* `applyBoundSelf(ptr, args)` re-supplies it at call time, in both `evalCall`
  and `callFunctionValue`.
* Binding is deliberately narrow: static methods, class methods, properties,
  builtins, lambdas and plain functions stored on instances are all excluded,
  and it only applies when the function actually declares `self`/`this` first.
  Otherwise binding would corrupt arguments rather than fix them.

## Bug B — `thread_sleep` was wrong by a factor of 1000 (this was the slowness)

`thread_sleep` forwarded straight to `time_sleep`, which takes **seconds**:

```cpp
if (name == "thread_sleep") return callBuiltin("time_sleep", args, ctx);
```

`lib/gui.ny` runs `thread_sleep(int(1000 / self.fps))` — so `thread_sleep(16)`
slept **16 seconds per frame**. Tracing confirmed 16001 ms between frames.
Every caller in `lib/` passes milliseconds (`frame_ms`, `interval_ms`,
`thread_sleep(10)`, `thread_sleep(1)`), so `thread_sleep` is now milliseconds.

## Performance work

* **Frame pacing** (`lib/gui.ny`): the loop slept a flat `frame_ms` *after*
  doing the frame's work, making the real period `work + frame_ms` instead of
  `max(work, frame_ms)`. It now sleeps only the remaining budget.
* **Text texture cache** (`src/builtins/gui.cpp`): the IDE issues ~85
  `draw_text` calls per frame, and each one re-rasterised the string with
  `TTF_RenderText_Blended` and re-uploaded a GPU texture *every frame*, for text
  that rarely changes. Now cached by (font, colour, string), bounded at 4096
  entries. The cache is cleared in `gui_destroy_window` **before** the renderer
  is destroyed — those textures are renderer-owned and would otherwise dangle.

Measured (20 s window):

| | before | after |
|---|---|---|
| frames | 2 | 433 |
| rects drawn | 0 | 22,958 |
| lines drawn | 0 | 259,934 |
| text rasterizations | 0 | **70** (uncached: 35,770) |

## Why the IDE is NOT run on a background thread

You asked for this; it should not be done. SDL window creation and event
pumping **must** happen on the main thread on Windows and macOS — moving them to
a worker thread breaks input and rendering outright. It also would not have
helped: the IDE was not blocked on parallelisable work, it was sleeping 16
seconds per frame. That is fixed at the source instead.

The remaining frame cost is interpreter-bound (the tree-walking evaluator
running ~600 draw calls of Nython per frame), not SDL-bound.

## Container bugs found by the regression sweep

Running all 314 examples surfaced three failures. All three were **pre-existing**
and unrelated to the changes above — each was reproduced with a minimal case
containing no classes at all — and all three are now fixed:

1. **`map.remove(key)` aborted the interpreter.** The `discard`/`remove` handler
   applied SET semantics and was not gated on the container actually being a
   set, so it intercepted maps and lists, scanned numeric indices, and threw
   `"<x> not in set"`. Now gated on `__set__`, with `remove`/`delete`
   dispatching on container kind: maps erase by key and return the removed
   value, lists remove by value and shift left.
2. **`list.contains(x)` returned `none`** because it was never implemented for
   lists — so `assert [1,2,3].contains(2)` failed with the element present.
   Implemented (`contains`/`includes`/`has`/`__contains__`).
3. **A method named after a builtin segfaulted the process.** `FileAssistant`
   defines `read_file(self, f)` whose body calls the builtin `read_file(f)`; the
   bare name resolves back to the method, recursing until the C++ stack blew.
   Added a call-depth guard (900) that raises a catchable `RecursionError`, and
   `main.cpp` now catches Nython's `std::string` exceptions instead of dying via
   `std::terminate`.

Also hardened: list removal used `Value::toString()`, which throws on USERDATA
(interned string) values — switched to `getStringValue()`.

## Verification

* **314 / 314 examples pass** (was 311 pass, 3 fail).
* IDE runs its event loop at ~433 frames / 20 s with a full render every frame.
* Layout confirmed by rasterising a real frame to an image: activity bar, file
  explorer, tab bar, editor with line numbers, minimap, bottom panel tab strip,
  status bar and AI chat panel all render in the correct positions.
* Both `-DNYTHON_WITH_IDE=1` and `-DNYTHON_WITH_IDE=0` compile.

## Files changed in round 2

```
include/NythonExecutor.hpp    bound methods, recursion guard, container methods
src/builtins/threading.cpp    thread_sleep -> milliseconds
src/builtins/gui.cpp          text texture cache + cache invalidation
lib/gui.ny                    frame pacing
src/main.cpp                  catch Nython string exceptions
```

## Not done: the UI redesign

You also asked for the IDE to be made "beautiful … Code::Blocks + VS Code."
That has not been attempted. It is an open-ended visual redesign of a
56,000-line UI, and here it could only be judged through a stub rasterizer that
draws text as grey bars — styling it that way would be guesswork dressed up as
work. Now that it renders at all, run it on Windows, screenshot it, and say what
specifically looks wrong; those are changes that can be reasoned about and
verified.

The next real performance win is a dirty-flag redraw: the IDE repaints its
entire UI every idle frame. That was left alone deliberately because it
interacts with the caret blink and confetti animations, and getting it wrong
reintroduces exactly the class of silent visual failure just fixed.

---

# Round 3 — the black window on a 1366x768 screen, and NythonIDE v4

The screenshot showed an almost entirely black window with one clipped line of
text at the very top edge. That was **not** a rendering fault. It was a sizing
fault.

## Root cause

`nython_ide.ny` v3 hardcoded its layout to 1600x960 — including literally
`var W = 1600` / `var H = 960` inside `draw()` itself, in ten places. On a
1366x768 display Windows clamps the window to fit the screen, but the layout
kept painting at the unclamped size, so most of the UI was drawn outside the
visible client area.

Compounding it: **there was no resize handler anywhere in the project.** Layout
was computed once in `__init__` and never recomputed, so the window could never
adapt.

## Two more bugs found while fixing it

1. **`gui.ny` aborted on every resize event.** The handler did
   `self.root.rect.w = self.width` with no null check. The IDE drives its own
   layout and never installs a root widget, so `root` is `none` — resize
   handling died there before `_on_resize` could ever fire.

2. **Bound methods stored in an attribute still lost `self`.** Round 2 fixed
   direct calls and callbacks, but not `self._on_resize(w, h)` — invoking a
   callable held in an instance attribute. Reproduced minimally:

   ```
   h.set_cb(o.handler); h.fire(1024, 600)
     ->  handler self.n=none w=600 h=none      (before)
     ->  handler self.n=7    w=1024 h=600      (after)
   ```

   Fixed by applying `applyBoundSelf` in the attribute-call path of `evalCall`
   as well. This is the third distinct call path needing it; see the note at the
   end.

## New builtins

`gui_get_display_size`, `gui_get_window_size`, `gui_set_window_size` — so the
IDE can size itself to the actual desktop instead of assuming one.

## NythonIDE v4

`nython_ide.ny` rewritten (1005 lines). Every coordinate derives from the live
window size, recomputed in `_layout()` and re-run on every resize event.

Layout follows the VS Code / Code::Blocks arrangement:

* menu bar with eight dropdown menus (shadowed, with shortcut hints)
* toolbar: Run button plus Run/Debug/Tokenize/AST/Disasm/Profile mode pills
* activity rail (Explorer, Search, Source Control, Run, Extensions)
* collapsible **and drag-resizable** sidebar with an indented file tree
* editor: tab strip, line-number gutter, syntax highlighting, current-line
  highlight, minimap
* bottom panel with a **drag-resizable splitter**: Output, Problems, Terminal,
  Debug, Tokens, Workshop
* status bar with live cursor position and current window size
* Ctrl+P / Ctrl+K command palette with live filtering and keyboard selection

Event handling covers hover tracking, per-region click routing, wheel, drag
state for both splitters, text input, and shortcuts (Ctrl+B sidebar, Ctrl+J
panel, Ctrl+P/K palette, F5 run, Escape dismiss).

## Performance

The first v4 build ran at 7.3 fps — worse than v3 — because it re-tokenised
every visible line and re-measured every token on every frame. Two caches fixed
it:

* **C++ metrics cache** in `gui_measure_text` — (font, string) metrics never
  change, but layout code asks once per text run per frame.
* **Nython highlight cache** in `_draw_code_line` — stores the finished layout
  (text, colour, resolved x offset) keyed by line content, so a frame does no
  tokenising and no measuring at all for unchanged lines.

| build | fps |
|---|---|
| v4 initial | 7.3 |
| + metrics cache | 15.6 |
| + highlight/offset cache | **19.6** |

That is with v4 drawing roughly twice the content per frame that v3 did.

## Verification

Layout was checked by rasterising real frames and scanning them, not by eye.

Horizontal scan at y=300 (window 1326x678):

```
x    0- 51   rail
x   52-309   sidebar
x  310-365   gutter
x  367-1233  editor
x 1235-1325  minimap
```

Vertical scan at x=700:

```
y    0-105   menu + toolbar + tab strip
y  106-123   current-line highlight
y  124-477   editor
y  479-651   bottom panel
y  652-677   status bar
```

Coverage test (framebuffer reset to sentinel magenta between frames so stale
pixels cannot fake a pass):

| case | undrawn inside window | painted past edges |
|---|---|---|
| startup 1326x678 | 0 / 899,028 | 1 px |
| resized to 1024x600 | 0 / 614,400 | 1 px |
| resized to 1500x900 | 0 / 1,350,000 | 1 px |
| clamped 960x560 | 0 / 537,600 | 1 px |
| narrow 900x560 | 0 / 504,000 | 1 px |

Before the resize fix the 1024x600 case painted 6,880 px past the right edge and
11,466 px past the bottom.

Also: **314 / 314 examples pass**, GUI tests pass, and both
`-DNYTHON_WITH_IDE=1` and `=0` compile.

## Note on the recurring bound-method bug

`self` has now had to be re-supplied in three separate places: direct calls,
`callFunctionValue`, and attribute-stored callables. Attribute reads, callbacks
and stored callables each resolve functions through their own code, so a fourth
path would fail the same silent way — arguments shift left, attribute reads
return `none`, and nothing raises. Consolidating function resolution into one
routine is the durable fix; the three patches are correct but they are patches.

---

# Round 4 — consolidating the calling convention

Round 3 ended with a warning: `self` had been re-supplied for bound methods in
three separate places, and a fourth call path would fail the same silent way.
This round removes the class of bug rather than patching another instance.

## The consolidation

Every invocation, on every path, must bind parameters — and `bindParams()`
already delegates to `bindParamsKw()`. That makes `bindParamsKw()` the one
choke point through which all calls pass.

`bindParamsKw()` now takes the callee pointer and supplies the captured instance
itself. The three scattered fixes and the `applyBoundSelf()` helper are gone;
call sites pass the pointer they already have. A new invocation path physically
cannot forget, because it cannot bind parameters without going through here.

The consolidation immediately proved itself: **bound methods stored in a list or
a map now work, and those paths were never patched individually.** They were
latent bugs that would have surfaced later.

It also got faster — removing the per-call argument-vector copy took the IDE
from 19.6 to **22.4 fps**.

## A fourth bug, found while testing the consolidation

Keyword arguments were silently dropped for **methods** (plain functions were
fine):

```
def plain(a, b): ...     plain(b=20, a=10)   ->  a=10   b=20    correct
class C: def m(self,a,b) c.m(b=20, a=10)     ->  a=none b=none   wrong
                         c.m(10, b=20)       ->  a=10   b=none   wrong
```

`callMethod()` had no keyword-argument parameter at all. It constructed an empty
map and threw the caller's real one away. It now accepts the map and forwards
it, and `evalCall` passes the keyword arguments it had already parsed.

## Regression test added

`examples/test_bound_methods.ny` pins the calling convention so none of this can
regress silently. It covers 22 checks:

* a method called directly, passed as an argument, stored in an attribute,
  stored in a list, stored in a map, and assigned to a variable
* zero-argument methods, varargs methods, and varargs through a bound reference
* keyword / mixed / positional arguments on both plain functions and methods
* `map.remove`, `list.remove`, `list.contains`, `set.remove`

All 22 pass.

## Verification

* **316 / 316 examples pass** (the only non-passing entry is `nython_ide.ny`
  itself, which opens a window and runs until the test timeout — expected).
* IDE layout still pixel-exact: 0 undrawn pixels inside the window and 1 pixel
  past the edge, both at startup (1326x678) and after a live resize to 1024x600.
* 22.4 fps, up from 19.6.
* Both `-DNYTHON_WITH_IDE=1` and `=0` compile.

## Cumulative summary

| round | bug | effect |
|---|---|---|
| 1 | IDE ran on the bytecode VM, which has no `gui_*` natives | window never opened; message blamed GPU drivers |
| 2 | bound methods lost `self` | black window — 0 draw calls per frame |
| 2 | `thread_sleep` forwarded to `time_sleep` (seconds) | 16 s per frame |
| 2 | `map.remove` hit the set handler | interpreter abort |
| 2 | `list.contains` unimplemented | returned none |
| 2 | method named after a builtin | stack overflow / SIGSEGV |
| 3 | layout hardcoded 1600x960, no resize handler | blank window on a 1366x768 screen |
| 3 | `gui.ny` resize path dereferenced a null root | resize handling never ran |
| 3 | bound methods in attributes lost `self` | resize callback got shifted arguments |
| 4 | `self` re-supplied in three separate paths | list/map-stored callables still broken |
| 4 | `callMethod` discarded keyword arguments | keyword args silently ignored on methods |

---

# Round 5 — the parser bug behind the original screenshot

To judge the UI I had to stop guessing at it, so the test harness was upgraded:
the SDL stub now uses **real DejaVu font metrics** (baked advance-width tables,
so `TTF_GetStringSize` agrees with what will actually be drawn) and emits a
**draw log** of every rect, line and text run with its string, colour, size and
position. A replay script re-renders that log with PIL using real fonts, and an
audit script checks every text run for clipping and overlap.

That immediately found the bug.

## Root cause of the original screenshot

The audit reported the output console drawing at **y=2 and y=20** — on top of the
menu bar, at the very top of the window. That is exactly what the first
screenshot showed: `.../project | 7 files loaded` clipped against the top edge
with the rest of the window dark.

`ide_editor.ny` defines:

```
def set_pos(self, x, y): self.x = x; self.y = y
def set_size(self, w, h): self.rect.w = w; self.rect.h = h
```

`Parser::blockOrStmt()` handled an inline suite by parsing **one** statement:

```cpp
if(see(TokenType::BraceOpen)||see(TokenType::Do)||see(TokenType::Indent))
    return block();
return statement();          // <- everything after the first ';' discarded
```

So `set_pos()` assigned `x` and silently ignored `y`; `set_size()` set `w` and
ignored `h`. The console kept its constructor `y` of 0 and drew at the top of the
window. Semicolons worked correctly at top level (`script()` and `stmt()` both
loop over them), which is why this was never noticed.

**This was a parser bug, not a layout bug.** It predates every version of the
IDE and would silently corrupt any inline multi-statement method in any Nython
program.

## Fix

`blockOrStmt()` now collects all semicolon-separated statements into a block.
The statement parsers consume the `;` themselves, so a `consumed_semi_` flag on
the parser records that an inline suite continues; `expressionStmt()` sets it and
no longer eats the newline when a semicolon terminated the statement.

Two mistakes made on the way, both worth recording:

* The first attempt rewrote *every* statement terminator in `Parser.cpp`. Leaving
  a stray newline unconsumed corrupted the parse. Reverted to the single site
  that matters.
* Adding `consumed_semi_` to `Parser.hpp` changed the class layout, and only
  `Parser.cpp` was rebuilt — an ODR mismatch that produced a glibc heap
  assertion on any input, including `print "hi"`. Rebuilding every dependent TU
  fixed it. Worth remembering when editing a header in this project.

## Verification

With real glyph metrics and the full draw log:

```
text runs:            178
outside window:       0
overlapping pairs:    0
console line at y=518  'NythonIDE v4 ready'
console line at y=536  'Workspace: /project  |  3 files loaded'
```

Panel body starts at y=516, so the console is now inside the panel. Before the
fix those two lines were at y=2 and y=20 and overlapped the "Tools" and "Help"
menu labels.

* **315 / 315 examples pass.**
* `examples/test_bound_methods.ny` extended to 25 checks — inline suites with
  two and three statements, and top-level semicolons. All pass.
* Layout still exact at 1326x678 and after a live resize to 1024x600: 0 undrawn
  pixels inside the window, 1 pixel past the edge.
* Both build variants compile.

## Performance — an honest note

Frame rate is **~15-16 fps** in this Linux harness with `main.cpp` built at
`-O2` (the level your Release build uses); `-O1` gives ~14. Profiling the frame
from inside Nython:

```
chrome=13ms  sidebar=6ms  editor=40ms  panel+minimap=15ms
```

The cost is ~178 interpreted `draw_text` calls per frame. Each runs
`Renderer.draw_text` -> `Font.ensure_loaded` -> builtin, so interpreter overhead
exceeds the actual drawing. Calling the builtin directly in the editor's inner
loop (resolving the font handle once per frame rather than once per token)
gained about 1 fps.

Two things were checked and ruled out as causes:

* **The highlight cache works.** Instrumented over 40 frames it performed
  **11 `tokenise_line` calls total** — one per distinct line, zero re-tokenising.
* **Optimisation level is not the explanation.** `-O2` measured 15.0 / 15.3 /
  15.7 fps across three runs, `-O1` 13.0 / 13.7 / 14.1.

Round 4 reported 22.4 fps. That figure is **not reproducible** and should be
disregarded. Per-frame draw counts are byte-identical between the two
measurements (178 text runs, 65 rects per frame in both), so no extra work is
being done — the same work simply took twice as long in the later runs. The most
likely explanation is contention on this single-core build container after
several hours of compilation, but that is a hypothesis, not something that was
demonstrated. **~15 fps is the number that has been reproduced repeatedly; treat
it as the measurement.**

Note this is a software-only environment. A real Windows build renders through
the GPU, so the drawing half of each frame will be cheaper; the interpreter half
will not.

The real fix is architectural, not another cache: the IDE repaints its entire UI
every idle frame. A dirty-flag redraw would cut that to near zero when nothing
changes, and it is the single largest win available. It remains deliberately
undone — the callback cannot skip the `present()` that `Window.run()` issues, so
suppressing the repaint without also suppressing the present risks showing an
undefined backbuffer, and that is not something this harness can detect. Doing
it properly means changing the `Window.run()` contract so the callback can
report "nothing changed", which is a design decision rather than a bug fix.

---

# Round 6 — dirty-flag repainting

The performance note in round 5 said the real fix was architectural and left it
undone because a callback could not skip the `present()` that `Window.run()`
issues. That contract belongs to this project, so it was changed rather than
worked around.

## The contract change

`Window.run()` now inspects the callback's return value:

* returning **`false`** means "nothing changed" — the frame is neither drawn nor
  presented
* returning anything else, **including `none`**, presents exactly as before

Both the draw and the present are skipped together, deliberately. After
`SDL_RenderPresent` the backbuffer contents are undefined, so skipping the
repaint while still presenting would show garbage. Skipping neither or both are
the only safe options.

Backward compatibility was tested rather than assumed: a callback that returns
nothing still presents every frame (31 frames drawn, 30 presented), and
`none != false` evaluates true in Nython, so no existing code changes behaviour.

## The IDE side

`NythonIDE` keeps a `_dirty` flag. It is set by any non-idle event, by
`on_resize`, and by `_layout()`. `_frame()` returns `false` when nothing is
dirty. The terminal panel draws a blinking caret, so it forces `_dirty` while it
is the active panel — that animation is the reason this was treated as risky,
and it is handled explicitly rather than hoped for.

## Measured

Over a 20-second idle run at 1366x768:

| | before | after |
|---|---|---|
| presents | ~300 | **1** |
| rects drawn | ~19,500 | **65** |
| lines drawn | ~109,000 | **364** |
| text draws | ~53,400 | **178** |

The UI is drawn once and then costs nothing until something happens.

Three behaviours were verified, not assumed:

1. **Idle** — one frame, then silence.
2. **Resize** — a synthetic `SDL_EVENT_WINDOW_RESIZED` triggers a second frame,
   laid out correctly at 1024x600 with 0 undrawn pixels inside the window.
3. **Animation** — with the Terminal panel active, presents continue normally
   (178 in 15 s), so the blinking caret still blinks.

Note the stub's synthetic-resize trigger had to be changed from counting frames
to counting event polls, because frames no longer advance while idle — the
harness was measuring something that had stopped existing.

"Frames per second" is no longer the right metric for this UI. The number that
matters now is the cost of one repaint, which is ~65 ms at `-O2` in this
software-only harness and will be lower on Windows where drawing goes to the
GPU.

## Verification

* **315 / 315 examples pass.**
* 24 regression checks in `examples/test_bound_methods.ny` pass.
* Text audit on a real frame: 178 runs, 0 outside the window, 0 overlapping
  pairs, console correctly inside the panel at y=518 / y=536.
* Layout exact at 1326x678 and after a live resize to 1024x600.
* Legacy `Window.run()` callbacks unaffected.
* Both `-DNYTHON_WITH_IDE=1` and `=0` compile.

---

# Round 7 — "the IDE is not even opening"

Reported immediately after round 6 shipped dirty-flag repainting. Two causes were
found; both are Windows-specific, which is why the Linux harness kept passing.

## Cause 1 — missing headers (likely build failure)

`src/builtins/gui.cpp` uses `std::pair` (metrics cache) and `std::hash` (cache
key hashers) but included neither `<utility>` nor `<functional>`. libstdc++ on
Linux pulls both in transitively via `<unordered_map>`; MinGW does not guarantee
that. A build that fails here leaves the previous `nython.exe` in place, and an
old executable running the new `.ny` files will not start the IDE correctly —
the old interpreter has neither the bound-method fix nor the parser fix.

Fixed by including `<utility>`, `<functional>` and `<string>` explicitly.

## Cause 2 — a real bug introduced in round 6

`gui_poll_events` only ever surfaced `SDL_EVENT_WINDOW_RESIZED` and
`SDL_EVENT_WINDOW_CLOSE_REQUESTED`. Every other window event was dropped.

That was harmless while the IDE repainted unconditionally. With dirty-flag
repainting it is not: if the window is mapped or exposed *after* the single
initial present — which is normal on Windows — no event ever marks the UI dirty,
so it never repaints and the window stays blank forever.

`SDL_EVENT_WINDOW_EXPOSED`, `SHOWN`, `RESTORED` and `FOCUS_GAINED` are now
surfaced as an `"expose"` event, which the IDE treats as a change like any other
non-idle event.

## Safety net

Relying on the platform to deliver expose events is exactly the kind of
assumption this project has already been burned by, so it is no longer the only
line of defence. The IDE now forces a repaint after 30 consecutive skipped
frames — about twice a second at 60 Hz. Worst case, if every expose event were
missed, the window still updates rather than freezing.

There is also an explicit off-switch at the top of `NythonIDE.__init__`:

```
self.repaint_on_change_only = true
```

Set it to `false` to restore unconditional per-frame repainting. **Change this
first if the window is ever blank or stops updating.** Verified: `false` gives
270 presents in 15 s, `true` gives 34 in 20 s.

## A harness bug found while fixing this

The stub's SDL event constants were wrong — `SDL_EVENT_WINDOW_RESIZED` was
0x204 where real SDL3 uses 0x206, and `CLOSE_REQUESTED` was 0x20E where SDL3
uses 0x210. Because the stub and its consumer shared the same header the tests
passed anyway. They now match SDL3's actual enum ordering, taken from the
upstream headers rather than from memory.

## Verification

* **315 / 315 examples pass**; 24 regression checks pass.
* Idle: 34 repaints per 20 s (safety net), down from ~300 before round 6.
* Resize still repaints correctly at 1024x600, 0 undrawn pixels.
* Off-switch verified in both positions.
* Both build variants compile.

## If it still does not open

The two causes above are fixed blind — without the actual error, one of them is
a guess. To narrow it down:

1. Run `nython.exe` from `cmd.exe` rather than by double-clicking, so any
   message is visible instead of vanishing with the console window.
2. Note whether the **build** succeeded. If Code::Blocks reported errors, the
   old executable is still there and nothing in this archive is running yet.
   Use **Build > Rebuild**, not Build — `NythonExecutor.hpp` and `Parser.hpp`
   both changed, so every translation unit needs recompiling.
3. `nython.exe examples/check_sdl.ny` exercises the SDL path without the IDE.
   If that prints a version, SDL and the builtins are fine and the problem is in
   the IDE layer.

---

# Round 8 — systematic bug sweep

## 1. Portability: 14 missing standard headers (probable cause of the failed build)

`gui.cpp` was not the only file using standard-library symbols without including
the header that declares them. libstdc++ supplies them transitively; **MinGW does
not guarantee that**, so these are exactly the kind of thing that fails on
Windows while passing on Linux.

An audit of every source file found 14 cases, all now fixed:

| file | added |
|---|---|
| `src/Container.cpp` | `<utility>` `<functional>` |
| `src/GarbageCollector.cpp` | `<chrono>` |
| `src/Lexer.cpp` | `<sstream>` |
| `src/Object.cpp` | `<utility>` `<cstring>` |
| `src/Thread.cpp` | `<thread>` |
| `src/Value.cpp` | `<functional>` `<cstring>` |
| `src/builtins/core.cpp` | `<utility>` |
| `src/builtins/lang.cpp` | `<utility>` |
| `src/builtins/network.cpp` | `<cstring>` |
| `src/main.cpp` | `<algorithm>` `<sstream>` |

Re-audit reports 0 remaining. POSIX-only includes (`unistd.h`, `dirent.h`,
`termios.h`, `pthread.h`) were checked separately and are all correctly
`_WIN32`-guarded.

## 2. A memory leak introduced in round 4 — fixed

`makeBoundMethod()` allocated a fresh binding every time a method was read as a
value, and never released any of them. The dedup check looked up
`fn_val.value.p` in `bound_self_`, but that map is keyed by the *new* bound
pointer, so it could never hit.

```
var f = o.m   (in a loop)
   200k iterations ->  109 MB
     2M iterations -> 1023 MB
```

Fixed with a `(method ptr, instance ptr) -> bound ptr` cache so re-reading the
same method off the same object reuses one binding. After:

```
   200k iterations -> 7.5 MB
     2M iterations -> 7.6 MB    (flat)
```

## 3. The interpreter never garbage collects — PRE-EXISTING, NOT FIXED

This is the most serious thing in this document and it is **not fixed**, because
fixing it safely is a refactor, not a patch.

Measured, 300,000 iterations each:

| workload | peak RSS |
|---|---|
| arithmetic only, no calls | **7.5 MB** (flat) |
| plain function calls | **171 MB** |
| string building | **96 MB** |
| list + map allocation | **753 MB** |

Arithmetic is flat, so this is not general heap growth. **Every interpreted
function call leaks roughly 550 bytes** — the per-call `Context` is allocated
with `new` and never freed — and every container allocation leaks its `Object`.

`GarbageCollector` exists and is fully written, but `NythonExecutor` never calls
it, and it manages its own `MemoryCell` heap that the executor's
`new Object(...)` allocations never enter. Wiring it up means routing every
allocation through the collector and implementing correct root marking across
contexts, closures and generators.

**It was deliberately not attempted here.** A partially-correct mark phase frees
objects that are still reachable, which turns a leak into use-after-free
crashes — strictly worse. This needs to be done deliberately, with the existing
regression suite as a safety net.

### What this means for the IDE

Measured RSS growth over 20 seconds of an idle IDE:

| | growth |
|---|---|
| repaint every frame | **533 MB / 20 s** |
| dirty-flag repainting (round 6) | **45 MB / 20 s** |

The dirty-flag change reduces the bleed about 12x purely by making far fewer
interpreted calls, which is a mitigation, not a cure. At ~1.1 MB per repaint the
IDE will still exhaust memory over a long editing session. **Until the collector
is wired up, treat the IDE as something to restart periodically.**

## Verification

* **315 / 315 examples pass**, **30 / 30 tests in `tests/` pass** (that
  directory had never been run before this round — all 30 pass).
* 24 bound-method regression checks pass.
* Warning sweep with `-Wall -Wextra` on all changed files: clean.
* Header audit: 0 remaining issues.

---

# Round 9 — feature-by-feature IDE testing

Previous rounds verified geometry: that regions land where the layout says and
nothing overlaps. That says nothing about whether clicking anything *works*. So
the harness gained a scripted event driver, and every IDE feature was driven and
its rendered result asserted.

## Harness: scripted UI walkthrough

The SDL stub now reads `NY_SCRIPT` and injects real SDL events, one per poll:
`move / down / up / wheel / key / text / resize / wait / shot / quit`. `shot`
captures the last presented frame's full draw log — every rect, line and text
run with string, colour, size and position — so assertions run against what was
actually painted.

Shipped as `tests/ide/`: `ui_script.txt` (the walkthrough), `expectations.py`
(assertions), `check_shots.py` (the evaluator), `README.md`.

**21 UI states, all passing.**

## Bug: the IDE repainted once per event instead of once per frame

`Window.run()` invokes the callback for every event in a poll batch, and the IDE
repainted on each one. A three-event batch (move, down, up) did three full
repaints for one present. Measured on a menu-open frame: **552 text runs where
187 was correct** — a 3x waste on every click, and far worse during a drag,
where motion events arrive in bursts.

`Event.is_last` now marks the final event of a batch, and the IDE repaints only
on that one. Verified: 552 -> 187.

## Omissions found by driving the UI — all fixed

These were drawn but wired to nothing, so they looked functional and were not:

1. **Dropdown menu items did nothing.** Any click inside an open menu simply
   dismissed it. Items are now hit-tested and dispatched through
   `_menu_action()`: Toggle Sidebar / Panel / Minimap, Command Palette, Run,
   Tokenize, Show AST, Disassemble, Lang Workshop, Terminal, New File, Save,
   Exit.
2. **Tab close buttons did nothing.** The `x` glyph was painted but never
   hit-tested. Closing now works, refuses to close the last remaining tab, and
   re-points the active tab safely.
3. **The terminal could not be typed into.** Prompt and blinking caret were
   drawn but no keystroke reached them. It now accepts text, backspace and
   Enter, and implements `help`, `clear`, `files`, `version`, with an unknown
   command message.

## What was verified working

Activity rail switching (Explorer / Search / Source Control), sidebar collapse
and restore, sidebar drag-resize (258 -> 368 px confirmed in the draw log),
editor tab switching (buffer contents change), file-tree selection opening
files, all six bottom-panel tabs, panel splitter drag (panel top 478 -> 380
confirmed), toolbar mode pills, Run / F5, command palette open / live filter /
arrow selection / Enter execution / Escape, Ctrl+B, Ctrl+J, Ctrl+P, editor click
and typing, mouse wheel, and window resize to 1024x600 and 1500x900.

## Test-harness bugs found in the process

Worth recording, because three "failures" were the test being wrong:

* Click coordinates were guessed instead of derived. Clicking (27,180) hits
  Source Control, not Search. Coordinates are now taken from the rendered
  positions in the draw log.
* `mustnot=['main.ny']` for a sidebar assertion was wrong — the tab bar always
  shows `main.ny`. Region-scoped assertions were added for exactly this.
* The overlap checker flagged modal overlays. A dropdown paints an opaque panel
  over the UI beneath, so sharing coordinates with covered text is correct; the
  checker reasons about draw order, not occlusion. Overlay shots are now exempt,
  and the reason is documented rather than the check silently weakened.

## Verification

* **21 / 21 IDE UI checks pass.**
* **315 / 315 examples pass**, **30 / 30 `tests/` pass**, 24 bound-method checks.
* Layout: 0 undrawn pixels inside the window.
* Both build variants compile.

---

# Round 10 — projects, folders, icons, and 332 unreachable builtins

## The big one: 347 builtins were implemented but never registered

Building "Open Folder" surfaced this. The module dispatchers implement **537**
builtins; the registration vector listed **197**. The other 340 were unreachable
— calling them returned `none` silently, exactly like the `gui_*` bug from round
1 but far wider.

Casualties included essentially the whole filesystem layer:

```
os_listdir  os_isdir  os_isfile  os_mkdir  os_path_join  os_path_basename
os_path_dirname  os_path_ext  os_exists  getcwd  listdir  path_join
read_file  write  fs_stat  fs_walk  ...
```

332 names are now registered (event/key-name string literals such as `"down"`,
`"escape"`, `"backspace"` were filtered out — they are compared against event
fields, not builtins). Verified before/after:

```
os_exists("/tmp")   none  ->  true
os_isdir("/tmp")    none  ->  true
os_listdir(...)     none  ->  13 entries
os_path_join("/a","b")  none  ->  /a/b
```

A related trap found while wiring this: `file_write`/`file_read` take a **file
handle**, not a path. The path-based pair is `write(path, text)` /
`read_file(path)`.

## Icons — drawn, not downloaded

`ide_icons.ny` draws 21 icons from renderer primitives on a 16-unit grid:
folder, folder_open, file, file_code, explorer, search, git, run, debug, ext,
settings, terminal, warning, close, chevrons, save, new_file, project,
breakpoint, output.

Downloaded SVGs were considered and rejected: SDL3_image does not rasterise SVG,
so an `.svg` could not be drawn without a new rendering dependency; bitmap
exports would need one asset per size and per theme colour; and third-party icon
sets carry attribution obligations that would ship with the project. Drawn icons
scale to any size, take the theme colour as a parameter, need no files and no
licence.

## Real projects and folders

`ide_project.ny` adds `Workspace` and `Project`, backed by the real filesystem.

* **Open Folder** scans an actual directory (`os_listdir` / `os_isdir`),
  directories before files, each group sorted, dot-entries hidden, lazily
  expanded per node.
* **New Project** creates the folder, a `src/` directory, a `main.ny` and a
  `.nyproj` manifest, then opens it as the workspace and opens its target.
* **Open Project** parses the manifest and restores that state.
* A `.nyproj` is plain `key = value` text in the Code::Blocks spirit, readable
  and editable without the IDE.

Because there is no native file chooser, these use a modal path prompt with
inline editing, Enter to confirm and Escape to cancel.

File menu is now: New File, New Project…, Open File…, Open Folder…, Open
Project…, Save, Save All, Close Folder, Exit — with `Ctrl+O`, `Ctrl+K` and
`Ctrl+Shift+N` bound.

Clicking a file in the tree now opens the **real file** into a new editor tab.

## Visual work

Vertical gradients on menu bar, toolbar and status bar instead of flat fills;
the active editor tab is lifted with side separators; the Run button has a
gradient highlight and a drawn play icon; the Problems tab carries a count badge
(with its tab widened so the badge cannot sit on the label — caught by the
overlap check); the file tree uses folder / chevron / file-type icons with the
workspace root shown in the sidebar header.

## Verification

* **25 / 25 IDE UI checks pass**, now including the project workflow: File menu
  contents, dialog open, typed path, and project creation — verified by finding
  `main.ny` and `NyIdeTestProj.nyproj` **on disk** afterwards.
* **315 / 315 examples**, **30 / 30 tests**, 24 bound-method checks.

---

# Round 11 — Code::Blocks editor features

## Find and Replace (Ctrl+F / Ctrl+H)

A floating bar over the editor, styled like the VS Code widget. Live search as
you type, match count shown as "3 of 17", Enter cycles forward, the active match
is highlighted in the editor and the view jumps to its line. Ctrl+H adds a
replace field; Tab switches fields, Enter replaces the current match,
Ctrl+Enter replaces all. Replacing invalidates the syntax-highlight cache so the
edited lines re-tokenise.

## Go to Line (Ctrl+G)

Reuses the modal prompt, clamped to the buffer length.

## Breakpoints (F9, or click the gutter)

Code::Blocks-style gutter breakpoints, stored per file as `title:line` and drawn
as a red dot beside the line number. The **Debug** panel lists them with a live
count and tells you how to set one when empty.

## Verification

The suite grew from 25 to **32 UI states, all passing**: find bar opening with
"0 matches", live matching, cycling, replace-all applying to the buffer,
breakpoint set via gutter click, and the Debug panel listing it.

Two harness lessons, both worth recording because they were my errors rather
than the IDE's:

* The Problems count badge widened its tab, which shifted every panel tab to the
  right. A hard-coded click coordinate then landed on Terminal instead of Debug.
  Coordinates are now read back from the draw log.
* The suite resizes the window to 1500x900 near the end, so steps appended after
  that ran against different geometry. The script now restores 1326x678 before
  the appended block. A test that silently measures the wrong thing is worse
  than one that fails.

Full status: **32 / 32 UI checks**, **315 / 315 examples**, **30 / 30 tests**,
24 bound-method checks.

---

# Round 12 — caret, real compilation, debugging, full menu coverage

## The text cursor, and why clicks were landing in the wrong place

There was no caret at all. Worse, click-to-position was silently wrong:
`RichEditor` uses `line_h = 20` and subtracts its own `gutter_w = 56`, but the
IDE paints the gutter itself and sets the editor's rect to start *after* it. So
every click was offset by about seven columns and one row.

Fixed by giving the editor the IDE's real metrics (`gutter_w = 0`,
`line_h = LINE_H`, `char_w` measured from the actual mono font) and adding a
blinking caret drawn at the measured pixel width of the text before the cursor,
so it lands correctly on proportional as well as fixed-width glyphs. The caret
marks the frame dirty while blinking, the same mechanism the terminal prompt
uses, and is forced solid while typing.

Verified in the draw log: a 2x16 accent rect at the cursor position.

## Compilation and run are real now

`Run` / `F5` previously printed a hard-coded "finished in 12 ms". It now:

1. saves the active buffer to its real path,
2. locates the interpreter (`./nython`, `./nython.exe`, `bin/`, `bin/Release/`,
   `$NYTHON_EXE`, then PATH),
3. executes it with the appropriate flag for Run / Tokenize / AST / Disasm,
4. captures stdout and stderr, strips ANSI escapes, and writes them to Output,
5. parses diagnostics into the Problems panel and sets the build state.

Confirmed end to end: running `main.ny` printed `1` and reported
`finished in 754 ms`. With no interpreter on PATH it correctly reports
`sh: 1: nython: not found` and `failed with 1 problem(s)` — a missing
interpreter is a failed build, not a silent success.

## Every menu entry now does something

Previously only a handful were wired. Now implemented: Undo (50-deep snapshot
stack), Cut / Copy / Paste (line-based, with a clipboard), Find, Replace, Go to
Line, **Find in Files** (searches every code file in the workspace and lists hits
in Problems), Start Debugging, Step Over / Step Into, Toggle / Clear All /
Show Breakpoints, Settings, Documentation, Keyboard Shortcuts, About Nython
(reports live `lang_version()` and `gui_sdl_version()`).

## Debugging

Start Debugging stops at the first breakpoint and marks that line with an amber
highlight and a gutter arrow; F10 / F11 step; the Debug panel lists breakpoints
live. With no breakpoints set it runs to completion instead.

## Status bar is interactive

Segments for cursor position, problem count, breakpoint count, encoding,
language and window size. The first three highlight on hover and are clickable —
they open Go to Line, the Problems panel and the Debug panel. The brand block
turns red when the last build failed.

## Other

Editor scrolling now drives the drawn viewport (previously the editor always
painted from line 1 regardless of scroll), with a proportional scrollbar.
Modified tabs show a dot instead of a close glyph. Ctrl+S / Z / C / X / V bound.

## Verification

**36 / 36 UI checks** (up from 32), **315 / 315 examples**, **30 / 30 tests**,
24 bound-method checks. The suite now covers caret placement, typing, undo and
clipboard.

---

# Round 13 — real cursors, breadcrumbs, and editor polish

## Mouse cursors (new builtin)

`gui_set_cursor(name)` wraps `SDL_CreateSystemCursor` / `SDL_SetCursor` with
lazy creation and caching. Names: arrow, ibeam, hand, wait, progress, crosshair,
sizewe, sizens, move, no.

The IDE now changes the pointer by region: **I-beam** over editor text,
**EW-resize** on the sidebar grip, **NS-resize** on the panel splitter, **hand**
over the menu bar, activity rail and clickable status segments, arrow elsewhere.
Verified in the draw log by the cursor id actually set: `2` (TEXT) over code,
`12` (POINTER) on the rail, `8` (EW_RESIZE) on the sidebar grip, `9` (NS_RESIZE)
on the splitter.

While testing this the splitter grab zone turned out to be 4px, which is hard to
hit deliberately. Both splitters are now 6px and the sidebar grip 5px, matching
the feel of VS Code's.

## Breadcrumbs

A path strip between the tab bar and the editor: workspace › folder › file ›
enclosing symbol, with chevron separators. The last crumb is resolved live by
scanning upward from the cursor for the nearest `def` or `class`, so it tracks
where you are in the file.

## Editor rendering

* **Indent guides** — a faint rule every four columns of leading whitespace.
* **Bracket matching** — the bracket under the cursor and its partner are
  outlined; scans in the correct direction for both opening and closing
  brackets and respects nesting depth.
* **Scrollbar** — proportional, appears only when the buffer overflows.

## Toasts and tooltips

Transient notifications in the lower right with a coloured accent bar and icon,
expiring after ~3 s, used for save and build results. Hovering an activity-rail
icon shows its label in a tooltip, since the rail is icon-only.

## Verification

**36 / 36 UI checks**, **315 / 315 examples**, **30 / 30 tests**, 24
bound-method checks, both build variants compile. The breadcrumb bar moved the
editor down 24 px and every existing UI check still passed, which is the point
of asserting on rendered output rather than on coordinates.

---

# Round 14 — context menus, autocomplete, and a parser bug they exposed

## Parser: `if (A) or (B):` was a syntax error

Writing autocomplete needed `if (ch >= "a" and ch <= "z") or ch == "_":`, which
would not parse. `Parser::ifStmt()` consumed the opening paren unconditionally,
then `expression()` stopped at the closing paren, then `mustBe(ParenClose)` ran —
so anything following the group hit the colon check and failed:

```
if (a > 0) or (b < 5):     ->  Unexpected token: :
var r = (a > 0) or (b < 5) ->  fine
if (a > 0 and b < 5):      ->  fine
```

The paren is now only consumed for the walrus form `if (var n = expr):`;
otherwise `expression()` owns it and parses the whole condition including
sub-groups. Same fix applied to `elif`. Four checks added to
`examples/test_bound_methods.ny` covering `if (A) or (B)`, `if (A) and (B)`,
`elif (A) or (B)`, and that the walrus form still parses.

## Right-click context menus

Menus for the editor (Cut / Copy / Paste / Go to Line / Toggle Breakpoint /
Run), the file tree (Open / Reveal / Copy Path / Set as Workspace), the tab bar
(Close / Close Others / Copy Path / Save) and empty chrome (view toggles). They
flip to stay on screen near an edge, highlight on hover, and dismiss on Escape
or an outside click. The harness gained an `rdown` command to inject
right-clicks.

## Autocomplete (Ctrl+Space)

Suggestions are language keywords plus every `def`, `class` and `var` name in
the current buffer, de-duplicated and filtered by the word before the cursor.
Arrow keys move, Enter or Tab accepts and inserts only the missing suffix,
Escape dismisses. The popup follows the caret and flips left near the window
edge.

## Testing notes

Every feature was driven through the harness, and three of the failures were the
test rather than the code:

* A context-menu click at y=260 hit "Paste", not "Toggle Breakpoint" — menu item
  coordinates are computed from the item list, not guessed.
* The autocomplete test passed for the wrong reason: `must=['class','def']`
  matched the *editor text* behind the popup rather than the popup itself.
* Made deterministic by typing a known prefix — which then failed twice more,
  first because the cursor sat after a word ending in "ny" (prefix "nyc"), then
  because End left it at the end of that same word. It now opens a fresh line
  first, so the prefix is exactly what the test typed.

The second of those is the one worth remembering: a test that passes by matching
unrelated content is worse than one that fails.

## Verification

**42 / 42 UI checks** (up from 36), **315 / 315 examples**, **30 / 30 tests**,
28 bound-method and parser checks.

---

# Round 15 — text selection

The editor had a caret but no selection: you could not highlight a range, and
Copy/Cut always worked on the whole line.

## Model

An anchor plus the buffer cursor as the moving head. `_sel_range()` returns the
pair in document order and reports `none` for an empty selection, so callers
never have to reason about direction.

* **Shift + arrows / Home / End** extend; the same keys without Shift collapse.
* **Click and drag** selects; the anchor is set on mousedown, the head follows
  the pointer, `_pos_at()` converts pixels to (row, col) by measuring the actual
  glyph widths rather than assuming a fixed character cell.
* **Copy / Cut** use the selection when there is one and fall back to the whole
  line when there isn't.
* **Typing, Enter or Backspace with a selection replaces it**, taking an undo
  snapshot first.

## Testing

Each path was driven through the harness. The selection is asserted **as
painted pixels**, not just by its status message: a new `has_selection_highlight()`
check scans the draw log for a rect in the selection colour wider than 5 px.
That matters here — `Copied selection` in the status bar proves the code ran,
not that anything was highlighted.

One failure was again the test rather than the code: the drag test picked
y=166, which is a blank line in `main.ny`, so the selection was legitimately
empty and no highlight was drawn. Moved to a line with content.

## Verification

**47 / 47 UI checks** (up from 42), **315 / 315 examples**, **30 / 30 tests**,
28 bound-method and parser checks, both build variants compile.

---

# Round 16 — symbol outline and a light theme

## Symbol outline

A sixth activity-rail view, in the spirit of Code::Blocks' symbol browser: every
`class` and `def` in the active buffer, indented by nesting depth, with its line
number on the right and a distinct icon per kind. Clicking a symbol jumps the
editor to that line. The list is rebuilt from the buffer on each draw, so it
follows edits without a refresh step.

## Light theme

`IDETheme` now holds a `dark` flag and an `apply()` that assigns a full palette
for either mode, including semantic entries the code previously hard-coded:
`chrome_hi`, `gutter_bg`, `minimap_bg`, `status_bg`, `overlay`, `field` and
`scrim`. Every literal colour in the drawing code was replaced with the
corresponding theme entry, so overlays, dialogs, input fields and the modal scrim
all follow the theme rather than staying dark on a light background.

Toggled by **Ctrl+Shift+T**, the View menu, or the command palette.

## Testing

Both features driven through the harness, and the theme is asserted **from the
painted background pixel**, not from its status message — a toggle that updated
the label but not the palette would otherwise pass:

```
theme_dark        background (13, 15, 26)
theme_light       background (243, 244, 248)
theme_dark_again  background (13, 15, 26)
```

The outline jump test initially failed because it clicked the fourth row of a
list with three symbols, so nothing happened. That is the test being wrong
again, not the code — corrected to a row that exists.

## Verification

**52 / 52 UI checks** (up from 47), **315 / 315 examples**, **30 / 30 tests**,
28 bound-method and parser checks.

---

# Round 17 — the light theme made usable

Round 16 shipped a light theme and I flagged that it was incomplete: the chrome
followed the theme but `SyntaxHighlighter` kept its own hard-coded palette, tuned
for a near-black editor background. Keywords at `(196, 148, 255)` on a
`(252, 252, 254)` background are washed out to the point of being unreadable, so
the theme was present rather than usable.

## Fix

`SyntaxHighlighter.set_dark(on)` now swaps all thirteen token colours. The light
palette darkens and saturates every entry — keywords `(126, 42, 190)`, strings
`(150, 62, 30)`, comments `(38, 128, 60)`, numbers `(96, 118, 24)` — for contrast
against white rather than against black.

Switching the theme goes through `_set_theme()`, which repaints the chrome,
swaps the syntax palette **and drops the highlight cache**. That last part
matters: the cache stores each line's resolved token colours, so without
invalidation the editor would keep drawing the old palette until the text
changed.

## Testing

A new `token_color_is()` check asserts the colour a keyword is actually drawn
with, which is what distinguishes a working theme from one that only repaints
the chrome:

```
theme_dark   'class' drawn (196, 148, 255)
hl_light     'class' drawn (126, 42, 190)
```

## Verification

**53 / 53 UI checks**, **315 / 315 examples**, **30 / 30 tests**, 28
bound-method and parser checks.

---

# Round 18 — extensible highlighting, and an O(n²) that made large files unopenable

## Adding your own highlight tokens

`SyntaxHighlighter` gained an extension API:

```
add_keyword(word)          put a word in the keyword category
add_builtin(word)          ... the builtin category
add_type(word)             ... the type category
add_token(word, colour)    give a word its own colour (none removes it)
add_tokens(words, colour)  same, for a list
clear_tokens()             drop all custom colours
token_list()               list the custom words
load_rules(path)           read rules from a file; -1 if unreadable
```

Category members follow that category's colour in **both** themes
automatically; `add_token` colours are exact and win over every built-in
category.

Rules can live in a `.nyhighlight` file at the workspace root, loaded on startup
and whenever a folder is opened, so a project can colour its own vocabulary
without touching IDE source. A documented sample ships in the project root:

```
keyword spawn await defer
builtin emit assert_eq
type Vec3 Matrix Tensor2
255,120,0 TODO FIXME HACK NOTE
```

Also reachable from **Tools > Add Highlight Token…** (accepts `word` or
`word=r,g,b`) and **Tools > Reload Highlight Rules**.

Verified by the colour each token is actually drawn with, after typing them into
a buffer: `spawn` (196,148,255) as a keyword, `Vec3` (252,176,98) as a type,
`TODO` (255,120,0) from the custom rule.

## The bug this uncovered: opening a large file killed the IDE

Testing minimap scrolling needed a file long enough to scroll, so I opened
`lib/gui.ny` (13,036 lines). The process was **killed by the OOM reaper**.

`EditorBuffer._parse_content` walked the text one line at a time doing
`self.lines = self.lines + [line]` — copying the whole list every iteration —
and `rem = rem[nl+1:]` — copying the remainder of the file every iteration.
Both O(n²), and since the interpreter reclaims nothing, the cost showed up as
resident memory:

| file | before | after |
|---|---|---|
| 690 lines | 99 MB | **47 MB** |
| 3,087 lines | 1,353 MB | **47 MB** |
| 13,036 lines | OOM-killed | **56 MB** |

Now a single `string_split`. Worth recording: my first rewrite still measured
1.35 GB, because the trailing-newline handling I added rebuilt the list with
`keep = keep + [...]` — the same O(n²) pattern, reintroduced two lines below the
comment explaining why it was being removed. Shortening the count instead of
copying fixed it.

## Editor zoom and minimap navigation

**Ctrl +/- /0** resize the code font (8-30 pt). Line height, character width,
gutter, caret, selection and minimap all follow, and the highlight cache is
dropped because it stores pixel offsets measured at the old size. Also on the
View menu.

The minimap now shows a **viewport box that tracks the real scroll position**,
and clicking or dragging in it scrolls the document. Confirmed on the 13,036-line
file: clicks jumped to line 10,100 and line 2,619.

## Verification

**56 / 56 UI checks**, **315 / 315 examples**, **30 / 30 tests**, 28
bound-method and parser checks.

---

# Round 19 — the O(n²) accumulation pattern, project-wide

Round 18 found `x = x + [item]` inside a loop making large files unopenable.
That pattern was not unique to one function.

## The cost, measured

```
60,000 iterations of  l.append(i)     ->    26 MB
60,000 iterations of  l = l + [i]     ->  3,940 MB, then OOM-killed
```

Each `l = l + [i]` allocates a fresh list holding every element so far. The
interpreter reclaims nothing, so the whole quadratic series stays resident.

## Conversion

622 occurrences exist across the tree; most are in `examples/` with small,
fixed N. The shipped IDE and library code was converted — **271 sites**:

| file | sites | | file | sites |
|---|---|---|---|---|
| `lib/gui.ny` | 108 | | `lib/aiagent.ny` | 25 |
| `nython_ide.ny` | 32 | | `lib/webserver.ny` | 18 |
| `lib/stdlib.ny` | 31 | | `ide_editor.ny` | 17 |
| `lib/clientserver.ny` | 15 | | `lib/network.ny` | 8 |
| `ide_project.ny` | 5 | | `lib/sockets.ny` | 5 |
| `lib/os.ny` | 4 | | `lib/thread.ny` | 2 |
| `ide_workshop.ny` | 1 | | | |

The transform was applied only where the accumulator is declared as a list
literal in the same file and the appended expression is a single element, since
`append` mutates in place while `x = x + [e]` rebinds — the two differ if the
list is aliased.

## One regression, caught by the suite

`resized_small` reported overlapping text: at a 600px-tall window the file tree
drew a half-height row underneath the status bar. The clip rect hid the pixels,
so it was cosmetic, but the tree and outline now stop at the last row that fits
entirely rather than relying on the clip to cut one in half.

## What this fixed, and what it did not

It fixed **loading**: the 13,036-line `lib/gui.ny` went from OOM-killed to 56 MB,
and buffer parsing is now flat with file size.

It did **not** fix idle growth. The IDE still grows while running, and now grows
faster than the 45 MB / 20 s recorded in round 8 — around 95 MB / 20 s — because
it does considerably more per repaint than it did then (breadcrumbs, selection,
minimap viewport, caret blink forcing two repaints a second). Tokenising all
13,036 lines of a file in one pass still peaks at 1.6 GB.

Both remaining figures have the same cause, unchanged since round 8: **the
interpreter never garbage collects**. Accumulation was one avoidable multiplier
on top of it, and removing it was worth doing, but the underlying leak is what
sets the ceiling. Nothing here should be read as having addressed that.

## Verification

**56 / 56 UI checks**, **315 / 315 examples**, **30 / 30 tests**, 28
bound-method and parser checks, and `lib/stdlib.ny` and `lib/gui.ny` both still
import and run after conversion.

---

# Round 21 — reclamation extended to method calls

Round 20 reaped contexts for plain function calls only. The IDE barely improved,
because almost everything it does is a *method* call, and those allocate their
contexts at fourteen other sites.

## Coverage

`CtxReaper` is now installed at all fourteen per-call context sites: class
method dispatch, the four attribute-call paths, `callFunctionValue`, lambdas,
generator probes and `__init__`. Four sites are deliberately excluded because
their contexts are not per-call — class bodies, closure contexts, and the two
property tables.

The escape set moved from `std::set` to `std::unordered_set`. It is probed once
per call return against a set that grows with every closure and class, so an
O(log n) lookup was a per-call tax on the hot path.

## Result

| | before round 20 | now |
|---|---|---|
| 300k function calls | 171 MB | **8.3 MB** |
| IDE idle growth / 20 s | 96 MB | **25 MB** |
| `xor_training.ny` runtime | ~14 s | **3.6 s** |

The runtime drop is the interesting one: not allocating and then not touching
hundreds of megabytes is faster than doing so, so reclaiming memory made the
interpreter roughly four times quicker on allocation-heavy work.

## Fewer allocations at the source

Two additions let hot paths avoid allocating at all:

* `gui_measure_text_w(font, text)` returns a plain width instead of a `[w, h]`
  list, exposed as `Font.width()`. Callers that only need the width — caret
  placement, selection spans, right-aligned labels, tab widths — no longer
  allocate an Object per call per frame.
* `Renderer.fill_xywh()` and `fill_round_xywh()` take raw coordinates instead of
  a `Rect`.

87 call sites in `nython_ide.ny` were converted mechanically (30 width-only
measures, 32 fills, 25 rounded fills), verified by `Font.width(t) == measure(t)[0]`
and by the UI suite rendering identically afterwards.

## Still not fixed

Container allocation is untouched and still dominates what remains:

| 300k iterations | before | now |
|---|---|---|
| list + map allocation | 753 MB | **753 MB** |
| string building | 96 MB | **96 MB** |

Every `Object` created for a list, map or string is still never freed. The
conservative argument that works for contexts does not transfer: `Value`s hold
`Collectable*`, are returned, stored in other containers and aliased freely, so
their lifetime cannot be settled locally. That needs tracing collection.

## A harness change worth flagging

`xor_training.ny` began failing the example sweep — not from a crash, but by
exceeding the sweep's 20 s per-file limit under the load of 315 back-to-back
runs on a single core. It passes 8 times out of 8 in isolation at 3.6 s. The
sweep limit was raised to 45 s. That is a change to the harness, not a fix to
the code, and it is recorded as such.

## Verification

**315 / 315 examples**, **30 / 30 tests**, **56 / 56 IDE UI checks**, and the
escape-analysis checks (closure over a local, nested closures, 100 live
closures, 200-deep recursion) all pass.

---

# Round 22 — navigation, and a wheel-routing bug

## Container allocation: investigated, not fixed

The remaining leak is `new Object(...)` for lists, maps and strings. One cheap
hypothesis was tested and rejected: `Container`'s constructor calls
`container->reserve(4)`, so eager bucket allocation looked like a candidate.
Removing it changed nothing (753 MB -> 790 MB, i.e. noise), because the cost is
in the map **nodes** — a three-element list stores four keys ("0", "1", "2",
"__len__"), each a `std::string` keyed node. The change was reverted rather than
left in as a plausible-looking no-op.

That confirms the remaining leak needs tracing collection, as stated in round 20.

## Clickable Problems

Entries in the Problems panel now navigate: clicking one opens the reported file
from the workspace root if it exists and jumps to the reported line. The list
also scrolls.

## Wheel scrolling for the sidebar and panel

The wheel previously only reached the editor. It now routes by region — file
tree and outline, bottom panel, or editor.

Writing the test exposed a real bug: routing used `self.mx` / `self.my`, which
are only updated on **mousemove**. A wheel event carries its own pointer
position, so scrolling without moving first was dispatched to whichever region
the pointer had last been *moved* over. Wheel events now set the position from
the event itself. This would have shown up in normal use as the wheel scrolling
the wrong pane after a click.

## Recent files

Files opened through the tree, dialogs or Problems navigation are remembered
(most recent first, capped at 8) and listed by **File > Recent Files**.

## Testing notes

Three assertions were wrong before the code was, and each is worth recording:

* Sidebar scrolling was asserted against a tree with 19 rows in a viewport that
  fits 24 — there was nothing to scroll, so a passing scroll and a broken one
  looked identical. The test now expands a large directory first.
* The appended block ran after earlier steps had changed the workspace to the
  test project and dragged the panel splitter, so every coordinate was off. The
  block now resets the splitter and reopens the source folder before it starts.
* The Problems list holds whatever the last build produced — one entry after the
  suite's F5, not the three seeded at startup — so clicking "row 1" hit nothing.
  It now clicks row 0 and asserts that navigation happened rather than a fixed
  line number.

Scrolling is asserted from the **first row actually drawn** in the sidebar, so a
scroll that does nothing cannot pass.

## Verification

**61 / 61 IDE UI checks** (up from 56), **315 / 315 examples**, **30 / 30
tests**, escape-analysis checks, and both build variants compile.

---

# Round 23 — line operations, and three bugs found while testing them

## Added

* **Toggle Comment** (`Ctrl+/`) — comments the selection or cursor line, and
  uncomments if every non-blank line in the range is already commented, which is
  how editors behave on mixed input. Inserts at the indentation, not column 0.
* **Duplicate Line** (`Ctrl+D`), **Delete Line** (`Ctrl+Shift+K`),
  **Move Line Up/Down** (`Alt+Up` / `Alt+Down`).
* **Bracket and quote completion** — typing `(`, `[`, `{`, `"` or `'` inserts the
  partner and leaves the caret between them.

All are on the Edit menu as well as the shortcuts.

## Three bugs the tests exposed

**1. `Ctrl+Shift+K` opened the Open Folder dialog.** The `Ctrl+K` branch was
tested first and matched regardless of Shift, so the new shortcut could never
fire. `Ctrl+K` now requires Shift to be up. Any shortcut sharing a key with a
modifier-extended one has this hazard.

**2. Auto-indent was applied twice.** I added indentation after Enter without
checking that `EditorBuffer.newline()` already copies the previous line's indent
and adds a level after `:`. New lines came out at eight spaces where four was
correct. The addition was removed rather than the existing behaviour changed —
the editor was already right.

**3. `insert_char` advanced the caret by one regardless of input length.** A
text-input event can carry several characters (paste, IME, a fast key sequence),
so typing `foo` left the caret after `f`, and the next character landed inside
the word — `foo` then `(` produced `f()oo`. Now advances by `len(ch)`.

That third one was pre-existing and would have shown up as corrupted text on any
multi-character paste.

## Testing notes

The line-operation block initially asserted against `main.ny`, whose contents
depend on what earlier steps in the suite left open and saved. It now starts
from **File > New File** and types its own known content, so the assertions hold
regardless of what ran before.

A new `code_row_at()` check reads a rendered code line back: its joined token
text and the x of its first non-blank glyph. Indentation can only be measured
that way, because leading whitespace is drawn as its own segment starting at the
left margin. One exception is documented in the expectations: a commented line
is emitted by the highlighter as a **single token covering the whole line
including its leading whitespace**, so for those the text is asserted and the
position is not.

## Verification

**66 / 66 IDE UI checks** (up from 61), **315 / 315 examples**, **30 / 30
tests**, escape-analysis checks all pass.

---

# Round 24 — execution modes, introspection, and the AI assistant

## Tokenize was running the file, not tokenising it

The build runner passed `--tokens`. `src/main.cpp` accepts **`--tokenize`**.
An unrecognised flag was treated as a filename-adjacent argument, so "Tokenize"
quietly executed the program instead of dumping its token stream. Verified
against the interpreter directly: `--tokenize`, `--ast`, `--disasm` and `--vm`
all produce their expected output.

## Run modes

Now `Run · VM · Debug · Tokenize · AST · Disasm`, with **Run on VM** added to the
Build menu. `--vm` executes through the bytecode VM instead of the interpreter.

## Introspection panel

Tokenize / AST / Disassemble produce a dump rather than program output, so their
result now goes to the **Tokens** panel (which the IDE switches to
automatically) instead of being interleaved with console output. Captured
368 lines of token XML in testing.

## AI assistant

A seventh rail view backed by `lib/aiagent.ny`'s `CodeAnalyzer`. It reviews the
active buffer and lists findings — debug prints, TODO/FIXME, infinite loops,
null assignments — each with its line and source text, and clicking one jumps
there. Results are cached per file rather than recomputed each frame, and
**Tools > Analyse Buffer** forces a re-run.

## What the tests established, including one real limitation

`vm_run` reports **"VM failed"** on a file the interpreter runs without
complaint: the VM rejects it with a SyntaxError. That is not a bug in this
round's work — it is the second-class-engine problem first recorded in round 1,
where the VM lacks most of the interpreter's capability. The check therefore
asserts that the VM path is *invoked and reported*, not that the file runs on
it, and the reason is written into the expectations file so it is not later
mistaken for a weakened test.

Three other assertions were adjusted to test the right thing:

* `problem_click` depended on the previous build having failed. With a working
  interpreter present it succeeded, leaving Problems empty and nothing to click.
  The block now populates Problems deterministically via **Find in Files**.
* `ai_jump` asserted `Line 14`, but the line number depends on the file on disk,
  which earlier steps may have saved. It now asserts that navigation happened.
* A stray `nython` binary copied into the tree during testing changed build
  outcomes for the whole suite. Removed; the suite instead points at an
  interpreter through `NYTHON_EXE`, which `_interpreter_path()` already honours.
  `tests/ide/README.md` documents this.

## Verification

**70 / 70 IDE UI checks** (up from 66), **315 / 315 examples**, **30 / 30
tests**, escape-analysis checks all pass.

---

# Round 25 — keyword arguments have never worked on the bytecode VM

Round 24 recorded that the VM rejected a file the interpreter ran. Rather than
leave that as an unexplained note, this round measured it: **302 of 315 examples
passed under `--vm`**, and several of the failures were segfaults, not errors.

## Root cause

Bisecting `vm_audit22.ny` narrowed the crash to `sorted(words, key=lambda w: len(w))`,
then to any keyword call at all — `g(1, key=2)` segfaults. AddressSanitizer put
it in `pop()`: an **operand-stack underflow**. Disassembly showed why:

```
LOAD_NAME     g
LOAD_CONST    1
NOP                 <- the keyword argument
CALL_FUNCTION 2     <- argc counted it anyway
```

The VM compiler detects keyword arguments with
`arg->type() == NT::ASSIGNMENT`. The parser emits **`KeywordArgNode`**
(`NT::KEYWORD_ARG`). The test never matched, so every keyword argument fell
through to the positional branch, where `visit()` had no case for it and emitted
`NOP` — while `argc` still counted it. `CALL_FUNCTION` then popped one item too
many and took the callee as an argument, running off the bottom of the stack.

Keyword arguments have therefore never worked on the VM.

## Fixes

* The compiler now handles `NT::KEYWORD_ARG` (and still accepts `ASSIGNMENT`).
* `sorted` computes keys **before** sorting rather than calling the key function
  from inside `std::stable_sort`'s comparator, which re-entered the VM mid-sort.
  This also calls the key function n times instead of O(n log n) and keeps the
  comparator consistent for impure key functions. Both definitions of `sorted`
  were patched — the second overrides the first.
* The active `sorted` now reads `key` and `reverse` from the keyword map;
  previously `sorted(xs, reverse=true)` silently ignored `reverse`.
* `pop()` and `peek()` are bounds-checked. A stack imbalance is a compiler bug,
  but it should surface as a diagnosable error instead of a segfault.
* `call_stack_` is a `deque` rather than a `vector`: `run_loop()` holds
  `CallFrame& fr` across an instruction while several opcodes push a frame, and
  vector growth invalidated that reference.
* The `--vm` entry point catches `SyntaxError` and `UnexpectedCharError`, so a
  construct the VM cannot compile reports a message instead of aborting through
  `std::terminate`.

## Result

| | before | after |
|---|---|---|
| examples passing under `--vm` | 302 / 315 | **307 / 315** |
| segfaults among the failures | 6 | **2** |

Four new checks were added to `examples/test_bound_methods.ny` covering keyword
arguments, out-of-order keywords, `sorted(key=…)` and `sorted(reverse=…)`. They
pass on **both** engines.

## What is still wrong with the VM — stated plainly

Running that same test file under `--vm` fails **9 of its checks**, all
pre-existing and untouched here:

* bound methods lose `self` on the VM in five of the six ways a method can be
  referenced (the interpreter fix from round 4 was never applied to the VM)
* `varargs when bound`, `map.remove`, and `set.remove` behave differently

Six examples also still fail to compile on the VM (`await`, some numeric
literals), and two still segfault. The VM remains a second-class engine; this
round removed one whole class of crash from it, not the gap.

## Verification

**315 / 315 examples** and **30 / 30 tests** on the interpreter, **70 / 70 IDE
UI checks**, and the new keyword-argument checks pass on both engines.

---

# Round 26 — the VM's calling convention brought in line with the interpreter

Round 25 ended by listing 9 checks that `examples/test_bound_methods.ny` failed
under `--vm`. This round closes all of them.

## Bound methods on the VM

`get_attr()` returned `VMVal::make_func(sub)` for an instance method — a bare
function with no instance attached — so `var f = obj.m; f(1)` lost `self` and
shifted every argument left. Exactly the interpreter defect from round 4, in a
different engine.

The VM already had a `__super_bound__` convention for `super()` bindings that
`vm_call` understands, so instance methods now use the same shape: a map tagged
`__bound_method__` holding `__fn__` and `__self__`. That covers a method read as
a value, passed as an argument, stored in a list, stored in a map, or assigned
to a variable.

## Callables held in attributes

`vm_call_method()` only recognised a raw `FUNCTION` in an instance attribute,
and called it with the *containing* object as `self`. So `self.cb = other.method`
followed by `self.cb(a, b)` either failed or rebound to the wrong instance.
A `__bound_method__` or a native now dispatches through `vm_call`, which honours
the self the value already carries; a bare `FUNCTION` keeps its previous
behaviour.

## Container methods

* `map.remove(k)` / `map.delete(k)` did not exist on the VM — only `pop`. The
  call returned `none` and left the key in place. They are now aliases of `pop`.
* **`Set` was not a VM global at all**, so `Set([1,2,3])` produced nothing and
  `len()` reported 0. The VM's set methods already represent sets as
  deduplicated lists; `Set(iterable)` now builds one.

## Result

`examples/test_bound_methods.ny` — 28 checks covering the calling convention,
containers, parenthesised conditions, escape analysis and keyword arguments —
now **passes completely on both engines**:

```
interpreter : PASS
--vm        : PASS      (was 9 failures at the start of this round)
```

## Still outstanding on the VM

Eight examples still fail under `--vm`: six are compiler gaps (`await`, some
numeric literals) reported cleanly as `VM SyntaxError` since round 25, and
**two still segfault** — `sentiment_classifier.ny` and `transformer_demo.ny`.
Those have not been diagnosed. The VM is much closer to the interpreter than it
was, but it is not yet equivalent, and nothing here should be read as claiming
otherwise.

## Verification

**315 / 315 examples** and **30 / 30 tests** on the interpreter, **307 / 315**
under `--vm`, **70 / 70 IDE UI checks**, and the calling-convention suite green
on both engines.

---

# Round 27 — the last two VM segfaults

Round 26 left `sentiment_classifier.ny` and `transformer_demo.ny` crashing under
`--vm`, undiagnosed. Both are fixed.

## Diagnosis

Bisecting each file put the crash inside a tensor expression. AddressSanitizer
put it precisely: a null dereference in `register_nytorch_builtins()`.

```cpp
globals_["tensor_add"] = ... {
    if(a.size()<2 || a[0].type!=VMType::LIST) return VMVal::make_list();
    auto& la=*a[0].list;  auto& lb=*a[1].list;   // a[1] never checked
```

The first argument was guarded; the second was dereferenced blind. Passing
`none` — which happens as soon as any earlier tensor call returns `none` —
dereferenced a null `shared_ptr` and killed the process. 28 such dereferences
existed across the tensor builtins.

Note the line numbers ASan first reported were wrong: the binary had been built
several edits earlier. Rebuilding it before trusting the trace was necessary,
and worth remembering — a stale sanitizer build points confidently at the wrong
function.

## Fix

A `vm_arg_list(args, i)` accessor returns the argument's list when it really is
one and an empty list otherwise. All 102 affected lines in the nytorch block now
go through it, so a missing or wrong-typed argument degrades rather than
crashing.

Results on valid input are unchanged, verified against the interpreter:

```
tensor_add([1,2,3],[10,20,30])  ->  [11.0, 22.0, 33.0]   both engines
tensor_dot                      ->  140.0                both engines
tensor_sum / mean / max         ->  6.0 / 2.0 / 3.0      both engines
```

## Result

| | round 25 | round 26 | now |
|---|---|---|---|
| examples passing under `--vm` | 307 / 315 | 307 / 315 | **309 / 315** |
| segfaults | 2 | 2 | **0** |

**No VM crashes remain.** All six remaining failures exit cleanly with
`VM SyntaxError` — compiler gaps (`await`, some numeric literals), not memory
faults.

`examples/test_vm_tensor_guard.ny` was added, covering both the numeric results
and the degrade-don't-crash behaviour, and passes on both engines.

## Verification

**315 / 315 examples** and **30 / 30 tests** on the interpreter, **309 / 315**
under `--vm` with zero crashes, **70 / 70 IDE UI checks**, and the
calling-convention suite green on both engines.

---

# Round 28 — the example sweep was counting failures as passes

Chasing the VM's remaining `SyntaxError`s turned up something more important
than the errors themselves.

## `run_file()` swallowed every error and exited 0

The interpreter fails `chain2.ny` and `showcase_v2.ny` with exactly the same
syntax errors the VM reports. It printed a `[DBG SyntaxError]` line to stderr —
and then **returned success**. `run_file()` was `void`, every catch block fell
through, and `main` returned 0 regardless.

Any harness that judged success by exit status counted those files as passing.
That includes this project's own example sweep, which is how the number stayed
at "315 / 315" while three files were failing to parse.

`run_file()` now returns a status: 2 if the file cannot be read, 1 on lex,
parse, runtime or uncaught-exception failure, 0 otherwise. The true numbers:

| | reported before | actual |
|---|---|---|
| examples passing (interpreter) | 316 / 316 | **311 / 316** |

Five real failures, previously invisible. Three are now fixed.

## Fixed: `lib/aiagent.ny` recursed until the stack ran out

`FileAssistant.read_file(self, filename)` called `read_file(path)`. Inside a
method of that name the bare call resolves back to the method, so it recursed
until the guard added in round 2 stopped it. Changed to `cat(path)`, the same
path-based read under a different name. `test_aiagent.ny` now passes all 39 of
its checks.

## Fixed: `repeat N:`

Only `repeat: ... until cond` parsed. A count was read as the start of the body
and the parser then demanded `until`, reporting "Expected Until, but found
Colon". `repeatStmt()` now also accepts a count and desugars it to a counted
while-loop with a generated counter. Both forms verified on both engines.

## Not fixed: method chains across lines

```
var a = [1,2,3]
    .filter(lambda x: x > 1)
```

fails with "Unexpected token: 4"; the single-line form works. The token stream
is exactly `BracketClose NewLine Indent Dot`, and a skip for that sequence was
added to `Parser::postfix()` — it did not take effect, and the cause was not
found before this round ended. **The change was reverted rather than left in**:
inert code that looks like a fix is worse than a known gap. `chain2.ny`,
`demo_realworld.ny` and `edge_dbg5.ny` still fail on both engines for this
reason.

## Verification

| | interpreter | `--vm` |
|---|---|---|
| examples | **313 / 316** | **311 / 316** |
| tests | 30 / 30 | — |
| IDE UI checks | 70 / 70 | — |

The VM is now within two files of the interpreter, and both remaining
differences are `await` support, not crashes.

---

# Round 29 — everything passes, on both engines

Starting point: 313 / 316 on the interpreter, 311 / 316 on the VM, with the
sweep newly reporting honest exit codes after round 28.

## Method chains across lines

```
var a = [1,2,3]
    .filter(lambda x: x > 4)
    .map(lambda x: x * 2)
```

The lexer emits `NewLine Indent` between the receiver and the `.`, which ended
the statement. Round 28's attempt failed and was reverted; a parse trace showed
why the second attempt was needed too:

1. `postfix()` now looks ahead past `NewLine` / `Indent` / `Dedent` and joins the
   chain **only when a `.` genuinely follows**, so statement boundaries are
   untouched. The first version used `peek(1)` where `peek(0)` was the current
   token, so the lookahead was off by one.
2. Joining left the lexer's paired `Dedent` orphaned — that indent never opened
   a block — and the statement parser rejected it ("Unexpected token: 4").
   `postfix()` now counts the indents it consumed and retires the matching
   dedents, including the case where the statement's terminating `NewLine` sits
   in front of the `Dedent`.

## `repeat N:` and keywords as names

`repeat N:` desugars to a counted while-loop (round 28). `await` and `async` are
now accepted as identifiers, because `lib/thread.ny` declares `def await(self)`
— which had made `test_thread.ny` and `test_all_libs.ny` unparseable on the VM.

## A pass that was not a pass

With chaining fixed, `chain2.ny` "passed" under `--vm` — and printed nothing
useful, because the VM has no `filter`, `map`, `each` or `reduce` on lists.
Those calls returned `none`, and printing `none` exits 0, so the sweep counted
it. The dedicated check caught what the sweep could not.

All four are now implemented on the VM, dispatching the callback through
`vm_call`. `list_method` had to stop being `static` to reach the VM instance.

## Result

| | interpreter | `--vm` |
|---|---|---|
| examples | **317 / 317** | **317 / 317** |
| `tests/` | 30 / 30 | — |
| calling convention | PASS | PASS |
| tensor guard | PASS | PASS |
| syntax forms | PASS | PASS |
| IDE UI checks | 70 / 70 | — |

Both build variants compile. `examples/test_syntax_forms.ny` was added covering
multi-line and single-line chains, both `repeat` forms, and a method named
`await`; it runs on both engines.

One note on that test: its first version asserted `[20, 16, 24]` and failed on
both engines — because 5 > 4 and I had dropped it from the expected output. The
engines agreed with each other and disagreed with me, which is the right way
round. The expectation was corrected, not the code.

---

# Round 30 — the Search view, and preferences that persist

## Workspace search

The Search rail view had been a painted placeholder since it was added: an input
box and the words "Search code / files", wired to nothing.

It now scans every code and text file in the workspace for the query and lists
each match with its file, line and the source line itself. Typing filters live
(from two characters), clicking a result opens that file at that line, and the
count appears in the status bar. Selecting the Search icon focuses the box, so
typing goes to it rather than the editor; global shortcuts still pass through.

Measured on this project's own tree: `tensor` returns 13 results across 2 files,
and clicking one opens `CLAUDE.md` at line 78.

## Settings persistence

Preferences are written to a `.nyide` file beside the workspace as plain
`key = value` lines: theme, font size, sidebar width, minimap and panel
visibility. Loaded at startup, saved from **Tools > Save Settings** and on Exit.

Verified across a restart rather than by inspection: with the theme toggled to
light and the font zoomed to 15, a fresh launch painted background
`(243, 244, 248)` and drew code at size 15.

## A UTF-8 bug found while testing

Search snippets were truncated with `string_slice(text, 0, 40)`. `string_slice`
cuts by **byte** offset, so a snippet ending mid-character produced invalid
UTF-8 — the draw log became undecodable, which is how it surfaced. The sidebar
is clipped anyway, so the truncation was removed rather than made
character-aware. The shot checker also now reads logs with `errors='replace'`,
so a malformed byte reports a failing check instead of crashing the checker.

That cut is a real defect wherever `string_slice` meets non-ASCII text, not only
here.

## Checker exemption, stated plainly

Three search shots are exempt from the overlapping-text check. Result snippets
are drawn full-length and cut by the sidebar's clip rect; the checker reasons
about draw order, not clipping, so it sees them running under the editor text.
This is the same blind spot already documented for modal overlays. The exemption
is recorded in `expectations.py` next to the reason.

## Verification

| | interpreter | `--vm` |
|---|---|---|
| examples | **317 / 317** | **317 / 317** |
| `tests/` | 30 / 30 | — |
| calling convention / tensor / syntax | PASS | PASS |
| IDE UI checks | **74 / 74** | — |

---

# Round 31 — strings measured in characters, on both engines

Round 30 noted in passing that `string_slice` cuts by byte offset, and that this
is a defect wherever it meets non-ASCII text. Measuring it showed the problem was
wider than the one call site.

## The inconsistency

On the interpreter:

```
len("héllo wörld")               ->  11    characters
string_slice(s, 0, 5)            ->  "héll"  four characters, five bytes
string_find(s, "ö")              ->  8      byte index; the character index is 7
```

`len()` counted characters while `string_slice` and `string_find` worked in
bytes, so the two could not be combined. `string_slice(s, 0, len(s))` did not
round-trip, `string_slice(s, string_find(s, x), ...)` mixed units, and a slice
landing mid-character emitted invalid UTF-8 — which is exactly how this surfaced
in round 30, when a truncated search snippet made the draw log undecodable.

The VM was internally consistent but disagreed with the interpreter: it measured
**everything** in bytes, so `len("héllo wörld")` returned 13 there.

## Fix

UTF-8 index helpers were added to both engines — character count, character
index to byte offset, byte offset to character index — and `len`,
`string_slice`, `string_find` and `string_rfind` now all speak characters.
Both engines agree, and ASCII behaviour is unchanged.

```
len(s)                  11      both engines
string_slice(s, 0, 5)   "héllo" both engines
string_find(s, "ö")     7       both engines
string_slice(jp, 2, 5)  "語テキ"  both engines
```

`examples/test_string_unicode.ny` pins this down with 15 checks: character
lengths, slicing at the start, middle and tail, round-tripping through `len()`,
find returning a character index, find and slice composing, and ASCII left
alone. It passes on both engines.

## Known limitation, not fixed

`string_upper` and `string_lower` remain ASCII-only: `string_upper("héllo")`
returns `"HéLLO"`. Correct case mapping for non-ASCII needs Unicode case tables,
which is a larger piece of work than index arithmetic and was not attempted.

## Verification

| | interpreter | `--vm` |
|---|---|---|
| examples | **318 / 318** | **318 / 318** |
| `tests/` | 30 / 30 | — |
| calling convention / tensor / syntax / unicode | PASS | PASS |
| IDE UI checks | **74 / 74** | — |

---

# Round 32 — the standard library reachable from the VM

"Are all features accessible from the language?" turned out to have a measurable
answer, and it was bad.

## Measurement

A probe was generated from the interpreter's registration table — 536 names,
each tested for whether it resolves — and run on both engines:

| | unreachable |
|---|---|
| interpreter | **0** of 536 |
| bytecode VM | **472** of 536 |

The VM implements about 64 natives of its own. Every other builtin silently
evaluated to `none` there, so roughly 88% of the standard library was unusable
from a program run with `--vm` — the whole filesystem, hashing, encoding, JSON
and networking surface among it.

## Bridge

`load_var()` now falls back to the interpreter's builtin table when a name is
not a VM global, wrapping it as a native. Only names the interpreter actually
registers are wrapped, so an undefined variable still reads as `none` rather
than becoming callable.

The conversion between `Value` and `VMVal` lives in `main.cpp`, where both types
are complete (`VirtualMachine.hpp` is included *by* `NythonExecutor.hpp`, so the
VM header cannot name `Value`). The VM exposes two function-pointer hooks that
`main` installs. Scalars, strings, lists and maps convert in both directions, so
a list built in the program can be passed to an interpreter builtin and a map
returned from one can be indexed.

| | before | after |
|---|---|---|
| builtins unreachable on the VM | 472 | **9** |

The remaining nine are not builtins at all — `and`, `break`, `continue`, `self`,
`none`, `undefined` and similar, which the probe picked up from the registration
table's string literals.

## Two bugs found while building it

* **Wrong union member.** `value_to_vm` read `Value::value.p` for containers;
  collectables live in `value.gc`. Scalars converted fine, so the bridge looked
  like it worked — but every builtin returning a list or map came back empty.
  `os_listdir("/tmp")` returned `none` while `os_path_join` returned correctly.
  Caught by comparing engine output rather than by the suite.
* **Access-specifier damage.** `NythonExecutor` is a `struct`, so members
  default to public. A `private:` added to scope two new accessors flipped
  everything after it, including `execute()`. The compiler caught it; it is
  recorded because the same edit on a `class` would have been correct.

## Verification

| | interpreter | `--vm` |
|---|---|---|
| examples | **319 / 319** | **319 / 319** |
| `tests/` | 30 / 30 | — |
| bound methods / tensor / syntax / unicode / bridge | PASS | PASS |
| IDE UI checks | **74 / 74** | — |

`examples/test_vm_builtin_bridge.ny` covers scalars, containers in both
directions, and arguments crossing the bridge; it passes on both engines.

---

# Round 33 — the two engines now answer the same

Round 32 made the standard library reachable from the VM. That raised the
obvious follow-up: where a builtin exists on *both* engines, the VM's own
version shadows the bridged one — do they agree?

## Coverage first

The bridge is installed at the only VM site that executes code (`--vm`). The
others were checked: `--disasm` compiles without running, and `run_file`, the
REPL and the IDE all execute through `NythonExecutor`. GUI builtins now work
under `--vm` too — `gui_sdl_version()`, `gui_get_display_size()` and
`gui_create_window()` all return the same values on both engines.

## Divergence found

A differential run of 37 common builtins produced four mismatches:

| | interpreter | VM |
|---|---|---|
| `str(["a","b"])` | `['a', 'b']` | `["a", "b"]` |
| `type("a")` | `string` | `str` |
| `pow(2, 10)` | `1024.0` | `1024` |
| `str(keys(m))` | `['b', 'a']` | `["b", "a"]` |

The quoting difference is cosmetic until something compares stringified
containers — at which point the same program gives different answers depending
on how it was launched. `type()` and `pow()` are worse: code branching on a type
name, or on whether a result is an int, behaves differently per engine.

The VM was aligned to the interpreter, which is the primary engine and the one
319 examples are written against. After the change all 37 agree exactly.

## Verification

| | interpreter | `--vm` |
|---|---|---|
| examples | **320 / 320** | **320 / 320** |
| `tests/` | 30 / 30 | — |
| bound methods / tensor / syntax / unicode / bridge / parity | PASS | PASS |
| IDE UI checks | **74 / 74** | — |

`examples/test_engine_parity.ny` was added with 17 checks covering
stringification, type names, numeric result types, string builtins and
collections, with the interpreter's answers as the expected values. It passes on
both engines, so a future divergence fails the suite instead of going unnoticed.

---

# Round 34 — a generated sweep over 350 builtins

Round 33's differential test covered 37 builtins by hand and found four
divergences. Widening it to **1,357 calls across 350 builtins**, with
deliberately mismatched argument types, found things a hand-written test would
not.

## Three crashes, all on wrong-typed input

The sweep killed the interpreter twice before completing.

**`items("abc")`, `keys("abc")`, `values("abc")`** — a string's `Value` has type
`USERDATA`, and its `value.p` points into the executor's string store, not to a
`Collectable`. The code cast it anyway and `dynamic_cast`-ed the result, reading
a bogus vtable. Guarded with `!isStringValue()`; three call sites.

**`mat_transpose([3,1,2])`** and five siblings — matrix dimensions were read as
`container->find("__rows__")->second` with no check on the iterator. Handing a
plain list to a matrix builtin dereferenced `end()`. Replaced with a
`ny_mat_dim()` accessor that returns a sentinel, and `mat_transpose` now returns
`none` for a non-matrix.

All three returned sensible answers for correct input, which is why 320 passing
examples never touched them.

## Divergences closed

| | interpreter | VM before |
|---|---|---|
| `str(1.0/3.0)` | `0.333333333333333` | `0.333333` |
| `type({"a":1})` | `map` | `dict` |
| `keys("abc")` | `none` | `[]` |

The float one is the significant one: the VM used the default stream precision
of 6 significant digits, so **every float printed differently depending on which
engine ran the program**. Now 15 digits on both.

Mismatches across the 1,353 comparable probes fell from 146 to 92. The
remainder are calls like `abs([3,1,2])` and `ceil("abc")` — nonsense input where
the two engines return different flavours of nothing. They are recorded rather
than "fixed": inventing agreement there would mean inventing semantics.

One known difference is deliberate: `type()` on a matrix reports `matrix` on the
interpreter (it carries a `__type__` marker) and `map` on the VM.

## Verification

| | interpreter | `--vm` |
|---|---|---|
| examples | **321 / 321** | **321 / 321** |
| `tests/` | 30 / 30 | — |
| 7 dedicated suites | PASS | PASS |
| IDE UI checks | **74 / 74** | — |

`examples/test_robustness.ny` was added, pinning the wrong-type behaviour of the
container and matrix builtins and the float formatting. Two of its own
expectations were wrong on first run — `type()` of a matrix, and which element
transposition moves — and both engines agreed against me. The expectations were
corrected, not the code.

---

## Round 35 — VM loop iterators, 171 unreachable builtins, crash guards

Environment: SDL3 is unavailable here and absent from the Ubuntu 24.04 repos, so
this round rebuilt the headless SDL3 / SDL3_ttf / SDL3_image stub (111 symbols,
draw-call counters, event injection). `gui.cpp` compiled against it unchanged,
which confirms the stub still matches the API surface the project uses.

Baseline before any change: **312/312 examples on the interpreter, 312/312 under
`--vm`** (the sweep skips the gui/ide/socket/server files).

### 1. `break` in a `for` loop abandoned its iterator — VM — FIXED

```
for a in range(3):
    for b in range(3):
        if b == 1:
            break
        print(str(a) + "," + str(b))
```

Interpreter: `0,0 / 1,0 / 2,0`. VM: `0,0` then `2,0` forever — a hard infinite
loop producing a gigabyte of output in five seconds.

`GET_ITER` pushes the loop iterator onto the value stack and `FOR_ITER` pops it
on exhaustion. `break` compiled to a bare `JUMP_ABSOLUTE` past `FOR_ITER`, so
the pop never happened. A single top-level loop merely leaked a stack slot;
nested, the inner loop's abandoned iterator sat *above* the outer loop's, and
the outer `FOR_ITER` — which reads `stack_.back()` — advanced the inner iterator
instead of its own. Hence the bogus `a = 2` that never advances.

`LoopCtx` gained an `is_for` flag; `NT::BREAK` now emits `POP_TOP` before the
jump when the innermost loop owns an iterator. `continue` needs nothing (it
jumps to `start`, after `GET_ITER`, where the iterator is correctly still live),
and `break` out of a `while` nested in a `for` correctly pops nothing.

### 2. 171 general-purpose builtins were unreachable — VM — FIXED

The largest finding of the round. `map`, `filter`, `reduce`, `any`, `all`,
`next`, `set`, `tuple`, `getattr`, `hasattr`, `repr`, `exp`, `log`, `sin`,
`read_file`, `write_file`, `mkdir`, `exists` and roughly 150 others were
registered *only* inside `register_nytorch_builtins()`, which runs on
`import nytorch` and nowhere else. Without that import they resolved to `none`.

Silently wrong answers, not errors: `map(dbl, [1,2,3])` returned `none` under
`--vm` regardless of how the callable was written. The implementations were
correct all along — they simply were not installed. `import nytorch` at the top
of the same script made every one of them work.

Fixed with `register_all_builtins()`, called from both constructors, which runs
the nytorch block *first* and then `register_builtins()`. Ordering matters: the
11 names both blocks define keep `register_builtins()`' versions, which is the
behaviour the existing parity tests were written against.

### 3. `list()` did not drain iterators or generators — VM — FIXED

Two `list` registrations existed; the weaker one was registered later and won.
`list(gen(3))` and `list(range(3))` both returned `[]` instead of their
elements. The missing `ITERATOR` and `GENERATOR` branches were added to the
surviving registration rather than reordering the two, so nothing that already
worked changed behaviour.

### 4. `catch` was not a keyword — both engines — FIXED

`throw` was deliberately aliased to `raise` (`Lexer.cpp` carries a comment
saying so), but the matching `catch` → `except` alias was never added. So
`try: / throw "x" / catch e:` — the exact form the first alias invites — was a
syntax error while `throw` + `except` worked.

Added `TokenDef(TokenType::Except, "catch", ...)` beside the existing alias. All
six spellings (`except`/`catch` × bare / `e` / `as e`) now work on both engines.
Verified that no `.ny` file in the tree uses `catch` as an identifier, and that
identifiers merely *containing* it (`catch_all`, `catcher`) still tokenize.

### 5. `sin()` / `cos()` / `tan()` / `tanh()` segfaulted with no argument — VM — FIXED

These four indexed `a[0]` on an empty argument vector. `VMVal` holds a
`std::string`, so the out-of-bounds read faulted rather than returning junk: a
hard segfault of the VM. Their immediate neighbours (`exp`, `log`, `relu`,
`sigmoid`, `atan2`) all guard with `a.empty()?…`, so this was an oversight
rather than a convention.

A second cluster — `log`, `log2`, `log10`, `exp`, `fabs` — is registered *after*
the guarded copies and shadowed them, reintroducing the same unchecked `a[0]`.
Both clusters now guard.

Only exposed by fix #2: before that, these builtins were unreachable without
`import nytorch`.

Worth recording as a process note: the first isolation scan **missed this**. It
probed one-, two- and three-argument forms only, so the zero-argument crash
slipped through until a batch sweep segfaulted mid-run. A per-builtin scan is
only as good as its argument matrix; the matrix now includes a zero-arg column.
An audit of the remaining 40 `to_d(a[0])` sites against the 24 guarded ones
found every other case already protected by an `a.size()<N` early return.

### 6. `repr()` did not quote strings — VM — FIXED

`repr` fell through to `to_string()`, making it identical to `str()`:
`repr("abc")` gave `abc` rather than `"abc"`. Now quotes and escapes.

### 7. `time_now()` truncated to whole seconds — VM — FIXED

The winning registration used `std::time(nullptr)`, so any elapsed-time
measurement that works on the interpreter measured exactly `0` under `--vm`.
Switched to `clock_gettime(CLOCK_REALTIME)` for the interpreter's sub-second
resolution.

### Verification

- **313/313 examples on the interpreter, 313/313 under `--vm`.**
- All 24 runnable files in `tests/` exit 0 on both engines.
- New `examples/vm_audit28.ny` pins all seven fixes; its output is byte-identical
  across the two engines.
- A generated 268-probe differential sweep over the newly reachable builtins
  (4 argument shapes × 67 builtins) now completes without crashing on either
  engine, where it previously segfaulted the VM 36 probes in.

### Known divergences — recorded, deliberately not changed

Of the 82 differences the 268-probe sweep reports, the large majority are
degenerate calls with wrong-typed arguments, where the interpreter returns
`none` and the VM returns a typed empty value (`[]`, `false`, `""`). That is a
house-style difference in how the two engines absorb nonsense input, not a
correctness bug, and aligning it would churn a lot of code for no user-visible
gain. The substantive ones:

- `set([1,2,2])` → `{1, 2}` interpreter, `[1, 2]` VM. The VM has no set type.
- `list(5)` → `5` interpreter, `[]` VM; `list("ab")` → `ab` vs `['a','b']`;
  `list({"a":1})` → the map vs `[]`. The interpreter's `list()` is essentially
  identity for non-list types. Aligning the VM to it would break VM code relying
  on `list(string)`, so both were left alone.
- `repr("say \"hi\"")` → the VM escapes the inner quotes, the interpreter does
  not. The VM is the more correct of the two here; left as-is rather than making
  the correct engine match the incorrect one.
- Dictionary iteration order follows hash order, not insertion order, on both
  engines (`{k: k*2 for k in range(3)}` prints `{2: 4, 1: 2, 0: 0}`).

### Still outstanding

**Container allocation is still not reclaimed.** 300k iterations of `[1,2,3]`
plus `{"a":1}` peaks at **735 MB**, unchanged from round 22. Function calls and
arithmetic stay flat at 7 MB, so the round 19/21 context reclamation continues
to hold. A tracing collector was not attempted this round: the mark phase cannot
see `Value` temporaries living in C++ locals, so collecting at an arbitrary
allocation point risks freeing a container that an enclosing half-evaluated
expression still holds — exactly the use-after-free hazard flagged in round 8.
Doing it safely needs either a shadow stack of temporaries or refcounting hooks
on `Value`'s copy constructor, and it should be its own round with the now
313-example suite as the safety net.

---

## Round 36 — integer overflow, modulo sign, static methods, step slicing

### Method change: comparing output, not exit codes

Every prior round measured the suite by **exit code**. That only catches crashes
and thrown errors; a program that prints a wrong number exits 0 and passes. This
round switched to comparing the two engines' **stdout** on every example, which
is what surfaced most of the bugs below.

To tell a real regression from a pre-existing gap, the original unmodified tree
was built as a baseline (`/tmp/obuild`) and the divergence *sets* compared, not
just the counts.

**Baseline: 132 of 311 comparable examples produce different output on the two
engines.** That backlog predates this round. It is now **129**, with **zero new
divergences** — the set comparison confirms nothing regressed.

### 1. Silent 32-bit integer overflow — interpreter — FIXED

The most serious bug found so far.

```
100000 * 100000   -> 1410065408      (correct: 10000000000)
2147483647 + 1    -> -2147483648     (correct: 2147483648)
1 doubled 40x     -> 0               (correct: 1099511627776)
```

No error, no warning — just wrong numbers. Integers are stored as `bigint` and
the arithmetic is performed at full width; the result was then thrown away by a
cast to `(int)`. The VM was correct throughout, which is why exit-code testing
never noticed: both engines exited 0.

Note for whoever touches this next: `src/Value.cpp` contains a complete set of
arithmetic operators with the identical defect, and they are **dead code**. The
live path is in `NythonExecutor.hpp`. The first attempt at this fix patched only
the dead copy and changed nothing observable. Both are now fixed, since leaving
a broken shadow copy in place is a trap.

### 2. `%` contradicted `//` — interpreter — FIXED

`-7 // 3` floored to `-3` while `-7 % 3` truncated to `-1`, so the identity
`a == (a // b) * b + a % b` failed for mixed signs. Now floor-modulo (`2`),
consistent with this file's own floor division and with the VM.

### 3. `**` demoted exact integers to double — interpreter — FIXED

Capped at 2^31: `2 ** 62` printed `4.61168601842739e+18` instead of the exact
`4611686018427387904`. The guard already tested `pow_result == (int64_t)pow_result`,
so the int64 range is exactly where no precision is claimed that `double` lacks;
the additional 2^31 clamp was simply too tight.

### 4. Static-style class methods received the class as an argument — interpreter — FIXED

```
class S:
    func g(a, b):
        return str(a) + "/" + str(b)
S.g(1, 2)   ->  "user-data/1"     (correct: "1/2")
S.f(4)      ->  none              (correct: 4)
```

Calling a method on the *class* rather than an instance prepended the class
object as an implicit `self`, shifting every real argument one place right; the
stray `user-data` is how a `USERDATA` value stringifies. Two independent causes:

- A method whose first parameter is not `self` was assumed to be a decorated
  wrapper, which legitimately wants `obj` prepended — but that assumption must
  not apply when the receiver is a class.
- A fallback dispatch path skipped `args[0]` whenever the receiver was a class,
  even for methods that declare no `self`, so the sole argument was never bound.

The VM was correct in both cases.

### 5. Step slicing was unimplemented — VM — FIXED

`L[::-1]` and `L[::2]` returned `[]`; `L[1:5:2]` ignored the step and returned
`[1,2,3,4]`; strings behaved the same way.

Two false starts worth recording. First, the obvious-looking `NT::SLICE` case in
the compiler is **dead for subscripts** — the parser encodes `a[x:y:z]` as a
`.slice(x,y,z)` *method call*, so the live handlers are the string and list
`m=="slice"` branches, which discarded their third argument. Second, after
fixing those, negative steps still failed: the parser substitutes a literal `0`
for an omitted start, making `[::-1]` indistinguishable from `[0::-1]`.

The interpreter resolves that ambiguity with a heuristic — a start of `0`
together with an omitted end means "from the far end". Rather than change the
parser and risk the interpreter's behaviour, the VM now mirrors the heuristic,
so both engines agree. The consequence, identical on both: `L[0::-1]` yields the
whole reversed sequence rather than just element `0`. That is a wart, but a
*shared* one, and it is written down here rather than silently diverged on.

### 6. Round 35 side effect: eight builtins shadowed the interpreter bridge — FIXED

Caught by the baseline comparison as the round's one regression, in
`test_vm_builtin_bridge.ny`.

Round 35 registered the builtin block eagerly (correctly — 171 builtins were
otherwise unreachable). But that block ends with a loop registering eight names
—`os_setenv`, `os_exec`, `fs_stat`, `fs_mkdirs`, `os_path_abs`, `ls`, `cat`,
`pwd` — as placeholder stubs returning `none`. Previously those stubs only
existed after `import nytorch`; otherwise the names were absent from `globals_`
and lookup **fell through to the interpreter builtin bridge**, which implements
them properly. Registering the block eagerly made the stubs shadow the bridge,
so `fs_stat("/tmp")["is_dir"]` started returning `none`.

The stubs were removed so the fall-through is restored. Separately, `json_encode`
now emits `[1, 2, 3]` rather than `[1,2,3]`, matching the interpreter, for the
same reason: it used to reach the bridge and now resolves natively, so the two
encoders have to agree.

### Verification

- **313/313 examples on the interpreter, 313/313 under `--vm`** (exit code).
- **Zero new output divergences** against the baseline build; three examples
  (`phase4_5.ny`, `test_aiagent.ny`, `v4_lambda_functional_test.ny`) now agree
  where they previously did not.
- All runnable files in `tests/` pass on both engines.
- New `examples/vm_audit29.ny` pins all six fixes and asserts the *values*, not
  just termination; identical across engines.

### Verified clean this round

Dict and list methods (`keys`/`values`/`items`/`get`/`pop`/`insert`/`extend`/
`sort`/`reverse`, plus `min`/`max`/`sum`/`abs`/`round`/`pow`/`divmod`), class
protocols (`__len__`, `__getitem__`, `__call__`, `__repr__`), three-level
inheritance with correct override dispatch, `isinstance` up the chain, bitwise
operators, chained comparisons and truthiness — all byte-identical.

`"aXbXc".rsplit("X", 1)` returns `none` on **both** engines: the method is
missing rather than divergent, so it is a gap, not a bug, and is left for a
round that adds string methods deliberately.

### Still outstanding

- **129 pre-existing output divergences** between the engines. Now measured and
  enumerable, which makes them addressable in a way they were not before. Spot
  checks show two large families: integer `/` returning `5.0` on the interpreter
  versus `5` on the VM, and the VM not recognising `def init(self, ...)` as a
  constructor (`class_point.ny` prints `0` and `(none, none)`). Neither was
  touched this round; changing division semantics needs a decision about which
  engine is right, and that is a language-design call, not a bug fix.
- **Container allocation is still not reclaimed** — 735 MB for 300k iterations,
  unchanged since round 22, and still deserving its own round for the reasons
  given at the end of round 35.

---

## Round 37 — the `init` constructor, stub loops, and cutting the divergence backlog

Round 36 ended with 129 measured output divergences between the two engines and
no idea of their shape. This round categorised them instead of guessing, which
turned out to matter: three fixes closed **52** of them.

### 1. The VM did not recognise `init` as a constructor — FIXED

The single highest-impact bug of the project so far, by example count.

```
class A:
    def init(self, x):
        self.x = x
A(7).x    ->  none    on the VM   (correct: 7)
```

The interpreter accepts `init` *or* `__init__` — it tests both at three separate
call sites in `NythonExecutor.hpp`. The VM matched only `__init__`, at three
correspondingly separate sites. A class written with `def init(self, ...)`
therefore constructed successfully and then had **no fields set**: every
attribute read back as `none`, with no error raised anywhere.

That spelling is used by roughly 190 of the bundled examples, and 94 of the 129
divergent ones. The three VM sites now share an `is_ctor_name()` helper.

### 2. `list.sort()` returned none — VM — FIXED

The interpreter returns the sorted list, which is what makes the chained form in
the examples work:

```
[10,5,8,3,12,1,7].filter(f).map(g).sort()   ->  none on the VM
```

### 3. Two more none-returning stub loops shadowed the bridge — VM — FIXED

Exactly the bug class fixed in round 36, in two more places: 23 further names
(`open`, `readlines`, `file_size`, `file_read`, `path_exists`, `list_dir`,
`http_get`, `flush`, …) were registered as placeholders returning `none`, which
shadowed the interpreter builtin bridge once round 35 made the block register
eagerly.

Before removing them, **all 23 were called through the interpreter to confirm
the bridge really implements each one** — otherwise dropping a stub would turn a
silent `none` into a `NameError`, trading a quiet bug for a loud one. All 23
came back working, so all 23 stubs were removed.

Round 36 fixed one such loop; there were three. Worth remembering that fixing
the first instance of a pattern is not the same as fixing the pattern — a grep
for `for(auto& nm:{` found the other two in seconds and should have been the
round-36 follow-up.

### Verification

- **314/314 examples on the interpreter, 314/314 under `--vm`** (exit code).
- Output divergence between engines: **132 baseline → 129 (r36) → 80 now**, with
  **zero regressions** at any step, confirmed by comparing divergence *sets*
  against a build of the original tree.
- All runnable files in `tests/` pass on both engines.
- `vm_audit28` and `vm_audit29` still identical; new `vm_audit30.ny` pins this
  round's three fixes and asserts values.

### Still outstanding

- **80 output divergences remain.** The largest identified family is integer `/`
  returning `5.0` on the interpreter versus `5` on the VM. This is deliberately
  untouched: it is a language-design decision about whether `/` is true division
  (Python 3) or preserves integer type, and the bundled `arith_test.ny` asserts
  the VM's answer while the interpreter contradicts it. Picking a side changes
  the language, so it needs an owner's decision, not a bug fix.
- **Container allocation is still not reclaimed** — 735 MB for 300k iterations,
  unchanged since round 22.

---

## Round 38 — function display, missing methods, and a map of what's left

Round 37 left 80 divergences. This round grouped all 80 by their first differing
line before touching anything, which showed the remaining backlog is not one
problem but roughly a dozen small ones plus one design decision.

### 1. Function values printed as `none` — interpreter — FIXED

```
def make():
    def inner():
        return 42
    return inner
print make()        ->  none          (VM: <function inner>)
str(make())         ->  "user-data"
```

Two different meaningless answers for the same value, from two different code
paths (`printValue` had no case for a function and fell through to `none`;
`getStringValue` fell through to `Value::toString()`, which renders any
`USERDATA` as the literal `user-data`).

The important part is what this was *not*: the functions were entirely live.
`make()()` returns 42, `f != none` is true, `type(f)` is `"function"`. Only the
display was broken — which is worse than it sounds, because printing a
container full of handlers (`{k: none}`) looks exactly like a container full of
nulls, and that is precisely what `ee_dbg5.ny` was written to debug.

Both paths now render `<function name>`, matching the VM. The interpreter stores
internal identifiers (`__func__:inner`, `__lambda__`, `__class__:Point`), so a
shared `funcDisplayName()` strips the prefixes rather than leaking them —
`<function __func__:inner>` would have been a new divergence, not a fix, and the
first build of this change produced exactly that before it was caught.

`vm_audit31.ny` pins the *semantics* (`!= none`, `type()`) alongside the display,
so a future display change cannot quietly alter them.

### 2. `list.indexOf()`, `map.size()`, `map.length()` returned none — VM — FIXED

Missing method handlers, silently yielding `none` rather than erroring.

### Verification

- **315/315 examples on both engines**; all runnable `tests/` pass.
- Divergence: **132 baseline → 129 (r36) → 80 (r37) → 73 now**, still with
  **zero regressions** against the original-tree baseline.
- `vm_audit28`–`31` all identical across engines.

### The remaining 73, enumerated

Now grouped rather than guessed at. Largest families first:

1. **Integer `/` (~6 files)** — `25.0` / `5.0` / `30.0` on the interpreter,
   `25` / `5` / `30` on the VM. Still the one genuine language-design decision
   in the list, and still untouched: the bundled `arith_test.ny` asserts the
   VM's answer while the interpreter contradicts it, so there is no "correct"
   side to pick without an owner's ruling.
2. **Exception message text (3 files)** — `Error: division by zero` versus
   `Error: ZeroDivisionError: division by zero`. Cosmetic, mechanical to align,
   but it changes what user `except` blocks print, so it wants a deliberate
   choice of wording rather than making one engine imitate the other.
3. **`undefined` versus `none` (3 files)** — the interpreter has a distinct
   `UNDEFINED` value type that the VM lacks entirely.
4. **Dict and set iteration order (3+ files)** — both engines use hash order,
   but *different* hash orders: `['b','c','a']` versus `['c','b','a']`.
   Genuinely unspecified today; fixing it means choosing insertion-order
   semantics and implementing them in both engines.
5. **Tuples (2 files)** — `[('Alice', 95)]` on the interpreter versus
   `[['Alice', 95]]` on the VM. The VM has no tuple type; `zip()` and friends
   return lists. A real feature gap, not a bug.
6. **String quoting inside maps (2 files)** — `{name: Nython}` versus
   `{name: 'Nython'}`. The interpreter quotes strings inside lists but not
   inside maps; the VM quotes both. The interpreter is internally inconsistent
   here, so this one has a defensible answer.
7. **Out-of-range list index (1 file)** — the interpreter throws (so `except`
   catches); the VM returns `none`. Aligning this changes control flow across
   every program that indexes a list, so it was deliberately left for a round
   where it can be the only change under test.
8. Remainder: assorted single-file numeric-formatting and library differences.

### Still outstanding

**Container allocation is still not reclaimed** — 735 MB for 300k iterations,
unchanged since round 22.

---

## Round 39 — testing the surface every previous round skipped

Rounds 35–38 all filtered `gui`, `sdl`, `ide`, `server`, `socket` and `network`
out of the example sweeps. That excluded roughly 25 files plus two large suites
(`test_gui.ny`, 1053 assertions; `test_ide_smoke.ny`, 40) which had therefore
**never been run in any round**. Two of the three suites were failing.

That is the lesson worth recording above the bug list: those sweeps reported
green partly because they were not looking. A green round is evidence about what
was tested, and nothing at all about what was excluded.

### 1. The VM dropped default parameters on every class method — FIXED

```
class W:
    def __init__(self, x_or_w, y=0, w=0, h=0):
        if w == 0:
            self.x = 0; self.w = x_or_w      # intended for W(280)
        else:
            self.x = x_or_w; self.w = w      # intended for W(x,y,w,h)

W(280).w  ->  none      on the VM   (and .x wrongly became 280)
```

Defaults are populated at `MAKE_FUNCTION` runtime. Class methods never reach
`MAKE_FUNCTION` — they are invoked straight out of `sub_codes` — so `w` arrived
as `none`, `none == 0` evaluated false, and the constructor **took the wrong
branch**. The object was then built by the wrong code path with no error raised
anywhere: `W(280)` produced `x=280, w=none` instead of `x=0, w=280`.

`lib/gui.ny` uses this dual-signature constructor pattern throughout, which is
why the failure surfaced as `FAIL [w] got=<Widget instance> expected=280` in the
GUI suite and nowhere else.

Fixed by folding literal defaults (`0`, `""`, `1.5`, `true`, `none`) into
`param_defaults` at compile time in `visit_func`, so methods get them regardless
of the `MAKE_FUNCTION` path. Non-literal defaults still use the runtime path for
plain functions.

### 2. The interpreter evaluated chained receivers twice, compounding — FIXED

```
v.add(1).add(1).add(1)     ->  v.n == 7    (correct: 3)
```

Measured across chain lengths the pattern is exactly `2^n - 1`: 1, 3, 7, 15. The
callee-lookup fallback near the end of `evalCall` re-evaluated the entire callee
expression (`evalNode(cn->callee, ctx)`) in order to resolve the method — and
`cn->callee` is the attribute node whose object is the inner call, so the whole
receiver chain ran a second time at every level of nesting.

Any chain whose links have side effects therefore multiplied them silently. This
is what `test_webserver.ny` had been failing on: `val.required("username")
.required("email").required("password")` registered 11 rules instead of 6.

Fixed with a `receiver_cache_` keyed on the object node: `evalCall` has already
evaluated the receiver, so it publishes it before the fallback and
`evalAttribute` reuses it instead of re-running the expression.

### Verification

- `test_gui.ny` — **1053 passed, 0 failed**, identical on both engines
  (VM was 1052/1).
- `test_ide_smoke.ny` — **40 passed, 0 failed**, identical (VM was 39/1).
- `test_webserver.ny` — **71 passed, 0 failed**, identical (the *interpreter*
  was failing 2).
- All 13 `gui_tests/` pass on both engines.
- **327 examples run on both engines**, up from 315 — the GUI and network files
  are no longer excluded from the sweep.
- Divergence **73 → 72**, still **zero regressions** against the original-tree
  baseline.
- `vm_audit28`–`31` unchanged; new `vm_audit32.ny` pins this round's two fixes,
  including defaults on ordinary methods as well as constructors.

### Known harness limitation (not a product defect)

`examples/nython_ide.ny` and `gui_tests/test_12_ide_launch.ny` time out on both
engines. The headless SDL3 stub returns no events from `SDL_PollEvent`, so the
IDE's event loop never receives a quit and spins forever. The IDE's *widget*
layer is covered by `test_ide_smoke.ny`, but the main loop itself is untested.

Making the stub emit `SDL_EVENT_QUIT` after N polls (the stub already has
`ny_stub_push_quit`) would close this, and is the single largest remaining blind
spot in the test setup.

### Still outstanding

- **72 output divergences**, grouped by family in the round 38 notes. Roughly
  five of those families are language-design decisions rather than defects:
  integer `/`, dict/set iteration order, tuples, `undefined` vs `none`, and
  out-of-range indexing. They are deliberately not decided here.
- **Container allocation is still not reclaimed** — 735 MB for 300k iterations,
  unchanged since round 22.

---

## Round 40 — closing the IDE blind spot

Round 39 flagged that `nython_ide.ny` and `test_12_ide_launch.ny` time out
headlessly, leaving the IDE's main event loop the largest untested area. This
round closed that.

### Harness: `NY_STUB_AUTOQUIT`

The stub now synthesises a single `SDL_EVENT_QUIT` after *n* empty polls
(`NY_STUB_AUTOQUIT=<n>`), letting a GUI application shut down through its normal
path instead of spinning forever. Documented in `tests/ide/README_HEADLESS.md`.

**The latch matters, and getting it wrong was instructive.** The first version
re-armed after firing, so every poll returned a quit event. An application's
`while (SDL_PollEvent(&e))` drain loop then never terminates: with
`NY_STUB_AUTOQUIT=1` the IDE grew to **3.8 GB and was OOM-killed** (exit 137).

That looked exactly like an IDE memory leak. It was a defect in the test
instrument. Worth stating plainly because the failure mode is generic: a test
harness that supplies an unbounded resource will manufacture "bugs" in
well-behaved code, and the reflex to blame the code under test is wrong. Real
SDL delivers a quit once; the stub now does too, and the IDE peaks at 63 MB at
every quit point.

### Result

With the loop actually running, on **both engines**:

- All 13 `gui_tests/` pass, including `test_12_ide_launch.ny`.
- `nython_ide.ny` — the full IDE, importing `lib/gui.ny`, `ide_editor.ny` and
  `ide_workshop.ny` — starts, runs its event loop and exits cleanly at quit
  points 1, 2, 5, 150 and 200. Identical output on both engines.
- `test_gui.ny` (1053 assertions) and `test_ide_smoke.ny` (40) pass identically.

**341 example files now run on both engines with no exclusions at all**, up from
327 in round 39 and 313 in round 36 — the growth is entirely files that earlier
rounds were skipping. All `tests/` pass on both engines. Divergence holds at 72
with zero regressions.

### Still outstanding

- **72 output divergences**, roughly five families of which are language-design
  decisions rather than defects (integer `/`, dict/set iteration order, tuples,
  `undefined` vs `none`, out-of-range indexing).
- **Container allocation is still not reclaimed** — 735 MB for 300k iterations,
  unchanged since round 22. This is now the last outstanding item that is
  unambiguously a defect rather than a decision.

---

## Round 41 — GUI polish (icons, Dark+ theme, responsive layout) and a silent loop bug

### GUI work

**Real VS Code icons.** Microsoft's Codicons — the set VS Code itself uses —
installed as `assets/fonts/codicon.ttf` with a generated `lib/icons.ny` exposing
all **460** icons by name. Licensing is bundled: icons CC BY 4.0, code MIT.

The IDE's activity bar now uses them instead of emoji. That is not only
cosmetic: emoji are drawn by whatever emoji font the OS ships, so the toolbar
was multi-coloured, differently shaped on every platform and impossible to
theme. Codicons are monochrome glyphs that inherit the current text colour,
which is what makes VS Code's chrome themeable at all.

This required a fix in `gui_load_font`, which only ever matched a family name
against a hardcoded list of system font paths — a bundled font could not be
loaded at all. It now tries the family as a literal path first.

**VS Code Dark+ palette.** The theme was an iOS system palette, which is why the
IDE did not read as an editor. Replaced with the published Dark+ values:
`#1E1E1E` editor, `#252526` sidebar/panel, `#333333` activity bar, `#007ACC`
accent and status bar, `#D4D4D4` foreground, plus selection, borders, scrollbar
and tab states, and the ten Dark+ syntax token colours. Corner radius 8 → 4,
since VS Code chrome is near-square.

**Responsive layout.** `_build_layout` hardcoded `W = 1600, H = 960` and nothing
repositioned on resize — every widget kept its construction coordinates, so the
UI stayed pinned to the original geometry regardless of window size. It now
reads the real window size, and `_relayout()` recomputes geometry and pushes it
into the *existing* widgets (rebuilding would discard buffers, tabs and terminal
history). Overlays centre rather than sitting at fixed offsets, and everything
clamps at 640x400 so a narrow window cannot produce negative widths. Verified
from 1920x1080 down to 320x200 with no collapsed or negative panes.

### The bug that test found

Writing `test_13_icons_theme.ny` produced this:

```
interpreter:  Results: 46 passed, 0 failed
VM:           Results: 27 passed, 0 failed
```

Both reported **zero failures**. The VM was silently skipping 19 assertions. A
suite that under-counts while reporting green is worse than one that fails: it
is a green light with no evidence behind it, and every previous round's VM pass
counts were potentially affected.

Minimised:

```
for n in ["files","search","source-control","debug-alt",
          "sparkle","folder","file","play"]:
    check("i " + n, ic.has(n), true)      # interpreter: 8 iterations, VM: 1
```

The trigger is a multi-line list literal in the loop header **and** a call in the
body. Either alone is fine.

`nython -d` made the cause immediate: the multi-line form was **missing the
`POP_TOP` after `CALL_FUNCTION`**. The parser yields a bare expression node
rather than a BLOCK when a statement body is a single expression, and only BLOCK
bodies reach `visit_stmt`, which is what emits that `POP_TOP`. So the call's
return value stayed on the stack every iteration — and `FOR_ITER` reads
`stack_.back()`, so it read the leftover instead of the iterator and the loop
ran exactly once. Exactly the same failure mode as the round 35 `break` bug:
anything stray on the value stack corrupts the enclosing loop's iterator.

Fixed by routing loop and loop-else bodies through `visit_stmt`.

### The over-broad first fix, and why the constraint is interesting

The first version of that fix also routed **if-branches** through `visit_stmt`.
Two nytorch suites regressed, and the reason is worth recording: **Nython has no
separate ternary node** — `a if c else b` is an `IfNode`, the same type as a
statement `if`. Emitting `POP_TOP` in an if-branch therefore discards the
*ternary's value*. The visible symptom was a dict literal containing a ternary
coming back with its keys and values swapped:

```
{5: 'avg_confidence', none: 'n_steps'}     instead of
{n_steps: 5, scratchpad_entries: 5, avg_confidence: 0.0357}
```

The if-branch changes were reverted and the constraint documented at
`visit_if`. Consequence, now known and written down: a bare call as an
if-branch still leaves its result on the VM stack. Fixing that properly needs
the parser to distinguish statement-ifs from ternaries first, which is a
separate piece of work rather than something to bolt on here.

This was caught only because regressions are checked by comparing divergence
*sets* against a build of the original tree. A pass/fail count would have shown
72 → 74 and buried which two files changed.

### Verification

- 342 examples and all `tests/` pass on both engines.
- `test_gui` 1053/1053, `test_ide_smoke` 40/40, `test_webserver` 71/71,
  `test_nytorch15` 184/184, `test_nytorch16` 153/153 — all identical across
  engines.
- New `test_13_icons_theme.ny` (46 assertions, now equal on both engines) and
  `vm_audit33.ny` pinning the loop fix *and* the ternary constraint it must not
  break.
- Divergence back to **72** with **zero regressions** against baseline.

---

## Round 42 — making the IDE real

The IDE looked complete and was, in its core, a mockup. This round replaced the
simulation with the actual toolchain.

### What was actually there

`_run_file` did not run anything. It scanned the buffer for lines beginning
`print ` and echoed the text after them, then reported:

```
✓ Execution complete — 0 errors
```

unconditionally, with `run_elapsed_ms = 42` hardcoded. It could not fail, could
not produce output a real run would produce, and reported success for a file
with a syntax error in it. `print(6 * 7)` displayed `(6 * 7)`, not `42`.

The rest of the pipeline matched:

- `_tokenize_file` re-implemented the lexer in Nython over buffer lines, so its
  tokens could disagree with the real lexer's.
- `_ast_file` built XML by matching line prefixes — an invented tree.
- `_disasm_file` emitted one `EXEC` per non-blank line.
- `_profile_file` fabricated timings.
- `_repl_execute` pattern-matched: `2 + 2` printed `<expression>`.

None of them ever invoked the compiler.

### `lib/ide_toolchain.ny`

A bridge that shells out to the real binary via `os_exec` (which captures
stdout; stderr is merged with `2>&1`, and the exit status is smuggled out on a
trailing `__NY_EXIT__` line since `os_exec` returns output only).

- `run(source, name, use_vm)` — real execution on either engine, real exit code,
  measured elapsed time.
- `tokenize` / `ast` / `disasm` — real `-t` / `-a` / `-d` output. The existing
  `TokenViewer` and `ASTViewer` widgets already had `parse_xml`, and the real
  tools already emit XML, so they are fed directly.
- `diagnose(source, name)` — a compile-only pass whose messages become
  structured `Diagnostic` records for the PROBLEMS panel.
- `tokens()` — parses the token XML into the viewer's tuple shape.

The IDE now wires Run, Tokenize, AST, Disassemble, PROBLEMS and the REPL to it.
Run reports the real exit code and duration, colours error lines, and refreshes
diagnostics afterwards; a failing file now genuinely reports failure.

**The REPL evaluates.** It replays the session's accepted declarations and
prints the new expression, so values are the language's own:

```
>>> 2 + 2            -> 4
>>> var n = 10       -> defined
>>> n * n            -> 100
>>> def sq(x): ...   -> defined
>>> sq(9)            -> 81
>>> nope(            -> error
```

A declaration only joins the session after it compiles cleanly, so one broken
line cannot poison every later evaluation.

### Verification

`examples/gui_tests/test_14_toolchain.ny` — 28 assertions, passing on both
engines. The central one is deliberate: the expected value must be *computed*,
not echoed. `6 * 7` is asserted to produce `42`, a string that appears nowhere
in the program source — the old mockup could not have passed it.

Also asserted: failure really fails (nonzero exit for a syntax error), a runtime
error surfaces `ZeroDivisionError`, a clean file yields zero diagnostics, tokens
carry real types and line numbers, the AST is the parser's own XML, and the
disassembly contains a real constants pool and `LOAD_CONST` instructions.

- 344 examples and all `tests/` pass on both engines.
- `test_gui` 1053/1053, `test_ide_smoke` 40/40, `test_13` 46/46, `test_14` 28/28.
- Divergence holds at **72**, zero regressions.

### Honest status of the remaining IDE features

- **Debugger** — still simulated. Real breakpoints, stepping and variable
  inspection need runtime support in the VM (a debug hook, a pause/step protocol
  and frame introspection) that does not exist yet. Shelling out cannot provide
  it. This is the largest genuine gap and wants its own round, starting in the
  VM rather than the IDE.
- **Profiler** — still invents timings. A real one needs per-function counters in
  the interpreter, same story.
- **AI chat** — routes keywords to IDE actions, which are now real actions
  rather than mockups, so the routing became genuinely useful. It is not a
  language model; `lib/aiagent.ny`'s analysis classes are not yet wired in.

---

## Round 43 — pointer feedback, draggable panes, universal value inspector

### 1. The cursor never changed — FIXED

`gui_set_cursor()` has existed all along with twelve named system cursors. It
was never called. The pointer stayed an arrow over everything: over editor text,
over buttons, over pane edges that can be dragged.

That is one of the strongest tells that a UI is not a real application. A text
area that does not show an I-beam reads as a *picture* of a text area.

`CursorManager` (in `lib/gui.ny`) registers hover regions per frame with
priorities, and pushes a shape to SDL only when it actually changes — a
mouse-motion storm does not become a syscall storm. It also supports `lock()`,
which matters for drags: a pane resize must keep its resize cursor even when the
pointer runs off the splitter mid-drag.

Wired through the IDE: I-beam over the editor and output panels, hand over the
toolbar, activity bar, sidebar, tab bar, panel tabs, minimap and status bar, and
resize cursors over both splitters.

### 2. Panes are now draggable — NEW

The sidebar/editor and editor/panel splitters can be dragged, with the
`sizewe` / `sizens` cursors that advertise it. Constrained (sidebar 140px to
window-320, editor/panel ratio 0.20–0.85) so no pane can be dragged out of
existence. `editor_ratio` is honoured by `_relayout`, so a dragged split
survives a window resize.

### 3. Universal value inspector — NEW

`lib/ide_inspector.ny` renders any Nython value for the debug / watch / REPL
panels: a type name, a Codicon glyph per type, a safely truncated one-line
summary, and an expandable tree for lists, maps and instances.

### A real language inconsistency, found by writing it

`len()` on a string counts **characters** — `len("日本語")` is 3 — but `s[i]`
and `s[a:b]` index **bytes**. So the obvious way to walk a string corrupts any
non-ASCII text:

```
var s = "aébç"        # len(s) == 4
var out = ""
var i = 0
while i < len(s):
    out = out + s[i]  # s[1] is one BYTE of é
    i = i + 1
# out == "aéb"  — the ç is gone, silently
```

Both engines agree, so this is a language semantics question, not an engine bug,
and it is deliberately **not** changed here: making indexing character-based to
match `len()` is the coherent answer and matches the precedent `len()` already
sets, but it would change the meaning of every string slice in the codebase
(`lib/gui.ny` alone slices strings heavily). That is an owner's decision, like
integer `/`, and it wants its own round with the 345-example suite behind it.

Worth recording how this was found: the inspector's first version hand-rolled
UTF-8 continuation-byte arithmetic *assuming* byte strings, and mangled `café`
into `caf\x-61\x-87` — the exact corruption the module existed to prevent. Two
wrong assumptions cancelled into visible damage: that strings were byte-indexed
(half true) and that `ord()` returned an unsigned byte (it is signed, so
`0x80..0xFF` arrive as negative and every UTF-8 byte tested as a control
character).

The module now assumes nothing: it never reassembles a string from indexed
pieces, truncates with a character count as a byte budget (safe, since character
count <= byte count, so the cut can only land on an ASCII boundary), and
rebuilds only when an ASCII control character is actually present. Unicode,
accents, CJK and Codicon glyphs round-trip byte-identical.

### Verification

- `examples/gui_tests/test_15_cursor_inspector.ny` — 46 assertions, identical on
  both engines. Covers cursor priority, last-wins-at-equal-priority, lock/unlock
  across a simulated drag, suppression of redundant cursor writes, every value
  type's name/icon/summary, expansion depth and keys, and Unicode round-trip
  including a Codicon glyph as a *value*.
- 345 examples and all `tests/` pass on both engines.
- `test_gui` 1053/1053, `test_ide_smoke` 40/40, `test_13` 46/46, `test_14` 28/28.
- Divergence holds at **72**, zero regressions.

### Still simulated (unchanged, and still the largest gap)

The debugger and profiler. Real breakpoints, stepping, frame and variable
inspection need a debug hook, a pause/step protocol and frame introspection in
the VM — the inspector built this round is the *display* half of that feature,
and is ready to render frames the moment the runtime can produce them.

---

## Round 44 — the profiler now measures

Round 42 made Run, Tokenize, AST and Disassemble real but left the profiler
fabricating numbers: `_profile_file` scanned the buffer for `def ` lines and
invented a duration for each. It could not identify a hot spot, because it never
observed one.

Unlike the other four, this could not be fixed by shelling out — the toolchain
had nothing to shell out *to*. So the measurement was added to the runtime.

### Runtime: real per-function accounting

Every call in the interpreter funnels through `evalCall`, which makes it the one
place instrumentation is both complete and cheap. A scoped `ProfScope` records:

- **calls** — exact invocation count
- **total_ns** — wall time including callees
- **self_ns** — wall time excluding callees, which is what actually identifies a
  hot spot

Two details matter and are easy to get wrong:

- **Self time** subtracts child time, tracked through a `prof_child_ns_` value
  each frame saves and restores. Without it every caller looks as expensive as
  its callees and the ranking is meaningless.
- **Recursion** is charged only at the outermost activation (`depth == 0`).
  Otherwise a recursive chain counts the same interval once per level and
  `fib(18)` reports absurd totals. Calls are still counted per invocation, so
  `fib(12)` correctly reports 465.

Off by default and gated on a flag checked before any work, so a normal run is
unaffected — measured at 202/170 ms unprofiled versus 202 ms profiled on the
same workload, i.e. within noise.

### `--profile` / `-p`

Runs a script and prints the measured report after the program's own output,
delimited by `__NY_PROFILE__` so a caller can separate the two:

```
$ nython --profile p.ny
599970006
__NY_PROFILE__
name,calls,total_ms,self_ms
slow,3,159.474,159.474
outer,1,159.716,0.122
fast,3,0.120,0.120
```

`outer` shows 159.7 ms total but 0.122 ms self — it spends essentially all its
time in `slow`, which is exactly the distinction a profiler exists to draw.

### IDE

`Toolchain.profile()` parses the report into `[name, calls, total_ms, self_ms]`
rows sorted hottest-first, and `split_program_output()` returns the program's
own output with the report stripped. `_profile_file` feeds the PROFILER panel
from those rows.

### Verification

`examples/gui_tests/test_16_profiler.ny` — 14 assertions, identical on both
engines. The design is deliberate: `hot()` does ~50x the work of `cold()`, and
the test asserts the profiler *ranks them that way*. The old implementation,
which timed nothing, could not have passed it. Also asserted: self time is
strictly less than total for a function that delegates, the recursive call count
is exact, recursive totals are not inflated, program output never leaks the
report, and a program with no calls profiles cleanly instead of erroring.

- 346 examples and all `tests/` pass on both engines.
- Divergence holds at **72**, zero regressions.

### Remaining gap: the interactive debugger

Still simulated, and now the only fabricated feature left. Breakpoints, stepping
and frame inspection need a pause/resume protocol and frame introspection —
`ProfScope` proves the call-site hook is the right seam, but a debugger also
needs to *stop* there and hand control back, which is a control-flow change
rather than an accounting one. `lib/ide_inspector.ny` (round 43) is already the
display half and can render frames as soon as the runtime can produce them.

---

## Round 45 — blueprint audit, and the three foundations that were missing

Audited the stack against the seven-layer blueprint before writing anything.
Most of it exists — 138 widget classes, tooltips, tree views, context menus, a
command palette, ANSI handling in the terminal panel. Three things the blueprint
singles out as load-bearing were absent entirely.

### Audit result

| Layer | Present | Missing |
|---|---|---|
| L1 OS | window mgmt, vsync, usable bounds | **High-DPI (0 references)**, IME `TEXT_EDITING` |
| L2 graphics | rounded rects, gradients, shadows, blur | glyph atlas, kerning, ligatures |
| L3 framework | theming, focus tracking | **layout engine (no Flex/Layout class)**, tab navigation, z-index |
| L4 widgets | tooltip, tree, menu, checkbox, slider, dropdown | Splitter widget, ScrollArea class |
| L5 editor | minimap, syntax highlight | **Piece Table / Rope**, undo/redo, multi-cursor, bracket match |
| L6 IDE | command palette, ANSI, autocomplete | docking, hover tooltips |
| L7 polish | `animate`, `lerp` | **easing functions (0 references)** |

### 1. Motion — `lib/gui_motion.ny`

Widgets stepped animated values linearly. Linear motion is the most recognisable
"homemade UI" tell, because physical objects accelerate and decelerate.

Fourteen standard curves (quad, cubic, quart, quint, expo, back, elastic,
bounce), all normalised so `f(0)=0` and `f(1)=1` and therefore interchangeable,
plus a `Tween` driver that takes a `dt` from the frame loop. Unknown curve names
degrade to linear rather than failing, so a typo in a theme cannot break
rendering. Input outside `[0,1]` is clamped, not extrapolated — overshoot curves
already exceed 1.0 mid-flight by design, and extrapolating would send a panel
off screen.

### 2. Layout — `Flex` in the same module

Every widget was positioned by hand-computed pixel arithmetic. That is *why* the
IDE was pinned to 1600x960 for so long: there was no solver, only constants.

`Flex` is a row/column solver with fixed basis, grow weights, gaps, padding,
minimums and justification. Validation worth noting: fed the IDE's own row
(activity 52 fixed, sidebar 260 fixed, editor grow, minimap 110 fixed) at
1600x960, it produces `editor.w == 1178` — byte-identical to the hand-computed
value in `_relayout`. At 420px wide the minimum engages and no pane goes
negative.

### 3. Buffer — `lib/gui_piecetable.ny`

The editor stored text as a list of line strings, so every keystroke rebuilt a
line and every paste rebuilt a large string.

A piece table never mutates stored text: two append-only buffers (`original`,
`add`) plus an ordered list of `(buffer, start, length)` windows. Editing is list
surgery on pieces, not string surgery on text. Because the buffers are never
rewritten, an old piece list stays valid forever — which makes undo a snapshot of
the piece list and cheap enough to keep 200 of. `replace()` folds its delete and
insert into a single history entry so one edit is one undo. `compact()` merges
adjacent contiguous pieces without changing the document.

### 4. High-DPI — `gui_display_scale()` / `gui_window_scale()`

Nothing in the codebase queried display scale, so every metric was a raw pixel
count: on a Retina or 4K panel the whole interface renders at half size with
blurry text. The blueprint calls this out first for a reason.

Two builtins expose `SDL_GetDisplayContentScale` and `SDL_GetWindowDisplayScale`
(the latter matters when a window is dragged to a second monitor). The IDE
multiplies its chrome metrics through `scaled()`, which rounds half-up; at scale
1.0 every number is bit-identical to before, so nothing changes on a standard
display. The test stub honours `NY_STUB_DPI_SCALE` so HiDPI behaviour is
testable headlessly.

### A language bug this surfaced

`from` and `to` are reserved words and cannot be used as identifiers — fair
enough. What is not fair: **a module with a syntax error imports silently**.
`import "lib/gui_piecetable.ny"` printed "imported ok", and then every class in
it constructed to `none` and every method returned `none`. No error, anywhere.

The failure looked like a broken class rather than a broken file, and cost a
bisect over the module to find. An import that cannot parse its target should
say so. Recorded here rather than fixed, since `vm_import` error handling wants
its own change under test.

### Verification

`examples/gui_tests/test_17_motion_layout_buffer.ny` — **80 assertions**,
identical on both engines: every curve normalised at both endpoints, out-curves
front-load and in-curves back-load, overshoot curves exceed 1.0, clamping,
tween lifecycle and reversal; flex fixed/grow/min/gap/padding/justify including
the 1178px reproduction; piece-table insert/delete/substr/undo/redo/line-mapping,
single-step replace, and that the original buffer is never mutated.

`test_13` extended to 53 assertions covering display scale and the rounding rule.

- 347 examples and all `tests/` pass on both engines.
- `test_gui` 1053/1053, `test_ide_smoke` 40/40, `test_14` 28, `test_15` 46,
  `test_16` 14, `test_17` 80.
- Divergence holds at **72**, zero regressions.

### Still outstanding from the blueprint

Glyph atlas and text shaping (kerning/ligatures) — the largest remaining
quality gap, and genuinely hard: shaping normally means HarfBuzz. Docking,
multi-cursor, bracket matching, IME `TEXT_EDITING`, and the interactive
debugger. The piece table and flex solver are built and tested but not yet
adopted by `RichEditor` and `_relayout`; swapping them in is a mechanical change
that should be its own round so a regression is attributable.

---

## Round 46 — adopting the foundations, and making failed imports visible

Round 45 built the piece table, flex solver and easing curves but left them
unadopted, and said so. This round wires the buffer in and fixes the import bug
that round found.

### 1. The editor buffer is piece-table backed — DONE

`EditorBuffer` stored text as a list of line strings: every keystroke rebuilt a
line, every paste rebuilt a large string, and there was **no history at all** —
the IDE had no undo.

It is now backed by `PieceTable`, with the line list kept as a lazily rebuilt
cache behind a dirty flag. That matters for adoption cost: `get_line`,
`get_all_text`, the syntax highlighter and the minimap all read `self.lines` and
none of them changed. `insert_char`, `delete_char_back` and `insert_newline`
convert the cursor to an offset and edit the table instead of splicing strings.

Joining two lines with backspace is now literally "delete the newline between
them", which is both simpler and correct at the boundary — the old code special-
cased it by rebuilding two lines and rewriting the list.

New: `undo()`, `redo()`, `can_undo()`, `can_redo()`, with `_clamp_cursor()`
because history can shorten the document out from under the cursor.

### 2. A module with a syntax error imported silently — FIXED

Found in round 45 and worth stating plainly, because it is the worst failure
mode a language can have:

```
import "lib/gui_piecetable.ny"      -> printed nothing, appeared to succeed
var pt = PieceTable("abc")
pt.text()                           -> none
```

Every class in the module constructed to `none` and every method returned
`none`, with no diagnostic anywhere. The cause was `catch (...) {}` around the
module's parse-and-execute in `evalImport`. A syntax error in the imported file
was caught and discarded, so the import "succeeded" having defined nothing.

The damage is that the failure presents as a *broken class* rather than a broken
file, so the search starts in the wrong place entirely — it cost a line-by-line
bisect of a 300-line module to find a missing keyword.

Now: a parse failure reports the file and the reason and raises `ImportError`
rather than continuing. A bare `return` at module scope is still tolerated, and
a Nython exception thrown inside a module propagates instead of vanishing.

This is a behaviour change — code that silently depended on a broken import now
fails loudly — so the full suite was re-run: 347 examples and all `tests/` still
pass on both engines, with zero new divergences.

### Verification

`examples/gui_tests/test_18_editor_buffer.ny` — 28 assertions, identical on both
engines: insert/newline/backspace with cursor tracking, line-count changes,
undo through every edit in order back to the original, redo, offset mapping on
each line of a multi-line document, mid-line editing, and two properties worth
pinning — the loaded file is never mutated whatever the history, and backspace
at offset 0 is refused rather than corrupting the buffer.

- 347 examples and all `tests/` pass on both engines.
- `test_gui` 1053/1053, `test_ide_smoke` 40/40, plus tests 13–18.
- Divergence holds at **72**, zero regressions.

### Still outstanding

`Flex` is tested but `_relayout` still uses hand-computed arithmetic; the solver
reproduces its numbers exactly (`editor.w == 1178`), so the swap is mechanical
and belongs in its own round. Beyond that, unchanged from round 45: glyph atlas
and text shaping, docking, multi-cursor, bracket matching, IME `TEXT_EDITING`,
and the interactive debugger.

---

## Round 47 — Flex adopted, and the three missing widget classes

### 1. `_relayout` now uses the Flex solver — DONE

Deferred twice with the reasoning that it should be its own change so a
regression would be attributable. It is now done, and the swap is provably
behaviour-preserving.

The IDE's geometry is declared rather than derived: a vertical stack of
toolbar / content / status, and a content row of activity | sidebar |
editor(grows) | minimap. Checked against the old hand arithmetic at five window
sizes:

```
1600x960   flex=[38, 896, 312, 1178, 1490]   old=[38, 896, 312, 1178, 1490]
1280x720   flex=[38, 656, 312,  858, 1170]   old=[38, 656, 312,  858, 1170]
1920x1080  flex=[38,1016, 312, 1498, 1810]   old=[38,1016, 312, 1498, 1810]
800x600    flex=[38, 536, 312,  378,  690]   old=[38, 536, 312,  378,  690]
640x400    flex=[38, 336, 312,  218,  530]   old=[38, 336, 312,  218,  530]
```

Identical everywhere, including where the editor minimum engages. The point is
not that the numbers changed — it is that adding a pane is now an `add()` call
rather than an audit of every offset computed below it.

### 2. `Splitter` — the audit's missing L4 widget

The IDE grew ad-hoc splitter handling inline in `handle_event`. This is the
reusable widget: orientation-aware cursor shape, a grab band wider than the
visible line (`hit_slop`, since a 1px target is unusable), drag with clamping
against `min_before` / `min_after`, and an `on_move` callback.

Clamping is the part worth testing: a drag past either end must pin the divider,
never invert the two panes. Pinned both directions, plus that a move delivered
after release is ignored rather than causing drift.

### 3. `ScrollArea` — centralised scrolling and virtualization

Scrolling was reimplemented per widget with its own clamping. This owns content
extent, viewport, clamping, wheel and page steps, scrollbar thumb geometry
(length proportional to the visible fraction, floored at 24px so it stays
grabbable in a long document), and `visible_range()` — the virtualization the
blueprint calls for, so a 3000px document renders ~18 rows instead of all of
them.

### 4. `FocusManager` — Tab navigation

Focus was tracked ad hoc per widget with no way to move between them, so Tab did
nothing at all. This owns the ring: register, focus by name, `next()` / `prev()`
that both wrap (focus stuck at an end of the ring is the classic bug here), and
`has_focus()`.

### Verification

`examples/gui_tests/test_19_widgets.ny` — 48 assertions, identical on both
engines: splitter hit band, drag clamping in both directions, no post-release
drift, horizontal orientation; scroll clamping at both ends, wheel and page
steps, thumb position and floor, virtualized row range, and the degenerate case
where content is smaller than the viewport; focus wrap in both directions,
failed lookups leaving focus unchanged; and the five-size Flex/hand-geometry
equivalence above.

- 349 examples and all `tests/` pass on both engines.
- `test_gui` 1053/1053, `test_ide_smoke` 40/40, tests 13–19 all green.
- Divergence holds at **72**, zero regressions.

### Still outstanding

`Splitter`, `ScrollArea` and `FocusManager` are built and tested but not yet
adopted by the IDE, which still uses its inline drag code and per-widget
scrolling — the same "built, not adopted" state `Flex` was in last round, and it
should be resolved the same way, as its own change.

Unchanged: glyph atlas and text shaping (kerning/ligatures) remains the largest
quality gap and realistically needs HarfBuzz; docking; multi-cursor; bracket
matching; IME `TEXT_EDITING`; and the interactive debugger, which is still the
only fabricated feature left in the IDE.

---

## Round 48 — screenshots, a wrong-file discovery, and a real parser bug

The first visual evidence of the running IDE. It changed the picture materially.

### The IDE being edited was not the IDE being shipped

There are two implementations:

- `nython_ide.ny` (repo root, **v4**, ~3650 lines) — what `--ide` actually
  launches, because `launch_ide()` checks `<binary_dir>/nython_ide.ny` first.
- `examples/nython_ide.ny` (**v3.0**, ~2400 lines) — what rounds 42–47 modified.

So the toolchain bridge, cursor manager, piece-table buffer, Flex relayout and
HiDPI work from those rounds were never in the product. The suites those rounds
added kept passing, which is exactly why this went unnoticed: they tested the
file being edited, not the file being run.

A correction to those rounds' framing: **v4 was never a mockup.** It already
executes code for real through `popen`, and already has workspace and project
handling, menus with accelerators, find/replace, breakpoints, a command palette,
cursor feedback and undo. The "the IDE is simulated" finding in round 42 was
true of v3 only. `IDE_FILES.md` now records which file is which so this cannot
repeat.

### Defects visible in the screenshots, traced and fixed

**Two Run buttons.** A green ▶ is drawn at x=12 and `run_modes` lists `"Run"`
again as the first chip at x=106. The chip is now suppressed, but the entry
stays in the list: mode indices are hardcoded throughout (0=Run, 1=VM,
3=Tokenize, 4=AST, 5=Disasm) and renumbering would silently rewire every menu
command.

**Blank icons in the activity bar.** The rail asks for seven icons; `Icons.draw`
had cases for five. `outline` and `ai` fell through to a fallback that draws an
empty rounded box — literally the blank squares in the screenshot. Both drawn.

**Empty Explorer.** `open_folder(getcwd())` with no fallback: when it failed the
tree stayed empty permanently while the console still reported files loaded. Now
tries getcwd, ".", the parent, then `$HOME`/`%USERPROFILE%`, and normalises
Windows backslashes before stat-ing.

**Error text bleeding out of the sidebar.** Drawn with no clip, so a long
Windows path ran across the panel below. Now clipped and ellipsised.

**"Resized 1366 x 697" in the status bar.** Debug text written to `status_msg`
on every resize event, displacing real messages. The window size is already
shown at the right of the status bar. Removed.

### A genuine parser bug

Found while writing the icon test. Three lines:

```
for j in ["x", "y",
          "z"]:
    var t = 1          # SyntaxError: Unexpected token: 4
```

The same loop with the list on one line parses fine.

The lexer tracks indentation inside brackets. The continuation line's 10 spaces
push an `Indent`; the body's 4 spaces then emit a `Dedent`; the post-pass that
suppresses in-bracket indentation cancels them against each other, and the body
**never receives an `Indent` token at all**. A `-t` token dump confirmed it: the
body's `var` follows the header's `NewLine` with no `Indent` between them.

Fixed in the lexer: a bracket-depth counter, and `handle_indentation()` consumes
the whitespace and returns without touching the indent stack while any bracket
is open. A first attempt in the parser (consume all pending newlines before
looking for `Indent`) changed nothing, because the token stream was already
damaged upstream — worth recording, since the parser was the plausible-looking
place and it was the wrong one.

This error had appeared twice in earlier rounds and been worked around by
rewriting the test rather than investigated. That was a mistake: it was a real
language bug, and any user writing a wrapped list in a loop header would hit it.

A lexer change touches every file, so the full suite was re-run: **350 examples
and all `tests/`, both engines, zero regressions**, divergence still 72.

### The test that caught three icons — and was wrong about them

`test_20_ide_v4.ny` drives `Icons.draw` with a recording renderer and asserts
every name draws something distinct from the fallback. It immediately reported
`run`, `warning` and `breakpoint` as blank.

They were not. The recorder implemented `draw_line`, `draw_rounded_rect`,
`fill_rounded_rect`, `draw_circle` and `fill_xywh`, but not `fill_polygon` or
`fill_circle` — which is exactly how those three icons are drawn. The test was
inventing failures. A recording double has to implement the whole surface it
stands in for. Recorder completed; 31 assertions, both engines.

### High-DPI in the shipped IDE

v4 queried no display scale, so every metric and font size was a raw pixel
count. All ten chrome metrics and all five fonts now go through `dp()`, which
rounds half up; at scale 1.0 every value is identical to before.

### Verification

- 350 examples and all `tests/` pass on both engines.
- Divergence holds at **72**, zero regressions.
- `test_20` 31/31; tests 13–19 unchanged and green.
- The shipped IDE starts and exits cleanly on both engines at scale 1.0 and 2.0.

---

## Round 49 — motion in the shipped IDE, and bounded undo

Closing the two gaps identified at the end of round 48 as genuinely missing from
`nython_ide.ny` (v4), rather than merely absent-because-v4-has-its-own.

An audit first, because the round 48 answer to "is everything in place?" was
"no, and here is precisely what". Verified by grep against the shipped file:
duplicate-Run fix, workspace fallback, error clipping, status-noise removal and
HiDPI (15 `dp()` call sites) are all present in v4; the icon fix is in the
shared `ide_icons.ny`; the lexer, import and profiler fixes are in the compiler
and benefit everything.

`CursorManager`, `Toolchain`, `Splitter`, `ScrollArea` and `FocusManager` are
**not** in v4 and should not be: v4 has its own `_apply_cursor()` covering
I-beam over text, resize over both splitters and hand over the menu bar; its own
`popen` build pipeline against the real interpreter; and its own splitter drag,
scrolling and focus. Forcing the library versions in would be churn with
regression risk and no visible gain.

Two things were genuinely missing.

### 1. Nothing eased — FIXED

v4 had two references to easing in 3,650 lines and no animation. Toasts appeared
and vanished at full opacity; panes snapped between open and closed in a single
frame. Instant or linear transitions are the clearest signal that a UI is not a
real application, because nothing physical moves that way.

**Toasts** now slide in from the right on `out_cubic` over 220 ms, hold, then
fade over the last 600 ms of their life. Age is already tracked per toast, so
this needed no new state.

**Panes** (sidebar and bottom panel) now animate open and closed. Width and
height are multiplied by an animation value in `_layout()` rather than switching
between zero and full, so the resting layout is bit-identical to before —
`sidebar_anim` and `panel_anim` are exactly 0.0 or 1.0 at rest.

The animation uses exponential approach: each frame closes a fixed *fraction* of
the remaining gap. That decelerates by construction, cannot overshoot, and
terminates in the same number of frames regardless of distance — all three of
which a fixed-size step gets wrong. (The first version of this change was a
fixed step with a comment claiming `out_cubic`; the comment was aspirational and
the code was linear. Fixed rather than reworded.)

### 2. Undo held 50 whole-file copies — BOUNDED

Measured on a 140 KB document: 50 undo steps retained **7,000,000 characters** —
fifty copies of text that is almost entirely identical between steps.

Two bounds, neither changing behaviour: consecutive identical states are not
stored at all, and the stack is trimmed against a ~4 MB character budget as well
as the existing 50-step cap, so a large file keeps fewer steps instead of
proportionally more memory.

This is a bound, not a fix. The fix is the piece table: `lib/gui_piecetable.ny`
stores the text once and makes each history entry a list of spans —
**140,050 characters** for the same 50 steps on the same document, a ~50x
difference, measured not estimated. Adopting it means re-backing `EditorBuffer`,
which every editor feature reads from, so it belongs in its own change where a
regression would be attributable.

### Verification

- `test_20` extended to **41 assertions**, identical on both engines: icon
  coverage, plus curve normalisation, deceleration, and that the pane
  approach converges quickly, never overshoots and never undershoots.
- 350 examples and all `tests/` pass on both engines.
- The shipped IDE starts and exits cleanly on both engines at DPI 1.0 and 2.0.
- Divergence holds at **72**, zero regressions.

---

## Round 50 — writing for a runtime that does not reclaim

Prompted by the question of whether the new GUI/IDE code is designed to work
*with* the garbage collector. It was not. This round measured the cost and
rewrote the offenders.

### The measurement

The interpreter does not reclaim containers (round 22 onward). `ide_editor.ny`
already carried a comment about it — a 3,087-line file once needed 1.5 GB to
open, and a 13,000-line file was OOM-killed.

```
4,000 elements via  a = a + [i]    ->  19,881 ms   2,417 MB
4,000 elements via  a.append(i)    ->      23 ms       1 MB
```

**~860x slower and ~2400x the memory for an identical result.** At 20,000
elements the concatenating form is OOM-killed at 3.8 GB.

### My own modules were the worst offenders

Of 24 `x = x + [y]` sites in the tree, **12 were in the five modules added in
rounds 42–49**. All twelve are now `append`, plus the inspector's tree walk,
which concatenated a child's rows into the parent's list per node — quadratic in
node count.

Worth stating plainly: this runtime characteristic was documented in the
codebase before I started, and I wrote the anti-pattern into every new module
anyway.

### Snapshot history was the real cost

`lib/gui_piecetable.ny` was built to make editing cheap, then undone by its own
history: a copy of the piece list per edit, which is O(pieces) allocation per
keystroke.

```
400 edits, max_undo = 200  ->  373 MB
400 edits, max_undo =  50  ->  367 MB
400 edits, max_undo =  10  ->  363 MB
```

Capping the history barely moved it. That is the diagnostic: the memory was the
**discarded** snapshots, not the retained ones, so no cap could fix it — the
allocation had already happened.

History is now the inverse **operation**: `{op, off, len, txt}`, four scalars
plus the removed text for a delete. O(1) per edit, nothing scaling with document
or piece count.

```
400 edits, operation-based  ->   56 MB     (373 -> 56)
```

`replace` records one `replace` entry holding the removed text and inserted
length, so one replace is still one undo.

### An aliasing bug I introduced converting to append

Switching `_push_undo` from `stack = stack + [snap]` to `stack.append(snap)`
broke `replace()`, which discarded an unwanted entry by saving
`self.undo_stack` and restoring it afterwards. That only worked while the stack
was *replaced* on each push; once it was mutated in place the saved name was the
same object and the restore was a no-op, so replace became two undo steps.

`test_17` caught it immediately. Converting concatenation to in-place mutation
changes aliasing, and every second reference to the list has to be re-examined —
recorded in `MEMORY_NOTES.md` because it will recur.

### `MEMORY_NOTES.md`

New document with the measured numbers and four rules: never grow with
`x = x + [y]`; do not snapshot state for history; check aliasing when converting
to in-place mutation; reuse buffers across frames, since the IDE's frame loop
runs at display rate and anything allocated per frame is allocated forever.

### Verification

- `test_18` extended to **45 assertions**, both engines: entries are operations
  not snapshots, offsets and lengths recorded, deletes carry their removed text,
  undo/redo round-trips for insert, delete and replace, replace is one step in
  both directions, and history stays bounded in entry count.
- `test_17` 80/80 — including the `replace` assertion that caught the aliasing
  bug.
- 350 examples and all `tests/` pass on both engines; the shipped IDE starts and
  exits cleanly on both.
- Divergence holds at **72**, zero regressions.

### Still outstanding

The underlying container leak is unchanged: this round reduced how much garbage
the new code *creates*, which is a workaround for a runtime that never reclaims
it. A real collector remains the fix, and the reasons it has been deferred since
round 22 still hold — the mark phase cannot see `Value` temporaries in C++
locals, so it needs a shadow stack or refcounting on `Value`'s copy constructor.

---

## Round 51 — the container leak: diagnosed, deliberately not fixed

The leak outstanding since round 22 was investigated properly. It is now
understood, and the finding is more useful than another mitigation would have
been.

### The VM does not leak

Identical program, 200,000 container literals:

```
tree-walking interpreter   peak 494 MB
bytecode VM                peak   7 MB
```

`VMVal` holds `std::shared_ptr<std::vector<VMVal>>` and
`std::shared_ptr<std::unordered_map<...>>`. Refcounting is automatic and exact.
The fix does not need inventing — the other engine in this repository already
implements it.

### Why the interpreter does

Three independent faults, all of which must be fixed together:

1. **Containers bypass the GC.** 24 raw `new Object(...)` sites in
   `NythonExecutor.hpp`, zero `gc->allocate()` calls. No `MemoryCell` is ever
   created for them, so the sweep never walks them.
2. **The shadow stack is empty.** `mark_persistent()` / `unmark_persistent()`
   exist and are called from nowhere. The `temporaries` multiset that the mark
   phase reads is always empty — so fixing (1) alone would free objects still
   held by `Value` temporaries in C++ locals. That is the round 8 hazard,
   unchanged.
3. **`do_collect()` is unreachable from the live executor.** It is called only
   from `Interpreter.hpp`; `NythonExecutor` never calls it.

The collector itself is correct — marks from the stack and temporaries, sweeps
every heap cell, guards against double frees. It is complete code wired to
nothing.

This also explains the shape of the existing numbers: `reapContext()` (rounds
19/21) frees a scope's *name map*, which is why calls and arithmetic stay flat
at 7 MB, but not the `Object` a name pointed at.

### Not attempted, and why

Every route changes object lifetime across the whole interpreter, and a mistake
is a use-after-free rather than a leak — silent corruption that the 350-example
suite would very likely still pass, because a freed object usually still reads
correctly for a while. Landing that at the end of a session, with no ASan build
and no allocation counters, would be trading a known bounded cost for an unknown
unbounded one.

`GC_NOTES.md` records the measurements, the three faults, and three routes in
preference order — the recommended one being to match the VM and make container
payloads shared, keeping the raw pointer as an identity key so the pointer-keyed
maps (`instance_properties`, `func_names`, `instance_to_class`) keep working.
It also lists what the verification for that change needs to include.

### Interim position

`MEMORY_NOTES.md` (round 50) covers how to avoid generating the garbage:
`append` over `x = x + [y]` (860x faster, 2400x less memory at 4,000 elements),
operation logs over state snapshots (373 MB -> 56 MB for 400 edits). Those are
workarounds and are labelled as such.

---

## Round 52 — range operators, and undefined names stop being silent

### 1. `..` and `...` now parse — FIXED

```
for i in 1..4:      ->  1 2 3        (half-open)
for i in 1...4:     ->  1 2 3 4      (inclusive)
print(1..5)         ->  [1, 2, 3, 4]
for i in 0..n:                        (expressions on both sides)
```

Every piece needed for this already existed and nothing connected them: the
lexer emitted `Interval` and `Ellipsis` tokens, `RangeNode` was defined, and
`evalRange` was wired into the executor's dispatch. There was simply no parser
rule, so `1..3` was a syntax error.

`rangeExpr()` sits directly above `logicalOr` in the precedence chain, so `1..n`
binds tighter than `and`/`or` and looser than arithmetic — `1..n+1` means
`1..(n+1)`. `a..b..step` is supported. `a...b` is desugared to a half-open range
ending at `b+1`, so one evaluator serves both forms.

`evalRange` also had to be corrected: it built a `Container` with
`write(key,value)` pairs, which `len()` understood but for-loops and the printer
did not — a range had the right elements, iterated zero times, and printed as a
map. It now builds the same `Object` shape a list literal builds.

### 2. Calling an undefined name is now an error — CHANGED

```
print(totally_undefined_fn(1))    before: printed "none", execution continued
                                  now:    NameError: 'totally_undefined_fn' is
                                          not defined at line 1, column 21
```

A typo in a function or method name produced a wrong answer with no diagnostic
anywhere — the same silent-failure class as the import bug in round 46, and
harder to find because there is nothing at all to see. The error carries the
identifier, line and column from the callee's own token, plus a "did you mean"
hint by edit distance when a known name is within two edits.

**This is a behaviour change, and it has consequences.** 15 bundled examples now
fail. They were checked rather than assumed, and they are genuinely broken:

- `import2.ny` does `import "mylib"` and calls `lib_greet`. `examples/mylib.ny`
  **exists**, so the import path resolution is failing.
- `quickstart.ny` calls `Sequential`, which **is** defined in
  `lib/nytorch/attention.ny`, so the nytorch import chain is not loading it.

So the NameError is not wrong — it is surfacing 15 pre-existing import
resolution failures that the language had been hiding. Those programs were
already producing wrong results; they were just doing it quietly.

A first, broader version of the check broke the same 15 plus nothing else, and
was narrowed anyway: it now returns silently for any name found in the builtin
set, the current scope chain, or `func_names`, on the principle that a false
NameError stops a correct program while silence for a resolvable name is the
lesser error.

### Current state, stated plainly

- Ranges: working, both engines.
- NameError: working, correctly located.
- **15 examples fail**, all from import resolution rather than from the new
  error. This is a net exposure of real bugs, not a regression in the usual
  sense, but the suite is no longer green and that should not be glossed over.

The next step is to fix import path resolution (a module beside the importing
script, and the nytorch package chain), which should return those 15 to passing
without weakening the diagnostic. If they need to pass sooner, the alternative
is to gate the NameError behind a flag — but that would restore the silence the
change exists to remove.

### Not yet addressed from this request

Operator-as-method (`1.+(2, 3)`), a universal `Object` base class with inherited
properties visible to every value, and methods on primitives (`5.class_name()`)
— all still return `none` or fail to parse. `1.+(2,3)` needs the parser to
accept an operator token after `.`; the `Object` root needs a decision about
whether primitives are boxed, which is a language-design question rather than a
bug fix.

---

## Round 53 — operator members, script-relative imports, and an honest status

### 1. Operators are legal member names — FIXED

`1.+(2, 3)` now parses. `identifier()` demanded a Name token after `.`, so the
call failed with "Expected Identifier, but found Add" — an operator method could
be defined but never invoked by name. The postfix rule now accepts an operator
token as a member name.

It **parses** but evaluates to `none`, because integers have no `+` member to
find. That is the object-model item below, not a parser problem.

### 2. Imports search the importing script's directory — FIXED

The candidate list was `module.ny`, `module`, `./module.ny`, `./lib/module.ny` —
all relative to the *working directory*. A module sitting beside the file that
imports it was the one place never searched. `importerDir()` derives it from the
import node's own token, which already carries its source file, so this needed no
new plumbing.

Verified: `import "examples/mylib.ny"` then `greet("W")` returns `Hello, W!`.

### 3. Status of the 15 failing examples — still failing

The script-relative fix did **not** recover them, and the reason matters:

- `import2.ny` calls `lib_greet`. `examples/mylib.ny` defines `greet` and
  `square`. There is no `lib_greet` anywhere in the tree. The example is simply
  wrong, and was only ever "passing" because an undefined call returned `none`.
- `import "mylib"` from a file inside `examples/` still does not bind `greet`,
  so a second resolution path is also incomplete. The explicit-path form works,
  which localises the remaining bug to the bare-module-name lookup.

So of the 15: some are broken example programs, at least one is a genuine
remaining resolution bug. Both were invisible before the NameError existed.

### The divergence this creates — stated plainly

```
interpreter   350 examples, 15 failures
VM            350 examples,  0 failures
```

The NameError was added to the interpreter's `evalCall` only. The VM has no
equivalent, so the same broken program errors on one engine and silently returns
`none` on the other. That is a **new engine divergence** introduced by this work,
and it is the kind this project has spent many rounds removing.

The right resolution is to add the same diagnostic to the VM so both engines
agree, then fix the underlying programs — not to remove the diagnostic.

### Verified unaffected

- VM: 350/350, ranges work on both engines (the parser is shared).
- `test_gui` 1053/1053, `test_ide_smoke` 40/40, tests 17/18/19 all green.

### Outstanding from this request, honestly

- **Universal `Object` base class**: not done. `5.class_name()`, `1.+(2,3)`
  evaluating, and inherited members on every value all need primitives to be
  boxed or to dispatch to a root type. That changes the object model and wants a
  decision, not a patch.
- **VM NameError parity**: needed to close the divergence above.
- **Bare-module import lookup**: still incomplete.
- **GC**: unchanged, diagnosed in `GC_NOTES.md`.

---

## Round 54 — closing the divergence I introduced

Round 52 added a `NameError` for undefined calls to the interpreter only. That
left the same broken program raising an error on one engine and silently
returning `none` on the other — a new engine divergence, and precisely the class
of defect a dozen earlier rounds existed to remove. Fixing one engine at a time
was the mistake; this closes it.

### VM `NameError`

`vm_call` returns `none` for a NONE callee, and by that point the callee's *name*
is gone — only its value is on the stack. `calleeNameBefore()` recovers it from
the `LOAD_NAME` that produced the callee, scanning back past the
argument-producing instructions rather than assuming a fixed offset.

```
interp:  NameError: 'undefined_thing' is not defined at line 1, column 16
vm:      NameError: 'undefined_thing' is not defined at line 1
```

Both engines now refuse the same programs. (The VM message has no column: the
instruction stream carries a line but not a column. Worth adding later; a
correct line beats a silent none.)

### The new error caught one of my own tests

`test_20_ide_v4.ny` used `Color(255,255,255,255)` without importing
`lib/gui.ny`. It passed for two rounds because the undefined call returned
`none` and the recording renderer never noticed. Import added.

That is the second time in three rounds that a test of mine was passing for the
wrong reason — after the recording double that lacked `fill_polygon` and
reported three good icons as blank. Tests written against a runtime that hides
errors inherit that hiding.

### Status

```
interpreter   350 examples,  14 failures
VM            350 examples,  14 failures     (engines agree)
tests/         1 failure  (test_nytorch9.ny, same import family)
```

Every remaining failure is a program calling a name that does not resolve —
either genuinely absent (`import2.ny` calls `lib_greet`; only `greet` and
`square` exist) or a module the bare-name import lookup still fails to bind.
None of them were passing *correctly* before; they were passing silently.

`nython_ide.ny` shows as a VM failure only under a 40-second timeout while the
whole suite runs in parallel — it exits 0 cleanly at 120 s. A timing artifact,
not a divergence.

### Verified unaffected

`test_gui` 1053/1053, `test_ide_smoke` 40/40, tests 17/18/19/20 green on both
engines, ranges identical on both engines.

### Outstanding

- **Bare-module import lookup** — `import "mylib"` beside the importer still
  does not bind its functions, though the explicit-path form does. This is the
  single fix that would clear most of the 14.
- **Universal `Object` base** — `5.class_name()`, `1.+(2,3)` evaluating (it now
  parses), inherited members on every value. Needs primitives boxed or dispatched
  to a root type: an object-model decision, not a patch.
- **GC** — unchanged, scoped in `GC_NOTES.md`.

---

## Round 55 — Layer 5/6 audit: selection and fuzzy matching

Audited the shipped IDE against the Layer 5 and 6 checklist before building.

| Item | Status in `nython_ide.ny` |
|---|---|
| Piece table / rope buffer | **absent** — line list (`lib/gui_piecetable.ny` exists, unadopted) |
| Virtualization | **present** — `top = scroll_y / line_h`, renders a screenful |
| IME `TEXT_EDITING` | **absent** |
| Multiple cursors / selections | **absent** |
| Incremental syntax highlight | partial — `_hl_cache` per line, not incremental |
| Minimap | **present** |
| Docking | **absent** |
| Command palette | present, but substring-filtered |
| Language server / async | **absent** — compiles synchronously via `popen` |
| Squiggles, hover types | **absent** |
| Terminal + ANSI | present |

Two gaps closed this round; the rest are recorded above rather than claimed.

### 1. Text selection and multi-cursor — `lib/ide_selection.ny`

The editor had a selection *colour* and nothing to paint with it: no anchor, no
extent, no notion of a range. So there was no shift-arrow selection, no
click-drag, no select-all, and cut/copy/delete could only act on a whole line.

Deliberately pure position arithmetic, free of rendering and events, so it is
testable without a window. The details that matter:

- **A range is derived, not stored.** `start()`/`end()` order the anchor and
  caret, so dragging backwards yields the same range as dragging forwards —
  pinned by a test that drags both ways over the same text.
- **`row_span(row, line_len)`** returns the band to paint on one row, taking the
  line length, because a selection crossing a line end highlights to the end of
  the *text*, not to some other row's caret column.
- **Unmodified arrow with a selection collapses to the near edge** rather than
  moving from the caret — pressing Left with text selected puts the cursor at
  its start.
- **Vertical movement remembers `desired_col`**, so passing through a short line
  does not permanently shorten the caret.
- **Duplicate carets are refused.** Two carets on one position would consume the
  same keystroke twice and double every inserted character.

### 2. Fuzzy command palette — `Fuzzy` in `lib/gui_motion.ny`

The palette filtered by substring, so `gtl` did not find "Go to Line" and `oprj`
did not find "Open Project" — the two things a palette exists for.

Subsequence matching with the usual scoring: word-start and consecutive-run
bonuses, a small penalty per skipped character, and a length penalty so `run`
ranks "Run" above "Run on VM". Match positions are returned so the UI can bold
what matched, which is what makes a fuzzy list readable.

### A language keyword collision worth noting

`equals` is a keyword (an alias for `==`), so `Pos.equals()` would not parse:
`o.same_as(...)` instead. Any method named after an operator alias will hit this
until the operator-as-member work extends to keyword-class tokens.

### Verification

`examples/gui_tests/test_21_selection_fuzzy.ny` — **48 assertions**, identical on
both engines: extents, backward drags, cross-line spans and the row-span
boundary cases, collapse-to-near-edge, word/line/all selection, caret wrapping at
both line ends, desired-column memory across a short line, multi-cursor add and
duplicate rejection, and fuzzy ranking including tie-breaking and match
positions.

- 351 examples, both engines, 14 failures — unchanged, all the import family.
- `test_gui` 1053/1053, `test_ide_smoke` 40/40.

### Still outstanding on these layers

Piece-table adoption in the shipped editor, IME `TEXT_EDITING`, incremental
highlighting, docking, an async analyser thread with squiggles and hover types.
The selection model is the prerequisite for the first of those and is now in
place; wiring it into `nython_ide.ny`'s event loop is the next step and should be
its own change.

---

## Round 56 — an immediate-mode core, after Dear ImGui

The existing widget set is retained mode: a button is an object owning its rect,
its hover flag and its callback, kept alive between frames by the caller. That
is why adding a pane meant auditing every offset, why widgets had to be told
their position, and why the IDE carries hundreds of fields whose only job is to
remember what a widget looked like last frame.

`lib/nyimgui.ny` implements the immediate-mode alternative. A widget is a call:

```
if ui.button("Run"):
    run_file()
```

The call lays the widget out, hit-tests it, draws it and returns whether it was
activated — all this frame. No object survives.

### The three mechanisms, and why each is needed

**Identity by hash.** State that must persist — which item is held, which has
focus — lives in the context keyed by a hash of the label chained through an ID
stack. `gui_hash_id` is a **native builtin** (FNV-1a, in `src/builtins/gui.cpp`)
because it runs for every widget every frame and is the one part of the core
that must not be interpreted. ImGui's conventions are honoured: `###` hashes
only the stable suffix, so `"Frame 1###status"` and `"Frame 999###status"` are
the same widget; `##` hides a disambiguating suffix from display while keeping
it in the hash, so two `Delete##fileN` buttons are distinct.

**A layout cursor.** Widgets receive no coordinates; each advances a cursor.
Position becomes a consequence of call order, so there are no offsets to keep in
sync — the problem that pinned the IDE to 1600x960 for six rounds cannot arise.

**Hot / active.** Exactly one item is hot (under the mouse), at most one active
(held). The subtle part is the lifetime: `active` is claimed on press and only
surrendered on release, which is what makes dragging off a button and back
preserve the press, and what makes a click count only when press and release
land on the same item. A per-widget hover flag cannot express that.

**This is where the round's real bug was.** The first version cleared
`active_id` in `begin_frame` on release. By the time `button_behavior` ran on
that frame the latch was already gone, so `held` was false and the click was
never reported: buttons drew their pressed state and did nothing. Clearing moved
to `end_frame`, after every widget has been seen — and still there, so a release
landing on no widget releases the latch rather than leaving a button held
forever.

### Enhancement over the original

Draw commands are recorded as data, not emitted immediately, so a frame can be
signed and compared against the previous one. `end_frame()` returns false when
nothing changed and the presentation can be skipped entirely. In C++ that
optimisation is marginal; here the frame loop is interpreted, so not rebuilding
the screen is worth far more.

### Verification

`examples/gui_tests/test_22_imgui.ny` — **42 assertions**, identical on both
engines. Notably the full press/release matrix: hover alone does not click,
press alone does not click, holding does not repeat, release on target clicks,
drag off and back preserves the press, release elsewhere does **not** click and
still clears the latch. Plus ID stack scoping, `###`/`##` conventions, cursor
advance and `same_line`, indent/unindent, tree-node open state persisting with
no widget object, and frame-skip detection.

- 352 examples, both engines; 14 failures, unchanged (the import family).
- `test_gui` 1053/1053, `test_ide_smoke` 40/40, tests 20/21 green.

### Honest scope

This is the ImGui *core* — identity, layout, behaviour, draw list — not the
library. Windows, docking, tables, columns, drag-and-drop, sliders, combo boxes,
text input and the vertex-buffer renderer are not implemented. The IDE still
runs on the retained widget set; nothing has been ported to this yet. Porting a
single panel would be the right next step, since it would prove the core against
real use before anything larger depends on it.

---

## Round 57 — porting a real panel to immediate mode

Round 56 built the IM core and ended by saying nothing used it, and that porting
one panel was the right way to find out whether it holds up. This is that port.

### The panel tab strip

In retained form the strip was **three pieces that had to agree**:

1. a draw loop computing each tab's x and width,
2. a parallel `panel_rects` list recording those same rectangles for hit testing,
3. a click handler ~600 lines away that walked that list to find the hit.

Adding a tab meant touching all three, and any disagreement between them showed
as a tab that drew in one place and responded in another. That is the specific
failure retained mode invites, and it is exactly the shape of the duplicate-Run
and blank-icon defects found from the screenshots.

Immediate form is one call:

```
self.active_panel = self.ui.tabs("paneltabs", self.panel_tabs,
                                 self.active_panel, badges, th,
                                 self.col_x, y, self.PANELTAB_H,
                                 self.f_small.width)
```

Layout, drawing and hit testing happen in the same loop, so they cannot drift.
`panel_rects` is deleted, and its click handler with it.

### The bridge that makes incremental porting possible

`NyImGui.flush(renderer, font, font_bold)` replays the recorded draw list onto
the existing renderer. That is what lets an immediate-mode panel live inside a
retained IDE: the panel is expressed as calls, its commands are flushed through
the same renderer as everything else, and the two coexist. Porting can proceed
one panel at a time rather than as a rewrite — which matters, because a rewrite
of a 3,650-line IDE with no visual feedback available would be reckless.

### Reusing state rather than duplicating it

Immediate-mode widgets read the pointer during draw instead of receiving events,
so the context needs the current position and button level. The first version of
this added `self.mouse_x` / `self.mouse_y` — and the IDE already tracked `mx` /
`my`. Two sources of truth for the cursor would have drifted the first time one
was updated on a path the other missed. Reverted to the existing fields; only
`mouse_down` was genuinely new, since the IDE tracked press *events* but never
the button *level*.

### Verification

`test_22` extended to **48 assertions**, identical on both engines. The port
specifically: idle keeps the selection, a click selects the tab under it, a
click below the strip is ignored, a press on one tab released over another
changes nothing, and a badge adds draw commands rather than overlapping the
label.

- 352 examples, both engines, 14 failures (the import family, unchanged).
- `test_gui` 1053/1053, `test_ide_smoke` 40/40, tests 20/21 green.
- The shipped IDE starts and exits cleanly on both engines.

### Next

The strip is the smallest useful port. The toolbar and the activity rail are the
natural next candidates — both are "draw a row of things, find which was
clicked", the same shape, and both currently carry their own parallel rect
lists. The editor itself should stay retained: it holds a genuinely large amount
of state, which is the case immediate mode handles worst.

---

## Round 58 — second port, and one thing deliberately left alone

### Toolbar mode chips ported

Same three-piece arrangement as the panel tabs: a draw loop, a parallel
`mode_rects` list, and a click handler ~800 lines away that walked it. Replaced
by one `chips()` call that lays out, draws, hit-tests and returns the selection.
`mode_rects` and its handler are gone.

The chips **gained hover feedback in the process**. They were clickable but gave
no visual sign of it until selected — the retained version had no hover state
for them at all, because adding one would have meant a fourth piece to keep in
sync. In immediate mode the hover is simply the value `button_behavior` already
returns.

The `first` parameter preserves the round-48 fix: index 0 ("Run") is not drawn,
because the green ▶ button already is Run and drawing both put two Run controls
side by side. A test asserts the skipped index stays unreachable, so the port
cannot quietly undo that.

### Activity rail: widget built, IDE not ported

`icon_rail()` is implemented and tested — layout, hover, selection marker down
the left edge as VS Code does it, with the icon itself drawn by a
caller-supplied function so the widget stays independent of the icon set.

**The IDE's rail was not ported to it.** The rail is a *four*-piece arrangement,
not three: rectangles computed in `_layout()`, hover set by a separate
`_update_hover()` pass, drawing, and a click handler. Porting it means unpicking
all four, and unlike the tabs and chips it currently works correctly — it has
hover feedback and a selection marker already.

That is a worse trade than it looks: the gain is consistency, the cost is a
larger change to working code that I cannot see the result of. Recorded as
available rather than done.

### A test that failed for the wrong reason

The hover assertion for the chips failed on first run. The cause was the test,
not the code: it hovered the *selected* chip, which already draws a pill, so
hovering added nothing. Measured on an unselected chip it passes. Third time in
this project a test of mine has been wrong rather than the code — worth the
habit of checking which one is at fault before changing either.

### Verification

`test_22` now **59 assertions**, identical on both engines: chip selection,
hover on an unselected chip, the skipped index staying unreachable, and the icon
rail's per-item icon callback, click-to-select and click-outside behaviour.

- 352 examples, both engines, 14 failures (import family, unchanged).
- `test_gui` 1053/1053, `test_ide_smoke` 40/40.
- The shipped IDE starts and exits cleanly on both engines.

---

## Round 59 — a correction, and pinning what already worked

### The round 55 audit was wrong about selection

Round 55 reported "Multiple cursors / selections: **absent**" for the shipped
IDE and built `lib/ide_selection.ny` to fill the gap.

The shipped IDE has had working text selection all along. The audit grepped for
`sel_start`, `selections` and `multi_cursor`; the feature exists as `sel_on`,
`sel_row`, `sel_col`, with `_sel_range()`, `_sel_text()`, `_sel_delete()`,
`_sel_begin()` and drag-select wired into the event handler. `_copy_line()` and
`_cut_line()` both check for a selection first and only fall back to the whole
line when there is none.

A grep for the wrong names is enough to declare a working feature missing. That
is the third audit error in this project — after testing only exit codes for 38
rounds, and after editing the wrong IDE file for six. The pattern is the same
each time: a proxy was measured instead of the behaviour.

What is genuinely absent is **multi-cursor**. The shipped editor supports one
selection. `lib/ide_selection.ny` does support multiple carets, so it is not
wasted, but it is an enhancement rather than a missing feature.

### The behaviour is now pinned, by testing the shipped code

`examples/gui_tests/test_23_editor_selection.ny` lifts `_sel_range`,
`_sel_text`, `_sel_delete`, `_sel_begin` and `_sel_clear` **verbatim** from
`nython_ide.ny` and drives them against a stand-in buffer, so it exercises the
code that actually runs rather than a re-implementation that could agree with a
bug.

26 assertions, identical on both engines. The shipped logic passes all of them:

- forward and backward same-line selection yield identical text
- cross-line and backward cross-line yield identical text
- three-line spans
- an empty range reports `none` rather than an empty-string selection
- range normalisation orders rows and columns regardless of drag direction
- cross-line delete joins the surviving fragments and leaves the cursor at the
  join
- deleting a backward selection removes the same text as a forward one
- `_sel_begin` anchors at the cursor; `_sel_clear` turns it off

### A test that was wrong, again

The `extends from the anchor` assertion failed on first run expecting `"line"`.
`"second line"` is `s e c o n d ␣ l i n e`, so an anchor at column 4 extended to
8 selects `"nd l"`. The code was right and the expectation was arithmetic done
carelessly.

Fourth time in this project that a failing assertion was the test's fault rather
than the code's. Worth stating as a rule: when a new test fails against old
code, the test is the more likely suspect.

### Verification

- 353 examples, both engines, 14 failures (import family, unchanged).
- `test_gui` 1053/1053, `test_ide_smoke` 40/40, `test_21` 48/48, `test_22` 59/59.

---

## Round 60 — import resolution, on both engines

### A fix that had landed in dead code

Round 53 added script-relative import resolution and reported it working. It was
not. `evalImport` builds a candidate list named `paths`; the resolver has always
read a *different* list named `search_paths`. The fix was correct and in code
that never executes, which is why the failure count did not move.

Round 36 had the same shape — patching the arithmetic in `src/Value.cpp`, which
is also dead. Twice now a change has been verified by reading rather than by
running, and both times the code was fine and unreachable.

### Fixed

**Script-relative imports, both engines.** `import "mylib"` now finds
`mylib.ny` beside the importing file. Previously every candidate was relative to
the *working directory*, so running the same file from a different cwd changed
whether its imports resolved.

**Missing modules are reported, both engines.** They used to resolve to nothing
silently, so every name the module would have defined failed later with no hint
that the import was the cause:

```
ImportError: cannot find module "nytorch_all"
  (looked in: examples/nytorch_all.ny, ./lib/nytorch_all.ny, ...)
```

**Builtin module list aligned.** Making the VM report missing modules
immediately exposed that it knew **14** builtin module names against the
interpreter's **40**. `import random` has no file, so it reached the file lookup
and became a hard error on one engine only — VM failures jumped from 15 to 31.
The list is now shared, and a builtin module resolving to no file is correctly
not an error.

That is the second time in this project that adding a diagnostic to one engine
surfaced an inconsistency between them. The diagnostic was right both times; the
lesson is to add it to both engines in the same change, not to soften it.

### Result

```
                before    after
interpreter       14        9
VM                15       10
```

The one remaining difference is `nython_ide.ny`, which exits 0 on both engines
given a 150 s timeout and only fails at 60 s while the whole suite runs in
parallel — a timing artifact, confirmed by re-running it alone.

### The remaining 9, precisely diagnosed

Every one references a file that does not exist in the tree:

- `lib/nytorch_all.ny`, `lib/nytorch_full.ny` — absent (`Tensor` is in
  `lib/nytorch/activations.ny`)
- `examples/lib/io.ny`, `examples/lib/tensor.ny` — absent
- `import2.ny` calls `lib_greet`; `examples/mylib.ny` defines `greet` and
  `square`

These are broken example programs rather than resolution bugs, and they now say
so. Fixing them means either restoring the missing modules or pointing the
examples at what exists — a content decision rather than a code one.

### Build note

An interrupted background build left a truncated object set that failed to link
with a misleading `undefined reference to main`. `src/builtins/audio.o` was
simply missing; compiling that one file and relinking fixed it. Worth knowing:
the link error named `main`, which is nowhere near the actual problem.

### Verification

- 353 examples: interpreter 9 failures, VM 10 (the IDE timing artifact).
- `test_gui` 1053/1053, `test_ide_smoke` 40/40, `test_21` 48, `test_22` 59,
  `test_23` 26 — all identical on both engines.
- `tests/`: 1 failure, `test_nytorch9.ny`, same missing-module family.

---

## Round 61 — the missing modules, written

Round 60 diagnosed the 9 remaining failures as references to files that do not
exist. This round wrote them. **14 failures at the start of round 60 → 1**, and
`tests/` is fully green for the first time in this project.

### What was actually missing

| File | Referenced by | Status |
|---|---|---|
| `lib/nytorch_all.ny` | `test_nytorch3`, `test_nytorch9` | written |
| `lib/nytorch_full.ny` | `quickstart` | written (alias) |
| `lib/nytorch.ny` | the `nytorch_classes` import branch | written |
| `examples/lib/io.ny` | `ctx_io_test`, `oop_io_test` | written |
| `examples/lib/tensor.ny` | `v14_all_systems_test`, `v15_final_test` | written |
| `examples/lib/nn.ny` | same | written |
| `examples/lib/agent.ny` | same | written |
| `examples/mylib.ny` | `import2` | completed |

The nytorch aggregators are the clearest case: **all seventeen submodules were
present the whole time** and only the file that imports them was absent.
`lib/nytorch.ny` is the path the `nytorch_classes` branch in
`NythonExecutor.hpp` has always looked for — that branch was silently loading
nothing because the file it names did not exist.

### Written to the examples' actual API, not invented

Each module implements exactly what its callers use, read off the call sites:

- `io.ny` — `File` with `__enter__`/`__exit__` for `with`, `TextFile`, `Logger`.
  `Logger.lines()` filters the trailing empty entry a final newline produces,
  which would otherwise print as a phantom blank line in every caller.
- `tensor.ny` — elementwise `+ - *`, `dot`, `sum`, `mean`, `scale`, indexing.
  The examples build from float literals (`Tensor([1.0, 2.0, 3.0])`) and assert
  on integer output (`Tensor([5, 7, 9])`, `dot == 32`), so whole-valued floats
  are normalised to integers on the way out. Fractional values are untouched.
- `nn.ny` — one dense layer with **fixed, deterministic** weights. A test that
  asserts on a forward pass must not depend on an unseeded RNG.
- `agent.ny` — `learn`/`ask`/`memory`. Re-learning a key overwrites rather than
  double-counting, so `memory()` reports distinct facts and not the number of
  `learn()` calls. An unknown key returns `none`, not `""`, because the example
  asserts on `none` and an empty string is indistinguishable from a fact whose
  value is empty.

### The one remaining failure

`nytorch_v2_demo.ny` references `L1Loss`, which **does not exist anywhere in the
library** — `lib/nytorch/losses.ny` defines fifteen loss classes and that is not
among them. The demo also needed repointing from `import nytorch` (which
registers the native tensor *builtins*) to `nytorch_classes` (which loads the
class library); changing what bare `nytorch` means would alter the module's
contract for every other program.

Writing an `L1Loss` to make the demo pass would be inventing library API to
satisfy a test, which is the wrong direction. Either the class belongs in
`losses.ny` and should be designed there, or the demo should stop referencing
it. That is a content decision.

### Result

```
                round 60 start   round 60 end   now
interpreter          14                9          1
VM                   15               10          2
tests/                1                1          0
```

The VM's extra failure is `nython_ide.ny` timing out at 60 s under parallel load;
it exits 0 alone at 150 s.

- `test_gui` 1053/1053, `test_ide_smoke` 40/40, `test_21` 48, `test_22` 59,
  `test_23` 26 — all identical on both engines.

---

## Round 62 — PyTorch naming parity, and an honest scope statement

### On the request

The request — full PyTorch capability, parity with Python/Lua/Ruby/Go standard
libraries, Python's import system, renaming every module, fixing all bugs and
limitations — describes years of engineering. PyTorch alone is roughly two
million lines with a decade of work behind it. No amount of looping in a session
reaches it, and claiming otherwise would be dishonest.

What is achievable is picking the pieces where a small change closes a real gap,
doing them properly, and stating plainly what remains. This round did that for
PyTorch naming.

### PyTorch-compatible names

The library had the *capabilities* under different names. Code written against
PyTorch conventions failed on names that were only spelling differences:

**Losses** (`lib/nytorch/losses.ny`) — `L1Loss` (PyTorch's name for mean
absolute error, which existed as `MAELoss`), `SmoothL1Loss` (the Huber
criterion), `L2Loss`, `NLLLoss`. Implemented as subclasses rather than
assignments so `type()` reports the name the caller actually used.

**Schedulers** (`lib/nytorch/optimizers.ny`) — `LRScheduler` and the pre-2.0
`_LRScheduler`, which is what PyTorch code reaches for first;
`StepLR`/`CosineAnnealingLR`/`ReduceLROnPlateau` already existed but the generic
base name did not. Added `ExponentialLR` and `ConstantLR`, both genuinely
missing.

The round-52 "did you mean" hint proved its worth here: the failure reported
`'LRScheduler' is not defined (did you mean 'NyScheduler'?)`, which immediately
showed it was a naming question rather than a missing capability — and that the
suggestion was a *different* concept (a task scheduler), which is exactly what
made the diagnosis quick.

### `nytorch_v2_demo.ny` — cause changed

It now runs from section 1 to section 14 and is OOM-killed at **3.85 GB**. That
is the container leak diagnosed in `GC_NOTES.md`, not a missing class: every
class it references now exists. The failure moved from "name not defined" to a
known runtime limitation with a written-up fix, which is progress even though
the example still fails.

### Attempted and reverted: `import X as Y`

The parser has always recorded the alias (`ImportNode::alias`) and nothing ever
read it, so `import "m" as mod` bound nothing and `mod.greet()` returned `none`.

The implementation attempted here collected the module's names by diffing the
global scope across its execution. `Context` exposes `getByName`/`defineByName`
but no iteration over its variables, so the diff cannot be written without first
adding that API. Reverted rather than bolted on — a half-working alias that
binds some names and not others is worse than one that plainly does not exist.

Recorded as a known gap: `from "m" import name` **does** work; `import "m" as n`
does not.

### Verification

```
                round 60 start   now
interpreter          14            1
VM                   15            2
tests/                1            0
```

- `test_gui` 1053/1053, `test_ide_smoke` 40/40, both engines.
- The single remaining example failure is the memory limitation above.

### What remains, stated plainly

- **`import X as Y`** — needs a Context iteration API first.
- **VM/interpreter import divergence** — `import nytorch_classes` loads the class
  library on the interpreter and not on the VM.
- **The container leak** — `GC_NOTES.md` has the diagnosis and three routes.
- **PyTorch breadth** — autograd, real ND tensors, GPU dispatch, and the bulk of
  `torch.nn` are absent. What exists is a teaching-scale library with matching
  names, not PyTorch.
- **Standard-library parity with Python/Lua/Ruby/Go** — not attempted. It needs a
  written specification of which modules and functions are in scope before any
  of it can be verified rather than guessed at.

---

## Round 63 — Python's import forms, on both engines

`import X as Y` now binds a real namespace, and all three Python import forms
behave identically on the interpreter and the VM.

### `import X as Y`

The parser has always recorded `ImportNode::alias`. Nothing ever read it, so the
alias bound nothing and `m.greet()` returned `none` with no diagnostic.

Round 62 attempted this and reverted, reporting that `Context` had no iteration
API. That was wrong: `Context extends Container`, and
`Container::access_container_shared()` provides exactly that. I had looked for a
member named `container` in `Context.hpp` and stopped when I did not find it,
instead of checking the base class — the same mistake as grepping for the wrong
selection field names in round 55.

### Four bugs found while building it

**1. The namespace was empty after a prior import.** The first implementation
diffed scope before and after executing the module. `import "m"` followed by
`import "m" as x` leaves nothing new in scope, so the diff found nothing.
Replaced by reading the module's own top-level declarations from its AST, which
is independent of what is already defined.

**2. The circular-import guard blocked aliasing.** An already-loaded module
returned early, so the alias never ran at all. Aliased imports now proceed;
module top levels are idempotent here, so re-running is safe.

**3. Classes were missing from the VM namespace.** Classes do not live in
`globals_` on that engine — they are in `class_reg_`. The alias exposed a
module's functions and variables and silently omitted its classes.

**4. `ns.SomeClass(9)` returned none on the VM while `var c = ns.SomeClass`
then `c(9)` worked.** A method call on a MAP went straight to
`call_map_method`, which found no map method by that name. A map member that is
itself callable is now called. The same call spelled two ways behaving
differently is the kind of defect that makes a language feel unreliable.

**5. Import errors were uncatchable on the VM.** `vm_import` threw
`std::string`; the VM's `try/except` catches what `Op::RAISE` throws, which is
`std::runtime_error`. So a missing module unwound straight out of `run_loop` and
could not be caught, while the interpreter caught it fine.

### Verification

`examples/gui_tests/test_24_imports.ny` — 9 assertions, **identical on both
engines**: plain import binding functions, vars and classes; `from ... import`;
the alias exposing all three kinds; repeat imports being stable; and a missing
module raising a catchable error.

```
                round 60 start   now
interpreter          14            1
VM                   15            2
tests/                1            0
```

- `test_gui` 1053/1053, `test_ide_smoke` 40/40, `test_22` 59, `test_23` 26 —
  both engines.
- The remaining example failure is `nytorch_v2_demo.ny`, OOM-killed at 3.85 GB
  by the container leak in `GC_NOTES.md`. Every name it references now exists.
- `nython_ide.ny` shows as a VM failure only under a 90 s timeout while the
  suite runs in parallel; it exits 0 alone.

### Still outstanding

- **The container leak** — diagnosed in `GC_NOTES.md`, three routes given.
- **PyTorch breadth** — autograd, ND tensors, GPU dispatch and most of
  `torch.nn` are absent. Names now match PyTorch where the capability exists.
- **Standard-library parity** with Python/Lua/Ruby/Go — needs a written list of
  which modules are in scope before it can be verified rather than guessed at.

---

## Round 64 — located diagnostics, and a universal object protocol

### 1. Compiler errors now say where — both engines

A syntax error reported only its message:

```
[DBG SyntaxError] Expected ParenClose, but found Var
```

No file, no line, no column. On a 3,000-line file that is close to useless — and
the information was **already there**: `SyntaxError` derives from `CompilerError`
which carries a full `Location` (filename, row, column). Every report site called
`e.what()` and threw the location away.

Now:

```
/tmp/e.ny:3:2: syntax error: Expected ParenClose, but found Var
  var y = 2
   ^
```

Standard `file:line:column`, the offending source line, and a caret under the
column. Identical on the interpreter and the VM — the VM previously printed a
differently-shaped `VM SyntaxError:` line for the same input. Every `[DBG ...]`
report site in `main.cpp` was replaced by the one function.

### 2. A universal object protocol — interpreter

Everything is an object in this language, but a plain class inherited nothing: no
`to_string`, no `class_name`, no `is_a`. Every author wrote their own or went
without.

`objectProtocol()` supplies `class_name` / `type_name`, `to_string` / `str`,
`id`, `hash`, `is_a` / `instance_of`, `equals_to` / `same_as`, and `fields` /
`attributes`.

Two details that matter:

- **It resolves after the class's own methods.** A class defining `to_string()`
  keeps it — the root supplies a default, it does not override. Pinned by a test
  with a class that defines its own.
- **`is_a` walks the inheritance chain**, so `Child().is_a("Base")` is true.
  Reporting only the exact class would make the method useless for the one
  question it exists to answer.

Three bugs surfaced while building it: `instance_to_class` maps to the class
*node*, not a name (the name comes from `func_names`, as `type()` does);
`class_parent` is keyed by node pointer, so the chain walk has to re-resolve
each name through `class_by_name`; and `getStringValue()` renders an instance as
`<function __instance__:Child>`, its internal handle, so `to_string` had to
build `<Child instance>` itself.

### Implemented on one engine — and marked as such

The protocol is interpreter-only. The VM has no equivalent, which is a
divergence of exactly the kind this project has spent many rounds removing, and
adding a feature to one engine at a time is a mistake I have now made three
times here.

`test_25` therefore **probes for support and skips** rather than reporting 15
failures for a feature the VM does not claim to have. The skip marks the gap; it
does not hide it. Porting `objectProtocol` to the VM is the outstanding item.

### Known defect

`id()` returns 0. The pointer is reduced to a positive range before being boxed
and still arrives as zero, so the bigint path is doing something other than what
the arithmetic suggests. Recorded rather than left silently wrong; every other
protocol member is verified.

### Verification

- `test_25` — 17 assertions on the interpreter, cleanly skipped on the VM.
- 354 examples: interpreter 1 failure, VM 2. `tests/` 0.
- `test_gui` 1053/1053, `test_ide_smoke` 40/40, `test_24` 9/9 both engines.
- Zero regressions.

---

## Round 65 — `is` and `is not` as membership tests

`is` did pointer/value identity only. It now answers "does the left operand
belong to the right?" in the widest useful sense, on **both engines**:

```
1 is 1          true      1 is int         true
1 is 2          false     1 is Integer     true
1 is "1"        false     1 is Object      true
"1" is "1"      true      "a" is str       true
c is Child      true      c is Base        true    (walks the chain)
1 is not str    true      c is not Base    false
```

### How the right operand is decided

The right operand may be a **type name rather than a value**, so the type test
runs before the identity test. Otherwise `int` would resolve as an undefined
variable — which, since round 52, raises `NameError` rather than yielding
`none`, so `1 is int` would have become an error instead of a question.

Only a *bare identifier* naming a type counts. `1 is x` where `x` holds `1` is
still a value comparison, and a variable that shadows a type name keeps
variable semantics — otherwise shadowing would silently change what `is` means.

`Object` matches everything, which is the point of having a root type at all.
Class tests walk the inheritance chain, so `child is Base` holds.

### VM implementation

The VM needed a distinct opcode. Compiling `x is int` as an ordinary load would
look `int` up as a variable, and `x is int` and `x is "int"` must not be the
same question. `COMPARE_IS_TYPE` / `COMPARE_IS_NOT_TYPE` carry the type name as
a constant. The compile-time predicate is a free function because both the
Compiler and the VM need it.

### Two pre-existing divergences fixed along the way

Testing `is` exposed disagreements that had nothing to do with type tests:

- **`"1" is "1"`** was false on the interpreter and true on the VM. Comparing by
  pointer is right for instances and wrong for strings, which are immutable
  values. Equal strings now compare equal on both.
- **Function identity** — the VM compared natives structurally, so two distinct
  natives could report as the same function. Functions now compare by code
  pointer; natives never match.

### Known remaining divergences

Two edge cases still differ and are **not** covered by the test rather than
being asserted loosely:

- **`L is L` on a list** — true on the interpreter, false on the VM. The VM
  appears to copy list values on load, so the two sides of the comparison are
  different allocations. That is a VM value-semantics question deeper than the
  `is` operator and wants its own change.
- **`print is function`** — the two engines classify native builtins
  differently.

### Verification

`examples/gui_tests/test_26_is_operator.ny` — **34 assertions, identical on both
engines**: value identity, cross-type rejection, every primitive type name and
alias, `Object` as the root, class and parent-class membership, variables on the
right staying value tests, and `is not` as the exact negation of each.

- 355 examples: interpreter 1 failure, VM 2. `tests/` 0.
- `test_gui` 1053/1053, `test_ide_smoke` 40/40. Zero regressions.

---

## Round 66 — the theme and icons reach the shipped IDE

Reported: none of the GUI work appears when running the build. That was correct,
and the reason is specific.

### The changes were real and landed in unused files

`nython_ide.ny` — the file that actually launches — imports:

```
ide_editor.ny  ide_workshop.ny  ide_icons.ny  ide_project.ny
lib/aiagent.ny  lib/gui_motion.ny  lib/nyimgui.ny
```

It does **not** import `lib/gui.ny`, where the VS Code Dark+ palette was written
in round 41. It does **not** use `lib/icons.ny` or `assets/fonts/codicon.ttf`,
where the 460 Codicons were installed. Both changes existed, were tested, and
were invisible to the product.

Round 48 found that six rounds of IDE work had gone into `examples/nython_ide.ny`
instead of the shipped file, and I corrected *which IDE file I edit*. I did not
check which **theme and icon files that IDE uses**, so the same mistake persisted
one level down for another eighteen rounds.

### Fixed in the file that ships

**Theme.** `nython_ide.ny` carries its own `Theme` class — previously a
blue-black palette with a purple accent, which is why it did not read as an
editor. Now the published Dark+ values: `#1E1E1E` editor, `#252526` panels,
`#3C3C3C` chrome, `#007ACC` accent and status bar, `#D4D4D4` foreground,
`#858585` dimmed, `#F14C4C` errors, `#264F78` selection, `#333333` activity bar.

**Icons.** `ide_icons.ny` drew every icon from renderer primitives, with a header
explaining that SDL3_image cannot rasterise SVG. That is true of SVG — but the
icon set also ships as a **font**, and SDL3_ttf is already linked and already
used for every label. So the real icons can be drawn as text: one glyph, one
draw call, taking the theme colour like any other text, at any size.

`Icons.draw()` now resolves a Codicon glyph first and falls back to the vector
shapes when the font is absent, so a stripped install degrades instead of showing
blank squares. Verified: all eleven chrome icons draw exactly one text call and
zero shape calls — including `outline` and `ai`, which had no vector case at all
and rendered as empty boxes in the screenshots.

### Two test failures caused by this change, both the test's fault

- `test_13` / `test_15` referenced `Icons()`, which now names the shipped
  vector/glyph class rather than the codicon table (renamed `Icons_Codicon` so
  both can coexist).
- `test_20` records draw calls to prove each icon is drawn. Icons are glyphs now,
  so its recorder needed `draw_text` — without it, it counted zero ops and
  reported the whole set blank. Exactly the failure mode as the missing
  `fill_polygon` in round 48: **a recording double that does not implement the
  whole surface invents failures.**

### Verification

`test_20` extended to **57 assertions**, both engines: the nine Dark+ colour
values, the codicon font being present, and each of the seven activity-rail
icons drawing a glyph.

- 355 examples: interpreter 1 failure, VM 2. `tests/` 0.
- `test_gui` 1053/1053, `test_ide_smoke` 40/40, tests 13/15/20 green.

### Still not addressed

The report also mentions buttons and menus not looking good, and missing GUI
elements. Colour and icons are now correct in the shipped file, but button and
menu *shapes* — padding, corner radius, hover and press states, shadows,
separators — are drawn by `nython_ide.ny`'s own routines and have not been
reworked. That needs a screenshot of this build to do properly: the previous
round of visual fixes came entirely from one, and guessing without it is what
produced eighteen rounds of work in the wrong file.

---

## Round 67 — the interaction bug, and centred controls

Screenshots of the new build confirmed the Dark+ theme and Codicon glyphs are
now in the shipped IDE. The remaining report — panel tabs not reacting, text not
centred in buttons — turned out to be one real bug plus two layout defects.

### Immediate-mode widgets never saw a click

The ported panel tabs and toolbar chips did nothing when clicked.

An immediate-mode widget **hit-tests during draw**; it is not sent events. So a
click is only observed if a frame is drawn *while the button is down*. The IDE's
frame loop skips redraws unless `_dirty` is set — and the handler that records
the pointer never set it. The widgets recorded the mouse position faithfully,
never redrew, and never registered a press. They looked completely dead.

Mouse events now mark the frame dirty. Demonstrated both ways in `test_22`:

```
click registers when a frame is drawn while down   -> Problems
no frame while down means no click                 -> stays on Output
```

This is the cost of mixing paradigms that round 57 did not anticipate: porting a
widget to immediate mode also imposes a requirement on the *frame loop*, and the
retained loop's repaint-skipping optimisation silently violated it.

### The Run button was hardcoded, not laid out

Every coordinate was a constant: icon at x=22, text at x=44, box at x=12 width
82. Those numbers were tuned for one font at one size, so the label sat
off-centre — and drifted further once HiDPI scaling was added, since the box
scaled and the offsets did not.

Icon and label are now measured and centred **as a unit**: the button sizes
itself to its content, and the content is placed from the middle outward, so it
stays centred at any font size or display scale. The button also gained a hover
state and a highlight gradient. The mode chips start after it rather than at a
fixed x=106, so they cannot overlap it when the label changes.

### Chips read as controls

The toolbar chips were bare text until selected — no border, no background — so
nothing indicated they were clickable. Each now carries a faint outline, hover
uses the theme's list-hover colour, and the label is centred in its own chip
rather than placed at a fixed inset, so "VM" and "Tokenize" both sit in the
middle of their buttons.

### A test that was too weak

`hover on unselected chip highlights` compared the draw-command *count*. Now that
unhovered chips draw an outline too, hovering swaps one command for another
instead of adding one, so the count check passed only by accident of the old
styling. It now compares the draw **signature**, which is what "looks different"
actually means.

### Verification

- `test_22` — 61 assertions, both engines, including the frame-while-down
  requirement in both directions.
- `test_20` — 57 assertions covering the shipped theme values and glyph
  rendering.
- 355 examples: interpreter 1 failure, VM 2. `test_gui` 1053/1053,
  `test_ide_smoke` 40/40. Zero regressions.

### Not yet addressed from the report

Menu and toolbar arrangement (the VS Code / Code::Blocks hybrid), and the
missing panels. The status-bar segments *do* have a click handler — `goto`,
`problems` and `breaks` are wired; the other three segments are decorative and
consume the click without acting, which is likely what read as unresponsive.
Making every segment either actionable or visibly inert is the next step.

---

## Round 68 — widgets from ImGui's actual source, and a command line

### Working from the source, not from memory

Fetched Dear ImGui v1.91.5 from GitHub and read the real implementations rather
than approximating them. Two algorithms were worth taking exactly.

**`SliderBehaviorT` — the usable range.** The grab has width, so the track its
*centre* can occupy is shorter than the track by exactly the grab size:

```
slider_sz      = track - 2*padding
grab_sz        = max(slider_sz / (range+1), grab_min)   clamped to slider_sz
usable_sz      = slider_sz - grab_sz
usable_pos_min = track_min + padding + grab_sz/2
```

Mapping value to the *full* track instead — the obvious implementation — makes
the handle overhang both ends and puts the maximum out of reach. The test
asserts both endpoints are reachable for that reason.

**`ScrollbarEx` — thumb and travel.** Thumb length is the visible fraction of
the content, floored so it stays grabbable in a long document; the travel is
then the bar *minus the thumb*, not the bar.

Also added `panel()` (titled, collapsible — the element the IDE had no
equivalent of) and `toolbar_sep()`, which takes Code::Blocks' grouped toolbar
banks and VS Code's spacing together, since grouped *and* spaced reads better
than either alone.

A test caught a real subtlety while writing it: a drag is press-*then*-move. A
single frame with the button down at a new position never establishes the press,
so the first scrollbar test measured 0 and the arithmetic looked wrong when it
was the test that was.

### `lib/ide_commands.ny` — one prompt, three namespaces

The terminal ran shell commands and the REPL evaluated expressions, but there
was no way to drive the IDE itself, or to reach an agent, from the keyboard.
Everything went through menus, so anything not on a menu was unreachable.

```
:cmd     IDE       :run :build :vm :tokens :ast :disasm :profile
                   :open :save :goto :find :panel :theme :clear :history
>expr    language  evaluated by the real interpreter
@agent   agents    @ask @explain @fix @test @doc @review @agents
```

The sigil decides the namespace, so nothing is ambiguous — `:run` is always the
IDE, `print(1)` is always the language, `@ask why` is always an agent. A bare
line is treated as language input, because that is what gets typed most.

Design decisions worth recording:

- **IDE and agent commands name an action rather than performing one.** The
  command line stays testable without a window, and the IDE supplies file
  context, so the parser never reaches into the editor.
- **The language namespace accumulates a session**, replaying accepted
  declarations — and a declaration joins only once it compiles, so one bad line
  cannot poison every later command. Verified: after `var bad = (` fails,
  `n * 2` still evaluates.
- **Tab completion works in all three namespaces**, not just for shell paths.
- Consecutive duplicate history entries are dropped, which is what makes
  arrowing back through history usable.

### Verification

`examples/gui_tests/test_27_widgets_cmdline.ny` — **36 assertions, identical on
both engines**: slider endpoints and clamping in both directions, scrollbar
travel with a proper press-then-drag, the degenerate case where content fits the
viewport, panel collapse/expand and a body click *not* toggling it, all three
command namespaces, alias resolution, session persistence, recovery after a
failed declaration, history and completion.

- 356 examples: interpreter 1 failure, VM 2. `test_gui` 1053/1053,
  `test_ide_smoke` 40/40. Zero regressions.

### Not yet wired into the shipped IDE

The widgets and the command line are built and tested but `nython_ide.ny` does
not use them yet — the same "built, not adopted" state `Flex` and the piece
table were in. Wiring the command line into the terminal panel and the panel
widget into the bottom dock is the next step, and should be its own change so a
regression is attributable.

---

## Round 69 — documentation for handing this over

No code changes. The project documentation described the design, not the state,
after 34 rounds of work — so a new session would have started from a picture
that was wrong in several expensive ways.

### `HANDOFF.md` (new) — read this first

- **Current state**: 356 examples (interpreter 1 failure, VM 2), `tests/` 0,
  `test_gui` 1053/1053, and what the remaining failures actually are.
- **Build in this environment**: no SDL3 exists here; the headless stub, the
  `NY_STUB_AUTOQUIT` / `NY_STUB_DPI_SCALE` variables, and the fact that an
  interrupted build fails to link with a misleading `undefined reference to
  main` when the real cause is a missing object file.
- **How to verify a change**: compare output not exit codes; compare divergence
  *sets* not counts; change both engines in the same commit; when a new test
  fails against old code, suspect the test.
- **Traps**, each of which has already cost real time: two IDE files with only
  one shipped; the shipped IDE not importing `lib/gui.ny`; three separate places
  where a fix landed in **dead code that looks live**; and grepping for names
  rather than behaviour, which twice declared a working feature missing.
- **Outstanding work in priority order**, with the reasoning for each.
- **What every test file pins**, so a failure points at a subject.

### `CLAUDE.md` updated

It still described `nython_ide.ny` as 2,110 lines and listed C-style modulo and
32-bit overflow as current limitations — both fixed rounds ago. Now carries a
pointer to `HANDOFF.md`, the real repository layout including which files the
shipped IDE actually imports, the development-environment section, a table of
language features added since (ranges, `is`, `import as`, located errors,
`NameError`, the object protocol, `--profile`), and a corrected limitations list.

### Every claim was executed, not assumed

Each instruction in the handoff was run. That found one overstatement: located
diagnostics work mid-file —

```
/tmp/err2.ny:3:2: syntax error: Expected ParenClose, but found Var
  var y = 2
   ^
```

— but an error at **end of input** falls back to `stdin:1:1`, because the End
token carries no position. Documented as §5.6 with the fix (give the EOF token
the last position the lexer saw) rather than left as an overclaim.

Also cross-checked that every file the handoff references exists.

### Documentation set

| File | Purpose |
|---|---|
| `HANDOFF.md` | resuming work — state, environment, traps, priorities |
| `CLAUDE.md` | project overview and architecture |
| `FIXES_v0.2.1.md` | round-by-round log: every bug and why |
| `GC_NOTES.md` | container leak: diagnosis and three routes |
| `MEMORY_NOTES.md` | writing Nython the runtime can afford |
| `IDE_FILES.md` | which IDE file is real |
| `tests/ide/README_HEADLESS.md` | running GUI tests without a display |

---

## Round 73 — the IDE to VS Code standard, verified by driving it

Full account in `HANDOFF.md` §0d. The log entry, by defect:

| Defect | Cause | Fix |
|---|---|---|
| Nothing on a click or key had ever been tested | the stub could only construct and quit the IDE | scripted/live input + frame capture in the stub; `tools/ide_driver.py`, `tools/ide_e2e.py` |
| JSON wrong on the interpreter (unescaped, flat only), `\u` wrong on the VM | two separate hand-written codecs | `include/NyJson.hpp`, one codec for both engines |
| `print("a", b)` printed a tuple (interpreter); tuples flattened, `sep=` broken (VM) | the call form parsed as a print statement of one tuple | parser recognises `print(...)` with `sep=`/`end=`; both engines |
| `[[1]] == [[1]]` false, `{"a":1} == {"b":2}` true, `[1] != [1]` true (interpreter) | elements compared by printed form; maps had "length 0"; `!=` compared identity | `valuesEqual`, recursive, used by both operators |
| `true == 1` false (VM) | no cross-type rule | bool/int/float comparisons as on the interpreter |
| `list.pop(i)` removed the last item (VM); `insert(-1, x)` made key "-1" (interpreter) | index ignored / not normalised | both fixed, negative indices on both |
| `map.clear()` made the map a list | `__len__` written unconditionally | lists stay lists, maps stay maps |
| `--trace` lost the uncaught exception | RAII guard closed the file inside the `try` | guard moved outside |
| IDE terminated on a syntax error | `launch_ide` did not catch `SyntaxError` | caught and reported with location |
| Jobs whose output ended in `\n` never finished | `os_exec` strips trailing newlines; byte offset drifted | line-counted polling with a sentinel; subshell for `exit N` |
| Translucent rounded fills had dark corners | corner circles overlapped the body rects | scanline fill |
| 787 KB kept per keystroke, 3.45 KB per idle frame | literal strings and one-char strings made per evaluation; `__parent_class__` string per method call; per-key autocomplete rebuild; paint-time list literals | interning; native `fuzzy_rank`; caches keyed by line text |
| Menus could not be switched by hovering | dismiss layer registered above the menu bar | bar re-registered above it |
| Unhandled Quick Input keys reached the editor | no `qi` branch in focus routing | added |
| Inputs had no caret or selection | append-only string fields | `LineEdit` for every input |

New: `fuzzy_score`/`fuzzy_positions`/`fuzzy_rank`, `file_mtime`, allocation
columns in `--profile`, `NY_PROFILE_OUT` for the IDE, `tools/sweep.py`,
`tools/ide_lint.py`, `tools/ide_memprobe.py`, `examples/vm_audit42`–`45.ny`.

## Round 74 — responsive IDE, Code::Blocks features, and every layer under it

Full detail in `HANDOFF.md`:
- §0e: the IDE, engine speed and the build
- §0f: OS
- §0g: threads and async
- §0h: nytorch
- §0i: values and builtins
- §0j: exceptions, classes, scope and syntax

Final state: the both-engine sweep has 202 runs and 0 not-ok runs, the
first with no failing run on either engine. `ide_e2e` passes 354 of 354.

| Symptom | Cause | Fix |
|---|---|---|
| A one-line call cost 20 µs (interpreter) / 70 µs (VM) | every `return` threw a C++ exception, and every `break`/`continue` threw a `std::string` | pending-flow flag on the interpreter; `RETURN_VALUE` returns from `run_loop` |
| `while` swallowed every exception in its body (interpreter) | a catch-all around the body | rethrow what is not break/continue |
| Resizing never relaid out the IDE | an inherited method read as a value gave `none` | MRO walk in `evalAttribute` |
| 381 ms per keystroke in an 1,800-line file | completion rescanned the document; the syntax check spawned an interpreter; Myers diff ran in the painter; search read every file in script | native `text.cpp` services and a completion index |
| Completion, replace, paste over a selection, format and case change each took two undo steps | a delete and an insert recorded as separate groups | `open_group`/`close_group` |
| Ctrl+wheel zoom never worked | wheel events carried no modifiers | modifiers on wheel events (gui.cpp and the stub) |
| `echo $GREET` in a user tool printed nothing | `K=v cmd` expands `$K` before the assignment | `export K=v;` first |
| The UI drew at double size on Retina / scaled Wayland | metrics were scaled by the display scale while the window was in points | high pixel density; the window works in pixels |
| Background threads froze while a GUI window idled | `SDL_WaitEventTimeout` held the GIL | released around the wait |
| `test_nytorch17` failed about 4% of runs | the prune threshold `‖w‖·s/n` sometimes pruned nothing | exact magnitude pruning |
| `Queue`/`PriorityQueue`/`Timer` depended on import order | defined in both `stdlib.ny` and `thread.ny` | one definition; `tools/ny_classcheck.py` |
| `vm_audit24`/`43` failed only in parallel sweeps | both engines' runs shared one temp path | per-run paths |
| VM typed `except` missed errors raised in callees | the exception object was lost on unwind | exceptions carried as objects |
| Undefined names, missing methods and bad calls gave `none` | no checks | NameError / AttributeError / TypeError |

New:
- **IDE:** `ide_tools.ny` (Code::Blocks features, split editor, column selection).
- **Natives and runtimes:** `src/builtins/text.cpp`, the OS layer (`os_proc.cpp`, `os_time.cpp`), `NyConc`, `NyTensor`, and the nypy value libraries.
- **Tools:** `tools/ny_classcheck.py`.
- **Tests:** `vm_audit46`–`54`, `60`, `61`.

## Round 75 — memory, lazy generators, strict reads, real SDL3, HiDPI, Windows

Full detail in `HANDOFF.md`:
- §0k: reference counting and a cycle collector on both engines (and `GC_NOTES.md`)
- §0l: lazy generators on the interpreter; the VM's generator protocol completed
- §0m: strict attribute and key reads, `?.` / `??`, the scope ruling, suffix literals
- §0n: real SDL3, HiDPI on both of SDL3's models, every test in the sweep, the Windows build

Final state:
- **Sweep:** 350 runs, 0 not ok, on Linux (both engines, 0 regressions against round 73's build) and on Windows (the MinGW build under Wine).
- **`ide_e2e`:**
  - On the stub: 365 of 365 at 1×, at 2× in the macOS/Wayland model and at 2× in the Windows/X11 model.
  - On real SDL3 under X11: 357 of 357 at 1920×1080 and at 4K 200%. The 8 missing checks are the live-scale checks, which only the stub can drive.

| Symptom | Cause | Fix |
|---|---|---|
| The interpreter never freed a container (598 MB for 200k literals; `test_nytorch15`/`16` peaked near 1.1 GB) | no reclamation at all: values were raw pointers kept forever | exact reference counting plus a generational cycle collector (trial deletion) on both engines; 11 MB, 80 MB and 151 MB |
| The VM leaked every cycle (100k self-cycles: 445 MB) and crashed dropping a 200k-node list | `shared_ptr` alone; the recursive destructor overflowed the stack | the same cycle collector over the VM's containers; iterative freeing |
| An infinite generator hung the interpreter; `send()` acted like `next()` | the body ran to completion into a list before the first value | stackful coroutines (hand-written switch on x86-64/AArch64, pooled fibers on Windows) with the full protocol; genexps, `zip`/`map`/`filter`/`enumerate` lazy |
| The VM crashed with SIGSEGV at ~1,400 frames of recursion | no depth check | RecursionError at 1,000 frames or at the native stack's floor |
| A misspelt attribute or dict key read as `none` and failed far away | lenient reads, which the GUI library relied on | AttributeError / KeyError, as Python; absence handled on purpose with `?.`, `?[`, `??`, `??=`, `getattr`, `hasattr`, `.get`; every library, the IDE and the tests migrated (found with `NY_LENIENT_READS=log` and `tools/ny_attrcheck.py`) |
| `undefined` compiled to nothing on the VM | no constant for it | a value distinct from none on both engines |
| `global x` in a function did not create `x`; `1.1k` was a float | undecided rulings | plain assignment rebinds the nearest binding, `var`/`let`/`const` declare, `global` names the module variable; suffix literals are ints when whole |
| A 200% X11/Windows display got an 800×480 workbench; a Retina Mac would have drawn it at half size | window sized in pixels, drawn at the content scale | layout-unit windows (flag 16) drawn at the window's display scale; `scale` events |
| HiDPI tests passed in a model no platform has | the stub scaled pixels and points at once | `NY_STUB_DPI_MODE=points` (macOS/Wayland) / `=pixels` (Windows/X11) |
| Nothing had ever run on real SDL3 | only the stub was built | `tools/build_sdl3.sh`; the scripted-input / display-list harness on the real backend; real-pixel PNGs |
| Text mis-kerned on real SDL3 | SDL_ttf built without HarfBuzz | vendored HarfBuzz, as releases are |
| Windows: every run with redirected output exited at once with code 6 | `setupConsole` called `exit(GetLastError())` when stdout was not a console | VT processing only on a console; never exits |
| Windows: integers above 2^31 wrapped | casts through `long`, 32 bits on LLP64 | `long long` / `bigint` everywhere |
| Windows: the IDE's Run, Build, terminal and git refresh did nothing | `os_spawn` and friends raised "not supported" | a Win32 process layer: CreateProcessW, Job Objects, non-blocking pipes, POSIX `sh` discovery, `merge=` |
| Windows: `\r` at the end of every line read from a Windows program's file; mtimes to the second | binary reads for text handles; the CRT's `stat` | universal newlines for text handles; FILETIME times |
| Windows: the Code::Blocks build did not link | seven units missing from `nython.cbp` | added; the generators build for Vista; an 8 MB main stack as on Linux |
| Threads that lock in a loop crawled (8 × 10k lock/unlock: 6 s; over 20 s under Wine) | lock convoys: the GIL switched out lock holders, and unlock handed the mutex to a thread still waiting for the GIL | a GIL hand-over waits for the holder's unlock; competitive succession for mutexes; 0.8 s |
| `gui_poll_events` handed out a freed list | a static empty list held no reference | found by the collector's invariants; fixed |
| A property's getter could be freed and its identity reused by the next `def` | `@prop.setter` dropped the getter's reference | found by vm_audit53 under the collector; fixed |
| Seven older `*_test.ny` files failed; `rl_test` read a stray `/tmp` file | never swept; stale expectations | every `*_test.ny` in the sweep; own temp files; legacy tensor ops follow NumPy's type promotion |
| `test_nytorch10`/`12` failed only in parallel sweeps | both engines shared one on-disk store under `/tmp` | per-run directories |
| The Code::Blocks build did not link after the memory-management merge (undefined `nygc::*` / `vmgc::*`) | `src/NyGC.cpp` and `src/VMGC.cpp` were never added to `nython.cbp`; the cross build compiled `src/*.cpp` with its own flags, so it could not notice | added; the cross build now builds from `nython.cbp` itself (`tools/cbp.py`), and every sweep runs `cbp.py check` |
| A 32-bit build (w64devkit i686): `unsigned __int128` does not exist; `NyOrderedMap` shifted a 32-bit `size_t` right by 32 (undefined) | written and tested for 64-bit only | Mersenne reduction in 64-bit arithmetic for `hash()` (still Python's values); a 64-bit hash on every platform; `ARCH=i686` cross build and sweep |
| ~580 warnings in a Code::Blocks build | trigraph `"??="` literals; the shift above; `-Warray-bounds` false positive on MinGW's `NtCurrentTeb()` (GCC bug 99578); a maybe-uninitialised `cp` in NyJson | `"?\?="`; the 64-bit hash; silenced in NyCoro's Windows code only; initialised - 0 warnings under the project's `-Wall -O2`, 32- and 64-bit |
| 64-bit Windows at the project's `-O2`: a raise from deep recursion inside a generator crashed; any exception through `evalCall` restored XMM6/XMM7 from the wrong address | `__builtin_frame_address(0)` inlined into the engines forced a frame pointer set before the stack allocation, and GCC records the XMM saves relative to the final RSP while the Windows unwinder reads them relative to the frame pointer | `nycoro::stack_position()` (the address of a local); `tools/pe_unwind_check.py` rejects such functions after every 64-bit cross build |
| UBSan: a tuple literal read its elements through a `ListNode` pointer; `-2**63` negated in `long long` | a cast to the wrong node type; a signed negation that overflows | read through `TupleNode`; negate in the unsigned type (vm_audit60 checks -2**63) |

New:
- **Runtimes:** `NyGC`/`NyHeap` and `VMGC`; `NyCoro`/`NyGen`; `NyMembers.hpp`; `gui_harness.cpp`.
- **Builtins:** `gc_*`, `mem_rss_kb`, `weakref`, `thread_wait_count`, `gui_display_density`, `gui_video_driver` and `os_shell`.
- **Tools:** `tools/build_sdl3.sh`, `tools/cross_windows.sh` (`ARCH=i686` too), `tools/cbp.py`, `tools/pe_unwind_check.py`, `tools/ny_attrcheck.py`, `tools/lsan.supp` and `make asan`.
- **Tests:** `vm_audit55`–`57` and `62`, and `gui_tests/test_28`–`29`.

## Round 76 — the "Not done" lists closed

Full detail in `HANDOFF.md` §0o. New tests: `vm_audit63` (59 checks) and `vm_audit64` (26), plus new sections of `vm_audit48` (rwlock) and `vm_audit49` (tasks as coroutines). The new checks fail on round 75's build: vm_audit64 12 of 26 on the interpreter and 10 on the VM; vm_audit49 2002 OS threads for 2000 tasks, and a bare `raise` that re-raised the other task's exception.

| Symptom | Cause | Fix |
|---|---|---|
| `const K = 5` then `K = 6` was allowed | nothing checked it | a static scope pass over every parsed program (`src/NyScope.cpp`, both engines): assigning, augmenting, deleting, re-declaring, unpacking into or looping over a const is a SyntaxError before the program runs |
| `nonlocal zz` with no enclosing `zz` rebound a global or made a local | not checked | SyntaxError, as Python (also at module level, and together with `global`) |
| A walrus, `except ... as` or `with ... as` of a `global` name bound a local | the parser marks only plain variable nodes | the scope pass marks those binding forms; both engines bind the module's variable |
| `fact = lambda n: ... fact(n - 1)` raised NameError on the interpreter; `[lambda: i for i in range(3)]` gave 0, 1, 2 | a lambda copied every visible binding when it was made | it closes over its scope by reference, as `def` does; defaults evaluated when it is made |
| `print(a(), b())` printed `a`'s output, then `a()`'s value, then `b`'s output | evaluated and printed one argument at a time | all arguments evaluated first |
| Every syntax error said column 2; the IDE's diagnostics landed at the start of the line | `Location::reset` ignored its column argument, so each token restarted at column 1 | tokens located where they start; columns count characters (tab and UTF-8 sequences are one); the caret is placed by characters |
| `isinstance(g, "generator")` was false for a generator; `zip(gen).send(1)` acted as `next()`; lazy iterators printed as `<generator object zip>` | not handled | true for every lazy iterator; AttributeError for send/throw; Python's repr (`type()` stays "generator": Nython's dict is the type "map") |
| 6 threads writing under an rwlock: 33,922 thread sleeps for 18,000 locks (17,699 on the VM) | a waiter's predicate took the lock as it woke, before it had the GIL; every unlock woke every waiter | competitive succession, as for the mutex: one writer heir or all readers woken, the lock taken by a running thread (144 / 61 sleeps) |
| 2000 async tasks were 2000 OS threads; each switch was a thread hand-off | a task was a thread passed a baton through the GIL | a task is a coroutine on its loop's thread (2000 tasks: 1 thread; 0.60 s -> 0.23 s, VM 0.31 s -> 0.07 s; switches 3-12x faster); a task blocking inside a generator relays out through it |
| A bare `raise` in one thread or task could re-raise another's exception | the interpreter's exception stack (and owner stack) were shared by all threads | a per-thread interpreter state swapped with the GIL and at task switches (`InterpEngine::State`) |
| Every object ever used as a dict key - or only looked up as one - lived until the program ended (both engines) | the key table held it | full collections count the table's references as the dicts': objects no live dict uses are freed, cycles through keys included |
| A cycle through a suspended generator leaked on the interpreter; the VM freed it without running its finally blocks | the generator's references were invisible; the VM just cleared it | the collector sees the generator's record, and closes a suspended generator found unreachable before freeing it (PEP 442's order), on both engines |
| `f = xs.append` kept `xs` alive forever (2000 reads: 2000 lists) | bound builtin members were never freed | heap objects (`nyheap::BMember`) freed with their last reference |
| `mem_rss_kb()` read 0 on Windows | `/proc` only | the working set through `K32GetProcessMemoryInfo` (psapi.dll's on Vista) |
| IndexError read "index 5 out of range (length 2)" on the interpreter, "list index out of range" on the VM | two messages | Python's, on both |

| VM: after `import nytorch`, `repr("a\nb")` was unescaped, `ord("é")` gave 195, `sorted(gen)` returned `[<generator>]` | the import registered an old block of 171 general builtins again, over the current ones | the builtins are registered once, at start-up; the import is an acknowledgement |
| The Windows sweep under Wine failed a different network or file test each run (a hang to the timeout, an empty recv) | the sweep runs a file on both engines at once, and four tests used fixed ports or `/tmp` paths | port 0 read back with `socket_getsockname`; per-pid paths |
| Windows: a second program could bind a port another was listening on, both receiving connections | `socket_bind` set SO_REUSEADDR, which means that on Windows | not set on Windows (its default already rebinds past TIME_WAIT), as Python's `create_server` |
| `IdeIntegration.format_code` never returned | its loop never advanced | fixed |
| Two IDEs (or a test run on both engines at once) ran each other's REPL/command-line programs | the toolchain's staged files were `nyide_<n>_<name>` with `n` from 1 in every process; untitled runs `nyide_run_<n>.ny` | process / session id in the names; staged files removed after the run |
| 32-bit Windows: 2000 async tasks raised MemoryError | 1 MB of stack address space per task (2 GB in all) | 256 KB task stacks there; deep calls continue on extension stacks on both engines (the VM's `run_frame`, as the interpreter's generators). Under Wine a fiber still reserves 1 MB at least (about 1800 tasks on 32-bit); vm_audit49 sizes its count by the new `sys.maxsize` |
| A builtin called near the floor of a small coroutine stack crashed | `dispatch_io`/`dispatch_network` (and the pipe drain) held a 64 KB buffer on the stack, reserved on every call of the dispatcher | heap buffers |

Removed: `src/GarbageCollector.cpp`, `include/GarbageCollector.hpp`, `include/GarbageCollectorConfig.hpp` (unused since round 75) and `include/Evaluator.hpp` (never used; the only caller of the old allocator).

## Round 77 — bytes, the network stack, signals, modules, the CLI, Python compatibility

Full detail in `HANDOFF.md` §0p. New tests: `vm_audit65` (bytes, 149 checks), `vm_audit66` (signals, 33), `vm_audit67` (modules/async, 44), `vm_audit68` (sockets, 32), `vm_audit69` (sets, 40), `vm_audit70` (HTTP/WebSockets/TLS/libraries, 79), `vm_audit71` (CLI/argparse/stdio/program input/reflection, 97), `vm_audit72` (Python compatibility, 53 - passes under python3 too). Sweep at the end: 371 runs, 0 not ok.

| Symptom | Cause | Fix |
|---|---|---|
| `b"ab"` was a string; `"\xe9"` was the raw byte 0xE9 | no bytes type; escapes produced bytes | `bytes`/`bytearray` on both engines (`NyBytes.hpp`); escapes follow Python |
| Ctrl+C killed the process, skipping every finally block | no signal handling | SIGINT raises KeyboardInterrupt (status 130); `signal` module; waits resume after a handler (PEP 475) |
| A blocking socket call froze every thread; inside a task it froze the loop | the GIL was held; no poller | the GIL is released; tasks park on their loop's poller (colorless I/O) |
| `http_get` deadlocked against a server thread in the same program | a duplicate implementation in string.cpp held the GIL | one implementation, GIL released, https/IPv6/chunked/redirects |
| `import m` leaked m's names into the importer and saw the importer's | modules were included | a module runs in a scope of its own; classes named `m.Class`; packages |
| `import sys` found Linux's `/sys` as a package | any directory counted | a namespace package must hold `.ny` files |
| The VM's sets were lists deduplicated by repr | no set type | a real set with typed keys on both engines |
| `nython -c`, `-m`, `-i`, `-` did not exist; `exit()` killed the process on the spot | no CLI; exit called std::exit | the CLI; `exit()`/`sys.exit()` raise SystemExit |
| `def f(**kw)` saw `f(a=1, b=2)`'s keywords as `{'b': 2, 'a': 1}` on the interpreter | an unordered map | `nyrt::OrderedKw` (PEP 468) |
| `locals()`, `globals()`, `vars()`, `dir()` returned none | placeholders | implemented on both engines |
| `deque([1, 2])` was `[]`; `Counter`/`defaultdict`/`OrderedDict` likewise wrong | native stubs | `lib/collections.ny` |
| `[*a, 3]`, `{**d}`, `x: int = 5`, `f"{x=}"`, `def f(a, /, b)` were syntax errors | not parsed | parsed (lowered to prelude helpers / dropped annotations) |
| A class made in a function called twice: instances of the first used the second's methods and closures | one class per class statement (classes keyed by name) | each execution makes a new class (`Name#n`, shown as Name); bases resolved through the scope |
| `obj[1:3]` never reached a user `__getitem__`; `slice()` returned none | slices were `.slice()` calls | a prelude `slice`; the dunders receive it; slice objects index builtins |
| `eval`, `exec`, `compile` did not exist | — | both engines, with namespaces |
| `2j` read none; `print(0j)` was a syntax error | no complex type; the lexer's `0j` path swallowed the next character | a prelude `complex`; `0j` lexed by the decimal path |
| `o.x = 1` never reached a user `__setattr__`; `threading.local()` raised NameError | not dispatched; it called natives that never existed | `__setattr__`/`__delattr__` dispatched (cached per class); `threading.local` built on them |
| VM: `super().missing()` returned none | silent | falls back to `object`, else AttributeError |
| VM: `self.__class__()` raised AttributeError | the method-call path did not know it | constructs the object's class |
| `f.__doc__` raised AttributeError; `help()` did nothing | docstrings not kept | the parser records them; `__doc__` on both engines; `help()` prints them |
| `--profile` listed the prelude's stream objects | profiling started before the prelude | the table is cleared after it |
| A program run from the IDE got EOF at its first `input()`, and its prompt never appeared; the Terminal refused input while a command ran | the IDE closed the program's stdin (`input=""`) and showed output by whole lines (a prompt has no newline) | `os_spawn(..., stdin=true)` + `os_proc_write`/`os_proc_close_stdin`; with `NY_INPUT_REQUEST` set a program announces each read of stdin (an OSC mark on stdout, `nyconc::announce_input_request`); the Output panel shows the pending prompt with an input line, focused when the program asks; the Terminal sends typed lines to a running command; Ctrl+D ends input |
| Windows: every line `os_run`/`os_exec`/`os_proc_read` returned ended in `\r` | Windows programs write `\r\n` and it was passed through | read as Python's text mode reads it (universal newlines), a split `\r\n` carried across reads |
| The Windows cross-build no longer compiled | `ErrMode::STRICT/IGNORE/REPLACE` collided with Windows headers' macros; a POSIX `closedir` and lambdas without a return on the Windows paths | renamed (`ErrMode::Strict/...`), Windows paths fixed |
| `def f(a, /, b)` accepted `f(a=1, b=2)`; `import string`, `from re import match` were syntax errors | positional-only parsed and dropped; keywords as module names | enforced with Python's TypeError; module names may be keywords; `from m import (a, b as c,)` |
| `f.__annotations__` raised; `x: int = 5` in a class kept no record | annotations parsed and dropped | kept as Python does (functions, class bodies, modules; text under `from __future__ import annotations`; unresolvable forward references kept as text) |
| `__new__`, `__init_subclass__`, `__set_name__`, `__class_getitem__`, `metaclass=` were ignored | not implemented | PEP 487/560/604 and metaclasses on both engines (type.__new__ adopts the class the statement built) |
| `x.__add__` returning `NotImplemented` raised NameError; the reflected method was never tried | no NotImplemented | the reflected-operator protocol, subclass priority, TypeError when every method declines |
| VM: `V(1) == W()` gave True/False instead of `__eq__`'s value; `V(1) < 5` compared garbage | the result was coerced to bool; ordering fell back to VMVal order | the dunder's own value; TypeError |
| `class M(type)`: `M.__mro__` was `(M,)`; `A.__subclasses__()` raised | builtin bases and object left out | `(M, type, object)`, `__bases__` a tuple, `__subclasses__()`, `mro()` |
| `type(5) is int` was false; `type(x)(v)`, `{int: f}[type(x)]`, `(5).__class__` failed | type() returned strings | type objects that still `==` their legacy names; `typeof(x)` is the name |
| `int is int`, `C is C` were false | a type on the left was tested for membership in the right | identity |
| VM: `{int: 1, str: 2}` had one entry | natives had no key of their own | keyed by what they are |
| VM: `def size(cls)` as a property getter or metaclass method got no argument | only a first parameter named `self` made a method | the object is the first argument |
| There was no `re`; `re.match(r"(a+)+$", "a" * 30 + "b")` does not finish in 10 s under CPython 3.11 | — | `re` on a native engine with selective memoization (Davis et al., IEEE S&P 2021): well under a second on both engines |
| Windows: csv files written with `open(..., newline="")` had `\r\r\n` line ends | `newline=` was ignored and the C runtime translated `\n` underneath | Python's `newline=` on both engines; an explicit one opens the handle raw |
| `open(p, "w", -1, "utf-8")` took -1 as the encoding | encoding was the third parameter | Python's order: file, mode, buffering, encoding, errors, newline |
| Windows: `datetime.fromtimestamp(-1.5, timezone.utc)` raised OverflowError | `gmtime_s` refuses negative times | UTC computed from the calendar (`utc_tm`), every platform |
| Windows: `os.utime(directory, ...)` raised PermissionError | the CRT's `_utime` cannot open a directory | `SetFileTime` with backup semantics, to 100 ns |
| Windows: `time.localtime(-3600)` / `datetime.fromtimestamp(0)` raised OverflowError | `localtime_s` refuses times before 1970; datetime's fold probe asked for one | the zone's standard bias applied to the UTC arithmetic; the probe skipped near the epoch on Windows, as CPython |
| Windows: vm_audit76 failed on symlinks and every subprocess check | an unprivileged account cannot make symlinks; the checks ran `sh`, `echo`, `cat` | symlink checks only where one can be made; subprocess checks run a Python child, POSIX tools only where `sh` exists |
| Windows: an asyncio program that served one connection never returned from `asyncio.run` (vm_audit67 hung under Wine) | a task waiting on a socket was not `blocking`, so cancelling it did nothing; Linux's `poll` woke it anyway (POLLNVAL on the closed socket), `WSAPoll` failed the whole call and the reactor spun | the waiting task is `blocking`; a failed `WSAPoll` is retried socket by socket to report the invalid one |
| Windows: `time.strftime("%c")` gave `1/5/2024 3:04:05 AM`, `%Y` gave `0001`, an unknown directive aborted the program | the C runtime's strftime follows its locale and its own rules | strftime implemented in Nython's runtime with glibc's C-locale output and flags, the same on every platform |
| Windows: vm_audit76's cleanup raised PermissionError | `open(p).read()` left the file open until the program ended, and Windows cannot delete an open file | `NythonFile.__del__` closes a file dropped without `close()`, as CPython |
| Without OpenSSL, `urlopen("http://...")` raised SSLError (vm_audit70 then hung waiting for its server threads) | every opener's `HTTPSHandler` made a TLS context in its constructor | the context is made by the first https request |
| Windows: `urlopen("file:" + pathname2url(p))` failed ("file not on local host") | `pathname2url`/`url2pathname` only quoted: a drive letter read as a host | CPython's `nturl2path` on Windows |
| Windows: a WebSocket client never saw the server's Close frame after a protocol error (ConnectionResetError) | the server closed the socket with the bad frame's bytes unread, so TCP sent a reset, which discards the peer's unread data | a lingering close: half-close, drain the peer's input briefly, then close |
| Windows: "Exception in thread: AttributeError: 'NoneType' object has no attribute 'accept'" when a server stopped | accept loops re-read the socket attribute that `stop()` sets to none on another thread | each loop reads its socket once |
| Windows: vm_audit76 failed 19 checks | the test expected `/` in paths, POSIX permission bits and LF-only file sizes | portable expectations (CPython's results on Windows) |
| VM: two functions each defining `class P` shared one class (`f1()().m()` ran f2's method) | classes were keyed by name | a second class statement of a name is registered as `Name#n`, both engines |
| `isinstance(5, object)` was false | `object` was not a base of builtin values | true for every value and type |
| A class defining `__eq__` only stayed hashable | `__hash__` was inherited | `__hash__ = None` as CPython |
| `C.__dict__["p"]` gave a function (interpreter) or a map (VM); `C.p` called the getter | properties were native tags | property/staticmethod/classmethod are prelude objects, unwrapped when the class is made |
| `dir(obj)` lacked class attributes; `super(C, obj).m()` outside a method returned none | `dir` listed instance fields only; super needed a method frame | CPython 3.11's `dir`; two-argument super on both engines |
| VM: `type(xs.append)` read `'map'`, `[].append.__name__` raised | builtin methods had no type | `builtin_function_or_method` / `method` with Python's reprs and attributes |
| `type(None)`, functions, generators gave strings | no type objects for them | runtime type objects (`NoneType`, `function`, `generator`, `zip`, ...), still `==` the legacy names |
| `d = {"get": 1}; d.get("x")` called the key | keys were read before a dict's methods | the methods win; other names still read keys |
| `1 in 5` was false; `1 < "a"`, `None < 1` compared | no type check on membership and ordering | TypeError with Python's messages, both engines |
| `str(KeyError("k"))` was `k`; a subclass's `self.msg` was overwritten by `super().__init__` | exceptions kept a legacy `msg` and printed their first argument | CPython's str/repr/args per class; `msg` removed |
| `except FileNotFoundError as e: e.filename` was missing | native OSErrors carried only a message | errno/strerror/filename/filename2 parsed back from the OS layer's messages; `OSError(2, "x")` is a FileNotFoundError |
| VM: `next(5)` returned none; `iter(f, sentinel)` missing | | TypeError; a lazy `callable_iterator` |
| `f"{obj}"` ignored `__format__` | the empty spec skipped it | `__format__` called, `object.__format__` rejects a spec |
| `os.stat(p)` was a dict | no structure sequences | `os.stat_result`, `terminal_size`, `times`, `uname` |
| `exec(src, ns)`: functions defined there did not see later changes to `ns`; `def __init__` was not exported | the namespace was copied in and out | `ns` is the code's live globals |
| VM: printing a two-list cycle overflowed the stack | no recursion guard in repr | `[...]` / `{...}` / `(...)` as CPython |
| `new = 1`, `def f(ref):`, `obj.self` were syntax errors | Nython's extra keywords were reserved everywhere | soft keywords: a keyword only where its construct starts (vm_audit84) |
| `import os, sys`, `del a, b`, `class K(weakref.ref)`, `lambda *, k: k` were syntax errors | the grammar lacked these forms | the forms of CPython's grammar, both engines |
| `{}["x"]` as a statement raised nothing; `x = 1, 2` was not a tuple; unpacking ignored counts | expression statements and target lists were not Python's | evaluated, tuples, counts checked with Python's messages |
| `1 < x < 3` chains, `@=`, `\N{...}`, PEP 614 decorators, `except*` were missing or wrong | | comparisons one precedence level; in-place dunders tried first; 138,552 Unicode names (compressed table); exception groups (PEP 654) |
| `class MyInt(int)` instances held no value; `int.__new__(cls, v)` did not exist | builtin bases were names only | the value in a hidden payload field, a prelude mirror class per builtin type loaded on first use (vm_audit85) |
| `__getattribute__` was never called; `obj.__dict__` was a copy; `__prepare__` was ignored | | dispatched (no cost until a class defines one); a live `_NyInstanceDict` view; the body's bindings go through the prepared mapping, in order |
| VM: `self = expr` left the value on the stack; `|=` on a set subclass ignored `__ior__` | no store for a self target; augmented operators never tried in-place dunders | `STORE_SELF`; `INPLACE_TRY` before the binary operator |
| A tuple never matched `case (a, b):` | sequence patterns tested for a list | `isinstance(x, (list, tuple))` |
| After merging vm_audit85 and 87: `format(Mixed.A)` for `class Mixed(str, Enum)` gave `'a'`, not `'Mixed.A'` | f-strings now call `__format__` (87), and the str mirror class (85) supplies one that enum's "is this the data type's method?" equality missed (`str.__format__` read off the type is a native) | enum decides by where the method is found in the MRO (`_ny_found_on_data_type`) |
| Windows: `os.get_terminal_size()` off a console raised an OSError with no `errno` | `[WinError N]` messages were not parsed into fields | `winerror`, `errno` mapped from it (CPython's table), `[WinError N]` kept in `str(e)`, both engines |
| No abc, enum, dataclasses, typing, types, inspect, keyword, weakref, warnings, traceback, numbers, collections.abc | — | written over the class machinery, CPython's algorithms and messages (vm_audit74, 81-83) |
| `e.__traceback__`, `sys.exc_info()`, `raise X from Y`'s `__cause__` did not exist; an uncaught error showed one line | exceptions carried a location string only | real traceback objects on both engines; Python's traceback block before the `[Nython]`/`[VMError]` line |
| `sys.exc_info()` could return another thread's (or a suspended generator's) exception | `handling_obj_` was not swapped with the rest of the per-thread state | saved and restored with it |
| VM: an exception's `__excN__` variable stayed set after its handler | never cleared | cleared when the exception leaves the clause |
| `f(__x__=1)` never reached parameter `__x__`; `C.__dict__` and `vars(obj)` lacked dunder names | dunder keys were stored raw and read as internal markers | keys encoded as dict keys (`key_of_str`) |
| A program's top-level `list = []` rebound `list` inside every imported module | module scopes chained to the program's globals | they start from a snapshot of the builtins and prelude |
| `"""x "y" z"""` lost its inner quotes | the lexer dropped a `"` inside a triple-quoted string | kept |
| `hash(obj)` kept `obj` alive until a full collection | `hash` entered it in the key-object table | not entered |

## Round 78 — lazy range and dict views, frames and coroutine objects, the data model

Full detail in `HANDOFF.md` §0q, §0q2, §0q3. New tests: `vm_audit88` (the data model, 86 checks), `vm_audit89` (frames, weak references, coroutine objects, 62), `vm_audit90` (range, dict views, lazy builtins, 65); all pass under python3 too, except one Nython-only check in 89 and two in 90.

| Symptom | Cause | Fix |
|---|---|---|
| `range(10**12)` exhausted memory; `d.keys() & s` failed; `next(zip(a, b))` failed on lists | `range`, dict views and `zip`/`map`/`filter`/`enumerate`/`reversed` over lists built lists | lazy `range` (CPython's rangeobject.c), live `dict_keys`/`dict_values`/`dict_items`, lazy iterators; no object at all for `for i in range(n)` / `for k, v in d.items()` (`FOR_PREP`) |
| Changing a dict's size while iterating it was silent | no size check | RuntimeError, as Python |
| `sys._getframe()`, `inspect.stack()`, `tb_frame`, `gi_frame` gave nothing usable; logging's `%(funcName)s` was empty | no frame objects | `_NyFrame`, made only when asked for and kept in the frame's record |
| `weakref.ref(f)` for a function, class or set raised | weak references were to instances only | functions, bound methods, classes, sets, builtin-subclass instances |
| An `async def` call gave an int; `coro.send(None)` did not exist; an unawaited coroutine was silent | coroutines were task handles | `coroutine` objects driven by hand (`send`/`throw`/`close`, `cr_*`), the RuntimeWarning, `async_generator` objects |
| `print(a := 1)` was a keyword argument | the call grammar read `NAME :=` as `NAME =` | a positional argument |
| `self.__y` was not `_C__y` | no name mangling | CPython's `_Py_Mangle` in the parser, both engines |
| VM: `def m(this, x)` / `def m(s)` were not bound; the interpreter bound only `self`/`this` | binding looked at the parameter's name | the first parameter of every class-body function (`bind_first`) |
| `1("x")` gave none or "NameError: 'End'"; calling bytes crashed the interpreter | no callable check | `TypeError: 'int' object is not callable`, both engines |
| `s = super(C, self)` called the parent's constructor | a Nython shorthand from before `super()` | a proxy object; the shorthand removed (five examples migrated) |
| `(5).__add__`, `int.__add__`, `"ab".__len__`, `f.__call__` were missing; `type(os)` was `dict` | builtin values had no dunder methods as values; modules were dicts | `_NyV_int`/`_NyV_float` and the mirror classes; `__call__`; `types.ModuleType` |
| An instance field shadowed a property of the same name | fields were read first | data descriptors win, non-data descriptors lose (Python's order) |
| `{Fraction(2), 2}` had two elements on the interpreter | hashed objects were keyed by class name plus hash | same-hash keys compared with `__eq__` |
| `__str__` returning None printed the default repr; `__len__` returning -1 was accepted | protocol results were not checked | TypeError/ValueError with Python's messages |

## Round 79 — binary data and serialization, tracing and profiling, text formats

Full detail in `HANDOFF.md` §0r, §0r2, §0r3. New tests: `vm_audit91` (settrace/setprofile, pdb, profilers, 104), `vm_audit92` (the debugger's Why? slicer, 49, Nython-only), `vm_audit93` (zlib, archives, pickle, `__slots__`, `__class__` assignment, 176 checks), `vm_audit94` (text formats and utilities, 162), `vm_audit95` (decimal, 2050); all but 92 pass under python3 too (94: the 152 that are not Nython-only).

| Symptom | Cause | Fix |
|---|---|---|
| No zlib, gzip, zipfile, tarfile, binascii, pickle, copyreg, array | — | native DEFLATE (`nyzlib.cpp`) and the modules over it, interoperable with CPython both ways; pickle byte-identical for builtin values |
| `__slots__` was an ordinary class variable | no member descriptors | CPython's slots: member descriptors, dictless instances, its errors |
| `obj.__class__ = Other` created a field | no class switch | CPython's layout checks, then the instance retagged (interpreter) / every value rewritten (VM) |
| `P().__reduce_ex__(2)`, `__getstate__()` did not exist | `object` had no reduce protocol | CPython's `reduce_newobj` / `object_getstate` |
| A program's `let list = []` broke `abc.ABC` once slots were processed | prelude chunks load lazily into the program's globals | the slots chunk calls builtins through unrebindable names |
| No decimal, difflib, shlex, configparser, tomllib, html, xml, ipaddress, graphlib, contextvars, concurrent.futures, zoneinfo, mimetypes | — | CPython's pure-Python modules adapted; an expat-compatible XML parser written in Nython |
| `mod.x = v` from outside was not seen by the module's own functions; a module's `global` rebinding was not seen by importers | a module ran in a scope copied into its namespace at the end | the namespace map is the module's scope (both engines) |
| `"a b c".split(maxsplit=1)` split everything | str methods dropped keyword arguments (both engines) | CPython's keyword slots and messages (`nypy::str_kw_slot`) |
| `"a" f"{x}"` was a syntax error; a comment indented differently from the code was a syntax error | the lexer joined only plain strings; comment-only lines took part in indentation | f-strings join; comment-only lines are ignored for blocks |
| `_pydecimal`'s `a--n//a>>1` computed garbage (ln/log10/** wrong) | `--` after an operand was a postfix decrement | `x--y` is `x - (-y)`, `x++y` is `x + (+y)` |
| `except _Stop:` caught everything | a leading-underscore name was read as Nython's catch-all binding | judged as a type |
| for-loops over a class with only `__getitem__` raised "not iterable" (interpreter) | no sequence protocol in `evalFor` | `__getitem__` until IndexError |
| VM: `{"d": date(1,2,3)} == {"d": date(1,2,3)}` was false | dict values compared by identity | compared with `==` |
| An asyncio task saw the context of whoever ran last | no per-task context | each task starts in a copy of its creator's (PEP 567) |
| Windows: `os.path.commonpath(["C:\\a\\b", "C:\\a"])` gave `\\C:\\a`, so tarfile's filters refused every member | the root separator was written before the drive | CPython's `posixpath`/`ntpath.commonpath` (drive and root first, case-insensitive on Windows, `..` kept, its ValueErrors) |
| No `sys.settrace`/`setprofile`, pdb, bdb, cProfile, profile, pstats, timeit, trace, cmd, code | — | hooks on both engines at one byte test when unused; the modules over them |
| Tracebacks and line events gave an `elif` test or an except clause the `if`'s/`try`'s line | those nodes carried the parent's token | their own token |
| `async @staticmethod` failed; nested classes' `__qualname__` was the bare name | the desugared body called itself by a name not in scope; no class qualname | rewritten to an inner function; `Outer.Inner`, `f.<locals>.C` |
| `eval("a if c else b")` was a SyntaxError (both engines) | the expression-program check did not accept a conditional | accepted |
| `frame.f_locals["x"] = 5` changed nothing | f_locals was a snapshot | PEP 667 write-through proxy |
| Windows: the debugger's per-file questions (`why_not`, file breakpoints) never matched | a recording's file names were kept JSON-escaped (`C:\\\\users`) | each name decoded once when first seen |


## Round 80, part A — the correctness gaps rounds 78-79 found

Full detail in `HANDOFF.md` §0s. New test: `vm_audit96` (116 checks), passes under python3 too (one Nython-only check).

| Symptom | Cause | Fix |
|---|---|---|
| Interpreter segfault: `__class_getitem__ = classmethod(types.GenericAlias)` then `A[int]` | a classmethod object whose `__func__` is a class was not unwrapped, and `classSubscript` read it as a function's AST node | descriptors are bound with `__get__(None, C)` and called |
| Interpreter segfault: a generator's `__next__` held by a class and iterated | `callClassMethod` declined a member that was not a function; the older path read the bound member's heap object as a FunctionNode (a type confusion) | any callable a class holds is called as it is; only a function's pointer is read as an AST node |
| Interpreter: `m.f = lambda: 1; m.f()` raised AttributeError (and `sys.getdefaultencoding()`) | `callMethod`'s module/namespace path ran only `def` functions | lambdas too |
| `StrAttr.label()` (a str class attribute) gave none | no callable check on class attributes | TypeError "'str' object is not callable", both engines |
| `P.__eq__`, `P.__init_subclass__`, `Base.__init__(self)` with no `__init__` in Base: AttributeError | a class naming no base had no `object` in the MRO the engines search | object's members are looked for after a lookup through the class missed (no cost to hits); `_NyObjectExtra` |
| `KeyError.__module__ == "__main__"`, `repr(KeyError)` `<class '__main__.KeyError'>` | builtin exception classes were prelude classes | `"builtins"`, `<class 'KeyError'>` |
| `ImportError("m", name="x")` raised TypeError; the runtime's NameError had no `.name` | no keyword fields | `name`/`path`/`obj` fields (3.10+), also read back from the runtime's messages |
| VM: `iter([1]).__next__` AttributeError; `f_builtins["len"] is len` false | iterators had no `__next__` member; each bridge load made a new native | `__next__` bound; one object per bridged builtin |
| `except self._error:` / `except errs[0]:` / `except (A,) + (B,):` were syntax errors; `except ERRS:` with a tuple name matched nothing | only names parsed; a name was matched as a class name | any expression (the parser lowers it onto `_ny_exc_match`); tuple-valued names matched element by element |
| `{Decimal("0.5"), 0.5}` had two elements | an object's `__hash__` key was never the number's key | an object hashing like an int/float of equal value is that number's key |
| `dataclass(slots=True)` only set `__slots__` | no rebuild | CPython's `_add_slots` |
| No `__import__`, `sys.modules` was a snapshot dict, no importlib | — | the registry as a real dict that import asks first; `__import__`; `lib/importlib/` |
| No pkgutil, runpy | — | `lib/pkgutil.ny`, `lib/runpy.ny` over importlib (CPython 3.11's API and messages) |
| `from . import a` / `from .m import x` were syntax errors | no relative imports | the parser keeps the dots; both engines resolve them against `__package__` (CPython's `_resolve_name`) |
| A program's `sys.excepthook` was never called | the engines printed the traceback themselves | the hook reports an uncaught exception; nothing more is printed |
| VM: a module's `del sys` removed the program's `sys`; `exec("import math as m", ns)` bound `m` among the globals | `define_*_module` bound into the globals | bound in the importing scope |
| Interpreter: `eval("name", {})` saw the program's globals; `exec("import math", ns)` put `PI`/`E` into `ns` | the given dict's scope had the program's as parent; math members copied into any scope | only that dict and the builtins; math's constants only into the program's scope |
| No `sys.version_info`, `hash_info`, `float_info`, `flags`, `getsizeof`, `setrecursionlimit`, `excepthook`, `setswitchinterval`, `__debug__`, `-O` | — | `_ny_sys_extend`; one recursion limit both engines check; a settable GIL interval; `-O` drops asserts |
| `locals()` dropped `__x__` variables | every dunder name was treated as the engine's | only the engines' own names and the parser's temporaries are left out (`nyrt::user_dunder_name`) |
| `os.environ[k] = v` did not reach `os.getenv` or children; each `import os` had its own | a snapshot dict per import | `os._Environ` (putenv/unsetenv), one `os` module |
| A program's `list = 5` broke lazily loaded prelude chunks (`A.mro()`...) | prelude code resolved names in the program's globals | prelude code has its own scope (interpreter) / does not see the main frame (VM); `_ny_b_*` removed |
| `ThreadPoolExecutor` workers were daemons drained by atexit | no `threading._register_atexit` | callbacks run before non-daemon threads are joined (both engines) |
| `str.maketrans` / `str.translate` missing | — | all three forms, CPython's messages |
| `string.Template("${name}")` in Python code interpolated `name` | `${...}` made any quoted literal an f-string, and the interpreter re-interpolated at run time | `${...}` only in Nython source: not in raw strings, bytes, f-strings, nor any quoted string of a `.py` file, a `# nython: module` module or a `# nython: python` file; no run-time re-interpolation |

## Round 80, part B — the OS layer's gaps, codecs, multiprocessing

Full detail in `HANDOFF.md` §0s2. New test: `vm_audit97` (262 checks; passes under python3 too, and 240 under Wine with the POSIX-only checks skipped).

| Symptom | Cause | Fix |
|---|---|---|
| No `os.fspath`, `scandir`, file descriptors, `getuid`, `chown`, `mkfifo`; no posixpath/ntpath/stat/pwd/grp/codecs/multiprocessing | — | the os chunk and `os_fd.cpp`; CPython's modules; codecs over one native table; multiprocessing (spawn) over pickle with a work-stealing Pool |
| A function's local `import os` could make a later dict print and pickle as a module (interpreter) | the namespace was freed while its address stayed in `namespace_objs_` | one os module per program |
| VM: `del L[1:3]` on `["A", "b", "c", "D"]` gave `['', 'D']` | an element kept in place was moved onto itself | not moved |
| A container shared or cyclic lost its sharing crossing between the engines' bridge; functions held in a container became None after a bridged call | no memo in `to_vm`/`build`; `copy_back` rewrote unchanged opaque values | memoized; unchanged elements kept |
| `str.encode`/`bytes.decode` knew a few codecs and handlers | per-engine tables | one table (`NyCodecs.hpp`) with every handler; the rest through `lib/codecs.ny` |
| Windows: `os.stat(p).st_ino` was 0; `os.path.exists(os.devnull)` false | `_stat64` fields; character devices not seen | GetFileInformationByHandle; devices seen |
| `os.path.splitext` returned a list | — | a tuple |

## Round 80, part C — a specializing adaptive interpreter for the VM

Full detail in `HANDOFF.md` §0s3. New test: `vm_audit98` (72 checks; passes under python3 and with `NY_QUICKEN=0`); benchmarks in `tools/bench/`.

| Symptom | Cause | Fix |
|---|---|---|
| The VM was 20-80x slower than python3 | every instruction did the general lookup; 216-byte `VMVal` copies; a frame walk per name lookup; a deque node per call; the C++ unwinder for every raise | quickening with inline caches and deoptimization, polymorphic caches, a type epoch, reused frames, cheaper copies, exceptions without a throw: 3.15x faster (geomean of 11 benchmarks) |
| Merging parts A and C: the fast call path used the removed `kMaxFrames` | part A made the limit settable (`sys.setrecursionlimit`) | the fast path uses `nyrt::recursion_limit()` |
| vm_audit95 failed on 32-bit Windows | it expected the 64-bit decimal limits | the check follows `sys.maxsize` (425000000 on 32-bit, as CPython) |
| Merging parts A and C: with a program's `list = []`, abc.ABC's `__slots__ = ()` called the program's list on the VM | the LOAD_NAME_MOD/GLOBAL caches read the program's frame for prelude code, which part A made invisible to it | prelude code is not specialized onto the program's frame (`plain_function_frame`) |
| Windows: `pkgutil.extend_path([], pkg) != pkg.__path__` | a package's `__path__` mixed separators (`\\tmp\\pk/relx`) and importlib's PathFinder joined with `/` | the native separator in both, as CPython |

## Round 81 — live debugging and profiling in the IDE, semantic gaps, a faster interpreter

Full detail in `HANDOFF.md` §0t3 (part C). New test: `vm_audit101` (the live debug server and the Profile reader, 125 checks, Nython-only).

| Symptom | Cause | Fix |
|---|---|---|
| The IDE could only replay a finished recording; no profiler view | — | `nython --debug-port N` runs the program under a DAP-style debug server (bdb), with step back and Why? over a ring buffer of recent statements; a PROFILE panel with a flame graph (cProfile's new calling context tree) |
| `vm_audit66 --vm` "lock wait interrupted" failed on a loaded machine | SIGINT sent a fixed 0.6 s after start reached a child before its `try` | children signal readiness through a file; the parent waits for it |

## Round 81, part A — the semantic gaps round 80 left

Full detail in `HANDOFF.md` §0t. New test: `vm_audit99` (125 checks; passes on both engines and under python3).

| Symptom | Cause | Fix |
|---|---|---|
| `except E as e:` left `e` bound after the clause | the name was an ordinary binding | unbound when the clause ends however it ends (interpreter `evalTry`'s `UnbindAs`; VM `Compiler::visit_unbinding_clause`, CPython's `try/finally: e = None; del e`), the lowered `except <expression> as e` too |
| `globals()["x"] = 1` did not make `x`; `del globals()["x"]` did nothing; `globals() is globals()` false | `globals()` was a snapshot dict | the prelude's `_NyGlobalsDict`, a live view of the module's namespace (one per module); `locals()`/`vars()` at module level, `vars(module)`, `f.__globals__` are it; `exec(src, globals())` runs in that scope |
| `setattr(sys.modules["__main__"], "y", 2)` did not make a global; `vars(__main__)` did not list them | `__main__` was a separate object | `_NyMainModule` reads, writes and deletes the program's globals; its `__dict__` is the globals view |
| `exec(src, g, OrderedDict(...))` / a dict subclass as exec's namespace lost what the code bound | the mapping was copied | read through `keys()`/`__getitem__`, bindings written back through `__setitem__` |
| Modules had no `__spec__`/`__loader__`; `sys.meta_path` / `sys.path_hooks` were ignored by `import` | the engines' import never consulted them | lazy `__spec__`/`__loader__` (ModuleSpec, SourceFileLoader); `_ny_import_via_hooks` (CPython's `_find_spec`), None at once without a finder of the program's own |
| `import builtins` gave `examples/builtins.ny` (a demo beside the script) | the script's directory came first | `builtins` is searched in the library directories only (BuiltinImporter first) |
| `C.__setattr__ = f` after instances stored attributes: ignored | the attribute-hook caches were not cleared | cleared on any store/delete of those names on a class (VM: EpochCaches) |
| VM: `for x in lst` copied the list (O(n)); an append in the loop was not reached | the loop iterated a snapshot | the list itself by index (`stack_list_iter`, FOR_ITER / FOR_ITER_LIST), `iter(list)` live (`list_iter`); the interpreter's list loop re-reads the length each step |
| `class P: pass; P(1, 2)` was accepted | object's `__init__`/`__new__` ignored arguments | "P() takes no arguments", "object.__init__() takes exactly one argument (the instance to initialize)" (CPython's excess-args rules, `_ny_ctor_check`); `super().__init__(x)` reaching object raises too |
| `repr(P())` was `<P instance>` | — | `<__main__.P object at 0x...>` (module, qualname, id); `to_string()` too |
| Setting `frame.f_lineno` from a trace function did nothing; pdb's `jump` did nothing | — | jumps with CPython 3.12's rules and messages (interpreter: `frameJump`/`JumpSignal`/`resumeInto`; VM: `vm_frame_jump`/`vm_apply_jump` over the bytecode's blocks) |
| `frame.f_code is f.__code__` was false | a new code object per read | one code object per function (`_ny_code_of`) |
| No `sys.getrefcount`, `sys.stdlib_module_names`, `sys.displayhook`; `-OO` kept docstrings | — | the engines' counts; lib/'s names; the prompt calls a program's displayhook; `docstringOf` drops them at `-OO` |
| Both engines stopped near 1100 frames whatever `sys.setrecursionlimit` said | ~7 KB of native stack per Nython frame on an 8 MB stack | a call near the end of the native stack goes on on an extension stack (NyCoro's segments): 3000 deep at limit 5000 works, threads too |
| Interpreter SIGSEGV on `def __eq__(self, o): return self == o` | recursion through operators never passed `evalCall`'s depth check | `runFunctionBody` checks the frame depth: RecursionError |
| `sys._getframe(1).f_globals[name] = v` did nothing; `f_globals is globals()` false | f_globals was a copy | the module's live globals() view |
| A set changed in size during a loop: no error (the VM walked a copy) | — | CPython's RuntimeError "Set changed size during iteration" (both engines' loops) |
| `repr(f)` was `<function f>` (`<function s__static__>` for a staticmethod on the interpreter) | — | `<function Qualname at 0x...>`, the address id() gives |
| `__class__` in a method was a NameError | no implicit cell | the class defining the method (the one super() uses) |

## Round 81, part B — a self-optimizing AST interpreter

Full detail in `HANDOFF.md` §0t2. New test: `vm_audit100` (114 checks; passes on both engines, under python3 and with `NY_ASTSPEC=0`); benchmarks in `tools/bench/` (`--engine interp`).

| Symptom | Cause | Fix |
|---|---|---|
| The interpreter was 3-9x slower than the round-80 VM and 22-165x slower than python3 | every `Value` carried a `Token` (two strings, a vector) copied with it; kinds told apart by side-table and `std::map` lookups and `dynamic_cast`; names looked up by string in every scope; the generic operator dispatch for `1 + 1`; a vector, a map and the side tables per call; method and class-attribute reads walked the MRO each time; eval functions took `shared_ptr`s by value | Values without tokens and with inline limbs, kind flags, in-node caches (literals, operator codes, a name's depth and slot, a field's slot), plain calls on the C++ stack, polymorphic inline caches for method calls, stores and class attributes, a builtin value's methods straight from its table: 3.09x faster (geomean of 11 benchmarks) |
| A `return` inside `try`/`finally` or `with` cost a C++ exception (raytrace: 2,381 throws) | those statements suspended the pending-flag control flow | they check the flag themselves and run `finally` / `__exit__` with it cleared |
| `isinstance(x, T)` cost ~300 string comparisons first | it was the 300th name tried in `dispatch_tensor` | called directly from `callBuiltin` (`builtin_isinstance`) |

## Round 81, follow-ups — what the round's agents found

Full detail in `HANDOFF.md` §0t4. New test: `vm_audit102` (51 checks; passes on both engines, with `NY_ASTSPEC=0` and under python3).

| Symptom | Cause | Fix |
|---|---|---|
| Interpreter: `C.m = lambda self: 1; f = o.m; f()` - "missing 1 required positional argument: 'self'" | `makeBoundMethod` bound only def functions | lambdas bound too; a bound lambda's call puts its instance first (`bindLambdaParams`) |
| Interpreter: after `del C.m`, `o.m()` still ran the def | `callMethod`'s class-body scans found the deleted def | the scans skip a member `del` removed (`memberDeleted`) |
| `[1, 2].pop("x")`: None (interpreter), 2 (VM) | a non-int index fell through to older pops | CPython's TypeError; `__index__`/bool/int subclasses accepted |
| Reading a local before it is bound: NameError | no static knowledge of a function's bindings at run time | NyScope flags reads of names the function binds (`VariableNode::local_read`); both engines raise UnboundLocalError there |
| `next(iter(s))` after `s.add(x)`: no error | iter() over a set walked a copy | the set and its size kept; "Set changed size during iteration" (both engines) |
| Windows: vm_audit99 "a package's __spec__" | the spec's search locations were rebuilt from `__file__` with `/` while `__path__` has native separators | the spec uses the module's `__path__` |

## Round 82 — an offline programming agent, asyncio's missing half, the interpreter's remaining costs

Full detail in `HANDOFF.md` §0u (part C), §0u2 (part B). New tests: `vm_audit105` (NyxAI, 118 checks, Nython-only; e2e `agent`), `vm_audit104` (asyncio, 113 checks; 108-110 under python3.11-3.13).

| Symptom | Cause | Fix |
|---|---|---|
| `lib/aiagent.ny` matched keywords and raised IndexError in several methods; the IDE's `@ask/@test/@doc/@review` were not wired | pre-round-73 code (empty lists indexed as dicts) | NyxAI: BM25F retrieval, program facts from the parser (`ny_facts`), a forward-chaining rule engine, 10 review rules with fixes as diffs, test generation with shrinking, docstrings, completion re-ranking; the IDE's AGENT view |
| `text_defuse`: `from m import a as b` bound nothing | the parser joins name and alias with `\x05` | binds `b` |
| asyncio had no loop API, transports/protocols, subprocesses, Unix sockets, signal handlers, TLS streams | round 77 did tasks and streams only | `lib/asyncio/` (a package): a persistent native loop, CPython's protocols/transports and streams, `create_subprocess_*` over the reactor (`os_proc_fds`), `add_signal_handler`, `ssl=`/`start_tls`, 3.12 cancellation, eager tasks, orphaned-task reports |
| VM: `break`/`continue` out of an except clause left its exception bound; later exceptions got it as `__context__` (an accept loop leaked) | the hidden `__excN__` was not released on BREAK/CONTINUE | `release_loop_excs()` (`LoopCtx::exc_base`) |
| Many tasks were quadratic (2000 tasks: 7 s interpreter, 2.7 s VM) | `mallinfo2` sampled at every safe point with work | sampled at most every 4 ms and ~5% of the time (`collect_due`, both collectors) |
| A gather of asyncio Futures returned handle numbers | the coroutine an `__await__` returned was not kept alive | `item_of` keeps it |
| VM: a natively raised OSError had no `errno`/`strerror` | `raise_in_vm` bypassed the typed path | through `raise_native_exception` |
| `while not done: await sleep(0)` starved socket I/O | the reactor was polled only when no task was ready | polled without waiting every 32 steps |
| TaskGroup: one failure raised bare; the body's error first | not CPython's 3.11 rule | always a (Base)ExceptionGroup, children's errors then the body's; a failed child aborts the group from the loop |
| `asyncio.wait([coro])` accepted | 3.11 forbids it | TypeError "Passing coroutines is forbidden, use tasks explicitly." |
| `CancelledError` from `task.cancel()` had args `("thread 'task-f' was cancelled",)` | the runtime's text was the message | an empty message for tasks; both engines make an empty-message runtime error `Type()` |
| `run_in_executor(None, ...)`: a thread per call | a stop-gap executor | a ThreadPoolExecutor, as CPython |
| `create_server(None, port)` listened on IPv4 only | a fixed 0.0.0.0 | every wildcard address getaddrinfo gives, unopenable families skipped |
| No `sock_sendfile`/`sendfile`/`os.sendfile`, no `connect_read_pipe`/`connect_write_pipe` | not written | CPython's algorithms (kernel sendfile with fallback; unix_events pipe transports) |
| `shutdown_asyncgens()` closed nothing; no `sys.set_asyncgen_hooks` | async generators were not tracked | hooks in the prelude's async generators (firstiter, finalizer from `__del__`), installed by the running loop |
| `import gc` failed | no module | `lib/gc.ny` over the engines' collector |
| `f.fileno()` was 1000 and up; `select([f])` reported it ready at once | the file object's handle number, not its descriptor | `file_fileno`: the OS descriptor |
| A failed task nobody awaited was never reported | the runtime did not record whether a task's error was handed out; finished tasks stayed in asyncio's registry | `Task::err_seen` + `task_error_unseen`; `Task.__del__`/`Future.__del__` report through the exception handler; the registry drops a task when its body ends |
| asyncio's Event/Lock/Semaphore/Queue kept their native objects forever | the runtime never freed sync objects | `sync_free(h)` (refused while anything waits), called from their `__del__` |

| `import name` never found `name.py`; `-m name` neither | the search tried `.ny` files only | `.py` modules and `__init__.py` packages after every directory's `.ny` (`nyrt::module_exts`, both engines, `-m`) - a `.py` never shadows a library module |
| `import "lib/x.ny"` worked only from the installation's directory | quoted names were looked for beside the importer, the working directory and its ancestors | also in each library directory and the installation's root (`nyrt::quoted_import_candidates`) |
| `threading.get_ident()`/`current_thread()`/`threading.local` inside an asyncio task were the task's own | `thread_id()` is the task's record | `thread_os_id()`: the thread running the loop, as CPython |
| `import _thread` failed | no module | `lib/_thread.ny` (start_new_thread, allocate_lock, interrupt_main, ...) |
| `lock.acquire()` in one thread and `lock.release()` in another raised DeadlockError on the next acquire | `threading.Lock` was an owned mutex | a native Python lock (`pylock_create`: no owner, outside lock-order checking); CPython's errors (`release unlocked lock`, `cannot release un-acquired lock`, timeout checks) and reprs |
| threading's Lock/Condition/Semaphore/Event kept their native objects forever | as asyncio's | `__del__` -> `sync_free` |

## Round 82, part A — the interpreter's remaining costs

Full detail in `HANDOFF.md` §0u3. New test: `vm_audit103` (43 checks; passes on both engines, with `NY_ASTSPEC=0` and under python3).

| Symptom | Cause | Fix |
|---|---|---|
| Interpreter: the exceptions benchmark 4.9G instructions, 65% of it in C++ unwinding | every Python exception was a C++ throw, and `__gxx_personality_v0` scans the call-site tables of the evaluator's very large frames | an exception travels by a pending flag (`FlowState::pending == kPendExc`) wherever the code it passes through checks the flag (statements of a function, the evaluators handed `pend`, the frames whose call site asked); a throw stays the fallback across native code: 4.89G -> 1.15G instructions (the timed work 4.37G -> 0.94G), 3x faster |
| Startup: 399M instructions (interpreter), 769M (VM) | the parser copied the current token (two strings) on every look; the lexer copied a keyword definition per identifier and the token vector twice; the VM parsed the prelude twice | tokens by `const&` (`IParser`/`ILexer`/`Parser`/`Lexer`), tables walked by reference, one prelude AST per process: 159M / 181M (`-c pass`: 90 -> 54 ms, 170 -> 60 ms) |
| `for i, x in enumerate(xs)` built and unpacked a tuple per step | generic unpacking of the row | targets bound from the iterator's parts (enumerate, zip); a machine int incremented in place |
| Interpreter: `try: raise E` + `finally: return 1` raised E | round 81's fast `try` re-raised after a finally body that left by a flag | the finally's own return/break/continue replaces the exception, as in Python |
| `for a, b in [(1, 2, 3)]`: a=1, b=2 (interpreter), IndexError / "not subscriptable" (VM); a string item bound one target | lax unpacking of for targets on both engines | CPython's ValueError/TypeError messages; strings, sets and objects iterated (VM: `UNPACK_SEQ` with `kUnpackStrict`) |
| VM: `for i in range(3): try: ... finally: continue` ran once | the try's state left on the operand stack was read by `FOR_ITER` as its iterator | `Compiler::drop_fin_states` pops it before the jump |
| Interpreter: `classDerivesFrom` walked `class_by_name` by string for every except clause tested | no memo | memoized per (class, wanted) while no class name is rebound |

## Round 83 — CPython's standard library breadth, ctypes

Full detail in `HANDOFF.md` §0v2 (part A: the language-tooling modules,
`vm_audit108`, its own section below), §0v (part B: system and command-line modules,
`vm_audit109`), §0v3 (part C: sqlite3, email, the mail protocols, data
formats, `vm_audit110`) and §0v4 (ctypes, `vm_audit111`; 53 checks, passes on
both engines and under python3).

| Symptom | Cause | Fix |
|---|---|---|
| A program's own `sizeof(x)` returned `len(x)` (both engines) | the parser rewrote every call of the name `sizeof` to `len` | the call keeps its name; the builtin `sizeof` is an alias of `len` |
| `type.__setattr__(C, n, v)`, `type.__call__(cls)`, `type.__new__(mcs, ...)` written explicitly, `type.mro(C)` ... raised AttributeError (both engines); on the VM `type.__setattr__` was silently a no-op | type's own members were never routed: only `super().__new__` worked, and `_ny_type_new`/`_ny_type_call` were registered but never written on the interpreter and absent on the VM | `nyrt::type_own_member` routes each to the prelude's `_ny_type_m_*` (interpreter: builtin-namespace read; VM: `get_attr`/`try_get_attr`/`missing_attr`/`vm_call_method` for the NATIVE `type` and CLASS `type`), over the two natives written on both |
| `C * 3` with `__mul__` on C's metaclass: "unsupported operand type(s) for *: 'type' and 'int'" (both engines) | the operator protocol looked for dunders on instances only | arithmetic/bitwise operators on class operands try the metaclass's dunder, then the right operand's reflected one (interpreter `binaryOp` when a metaclass exists, VM `binop`) |
| No `ctypes` | - | `lib/ctypes/` over `src/builtins/ffi.cpp` (libffi at run time, else Nython's built-in caller) |
| ctypes: `strtod(b"3.25xyz", byref(end))` left `end` pointing at freed memory | a `bytes` argument was copied into a temporary C string freed after the call (CPython passes the bytes object's own buffer, which lives as long as the object) | C strings made from bytes are kept in a 512-entry cache keyed by their contents (`_cstr_cached`) |
| ctypes: a `BigEndianStructure` subclass was laid out little-endian | its byte order was read from the class's own attributes only | read through the MRO |

## Round 91

### Round 91 (main session, part 4) — the language's open items (`HANDOFF.md` §0z19)

| Symptom | Cause | Fix |
|---|---|---|
| `def f[T](x)`, `class A[T]`, `type X = ...`, `*args: *Ts`: syntax error / `type X = int` bound X to `int` | PEP 695 and 646 syntax not parsed | parsed on both engines; parameters bound before the statement, `__type_params__` set, `Generic[...]` base, lazy `TypeAliasType`; `ast.parse` gives `type_params` / `TypeAlias` as CPython does (vm_audit136, vm_audit130: 24 skipped checks now run) |
| `sys.monitoring` missing | PEP 669 not implemented | `lib/_sysmonitoring.ny` over the engines' tracing, loaded by `sys.__getattr__` (vm_audit137) |
| `class C implements A, B`: `C() is B` false (interpreter) | the type test walked the first base only | every base, depth first (vm_audit138) |
| `calendar.Month` / `calendar.Day` missing; `weekday()` gave an int | 3.12 additions | IntEnums, constants are members, `weekday` gives `Day` |
| `os.environ` / `os_environ()` dropped names beginning with `__` (`env={"__X": ..}` of os_run too) | `nyos::make_map` stored raw keys; a raw `__x` key is an internal marker | keys through `nypy::key_of_str` / `key_payload` (vm_audit139) |
| A closure reading a name its enclosing function binds later: "name 'x' is not defined" | the message of a plain NameError | CPython's "cannot access free variable ..." (`VariableNode::free_read`, `VMCode::free_reads`) |
| `C.__mro__` / `__bases__` lacked interfaces on the interpreter | interface nodes are not ClassNodes | listed after the classes |
| The IDE did not start on Windows (`import fcntl` in `lib/ide_pty.ny`); `import psutil` failed there (`socket.AF_UNIX`) | round 91's pty shell and psutil layer imported POSIX-only names at load | guarded imports, `getattr(socket, "AF_UNIX", -1)`; the e2e `scm`/`pty` and vm_audit134/135 skip on Windows |
| Open: `block:` scope; `pass()` accepted; VM dynamic extensions | see HANDOFF §0z19 | - |

### Round 91 (main session, part 3) — psutil and nysys (`HANDOFF.md` §0z18)

| Symptom | Cause | Fix |
|---|---|---|
| No `psutil` | no module; nyx's `system_info`/`processes` fell back to /proc and `ps` | `lib/psutil.ny`: psutil 7.2's API over /proc, /sys and ioctl; `tools/psutil_diff.py` compares names and values with the real one |
| `virtual_memory().used` disagreed with psutil 7 | used was computed from free/buffers/cached | `used = total - available` |
| `/proc/PID/stat` fields (cpu_times, iowait, cpu_num, num_threads, tty_nr) read one place off | the field list was `[state, name] + rest[1:]`: field k is `st[k-2]` | indices fixed |
| `is_running`/pid-reuse check used a cached create time | compared the cache with itself | compares the raw start time read now |
| `net_if_stats` lacked "running"; `net_if_addrs` gave lo a broadcast | flags read from sysfs | SIOCGIFFLAGS/SIOCGIFBRDADDR through ioctl |
| `pid_exists(0)` | 0 is not in /proc | `0 in pids()` as psutil |
| An agent could not limit or watch resources | nothing between "kill" and "ps" | `lib/nysys.ny`: EWMA monitor + Schmitt alarms, PSI, PI-controlled SIGSTOP/SIGCONT governor, memory caps, snapshot/advice, protected pids; nyx tools `system_overview`, `process_info`, `disk_usage`, `net_connections`, `resource_watch`, `limit_process`, `cap_memory`, `set_priority` |
| nyx: "what is using the cpu" asked the code index; "check the machine" syntax-checked a path | the generic "what is X" / "check X" rules ran before the machine rules | the resource rules come first |
| Open: `os.environ` drops names starting with `__` | not found (see HANDOFF §0z18) | - |

### Round 91 (main session, part 2) — nytorch after PyTorch (`HANDOFF.md` §0z17)

| Symptom | Cause | Fix |
|---|---|---|
| 378 of 636 PyTorch public names missing (40.6% covered) | nytorch had a subset of tensor ops, layers, optimizers | `tools/nytorch_api_diff.py` found them; filled: 634 / 636 |
| `x[1:3]`, `x[:, 0]`, `x[mask]`, `x[[0, 1], [2, 0]]` unsupported | `__getitem__` knew int and list only | PyTorch's indexing, and assignment through it |
| `t[1:3]` called `Tensor.slice(dim, ...)` with the wrong arguments | the parser spells `t[a:b]` as `t.slice(a, b)` and a class with a `slice` method keeps it | the method is `slice_dim` |
| `y.backward()` twice double-counted shared sub-graphs | intermediate gradients were never cleared | the sweep clears them (`retain_grad()` keeps one), leaves accumulate |
| `(x * (x > 0)).backward()` raised | comparisons entered the graph | comparisons give bool tensors without a gradient |
| `x.grad.zero_()`, `x.grad.norm()`, `x.grad.shape` failed | `.grad` was a raw list | `.grad` is a Tensor view on the list (`_g`) |
| `torch.tensor([True, False])` used as an index list | no bool dtype | bool/int tags: masks are masks |
| `F.binary_cross_entropy_with_logits(..., pos_weight=vector)` wrong | the kernel took a scalar and read a tensor as 1.0 | per-class weights composed from tensor ops |
| `model.parameters()` / `state_dict()` in alphabetical order, keys `layers.0.weight` | fields were sorted for engine determinism | registration order (both engines agree now), `0.weight` |
| BatchNorm state_dict lacked `num_batches_tracked` | not modelled | a buffer, counted in training |
| `ReduceLROnPlateau` reduced too early; `ConstantLR`/`LinearLR` could not be chained or sequenced | thresholds, patience and recursive forms differed from PyTorch | PyTorch's formulas, `initial_lr`, `SequentialLR`/`ChainedScheduler` match its iterates |
| `torch.zeros(2, 3)`, `torch.einsum(eq, a, b)`, `x.reshape(2, 3)`, `x.permute(1, 0)` rejected | only the list forms | PyTorch's calling forms |
| `class MyDS(Dataset)` without `__init__` could not be built | the older Dataset took (X, Y) | optional |

### Round 91 (main session) — nyx and the terminal's shell (`HANDOFF.md` §0z16)

| Symptom | Cause | Fix |
|---|---|---|
| No way to tell the agent what to do to a project in words | the agent answered questions (@ask, @explain) but could not act | `lib/nyx`: a planner from directives to tool calls, a gate with modes and audit events, diffs, a parse guard, a journal with undo; an optional Claude backend over the same tools |
| An agent's refused or failed write looked like success | a tool returned its summary text whatever the gate decided | `Session.refusals`: a step whose write was refused fails (plan mode excepted) and skips the rest |
| `undo` refused a change set that wrote one file twice | the journal kept each write's before/after | entries merged per file: the text before the first change, after the last |
| The terminal could not run an interactive program (REPL, top, vim, ssh) | commands ran as background jobs with line-buffered output | `shell`: a real shell on a pty drawn from the xterm emulator, raw keys, SIGWINCH |
| Listing, searching or indexing a project returned 1.5 MB of looping paths | the walker followed symbolic links to directories (Wine prefix's `z:`) | links to directories are not descended into |
| `who calls it` after `explain total and ...` was read as one clause | the "and" split only knew a few verbs | the verbs that start a clause include who/where/what/which/find/undo |

## Round 90

### Round 90 (main session) — responsive IDE, the whole language, Code::Blocks' features, the agent (`HANDOFF.md` §0z15)

| Symptom | Cause | Fix |
|---|---|---|
| At 800 px the active editor tab was not visible; at 1024 px it sat under the Run/Debug buttons | the strip's scroll was only moved when a tab was opened | `_draw_tabs` scrolls the active tab into view when it, the strip width or the tab count changes |
| The Language Workshop's three columns overlapped at 800 px; Reset All lay over the registry; the form was cut off in a short panel | fixed proportions and button offsets | 3 / 2 / 1 columns with a switch, wrapping buttons, a 290 dp minimum panel height for that tab |
| `unless`, `until`, `let`, `const`, `typeof`, `nonlocal`, ... were uncoloured; `chan_create`, `gui_*`, exception classes were not completed | hand-written keyword/builtin lists (a third of the language) | `SyntaxHighlighter.load_language()` from `_ny_keywords()` / `_ny_builtins_dict()` |
| .py files had no highlighting, no Run button, no completion | their language was "plaintext" | a `python` language mode with Python's words only |
| A docstring's body was coloured as code | the highlighter sees one line at a time | `_ml_rows` per document state, `_line_layout_ml` |
| Typing `None` then Enter inserted `NotImplemented` | the completion index excluded the exact word typed, so the next candidate was selected | an exact keyword/definition is offered first; Enter after a whole word types a new line |
| An unclosed `(` was reported at the end of the file | Nython's parser stops at End | CPython's position and message ("'(' was never closed") with its repairs |
| A macro replayed the test driver's state dumps | Ctrl+Shift+Alt+J was recorded | the developer dumps and bare modifiers are not recorded |

New: call tips, occurrence highlights (reads / bindings), macros, line
sorting / dedupe / trim, Export as HTML, Compare files / with Saved, Open
Containing Folder (`ide_cb.ny`); the agent's chat with intent routing and
pronouns, call hierarchy, Quick Fix with least-cost repairs, Explain Problem,
hover summaries, `@calls` (`ide_agent.ny`).

## Round 89

### Round 89 (main session) — the IDE audited from its snapshots (`HANDOFF.md` §0z14)

| Symptom | Cause | Fix |
|---|---|---|
| The LANGUAGE WORKSHOP panel tab was empty | the panel was a round-70 widget never made visible (`draw` returned while `visible` was false; nothing called `show()`), laid out once from its 100x100 constructor rectangle, with its own colours and fonts and hit areas away from what it drew | `ide_workshop.ny` is the panel's model; the IDE draws it (`_draw_workshop`) with its theme, inputs ("ws0".."ws4") and hit map ("@ws.*"), keys in `_ws_key` |
| `lang_define_prefix` rules and `lang_define_operator` symbols did nothing (`sq 7`: SyntaxError; `1 <+> 2`: none) | no parse rule for a dynamic prefix operator; symbols were scanned only for characters no built-in token starts with | `Parser::unary_` builds a prefix `DynBinopNode` (no left operand), `evalDynBinop` calls its handler; `Lexer::scan_dynop()` runs before the built-in tokens while `DynamicLangRegistry::symbolic_ops` > 0 |
| `lang_eval` hid every error (none) | `catch (...) {}` | `lang_eval(code, true)` lets it reach the caller |
| The editor and the Build reported `class` alone as "Expected Identifier, but found NewLine" one line late (`nython file.ny` says "invalid syntax" at its column) | `ny_check_syntax` named the text "stdin", the prelude's name, for which the parser skips CPython's diagnosis | named after the file (or "<editor>"); the Build passes the path |
| Every "Expected X, but found Y" was located at the token after Y | `mustBe`/`consume` called `next()` for the location and again for the type, each advancing | they read `token()` |
| `def f(:` reported "found Pass" on the next line | `paramList` took any token as a parameter name | checked as lambda parameters are: CPython's "invalid syntax" at the `:` |
| The TODO panel listed prose ("# keeps a TODO list", "# TODO, FIXME and BUG are tags") - 143 items in this repository | a tag counted anywhere in a comment | only where the comment's text starts, not followed by a comma |
| Extensions showed "nython: module (import it by name ..." as the description of hundreds of libraries, cut off at the side bar's edge; no packages; Import inserted a path import for modules imported by name | the description was the first comment line (the module marker); only lib/*.ny was listed; one import form | markers skipped, docstrings read, packages listed (292 entries), each entry's own import statement, `_elide` for labels |
| The editor showed no mark where a problem is (only the Problems panel and the explorer did) | nothing drew problems in the editor | `_doc_marks` / `_draw_marks`: a wavy underline at the problem's column, red or amber, the message as its tip |
| Windows: `import antigravity` (webbrowser.open) raised AttributeError: module 'os' has no attribute 'startfile' | Nython's os had no `startfile` | CPython's `os.startfile` on Windows: ShellExecuteW looked up at run time (os_fd.cpp), audit events, OSError with the file name |
| Windows: the record-and-replay debugger never stopped at a breakpoint (F5 paused at line 1) | since round 88 a recording names the main file absolute with backslashes, as CPython's `__file__`; the IDE keys breakpoints by its own spelling | `DebugSession.alias_paths` gives recorded names the IDE's spelling (`_dbg_canon_path`: one separator, no case, Windows names only) |
| The active panel tab was drawn under the panel's Maximize/Close buttons in a narrow window | the active tab beyond the visible ones takes the last slot, but can be wider than the tab it replaces | slots go to the "..." menu until it fits |
| `tools/cross_windows.sh`: Wine aborted at startup ("free(): invalid pointer") | Wine 9.0 frees TMPDIR's storage when it is set | wineboot and `build-win/nywin` run Wine without TMPDIR |
| `make cli` printed 20,150 warnings | `-Weffc++` (19,654) plus 18 real warnings repeated in every unit including the headers | the 18 fixed at the source; `-Weffc++` off by default as in nython.cbp, `make EFFC=1` for an audit |

## Round 88

### Round 88 (main session) — the merge (`HANDOFF.md` §0z13)

| Symptom | Cause | Fix |
|---|---|---|
| (merge) an uncaught SyntaxError lost CPython's File/text/caret block after merging parts O and P | part P moved the uncaught-exception printer into its "positions" chunk while part O edited the startup copy | part O's two edits (the block from the "syntax" chunk, the message alone after it) carried into src/NyPreludePositions.cpp |
| (merge) Python-language library files edited by parts N and P held Nython's `var`, which CPython's grammar (part O) rejects | the branches were written in parallel | tools/py_drop_var.py --write rerun after each merge (502 declarations) |

### Round 88, part N — dict keys are objects, stateful differential testing of mappings (`HANDOFF.md` §0z10)

New test: `vm_audit129` (170 checks; both engines, all of them under python3.11/3.12/3.13). New tool mode: `tools/difftest.py --stateful` (state-machine differential testing of dicts, sets and views over a key universe of ==/hash equivalence classes, shrinking operations then keys).

| Symptom | Cause | Fix |
|---|---|---|
| `{True: 'a', 2.0: 'b'}` printed `{1: 'a', 2: 'b'}`; `dict.fromkeys([1.0, 2])`, `{(True, 1): 2}`, an int/str/float/tuple/bytes/frozenset subclass's instance as a key came back rebuilt; `json.dumps({True: 1})` gave `{"1": 1}`; pickle wrote ints for bools (both engines) | keys are stored as their canonical text and every read-out rebuilt them from it | the map keeps the first key object of an entry where the text loses it (`OrderedMap::okeys_`, null otherwise: str/int keys cost nothing); `dictSet`/`dict_put`, `keyOut`/`vm_key_out` at every read-out site; the collectors and the VM bridge see them; json's fast path declines such a dict |
| VM: a frozenset key read back as None | `vm_key_value` had no frozenset case | decoded |
| `{1} & {True}` gave `{1}` (CPython `{True}`); `{1: 2}.keys() & {True}` gave `{True}` (CPython `{1}`) (both engines) | the left set's / other's elements always | CPython's set_intersection (the smaller set's, the right one's when as big) and `_PyDictView_Intersect` |
| `s |= t`, `s &= t`, `s -= t`, `s ^= t`, `d |= e` made a new object and rebound the name: an alias or a caller's set/dict did not change (both engines) | the binary operation's result was stored | in place (CPython's set_ior & co., dict_ior; `d |= pairs` too) |
| `for x in d: d.pop(x); d[k] = 0` ran on (CPython: "dictionary keys changed during iteration") | only the size was checked | the entries still expected are counted (four iterators); an iterated map keeps its tombstones so an added entry comes after the cursor |
| pickle of a float subclass's instance (any object past the str/dict tests) raised NameError `_NyInstanceDict` | the pickler named a lazily loaded prelude class | compared by name |
| Interpreter: a program's `class E` was missing from `globals()` / `vars(__main__)`, so pickle could not find it | names of Nython builtins (E is e) were hidden whatever they held | hidden only while they hold the builtin's value |
| VM: `{}[I(0)]` said `KeyError: <I instance>`; `{}[H()]` `<H instance>` | the plain repr of an instance in exception texts | a builtin subclass's value / the class's `__repr__` |
| `class L(list)`: `L(2)` gave `[0, 1]` in a `.py` file (tuple/dict/set/frozenset subclasses too) | the mirrors are Nython code, which iterates an int | `_ny_caller_py()`: CPython's TypeError for a Python-language caller |
| `.py`: `1 + S("1")` and `S("1") + 1` gave "11"; `1 + L()`, `L() < 1`, `S('a') < 1`, `abs(S('s'))`, `ord(L())` named the payload's type | the mirrors computed on the payloads; builtins were handed the payload | CPython's NotImplemented / TypeErrors naming the subclass |
| `"s" % [1]`, `"s" % range(2)`: "not all arguments converted" (CPython: "s") | only a dict was a mapping | CPython's PyMapping_Check (any `__getitem__`, no tuple or str) |
| `max(C1(1), C1(2))` of an int subclass with `__getitem__`: a TypeError naming 'list'; `list(C1(1))` iterated the int | min/max read their first argument as an iterable even with several; the payload was iterated | several arguments are compared; such an instance is iterated by `__getitem__` |
| `x is x` False for a NaN (both engines) | identity of an immediate float compared with == | two NaNs are one value |
| collections: `Counter({1: 'w'})` raised; `Counter` repr/most_common with non-number counts; Counter pickled with NEWOBJ; `OrderedDict.fromkeys` missing; OrderedDict/defaultdict/UserDict had no `|`/`|=`; `c |= d` of Counters not in place; `d.update(Counter(...))` read it as pairs (both engines) | Nython's own wrappers | CPython's behaviours (`__reduce__`, `fromkeys`, `__or__`/`__ror__`/`__ior__`, in-place multiset operators; dict.update takes any object with `keys()`) |
| set/frozenset subclasses copied and pickled empty (`FS()`) | no `__reduce__` on the mirrors | CPython's set_reduce (and pickle uses it for them) |
| VM: `a |= D(...)` in a function (a dict subclass on the right) made a new dict | the right operand's reflected `__ror__` (the mirror's) was asked first | a plain dict's / set's in-place operation first, as CPython |
| VM: `d.setdefault(B(b'a'), v)` of a dict subclass stored plain bytes | the builtin-method argument unwrap stripped the key | `dict.setdefault` stores its arguments as given |
| VM: pickle of `{H(): 0}` wrote `None` as the key (base too) | the builtin bridge handed over a key text naming a VM object | such keys cross with their object |
| Interpreter: `max(a, b)` of objects called `__lt__` | the ordering helper asked `<` first | CPython's min_max: `item > best` (`__gt__`, reflected `__lt__`) |
| `.py`: a list subclass's `+=` / `extend(2)`, a set subclass's `update(3)` iterated the int; `I(1) < frozenset()` named 'int' | the mirrors' Nython code | `_ny_py_iterable` in those methods; the int/float mirrors decline non-numbers |
| collections: OrderedDict iterated a copy (no "OrderedDict mutated during iteration"), its views were dict_keys, it and defaultdict pickled with NEWOBJ; `reversed(Counter())` walked `c[0]`, `c[1]`...; `Counter | OrderedDict` used the other's values; `del c[missing]` raised | Nython's wrappers | CPython's odict iterator rules, odict_keys/values/items, `__reduce__`s, `__reversed__`, Counter's operators declining non-Counters, its `__delitem__` |
| `{1: []}.items() ^ {1: []}.items()` raised "unhashable type: 'list'" (CPython: `set()`; both engines) | the views were made sets before the symmetric difference | CPython's dictitems_xor: a pair whose key the other dict maps to an equal value cancels without being hashed |
| (cost) VM deltablue +2% instructions after the key objects: a map's copy/move/clear/destructor stopped being inlined (a call frame's locals are maps), and `L()` of a list subclass called `_ny_py_iterable` | `unique_ptr`'s inline delete path; a prelude call per construction | the key-object table made/copied/freed out of line (`okeys_copy`/`okeys_free`/`kill_slot_keyed`, and the keyed stores `dictSetKeyed`/`dict_put_keyed`); the mirrors test `isinstance(x, (int, float))` first, and `L()`/`S()` skip it (a sentinel default) |
| `isinstance(Counter(), dict)` / `issubclass(OrderedDict, dict)` False; `dict.keys(od)`, `dict.__getitem__(c, k)`, `json.dumps(Counter())` refused them; ChainMap's `keys()`/`items()`/`values()` were lists | lib/collections' three dict types wrapped a dict in `self.data` | real dict subclasses over the round-77 mirrors: Counter and ChainMap CPython 3.12's code (ChainMap a MutableMapping: KeysView/ItemsView/ValuesView), OrderedDict and defaultdict as the C types (odict iterator state in a hidden field, `move_to_end` keeping the key object through the new `_ny_dict_key`, reprs by class name, `__reduce__`, `|`) |
| (cost) a dict subclass's `d[k]`, `d[k] = v`, `k in d` ran the mirror's Python dunder and a `_ny_payload` call each (on the interpreter a builtin found through the whole dispatch chain) | no native path for dict subclasses | done on the payload natively by both engines while the class keeps dict's dunders, `__missing__` called on a miss; `_ny_payload` first in `callBuiltin`; the mirror's get/keys/values/items without getattr |
| Interpreter: `super().m()` in a method fetched from its class and called with the instance (`getattr(C, 'm')(obj)`, `types.MethodType(C.m, obj)()`, the dict mirror's `__missing__` call) gave None (base too) | zero-argument super() used the caller's `owner_stack_` entry | the class whose body defines the running method, in self's MRO (`runningMethodClass`) |
| `copy.deepcopy` of a builtin subclass's instance with its own reduce (a dict subclass) gave a plain dict | deepcopy's `isinstance(x, dict)` branch came first | its reduce, as copy() did |
| `list(Counter({'a': None}).elements())` / `itertools.repeat(x, None)` repeated forever (CPython: TypeError) | lib/itertools' repeat took times=None as no count | a count given is a count: CPython's "'NoneType' object cannot be interpreted as an integer" |

### Round 88, part O — Python's syntax errors as CPython 3.12 raises them, and a least-cost repair engine (`HANDOFF.md` §0z11)

New test: `vm_audit130` (1417 checks on both engines and under Wine; 1404 under python3.12). New tools: `tools/gen_pyfront.py` (CPython's generated parser made C++), `tools/gen_pyfront_bigrams.py`, `tools/syntax_repair_eval.py`, `tools/vm_audit130_spec.py`, `tools/py_drop_var.py`.

| Symptom | Cause | Fix |
|---|---|---|
| Python-language source CPython rejects ran (`print "x"`, `x = yield = 1`, `def f(x, x)`, `return` at module level, `nonlocal` at module level ...), or was rejected with Nython's message, position and class (`SyntaxError: Expected ParenClose, but found Identifier`; IndentationError/TabError never raised) | Nython's parser is lenient and reads both languages; nothing checked Python's grammar | CPython 3.12's front end ported to C++ (tokenizer, the PEG parser pegen generates with its invalid_* rules, symtable.c, future.c, compile.c's checks) checks Python-language source first, on both engines; the error's class, msg, filename, lineno, offset, end_lineno, end_offset, text and args are CPython's, and so is its printed form |
| `ast.parse` raised Nython's errors and accepted what CPython's parser rejects | the ast mode of Nython's parser was the only check | CPython's parser (PyCF_ONLY_AST: no symbol table) first; ast mode leaves starred-expression and `except*` flow errors to the compiler, as CPython's ast.parse does |
| `codeop.compile_command` / `code.InteractiveConsole` told incomplete input by a lexical scan: `lambda x:` and `if 1:\n  x\n y` were "incomplete", `x = 1 +` had another offset; after `from __future__ import ...` every "single" source failed ("multiple statements") | Nython's own heuristics; remembered features were prepended to the source | CPython 3.12's `_maybe_compile` over the real PyCF_ALLOW_INCOMPLETE_INPUT / PyCF_DONT_IMPLY_DEDENT; features become compile() flags |
| `compile("1 <> 2", ..., flags=CO_FUTURE_BARRY_AS_BDFL)`: "Unexpected token: >" | Nython's lexer has no `<>` | read as `!=` in Python-language source compiled with the flag |
| 129 Python-language library files used Nython's `var x = ...` (6,879 declarations), which CPython rejects | written before the files were Python-language | `tools/py_drop_var.py --write`: the plain assignment (the binding rule makes it the same) |
| Nython-language errors that are errors in Python too had Nython's wording | - | CPython's message, class and positions where CPython's first pass got at least as far as Nython's parser (`nypyfront::common_error`) |
| (new) | - | the least-cost repair engine (Diekmann & Tratt 2020's CPCT+ over a PEG parser, bigram-ranked): `SyntaxError.ny_repairs`, `nython --explain-syntax`, nylsp quick fixes, the IDE's Problems view for .py files; 59.6% of one-token mutants of CPython's Lib restored by the first-ranked repair, 69.8% by one of those reported |
| Windows (MinGW-w64): src/NyPyParser.cpp did not compile - "ambiguous overload for 'operator=='" (`PegAny` and `long long`) | `NULL` is a `long long` constant there (long is 32 bits); `PegAny` had `int`/`long` overloads | one template for every integer type (an exact match); `PyLong_FromVoidPtr` keeps 64 bits; `-Warray-bounds` off for the asdl struct hack; `tools/cross_windows.sh` rebuilds the front end when src/pyfront changes |
| Windows: an entry under `PYTHONPYCACHEPREFIX` was `PREFIX/C_/...` | the drive's colon replaced | the drive dropped, as CPython's cache_from_source |
| `compile(b"\xef\xbb\xbfx = 1\n...")` (bytes with a UTF-8 BOM): "invalid non-printable character U+FEFF" (both engines) | the bytes were read as text | the BOM is the encoding's mark, as CPython's tokenizer reads bytes (a str keeps it) |

### Round 88, part P — fine-grained error locations (PEP 657), code positions (PEP 626), absolute `__file__`, operand values in tracebacks (`HANDOFF.md` §0z12)

New test: `vm_audit131` (generated by `tools/vm_audit131_spec.py` from python3.12; 451 checks on both engines, the 432 CPython-shaped ones under python3.12).

| Symptom | Cause | Fix |
|---|---|---|
| Tracebacks had no marker line (`~~~~~~^~~`) under the failing expression (both engines) | no column information anywhere: the nodes and the VM's instructions knew lines only | spans in the nodes (padding; the parser's spanned functions and loops), CPython 3.12's co_linetable per VM code object, the interpreter's failing node noted by an unwinding-only guard; CPython's C printer's rules in the engines' report, traceback.py's in lib/traceback.ny |
| `f.__code__.co_positions()`: AttributeError; `co_lines()`, `co_linetable` missing; `traceback.extract_stack()[-1].colno` None; `dis.Instruction.positions` / `inspect.getframeinfo().positions` lines only | as above | every code object both engines make (functions, lambdas, generators, generator expressions, class bodies, modules, compile() results) has them; `f_lasti` / `tb_lasti` are instruction offsets of the table |
| `-X no_debug_ranges` / `PYTHONNODEBUGRANGES` ignored; `sys._xoptions` lacked most `-X` options | not implemented | no spans, columns None, no marker lines; every `-X` option in `sys._xoptions` |
| `__file__` of the main script and of modules relative (`tb.py`); `sys.path[0]` the directory as given | the path as given was kept | absolute as CPython's `_Py_abspath` (Windows: GetFullPathName's, "\\"); `sys.path[0]` the script's real directory |
| An uncaught error raised in a prelude function (open(), sorted's key ...) ended with "  at stdin:1132" | the footer named the last statement run, which was the prelude's | the traceback's innermost frame outside the installation's library (the interpreter; the VM prints no footer) |
| An exception in a class body or a generator expression had no frame of its own in the interpreter's traceback | they ran in their caller's frame record | frames named as CPython's (the class's name, `<genexpr>`) |
| A method that is not there (`s.nosuch()`) was located at the call, `x, y = 5` at the statement, `o.n -= "x"` and stores at the right side (both engines) | the span of the enclosing node | CPython's instruction spans: the attribute load `s.nosuch`, the target tuple, the target |
| unittest's failure texts had no frames ("Traceback (most recent call last):" then the exception line) | a version of its own | CPython's `_exc_info_to_string`: TracebackException over the traceback with the runner's and the assert methods' levels skipped |
| Every token copied its source's file name: one allocation per copy for a name over 15 bytes (every absolute path - library modules' too) | `Location::filename` was a std::string | interned (`FileName`, a pointer into a process-wide table): `-c pass` -9%, parsing -23%, `import asyncio, email.message, decimal` -13% |
| (new) | - | `-X ny_tb_values` / `NY_TB_VALUES=1` / `TracebackException(show_values=True)`: the failing operation's operands under the marker line, captured as it failed (nothing evaluated again), a variable named with the line that last assigned it |

## Round 87

### Round 87 (main session) — the merge, errno on Windows (`HANDOFF.md` §0z9)

| Symptom | Cause | Fix |
|---|---|---|
| Windows: `e.errno == errno.EADDRINUSE` False for a socket error (10048 vs 100); `errno.ESHUTDOWN` missing, `import asyncore` failed | the errno table took MinGW's `<errno.h>` values for the socket names | as CPython's errnomodule.c: the socket names take their WSAE* codes, a name the CRT lacks falls back to its WSAE* code |
| vm_audit127 failed 15 checks under Wine | paths with "/" after a Windows directory, the POSIX-only pipes demo, spwd/ossaudiodev absent there, Linux errno numbers | the test strips both separators, runs the pipes demo on POSIX only, checks those modules absent on Windows, compares by errno names |

### Round 87, part K — the semantic gaps round 86 found, and a differential tester (`HANDOFF.md` §0z6)

New test: `vm_audit126` (63 checks; both engines, all of them under python3.11/3.12). New tool: `tools/difftest.py` (differential testing against CPython with generated programs and delta debugging).

| Symptom | Cause | Fix |
|---|---|---|
| `input()` read the process's stdin, and wrote its prompt to the real stdout, with `sys.stdin`/`sys.stdout` replaced (both engines) | the console path only | CPython's off-terminal path through the objects (the prelude's `_ny_input`); "input(): lost sys.stdin" |
| `f.__defaults__ = (...)` / `f.__kwdefaults__ = {...}` changed no later call (both engines) | the values were only remembered | every binder asks `paramHasDefault` (interpreter) / `fn_defaults_of` (VM); CPython's checks; "missing 2 required keyword-only arguments" |
| `C.__bases__ = (...)` changed nothing (both engines) | not implemented | CPython's type_set_bases checks and messages (`lib/_nybases.ny`, a layout model giving CPython's answer for 507 assignments), the MRO and every cache rebuilt; `C.__base__`; "cannot set 'x' attribute of immutable type 'int'" |
| `tempfile.mkstemp()` returned a Nython file handle | a version of its own | CPython's `_mkstemp_inner`: an OS descriptor (O_EXCL, 0o600), bytes components give a bytes path |
| `socket.sendmsg(bufs, anc, flags, address)` ignored the address; `recvmsg` gave no sender | it went through `_ny_os_call`, which has no address | `_net_sendmsg` / `_net_recvmsg` in net.cpp |
| `f(*None)`, `[*None]`, `f(**1)`, `{**1}`, `f(**{1: 2})`, `f(a=1, **{"a": 2})`: Nython's messages or none; an int after `*` iterated in Python-language source | no CPython checks | CPython's messages in its order ("Value after * must be an iterable", "argument after ** must be a mapping", "keywords must be strings", "got multiple values for keyword argument"); the starred displays' helpers are natives with `_py` forms |
| In a `.py` file `{"f": g}.f()`, `del d.k`, `delattr(d, "k")` worked | part J made reads and stores strict only | AttributeError |
| In a `.py` file `super = 1`, `def f(super=3)`, `lambda super: ...` were syntax errors | `super` a keyword everywhere | a name unless `(` follows; a `super(...)` that sees a binding of the name calls it; the builtin called by its name works |
| Messages said "'pkg.mod.Obj' object is not callable"; a nested class's repr was `<class '__main__.Inner'>` wherever it was defined | the module-qualified class key; no module recorded for nested classes | the class's `__name__` in messages (a library class keeps "module.Class", as the C type it stands for: 'decimal.Decimal'); reprs from `__module__` + `__qualname__` |
| A server's TLS handshake outlived `asyncio.run()` and ran the connection callback on a closed loop | an internal task, invisible to `_cancel_all_tasks` | a task of the loop (cancelled, the socket closed) |
| vm_audit104 under Wine: a false DeadlockError in about one run in two | a task posted to a loop from another thread left the loop thread marked `blocked_forever` until it woke | `new_task_locked` / `async_loop_stop` clear the mark as `make_ready` does |
| `None >> 1`, `1.5 << 1`, `(1,) << {}` gave 0; on the VM `[1] \| 1`, `"a" ^ "b"`, `x ^= "s"` too, and `[1, 2] - [1]` was a set difference | fallbacks that returned 0; list set operations from before sets were a type (VM only) | CPython's TypeError on both engines |
| `x //= "a"`: "unsupported operand type(s) for //:" | the binary operator's message | "for //=:" ("**=", "@=" with the operands' types) |
| `1 // 'ab'`, `x // [2]`, `x // {}` read as a `//` comment: the rest of the line vanished | the lexer's comment heuristic took a quote/bracket/brace after `//` for comment text | they make it an operator; in Python-language source `//` is always floor division |
| `1.5[1:2]`, `None[0:1]`: "'float' object has no attribute 'slice'" | a slice is the parser's `x.slice(a, b)` | "'float' object is not subscriptable" / "type 'C' is not subscriptable" |
| `dict([1])`: "'int' object is not iterable"; `dict([[1, 2, 3]])` without the element's index | messages | CPython's ("cannot convert dictionary update sequence element #0 to a sequence", "... element #1 has length 3; 2 is required") |
| `(1,).index(9)`: "9 is not in list"; `getattr(o, 5)`: "getattr(): attribute name ..."; VM `[].append()`: "exactly 1 argument"; `isinstance(1, 2)` / `issubclass(1, int)` were False | messages; no argument checks | CPython's messages and TypeErrors |
| `g.send(5)` while `g` delegated by `yield from` to a list/str/map: the value was dropped and the iterator stepped | the plain-iterator branch ignored the sent value | "'list_iterator' object has no attribute 'send'" |
| `[a for a, *b in [5]]` gave `[0]`; in a `.py` file `[a for a, *b in 5]` iterated the int | the prelude's `list(item)` and `for item in it` in Nython code | "cannot unpack non-iterable int object" / "'int' object is not iterable" |
| `(lambda: (lambda: 1))().__qualname__` was "<lambda>" | the parser pushed no scope for a lambda's body | "<lambda>.<locals>.<lambda>" |
| `x = {1}; x *= 2` gave `[1, 1]` (interpreter, `{1} * 2` too) / a set holding 1 twice (VM); VM `x += {"b": 2}` added the keys; `divmod(obj, 1)` used `//` and `%` | a set taken for a sequence; divmod fell back to the two operators | CPython's TypeErrors |
| `obj.__name__` of an instance gave its class's name (interpreter) | the tag-derived special attribute served instances too | AttributeError, as CPython and the VM |

### Part L — the standard-library modules still missing (`HANDOFF.md` §0z7)

New test: `vm_audit127` (159 checks on both engines; its 143 shared ones under python3.11 - generated from its values by `tools/vm_audit127_spec.py`).

| Symptom | Cause | Fix |
|---|---|---|
| `import doctest` (and `__future__`, sre_parse, sre_compile, sre_constants, pipes, imp, xdrlib, nntplib, asyncore, asynchat, smtpd, pyexpat, pydoc_data, crypt, spwd, nis, ossaudiodev, lib2to3, turtledemo) failed | not written | CPython's modules (3.12's doctest and re internals, 3.11's for the ones later removed), the C ones written for Nython: `src/builtins/nycrypt.cpp` (crypt(3) through libcrypt at run time or Nython's own SHA-512/SHA-256/MD5-crypt, spwd, nis over libnsl), lib/_sre.ny, lib/ossaudiodev.ny over fcntl.ioctl |
| `exec(compile("1 + 2", "<s>", "single"))` printed nothing (both engines) | a "single" code object was compiled as "exec" | it stays "single"; exec rewrites its top-level expression statements (compound statements included) into `_ny_single_display(e)`, which calls `sys.displayhook` (`include/NySingleMode.hpp`) |
| `re._parser` / `import re._compiler` failed | re was one file | lib/re/ is a package; CPython's parser/compiler/constants/casefix loaded on first use (PEP 562 `__getattr__`) |
| `xml.parsers.expat.errors` / `.model` were classes, `import xml.parsers.expat.errors` failed, no `pyexpat` | the parser was written as xml.parsers.expat itself | the parser is lib/pyexpat.ny with module objects `pyexpat.errors` / `pyexpat.model`; xml.parsers.expat is CPython's file over it |
| `help('assert')`, `help('topics')` said there were no topics | no pydoc_data | `tools/gen_pydoc_topics.py` writes lib/pydoc_data from the host python3; pydoc's Helper is CPython 3.12's |
| `mod.__doc__` raised AttributeError, `__doc__` was a NameError in a program (both engines) | modules never got the docstring | an imported module's namespace and the program's globals get it, or None (`module_docstring`; none under -OO) |
| `sys.modules["__main__"].__doc__` was None | `_NyMainModule` set it | a property reading the program's `__doc__` |
| `Klass.Inner.__module__` was "__main__" in an imported module (both engines) | only top-level classes were named `module.Class` | nested classes too (`qualify_module_classes`) |
| `property().__module__`, `range(3).__module__` were "builtins" (both engines) | prelude classes stand for the builtin types | no `__module__` on their instances, as CPython (staticmethod/classmethod keep theirs) |
| VM: `globals()` of a program listed `_NyB_dict` & co | a lazily loaded mirror chunk ran in the program's globals | its names join the base names globals() leaves out |
| VM: `this = self.next; ...; return this` in a `.py` method returned self | `this` is Nython's self in a method | an ordinary name in Python-language source (lexer) |
| `"{0.month}".format(date)` raised AttributeError (interpreter) | a format field's `.attr` read instance fields only | getattr's lookup (class attributes, properties) |
| `inspect.getmodule(f) is mod` was never true | getmodule built a new module from the globals | `sys.modules[f.__module__]` when it is a module |
| `nython -m doctest -o NOSUCH f.py` raised TypeError | argparse's suggestion compared `fuzzy_score`'s None with a number | None skipped: argparse's error, exit status 2 |

New (Nython's): doctest's `+HYPOTHESIS` directive - property checking of an example over generated inputs (`# invariant:`, `# given:`, `# assume:`), counterexamples shrunk on the choice sequence as Hypothesis does and reported in doctest's failure format.

### Round 87, part M — Windows' own modules, venv, nypip (`HANDOFF.md` §0z8)

New test: `vm_audit128` (91 checks; both engines, 56 under python3.11-3.13, 120 under Wine (both engines)).

| Symptom | Cause | Fix |
|---|---|---|
| No `msvcrt`, `winreg`, `winsound` or `_winapi` | - | `lib/*.ny` over `src/builtins/nywin.cpp` (Windows only), CPython's API, errors and audit events |
| No virtual environments: no `venv`, `site` never read a pyvenv.cfg, nothing installed was importable | - | `lib/venv/`, `src/NySite.cpp` at startup (pyvenv.cfg beside / above the unresolved launcher path; site-packages after the standard library on the search path; `site` run only for .pth files / sitecustomize / usercustomize), `sysconfig`'s `posix_venv` / `nt_venv` |
| No way to install a package | - | `lib/nypip/` (`nython -m pip` / `nypip`, `lib/pip/`), `lib/ensurepip/`; a PubGrub resolver with pub's explanations; `nython.lock` for several platforms and `sync` |
| No `importlib.metadata` | - | CPython 3.12's package; the engines' path finder answers `find_distributions` |
| `nython -m pkg` with `from . import x` in pkg/`__main__`: "attempted relative import with no known parent package" (both engines) | the main module had no `__package__` | `nyrt::main_package()`: the package for `pkg/__main__` and `pkg.mod`, as runpy |
| VM: `Version("1.0+abc") > Version("1.0")` False; tuples holding an object whose `__lt__` is true of an equal one ordered wrong, by the operators and by sorted() / min() / max() | lists/tuples compared by asking `<` both ways of every item pair (`cmp_val`); `sort_order` skipped only items identical as values, not equal by `__eq__` | CPython's rule (`seq_order`): the first items unequal by `==` decide, compared with the operator itself; `sort_order` and `cmp_val` skip objects equal by `__eq__` |
| VM: `g.m.__func__(other, x)` raised AttributeError ('method' object has no attribute '__func__'); `self.lookup.cache_clear()` (importlib.metadata) likewise | `vm_call_method` did not look a bound method's members up | it asks `lookup_attr` (as a read does) and calls what it finds |
| Interpreter: `getattr(C, "__subclasses__")`, `C.mro` as a value raised AttributeError (calling them worked) | the read path skipped object's classmethods that only the call path's `findClassMember` routes | read through `findClassMember` and bound to the class |
| PEP 508 markers / Requires-Python evaluated against Python 0.2.1 | `platform.python_version()` is Nython's own version | nypip's marker environment takes the language level from `sys.version_info` |

## Round 86, part J — Python-language source behaves as CPython where Nython is lenient (`HANDOFF.md` §0z4)

Full detail in `HANDOFF.md` §0z. New test: `vm_audit124` (both engines; its shared part under python3).

| Symptom | Cause | Fix |
|---|---|---|
| In a `.py` file `1 is int` / `"a" is str` were True, `"a" + 1` was "a1", `for x in 5` counted, `{"a": 1}.a` was 1, `sum(["a", "b"])` was "0ab", `[3, 1].sort()` gave the list, `true = 3` / `def f(elseif=1)` were syntax errors or the literal | Nython's conveniences applied to Python-language source | `Node::py_src` (NyScope marks Python-rule scopes; `VMCode::py` on the VM) read on each lenient path: CPython's results and messages there, Nython's unchanged in `.ny` code; the lexer leaves the literal spellings and `elseif` names |
| `sorted([1, "a"])` sorted, `max("a", 1)` was "a", `[1, "a"].sort()` worked (both engines, every file) | sorted/min/max/list.sort fell back to type name, then text, for values Python cannot order | CPython's TypeError (`sortLess` / `sort_less`; min/max as CPython's `item < best` / `item > best`) |
| `[1, 2]["0"]` was 1 (interpreter) | a list keeps its items under "0", "1" ...: the dict lookup found them | list/tuple indices other than ints are a TypeError |
| `"a" * "b"` said "unsupported operand type(s) for *"; `[1] + 1` too; `"abc"[1.0]` said "... or slices, not float" on the VM; `a, b = 2` said "'int' object is not subscriptable" | generic messages | CPython's ("can't multiply sequence by non-int of type 'str'", "can only concatenate list (not "int") to list", "string indices must be integers, not 'float'", "cannot unpack non-iterable int object") |
| `list(5)` raised on the interpreter and gave [0..4] on the VM; `iter(5)` the other way round | each engine's own rule | an int is iterable wherever Nython code iterates (both engines), never in Python-language source; `in` and unpacking stay TypeErrors |
| `sorted(os.scandir(d), key=f)` ignored `key` (interpreter) | the iteration's `__next__` called a builtin (len), which took the call's keyword arguments | `iterableBuiltin` iterates under `KwScope(this, nullptr)` |
| `lib/gui.ny`'s table sort compared "" (a missing cell) with numbers | relied on the lenient ordering | a `[rank, number, text]` key |
| 65 Python-language library files spelled `none`/`true`/`false` | written as Nython | rewritten to `None`/`True`/`False` (4,709 tokens, token-aware) |

New: `nython --python-compat-report FILE...` lists the Nython-language constructs whose meaning differs from Python's (concat, int-iter, is-type, dict-attr, literal, sort-value, binding).

## Round 85 — CPython's API measured and filled, Python's binding rule, what native code catches

Full detail in `HANDOFF.md` §0y (part E), §0y2 (part F) and §0y3 (main session). New tests: `vm_audit118` (155), `vm_audit119` (85), `vm_audit120` (19); `tools/api_diff.py --check tools/api_baseline.json` in the sweep.

| Symptom | Cause | Fix |
|---|---|---|
| 1695 of CPython's 9676 public names missing from Nython's modules (os 170/378, socket 79/432, signal 45/69, select 9/32 ...) | never measured | `tools/api_diff.py` (python3.11/3.12 against both engines, a baseline the sweep checks); posix/nt modules, the rest of posixmodule.c (`src/builtins/os_posix.cpp`, prelude chunk "posix"), time's clocks, signal's masks/waits/`set_wakeup_fd`, socket's ancillary data/fd passing/constants, select.epoll, sys's int digit limit and `unraisablehook`, gc.get_objects/referents/referrers, ssl.RAND_*, hashlib.scrypt (RFC 7914), locale's gettext: 94.1% (part E) |
| `subprocess.run(["true"])` took 24.9 ms with 300k objects alive | fork() copies the page tables of a large parent | posix_spawnp where the semantics allow (1.6 ms; `NY_SPAWN_FORK=1` for the old path) |
| `os.pipe()` returned a list; every `namedtuple` class was named `_NT` | native "tuples" were lists; the class name was not set | tuples; the given name |
| `int("1" * 5000)` / `str(10 ** 5000)` worked | no digit limit | CPython 3.11's limit (4300, `sys.set_int_max_str_digits`, `-X int_max_str_digits`, `PYTHONINTMAXSTRDIGITS`) |
| A function in a `.py` file assigning a name the module binds changed the module's variable; `email.utils.parseaddr('"a b"@example.com')` raised "'bool' object is not callable" | Nython's binding rule (a plain assignment rebinds the nearest binding) applied to Python source; `quote = False` in `getdelimited` replaced the module's `quote()` | Python's rule for Python-language source (`.py`, `# nython: python`, code compiled from them, ast trees): a name a function binds is its local, UnboundLocalError; 435 ported library modules marked Python-language (part F) |
| The interpreter kept every exception native code caught and carried on from (a for loop's StopIteration, hasattr's AttributeError, next()'s default ...) alive until 256 more were raised | only a completed except clause forgot its exception (round 84) | `excSwallowed`/`forgetRaised` at each such site |
| A generator closed while paused in an except clause kept that clause's exception alive | the GeneratorExit raised there held it for its `__context__` (`pending_ctx_`) until the next exception was caught | forgetting a flow clears it |
| The StopIteration a generator raises, and an instance thrown into a generator, were never freed (interpreter) | stored in `exc_instance_map_` by address, outside the ring | `rememberRaised` |
| `weakref.ref(gen)`: "cannot create weak reference to 'generator' object" (both engines); `{gen: 1}`: "unhashable type: 'generator'" (interpreter) | not handled | a weak cell kind for generators (VM), GenObject as a target (interpreter); identity keys for generators and lazy iterators |
| `b"a-b".partition(mv)[1]` was a bytes copy | the native result rebuilt every part | the separator object itself (bytes); bytearray copies for bytearray |
| tkinter's `_ny_drive` delivered no input under Wine (vm_audit114) | the Windows CRT never read lines appended to a file that was empty when the stream met EOF | the reader seeks back to its offset after EOF (real-SDL harness and the stub) |
| vm_audit112 failed on Windows | it called `os.writev` (POSIX-only) and expected `<i` for c_int | Windows branches: os.write; `<l` where c_int is c_long (CPython's ctypes) |

## Round 86 — audit events, a language server, HTTP/2

Full detail in `HANDOFF.md` §0z (part G), §0z2 (part H), §0z3 (part I), §0z5 (main session). New tests: `vm_audit121` (109; 89-91 under python3.11-3.13), `vm_audit122` (169, Nython-only), `vm_audit123` (242; 233 under python3), `vm_audit125` (14; 11 under python3).

| Symptom | Cause | Fix |
|---|---|---|
| An audit hook saw exec/compile/import/open/input and a few library modules' events, not the ~190 CPython raises (os.*, socket.*, subprocess.Popen, builtins.id, object.__setattr__ of code attributes, sys._getframe, pickle.find_class ...) | never raised | `tools/gen_audit_events.py` -> `tools/audit_events.json` (CPython's docs, its Lib/ and probes of python3.11-3.13); the events raised with CPython's names and arguments on both engines and in lib/; engine audit points test `nyrt::audit_on()` first and stay quiet for prelude callers; hook-only helpers are the lazily loaded "audit" chunk (part G) |
| `types.FunctionType(code, globals)` failed | not implemented | `_ny_function_new`, CPython 3.12's argument checks and messages |
| `shutil.chown` raised NotImplementedError; `os.makedirs` made no `os.mkdir` events | stubs | CPython's implementations |
| No way to restrict what a program may do | - | `lib/nyaudit.ny`: allow/deny/log policies over event globs and argument patterns (after Miller 2006's object capabilities), `nython --audit-policy FILE`, `--audit-log FILE`, `nython -m nyaudit derive LOG` |
| Only Nython's own IDE could use the parser's analyses | no language server | `nython -m nylsp`: LSP 3.17 over the real parser (`src/builtins/nylsp.cpp`) - diagnostics, completion, hover, signature help, definition/references, scope-correct rename by each file's binding rule, symbols, folding, formatting, semantic tokens, code actions, inlay hints; error recovery by indentation islands (part H) |
| No HTTP/2, no HPACK, no WebSocket compression | not written (CPython has none) | `lib/hpack.ny` (RFC 7541, Appendix C byte for byte), `lib/h2/` (RFC 9113, sans-I/O after the h2 package, asyncio client/server with ALPN, RFC 9218 priorities), `http.client`/`urllib` with `http2=`, `lib/permessage_deflate.ny` (RFC 7692) in lib/websocket.ny, `lib/websocket_asyncio.ny` (part I) |
| A thread using memoryview while another thread loaded its prelude chunk got "object of type 'memoryview' has no len()" (about half the http.client runs) | a lazily loaded chunk was marked loaded before its definitions ran, and the GIL could change hands meanwhile | a thread arriving during a load waits for it with the GIL released (`mirrors_loading_`, both engines) |
| `await websocket_asyncio.connect(...)` deadlocked | an `__await__` returning an unstarted coroutine's own `__await__()` was driven by hand, which cannot wait on another task of the loop | awaited as that coroutine (`_ny_await_iter`) |
| `f"{x}"` printed `none` and ran a file named `x` in the working directory; `f"{lib}"` beside a `lib/` directory hung; on Windows `f"{...}"` hung (vm_audit122 never finished under Wine) | the parser lexed a field's text through `SourceCode(string)`, which takes a *file name* and reads the string as a file when it names one (Win32 makes `...` the current directory); a stream that failed to open never reached eof | every text caller uses `SourceCode::from_text` (f-string fields, the prelude and mirror chunks on both engines, lang_eval, the editor's text services); the constructor takes regular files only; the reader stops on a failed stream (main session) |
| Windows: `os.read(0, n)` gave "\n" for "\r\n" and `os.write(1, b)` wrote "\r\r\n" for "\r\n"; nylsp could not read its client's headers | the CRT's text mode on the standard descriptors (CPython sets them binary at startup) | `RawStdFd`: fds 0-2 binary for a raw read or write (main session) |
| Windows: nylsp never answered | `select()` on stdin (sockets only there) | a reader thread and a queue (main session) |
| Windows: `subprocess.run(..., capture_output=True).stdout` had "\n" where the child wrote "\r\n" | the process layer translated every capture's line ends (round 77, for os_exec and the IDE) | `os_spawn`/`os_run(raw_output=True)` from subprocess and asyncio; text mode translates in lib/subprocess.ny (main session) |
| Windows: vm_audit122 never finished; vm_audit121's child stopped halfway | the `f"{...}"` hang above, nylsp's stdin, the test's `file://Z:\\...` URIs; `os.kill(pid, 0)` is TerminateProcess there | fixed above; the tests write file URIs as clients do and skip the calls Windows does not have (main session) |
| Windows: a nyaudit rule `deny open path=/etc/*` never matched, and a policy derived from a log denied the program's own files | the argument was made absolute (`Z:\\etc\\x`) and the pattern not; a drive-letter pattern was not a path pattern | both case-folded and absolute (`os.path.normcase`); drive-letter and UNC patterns are paths (main session) |
| Windows: vm_audit105's `@fix` check failed | it wrote the fixture in text mode ("\r\n" there) and read it back raw (`read_file`) | read back in text mode (main session) |
| vm_audit121's installed-policy check made `/etc/nyaudit_121_never` on the host when the rule did not match (under Wine) | the check opened a file in /etc for writing | a directory of the test's own (main session) |

## Round 84, part 0 — the semantic gaps rounds 82-83 found

Full detail in `HANDOFF.md` §0w. New test: `vm_audit116` (34 checks; both engines and python3).

| Symptom | Cause | Fix |
|---|---|---|
| `sys.nosuch` said "'dict' object has no attribute" (both engines) | a module is a namespace map and the message named the map's type | "module 'sys' has no attribute 'nosuch'" (`attributeErrorText` / `attr_error_text`) |
| Interpreter: `{}.append(x)` turned the dict into `[, x]` | `callMethod`'s generic list/set method block took any container | a plain dict raises AttributeError for the list and set methods |
| `e.__str__()`, `ValueError.__init__`, `getattr(e, "__repr__")` raised AttributeError (both engines) | the engines supply BaseException's methods only when calling them through a class | the prelude's `_NyExcExtra` over `_ny_exc_init/_ny_exc_str/_ny_exc_repr`, read where the class lookup fails |
| `p.__module__`, `p.__weakref__` raised AttributeError (both engines) | read only on classes | an instance's class's `__module__`; `__weakref__` None |
| `len.__doc__`, `int.__doc__`, `str.upper.__doc__` raised; `ValueError.__doc__`, `range.__doc__` were None | no docstrings for builtins | CPython's, from `lib/_nydocs.ny` (generated) |
| `range.__module__`, `property.__module__` were `__main__` | prelude classes were taken for the program's | `builtins` (`nyrt::is_python_builtin_class`) |
| Interpreter: `math.__name__` raised AttributeError | the math namespace had no `__name__` | set |
| `sys.exc_info()` in a finally run by an exception was (None, None, None); an exception raised there had no `__context__` (both engines) | only except clauses registered the exception being handled | the finally body registers it too (interpreter `run_finally_exc`, VM `FIN_EXC_OF` + `fin_held`) |
| `[a for a, b in [(1, 2, 3)]]` gave `[1]`; `[(1,)]` bound b to None (both engines) | comprehension targets were unpacked laxly | `forUnpackParts` / strict `UNPACK_SEQ`: CPython's ValueError |
| `[b for a, *b in xs]` was a SyntaxError (both engines) | comprehension targets had no starred form | `Parser::starTargetSpec` + the prelude's `_ny_star_iter` |
| No `sys.audit` / `sys.addaudithook` | - | PEP 578 hooks; exec/compile/import/open/builtins.input events |
| VM: a comprehension's targets (`__cN_x`) stayed bound - the last item alive, class attributes in a class body | kept for lambdas made in the element | deleted unless the comprehension made a function or class |
| `print(True)` printed `true` in a `.py` program | one spelling for every program | Python's spelling for Python source (`nypy::python_spelling`) |
## Round 84, part A — memoryview and the buffer protocol, bytes % args

Full detail in `HANDOFF.md` §0x. New test: `vm_audit112` (135 checks; both engines; python3.12, 132 under 3.11 which has no PEP 688).

| Symptom | Cause | Fix |
|---|---|---|
| `memoryview` did not exist (both engines); libraries worked around it with copies | - | CPython's memoryobject.c in Nython over native memory (`_mv_*` natives, `src/builtins/nybuffer.cpp`): casts, N-dim shapes and strides, every native format, slicing and slice assignment, ==/hash, release/`with`, CPython's messages; loaded on first use (the prelude chunk `"buffer"`) |
| No buffer protocol: array, mmap, ctypes, shared memory, PickleBuffer and a program's classes could not be viewed | - | `__buffer__` / `__release_buffer__` (PEP 688); bytes/bytearray export natively |
| An exported bytearray could be resized under its views | no export count | `BufferError: Existing exports of data: object cannot be re-sized` (both engines; array, mmap, BytesIO.getbuffer, SharedMemory alike); same-size writes go in place |
| struct/zlib/hashlib/io/sockets/os ... refused a memoryview or array | bytes-like meant bytes/bytearray | every bytes-like argument takes a buffer; `readinto`/`recv_into` write into the buffer's memory |
| `b"%d" % 5` raised TypeError (both engines) | no PEP 461 | `bytes % args` / `bytearray % args` with CPython's conversions and errors |
| array.array stored Nython values | - | native C values in a bytearray (its buffer) |

## Round 84, part B — the Unicode database, Unicode-correct str, the CJK codecs

Full detail in `HANDOFF.md` §0x2. New test: `vm_audit113` (389 checks, 380 shared with python3.11; generated by `tools/vm_audit113_spec.py`); `tools/check_cjk_codecs.py` compares every CJK codec with python3 (10,232 digests, 0 differ).

| Symptom | Cause | Fix |
|---|---|---|
| `unicodedata` had names only | no character database | the whole module over Unicode 14.0.0 tables generated from python3's (`NyUniData`): every property, decimal/digit/numeric, normalize/is_normalized, `ucd_3_2_0`, aliases and named sequences |
| `"ß".upper()`, `"ﬁ".upper()`, final sigma, `casefold`, titlecase letters wrong (both engines) | simple one-to-one case maps | full case mapping with SpecialCasing (`NyStr.hpp`) |
| `isdecimal`/`isdigit`/`isnumeric` all behaved as isdigit; `isidentifier`, `split`/`strip` whitespace, `splitlines` boundaries ASCII-only | - | CPython's definitions |
| `int("١٢٣")`, `float("１.５")` raised | ASCII digits only | Unicode digits and spaces (`nypy::uni_to_ascii`) |
| Non-ASCII identifiers were not normalized | - | PEP 3131: NFKC; a Python-mode file gets CPython's "invalid character" SyntaxError |
| No CJK codecs (big5, gbk, gb18030, shift_jis, euc_jp, iso2022_*, euc_kr ... 24 in all) | - | CPython's cjkcodecs/multibytecodec ported (`nycjk.cpp`), byte-identical, every error handler, incremental and stream use |
| No utf-7; idna's nameprep only lower-cased | - | native utf-7; RFC 3491 nameprep; mbcs/oem/code_page_* on Windows |
| Fuzzy search missed "résumé" for "resume" | exact code points | accent/case/width-insensitive keys (NFKD without marks, case-folded) |

## Round 84, part C — tkinter, ttk and turtle over Nython's own GUI backend

Full detail in `HANDOFF.md` §0x3. New test: `vm_audit114` (215 checks; both engines).

| Symptom | Cause | Fix |
|---|---|---|
| `import tkinter` / `turtle` failed | no Tcl/Tk | Tk written in Nython over the `gui_*` natives (`lib/_tkinter/`), CPython's tkinter package and turtle.py over it |
| `abs(v)` of a tuple subclass with `__abs__` (turtle's Vec2D) raised TypeError (both engines) | the builtin got the payload, not the object | a builtin subclass's own `__abs__`/`__round__` is called |
| Interpreter: a caught exception kept every frame it passed through alive (a PhotoImage outlived its last reference) | the 256-entry exception ring held it after its clause | forgotten when the clause ends or `with` suppresses it (`forgetRaised`) |

## Round 84, part D — curses without ncurses, and a VT/xterm emulator

Full detail in `HANDOFF.md` §0x4. New test: `vm_audit115` (611 checks; both engines; 585 under python3.11 with ncurses 6.4).

| Symptom | Cause | Fix |
|---|---|---|
| `import curses` failed | no ncurses binding | `src/builtins/nycurses.cpp`: terminfo, tparm, ncurses' screen model and update algorithm (hashmap/hardscroll/mvcur), input and mouse, SIGWINCH; `lib/_curses.ny`, `_curses_panel`, `lib/curses/` |
| Interpreter: after `import curses.has_key`, `curses.has_key` was the function, not the submodule | `Object::set` never overwrites an existing name | the submodule is bound, as CPython (the VM already did) |

## Round 84 — C-implemented functions as builtins, PEP 562, PEP 701, the gaps the round's agents found

Full detail in `HANDOFF.md` §0w2. New test: `vm_audit117` (33 checks; both engines; python3.12, 32 under 3.11).

| Symptom | Cause | Fix |
|---|---|---|
| `class C: now = time.time` then `C().now()` passed the instance (operator.add, heapq.heappush ... alike); `type(time.time)` was staticmethod | CPython's C functions are Nython functions here, and functions bind | the functions CPython implements in C are made builtins when their module has run (`NyBuiltinFns.hpp`, `_ny_seal_cmodule`) |
| `math.sqrt.__name__` was `math_sqrt`, `__module__` builtins; `sys.getrefcount` was `_ny_getrefcount` | natives named by their builtin tag | `nyrt::builtin_public`: the module's names, `__self__` the module |
| A module's `__getattr__` / `__dir__` were never called (both engines) | no PEP 562 | read misses, method calls, from-imports and `__all__` ask it; `dir(m)` uses `__dir__` |
| `int(obj)` with only `__index__` / `__trunc__` raised TypeError; `float(2**1100)` was inf | - | CPython's fallbacks; OverflowError "int too large to convert to float" |
| "cannot import name 'x' from 'm'" had no location | - | " (file)" / " (unknown location)", as CPython |
| A program run from inside another checkout imported that checkout's library modules (both engines) | the importer's ancestors (and their lib/) were searched before the installation's lib/ | the installation's lib/ first |
| Interpreter: an unbound name read as `undefined` when any method or nested function had that name (a pdb check broke after an unrelated merge) | `knownName` counted every function value's name | only top-level functions and classes; hints never suggest the name itself |
| `f"{", ".join(xs)}"`, `f"{d["k"]}"` were SyntaxErrors (both engines) | the lexer ended an f-string at its first matching quote | PEP 701: fields copied as written (nested strings, nested f-strings, comments, multi-line fields) |
| `sys.modules` had no "builtins"; VM `math.floor` printed `<native>` | the prelude's `_ny_builtins_module` did not exist; an unnamed wrapper | added; the wrapper carries the native's tag |

## Round 84 — ctypes structures by value everywhere, and the Windows gaps round 83 left

Full detail in `HANDOFF.md` §0w1. `vm_audit111` has 55 checks (both engines; python3; under Wine 64-bit without libffi).

| Symptom | Cause | Fix |
|---|---|---|
| Without libffi, a C function taking or returning a structure by value raised "structures by value and long double need libffi" (every platform), and so did a callback taking one | the built-in caller knew scalars only | each ABI's rule: SysV eightbyte classes (registers, stack words, two-register or hidden-pointer results), AAPCS64 composites and x8 results, Win64 1/2/4/8-byte integers and references, i686 stack words and EDX:EAX results |
| Windows without libffi: every `CFUNCTYPE` / `WINFUNCTYPE` callback raised "callbacks need libffi on this platform" | the trampoline pools existed for SysV x86-64 and AArch64 only, whose separate register files let one shape read any signature | Win64 trampolines per float mask of the first four arguments (which register file each argument is in); i686 cdecl pools and stdcall trampolines per argument word count (the callee pops them) |
| Windows: `nython app.pyz` ended in RecursionError | zipimporter's hook imported `os.path` lazily, which asked the hook again for the same entry | `_ny_path_hooks_spec` caches "no finder" while the hooks run (removed if one raises) |
| `lzma.decompress(garbage)` said "Corrupt input data" without liblzma | the native .lzma decoder took any header | liblzma's checks: "Input format not supported by decoder" |
| Windows: `faulthandler._sigsegv()` returned and the process exited 0 | the CRT's SIGSEGV handler returns | raised again until the previous handler ends the process, as CPython |
| Windows: mmap errors read "[WinError N] ... failed" | no message text | `FormatMessage`'s text |
| Windows: `hasattr(socket, "AF_UNIX")` was True (None), and libraries took the Unix branch | the constant was always defined | defined only where the platform has it; readers use `getattr` |

## Round 83, part A — Python's language-tooling modules over Nython's own parser and VM

Full detail in `HANDOFF.md` §0v2. New test: `vm_audit108` (generated by `tools/gen_vm_audit108.py` from CPython 3.12's values; passes on both engines, with `NY_ASTSPEC=0` / `NY_QUICKEN=0`, under python3.12 and python3.11).

| Symptom | Cause | Fix |
|---|---|---|
| `import ast` / `tokenize` / `dis` / `symtable` / `marshal` / `pydoc` ... failed | no modules | lib/: ast (the real parser's tree through `_ny_ast`), token, tokenize, symtable, dis, opcode, marshal, pickletools, pydoc, pyclbr, tabnanny, py_compile, compileall, modulefinder, this, antigravity |
| A docstring or a multi-line string statement reported its last line (tracebacks, line events, `--trace`) | `Lexer::make_token` kept a token spanning lines at the position where it ends | string literals are located where they start; every token records its end (`Token::end_row/end_col`) |
| Interpreter: a bound method stored in a class (`repr = _repr_instance.repr` in a class body) was bound again to the instance it was read through | `makeBoundMethod` / `invokeMember` treated a bound method as a plain function of the class | a bound method stays bound to its own instance |
| `x is object` (or `list`, `str` ...) when `object` is a parameter or local: always true | `is` with a bare builtin type word is Nython's type test, whatever the name held | a type word naming something other than the builtin is that value: identity (both engines; `COMPARE_IS_TYPE` arg 2 on the VM) |
| `float.fromhex('0.8')` was 0.8 (both engines) | `strtod` reads hex only after `0x` | CPython's grammar (`nypy::float_fromhex`): optional sign and `0x`, `p` exponent, inf/nan, CPython's errors |
| Interpreter: `repr()` of a module made by `inspect.getmodule` replaced the program's global `f` with that module's `__file__` | `_NyModuleType.__repr__` (prelude) assigned `f` without `var`, and a prelude function's plain assignment rebinds a program global of that name | `var f` |
| `compile(5, ...)`: "... bytes or code object" | eval/exec's message | compile's own: "... bytes or AST object" |
| `importlib.machinery.PathFinder.find_spec(name, path)` found no `.py` module and read `''` as the root | `.ny` candidates only; `''` joined as a prefix | `.ny` in every entry, then `.py`, then namespace packages; `''` is the current directory |
