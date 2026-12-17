# nython: module
# lib/nyx/session.ny - what every action of the nyx agent goes through
# (round 91): the permission gate, the audit event, the change journal with
# undo, and the unified diff shown before a file changes.
#
#   - Permission modes (after Claude Code's): "ask" asks before anything that
#     writes, runs or touches the system; "auto" writes files without asking
#     (every write is journaled and undoable) but asks before running code or
#     acting on the system; "yes" never asks; "plan" executes only what reads.
#     A risk class per tool: read < write < exec < system < destructive.
#   - Every tool call raises the audit event "nyx.tool.<name>" (PEP 578), so
#     an installed lib/nyaudit.ny policy can deny it whatever the mode says
#     (`nython -m nyx --policy FILE`).
#   - Transactional edits: a change that makes a file that parsed stop
#     parsing is rolled back at once and reported as a failed step - the
#     agent never leaves the project broken by one of its own edits.
#   - The journal (.nyx/journal.json under the project) keeps each change
#     set's files before and after, so `nyx --undo` reverts the last one
#     even from another process, and refuses when a file was edited since.

import sys

var RISK_ORDER = {"read": 0, "write": 1, "exec": 2, "system": 3, "destructive": 4}


def unified_diff(a_lines, b_lines, name_a, name_b, ctx=3):
    """A unified diff of two line lists (Myers hunks from the native
    text_diff); "" when they are equal."""
    var hunks = text_diff(a_lines, b_lines)
    if len(hunks) == 0:
        return ""
    var out = ["--- " + name_a, "+++ " + name_b]
    var i = 0
    while i < len(hunks):
        var j = i
        while j + 1 < len(hunks) and hunks[j + 1][0] - (hunks[j][0] + hunks[j][1]) <= ctx * 2:
            j = j + 1
        var a0 = max(hunks[i][0] - ctx, 0)
        var b0 = max(hunks[i][2] - (hunks[i][0] - a0), 0)
        var a1 = min(hunks[j][0] + hunks[j][1] + ctx, len(a_lines))
        var b1 = min(hunks[j][2] + hunks[j][3] + ctx, len(b_lines))
        out.append("@@ -" + str(a0 + 1) + "," + str(a1 - a0) + " +" + str(b0 + 1) + "," + str(b1 - b0) + " @@")
        var ai = a0
        var k = i
        while k <= j:
            var h = hunks[k]
            while ai < h[0]:
                out.append(" " + a_lines[ai])
                ai = ai + 1
            var x = 0
            while x < h[1]:
                out.append("-" + a_lines[h[0] + x])
                x = x + 1
            x = 0
            while x < h[3]:
                out.append("+" + b_lines[h[2] + x])
                x = x + 1
            ai = h[0] + h[1]
            k = k + 1
        while ai < a1:
            out.append(" " + a_lines[ai])
            ai = ai + 1
        i = j + 1
    return "\n".join(out) + "\n"


def is_code(path):
    var e = os_path_ext(path)
    return e == ".ny" or e == ".nyx" or e == ".py"


def parses(text, path):
    """True when the text parses (the IDE's own check: ny_check_syntax)."""
    try:
        return len(ny_check_syntax(string_split(text, "\n"), path)) == 0
    except Exception as e:
        return false


class Denied(Exception):
    pass


