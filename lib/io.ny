# nython: module    (import it by name: it runs in a module scope of its own)
# nython: python    (Python's binding rule: a name a function binds is its local - round 85)
# lib/io.ny - Python's io module (CPython 3.12): in-memory streams and the
# stream base classes.
#
#     import io
#     buf = io.StringIO(); print("hi", file=buf); buf.getvalue()
#     b = io.BytesIO(b"abc"); b.seek(0, io.SEEK_END); b.write(b"d")
#
# StringIO      text in memory: read(n), readline(limit), readlines(hint),
#               write, writelines, seek(pos, whence), tell, getvalue,
#               truncate, iteration, close/closed, with, readable/writable/
#               seekable, newline=None/""/"\n"/"\r"/"\r\n" as Python
#               translates and splits lines
# BytesIO       bytes in memory: the same, plus read1, readinto (into any
#               writable buffer: a memoryview's slice is filled in place),
#               getbuffer (a live memoryview of the contents: while one is
#               exported write/truncate/close raise BufferError, as
#               CPython's), and writes past the end padded with zeros
# TextIOWrapper text over a binary stream (encoding, errors, newline=None
#               reading universal newlines)
# IOBase, RawIOBase, BufferedIOBase, TextIOBase  base classes to subclass:
#               iteration, readlines, writelines, context management and the
#               closed checks come from IOBase as in Python
# UnsupportedOperation (OSError and ValueError), SEEK_SET/SEEK_CUR/SEEK_END,
# DEFAULT_BUFFER_SIZE, open (the builtin open), open_code, text_encoding,
# IncrementalNewlineDecoder (round 87: CPython's, from _pyio; doctest uses it)
#
# StringIO keeps appended text as a list of pieces and joins it only when
# something needs the whole text, so building a string with many write()
# calls is linear, not quadratic.
#
# Not here: FileIO, BufferedReader/Writer/Random/RWPair (open() returns the
# runtime's file objects - their write takes any bytes-like object and
# readinto fills any writable buffer, round 84).
# Note: print() writes to a StringIO given as file=; assigning sys.stdout
# does not redirect the print statement (the engines write to the process's
# standard output directly).

SEEK_SET = 0
SEEK_CUR = 1
SEEK_END = 2
DEFAULT_BUFFER_SIZE = 8192

open = open


class UnsupportedOperation(OSError, ValueError):
    pass


def text_encoding(encoding, stacklevel=2):
    """The encoding open() and TextIOWrapper use when none is given."""
    if encoding is not None:
        return encoding
    return "utf-8"


def open_code(path):
    """Opens the provided file with the intent to import the contents (round 83)."""
    if not isinstance(path, str):
        raise TypeError("open_code() argument 'path' must be str, not " + type(path).__name__)
    return open(path, "rb")


def _closed_error():
    raise ValueError("I/O operation on closed file")


# ── base classes ─────────────────────────────────────────────────────────────
class IOBase:
    """The abstract base class for all I/O classes."""

    _closed_flag = False

    def _unsupported(self, name):
        raise UnsupportedOperation(name)

    def seek(self, pos, whence=0):
        self._unsupported("seek")

    def tell(self):
        return self.seek(0, 1)

    def truncate(self, pos=None):
        self._unsupported("truncate")

    def flush(self):
        self._checkClosed()
        return None

    def close(self):
        if not self._closed_flag:
            try:
                self.flush()
            finally:
                self._closed_flag = True
        return None

    @property
    def closed(self):
        return self._closed_flag

    def _checkClosed(self, msg=None):
        if self.closed:
            raise ValueError("I/O operation on closed file." if msg is None else msg)

    def _checkReadable(self):
        if not self.readable():
            raise UnsupportedOperation("File or stream is not readable.")

    def _checkWritable(self):
        if not self.writable():
            raise UnsupportedOperation("File or stream is not writable.")

    def _checkSeekable(self):
        if not self.seekable():
            raise UnsupportedOperation("File or stream is not seekable.")

    def seekable(self):
        return False

    def readable(self):
        return False

    def writable(self):
        return False

    def __enter__(self):
        self._checkClosed()
        return self

    def __exit__(self, *args):
        self.close()
        return False

    def fileno(self):
        self._unsupported("fileno")

    def isatty(self):
        self._checkClosed()
        return False

    def readline(self, size=-1):
        """Read and return a line of bytes from the stream."""
        if size is None:
            size = -1
        out = bytearray()
        while size < 0 or len(out) < size:
            b = self.read(1)
            if not b:
                break
            out = out + b
            if b == b"\n":
                break
        return bytes(out)

    def __iter__(self):
        self._checkClosed()
        return self

    def __next__(self):
        line = self.readline()
        if not line:
            raise StopIteration()
        return line

    def readlines(self, hint=None):
        """Return a list of lines from the stream (stopping after hint
        characters/bytes when hint is given and positive)."""
        if hint is None or hint <= 0:
            return list(self)
        n = 0
        lines = []
        for line in self:
            lines.append(line)
            n = n + len(line)
            if n >= hint:
                break
        return lines

    def writelines(self, lines):
        """Write a list of lines to the stream."""
        self._checkClosed()
        for line in lines:
            self.write(line)
        return None


