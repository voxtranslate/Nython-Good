// NyPreludePositions.cpp - the positions part of the prelude (round 88).
//
// What reads and draws source positions (PEP 626 / PEP 657): code objects'
// co_positions() / co_lines() / co_linetable from the engines' location
// tables (_ny_code_lt, decoded by _ny_lt_decode - CPython 3.12's
// co_linetable format), the interpreter's f_lasti / tb_lasti, a traceback
// entry's position, the marker lines under its source line (CPython's C
// printer's rules, Python/traceback.c), and Nython's operand values under
// them (-X ny_tb_values).
//
// The traceback object (_NyTraceback in NyPrelude.hpp) keeps an entry's line
// and position in one int, _ny_ln (a fifth attribute would take the
// instance's fields out of their inline chunk): the line; on the
// interpreter the packed span of the node that raised (line << 32 | (end
// line - line) << 24 | col << 12 | end col, as _ny_span_tuple reads it - its
// instruction is found when tb_lasti is first read); on the VM
// -((lasti + 1) << 32 | line). The interpreter's frames give f_lasti as
// -(line + 2): the first instruction of the line in the code as the VM
// compiles it.
//
// Loaded as the mirror chunk "positions" (builtin_mirror_chunk) by the
// stubs in the startup prelude (code objects' members, tb_lasti, f_lasti,
// _ny_tb_values_text, and the engines' report of an uncaught exception and
// sys.excepthook - _ny_format_uncaught, _ny_excepthook, _ny_format_exc): only
// a program that
// prints a traceback or asks for positions parses it (it cost ~9% of
// `-c pass` in the startup prelude). A unit of its own: editing it rebuilds
// one file. Prelude rule: locals are declared with var.
#include <string>

