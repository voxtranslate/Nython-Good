# nython: module
# lib/nyx/tools.ny - the actions the nyx agent can take on a project and on
# the machine (round 91). One registry serves both planners: the offline one
# (nyx.planner) calls tools by name, and the optional model backend
# (nyx.llm) offers the same tools to Claude as JSON-schema tool definitions.
#
# Every tool is fn(session, args) -> text and declares its risk class
# (read / write / exec / system / destructive): the Session's gate decides
# from it. Writes go through Session.write (diff, journal, parse guard).
#
# Code intelligence comes from the engine itself: ny_symbols / ny_facts /
# ny_check_syntax / text_* natives, lib/aiagent.ny's NyxAgent (BM25F index,
# call graph, review/fix, docstrings, tests) and lib/nylsp's server run in
# memory for scope-correct renames across files.

import sys
import "lib/aiagent.ny"
import nylsp.server as _lsp
from nyx.session import unified_diff, is_code, parses

var CODE_EXTS = [".ny", ".nyx", ".py"]
var SKIP_DIRS = ["build", "build-sdl", "build-win", "build-win32", "build-asan", ".git", "__pycache__", "node_modules", ".nyx", ".nython"]


class Tool:
    def __init__(self, name, risk, desc, params, required, fn):
        self.name = name
        self.risk = risk
        self.desc = desc
        self.params = params          # name -> [json type, description]
        self.required = required
        self.fn = fn

    def schema(self):
        var props = {}
        for k in self.params:
            props[k] = {"type": self.params[k][0], "description": self.params[k][1]}
        return {"name": self.name, "description": self.desc + " (risk: " + self.risk + ")",
                "input_schema": {"type": "object", "properties": props, "required": self.required,
                                 "additionalProperties": false}}


class Registry:
    def __init__(self):
        self.tools = {}
        self.order = []

    def add(self, name, risk, desc, params, required, fn):
        self.tools[name] = Tool(name, risk, desc, params, required, fn)
        self.order.append(name)

    def get(self, name):
        return self.tools.get(name)

    def schemas(self):
        return [self.tools[n].schema() for n in self.order]

    def call(self, session, name, args):
        """Runs a tool after the gate; [ok, text]."""
        var t = self.tools.get(name)
        if t == none:
            return [false, "no tool named " + name]
        var missing = [r for r in t.required if args.get(r) == none or args.get(r) == ""]
        if len(missing) > 0:
            return [false, name + ": missing " + ", ".join(missing)]
        if t.risk != "write" and t.risk != "destructive":
            # writes are gated per file, with their diff, by Session.write
            if not session.permit(name, t.risk, _describe(name, args)):
                return [false, name + ": not permitted"]
        else:
            try:
                sys.audit("nyx.tool." + name, _describe(name, args))
            except Exception as e:
                return [false, name + ": denied by the audit policy: " + str(e)]
        var refused = session.refusals
        try:
            var r = t.fn(session, args)
            # a write the gate or the parse guard refused is a failed step
            # (plan mode only shows what would change)
            if session.refusals > refused and session.mode != "plan":
                session.log.append([name, args, false, "refused"])
                return [false, str(r) + "\n" + name + ": a change was refused (nothing written)"]
            session.log.append([name, args, true, string_slice(str(r), 0, 200)])
            return [true, str(r)]
        except Exception as e:
            session.log.append([name, args, false, str(e)])
            return [false, name + ": " + type(e).__name__ + ": " + str(e)]


def _describe(name, args):
    var parts = []
    for k in args:
        var v = str(args[k])
        if len(v) > 60:
            v = string_slice(v, 0, 57) + "..."
        parts.append(k + "=" + v)
    return name + "(" + ", ".join(parts) + ")"


# ── shared helpers ───────────────────────────────────────────────────────────
var _agents = {}

def agent_of(s):
    """The project's NyxAgent (indexed on first use, kept per root)."""
    var a = _agents.get(s.root)
    if a == none:
        a = NyxAgent(s.root, os_path_join(s.root, ".nyx", "index"))
        a.index_workspace()
        _agents[s.root] = a
    else:
        a.sync()
    return a


def code_files(s, under=""):
    var base = s.path(under)
    if os_path_isfile(base):
        return [base]
    var out = []
    for rel in fs_list_files(base, {"max": 20000, "skip": SKIP_DIRS}):
        if CODE_EXTS.count(os_path_ext(rel)) > 0:
            out.append(os_path_join(base, rel))
    return out


def reply_text(rep):
    var lines = [rep.title]
    for it in rep.items:
        lines.append(it.text)
    return "\n".join(lines)


def _cap(text, n=30000):
    if len(text) <= n:
        return text
    return string_slice(text, 0, n) + "\n... (" + str(len(text) - n) + " more characters)"


# ── reading ──────────────────────────────────────────────────────────────────
def t_list_files(s, a):
    var base = s.path(a.get("path", ""))
    var pat = a.get("pattern", "*")
    var files = fs_list_files(base, {"max": 5000, "skip": SKIP_DIRS})
    var out = [f for f in files if fnmatch(os_path_basename(f), pat)]
    return str(len(out)) + " file(s) under " + s.rel(base) + "\n" + "\n".join(out[0:500])


def t_read_file(s, a):
    var text = s.read(a["path"])
    var lines = string_split(text, "\n")
    var a0 = max(int(a.get("start", 1)) - 1, 0)
    var a1 = int(a.get("end", 0))
    if a1 <= 0 or a1 > len(lines):
        a1 = len(lines)
    var out = []
    var i = a0
    while i < a1:
        out.append(str(i + 1) + "\t" + lines[i])
        i = i + 1
    return _cap("\n".join(out))


def search_in(path, text, opts):
    """fs_search over a folder, or over one file (it walks folders only)."""
    if os_path_isfile(path):
        opts = dict(opts)
        opts["include"] = os_path_basename(path)
        var hits = fs_search(os_path_dirname(path), text, opts)
        return [[os_path_basename(path)] + h[1:] for h in hits]
    return fs_search(path, text, opts)


def t_search(s, a):
    var hits = search_in(s.path(a.get("path", "")), a["text"],
                         {"regex": a.get("regex", false), "word": a.get("word", false), "case": a.get("case", false),
                          "include": a.get("include", "*"), "max": 400})
    var out = [h[0] + ":" + str(h[1] + 1) + ": " + string_strip(h[3]) for h in hits]
    return str(len(hits)) + " match(es)\n" + _cap("\n".join(out))


def t_symbols(s, a):
    var text = s.read(a["path"])
    var syms = ny_symbols(string_split(text, "\n"))
    var out = []
    for x in syms:
        out.append(str(x[2] + 1) + ": " + x[1] + " " + (x[4] + "." if x[4] != "" else "") + x[0] + x[5])
    return "\n".join(out)


def t_find_definition(s, a):
    var ag = agent_of(s)
    var found = ag.model.find(a["name"])
    if len(found) == 0:
        return "No definition of " + a["name"] + " in the workspace."
    var out = []
    for f in found:
        var sig = f.signature() if hasattr(f, "signature") else "class " + f.name
        out.append(f.where() + "  " + sig)
    return "\n".join(out)


def t_find_references(s, a):
    var hits = fs_search(s.root, a["name"], {"word": true, "case": true, "include": "*.ny", "max": 600})
    hits = hits + fs_search(s.root, a["name"], {"word": true, "case": true, "include": "*.py", "max": 600})
    var out = [h[0] + ":" + str(h[1] + 1) + ": " + string_strip(h[3]) for h in hits]
    return str(len(hits)) + " reference(s) to " + a["name"] + "\n" + _cap("\n".join(out))


def t_explain(s, a):
    return reply_text(agent_of(s).explain(a["symbol"]))


def t_ask(s, a):
    return reply_text(agent_of(s).ask(a["question"]))


def t_review(s, a):
    var p = a.get("path", "")
    if p == "":
        var out = []
        for f in code_files(s)[0:60]:
            var r = agent_of(s).review(f)
            if len(r.findings) > 0:
                out.append(reply_text(r))
        return "\n\n".join(out) if len(out) > 0 else "No findings."
    return reply_text(agent_of(s).review(s.path(p)))


def t_calls(s, a):
    var ag = agent_of(s)
    var f = ag.model.find_function(a["name"])
    if f == none:
        return "No function named " + a["name"] + "."
    var out = [f.signature() + "  " + f.where(), "called by:"]
    var seen = {}
    seen[f.key] = true
    def up(g, depth):
        for c in ag.model.callers(g):
            if c == none:
                continue
            out.append("  " * depth + c.qualname + "  " + c.where() + ("  (recursive)" if seen.has_key(c.key) else ""))
            if not seen.has_key(c.key) and depth < 3:
                seen[c.key] = true
                up(c, depth + 1)
    up(f, 1)
    out.append("calls:")
    for g in ag.model.callees(f):
        if g != none:
            out.append("  " + g.qualname + "  " + g.where())
    return "\n".join(out)


def t_check(s, a):
    var files = code_files(s, a.get("path", ""))
    var out = []
    for f in files:
        var diags = ny_check_syntax(string_split(read_file(f), "\n"), f)
        for d in diags:
            out.append(s.rel(f) + ":" + str(d[0] + 1) + ":" + str(d[1] + 1) + ": " + d[2])
    if len(out) == 0:
        return str(len(files)) + " file(s) checked: no syntax errors."
    if a.get("strict", false):
        raise RuntimeError(str(len(out)) + " syntax error(s)\n" + "\n".join(out))
    return str(len(out)) + " syntax error(s)\n" + "\n".join(out)