class RawIOBase(IOBase):
    """Base class for raw binary I/O."""

    def read(self, size=-1):
        if size is None:
            size = -1
        if size < 0:
            return self.readall()
        b = bytearray(size)
        n = self.readinto(b)
        if n is None:
            return None
        return bytes(b[0:n])

    def readall(self):
        res = bytearray()
        while True:
            data = self.read(DEFAULT_BUFFER_SIZE)
            if not data:
                break
            res = res + data
        return bytes(res)

    def readinto(self, b):
        self._unsupported("readinto")

    def write(self, b):
        self._unsupported("write")


class BufferedIOBase(IOBase):
    """Base class for buffered IO objects."""

    def read(self, size=-1):
        self._unsupported("read")

    def read1(self, size=-1):
        self._unsupported("read1")

    def readinto(self, b):
        # any writable buffer, filled in place (round 84)
        view = _ny_writable_view(b, "readinto() argument")
        try:
            data = self.read(len(view))
            n = len(data)
            view[0:n] = data
            return n
        finally:
            view.release()

    def readinto1(self, b):
        return self.readinto(b)

    def write(self, b):
        self._unsupported("write")

    def detach(self):
        self._unsupported("detach")


class TextIOBase(IOBase):
    """Base class for text I/O."""

    encoding = None
    errors = None
    newlines = None

    def read(self, size=-1):
        self._unsupported("read")

    def write(self, s):
        self._unsupported("write")

    def truncate(self, pos=None):
        self._unsupported("truncate")

    def readline(self, size=-1):
        self._unsupported("readline")

    def detach(self):
        self._unsupported("detach")


# ── StringIO ─────────────────────────────────────────────────────────────────
def _translate_in(s, newline):
    # what write() stores, given the stream's newline
    if newline is None:
        return s.replace("\r\n", "\n").replace("\r", "\n")
    if newline == "\r\n" or newline == "\r":
        return s.replace("\n", newline)
    return s


