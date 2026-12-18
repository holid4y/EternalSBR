#!/usr/bin/env python3
"""Turn a TF2 player model mod into a Model Manager entry.

Takes a VPK, a zip or a folder with a class replacement (models/player/pyro.mdl and so on),
keeps only the player model and the materials it really uses, moves everything under
models/eternal/<name>/ and materials/eternal/<name>/ so it never replaces anyone's stock
class, and writes the config the plugin reads.

    tools/import-model.py ~/Downloads/some_mod.vpk --name femmepyro_sharkie --title "FemmePyro (Sharkie)"
    tools/import-model.py some_mod.vpk --name foo --deploy

Output goes to build/models/<name>/:
    tf/models/eternal/<name>/<class>.mdl (+ .vvd .vtx .phy .dep)
    tf/materials/eternal/<name>/...
    models.d/<name>.cfg

--deploy copies it to the server (see tools/deploy.env.example) and refreshes FastDL.
"""
import argparse
import os
import re
import shutil
import subprocess
import sys
import zipfile
from pathlib import Path

from valve_parsers import MDLFile, VPKFile

REPO = Path(__file__).resolve().parent.parent
CLASSES = {
    "scout": "SCOUT", "soldier": "SOLDIER", "pyro": "PYRO", "demo": "DEMOMAN", "heavy": "HEAVY",
    "engineer": "ENGINEER", "medic": "MEDIC", "sniper": "SNIPER", "spy": "SPY",
}
# Cosmetic refits in class mods: swapped per player by the plugin while they wear the model.
REFIT_DIRS = ("models/player/items/", "models/workshop/player/items/", "models/workshop_partner/player/items/")
MODEL_SUFFIXES = (".mdl", ".vvd", ".phy", ".dx80.vtx", ".dx90.vtx", ".sw.vtx", ".vtx")
# Any "key" "value" pair in a VMT, quoted or not. Values with a path get checked.
VMT_PAIR = re.compile(r'^(\s*"?[$%]?[\w]+"?\s+"?)([^"\s{}]+)("?)', re.M)


class Source:
    """Files of the mod, by lowercase path with forward slashes."""

    def __init__(self, path: Path):
        self.path = path
        self.files: dict[str, object] = {}
        if path.is_dir():
            for f in path.rglob("*"):
                if f.is_file():
                    self.files[f.relative_to(path).as_posix().lower()] = f
            self.kind = "dir"
        elif path.suffix.lower() == ".zip":
            self.zip = zipfile.ZipFile(path)
            for name in self.zip.namelist():
                if not name.endswith("/"):
                    self.files[self._strip_zip_root(name).lower()] = name
            self.kind = "zip"
        elif path.suffix.lower() == ".vpk":
            self.vpk = VPKFile(str(path))
            for name in self.vpk.list_files():
                self.files[name.replace("\\", "/").lower()] = name
            self.kind = "vpk"
        else:
            sys.exit(f"Don't know how to read {path} (use a .vpk, a .zip or a folder)")

    @staticmethod
    def _strip_zip_root(name: str) -> str:
        # Zips often have a top-level wrapper folder, so anchor at models/ or materials/.
        parts = name.split("/")
        for i, part in enumerate(parts):
            if part.lower() in ("models", "materials", "sound"):
                return "/".join(parts[i:])
        return name

    def has(self, rel: str) -> bool:
        return rel.lower() in self.files

    def copy(self, rel: str, dest: Path) -> None:
        dest.parent.mkdir(parents=True, exist_ok=True)
        item = self.files[rel.lower()]
        if self.kind == "dir":
            shutil.copyfile(item, dest)
        elif self.kind == "zip":
            with self.zip.open(item) as src, open(dest, "wb") as out:
                shutil.copyfileobj(src, out)
        elif not self.vpk.extract_file(item, dest):
            sys.exit(f"Could not extract {rel} from the VPK")


def norm_dir(d: str) -> str:
    d = d.replace("\\", "/").strip("/").lower()
    return d + "/" if d else ""