def t_unused(s, a):
    """Functions and classes whose name appears nowhere else in the project (not even in a string):
    candidates for deletion, named with where they are."""
    var ag = agent_of(s)
    var out = []
    var seen = {}
    for f in code_files(s, a.get("path", "")):
        for x in ny_symbols(string_split(read_file(f), "\n")):
            if (x[1] != "function" and x[1] != "class") or string_startswith(x[0], "_") or string_startswith(x[0], "Test") or seen.has_key(x[0]):
                continue
            seen[x[0]] = true
            if string_startswith(x[0], "test_") or x[0] == "main":
                continue
            var hits = fs_search(s.root, x[0], {"word": true, "case": true, "max": 3, "skip": SKIP_DIRS})
            if len(hits) <= 1:
                out.append(s.rel(f) + ":" + str(x[2] + 1) + ": " + x[1] + " " + x[0] + " is never referenced")
    return str(len(out)) + " unreferenced definition(s)" + ("\n" + "\n".join(out) if len(out) > 0 else "")


def t_largest_files(s, a):
    var base = s.path(a.get("path", ""))
    var rows = []
    for rel in fs_list_files(base, {"max": 50000, "skip": SKIP_DIRS}):
        var p = os_path_join(base, rel)
        try:
            rows.append([os_path_getsize(p), rel])
        except Exception as e:
            pass
    rows = sorted(rows, reverse=true)[0:int(a.get("limit", 15))]
    return "\n".join([string_ljust(_size_text(r[0]), 10) + r[1] for r in rows]) if len(rows) > 0 else "no files"


def _size_text(n):
    if n >= 1073741824:
        return str(round(n / 1073741824.0, 2)) + " GB"
    if n >= 1048576:
        return str(round(n / 1048576.0, 1)) + " MB"
    if n >= 1024:
        return str(round(n / 1024.0, 1)) + " KB"
    return str(n) + " B"


def t_todos(s, a):
    var hits = fs_todos(s.path(a.get("path", "")), ["TODO", "FIXME", "BUG", "HACK", "XXX"], 500)
    return str(len(hits)) + " tag(s)\n" + "\n".join([h[0] + ":" + str(h[1] + 1) + ": " + h[2] + " " + h[4] for h in hits])


def t_project_info(s, a):
    var files = fs_list_files(s.root, {"max": 20000, "skip": SKIP_DIRS})
    var exts = {}
    for f in files:
        var e = os_path_ext(f)
        exts[e] = exts.get(e, 0) + 1
    var top = sorted([[exts[e], e] for e in exts], reverse=true)[0:10]
    var stats = [0, 0, 0, 0, 0]
    var sizes = []
    for f in code_files(s)[0:3000]:
        var st = text_line_stats(string_split(read_file(f), "\n"))
        sizes.append([st[0], s.rel(f)])
        var k = 0
        while k < 5:
            stats[k] = stats[k] + st[k]
            k = k + 1
    var big = sorted(sizes, reverse=true)[0:8]
    return ("Project " + s.root + ": " + str(len(files)) + " files; by extension: " +
            ", ".join([x[1] + " " + str(x[0]) for x in top]) + "\ncode files: " + str(stats[0]) + " lines (" +
            str(stats[1]) + " code, " + str(stats[2]) + " comment, " + str(stats[3]) + " blank)" +
            "\nlargest code files:\n" + "\n".join(["  " + str(x[0]) + " lines  " + x[1] for x in big]))


# ── writing ──────────────────────────────────────────────────────────────────
def t_write_file(s, a):
    var n = s.write(a["path"], a["content"])
    return "not written" if n < 0 else "wrote " + s.rel(s.path(a["path"])) + " (" + str(n) + " line(s) changed)"


def t_edit_file(s, a):
    var text = s.read(a["path"])
    var old = a["old"]
    var cnt = string_count(text, old)
    if cnt == 0:
        raise ValueError("the text to replace is not in " + a["path"])
    var want = int(a.get("count", 1))
    if want == 1 and cnt > 1:
        raise ValueError("the text to replace occurs " + str(cnt) + " times in " + a["path"] + ": give more context or count=0 for all")
    var new = string_replace(text, old, a.get("new", "")) if want != 1 else string_replace_first(text, old, a.get("new", ""))
    var n = s.write(a["path"], new, "edit_file")
    return "not written" if n < 0 else "edited " + a["path"] + " (" + str(n) + " line(s) changed)"


def string_replace_first(text, old, new):
    var i = string_find(text, old)
    if i < 0:
        return text
    return string_slice(text, 0, i) + new + string_slice(text, i + len(old), len(text))


def string_count(text, sub):
    if sub == "":
        return 0
    var n = 0
    var i = string_find(text, sub)
    var base = 0
    while i >= 0:
        n = n + 1
        base = base + i + len(sub)
        i = string_find(string_slice(text, base, len(text)), sub)
    return n


def t_append_file(s, a):
    var text = s.read(a["path"]) if os_path_isfile(s.path(a["path"])) else ""
    if text != "" and not string_endswith(text, "\n"):
        text = text + "\n"
    var n = s.write(a["path"], text + a["text"] + "\n", "append_file")
    return "not written" if n < 0 else "appended to " + a["path"] + " (" + str(n) + " line(s) changed)"


def t_delete_lines(s, a):
    var lines = string_split(s.read(a["path"]), "\n")
    var first = int(a["start"])
    var last = int(a.get("end", first))
    if first < 1 or last < first or last > len(lines) - (1 if len(lines) > 0 and lines[len(lines) - 1] == "" else 0):
        raise ValueError("lines " + str(first) + "-" + str(last) + " are not in " + a["path"] + " (" + str(len(lines)) + " lines)")
    var gone = lines[first - 1:last]
    var n = s.write(a["path"], "\n".join(lines[0:first - 1] + lines[last:]), "delete_lines")
    return "not written" if n < 0 else "deleted " + str(len(gone)) + " line(s) of " + a["path"] + ": " + " / ".join([string_strip(g) for g in gone])[0:100]


def t_replace_in_files(s, a):
    var files = code_files(s, a.get("path", "")) if a.get("include", "") == "" else [s.path(h) for h in fs_list_files(s.root, {"max": 20000, "skip": SKIP_DIRS}) if fnmatch(os_path_basename(h), a["include"])]
    var total = 0
    var nfiles = 0
    for f in files:
        var hits = search_in(f, a["old"], {"word": a.get("word", true), "case": true, "max": 10000}) if os_path_isfile(f) else []
        if len(hits) == 0:
            continue
        var lines = string_split(read_file(f), "\n")
        # last hit first, so earlier columns stay valid
        for h in sorted(hits, key=lambda h: h[1] * 1000000 + h[2], reverse=true):
            var ln = lines[h[1]]
            lines[h[1]] = string_slice(ln, 0, h[2]) + a["new"] + string_slice(ln, h[2] + h[4], len(ln))
        if s.write(f, "\n".join(lines), "replace_in_files") >= 0:
            total = total + len(hits)
            nfiles = nfiles + 1
    return "replaced " + str(total) + " occurrence(s) in " + str(nfiles) + " file(s)"


class _MemTransport:
    def __init__(self):
        self.out = []
        self.closed = false

    def write_message(self, m):
        self.out.append(m)

    def write_raw(self, t):
        self.out.append(json_decode(t))

    def pending(self):
        return false

    def read_message(self, timeout=none):
        return none


def _file_uri(p):
    var q = string_replace(os_path_abspath(p), "\\", "/")
    return ("file://" if string_startswith(q, "/") else "file:///") + q


def lsp_rename(s, name, new):
    """Scope-correct rename through lib/nylsp's server in memory: every
    reference the binding analysis resolves to the definition, in every
    file of the workspace - never a string, a comment or another scope's
    variable of the same name. {path: new text} or none."""
    var ag = agent_of(s)
    var found = ag.model.find(name)
    if len(found) == 0:
        return none
    var d = found[0]
    var path = ag._path(d.rel)
    var lines = string_split(read_file(path), "\n")
    var row = d.line - 1
    var col = string_find(lines[row], " " + string_split(name, ".")[-1]) + 1
    if col <= 0:
        return none
    var t = _MemTransport()
    var srv = _lsp.Server(t)
    srv.handle({"jsonrpc": "2.0", "id": 1, "method": "initialize",
                "params": {"rootUri": _file_uri(s.root), "capabilities": {"general": {"positionEncodings": ["utf-32"]}}}})
    srv.handle({"jsonrpc": "2.0", "method": "initialized", "params": {}})
    var files = code_files(s)
    for f in files:
        srv.handle({"jsonrpc": "2.0", "method": "textDocument/didOpen",
                    "params": {"textDocument": {"uri": _file_uri(f), "languageId": "python" if os_path_ext(f) == ".py" else "nython",
                                                "version": 1, "text": read_file(f)}}})
    srv.handle({"jsonrpc": "2.0", "id": 2, "method": "textDocument/rename",
                "params": {"textDocument": {"uri": _file_uri(path)}, "position": {"line": row, "character": col}, "newName": new}})
    var res = none
    for m in t.out:
        if m.get("id") == 2:
            res = m
    if res == none or res.get("result") == none:
        return none
    var out = {}
    var changes = res["result"].get("changes", {})
    for uri in changes:
        var fp = string_slice(uri, 7, len(uri))
        if string_startswith(fp, "/") and len(fp) > 2 and string_slice(fp, 2, 3) == ":":
            fp = string_slice(fp, 1, len(fp))
        var fl = string_split(read_file(fp), "\n")
        var edits = sorted(changes[uri], key=lambda e: e["range"]["start"]["line"] * 1000000 + e["range"]["start"]["character"], reverse=true)
        for e in edits:
            var r0 = e["range"]["start"]
            var r1 = e["range"]["end"]
            var ln = fl[r0["line"]]
            fl[r0["line"]] = string_slice(ln, 0, r0["character"]) + e["newText"] + string_slice(ln, r1["character"], len(ln))
        out[fp] = "\n".join(fl)
    return out


