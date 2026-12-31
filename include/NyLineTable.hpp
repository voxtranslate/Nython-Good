#pragma once
// NyLineTable.hpp - round 88: code positions (PEP 626 / PEP 657) in
// CPython 3.12's location table format (Objects/locations.md), for both
// engines.
//
// The VM's compiler gives every instruction the span of the node it was
// compiled for (VMCode::pos_tmp, from Node::sp_col ...); finish() turns them
// into a code object's co_linetable: one entry per run of up to eight
// instructions with the same position, each a first byte 1cccclll (c the
// form, l the run length - 1) and the form's fields -
//
//   0-9    short form: same line, start column 8*c + (b >> 4), end column
//          start + (b & 15)                             (one more byte b)
//   10-12  one-line form: line delta c - 10, start and end column (bytes)
//   13     no columns: line delta (signed varint)
//   14     long form: line delta (signed varint), end line delta, start
//          column + 1, end column + 1 (varints)
//   15     no location
//
// lines relative to the previous entry's (the first to co_firstlineno),
// varints six bits a byte with 0x40 as the continuation bit. An instruction
// is one code unit here: co_positions() gives one 4-tuple per instruction,
// co_lines() ranges of 2-byte units, tb_lasti / f_lasti are 2 * index - the
// same arithmetic CPython's tools (traceback, dis, inspect) apply.
#include <cstdint>
#include <string>
#include <vector>

namespace nylt {

// A position: lines from 1, columns UTF-8 bytes from 0 (-1: unknown).
struct Pos {
    int32_t line = -1, eline = -1;
    int32_t col = -1, ecol = -1;
    bool operator==(const Pos& o) const { return line == o.line && eline == o.eline && col == o.col && ecol == o.ecol; }
};

inline void put_varint(std::string& out, uint32_t v) {
    while (v >= 64) { out.push_back((char)(0x40 | (v & 63))); v >>= 6; }
    out.push_back((char)v);
}
inline void put_svarint(std::string& out, int32_t v) {
    put_varint(out, v < 0 ? (((uint32_t)(-(int64_t)v)) << 1) | 1u : ((uint32_t)v) << 1);
}

// One entry of `len` (1..8) instructions (CPython's write_location_info_entry).
inline void put_entry(std::string& out, const Pos& p, int len, int& prev_line) {
    auto first = [&](int code) { out.push_back((char)(0x80 | (code << 3) | (len - 1))); };
    if (p.line < 0) { first(15); return; }
    int delta = p.line - prev_line;
    if (p.col < 0 || p.ecol < 0) {
        if (p.eline == p.line || p.eline < 0) {
            first(13); put_svarint(out, delta); prev_line = p.line;
            return;
        }
    } else if (p.eline == p.line) {
        if (delta == 0 && p.col < 80 && p.ecol - p.col < 16 && p.ecol >= p.col) {
            first(p.col >> 3);
            out.push_back((char)(((p.col & 7) << 4) | (p.ecol - p.col)));
            return;
        }
        if (delta >= 0 && delta < 3 && p.col < 128 && p.ecol < 128) {
            first(10 + delta);
            out.push_back((char)p.col);
            out.push_back((char)p.ecol);
            prev_line = p.line;
            return;
        }
    }
    first(14);
    put_svarint(out, delta);
    put_varint(out, (uint32_t)((p.eline >= p.line ? p.eline : p.line) - p.line));
    put_varint(out, (uint32_t)(p.col + 1));
    put_varint(out, (uint32_t)(p.ecol + 1));
    prev_line = p.line;
}

// The table for these positions (one per instruction), from first_line.
inline std::string encode(const std::vector<Pos>& ps, int first_line) {
    std::string out;
    int prev = first_line;
    size_t i = 0;
    while (i < ps.size()) {
        size_t j = i + 1;
        while (j < ps.size() && j - i < 8 && ps[j] == ps[i]) j++;
        put_entry(out, ps[i], (int)(j - i), prev);
        i = j;
    }
    return out;
}

// Decoding (CPython's advance_with_locations): each instruction's position,
// and co_lines()'s ranges.
struct Reader {
    const std::string& t;
    size_t i = 0;
    explicit Reader(const std::string& s) : t(s) {}
    int byte() { return i < t.size() ? (unsigned char)t[i++] : 0; }
    uint32_t varint() {
        uint32_t b = (uint32_t)byte(), v = b & 63, shift = 0;
        while (b & 64) { b = (uint32_t)byte(); shift += 6; v |= (b & 63) << shift; }
        return v;
    }
    int32_t svarint() { uint32_t u = varint(); return (u & 1) ? -(int32_t)(u >> 1) : (int32_t)(u >> 1); }
};
// calls f(pos, count) for each entry
template <class F> inline void decode(const std::string& table, int first_line, F&& f) {
    Reader r(table);
    int line = first_line;
    while (r.i < table.size()) {
        int b = r.byte();
        if (!(b & 0x80)) continue;   // (not an entry's first byte: skipped)
        int code = (b >> 3) & 15, len = (b & 7) + 1;
        Pos p;
        switch (code) {
        case 15: break;
        case 14: {
            line += r.svarint();
            p.line = line;
            p.eline = line + (int32_t)r.varint();
            p.col = (int32_t)r.varint() - 1;
            p.ecol = (int32_t)r.varint() - 1;
            break;
        }
        case 13: line += r.svarint(); p.line = p.eline = line; break;
        case 10: case 11: case 12:
            line += code - 10;
            p.line = p.eline = line;
            p.col = r.byte(); p.ecol = r.byte();
            break;
        default: {
            int sb = r.byte();
            p.line = p.eline = line;
            p.col = (code << 3) | (sb >> 4);
            p.ecol = p.col + (sb & 15);
        }
        }
        f(p, len);
    }
}
inline std::vector<Pos> positions(const std::string& table, int first_line) {
    std::vector<Pos> out;
    decode(table, first_line, [&](const Pos& p, int n) { for (int k = 0; k < n; k++) out.push_back(p); });
    return out;
}
// co_lines(): (start, end, line) in 2-byte units, a run of one line merged
// (line -1: no line)
struct LineRange { int start, end, line; };
inline std::vector<LineRange> lines(const std::string& table, int first_line) {
    std::vector<LineRange> out;
    int at = 0;
    decode(table, first_line, [&](const Pos& p, int n) {
        int ln = p.line;
        if (!out.empty() && out.back().line == ln && out.back().end == at) out.back().end = at + 2 * n;
        else out.push_back({at, at + 2 * n, ln});
        at += 2 * n;
    });
    return out;
}

} // namespace nylt
