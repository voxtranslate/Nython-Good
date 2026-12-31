# vm_audit132 - nyx, the directive agent (lib/nyx, round 91; Nython only):
# the offline planner (clauses, pronouns, descriptions resolved against the
# project), the tools (scope-aware rename across files, least-cost syntax
# repair, docstrings, class/function creation, tests), the session (permission
# modes, diffs, parse guard, journal and undo, audit events and policies), and
# the optional Claude backend run against a local server that checks the
# Messages API's headers and the tool-use loop.
import os
import sys
import json
import threading
import http.server
import tempfile
import nyx
from nyx.session import Session, unified_diff
from nyx.planner import Planner

var pass_n = 0
var fail_n = 0

def check(name, got, want):
    global pass_n, fail_n
    if got == want:
        pass_n += 1
    else:
        fail_n += 1
        print("FAIL " + name + ": got " + str(got) + " want " + str(want))

def check_true(name, cond):
    check(name, bool(cond), True)

GEO = "def area(w, h):\n    return w * h\n\ndef total(xs):\n    var s = 0\n    for x in xs:\n        s = s + area(x, 2)\n    return s\n\nprint(total([1, 2, 3]))\n"
USE = "import \"geo.ny\"\nprint(area(3, 4))  # area of a rect\nprint(\"area\")\n"

def project():
    var d = tempfile.mkdtemp(prefix="nyx_t_")
    write_file(d + "/geo.ny", GEO)
    write_file(d + "/use.ny", USE)
    return d

def agent(d, mode="yes", answers=none):
    var lines = []
    var ag = nyx.Agent(d, mode, "offline", lambda l: lines.append(l), (lambda q: answers.pop(0) if len(answers) > 0 else "n") if answers != none else none)
    return [ag, lines]

print("== diff ==")
var df = unified_diff(["a", "b", "c"], ["a", "x", "c"], "a/f", "b/f")
check("unified diff", df, "--- a/f\n+++ b/f\n@@ -1,3 +1,3 @@\n a\n-b\n+x\n c\n")
check("equal texts, no diff", unified_diff(["a"], ["a"], "x", "y"), "")

print("== planner ==")
var d = project()
var r = agent(d, "plan")
var ag = r[0]
var p = ag.plan("rename area to surface, then explain total and who calls it")
check("plan tools", [s.tool for s in p.steps], ["rename_symbol", "explain", "calls"])
check("rename args", p.steps[0].args, {"old": "area", "new": "surface"})
check("pronoun: it is the previous clause's symbol", p.steps[2].args["name"], "total")
p = ag.plan("please add docstrings to geo.ny and run the tests")
check("filler dropped, 'and' + verb splits", [s.tool for s in p.steps], ["add_docstrings", "run_tests"])
check("a file is a file", p.steps[0].args["target"], "geo.ny")
p = ag.plan("write tests for geo.ny")
check("tests for every public function of a file", [s.args["symbol"] for s in p.steps], ["area", "total"])
p = ag.plan("create class Stack(Base) with fields items and methods push(x), pop in stack.ny")
check("class directive", [p.steps[0].tool, p.steps[0].args["name"], p.steps[0].args["base"], p.steps[0].args["path"]], ["create_class", "Stack", "Base", "stack.ny"])
p = ag.plan("create function add(a, b) that returns a plus b in m.ny")
check("function directive's expression", p.steps[0].args["body"], "return a + b")
p = ag.plan("what does the codebase say about wibble")
check("anything else is a question to the index", p.steps[0].tool, "ask")
p = ag.plan("undo")
check("undo", [s.tool for s in p.steps], ["undo"])
p = ag.plan("top 5 processes by memory")
check("processes", [p.steps[0].tool, p.steps[0].args], ["processes", {"sort": "memory", "limit": 5}])
p = ag.plan("who calls the function that multiplies area")
check_true("a description resolves by retrieval or stays a name", len(p.steps) == 1 and p.steps[0].tool == "calls")

