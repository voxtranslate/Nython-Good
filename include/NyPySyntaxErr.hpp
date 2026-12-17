#ifndef NYTHON_NYPYSYNTAXERR_HPP
#define NYTHON_NYPYSYNTAXERR_HPP
// Round 88, part O: the nython::exception::SyntaxError that carries a
// CPython error (include/NyPyFront.hpp) - thrown by the Lexer for
// Python-language source CPython rejects, and by Parser::parse when a
// Nython-language program fails where Python fails too. Its location is
// CPython's (1-based line and character column); py_type / py / py_report
// carry the class, the fields (NyExcTypes.hpp ny_syntax_encode) and the
// text CPython prints for an uncaught one.
#include "Except.hpp"
#include "NyPyFront.hpp"
#include "NyExcTypes.hpp"

inline nython::exception::SyntaxError ny_py_syntax_error(const nypyfront::Error& e, const std::string& source,
                                                         nypyfront::Mode mode, bool python_language = false) {
    nython::lexer::Location loc((uint32_t)(e.has_lineno && e.lineno > 0 ? e.lineno : 1),
                                (uint32_t)(e.has_offset && e.offset > 0 ? e.offset : 1), e.filename);
    nython::exception::SyntaxError se(loc, e.msg);
    se.py_type = e.type;
    se.py = nypyfront::encode(e, source, mode);
    se.py_report = nypyfront::format(e);
    se.py_lang = python_language;
    return se;
}

// The exception string both engines raise for a syntax error where code was
// parsed (compile/exec/eval, an import): "__exc__:Type:<fields>" - CPython's
// error as the front end gave it, else Nython's own with its location and
// the source line (lineno and offset 1-based; no end), so a SyntaxError
// always has them.
inline std::string ny_syntax_flow(const std::string& py_type, const std::string& py, const std::string& message,
                                  const nython::lexer::Location& loc, const std::string& source) {
    if (!py.empty()) return "__exc__:" + py_type + ":" + py;
    nython::NySyntaxParts p;
    p.msg = message;
    p.has_filename = true;
    p.filename = loc.filename;
    p.has_lineno = true;
    p.lineno = loc.row;
    p.has_offset = true;
    p.offset = loc.column;
    size_t at = 0;
    for (uint32_t l = 1; l < loc.row && at != std::string::npos; l++) {
        at = source.find('\n', at);
        if (at != std::string::npos) at++;
    }
    if (at != std::string::npos && at <= source.size()) {
        size_t e = source.find('\n', at);
        p.has_text = true;
        p.text = e == std::string::npos ? source.substr(at) + "\n" : source.substr(at, e - at + 1);
    }
    p.source = source;
    return "__exc__:SyntaxError:" + nython::ny_syntax_encode(p);
}
inline std::string ny_syntax_flow(nython::exception::SyntaxError& e, const std::string& source) {
    return ny_syntax_flow(e.py_type, e.py, e.message(), e.location(), source);
}

#endif
