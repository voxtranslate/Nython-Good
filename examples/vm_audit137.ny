# nython: python
# examples/vm_audit137.ny - round 91, part 4: sys.monitoring (PEP 669) over the engines' tracing, and
# calendar's Month / Day enums (3.12). Python-language source: the monitoring checks pass under
# python3.12 too (only the events Nython can raise are asserted: PY_START, PY_RETURN, LINE, RAISE,
# CALL and C_RETURN, DISABLE, local events).
import sys, calendar

mon = sys.monitoring

passed = 0
failed = 0


def check(name, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("FAIL %s %s" % (name, detail))


def raises(exc, fn, *a):
    try:
        fn(*a)
    except exc:
        return True
    except Exception:
        return False
    return False


E = mon.events
check("event values", [E.PY_START, E.PY_RESUME, E.PY_RETURN, E.PY_YIELD, E.CALL, E.LINE, E.INSTRUCTION, E.JUMP,
                       E.BRANCH, E.STOP_ITERATION, E.RAISE, E.EXCEPTION_HANDLED, E.PY_UNWIND, E.PY_THROW,
                       E.RERAISE, E.C_RETURN, E.C_RAISE] == [1 << i for i in range(17)] and E.NO_EVENTS == 0)
check("tool ids", [mon.DEBUGGER_ID, mon.COVERAGE_ID, mon.PROFILER_ID, mon.OPTIMIZER_ID] == [0, 1, 2, 5])
check("DISABLE / MISSING", mon.DISABLE is not mon.MISSING and mon.DISABLE is not None)

# -- tools -----------------------------------------------------------------------------
T = mon.PROFILER_ID
check("tool starts free", mon.get_tool(T) is None)
mon.use_tool_id(T, "audit")
check("get_tool", mon.get_tool(T) == "audit")
check("a used tool cannot be taken again", raises(ValueError, mon.use_tool_id, T, "other"))
check("invalid tool id", raises(ValueError, mon.use_tool_id, 6, "x") and raises(ValueError, mon.get_events, -1))
check("set_events needs an active tool", raises(ValueError, mon.set_events, 3, E.LINE))
check("get_events starts empty", mon.get_events(T) == 0)

# -- PY_START / PY_RETURN / CALL ---------------------------------------------------------------
log = []


def start(code, offset):
    if code.co_name in ("work", "inner"):
        log.append(("start", code.co_name))


def ret(code, offset, value):
    if code.co_name in ("work", "inner"):
        log.append(("return", code.co_name, value))


def work(n):
    return inner(n) + 1


def inner(n):
    return n * 2


check("register_callback returns the previous one", mon.register_callback(T, E.PY_START, start) is None
      and mon.register_callback(T, E.PY_START, start) is start)
mon.register_callback(T, E.PY_RETURN, ret)
mon.set_events(T, E.PY_START | E.PY_RETURN)
check("get_events", mon.get_events(T) == E.PY_START | E.PY_RETURN)
r = work(5)
mon.set_events(T, 0)
check("the program still computes", r == 11)
check("PY_START and PY_RETURN in call order", log == [("start", "work"), ("start", "inner"), ("return", "inner", 10), ("return", "work", 11)], log)
del log[:]
work(1)
check("no events once set_events(0)", log == [])
check("one event per register call", raises(ValueError, mon.register_callback, T, E.PY_START | E.PY_RETURN, start))

# -- LINE and DISABLE --------------------------------------------------------------------------------
lines = []


def on_line(code, line):
    if code.co_name == "looper":
        lines.append(line)


def looper():
    total = 0
    for i in range(3):
        total += i
    return total


mon.register_callback(T, E.LINE, on_line)
mon.set_events(T, E.LINE)
looper()
mon.set_events(T, 0)
base = looper.__code__.co_firstlineno
check("LINE events for every executed line", lines.count(base + 1) == 1 and lines.count(base + 3) == 3 and base + 4 in lines, lines)

dis_lines = []


def on_line_disable(code, line):
    if code.co_name == "looper":
        dis_lines.append(line)
        return mon.DISABLE


mon.register_callback(T, E.LINE, on_line_disable)
mon.set_events(T, E.LINE)
looper()
first_run = len(dis_lines)
looper()
mon.set_events(T, 0)
check("DISABLE: a disabled line stays off in later calls", first_run >= 3 and len(dis_lines) == first_run, (first_run, dis_lines))
check("DISABLE: fewer events than executed lines (the loop line repeats)", first_run < 7, first_run)
mon.restart_events()
del dis_lines[:]
mon.set_events(T, E.LINE)
looper()
mon.set_events(T, 0)
check("restart_events re-enables", len(dis_lines) >= 3, dis_lines)

# -- RAISE ---------------------------------------------------------------------------------------------
raised = []


def on_raise(code, offset, exc):
    if code.co_name == "boom":
        raised.append(type(exc).__name__)


def boom():
    raise KeyError("k")


mon.register_callback(T, E.RAISE, on_raise)
mon.set_events(T, E.RAISE)
try:
    boom()
except KeyError:
    pass
mon.set_events(T, 0)
check("RAISE", raised == ["KeyError"], raised)

# -- CALL and C_RETURN ------------------------------------------------------------------------------------
calls = []


def on_call(code, offset, callable_, arg0):
    if code.co_name == "caller" and callable_ is len:
        calls.append("len")


def caller():
    return len([1, 2, 3])


mon.register_callback(T, E.CALL, on_call)
mon.set_events(T, E.CALL)
caller()
mon.set_events(T, 0)
check("CALL of a builtin", calls == ["len"], calls)

# -- local events ----------------------------------------------------------------------------------------------
local = []


def on_local(code, offset):
    local.append(code.co_name)


mon.register_callback(T, E.PY_START, on_local)
mon.set_local_events(T, inner.__code__, E.PY_START)
check("get_local_events", mon.get_local_events(T, inner.__code__) == E.PY_START)
work(2)
mon.set_local_events(T, inner.__code__, 0)
check("local events fire only for that code", [n for n in local if n in ("work", "inner")] == ["inner"], local)

# -- a callback's own calls are not monitored ----------------------------------------------------------------------
depth = []


def chatty(code, offset):
    depth.append(code.co_name)
    inner(1)


mon.register_callback(T, E.PY_START, chatty)
mon.set_events(T, E.PY_START)
inner(1)
mon.set_events(T, 0)
check("no recursion through a callback's own calls", depth.count("inner") == 1, depth)

# -- clearing -----------------------------------------------------------------------------------------------------------
mon.set_events(T, 0)
if hasattr(mon, "clear_tool_id"):   # 3.13's; Nython has it too
    mon.clear_tool_id(T)
    check("clear_tool_id", mon.get_events(T) == 0 and mon.register_callback(T, E.PY_START, start) is None)
mon.free_tool_id(T)
check("free_tool_id", mon.get_tool(T) is None)

# -- calendar (3.12) ------------------------------------------------------------------------------------------------------
check("Month and Day", calendar.Month.JANUARY == 1 and calendar.Day.SUNDAY == 6 and int(calendar.Month.MAY) == 5)
check("module constants are members", calendar.JANUARY is calendar.Month.JANUARY and calendar.MONDAY is calendar.Day.MONDAY)
check("repr", repr(calendar.JANUARY) == "calendar.JANUARY" and repr(calendar.FRIDAY) == "calendar.FRIDAY")
check("arithmetic", calendar.JANUARY + 1 == 2 and calendar.monthrange(2024, calendar.FEBRUARY) == (calendar.THURSDAY, 29))
check("weekday gives a Day", isinstance(calendar.weekday(2024, 3, 15), calendar.Day) and calendar.weekday(2024, 3, 15) == calendar.FRIDAY)

print("Results: %d passed, %d failed" % (passed, failed))
if failed:
    print("=== VM_AUDIT137 FAILED ===")
else:
    print("=== VM_AUDIT137 PASSED ===")