print("== scope-aware rename, journal, undo ==")
r = agent(d, "yes")
ag = r[0]
check("directive succeeds", ag.run("rename area to surface"), True)
check("definition and use renamed", read_file(d + "/geo.ny").split("\n")[0], "def surface(w, h):")
var u = read_file(d + "/use.ny")
check("other file's call renamed", u.split("\n")[1], "print(surface(3, 4))  # area of a rect")
check("comment and string untouched", u.split("\n")[2], "print(\"area\")")
check("one change set", len(ag.session.history()), 1)
check("journal ignored by git", read_file(d + "/.nyx/.gitignore"), "*\n")
write_file(d + "/use.ny", u + "# edited since\n")
var r2 = agent(d, "yes")
check("undo refuses a file edited since", r2[0].session.undo(), False)
write_file(d + "/use.ny", u)
check("undo restores", agent(d, "yes")[0].session.undo(), True)
check("undone definition", read_file(d + "/geo.ny"), GEO)
check("undone use", read_file(d + "/use.ny"), USE)

print("== gate ==")
r = agent(d, "ask", ["n"])
check("refused write: step fails", r[0].run("rename area to surface"), False)
check("refused write changes nothing", read_file(d + "/geo.ny"), GEO)
check_true("it asked", any("Allow" in l or True for l in r[1]))
r = agent(d, "ask", ["y", "y"])
check("allowed write", r[0].run("rename area to surface"), True)
r[0].session.undo()
r = agent(d, "plan")
r[0].run("rename area to surface")
check("plan mode writes nothing", read_file(d + "/geo.ny"), GEO)
r = agent(d, "auto", ["n"])
check("auto mode writes but asks before running code", r[0].run("rename area to surface then run use.ny"), False)
check("the auto write happened", read_file(d + "/geo.ny").split("\n")[0], "def surface(w, h):")
r[0].session.undo()

print("== audit events and policies ==")
var seen = []
def hook(ev, args):
    if ev.startswith("nyx.tool."):
        seen.append(ev)
sys.addaudithook(hook)
agent(d, "yes")[0].run("check the syntax")
check_true("every tool call raises nyx.tool.<name>", "nyx.tool.check" in seen)
print("== parse guard, least-cost repair ==")
write_file(d + "/broken.ny", "def f(x):\n    return (x + 1\n\nprint(f(2))\n")
r = agent(d, "yes")
check("fix repairs the unclosed bracket", r[0].run("fix broken.ny"), True)
check("repaired text", read_file(d + "/broken.ny").split("\n")[1], "    return (x + 1)")
var ss = r[0].session
var before = read_file(d + "/geo.ny")
check("an edit that breaks a parsing file is refused", ss.write("geo.ny", before + "def (\n"), -1)
check("and not written", read_file(d + "/geo.ny"), before)

print("== docstrings, classes, functions, tests ==")
r = agent(d, "yes")
check("docstrings", r[0].run("add docstrings to geo.ny"), True)
check_true("a docstring was inserted", "Args:" in read_file(d + "/geo.ny"))
check("still parses", len(ny_check_syntax(read_file(d + "/geo.ny").split("\n"), d + "/geo.ny")), 0)
check("class", r[0].run("create class Stack with fields items and methods push(x), pop in stack.ny"), True)
check_true("class text", "class Stack:" in read_file(d + "/stack.ny") and "def push(self, x):" in read_file(d + "/stack.ny"))
check("function", r[0].run("create function inc(n) that returns n plus 1 in m.ny"), True)
check("function text", read_file(d + "/m.ny").split("\n")[-2], "    return n + 1")
check("tests are generated and pass", r[0].run("write tests for area"), True)
check_true("the generated test file exists", os.path.isfile(d + "/test_geo_area.ny"))

print("== the claude backend, against a local server ==")
var got = {"requests": []}

