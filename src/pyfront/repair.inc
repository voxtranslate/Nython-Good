// Nython — src/pyfront/repair.inc — the least-cost repair engine (round 88,
// part O): Nython's addition to CPython's front end, included by
// NyPyFront.cpp after the driver.
//
// After Diekmann & Tratt, "Don't Panic! Better, Fewer, Syntax Errors for LR
// Parsers" (ECOOP 2020; their CPCT+), whose ancestors are Aho & Peterson's
// minimum-distance error correction (1972) and Burke & Fisher's repairs
// that let parsing go on (1987) - adapted to a PEG parser, which has no
// parse table to ask what it can shift:
//
// * The error point is where CPython's first pass stopped (its furthest
//   token, where it reports "invalid syntax").
// * A configuration is the token list with edits made at or after that
//   point, and a cursor. From it: *insert* a token the parser tried at the
//   cursor (cost 1), *delete* the token at the cursor (cost 1), or *shift*
//   over a token the parser read past (cost 0). What the parser tries, and
//   how far it gets, comes from parsing the edited list (`Parser::replay`)
//   with the tokens tried at each index recorded (`Parser::probe`) - the
//   PEG counterpart of an LR state's actions.
// * A configuration succeeds when the parser reads N = 3 tokens past its
//   last edit (or all of its input). The search is CPCT+'s breadth-first
//   search by cost; every success at the least cost is a repair - merged
//   when two make the same token list - ranked by how far the rest of the
//   input then parses (CPCT+'s ranking), then by how natural its tokens are.
// * Each parse is of a window: the innermost statement around the error
//   to a statement boundary a few tokens past it, closed by the DEDENTs it
//   opened (statements in a block parse independently of the ones before
//   them); the window is widened until it fails where the file does.
// * Tokenizer errors (an unterminated string, a bracket never closed, a
//   stray character, an unindent to no level) are repaired in the text:
//   the candidates each message allows, ranked by how far CPython then
//   reads.
// * Several errors: the first-ranked repair is applied to the text and the
//   text checked again - CPython's next error, with its own message - and
//   positions are mapped back to the original. No cascades of errors the
//   first one caused, as panic-mode recovery reports.
// (Nython's own code; the CPython-derived files beside it carry CPython's
// licence: see thirdparty/cpython/LICENSE.)

const char* pyf_keyword_text(int type);
int pyf_keyword_type(const char* text);
const char* pyf_soft_keyword(int k);

