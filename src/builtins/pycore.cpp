// builtins/pycore.cpp
// The Python core builtins for the interpreter: numbers, text, iteration
// and conversion - len, str, repr, ascii, format, int, float, bool, abs,
// round, pow, divmod, hex, oct, bin, chr, ord, min, max, sum, sorted,
// reversed, list, tuple, set, dict, enumerate, zip, map, filter, any, all,
// range, type.
// ─────────────────────────────────────────────────────────────────────────────
// dispatch_pycore() runs first in NythonExecutor::callBuiltin. These used to
// be spread over core.cpp and tensor.cpp, with two different min/max/abs/hex
// (core.cpp's shadowed tensor.cpp's), 32-bit results, min/max comparing only
// their first two arguments, list(x) returning x itself, and none of them
// accepting generators, strings or dicts as iterables. Every one of them now
// iterates through NythonExecutor::iterItems, compares through orderValues,
// computes through the shared numeric core and formats through the shared
// nypy formatter, so they agree with the operators and with the VM.
//
// Keyword arguments arrive through E.cur_kwargs_ (set by evalCall).
// ─────────────────────────────────────────────────────────────────────────────
#include "platform_compat.hpp"
#include <algorithm>
#include <cmath>
#include <deque>
#include <string>
#include <unordered_map>
#include <vector>
#include "NythonExecutor.hpp"

using namespace nython;
using namespace nython::kernel;

namespace {
enum PyB {
    B_LEN = 1, B_STR, B_REPR, B_ASCII, B_FORMAT, B_INT, B_FLOAT, B_BOOL, B_ABS, B_ROUND,
    B_POW, B_DIVMOD, B_HEX, B_OCT, B_BIN, B_CHR, B_ORD, B_MIN, B_MAX, B_SUM, B_SORTED,
    B_REVERSED, B_LIST, B_TUPLE, B_SET, B_FROZENSET, B_DICT, B_ENUMERATE, B_ZIP, B_MAP, B_FILTER,
    B_ANY, B_ALL, B_RANGE, B_TYPE, B_TYPEOF, B_FMTVAL, B_HASH, B_BYTES, B_BYTEARRAY
};
}

