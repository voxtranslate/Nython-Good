// src/pyfront/checks.inc - what CPython 3.12's compiler rejects once the
// parser accepted a program (round 88, part O). Included by
// src/NyPyFront.cpp inside namespace nypyfront, after the ports of
// Python/future.c and Python/symtable.c.
//
// compile_check() runs CPython's passes in CPython's order - the future
// statements, the symbol table (symtable.inc, ported whole: it raises
// duplicate arguments, the global/nonlocal conflicts, misplaced walruses,
// yield in comprehensions, import *, ...), then the code generator, of which
// this file keeps only what raises: CompCheck walks the tree in
// Python/compile.c's order with compile.c's scopes (from the symbol table)
// and frame-block stack, and raises its SyntaxErrors with its locations
// (byte offsets + 1; the text read from the file the filename names, None
// otherwise) - 'return'/'yield'/'await' outside function, 'break'/'continue'
// outside loop, async constructs outside async functions, __debug__,
// repeated keywords, starred targets, default 'except:' not last, late
// __future__ imports, too many nested blocks, and the match statement's
// pattern checks.
// Derived from CPython 3.12.3's Python/compile.c: see thirdparty/cpython/LICENSE (PSF License Agreement).

namespace {

enum ScopeType { SC_MODULE, SC_CLASS, SC_FUNCTION, SC_ASYNC_FUNCTION, SC_LAMBDA, SC_COMPREHENSION, SC_TYPEPARAMS };
enum FBlock { FB_WHILE_LOOP, FB_FOR_LOOP, FB_TRY_EXCEPT, FB_FINALLY_TRY, FB_FINALLY_END, FB_WITH, FB_ASYNC_WITH,
              FB_HANDLER_CLEANUP, FB_POP_VALUE, FB_EXCEPTION_HANDLER, FB_EXCEPTION_GROUP_HANDLER,
              FB_ASYNC_COMPREHENSION_GENERATOR };
#define CO_MAXBLOCKS 20

struct Loc { int lineno, col_offset, end_lineno, end_col_offset; };
template <class T> static Loc LOCOF(T n) { return Loc{n->lineno, n->col_offset, n->end_lineno, n->end_col_offset}; }

struct FBlockInfo { FBlock type; asdl_stmt_seq* datum; };
struct Unit {
    ScopeType scope;
    PySTEntryObject* ste;
    std::vector<FBlockInfo> fblocks;
};

struct CompCheck {
    struct symtable* st;
    PyObject* filename;
    PyFutureFeatures future;
    int cf_flags;
    std::vector<Unit> units;
    bool failed = false;

    Unit& u() { return units.back(); }
    bool top_level_await() { return (cf_flags & CF_ALLOW_TOP_LEVEL_AWAIT) && u().ste->ste_type == ModuleBlock; }

    bool error(Loc loc, const char* fmt, ...) {
        va_list va;
        va_start(va, fmt);
        PyObject* msg = PyUnicode_FromFormatV(fmt, va);
        va_end(va);
        PyObject* text = pyf_program_text(filename, loc.lineno);
        PyObject* info = pyf_new(OB_TUPLE);
        info->items = {filename, PyLong_FromLong(loc.lineno), PyLong_FromLong(loc.col_offset + 1), text ? text : Py_None,
                       PyLong_FromLong(loc.end_lineno), PyLong_FromLong(loc.end_col_offset + 1)};
        PyObject* v = pyf_new(OB_TUPLE);
        v->items = {msg, info};
        PyErr_SetObject(PyExc_SyntaxError, v);
        failed = true;
        return false;
    }
    bool enter(ScopeType t, void* key) {
        PySTEntryObject* ste = PySymtable_Lookup(st, key);
        if (!ste) { PyErr_Clear(); ste = units.empty() ? st->st_top : u().ste; }
        units.push_back(Unit{t, ste, {}});
        return true;
    }
    void exit_scope() { units.pop_back(); }

    bool push_fblock(Loc loc, FBlock t, asdl_stmt_seq* datum = nullptr) {
        if (u().fblocks.size() >= CO_MAXBLOCKS) return error(loc, "too many statically nested blocks");
        u().fblocks.push_back(FBlockInfo{t, datum});
        return true;
    }
    void pop_fblock() { u().fblocks.pop_back(); }

    bool forbidden_name(Loc loc, PyObject* name, expr_context_ty ctx) {
        if (ctx == Store && name->s == "__debug__") { error(loc, "cannot assign to __debug__"); return true; }
        if (ctx == Del && name->s == "__debug__") { error(loc, "cannot delete __debug__"); return true; }
        return false;
    }
    bool check_debug_arg(arg_ty a) { return !a || !forbidden_name(LOCOF(a), a->arg, Store); }
    bool check_debug_args(arguments_ty a) {
        for (auto* seq : {a->posonlyargs, a->args})
            for (Py_ssize_t i = 0; i < asdl_seq_LEN(seq); i++)
                if (!check_debug_arg(asdl_seq_GET(seq, i))) return false;
        if (!check_debug_arg(a->vararg)) return false;
        for (Py_ssize_t i = 0; i < asdl_seq_LEN(a->kwonlyargs); i++)
            if (!check_debug_arg(asdl_seq_GET(a->kwonlyargs, i))) return false;
        return check_debug_arg(a->kwarg);
    }