class StringIO(TextIOBase):
    """Text I/O implementation using an in-memory buffer."""

    def __init__(self, initial_value="", newline="\n"):
        if initial_value is not None and not isinstance(initial_value, str):
            raise TypeError("initial_value must be str or None, not " + type(initial_value).__name__)
        if newline is not None and not isinstance(newline, str):
            raise TypeError("newline must be str or None, not " + type(newline).__name__)
        if not (newline is None or newline == "" or newline == "\n" or newline == "\r" or newline == "\r\n"):
            raise ValueError("illegal newline value: " + repr(newline))
        self._newline = newline
        self._text = ""          # the joined part
        self._pieces = []        # appended after it, not yet joined
        self._lc = None          # [line start offsets, lines] of the text, for readline (dropped by every change)
        self._lk = 0             # the line the last readline took (a hint)
        self._len = 0
        self._pos = 0
        self._closed_flag = False
        self._seen = 0           # newline kinds seen (newline=None): 1 \r, 2 \n, 4 \r\n
        if initial_value:
            self.write(initial_value)
            self._pos = 0

    def _join(self):
        if len(self._pieces) > 0:
            self._text = self._text + "".join(self._pieces)
            self._pieces = []
        return self._text

    def _check(self):
        if self._closed_flag:
            raise ValueError("I/O operation on closed file")

    def _note_newlines(self, s):
        if "\r\n" in s:
            self._seen = self._seen | 4
            s = s.replace("\r\n", "")
        if "\r" in s:
            self._seen = self._seen | 1
        if "\n" in s:
            self._seen = self._seen | 2

    @property
    def newlines(self):
        if self._newline is not None:
            return None
        kinds = []
        if self._seen & 1:
            kinds.append("\r")
        if self._seen & 2:
            kinds.append("\n")
        if self._seen & 4:
            kinds.append("\r\n")
        if len(kinds) == 0:
            return None
        if len(kinds) == 1:
            return kinds[0]
        return tuple(kinds)

    @property
    def closed(self):
        return self._closed_flag

    @property
    def line_buffering(self):
        return False

    def close(self):
        self._closed_flag = True
        return None

    def readable(self):
        self._check()
        return True

    def writable(self):
        self._check()
        return True

    def seekable(self):
        self._check()
        return True

    def flush(self):
        self._check()
        return None

    def getvalue(self):
        """Retrieve the entire contents of the object."""
        self._check()
        return self._join()

    def write(self, s):
        """Write string to file. Returns the number of characters written."""
        self._check()
        if not isinstance(s, str):
            raise TypeError("string argument expected, got '" + type(s).__name__ + "'")
        n = len(s)
        if n == 0:
            return 0
        if self._newline is None:
            self._note_newlines(s)
        t = _translate_in(s, self._newline)
        tn = len(t)
        self._lc = None
        if self._pos == self._len:
            self._pieces.append(t)
            self._len = self._len + tn
            self._pos = self._len
            return n
        text = self._join()
        if self._pos > self._len:
            text = text + "\0" * (self._pos - self._len)
            self._len = self._pos
        text = text[0:self._pos] + t + text[self._pos + tn:]
        self._text = text
        self._pos = self._pos + tn
        if self._pos > self._len:
            self._len = self._pos
        return n

    def read(self, size=-1):
        """Read at most size characters, returned as a string."""
        self._check()
        if size is not None and not isinstance(size, int):
            raise TypeError("argument should be integer or None, not '" + type(size).__name__ + "'")
        text = self._join()
        if self._pos >= self._len:
            return ""
        end = self._len
        if size is not None and size >= 0:
            end = min(self._pos + size, self._len)
        out = text[self._pos:end]
        self._pos = end
        return out

    def _line_end(self, text, start, limit_end):
        # the index after the line that starts at start
        nl = self._newline
        i = -1
        if nl is None or nl == "\n":
            i = text.find("\n", start, limit_end)
            return limit_end if i < 0 else i + 1
        if nl == "":
            j = start
            while j < limit_end:
                ch = text[j]
                if ch == "\n":
                    return j + 1
                if ch == "\r":
                    if j + 1 < limit_end and text[j + 1] == "\n":
                        return j + 2
                    return j + 1
                j = j + 1
            return limit_end
        i = text.find(nl, start, limit_end)
        return limit_end if i < 0 else i + len(nl)

    def readline(self, size=-1):
        """Read until newline or EOF."""
        self._check()
        if size is not None and not isinstance(size, int):
            raise TypeError("argument should be integer or None, not '" + type(size).__name__ + "'")
        if self._pos >= self._len:
            return ""
        if (size is None or size < 0) and (self._newline is None or self._newline == "\n"):
            return self._fast_readline()
        text = self._join()
        limit_end = self._len
        if size is not None and size >= 0:
            limit_end = min(self._pos + size, self._len)
        end = self._line_end(text, self._pos, limit_end)
        out = text[self._pos:end]
        self._pos = end
        return out

    def _lines(self):
        # [starts, lines]: every line (with its "\n") and where it starts. Built once per text: a
        # string is indexed by character, so find()/slicing from a position of a long text costs
        # O(length) each time (reading a 40,000-line StringIO line by line took 11 s, quadratically).
        lc = self._lc
        if lc is None:
            parts = self._join().split("\n")
            starts = []
            lines = []
            off = 0
            last = len(parts) - 1
            for i in range(len(parts)):
                p = parts[i]
                if i < last:
                    p = p + "\n"
                elif p == "":
                    break
                lines.append(p)
                starts.append(off)
                off = off + len(p)
            lc = [starts, lines]
            self._lc = lc
            self._lk = 0
        return lc

    def _fast_readline(self):
        pos = self._pos
        lc = self._lines()
        starts = lc[0]
        lines = lc[1]
        k = self._lk
        if not (k < len(starts) and starts[k] <= pos and pos < starts[k] + len(lines[k])):
            lo = 0
            hi = len(starts) - 1
            while lo < hi:
                mid = (lo + hi + 1) // 2
                if starts[mid] <= pos:
                    lo = mid
                else:
                    hi = mid - 1
            k = lo
        line = lines[k]
        off = pos - starts[k]
        if off > 0:
            line = line[off:]
        self._lk = k + 1
        self._pos = pos + len(line)
        return line

    def __next__(self):
        self._check()
        line = self.readline()
        if len(line) == 0:
            raise StopIteration()
        return line

    def __iter__(self):
        self._check()
        return self

    def readlines(self, hint=None):
        self._check()
        lines = []
        n = 0
        while True:
            line = self.readline()
            if len(line) == 0:
                break
            lines.append(line)
            n = n + len(line)
            if hint is not None and hint > 0 and n >= hint:
                break
        return lines

    def writelines(self, lines):
        self._check()
        for line in lines:
            self.write(line)
        return None

    def tell(self):
        """Tell the current file position."""
        self._check()
        return self._pos

    def seek(self, pos, whence=0):
        """Change stream position."""
        self._check()
        if not isinstance(pos, int):
            raise TypeError("'" + type(pos).__name__ + "' object cannot be interpreted as an integer")
        if whence == 0:
            if pos < 0:
                raise ValueError("Negative seek position " + str(pos))
            self._pos = pos
        elif whence == 1:
            if pos != 0:
                raise OSError("Can't do nonzero cur-relative seeks")
        elif whence == 2:
            if pos != 0:
                raise OSError("Can't do nonzero end-relative seeks")
            self._pos = self._len
        else:
            raise ValueError("Invalid whence (" + str(whence) + ", should be 0, 1 or 2)")
        return self._pos

    def truncate(self, size=None):
        """Truncate size to pos (the current position by default)."""
        self._check()
        if size is None:
            size = self._pos
        if not isinstance(size, int):
            raise TypeError("'" + type(size).__name__ + "' object cannot be interpreted as an integer")
        if size < 0:
            raise ValueError("Negative size value " + str(size))
        self._lc = None
        if size < self._len:
            self._text = self._join()[0:size]
            self._len = size
        return size

    def detach(self):
        raise UnsupportedOperation("detach")

    def fileno(self):
        raise UnsupportedOperation("fileno")

    def isatty(self):
        self._check()
        return False

    def __enter__(self):
        self._check()
        return self

    def __exit__(self, *args):
        self.close()
        return False

    def __getstate__(self):
        return (self.getvalue(), self._newline, self._pos)