class Session:
    def __init__(self, root, mode="ask", out=none, ask=none):
        self.root = os_path_abspath(root if root != "" else os_getcwd())
        self.mode = mode
        self.out = out if out != none else print     # one line of output
        self.ask = ask                                 # question -> answer (none: stdin)
        self.allow_all = {}                            # risk -> true once answered "a"
        self.changes = []                              # this change set: [path, before, after]
        self.directive = ""
        self.log = []                                  # [tool, args, ok, summary]
        self.topic = ""                                # the symbol the last step was about
        self.current_file = ""                         # the IDE's active file, when given
        self.quiet = false
        self.refusals = 0                              # writes the gate or the parse guard refused
        self.journal_path = os_path_join(self.root, ".nyx", "journal.json")

    # ── paths ────────────────────────────────────────────────────────────────
    def path(self, p):
        if p == none or p == "":
            return self.root
        var q = os_path_expanduser(str(p))
        if not os_path_isabs(q):
            q = os_path_join(self.root, q)
        return os_path_normpath(q)

    def rel(self, p):
        var a = os_path_abspath(p)
        if string_startswith(a, self.root + "/") or string_startswith(a, self.root + "\\"):
            return string_slice(a, len(self.root) + 1, len(a))
        return a

    # ── permission ───────────────────────────────────────────────────────────
    def permit(self, tool, risk, what):
        """True when the tool may run: the audit hook first (a policy's
        deny wins), then the mode, then the person."""
        try:
            sys.audit("nyx.tool." + tool, what)
        except Exception as e:
            self.say("  denied by the audit policy: " + str(e))
            return false
        var r = RISK_ORDER.get(risk, 4)
        if r == 0:
            return true
        if self.mode == "plan":
            self.say("  (plan mode: not run) " + what)
            return false
        if self.mode == "yes":
            return true
        if self.mode == "auto" and r == 1:
            return true
        if self.allow_all.get(risk, false):
            return true
        var a = self.question("Allow " + tool + ": " + what + " ? [y]es / [n]o / [a]lways for " + risk + " > ")
        a = string_lower(string_strip(a))
        if a == "a" or a == "always":
            self.allow_all[risk] = true
            return true
        return a == "y" or a == "yes"

    def question(self, q):
        if self.ask != none:
            return self.ask(q)
        sys.stdout.write(q)
        sys.stdout.flush()
        try:
            return input()
        except EOFError:
            return "n"

    def say(self, line):
        if not self.quiet:
            self.out(line)

    # ── files ────────────────────────────────────────────────────────────────
    def read(self, p):
        var q = self.path(p)
        if not os_path_isfile(q):
            raise FileNotFoundError("no such file: " + self.rel(q))
        return read_file(q)

    def write(self, p, new_text, tool="write_file"):
        """Writes a file after showing its diff and passing the gate; the
        change is journaled; an edit that breaks the parse is undone. The
        number of changed lines, or -1 when it was not written."""
        var q = self.path(p)
        var existed = os_path_isfile(q)
        var old = read_file(q) if existed else ""
        if existed and old == new_text:
            return 0
        var a = string_split(old, "\n") if existed else []
        var b = string_split(new_text, "\n")
        var d = unified_diff(a, b, "a/" + self.rel(q), "b/" + self.rel(q))
        var changed = 0
        for ln in string_split(d, "\n"):
            if (string_startswith(ln, "+") or string_startswith(ln, "-")) and not string_startswith(ln, "+++") and not string_startswith(ln, "---"):
                changed = changed + 1
        if not self.quiet:
            for ln in string_split(d.rstrip(), "\n")[0:200]:
                self.out("  " + ln)
        if not self.permit(tool, "write", ("create " if not existed else "edit ") + self.rel(q)):
            self.refusals = self.refusals + 1
            return 0 - 1
        if is_code(q) and existed and parses(old, q) and not parses(new_text, q):
            self.say("  ! the edit would stop " + self.rel(q) + " from parsing: not written")
            self.refusals = self.refusals + 1
            return 0 - 1
        var dir = os_path_dirname(q)
        if dir != "" and not os_path_isdir(dir):
            os_makedirs(dir)
        write_file(q, new_text)
        self.changes.append([q, old if existed else none, new_text])
        return changed

    def delete(self, p):
        var q = self.path(p)
        if not os_path_isfile(q):
            raise FileNotFoundError("no such file: " + self.rel(q))
        if not self.permit("delete_file", "destructive", "delete " + self.rel(q)):
            self.refusals = self.refusals + 1
            return false
        var old = read_file(q)
        os_remove(q)
        self.changes.append([q, old, none])
        return true

    # ── the journal ──────────────────────────────────────────────────────────
    def _load_journal(self):
        if not os_path_isfile(self.journal_path):
            return []
        try:
            var j = json_decode(read_file(self.journal_path))
            return j if isinstance(j, list) else []
        except Exception as e:
            return []

    def commit(self):
        """Closes the change set: appends it to the journal (the last 50)."""
        if len(self.changes) == 0:
            return none
        var j = self._load_journal()
        # one entry per file: the text before the first change, after the last
        var merged = {}
        var order = []
        for c in self.changes:
            if merged.has_key(c[0]):
                merged[c[0]]["after"] = c[2]
            else:
                merged[c[0]] = {"path": c[0], "before": c[1], "after": c[2]}
                order.append(c[0])
        var files = [merged[k] for k in order if not (merged[k]["before"] == merged[k]["after"])]
        if len(files) == 0:
            self.changes = []
            return none
        var entry = {"id": (j[len(j) - 1]["id"] + 1) if len(j) > 0 else 1, "time": time_iso(),
                     "directive": self.directive, "files": files}
        j.append(entry)
        if len(j) > 50:
            j = j[len(j) - 50:]
        os_makedirs(os_path_dirname(self.journal_path), exist_ok=true)
        # the agent's own state is never part of the project's history
        var ign = os_path_join(os_path_dirname(self.journal_path), ".gitignore")
        if not os_path_isfile(ign):
            write_file(ign, "*\n")
        write_file(self.journal_path, json_encode(j))
        self.changes = []
        return entry["id"]

    def undo(self):
        """Reverts the last change set; refuses a file edited since."""
        var j = self._load_journal()
        if len(j) == 0:
            self.say("Nothing to undo.")
            return false
        var e = j[len(j) - 1]
        for f in e["files"]:
            var now = read_file(f["path"]) if os_path_isfile(f["path"]) else none
            if now != f["after"]:
                self.say("Cannot undo #" + str(e["id"]) + ": " + self.rel(f["path"]) + " changed since.")
                return false
        for f in e["files"]:
            if f["before"] == none:
                os_remove(f["path"])
            else:
                write_file(f["path"], f["before"])
        j.pop()
        write_file(self.journal_path, json_encode(j))
        self.say("Undid #" + str(e["id"]) + " (" + e["directive"] + "): " + str(len(e["files"])) + " file(s) restored.")
        return true

    def history(self):
        return [[e["id"], e["time"], e["directive"], [self.rel(f["path"]) for f in e["files"]]] for e in self._load_journal()]
