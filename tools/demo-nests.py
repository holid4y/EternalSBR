#!/usr/bin/env python3
"""Where real engineers build, from competitive STV demos on demos.tf.

For every map in the vanilla and Medieval rotations it downloads a few recent demos with a full
game (12+ players), runs tools/demonests on each and merges what it finds into
server/tf/scriptdata/atlas_humans_<map>.txt, which engineers.nut reads:

    <kind> <team> <x> <y> <z> <minutes per game>

kind S sentry, D dispenser, E teleporter entrance, X teleporter exit. Spots closer than 128
units are one spot. Only demos of the exact map are used: another version can move things.

    tools/demo-nests.py                 every map in the rotations
    tools/demo-nests.py pl_upward ...   only these maps
    --demos N                           demos per map (default 4)
"""
import argparse
import json
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
ANALYSER = REPO / "tools/demonests/target/release/demonests"
OUT = REPO / "server/tf/scriptdata"
CYCLES = ["mapcycle.txt", "mapcycle_medieval.txt"]
UA = {"User-Agent": "demonests/0.1"}
MERGE = 128.0
RATE = 3 * 1024 * 1024   # bytes per second


def rotation():
    maps = []
    for name in CYCLES:
        for line in (REPO / "server/tf/cfg" / name).read_text().splitlines():
            line = line.split("//")[0].strip()
            if line and line not in maps:
                maps.append(line.split("/")[-1])
    return maps


def demos_for(map_name, want):
    found, page = [], 1
    while len(found) < want and page <= 4:
        q = urllib.parse.urlencode({"map": map_name, "page": page})
        with urllib.request.urlopen(urllib.request.Request(f"https://api.demos.tf/demos?{q}", headers=UA), timeout=30) as r:
            batch = json.load(r)
        if not batch:
            break
        found += [d for d in batch if d["map"] == map_name and d.get("playerCount", 0) >= 12 and d.get("duration", 0) >= 600]
        page += 1
    return found[:want]


def analyse(url, tmp):
    dem = Path(tmp) / "d.dem"
    # capped, so a game on the same connection doesn't lag while this runs
    with urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=300) as r, dem.open("wb") as f:
        while chunk := r.read(256 * 1024):
            f.write(chunk)
            time.sleep(len(chunk) / RATE)
    out = subprocess.run([ANALYSER, dem], capture_output=True, text=True, timeout=600).stdout
    dem.unlink()
    rows = []
    for line in out.splitlines():
        k, team, x, y, z, secs = line.split()
        rows.append((k, team, float(x), float(y), float(z), float(secs)))
    return rows


def merge(rows, games):
    spots = []   # [kind, team, x, y, z, secs]
    for k, team, x, y, z, secs in sorted(rows, key=lambda r: -r[5]):
        for s in spots:
            if s[0] == k and s[1] == team and ((s[2] - x) ** 2 + (s[3] - y) ** 2 + (s[4] - z) ** 2) ** 0.5 < MERGE:
                w = s[5] + secs   # weighted centre, so the spot drifts towards where it stood longest
                s[2], s[3], s[4] = (s[2] * s[5] + x * secs) / w, (s[3] * s[5] + y * secs) / w, (s[4] * s[5] + z * secs) / w
                s[5] = w
                break
        else:
            spots.append([k, team, x, y, z, secs])
    spots.sort(key=lambda s: (s[0], s[1], -s[5]))
    return [f"{k} {t} {x:.0f} {y:.0f} {z:.0f} {s / 60.0 / games:.2f}" for k, t, x, y, z, s in spots if s / 60.0 / games >= 0.2]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("maps", nargs="*")
    ap.add_argument("--demos", type=int, default=4)
    args = ap.parse_args()
    if not ANALYSER.exists():
        sys.exit("build the analyser first: cargo build --release --manifest-path tools/demonests/Cargo.toml")
    OUT.mkdir(parents=True, exist_ok=True)
    for m in args.maps or rotation():
        try:
            demos = demos_for(m, args.demos)
        except Exception as e:
            print(f"{m}: demos.tf failed ({e})")
            continue
        if not demos:
            print(f"{m}: no demos")
            continue
        rows, games = [], 0
        with tempfile.TemporaryDirectory() as tmp:
            for d in demos:
                try:
                    rows += analyse(d["url"], tmp)
                    games += 1
                except Exception as e:
                    print(f"{m}: demo {d['id']} failed ({e})")
        if games == 0:
            continue
        lines = merge(rows, games)
        if not lines:
            print(f"{m}: {games} demos, nothing kept long enough")
            continue
        (OUT / f"atlas_humans_{m}.txt").write_text("\n".join(lines) + "\n")
        count = {k: sum(1 for l in lines if l[0] == k) for k in "SDEX"}
        print(f"{m}: {games} demos, {count['S']} sentry, {count['D']} dispenser, {count['E']}+{count['X']} teleporter spots")


if __name__ == "__main__":
    main()
