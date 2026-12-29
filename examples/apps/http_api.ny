# nython: python
# A threaded JSON HTTP API (http.server + ThreadingMixIn) with a request log, and
# 8 concurrent clients (urllib + http.client) hammering it.  Passes under python3.
import json, threading, urllib.request, urllib.error, http.client
from http.server import BaseHTTPRequestHandler, HTTPServer
from socketserver import ThreadingMixIn

STORE = {}
LOG = []
LOCK = threading.Lock()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        pass

    def _send(self, code, obj):
        body = json.dumps(obj, sort_keys=True).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _log(self, status):
        with LOCK:
            LOG.append((self.command, self.path, status))

    def do_GET(self):
        if self.path == "/items":
            with LOCK:
                snapshot = dict(STORE)
            self._log(200)
            self._send(200, {"count": len(snapshot), "keys": sorted(snapshot)})
        elif self.path.startswith("/items/"):
            key = self.path[len("/items/"):]
            with LOCK:
                found = key in STORE
                val = STORE.get(key)
            if found:
                self._log(200)
                self._send(200, {"key": key, "value": val})
            else:
                self._log(404)
                self._send(404, {"error": "no such item", "key": key})
        else:
            self._log(404)
            self._send(404, {"error": "unknown route"})

    def do_PUT(self):
        n = int(self.headers.get("Content-Length", "0"))
        data = json.loads(self.rfile.read(n).decode())
        key = self.path.rsplit("/", 1)[-1]
        with LOCK:
            created = key not in STORE
            STORE[key] = data
        self._log(201 if created else 200)
        self._send(201 if created else 200, {"key": key, "created": created})

    def do_DELETE(self):
        key = self.path.rsplit("/", 1)[-1]
        with LOCK:
            existed = STORE.pop(key, None) is not None
        self._log(200 if existed else 404)
        self._send(200 if existed else 404, {"deleted": existed})


class Server(ThreadingMixIn, HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


srv = Server(("127.0.0.1", 0), Handler)
port = srv.server_address[1]
t = threading.Thread(target=srv.serve_forever, daemon=True)
t.start()
base = "http://127.0.0.1:%d" % port

errors = []


def worker(i):
    try:
        # urllib PUT
        for j in range(5):
            req = urllib.request.Request("%s/items/w%d_%d" % (base, i, j),
                                         data=json.dumps({"w": i, "j": j, "sq": j * j}).encode(),
                                         method="PUT", headers={"Content-Type": "application/json"})
            with urllib.request.urlopen(req) as r:
                assert r.status == 201, r.status
                assert json.loads(r.read())["created"] is True
        # http.client keep-alive connection: several GETs on one socket
        c = http.client.HTTPConnection("127.0.0.1", port)
        for j in range(5):
            c.request("GET", "/items/w%d_%d" % (i, j))
            r = c.getresponse()
            body = json.loads(r.read())
            assert r.status == 200 and body["value"]["sq"] == j * j, (r.status, body)
        c.request("GET", "/items/nope%d" % i)
        r = c.getresponse()
        r.read()
        assert r.status == 404
        c.close()
        # urllib error path
        try:
            urllib.request.urlopen(base + "/items/missing")
            errors.append("no HTTPError")
        except urllib.error.HTTPError as e:
            assert e.code == 404
            assert json.loads(e.read())["error"] == "no such item"
        # delete one
        req = urllib.request.Request("%s/items/w%d_0" % (base, i), method="DELETE")
        with urllib.request.urlopen(req) as r:
            assert json.loads(r.read())["deleted"] is True
    except Exception as e:
        errors.append("worker %d: %s: %s" % (i, type(e).__name__, e))


threads = [threading.Thread(target=worker, args=(i,)) for i in range(8)]
for th in threads:
    th.start()
for th in threads:
    th.join()

with urllib.request.urlopen(base + "/items") as r:
    final = json.loads(r.read())

srv.shutdown()
srv.server_close()

print("errors:", errors)
print("final count:", final["count"])
print("first keys:", final["keys"][:4])
by_method = {}
by_status = {}
for m, p, s in LOG:
    by_method[m] = by_method.get(m, 0) + 1
    by_status[s] = by_status.get(s, 0) + 1
print("log entries:", len(LOG))
print("by method:", sorted(by_method.items()))
print("by status:", sorted(by_status.items()))
assert not errors
assert final["count"] == 8 * 4
assert len(LOG) == 8 * (5 + 5 + 1 + 1 + 1) + 1
print("OK")