def t_rename_symbol(s, a):
    var old = a["old"]
    var new = a["new"]
    if not _is_ident(new):
        raise ValueError("'" + new + "' is not an identifier")
    var edits = none
    try:
        edits = lsp_rename(s, old, new)
    except Exception as e:
        edits = none
    var how = "scope-aware"
    if edits == none or len(edits) == 0:
        # a whole-word rename of identifiers (strings and comments kept)
        how = "token"
        edits = {}
        for f in code_files(s):
            var text = read_file(f)
            var nt = rename_tokens(text, old, new)
            if nt != text:
                edits[f] = nt
    if len(edits) == 0:
        return "No occurrence of " + old + " to rename."
    var n = 0
    for f in sorted(edits):
        if s.write(f, edits[f], "rename_symbol") >= 0:
            n = n + 1
    s.topic = new
    return "renamed " + old + " -> " + new + " in " + str(n) + " file(s) (" + how + ")"


def _is_ident(w):
    if w == "":
        return false
    var i = 0
    while i < len(w):
        var c = string_slice(w, i, i + 1)
        if not ((c >= "a" and c <= "z") or (c >= "A" and c <= "Z") or c == "_" or (i > 0 and c >= "0" and c <= "9")):
            return false
        i = i + 1
    return true


def rename_tokens(text, old, new):
    """Whole identifiers equal to `old` outside strings and comments."""
    var out = []
    var i = 0
    var n = len(text)
    var q = ""
    while i < n:
        var c = string_slice(text, i, i + 1)
        if q != "":
            var t3 = string_slice(text, i, i + len(q))
            if t3 == q:
                out.append(q)
                i = i + len(q)
                q = ""
                continue
            if c == "\\":
                out.append(string_slice(text, i, i + 2))
                i = i + 2
                continue
            if c == "\n" and len(q) == 1:
                q = ""
            out.append(c)
            i = i + 1
            continue
        if c == "#":
            var e = string_find(string_slice(text, i, n), "\n")
            var end = n if e < 0 else i + e
            out.append(string_slice(text, i, end))
            i = end
            continue
        if c == "\"" or c == "'":
            var t3b = string_slice(text, i, i + 3)
            q = t3b if t3b == c + c + c else c
            out.append(q)
            i = i + len(q)
            continue
        if _is_ident(c):
            var j = i
            while j < n and _is_ident("a" + string_slice(text, j, j + 1)):
                j = j + 1
            var w = string_slice(text, i, j)
            out.append(new if w == old else w)
            i = j
            continue
        out.append(c)
        i = i + 1
    return "".join(out)


def _apply_reply(s, rep, tool):
    if rep.new_text == none or rep.path == "":
        return reply_text(rep)
    var n = s.write(rep.path, rep.new_text, tool)
    if n >= 0:
        agent_of(s).file_changed(rep.path)
    return reply_text(rep) + ("\napplied" if n >= 0 else "\nnot applied")


def t_fix_file(s, a):
    var p = s.path(a["path"])
    var out = []
    # 1. syntax errors: the parser's least-cost repair, one at a time
    var tries = 0
    while tries < 8:
        var text = read_file(p)
        var reps = []
        try:
            reps = _ny_syntax_repairs(text, p)
        except Exception as e:
            reps = []
        if len(reps) == 0 or len(reps[0][4]) == 0:
            break
        var cand = reps[0][4][0]
        var lines = string_split(text, "\n")
        for o in sorted(cand[2], key=lambda o: o[1] * 100000 + o[2], reverse=true):
            var ln = lines[o[1] - 1]
            if o[0] == "insert":
                lines[o[1] - 1] = string_slice(ln, 0, o[2]) + o[3] + string_slice(ln, o[2], len(ln))
            elif o[0] == "delete" and string_find(o[3], "\n") < 0:
                lines[o[1] - 1] = string_slice(ln, 0, o[2]) + string_slice(ln, o[2] + len(o[3]), len(ln))
        var nt = "\n".join(lines)
        if nt == text:
            break
        out.append("syntax: " + reps[0][1] + " at line " + str(reps[0][2]) + " -> " + cand[0] + ("  (a placeholder `_` was inserted: replace it with what you meant)" if string_find(cand[0], "insert a name") >= 0 else ""))
        # a repair is written even though the file did not parse before
        if s.write(p, nt, "fix_file") < 0:
            break
        tries = tries + 1
    # 2. the agent's mechanical fixes
    if parses(read_file(p), p):
        var rep = agent_of(s).fix(p)
        out.append(_apply_reply(s, rep, "fix_file"))
    else:
        out.append("the file still does not parse: " + t_check(s, {"path": a["path"]}))
        raise RuntimeError("\n".join(out) + "\nfix_file: no repair makes " + s.rel(p) + " parse; it needs a human")
    return "\n".join(out)


def t_add_docstrings(s, a):
    var target = a["target"]
    var ag = agent_of(s)
    var names = []
    var tp = s.path(target)
    if os_path_isfile(tp):
        for x in ny_symbols(string_split(read_file(tp), "\n")):
            if (x[1] == "function" or x[1] == "method") and not string_startswith(x[0], "_"):
                names.append([x[0], x[4]])
    else:
        names.append([target, ""])
    var done = 0
    var skipped = []
    for nm in names:
        var q = nm[0] if nm[1] == "" else nm[1] + "." + nm[0]
        var f = ag.model.find_function(q)
        if f == none:
            f = ag.model.find_function(nm[0])
        if f == none:
            skipped.append(q)
            continue
        if f.doc != none and string_strip(f.doc) != "":
            skipped.append(q + " (has one)")
            continue
        var rep = ag.doc(q if ag.model.find_function(q) != none else nm[0])
        if rep.new_text != none and s.write(rep.path, rep.new_text, "add_docstrings") >= 0:
            ag.file_changed(rep.path)
            done = done + 1
    return "docstrings added: " + str(done) + ("; skipped: " + ", ".join(skipped) if len(skipped) > 0 else "")


def t_format_file(s, a):
    var p = s.path(a["path"])
    var text = read_file(p)
    var res = text_format_nython(text, "    ", {})
    var nt = res if isinstance(res, str) else res[0]
    var n = s.write(p, nt, "format_file")
    return "formatted " + s.rel(p) + " (" + str(max(n, 0)) + " line(s) changed)"


def t_create_class(s, a):
    var name = a["name"]
    var path = s.path(a.get("path", "") if a.get("path", "") != "" else string_lower(name) + ".ny")
    var base = a.get("base", "")
    var methods = [string_strip(m) for m in string_split(a.get("methods", ""), ",") if string_strip(m) != ""]
    var fields = [string_strip(m) for m in string_split(a.get("fields", ""), ",") if string_strip(m) != ""]
    var lines = ["class " + name + ("(" + base + ")" if base != "" else "") + ":",
                 "    \"\"\"" + (a.get("doc", "") if a.get("doc", "") != "" else name + ".") + "\"\"\"", ""]
    lines.append("    def __init__(self" + "".join([", " + f for f in fields]) + "):")
    if base != "":
        lines.append("        super().__init__()")
    for f in fields:
        lines.append("        self." + f + " = " + f)
    if len(fields) == 0 and base == "":
        lines.append("        pass")
    for m in methods:
        var mname = string_split(m, "(")[0]
        var margs = ""
        if string_find(m, "(") >= 0:
            margs = string_strip(string_slice(m, string_find(m, "(") + 1, len(m) - (1 if string_endswith(m, ")") else 0)))
        lines.append("")
        lines.append("    def " + mname + "(self" + (", " + margs if margs != "" else "") + "):")
        lines.append("        raise NotImplementedError(\"" + name + "." + mname + "\")")
    var existing = read_file(path) if os_path_isfile(path) else ""
    var text = existing + ("\n\n" if existing != "" and not string_endswith(existing, "\n\n") else "") + "\n".join(lines) + "\n"
    var n = s.write(path, text, "create_class")
    s.topic = name
    return "class " + name + " written to " + s.rel(path) if n >= 0 else "not written"


def t_create_function(s, a):
    var name = a["name"]
    var path = s.path(a.get("path", "") if a.get("path", "") != "" else s.current_file if s.current_file != "" else "main.ny")
    var params = a.get("params", "")
    var body = a.get("body", "")
    var lines = ["def " + name + "(" + params + "):"]
    if a.get("doc", "") != "":
        lines.append("    \"\"\"" + a["doc"] + "\"\"\"")
    if body != "":
        for b in string_split(body, "\n"):
            lines.append("    " + b)
    else:
        lines.append("    raise NotImplementedError(\"" + name + "\")")
    var existing = read_file(path) if os_path_isfile(path) else ""
    var sep = "" if existing == "" else ("\n\n" if string_endswith(existing, "\n") else "\n\n\n")
    var n = s.write(path, existing + sep + "\n".join(lines) + "\n", "create_function")
    s.topic = name
    return "function " + name + " written to " + s.rel(path) if n >= 0 else "not written"


