# nython: python
# vm_audit158: round 93 (speed): the index of a long string. len(s), s[i],
# s[a:b], s.find(x, i) & co. count characters; a long string keeps what the
# first walk learned (ASCII or not, its length, where every 64th character
# starts), so a loop over it is no longer quadratic. Each answer is checked
# against a reference built by iterating the characters (never by indexing),
# over texts of one-, two-, three- and four-byte characters, at the sizes
# around the index's thresholds. Passes under python3.
import sys
import time

passed = 0
failed = 0


def check(name, cond):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("FAIL:", name)


def raises(exc, fn):
    try:
        fn()
    except exc:
        return True
    except Exception:
        return False
    return False


ALPHA = ["a", "b", "c", " ", "\n", "xyz", "é", "ß", "€", "中", "文", "😀", "𝄞", "Ж"]


def make(n_chars, kinds, seed=7):
    # n_chars characters drawn from the pieces in kinds (a deterministic LCG)
    out = []
    x = seed
    count = 0
    while count < n_chars:
        x = (x * 1103515245 + 12345) & 0x7FFFFFFF
        piece = kinds[(x >> 8) % len(kinds)]
        out.append(piece)
        count += len(piece)
    return "".join(out)[:n_chars]


def ref_find(chars, sub, start=None, end=None):
    n = len(chars)
    s = 0 if start is None else start
    e = n if end is None else end
    if s < 0:
        s = max(0, s + n)
    if e < 0:
        e = max(0, e + n)
    e = min(e, n)
    m = len(sub)
    if s > n:
        return -1
    i = s
    while i + m <= e:
        if chars[i:i + m] == list(sub):
            return i
        i += 1
    return -1


KINDS = {
    "ascii": ["a", "b", "c", " ", "\n", "xyz", "0123"],
    "latin": ["a", "b", "é", "ß", " ", "xyz"],
    "bmp": ["a", "€", "中", "文", "Ж", " ", "ß"],
    "astral": ["a", "😀", "𝄞", "中", "é", "b"],
}
SIZES = [1, 63, 64, 65, 127, 128, 129, 511, 512, 513, 1000, 4097]

# ---- len, s[i], negative i, errors, over every size and alphabet
for kname, kinds in KINDS.items():
    for n in SIZES:
        s = make(n, kinds, seed=n + 3)
        chars = list(s)
        ok_len = len(s) == n == len(chars)
        check("len %s %d" % (kname, n), ok_len)
        bad = 0
        for i in list(range(0, n, 1 if n < 300 else 7)) + [n - 1]:
            if s[i] != chars[i] or s[-n + i] != chars[i]:
                bad += 1
        check("index %s %d" % (kname, n), bad == 0)
        check("index out of range %s %d" % (kname, n),
              raises(IndexError, lambda: s[n]) and raises(IndexError, lambda: s[-n - 1]))