# ── BytesIO ──────────────────────────────────────────────────────────────────
def _as_bytes(b):
    # any bytes-like object (round 84: memoryview, array.array, mmap ...)
    return _ny_bytes_like(b)


def _check_exports(buf):
    # CPython's CHECK_EXPORTS: no resize while getbuffer()'s view lives
    if _ny_buf_exports(buf) > 0:
        raise BufferError("Existing exports of data: object cannot be re-sized")


class BytesIO(BufferedIOBase):
    """Buffered I/O implementation using an in-memory bytes buffer."""

    def __init__(self, initial_bytes=None):
        self._buf = bytearray()
        self._pos = 0
        self._closed_flag = False
        if initial_bytes is not None:
            self._buf = bytearray(_as_bytes(initial_bytes))

    def _check(self):
        if self._closed_flag:
            raise ValueError("I/O operation on closed file.")

    @property
    def closed(self):
        return self._closed_flag

    def close(self):
        _check_exports(self._buf)
        self._closed_flag = True
        return None

    def readable(self):
        self._check()
        return True

    def writable(self):
        self._check()
        return True

    def seekable(self):
        self._check()
        return True

    def flush(self):
        self._check()
        return None

    def getvalue(self):
        """Retrieve the entire contents of the BytesIO object."""
        self._check()
        return bytes(self._buf)

    def getbuffer(self):
        """Get a read-write view over the contents of the BytesIO object."""
        self._check()
        return memoryview(self._buf)

    def write(self, b):
        """Write bytes to file. Return the number of bytes written."""
        self._check()
        _check_exports(self._buf)
        data = _as_bytes(b)
        n = len(data)
        if n == 0:
            return 0
        size = len(self._buf)
        if self._pos > size:
            self._buf.extend(bytes(self._pos - size))
            size = self._pos
        if self._pos == size:
            self._buf.extend(data)
        else:
            self._buf[self._pos:self._pos + n] = data
        self._pos = self._pos + n
        return n

    def read(self, size=-1):
        """Read at most size bytes, returned as a bytes object."""
        self._check()
        n = len(self._buf)
        if self._pos >= n:
            return b""
        end = n
        if size is not None and size >= 0:
            end = min(self._pos + size, n)
        out = bytes(self._buf[self._pos:end])
        self._pos = end
        return out

    def read1(self, size=-1):
        return self.read(size)

    def readinto(self, b):
        self._check()
        view = _ny_writable_view(b, "readinto() argument")
        try:
            data = self.read(len(view))
            n = len(data)
            view[0:n] = data
            return n
        finally:
            view.release()

    def readline(self, size=-1):
        """Next line from the file, as a bytes object."""
        self._check()
        n = len(self._buf)
        if self._pos >= n:
            return b""
        limit = n
        if size is not None and size >= 0:
            limit = min(self._pos + size, n)
        i = self._buf.find(b"\n", self._pos, limit)
        end = limit if i < 0 else i + 1
        out = bytes(self._buf[self._pos:end])
        self._pos = end
        return out

    def __next__(self):
        self._check()
        line = self.readline()
        if len(line) == 0:
            raise StopIteration()
        return line

    def __iter__(self):
        self._check()
        return self

    def readlines(self, hint=None):
        self._check()
        lines = []
        total = 0
        while True:
            line = self.readline()
            if len(line) == 0:
                break
            lines.append(line)
            total = total + len(line)
            if hint is not None and hint > 0 and total >= hint:
                break
        return lines

    def writelines(self, lines):
        self._check()
        _check_exports(self._buf)
        for line in lines:
            self.write(line)
        return None

    def tell(self):
        self._check()
        return self._pos

    def seek(self, pos, whence=0):
        """Change stream position."""
        self._check()
        if not isinstance(pos, int):
            raise TypeError("'" + type(pos).__name__ + "' object cannot be interpreted as an integer")
        if whence == 0:
            if pos < 0:
                raise ValueError("negative seek value " + str(pos))
            self._pos = pos
        elif whence == 1:
            self._pos = max(0, self._pos + pos)
        elif whence == 2:
            self._pos = max(0, len(self._buf) + pos)
        else:
            raise ValueError("invalid whence (" + str(whence) + ", should be 0, 1 or 2)")
        return self._pos

    def truncate(self, size=None):
        """Truncate the file to at most size bytes (the position by default)."""
        self._check()
        if size is None:
            size = self._pos
        if size < 0:
            raise ValueError("negative size value " + str(size))
        _check_exports(self._buf)
        if size < len(self._buf):
            self._buf = self._buf[0:size]
        return size

    def isatty(self):
        self._check()
        return False

    def fileno(self):
        raise UnsupportedOperation("fileno")

    def detach(self):
        raise UnsupportedOperation("detach")

    def __enter__(self):
        self._check()
        return self

    def __exit__(self, *args):
        self.close()
        return False


