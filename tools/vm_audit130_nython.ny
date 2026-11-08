# (the Nython-only checks of examples/vm_audit130.ny, written by hand;
# tools/vm_audit130_spec.py puts this text at the end of the test)
if NYTHON:
    # ── SyntaxError.ny_repairs: the least-cost repairs (NyPyFront.hpp repair(),
    # after Diekmann & Tratt 2020): each a tuple of (kind, lineno, offset, text)
    def reps(src, mode="exec"):
        try:
            compile(src, "<rep>", mode)
        except SyntaxError as e:
            return e.ny_repairs
        return None
    check("ny_repairs: a missing ':' is inserted", reps("if x == 1\n    pass\n"), [(("insert", 1, 10, ":"),)])
    check("ny_repairs: a missing ',' ranks first", reps("x = [1, 2 3]\n")[0], (("insert", 1, 10, ","),))
    check("ny_repairs: an unexpected indent is dedented", reps("x = 1\n    y = 2\n"), [(("delete", 2, 1, "    "),)])
    check("ny_repairs: a missing indentation is indented", reps("def f():\nreturn 1\n"), [(("insert", 2, 1, "    "),)])
    check("ny_repairs: a bracket never closed is closed on its line", reps("x = (1, 2\ny = 3\n")[0], (("insert", 1, 10, ")"),))
    check("ny_repairs: an unterminated string is ended", reps("s = 'abc\nt = 1\n")[0], (("insert", 1, 9, "'"),))
    check("ny_repairs: an unmatched ')' is deleted", reps("print(x))\n")[0], (("delete", 1, 9, ")"),))
    check("ny_repairs: smart quotes are replaced together", reps("x = \u201cabc\u201d\n")[0],
          (("delete", 1, 5, "\u201c"), ("insert", 1, 5, '"'), ("delete", 1, 9, "\u201d"), ("insert", 1, 9, '"')))
    check("ny_repairs: a try without a handler", reps("try:\n    pass\nx = 1\n")[0],
          (("insert", 3, 1, "except"), ("insert", 3, 1, ": ")))
    check("ny_repairs: a token too many is deleted", reps("x = 1 + * 2\n")[0], (("delete", 1, 9, "* "),))
    check("ny_repairs: a name before True (the bigram model of token kinds)", reps("x = 1 +\n")[0], (("insert", 1, 8, " _"),))
    check("ny_repairs: CPython's own diagnosis ranks first", reps("print(a b)\n")[0], (("insert", 1, 8, ","),))
    check("ny_repairs: eval mode", reps("1 +", "eval")[0][0][0], "insert")
    check("ny_repairs: a compiler check has none", reps("return 1\n"), [])
    check("ny_repairs: one a program raised has none", SyntaxError("x").ny_repairs, [])
    check("ny_repairs: an IndentationError's", type(reps("if x:\npass\n")), list)

    # ── nython --explain-syntax: every error, each after the repair of the one before ──
    three = "for i in range(10)\n    x = [1, 2 3]\n    if x\n        pass\nprint(x))\n"
    with open(os.path.join(T, "three.py"), "w") as fh:
        fh.write(three)
    r = subprocess.run([sys.executable, "--explain-syntax", "three.py"], capture_output=True, text=True, cwd=T, timeout=120)
    lines = [l for l in r.stdout.split("\n") if "Error:" in l or l.startswith("  repair:") or " error" in l]
    check("--explain-syntax: the errors and their first repairs", [r.returncode, lines],
          [1, ["SyntaxError: unmatched ')'", "  repair: delete ')' (line 5, column 9)",
               "SyntaxError: expected ':'", "  repair: insert ':' (line 1, column 19)",
               "SyntaxError: invalid syntax. Perhaps you forgot a comma?", "  repair: insert ',' (line 2, column 14)",
               "SyntaxError: expected ':'", "  repair: insert ':' (line 3, column 9)", "4 errors in three.py"]])
    r = subprocess.run([sys.executable, "--explain-syntax", "--json", "three.py"], capture_output=True, text=True, cwd=T, timeout=120)
    j = json.loads(r.stdout)
    check("--explain-syntax --json", [j["language"], [[e["msg"], e["lineno"], e["repairs"][0]["edits"][0]["kind"]] for e in j["errors"]]],
          ["python", [["unmatched ')'", 5, "delete"], ["expected ':'", 1, "insert"],
                      ["invalid syntax. Perhaps you forgot a comma?", 2, "insert"], ["expected ':'", 3, "insert"]]])
    with open(os.path.join(T, "good.py"), "w") as fh:
        fh.write("x = 1\n")
    r = subprocess.run([sys.executable, "--explain-syntax", "good.py"], capture_output=True, text=True, cwd=T, timeout=120)
    check("--explain-syntax of a valid file", [r.returncode, r.stdout], [0, "good.py: no syntax errors\n"])

    # ── Nython-language source: Nython's constructs stay; CPython's message where
    # Python rejects the same place, Nython's own for what Python has not ──
    def run_ny(src, name):
        with open(os.path.join(T, name), "w") as fh:
            fh.write(src)
        r = subprocess.run([sys.executable] + VMFLAG + [name], capture_output=True, text=True, cwd=T, timeout=120)
        return [r.returncode, r.stdout, r.stderr]
    got = run_ny("var x = 1\nlet y = x ?? 2\nfor i in 1..3:\n    print(i, y)\nprint(none?.a)\n", "n1.ny")
    check("Nython-language: var, ??, a..b, ?. still run", got[:2], [0, "1 1\n2 1\nnone\n"])
    got = run_ny("x = 1\n1 = x\n", "n2.ny")
    check("Nython-language: an error of both languages has CPython's message", [got[0], "Maybe you meant '==' instead of '='?" in got[2]], [1, True])
    got = run_ny("const k = 1\nk = 2\n", "n3.ny")
    check("Nython-language: Nython's own errors keep Nython's message", [got[0], "cannot assign to constant 'k'" in got[2]], [1, True])
    got = run_ny("var x = 1\nprint(x)\n", "p4.py")
    check("Python-language: a Nython declaration is CPython's invalid syntax", [got[0], got[2].split("\n")[-2]], [1, "SyntaxError: invalid syntax"])
    got = run_ny("# nython: python\nx = 1\nif x\n    pass\n", "p5.ny")
    check("a `# nython: python` file is Python-language", [got[0], got[2].split("\n")[-2]], [1, "SyntaxError: expected ':'"])
    try:
        exec(compile("x = (1,\n", "<n>", "exec"))
        got = None
    except SyntaxError as e:
        got = [e.msg, e.lineno, e.offset]
    check("compile() from a Python-language file is Python-language", got, ["'(' was never closed", 1, 5])

    # ── the editor services: the IDE's Problems view, nylsp's quick fixes ──
    check("ny_check_syntax of a .py buffer: CPython's errors, each with its repair",
          ny_check_syntax(["x = 1", "if x == 1", "    print(x)", "y = [1, 2 3]"], "t.py"),
          [[1, 9, "SyntaxError: expected ':' (repair: insert ':')"],
           [3, 8, "SyntaxError: invalid syntax. Perhaps you forgot a comma? (repair: insert ',')"]])
    def lsp_actions(text):
        p = subprocess.Popen([sys.executable] + VMFLAG + ["-m", "nylsp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, cwd=T)
        def send(m):
            b = json.dumps(m).encode()
            p.stdin.write(b"Content-Length: %d\r\n\r\n" % len(b) + b)
            p.stdin.flush()
        def recv():
            h = b""
            while not h.endswith(b"\r\n\r\n"):
                h += p.stdout.read(1)
            n = int(h.split(b"Content-Length:")[1].split(b"\r\n")[0])
            return json.loads(p.stdout.read(n))
        def call(i, method, params):
            send({"jsonrpc": "2.0", "id": i, "method": method, "params": params})
            while True:
                m = recv()
                if m.get("id") == i:
                    return m
        call(1, "initialize", {"capabilities": {}, "rootUri": None})
        send({"jsonrpc": "2.0", "method": "initialized", "params": {}})
        send({"jsonrpc": "2.0", "method": "textDocument/didOpen", "params": {"textDocument": {
            "uri": "file:///w/t.py", "languageId": "python", "version": 1, "text": text}}})
        r = call(2, "textDocument/codeAction", {"textDocument": {"uri": "file:///w/t.py"}, "range": {
            "start": {"line": 0, "character": 0}, "end": {"line": 9, "character": 0}}, "context": {"diagnostics": []}})
        call(3, "shutdown", None)
        send({"jsonrpc": "2.0", "method": "exit"})
        p.wait(timeout=60)
        return [[a["title"], a.get("isPreferred", False), json.dumps(a["edit"]["changes"]["file:///w/t.py"], sort_keys=True)]
                for a in r["result"]][:3]
    def edit(line, c0, c1, new):
        return json.dumps([{"range": {"start": {"line": line, "character": c0}, "end": {"line": line, "character": c1}},
                            "newText": new}], sort_keys=True)
    check("nylsp: syntax repairs as quick fixes, the first-ranked preferred", lsp_actions("x = 1\nif x == 1\n    print(x)\ny = [1, 2 3]\n"),
          [["Insert ':'", True, edit(1, 9, 9, ":")], ["Insert ','", True, edit(3, 9, 9, ",")], ["Delete '3'", False, edit(3, 10, 11, "")]])
