#ifndef NYTHON_NYPYFRONT_HPP
#define NYTHON_NYPYFRONT_HPP
/*=============================================================================
 * Nython — NyPyFront.hpp — Python's syntax errors, as CPython 3.12 raises them
 * (round 88, part O)
 *
 * Nython's own parser reads both languages and is lenient where Python is
 * not. Python-language source (.py, `# nython: python`, code compiled from
 * such a file, ast.parse) is checked first by CPython 3.12's own front end
 * ported to C++ (src/pyfront/: the tokenizer, the PEG parser pegen makes
 * from Grammar/python.gram with its invalid_* rules, the action helpers, the
 * error machinery; src/NyPyFront.cpp: what CPython's symtable and compiler
 * reject), so a program is rejected exactly where CPython rejects it, with
 * CPython's class, message and positions. Nython-language source that
 * Nython's parser rejects gets CPython's message when Python rejects the
 * same place (Parser::parse).
 *
 * On top of it, Nython's addition: a least-cost repair engine after
 * Diekmann & Tratt 2020 (CPCT+) - every minimal-cost sequence of token
 * insertions, deletions and shifts that lets parsing go on, and several
 * independent errors per run (repair()).
 *
 * The front end is derived from CPython 3.12.3's C sources (Copyright (c)
 * 2001-2024 Python Software Foundation): see thirdparty/cpython/LICENSE
 * (the PSF License Agreement, retained as it asks).
 *=============================================================================*/
#include <cstdint>
#include <string>
#include <vector>

