#!/usr/bin/env python3
"""Compare a regenerated nav with the one it replaced.

  navcompare.py <map> [<map>...]

old = /srv/tf2/backups/navs-<date>/<map>.nav (a loose nav we generated before), or the nav packed
in the BSP; new = tf/maps/<map>.nav. Prints both audits and a verdict per map."""
import glob, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from navlib import Nav, bsp_packed, bsp_entities
import navaudit
from navaudit import Mesh, bsp_path, vec, TF

BACKUPS = sorted(glob.glob("/srv/tf2/backups/navs-*"))


def metrics(nav, ents):
    mesh = Mesh(nav)
    spawns = {2: [], 3: []}
    for e in ents:
        if e.get("classname") == "info_player_teamspawn" and e.get("TeamNum") in ("2", "3"):
            p = vec(e.get("origin"))
            if p: spawns[int(e["TeamNum"])].append(p)
    reach = {}
    for t, pts in spawns.items():
        starts = {a.id for a in (mesh.area_at(p) for p in pts) if a}
        reach[t] = mesh.reach(starts) if starts else set()
    both = reach[2] | reach[3]
    n = len(nav.areas)
    objs = [vec(e.get("origin")) for e in ents if e.get("classname") in ("team_control_point", "item_teamflag")]
    objs = [p for p in objs if p]
    obj_ok = sum(1 for p in objs if (lambda a: a is not None and a.id in reach[2] and a.id in reach[3])(mesh.area_at(p)))
    packs = [vec(e.get("origin")) for e in ents if e.get("classname", "").startswith(("item_healthkit", "item_ammopack"))]
    packs = [p for p in packs if p]
    packs_ok = sum(1 for p in packs if (lambda a: a is not None and a.id in both)(mesh.area_at(p)))
    return {"areas": n, "reach": round(len(both) / max(1, n), 3), "reached": len(both),
            "obj": f"{obj_ok}/{len(objs)}", "obj_ok": obj_ok, "packs": f"{packs_ok}/{len(packs)}", "packs_ok": packs_ok}


def old_nav(m, bsp):
    for b in reversed(BACKUPS):
        for p in (f"{b}/{m}.nav", f"{b}/loose/{m}.nav"):
            if os.path.exists(p): return "backup", open(p, "rb").read()
    pk = bsp_packed(bsp, ".nav")
    return ("packed", pk[1]) if pk else (None, None)


def compare(m):
    bp = bsp_path(m)
    bsp = open(bp, "rb").read()
    ents = bsp_entities(bsp)
    src, old = old_nav(m, bsp)
    new = open(f"{TF}/maps/{m}.nav", "rb").read()
    a = metrics(Nav.parse(old), ents) if old else None
    b = metrics(Nav.parse(new), ents)
    better = a is None or (b["obj_ok"] >= a["obj_ok"] and b["packs_ok"] >= a["packs_ok"] and b["reached"] >= a["reached"] * 0.97)
    return m, src, a, b, better


if __name__ == "__main__":
    for m in sys.argv[1:]:
        try:
            m, src, a, b, better = compare(m)
            fa = f"areas={a['areas']:5} reached={a['reached']:5} obj={a['obj']:>5} packs={a['packs']:>6}" if a else "-"
            fb = f"areas={b['areas']:5} reached={b['reached']:5} obj={b['obj']:>5} packs={b['packs']:>6}"
            print(f"{m:30} {'BETTER' if better else 'WORSE '} old[{src}] {fa} | new {fb}", flush=True)
        except Exception as e:
            print(f"{m:30} error {e!r}", flush=True)
