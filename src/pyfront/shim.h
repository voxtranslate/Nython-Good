// src/pyfront/shim.h - round 88, part O: what CPython's front end (its
// tokenizer, the PEG parser pegen generated from Grammar/python.gram, the
// parser's action helpers and error machinery) needs of CPython, so that
// those files - ported from CPython 3.12 with as few changes as C++ asks -
// run inside Nython. Internal to src/NyPyFront.cpp and src/NyPyParser.cpp:
// everything is in namespace nypyfront and the token / CPython macros
// (NAME, NEWLINE, EXTRA, CHECK, RAISE_SYNTAX_ERROR...) are defined here
// only. The public interface is include/NyPyFront.hpp.
//
// Objects: a PyObject is a str (UTF-8), bytes, a number's literal text, a
// singleton, an exception type or a tuple; they live in a per-parse pool
// freed when the parse ends (reference counts are no-ops). Exceptions: one
// "current exception" per thread, as CPython's PyErr_* (type + value).
// CPython's types, macros and constants it restates are CPython 3.12.3's (Copyright (c) 2001-2024
// Python Software Foundation): see thirdparty/cpython/LICENSE (the PSF License Agreement).
#pragma once
#if defined(__GNUC__)
#pragma GCC diagnostic ignored "-Weffc++"   // (C structs of the ported files)
// (asdl sequences are C's struct hack - `T typed_elements[1]` with the
// elements past it - which GCC's -O2 bounds analysis takes for a 1-array)
#pragma GCC diagnostic ignored "-Warray-bounds"
#endif
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cctype>
#include <climits>
#include <string>
#include <type_traits>
#include <vector>
#include <deque>

