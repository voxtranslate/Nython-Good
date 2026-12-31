// Nython — NyPyFront.cpp — CPython 3.12's front end for Python-language
// source (round 88, part O; see include/NyPyFront.hpp).
//
// This unit holds the part of CPython's C API the ported files use (objects
// in a per-parse pool, the current exception, str/bytes, the formatter),
// then the ported files themselves (src/pyfront/*.inc: the tokenizer,
// pegen's runtime, its errors, the action helpers, the string decoder, the
// AST constructors) and the driver. The parser pegen generated is
// src/NyPyParser.cpp's (one large unit of its own). What CPython's symtable
// and compiler reject is src/pyfront/checks.inc; the repair engine is
// src/pyfront/repair.inc.
// CPython-derived (the C API emulation, the ported files it includes):
// see thirdparty/cpython/LICENSE (the PSF License Agreement).
#include "NyPyFront.hpp"
#include "NyExcTypes.hpp"
#include "NyUniData.hpp"
#include "NyUniNames.hpp"
#include <cerrno>
#include <cstdio>
#include <fstream>
#include <memory>
#include <map>
#include <set>
#include <unordered_map>
#include <unordered_set>
#include <algorithm>
#include <functional>
#include <mutex>
#include <ctime>
#include <sys/stat.h>
#ifdef _WIN32
#include <direct.h>
#include <stdlib.h>
#else
#include <unistd.h>
#endif
#include "pyfront/shim.h"

#if defined(__GNUC__)
#pragma GCC diagnostic ignored "-Wunused-function"
#pragma GCC diagnostic ignored "-Wconversion-null"
#pragma GCC diagnostic ignored "-Wunused-parameter"
#pragma GCC diagnostic ignored "-Wunused-variable"
#pragma GCC diagnostic ignored "-Wunused-but-set-variable"
#pragma GCC diagnostic ignored "-Wsign-compare"
#pragma GCC diagnostic ignored "-Wmissing-field-initializers"
#pragma GCC diagnostic ignored "-Wimplicit-fallthrough"
#pragma GCC diagnostic ignored "-Wformat-truncation"
#pragma GCC diagnostic ignored "-Wcast-function-type"
#pragma GCC diagnostic ignored "-Wclass-memaccess"
#endif

