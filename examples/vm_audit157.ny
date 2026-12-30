# nython: python
# examples/vm_audit157.ny - round 93 (speed): the paths re, json and sorted/min/max/list.sort
# were sped up, checked against what they did before (and CPython: passes under python3 too).
#  - re: Match keeps (pos, endpos) as given and works them out when read (pattern.match(text, pos)
#    per token no longer takes len(text), a scan of a non-ASCII str, every call); group()/[]/start()
#    /end()/span() have a direct path for the common call; a long non-ASCII subject is decoded once
#    (the lexer loop was quadratic).
#  - operator.itemgetter / attrgetter and any object with a plain __call__ as a key: resolved once
#    per sort (min, max, sorted, list.sort).
#  - json.loads with no options reads the default decoder directly; its fallbacks (a replaced
#    json._default_decoder, a patched JSONDecoder.raw_decode, a BOM, bad input) are unchanged.
import json
import operator
import re
import time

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
    except Exception as e:
        return type(e).__name__ + ": " + str(e)
    return None


# ── re.Match: pos / endpos ───────────────────────────────────────────────────
p = re.compile(r"(\d+)-(?P<w>\w+)")
text = "abc 123-foo def 45-bar"
m = p.search(text)
check("pos/endpos default", (m.pos, m.endpos) == (0, len(text)))
m = p.search(text, 10)
check("explicit pos", (m.pos, m.endpos, m.group()) == (10, len(text), "45-bar"))
m = p.search(text, 0, 12)
check("explicit endpos", (m.pos, m.endpos, m.group()) == (0, 12, "123-foo"))
m = p.search(text, -5, 1000)
check("pos < 0 and endpos too big are clipped", (m.pos, m.endpos) == (0, len(text)))
m = p.match("123-foo", 0)
check("match(pos=0)", (m.pos, m.endpos) == (0, 7))
m = p.fullmatch("xx123-foo", 2)
check("fullmatch(pos=2)", m is not None and (m.pos, m.endpos, m.span()) == (2, 9, (2, 9)))
check("string and re", m.string == "xx123-foo" and m.re is p)
ms = list(p.finditer(text))
check("finditer pos/endpos", [(x.pos, x.endpos) for x in ms] == [(0, len(text))] * 2)
ms = list(p.finditer(text, 3, 12))
check("finditer(3, 12)", [(x.pos, x.endpos, x.group()) for x in ms] == [(3, 12, "123-foo")])
seen = []
p.sub(lambda mm: seen.append((mm.pos, mm.endpos, mm.string)) or "", text)
check("sub callback sees pos/endpos/string", seen == [(0, len(text), text)] * 2)
u = "größe 7-ä ünï 12-ö"
mu = re.compile(r"(\d+)-(\w)").search(u, 6)
check("non-ASCII pos is in characters", mu is not None and (mu.pos, mu.endpos, mu.start(), mu.end()) == (6, len(u), 6, 9), str(mu and (mu.pos, mu.endpos)))

# ── re.Match: group access ───────────────────────────────────────────────────
m = p.search(text)
check("group()", m.group() == "123-foo" and m.group(0) == "123-foo")
check("group(1), group('w')", m.group(1) == "123" and m.group("w") == "foo" and m.group(2) == "foo")
check("group(True) is group 1", m.group(True) == "123")
check("group(a, b) is a tuple", m.group(1, 2) == ("123", "foo") and m.group(0, "w") == ("123-foo", "foo"))
check("m[i]", m[0] == "123-foo" and m[1] == "123" and m["w"] == "foo")
check("groups / groupdict", m.groups() == ("123", "foo") and m.groupdict() == {"w": "foo"})
check("start/end/span of group 0", (m.start(), m.end(), m.span()) == (4, 11, (4, 11)))
check("start/end/span of 1 and a name", (m.start(1), m.end(1), m.span("w"), m.start("w")) == (4, 7, (8, 11), 8))
check("regs", m.regs == ((4, 11), (4, 7), (8, 11)))
check("lastindex / lastgroup", m.lastindex == 2 and m.lastgroup == "w")
check("group out of range", err(lambda: m.group(3)) == "IndexError: no such group")
check("group negative", err(lambda: m.group(-1)) == "IndexError: no such group")
check("group unknown name", err(lambda: m.group("nope")) == "IndexError: no such group")
check("group wrong type", err(lambda: m.group(1.5)) == "IndexError: no such group")
check("group(None)", err(lambda: m.group(None)) == "IndexError: no such group")
check("group in a pair is checked", err(lambda: m.group(1, 9)) == "IndexError: no such group")
check("m[9]", err(lambda: m[9]) == "IndexError: no such group")
check("start(9)", err(lambda: m.start(9)) == "IndexError: no such group")
check("end('nope')", err(lambda: m.end("nope")) == "IndexError: no such group")
check("span(-1)", err(lambda: m.span(-1)) == "IndexError: no such group")
opt = re.compile(r"(a)|(b)").search("b")
check("a group that did not take part", opt.group(1) is None and opt.group(2) == "b" and opt.start(1) == -1 and opt.span(1) == (-1, -1))
check("groups(default)", opt.groups("-") == ("-", "b"))
bm = re.compile(rb"(\d+)").search(b"ab 42")
check("bytes", bm.group(1) == b"42" and bm.group() == b"42" and bm.pos == 0 and bm.endpos == 5)
check("expand", m.expand(r"<\1|\g<w>>") == "<123|foo>")
check("repr", repr(m) == "<re.Match object; span=(4, 11), match='123-foo'>")

