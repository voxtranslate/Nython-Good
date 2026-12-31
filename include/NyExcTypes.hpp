// NyExcTypes.hpp - the builtin exception hierarchy, shared by both engines.
//
// Both the interpreter and the VM used to treat every builtin exception name
// as unrelated to every other: `except ArithmeticError` never caught a
// ZeroDivisionError, `except LookupError` never caught a KeyError, and only
// the literal names Exception/BaseException/Error acted as catch-alls. This
// is the one table both consult, following Python's own hierarchy.
#pragma once
#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <unordered_map>
#include <vector>

namespace nython {

// Parent of a builtin exception class, "" for BaseException, or nullptr when
// the name is not a builtin exception class at all.
inline const char* ny_builtin_exc_parent(const std::string& name) {
    static const std::unordered_map<std::string, const char*> parents = {
        {"BaseException", ""},
        {"Exception", "BaseException"},
        {"SystemExit", "BaseException"},
        {"KeyboardInterrupt", "BaseException"},
        {"GeneratorExit", "BaseException"},
        {"Error", "Exception"},              // Nython's own generic name
        {"ArithmeticError", "Exception"},
        {"ZeroDivisionError", "ArithmeticError"},
        {"OverflowError", "ArithmeticError"},
        {"FloatingPointError", "ArithmeticError"},
        {"LookupError", "Exception"},
        {"KeyError", "LookupError"},
        {"IndexError", "LookupError"},
        {"ValueError", "Exception"},
        {"UnicodeError", "ValueError"},
        {"UnicodeDecodeError", "UnicodeError"},
        {"UnicodeEncodeError", "UnicodeError"},
        {"UnicodeTranslateError", "UnicodeError"},
        {"TypeError", "Exception"},
        {"AttributeError", "Exception"},
        {"NameError", "Exception"},
        {"UnboundLocalError", "NameError"},
        {"RuntimeError", "Exception"},
        {"NotImplementedError", "RuntimeError"},
        {"RecursionError", "RuntimeError"},
        {"OSError", "Exception"},
        {"IOError", "OSError"},
        {"FileNotFoundError", "OSError"},
        {"FileExistsError", "OSError"},
        {"PermissionError", "OSError"},
        {"TimeoutError", "OSError"},
        {"ConnectionError", "OSError"},
        {"ImportError", "Exception"},
        {"ModuleNotFoundError", "ImportError"},
        {"SyntaxError", "Exception"},
        {"IndentationError", "SyntaxError"},   // round 83: Python's (tokenize, tabnanny, ast)
        {"TabError", "IndentationError"},
        {"AssertionError", "Exception"},
        {"StopIteration", "Exception"},
        {"StopAsyncIteration", "Exception"},
        {"MemoryError", "Exception"},
        {"EOFError", "Exception"},
        {"BufferError", "Exception"},       // round 84: the buffer protocol's (memoryview)
        // The OS layer's typed errors (include/builtins/os.hpp raises them).
        {"EnvironmentError", "OSError"},
        {"IsADirectoryError", "OSError"},
        {"NotADirectoryError", "OSError"},
        {"InterruptedError", "OSError"},
        {"ChildProcessError", "OSError"},
        {"ProcessLookupError", "OSError"},
        {"BlockingIOError", "OSError"},
        {"BrokenPipeError", "ConnectionError"},
        {"ConnectionRefusedError", "ConnectionError"},
        {"ConnectionResetError", "ConnectionError"},
        {"ConnectionAbortedError", "ConnectionError"},
        // socket.gaierror / socket.herror (round 77, the network layer)
        {"gaierror", "OSError"},
        {"herror", "OSError"},
        // ssl's (round 77, src/builtins/tls.cpp)
        {"SSLError", "OSError"},
        {"SSLCertVerificationError", "SSLError"},
        {"SSLEOFError", "SSLError"},
        {"SSLZeroReturnError", "SSLError"},
        {"SSLWantReadError", "SSLError"},
        {"SSLWantWriteError", "SSLError"},
        {"SSLSyscallError", "SSLError"},
        // The concurrency runtime's (src/NyConc.cpp).
        {"DeadlockError", "RuntimeError"},
        {"LockOrderError", "RuntimeError"},
        // A BaseException, as in Python 3.8+: `except Exception` does not
        // swallow a cancellation.
        {"CancelledError", "BaseException"},
        {"ChannelClosedError", "Exception"},
        // weakref.proxy's error and the warning categories (round 77,
        // lib/weakref.ny, lib/warnings.ny): Python's builtins.
        {"ReferenceError", "Exception"},
        {"Warning", "Exception"},
        {"UserWarning", "Warning"},
        {"DeprecationWarning", "Warning"},
        {"PendingDeprecationWarning", "Warning"},
        {"SyntaxWarning", "Warning"},
        {"RuntimeWarning", "Warning"},
        {"FutureWarning", "Warning"},
        {"ImportWarning", "Warning"},
        {"UnicodeWarning", "Warning"},
        {"BytesWarning", "Warning"},
        {"ResourceWarning", "Warning"},
        {"EncodingWarning", "Warning"},
    };
    auto it = parents.find(name);
    return it == parents.end() ? nullptr : it->second;
}

inline bool ny_is_builtin_exc(const std::string& name) {
    return ny_builtin_exc_parent(name) != nullptr;
}

// True when builtin exception `name` is `want` or derives from it.
inline bool ny_builtin_exc_is(const std::string& name, const std::string& want) {
    std::string cur = name;
    for (int guard = 0; guard < 16 && !cur.empty(); guard++) {
        if (cur == want) return true;
        const char* p = ny_builtin_exc_parent(cur);
        if (!p) return false;
        cur = p;
    }
    return false;
}

// Every builtin exception class name, parents before children.
inline const std::vector<std::string>& ny_builtin_exc_names() {
    static const std::vector<std::string> names = {
        "BaseException", "Exception", "SystemExit", "KeyboardInterrupt",
        "GeneratorExit", "Error", "ArithmeticError", "ZeroDivisionError",
        "OverflowError", "FloatingPointError", "LookupError", "KeyError",
        "IndexError", "ValueError", "UnicodeError", "UnicodeDecodeError",
        "UnicodeEncodeError", "UnicodeTranslateError", "TypeError",
        "AttributeError", "NameError", "UnboundLocalError", "RuntimeError",
        "NotImplementedError", "RecursionError", "OSError", "IOError",
        "FileNotFoundError", "FileExistsError", "PermissionError",
        "TimeoutError", "ConnectionError", "ImportError",
        "ModuleNotFoundError", "SyntaxError", "IndentationError", "TabError", "AssertionError",
        "StopIteration", "StopAsyncIteration", "MemoryError", "EOFError", "BufferError", "EnvironmentError",
        "SSLError", "SSLCertVerificationError", "SSLEOFError", "SSLZeroReturnError",
        "SSLWantReadError", "SSLWantWriteError", "SSLSyscallError",
        "IsADirectoryError", "NotADirectoryError", "InterruptedError",
        "ChildProcessError", "ProcessLookupError", "BlockingIOError",
        "BrokenPipeError", "ConnectionRefusedError", "ConnectionResetError",
        "ConnectionAbortedError", "gaierror", "herror",
        "DeadlockError", "LockOrderError", "CancelledError", "ChannelClosedError",
        "ReferenceError", "Warning", "UserWarning", "DeprecationWarning",
        "PendingDeprecationWarning", "SyntaxWarning", "RuntimeWarning", "FutureWarning",
        "ImportWarning", "UnicodeWarning", "BytesWarning", "ResourceWarning", "EncodingWarning",
    };
    return names;
}

// Splits "Type: message" when Type is a builtin exception class name - the
// form runtime errors are reported in on the VM - and "__exc__:Type:message",
// the interpreter's tagged form. Returns false for anything else.
inline bool ny_split_exc_message(const std::string& m, std::string& type, std::string& msg) {
    if (m.size() > 8 && m.compare(0, 8, "__exc__:") == 0) {
        size_t c = m.find(':', 8);
        type = m.substr(8, c == std::string::npos ? std::string::npos : c - 8);
        msg = c == std::string::npos ? std::string() : m.substr(c + 1);
        return !type.empty();
    }
    size_t c = m.find(": ");
    if (c == std::string::npos || c == 0 || c > 40) return false;
    std::string t = m.substr(0, c);
    if (!ny_is_builtin_exc(t)) return false;
    type = t;
    msg = m.substr(c + 2);
    return true;
}

// ── What str(e) is made from for the exceptions with fields (round 77) ──────
// Both engines keep an exception's fields as attributes (errno, strerror,
// filename, filename2 of an OSError; encoding, object, start, end, reason of
// the Unicode errors) and make str(e) from them as CPython's
// Objects/exceptions.c does; these are the pieces they share.
// SyntaxError(msg, (filename, lineno, offset, text[, end_lineno,
// end_offset])) and ImportError(msg) keep `msg` as CPython's do.
enum NyExcKind { NYX_PLAIN = 0, NYX_KEY = 1, NYX_OS = 2, NYX_UDECODE = 3, NYX_UENCODE = 4, NYX_UTRANSLATE = 5,
                 NYX_SYNTAX = 6, NYX_IMPORT = 7 };
inline bool ny_exc_kind_unicode(int k) { return k == NYX_UDECODE || k == NYX_UENCODE || k == NYX_UTRANSLATE; }
// round 80: the keyword fields CPython 3.10+ gives three errors - which
// (0 none, 1 ImportError's name/path, 2 AttributeError's name/obj, 3
// NameError's name) and whether `k` is one of them
inline int ny_exc_kw_family(bool is_import, bool is_attr, bool is_name) {
    return is_import ? 1 : is_attr ? 2 : is_name ? 3 : 0;
}
inline bool ny_exc_kw_field(int family, const std::string& k) {
    if (family == 1) return k == "name" || k == "path";
    if (family == 2) return k == "name" || k == "obj";
    if (family == 3) return k == "name";
    return false;
}
// The `name` CPython sets on the errors it raises, read back from the
// message the runtime raised: ModuleNotFoundError "No module named 'x'" and
// ImportError "cannot import name 'n' from 'm'" -> the module, AttributeError
// "... has no attribute 'x'" and NameError "name 'x' is not defined" -> x.
inline bool ny_exc_name_from_message(int family, const std::string& msg, std::string& out) {
    auto quoted_after = [&](const std::string& lead, size_t from) -> bool {
        size_t p = msg.find(lead, from);
        if (p == std::string::npos) return false;
        p += lead.size();
        size_t e = msg.find('\'', p);
        if (e == std::string::npos) return false;
        out = msg.substr(p, e - p);
        return true;
    };
    if (family == 1) {
        if (msg.rfind("No module named '", 0) == 0) return quoted_after("No module named '", 0);
        size_t f = msg.find("' from '");
        if (msg.rfind("cannot import name '", 0) == 0 && f != std::string::npos) return quoted_after("' from '", f);
        return false;
    }
    if (family == 2) {
        size_t p = msg.rfind("has no attribute '");
        return p != std::string::npos && quoted_after("has no attribute '", p);
    }
    if (family == 3) return msg.rfind("name '", 0) == 0 && quoted_after("name '", 0);
    return false;
}
// The kind of exception class `derives(base)` describes (the most specific
// base that has fields).
template <typename DerivesFn>
inline int ny_exc_kind(DerivesFn derives) {
    if (derives("KeyError")) return NYX_KEY;
    if (derives("OSError")) return NYX_OS;
    if (derives("UnicodeDecodeError")) return NYX_UDECODE;
    if (derives("UnicodeEncodeError")) return NYX_UENCODE;
    if (derives("UnicodeTranslateError")) return NYX_UTRANSLATE;
    if (derives("SyntaxError")) return NYX_SYNTAX;
    if (derives("ImportError")) return NYX_IMPORT;
    return NYX_PLAIN;
}
// The fields SyntaxError(msg, details) sets from details, in order.
inline const char* const* ny_syntax_fields() {
    static const char* const f[] = {"filename", "lineno", "offset", "text", "end_lineno", "end_offset"};
    return f;
}
// str(SyntaxError): "msg (file.py, line 3)" - the file's base name - or
// with what of the two it has (CPython's SyntaxError_str).
inline std::string ny_syntax_message(const std::string& msg, bool has_file, const std::string& file,
                                     bool has_line, long long line) {
    if (!has_file && !has_line) return msg;
    std::string base = file;
    size_t cut = base.find_last_of("/\\");
    if (cut != std::string::npos) base = base.substr(cut + 1);
    if (has_file && has_line) return msg + " (" + base + ", line " + std::to_string(line) + ")";
    if (has_file) return msg + " (" + base + ")";
    return msg + " (line " + std::to_string(line) + ")";
}

// round 88: a SyntaxError the front end raised (CPython 3.12's, NyPyFront.hpp)
// travels as "__exc__:SyntaxError:<encoded>" - its fields encoded in the
// message so both engines make the instance CPython makes: args (msg,
// (filename, lineno, offset, text, end_lineno, end_offset)) - or (msg,) with
// the fields as attributes only, as CPython's symbol table sets them
// (short_args). `source` (with `mode`) is the program text, kept for the
// lazily computed SyntaxError.ny_repairs.
struct NySyntaxParts {
    std::string type = "SyntaxError", msg{}, filename{}, text{}, source{}, mode = "exec";
    bool has_filename = false, has_lineno = false, has_offset = false, has_text = false, has_end_lineno = false,
         has_end_offset = false, short_args = false;
    long long lineno = 0, offset = 0, end_lineno = 0, end_offset = 0;
};
inline const char* ny_syntax_mark() { return "\x02SE\x02"; }
inline std::string ny_syntax_encode(const NySyntaxParts& p) {
    auto num = [](bool h, long long v) { return h ? std::to_string(v) : std::string("\x03"); };
    auto str = [](bool h, const std::string& s) { return h ? s : std::string("\x03"); };
    std::string out = ny_syntax_mark();
    const std::string sep = "\x02";
    out += p.type + sep + p.msg + sep + str(p.has_filename, p.filename) + sep + num(p.has_lineno, p.lineno) + sep +
           num(p.has_offset, p.offset) + sep + str(p.has_text, p.text) + sep + num(p.has_end_lineno, p.end_lineno) + sep +
           num(p.has_end_offset, p.end_offset) + sep + (p.short_args ? "1" : "0") + sep + p.mode + sep + p.source;
    return out;
}
inline bool ny_syntax_decode(const std::string& m, NySyntaxParts& p) {
    const std::string mark = ny_syntax_mark();
    if (m.compare(0, mark.size(), mark) != 0) return false;
    std::vector<std::string> f;
    size_t i = mark.size();
    for (int k = 0; k < 10; k++) {
        size_t j = m.find('\x02', i);
        if (j == std::string::npos) return false;
        f.push_back(m.substr(i, j - i));
        i = j + 1;
    }
    f.push_back(m.substr(i));   // the source: last, it may hold anything
    auto none = [](const std::string& s) { return s == "\x03"; };
    auto num = [&](const std::string& s, bool& h, long long& v) {
        h = !none(s);
        v = h ? std::strtoll(s.c_str(), nullptr, 10) : 0;
    };
    p.type = f[0];
    p.msg = f[1];
    p.has_filename = !none(f[2]);
    p.filename = p.has_filename ? f[2] : std::string();
    num(f[3], p.has_lineno, p.lineno);
    num(f[4], p.has_offset, p.offset);
    p.has_text = !none(f[5]);
    p.text = p.has_text ? f[5] : std::string();
    num(f[6], p.has_end_lineno, p.end_lineno);
    num(f[7], p.has_end_offset, p.end_offset);
    p.short_args = f[8] == "1";
    p.mode = f[9];
    p.source = f[10];
    return true;
}
// "Type: msg" of a tagged exception string, a front-end SyntaxError's
// shown as str(e) is (the encoding decoded)
inline std::string ny_syntax_display(const std::string& type_colon_msg) {
    size_t c = type_colon_msg.find(ny_syntax_mark());
    if (c == std::string::npos) return type_colon_msg;
    NySyntaxParts p;
    if (!ny_syntax_decode(type_colon_msg.substr(c), p)) return type_colon_msg;
    std::string head = type_colon_msg.substr(0, c);
    return head + ny_syntax_message(p.msg, p.has_filename, p.filename, p.has_lineno, p.lineno);
}

// The OSError subclass OSError(errno, ...) makes for an errno (CPython's
// errnomap), "" when there is none (it stays OSError).
inline const char* ny_errno_exc_class(long e) {
#ifdef EAGAIN
    if (e == EAGAIN) return "BlockingIOError";
#endif
#ifdef EWOULDBLOCK
    if (e == EWOULDBLOCK) return "BlockingIOError";
#endif
#ifdef EALREADY
    if (e == EALREADY) return "BlockingIOError";
#endif
#ifdef EINPROGRESS
    if (e == EINPROGRESS) return "BlockingIOError";
#endif
#ifdef ECHILD
    if (e == ECHILD) return "ChildProcessError";
#endif
#ifdef EPIPE
    if (e == EPIPE) return "BrokenPipeError";
#endif
#ifdef ESHUTDOWN
    if (e == ESHUTDOWN) return "BrokenPipeError";
#endif
#ifdef ECONNABORTED
    if (e == ECONNABORTED) return "ConnectionAbortedError";
#endif
#ifdef ECONNREFUSED
    if (e == ECONNREFUSED) return "ConnectionRefusedError";
#endif
#ifdef ECONNRESET
    if (e == ECONNRESET) return "ConnectionResetError";
#endif
#ifdef EEXIST
    if (e == EEXIST) return "FileExistsError";
#endif
#ifdef ENOENT
    if (e == ENOENT) return "FileNotFoundError";
#endif
#ifdef EISDIR
    if (e == EISDIR) return "IsADirectoryError";
#endif
#ifdef ENOTDIR
    if (e == ENOTDIR) return "NotADirectoryError";
#endif
#ifdef EINTR
    if (e == EINTR) return "InterruptedError";
#endif
#ifdef EACCES
    if (e == EACCES) return "PermissionError";
#endif
#ifdef EPERM
    if (e == EPERM) return "PermissionError";
#endif
#ifdef ESRCH
    if (e == ESRCH) return "ProcessLookupError";
#endif
#ifdef ETIMEDOUT
    if (e == ETIMEDOUT) return "TimeoutError";
#endif
    return "";
}

inline void ny_u8_append(uint32_t cp, std::string& out) {
    if (cp < 0x80) out += (char)cp;
    else if (cp < 0x800) { out += (char)(0xC0 | (cp >> 6)); out += (char)(0x80 | (cp & 0x3F)); }
    else if (cp < 0x10000) { out += (char)(0xE0 | (cp >> 12)); out += (char)(0x80 | ((cp >> 6) & 0x3F)); out += (char)(0x80 | (cp & 0x3F)); }
    else { out += (char)(0xF0 | (cp >> 18)); out += (char)(0x80 | ((cp >> 12) & 0x3F)); out += (char)(0x80 | ((cp >> 6) & 0x3F)); out += (char)(0x80 | (cp & 0x3F)); }
}
// A Python string literal at s[i] ('...' or "...", the escapes repr()
// writes): its text in `out` and i moved past it; false when there is none.
inline bool ny_unquote_py(const std::string& s, size_t& i, std::string& out) {
    if (i >= s.size() || (s[i] != '\'' && s[i] != '"')) return false;
    char q = s[i];
    std::string r;
    size_t j = i + 1;
    auto hexv = [&](size_t at, int n, uint32_t& v) {
        v = 0;
        if (at + (size_t)n > s.size()) return false;
        for (int k = 0; k < n; k++) {
            char c = s[at + (size_t)k];
            int d = c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1;
            if (d < 0) return false;
            v = v * 16 + (uint32_t)d;
        }
        return true;
    };
    while (j < s.size()) {
        char c = s[j];
        if (c == q) { out = r; i = j + 1; return true; }
        if (c != '\\') { r += c; j++; continue; }
        if (j + 1 >= s.size()) return false;
        char e = s[j + 1];
        uint32_t v = 0;
        switch (e) {
            case '\\': r += '\\'; j += 2; break;
            case '\'': r += '\''; j += 2; break;
            case '"': r += '"'; j += 2; break;
            case 'n': r += '\n'; j += 2; break;
            case 'r': r += '\r'; j += 2; break;
            case 't': r += '\t'; j += 2; break;
            case 'a': r += '\a'; j += 2; break;
            case 'b': r += '\b'; j += 2; break;
            case 'f': r += '\f'; j += 2; break;
            case 'v': r += '\v'; j += 2; break;
            case '0': r += '\0'; j += 2; break;
            case 'x': if (!hexv(j + 2, 2, v)) return false; ny_u8_append(v, r); j += 4; break;
            case 'u': if (!hexv(j + 2, 4, v)) return false; ny_u8_append(v, r); j += 6; break;
            case 'U': if (!hexv(j + 2, 8, v)) return false; ny_u8_append(v, r); j += 10; break;
            default: r += '\\'; r += e; j += 2; break;
        }
    }
    return false;
}

// "[Errno 2] No such file or directory: 'a' -> 'b'" - how the native OS
// layer words an OSError (the names as repr() writes them) - back into its
// fields, so the object an except clause binds has errno, strerror and
// filename (filename2). False when the message is not of that form.
struct NyErrnoParts {
    long err = 0;
    std::string strerror{}, f1{}, f2{};
    bool has_f1 = false, has_f2 = false;
    long winerror = 0;       // "[WinError N] ...": a Windows error (round 77)
    bool has_win = false;
};
// The errno a Windows error stands for: CPython's winerror_to_errno
// (PC/errmap.h), with the platform's own errno constants; Winsock's codes
// (10000-11999) are errno values themselves there (round 77).
inline long ny_winerror_to_errno(long w) {
    if (w >= 10000 && w < 12000) return w;
    switch (w) {
    case 2: case 3: case 15: case 18: case 53: case 67: case 161: case 206: return ENOENT;
    case 10: return E2BIG;
    case 11: case 193: return ENOEXEC;
    case 6: case 114: case 130: return EBADF;
    case 128: case 129: return ECHILD;
    case 89: case 164: case 215: return EAGAIN;
    case 7: case 8: case 9: case 1816: return ENOMEM;
    case 5: case 16: case 19: case 20: case 21: case 22: case 23: case 24: case 25: case 26: case 27:
    case 28: case 29: case 30: case 31: case 32: case 33: case 34: case 35: case 36: case 65: case 82:
    case 83: case 108: case 132: case 158: case 167: return EACCES;
    case 80: case 183: return EEXIST;
    case 17: return EXDEV;
    case 267: return ENOTDIR;
    case 4: return EMFILE;
    case 112: return ENOSPC;
    case 109: case 232: return EPIPE;
    case 145: return ENOTEMPTY;
    default: return EINVAL;
    }
}
inline bool ny_parse_errno_message(const std::string& m, NyErrnoParts& p) {
    size_t i;
    bool win = false;
    if (m.compare(0, 7, "[Errno ") == 0) i = 7;
    else if (m.compare(0, 10, "[WinError ") == 0) { i = 10; win = true; }
    else return false;
    bool neg = i < m.size() && m[i] == '-';
    if (neg) i++;
    size_t d0 = i;
    while (i < m.size() && m[i] >= '0' && m[i] <= '9') i++;
    if (i == d0 || i - d0 > 9 || i + 1 >= m.size() || m[i] != ']' || m[i + 1] != ' ') return false;
    long n = std::stol(m.substr(d0, i - d0)) * (neg ? -1 : 1);
    if (win) { p.has_win = true; p.winerror = n; p.err = ny_winerror_to_errno(n); }
    else p.err = n;
    size_t rest = i + 2;
    for (size_t c = m.find(": ", rest); c != std::string::npos; c = m.find(": ", c + 1)) {
        size_t j = c + 2;
        std::string a, b;
        if (!ny_unquote_py(m, j, a)) continue;
        if (j == m.size()) {
            p.strerror = m.substr(rest, c - rest); p.f1 = a; p.has_f1 = true;
            return true;
        }
        if (m.compare(j, 4, " -> ") == 0) {
            size_t k = j + 4;
            if (ny_unquote_py(m, k, b) && k == m.size()) {
                p.strerror = m.substr(rest, c - rest); p.f1 = a; p.has_f1 = true; p.f2 = b; p.has_f2 = true;
                return true;
            }
        }
    }
    p.strerror = m.substr(rest);
    return true;
}

// '\xe9', '€', '\U0001f600': a character as the Unicode errors show it.
inline std::string ny_unicode_char_escape(uint32_t cp) {
    char buf[16];
    if (cp <= 0xFF) std::snprintf(buf, sizeof buf, "\\x%02x", (unsigned)cp);
    else if (cp <= 0xFFFF) std::snprintf(buf, sizeof buf, "\\u%04x", (unsigned)cp);
    else std::snprintf(buf, sizeof buf, "\\U%08x", (unsigned)cp);
    return buf;
}
// str(UnicodeDecodeError / UnicodeEncodeError / UnicodeTranslateError):
// `one` is the byte (decode) or code point (encode, translate) at start
// when the range is that one item inside the object, -1 otherwise.
inline std::string ny_unicode_error_message(int kind, const std::string& encoding, long long one,
                                            long long start, long long end, const std::string& reason) {
    std::string pos = std::to_string(start), rng = std::to_string(start) + "-" + std::to_string(end - 1);
    if (kind == NYX_UDECODE) {
        if (one >= 0) {
            char buf[8];
            std::snprintf(buf, sizeof buf, "0x%02x", (unsigned)(one & 0xFF));
            return "'" + encoding + "' codec can't decode byte " + buf + " in position " + pos + ": " + reason;
        }
        return "'" + encoding + "' codec can't decode bytes in position " + rng + ": " + reason;
    }
    std::string head = kind == NYX_UENCODE ? "'" + encoding + "' codec can't encode" : std::string("can't translate");
    if (one >= 0) return head + " character '" + ny_unicode_char_escape((uint32_t)one) + "' in position " + pos + ": " + reason;
    return head + " characters in position " + rng + ": " + reason;
}

// The TypeError message for a call that does not fit a function's
// parameters, in Python's words. `missing`: required parameters nothing
// supplied; min_pos/max_pos: how many positional arguments it takes (max_pos
// < 0 for *args); given: how many were passed. "" when the call fits.
inline std::string ny_arity_error(const std::string& fname, const std::vector<std::string>& missing,
                                  size_t min_pos, long max_pos, size_t given) {
    bool too_many = max_pos >= 0 && given > (size_t)max_pos;
    if (!too_many && missing.empty()) return std::string();   // the call fits: no strings built
    std::string f = (fname.empty() ? std::string("<lambda>") : fname) + "()";
    if (max_pos >= 0 && given > (size_t)max_pos) {
        std::string takes = min_pos == (size_t)max_pos ? std::to_string(max_pos)
                          : "from " + std::to_string(min_pos) + " to " + std::to_string(max_pos);
        return f + " takes " + takes + " positional argument" + (max_pos == 1 && min_pos == 1 ? "" : "s")
             + " but " + std::to_string(given) + (given == 1 ? " was" : " were") + " given";
    }
    if (!missing.empty()) {
        // round 87: a keyword-only parameter comes marked "\x01name" - CPython
        // reports the positional ones first, then (only if none) those
        std::vector<std::string> pos, kwo;
        for (auto& m : missing) (!m.empty() && m[0] == '\x01' ? kwo : pos).push_back(!m.empty() && m[0] == '\x01' ? m.substr(1) : m);
        const std::vector<std::string>& which = pos.empty() ? kwo : pos;
        std::string names;
        for (size_t i = 0; i < which.size(); i++) {
            if (i) names += which.size() == 2 ? " and " : (i + 1 == which.size() ? ", and " : ", ");
            names += "'" + which[i] + "'";
        }
        return f + " missing " + std::to_string(which.size()) + (pos.empty() ? " required keyword-only argument" : " required positional argument")
             + (which.size() == 1 ? "" : "s") + ": " + names;
    }
    return "";
}

} // namespace nython