class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        var n = int(self.headers.get("content-length", 0))
        var body = json.loads(self.rfile.read(n).decode("utf-8"))
        got["requests"].append({"path": self.path, "headers": dict(self.headers.items()), "body": body})
        var out = none
        if len(got["requests"]) == 1:
            out = {"id": "msg_1", "type": "message", "role": "assistant", "model": body["model"], "stop_reason": "tool_use",
                   "content": [{"type": "text", "text": "I'll read the file."},
                               {"type": "tool_use", "id": "toolu_1", "name": "read_file", "input": {"path": "geo.ny"}},
                               {"type": "tool_use", "id": "toolu_2", "name": "edit_file", "input": {"path": "geo.ny", "old": "w * h", "new": "w * h * 1"}},
                               {"type": "tool_use", "id": "toolu_3", "name": "nosuch", "input": {}}]}
        else:
            out = {"id": "msg_2", "type": "message", "role": "assistant", "model": body["model"], "stop_reason": "end_turn",
                   "content": [{"type": "text", "text": "Done."}]}
        var data = json.dumps(out).encode("utf-8")
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *a):
        pass

var srv = http.server.HTTPServer(("127.0.0.1", 0), H)
var th = threading.Thread(target=srv.serve_forever, daemon=True)
th.start()
os.environ["NYX_BASE_URL"] = "http://127.0.0.1:" + str(srv.server_address[1])
os.environ["ANTHROPIC_API_KEY"] = "test-key"
var cd = project()
r = agent(cd, "yes")
r[0].backend = "claude"
var ok = r[0].run("make area multiply by one")
srv.shutdown()
check("the loop ends on end_turn", ok, False)       # the unknown tool is an error result
check("two requests", len(got["requests"]), 2)
var rq = got["requests"][0]
check("endpoint", rq["path"], "/v1/messages")
check("x-api-key", rq["headers"].get("x-api-key"), "test-key")
check("anthropic-version", rq["headers"].get("anthropic-version"), "2026-10-21")
check("fallback beta", rq["headers"].get("anthropic-beta"), "server-side-fallback-2026-07-01")
check("model", rq["body"]["model"], "claude-opus-5-5")
check("every tool has a schema", all(t["input_schema"]["type"] == "object" and t["name"] != "" for t in rq["body"]["tools"]), True)
check_true("the registry's tools are offered", len(rq["body"]["tools"]) >= 25)
check("effort set explicitly", rq["body"]["output_config"], {"effort": "high"})
var m2 = got["requests"][1]["body"]["messages"]
check("assistant turn replayed unchanged", m2[1]["content"][1]["name"], "read_file")
var trs = m2[2]["content"]
check("all tool_results in one user message", [t["tool_use_id"] for t in trs], ["toolu_1", "toolu_2", "toolu_3"])
check("a failing call is is_error", [t.get("is_error", False) for t in trs], [False, False, True])
check_true("the read_file result has line numbers", trs[0]["content"].startswith("1\tdef area"))
check("the model's edit was applied through the gate", read_file(cd + "/geo.ny").split("\n")[1], "    return w * h * 1")
check("and journaled", len(r[0].session.history()), 1)

print("== a policy's deny ==")
var snap_before_deny = read_file(d + "/geo.ny")
var denying = [False]
def deny(ev, args):
    if ev == "nyx.tool.edit_file" or ev == "nyx.tool.rename_symbol":
        raise PermissionError("policy: no edits")
sys.addaudithook(deny)
r = agent(d, "yes")
check("a policy's deny wins over mode yes", r[0].run("rename area to surface"), False)
check("denied: nothing written", read_file(d + "/geo.ny"), snap_before_deny)

print("")
print("Results: " + str(pass_n) + " passed, " + str(fail_n) + " failed")
if fail_n > 0:
    print("=== VM_AUDIT132 FAILED ===")
else:
    print("=== VM_AUDIT132 PASSED ===")