namespace nypyfront {

// CPython's compile() flags this front end reads
enum : int {
    CF_DONT_IMPLY_DEDENT = 0x0200,
    CF_ONLY_AST = 0x0400,
    CF_TYPE_COMMENTS = 0x1000,
    CF_ALLOW_TOP_LEVEL_AWAIT = 0x2000,
    CF_ALLOW_INCOMPLETE_INPUT = 0x4000,
    CF_BARRY_AS_BDFL = 0x400000,
};
enum Mode { EXEC, EVAL, SINGLE, FUNC_TYPE };

// One repair: insert the token `text` before (line, col), or delete the
// token there; a repair sequence is what lets parsing go on.
struct Edit {
    char kind = 'i';           // 'i' insert, 'd' delete
    int line = 0, col = 0;     // 1-based line, 0-based character column
    std::string text{};        // the token inserted (or deleted)
    std::string what{};        // what it is: "':'", "a name", "indentation" ...
};
struct Repair {
    std::vector<Edit> edits{};
    int cost = 0;
    std::string describe() const;   // "insert ':'", "delete 'x'", "insert ')' then delete ','"
};

// What CPython raises: the class (SyntaxError, IndentationError, TabError;
// MemoryError for a parser stack overflow), msg, and the fields of
// SyntaxError(msg, (filename, lineno, offset, text, end_lineno, end_offset))
// - a has_* false is None.
struct Error {
    std::string type = "SyntaxError";
    std::string msg{};
    std::string filename{};
    bool has_lineno = false, has_offset = false, has_text = false, has_end_lineno = false, has_end_offset = false;
    int64_t lineno = 0, offset = 0, end_lineno = 0, end_offset = 0;
    std::string text{};
    // args is (msg,) and the location attributes only, as CPython's symbol
    // table and future-statement pass set them; otherwise args is
    // (msg, (filename, lineno, offset, text, end_lineno, end_offset))
    bool short_args = false;
    // how far the parser read before it failed: the last token of its first
    // pass (1-based line, 0-based character column; is_eol: a NEWLINE,
    // ENDMARKER or indentation token) - what Parser::parse compares with
    // Nython's own error to tell whether the two languages fail at the same
    // place
    int reach_line = 0, reach_col = 0;
    bool reach_eol = false, from_parser = false;
    std::vector<Repair> repairs{};   // Nython's: the least-cost repairs at this error
};

// What the Lexer's check of Python-language source uses (Lexer::tokenize):
// compile() / exec() / eval() / ast.parse set the mode, CPython's flags and
// whether the compiler's checks run (not for ast.parse) for the source they
// lex; the default is a file's: exec, no flags, every check.
struct ModeScope {
    ModeScope(Mode m, int cf_flags, bool compile_checks = true);
    ~ModeScope();
    Mode saved_mode;
    int saved_flags;
    bool saved_checks;
};
// While one lives on this thread, the Lexer checks nothing (nylsp's and the
// editor services' own lenient parses: they report CPython's errors through
// check() themselves).
struct Suppress {
    Suppress();
    ~Suppress();
};
bool suppressed();
Mode current_mode();
int current_flags();
bool current_compile_checks();
const char* mode_name(Mode m);
// An Error as the engines carry it (NyExcTypes.hpp ny_syntax_encode): the
// fields, and the source and mode for SyntaxError.ny_repairs.
std::string encode(const Error& e, const std::string& source, Mode m);

// Nython-language source Nython's parser rejected at (line, col) (1-based,
// characters): CPython's error for it when Python rejects the same place -
// its parser read at least as far as Nython's did, so what came before is
// Python too and the error is the two languages' common one.
bool common_error(const std::string& source, const std::string& filename, int line, int col, Error* out);

// Checks `source` as CPython 3.12's compile(source, filename, mode, flags)
// would: true when it compiles (the parser, then what CPython's symtable and
// compiler reject); otherwise `err` is the exception. `compile_checks`
// false stops after the parser (ast.parse). Thread-safe.
bool check(const std::string& source, const std::string& filename, Mode mode, int cf_flags, Error* err,
           bool compile_checks = true);

// The least-cost repairs (Nython's addition): up to `max_errors` errors,
// each with every minimal-cost repair that lets parsing go on, each error
// found after applying the first-ranked repair of the one before. The
// first error is check()'s.
std::vector<Error> repair(const std::string& source, const std::string& filename, Mode mode, int max_errors = 10);

// The cache of checked sources, after CPython's bytecode cache (PEP 3147's
// __pycache__, PEP 552's checked-hash validation): a Python-language file
// that passed check() is recorded in __pycache__/<name>.nython-pyfront
// beside it (under the prefix instead, as sys.pycache_prefix /
// PYTHONPYCACHEPREFIX put a .pyc), keyed by the source's size and hash, the
// front end's version and the mode/flags; a later run that finds a valid
// entry skips the pass. A failing file is never recorded; entries that do
// not match (another version, corrupt) are ignored and rewritten; a write
// that fails is skipped. The engines keep the policy in step with
// sys.dont_write_bytecode / sys.pycache_prefix (-B, PYTHONDONTWRITEBYTECODE).
void set_cache_policy(bool write, const std::string& prefix);
bool cache_valid(const std::string& path, const std::string& source, Mode mode, int cf_flags, bool compile_checks);
void cache_store(const std::string& path, const std::string& source, Mode mode, int cf_flags, bool compile_checks);
std::string cache_path(const std::string& path);   // where the entry is ("" when there is no place)
// round 92: the same cache directory, other kinds of entry. A blob lives in
// __pycache__/<name><ext> (or under the pycache prefix) beside the source and
// is read whole; put follows this cache's rules - only inside a CacheScope,
// never when -B / PYTHONDONTWRITEBYTECODE / sys.dont_write_bytecode say so,
// written to a temporary file and renamed into place. (The AST cache,
// src/NyAstCache.cpp, keeps its entries this way.)
std::string cache_path_ext(const std::string& path, const char* ext);
bool cache_blob_get(const std::string& path, const char* ext, std::string& out);
bool cache_blob_put(const std::string& path, const char* ext, const std::string& data);
bool cache_write_allowed();            // an import on this thread, and writing not switched off
int cache_revision();                  // raised when what the front end accepts changes
// While one lives on this thread a file that passes is recorded: the
// engines' import of a module file (CPython's import system writes .pyc
// files; running a main file, and the tools that read files, do not)
struct CacheScope {
    CacheScope();
    ~CacheScope();
};

// The errors and their repairs as JSON: [{"type", "msg", "filename",
// "lineno", "offset", "end_lineno", "end_offset", "repairs": [{"cost",
// "describe", "edits": [{"kind": "insert"|"delete", "line", "col", "text",
// "what"}]}]}] - lines 1-based, columns 0-based characters (nython
// --explain-syntax --json; tools/syntax_repair_eval.py reads it).
std::string to_json(const std::vector<Error>& errs);

// The text CPython prints for an uncaught SyntaxError (pythonrun.c's
// print_exception_file_and_line and print_error_text): the File line, the
// source line and the carets, then "Type: msg".
std::string format(const Error& e);

}  // namespace nypyfront
#endif
