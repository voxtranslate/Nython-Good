# nython: module
# lib/nyx/planner.ny - from a directive in plain words to a plan of tool
# calls, offline and deterministic (round 91).
#
#   nyx "rename parse_cfg to parse_config then add docstrings to config.ny"
#   nyx "fix app.ny and run the tests"
#   nyx "write tests for the function that clamps values"
#
# A directive is split into clauses ("then", "and then", ";", ", then"); each
# clause is matched against intent patterns (rename, document, test, fix,
# review, explain, callers, run, format, replace, create class/function,
# todos, search, definition/references, git, undo, system, processes, kill,
# shell, show a file, delete), and its arguments are *resolved against the
# project*: a name the program model knows is a symbol, an existing path is
# a file, "it"/"this"/"that" is the previous clause's subject, "this file" is
# the editor's file, and a referring expression ("the function that parses
# the config") is resolved by retrieval - the project's BM25F index ranks
# the definitions and the best function or class stands for the phrase
# (reference resolution by retrieval, after Winograd's SHRDLU resolving
# descriptions against its world model, here the program model). A clause no
# pattern takes becomes a question to the index, so every directive gets an
# answer.

import re
from nyx.tools import agent_of

var _FILLER = re.compile(r"^(?:please|could you|can you|would you|nyx,?|kindly)\s+", re.I)
var _SPLIT = re.compile(r"\s*(?:;|,?\s+and then\s+|,?\s+then\s+|\.\s+(?=[A-Za-z]))\s*", re.I)


class Step:
    def __init__(self, tool, args, why):
        self.tool = tool
        self.args = args
        self.why = why

    def __repr__(self):
        return "Step(" + self.tool + ", " + str(self.args) + ")"


class Plan:
    def __init__(self, directive):
        self.directive = directive
        self.steps = []
        self.notes = []          # what was resolved, and how

    def add(self, tool, args, why):
        self.steps.append(Step(tool, args, why))


def _clean(t):
    var x = string_strip(t)
    while string_endswith(x, ".") or string_endswith(x, "!") or string_endswith(x, "?"):
        x = string_strip(string_slice(x, 0, len(x) - 1))
    if len(x) >= 2 and ((string_startswith(x, "`") and string_endswith(x, "`")) or (string_startswith(x, "\"") and string_endswith(x, "\"")) or (string_startswith(x, "'") and string_endswith(x, "'"))):
        x = string_slice(x, 1, len(x) - 1)
    return x