namespace nyrt {

const char* prelude_positions_source() {
    return R"NYPOSPRELUDE(
# ── code objects (_NyCode, _NyFuncCode, _NyCodeInfo) ───────────────────────
def _ny_co_table(c):
    # [co_linetable, first line]: a function's / frame's code by its
    # identity, a compile() result's by its source
    var t = c._ny_lt
    if t is None:
        var ident = getattr(c, "_ny_ident", None)
        if ident is not None:
            t = _ny_code_lt(ident)
        elif isinstance(getattr(c, "source", None), str):
            t = _ny_code_lt(None, c.source, c.co_filename)
        if t is None:
            t = [b"", c.co_firstlineno]
        c._ny_lt = t
    return t

def _ny_co_positions(c):
    var t = _ny_co_table(c)
    return iter([tuple(p) for p in _ny_lt_decode(t[0], t[1], 0)])

def _ny_co_lines(c):
    var t = _ny_co_table(c)
    return iter([tuple(p) for p in _ny_lt_decode(t[0], t[1], 1)])

def _ny_co_linetable(c):
    return _ny_co_table(c)[0]

def _ny_f_lasti_interp(fr, ln):
    # the interpreter's f_lasti: the first instruction of line `ln` in the
    # code as the VM compiles it
    try:
        for r in _ny_co_lines(_ny_code_of(fr._ny_info)):
            if r[2] == ln:
                return r[0]
    except BaseException:
        pass
    return -1

def _ny_tb_lasti(tb):
    # a traceback entry's tb_lasti from its _ny_ln: the VM's instruction, or
    # the interpreter's - the one located at the span of the node that raised
    var n = tb._ny_ln
    if n < 0:
        return ((-n) >> 32) - 1
    if n >= 4294967296 and tb._ny_frame is not None:
        try:
            return _ny_span_lasti(_ny_code_of(tb._ny_frame._ny_info), n)
        except BaseException:
            pass
    return -1

def _ny_span_lasti(code, sp):
    # the interpreter's tb_lasti: the last instruction located at the span
    # (the operation itself - its operands' come before it), else the first
    # of its line
    var p = _ny_span_tuple(sp)
    var ps = list(code.co_positions())
    var i = len(ps) - 1
    while i >= 0:
        if ps[i] == p:
            return 2 * i
        i -= 1
    i = 0
    while i < len(ps):
        if ps[i][0] == p[0]:
            return 2 * i
        i += 1
    return -1

def _ny_tb_pos(tb):
    var sp = tb._ny_span
    if sp:
        return _ny_span_tuple(sp)
    var li = tb.tb_lasti
    var fr = tb._ny_frame
    if li is None or li < 0 or fr is None:
        return None
    try:
        var t = _ny_co_table(_ny_code_of(fr._ny_info))
        var ps = _ny_lt_decode(t[0], t[1], 0)
        var k = li // 2
        if k < len(ps) and ps[k][0] is not None:
            return tuple(ps[k])
    except BaseException:
        pass
    return None

def _ny_b2c(s, off):
    # a UTF-8 byte offset into s as a character offset (traceback.py's
    # _byte_offset_to_character_offset)
    if s.isascii():
        return off
    return len(s.encode("utf-8")[:off].decode("utf-8", errors="replace"))

def _ny_dw(s, n):
    # the columns s[:n] takes on a terminal (traceback.py's _display_width)
    if s.isascii():
        return n
    return _ny_display_width(s, n)

def _ny_tb_anchors(segment):
    # the C printer's anchors (Python/traceback.c extract_anchors_from_expr,
    # over the segment's UTF-8 bytes; traceback.py's differ for non-ASCII
    # text) from the real parser's tree (_ny_ast): [left_end, right_start]
    # in characters, for a binary operation's operator or a subscript's
    # brackets, else None
    var tree = None
    try:
        tree = _ny_ast(segment, "exec")
    except BaseException:
        return None
    if not isinstance(tree, dict) or "_error" in tree:
        return None
    var body = tree.get("body")
    if body is None or len(body) != 1 or body[0].get("_t") != "Expr":
        return None
    var e = body[0].get("value")
    if e is None:
        return None
    var t = e.get("_t")
    var b = segment.encode("utf-8")
    var ws = (32, 9, 12)
    if t == "BinOp":
        var i = e["left"]["end_col_offset"]
        var rc = e["right"]["col_offset"]
        var la = 0
        var ra = 0
        while i < rc:
            var ch = b[i]
            if ch in ws:
                i += 1
                continue
            la = i
            ra = i + 1
            # a two-character operator (//, **, <<, ...)
            if i + 1 < rc and b[i + 1] not in ws:
                ra += 1
            # past a ')' closing the left operand
            if i + 1 < rc and ch == 41:
                i += 1
                continue
            break
        return [_ny_b2c(segment, la), _ny_b2c(segment, ra)]
    if t == "Subscript":
        var la = e["value"]["end_col_offset"]
        var ra = e["slice"]["end_col_offset"] + 1
        var n = len(b)
        while la < n and (b[la] in ws or b[la] != 91):
            la += 1
        while ra < n and (b[ra] in ws or b[ra] != 93):
            ra += 1
        if ra < n:
            ra += 1
        return [_ny_b2c(segment, la), _ny_b2c(segment, ra)]
    return None

def _ny_tb_marks(line, pos):
    # the marker line under a traceback's source line, as CPython's own
    # printer draws it (Python/traceback.c, tb_displayline): `line` the
    # source line without its newline, `pos` the entry's position; "" when
    # none is drawn (no columns, or the expression is the whole line)
    if pos is None or pos[2] is None or pos[3] is None:
        return ""
    var ws = 0
    while ws < len(line) and line[ws] in " \t\f":
        ws += 1
    var start = _ny_b2c(line, pos[2])
    var end = _ny_b2c(line, pos[3])
    var anchors = None
    if pos[0] == pos[1]:
        anchors = _ny_tb_anchors(line[start:end])
    else:
        # a multi-line expression: to the line's last non-blank character
        end = len(line.rstrip())
    if end <= start:
        return ""
    if end - start == len(line) - ws and anchors is None:
        return ""
    var dstart = _ny_dw(line, start)
    var dend = _ny_dw(line, end)
    var out = "    " + " " * (dstart - ws)
    if anchors is not None:
        var seg = line[start:end]
        var dl = _ny_dw(seg, anchors[0])
        var dr = _ny_dw(seg, anchors[1])
        out += "~" * dl + "^" * (dr - dl) + "~" * (dend - dstart - dr)
    else:
        out += "^" * (dend - dstart)
    return out + "\n"

# ── the operands' values under the marker line (round 88's addition) ──────
# -X ny_tb_values / NY_TB_VALUES=1 (and lib/traceback's show_values): what
# the failing operation's operands held - the engines capture them as the
# exception leaves it (a traceback entry's _ny_vals), nothing is evaluated
# again - each under its operand's first column, after a line of "|"
# (Ko & Myers' Whyline asks "why did"; the answer starts at the values). A
# variable's value names it and the line that last assigned it in its
# function - the nearest assignment above the failing line (text_defuse's
# writes, the static half of round 79's slicer), or "parameter of f".
# Labels that would run into the next one are stacked, the rightmost first.
_ny_tb_repr_obj = [None]

def _ny_tb_short(v):
    # a bounded rendering: reprlib's, with room for an instance's repr
    var r = _ny_tb_repr_obj[0]
    if r is None:
        import reprlib
        r = reprlib.Repr()
        r.maxstring = 60
        r.maxother = 60
        _ny_tb_repr_obj[0] = r
    try:
        return r.repr(v)
    except BaseException:
        return "<repr() failed>"

def _ny_tb_operands(segment):
    # [(character offset in the segment, the name or None)] of the operands
    # of the operation the segment is, as the engines capture them
    var tree = None
    try:
        tree = _ny_ast(segment, "exec")
    except BaseException:
        return None
    if not isinstance(tree, dict) or "_error" in tree:
        return None
    var body = tree.get("body")
    if body is None or len(body) != 1 or body[0].get("_t") != "Expr":
        return None
    var e = body[0].get("value")
    if e is None:
        return None
    var t = e.get("_t")
    var kids = None
    if t == "BinOp":
        kids = [e["left"], e["right"]]
    elif t == "Compare" and len(e.get("comparators", [])) == 1:
        kids = [e["left"], e["comparators"][0]]
    elif t == "Subscript":
        kids = [e["value"], e["slice"]]
    elif t == "Attribute":
        kids = [e["value"]]
    elif t == "UnaryOp":
        kids = [e["operand"]]
    else:
        return None
    var out = []
    for k in kids:
        out.append((_ny_b2c(segment, k["col_offset"]), k.get("id") if k.get("_t") == "Name" else None))
    return out

def _ny_tb_assigned(name, line, code, filename):
    # where `name` was last assigned before `line` in the code's function
    if code is None or filename is None:
        return ""
    var src = None
    try:
        var f = open(filename, encoding="utf-8", errors="replace")
        src = f.read()
        f.close()
    except BaseException:
        return ""
    var du = None
    try:
        du = text_defuse(src)
    except BaseException:
        return ""
    var fn = getattr(code, "co_name", "<module>")
    var top = fn == "<module>"
    var lo = 1 if top else getattr(code, "co_firstlineno", 0) + 1
    var k = line - 1
    while k >= lo and k - 1 < len(du):
        var e = du[k - 1]
        if e is not None:
            var ef = e.get("func", "")
            if (ef == "" if top else ef == fn) and name in e.get("writes", []):
                return "line " + str(k)
        k -= 1
    if not top and name in getattr(code, "co_varnames", ()):
        return "parameter of " + fn
    return ""

def _ny_tb_bars(cols, n):
    var s = ""
    var i = 0
    while i < n:
        s += " " * (cols[i] - len(s)) + "|"
        i += 1
    return s

def _ny_tb_values_text(line, pos, vals, base=None, code=None, filename=None):
    # the lines under the marker line for the operands' values `vals` of the
    # expression at `pos` in `line` (the source line without its newline);
    # `base`: the output column of the expression's first character
    if vals is None or pos is None or pos[2] is None or pos[3] is None or pos[0] != pos[1]:
        return ""
    var ws = 0
    while ws < len(line) and line[ws] in " \t\f":
        ws += 1
    var start = _ny_b2c(line, pos[2])
    var end = _ny_b2c(line, pos[3])
    if base is None:
        base = 4 + _ny_dw(line, start) - ws
    var seg = line[start:end]
    var ops = _ny_tb_operands(seg)
    if ops is None or len(ops) != len(vals):
        return ""
    var cols = []
    var labels = []
    var i = 0
    while i < len(ops):
        var lab = _ny_tb_short(vals[i])
        if ops[i][1] is not None:
            lab = ops[i][1] + " = " + lab
            var w = _ny_tb_assigned(ops[i][1], pos[0], code, filename)
            if w:
                lab += "  (" + w + ")"
        cols.append(base + _ny_dw(seg, ops[i][0]))
        labels.append(lab)
        i += 1
    var out = _ny_tb_bars(cols, len(cols)) + "\n"
    var fits = True
    i = 0
    while i + 1 < len(cols):
        if cols[i] + _ny_dw(labels[i], len(labels[i])) >= cols[i + 1]:
            fits = False
        i += 1
    if fits:
        var ln = ""
        var at = 0
        i = 0
        while i < len(cols):
            ln += " " * (cols[i] - at) + labels[i]
            at = cols[i] + _ny_dw(labels[i], len(labels[i]))
            i += 1
        return out + ln + "\n"
    i = len(cols) - 1
    while i >= 0:
        var ln = _ny_tb_bars(cols, i)
        ln += " " * (cols[i] - len(ln)) + labels[i]
        out += ln + "\n"
        i -= 1
    return out

# ── the engines' report of an uncaught exception (_ny_format_uncaught) ─────
# What the engines print for an uncaught exception before their own line
# ("[Nython] Uncaught exception - Type: message"): Python's traceback - the
# chained exceptions first - without that last line.
def _ny_tb_lines(tb, cache):
    # as traceback.StackSummary.format: a run of more than three identical
    # entries (deep recursion) ends with "[Previous line repeated N more times]"
    var out = ""
    var last = None
    var count = 0
    while tb is not None:
        var fr = tb.tb_frame
        var fn = fr.f_code.co_filename
        # round 88: the line of the failing expression (CPython's tb_lineno)
        var pos = _ny_tb_pos(tb)
        var lineno = tb.tb_lineno
        if pos is not None and pos[0] is not None:
            lineno = pos[0]
        var key = (fn, lineno, fr.f_code.co_name)
        if key != last:
            if count > 3:
                out += "  [Previous line repeated " + str(count - 3) + " more time" + ("s" if count - 3 > 1 else "") + "]\n"
            last = key
            count = 0
        count += 1
        if count <= 3:
            out += "  File \"" + fn + "\", line " + str(lineno) + ", in " + fr.f_code.co_name + "\n"
            if fn not in cache:
                var lines = []
                try:
                    var f = open(fn, encoding="utf-8", errors="replace")
                    lines = f.readlines()
                    f.close()
                except BaseException:
                    lines = []
                cache[fn] = lines
            var src = cache[fn]
            if lineno >= 1 and lineno <= len(src):
                # CPython's: the line without its indentation and newline,
                # then the marker line (round 88; no ranges: -X no_debug_ranges)
                var raw = src[lineno - 1]
                if raw.endswith("\n"):
                    raw = raw[:-1]
                var line = raw.lstrip(" \t\f")
                if line.strip() != "":
                    out += "    " + line + "\n"
                    try:
                        out += _ny_tb_marks(raw, pos)
                    except BaseException:
                        pass
                    if tb._ny_vals is not None and _ny_tb_values_on():
                        try:
                            out += _ny_tb_values_text(raw, pos, tb._ny_vals, None, fr.f_code, fn)
                        except BaseException:
                            pass
        tb = tb.tb_next
    if count > 3:
        out += "  [Previous line repeated " + str(count - 3) + " more time" + ("s" if count - 3 > 1 else "") + "]\n"
    return out
def _ny_exc_line(e):
    var t = type(e)
    var name = getattr(t, "__name__", "Exception")
    var mod = getattr(t, "__module__", "builtins")
    if mod is not None and mod != "builtins" and mod != "__main__":
        name = mod + "." + name
    var msg = ""
    try:
        msg = str(e)
        if isinstance(e, SyntaxError) and isinstance(getattr(e, "lineno", None), int):
            msg = str(getattr(e, "msg", None))   # round 88 (part O): after its File lines, the message alone (pythonrun.c)
    except BaseException:
        msg = "<exception str() failed>"
    if msg == "":
        return name + "\n"
    return name + ": " + msg + "\n"

def _ny_format_exc(e, last_line, seen, cache):
    seen.append(id(e))
    var out = ""
    var cause = getattr(e, "__cause__", None)
    var ctx = getattr(e, "__context__", None)
    if cause is not None and id(cause) not in seen:
        out += _ny_format_exc(cause, True, seen, cache) + "\nThe above exception was the direct cause of the following exception:\n\n"
    elif ctx is not None and not getattr(e, "__suppress_context__", False) and id(ctx) not in seen:
        out += _ny_format_exc(ctx, True, seen, cache) + "\nDuring handling of the above exception, another exception occurred:\n\n"
    var tb = getattr(e, "__traceback__", None)
    if tb is not None:
        out += "Traceback (most recent call last):\n" + _ny_tb_lines(tb, cache)
    if isinstance(e, SyntaxError):
        out += _ny_syntax_block(e)   # round 88 (part O): CPython's File/text/caret lines
    if last_line:
        out += _ny_exc_line(e)
    return out

# sys.excepthook / sys.__excepthook__ (round 80): the traceback the engines
# print for an uncaught exception, on the current sys.stderr. A program's
# own hook is called instead (_ny_format_uncaught then gives None and the
# engines print nothing more). The startup prelude's _ny_excepthook /
# _ny_format_uncaught load this chunk and call these.
def _ny_excepthook_impl(exc_type, value, tb):
    var err = None
    if _ny_sys_ref[0] is not None:
        err = getattr(_ny_sys_ref[0], "stderr", None)
    if err is None:
        err = _ny_stderr
    if not isinstance(value, BaseException):
        # reported, not raised (CPython's sys.excepthook)
        err.write("TypeError: print_exception(): Exception expected for value, " + type(value).__name__ + " found\n")
        return
    # the exception's own traceback; the one given only when it has none
    # (CPython's _PyErr_Display puts it on the exception)
    if tb is not None and getattr(value, "__traceback__", None) is None:
        value.__traceback__ = tb
    err.write(_ny_format_exc(value, True, [], {}))

def _ny_format_uncaught_impl(e):
    var s = _ny_sys_ref[0]
    if s is not None:
        var hook = getattr(s, "excepthook", None)
        if hook is not None and _ny_audit_hooks and _ny_audit_excepthook(hook, e):   # round 86
            return None
        if hook is None:
            _ny_stderr.write("sys.excepthook is missing\n")
        elif hook is not _ny_excepthook:
            try:
                hook(type(e), e, getattr(e, "__traceback__", None))
            except BaseException as he:
                _ny_stderr.write("Error in sys.excepthook:\n" + _ny_format_exc(he, True, [], {}) +
                                 "\nOriginal exception was:\n" + _ny_format_exc(e, True, [], {}))
            return None
    try:
        return _ny_format_exc(e, False, [], {})
    except BaseException:
        return ""
)NYPOSPRELUDE";
}

} // namespace nyrt