namespace nypyfront {

// ── objects, pooled per parse ──────────────────────────────────────────────
struct PyCont {
    std::vector<PyObject*> keys, vals;
    std::vector<char> live;
    std::unordered_map<std::string, size_t> idx;
    size_t n = 0;
};
struct Pool {
    std::deque<PyObject> objs;
    std::vector<std::unique_ptr<PyCont>> conts;
    std::vector<std::unique_ptr<PyObject>> extra;   // symbol table entries
};
static thread_local Pool* t_pool = nullptr;
static thread_local int64_t t_int_limit = 4300;

PyObject* pyf_new(ObKind k) {
    if (!t_pool) {   // (never outside a parse; leak-free fallback)
        static thread_local Pool fallback;
        if (fallback.objs.size() > 100000) fallback.objs.clear();
        t_pool = &fallback;
    }
    t_pool->objs.emplace_back();
    PyObject* o = &t_pool->objs.back();
    o->kind = k;
    return o;
}
PyObject* pyf_str(const char* s, size_t n) {
    PyObject* o = pyf_new(OB_STR);
    o->s.assign(s, n);
    return o;
}
static PyObject* pyf_int(int64_t v) {
    PyObject* o = pyf_new(OB_INT);
    o->s = std::to_string(v);
    return o;
}
static int64_t pyf_int_max_str_digits() { return t_int_limit; }

PyObject _Py_TrueStruct(OB_TRUE, "True", nullptr), _Py_FalseStruct(OB_FALSE, "False", nullptr),
    _Py_NoneStruct(OB_NONE, "None", nullptr), _Py_EllipsisObject(OB_ELLIPSIS, "Ellipsis", nullptr);
static PyObject s_dummy_name(OB_STR, "", nullptr);
PyObject* pyf_dummy_name = &s_dummy_name;

PyObject PyExc_BaseException_(OB_TYPE, "BaseException", nullptr);
PyObject PyExc_Exception_(OB_TYPE, "Exception", &PyExc_BaseException_);
PyObject PyExc_SyntaxError_(OB_TYPE, "SyntaxError", &PyExc_Exception_);
PyObject PyExc_IndentationError_(OB_TYPE, "IndentationError", &PyExc_SyntaxError_);
PyObject PyExc_TabError_(OB_TYPE, "TabError", &PyExc_IndentationError_);
PyObject PyExc_ValueError_(OB_TYPE, "ValueError", &PyExc_Exception_);
PyObject PyExc_UnicodeError_(OB_TYPE, "UnicodeError", &PyExc_ValueError_);
PyObject PyExc_UnicodeDecodeError_(OB_TYPE, "UnicodeDecodeError", &PyExc_UnicodeError_);
PyObject PyExc_OverflowError_(OB_TYPE, "OverflowError", &PyExc_Exception_);
PyObject PyExc_MemoryError_(OB_TYPE, "MemoryError", &PyExc_Exception_);
PyObject PyExc_LookupError_(OB_TYPE, "LookupError", &PyExc_Exception_);
PyObject PyExc_KeyboardInterrupt_(OB_TYPE, "KeyboardInterrupt", &PyExc_BaseException_);
PyObject PyExc_TypeError_(OB_TYPE, "TypeError", &PyExc_Exception_);
PyObject PyExc_SystemError_(OB_TYPE, "SystemError", &PyExc_Exception_);
PyObject PyExc_Warning_(OB_TYPE, "Warning", &PyExc_Exception_);
PyObject PyExc_SyntaxWarning_(OB_TYPE, "SyntaxWarning", &PyExc_Warning_);
PyObject PyExc_DeprecationWarning_(OB_TYPE, "DeprecationWarning", &PyExc_Warning_);
PyObject PyExc_OSError_(OB_TYPE, "OSError", &PyExc_Exception_);
PyObject PyExc_StopIteration_(OB_TYPE, "StopIteration", &PyExc_Exception_);

// ── the current exception ──────────────────────────────────────────────────
struct ErrState { PyObject* type = nullptr; PyObject* value = nullptr; };
static thread_local ErrState t_err;

PyObject* PyErr_Occurred() { return t_err.type; }
int PyErr_GivenExceptionMatches(PyObject* given, PyObject* type) {
    for (PyObject* t = given; t; t = t->base)
        if (t == type) return 1;
    return 0;
}
int PyErr_ExceptionMatches(PyObject* type) { return t_err.type && PyErr_GivenExceptionMatches(t_err.type, type); }
void PyErr_SetObject(PyObject* type, PyObject* value) { t_err.type = type; t_err.value = value; }
void PyErr_SetString(PyObject* type, const char* msg) { PyErr_SetObject(type, PyUnicode_FromString(msg)); }
void PyErr_SetNone(PyObject* type) { PyErr_SetObject(type, Py_None); }
PyObject* PyErr_Format(PyObject* type, const char* fmt, ...) {
    va_list va;
    va_start(va, fmt);
    PyObject* m = PyUnicode_FromFormatV(fmt, va);
    va_end(va);
    PyErr_SetObject(type, m);
    return nullptr;
}
PyObject* PyErr_NoMemory() { PyErr_SetObject(PyExc_MemoryError, PyUnicode_FromString("")); return nullptr; }
void PyErr_Clear() { t_err = ErrState(); }
void PyErr_Fetch(PyObject** t, PyObject** v, PyObject** tb) {
    *t = t_err.type; *v = t_err.value; if (tb) *tb = nullptr;
    t_err = ErrState();
}
void PyErr_Restore(PyObject* t, PyObject* v, PyObject*) { t_err.type = t; t_err.value = v; }
PyObject* PyErr_GetRaisedException() { PyObject* v = t_err.value; t_err = ErrState(); return v; }
void PyErr_BadInternalCall() { PyErr_SetString(PyExc_SystemError, "bad argument to internal function"); }

// ── str ────────────────────────────────────────────────────────────────────
// a code point's UTF-8 bytes (lone surrogates too, as Nython's strings keep them)
static void put_utf8(std::string& out, uint32_t c) {
    if (c < 0x80) out += (char)c;
    else if (c < 0x800) { out += (char)(0xC0 | (c >> 6)); out += (char)(0x80 | (c & 0x3F)); }
    else if (c < 0x10000) { out += (char)(0xE0 | (c >> 12)); out += (char)(0x80 | ((c >> 6) & 0x3F)); out += (char)(0x80 | (c & 0x3F)); }
    else { out += (char)(0xF0 | (c >> 18)); out += (char)(0x80 | ((c >> 12) & 0x3F)); out += (char)(0x80 | ((c >> 6) & 0x3F)); out += (char)(0x80 | (c & 0x3F)); }
}
// one UTF-8 sequence at s[i] (n bytes left): its code point and length; 0
// length when it is invalid (`why` CPython's reason)
static int utf8_seq(const unsigned char* s, size_t n, uint32_t& cp, const char** why) {
    unsigned char c = s[0];
    if (c < 0x80) { cp = c; return 1; }
    int len; uint32_t min;
    if (c >= 0xC2 && c <= 0xDF) { len = 2; cp = c & 0x1F; min = 0x80; }
    else if (c >= 0xE0 && c <= 0xEF) { len = 3; cp = c & 0x0F; min = 0x800; }
    else if (c >= 0xF0 && c <= 0xF4) { len = 4; cp = c & 0x07; min = 0x10000; }
    else { if (why) *why = "invalid start byte"; return 0; }
    for (int k = 1; k < len; k++) {
        if ((size_t)k >= n) { if (why) *why = "unexpected end of data"; return 0; }
        unsigned char d = s[k];
        if ((d & 0xC0) != 0x80) { if (why) *why = "invalid continuation byte"; return 0; }
        // CPython's second-byte ranges
        if (k == 1) {
            if (c == 0xE0 && d < 0xA0) { if (why) *why = "invalid continuation byte"; return 0; }
            if (c == 0xF0 && d < 0x90) { if (why) *why = "invalid continuation byte"; return 0; }
            if (c == 0xF4 && d > 0x8F) { if (why) *why = "invalid continuation byte"; return 0; }
        }
        cp = (cp << 6) | (d & 0x3F);
    }
    if (cp < min) { if (why) *why = "invalid continuation byte"; return 0; }
    return len;
}
static std::vector<uint32_t> code_points(const std::string& s) {
    std::vector<uint32_t> out;
    out.reserve(s.size());
    const unsigned char* b = (const unsigned char*)s.data();
    size_t i = 0, n = s.size();
    while (i < n) {
        uint32_t cp; int l = utf8_seq(b + i, n - i, cp, nullptr);
        if (l == 0) {   // a lone surrogate's 3 bytes (ED A0..BF xx), else one byte
            if (b[i] == 0xED && i + 2 < n) { cp = ((b[i] & 0x0F) << 12) | ((b[i + 1] & 0x3F) << 6) | (b[i + 2] & 0x3F); l = 3; }
            else { cp = 0xFFFD; l = 1; }
        }
        out.push_back(cp);
        i += (size_t)l;
    }
    return out;
}
PyObject* PyUnicode_DecodeUTF8(const char* s, Py_ssize_t n, const char* errors) {
    const unsigned char* b = (const unsigned char*)s;
    bool ascii = true;
    for (Py_ssize_t i = 0; i < n; i++) if (b[i] >= 0x80) { ascii = false; break; }
    if (ascii) return pyf_str(s, (size_t)n);
    std::string out;
    out.reserve((size_t)n);
    Py_ssize_t i = 0;
    while (i < n) {
        uint32_t cp; const char* why = "invalid start byte";
        int l = utf8_seq(b + i, (size_t)(n - i), cp, &why);
        if (l > 0) { out.append(s + i, (size_t)l); i += l; continue; }
        if (errors && std::strcmp(errors, "replace") == 0) {
            put_utf8(out, 0xFFFD);
            // CPython replaces the maximal invalid subpart
            Py_ssize_t j = i + 1;
            while (j < n && (b[j] & 0xC0) == 0x80 && j - i < 3) {
                uint32_t dummy;
                if (utf8_seq(b + i, (size_t)(j + 1 - i), dummy, nullptr) == 0) {
                    const char* w2 = nullptr; uint32_t c2;
                    utf8_seq(b + i, (size_t)(j + 1 - i), c2, &w2);
                    if (w2 && std::strcmp(w2, "unexpected end of data") != 0) break;
                }
                j++;
            }
            i = j;
            continue;
        }
        PyErr_Format(PyExc_UnicodeDecodeError, "'utf-8' codec can't decode byte 0x%02x in position %zd: %s",
                     (int)b[i], i, why);
        return nullptr;
    }
    PyObject* o = pyf_new(OB_STR);
    o->s = std::move(out);
    return o;
}
PyObject* PyUnicode_FromString(const char* s) { return pyf_str(s, std::strlen(s)); }
PyObject* PyUnicode_FromStringAndSize(const char* s, Py_ssize_t n) { return pyf_str(s ? s : "", s ? (size_t)n : 0); }
Py_ssize_t PyUnicode_GET_LENGTH(PyObject* o) {
    Py_ssize_t n = 0;
    for (unsigned char c : o->s) if ((c & 0xC0) != 0x80) n++;
    return n;
}
Py_UCS4 PyUnicode_READ_CHAR(PyObject* o, Py_ssize_t i) {
    auto cps = code_points(o->s);
    return i >= 0 && (size_t)i < cps.size() ? cps[(size_t)i] : 0;
}
PyObject* PyUnicode_Substring(PyObject* o, Py_ssize_t a, Py_ssize_t b) {
    auto cps = code_points(o->s);
    std::string out;
    for (Py_ssize_t i = a; i < b && (size_t)i < cps.size(); i++) put_utf8(out, cps[(size_t)i]);
    return pyf_str(out);
}
Py_ssize_t PyUnicode_FindChar(PyObject* s, Py_UCS4 ch, Py_ssize_t a, Py_ssize_t b, int direction) {
    auto cps = code_points(s->s);
    if (b > (Py_ssize_t)cps.size()) b = (Py_ssize_t)cps.size();
    if (direction > 0) { for (Py_ssize_t i = a; i < b; i++) if (cps[(size_t)i] == ch) return i; }
    else { for (Py_ssize_t i = b - 1; i >= a; i--) if (cps[(size_t)i] == ch) return i; }
    return -1;
}
PyObject* PyUnicode_AsUTF8String(PyObject* o) { return PyBytes_FromStringAndSize(o->s.data(), (Py_ssize_t)o->s.size()); }
int PyUnicode_IS_ASCII(PyObject* o) {
    for (unsigned char c : o->s) if (c >= 0x80) return 0;
    return 1;
}
Py_ssize_t _PyUnicode_ScanIdentifier(PyObject* o) {
    auto cps = code_points(o->s);
    if (cps.empty()) return 0;
    uint32_t ch = cps[0];
    bool start = ch < 0x80 ? (std::isalpha((int)ch) != 0) : nyucd::is_xid_start(ch);
    if (!start && ch != 0x5F) return 0;
    size_t i;
    for (i = 1; i < cps.size(); i++) {
        ch = cps[i];
        bool cont = ch < 0x80 ? (std::isalnum((int)ch) != 0 || ch == '_') : nyucd::is_xid_continue(ch);
        if (!cont) return (Py_ssize_t)i;
    }
    return (Py_ssize_t)i;
}
int Py_UNICODE_ISPRINTABLE(Py_UCS4 ch) { return nyucd::is_printable(ch) ? 1 : 0; }

static std::string str_repr(const std::string& s) {
    bool sq = s.find('\'') != std::string::npos, dq = s.find('"') != std::string::npos;
    char q = (sq && !dq) ? '"' : '\'';
    std::string out(1, q);
    for (uint32_t c : code_points(s)) {
        if (c == (uint32_t)q || c == '\\') { out += '\\'; out += (char)c; }
        else if (c == '\t') out += "\\t";
        else if (c == '\n') out += "\\n";
        else if (c == '\r') out += "\\r";
        else if (c < 0x20 || c == 0x7F) { char b[8]; std::snprintf(b, sizeof b, "\\x%02x", c); out += b; }
        else if (c >= 0x80 && !nyucd::is_printable(c)) {
            char b[16];
            if (c < 0x100) std::snprintf(b, sizeof b, "\\x%02x", c);
            else if (c < 0x10000) std::snprintf(b, sizeof b, "\\u%04x", c);
            else std::snprintf(b, sizeof b, "\\U%08x", c);
            out += b;
        }
        else put_utf8(out, c);
    }
    out += q;
    return out;
}
PyObject* PyObject_Str(PyObject* o) {
    if (!o) return PyUnicode_FromString("<NULL>");
    if (o->kind == OB_TUPLE) return o->items.empty() ? PyUnicode_FromString("") : PyObject_Str(o->items[0]);
    return pyf_str(o->s);
}
static PyObject* PyObject_Repr(PyObject* o) {
    if (!o) return PyUnicode_FromString("<NULL>");
    if (o->kind == OB_STR) return pyf_str(str_repr(o->s));
    return pyf_str(o->s);
}

// CPython's PyUnicode_FromFormatV, for the conversions the front end uses
PyObject* PyUnicode_FromFormatV(const char* fmt, va_list va) {
    std::string out;
    for (const char* f = fmt; *f; f++) {
        if (*f != '%') { out += *f; continue; }
        f++;
        if (*f == '%') { out += '%'; continue; }
        bool zero = false;
        if (*f == '0') { zero = true; f++; }
        int width = 0, prec = -1;
        while (std::isdigit((unsigned char)*f)) width = width * 10 + (*f++ - '0');
        if (*f == '.') { f++; prec = 0; while (std::isdigit((unsigned char)*f)) prec = prec * 10 + (*f++ - '0'); }
        int lng = 0; bool sz = false;
        while (*f == 'l') { lng++; f++; }
        if (*f == 'z') { sz = true; f++; }
        char conv = *f;
        char buf[64];
        auto pad = [&](std::string s) {
            if ((int)s.size() < width) s.insert(0, (size_t)(width - (int)s.size()), zero ? '0' : ' ');
            out += s;
        };
        switch (conv) {
            case 'c': { int c = va_arg(va, int); std::string s; put_utf8(s, (uint32_t)c); out += s; break; }
            case 'd': case 'i': {
                long long v = sz ? (long long)va_arg(va, Py_ssize_t) : lng >= 2 ? va_arg(va, long long) : lng ? (long long)va_arg(va, long) : (long long)va_arg(va, int);
                std::snprintf(buf, sizeof buf, "%lld", v); pad(buf); break;
            }
            case 'u': {
                unsigned long long v = sz ? (unsigned long long)va_arg(va, size_t) : lng >= 2 ? va_arg(va, unsigned long long) : lng ? (unsigned long long)va_arg(va, unsigned long) : (unsigned long long)va_arg(va, unsigned int);
                std::snprintf(buf, sizeof buf, "%llu", v); pad(buf); break;
            }
            case 'x': case 'X': {
                unsigned long long v = lng ? (unsigned long long)va_arg(va, unsigned long) : (unsigned long long)va_arg(va, unsigned int);
                std::snprintf(buf, sizeof buf, conv == 'x' ? "%llx" : "%llX", v); pad(buf); break;
            }
            case 's': {
                const char* s = va_arg(va, const char*);
                std::string t = s ? s : "(null)";
                if (prec >= 0 && (int)t.size() > prec) t.resize((size_t)prec);
                pad(t); break;
            }
            case 'U': { PyObject* o = va_arg(va, PyObject*); out += o ? o->s : ""; break; }
            case 'S': { PyObject* o = va_arg(va, PyObject*); out += PyObject_Str(o)->s; break; }
            case 'R': { PyObject* o = va_arg(va, PyObject*); out += PyObject_Repr(o)->s; break; }
            case 'V': { PyObject* o = va_arg(va, PyObject*); const char* s = va_arg(va, const char*); out += o ? o->s : (s ? s : ""); break; }
            default: out += '%'; out += conv; break;
        }
    }
    return pyf_str(out);
}
PyObject* PyUnicode_FromFormat(const char* fmt, ...) {
    va_list va;
    va_start(va, fmt);
    PyObject* r = PyUnicode_FromFormatV(fmt, va);
    va_end(va);
    return r;
}
static PyObject* PyUnicode_DecodeUTF8Stateful(const char* s, Py_ssize_t n, const char* errors, Py_ssize_t*) {
    return PyUnicode_DecodeUTF8(s, n, errors);
}

// ── ints, dicts, sets, lists ───────────────────────────────────────────────
static std::string cont_key(PyObject* k) {
    if (k->kind == OB_INT) return "i" + std::to_string(k->ival);
    return "s" + k->s;
}
static PyCont* new_cont() {
    if (!t_pool) pyf_new(OB_NONE);   // (sets up the fallback pool)
    t_pool->conts.push_back(std::make_unique<PyCont>());
    return t_pool->conts.back().get();
}
PyObject* PyLong_FromLongLong(long long v) {
    PyObject* o = pyf_new(OB_INT);
    o->ival = v;
    o->s = std::to_string(v);
    return o;
}
PyObject* PyLong_FromLong(long v) { return PyLong_FromLongLong(v); }
PyObject* PyDict_New() { PyObject* o = pyf_new(OB_DICT); o->cont = new_cont(); return o; }
static int cont_set(PyObject* d, PyObject* k, PyObject* v) {
    PyCont* c = d->cont;
    std::string key = cont_key(k);
    auto it = c->idx.find(key);
    if (it != c->idx.end() && c->live[it->second]) { c->vals[it->second] = v; return 0; }
    c->idx[key] = c->keys.size();
    c->keys.push_back(k); c->vals.push_back(v); c->live.push_back(1); c->n++;
    return 0;
}
static int cont_find(PyObject* d, PyObject* k, size_t& at) {
    auto it = d->cont->idx.find(cont_key(k));
    if (it == d->cont->idx.end() || !d->cont->live[it->second]) return 0;
    at = it->second;
    return 1;
}
static int cont_del(PyObject* d, PyObject* k) {
    size_t at;
    if (!cont_find(d, k, at)) return 0;
    d->cont->live[at] = 0;
    d->cont->idx.erase(cont_key(k));
    d->cont->n--;
    return 1;
}
int PyDict_SetItem(PyObject* d, PyObject* k, PyObject* v) { return cont_set(d, k, v); }
PyObject* PyDict_GetItemWithError(PyObject* d, PyObject* k) { size_t at; return cont_find(d, k, at) ? d->cont->vals[at] : nullptr; }
int PyDict_Next(PyObject* d, Py_ssize_t* pos, PyObject** k, PyObject** v) {
    PyCont* c = d->cont;
    while ((size_t)*pos < c->keys.size()) {
        size_t i = (size_t)(*pos)++;
        if (!c->live[i]) continue;
        if (k) *k = c->keys[i];
        if (v) *v = c->vals[i];
        return 1;
    }
    return 0;
}
int PyDict_DelItemString(PyObject* d, const char* k) { PyObject* key = PyUnicode_FromString(k); return cont_del(d, key) ? 0 : -1; }
PyObject* PySet_New(PyObject* iterable) {
    PyObject* o = pyf_new(OB_SET);
    o->cont = new_cont();
    if (iterable && iterable->cont) {
        PyCont* c = iterable->cont;
        for (size_t i = 0; i < c->keys.size(); i++) if (c->live[i]) cont_set(o, c->keys[i], Py_None);
    }
    return o;
}
int PySet_Add(PyObject* s, PyObject* k) { return cont_set(s, k, Py_None); }
int PySet_Discard(PyObject* s, PyObject* k) { return cont_del(s, k); }
int PySet_Contains(PyObject* s, PyObject* k) { size_t at; return cont_find(s, k, at); }
Py_ssize_t PySet_Size(PyObject* s) { return (Py_ssize_t)s->cont->n; }
PyObject* PyNumber_InPlaceOr(PyObject* a, PyObject* b) {
    PyCont* c = b->cont;
    for (size_t i = 0; i < c->keys.size(); i++) if (c->live[i]) cont_set(a, c->keys[i], Py_None);
    return a;
}
PyObject* PyObject_GetIter(PyObject* o) {
    PyObject* it = pyf_new(OB_ITER);
    it->base = o;
    it->ival = 0;
    return it;
}
PyObject* PyIter_Next(PyObject* it) {
    PyObject* o = it->base;
    if (o->kind == OB_LIST || o->kind == OB_TUPLE)
        return (size_t)it->ival < o->items.size() ? o->items[(size_t)it->ival++] : nullptr;
    PyCont* c = o->cont;
    while ((size_t)it->ival < c->keys.size()) {
        size_t i = (size_t)it->ival++;
        if (c->live[i]) return c->keys[i];
    }
    return nullptr;
}
PyObject* PyList_New(Py_ssize_t n) { PyObject* o = pyf_new(OB_LIST); o->items.resize((size_t)n, nullptr); return o; }
int PyList_Append(PyObject* l, PyObject* v) { l->items.push_back(v); return 0; }
int PyList_SetSlice(PyObject* l, Py_ssize_t a, Py_ssize_t b, PyObject* v) {
    if (b > (Py_ssize_t)l->items.size()) b = (Py_ssize_t)l->items.size();
    l->items.erase(l->items.begin() + a, l->items.begin() + b);
    if (v) l->items.insert(l->items.begin() + a, v->items.begin(), v->items.end());
    return 0;
}
PyObject* pyf_id(const char* s) {
    static std::unordered_map<std::string, std::unique_ptr<PyObject>> ids;
    static std::mutex mu;
    std::lock_guard<std::mutex> lock(mu);
    auto& p = ids[s];
    if (!p) { p = std::make_unique<PyObject>(); p->kind = OB_STR; p->s = s; }
    return p.get();
}

// ── bytes ──────────────────────────────────────────────────────────────────
PyObject* PyBytes_FromStringAndSize(const char* s, Py_ssize_t n) {
    PyObject* o = pyf_new(OB_BYTES);
    if (s) o->s.assign(s, (size_t)n);
    else o->s.assign((size_t)n, '\0');
    return o;
}
void PyBytes_Concat(PyObject** a, PyObject* b) {
    if (!*a) return;
    if (!b) { *a = nullptr; return; }
    PyObject* r = PyBytes_FromStringAndSize((*a)->s.data(), (Py_ssize_t)(*a)->s.size());
    r->s += b->s;
    *a = r;
}

// ── the arena ──────────────────────────────────────────────────────────────
void* _PyArena_Malloc_(PyArena* a, size_t n) {
    n = (n + 15) & ~(size_t)15;
    if (a->blocks.empty() || a->used + n > a->cap) {
        size_t cap = n > 65536 ? n : 65536;
        char* b = (char*)std::malloc(cap);
        if (!b) return nullptr;
        a->blocks.push_back(b);
        a->used = 0;
        a->cap = cap;
    }
    void* r = a->blocks.back() + a->used;
    a->used += n;
    return r;
}

// ── Nython's helpers for the ported files ──────────────────────────────────
// CPython's SyntaxError args: (msg, (filename, lineno, offset, text, end_lineno, end_offset))
static PyObject* pyf_syntax_args(PyObject* msg, PyObject* filename, Py_ssize_t lineno, Py_ssize_t offset,
                                 PyObject* text, Py_ssize_t end_lineno, Py_ssize_t end_offset) {
    PyObject* info = pyf_new(OB_TUPLE);
    info->items = {filename ? filename : Py_None, pyf_int(lineno), pyf_int(offset), text ? text : Py_None,
                   pyf_int(end_lineno), pyf_int(end_offset)};
    PyObject* t = pyf_new(OB_TUPLE);
    t->items = {msg, info};
    return t;
}
// _PyErr_ProgramDecodedTextObject: line `lineno` of the file `filename`
// names, read from the file system (CPython reads it from there too, even
// when the source compiled was other text), newline included; NULL when
// there is no such file or line
static PyObject* pyf_program_text(PyObject* filename, int lineno) {
    if (!filename || lineno <= 0 || filename->s.empty() || filename->s[0] == '<') return nullptr;
    std::ifstream f(filename->s, std::ios::binary);
    if (!f) return nullptr;
    std::string line;
    int i = 0;
    while (i < lineno && std::getline(f, line)) {
        i++;
        if (i < lineno) continue;
        if (!f.eof()) line += '\n';
        // universal newlines: "\r\n" and "\r" read as "\n"
        if (line.size() >= 2 && line[line.size() - 2] == '\r') line.erase(line.size() - 2, 1);
        return PyUnicode_DecodeUTF8(line.data(), (Py_ssize_t)line.size(), "replace");
    }
    return nullptr;
}
static PyObject* pyf_nfkc(PyObject* id) {
    return pyf_str(nyucd::normalize_utf8(nyucd::NFKC, id->s));
}

// The codecs string_parser.c calls: CPython's unicode-escape decoder
// (Objects/unicodeobject.c, strict errors: the UnicodeDecodeError it would
// raise, its str() the value) and the bytes one (Objects/bytesobject.c)
#define MAX_UNICODE 0x10ffff
#define Py_ISALPHA(c) (std::isalpha((unsigned char)(c)) != 0)
#define Py_ISXDIGIT(c) (std::isxdigit((unsigned char)(c)) != 0)
static void unicode_decode_error(const char* codec, const char* s, Py_ssize_t start, Py_ssize_t end, const char* reason) {
    if (end == start + 1)
        PyErr_Format(PyExc_UnicodeDecodeError, "'%s' codec can't decode byte 0x%02x in position %zd: %s", codec,
                     (int)(unsigned char)s[start], start, reason);
    else
        PyErr_Format(PyExc_UnicodeDecodeError, "'%s' codec can't decode bytes in position %zd-%zd: %s", codec, start,
                     end - 1, reason);
}
static PyObject* _PyUnicode_DecodeUnicodeEscapeInternal(const char* s, Py_ssize_t size, const char* errors,
                                                        Py_ssize_t* consumed, const char** first_invalid_escape) {
    const char* starts = s;
    std::string out;
    *first_invalid_escape = NULL;
    const char* end = s + size;
    while (s < end) {
        unsigned char c = (unsigned char)*s++;
        Py_UCS4 ch;
        int count;
        const char* message;
        if (c != '\\') { put_utf8(out, c); continue; }
        Py_ssize_t startinpos = s - starts - 1;
        if (s >= end) { message = "\\ at end of string"; goto incomplete; }
        c = (unsigned char)*s++;
        switch (c) {
            case '\n': continue;
            case '\\': out += '\\'; continue;
            case '\'': out += '\''; continue;
            case '\"': out += '\"'; continue;
            case 'b': out += '\b'; continue;
            case 'f': out += '\014'; continue;
            case 't': out += '\t'; continue;
            case 'n': out += '\n'; continue;
            case 'r': out += '\r'; continue;
            case 'v': out += '\013'; continue;
            case 'a': out += '\007'; continue;
            case '0': case '1': case '2': case '3':
            case '4': case '5': case '6': case '7':
                ch = c - '0';
                if (s < end && '0' <= *s && *s <= '7') {
                    ch = (ch << 3) + *s++ - '0';
                    if (s < end && '0' <= *s && *s <= '7') ch = (ch << 3) + *s++ - '0';
                }
                if (ch > 0377 && *first_invalid_escape == NULL) *first_invalid_escape = s - 3;
                put_utf8(out, ch);
                continue;
            case 'x': count = 2; message = "truncated \\xXX escape"; goto hexescape;
            case 'u': count = 4; message = "truncated \\uXXXX escape"; goto hexescape;
            case 'U':
                count = 8;
                message = "truncated \\UXXXXXXXX escape";
            hexescape:
                for (ch = 0; count; ++s, --count) {
                    if (s >= end) goto incomplete;
                    c = (unsigned char)*s;
                    ch <<= 4;
                    if (c >= '0' && c <= '9') ch += c - '0';
                    else if (c >= 'a' && c <= 'f') ch += c - ('a' - 10);
                    else if (c >= 'A' && c <= 'F') ch += c - ('A' - 10);
                    else goto error;
                }
                if (ch > MAX_UNICODE) { message = "illegal Unicode character"; goto error; }
                put_utf8(out, ch);
                continue;
            case 'N':
                message = "malformed \\N character escape";
                if (s >= end) goto incomplete;
                if (*s == '{') {
                    const char* start = ++s;
                    while (s < end && *s != '}') s++;
                    if (s >= end) goto incomplete;
                    size_t namelen = (size_t)(s - start);
                    if (namelen) {
                        s++;
                        uint32_t cp = 0;
                        if (nyuni::lookup(std::string(start, namelen), cp)) { put_utf8(out, cp); continue; }
                        message = "unknown Unicode character name";
                    }
                }
                goto error;
            default:
                if (*first_invalid_escape == NULL) *first_invalid_escape = s - 1;
                out += '\\';
                put_utf8(out, c);
                continue;
        }
    incomplete:
        if (consumed) { *consumed = startinpos; break; }
    error:
        unicode_decode_error("unicodeescape", starts, startinpos, s - starts, message);
        return NULL;
    }
    return pyf_str(out);
}
static PyObject* _PyBytes_DecodeEscape(const char* s, Py_ssize_t len, const char* errors, const char** first_invalid_escape) {
    std::string out;
    *first_invalid_escape = NULL;
    const char* end = s + len;
    while (s < end) {
        if (*s != '\\') { out += *s++; continue; }
        s++;
        if (s == end) { PyErr_SetString(PyExc_ValueError, "Trailing \\ in string"); return NULL; }
        int c;
        switch (*s++) {
            case '\n': break;
            case '\\': out += '\\'; break;
            case '\'': out += '\''; break;
            case '\"': out += '\"'; break;
            case 'b': out += '\b'; break;
            case 'f': out += '\014'; break;
            case 't': out += '\t'; break;
            case 'n': out += '\n'; break;
            case 'r': out += '\r'; break;
            case 'v': out += '\013'; break;
            case 'a': out += '\007'; break;
            case '0': case '1': case '2': case '3':
            case '4': case '5': case '6': case '7':
                c = s[-1] - '0';
                if (s < end && '0' <= *s && *s <= '7') {
                    c = (c << 3) + *s++ - '0';
                    if (s < end && '0' <= *s && *s <= '7') c = (c << 3) + *s++ - '0';
                }
                if (c > 0377 && *first_invalid_escape == NULL) *first_invalid_escape = s - 3;
                out += (char)c;
                break;
            case 'x':
                if (s + 1 < end && Py_ISXDIGIT(s[0]) && Py_ISXDIGIT(s[1])) {
                    auto hv = [](char h) { return h <= '9' ? h - '0' : (h | 0x20) - 'a' + 10; };
                    out += (char)((hv(s[0]) << 4) + hv(s[1]));
                    s += 2;
                    break;
                }
                PyErr_Format(PyExc_ValueError, "invalid \\x escape at position %zd", s - 2 - (end - len));
                return NULL;
            default:
                if (*first_invalid_escape == NULL) *first_invalid_escape = s - 1;
                out += '\\';
                s--;
        }
    }
    return PyBytes_FromStringAndSize(out.data(), (Py_ssize_t)out.size());
}

struct _PyUnicodeWriter { std::string s; };
static void _PyUnicodeWriter_Init(_PyUnicodeWriter* w) { w->s.clear(); }
static int _PyUnicodeWriter_WriteStr(_PyUnicodeWriter* w, PyObject* o) { w->s += o->s; return 0; }
static void _PyUnicodeWriter_Dealloc(_PyUnicodeWriter* w) { w->s.clear(); }
static PyObject* _PyUnicodeWriter_Finish(_PyUnicodeWriter* w) { return pyf_str(w->s); }

#include "pyfront/token.inc"
GENERATE_ASDL_SEQ_CONSTRUCTOR(generic, void*)
GENERATE_ASDL_SEQ_CONSTRUCTOR(identifier, PyObject*)
GENERATE_ASDL_SEQ_CONSTRUCTOR(int, int)
#include "pyfront/ast_ctors.inc"
#include "pyfront/tokenizer.inc"
#include "pyfront/pegen.inc"
#include "pyfront/pegen_errors.inc"
#include "pyfront/string_parser.inc"
#include "pyfront/action_helpers.inc"

// ── the driver ─────────────────────────────────────────────────────────────
// The exception that is current, as an Error (SyntaxError's fields from its
// args tuple, as SyntaxError.__init__ takes them)
static void take_error(Error* e) {
    *e = Error();
    PyObject* t = t_err.type;
    PyObject* v = t_err.value;
    e->type = t ? t->s : "SyntaxError";
    if (v && v->kind == OB_TUPLE && v->items.size() == 2 && v->items[1]->kind == OB_TUPLE) {
        e->msg = v->items[0]->s;
        e->short_args = v->s == "attrs";
        auto& it = v->items[1]->items;
        auto num = [](PyObject* o, bool& has, int64_t& out) {
            has = o && o->kind == OB_INT;
            out = has ? std::strtoll(o->s.c_str(), nullptr, 10) : 0;
        };
        if (it.size() >= 4) {
            e->filename = it[0] && it[0]->kind == OB_STR ? it[0]->s : std::string();
            num(it[1], e->has_lineno, e->lineno);
            num(it[2], e->has_offset, e->offset);
            e->has_text = it[3] && it[3]->kind == OB_STR;
            if (e->has_text) e->text = it[3]->s;
        }
        if (it.size() >= 6) {
            num(it[4], e->has_end_lineno, e->end_lineno);
            num(it[5], e->has_end_offset, e->end_offset);
        }
    } else if (v) {
        e->msg = PyObject_Str(v)->s;
    }
}

static int parser_flags_of(int cf) {
    int f = 0;
    if (cf & CF_DONT_IMPLY_DEDENT) f |= PyPARSE_DONT_IMPLY_DEDENT;
    if (cf & CF_BARRY_AS_BDFL) f |= PyPARSE_BARRY_AS_BDFL;
    if (cf & CF_TYPE_COMMENTS) f |= PyPARSE_TYPE_COMMENTS;
    if (cf & CF_ALLOW_INCOMPLETE_INPUT) f |= PyPARSE_ALLOW_INCOMPLETE_INPUT;
    return f;
}
static int start_rule_of(Mode m) {
    return m == EXEC ? Py_file_input : m == EVAL ? Py_eval_input : m == SINGLE ? Py_single_input : Py_func_type_input;
}

// one parse's state: its pool, its arena, its tokenizer and parser
struct Session {
    Pool pool;
    Pool* saved_pool;
    ErrState saved_err;
    PyArena arena;
    tok_state* tok = nullptr;
    Parser* p = nullptr;
    Session() : saved_pool(t_pool), saved_err(t_err) { t_pool = &pool; PyErr_Clear(); }
    ~Session() {
        if (p) _PyPegen_Parser_Free(p);
        if (tok) _PyTokenizer_Free(tok);
        t_pool = saved_pool;
        t_err = saved_err;
    }
    // the source tokenized and parsed by CPython's run_parser; the module, or
    // NULL with the exception current
    mod_ty parse(const std::string& source, const std::string& filename, Mode mode, int cf_flags) {
        int start_rule = start_rule_of(mode);
        tok = _PyTokenizer_FromUTF8(source.c_str(), start_rule == Py_file_input, 0);
        if (!tok) { PyErr_NoMemory(); return nullptr; }
        tok->filename = pyf_str(filename);
        tok->report_warnings = 0;
        p = _PyPegen_Parser_New(tok, start_rule, parser_flags_of(cf_flags), 12, nullptr, &arena);
        if (!p) return nullptr;
        return (mod_ty)_PyPegen_run_parser(p);
    }
};

// ── what symtable.c and future.c need ──────────────────────────────────────
PyObject PyExc_RecursionError_(OB_TYPE, "RecursionError", &PyExc_Exception_);
#define PyExc_RecursionError (&PyExc_RecursionError_)
#define C_RECURSION_LIMIT 10000
struct _symtable_entry;
static struct _symtable_entry* pyf_new_ste();
// PyErr_SyntaxLocationObjectEx: the current SyntaxError gets its location
// as attributes (its args stay (msg,)); the text is the file's line, when
// the filename names a readable file
static void PyErr_SyntaxLocationObjectEx(PyObject* filename, int lineno, int col_offset, int end_lineno,
                                         int end_col_offset) {
    PyObject* msg = t_err.value && t_err.value->kind == OB_STR ? t_err.value : PyUnicode_FromString("");
    PyObject* text = filename ? pyf_program_text(filename, lineno) : nullptr;
    PyObject* info = pyf_new(OB_TUPLE);
    info->items = {filename ? filename : Py_None, PyLong_FromLong(lineno),
                   col_offset >= 0 ? PyLong_FromLong(col_offset) : Py_None, text ? text : Py_None,
                   end_lineno >= 0 ? PyLong_FromLong(end_lineno) : Py_None,
                   end_col_offset >= 0 ? PyLong_FromLong(end_col_offset) : Py_None};
    PyObject* v = pyf_new(OB_TUPLE);
    v->items = {msg, info};
    v->s = "attrs";   // the location is attributes: args is (msg,)
    t_err.value = v;
}
static void PyErr_RangedSyntaxLocationObject(PyObject* filename, int lineno, int col_offset, int end_lineno,
                                             int end_col_offset) {
    PyErr_SyntaxLocationObjectEx(filename, lineno, col_offset, end_lineno, end_col_offset);
}
static void PyErr_SyntaxLocationObject(PyObject* filename, int lineno, int col_offset) {
    PyErr_SyntaxLocationObjectEx(filename, lineno, col_offset, lineno, -1);
}
static PyObject* _Py_Mangle(PyObject* privateobj, PyObject* ident) {
    if (privateobj == NULL || !PyUnicode_Check(privateobj) || ident->s.size() < 2 || ident->s[0] != '_' ||
        ident->s[1] != '_')
        return ident;
    const std::string& n = ident->s;
    if ((n[n.size() - 1] == '_' && n[n.size() - 2] == '_') || n.find('.') != std::string::npos) return ident;
    size_t ipriv = 0;
    const std::string& pv = privateobj->s;
    while (ipriv < pv.size() && pv[ipriv] == '_') ipriv++;
    if (ipriv == pv.size()) return ident;
    return pyf_str("_" + pv.substr(ipriv) + n);
}
static PyObject* _PyAST_GetDocString(asdl_stmt_seq* body) {
    if (!asdl_seq_LEN(body)) return NULL;
    stmt_ty st = (stmt_ty)asdl_seq_GET(body, 0);
    if (st->kind != Expr_kind) return NULL;
    expr_ty e = st->v.Expr.value;
    if (e->kind == Constant_kind && PyUnicode_CheckExact(e->v.Constant.value)) return e->v.Constant.value;
    return NULL;
}

#include "pyfront/symtable.inc"
#include "pyfront/future.inc"

static struct _symtable_entry* pyf_new_ste() {
    if (!t_pool) pyf_new(OB_NONE);
    auto* e = new _symtable_entry();
    e->kind = OB_STE;
    t_pool->extra.emplace_back(e);
    return e;
}

#include "pyfront/checks.inc"

bool check(const std::string& source, const std::string& filename, Mode mode, int cf_flags, Error* err,
           bool compile_checks) {
    Session s;
    // compile()'s own check of a str source (_Py_SourceAsString)
    if (source.find('\0') != std::string::npos) {
        if (err) { *err = Error(); err->msg = "source code string cannot contain null bytes"; }
        return false;
    }
    mod_ty mod = s.parse(source, filename, mode, cf_flags);
    if (!mod) {
        if (err) {
            take_error(err);
            if (s.p && s.p->reach_type >= 0) {
                err->from_parser = true;
                err->reach_line = s.p->reach_lineno;
                err->reach_col = s.p->reach_col;
                // (a tokenizer error's token has no place: the error's own)
                if (err->reach_col < 0 || err->reach_line <= 0) {
                    err->reach_line = err->has_lineno ? (int)err->lineno : 1;
                    err->reach_col = 0;
                    if (err->has_offset && err->offset > 0) {
                        // characters to bytes, converted back below
                        size_t at = 0;
                        for (int l = 1; l < err->reach_line && at != std::string::npos; l++) {
                            at = source.find('\n', at);
                            if (at != std::string::npos) at++;
                        }
                        int64_t chars = 0;
                        size_t b = at;
                        while (at != std::string::npos && b < source.size() && chars < err->offset - 1 && source[b] != '\n') {
                            b++;
                            while (b < source.size() && ((unsigned char)source[b] & 0xC0) == 0x80) b++;
                            chars++;
                        }
                        if (at != std::string::npos) err->reach_col = (int)(b - at);
                    }
                }
                // bytes to characters, in that line of the source
                size_t at = 0;
                for (int l = 1; l < err->reach_line && at != std::string::npos; l++) {
                    at = source.find('\n', at);
                    if (at != std::string::npos) at++;
                }
                if (at != std::string::npos) {
                    int chars = 0;
                    for (int b = 0; b < err->reach_col && at + (size_t)b < source.size(); b++)
                        if (((unsigned char)source[at + (size_t)b] & 0xC0) != 0x80) chars++;
                    err->reach_col = chars;
                }
                int t = s.p->reach_type;
                err->reach_eol = t == NEWLINE || t == ENDMARKER || t == INDENT || t == DEDENT;
            }
        }
        return false;
    }
    if (compile_checks && !compile_check(mod, filename, mode, cf_flags, s.p)) {
        if (err) take_error(err);
        return false;
    }
    return true;
}

// ── what the Lexer reads (ModeScope, Suppress) ─────────────────────────────
static thread_local Mode t_mode = EXEC;
static thread_local int t_flags = 0;
static thread_local bool t_checks = true;
static thread_local int t_suppress = 0;
ModeScope::ModeScope(Mode m, int cf_flags, bool compile_checks)
    : saved_mode(t_mode), saved_flags(t_flags), saved_checks(t_checks) {
    t_mode = m;
    t_flags = cf_flags;
    t_checks = compile_checks;
}
ModeScope::~ModeScope() {
    t_mode = saved_mode;
    t_flags = saved_flags;
    t_checks = saved_checks;
}
Suppress::Suppress() { t_suppress++; }
Suppress::~Suppress() { t_suppress--; }
bool suppressed() { return t_suppress > 0; }
Mode current_mode() { return t_mode; }
int current_flags() { return t_flags; }
bool current_compile_checks() { return t_checks; }
const char* mode_name(Mode m) { return m == EVAL ? "eval" : m == SINGLE ? "single" : m == FUNC_TYPE ? "func_type" : "exec"; }

std::string encode(const Error& e, const std::string& source, Mode m) {
    nython::NySyntaxParts p;
    p.type = e.type;
    p.msg = e.msg;
    p.has_filename = true;   // (the front end always names it)
    p.filename = e.filename;
    p.has_lineno = e.has_lineno; p.lineno = e.lineno;
    p.has_offset = e.has_offset; p.offset = e.offset;
    p.has_text = e.has_text; p.text = e.text;
    p.has_end_lineno = e.has_end_lineno; p.end_lineno = e.end_lineno;
    p.has_end_offset = e.has_end_offset; p.end_offset = e.end_offset;
    p.short_args = e.short_args;
    p.mode = mode_name(m);
    p.source = source;
    if (!p.source.empty() && p.source.back() == '\0') p.source.pop_back();
    return nython::ny_syntax_encode(p);
}

bool common_error(const std::string& source_in, const std::string& filename, int line, int col, Error* out) {
    // (the text without the NUL SourceCode ends it with)
    std::string source = source_in;
    if (!source.empty() && source.back() == '\0') source.pop_back();
    if (source.find('\0') != std::string::npos) return false;
    Error e;
    if (check(source, filename, EXEC, 0, &e, false)) return false;
    if (!e.from_parser) return false;
    // the place the parser reached; past the end of a line for a NEWLINE
    // (Nython reports a line's end at the next line's start)
    int rl = e.reach_line, rc = e.reach_col + 1;
    if (e.reach_eol && rc > 1) { rl++; rc = 1; }
    if (rl < line || (rl == line && rc < col)) return false;
    *out = e;
    return true;
}

// ── the printed form (pythonrun.c) ─────────────────────────────────────────
static std::string error_text(int64_t offset, int64_t end_offset, const std::string& text_in) {
    std::string out;
    int64_t caret_repetitions = (end_offset > 0 && end_offset > offset) ? end_offset - offset : 1;
    const char* text = text_in.c_str();
    offset--;
    while (*text == ' ' || *text == '\t' || *text == '\f') { text++; offset--; }
    int64_t len = (int64_t)std::strlen(text);
    if (len > 0 && text[len - 1] == '\n') len--;
    if (offset > len) offset = len;
    for (;;) {
        const char* nl = std::strchr(text, '\n');
        if (nl == NULL) break;
        int64_t inl = nl - text;
        if (inl >= offset) break;
        inl += 1;
        text += inl;
        len -= inl;
        offset -= inl;
    }
    out += "    ";
    out += text;
    if (text[len] != '\n') out += "\n";
    if (offset < 0) return out;
    out += "    ";
    while (--offset >= 0) out += " ";
    for (int64_t i = 0; i < caret_repetitions; i++) out += "^";
    out += "\n";
    return out;
}
std::string format(const Error& e) {
    std::string out;
    if (e.has_lineno || !e.filename.empty()) {
        out += "  File \"" + (e.filename.empty() ? std::string("<string>") : e.filename) + "\", line " +
               (e.has_lineno ? std::to_string(e.lineno) : std::string("None")) + "\n";
        if (e.has_text) {
            int64_t offset = e.has_offset ? e.offset : -1;
            int64_t end_lineno = e.type == "SyntaxError" && e.has_end_lineno ? e.end_lineno : e.lineno;
            int64_t end_offset = e.type == "SyntaxError" && e.has_end_offset ? e.end_offset : -1;
            int64_t line_size = (int64_t)e.text.size();
            if (end_lineno > e.lineno) end_offset = line_size;
            if (end_offset > line_size + 1) end_offset = line_size + 1;
            out += error_text(offset, end_offset, e.text);
        }
    }
    out += e.type + ": " + e.msg + "\n";
    return out;
}

#include "pyfront/repair.inc"

// ── the cache of checked sources (PEP 3147 / PEP 552's checked hashes) ─────
// One small text file per source:
//   nython-pyfront <kCacheVersion>
//   key <mode> <flags> <checks> <size> <fnv1a-64 of the bytes, hex>
// The version names the front end (CPython 3.12.3's, and Nython's revision
// of it: raise kCacheRevision whenever what the front end accepts changes).
static const int kCacheRevision = 1;
static std::mutex g_cache_mu;
static thread_local int t_cache_scope = 0;
CacheScope::CacheScope() { t_cache_scope++; }
CacheScope::~CacheScope() { t_cache_scope--; }
static bool g_cache_write = true;
static std::string g_cache_prefix;

void set_cache_policy(bool write, const std::string& prefix) {
    std::lock_guard<std::mutex> lock(g_cache_mu);
    g_cache_write = write;
    g_cache_prefix = prefix;
}
static uint64_t fnv1a64(const std::string& s) {
    uint64_t h = 1469598103934665603ULL;
    for (unsigned char c : s) {
        h ^= c;
        h *= 1099511628211ULL;
    }
    return h;
}
static std::string cache_key(const std::string& source, Mode mode, int cf_flags, bool compile_checks) {
    char buf[160];
    std::snprintf(buf, sizeof buf, "key %s %d %d %llu %016llx", mode_name(mode), cf_flags, compile_checks ? 1 : 0,
                  (unsigned long long)source.size(), (unsigned long long)fnv1a64(source));
    return buf;
}
static std::string cache_version() {
    return "nython-pyfront CPython-3.12.3+nython-" + std::to_string(kCacheRevision);
}
static bool is_sep(char c) {
#ifdef _WIN32
    return c == '/' || c == '\\';
#else
    return c == '/';
#endif
}
std::string cache_path(const std::string& path) {
    std::string prefix;
    {
        std::lock_guard<std::mutex> lock(g_cache_mu);
        prefix = g_cache_prefix;
    }
    size_t cut = path.size();
    while (cut > 0 && !is_sep(path[cut - 1])) cut--;
    std::string dir = path.substr(0, cut), name = path.substr(cut);
    if (name.empty()) return std::string();
    if (prefix.empty()) return dir + "__pycache__/" + name + ".nython-pyfront";
    // under the prefix, the source's absolute directory (CPython's
    // _bootstrap_external.cache_from_source)
    std::string abs = dir;
#ifdef _WIN32
    char full[4096];
    if (_fullpath(full, dir.empty() ? "." : dir.c_str(), sizeof full)) abs = full;
    // the drive dropped, as cache_from_source does (C:\src\m.py -> PREFIX\src\m.py)
    if (abs.size() >= 2 && abs[1] == ':' && !is_sep(abs[0])) abs.erase(0, 2);
#else
    if (abs.empty() || abs[0] != '/') {
        char cwd[4096];
        if (getcwd(cwd, sizeof cwd)) abs = std::string(cwd) + "/" + dir;
    }
#endif
    // ("./" segments of a relative name dropped)
    for (size_t at; (at = abs.find("/./")) != std::string::npos;) abs.erase(at, 2);
    if (abs.size() >= 2 && abs.compare(abs.size() - 2, 2, "/.") == 0) abs.erase(abs.size() - 1);
    while (!abs.empty() && is_sep(abs[0])) abs.erase(0, 1);
    std::string p = prefix;
    if (!p.empty() && !is_sep(p.back())) p += '/';
    if (!abs.empty() && !is_sep(abs.back())) abs += '/';
    return p + abs + name + ".nython-pyfront";
}
bool cache_valid(const std::string& path, const std::string& source, Mode mode, int cf_flags, bool compile_checks) {
    std::string cp = cache_path(path);
    if (cp.empty()) return false;
    FILE* f = std::fopen(cp.c_str(), "rb");
    if (!f) return false;
    char buf[512];
    size_t n = std::fread(buf, 1, sizeof buf - 1, f);
    std::fclose(f);
    buf[n] = 0;
    std::string want = cache_version() + "\n" + cache_key(source, mode, cf_flags, compile_checks) + "\n";
    return std::string(buf, n) == want;
}
static bool make_dirs(const std::string& dir) {
    std::string cur;
    for (size_t i = 0; i < dir.size(); i++) {
        cur += dir[i];
        if ((is_sep(dir[i]) || i + 1 == dir.size()) && cur.size() > 1) {
#ifdef _WIN32
            if (cur.size() == 3 && cur[1] == ':') continue;
            _mkdir(cur.c_str());
#else
            ::mkdir(cur.c_str(), 0777);
#endif
        }
    }
    struct stat st;
    return ::stat(dir.c_str(), &st) == 0 && S_ISDIR(st.st_mode);
}
void cache_store(const std::string& path, const std::string& source, Mode mode, int cf_flags, bool compile_checks) {
    if (t_cache_scope <= 0) return;
    {
        std::lock_guard<std::mutex> lock(g_cache_mu);
        if (!g_cache_write) return;
    }
    std::string cp = cache_path(path);
    if (cp.empty()) return;
    size_t cut = cp.size();
    while (cut > 0 && !is_sep(cp[cut - 1])) cut--;
    if (cut > 0 && !make_dirs(cp.substr(0, cut - 1))) return;
    // written whole, then renamed into place (importlib's _write_atomic)
    std::string tmp = cp + "." + std::to_string((unsigned long long)fnv1a64(cp + std::to_string((long long)std::time(nullptr)))) + ".tmp";
    FILE* f = std::fopen(tmp.c_str(), "wb");
    if (!f) return;
    std::string body = cache_version() + "\n" + cache_key(source, mode, cf_flags, compile_checks) + "\n";
    bool ok = std::fwrite(body.data(), 1, body.size(), f) == body.size();
    ok = std::fclose(f) == 0 && ok;
#ifdef _WIN32
    if (ok) std::remove(cp.c_str());   // (rename does not replace there)
#endif
    if (!ok || std::rename(tmp.c_str(), cp.c_str()) != 0) std::remove(tmp.c_str());
}

// ── other entries of the same cache (the AST cache) ─────────────────────────
std::string cache_path_ext(const std::string& path, const char* ext) {
    std::string cp = cache_path(path);
    const std::string suffix = ".nython-pyfront";
    if (cp.size() < suffix.size()) return std::string();
    cp.resize(cp.size() - suffix.size());
    return cp + ext;
}
int cache_revision() { return kCacheRevision; }
bool cache_write_allowed() {
    if (t_cache_scope <= 0) return false;
    std::lock_guard<std::mutex> lock(g_cache_mu);
    return g_cache_write;
}
bool cache_blob_get(const std::string& path, const char* ext, std::string& out) {
    std::string cp = cache_path_ext(path, ext);
    if (cp.empty()) return false;
    FILE* f = std::fopen(cp.c_str(), "rb");
    if (!f) return false;
    std::fseek(f, 0, SEEK_END);
    long n = std::ftell(f);
    std::fseek(f, 0, SEEK_SET);
    bool ok = n > 0 && n < (1L << 30);
    if (ok) {
        out.resize((size_t)n);
        ok = std::fread(&out[0], 1, (size_t)n, f) == (size_t)n;
    }
    std::fclose(f);
    return ok;
}
bool cache_blob_put(const std::string& path, const char* ext, const std::string& data) {
    if (!cache_write_allowed()) return false;
    std::string cp = cache_path_ext(path, ext);
    if (cp.empty()) return false;
    size_t cut = cp.size();
    while (cut > 0 && !is_sep(cp[cut - 1])) cut--;
    if (cut > 0 && !make_dirs(cp.substr(0, cut - 1))) return false;
    std::string tmp = cp + "." + std::to_string((unsigned long long)fnv1a64(cp + std::to_string((long long)std::time(nullptr)) + std::to_string((long long)(uintptr_t)&cp))) + ".tmp";
    FILE* f = std::fopen(tmp.c_str(), "wb");
    if (!f) return false;
    bool ok = std::fwrite(data.data(), 1, data.size(), f) == data.size();
    ok = std::fclose(f) == 0 && ok;
#ifdef _WIN32
    if (ok) std::remove(cp.c_str());
#endif
    if (!ok || std::rename(tmp.c_str(), cp.c_str()) != 0) { std::remove(tmp.c_str()); return false; }
    return true;
}

static std::string json_str(const std::string& s) {
    std::string o = "\"";
    for (unsigned char c : s) {
        if (c == '"' || c == '\\') { o += '\\'; o += (char)c; }
        else if (c == '\n') o += "\\n";
        else if (c == '\t') o += "\\t";
        else if (c == '\r') o += "\\r";
        else if (c < 0x20) { char b[8]; std::snprintf(b, sizeof b, "\\u%04x", c); o += b; }
        else o += (char)c;
    }
    return o + "\"";
}
std::string to_json(const std::vector<Error>& errs) {
    std::string o = "[";
    auto num = [](bool h, int64_t v) { return h ? std::to_string(v) : std::string("null"); };
    for (size_t k = 0; k < errs.size(); k++) {
        const Error& e = errs[k];
        if (k) o += ", ";
        o += "{\"type\": " + json_str(e.type) + ", \"msg\": " + json_str(e.msg) + ", \"filename\": " +
             json_str(e.filename) + ", \"lineno\": " + num(e.has_lineno, e.lineno) + ", \"offset\": " +
             num(e.has_offset, e.offset) + ", \"end_lineno\": " + num(e.has_end_lineno, e.end_lineno) +
             ", \"end_offset\": " + num(e.has_end_offset, e.end_offset) + ", \"repairs\": [";
        for (size_t j = 0; j < e.repairs.size(); j++) {
            const Repair& r = e.repairs[j];
            if (j) o += ", ";
            o += "{\"cost\": " + std::to_string(r.cost) + ", \"describe\": " + json_str(r.describe()) + ", \"edits\": [";
            for (size_t q = 0; q < r.edits.size(); q++) {
                const Edit& d = r.edits[q];
                if (q) o += ", ";
                o += std::string("{\"kind\": \"") + (d.kind == 'i' ? "insert" : "delete") + "\", \"line\": " +
                     std::to_string(d.line) + ", \"col\": " + std::to_string(d.col) + ", \"text\": " + json_str(d.text) +
                     ", \"what\": " + json_str(d.what) + "}";
            }
            o += "]}";
        }
        o += "]}";
    }
    return o + "]";
}

} // namespace nypyfront

