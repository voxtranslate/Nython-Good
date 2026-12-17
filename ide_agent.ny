# ══════════════════════════════════════════════════════════════════════════════
#  ide_agent.ny — IDEAgent: the programming agent in the IDE (round 82).
#  Part of the NythonIDE class chain (see ide_core.ny's header), between
#  IDELive and NythonIDE.
#
#  lib/aiagent.ny's NyxAgent answers from the workspace itself - no model,
#  no network - and is reached three ways:
#    - the Terminal's command line: @ask <question>, @explain <symbol>,
#      @test <function>, @doc <function>, @review [file], @fix [file];
#    - the Command Palette: "Agent: Ask...", "Agent: Explain Symbol",
#      "Agent: Generate Tests", "Agent: Draft Docstring", "Agent: Review
#      File", "Agent: Fix File", "Agent: Apply Fix", "Agent: Index
#      Workspace" (explain/test/doc take the word under the caret);
#    - the AGENT view (the activity bar's sparkle): the last answer, every
#      file:line in it a link, with Apply / Discard for a fix or a
#      docstring (applied to the editor as one undoable edit, after the diff
#      was shown).
#  Each answer is also written to the Output panel.
#
#  The workspace is indexed on first use (and the index kept in the IDE's
#  temporary directory, refreshed by modification times next time); a saved
#  or reloaded file is re-indexed at once, and every command first picks up
#  files changed on disk. The completion list is re-ranked by the agent's
#  model of the workspace's code once it has been trained
#  (lib/nytorch/agent_learn.ny's CompletionRanker).
#
#  Painters follow ide_paint.ny's rules: the strings drawn every frame are
#  made when an answer arrives (_agent_show), and every clickable registers
#  itself in the hit map as it is drawn.
# ══════════════════════════════════════════════════════════════════════════════

import "ide_live.ny"


