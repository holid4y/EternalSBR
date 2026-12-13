"""Read and write Source engine .nav files (version 16, TF2 sub-version 2) and read BSP entities.

Format follows CNavMesh::Save/Load and CNavArea::Save/Load from the 2013 SDK plus CTFNavArea's
custom data (one uint32 of TF attribute bits per area)."""
import io, lzma, re, struct, zipfile

MAGIC = 0xFEEDFACE
DIRS = 4

TF_ATTR = {
    0x1: "BLOCKED", 0x2: "RED_SPAWN_ROOM", 0x4: "BLUE_SPAWN_ROOM", 0x8: "SPAWN_ROOM_EXIT",
    0x10: "AMMO", 0x20: "HEALTH", 0x40: "CONTROL_POINT", 0x80: "BLUE_SENTRY_DANGER",
    0x100: "RED_SENTRY_DANGER", 0x800: "BLUE_SETUP_GATE", 0x1000: "RED_SETUP_GATE",
    0x2000: "BLOCKED_AFTER_POINT_CAPTURE", 0x4000: "BLOCKED_UNTIL_POINT_CAPTURE",
    0x8000: "BLUE_ONE_WAY_DOOR", 0x10000: "RED_ONE_WAY_DOOR", 0x20000: "WITH_SECOND_POINT",
    0x40000: "WITH_THIRD_POINT", 0x80000: "WITH_FOURTH_POINT", 0x100000: "WITH_FIFTH_POINT",
    0x200000: "SNIPER_SPOT", 0x400000: "SENTRY_SPOT", 0x800000: "ESCAPE_ROUTE",
    0x1000000: "ESCAPE_ROUTE_VISIBLE", 0x2000000: "NO_SPAWNING", 0x4000000: "RESCUE_CLOSET",
    0x8000000: "BOMB_CAN_DROP_HERE", 0x10000000: "DOOR_NEVER_BLOCKS", 0x20000000: "DOOR_ALWAYS_BLOCKS",
    0x40000000: "UNBLOCKABLE",
}
NAV_ATTR = {0x1: "CROUCH", 0x2: "JUMP", 0x4: "PRECISE", 0x8: "NO_JUMP", 0x10: "STOP", 0x20: "RUN",
            0x40: "WALK", 0x80: "AVOID", 0x100: "TRANSIENT", 0x200: "DONT_HIDE", 0x400: "STAND",
            0x800: "NO_HOSTAGES", 0x1000: "STAIRS", 0x2000: "NO_MERGE", 0x4000: "OBSTACLE_TOP",
            0x8000: "CLIFF"}


class R:
    def __init__(self, b): self.b, self.p = b, 0
    def u8(self): v = self.b[self.p]; self.p += 1; return v
    def u16(self): v = struct.unpack_from("<H", self.b, self.p)[0]; self.p += 2; return v
    def u32(self): v = struct.unpack_from("<I", self.b, self.p)[0]; self.p += 4; return v
    def f32(self): v = struct.unpack_from("<f", self.b, self.p)[0]; self.p += 4; return v
    def vec(self): v = struct.unpack_from("<3f", self.b, self.p); self.p += 12; return v
    def raw(self, n): v = self.b[self.p:self.p + n]; self.p += n; return v


class Area:
    __slots__ = ("id", "attr", "nw", "se", "neZ", "swZ", "conn", "hiding", "encounters", "place",
                 "ladders", "occupy", "light", "visible", "inherit", "tf")

    def center(self):
        return ((self.nw[0] + self.se[0]) / 2, (self.nw[1] + self.se[1]) / 2,
                (self.nw[2] + self.se[2] + self.neZ + self.swZ) / 4)

    def z_at(self, x, y):
        # bilinear over the four corners: nw, ne(neZ), se, sw(swZ)
        sx = self.se[0] - self.nw[0] or 1.0
        sy = self.se[1] - self.nw[1] or 1.0
        u = min(max((x - self.nw[0]) / sx, 0.0), 1.0)
        v = min(max((y - self.nw[1]) / sy, 0.0), 1.0)
        north = self.nw[2] + u * (self.neZ - self.nw[2])
        south = self.swZ + u * (self.se[2] - self.swZ)
        return north + v * (south - north)

    def size(self):
        return self.se[0] - self.nw[0], self.se[1] - self.nw[1]


