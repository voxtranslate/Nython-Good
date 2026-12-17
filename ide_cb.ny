# ══════════════════════════════════════════════════════════════════════════════
#  ide_cb.ny — IDECodeBlocks: what Code::Blocks has that the IDE lacked
#  (round 90). Part of the NythonIDE class chain (see ide_core.ny's header),
#  between IDEAgent and NythonIDE.
#
#    - Call tips (Code::Blocks' "Show call tip", VS Code's signature help):
#      inside a call's parentheses the callee's parameters are shown above
#      the caret, the one being typed in bold. The callee is found in this
#      document's definitions, then the workspace's (fs_symbols), then the
#      runtime's builtins (Python's signatures, the docstring's first
#      sentence). Escape hides it until the caret leaves the call.
#    - Highlight occurrences: every occurrence of the identifier under the
#      caret is marked; the places that bind it (an assignment, def/class,
#      a for target, a parameter list, var/let/const/global/nonlocal) are
#      marked apart from the ones that only read it - read/write
#      classification by the token after the word, as VS Code's
#      documentHighlight "write" kind, without a language server.
#    - Macros (Edit > Macros in Code::Blocks): record the keys typed in the
#      editor, play them back once or on every following line until the
#      end of the file (Emacs' apply-macro-to-region-lines): a recording
#      that edits one line and moves down one line is replayed line by line.
#    - Export as HTML (File > Export in Code::Blocks): the document with the
#      editor's colours, docstrings included, into a standalone page.
#    - Compare files (Code::Blocks' FileDiff plugin): the active file with
#      another file of the workspace, or with its saved copy, as a unified
#      diff (Myers, text_diff) in a read-only editor.
#    - Sort lines ascending / descending, remove duplicate lines, trim
#      trailing whitespace (Code::Blocks' Edit > Special commands): on the
#      selected lines, else the whole document, one undo step each.
#    - Open Containing Folder (Code::Blocks' editor tab menu): the file's
#      folder in the system's file manager.
#
#  Painters follow ide_paint.ny's rules: the call tip's strings are made when
#  its context changes, not per frame; the occurrence columns of a line are
#  cached per document state.
# ══════════════════════════════════════════════════════════════════════════════

import "ide_agent.ny"
from ide_pty import PtyShell, rgb_of, available


# Python's builtins' parameter lists (CPython 3.12's __text_signature__ /
# documentation): the runtime's builtins carry no signature.
var _CB_PY_SIGS = {
    "abs": "x, /", "aiter": "async_iterable, /", "all": "iterable, /", "anext": "aiterator, default=..., /",
    "any": "iterable, /", "ascii": "obj, /", "bin": "number, /", "bool": "x=False, /",
    "breakpoint": "*args, **kws", "bytearray": "source=b'', encoding=..., errors=...",
    "bytes": "source=b'', encoding=..., errors=...", "callable": "obj, /", "chr": "i, /",
    "classmethod": "function, /", "compile": "source, filename, mode, flags=0, dont_inherit=False, optimize=-1",
    "complex": "real=0, imag=0", "delattr": "obj, name, /", "dict": "**kwargs", "dir": "object=..., /",
    "divmod": "x, y, /", "enumerate": "iterable, start=0", "eval": "source, globals=None, locals=None, /",
    "exec": "source, globals=None, locals=None, /, *, closure=None", "filter": "function, iterable, /",
    "float": "x=0.0, /", "format": "value, format_spec='', /", "frozenset": "iterable=(), /",
    "getattr": "object, name, default=..., /", "globals": "", "hasattr": "obj, name, /", "hash": "obj, /",
    "help": "request=...", "hex": "number, /", "id": "obj, /", "input": "prompt='', /",
    "int": "x=0, /, base=10", "isinstance": "obj, class_or_tuple, /", "issubclass": "cls, class_or_tuple, /",
    "iter": "object, sentinel=..., /", "len": "obj, /", "list": "iterable=(), /", "locals": "",
    "map": "function, iterable, /, *iterables", "max": "iterable, /, *, key=None, default=...",
    "memoryview": "object", "min": "iterable, /, *, key=None, default=...", "next": "iterator, default=..., /",
    "object": "", "oct": "number, /", "open": "file, mode='r', buffering=-1, encoding=None, errors=None, newline=None, closefd=True, opener=None",
    "ord": "c, /", "pow": "base, exp, mod=None", "print": "*args, sep=' ', end='\\n', file=None, flush=False",
    "property": "fget=None, fset=None, fdel=None, doc=None", "range": "start, stop=..., step=1, /",
    "repr": "obj, /", "reversed": "sequence, /", "round": "number, ndigits=None", "set": "iterable=(), /",
    "setattr": "obj, name, value, /", "slice": "start, stop=..., step=None, /",
    "sorted": "iterable, /, *, key=None, reverse=False", "staticmethod": "function, /", "str": "object='', /",
    "sum": "iterable, /, start=0", "super": "type=..., object_or_type=..., /", "tuple": "iterable=(), /",
    "type": "object_or_name, bases=..., dict=..., /", "vars": "object=..., /",
    "zip": "*iterables, strict=False", "__import__": "name, globals=None, locals=None, fromlist=(), level=0",
    "exit": "code=None", "quit": "code=None", "typeof": "obj", "fuzzy_score": "pattern, text",
    "os_run": "cmd, cwd=None, env=None, input=None, timeout=None", "os_spawn": "cmd, stdin=False",
    "string_find": "s, sub", "string_split": "s, sep", "string_replace": "s, old, new",
    "string_slice": "s, start, end", "string_join": "items, sep", "read_file": "path",
    "write_file": "path, text", "gui_create_window": "title, width, height, flags=0",
    "chan_create": "capacity=0", "chan_send": "chan, value", "chan_recv": "chan",
    "thread_create": "fn, *args", "mutex_create": "", "gc_collect": "", "weakref": "obj, callback=None",
}