namespace {

const int kRepN = 3;           // tokens that must parse after a repair's last edit
const int kRepMaxCost = 3;     // the costliest repair looked for
const int kRepMaxProbes = 2500;
const int64_t kRepMaxTokens = 3000000;   // tokens parsed by all its probes (a huge statement)
const int kRepAdvance = 8;     // edits within this many tokens of the error point
const int kSoftBase = 10000;   // a soft keyword's code: kSoftBase + its index

const char* op_text(int t) {
    switch (t) {
    case LPAR: return "(";   case RPAR: return ")";   case LSQB: return "[";   case RSQB: return "]";
    case COLON: return ":";  case COMMA: return ",";  case SEMI: return ";";   case PLUS: return "+";
    case MINUS: return "-";  case STAR: return "*";   case SLASH: return "/";  case VBAR: return "|";
    case AMPER: return "&";  case LESS: return "<";   case GREATER: return ">"; case EQUAL: return "=";
    case DOT: return ".";    case PERCENT: return "%"; case LBRACE: return "{"; case RBRACE: return "}";
    case EQEQUAL: return "=="; case NOTEQUAL: return "!="; case LESSEQUAL: return "<=";
    case GREATEREQUAL: return ">="; case TILDE: return "~"; case CIRCUMFLEX: return "^";
    case LEFTSHIFT: return "<<"; case RIGHTSHIFT: return ">>"; case DOUBLESTAR: return "**";
    case PLUSEQUAL: return "+="; case MINEQUAL: return "-="; case STAREQUAL: return "*=";
    case SLASHEQUAL: return "/="; case PERCENTEQUAL: return "%="; case AMPEREQUAL: return "&=";
    case VBAREQUAL: return "|="; case CIRCUMFLEXEQUAL: return "^="; case LEFTSHIFTEQUAL: return "<<=";
    case RIGHTSHIFTEQUAL: return ">>="; case DOUBLESTAREQUAL: return "**="; case DOUBLESLASH: return "//";
    case DOUBLESLASHEQUAL: return "//="; case AT: return "@"; case ATEQUAL: return "@=";
    case RARROW: return "->"; case ELLIPSIS: return "..."; case COLONEQUAL: return ":=";
    }
    return nullptr;
}

// the text inserted for token code `c` ("" for one never inserted as text)
std::string ins_text(int c) {
    if (c >= kSoftBase) {
        const char* s = pyf_soft_keyword(c - kSoftBase);
        return s ? s : "";
    }
    if (const char* s = op_text(c)) return s;
    if (const char* s = pyf_keyword_text(c)) return s;
    switch (c) {
    case NAME: return "_";
    case NUMBER: return "0";
    case STRING: return "''";
    }
    return "";
}
std::string quoted(const std::string& t) {
    return t.find('\'') != std::string::npos ? "\"" + t + "\"" : "'" + t + "'";
}
std::string what_of(int c) {
    switch (c) {
    case NAME: return "a name";
    case NUMBER: return "a number";
    case STRING: return "a string";
    case INDENT: return "indentation";
    case NEWLINE: return "a line break";
    }
    return quoted(ins_text(c));
}
// CPCT+ ranks repairs of equal cost by how far parsing then goes; among
// those that go as far, the more natural first
int naturalness(char kind, int c) {
    if (kind == 'd') return c == INDENT ? 1 : 2;
    switch (c) {
    case COLON: case RPAR: case RSQB: case RBRACE: case COMMA: case NEWLINE: case INDENT: return 1;
    case LPAR: case LSQB: case LBRACE: return 2;
    case NAME: case NUMBER: case STRING: return 4;
    }
    if (c >= kSoftBase) return 4;
    if (pyf_keyword_text(c)) return 2;
    return 3;
}
// how probable a token list is: a bigram model of token kinds
// (tools/gen_pyfront_bigrams.py), so that of the repairs that go as far,
// the one making the most ordinary code ranks first ('x == "a"' before
// 'x in "a"')
#include "bigrams.inc"
const std::vector<int>& kind_table() {
    static const std::vector<int> table = [] {
        std::vector<int> v(1024, 0);   // (anything else is a NAME)
        for (int k = 0; k < kBigramKinds; k++) {
            const char* name = kBigramKind[k];
            static const std::pair<const char*, int> named[] = {
                {"NAME", NAME}, {"NUMBER", NUMBER}, {"STRING", STRING}, {"FSTRING_START", FSTRING_START},
                {"FSTRING_MIDDLE", FSTRING_MIDDLE}, {"FSTRING_END", FSTRING_END}, {"NEWLINE", NEWLINE},
                {"INDENT", INDENT}, {"DEDENT", DEDENT}, {"ENDMARKER", ENDMARKER}};
            int code = -1;
            for (auto& nm : named)
                if (std::strcmp(nm.first, name) == 0) code = nm.second;
            for (int c = 0; code < 0 && c < N_TOKENS; c++)
                if (op_text(c) && std::strcmp(op_text(c), name) == 0) code = c;
            if (code < 0) code = pyf_keyword_type(name);
            if (code >= 0 && code < (int)v.size()) v[(size_t)code] = k;
        }
        return v;
    }();
    return table;
}
int kind_of(int type) {
    const std::vector<int>& t = kind_table();
    return type >= 0 && type < (int)t.size() ? t[(size_t)type] : 0;
}
bool word_char(char ch) {
    return std::isalnum((unsigned char)ch) || ch == '_' || ch == '\'' || ch == '"' || (unsigned char)ch >= 0x80;
}
int utf8_chars(const std::string& s, size_t from, size_t to) {
    int n = 0;
    for (size_t i = from; i < to && i < s.size(); i++)
        if (((unsigned char)s[i] & 0xC0) != 0x80) n++;
    return n;
}

// one edit of a text, in bytes of that text (a repair never adds or
// removes a line)
struct TEdit {
    int line = 0, col = 0, del = 0;
    std::string ins{};
    int seq = 0;
    std::string what_del{}, what_ins{};   // what is deleted and inserted, for the user
    int code = -1;                         // the token it inserts (spaced around it later)
    std::string core{};
};
// a token's text with the spaces it needs between `before` and `after`
std::string spaced(int code, const std::string& x, char before, char after) {
    bool sp_before = before == ' ' || before == '\t' || before == '\n';
    bool sp_after = after == ' ' || after == '\t' || after == '\n' || after == '\r';
    bool word = !x.empty() && word_char(x[0]);
    std::string pre, post;
    switch (code) {
    case COMMA: case COLON: case SEMI:
        if (!sp_after && after != ')' && after != ']' && after != '}' && after != ',' && after != ':') post = " ";
        break;
    case LPAR: case LSQB: case LBRACE: case RPAR: case RSQB: case RBRACE: case DOT:
        if (word_char(before) && code == LBRACE) pre = " ";
        break;
    default:
        if (word) {
            if (!sp_before && before != '(' && before != '[' && before != '{' && before != '.') pre = " ";
            if (!sp_after && after != ')' && after != ']' && after != '}' && after != ':' && after != ',' &&
                after != '.')
                post = " ";
        } else {
            if (!sp_before && before != '(' && before != '[') pre = " ";
            if (!sp_after) post = " ";
        }
    }
    return pre + x + post;
}
// the user's view of text edits: a deletion, then an insertion, at each
// place (character columns)
std::vector<Edit> user_edits(const std::vector<TEdit>& eds, const std::vector<std::string>& lines) {
    std::vector<Edit> out;
    for (const TEdit& t : eds) {
        std::string l = t.line >= 1 && t.line <= (int)lines.size() ? lines[(size_t)t.line - 1] : std::string();
        int col = utf8_chars(l, 0, (size_t)t.col);
        if (t.del > 0) {
            Edit d;
            d.kind = 'd';
            d.line = t.line;
            d.col = col;
            d.text = t.col + t.del <= (int)l.size() ? l.substr((size_t)t.col, (size_t)t.del) : std::string();
            d.what = t.what_del;
            out.push_back(d);
        }
        if (!t.ins.empty()) {
            Edit i;
            i.kind = 'i';
            i.line = t.line;
            i.col = col;
            i.text = t.ins;
            i.what = t.what_ins;
            out.push_back(i);
        }
    }
    return out;
}
// the same in characters, as a version's position map keeps it
struct VEdit {
    int line = 0, col = 0, del = 0, ins = 0;
};
// a repair of one version: the user's edits (original positions, filled in
// by the caller) and the text edits that make it
struct RRep {
    Repair rep{};
    std::vector<TEdit> tedits{};
    std::vector<std::pair<char, int>> ops{};   // (kind, code), for its naturalness
    int64_t reach = 0;                           // how far the input then parses
    int64_t natural = 0;   // the repaired window's bigram cost
    int natural2 = 0;
    int order = 0;
};

std::vector<std::string> split_lines(const std::string& text) {
    std::vector<std::string> out;
    size_t at = 0;
    for (;;) {
        size_t nl = text.find('\n', at);
        if (nl == std::string::npos) {
            out.push_back(text.substr(at));
            break;
        }
        out.push_back(text.substr(at, nl + 1 - at));
        at = nl + 1;
    }
    return out;
}
std::string line_body(const std::string& l) {   // without its line break
    size_t n = l.size();
    if (n && l[n - 1] == '\n') n--;
    if (n && l[n - 1] == '\r') n--;
    return l.substr(0, n);
}
std::string leading_ws(const std::string& l) {
    size_t n = 0;
    while (n < l.size() && (l[n] == ' ' || l[n] == '\t' || l[n] == '\f')) n++;
    return l.substr(0, n);
}

// the text with `eds` made (positions in bytes of `text`)
std::string apply_edits(const std::string& text, std::vector<TEdit> eds, std::vector<VEdit>* vmap) {
    std::vector<std::string> lines = split_lines(text);
    std::vector<size_t> starts;
    size_t at = 0;
    for (auto& l : lines) { starts.push_back(at); at += l.size(); }
    if (vmap) {
        for (auto& e : eds) {
            if (e.line < 1 || e.line > (int)lines.size()) continue;
            const std::string& l = lines[(size_t)e.line - 1];
            VEdit v;
            v.line = e.line;
            v.col = utf8_chars(l, 0, (size_t)e.col);
            v.del = utf8_chars(l, (size_t)e.col, (size_t)(e.col + e.del));
            v.ins = utf8_chars(e.ins, 0, e.ins.size());
            vmap->push_back(v);
        }
        std::sort(vmap->begin(), vmap->end(),
                  [](const VEdit& a, const VEdit& b) { return a.line != b.line ? a.line < b.line : a.col < b.col; });
    }
    std::stable_sort(eds.begin(), eds.end(), [&](const TEdit& a, const TEdit& b) {
        size_t oa = a.line >= 1 && a.line <= (int)lines.size() ? starts[(size_t)a.line - 1] + (size_t)a.col : 0;
        size_t ob = b.line >= 1 && b.line <= (int)lines.size() ? starts[(size_t)b.line - 1] + (size_t)b.col : 0;
        return oa != ob ? oa > ob : a.seq > b.seq;
    });
    std::string out = text;
    for (auto& e : eds) {
        if (e.line < 1 || e.line > (int)lines.size()) continue;
        size_t o = starts[(size_t)e.line - 1] + (size_t)e.col;
        if (o > out.size()) o = out.size();
        out.replace(o, (size_t)e.del, e.ins);
    }
    return out;
}

// a position (1-based line, 0-based character column) of a version, in the
// version before it
void map_back_one(const std::vector<VEdit>& eds, int line, int& col) {
    int delta = 0;
    for (const VEdit& e : eds) {
        if (e.line != line) continue;
        int start = e.col + delta;
        if (col < start) break;
        if (col < start + e.ins) { col = e.col; return; }
        delta += e.ins - e.del;
    }
    col -= delta;
}

// one version of the text, tokenized as CPython's parser reads it, and the
// parses the search makes of it
struct RCtx {
    Pool pool;
    Pool* saved_pool;
    ErrState saved_err;
    std::string text;
    std::vector<std::string> lines;
    Mode mode;
    int start_rule;
    tok_state* tok = nullptr;
    std::vector<Token> toks{};   // ends with ENDMARKER (made up after a tokenizer error)
    int err = -1;                // where the first pass stopped
    bool lexerr = false;         // the tokenizer failed (the list stops there)
    bool parsed_ok = false;      // the whole list parsed (a compiler check failed, if anything)
    int64_t lexpos = 0;          // where the tokenizer's error is (line * 1000000 + character column)
    int probes = 0;
    int64_t probe_tokens = 0;
    bool over_budget() const { return probes >= kRepMaxProbes || probe_tokens >= kRepMaxTokens; }
    std::map<int, PyObject*> bytes_of{};
    PyObject* empty_bytes = nullptr;