class Nav:
    def __init__(self):
        self.version = self.subversion = self.bspsize = 0
        self.analyzed = False
        self.places, self.unnamed = [], 0
        self.areas, self.ladders_raw, self.tail = [], b"", b""

    @classmethod
    def parse(cls, data):
        r, n = R(data), cls()
        if r.u32() != MAGIC: raise ValueError("not a nav file")
        n.version = r.u32()
        if n.version != 16: raise ValueError("nav version %d unsupported" % n.version)
        n.subversion = r.u32()
        n.bspsize = r.u32()
        n.analyzed = bool(r.u8())
        for _ in range(r.u16()):
            ln = r.u16(); n.places.append(r.raw(ln))
        n.unnamed = r.u8()
        for _ in range(r.u32()):
            a = Area()
            a.id = r.u32(); a.attr = r.u32(); a.nw = r.vec(); a.se = r.vec()
            a.neZ = r.f32(); a.swZ = r.f32()
            a.conn = [[r.u32() for _ in range(r.u32())] for _ in range(DIRS)]
            a.hiding = []
            for _ in range(r.u8()):
                a.hiding.append((r.u32(), r.vec(), r.u8()))
            a.encounters = []
            for _ in range(r.u32()):
                e = [r.u32(), r.u8(), r.u32(), r.u8()]
                spots = [(r.u32(), r.u8()) for _ in range(r.u8())]
                a.encounters.append((e, spots))
            a.place = r.u16()
            a.ladders = [[r.u32() for _ in range(r.u32())] for _ in range(2)]
            a.occupy = (r.f32(), r.f32())
            a.light = tuple(r.f32() for _ in range(4))
            a.visible = [(r.u32(), r.u8()) for _ in range(r.u32())]
            a.inherit = r.u32()
            a.tf = r.u32() if n.subversion >= 1 else 0
            n.areas.append(a)
        # ladders and anything after them are kept verbatim
        n.tail = data[r.p:]
        n.ladder_count = struct.unpack_from("<I", data, r.p)[0] if len(data) >= r.p + 4 else 0
        return n

    def save(self):
        o = io.BytesIO()
        w = lambda fmt, *v: o.write(struct.pack("<" + fmt, *v))
        w("IIIIB", MAGIC, self.version, self.subversion, self.bspsize, 1 if self.analyzed else 0)
        w("H", len(self.places))
        for p in self.places: w("H", len(p)); o.write(p)
        w("B", self.unnamed)
        w("I", len(self.areas))
        for a in self.areas:
            w("II3f3fff", a.id, a.attr, *a.nw, *a.se, a.neZ, a.swZ)
            for d in a.conn:
                w("I", len(d))
                for i in d: w("I", i)
            w("B", len(a.hiding))
            for hid, pos, fl in a.hiding: w("I3fB", hid, *pos, fl)
            w("I", len(a.encounters))
            for e, spots in a.encounters:
                w("IBIB", *e); w("B", len(spots))
                for s in spots: w("IB", *s)
            w("H", a.place)
            for d in a.ladders:
                w("I", len(d))
                for i in d: w("I", i)
            w("2f", *a.occupy); w("4f", *a.light)
            w("I", len(a.visible))
            for vid, va in a.visible: w("IB", vid, va)
            w("I", a.inherit)
            if self.subversion >= 1: w("I", a.tf)
        o.write(self.tail)
        return o.getvalue()


# ---------------------------------------------------------------- BSP

def bsp_lumps(data):
    ident, ver = struct.unpack_from("<4sI", data, 0)
    if ident != b"VBSP": raise ValueError("not a VBSP")
    return [struct.unpack_from("<iiii", data, 8 + 16 * i) for i in range(64)]  # ofs, len, ver, fourcc


def lump_bytes(data, index):
    ofs, ln, _, _ = bsp_lumps(data)[index]
    raw = data[ofs:ofs + ln]
    if raw[:4] == b"LZMA":
        # Valve header: id, actual size, compressed size, 5 property bytes; rebuild an .lzma stream
        actual, _ = struct.unpack_from("<II", raw, 4)
        return lzma.decompress(raw[12:17] + struct.pack("<Q", actual) + raw[17:], format=lzma.FORMAT_ALONE)
    return raw


def bsp_entities(data):
    text = lump_bytes(data, 0).decode("latin1", "replace")
    ents = []
    for block in re.findall(r"\{([^{}]*)\}", text):
        ents.append({k: v for k, v in re.findall(r'"([^"]*)"\s+"([^"]*)"', block)})
    return ents


def bsp_models(data):
    """Brush model bounds: list of (mins, maxs) indexed like the "*N" model names."""
    raw = lump_bytes(data, 14)
    out = []
    for i in range(len(raw) // 48):
        v = struct.unpack_from("<9f", raw, i * 48)
        out.append((v[0:3], v[3:6]))
    return out


def entity_bounds(ent, models):
    """World-space box of a brush entity (model "*N" plus origin), or None."""
    m = ent.get("model", "")
    if not m.startswith("*"): return None
    try:
        mins, maxs = models[int(m[1:])]
    except (ValueError, IndexError):
        return None
    o = [float(x) for x in ent.get("origin", "0 0 0").split()[:3]]
    return tuple(mins[i] + o[i] for i in range(3)), tuple(maxs[i] + o[i] for i in range(3))


def bsp_packed(data, suffix):
    """Return (name, bytes) of the first packed file whose name ends with suffix, or None."""
    ofs, ln, _, _ = bsp_lumps(data)[40]
    if ln <= 0: return None
    z = zipfile.ZipFile(io.BytesIO(data[ofs:ofs + ln]))
    for n in z.namelist():
        if n.lower().endswith(suffix.lower()):
            return n, z.read(n)
    return None
