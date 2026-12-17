# ide_workshop.ny - the Language Workshop: define language extensions
# (keywords, rewrite rules, macros, infix/prefix operators, symbolic
# operators) through the lang_* builtins and try them at once.
#
# This is the panel's model only: the IDE draws it with its own theme,
# metrics and inputs (ide_paint.ny _draw_workshop) and routes clicks and keys
# to it (nython_ide.ny, "@ws.*" and the "ws0".."ws4" fields). The panel it
# replaces drew itself with private colours and fonts at positions computed
# once from its 100x100 constructor rectangle, was never made visible (the
# IDE never called show()), and read its text fields through two different
# attribute names - the LANGUAGE WORKSHOP tab was an empty panel.
#
# Imported by nython_ide.ny.

class LangWorkshopPanel:
    def __init__(self, x, y, w, h):
        # the rectangle the IDE last laid the panel out in (set_pos/set_size)
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.visible = false
        self.kinds = ["token", "rewrite", "macro", "infix", "prefix", "operator"]
        self.kind_titles = ["Keyword", "Rewrite", "Macro", "Infix", "Prefix", "Symbol"]
        self.kind_idx = 1
        # the five inputs: name, trigger/pattern, expansion/handler,
        # precedence, and the live test's code
        self.vals = ["", "", "", "50", ""]
        self.field = 0
        self.status = ""
        self.status_kind = "info"
        self.tokens = []
        self.rules = []
        self.ops = []
        self.version = -1
        self.entries_cache = none
        self.entries_ver = -2
        self.out_lines = []
        self.out_kinds = []
        # [title, kind, name, trigger, expansion, prec, a test to run]
        self.examples = [
            ["unless (rewrite)", "rewrite", "unless_kw", "unless\\s+(.+?)\\s*:", "if not \\1:", "0", "unless 3 > 5: print('small')"],
            ["has (infix word)", "infix", "has_op", "has", "b in a", "60", "[1, 2, 3] has 2"],
            ["sq (prefix word)", "prefix", "sq_op", "sq", "a * a", "50", "sq 7 + 1"],
            ["<+> (symbol)", "operator", "concat", "<+>", "str(a) + str(b)", "50", "1 <+> 2"],
            ["|> (rewrite)", "rewrite", "pipe", "(\\w+)\\s*\\|>\\s*(\\w+)", "\\2(\\1)", "0", "[3, 1, 2] |> sorted"],
            ["log (macro)", "macro", "log_m", "log", "'log: ' + ' '.join(args)", "0", "log hello world"],
        ]

    # ── layout (the IDE calls these from its layout pass) ─────────────────
    def set_pos(self, x, y):
        self.x = x
        self.y = y

    def set_size(self, w, h):
        self.w = w
        self.h = h

    def show(self):
        self.visible = true
        self.refresh()

    def hide(self):
        self.visible = false

    # ── what the form shows for the selected kind ─────────────────────────
    def kind(self):
        return self.kinds[self.kind_idx]

    def set_kind(self, i):
        if i >= 0 and i < len(self.kinds):
            self.kind_idx = i
            self.status = ""
            if not self.field_shown(self.field):
                self.field = self.first_field()

    # Which of the four form inputs the kind uses.
    def field_shown(self, i):
        if i == 4:
            return true
        if i == 3:
            return self.kind() == "infix" or self.kind() == "operator"
        return i >= 0 and i < 3

    def first_field(self):
        if self.kind() == "operator":
            return 1
        return 0

    def field_label(self, i):
        var k = self.kind()
        if i == 0:
            if k == "operator":
                return "Description"
            return "Name"
        if i == 1:
            if k == "token":
                return "Pattern"
            if k == "rewrite":
                return "Pattern"
            if k == "operator":
                return "Symbol"
            return "Word"
        if i == 2:
            if k == "token":
                return "Description"
            if k == "rewrite":
                return "Replacement"
            return "Handler"
        if i == 3:
            return "Precedence"
        return "Code"

    def field_hint(self, i):
        var k = self.kind()
        if i == 0:
            if k == "operator":
                return "optional"
            if k == "token":
                return "the keyword, e.g. has"
            return "a unique rule name"
        if i == 1:
            if k == "token":
                return "regex, optional (the name itself when empty)"
            if k == "rewrite":
                return "regex over the source, e.g. unless\\s+(.+?):"
            if k == "operator":
                return "e.g. <+>"
            return "the word that triggers it, e.g. sq"
        if i == 2:
            if k == "token":
                return "optional"
            if k == "rewrite":
                return "\\1 .. \\9 are the groups, e.g. if not \\1:"
            if k == "macro":
                return "expression of args (the words after it)"
            if k == "prefix":
                return "expression of a, e.g. a * a"
            return "expression of a and b, e.g. b in a"
        if i == 3:
            return "50"
        return "code to run with the extensions, then Enter"

    # ── the registry ──────────────────────────────────────────────────────
    def refresh(self):
        self.tokens = lang_list_tokens()
        self.rules = lang_list_rules()
        self.ops = lang_list_operators()
        self.version = lang_version()

    # Called every frame the panel is drawn: cheap unless something defined
    # an extension since (lang_version moves).
    def sync(self):
        if lang_version() != self.version:
            self.refresh()

    # A one-line description of each registry entry, with what removes it:
    # [text, kind tag, "@ws.remove" argument].
    def entries(self):
        # built once per registry version: the panel asks every frame
        if self.entries_ver == self.version and self.entries_cache != none:
            return self.entries_cache
        var out = self._entries()
        self.entries_cache = out
        self.entries_ver = self.version
        return out

    def _entries(self):
        var out = []
        var i = 0
        while i < len(self.tokens):
            var t = self.tokens[i]
            var s = t["name"]
            if t["pattern"] != "":
                s = s + "  /" + t["pattern"] + "/"
            out.append([s, "keyword", "token:" + t["name"]])
            i = i + 1
        i = 0
        while i < len(self.rules):
            var r = self.rules[i]
            var s2 = r["name"]
            var tag = r["kind"]
            if tag == "rewrite":
                s2 = s2 + "  " + r["pattern"] + "  ->  " + r["expansion"]
            elif tag == "infix_op":
                tag = "infix"
                s2 = s2 + "  a " + r["trigger"] + " b  (precedence " + str(r["prec"]) + ")"
            elif tag == "prefix_op":
                tag = "prefix"
                s2 = s2 + "  " + r["trigger"] + " a"
            elif tag == "macro":
                s2 = s2 + "  " + r["trigger"] + " ..."
            out.append([s2, tag, "rule:" + r["name"]])
            i = i + 1
        i = 0
        while i < len(self.ops):
            var o = self.ops[i]
            var s3 = o["symbol"] + "  " + o["arity"] + "  (precedence " + str(o["prec"]) + ")"
            if o["desc"] != "":
                s3 = s3 + "  " + o["desc"]
            out.append([s3, "symbol", "op:" + o["symbol"]])
            i = i + 1
        return out

    def remove(self, what):
        var colon = string_find(what, ":")
        if colon < 0:
            return
        var kind = string_slice(what, 0, colon)
        var name = string_slice(what, colon + 1, len(what))
        if kind == "token":
            lang_remove_token(name)
        elif kind == "rule":
            lang_remove_rule(name)
        elif kind == "op":
            lang_remove_operator(name)
        self.refresh()
        self._say("Removed " + name, "info")

    def reset_all(self):
        lang_reset()
        self.refresh()
        self._say("Every extension was removed", "warn")

    def clear(self):
        self.vals[0] = ""
        self.vals[1] = ""
        self.vals[2] = ""
        self.vals[3] = "50"
        self.status = ""
        self.field = self.first_field()

    def load_example(self, i):
        if i < 0 or i >= len(self.examples):
            return
        var ex = self.examples[i]
        var k = 0
        while k < len(self.kinds):
            if self.kinds[k] == ex[1]:
                self.kind_idx = k
            k = k + 1
        self.vals[0] = ex[2]
        self.vals[1] = ex[3]
        self.vals[2] = ex[4]
        self.vals[3] = ex[5]
        self.vals[4] = ex[6]
        self.field = self.first_field()
        self._say("Example loaded: Register it, then Run the test", "info")

    def _say(self, msg, kind):
        self.status = msg
        self.status_kind = kind

    # The handler typed as an expression, made a function of the operands.
    def _handler(self, params, expr, fallback):
        var body = string_strip(expr)
        if body == "":
            body = fallback
        try:
            return eval("lambda " + params + ": " + body)
        except Exception as e:
            self._say("Handler: " + type(e).__name__ + ": " + str(e), "err")
            return none

    def register(self):
        var k = self.kind()
        var name = string_strip(self.vals[0])
        var trig = string_strip(self.vals[1])
        var exp = string_strip(self.vals[2])
        var prec = 50
        var ps = string_strip(self.vals[3])
        if ps != "":
            try:
                prec = int(ps)
            except Exception as e:
                self._say("Precedence must be a whole number", "err")
                return false
        if k != "operator" and name == "":
            self._say("A name is required", "err")
            return false
        if k != "token" and trig == "":
            self._say(self.field_label(1) + " is required", "err")
            return false
        if k == "token":
            lang_define_token(name, trig, "keyword", exp)
            self._say("Keyword '" + name + "' defined", "ok")
        elif k == "rewrite":
            lang_define_rule(name, "rewrite", "", trig, exp, 0)
            self._say("Rewrite '" + name + "' defined: code is rewritten before it is read", "ok")
        elif k == "macro":
            var mf = self._handler("*args", exp, "print(*args)")
            if mf == none:
                return false
            lang_define_token(trig, "", "keyword", "macro " + name)
            lang_define_macro(name, trig, mf)
            self._say("Macro '" + name + "' defined: '" + trig + " ...' calls it with the words after it", "ok")
        elif k == "infix":
            var inf = self._handler("a, b", exp, "(a, b)")
            if inf == none:
                return false
            lang_define_token(trig, "", "operator", "infix " + name)
            lang_define_infix(name, trig, inf, prec)
            self._say("Infix '" + trig + "' defined: a " + trig + " b", "ok")
        elif k == "prefix":
            var pf = self._handler("a", exp, "a")
            if pf == none:
                return false
            lang_define_token(trig, "", "operator", "prefix " + name)
            lang_define_prefix(name, trig, pf)
            self._say("Prefix '" + trig + "' defined: " + trig + " a", "ok")
        elif k == "operator":
            var of = self._handler("a, b", exp, "(a, b)")
            if of == none:
                return false
            lang_define_operator(trig, "infix", prec, of, name)
            self._say("Symbol '" + trig + "' defined: a " + trig + " b", "ok")
        self.refresh()
        return true

    # The live test: the code runs with every extension, through the
    # rewrites, in a scope of its own; its value or its error is shown.
    def run_test(self):
        var code = string_strip(self.vals[4])
        if code == "":
            self._say("Type code to run in the Code box", "warn")
            return
        self._out("> " + code, "cmd")
        # what the code prints is shown too (the IDE's own stdout is not on
        # screen): sys.stdout is a buffer while it runs
        import io
        import sys
        var buf = io.StringIO()
        var saved = sys.stdout
        sys.stdout = buf
        var v = none
        var err = ""
        try:
            v = lang_eval(code, true)
        except Exception as e:
            err = type(e).__name__ + ": " + str(e)
        finally:
            sys.stdout = saved
        var printed = buf.getvalue()
        if string_endswith(printed, "\n"):
            printed = string_slice(printed, 0, len(printed) - 1)
        if printed != "":
            self._out(printed, "out")
        if err != "":
            self._out(err, "err")
        elif v != none:
            self._out(repr(v), "out")
        elif printed == "":
            self._out("(no value)", "dim")

    def _out(self, text, kind):
        var parts = string_split(text, "\n")
        var i = 0
        while i < len(parts):
            self.out_lines.append(parts[i])
            self.out_kinds.append(kind)
            i = i + 1
        if len(self.out_lines) > 200:
            self.out_lines = self.out_lines[100:]
            self.out_kinds = self.out_kinds[100:]

    def clear_output(self):
        self.out_lines = []
        self.out_kinds = []
