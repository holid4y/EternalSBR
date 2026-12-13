#!/usr/bin/env python3
"""Adds MvM maps that exist on the server but are missing from cfg/mapcycle_mvm.txt.

Looks at loose maps in tf/maps and at the maps inside tf2_misc_dir.vpk, so a new
official MvM map shows up in the votes after the update that brings it.
"""
import struct
import sys
from pathlib import Path

TF = Path(sys.argv[1] if len(sys.argv) > 1 else "/srv/tf2/server/tf")
CYCLE = TF / "cfg" / "mapcycle_mvm.txt"


def read_cstr(buf: bytes, pos: int) -> tuple[str, int]:
    end = buf.index(b"\0", pos)
    return buf[pos:end].decode("latin-1"), end + 1


def vpk_maps(path: Path) -> set[str]:
    data = path.read_bytes()
    sig, version, tree_size = struct.unpack_from("<III", data, 0)
    if sig != 0x55AA1234:
        return set()
    pos = 12 if version == 1 else 28
    found = set()
    while True:
        ext, pos = read_cstr(data, pos)
        if not ext:
            break
        while True:
            folder, pos = read_cstr(data, pos)
            if not folder:
                break
            while True:
                name, pos = read_cstr(data, pos)
                if not name:
                    break
                preload = struct.unpack_from("<H", data, pos + 4)[0]
                pos += 18 + preload
                if ext == "bsp" and folder == "maps" and name.startswith("mvm_"):
                    found.add(name)
    return found


def main() -> None:
    maps = {p.stem for p in (TF / "maps").glob("mvm_*.bsp")}
    vpk = TF / "tf2_misc_dir.vpk"
    if vpk.exists():
        maps |= vpk_maps(vpk)
    maps.discard("mvm_background_map")

    listed = []
    if CYCLE.exists():
        listed = [l.strip() for l in CYCLE.read_text().splitlines() if l.strip()]
    new = sorted(m for m in maps if m not in listed)
    if new:
        CYCLE.write_text("\n".join(listed + new) + "\n")
    print(f"mvm maps: {len(maps)} on the server, added to the cycle: {', '.join(new) or 'none'}")


if __name__ == "__main__":
    main()