    struct Probe {
        bool ok = false;
        int f = 0;      // the furthest token read
        int lo = 0;     // what was tried at each index from lo
        std::vector<std::vector<int>> exp{};
        const std::vector<int>* at(int i) const {
            return i >= lo && i - lo < (int)exp.size() ? &exp[(size_t)(i - lo)] : nullptr;
        }
    };

    RCtx(const std::string& t, Mode m)
        : saved_pool(t_pool), saved_err(t_err), text(t), lines(split_lines(t)), mode(m), start_rule(start_rule_of(m)) {
        t_pool = &pool;
        PyErr_Clear();
    }
    ~RCtx() {
        if (tok) _PyTokenizer_Free(tok);
        t_pool = saved_pool;
        t_err = saved_err;
    }
    RCtx(const RCtx&) = delete;
    RCtx& operator=(const RCtx&) = delete;

    Token made(int type, const Token* after) {
        Token t;
        std::memset((void*)&t, 0, sizeof t);
        t.type = type;
        if (!empty_bytes) empty_bytes = PyBytes_FromStringAndSize("", 0);
        t.bytes = empty_bytes;
        if (after) {
            t.lineno = t.end_lineno = after->end_lineno;
            t.col_offset = t.end_col_offset = after->end_col_offset;
        } else {
            t.lineno = t.end_lineno = 1;
        }
        return t;
    }
    // a list closed as the tokenizer closes a file: the logical line ended,
    // the blocks it opened dedented, ENDMARKER
    void close(std::vector<Token>& v) {
        int bal = 0;
        for (auto& t : v) bal += t.type == INDENT ? 1 : t.type == DEDENT ? -1 : 0;
        const Token* last = v.empty() ? nullptr : &v.back();
        Token l = last ? *last : made(ENDMARKER, nullptr);
        if (mode != EVAL && mode != FUNC_TYPE && last && last->type != NEWLINE && last->type != DEDENT &&
            last->type != INDENT)
            v.push_back(made(NEWLINE, &l));
        for (int i = 0; i < bal; i++) v.push_back(made(DEDENT, &l));
        v.push_back(made(ENDMARKER, &l));
    }
    bool collect() {
        tok = _PyTokenizer_FromUTF8(text.c_str(), start_rule == Py_file_input, 0);
        if (!tok) return false;
        tok->filename = pyf_str("<repair>");
        tok->report_warnings = 0;
        PyArena arena;
        Parser* p = _PyPegen_Parser_New(tok, start_rule, 0, 12, nullptr, &arena);
        if (!p) return false;
        void* res = _PyPegen_parse(p);
        if (!res && p->fill > 0) err = p->fill - 1;
        bool lex = p->fill > 0 && p->tokens[p->fill - 1]->type == ERRORTOKEN;
        if (!lex) PyErr_Clear();
        if (!lex) {
            p->error_indicator = 0;
            while (p->fill == 0 || p->tokens[p->fill - 1]->type != ENDMARKER) {
                if (_PyPegen_fill_token(p) < 0) { lex = true; break; }
            }
        }
        if (lex && PyErr_Occurred()) {
            Error te;
            take_error(&te);
            if (te.has_lineno && te.has_offset) lexpos = (int64_t)te.lineno * 1000000 + (te.offset > 0 ? te.offset - 1 : 0);
        }
        PyErr_Clear();
        for (int i = 0; i < p->fill; i++) {
            Token t = *p->tokens[i];
            t.memo = NULL;
            toks.push_back(t);
        }
        _PyPegen_Parser_Free(p);
        if (lex) {
            lexerr = true;
            while (!toks.empty() && toks.back().type == ERRORTOKEN) toks.pop_back();
            close(toks);
        }
        if (toks.empty() || toks.back().type != ENDMARKER) close(toks);
        parsed_ok = res != NULL;
        if (res || err < 0) return false;
        if (err >= (int)toks.size()) err = (int)toks.size() - 1;
        return true;
    }
    // a token's place (line, character column) as one number
    int64_t place(int line, int bcol) const {
        std::string l = line >= 1 && line <= (int)lines.size() ? lines[(size_t)line - 1] : std::string();
        if (bcol < 0) bcol = 0;
        return (int64_t)line * 1000000 + utf8_chars(l, 0, (size_t)bcol);
    }
    // where the first pass stopped
    int64_t reach() const {
        if (parsed_ok || err < 0 || err >= (int)toks.size()) return INT64_MAX;
        const Token& t = toks[(size_t)err];
        return place(t.lineno, t.col_offset);
    }
    // how far the tokenizer got (the end of the last token it made)
    int64_t tok_reach() const {
        for (size_t i = toks.size(); i-- > 0;) {
            const Token& t = toks[i];
            if (t.bytes && !t.bytes->s.empty()) return std::max(lexpos, place(t.end_lineno, t.end_col_offset));
        }
        return lexpos;
    }
    PyObject* bytes_for(int code) {
        auto it = bytes_of.find(code);
        if (it != bytes_of.end()) return it->second;
        std::string s = ins_text(code);
        PyObject* b = PyBytes_FromStringAndSize(s.data(), (Py_ssize_t)s.size());
        bytes_of[code] = b;
        return b;
    }
    Token inserted(int code, const std::vector<Token>& s, int pos) {
        Token t = made(code >= kSoftBase ? NAME : code, nullptr);
        t.bytes = code == INDENT || code == NEWLINE ? empty_bytes : bytes_for(code);
        if (pos < (int)s.size()) {
            t.lineno = t.end_lineno = s[(size_t)pos].lineno;
            t.col_offset = t.end_col_offset = s[(size_t)pos].col_offset;
        } else if (!s.empty()) {
            t.lineno = t.end_lineno = s.back().end_lineno;
            t.col_offset = t.end_col_offset = s.back().end_col_offset;
        }
        return t;
    }
    // CPython's first pass over `stream`, what it tried at indexes lo..hi
    Probe probe(const std::vector<Token>& stream, int lo, int hi) {
        probes++;
        probe_tokens += (int64_t)stream.size();
        size_t n0 = pool.objs.size(), c0 = pool.conts.size(), x0 = pool.extra.size();
        Probe r;
        {
            PyArena arena;
            Parser* p = _PyPegen_Parser_New(tok, start_rule, 0, 12, nullptr, &arena);
            if (!p) return r;
            p->replay = &stream;
            PyfProbe pr;
            if (hi >= lo) {
                pr.lo = lo;
                pr.hi = hi;
                pr.at.resize((size_t)(hi - lo + 1));
                p->probe = &pr;
            }
            void* res = _PyPegen_parse(p);
            r.ok = res != NULL && !PyErr_Occurred() && !p->error_indicator;
            r.f = p->fill - 1;
            r.lo = lo;
            r.exp = std::move(pr.at);
            _PyPegen_Parser_Free(p);
        }
        PyErr_Clear();
        while (pool.objs.size() > n0) pool.objs.pop_back();
        pool.conts.resize(c0);
        pool.extra.resize(x0);
        return r;
    }