    // compiler_unwind_fblock_stack: the blocks a return/break/continue leaves
    // (a finally body is compiled again there, its block taken off first)
    bool unwind(Loc loc, bool preserve_tos, bool want_loop, bool& found_loop) {
        auto& fb = u().fblocks;
        if (fb.empty()) return true;
        FBlockInfo top = fb.back();
        if (top.type == FB_EXCEPTION_GROUP_HANDLER)
            return error(loc, "'break', 'continue' and 'return' cannot appear in an except* block");
        if (want_loop && (top.type == FB_WHILE_LOOP || top.type == FB_FOR_LOOP)) { found_loop = true; return true; }
        fb.pop_back();
        bool ok = true;
        if (top.type == FB_FINALLY_TRY) {
            if (preserve_tos) ok = push_fblock(loc, FB_POP_VALUE);
            if (ok) ok = visit_stmts(top.datum);
            if (ok && preserve_tos) pop_fblock();
        }
        if (ok) ok = unwind(loc, preserve_tos, want_loop, found_loop);
        fb.push_back(top);
        return ok;
    }

    bool visit_stmts(asdl_stmt_seq* seq) {
        for (Py_ssize_t i = 0; i < asdl_seq_LEN(seq); i++)
            if (!visit_stmt(asdl_seq_GET(seq, i))) return false;
        return true;
    }
    bool visit_exprs(asdl_expr_seq* seq) {
        for (Py_ssize_t i = 0; i < asdl_seq_LEN(seq); i++) {
            expr_ty e = asdl_seq_GET(seq, i);
            if (e && !visit_expr(e)) return false;
        }
        return true;
    }
    bool nameop(Loc loc, PyObject* name, expr_context_ty ctx) { return !forbidden_name(loc, name, ctx); }

