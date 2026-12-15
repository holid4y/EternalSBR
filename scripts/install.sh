#!/usr/bin/env bash
# Installs this repo on the server: configs, compiled plugins and scripts.
# Run on the server from the checkout, as the user that owns the game (tf2server):
#   sudo -u tf2server scripts/install.sh
# tools/deploy.sh copies the repo over and runs this for you.
set -euo pipefail

REPO=$(cd "$(dirname "$0")/.." && pwd)
ROOT=/srv/tf2
TF="$ROOT/server/tf"
SM="$TF/addons/sourcemod"
SPCOMP="$SM/scripting/spcomp64"

[[ -d $SM ]] || { echo "SourceMod not found in $SM" >&2; exit 1; }

# Plugins: compile with the server's own compiler so they match its SourceMod.
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
for sp in "$REPO"/plugins/scripting/*.sp; do
    name=$(basename "$sp" .sp)
    "$SPCOMP" -i"$SM/scripting/include" -i"$REPO/plugins/scripting/include" "$sp" -o"$build/$name.smx" >"$build/$name.log" 2>&1 \
        || { cat "$build/$name.log" >&2; exit 1; }
done
# Versus Saxton Hale: VSH-Rewrite with our changes (pt-BR, bots), source in plugins/vsh.
VSH="$REPO/plugins/vsh"
"$SPCOMP" -i"$SM/scripting/include" -i"$REPO/plugins/scripting/include" -i"$VSH/scripting/include" "$VSH/scripting/saxtonhale.sp" -o"$build/saxtonhale.smx" >"$build/saxtonhale.log" 2>&1 \
    || { cat "$build/saxtonhale.log" >&2; exit 1; }
install -Dm644 -t "$SM/configs/vsh" "$VSH"/configs/vsh/*.cfg
install -Dm644 -t "$SM/gamedata" "$VSH"/gamedata/vsh.txt
# Eternal Sync kit (tools/deploy.sh sends it when SYNC_KIT is set).
KIT="$ROOT/eternal-sync/addons/sourcemod"
if [[ -d $KIT ]]; then
    "$SPCOMP" -i"$SM/scripting/include" "$KIT/scripting/eternal_sync.sp" -o"$build/eternal_sync.smx" >"$build/eternal_sync.log" 2>&1 \
        || { cat "$build/eternal_sync.log" >&2; exit 1; }
    install -Dm644 -t "$SM/translations" "$KIT"/translations/*.txt
fi
# Plugins that are off by default go to plugins/disabled.
disabled=(atlas_chat atlas_devtools atlas_navgen)
for smx in "$build"/*.smx; do
    name=$(basename "$smx" .smx)
    if [[ " ${disabled[*]} " == *" $name "* ]]; then
        install -Dm644 "$smx" "$SM/plugins/disabled/$name.smx"
    else
        install -Dm644 "$smx" "$SM/plugins/$name.smx"
    fi
done
# Replaced by eternal.smx.
for old in atlas_commands atlas_mapvote atlas_botstart birbtf; do
    [[ -f $SM/plugins/$old.smx ]] && mv "$SM/plugins/$old.smx" "$SM/plugins/disabled/$old.smx"
done
# Replaced by eternal_mvmred.smx: its target sat inside the robots' spawn, so RED bots stood still.
[[ -f "$SM/plugins/Bot Overhaul/mvm_tf_bot_ai.smx" ]] && mv "$SM/plugins/Bot Overhaul/mvm_tf_bot_ai.smx" "$SM/plugins/disabled/mvm_tf_bot_ai.smx"
# It turned RED bots' aim 14 degrees off, and to the map's origin with a tank around. eternal_mvmred.smx does the tank.
[[ -f "$SM/plugins/Bot Overhaul/mvm_tf_bot_force_aim.smx" ]] && mv "$SM/plugins/Bot Overhaul/mvm_tf_bot_force_aim.smx" "$SM/plugins/disabled/mvm_tf_bot_force_aim.smx"
cp "$REPO"/plugins/gamedata/*.txt "$SM/gamedata/"
mkdir -p "$TF/scripts/vscripts/atlas"
cp "$REPO"/plugins/vscripts/*.nut "$TF/scripts/vscripts/atlas/"

# Old names from before the rename.
rm -rf "$TF/cfg/birbtf" "$TF/cfg/sourcemod/birbtf.cfg" "$SM/plugins/disabled/birbtf.smx"

# Configs. Files that only exist on the server (admins, models.d entries) are left alone.
cp -r "$REPO"/server/tf/. "$TF/"

# Scripts.
mkdir -p "$ROOT/scripts"
cp "$REPO"/scripts/*.sh "$REPO"/scripts/*.py "$ROOT/scripts/"

# Stand-in robot icons for missions whose own icons were never published.
mkdir -p "$TF/custom/eternal_mvm"
cp -r "$REPO"/server/mvm-icons/. "$TF/custom/eternal_mvm/"

# Welcome page, served next to FastDL (start-tf2.sh points cfg/motd.txt at it).
mkdir -p "$ROOT/fastdl/motd"
cp -r "$REPO"/server/motd/. "$ROOT/fastdl/motd/"
chmod 750 "$ROOT"/scripts/*

# Item list for !items (eternal_loadout), from this TF2 build's items_game.txt.
python3 -I "$ROOT/scripts/items-export.py" "$TF" "$SM/configs/eternal_items.cfg"

echo "installed $(ls "$build"/*.smx | wc -l) plugins, configs and scripts"
