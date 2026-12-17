# nython: module
# lib/ide_pty.ny - the IDE terminal's real shell (round 91): a program run
# on a pseudo-terminal and drawn from lib/_nyvt.ny's xterm emulator, so
# interactive programs work (a shell with line editing and history, REPLs,
# top, less, vim, ssh, colours, cursor addressing, the alternate screen).
#
#   var sh = PtyShell("/path", 24, 80)      # $SHELL (or /bin/bash, /bin/sh)
#   sh.poll()                               # once per frame; True when the screen changed
#   sh.write_key("up")  /  sh.write_text("ls\r")
#   sh.cell(y, x)  ->  (char, fg, bg, flags)       sh.cursor()  ->  (y, x) or none
#   sh.resize(rows, cols)                   # TIOCSWINSZ: the program gets SIGWINCH
#   sh.close()
#
# Colours are xterm's: -1 the default, 0..255 the palette, 0x1000000|rgb
# truecolor (palette()/rgb_of() below give RGB for drawing). POSIX only.

import os
import sys
import select
import signal
import struct
try:                      # POSIX only: the IDE imports this module on Windows too (available() says no)
    import fcntl
    import termios
except ImportError:
    fcntl = termios = None
from _nyvt import Terminal

_ANSI = [(0, 0, 0), (205, 49, 49), (13, 188, 121), (229, 229, 16), (36, 114, 200), (188, 63, 188), (17, 168, 205), (229, 229, 229),
         (102, 102, 102), (241, 76, 76), (35, 209, 139), (245, 245, 67), (59, 142, 234), (214, 112, 214), (41, 184, 219), (255, 255, 255)]


def rgb_of(c):
    """(r, g, b) of an xterm colour number, or None for the default (-1)."""
    if c < 0:
        return None
    if c >= 0x1000000:
        return ((c >> 16) & 255, (c >> 8) & 255, c & 255)
    if c < 16:
        return _ANSI[c]
    if c < 232:
        n = c - 16
        lv = [0, 95, 135, 175, 215, 255]
        return (lv[n // 36], lv[(n // 6) % 6], lv[n % 6])
    g = 8 + (c - 232) * 10
    return (g, g, g)


def available():
    return os.name == "posix"


class PtyShell:
    def __init__(self, cwd, rows=24, cols=80, shell=None, argv=None, env=None):
        if not available():
            raise OSError("a pseudo-terminal needs a POSIX system")
        self.rows = rows
        self.cols = cols
        self.vt = Terminal(rows, cols)
        self.alive = True
        self.status = None
        self.bytes_in = 0
        self.title = ""
        sh = shell or os.environ.get("SHELL") or ("/bin/bash" if os.path.exists("/bin/bash") else "/bin/sh")
        args = argv if argv is not None else [sh]
        e = dict(os.environ)
        e["TERM"] = "xterm-256color"
        e["COLORTERM"] = "truecolor"
        e["LINES"] = str(rows)
        e["COLUMNS"] = str(cols)
        if env:
            e.update(env)
        self.pid, self.fd = os.forkpty()
        if self.pid == 0:
            try:
                if cwd:
                    os.chdir(cwd)
                os.execvpe(args[0], args, e)
            finally:
                os._exit(127)
        self._winsize(rows, cols)

    def _winsize(self, rows, cols):
        try:
            fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
        except OSError:
            pass

    def resize(self, rows, cols):
        if rows < 1 or cols < 1 or (rows == self.rows and cols == self.cols):
            return
        self.rows = rows
        self.cols = cols
        self.vt.resize(rows, cols)
        if self.alive:
            self._winsize(rows, cols)

    def poll(self, limit=64):
        """Reads what the program printed (never blocks); True when it did."""
        if not self.alive:
            return False
        changed = False
        n = 0
        while n < limit:
            n += 1
            try:
                r = select.select([self.fd], [], [], 0)[0]
            except (OSError, ValueError):
                self._reap()
                break
            if not r:
                break
            try:
                data = os.read(self.fd, 65536)
            except OSError:
                data = b""
            if not data:
                self._reap()
                break
            self.bytes_in += len(data)
            self.vt.feed(data)
            changed = True
            if self.vt.responses:
                self.write(self.vt.responses)
                self.vt.responses = b""
        if changed and self.vt.title != self.title:
            self.title = self.vt.title
        if self.alive:
            self._try_wait()
        return changed

    def _try_wait(self):
        try:
            pid, st = os.waitpid(self.pid, os.WNOHANG)
        except ChildProcessError:
            pid, st = self.pid, 0
        if pid == self.pid:
            self.status = os.waitstatus_to_exitcode(st) if hasattr(os, "waitstatus_to_exitcode") else st
            self.alive = False

    def _reap(self):
        if self.alive:
            try:
                pid, st = os.waitpid(self.pid, 0)
                self.status = os.waitstatus_to_exitcode(st) if hasattr(os, "waitstatus_to_exitcode") else st
            except (ChildProcessError, OSError):
                self.status = 0
            self.alive = False

    def write(self, data):
        if not self.alive:
            return
        if isinstance(data, str):
            data = data.encode("utf-8")
        try:
            while data:
                n = os.write(self.fd, data)
                data = data[n:]
        except OSError:
            pass

    def write_text(self, text):
        self.write(text)

    def write_key(self, name, shift=False, alt=False, ctrl=False):
        """A named key (xterm's bytes: arrows follow DECCKM) or a character."""
        self.write(self.vt.key(name, shift=shift, alt=alt, ctrl=ctrl))

    def paste(self, text):
        # bracketed paste when the program asked for it (readline, vim ...)
        if getattr(self.vt, "bracketed_paste", False):
            self.write("\x1b[200~" + text + "\x1b[201~")
        else:
            self.write(text.replace("\n", "\r"))

    def cell(self, y, x):
        return self.vt.raw(y, x)

    def cursor(self):
        return self.vt.cursor() if self.vt.cursor_visible else None

    def screen_text(self):
        return self.vt.text()

    def close(self):
        if self.fd >= 0:
            try:
                os.close(self.fd)
            except OSError:
                pass
            self.fd = -1
        if self.alive:
            try:
                os.kill(self.pid, signal.SIGHUP)
            except OSError:
                pass
            t = 0
            while self.alive and t < 20:
                self._try_wait()
                if self.alive:
                    import time
                    time.sleep(0.01)
                t += 1
            if self.alive:
                try:
                    os.kill(self.pid, signal.SIGKILL)
                    os.waitpid(self.pid, 0)
                except (OSError, ChildProcessError):
                    pass
                self.alive = False