# ── re: a tokenizer calling match(text, pos) once per token ─────────────────
tok = re.compile(r"\s*(?:(\d+)|(\w+)|(.))")


def lex(src):
    pos = 0
    n = len(src)
    out = []
    while pos < n:
        mm = tok.match(src, pos)
        if mm is None:
            break
        out.append(mm.group(1) or mm.group(2) or mm.group(3))
        pos = mm.end()
    return out


check("lexer, ASCII", lex("foo 12 bar + 7") == ["foo", "12", "bar", "+", "7"])
check("lexer, non-ASCII", lex("föö 12 bär + 7") == ["föö", "12", "bär", "+", "7"])
big = "föö 12 bär + 7 " * 6000     # 90,000 characters, 30,000 tokens
t0 = time.time()
toks = lex(big)
dt = time.time() - t0
# (the final space is a token of its own: \s* gives it back so that (.) can match it)
check("lexer over 90,000 non-ASCII characters", len(toks) == 30001 and toks[:5] == ["föö", "12", "bär", "+", "7"] and toks[-2:] == ["7", " "], str(len(toks)))
# it took 17 s for 120,000 characters before the subject was decoded once (and grew with the square of the length)
check("lexer is not quadratic", dt < 8.0, "%.1f s" % dt)

# a decoded subject is reused only for the same text
a = "é" * 300 + "x1" + "é" * 300
b = "é" * 300 + "y2" + "é" * 300
pa = re.compile(r"[xy](\d)")
check("subject cache: two texts of one length", pa.search(a).group(1) == "1" and pa.search(b).group(1) == "2"
      and pa.search(a).group(1) == "1" and pa.search(b).start() == 300)
c = a[:-1] + "ü"
check("subject cache: one character changed", pa.search(c).span() == (300, 302) and re.search("ü$", c).start() == 601)
check("subject cache: a text one character shorter", re.search("é$", a[:-1]).end() == 601)
sub = "é" * 600 + "ab"
check("subject cache: findall / split / sub on the cached text",
      re.findall("a(b)", sub) == ["b"] and re.split("a", sub) == ["é" * 600, "b"] and re.sub("b", "c", sub) == "é" * 600 + "ac")

# ── sorted / min / max / list.sort with a callable object as the key ────────
recs = [(3, "c"), (1, "a"), (2, "b"), (1, "z"), (3, "a")]
ig0, ig1 = operator.itemgetter(0), operator.itemgetter(1)
check("sorted key=itemgetter", sorted(recs, key=ig0) == [(1, "a"), (1, "z"), (2, "b"), (3, "c"), (3, "a")])
check("sorted key=itemgetter(1)", sorted(recs, key=ig1) == [(1, "a"), (3, "a"), (2, "b"), (3, "c"), (1, "z")])
check("sorted key=itemgetter(0, 1)", sorted(recs, key=operator.itemgetter(0, 1)) == sorted(recs))
check("sorted key reverse is stable", sorted(recs, key=ig0, reverse=True) == [(3, "c"), (3, "a"), (2, "b"), (1, "a"), (1, "z")])
check("min/max key=itemgetter", min(recs, key=ig1) == (1, "a") and max(recs, key=ig1) == (1, "z") and max(recs, key=ig0) == (3, "c"))
check("min with default", min([], key=ig0, default="none") == "none")
lst = list(recs)
lst.sort(key=ig1)
check("list.sort key=itemgetter", lst == [(1, "a"), (3, "a"), (2, "b"), (3, "c"), (1, "z")])
lst.sort(key=ig0, reverse=True)
check("list.sort key reverse", [r[0] for r in lst] == [3, 3, 2, 1, 1])