    // ── the window ──
    std::vector<int> depth{};   // the indentation depth before each token
    bool is_start(int i) const {
        int t = toks[(size_t)i].type;
        if (t == INDENT || t == DEDENT || t == NEWLINE || t == ENDMARKER) return false;
        if (i == 0) return true;
        int pt = toks[(size_t)i - 1].type;
        return pt == NEWLINE || pt == INDENT || pt == DEDENT;
    }
    bool name_is(int i, const char* s) const {
        const Token& t = toks[(size_t)i];
        return t.type == NAME && t.bytes && t.bytes->s == s;
    }
    // 1: a clause continuing the statement before (else, elif, except,
    // finally); 2: a case of the match around it
    int continuation(int i) const {
        static const int kElse = pyf_keyword_type("else"), kElif = pyf_keyword_type("elif"),
                         kExcept = pyf_keyword_type("except"), kFinally = pyf_keyword_type("finally");
        int t = toks[(size_t)i].type;
        if (t == kElse || t == kElif || t == kExcept || t == kFinally) return 1;
        if (name_is(i, "case") && depth[(size_t)i] > 0) return 2;
        return 0;
    }
    int prev_start(int i, int max_depth) const {
        for (int j = i - 1; j >= 0; j--)
            if (is_start(j) && depth[(size_t)j] <= max_depth) return j;
        return -1;
    }
    void compute_depth() {
        depth.assign(toks.size() + 1, 0);
        for (size_t i = 0; i < toks.size(); i++)
            depth[i + 1] = depth[i] + (toks[i].type == INDENT ? 1 : toks[i].type == DEDENT ? -1 : 0);
    }
    // the window [s, b) around the error point e: the innermost statement
    // around it, to a statement boundary a few tokens past it
    void window_of(int e, int& s, int& b) {
        int n = (int)toks.size();
        s = 0;
        b = n - 1;
        if (mode != EXEC) return;
        for (int i = std::min(e, n - 1); i >= 0; i--)
            if (is_start(i)) { s = i; break; }
        while (s > 0) {
            int k = continuation(s);
            if (!k) break;
            int d = depth[(size_t)s];
            int j = prev_start(s, k == 1 ? d : d - 1);
            s = j < 0 ? 0 : j;
        }
        end_of(s, e, b);
    }
    void end_of(int s, int e, int& b) {
        static const int kExcept = pyf_keyword_type("except"), kFinally = pyf_keyword_type("finally");
        int n = (int)toks.size();
        int d0 = depth[(size_t)s];
        int need = e + kRepN + kRepAdvance + 2;
        b = n - 1;
        bool after_decorator = false;
        for (int j = s + 1; j < n - 1; j++) {
            if (depth[(size_t)j + 1] < d0) { b = j; return; }
            if (!is_start(j)) continue;
            int pt = toks[(size_t)j - 1].type, t = toks[(size_t)j].type;
            if (j >= need && (pt == NEWLINE || pt == DEDENT) && t != kExcept && t != kFinally && !after_decorator &&
                depth[(size_t)j] >= d0) {
                b = j;
                return;
            }
            after_decorator = t == AT;
        }
    }

    // ── the search ──
    struct Op { char kind; int pos; int code; };
    struct Cfg {
        std::vector<Op> ops{};
        int c = 0, last = -1, cost = 0, ins = 0, del = 0;
        std::shared_ptr<Probe> pr{};
    };
    std::vector<Token> base{};   // the window's tokens (not closed)
    int base_s = 0;              // where the window starts in toks

    std::vector<Token> build(const std::vector<Token>& from, const std::vector<Op>& ops, bool closed = true) {
        std::vector<Token> v = from;
        for (const Op& op : ops) {
            if (op.kind == 'i')
                v.insert(v.begin() + op.pos, inserted(op.code, v, op.pos));
            else
                v.erase(v.begin() + op.pos);
        }
        if (closed) close(v);
        return v;
    }
    bool insertable(int code, const std::vector<Token>& v, int c) const {
        if (code >= kSoftBase) return true;
        switch (code) {
        case NAME: case NUMBER: case STRING: return true;
        case INDENT: return c > 0 && v[(size_t)c - 1].type == NEWLINE;
        case NEWLINE:
            return c > 0 && c < (int)v.size() && v[(size_t)c - 1].type != NEWLINE && v[(size_t)c - 1].type != INDENT &&
                   v[(size_t)c - 1].type != DEDENT && v[(size_t)c].lineno > v[(size_t)c - 1].end_lineno;
        case EXCLAMATION: return false;
        }
        return op_text(code) != nullptr || pyf_keyword_text(code) != nullptr;
    }
    bool deletable(const std::vector<Token>& v, int c) const {
        if (c >= (int)v.size()) return false;
        const Token& t = v[(size_t)c];
        switch (t.type) {
        case ENDMARKER: case NEWLINE: case DEDENT: case FSTRING_START: case FSTRING_MIDDLE: case FSTRING_END:
            return false;
        case INDENT: return c + 1 < (int)v.size();
        }
        return t.lineno == t.end_lineno;
    }
    std::string signature(const Cfg& g, const std::vector<Token>& v, int e) const {
        std::string sig = std::to_string(g.c - g.ins + g.del) + "@";
        for (int i = e; i < g.c && i < (int)v.size(); i++) {
            sig += std::to_string(v[(size_t)i].type);
            sig += ':';
            if (v[(size_t)i].bytes) sig += v[(size_t)i].bytes->s;
            sig += '|';
        }
        return sig;
    }