def t_delete_file(s, a):
    return "deleted " + a["path"] if s.delete(a["path"]) else "not deleted"


# ── running ──────────────────────────────────────────────────────────────────
def nython_exe():
    var e = getattr(sys, "executable", "")
    if e != "" and e != none:
        return e
    return "nython"


def t_run_file(s, a):
    var p = s.path(a["path"])
    var argv = [nython_exe(), p]
    if a.get("vm", false):
        argv = [nython_exe(), "--vm", p]
    for x in string_split(a.get("args", ""), " "):
        if x != "":
            argv.append(x)
    var r = os_run(argv, cwd=s.root, timeout=int(a.get("timeout", 60)), input="")
    return "exit " + str(r["code"]) + "\n" + _cap(r["stdout"] + (("\n[stderr]\n" + r["stderr"]) if r["stderr"] != "" else ""), 20000)


def t_run_tests(s, a):
    var p = a.get("path", "")
    var files = []
    if p != "" and os_path_isfile(s.path(p)):
        files = [s.path(p)]
    else:
        for f in code_files(s, p):
            var b = os_path_basename(f)
            if string_startswith(b, "test_") or string_endswith(string_split(b, ".")[0], "_test"):
                files.append(f)
    if len(files) == 0:
        return "No test files (test_*.ny / *_test.ny / test_*.py) found."
    var out = []
    var failed = 0
    for f in files[0:100]:
        var r = os_run([nython_exe(), f], cwd=os_path_dirname(f), timeout=int(a.get("timeout", 120)), input="")
        var tail = [l for l in string_split(r["stdout"] + "\n" + r["stderr"], "\n") if string_strip(l) != ""]
        var ok = r["code"] == 0 and not any(string_find(l, " failed") >= 0 and string_find(l, " 0 failed") < 0 for l in tail[len(tail) - 3:])
        if not ok:
            failed = failed + 1
        out.append(("PASS " if ok else "FAIL ") + s.rel(f) + ("" if ok else "\n    " + "\n    ".join(tail[max(len(tail) - 6, 0):])))
    return str(len(files) - failed) + " passed, " + str(failed) + " failed\n" + "\n".join(out)


def t_generate_tests(s, a):
    var rep = agent_of(s).test(a["symbol"])
    if rep.path != "":
        s.changes.append([rep.path, none, read_file(rep.path) if os_path_isfile(rep.path) else ""])
    return reply_text(rep)


def t_shell(s, a):
    var r = os_run(a["command"], cwd=s.path(a.get("cwd", "")), timeout=int(a.get("timeout", 120)), input="")
    return "exit " + str(r["code"]) + "\n" + _cap(r["stdout"] + (("\n[stderr]\n" + r["stderr"]) if r["stderr"] != "" else ""), 20000)


# ── git ──────────────────────────────────────────────────────────────────────
def _git(s, args):
    var r = os_run(["git", "-C", s.root] + args, timeout=60, input="")
    return r["stdout"] + r["stderr"]


def t_git_status(s, a):
    return _git(s, ["status", "--short", "--branch"])


def t_git_diff(s, a):
    return _cap(_git(s, ["diff"] + ([a["path"]] if a.get("path", "") != "" else [])))


def t_git_log(s, a):
    return _git(s, ["log", "--oneline", "-n", str(int(a.get("count", 15)))])


def t_git_branch(s, a):
    var name = a["name"]
    if not _is_ident(string_replace(string_replace(name, "-", "_"), "/", "_")) and not re_branch_ok(name):
        raise ValueError("not a branch name: " + name)
    if a.get("create", true):
        return _git(s, ["checkout", "-b", name])
    return _git(s, ["checkout", name])


def re_branch_ok(name):
    for ch in name:
        if not (ch.isalnum() or ch in "-_/."):
            return false
    return len(name) > 0 and not string_startswith(name, "-")


def t_git_commit(s, a):
    _git(s, ["add", "-A"] if a.get("all", true) else ["add", "-u"])
    return _git(s, ["commit", "-m", a["message"]])


# ── the machine (lib/psutil and lib/nysys when present) ──────────────────────
def _psutil():
    try:
        import psutil
        return psutil
    except Exception as e:
        return none


def _nysys():
    try:
        import nysys
        return nysys
    except Exception as e:
        return none


def _gb(n):
    return str(round(n / 1073741824.0, 2)) + " GB"


def _proc_kv(path):
    var d = {}
    if not os_path_isfile(path):
        return d
    for ln in string_split(read_file(path), "\n"):
        var i = string_find(ln, ":")
        if i > 0:
            d[string_strip(string_slice(ln, 0, i))] = string_strip(string_slice(ln, i + 1, len(ln)))
    return d


def _kb(v):
    return int(string_split(v, " ")[0]) * 1024


def native_system_info():
    """The machine without psutil: /proc and df/nvidia-smi where they exist."""
    var out = []
    var mi = _proc_kv("/proc/meminfo")
    if mi.has_key("MemTotal"):
        var tot = _kb(mi["MemTotal"])
        var av = _kb(mi.get("MemAvailable", mi.get("MemFree", "0 kB")))
        out.append("memory: " + _gb(tot - av) + " used of " + _gb(tot) + " (" + str(round((tot - av) * 100.0 / tot, 1)) + "%)")
        if mi.has_key("SwapTotal") and _kb(mi["SwapTotal"]) > 0:
            out.append("swap: " + _gb(_kb(mi["SwapTotal"]) - _kb(mi["SwapFree"])) + " used of " + _gb(_kb(mi["SwapTotal"])))
    if os_path_isfile("/proc/loadavg"):
        out.append("load average: " + string_strip(read_file("/proc/loadavg"))[0:14])
    var ci = _proc_kv("/proc/cpuinfo")
    if ci.has_key("model name"):
        out.append("cpu model: " + ci["model name"])
    if os_path_isfile("/proc/uptime"):
        out.append("uptime: " + str(round(float(string_split(read_file("/proc/uptime"), " ")[0]) / 3600.0, 1)) + " h")
    var df = os_run(["df", "-hP", "-x", "tmpfs", "-x", "devtmpfs", "-x", "squashfs", "-x", "overlay"], timeout=10, input="")
    if df["code"] == 0:
        for ln in string_split(df["stdout"], "\n")[1:8]:
            var f = [x for x in string_split(ln, " ") if x != ""]
            if len(f) >= 6:
                out.append("disk " + f[5] + ": " + f[2] + " used of " + f[1] + " (" + f[4] + ")")
    for bat in fs_list_files("/sys/class/power_supply", {"max": 20, "depth": 1}) if os_path_isdir("/sys/class/power_supply") else []:
        if string_endswith(bat, "/capacity"):
            out.append("battery " + string_split(bat, "/")[0] + ": " + string_strip(read_file("/sys/class/power_supply/" + bat)) + "%")
    var gp = os_run(["nvidia-smi", "--query-gpu=name,memory.used,memory.total,utilization.gpu", "--format=csv,noheader"], timeout=10, input="") if os_which("nvidia-smi") else none
    if gp != none and gp["code"] == 0:
        for ln in string_split(gp["stdout"], "\n"):
            if string_strip(ln) != "":
                out.append("gpu: " + string_strip(ln))
    return out


def t_system_info(s, a):
    var p = _psutil()
    var out = ["platform: " + os_platform() + ", cpus: " + str(os_cpu_count())]
    if p == none:
        return "\n".join(out + native_system_info())
    if p != none:
        var vm = p.virtual_memory()
        out.append("memory: " + _gb(vm.used) + " used of " + _gb(vm.total) + " (" + str(vm.percent) + "%)")
        out.append("cpu: " + str(p.cpu_percent(0.2)) + "% busy, load " + str(p.getloadavg() if hasattr(p, "getloadavg") else "?"))
        for part in p.disk_partitions()[0:8]:
            try:
                var u = p.disk_usage(part.mountpoint)
                out.append("disk " + part.mountpoint + ": " + _gb(u.used) + " used of " + _gb(u.total) + " (" + str(u.percent) + "%)")
            except Exception as e:
                pass
        var b = p.sensors_battery() if hasattr(p, "sensors_battery") else none
        if b != none:
            out.append("battery: " + str(b.percent) + "%" + (" charging" if b.power_plugged else ""))
        out.append("up since: " + time_iso(p.boot_time()) if isinstance(p.boot_time(), (int, float)) else "")
    var ns = _nysys()
    if ns != none and hasattr(ns, "gpus"):
        for g in ns.gpus():
            out.append("gpu: " + str(g))
    return "\n".join([l for l in out if l != ""])