class Importer:
    def __init__(self, src: Source, name: str, out: Path):
        self.src = src
        self.name = name
        self.out = out
        self.tf = out / "tf"
        self.prefix = f"eternal/{name}/"
        self.copied: dict[str, str] = {}   # old material path (no ext) -> new path (no ext)
        self.written: list[str] = []      # files written, relative to tf/

    def material_target(self, old: str) -> str:
        return self.prefix + old

    def find_material_file(self, ref: str, exts=(".vtf", ".vmt")) -> str | None:
        ref = ref.replace("\\", "/").strip("/").lower()
        base = re.sub(r"\.(vtf|vmt)$", "", ref)
        for ext in exts:
            if self.src.has(f"materials/{base}{ext}"):
                return base
        return None

    def bring_material(self, base: str) -> str:
        """Copy materials/<base>.vmt/.vtf from the mod under the prefix. Returns the new base."""
        if base in self.copied:
            return self.copied[base]
        new = self.material_target(base)
        self.copied[base] = new
        for ext in (".vtf", ".vmt"):
            rel = f"materials/{base}{ext}"
            if not self.src.has(rel):
                continue
            dest = self.tf / f"materials/{new}{ext}"
            self.src.copy(rel, dest)
            self.written.append(f"materials/{new}{ext}")
            if ext == ".vmt":
                self.rewrite_vmt(dest)
        return new

    def rewrite_vmt(self, path: Path) -> None:
        text = path.read_text(encoding="utf-8", errors="replace")

        def fix(m: re.Match) -> str:
            value = m.group(2)
            if "/" not in value and "\\" not in value:
                return m.group(0)
            base = self.find_material_file(value)
            if base is None:
                return m.group(0)   # stock file, the client already has it
            return m.group(1) + self.bring_material(base) + m.group(3)

        new_text = VMT_PAIR.sub(fix, text)
        if new_text != text:
            path.write_text(new_text, encoding="utf-8")

    def import_class(self, cls: str) -> Path:
        return self.import_model(f"models/player/{cls}", f"models/eternal/{self.name}/{cls}")

    def import_refits(self) -> dict[str, str]:
        """Cosmetic refits for the new body, kept under the model's folder. Stock path -> refit."""
        refits = {}
        for rel in sorted(self.src.files):
            if rel.endswith(".mdl") and any(rel.startswith(p) for p in REFIT_DIRS):
                base = rel[:-4]
                new = self.import_model(base, f"models/eternal/{self.name}/items/{base[len('models/'):]}")
                refits[rel] = new.relative_to(self.tf).as_posix()
        return refits

    def import_model(self, src_base: str, dst_base: str) -> Path:
        mdl_out = self.tf / f"{dst_base}.mdl"
        for suffix in MODEL_SUFFIXES:
            rel = f"{src_base}{suffix}"
            if self.src.has(rel):
                self.src.copy(rel, self.tf / f"{dst_base}{suffix}")
                self.written.append(f"{dst_base}{suffix}")

        mdl = MDLFile(mdl_out)
        old_dirs = [norm_dir(d) for d in mdl.material_dirs]

        # Materials the model asks for: each name is looked up in each $cdmaterials dir.
        moved_dirs: list[str] = []
        new_names = []
        for name in mdl.materials:
            n = name.replace("\\", "/").strip("/").lower()
            if "/" in n:
                # Some models bake the whole path into the name.
                base = self.find_material_file(n, (".vmt",))
                new_names.append(self.bring_material(base) if base else name)
                continue
            new_names.append(name)
            for d in old_dirs:
                base = self.find_material_file(d + n, (".vmt",))
                if base:
                    self.bring_material(base)
                    if d not in moved_dirs:
                        moved_dirs.append(d)
                    break

        # Moved dirs go first under the prefix, the originals stay after them so anything
        # the mod didn't ship (eyes, invuln, zombie skins) still comes from the stock files.
        new_dirs, fallback = [], []
        for d in old_dirs:
            if d in moved_dirs:
                new_dirs.append(self.prefix + d)
                fallback.append(d)
                if d.startswith("console/"):
                    fallback.append(d[len("console/"):])   # casual-preloader style paths
            else:
                new_dirs.append(d)
        dirs = []
        for d in new_dirs + fallback:
            if d not in dirs:
                dirs.append(d)
        mdl.rewrite_material_dirs([d.replace("/", "\\") for d in dirs])
        if new_names != mdl.materials:
            mdl.rewrite_materials(new_names)
        return mdl_out