    // every least-cost repair at the error point (empty: none within the
    // search's bounds)
    std::vector<RRep> search() {
        std::vector<RRep> out;
        compute_depth();
        int e = err, s = 0, b = (int)toks.size() - 1;
        window_of(e, s, b);
        // widen the window until it fails where the file does
        for (int tries = 0;; tries++) {
            base.assign(toks.begin() + s, toks.begin() + b);
            Probe p0 = probe(build(base, {}), -1, -2);
            if (!p0.ok && p0.f + s == e) break;
            if (s == 0 && b == (int)toks.size() - 1) {
                if (p0.ok) return out;
                break;
            }
            if (tries >= 3 || s == 0) {
                s = 0;
                b = (int)toks.size() - 1;
            } else {
                int j = prev_start(s, depth[(size_t)s]);
                s = j < 0 ? 0 : j;
                end_of(s, e, b);
            }
        }
        base_s = s;
        int e0 = e - s;
        int cmax = e0 + kRepAdvance;

        std::vector<Cfg> level;
        std::set<std::string> seen;
        {
            Cfg g;
            g.c = e0;
            g.pr = std::make_shared<Probe>(probe(build(base, {}), e0, cmax + 1));
            seen.insert(signature(g, base, e0));
            level.push_back(g);
        }
        std::vector<Cfg> wins;
        for (int cost = 0; cost <= kRepMaxCost && !level.empty(); cost++) {
            // the shifts at this cost
            for (size_t i = 0; i < level.size(); i++) {
                Cfg g = level[i];
                if (!g.pr->ok && g.pr->f > g.c && g.c < cmax) {
                    Cfg h = g;
                    h.c++;
                    std::vector<Token> v = build(base, h.ops, false);
                    if (seen.insert(signature(h, v, e0)).second) level.push_back(h);
                }
            }
            if (cost == kRepMaxCost) break;
            std::vector<Cfg> next;
            bool budget = false;
            for (const Cfg& g : level) {
                std::vector<Token> v = build(base, g.ops, false);
                auto child = [&](Cfg h) {
                    std::vector<Token> w = build(base, h.ops, false);
                    if (!seen.insert(signature(h, w, e0)).second) return;
                    std::vector<Token> cw = w;
                    close(cw);
                    h.pr = std::make_shared<Probe>(probe(cw, h.c, cmax + 1));
                    if (h.pr->ok || h.pr->f >= h.last + kRepN)
                        wins.push_back(h);
                    else
                        next.push_back(h);
                };
                if (const std::vector<int>* ex = g.pr->at(g.c)) {
                    std::vector<int> codes = *ex;
                    for (int code : codes) {
                        if (over_budget()) { budget = true; break; }
                        if (!insertable(code, v, g.c)) continue;
                        // (the token there already is what this inserts)
                        if (g.c < (int)v.size() && code < kSoftBase && v[(size_t)g.c].type == code && code != NAME &&
                            code != NUMBER && code != STRING)
                            continue;
                        Cfg h = g;
                        h.ops.push_back({'i', g.c, code});
                        h.c = g.c + 1;
                        h.last = h.c;
                        h.cost = g.cost + 1;
                        h.ins++;
                        child(h);
                    }
                }
                if (budget) break;
                if (deletable(v, g.c) && !over_budget()) {
                    Cfg h = g;
                    h.ops.push_back({'d', g.c, v[(size_t)g.c].type});
                    h.last = g.c;
                    h.cost = g.cost + 1;
                    h.del++;
                    child(h);
                }
                if (over_budget()) { budget = true; break; }
            }
            if (!wins.empty() || budget) break;
            level.swap(next);
        }
        // rank: how far the rest of the input parses after each
        int full_end = (int)toks.size() - 1;
        int b2 = full_end;
        if (mode == EXEC) end_of(base_s, e + 600, b2);
        std::vector<Token> wide(toks.begin() + base_s, toks.begin() + b2);
        int order = 0;
        std::set<std::string> texts;
        for (const Cfg& g : wins) {
            RRep r;
            if (!edits_of(g, r)) continue;
            std::string key;
            for (auto& t : r.tedits) key += std::to_string(t.line) + ":" + std::to_string(t.col) + ":" +
                                            std::to_string(t.del) + ":" + t.ins + ";";
            if (!texts.insert(key).second) continue;
            Probe pw = probe(build(wide, g.ops), -1, -2);
            r.reach = pw.ok ? INT64_MAX : (int64_t)pw.f - g.last;
            r.rep.cost = g.cost;
            std::vector<Token> v = build(base, g.ops);
            for (size_t i = 1; i < v.size(); i++) r.natural += kBigram[kind_of(v[i - 1].type)][kind_of(v[i].type)];
            // (a deletion throws a token of the program away: it costs about
            // what a token's information is - measured on one-token mutants by
            // tools/syntax_repair_eval.py, 80 ranks deletions and insertions
            // right about equally often)
            r.natural += (int64_t)80 * g.del;
            for (const Op& op : g.ops) r.natural2 += naturalness(op.kind, op.code);
            r.order = order++;
            out.push_back(std::move(r));
        }
        std::stable_sort(out.begin(), out.end(), [](const RRep& a, const RRep& b) {
            if (a.reach != b.reach) return a.reach > b.reach;
            if (a.natural != b.natural) return a.natural < b.natural;
            return a.natural2 < b.natural2;
        });
        return out;
    }