def t_processes(s, a):
    var p = _psutil()
    if p == none:
        var ps = os_run(["ps", "-eo", "pid,pcpu,pmem,comm", "--sort=-" + ("pmem" if a.get("sort", "cpu") == "memory" else "pcpu")], timeout=10, input="")
        if ps["code"] != 0:
            return "ps is not available: " + ps["stderr"]
        var ls = [l for l in string_split(ps["stdout"], "\n") if string_strip(l) != ""]
        return "\n".join(["PID     CPU%   MEM%   NAME"] + ls[1:1 + int(a.get("limit", 15))])
    var key = a.get("sort", "cpu")
    var rows = []
    var procs = list(p.process_iter(["pid", "name", "username", "memory_percent"]))
    for pr in procs:
        try:
            pr.cpu_percent(none)
        except Exception as e:
            pass
    time_sleep(0.3)
    for pr in procs:
        try:
            rows.append([pr.pid, pr.info.get("name", ""), pr.cpu_percent(none), pr.info.get("memory_percent", 0.0) or 0.0])
        except Exception as e:
            pass
    var idx = 2 if key == "cpu" else 3
    rows = sorted(rows, key=lambda r: r[idx], reverse=true)[0:int(a.get("limit", 15))]
    return "PID     CPU%   MEM%   NAME\n" + "\n".join([string_ljust(str(r[0]), 8) + string_ljust(str(round(r[2], 1)), 7) + string_ljust(str(round(r[3], 1)), 7) + r[1] for r in rows])


def string_ljust(t, n):
    return t + " " * max(n - len(t), 0)


def t_kill_process(s, a):
    var ns = _nysys()
    var pid = int(a["pid"])
    var sig = a.get("signal", "term")
    if ns != none and hasattr(ns, "kill_process"):
        ns.kill_process(pid, sig)
        ns.record_event("kill", pid=pid, signal=sig)
    else:
        os_kill(pid, 9 if sig == "kill" else 15)
    return "sent " + sig + " to " + str(pid)


def _need_sys():
    var ns = _nysys()
    if ns == none:
        raise ImportError("nysys needs psutil (lib/psutil.ny)")
    return ns


def t_system_overview(s, a):
    """The snapshot an agent reasons over, then the advice it implies."""
    var ns = _need_sys()
    var snap = ns.snapshot()
    var out = ns.describe(snap)
    for h in snap["top_cpu"][0:3]:
        out.append("busy: " + str(h["name"]) + " (" + str(h["pid"]) + ") " + str(round(h["cpu"], 1)) + "% cpu")
    for sg in ns.advise(snap):
        out.append("advice (" + str(sg.confidence) + "): " + sg.reason + " -> " + sg.action + " " + str(sg.args))
    return "\n".join(out)


def t_process_info(s, a):
    var ps = _psutil()
    if ps == none:
        return "psutil is not available"
    try:
        var p = ps.Process(int(a["pid"]))
        var d = p.as_dict(["pid", "name", "status", "username", "ppid", "num_threads", "nice", "create_time", "cmdline", "cwd", "exe"], ad_value="?")
        d["cpu_percent"] = p.cpu_percent(0.2)
        d["rss"] = p.memory_info().rss
        d["children"] = [c.pid for c in p.children()]
        try:
            d["open_files"] = [f.path for f in p.open_files()][0:10]
            d["connections"] = [str(c.laddr) + " " + str(c.status) for c in p.net_connections()][0:10]
        except Exception as e:
            pass
        return "\n".join([k + ": " + str(d[k]) for k in sorted(d)])
    except Exception as e:
        return "process " + str(a["pid"]) + ": " + str(e)


def t_disk_usage(s, a):
    var ps = _psutil()
    if ps == none:
        return "psutil is not available"
    var u = ps.disk_usage(a.get("path", "."))
    return a.get("path", ".") + ": " + _gb(u.used) + " used of " + _gb(u.total) + " (" + str(u.percent) + "%), " + _gb(u.free) + " free"


def t_net_connections(s, a):
    var ps = _psutil()
    if ps == none:
        return "psutil is not available"
    var names = {}
    var rows = []
    for c in ps.net_connections(a.get("kind", "inet")):
        var st = c.status if c.status != none else ""
        if a.get("listening", false) and st != "LISTEN" and not (c.laddr and not c.raddr and st == "NONE"):
            continue
        if a.get("port", 0) and not (c.laddr and c.laddr[1] == int(a["port"])):
            continue
        var who = "?"
        if c.pid != none:
            if not names.has_key(c.pid):
                try:
                    names[c.pid] = ps.Process(c.pid).name()
                except Exception as e:
                    names[c.pid] = "?"
            who = names[c.pid] + " (" + str(c.pid) + ")"
        rows.append(who + "  " + str(c.laddr) + " -> " + str(c.raddr if c.raddr else "-") + " " + st)
    return "\n".join(rows[0:int(a.get("limit", 40))]) if len(rows) > 0 else "no connections"


def t_listening_ports(s, a):
    var ns = _need_sys()
    var rows = ns.listening_ports()
    if a.get("port", 0):
        rows = [r for r in rows if r["port"] == int(a["port"])]
    if len(rows) == 0:
        return "nothing listens on port " + str(a["port"]) if a.get("port", 0) else "no listening sockets"
    var out = ["PROTO  ADDRESS:PORT                PID     PROCESS"]
    for r in rows[0:int(a.get("limit", 60))]:
        out.append(string_ljust(r["proto"], 7) + string_ljust(str(r["addr"]) + ":" + str(r["port"]), 26) + string_ljust(str(r["pid"]) if r["pid"] != none else "-", 8) + (str(r["name"]) if r["name"] != none else "(hidden)") + ("  " + r["cmdline"] if r["cmdline"] != "" and a.get("verbose", false) else ""))
    return "\n".join(out)


def _hog(ns, by):
    """The biggest unprotected process by cpu or memory: [pid, name, cpu, memory %, rss] or none."""
    var snap = ns.snapshot(top=8, interval=0.3)
    var pol = ns.Policy()
    var prot = ns._protected_pids()
    var rows = snap["top_memory"] if by == "memory" else snap["top_cpu"]
    for r in rows:
        if r["pid"] in prot:
            continue
        if pol.protected_reason(r["pid"], r["name"], _cmd_of(r["pid"])) != "":
            continue
        return r
    return none


def _cmd_of(pid):
    var ps = _psutil()
    try:
        return ps.Process(pid).cmdline()
    except Exception as e:
        return []


def _confirm_guess(s, what, question):
    """"The biggest hog" is a guess about what the person means: whatever the mode (even yes),
    the process is named and a typed y is needed; no answer (end of input) is a no.  "" when
    confirmed, else why not."""
    try:
        sys.audit("nyx.tool.confirm", what)
    except Exception as e:
        return "denied by the audit policy: " + str(e)
    var ans = string_lower(string_strip(s.question(question)))
    if ans != "y" and ans != "yes":
        return "not confirmed"
    return ""


def _by_name(ns, name):
    """The busiest unprotected process whose name contains `name`: [row, how many matched] or none."""
    var ps = _psutil()
    var pol = ns.Policy()
    var prot = ns._protected_pids()
    var found = []
    for p in ps.process_iter(["pid", "name", "cmdline"]):
        try:
            if string_find(string_lower(p.info.get("name") or ""), string_lower(name)) >= 0 and p.pid not in prot and pol.protected_reason(p.pid, p.info.get("name") or "", p.info.get("cmdline") or []) == "":
                p.cpu_percent(none)
                found.append(p)
        except Exception as e:
            pass
    if len(found) == 0:
        return none
    time_sleep(0.3)
    var best = none
    for p in found:
        try:
            var c = p.cpu_percent(none)
            if best == none or c > best["cpu"]:
                best = {"pid": p.pid, "name": p.name(), "cpu": c, "memory": 0.0, "rss": 0}
        except Exception as e:
            pass
    return [best, len(found)] if best != none else none


def t_limit_process(s, a):
    var ns = _need_sys()
    var pid = a.get("pid", 0)
    if not pid and a.get("name", "") != "":
        var bn = _by_name(ns, a["name"])
        if bn == none:
            return "no unprotected process named " + a["name"]
        if s.mode == "plan":
            return "plan mode: would limit " + bn[0]["name"] + " (pid " + str(bn[0]["pid"]) + ")"
        var whyn = _confirm_guess(s, "limit " + bn[0]["name"] + " (pid " + str(bn[0]["pid"]) + ")", "Limit " + bn[0]["name"] + " (pid " + str(bn[0]["pid"]) + ", the busiest of " + str(bn[1]) + " processes with that name) to " + str(a["percent"]) + "% ? Type y to confirm > ")
        if whyn != "":
            return "not limited: " + whyn
        pid = bn[0]["pid"]
    if not pid:
        var h = _hog(ns, a.get("by", "cpu"))
        if h == none:
            return "no unprotected process to limit"
        if s.mode == "plan":
            return "plan mode: would limit " + h["name"] + " (pid " + str(h["pid"]) + ")"
        var why = _confirm_guess(s, "limit " + h["name"] + " (pid " + str(h["pid"]) + ")", "Limit " + h["name"] + " (pid " + str(h["pid"]) + ", " + str(round(h["cpu"], 1)) + "% cpu) to " + str(a["percent"]) + "% ? Type y to confirm > ")
        if why != "":
            return "not limited: " + why
        pid = h["pid"]
    pid = int(pid)
    var secs = float(a.get("seconds", 30))
    if a.get("background", false):
        var job = ns.spawn_job("limit", {"pid": pid, "percent": float(a["percent"])}, secs)
        return "limiting process " + str(pid) + " to " + str(a["percent"]) + "% cpu for " + str(secs) + " s in the background: job " + job["id"] + " (status " + job["status"] + ", helper pid " + str(job["pid"]) + "); `jobs` lists it, `stop job " + job["id"] + "` ends it early"
    var g = ns.Governor()
    g.limit_cpu(pid, float(a["percent"]))
    g.run(secs)
    var rate = g.rate(pid)
    g.close()
    ns.record_event("limit_cpu", pid=pid, percent=float(a["percent"]), seconds=secs)
    return "process " + str(pid) + " held to " + str(a["percent"]) + "% cpu for " + str(secs) + " s (last measured " + (str(round(rate, 1)) if rate != none else "gone") + "%); released and continued"