    bool function(stmt_ty s, bool is_async) {
        arguments_ty args = is_async ? s->v.AsyncFunctionDef.args : s->v.FunctionDef.args;
        expr_ty returns = is_async ? s->v.AsyncFunctionDef.returns : s->v.FunctionDef.returns;
        asdl_expr_seq* decos = is_async ? s->v.AsyncFunctionDef.decorator_list : s->v.FunctionDef.decorator_list;
        asdl_type_param_seq* tps = is_async ? s->v.AsyncFunctionDef.type_params : s->v.FunctionDef.type_params;
        asdl_stmt_seq* body = is_async ? s->v.AsyncFunctionDef.body : s->v.FunctionDef.body;
        if (!check_debug_args(args)) return false;
        if (!visit_exprs(decos)) return false;
        if (!visit_exprs(args->kw_defaults) || !visit_exprs(args->defaults)) return false;
        bool generic = asdl_seq_LEN(tps) > 0;
        if (generic) {
            enter(SC_TYPEPARAMS, (void*)tps);
            if (!type_params(tps)) return false;
        }
        if (!annotations(args, returns)) return false;
        enter(is_async ? SC_ASYNC_FUNCTION : SC_FUNCTION, (void*)s);
        Py_ssize_t first = _PyAST_GetDocString(body) ? 1 : 0;
        for (Py_ssize_t i = first; i < asdl_seq_LEN(body); i++)
            if (!visit_stmt(asdl_seq_GET(body, i))) return false;
        exit_scope();
        if (generic) exit_scope();
        return nameop(LOCOF(s), is_async ? s->v.AsyncFunctionDef.name : s->v.FunctionDef.name, Store);
    }
    bool type_params(asdl_type_param_seq* tps) {
        for (Py_ssize_t i = 0; i < asdl_seq_LEN(tps); i++) {
            type_param_ty tp = asdl_seq_GET(tps, i);
            if (tp->kind == TypeVar_kind && tp->v.TypeVar.bound) {
                enter(SC_TYPEPARAMS, (void*)tp);
                bool ok = visit_expr(tp->v.TypeVar.bound);
                exit_scope();
                if (!ok) return false;
            }
        }
        return true;
    }
    bool annotations(arguments_ty args, expr_ty returns) {
        if (future.ff_features & CO_FUTURE_ANNOTATIONS) return true;   // (strings: nothing compiled)
        for (auto* seq : {args->args, args->posonlyargs, args->kwonlyargs})
            for (Py_ssize_t i = 0; i < asdl_seq_LEN(seq); i++) {
                arg_ty a = asdl_seq_GET(seq, i);
                if (a->annotation && !visit_annotation(a->annotation)) return false;
            }
        for (arg_ty a : {args->vararg, args->kwarg})
            if (a && a->annotation && !visit_annotation(a->annotation)) return false;
        return !returns || visit_annotation(returns);
    }
    bool visit_annotation(expr_ty e) {
        // `*Ts` annotates a vararg: its value is unpacked (compiler_visit_argannotation)
        if (e->kind == Starred_kind) return visit_expr(e->v.Starred.value);
        return visit_expr(e);
    }
    bool klass(stmt_ty s) {
        if (!visit_exprs(s->v.ClassDef.decorator_list)) return false;
        asdl_type_param_seq* tps = s->v.ClassDef.type_params;
        bool generic = asdl_seq_LEN(tps) > 0;
        if (generic) {
            enter(SC_TYPEPARAMS, (void*)tps);
            if (!type_params(tps)) return false;
        }
        enter(SC_CLASS, (void*)s);
        bool ok = visit_stmts(s->v.ClassDef.body);
        exit_scope();
        if (!ok) return false;
        // (compiler_call_helper: the bases and keywords as a call's)
        if (!validate_keywords(s->v.ClassDef.keywords)) return false;
        if (!call_args(s->v.ClassDef.bases, s->v.ClassDef.keywords)) return false;
        if (generic) exit_scope();
        return nameop(LOCOF(s), s->v.ClassDef.name, Store);
    }
    bool validate_keywords(asdl_keyword_seq* kws) {
        Py_ssize_t n = asdl_seq_LEN(kws);
        for (Py_ssize_t i = 0; i < n; i++) {
            keyword_ty key = asdl_seq_GET(kws, i);
            if (key->arg == NULL) continue;
            if (forbidden_name(LOCOF(key), key->arg, Store)) return false;
            for (Py_ssize_t j = i + 1; j < n; j++) {
                keyword_ty other = asdl_seq_GET(kws, j);
                if (other->arg && other->arg->s == key->arg->s)
                    return error(LOCOF(other), "keyword argument repeated: %U", key->arg);
            }
        }
        return true;
    }
    bool unpack_helper(Loc loc, asdl_expr_seq* elts) {
        Py_ssize_t n = asdl_seq_LEN(elts);
        bool seen_star = false;
        for (Py_ssize_t i = 0; i < n; i++) {
            expr_ty elt = asdl_seq_GET(elts, i);
            if (elt->kind == Starred_kind && !seen_star) {
                if (i >= (1 << 8) || n - i - 1 >= (INT_MAX >> 8))
                    return error(loc, "too many expressions in star-unpacking assignment");
                seen_star = true;
            } else if (elt->kind == Starred_kind) {
                return error(loc, "multiple starred expressions in assignment");
            }
        }
        return true;
    }
    bool sequence(expr_ty e, asdl_expr_seq* elts, expr_context_ty ctx) {
        if (ctx == Store) {
            if (!unpack_helper(LOCOF(e), elts)) return false;
            for (Py_ssize_t i = 0; i < asdl_seq_LEN(elts); i++) {
                expr_ty elt = asdl_seq_GET(elts, i);
                if (!visit_expr(elt->kind != Starred_kind ? elt : elt->v.Starred.value)) return false;
            }
            return true;
        }
        // Load (starunpack_helper) / Del: a starred item's value
        for (Py_ssize_t i = 0; i < asdl_seq_LEN(elts); i++) {
            expr_ty elt = asdl_seq_GET(elts, i);
            if (!visit_expr(elt->kind == Starred_kind && ctx == Load ? elt->v.Starred.value : elt)) return false;
        }
        return true;
    }
    bool call_args(asdl_expr_seq* args, asdl_keyword_seq* kws) {
        for (Py_ssize_t i = 0; i < asdl_seq_LEN(args); i++) {
            expr_ty a = asdl_seq_GET(args, i);
            if (!visit_expr(a->kind == Starred_kind ? a->v.Starred.value : a)) return false;
        }
        for (Py_ssize_t i = 0; i < asdl_seq_LEN(kws); i++)
            if (!visit_expr(asdl_seq_GET(kws, i)->value)) return false;
        return true;
    }
    bool comprehension(expr_ty e, int type, asdl_comprehension_seq* gens, expr_ty elt, expr_ty val) {
        PySTEntryObject* entry = PySymtable_Lookup(st, (void*)e);
        if (!entry) { PyErr_Clear(); return true; }
        bool inlined = entry->ste_comp_inlined;
        bool async_gen = entry->ste_coroutine;
        ScopeType scope_type = u().scope;
        bool tla = top_level_await();
        comprehension_ty outer = asdl_seq_GET(gens, 0);
        if (!visit_expr(outer->iter)) return false;   // (the outermost iterable: the enclosing scope's)
        if (!inlined) enter(SC_COMPREHENSION, (void*)e);
        if (async_gen && type != 0 && scope_type != SC_ASYNC_FUNCTION && scope_type != SC_COMPREHENSION && !tla)
            return error(LOCOF(e), "asynchronous comprehension outside of an asynchronous function");
        for (Py_ssize_t g = 0; g < asdl_seq_LEN(gens); g++) {
            comprehension_ty gen = asdl_seq_GET(gens, g);
            if (g > 0 && !visit_expr(gen->iter)) return false;
            if (gen->is_async && !push_fblock(LOCOF(e), FB_ASYNC_COMPREHENSION_GENERATOR)) return false;
            if (!visit_expr(gen->target)) return false;
            if (!visit_exprs(gen->ifs)) return false;
        }
        if (elt && !visit_expr(elt)) return false;
        if (val && !visit_expr(val)) return false;
        for (Py_ssize_t g = 0; g < asdl_seq_LEN(gens); g++)
            if (asdl_seq_GET(gens, g)->is_async) pop_fblock();
        if (!inlined) exit_scope();
        return true;
    }
    bool with(stmt_ty s, bool is_async) {
        Loc loc = LOCOF(s);
        if (is_async) {
            if (top_level_await()) {}
            else if (u().scope != SC_ASYNC_FUNCTION) return error(loc, "'async with' outside async function");
        }
        asdl_withitem_seq* items = is_async ? s->v.AsyncWith.items : s->v.With.items;
        asdl_stmt_seq* body = is_async ? s->v.AsyncWith.body : s->v.With.body;
        Py_ssize_t n = asdl_seq_LEN(items);
        for (Py_ssize_t i = 0; i < n; i++) {
            withitem_ty it = asdl_seq_GET(items, i);
            if (!visit_expr(it->context_expr)) return false;
            if (!push_fblock(loc, is_async ? FB_ASYNC_WITH : FB_WITH)) return false;
            if (it->optional_vars && !visit_expr(it->optional_vars)) return false;
        }
        bool ok = visit_stmts(body);
        for (Py_ssize_t i = 0; i < n; i++) pop_fblock();
        return ok;
    }
    bool try_except(stmt_ty s, bool star, asdl_stmt_seq* body, asdl_excepthandler_seq* handlers, asdl_stmt_seq* orelse) {
        Loc loc = LOCOF(s);
        if (!push_fblock(loc, FB_TRY_EXCEPT)) return false;
        bool ok = visit_stmts(body);
        pop_fblock();
        if (!ok) return false;
        if (!visit_stmts(orelse)) return false;
        Py_ssize_t n = asdl_seq_LEN(handlers);
        if (!push_fblock(loc, star ? FB_EXCEPTION_GROUP_HANDLER : FB_EXCEPTION_HANDLER)) return false;
        for (Py_ssize_t i = 0; i < n; i++) {
            excepthandler_ty h = asdl_seq_GET(handlers, i);
            if (!star && !h->v.ExceptHandler.type && i < n - 1) return error(LOCOF(h), "default 'except:' must be last");
            if (h->v.ExceptHandler.type && !visit_expr(h->v.ExceptHandler.type)) return false;
            if (h->v.ExceptHandler.name && !nameop(LOCOF(h), h->v.ExceptHandler.name, Store)) return false;
            if (!push_fblock(loc, FB_HANDLER_CLEANUP)) return false;
            ok = visit_stmts(h->v.ExceptHandler.body);
            pop_fblock();
            if (!ok) return false;
        }
        pop_fblock();
        return true;
    }
    bool try_stmt(stmt_ty s, bool star) {
        asdl_stmt_seq* body = star ? s->v.TryStar.body : s->v.Try.body;
        asdl_excepthandler_seq* handlers = star ? s->v.TryStar.handlers : s->v.Try.handlers;
        asdl_stmt_seq* orelse = star ? s->v.TryStar.orelse : s->v.Try.orelse;
        asdl_stmt_seq* finalbody = star ? s->v.TryStar.finalbody : s->v.Try.finalbody;
        if (finalbody && asdl_seq_LEN(finalbody)) {
            Loc loc = LOCOF(s);
            if (!push_fblock(loc, FB_FINALLY_TRY, finalbody)) return false;
            bool ok = asdl_seq_LEN(handlers) ? try_except(s, star, body, handlers, orelse) : visit_stmts(body);
            pop_fblock();
            if (!ok) return false;
            if (!push_fblock(loc, FB_FINALLY_END)) return false;
            ok = visit_stmts(finalbody);
            pop_fblock();
            return ok;
        }
        return try_except(s, star, body, handlers, orelse);
    }

