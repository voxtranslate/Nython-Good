// NyGen.cpp — lazy generators on the interpreter; see include/NyGen.hpp.
#include "NythonExecutor.hpp"
#include "NyGen.hpp"
#include <optional>
#include <array>
#include "NyGC.hpp"
#include "NyCoro.hpp"
#include "NyConc.hpp"
#include "NyRange.hpp"

#include <algorithm>
#include <cstdio>
#include <exception>
#include <unordered_map>

namespace nygen {

using nython::kernel::ValueType;
using nython::node::ComprehensionNode;
using nython::node::ForNode;
using nython::node::FunctionNode;
using nython::node::Node;
using nython::node::NodeType;

namespace {

// Thrown at the yield of a generator that ignored GeneratorExit while it was
// being finalized: a plain C++ unwind (no except clause of the language
// catches it), so the destructors of the frames on its stack run and the
// coroutine can end.
struct GenKill {};

enum class Kind : uint8_t { Function, GenExpr, Native };
enum class St : uint8_t { Created, Suspended, Running, Done };
enum class Mode : uint8_t { Next, Send, Throw, Close, Kill };
enum class Op : uint8_t { Zip, Map, Filter, Enumerate, Islice, Iter, CallIter };

// A position in anything iterable, advanced one value at a time.
// Round 78: RANGE is any range of 64-bit ints (first, step, count), DICT a
// live walk of a dict's entries (keys, values or items, either way, raising
// "dictionary changed size during iteration" as CPython's dict iterators
// do), REVSEQ a list/tuple read backwards (CPython's list_reverseiterator).
struct Cursor {
    enum K : uint8_t { END, SEQ, VEC, RANGE, GEN, INST, GETITEM, DICT, REVSEQ };
    K k = END;
    Value hold;                 // the iterated object, kept alive
    Container* c = nullptr;     // SEQ/REVSEQ: a list/tuple read by index (length re-read each step); DICT: the dict
    int64_t i = 0, n = 0;       // SEQ/VEC/RANGE/GETITEM/REVSEQ position; RANGE count
    int64_t first = 0, st = 1;  // RANGE: the first value and the step (round 78)
    size_t slot = 0, size0 = 0; // DICT: the next slot, and the dict's size when it started
    size_t left = 0;            // DICT: the entries still expected (round 88: "keys changed")
    uint8_t dk = 0;             // DICT: 0 keys, 1 values, 2 (key, value) items
    bool rev = false;           // DICT: backwards
    std::vector<Value> v;       // VEC: a snapshot (a string's characters, a set)
    Gen* g = nullptr;           // GEN
    Value it;                   // INST: the iterator (has __next__)
    Value stop_value;           // INST: the value of the StopIteration that ended it
    bool owns = false;          // GEN: a temporary only this cursor refers to
};

// The interpreter's per-execution state while a generator is switched out.
struct Saved {
    Context* fast_ctx = nullptr;
    bool brk_ok = false;
    int pending = 0;
    Value value;
    std::string exc;                      // a pending exception (round 82)
    node_ptr last;
    Node* cur = nullptr;                  // NythonExecutor::cur_stmt() (round 77)
    int rel_depth = 0;                    // call depth inside the generator
    std::vector<std::string> handling;    // except clauses it is inside
    std::vector<std::pair<std::string, Value>> handling_obj;   // ... and their objects (round 77)
    std::vector<Node*> owners;            // method owners (super())
    std::vector<std::string> trace;       // --trace frames
    std::vector<NythonExecutor::PyFrame> frames;   // frames above its own (round 77)
};

}  // namespace

struct Gen {
    NythonExecutor* E = nullptr;
    GenObject* obj = nullptr;
    Kind kind = Kind::Function;
    St st = St::Created;
    bool orphan = false;          // its object died while it was running
    std::string name;
    uint64_t serial = 0;
    uint64_t creator = 0;         // nycoro::thread_token() of the thread that made it
    int birth_depth = 0;
    Gen* lprev = nullptr;         // list of suspended function generators
    Gen* lnext = nullptr;
    bool listed = false;
    // Function
    FunctionNode* fn = nullptr;
    Context* fc = nullptr;
    bool fc_pinned = false;
    nycoro::Coro* co = nullptr;
    Mode mode = Mode::Next;
    Value xfer;                   // sent in / yielded out
    std::string thrown;           // raised at the yield (Mode::Throw)
    std::exception_ptr exc;       // what the body raised
    bool yielded = false;
    Value retval;                 // `return v`: StopIteration.value
    Saved saved;
    Value delegate;               // the iterator a `yield from` is running
    // Its frame object (round 78), once one was asked for (gi_frame, or
    // sys._getframe() in its body): counted; it keeps the line and locals
    // the body paused at while the generator is suspended.
    nyheap::Inst* fobj = nullptr;
    // GenExpr
    ComprehensionNode* comp = nullptr;
    node_ptr comp_keep;
    Context* outer = nullptr;
    bool outer_pinned = false;
    Context* cc = nullptr;
    std::vector<Cursor> cur;
    // Native
    Op op = Op::Zip;
    std::vector<Cursor> src;
    Value fnv;
    Value idx;                    // enumerate's next index
    int64_t cnt = 0, nxt = 0, stop = -1, step = 1;   // islice
    bool strict = false;          // zip(..., strict=True) (round 78)
};

namespace {

thread_local Gen* t_cur = nullptr;          // the generator whose body is running
bool g_shutdown = false;                    // the executor is being torn down
Gen* g_list_head = nullptr;                 // suspended function generators (GIL held)
Gen* g_list_tail = nullptr;
thread_local std::vector<Gen*> t_pending_list;   // dropped while suspended, to finalize
size_t g_created = 0;
size_t g_suspended = 0;

// A generator running in a context (or a generator expression reading one)
// holds a counted reference to it (NyGC.hpp): the call that made the context
// releases its own reference when it returns, and the context lives on until
// the generator finishes. (Before reference counting, reapContext asked
// defer_reap and the last unpin reaped.)
void pin(Context* c) {
    if (!c) return;
    nygc::incref(c);
}
void unpin(NythonExecutor& E, Context* c) {
    (void)E;
    if (!c) return;
    nygc::decref(c);
}

void list_add(Gen* g) {
    if (g->listed) return;
    g->listed = true;
    g->lprev = g_list_tail; g->lnext = nullptr;
    if (g_list_tail) g_list_tail->lnext = g; else g_list_head = g;
    g_list_tail = g;
    g_suspended++;
}
void list_remove(Gen* g) {
    if (!g->listed) return;
    g->listed = false;
    if (g->lprev) g->lprev->lnext = g->lnext; else g_list_head = g->lnext;
    if (g->lnext) g->lnext->lprev = g->lprev; else g_list_tail = g->lprev;
    g->lprev = g->lnext = nullptr;
    g_suspended--;
}

std::string hex_ptr(const void* p) {
    char buf[32];
    std::snprintf(buf, sizeof buf, "0x%llx", (unsigned long long)(uintptr_t)p);
    return buf;
}

[[noreturn]] void raise(const std::string& type, const std::string& msg) {
    throw std::string("__exc__:" + type + ":" + msg);
}

// StopIteration carrying a generator's return value (StopIteration.value).
[[noreturn]] void raise_stop(NythonExecutor& E, const Value& rv, Context* ctx) {
    Node* cn = E.classNodeByName("StopIteration");
    if (!cn) raise("StopIteration", rv.type == ValueType::NONE ? std::string() : E.strOf(rv, ctx));
    Value cv; cv.type = ValueType::USERDATA; cv.value.p = (void*)cn;
    std::vector<Value> a;
    if (rv.type != ValueType::NONE && rv.type != ValueType::UNDEFINED) a.push_back(rv);
    static const nyrt::OrderedKw<Value> no_kw;
    Value inst = E.instantiateClass(cv, a, no_kw, ctx ? ctx : E.global_ctx);
    // round 85: kept by the exception ring under a serial, as `raise` does
    // (it was kept in exc_instance_map_ by address, never let go)
    throw E.rememberRaised("StopIteration", inst);
}

// What `raise v` (with extra constructor arguments) throws: an exception
// class is instantiated, an instance travels as a reference, a string as
// itself (Nython lets any string be raised).
std::string exc_string_for(NythonExecutor& E, Value v, const std::vector<Value>& cargs, Context* ctx) {
    if (v.type == ValueType::USERDATA && v.value.p) {
        auto fit = E.func_names.find(v.value.p);
        if (fit != E.func_names.end()) {
            if (fit->second.rfind("__class__:", 0) == 0) {
                std::vector<Value> a = cargs;
                static const nyrt::OrderedKw<Value> no_kw;
                v = E.instantiateClass(v, a, no_kw, ctx);
            } else if (fit->second.rfind("__builtin__:", 0) == 0 && nython::ny_is_builtin_exc(fit->second.substr(12))) {
                return "__exc__:" + fit->second.substr(12) + ":" + (cargs.empty() ? std::string() : E.strOf(cargs[0], ctx));
            }
        }
    }
    if (E.isInstanceValue(v)) {
        // round 85: through the exception ring by serial, as `raise` does - an
        // instance thrown into a generator was kept in exc_instance_map_ by its
        // address forever (outside the ring, never evicted)
        return E.rememberRaised(E.instanceClassName(v), v);
    }
    if (E.isStringValue(v)) return E.getStringValue(v);
    raise("TypeError", "exceptions must derive from BaseException");
}

bool is_exc(NythonExecutor& E, const std::string& s, const char* type) {
    try { return E.excTypeMatches(s, type); } catch (...) { return false; }
}

void report_ignored(NythonExecutor& E, Gen* g, const std::string& s, const Value* obj = nullptr) {
    // (round 85) the program's sys.unraisablehook, given the generator when
    // it is still alive (a finalized one is being destroyed: None)
    if (E.reportUnraisable(s, obj ? *obj : NONE_VALUE)) return;
    std::string d;
    try { d = E.describeException(s); } catch (...) { d = s; }
    std::fprintf(stderr, "Exception ignored in: <generator object %s at %s>\n%s\n", g->name.c_str(),
                 hex_ptr(g->obj ? (const void*)g->obj : (const void*)g).c_str(), d.c_str());
}

// ── Cursors ─────────────────────────────────────────────────────────────────
// A live walk of dict c (round 78); cu.hold keeps the dict alive.
void open_dict(Cursor& cu, Container* c, uint8_t kind, bool rev) {
    cu.k = Cursor::DICT; cu.c = c; cu.dk = kind; cu.rev = rev;
    cu.size0 = c->container->size();
    cu.left = cu.size0;
    c->container->keep_tail();   // round 88
    cu.slot = rev ? c->container->slot_end() : 0;
}

// `py` (round 86): the iteration is Python-language source's - 1 yes, 0 no,
// -1 its caller's (NythonExecutor::pyCode): an int is then not iterable.
void open(NythonExecutor& E, const Value& val, Context* ctx, Cursor& cu, bool owns = false, int py = -1) {
    cu = Cursor();
    cu.hold = val;
    if (Gen* g = gen_of(val)) { cu.k = Cursor::GEN; cu.g = g; cu.owns = owns; return; }
    if (val.type == ValueType::INTEGER) {   // the legacy `for i in n` (0 .. n-1)
        if (py > 0 || (py < 0 && NythonExecutor::pyCode())) raise("TypeError", "'int' object is not iterable");   // round 86
        cu.k = Cursor::RANGE; cu.n = bigint_to_i64(val.value.i); return;
    }
    if (E.isBytesValue(val)) { cu.k = Cursor::VEC; cu.v = E.iterItems(val, ctx); return; }
    if (E.isStringValue(val)) {
        cu.k = Cursor::VEC;
        for (auto& ch : nypy::u8_chars(*(std::string*)val.value.p)) cu.v.push_back(E.makeStringValue(ch));
        return;
    }
    if (Container* c = E.contOf(val)) {
        int64_t n = NythonExecutor::seqLen(c);
        if (n >= 0 && !NythonExecutor::isSetCont(c)) { cu.k = Cursor::SEQ; cu.c = c; return; }
        if (n < 0) { open_dict(cu, c, 0, false); return; }   // a dict's keys, live (round 78)
        cu.k = Cursor::VEC;
        cu.v = E.iterItems(val, ctx);   // a set's items
        // ... and the set with its size, checked at each step (round 81)
        cu.c = c; cu.size0 = (size_t)n;
        return;
    }
    // A range of 64-bit ints and a dict view: natively (round 78); a big
    // range goes through its __iter__ below.
    {
        int64_t a, b, s;
        if (E.rangeOf(val, a, b, s)) {
            int64_t n;
            if (nyrt::range_len(a, b, s, n)) { cu.k = Cursor::RANGE; cu.first = a; cu.st = s; cu.n = n; return; }
        }
        Value dv;
        int kind = E.viewOf(val, &dv);
        if (kind >= 0) { cu.hold = dv; open_dict(cu, E.contOf(dv), (uint8_t)kind, false); return; }
    }
    if (E.isInstanceValue(val)) {
        std::vector<Value> none;
        if (E.instanceHasMethod(val, "__iter__")) {
            Value it = E.callMethod(val, "__iter__", none, ctx);
            if (E.isInstanceValue(it)) {
                if (!E.instanceHasMethod(it, "__next__"))
                    raise("TypeError", "iter() returned non-iterator of type '" + E.instanceClassName(it) + "'");
                cu.k = Cursor::INST; cu.it = it; return;
            }
            if (it.type == ValueType::NONE || it.type == ValueType::UNDEFINED)
                raise("TypeError", "iter() returned non-iterator of type 'NoneType'");
            open(E, it, ctx, cu, false);
            return;
        }
        if (E.instanceHasMethod(val, "__next__")) { cu.k = Cursor::INST; cu.it = val; return; }
        if (E.instanceHasMethod(val, "__getitem__")) { cu.k = Cursor::GETITEM; return; }
        raise("TypeError", "'" + E.instanceClassName(val) + "' object is not iterable");
    }
    raise("TypeError", "'" + E.typeNameOf(val) + "' object is not iterable");
}

bool step(NythonExecutor& E, Cursor& cu, Value& out, Context* ctx) {
    switch (cu.k) {
    case Cursor::END: return false;
    case Cursor::SEQ: {
        int64_t n = NythonExecutor::seqLen(cu.c);
        if (cu.i >= n) { cu.k = Cursor::END; return false; }
        auto it = cu.c->container->find(std::to_string(cu.i++));
        out = it != cu.c->container->end() ? it->second : NONE_VALUE;
        return true;
    }
    case Cursor::VEC:
        // a set whose size changed: CPython's setiterator error, raised again
        // at every later step (round 81; the snapshot hid the change)
        if (cu.c && (size_t)NythonExecutor::seqLen(cu.c) != cu.size0) {
            cu.size0 = (size_t)-1;
            raise("RuntimeError", "Set changed size during iteration");
        }
        if ((size_t)cu.i >= cu.v.size()) { cu.k = Cursor::END; return false; }
        out = cu.v[(size_t)cu.i++];
        return true;
    case Cursor::RANGE:
        if (cu.i >= cu.n) { cu.k = Cursor::END; return false; }
        out = intValue(nyrt::range_at(cu.first, cu.st, cu.i++));
        return true;
    case Cursor::DICT: {
        // CPython's dictiter_iternextkey & co: a size change raises, and
        // keeps raising (round 78)
        auto* m = cu.c->container;
        if (m->size() != cu.size0) {
            cu.size0 = (size_t)-1;
            raise("RuntimeError", "dictionary changed size during iteration");
        }
        for (;;) {
            const std::pair<std::string, Value>* kv;
            if (cu.rev) { if (cu.slot == 0) break; kv = m->slot_at(--cu.slot); }
            else { if (cu.slot >= m->slot_end()) break; kv = m->slot_at(cu.slot++); }
            if (!kv || NythonExecutor::isInternalKey(kv->first)) continue;
            // round 88: found past the entries it began with (CPython's
            // forward dict iterators; the reversed ones do not check)
            if (!cu.rev) {
                if (cu.left == 0) { cu.k = Cursor::END; raise("RuntimeError", "dictionary keys changed during iteration"); }
                cu.left--;
            }
            if (cu.dk == 0) out = E.keyOut(*m, kv->first);
            else if (cu.dk == 1) out = kv->second;
            else out = E.makeListValue({E.keyOut(*m, kv->first), kv->second}, true);
            return true;
        }
        cu.k = Cursor::END;
        return false;
    }
    case Cursor::REVSEQ: {
        // CPython's listreviter_next: stops once the index leaves the list
        int64_t n = NythonExecutor::seqLen(cu.c);
        if (cu.i < 0 || cu.i >= n) { cu.k = Cursor::END; return false; }
        auto it = cu.c->container->find(std::to_string(cu.i--));
        out = it != cu.c->container->end() ? it->second : NONE_VALUE;
        return true;
    }
    case Cursor::GEN:
        if (next(E, cu.g, out, ctx)) return true;
        cu.k = Cursor::END;
        return false;
    case Cursor::INST: {
        std::vector<Value> none;
        try { out = E.callMethod(cu.it, "__next__", none, ctx); }
        catch (nython::node::ReturnSignal& r) { out = r.value; }
        catch (std::string& s) {
            if (!is_exc(E, s, "StopIteration") && s.find("StopIteration") == std::string::npos) throw;
            Value ev = E.excInstanceOf(s);
            if (ev.type != ValueType::NONE) {
                auto pit = E.instance_properties.find(ev.value.p);
                if (pit != E.instance_properties.end()) {
                    Value vv = pit->second->getByName("value");
                    if (vv.type != ValueType::UNDEFINED) cu.stop_value = vv;
                }
            }
            E.forgetRaised(s, false);   // round 85: the loop is done with it
            cu.k = Cursor::END;
            return false;
        }
        return true;
    }
    case Cursor::GETITEM: {
        std::vector<Value> ia{intValue(cu.i)};
        try { out = E.callMethod(cu.hold, "__getitem__", ia, ctx); }
        catch (std::string& s) {
            if (is_exc(E, s, "IndexError") || is_exc(E, s, "StopIteration")) { E.forgetRaised(s, false); cu.k = Cursor::END; return false; }
            throw;
        }
        cu.i++;
        return true;
    }
    }
    return false;
}

void finish(NythonExecutor& E, Gen* g);

// Closes a generator this cursor owns (a temporary): reports instead of
// raising, as CPython does for a finalizer.
void close_owned(NythonExecutor& E, Cursor& cu) {
    Gen* g = cu.g;
    if (g && cu.owns && g->st != St::Done && g->st != St::Running) {
        try { close(E, g); }
        catch (std::string& s) { report_ignored(E, g, s, &cu.hold); }
        catch (...) {}
    }
    cu.k = Cursor::END;
}

// ── Function generators: switching ─────────────────────────────────────────
Value run_body(NythonExecutor& E, Gen* g) {
    auto& f = NythonExecutor::flow();
    f.fast_ctx = g->fc;
    f.brk_ok = false;
    f.pending = 0;
    f.value = NONE_VALUE;
    E.evalNode(g->fn->body, g->fc);
    // round 82: the body raised by the pending flag - thrown from here, as
    // it was thrown through the body before (entry() takes it)
    if (f.pending == NythonExecutor::kPendExc) { std::string e = NythonExecutor::takeExc(f); f.value = NONE_VALUE; throw e; }
    Value r = NONE_VALUE;
    if (f.pending == 1) r = f.value;
    f.pending = 0;
    f.value = NONE_VALUE;
    return r;
}

// sys.settrace / sys.setprofile (round 79): a generator's frame gets `call`
// each time it is resumed (at its def line the first time, at the paused
// yield after) and `return` each time it yields (the value) or ends, as
// CPython's; the prelude's generators have no events.
bool gen_traced(Gen* g) {
    return (nytrace::t_hooks & nytrace::ANY) && g && g->fn && !NythonExecutor::tbHiddenFile(g->fn->token().fileName());
}
size_t gen_frame_idx() { return NythonExecutor::py_frames().size() - 1; }

// The coroutine's function: the body, with everything it raises caught
// here and handed to the resumer (nothing may unwind past this frame).
void entry(void* p) {
    Gen* g = (Gen*)p;
    NythonExecutor& E = *g->E;
    try {
        if (__builtin_expect(gen_traced(g), 0) && g->mode != Mode::Kill) {   // round 79
            NythonExecutor::cur_stmt() = g->fn;
            E.pyEvCall(gen_frame_idx());
        }
        g->retval = run_body(E, g);
        if (__builtin_expect(gen_traced(g), 0)) E.pyEvReturn(gen_frame_idx(), g->retval);
    } catch (nython::node::ReturnSignal& r) {
        g->retval = r.value;
    } catch (GenKill&) {
    } catch (std::string& s) {
        E.tbUnwind(s);   // the generator's frame, for the traceback (round 77)
        // the exception and return(None) events; a hook that raises
        // replaces the exception (round 79)
        std::string s2 = s;
        if (__builtin_expect(gen_traced(g), 0)) {
            try { E.pyEvLeave(s2, gen_frame_idx()); }
            catch (std::string& h) { s2 = h; }
            catch (...) {}
        }
        // PEP 479: a StopIteration escaping a generator body would silently
        // end whatever loop drives it; it becomes a RuntimeError.
        if (is_exc(E, s2, "StopIteration"))
            g->exc = std::make_exception_ptr(std::string("__exc__:RuntimeError:generator raised StopIteration"));
        else if (s2 != s)
            g->exc = std::make_exception_ptr(s2);
        else
            g->exc = std::current_exception();
    } catch (std::exception& e) {
        if (__builtin_expect(gen_traced(g), 0)) {   // round 79
            try { E.pyEvLeave(NythonExecutor::excFromCpp(e.what()), gen_frame_idx()); } catch (...) {}
        }
        g->exc = std::current_exception();
    } catch (...) {
        g->exc = std::current_exception();
    }
    g->yielded = false;
}

// What a paused `yield` evaluates to when the generator is resumed.
Value after_resume(Gen* g) {
    // resumed: the call event, at the yield (round 79)
    if (__builtin_expect(gen_traced(g), 0) && g->mode != Mode::Kill) g->E->pyEvCall(gen_frame_idx());
    switch (g->mode) {
    case Mode::Next: return NONE_VALUE;
    case Mode::Send: { Value s = g->xfer; g->xfer = NONE_VALUE; return s; }
    case Mode::Throw: { std::string t; t.swap(g->thrown); throw t; }
    case Mode::Close: throw std::string("__exc__:GeneratorExit:");
    case Mode::Kill: throw GenKill();
    }
    return NONE_VALUE;
}

// Runs the generator until it yields (true: the value is in g->xfer) or
// finishes (false: g->retval). The body's exception propagates.
bool resume_function(NythonExecutor& E, Gen* g, Mode m) {
    if (g->co && nycoro::started(g->co) && nycoro::owner(g->co) != nycoro::thread_token())
        raise("RuntimeError", "generator '" + g->name + "' was started on another thread; a started "
              "generator can only be resumed by the thread that started it");
    int rd = NythonExecutor::call_depth_;
    if (rd + 1 >= NythonExecutor::maxCallDepth() || nycoro::stack_exhausted())
        raise("RecursionError", "maximum recursion depth exceeded while resuming generator '" + g->name + "'");
    if (!g->co) {
        try { g->co = nycoro::create(&entry, g); }
        catch (std::bad_alloc&) {
            raise("MemoryError", "cannot allocate a stack for generator '" + g->name + "' ("
                  + std::to_string(g_suspended) + " generators are suspended)");
        }
    }
    auto& f = NythonExecutor::flow();
    auto& H = E.handling_exc_;
    auto& HO = E.handling_obj_;
    auto& O = E.owner_stack_;
    auto& T = NythonExecutor::tracer().fn_stack;
    auto& PF = NythonExecutor::py_frames();
    // The resumer's state.
    Context* r_fast = f.fast_ctx;
    bool r_brk = f.brk_ok;
    int r_pend = f.pending;
    Value r_val = f.value;
    // round 82: the pending exception's string, kept only when there is one
    // (a string moved in and out at every resume cost the generators
    // benchmark 0.4%)
    std::string r_exc;
    if (r_pend == NythonExecutor::kPendExc) r_exc = std::move(f.exc);
    node_ptr r_last = NythonExecutor::last_stmt();
    Node* r_cur = NythonExecutor::cur_stmt();
    Gen* r_gen = t_cur;
    size_t h0 = H.size(), ho0 = HO.size(), o0 = O.size(), t0 = T.size(), pf0 = PF.size();
    bool tracing = NythonExecutor::trace_on() && !NythonExecutor::tracer().in_repr;
    bool first = true;
    for (;;) {
        // The generator's.
        f.fast_ctx = g->saved.fast_ctx;
        f.brk_ok = g->saved.brk_ok;
        f.pending = g->saved.pending;
        f.value = g->saved.value;
        if (g->saved.pending == NythonExecutor::kPendExc) f.exc = std::move(g->saved.exc);   // round 82
        if (g->saved.last) NythonExecutor::last_stmt() = g->saved.last;
        NythonExecutor::call_depth_ = rd + 1 + g->saved.rel_depth;
        H.insert(H.end(), g->saved.handling.begin(), g->saved.handling.end());
        HO.insert(HO.end(), g->saved.handling_obj.begin(), g->saved.handling_obj.end());
        g->saved.handling_obj.clear();
        O.insert(O.end(), g->saved.owners.begin(), g->saved.owners.end());
        // the generator's own frame, and those its body had running (round 77)
        PF.push_back({g->fn, r_cur, g->fc, g->fobj});
        if (g->saved.cur) NythonExecutor::cur_stmt() = g->saved.cur;
        size_t pf1 = PF.size();
        PF.insert(PF.end(), g->saved.frames.begin(), g->saved.frames.end());
        if (tracing) T.push_back(g->name);
        size_t t1 = T.size();
        T.insert(T.end(), g->saved.trace.begin(), g->saved.trace.end());
        t_cur = g;
        g->st = St::Running;
        if (first) { g->mode = m; g->yielded = false; first = false; }
        {
            NythonExecutor::ProfScope prof(&E, NythonExecutor::profiling_enabled() ? g->name : std::string());
            nycoro::resume(g->co);
        }
        // Back: keep the generator's state, put the resumer's back.
        g->saved.fast_ctx = f.fast_ctx;
        g->saved.brk_ok = f.brk_ok;
        g->saved.pending = f.pending;
        g->saved.value = f.value;
        if (f.pending == NythonExecutor::kPendExc) g->saved.exc = std::move(f.exc);   // round 82
        g->saved.last = NythonExecutor::last_stmt();
        g->saved.cur = NythonExecutor::cur_stmt();
        NythonExecutor::cur_stmt() = r_cur;
        g->saved.rel_depth = NythonExecutor::call_depth_ - (rd + 1);
        g->saved.handling.assign(H.size() > h0 ? H.begin() + (long)h0 : H.end(), H.end());
        H.resize(std::min(H.size(), h0));
        g->saved.handling_obj.assign(HO.size() > ho0 ? HO.begin() + (long)ho0 : HO.end(), HO.end());
        HO.resize(std::min(HO.size(), ho0));
        g->saved.frames.assign(PF.size() > pf1 ? PF.begin() + (long)pf1 : PF.end(), PF.end());
        // Its frame object (round 78): the record's (one made while it ran
        // is the generator's now), with the line and locals it paused at -
        // or its last ones, once the body has ended.
        if (PF.size() > pf0) g->fobj = PF[pf0].fobj;
        if (g->fobj) {
            if (g->fobj->gc_rc > 1) E.frameStore(g->fobj, g->saved.cur, g->fc);
            if (nycoro::done(g->co)) { nygc::decref(g->fobj); g->fobj = nullptr; }
        }
        PF.resize(std::min(PF.size(), pf0));
        g->saved.owners.assign(O.size() > o0 ? O.begin() + (long)o0 : O.end(), O.end());
        O.resize(std::min(O.size(), o0));
        g->saved.trace.assign(T.size() > t1 ? T.begin() + (long)t1 : T.end(), T.end());
        T.resize(std::min(T.size(), t0));
        f.fast_ctx = r_fast;
        f.brk_ok = r_brk;
        f.pending = r_pend;
        f.value = r_val;
        if (r_pend == NythonExecutor::kPendExc) f.exc = r_exc;   // round 82 (a copy: the loop may come round again)
        NythonExecutor::call_depth_ = rd;
        t_cur = r_gen;
        if (nycoro::done(g->co) || !nyconc::relay_requested()) break;
        // An async task blocked inside this body: leave through this stack
        // too, and come back in when the task runs again. The generator
        // stays Running meanwhile (nothing else may resume it).
        NythonExecutor::last_stmt() = r_last;
        nyconc::relay_park();
    }
    bool finished = nycoro::done(g->co);
    // An exception keeps the generator's statement as the last one run, so
    // an uncaught error reports where it was raised.
    if (!(finished && g->exc)) NythonExecutor::last_stmt() = r_last;
    if (!finished) {
        g->st = St::Suspended;
        list_add(g);
        return true;
    }
    std::exception_ptr ex = g->exc;
    g->exc = nullptr;
    finish(E, g);
    if (ex) std::rethrow_exception(ex);
    return false;
}

// ── Finishing ──────────────────────────────────────────────────────────────
void finish(NythonExecutor& E, Gen* g) {
    g->st = St::Done;
    switch (g->kind) {
    case Kind::Function:
        list_remove(g);
        if (g->fobj) { nyheap::Inst* fo = g->fobj; g->fobj = nullptr; nygc::decref(fo); }   // round 78
        if (g->co) {
            if (!nycoro::started(g->co) || nycoro::done(g->co)) { nycoro::destroy(g->co); g->co = nullptr; }
        }
        g->saved = Saved();
        g->delegate = NONE_VALUE;
        g->xfer = NONE_VALUE;
        if (g->fc_pinned) { g->fc_pinned = false; unpin(E, g->fc); }
        g->fc = nullptr;
        break;
    case Kind::GenExpr: {
        std::vector<Cursor> cs;
        cs.swap(g->cur);
        for (auto& c : cs) close_owned(E, c);
        if (g->cc) { Context* cc = g->cc; g->cc = nullptr; E.reapContext(cc); }
        if (g->outer_pinned) { g->outer_pinned = false; unpin(E, g->outer); }
        g->outer = nullptr;
        break;
    }
    case Kind::Native: {
        std::vector<Cursor> cs;
        cs.swap(g->src);
        for (auto& c : cs) close_owned(E, c);
        g->fnv = NONE_VALUE;
        break;
    }
    }
}

Gen* new_gen(NythonExecutor& E, Kind k, const std::string& name) {
    Gen* g = new Gen();
    g->E = &E;
    g->kind = k;
    g->name = name;
    g->serial = ++t_serial;
    g->creator = nycoro::thread_token();
    g->birth_depth = NythonExecutor::call_depth_;
    g_created++;
    return g;
}
Value wrap(NythonExecutor& E, Gen* g) {
    auto* o = new GenObject((Runnable*)E.runner, g);
    g->obj = o;
    return Value((Collectable*)o);
}

// ── Generator expressions ───────────────────────────────────────────────────
bool genexpr_next_(NythonExecutor& E, Gen* g, Value& out);
// round 88: a generator expression runs in a frame of its own, "<genexpr>"
// (its traceback entry, as CPython's)
bool genexpr_next(NythonExecutor& E, Gen* g, Value& out) {
    NythonExecutor::FrameGuard frame(g->comp, g->cc ? g->cc : E.global_ctx);
    try { return genexpr_next_(E, g, out); }
    catch (std::string& s) { if (s != "break" && s != "continue") E.tbUnwind(s); throw; }
}
bool genexpr_next_(NythonExecutor& E, Gen* g, Value& out) {
    auto* cn = g->comp;
    while (!g->cur.empty()) {
        size_t k = g->cur.size() - 1;
        Value item;
        if (!step(E, g->cur[k], item, g->cc)) {
            Cursor done = std::move(g->cur[k]);
            g->cur.pop_back();
            close_owned(E, done);
            continue;
        }
        auto& cl = cn->clauses[k];
        E.bindTarget(cl.target, item, g->cc);
        bool keep = true;
        for (auto& c : cl.conds) if (!E.isTruthy(E.evalNode(c, g->cc))) { keep = false; break; }
        if (!keep) continue;
        if (k + 1 < cn->clauses.size()) {
            Value iv = E.evalNode(cn->clauses[k + 1].iter, g->cc);
            Cursor nc;
            open(E, iv, g->cc, nc, false, cn->py_src);   // round 86: the comprehension's rule
            g->cur.push_back(std::move(nc));
            continue;
        }
        out = E.evalNode(cn->elt, g->cc);
        return true;
    }
    return false;
}

// ── Native lazy iterators ──────────────────────────────────────────────────
// enumerate's next index (round 82: a machine int without binaryOp)
void enum_advance(NythonExecutor& E, Gen* g, Context* ctx) {
    int64_t i;
    if (g->idx.type == ValueType::INTEGER && bigint_fits_i64(g->idx.value.i, i) && i < INT64_MAX) g->idx = intValue(i + 1);
    else g->idx = E.binaryOp(NythonExecutor::OP_ADD, g->idx, intValue(1), ctx);
}
// round 82: `for i, x in enumerate(...)` / `for a, b, c in zip(x, y, z)` -
// what native_next makes a tuple of, its parts straight into `parts` (as
// many as the loop has targets: enumerate's 2, zip's one per source; the
// caller checked), so the loop binds them without the tuple
bool native_next_parts(NythonExecutor& E, Gen* g, Value* parts, Context* ctx) {
    if (g->op == Op::Enumerate) {
        Value v;
        if (!step(E, g->src[0], v, ctx)) return false;
        parts[0] = g->idx;
        parts[1] = std::move(v);
        enum_advance(E, g, ctx);
        return true;
    }
    // Op::Zip, as native_next
    for (size_t k = 0; k < g->src.size(); k++) {
        Value v;
        if (!step(E, g->src[k], v, ctx)) {
            if (g->strict) {
                std::string plural = k == 1 ? " " : "s 1-";
                if (k > 0)
                    raise("ValueError", "zip() argument " + std::to_string(k + 1) + " is shorter than argument" + plural + std::to_string(k));
                for (size_t j = 1; j < g->src.size(); j++) {
                    Value w;
                    if (step(E, g->src[j], w, ctx)) {
                        std::string pl = j == 1 ? " " : "s 1-";
                        raise("ValueError", "zip() argument " + std::to_string(j + 1) + " is longer than argument" + pl + std::to_string(j));
                    }
                }
            }
            return false;
        }
        parts[k] = std::move(v);
    }
    return true;
}
bool native_next(NythonExecutor& E, Gen* g, Value& out, Context* ctx) {
    switch (g->op) {
    case Op::Zip: {
        if (g->src.empty()) return false;
        std::vector<Value> row;
        row.reserve(g->src.size());
        for (size_t k = 0; k < g->src.size(); k++) {
            Value v;
            if (!step(E, g->src[k], v, ctx)) {
                // strict=True: every argument must end together (CPython's
                // zip_next messages, round 78)
                if (g->strict) {
                    std::string plural = k == 1 ? " " : "s 1-";
                    if (k > 0)
                        raise("ValueError", "zip() argument " + std::to_string(k + 1) + " is shorter than argument" + plural + std::to_string(k));
                    for (size_t j = 1; j < g->src.size(); j++) {
                        Value w;
                        if (step(E, g->src[j], w, ctx)) {
                            std::string pl = j == 1 ? " " : "s 1-";
                            raise("ValueError", "zip() argument " + std::to_string(j + 1) + " is longer than argument" + pl + std::to_string(j));
                        }
                    }
                }
                return false;
            }
            row.push_back(v);
        }
        out = E.makeListValue(row, true);
        return true;
    }
    case Op::Map: {
        std::vector<Value> a;
        a.reserve(g->src.size());
        for (auto& s : g->src) {
            Value v;
            if (!step(E, s, v, ctx)) return false;
            a.push_back(v);
        }
        out = E.callFunctionValue(g->fnv, a, ctx);
        return true;
    }
    case Op::Filter:
        for (;;) {
            Value v;
            if (!step(E, g->src[0], v, ctx)) return false;
            bool keep;
            if (g->fnv.type == ValueType::NONE) keep = E.isTruthy(v);
            else { std::vector<Value> a{v}; keep = E.isTruthy(E.callFunctionValue(g->fnv, a, ctx)); }
            if (keep) { out = v; return true; }
        }
    case Op::Enumerate: {
        Value v;
        if (!step(E, g->src[0], v, ctx)) return false;
        out = E.makeListValue({g->idx, v}, true);
        enum_advance(E, g, ctx);
        return true;
    }
    case Op::Iter:
        return step(E, g->src[0], out, ctx);
    case Op::CallIter: {
        // iter(fn, sentinel): fnv() until it equals the sentinel (idx)
        std::vector<Value> none;
        Value v = E.callFunctionValue(g->fnv, none, ctx);
        if (E.pyEquals(v, g->idx, ctx)) return false;
        out = v;
        return true;
    }
    case Op::Islice: {
        // CPython's islice_next: skip to the next wanted index, stop at `stop`
        // without reading past it.
        Cursor& s = g->src[0];
        Value v;
        while (g->cnt < g->nxt) {
            if (!step(E, s, v, ctx)) return false;
            g->cnt++;
        }
        if (g->stop != -1 && g->cnt >= g->stop) return false;
        if (!step(E, s, v, ctx)) return false;
        g->cnt++;
        int64_t old = g->nxt;
        g->nxt += g->step;
        if (g->nxt < old || (g->stop != -1 && g->nxt > g->stop)) g->nxt = g->stop;
        out = v;
        return true;
    }
    }
    return false;
}

// Advances a generator expression or native iterator, with the running
// guard and finishing (sources closed) on exhaustion or error.
bool machine_next(NythonExecutor& E, Gen* g, Value& out, Context* ctx) {
    if (g->st == St::Done) return false;
    if (g->st == St::Running) raise("ValueError", "generator already executing");
    g->st = St::Running;
    bool got;
    try {
        got = g->kind == Kind::GenExpr ? genexpr_next(E, g, out) : native_next(E, g, out, ctx);
    } catch (...) {
        // a dict (or set, round 81) iterator that saw it change size keeps
        // raising, as CPython's does (round 78); anything else is finished
        if (g->kind == Kind::Native && g->op == Op::Iter && g->src.size() == 1
            && (g->src[0].k == Cursor::DICT || (g->src[0].k == Cursor::VEC && g->src[0].c))
            && g->src[0].size0 == (size_t)-1) { g->st = St::Suspended; throw; }
        finish(E, g);
        throw;
    }
    if (!got) { finish(E, g); return false; }
    g->st = St::Suspended;
    return true;
}

// round 82: machine_next for native_next_parts (the same guard and finish)
bool machine_next_parts(NythonExecutor& E, Gen* g, Value* parts, Context* ctx) {
    if (g->st == St::Done) return false;
    if (g->st == St::Running) raise("ValueError", "generator already executing");
    g->st = St::Running;
    bool got;
    try { got = native_next_parts(E, g, parts, ctx); }
    catch (...) { finish(E, g); throw; }
    if (!got) { finish(E, g); return false; }
    g->st = St::Suspended;
    return true;
}

// Closes (and if need be force-unwinds) a suspended function generator
// nobody refers to any more; never raises.
void finalize(NythonExecutor& E, Gen* g) {
    if (g->kind != Kind::Function) { if (g->st != St::Done) finish(E, g); return; }
    if (g->st == St::Suspended) {
        try { close(E, g); }
        catch (std::string& s) { report_ignored(E, g, s); }
        catch (...) {}
    }
    for (int i = 0; i < 4 && g->st == St::Suspended; i++) {
        try { resume_function(E, g, Mode::Kill); } catch (...) {}
    }
    if (g->st == St::Suspended) {
        // It yields even while being unwound: give up on its stack.
        list_remove(g);
        nycoro::destroy(g->co);
        g->co = nullptr;
        finish(E, g);
    }
    if (g->st == St::Created) finish(E, g);
}

}  // namespace

// ── GenObject ───────────────────────────────────────────────────────────────
GenObject::GenObject(Runnable* r, Gen* gen) : Object(r, "__gen__", nython::kernel::Type::GENERATOR), g(gen) {
    (*container)["__gen__"] = Value(1);
}

GenObject::~GenObject() {
    Gen* gg = g;
    g = nullptr;
    if (!gg) return;
    gg->obj = nullptr;
    if (g_shutdown) {
        // The executor is gone or going: release memory only. A suspended
        // generator's stack is left as it is (its frames were never unwound).
        list_remove(gg);
        if (gg->co && (!nycoro::started(gg->co) || nycoro::done(gg->co))) nycoro::destroy(gg->co);
        gg->co = nullptr;
        gg->cur.clear();
        gg->src.clear();
        delete gg;
        return;
    }
    if (gg->st == St::Running) { gg->orphan = true; return; }
    if (gg->kind == Kind::Function && gg->st == St::Suspended) {
        if (gg->co && nycoro::owner(gg->co) == nycoro::thread_token()) {
            // Finish it at the next statement boundary, not here.
            t_pending_list.push_back(gg);
            t_pending = true;
        } else {
            // Another thread started it: that thread alone may resume it.
            list_remove(gg);
        }
        return;
    }
    if (gg->st != St::Done) {
        // Nothing of the language runs for these: drop the references.
        gg->cur.clear();
        gg->src.clear();
        if (gg->kind == Kind::Function) {
            if (gg->co) { nycoro::destroy(gg->co); gg->co = nullptr; }
            if (gg->fc_pinned && gg->E) { gg->fc_pinned = false; unpin(*gg->E, gg->fc); }
        } else if (gg->kind == Kind::GenExpr && gg->E) {
            if (gg->cc) { Context* cc = gg->cc; gg->cc = nullptr; gg->E->reapContext(cc); }
            if (gg->outer_pinned) { gg->outer_pinned = false; unpin(*gg->E, gg->outer); }
        }
    }
    delete gg;
}

namespace {
void visit_value(const Value& v, nython::gc::GcVisitFn visit, void* arg) {
    if (v.value.o) visit(v.value.o, arg);
}
void visit_cursor(const Cursor& c, nython::gc::GcVisitFn visit, void* arg) {
    visit_value(c.hold, visit, arg);
    visit_value(c.it, visit, arg);
    visit_value(c.stop_value, visit, arg);
    for (auto& v : c.v) visit_value(v, visit, arg);
}
// Whether this thread may resume (and so close) the generator.
bool closable_here(const Gen* g) {
    return g->co && nycoro::started(g->co) && nycoro::owner(g->co) == nycoro::thread_token();
}
}  // namespace

// A suspended generator's coroutine stack also holds references, which the
// collector cannot see: they look external, so whatever they reach stays
// alive (missing a reference never frees anything). A cycle is found when
// every reference into it is one of those it can see - the usual case:
// the generator's scope holds the object that holds the generator - and
// closing the generator (gc_finalize, PEP 442's order: before anything is
// cleared) unwinds the stack, after which the cycle is plain garbage.
void GenObject::gc_traverse(nython::gc::GcVisitFn visit, void* arg) {
    Object::gc_traverse(visit, arg);
    Gen* gg = g;
    if (!gg || gg->st == St::Running) return;
    // Another thread's suspended generator: only that thread may close it,
    // so it must not be found unreachable here.
    if (gg->kind == Kind::Function && gg->st == St::Suspended && !closable_here(gg)) return;
    if (gg->fc_pinned && gg->fc) visit(gg->fc, arg);
    if (gg->fobj) visit(gg->fobj, arg);   // round 78
    if (gg->outer_pinned && gg->outer) visit(gg->outer, arg);
    if (gg->cc) visit(gg->cc, arg);
    visit_value(gg->xfer, visit, arg);
    visit_value(gg->retval, visit, arg);
    visit_value(gg->saved.value, visit, arg);
    visit_value(gg->delegate, visit, arg);
    visit_value(gg->fnv, visit, arg);
    visit_value(gg->idx, visit, arg);
    for (auto& c : gg->cur) visit_cursor(c, visit, arg);
    for (auto& c : gg->src) visit_cursor(c, visit, arg);
}

bool GenObject::gc_has_finalizer() {
    return g && g->E && g->kind == Kind::Function && g->st == St::Suspended && closable_here(g);
}

void GenObject::gc_finalize() {
    if (gc_has_finalizer()) finalize(*g->E, g);   // never raises
}

std::string GenObject::toString() {
    // zip/map/filter/enumerate/islice/iter print as Python prints them
    // (`<zip object at 0x...>`); their type() stays "generator", since
    // Nython's dict is already the type "map".
    if (g && g->kind == Kind::Native) return "<" + g->name + " object at " + hex_ptr(this) + ">";
    return "<generator object " + (g ? g->name : std::string("?")) + " at " + hex_ptr(this) + ">";
}

// ── Creation ────────────────────────────────────────────────────────────────
Value make_function_gen(NythonExecutor& E, void* fn_node, Context* fc) {
    auto* fn = static_cast<FunctionNode*>(fn_node);
    Gen* g = new_gen(E, Kind::Function, fn->name);
    g->fn = fn;
    g->fc = fc;
    pin(fc);
    g->fc_pinned = true;
    if (!E.owner_stack_.empty()) g->saved.owners.push_back(E.owner_stack_.back());
    return wrap(E, g);
}

Value make_genexpr(NythonExecutor& E, const node_ptr& comp, Context* ctx) {
    auto* cn = static_cast<ComprehensionNode*>(comp.get());
    Gen* g = new_gen(E, Kind::GenExpr, "<genexpr>");
    g->comp = cn;
    g->comp_keep = comp;
    try {
        if (!cn->clauses.empty()) {
            // The first iterable is evaluated, and iter() applied to it, now,
            // in the enclosing scope (as in Python).
            uint64_t s0 = t_serial;
            Value itv = E.evalNode(cn->clauses[0].iter, ctx);
            Cursor c0;
            open(E, itv, ctx, c0, fresh(itv, cn->clauses[0].iter, NythonExecutor::call_depth_, s0), cn->py_src);   // round 86
            g->cur.push_back(std::move(c0));
        }
    } catch (...) {
        delete g;
        throw;
    }
    g->serial = ++t_serial;   // made after its first iterable
    g->outer = ctx;
    if (ctx && ctx != E.global_ctx) { pin(ctx); g->outer_pinned = true; }
    g->cc = new Context(E.runner, "<genexpr>", nullptr, nullptr, ctx);
    return wrap(E, g);
}

// ── Inside a generator body ─────────────────────────────────────────────────
Value yield_value(NythonExecutor& E, const Value& v) {
    (void)E;
    Gen* g = t_cur;
    if (!g || !g->co || nycoro::current() != g->co) raise("SyntaxError", "'yield' outside function");
    if (__builtin_expect(gen_traced(g), 0)) E.pyEvReturn(gen_frame_idx(), v);   // round 79: the yield's return event
    g->xfer = v;
    g->yielded = true;
    nycoro::suspend();
    return after_resume(g);
}

Value yield_from(NythonExecutor& E, const Value& src, Context* ctx) {
    Gen* g = t_cur;
    if (!g || !g->co || nycoro::current() != g->co) raise("SyntaxError", "'yield from' outside function");
    Cursor cu;
    open(E, src, ctx, cu);
    Value result = NONE_VALUE;
    g->delegate = src;
    Mode m = Mode::Next;
    Value in;
    std::string th;
    for (;;) {
        Value v;
        bool got = false;
        if (cu.k == Cursor::GEN && cu.g->kind == Kind::Function) {
            Gen* sub = cu.g;
            if (sub->st == St::Running) raise("ValueError", "generator already executing");
            if (m == Mode::Throw) {
                if (sub->st == St::Done || sub->st == St::Created) {
                    if (sub->st == St::Created) finish(E, sub);
                    g->delegate = NONE_VALUE;
                    throw th;
                }
                sub->thrown = th;
                got = resume_function(E, sub, Mode::Throw);
            } else if (sub->st == St::Done) {
                got = false;
            } else {
                if (m == Mode::Send) sub->xfer = in;
                got = resume_function(E, sub, m);
            }
            if (got) { v = sub->xfer; sub->xfer = NONE_VALUE; }
            else { result = sub->retval; sub->retval = NONE_VALUE; }
        } else if (m == Mode::Throw) {
            // A plain iterator: its own throw(), if it has one.
            if (cu.k == Cursor::INST && E.instanceHasMethod(cu.it, "throw")) {
                std::vector<Value> a{E.exceptionObject(th)};
                try { v = E.callMethod(cu.it, "throw", a, ctx); got = true; }
                catch (std::string& s) {
                    if (!is_exc(E, s, "StopIteration")) throw;
                    E.forgetRaised(s, false);   // round 85
                    got = false;
                }
            } else {
                if (cu.k == Cursor::GEN) close_owned(E, cu);
                g->delegate = NONE_VALUE;
                throw th;
            }
        } else if (m == Mode::Send && cu.k == Cursor::INST && E.instanceHasMethod(cu.it, "send")) {
            std::vector<Value> a{in};
            try { v = E.callMethod(cu.it, "send", a, ctx); got = true; }
            catch (std::string& s) {
                if (!is_exc(E, s, "StopIteration")) throw;
                E.forgetRaised(s, false);   // round 85
                got = false;
            }
        } else if (m == Mode::Send && !(cu.k == Cursor::GEN && cu.g && cu.g->kind == Kind::GenExpr)) {
            // round 87: a value sent through `yield from` to an iterator
            // with no send() - CPython's AttributeError (the value was
            // dropped and the iterator stepped); a generator expression
            // takes it as next() does
            Value itv = cu.it;
            if (cu.k != Cursor::INST) { std::vector<Value> a{src}; itv = E.callBuiltin("iter", a, ctx); }
            Value t = E.typeObjectOf(itv), n;
            std::string tn = E.getAttrValue(t, "__name__", ctx, n) && E.isStringValue(n) ? E.getStringValue(n) : E.typeNameOf(itv);
            g->delegate = NONE_VALUE;
            raise("AttributeError", "'" + tn + "' object has no attribute 'send'");
        } else {
            got = step(E, cu, v, ctx);
            if (!got && cu.k == Cursor::END) result = cu.stop_value;
        }
        if (!got) {
            g->delegate = NONE_VALUE;
            return result;
        }
        // Pass the value up, and what comes back down.
        if (__builtin_expect(gen_traced(g), 0)) E.pyEvReturn(gen_frame_idx(), v);   // round 79
        g->xfer = v;
        g->yielded = true;
        nycoro::suspend();
        if (__builtin_expect(gen_traced(g), 0) && g->mode != Mode::Kill) E.pyEvCall(gen_frame_idx());
        m = g->mode;
        in = NONE_VALUE;
        if (m == Mode::Send) { in = g->xfer; g->xfer = NONE_VALUE; if (in.type == ValueType::NONE) m = Mode::Next; }
        if (m == Mode::Throw) {
            th.clear();
            th.swap(g->thrown);
            if (is_exc(E, th, "GeneratorExit")) m = Mode::Close;
        }
        if (m == Mode::Close) {
            // The subiterator is closed first, then GeneratorExit is raised
            // here (PEP 380).
            g->delegate = NONE_VALUE;
            if (cu.k == Cursor::GEN && cu.g) close(E, cu.g);
            else if (cu.k == Cursor::INST && E.instanceHasMethod(cu.it, "close")) {
                std::vector<Value> none;
                E.callMethod(cu.it, "close", none, ctx);
            }
            throw std::string("__exc__:GeneratorExit:");
        }
        if (m == Mode::Kill) { g->delegate = NONE_VALUE; throw GenKill(); }
    }
}

// ── Protocol ────────────────────────────────────────────────────────────────
bool next(NythonExecutor& E, Gen* g, Value& out, Context* ctx) {
    if (g->kind != Kind::Function) return machine_next(E, g, out, ctx);
    if (g->st == St::Done) return false;
    if (g->st == St::Running) raise("ValueError", "generator already executing");
    if (!resume_function(E, g, Mode::Next)) return false;
    out = g->xfer;
    g->xfer = NONE_VALUE;
    return true;
}

Value next_or_raise(NythonExecutor& E, Gen* g, Context* ctx) {
    Value v;
    if (next(E, g, v, ctx)) return v;
    Value rv = g->retval;
    g->retval = NONE_VALUE;
    raise_stop(E, rv, ctx);
}

void drain(NythonExecutor& E, Gen* g, std::vector<Value>& out, Context* ctx) {
    Value v;
    while (next(E, g, v, ctx)) out.push_back(v);
}

bool contains(NythonExecutor& E, Gen* g, const Value& x, Context* ctx) {
    Value v;
    while (next(E, g, v, ctx)) if (E.pyEquals(x, v, ctx)) return true;
    return false;
}

void close(NythonExecutor& E, Gen* g) {
    if (g->st == St::Done) return;
    if (g->st == St::Running) raise("ValueError", "generator already executing");
    if (g->kind != Kind::Function || g->st == St::Created) { finish(E, g); return; }
    bool yielded;
    try {
        yielded = resume_function(E, g, Mode::Close);
    } catch (std::string& s) {
        // its traceback's frames go with it (round 78)
        if (is_exc(E, s, "GeneratorExit") || is_exc(E, s, "StopIteration")) { NythonExecutor::tbDropFrames(); E.forgetRaised(s, false); return; }   // round 85
        throw;
    }
    if (yielded) raise("RuntimeError", "generator ignored GeneratorExit");
}

// Python's name of the generator's type (round 77): "generator" for a
// generator function's or a generator expression's, the lazy builtin's own
// for the others (zip, map, filter, enumerate, islice, list_iterator ...).
std::string type_name(const Gen* g) { return g && g->kind == Kind::Native ? g->name : std::string("generator"); }

bool method(NythonExecutor& E, const Value& obj, const std::string& name, std::vector<Value>& args,
            Context* ctx, Value& out) {
    Gen* g = gen_of(obj);
    if (!g) return false;
    if (name == "__next__" || name == "next") {
        out = next_or_raise(E, g, ctx);
        return true;
    }
    if (name == "__iter__") { out = obj; return true; }
    // A lazy zip/map/filter/enumerate/islice/iter is an iterator, not a
    // generator: no send or throw (Python's AttributeError). send() used to
    // behave as next().
    if (g->kind == Kind::Native && (name == "send" || name == "throw"))
        raise("AttributeError", "'" + g->name + "' object has no attribute '" + name + "'");
    if (name == "send") {
        if (args.size() != 1) raise("TypeError", "generator.send() takes exactly one argument (" + std::to_string(args.size()) + " given)");
        const Value& v = args[0];
        bool is_none = v.type == ValueType::NONE;
        if (g->st == St::Created && !is_none) raise("TypeError", "can't send non-None value to a just-started generator");
        if (g->kind != Kind::Function || is_none) { out = next_or_raise(E, g, ctx); return true; }
        if (g->st == St::Done) raise_stop(E, NONE_VALUE, ctx);
        if (g->st == St::Running) raise("ValueError", "generator already executing");
        g->xfer = v;
        if (resume_function(E, g, Mode::Send)) { out = g->xfer; g->xfer = NONE_VALUE; return true; }
        Value rv = g->retval;
        g->retval = NONE_VALUE;
        raise_stop(E, rv, ctx);
    }
    if (name == "throw") {
        if (args.empty()) raise("TypeError", "throw expected at least 1 argument, got 0");
        if (args.size() > 3) raise("TypeError", "throw expected at most 3 arguments, got " + std::to_string(args.size()));
        // throw(type[, value[, tb]]) as Python normalizes it (round 77): a
        // value that is an instance of type is raised itself, None makes
        // type(), a tuple type(*value), anything else type(value); an
        // instance takes no separate value.
        Value tv = args[0];
        std::vector<Value> cargs;
        bool is_cls = tv.type == ValueType::USERDATA && tv.value.p && E.fnTag(E.func_names, tv.value.p).rfind("__class__:", 0) == 0;
        if (args.size() > 1 && args[1].type != ValueType::NONE) {
            const Value& val = args[1];
            if (is_cls) {
                std::string cn = E.fnTag(E.func_names, tv.value.p).substr(10);
                if (E.isInstanceValue(val) && E.classDerivesFrom(E.instanceClassName(val), cn)) tv = val;
                else if (Container* tc = E.contOf(val); tc && E.isTupleCont(tc)) cargs = E.listItems(val);
                else cargs.push_back(val);
            } else if (E.isInstanceValue(tv)) {
                raise("TypeError", "instance exception may not have a separate value");
            } else {
                cargs.push_back(val);
            }
        }
        std::string th = exc_string_for(E, tv, cargs, ctx ? ctx : E.global_ctx);
        if (g->st == St::Running) raise("ValueError", "generator already executing");
        if (g->kind != Kind::Function || g->st != St::Suspended) {
            // Not paused at a yield: the exception is raised straight away
            // and the generator is finished (Python's behaviour for one not
            // yet started, or already done).
            if (g->st != St::Done) finish(E, g);
            throw th;
        }
        g->thrown = th;
        if (resume_function(E, g, Mode::Throw)) { out = g->xfer; g->xfer = NONE_VALUE; return true; }
        Value rv = g->retval;
        g->retval = NONE_VALUE;
        raise_stop(E, rv, ctx);
    }
    if (name == "close") { close(E, g); out = NONE_VALUE; return true; }
    return false;
}

// ── Builtins ────────────────────────────────────────────────────────────────
namespace {
// Whether argument i of the builtin call being made is a temporary the
// call's own argument expressions made (evalCall's callBuiltinTemps).
bool owns_arg(uint32_t mask, size_t i) { return i < 32 && (mask >> i) & 1u; }

Value make_native(NythonExecutor& E, Op op, const char* name) {
    Gen* g = new_gen(E, Kind::Native, name);
    g->op = op;
    return wrap(E, g);
}

int64_t islice_int(NythonExecutor& E, const Value& v, bool& none, const char* what) {
    none = v.type == ValueType::NONE;
    if (none) return -1;
    NythonExecutor::Num n;
    if (!NythonExecutor::asNum(v, n) || n.k != 1 || n.i < 0) {
        (void)E;
        raise("ValueError", std::string(what));
    }
    return n.i;
}
}  // namespace

bool consumes(const std::string& name) {
    static const std::unordered_map<std::string, int> names = {
        {"any", 1}, {"all", 1}, {"sum", 1}, {"min", 1}, {"max", 1}, {"sorted", 1}, {"list", 1},
        {"tuple", 1}, {"set", 1}, {"frozenset", 1}, {"dict", 1}, {"next", 1}, {"take", 1},
        {"reversed", 1},
    };
    return names.count(name) > 0;
}

bool iterator_object(NythonExecutor& E, const Value& v) {
    return E.isInstanceValue(v) && E.instanceHasMethod(v, "__next__");
}

bool builtin(NythonExecutor& E, const std::string& name, std::vector<Value>& args, Context* ctx, Value& out) {
    const uint32_t fresh_mask = t_fresh_args;   // taken: nested builtins must not see it
    t_fresh_args = 0;
    auto kwv = [&](const char* k) -> const Value* {
        if (!E.cur_kwargs_) return nullptr;
        auto it = E.cur_kwargs_->find(k);
        return it == E.cur_kwargs_->end() ? nullptr : &it->second;
    };
    if (name == "islice") {
        if (args.size() < 2 || args.size() > 4) raise("TypeError", "islice expected 2 to 4 arguments, got " + std::to_string(args.size()));
        E.cur_kwargs_ = nullptr;
        const char* msg_idx = "Stop argument for islice() must be None or an integer: 0 <= x <= sys.maxsize.";
        const char* msg_ss = "Indices for islice() must be None or an integer: 0 <= x <= sys.maxsize.";
        int64_t start = 0, stop = -1, stp = 1;
        bool none = false;
        if (args.size() == 2) {
            stop = islice_int(E, args[1], none, msg_idx);
            if (none) stop = -1;
        } else {
            start = islice_int(E, args[1], none, msg_ss);
            if (none) start = 0;
            stop = islice_int(E, args[2], none, msg_ss);
            if (none) stop = -1;
            if (args.size() == 4) {
                bool snone = false;
                int64_t s = 0;
                if (args[3].type != ValueType::NONE) {
                    NythonExecutor::Num n;
                    if (!NythonExecutor::asNum(args[3], n) || n.k != 1 || n.i <= 0)
                        raise("ValueError", "Step for islice() must be a positive integer or None.");
                    s = n.i;
                } else snone = true;
                stp = snone ? 1 : s;
            }
        }
        Value res = make_native(E, Op::Islice, "islice");
        Gen* g = gen_of(res);
        g->src.emplace_back();
        open(E, args[0], ctx, g->src.back(), owns_arg(fresh_mask, 0));
        g->nxt = start;
        g->stop = stop;
        g->step = stp;
        out = res;
        return true;
    }
    if (name == "take") {
        // take(n, iterable): the first n values as a list (the itertools
        // recipe; the iterator is left just after them).
        if (args.size() != 2) raise("TypeError", "take() takes exactly 2 arguments (" + std::to_string(args.size()) + " given)");
        NythonExecutor::Num n;
        if (!NythonExecutor::asNum(args[0], n) || n.k != 1) raise("TypeError", "take(): n must be an integer");
        Cursor cu;
        open(E, args[1], ctx, cu);
        std::vector<Value> items;
        Value v;
        for (int64_t i = 0; i < n.i && step(E, cu, v, ctx); i++) items.push_back(v);
        out = E.makeListValue(items);
        return true;
    }
    // The rest only when a generator is involved.
    if (name == "iter" && args.size() == 1 && is_gen(args[0])) { out = args[0]; return true; }
    if (name == "next" && !args.empty() && is_gen(args[0])) {
        Gen* g = gen_of(args[0]);
        if (args.size() >= 2) {
            Value v;
            if (next(E, g, v, ctx)) out = v;
            else { g->retval = NONE_VALUE; out = args[1]; }
            return true;
        }
        out = next_or_raise(E, g, ctx);
        return true;
    }
    if ((name == "any" || name == "all") && args.size() == 1 && is_gen(args[0])) {
        bool want_any = name == "any";
        Gen* g = gen_of(args[0]);
        Value v;
        while (next(E, g, v, ctx)) {
            bool t = E.isTruthy(v);
            if (want_any && t) { out = Value(true); return true; }
            if (!want_any && !t) { out = Value(false); return true; }
        }
        out = Value(!want_any);
        return true;
    }
    if (name == "zip" || name == "map" || name == "filter" || name == "enumerate") {
        // Lazy over every iterable, as Python's (round 78: over lists they
        // returned lists; only a generator or an iterator object made them
        // lazy).
        if (name == "zip") {
            const Value* sv = kwv("strict");
            bool strict = sv && E.isTruthy(*sv);
            E.cur_kwargs_ = nullptr;
            Value res = make_native(E, Op::Zip, "zip");
            Gen* g = gen_of(res);
            g->src.resize(args.size());
            for (size_t i = 0; i < args.size(); i++) open(E, args[i], ctx, g->src[i], owns_arg(fresh_mask, i));
            g->strict = strict;
            out = res;
            return true;
        }
        if (name == "enumerate" && args.empty()) {
            if (const Value* it = kwv("iterable")) args.push_back(*it);
            else raise("TypeError", "enumerate() missing required argument 'iterable'");
        }
        if (name == "map") {
            E.cur_kwargs_ = nullptr;
            if (args.size() < 2) raise("TypeError", "map() must have at least two arguments.");
            Value res = make_native(E, Op::Map, "map");
            Gen* g = gen_of(res);
            g->fnv = args[0];
            g->src.resize(args.size() - 1);
            for (size_t i = 1; i < args.size(); i++) open(E, args[i], ctx, g->src[i - 1], owns_arg(fresh_mask, i));
            out = res;
            return true;
        }
        if (name == "filter") {
            E.cur_kwargs_ = nullptr;
            if (args.size() != 2) raise("TypeError", "filter expected 2 arguments, got " + std::to_string(args.size()));
            Value res = make_native(E, Op::Filter, "filter");
            Gen* g = gen_of(res);
            g->fnv = args[0];
            g->src.resize(1);
            open(E, args[1], ctx, g->src[0], owns_arg(fresh_mask, 1));
            out = res;
            return true;
        }
        // enumerate(g, start=0)
        const Value* sv = args.size() >= 2 ? &args[1] : kwv("start");
        Value start = sv ? *sv : intValue((int64_t)0);
        E.cur_kwargs_ = nullptr;
        Value res = make_native(E, Op::Enumerate, "enumerate");
        Gen* g = gen_of(res);
        g->idx = start;
        g->src.resize(1);
        open(E, args[0], ctx, g->src[0], owns_arg(fresh_mask, 0));
        out = res;
        return true;
    }
    return false;
}

// ── Ownership of temporaries ────────────────────────────────────────────────


bool fresh(const Value& v, const node_ptr& node, int depth, uint64_t s0) {
    Gen* g = gen_of(v);
    if (!g || g->serial <= s0 || !node || g->creator != nycoro::thread_token()) return false;
    if (node->type() == NodeType::CALL) return g->kind != Kind::GenExpr && g->birth_depth == depth + 1;
    if (node->type() == NodeType::COMPREHENSION) return g->kind == Kind::GenExpr && g->birth_depth == depth;
    return false;
}

bool fresh_implicit(const Value& v, int depth, uint64_t s0) {
    Gen* g = gen_of(v);
    return g && g->serial > s0 && g->kind == Kind::Function && g->birth_depth == depth
        && g->creator == nycoro::thread_token();
}

void close_temp(NythonExecutor& E, const Value& v) {
    Gen* g = gen_of(v);
    if (!g || g->st == St::Done || g->st == St::Running) return;
    try { close(E, g); }
    catch (std::string& s) { report_ignored(E, g, s, &v); }
    catch (...) {}
}

// ── A `for` over a generator ───────────────────────────────────────────────
Value for_loop(NythonExecutor& E, void* for_node, const Value& gv, Context* ctx, bool owned) {
    auto* fn = static_cast<ForNode*>(for_node);
    Gen* g = gen_of(gv);
    auto& lf = NythonExecutor::flow();
    bool broke = false, returning = false;
    Value result = NONE_VALUE;
    std::string var_name = fn->var->value();
    // as evalFor binds: a name declared `global` is the module's (round 78:
    // dicts, dict views and big ranges loop here now too)
    auto gref = [](const node_ptr& v) {
        return v && v->type() == NodeType::VARIABLE && static_cast<nython::node::VariableNode*>(v.get())->global_ref;
    };
    bool any_global = gref(fn->var);
    for (auto& u : fn->unpack_vars) any_global = any_global || gref(u);
    auto bindv = [&](const std::string& n, const Value& v) {
        if (any_global) {
            bool glob = n == var_name && gref(fn->var);
            for (auto& u : fn->unpack_vars) if (!glob && u->value() == n) glob = gref(u);
            if (glob) { E.moduleCtx(ctx)->defineByName(n, v); return; }
        }
        if (fn->rebinds) ctx->setByName(n, v); else ctx->defineByName(n, v);
    };
    auto bind_item = [&](const Value& elem) {
        if (fn->unpack_vars.empty()) { bindv(var_name, elem); return; }
        E.bindForItem(fn, var_name, elem, ctx, bindv);   // round 82: as Python unpacks, the count checked
    };
    // round 82: enumerate / zip with as many targets as each row has
    // values: the targets bound from the parts, no tuple made per step
    // (NY_ASTSPEC=0: the tuple, as before)
    const size_t nt = fn->unpack_vars.size() + 1;
    const bool by_parts = NythonExecutor::astSpecOn() && nt >= 2 && nt <= 8 && g->kind == Kind::Native
        && ((g->op == Op::Enumerate && nt == 2) || (g->op == Op::Zip && g->src.size() == nt));
    std::optional<std::array<Value, 8>> parts_store;   // made only for that loop
    if (by_parts) parts_store.emplace();
    Value* parts = by_parts ? parts_store->data() : nullptr;
    try {
        Value elem;
        for (bool head_first = true;; head_first = false) {
            // sys.settrace (round 79): the header's line again before each
            // next item (NY_PYT_HEAD)
            if (__builtin_expect(nytrace::t_hooks & nytrace::TRACE, 0) && !head_first) E.pyEvLineAt(fn, true);
            if (by_parts) {
                if (!machine_next_parts(E, g, parts, ctx)) break;
                bindv(var_name, parts[0]);
                for (size_t ui = 1; ui < nt; ui++) bindv(fn->unpack_vars[ui - 1]->value(), parts[ui]);
            } else {
                if (!next(E, g, elem, ctx)) break;
                bind_item(elem);
            }
            try { NythonExecutor::LoopBody _lb(lf); result = E.evalNode(fn->body, ctx); }
            catch (std::string& flow) {
                if (flow == "break") { broke = true; break; }
                if (flow == "continue") continue;
                throw;
            }
            if (lf.pending) {
                if (lf.pending == 1 || lf.pending == NythonExecutor::kPendExc) { returning = true; break; }   // round 82: an exception too
                int p = lf.pending;
                lf.pending = 0;
                if (p == 2) { broke = true; break; }
                continue;
            }
        }
    } catch (...) {
        if (owned) close_temp(E, gv);
        throw;
    }
    if (owned) close_temp(E, gv);
    if (returning) return result;
    if (!broke && fn->else_branch) result = E.evalNode(fn->else_branch, ctx);
    return result;
}

Value unpack_list(NythonExecutor& E, const Value& v, int n, Context* ctx) {
    Gen* g = gen_of(v);
    std::vector<Value> items;
    if (!g) return v;
    Value x;
    if (n < 0) {
        drain(E, g, items, ctx);
        // a starred target list of k others: at least k values (round 77)
        if (n <= -3 && (int)items.size() < -n - 3)
            raise("ValueError", "not enough values to unpack (expected at least " + std::to_string(-n - 3) + ", got " + std::to_string(items.size()) + ")");
    } else {
        while ((int)items.size() <= n && next(E, g, x, ctx)) items.push_back(x);
        if ((int)items.size() > n) raise("ValueError", "too many values to unpack (expected " + std::to_string(n) + ")");
        if ((int)items.size() < n)
            raise("ValueError", "not enough values to unpack (expected " + std::to_string(n) + ", got " + std::to_string(items.size()) + ")");
    }
    return E.makeListValue(items);
}

bool contains_iter(NythonExecutor& E, const Value& v, const Value& x, Context* ctx) {
    Cursor cu;
    open(E, v, ctx, cu);
    Value item;
    while (step(E, cu, item, ctx)) if (E.pyEquals(x, item, ctx)) return true;
    return false;
}

Value make_iter(NythonExecutor& E, const Value& v, Context* ctx) {
    if (is_gen(v)) return v;
    Cursor cu;
    open(E, v, ctx, cu);
    if (cu.k == Cursor::GEN) return cu.hold;   // __iter__ returned a generator
    if (cu.k == Cursor::INST && E.isInstanceValue(cu.it)) return cu.it;
    // named as Python names it: list_iterator, str_iterator, ... (round 77)
    std::string name;
    if (cu.k == Cursor::RANGE && E.isInstanceValue(v)) name = "range_iterator";        // round 78
    else if (cu.k == Cursor::DICT) name = nyrt::dict_iter_name(cu.dk, false);         // round 78
    else {
        std::string py, legacy;
        std::string tn = E.typeObjectNames(E.typeObjectOf(v), py, legacy) ? py : std::string();
        bool ascii = true;
        if (tn == "str") for (unsigned char ch : E.getStringValue(v)) if (ch >= 0x80) { ascii = false; break; }
        name = nyrt::iterator_type_for(tn, ascii);
    }
    Value res = make_native(E, Op::Iter, "iterator");
    gen_of(res)->name = name;
    gen_of(res)->src.push_back(std::move(cu));
    return res;
}

// ── Round 78: range and dict-view iterators, reversed() ─────────────────────
Value make_range_iter(NythonExecutor& E, int64_t first, int64_t step, int64_t n) {
    Value res = make_native(E, Op::Iter, "range_iterator");
    Cursor cu;
    cu.k = Cursor::RANGE; cu.first = first; cu.st = step; cu.n = n < 0 ? 0 : n;
    gen_of(res)->src.push_back(std::move(cu));
    return res;
}

Value make_dict_iter(NythonExecutor& E, const Value& dict, int kind, bool rev) {
    Container* c = E.contOf(dict);
    if (!c || NythonExecutor::seqLen(c) >= 0 || is_gen(dict)) raise("TypeError", "a dict is required");
    Value res = make_native(E, Op::Iter, nyrt::dict_iter_name(kind, rev));
    Cursor cu;
    cu.hold = dict;
    open_dict(cu, c, (uint8_t)kind, rev);
    gen_of(res)->src.push_back(std::move(cu));
    return res;
}

bool make_reversed(NythonExecutor& E, const Value& v, Context* ctx, Value& out) {
    if (is_gen(v)) return false;
    Cursor cu;
    cu.hold = v;
    const char* name = "reversed";
    if (Container* c = E.contOf(v)) {
        int64_t n = NythonExecutor::seqLen(c);
        if (n < 0) {   // a dict: its keys, last first (3.8+)
            open_dict(cu, c, 0, true);
            name = "dict_reversekeyiterator";
        } else if (NythonExecutor::isSetCont(c)) {
            raise("TypeError", std::string("'") + (NythonExecutor::isFrozenCont(c) ? "frozenset" : "set") + "' object is not reversible");
        } else {
            cu.k = Cursor::REVSEQ; cu.c = c; cu.i = n - 1;
            if (!NythonExecutor::isTupleCont(c)) name = "list_reverseiterator";
        }
    } else if (E.isStringValue(v) || E.isBytesValue(v)) {
        cu.k = Cursor::VEC;
        cu.v = E.iterItems(v, ctx);
        std::reverse(cu.v.begin(), cu.v.end());
    } else {
        return false;
    }
    Value res = make_native(E, Op::Iter, name);
    gen_of(res)->src.push_back(std::move(cu));
    out = res;
    return true;
}

Value make_vec_iter(NythonExecutor& E, std::vector<Value> items, const char* name) {
    Value res = make_native(E, Op::Iter, name);
    Cursor cu;
    cu.k = Cursor::VEC; cu.v = std::move(items);
    gen_of(res)->src.push_back(std::move(cu));
    return res;
}

bool attr(NythonExecutor& E, const Value& obj, const std::string& name, Value& out) {
    Gen* g = gen_of(obj);
    if (!g || g->kind == Kind::Native) return false;      // a zip/map object has none of these
    if (name.size() < 7 || (name[0] != '_' && name[0] != 'g')) return false;
    bool fn = g->kind == Kind::Function && g->fn;
    if (name == "__name__") { out = E.makeStringValue(g->name); return true; }
    if (name == "__qualname__") {
        out = E.makeStringValue(fn && !g->fn->qualname.empty() ? g->fn->qualname : g->name);
        return true;
    }
    if (name == "gi_running") { out = Value(g->st == St::Running); return true; }
    if (name == "gi_suspended") { out = Value(g->st == St::Suspended); return true; }
    if (name == "gi_yieldfrom") {
        out = g->st == St::Suspended && g->kind == Kind::Function && g->delegate.type != ValueType::NONE
              && g->delegate.type != ValueType::UNDEFINED ? g->delegate : NONE_VALUE;
        return true;
    }
    // (round 86) gi_frame and gi_code are audited (object.__getattr__), as
    // CPython's generator getters - not when the prelude reads them
    if (nyrt::audit_on() && (name == "gi_frame" || name == "gi_code")) {
        Context* actx = E.auditCtx();
        if (!E.preludeCaller(actx)) E.auditEvent("object.__getattr__", {obj, E.makeStringValue(name)}, actx);
    }
    if (name == "gi_frame") {
        // None once it has finished; else a frame whose f_lineno is the
        // statement it is paused at (the def line before it starts)
        if (g->st == St::Done) { out = NONE_VALUE; return true; }
        // A generator function's: its real frame object (round 78) - the
        // running record's, or the one it keeps while suspended, with the
        // locals it paused at (its arguments before it starts).
        if (fn) {
            if (g->st == St::Running) {
                auto& PF = NythonExecutor::py_frames();
                for (size_t i = PF.size(); i-- > 0;)
                    if (PF[i].code == (Node*)g->fn && PF[i].ctx == g->fc) { out = E.frameObject(i, E.frameWhere(i)); return true; }
            }
            int64_t def_line = g->fn->first_line ? (int64_t)g->fn->first_line : (int64_t)g->fn->token().line();
            Node* at = g->st == St::Suspended ? g->saved.cur : nullptr;
            if (!g->fobj) {
                Value fo = E.newFrameObject(g->fn, g->fc, at, def_line);
                if (!E.isInstanceVal(fo)) { out = NONE_VALUE; return true; }
                g->fobj = static_cast<nyheap::Inst*>(fo.value.o);
                nygc::incref(g->fobj);
            } else E.frameStore(g->fobj, at, g->fc, def_line);   // where it is paused now
            out = NythonExecutor::instValue(g->fobj);
            return true;
        }
        Node* code = fn ? (Node*)g->fn : (Node*)g->comp;
        Node* where = g->st == St::Suspended && g->saved.cur ? g->saved.cur
                    : g->st == St::Running ? NythonExecutor::cur_stmt() : nullptr;
        int64_t line = where ? (int64_t)where->token().line()
                     : fn && g->fn->first_line ? (int64_t)g->fn->first_line : code ? (int64_t)code->token().line() : 0;
        std::string file = code ? code->token().fileName() : std::string();
        Value fr = E.global_ctx->getByName("_NyFrame");
        std::vector<Value> a{E.makeStringValue(file), intValue(line), E.makeStringValue(g->name),
                             E.makeStringValue(E.frameModule(g->fc ? g->fc : g->outer))};
        out = E.callFunctionValue(fr, a, E.global_ctx);
        return true;
    }
    if (name == "gi_code") {
        // the generator function's __code__ (a generator expression's has
        // only its name and place)
        if (fn) {
            Value info = E.fnInfoOf(g->fn, nullptr, g->fc);
            std::vector<Value> a{info};
            out = E.callFunctionValue(E.global_ctx->getByName("_NyFuncCode"), a, E.global_ctx);
        } else {
            Node* code = (Node*)g->comp;
            std::vector<Value> a{E.makeStringValue(code ? code->token().fileName() : std::string()), E.makeStringValue(g->name)};
            if (code) {   // round 88: its positions (the VM's compiler's code for it, _ny_code_lt)
                E.noteCodeNode(code);
                a.push_back(intValue((int64_t)(uintptr_t)code));
                a.push_back(intValue((int64_t)code->tok().line()));
            }
            out = E.callFunctionValue(E.global_ctx->getByName("_NyCodeInfo"), a, E.global_ctx);
        }
        return true;
    }
    return false;
}

Value make_callable_iter(NythonExecutor& E, const Value& fn, const Value& sentinel) {
    Value res = make_native(E, Op::CallIter, "callable_iterator");
    Gen* g = gen_of(res);
    g->fnv = fn;
    g->idx = sentinel;
    return res;
}

// ── Contexts ───────────────────────────────────────────────────────────────
// Nothing is deferred any more: a pinned context is kept alive by the
// generator's own reference (pin). g_pinned stays 0, so reapContext never
// asks.
bool defer_reap(Context* c) {
    (void)c;
    return false;
}

// ── Finalization ────────────────────────────────────────────────────────────
void run_pending(NythonExecutor& E) {
    t_pending = false;
    std::vector<Gen*> todo;
    todo.swap(t_pending_list);
    for (Gen* g : todo) {
        finalize(E, g);
        delete g;
    }
}

void close_all(NythonExecutor& E) {
    if (t_pending) run_pending(E);
    uint64_t me = nycoro::thread_token();
    // Oldest first: module-level generators go in the order they were made,
    // as CPython clears a module's names in definition order.
    for (int guard = 0; guard < 1000000; guard++) {
        Gen* victim = nullptr;
        for (Gen* g = g_list_head; g; g = g->lnext)
            if (g->co && nycoro::owner(g->co) == me && g->st == St::Suspended) { victim = g; break; }
        if (!victim) break;
        finalize(E, victim);
        if (victim->st == St::Suspended) list_remove(victim);   // cannot happen; never loop on it
    }
}

void shutdown() { g_shutdown = true; }

Gen*& running() { return t_cur; }

// ── Deep calls inside a generator ──────────────────────────────────────────
namespace {
struct Extension {
    NythonExecutor* E = nullptr;
    const node_ptr* call = nullptr;   // evalCall(call, ctx), or
    FunctionNode* fn = nullptr;       // runFunctionBody(fn, fc)
    Context* ctx = nullptr;
    Value result;
    std::exception_ptr exc;
};
void extension_entry(void* p) {
    auto* x = (Extension*)p;
    try {
        if (x->call) x->result = x->E->evalCall(*x->call, x->ctx);
        else x->result = x->E->runFunctionBody(x->fn, x->ctx);
    } catch (...) {
        x->exc = std::current_exception();
    }
}
Value run_extension(Extension& x) {
    nycoro::Coro* co = nullptr;
    try { co = nycoro::create(&extension_entry, &x); }
    catch (std::bad_alloc&) {
        raise("RecursionError", "maximum recursion depth exceeded in a generator (no stack left to extend it)");
    }
    // A plain nested call: runs to the end, never suspends (a yield inside
    // it belongs to another generator, which has a coroutine of its own).
    nycoro::resume(co);
    // ...except an async task blocking in it: leave through it (relay).
    while (!nycoro::done(co) && nyconc::relay_requested()) {
        nyconc::relay_park();
        nycoro::resume(co);
    }
    bool finished = nycoro::done(co);
    if (finished) nycoro::destroy(co);
    if (!finished) raise("RuntimeError", "internal error: a call on an extension stack suspended");
    if (x.exc) std::rethrow_exception(x.exc);
    return x.result;
}
}  // namespace

Value call_on_new_stack(NythonExecutor& E, const node_ptr& call_node, Context* ctx) {
    Extension x;
    x.E = &E; x.call = &call_node; x.ctx = ctx;
    return run_extension(x);
}

Value body_on_new_stack(NythonExecutor& E, void* fn_node, Context* fc) {
    Extension x;
    x.E = &E; x.fn = static_cast<FunctionNode*>(fn_node); x.ctx = fc;
    return run_extension(x);
}

Stats stats() {
    Stats s;
    s.live_suspended = g_suspended;
    s.created = g_created;
    s.coroutines = nycoro::stats().live;
    return s;
}

}  // namespace nygen