def t_cap_memory(s, a):
    var ns = _need_sys()
    var g = ns.Governor()
    var pid = int(a["pid"])
    g.cap_memory(pid, int(float(a["megabytes"]) * 1048576), a.get("action", "term"), 3)
    g.run(float(a.get("seconds", 30)))
    var ev = [e[3] for e in g.events if e[1] == "cap-hit"]
    g.close()
    return "memory cap of " + str(a["megabytes"]) + " MB on " + str(pid) + ": " + ("; ".join(ev) if len(ev) > 0 else "never exceeded")


def t_set_priority(s, a):
    var ns = _need_sys()
    var old = ns.set_priority(int(a["pid"]), int(a["nice"]))
    ns.record_event("renice", pid=int(a["pid"]), old=old, nice=int(a["nice"]))
    return "process " + str(a["pid"]) + " nice " + str(old) + " -> " + str(a["nice"])


def t_resource_watch(s, a):
    var ns = _need_sys()
    var m = ns.ResourceMonitor()
    var alerts = m.watch(float(a.get("seconds", 10)), 1.0)
    if len(alerts) == 0:
        return "nothing unusual in " + str(a.get("seconds", 10)) + " s"
    return "\n".join([al.kind + ": " + al.message for al in alerts])


# ── the machine, round 92: autopilot, jobs, watching, disk, power, services ────
def _secs(n, unit):
    var u = string_lower(unit) if unit != none else "s"
    if string_startswith(u, "h"):
        return float(n) * 3600.0
    if string_startswith(u, "m") and not string_startswith(u, "ms"):
        return float(n) * 60.0
    if string_startswith(u, "d"):
        return float(n) * 86400.0
    return float(n)


def t_autopilot_start(s, a):
    var ns = _need_sys()
    for j in ns.list_jobs():
        if j["kind"] == "autopilot":
            return "the autopilot is already running as job " + j["id"] + " (`autopilot stop` first to change its policy)"
    var pd = {}
    if a.get("policy", "") != "":
        pd = ns.Policy.load(s.path(a["policy"])).to_dict() if os_path_isfile(s.path(a["policy"])) else json_decode(a["policy"])
    var live = not a.get("dry_run", true)
    pd["dry_run"] = not live
    if a.get("interval", 0):
        pd["interval"] = float(a["interval"])
    if a.get("runaway_cpu", 0):
        pd["runaway_cpu"] = float(a["runaway_cpu"])
    if a.get("allow_terminate", false):
        pd["allow_actions"] = ns.Policy(**{k: v for k, v in pd.items() if k != "dry_run"}).allow_actions + ["terminate"]
    var pol = ns.Policy(**pd)
    var secs = float(a["seconds"]) if a.get("seconds", 0) else none
    var job = ns.spawn_job("autopilot", {"policy": pol.to_dict(), "log": ns.decision_log_path()}, secs)
    return "autopilot started as job " + job["id"] + " (" + ("LIVE: it acts" if live else "dry run: it only logs what it would do") + "; every " + str(pol.interval) + " s; actions: " + ", ".join(pol.allow_actions) + "). Decisions: " + ns.decision_log_path() + ". `autopilot status` shows them, `autopilot stop` ends it and undoes what it changed."


def t_autopilot_stop(s, a):
    var ns = _need_sys()
    var out = []
    for j in ns.list_jobs():
        if j["kind"] == "autopilot":
            out.append("job " + j["id"] + ": " + ns.stop_job(j["id"]))
    return "\n".join(out) if len(out) > 0 else "the autopilot is not running"


def t_autopilot_status(s, a):
    var ns = _need_sys()
    var out = []
    var live = [j for j in ns.list_jobs() if j["kind"] == "autopilot"]
    if len(live) == 0:
        out.append("the autopilot is not running")
    for j in live:
        out.append("autopilot job " + j["id"] + " (helper " + str(j["pid"]) + "), " + ("dry run" if j["spec"]["policy"]["dry_run"] else "LIVE"))
    var log = ns.read_jsonl(ns.decision_log_path(), limit=400)
    var ds = [d for d in log if d.get("kind") in ["decision", "undo", "skipped"]]
    out.append(str(len(ds)) + " decision(s) in the log; the last " + str(min(len(ds), int(a.get("limit", 8)))) + ":")
    for d in ds[len(ds) - min(len(ds), int(a.get("limit", 8))):]:
        out.append("  " + time_iso(d["t"]) + "  " + ns._event_text(d))
    return "\n".join(out)


def t_autopilot_policy(s, a):
    var ns = _need_sys()
    var pd = ns.Policy().to_dict()
    for j in ns.list_jobs():
        if j["kind"] == "autopilot":
            pd = j["spec"]["policy"]
    var out = []
    for k in sorted(pd):
        if k in ["protected_names", "protected_cmdline"]:
            out.append(k + ": " + str(len(pd[k])) + " entries (" + ", ".join(pd[k][0:5]) + ", ...)")
        else:
            out.append(k + ": " + str(pd[k]))
    return "\n".join(out)


def t_jobs(s, a):
    var ns = _need_sys()
    var js = ns.list_jobs(live_only=not a.get("all", false))
    if len(js) == 0:
        return "no background jobs" + ("" if a.get("all", false) else " running")
    var out = ["JOB                    KIND       STATUS     TARGET / DETAIL"]
    for j in js:
        out.append(string_ljust(j["id"], 23) + string_ljust(j["kind"], 11) + string_ljust(j["status"], 11) + (("pid " + str(j["target"])) if j.get("target") else "") + ("  " + j.get("detail", "") if not j.get("alive", false) else ""))
    return "\n".join(out)


def t_stop_job(s, a):
    var ns = _need_sys()
    var ids = [a["id"]]
    if a["id"] == "all":
        ids = [j["id"] for j in ns.list_jobs()]
    var out = []
    for i in ids:
        out.append("job " + i + ": " + ns.stop_job(i))
    return "\n".join(out) if len(out) > 0 else "no background jobs running"


def t_watch_alert(s, a):
    var ns = _need_sys()
    var secs = float(a.get("seconds", 60))
    if a.get("background", false):
        var job = ns.spawn_job("watch", {"metric": a["metric"], "threshold": float(a["threshold"]), "below": a.get("below", false), "path": a.get("path", "."), "every": 1.0}, secs)
        return "watching " + a["metric"] + " in the background (job " + job["id"] + ", up to " + str(secs) + " s); an alert goes to the event log (`what changed`) and the job's log"
    var r = ns.watch_threshold(a["metric"], float(a["threshold"]), secs, 1.0, a.get("below", false), a.get("path", "."))
    if r["triggered"]:
        ns.record_event("alert", metric=a["metric"], value=r["value"], threshold=float(a["threshold"]))
        return "ALERT: " + a["metric"] + " is " + str(round(r["value"], 1)) + " (" + ("under" if a.get("below", false) else "above") + " " + str(a["threshold"]) + ") after " + str(round(r["waited"], 1)) + " s"
    return "no alert: " + a["metric"] + " stayed " + ("over" if a.get("below", false) else "under") + " " + str(a["threshold"]) + " for " + str(round(r["waited"], 1)) + " s (last " + str(round(r["value"], 1)) + ")"


def t_what_changed(s, a):
    var ns = _need_sys()
    var mins = float(a.get("minutes", 60))
    var w = ns.what_changed(mins)
    var out = ["In the last " + (str(int(mins)) + " minutes" if mins < 120 else str(round(mins / 60.0, 1)) + " hours") + ":"]
    for e in w["events"]:
        out.append("  " + time_iso(e[0]) + "  " + e[2])
    # file changes nyx made
    var cutoff = time_iso(time_now() - mins * 60.0)
    for e in s.history():
        if cutoff == "" or e[1] >= cutoff:
            out.append("  " + e[1] + "  nyx change set #" + str(e[0]) + ": " + e[2] + " (" + ", ".join(e[3]) + ")")
    for m in sorted(w["metrics"]):
        var d = w["metrics"][m]
        out.append("  " + m + ": " + str(round(d["first"], 1)) + " -> " + str(round(d["last"], 1)) + " (min " + str(round(d["min"], 1)) + ", max " + str(round(d["max"], 1)) + ", " + str(d["n"]) + " samples)")
    if len(out) == 1:
        out.append("  nothing recorded. The record is kept by the autopilot (`start the autopilot`) and by every nyx machine action; nothing was running before.")
    return "\n".join(out)