    bool visit_stmt(stmt_ty s) {
        if (failed) return false;
        Loc loc = LOCOF(s);
        switch (s->kind) {
            case FunctionDef_kind: return function(s, false);
            case AsyncFunctionDef_kind: return function(s, true);
            case ClassDef_kind: return klass(s);
            case TypeAlias_kind: {
                asdl_type_param_seq* tps = s->v.TypeAlias.type_params;
                bool generic = asdl_seq_LEN(tps) > 0;
                if (generic) { enter(SC_TYPEPARAMS, (void*)tps); if (!type_params(tps)) return false; }
                enter(SC_FUNCTION, (void*)s);
                bool ok = visit_expr(s->v.TypeAlias.value);
                exit_scope();
                if (generic) exit_scope();
                return ok && visit_expr(s->v.TypeAlias.name);
            }
            case Return_kind: {
                expr_ty v = s->v.Return.value;
                bool preserve_tos = v && v->kind != Constant_kind;
                if (!_PyST_IsFunctionLike(u().ste)) return error(loc, "'return' outside function");
                if (v && u().ste->ste_coroutine && u().ste->ste_generator)
                    return error(loc, "'return' with value in async generator");
                if (preserve_tos && !visit_expr(v)) return false;
                bool dummy = false;
                return unwind(loc, preserve_tos, false, dummy);
            }
            case Delete_kind: return visit_exprs(s->v.Delete.targets);
            case Assign_kind:
                if (!visit_expr(s->v.Assign.value)) return false;
                return visit_exprs(s->v.Assign.targets);
            case AugAssign_kind: {
                expr_ty t = s->v.AugAssign.target;
                switch (t->kind) {
                    case Attribute_kind:
                        if (!visit_expr(t->v.Attribute.value)) return false;
                        break;
                    case Subscript_kind:
                        if (!visit_expr(t->v.Subscript.value) || !visit_expr(t->v.Subscript.slice)) return false;
                        break;
                    case Name_kind:
                        if (!nameop(LOCOF(t), t->v.Name.id, Load)) return false;
                        break;
                    default: break;
                }
                if (!visit_expr(s->v.AugAssign.value)) return false;
                if (t->kind == Name_kind && !nameop(LOCOF(t), t->v.Name.id, Store)) return false;
                return true;
            }
            case AnnAssign_kind: {
                expr_ty t = s->v.AnnAssign.target;
                if (s->v.AnnAssign.value) {
                    if (!visit_expr(s->v.AnnAssign.value) || !visit_expr(t)) return false;
                }
                bool fut = future.ff_features & CO_FUTURE_ANNOTATIONS;
                switch (t->kind) {
                    case Name_kind:
                        if (forbidden_name(loc, t->v.Name.id, Store)) return false;
                        if (s->v.AnnAssign.simple && (u().scope == SC_MODULE || u().scope == SC_CLASS)) {
                            if (!fut && !visit_expr(s->v.AnnAssign.annotation)) return false;
                        }
                        break;
                    case Attribute_kind:
                        if (forbidden_name(loc, t->v.Attribute.attr, Store)) return false;
                        if (!s->v.AnnAssign.value && !visit_expr(t->v.Attribute.value)) return false;
                        break;
                    case Subscript_kind:
                        if (!s->v.AnnAssign.value && (!visit_expr(t->v.Subscript.value) || !visit_expr(t->v.Subscript.slice)))
                            return false;
                        break;
                    default: break;
                }
                // an annotation outside a module or class scope, not simple: evaluated if no future
                if (!fut && !(t->kind == Name_kind && s->v.AnnAssign.simple && (u().scope == SC_MODULE || u().scope == SC_CLASS))
                    && (u().scope == SC_MODULE || u().scope == SC_CLASS) && !visit_expr(s->v.AnnAssign.annotation))
                    return false;
                return true;
            }
            case For_kind: case AsyncFor_kind: {
                bool as = s->kind == AsyncFor_kind;
                if (as) {
                    if (top_level_await()) {}
                    else if (u().scope != SC_ASYNC_FUNCTION) return error(loc, "'async for' outside async function");
                }
                if (!visit_expr(as ? s->v.AsyncFor.iter : s->v.For.iter)) return false;
                if (!push_fblock(loc, FB_FOR_LOOP)) return false;
                bool ok = visit_expr(as ? s->v.AsyncFor.target : s->v.For.target) &&
                          visit_stmts(as ? s->v.AsyncFor.body : s->v.For.body);
                pop_fblock();
                return ok && visit_stmts(as ? s->v.AsyncFor.orelse : s->v.For.orelse);
            }
            case While_kind: {
                if (!visit_expr(s->v.While.test)) return false;
                if (!push_fblock(loc, FB_WHILE_LOOP)) return false;
                bool ok = visit_stmts(s->v.While.body);
                pop_fblock();
                return ok && visit_stmts(s->v.While.orelse);
            }
            case If_kind:
                return visit_expr(s->v.If.test) && visit_stmts(s->v.If.body) && visit_stmts(s->v.If.orelse);
            case Match_kind: return match(s);
            case Raise_kind:
                if (s->v.Raise.exc && !visit_expr(s->v.Raise.exc)) return false;
                return !s->v.Raise.exc || !s->v.Raise.cause || visit_expr(s->v.Raise.cause);
            case Try_kind: return try_stmt(s, false);
            case TryStar_kind: return try_stmt(s, true);
            case Assert_kind:
                return visit_expr(s->v.Assert.test) && (!s->v.Assert.msg || visit_expr(s->v.Assert.msg));
            case Import_kind:
                for (Py_ssize_t i = 0; i < asdl_seq_LEN(s->v.Import.names); i++) {
                    alias_ty a = asdl_seq_GET(s->v.Import.names, i);
                    PyObject* store = a->asname;
                    if (!store) {
                        size_t dot = a->name->s.find('.');
                        store = dot == std::string::npos ? a->name : pyf_str(a->name->s.substr(0, dot));
                    }
                    if (!nameop(loc, store, Store)) return false;
                }
                return true;
            case ImportFrom_kind: {
                Loc fl{future.ff_location.lineno, future.ff_location.col_offset, future.ff_location.end_lineno,
                       future.ff_location.end_col_offset};
                bool after = loc.lineno > fl.lineno || (loc.lineno == fl.lineno && loc.col_offset > fl.col_offset);
                if (after && s->v.ImportFrom.module && s->v.ImportFrom.module->s == "__future__")
                    return error(loc, "from __future__ imports must occur at the beginning of the file");
                for (Py_ssize_t i = 0; i < asdl_seq_LEN(s->v.ImportFrom.names); i++) {
                    alias_ty a = asdl_seq_GET(s->v.ImportFrom.names, i);
                    if (a->name->s == "*") continue;
                    if (!nameop(loc, a->asname ? a->asname : a->name, Store)) return false;
                }
                return true;
            }
            case Global_kind: case Nonlocal_kind: case Pass_kind: return true;
            case Expr_kind: return visit_expr(s->v.Expr.value);
            case Break_kind: case Continue_kind: {
                bool found = false;
                if (!unwind(loc, false, true, found)) return false;
                if (!found)
                    return error(loc, s->kind == Break_kind ? "'break' outside loop" : "'continue' not properly in loop");
                return true;
            }
            case With_kind: return with(s, false);
            case AsyncWith_kind: return with(s, true);
        }
        return true;
    }