class P:
    def __init__(self, name, age, addr):
        self.name = name
        self.age = age
        self.addr = addr


class Addr:
    def __init__(self, city):
        self.city = city


people = [P("bo", 30, Addr("Rome")), P("al", 25, Addr("Oslo")), P("cy", 30, Addr("Bern"))]
check("attrgetter plain", [x.name for x in sorted(people, key=operator.attrgetter("age"))] == ["al", "bo", "cy"])
check("attrgetter dotted", [x.name for x in sorted(people, key=operator.attrgetter("addr.city"))] == ["cy", "al", "bo"])
check("attrgetter several", [x.name for x in sorted(people, key=operator.attrgetter("age", "name"))] == ["al", "bo", "cy"])
check("attrgetter on a missing name", err(lambda: sorted(people, key=operator.attrgetter("nope"))).startswith("AttributeError"))
check("itemgetter / attrgetter called directly", ig1(recs[0]) == "c" and operator.attrgetter("age")(people[0]) == 30
      and operator.itemgetter(0, 1)(recs[2]) == (2, "b") and operator.attrgetter("addr.city", "name")(people[1]) == ("Oslo", "al"))
check("their reprs and reduce survive", repr(ig1) == "operator.itemgetter(1)" and repr(operator.attrgetter("a.b", "c")) == "operator.attrgetter('a.b', 'c')"
      and ig1.__reduce__()[1] == (1,))


class Key:
    calls = 0

    def __init__(self, k):
        self.k = k

    def __call__(self, x):
        Key.calls += 1
        return x[self.k]


Key.calls = 0
sorted(recs, key=Key(0))
check("__call__ once per element (sorted)", Key.calls == len(recs), str(Key.calls))
Key.calls = 0
max(recs, key=Key(0))
min(recs, key=Key(1))
check("__call__ once per element (min, max)", Key.calls == 2 * len(recs), str(Key.calls))
Key.calls = 0
lst = list(recs)
lst.sort(key=Key(1))
check("__call__ once per element (list.sort)", Key.calls == len(recs) and lst[0] == (1, "a"))


class Base:
    def __call__(self, x):
        return -x


class Derived(Base):
    pass


class Super(Base):
    def __call__(self, x):
        return super().__call__(x) * 2


check("__call__ from a base class", sorted([1, 3, 2], key=Derived()) == [3, 2, 1])
check("__call__ using super()", sorted([1, 3, 2], key=Super()) == [3, 2, 1] and max([1, 3, 2], key=Super()) == 1)


class Boom:
    def __call__(self, x):
        if x == 2:
            raise ValueError("boom %d" % x)
        return x


check("an exception in a key propagates", err(lambda: sorted([1, 2, 3], key=Boom())) == "ValueError: boom 2"
      and err(lambda: min([1, 2, 3], key=Boom())) == "ValueError: boom 2")


class Static:
    @staticmethod
    def __call__(x):
        return -x


class Prop:
    @property
    def __call__(self):
        return lambda x: -x


check("__call__ as a staticmethod", sorted([1, 3, 2], key=Static()) == [3, 2, 1])
check("__call__ as a property", sorted([1, 3, 2], key=Prop()) == [3, 2, 1])
check("a plain function, a lambda, a builtin and a bound method as keys",
      sorted(["bb", "a", "ccc"], key=len) == ["a", "bb", "ccc"] and sorted([3, 1, 2], key=lambda v: -v) == [3, 2, 1]
      and sorted(["b", "A", "c"], key=str.lower) == ["A", "b", "c"] and sorted([2, 3, 1], key=Base().__call__) == [3, 2, 1])
check("key=None", sorted([3, 1, 2], key=None) == [1, 2, 3])
check("an unorderable key is CPython's TypeError", err(lambda: sorted([1, "a"], key=Derived())).startswith("TypeError"))
check("key mutating the instance between calls", sorted([1, 2, 3], key=type("C", (), {"n": 0, "__call__": lambda self, x: x})()) == [1, 2, 3])

# ── json.loads ───────────────────────────────────────────────────────────────
doc = '{"a": 1, "b": [1, 2.5, null, true], "c": {"d": "x\\u00e9\\n"}, "e": ""}'
want = {"a": 1, "b": [1, 2.5, None, True], "c": {"d": "xé\n"}, "e": ""}
check("loads", json.loads(doc) == want)
check("loads scalars", json.loads("1") == 1 and json.loads(" [] ") == [] and json.loads('"s"') == "s" and json.loads("null") is None
      and json.loads("-0.5e1") == -5.0 and json.loads("NaN") != json.loads("NaN") and json.loads("-Infinity") == float("-inf"))
