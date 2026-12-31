# nython: module
# lib/nyx - Nython's agent for directives (round 91).
#
#     nython -m nyx "rename parse_cfg to parse_config then run the tests"
#     nython -m nyx                       # an interactive session (nyx> ...)
#     nython -m nyx --undo                # revert the last change set
#
# Like Claude Code, it is told what to do in words and does it on the
# project: it plans, shows each change as a diff, asks before anything it may
# not do on its own, verifies, and can undo. Two planners share one set of
# tools (nyx.tools) and one gate (nyx.session):
#   - offline (the default): nyx.planner turns the directive into tool calls
#     deterministically, from the program model the engine builds;
#   - claude (optional): with ANTHROPIC_API_KEY (or ANTHROPIC_AUTH_TOKEN) set
#     and `--backend claude`, nyx.llm lets Claude choose the tool calls over
#     the Messages API - the same tools, the same gate, the same journal.

from nyx.session import Session, unified_diff
from nyx.tools import build_registry, agent_of, code_files
from nyx.planner import Planner, Plan

__all__ = ["Agent", "Session", "Planner", "build_registry"]


class Agent:
    def __init__(self, root="", mode="ask", backend="offline", out=none, ask=none, model=none):
        self.session = Session(root, mode, out, ask)
        self.registry = build_registry()
        self.backend = backend
        self.model = model
        self.results = []           # [step why, ok, text] of the last run
        self.last_plan = none

    def say(self, t):
        self.session.say(t)

    def plan(self, directive):
        var pl = Planner(self.session)
        var p = pl.plan(directive)
        self.session.topic = pl.subject
        self.last_plan = p
        return p

    def run(self, directive):
        """Carries out a directive; the change set is journaled. True when
        every step succeeded."""
        var s = self.session
        s.directive = directive
        self.results = []
        if self.backend == "claude":
            import nyx.llm as llm
            var ok = llm.ClaudeLoop(self, self.model).run(directive)
            s.commit()
            return ok
        var p = self.plan(directive)
        self.say("Plan (" + str(len(p.steps)) + " step" + ("" if len(p.steps) == 1 else "s") + "):")
        var i = 1
        for st in p.steps:
            self.say("  " + str(i) + ". " + st.why + "   [" + st.tool + "]")
            i = i + 1
        for n in p.notes:
            self.say("  resolved " + n)
        var all_ok = true
        i = 1
        for st in p.steps:
            self.say("")
            self.say("> " + str(i) + ". " + st.why)
            var r = self.step(st)
            self.results.append([st.why, r[0], r[1]])
            for ln in string_split(r[1], "\n")[0:400]:
                self.say("  " + ln)
            if not r[0]:
                all_ok = false
                self.say("  step failed: the remaining steps are skipped")
                break
            i = i + 1
        var id = s.commit()
        if id != none:
            self.say("")
            self.say("Change set #" + str(id) + " recorded (nyx --undo reverts it).")
        return all_ok

    def step(self, st):
        var s = self.session
        if st.tool == "undo":
            return [s.undo(), "undo"]
        if st.tool == "fix_all":
            var out = []
            var ok = true
            for f in code_files(s, st.args.get("path", "")):
                if len(ny_check_syntax(string_split(read_file(f), "\n"), f)) > 0:
                    var r = self.registry.call(s, "fix_file", {"path": f})
                    out.append(r[1])
                    ok = ok and r[0]
            return [ok, "\n".join(out) if len(out) > 0 else "every file parses"]
        return self.registry.call(s, st.tool, st.args)
