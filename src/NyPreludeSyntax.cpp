// NyPreludeSyntax.cpp - the SyntaxError part of the prelude (round 88,
// part O).
//
// What only a program that meets a SyntaxError needs: CPython's File line,
// source line and carets for one (pythonrun.c's print_exception_file_and_line
// and print_error_text), which the uncaught-exception printer and
// traceback-style formatting use, and SyntaxError.ny_repairs, the least-cost
// repairs of an error CPython's front end raised (include/NyPyFront.hpp
// repair()). Loaded as the mirror chunk "syntax" (builtin_mirror_chunk) by
// the stubs in the startup prelude (_ny_syntax_block, _ny_syntax_repairs_of)
// the first time either is called: parsing these at every start cost 2% of
// `-c pass`. A unit of its own, so that editing it rebuilds one file.
// Prelude rule: locals are declared with var.
#include <string>

namespace nyrt {

const char* prelude_syntax_source() {
    return R"NYSYNTAXPRELUDE(
# CPython's lines for a SyntaxError (pythonrun.c's
# print_exception_file_and_line and print_error_text): the File line, the
# source line without its indentation, carets from offset to end_offset
def _ny_syntax_block(e):
    var lineno = getattr(e, "lineno", None)
    if not isinstance(e, SyntaxError) or not isinstance(lineno, int):
        return ""
    var fn = getattr(e, "filename", None)
    var out = '  File "' + (str(fn) if fn is not None else "<string>") + '", line ' + str(lineno) + "\n"
    var text = getattr(e, "text", None)
    if not isinstance(text, str):
        return out
    var offset = getattr(e, "offset", None)
    offset = -1 if not isinstance(offset, int) else offset
    var end_lineno = lineno
    var end_offset = -1
    if type(e) is SyntaxError:
        var el = getattr(e, "end_lineno", None)
        if isinstance(el, int):
            end_lineno = el
        var eo = getattr(e, "end_offset", None)
        if isinstance(eo, int):
            end_offset = eo
    var b = text.encode("utf-8", "surrogatepass")
    var line_size = len(b)
    if end_lineno > lineno:
        end_offset = line_size
    if end_offset > line_size + 1:
        end_offset = line_size + 1
    var reps = end_offset - offset if end_offset > 0 and end_offset > offset else 1
    offset = offset - 1
    var i = 0
    while i < len(b) and b[i] in (32, 9, 12):
        i += 1
        offset -= 1
    b = b[i:]
    var n = len(b)
    if n > 0 and b[n - 1] == 10:
        n -= 1
    if offset > n:
        offset = n
    while True:
        var nl = b.find(b"\n")
        if nl < 0 or nl >= offset:
            break
        b = b[nl + 1:]
        n -= nl + 1
        offset -= nl + 1
    var shown = b.decode("utf-8", "replace")
    out += "    " + shown
    if n >= len(b) or b[n] != 10:
        out += "\n"
    if offset < 0:
        return out
    return out + "    " + " " * offset + "^" * reps + "\n"

# SyntaxError.ny_repairs (Nython's): the least-cost repairs of an error
# CPython's front end raised (NyPyFront.hpp repair(), after Diekmann &
# Tratt 2020) - a list of repairs, the first-ranked first, each a tuple of
# edits (kind, lineno, offset, text): kind "insert" or "delete", offset
# 1-based as SyntaxError.offset is. Empty for one a program raised.
def _ny_syntax_repairs_of(e):
    var src = getattr(e, "\x01ny_source", None)
    if not isinstance(src, str):
        return []
    var fn = getattr(e, "filename", None)
    var errs = _ny_syntax_repairs(src, getattr(e, "\x01ny_mode", "exec"), fn if isinstance(fn, str) else "<string>", 1)
    if len(errs) == 0 or errs[0][1] != getattr(e, "msg", None) or errs[0][2] != getattr(e, "lineno", None):
        return []
    var out = []
    for r in errs[0][4]:
        out.append(tuple((x[0], x[1], x[2] + 1, x[3]) for x in r[2]))
    return out
)NYSYNTAXPRELUDE";
}

} // namespace nyrt
