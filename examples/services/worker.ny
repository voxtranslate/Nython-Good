# nython: python
# examples/services/worker.ny - the worker of webstack.toml: fetches the web server's front page every
# WORKER_PERIOD seconds and logs the size (it would fail, and be restarted, if web were not up).
import os
import sys
import time
import urllib.request

url = os.environ.get("WORKER_URL", "http://127.0.0.1:8080/")
period = float(os.environ.get("WORKER_PERIOD", "1"))
n = 0
while True:
    with urllib.request.urlopen(url, timeout=5) as r:
        body = r.read()
    n += 1
    print("worker: fetch %d: %d bytes from %s" % (n, len(body), url))
    sys.stdout.flush()
    time.sleep(period)
