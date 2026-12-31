# nython: module    (import it by name: it runs in a module scope of its own)
# nython: python    (Python's binding rule: a name a function binds is its local - round 92)
# lib/nyinit/health.ny - health checks (tcp port, http GET, command) and the probe thread that runs one.

import os
import time
import socket
import threading


def check_tcp(host, port, timeout):
    """(ok, detail)"""
    try:
        s = socket.create_connection((host, port), timeout)
    except OSError as e:
        return False, "tcp %s:%s: %s" % (host, port, e)
    s.close()
    return True, "tcp %s:%s open" % (host, port)


def check_http(host, port, path, timeout, expect=(200,)):
    import http.client
    conn = http.client.HTTPConnection(host, port, timeout=timeout)
    try:
        conn.request("GET", path, headers={"User-Agent": "nyinit-health", "Connection": "close"})
        resp = conn.getresponse()
        resp.read(4096)
        if resp.status in expect:
            return True, "http %s" % resp.status
        return False, "http %s (wanted %s)" % (resp.status, "/".join(str(x) for x in expect))
    except (OSError, ValueError, http.client.HTTPException) as e:
        return False, "http %s:%s%s: %s" % (host, port, path, e)
    finally:
        try:
            conn.close()
        except Exception:
            pass


def check_command(argv, timeout, cwd=None, env=None):
    import subprocess
    try:
        r = subprocess.run(argv, cwd=cwd, env=env, timeout=timeout, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        return False, "command timed out after %ss" % timeout
    except OSError as e:
        return False, "command: %s" % e
    return r.returncode == 0, "command exited %s" % r.returncode


def run_check(h, cwd=None, env=None):
    """One check from a spec's normalized health dict -> (ok, detail)."""
    t = h["type"]
    if t == "tcp":
        return check_tcp(h["host"], h["port"], h["timeout"])
    if t == "http":
        return check_http(h["host"], h["port"], h["path"], h["timeout"], tuple(h["expect_status"]))
    return check_command(h["command"], h["timeout"], cwd, env)


class Probe:
    """Runs a service's check every `interval` seconds on a thread of its own (a slow or hanging
    check never delays the supervisor).  The state machine reads `ok_streak` (consecutive passes),
    `fail_streak` (consecutive failures) and `last`; checks inside `start_period` that fail count as
    nothing.  `stop()` ends the thread at its next wake-up."""

    def __init__(self, name, health, cwd=None, env=None, runner=None):
        self.name = name
        self.health = health
        self.cwd = cwd
        self.env = env
        self.runner = runner or run_check
        self.ok_streak = 0
        self.fail_streak = 0
        self.checks = 0
        self.last = None
        self.last_ok = None
        self._stop = threading.Event()
        self._born = time.monotonic()
        self._thread = threading.Thread(target=self._loop, daemon=True, name="nyinit-health-" + name)
        self._thread.start()

    def _loop(self):
        h = self.health
        while not self._stop.is_set():
            ok, detail = False, ""
            try:
                if h["type"] == "command":
                    ok, detail = self.runner(h, self.cwd, self.env)
                else:
                    ok, detail = self.runner(h)
            except Exception as e:
                ok, detail = False, "check raised %s: %s" % (type(e).__name__, e)
            if self._stop.is_set():
                break
            self.checks += 1
            self.last = detail
            self.last_ok = ok
            if ok:
                self.ok_streak += 1
                self.fail_streak = 0
            elif time.monotonic() - self._born >= h["start_period"]:
                self.fail_streak += 1
                self.ok_streak = 0
            self._stop.wait(h["interval"])

    def stop(self):
        self._stop.set()

    def snapshot(self):
        return {"type": self.health["type"], "ok": self.last_ok, "detail": self.last, "checks": self.checks,
                "ok_streak": self.ok_streak, "fail_streak": self.fail_streak}