// ── for the engines: _ny_syntax_repairs (SyntaxError.ny_repairs, nylsp) ────
// _ny_syntax_repairs(source, mode, filename, max_errors) -> the errors
// repair() finds: [type, msg, lineno, offset, repairs], each repair
// [describe, cost, edits], each edit [kind, line, col, text] ("insert" /
// "delete"; line 1-based, col 0-based characters)
#ifndef NYPYFRONT_STANDALONE   // (tools that link this unit alone)
#include "NyConc.hpp"
namespace {
nyconc::Ret ny_syntax_repairs(nyconc::Engine&, const nyconc::Args& a) {
    using nyconc::Ret;
    if (a.size() < 1 || !a.is_string(0)) return Ret::lst({});
    std::string src = a.as_str(0);
    std::string m = a.size() > 1 && a.is_string(1) ? a.as_str(1) : "exec";
    std::string fn = a.size() > 2 && a.is_string(2) ? a.as_str(2) : "<string>";
    int max_errors = a.size() > 3 && a.is_number(3) ? (int)a.as_int(3) : 10;
    nypyfront::Mode mode = m == "eval" ? nypyfront::EVAL : m == "single" ? nypyfront::SINGLE
                         : m == "func_type" ? nypyfront::FUNC_TYPE : nypyfront::EXEC;
    std::vector<Ret> out;
    for (const nypyfront::Error& e : nypyfront::repair(src, fn, mode, max_errors < 1 ? 1 : max_errors)) {
        std::vector<Ret> reps;
        for (const nypyfront::Repair& r : e.repairs) {
            std::vector<Ret> eds;
            for (const nypyfront::Edit& d : r.edits)
                eds.push_back(Ret::lst({Ret::str(d.kind == 'i' ? "insert" : "delete"), Ret::integer(d.line),
                                        Ret::integer(d.col), Ret::str(d.text)}));
            reps.push_back(Ret::lst({Ret::str(r.describe()), Ret::integer(r.cost), Ret::lst(std::move(eds))}));
        }
        out.push_back(Ret::lst({Ret::str(e.type), Ret::str(e.msg), e.has_lineno ? Ret::integer(e.lineno) : Ret::none(),
                                e.has_offset ? Ret::integer(e.offset) : Ret::none(), Ret::lst(std::move(reps))}));
    }
    return Ret::lst(std::move(out));
}
struct Registrar {
    Registrar() { nyconc::register_extension("_ny_syntax_repairs", ny_syntax_repairs); }
};
Registrar g_registrar;
}  // namespace
#endif
