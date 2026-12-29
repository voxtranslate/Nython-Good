# nython: module
# `nython -m nyx [options] [directive ...]` - see lib/nyx/__init__.ny.

import sys
import argparse
import nyx
import nyx.llm as llm


def _help():
    return """Directives, in plain words (several: "... then ...", "...; ..."):
  rename parse_cfg to parse_config        scope-aware, every file
  add docstrings to app.ny | document clamp
  write tests for clamp | run the tests
  fix app.ny | fix the errors | review app.ny | check the syntax
  explain clamp | who calls clamp | where is clamp defined | where is x used
  run app.ny [with args a b] [on the vm] | format app.ny
  replace foo with bar in app.ny | find "TODO" | list the todos
  create class Stack with fields items and methods push(x), pop in stack.ny
  create function area(w, h) that returns w times h in geo.ny
  commit with message "..." | show the diff | git status | git log
  system info | top 10 processes by memory | kill process 1234 | pause / resume process 1234
  limit process 1234 to 30% for 2 minutes [in the background] | limit firefox to 30% | renice process 5 to 10
  show listening ports | which process is using port 8080 | what is using the cpu | save power
  alert me when memory is above 80% [in the background] | what changed in the last hour
  start the autopilot [live | for 10 minutes] | autopilot status | stop the autopilot | list background jobs | stop job ID
  free some disk space | delete the caches | kill the biggest memory hog (asks first)
  create a file called x.txt with hello | append "line" to x.txt | delete line 3 of x.ny | create a branch called dev
  list services | restart service NAME (with nyinit) | which functions are never called | undo | $ <shell command>
  anything else is asked of the project's index
Session commands: /undo /log /mode ask|auto|yes|plan /backend offline|claude /plan <directive> /help /exit"""


def main(argv):
    var ap = argparse.ArgumentParser(prog="nyx", description="Nython's agent: tell it what to do to your project.")
    ap.add_argument("directive", nargs="*", help="what to do (plain words)")
    ap.add_argument("-C", "--root", default="", help="the project folder (default: the current one)")
    ap.add_argument("-y", "--yes", action="store_true", help="never ask (mode yes)")
    ap.add_argument("--auto", action="store_true", help="write files without asking, ask before running code (mode auto)")
    ap.add_argument("--plan", action="store_true", help="show the plan and run only what reads (mode plan)")
    ap.add_argument("--backend", default="offline", choices=["offline", "claude", "auto"], help="who plans: offline (default), claude, auto (claude when a key is set)")
    ap.add_argument("--model", default=none, help="the model for --backend claude")
    ap.add_argument("--policy", default=none, help="an audit policy file (lib/nyaudit.ny) every tool call goes through")
    ap.add_argument("--file", default="", help="the editor's current file (for 'this file', 'it')")
    ap.add_argument("--undo", action="store_true", help="revert the last change set")
    ap.add_argument("--log", action="store_true", help="list the journaled change sets")
    ap.add_argument("--json", action="store_true", help="print the results as JSON (for the IDE)")
    var a = ap.parse_args(argv)
    var mode = "ask"
    if a.yes:
        mode = "yes"
    elif a.auto:
        mode = "auto"
    elif a.plan:
        mode = "plan"
    var backend = a.backend
    if backend == "auto":
        backend = "claude" if llm.available() else "offline"
    if a.policy != none:
        import nyaudit
        nyaudit.install(nyaudit.load(a.policy))
    var ag = nyx.Agent(a.root, mode, backend, none, none, a.model)
    ag.session.current_file = a.file
    if a.undo:
        return 0 if ag.session.undo() else 1
    if a.log:
        for e in ag.session.history():
            print("#" + str(e[0]) + "  " + e[1] + "  " + e[2] + "  (" + ", ".join(e[3]) + ")")
        return 0
    if len(a.directive) > 0:
        var ok = ag.run(" ".join(a.directive))
        if a.json:
            print(json_encode({"ok": ok, "results": ag.results}))
        return 0 if ok else 1
    return repl(ag)


def repl(ag):
    print("nyx - tell me what to do to " + ag.session.root + " (/help, /exit)")
    while true:
        var line = ""
        try:
            line = input("nyx> ")
        except EOFError:
            print("")
            return 0
        except KeyboardInterrupt:
            print("")
            continue
        var t = string_strip(line)
        if t == "":
            continue
        if t == "/exit" or t == "/quit" or t == "exit" or t == "quit":
            return 0
        if t == "/help" or t == "help":
            print(_help())
        elif t == "/undo":
            ag.session.undo()
        elif t == "/log":
            for e in ag.session.history():
                print("#" + str(e[0]) + "  " + e[1] + "  " + e[2])
        elif string_startswith(t, "/mode"):
            ag.session.mode = string_strip(string_slice(t, 5, len(t))) or "ask"
            print("mode: " + ag.session.mode)
        elif string_startswith(t, "/backend"):
            ag.backend = string_strip(string_slice(t, 8, len(t))) or "offline"
            print("backend: " + ag.backend)
        elif string_startswith(t, "/plan "):
            var p = ag.plan(string_slice(t, 6, len(t)))
            for st in p.steps:
                print("  " + st.why + "   [" + st.tool + " " + json_encode(st.args) + "]")
            for n in p.notes:
                print("  resolved " + n)
        else:
            try:
                ag.run(t)
            except KeyboardInterrupt:
                print("interrupted")
            except Exception as e:
                print("error: " + type(e).__name__ + ": " + str(e))


sys.exit(main(sys.argv[1:]))
