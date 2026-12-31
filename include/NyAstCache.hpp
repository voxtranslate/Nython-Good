#ifndef NYTHON_NYASTCACHE_HPP
#define NYTHON_NYASTCACHE_HPP
/*=============================================================================
 * Nython - NyAstCache.hpp - the cache of parsed modules (round 92)
 *
 * Importing a library module ran its source through the lexer, the parser
 * and the scope pass every time: for `import re, datetime, json, csv, os,
 * tempfile, collections, logging` that was 60% of the work (lexing 26%,
 * parsing and NyScope 33%). CPython avoids it with .pyc files; this is the
 * counterpart for Nython's own front end: the tree that Parser::parse()
 * returned is written beside the source, in __pycache__/<name>.nython-ast
 * (the directory and the writing rules of the pyfront cache: PEP 3147's
 * place, -B / PYTHONDONTWRITEBYTECODE / sys.dont_write_bytecode /
 * PYTHONPYCACHEPREFIX, written only by an import), and read back by the
 * next import of an unchanged file.
 *
 * What an entry is valid for (all of it in the header, checked on read):
 *   - the file's size and content hash (not its mtime: an edit within the
 *     same second is seen), and the name it was parsed under (the tokens
 *     carry it: a copied tree misses and writes its own entry),
 *   - the executable that wrote it (size and mtime: any rebuild of the
 *     parser, the scope pass or the node layout invalidates every entry),
 *   - the front end's revision (NyPyFront's kCacheRevision),
 *   - what the parser reads from the process: -O, -X no_debug_ranges, the
 *     program's spelling of True/None, and that no language extension
 *     (lang_define_*) has been registered (they change the lexer and the
 *     parser), and no NyScope warnings are being collected,
 *   - a hash of the payload (a truncated or damaged file is a miss).
 * A miss costs one read of the source and the check; a hit costs the read of
 * the entry and the allocation of the nodes.
 *
 * What is stored is what the parser made, not what ran: the interpreter's
 * inline caches (NameCache, ICs, made values ...) are not, so a tree read
 * back is a freshly parsed one. The parser's temporaries (__dec3__ ...) keep
 * their numbering: the counters behind them are moved past the entry's.
 * Shared sub-nodes stay shared (OptChainNode's holes, a comparison's
 * operands). NY_ASTCACHE=0 turns the cache off.
 *
 * Verification: `nython --ast-cache-check FILE...` parses each file, writes
 * and reads the tree back, and compares the VM's compilation of the two
 * (and the entry written again); `nython --ast-cache-coverage` lists the
 * bytes of every node type no field accounts for.
 *=============================================================================*/
#include <iosfwd>
#include <string>
#include "Node.hpp"

namespace nython::parser {
// the temporaries' counters (Parser.cpp)
void counters(int out[7]);
void bump_counters(const int in[7]);
}

namespace nyast {

// One import's transaction: construct it with the file's path before lexing.
class Probe {
public:
    explicit Probe(const std::string& path);
    // Source that is no file (the startup prelude): `name` is its cache entry's
    // place in the installation's library directory (never a file read),
    // `text` the source, `token_name` what its tokens are located under.
    static Probe for_text(const std::string& name, const std::string& text, const std::string& token_name);
    bool enabled() const { return on_; }
    // the tree an earlier import stored for exactly this file, or null
    nython::node::node_ptr load();
    // after a fresh parse (does nothing unless writing the cache is allowed)
    void store(const nython::node::node_ptr& ast);
private:
    nython::node::node_ptr load_entry();
    Probe() = default;
    std::string path_, src_, name_;   // name_: what the tokens say (the path for a file)
    uint64_t src_hash_ = 0, flags_ = 0;
    bool on_ = false;
};

// the encoding itself (tools and tests)
bool serialize(const nython::node::node_ptr& ast, std::string& payload);
nython::node::node_ptr deserialize(const std::string& payload);

// the two developer checks (hidden command-line flags)
void coverage_report(std::ostream& out);

}  // namespace nyast

#endif