def write_config(out: Path, name: str, entries: list[tuple[str, str, str]], flags: str,
                 teams: str, admin_only: bool, steamids: list[str], refits: dict[str, str]) -> Path:
    lines = ['"tf2_modelmanager"', "{"]
    for title, model, cls in entries:
        item_flags = " ".join(f for f in (flags, "ADMIN_ONLY" if admin_only else "") if f)
        lines += [
            f'    "{title}"',
            "    {",
            f'        "model"      "{model}"',
            f'        "classes"    "{cls}"',
            f'        "teams"      "{teams}"',
            f'        "flags"      "{item_flags}"',
        ]
        if steamids:
            lines.append(f'        "steamid"    "{" ".join(steamids)}"')
        if refits:
            lines += ['        "cosmetics"', "        {"]
            lines += [f'            "{stock}" "{new}"' for stock, new in refits.items()]
            lines.append("        }")
        lines.append("    }")
    lines.append("}")
    cfg = out / "models.d" / f"{name}.cfg"
    cfg.parent.mkdir(parents=True, exist_ok=True)
    cfg.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return cfg


def load_deploy_env() -> dict[str, str]:
    env = {}
    path = REPO / "tools" / "deploy.env"
    if not path.exists():
        sys.exit("No tools/deploy.env. Copy tools/deploy.env.example and fill it in.")
    for line in path.read_text().splitlines():
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            k, v = line.split("=", 1)
            env[k.strip()] = v.strip().strip('"')
    return env


def shrink_textures(tf: Path, limit: int) -> None:
    """Every player downloads these on first join: big or uncompressed textures become DXT
    at most `limit` pixels wide (DXT5 where there is alpha). Some mods ship 4096px RGB."""
    from PIL import Image
    from srctools.vtf import VTF, ImageFormats
    for path in sorted(tf.rglob("*.vtf")):
        with path.open("rb") as f:
            vtf = VTF.read(f)
            vtf.load()
            img = vtf.get().to_PIL().convert("RGBA")
        if max(img.size) <= limit and vtf.format.name.startswith("DXT"):
            continue
        if max(img.size) > limit:
            scale = limit / max(img.size)
            img = img.resize((max(4, int(img.width * scale)), max(4, int(img.height * scale))), Image.LANCZOS)
        fmt = ImageFormats.DXT5 if img.getchannel("A").getextrema()[0] < 250 else ImageFormats.DXT1
        small = VTF(img.width, img.height, version=(7, 2), fmt=fmt, flags=vtf.flags)
        small.get().copy_from(img.tobytes(), ImageFormats.RGBA8888)
        small.compute_mipmaps()
        before = path.stat().st_size
        with path.open("wb") as f:
            small.save(f)
        print(f"  {path.name}: {before / 1e6:.1f} -> {path.stat().st_size / 1e6:.1f} MB ({img.width}px {fmt.name})")


