# nython: python
# examples/vm_audit146.ny - round 92: what differential testing against CPython 3.12 found, and the standard-library
# modules brought up to CPython's API (base64's a85/b85/b32hex, urllib.parse's result classes, http.cookiejar,
# socketserver's forking and Unix servers, http.client's status names, namedtuple._make as a classmethod).
# Python-language: passes under python3.12 too.
import base64, binascii, os, socket, sys, tempfile, threading
import http.client, http.cookiejar, socketserver, urllib.parse, collections

passed = 0
failed = 0


def check(name, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("FAIL %s %s" % (name, detail))


def err(fn):
    try:
        fn()
    except BaseException as e:
        return type(e).__name__ + ": " + str(e)
    return None


# ── operators and messages (difftest findings) ───────────────────────────────
check("complex + bytes is a TypeError, not a recursion", err(lambda: complex(1, 2) + b"ab") ==
      "TypeError: unsupported operand type(s) for +: 'complex' and 'bytes'", err(lambda: complex(1, 2) + b"ab"))
check("complex + str", err(lambda: complex(1, 2) + "ab") == "TypeError: unsupported operand type(s) for +: 'complex' and 'str'")
check("complex - list", err(lambda: complex(1, 2) - [1]) == "TypeError: unsupported operand type(s) for -: 'complex' and 'list'")
check("complex arithmetic still works", complex(1, 2) + 1 == complex(2, 2) and 2 * complex(1, 2) == complex(2, 4)
      and complex(1, 2) / complex(1, 2) == 1 and 1 - complex(1, 2) == complex(0, -2))
check("'%s' % a set formats it", "%s" % {1, 2} == "{1, 2}" and "%r" % frozenset({1}) == "frozenset({1})")
check("'%x' % str", err(lambda: "%x" % "Ab c") == "TypeError: %x format: an integer is required, not str")
check("'%d' % str", err(lambda: "%d" % "a") == "TypeError: %d format: a real number is required, not str")
check("str * set", err(lambda: "a" * {1, 2}) == "TypeError: can't multiply sequence by non-int of type 'set'")
check("tuple * set", err(lambda: (1,) * {1}) == "TypeError: can't multiply sequence by non-int of type 'set'")
check("a set has no slices", err(lambda: {3}[::2]) == "TypeError: 'set' object is not subscriptable")
check("a frozenset has none either", err(lambda: frozenset({3})[0:1]) == "TypeError: 'frozenset' object is not subscriptable")


class OnlyR:
    def __radd__(self, o):
        return "radd"


check("a reflected method is not tried for two operands of one type", err(lambda: OnlyR() + OnlyR()) ==
      "TypeError: unsupported operand type(s) for +: 'OnlyR' and 'OnlyR'", err(lambda: OnlyR() + OnlyR()))
check("...but is for another type", 1 + OnlyR() == "radd")


def deep():
    return deep()


check("recursion's message is CPython's", err(deep) == "RecursionError: maximum recursion depth exceeded", err(deep))

try:
    zzz_not_defined_anywhere
except NameError as e:
    check("NameError text", str(e) == "name 'zzz_not_defined_anywhere' is not defined")
try:
    prnt(1)
except NameError as e:
    check("a near miss adds no suggestion to str(e)", str(e) == "name 'prnt' is not defined", str(e))

# ── namedtuple._make is a classmethod ────────────────────────────────────────
P = collections.namedtuple("P", "x y")


class P2(P):
    def norm1(self):
        return abs(self.x) + abs(self.y)


p = P2(1, -2)
check("_replace keeps the subclass", type(p._replace(x=5)) is P2 and p._replace(x=5).norm1() == 7)
check("_make on a subclass", type(P2._make([3, 4])) is P2)
check("_make checks the count", err(lambda: P._make([1, 2, 3])) == "TypeError: Expected 2 arguments, got 3")
check("_make from an iterator", P._make(iter([1, 2])) == (1, 2))

# ── base64 ───────────────────────────────────────────────────────────────────
check("a85", base64.a85encode(b"hello") == b"BOu!rDZ" and base64.a85decode(b"BOu!rDZ") == b"hello")
check("a85 options", base64.a85encode(b"hello world", wrapcol=8, pad=True) == b"BOu!rD]j\n7BEbo7d"
      and base64.a85encode(b"\0\0\0\0 hi", foldspaces=True) == b"z+D>H")
check("b85", base64.b85encode(b"hello") == b"Xk~0{Zv" and base64.b85decode(b"Xk~0{Zv") == b"hello")
check("b85 pads", base64.b85encode(b"hello", pad=True) == b"Xk~0{ZvX%Q" and base64.b85encode(b"hell") == base64.b85encode(b"hell", pad=True))
check("b32hex", base64.b32hexencode(b"hello") == b"D1IMOR3F" and base64.b32hexdecode(b"d1imor3f", casefold=True) == b"hello")
check("b32decode casefold", base64.b32decode(b"nbswy3dp", casefold=True) == b"hello"
      and err(lambda: base64.b32decode(b"nbswy3dp")) == "Error: Non-base32 digit found")
check("b16decode casefold", base64.b16decode(b"6a", casefold=True) == b"j" and err(lambda: base64.b16decode(b"6a")) == "Error: Non-base16 digit found")
check("b64decode validate", base64.b64decode("aGk=", validate=True) == b"hi" and
      err(lambda: base64.b64decode(b"a!Gk=", validate=True)) is not None)
check("urlsafe", base64.urlsafe_b64encode(b"\xfb\xff") == b"-_8=" and base64.urlsafe_b64decode(b"-_8=") == b"\xfb\xff")
check("encodebytes wraps at 76", base64.encodebytes(b"x" * 60) == base64.encodebytes(b"x" * 60).replace(b"\n", b"\n")
      and base64.encodebytes(b"x" * 60).count(b"\n") == 2)
check("decodebytes", base64.decodebytes(base64.encodebytes(b"abc")) == b"abc")
check("names", base64.MAXLINESIZE == 76 and base64.MAXBINSIZE == 57 and "a85encode" in base64.__all__ and "b32hexencode" in base64.__all__)
check("file helpers", callable(base64.encode) and callable(base64.decode))

# ── urllib.parse: the result classes ─────────────────────────────────────────
r = urllib.parse.urlparse("http://u:p@host:80/a/b;x?q=1#frag")
check("urlparse's class", type(r).__name__ == "ParseResult" and isinstance(r, tuple) and len(r) == 6)
check("urlparse's fields", (r.scheme, r.netloc, r.path, r.params, r.query, r.fragment) == ("http", "u:p@host:80", "/a/b", "x", "q=1", "frag"))
check("urlparse's parts", (r.hostname, r.port, r.username, r.password) == ("host", 80, "u", "p"))
check("_replace gives a result with geturl", r._replace(path="/z").geturl() == "http://u:p@host:80/z;x?q=1#frag")
check("urlsplit's class", type(urllib.parse.urlsplit("http://h/p?q#f")).__name__ == "SplitResult")
check("urldefrag's class", type(urllib.parse.urldefrag("http://h/p#f")).__name__ == "DefragResult")
check("bytes in, bytes out", type(urllib.parse.urlparse(b"http://h/p")).__name__ == "ParseResultBytes"
      and urllib.parse.urlparse(b"http://h/p").path == b"/p")
check("encode/decode of a result", urllib.parse.urlparse("http://h/p").encode().decode() == urllib.parse.urlparse("http://h/p"))
check("urljoin", urllib.parse.urljoin("http://a/b/c/d;p?q", "../g") == "http://a/b/g")
check("parse_qs / urlencode", urllib.parse.parse_qs("a=1&b=2&a=3") == {"a": ["1", "3"], "b": ["2"]}
      and urllib.parse.urlencode({"a": [1, 2]}, doseq=True) == "a=1&a=2")
check("quote", urllib.parse.quote("a b/\u00fc") == "a%20b/%C3%BC" and urllib.parse.unquote("a%20b%C3%BC") == "a b\u00fc")
check("clear_cache and the old split helpers exist", callable(urllib.parse.clear_cache) and callable(urllib.parse.splitport) is True)
check("an invalid port", err(lambda: urllib.parse.urlsplit("http://h:99999/").port) == "ValueError: Port out of range 0-65535")
check("an invalid netloc", err(lambda: urllib.parse.urlsplit("http://[::1/")) == "ValueError: Invalid IPv6 URL")

# ── http.client's names ──────────────────────────────────────────────────────
check("status names", http.client.OK == 200 and http.client.NOT_FOUND == 404 and http.client.IM_A_TEAPOT == 418)
check("error is HTTPException", http.client.error is http.client.HTTPException and issubclass(http.client.UnimplementedFileMode, http.client.HTTPException))

# ── http.cookiejar (CPython's) ───────────────────────────────────────────────
cj = http.cookiejar
check("http2time", cj.http2time("Wed, 09 Jun 2021 10:18:14 GMT") == 1623233894.0)
check("split_header_words", cj.split_header_words(['a=b; c="d e", f']) == [[("a", "b"), ("c", "d e")], [("f", None)]])
check("time2isoz", cj.time2isoz(0) == "1970-01-01 00:00:00Z")
check("domain helpers", cj.is_HDN("a.com") and not cj.is_HDN("1.2.3.4") and cj.user_domain_match("a.example.com", ".example.com"))
check("DefaultCookiePolicy", cj.DefaultCookiePolicy().is_blocked("x.com") is False)
c = cj.Cookie(0, "n", "v", None, False, ".example.com", True, True, "/", True, False, 2000000000, False, None, None, {})
d = tempfile.mkdtemp()
try:
    mp = os.path.join(d, "moz.txt")
    m = cj.MozillaCookieJar(mp)
    m.set_cookie(c)
    m.save()
    check("Mozilla format", open(mp).read().splitlines()[-1] == ".example.com\tTRUE\t/\tFALSE\t2000000000\tn\tv")
    m2 = cj.MozillaCookieJar(mp)
    m2.load()
    check("Mozilla round trip", [(x.name, x.value, x.domain) for x in m2] == [("n", "v", ".example.com")])
    lp = os.path.join(d, "lwp.txt")
    lw = cj.LWPCookieJar(lp)
    lw.set_cookie(c)
    lw.save()
    check("LWP format", open(lp).read().splitlines()[1] == 'Set-Cookie3: n=v; path="/"; domain=".example.com"; path_spec; domain_dot; expires="2033-05-18 03:33:20Z"; version=0')
    lw2 = cj.LWPCookieJar(lp)
    lw2.load()
    check("LWP round trip", [x.name for x in lw2] == ["n"])
finally:
    for f in os.listdir(d):
        os.remove(os.path.join(d, f))
    os.rmdir(d)

# ── socketserver ─────────────────────────────────────────────────────────────


class Upper(socketserver.StreamRequestHandler):
    def handle(self):
        self.wfile.write(self.rfile.readline().upper())


def roundtrip(srv, connect):
    t = threading.Thread(target=srv.serve_forever)
    t.start()
    try:
        s = connect()
        s.sendall(b"hello\n")
        got = s.makefile("rb").readline()
        s.close()
    finally:
        srv.shutdown()
        t.join()
        srv.server_close()
    return got


class ForkingTCP(socketserver.ForkingMixIn, socketserver.TCPServer):
    pass


tcp = socketserver.ThreadingTCPServer(("127.0.0.1", 0), Upper)
check("ThreadingTCPServer", roundtrip(tcp, lambda: socket.create_connection(tcp.server_address)) == b"HELLO\n")
if hasattr(os, "fork"):
    ftcp = ForkingTCP(("127.0.0.1", 0), Upper)
    check("ForkingMixIn serves from a child", roundtrip(ftcp, lambda: socket.create_connection(ftcp.server_address)) == b"HELLO\n")
if hasattr(socket, "AF_UNIX"):
    d = tempfile.mkdtemp()
    path = os.path.join(d, "s.sock")
    try:
        us = socketserver.ThreadingUnixStreamServer(path, Upper)

        def uconnect():
            s = socket.socket(socket.AF_UNIX)
            s.connect(path)
            return s
        check("ThreadingUnixStreamServer", roundtrip(us, uconnect) == b"HELLO\n")
    finally:
        for f in os.listdir(d):
            os.remove(os.path.join(d, f))
        os.rmdir(d)

print("Results: %d passed, %d failed" % (passed, failed))
if failed > 0:
    print("=== VM_AUDIT146 FAILED ===")
else:
    print("=== VM_AUDIT146 PASSED ===")