# ---- slices, steps, bounds past the ends
for kname, kinds in KINDS.items():
    for n in (100, 511, 512, 700, 3000):
        s = make(n, kinds, seed=n)
        chars = list(s)
        bad = 0
        bounds = [None, 0, 1, 5, 63, 64, 65, n // 2, n - 1, n, n + 10, -1, -5, -64, -65, -n, -n - 10]
        for a in bounds:
            for b in bounds:
                if s[a:b] != "".join(chars[a:b]):
                    bad += 1
        check("slice %s %d" % (kname, n), bad == 0)
        bad = 0
        for step in (2, 3, 7, 64, -1, -2, -5):
            for a in (None, 0, 3, n // 3, -2):
                for b in (None, n // 2, n, -3, 1):
                    if s[a:b:step] != "".join(chars[a:b:step]):
                        bad += 1
        check("stepped slice %s %d" % (kname, n), bad == 0)
        check("whole slice %s %d" % (kname, n), s[:] == s and s[::-1] == "".join(chars[::-1]))

# ---- find / rfind / index / count / startswith / endswith with bounds
for kname, kinds in KINDS.items():
    n = 2000
    s = make(n, kinds, seed=99)
    chars = list(s)
    probes = [s[0:1], s[5:9], s[600:604], s[-3:], s[1000:1010], "zzzzq", "", s[63:66], s[64:65], s[1500:1530]]
    bad = 0
    for sub in probes:
        for st in (None, 0, 1, 63, 64, 65, 500, 1999, 2000, 2500, -10, -2500):
            for en in (None, 3, 64, 700, 1999, 2000, 5000, -1, -2500):
                got = s.find(sub, *([] if st is None else [st]) + ([] if en is None else [en])) if (st is not None or en is None) else None
                if st is None and en is not None:
                    continue
                want = ref_find(chars, sub, st, en)
                if got != want:
                    bad += 1
                    if bad < 4:
                        print("  find", kname, repr(sub[:6]), st, en, got, want)
    check("find %s" % kname, bad == 0)
    bad = 0
    for sub in probes:
        want = -1
        m = len(sub)
        i = n - m
        while i >= 0:
            if chars[i:i + m] == list(sub):
                want = i
                break
            i -= 1
        if s.rfind(sub) != want:
            bad += 1
        if s.count(sub) != sum(1 for i in range(n - m + 1) if chars[i:i + m] == list(sub)) and sub:
            bad += 1
    check("rfind/count %s" % kname, bad == 0)
    sub = s[700:705]
    first = ref_find(chars, sub)
    check("index %s" % kname, s.index(sub) == first)
    check("index missing %s" % kname, raises(ValueError, lambda: s.index("zzzzq")))
    check("startswith %s" % kname, s.startswith(s[:7]) and s.startswith(s[300:305], 300) and not s.startswith("zzzzq"))
    check("endswith %s" % kname, s.endswith(s[-7:]) and s.endswith(s[290:299], 0, 299) and not s.endswith("zzzzq"))
    check("startswith tuple %s" % kname, s.startswith(("zzzzq", s[:3])))
    check("find after first %s" % kname, s.find(sub, first + 1) == ref_find(chars, sub, first + 1))

# ---- a loop over a long text: a tokenizer's s[i], len(s), s[i:j], s.find
text = make(60000, KINDS["bmp"], seed=5) + make(20000, KINDS["ascii"], seed=6)
chars = list(text)
t0 = time.time()
i = 0
n = len(text)
words = 0
pieces = 0
while i < n:
    c = text[i]
    if c == " ":
        i += 1
        continue
    j = text.find(" ", i)
    if j < 0:
        j = n
    w = text[i:j]
    if w != "".join(chars[i:j]):
        pieces += 1
    words += 1
    i = j
dt = time.time() - t0
check("tokenizer loop: every word equal to the reference", pieces == 0 and words > 1000)
check("tokenizer loop is not quadratic (%.2fs)" % dt, dt < 8.0)
t0 = time.time()
tot = 0
for k in range(0, 80000, 1):
    if text[k] == "a":
        tot += 1
    tot += len(text) & 1
dt = time.time() - t0
check("indexing 80,000 times (%.2fs)" % dt, dt < 8.0 and tot >= 0)

# ---- two long texts of one length (the index belongs to the text, not its size)
a = make(3000, KINDS["bmp"], seed=1)
b = make(3000, KINDS["bmp"], seed=2)
check("same length, different text", len(a) == len(b) == 3000 and a != b)
bad = 0
for k in (0, 1, 63, 64, 65, 1500, 2999, -1):
    if a[k] != list(a)[k] or b[k] != list(b)[k]:
        bad += 1
check("alternating texts: indexes", bad == 0)
check("alternating texts: slices", a[10:20] == "".join(list(a)[10:20]) and b[10:20] == "".join(list(b)[10:20]) and a[100:200] != b[100:200])
check("alternating texts: find", a.find(b[500:504]) == ref_find(list(a), b[500:504]) and b.find(a[800:803]) == ref_find(list(b), a[800:803]))

# ---- results and indexes stay separate when text is built and changed
s = make(2000, KINDS["astral"], seed=11)
t = s + "é"
check("grown text: length", len(t) == len(s) + 1 and t[-1] == "é" and t[len(s)] == "é")
u = s[:1000] + "中" + s[1000:]
check("edited text: length and char", len(u) == len(s) + 1 and u[1000] == "中" and u[1001] == s[1000] and u[:1000] == s[:1000])
v = s.replace(s[10:12], "")
check("replaced text: length", len(v) == len("".join(list(s)).replace(s[10:12], "")))
w = s.upper()
check("upper text: length", len(w) == len("".join(list(s)).upper()))

# ---- the other methods that take the index
s = make(1500, KINDS["bmp"], seed=21)
chars = list(s)
check("len() of a long string = len of its characters", len(s) == len(chars) == 1500)
check("str(s) / s + '' / s * 1 keep the length", len(str(s)) == 1500 and len(s + "") == 1500 and len(s * 1) == 1500)
def _unpack_two():
    p, q = s


check("unpack count of a long string", raises(ValueError, _unpack_two))
x, y = s[:2]
check("unpack a short slice", x == chars[0] and y == chars[1])

print("Results: %d passed, %d failed" % (passed, failed))
if failed:
    sys.exit(1)
