# nython: module    (import it by name: it runs in a module scope of its own)
# nython: python    (Python's binding rule: a name a function binds is its local - round 85)
# lib/_sysmonitoring.ny - sys.monitoring (PEP 669, Python 3.12), round 91 part 4.
#
# CPython 3.12's monitoring API: up to six tools (ids 0-5) each choose events
# and register callbacks per event; one tool's callback may answer DISABLE to
# switch that location off until restart_events().  Here it sits on the
# engines' own tracing (sys.settrace / sys.setprofile, round 79: CPython's
# events in CPython's order), chained to whatever tracer the program has:
#
#   PY_START / PY_RESUME / PY_RETURN / PY_YIELD   <- call, return (profile)
#   CALL / C_RETURN / C_RAISE                     <- c_call, c_return, c_exception
#   LINE                                          <- line (trace)
#   RAISE / PY_UNWIND / EXCEPTION_HANDLED /
#   STOP_ITERATION / RERAISE / PY_THROW           <- exception (trace)
#
# What it cannot do: INSTRUCTION, JUMP and BRANCH need the VM's bytecode
# (they may be set and never fire); a generator's yield is a PY_RETURN with
# the yielded value (the engines' profile hook does not tell them apart); a
# Python callee's CALL event is looked up (callable found by its code object
# in the caller's scopes) and may carry MISSING.  Setting events costs what
# sys.settrace costs.  The module is imported as sys.monitoring on first use.

import sys
import threading


class _Events:
    NO_EVENTS = 0
    PY_START = 1 << 0
    PY_RESUME = 1 << 1
    PY_RETURN = 1 << 2
    PY_YIELD = 1 << 3
    CALL = 1 << 4
    LINE = 1 << 5
    INSTRUCTION = 1 << 6
    JUMP = 1 << 7
    BRANCH = 1 << 8
    STOP_ITERATION = 1 << 9
    RAISE = 1 << 10
    EXCEPTION_HANDLED = 1 << 11
    PY_UNWIND = 1 << 12
    PY_THROW = 1 << 13
    RERAISE = 1 << 14
    C_RETURN = 1 << 15
    C_RAISE = 1 << 16


events = _Events()

DEBUGGER_ID = 0
COVERAGE_ID = 1
PROFILER_ID = 2
OPTIMIZER_ID = 5


class _Sentinel:
    def __init__(self, name):
        self._name = name

    def __repr__(self):
        return "<sys.monitoring." + self._name + ">"


DISABLE = _Sentinel("DISABLE")
MISSING = _Sentinel("MISSING")

_NAMES = ["PY_START", "PY_RESUME", "PY_RETURN", "PY_YIELD", "CALL", "LINE", "INSTRUCTION", "JUMP", "BRANCH",
          "STOP_ITERATION", "RAISE", "EXCEPTION_HANDLED", "PY_UNWIND", "PY_THROW", "RERAISE", "C_RETURN", "C_RAISE"]
_ALL = (1 << 17) - 1
_LOCAL_OK = events.PY_START | events.PY_RESUME | events.PY_RETURN | events.PY_YIELD | events.CALL | events.LINE | \
    events.INSTRUCTION | events.JUMP | events.BRANCH | events.STOP_ITERATION | events.RAISE | events.EXCEPTION_HANDLED | \
    events.PY_UNWIND | events.PY_THROW | events.RERAISE | events.C_RETURN | events.C_RAISE

_tool_names = [None] * 6
_tool_events = [0] * 6
_callbacks = [[None] * 17 for i in range(6)]
_local_events = {}         # (tool, code) -> events
_disabled = set()          # (event bit, code, line or offset)
_installed = [False]
_prev = [None, None]       # the program's own trace / profile function
_lock = threading.RLock()
_local = threading.local()   # .busy: a callback is running (its own calls are not monitored)


def _check_tool(tool_id):
    if not isinstance(tool_id, int):
        raise TypeError("an integer is required (got type " + type(tool_id).__name__ + ")")
    if tool_id < 0 or tool_id > 5:
        raise ValueError("invalid tool " + str(tool_id) + " (must be between 0 and 5)")


def _check_active(tool_id):
    _check_tool(tool_id)
    if _tool_names[tool_id] is None:
        raise ValueError("tool " + str(tool_id) + " is not in use")


def use_tool_id(tool_id, name):
    _check_tool(tool_id)
    if not isinstance(name, str):
        raise ValueError("tool name must be a str")
    if _tool_names[tool_id] is not None:
        raise ValueError("tool " + str(tool_id) + " is already in use")
    _tool_names[tool_id] = name


def free_tool_id(tool_id):
    _check_tool(tool_id)
    if _tool_names[tool_id] is not None:
        clear_tool_id(tool_id)
    _tool_names[tool_id] = None


def clear_tool_id(tool_id):
    _check_tool(tool_id)
    if _tool_names[tool_id] is not None:
        _tool_events[tool_id] = 0
        for i in range(17):
            _callbacks[tool_id][i] = None
        for k in [k for k in _local_events if k[0] == tool_id]:
            del _local_events[k]
        _refresh()


def get_tool(tool_id):
    _check_tool(tool_id)
    return _tool_names[tool_id]


def _bit_index(event):
    if not isinstance(event, int):
        raise TypeError("an integer is required")
    if event <= 0 or event & (event - 1) != 0 or event > events.C_RAISE:
        raise ValueError("The callback can only be set for one event at a time")
    return event.bit_length() - 1


