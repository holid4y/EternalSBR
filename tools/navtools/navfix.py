#!/usr/bin/env python3
"""Post-process nav meshes with what the map itself says.

  navfix.py [--dry] <map> [<map>...]

1. Links a bot can never take are removed: the climb onto the next area is over 72u (the highest
   ledge a TFBot can crouch-jump, CTFBotLocomotion::GetMaxJumpHeight) along the whole shared edge.
2. Teleporters become paths: the areas inside each trigger_teleport get a one-way link to the area
   at its destination, so bots route through spawn-room teleporters and map shortcuts.

The nav the engine would load (custom/bot_overhaul > tf/maps > packed in the BSP) is read, backed
up once, and written back where it is loaded from (a packed nav is written as tf/maps/<map>.nav,
which the engine prefers over the BSP's copy)."""
import os, shutil, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from navlib import Nav, bsp_entities, bsp_models, bsp_packed, entity_bounds
from navaudit import Mesh, find_nav, bsp_path, vec, TF, MAX_CLIMB

BACKUP = "/srv/tf2/backups/navs-" + time.strftime("%Y%m%d")


def link_rise(a, b, d, samples=5):
    """Lowest climb from a into b across a's side d, over the overlap of the two areas."""
    if d in (0, 2):
        lo, hi = max(a.nw[0], b.nw[0]), min(a.se[0], b.se[0])
        if lo > hi: lo = hi = min(max((b.nw[0] + b.se[0]) / 2, a.nw[0]), a.se[0])
        y = a.nw[1] if d == 0 else a.se[1]
        pts = [(lo + (hi - lo) * i / (samples - 1), y) for i in range(samples)]
    else:
        lo, hi = max(a.nw[1], b.nw[1]), min(a.se[1], b.se[1])
        if lo > hi: lo = hi = min(max((b.nw[1] + b.se[1]) / 2, a.nw[1]), a.se[1])
        x = a.se[0] if d == 1 else a.nw[0]
        pts = [(x, lo + (hi - lo) * i / (samples - 1)) for i in range(samples)]
    return min(b.z_at(x, y) - a.z_at(x, y) for x, y in pts)


def direction(a, b):
    ca, cb = a.center(), b.center()
    dx, dy = cb[0] - ca[0], cb[1] - ca[1]
    if abs(dx) >= abs(dy): return 1 if dx > 0 else 3
    return 2 if dy > 0 else 0          # +y is south in nav space (nw has the smaller y)


def fix(m, dry=False):
    found = find_nav(m)
    bspp = bsp_path(m)
    if not bspp: return f"{m}: no bsp"
    bsp = open(bspp, "rb").read()
    if found:
        src, path, data = found
        out = path
    else:
        pk = bsp_packed(bsp, ".nav")
        if not pk: return f"{m}: no nav"
        src, data, out = "packed", pk[1], f"{TF}/maps/{m}.nav"
    nav = Nav.parse(data)
    mesh = Mesh(nav)

    removed = 0
    for a in nav.areas:
        for d in range(4):
            keep = []
            for t in a.conn[d]:
                b = mesh.byid.get(t)
                if b is not None and link_rise(a, b, d) > MAX_CLIMB:
                    removed += 1
                    continue
                keep.append(t)
            a.conn[d] = keep

    ents = bsp_entities(bsp)
    models = bsp_models(bsp)
    named = {}
    for e in ents:
        if e.get("targetname"): named.setdefault(e["targetname"], []).append(e)
    # a teleporter from the field into a spawn room is a pit/kill return, not a path;
    # one that starts inside a spawn room is how that team leaves it
    spawnrooms = [b for b in (entity_bounds(e, models) for e in ents if e.get("classname") == "func_respawnroom") if b]
    def in_spawn(p):
        return any(all(lo[i] - 32 <= p[i] <= hi[i] + 32 for i in range(3)) for lo, hi in spawnrooms)
    tele = skipped = 0
    for e in ents:
        if e.get("classname") != "trigger_teleport" or not e.get("target"): continue
        box = entity_bounds(e, models)
        dests = [vec(x.get("origin")) for x in named.get(e["target"], [])]
        dests = [p for p in dests if p]
        if not box or not dests: continue
        mins, maxs = box
        center = [(mins[i] + maxs[i]) / 2 for i in range(3)]
        if in_spawn(dests[0]) and not in_spawn(center):
            skipped += 1
            continue
        dest = mesh.area_at(dests[0])
        if dest is None: continue
        for a in nav.areas:
            if a is dest: continue
            if a.se[0] < mins[0] or a.nw[0] > maxs[0] or a.se[1] < mins[1] or a.nw[1] > maxs[1]: continue
            z = a.center()[2]
            if z < mins[2] - 40 or z > maxs[2]: continue
            d = direction(a, dest)
            if dest.id not in a.conn[d]:
                a.conn[d].append(dest.id)
                tele += 1

    msg = (f"{m}: {src}, removed {removed} unclimbable links, added {tele} teleporter links"
           f"{f' (skipped {skipped} into spawn rooms)' if skipped else ''} -> {out}")
    if dry or (removed == 0 and tele == 0 and src != "packed"):
        return msg + (" (dry run)" if dry else " (unchanged)")
    os.makedirs(f"{BACKUP}/{src}", exist_ok=True)
    if not os.path.exists(f"{BACKUP}/{src}/{m}.nav"):
        with open(f"{BACKUP}/{src}/{m}.nav", "wb") as f: f.write(data)
    tmp = out + ".tmp"
    with open(tmp, "wb") as f: f.write(nav.save())
    os.replace(tmp, out)
    return msg


if __name__ == "__main__":
    args = sys.argv[1:]
    dry = "--dry" in args
    for m in [a for a in args if a != "--dry"]:
        try:
            print(fix(m, dry), flush=True)
        except Exception as e:
            print(f"{m}: error {e!r}", flush=True)