check("loads bytes / bytearray", json.loads(doc.encode()) == want and json.loads(bytearray(doc.encode())) == want)
check("loads UTF-16 bytes", json.loads('"é"'.encode("utf-16")) == "é")
check("loads a str subclass", json.loads(type("S", (str,), {})(doc)) == want)
check("loads with options", json.loads(doc, object_hook=lambda d: len(d)) == 4
      and json.loads("[1.5]", parse_float=str) == ["1.5"] and json.loads("[1]", parse_int=float) == [1.0]
      and json.loads('{"a": 1}', object_pairs_hook=list) == [("a", 1)])
check("loads strict=False", json.loads('"a\nb"', strict=False) == "a\nb")
check("loads strict error", err(lambda: json.loads('"a\nb"')).startswith("JSONDecodeError: Invalid control character at"))
check("loads(cls=)", json.loads("[1]", cls=json.JSONDecoder) == [1])

e = None
try:
    json.loads('{"a": }')
except json.JSONDecodeError as ex:
    e = ex
check("JSONDecodeError fields", e is not None and (e.msg, e.pos, e.lineno, e.colno) == ("Expecting value", 6, 1, 7)
      and str(e) == "Expecting value: line 1 column 7 (char 6)" and e.doc == '{"a": }')
e = None
try:
    json.loads('[1,\n 2,\n x]')
except json.JSONDecodeError as ex:
    e = ex
check("JSONDecodeError on a later line", e is not None and (e.lineno, e.colno, e.pos) == (3, 2, 9))
check("extra data", err(lambda: json.loads("[1] 2")) == "JSONDecodeError: Extra data: line 1 column 5 (char 4)")
check("empty", err(lambda: json.loads("")) == "JSONDecodeError: Expecting value: line 1 column 1 (char 0)")
check("BOM", err(lambda: json.loads("\ufeff[1]")) == "JSONDecodeError: Unexpected UTF-8 BOM (decode using utf-8-sig): line 1 column 1 (char 0)")
check("BOM in bytes decodes", json.loads(b"\xef\xbb\xbf[1]") == [1])
check("wrong type", err(lambda: json.loads(5)) == "TypeError: the JSON object must be str, bytes or bytearray, not int")
check("wrong type None", err(lambda: json.loads(None)) == "TypeError: the JSON object must be str, bytes or bytearray, not NoneType")

# the fast path steps aside for a replaced default decoder or a patched raw_decode
orig_dd = json._default_decoder


class Tagged(json.JSONDecoder):
    def decode(self, s, _w=None):
        return ["tagged", super().decode(s)]


json._default_decoder = Tagged()
check("a replaced json._default_decoder is used", json.loads("[1]") == ["tagged", [1]])
json._default_decoder = orig_dd
check("and the original is back", json.loads("[1]") == [1])
orig_raw = json.JSONDecoder.raw_decode


def patched(self, s, idx=0):
    v, end = orig_raw(self, s, idx)
    return ("patched", v), end


json.JSONDecoder.raw_decode = patched
try:
    got = json.loads("[2]")
finally:
    json.JSONDecoder.raw_decode = orig_raw
check("a patched JSONDecoder.raw_decode is used", got == ("patched", [2]))
check("and unpatched again", json.loads("[2]") == [2])

orig_it = json.JSONEncoder.iterencode


def patched_it(self, o, _one_shot=False):
    return iter(["<", "".join(orig_it(self, o, _one_shot)), ">"])


json.JSONEncoder.iterencode = patched_it
try:
    got = json.dumps([1])
finally:
    json.JSONEncoder.iterencode = orig_it
check("a patched JSONEncoder.iterencode is used", got == "<[1]>", repr(got))
check("and unpatched again", json.dumps([1]) == "[1]")

# dumps and loads round trip
for v in (want, [[], {}, [[[]]]], "é\u2028\U0001F600", 12345678901234567890, 1e300, [True, False, None]):
    check("round trip %r" % (v,), json.loads(json.dumps(v)) == v)
check("dumps", json.dumps({"a": [1, 2]}) == '{"a": [1, 2]}' and json.dumps("é") == '"\\u00e9"' and json.dumps(1, sort_keys=False) == "1")
check("dumps(**kw) goes the general way", json.dumps([1], indent=1) == "[\n 1\n]" and json.dumps({"b": 1, "a": 2}, sort_keys=True) == '{"a": 2, "b": 1}')

print("Results: %d passed, %d failed" % (passed, failed))
if failed:
    print("=== VM_AUDIT157 FAILED ===")
else:
    print("=== VM_AUDIT157 PASSED ===")
