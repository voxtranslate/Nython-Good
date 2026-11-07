// Nython — NyPyParser.cpp — CPython 3.12's PEG parser (round 88, part O).
//
// src/pyfront/parser.inc is Parser/parser.c - what pegen generates from
// Grammar/python.gram, rule for rule - made C++ by tools/gen_pyfront.py. It
// is a unit of its own (40,000 lines): editing NyPyFront.cpp does not
// recompile it. See include/NyPyFront.hpp.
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
}