class Planner:
    def __init__(self, session):
        self.s = session
        self.subject = session.topic         # the clause before's subject

    # ── resolution ───────────────────────────────────────────────────────────
    def _file(self, t):
        """A path the words name, or ""."""
        var x = _clean(t)
        var low = string_lower(x)
        if low == "this file" or low == "the current file" or low == "the file" or low == "it" and self.s.current_file != "" and self.subject == "":
            return self.s.current_file
        for pre in ["the file ", "file ", "the module ", "module "]:
            if string_startswith(low, pre):
                x = string_slice(x, len(pre), len(x))
        if os_path_isfile(self.s.path(x)):
            return x
        if os_path_isfile(self.s.path(x + ".ny")):
            return x + ".ny"
        return ""

    def _folder(self, t):
        var x = _clean(t)
        var low = string_lower(x)
        if low == "" or low == "the project" or low == "everything" or low == "all files" or low == "all the files" or low == "the code" or low == "the codebase" or low == "the workspace":
            return ""
        if os_path_isdir(self.s.path(x)):
            return x
        return none

    def symbol(self, t, plan):
        """The symbol a phrase names: a known name, a pronoun, or the best
        retrieval hit for a description."""
        var x = _clean(t)
        var low = string_lower(x)
        if low == "it" or low == "this" or low == "that" or low == "this function" or low == "that function" or low == "them":
            if self.subject != "":
                return self.subject
        for pre in ["the function ", "function ", "the method ", "method ", "the class ", "class ", "def "]:
            if string_startswith(low, pre):
                x = string_slice(x, len(pre), len(x))
                low = string_lower(x)
        x = string_strip(string_split(x, "(")[0])
        low = string_lower(x)
        var ag = agent_of(self.s)
        if re.fullmatch(r"[A-Za-z_][\w.]*", x) and len(ag.model.find(x)) > 0:
            return x
        # a description: the best definition retrieval finds for it
        var q = re.sub(r"^(?:the|a|an)?\s*(?:function|method|class|code)?\s*(?:that|which|who)?\s*", "", low)
        var rep = ag.ask(q if q != "" else low, 5)
        for h in rep.hits:
            if h.kind == "function" or h.kind == "method" or h.kind == "class":
                plan.notes.append("\"" + x + "\" -> " + h.qualname + " (" + h.cite() + ")")
                return h.qualname
        return x

    # ── the clauses ──────────────────────────────────────────────────────────
    def plan(self, directive):
        var p = Plan(directive)
        var text = string_strip(directive)
        var clauses = [c for c in _SPLIT.split(text) if string_strip(c) != ""]
        # "X and Y" where Y starts with a verb we know is two clauses too
        var more = []
        for c in clauses:
            var parts = re.split(r",?\s+and\s+(?=(?:run|test|add|write|fix|rename|format|review|commit|explain|show|list|check|document|generate|create|delete|replace|kill|who|where|what|which|find|undo)\b)", c, flags=re.I)
            for x in parts:
                if string_strip(x) != "":
                    more.append(x)
        for c in more:
            self.clause(_FILLER.sub("", string_strip(c)), p)
        return p

    def clause(self, c, p):
        var m = none
        var low = string_lower(c)
        # undo / history
        if re.fullmatch(r"undo(?: (?:that|it|the last change))?", low):
            p.add("undo", {}, "revert the last change set")
            return
        # rename
        m = re.match(r"rename\s+(.+?)\s+(?:to|as|into)\s+`?(\w+)`?\s*$", c, re.I)
        if m:
            var sym = self.symbol(m.group(1), p)
            p.add("rename_symbol", {"old": sym, "new": m.group(2)}, "rename " + sym + " to " + m.group(2))
            self.subject = m.group(2)
            return
        # docstrings
        m = re.match(r"(?:add|write|generate|draft|insert|create)\s+(?:a\s+|the\s+)?(?:doc\s*strings?|docs?|documentation|comments)\s+(?:to|for|in)\s+(.+)$", c, re.I) or re.match(r"(?:document)\s+(.+)$", c, re.I)
        if m:
            var tgt = m.group(1)
            var tl = string_lower(_clean(tgt))
            tl = re.sub(r"^(?:all|every|each)\s+(?:the\s+)?(?:public\s+)?(?:functions?|methods?)\s+(?:in|of)\s+", "", tl)
            var f = self._file(tl) if tl != string_lower(_clean(tgt)) else self._file(tgt)
            if f != "":
                p.add("add_docstrings", {"target": f}, "docstrings for every public function of " + f)
            else:
                var sym = self.symbol(tgt, p)
                p.add("add_docstrings", {"target": sym}, "a docstring for " + sym)
                self.subject = sym
            return
        # tests
        m = re.match(r"run\s+(?:all\s+)?(?:the\s+)?(?:unit\s+)?tests?(?:\s+(?:in|of|for)\s+(.+))?$", c, re.I)
        if m:
            var tp = _clean(m.group(1)) if m.group(1) != none else ""
            p.add("run_tests", {"path": tp}, "run the tests" + (" in " + tp if tp != "" else ""))
            return
        m = re.match(r"(?:write|generate|create|add|make)\s+(?:some\s+|unit\s+)*tests?\s+(?:for|of|to)\s+(.+)$", c, re.I) or re.match(r"test\s+(.+)$", c, re.I)
        if m:
            var tgt2 = m.group(1)
            var f2 = self._file(tgt2)
            if f2 != "":
                for x in ny_symbols(string_split(read_file(self.s.path(f2)), "\n")):
                    if x[1] == "function" and not string_startswith(x[0], "_"):
                        p.add("generate_tests", {"symbol": x[0]}, "tests for " + x[0])
            else:
                var sym2 = self.symbol(tgt2, p)
                p.add("generate_tests", {"symbol": sym2}, "tests for " + sym2)
                self.subject = sym2
            return
        # fix
        m = re.match(r"(?:fix|repair|correct)\s*(.*)$", c, re.I)
        if m:
            var tgt3 = re.sub(r"^(?:the\s+)?(?:errors?|bugs?|problems?|issues?|syntax errors?)\s*(?:in|of)?\s*", "", _clean(m.group(1)), flags=re.I)
            var f3 = self._file(tgt3) if tgt3 != "" else (self.s.current_file if self.s.current_file != "" else "")
            if f3 != "":
                p.add("fix_file", {"path": f3}, "repair and fix " + f3)
                p.add("check", {"path": f3, "strict": true}, "check " + f3 + " parses")
            else:
                var d3 = self._folder(tgt3)
                p.add("check", {"path": d3 if d3 != none else ""}, "find the syntax errors")
                p.add("fix_all", {"path": d3 if d3 != none else ""}, "repair every file that does not parse, then the mechanical fixes")
            return
        # round 92, machine phrasings: "how much memory is free", "check disk space", "is port 8080 open", "pause process 5"
        if re.match(r"(?:check|show|how much|what(?:'s| is)|display)\s+(?:the\s+)?(?:free\s+|available\s+|used\s+|my\s+)?(?:disk|memory|ram|cpu|swap|battery|uptime|load|gpu|storage)(?:\s+(?:space|usage|use|left|free|status|load|level))?(?:\s+(?:is\s+)?(?:free|left|available|used|in use))?\??$|(?:show|display|print)\s+(?:the\s+)?uptime$|how long (?:has|have) (?:the\s+)?(?:machine|computer|system) (?:been )?(?:up|running)\??$", low):
            p.add("system_info", {}, "the machine's resources")
            return
        m = re.match(r"(?:which|what)\s+process(?:es)?\s+(?:is\s+|are\s+)?(?:using|uses|eats|eating|takes|taking|hogs|hogging)\s+(?:the\s+)?most\s+(cpu|memory|ram)\??$", low)
        if m:
            p.add("processes", {"sort": "cpu" if m.group(1) == "cpu" else "memory", "limit": 5}, "the busiest processes by " + m.group(1))
            return
        m = re.match(r"is\s+(?:tcp\s+|udp\s+)?port\s+(\d+)\s+(?:open|in use|used|taken|listening|busy)\??$", low)
        if m:
            p.add("listening_ports", {"port": int(m.group(1)), "verbose": true}, "who listens on port " + m.group(1))
            return
        m = re.match(r"(pause|suspend|freeze|resume|continue|unpause|thaw|unfreeze)\s+(?:the\s+)?(?:process\s+|pid\s+)?(\d+)$", low)
        if m:
            var stopping = m.group(1) in ["pause", "suspend", "freeze"]
            p.add("kill_process", {"pid": int(m.group(2)), "signal": "stop" if stopping else "cont"}, ("pause" if stopping else "resume") + " process " + m.group(2))
            return
        m = re.match(r"(lower|raise|increase|reduce)\s+(?:the\s+)?priority\s+of\s+(?:process\s+|pid\s+)?(\d+)$", low)
        if m:
            p.add("set_priority", {"pid": int(m.group(2)), "nice": 10 if m.group(1) in ["lower", "reduce"] else -5}, ("lower" if m.group(1) in ["lower", "reduce"] else "raise") + " the priority of " + m.group(2))
            return
        m = re.match(r"(?:limit|throttle|cap|restrict)\s+(?:the\s+)?([A-Za-z][\w.+-]*)(?:\s+process(?:es)?)?\s+(?:to|at)\s+(\d+)\s*%(?:\s+cpu)?(?:\s+for\s+(\d+)\s*(s|sec|secs|seconds?|m|min|mins|minutes?|h|hours?)?)?(\s+in the background)?$|set\s+(?:a\s+)?cpu limit\s+(?:for|on|of)\s+([A-Za-z][\w.+-]*)\s+(?:to|at)\s+(\d+)\s*%$", low)
        if m and (m.group(1) or m.group(6)) not in ["process", "the", "memory"]:
            var nm2 = m.group(1) or m.group(6)
            var pc = int(m.group(2) or m.group(7))
            var la = {"name": nm2, "percent": pc, "seconds": int(_secs(m.group(3), m.group(4))) if m.group(3) else 30}
            if m.group(5):
                la["background"] = true
            p.add("limit_process", la, "hold " + nm2 + " to " + str(pc) + "% cpu (asks first)")
            return
        if re.match(r"(?:what(?:'s| is)\s+(?:eating|using|taking(?: up)?|filling)\s+(?:my\s+|the\s+)?(?:disk|storage|space)|why is (?:my |the )?disk (?:full|so full|almost full))\??$", low):
            p.add("disk_candidates", {}, "what could be deleted to free disk space")
            return
        m = re.match(r"(?:list|show|find)\s+(?:the\s+)?(?:\d+\s+)?(?:large|big|biggest|largest)\s+files(?:\s+(?:in|under|of)\s+(\S+))?$", low)
        if m:
            p.add("largest_files", {"path": m.group(1) or ""}, "the biggest files")
            return
        m = re.match(r"(?:show|print|list|display)(?: me)?\s+(?:the\s+)?(?:last|latest|recent)?\s*(\d+)?\s*(?:git\s+)?(?:commits|history|log)$|git log$", low)
        if m:
            p.add("git_log", {"count": int(m.group(1)) if m.group(1) else 15}, "recent commits")
            return
        m = re.match(r"(?:create|make|start|switch to|checkout|check out)\s+(?:a\s+|the\s+)?(?:new\s+)?branch\s+(?:called\s+|named\s+)?([\w./-]+)$", low)
        if m:
            p.add("git_branch", {"name": m.group(1), "create": not (string_startswith(low, "switch") or string_startswith(low, "checkout") or string_startswith(low, "check out"))}, "branch " + m.group(1))
            return
        m = re.match(r"(?:create|make|write)\s+(?:a\s+|an\s+)?(?:new\s+)?(?:text\s+)?file\s+(?:called\s+|named\s+)?(\S+?)(?:\s+(?:with|containing)\s+(?:the\s+(?:text|content|contents)\s+)?['\"`]?(.*?)['\"`]?)?$", c, re.I)
        if m:
            p.add("write_file", {"path": m.group(1), "content": (m.group(2) + "\n") if m.group(2) else ""}, "create " + m.group(1))
            return
        m = re.match(r"append\s+(?:a\s+line\s+)?['\"`](.+?)['\"`]\s+to\s+(\S+)$|append\s+(?:a\s+line\s+)?(?:to\s+)?(\S+)\s*:\s*(.+)$|add\s+(?:a\s+line\s+)?['\"`](.+?)['\"`]\s+to\s+(?:the end of\s+)?(\S+)$", c, re.I)
        if m:
            var path4 = m.group(2) or m.group(3) or m.group(6)
            var text4 = m.group(1) or m.group(4) or m.group(5)
            p.add("append_file", {"path": _clean(path4), "text": text4}, "append a line to " + path4)
            return
        m = re.match(r"(?:delete|remove)\s+lines?\s+(\d+)(?:\s*(?:-|to|through)\s*(\d+))?\s+(?:of|from|in)\s+(\S+)$", low)
        if m and self._file(m.group(3)) != "":
            p.add("delete_lines", {"path": self._file(m.group(3)), "start": int(m.group(1)), "end": int(m.group(2) or m.group(1))}, "delete lines " + m.group(1) + (("-" + m.group(2)) if m.group(2) else "") + " of " + m.group(3))
            return
        # round 92: phrasings real use turned up (they used to fall through to "ask the index")
        if re.match(r"(?:(?:show|display|print)(?: me)?\s+(?:the\s+)?|what(?:'s| is)\s+the\s+)?(?:git\s+)?(?:diff|uncommitted changes|changes so far|pending changes)\??$", low):
            p.add("git_diff", {}, "the uncommitted changes")
            return
        if re.match(r"(?:show|display|print)(?: me)?\s+(?:the\s+)?git\s+(?:status|state)$|what(?:'s| is)\s+the\s+git\s+status\??$|git state$", low):
            p.add("git_status", {}, "git status")
            return
        if re.match(r"what(?:'s| has| have)?\s+changed\??$|what did (?:you|nyx) (?:change|do)\??$", low):
            p.add("git_status", {}, "which files differ from the last commit")
            p.add("what_changed", {"minutes": 60}, "what happened on the machine in the last hour")
            return
        if re.match(r"(?:show|give me|print)(?: me)?\s+(?:the\s+)?(?:project\s+)?(?:overview|summary|structure)(?:\s+of\s+the\s+project)?$|(?:describe|summari[sz]e|overview of)\s+(?:the\s+|this\s+|my\s+)?(?:project|workspace|codebase|repo(?:sitory)?)$|how many (?:lines|files)(?: of code)?(?: are there| do we have| in the project)?\??$|what are the biggest files\??$|how big is (?:the|this) (?:project|codebase)\??$", low):
            p.add("project_info", {}, "the project's files and line counts")
            return
        m = re.match(r"(?:who|what|which\s+(?:functions?|files?|code))\s+(?:uses?|references?|mentions?|depends on)\s+(.+?)\??$|where\s+do\s+we\s+use\s+(.+?)\??$|find\s+(?:the\s+)?usages?\s+of\s+(.+)$", c, re.I)
        if m:
            var nm = _clean(m.group(1) or m.group(2) or m.group(3))
            p.add("find_references", {"name": nm}, "every use of " + nm)
            return
        m = re.match(r"(?:show|print|display|read)(?: me)?\s+lines?\s+(\d+)\s*(?:-|to|through)\s*(\d+)\s+(?:of|in|from)\s+(\S+)$", c, re.I)
        if m and self._file(m.group(3)) != "":
            p.add("read_file", {"path": self._file(m.group(3)), "start": int(m.group(1)), "end": int(m.group(2))}, "show lines " + m.group(1) + "-" + m.group(2) + " of " + m.group(3))
            return
        m = re.match(r"(?:is there|are there|find|look for|any)\s+(?:a\s+|any\s+)?(?:bugs?|problems?|issues?|errors?|mistakes?)\s*(?:in|with|of)?\s*(.*?)\??$|what(?:'s| is)\s+wrong\s+(?:with|in)\s+(.+?)\??$|why does\s+(\S+)\s+(?:fail|crash|not work|break)\??$", c, re.I)
        if m:
            var tg = _clean(m.group(1) or m.group(2) or m.group(3) or "")
            var f13 = self._file(tg) if tg != "" else ""
            p.add("check", {"path": f13}, "does " + (f13 if f13 != "" else "the project") + " parse?")
            p.add("review", {"path": f13}, "what the rules find in " + (f13 if f13 != "" else "the project"))
            return
        m = re.match(r"(?:list|show|count|how many)\s+(?:the\s+|all\s+)?(?:(?:public|top-level)\s+)?(?:functions|methods|classes|definitions)\s*(?:in|of|are in|does)?\s+(\S+?)\??$", c, re.I)
        if m and self._file(m.group(1)) != "":
            p.add("symbols", {"path": self._file(m.group(1))}, "the functions and classes of " + m.group(1))
            return
        if re.match(r"(?:which|what|list|show|find)\s+(?:the\s+)?(?:functions?|methods?|classes|code|definitions)?\s*(?:are\s+|is\s+)?(?:never called|never used|unused|not used|not called|dead|uncalled)\??$|(?:find|show|list)\s+(?:the\s+)?(?:dead|unused) (?:code|functions?)\??$|unused (?:functions|code)$", low):
            p.add("unused", {}, "functions nothing refers to")
            return
        m = re.match(r"(?:what does|what do)\s+(.+?)\s+(?:return|returns|take|takes)\??$|how (?:do i|to|can i) use\s+(.+?)\??$", c, re.I)
        if m:
            var sy = self.symbol(m.group(1) or m.group(2), p)
            p.add("explain", {"symbol": sy}, "explain " + sy)
            self.subject = sy
            return
        # review / lint
        m = re.match(r"(?:review|lint|audit|inspect|analy[sz]e)\s*(.*)$", c, re.I)
        if m:
            var f4 = self._file(m.group(1)) if string_strip(m.group(1)) != "" else self.s.current_file
            p.add("review", {"path": f4}, "review " + (f4 if f4 != "" else "the project"))
            return
        # the machine's resources first: "what is using the cpu", "check the machine"
        var lowc = string_lower(c)
        if re.match(r"(?:what(?:'s| is)\s+(?:using|eating|hogging)\s+(?:the\s+)?(?:cpu|memory|ram|resources)|(?:why is (?:the|my) (?:machine|computer|system|laptop) slow)|(?:diagnose|check)\s+(?:the\s+)?(?:machine|system|computer))\??$", lowc):
            p.add("system_overview", {}, "what the machine is doing and what to do about it")
            return
        m = re.match(r"(?:show\s+|tell me about\s+)?(?:info (?:on|about)|details of|describe)\s+process\s+(\d+)$", lowc)
        if m:
            p.add("process_info", {"pid": int(m.group(1))}, "everything about process " + m.group(1))
            return
        # round 92: "limit process 123 to 30% for 2 minutes [in the background]", "limit the biggest cpu hog to 25%"
        m = re.match(r"(?:limit|throttle|cap|restrict)\s+(?:process\s+|pid\s+)?(\d+|the\s+(?:biggest|busiest|top)\s+(?:cpu\s+|memory\s+)?(?:hog|process))\s+(?:to|at)\s+(\d+)\s*%(?:\s+cpu)?(?:\s+for\s+(\d+)\s*(s|sec|secs|seconds?|m|min|mins|minutes?|h|hours?)?)?(\s+(?:in the background|in background|detached|in a helper))?$", lowc)
        if m:
            var secs = _secs(m.group(3), m.group(4)) if m.group(3) else 30.0
            var args = {"percent": int(m.group(2)), "seconds": int(secs)}
            if re.fullmatch(r"\d+", m.group(1)):
                args["pid"] = int(m.group(1))
            else:
                args["by"] = "memory" if "memory" in m.group(1) else "cpu"
            if m.group(5):
                args["background"] = true
            p.add("limit_process", args, "hold " + (m.group(1) if re.fullmatch(r"\d+", m.group(1)) else "the " + args["by"] + " hog") + " to " + m.group(2) + "% cpu" + (" in the background" if m.group(5) else ""))
            return
        # the autopilot
        m = re.match(r"(?:start|run|launch|enable|turn on)\s+(?:the\s+)?auto-?pilot(?:\s+(live|for real|in dry[- ]run(?: mode)?|dry[- ]run)|\s+(?:for\s+(\d+)\s*(s|sec|seconds?|m|min|minutes?|h|hours?)))?(?:\s+(live|for real))?$", lowc)
        if m:
            var live = (m.group(1) != none and (m.group(1) == "live" or m.group(1) == "for real")) or m.group(4) != none
            var aa = {"dry_run": not live}
            if m.group(2):
                aa["seconds"] = int(_secs(m.group(2), m.group(3)))
            p.add("autopilot_start", aa, "start the autopilot (" + ("live" if live else "dry run") + ")")
            return
        if re.match(r"(?:stop|end|disable|turn off|kill)\s+(?:the\s+)?auto-?pilot$", lowc):
            p.add("autopilot_stop", {}, "stop the autopilot and undo what it changed")
            return
        if re.match(r"(?:(?:show|what is|what's)\s+)?(?:the\s+)?auto-?pilot(?:'s)?\s+(?:status|state)$|what did the auto-?pilot do\??$|is the auto-?pilot running\??$|auto-?pilot status$", lowc):
            p.add("autopilot_status", {}, "the autopilot's status and latest decisions")
            return
        if re.match(r"(?:show|print|what is)\s+(?:the\s+)?auto-?pilot(?:'s)?\s+(?:policy|rules|settings|limits)$", lowc):
            p.add("autopilot_policy", {}, "the autopilot's policy")
            return
        # background jobs
        if re.match(r"(?:list|show)\s+(?:the\s+)?(?:background\s+)?(?:jobs|helpers)$|(?:what(?:'s| is))\s+running in the background\??$|^jobs$", lowc):
            p.add("jobs", {"all": "all" in lowc}, "the background jobs")
            return
        m = re.match(r"(?:stop|end|cancel|kill)\s+(?:the\s+)?(?:background\s+)?job\s+(\S+)$|(?:stop|end|cancel)\s+(?:all\s+)?(?:the\s+)?(?:background\s+)?jobs$", lowc)
        if m:
            p.add("stop_job", {"id": m.group(1) if m.group(1) else "all"}, "stop " + (("job " + m.group(1)) if m.group(1) else "every background job"))
            return
        # watching: "alert me when memory is above 80%"
        m = re.match(r"(?:alert|warn|notify|tell|let) me(?: when| if|)\s+(?:the\s+)?(cpu|memory|ram|swap|load|disk(?:\s+usage)?(?:\s+of\s+\S+)?|psi\.\w+)\s*(?:usage\s+|use\s+)?(?:is|goes|gets|rises|climbs|reaches)?\s*(above|over|more than|exceeds?|greater than|below|under|less than)\s+(\d+(?:\.\d+)?)\s*%?(?:\s+for\s+(\d+)\s*(s|sec|seconds?|m|min|minutes?|h|hours?)?)?(\s+in the background)?$", lowc)
        if m:
            var met = m.group(1)
            var pth = "."
            if string_startswith(met, "disk"):
                var mm = re.search(r"of\s+(\S+)$", met)
                if mm:
                    pth = mm.group(1)
                met = "disk"
            if met == "ram":
                met = "memory"
            var wa = {"metric": met, "threshold": float(m.group(3)), "below": m.group(2) in ["below", "under", "less than"], "path": pth,
                      "seconds": int(_secs(m.group(4), m.group(5))) if m.group(4) else 60}
            if m.group(6):
                wa["background"] = true
            p.add("watch_alert", wa, "alert when " + met + " is " + ("below " if wa["below"] else "above ") + m.group(3))
            return
        m = re.match(r"what(?:'s| has| have)?\s+(?:changed|happened|did you do|was done)(?:\s+(?:on the machine|here))?\s*(?:in|during|over|within)?\s*(?:the\s+)?(?:last|past)\s+(\d+|an?|one)?\s*(minutes?|mins?|hours?|days?)\??$", lowc)
        if m:
            var n = 1 if m.group(1) in [none, "a", "an", "one"] else int(m.group(1))
            p.add("what_changed", {"minutes": int(_secs(n, m.group(2)) / 60.0)}, "what changed in the last " + str(n) + " " + m.group(2))
            return
        # disk space
        if re.match(r"(?:(?:how (?:can|do) i |please |can you |let's |)(?:free|clear|make|reclaim|get)\s+(?:up\s+)?(?:some\s+)?(?:more\s+)?(?:disk\s+)?(?:space|room)(?:\s+on\s+(?:the\s+)?disk)?|what can i delete\??|find (?:the\s+)?(?:big|large|biggest|largest)\s+(?:caches|files|folders)|(?:the\s+)?disk (?:is )?(?:full|almost full)|(?:show|list)\s+(?:the\s+)?(?:reclaimable|deletable)\s+(?:files|space))\??$", lowc):
            p.add("disk_candidates", {}, "what could be deleted to free disk space (nothing is deleted)")
            return
        m = re.match(r"(?:delete|remove|clear|clean(?: up)?|purge|empty)\s+(?:all\s+)?(?:the\s+)?(regenerable|safe|caches?|cache files|the trash|__pycache__(?: folders| directories)?|pycache|build(?: folders| dirs| directories| outputs?)?|logs?(?: files)?|temp(?:orary)?(?: files)?|tmp(?: files)?|trash|nyx index)(?:\s+(?:files\s+)?(?:to free(?: up)? (?:some )?(?:disk )?space))?$", lowc) or re.match(r"free (?:up )?(?:some )?(?:disk )?space by (?:deleting|removing|clearing)\s+(?:the\s+)?(.+)$", lowc)
        if m:
            var word = m.group(1)
            var kmap = {"regenerable": "", "safe": "", "cache": "cache", "caches": "cache", "cache files": "cache", "pycache": "pycache", "build": "build", "log": "log", "logs": "log", "log files": "log", "temp": "temp,tmp", "temporary": "temp,tmp", "temp files": "temp,tmp", "temporary files": "temp,tmp", "tmp": "tmp", "tmp files": "tmp", "trash": "trash", "nyx index": "nyx-index", "the trash": "trash"}
            var kinds = kmap.get(word, "")
            if kinds == "" and word not in ["regenerable", "safe"]:
                if string_startswith(word, "__pycache__"):
                    kinds = "pycache"
                elif string_startswith(word, "build"):
                    kinds = "build"
                else:
                    kinds = ",".join([k for k in ["cache", "pycache", "build", "log", "tmp", "temp", "trash"] if k in re.sub(r"[^a-z_ ,]", "", word) or (k + "s") in word])
            p.add("free_disk", {"kinds": kinds}, "delete " + (word) + " (asks for a typed confirmation)")
            return
        if re.match(r"(?:save|reduce|cut|lower)\s+(?:the\s+)?(?:power|energy|battery)(?:\s+(?:use|usage|consumption|drain))?$|what(?:'s| is)\s+(?:draining|using)\s+(?:my\s+|the\s+)?(?:battery|power)\??$|why is (?:my )?battery\s+(?:draining|dying)(?:\s+so\s+fast)?\??$|what drains\s+(?:my\s+)?battery\??$", lowc):
            p.add("save_power", {}, "where the power goes, and what to do about it")
            return
        m = re.match(r"(?:kill|stop|terminate|end)\s+(?:the\s+)?(?:(?:biggest|largest|top|worst)\s+(memory|ram|cpu)\s+(?:hog|user|consumer|process)|process\s+(?:using|with)\s+the most\s+(memory|ram|cpu))$", lowc)
        if m:
            var by = m.group(1) if m.group(1) else m.group(2)
            p.add("kill_hog", {"by": "cpu" if by == "cpu" else "memory"}, "terminate the biggest " + by + " hog (asks first)")
            return
        m = re.match(r"(?:which|what)\s+process\s+(?:is\s+)?(?:using|listening on|has|owns|holds)\s+(?:tcp |udp )?port\s+(\d+)\??$|who\s+(?:is\s+)?(?:using|listening on|has|owns)\s+port\s+(\d+)\??$", lowc)
        if m:
            p.add("listening_ports", {"port": int(m.group(1) or m.group(2)), "verbose": true}, "who listens on port " + (m.group(1) or m.group(2)))
            return
        m = re.match(r"(?:(?:show|list|what are)\s+(?:the\s+)?)?(?:listening|open)\s+(?:tcp\s+|udp\s+)?ports(?:\s+(?:with|and|plus)\s+(?:their\s+)?(?:processes|programs|owners))?\??$", lowc)
        if m:
            p.add("listening_ports", {}, "the listening ports with their processes")
            return
        m = re.match(r"(?:(restart|start|stop|status of|list)\s+(?:the\s+)?services?(?:\s+(\S+))?|(restart|start|stop)\s+service\s+(\S+)|service\s+(\S+)\s+(restart|start|stop|status)|(?:what )?services (?:are )?(?:running|up)|list (?:the\s+)?services)$", lowc)
        if m:
            var act = "list"
            var nm = ""
            if m.group(1):
                act = {"restart": "restart", "start": "start", "stop": "stop", "status of": "status", "list": "list"}[m.group(1)]
                nm = m.group(2) or ""
            elif m.group(3):
                act = m.group(3)
                nm = m.group(4)
            elif m.group(5):
                act = m.group(6)
                nm = m.group(5)
            p.add("service", {"action": act, "name": nm}, act + " service " + nm)
            return
        m = re.match(r"(?:show|tail|get|read|see)\s+(?:the\s+)?(?:last\s+\d+\s+)?logs?\s+(?:of|for)\s+(?:the\s+)?service\s+(\S+)$", lowc) or re.match(r"(?:logs?\s+of|service\s+logs?\s+(?:of|for)?)\s*(?:service\s+)?(\S+)$", lowc)
        if m:
            p.add("service", {"action": "logs", "name": m.group(1)}, "logs of service " + m.group(1))
            return
        m = re.match(r"(?:limit|cap)\s+(?:the\s+)?memory\s+of\s+(?:process\s+)?(\d+)\s+(?:to|at)\s+(\d+)\s*(?:mb|m)$", lowc)
        if m:
            p.add("cap_memory", {"pid": int(m.group(1)), "megabytes": int(m.group(2))}, "cap process " + m.group(1) + " at " + m.group(2) + " MB")
            return
        m = re.match(r"(?:renice|set (?:the )?priority of)\s+(?:process\s+)?(\d+)\s+(?:to\s+)?(-?\d+)$", lowc)
        if m:
            p.add("set_priority", {"pid": int(m.group(1)), "nice": int(m.group(2))}, "renice " + m.group(1))
            return
        if re.match(r"(?:show\s+)?(?:the\s+)?(?:open\s+)?(?:network\s+)?(?:connections|sockets|listening ports|open ports)$", lowc):
            p.add("net_connections", {"listening": "listening" in lowc or "ports" in lowc}, "the open sockets")
            return
        m = re.match(r"watch\s+(?:the\s+)?(?:machine|system|resources)(?:\s+for\s+(\d+)\s*(?:s|sec|seconds)?)?$", lowc)
        if m:
            p.add("resource_watch", {"seconds": int(m.group(1)) if m.group(1) else 10}, "watch the machine")
            return
        m = re.match(r"check\s+(?:the\s+)?(?:syntax\s+(?:of\s+)?)?(.*)$", c, re.I)
        if m:
            var f5 = self._file(m.group(1))
            p.add("check", {"path": f5}, "syntax check " + (f5 if f5 != "" else "the project"))
            return
        # callers / callees
        m = re.match(r"(?:who|what|which functions?)\s+calls?\s+(.+)$", c, re.I) or re.match(r"(?:callers|call hierarchy|call graph)\s+(?:of|for)\s+(.+)$", c, re.I) or re.match(r"what does\s+(.+?)\s+call$", c, re.I)
        if m:
            var sym6 = self.symbol(m.group(1), p)
            p.add("calls", {"name": sym6}, "the call hierarchy of " + sym6)
            self.subject = sym6
            return
        # where is X defined / used
        m = re.match(r"where\s+(?:is|are)\s+(.+?)\s+(?:defined|declared)$", c, re.I) or re.match(r"(?:find|go to|show)\s+(?:the\s+)?definition\s+of\s+(.+)$", c, re.I)
        if m:
            var sym7 = self.symbol(m.group(1), p)
            p.add("find_definition", {"name": sym7}, "where " + sym7 + " is defined")
            self.subject = sym7
            return
        m = re.match(r"where\s+(?:is|are)\s+(.+?)\s+used$", c, re.I) or re.match(r"(?:find|show|list)\s+(?:all\s+)?(?:the\s+)?(?:references|uses|usages)\s+(?:to|of)\s+(.+)$", c, re.I)
        if m:
            var sym8 = _clean(m.group(1))
            p.add("find_references", {"name": sym8}, "every use of " + sym8)
            return
        # explain
        m = re.match(r"(?:explain|describe|summari[sz]e|what is|tell me about)\s+(.+)$", c, re.I) or re.match(r"what does\s+(.+?)\s+do$", c, re.I)
        if m:
            var f9 = self._file(m.group(1))
            if f9 != "":
                p.add("symbols", {"path": f9}, "the outline of " + f9)
                p.add("review", {"path": f9}, "what the rules find in " + f9)
            else:
                var sym9 = self.symbol(m.group(1), p)
                p.add("explain", {"symbol": sym9}, "explain " + sym9)
                self.subject = sym9
            return
        # run
        m = re.match(r"run\s+(.+?)(?:\s+on the vm|\s+with the vm)?(?:\s+with\s+(?:args?|arguments?)\s+(.+))?$", c, re.I)
        if m:
            var f10 = self._file(m.group(1))
            if f10 == "" and string_lower(_clean(m.group(1))) in ["it", "this", "the program", "the app"]:
                f10 = self.s.current_file
            if f10 != "":
                p.add("run_file", {"path": f10, "args": m.group(2) if m.group(2) != none else "", "vm": string_find(low, "vm") >= 0}, "run " + f10)
                return
        # format
        m = re.match(r"(?:format|reformat|tidy|clean up)\s*(.*)$", c, re.I)
        if m:
            var f11 = self._file(m.group(1)) if string_strip(m.group(1)) != "" else self.s.current_file
            if f11 != "":
                p.add("format_file", {"path": f11}, "format " + f11)
                return
        # replace
        m = re.match(r"replace\s+(?:all\s+)?['\"`]?(.+?)['\"`]?\s+(?:with|by)\s+['\"`]?(.+?)['\"`]?(?:\s+in\s+(.+))?$", c, re.I)
        if m:
            var where = m.group(3)
            var args = {"old": m.group(1), "new": m.group(2), "word": re.fullmatch(r"\w+", m.group(1)) != none}
            if where != none:
                var f12 = self._file(where)
                if f12 != "":
                    args["path"] = f12
                elif re.match(r"(?:all\s+)?\*?\.?\w+\s+files$", string_strip(where)):
                    args["include"] = "*." + re.sub(r"^(?:all\s+)?\*?\.?(\w+)\s+files$", r"\1", string_strip(where))
            p.add("replace_in_files", args, "replace " + m.group(1) + " with " + m.group(2))
            return
        # create a class
        m = re.match(r"(?:create|add|make|write|generate)\s+(?:a\s+)?(?:new\s+)?class\s+(\w+)(?:\s*(?:\(|extending\s+|inheriting(?: from)?\s+|deriving from\s+)(\w+)\)?)?(?:\s+with\s+(?:fields?|attributes?)\s+(.+?))?(?:\s+(?:and\s+)?(?:with\s+)?methods?\s+(.+?))?(?:\s+in\s+(\S+))?$", c, re.I)
        if m:
            p.add("create_class", {"name": m.group(1), "base": m.group(2) or "", "fields": re.sub(r"\s+and\s+", ",", m.group(3) or ""),
                                    "methods": re.sub(r"\s+and\s+", ",", m.group(4) or ""), "path": m.group(5) or ""}, "write class " + m.group(1))
            self.subject = m.group(1)
            return
        # create a function
        m = re.match(r"(?:create|add|write|make|define)\s+(?:a\s+)?(?:new\s+)?function\s+(\w+)(?:\s*\(([^)]*)\))?(?:\s+(?:that|which)\s+returns?\s+(.+?))?(?:\s+in\s+(\S+))?$", c, re.I)
        if m:
            var body = ""
            if m.group(3) != none:
                body = "return " + _expr_of(m.group(3))
            p.add("create_function", {"name": m.group(1), "params": m.group(2) or "", "body": body, "path": m.group(4) or "",
                                       "doc": ("Return " + m.group(3) + ".") if m.group(3) != none else ""}, "write function " + m.group(1))
            self.subject = m.group(1)
            return
        # todos
        if re.match(r"(?:list|show|find)\s+(?:all\s+)?(?:the\s+)?(?:todos?|fixmes?|tags)", low):
            p.add("todos", {}, "the TODO/FIXME tags")
            return
        # git
        m = re.match(r"commit(?:\s+(?:the\s+)?(?:changes|everything|it))?(?:\s+(?:with\s+)?(?:message|msg)?\s*['\"](.+)['\"])?$", c, re.I)
        if m:
            var msg = m.group(1) if m.group(1) != none else "nyx: " + self.s.directive
            p.add("git_commit", {"message": msg}, "commit: " + msg)
            return
        if re.match(r"(?:show\s+)?(?:the\s+)?(?:git\s+)?(?:diff|changes)$", low):
            p.add("git_diff", {}, "the uncommitted changes")
            return
        if re.match(r"(?:git\s+)?status$", low):
            p.add("git_status", {}, "git status")
            return
        if re.match(r"(?:show\s+)?(?:the\s+)?(?:git\s+)?(?:log|history|recent commits)$", low):
            p.add("git_log", {}, "recent commits")
            return
        # the machine
        if re.match(r"(?:show\s+|what(?:'s| is)\s+)?(?:the\s+)?(?:system|machine|computer|hardware)(?:\s+(?:info|information|status|usage|resources))?$", low) or re.match(r"(?:how much\s+)?(?:memory|ram|disk|cpu|battery|gpu)s?(?:\s+(?:usage|left|free|status|info))?$", low):
            p.add("system_info", {}, "the machine's resources")
            return
        m = re.match(r"(?:list|show|top)\s+(?:the\s+)?(?:\d+\s+)?(?:busiest\s+|running\s+)?process(?:es)?(?:\s+(?:by|using the most)\s+(cpu|memory|ram))?", low)
        if m:
            var lim = re.search(r"\d+", low)
            p.add("processes", {"sort": "memory" if m.group(1) == "memory" or m.group(1) == "ram" else "cpu",
                                "limit": int(lim.group(0)) if lim else 15}, "the busiest processes")
            return
        m = re.match(r"(?:kill|stop|terminate|end)\s+(?:the\s+)?process\s+(\d+)$", low)
        if m:
            p.add("kill_process", {"pid": int(m.group(1)), "signal": "kill" if string_startswith(low, "kill") else "term"}, "stop process " + m.group(1))
            return
        # project overview, files, todo
        if re.match(r"(?:describe|summari[sz]e|show|give me an overview of)\s+(?:the\s+)?(?:project|workspace|codebase)$", low) or low == "overview":
            p.add("project_info", {}, "the project's files and line counts")
            return
        m = re.match(r"(?:list|show)\s+(?:all\s+)?(?:the\s+)?(?:files|(\*?\.\w+|\w+) files)(?:\s+in\s+(\S+))?$", c, re.I)
        if m:
            var pat = "*"
            if m.group(1) != none:
                pat = m.group(1) if string_startswith(m.group(1), "*") else "*." + string_strip(string_replace(m.group(1), ".", ""))
            p.add("list_files", {"pattern": pat, "path": m.group(2) or ""}, "list " + pat)
            return
        m = re.match(r"(?:show|open|read|cat|print)\s+(?:the\s+)?(?:file\s+)?(\S+)(?:\s+(?:lines?\s+)?(\d+)\s*(?:-|to)\s*(\d+))?$", c, re.I)
        if m and self._file(m.group(1)) != "":
            p.add("read_file", {"path": self._file(m.group(1)), "start": int(m.group(2) or 1), "end": int(m.group(3) or 0)}, "show " + m.group(1))
            return
        m = re.match(r"(?:delete|remove)\s+(?:the\s+)?file\s+(\S+)$", c, re.I)
        if m:
            p.add("delete_file", {"path": _clean(m.group(1))}, "delete " + m.group(1))
            return
        m = re.match(r"(?:find|search(?:\s+for)?|grep)\s+['\"`]?(.+?)['\"`]?(?:\s+in\s+(\S+))?$", c, re.I)
        if m:
            p.add("search", {"text": m.group(1), "path": m.group(2) or ""}, "search " + m.group(1))
            return
        m = re.match(r"(?:\$|shell|sh|exec(?:ute)?)\s+(.+)$", c, re.I)
        if m:
            p.add("shell", {"command": m.group(1)}, "run " + m.group(1))
            return
        # anything else is a question to the project's index
        p.add("ask", {"question": c}, "ask the index")


