// Nython — NyPyParser.cpp — CPython 3.12's PEG parser (round 88, part O).
//
// src/pyfront/parser.inc is Parser/parser.c - what pegen generates from
// Grammar/python.gram, rule for rule - made C++ by tools/gen_pyfront.py. It
// is a unit of its own (40,000 lines): editing NyPyFront.cpp does not
// recompile it. See include/NyPyFront.hpp.
// CPython-derived (CPython 3.12.3's Parser/parser.c): see thirdparty/cpython/LICENSE
// (the PSF License Agreement).
#include "pyfront/shim.h"

#if defined(__GNUC__)
#pragma GCC diagnostic ignored "-Wunused-function"
#pragma GCC diagnostic ignored "-Wconversion-null"
#pragma GCC diagnostic ignored "-Wunused-parameter"
#pragma GCC diagnostic ignored "-Wunused-variable"
#pragma GCC diagnostic ignored "-Wunused-but-set-variable"
#pragma GCC diagnostic ignored "-Wunused-label"
#pragma GCC diagnostic ignored "-Wsign-compare"
#pragma GCC diagnostic ignored "-Wmissing-field-initializers"
#pragma GCC diagnostic ignored "-Wpedantic"
#pragma GCC diagnostic ignored "-Weffc++"
#endif

namespace nypyfront {
#include "pyfront/parser.inc"

// The spelling of keyword token `type` (the grammar's keyword table), for
// the repair engine's insertions; NULL when it is not a keyword.
const char* pyf_keyword_text(int type) {
    for (int n = 0; n < n_keyword_lists; n++)
        for (KeywordToken* k = reserved_keywords[n]; k && k->str; k++)
            if (k->type == type) return k->str;
    return nullptr;
}
// The keyword token type of `text`, or -1
int pyf_keyword_type(const char* text) {
    for (int n = 0; n < n_keyword_lists; n++)
        for (KeywordToken* k = reserved_keywords[n]; k && k->str; k++)
            if (std::strcmp(k->str, text) == 0) return k->type;
    return -1;
}
// The grammar's soft keyword number `k` ("_", "case", "match", "type"), or NULL
const char* pyf_soft_keyword(int k) {
    for (int n = 0; soft_keywords[n]; n++)
        if (n == k) return soft_keywords[n];
    return nullptr;
}
}