def register_callback(tool_id, event, func):
    _check_tool(tool_id)
    i = _bit_index(event)
    old = _callbacks[tool_id][i]
    _callbacks[tool_id][i] = func
    return old


def get_events(tool_id):
    _check_tool(tool_id)
    return _tool_events[tool_id]


def set_events(tool_id, event_set):
    _check_active(tool_id)
    if not isinstance(event_set, int):
        raise TypeError("an integer is required")
    if event_set < 0 or event_set > _ALL:
        raise ValueError("invalid event set 0x%x" % event_set)
    _tool_events[tool_id] = event_set
    _refresh()


def get_local_events(tool_id, code):
    _check_tool(tool_id)
    return _local_events.get((tool_id, code), 0)


def set_local_events(tool_id, code, event_set):
    _check_active(tool_id)
    if event_set < 0 or event_set > _LOCAL_OK:
        raise ValueError("invalid local event set 0x%x" % event_set)
    if event_set:
        _local_events[(tool_id, code)] = event_set
    else:
        _local_events.pop((tool_id, code), None)
    _refresh()


def restart_events():
    _disabled.clear()


def _wanted():
    w = 0
    for t in _tool_events:
        w |= t
    for ev in _local_events.values():
        w |= ev
    return w


def _tools_for(bit, code):
    out = []
    for t in range(6):
        cb = _callbacks[t][bit.bit_length() - 1]
        if cb is None:
            continue
        if _tool_events[t] & bit or _local_events.get((t, code), 0) & bit:
            out.append((t, cb))
    return out


def _fire(bit, code, key, *args):
    """Calls every tool's callback for `bit` (lowest tool id first); a callback
    answering DISABLE turns this location off for every tool (CPython: for that
    tool; one table here)."""
    if (bit, code, key) in _disabled or getattr(_local, "busy", False):
        return
    _local.busy = True
    try:
        for t, cb in _tools_for(bit, code):
            r = cb(code, *args)
            if r is DISABLE:
                _disabled.add((bit, code, key))
    finally:
        _local.busy = False


def _is_internal(code):
    f = code.co_filename
    return f.endswith("_sysmonitoring.ny")


def _callable_for(code, frame):
    back = frame.f_back
    while back is not None:
        for scope in (back.f_locals, back.f_globals):
            for v in list(scope.values())[-64:]:
                if getattr(v, "__code__", None) is code:
                    return v
        break
    return MISSING


def _off(frame):
    return getattr(frame, "f_lasti", 0) or 0


def _profile(frame, event, arg):
    if getattr(_local, "busy", False):
        return
    w = _wanted()
    code = frame.f_code
    if event == "call":
        if not _is_internal(code):
            if w & events.PY_START:
                _fire(events.PY_START, code, 0, _off(frame))
            if w & events.CALL and frame.f_back is not None:
                caller = frame.f_back.f_code
                if not _is_internal(caller):
                    _fire(events.CALL, caller, _off(frame.f_back), _off(frame.f_back), _callable_for(code, frame), MISSING)
    elif event == "return":
        if not _is_internal(code) and w & events.PY_RETURN:
            _fire(events.PY_RETURN, code, _off(frame), _off(frame), arg)
    elif event == "c_call":
        if w & events.CALL and not _is_internal(code):
            _fire(events.CALL, code, _off(frame), _off(frame), arg, MISSING)
    elif event == "c_return":
        if w & events.C_RETURN and not _is_internal(code):
            _fire(events.C_RETURN, code, _off(frame), _off(frame), arg, MISSING)
    elif event == "c_exception":
        if w & events.C_RAISE and not _is_internal(code):
            _fire(events.C_RAISE, code, _off(frame), _off(frame), arg, MISSING)
    p = _prev[1]
    if p is not None:
        p(frame, event, arg)


def _trace(frame, event, arg):
    code = frame.f_code
    if not _is_internal(code) and not getattr(_local, "busy", False):
        w = _wanted()
        if event == "line":
            if w & events.LINE:
                _fire(events.LINE, code, frame.f_lineno, frame.f_lineno)
        elif event == "exception":
            if w & (events.RAISE | events.PY_UNWIND):
                exc = arg[1]
                if w & events.RAISE:
                    _fire(events.RAISE, code, _off(frame), _off(frame), exc)
                if w & events.STOP_ITERATION and isinstance(exc, StopIteration):
                    _fire(events.STOP_ITERATION, code, _off(frame), _off(frame), exc)
    p = _prev[0]
    if p is not None:
        r = p(frame, event, arg)
        if r is not None and r is not _trace:
            frame.f_trace = r
    frame.f_trace = _trace
    return _trace


def _refresh():
    with _lock:
        w = _wanted()
        if w and not _installed[0]:
            _prev[0] = sys.gettrace()
            _prev[1] = sys.getprofile()
            sys.setprofile(_profile)
            sys.settrace(_trace)
            threading.setprofile(_profile)
            threading.settrace(_trace)
            f = sys._getframe(2) if hasattr(sys, "_getframe") else None
            while f is not None:
                f.f_trace = _trace
                f = f.f_back
            _installed[0] = True
        elif not w and _installed[0]:
            sys.setprofile(_prev[1])
            sys.settrace(_prev[0])
            threading.setprofile(_prev[1])
            threading.settrace(_prev[0])
            _installed[0] = False
