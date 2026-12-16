#!/usr/bin/env python3
"""Item list for eternal_loadout, made from the server's own items_game.txt.

    items-export.py <tf dir> <output .cfg>

Keeps weapons (primary, secondary, melee, spy watches) and cosmetics that some class can use,
with the Brazilian name when the game has one, plus the effects VIPs can put on them (unusual
effects, killstreak sheens and effects, paints). Runs from install.sh and after TF2 updates.
"""
import re
import sys
from pathlib import Path

CLASSES = ("scout", "sniper", "soldier", "demoman", "medic", "heavy", "pyro", "spy", "engineer")
WEAPON_SLOTS = {"primary", "secondary", "melee", "pda2"}
COSMETIC_SLOTS = {"head", "misc"}
# Weapons that have an Australium version (the upgradeable stock ones and a few uniques).
AUSTRALIUM = {36, 38, 45, 61, 132, 141, 194, 197, 200, 201, 202, 203, 205, 206, 207, 208, 211, 228, 424}
TOKEN = re.compile(r'"((?:[^"\\]|\\.)*)"|([{}])|//[^\n]*|\[[^\]\n]*\]|(\S+)')


def parse_kv(text):
    root, stack, key = {}, [], None
    cur = root
    for m in TOKEN.finditer(text):
        word = m.group(1) if m.group(1) is not None else m.group(3)
        brace = m.group(2)
        if brace == "{":
            child = cur.get(key) if isinstance(cur.get(key), dict) else {}
            cur[key] = child
            stack.append(cur)
            cur, key = child, None
        elif brace == "}":
            cur = stack.pop() if stack else root
            key = None
        elif word is not None:
            if key is None:
                key = word.lower()
            else:
                cur[key] = word.replace('\\"', '"')
                key = None
    return root


def load_tokens(path):
    tokens = {}
    if not path.exists():
        return tokens
    text = path.read_bytes().decode("utf-16", errors="replace")
    for m in re.finditer(r'^\s*"([^"]+)"\s+"((?:[^"\\]|\\.)*)"', text, re.M):
        tokens.setdefault(m.group(1).lower(), m.group(2).replace('\\"', "'"))
    return tokens


def resolve(item, prefabs, depth=0):
    if depth > 8 or "prefab" not in item:
        return dict(item)
    merged = {}
    for name in item["prefab"].split():
        base = prefabs.get(name.lower())
        if base:
            for k, v in resolve(base, prefabs, depth + 1).items():
                if isinstance(v, dict) and isinstance(merged.get(k), dict):
                    merged[k] = {**merged[k], **v}
                else:
                    merged[k] = v
    for k, v in item.items():
        if isinstance(v, dict) and isinstance(merged.get(k), dict):
            merged[k] = {**merged[k], **v}
        else:
            merged[k] = v
    return merged


def clean(s):
    return s.replace('"', "'").strip()


