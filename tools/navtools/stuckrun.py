#!/usr/bin/env python3
"""Measure how often bots get stuck per map on the private test srcds (tf2-test).

  stuckrun.py <minutes> <map> [<map>...]

Loads each map, lets the bots play for <minutes>, and counts the engine's own
'"<bot>" stuck (position ...)' log lines. Prints stuck events per minute and the top hotspots."""
import collections, math, os, re, subprocess, sys, time

LOG = "/srv/tf2/navgen/test.log"


def con(cmd):
    return subprocess.run(["atlas-testcon", cmd], capture_output=True, text=True).stdout


def run(m, minutes):
    con(f"changelevel {m}")
    for _ in range(60):
        time.sleep(5)
        if f"map     : {m}" in con("status"): break
    else:
        return f"{m}: did not load"
    # count from the end of setup: bots waiting at closed spawn gates are not stuck
    mark = os.path.getsize(LOG)
    for _ in range(40):
        time.sleep(5)
        with open(LOG, "rb") as f:
            f.seek(mark)
            if b"Round_Setup_End" in f.read() or b"Round_Start" in f.read(): break
    time.sleep(5)
    start = os.path.getsize(LOG)
    time.sleep(minutes * 60)
    with open(LOG, "rb") as f:
        f.seek(start)
        text = f.read().decode("utf-8", "replace")
    hits = collections.Counter()
    n = 0
    for mm in re.finditer(r'<BOT><(\w+)>" stuck \(position "(\S+) (\S+) (\S+)"', text):
        n += 1
        x, y, z = (float(mm.group(i)) for i in (2, 3, 4))
        hits[(round(x / 200) * 200, round(y / 200) * 200, round(z / 100) * 100, mm.group(1))] += 1
    top = ", ".join(f"{v}@{k[:3]}{k[3][0]}" for k, v in hits.most_common(3))
    return f"{m}: {n} stuck in {minutes} min = {n / minutes:.2f}/min; hotspots {top}"


if __name__ == "__main__":
    minutes = float(sys.argv[1])
    for m in sys.argv[2:]:
        print(run(m, minutes), flush=True)