namespace nypyfront {

typedef ptrdiff_t Py_ssize_t;
typedef uint32_t Py_UCS4;

// ── PegAny: C's implicit void * conversions, which C++ does not make ──────
struct PegAny {
    void* p = nullptr;
    PegAny() = default;
    PegAny(std::nullptr_t) {}
    // `= NULL` where NULL is an integer constant: of whichever type the C
    // library gives it (glibc's __null is long, MinGW-w64's 0LL on Win64 -
    // long is 32 bits there), so one exact match for every integer type
    template <class I, typename std::enable_if<std::is_integral<I>::value, int>::type = 0> PegAny(I) {}
    template <class T> PegAny(T* q) : p((void*)q) {}
    template <class T> operator T*() const { return (T*)p; }
    explicit operator bool() const { return p != nullptr; }
    bool operator!() const { return p == nullptr; }
};
inline bool operator==(const PegAny& a, std::nullptr_t) { return a.p == nullptr; }
inline bool operator!=(const PegAny& a, std::nullptr_t) { return a.p != nullptr; }
template <class T> inline bool operator==(const PegAny& a, T* b) { return a.p == (void*)b; }
template <class T> inline bool operator!=(const PegAny& a, T* b) { return a.p != (void*)b; }
template <class I, typename std::enable_if<std::is_integral<I>::value, int>::type = 0>
inline bool operator==(const PegAny& a, I b) { return b == 0 && a.p == nullptr; }
template <class I, typename std::enable_if<std::is_integral<I>::value, int>::type = 0>
inline bool operator!=(const PegAny& a, I b) { return !(b == 0 && a.p == nullptr); }

// ── objects ───────────────────────────────────────────────────────────────
enum ObKind : uint8_t { OB_STR, OB_BYTES, OB_INT, OB_FLOAT, OB_COMPLEX, OB_TRUE, OB_FALSE, OB_NONE,
                        OB_ELLIPSIS, OB_TYPE, OB_TUPLE, OB_EXC, OB_DICT, OB_SET, OB_LIST, OB_ITER, OB_STE };
struct PyCont;   // a dict's or set's entries (NyPyFront.cpp)
struct PyObject {
    ObKind kind = OB_STR;
    std::string s;                    // str: UTF-8; bytes: the bytes; number: its text; type/exc: name / message
    PyObject* base = nullptr;         // OB_TYPE: its base; OB_EXC: its type; OB_ITER: what it iterates
    std::vector<PyObject*> items;     // OB_TUPLE, OB_LIST
    int64_t ival = 0;                 // OB_INT's value (symtable's flags); OB_ITER's position
    PyCont* cont = nullptr;           // OB_DICT, OB_SET (insertion ordered)
    PyObject() = default;
    PyObject(ObKind k, const char* name, PyObject* b) : kind(k), s(name), base(b) {}
    virtual ~PyObject() = default;
};
typedef PyObject PyTypeObject;
typedef PyObject PyBytesObject;
typedef PyObject PyUnicodeObject;

PyObject* pyf_new(ObKind k);                       // pooled for the parse
PyObject* pyf_str(const char* s, size_t n);
inline PyObject* pyf_str(const std::string& s) { return pyf_str(s.data(), s.size()); }

extern PyObject _Py_TrueStruct, _Py_FalseStruct, _Py_NoneStruct, _Py_EllipsisObject;
#define Py_True (&::nypyfront::_Py_TrueStruct)
#define Py_False (&::nypyfront::_Py_FalseStruct)
#define Py_None (&::nypyfront::_Py_NoneStruct)
#define Py_Ellipsis (&::nypyfront::_Py_EllipsisObject)

#define Py_INCREF(o) ((void)(o))
#define Py_DECREF(o) ((void)(o))
#define Py_XINCREF(o) ((void)(o))
#define Py_XDECREF(o) ((void)(o))
#define Py_CLEAR(o) ((o) = NULL)
#define Py_SETREF(dst, src) ((dst) = (src))
#define Py_NewRef(o) (o)
#define Py_XNewRef(o) (o)
#define Py_TYPE(o) ((o)->base)

// exception types (base chains as CPython's)
extern PyObject PyExc_BaseException_, PyExc_Exception_, PyExc_SyntaxError_, PyExc_IndentationError_,
    PyExc_TabError_, PyExc_ValueError_, PyExc_UnicodeError_, PyExc_UnicodeDecodeError_,
    PyExc_OverflowError_, PyExc_MemoryError_, PyExc_LookupError_, PyExc_KeyboardInterrupt_,
    PyExc_TypeError_, PyExc_SystemError_, PyExc_Warning_, PyExc_SyntaxWarning_,
    PyExc_DeprecationWarning_, PyExc_OSError_, PyExc_StopIteration_;
#define PyExc_SyntaxError (&::nypyfront::PyExc_SyntaxError_)
#define PyExc_IndentationError (&::nypyfront::PyExc_IndentationError_)
#define PyExc_TabError (&::nypyfront::PyExc_TabError_)
#define PyExc_ValueError (&::nypyfront::PyExc_ValueError_)
#define PyExc_UnicodeError (&::nypyfront::PyExc_UnicodeError_)
#define PyExc_UnicodeDecodeError (&::nypyfront::PyExc_UnicodeDecodeError_)
#define PyExc_OverflowError (&::nypyfront::PyExc_OverflowError_)
#define PyExc_MemoryError (&::nypyfront::PyExc_MemoryError_)
#define PyExc_LookupError (&::nypyfront::PyExc_LookupError_)
#define PyExc_KeyboardInterrupt (&::nypyfront::PyExc_KeyboardInterrupt_)
#define PyExc_TypeError (&::nypyfront::PyExc_TypeError_)
#define PyExc_SystemError (&::nypyfront::PyExc_SystemError_)
#define PyExc_SyntaxWarning (&::nypyfront::PyExc_SyntaxWarning_)
#define PyExc_DeprecationWarning (&::nypyfront::PyExc_DeprecationWarning_)
#define PyExc_OSError (&::nypyfront::PyExc_OSError_)
#define PyExc_StopIteration (&::nypyfront::PyExc_StopIteration_)

// the current exception (per thread). A SyntaxError's value is CPython's
// args tuple (msg, (filename, lineno, offset, text, end_lineno, end_offset)).
PyObject* PyErr_Occurred();
int PyErr_ExceptionMatches(PyObject* type);
int PyErr_GivenExceptionMatches(PyObject* given, PyObject* type);
void PyErr_SetObject(PyObject* type, PyObject* value);
void PyErr_SetString(PyObject* type, const char* msg);
void PyErr_SetNone(PyObject* type);
PyObject* PyErr_Format(PyObject* type, const char* fmt, ...);
PyObject* PyErr_NoMemory();
void PyErr_Clear();
void PyErr_Fetch(PyObject** t, PyObject** v, PyObject** tb);
void PyErr_Restore(PyObject* t, PyObject* v, PyObject* tb);
PyObject* PyErr_GetRaisedException();    // the value of the current one (cleared)
void PyErr_BadInternalCall();
// warnings are not reported (CPython's default filters would only print
// them; the program is accepted either way)
inline int PyErr_WarnExplicitObject(PyObject*, PyObject*, PyObject*, int, PyObject*, PyObject*) { return 0; }

// strings
PyObject* PyUnicode_FromFormatV(const char* fmt, va_list va);
PyObject* PyUnicode_FromFormat(const char* fmt, ...);
PyObject* PyUnicode_DecodeUTF8(const char* s, Py_ssize_t n, const char* errors);
PyObject* PyUnicode_FromString(const char* s);
PyObject* PyUnicode_FromStringAndSize(const char* s, Py_ssize_t n);
Py_ssize_t PyUnicode_GET_LENGTH(PyObject* o);
inline Py_ssize_t PyUnicode_GetLength(PyObject* o) { return PyUnicode_GET_LENGTH(o); }
Py_UCS4 PyUnicode_READ_CHAR(PyObject* o, Py_ssize_t i);
PyObject* PyUnicode_Substring(PyObject* o, Py_ssize_t a, Py_ssize_t b);
inline const char* PyUnicode_AsUTF8(PyObject* o) { return o->s.c_str(); }
inline const char* PyUnicode_AsUTF8AndSize(PyObject* o, Py_ssize_t* n) { if (n) *n = (Py_ssize_t)o->s.size(); return o->s.c_str(); }
PyObject* PyUnicode_AsUTF8String(PyObject* o);
int PyUnicode_IS_ASCII(PyObject* o);
inline int PyUnicode_Check(PyObject* o) { return o && o->kind == OB_STR; }
inline int PyUnicode_CheckExact(PyObject* o) { return PyUnicode_Check(o); }
inline int PyUnicode_READY(PyObject*) { return 0; }
inline int PyUnicode_IS_READY(PyObject*) { return 1; }
inline void PyUnicode_InternInPlace(PyObject**) {}
inline PyObject* PyUnicode_InternFromString(const char* s) { return PyUnicode_FromString(s); }
inline int PyUnicode_CompareWithASCIIString(PyObject* o, const char* s) { return std::strcmp(o->s.c_str(), s); }
inline int _PyUnicode_EqualToASCIIString(PyObject* o, const char* s) { return o->s == s; }
Py_ssize_t _PyUnicode_ScanIdentifier(PyObject* o);
int Py_UNICODE_ISPRINTABLE(Py_UCS4 ch);
PyObject* PyObject_Str(PyObject* o);

// ints, dicts, sets, lists, tuples (what symtable.c uses; insertion ordered)
PyObject* PyLong_FromLong(long v);
PyObject* PyLong_FromLongLong(long long v);
// (the whole pointer: long is 32 bits on Windows, as symtable's block keys need)
inline PyObject* PyLong_FromVoidPtr(void* p) { return PyLong_FromLongLong((long long)(intptr_t)p); }
inline long PyLong_AS_LONG(PyObject* o) { return (long)o->ival; }
inline long PyLong_AsLong(PyObject* o) { return (long)o->ival; }
inline int PyLong_Check(PyObject* o) { return o && o->kind == OB_INT; }
PyObject* PyDict_New();
int PyDict_SetItem(PyObject* d, PyObject* k, PyObject* v);
PyObject* PyDict_GetItemWithError(PyObject* d, PyObject* k);
int PyDict_Next(PyObject* d, Py_ssize_t* pos, PyObject** k, PyObject** v);
int PyDict_DelItemString(PyObject* d, const char* k);
PyObject* PySet_New(PyObject* iterable);
int PySet_Add(PyObject* s, PyObject* k);
int PySet_Discard(PyObject* s, PyObject* k);
int PySet_Contains(PyObject* s, PyObject* k);
Py_ssize_t PySet_Size(PyObject* s);
PyObject* PyNumber_InPlaceOr(PyObject* a, PyObject* b);
PyObject* PyObject_GetIter(PyObject* o);
PyObject* PyIter_Next(PyObject* it);
PyObject* PyList_New(Py_ssize_t n);
int PyList_Append(PyObject* l, PyObject* v);
inline Py_ssize_t PyList_GET_SIZE(PyObject* l) { return (Py_ssize_t)l->items.size(); }
inline PyObject* PyList_GET_ITEM(PyObject* l, Py_ssize_t i) { return l->items[(size_t)i]; }
int PyList_SetSlice(PyObject* l, Py_ssize_t a, Py_ssize_t b, PyObject* v);
inline PyObject* PyTuple_GET_ITEM(PyObject* t, Py_ssize_t i) { return t->items[(size_t)i]; }
inline int PyTuple_CheckExact(PyObject* o) { return o && o->kind == OB_TUPLE; }
inline int PyUnicode_Compare(PyObject* a, PyObject* b) { return a->s.compare(b->s); }
Py_ssize_t PyUnicode_FindChar(PyObject* s, Py_UCS4 ch, Py_ssize_t a, Py_ssize_t b, int direction);
PyObject* pyf_id(const char* s);   // an interned str for CPython's _Py_ID / _Py_STR
#define _Py_ID(n) (*::nypyfront::pyf_id(#n))
#define _Py_DECLARE_STR(n, v) static PyObject* const pyf_str_##n = ::nypyfront::pyf_id(v)
#define _Py_STR(n) (*pyf_str_##n)

// bytes
PyObject* PyBytes_FromStringAndSize(const char* s, Py_ssize_t n);
inline PyObject* PyBytes_FromString(const char* s) { return PyBytes_FromStringAndSize(s, (Py_ssize_t)std::strlen(s)); }
inline char* PyBytes_AS_STRING(PyObject* o) { return o->s.data(); }
inline char* PyBytes_AsString(PyObject* o) { return o->s.data(); }
inline Py_ssize_t PyBytes_GET_SIZE(PyObject* o) { return (Py_ssize_t)o->s.size(); }
inline int PyBytes_AsStringAndSize(PyObject* o, char** s, Py_ssize_t* n) { *s = o->s.data(); if (n) *n = (Py_ssize_t)o->s.size(); return 0; }
inline int PyBytes_Check(PyObject* o) { return o && o->kind == OB_BYTES; }
inline int PyBytes_CheckExact(PyObject* o) { return PyBytes_Check(o); }
void PyBytes_Concat(PyObject** a, PyObject* b);
inline int PyComplex_CheckExact(PyObject* o) { return o && o->kind == OB_COMPLEX; }

// memory (C's malloc converts to any pointer)
inline PegAny PyMem_Malloc(size_t n) { return PegAny(std::malloc(n ? n : 1)); }
inline PegAny PyMem_Calloc(size_t a, size_t b) { return PegAny(std::calloc(a ? a : 1, b ? b : 1)); }
inline PegAny PyMem_Realloc(void* p, size_t n) { return PegAny(std::realloc(p, n ? n : 1)); }
inline void PyMem_Free(void* p) { std::free(p); }
#define PyObject_Malloc PyMem_Malloc
#define PyObject_Free PyMem_Free

struct PyArena {
    std::vector<char*> blocks;
    size_t used = 0, cap = 0;
    ~PyArena() { for (char* b : blocks) std::free(b); }
};
void* _PyArena_Malloc_(PyArena* a, size_t n);
inline PegAny _PyArena_Malloc(PyArena* a, size_t n) { return PegAny(_PyArena_Malloc_(a, n)); }
inline int _PyArena_AddPyObject(PyArena*, PyObject*) { return 0; }

#define Py_CHARMASK(c) ((unsigned char)((c) & 0xff))
#define Py_ISALNUM(c) (std::isalnum((unsigned char)(c)) != 0)
#define Py_ISDIGIT(c) (std::isdigit((unsigned char)(c)) != 0)
#define Py_SAFE_DOWNCAST(v, a, b) ((b)(v))
#define Py_MAX(a, b) ((a) > (b) ? (a) : (b))
#define Py_MIN(a, b) ((a) < (b) ? (a) : (b))
#define Py_UNREACHABLE() __builtin_unreachable()
#define Py_FatalError(m) std::abort()
#define Py_LOCAL_INLINE(t) static inline t
#ifndef PYF_DEBUG
#undef assert
#define assert(x) ((void)0)
#endif

// ── asdl (pycore_asdl.h) ──────────────────────────────────────────────────
typedef PyObject* identifier;
typedef PyObject* string;
typedef PyObject* object;
typedef PyObject* constant;
#define _ASDL_SEQ_HEAD Py_ssize_t size; PegAny* elements;
typedef struct { _ASDL_SEQ_HEAD } asdl_seq;
typedef struct { _ASDL_SEQ_HEAD void* typed_elements[1]; } asdl_generic_seq;
typedef struct { _ASDL_SEQ_HEAD PyObject* typed_elements[1]; } asdl_identifier_seq;
typedef struct { _ASDL_SEQ_HEAD int typed_elements[1]; } asdl_int_seq;
asdl_generic_seq* _Py_asdl_generic_seq_new(Py_ssize_t size, PyArena* arena);
asdl_identifier_seq* _Py_asdl_identifier_seq_new(Py_ssize_t size, PyArena* arena);
asdl_int_seq* _Py_asdl_int_seq_new(Py_ssize_t size, PyArena* arena);
#define GENERATE_ASDL_SEQ_CONSTRUCTOR(NAME, TYPE) \
asdl_ ## NAME ## _seq *_Py_asdl_ ## NAME ## _seq_new(Py_ssize_t size, PyArena *arena) \
{ \
    size_t n = (size ? (sizeof(TYPE) * (size - 1)) : 0) + sizeof(asdl_ ## NAME ## _seq); \
    asdl_ ## NAME ## _seq *seq = (asdl_ ## NAME ## _seq *)_PyArena_Malloc(arena, n); \
    if (!seq) { PyErr_NoMemory(); return NULL; } \
    memset((void*)seq, 0, n); \
    seq->size = size; \
    seq->elements = (PegAny*)seq->typed_elements; \
    return seq; \
}
#define asdl_seq_GET_UNTYPED(S, I) ((S)->elements[(I)])
#define asdl_seq_GET(S, I) ((S)->typed_elements[(I)])
#define asdl_seq_LEN(S) ((S) == NULL ? 0 : (S)->size)
#define asdl_seq_SET(S, I, V) ((S)->typed_elements[(I)] = (V))
#define asdl_seq_SET_UNTYPED(S, I, V) ((S)->elements[(I)] = (V))

#include "ast.h"

// ── tokens (pycore_token.h, errcode.h) ────────────────────────────────────
#define ENDMARKER       0
#define NAME            1
#define NUMBER          2
#define STRING          3
#define NEWLINE         4
#define INDENT          5
#define DEDENT          6
#define LPAR            7
#define RPAR            8
#define LSQB            9
#define RSQB            10
#define COLON           11
#define COMMA           12
#define SEMI            13
#define PLUS            14
#define MINUS           15
#define STAR            16
#define SLASH           17
#define VBAR            18
#define AMPER           19
#define LESS            20
#define GREATER         21
#define EQUAL           22
#define DOT             23
#define PERCENT         24
#define LBRACE          25
#define RBRACE          26
#define EQEQUAL         27
#define NOTEQUAL        28
#define LESSEQUAL       29
#define GREATEREQUAL    30
#define TILDE           31
#define CIRCUMFLEX      32
#define LEFTSHIFT       33
#define RIGHTSHIFT      34
#define DOUBLESTAR      35
#define PLUSEQUAL       36
#define MINEQUAL        37
#define STAREQUAL       38
#define SLASHEQUAL      39
#define PERCENTEQUAL    40
#define AMPEREQUAL      41
#define VBAREQUAL       42
#define CIRCUMFLEXEQUAL 43
#define LEFTSHIFTEQUAL  44
#define RIGHTSHIFTEQUAL 45
#define DOUBLESTAREQUAL 46
#define DOUBLESLASH     47
#define DOUBLESLASHEQUAL 48
#define AT              49
#define ATEQUAL         50
#define RARROW          51
#define ELLIPSIS        52
#define COLONEQUAL      53
#define EXCLAMATION     54
#define OP              55
#define AWAIT           56
#define ASYNC           57
#define TYPE_IGNORE     58
#define TYPE_COMMENT    59
#define SOFT_KEYWORD    60
#define FSTRING_START   61
#define FSTRING_MIDDLE  62
#define FSTRING_END     63
#define COMMENT         64
#define NL              65
#define ERRORTOKEN      66
#define N_TOKENS        68
#define NT_OFFSET       256
#define ISSTRINGLIT(x) ((x) == STRING || (x) == FSTRING_MIDDLE)
extern const char* const _PyParser_TokenNames[];
int _PyToken_OneChar(int);
int _PyToken_TwoChars(int, int);
int _PyToken_ThreeChars(int, int, int);

#define E_OK             10
#define E_EOF            11
#define E_INTR           12
#define E_TOKEN          13
#define E_SYNTAX         14
#define E_NOMEM          15
#define E_DONE           16
#define E_ERROR          17
#define E_TABSPACE       18
#define E_OVERFLOW       19
#define E_TOODEEP        20
#define E_DEDENT         21
#define E_DECODE         22
#define E_EOFS           23
#define E_EOLS           24
#define E_LINECONT       25
#define E_BADSINGLE      27
#define E_INTERACT_STOP  28
#define E_COLUMNOVERFLOW 29

#define Py_single_input 256
#define Py_file_input 257
#define Py_eval_input 258
#define Py_func_type_input 345

// ── the tokenizer (tokenizer.h) ───────────────────────────────────────────
#define MAXINDENT 100
#define MAXLEVEL 200
#define MAXFSTRINGLEVEL 150
enum decoding_state { STATE_INIT, STATE_SEEK_CODING, STATE_NORMAL };
enum interactive_underflow_t { IUNDERFLOW_NORMAL, IUNDERFLOW_STOP };
struct token {
    int level;
    int lineno, col_offset, end_lineno, end_col_offset;
    const char *start, *end;
    PyObject* metadata;
};
enum tokenizer_mode_kind_t { TOK_REGULAR_MODE, TOK_FSTRING_MODE };
#define MAX_EXPR_NESTING 3
typedef struct _tokenizer_mode {
    enum tokenizer_mode_kind_t kind;
    int curly_bracket_depth;
    int curly_bracket_expr_start_depth;
    char f_string_quote;
    int f_string_quote_size;
    int f_string_raw;
    const char* f_string_start;
    const char* f_string_multi_line_start;
    int f_string_line_start;
    Py_ssize_t f_string_start_offset;
    Py_ssize_t f_string_multi_line_start_offset;
    Py_ssize_t last_expr_size;
    Py_ssize_t last_expr_end;
    char* last_expr_buffer;
    int f_string_debug;
} tokenizer_mode;
// (only what the string tokenizer uses: no files, readline or prompts)
struct tok_state {
    char *buf, *cur, *inp;
    int fp_interactive;
    char *interactive_src_start, *interactive_src_end;
    const char* end;
    const char* start;
    int done;
    void* fp;               // always NULL (strings only)
    int tabsize;
    int indent;
    int indstack[MAXINDENT];
    int atbol;
    int pendin;
    const char *prompt, *nextprompt;
    int lineno;
    int first_lineno;
    int starting_col_offset;
    int col_offset;
    int level;
    char parenstack[MAXLEVEL];
    int parenlinenostack[MAXLEVEL];
    int parencolstack[MAXLEVEL];
    PyObject* filename;
    int altindstack[MAXINDENT];
    enum decoding_state decoding_state;
    int decoding_erred;
    char* encoding;
    int cont_line;
    const char* line_start;
    const char* multi_line_start;
    void* readline;         // always NULL
    const char* enc;
    char* str;
    char* input;
    int type_comments;
    int async_hacks, async_def, async_def_indent, async_def_nl;
    enum interactive_underflow_t interactive_underflow;
    int report_warnings;
    tokenizer_mode tok_mode_stack[MAXFSTRINGLEVEL];
    int tok_mode_stack_index;
    int tok_extra_tokens;
    int comment_newline;
    int implicit_newline;
};
struct tok_state* _PyTokenizer_FromString(const char*, int, int);
struct tok_state* _PyTokenizer_FromUTF8(const char*, int, int);
void _PyTokenizer_Free(struct tok_state*);
void _PyToken_Free(struct token*);
void _PyToken_Init(struct token*);
int _PyTokenizer_Get(struct tok_state*, struct token*);

// ── the parser (pegen.h) ──────────────────────────────────────────────────
#define PyPARSE_DONT_IMPLY_DEDENT       0x0002
#define PyPARSE_IGNORE_COOKIE 0x0010
#define PyPARSE_BARRY_AS_BDFL 0x0020
#define PyPARSE_TYPE_COMMENTS 0x0040
#define PyPARSE_ASYNC_HACKS   0x0080
#define PyPARSE_ALLOW_INCOMPLETE_INPUT 0x0100
#define CURRENT_POS (-5)

typedef struct _memo { int type; void* node; int mark; struct _memo* next; } Memo;
// Nython: the repair engine's record of the tokens a parse tried at each
// index from lo to hi (token types; a soft keyword is 10000 + its index in
// the grammar's table)
struct PyfProbe {
    int lo = 0, hi = -1;
    std::vector<std::vector<int>> at{};
    void note(int mark, int code) {
        if (mark < lo || mark > hi) return;
        std::vector<int>& v = at[(size_t)(mark - lo)];
        for (int c : v)
            if (c == code) return;
        v.push_back(code);
    }
};
typedef struct {
    int type;
    PyObject* bytes;
    int level;
    int lineno, col_offset, end_lineno, end_col_offset;
    Memo* memo;
    PyObject* metadata;
} Token;
typedef struct { const char* str; int type; } KeywordToken;
typedef struct {
    struct { int lineno; char* comment; }* items;
    size_t size;
    size_t num_items;
} growable_comment_array;
typedef struct {
    struct tok_state* tok;
    Token** tokens;
    int mark;
    int fill, size;
    PyArena* arena;
    KeywordToken** keywords;
    const char** soft_keywords;
    int n_keyword_lists;
    int start_rule;
    int* errcode;
    int parsing_started;
    PyObject* normalize;
    int starting_lineno;
    int starting_col_offset;
    int error_indicator;
    int flags;
    int feature_version;
    growable_comment_array type_ignore_comments;
    Token* known_err_token;
    int level;
    int call_invalid_rules;
    int debug;
    // Nython: the source (for lines the tokenizer's buffers no longer hold)
    // and the error-repair hooks (NyPyFront.cpp, the repair engine)
    const std::vector<Token>* replay = nullptr;   // tokens to read instead of the tokenizer's
    int replay_pos = 0;
    int furthest = 0;                           // the furthest token index reached
    int reach_lineno = 0, reach_col = -1, reach_type = -1;   // the first pass's last token
    PyfProbe* probe = nullptr;                  // what the repair engine records
} Parser;

typedef struct { cmpop_ty cmpop; expr_ty expr; } CmpopExprPair;
typedef struct { expr_ty key; expr_ty value; } KeyValuePair;
typedef struct { expr_ty key; pattern_ty pattern; } KeyPatternPair;
typedef struct { arg_ty arg; expr_ty value; } NameDefaultPair;
typedef struct { asdl_arg_seq* plain_names; asdl_seq* names_with_defaults; } SlashWithDefault;
typedef struct { arg_ty vararg; asdl_seq* kwonlyargs; arg_ty kwarg; } StarEtc;
typedef struct { operator_ty kind; } AugOperator;
typedef struct { PegAny element; int is_keyword; } KeywordOrStarred;
typedef struct { void* result; PyObject* metadata; } ResultTokenWithMetadata;

int _PyPegen_insert_memo(Parser* p, int mark, int type, void* node);
int _PyPegen_update_memo(Parser* p, int mark, int type, void* node);
int _PyPegen_is_memoized(Parser* p, int type, void* pres);

int _PyPegen_lookahead_with_name(int, expr_ty(func)(Parser*), Parser*);
int _PyPegen_lookahead_with_int(int, Token* (func)(Parser*, int), Parser*, int);
int _PyPegen_lookahead_with_string(int, expr_ty(func)(Parser*, const char*), Parser*, const char*);
template <class R> int _PyPegen_lookahead(int positive, R (*func)(Parser*), Parser* p) {
    int mark = p->mark;
    void* res = (void*)func(p);
    p->mark = mark;
    return (res != NULL) == positive;
}

Token* _PyPegen_expect_token(Parser* p, int type);
void* _PyPegen_expect_forced_result(Parser* p, void* result, const char* expected);
Token* _PyPegen_expect_forced_token(Parser* p, int type, const char* expected);
expr_ty _PyPegen_expect_soft_keyword(Parser* p, const char* keyword);
expr_ty _PyPegen_soft_keyword_token(Parser* p);
expr_ty _PyPegen_fstring_middle_token(Parser* p);
Token* _PyPegen_get_last_nonnwhitespace_token(Parser*);
int _PyPegen_fill_token(Parser* p);
expr_ty _PyPegen_name_token(Parser* p);
expr_ty _PyPegen_number_token(Parser* p);
PegAny _PyPegen_string_token(Parser* p);
Py_ssize_t _PyPegen_byte_offset_to_character_offset(PyObject* line, Py_ssize_t col_offset);
Py_ssize_t _PyPegen_byte_offset_to_character_offset_raw(const char*, Py_ssize_t col_offset);

typedef enum { STAR_TARGETS, DEL_TARGETS, FOR_TARGETS } TARGETS_TYPE;
int _Pypegen_raise_decode_error(Parser* p);
int _Pypegen_tokenizer_error(Parser* p);
void* _PyPegen_raise_error(Parser* p, PyObject* errtype, int use_mark, const char* errmsg, ...);
void* _PyPegen_raise_error_known_location(Parser* p, PyObject* errtype, Py_ssize_t lineno, Py_ssize_t col_offset,
                                          Py_ssize_t end_lineno, Py_ssize_t end_col_offset, const char* errmsg,
                                          va_list va);
void _Pypegen_set_syntax_error(Parser* p, Token* last_token);
void _Pypegen_stack_overflow(Parser* p);

static inline PegAny RAISE_ERROR_KNOWN_LOCATION(Parser* p, PyObject* errtype, Py_ssize_t lineno, Py_ssize_t col_offset,
                                               Py_ssize_t end_lineno, Py_ssize_t end_col_offset, const char* errmsg, ...) {
    va_list va;
    va_start(va, errmsg);
    Py_ssize_t _col_offset = (col_offset == CURRENT_POS ? CURRENT_POS : col_offset + 1);
    Py_ssize_t _end_col_offset = (end_col_offset == CURRENT_POS ? CURRENT_POS : end_col_offset + 1);
    _PyPegen_raise_error_known_location(p, errtype, lineno, _col_offset, end_lineno, _end_col_offset, errmsg, va);
    va_end(va);
    return nullptr;
}
#define RAISE_SYNTAX_ERROR(msg, ...) PegAny(_PyPegen_raise_error(p, PyExc_SyntaxError, 0, msg, ##__VA_ARGS__))
#define RAISE_INDENTATION_ERROR(msg, ...) PegAny(_PyPegen_raise_error(p, PyExc_IndentationError, 0, msg, ##__VA_ARGS__))
#define RAISE_SYNTAX_ERROR_ON_NEXT_TOKEN(msg, ...) PegAny(_PyPegen_raise_error(p, PyExc_SyntaxError, 1, msg, ##__VA_ARGS__))
#define RAISE_SYNTAX_ERROR_KNOWN_RANGE(a, b, msg, ...) \
    RAISE_ERROR_KNOWN_LOCATION(p, PyExc_SyntaxError, (a)->lineno, (a)->col_offset, (b)->end_lineno, (b)->end_col_offset, msg, ##__VA_ARGS__)
#define RAISE_SYNTAX_ERROR_KNOWN_LOCATION(a, msg, ...) \
    RAISE_ERROR_KNOWN_LOCATION(p, PyExc_SyntaxError, (a)->lineno, (a)->col_offset, (a)->end_lineno, (a)->end_col_offset, msg, ##__VA_ARGS__)
#define RAISE_SYNTAX_ERROR_STARTING_FROM(a, msg, ...) \
    RAISE_ERROR_KNOWN_LOCATION(p, PyExc_SyntaxError, (a)->lineno, (a)->col_offset, CURRENT_POS, CURRENT_POS, msg, ##__VA_ARGS__)
#define RAISE_SYNTAX_ERROR_INVALID_TARGET(type, e) _RAISE_SYNTAX_ERROR_INVALID_TARGET(p, type, e)

static inline PegAny CHECK_CALL(Parser* p, void* result) {
    if (result == NULL) p->error_indicator = 1;
    return PegAny(result);
}
static inline PegAny CHECK_CALL_NULL_ALLOWED(Parser* p, void* result) {
    if (result == NULL && PyErr_Occurred()) p->error_indicator = 1;
    return PegAny(result);
}
#define CHECK(type, result) ((type) CHECK_CALL(p, (void*)(result)))
#define CHECK_NULL_ALLOWED(type, result) ((type) CHECK_CALL_NULL_ALLOWED(p, (void*)(result)))

expr_ty _PyPegen_get_invalid_target(expr_ty e, TARGETS_TYPE targets_type);
const char* _PyPegen_get_expr_name(expr_ty);
static inline void* _RAISE_SYNTAX_ERROR_INVALID_TARGET(Parser* p, TARGETS_TYPE type, void* e) {
    expr_ty invalid_target = CHECK_NULL_ALLOWED(expr_ty, _PyPegen_get_invalid_target((expr_ty)e, type));
    if (invalid_target != NULL) {
        const char* msg;
        if (type == STAR_TARGETS || type == FOR_TARGETS) msg = "cannot assign to %s";
        else msg = "cannot delete %s";
        return RAISE_SYNTAX_ERROR_KNOWN_LOCATION(invalid_target, msg, _PyPegen_get_expr_name(invalid_target));
    }
    return nullptr;
}

template <class... A> static inline PegAny _PyPegen_dummy_name(Parser*, A&&...) {
    extern PyObject* pyf_dummy_name;
    return PegAny(pyf_dummy_name);
}
void* _PyPegen_seq_last_item(asdl_seq* seq);
#define PyPegen_last_item(seq, type) ((type)_PyPegen_seq_last_item((asdl_seq*)seq))
void* _PyPegen_seq_first_item(asdl_seq* seq);
#define PyPegen_first_item(seq, type) ((type)_PyPegen_seq_first_item((asdl_seq*)seq))
#define UNUSED(expr) do { (void)(expr); } while (0)
#define EXTRA_EXPR(head, tail) head->lineno, (head)->col_offset, (tail)->end_lineno, (tail)->end_col_offset, p->arena
#define EXTRA _start_lineno, _start_col_offset, _end_lineno, _end_col_offset, p->arena
PyObject* _PyPegen_new_type_comment(Parser*, const char*);
static inline PyObject* NEW_TYPE_COMMENT(Parser* p, Token* tc) {
    if (tc == NULL) return NULL;
    PyObject* tco = _PyPegen_new_type_comment(p, PyBytes_AsString(tc->bytes));
    if (tco == NULL) p->error_indicator = 1;
    return tco;
}
static inline PegAny INVALID_VERSION_CHECK(Parser* p, int version, const char* msg, void* node) {
    if (node == NULL) { p->error_indicator = 1; return nullptr; }
    if (p->feature_version < version) {
        p->error_indicator = 1;
        return RAISE_SYNTAX_ERROR("%s only supported in Python 3.%i and greater", msg, version);
    }
    return PegAny(node);
}
#define CHECK_VERSION(type, version, msg, node) ((type) INVALID_VERSION_CHECK(p, version, msg, (void*)(node)))

arg_ty _PyPegen_add_type_comment_to_arg(Parser*, arg_ty, Token*);
PyObject* _PyPegen_new_identifier(Parser*, const char*);
asdl_seq* _PyPegen_singleton_seq(Parser*, void*);
asdl_seq* _PyPegen_seq_insert_in_front(Parser*, void*, asdl_seq*);
asdl_seq* _PyPegen_seq_append_to_end(Parser*, asdl_seq*, void*);
asdl_seq* _PyPegen_seq_flatten(Parser*, asdl_seq*);
expr_ty _PyPegen_join_names_with_dot(Parser*, expr_ty, expr_ty);
int _PyPegen_seq_count_dots(asdl_seq*);
alias_ty _PyPegen_alias_for_star(Parser*, int, int, int, int, PyArena*);
asdl_identifier_seq* _PyPegen_map_names_to_ids(Parser*, asdl_expr_seq*);
CmpopExprPair* _PyPegen_cmpop_expr_pair(Parser*, cmpop_ty, expr_ty);
asdl_int_seq* _PyPegen_get_cmpops(Parser* p, asdl_seq*);
asdl_expr_seq* _PyPegen_get_exprs(Parser*, asdl_seq*);
expr_ty _PyPegen_set_expr_context(Parser*, expr_ty, expr_context_ty);
KeyValuePair* _PyPegen_key_value_pair(Parser*, expr_ty, expr_ty);
asdl_expr_seq* _PyPegen_get_keys(Parser*, asdl_seq*);
asdl_expr_seq* _PyPegen_get_values(Parser*, asdl_seq*);
KeyPatternPair* _PyPegen_key_pattern_pair(Parser*, expr_ty, pattern_ty);
asdl_expr_seq* _PyPegen_get_pattern_keys(Parser*, asdl_seq*);
asdl_pattern_seq* _PyPegen_get_patterns(Parser*, asdl_seq*);
NameDefaultPair* _PyPegen_name_default_pair(Parser*, arg_ty, expr_ty, Token*);
SlashWithDefault* _PyPegen_slash_with_default(Parser*, asdl_arg_seq*, asdl_seq*);
StarEtc* _PyPegen_star_etc(Parser*, arg_ty, asdl_seq*, arg_ty);
arguments_ty _PyPegen_make_arguments(Parser*, asdl_arg_seq*, SlashWithDefault*, asdl_arg_seq*, asdl_seq*, StarEtc*);
arguments_ty _PyPegen_empty_arguments(Parser*);
expr_ty _PyPegen_formatted_value(Parser*, expr_ty, Token*, ResultTokenWithMetadata*, ResultTokenWithMetadata*, Token*,
                                 int, int, int, int, PyArena*);
AugOperator* _PyPegen_augoperator(Parser*, operator_ty type);
stmt_ty _PyPegen_function_def_decorators(Parser*, asdl_expr_seq*, stmt_ty);
stmt_ty _PyPegen_class_def_decorators(Parser*, asdl_expr_seq*, stmt_ty);
KeywordOrStarred* _PyPegen_keyword_or_starred(Parser*, void*, int);
asdl_expr_seq* _PyPegen_seq_extract_starred_exprs(Parser*, asdl_seq*);
asdl_keyword_seq* _PyPegen_seq_delete_starred_exprs(Parser*, asdl_seq*);
expr_ty _PyPegen_collect_call_seqs(Parser*, asdl_expr_seq*, asdl_seq*, int lineno, int col_offset, int end_lineno,
                                   int end_col_offset, PyArena* arena);
expr_ty _PyPegen_constant_from_token(Parser* p, Token* tok);
expr_ty _PyPegen_decoded_constant_from_token(Parser* p, Token* tok);
expr_ty _PyPegen_constant_from_string(Parser* p, Token* tok);
expr_ty _PyPegen_concatenate_strings(Parser* p, asdl_expr_seq*, int, int, int, int, PyArena*);
expr_ty _PyPegen_FetchRawForm(Parser* p, int, int, int, int);
expr_ty _PyPegen_ensure_imaginary(Parser* p, expr_ty);
expr_ty _PyPegen_ensure_real(Parser* p, expr_ty);
asdl_seq* _PyPegen_join_sequences(Parser*, asdl_seq*, asdl_seq*);
int _PyPegen_check_barry_as_flufl(Parser*, Token*);
int _PyPegen_check_legacy_stmt(Parser* p, expr_ty t);
ResultTokenWithMetadata* _PyPegen_check_fstring_conversion(Parser* p, Token*, expr_ty t);
ResultTokenWithMetadata* _PyPegen_setup_full_format_spec(Parser*, Token*, asdl_expr_seq*, int, int, int, int, PyArena*);
mod_ty _PyPegen_make_module(Parser*, asdl_stmt_seq*);
void* _PyPegen_arguments_parsing_error(Parser*, expr_ty);
expr_ty _PyPegen_get_last_comprehension_item(comprehension_ty comprehension);
void* _PyPegen_nonparen_genexp_in_call(Parser* p, expr_ty args, asdl_comprehension_seq* comprehensions);
asdl_stmt_seq* _PyPegen_interactive_exit(Parser*);
expr_ty _PyPegen_joined_str(Parser* p, Token* a, asdl_expr_seq* expr, Token* b);
void* _PyPegen_parse(Parser*);

// string_parser.h
PyObject* _PyPegen_parse_string(Parser*, Token*);
PyObject* _PyPegen_decode_string(Parser* p, int raw, const char* s, size_t len, Token* t);

#define D(x)
#define MAXSTACK 6000

} // namespace nypyfront
