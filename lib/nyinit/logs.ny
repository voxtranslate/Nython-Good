# nython: module    (import it by name: it runs in a module scope of its own)
# nython: python    (Python's binding rule: a name a function binds is its local - round 92)
# lib/nyinit/logs.ny - a service's captured output: files that rotate by size, and a tail reader.

import os
import collections


def as_bytes(x):
    if isinstance(x, (bytes, bytearray)):
        return bytes(x)
    if x is None:
        return b""
    return str(x).encode("utf-8", "surrogateescape")


class RotatingLog:
    """`path` is written until it would pass `max_bytes`; then path -> path.1 -> path.2 ... (at most
    `backups` of them, the oldest dropped).  A chunk that straddles the limit is split, so no file is
    ever larger than max_bytes (max_bytes = 0: never rotate).  Every write goes to the file at once
    (opened and closed per write: a rotation by another tool, or a deleted file, is picked up)."""

    def __init__(self, path, max_bytes=1 << 20, backups=3):
        self.path = path
        self.max_bytes = max_bytes
        self.backups = backups
        self.rotations = 0
        self.written = 0
        d = os.path.dirname(path)
        if d:
            os.makedirs(d, exist_ok=True)
        try:
            self.size = os.path.getsize(path)
        except OSError:
            self.size = 0

    def write(self, data):
        data = as_bytes(data)
        while data:
            if self.max_bytes > 0:
                room = self.max_bytes - self.size
                if room <= 0:
                    self.rotate()
                    continue
                chunk, data = data[:room], data[room:]
            else:
                chunk, data = data, b""
            with open(self.path, "ab") as f:
                f.write(chunk)
            self.size += len(chunk)
            self.written += len(chunk)

    def rotate(self):
        if self.backups > 0:
            for i in range(self.backups, 0, -1):
                src = self.path if i == 1 else "%s.%d" % (self.path, i - 1)
                dst = "%s.%d" % (self.path, i)
                if os.path.exists(src):
                    if os.path.exists(dst):
                        os.remove(dst)
                    os.rename(src, dst)
        else:
            try:
                os.remove(self.path)
            except OSError:
                pass
        self.size = 0
        self.rotations += 1

    def files(self):
        """Existing files, oldest first."""
        out = []
        for i in range(self.backups, 0, -1):
            p = "%s.%d" % (self.path, i)
            if os.path.exists(p):
                out.append(p)
        if os.path.exists(self.path):
            out.append(self.path)
        return out


def tail_lines(paths, n):
    """The last `n` lines of the files `paths` (oldest first), as text."""
    lines = collections.deque(maxlen=max(n, 1))
    for p in paths:
        try:
            with open(p, "rb") as f:
                data = f.read()
        except OSError:
            continue
        for ln in data.decode("utf-8", "replace").splitlines():
            lines.append(ln)
    return list(lines)[-n:] if n > 0 else []


class LineSplitter:
    """Chunks of a pipe -> whole lines (a partial last line waits for its newline)."""

    def __init__(self):
        self.pending = b""

    def feed(self, data):
        self.pending += as_bytes(data)
        parts = self.pending.split(b"\n")
        self.pending = parts.pop()
        return [p.decode("utf-8", "replace").rstrip("\r") for p in parts]

    def flush(self):
        if self.pending:
            out = self.pending.decode("utf-8", "replace")
            self.pending = b""
            return [out]
        return []
