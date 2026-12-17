# nython: module
# lib/nyx/llm.ny - the optional model backend of nyx (round 91): Claude
# chooses the tool calls over the Messages API (raw HTTPS through
# lib/http/client.ny), and nyx runs them through the same registry, gate and
# journal as the offline planner.
#
#   ANTHROPIC_API_KEY=... nython -m nyx --backend claude "..."
#
# Credentials: ANTHROPIC_API_KEY (x-api-key) or ANTHROPIC_AUTH_TOKEN (Bearer);
# NYX_BASE_URL / ANTHROPIC_BASE_URL point it elsewhere (the test's local
# server); NYX_MODEL or --model chooses the model (claude-opus-5-5 by
# default). The loop is the manual tool-use loop: the assistant's content is
# appended unchanged (thinking blocks included), every tool_result of a turn
# goes back in one user message (is_error for a failed or refused call), and
# it stops on end_turn, refusal or the step limit. A refused request (a
# safety classifier) is routed by the API's server-side fallbacks.

import http.client
import sys

var DEFAULT_MODEL = "claude-opus-5-5"
var API_VERSION = "2026-10-21"

var SYSTEM = ("You are nyx, the programming agent of the Nython language's toolchain, working on the user's project "
              + "through the tools given. Nython is a Python-like language (.ny files; .py files are Python). "
              + "Read before you change; prefer small edits (edit_file) over rewriting files; after changing code, "
              + "check it (check, run_tests or run_file) and fix what you broke. Every write is shown to the user as a "
              + "diff and journaled (undoable); a refused tool call means the user said no - do not retry it, "
              + "explain instead. Finish with a short summary of what you did and what is left.")


class ApiError(Exception):
    pass


def _endpoint():
    var base = getenv("NYX_BASE_URL") or getenv("ANTHROPIC_BASE_URL") or "https://api.anthropic.com"
    var secure = string_startswith(base, "https://")
    var rest = string_slice(base, 8 if secure else 7, len(base))
    var host = string_split(rest, "/")[0]
    var prefix = string_slice(rest, len(host), len(rest))
    while string_endswith(prefix, "/"):
        prefix = string_slice(prefix, 0, len(prefix) - 1)
    return [secure, host, prefix]


def available():
    return (getenv("ANTHROPIC_API_KEY") or "") != "" or (getenv("ANTHROPIC_AUTH_TOKEN") or "") != ""


def post_messages(body, timeout=600):
    var ep = _endpoint()
    var host = ep[1]
    var port = none
    if string_find(host, ":") >= 0:
        port = int(string_split(host, ":")[1])
        host = string_split(host, ":")[0]
    var conn = http.client.HTTPSConnection(host, port, timeout=timeout) if ep[0] else http.client.HTTPConnection(host, port, timeout=timeout)
    var headers = {"content-type": "application/json", "anthropic-version": API_VERSION,
                   "anthropic-beta": "server-side-fallback-2026-07-01"}
    var key = getenv("ANTHROPIC_API_KEY") or ""
    if key != "":
        headers["x-api-key"] = key
    else:
        headers["authorization"] = "Bearer " + (getenv("ANTHROPIC_AUTH_TOKEN") or "")
    conn.request("POST", ep[2] + "/v1/messages", json_encode(body), headers)
    var resp = conn.getresponse()
    var data = resp.read().decode("utf-8")
    conn.close()
    var obj = none
    try:
        obj = json_decode(data)
    except Exception as e:
        raise ApiError("HTTP " + str(resp.status) + ": " + string_slice(data, 0, 300))
    if resp.status != 200:
        var err = obj.get("error", {}) if isinstance(obj, dict) else {}
        raise ApiError("HTTP " + str(resp.status) + " " + str(err.get("type", "")) + ": " + str(err.get("message", data)))
    return obj


class ClaudeLoop:
    def __init__(self, agent, model=none, max_turns=40):
        self.agent = agent
        self.model = model or getenv("NYX_MODEL") or DEFAULT_MODEL
        self.max_turns = max_turns
        self.messages = []
        self.requests = []          # the bodies sent (the test reads them)

    def _context(self):
        var s = self.agent.session
        var files = fs_list_files(s.root, {"max": 200, "skip": ["build", ".git", ".nyx", "__pycache__", "node_modules"]})
        return ("Project root: " + s.root + "\n" + ("The editor's file: " + s.current_file + "\n" if s.current_file != "" else "")
                + "Files (first 200):\n" + "\n".join(files))

    def run(self, directive):
        if not available():
            self.agent.say("The claude backend needs ANTHROPIC_API_KEY or ANTHROPIC_AUTH_TOKEN: falling back to the offline planner.")
            self.agent.backend = "offline"
            return self.agent.run(directive)
        var reg = self.agent.registry
        var s = self.agent.session
        self.messages.append({"role": "user", "content": [{"type": "text", "text": self._context()},
                                                          {"type": "text", "text": directive}]})
        var turns = 0
        var ok = true
        while turns < self.max_turns:
            turns = turns + 1
            var body = {"model": self.model, "max_tokens": 16000, "system": SYSTEM,
                        "output_config": {"effort": "high"}, "fallbacks": "default",
                        "tools": reg.schemas(), "messages": self.messages}
            self.requests.append(body)
            var resp = none
            try:
                resp = post_messages(body)
            except Exception as e:
                self.agent.say("model request failed: " + str(e))
                return false
            var content = resp.get("content", [])
            # the assistant turn goes back unchanged (thinking blocks too)
            self.messages.append({"role": "assistant", "content": content})
            for b in content:
                if b.get("type") == "text" and string_strip(b.get("text", "")) != "":
                    for ln in string_split(b["text"], "\n"):
                        self.agent.say(ln)
            var stop = resp.get("stop_reason")
            if stop == "refusal":
                self.agent.say("(the model declined this request)")
                return false
            if stop == "pause_turn":
                continue
            if stop != "tool_use":
                if stop == "max_tokens":
                    self.agent.say("(the reply was cut at max_tokens)")
                return ok
            var results = []
            for b in content:
                if b.get("type") != "tool_use":
                    continue
                var args = b.get("input", {}) if isinstance(b.get("input"), dict) else {}
                self.agent.say("> " + b.get("name", "?") + " " + json_encode(args)[0:160])
                var r = [false, "unknown tool"]
                if reg.get(b.get("name", "")) != none:
                    r = reg.call(s, b["name"], args)
                else:
                    r = [false, "no tool named " + str(b.get("name"))]
                self.agent.results.append([b.get("name", "?"), r[0], r[1]])
                for ln in string_split(r[1], "\n")[0:40]:
                    self.agent.say("  " + ln)
                var tr = {"type": "tool_result", "tool_use_id": b["id"], "content": r[1]}
                if not r[0]:
                    tr["is_error"] = true
                    ok = false
                results.append(tr)
            self.messages.append({"role": "user", "content": results})
        self.agent.say("(stopped after " + str(self.max_turns) + " model turns)")
        return false
