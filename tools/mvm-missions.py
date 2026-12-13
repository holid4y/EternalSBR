#!/usr/bin/env python3
"""Fetches community MvM missions from GitHub with everything they use.

    tools/mvm-missions.py server/mvm-missions.txt build/missions

Each line of the list is "<owner/repo> <path to a .pop>". For every mission it follows
#base templates, Lua and VScript files, class icons, models, materials, sounds and
particles, looking them up in the same repository. Anything it can't find there is
assumed to be stock TF2 and only listed at the end.

The output is a custom folder (scripts/population, materials, models, sound...) for
tf/custom/eternal_mvm. Players get the assets through FastDL; nothing to install.
It also writes scripts/eternal_downloads/<map>.txt, the files each map's missions need,
which the eternal plugin puts in the download table. Redo only the lists with:

    tools/mvm-missions.py --lists build/missions
"""
import json
import re
import subprocess
import sys
import urllib.parse
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

ASSET_EXT = ("mdl", "vmt", "vtf", "wav", "mp3", "ogg", "pcf")
MDL_SIBLINGS = (".vvd", ".dx90.vtx", ".dx80.vtx", ".sw.vtx", ".phy", ".ani")
SOUND_PREFIX = ")#^*@<>!?"

TOKEN = re.compile(r'[\w\-./\\]+\.(?:' + "|".join(ASSET_EXT) + r'|lua|nut|pop)\b', re.I)
BASE = re.compile(r'^\s*#base\s+"?([^"\r\n]+?)"?\s*$', re.I | re.M)
ICON = re.compile(r'\b(?:ClassIcon|Icon)\s+"?([\w\-]+)"?', re.I)
VMT_STRING = re.compile(r'"?\$\w+"?\s+"([^"]+)"')
INCLUDE = re.compile(r'(?:IncludeScript|DoIncludeScript|require|LuaScriptFile|RunScriptFile)\W+([\w\-./]+)', re.I)


class Repo:
    def __init__(self, name: str):
        self.name = name
        self.branch = gh(f"repos/{name}")["default_branch"]
        tree = gh(f"repos/{name}/git/trees/{self.branch}?recursive=1")["tree"]
        self.files = [e["path"] for e in tree if e["type"] == "blob"]
        self.by_lower = {p.lower(): p for p in self.files}
        self.by_base: dict[str, list[str]] = {}
        for p in self.files:
            self.by_base.setdefault(p.rsplit("/", 1)[-1].lower(), []).append(p)

    def find(self, ref: str, prefixes=("",)) -> str | None:
        ref = ref.replace("\\", "/").lstrip("/").lower()
        for pre in prefixes:
            hit = self.by_lower.get(pre + ref)
            if hit:
                return hit
        return None

    def find_base(self, name: str) -> str | None:
        hits = self.by_base.get(name.rsplit("/", 1)[-1].lower())
        return sorted(hits, key=len)[0] if hits else None

    def fetch(self, path: str) -> bytes:
        url = f"https://raw.githubusercontent.com/{self.name}/{self.branch}/{urllib.parse.quote(path)}"
        with urllib.request.urlopen(url, timeout=60) as r:
            return r.read()


class LocalRepo(Repo):
    """The built custom folder (plus extra folders), searched like a repository."""

    def __init__(self, *roots: Path):
        self.roots = [r for r in roots if r.is_dir()]
        self.where: dict[str, Path] = {}
        for root in self.roots:
            for f in root.rglob("*"):
                if f.is_file():
                    self.where.setdefault(f.relative_to(root).as_posix(), f)
        self.files = list(self.where)
        self.by_lower = {p.lower(): p for p in self.files}
        self.by_base = {}
        for p in self.files:
            self.by_base.setdefault(p.rsplit("/", 1)[-1].lower(), []).append(p)

    def fetch(self, path: str) -> bytes:
        return self.where[path].read_bytes()


def write_download_lists(out: Path, extra: Path, mapcycle: Path) -> None:
    """Per-map lists of the assets its missions use. The server only sends players files that
    are in the download table, and the eternal plugin fills it from scripts/eternal_downloads."""
    repo = LocalRepo(out, extra)
    maps = sorted((m.strip() for m in mapcycle.read_text().splitlines()
                   if m.strip().startswith("mvm_")), key=len, reverse=True)
    tmp = out.parent / ".mission-model.mdl"
    lists: dict[str, set[str]] = {}
    for pop in sorted((out / "scripts/population").glob("*.pop")):
        name = pop.stem.lower()
        owner = next((m for m in maps if name == m or name.startswith(m + "_")), None)
        if owner is None:
            continue   # a #base template, pulled in by the missions that use it
        seen, queue = set(), [f"scripts/population/{pop.name}"]
        while queue:
            path = queue.pop()
            if path in seen:
                continue
            seen.add(path)
            low = path.lower()
            data = repo.fetch(path)
            if low.endswith((".pop", ".lua", ".nut")):
                found, _ = refs_in_text(repo, data.decode("utf-8", "replace"))
            elif low.endswith(".vmt"):
                found = refs_in_vmt(repo, data.decode("utf-8", "replace"))
            elif low.endswith(".mdl"):
                found = refs_in_mdl(repo, path, data, tmp)
            else:
                found = []
            queue.extend(found)
        assets = {p for p in seen if not p.lower().endswith((".pop", ".lua", ".nut"))}
        lists.setdefault(owner, set()).update(assets)
    tmp.unlink(missing_ok=True)
    dest = out / "scripts/eternal_downloads"
    dest.mkdir(parents=True, exist_ok=True)
    for f in dest.glob("*.txt"):
        f.unlink()
    for m, files in sorted(lists.items()):
        (dest / f"{m}.txt").write_text("".join(f + "\n" for f in sorted(files)))
    print("  download lists:", ", ".join(f"{m} {len(f)}" for m, f in sorted(lists.items())))


