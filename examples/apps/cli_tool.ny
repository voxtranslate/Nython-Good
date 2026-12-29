# nython: python
# A command-line tool: argparse sub-commands, exit statuses, stdin/stdout filters, subprocess pipelines
# (Popen | Popen, check_output, run with timeout), and signal handling in a long-running worker
# (SIGTERM = clean shutdown with a state file, SIGINT = KeyboardInterrupt, SIGUSR1 = counter).
import argparse, os, sys, signal, subprocess, time, tempfile, json, threading

ENGINE = [sys.executable] + (["--vm"] if "--vm" in getattr(sys, "orig_argv", []) else [])
SELF = os.path.abspath(__file__)


def cmd_wc(a):
    tot = [0, 0, 0]
    for fn in a.files:
        with open(fn) as f:
            text = f.read()
        c = (text.count("\n"), len(text.split()), len(text))
        tot = [x + y for x, y in zip(tot, c)]
        print("%5d %5d %5d %s" % (c + (os.path.basename(fn),)))
    if len(a.files) > 1:
        print("%5d %5d %5d total" % tuple(tot))
    return 0


def cmd_upper(a):
    for line in sys.stdin:
        sys.stdout.write(line.upper())
    return 0


def cmd_worker(a):
    state = {"ticks": 0, "usr1": 0, "stopped_by": None}

    def on_term(signum, frame):
        state["stopped_by"] = "SIGTERM"
        raise SystemExit(0)

    def on_usr1(signum, frame):
        state["usr1"] += 1

    signal.signal(signal.SIGTERM, on_term)
    signal.signal(signal.SIGUSR1, on_usr1)
    print("ready", flush=True)
    try:
        while True:
            time.sleep(0.02)
            state["ticks"] += 1
    except KeyboardInterrupt:
        state["stopped_by"] = "SIGINT"
        print("interrupted", flush=True)
        return 130
    finally:
        with open(a.state, "w") as f:
            json.dump(state, f)
        print("state saved", flush=True)


def build_parser():
    p = argparse.ArgumentParser(prog="taskctl", description="demo tool")
    p.add_argument("-v", "--verbose", action="count", default=0)
    sub = p.add_subparsers(dest="cmd", required=True)
    w = sub.add_parser("wc", help="count lines/words/chars")
    w.add_argument("files", nargs="+")
    w.set_defaults(fn=cmd_wc)
    u = sub.add_parser("upper", help="uppercase stdin")
    u.set_defaults(fn=cmd_upper)
    k = sub.add_parser("worker", help="long-running worker")
    k.add_argument("--state", required=True)
    k.set_defaults(fn=cmd_worker)
    return p


def main(argv):
    a = build_parser().parse_args(argv)
    return a.fn(a)


def spawn(*args, **kw):
    return subprocess.Popen(ENGINE + [SELF] + list(args), **kw)


def driver():
    tmp = tempfile.mkdtemp()
    f1 = os.path.join(tmp, "a.txt")
    f2 = os.path.join(tmp, "b.txt")
    open(f1, "w").write("hello world\nsecond line here\n")
    open(f2, "w").write("one\ntwo\nthree\n")
    r = subprocess.run(ENGINE + [SELF, "wc", f1, f2], capture_output=True, text=True)
    print("wc rc:", r.returncode)
    print(r.stdout, end="")

    r = subprocess.run(ENGINE + [SELF, "upper"], input="mixed Case\nline 2\n", capture_output=True, text=True)
    print("upper:", r.stdout.split("\n")[:2], r.returncode)

    # argparse errors: exit status 2, usage on stderr
    r = subprocess.run(ENGINE + [SELF, "wc"], capture_output=True, text=True)
    print("missing arg rc:", r.returncode, "| msg:", r.stderr.strip().splitlines()[-1].split(": ", 1)[1])
    r = subprocess.run(ENGINE + [SELF, "bogus"], capture_output=True, text=True)
    print("bad command rc:", r.returncode)
    r = subprocess.run(ENGINE + [SELF, "--help"], capture_output=True, text=True)
    print("help rc:", r.returncode, "mentions subcommands:", all(w in r.stdout for w in ("wc", "upper", "worker")))

    # pipeline: producer | upper | consumer(sort -r via a second engine call)
    prod = subprocess.Popen(ENGINE + ["-c", "print('b\\na\\nc')"], stdout=subprocess.PIPE)
    up = spawn("upper", stdin=prod.stdout, stdout=subprocess.PIPE)
    prod.stdout.close()
    srt = subprocess.Popen(ENGINE + ["-c", "import sys; print(','.join(sorted(sys.stdin.read().split(), reverse=True)))"],
                           stdin=up.stdout, stdout=subprocess.PIPE, text=True)
    up.stdout.close()
    out, _ = srt.communicate(timeout=60)
    print("pipeline:", out.strip(), prod.wait(), up.wait(), srt.returncode)

    # check_output + failure + timeout
    print("check_output:", subprocess.check_output(ENGINE + ["-c", "print(6*7)"], text=True).strip())
    try:
        subprocess.check_output(ENGINE + ["-c", "import sys; sys.exit(3)"])
    except subprocess.CalledProcessError as e:
        print("CalledProcessError rc:", e.returncode)
    try:
        subprocess.run(ENGINE + ["-c", "import time; time.sleep(30)"], timeout=0.5)
    except subprocess.TimeoutExpired:
        print("timeout expired")

    if sys.platform == "win32":
        print("(signals skipped on Windows)")
    else:
        # SIGTERM -> clean shutdown with state, exit 0
        st = os.path.join(tmp, "s1.json")
        w = spawn("worker", "--state", st, stdout=subprocess.PIPE, text=True)
        print("worker said:", w.stdout.readline().strip())
        for _ in range(3):
            w.send_signal(signal.SIGUSR1)
            time.sleep(0.1)
        time.sleep(0.2)
        w.send_signal(signal.SIGTERM)
        rest = w.stdout.read().split()
        rc = w.wait(timeout=30)
        s = json.load(open(st))
        print("SIGTERM rc:", rc, "stdout:", rest, "usr1:", s["usr1"], "by:", s["stopped_by"], "ticked:", s["ticks"] > 3)
        # SIGINT -> KeyboardInterrupt -> returns 130
        st2 = os.path.join(tmp, "s2.json")
        w = spawn("worker", "--state", st2, stdout=subprocess.PIPE, text=True)
        w.stdout.readline()
        time.sleep(0.2)
        w.send_signal(signal.SIGINT)
        rest = w.stdout.read().split()
        rc = w.wait(timeout=30)
        s = json.load(open(st2))
        print("SIGINT rc:", rc, "stdout:", rest, "by:", s["stopped_by"])
        # SIGKILL: no cleanup, status is -9
        st3 = os.path.join(tmp, "s3.json")
        w = spawn("worker", "--state", st3, stdout=subprocess.PIPE, text=True)
        w.stdout.readline()
        w.kill()
        print("SIGKILL rc:", w.wait(timeout=30), "state file written:", os.path.exists(st3))
        w.stdout.close()
    for n in os.listdir(tmp):
        os.remove(os.path.join(tmp, n))
    os.rmdir(tmp)
    print("OK")


if len(sys.argv) > 1:
    sys.exit(main(sys.argv[1:]))
driver()
