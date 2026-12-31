# nython: module    (import it by name: it runs in a module scope of its own)
# nython: python    (Python's binding rule: a name a function binds is its local - round 92)
# lib/nyinit/control.ny - the control channel: line-delimited JSON over a unix socket (POSIX) or
# 127.0.0.1 TCP (elsewhere, or when the socket path would be too long).
#
#   request   {"op": "status", "name": "web", ...}\n          one request per connection
#   response  {"ok": true, "result": ...}\n   or   {"ok": false, "error": "..."}\n
#
# `<runtime_dir>/control.json` says where to connect (kind, path or host+port, a token for TCP, the
# supervisor's pid).  The unix socket is mode 0600; a TCP listener answers only requests that carry
# the token, which lives in that file (readable by its owner only).

import os
import sys
import json
import time
import socket
import threading
import secrets

MAX_REQUEST = 1 << 20


class CtlError(Exception):
    """The supervisor could not be reached, or refused the request (the message is its own)."""


def control_file(runtime_dir):
    return os.path.join(runtime_dir, "control.json")


class ControlServer:
    def __init__(self, sup, runtime_dir=None, mode="auto"):
        self.sup = sup
        self.runtime_dir = runtime_dir or sup.runtime_dir
        self.mode = mode
        self.kind = None
        self.path = None
        self.host = "127.0.0.1"
        self.port = None
        self.token = None
        self._sock = None
        self._thread = None
        self._stop = threading.Event()
        self.requests = 0

    def start(self):
        os.makedirs(self.runtime_dir, exist_ok=True)
        sock_path = os.path.join(self.runtime_dir, "control.sock")
        use_unix = (self.mode in ("auto", "unix") and hasattr(socket, "AF_UNIX") and sys.platform != "win32"
                    and len(sock_path) < 100)
        if self.mode == "unix" and not use_unix:
            raise CtlError("a unix socket is not possible here (%s)" % sock_path)
        if use_unix:
            try:
                os.remove(sock_path)
            except OSError:
                pass
            s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            old = os.umask(0o177)
            try:
                s.bind(sock_path)
            finally:
                os.umask(old)
            self.kind, self.path = "unix", sock_path
        else:
            s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            s.bind((self.host, 0))
            self.kind, self.port = "tcp", s.getsockname()[1]
            self.token = secrets.token_hex(16)
        s.listen(16)
        s.settimeout(0.2)
        self._sock = s
        info = {"kind": self.kind, "path": self.path, "host": self.host, "port": self.port,
                "token": self.token, "pid": os.getpid()}
        tmp = control_file(self.runtime_dir) + ".tmp"
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        try:
            os.write(fd, json.dumps(info).encode())
        finally:
            os.close(fd)
        os.replace(tmp, control_file(self.runtime_dir))
        self._thread = threading.Thread(target=self._accept_loop, daemon=True, name="nyinit-control")
        self._thread.start()
        return info

    def _accept_loop(self):
        while not self._stop.is_set():
            try:
                conn, _ = self._sock.accept()
            except socket.timeout:
                continue
            except OSError:
                if self._stop.is_set():
                    return
                time.sleep(0.05)
                continue
            threading.Thread(target=self._serve, args=(conn,), daemon=True).start()

    def _serve(self, conn):
        try:
            conn.settimeout(10.0)
            buf = b""
            while b"\n" not in buf and len(buf) < MAX_REQUEST:
                chunk = conn.recv(65536)
                if not chunk:
                    break
                buf += chunk
            line = buf.split(b"\n", 1)[0]
            try:
                req = json.loads(line.decode("utf-8"))
                if not isinstance(req, dict):
                    raise ValueError("a request is a JSON object")
            except ValueError as e:
                self._reply(conn, {"ok": False, "error": "bad request: %s" % e})
                return
            if self.kind == "tcp" and req.get("token") != self.token:
                self._reply(conn, {"ok": False, "error": "bad token"})
                return
            self.requests += 1
            try:
                result = self.sup.dispatch(req)
                self._reply(conn, {"ok": True, "result": result})
            except Exception as e:
                self._reply(conn, {"ok": False, "error": "%s" % (e,), "type": type(e).__name__})
        except OSError:
            pass
        finally:
            try:
                conn.close()
            except OSError:
                pass

    def _reply(self, conn, obj):
        conn.sendall((json.dumps(obj, default=str) + "\n").encode("utf-8"))

    def stop(self):
        self._stop.set()
        s, self._sock = self._sock, None
        if s is not None:
            try:
                s.close()
            except OSError:
                pass
        t, self._thread = self._thread, None
        if t is not None:
            t.join(timeout=1.0)
        for p in (self.path, control_file(self.runtime_dir)):
            if p:
                try:
                    os.remove(p)
                except OSError:
                    pass


class Client:
    """Talk to a running supervisor: `Client(runtime_dir).call("status", name="web")`."""

    def __init__(self, runtime_dir, timeout=60.0):
        self.runtime_dir = os.path.abspath(runtime_dir)
        self.timeout = timeout

    def info(self):
        try:
            with open(control_file(self.runtime_dir), "r") as f:
                return json.loads(f.read())
        except (OSError, ValueError):
            raise CtlError("no supervisor is running here (%s is missing)" % control_file(self.runtime_dir))

    def call(self, op, timeout=None, **args):
        info = self.info()
        req = dict(args)
        req["op"] = op
        if info["kind"] == "tcp":
            req["token"] = info["token"]
        t = self.timeout if timeout is None else timeout
        try:
            if info["kind"] == "unix":
                s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                s.settimeout(t)
                s.connect(info["path"])
            else:
                s = socket.create_connection((info["host"], info["port"]), t)
                s.settimeout(t)
        except OSError as e:
            raise CtlError("cannot reach the supervisor (pid %s): %s" % (info.get("pid"), e))
        try:
            s.sendall((json.dumps(req) + "\n").encode("utf-8"))
            buf = b""
            while b"\n" not in buf:
                chunk = s.recv(65536)
                if not chunk:
                    break
                buf += chunk
        except (OSError, socket.timeout) as e:
            raise CtlError("the supervisor did not answer: %s" % e)
        finally:
            s.close()
        if not buf:
            raise CtlError("the supervisor closed the connection without an answer")
        resp = json.loads(buf.split(b"\n", 1)[0].decode("utf-8"))
        if not resp.get("ok"):
            raise CtlError(resp.get("error", "failed"))
        return resp.get("result")

    def alive(self):
        try:
            return bool(self.call("ping", timeout=2.0).get("pong"))
        except CtlError:
            return False
