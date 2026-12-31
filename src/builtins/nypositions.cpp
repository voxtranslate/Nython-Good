// builtins/nypositions.cpp - round 88: code positions (PEP 626 / PEP 657)
// for both engines, served by the concurrency runtime's dispatcher
// (nyconc::register_extension): the location table's decoding (the engines
// give a code object's table: _ny_code_lt) and the display width of a line's
// prefix, which the tracebacks' marker lines are drawn by.
//
//   _ny_lt_decode(table, first_line, 0) -> [[line, end_line, col, end_col], ...]
//        one per instruction, None where the table has none (co_positions())
//   _ny_lt_decode(table, first_line, 1) -> [[start, end, line], ...]
//        co_lines(): ranges of 2-byte units, a run of one line merged
//   _ny_display_width(text, n) -> the columns the first n characters of text
//        take on a terminal: 2 for an East Asian Wide or Fullwidth one, 1
//        otherwise (traceback.py's _display_width)
#include "NyConc.hpp"
#include "NyLineTable.hpp"
#include "NyUniData.hpp"
#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

namespace {
using namespace nyconc;

Ret opt(int32_t v) { return v < 0 ? Ret::none() : Ret::integer(v); }

Ret lt_decode(Engine&, const Args& a) {
    if (a.size() < 2) return Ret::none();
    std::string t = a.is_bytes(0) ? a.as_bytes(0) : a.as_str(0);
    int first = (int)a.as_int(1);
    int which = a.size() > 2 ? (int)a.as_int(2) : 0;
    std::vector<Ret> out;
    if (which == 0) {
        for (auto& p : nylt::positions(t, first))
            out.push_back(Ret::lst({opt(p.line), opt(p.eline), opt(p.col), opt(p.ecol)}));
    } else {
        for (auto& r : nylt::lines(t, first))
            out.push_back(Ret::lst({Ret::integer(r.start), Ret::integer(r.end), opt(r.line)}));
    }
    return Ret::lst(std::move(out));
}

Ret display_width(Engine&, const Args& a) {
    if (a.size() < 2) return Ret::integer(0);
    std::string s = a.as_str(0);
    int64_t n = a.as_int(1), w = 0, k = 0;
    size_t i = 0;
    while (i < s.size() && k < n) {
        unsigned char c = (unsigned char)s[i];
        uint32_t cp = c;
        size_t len = 1;
        if (c >= 0xF0 && i + 3 < s.size()) { cp = ((c & 7u) << 18) | ((s[i+1] & 63u) << 12) | ((s[i+2] & 63u) << 6) | (s[i+3] & 63u); len = 4; }
        else if (c >= 0xE0 && i + 2 < s.size()) { cp = ((c & 15u) << 12) | ((s[i+1] & 63u) << 6) | (s[i+2] & 63u); len = 3; }
        else if (c >= 0xC0 && i + 1 < s.size()) { cp = ((c & 31u) << 6) | (s[i+1] & 63u); len = 2; }
        const char* e = cp < 0x80 ? "Na" : nyucd::east_asian_width(cp);
        w += (e && (std::strcmp(e, "W") == 0 || std::strcmp(e, "F") == 0)) ? 2 : 1;
        i += len;
        k++;
    }
    return Ret::integer(w + (n > k ? n - k : 0));
}

struct Registrar {
    Registrar() {
        register_extension("_ny_lt_decode", lt_decode);
        register_extension("_ny_display_width", display_width);
    }
};
Registrar g_registrar;

} // namespace
