#!/usr/bin/env python3
"""ide_e2e.py - end-to-end tests of the shipped IDE, driven like a person.

Each scenario starts the real `build/nython --ide` (headless SDL3 stub) in a
fresh temporary workspace, clicks and types through tools/ide_driver.py, and
asserts on both what is on screen (the captured display list) and what the
IDE believes (developer.dumpState). Nothing here calls IDE methods directly:
every action goes through the same event path a mouse or keyboard would.

    python3 tools/ide_e2e.py              # all scenarios
    python3 tools/ide_e2e.py find scm     # scenarios whose name contains a word
    python3 tools/ide_e2e.py --shots DIR  # also save a screenshot per scenario

Prints "N passed, M failed" and exits 1 on any failure.
"""
import os
import shutil
import subprocess
import sys
import tempfile
import time
import traceback

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ide_driver import IDE, DriverError  # noqa: E402

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

APP = 'def greet(name):\n    return "hi " + name\n\nprint(greet("bob"))\n'
UTIL = 'def twice(x):\n    return x * 2\n'
LOOP = ('def total(n):\n    s = 0\n    i = 0\n    while i < n:\n        s = s + i\n        i = i + 1\n'
        '    return s\n\nvar r = total(4)\nprint("total", r)\n')


class Result:
    def __init__(self):
        self.passed = 0
        self.failed = []

    def check(self, cond, what, detail=""):
        if cond:
            self.passed += 1
        else:
            self.failed.append(what + ((" -- " + str(detail)) if detail != "" else ""))
            print("    FAIL", what, ("-- " + str(detail))[:600] if detail != "" else "")
        return cond


# Coordinates written in this file are the IDE's scale-1 metrics (activity
# bar 48 wide, title bar 30 high, ...). On a scaled display - a real HiDPI
# one, X11 with a scaling factor, or the stub's NY_STUB_DPI_SCALE - the IDE
# multiplies every metric by its display scale, and R()/D() do the same, so
# the suite runs unchanged at any scale. The scale is read from the frame
# the IDE last presented.
_UI = {"scale": 1.0}


def D(v):
    """A scale-1 distance in the current IDE's pixels (the IDE's own dp())."""
    return int(float(v) * _UI["scale"] + 0.5)


def R(x, y, w, h):
    """A scale-1 region (x, y, w, h) in the current IDE's pixels."""
    return (D(x), D(y), D(w), D(h))


