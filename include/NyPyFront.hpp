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
    std::string text;          // the token inserted (or deleted)
};
struct Repair {
    std::vector<Edit> edits;
    int cost = 0;
    std::string describe() const;   // "insert ':'", "delete 'x'", "insert ')' then delete ','"
};

// What CPython raises: the class (SyntaxError, IndentationError, TabError;
// MemoryError for a parser stack overflow), msg, and the fields of
// SyntaxError(msg, (filename, lineno, offset, text, end_lineno, end_offset))
// - a has_* false is None.
struct Error {
    std::string type = "SyntaxError";
    std::string msg;
    std::string filename;
    bool has_lineno = false, has_offset = false, has_text = false, has_end_lineno = false, has_end_offset = false;
    int64_t lineno = 0, offset = 0, end_lineno = 0, end_offset = 0;
    std::string text;
    // args is (msg,) and the location attributes only, as CPython's symbol
    // table and future-statement pass set them; otherwise args is
    // (msg, (filename, lineno, offset, text, end_lineno, end_offset))
    bool short_args = false;
    std::vector<Repair> repairs;   // Nython's: the least-cost repairs at this error
};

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

// The text CPython prints for an uncaught SyntaxError (pythonrun.c's
// print_exception_file_and_line and print_error_text): the File line, the
// source line and the carets, then "Type: msg".
std::string format(const Error& e);

}  // namespace nypyfront
#endif
