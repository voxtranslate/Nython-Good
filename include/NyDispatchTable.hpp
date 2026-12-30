// include/NyDispatchTable.hpp - round 92: which dispatcher takes which builtin name.
//
// NythonExecutor::callBuiltin tried ~22 dispatchers in order, each a cascade of string compares (~1,500 names
// in all): a native such as time_now() cost ~15,000 instructions (3 us) before it ran. The table maps a name to
// the dispatcher that handled it on EVERY call of a corpus (the whole sweep, logged with NY_DISPATCH_LOG=file and
// folded by tools/gen_dispatch_table.py into src/NyDispatchData.cpp; a name two dispatchers took, or one that
// different calls sent to different dispatchers, is left out) and callBuiltin tries that dispatcher first. A call
// it does not handle still falls through to the whole chain, so the table can only make things faster, never
// change which dispatcher answers a name that is listed - except when an EARLIER dispatcher would also have
// answered it for some arguments the corpus never made: NY_DISPATCH_VERIFY=1 turns the shortcut off and reports
// every call whose real winner is not the table's (run the sweep with it after changing a dispatcher).
#pragma once
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <set>
#include <string>
#include <string_view>
#include <unordered_map>
#include <utility>

namespace nydisp {

struct Entry { const char* name; int8_t id; };
extern const Entry kEntries[];   // src/NyDispatchData.cpp (generated: its own unit, so a new table rebuilds one file)

inline const std::unordered_map<std::string_view, int8_t>& table() {
    static const std::unordered_map<std::string_view, int8_t> t = [] {
        std::unordered_map<std::string_view, int8_t> m;
        for (const Entry* e = kEntries; e->name; ++e) m.emplace(std::string_view(e->name), e->id);
        return m;
    }();
    return t;
}

// NY_DISPATCH_LOG=path: every (name, winner) pair, once per process, appended at the first sight
inline FILE*& logfile() {
    static FILE* f = [] {
        const char* p = std::getenv("NY_DISPATCH_LOG");
        return (p && *p) ? std::fopen(p, "a") : nullptr;
    }();
    return f;
}
inline bool logging() { static const bool on = logfile() != nullptr; return on; }
inline bool verify() { static const bool on = [] { const char* v = std::getenv("NY_DISPATCH_VERIFY"); return v && *v && *v != '0'; }(); return on; }

inline void won(int id, const std::string& name) {
    static std::mutex mu;
    static std::set<std::pair<std::string, int>> seen;
    std::lock_guard<std::mutex> g(mu);
    if (seen.emplace(name, id).second) {
        std::fprintf(logfile(), "%s\t%d\n", name.c_str(), id);
        std::fflush(logfile());
    }
}

inline void check(int id, const std::string& name) {
    auto it = table().find(std::string_view(name));
    if (it != table().end() && it->second != id)
        std::fprintf(stderr, "[dispatch-mismatch] %s: table says %d, the chain answered with %d\n", name.c_str(), (int)it->second, id);
}

// the table's dispatcher for a name, or -1 (a short name is not looked up: the chain is quick for none of them)
inline int8_t lookup(const std::string& name) {
    const auto& t = table();
    if (t.empty()) return -1;
    auto it = t.find(std::string_view(name));
    return it == t.end() ? int8_t(-1) : it->second;
}

}  // namespace nydisp