# ── IncrementalNewlineDecoder (round 87: CPython 3.12's _pyio, as C's _io
# makes it - a class of its own, not a codecs.IncrementalDecoder) ──────────
class IncrementalNewlineDecoder:
    r"""Codec used when reading a file in universal newlines mode.  It wraps
    another incremental decoder, translating \r\n and \r into \n.  It also
    records the types of newlines encountered.  When used with
    translate=False, it ensures that the newline sequence is returned in
    one piece.
    """
    def __init__(self, decoder, translate, errors='strict'):
        self.errors = errors
        self.translate = translate
        self.decoder = decoder
        self.seennl = 0
        self.pendingcr = False

    def decode(self, input, final=False):
        # decode input (with the eventual \r from a previous pass)
        if self.decoder is None:
            output = input
        else:
            output = self.decoder.decode(input, final=final)
        if self.pendingcr and (output or final):
            output = "\r" + output
            self.pendingcr = False

        # retain last \r even when not translating data:
        # then readline() is sure to get \r\n in one pass
        if output.endswith("\r") and not final:
            output = output[:-1]
            self.pendingcr = True

        # Record which newlines are read
        crlf = output.count('\r\n')
        cr = output.count('\r') - crlf
        lf = output.count('\n') - crlf
        self.seennl |= (lf and self._LF) | (cr and self._CR) \
                    | (crlf and self._CRLF)

        if self.translate:
            if crlf:
                output = output.replace("\r\n", "\n")
            if cr:
                output = output.replace("\r", "\n")

        return output

    def getstate(self):
        if self.decoder is None:
            buf = b""
            flag = 0
        else:
            buf, flag = self.decoder.getstate()
        flag <<= 1
        if self.pendingcr:
            flag |= 1
        return buf, flag

    def setstate(self, state):
        buf, flag = state
        self.pendingcr = bool(flag & 1)
        if self.decoder is not None:
            self.decoder.setstate((buf, flag >> 1))

    def reset(self):
        self.seennl = 0
        self.pendingcr = False
        if self.decoder is not None:
            self.decoder.reset()

    _LF = 1
    _CR = 2
    _CRLF = 4

    @property
    def newlines(self):
        return (None,
                "\n",
                "\r",
                ("\r", "\n"),
                "\r\n",
                ("\n", "\r\n"),
                ("\r", "\r\n"),
                ("\r", "\n", "\r\n")
               )[self.seennl]


