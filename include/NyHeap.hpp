#pragma once
// NyHeap.hpp - the interpreter's reference-counted heap payloads.
//
// A string, a function, a bound method and an instance are USERDATA values:
// `value.p` points at an identity the executor's side tables are keyed by
// (func_names, instance_to_class, closure_contexts, string_ptrs_...), and
// `value.o` at the object below that owns it (NyGC.hpp). The identity is a
// member of the owning object, so it stays valid exactly as long as the
// object does, and the object's destructor removes every side-table entry
// keyed by it: a new object allocated at the same address never inherits a
// dead one's metadata.
//
// The definitions that need the whole executor are in NyHeapImpl.hpp,
// included at the end of NythonExecutor.hpp.
#include <string>
#include "Collectable.hpp"
#include "Value.hpp"
#include "Context.hpp"
#include "NyGC.hpp"

struct NythonExecutor;
namespace nython::node { struct Node; }
namespace nypy { struct StrIndex; }   // NyStr.hpp (round 93)

namespace nyheap {

using nython::gc::Collectable;
using nython::gc::GcVisitFn;
using nython::kernel::Context;
using nython::kernel::Value;

// Whether an executor still exists: an object that outlives the executor
// that made it (a literal interned in an AST freed later) must not touch
// its side tables.
inline bool executor_alive(const NythonExecutor* e);
inline void executor_born(const NythonExecutor* e);
inline void executor_died(const NythonExecutor* e);

// A string: value.p == &s. Untracked (it refers to nothing).
struct Str final : Collectable {
    std::string s;
    NythonExecutor* E;
    // Round 93: what indexing this (immutable) text has learned - made by the
    // first len/index/slice/find of a long string, freed with it.
    nypy::StrIndex* ix = nullptr;
    Str(NythonExecutor* e, const std::string& x);
    Str(NythonExecutor* e, std::string&& x);
    ~Str() override;
};

// A bytes or bytearray value (round 77): value.p == &s, listed in the
// executor's bytes_ptrs_ (never in string_ptrs_ - it is not a str). A
// bytearray is the same object with `mut` set; it changes in place, so every
// reference sees the change. Untracked (it refers to nothing).
struct Bytes final : Collectable {
    std::string s;
    bool mut;
    // (round 84) buffer exports of a bytearray's storage (memoryview, the
    // engines' _ny_buf_export): while there are any, s must not change size
    // - BufferError - nor be reallocated (writes go in place).
    int64_t exports = 0;
    NythonExecutor* E;
    Bytes(NythonExecutor* e, std::string x, bool m);
    ~Bytes() override;
};

// A function or lambda: value.p == &id. Holds the scope it closes over and
// the default values evaluated when its def ran (fn_defaults_val_).
struct Func final : Collectable {
    int64_t id;
    NythonExecutor* E;
    Context* scope = nullptr;           // counted
    // Its FunctionNode / LambdaNode (round 81: what func_ast_nodes lists for
    // it, kept here too so a call needs no lookup). AST nodes live as long
    // as the program (the executor keeps every parsed tree).
    nython::node::Node* code = nullptr;
    Func(NythonExecutor* e, int64_t i);
    ~Func() override;
    void setScope(Context* c) {
        if (c) nygc::incref(c);
        Context* old = scope;
        scope = c;
        if (old) nygc::decref(old);
    }
    void gc_traverse(GcVisitFn visit, void* arg) override;
    void gc_clear() override;
};

// A builtin value's method read as a value (`f = xs.append`, an object-
// protocol member): value.p == &tag. Holds the receiver. These were kept
// for the life of the process, receivers included (round 76).
struct BMember final : Collectable {
    std::string tag;
    NythonExecutor* E;
    Value recv;                          // counted
    std::string name;
    uintptr_t key_id = 0;                // its bound_member_cache_ key
    BMember(NythonExecutor* e, const std::string& t);
    ~BMember() override;
    void gc_traverse(GcVisitFn visit, void* arg) override;
    void gc_clear() override;
};

// A method read off an instance as a value: value.p == &tag. Holds the
// function and the instance.
struct Bound final : Collectable {
    std::string tag;
    NythonExecutor* E;
    Value fn;                            // counted
    Value self;                          // counted
    void* key_fn = nullptr;              // its bound_cache_ key
    void* key_self = nullptr;
    Bound(NythonExecutor* e, const std::string& t);
    ~Bound() override;
    void gc_traverse(GcVisitFn visit, void* arg) override;
    void gc_clear() override;
};

// An instance of a user class: value.p == &tag. Its fields live in `props`
// (instance_properties).
struct Inst final : Collectable {
    std::string tag;
    NythonExecutor* E;
    Context* props = nullptr;           // counted
    void* cls = nullptr;                // the class node (immortal)
    Inst(NythonExecutor* e, const std::string& t, void* class_node);
    ~Inst() override;
    void gc_traverse(GcVisitFn visit, void* arg) override;
    void gc_clear() override;
    bool gc_has_finalizer() override;
    void gc_finalize() override;
};

// weakref(obj): a callable that gives the instance back while it is alive
// and none afterwards. value.p == &tag, which func_names lists as the
// builtin "__weakref__:<n>". Only instances can be weakly referenced (as in
// Python, not a list, dict, number or string).
// weakref(obj, callback) (round 77): when the target dies, callback(ref)
// runs at the next safe point (as __del__ does) unless the ref died first.
// Round 78: functions, bound methods, sets and frozensets too (`coll`: the
// target is the set's container itself), and classes - which live as long
// as the program, so the reference holds the class (`held`).
struct Weak final : Collectable {
    std::string tag;
    NythonExecutor* E;
    int64_t id;
    Collectable* target = nullptr;      // not counted; cleared when it dies
    void* payload = nullptr;
    Value callback;                     // counted; none once called
    bool coll = false;                  // round 78
    bool has_held = false;
    Value held;
    Weak(NythonExecutor* e, int64_t i);
    ~Weak() override;
    void gc_traverse(GcVisitFn visit, void* arg) override;
    void gc_clear() override;
};
// The callbacks of references whose targets died, run at a safe point
// (nygc::g_weak_cb_hook).
inline void run_weak_callbacks();
// A target died: its weak references now give none.
inline void weak_target_died(Collectable* target);
inline void weak_register(Weak* w);          // w->target is set

// A value that holds `owner` and shows `payload` (a USERDATA value).
inline Value userValue(Collectable* owner, void* payload) {
    Value v;
    v.type = nython::kernel::ValueType::USERDATA;
    v.value.p = payload;
    v.value.own(owner);
    return v;
}

} // namespace nyheap
