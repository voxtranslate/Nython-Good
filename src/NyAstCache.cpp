/*=============================================================================
 * Nython - NyAstCache.cpp - the cache of parsed modules (round 92)
 * See include/NyAstCache.hpp for what is stored and when it is valid.
 *
 * Every node type's persistent fields are listed ONCE, in the F() overloads
 * below, and read by three "IO" classes with one interface:
 *   Writer  - appends the fields to a byte stream (strings through a table,
 *             shared nodes by back-reference),
 *   Reader  - reads them back into a node made by make(),
 *   Cov     - records which bytes of the node the listing accounts for
 *             (--ast-cache-coverage), so a field added to a node and not
 *             listed shows up as a gap.
 * One description of a node cannot disagree with itself between writing and
 * reading. A field is either persisted (io.i/s/n/nv/...) or declared a
 * runtime cache (io.skip): the interpreter's inline caches are rebuilt by
 * running, everything the parser or NyScope decided is persisted.
 *=============================================================================*/
#include "NyAstCache.hpp"
#include "ASTNodes.hpp"
#include "Script.hpp"
#include "NyPyFront.hpp"
#include "NyScope.hpp"
#include "NyRuntime.hpp"
#include "NyFormat.hpp"
#include "DynamicLang.hpp"

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <iostream>
#include <map>
#include <string_view>
#include <sys/stat.h>
#include <type_traits>
#include <unordered_map>
#include <vector>

using namespace nython::node;
using nython::lexer::FileName;
using nython::lexer::Location;
using nython::lexer::Token;
using nython::lexer::TokenClass;
using nython::lexer::TokenIdent;
using nython::lexer::TokenKind;
using nython::lexer::TokenType;

namespace nyast {

const char* lexer_build_id();     // Lexer.cpp
const char* parser_build_id();    // Parser.cpp
const char* scope_build_id();     // NyScope.cpp

namespace {

constexpr const char* kMagic = "NYAST1\n";
constexpr const char* kExt = ".nython-ast";

uint64_t hash64(const void* p, size_t n) {
    const unsigned char* b = static_cast<const unsigned char*>(p);
    uint64_t h = 0x9E3779B97F4A7C15ULL ^ (uint64_t)n;
    while (n >= 8) {
        uint64_t w;
        std::memcpy(&w, b, 8);
        h = (h ^ w) * 0xff51afd7ed558ccdULL;
        h ^= h >> 32;
        b += 8;
        n -= 8;
    }
    uint64_t w = 0;
    std::memcpy(&w, b, n);
    h = (h ^ w) * 0xc4ceb9fe1a85ec53ULL;
    h ^= h >> 29;
    return h;
}

struct Bad {};   // a damaged entry: read as a miss

// ── the readers/writers of one node's fields ───────────────────────────────
struct Writer {
    static constexpr bool reading = false;
    std::string out;                                   // the node stream
    std::unordered_map<std::string, uint32_t> strs;    // the string table
    std::vector<const std::string*> strv;
    std::unordered_map<const Node*, uint32_t> ids;
    bool ok = true;
    uint32_t prev_row = 1;
    const std::string* last_fn = nullptr;
    uint32_t last_fn_idx = 0;

    void u(uint64_t v) {
        while (v >= 0x80) { out.push_back((char)(v | 0x80)); v >>= 7; }
        out.push_back((char)v);
    }
    void sgn(int64_t v) { u(((uint64_t)v << 1) ^ (uint64_t)(v >> 63)); }
    uint32_t str_index(const std::string& s) {
        auto it = strs.find(s);
        if (it != strs.end()) return it->second;
        uint32_t k = (uint32_t)strv.size();
        auto ins = strs.emplace(s, k).first;
        strv.push_back(&ins->first);
        return k;
    }
    template <class T> void i(T& v) {
        if constexpr (std::is_signed_v<T>) sgn((int64_t)v);
        else u((uint64_t)v);
    }
    void s(std::string& v) { u(str_index(v)); }
    void sv(std::vector<std::string>& v) { u(v.size()); for (auto& e : v) s(e); }
    void tok(Token& t) {
        const Location& L = t._location;
        sgn((int64_t)L.row - (int64_t)prev_row);
        prev_row = L.row;
        u(L.column);
        const std::string* fp = &L.filename.str();
        if (fp != last_fn) { last_fn = fp; last_fn_idx = str_index(*fp); }
        u(last_fn_idx);
        u((uint32_t)t.ident.id());
        u((uint32_t)t.ident.kind());
        u((uint32_t)t.ident.cls());
        s(t.value);
        u(t.end_row);
        u(t.end_col);
    }
    void n(node_ptr& p) {
        if (!p) { u(0); return; }
        auto it = ids.find(p.get());
        if (it != ids.end()) { u((uint64_t)it->second + 2); return; }
        ids.emplace(p.get(), (uint32_t)ids.size());
        u(1);
        node(p.get());
    }
    template <class T> void h(std::shared_ptr<T>& p) { node_ptr q = p; n(q); }
    void nv(std::vector<node_ptr>& v) { u(v.size()); for (auto& e : v) n(e); }
    template <class T> void skip(T&) {}
    void shape(char*, size_t) {}
    void node(Node* x);
};

struct Reader {
    static constexpr bool reading = true;
    const unsigned char* p;
    const unsigned char* end;
    std::vector<std::string_view> strs;
    std::vector<node_ptr> nodes;
    uint32_t prev_row = 1;
    uint32_t last_fn_idx = 0xFFFFFFFFu;
    FileName last_fn;
    std::string stored_path, cur_path;   // the file's name when parsed, and now (a moved tree is a hit)