def deploy(out: Path, name: str) -> None:
    env = load_deploy_env()
    host, game = env["SERVER"], env["GAME_DIR"]
    user = env.get("GAME_USER", "tf2server")
    rsync_path = f"sudo -n -u {user} rsync"
    custom = f"{game}/tf/custom/eternal_models/"
    cfgdir = f"{game}/tf/addons/sourcemod/configs/tf2modelmanager/models.d/"
    run = lambda *cmd: subprocess.run(cmd, check=True)
    run("rsync", "-rt", "--chmod=D755,F644", f"--rsync-path={rsync_path}", f"{out}/tf/", f"{host}:{custom}")
    run("rsync", "-t", "--chmod=F644", f"--rsync-path={rsync_path}", str(out / "models.d" / f"{name}.cfg"), f"{host}:{cfgdir}")
    run("ssh", host, f"sudo -n -u {user} {env['SERVER_ROOT']}/scripts/build-fastdl.sh")
    run("ssh", host, f"sudo -n -u {user} {env['SERVER_ROOT']}/scripts/fastdl-r2.sh")
    print("Deployed. It shows up in !mm after tf_models_reload or the next map.")
    print("(The very first import creates tf/custom/eternal_models, which srcds only sees after a restart.)")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("source", type=Path, help="the mod: .vpk, .zip or folder")
    ap.add_argument("--name", help="short id, letters/numbers/_ (default: from the file name)")
    ap.add_argument("--title", help="name shown in the !mm menu")
    ap.add_argument("--class", dest="classes", action="append", choices=sorted(CLASSES),
                    help="only import this class (default: every class model found)")
    ap.add_argument("--team", choices=["ALL", "RED", "BLU"], default="ALL")
    ap.add_argument("--hide-cosmetics", action="store_true", help="hide the player's cosmetics while wearing it")
    ap.add_argument("--no-refits", action="store_true",
                    help="leave out the mod's cosmetic refits (they make the download bigger)")
    ap.add_argument("--admin-only", action="store_true")
    ap.add_argument("--steamid", action="append", default=[], help="only these players can pick it (repeat)")
    ap.add_argument("--out", type=Path, default=REPO / "build" / "models")
    ap.add_argument("--max-texture", type=int, default=2048,
                    help="shrink textures wider than this and compress them to DXT (0 = keep as they are)")
    ap.add_argument("--deploy", action="store_true", help="copy to the server and refresh FastDL")
    args = ap.parse_args()

    name = args.name or re.sub(r"[^a-z0-9_]+", "_", args.source.stem.lower()).strip("_")
    if not re.fullmatch(r"[a-z0-9_]{2,48}", name):
        sys.exit("--name must be 2-48 chars of a-z, 0-9 and _")

    src = Source(args.source.expanduser())
    found = [c for c in CLASSES if src.has(f"models/player/{c}.mdl")]
    wanted = [c for c in found if not args.classes or c in args.classes]
    if not wanted:
        sys.exit(f"No player model in {args.source} (looked for models/player/<class>.mdl)")

    out = args.out / name
    if out.exists():
        shutil.rmtree(out)
    imp = Importer(src, name, out)

    entries = []
    for cls in wanted:
        mdl = imp.import_class(cls)
        title = args.title or name.replace("_", " ").title()
        if len(wanted) > 1:
            title = f"{title} ({cls})"
        entries.append((title, mdl.relative_to(imp.tf).as_posix(), CLASSES[cls]))

    refits = {} if args.no_refits or args.hide_cosmetics else imp.import_refits()

    # The plugin reads <model>.mdl.dep and adds every line to the download list.
    main_files = {f"{m}{x}" for _, model, _ in entries for m in [model[:-4]] for x in MODEL_SUFFIXES}
    deps = sorted(f for f in imp.written if f not in main_files)
    for _, model, _ in entries:
        (imp.tf / f"{model}.dep").write_text("\n".join(deps) + "\n", encoding="utf-8")

    cfg = write_config(out, name, entries, "HIDE_HATS" if args.hide_cosmetics else "",
                       args.team, args.admin_only, args.steamid, refits)

    if args.max_texture:
        shrink_textures(imp.tf, args.max_texture)

    size = sum(p.stat().st_size for p in imp.tf.rglob("*") if p.is_file())
    others = sum(1 for f in src.files if f.startswith("models/") and f.endswith(".mdl")) - len(wanted)
    materials = [f for f in deps if f.startswith("materials/")]
    print(f"{name}: {', '.join(wanted)} | {len(refits)} cosmetic refits | "
          f"{len(materials)} material files | {size / 1e6:.1f} MB")
    others -= len(refits)
    if others > 0:
        print(f"  left out {others} other models (gibs, robots, props...): "
              "the server can't swap those per player")
    print(f"  {out}\n  {cfg}")

    if args.deploy:
        deploy(out, name)


if __name__ == "__main__":
    main()