def t_disk_candidates(s, a):
    var ns = _need_sys()
    var cands = ns.disk_candidates(roots=[s.path(a.get("path", ""))], home=a.get("home", true), tmp=a.get("tmp", true), min_size=int(a.get("min_kb", 100)) * 1024)
    if len(cands) == 0:
        return "nothing worth deleting found under " + s.rel(s.path(a.get("path", ""))) + ", ~/.cache or the temporary directory"
    var out = ["ID  SIZE       KIND        SAFETY       PATH"]
    var total = 0
    var regen = 0
    for c in cands:
        total = total + c["size"]
        if c["safety"] == "regenerable":
            regen = regen + c["size"]
        out.append(string_ljust(str(c["id"]), 4) + string_ljust(ns.format_size(c["size"]), 11) + string_ljust(c["kind"], 12) + string_ljust(c["safety"], 13) + c["path"])
    out.append(ns.format_size(total) + " in " + str(len(cands)) + " items, of which " + ns.format_size(regen) + " is regenerable (rebuilt by the program that made it).")
    out.append("Nothing was deleted. To delete: say `delete the caches` (regenerable only) or `free disk space by deleting build, log` - you will be asked to type a confirmation.")
    out.append("Disks: " + "; ".join([str(d["mount"]) + " " + str(d["percent"]) + "%" for d in ns.snapshot(top=1, interval=0.0)["disks"][0:4]]))
    return "\n".join(out)


def t_free_disk(s, a):
    """Deletes reclaimable files after the gate and a typed phrase; small text files are
    journaled so `nyx --undo` restores them, directories are gone for good (said first)."""
    var ns = _need_sys()
    var kinds = [k for k in re_split_words(a.get("kinds", "")) if k != ""]
    var cands = ns.disk_candidates(roots=[s.path(a.get("path", ""))], home=a.get("home", true), tmp=a.get("tmp", true), min_size=int(a.get("min_kb", 1)) * 1024)
    if len(kinds) > 0:
        cands = [c for c in cands if c["kind"] in kinds]
    else:
        cands = [c for c in cands if c["safety"] == "regenerable"]
    if a.get("ids", "") != "":
        var want = [int(x) for x in re_split_words(str(a["ids"])) if x.isdigit()]
        cands = [c for c in cands if c["id"] in want]
    if len(cands) == 0:
        return "nothing to delete (" + ("kinds " + ", ".join(kinds) if len(kinds) > 0 else "regenerable items") + ")"
    var total = 0
    var lines = []
    for c in cands:
        total = total + c["size"]
        lines.append("  " + string_ljust(ns.format_size(c["size"]), 10) + string_ljust(c["kind"], 11) + c["path"])
    s.say("To delete (" + str(len(cands)) + " items, " + ns.format_size(total) + "):")
    for ln in lines[0:40]:
        s.say(ln)
    if s.mode == "plan":
        return "plan mode: nothing deleted (" + ns.format_size(total) + " could be freed)"
    if not s.permit("free_disk", "destructive", "delete " + str(len(cands)) + " items (" + ns.format_size(total) + ")"):
        return "not deleted: not permitted"
    var phrase = ns.free_disk_phrase(cands)
    var typed = s.question("This cannot be undone for folders (small text files are restored by `nyx --undo`). Type " + phrase + " to confirm > ")
    if string_strip(typed) != phrase:
        return "not deleted: the confirmation was not typed"
    # journal what can be: small text files
    for c in cands:
        if os_path_isfile(c["path"]) and c["size"] <= 200000:
            try:
                s.changes.append([c["path"], read_file(c["path"]), none])
            except Exception as e:
                pass
    var r = ns.free_disk(cands, confirm=phrase, dry_run=false)
    var out = ["deleted " + str(len(r["deleted"])) + " items, freed " + ns.format_size(r["freed"])]
    for x in r["refused"]:
        out.append("  kept " + x[0] + ": " + x[1])
        s.changes = [c for c in s.changes if c[0] != x[0]]
    return "\n".join(out)


def re_split_words(t):
    var out = []
    var cur = ""
    for ch in str(t):
        if ch == "," or ch == " ":
            if cur != "":
                out.append(cur)
            cur = ""
        else:
            cur = cur + ch
    if cur != "":
        out.append(cur)
    return out


def t_save_power(s, a):
    var ns = _need_sys()
    var rep = ns.power_report()
    return "\n".join(rep["lines"])


def t_kill_hog(s, a):
    """Terminates the biggest unprotected process (by memory or cpu) - after saying who it is
    and getting a yes, in every mode but plan."""
    var ns = _need_sys()
    var by = a.get("by", "memory")
    var h = _hog(ns, by)
    if h == none:
        return "no unprotected process found"
    var what = h["name"] + " (pid " + str(h["pid"]) + ") using " + (_gb(h["rss"]) + " of memory, " + str(h["memory"]) + "%" if by == "memory" else str(round(h["cpu"], 1)) + "% cpu")
    if s.mode == "plan":
        return "plan mode: would terminate " + what
    s.say("The biggest " + by + " hog is " + what + ".")
    var why = _confirm_guess(s, "terminate " + what, "Terminate " + what + " ? Type y to confirm (this ends the process) > ")
    if why != "":
        return "not terminated: " + why
    ns.kill_process(h["pid"], "term")
    ns.record_event("kill", pid=h["pid"], name=h["name"], signal="term", why="biggest " + by + " hog")
    return "sent SIGTERM to " + what


def _nyinit_client(dirname=""):
    """A nyinit.Client for the supervisor whose runtime directory is `dirname`,
    else $NYINIT_DIR, else ./.nyinit (what `nython -m nyinit ctl` finds); none
    when nyinit is not installed or no supervisor answers there."""
    try:
        import nyinit
    except Exception as e:
        return none
    var cands = []
    if dirname != "":
        cands.append(dirname)
    var env = os_getenv("NYINIT_DIR")
    if env != none and env != "":
        cands.append(env)
    cands.append(os_path_join(os_getcwd(), ".nyinit"))
    for d in cands:
        try:
            var c = nyinit.Client(d)
            if c.alive():
                return c
        except Exception as e:
            continue
    return none


def t_service(s, a):
    try:
        import nyinit
    except Exception as e:
        return "nyinit (the service manager) is not installed in this build"
    var c = _nyinit_client(a.get("dir", ""))
    if c == none:
        return "no nyinit supervisor answers here (start one with `nython -m nyinit daemon CONFIG`; set NYINIT_DIR or pass dir)"
    var act = a["action"]
    var name = a.get("name", "")
    try:
        var r
        if act in ["list", "status"] and name == "":
            r = c.call("list")
        elif act == "logs":
            r = c.call("logs", name=name, lines=int(a.get("lines", 30)))
        elif act in ["start", "stop", "restart", "status"]:
            r = c.call(act, name=name)
        elif act in ["reload", "ping", "events"]:
            r = c.call(act)
        else:
            return "the supervisor does not know the action " + act
    except Exception as e:
        return act + " " + name + ": " + str(e)
    if isinstance(r, (dict, list)):
        return json_encode(r)
    return str(r) if r != none else act + " " + name + ": done"