    // ── a token repair as text ──
    struct Anchor { int type, sl, sc, el, ec; bool ins; };
    std::string line_text(int line) const {
        return line >= 1 && line <= (int)lines.size() ? lines[(size_t)line - 1] : std::string();
    }
    // the indentation of the logical line that ends with the NEWLINE at index i
    std::string logical_indent(const std::vector<Anchor>& st, int i) const {
        int j = i - 1;
        while (j > 0 && st[(size_t)j - 1].type != NEWLINE && st[(size_t)j - 1].type != INDENT &&
               st[(size_t)j - 1].type != DEDENT)
            j--;
        if (j < 0) return "";
        return leading_ws(line_text(st[(size_t)j].sl));
    }
    bool edits_of(const Cfg& g, RRep& r) {
        std::vector<Anchor> st;
        for (const Token& t : base)
            st.push_back({t.type, t.lineno, t.col_offset, t.end_lineno, t.end_col_offset, false});
        int seq = 0;
        for (const Op& op : g.ops) {
            if (op.pos > (int)st.size()) return false;
            if (op.kind == 'i') {
                const Anchor* prev = op.pos > 0 ? &st[(size_t)op.pos - 1] : nullptr;
                const Anchor* next = op.pos < (int)st.size() ? &st[(size_t)op.pos] : nullptr;
                TEdit te;
                te.seq = seq++;
                te.what_ins = what_of(op.code);
                Anchor a{op.code >= kSoftBase ? NAME : op.code, 0, 0, 0, 0, true};
                if (op.code == NEWLINE) {
                    // (the line break is there: the bracket closed before it makes it one)
                    a.sl = a.el = prev->el;
                    a.sc = a.ec = prev->ec;
                    st.insert(st.begin() + op.pos, a);
                    r.ops.push_back({'i', op.code});
                    continue;
                }
                if (op.code == INDENT) {
                    te.what_ins = "indentation";
                    if (!next || op.pos < 1) return false;
                    std::string want = logical_indent(st, op.pos - 1) + "    ";
                    std::string have = leading_ws(line_text(next->sl));
                    te.line = next->sl;
                    if (want.compare(0, have.size(), have) == 0) {
                        te.col = (int)have.size();
                        te.ins = want.substr(have.size());
                    } else {
                        te.col = 0;
                        te.del = (int)have.size();
                        te.ins = want;
                    }
                    te.what_del = "indentation";
                    a.sl = a.el = next->sl;
                    a.sc = a.ec = next->sc;
                } else {
                    std::string x = ins_text(op.code);
                    if (x.empty()) return false;
                    bool at_prev = prev && prev->type != NEWLINE && prev->type != INDENT && prev->type != DEDENT;
                    if (!at_prev && !next) return false;
                    te.line = at_prev ? prev->el : next->sl;
                    te.col = at_prev ? prev->ec : next->sc;
                    if (te.col < 0) return false;
                    te.code = op.code;
                    te.core = x;
                    te.ins = x;
                    a.sl = a.el = te.line;
                    a.sc = a.ec = te.col;
                }
                r.tedits.push_back(te);
                st.insert(st.begin() + op.pos, a);
                r.ops.push_back({'i', op.code});
            } else {
                if (op.pos >= (int)st.size()) return false;
                const Anchor& t = st[(size_t)op.pos];
                if (t.ins) return false;
                TEdit te;
                te.seq = seq++;
                if (t.type == INDENT) {
                    if (op.pos + 1 >= (int)st.size() || op.pos < 1) return false;
                    const Anchor& nx = st[(size_t)op.pos + 1];
                    std::string have = leading_ws(line_text(nx.sl));
                    std::string want = logical_indent(st, op.pos - 1);
                    if (have.size() <= want.size() || have.compare(0, want.size(), want) != 0) return false;
                    te.line = nx.sl;
                    te.col = (int)want.size();
                    te.del = (int)(have.size() - want.size());
                    te.what_del = "indentation";
                } else {
                    std::string l = line_text(t.sl);
                    if (t.ec > (int)l.size() || t.sc < 0) return false;
                    te.line = t.sl;
                    te.col = t.sc;
                    te.del = t.ec - t.sc;
                    te.what_del = quoted(l.substr((size_t)t.sc, (size_t)te.del));
                    char before = t.sc > 0 ? l[(size_t)t.sc - 1] : '\n';
                    char after = t.ec < (int)l.size() ? l[(size_t)t.ec] : '\n';
                    bool eol = after == '\n' || after == '\r';
                    if (word_char(before) && word_char(after)) {
                        te.ins = " ";
                        te.what_ins = "a space";
                    } else if (before == ' ' && after == ' ') {
                        te.del++;
                    } else if (before == ' ' && eol && t.sc > 0) {
                        te.col--;
                        te.del++;
                    }
                }
                r.tedits.push_back(te);
                st.erase(st.begin() + op.pos);
                r.ops.push_back({'d', op.code});
            }
        }
        // the spaces around inserted tokens (several at one place spaced
        // between themselves)
        for (size_t i = 0; i < r.tedits.size(); i++) {
            TEdit& te = r.tedits[i];
            if (te.code < 0 || te.del) continue;
            std::string l = line_text(te.line);
            char before = te.col > 0 && te.col <= (int)l.size() ? l[(size_t)te.col - 1] : '\n';
            char after = te.col < (int)l.size() ? l[(size_t)te.col] : '\n';
            auto same = [&](size_t j) {
                const TEdit& o = r.tedits[j];
                return o.code >= 0 && !o.del && o.line == te.line && o.col == te.col;
            };
            bool joined = i > 0 && same(i - 1);
            if (joined) before = r.tedits[i - 1].ins.back();
            if (i + 1 < r.tedits.size() && same(i + 1)) after = r.tedits[i + 1].core[0];
            te.ins = spaced(te.code, te.core, before, after);
            if (joined && !te.ins.empty() && te.ins[0] == ' ' && r.tedits[i - 1].ins.back() == ' ') te.ins.erase(0, 1);
        }
        r.rep.edits = user_edits(r.tedits, lines);
        return !r.tedits.empty();
    }
};

// ── tokenizer errors: repairs in the text ──
bool starts_with(const std::string& s, const char* p) { return s.compare(0, std::strlen(p), p) == 0; }
bool lexical_message(const std::string& m) {
    static const char* pfx[] = {"unterminated string literal", "unterminated triple-quoted string literal",
                                "unterminated f-string literal", "unterminated triple-quoted f-string literal",
                                "invalid character", "invalid non-printable character", "unindent does not match",
                                "inconsistent use of tabs", "unexpected character after line continuation",
                                "unmatched '", "closing parenthesis", "invalid decimal literal",
                                "invalid hexadecimal literal", "invalid octal literal", "invalid binary literal",
                                "invalid digit", "invalid imaginary literal", "leading zeros in decimal",
                                "unexpected EOF while parsing", "f-string: "};
    for (const char* p : pfx)
        if (starts_with(m, p)) return true;
    return m.size() > 16 && m.compare(m.size() - 16, 16, "was never closed") == 0;
}
char closer_of(char c) { return c == '(' ? ')' : c == '[' ? ']' : c == '{' ? '}' : 0; }

}  // namespace

std::string Repair::describe() const {
    std::string out;
    for (size_t i = 0; i < edits.size(); i++) {
        const Edit& e = edits[i];
        if (i) out += " then ";
        if (e.kind == 'd' && i + 1 < edits.size() && edits[i + 1].kind == 'i' && edits[i + 1].line == e.line &&
            edits[i + 1].col == e.col && e.what != "indentation") {
            const Edit& n = edits[++i];
            out += "replace " + (e.what.empty() ? quoted(e.text) : e.what) + " with " +
                   (n.what.empty() ? quoted(n.text) : n.what);
        } else if (e.what == "indentation")
            out += (e.kind == 'i' ? "indent line " : "dedent line ") + std::to_string(e.line);
        else if (e.what == "a line break")
            out += "end the line";
        else
            out += std::string(e.kind == 'i' ? "insert " : "delete ") +
                   (e.what.empty() ? quoted(e.text) : e.what);
    }
    return out;
}

