#!/usr/bin/env python3
"""Audit the nav mesh of every map in the rotation: which file the engine uses, whether it was
analyzed, links a bot cannot climb, and whether each team's spawns reach every objective and
pickup. Prints one line per map plus a JSON report."""
import json, os, sys
from collections import deque
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from navlib import Nav, bsp_entities, bsp_packed

TF = "/srv/tf2/server/tf"
MAX_CLIMB = 72.0       # CTFBotLocomotion::GetMaxJumpHeight (crouch-jump); anything higher is impossible
STEP = 18.0


def find_nav(m):
    for src, p in (("overhaul", f"{TF}/custom/bot_overhaul/maps/{m}.nav"), ("loose", f"{TF}/maps/{m}.nav")):
        if os.path.exists(p):
            return src, p, open(p, "rb").read()
    return None


def bsp_path(m):
    p = f"{TF}/maps/{m}.bsp"
    return p if os.path.exists(p) else None


def vec(s):
    try:
        return tuple(float(x) for x in s.split()[:3])
    except (ValueError, AttributeError):
        return None


class Mesh:
    def __init__(self, nav):
        self.nav = nav
        self.byid = {a.id: a for a in nav.areas}
        # 2D grid index for point lookups
        self.cell = 256.0
        self.grid = {}
        for a in nav.areas:
            for gx in range(int(a.nw[0] // self.cell), int(a.se[0] // self.cell) + 1):
                for gy in range(int(a.nw[1] // self.cell), int(a.se[1] // self.cell) + 1):
                    self.grid.setdefault((gx, gy), []).append(a)

    def area_at(self, p, up=120.0, down=400.0):
        """Area under a point (the closest floor within reach), else the nearest centre within 300u."""
        best, bd = None, 1e18
        for a in self.grid.get((int(p[0] // self.cell), int(p[1] // self.cell)), []):
            if a.nw[0] - 1 <= p[0] <= a.se[0] + 1 and a.nw[1] - 1 <= p[1] <= a.se[1] + 1:
                dz = p[2] - a.z_at(p[0], p[1])
                if -up <= dz <= down and abs(dz) < bd:
                    best, bd = a, abs(dz)
        if best: return best
        for a in self.nav.areas:
            c = a.center()
            d = (c[0] - p[0]) ** 2 + (c[1] - p[1]) ** 2 + (2 * (c[2] - p[2])) ** 2
            if d < bd: best, bd = a, d
        return best if bd < 300.0 ** 2 else None

    def edge_rise(self, a, b, d):
        """Height to climb from a into b across a's side d (0 N, 1 E, 2 S, 3 W)."""
        if d in (0, 2):
            lo, hi = max(a.nw[0], b.nw[0]), min(a.se[0], b.se[0])
            x = (lo + hi) / 2 if lo <= hi else (a.nw[0] + a.se[0]) / 2
            y = a.nw[1] if d == 0 else a.se[1]
        else:
            lo, hi = max(a.nw[1], b.nw[1]), min(a.se[1], b.se[1])
            y = (lo + hi) / 2 if lo <= hi else (a.nw[1] + a.se[1]) / 2
            x = a.se[0] if d == 1 else a.nw[0]
        return b.z_at(x, y) - a.z_at(x, y)

    def reach(self, starts):
        seen, q = set(starts), deque(starts)
        while q:
            a = self.byid[q.popleft()]
            for d in range(4):
                for t in a.conn[d]:
                    if t in self.byid and t not in seen:
                        seen.add(t); q.append(t)
            for t in a.ladders[0] + a.ladders[1]:
                pass   # ladder ids are ladders, not areas; TF maps rarely use them
        return seen


def audit(m):
    rep = {"map": m}
    found = find_nav(m)
    bspp = bsp_path(m)
    bsp = open(bspp, "rb").read() if bspp else None
    packed = bsp_packed(bsp, ".nav") if bsp else None
    if found:
        rep["source"], _, data = found
        if packed: rep["also_packed"] = True
    elif packed:
        rep["source"], data = "packed", packed[1]
    else:
        rep["source"] = "none"; return rep
    nav = Nav.parse(data)
    mesh = Mesh(nav)
    rep["analyzed"] = nav.analyzed
    rep["areas"] = len(nav.areas)
    rep["tiny"] = sum(1 for a in nav.areas if min(a.size()) < 12)
    rep["hiding"] = sum(len(a.hiding) for a in nav.areas)
    rep["visdata"] = sum(1 for a in nav.areas if a.visible or a.inherit)
    tf = 0
    for a in nav.areas: tf |= a.tf
    rep["tf_attrs"] = tf
    links = bad = oneway = 0
    badlist = []
    for a in nav.areas:
        for d in range(4):
            for t in a.conn[d]:
                b = mesh.byid.get(t)
                if not b: continue
                links += 1
                if a.id not in mesh.byid[t].conn[(d + 2) % 4]: oneway += 1
                rise = mesh.edge_rise(a, b, d)
                if rise > MAX_CLIMB:
                    bad += 1; badlist.append((a.id, t, round(rise)))
    rep["links"], rep["oneway"], rep["unclimbable"] = links, oneway, bad
    rep["unclimbable_list"] = badlist[:50]

    ents = bsp_entities(bsp) if bsp else []
    spawns = {2: [], 3: []}
    for e in ents:
        if e.get("classname") == "info_player_teamspawn" and e.get("TeamNum") in ("2", "3") and e.get("StartDisabled", "0") == "0":
            p = vec(e.get("origin"))
            if p: spawns[int(e["TeamNum"])].append(p)
    reach = {}
    for team, pts in spawns.items():
        starts = {x.id for x in (mesh.area_at(p) for p in pts) if x}
        reach[team] = mesh.reach(starts) if starts else set()
        rep[f"reach_{team}"] = round(len(reach[team]) / max(1, len(nav.areas)), 3)
        rep[f"spawns_{team}"] = len(pts)
    objs = []
    for e in ents:
        cls = e.get("classname", "")
        if cls in ("team_control_point", "item_teamflag", "func_capturezone", "path_track") :
            if cls == "path_track" and not e.get("targetname", "").lower().startswith(("start", "minecart_path_1", "pl_path_1")):
                continue
            p = vec(e.get("origin"))
            if p: objs.append((cls, e.get("targetname", ""), p))
    missing = []
    for cls, name, p in objs:
        a = mesh.area_at(p)
        if a is None:
            missing.append(f"{cls}:{name}:no-area"); continue
        for team in (2, 3):
            if reach[team] and a.id not in reach[team]:
                missing.append(f"{cls}:{name}:unreachable-{team}")
    rep["objectives"] = len(objs)
    rep["objective_problems"] = missing
    packs = [vec(e.get("origin")) for e in ents if e.get("classname", "").startswith(("item_healthkit", "item_ammopack"))]
    packs = [p for p in packs if p]
    rep["packs"] = len(packs)
    rep["packs_unreachable"] = sum(1 for p in packs if (lambda a: a is None or (reach[2] and reach[3] and a.id not in reach[2] | reach[3]))(mesh.area_at(p)))
    # islands: areas neither team can reach
    both = reach[2] | reach[3]
    rep["orphan_areas"] = sum(1 for a in nav.areas if a.id not in both) if both else None
    return rep


def main():
    maps = [l.strip() for l in open(f"{TF}/cfg/mapcycle.txt") if l.strip() and not l.startswith("//")]
    if len(sys.argv) > 1: maps = sys.argv[1:]
    out = []
    for m in maps:
        try:
            r = audit(m)
        except Exception as e:
            r = {"map": m, "error": repr(e)}
        out.append(r)
        if "error" in r or r.get("source") == "none":
            print(f"{m:34} {r.get('source', 'ERR')} {r.get('error', '')}"); continue
        print(f"{m:34} {r['source']:8} an={int(r['analyzed'])} areas={r['areas']:5} tiny={r['tiny']:4} hide={r['hiding']:5} "
              f"vis={r['visdata']:5} climb!={r['unclimbable']:3} reachR={r.get('reach_2')} reachB={r.get('reach_3')} "
              f"orphan={r['orphan_areas']} obj={r['objectives']} probs={len(r['objective_problems'])} packs={r['packs']}/{r['packs_unreachable']}")
    json.dump(out, open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "navaudit.json"), "w"), indent=1)


if __name__ == "__main__":
    main()