# ── TextIOWrapper ────────────────────────────────────────────────────────────
class TextIOWrapper(TextIOBase):
    """Character and line based layer over a binary stream (read and write
    the whole of what is asked; the text decoded so far is kept)."""

    def __init__(self, buffer, encoding=None, errors=None, newline=None, line_buffering=False, write_through=False):
        self.buffer = buffer
        self.encoding = text_encoding(encoding)
        if self.encoding == "locale":
            # (round 83) PEP 597's "locale": the locale encoding, which is
            # UTF-8 in UTF-8 mode - Nython's only mode (sys.flags.utf8_mode)
            self.encoding = "utf-8"
        self.errors = "strict" if errors is None else errors
        if not (newline is None or newline == "" or newline == "\n" or newline == "\r" or newline == "\r\n"):
            raise ValueError("illegal newline value: " + repr(newline))
        self._newline = newline
        self.line_buffering = line_buffering
        self.write_through = write_through
        self._pending = ""     # decoded text not yet returned
        self._closed_flag = False

    @property
    def closed(self):
        return self.buffer.closed

    @property
    def name(self):
        return self.buffer.name

    def readable(self):
        return self.buffer.readable()

    def writable(self):
        return self.buffer.writable()

    def seekable(self):
        return self.buffer.seekable()

    def fileno(self):
        return self.buffer.fileno()

    def isatty(self):
        return self.buffer.isatty()

    def flush(self):
        self.buffer.flush()
        return None

    def close(self):
        if not self.buffer.closed:
            self.flush()
            self.buffer.close()
        return None

    def detach(self):
        b = self.buffer
        self.buffer = None
        return b

    def _decode(self, data):
        text = bytes(data).decode(self.encoding, self.errors)
        if self._newline is None:
            text = text.replace("\r\n", "\n").replace("\r", "\n")
        return text

    def write(self, s):
        if not isinstance(s, str):
            raise TypeError("write() argument must be str, not " + type(s).__name__)
        t = s
        if self._newline is not None and self._newline != "" and self._newline != "\n":
            t = t.replace("\n", self._newline)
        self.buffer.write(t.encode(self.encoding, self.errors))
        if self.line_buffering and ("\n" in s or "\r" in s):
            self.flush()
        return len(s)

    def read(self, size=-1):
        rest = self._decode(self.buffer.read())
        text = self._pending + rest
        if size is None or size < 0:
            self._pending = ""
            return text
        self._pending = text[size:]
        return text[0:size]

    def readline(self, size=-1):
        if len(self._pending) == 0 or not ("\n" in self._pending):
            self._pending = self._pending + self._decode(self.buffer.read())
        text = self._pending
        i = text.find("\n")
        end = len(text) if i < 0 else i + 1
        if size is not None and size >= 0 and size < end:
            end = size
        self._pending = text[end:]
        return text[0:end]

    def __next__(self):
        line = self.readline()
        if len(line) == 0:
            raise StopIteration()
        return line

    def __iter__(self):
        return self

    def seek(self, pos, whence=0):
        self._pending = ""
        return self.buffer.seek(pos, whence)

    def tell(self):
        return self.buffer.tell() - len(self._pending.encode(self.encoding, self.errors))