    bool visit_expr(expr_ty e) {
        if (failed) return false;
        Loc loc = LOCOF(e);
        switch (e->kind) {
            case NamedExpr_kind: return visit_expr(e->v.NamedExpr.value) && visit_expr(e->v.NamedExpr.target);
            case BoolOp_kind: return visit_exprs(e->v.BoolOp.values);
            case BinOp_kind: return visit_expr(e->v.BinOp.left) && visit_expr(e->v.BinOp.right);
            case UnaryOp_kind: return visit_expr(e->v.UnaryOp.operand);
            case Lambda_kind: {
                arguments_ty args = e->v.Lambda.args;
                if (!check_debug_args(args)) return false;
                if (!visit_exprs(args->kw_defaults) || !visit_exprs(args->defaults)) return false;
                enter(SC_LAMBDA, (void*)e);
                bool ok = visit_expr(e->v.Lambda.body);
                exit_scope();
                return ok;
            }
            case IfExp_kind:
                return visit_expr(e->v.IfExp.test) && visit_expr(e->v.IfExp.body) && visit_expr(e->v.IfExp.orelse);
            case Dict_kind:
                for (Py_ssize_t i = 0; i < asdl_seq_LEN(e->v.Dict.values); i++) {
                    expr_ty k = asdl_seq_GET(e->v.Dict.keys, i);
                    if (k && !visit_expr(k)) return false;
                    if (!visit_expr(asdl_seq_GET(e->v.Dict.values, i))) return false;
                }
                return true;
            case Set_kind: return sequence(e, e->v.Set.elts, Load);
            case GeneratorExp_kind: return comprehension(e, 0, e->v.GeneratorExp.generators, e->v.GeneratorExp.elt, nullptr);
            case ListComp_kind: return comprehension(e, 1, e->v.ListComp.generators, e->v.ListComp.elt, nullptr);
            case SetComp_kind: return comprehension(e, 2, e->v.SetComp.generators, e->v.SetComp.elt, nullptr);
            case DictComp_kind:
                return comprehension(e, 3, e->v.DictComp.generators, e->v.DictComp.key, e->v.DictComp.value);
            case Yield_kind:
                if (!_PyST_IsFunctionLike(u().ste)) return error(loc, "'yield' outside function");
                return !e->v.Yield.value || visit_expr(e->v.Yield.value);
            case YieldFrom_kind:
                if (!_PyST_IsFunctionLike(u().ste)) return error(loc, "'yield' outside function");
                if (u().scope == SC_ASYNC_FUNCTION) return error(loc, "'yield from' inside async function");
                return visit_expr(e->v.YieldFrom.value);
            case Await_kind:
                if (!top_level_await()) {
                    if (!_PyST_IsFunctionLike(u().ste)) return error(loc, "'await' outside function");
                    if (u().scope != SC_ASYNC_FUNCTION && u().scope != SC_COMPREHENSION)
                        return error(loc, "'await' outside async function");
                }
                return visit_expr(e->v.Await.value);
            case Compare_kind: return visit_expr(e->v.Compare.left) && visit_exprs(e->v.Compare.comparators);
            case Call_kind:
                if (!validate_keywords(e->v.Call.keywords)) return false;
                return visit_expr(e->v.Call.func) && call_args(e->v.Call.args, e->v.Call.keywords);
            case Constant_kind: return true;
            case JoinedStr_kind: return visit_exprs(e->v.JoinedStr.values);
            case FormattedValue_kind:
                return visit_expr(e->v.FormattedValue.value) &&
                       (!e->v.FormattedValue.format_spec || visit_expr(e->v.FormattedValue.format_spec));
            case Attribute_kind:
                if (!visit_expr(e->v.Attribute.value)) return false;
                if (e->v.Attribute.ctx == Store && forbidden_name(loc, e->v.Attribute.attr, Store)) return false;
                return true;
            case Subscript_kind: return visit_expr(e->v.Subscript.value) && visit_expr(e->v.Subscript.slice);
            case Starred_kind:
                if (e->v.Starred.ctx == Store) return error(loc, "starred assignment target must be in a list or tuple");
                return error(loc, "can't use starred expression here");
            case Slice_kind:
                return (!e->v.Slice.lower || visit_expr(e->v.Slice.lower)) && (!e->v.Slice.upper || visit_expr(e->v.Slice.upper)) &&
                       (!e->v.Slice.step || visit_expr(e->v.Slice.step));
            case Name_kind: return nameop(loc, e->v.Name.id, e->v.Name.ctx);
            case List_kind: return sequence(e, e->v.List.elts, e->v.List.ctx);
            case Tuple_kind: return sequence(e, e->v.Tuple.elts, e->v.Tuple.ctx);
        }
        return true;
    }