Value dispatch_pycore(NythonExecutor& E, const std::string& name, std::vector<Value>& args, Context* ctx) {
    static const std::unordered_map<std::string, int> ids = {
        {"len", B_LEN}, {"sizeof", B_LEN}, {"str", B_STR}, {"repr", B_REPR}, {"ascii", B_ASCII},
        {"format", B_FORMAT}, {"int", B_INT}, {"float", B_FLOAT}, {"bool", B_BOOL}, {"abs", B_ABS},
        {"round", B_ROUND}, {"pow", B_POW}, {"divmod", B_DIVMOD}, {"hex", B_HEX}, {"oct", B_OCT},
        {"bin", B_BIN}, {"chr", B_CHR}, {"ord", B_ORD}, {"min", B_MIN}, {"max", B_MAX}, {"sum", B_SUM},
        {"sorted", B_SORTED}, {"reversed", B_REVERSED}, {"list", B_LIST}, {"tuple", B_TUPLE},
        {"set", B_SET}, {"frozenset", B_FROZENSET}, {"dict", B_DICT}, {"enumerate", B_ENUMERATE}, {"zip", B_ZIP}, {"map", B_MAP},
        {"filter", B_FILTER}, {"any", B_ANY}, {"all", B_ALL}, {"range", B_RANGE},
        {"type", B_TYPE}, {"typeof", B_TYPEOF}, {"__format_value__", B_FMTVAL}, {"hash", B_HASH},
        {"bytes", B_BYTES}, {"bytearray", B_BYTEARRAY},
    };
    auto idit = ids.find(name);
    if (idit == ids.end()) return UNDEFINED_VALUE;
    const int id = idit->second;

    // Keyword arguments for this call (empty when there are none).
    static const nyrt::OrderedKw<Value> kNoKw;
    // Taken, not borrowed: a builtin this one calls internally must not see them.
    const nyrt::OrderedKw<Value>* kwp = E.cur_kwargs_;
    E.cur_kwargs_ = nullptr;
    const nyrt::OrderedKw<Value>& kw = kwp ? *kwp : kNoKw;
    auto kwarg = [&](const char* k) -> const Value* {
        auto it = kw.find(k);
        return it == kw.end() ? nullptr : &it->second;
    };
    auto arg = [&](size_t i, const char* kname) -> const Value* {
        if (i < args.size()) return &args[i];
        return kname ? kwarg(kname) : nullptr;
    };
    auto str_ = [&](const std::string& s) { return E.makeStringValue(s); };
    auto need = [&](size_t n, const char* what) {
        if (args.size() < n) E.pyRaise("TypeError", std::string(what) + " expected " + std::to_string(n) + " argument" + (n == 1 ? "" : "s") + ", got " + std::to_string(args.size()));
    };
    // __index__ results asInt hands out: a big int's Num points into its
    // Value, which must outlive the call (round 77)
    std::deque<Value> index_held;
    auto asInt = [&](const Value& v0, const char* what) -> NythonExecutor::Num {
        NythonExecutor::Num n;
        const Value* vp = &v0;
        { Value iv; if (E.indexValue(v0, iv, ctx)) { index_held.push_back(iv); vp = &index_held.back(); } }   // __index__ (round 77)
        const Value& v = *vp;
        if (!NythonExecutor::asNum(v, n) || n.k == 3)
            E.pyRaise("TypeError", "'" + E.typeNameOf(v) + "' object cannot be interpreted as an integer" + (what ? std::string(" (") + what + ")" : std::string()));
        return n;
    };
    // Ordering used by sorted/min/max: Python's - values Python cannot
    // compare are CPython's TypeError (round 86: they fell back to type name
    // then text, so sorted([1, "a"]) and max("a", 1) answered).
    auto less = [&](const Value& a, const Value& b) { return E.sortLess(a, b, ctx); };
    auto call1 = [&](const Value& fn, const Value& x) {
        std::vector<Value> a = {x};
        return E.callFunctionValue(fn, a, ctx);
    };
    auto isFunc = [&](const Value& v) {
        return v.type == ValueType::USERDATA && v.value.p && E.func_names.count(v.value.p) && !E.instance_to_class.count(v.value.p);
    };
    auto callAny = [&](const Value& fn, std::vector<Value>& a) -> Value {
        if (fn.type == ValueType::USERDATA && fn.value.p) {
            auto fit = E.func_names.find(fn.value.p);
            if (fit != E.func_names.end() && fit->second.rfind("__builtin__:", 0) == 0)
                return E.callBuiltin(fit->second.substr(12), a, ctx);
            if (fit != E.func_names.end() && fit->second.rfind("__class__:", 0) == 0) {
                // A class used as the function: construct.
                return E.callFunctionValue(fn, a, ctx);
            }
        }
        return E.callFunctionValue(fn, a, ctx);
    };

    switch (id) {
    case B_BYTES: case B_BYTEARRAY: {
        // bytes(x) / bytearray(x): keyword arguments travel as a trailing
        // map, as constructBytes expects them.
        std::vector<Value> a = args;
        if (!kw.empty()) {
            auto* m = new Object((Runnable*)E.runner, "map", Type::MAP);
            for (auto& kv : kw) m->set(kv.first, kv.second);
            (*m->container)["__kwargs__"] = Value(1);
            a.push_back(Value((Collectable*)m));
        }
        return E.constructBytes(a, id == B_BYTEARRAY, ctx);
    }
    case B_LEN: {
        need(1, "len()");
        const Value& v = args[0];
        // a class whose metaclass defines __len__ (round 77)
        if (!E.class_meta_.empty() && E.classNodeOfValue(v)) {
            Value r;
            if (E.metaCall(v, "__len__", {}, ctx, r)) return r;
        }
        if (auto* bo = E.bytesOf(v)) return intValue((int64_t)bo->s.size());
        if (E.isStringValue(v)) return intValue((int64_t)nypy::u8_len(*(std::string*)v.value.p));
        // A generator has no length (it is lazy), as in Python.
        if (nygen::is_gen(v)) E.pyRaise("TypeError", "object of type '" + E.typeNameOf(v) + "' has no len()");
        if (Container* c = E.contOf(v)) {
            int64_t n = NythonExecutor::seqLen(c);
            if (n >= 0) return intValue(n);
            return intValue(E.dictSize(c));
        }
        // a range of 64-bit ints or a dict view, natively (round 78)
        {
            int64_t a, b, s, n;
            if (E.rangeOf(v, a, b, s)) {
                if (!nyrt::range_len(a, b, s, n)) E.pyRaise("OverflowError", "Python int too large to convert to C ssize_t");
                return intValue(n);
            }
            Value dv;
            if (E.viewOf(v, &dv) >= 0) return intValue(E.dictSize(E.contOf(dv)));
        }
        if (E.isInstanceVal(v) && E.instanceHasMethod(v, "__len__")) {
            std::vector<Value> no;
            Value r = E.callMethod(v, "__len__", no, ctx);
            // an int >= 0, as Python checks it (round 78: anything was
            // returned as it was)
            if (r.type == ValueType::BOOLEAN) return intValue(r.value.b ? 1 : 0);
            if (r.type != ValueType::INTEGER)
                E.pyRaise("TypeError", "'" + E.typeNameOf(r) + "' object cannot be interpreted as an integer");
            if (r.value.i.isNegative()) E.pyRaise("ValueError", "__len__() should return >= 0");
            return r;
        }
        // len(none) is 0, as it always was here: library code takes the
        // length of a missing (none) entry and relies on that.
        if (v.type == ValueType::NONE || v.type == ValueType::UNDEFINED) return intValue(0);
        E.pyRaise("TypeError", "object of type '" + E.typeNameOf(v) + "' has no len()");
    }
    case B_STR:
        if (args.empty()) return str_("");
        // str(b, encoding, errors) decodes; str(b) alone is its repr
        if (auto* bo = E.bytesOf(args[0])) {
            const Value* ev = arg(1, "encoding");
            const Value* rv = arg(2, "errors");
            if (ev || rv) {
                std::string enc = ev ? E.strOf(*ev, ctx) : std::string("utf-8");
                std::string err = rv ? E.strOf(*rv, ctx) : std::string("strict");
                // round 80: a codec or error handler of lib/codecs.ny's registry
                if (nypy::codec_needs_python(enc, err)) return E.codecHook("_ny_codec_decode", args[0], enc, err, ctx);
                return str_(E.nyCall([&] { return nypy::bytes_decode(bo->s, enc, err); }));
            }
        }
        if (E.isStringValue(args[0])) return args[0];
        return str_(E.strOf(args[0], ctx));
    case B_REPR:
        need(1, "repr()");
        return str_(E.reprOf(args[0], ctx));
    case B_ASCII:
        need(1, "ascii()");
        return str_(E.toFmtVal(args[0], 'a', ctx).s);
    case B_FMTVAL: {
        // An f-string field: __format_value__(value, spec, conversion).
        need(3, "__format_value__()");
        std::string spec = E.getStringValue(args[1]), conv = E.getStringValue(args[2]);
        if (conv.empty()) {
            // f"{obj}" is format(obj, ""): an object's __format__ runs (round 77)
            if (spec.empty() && !E.isInstanceValue(args[0])) return str_(E.strOf(args[0], ctx));
            return str_(E.formatValue(args[0], spec, ctx));
        }
        nypy::FmtVal fv = E.toFmtVal(args[0], conv[0], ctx);
        return str_(E.nyCall([&] { return nypy::format_value(fv, spec); }));
    }
    case B_FORMAT: {
        need(1, "format()");
        const Value* sp = arg(1, "format_spec");
        return str_(E.formatValue(args[0], sp ? E.getStringValue(*sp) : std::string(), ctx));
    }
    case B_INT: {
        if (args.empty()) return intValue(0);
        const Value& v = args[0];
        const Value* bv = arg(1, "base");
        if (bv) {
            auto* bo = E.isStringValue(v) ? nullptr : E.bytesOf(v);
            if (!E.isStringValue(v) && !bo) E.pyRaise("TypeError", "int() can't convert non-string with explicit base");
            NythonExecutor::Num b = asInt(*bv, nullptr);
            int base = (int)b.i;
            if (b.k != 1 || (base != 0 && (base < 2 || base > 36))) E.pyRaise("ValueError", "int() base must be >= 2 and <= 36, or 0");
            nypy::BigInt out;
            const std::string& s = bo ? bo->s : *(std::string*)v.value.p;
            if (!E.nyCall([&] { return nypy::parse_int_str(bo ? s : nypy::uni_to_ascii(s), base, out); }))   // (round 84: Unicode digits and spaces; round 85: nyCall, the digit limit raises)
                E.pyRaise("ValueError", "invalid literal for int() with base " + std::to_string(base) + ": " + (bo ? E.reprOf(v, ctx) : nypy::str_repr(s)));
            return intValue(out);
        }
        switch (v.type) {
            case ValueType::INTEGER: return v;
            case ValueType::BOOLEAN: return intValue(v.value.b ? 1 : 0);
            case ValueType::DOUBLE: {
                double d = (double)v.value.d;
                if (std::isnan(d)) E.pyRaise("ValueError", "cannot convert float NaN to integer");
                if (std::isinf(d)) E.pyRaise("OverflowError", "cannot convert float infinity to integer");
                d = std::trunc(d);
                if (d >= -9.2e18 && d <= 9.2e18) return intValue((int64_t)d);
                return intValue(nypy::BigInt::from_double(d));
            }
            default: break;
        }
        if (E.isStringValue(v) || E.isBytesValue(v)) {
            const std::string& s = *(std::string*)v.value.p;
            nypy::BigInt out;
            if (!E.nyCall([&] { return nypy::parse_int_default(E.isStringValue(v) ? nypy::uni_to_ascii(s) : s, out); }))   // (round 84; round 85: nyCall)
                E.pyRaise("ValueError", "invalid literal for int() with base 10: " + (E.isStringValue(v) ? nypy::str_repr(s) : E.reprOf(v, ctx)));   // (round 84: a bytes literal shows as bytes)
            return intValue(out);
        }
        if (E.isInstanceVal(v) && E.instanceHasMethod(v, "__int__")) {
            std::vector<Value> no;
            Value r = E.callMethod(v, "__int__", no, ctx);
            if (r.type != ValueType::NONE) return r;
        }
        // round 84: then __index__, then __trunc__ (CPython's order; it
        // ignored both)
        for (const char* m : {"__index__", "__trunc__"})
            if (E.isInstanceVal(v) && E.instanceHasMethod(v, m)) {
                std::vector<Value> no;
                Value r = E.callMethod(v, m, no, ctx);
                if (r.type != ValueType::INTEGER && r.type != ValueType::BOOLEAN)
                    E.pyRaise("TypeError", std::string(m) + " returned non-int (type " + E.typeNameOf(r) + ")");
                return r.type == ValueType::BOOLEAN ? intValue(r.value.b ? 1 : 0) : r;
            }
        E.pyRaise("TypeError", "int() argument must be a string, a bytes-like object or a real number, not '" + E.typeNameOf(v) + "'");
    }
    case B_FLOAT: {
        if (args.empty()) return Value(0.0);
        const Value& v = args[0];
        NythonExecutor::Num n;
        if (NythonExecutor::asNum(v, n)) {
            double d = NythonExecutor::numD(n);
            // round 84: an int too large is an error, not inf (CPython's)
            if (n.k != 3 && std::isinf(d)) E.pyRaise("OverflowError", "int too large to convert to float");
            return Value(d);
        }
        if (E.isStringValue(v)) {
            const std::string& s = *(std::string*)v.value.p;
            double d;
            if (!nypy::parse_float_str(nypy::uni_to_ascii(s), d)) E.pyRaise("ValueError", "could not convert string to float: " + nypy::str_repr(s));
            return Value(d);
        }
        if (auto* bo = E.bytesOf(v)) {   // (round 83) float(b"1.5"), as CPython
            double d;
            if (!nypy::parse_float_str(bo->s, d)) E.pyRaise("ValueError", "could not convert string to float: " + nypy::bytes_repr(bo->s, bo->mut));
            return Value(d);
        }
        if (E.isInstanceVal(v) && E.instanceHasMethod(v, "__float__")) {
            std::vector<Value> no;
            Value r = E.callMethod(v, "__float__", no, ctx);
            if (r.type != ValueType::NONE) return r;
        }
        if (E.isInstanceVal(v) && E.instanceHasMethod(v, "__index__")) {   // round 84: CPython's fallback
            std::vector<Value> no, one;
            one.push_back(E.callMethod(v, "__index__", no, ctx));
            return dispatch_pycore(E, "float", one, ctx);
        }
        E.pyRaise("TypeError", "float() argument must be a string or a real number, not '" + E.typeNameOf(v) + "'");
    }
    case B_BOOL:
        return Value(!args.empty() && E.isTruthy(args[0]));
    case B_ABS: {
        need(1, "abs()");
        NythonExecutor::Num n;
        if (NythonExecutor::asNum(args[0], n)) {
            if (n.k == 3) return Value(std::fabs(n.d));
            if (n.k == 1 && n.i != INT64_MIN) return intValue(n.i < 0 ? -n.i : n.i);
            nypy::BigInt b = NythonExecutor::numBig(n); b.neg = false;
            return intValue(b);
        }
        if (E.isInstanceVal(args[0]) && E.instanceHasMethod(args[0], "__abs__")) {
            std::vector<Value> no;
            Value r = E.callMethod(args[0], "__abs__", no, ctx);
            if (r.type != ValueType::NONE) return r;
        }
        E.pyRaise("TypeError", "bad operand type for abs(): '" + E.typeNameOf(args[0]) + "'");
    }
    case B_ROUND: {
        need(1, "round()");
        NythonExecutor::Num n;
        if (!NythonExecutor::asNum(args[0], n)) {
            if (E.isInstanceVal(args[0]) && E.instanceHasMethod(args[0], "__round__")) {
                std::vector<Value> a;
                if (const Value* nd = arg(1, "ndigits")) a.push_back(*nd);
                Value r = E.callMethod(args[0], "__round__", a, ctx);
                if (r.type != ValueType::NONE) return r;
            }
            E.pyRaise("TypeError", "type " + E.typeNameOf(args[0]) + " doesn't define __round__ method");
        }
        const Value* ndv = arg(1, "ndigits");
        if (ndv && ndv->type == ValueType::NONE) ndv = nullptr;
        if (n.k == 3) {
            if (!ndv) {
                if (std::isnan(n.d)) E.pyRaise("ValueError", "cannot convert float NaN to integer");
                if (std::isinf(n.d)) E.pyRaise("OverflowError", "cannot convert float infinity to integer");
                double r = std::nearbyint(n.d);   // ties to even
                if (r >= -9.2e18 && r <= 9.2e18) return intValue((int64_t)r);
                return intValue(nypy::BigInt::from_double(r));
            }
            NythonExecutor::Num d = asInt(*ndv, nullptr);
            return Value(nypy::round_ndigits(n.d, d.k == 1 ? d.i : (NythonExecutor::numIsNeg(d) ? -1000 : 1000)));
        }
        // ints: round to a power of ten, ties to even
        if (!ndv) return intValue(NythonExecutor::numBig(n));
        NythonExecutor::Num d = asInt(*ndv, nullptr);
        if (d.k != 1 || d.i >= 0) return intValue(NythonExecutor::numBig(n));
        nypy::BigInt p = nypy::BigInt(10).pow((uint64_t)(-d.i)), q, r;
        nypy::BigInt::floordivmod(NythonExecutor::numBig(n), p, q, r);
        nypy::BigInt twice = r + r;
        int c = nypy::BigInt::cmp(twice, p);
        if (c > 0 || (c == 0 && !q.mag.empty() && (q.mag[0] & 1))) q = q + nypy::BigInt(1);
        return intValue(q * p);
    }
    case B_POW: {
        need(2, "pow()");
        const Value* mv = arg(2, "mod");
        // pow(obj, e, m): the object's three-argument __pow__ (round 78)
        if (mv && mv->type != ValueType::NONE && E.isInstanceValue(args[0]) && E.instanceHasMethod(args[0], "__pow__")) {
            std::vector<Value> a{args[1], *mv};
            return E.callMethod(args[0], "__pow__", a, ctx);
        }
        if (mv && mv->type != ValueType::NONE) {
            NythonExecutor::Num b, e, m;
            if (!NythonExecutor::asNum(args[0], b) || !NythonExecutor::asNum(args[1], e) || !NythonExecutor::asNum(*mv, m))
                E.pyRaise("TypeError", "unsupported operand type(s) for pow()");
            return E.nyCall([&] { return NythonExecutor::fromNumV(nypy::pow_mod(NythonExecutor::toNumV(b), NythonExecutor::toNumV(e), NythonExecutor::toNumV(m))); });
        }
        return E.binaryOp(NythonExecutor::OP_POW, args[0], args[1], ctx);
    }
    case B_DIVMOD: {
        need(2, "divmod()");
        // an object's __divmod__ (or the right operand's __rdivmod__) first;
        // it was skipped for // and %, which a class may define differently
        if (E.isInstanceValue(args[0]) && E.instanceHasMethod(args[0], "__divmod__")) {
            std::vector<Value> a1 = {args[1]};
            return E.callMethod(args[0], "__divmod__", a1, ctx);
        }
        if (E.isInstanceValue(args[1]) && E.instanceHasMethod(args[1], "__rdivmod__")) {
            std::vector<Value> a0 = {args[0]};
            return E.callMethod(args[1], "__rdivmod__", a0, ctx);
        }
        {
            // round 87: CPython's TypeError (it said "for //"; a class with
            // // and % but no __divmod__ is no exception)
            NythonExecutor::Num x, y;
            if (!NythonExecutor::asNum(args[0], x) || !NythonExecutor::asNum(args[1], y))
                E.pyRaise("TypeError", "unsupported operand type(s) for divmod(): '" + E.typeNameOf(args[0]) + "' and '" + E.typeNameOf(args[1]) + "'");
        }
        Value q = E.binaryOp(NythonExecutor::OP_FLOORDIV, args[0], args[1], ctx);
        Value r = E.binaryOp(NythonExecutor::OP_MOD, args[0], args[1], ctx);
        return E.makeListValue({q, r}, true);
    }
    case B_HEX: case B_OCT: case B_BIN: {
        need(1, name.c_str());
        NythonExecutor::Num n = asInt(args[0], nullptr);
        std::string spec = id == B_HEX ? "#x" : id == B_OCT ? "#o" : "#b";
        return str_(nypy::format_value(n.k == 1 ? nypy::FmtVal::of_int(n.i) : nypy::FmtVal::of_big(NythonExecutor::numBig(n)), spec));
    }
    case B_CHR: {
        need(1, "chr()");
        NythonExecutor::Num n = asInt(args[0], nullptr);
        return str_(E.nyCall([&] { return nypy::str_chr(n.k == 1 ? n.i : -1); }));
    }
    case B_ORD: {
        need(1, "ord()");
        if (auto* bo = E.bytesOf(args[0])) {
            if (bo->s.size() != 1) E.pyRaise("TypeError", "ord() expected a character, but string of length " + std::to_string(bo->s.size()) + " found");
            return intValue((int64_t)(unsigned char)bo->s[0]);
        }
        if (!E.isStringValue(args[0])) E.pyRaise("TypeError", "ord() expected string of length 1, but " + E.typeNameOf(args[0]) + " found");
        return intValue(E.nyCall([&] { return nypy::str_ord(*(std::string*)args[0].value.p); }));
    }
    case B_HASH: {
        // Equal values hash equal (hash(1) == hash(1.0) == hash(true)), the
        // numbers and tuples of them to Python's own values; a list or dict
        // is unhashable. One implementation for both engines: nypy::hash_of_key.
        need(1, "hash()");
        const Value& v = args[0];
        if (E.isInstanceVal(v)) {
            auto cit = E.instance_to_class.find(v.value.p);
            if (cit != E.instance_to_class.end() && E.classDefines(cit->second, "__hash__")) {
                std::vector<Value> none;
                Value h = E.callMethod(v, "__hash__", none, ctx);
                // an int, as Python checks it (round 78)
                if (h.type == ValueType::BOOLEAN) return intValue(h.value.b ? 1 : 0);
                if (h.type != ValueType::INTEGER) E.pyRaise("TypeError", "__hash__ method should return an integer");
                return h;
            }
            // by identity, the key dictKey gives it ("u" + its address) -
            // without entering it in the key table, which kept the object
            // alive until a full collection (round 77: weakref.WeakKeyDictionary)
            char buf[32];
            snprintf(buf, sizeof buf, "%p", v.value.p);
            return intValue(nypy::hash_of_key(nypy::key_of_obj(std::string("u") + buf)));
        }
        return intValue(nypy::hash_of_key(E.dictKey(v)));
    }
    case B_MIN: case B_MAX: {
        // min(iterable, *, key, default) / min(a, b, *rest, key)
        const Value* keyv = kwarg("key");
        const Value* defv = kwarg("default");
        if (keyv && keyv->type == ValueType::NONE) keyv = nullptr;
        std::vector<Value> items;
        if (args.size() == 1) items = E.iterItems(args[0], ctx);
        else if (args.empty()) E.pyRaise("TypeError", name + " expected at least 1 argument, got 0");
        else {
            if (defv) E.pyRaise("TypeError", "Cannot specify a default for " + name + "() with multiple positional arguments");
            items = args;
        }
        if (items.empty()) {
            if (defv) return *defv;
            E.pyRaise("ValueError", name + "() iterable argument is empty");
        }
        size_t best = 0;
        Value keyBound;
        if (keyv) { keyBound = E.prepareCallable(*keyv); keyv = &keyBound; }
        Value bestk = keyv ? call1(*keyv, items[0]) : items[0];
        for (size_t i = 1; i < items.size(); i++) {
            Value k = keyv ? call1(*keyv, items[i]) : items[i];
            // item < best / item > best, as CPython's min_max (round 86: its
            // TypeError names them in that order)
            if (id == B_MIN ? E.sortOrder<false>(k, bestk, ctx) : E.sortOrder<true>(k, bestk, ctx)) { best = i; bestk = k; }
        }
        return items[best];
    }
    case B_SUM: {
        need(1, "sum()");
        const Value* sv = arg(1, "start");
        // sum(range(...)) in O(1): the arithmetic series, exact - the value
        // the loop would reach, without the loop (round 78)
        {
            int64_t a, b, s, n;
            if (E.rangeOf(args[0], a, b, s) && nyrt::range_len(a, b, s, n) && (!sv || sv->type == ValueType::INTEGER)) {
                Value acc = intValue(nyrt::range_sum(a, s, n));
                return sv ? E.binaryOp(NythonExecutor::OP_ADD, *sv, acc, ctx) : acc;
            }
        }
        std::vector<Value> items = E.iterItems(args[0], ctx);
        Value acc = sv ? *sv : intValue(0);
        if (E.isStringValue(acc)) E.pyRaise("TypeError", "sum() can't sum strings [use ''.join(seq) instead]");
        for (auto& v : items) acc = E.binaryOp(NythonExecutor::OP_ADD, acc, v, ctx);
        return acc;
    }
    case B_SORTED: {
        need(1, "sorted()");
        std::vector<Value> items = E.iterItems(args[0], ctx);
        // Old calling convention: sorted(xs, keyfn) / sorted(xs, true).
        const Value* keyv = kwarg("key");
        const Value* revv = kwarg("reverse");
        for (size_t i = 1; i < args.size(); i++) {
            if (!keyv && isFunc(args[i])) keyv = &args[i];
            else if (!revv && args[i].type == ValueType::BOOLEAN) revv = &args[i];
        }
        if (keyv && keyv->type == ValueType::NONE) keyv = nullptr;
        bool rev = revv && E.isTruthy(*revv);
        std::vector<Value> keys;
        Value keyBound;
        if (keyv) { keyBound = E.prepareCallable(*keyv); keyv = &keyBound; keys.reserve(items.size()); }
        if (keyv) for (auto& v : items) keys.push_back(call1(*keyv, v));
        std::vector<size_t> order(items.size());
        for (size_t i = 0; i < order.size(); i++) order[i] = i;
        std::stable_sort(order.begin(), order.end(), [&](size_t a, size_t b) {
            const Value& ka = keyv ? keys[a] : items[a];
            const Value& kb = keyv ? keys[b] : items[b];
            return rev ? less(kb, ka) : less(ka, kb);
        });
        std::vector<Value> out;
        out.reserve(items.size());
        for (size_t i : order) out.push_back(items[i]);
        return E.makeListValue(out);
    }
    case B_REVERSED: {
        need(1, "reversed()");
        // a class whose metaclass defines __reversed__: reversed(Color) (round 77)
        if (!E.class_meta_.empty() && E.classNodeOfValue(args[0])) {
            Value r;
            if (E.metaCall(args[0], "__reversed__", {}, ctx, r)) return r;
        }
        if (E.isInstanceVal(args[0]) && E.instanceHasMethod(args[0], "__reversed__")) {
            std::vector<Value> no;
            Value r = E.callMethod(args[0], "__reversed__", no, ctx);
            if (r.type != ValueType::NONE) return r;
        }
        // An iterator, as Python's (round 78; it was a reversed copy as a
        // list): list_reverseiterator over a list, `reversed` over a tuple,
        // str or bytes, dict_reversekeyiterator over a dict. A generator or
        // a set has no order to reverse.
        {
            Value r;
            if (nygen::make_reversed(E, args[0], ctx, r)) return r;
        }
        // an object with __len__ and __getitem__: indexed from the end
        if (E.isInstanceVal(args[0]) && E.instanceHasMethod(args[0], "__len__") && E.instanceHasMethod(args[0], "__getitem__")) {
            std::vector<Value> no;
            NythonExecutor::Num n;
            Value lv = E.callMethod(args[0], "__len__", no, ctx);
            std::vector<Value> items;
            if (NythonExecutor::asNum(lv, n) && n.k == 1)
                for (int64_t i = n.i - 1; i >= 0; i--) { std::vector<Value> ia{intValue(i)}; items.push_back(E.callMethod(args[0], "__getitem__", ia, ctx)); }
            return nygen::make_vec_iter(E, std::move(items), "reversed");
        }
        E.pyRaise("TypeError", "'" + E.typeNameOf(args[0]) + "' object is not reversible");
    }
    case B_LIST: case B_TUPLE:
        if (args.empty()) return E.makeListValue({}, id == B_TUPLE);
        if (id == B_TUPLE) if (Container* c = E.contOf(args[0])) if (NythonExecutor::isTupleCont(c)) return args[0];
        return E.makeListValue(E.iterItems(args[0], ctx), id == B_TUPLE);
    case B_SET:
        if (args.empty()) return E.build_set_val({});
        return E.build_set_val(E.iterItems(args[0], ctx));
    case B_FROZENSET:
        if (args.empty()) return E.build_set_val({}, true);
        if (Container* c = E.setOf(args[0]); c && NythonExecutor::isFrozenCont(c)) return args[0];
        return E.build_set_val(E.iterItems(args[0], ctx), true);
    case B_DICT: {
        Value d = E.makeDictValue();
        Container* dc = E.contOf(d);
        if (!args.empty()) {
            if (Container* src = E.contOf(args[0]); src && NythonExecutor::seqLen(src) < 0 && !nygen::is_gen(args[0])) {
                E.dictUpdate(dc, src);
            } else if (E.isInstanceValue(args[0]) && E.instanceHasMethod(args[0], "keys")) {
                // a mapping: keys(), then obj[k] (Python's dict(mapping))
                std::vector<Value> no_args;
                Value ks = E.callMethod(args[0], "keys", no_args, ctx);
                for (auto& k : E.iterItems(ks, ctx)) {
                    std::vector<Value> ka{k};
                    E.dictSet(dc, k, E.callMethod(args[0], "__getitem__", ka, ctx));
                }
            } else {
                E.dictUpdatePairs(dc, args[0], ctx);   // round 87: CPython's messages
            }
        }
        // Keyword arguments in the order they were written (kw itself is
        // unordered), then any that came from a ** spread.
        std::vector<std::string> order = E.cur_kw_order_;
        for (auto& kv : kw) if (std::find(order.begin(), order.end(), kv.first) == order.end()) order.push_back(kv.first);
        for (auto& k : order) { auto it = kw.find(k); if (it != kw.end()) E.dictSet(dc, E.makeStringValue(k), it->second); }
        return d;
    }
    case B_ENUMERATE: {
        need(1, "enumerate()");
        std::vector<Value> items = E.iterItems(args[0], ctx);
        const Value* sv = arg(1, "start");
        NythonExecutor::Num st; st.k = 1; st.i = 0;
        if (sv) st = asInt(*sv, nullptr);
        std::vector<Value> out;
        out.reserve(items.size());
        Value idx = st.k == 1 ? intValue(st.i) : intValue(NythonExecutor::numBig(st));
        for (auto& v : items) {
            out.push_back(E.makeListValue({idx, v}, true));
            idx = E.binaryOp(NythonExecutor::OP_ADD, idx, intValue(1), ctx);
        }
        return E.makeListValue(out);
    }
    case B_ZIP: {
        std::vector<std::vector<Value>> cols;
        size_t n = args.empty() ? 0 : SIZE_MAX;
        for (auto& a : args) { cols.push_back(E.iterItems(a, ctx)); n = std::min(n, cols.back().size()); }
        std::vector<Value> out;
        for (size_t i = 0; i < n; i++) {
            std::vector<Value> row;
            for (auto& c : cols) row.push_back(c[i]);
            out.push_back(E.makeListValue(row, true));
        }
        return E.makeListValue(out);
    }
    case B_MAP: {
        need(2, "map()");
        std::vector<std::vector<Value>> cols;
        size_t n = SIZE_MAX;
        for (size_t a = 1; a < args.size(); a++) { cols.push_back(E.iterItems(args[a], ctx)); n = std::min(n, cols.back().size()); }
        std::vector<Value> out;
        for (size_t i = 0; i < n; i++) {
            std::vector<Value> ca;
            for (auto& c : cols) ca.push_back(c[i]);
            out.push_back(callAny(args[0], ca));
        }
        return E.makeListValue(out);
    }
    case B_FILTER: {
        need(2, "filter()");
        std::vector<Value> out;
        for (auto& v : E.iterItems(args[1], ctx)) {
            bool keep;
            if (args[0].type == ValueType::NONE) keep = E.isTruthy(v);
            else { std::vector<Value> ca = {v}; keep = E.isTruthy(callAny(args[0], ca)); }
            if (keep) out.push_back(v);
        }
        return E.makeListValue(out);
    }
    case B_ANY: case B_ALL: {
        need(1, name.c_str());
        for (auto& v : E.iterItems(args[0], ctx)) {
            bool t = E.isTruthy(v);
            if (id == B_ANY && t) return Value(true);
            if (id == B_ALL && !t) return Value(false);
        }
        return Value(id == B_ALL);
    }
    case B_RANGE: {
        need(1, "range()");
        NythonExecutor::Num a = asInt(args[0], nullptr), b, c;
        int64_t start = 0, stop, step = 1;
        if (args.size() == 1) stop = a.k == 1 ? a.i : INT64_MAX;
        else {
            b = asInt(args[1], nullptr);
            start = a.k == 1 ? a.i : 0;
            stop = b.k == 1 ? b.i : (NythonExecutor::numIsNeg(b) ? INT64_MIN : INT64_MAX);
            if (args.size() >= 3) { c = asInt(args[2], nullptr); step = c.k == 1 ? c.i : 1; }
        }
        if (step == 0) E.pyRaise("ValueError", "range() arg 3 must not be zero");
        auto* obj = new Object((Runnable*)E.runner, "list", Type::LIST);
        int64_t idx = 0;
        if (step > 0) for (int64_t i = start; i < stop; i += step) { (*obj->container)[std::to_string(idx++)] = intValue(i); if (i > INT64_MAX - step) break; }
        else for (int64_t i = start; i > stop; i += step) { (*obj->container)[std::to_string(idx++)] = intValue(i); if (i < INT64_MIN - step) break; }
        (*obj->container)["__len__"] = intValue(idx);
        return Value((Collectable*)obj);
    }
    case B_TYPEOF:
        // Nython's name of the type, the string type() gave before type
        // objects: "int", "string", "map", "class", a class's name (round 77)
        need(1, "typeof()");
        return str_(E.legacyTypeName(args[0]));
    case B_TYPE: {
        // type(name, bases, ns): a new class (round 77)
        if (args.size() == 3) {
            std::vector<Value> a{NONE_VALUE, args[0], args[1], args[2]};
            static const nyrt::OrderedKw<Value> no_kw;
            return E.typeNew(a, no_kw, ctx);
        }
        need(1, "type()");
        // a type object (type(5) is int, type(obj) is its class), equal to
        // its legacy name too (type(x) == "list") - round 77
        return E.typeObjectOf(args[0]);
        const Value& v = args[0];
        switch (v.type) {
            case ValueType::NONE: return str_("none");
            case ValueType::BOOLEAN: return str_("bool");
            case ValueType::INTEGER: return str_("int");
            case ValueType::DOUBLE: return str_("float");
            case ValueType::UNDEFINED: return str_("undefined");
            default: break;
        }
        if (Container* c = E.contOf(v)) {
            if (c->container->count("__set__")) return str_(NythonExecutor::isFrozenCont(c) ? "frozenset" : "set");
            if (c->container->count("__gen__")) return str_("generator");
            if (c->container->count("__tuple__")) return str_("tuple");
            if (c->container->count("__len__")) return str_("list");
            auto type_it = c->container->find("__type__");
            if (type_it != c->container->end()) return str_(E.getStringValue(type_it->second));
            return str_("map");
        }
        if (v.isCollectable()) return str_("object");
        if (v.type == ValueType::USERDATA && v.value.p) {
            if (auto* bo = E.bytesOf(v)) return str_(bo->mut ? "bytearray" : "bytes");
            if (E.string_ptrs_.count(v.value.p)) return str_("string");
            auto fit = E.func_names.find(v.value.p);
            if (fit != E.func_names.end()) {
                if (fit->second.find("__func__:") == 0 || fit->second.find("__lambda__") == 0) return str_("function");
                if (fit->second.find("__builtin__:") == 0 || fit->second.find("__bmethod__:") == 0) return str_("builtin");
                if (fit->second.find("__class__:") == 0) {
                    // a class with a metaclass: the metaclass (round 77)
                    Value meta = E.metaclassOf(E.classNodeOfValue(v));
                    if (meta.type != ValueType::NONE) return meta;
                    return str_("class");
                }
                if (fit->second.find("__instance__:") == 0) return str_(NythonExecutor::shownClassName(fit->second.substr(13)));
            }
            return str_("string");
        }
        return str_("unknown");
    }
    default: break;
    }
    return UNDEFINED_VALUE;
}
