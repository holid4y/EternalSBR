#!/usr/bin/env python3
"""Imports recoloured Australium weapon mods as colour options of !items.

Each mod replaces stock weapon models (c_wrench.mdl and so on) whose gold skin is recoloured.
They are copied under models/eternal/aussie_<colour>/ with their own materials, so only players
who pick the colour see it, and eternal_aussie.cfg tells eternal_loadout which model goes where.

    tools/import-aussie.py pastelpink="Rosa pastel":PastelPink_Aussie_v1.0.vpk lime=Lime:Lime_Aussie_v1.0.vpk
    tools/import-aussie.py ... --deploy
"""

import argparse
import importlib.util
import subprocess
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("import_model", REPO / "tools" / "import-model.py")
im = importlib.util.module_from_spec(spec)
spec.loader.exec_module(im)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("colours", nargs="+", help='id="Title":path/to/mod.vpk')
    ap.add_argument("--out", type=Path, default=REPO / "build" / "aussie")
    ap.add_argument("--deploy", action="store_true")
    args = ap.parse_args()

    lines = ['"eternal_aussie"', "{"]
    for spec_ in args.colours:
        cid, rest = spec_.split("=", 1)
        title, path = rest.split(":", 1)
        imp = im.Importer(im.Source(Path(path).expanduser()), f"aussie_{cid}", args.out)
        lines += [f'    "{cid}"', "    {", f'        "title"   "{title}"', '        "models"', "        {"]
        for rel in sorted(f for f in imp.src.files if f.endswith(".mdl")):
            dst = f"models/eternal/aussie_{cid}/{Path(rel).stem}"
            imp.import_model(rel[:-4], dst)
            lines.append(f'            "{rel}"   "{dst}.mdl"')
        lines += ["        }", '        "files"', "        {"]
        lines += [f'            "{i}"   "{f}"' for i, f in enumerate(sorted(set(imp.written)))]
        lines += ["        }", "    }"]
        print(f"{cid}: {len(imp.written)} files")
    lines.append("}")
    cfg = args.out / "eternal_aussie.cfg"
    cfg.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(cfg)

    if args.deploy:
        env = im.load_deploy_env()
        host, game = env["SERVER"], env["GAME_DIR"]
        user = env.get("GAME_USER", "tf2server")
        rp = f"--rsync-path=sudo -n -u {user} rsync"
        run = lambda *c: subprocess.run(c, check=True)
        run("rsync", "-rt", "--chmod=D755,F644", rp, f"{args.out}/tf/", f"{host}:{game}/tf/custom/eternal_models/")
        run("rsync", "-t", "--chmod=F644", rp, str(cfg), f"{host}:{game}/tf/addons/sourcemod/configs/")
        run("ssh", host, f"sudo -n -u {user} {env['SERVER_ROOT']}/scripts/build-fastdl.sh")


if __name__ == "__main__":
    main()
