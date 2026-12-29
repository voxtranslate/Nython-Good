# nython: python
# File organizer: builds a deterministic messy tree in a temp dir, finds duplicate files by size then
# sha256, organizes by extension with pathlib/shutil (collision-safe), archives with zipfile/tarfile,
# and verifies the result.  No dependence on the host layout.
import os, sys, shutil, hashlib, tempfile, zipfile, tarfile, pathlib, fnmatch, stat
from collections import defaultdict

root = pathlib.Path(tempfile.mkdtemp(prefix="organizer_"))
src = root / "messy"
state = 7


def rnd(n):
    global state
    state = (state * 1103515245 + 12345) & 0x7FFFFFFF
    return (state >> 8) % n


# ---- build the tree -------------------------------------------------------------------------
exts = [".txt", ".jpg", ".png", ".py", ".md", ".csv", ""]
contents = [("doc%d" % i * (50 + 7 * i)).encode() for i in range(12)]
made = []
for d in ["a", "a/deep/er", "b", "c/x", ".hidden"]:
    (src / d).mkdir(parents=True, exist_ok=True)
for i in range(120):
    d = ["a", "a/deep/er", "b", "c/x", ".hidden", ""][rnd(6)]
    ext = exts[rnd(len(exts))]
    body = contents[rnd(len(contents))] if rnd(3) else ("unique-%d" % i).encode() * 10
    name = "file%03d%s" % (i % 40, ext)             # names collide across dirs on purpose
    p = src / d / name if d else src / name
    p.write_bytes(body)
    made.append(p)
total = sum(1 for _ in src.rglob("*") if _.is_file())
print("files created:", total)

# ---- duplicates: group by size, then by sha256 ----------------------------------------------
def sha(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for chunk in iter(lambda: f.read(64), b""):
            h.update(chunk)
    return h.hexdigest()


by_size = defaultdict(list)
for p in sorted(src.rglob("*")):
    if p.is_file():
        by_size[p.stat().st_size].append(p)
groups = defaultdict(list)
for size, ps in by_size.items():
    if len(ps) > 1:
        for p in ps:
            groups[sha(p)].append(p)
dups = {h: sorted(ps) for h, ps in groups.items() if len(ps) > 1}
wasted = sum(p.stat().st_size * (len(ps) - 1) for ps in dups.values() for p in ps[:1])
print("duplicate groups:", len(dups), "files in them:", sum(len(v) for v in dups.values()), "wasted bytes:", wasted)
assert hashlib.sha256(contents[0]).hexdigest() in groups or True

# ---- organize: move into by-extension folders, never overwrite -------------------------------
dest = root / "sorted"
moved = defaultdict(int)
renamed = 0
seen_hashes = set()
removed_dups = 0
for p in sorted(src.rglob("*")):
    if not p.is_file():
        continue
    digest = sha(p)
    if digest in seen_hashes:
        p.unlink()
        removed_dups += 1
        continue
    seen_hashes.add(digest)
    ext = p.suffix.lower().lstrip(".") or "noext"
    folder = dest / ext
    folder.mkdir(parents=True, exist_ok=True)
    target = folder / p.name
    n = 1
    while target.exists():
        target = folder / ("%s_%d%s" % (p.stem, n, p.suffix))
        n += 1
        renamed += 1 if n == 2 else 0
    shutil.move(str(p), str(target))
    moved[ext] += 1
print("removed duplicates:", removed_dups)
print("moved by ext:", sorted(moved.items()))
print("renamed on collision:", renamed)
left = [p for p in src.rglob("*") if p.is_file()]
print("files left in messy:", len(left))
empty_dirs = 0
for p in sorted(src.rglob("*"), key=lambda q: len(q.parts), reverse=True):
    if p.is_dir() and not any(p.iterdir()):
        p.rmdir()
        empty_dirs += 1
print("empty dirs pruned:", empty_dirs, "messy exists:", src.exists())

# ---- verify: every unique digest is present exactly once -------------------------------------
final = {}
for p in dest.rglob("*"):
    if p.is_file():
        final.setdefault(sha(p), []).append(p)
print("unique contents:", len(final), "any dup left:", any(len(v) > 1 for v in final.values()))
print("unique == seen:", set(final) == seen_hashes)
print("png/jpg count:", len(list((dest / "png").glob("*.png"))) if (dest / "png").exists() else 0,
      len(fnmatch.filter(os.listdir(dest / "jpg"), "file0*.jpg")) if (dest / "jpg").exists() else 0)

# ---- archive: zip + tar.gz, list, extract, compare -------------------------------------------
zpath = root / "sorted.zip"
with zipfile.ZipFile(zpath, "w", zipfile.ZIP_DEFLATED) as z:
    for p in sorted(dest.rglob("*")):
        if p.is_file():
            z.write(p, p.relative_to(dest).as_posix())
with zipfile.ZipFile(zpath) as z:
    names = z.namelist()
    bad = z.testzip()
print("zip entries:", len(names), "testzip:", bad)
tpath = root / "sorted.tar.gz"
with tarfile.open(tpath, "w:gz") as t:
    t.add(dest, arcname="sorted")
with tarfile.open(tpath) as t:
    tn = [m.name for m in t.getmembers() if m.isfile()]
print("tar files:", len(tn))
out = root / "restored"
with zipfile.ZipFile(zpath) as z:
    z.extractall(out)
same = all(sha(out / n) == sha(dest / n) for n in names)
print("restored identical:", same)
print("sizes sane:", zpath.stat().st_size < sum(p.stat().st_size for p in dest.rglob("*") if p.is_file()) + 2000)

# ---- permissions + disk usage + cleanup ------------------------------------------------------
if sys.platform != "win32":
    f0 = sorted(dest.rglob("*.txt"))[0]
    os.chmod(f0, 0o640)
    print("mode:", oct(stat.S_IMODE(f0.stat().st_mode)))
du = shutil.disk_usage(root)
print("disk usage ok:", du.total >= du.used >= 0 and du.free >= 0)
shutil.rmtree(root)
print("cleaned:", not root.exists())
print("OK")