# ── the registry ─────────────────────────────────────────────────────────────
def build_registry():
    var r = Registry()
    var S = "string"
    var I = "integer"
    var B = "boolean"
    r.add("list_files", "read", "List the project's files (glob pattern on the name)", {"path": [S, "folder (default: the project)"], "pattern": [S, "glob, e.g. *.ny"]}, [], t_list_files)
    r.add("read_file", "read", "Read a file with line numbers", {"path": [S, "file"], "start": [I, "first line (1)"], "end": [I, "last line (0: end)"]}, ["path"], t_read_file)
    r.add("search", "read", "Search the project's text", {"text": [S, "text or regex"], "regex": [B, "a regular expression"], "word": [B, "whole word"], "case": [B, "case-sensitive"], "include": [S, "file glob"], "path": [S, "folder"]}, ["text"], t_search)
    r.add("symbols", "read", "The outline of a file: classes, functions, fields", {"path": [S, "file"]}, ["path"], t_symbols)
    r.add("find_definition", "read", "Where a function or class is defined", {"name": [S, "name, C.m or file:name"]}, ["name"], t_find_definition)
    r.add("find_references", "read", "Every whole-word use of a name", {"name": [S, "name"]}, ["name"], t_find_references)
    r.add("explain", "read", "What a function or class does, from the program's facts", {"symbol": [S, "function or class"]}, ["symbol"], t_explain)
    r.add("ask", "read", "Retrieve the code that answers a question (BM25F over the project)", {"question": [S, "question"]}, ["question"], t_ask)
    r.add("review", "read", "Review a file (or the project) for bugs and smells", {"path": [S, "file (default: the project)"]}, [], t_review)
    r.add("calls", "read", "The call hierarchy of a function", {"name": [S, "function"]}, ["name"], t_calls)
    r.add("check", "read", "Syntax-check a file or the project", {"path": [S, "file or folder"], "strict": [B, "fail when there are errors"]}, [], t_check)
    r.add("unused", "read", "Functions and classes nothing in the project refers to", {"path": [S, "folder"]}, [], t_unused)
    r.add("todos", "read", "TODO/FIXME/BUG tags", {"path": [S, "folder"]}, [], t_todos)
    r.add("project_info", "read", "Files and line counts of the project", {}, [], t_project_info)
    r.add("write_file", "write", "Create or overwrite a file", {"path": [S, "file"], "content": [S, "the whole new text"]}, ["path", "content"], t_write_file)
    r.add("edit_file", "write", "Replace an exact text in a file", {"path": [S, "file"], "old": [S, "exact text to replace"], "new": [S, "replacement"], "count": [I, "1 (must be unique) or 0 for every occurrence"]}, ["path", "old"], t_edit_file)
    r.add("append_file", "write", "Append a line of text to a file (created when missing)", {"path": [S, "file"], "text": [S, "the line"]}, ["path", "text"], t_append_file)
    r.add("delete_lines", "write", "Delete lines first..last of a file", {"path": [S, "file"], "start": [I, "first line (1-based)"], "end": [I, "last line"]}, ["path", "start"], t_delete_lines)
    r.add("replace_in_files", "write", "Replace whole-word text in the project's code files", {"old": [S, "text"], "new": [S, "replacement"], "word": [B, "whole word (true)"], "path": [S, "folder or file"], "include": [S, "file glob"]}, ["old", "new"], t_replace_in_files)
    r.add("rename_symbol", "write", "Rename a function, class or variable everywhere it is referenced (scope-aware)", {"old": [S, "current name"], "new": [S, "new name"]}, ["old", "new"], t_rename_symbol)
    r.add("fix_file", "write", "Repair syntax errors (least-cost repair) and apply the mechanical fixes of a review", {"path": [S, "file"]}, ["path"], t_fix_file)
    r.add("add_docstrings", "write", "Draft and insert docstrings for a function or every public function of a file", {"target": [S, "function name or file"]}, ["target"], t_add_docstrings)
    r.add("format_file", "write", "Format a Nython file", {"path": [S, "file"]}, ["path"], t_format_file)
    r.add("create_class", "write", "Write a new class", {"name": [S, "class name"], "path": [S, "file"], "base": [S, "base class"], "fields": [S, "comma-separated constructor fields"], "methods": [S, "comma-separated method names, optionally with (params)"], "doc": [S, "docstring"]}, ["name"], t_create_class)
    r.add("create_function", "write", "Write a new function", {"name": [S, "function name"], "path": [S, "file"], "params": [S, "parameter list"], "body": [S, "body (lines)"], "doc": [S, "docstring"]}, ["name"], t_create_function)
    r.add("delete_file", "destructive", "Delete a file (journaled: undo restores it)", {"path": [S, "file"]}, ["path"], t_delete_file)
    r.add("run_file", "exec", "Run a Nython or Python file", {"path": [S, "file"], "args": [S, "arguments"], "vm": [B, "on the bytecode VM"], "timeout": [I, "seconds"]}, ["path"], t_run_file)
    r.add("run_tests", "exec", "Run the project's test files", {"path": [S, "file or folder"], "timeout": [I, "seconds per file"]}, [], t_run_tests)
    r.add("generate_tests", "exec", "Write and run tests for a function", {"symbol": [S, "function"]}, ["symbol"], t_generate_tests)
    r.add("shell", "exec", "Run a shell command in the project", {"command": [S, "command line"], "cwd": [S, "folder"], "timeout": [I, "seconds"]}, ["command"], t_shell)
    r.add("git_status", "read", "git status", {}, [], t_git_status)
    r.add("git_diff", "read", "git diff", {"path": [S, "file"]}, [], t_git_diff)
    r.add("git_log", "read", "recent commits", {"count": [I, "how many"]}, [], t_git_log)
    r.add("git_branch", "exec", "Create and switch to a branch (or switch to an existing one with create=false)", {"name": [S, "branch name"], "create": [B, "create it (true)"]}, ["name"], t_git_branch)
    r.add("largest_files", "read", "The biggest files under a folder, by size on disk", {"path": [S, "folder"], "limit": [I, "how many"]}, [], t_largest_files)
    r.add("git_commit", "exec", "Commit every change", {"message": [S, "commit message"], "all": [B, "stage new files too"]}, ["message"], t_git_commit)
    r.add("system_info", "read", "The machine: CPU, memory, disks, battery, GPUs", {}, [], t_system_info)
    r.add("processes", "read", "The busiest processes", {"sort": [S, "cpu or memory"], "limit": [I, "how many"]}, [], t_processes)
    r.add("kill_process", "system", "Stop a process", {"pid": [I, "process id"], "signal": [S, "term (default), kill, stop, cont"]}, ["pid"], t_kill_process)
    r.add("system_overview", "read", "CPU, memory, pressure stalls, disks, GPUs, the busiest processes, and what to do about them", {}, [], t_system_overview)
    r.add("process_info", "read", "Everything about one process", {"pid": [I, "process id"]}, ["pid"], t_process_info)
    r.add("disk_usage", "read", "Used and free space of a path", {"path": [S, "path (default .)"]}, [], t_disk_usage)
    r.add("net_connections", "read", "Open sockets and their processes", {"kind": [S, "inet, tcp, udp, unix, all"], "listening": [B, "only listening sockets"], "port": [I, "only this local port"], "limit": [I, "how many"]}, [], t_net_connections)
    r.add("listening_ports", "read", "Listening TCP/UDP ports with the process behind each", {"port": [I, "only this port"], "verbose": [B, "show command lines"], "limit": [I, "how many"]}, [], t_listening_ports)
    r.add("autopilot_start", "system", "Start the resource autopilot in a detached helper: a closed loop that renices, CPU-limits, stops (and, if allowed, terminates) the process behind CPU/memory pressure, one escalation rung at a time, and undoes it when the pressure ends. Dry run unless dry_run=false", {"dry_run": [B, "true (default): only log what it would do"], "policy": [S, "a policy JSON file or JSON text"], "seconds": [I, "stop by itself after this long"], "interval": [I, "seconds between samples"], "runaway_cpu": [I, "treat one process above this cpu% as a signal"], "allow_terminate": [B, "let it terminate as the last rung"]}, [], t_autopilot_start)
    r.add("autopilot_stop", "system", "Stop the autopilot; it undoes everything it changed", {}, [], t_autopilot_stop)
    r.add("autopilot_status", "read", "Is the autopilot running, and its latest decisions with their reasons", {"limit": [I, "how many decisions"]}, [], t_autopilot_status)
    r.add("autopilot_policy", "read", "The autopilot's policy (the running one, else the defaults)", {}, [], t_autopilot_policy)
    r.add("jobs", "read", "Background helpers (CPU limits, watches, the autopilot) started by nyx", {"all": [B, "include finished ones"]}, [], t_jobs)
    r.add("stop_job", "system", "End a background job (it releases what it holds); id all ends every job", {"id": [S, "job id or all"]}, ["id"], t_stop_job)
    r.add("watch_alert", "read", "Wait until a metric crosses a threshold (cpu, memory, swap, load, disk, psi.cpu, psi.memory, psi.io); background=true does it in a detached helper", {"metric": [S, "metric"], "threshold": [I, "limit"], "seconds": [I, "give up after (60)"], "below": [B, "alert when under the threshold"], "path": [S, "for disk: the path"], "background": [B, "detached helper"]}, ["metric", "threshold"], t_watch_alert)
    r.add("what_changed", "read", "What happened on the machine in the last N minutes: autopilot decisions, kills, limits, alerts, nyx's own file changes, metric trend", {"minutes": [I, "window (60)"]}, [], t_what_changed)
    r.add("disk_candidates", "read", "What could be deleted to free disk space (caches, __pycache__, build dirs, logs, tmp, trash) with sizes; deletes nothing", {"path": [S, "folder to scan (project)"], "home": [B, "include ~/.cache and the trash"], "tmp": [B, "include old temp files"], "min_kb": [I, "ignore smaller"]}, [], t_disk_candidates)
    r.add("free_disk", "destructive", "Delete reclaimable files (regenerable ones, or the kinds given) after the gate and a typed confirmation; small text files can be restored by undo, folders cannot", {"kinds": [S, "comma list: pycache, build, cache, log, tmp, temp, trash, nyx-index"], "ids": [S, "candidate ids from disk_candidates"], "path": [S, "folder to scan"], "home": [B, "include ~/.cache"], "tmp": [B, "include temp files"]}, [], t_free_disk)
    r.add("save_power", "read", "Where the power goes (busiest processes, battery, GPUs) and what to do about it", {}, [], t_save_power)
    r.add("kill_hog", "read", "Terminate the biggest unprotected memory or cpu hog after naming it and asking", {"by": [S, "memory (default) or cpu"]}, [], t_kill_hog)
    r.add("service", "system", "Control a service through nyinit (list, status, start, stop, restart)", {"action": [S, "list, status, start, stop, restart, logs, reload"], "name": [S, "service name"], "dir": [S, "supervisor runtime directory (default $NYINIT_DIR or ./.nyinit)"], "lines": [I, "log lines"]}, ["action"], t_service)
    r.add("resource_watch", "read", "Watch the machine for unusual changes (EWMA anomaly + limits)", {"seconds": [I, "how long"]}, [], t_resource_watch)
    r.add("limit_process", "system", "Hold a process (and its children) to a CPU percentage, closed loop, for some seconds; background=true hands it to a detached helper that outlives nyx (listed by `jobs`, ended by `stop_job`). Give pid, or by=cpu to take the biggest unprotected cpu hog", {"pid": [I, "process id"], "name": [S, "a process name instead of a pid (the busiest match; asks first)"], "percent": [I, "percent of one core"], "seconds": [I, "how long (30)"], "background": [B, "run in a detached helper and return at once"], "by": [S, "cpu (default) or memory: the hog to limit when no pid is given"]}, ["percent"], t_limit_process)
    r.add("cap_memory", "system", "End or freeze a process that stays over a memory ceiling", {"pid": [I, "process id"], "megabytes": [I, "resident memory ceiling"], "action": [S, "term (default), kill, stop"], "seconds": [I, "how long to watch (30)"]}, ["pid", "megabytes"], t_cap_memory)
    r.add("set_priority", "system", "Change a process's niceness", {"pid": [I, "process id"], "nice": [I, "-20..19"]}, ["pid", "nice"], t_set_priority)
    return r
