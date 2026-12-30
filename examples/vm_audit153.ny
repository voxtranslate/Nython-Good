# nython: python
# examples/vm_audit153.ny - round 92, agent E: nyx on real tasks. A scratch project (real programs, a git repository) is given
# ~60 directives in plain words and the RESULT is checked: files changed exactly as asked (and nothing else), the programs
# still run, the generated tests really run, rejected edits leave the bytes untouched, the gate/plan/auto/yes/undo/journal
# paths, an audit policy that denies a tool, and the machine directives against real processes (a busy child, a listening
# socket, a detached limit helper, the autopilot, a typed-confirmation disk clean-up).
# Nothing here signals a process the test did not start: "kill the biggest hog" is only ever answered "no".
import os, sys, json, time, signal, socket, shutil, tempfile, subprocess

passed = 0
failed = 0


def check(name, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("FAIL %s %s" % (name, str(detail)[:500]))


try:
    import psutil
    import nysys
except Exception as e:
    print("(nyx machine directives need psutil: skipped: %s)" % e)
    print("Results: 0 passed, 0 failed")
    print("=== VM_AUDIT153 PASSED ===")
    raise SystemExit(0)
import nyx

POSIX = not sys.platform.startswith("win")
ROOT = tempfile.mkdtemp(prefix="nyx153_")
HOME = tempfile.mkdtemp(prefix="nyx153h_")
os.environ["NYSYS_HOME"] = HOME
P = os.path.join(ROOT, "proj")
os.mkdir(P)

FILES = {
    "geometry.ny": '''# geometry helpers
def clamp(x, lo, hi):
    if x < lo:
        return lo
    if x > hi:
        return hi
    return x


def area(w, h):
    return w * h


def perimeter(w, h):
    return 2 * (w + h)


def is_even(n):
    return n % 2 == 0


class Rect:
    def __init__(self, w, h):
        self.w = w
        self.h = h

    def area(self):
        return area(self.w, self.h)

    def scale(self, k):
        return Rect(self.w * k, self.h * k)
''',
    "config.ny": '''# a tiny key=value config reader
def parse_cfg(text):
    out = {}
    for line in text.split("\\n"):
        line = line.strip()
        if line == "" or line.startswith("#"):
            continue
        k, v = line.split("=")
        out[k.strip()] = v.strip()
    return out


def load_cfg(path):
    return parse_cfg(read_file(path))
''',
    "app.ny": '''import "geometry.ny"
import "config.ny"

# TODO: read the size from the config file
var cfg = parse_cfg("w = 4\\nh = 5\\n")
var r = Rect(int(cfg["w"]), int(cfg["h"]))
print("area", r.area())
print("clamped", clamp(15, 0, 10))
print("perimeter", perimeter(4, 5))
''',
    "notes.ny": '''print("parse_cfg is the old name of the reader")
# parse_cfg: see config.ny
''',
    "test_geometry.ny": '''import "geometry.ny"
var passed = 0
var failed = 0
def check(name, cond):
    if cond:
        passed = passed + 1
    else:
        failed = failed + 1
        print("FAIL", name)
check("clamp low", clamp(-1, 0, 10) == 0)
check("clamp high", clamp(11, 0, 10) == 10)
check("area", area(3, 4) == 12)
check("even", is_even(4))
print("Results:", passed, "passed,", failed, "failed")
''',
    "broken_colon.ny": 'x = 3\nif x == 3\n    print("three")\nprint("done")\n',
    "broken_paren.ny": 'print("hi"\nprint("there")\n',
    "broken_hard.ny": 'def oops(x:\n    return x + 1\nprint(oops(2))\n',
    "smelly.ny": 'def f(x):\n    try:\n        return 1 / x\n    except:\n        return None\n\nif f(2) == None:\n    print("none")\n',
    "messy.ny": 'def add(a,b):\n    return a+b\nx=add( 1,2 )\nprint(x)\n',
}
for name, text in FILES.items():
    with open(os.path.join(P, name), "w") as f:
        f.write(text)
NY = sys.executable


def sh(args, cwd=P, input=None, timeout=120, env=None):
    e = dict(os.environ)
    if env:
        e.update(env)
    return subprocess.run(args, cwd=cwd, capture_output=True, text=True, timeout=timeout, input=input, env=e)


sh(["git", "init", "-q", "."])
sh(["git", "config", "user.email", "t@example.com"])
sh(["git", "config", "user.name", "tester"])
sh(["git", "add", "-A"])
sh(["git", "commit", "-q", "-m", "initial"])


def rd(name):
    with open(os.path.join(P, name)) as f:
        return f.read()


def runs(name, *args):
    r = sh([NY, os.path.join(P, name)] + list(args))
    return r.returncode, r.stdout


class Run:
    def __init__(self, mode="yes", answers=None, root=P):
        self.lines = []
        self.questions = []
        self.answers = answers or {}
        self.ag = nyx.Agent(root, mode, "offline", self.lines.append, self.ask)

    def ask(self, q):
        self.questions.append(q)
        for k, v in self.answers.items():
            if k in q:
                return v
        return "n"

    def __call__(self, directive):
        del self.lines[:]
        ok = self.ag.run(directive)
        return ok, "\n".join(self.lines)

    def plan(self, directive):
        return [(s.tool, s.args) for s in self.ag.plan(directive).steps]


ny = Run("yes")
snap0 = dict((n, rd(n)) for n in FILES)

# ---- reading the code: answers checked against what the code is --------------------------------------------------
ok, t = ny("run app.ny")
check("run app.ny: exit 0, the program's output", ok and "exit 0" in t and "area 20" in t and "clamped 10" in t and "perimeter 18" in t, t)
ok, t = ny("explain clamp")
check("explain clamp: signature, location, returns, purity", ok and "clamp(x, lo, hi)" in t and "geometry.ny:2" in t and "Returns" in t and "pure" in t, t)
ok, t = ny("who calls area")
check("who calls area: the method and the test", ok and "Rect.area" in t and "geometry.ny" in t, t)
ok, t = ny("where is parse_cfg defined")
check("where is parse_cfg defined: config.ny:2", ok and "config.ny:2" in t, t)
ok, t = ny("where is clamp used")
check("where is clamp used: app.ny and the tests", ok and "app.ny:8" in t and "test_geometry.ny" in t and "geometry.ny:2" in t, t)
ok, t = ny("who uses Rect")
check("who uses Rect: references", ok and "reference(s) to Rect" in t and "app.ny:6" in t, t)
ok, t = ny("show line 2-4 of geometry.ny")
check("show lines 2-4 of a file", ok and "def clamp" in t and "return lo" in t and "def area" not in t, t)
ok, t = ny("list the functions in config.ny")
check("list the functions of a file: its outline", ok and "parse_cfg" in t and "load_cfg" in t, t)
ok, t = ny("list the todos")
check("list the todos: the TODO tag with its line", ok and "app.ny" in t and "read the size" in t, t)
ok, t = ny("find \"parse_cfg\"")
check("find text: every file it is in", ok and "app.ny:5" in t and "config.ny:2" in t and "notes.ny" in t, t)
ok, t = ny("show the project overview")
check("project overview: counts and the largest files", ok and ".ny 10" in t and "geometry.ny" in t and "largest code files" in t, t)
ok, t = ny("which functions are never called")
check("unused: finds the function nothing refers to", ok and "load_cfg" in t and "clamp is never" not in t and "area is never" not in t, t)
ok, t = ny("is there a bug in smelly.ny")
check("review finds the bare except and == None", ok and "bare" in t.lower() and "none" in t.lower(), t)
PH = ("show git status", "show me the diff", "what does load_cfg return", "how many lines of code are there", "find dead code",
      "what is wrong with broken_colon.ny", "list all .ny files", "summarize the project", "tidy messy.ny", "who uses clamp")
got = [ny.plan(d)[0][0] for d in PH]
check("planner: ten phrasings reach the right tool", got == ["git_status", "git_diff", "explain", "project_info", "unused", "check", "list_files", "project_info", "format_file", "find_references"], got)
check("reading changed nothing", all(rd(n) == snap0[n] for n in FILES))

# ---- changing the code ---------------------------------------------------------------------------------------------
ok, t = ny("rename parse_cfg to parse_config")
check("rename: the function and its callers, in every file", ok and "parse_config" in rd("config.ny") and "parse_config" in rd("app.ny") and "parse_cfg(" not in rd("config.ny") + rd("app.ny"), t)
check("rename: a string and a comment are left alone", 'print("parse_cfg is the old name of the reader")' in rd("notes.ny") and "# parse_cfg: see config.ny" in rd("notes.ny"), rd("notes.ny"))
check("rename: the program still runs and prints the same", runs("app.ny") == (0, "area 20\nclamped 10\nperimeter 18\n"), runs("app.ny"))
check("rename: nothing else changed", rd("geometry.ny") == snap0["geometry.ny"] and rd("test_geometry.ny") == snap0["test_geometry.ny"])
ok, t = ny("undo")
check("undo restores every file byte for byte", ok and all(rd(n) == snap0[n] for n in FILES), t)
ny("rename parse_cfg to parse_config")
ok, t = ny("rename Rect to Rectangle")
check("rename a class: definition and uses", ok and "class Rectangle" in rd("geometry.ny") and "Rectangle(self.w * k" in rd("geometry.ny") and "Rectangle(int(" in rd("app.ny"), rd("geometry.ny"))
check("rename: the program still runs", runs("app.ny")[0] == 0 and "area 20" in runs("app.ny")[1])
ok, t = ny("add docstrings to geometry.ny")
g = rd("geometry.ny")
check("docstrings: every public function got one", ok and g.count('"""') >= 2 * 4 and 'def clamp(x, lo, hi):\n    """' in g and 'def area(w, h):\n    """' in g and 'def is_even(n):\n    """' in g, g)
check("docstrings: the code is otherwise as it was, and the program runs", "return 2 * (w + h)" in g and runs("app.ny")[0] == 0 and runs("test_geometry.ny")[1].strip().endswith("Results: 4 passed, 0 failed"), runs("test_geometry.ny"))
ok, t = ny("write tests for clamp")
tf = [n for n in os.listdir(P) if n.startswith("test_") and "clamp" in n]
check("generated tests: a file was written and they ran OK", ok and len(tf) == 1 and "OK" in t and "Ran " in t, t)
rr = sh([NY, os.path.join(P, tf[0])]) if tf else None
check("... and the file runs on its own (unittest says OK on stderr)", rr is not None and rr.returncode == 0 and "OK" in rr.stderr and "Ran 20 tests" in rr.stderr, rr and rr.stderr)
ok, t = ny("run the tests")
check("run the tests: both files pass", ok and "2 passed, 0 failed" in t, t)
with open(os.path.join(P, "test_failing.ny"), "w") as f:
    f.write('import "geometry.ny"\nvar passed = 0\nvar failed = 0\nif clamp(5, 0, 3) == 5:\n    passed = passed + 1\nelse:\n    failed = failed + 1\n    print("FAIL clamp")\nprint("Results:", passed, "passed,", failed, "failed")\n')
ok, t = ny("run the tests")
check("run the tests: a failing test file is reported", "FAIL test_failing.ny" in t and "1 failed" in t, t)
os.remove(os.path.join(P, "test_failing.ny"))

ok, t = ny("fix broken_colon.ny and run it")
check("fix: the missing colon is repaired and the program runs", ok and rd("broken_colon.ny") == 'x = 3\nif x == 3:\n    print("three")\nprint("done")\n' and "three" in t and "done" in t, t + rd("broken_colon.ny"))
ok, t = ny("fix broken_paren.ny")
check("fix: the unclosed parenthesis", ok and rd("broken_paren.ny") == 'print("hi")\nprint("there")\n', t)
before = rd("broken_hard.ny")
ok, t = ny("fix broken_hard.ny")
check("fix: what cannot be repaired is a failure and the file is untouched", (not ok) and rd("broken_hard.ny") == before and "needs a human" in t, t)
ok, t = ny("check the syntax")
check("check: names the file that does not parse, with line and column", "broken_hard.ny:2:" in t and "broken_colon.ny" not in t, t)
ok, t = ny("format messy.ny")
check("format: whitespace normalised, the program's output unchanged", ok and rd("messy.ny") != snap0["messy.ny"] and runs("messy.ny") == (0, "3\n"), rd("messy.ny"))
ok, t = ny("format messy.ny")
check("format twice changes nothing more", ok and "0 line(s) changed" in t, t)
ok, t = ny("replace perimeter with outline")
check("replace: every whole word in every file", ok and "def outline" in rd("geometry.ny") and "outline(4, 5)" in rd("app.ny") and "perimeter" not in rd("geometry.ny"), t)
check("replace: the program still runs", runs("app.ny")[0] == 0 and "outline 18" in runs("app.ny")[1], runs("app.ny"))
before = rd("geometry.ny")
ok, t = ny("replace \"lo, hi\" with \"lo,, hi\" in geometry.ny")
check("an edit that would stop the file from parsing is refused, the bytes are untouched", (not ok) and rd("geometry.ny") == before and "not written" in t, t)
ok, t = ny("create class Stack with fields items and methods push(x), pop in stack.ny")
st = rd("stack.ny") if os.path.exists(os.path.join(P, "stack.ny")) else ""
check("create class: written, has the fields and methods", ok and "class Stack" in st and "def push(self, x)" in st and "def pop(self)" in st and "self.items = items" in st, t)
ok, t = ny("create function double(n) that returns n times 2 in mathx.ny")
with open(os.path.join(P, "drv.ny"), "w") as f:
    f.write('import "mathx.ny"\nprint(double(21))\n')
check("create function: it computes", ok and runs("drv.ny") == (0, "42\n"), (t, runs("drv.ny")))
ok, t = ny("delete the file mathx.ny")
check("delete a file", ok and not os.path.exists(os.path.join(P, "mathx.ny")), t)
ok, t = ny("undo")
check("undo brings the deleted file back", ok and os.path.exists(os.path.join(P, "mathx.ny")) and "return n * 2" in rd("mathx.ny"), t)
os.remove(os.path.join(P, "drv.ny"))

# ---- git ---------------------------------------------------------------------------------------------------------------
ok, t = ny("git status")
check("git status lists the modified files", ok and "app.ny" in t and "config.ny" in t and "geometry.ny" in t, t)
ok, t = ny("show me the diff")
check("the diff shows a hunk of the rename", ok and "+var cfg = parse_config" in t and "-var cfg = parse_cfg" in t, t[:400])
ok, t = ny("commit the changes with message \"nyx: rename and docstrings\"")
log = sh(["git", "log", "--oneline"]).stdout
check("commit: the message is in the log and the tree is clean", ok and "nyx: rename and docstrings" in log and sh(["git", "status", "--porcelain"]).stdout.strip() == "", log)
check("the nyx journal is never part of the history", ".nyx" not in sh(["git", "ls-files"]).stdout)

# ---- files and branches by plain words ---------------------------------------------------------------------------
ok, t = ny("create a file called hello.txt with hello world")
check("create a file with content", ok and rd("hello.txt") == "hello world\n", t)
ok, t = ny("append \"second line\" to hello.txt")
check("append a line", ok and rd("hello.txt") == "hello world\nsecond line\n", t)
ok, t = ny("delete line 1 of hello.txt")
check("delete a line", ok and rd("hello.txt") == "second line\n", t)
ok, t = ny("delete line 9 of hello.txt")
check("deleting a line that is not there fails and changes nothing", (not ok) and rd("hello.txt") == "second line\n", t)
ok, t = ny("create a branch called dev")
check("create a branch", sh(["git", "rev-parse", "--abbrev-ref", "HEAD"]).stdout.strip() == "dev", t)
sh(["git", "checkout", "-q", "-"])
os.remove(os.path.join(P, "hello.txt"))
PH2 = (("how much memory is free", "system_info"), ("check disk space", "system_info"), ("which process uses the most memory", "processes"),
       ("is port 8080 open", "listening_ports"), ("pause process 123", "kill_process"), ("lower the priority of process 123", "set_priority"),
       ("limit firefox to 30%", "limit_process"), ("what is eating my disk", "disk_candidates"), ("list large files", "largest_files"),
       ("show the last 5 commits", "git_log"), ("empty the trash", "free_disk"), ("start the autopilot live", "autopilot_start"),
       ("limit process 5 to 30% for 2 minutes in the background", "limit_process"), ("alert me when the disk is above 90%", "watch_alert"))
got = [(d, ny.plan(d)[0][0]) for d, _ in PH2]
check("machine phrasings reach the right tool", got == list(PH2), got)
pl = ny.plan("limit process 5 to 30% for 2 minutes in the background")[0][1]
check("... with duration and background parsed", pl == {"percent": 30, "seconds": 120, "pid": 5, "background": True}, pl)
pl = ny.plan("alert me when memory is below 10% for 5 minutes in the background")[0][1]
check("... and a below-threshold watch", pl["below"] is True and pl["seconds"] == 300 and pl["threshold"] == 10.0 and pl.get("background") is True, pl)

# ---- the gate, the modes, the journal, the audit policy ------------------------------------------------------------
before = rd("app.ny")
ask_no = Run("ask", {"Allow": "n"})
ok, t = ask_no("replace outline with perimeter")
check("ask mode: a refused write changes nothing and the step fails", (not ok) and rd("app.ny") == before and len(ask_no.questions) >= 1 and "Allow" in ask_no.questions[0], t)
ask_yes = Run("ask", {"Allow": "y"})
ok, t = ask_yes("replace outline with perimeter")
check("ask mode: an allowed write is made", ok and "perimeter(4, 5)" in rd("app.ny"), t)
plan = Run("plan")
before = rd("app.ny")
ok, t = plan("rename Rectangle to Rect")
check("plan mode shows the diff and writes nothing", "Rect" in t and "not run" in t and rd("app.ny") == before and "class Rectangle" in rd("geometry.ny"), t)
auto = Run("auto")
ok, t = auto("rename Rectangle to Rect")
check("auto mode writes without asking", ok and "class Rect:" in rd("geometry.ny") and auto.questions == [], (t, auto.questions))
ok, t = auto("run app.ny")
check("auto mode still asks before running code", auto.questions and "run_file" in auto.questions[0] and not ok, (t, auto.questions))
hist = ny.ag.session.history()
check("the journal has the change sets with their directives", len(hist) >= 6 and any("rename parse_cfg" in h[2] for h in hist), hist)
r = sh([NY, "-m", "nyx", "--log"])
check("nyx --log lists them from another process", r.returncode == 0 and "rename parse_cfg to parse_config" in r.stdout, r.stdout + r.stderr)
r = sh([NY, "-m", "nyx", "--undo"])
check("nyx --undo from another process reverts the last change set", r.returncode == 0 and "Undid" in r.stdout and "class Rectangle" in rd("geometry.ny"), r.stdout + r.stderr)
with open(os.path.join(P, "geometry.ny"), "a") as f:
    f.write("\n# edited by hand\n")
r = sh([NY, "-m", "nyx", "--undo"])
check("--undo refuses when a file changed since", "changed since" in r.stdout and r.returncode == 1, r.stdout + r.stderr)
r = sh([NY, "-m", "nyx", "--plan", "rename Rectangle to Shape"])
check("--plan on the command line writes nothing", "class Rectangle" in rd("geometry.ny") and "Shape" not in rd("geometry.ny"), r.stdout + r.stderr)
r = sh([NY, "-m", "nyx", "--auto", "rename Rectangle to Shape"])
check("--auto on the command line writes", "class Shape" in rd("geometry.ny"), r.stdout + r.stderr)
r = sh([NY, "-m", "nyx", "rename Shape to Rectangle"], input="n\n")
check("the default (ask) with 'n' on stdin refuses", "class Shape" in rd("geometry.ny") and "Allow" in r.stdout, r.stdout + r.stderr)
pol = os.path.join(ROOT, "deny.policy")
with open(pol, "w") as f:
    f.write('deny nyx.tool.git_commit message="no commits here"\n')
with open(os.path.join(P, "x.txt"), "w") as f:
    f.write("x\n")
n0 = sh(["git", "rev-list", "--count", "HEAD"]).stdout
r = sh([NY, "-m", "nyx", "--yes", "--policy", pol, "commit everything"])
check("an audit policy denies a tool whatever the mode says", "denied by the audit policy" in r.stdout and "no commits here" in r.stdout and sh(["git", "rev-list", "--count", "HEAD"]).stdout == n0, r.stdout + r.stderr)
r = sh([NY, "-m", "nyx", "--yes", "commit everything"])
check("... and without the policy the same directive commits", sh(["git", "rev-list", "--count", "HEAD"]).stdout != n0, r.stdout + r.stderr)

# ---- the machine ----------------------------------------------------------------------------------------------------------
if sys.platform.startswith("linux"):
    busy = subprocess.Popen([NY, "-c", "while True: pass"])
    time.sleep(0.4)
    try:
        sysrun = Run("yes")
        ok, t = sysrun("describe process %d" % busy.pid)
        check("describe process: its real pid, name and command line", ok and ("pid: %d" % busy.pid) in t and "while True" in t, t)
        ok, t = sysrun("pause process %d" % busy.pid)
        end = time.time() + 2
        while time.time() < end and psutil.Process(busy.pid).status() != psutil.STATUS_STOPPED:
            time.sleep(0.02)
        check("pause: the process is really stopped", ok and psutil.Process(busy.pid).status() == psutil.STATUS_STOPPED, t)
        ok, t = sysrun("resume process %d" % busy.pid)
        end = time.time() + 2
        while time.time() < end and psutil.Process(busy.pid).status() == psutil.STATUS_STOPPED:
            time.sleep(0.02)
        check("resume: it runs again", ok and psutil.Process(busy.pid).status() != psutil.STATUS_STOPPED, t)
        ok, t = sysrun("renice process %d to 7" % busy.pid)
        check("renice: the real niceness changed", ok and psutil.Process(busy.pid).nice() == 7, t)
        ok, t = sysrun("limit process %d to 30%% for 3 seconds" % busy.pid)
        check("limit (foreground): released and continued afterwards", ok and "released" in t and psutil.Process(busy.pid).status() != psutil.STATUS_STOPPED, t)
        ok, t = sysrun("limit process %d to 30%% for 30 seconds in the background" % busy.pid)
        check("limit in the background returns at once with a job", ok and "job limit-" in t, t)
        jid = t.split("job ")[1].split(" ")[0] if "job " in t else ""
        time.sleep(1.5)
        pr = psutil.Process(busy.pid)
        pr.cpu_percent(None)
        time.sleep(2.0)
        c = pr.cpu_percent(None)
        check("... the detached helper holds the process (%.0f%%)" % c, 5.0 <= c <= 50.0, c)
        ok, t = sysrun("list background jobs")
        check("jobs lists it", ok and jid in t and ("pid %d" % busy.pid) in t, t)
        ok, t = sysrun("stop job %s" % jid)
        time.sleep(0.3)
        check("stop job ends it; the process runs freely again", ok and "stopped" in t and psutil.Process(busy.pid).status() != psutil.STATUS_STOPPED, t)
        ok, t = sysrun("start the autopilot")
        check("start the autopilot: a dry-run helper", ok and "dry run" in t and "job autopilot-" in t, t)
        ok, t = sysrun("autopilot status")
        check("autopilot status: running, dry run", ok and "autopilot job" in t and "dry run" in t, t)
        ok, t = sysrun("show the autopilot policy")
        check("the policy shows dry_run and the allowed actions", ok and "dry_run: " in t and "allow_actions: ['renice', 'limit_cpu', 'stop']" in t, t)
        ok, t = sysrun("stop the autopilot")
        check("stop the autopilot", ok and "stopped" in t, t)
        ok, t = sysrun("autopilot status")
        check("... and it says it is not running", "not running" in t, t)
        ok, t = sysrun("terminate process %d" % busy.pid)
        busy.wait(5)
        check("terminate process: a real SIGTERM", ok and busy.returncode == -signal.SIGTERM, (t, busy.returncode))
    finally:
        if busy.poll() is None:
            busy.kill()
            busy.wait(5)
    srv = socket.socket()
    srv.bind(("127.0.0.1", 0))
    srv.listen(1)
    port = srv.getsockname()[1]
    ok, t = Run("yes")("which process is using port %d" % port)
    check("which process uses a port: ours, with its pid", ok and ("127.0.0.1:%d" % port) in t and str(os.getpid()) in t, t)
    ok, t = Run("yes")("show listening ports with their processes")
    check("listening ports: a table with our socket", ok and "PROTO" in t and str(port) in t, t[:300])
    srv.close()
    ok, t = Run("yes")("alert me when memory is above 0%")
    check("alert: an immediate ALERT with the value", ok and t.count("ALERT: memory is") == 1, t)
    ok, t = Run("yes")("alert me when memory is above 101% for 1 seconds")
    check("alert: nothing above 101%", ok and "no alert: memory stayed under 101" in t, t)
    ok, t = Run("yes")("what changed in the last hour")
    check("what changed: the alert, the job and the renice are in the record", ok and "alert" in t and "job_started" in t and "renice" in t, t)
    ok, t = Run("yes")("save power")
    check("save power: battery line and the cpu", ok and "battery:" in t and "cpu:" in t, t)
    ok, t = Run("plan")("kill the biggest memory hog")
    check("kill the biggest hog (plan): names it, kills nothing", "plan mode: would terminate" in t, t)
    hogrun = Run("yes")
    ok, t = hogrun("kill the biggest memory hog")
    hp = int(t.split("(pid ")[1].split(")")[0]) if "(pid " in t else -1
    check("kill the biggest hog asks first, even with yes; 'n' kills nothing", "not terminated" in t and hogrun.questions and "Terminate" in hogrun.questions[0] and hp > 1 and psutil.pid_exists(hp), (t, hogrun.questions))
    hogrun = Run("yes")
    ok, t = hogrun("limit the biggest cpu hog to 30% for 1 seconds")
    check("limiting 'the biggest hog' asks too", "not limited" in t and hogrun.questions and "Limit" in hogrun.questions[0], (t, hogrun.questions))

# ---- free disk space: candidates, a typed phrase, undo -------------------------------------------------------------------
# (the temporary directory is part of what disk_candidates scans: a private empty one keeps the scan to the fixture -
# a __pycache__ that earlier runs left in /tmp, as the caches of imported modules do, is no part of this test)
_private_tmp = os.path.join(ROOT, "tmpdir")
os.makedirs(_private_tmp)
tempfile.tempdir = _private_tmp
D = os.path.join(ROOT, "diskproj")
os.makedirs(os.path.join(D, "pkg", "__pycache__"))
os.makedirs(os.path.join(D, "build"))
with open(os.path.join(D, "pkg", "__pycache__", "m.pyc"), "wb") as f:
    f.write(b"\0" * (3 << 20))
with open(os.path.join(D, "build", "out.bin"), "wb") as f:
    f.write(b"\0" * (2 << 20))
with open(os.path.join(D, "keep.ny"), "w") as f:
    f.write("print(1)\n")
dr = Run("yes", root=D)
ok, t = dr("free some disk space")
check("free disk (look): lists the candidates with sizes, deletes nothing", ok and "pycache" in t and "regenerable" in t and "build" in t and "review" in t and "Nothing was deleted" in t and os.path.exists(os.path.join(D, "pkg", "__pycache__", "m.pyc")), t)
ok, t = Run("yes", {"DELETE": "no thanks"}, root=D)("delete the pycache")
check("free disk: a wrong confirmation deletes nothing", os.path.exists(os.path.join(D, "pkg", "__pycache__", "m.pyc")) and "not deleted" in t, t)
ok, t = Run("plan", root=D)("delete the pycache")
check("free disk (plan): shows, deletes nothing", os.path.exists(os.path.join(D, "pkg", "__pycache__")) and "plan mode" in t, t)
ok, t = Run("ask", {"Allow": "n"}, root=D)("delete the pycache")
check("free disk (ask, 'n'): the gate refuses", os.path.exists(os.path.join(D, "pkg", "__pycache__")), t)
ok, t = Run("yes", {"DELETE": "DELETE 1 ITEMS"}, root=D)("delete the pycache")
check("free disk: the typed phrase deletes the folder, only that", ok and not os.path.exists(os.path.join(D, "pkg", "__pycache__")) and os.path.exists(os.path.join(D, "build", "out.bin")) and os.path.exists(os.path.join(D, "keep.ny")), t)
cands = nysys.disk_candidates(roots=[D], home=False, tmp=False)
check("the library's candidates: only the build folder is left", [c["kind"] for c in cands] == ["build"], cands)
try:
    nysys.free_disk(cands, confirm="yes", dry_run=False)
    check("free_disk refuses without the exact phrase", False)
except nysys.Refused:
    check("free_disk refuses without the exact phrase", True)
fake = [{"path": os.path.join(D, "keep.ny"), "kind": "build", "size": 1, "safety": "review", "why": "", "files": 1, "age_days": 0, "id": 1}]
r = nysys.free_disk(fake, confirm=nysys.free_disk_phrase(fake), dry_run=False)
check("free_disk judges a path again: a source file called a 'build' is refused", r["deleted"] == [] and r["refused"] and os.path.exists(os.path.join(D, "keep.ny")), r)
link = os.path.join(D, "link_build")
os.symlink(os.path.join(D, "keep.ny"), link)
fake = [{"path": link, "kind": "build", "size": 1, "safety": "review", "why": "", "files": 1, "age_days": 0, "id": 1}]
r = nysys.free_disk(fake, confirm=nysys.free_disk_phrase(fake), dry_run=False)
check("free_disk never follows or deletes through a symbolic link", r["deleted"] == [] and os.path.exists(os.path.join(D, "keep.ny")), r)

with open(os.path.join(D, "old.log"), "w") as f:
    f.write("x" * 100000)
os.utime(os.path.join(D, "old.log"), (time.time() - 30 * 86400, time.time() - 30 * 86400))
ok, t = Run("yes", {"DELETE": "DELETE 1 ITEMS"}, root=D)("free disk space by deleting the logs")
check("free disk: a deleted text log is journaled", ok and not os.path.exists(os.path.join(D, "old.log")), t)
rr = sh([NY, "-m", "nyx", "--undo"], cwd=D)
check("... and nyx --undo restores it", os.path.exists(os.path.join(D, "old.log")) and os.path.getsize(os.path.join(D, "old.log")) == 100000, rr.stdout + rr.stderr)

# ---- phrasings that still do not parse (kept honest: they become questions to the index) ----------------------------------
for phrase in ("make the code faster", "convert app.ny to python", "move clamp to utils.ny"):
    tools = [x[0] for x in ny.plan(phrase)]
    check("not understood, so it asks the index instead of guessing: %r" % phrase, tools == ["ask"], tools)

shutil.rmtree(ROOT, ignore_errors=True)
shutil.rmtree(HOME, ignore_errors=True)
print("Results: %d passed, %d failed" % (passed, failed))
if failed:
    print("=== VM_AUDIT153 FAILED ===")
else:
    print("=== VM_AUDIT153 PASSED ===")