std::vector<Error> repair(const std::string& source, const std::string& filename, Mode mode, int max_errors) {
    std::vector<Error> out;
    std::string text = source;
    std::vector<std::string> orig_lines = split_lines(source);
    std::vector<std::vector<VEdit>> history;   // each version's edits, in the version before it
    auto back = [&](int line, int& col) {
        for (size_t k = history.size(); k-- > 0;) map_back_one(history[k], line, col);
    };
    std::set<std::string> seen_texts;
    for (int n = 0; n < max_errors; n++) {
        Error e;
        if (check(text, filename, mode, 0, &e, true)) break;
        bool parsed = !e.from_parser;   // (the parser accepted it: a compiler check failed)
        std::vector<RRep> reps;
        // the version's position of the error, characters
        int eline = (int)e.lineno, ecol = e.has_offset && e.offset > 0 ? (int)e.offset - 1 : 0;
        if (!parsed) {
            RCtx x(text, mode);
            bool have = x.collect();
            if (x.lexerr && lexical_message(e.msg)) {
                // candidates in the text, ranked by how far CPython then reads
                std::vector<std::string> ls = x.lines;
                std::string l = eline >= 1 && eline <= (int)ls.size() ? ls[(size_t)eline - 1] : std::string();
                std::string body = line_body(l);
                // the error's column in bytes
                int bcol = 0;
                for (int ch = 0; bcol < (int)body.size() && ch < ecol; ch++) {
                    bcol++;
                    while (bcol < (int)body.size() && ((unsigned char)body[(size_t)bcol] & 0xC0) == 0x80) bcol++;
                }
                struct Cand { std::vector<TEdit> eds; int cost; };
                std::vector<Cand> cands;
                auto one = [&](int line, int col, int del, const std::string& ins, const std::string& what_ins) {
                    std::string ll = line >= 1 && line <= (int)ls.size() ? ls[(size_t)line - 1] : std::string();
                    if (col < 0 || col + del > (int)ll.size()) return TEdit();
                    TEdit t;
                    t.line = line; t.col = col; t.del = del; t.ins = ins;
                    t.what_ins = what_ins.empty() && !ins.empty() ? quoted(ins) : what_ins;
                    if (del) t.what_del = quoted(ll.substr((size_t)col, (size_t)del));
                    return t;
                };
                auto add = [&](std::vector<TEdit> eds, int cost) {
                    for (auto& t : eds)
                        if (!t.line) return;
                    cands.push_back({std::move(eds), cost});
                };
                auto ins = [&](int line, int col, const std::string& s, const std::string& what) {
                    add({one(line, col, 0, s, what)}, 1);
                };
                auto del = [&](int line, int col, int nbytes) { add({one(line, col, nbytes, "", "")}, 1); };
                auto char_len = [&](int col) {
                    int k = 1;
                    while (col + k < (int)body.size() && ((unsigned char)body[(size_t)(col + k)] & 0xC0) == 0x80) k++;
                    return k;
                };
                const std::string& m = e.msg;
                if (m.size() > 16 && m.compare(m.size() - 16, 16, "was never closed") == 0) {
                    char opener = bcol < (int)body.size() ? body[(size_t)bcol] : '(';
                    std::string closer(1, closer_of(opener) ? closer_of(opener) : ')');
                    // after the last token of each line from the opener's on
                    std::map<int, int> line_end;
                    for (const Token& t : x.toks) {
                        if (t.type == NEWLINE || t.type == INDENT || t.type == DEDENT || t.type == ENDMARKER) continue;
                        if (t.end_lineno < eline || t.end_lineno > eline + 8) continue;
                        int& v = line_end[t.end_lineno];
                        v = std::max(v, t.end_col_offset);
                    }
                    for (auto& le : line_end) ins(le.first, le.second, closer, "");
                    del(eline, bcol, 1);   // (or the opener is the stray one)
                } else if (starts_with(m, "unterminated string literal") || starts_with(m, "unterminated f-string literal")) {
                    size_t q = body.find_first_of("'\"", (size_t)bcol);
                    std::string quote(1, q == std::string::npos ? '"' : body[q]);
                    int end = (int)body.size();
                    ins(eline, end, quote, "");
                    for (int k = end; k > bcol + 1 && std::strchr(")]}:,;", body[(size_t)k - 1]); k--)
                        ins(eline, k - 1, quote, "");
                } else if (starts_with(m, "unterminated triple-quoted")) {
                    size_t q = body.find_first_of("'\"", (size_t)bcol);
                    std::string quote(3, q == std::string::npos ? '"' : body[q]);
                    ins(eline, (int)body.size(), quote, "");
                    int last = (int)ls.size();
                    while (last > 1 && line_body(ls[(size_t)last - 1]).empty()) last--;
                    if (last != eline) ins(last, (int)line_body(ls[(size_t)last - 1]).size(), quote, "");
                } else if (starts_with(m, "unmatched '")) {
                    del(eline, bcol, 1);
                } else if (starts_with(m, "closing parenthesis")) {
                    size_t o = m.find("opening parenthesis '");
                    char opener = o != std::string::npos && o + 21 < m.size() ? m[o + 21] : '(';
                    std::string want(1, closer_of(opener) ? closer_of(opener) : ')');
                    ins(eline, bcol, want, "");
                    del(eline, bcol, 1);
                    add({one(eline, bcol, 1, want, "")}, 2);
                } else if (starts_with(m, "invalid character") || starts_with(m, "invalid non-printable")) {
                    int k = char_len(bcol);
                    std::string ch = bcol < (int)body.size() ? body.substr((size_t)bcol, (size_t)k) : "";
                    static const std::pair<const char*, const char*> look[] = {
                        {"\xe2\x80\x9c", "\""}, {"\xe2\x80\x9d", "\""}, {"\xe2\x80\x98", "'"}, {"\xe2\x80\x99", "'"},
                        {"\xe2\x80\x93", "-"}, {"\xe2\x80\x94", "-"}, {"\xc2\xa0", " "}, {"\xe2\x88\x92", "-"},
                        {"\xc3\x97", "*"}, {"\xef\xbc\x8c", ","}, {"\xef\xbc\x9a", ":"}, {"\xef\xbc\x88", "("},
                        {"\xef\xbc\x89", ")"}};
                    for (auto& lk : look)
                        if (ch == lk.first) add({one(eline, bcol, k, lk.second, "")}, 1);
                    // every look-alike on the line ("smart quotes" come in pairs)
                    std::vector<TEdit> all;
                    for (int b2 = bcol; b2 < (int)body.size();) {
                        int k2 = char_len(b2);
                        std::string c2 = body.substr((size_t)b2, (size_t)k2);
                        for (auto& lk : look)
                            if (c2 == lk.first) {
                                all.push_back(one(eline, b2, k2, lk.second, ""));
                                all.back().seq = (int)all.size();
                            }
                        b2 += k2;
                    }
                    if (all.size() > 1) add(all, (int)all.size());
                    del(eline, bcol, k);
                } else if (starts_with(m, "unindent does not match") || starts_with(m, "inconsistent use of tabs")) {
                    std::string have = leading_ws(body);
                    std::vector<std::string> levels;
                    for (int ln = eline - 1; ln >= 1 && levels.size() < 6; ln--) {
                        std::string pb = line_body(ls[(size_t)ln - 1]);
                        size_t nb = pb.find_first_not_of(" \t\f");
                        if (nb == std::string::npos || pb[nb] == '#') continue;
                        std::string w = pb.substr(0, nb);
                        if (w != have && std::find(levels.begin(), levels.end(), w) == levels.end()) levels.push_back(w);
                        if (w.empty()) break;
                    }
                    for (const std::string& w : levels) {
                        TEdit t;
                        if (w.size() > have.size() && w.compare(0, have.size(), have) == 0)
                            t = one(eline, (int)have.size(), 0, w.substr(have.size()), "indentation");
                        else if (w.size() < have.size() && have.compare(0, w.size(), w) == 0)
                            t = one(eline, (int)w.size(), (int)(have.size() - w.size()), "", "");
                        else
                            t = one(eline, 0, (int)have.size(), w, "indentation");
                        if (t.del) t.what_del = "indentation";
                        add({t}, 1);
                    }
                } else {
                    // (a literal glued to a name, a stray backslash, an f-string's brace ...)
                    if (starts_with(m, "f-string: expecting '}'")) ins(eline, bcol, "}", "");
                    if (starts_with(m, "f-string: single '}'")) ins(eline, bcol, "}", "");
                    if (bcol < (int)body.size()) del(eline, bcol, char_len(bcol));
                    if (bcol > 0 && bcol - 1 < (int)body.size()) del(eline, bcol - 1, 1);
                    ins(eline, bcol, " ", "a space");
                }
                // rank them: a candidate must get the tokenizer past where it
                // stopped, and the parser as far as before (further, when the
                // parser's own stop was this error's doing); ranked by how far
                // the parser then reads
                struct Scored { size_t i; int64_t score; };
                std::vector<Scored> ok;
                int64_t at_msg = (int64_t)e.lineno * 1000000 + ecol;
                int64_t r0 = x.reach();
                int64_t tok0 = x.tok_reach();
                for (size_t i = 0; i < cands.size(); i++) {
                    std::vector<VEdit> vm;
                    std::string t2 = apply_edits(text, cands[i].eds, &vm);
                    if (t2 == text) continue;
                    RCtx y(t2, mode);
                    y.collect();
                    auto back1 = [&](int64_t p) {
                        if (p == INT64_MAX) return p;
                        int l2 = (int)(p / 1000000), c2 = (int)(p % 1000000);
                        map_back_one(vm, l2, c2);
                        return (int64_t)l2 * 1000000 + c2;
                    };
                    int64_t score = y.parsed_ok && !y.lexerr ? INT64_MAX : back1(y.reach());
                    if (y.lexerr && back1(y.tok_reach()) <= tok0) continue;
                    if (r0 < at_msg ? score < r0 : score <= r0) continue;
                    ok.push_back({i, score});
                }
                std::stable_sort(ok.begin(), ok.end(), [&](const Scored& a, const Scored& b) {
                    if (a.score != b.score) return a.score > b.score;
                    return cands[a.i].cost < cands[b.i].cost;
                });
                for (const Scored& sc : ok) {
                    RRep r;
                    r.tedits = cands[sc.i].eds;
                    r.rep.edits = user_edits(r.tedits, ls);
                    r.rep.cost = cands[sc.i].cost;
                    reps.push_back(std::move(r));
                }
            } else if (have) {
                reps = x.search();
            }
        }
        // CPython's own diagnosis first, when it names the token: of repairs
        // equally cheap, the ones inserting what its message says ("expected
        // ':'", "Perhaps you forgot a comma?") - its invalid_* rules know
        // what the token kinds cannot tell
        {
            std::string want;
            size_t q = e.msg.find("expected '");
            if (q != std::string::npos) {
                size_t q2 = e.msg.find('\'', q + 10);
                if (q2 != std::string::npos) want = e.msg.substr(q + 10, q2 - q - 10);
            }
            if (e.msg.find("forgot a comma") != std::string::npos) want = ",";
            if (!want.empty() && !reps.empty()) {
                int least = reps[0].rep.cost;
                for (const RRep& r : reps) least = std::min(least, r.rep.cost);
                auto says = [&](const RRep& r) {
                    if (r.rep.cost != least) return false;
                    for (const Edit& u : r.rep.edits) {
                        std::string t = u.text;
                        while (!t.empty() && t.front() == ' ') t.erase(0, 1);
                        while (!t.empty() && t.back() == ' ') t.pop_back();
                        if (u.kind == 'i' && t == want) return true;
                    }
                    return false;
                };
                std::stable_partition(reps.begin(), reps.end(), says);
            }
        }
        // the error and its repairs, at the original's positions
        Error shown = e;
        if (!history.empty()) {
            if (shown.has_lineno) {
                int col = shown.has_offset && shown.offset > 0 ? (int)shown.offset - 1 : 0;
                back((int)shown.lineno, col);
                if (shown.has_offset && shown.offset > 0) shown.offset = col + 1;
                if (shown.has_text && shown.lineno >= 1 && shown.lineno <= (int64_t)orig_lines.size()) {
                    bool nl = !shown.text.empty() && shown.text.back() == '\n';
                    size_t first = shown.text.find('\n');
                    if (first == std::string::npos || first + 1 == shown.text.size())
                        shown.text = line_body(orig_lines[(size_t)shown.lineno - 1]) + (nl ? "\n" : "");
                }
            }
            if (shown.has_end_lineno && shown.has_end_offset && shown.end_offset > 0) {
                int col = (int)shown.end_offset - 1;
                back((int)shown.end_lineno, col);
                shown.end_offset = col + 1;
            }
        }
        for (RRep& r : reps) {
            for (Edit& u : r.rep.edits) back(u.line, u.col);
            shown.repairs.push_back(r.rep);
        }
        out.push_back(shown);
        if (reps.empty()) break;
        std::vector<VEdit> vm;
        std::string next = apply_edits(text, reps[0].tedits, &vm);
        if (next == text || !seen_texts.insert(next).second) break;
        history.push_back(vm);
        text = next;
    }
    return out;
}