    // ── match (compile.c's pattern checks) ──
    struct PC { std::vector<std::string> stores; bool allow_irrefutable = false; };
    static bool wildcard(pattern_ty p) { return p->kind == MatchAs_kind && !p->v.MatchAs.name; }
    static bool wildcard_star(pattern_ty p) { return p->kind == MatchStar_kind && !p->v.MatchStar.name; }
    bool store_name(Loc loc, PyObject* n, PC& pc) {
        if (!n) return true;
        if (forbidden_name(loc, n, Store)) return false;
        for (auto& s : pc.stores)
            if (s == n->s) return error(loc, "multiple assignments to name %R in pattern", n);
        pc.stores.push_back(n->s);
        return true;
    }
    bool subpattern(pattern_ty p, PC& pc) {
        bool a = pc.allow_irrefutable;
        pc.allow_irrefutable = true;
        bool ok = pattern(p, pc);
        pc.allow_irrefutable = a;
        return ok;
    }
    // a constant's identity for the duplicate-key check (equal numbers, as a set sees them)
    static std::string const_key(PyObject* v) {
        switch (v->kind) {
            case OB_STR: return "s" + v->s;
            case OB_BYTES: return "b" + v->s;
            case OB_TRUE: return "n1";
            case OB_FALSE: return "n0";
            case OB_NONE: return "N";
            case OB_ELLIPSIS: return "E";
            case OB_INT: case OB_FLOAT: {
                std::string t;
                for (char c : v->s) if (c != '_') t += c;
                if (v->kind == OB_INT) {
                    int base = 10; size_t at = 0;
                    if (t.size() > 1 && t[0] == '0' && (t[1] | 0x20) == 'x') { base = 16; at = 2; }
                    else if (t.size() > 1 && t[0] == '0' && (t[1] | 0x20) == 'o') { base = 8; at = 2; }
                    else if (t.size() > 1 && t[0] == '0' && (t[1] | 0x20) == 'b') { base = 2; at = 2; }
                    if (t.size() - at <= 15) return "n" + std::to_string(std::strtoll(t.c_str() + at, nullptr, base));
                    return "i" + t;
                }
                double d = std::strtod(t.c_str(), nullptr);
                if (d == (double)(long long)d && std::abs(d) < 1e15) return "n" + std::to_string((long long)d);
                char b[64]; std::snprintf(b, sizeof b, "f%.17g", d);
                return b;
            }
            case OB_COMPLEX: return "c" + v->s;
            default: return "?" + v->s;
        }
    }
    // repr() of a (folded) constant, for pattern_mapping's message
    static std::string const_repr(PyObject* v) {
        if (v->kind == OB_STR) return str_repr(v->s);
        if (v->kind == OB_BYTES) return "b" + str_repr(v->s);
        if (v->kind == OB_INT) {
            std::string k = const_key(v);
            if (k[0] == 'n') return k.substr(1);
        }
        if (v->kind == OB_FLOAT) {
            std::string t;
            for (char c : v->s) if (c != '_') t += c;
            char b[64];
            std::snprintf(b, sizeof b, "%.17g", std::strtod(t.c_str(), nullptr));
            // the shortest repr that reads back (Python's float repr)
            for (int prec = 1; prec <= 17; prec++) {
                char c[64];
                std::snprintf(c, sizeof c, "%.*g", prec, std::strtod(t.c_str(), nullptr));
                if (std::strtod(c, nullptr) == std::strtod(t.c_str(), nullptr)) { std::snprintf(b, sizeof b, "%s", c); break; }
            }
            std::string r = b;
            if (r.find_first_of(".einn") == std::string::npos) r += ".0";
            return r;
        }
        return v->s;
    }
    static std::string folded_repr(expr_ty e) {
        if (e->kind == Constant_kind) return const_repr(e->v.Constant.value);
        if (e->kind == UnaryOp_kind) {
            std::string r = folded_repr(e->v.UnaryOp.operand);
            return r == "0" ? r : "-" + r;
        }
        if (e->kind == BinOp_kind)
            return "(" + folded_repr(e->v.BinOp.left) + (e->v.BinOp.op == Add ? "+" : "-") + folded_repr(e->v.BinOp.right) + ")";
        return "?";
    }
    // ast_opt.c folds a pattern's signed and complex literals (-1, 1+2j) to
    // constants before the compiler sees them: their key, or "" when e is
    // not one of them
    static std::string folded_key(expr_ty e) {
        if (e->kind == Constant_kind) return const_key(e->v.Constant.value);
        if (e->kind == UnaryOp_kind && e->v.UnaryOp.op == USub && e->v.UnaryOp.operand->kind == Constant_kind) {
            std::string k = const_key(e->v.UnaryOp.operand->v.Constant.value);
            if (k.size() > 1 && k[0] == 'n') return k == "n0" ? k : "n-" + k.substr(1);
            if (!k.empty() && (k[0] == 'f' || k[0] == 'i' || k[0] == 'c')) return k.substr(0, 1) + "-" + k.substr(1);
            return k;
        }
        if (e->kind == BinOp_kind && (e->v.BinOp.op == Add || e->v.BinOp.op == Sub)) {
            std::string l = folded_key(e->v.BinOp.left), r = folded_key(e->v.BinOp.right);
            if (!l.empty() && !r.empty()) return "c" + l + (e->v.BinOp.op == Add ? "+" : "-") + r;
        }
        return "";
    }
    bool pattern(pattern_ty p, PC& pc) {
        if (failed) return false;
        Loc loc = LOCOF(p);
        switch (p->kind) {
            case MatchValue_kind: {
                expr_ty v = p->v.MatchValue.value;
                if (v->kind != Constant_kind && v->kind != Attribute_kind && folded_key(v).empty())
                    return error(loc, "patterns may only match literals and attribute lookups");
                return visit_expr(v);
            }
            case MatchSingleton_kind: return true;
            case MatchSequence_kind: {
                asdl_pattern_seq* ps = p->v.MatchSequence.patterns;
                Py_ssize_t size = asdl_seq_LEN(ps), star = -1;
                bool only_wildcard = true, star_wildcard = false;
                for (Py_ssize_t i = 0; i < size; i++) {
                    pattern_ty q = asdl_seq_GET(ps, i);
                    if (q->kind == MatchStar_kind) {
                        if (star >= 0) return error(loc, "multiple starred names in sequence pattern");
                        star_wildcard = wildcard_star(q);
                        only_wildcard &= star_wildcard;
                        star = i;
                        continue;
                    }
                    only_wildcard &= wildcard(q);
                }
                if (only_wildcard) return true;
                if (star_wildcard) {
                    for (Py_ssize_t i = 0; i < size; i++) {
                        pattern_ty q = asdl_seq_GET(ps, i);
                        if (wildcard(q) || i == star) continue;
                        if (!subpattern(q, pc)) return false;
                    }
                    return true;
                }
                bool seen = false;
                for (Py_ssize_t i = 0; i < size; i++) {
                    pattern_ty q = asdl_seq_GET(ps, i);
                    if (q->kind == MatchStar_kind && !seen) {
                        if (i >= (1 << 8) || size - i - 1 >= (INT_MAX >> 8))
                            return error(loc, "too many expressions in star-unpacking sequence pattern");
                        seen = true;
                    } else if (q->kind == MatchStar_kind) {
                        return error(loc, "multiple starred expressions in sequence pattern");
                    }
                }
                for (Py_ssize_t i = 0; i < size; i++)
                    if (!subpattern(asdl_seq_GET(ps, i), pc)) return false;
                return true;
            }
            case MatchMapping_kind: {
                asdl_expr_seq* keys = p->v.MatchMapping.keys;
                asdl_pattern_seq* ps = p->v.MatchMapping.patterns;
                Py_ssize_t size = asdl_seq_LEN(keys);
                if (!size && !p->v.MatchMapping.rest) return true;
                std::set<std::string> seen;
                for (Py_ssize_t i = 0; i < size; i++) {
                    expr_ty key = asdl_seq_GET(keys, i);
                    std::string k = folded_key(key);
                    if (!k.empty()) {
                        if (seen.count(k)) {
                            std::string shown = folded_repr(key);
                            return error(loc, "mapping pattern checks duplicate key (%s)", shown.c_str());
                        }
                        seen.insert(k);
                    } else if (key->kind != Attribute_kind) {
                        return error(loc, "mapping pattern keys may only match literals and attribute lookups");
                    }
                    if (!visit_expr(key)) return false;
                }
                for (Py_ssize_t i = 0; i < size; i++)
                    if (!subpattern(asdl_seq_GET(ps, i), pc)) return false;
                if (p->v.MatchMapping.rest && !store_name(loc, p->v.MatchMapping.rest, pc)) return false;
                return true;
            }
            case MatchClass_kind: {
                asdl_pattern_seq* ps = p->v.MatchClass.patterns;
                asdl_identifier_seq* attrs = p->v.MatchClass.kwd_attrs;
                asdl_pattern_seq* kps = p->v.MatchClass.kwd_patterns;
                Py_ssize_t nargs = asdl_seq_LEN(ps), nattrs = asdl_seq_LEN(attrs);
                for (Py_ssize_t i = 0; i < nattrs; i++) {
                    PyObject* attr = asdl_seq_GET(attrs, i);
                    if (forbidden_name(LOCOF(asdl_seq_GET(kps, i)), attr, Store)) return false;
                    for (Py_ssize_t j = i + 1; j < nattrs; j++)
                        if (asdl_seq_GET(attrs, j)->s == attr->s)
                            return error(LOCOF(asdl_seq_GET(kps, j)), "attribute name repeated in class pattern: %U", attr);
                }
                if (!visit_expr(p->v.MatchClass.cls)) return false;
                for (Py_ssize_t i = 0; i < nargs + nattrs; i++) {
                    pattern_ty q = i < nargs ? asdl_seq_GET(ps, i) : asdl_seq_GET(kps, i - nargs);
                    if (wildcard(q)) continue;
                    if (!subpattern(q, pc)) return false;
                }
                return true;
            }
            case MatchStar_kind: return store_name(loc, p->v.MatchStar.name, pc);
            case MatchAs_kind:
                if (!p->v.MatchAs.pattern) {
                    if (!pc.allow_irrefutable) {
                        if (p->v.MatchAs.name)
                            return error(loc, "name capture %R makes remaining patterns unreachable", p->v.MatchAs.name);
                        return error(loc, "wildcard makes remaining patterns unreachable");
                    }
                    return store_name(loc, p->v.MatchAs.name, pc);
                }
                if (!pattern(p->v.MatchAs.pattern, pc)) return false;
                return store_name(loc, p->v.MatchAs.name, pc);
            case MatchOr_kind: {
                asdl_pattern_seq* alts = p->v.MatchOr.patterns;
                Py_ssize_t size = asdl_seq_LEN(alts);
                PC old = pc;
                std::vector<std::string> control;
                for (Py_ssize_t i = 0; i < size; i++) {
                    pattern_ty alt = asdl_seq_GET(alts, i);
                    pc.stores.clear();
                    pc.allow_irrefutable = (i == size - 1) && old.allow_irrefutable;
                    if (!pattern(alt, pc)) return false;
                    if (i == 0) control = pc.stores;
                    else if (pc.stores.size() != control.size()) return error(loc, "alternative patterns bind different names");
                    else {
                        for (auto& n : control)
                            if (std::find(pc.stores.begin(), pc.stores.end(), n) == pc.stores.end())
                                return error(loc, "alternative patterns bind different names");
                    }
                }
                pc = old;
                for (auto& n : control) {
                    for (auto& s : pc.stores)
                        if (s == n) return error(loc, "multiple assignments to name %R in pattern", pyf_str(n));
                    pc.stores.push_back(n);
                }
                return true;
            }
        }
        return true;
    }
    bool match(stmt_ty s) {
        if (!visit_expr(s->v.Match.subject)) return false;
        Py_ssize_t cases = asdl_seq_LEN(s->v.Match.cases);
        match_case_ty last = asdl_seq_GET(s->v.Match.cases, cases - 1);
        bool has_default = wildcard(last->pattern) && 1 < cases;
        for (Py_ssize_t i = 0; i < cases - (has_default ? 1 : 0); i++) {
            match_case_ty m = asdl_seq_GET(s->v.Match.cases, i);
            PC pc;
            pc.allow_irrefutable = m->guard != NULL || i == cases - 1;
            if (!pattern(m->pattern, pc)) return false;
            for (auto& n : pc.stores)
                if (!nameop(LOCOF(m->pattern), pyf_str(n), Store)) return false;
            if (m->guard && !visit_expr(m->guard)) return false;
            if (!visit_stmts(m->body)) return false;
        }
        if (has_default) {
            if (last->guard && !visit_expr(last->guard)) return false;
            if (!visit_stmts(last->body)) return false;
        }
        return true;
    }

    bool module(mod_ty mod) {
        enter(SC_MODULE, (void*)mod);
        switch (mod->kind) {
            case Module_kind: {
                asdl_stmt_seq* body = mod->v.Module.body;
                return visit_stmts(body);
            }
            case Interactive_kind: return visit_stmts(mod->v.Interactive.body);
            case Expression_kind: return visit_expr(mod->v.Expression.body);
            default: return true;
        }
    }
};

} // namespace

static bool compile_check(mod_ty mod, const std::string& filename, Mode mode, int cf_flags, Parser* p) {
    if (mode == FUNC_TYPE) return true;
    PyObject* fn = pyf_str(filename);
    CompCheck c;
    c.filename = fn;
    c.cf_flags = cf_flags;
    if (!_PyFuture_FromAST(mod, fn, &c.future)) return false;
    struct symtable* st = _PySymtable_Build(mod, fn, &c.future);
    if (!st) return false;
    c.st = st;
    bool ok = c.module(mod);
    _PySymtable_Free(st);
    return ok;
}