    uint64_t u() {
        uint64_t v = 0;
        for (int sh = 0; sh < 64; sh += 7) {
            if (p >= end) throw Bad();
            unsigned char c = *p++;
            v |= (uint64_t)(c & 0x7F) << sh;
            if (!(c & 0x80)) return v;
        }
        throw Bad();
    }
    int64_t sgn() { uint64_t v = u(); return (int64_t)(v >> 1) ^ -(int64_t)(v & 1); }
    std::string_view sview() {
        uint64_t k = u();
        if (k >= strs.size()) throw Bad();
        return strs[(size_t)k];
    }
    template <class T> void i(T& v) {
        if constexpr (std::is_signed_v<T>) v = (T)sgn();
        else v = (T)u();
    }
    void s(std::string& v) { v.assign(sview()); }
    size_t count() {
        uint64_t k = u();
        if (k > (uint64_t)(end - p)) throw Bad();   // every element takes a byte
        return (size_t)k;
    }
    void sv(std::vector<std::string>& v) {
        size_t k = count();
        v.resize(k);
        for (auto& e : v) s(e);
    }
    void tok(Token& t) {
        int64_t row = (int64_t)prev_row + sgn();
        if (row < 0 || row > 0x7FFFFFFF) throw Bad();
        prev_row = (uint32_t)row;
        uint32_t col = (uint32_t)u();
        uint32_t fi = (uint32_t)u();
        if (fi >= strs.size()) throw Bad();
        if (fi != last_fn_idx) {
            last_fn_idx = fi;
            std::string_view v = strs[fi];
            last_fn = (!stored_path.empty() && v == stored_path) ? FileName(cur_path) : FileName(std::string(v));
        }
        t._location = Location((uint32_t)row, col, last_fn);
        TokenType id = (TokenType)u();
        TokenKind kind = (TokenKind)u();
        TokenClass cls = (TokenClass)u();
        t.ident = TokenIdent(id, kind, cls);
        s(t.value);
        t.end_row = (uint32_t)u();
        t.end_col = (uint32_t)u();
    }
    void n(node_ptr& dst) {
        uint64_t m = u();
        if (m == 0) { dst = nullptr; return; }
        if (m == 1) { dst = node(); return; }
        if (m - 2 >= nodes.size()) throw Bad();
        dst = nodes[(size_t)(m - 2)];
    }
    template <class T> void h(std::shared_ptr<T>& dst) {
        node_ptr q;
        n(q);
        if (!q) { dst = nullptr; return; }
        auto r = std::dynamic_pointer_cast<T>(q);
        if (!r) throw Bad();
        dst = std::move(r);
    }
    void nv(std::vector<node_ptr>& v) {
        size_t k = count();
        v.resize(k);
        for (auto& e : v) n(e);
    }
    template <class T> void skip(T&) {}
    void shape(char*, size_t) {}
    node_ptr node();
};

// records, per node type, the bytes the listing of its fields accounts for
struct Cov {
    static constexpr bool reading = false;
    char* base = nullptr;
    size_t size = 0;
    std::vector<std::pair<size_t, size_t>> ranges;   // [begin, end)
    void note(const void* a, size_t n) {
        size_t off = (size_t)((const char*)a - base);
        if (off + n <= size) ranges.emplace_back(off, off + n);
    }
    template <class T> void i(T& v) { note(&v, sizeof v); }
    template <class T> void skip(T& v) { note(&v, sizeof v); }
    void s(std::string& v) { note(&v, sizeof v); }
    void sv(std::vector<std::string>& v) { note(&v, sizeof v); }
    void tok(Token& t) { note(&t, sizeof t); }
    void n(node_ptr& v) { note(&v, sizeof v); }
    template <class T> void h(std::shared_ptr<T>& v) { note(&v, sizeof v); }
    void nv(std::vector<node_ptr>& v) { note(&v, sizeof v); }
    void shape(char* b, size_t n) { base = b; size = n; ranges.clear(); }
    void node(Node*) {}
};

// ── the persistent fields of each node type ────────────────────────────────
// (Script is below: it is not in ASTNodes.hpp)
template <class IO> void F(IO& io, IntegerNode& x) { io.skip(x.made_value); io.skip(x.made); }

#define NO_FIELDS(T) template <class IO> void F(IO&, T&) {}
// literals and statements with nothing but a token
NO_FIELDS(BytesNode) NO_FIELDS(NoneNode) NO_FIELDS(UndefinedNode) NO_FIELDS(SuperNode)
NO_FIELDS(BreakNode) NO_FIELDS(ContinueNode) NO_FIELDS(PassNode)
#undef NO_FIELDS
template <class IO> void F(IO& io, HoleNode& x)   { io.skip(x.slot); }
template <class IO> void F(IO& io, FloatNode& x)  { io.skip(x.made_value); io.skip(x.made); }
template <class IO> void F(IO& io, StringNode& x) { io.skip(x.interned); io.skip(x.interned_by); }
template <class IO> void F(IO& io, ComplexNode& x) { io.nv(x.items); }
template <class IO> void F(IO& io, BoolNode& x)   { io.i(x.val); }
template <class IO> void F(IO& io, VariableNode& x) {
    io.s(x.name); io.i(x.global_ref); io.i(x.local_read); io.i(x.free_read); io.i(x.py_bind);
    io.skip(x.nc); io.skip(x.base_ver); io.skip(x.base_hit);
}
template <class IO> void F(IO& io, SelfNode& x)   { io.skip(x.nc_self); io.skip(x.nc_this); io.skip(x.is_this); }
template <class IO> void F(IO& io, ListNode& x)   { io.nv(x.elements); }
template <class IO> void F(IO& io, TupleNode& x)  { io.nv(x.elements); }
template <class IO> void F(IO& io, ArrayNode& x)  { io.nv(x.elements); }
template <class IO> void F(IO& io, MapEntryNode& x) { io.n(x.key); io.n(x.val); }
template <class IO> void F(IO& io, MapNode& x)    { io.nv(x.entries); }
template <class IO> void F(IO& io, UnaryNode& x)  { io.n(x.operand); io.s(x.op); }
template <class IO> void F(IO& io, BinaryNode& x) { io.n(x.left); io.n(x.right); io.s(x.op); io.skip(x.opc); }
template <class IO> void F(IO& io, AttributeNode& x) {
    io.n(x.object); io.s(x.attr);
    io.skip(x.slot_hint); io.skip(x.dd_ver); io.skip(x.dd_hit); io.skip(x.sic); io.skip(x.sic_next);
    io.skip(x.sic_skip); io.skip(x.sic_backoff); io.skip(x.store_hint); io.skip(x.lic); io.skip(x.lic_skip);
    io.skip(x.lic_backoff);
}
template <class IO> void F(IO& io, SubscriptNode& x) { io.n(x.object); io.n(x.index); io.skip(x.slot_off); }
template <class IO> void F(IO& io, AssignmentNode& x) { io.n(x.target); io.n(x.value_node); }
template <class IO> void F(IO& io, AugAssignNode& x) {
    io.n(x.target); io.n(x.value_node); io.s(x.op); io.skip(x.opc); io.skip(x.plain_op);
}
template <class IO> void F(IO& io, VarDeclNode& x) {
    io.s(x.name); io.n(x.init); io.i(x.is_const); io.i(x.is_let); io.i(x.unpack);
}
template <class IO> void F(IO& io, SliceNode& x)  { io.n(x.start); io.n(x.end_node); io.n(x.step); }
template <class IO> void F(IO& io, RangeNode& x)  { io.n(x.start); io.n(x.end_node); io.n(x.step); }
template <class IO> void F(IO& io, CallNode& x) {
    io.n(x.callee); io.nv(x.args);
    io.skip(x.plain_args); io.skip(x.mic); io.skip(x.mic_next); io.skip(x.mic_skip); io.skip(x.mic_backoff);
    io.skip(x.bm_kinds);
}
template <class IO> void F(IO& io, KeywordArgNode& x) { io.s(x.name); io.n(x.val); }
template <class IO> void F(IO& io, StatementsNode& x) { io.nv(x.stmts); }
template <class IO> void F(IO& io, BlockNode& x)  { io.nv(x.stmts); }
template <class IO> void F(IO& io, ComprehensionNode& x) {
    io.i(x.kind); io.n(x.elt); io.n(x.value);
    if constexpr (IO::reading) {
        size_t k = io.count();
        x.clauses.resize(k);
        for (auto& c : x.clauses) { io.n(c.target); io.n(c.iter); io.nv(c.conds); }
    } else if constexpr (std::is_same_v<IO, Writer>) {
        io.u(x.clauses.size());
        for (auto& c : x.clauses) { io.n(c.target); io.n(c.iter); io.nv(c.conds); }
    } else {
        io.skip(x.clauses);
    }
}
template <class IO> void F(IO& io, IfNode& x) {
    io.n(x.condition); io.n(x.then_branch); io.n(x.else_branch); io.nv(x.elseif_branches); io.i(x.is_expr);
}
template <class IO> void F(IO& io, WhileNode& x)  { io.n(x.condition); io.n(x.body); io.n(x.else_branch); }
template <class IO> void F(IO& io, ForNode& x) {
    io.n(x.var); io.n(x.iterable); io.n(x.body); io.nv(x.unpack_vars); io.n(x.else_branch); io.i(x.rebinds);
    io.skip(x.var_hint);
}
template <class IO> void F(IO& io, RepeatNode& x) { io.n(x.count); io.n(x.body); }
template <class IO> void F(IO& io, ReturnNode& x) { io.n(x.expr); }
template <class IO> void F(IO& io, YieldNode& x)  { io.n(x.expr); }
template <class IO> void F(IO& io, YieldFromNode& x) { io.n(x.expr); }
template <class IO> void F(IO& io, WalrusNode& x) { io.s(x.name); io.n(x.init); io.i(x.global_ref); }
template <class IO> void F(IO& io, CaseNode& x)   { io.n(x.value_node); io.n(x.body); }
template <class IO> void F(IO& io, DefaultNode& x) { io.n(x.body); }
template <class IO> void F(IO& io, SwitchNode& x) { io.n(x.subject); io.nv(x.cases); io.n(x.default_case); }
template <class IO> void F(IO& io, ExceptNode& x) {
    io.s(x.name); io.s(x.alias); io.n(x.body); io.sv(x.types); io.s(x.var); io.i(x.var_global);
    if constexpr (IO::reading) {
        size_t k = io.count();
        x.unbind_names.resize(k);
        for (auto& e : x.unbind_names) { io.s(e.first); io.i(e.second); }
    } else if constexpr (std::is_same_v<IO, Writer>) {
        io.u(x.unbind_names.size());
        for (auto& e : x.unbind_names) { io.s(e.first); io.i(e.second); }
    } else {
        io.skip(x.unbind_names);
    }
}
template <class IO> void F(IO& io, TryNode& x) {
    io.n(x.body); io.nv(x.except_clauses); io.n(x.else_clause); io.n(x.finally_clause);
}
template <class IO> void F(IO& io, RaiseNode& x)  { io.n(x.expr); io.n(x.cause); }
template <class IO> void F(IO& io, AssertNode& x) { io.n(x.condition); io.n(x.message); }
template <class IO> void F(IO& io, FunctionNode& x) {
    io.nv(x.type_params); io.s(x.name); io.nv(x.params); io.n(x.body); io.i(x.is_method);
    io.s(x.doc); io.i(x.has_doc); io.nv(x.defaults); io.i(x.posonly); io.n(x.annotations);
    io.s(x.qualname); io.i(x.is_async); io.i(x.is_async_gen); io.i(x.first_line); io.i(x.py_rule);
    io.sv(x.param_names);
    io.skip(x.simple_sig); io.skip(x.body_yields); io.skip(x.names_distinct);
}
template <class IO> void F(IO& io, LambdaNode& x) {
    io.nv(x.params); io.n(x.body); io.nv(x.defaults); io.s(x.qualname); io.i(x.posonly); io.n(x.sig);
    io.i(x.py_rule); io.sv(x.param_names);
    io.skip(x.simple_sig); io.skip(x.names_distinct);
}
template <class IO> void F(IO& io, ClassNode& x) {
    io.nv(x.type_params); io.s(x.name); io.nv(x.bases); io.n(x.body); io.s(x.doc); io.i(x.has_doc);
    io.s(x.bind_name); io.s(x.qualname);
    if constexpr (IO::reading) {
        size_t k = io.count();
        x.keywords.resize(k);
        for (auto& e : x.keywords) { io.s(e.first); io.n(e.second); }
    } else if constexpr (std::is_same_v<IO, Writer>) {
        io.u(x.keywords.size());
        for (auto& e : x.keywords) { io.s(e.first); io.n(e.second); }
    } else {
        io.skip(x.keywords);
    }
}
template <class IO> void F(IO& io, InterfaceNode& x) { io.s(x.name); io.n(x.body); }
template <class IO> void F(IO& io, EnumItemNode& x)  { io.s(x.name); io.n(x.value_node); }
template <class IO> void F(IO& io, EnumNode& x)   { io.s(x.name); io.nv(x.items); }
template <class IO> void F(IO& io, ImportNode& x) { io.s(x.module_name); io.s(x.alias); io.sv(x.names); io.i(x.quoted); }
template <class IO> void F(IO& io, NameSpaceNode& x) { io.s(x.name); io.n(x.body); }
template <class IO> void F(IO& io, PackageNode& x) { io.s(x.name); }
template <class IO> void F(IO& io, PrintNode& x)  { io.nv(x.args); io.n(x.sep); io.n(x.end); io.i(x.call_form); }
template <class IO> void F(IO& io, DeleteNode& x) { io.n(x.target); }
template <class IO> void F(IO& io, GlobalNode& x) { io.s(x.name); io.i(x.is_nonlocal); }
template <class IO> void F(IO& io, WithNode& x)   { io.n(x.expr); io.s(x.alias); io.n(x.body); io.i(x.alias_global); }
template <class IO> void F(IO& io, MacroCallNode& x) { io.s(x.macro_name); io.sv(x.argv); }
template <class IO> void F(IO& io, DynBinopNode& x) { io.s(x.op_symbol); io.n(x.lhs); io.n(x.rhs); }
template <class IO> void F(IO& io, OptChainNode& x) {
    io.n(x.recv); io.i(x.kind); io.s(x.name); io.n(x.index); io.n(x.call); io.h(x.recv_hole);
    io.n(x.rest); io.h(x.hole);
}
template <class IO> void F(IO& io, Script& x) {
    io.nv(x.decls);
    io.skip(x.package);
    if (!IO::reading && x.package) throw Bad();   // never made by the parser
}

// the base fields every node has (Node.hpp)
template <class IO> void base(IO& io, Node* n) {
    io.i(n->py_src); io.i(n->sp_col); io.i(n->sp_ecol); io.i(n->sp_dl); io.i(n->sp_el);
    io.tok(n->_token);
}

// Every node type that can come out of Parser::parse() outside ast mode.
// (PyAstNode is ast mode's; STATEMENT, WITH_ITEM ... have no node.)
#define NY_NODE_TYPES(X) \
    X(INTEGER, IntegerNode) X(FLOAT, FloatNode) X(STRING, StringNode) X(BYTES, BytesNode) \
    X(COMPLEX, ComplexNode) X(TRUE, BoolNode) X(FALSE, BoolNode) X(NONE, NoneNode) \
    X(UNDEFINED, UndefinedNode) X(VARIABLE, VariableNode) X(SELF, SelfNode) X(SUPER, SuperNode) \
    X(LIST, ListNode) X(TUPLE, TupleNode) X(ARRAY, ArrayNode) X(MAP_ENTRY, MapEntryNode) \
    X(MAP, MapNode) X(UNARY, UnaryNode) X(BINARY, BinaryNode) X(ATTRIBUTE, AttributeNode) \
    X(SUBSCRIPT, SubscriptNode) X(ASSIGNMENT, AssignmentNode) X(ASSIGNMENT_AUG, AugAssignNode) \
    X(VARIABLE_DECL, VarDeclNode) X(SLICE, SliceNode) X(RANGE, RangeNode) X(CALL, CallNode) \
    X(KEYWORD_ARG, KeywordArgNode) X(STATEMENTS, StatementsNode) X(BLOCK, BlockNode) \
    X(COMPREHENSION, ComprehensionNode) X(IF, IfNode) X(WHILE, WhileNode) X(FOR, ForNode) \
    X(REPEAT, RepeatNode) X(BREAK, BreakNode) X(CONTINUE, ContinueNode) X(RETURN, ReturnNode) \
    X(YIELD, YieldNode) X(YIELD_FROM, YieldFromNode) X(WALRUS, WalrusNode) X(PASS, PassNode) \
    X(CASE, CaseNode) X(DEFAULT, DefaultNode) X(SWITCH, SwitchNode) X(EXCEPT, ExceptNode) \
    X(TRY, TryNode) X(RAISE, RaiseNode) X(ASSERT, AssertNode) X(FUNCTION, FunctionNode) \
    X(LAMBDA, LambdaNode) X(CLASS, ClassNode) X(INTERFACE, InterfaceNode) \
    X(ENUM_ITEM, EnumItemNode) X(ENUM, EnumNode) X(IMPORT, ImportNode) \
    X(NAMESPACE, NameSpaceNode) X(PACKAGE, PackageNode) X(PRINT, PrintNode) X(DELETE, DeleteNode) \
    X(GLOBAL, GlobalNode) X(WITH, WithNode) X(MACRO_CALL, MacroCallNode) X(DYN_BINOP, DynBinopNode) \
    X(CHAIN_HOLE, HoleNode) X(OPT_CHAIN, OptChainNode) X(SCRIPT, Script)

// the fields of node `n` (false: a type the cache does not know)
template <class IO> bool fields(IO& io, Node* n) {
    switch (n->_type) {
#define X(NT, T) case NodeType::NT: io.shape((char*)n, sizeof(T)); F(io, *static_cast<T*>(n)); return true;
        NY_NODE_TYPES(X)
#undef X
        default: return false;
    }
}

node_ptr make(NodeType t) {
    Token z;
    switch (t) {
        case NodeType::INTEGER: return std::make_shared<IntegerNode>(z);
        case NodeType::FLOAT: return std::make_shared<FloatNode>(z);
        case NodeType::STRING: return std::make_shared<StringNode>(z);
        case NodeType::BYTES: return std::make_shared<BytesNode>(z);
        case NodeType::COMPLEX: return std::make_shared<ComplexNode>(z);
        case NodeType::TRUE: return std::make_shared<BoolNode>(z, true);
        case NodeType::FALSE: return std::make_shared<BoolNode>(z, false);
        case NodeType::NONE: return std::make_shared<NoneNode>(z);
        case NodeType::UNDEFINED: return std::make_shared<UndefinedNode>(z);
        case NodeType::VARIABLE: return std::make_shared<VariableNode>(z);
        case NodeType::SELF: return std::make_shared<SelfNode>(z);
        case NodeType::SUPER: return std::make_shared<SuperNode>(z);
        case NodeType::LIST: return std::make_shared<ListNode>(z);
        case NodeType::TUPLE: return std::make_shared<TupleNode>(z);
        case NodeType::ARRAY: return std::make_shared<ArrayNode>(z);
        case NodeType::MAP_ENTRY: return std::make_shared<MapEntryNode>(z, nullptr, nullptr);
        case NodeType::MAP: return std::make_shared<MapNode>(z);
        case NodeType::UNARY: return std::make_shared<UnaryNode>(z, nullptr);
        case NodeType::BINARY: return std::make_shared<BinaryNode>(z, nullptr, nullptr);
        case NodeType::ATTRIBUTE: return std::make_shared<AttributeNode>(z, nullptr, std::string());
        case NodeType::SUBSCRIPT: return std::make_shared<SubscriptNode>(z, nullptr, nullptr);
        case NodeType::ASSIGNMENT: return std::make_shared<AssignmentNode>(z, nullptr, nullptr);
        case NodeType::ASSIGNMENT_AUG: return std::make_shared<AugAssignNode>(z, nullptr, nullptr);
        case NodeType::VARIABLE_DECL: return std::make_shared<VarDeclNode>(z, std::string(), nullptr);
        case NodeType::SLICE: return std::make_shared<SliceNode>(z, nullptr, nullptr);
        case NodeType::RANGE: return std::make_shared<RangeNode>(z, nullptr, nullptr);
        case NodeType::CALL: return std::make_shared<CallNode>(z, nullptr);
        case NodeType::KEYWORD_ARG: return std::make_shared<KeywordArgNode>(z, std::string(), nullptr);
        case NodeType::STATEMENTS: return std::make_shared<StatementsNode>(z);
        case NodeType::BLOCK: return std::make_shared<BlockNode>(z);
        case NodeType::COMPREHENSION: return std::make_shared<ComprehensionNode>(z, 0);
        case NodeType::IF: return std::make_shared<IfNode>(z, nullptr, nullptr);
        case NodeType::WHILE: return std::make_shared<WhileNode>(z, nullptr, nullptr);
        case NodeType::FOR: return std::make_shared<ForNode>(z, nullptr, nullptr, nullptr);
        case NodeType::REPEAT: return std::make_shared<RepeatNode>(z, nullptr, nullptr);
        case NodeType::BREAK: return std::make_shared<BreakNode>(z);
        case NodeType::CONTINUE: return std::make_shared<ContinueNode>(z);
        case NodeType::RETURN: return std::make_shared<ReturnNode>(z);
        case NodeType::YIELD: return std::make_shared<YieldNode>(z);
        case NodeType::YIELD_FROM: return std::make_shared<YieldFromNode>(z, nullptr);
        case NodeType::WALRUS: return std::make_shared<WalrusNode>(z, std::string(), nullptr);
        case NodeType::PASS: return std::make_shared<PassNode>(z);
        case NodeType::CASE: return std::make_shared<CaseNode>(z, nullptr, nullptr);
        case NodeType::DEFAULT: return std::make_shared<DefaultNode>(z, nullptr);
        case NodeType::SWITCH: return std::make_shared<SwitchNode>(z, nullptr);
        case NodeType::EXCEPT: return std::make_shared<ExceptNode>(z, std::string(), std::string(), nullptr);
        case NodeType::TRY: return std::make_shared<TryNode>(z, nullptr);
        case NodeType::RAISE: return std::make_shared<RaiseNode>(z);
        case NodeType::ASSERT: return std::make_shared<AssertNode>(z, nullptr);
        case NodeType::FUNCTION: return std::make_shared<FunctionNode>(z, std::string(), nullptr);
        case NodeType::LAMBDA: return std::make_shared<LambdaNode>(z, nullptr);
        case NodeType::CLASS: return std::make_shared<ClassNode>(z, std::string(), nullptr);
        case NodeType::INTERFACE: return std::make_shared<InterfaceNode>(z, std::string(), nullptr);
        case NodeType::ENUM_ITEM: return std::make_shared<EnumItemNode>(z, std::string());
        case NodeType::ENUM: return std::make_shared<EnumNode>(z, std::string());
        case NodeType::IMPORT: return std::make_shared<ImportNode>(z, std::string());
        case NodeType::NAMESPACE: return std::make_shared<NameSpaceNode>(z, std::string(), nullptr);
        case NodeType::PACKAGE: return std::make_shared<PackageNode>(z);
        case NodeType::PRINT: return std::make_shared<PrintNode>(z);
        case NodeType::DELETE: return std::make_shared<DeleteNode>(z, nullptr);
        case NodeType::GLOBAL: return std::make_shared<GlobalNode>(z, std::string());
        case NodeType::WITH: return std::make_shared<WithNode>(z, nullptr, std::string(), nullptr);
        case NodeType::MACRO_CALL: return std::make_shared<MacroCallNode>(z, std::string(), std::vector<std::string>());
        case NodeType::DYN_BINOP: return std::make_shared<DynBinopNode>(z, std::string(), nullptr, nullptr);
        case NodeType::CHAIN_HOLE: return std::make_shared<HoleNode>(z);
        case NodeType::OPT_CHAIN: return std::make_shared<OptChainNode>(z, nullptr);
        case NodeType::SCRIPT: return std::make_shared<Script>(z);
        default: return nullptr;
    }
}

void Writer::node(Node* x) {
    out.push_back((char)(uint8_t)x->_type);
    base(*this, x);
    if (!fields(*this, x)) { ok = false; throw Bad(); }
}

node_ptr Reader::node() {
    if (p >= end) throw Bad();
    NodeType t = (NodeType)*p++;
    node_ptr nd = make(t);
    if (!nd) throw Bad();
    nodes.push_back(nd);
    Node* x = nd.get();
    base(*this, x);
    fields(*this, x);
    return nd;
}

// ── the entry ──────────────────────────────────────────────────────────────
void put64(std::string& o, uint64_t v) { o.append((const char*)&v, 8); }
bool get64(const unsigned char*& p, const unsigned char* e, uint64_t& v) {
    if (e - p < 8) return false;
    std::memcpy(&v, p, 8);
    p += 8;
    return true;
}
void putvar(std::string& o, uint64_t v) {
    while (v >= 0x80) { o.push_back((char)(v | 0x80)); v >>= 7; }
    o.push_back((char)v);
}
bool getvar(const unsigned char*& p, const unsigned char* e, uint64_t& v) {
    v = 0;
    for (int sh = 0; sh < 64; sh += 7) {
        if (p >= e) return false;
        unsigned char c = *p++;
        v |= (uint64_t)(c & 0x7F) << sh;
        if (!(c & 0x80)) return true;
    }
    return false;
}

// the build that parses: when the lexer, the parser, the scope pass and this
// file were compiled (each unit says so, from __DATE__ __TIME__). Not the
// executable's own identity: the IDE binary and the command-line one are built
// from the same objects and parse alike, so they share their entries.
uint64_t binary_stamp() {
    static uint64_t s = [] {
        std::string id = std::string(lexer_build_id()) + "|" + parser_build_id() + "|" + scope_build_id() + "|" +
                         __DATE__ + " " + __TIME__ + "|" + (sizeof(void*) == 8 ? "64" : "32");
        uint64_t k = hash64(id.data(), id.size());
        return k ? k : (uint64_t)1;
    }();
    return s;
}

bool env_enabled() {
    static bool on = [] {
        const char* e = std::getenv("NY_ASTCACHE");
        return !(e && e[0] == '0' && e[1] == 0);
    }();
    return on;
}

// NY_ASTCACHE_LOG=1: one line on stderr per decision (the tests read them)
bool log_on() {
    static bool on = [] { const char* e = std::getenv("NY_ASTCACHE_LOG"); return e && e[0] && !(e[0] == '0' && !e[1]); }();
    return on;
}
void log(const char* what, const std::string& path, const char* why = nullptr) {
    if (!log_on()) return;
    std::fprintf(stderr, "[astcache] %s %s%s%s\n", what, path.c_str(), why ? " " : "", why ? why : "");
}

// what the parser reads from the process (the entry is valid for one value)
uint64_t flags_key() {
    uint64_t k = (uint64_t)(nyrt::cli_flags().optimize & 3);
    if (nyrt::no_debug_ranges()) k |= 4;
    if (nypy::python_spelling()) k |= 8;
    return k;
}

}  // namespace

// ── public: the encoding ───────────────────────────────────────────────────
bool serialize(const node_ptr& ast, std::string& payload) {
    if (!ast || ast->_type != NodeType::SCRIPT) return false;
    Writer w;
    w.out.reserve(1 << 16);
    try {
        node_ptr root = ast;
        w.n(root);
    } catch (Bad&) {
        return false;
    }
    if (!w.ok) return false;
    std::string head;
    putvar(head, w.strv.size());
    for (const std::string* s : w.strv) {
        putvar(head, s->size());
        head += *s;
    }
    payload = std::move(head);
    payload += w.out;
    return true;
}

static node_ptr deserialize_as(const std::string& payload, const std::string& stored, const std::string& current) {
    Reader r;
    r.stored_path = stored;
    r.cur_path = current;
    r.p = (const unsigned char*)payload.data();
    r.end = r.p + payload.size();
    try {
        uint64_t ns;
        if (!getvar(r.p, r.end, ns) || ns > payload.size()) return nullptr;
        r.strs.reserve((size_t)ns);
        for (uint64_t k = 0; k < ns; k++) {
            uint64_t len;
            if (!getvar(r.p, r.end, len) || len > (uint64_t)(r.end - r.p)) return nullptr;
            r.strs.emplace_back((const char*)r.p, (size_t)len);
            r.p += len;
        }
        r.nodes.reserve(payload.size() / 12);
        node_ptr root;
        r.n(root);
        if (!root || root->_type != NodeType::SCRIPT || r.p != r.end) return nullptr;
        return root;
    } catch (...) {
        return nullptr;
    }
}

node_ptr deserialize(const std::string& payload) { return deserialize_as(payload, std::string(), std::string()); }

// ── public: one import ─────────────────────────────────────────────────────
Probe::Probe(const std::string& path) : path_(path), name_(path) {
    if (!env_enabled() || binary_stamp() == 0) { log("off", path); return; }
    if (nython::DynamicLangRegistry::instance().version() != 0) { log("off", path, "(language extensions)"); return; }   // they change the parser
    if (!nython::scope::warn_filter().empty()) { log("off", path, "(scope warnings)"); return; }                         // -W nython-scope / NY_SCOPE_WARN
    FILE* f = std::fopen(path.c_str(), "rb");
    if (!f) return;
    std::fseek(f, 0, SEEK_END);
    long n = std::ftell(f);
    std::fseek(f, 0, SEEK_SET);
    if (n < 0 || n > (32L << 20)) { std::fclose(f); return; }
    src_.resize((size_t)n);
    bool ok = n == 0 || std::fread(&src_[0], 1, (size_t)n, f) == (size_t)n;
    std::fclose(f);
    if (!ok) return;
    src_hash_ = hash64(src_.data(), src_.size());
    flags_ = flags_key();
    on_ = true;
}

Probe Probe::for_text(const std::string& name, const std::string& text, const std::string& token_name) {
    Probe p;
    p.path_ = name;
    p.name_ = token_name;
    if (!env_enabled() || binary_stamp() == 0) { log("off", name); return p; }
    if (nython::DynamicLangRegistry::instance().version() != 0) { log("off", name, "(language extensions)"); return p; }
    if (!nython::scope::warn_filter().empty()) { log("off", name, "(scope warnings)"); return p; }
    // the entry lives in the installation's own library: the first directory of
    // the standard library's search path that holds it (never NYTHONPATH's)
    std::string dir;
    for (auto& d : nyrt::stdlib_dirs()) {
        FILE* f = std::fopen((d + "stdlib.ny").c_str(), "rb");
        if (f) { std::fclose(f); dir = d; break; }
    }
    if (dir.empty()) return p;
    p.path_ = dir + name;
    p.src_ = text;
    p.src_hash_ = hash64(p.src_.data(), p.src_.size());
    p.flags_ = flags_key() & ~(uint64_t)8;   // the parse does not depend on the program's spelling of True/None
    p.on_ = true;
    return p;
}

node_ptr Probe::load() {
    if (!on_) return nullptr;
    node_ptr r = load_entry();
    log(r ? "hit" : "miss", path_);
    return r;
}

node_ptr Probe::load_entry() {
    std::string blob;
    if (!nypyfront::cache_blob_get(path_, kExt, blob)) return nullptr;
    const unsigned char* p = (const unsigned char*)blob.data();
    const unsigned char* e = p + blob.size();
    size_t ml = std::strlen(kMagic);
    if ((size_t)(e - p) < ml || std::memcmp(p, kMagic, ml) != 0) return nullptr;
    p += ml;
    uint64_t stamp, rev, flags, size, hash, is_py, payload_hash, payload_len, fnlen;
    int counters[7];
    if (!get64(p, e, stamp) || stamp != binary_stamp()) return nullptr;
    if (!getvar(p, e, rev) || (int)rev != nypyfront::cache_revision()) return nullptr;
    if (!getvar(p, e, flags) || flags != flags_) return nullptr;
    if (!getvar(p, e, size) || size != src_.size()) return nullptr;
    if (!get64(p, e, hash) || hash != src_hash_) return nullptr;
    if (!getvar(p, e, is_py)) return nullptr;
    for (int k = 0; k < 7; k++) {
        uint64_t c;
        if (!getvar(p, e, c) || c > 0x7FFFFFFF) return nullptr;
        counters[k] = (int)c;
    }
    if (!getvar(p, e, fnlen) || fnlen > (uint64_t)(e - p)) return nullptr;
    std::string stored_path((const char*)p, (size_t)fnlen);   // the tokens carry it; read back under the current name
    p += fnlen;
    if (!get64(p, e, payload_hash) || !getvar(p, e, payload_len) || payload_len != (uint64_t)(e - p)) return nullptr;
    if (hash64(p, (size_t)payload_len) != payload_hash) return nullptr;
    node_ptr ast = deserialize_as(std::string((const char*)p, (size_t)payload_len), stored_path, name_);
    if (!ast) return nullptr;
    nython::parser::bump_counters(counters);
    if (is_py) nython::scope::register_python_file(name_);
    return ast;
}

void Probe::store(const node_ptr& ast) {
    if (!on_) return;
    if (!nypyfront::cache_write_allowed()) { log("nostore", path_, "(writing is off)"); return; }
    std::string payload;
    if (!serialize(ast, payload)) return;
    std::string o = kMagic;
    put64(o, binary_stamp());
    putvar(o, (uint64_t)nypyfront::cache_revision());
    putvar(o, flags_);
    putvar(o, src_.size());
    put64(o, src_hash_);
    putvar(o, name_ == path_ && nython::scope::python_source(path_, src_) ? 1 : 0);
    int counters[7];
    nython::parser::counters(counters);
    for (int k = 0; k < 7; k++) putvar(o, (uint64_t)counters[k]);
    putvar(o, name_.size());
    o += name_;
    put64(o, hash64(payload.data(), payload.size()));
    putvar(o, payload.size());
    o += payload;
    bool wrote = nypyfront::cache_blob_put(path_, kExt, o);
    log(wrote ? "store" : "nostore", path_);
}

// ── public: coverage of the listings (developer check) ─────────────────────
void coverage_report(std::ostream& out) {
    // the gaps of a node that lists nothing: Node's own (vtable, weak_this)
    std::vector<std::pair<size_t, size_t>> node_gaps;
    int bad = 0;
    struct Item { NodeType t; const char* name; };
    static const Item items[] = {
#define X(NT, T) {NodeType::NT, #T},
        NY_NODE_TYPES(X)
#undef X
    };
    // Cov::shape resets the ranges, so the base fields are noted after it
    for (const Item& it : items) {
        node_ptr n = make(it.t);
        if (!n) { out << it.name << ": cannot make\n"; bad++; continue; }
        Cov c;
        fields(c, n.get());              // sets base/size through shape()
        {
            Cov cb;
            cb.base = c.base;
            cb.size = c.size;
            base(cb, n.get());
            c.ranges.insert(c.ranges.end(), cb.ranges.begin(), cb.ranges.end());
        }
        std::sort(c.ranges.begin(), c.ranges.end());
        std::vector<std::pair<size_t, size_t>> gaps;
        size_t at = 0;
        for (auto& g : c.ranges) {
            if (g.first > at) gaps.emplace_back(at, g.first);
            at = std::max(at, g.second);
        }
        if (at < c.size) gaps.emplace_back(at, c.size);
        if (it.t == NodeType::PASS) node_gaps = gaps;
        out << it.name << " (" << c.size << " bytes):";
        for (auto& g : gaps) {
            bool inherited = std::find(node_gaps.begin(), node_gaps.end(), g) != node_gaps.end();
            if (inherited) continue;
            out << " [" << g.first << "," << g.second << ")";
            bad++;
        }
        out << "\n";
    }
    out << (bad ? "gaps above are bytes no field accounts for (padding is expected; anything else is a field)\n"
                : "every byte accounted for\n");
}

}  // namespace nyast