def _secs(n, unit):
    var u = string_lower(unit) if unit != none else "s"
    var v = float(n)
    if string_startswith(u, "h"):
        return v * 3600.0
    if string_startswith(u, "m"):
        return v * 60.0
    if string_startswith(u, "d"):
        return v * 86400.0
    return v


def _expr_of(phrase):
    """A tiny phrase-to-expression translator for "returns ..." clauses."""
    var t = string_strip(phrase)
    var rules = [
        [r"^the sum of (\w+) and (\w+)$", r"\1 + \2"],
        [r"^the difference (?:of|between) (\w+) and (\w+)$", r"\1 - \2"],
        [r"^the product of (\w+) and (\w+)$", r"\1 * \2"],
        [r"^(\w+) times (\w+)$", r"\1 * \2"],
        [r"^(\w+) plus (\w+)$", r"\1 + \2"],
        [r"^(\w+) minus (\w+)$", r"\1 - \2"],
        [r"^(\w+) divided by (\w+)$", r"\1 / \2"],
        [r"^the square of (\w+)$", r"\1 * \1"],
        [r"^the (?:max|maximum) of (\w+) and (\w+)$", r"max(\1, \2)"],
        [r"^the (?:min|minimum) of (\w+) and (\w+)$", r"min(\1, \2)"],
        [r"^the length of (\w+)$", r"len(\1)"],
        [r"^(\w+) reversed$", r"\1[::-1]"],
        [r"^the sum of (\w+)$", r"sum(\1)"],
        [r"^the average of (\w+)$", r"sum(\1) / len(\1)"],
        [r"^whether (\w+) is even$", r"\1 % 2 == 0"],
        [r"^(\w+) in upper ?case$", r"\1.upper()"],
    ]
    for r in rules:
        if re.match(r[0], t, re.I):
            return re.sub(r[0], r[1], t, flags=re.I)
    return t