class IDEAgent(IDELive):
    # Called from NythonIDE.__init__, before the commands are registered.
    def _agent_init(self):
        self.agent = none
        self.agent_reply = none
        self.agent_items = []          # AgentItem rows of the reply shown
        self.agent_n = 0
        self.agent_title = ""
        self.agent_busy = ""
        self.agent_count = 0           # answers so far
        self.agent_pending = none      # a fix / docstring reply that can be applied
        self.agent_applied = 0
        self.agent_last_verb = ""
        self.agent_rerank_n = 0        # completion lists the model re-ranked
        self.acts_agent = [["comment-discussion", "nython.agent.ask", "", "Ask the Agent..."],
                           ["checklist", "nython.agent.review", "", "Review File"],
                           ["lightbulb-autofix", "nython.agent.fix", "", "Fix File"],
                           ["database", "nython.agent.index", "", "Index Workspace"]]
        self.agent_apply_label = "Apply Fix"
        self.view_tips[6] = "Agent"
        self.view_titles[6] = "AGENT"
        # the conversation (round 90): the input at the top of the AGENT
        # view, the turns so far, the symbol the last turn was about
        self.agent_input = ""
        self.agent_turns = []          # [question, reply]
        self.agent_turn = -1           # the turn shown
        self.agent_hist_i = -1
        self.agent_topic = ""
        self.agent_route_last = []
        # Quick Fix (Ctrl+.)
        self.qf_actions = []
        self.qf_row = -1

    # ── commands ─────────────────────────────────────────────────────────────
    def _tools_register(self):
        IDELive._tools_register(self)
        var c = self
        c._cmd("nython.agent.ask", "Agent", "Ask...", "", "")
        c._cmd("nython.agent.explain", "Agent", "Explain Symbol", "", "")
        c._cmd("nython.agent.test", "Agent", "Generate Tests", "", "")
        c._cmd("nython.agent.doc", "Agent", "Draft Docstring", "", "")
        c._cmd("nython.agent.review", "Agent", "Review File", "", "")
        c._cmd("nython.agent.fix", "Agent", "Fix File", "", "")
        c._cmd("nython.agent.applyFix", "Agent", "Apply Fix", "", "")
        c._cmd("nython.agent.discard", "Agent", "Discard Fix", "", "")
        c._cmd("nython.agent.index", "Agent", "Index Workspace", "", "")
        c._cmd("nython.agent.chat", "Agent", "Focus Chat", "Ctrl+Alt+I", "")
        c._cmd("nython.agent.callHierarchy", "Agent", "Show Call Hierarchy", "Shift+Alt+H", "")
        c._cmd("nython.agent.explainProblem", "Agent", "Explain Problem", "", "")
        c._cmd("editor.action.quickFix", "Edit", "Quick Fix...", "Ctrl+.", "editorFocus")
        self.menu_items["View"].append("nython.agent.ask")
        self.menu_items["Edit"].append("editor.action.quickFix")
        self.keymap_default = self.reg.snapshot()

    # "AI: Analyse Current File" (round 73) is the agent's review now.
    def _exec(self, id, arg):
        if id == "nython.ai.analyze":
            self._dirty = true
            self._agent_command("review", "")
            return true
        return IDELive._exec(self, id, arg)

    def _command_enabled(self, id):
        if id == "nython.agent.applyFix" or id == "nython.agent.discard":
            return self.agent_pending != none
        return IDELive._command_enabled(self, id)

    def _tools_exec(self, id, arg):
        if id == "editor.action.quickFix":
            self._quick_fix()
            return true
        if not string_startswith(id, "nython.agent."):
            return IDELive._tools_exec(self, id, arg)
        var verb = string_slice(id, 13, len(id))
        if verb == "ask":
            if arg != none and arg != "":
                self._agent_command("ask", arg)
            else:
                self._open_prompt("t.agent.ask", "Ask the Agent", "A question about this workspace (where is ..., what calls ..., how does ...)", "")
        elif verb == "explain" or verb == "test" or verb == "doc":
            var sym = arg
            if sym == none or sym == "":
                sym = self._agent_symbol()
            if sym == "":
                self._open_prompt("t.agent." + verb, "Agent: " + verb, "A function or class name", "")
            else:
                self._agent_command(verb, sym)
        elif verb == "review" or verb == "fix":
            self._agent_command(verb, arg if arg != none else "")
        elif verb == "applyFix":
            self._agent_apply()
        elif verb == "discard":
            self.agent_pending = none
            self._notify("Fix discarded", "info")
        elif verb == "index":
            self._agent_index(true)
        elif verb == "chat":
            self._show_view("ai")
            self.focus = "agent"
            self._le("agent").reset(self.agent_input, true)
        elif verb == "callHierarchy":
            var s2 = arg
            if s2 == none or s2 == "":
                s2 = self._agent_symbol()
            if s2 == "":
                self._open_prompt("t.agent.calls", "Call Hierarchy", "A function name", "")
            else:
                self._agent_calls(s2)
        elif verb == "explainProblem":
            var pi = self._qf_problem_at_caret()
            if arg != none and arg != "":
                pi = int(arg)
            if pi < 0:
                self._notify("No problem at the caret", "info")
            else:
                self._agent_explain_problem(pi)
        return true

    def _tools_accept(self, action, value, item):
        if action == "t.agent.qf":
            if item != none:
                self._qf_run(int(item.value))
            return
        if action == "t.agent.calls":
            if string_strip(value) != "":
                self._agent_calls(string_strip(value))
            return
        if string_startswith(action, "t.agent."):
            var v = string_strip(value)
            if v != "":
                self._agent_command(string_slice(action, 8, len(action)), v)
            return
        IDELive._tools_accept(self, action, value, item)

    # The word under the caret (or the selection), for explain/test/doc.
    def _agent_symbol(self):
        if not self._is_text():
            return ""
        return self._selected_word()

    # ── the agent ────────────────────────────────────────────────────────────
    def _agent_root(self):
        if self.ws.root != "":
            return self.ws.root
        if self._is_text() and self.doc().path != "":
            return os_path_dirname(self.doc().path)
        return os_getcwd()

    def _agent_get(self):
        var root = self._agent_root()
        if self.agent == none or self.agent.root != os_path_abspath(root):
            var key = string_replace(string_replace(string_replace(os_path_abspath(root), "/", "_"), "\\", "_"), ":", "_")
            self.agent = NyxAgent(root, self.tmp + "/nyide_agent/" + key)
        return self.agent

    def _agent_index(self, force):
        var a = self._agent_get()
        if a.indexed and not force:
            a.sync()
            return a
        var t0 = time_ms()
        var n = a.index_workspace()
        a.save()
        self._notify("Agent: indexed " + str(n) + " files of " + os_path_basename(a.root) + " in " + str(int(time_ms() - t0)) + " ms", "info")
        return a

    # The document's text when it is open (unsaved edits included).
    def _agent_doc_text(self, path):
        var i = 0
        while i < len(self.docs):
            var d = self.docs[i]
            if d.kind == "file" and d.path == path and d.buf != none:
                return d.buf.get_all_text()
            i = i + 1
        return none

    def _agent_command(self, verb, arg):
        if verb == "calls" or verb == "callers" or verb == "callees":
            return self._agent_calls(arg)
        var a = self._agent_index(false)
        self.agent_last_verb = verb
        var rep = none
        try:
            if verb == "review" or verb == "fix":
                var p = arg
                if p == "" and self._is_text():
                    p = self.doc().path
                if p == "":
                    self._notify("Open a file first", "warn")
                    return none
                if not os_path_isabs(p):
                    p = path_join(a.root, p)
                if verb == "review":
                    rep = a.review(p, self._agent_doc_text(p))
                else:
                    rep = a.fix(p, self._agent_doc_text(p))
            else:
                rep = a.run_command(verb, arg, "")
        except Exception as e:
            rep = AgentReply("error", "@" + verb + " " + arg)
            rep.ok = false
            rep.add(type(e).__name__ + ": " + str(e), "err")
        self._agent_show(rep)
        return rep

    # Shows a reply: in the AGENT view, and in the Output panel.
    def _agent_show(self, rep):
        self.agent_reply = rep
        self.agent_items = rep.items
        self.agent_n = len(rep.items)
        self.agent_title = rep.title
        self.agent_count = self.agent_count + 1
        self.agent_pending = none
        if (rep.kind == "fix" or rep.kind == "doc") and rep.new_text != none and rep.diff != "":
            self.agent_pending = rep
            self.agent_apply_label = "Apply Fix" if rep.kind == "fix" else "Insert Docstring"
        self.tree_scroll = 0
        self._show_view("ai")
        self._output_write("── " + rep.title, "info")
        for it in rep.items:
            var k = "out"
            if it.style == "err" or it.style == "diff-":
                k = "err"
            elif it.style == "ok" or it.style == "diff+":
                k = "ok"
            elif it.style == "warn":
                k = "warn"
            elif it.style == "dim" or it.style == "code":
                k = "dim"
            self._output_write(it.text, k)
        if self.agent_pending != none:
            self._output_write("(Agent: Apply Fix - or the button in the AGENT view - applies it to the editor)", "dim")
        self._layout()
        self._dirty = true

    # Applies a pending fix or docstring to its editor: one undoable edit.
    def _agent_apply(self):
        var rep = self.agent_pending
        if rep == none:
            return false
        if not self._open_path(rep.path, -1, 0):
            return false
        var b = self.buf()
        var row = b.cursor_row
        var g = b.open_group()
        var last = b.line_count - 1
        b.delete_range(0, 0, last, len(b.get_line(last)))
        b.cursor_row = 0
        b.cursor_col = 0
        b.insert_text(rep.new_text)
        b.close_group(g)
        if row < b.line_count:
            b.cursor_row = row
            b.cursor_col = 0
        self._after_edit()
        self.agent_pending = none
        self.agent_applied = self.agent_applied + 1
        self._notify("Agent: " + ("fixes" if rep.kind == "fix" else "docstring") + " applied to " + os_path_basename(rep.path) + " (Ctrl+Z undoes)", "ok")
        self._dirty = true
        return true

    # A file was written or reloaded: the agent learns it at once.
    def _agent_file_changed(self, path):
        if self.agent != none and self.agent.indexed:
            self.agent.file_changed(path)

    def _write_doc(self, d, path):
        var ok = IDELive._write_doc(self, d, path)
        if ok:
            self._agent_file_changed(path)
        return ok

    def _reload_from_disk(self, d):
        IDELive._reload_from_disk(self, d)
        if d.path != "":
            self._agent_file_changed(d.path)

    # The completion list, re-ranked by the agent's model of this workspace's
    # code (NythonIDE._ac_open_now calls it after the native ranking).
    def _agent_rerank(self, row_text, start, typed):
        if self.agent == none or not self.agent.ranker.trained() or len(self.ac_items) < 2:
            return
        var rr = self.agent.rerank(self.ac_items, self.ac_kinds, string_slice(row_text, 0, start), typed)
        self.ac_items = rr[0]
        self.ac_kinds = rr[1]
        self.agent_rerank_n = self.agent_rerank_n + 1

    # ── the conversation (round 90) ──────────────────────────────────────────
    # A message typed in the AGENT view is routed to the agent's verbs by
    # what it says, the workspace's own symbol table deciding what a word
    # names: "/verb arg" explicitly; "explain X" / "what does X do" / a bare
    # function name -> explain; "tests for X" -> test; "document X" -> doc;
    # "who calls X" / "callers of X" / "what does X call" -> the call
    # hierarchy; "review" / "fix" (this file); anything else -> ask. "it",
    # "this" and "that" stand for the symbol the previous turn was about,
    # so a conversation can follow one function ("explain parse", "who
    # calls it", "write tests for it").
    def _agent_route(self, text):
        var t = string_strip(text)
        var low = string_lower(t)
        if string_startswith(t, "/") or string_startswith(t, "@"):
            var sp = string_find(t, " ")
            var verb = string_slice(t, 1, len(t)) if sp < 0 else string_slice(t, 1, sp)
            var arg = "" if sp < 0 else string_strip(string_slice(t, sp + 1, len(t)))
            return [string_lower(verb), self._agent_pronoun(arg)]
        var words = self._agent_words(low)
        if len(words) == 0:
            return ["ask", t]
        var w0 = words[0]
        if (w0 == "review" or w0 == "check" or w0 == "lint") and len(words) <= 3:
            return ["review", ""]
        if (w0 == "fix" or w0 == "repair") and len(words) <= 3:
            return ["fix", ""]
        var subj = ""
        if w0 == "explain" or w0 == "describe" or (w0 == "what" and len(words) >= 3 and (words[1] == "is" or words[1] == "does")):
            subj = self._agent_subject(words, 1)
            if w0 == "what" and words[1] == "does" and len(words) >= 4 and (words[len(words) - 1] == "call" or words[len(words) - 1] == "calls"):
                return ["callees", self._agent_pronoun(words[2])]
            if subj != "":
                return ["explain", subj]
        if w0 == "who" or w0 == "callers" or ((w0 == "what" or w0 == "which") and words.count("calls") > 0 and words.index("calls") == 1):
            subj = self._agent_subject(words, 1)
            if subj != "":
                return ["callers", subj]
        if w0 == "callees":
            subj = self._agent_subject(words, 1)
            if subj != "":
                return ["callees", subj]
        if w0 == "test" or w0 == "tests" or (w0 == "write" and words.count("tests") + words.count("test") > 0) or (w0 == "generate" and words.count("tests") + words.count("test") > 0):
            subj = self._agent_subject(words, 1)
            if subj != "":
                return ["test", subj]
        if w0 == "document" or w0 == "doc" or w0 == "docstring" or ((w0 == "write" or w0 == "draft") and words.count("docstring") > 0):
            subj = self._agent_subject(words, 1)
            if subj != "":
                return ["doc", subj]
        if len(words) == 1 and self._agent_known(words[0]):
            return ["explain", words[0]]
        return ["ask", t]

    def _agent_words(self, low):
        var out = []
        var cur = ""
        var i = 0
        while i < len(low):
            var ch = string_slice(low, i, i + 1)
            if self._is_word_ch(ch) or ch == ".":
                cur = cur + ch
            else:
                if cur != "":
                    out.append(cur)
                cur = ""
            i = i + 1
        if cur != "":
            out.append(cur)
        return out

    # The first word after `start` that names a workspace symbol (or a
    # pronoun for the previous turn's), skipping filler words.
    def _agent_subject(self, words, start):
        var skip = {"is": 1, "does": 1, "do": 1, "the": 1, "a": 1, "an": 1, "function": 1, "method": 1, "class": 1,
                    "for": 1, "of": 1, "to": 1, "me": 1, "please": 1, "calls": 1, "call": 1, "tests": 1, "test": 1,
                    "write": 1, "docstring": 1, "doc": 1, "about": 1, "what": 1}
        var i = start
        while i < len(words):
            var w = words[i]
            if w == "it" or w == "this" or w == "that" or w == "them":
                return self.agent_topic
            if not skip.has_key(w) and w != "":
                return w if self._agent_known(w) or i == len(words) - 1 else self._agent_case(w)
            i = i + 1
        return ""

    # The words were lower-cased for matching; give a symbol its real case.
    def _agent_case(self, w):
        if self.agent == none or not self.agent.indexed:
            return w
        for f in self.agent.model.functions():
            if string_lower(f.name) == w:
                return f.name
        for c in self.agent.model.classes():
            if string_lower(c.name) == w:
                return c.name
        return w

    def _agent_known(self, w):
        var a = self._agent_index(false)
        for f in a.model.functions():
            if f.name == w or string_lower(f.name) == w:
                return true
        for c in a.model.classes():
            if c.name == w or string_lower(c.name) == w:
                return true
        return false

    def _agent_pronoun(self, arg):
        var l = string_lower(string_strip(arg))
        if l == "it" or l == "this" or l == "that":
            return self.agent_topic
        return arg

    def _agent_chat(self, text):
        var t = string_strip(text)
        if t == "":
            return
        var rt = self._agent_route(t)
        self.agent_route_last = rt
        var verb = rt[0]
        var arg = rt[1]
        if verb == "callers" or verb == "callees" or verb == "calls":
            arg = self._agent_case(arg)
        elif verb == "explain" or verb == "test" or verb == "doc":
            arg = self._agent_case(arg)
        var rep = none
        if verb == "callers" or verb == "callees" or verb == "calls":
            rep = self._agent_calls(arg)
        elif verb == "ask" or verb == "explain" or verb == "test" or verb == "doc" or verb == "review" or verb == "fix":
            rep = self._agent_command(verb, arg)
        else:
            rep = self._agent_command("ask", t)
        if rep == none:
            return
        if verb == "explain" or verb == "test" or verb == "doc" or verb == "callers" or verb == "callees" or verb == "calls":
            if arg != "":
                self.agent_topic = arg
        self.agent_turns.append([t, rep])
        if len(self.agent_turns) > 30:
            self.agent_turns = self.agent_turns[len(self.agent_turns) - 30:]
        self.agent_turn = len(self.agent_turns) - 1
        self.agent_hist_i = -1

    def _agent_input_key(self, e):
        var k = e.key
        if self._field_key(e):
            return
        if k == "escape":
            self.focus = "editor"
        elif k == "enter":
            var v = self.agent_input
            self.agent_input = ""
            self._le("agent").reset("", true)
            self._agent_chat(v)
            self.focus = "agent"
        elif k == "up" or k == "down":
            # the questions asked so far, as a shell's history
            var n = len(self.agent_turns)
            if n == 0:
                return
            if self.agent_hist_i < 0:
                self.agent_hist_i = n
            self.agent_hist_i = self.agent_hist_i + (0 - 1 if k == "up" else 1)
            if self.agent_hist_i < 0:
                self.agent_hist_i = 0
            if self.agent_hist_i >= n:
                self.agent_hist_i = -1
                self.agent_input = ""
            else:
                self.agent_input = self.agent_turns[self.agent_hist_i][0]
            self._le("agent").reset(self.agent_input, true)

    # ── call hierarchy ───────────────────────────────────────────────────────
    # Callers of the function (and their callers, three levels, cycles cut),
    # then what it calls: the agent's call graph, every row a link.
    def _agent_calls(self, symbol):
        var a = self._agent_index(false)
        var rep = AgentReply("calls", "Call Hierarchy: " + symbol)
        var f = a.model.find_function(symbol)
        if f == none:
            rep.ok = false
            rep.add("No function named '" + symbol + "' in the workspace.", "err")
            self._agent_show(rep)
            return rep
        rep.add(f.signature() + "    " + f.where(), "head", a._path(f.rel), f.line)
        rep.add("Called by:", "dim")
        var seen = {}
        seen[f.key] = true
        var n = self._agent_calls_up(a, rep, f, 1, seen)
        if n == 0:
            rep.add("   (not called anywhere in the workspace)", "dim")
        rep.add("Calls:", "dim")
        var cs = a.model.callees(f)
        if len(cs) == 0:
            rep.add("   (no function of the workspace)", "dim")
        for g in cs:
            if g != none:
                rep.add("   " + g.qualname + "    " + g.where(), "item", a._path(g.rel), g.line)
        self.agent_topic = symbol
        self._agent_show(rep)
        return rep

    def _agent_calls_up(self, a, rep, f, depth, seen):
        var n = 0
        for c in a.model.callers(f):
            if c == none:
                continue
            n = n + 1
            var pad = self._rep("   ", depth)
            if seen.has_key(c.key):
                rep.add(pad + c.qualname + "    " + c.where() + "  (recursive)", "dim", a._path(c.rel), c.line)
                continue
            rep.add(pad + c.qualname + "    " + c.where(), "item", a._path(c.rel), c.line)
            if depth < 3:
                seen[c.key] = true
                self._agent_calls_up(a, rep, c, depth + 1, seen)
        return n

    # ── Quick Fix (Ctrl+.) and problems explained ────────────────────────────
    def _qf_problem_at_caret(self):
        if not self._is_text():
            return 0 - 1
        var d = self.doc()
        var key = d.path if d.path != "" else "untitled:" + d.title
        var row = d.buf.cursor_row + 1
        var best = 0 - 1
        var i = 0
        while i < len(self.problems):
            var p = self.problems[i]
            if p["path"] == key and p.get("line", 0) == row:
                best = i
                break
            i = i + 1
        return best

    # The actions for the caret's line: the parser's least-cost repairs of a
    # syntax error, the problem explained, the agent's fixes and drafts for
    # the function around the caret.
    def _quick_fix(self):
        if not self._is_text():
            return
        var d = self.doc()
        var b = d.buf
        var acts = []
        var pi = self._qf_problem_at_caret()
        if pi >= 0 and self.problems[pi].get("src", "") == "syntax":
            var cands = self.problems[pi].get("repairs", none)
            if cands == none:
                var reps = []
                try:
                    reps = _ny_syntax_repairs(string_join(b.lines, "\n"), d.path if d.path != "" else d.title)
                except Exception as e:
                    reps = []
                cands = reps[0][4] if len(reps) > 0 else []
            if len(cands) > 0:
                var k = 0
                while k < len(cands) and k < 5:
                    acts.append(["Repair: " + cands[k][0], "repair", cands[k][2]])
                    k = k + 1
        if pi >= 0:
            acts.append(["Explain this problem", "explain", pi])
        var fn = self._qf_function_at_caret()
        if self._code_lang(d.lang):
            acts.append(["Agent: review this file", "review", ""])
            acts.append(["Agent: fix this file", "fix", ""])
            if fn != "":
                acts.append(["Agent: explain " + fn, "explainsym", fn])
                acts.append(["Agent: draft a docstring for " + fn, "doc", fn])
                acts.append(["Agent: generate tests for " + fn, "test", fn])
                acts.append(["Agent: call hierarchy of " + fn, "calls", fn])
        if len(acts) == 0:
            self.status_msg = "No quick fixes here."
            return
        self.qf_actions = acts
        self.qf_row = b.cursor_row
        var items = []
        var i = 0
        while i < len(acts):
            var it = QuickItem(acts[i][0], "", str(i), "")
            if acts[i][1] == "repair":
                it.detail = "least-cost repair"
            items.append(it)
            i = i + 1
        self._qi_focus()
        self.qi.open("pick", "Quick Fix", "Select an action", items, "")
        self.qi.action = "t.agent.qf"

    # The function whose body holds the caret (the nearest def above it at a
    # smaller indentation), or the word under the caret if it names one.
    def _qf_function_at_caret(self):
        var b = self.buf()
        var syms = self._outline_syms()
        var row = b.cursor_row
        # the caret's line (or the nearest non-blank one above it) gives
        # the indentation a body must exceed
        var r0 = row
        while r0 > 0 and string_strip(b.get_line(r0)) == "":
            r0 = r0 - 1
        var ind = self._line_indent(b.get_line(r0))
        var best = ""
        var best_row = 0 - 1
        var i = 0
        while i < len(syms):
            var s = syms[i]
            if (s[1] == "function" or s[1] == "method") and s[2] <= row and s[2] > best_row:
                var dind = self._line_indent(b.get_line(s[2]))
                if s[2] == r0 or ind > dind:
                    # nothing between the def and the caret dedents to it
                    var k = s[2] + 1
                    var inside = true
                    while k <= r0 and inside:
                        var ln = b.get_line(k)
                        if string_strip(ln) != "" and self._line_indent(ln) <= dind:
                            inside = false
                        k = k + 1
                    if inside:
                        best = s[0]
                        best_row = s[2]
            i = i + 1
        return best

    def _qf_run(self, i):
        if i < 0 or i >= len(self.qf_actions):
            return
        var a = self.qf_actions[i]
        var kind = a[1]
        if kind == "repair":
            self._qf_apply_repair(a[2])
        elif kind == "explain":
            self._agent_explain_problem(a[2])
        elif kind == "review" or kind == "fix":
            self._agent_command(kind, "")
        elif kind == "explainsym":
            self._agent_command("explain", a[2])
        elif kind == "doc" or kind == "test":
            self._agent_command(kind, a[2])
        elif kind == "calls":
            self._agent_calls(a[2])

    # A repair's edits [op, line (1-based), column, text], in the original
    # text's coordinates: applied last first, as one undo step.
    def _qf_apply_repair(self, ops):
        if not self._can_edit():
            return
        var b = self.buf()
        var order = sorted(ops, key=lambda o: o[1] * 100000 + o[2], reverse=true)
        var g = b.open_group()
        for o in order:
            var row = o[1] - 1
            var col = o[2]
            if row < 0 or row >= b.line_count:
                continue
            if o[0] == "insert":
                b.cursor_row = row
                b.cursor_col = col
                b.insert_text(o[3])
            elif o[0] == "delete":
                var n = len(o[3])
                var nl = string_find(o[3], "\n")
                if nl < 0:
                    b.delete_range(row, col, row, col + n)
                else:
                    var parts = string_split(o[3], "\n")
                    b.delete_range(row, col, row + len(parts) - 1, len(parts[len(parts) - 1]))
        b.close_group(g)
        self.doc().sel_on = false
        self._after_edit()
        self.check_due = time_ms() + 50
        self._notify("Repair applied (Ctrl+Z undoes)", "ok")

    # A problem, explained from the code: where it is, the parser's repairs
    # for a syntax error, the names it may have meant for a NameError
    # (this file's symbols, the workspace's, the builtins - fuzzy ranked),
    # the workspace's definition to import, and what the index knows about
    # the words of the message.
    def _agent_explain_problem(self, pi):
        if pi < 0 or pi >= len(self.problems):
            return none
        var p = self.problems[pi]
        var msg = p["msg"]
        var path = p["path"]
        var rep = AgentReply("problem", "Problem: " + msg)
        rep.add(os_path_basename(path) + ":" + str(p.get("line", 0)) + ":" + str(p.get("col", 0)) + "  " + msg, "head", path if os_exists(path) else "", p.get("line", 0))
        var line_text = ""
        var di = self._find_doc(path)
        if di >= 0 and self.docs[di].buf != none and p.get("line", 0) >= 1:
            line_text = self.docs[di].buf.get_line(p["line"] - 1)
            rep.add(str(p["line"]) + " | " + string_strip(line_text), "code", path if os_exists(path) else "", p["line"])
        if p.get("src", "") == "syntax" and di >= 0:
            var d = self.docs[di]
            var reps = []
            try:
                reps = _ny_syntax_repairs(string_join(d.buf.lines, "\n"), d.path if d.path != "" else d.title)
            except Exception as e:
                reps = []
            if len(reps) > 0 and len(reps[0][4]) > 0:
                rep.add("The smallest edits that make it parse (Quick Fix, Ctrl+., applies one):", "dim")
                var k = 0
                while k < len(reps[0][4]) and k < 4:
                    rep.add("   " + reps[0][4][k][0], "ok")
                    k = k + 1
            else:
                rep.add("The parser found no small repair: the error may be earlier than the line shown.", "dim")
        var nm = self._agent_quoted_name(msg)
        if nm != "" and (string_find(msg, "is not defined") >= 0 or string_find(msg, "NameError") >= 0):
            var pool = []
            var syms = self._outline_syms()
            for s in syms:
                pool.append(s[0])
            for w in self.hl.builtins:
                pool.append(w)
            var near = self._agent_near_names(nm, pool)
            if len(near) > 0:
                rep.add("Did you mean: " + ", ".join(near[0:4]) + "?", "warn")
            var a = self._agent_index(false)
            var found = a.model.find(nm)
            for x2 in found:
                rep.add("'" + nm + "' is defined in " + x2.where() + " - import it from there", "item", a._path(x2.rel), x2.line)
        elif nm != "" and string_find(msg, "has no attribute") >= 0:
            var a2 = self._agent_index(false)
            for x3 in a2.model.find(nm):
                rep.add("'" + nm + "' exists as " + x3.where(), "item", a2._path(x3.rel), x3.line)
        var q = self._agent_index(false).ask(msg, 3)
        if q.ok and len(q.hits) > 0:
            rep.add("Related code in the workspace:", "dim")
            for h in q.hits:
                rep.add("   " + h.cite() + "  " + h.qualname, "item", self.agent._path(h.rel), h.snippet_line)
        self._agent_show(rep)
        self.agent_turns.append(["Explain: " + msg, rep])
        self.agent_turn = len(self.agent_turns) - 1
        return rep

    # Names within two edits of `nm` (a typo: Damerau-Levenshtein with
    # adjacent transpositions), closest first, then the fuzzy matches that
    # contain it as a subsequence (a word left out).
    def _agent_near_names(self, nm, pool):
        var scored = []
        var seen = {}
        for w in pool:
            if w == nm or seen.has_key(w) or abs(len(w) - len(nm)) > 2:
                continue
            seen[w] = true
            var dd = self._edit_distance(nm, w, 2)
            if dd <= 2:
                scored.append([dd, w])
        scored = sorted(scored, key=lambda x: x[0] * 1000 + len(x[1]))
        var out = [x[1] for x in scored]
        if len(out) > 0:
            return out
        for x in fuzzy_rank(nm, pool, 5):
            var cand = pool[x]
            if cand != nm and out.count(cand) == 0:
                out.append(cand)
        return out

    def _edit_distance(self, a, b, cap):
        var n = len(a)
        var m = len(b)
        var prev2 = []
        var prev = []
        var j = 0
        while j <= m:
            prev.append(j)
            j = j + 1
        var i = 1
        while i <= n:
            var cur = [i]
            var best = i
            j = 1
            while j <= m:
                var cost = 0 if string_slice(a, i - 1, i) == string_slice(b, j - 1, j) else 1
                var v = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
                if i > 1 and j > 1 and string_slice(a, i - 1, i) == string_slice(b, j - 2, j - 1) and string_slice(a, i - 2, i - 1) == string_slice(b, j - 1, j):
                    v = min(v, prev2[j - 2] + 1)
                cur.append(v)
                if v < best:
                    best = v
                j = j + 1
            if best > cap:
                return cap + 1
            prev2 = prev
            prev = cur
            i = i + 1
        return prev[m]

    def _agent_quoted_name(self, msg):
        var a = string_find(msg, "'")
        if a < 0:
            return ""
        var rest = string_slice(msg, a + 1, len(msg))
        var b = string_find(rest, "'")
        if b <= 0:
            return ""
        return string_slice(rest, 0, b)

    # A light bulb in the gutter of the caret's line when it has a problem
    # (a click opens Quick Fix).
    def _agent_bulb(self, r):
        if not self._is_text() or self.focus != "editor":
            return
        if self._qf_problem_at_caret() < 0:
            return
        var b = self.buf()
        var d = self.doc()
        var top = int(d.scroll_y / self.LINE_H)
        var y = self.ed_y + (b.cursor_row - top) * self.LINE_H - (d.scroll_y - top * self.LINE_H)
        if y < self.ed_y or y + self.LINE_H > self.ed_y + self.ed_h:
            return
        var s = self.dp(16)
        var x = self.ed_x + self.dp(1)
        self.icons.draw(r, "lightbulb", x, y + int((self.LINE_H - s) / 2), s, self.th.warn)
        self._hit(x, y, self.GLYPH_W, self.LINE_H, "@agent.bulb", "", "Quick Fix (Ctrl+.)")

    # Agent items for the editor's context menu.
    def _tools_editor_ctx(self, items):
        items = IDELive._tools_editor_ctx(self, items)
        items.append(["-", "", ""])
        if self._qf_problem_at_caret() >= 0:
            items.append(["Quick Fix...", "editor.action.quickFix", ""])
            items.append(["Explain Problem", "nython.agent.explainProblem", ""])
        items.append(["Explain with Agent", "nython.agent.explain", ""])
        items.append(["Show Call Hierarchy", "nython.agent.callHierarchy", ""])
        items.append(["Generate Tests", "nython.agent.test", ""])
        items.append(["Draft Docstring", "nython.agent.doc", ""])
        return items

    # A one-line summary of a workspace function for the editor's hover,
    # once the agent has indexed the workspace (never indexes for a hover).
    def _agent_hover(self, word):
        if self.agent == none or not self.agent.indexed:
            return ""
        var f = none
        for x in self.agent.model.find(word):
            f = x
            break
        if f == none:
            return ""
        if hasattr(f, "signature"):
            var s = f.signature()
            var ds = f.doc_summary()
            if ds != "":
                s = s + "  - " + ds
            var nc = len(self.agent.model.callers(f))
            s = s + "  (" + f.where() + ", called by " + str(nc) + ")"
            return s
        return "class " + f.name + "  (" + f.where() + ")"

    # ── painting: the AGENT view ─────────────────────────────────────────────
    def _draw_ai(self, r, x, w):
        var th = self.th
        self._view_actions(r, x, w, self.acts_agent)
        var y = self.content_y + self.SIDE_HEAD
        # the conversation's input, always at the top
        self._input(r, x + self.dp(12), y + self.dp(2), w - self.dp(24), self.dp(26), self.agent_input,
                    "Ask, or: explain f, who calls f, tests for f...", self.focus == "agent", "@agent.input", "")
        y = y + self.dp(34)
        # the earlier turns, newest first (a click shows that answer again)
        var nt = len(self.agent_turns)
        if nt > 1:
            var k = nt - 1
            var shown = 0
            while k >= 0 and shown < 3:
                if k != self.agent_turn:
                    var q = self.agent_turns[k][0]
                    var hov = self._hov(x, y, w, self.dp(20))
                    if hov:
                        r.fill_xywh(x, y, w, self.dp(20), th.hover)
                    self.icons.draw(r, "history", x + self.dp(14), y + self.dp(2), self.dp(16), th.text_faint)
                    r.text(self._elide(q, self.f_small, w - self.dp(46)), x + self.dp(34), y + int((self.dp(20) - self.small_h) / 2), self.f_small, th.text_dim)
                    self._hit(x, y, w, self.dp(20), "@agent.turn", k, q)
                    y = y + self.dp(20)
                    shown = shown + 1
                k = k - 1
            r.fill_xywh(x + self.dp(12), y + self.dp(3), w - self.dp(24), 1, th.panel_border)
            y = y + self.dp(8)
        if self.agent_reply == none:
            self._draw_agent_intro(r, x, w, y - self.dp(4))
            return
        r.clip_xywh(x, y, w - self.dp(4), self.status_y - y)
        r.text(self._elide(self.agent_title, self.f_ui_bold, w - self.dp(28)), x + self.dp(14), y + self.dp(4), self.f_ui_bold, th.text)
        y = y + self.dp(26)
        if self.agent_pending != none:
            var bw = int((w - self.dp(36)) / 2)
            self._button(r, x + self.dp(14), y, bw, self.dp(24), self.agent_apply_label, "nython.agent.applyFix", "", true)
            self._button(r, x + self.dp(22) + bw, y, bw, self.dp(24), "Discard", "nython.agent.discard", "", false)
            y = y + self.dp(32)
        var lh = self.ROW_H
        var i = self.tree_scroll
        while i < self.agent_n and y + lh <= self.status_y:
            var it = self.agent_items[i]
            var linked = it.path != ""
            if linked and self._hov(x, y, w, lh):
                r.fill_xywh(x, y, w, lh, th.hover)
            var font = self.f_small
            var col = th.text
            var st = it.style
            if st == "head":
                font = self.f_small_bold
            elif st == "code" or st == "diff+" or st == "diff-":
                font = self.f_mono_small
                col = th.text_dim
                if st == "diff+":
                    col = th.git_add
                elif st == "diff-":
                    col = th.git_del
            elif st == "dim":
                col = th.text_faint
            elif st == "ok":
                col = th.ok
            elif st == "warn":
                col = th.warn
            elif st == "err":
                col = th.err
            if linked and st != "code":
                col = th.link if st == "head" else col
            r.text(self._elide(it.text, font, w - self.dp(22)), x + self.dp(14), y + int((lh - self.small_h) / 2), font, col)
            if linked:
                self._hit(x, y, w, lh, "@agent.link", i, "")
            y = y + lh
            i = i + 1
        r.clear_clip()

    def _draw_agent_intro(self, r, x, w, y):
        var th = self.th
        r.text("Ask about this workspace:", x + self.dp(14), y + self.dp(6), self.f_ui_bold, th.text)
        self._button(r, x + self.dp(14), y + self.dp(30), w - self.dp(28), self.dp(26), "Review This File", "nython.agent.review", "", true)
        self._button(r, x + self.dp(14), y + self.dp(62), w - self.dp(28), self.dp(26), "Index Workspace", "nython.agent.index", "", false)
        var ty = y + self.dp(100)
        var tw0 = w - self.dp(28)
        r.text("Try:", x + self.dp(14), ty, self.f_small_bold, th.text_dim)
        r.text(self._elide("explain parse  /  who calls it", self.f_mono_small, tw0), x + self.dp(14), ty + self.dp(18), self.f_mono_small, th.text_faint)
        r.text(self._elide("tests for it  /  document it", self.f_mono_small, tw0), x + self.dp(14), ty + self.dp(34), self.f_mono_small, th.text_faint)
        r.text(self._elide("where is the config read?", self.f_mono_small, tw0), x + self.dp(14), ty + self.dp(50), self.f_mono_small, th.text_faint)
        r.text(self._elide("Ctrl+. on a problem: Quick Fix", self.f_small, tw0), x + self.dp(14), ty + self.dp(70), self.f_small, th.text_faint)
        ty = ty + self.dp(96)
        r.text("In the Terminal:", x + self.dp(14), ty, self.f_small_bold, th.text_dim)
        var tw = w - self.dp(28)
        r.text(self._elide("@ask <question>   @explain <symbol>", self.f_mono_small, tw), x + self.dp(14), ty + self.dp(18), self.f_mono_small, th.text_faint)
        r.text(self._elide("@test <function>  @doc <function>", self.f_mono_small, tw), x + self.dp(14), ty + self.dp(34), self.f_mono_small, th.text_faint)
        r.text(self._elide("@review [file]    @fix [file]", self.f_mono_small, tw), x + self.dp(14), ty + self.dp(50), self.f_mono_small, th.text_faint)
        self._draw_wrapped(r, "Answers come from your code: no model, no network.", x + self.dp(14), ty + self.dp(76), tw, self.f_small, th.text_faint, self.dp(16))

    # ── clicks ───────────────────────────────────────────────────────────────
    def _tools_click(self, cmd, arg, e):
        if cmd == "@agent.input":
            self.focus = "agent"
            self._field_click("agent", e)
            return true
        if cmd == "@agent.turn":
            if arg >= 0 and arg < len(self.agent_turns):
                var rep = self.agent_turns[arg][1]
                self.agent_reply = rep
                self.agent_items = rep.items
                self.agent_n = len(rep.items)
                self.agent_title = rep.title
                self.agent_turn = arg
                self.tree_scroll = 0
            return true
        if cmd == "@agent.bulb":
            self._quick_fix()
            return true
        if cmd == "@agent.link":
            if arg < self.agent_n:
                var it = self.agent_items[arg]
                if it.path != "":
                    self._open_path(it.path, max(it.line - 1, 0), 0)
                    self.focus = "editor"
            return true
        return IDELive._tools_click(self, cmd, arg, e)

    # ── the state dump (tools/ide_e2e.py) ────────────────────────────────────
    def _tools_dump(self, st):
        IDELive._tools_dump(self, st)
        st["agent_kind"] = self.agent_reply.kind if self.agent_reply != none else ""
        st["agent_ok"] = self.agent_reply.ok if self.agent_reply != none else false
        st["agent_title"] = self.agent_title
        st["agent_items"] = [it.text for it in self.agent_items[0:60]]
        st["agent_links"] = [[os_path_basename(it.path), it.line] for it in self.agent_items[0:60] if it.path != ""]
        st["agent_pending"] = self.agent_pending != none
        st["agent_applied"] = self.agent_applied
        st["agent_count"] = self.agent_count
        st["agent_files"] = len(self.agent.index.files) if self.agent != none else 0
        st["agent_trained"] = self.agent.ranker.files if self.agent != none else 0
        st["agent_rerank_n"] = self.agent_rerank_n
        st["agent_turns"] = [t[0] for t in self.agent_turns]
        st["agent_route"] = self.agent_route_last
        st["agent_topic"] = self.agent_topic
        st["agent_input"] = self.agent_input
        st["qf"] = [a[0] for a in self.qf_actions]
