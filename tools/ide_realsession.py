#!/usr/bin/env python3
"""ide_realsession.py - a realistic session in the shipped IDE (round 92, agent D), headless like ide_e2e.py.

A developer's workspace (the calculator library and its unittest suite from examples/apps/, two of the real-life
apps) is opened and worked in as a person would: read a file, add a function by typing, save, run the suite with
Ctrl+F5 and read the verdict in the Output panel, break the code and see Problems, undo, use the terminal's nyx
directives (run the tests, write tests, explain, who calls) and run two whole applications from the editor.

    python3 tools/ide_realsession.py          # prints "N passed, M failed", exit status 1 on a failure
"""
import os
import shutil
import sys
import time
import traceback

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ide_e2e as E  # noqa: E402
from ide_driver import DriverError  # noqa: E402

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APPS = os.path.join(REPO, "examples", "apps")


def wait_text(ide, text, seconds=30, exact=False):
    t0 = time.time()
    while time.time() - t0 < seconds:
        if ide.snap().has(text, exact=exact):
            return True
        time.sleep(0.2)
    return False


def session(s):
    for f in ("calc_lib.py", "test_calc.py", "adventure.ny", "prodcons.ny"):
        shutil.copy(os.path.join(APPS, f), os.path.join(s.ws, f))
    ide = s.start()
    c = s.res.check
    # 1. read a file
    st = s.open_file("calc_lib.py")
    lib = open(os.path.join(s.ws, "calc_lib.py")).read()
    c(st["title"] == "calc_lib.py" and st["text"] == lib, "session: calc_lib.py opens with its real text", st["title"])
    c(any("expression calculator" in t.text or "import" == t.text.strip() for t in ide.snap().texts), "session: the code is drawn on screen", [t.text for t in ide.last.texts][:20])
    # 2. add a function by typing
    ide.key("ctrl+end")
    ide.type("\n\ndef double(x):\nreturn x * 3\n")
    st = ide.state()
    c("def double(x):\n    return x * 3\n" in st["text"], "session: typing a def auto-indents its body", repr(st["text"][-60:]))
    ide.key("ctrl+s")
    c(not ide.state()["dirty"] and "def double(x):" in open(os.path.join(s.ws, "calc_lib.py")).read(), "session: Ctrl+S writes it")
    # 3. run the test suite from the editor
    s.open_file("test_calc.py")
    ide.key("ctrl+f5")
    ok = wait_text(ide, "OK (skipped=1, expected failures=1)", 60)
    c(ok, "session: Ctrl+F5 on the unittest file shows 'OK (skipped=1, expected failures=1)'", [t.text for t in ide.last.texts][-15:])
    c(ide.snap().has("Ran 18 tests", exact=False), "session: and 'Ran 18 tests'")
    # 4. break the code, see Problems, undo
    s.open_file("calc_lib.py")
    ide.key("ctrl+home")
    ide.type("def (\n")
    time.sleep(2.0)
    ide.snap()
    st = ide.state()
    c(len(st.get("problems", [])) > 0, "session: a syntax error is reported", st.get("problems"))
    ide.key("ctrl+z")
    time.sleep(1.5)
    st = ide.state()
    c("def (" not in st["text"] and len(st.get("problems", [])) == 0, "session: Ctrl+Z removes the broken line and the problem", (repr(st["text"][:40]), st.get("problems")))
    ide.key("ctrl+s")
    # 5. nyx from the terminal
    ide.key("ctrl+`")
    ide.type("nyx -y run the tests\n")
    c(wait_text(ide, "PASS test_calc.py", 90), "session: `nyx run the tests` reports PASS test_calc.py", [t.text for t in ide.last.texts][-12:])
    ide.type("nyx -y who calls tokenize\n")
    c(wait_text(ide, "calls:", 60), "session: `nyx who calls tokenize` prints the call hierarchy (the panel shows its tail)", [t.text for t in ide.last.texts][-14:])
    ide.type("nyx -y write tests for double\n")
    ok = wait_text(ide, "tests for double in test_calc_lib_double.py", 90)
    c(ok, "session: `nyx write tests for double` writes a test module", [t.text for t in ide.last.texts][-12:])
    c(os.path.exists(os.path.join(s.ws, "test_calc_lib_double.py")), "session: the generated file is in the workspace")
    # 6. run whole applications from the editor
    for name, marker in (("adventure.ny", "Dir.EAST.opposite" if False else "dispatch: int list of 2 thing"), ("prodcons.ny", "ticker stopped: True")):
        s.open_file(name)
        ide.key("ctrl+f5")
        c(wait_text(ide, marker, 90), "session: Ctrl+F5 runs %s and its output reaches the Output panel" % name, [t.text for t in ide.last.texts][-8:])
    st = ide.state()
    c(st["panel"] in ("output", "terminal"), "session: output panel is shown", st["panel"])


def main():
    res = E.Result()
    s = E.Scenario(res, None)
    t0 = time.time()
    try:
        session(s)
    except DriverError as e:
        res.check(False, "session: driver error", str(e)[:1500])
    except Exception:
        res.check(False, "session: exception", traceback.format_exc()[-1500:])
    finally:
        try:
            s.finish("session")
        except Exception:
            res.check(False, "session: teardown", traceback.format_exc()[-800:])
    print("%.1fs" % (time.time() - t0))
    print("%d passed, %d failed" % (res.passed, len(res.failed)))
    return 1 if res.failed else 0


if __name__ == "__main__":
    sys.exit(main())