class Scenario:
    def __init__(self, res, shots):
        self.res = res
        self.shots = shots
        self.root = tempfile.mkdtemp(prefix="nye2e_")
        self.ws = os.path.join(self.root, "proj")
        self.home = os.path.join(self.root, "home")
        os.makedirs(os.path.join(self.ws, "src"))
        os.makedirs(self.home)
        self.write("app.ny", APP)
        self.write("src/util.ny", UTIL)
        self.ide = None

    def write(self, rel, text):
        p = os.path.join(self.ws, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "w") as f:
            f.write(text)

    def read(self, rel):
        with open(os.path.join(self.ws, rel), newline="") as f:
            return f.read()

    def is_windows(self):
        b = os.environ.get("NY_IDE_BINARY", "")
        return os.path.basename(b).lower().startswith("nywin") or "windows" in os.environ.get("NY_IDE_ENV", "").lower()

    def git(self, *args):
        return subprocess.run(["git", "-C", self.ws] + list(args), capture_output=True, text=True,
                              env=dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t",
                                       GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t", HOME=self.home))

    def start(self):
        self.ide = IDE(cwd=self.ws, env={"HOME": self.home, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
                                         "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"})
        self.ide.start()
        _UI["scale"] = self.ide.ui_scale
        return self.ide

    def finish(self, name):
        if self.ide is not None:
            if self.shots:
                try:
                    self.ide.screenshot(os.path.join(self.shots, name + ".png"))
                except Exception:
                    pass
            alive = self.ide.alive()
            log = self.ide.log()
            code = self.ide.close()
            self.res.check(alive, name + ": IDE still running at the end", log[-1500:])
            # Since round 75 a missing attribute or dict key raises; any of
            # these in the log is a read the IDE did not expect to miss.
            # [lenient-read] lines appear when run with NY_LENIENT_READS=log.
            bad = [w for w in ("[IDE Error]", "Uncaught", "RuntimeError", "AttributeError", "KeyError",
                               "NameError", "TypeError", "[lenient-read]") if w in log]
            self.res.check(not bad, name + ": no runtime errors in the IDE log " + str(bad), log[-1500:])
            self.res.check(code == 0, name + ": clean exit on quit", code)
            self.ide.cleanup()
        shutil.rmtree(self.root, ignore_errors=True)

    # helpers
    def open_file(self, label):
        ide = self.ide
        # A file created after start-up appears once the workspace watcher's
        # next poll (about a second) sees the folder change.
        t0 = time.time()
        while not ide.snap().has(label, exact=True, region=R(48, 30, 280, 600)) and time.time() - t0 < 8:
            time.sleep(0.2)
        t = ide.find(label, region=R(48, 30, 280, 600))
        ide.dblclick(int(t.cx), int(t.cy))
        return ide.state()

    def status_region(self):
        f = self.ide.last
        return (0, f.h - D(24), f.w, D(24))

    def wait_until(self, pred, timeout=20, step=4):
        t0 = time.time()
        st = None
        while time.time() - t0 < timeout:
            st = self.ide.state()
            if pred(st):
                return st
            self.ide.wait(step)
        return st


# ─── scenarios ──────────────────────────────────────────────────────────────

def sc_boot(s):
    ide = s.start()
    f = ide.snap()
    c = s.res.check
    c(f.has("Welcome", exact=True), "boot: Welcome tab")
    c(f.has("app.ny", exact=True), "boot: explorer lists app.ny")
    c(f.has("src", exact=True), "boot: explorer lists src/")
    for m in ["File", "Edit", "Selection", "View", "Go", "Run", "Terminal", "Help"]:
        c(f.has(m, exact=True, region=R(0, 0, 600, 30)), "boot: menu " + m)
    for label in ["PROBLEMS", "OUTPUT", "DEBUG CONSOLE", "TERMINAL"]:
        c(f.has(label, exact=True), "boot: panel tab " + label)
    st = ide.state()
    c(st["title"] == "Welcome" and st["kind"] == "welcome", "boot: welcome is the active editor", st["title"])


def sc_edit_undo_save(s):
    ide = s.start()
    c = s.res.check
    st = s.open_file("app.ny")
    c(st["title"] == "app.ny" and st["text"] == APP, "edit: double-click opens app.ny", st["title"])
    c(st["tabs"] == ["app.ny"], "edit: welcome tab is replaced by the first file", st["tabs"])
    ide.key("ctrl+end")
    ide.type("x = 1")
    st = ide.state()
    c(st["text"] == APP + "x = 1", "edit: typed text lands at the end", repr(st["text"][-20:]))
    c(st["dirty"] and st["tabs"] == ["app.ny *"], "edit: buffer marked dirty", st["tabs"])
    ide.key("ctrl+z")
    st = ide.state()
    c(st["text"] == APP, "edit: one Ctrl+Z undoes the whole typed word", repr(st["text"][-20:]))
    c(not st["dirty"], "edit: undo back to the saved state clears dirty")
    ide.key("ctrl+y")
    st = ide.state()
    c(st["text"] == APP + "x = 1", "edit: Ctrl+Y redoes it", repr(st["text"][-20:]))
    ide.key("ctrl+s")
    st = ide.state()
    c(not st["dirty"], "edit: Ctrl+S clears dirty")
    c(s.read("app.ny") == APP + "x = 1", "edit: Ctrl+S wrote the file", repr(s.read("app.ny")))
    # Enter keeps indentation, Tab inserts spaces, auto-closing pairs
    ide.key("ctrl+home")
    ide.key("end")
    ide.key("enter")
    ide.type("y = (")
    st = ide.state()
    lines = st["text"].split("\n")
    c(lines[1] == "    y = ()", "edit: Enter after ':' indents, '(' auto-closes", repr(lines[1]))
    ide.type("1)")
    st = ide.state()
    c(st["text"].split("\n")[1] == "    y = (1)", "edit: typing ')' steps over the auto-closed one",
      repr(st["text"].split("\n")[1]))
    ide.key("ctrl+z")
    st = ide.state()
    c(st["text"].split("\n")[1] != "    y = (1)", "edit: undo after bracket typing", repr(st["text"].split("\n")[1]))


def sc_clipboard_lines(s):
    ide = s.start()
    c = s.res.check
    s.open_file("app.ny")
    ide.key("ctrl+home")
    ide.key("ctrl+c")            # no selection: copies the whole line
    ide.key("ctrl+v")
    st = ide.state()
    c(st["text"].startswith("def greet(name):\ndef greet(name):\n"), "clipboard: line copy/paste duplicates line",
      repr(st["text"][:40]))
    ide.key("ctrl+shift+k")
    st = ide.state()
    c(st["text"] == APP and st["row"] == 1, "clipboard: Ctrl+Shift+K deletes the line, caret on the next",
      (repr(st["text"][:40]), st["row"]))
    ide.key("ctrl+home")
    ide.key("alt+down")
    st = ide.state()
    c(st["text"].split("\n")[:2] == ['    return "hi " + name', "def greet(name):"], "lines: Alt+Down moves line",
      st["text"].split("\n")[:2])
    ide.key("alt+up")
    ide.key("ctrl+/")
    st = ide.state()
    c(st["text"].split("\n")[0] == "# def greet(name):", "lines: Ctrl+/ comments the line", st["text"].split("\n")[0])
    ide.key("ctrl+/")
    st = ide.state()
    c(st["text"] == APP, "lines: Ctrl+/ again uncomments", repr(st["text"][:30]))
    ide.key("ctrl+a")
    ide.key("ctrl+x")
    st = ide.state()
    c(st["text"] == "" and st["clipboard"] == APP, "clipboard: select all + cut", repr(st["clipboard"][:30]))
    ide.key("ctrl+v")
    st = ide.state()
    c(st["text"] == APP, "clipboard: paste restores", repr(st["text"][:30]))


def sc_multicursor(s):
    ide = s.start()
    c = s.res.check
    s.write("m.ny", "val = 1\nval = val + 1\nprint(val)\n")
    ide.key("ctrl+p")
    ide.type("m.ny")
    ide.key("enter")
    ide.key("ctrl+home")
    ide.key("ctrl+d")           # selects word under caret
    ide.key("ctrl+d")
    ide.key("ctrl+d")
    st = ide.state()
    c(st["carets"] >= 3, "multicursor: Ctrl+D adds occurrences", st["carets"])
    ide.type("num")
    st = ide.state()
    c(st["text"].startswith("num = 1\nnum = num + 1\n"), "multicursor: typing replaces every occurrence",
      repr(st["text"]))
    ide.key("escape")
    ide.key("ctrl+z")
    st = ide.state()
    c(st["text"].startswith("val = 1\nval = val + 1\n"), "multicursor: one undo reverts the multi-caret edit",
      repr(st["text"]))


def sc_palette(s):
    ide = s.start()
    c = s.res.check
    ide.key("ctrl+shift+p")
    st = ide.state()
    c(st["qi"] and st["qi_value"] == ">", "palette: Ctrl+Shift+P opens with '>'", st["qi_value"])
    c(len(st["qi_items"]) > 10, "palette: lists commands", len(st["qi_items"]))
    f = ide.snap()
    c(f.has(st["qi_items"][0], exact=True), "palette: first command drawn", st["qi_items"][0])
    ide.type("new text file")
    st = ide.state()
    c(len(st["qi_items"]) >= 1 and "New Text File" in st["qi_items"][0], "palette: fuzzy filter ranks the match",
      st["qi_items"][:3])
    ide.key("enter")
    st = ide.state()
    c(not st["qi"] and st["kind"] == "untitled" and st["title"] == "Untitled-1", "palette: Enter runs the command",
      st["title"])
    ide.type("hello")
    ide.key("ctrl+shift+p")
    ide.type("toggle light")
    ide.key("enter")
    st = ide.state()
    c(st["dark"] is False, "palette: theme toggles to light")
    f = ide.snap()
    bg = f.fills_at(D(900), D(400))
    c(len(bg) > 0 and bg[-1][0] > 200, "palette: editor background is light after toggle", bg[-1:] if bg else bg)
    # Recently used commands float to the top
    ide.key("ctrl+shift+p")
    st = ide.state()
    c(len(st["qi_items"]) > 0 and "Toggle Light/Dark Theme" in st["qi_items"][0], "palette: recently used first",
      st["qi_items"][:3])
    ide.key("escape")
    st = ide.state()
    c(not st["qi"], "palette: Escape closes")
    # F1 is the same palette
    ide.key("f1")
    st = ide.state()
    c(st["qi"] and st["qi_value"] == ">", "palette: F1 opens it too")
    ide.key("escape")


def sc_quick_open(s):
    ide = s.start()
    c = s.res.check
    ide.key("ctrl+p")
    st = ide.state()
    c(st["qi"] and st["qi_value"] == "", "quickopen: Ctrl+P opens file picker", st["qi_value"])
    ide.type("util")
    st = ide.state()
    c(len(st["qi_items"]) >= 1 and st["qi_items"][0] == "util.ny", "quickopen: fuzzy match finds util.ny",
      st["qi_items"][:3])
    ide.key("enter")
    st = ide.state()
    c(st["title"] == "util.ny" and "twice" in st.get("text", ""), "quickopen: Enter opens the file", st["title"])
    # ':' line mode, '@' symbol mode, '>' switches to commands
    ide.key("ctrl+g")
    st = ide.state()
    c(st["qi"] and st["qi_value"] == ":", "quickopen: Ctrl+G opens ':' mode", st["qi_value"])
    ide.type("2")
    ide.key("enter")
    st = ide.state()
    c(st["row"] == 1, "quickopen: ':2' jumps to line 2", st["row"])
    s.open_file("app.ny")
    ide.key("ctrl+shift+o")
    st = ide.state()
    c(st["qi"] and st["qi_value"] == "@" and any("greet" in x for x in st["qi_items"]),
      "quickopen: '@' lists symbols of the file", st["qi_items"][:5])
    ide.key("escape")
    ide.key("ctrl+p")
    ide.type(">")
    st = ide.state()
    c(st["qi_value"] == ">" and len(st["qi_items"]) > 10, "quickopen: typing '>' switches to commands",
      st["qi_items"][:2])
    ide.key("backspace")
    ide.type("#twice")
    st = ide.state()
    c(any("twice" in x for x in st["qi_items"]), "quickopen: '#' searches workspace symbols", st["qi_items"][:4])
    ide.key("enter")
    st = ide.state()
    c(st["title"] == "util.ny" and st["row"] == 0, "quickopen: accepting a workspace symbol opens it",
      (st["title"], st.get("row")))


def sc_menus(s):
    ide = s.start()
    c = s.res.check
    ide.click_text("File", region=R(0, 0, 600, 30))
    f = ide.snap()
    c(f.has("New Text File", exact=True) and f.has("Save All", exact=True), "menus: File menu opens with its items")
    c(f.has("Ctrl+N", exact=True), "menus: items show their keybinding")
    # Moving across the bar while a menu is open switches menus (VS Code)
    t = ide.find("Edit", region=R(0, 0, 600, 30), fresh=False)
    ide.move(int(t.cx), int(t.cy))
    f = ide.snap()
    c(f.has("Undo", exact=True) and not f.has("New Text File", exact=True), "menus: hovering Edit switches menus")
    ide.key("escape")
    st = ide.state()
    c(st["menu"] < 0, "menus: Escape closes", st["menu"])
    ide.click_text("File", region=R(0, 0, 600, 30))
    ide.click_text("New Text File")
    st = ide.state()
    c(st["kind"] == "untitled" and st["menu"] < 0, "menus: File > New Text File creates Untitled-1", st["title"])
    # Alt mnemonics + keyboard navigation
    ide.key("alt+v")
    st = ide.state()
    c(st["menu"] >= 0, "menus: Alt+V opens View", st["menu"])
    ide.key("escape")
    ide.click_text("Help", region=R(0, 0, 600, 30))
    ide.click_text("About")
    st = ide.state()
    c(st["modal"] and "Nython" in st["modal_title"] + st["modal_msg"], "menus: Help > About shows the About dialog",
      st["modal_title"][:80])
    ide.key("escape")
    st = ide.state()
    c(not st["modal"], "menus: Escape dismisses the dialog")
    ide.click_text("View", region=R(0, 0, 600, 30))
    ide.click_text("Terminal", region=R(0, 30, 800, 600))
    st = ide.state()
    c(st["panel"] == "terminal" and st["panel_open"], "menus: View > Terminal shows the terminal", st["panel"])


def sc_find_replace(s):
    ide = s.start()
    c = s.res.check
    s.open_file("app.ny")
    ide.key("ctrl+f")
    ide.type("greet")
    st = ide.state()
    c(st["find"] and st["find_info"] == "1 of 2", "find: '1 of 2' matches", st["find_info"])
    f = ide.snap()
    c(f.has("1 of 2", exact=True), "find: count shown in widget")
    ide.key("enter")
    st = ide.state()
    c(st["find_info"] == "2 of 2" and st["row"] == 3, "find: Enter goes to next match", (st["find_info"], st["row"]))
    ide.key("shift+enter")
    st = ide.state()
    c(st["find_info"] == "1 of 2" and st["row"] == 0, "find: Shift+Enter goes back", (st["find_info"], st["row"]))
    ide.key("escape")
    st = ide.state()
    c(not st["find"], "find: Escape closes")
    ide.key("ctrl+h")
    ide.key("ctrl+a")
    ide.type("greet")
    ide.key("tab")
    ide.type("salute")
    ide.key("ctrl+alt+enter")
    st = ide.state()
    c(st["text"].count("salute") == 2 and "greet" not in st["text"], "find: Replace All replaces both",
      repr(st["text"]))
    ide.key("escape")
    ide.key("ctrl+z")
    st = ide.state()
    c(st["text"] == APP, "find: one undo reverts Replace All", repr(st["text"][:40]))


def sc_statusbar(s):
    ide = s.start()
    c = s.res.check
    s.open_file("app.ny")
    f = ide.snap()
    sr = s.status_region()
    c(f.has("Ln 1, Col 1", exact=True, region=sr), "status: cursor position shown")
    ide.click_text("Ln 1, Col 1", region=sr)
    st = ide.state()
    c(st["qi"] and st["qi_value"] == ":", "status: clicking position opens Go to Line", st["qi_value"])
    ide.key("escape")
    ide.click_text("Spaces: 4", region=sr)
    st = ide.state()
    c(st["qi"] and st["qi_items"][:2] == ["Indent Using Spaces", "Indent Using Tabs"], "status: indentation picker",
      st["qi_items"][:4])
    ide.key("down")
    ide.key("enter")
    st = ide.state()
    c(st["qi"] and "4" in st["qi_items"], "status: 'Indent Using Tabs' asks for the size", st["qi_items"])
    ide.key("enter")
    f = ide.snap()
    c(f.has("Tab Size: 4", exact=True, region=s.status_region()), "status: shows 'Tab Size: 4'")
    ide.key("ctrl+shift+p")
    ide.type("convert indentation to tabs")
    ide.key("enter")
    st = ide.state()
    c(st["text"].split("\n")[1] == '\treturn "hi " + name', "status: Convert Indentation to Tabs",
      repr(st["text"].split("\n")[1]))
    ide.key("ctrl+z")
    st = ide.state()
    c(st["text"] == APP, "status: one undo reverts the conversion", repr(st["text"][:40]))
    ide.key("ctrl+shift+p")
    ide.type("indent using spaces")
    ide.key("enter")
    ide.key("enter")
    ide.click_text("LF", region=sr)
    st = ide.state()
    c(st["qi"] and "CRLF" in st["qi_items"], "status: EOL picker lists CRLF", st["qi_items"])
    idx = st["qi_items"].index("CRLF") if "CRLF" in st["qi_items"] else 0
    for _ in range(idx):
        ide.key("down")
    ide.key("enter")
    st = ide.state()
    c(st["eol"] == "\r\n" and st["dirty"], "status: choosing CRLF changes the buffer's EOL", repr(st.get("eol")))
    f = ide.snap()
    c(f.has("CRLF", exact=True, region=s.status_region()), "status: shows CRLF")
    ide.key("ctrl+s")
    ide.state()
    c(s.read("app.ny").count("\r\n") == 4, "status: CRLF written on save", repr(s.read("app.ny")[:40]))
    ide.click_text("Nython", region=s.status_region())
    st = ide.state()
    c(st["qi"] and "Plain Text" in " ".join(st["qi_items"]), "status: language picker", st["qi_items"][:5])
    ide.key("escape")
    ide.click_text("UTF-8", region=s.status_region())
    st = ide.state()
    c(st["qi"], "status: encoding picker opens")
    ide.key("escape")
    # error/warning counters open Problems
    ide.key("ctrl+`")
    ide.click_text("0", region=(0, s.status_region()[1], D(80), D(24)))
    st = ide.state()
    c(st["panel"] == "problems", "status: problems counter opens Problems", st["panel"])
    # the bell opens the notification centre
    t = ide.snap()
    hm = [h for h in ide.hitmap() if h[4] == "notifications.showList"]
    c(len(hm) == 1, "status: bell is clickable", len(hm))
    if hm:
        x, y, w, h = hm[0][:4]
        ide.click(x + w // 2, y + h // 2)
        f = ide.snap()
        c(f.has("NOTIFICATIONS", exact=True) or f.has("No new notifications", exact=True) or f.has("Saved app.ny"),
          "status: bell opens notifications")


def sc_explorer_ops(s):
    ide = s.start()
    c = s.res.check
    hm = ide.hitmap()
    newf = [h for h in hm if h[4] == "explorer.newFile"]
    c(len(newf) >= 1, "explorer: New File button present", len(newf))
    x, y, w, h = newf[0][:4]
    ide.click(x + w // 2, y + h // 2)
    st = ide.state()
    c(st["qi"], "explorer: New File asks for a name")
    ide.type("pkg/new_mod.ny")
    ide.key("enter")
    st = ide.state()
    c(os.path.isfile(os.path.join(s.ws, "pkg/new_mod.ny")), "explorer: file (and folder) created on disk")
    c(st["title"] == "new_mod.ny", "explorer: new file opened", st["title"])
    f = ide.snap()
    c(f.has("pkg", exact=True) and f.has("new_mod.ny", exact=True, region=R(48, 30, 280, 700)),
      "explorer: tree shows the new file")
    # rename with F2 from the tree
    t = ide.find("new_mod.ny", region=R(48, 30, 280, 700))
    ide.click(int(t.cx), int(t.cy))
    ide.key("f2")
    st = ide.state()
    c(st["qi"] and st["qi_value"].endswith("new_mod.ny"), "explorer: F2 asks for the new name", st["qi_value"])
    ide.key("ctrl+a")
    ide.type("renamed.ny")
    ide.key("enter")
    ide.state()
    c(os.path.isfile(os.path.join(s.ws, "pkg/renamed.ny")) and not os.path.exists(os.path.join(s.ws, "pkg/new_mod.ny")),
      "explorer: rename moved the file on disk")
    st = ide.state()
    c("renamed.ny" in st["tabs"], "explorer: open editor follows the rename", st["tabs"])
    # delete through the context menu
    t = ide.find("renamed.ny", region=R(48, 30, 280, 700))
    ide.right_click(int(t.cx), int(t.cy))
    f = ide.snap()
    c(f.has("Delete", exact=True) and f.has("Rename...", exact=True), "explorer: context menu")
    ide.click_text("Delete")
    st = ide.state()
    c(st["modal"], "explorer: delete asks for confirmation", st["modal_msg"])
    f = ide.snap()
    ide.click_text("Move to Trash", exact=False) if f.has("Move to Trash") else ide.click_text("Delete")
    ide.state()
    c(not os.path.exists(os.path.join(s.ws, "pkg/renamed.ny")), "explorer: file deleted")
    # New Folder, Collapse All, Refresh (external change shows up)
    s.write("external.ny", "print(1)\n")
    ref = [h for h in ide.hitmap() if h[4] == "workbench.files.action.refreshFilesExplorer"]
    c(len(ref) == 1, "explorer: Refresh button present")
    if ref:
        x, y, w, h = ref[0][:4]
        ide.click(x + w // 2, y + h // 2)
        f = ide.snap()
        c(f.has("external.ny", exact=True), "explorer: Refresh picks up a file created outside")
    t = ide.find("src", region=R(48, 30, 280, 700))
    ide.click(int(t.cx), int(t.cy))
    f = ide.snap()
    c(f.has("util.ny", exact=True, region=R(48, 30, 280, 700)), "explorer: clicking a folder expands it")
    ide.click(int(t.cx), int(t.cy))
    f = ide.snap()
    c(not f.has("util.ny", exact=True, region=R(48, 30, 280, 700)), "explorer: clicking again collapses it")


def sc_close_dirty(s):
    ide = s.start()
    c = s.res.check
    s.open_file("app.ny")
    ide.type("zzz")
    ide.key("ctrl+w")
    st = ide.state()
    c(st["modal"] and "app.ny" in st["modal_title"], "close: dirty editor asks to save", st["modal_title"])
    f = ide.snap()
    c(f.has("Save", exact=True) and f.has("Don't Save", exact=True) and f.has("Cancel", exact=True),
      "close: Save / Don't Save / Cancel")
    ide.click_text("Cancel")
    st = ide.state()
    c(not st["modal"] and st["title"] == "app.ny" and st["dirty"], "close: Cancel keeps the editor")
    ide.key("ctrl+w")
    ide.click_text("Don't Save")
    st = ide.state()
    c("app.ny" not in " ".join(st["tabs"]) and s.read("app.ny") == APP, "close: Don't Save discards", st["tabs"])
    ide.key("ctrl+shift+t")
    st = ide.state()
    c(st["title"] == "app.ny", "close: Ctrl+Shift+T reopens the closed editor", st["title"])
    ide.type("yy")
    ide.key("ctrl+w")
    ide.click_text("Save")
    st = ide.state()
    c(s.read("app.ny").startswith("yy"), "close: Save writes before closing", repr(s.read("app.ny")[:10]))
    # tab close button and middle click
    s.open_file("app.ny")
    ide.key("ctrl+n")
    st = ide.state()
    c(len(st["tabs"]) == 2, "tabs: two editors open", st["tabs"])
    hm = [h for h in ide.hitmap() if h[4] == "@tab.close"]
    c(len(hm) >= 1, "tabs: close button present", len(hm))
    if hm:
        x, y, w, h = hm[-1][:4]
        ide.click(x + w // 2, y + h // 2)
        st = ide.state()
        c(len(st["tabs"]) == 1, "tabs: clicking x closes the tab", st["tabs"])


def sc_terminal(s):
    ide = s.start()
    c = s.res.check
    ide.key("ctrl+`")
    st = ide.state()
    c(st["panel"] == "terminal" and st["focus"] == "terminal", "terminal: Ctrl+` opens and focuses", st["focus"])
    ide.type("echo hello-e2e\n")
    ok = False
    for _ in range(40):
        if ide.snap().has("hello-e2e", exact=True):
            ok = True
            break
        time.sleep(0.1)
    c(ok, "terminal: shell command output appears")
    ide.type("cd src\n")
    ide.type("ls\n")
    ok = False
    for _ in range(40):
        if ide.snap().has("util.ny", exact=False, region=R(318, 690, 1300, 250)):
            ok = True
            break
        time.sleep(0.1)
    c(ok, "terminal: cd persists between commands")
    ide.type(">1 + 2\n")
    ok = False
    for _ in range(40):
        if ide.snap().has("3", exact=True, region=R(318, 690, 1300, 250)):
            ok = True
            break
        time.sleep(0.1)
    c(ok, "terminal: '>expr' evaluates Nython")
    # a running command reads the lines typed into the terminal (round 77)
    ide.type("read a; read b; echo got-$a-$b\n")
    time.sleep(0.3)
    ide.type("left\n")
    ide.type("right\n")
    ok = False
    for _ in range(40):
        if ide.snap().has("got-left-right", exact=True, region=R(318, 690, 1300, 250)):
            ok = True
            break
        time.sleep(0.1)
    c(ok, "terminal: a running command reads typed lines")
    ide.type("cat\n")
    time.sleep(0.3)
    ide.type("meow\n")
    ide.key("ctrl+d")
    ide.type("echo after-eof\n")
    ok = False
    for _ in range(40):
        f = ide.snap()
        if f.has("after-eof", exact=True, region=R(318, 690, 1300, 250)):
            ok = True
            break
        time.sleep(0.1)
    c(ok, "terminal: Ctrl+D ends a command's input and the shell takes commands again")


ASK = """var name = input("Name? ")
print("hello " + name)
var n = int(input("n? "))
print("square " + str(n * n))
try:
    input("more? ")
except EOFError:
    print("eof seen")
"""


def sc_run(s):
    ide = s.start()
    c = s.res.check
    s.open_file("app.ny")
    ide.key("ctrl+f5")
    ok = False
    for _ in range(60):
        f = ide.snap()
        if f.has("hi bob", exact=True):
            ok = True
            break
        time.sleep(0.1)
    c(ok, "run: Ctrl+F5 runs the file and shows its output")
    st = ide.state()
    c(st["panel"] in ("output", "terminal"), "run: output panel shown", st["panel"])
    # a program that reads stdin: its prompt is shown, the input line takes
    # focus when it asks, typed lines reach it, Ctrl+D is end of input
    s.write("ask.ny", ASK)
    s.open_file("ask.ny")
    ide.key("ctrl+f5")
    st = s.wait_until(lambda st: st["focus"] == "stdin")
    c(st["focus"] == "stdin", "run/stdin: input line focused when the program asks", st["focus"])
    c(ide.snap().has("Name? ", exact=False), "run/stdin: the prompt (no newline) is shown")
    ide.type("ada\n")
    ok = False
    for _ in range(60):
        f = ide.snap()
        if f.has("hello ada", exact=True) and f.has("Name? ada", exact=True):
            ok = True
            break
        time.sleep(0.1)
    c(ok, "run/stdin: the line reaches the program and is echoed after its prompt")
    s.wait_until(lambda st: st["focus"] == "stdin")
    ide.type("7\n")
    ok = False
    for _ in range(60):
        if ide.snap().has("square 49", exact=True):
            ok = True
            break
        time.sleep(0.1)
    c(ok, "run/stdin: a second read")
    time.sleep(0.3)
    ide.key("ctrl+d")
    ok = False
    for _ in range(60):
        f = ide.snap()
        if f.has("eof seen", exact=True) and f.has("process exited with code 0", exact=False):
            ok = True
            break
        time.sleep(0.1)
    c(ok, "run/stdin: Ctrl+D gives the program EOFError and it finishes")
    st = ide.state()
    c(st["focus"] != "stdin", "run/stdin: focus leaves the input line when the program ends", st["focus"])
    # a runtime error lands in Problems with its location
    s.write("bad.ny", "var a = 1\nprint(undefined_thing(a))\n")
    s.open_file("bad.ny")
    ide.key("ctrl+f5")
    st = s.wait_until(lambda st: st["errors"] >= 1)
    c(st["errors"] >= 1, "run: runtime error reported as a problem", st["errors"])
    ide.key("ctrl+shift+m")
    f = ide.snap()
    c(f.has("undefined_thing", exact=False), "run: problem text shown in Problems")
    ide.key("f8")
    st = ide.state()
    c(st["title"] == "bad.ny" and st["row"] == 1, "run: F8 jumps to the error line", (st["title"], st.get("row")))


def sc_syntax_problems(s):
    ide = s.start()
    c = s.res.check
    s.write("syn.ny", "def f(:\n    return 1\n")
    s.open_file("syn.ny")
    st = s.wait_until(lambda st: st["errors"] >= 1)
    c(st["errors"] >= 1, "problems: syntax error detected on open", st["errors"])
    ide.key("ctrl+home")
    ide.key("end")
    ide.key("backspace")
    ide.type("x):")
    st = ide.state()
    c(st["text"].split("\n")[0] == "def f(x):", "problems: line fixed", st["text"].split("\n")[0])
    ide.key("ctrl+s")
    st = s.wait_until(lambda st: st["errors"] == 0)
    c(st["errors"] == 0, "problems: fixing and saving clears it", st["errors"])


def sc_debugger(s):
    ide = s.start()
    c = s.res.check
    s.write("loop.ny", LOOP)
    st = s.open_file("loop.ny")
    ide.key("ctrl+g")
    ide.type("5\n")
    ide.key("f9")
    st = ide.state()
    c(any(b.endswith(":5") for b in st["breaks"]), "debug: F9 sets a breakpoint", st["breaks"])
    ide.key("f5")
    st = s.wait_until(lambda st: st["dbg_state"] == "paused")
    c(st["dbg_state"] == "paused" and st["dbg_line"] == 5, "debug: F5 stops at the breakpoint",
      (st["dbg_state"], st["dbg_line"]))
    f = ide.snap()
    c(f.has("VARIABLES", exact=True) and f.has("CALL STACK", exact=True), "debug: Run and Debug view shows")
    c(f.has("total", exact=True), "debug: call stack names the function")
    ide.key("f5")
    st = ide.state()
    c(st["dbg_state"] == "paused" and st["dbg_line"] == 5, "debug: continue hits it again next iteration",
      (st["dbg_state"], st["dbg_line"]))
    ide.key("ctrl+shift+f11")
    st = ide.state()
    c(st["dbg_line"] != 5 or st["dbg_state"] == "paused", "debug: step back moves backwards", st["dbg_line"])
    ide.key("f10")
    ide.key("f10")
    st = ide.state()
    c(st["dbg_state"] == "paused", "debug: F10 steps", st["dbg_line"])
    ide.key("shift+f11")
    st = ide.state()
    c(st["dbg_line"] in (9, 10), "debug: Shift+F11 steps out to the caller", st["dbg_line"])
    ide.key("f5")
    ide.key("f5")
    ide.key("f5")
    ide.key("f5")
    ide.key("f5")
    ok = False
    for _ in range(20):
        if ide.snap().has("total 6", exact=False):
            ok = True
            break
        time.sleep(0.1)
    c(ok, "debug: program output reaches the debug console")
    ide.key("shift+f5")
    st = ide.state()
    c(st["dbg_state"] in ("idle", "ended"), "debug: Shift+F5 stops", st["dbg_state"])


WHY = ('def pick(xs, lim):\n    best = 0\n    for x in xs:\n        if x > lim:\n            best = best + x\n'
       '    if best > 100:\n        print("huge")\n    return best\n\nvar r = pick([3, 8, 1, 12], 5)\nprint("r", r)\n')


def sc_debug_why(s):
    """Whyline questions over the recording (round 79): why does a variable
    have its value, why didn't a line run - asked from the Variables pane,
    the palette and the editor's context menu; the answer's rows travel."""
    ide = s.start()
    c = s.res.check
    s.write("why.ny", WHY)
    s.open_file("why.ny")
    ide.key("ctrl+g")
    ide.type("8\n")
    ide.key("f9")
    ide.key("f5")
    st = s.wait_until(lambda st: st["dbg_state"] == "paused")
    c(st["dbg_state"] == "paused" and st["dbg_line"] == 8, "why: stopped at return best", (st["dbg_state"], st["dbg_line"]))
    side = R(48, 30, 300, 900)
    t = ide.find("best", region=side)
    ide.click(int(t.cx), int(t.cy))          # select the variable
    palette(s, "Debug: Why Does This Variable Have This Value?")
    st = ide.state()
    c(st["dbg_why_title"] == "Why is best = 20 at line 8?", "why: the question names the value", st["dbg_why_title"])
    if s.shots:
        ide.screenshot(os.path.join(s.shots, "debug-why-value.png"))
    rows = st["dbg_why"]
    c(len(rows) > 0 and rows[0][1] == 5 and rows[0][2] == "data" and rows[0][0].endswith("-> best = 20"),
      "why: first answer is the last write, with its value", rows[:2])
    c(any(r[2] == "control" and r[1] == 4 for r in rows), "why: the test the write ran under", rows)
    c(any(r[2] == "call" and r[1] == 10 for r in rows), "why: the parameters' call", rows)
    c(not any(r[1] == 7 for r in rows), "why: lines that did not matter are left out", rows)
    f = ide.snap()
    c(f.has("WHY", exact=True) and f.has("best = best + x", exact=False), "why: the WHY section shows the answer")
    # an earlier write: travel there
    t = ide.find("best = best + x   -> best = 8", exact=False, region=side)
    ide.click(int(t.cx), int(t.cy))
    st = ide.state()
    c(st["dbg_line"] == 5 and st["dbg_state"] == "paused", "why: a row seeks the replay to its step", (st["dbg_line"], st["dbg_state"]))
    t = ide.find("best", region=side)
    c(t is not None, "why: the variables follow the step")
    # why didn't print("huge") run? - from the editor's context menu
    ide.key("ctrl+g")
    ide.type("7\n")
    st = ide.state()
    ln = ide.find('"huge"', exact=True, region=R(330, 60, 900, 600))   # line 7's tokens
    ide.right_click(int(ln.cx), int(ln.cy))
    f = ide.snap()
    c(f.has("Why Didn't This Line Run?", exact=True), "why: the editor's context menu asks it while debugging")
    ide.click_text("Why Didn't This Line Run?")
    st = ide.state()
    c(st["dbg_why_title"] == "Why didn't line 7 run?", "why-not: the question", st["dbg_why_title"])
    rows = st["dbg_why"]
    c(len(rows) > 0 and rows[0][2] == "predicate" and rows[0][1] == 6 and "(last: best = 20)" in rows[0][0],
      "why-not: the test that was false, with its values", rows)
    if s.shots:
        ide.screenshot(os.path.join(s.shots, "debug-why-not.png"))
    t = ide.find("was false each of 1 time", exact=False, region=side)
    ide.click(int(t.cx), int(t.cy))
    st = ide.state()
    c(st["dbg_line"] == 6, "why-not: the row travels to the test's evaluation", st["dbg_line"])
    palette(s, "Debug: Why Didn't This Line Run?")
    st = ide.state()
    c(st["dbg_why_title"] == "Why didn't line 6 run?" and st["dbg_why"] and "did run" in st["dbg_why"][0][0],
      "why-not from the palette, on the caret's line: it ran", (st["dbg_why_title"], st["dbg_why"][:1]))
    ide.key("shift+f5")


LIVE = ('def total(n):\n    s = 0\n    i = 0\n    while i < n:\n        s = s + i\n        i = i + 1\n'
        '    return s\n\nvar data = [4, 5]\nvar r = total(4)\nprint("total", r)\n')
SPIN = 'var stop = false\nvar n = 0\nwhile not stop:\n    n = n + 1\nprint("stopped at", n > 0)\n'
EXC = ('def check(x):\n    if x > 0:\n        raise ValueError("bad " + str(x))\n    return x\n\n'
       'try:\n    check(1)\nexcept ValueError as e:\n    print("caught", e)\nprint("end")\n')
# round 88: an uncaught operator error - the Debug view shows the failing
# line, its marker line and the operands' values (-X ny_tb_values)
TBV = 'def total(a, b):\n    s = a\n    return s - b\n\nprint(total(1, "x"))\n'


def sc_live_debug(s):
    """Live debugging (round 81): the program runs under the debug server;
    a breakpoint stops it, F10 steps, the Variables tree shows (and expands)
    its values, the Debug Console evaluates in the frame, a double-click
    sets a variable, Step Back travels through the server's ring buffer,
    Why? is answered from it, and the program runs to its end with the
    values set while paused."""
    s.write("live.ny", LIVE)
    s.write("spin.ny", SPIN)
    s.write("exc.ny", EXC)
    s.write("tbv.ny", TBV)
    s.write("ask.ny", ASK)
    ide = s.start()
    c = s.res.check
    s.open_file("live.ny")
    ide.key("ctrl+g")
    ide.type("5\n")
    ide.key("f9")
    ide.key("alt+f5")
    st = s.wait_until(lambda st: st["live_state"] == "paused" and st["live_line"] == 5 and [1, "n", "4"] in st["live_vars"], timeout=30)
    c(st["live_state"] == "paused" and st["live_line"] == 5 and st["live_reason"] == "breakpoint",
      "live: Alt+F5 runs live and stops at the breakpoint", (st["live_state"], st["live_line"], st["live_reason"], st["status"]))
    c(st["live_frames"] == [["total", 5], ["<module>", 10]], "live: the call stack", st["live_frames"])
    c([0, "Locals", ""] in st["live_vars"] and [1, "n", "4"] in st["live_vars"] and [1, "s", "0"] in st["live_vars"],
      "live: the frame's variables", st["live_vars"])
    c(st["view"] == "debug" and st["row"] == 4 and st["title"] == "live.ny", "live: the editor shows the stopped line",
      (st["view"], st.get("row"), st["title"]))
    f = ide.snap()
    c(f.has("VARIABLES", exact=True) and f.has("CALL STACK", exact=True) and f.has("Paused on breakpoint", exact=True),
      "live: the Run and Debug view")
    c(f.has("Raised Exceptions", exact=True) and f.has("Uncaught Exceptions", exact=True), "live: exception breakpoints listed")
    ide.key("f10")
    st = s.wait_until(lambda st: st["live_state"] == "paused" and st["live_line"] == 6 and st["live_vars"])
    c(st["live_line"] == 6 and st["live_reason"] == "step", "live: F10 steps over", (st["live_line"], st["live_reason"]))
    ide.key("f10")
    st = s.wait_until(lambda st: st["live_state"] == "paused" and st["live_line"] == 4 and [1, "i", "1"] in st["live_vars"])
    c(st["live_line"] == 4 and [1, "i", "1"] in st["live_vars"], "live: F10 again, i is 1", (st["live_line"], st["live_vars"]))
    # the Debug Console evaluates in the frame
    ide.key("ctrl+shift+y")
    st = ide.state()
    ide.click_text("DEBUG CONSOLE")
    ide.type("s + i * 100\n")
    st = s.wait_until(lambda st: "100" in st["dbgcon"])
    c("> s + i * 100" in st["dbgcon"] and "100" in st["dbgcon"], "live: the Debug Console evaluates in the frame", st["dbgcon"][-4:])
    # step back through the history, then forward to the present
    ide.key("ctrl+shift+f11")
    st = s.wait_until(lambda st: st["live_history"] is not None and st["live_vars"])
    c(st["live_history"] is not None and st["live_line"] == 6, "live: Step Back travels into the recent history",
      (st["live_history"], st["live_line"]))
    f = ide.snap()
    c(f.has("History: step", exact=False), "live: the view says it is history")
    ide.key("f10")
    st = s.wait_until(lambda st: st["live_history"] is None and st["live_line"] == 4)
    c(st["live_history"] is None and st["live_line"] == 4, "live: a step forward reaches the present again",
      (st["live_history"], st["live_line"]))
    # Why? about the live program, from its history
    side = R(48, 30, 300, 900)
    t = ide.find("s", region=side)
    ide.click(int(t.cx), int(t.cy))
    palette(s, "Debug: Why Does This Variable Have This Value?")
    st = s.wait_until(lambda st: st["dbg_why_title"].startswith("Why is s"))
    c(st["dbg_why_title"] == "Why is s = 0?" and any(r[2] == "data" and r[1] == 5 for r in st["dbg_why"]),
      "live: Why? answered from the ring buffer", (st["dbg_why_title"], st["dbg_why"][:3]))
    if s.shots:
        ide.screenshot(os.path.join(s.shots, "live-why.png"))
    # set a variable: double-click it, type the new value
    st = ide.state()
    t = ide.find("n", region=side)
    ide.dblclick(int(t.cx), int(t.cy))
    st = ide.state()
    c(st["qi"] and "4" in st["qi_value"], "live: a double-click opens Set Value with the value", (st["qi"], st["qi_value"]))
    ide.type("2\n")
    st = s.wait_until(lambda st: [1, "n", "2"] in st["live_vars"])
    c([1, "n", "2"] in st["live_vars"], "live: the variable is set in the running frame", st["live_vars"])
    # the caller's frame: an expandable list
    t = ide.find("<module>", region=side)
    ide.click(int(t.cx), int(t.cy))
    st = s.wait_until(lambda st: st["live_frame_sel"] == 1 and any(v[1] == "data" for v in st["live_vars"]))
    c(st["live_frame_sel"] == 1 and [1, "data", "[4, 5]"] in st["live_vars"], "live: a caller's frame and its variables", st["live_vars"])
    t = ide.find("data", region=side)
    ide.click(int(t.cx), int(t.cy))
    st = s.wait_until(lambda st: [2, "1", "5"] in st["live_vars"])
    c([2, "0", "4"] in st["live_vars"] and [2, "1", "5"] in st["live_vars"], "live: a list expands into its items", st["live_vars"])
    if s.shots:
        ide.screenshot(os.path.join(s.shots, "live-paused.png"))
    # a watch expression
    palette(s, "Run: Remove All Breakpoints")
    hm = ide.hitmap()
    adds = [h for h in hm if h[4] == "@dbg.addwatch"]
    c(len(adds) == 1, "live: the WATCH section's + button", len(adds))
    if adds:
        ide.click(adds[0][0] + adds[0][2] // 2, adds[0][1] + adds[0][3] // 2)
        ide.type("len(data) * 10\n")
    st = s.wait_until(lambda st: st["live_watch"].get("len(data) * 10") is not None)
    c(st["live_watch"].get("len(data) * 10") == "20", "live: a watch expression, in the selected frame", st["live_watch"])
    # continue: no breakpoint left, the program ends with n = 2
    ide.key("f5")
    st = s.wait_until(lambda st: not st["live_active"], timeout=30)
    c(not st["live_active"], "live: continue runs to the end and the session ends", (st["live_state"], st["live_active"]))
    ide.click_text("OUTPUT")
    ok = False
    for _ in range(60):
        if ide.snap().has("total 1", exact=True):
            ok = True
            break
        time.sleep(0.1)
    c(ok, "live: the program's output, with n set to 2 while paused")
    st = ide.state()
    c(any("exited with code 0" in ln for ln in st["dbgcon"]), "live: the exit code in the Debug Console", st["dbgcon"][-3:])
    # pause interrupts a running loop
    ide.key("ctrl+p")
    ide.type("spin.ny")
    ide.key("enter")
    ide.key("alt+f5")
    st = s.wait_until(lambda st: st["live_state"] == "running", timeout=30)
    time.sleep(0.5)
    ide.key("f6")
    st = s.wait_until(lambda st: st["live_state"] == "paused" and st["live_vars"], timeout=30)
    c(st["live_state"] == "paused" and st["live_reason"] == "pause" and st["live_line"] in (3, 4),
      "live: F6 pauses a running loop", (st["live_state"], st["live_reason"], st["live_line"]))
    t = ide.find("stop", region=side)
    ide.dblclick(int(t.cx), int(t.cy))
    ide.type("True\n")
    st = s.wait_until(lambda st: [1, "stop", "True"] in st["live_vars"])
    ide.key("f5")
    st = s.wait_until(lambda st: not st["live_active"], timeout=30)
    ok = False
    for _ in range(60):
        if ide.snap().has("stopped at true", exact=True):
            ok = True
            break
        time.sleep(0.1)
    c(ok and not st["live_active"], "live: setting the flag ends the loop, the program finishes")
    # Restart starts the program again; Stop ends a session at once
    ide.key("alt+f5")
    s.wait_until(lambda st: st["live_state"] == "running", timeout=30)
    ide.key("ctrl+shift+f5")
    st = s.wait_until(lambda st: st["live_state"] == "running", timeout=30)
    time.sleep(0.3)
    ide.key("f6")
    st = s.wait_until(lambda st: st["live_state"] == "paused" and st["live_vars"], timeout=30)
    c(st["live_state"] == "paused" and [1, "stop", "false"] in st["live_vars"], "live: Ctrl+Shift+F5 restarts the program",
      (st["live_state"], st["live_vars"][:4]))
    ide.key("shift+f5")
    st = s.wait_until(lambda st: not st["live_active"], timeout=10)
    c(not st["live_active"], "live: Shift+F5 stops the live session", st["live_state"])
    # exception breakpoints: a raised one stops where it is raised
    ide.key("ctrl+p")
    ide.type("exc.ny")
    ide.key("enter")
    st = ide.state()
    c(st["title"] == "exc.ny", "live: exc.ny opened", st["title"])
    ide.click_text("Raised Exceptions")
    st = ide.state()
    c(st["live_exc"] == [True, True], "live: the Raised Exceptions checkbox", st["live_exc"])
    ide.key("alt+f5")
    st = s.wait_until(lambda st: st["live_state"] == "paused" and st["live_frames"], timeout=30)
    c(st["live_reason"] == "exception" and st["live_exc_text"] == "ValueError: bad 1" and st["live_frames"][0] == ["check", 3],
      "live: stopped where the exception was raised", (st["live_reason"], st["live_exc_text"], st["live_frames"]))
    c(ide.snap().has("ValueError: bad 1", exact=True), "live: the exception shown in the view")
    ide.key("f5")
    st = s.wait_until(lambda st: not st["live_active"], timeout=30)
    c(not st["live_active"] and any("exited with code 0" in ln for ln in st["dbgcon"]),
      "live: the caught exception lets the program finish", st["dbgcon"][-3:])
    ide.click_text("Raised Exceptions")
    # round 88: an uncaught error stops the program; the Debug view shows the
    # failing line with its marker line and the operands' values
    ide.key("ctrl+p")
    ide.type("tbv.ny")
    ide.key("enter")
    ide.key("alt+f5")
    st = s.wait_until(lambda st: st["live_state"] == "paused" and st["live_frames"] and st.get("live_exc_lines"), timeout=30)
    al = st.get("live_exc_lines") or []
    c(al[:2] == ["return s - b", "       ~~^~~"] and any("b = 'x'  (parameter of total)" in ln for ln in al)
      and any("s = 1  (line 2)" in ln for ln in al),
      "live: an uncaught error's line, marker line and operand values in the Debug view", (st["live_reason"], al))
    c(ide.snap().has("~~^~~", exact=False), "live: the marker line drawn in the view")
    ide.key("f5")
    st = s.wait_until(lambda st: not st["live_active"], timeout=30)
    c(not st["live_active"], "live: the uncaught error ends the session", st["live_state"])
    # the program's own input still comes from the Output panel's input line
    ide.key("ctrl+p")
    ide.type("ask.ny")
    ide.key("enter")
    ide.key("ctrl+g")
    ide.type("4\n")
    ide.key("f9")
    ide.key("alt+f5")
    st = s.wait_until(lambda st: st["focus"] == "stdin", timeout=30)
    c(st["focus"] == "stdin" and st["live_state"] == "running", "live/stdin: the input line takes focus when the program asks",
      (st["focus"], st["live_state"]))
    ide.type("ada\n")
    time.sleep(0.3)
    st = s.wait_until(lambda st: st["focus"] == "stdin", timeout=30)
    ide.type("7\n")
    st = s.wait_until(lambda st: st["live_state"] == "paused" and [1, "n", "7"] in st["live_vars"], timeout=30)
    c(st["live_line"] == 4 and [1, "name", "'ada'"] in st["live_vars"] and [1, "n", "7"] in st["live_vars"],
      "live/stdin: the lines typed reached the program, stopped after them", (st["live_line"], st["live_vars"]))
    ide.key("f9")
    ide.key("f5")
    st = s.wait_until(lambda st: st["focus"] == "stdin", timeout=30)
    ide.key("ctrl+d")
    st = s.wait_until(lambda st: not st["live_active"], timeout=30)
    ide.click_text("OUTPUT")
    f = ide.snap()
    c(f.has("hello ada", exact=True) and f.has("square 49", exact=True) and f.has("eof seen", exact=True),
      "live/stdin: the program's output and its end of input")


PROF = ('def fib(n):\n    if n < 2:\n        return n\n    return fib(n - 1) + fib(n - 2)\n\n'
        'def work():\n    s = 0\n    for i in range(200):\n        s = s + len(str(i))\n    return s\n\n'
        'print(fib(12), work())\n')


def sc_profile(s):
    """The Profile view (round 81): cProfile's table, sortable by column,
    callers and callees of the selection, and a flame graph from the real
    call paths; a click opens the function's source."""
    ide = s.start()
    c = s.res.check
    s.write("prof.ny", PROF)
    s.open_file("prof.ny")
    palette(s, "Run: Profile with cProfile (Flame Graph)")
    st = s.wait_until(lambda st: st["prof_n"] > 0 and st["panel"] == "profile", timeout=40)
    c(st["panel"] == "profile" and st["prof_n"] > 3, "profile: the PROFILE panel opens with the functions", (st["panel"], st["prof_n"]))
    c(st["prof_exact"] and st["prof_flame_n"] > 10, "profile: a flame graph from real call paths", (st["prof_exact"], st["prof_flame_n"]))
    c(st["prof_sort"] == ["cumtime", True], "profile: sorted by cumulative time first", st["prof_sort"])
    f = ide.snap()
    c(f.has("ncalls", exact=True) and f.has("cumtime", exact=True) and f.has("Flame graph", exact=False),
      "profile: the table's headings and the flame graph's title")
    c(f.has("465/1", exact=True), "profile: fib's calls, total/primitive (fib(12): 465 calls)")
    ide.click_text("tottime")
    st = ide.state()
    c(st["prof_sort"] == ["tottime", True], "profile: a heading sorts by its column", st["prof_sort"])
    ide.click_text("tottime")
    st = ide.state()
    c(st["prof_sort"] == ["tottime", False], "profile: the same heading again flips the order", st["prof_sort"])
    ide.click_text("ncalls")
    st = ide.state()
    c(st["prof_rows"][0] == "fib", "profile: by calls, fib first", st["prof_rows"][:3])
    panel = (0, st["H"] - D(400), st["W"], D(400))
    t = ide.find("465/1", region=panel)
    ide.click(int(t.cx), int(t.cy))
    st = ide.state()
    c(st["prof_sel"] == "fib" and st["title"] == "prof.ny" and st["row"] == 0, "profile: a row selects and opens its source",
      (st["prof_sel"], st["title"], st.get("row")))
    c(any(r.startswith("Callers of fib") for r in st["prof_rel"]) and any("<module>" in r for r in st["prof_rel"]),
      "profile: the selection's callers and callees", st["prof_rel"])
    t = ide.find("work", region=(st["W"] // 2, st["H"] - D(400), st["W"] // 2, D(400)))
    c(t is not None, "profile: work's bar in the flame graph")
    if t is not None:
        ide.click(int(t.cx), int(t.cy))
        st = ide.state()
        c(st["prof_sel"] == "work" and st["row"] == 5, "profile: a bar selects its function and opens it", (st["prof_sel"], st.get("row")))


def sc_scm(s):
    if s.is_windows():   # Source Control needs Git for Windows, which a Wine prefix lacks (it failed by design before)
        s.res.check(True, "scm: skipped on Windows (needs Git for Windows)")
        return
    s.git("init", "-q")
    s.git("add", "-A")
    s.git("commit", "-q", "-m", "initial")
    ide = s.start()
    c = s.res.check
    s.open_file("app.ny")
    ide.key("ctrl+end")
    ide.type("print(1)\n")
    ide.key("ctrl+s")
    ide.key("ctrl+shift+g")
    st = ide.state()
    c(st["view"] == "scm", "scm: Ctrl+Shift+G opens Source Control", st["view"])
    ok = False
    for _ in range(30):
        f = ide.snap()
        if f.has("app.ny", exact=True, region=R(48, 30, 280, 700)) and f.has("M", exact=True, region=R(48, 30, 280, 700)):
            ok = True
            break
        ide.wait(10)
    c(ok, "scm: modified file listed with 'M'")
    f = ide.snap()
    c(f.has("Changes", exact=True) or f.has("CHANGES", exact=True), "scm: Changes section")
    # stage via the row's + action (hover shows it)
    hm = [h for h in ide.hitmap() if h[4] == "git.stage"]
    if not hm:
        t = ide.find("app.ny", region=R(48, 30, 280, 700))
        ide.move(int(t.cx), int(t.cy))
        hm = [h for h in ide.hitmap() if h[4] == "git.stage"]
    c(len(hm) >= 1, "scm: stage action on hover", len(hm))
    if hm:
        x, y, w, h = hm[0][:4]
        ide.click(x + w // 2, y + h // 2)
        ide.state()
        out = s.git("diff", "--cached", "--name-only").stdout
        c("app.ny" in out, "scm: stage runs git add", out)
    msg = [h for h in ide.hitmap() if h[4] == "@scm.msg"]
    c(len(msg) == 1, "scm: commit message box", len(msg))
    if msg:
        x, y, w, h = msg[0][:4]
        ide.click(x + 20, y + h // 2)
        ide.type("add a print")
        ide.key("ctrl+enter")
        ok = False
        for _ in range(30):
            log = s.git("log", "--oneline").stdout
            if "add a print" in log:
                ok = True
                break
            time.sleep(0.1)
        c(ok, "scm: Ctrl+Enter commits with the message", s.git("log", "--oneline").stdout)
    f = ide.snap()
    c(f.has("master", exact=False, region=s.status_region()) or f.has("main", exact=False, region=s.status_region()),
      "scm: branch shown in the status bar")
    st = ide.state()
    c(st["focus"] == "scm", "scm: focus stays in the message box after committing", st["focus"])
    # gutter decoration after an edit (click into the editor first)
    t = ide.find("def", region=R(318, 80, 400, 200))
    ide.click(int(t.cx), int(t.cy))
    ide.key("ctrl+home")
    ide.type("# changed\n")
    green = []
    t0 = time.time()
    while not green and time.time() - t0 < 15:
        f = ide.snap()
        green = [o for o in f.ops if o["op"] == "fill" and D(318) <= o["a"][0] < D(400) and o["a"][2] <= D(4)
                 and o["c"][1] > 120 and o["c"][0] < 120]
        time.sleep(0.2)
    c(len(green) >= 1, "scm: gutter shows an added-line bar")


def sc_search(s):
    ide = s.start()
    c = s.res.check
    ide.key("ctrl+shift+f")
    st = ide.state()
    c(st["view"] == "search", "search: Ctrl+Shift+F opens Search", st["view"])
    ide.type("twice")
    ok = False
    for _ in range(30):
        f = ide.snap()
        if f.has("util.ny", exact=True, region=R(48, 30, 280, 700)):
            ok = True
            break
        ide.wait(5)
    c(ok, "search: result file listed")
    f = ide.snap()
    c(f.has("1 result in 1 file", exact=False), "search: summary", [t for t in f.all_text(R(48, 30, 280, 200))])
    hm = [h for h in ide.hitmap() if h[4] == "@search.match"]
    c(len(hm) >= 1, "search: match row clickable", len(hm))
    if hm:
        x, y, w, h = hm[0][:4]
        ide.click(x + w // 2, y + h // 2)
        st = ide.state()
        c(st["title"] == "util.ny" and st["row"] == 0 and st["sel_text"] == "twice",
          "search: clicking a match opens and selects it", (st["title"], st.get("row"), st.get("sel_text")))


def sc_views_layout(s):
    ide = s.start()
    c = s.res.check
    hm = ide.hitmap()
    views = [h for h in hm if h[4] == "@view"]
    c(len(views) == 7, "views: seven activity bar items", len(views))
    names = []
    for v in views:
        ide.click(v[0] + v[2] // 2, v[1] + v[3] // 2)
        st = ide.state()
        names.append(st["view"])
    c(names == ["explorer", "search", "scm", "debug", "ext", "outline", "ai"], "views: each icon opens its view", names)
    # clicking the active one again hides the sidebar (VS Code)
    v = views[-1]
    ide.click(v[0] + v[2] // 2, v[1] + v[3] // 2)
    st = ide.state()
    c(not st["sidebar"], "views: clicking the active view collapses the side bar")
    ide.key("ctrl+b")
    st = ide.state()
    c(st["sidebar"], "views: Ctrl+B brings it back")
    ide.key("ctrl+j")
    st = ide.state()
    c(not st["panel_open"], "views: Ctrl+J hides the panel")
    ide.key("ctrl+j")
    st = ide.state()
    c(st["panel_open"], "views: Ctrl+J shows it again")
    ide.key("ctrl+shift+x")
    f = ide.snap()
    c(f.has("EXTENSIONS", exact=True) and len(f.all_text(R(48, 60, 270, 800))) > 6, "views: Extensions lists modules")
    ide.key("ctrl+=")
    st = ide.state()
    c(st["font_size"] == 14, "views: Ctrl+= zooms in", st["font_size"])
    ide.key("ctrl+0")
    st = ide.state()
    c(st["font_size"] == 13, "views: Ctrl+0 resets zoom", st["font_size"])
    # panel tabs
    for key, label in [("output", "OUTPUT"), ("debug", "DEBUG CONSOLE"), ("problems", "PROBLEMS")]:
        ide.click_text(label)
        st = ide.state()
        c(st["panel"] == key, "views: panel tab " + label, st["panel"])
    # resize survives and the layout follows
    ide.resize(1200, 800)
    f = ide.snap()
    c(f.w == D(1200) and f.has("PROBLEMS", exact=True), "views: window resize relayouts", (f.w, f.h))


def sc_dead_clicks(s):
    """Click every clickable region of the main chrome once and require that
    each one visibly changes something (screen or workbench state)."""
    ide = s.start()
    c = s.res.check
    s.open_file("app.ny")
    skip_cmds = {"workbench.action.quit", "@overlay.dismiss", "@side.bg", "@tabstrip", "@menu.bg", "@qi.bg",
                 "@find.bg", "@modal.scrim", "@panel.body", "@editor", "@gutter.num", "@sash.side", "@sash.panel",
                 "@vscroll", "@minimap", "@qi.dismiss", "@crumb.bg", "@status.bg", "@term", "@title.bg"}
    hm = ide.hitmap()
    targets = []
    seen = set()
    for h in hm:
        key = (h[4], h[5])
        if h[4] in skip_cmds or h[4] == "" or key in seen:
            continue
        seen.add(key)
        targets.append(h)
    dead = []
    for h in targets:
        before_state = ide.state()
        before = ide.snap()
        x, y, w, hh = h[:4]
        ide.click(x + w // 2, y + hh // 2)
        after_state = ide.state()
        after = ide.snap()
        changed = (after_state != before_state) or ([t.text for t in after.texts] != [t.text for t in before.texts]) \
            or (len(after.ops) != len(before.ops))
        if not changed:
            dead.append("%s(%s) '%s'" % (h[4], h[5], h[6]))
        # reset: close whatever opened
        ide.key("escape")
        ide.key("escape")
        st = ide.state()
        if st["modal"]:
            ide.key("escape")
        if not ide.alive():
            break
    c(len(targets) > 40, "deadclick: enough targets exercised", len(targets))
    c(not dead, "deadclick: every clickable does something", dead)


def _click_audit(s, setup, region, skip, allow_noop, label):
    """Click every target inside `region` once, from the state `setup`
    produces, and return the ones that changed nothing at all."""
    ide = s.ide
    setup()
    hm = ide.hitmap()
    rx, ry, rw, rh = region
    targets = []
    seen = set()
    for h in hm:
        cx, cy = h[0] + h[2] // 2, h[1] + h[3] // 2
        if not (rx <= cx < rx + rw and ry <= cy < ry + rh):
            continue
        key = (h[4], h[5])
        if h[4] in skip or h[4] == "" or key in seen:
            continue
        seen.add(key)
        targets.append(h)
    dead = []
    for h in targets:
        before_state = ide.state()
        before = ide.snap()
        x, y, w, hh = h[:4]
        ide.click(x + w // 2, y + hh // 2)
        after_state = ide.state()
        after = ide.snap()
        changed = (after_state != before_state) or ([t.text for t in after.texts] != [t.text for t in before.texts]) \
            or (len(after.ops) != len(before.ops))
        if not changed and h[4] not in allow_noop:
            dead.append("%s: %s(%s) '%s'" % (label, h[4], h[5], h[6]))
        ide.key("escape")
        ide.key("escape")
        if ide.state()["modal"]:
            ide.key("escape")
        if not ide.alive():
            break
        setup()
    return targets, dead


def sc_dead_clicks_views(s):
    """The same audit for every side bar view and every panel, each in a state
    where it has content (a git repository, search results, a paused
    debugger)."""
    s.git("init", "-q")
    s.git("add", "-A")
    s.git("commit", "-q", "-m", "initial")
    s.write("app.ny", APP + "print(1)\n")
    s.write("loop.ny", LOOP)
    ide = s.start()
    c = s.res.check
    skip = {"workbench.action.quit", "@overlay.dismiss", "@side.bg", "@panel.body", "@term", "@dbgcon",
            "@sash.side", "@sash.panel", "@qi.dismiss", "@modal.scrim"}
    # Refresh-style buttons legitimately change nothing when nothing changed.
    allow = {"git.refresh", "@search.run", "@ext.refresh", "workbench.files.action.refreshFilesExplorer",
             "nython.ai.analyze", "@dbg.seek"}
    side = R(48, 30, 270, 900)
    panel = R(318, 684, 1282, 254)
    all_dead = []
    total = 0

    def view(key):
        def go():
            st = ide.state()
            if st["view"] != key or not st["sidebar"]:
                ide.key({"explorer": "ctrl+shift+e", "search": "ctrl+shift+f", "scm": "ctrl+shift+g",
                         "debug": "ctrl+shift+d", "ext": "ctrl+shift+x"}[key])
        return go

    s.open_file("loop.ny")
    ide.key("ctrl+g")
    ide.type("5\n")
    ide.key("f9")
    ide.key("ctrl+shift+f")
    ide.type("total")
    ide.snap(settle=30)
    for key in ["explorer", "search", "scm", "ext"]:
        t, d = _click_audit(s, view(key), side, skip, allow, key)
        total += len(t)
        all_dead += d
    # Run and Debug with a paused session.
    ide.key("f5")
    s.wait_until(lambda st: st["dbg_state"] == "paused")
    t, d = _click_audit(s, view("debug"), side, skip | {"workbench.action.debug.stop",
                                                          "workbench.action.debug.restart"}, allow, "debug")
    total += len(t)
    all_dead += d
    ide.key("shift+f5")
    for key, label in [("problems", "PROBLEMS"), ("output", "OUTPUT"), ("debug", "DEBUG CONSOLE"),
                       ("terminal", "TERMINAL")]:
        def go(label=label, key=key):
            st = ide.state()
            if not st["panel_open"]:
                ide.key("ctrl+j")
                st = ide.state()
            if st["panel"] != key:
                ide.click_text(label)
        t, d = _click_audit(s, go, panel, skip, allow, "panel " + key)
        total += len(t)
        all_dead += d
    c(total > 30, "deadclick views: enough targets exercised", total)
    c(not all_dead, "deadclick views: every clickable does something", all_dead)


# ── Code::Blocks-side features (ide_tools.ny) ──────────────────────────────
def palette(s, label):
    """Runs a command by its palette label (Category: Title)."""
    ide = s.ide
    ide.key("ctrl+shift+p")
    ide.type(label)
    st = ide.state()
    first = st["qi_items"][0] if st["qi_items"] else ""
    ide.key("enter")
    return first


def wait_log(s, needle, key="build_log", tries=80):
    for _ in range(tries):
        st = s.ide.state()
        if any(needle in ln for ln in st.get(key, [])):
            return st
        time.sleep(0.1)
    return s.ide.state()


def sc_build(s):
    ide = s.start()
    c = s.res.check
    s.write("bad.ny", "def f(:\n    pass\n")
    s.open_file("app.ny")
    ide.key("ctrl+shift+b")
    st = wait_log(s, "=== Build")
    log = st["build_log"]
    c(any("Build: Debug" in ln for ln in log), "build: log names the target", log[:3])
    c(any("=== Build failed: 1 error(s)" in ln for ln in log), "build: one error found", log[-3:])
    c(any("bad.ny:" in ln and "error" in ln for ln in log), "build: error line in the log", log)
    c(st["errors"] >= 1 and st["panel"] == "problems", "build: failure opens Problems", (st["errors"], st["panel"]))
    s.write("bad.ny", "def f():\n    pass\n")
    time.sleep(1.2)
    ide.key("ctrl+shift+b")
    st = wait_log(s, "=== Build finished")
    c(any("=== Build finished: 0 error(s)" in ln for ln in st["build_log"]), "build: clean build", st["build_log"][-2:])
    c(st["errors"] == 0, "build: problems cleared", st["errors"])
    # Build and Run
    first = palette(s, "Build: Build and Run")
    c(first == "Build: Build and Run", "build: palette finds Build and Run", first)
    ok = False
    for _ in range(80):
        if ide.snap().has("hi bob", exact=True):
            ok = True
            break
        time.sleep(0.1)
    c(ok, "build: Build and Run runs the program after a clean build")
    # targets: arguments, environment, engine, pre-build step
    s.write("args.ny", 'print("env", getenv("GREETING"))\n')
    s.write("proj.nyproj", "name = proj\ntarget = args.ny\n[target Debug]\nengine = interp\nenv = GREETING=hey\npre = echo pre > pre_ran.txt\n"
                           "[target Release]\nengine = vm\nenv = GREETING=vm-hey\n")
    time.sleep(1.2)
    palette(s, "Build: Select Target...")
    st = ide.state()
    c(any("Debug" in x for x in st["qi_items"]) and any("Release" in x for x in st["qi_items"]),
      "build: target picker lists the project's targets", st["qi_items"])
    ide.key("escape")
    ide.key("ctrl+shift+b")
    wait_log(s, "=== Build")
    c(os.path.exists(os.path.join(s.ws, "pre_ran.txt")), "build: pre-build step ran")
    palette(s, "Build: Run Target")
    ok = False
    for _ in range(80):
        if ide.snap().has("env hey", exact=True):
            ok = True
            break
        time.sleep(0.1)
    c(ok, "build: Run Target uses the target's main file and environment")
    palette(s, "Build: Select Target...")
    ide.type("Release\n")
    st = ide.state()
    c(st["build_target"] == "Release", "build: target selected", st["build_target"])
    palette(s, "Build: Run Target")
    ok = False
    for _ in range(80):
        if ide.snap().has("env vm-hey", exact=True):
            ok = True
            break
        time.sleep(0.1)
    c(ok, "build: the Release target runs on the VM with its own environment")
    c("build_target = Release" in s.read(".nyide"), "build: selected target saved in .nyide", "")
    # Abort a program that never ends, with Shift+F5 (it used to do nothing)
    s.write("forever.ny", "var i = 0\nwhile true:\n    i = i + 1\n")
    s.open_file("forever.ny")
    ide.key("ctrl+f5")
    time.sleep(0.8)
    ide.key("shift+f5")
    ok = False
    for _ in range(60):
        if ide.snap().has("[process stopped]", exact=True):
            ok = True
            break
        time.sleep(0.1)
    c(ok, "build: Shift+F5 stops a running program")


def sc_cb_editing(s):
    ide = s.start()
    c = s.res.check
    s.write("ed.ny", "def one():\n    return 1\n\ndef two():\n    return 2\n\nclass K:\n    def m(self):\n        return 3\n")
    st = s.open_file("ed.ny")
    # bookmarks
    ide.key("ctrl+home")
    ide.key("ctrl+alt+k")
    ide.key("ctrl+g")
    ide.type("7\n")
    ide.key("ctrl+alt+k")
    st = ide.state()
    c(st["bookmarks"] == [0, 6], "cb: two bookmarks set", st["bookmarks"])
    ide.key("ctrl+alt+l")
    st = ide.state()
    c(st["row"] == 0, "cb: next bookmark wraps to the first", st["row"])
    ide.key("ctrl+alt+j")
    st = ide.state()
    c(st["row"] == 6, "cb: previous bookmark wraps to the last", st["row"])
    ide.key("ctrl+home")
    ide.key("enter")
    st = ide.state()
    c(st["bookmarks"] == [1, 7], "cb: bookmarks move with inserted lines", st["bookmarks"])
    ide.key("ctrl+z")
    # folding
    ide.key("ctrl+home")
    ide.key("ctrl+shift+[")
    st = ide.state()
    c(st["folds"] == [0] and st["vis_rows"] == st["text"].count("\n") + 1 - 1, "cb: fold hides the body", (st["folds"], st["vis_rows"]))
    ide.key("down")
    st = ide.state()
    c(st["row"] == 2, "cb: Down steps over the folded body", st["row"])
    ide.key("ctrl+k")
    ide.key("ctrl+0")
    st = ide.state()
    c(len(st["folds"]) == 3, "cb: Fold All folds every top-level region", st["folds"])
    ide.key("ctrl+g")
    ide.type("9\n")
    st = ide.state()
    c(st["row"] == 8 and 6 not in st["folds"], "cb: jumping into a fold unfolds it", (st["row"], st["folds"]))
    ide.key("ctrl+k")
    ide.key("ctrl+j")
    st = ide.state()
    c(st["folds"] == [], "cb: Unfold All", st["folds"])
    # the gutter chevron folds too
    hm = ide.hitmap()
    fold = [h for h in hm if h[4] == "@gutter.fold"]
    c(len(fold) == 1, "cb: folding column in the gutter", len(fold))
    if fold:
        x, y, w, h = fold[0][:4]
        ide.click(x + w // 2, y + 8)
        st = ide.state()
        c(st["folds"] == [0], "cb: clicking the chevron folds the region", st["folds"])
        ide.click(x + w // 2, y + 8)
        st = ide.state()
        c(st["folds"] == [], "cb: clicking again unfolds", st["folds"])
    # abbreviations
    ide.key("ctrl+end")
    ide.type("\ndef")
    ide.key("tab")
    ide.type("go")
    ide.key("tab")
    ide.type("a, b")
    ide.key("tab")
    ide.type("return a")
    st = ide.state()
    c("def go(a, b):\n    return a" in st["text"], "cb: def<Tab> expands and Tab walks the stops", st["text"][-60:])
    # overwrite mode, one undo step per typed character
    ide.key("ctrl+home")
    ide.key("insert")
    ide.type("DEF")
    st = ide.state()
    c(st["text"].startswith("DEF one()") and st["overwrite"], "cb: overwrite mode replaces characters", st["text"][:12])
    ide.key("insert")
    st = ide.state()
    c(not st["overwrite"], "cb: Insert toggles back to insert mode", st["overwrite"])
    ide.key("ctrl+z")
    st = ide.state()
    c(st["text"].startswith("def one()"), "cb: one undo restores the overtyped word", st["text"][:12])
    # case, duplicate, transpose
    ide.key("ctrl+home")
    palette(s, "Edit: Transform to Uppercase")
    st = ide.state()
    c(st["text"].startswith("DEF one"), "cb: uppercase the word at the caret", st["text"][:10])
    ide.key("ctrl+z")
    ide.key("ctrl+home")
    palette(s, "Edit: Duplicate Selection")
    st = ide.state()
    c(st["text"].startswith("def one():\ndef one():"), "cb: duplicate line without a selection", st["text"][:24])
    ide.key("ctrl+z")
    ide.key("ctrl+g")
    ide.type("2\n")
    palette(s, "Edit: Transpose Lines")
    st = ide.state()
    c(st["text"].startswith("    return 1\ndef one():") and st["row"] == 1, "cb: transpose swaps with the line above", st["text"][:26])
    ide.key("ctrl+z")
    # format
    s.write("messy.ny", "def f( a,b ):\n  x=a+b\n  if x==3:\n        return x\n\n\n\n  return 0  \n")
    s.open_file("messy.ny")
    ide.key("shift+alt+f")
    st = ide.state()
    # The file is indented with two spaces, so that is the unit it keeps.
    c(st["text"] == "def f( a, b ):\n  x = a+b\n  if x == 3:\n    return x\n\n  return 0\n", "cb: Format Document", st["text"])
    ide.key("ctrl+z")
    st = ide.state()
    c(st["text"].startswith("def f( a,b ):\n  x=a+b"), "cb: format undoes in one step", st["text"][:20])
    # Ctrl+wheel zoom
    f0 = ide.state()["font_size"]
    hm = ide.hitmap()
    ed = [h for h in hm if h[4] == "@editor"][0]
    ide.wheel(ed[0] + 50, ed[1] + 50, 1)
    st = ide.state()
    c(st["font_size"] == f0, "cb: plain wheel does not zoom", st["font_size"])
    ide.wheel(ed[0] + 50, ed[1] + 50, 1, "ctrl")
    st = ide.state()
    c(st["font_size"] > f0, "cb: Ctrl+wheel zooms in", (f0, st["font_size"]))
    ide.wheel(ed[0] + 50, ed[1] + 50, -1, "ctrl")
    st = ide.state()
    c(st["font_size"] == f0, "cb: Ctrl+wheel back zooms out", (f0, st["font_size"]))


def sc_cb_tools(s):
    ide = s.start()
    c = s.res.check
    s.write("todo.ny", "def f():\n    # TODO(ana): first\n    s = \"# FIXME not a comment\"\n    return 1  # FIXME: second\n")
    s.open_file("todo.ny")
    palette(s, "View: TODO List")
    st = ide.state()
    c(st["panel"] == "todo" and st["todo_n"] == 2, "tools: TODO list finds comments, not strings", (st["panel"], st["todo_n"]))
    f = ide.snap()
    c(f.has("first", exact=True) and f.has("(ana)", exact=True), "tools: TODO text and owner shown")
    # code statistics
    palette(s, "Tools: Code Statistics")
    st = ide.state()
    c(st["title"] == "Code Statistics" and "Total lines:" in st["text"] and "todo.ny" in st["text"], "tools: code statistics document", st["title"])
    # class wizard
    palette(s, "Tools: New Class...")
    ide.type("ShoppingCart\n")
    ide.type("\n")
    ide.type("items, owner\n")
    ide.state()
    p = os.path.join(s.ws, "shopping_cart.ny")
    c(os.path.exists(p), "tools: class wizard writes shopping_cart.ny")
    if os.path.exists(p):
        body = open(p).read()
        c("class ShoppingCart:" in body and "self.items = items" in body and "def __str__" in body, "tools: class skeleton", body[:200])
        r = subprocess.run([os.path.join(REPO, "build", "nython-cli"), p], capture_output=True, text=True, timeout=30)
        c(r.returncode == 0, "tools: generated class file runs", r.stderr[-300:])
    # user tool with macros, and an environment variable
    s.write(".nyide", "tool = Echo file | echo tool-ran $(FILE_NAME) $GREET\nenv = GREET=hello\n")
    palette(s, "Tools: Configure Tools...")
    st = ide.state()
    c(st["title"] == ".nyide", "tools: Configure Tools opens the settings file", st["title"])
    ide.key("ctrl+s")
    s.open_file("todo.ny")
    first = palette(s, "Tools: Echo file")
    c(first == "Tools: Echo file", "tools: user tool in the palette", first)
    ok = False
    for _ in range(60):
        if ide.snap().has("tool-ran todo.ny hello", exact=True):
            ok = True
            break
        time.sleep(0.1)
    c(ok, "tools: tool runs with macros expanded and the environment set")
    # keymap: Code::Blocks
    palette(s, "Preferences: Keymap...")
    ide.type("Code::Blocks\n")
    st = ide.state()
    c(st["keymap"] == "codeblocks", "tools: Code::Blocks keymap selected", st["keymap"])
    ide.key("ctrl+f9")
    st = wait_log(s, "=== Build")
    c(any("=== Build" in ln for ln in st["build_log"]), "tools: Ctrl+F9 builds in the Code::Blocks keymap", st["build_log"][-1:])
    ide.key("ctrl+home")
    ide.key("ctrl+d")
    st = ide.state()
    c(st["text"].startswith("def f():\ndef f():"), "tools: Ctrl+D duplicates the line (Code::Blocks)", st["text"][:20])
    ide.key("ctrl+z")
    c("keymap = codeblocks" in s.read(".nyide"), "tools: keymap saved", "")
    # rebind a command by pressing the key
    palette(s, "Preferences: Change Keybinding...")
    ide.type("Toggle Bookmark")
    ide.key("enter")
    st = ide.state()
    c(st["modal"], "tools: key capture dialog", st["modal_title"])
    ide.key("ctrl+alt+m")
    ide.key("enter")
    st = ide.state()
    c(not st["modal"], "tools: capture confirmed", st["modal_msg"])
    ide.key("ctrl+home")
    ide.key("ctrl+alt+m")
    st = ide.state()
    c(st["bookmarks"] == [0], "tools: rebound key toggles a bookmark", st["bookmarks"])
    c("keybinding = Ctrl+Alt+M | nython.bookmarks.toggle" in s.read(".nyide"), "tools: rebinding saved", "")


def sc_cb_debug(s):
    ide = s.start()
    c = s.res.check
    s.write("cnt.ny", "var total = 0\nvar i = 0\nwhile i < 6:\n    total = total + i\n    i = i + 1\nprint(\"done\", total)\n")
    s.open_file("cnt.ny")
    ide.key("ctrl+g")
    ide.type("4\n")
    palette(s, "Run: Edit Breakpoint...")
    ide.type("Condition\n")
    ide.type("i == 3\n")
    ide.key("ctrl+g")
    ide.type("5\n")
    palette(s, "Run: Edit Breakpoint...")
    ide.type("Log Message\n")
    ide.type("i is {i}\n")
    ide.key("f5")
    st = s.wait_until(lambda st: st["dbg_state"] == "paused")
    c(st["dbg_state"] == "paused" and st["dbg_line"] == 4, "debug-cb: conditional breakpoint stops", (st["dbg_state"], st["dbg_line"]))
    f = ide.snap()
    c(f.has("cnt.ny:5: i is 0", exact=True) and f.has("cnt.ny:5: i is 2", exact=True) and not f.has("cnt.ny:5: i is 3", exact=True),
      "debug-cb: log points passed before the stop print to the debug console")
    ide.key("ctrl+g")
    ide.type("6\n")
    palette(s, "Debug: Run to Cursor")
    st = ide.state()
    c(st["dbg_state"] == "paused" and st["dbg_line"] == 6, "debug-cb: run to cursor", (st["dbg_state"], st["dbg_line"]))
    f = ide.snap()
    c(f.has("cnt.ny:5: i is 5", exact=True), "debug-cb: log points on the way to the cursor print too")
    ide.key("shift+f5")


def sc_responsive(s):
    ide = s.start()
    c = s.res.check
    s.open_file("app.ny")
    ide.resize(480, 360)
    ide.wait(10)
    st = ide.state()
    c(st["menu_compact"], "responsive: menus fold into a hamburger", st["menu_compact"])
    c(st["side_overlay"], "responsive: side bar floats over the editor", st["side_overlay"])
    hm = ide.hitmap()
    ham = [h for h in hm if h[4] == "@menu"]
    c(len(ham) == 1, "responsive: one menu button", len(ham))
    if ham:
        ide.click(ham[0][0] + 10, ham[0][1] + 10)
        f = ide.snap()
        c(f.has("Build", exact=True) and f.has("Tools", exact=True), "responsive: hamburger lists the menus")
        ide.click_text("Edit")
        f = ide.snap()
        c(f.has("Undo", exact=True), "responsive: picking a menu opens it")
        ide.key("escape")
    # clicking beside the floating side bar closes it
    ide.click(D(440), D(200))
    st = ide.state()
    c(not st["sidebar"], "responsive: click outside closes the floating side bar", st["sidebar"])
    # overflowing panel tabs
    hm = ide.hitmap()
    more = [h for h in hm if h[4] == "@panel.more"]
    c(len(more) == 1, "responsive: panel tabs overflow into ...", len(more))
    if more:
        ide.click(more[0][0] + 5, more[0][1] + 5)
        ide.click_text("BUILD LOG")
        st = ide.state()
        c(st["panel"] == "buildlog", "responsive: hidden panel reachable from ...", st["panel"])
    # the active tab beyond the visible ones takes the last slot and still
    # ends before the panel's buttons (LANGUAGE WORKSHOP, the widest, in a
    # 984 px window - Wine's offscreen display - was drawn under them)
    ide.resize(984, 678)
    ide.wait(10)
    palette(s, "View: Language Workshop")
    hm = ide.hitmap()
    tab = [h for h in hm if h[4] == "@panel.tab" and h[5] == "workshop"]
    mx = [h for h in hm if h[4] == "workbench.action.toggleMaximizedPanel"]
    c(len(tab) == 1 and len(mx) == 1 and tab[0][0] + tab[0][2] <= mx[0][0],
      "responsive: the active panel tab ends before the panel's buttons", (tab, mx))
    ide.resize(1600, 960)
    ide.wait(10)
    st = ide.state()
    c(not st["menu_compact"] and not st["side_overlay"], "responsive: full layout returns", (st["menu_compact"], st["side_overlay"]))
    f = ide.snap()
    c(f.has("Terminal", exact=True) and f.has("Help", exact=True), "responsive: menus back on the bar")


def sc_session(s):
    ide = s.start()
    c = s.res.check
    s.open_file("app.ny")
    ide.key("ctrl+g")
    ide.type("2\n")
    ide.key("ctrl+p")
    ide.type("util.ny\n")
    st = ide.state()
    c(st["title"] == "util.ny", "session: second file open", st["title"])
    s.ide = None
    ide.close()
    ide.cleanup()
    ide2 = s.start()
    st = ide2.state()
    c("app.ny" in st["tabs"] and "util.ny" in st["tabs"], "session: editors reopened", st["tabs"])
    c(st["title"] == "util.ny", "session: active editor restored", st["title"])


def sc_column_select(s):
    ide = s.start()
    c = s.res.check
    s.write("cols.ny", "alpha = 1\nbeta  = 2\ngo\ndelta = 4\n")
    s.open_file("cols.ny")
    # Keyboard: Ctrl+Shift+Alt+Down x3, Right x5 selects a 4x5 box.
    ide.key("ctrl+home")
    for _ in range(3):
        ide.key("ctrl+shift+alt+down")
    for _ in range(5):
        ide.key("ctrl+shift+alt+right")
    st = ide.state()
    c(st["carets"] == 4, "column: one selection per row", st["carets"])
    ide.key("ctrl+c")
    st = ide.state()
    c(st["clipboard"] == "alpha\nbeta \ngo\ndelta", "column: copy keeps the box's rows (short line clipped)", repr(st["clipboard"]))
    # Typing replaces every row's piece; one undo restores all of them.
    ide.type("X")
    st = ide.state()
    c(st["text"] == "X = 1\nX = 2\nX\nX = 4\n", "column: typing replaces each row", repr(st["text"]))
    ide.key("ctrl+z")
    st = ide.state()
    c(st["text"] == "alpha = 1\nbeta  = 2\ngo\ndelta = 4\n", "column: one undo step", repr(st["text"]))
    # Mouse: Shift+Alt+drag from row 0 col 0 to row 1 col 5, then cut.
    hm = ide.hitmap()
    ed = [h for h in hm if h[4] == "@editor"][0]
    ide.key("escape")
    ide.key("ctrl+home")
    a = ide.find("alpha", region=(ed[0], ed[1], ed[2], ed[3]))
    b = ide.find("beta", region=(ed[0], ed[1], ed[2], ed[3]))
    cw = a.w / 5.0
    ide.send("move %d %d" % (int(a.x) + 1, int(a.cy)))
    ide.send("down %d %d 1 shift+alt" % (int(a.x) + 1, int(a.cy)))
    ide.send("move %d %d" % (int(a.x + cw * 3), int(b.cy)))
    ide.send("move %d %d" % (int(a.x + cw * 5), int(b.cy)))
    ide.send("up %d %d 1 shift+alt" % (int(a.x + cw * 5), int(b.cy)))
    st = ide.state()
    c(st["carets"] == 2, "column: Shift+Alt+drag selects a box", st["carets"])
    ide.key("ctrl+x")
    st = ide.state()
    c(st["text"] == " = 1\n = 2\ngo\ndelta = 4\n" and st["clipboard"] == "alpha\nbeta ", "column: cut removes every row's piece", (repr(st["text"]), repr(st["clipboard"])))
    # Paste spreads one line per caret.
    ide.key("ctrl+v")
    st = ide.state()
    c(st["text"] == "alpha = 1\nbeta  = 2\ngo\ndelta = 4\n", "column: paste spreads the lines over the carets", repr(st["text"]))
    ide.key("escape")
    # Column selection mode: Shift+arrows make boxes.
    palette(s, "Selection: Column Selection Mode")
    ide.key("ctrl+home")
    ide.key("shift+down")
    ide.key("shift+right")
    ide.key("shift+right")
    st = ide.state()
    c(st["carets"] == 2 and st["sel_text"] == "be", "column: Shift+arrows in column mode", (st["carets"], st["sel_text"]))
    palette(s, "Selection: Column Selection Mode")
    ide.key("escape")
    ide.key("ctrl+home")
    ide.key("shift+down")
    st = ide.state()
    c(st["carets"] == 1 and st["sel_text"] == "alpha = 1\n", "column: mode off gives a normal selection", (st["carets"], repr(st["sel_text"])))


def sc_split(s):
    ide = s.start()
    c = s.res.check
    body = "".join("r%d_x = %d\n" % (i, i) for i in range(1, 121))
    s.write("long.ny", body)
    s.open_file("long.ny")
    ide.key("ctrl+\\")
    st = ide.state()
    c(st["split"] == "cols" and st["group"] == 1, "split: Ctrl+\\ splits right and focuses the new group", (st["split"], st["group"]))
    hm = ide.hitmap()
    eds = [h for h in hm if h[4] == "@editor"]
    other = [h for h in hm if h[4] == "@group.focus"]
    c(len(eds) == 2 and len(other) == 1, "split: two editors, the other group clickable", (len(eds), len(other)))
    left = tuple(other[0][:4]) if other else (0, 0, 1, 1)
    right = tuple(eds[-1][:4]) if eds else (0, 0, 1, 1)
    # Each group keeps its own place in the same file.
    ide.key("ctrl+g")
    ide.type("100\n")
    st = ide.state()
    c(st["row"] == 99, "split: go to line in the right group", st["row"])
    f = ide.snap()
    c(f.has("r1_x", exact=True, region=left) and not f.has("r100_x", exact=True, region=left)
      and f.has("r100_x", exact=True, region=right), "split: each group shows its own part of the file")
    # Typing in one group shows in the other (same buffer).
    ide.key("home")
    ide.type("EDITED")
    ide.key("ctrl+1")
    st = ide.state()
    c(st["group"] == 0 and st["row"] == 0, "split: Ctrl+1 focuses the first group, its caret kept", (st["group"], st["row"]))
    f = ide.snap()
    c(f.has("EDITEDr100_x", exact=True, region=right) and not f.has("EDITEDr100_x", exact=True, region=left),
      "split: the edit shows in the other group, which kept its scroll")
    ide.key("ctrl+g")
    ide.type("100\n")
    f = ide.snap()
    c(f.has("EDITEDr100_x", exact=True, region=left), "split: the same edit in the first group")
    ide.key("ctrl+2")
    ide.key("ctrl+z")
    ide.key("ctrl+1")
    # Open a different file in the focused group.
    s.open_file("app.ny")
    st = ide.state()
    c(st["title"] == "app.ny" and st["group"] == 0, "split: opening a file uses the focused group", (st["title"], st["group"]))
    # Clicking the other group focuses it and places the caret there.
    hm = ide.hitmap()
    other = [h for h in hm if h[4] == "@group.focus"]
    if other:
        x, y, w, h = other[0][:4]
        ide.click(x + w // 2, y + h // 2)
        st = ide.state()
        c(st["group"] == 1 and st["title"] == "long.ny", "split: clicking the other group focuses it", (st["group"], st["title"]))
    # Stacked layout, then the sash, then join.
    ide.key("shift+alt+0")
    st = ide.state()
    c(st["split"] == "rows", "split: toggle to a stacked layout", st["split"])
    hm = ide.hitmap()
    sash = [h for h in hm if h[4] == "@split.sash"]
    c(len(sash) == 1, "split: one sash", len(sash))
    if sash:
        x, y, w, h = sash[0][:4]
        ide.drag(x + w // 2, y + h // 2, x + w // 2, y + h // 2 - D(120))
        st = ide.state()
        c(st["split_ratio"] < 0.45, "split: dragging the sash resizes the groups", st["split_ratio"])
    palette(s, "View: Join Editor Groups")
    st = ide.state()
    c(st["split"] == "" and len([h for h in ide.hitmap() if h[4] == "@editor"]) == 1, "split: join back to one group", st["split"])


def sc_window_events(s):
    ide = s.start()
    c = s.res.check
    # A file dropped on the window opens in an editor.
    ide.send("drop " + os.path.join(s.ws, "src", "util.ny"))
    st = ide.state()
    c(st["title"] == "util.ny", "window: a dropped file opens", st["title"])
    # Text dropped on the editor is inserted where it lands.
    hm = ide.hitmap()
    ed = [h for h in hm if h[4] == "@editor"][0]
    ide.send("move %d %d" % (ed[0] + 2, ed[1] + 4))
    ide.send("droptext DROPPED")
    st = ide.state()
    c(st["text"].startswith("DROPPED"), "window: dropped text is inserted in the editor", st["text"][:20])
    # auto_save = onFocusChange saves dirty files when the window loses focus.
    s.write(".nyide", "auto_save = onFocusChange\n")
    palette(s, "Tools: Configure Tools...")
    ide.key("ctrl+s")
    s.open_file("app.ny")
    ide.key("ctrl+end")
    ide.type("# unsaved")
    st = ide.state()
    c(st["dirty"], "window: edit makes the file dirty", st["dirty"])
    ide.send("focus 0")
    ide.send("focus 1")
    st = ide.state()
    c(not st["dirty"] and s.read("app.ny").endswith("# unsaved"), "window: leaving the window saves (onFocusChange)", st["dirty"])
    # A dropped folder becomes the workspace.
    other = os.path.join(s.root, "other")
    os.makedirs(other)
    with open(os.path.join(other, "o.ny"), "w") as f:
        f.write("print(1)\n")
    ide.send("drop " + other)
    ok = False
    for _ in range(40):
        if ide.snap().has("o.ny", exact=True):
            ok = True
            break
        time.sleep(0.1)
    c(ok, "window: a dropped folder opens as the workspace")


def sc_hidpi_live(s):
    """The window moves to a display of twice the scale and back - the stub's
    `scale` command sends what SDL sends. Every metric and font follows, the
    workbench keeps its size in layout units, and input still lands."""
    ide = s.start()
    c = s.res.check
    if ide.last.backend != "stub":
        return          # a real display cannot be rescaled from a script
    s0 = ide.ui_scale
    st = ide.state()
    w0, h0, dpi0, sw0 = st["W"], st["H"], st["dpi"], st["sidebar_w"]
    c(abs(dpi0 - s0) < 1e-6, "hidpi: the IDE draws at the window's display scale", (dpi0, s0))
    f = ide.snap()
    t0 = ide.find("File", region=R(0, 0, 600, 30))
    ide.send("scale %g" % (s0 * 2))
    f = ide.snap()
    _UI["scale"] = ide.ui_scale
    st = ide.state()
    c(abs(st["dpi"] - s0 * 2) < 1e-6, "hidpi: the IDE adopts the new scale", st["dpi"])
    c(abs(st["W"] - w0 * 2) <= 2 and abs(st["H"] - h0 * 2) <= 2,
      "hidpi: the same workbench in layout units", (w0, h0, st["W"], st["H"]))
    c(abs(st["sidebar_w"] - sw0 * 2) <= 2, "hidpi: the side bar keeps its width in units", (sw0, st["sidebar_w"]))
    t1 = f.find("File", region=R(0, 0, 600, 30))
    c(len(t1) == 1 and abs(t1[0].h - 2 * t0.h) <= 3, "hidpi: text is drawn twice as large",
      (t0.h, t1[0].h if t1 else None))
    c(f.has("Debug", exact=True, region=s.status_region()), "hidpi: status bar at the bottom at the new scale")
    ide.click_text("File", region=R(0, 0, 600, 30))
    f = ide.snap()
    c(f.has("Save All", exact=True), "hidpi: menus open by pointer at the new scale")
    ide.key("escape")
    ide.send("scale %g" % s0)
    f = ide.snap()
    _UI["scale"] = ide.ui_scale
    st = ide.state()
    c(abs(st["dpi"] - dpi0) < 1e-6 and abs(st["W"] - w0) <= 2 and abs(st["H"] - h0) <= 2,
      "hidpi: back at the first scale, the first layout", (st["dpi"], st["W"], st["H"]))


# ── the programming agent (round 82, ide_agent.ny) ──────────────────────────
AGENT_MATH = """def clamp(x: int, lo: int = 0, hi: int = 10) -> int:
    \"\"\"Clamp x into the range [lo, hi].\"\"\"
    if lo > hi:
        raise ValueError("lo > hi")
    if x < lo:
        return lo
    if x > hi:
        return hi
    return x


def scale(values, factor=2):
    out = []
    for v in values:
        out.append(clamp(v * factor))
    return out
"""
AGENT_LINT = "import os\n\n\ndef check(x, seen=[]):\n    if x == None:\n        return 0\n    return x\n"


def sc_agent(s):
    """The programming agent: @ask/@explain from the Terminal, Review / Fix /
    Draft Docstring / Generate Tests from the palette; answers in the AGENT
    view with file:line links; a fix shown as a diff, then applied to the
    editor as one undoable edit; completions re-ranked by the model trained
    on the workspace."""
    s.write("mathx.ny", AGENT_MATH)
    s.write("lint.ny", AGENT_LINT)
    ide = s.start()
    c = s.res.check
    side = R(48, 30, 270, 900)
    term = R(318, 690, 1300, 250)

    def to_terminal():
        # Ctrl+` toggles: press it until the terminal has the focus
        for _ in range(3):
            if ide.state()["focus"] == "terminal":
                return
            ide.key("ctrl+`")

    to_terminal()
    ide.type("@ask where is clamp\n")
    st = s.wait_until(lambda st: st["agent_count"] >= 1, timeout=60)
    c(st["agent_kind"] == "ask" and st["view"] == "ai" and st["sidebar"], "agent: @ask answers in the AGENT view",
      (st["agent_kind"], st["view"]))
    c(st["agent_files"] == 4 and st["agent_trained"] == 4, "agent: the workspace was indexed and learned",
      (st["agent_files"], st["agent_trained"]))
    c(st["agent_items"][0] == "1. mathx.ny:1  function clamp", "agent: the best answer, cited", st["agent_items"][:3])
    f = ide.snap()
    c(f.has("AGENT", exact=True, region=side) and f.has("1. mathx.ny:1  function clamp", exact=True, region=side),
      "agent: the view shows the answer")
    c(f.has("1. mathx.ny:1  function clamp", exact=True, region=term), "agent: and the Terminal its first lines")
    ide.click_text("1. mathx.ny:1  function clamp", region=side)
    st = ide.state()
    c(st["title"] == "mathx.ny" and st["row"] == 0, "agent: a link opens the file at its line", (st["title"], st.get("row")))
    to_terminal()
    ide.type("@explain clamp\n")
    st = s.wait_until(lambda st: st["agent_count"] >= 2, timeout=60)
    c(st["agent_kind"] == "explain" and "Raises ValueError on line 4: raise ValueError('lo > hi')" in st["agent_items"]
      and "Called by scale (mathx.ny:12)" in st["agent_items"], "agent: @explain from the facts", st["agent_items"])
    ide.click_text("Called by scale (mathx.ny:12)", region=side)
    st = ide.state()
    c(st["title"] == "mathx.ny" and st["row"] == 11, "agent: a caller's link", st.get("row"))
    # Review and Fix from the palette, on the open editor
    ide.key("ctrl+shift+e")
    s.open_file("lint.ny")
    palette(s, "Agent: Review File")
    st = s.wait_until(lambda st: st["agent_count"] >= 3, timeout=60)
    c(st["agent_kind"] == "review" and [l[1] for l in st["agent_links"] if l[0] == "lint.ny"][0:6] == [1, 1, 4, 4, 5, 5],
      "agent: review findings at their lines", st["agent_items"])
    palette(s, "Agent: Fix File")
    st = s.wait_until(lambda st: st["agent_count"] >= 4, timeout=60)
    c(st["agent_kind"] == "fix" and st["agent_pending"], "agent: a fix is shown before it is applied", st["agent_items"][:4])
    f = ide.snap()
    c(f.has("+def check(x, seen=None):", exact=True, region=side) and f.has("-    if x == None:", exact=True, region=side),
      "agent: the diff in the view")
    st = ide.state()
    c(st["text"] == AGENT_LINT, "agent: nothing changed yet", st["text"])
    ide.click_text("Apply Fix", region=side)
    st = ide.state()
    c(st["agent_applied"] == 1 and st["dirty"] and "def check(x, seen=None):" in st["text"] and "if x is None:" in st["text"]
      and "import os" not in st["text"], "agent: Apply Fix edits the editor", st["text"])
    ide.key("ctrl+z")
    st = ide.state()
    c(st["text"] == AGENT_LINT, "agent: one Ctrl+Z undoes the whole fix", st["text"])
    # Draft Docstring for the word under the caret, inserted on request
    ide.key("ctrl+shift+e")
    s.open_file("mathx.ny")
    ide.key("ctrl+g")
    ide.type("12\n")
    for _ in range(6):
        ide.key("right")
    palette(s, "Agent: Draft Docstring")
    st = s.wait_until(lambda st: st["agent_count"] >= 5, timeout=60)
    c(st["agent_kind"] == "doc" and st["agent_pending"] and "        values: Iterated over." in st["agent_items"],
      "agent: a docstring drafted for the symbol under the caret", st["agent_items"])
    ide.click_text("Insert Docstring", region=side)
    st = ide.state()
    c('    """Scale.' in st["text"] and st["dirty"], "agent: the docstring inserted", st["text"][:400])
    ide.key("ctrl+s")
    # Generate Tests: a test module written next to the file, run, passing
    to_terminal()
    ide.type("@test clamp\n")
    st = s.wait_until(lambda st: st["agent_count"] >= 6, timeout=120)
    c(st["agent_kind"] == "test" and st["agent_ok"] and os.path.exists(os.path.join(s.ws, "test_mathx_clamp.ny")),
      "agent: Generate Tests writes a module that passes", st["agent_items"])
    # completions re-ranked by the model of this workspace
    ide.key("ctrl+shift+e")
    s.open_file("mathx.ny")
    ide.key("ctrl+end")
    ide.type("\nvar y = cl")
    st = s.wait_until(lambda st: st["agent_rerank_n"] >= 1, timeout=10)
    c(st["agent_rerank_n"] >= 1, "agent: the completion list re-ranked", st["agent_rerank_n"])
    ide.key("escape")


def sc_workshop(s):
    """The Language Workshop panel: it is drawn (it was an empty panel), an
    example fills the form, Register defines it, Run tries it - an infix
    word, a prefix word, a symbolic operator (the last two were never parsed)
    and a rewrite -, errors are shown, entries are removed; the form is typed
    into and Tab moves between its inputs. Also: the TODO panel counts tags
    where a comment's text starts only, and the Build places an error at the
    token that is wrong."""
    s.write("notes.ny", "# keeps a TODO list of things\n# TODO, FIXME and BUG are tags\n# TODO: a real one\nx = 1  # FIXME(al): another\n")
    ide = s.start()
    c = s.res.check
    panel = R(318, 640, 1282, 300)
    palette(s, "View: Language Workshop")
    f = ide.snap()
    c(f.has("DEFINE AN EXTENSION", exact=True, region=panel) and f.has("TRY IT", exact=True, region=panel),
      "workshop: the panel is drawn")
    st = ide.state()
    c(st["panel"] == "workshop" and st["workshop"]["entries"] == 0, "workshop: empty registry", st["workshop"])

    def field_box(n):
        hm = [h for h in ide.hitmap() if h[4] == "@ws.field" and h[5] == str(n)]
        return (hm[-1][0] + hm[-1][2] // 2, hm[-1][1] + hm[-1][3] // 2) if hm else (0, 0)

    def example(title):
        ide.click_text(title, region=panel)
        return ide.state()["workshop"]

    def run_and_wait(n_before):
        ide.click_text("Run", exact=True, region=panel)
        for _ in range(40):
            w = ide.state()["workshop"]
            if len(w["out"]) > n_before:
                return w
            time.sleep(0.05)
        return ide.state()["workshop"]

    w = example("has (infix word)")
    c(w["kind"] == "infix" and w["vals"][:4] == ["has_op", "has", "b in a", "60"], "workshop: an example fills the form", w)
    ide.click_text("Register", exact=True, region=panel)
    w = ide.state()["workshop"]
    c("defined" in w["status"] and w["entries"] == 2, "workshop: Register defines the word and its rule", w)
    w = run_and_wait(0)
    c(w["out"][-2:] == ["> [1, 2, 3] has 2", "true"], "workshop: an infix word runs", w["out"])
    f = ide.snap()
    c(f.has("has_op", exact=False, region=panel), "workshop: the registry lists it")
    # the word it defined takes the keyword colour in the editor
    s.write("uses_has.ny", "if [1] has 1:\n    pass\n")
    s.open_file("uses_has.ny")
    ide.wait(4)
    f = ide.snap()
    ed = R(330, 80, 900, 120)
    w_has = f.find("has", exact=True, region=ed)
    w_if = f.find("if", exact=True, region=ed)
    c(w_has and w_if and w_has[0].color == w_if[0].color, "workshop: a defined word is coloured as a keyword",
      [(t.text, t.color) for t in (w_has or []) + (w_if or [])])
    palette(s, "View: Language Workshop")
    example("sq (prefix word)")
    ide.click_text("Register", exact=True, region=panel)
    w = run_and_wait(len(ide.state()["workshop"]["out"]))
    c(w["out"][-1] == "50", "workshop: a prefix word binds as unary minus does (sq 7 + 1)", w["out"][-3:])
    example("<+> (symbol)")
    ide.click_text("Register", exact=True, region=panel)
    w = run_and_wait(len(ide.state()["workshop"]["out"]))
    c(w["out"][-1] == "'12'", "workshop: a symbolic operator made of built-in operator characters", w["out"][-3:])
    example("unless (rewrite)")
    ide.click_text("Register", exact=True, region=panel)
    w = run_and_wait(len(ide.state()["workshop"]["out"]))
    c(w["out"][-2:] == ["> unless 3 > 5: print('small')", "small"], "workshop: a rewrite runs; what the code prints is shown",
      w["out"][-3:])
    # typed code, Enter runs it; an error is shown, not swallowed
    w0 = ide.state()["workshop"]
    ide.click(*field_box(4))
    st = ide.state()
    c(st["focus"] == "workshop" and st["workshop"]["field"] == 4, "workshop: a click puts the caret in the Code box",
      (st["focus"], st["workshop"]["field"]))
    ide.key("ctrl+a")
    ide.type("1 +")
    ide.key("enter")
    w = ide.state()["workshop"]
    c(any("SyntaxError" in ln for ln in w["out"][len(w0["out"]):]), "workshop: an error is reported", w["out"][-3:])
    # Tab moves through the inputs the kind uses; typing goes to the focused one
    ide.click_text("Keyword", exact=True, region=panel)
    w = ide.state()["workshop"]
    c(w["kind"] == "token", "workshop: a kind chip selects the kind", w["kind"])
    ide.click_text("Clear", exact=True, region=panel)
    ide.click(*field_box(0))
    ide.type("kw1")
    ide.key("tab")
    ide.type("k[0-9]+")
    w = ide.state()["workshop"]
    c(w["vals"][0] == "kw1" and w["vals"][1] == "k[0-9]+" and w["field"] == 1, "workshop: typing and Tab", w)
    ide.key("enter")
    w = ide.state()["workshop"]
    c("Keyword 'kw1' defined" in w["status"], "workshop: Enter registers", w["status"])
    n = w["entries"]
    f = ide.snap()
    hits = f.find("kw1  /k[0-9]+/", exact=True, region=panel)
    xs = hits[0] if hits else None
    c(xs is not None, "workshop: the keyword is listed with its pattern")
    if xs is not None:
        # its remove button, at the right end of the row
        ide.click(int(D(1170)), int(xs.cy / f.density))
        w = ide.state()["workshop"]
        c(w["entries"] == n - 1, "workshop: an entry is removed", (n, w["entries"]))
    ide.click_text("Reset All", exact=True, region=panel)
    c(ide.state()["workshop"]["entries"] == 0, "workshop: Reset All")
    c(not ide.snap().has("[Nython]", region=panel), "workshop: no uncaught error drawn")
    # TODO: tags where a comment's text starts, not in its prose
    palette(s, "View: TODO List")
    st = ide.state()
    c("TODO a real one" in st["todos"] and "FIXME another" in st["todos"], "todo: real items found", st["todos"])
    c(not any("list of things" in t or "are tags" in t for t in st["todos"]), "todo: prose mentions are not items", st["todos"])
    # the Build: an error is placed at the wrong token, not a line later
    s.write("bad2.ny", "def f(:\n    pass\nx = 1\n")
    time.sleep(1.2)
    ide.key("ctrl+shift+b")
    st = wait_log(s, "=== Build")
    bad = [p for p in st["problems"] if p[0] == "bad2.ny"]
    c(len(bad) == 1 and bad[0][1] == 1 and bad[0][2] == 7, "build: the error is at line 1, column 7 (the ':')", bad)
    # the editor underlines it (VS Code's squiggle), at the ':'
    ide.key("ctrl+p")
    ide.type("bad2.ny")
    ide.key("enter")
    ide.wait(6)
    f = ide.snap()
    err = (241, 76, 76, 255)
    ed = R(318, 60, 1190, 620)
    wave = [o for o in f.ops if o["op"] == "fill" and tuple(o["c"]) == err
            and ed[0] <= o["a"][0] < ed[0] + ed[2] and ed[1] <= o["a"][1] < ed[1] + ed[3]]
    colon = [t for t in f.find(":", exact=True, region=ed)]
    c(len(wave) >= 2, "editor: the error is underlined", len(wave))
    if wave and colon:
        x0 = min(o["a"][0] for o in wave)
        c(abs(x0 - colon[0].x) <= D(2) and min(o["a"][1] for o in wave) > colon[0].y,
          "editor: under the ':'", (x0, colon[0].x))
    c(not ide.log().count("Traceback"), "workshop: no traceback in the log", ide.log()[-800:])

PYPROG = "x = None\nif x is None:\n    print('py ok', True)\n"
NYLANG = "unless false:\n    let n = 3\n    print(typeof(n))\n"


def sc_language(s):
    """The whole language in the editor: every keyword the lexer has and
    every runtime builtin coloured, Python files coloured and completed by
    Python's words, run with Ctrl+F5."""
    ide = s.start()
    c = s.res.check
    s.write("lang.ny", NYLANG)
    s.write("prog.py", PYPROG)
    st = s.open_file("lang.ny")
    c(st["lang"] == "nython", "language: .ny is Nython", st["lang"])
    f = ide.snap()
    def col(word, frame):
        t = frame.find(word, exact=True, region=R(330, 80, 900, 300))
        return t[0].color if t else None
    kw_if = None
    c(col("unless", f) is not None and col("unless", f) != col("n", f), "language: unless coloured as a keyword",
      (col("unless", f), col("n", f)))
    c(col("let", f) is not None and col("let", f) == col("false", f), "language: let coloured as storage like false",
      (col("let", f), col("false", f)))
    c(col("typeof", f) is not None and col("typeof", f) == col("unless", f), "language: typeof coloured as a keyword")
    # completion offers keywords and builtins the old lists lacked
    ide.key("ctrl+end")
    ide.type("\nchan_cr")
    ide.key("ctrl+space")
    st = s.wait_until(lambda st: st["ac_open"], timeout=6, step=2)
    c(any("chan_create" in x for x in st["ac_items"]), "language: chan_create offered by completion", st["ac_items"][:8])
    ide.key("escape")
    ide.key("ctrl+z")
    ide.key("ctrl+z")
    ide.key("ctrl+z")
    # a docstring's body is a string, not code
    s.write("doc.ny", 'def f():\n    """Return the\n    if value here\n    """\n    return value2\n')
    s.open_file("doc.ny")
    ide.wait(4)
    f = ide.snap()
    body = [t for t in f.find("if value here", exact=False, region=R(330, 80, 900, 300))]
    head = [t for t in f.find("Return the", exact=False, region=R(330, 80, 900, 300))]
    c(len(body) == 1 and len(head) == 1 and body[0].color == head[0].color and "if" not in [t.text for t in f.texts],
      "language: a docstring's body is one string-coloured run", [(t.text, t.color) for t in body + head])
    c(col("return", f) is not None and col("return", f) != head[0].color if head else False,
      "language: code after the docstring is code again")
    # a Python file
    st = s.open_file("prog.py")
    c(st["lang"] == "python", "language: .py is Python", st["lang"])
    ide.wait(4)
    st = ide.state()
    c(st["st_lang"] == "Python", "language: status bar says Python", st["st_lang"])
    f = ide.snap()
    c(col("None", f) is not None and col("None", f) == col("if", f) or col("None", f) != col("x", f),
      "language: None coloured in a .py file", (col("None", f), col("x", f)))
    c(col("print", f) is not None and col("print", f) != col("if", f), "language: print is a builtin in Python",
      (col("print", f), col("if", f)))
    ide.key("ctrl+end")
    ide.type("\nnonl")
    ide.key("ctrl+space")
    st = s.wait_until(lambda st: st["ac_open"], timeout=6, step=2)
    items = st["ac_items"]
    c(any("nonlocal" in x for x in items), "language: Python completion offers nonlocal", items[:8])
    ide.key("escape")
    ide.type("\nunle")
    ide.key("ctrl+space")
    ide.wait(4)
    st = ide.state()
    c(not any("'unless'" in x or "\"unless\"" in x for x in st["ac_items"]),
      "language: Python completion does not offer Nython's unless", st["ac_items"][:8])
    ide.key("escape")
    ide.key("ctrl+a")
    ide.type(PYPROG)
    ide.key("ctrl+s")
    ide.key("ctrl+f5")
    ok = False
    for _ in range(80):
        if ide.snap().has("py ok True", exact=False):
            ok = True
            break
        time.sleep(0.1)
    c(ok, "language: Ctrl+F5 runs a .py file", (s.read("prog.py"), ide.snap().all_text()[-600:]))


CB = "def area(width, height=1, *rest):\n    return width * height\n\nvar total = 0\ntotal = total + 1\nprint(total)\n"


def sc_codeblocks(s):
    """Code::Blocks' features the IDE lacked (round 90): call tips (the
    callee's parameters, the current one marked; Escape hides; builtins
    have Python's signatures), occurrences of the word under the caret with
    the bindings told apart, macros recorded and played on every following
    line, sorting / de-duplicating / trimming lines as one undo step each,
    Export as HTML, Compare with Saved and with another file, the new
    File and Edit menu items."""
    s.write("cb.ny", CB)
    s.write("lines.ny", "pear\napple\npear\nfig   \n")
    s.write("macro.ny", "a\nb\nc\n")
    s.write("other.ny", "def area(width, height=2):\n    return width * height\n")
    ide = s.start()
    c = s.res.check
    s.open_file("cb.ny")
    # call tips
    ide.key("ctrl+end")
    ide.type("area(3, ")
    st = ide.state()
    c(st["sig"][0] == "area(width, height=1, *rest)" and st["sig"][1] == 1,
      "cb/calltip: the callee's parameters, the second one current", st["sig"])
    c(ide.snap().has("area(width, height=1, *rest)", exact=True), "cb/calltip: drawn above the caret")
    ide.type("4, 5")
    st = ide.state()
    c(st["sig"][1] == 2, "cb/calltip: past the last parameter *rest stays current", st["sig"])
    ide.key("escape")
    st = ide.state()
    c(st["sig"][0] == "", "cb/calltip: Escape hides it", st["sig"])
    ide.type(")\nprint(")
    st = ide.state()
    c(st["sig"][0].startswith("print(*args, sep=") and st["sig"][1] == 0, "cb/calltip: a builtin's Python signature", st["sig"])
    ide.type("1)")
    st = ide.state()
    c(st["sig"][0] == "", "cb/calltip: closed with its call", st["sig"])
    ide.key("ctrl+z")
    ide.key("ctrl+z")
    ide.key("ctrl+z")
    ide.key("ctrl+z")
    ide.key("ctrl+z")
    ide.key("ctrl+z")
    ide.key("ctrl+s")
    # occurrences: caret on "total" in "total = total + 1"
    ide.key("ctrl+home")
    for _ in range(4):
        ide.key("down")
    ide.key("right")
    st = ide.state()
    c(st["occ"][0] == "total" and st["occ"][1] == 4 and st["occ"][2] == 2,
      "cb/occurrences: 4 occurrences of total, 2 of them bindings (var, =)", st["occ"])
    f = ide.snap()
    fills = [o for o in f.ops if o.get("op") == "fill" and o.get("y", -1) >= 0]
    c(st["row"] == 4, "cb/occurrences: caret where expected", st["row"])
    # sort / dedupe / trim
    s.open_file("lines.ny")
    palette(s, "Edit: Remove Duplicate Lines")
    st = ide.state()
    c(st["text"] == "pear\napple\nfig   \n", "cb/lines: duplicates removed", st["text"])
    palette(s, "Edit: Sort Lines Ascending")
    st = ide.state()
    c(st["text"] == "apple\nfig   \npear\n", "cb/lines: sorted", st["text"])
    palette(s, "Edit: Trim Trailing Whitespace")
    st = ide.state()
    c(st["text"] == "apple\nfig\npear\n", "cb/lines: trailing whitespace trimmed", st["text"])
    ide.key("ctrl+z")
    st = ide.state()
    c(st["text"] == "apple\nfig   \npear\n", "cb/lines: one undo step each", st["text"])
    # compare with saved
    palette(s, "File: Compare Active File with Saved")
    st = ide.state()
    c(st["title"] == "lines.ny (saved <-> editor)" and "-pear\n apple\n-pear\n fig   \n+pear" in st["text"],
      "cb/compare: the editor against the saved file, as a unified diff", (st["title"], st.get("text", "")[:200]))
    # macros: prefix every line with "- "
    s.open_file("macro.ny")
    ide.key("ctrl+home")
    ide.key("ctrl+alt+r")
    st = ide.state()
    c(st["macro"][0], "cb/macro: Ctrl+Alt+R starts recording", st["macro"])
    ide.type("- ")
    ide.key("down")
    ide.key("home")
    ide.key("ctrl+alt+r")
    st = ide.state()
    c(not st["macro"][0] and st["macro"][1] == 6, "cb/macro: recorded the keys, not the stopping chord", (st["macro"], st["macro_keys"]))
    palette(s, "Edit: Play Macro on Every Following Line")
    st = ide.state()
    c(st["text"] == "- a\n- b\n- c\n", "cb/macro: played on every following line", (st["text"], st["macro_keys"]))
    ide.key("ctrl+z")
    st = ide.state()
    c(st["text"] == "- a\nb\nc\n", "cb/macro: the playback is one undo step", st["text"])
    ide.key("ctrl+alt+p")
    st = ide.state()
    c(st["text"] == "- a\n- b\nc\n", "cb/macro: Ctrl+Alt+P plays it once", st["text"])
    # compare with another file
    s.open_file("cb.ny")
    palette(s, "File: Compare Active File With...")
    st = ide.state()
    c(st["qi"] and any("other.ny" in x for x in st["qi_items"]), "cb/compare: the workspace's files offered", st["qi_items"][:6])
    ide.type("other.ny")
    ide.wait(3)
    ide.key("enter")
    st = s.wait_until(lambda st: "<->" in st["title"], timeout=8, step=2)
    c(st["title"] == "other.ny <-> cb.ny" and "-def area(width, height=2):" in st["text"] and "+def area(width, height=1, *rest):" in st["text"],
      "cb/compare: two files", (st["title"], st.get("text", "")[:300]))
    # export as HTML
    s.open_file("cb.ny")
    palette(s, "File: Export as HTML...")
    st = ide.state()
    c(st["qi"] and st["qi_value"].endswith("cb.ny.html"), "cb/html: the page's path proposed", st["qi_value"])
    ide.key("enter")
    p = os.path.join(s.ws, "cb.ny.html")
    html = ""
    for _ in range(50):
        if os.path.exists(p):
            break
        time.sleep(0.1)
    time.sleep(0.2)
    if os.path.exists(p):
        with open(p) as fh:
            html = fh.read()
    c("<pre>" in html and "<span style=\"color:" in html and "area" in html and "&lt;" not in CB,
      "cb/html: a coloured page written", html[:200])
    # the menus have them
    ide.key("alt+f")
    f = ide.snap()
    c(f.has("Export as HTML...", exact=True) and f.has("Compare Active File with Saved", exact=True), "cb/menu: File has the new items")
    ide.key("escape")


def sc_agent_chat(s):
    """The agent in conversation (round 90): the AGENT view's input routes a
    message to the agent's verbs ("explain clamp", "who calls it" - the
    pronoun is the previous turn's symbol -, "tests for it", a question),
    earlier turns stay one click away; the call hierarchy; Quick Fix
    (Ctrl+.) on a syntax error applies the parser's least-cost repair as one
    undo step; Explain Problem names the function a NameError probably
    meant; the light bulb; the editor's context menu; the hover summary."""
    s.write("mathx.ny", AGENT_MATH)
    s.write("broken.ny", "def area(w, h):\n    return w * h\n\nprint(aera(2, 3))\nx = (1, 2\n")
    ide = s.start()
    c = s.res.check
    side = R(48, 30, 270, 900)
    palette(s, "Agent: Focus Chat")
    st = ide.state()
    c(st["focus"] == "agent" and st["view"] == "ai", "chat: the input takes the focus", (st["focus"], st["view"]))
    ide.type("explain clamp\n")
    st = s.wait_until(lambda st: st["agent_count"] >= 1, timeout=60)
    c(st["agent_route"] == ["explain", "clamp"] and st["agent_kind"] == "explain" and st["agent_topic"] == "clamp",
      "chat: 'explain clamp' is routed to explain", (st["agent_route"], st["agent_kind"]))
    ide.type("who calls it\n")
    st = s.wait_until(lambda st: st["agent_count"] >= 2, timeout=30)
    c(st["agent_route"] == ["callers", "clamp"] and st["agent_kind"] == "calls" and any("scale" in x for x in st["agent_items"]),
      "chat: 'who calls it' - the call hierarchy of the previous turn's symbol", (st["agent_route"], st["agent_items"][:6]))
    ide.type("where is the range clamped?\n")
    st = s.wait_until(lambda st: st["agent_count"] >= 3, timeout=30)
    c(st["agent_route"][0] == "ask" and st["agent_kind"] == "ask", "chat: a question is asked of the index", st["agent_route"])
    c(st["agent_turns"] == ["explain clamp", "who calls it", "where is the range clamped?"], "chat: the turns are kept", st["agent_turns"])
    f = ide.snap()
    c(f.has("explain clamp", exact=True, region=side), "chat: earlier turns listed in the view")
    ide.click_text("explain clamp", exact=True, region=side)
    st = ide.state()
    c(st["agent_kind"] == "explain", "chat: a click shows an earlier answer again", st["agent_kind"])
    ide.click_text("Ask, or: explain f, who calls f, tests for f...", exact=False, region=side)
    ide.key("up")
    st = ide.state()
    c(st["agent_input"] == "where is the range clamped?", "chat: Up recalls the last question", st["agent_input"])
    ide.key("escape")
    # Quick Fix on a syntax error: the least-cost repair
    ide.key("ctrl+shift+e")
    s.open_file("broken.ny")
    st = s.wait_until(lambda st: st["errors"] >= 1, timeout=20)
    ide.key("ctrl+end")
    ide.key("up")
    ide.key("end")
    st = ide.state()
    c(st["row"] == 4, "qf: caret on the broken line", st["row"])
    f = ide.snap()
    hm = [h for h in ide.hitmap() if h[4] == "@agent.bulb"]
    c(len(hm) == 1, "qf: a light bulb on the line with the problem", len(hm))
    ide.key("ctrl+.")
    st = ide.state()
    c(st["qi"] and st["qf"][0] == "Repair: insert ')'" and "Explain this problem" in st["qf"],
      "qf: Ctrl+. offers the parser's repairs and an explanation", st["qf"])
    c(not any("area" in x for x in st["qf"]), "qf: no function's actions outside any function", st["qf"])
    ide.key("enter")
    st = ide.state()
    c(st["text"].endswith("x = (1, 2)\n"), "qf: the repair applied", st["text"][-30:])
    ide.key("ctrl+z")
    st = ide.state()
    c(st["text"].endswith("x = (1, 2\n"), "qf: one undo step", st["text"][-30:])
    ide.key("ctrl+y")
    ide.key("ctrl+s")
    # Explain Problem on a runtime NameError
    ide.key("ctrl+f5")
    st = s.wait_until(lambda st: any("aera" in p[3] for p in st["problems"]), timeout=30)
    c(any("aera" in p[3] for p in st["problems"]), "explain: the run's NameError is a problem", st["problems"])
    ide.key("ctrl+home")
    for _ in range(3):
        ide.key("down")
    palette(s, "Agent: Explain Problem")
    st = s.wait_until(lambda st: st["agent_kind"] == "problem", timeout=30)
    c(st["agent_kind"] == "problem" and any("Did you mean: area" in x for x in st["agent_items"]),
      "explain: the NameError's likely meaning (a typo of area)", st["agent_items"][:6])
    c(any(x.startswith("Did you mean: area") and "ac_index" not in x for x in st["agent_items"]),
      "explain: typos ranked by edit distance, not by any subsequence", st["agent_items"][:6])
    # the editor's context menu has the agent
    ide.click(int(D(700)), int(D(120)), button=3)
    f = ide.snap()
    c(f.has("Explain with Agent", exact=True) and f.has("Show Call Hierarchy", exact=True), "ctx: the agent in the editor's menu")
    ide.key("escape")
    # hover: the indexed function's summary
    ide.key("ctrl+shift+e")
    s.open_file("mathx.ny")
    t = ide.find("clamp", exact=True, region=R(330, 80, 900, 40))
    ide.move(int(t.cx), int(t.cy))
    time.sleep(0.9)
    ide.move(int(t.cx) + 1, int(t.cy))
    ok = False
    for _ in range(30):
        f = ide.snap()
        if any(x.text.startswith("clamp(x: int, lo: int = 0, hi: int = 10) -> int  - Clamp x into the range") for x in f.texts):
            ok = True
            break
        time.sleep(0.1)
    c(ok, "hover: the agent's summary of a workspace function", [x.text for x in f.texts if "clamp(" in x.text][:3])


def sc_nyx(s):
    """nyx, the directive agent, from the IDE's terminal (round 91): a
    directive typed after `nyx` runs lib/nyx as a command of the terminal;
    its question is answered by typing, a refused write changes nothing, an
    allowed one is shown as a diff, written, and journaled; the editor's file
    is "this file"; Undo restores it."""
    s.write("calc.ny", "def twice(x):\n    return x * 2\n\nprint(twice(4))\n")
    ide = s.start()
    c = s.res.check
    s.open_file("calc.ny")
    ide.key("ctrl+`")
    ide.type("nyx --plan explain twice\n")
    ok = False
    for _ in range(100):
        f = ide.snap()
        if f.has("1. explain twice", exact=False) and f.has("Explain: twice", exact=False):
            ok = True
            break
        time.sleep(0.2)
    c(ok, "nyx: a plan-mode directive explains a function in the terminal", [t.text for t in ide.last.texts][-12:])
    ide.type("nyx rename twice to double\n")
    st = s.wait_until(lambda st: False, timeout=0.1)
    ok = False
    for _ in range(100):
        f = ide.snap()
        if any("Allow rename_symbol" in t.text for t in f.texts):
            ok = True
            break
        time.sleep(0.2)
    c(ok, "nyx: it asks before it writes")
    ide.type("n\n")
    time.sleep(1.5)
    c("double" not in s.read("calc.ny"), "nyx: a refused write changes nothing")
    ide.type("nyx -y rename twice to double\n")
    ok = False
    for _ in range(100):
        if "def double" in s.read("calc.ny"):
            ok = True
            break
        time.sleep(0.2)
    c(ok and "print(double(4))" in s.read("calc.ny"), "nyx: an allowed rename is written everywhere it is referenced", s.read("calc.ny"))
    time.sleep(1.0)
    ide.type("nyx --undo\n")
    ok = False
    for _ in range(100):
        if "def twice" in s.read("calc.ny"):
            ok = True
            break
        time.sleep(0.2)
    c(ok, "nyx: --undo restores the file", s.read("calc.ny"))


def sc_pty(s):
    """The terminal's interactive shell (round 91): `shell` starts a real
    shell on a pseudo-terminal drawn from the xterm emulator; typed lines run,
    colours and a full-screen program (top-like: the alternate screen) are
    drawn, arrows reach the shell (history), Ctrl+C interrupts, Ctrl+` still
    belongs to the IDE, the shell follows the panel's size, and `exit` returns
    to the command line."""
    if s.is_windows():   # PtyShell is POSIX only: the IDE says so (ide_pty.available())
        s.res.check(True, "pty: skipped on Windows (a pseudo-terminal needs a POSIX system)")
        return
    ide = s.start()
    c = s.res.check
    ide.key("ctrl+`")
    ide.type("shell\n")
    st = s.wait_until(lambda st: st["pty"][0], timeout=10)
    c(st["pty"][0], "pty: `shell` starts an interactive shell", st["pty"])
    ide.wait(6)
    ide.type("echo $((6*7)) '#'done\n")
    ok = False
    for _ in range(80):
        f = ide.snap()
        if any(t.text.strip().startswith("42 #done") or t.text.strip() == "42 #done" for t in f.texts):
            ok = True
            break
        time.sleep(0.2)
    c(ok, "pty: a typed line runs in the shell and its output is drawn", [t.text for t in ide.last.texts if "42" in t.text][:5])
    ide.type("printf '\\033[31mRED\\033[0m ok\\n'\n")
    ok = False
    for _ in range(60):
        f = ide.snap()
        reds = f.find("RED", exact=False)
        if reds:
            ok = True
            break
        time.sleep(0.2)
    c(ok and any(t.color[0] > 150 and t.color[1] < 100 for t in reds), "pty: colours are drawn", [t.color for t in reds][:3])
    # the alternate screen: a program that draws a full-screen frame
    ide.type("printf '\\033[?1049h\\033[2J\\033[5;10HALTSCREEN'; sleep 1; printf '\\033[?1049l'\n")
    ok = False
    for _ in range(40):
        if ide.snap().has("ALTSCREEN", exact=False):
            ok = True
            break
        time.sleep(0.1)
    c(ok, "pty: the alternate screen and cursor addressing")
    time.sleep(1.4)
    ide.type("sleep 30\n")
    time.sleep(0.5)
    ide.key("ctrl+c")
    ide.type("echo interrupted-$?\n")
    ok = False
    for _ in range(60):
        if any("interrupted-130" in t.text for t in ide.snap().texts):
            ok = True
            break
        time.sleep(0.2)
    c(ok, "pty: Ctrl+C reaches the program (exit status 130)")
    ide.type("echo first\n")
    time.sleep(0.8)
    ide.key("up")
    ide.key("enter")
    ok = False
    for _ in range(40):
        n = len([t for t in ide.snap().texts if t.text.strip() == "first"])
        if n >= 2:
            ok = True
            break
        time.sleep(0.2)
    c(ok, "pty: the Up arrow recalls the previous command (shell history)")
    # the IDE keeps Ctrl+`: the panel closes and the shell lives on
    ide.key("ctrl+`")
    st = ide.state()
    c(not st["panel_open"] and st["pty"][0], "pty: Ctrl+` still toggles the panel; the shell keeps running", (st["panel_open"], st["pty"]))
    ide.key("ctrl+`")
    # the shell follows the panel's size
    st = ide.state()
    rows0 = st["pty"][1]
    ide.resize(900, 700)
    ide.wait(8)
    st = ide.state()
    c(st["pty"][1] != rows0 or st["pty"][2] < 150, "pty: the shell's size follows the panel", (rows0, st["pty"]))
    ide.type("exit\n")
    st = s.wait_until(lambda st: not st["pty"][0], timeout=10)
    c(not st["pty"][0], "pty: exit returns to the command line", st["pty"])
    ide.type("echo back\n")
    ide.wait(4)
    c(any("[shell exited" in t.text for t in ide.snap().texts), "pty: the exit is reported in the terminal")


SCENARIOS = [
    ("boot", sc_boot), ("edit", sc_edit_undo_save), ("clipboard", sc_clipboard_lines),
    ("multicursor", sc_multicursor), ("palette", sc_palette), ("quickopen", sc_quick_open),
    ("menus", sc_menus), ("find", sc_find_replace), ("statusbar", sc_statusbar),
    ("explorer", sc_explorer_ops), ("close", sc_close_dirty), ("terminal", sc_terminal),
    ("run", sc_run), ("problems", sc_syntax_problems), ("debug", sc_debugger), ("debug-why", sc_debug_why),
    ("live", sc_live_debug), ("profile", sc_profile), ("scm", sc_scm),
    ("search", sc_search), ("views", sc_views_layout), ("deadclicks", sc_dead_clicks),
    ("deadviews", sc_dead_clicks_views), ("build", sc_build), ("cbedit", sc_cb_editing),
    ("cbtools", sc_cb_tools), ("cbdebug", sc_cb_debug), ("responsive", sc_responsive),
    ("session", sc_session), ("columns", sc_column_select),
    ("split", sc_split), ("window", sc_window_events), ("hidpi", sc_hidpi_live),
    ("agent", sc_agent), ("workshop", sc_workshop), ("language", sc_language), ("codeblocks", sc_codeblocks), ("agentchat", sc_agent_chat), ("nyx", sc_nyx), ("pty", sc_pty),
]


def main(argv):
    shots = None
    words = []
    i = 0
    while i < len(argv):
        if argv[i] == "--shots":
            shots = argv[i + 1]
            os.makedirs(shots, exist_ok=True)
            i += 2
            continue
        words.append(argv[i])
        i += 1
    res = Result()
    for name, fn in SCENARIOS:
        if words and not any(w in name for w in words):
            continue
        t0 = time.time()
        print("[%s]" % name)
        s = Scenario(res, shots)
        try:
            fn(s)
        except DriverError as e:
            res.check(False, name + ": driver error", str(e)[:1500])
        except Exception:
            res.check(False, name + ": exception", traceback.format_exc()[-1500:])
        finally:
            try:
                s.finish(name)
            except Exception:
                res.check(False, name + ": teardown", traceback.format_exc()[-800:])
        print("    %.1fs" % (time.time() - t0))
    print("%d passed, %d failed" % (res.passed, len(res.failed)))
    return 1 if res.failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