def main():
    tf, out = Path(sys.argv[1]), Path(sys.argv[2])
    game = parse_kv((tf / "scripts/items/items_game.txt").read_text(encoding="utf-8", errors="replace"))
    game = game.get("items_game", game)
    prefabs = game.get("prefabs", {})
    pt = load_tokens(tf / "resource/tf_brazilian.txt")
    en = load_tokens(tf / "resource/tf_english.txt")

    rows, seen = [], set()
    for def_s, raw in game.get("items", {}).items():
        if not def_s.isdigit() or not isinstance(raw, dict):
            continue
        item = resolve(raw, prefabs)
        slot = item.get("item_slot", "").lower()
        ent = item.get("item_class", "").lower()
        used = item.get("used_by_classes", {})
        if not isinstance(used, dict) or not used:
            continue
        if slot in WEAPON_SLOTS:
            if not (ent.startswith("tf_weapon") or ent.startswith("tf_wearable") or ent == "saxxy"):
                continue
        elif slot in COSMETIC_SLOTS:
            if ent != "tf_wearable":
                continue
        else:
            continue
        name = item.get("name", "")
        if item.get("hidden") == "1" or item.get("baseitem") == "1":
            continue
        if re.match(r"(?i)(tf_|test|deprecated)", name):
            continue

        classes, overrides = [], []
        for cls, val in used.items():
            if cls in CLASSES:
                classes.append(cls)
                if val.lower() in WEAPON_SLOTS and val.lower() != slot:
                    overrides.append(f"{cls}={val.lower()}")
        if not classes:
            continue

        token = item.get("item_name", "").lstrip("#").lower()
        name_en = clean(en.get(token, name))
        name_pt = clean(pt.get(token, name_en))
        # The strange-able stock weapons only make it in with a real name.
        if re.match(r"(?i)(upgradeable |tf_)", name_pt):
            continue
        if not name_pt or (name_pt, slot) in seen:
            continue
        seen.add((name_pt, slot))

        regions = []
        for key in ("equip_regions", "equip_region"):
            val = item.get(key)
            if isinstance(val, dict):
                regions += list(val)
            elif val:
                regions.append(val.lower())

        attrs = item.get("attributes", {})
        sattrs = item.get("static_attrs", {})
        med_ok = slot in ("melee", "pda2")
        if isinstance(attrs, dict) and "allowed in medieval mode" in attrs:
            med_ok = med_ok or str(attrs["allowed in medieval mode"].get("value", "0")) != "0"
        if isinstance(sattrs, dict) and "allowed in medieval mode" in sattrs:
            med_ok = med_ok or str(sattrs["allowed in medieval mode"]) != "0"

        rows.append((name_pt.lower(), int(def_s), name_pt, name_en, "cosmetic" if slot in COSMETIC_SLOTS else slot,
                     " ".join(sorted(classes)), " ".join(overrides), ent, " ".join(sorted(set(regions))),
                     "1" if int(def_s) in AUSTRALIUM else "0", "1" if med_ok else "0"))

    rows.sort()
    lines = ['// Generated by scripts/items-export.py from items_game.txt. Do not edit.', '"eternal"', "{", '"items"', "{"]
    for _, d, n, e, s, c, o, ent, r, au, med in rows:
        lines += [f'\t"{d}"', "\t{", f'\t\t"n"\t"{n}"', f'\t\t"en"\t"{e}"', f'\t\t"s"\t"{s}"', f'\t\t"c"\t"{c}"',
                  f'\t\t"o"\t"{o}"', f'\t\t"e"\t"{ent}"', f'\t\t"r"\t"{r}"', f'\t\t"au"\t"{au}"', f'\t\t"m"\t"{med}"', "\t}"]
    lines.append("}")

    # VIP effects: "<group>" { "<value>" "<name>" }, values as the game's attributes want them.
    def name_of(token, fallback):
        return clean(pt.get(token.lower(), en.get(token.lower(), fallback)))

    particles = game.get("attribute_controlled_attached_particles", {})
    groups = {}
    for group, key in (("unusual_cosmetic", "cosmetic_unusual_effects"), ("unusual_weapon", "weapon_unusual_effects")):
        found = {}
        for pid, info in particles.get(key, {}).items():
            token = f"attrib_particle{pid}"
            if pid.isdigit() and (token in pt or token in en):
                n = name_of(token, "")
                if n and n not in found.values():
                    found[pid] = n
        groups[group] = sorted(found.items(), key=lambda kv: kv[1].lower())
    groups["sheen"] = [(str(i), name_of(f"Attrib_KillStreakIdleEffect{i}", str(i))) for i in range(1, 8)]
    groups["killstreaker"] = [(str(i), name_of(f"Attrib_KillStreakEffect{i}", str(i))) for i in range(2002, 2009)]
    paints = []
    for d, raw in game.get("items", {}).items():
        if not isinstance(raw, dict) or "paint_can" not in raw.get("prefab", ""):
            continue
        attrs = raw.get("attributes", {})
        rgb = attrs.get("set item tint rgb", {}).get("value") if isinstance(attrs, dict) else None
        if not rgb or rgb.strip() in ("", "0"):
            continue
        rgb2 = attrs.get("set item tint rgb 2", {}).get("value", rgb).strip()
        token = raw.get("item_name", "").lstrip("#")
        paints.append((f"{rgb.strip()} {rgb2}", name_of(token, raw.get("name", d))))
    groups["paint"] = sorted(set(paints), key=lambda kv: kv[1].lower())

    lines += ['"effects"', "{"]
    for group, entries in groups.items():
        lines += [f'\t"{group}"', "\t{"] + [f'\t\t"{v}"\t"{n}"' for v, n in entries] + ["\t}"]
    lines += ["}", "}"]
    out.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"items-export: {len(rows)} items, " + ", ".join(f"{len(v)} {k}" for k, v in groups.items()) + f" -> {out}")


if __name__ == "__main__":
    main()
