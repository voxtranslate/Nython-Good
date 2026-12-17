#!/usr/bin/env python3
"""psutil's public surface and values: lib/psutil.ny against the real psutil.

    python3 tools/psutil_diff.py [--bin build/nython-cli] [-v]

Compares (1) the public names of the module and of Process, and (2) the values
that do not change between two calls (cpu_count, memory totals, disk usage totals,
partitions, interface addresses/stats, a child's identity facts).  The real
psutil is the host python3's; without it only the surface list is printed."""
import argparse, json, os, subprocess, sys

PROBE = r'''
import json, os, subprocess, sys
import psutil
out = {}
def tup(x):
    return [list(t) if isinstance(t, tuple) else t for t in x] if isinstance(x, (list, tuple)) else x
import types
out["module"] = sorted(n for n in dir(psutil) if not n.startswith("_") and not isinstance(getattr(psutil, n), types.ModuleType))
out["Process"] = sorted(n for n in dir(psutil.Process) if not n.startswith("_"))
out["cpu_count"] = [psutil.cpu_count(), psutil.cpu_count(logical=False)]
vm = psutil.virtual_memory()
out["mem_total"] = vm.total
def nt(k):
    for m in (psutil, getattr(psutil, "_common", None), getattr(psutil, "_pslinux", None)):
        if m is not None and hasattr(m, k):
            return getattr(m, k)
out["fields"] = {k: list(nt(k)._fields) for k in ("scputimes", "svmem", "sswap", "sdiskusage", "sdiskpart", "sdiskio", "snetio", "snicaddr", "snicstats", "sconn", "pconn", "pmem", "pfullmem", "pcputimes", "popenfile", "pthread", "puids", "pgids", "pio", "pctxsw", "scpustats", "scpufreq", "shwtemp", "sfan", "sbattery", "suser") if nt(k) is not None}
out["swap_total"] = psutil.swap_memory().total
du = psutil.disk_usage("/")
out["disk_total"] = du.total
out["partitions"] = [tuple(p) for p in psutil.disk_partitions()]
out["if_addrs"] = {k: sorted((int(a.family), a.address, a.netmask) for a in v) for k, v in psutil.net_if_addrs().items()}
out["if_stats"] = {k: [v.isup, int(v.duplex), v.speed, v.mtu, v.flags] for k, v in psutil.net_if_stats().items()}
out["boot_time"] = psutil.boot_time()
c = subprocess.Popen(["sleep", "30"])
p = psutil.Process(c.pid)
out["child"] = {"name": p.name(), "exe": p.exe(), "cmdline": p.cmdline(), "ppid": p.ppid() == os.getpid(), "uids": list(p.uids()), "gids": list(p.gids()),
                "cwd": p.cwd(), "nice": p.nice(), "terminal": p.terminal(), "num_threads": p.num_threads(), "affinity": p.cpu_affinity(),
                "create": abs(p.create_time() - __import__("time").time()) < 10, "username": p.username(), "num_fds": p.num_fds()}
out["pids_have_init"] = 1 in psutil.pids()
c.kill(); c.wait()
print(json.dumps(out))
'''


def run(cmd, env=None):
    r = subprocess.run(cmd, input=PROBE, capture_output=True, text=True, env=env)
    if r.returncode:
        sys.stderr.write(r.stderr[-2000:])
        return None
    return json.loads(r.stdout.strip().splitlines()[-1])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default="build/nython-cli")
    ap.add_argument("-v", action="store_true")
    a = ap.parse_args()
    real = run([sys.executable, "-"]) if True else None
    ours = run([a.bin, "-"])
    if real is None or ours is None:
        print("could not run one side")
        return 2
    bad = 0
    for key in ("module", "Process"):
        miss = sorted(set(real[key]) - set(ours[key]))
        print("%-10s %3d / %3d names  missing: %s" % (key, len(set(real[key]) & set(ours[key])), len(real[key]), " ".join(miss)))
    for k in real:
        if k in ("module", "Process"):
            continue
        if k == "fields":
            ours[k] = {n: v for n, v in ours[k].items() if n in real[k]}
        if real[k] != ours[k]:
            bad += 1
            print("DIFF %s\n  real: %s\n  ours: %s" % (k, json.dumps(real[k])[:400], json.dumps(ours[k])[:400]))
        elif a.v:
            print("same %s" % k)
    print("%d value groups differ" % bad)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