def gh(endpoint: str):
    out = subprocess.run(["gh", "api", endpoint], capture_output=True, text=True, check=True)
    return json.loads(out.stdout)


def destination(path: str) -> str:
    """Where a repository file goes inside the custom folder."""
    low = path.lower()
    name = path.rsplit("/", 1)[-1]
    if low.endswith(".pop"):
        return f"scripts/population/{name}"
    if low.endswith(".nut"):
        i = low.find("vscripts/")
        return "scripts/vscripts/" + (path[i + 9:] if i >= 0 else name)
    if low.endswith(".lua"):
        return path if low.startswith("scripts/") else f"scripts/{name}"
    if low.startswith("sounds/"):
        return "sound/" + path[7:]
    return path


def refs_in_text(repo: Repo, text: str) -> tuple[list[str], list[str]]:
    found, missing = [], []

    def want(path):
        if path:
            found.append(path)
            return True
        return False

    for base in BASE.findall(text):
        if not want(repo.find_base(base.strip())):
            missing.append(base.strip())
    for inc in INCLUDE.findall(text):
        for ext in ("", ".nut", ".lua"):
            if want(repo.find_base(inc + ext)):
                break
    for icon in ICON.findall(text):
        for ext in (".vmt", ".vtf"):
            want(repo.find(f"materials/hud/leaderboard_class_{icon}{ext}"))
    for tok in TOKEN.findall(text):
        ref = tok.lstrip(SOUND_PREFIX)
        low = ref.lower()
        if low.endswith((".lua", ".nut", ".pop")):
            want(repo.find_base(ref))
            continue
        prefixes = ("", "sound/", "sounds/") if low.endswith((".wav", ".mp3", ".ogg")) else ("", "materials/", "models/", "particles/")
        if not want(repo.find(ref, prefixes)):
            missing.append(ref)
    return found, missing


def refs_in_vmt(repo: Repo, text: str) -> list[str]:
    found = []
    for val in VMT_STRING.findall(text):
        for ext in (".vtf", ".vmt", ""):
            hit = repo.find(val + ext, ("materials/", ""))
            if hit:
                found.append(hit)
                break
    return found


def refs_in_mdl(repo: Repo, path: str, data: bytes, tmp: Path) -> list[str]:
    found = []
    stem = path[:-4]
    for ext in MDL_SIBLINGS:
        hit = repo.find(stem + ext)
        if hit:
            found.append(hit)
    try:
        from valve_parsers import MDLFile
        tmp.write_bytes(data)
        mdl = MDLFile(str(tmp))
        mdl.parse()
        for d in mdl.material_dirs:
            for m in mdl.materials:
                hit = repo.find(f"materials/{d}/{m}.vmt".replace("\\", "/").replace("//", "/"))
                if hit:
                    found.append(hit)
    except Exception as e:  # a model we can't read still gets copied
        print(f"  ! could not read materials of {path}: {e}")
    return found


def main() -> None:
    if len(sys.argv) == 3 and sys.argv[1] == "--lists":
        root = Path(__file__).resolve().parent.parent
        write_download_lists(Path(sys.argv[2]), root / "server/mvm-icons",
                             root / "server/tf/cfg/mapcycle_mvm.txt")
        return
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    listing = [l.split(None, 1) for l in Path(sys.argv[1]).read_text().splitlines()
               if l.strip() and not l.lstrip().startswith("#")]
    out = Path(sys.argv[2])
    out.mkdir(parents=True, exist_ok=True)
    tmp = out.parent / ".mission-model.mdl"

    repos: dict[str, Repo] = {}
    done: set[tuple[str, str]] = set()
    missing: dict[str, set[str]] = {}
    queue = []
    for name, path in listing:
        if name not in repos:
            repos[name] = Repo(name)
        queue.append((name, path.strip(), path.strip()))

    while queue:
        name, path, origin = queue.pop()
        if (name, path) in done:
            continue
        done.add((name, path))
        repo = repos[name]
        dest = out / destination(path)
        data = repo.fetch(path)
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(data)

        low = path.lower()
        if low.endswith((".pop", ".lua", ".nut")):
            found, miss = refs_in_text(repo, data.decode("utf-8", "replace"))
            for m in miss:
                missing.setdefault(m, set()).add(origin.rsplit("/", 1)[-1])
        elif low.endswith(".vmt"):
            found = refs_in_vmt(repo, data.decode("utf-8", "replace"))
        elif low.endswith(".mdl"):
            found = refs_in_mdl(repo, path, data, tmp)
        else:
            found = []
        queue.extend((name, f, origin) for f in found)

    tmp.unlink(missing_ok=True)
    size = sum(f.stat().st_size for f in out.rglob("*") if f.is_file())
    pops = sorted(p.name for p in (out / "scripts/population").glob("*.pop"))
    print(f"missions: {len(listing)} listed, {len(done)} files, {size / 1e6:.1f} MB -> {out}")
    print("  population files:", len(pops))
    root = Path(__file__).resolve().parent.parent
    write_download_lists(out, root / "server/mvm-icons", root / "server/tf/cfg/mapcycle_mvm.txt")
    if missing:
        print("  not in the repositories (stock TF2, or the mission may miss them):")
        for ref, where in sorted(missing.items()):
            print(f"    {ref}  ({', '.join(sorted(where))[:80]})")


if __name__ == "__main__":
    main()
