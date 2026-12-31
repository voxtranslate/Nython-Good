#pragma once
// NyRuntime.hpp - runtime facts and exception conventions shared by both
// engines (the tree-walking interpreter and the bytecode VM).
//
//  * the command line a script was started with (sys.argv) and its path
//    (__file__), filled in by main.cpp before the program runs;
//  * the builtin exception hierarchy, so `except OSError` catches a
//    FileNotFoundError on both engines;
//  * the string form native code raises exceptions in
//    ("__exc__:TypeName:message") and how to take one apart;
//  * whether the name in `except Name:` is a type or a variable.

#include <string>
#include <vector>
#include <unordered_set>
#include <unordered_map>
#include <mutex>
#include <exception>
#include <stdexcept>
#include <new>
#include <ios>
#include <cctype>

#include <cstdlib>
#include <cstdio>
#ifndef _WIN32
#include <unistd.h>   // round 88: getcwd (abs_file_path)
#endif
#include "NyBuiltinFns.hpp"   // round 84: the functions CPython implements in C
#include "NyBigInt.hpp"       // round 85: nypy::int_max_str_digits

namespace nyrt {

// ── Command line ────────────────────────────────────────────────────────────
// argv()[0] is the script path; the rest are the arguments after it.
inline std::vector<std::string>& argv() {
    static std::vector<std::string> a;
    return a;
}
inline std::string& script_path() {
    static std::string p;
    return p;
}
// (round 87) `-m pkg` / `-m pkg.mod`: the main module's __package__ ("pkg"),
// so its relative imports resolve, as runpy sets it; "" otherwise.
inline std::string& main_package() {
    static std::string p;
    return p;
}
// Absolute path of the running interpreter binary (sys.executable). (Round
// 87: started through a virtual environment, the environment's own nython -
// its launcher - and base_executable() the installation's binary.)
inline std::string& executable_path() {
    static std::string p;
    return p;
}
// (round 87) sys._base_executable: the installation's binary, by which the
// standard library is found; "" when it is executable_path() itself.
inline std::string& base_executable() {
    static std::string p;
    return p;
}
// (round 87) virtual environments (PEP 405) and site-packages, decided once
// at startup by site_init (src/NySite.cpp, called by main.cpp): the
// environment whose pyvenv.cfg sits beside or above the program's launcher
// (sys.prefix), and the site-packages directories that exist - the
// environment's, then (outside one, or with include-system-site-packages)
// the user's and the installation's, unless -S / -s. They follow the
// standard library on the search path (library_dirs), so `import name`
// finds an installed package with no `import site`. When one holds a .pth
// file or a sitecustomize / usercustomize module, run_site is set and the
// engines import site before the program runs (the prelude's
// _ny_site_startup), as CPython's startup does.
struct SiteState {
    std::string venv;                    // the environment's directory, "" outside one
    std::string venv_cfg;                // its pyvenv.cfg
    bool system_site = true;             // include-system-site-packages
    std::vector<std::string> site_dirs;  // existing site-packages, each ending with a separator
    bool run_site = false;
    bool site_done = false;              // _ny_site_startup ran (once)
};
inline SiteState& site_state() { static SiteState s; return s; }
void site_init(const std::string& argv0);
// Where `import name` also looks for name.ny, after the importing file's
// directory and the working directory (round 77): every directory of
// NYTHONPATH (':'-separated, ';' on Windows), then the standard library
// beside the interpreter - <exe dir>/lib and <exe dir>/../lib (the build
// directory sits in the project), so a program anywhere finds `import
// socket`. Each entry ends with a separator.
// (round 87) stdlib_dirs: those without the site-packages directories that
// library_dirs() adds after them.
inline std::vector<std::string> stdlib_dirs() {
    std::vector<std::string> out;
    auto add = [&](std::string d) {
        if (d.empty()) return;
        if (d.back() != '/' && d.back() != '\\') d += '/';
        for (auto& o : out) if (o == d) return;
        out.push_back(d);
    };
    if (const char* np = std::getenv("NYTHONPATH")) {
#ifdef _WIN32
        const char sep = ';';
#else
        const char sep = ':';
#endif
        std::string all = np;
        size_t a = 0;
        while (a <= all.size()) {
            size_t b = all.find(sep, a);
            if (b == std::string::npos) b = all.size();
            add(all.substr(a, b - a));
            a = b + 1;
        }
    }
    std::string exe = base_executable().empty() ? executable_path() : base_executable();
    size_t cut = exe.find_last_of("/\\");
    if (cut != std::string::npos) {
        std::string dir = exe.substr(0, cut + 1);
        add(dir + "lib");
        // its parent's lib, named without "../" (round 80: a module's
        // __file__ read build/../lib/json/__init__.ny)
        std::string p = dir.substr(0, dir.size() - 1);
        size_t c2 = p.find_last_of("/\\");
        std::string comp = c2 == std::string::npos ? p : p.substr(c2 + 1);
        if (comp.empty() || comp == "." || comp == ".." || c2 == std::string::npos) add(dir + "../lib");
        else add(p.substr(0, c2 + 1) + "lib");
    }
    return out;
}
// round 88: whether a file is in the installation's own library (<exe
// dir>/lib, <exe dir>/../lib) - the uncaught report's footer names the
// program's innermost frame, past the library's
inline bool in_installation_lib(const std::string& file) {
    std::string exe = base_executable().empty() ? executable_path() : base_executable();
    size_t cut = exe.find_last_of("/\\");
    if (cut == std::string::npos || file.empty()) return false;
    std::string dir = exe.substr(0, cut + 1);
    std::string p = dir.substr(0, dir.size() - 1);
    size_t c2 = p.find_last_of("/\\");
    std::string cands[2] = {dir + "lib", c2 == std::string::npos ? std::string() : p.substr(0, c2 + 1) + "lib"};
    for (auto& c : cands) {
        if (c.empty() || file.size() <= c.size() + 1) continue;
        if (file.compare(0, c.size(), c) == 0 && (file[c.size()] == '/' || file[c.size()] == '\\')) return true;
    }
    return false;
}
inline std::vector<std::string> library_dirs() {
    std::vector<std::string> out = stdlib_dirs();
    for (auto& d : site_state().site_dirs) {
        bool seen = false;
        for (auto& o : out) if (o == d) { seen = true; break; }
        if (!seen) out.push_back(d);
    }
    return out;
}

// round 83: type's own members read from the builtin type (type.__new__(mcs,
// name, bases, ns), type.__setattr__(cls, name, value) past a metaclass's
// __setattr__, ...): the prelude function standing for each, or nullptr.
inline const char* type_own_member(const std::string& a) {
    static const char* const m[][2] = {
        {"__new__", "_ny_type_m_new"}, {"__init__", "_ny_type_m_init"}, {"__call__", "_ny_type_m_call"},
        {"__setattr__", "_ny_type_m_setattr"}, {"__delattr__", "_ny_type_m_delattr"},
        {"__getattribute__", "_ny_type_m_getattribute"}, {"__prepare__", "_ny_type_m_prepare"},
        {"mro", "_ny_type_m_mro"}, {"__subclasses__", "_ny_type_m_subclasses"},
        {"__instancecheck__", "_ny_type_m_instancecheck"}, {"__subclasscheck__", "_ny_type_m_subclasscheck"},
    };
    if (a.size() < 3) return nullptr;
    for (auto& x : m) if (a == x[0]) return x[1];
    return nullptr;
}

// round 82: a package's __init__ file (Nython's __init__.ny or Python's
// __init__.py), and the module source extensions in the order a search
// takes them: every directory is searched for a .ny module before any is
// for a .py one, so a .py file never shadows a library module.
inline bool is_package_init(const std::string& p) {
    if (p.size() < 12) return false;
    char sep = p[p.size() - 12];
    if (sep != '/' && sep != '\\') return false;
    return p.compare(p.size() - 11, 11, "__init__.ny") == 0 || p.compare(p.size() - 11, 11, "__init__.py") == 0;
}
inline const std::vector<std::string>& module_exts() {
    static const std::vector<std::string> e = {".ny", ".py"};
    return e;
}
// round 82: where a quoted import (`import "lib/x.ny"`, `import "gui.ny"`)
// is looked for after the importer's directory, the working directory and
// their ancestors: each library directory, and the directory holding it
// (the installation's root, by which the library's own files name each
// other - "lib/x.ny"), so a program anywhere can include them.
inline std::vector<std::string> quoted_import_candidates(const std::string& name) {
    std::vector<std::string> out;
    size_t slash = name.find_last_of("/\\");
    bool has_ext = name.find('.', slash == std::string::npos ? 0 : slash + 1) != std::string::npos;
    for (auto& d : library_dirs()) {
        std::string root;
        std::string p = d.substr(0, d.size() - 1);
        size_t c = p.find_last_of("/\\");
        if (c != std::string::npos) root = p.substr(0, c + 1);
        for (const std::string& base : {d, root}) {
            if (base.empty()) continue;
            out.push_back(base + name + ".ny");
            if (has_ext) out.push_back(base + name);
        }
    }
    return out;
}

// The exit status for an uncaught SystemExit whose message (str(e)) is
// `msg`: "" or "None" -> 0, an integer -> it, anything else is printed on
// stderr -> 1 (as Python).
inline int system_exit_status(const std::string& msg) {
    if (msg.empty() || msg == "None" || msg == "none") return 0;
    size_t i = (msg[0] == '-' || msg[0] == '+') ? 1 : 0;
    bool digits = i < msg.size();
    for (size_t k = i; k < msg.size(); k++) if (msg[k] < '0' || msg[k] > '9') { digits = false; break; }
    if (digits && msg.size() < 10) return std::atoi(msg.c_str());
    std::fprintf(stderr, "%s\n", msg.c_str());
    return 1;
}

// -W options, in order (round 77): sys.warnoptions, which lib/warnings.ny
// processes when it is imported, as Python does.
inline std::vector<std::string>& warn_options() { static std::vector<std::string> v; return v; }

// ── sys's facts (round 80) ──────────────────────────────────────────────────
// The command line's flags, in sys.flags' order (CPython 3.12's fields).
// -O / -OO set optimize: __debug__ is False and the parser drops assert
// statements (Parser::assertStmt); -i, -q, -E set theirs (main.cpp).
struct CliFlags {
    int debug = 0, inspect = 0, interactive = 0, optimize = 0, dont_write_bytecode = 0, no_user_site = 0,
        no_site = 0, ignore_environment = 0, verbose = 0, bytes_warning = 0, quiet = 0,
        hash_randomization = 0, isolated = 0, dev_mode = 0, utf8_mode = 1, warn_default_encoding = 0,
        safe_path = 0, int_max_str_digits = -1;   // (round 85: -1 when neither -X nor the environment set it)
};
inline CliFlags& cli_flags() { static CliFlags f; return f; }
// round 88: -X no_debug_ranges / PYTHONNODEBUGRANGES (PEP 657): no column
// positions are recorded (code objects give None columns, tracebacks no
// marker lines); -X ny_tb_values / NY_TB_VALUES=1: a traceback's marker line
// is followed by the operands' values the failing operation held (Nython's).
// sys._xoptions holds every -X option as given (xoptions()).
inline bool& no_debug_ranges() { static bool b = false; return b; }
// round 88: a file's path as CPython names a module's (__file__, co_filename,
// tracebacks): absolute - a relative one joined to the working directory, a
// leading "./" dropped (FileFinder joins its directory to the name); on
// Windows the C runtime's _fullpath (normalised, with "\\"). `as_given`:
// the main script's, as _Py_abspath makes it - joined, not normalised.
// the directory a script really is in (symbolic links resolved, as
// CPython's sys.path[0]), with a trailing separator; "" for none
inline std::string real_dir_of(const std::string& file) {
    std::string p = file;
#ifndef _WIN32
    if (!p.empty()) if (char* rp = ::realpath(p.c_str(), nullptr)) { p = rp; std::free(rp); }
#endif
    size_t cut = p.find_last_of("/\\");
    return cut == std::string::npos ? std::string() : p.substr(0, cut + 1);
}
inline std::string abs_file_path(const std::string& p, bool as_given = false) {
    if (p.empty()) return p;
#ifdef _WIN32
    (void)as_given;
    char buf[4096];
    if (_fullpath(buf, p.c_str(), sizeof buf)) return std::string(buf);
    return p;
#else
    if (p[0] == '/') return p;
    std::string q = p;
    if (!as_given) while (q.size() > 2 && q[0] == '.' && q[1] == '/') q = q.substr(2);
    char cwd[4096];
    if (!::getcwd(cwd, sizeof cwd)) return p;
    std::string c = cwd;
    if (c.empty() || c.back() != '/') c += '/';
    return c + q;
#endif
}
inline bool& tb_values() { static bool b = false; return b; }
inline std::vector<std::string>& xoptions() { static std::vector<std::string> v; return v; }

// (round 88) sys.pycache_prefix at startup: -X pycache_prefix=PATH, else
// PYTHONPYCACHEPREFIX (where the front end's cache of checked sources goes,
// as CPython's .pyc files; NyPyFront.hpp); "" for none
inline std::string& pycache_prefix() { static std::string s; return s; }
// (round 85) sys.get/set_int_max_str_digits: the most decimal digits an int
// <-> str conversion takes (CPython 3.11's gh-95778 limit; 0: none). The
// engines check it where a program converts (NyBigInt.hpp int_digits_*).
inline int& int_max_str_digits() { return nypy::int_max_str_digits(); }
// sys.getrecursionlimit() / setrecursionlimit(): the one limit both engines
// check - the VM's frames (VirtualMachine::check_depth), the interpreter's
// call depth (evalCall, which keeps its old margin of 100 below it).
inline int& recursion_limit() { static int n = 1000; return n; }
// round 84: sys.addaudithook (PEP 578) - set once a hook is added (never
// cleared: hooks cannot be removed). The engines' audit points test it
// first and call the prelude's _ny_audit_fire only then.
inline bool& audit_on() { static bool on = false; return on; }
// (round 86) `nython --audit-policy FILE` / `--audit-log FILE` (src/main.cpp):
// lib/nyaudit.ny's policy, installed before the program runs (the engines'
// auditStartup / audit_startup, through the prelude's _ny_audit_startup),
// and the cpython.run_* event of the way the program was given (run_file,
// run_command, run_module, run_stdin) raised then to it - as CPython raises
// those to the hooks an embedding application installed before startup.
struct AuditStartup {
    std::string policy, log;      // the files given ("" none)
    std::string event, arg;       // cpython.run_file and its filename ...
    bool has_arg = true, done = false;
};
inline AuditStartup& audit_startup() { static AuditStartup s; return s; }
// locals() / globals() (round 80): a program's variable named like a dunder
// (__x__, __all__, __version__) is listed; the engines' own names
// (__parent_class__ ...) and the parser's temporaries (__exc3__, __cmp0__:
// a digit before the closing underscores) are not.
inline bool user_dunder_name(const std::string& k) {
    size_t n = k.size();
    if (n < 5 || k[0] != '_' || k[1] != '_' || k[n - 1] != '_' || k[n - 2] != '_') return false;
    if (!std::isalpha((unsigned char)k[2]) || std::isdigit((unsigned char)k[n - 3])) return false;
    if (k.compare(0, 4, "__ny") == 0) return false;
    for (size_t i = 2; i + 2 < n; i++) if (!(std::isalnum((unsigned char)k[i]) || k[i] == '_')) return false;
    static const std::unordered_set<std::string> internal = {
        "__parent_class__", "__instance__", "__unpack_seq__", "__len__", "__tuple__", "__set__", "__kwargs__",
        "__type__", "__class__", "__self__", "__fn__", "__cls__", "__is_property__", "__get__", "__builtins__"};
    return internal.count(k) == 0;
}
// sys.orig_argv: the interpreter's command line as it was given.
inline std::vector<std::string>& orig_argv() { static std::vector<std::string> v; return v; }

inline void set_command_line(const std::string& script, int argc, char** args, int first_arg) {
    script_path() = script;
    argv().clear();
    argv().push_back(script);
    for (int i = first_arg; i < argc; i++) argv().push_back(args[i] ? args[i] : "");
}

// ── Classes made by a class statement run again (round 77) ───────────────────
// Each run of a class statement makes a new class; a re-run is registered as
// "Name#n" on both engines (classes are keyed by name). What is shown -
// type(x), __name__, reprs, messages - is Name.
inline std::string shown_class_name(const std::string& n) {
    size_t h = n.rfind('#');
    if (h == std::string::npos || h == 0 || h + 1 >= n.size()) return n;
    for (size_t i = h + 1; i < n.size(); i++) if (n[i] < '0' || n[i] > '9') return n;
    return n.substr(0, h);
}

// A module's class is keyed "module.Class" (round 77): its own name, as
// __name__ and a metaclass's `name` argument give it.
inline std::string bare_class_name(const std::string& n) {
    size_t dot = n.rfind('.');
    return dot == std::string::npos ? n : n.substr(dot + 1);
}
// round 87: a class as messages name it (CPython's tp_name). A class
// statement's is its __name__ - a program's module's class is keyed
// "pkg.mod.Obj" and the messages said so; a class of the installation's own
// library keeps "module.Class", as the C types the library stands for name
// themselves ('array.array', 'decimal.Decimal'). Which top-level modules are
// the library's is looked up once each (<exe dir>/lib, <exe dir>/../lib).
inline bool installation_module(const std::string& top) {
    static std::mutex mu;
    static std::unordered_map<std::string, bool> known;
    std::lock_guard<std::mutex> g(mu);
    auto it = known.find(top);
    if (it != known.end()) return it->second;
    bool found = false;
    std::string exe = executable_path();
    size_t cut = exe.find_last_of("/\\");
    if (cut != std::string::npos && !top.empty()) {
        std::string dir = exe.substr(0, cut + 1);
        for (const std::string& lib : {dir + "lib/", dir + "../lib/"})
            for (const std::string& f : {lib + top + ".ny", lib + top + "/__init__.ny"})
                if (FILE* fp = std::fopen(f.c_str(), "rb")) { std::fclose(fp); found = true; }
    }
    known[top] = found;
    return found;
}
inline std::string message_class_name(const std::string& shown) {
    size_t dot = shown.rfind('.');
    if (dot == std::string::npos) return shown;
    if (installation_module(shown.substr(0, shown.find('.')))) return shown;
    return shown.substr(dot + 1);
}

// The parser's decorator temporaries (`__decN__ = D` before a decorated def,
// src/Parser.cpp): a class body binds them, but they are no part of the
// class's namespace - C.__dict__ and the namespace a metaclass gets leave
// them out, on both engines (round 77).
inline bool is_decorator_temp(const std::string& n) {
    if (n.size() < 8 || n.compare(0, 5, "__dec") != 0 || n.compare(n.size() - 2, 2, "__") != 0) return false;
    for (size_t i = 5; i + 2 < n.size(); i++) if (n[i] < '0' || n[i] > '9') return false;
    return true;
}
// A class body's binding a metaclass's __prepare__ mapping must not see
// (round 77): a decorator temporary, and the bindings the desugaring of
// `@D def f` makes before its last (`__decN__ = D; def f; f = __decN__(f)`:
// Python binds f once, decorated). `skip` counts the pending ones per body.
inline bool decorator_binding(const std::string& n, int& skip) {
    if (is_decorator_temp(n)) { ++skip; return true; }
    if (skip > 0) { --skip; return true; }
    return false;
}

// A class body's __new__ is a static method, __init_subclass__ and
// __class_getitem__ class methods, without a decorator: what C.__dict__
// shows them as (round 78, both engines).
inline const char* implicit_method_kind(const std::string& n) {
    if (n == "__new__") return "staticmethod";
    if (n == "__init_subclass__" || n == "__class_getitem__") return "classmethod";
    return nullptr;
}
// A function's __name__ when its binding name is private-mangled (round 78:
// `def __m` in class C binds _C__m, the parser's name; its __name__ is __m,
// the last part of its __qualname__ "C.__m").
inline std::string unmangled_name(const std::string& name, const std::string& qualname) {
    if (name.size() < 4 || name[0] != '_' || name[1] == '_' || qualname.empty()) return name;
    size_t dot = qualname.rfind('.');
    std::string last = dot == std::string::npos ? qualname : qualname.substr(dot + 1);
    if (last.size() < 3 || last[0] != '_' || last[1] != '_' || name.size() <= last.size()
        || name.compare(name.size() - last.size(), last.size(), last) != 0) return name;
    return last;
}

// issubclass over the builtin types (round 77): a type derives from itself
// and from object, bool from int.
inline bool builtin_type_derives(const std::string& sub, const std::string& sup) {
    if (sub.empty() || sup.empty()) return false;
    return sub == sup || sup == "object" || (sub == "bool" && sup == "int");
}

// ── Classes deriving from builtin types (round 77) ───────────────────────────
// `class MyInt(int)`: an instance holds a value of the type, its payload, in
// the hidden field below (a "__" name, so a dict view of the fields - vars(),
// obj.__dict__ - leaves it out on both engines). Where the type stands in
// the class's MRO, both engines put the prelude's mirror class of the type
// (_NyB_int ...: its operators, protocol and methods over the payload).
inline const char* payload_field() { return "__ny_payload__"; }
// Fields the engines keep on an instance for themselves ("__ny_*": the
// payload, the owner of an instance-dict view, the view itself): never part
// of vars(obj) / obj.__dict__ / dir(obj).
inline bool hidden_field(const std::string& n) { return n.size() > 7 && n.compare(0, 5, "__ny_") == 0; }
// The mirror class of a builtin type that can be subclassed, nullptr otherwise.
inline const char* builtin_mirror(const std::string& t) {
    static const char* const names[][2] = {
        {"int", "_NyB_int"}, {"float", "_NyB_float"}, {"str", "_NyB_str"}, {"bytes", "_NyB_bytes"},
        {"bytearray", "_NyB_bytearray"}, {"list", "_NyB_list"}, {"dict", "_NyB_dict"},
        {"set", "_NyB_set"}, {"frozenset", "_NyB_frozenset"}, {"tuple", "_NyB_tuple"},
    };
    if (t.empty() || t.size() > 9) return nullptr;
    for (auto& n : names) if (t == n[0]) return n[1];
    return nullptr;
}
// The dunders the mirror classes define: reading one from a builtin type
// (int.__new__, dict.__setitem__, int.__repr__) loads the mirrors.
inline bool mirror_dunder(const std::string& a) {
    static const char* const names[] = {
        "__abs__", "__add__", "__and__", "__bool__", "__bytes__", "__ceil__", "__class_getitem__", "__complex__",
        "__contains__", "__delitem__", "__divmod__", "__eq__", "__float__", "__floor__", "__floordiv__", "__format__",
        "__ge__", "__getitem__", "__getnewargs__", "__gt__", "__hash__", "__iadd__", "__iand__", "__imul__", "__index__",
        "__init__", "__int__", "__invert__", "__ior__", "__isub__", "__iter__", "__ixor__", "__le__", "__len__",
        "__lshift__", "__lt__", "__mod__", "__mul__", "__ne__", "__neg__", "__new__", "__or__", "__pos__", "__pow__",
        "__radd__", "__rand__", "__rdivmod__", "__repr__", "__reversed__", "__rfloordiv__", "__rlshift__", "__rmod__",
        "__rmul__", "__ror__", "__round__", "__rpow__", "__rrshift__", "__rshift__", "__rsub__", "__rtruediv__",
        "__rxor__", "__setitem__", "__str__", "__sub__", "__truediv__", "__trunc__", "__xor__",
    };
    if (a.size() < 5 || a[0] != '_' || a[1] != '_') return false;
    for (const char* n : names) if (a == n) return true;
    return false;
}
// The class holding a plain value's own versions of its type's dunders,
// looked at before the mirror class (round 78): int's and float's binary
// operators give Python's NotImplemented for an operand the type does not
// take - (5).__add__("x") - where the mirror's compute for a subclass
// instance. "" for the other types.
inline const char* value_dunder_class(const std::string& t) {
    if (t == "int") return "_NyV_int";
    if (t == "float") return "_NyV_float";
    return "";
}
// The builtin type a mirror class stands for ("" for any other class name).
inline std::string mirror_builtin(const std::string& cls) {
    if (cls.size() < 6 || cls.compare(0, 5, "_NyB_") != 0) return std::string();
    std::string t = cls.substr(5);
    return builtin_mirror(t) ? t : std::string();
}
// The builtins a payload instance reaches as itself: the ones that ask for
// its class, dunders or identity, or store it (every other builtin is given
// the payload - math_sqrt(Celsius(4.0)), os_path_join(Name("a")), int(...)).
inline bool payload_transparent(const std::string& n) {
    if (n.size() > 4 && n[0] == '_' && n[1] == 'n' && n[2] == 'y' && n[3] == '_') return true;   // _ny_* (the prelude's)
    static const char* const pre[] = {"thread_", "mutex_", "channel_", "queue_", "future_", "task_", "atomic_",
                                       "rwlock_", "cond_", "sem_", "barrier_", "latch_", "async_", "gc_", "pool_"};
    for (const char* p : pre) if (n.rfind(p, 0) == 0) return true;
    static const std::unordered_set<std::string> names = {
        "type", "typeof", "isinstance", "issubclass", "id", "hash", "repr", "str", "ascii", "format", "print",
        "println", "len", "iter", "next", "bool", "callable", "getattr", "setattr", "hasattr", "delattr", "vars",
        "dir", "super", "weakref", "min", "max", "help", "object", "property", "staticmethod", "classmethod",
        "display", "show", "__format_value__", "anext", "aiter", "reversed",
        "exec", "eval",   // round 81: given globals() itself (a view of the module), they unwrap other dicts
    };
    return names.count(n) > 0;
}
// round 88: the builtins that iterate their (first) argument - an int
// subclass's instance whose class has __getitem__ and no __iter__ reaches
// them as itself, to be iterated by __getitem__ (CPython's sequence protocol)
inline bool iter_consumer(const std::string& n) {
    static const std::unordered_set<std::string> names = {
        "list", "tuple", "set", "frozenset", "sorted", "sum", "min", "max", "any", "all", "enumerate", "zip",
        "map", "filter", "dict"};
    return names.count(n) > 0;
}
// round 84: the builtins whose dunder a payload instance's own class may
// define (abs(v) of a tuple subclass with __abs__ - turtle's Vec2D): such
// an instance is given as itself, for the builtin to call that dunder
inline const char* payload_dunder(const std::string& n) {
    if (n == "abs") return "__abs__";
    if (n == "round") return "__round__";
    return nullptr;
}
// Builtins that take a range or a dict view as the object itself (round 78):
// Python's builtins and the protocol helpers. Every other builtin - Nython's
// own flat natives (random_sample, json_encode, string and tensor
// functions...) - is given the list of its values, which is what range()
// and d.keys() returned before (both engines: NythonExecutor::callBuiltin,
// the VM's builtin bridge).
inline bool takes_range_objects(const std::string& n) {
    if (payload_transparent(n)) return true;
    if (n.rfind("_json_", 0) == 0) return true;   // lib/json's natives: a view is not JSON data
    static const std::unordered_set<std::string> names = {
        "list", "tuple", "set", "frozenset", "dict", "sorted", "sum", "any", "all", "enumerate", "zip", "map",
        "filter", "islice", "take", "bytes", "bytearray", "int", "float", "abs", "round", "pow", "divmod",
        "hex", "oct", "bin", "chr", "ord", "sizeof", "range", "reduce",
    };
    return names.count(n) > 0;
}

// ── Module namespaces over the flat builtins ─────────────────────────────────
// `import os` binds a namespace so Python-style code works: os.getcwd() is
// os_getcwd(), os.path.join() is os_path_join(). Given every builtin name,
// returns (member path, builtin name) pairs; "path.join" is a member of the
// nested os.path namespace.
inline std::vector<std::pair<std::string, std::string>>
module_members(const std::string& module, const std::vector<std::string>& builtin_names) {
    std::vector<std::pair<std::string, std::string>> out;
    if (module != "os") return out;
    for (auto& n : builtin_names) {
        if (n.rfind("os_path_", 0) == 0) out.push_back({"path." + n.substr(8), n});
        else if (n.rfind("os_", 0) == 0) out.push_back({n.substr(3), n});
    }
    return out;
}

// Members of `import os` that are Python's own rather than the flat os_*
// builtin of that name (round 77): structure sequences (os.stat_result,
// os.terminal_size, os.times_result, os.uname_result) and the functions
// that raise OSError with errno and the file names where the legacy
// builtin reports failure by its result. Each maps to the prelude (or
// builtin) name both engines bind in its place.
inline const std::vector<std::pair<const char*, const char*>>& os_python_members() {
    static const std::vector<std::pair<const char*, const char*>> m = {
        {"stat", "_ny_os_stat"}, {"lstat", "_ny_os_lstat"}, {"fstat", "_ny_os_fstat"},
        {"stat_result", "_ny_os_stat_result"}, {"terminal_size", "_ny_os_terminal_size"},
        {"get_terminal_size", "_ny_os_get_terminal_size"}, {"times", "_ny_os_times"},
        {"times_result", "_ny_os_times_result"}, {"uname", "_ny_os_uname"},
        {"uname_result", "_ny_os_uname_result"}, {"listdir", "_ny_os_listdir"},
        {"rename", "_ny_os_rename"}, {"replace", "_ny_os_replace"}, {"remove", "os_unlink"},
        {"mkdir", "_ny_os_mkdir"}, {"link", "_ny_os_link"}};
    return m;
}

// The builtin a member of a builtin used as a namespace names: time.sleep is
// time_sleep, time.time is time, time.monotonic is time_monotonic. `has`
// says whether a builtin exists. "" when there is none.
template <typename HasFn>
std::string builtin_member(const std::string& base, const std::string& member, HasFn has) {
    if (has(base + "_" + member)) return base + "_" + member;
    if (base == "time" && has(member)) return member;
    return "";
}

// ── Builtin exception hierarchy ─────────────────────────────────────────────
// Parent of a builtin exception type, "" for the root / unknown names.
inline std::string builtin_exc_parent(const std::string& t) {
    static const char* table[][2] = {
        {"Exception", "BaseException"},
        {"SystemExit", "BaseException"}, {"KeyboardInterrupt", "BaseException"},
        {"GeneratorExit", "BaseException"},
        {"Error", "Exception"},
        {"OSError", "Exception"}, {"IOError", "OSError"}, {"EnvironmentError", "OSError"},
        {"FileNotFoundError", "OSError"}, {"FileExistsError", "OSError"},
        {"PermissionError", "OSError"}, {"IsADirectoryError", "OSError"},
        {"NotADirectoryError", "OSError"}, {"TimeoutError", "OSError"},
        {"InterruptedError", "OSError"}, {"ChildProcessError", "OSError"},
        {"ProcessLookupError", "OSError"}, {"BlockingIOError", "OSError"},
        {"ConnectionError", "OSError"}, {"BrokenPipeError", "ConnectionError"},
        {"ConnectionRefusedError", "ConnectionError"}, {"ConnectionResetError", "ConnectionError"},
        {"ArithmeticError", "Exception"}, {"ZeroDivisionError", "ArithmeticError"},
        {"OverflowError", "ArithmeticError"}, {"FloatingPointError", "ArithmeticError"},
        {"LookupError", "Exception"}, {"IndexError", "LookupError"}, {"KeyError", "LookupError"},
        {"RuntimeError", "Exception"}, {"RecursionError", "RuntimeError"},
        {"NotImplementedError", "RuntimeError"},
        {"ValueError", "Exception"}, {"UnicodeError", "ValueError"},
        {"UnicodeDecodeError", "UnicodeError"}, {"UnicodeEncodeError", "UnicodeError"},
        {"UnicodeTranslateError", "UnicodeError"}, {"ConnectionAbortedError", "ConnectionError"},
        {"gaierror", "OSError"}, {"herror", "OSError"},
        {"TypeError", "Exception"}, {"NameError", "Exception"},
        {"AttributeError", "Exception"}, {"ImportError", "Exception"},
        {"ModuleNotFoundError", "ImportError"}, {"AssertionError", "Exception"},
        {"StopIteration", "Exception"}, {"MemoryError", "Exception"},
        {"StopAsyncIteration", "Exception"}, {"CancelledError", "BaseException"},
        {"SSLError", "OSError"}, {"SSLCertVerificationError", "SSLError"}, {"SSLEOFError", "SSLError"},
        {"SSLZeroReturnError", "SSLError"}, {"SSLWantReadError", "SSLError"},
        {"SSLWantWriteError", "SSLError"}, {"SSLSyscallError", "SSLError"},
        {"SyntaxError", "Exception"}, {"EOFError", "Exception"},
        {"IndentationError", "SyntaxError"}, {"TabError", "IndentationError"},   // round 83
    };
    for (auto& row : table) if (t == row[0]) return row[1];
    return "";
}
inline bool is_builtin_exc(const std::string& t) {
    return t == "BaseException" || !builtin_exc_parent(t).empty();
}

// Does an exception of type `type` satisfy `except filter`? `user_parent`
// returns the parent of a user-defined class ("" when it is not one), so a
// class deriving from OSError is caught by `except OSError` and the other
// way round.
template <typename ParentFn>
bool exc_matches(const std::string& type, const std::string& filter, ParentFn user_parent) {
    if (filter.empty()) return true;
    if (filter == "BaseException") return true;
    // Anything that is not a system-exit style signal is an Exception; an
    // untyped raise (a plain string) is too.
    if (filter == "Exception" || filter == "Error") {
        return type != "SystemExit" && type != "KeyboardInterrupt" && type != "GeneratorExit" &&
               type != "CancelledError";
    }
    std::string cur = type;
    for (int depth = 0; depth < 32 && !cur.empty(); depth++) {
        if (cur == filter) return true;
        std::string up = user_parent(cur);
        if (up.empty()) up = builtin_exc_parent(cur);
        cur = up;
    }
    return false;
}

// `except Name:` with no `as` has always meant "catch everything and bind the
// message to Name" (`except e:`). A name that is clearly a type - a builtin
// exception, or anything Capitalised - is a type filter instead, as in Python.
inline bool except_name_is_type(const std::string& name) {
    if (name.empty()) return false;
    if (is_builtin_exc(name)) return true;
    return std::isupper(static_cast<unsigned char>(name[0])) != 0;
}

// ── Exception strings ───────────────────────────────────────────────────────
inline std::string make_exc(const std::string& type, const std::string& msg) {
    return "__exc__:" + type + ":" + msg;
}

// Split an exception string into type and message. Understands the tagged
// form "__exc__:Type:msg" and the "TypeError: msg" form the VM uses for its
// own errors. Anything else is an untyped error: type "" and the whole text.
inline void parse_exc(const std::string& s, std::string& type, std::string& msg) {
    type.clear(); msg = s;
    if (s.rfind("__exc__:", 0) == 0) {
        size_t c2 = s.find(':', 8);
        type = s.substr(8, c2 == std::string::npos ? std::string::npos : c2 - 8);
        msg = c2 == std::string::npos ? std::string() : s.substr(c2 + 1);
        return;
    }
    size_t colon = s.find(": ");
    if (colon != std::string::npos && colon > 0 && colon < 40) {
        std::string head = s.substr(0, colon);
        bool ident = std::isupper(static_cast<unsigned char>(head[0])) != 0;
        for (char c : head) if (!std::isalnum(static_cast<unsigned char>(c)) && c != '_') ident = false;
        if (ident && (is_builtin_exc(head) || head.size() > 5)) {
            size_t e = head.size();
            bool looks = is_builtin_exc(head)
                || (e > 5 && (head.compare(e - 5, 5, "Error") == 0))
                || (e > 9 && (head.compare(e - 9, 9, "Exception") == 0));
            if (looks) { type = head; msg = s.substr(colon + 2); }
        }
    }
}

// The type of a C++ exception that escaped from native code.
inline std::string native_exc_type(const std::exception& e) {
    if (dynamic_cast<const std::ios_base::failure*>(&e)) return "OSError";
    if (dynamic_cast<const std::bad_alloc*>(&e)) return "MemoryError";
    if (dynamic_cast<const std::out_of_range*>(&e)) return "IndexError";
    if (dynamic_cast<const std::invalid_argument*>(&e)) return "ValueError";
    if (dynamic_cast<const std::overflow_error*>(&e)) return "OverflowError";
    return "RuntimeError";
}

// repr of a class, as Python shows it: <class 'int'> for a builtin type and
// the prelude's own classes, <class '__main__.A'> for a class of the program,
// <class 'mod.A'> for a module's (round 77; it was <class A>).
inline bool is_builtin_type_name(const std::string& n) {
    static const char* const names[] = {"int", "float", "str", "bool", "list", "dict", "tuple", "set", "frozenset",
                                        "bytes", "bytearray", "complex", "object", "type", "slice", "range"};
    for (const char* x : names) if (n == x) return true;
    return false;
}
// The prelude's classes that are builtins in Python (round 77): shown as such.
inline bool is_prelude_builtin_class(const std::string& n) {
    return n == "property" || n == "staticmethod" || n == "classmethod" || n == "ellipsis"
        // round 78: the dict views and mappingproxy are the prelude's too
        || n == "dict_keys" || n == "dict_values" || n == "dict_items" || n == "mappingproxy"
        || n == "memoryview";   // round 84
}
// round 84: a builtin class of Python's that Nython defines as a class
// (object, the exceptions, range, property ... - the prelude's): its
// __module__ is "builtins" and its __doc__ CPython's (builtin_doc_key).
inline bool is_python_builtin_class(const std::string& n) {
    return is_builtin_type_name(n) || is_prelude_builtin_class(n);
}
// The key of a builtin's docstring in lib/_nydocs.ny (the prelude's
// _ny_builtin_doc): Python's dotted name for the name a builtin is tagged
// with - "math_sqrt" is math.sqrt, the dict builtin is tagged "map".
inline std::string builtin_doc_key(const std::string& tag) {
    if (tag == "map") return "dict";
    if (tag.rfind("math_", 0) == 0) return "math." + tag.substr(5);
    if (tag.rfind("cmath_", 0) == 0) return "cmath." + tag.substr(6);
    static const char* const sysn[][2] = {{"_ny_getrefcount", "sys.getrefcount"}, {"_ny_getsizeof", "sys.getsizeof"},
                                          {"_ny_intern", "sys.intern"}, {"_ny_exc_info", "sys.exc_info"},
                                          {"_ny_getframe", "sys._getframe"}, {"_ny_settrace", "sys.settrace"},
                                          {"_ny_setprofile", "sys.setprofile"}, {"_ny_gettrace", "sys.gettrace"},
                                          {"_ny_getprofile", "sys.getprofile"}, {"_ny_exc_current", "sys.exception"}};
    for (auto& p : sysn) if (tag == p[0]) return p[1];
    return tag;
}
// A native as the module exposing it shows it (round 84): its __name__ (the
// result), __qualname__, __module__ (*module), repr and __self__ -
// math_sqrt is math's sqrt, _ny_getrefcount sys's getrefcount, os_getcwd
// os's getcwd (CPython: posix's); every other native is builtins'.
inline std::string builtin_public(const std::string& tag, std::string* module = nullptr) {
    std::string k = builtin_doc_key(tag);
    if (k == tag && tag.rfind("os_", 0) == 0) {
        // the os_* natives os binds as they are (the others it wraps)
        static const char* const osn[] = {"chdir", "chmod", "cpu_count", "getcwd", "getpid", "getppid", "readlink",
                                          "unlink", "rmdir", "symlink", "system", "unsetenv", "urandom", "utime", "wait"};
        for (const char* n : osn) if (tag.compare(3, std::string::npos, n) == 0) { k = "os." + tag.substr(3); break; }
    }
    size_t d = k.find('.');
    if (d == std::string::npos || k == "map") {
        if (module) *module = "builtins";
        return k;
    }
    if (is_builtin_type_name(k.substr(0, d))) {   // str.upper: a builtin type's method
        if (module) *module = "builtins";
        return k.substr(d + 1);
    }
    if (module) *module = k.substr(0, d);
#ifdef _WIN32
    if (module && *module == "os") *module = "nt";   // (round 85) os re-exports nt's natives
#else
    if (module && *module == "os") *module = "posix";   // (round 85) os re-exports posix's (lib/posix.ny)
#endif
    return k.substr(d + 1);
}
inline std::string class_repr(const std::string& full) {
    std::string n = shown_class_name(full);
    if (is_builtin_type_name(n) || (n == full && is_prelude_builtin_class(n))) return "<class '" + n + "'>";
    // the builtin exceptions and object are builtins' (round 80: <class
    // '__main__.KeyError'>)
    if (n == full && (n == "object" || is_builtin_exc(n))) return "<class '" + n + "'>";
    if (n.find('.') == std::string::npos) n = "__main__." + n;
    return "<class '" + n + "'>";
}

// ── Type objects of the runtime's own kinds (round 77) ──────────────────────
// None, functions, bound methods, builtins, generators and the lazy iterators
// have type objects too (type(None) is NoneType, type(f) the function type):
// tagged "__rtype__:<name>" on both engines, never global names. Each still
// equals the legacy name type() gave for it (type(f) == "function").
struct RuntimeType { const char* name; const char* legacy; const char* module; };
inline const RuntimeType* runtime_type(const std::string& n) {
    static const RuntimeType t[] = {
        {"NoneType", "none", "builtins"},
        {"function", "function", "builtins"},
        {"method", "function", "builtins"},
        {"builtin_function_or_method", "builtin", "builtins"},
        {"generator", "generator", "builtins"},
        {"zip", "generator", "builtins"}, {"map", "generator", "builtins"},
        {"filter", "generator", "builtins"}, {"enumerate", "generator", "builtins"},
        {"islice", "generator", "itertools"},
        {"list_iterator", "generator", "builtins"}, {"tuple_iterator", "generator", "builtins"},
        {"str_iterator", "generator", "builtins"}, {"str_ascii_iterator", "generator", "builtins"},
        {"dict_keyiterator", "generator", "builtins"},
        {"set_iterator", "generator", "builtins"}, {"bytes_iterator", "generator", "builtins"},
        {"bytearray_iterator", "generator", "builtins"},
        {"range_iterator", "generator", "builtins"}, {"iterator", "generator", "builtins"},
        // round 78: the iterators of dict views and of reversed()
        {"dict_valueiterator", "generator", "builtins"}, {"dict_itemiterator", "generator", "builtins"},
        {"dict_reversekeyiterator", "generator", "builtins"}, {"dict_reversevalueiterator", "generator", "builtins"},
        {"dict_reverseitemiterator", "generator", "builtins"}, {"list_reverseiterator", "generator", "builtins"},
        {"reversed", "generator", "builtins"},
    };
    for (auto& x : t) if (n == x.name) return &x;
    return nullptr;
}
inline std::string runtime_type_repr(const RuntimeType& t) {
    return std::string("<class '") + (std::string(t.module) == "builtins" ? "" : std::string(t.module) + ".") + t.name + "'>";
}
// What every object answers to (CPython 3.11's dir(object())), and what an
// instance of a class made by a class statement adds - dir() lists them as
// Python does (round 77).
inline const std::vector<std::string>& object_dir_names() {
    static const std::vector<std::string> n = {
        "__class__", "__delattr__", "__dir__", "__doc__", "__eq__", "__format__", "__ge__",
        "__getattribute__", "__getstate__", "__gt__", "__hash__", "__init__", "__init_subclass__",
        "__le__", "__lt__", "__ne__", "__new__", "__reduce__", "__reduce_ex__", "__repr__",
        "__setattr__", "__sizeof__", "__str__", "__subclasshook__"};
    return n;
}
inline const std::vector<std::string>& class_dir_names() {
    static const std::vector<std::string> n = {"__dict__", "__module__", "__weakref__"};
    return n;
}
// A dict's own methods (round 77): read with `.` they win over a key of the
// same name (d = {"get": 1}; d.get("x") is the method), so code calling them
// on any dict is safe; any other name still reads the key (Nython's d.key).
inline bool is_dict_method_name(const std::string& n) {
    static const char* const names[] = {"keys", "values", "items", "get", "pop", "popitem", "setdefault",
                                        "update", "clear", "copy", "fromkeys"};
    for (const char* x : names) if (n == x) return true;
    return false;
}
// The iterator iter(x) gives for a value whose type is named `tn` (a str:
// `ascii`, all its characters ASCII, as CPython 3.11 names it).
inline std::string iterator_type_for(const std::string& tn, bool ascii = true) {
    if (tn == "list" || tn == "tuple" || tn == "set" || tn == "bytes") return tn + "_iterator";
    if (tn == "frozenset") return "set_iterator";
    if (tn == "bytearray") return "bytearray_iterator";
    if (tn == "str") return ascii ? "str_ascii_iterator" : "str_iterator";
    if (tn == "dict") return "dict_keyiterator";
    return "iterator";
}

// `from m import a as b`: ImportNode::names holds "a\x05b" (the parser);
// both engines bind it with this split - {name in the module, name bound}.
inline std::pair<std::string, std::string> import_name_alias(const std::string& n) {
    size_t p = n.find('\x05');
    if (p == std::string::npos) return {n, n};
    return {n.substr(0, p), n.substr(p + 1)};
}

// Standard module names a bare `import` binds to the Python module in
// lib/<name>.ny when there is one (round 77). They were acknowledgements of
// builtin groups - `import json` bound no `json`, so json.dumps was a
// NameError; the legacy flat builtins (json_encode, re_match, random_int,
// ...) stay registered regardless.
inline bool prefers_lib_module(const std::string& name) {
    static const char* const names[] = {"json", "re", "random", "datetime", "time",
                                        "io", "string", "threading", "struct", "math_lib"};
    for (const char* n : names) if (name == n) return true;
    return false;
}

// Builtins that take file-system paths: an argument with __fspath__ (a
// pathlib.Path, os.PathLike) reaches them as the string it returns, as
// Python's os functions and open() accept path-like objects (both engines:
// NythonExecutor::callBuiltin, and the VM's builtin bridge).
inline bool takes_paths(const std::string& n) {
    if (n.rfind("os_", 0) == 0 || n.rfind("file_", 0) == 0 || n.rfind("path_", 0) == 0 ||
        n.rfind("fs_", 0) == 0)
        return true;
    static const char* const names[] = {"open", "read_file", "write_file", "append_file", "read_bytes",
                                        "write_bytes", "read_text", "write_text", "load_text",
                                        "save_text", "append_text", "listdir", "list_dir", "glob",
                                        "fnmatch", "remove_file", "subprocess_run", "_ny_os_call"};
    for (const char* x : names) if (n == x) return true;
    return false;
}

} // namespace nyrt