class IDECodeBlocks(IDEAgent):
    def _cb_init(self):
        # call tips
        self.sig_key = ""            # the context the tip was computed for
        self.sig_label = ""          # "name(a, b=0, *rest)"
        self.sig_spans = []          # [start, end] of each parameter in the label
        self.sig_active = -1
        self.sig_doc = ""
        self.sig_dismissed = ""      # the call (row:col of its "(") Escape hid
        self.sig_call = ""
        self.sig_cache = {}
        self.sig_builtins = none
        self.sig_ws_syms = none
        self.sig_ws_t = 0
        # occurrences
        self.occ_key = ""
        self.occ_word = ""
        self.occ_rows = {}           # row -> [[col, is_write], ...]
        self.occ_n = 0
        self.occ_writes = 0
        self.occ_state = -1
        # macros
        self.macro_rec = false
        self.macro_events = []
        self.macro = []
        self.macro_plays = 0
        # the terminal's interactive shell (round 91)
        self.pty = none
        self.pty_ver = 0
        self.pty_drawn_ver = -1
        self.pty_rows = []          # per screen row: [[x, text, fg, bg, flags], ...]
        self.pty_cursor = none
        self.pty_size = [0, 0]

    # ── commands ─────────────────────────────────────────────────────────────
    def _tools_register(self):
        IDEAgent._tools_register(self)
        var c = self
        c._cmd("nython.macro.record", "Edit", "Start/Stop Macro Recording", "Ctrl+Alt+R", "")
        c._cmd("nython.macro.play", "Edit", "Play Macro", "Ctrl+Alt+P", "editorFocus")
        c._cmd("nython.macro.playToEnd", "Edit", "Play Macro on Every Following Line", "", "editorFocus")
        c._cmd("editor.action.sortLinesAscending", "Edit", "Sort Lines Ascending", "", "editorFocus")
        c._cmd("editor.action.sortLinesDescending", "Edit", "Sort Lines Descending", "", "editorFocus")
        c._cmd("editor.action.removeDuplicateLines", "Edit", "Remove Duplicate Lines", "", "editorFocus")
        c._cmd("editor.action.trimTrailingWhitespace", "Edit", "Trim Trailing Whitespace", "Ctrl+K Ctrl+X", "editorFocus")
        c._cmd("editor.action.triggerParameterHints", "Edit", "Show Call Tip", "Ctrl+Shift+Space", "editorFocus")
        c._cmd("nython.terminal.shell", "Terminal", "New Interactive Shell", "", "")
        c._cmd("nython.exportHtml", "File", "Export as HTML...", "", "")
        c._cmd("workbench.files.action.compareFileWith", "File", "Compare Active File With...", "", "")
        c._cmd("workbench.files.action.compareWithSaved", "File", "Compare Active File with Saved", "", "")
        c._cmd("nython.openContainingFolder", "File", "Open Containing Folder", "", "")
        var fm = self.menu_items["File"]
        var at = fm.index("workbench.action.files.revert") if fm.count("workbench.action.files.revert") > 0 else len(fm)
        fm.insert(at, "-")
        fm.insert(at + 1, "workbench.files.action.compareWithSaved")
        fm.insert(at + 2, "workbench.files.action.compareFileWith")
        fm.insert(at + 3, "nython.exportHtml")
        fm.insert(at + 4, "nython.openContainingFolder")
        self.menu_items["Terminal"].append("nython.terminal.shell")
        var ed = self.menu_items["Edit"]
        ed.append("-")
        ed.append("nython.macro.record")
        ed.append("nython.macro.play")
        ed.append("nython.macro.playToEnd")
        ed.append("-")
        ed.append("editor.action.sortLinesAscending")
        ed.append("editor.action.sortLinesDescending")
        ed.append("editor.action.removeDuplicateLines")
        ed.append("editor.action.trimTrailingWhitespace")
        self.keymap_default = self.reg.snapshot()

    def _command_enabled(self, id):
        if id == "nython.macro.play" or id == "nython.macro.playToEnd":
            return len(self.macro) > 0 and not self.macro_rec
        if id == "workbench.files.action.compareWithSaved" or id == "nython.openContainingFolder":
            return self._is_text() and self.doc().path != ""
        return IDEAgent._command_enabled(self, id)

    def _tools_exec(self, id, arg):
        if id == "nython.terminal.shell":
            self._pty_start()
        elif id == "nython.macro.record":
            self._macro_toggle()
        elif id == "nython.macro.play":
            self._macro_play(1)
        elif id == "nython.macro.playToEnd":
            self._macro_play(0 - 1)
        elif id == "editor.action.sortLinesAscending":
            self._lines_edit("sort")
        elif id == "editor.action.sortLinesDescending":
            self._lines_edit("sortdesc")
        elif id == "editor.action.removeDuplicateLines":
            self._lines_edit("dedupe")
        elif id == "editor.action.trimTrailingWhitespace":
            self._lines_edit("trim")
        elif id == "editor.action.triggerParameterHints":
            self.sig_dismissed = ""
            self.sig_key = ""
            if self._sig_refresh() == "":
                self.status_msg = "No call tip here."
        elif id == "nython.exportHtml":
            if not self._is_text():
                self._notify("Open a file to export it", "warn")
            else:
                var base = self.doc().path
                if base == "":
                    base = path_join(self.ws.root if self.ws.root != "" else getcwd(), self.doc().title)
                self._open_prompt("t.cb.html", "Export as HTML", "The page to write", base + ".html")
        elif id == "workbench.files.action.compareFileWith":
            self._compare_pick()
        elif id == "workbench.files.action.compareWithSaved":
            self._compare_saved()
        elif id == "nython.openContainingFolder":
            self._open_containing_folder()
        else:
            return IDEAgent._tools_exec(self, id, arg)
        return true

    def _tools_accept(self, action, value, item):
        if action == "t.cb.html":
            var v = string_strip(value)
            if v != "":
                self._export_html(v)
            return
        if action == "t.cb.compare":
            var p = value
            if item != none:
                p = item.value
            if p != "":
                self._compare_with(p)
            return
        IDEAgent._tools_accept(self, action, value, item)

    # ══ call tips ═══════════════════════════════════════════════════════════════
    # The innermost call around the caret: [callee name, "(" column, active
    # parameter] or none. Strings and comments are skipped; brackets nest.
    def _sig_context(self, line, col):
        var stack = []
        var i = 0
        var n = col
        if n > len(line):
            n = len(line)
        while i < n:
            var ch = string_slice(line, i, i + 1)
            if ch == "#":
                return none
            if ch == "\"" or ch == "'":
                var j = i + 1
                while j < n and string_slice(line, j, j + 1) != ch:
                    if string_slice(line, j, j + 1) == "\\":
                        j = j + 1
                    j = j + 1
                if j >= n:
                    return none
                i = j + 1
                continue
            if ch == "(" or ch == "[" or ch == "{":
                stack.append([ch, i, 0])
            elif ch == ")" or ch == "]" or ch == "}":
                if len(stack) > 0:
                    stack.pop()
            elif ch == "," and len(stack) > 0:
                stack[len(stack) - 1][2] = stack[len(stack) - 1][2] + 1
            i = i + 1
        if len(stack) == 0:
            return none
        var top = stack[len(stack) - 1]
        if top[0] != "(":
            return none
        var e = top[1]
        while e > 0 and string_slice(line, e - 1, e) == " ":
            e = e - 1
        var s = e
        while s > 0 and self._is_word_ch(string_slice(line, s - 1, s)):
            s = s - 1
        if s == e:
            return none
        var name = string_slice(line, s, e)
        if (self.hl._kw.has_key(name) or self.hl._st.has_key(name)) and not _CB_PY_SIGS.has_key(name):
            return none
        return [name, top[1], top[2], s > 0 and string_slice(line, s - 1, s) == "."]

    # Recomputes the tip when the caret's context changed; returns the label.
    def _sig_refresh(self):
        if not self._is_text() or self.focus != "editor" or not self._code_lang(self.doc().lang):
            self.sig_label = ""
            return ""
        var b = self.buf()
        var key = str(self.active) + ":" + str(b.state_id()) + ":" + str(b.cursor_row) + ":" + str(b.cursor_col)
        if key == self.sig_key:
            return self.sig_label
        self.sig_key = key
        self.sig_label = ""
        var line = b.get_line(b.cursor_row)
        var ctx = self._sig_context(line, b.cursor_col)
        if ctx == none:
            self.sig_dismissed = ""
            return ""
        self.sig_call = str(b.cursor_row) + ":" + str(ctx[1])
        if self.sig_call == self.sig_dismissed:
            return ""
        var sig = self._sig_lookup(ctx[0], ctx[3])
        if sig == none:
            return ""
        self.sig_label = sig[0]
        self.sig_spans = sig[1]
        self.sig_doc = sig[2]
        self.sig_active = ctx[2]
        # past the last parameter a *args / **kwargs one keeps taking them
        if self.sig_active >= len(self.sig_spans) and len(self.sig_spans) > 0:
            var last = self.sig_spans[len(self.sig_spans) - 1]
            if string_startswith(string_slice(self.sig_label, last[0], last[1]), "*"):
                self.sig_active = len(self.sig_spans) - 1
        return self.sig_label

    # [label, parameter spans, doc] for a callee, or none.
    def _sig_lookup(self, name, is_member):
        var params = none
        var doc = ""
        var drop_self = false
        # this document's definitions
        var syms = self._outline_syms()
        var i = 0
        while i < len(syms) and params == none:
            var s = syms[i]
            if s[0] == name and (s[1] == "function" or s[1] == "method"):
                params = self._sig_strip_parens(s[5])
                drop_self = s[1] == "method"
            elif s[0] == name and s[1] == "class":
                # its __init__'s parameters
                var k = i + 1
                while k < len(syms) and params == none:
                    if syms[k][0] == "__init__" and syms[k][4] == name:
                        params = self._sig_strip_parens(syms[k][5])
                        drop_self = true
                    k = k + 1
                if params == none:
                    params = ""
            i = i + 1
        # the workspace's
        if params == none:
            var hit = self._sig_ws(name)
            if hit != none:
                params = hit[0]
                drop_self = hit[1]
        # the runtime's builtins
        if params == none and not is_member:
            if _CB_PY_SIGS.has_key(name):
                params = _CB_PY_SIGS[name]
            if self.sig_builtins == none:
                self.sig_builtins = _ny_builtins_dict()
            if self.sig_builtins.has_key(name):
                if params == none:
                    params = "..."
                var d = getattr(self.sig_builtins[name], "__doc__", none)
                if isinstance(d, str) and d != "":
                    doc = string_split(d, "\n")[0]
        if params == none:
            return none
        var parts = self._sig_split(params)
        if drop_self and len(parts) > 0 and (parts[0] == "self" or parts[0] == "cls"):
            parts = parts[1:]
        var label = name + "("
        var spans = []
        var k2 = 0
        while k2 < len(parts):
            if k2 > 0:
                label = label + ", "
            spans.append([len(label), len(label) + len(parts[k2])])
            label = label + parts[k2]
            k2 = k2 + 1
        label = label + ")"
        return [label, spans, doc]

    def _sig_strip_parens(self, s):
        var t = string_strip(s)
        if string_startswith(t, "(") and string_endswith(t, ")"):
            t = string_slice(t, 1, len(t) - 1)
        return t

    # Top-level comma split of a parameter list (defaults may hold commas).
    def _sig_split(self, params):
        var out = []
        var depth = 0
        var cur = ""
        var q = ""
        var i = 0
        while i < len(params):
            var ch = string_slice(params, i, i + 1)
            if q != "":
                if ch == q:
                    q = ""
            elif ch == "\"" or ch == "'":
                q = ch
            elif ch == "(" or ch == "[" or ch == "{":
                depth = depth + 1
            elif ch == ")" or ch == "]" or ch == "}":
                depth = depth - 1
            elif ch == "," and depth == 0:
                if string_strip(cur) != "":
                    out.append(string_strip(cur))
                cur = ""
                i = i + 1
                continue
            cur = cur + ch
            i = i + 1
        if string_strip(cur) != "":
            out.append(string_strip(cur))
        return out

    # A definition elsewhere in the workspace: [params, is_method] or none.
    def _sig_ws(self, name):
        if self.ws.root == "":
            return none
        if self.sig_cache.has_key(name):
            return self.sig_cache[name]
        var now = time_ms()
        if self.sig_ws_syms == none or now - self.sig_ws_t > 10000:
            self.sig_ws_syms = fs_symbols(self.ws.root, {"max": 3000, "skip": ["build", "node_modules", "__pycache__"]})
            self.sig_ws_t = now
            self.sig_cache = {}
        var res = none
        var i = 0
        while i < len(self.sig_ws_syms) and res == none:
            var s = self.sig_ws_syms[i]
            if s[1] == name and (s[2] == "function" or s[2] == "method" or s[2] == "class"):
                var text = read_file(path_join(self.ws.root, s[0]))
                if text != none and text != "":
                    var lines = string_split(text, "\n")
                    if s[3] < len(lines):
                        var ln = lines[s[3]]
                        if s[2] == "class":
                            res = ["", false]
                        else:
                            var a = string_find(ln, "(")
                            var z = ln.rfind(")")
                            if a >= 0 and z > a:
                                res = [string_slice(ln, a + 1, z), s[2] == "method"]
            i = i + 1
        self.sig_cache[name] = res
        return res

    def _sig_dismiss(self):
        if self.sig_label == "":
            return false
        self.sig_dismissed = self.sig_call
        self.sig_label = ""
        self.sig_key = ""
        return true

    # Drawn above the caret's line (below it at the top of the editor).
    def _draw_cb_overlays(self, r):
        if self.overlay_up or self.qi.visible or self.modal_open:
            return
        self._agent_bulb(r)
        if self._sig_refresh() == "":
            return
        var th = self.th
        var b = self.buf()
        var d = self.doc()
        var top = int(d.scroll_y / self.LINE_H)
        var line = b.get_line(b.cursor_row)
        var x = self.text_x0 - d.scroll_x + self._col_x(line, b.cursor_col) - self.dp(12)
        var y_line = self.ed_y + (b.cursor_row - top) * self.LINE_H - (d.scroll_y - top * self.LINE_H)
        var lw = self.f_code.width(self.sig_label)
        var w = lw + self.dp(20)
        var doc = ""
        if self.sig_doc != "":
            doc = self._elide(self.sig_doc, self.f_small, self.dp(520))
            var dw = self.f_small.width(doc) + self.dp(20)
            if dw > w:
                w = dw
        if w > self.W - self.dp(16):
            w = self.W - self.dp(16)
        var h = self.dp(26)
        if doc != "":
            h = h + self.small_h + self.dp(4)
        var y = y_line - h - self.dp(2)
        if y < self.ed_y:
            y = y_line + self.LINE_H + self.dp(2)
            if self.ac_open:
                y = y_line - h - self.dp(2)
        if x + w > self.W - self.dp(8):
            x = self.W - self.dp(8) - w
        if x < self.ed_x:
            x = self.ed_x
        r.shadow_xywh(x, y, w, h, 8, 0, 2, th.shadow)
        r.fill_xywh(x, y, w, h, th.widget_bg)
        r.rect_xywh(x, y, w, h, th.widget_border, 1)
        var tx = x + self.dp(10)
        var ty = y + int((self.dp(26) - self.code_h) / 2)
        r.text(self.sig_label, tx, ty, self.f_code, th.text_dim)
        if self.sig_active >= 0 and self.sig_active < len(self.sig_spans):
            var sp = self.sig_spans[self.sig_active]
            var px = tx + self.f_code.width(string_slice(self.sig_label, 0, sp[0]))
            var part = string_slice(self.sig_label, sp[0], sp[1])
            r.fill_xywh(px - 1, ty, self.f_code.width(part) + 2, self.code_h, self._a(th.accent, 70))
            r.text(part, px, ty, self.f_code, th.text)
            r.fill_xywh(px, ty + self.code_h, self.f_code.width(part), self.dp(1), th.accent)
        if doc != "":
            r.text(doc, tx, y + self.dp(26), self.f_small, th.text_faint)

    # ══ occurrences ═════════════════════════════════════════════════════════════
    # The identifier under the caret (no selection), its occurrences per row
    # and whether each binds it; recomputed when the caret or text changes.
    def _occ_refresh(self):
        if not self._is_text() or not self._code_lang(self.doc().lang) or self._sel_range() != none:
            self.occ_word = ""
            return
        var b = self.buf()
        var key = str(self.active) + ":" + str(b.state_id()) + ":" + str(b.cursor_row) + ":" + str(b.cursor_col)
        if key == self.occ_key:
            return
        self.occ_key = key
        var w = b.word_at(b.cursor_row, b.cursor_col)
        var word = ""
        if w[1] > w[0]:
            word = string_slice(b.get_line(b.cursor_row), w[0], w[1])
        if len(word) < 2 or self.hl._kw.has_key(word) or self.hl._st.has_key(word) or not self._is_word_start(word):
            self.occ_word = ""
            return
        if word == self.occ_word and self.occ_state == b.state_id():
            return
        self.occ_word = word
        self.occ_state = b.state_id()
        self.occ_rows = {}
        self.occ_n = 0
        self.occ_writes = 0
        var n = b.line_count
        if n > 20000:
            n = 20000
        var row = 0
        while row < n:
            var line = b.lines[row]
            var at = string_find(line, word)
            if at >= 0:
                var cols = []
                var base = 0
                while at >= 0:
                    var c = base + at
                    var before = string_slice(line, c - 1, c) if c > 0 else ""
                    var after = string_slice(line, c + len(word), c + len(word) + 1)
                    if not self._is_word_ch(before) and not self._is_word_ch(after):
                        var wr = self._occ_is_write(line, c, len(word))
                        cols.append([c, wr])
                        self.occ_n = self.occ_n + 1
                        if wr:
                            self.occ_writes = self.occ_writes + 1
                    base = c + len(word)
                    at = string_find(string_slice(line, base, len(line)), word)
                if len(cols) > 0:
                    self.occ_rows[row] = cols
            row = row + 1
        if self.occ_n < 2:
            self.occ_rows = {}

    def _is_word_start(self, w):
        var c = string_slice(w, 0, 1)
        return (c >= "a" and c <= "z") or (c >= "A" and c <= "Z") or c == "_"

    # Does this occurrence bind the name? (assignment or augmented
    # assignment target, def/class name, for/with/except-as target,
    # var/let/const/global/nonlocal declaration, a parameter)
    def _occ_is_write(self, line, c, n):
        var head = string_strip(string_slice(line, 0, c))
        var tail = string_strip(string_slice(line, c + n, len(line)))
        if string_endswith(head, "def") or string_endswith(head, "class") or string_endswith(head, "var") or string_endswith(head, "let") or string_endswith(head, "const") or string_endswith(head, "global") or string_endswith(head, "nonlocal") or string_endswith(head, " as") or head == "for" or string_endswith(head, " for"):
            return true
        if string_startswith(tail, "==") or string_startswith(tail, "=>"):
            return false
        if string_startswith(tail, "=") or string_startswith(tail, ":="):
            return true
        var ops = ["+=", "-=", "*=", "/=", "//=", "%=", "**=", "|=", "&=", "^=", ">>=", "<<=", "@=", "??="]
        var i = 0
        while i < len(ops):
            if string_startswith(tail, ops[i]):
                return true
            i = i + 1
        # a parameter: inside "def name(" ... ")"
        var st = string_strip(line)
        if (string_startswith(st, "def ") or string_startswith(st, "async def ")) and string_find(string_slice(line, 0, c), "(") >= 0 and string_find(string_slice(line, 0, c), ")") < 0:
            return string_startswith(tail, ",") or string_startswith(tail, ")") or string_startswith(tail, "=") or string_startswith(tail, ":")
        # tuple targets: "a, b = ..." (a name before the first "=" at depth 0)
        var eq = string_find(tail, "=")
        if eq > 0 and string_startswith(tail, ",") and string_find(string_slice(tail, 0, eq), "(") < 0 and string_slice(tail, eq + 1, eq + 2) != "=":
            var pre = string_slice(tail, eq - 1, eq)
            return pre != "!" and pre != "<" and pre != ">" and pre != "="
        return false

    # Called by the editor painter for each visible row.
    def _draw_occ_marks(self, r, line, ln, text_x, y, lh):
        if self.occ_word == "" or not self.occ_rows.has_key(ln):
            return
        var cols = self.occ_rows[ln]
        var th = self.th
        var i = 0
        while i < len(cols):
            var xa = self._col_x(line, cols[i][0])
            var xb = self._col_x(line, cols[i][0] + len(self.occ_word))
            if cols[i][1]:
                r.fill_xywh(text_x + xa, y, xb - xa, lh, self._a(th.warn, 45))
                r.rect_xywh(text_x + xa, y, xb - xa, lh, self._a(th.warn, 140), 1)
            else:
                r.fill_xywh(text_x + xa, y, xb - xa, lh, self._a(th.text, 30))
            i = i + 1

    # ══ macros ══════════════════════════════════════════════════════════════════
    def _macro_toggle(self):
        if self.macro_rec:
            self.macro_rec = false
            # the chord (or palette key) that stopped the recording was
            # recorded before it ran: drop trailing modifier keys
            var ev = self.macro_events
            while len(ev) > 0 and ev[len(ev) - 1][0] == "keydown" and (ev[len(ev) - 1][3] or ev[len(ev) - 1][5]):
                ev.pop()
            self.macro = ev
            self.macro_events = []
            self._notify("Macro recorded: " + str(len(self.macro)) + " keys (Ctrl+Alt+P plays it)", "ok")
        else:
            self.macro_events = []
            self.macro_rec = true
            self.focus = "editor"
            self._notify("Recording a macro - Ctrl+Alt+R stops", "info")

    # Called by handle_event for every event while recording.
    def _macro_capture(self, e):
        if not self.macro_rec or self.focus != "editor" or self._any_overlay():
            return
        if e.type == "keydown":
            # the developer dumps (Ctrl+Shift+Alt+J/D) observe, never edit
            if e.ctrl and e.shift and e.alt and (e.key == "j" or e.key == "d"):
                return
            if e.key == "ctrl" or e.key == "shift" or e.key == "alt" or e.key == "super":
                return
            self.macro_events.append(["keydown", e.key, "", e.ctrl, e.shift, e.alt])
        elif e.type == "textinput":
            self.macro_events.append(["textinput", "", e.text, false, false, false])

    # Plays the macro n times; n < 0: on every following line while each
    # play moves the caret down and the file has lines left.
    def _macro_play(self, n):
        if len(self.macro) == 0 or self.macro_rec or not self._can_edit():
            return
        var b = self.buf()
        var g = b.open_group()
        var plays = 0
        var guard = 0
        while (n < 0 or plays < n) and guard < 100000:
            var row0 = b.cursor_row
            var i = 0
            while i < len(self.macro):
                var m = self.macro[i]
                var e = Event(m[0])
                e.key = m[1]
                e.text = m[2]
                e.ctrl = m[3]
                e.shift = m[4]
                e.alt = m[5]
                self.focus = "editor"
                self.handle_event(e)
                i = i + 1
            plays = plays + 1
            guard = guard + 1
            if n < 0 and (b.cursor_row <= row0 or b.cursor_row >= b.line_count - 1):
                if b.cursor_row <= row0:
                    break
                if b.cursor_row >= b.line_count - 1 and string_strip(b.get_line(b.cursor_row)) == "":
                    break
        b.close_group(g)
        self.ac_open = false
        self.macro_plays = self.macro_plays + plays
        self._after_edit()
        if n < 0:
            self._notify("Macro played on " + str(plays) + " lines", "ok")

    # ══ line commands ═══════════════════════════════════════════════════════════
    def _lines_edit(self, what):
        if not self._can_edit():
            return
        var b = self.buf()
        var sel = self._sel_range()
        var r0 = 0
        var r1 = b.line_count - 1
        if sel != none:
            r0 = sel[0]
            r1 = sel[2]
            if sel[3] == 0 and r1 > r0:
                r1 = r1 - 1
        # the empty last line of a file ending in a newline is not a line
        if sel == none and r1 > 0 and b.get_line(r1) == "":
            r1 = r1 - 1
        var lines = []
        var i = r0
        while i <= r1:
            lines.append(b.get_line(i))
            i = i + 1
        var out = []
        if what == "sort":
            out = sorted(lines)
        elif what == "sortdesc":
            out = sorted(lines, reverse=true)
        elif what == "dedupe":
            var seen = {}
            i = 0
            while i < len(lines):
                if not seen.has_key(lines[i]):
                    seen[lines[i]] = true
                    out.append(lines[i])
                i = i + 1
        elif what == "trim":
            i = 0
            while i < len(lines):
                out.append(lines[i].rstrip())
                i = i + 1
        if out == lines:
            self.status_msg = "Nothing to change."
            return
        var g = b.open_group()
        b.delete_range(r0, 0, r1, len(b.get_line(r1)))
        b.cursor_row = r0
        b.cursor_col = 0
        b.insert_text(string_join(out, "\n"))
        b.close_group(g)
        self.doc().sel_on = false
        b.cursor_row = r0
        b.cursor_col = 0
        self._after_edit()
        var dropped = len(lines) - len(out)
        if what == "dedupe":
            self.status_msg = str(dropped) + " duplicate line(s) removed"

    # ══ export as HTML ══════════════════════════════════════════════════════════
    def _html_escape(self, s):
        return string_replace(string_replace(string_replace(s, "&", "&amp;"), "<", "&lt;"), ">", "&gt;")

    def _css(self, c):
        return "#" + self._hex2(c.r) + self._hex2(c.g) + self._hex2(c.b)

    def _hex2(self, v):
        var digits = "0123456789abcdef"
        var n = int(v)
        if n < 0:
            n = 0
        if n > 255:
            n = 255
        return string_slice(digits, int(n / 16), int(n / 16) + 1) + string_slice(digits, n % 16, n % 16 + 1)

    def _export_html(self, path):
        var d = self.doc()
        var b = d.buf
        var hl = self.hl
        var was_py = hl.py
        hl.py = d.lang == "python"
        var code = self._code_lang(d.lang)
        var mls = self._ml_rows(d)
        var bg = self._css(self.th.editor_bg)
        var parts = ["<!DOCTYPE html>\n<html><head><meta charset=\"utf-8\"><title>" + self._html_escape(d.title) + "</title>\n",
                     "<style>body{margin:0;background:" + bg + ";color:" + self._css(hl.c_default) + "}",
                     "pre{font:13px/1.5 'JetBrains Mono',Consolas,'DejaVu Sans Mono',monospace;margin:0;padding:12px 0;tab-size:" + str(self.tab_size) + "}",
                     ".ln{display:inline-block;width:4em;padding-right:1em;text-align:right;color:" + self._css(hl.c_lineno) + ";user-select:none}</style>\n",
                     "</head><body><pre>"]
        var n = b.line_count
        if n > 0 and b.get_line(n - 1) == "":
            n = n - 1
        var row = 0
        while row < n:
            var line = b.get_line(row)
            var html = "<span class=\"ln\">" + str(row + 1) + "</span>"
            var segs = none
            if not code:
                segs = [{"text": line, "color": hl.c_default}]
            elif mls.has_key(row):
                var q = mls[row]
                var close = string_find(line, q)
                if close < 0:
                    segs = [{"text": line, "color": hl.c_string}]
                else:
                    segs = [{"text": string_slice(line, 0, close + 3), "color": hl.c_string}] + hl.tokenise_line(string_slice(line, close + 3, len(line)))
            else:
                segs = hl.tokenise_line(line)
            var k = 0
            while k < len(segs):
                var t = segs[k]["text"]
                if t != "":
                    html = html + "<span style=\"color:" + self._css(segs[k]["color"]) + "\">" + self._html_escape(t) + "</span>"
                k = k + 1
            parts.append(html + "\n")
            row = row + 1
        parts.append("</pre></body></html>\n")
        hl.py = was_py
        self._hl_lang = ""
        var ok = write_file(path, string_join(parts, ""))
        if ok == false:
            self._notify("Could not write " + path, "err")
            return
        self._notify("Exported " + d.title + " to " + self._rel(path), "ok")

    # ══ compare files ═══════════════════════════════════════════════════════════
    def _compare_pick(self):
        if not self._is_text():
            self._notify("Open a file to compare it", "warn")
            return
        var items = self._file_items()
        var keep = []
        var i = 0
        while i < len(items):
            if items[i].value != self.doc().path:
                keep.append(items[i])
            i = i + 1
        if len(keep) == 0:
            self._notify("No other file in the workspace to compare with", "info")
            return
        self._qi_focus()
        self.qi.open("pick", "Compare " + self.doc().title + " with...", "Select a file to compare with", keep, "")
        self.qi.action = "t.cb.compare"

    def _compare_with(self, path):
        var other = read_file(path)
        if other == none:
            self._notify("Cannot read " + path, "err")
            return
        var d = self.doc()
        self._show_diff(string_split(string_replace(other, "\r\n", "\n"), "\n"), d.buf.lines, self._rel(path), d.title,
                        os_path_basename(path) + " <-> " + d.title)

    def _compare_saved(self):
        var d = self.doc()
        if d.path == "":
            return
        var saved = read_file(d.path)
        if saved == none:
            saved = ""
        self._show_diff(string_split(string_replace(saved, "\r\n", "\n"), "\n"), d.buf.lines, d.title + " (saved)", d.title + " (editor)",
                        d.title + " (saved <-> editor)")

    # A unified diff (3 lines of context) of two line lists, from the native
    # Myers hunks [a_start, a_len, b_start, b_len].
    def _unified(self, a, b, name_a, name_b):
        var hunks = text_diff(a, b)
        if len(hunks) == 0:
            return ""
        var out = ["--- " + name_a, "+++ " + name_b]
        var ctx = 3
        var i = 0
        while i < len(hunks):
            # merge hunks whose context overlaps
            var j = i
            while j + 1 < len(hunks) and hunks[j + 1][0] - (hunks[j][0] + hunks[j][1]) <= ctx * 2:
                j = j + 1
            var a0 = hunks[i][0] - ctx
            var b0 = hunks[i][2] - ctx
            if a0 < 0:
                b0 = b0 - a0
                a0 = 0
            if b0 < 0:
                a0 = a0 - b0
                b0 = 0
            var a1 = hunks[j][0] + hunks[j][1] + ctx
            var b1 = hunks[j][2] + hunks[j][3] + ctx
            if a1 > len(a):
                a1 = len(a)
            if b1 > len(b):
                b1 = len(b)
            out.append("@@ -" + str(a0 + 1) + "," + str(a1 - a0) + " +" + str(b0 + 1) + "," + str(b1 - b0) + " @@")
            var ai = a0
            var bi = b0
            var k = i
            while k <= j:
                var h = hunks[k]
                while ai < h[0]:
                    out.append(" " + a[ai])
                    ai = ai + 1
                    bi = bi + 1
                var x = 0
                while x < h[1]:
                    out.append("-" + a[h[0] + x])
                    x = x + 1
                x = 0
                while x < h[3]:
                    out.append("+" + b[h[2] + x])
                    x = x + 1
                ai = h[0] + h[1]
                bi = h[2] + h[3]
                k = k + 1
            while ai < a1:
                out.append(" " + a[ai])
                ai = ai + 1
            i = j + 1
        return string_join(out, "\n") + "\n"

    def _show_diff(self, a, b, name_a, name_b, title):
        var text = self._unified(a, b, name_a, name_b)
        if text == "":
            self._notify(title + ": the files are identical", "info")
            return
        var d = self._open_virtual(title, text)
        d.lang = "diff"
        self._hl_reset()

    # ══ open containing folder ══════════════════════════════════════════════════
    def _open_containing_folder(self):
        var d = self.doc()
        if d.path == "":
            return
        var folder = os_path_dirname(d.path)
        var plat = os_platform()
        var how = "xdg-open"
        if plat == "windows":
            how = "explorer"
        elif plat == "darwin":
            how = "open"
        try:
            os_spawn([how, folder])
            self._notify("Opened " + folder, "ok")
        except Exception as e:
            self._notify("Could not open " + folder + " (" + how + "): " + str(e), "err")


    # ══ the terminal's interactive shell (round 91) ═════════════════════════════
    # `shell` typed in the terminal (or Terminal > New Interactive Shell)
    # replaces its command line by a real shell on a pseudo-terminal
    # (lib/ide_pty.ny) drawn cell by cell from the xterm emulator: arrows and
    # history, Tab completion, REPLs, top, less, vim, colours. Keys go to the
    # program as xterm sends them; the IDE keeps Ctrl+` and the Ctrl+Shift
    # chords, and the panel's size is the program's (SIGWINCH on resize).
    def _pty_start(self):
        if not available():
            self._notify("An interactive shell needs a POSIX system", "warn")
            return
        if self.pty != none and self.pty.alive:
            self._show_panel("terminal")
            self.focus = "terminal"
            return
        self._show_panel("terminal")
        self.focus = "terminal"
        var sz = self._pty_cells()
        try:
            self.pty = PtyShell(self.term_cwd, sz[0], sz[1])
        except Exception as e:
            self.pty = none
            self._notify("Could not start a shell: " + str(e), "err")
            return
        self.pty_size = sz
        self.pty_drawn_ver = -1
        self._dirty = true

    def _pty_cells(self):
        var cw = self.f_mono_small.width("M")
        if cw < 1:
            cw = 7
        var lh = self.dp(18)
        var w = self.col_w - self.dp(34)
        var h = self.panel_h - self.PANEL_HEAD - self.dp(10)
        var cols = int(w / cw)
        var rows = int(h / lh)
        if cols < 20:
            cols = 20
        if rows < 3:
            rows = 3
        return [rows, cols]

    def _pty_tick(self):
        if self.pty == none:
            return
        if self.pty.poll():
            self.pty_ver = self.pty_ver + 1
            self._dirty = true
        if not self.pty.alive:
            var st = self.pty.status
            self.pty.close()
            self.pty = none
            self._term_print("[shell exited" + (" with code " + str(st) if st != 0 and st != none else "") + "]", "dim")
            self._dirty = true

    def _pty_close(self):
        if self.pty != none:
            self.pty.close()
            self.pty = none

    # Keys the IDE keeps for itself while a shell has the focus.
    def _pty_reserved(self, e):
        var k = e.key
        if k == "`" and e.ctrl:
            return true
        if k == "f11":
            return true
        if e.ctrl and e.shift and not e.alt and len(k) == 1 and k != "v" and k != "c":
            return true
        return false

    # Returns true when the key went to the shell.
    def _pty_key(self, e):
        if self.pty == none or not self.pty.alive:
            return false
        var k = e.key
        if k == "ctrl" or k == "shift" or k == "alt" or k == "super":
            return true
        if self._pty_reserved(e):
            return false
        if e.ctrl and e.shift and k == "v":
            self.pty.paste(self._get_clipboard())
            return true
        if e.ctrl and e.shift and k == "c":
            self._set_clipboard(self.pty.screen_text())
            self._notify("Screen copied", "info")
            return true
        if e.shift and k == "insert":
            self.pty.paste(self._get_clipboard())
            return true
        if len(k) == 1 and not e.ctrl and not e.alt:
            return true          # a printable character arrives as text
        self.pty.write_key(k, e.shift, e.alt, e.ctrl)
        self._dirty = true
        return true

    def _pty_text(self, t):
        if self.pty == none or not self.pty.alive:
            return false
        self.pty.write_text(t)
        return true

    # One screen row as runs of equal attributes, rebuilt when the screen changed.
    def _pty_layout(self):
        var vt = self.pty
        var rows = []
        var y = 0
        while y < vt.rows:
            var runs = []
            var x = 0
            var cur = none
            while x < vt.cols:
                var c = vt.cell(y, x)
                var ch = c[0]
                if ch == "":
                    x = x + 1
                    continue
                if cur != none and cur[2] == c[1] and cur[3] == c[2] and cur[4] == c[3]:
                    cur[1] = cur[1] + ch
                else:
                    cur = [x, ch, c[1], c[2], c[3]]
                    runs.append(cur)
                x = x + 1
            rows.append(runs)
            y = y + 1
        self.pty_rows = rows
        self.pty_cursor = vt.cursor()
        self.pty_drawn_ver = self.pty_ver

    def _pty_color(self, c, dflt):
        var rgb = rgb_of(c)
        if rgb == none:
            return dflt
        return Color(rgb[0], rgb[1], rgb[2], 255)

    def _draw_pty(self, r, x, y, w, h):
        if self.pty == none:
            return false
        var th = self.th
        var cw = self.f_mono_small.width("M")
        var lh = self.dp(18)
        var sz = self._pty_cells()
        if sz[0] != self.pty_size[0] or sz[1] != self.pty_size[1]:
            self.pty_size = sz
            self.pty.resize(sz[0], sz[1])
            self.pty_ver = self.pty_ver + 1
        if self.pty_drawn_ver != self.pty_ver:
            self._pty_layout()
        var ox = x + self.dp(16)
        var oy = y + self.dp(6)
        var ri = 0
        r.clip_xywh(x, y, w, h)
        while ri < len(self.pty_rows):
            var runs = self.pty_rows[ri]
            var yy = oy + ri * lh
            var k = 0
            while k < len(runs):
                var run = runs[k]
                var fg = self._pty_color(run[2], th.text)
                var bg = self._pty_color(run[3], none)
                if run[4] & 32:
                    var t = fg
                    fg = bg if bg != none else th.panel_bg
                    bg = t
                if bg != none:
                    r.fill_xywh(ox + run[0] * cw, yy, len(run[1]) * cw, lh, bg)
                if run[4] & 2:
                    fg = self._a(fg, 150)
                if not (run[4] & 64):
                    r.text(run[1], ox + run[0] * cw, yy + int((lh - self.small_h) / 2), self.f_mono_small, fg)
                if run[4] & 8:
                    r.fill_xywh(ox + run[0] * cw, yy + lh - 2, len(run[1]) * cw, 1, fg)
                k = k + 1
            ri = ri + 1
        var cur = self.pty_cursor
        if cur != none and self.focus == "terminal":
            var show = true
            if self.caret_t > 0:
                show = ((time_ms() - self.caret_t) % 1000) < 600
            if show:
                r.fill_xywh(ox + cur[1] * cw, oy + cur[0] * lh, cw, lh, self._a(th.text, 150))
        r.clear_clip()
        self._hit(x, y, w, h, "@term", "", "")
        return true
