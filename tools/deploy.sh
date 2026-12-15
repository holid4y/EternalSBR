#!/usr/bin/env bash
# Sends this repo to the server and installs it (scripts/install.sh).
# Needs tools/deploy.env (copy deploy.env.example). The server isn't restarted:
# configs and plugins take effect on the next map or restart.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ -f tools/deploy.env ]] || { echo "missing tools/deploy.env (see deploy.env.example)" >&2; exit 1; }
source tools/deploy.env
GAME_USER=${GAME_USER:-tf2server}

rsync -rlt --delete --chmod=D750,F640 --rsync-path="sudo -n -u $GAME_USER rsync" \
    --exclude .git --exclude build --exclude tools/.venv --exclude tools/deploy.env \
    ./ "$SERVER:$SERVER_ROOT/repo/"
if [[ -n ${SYNC_KIT:-} ]]; then
    rsync -rlt --delete --chmod=D750,F640 --rsync-path="sudo -n -u $GAME_USER rsync" "$SYNC_KIT/" "$SERVER:$SERVER_ROOT/eternal-sync/"
fi
ssh "$SERVER" "cd / && sudo -n -u $GAME_USER bash $SERVER_ROOT/repo/scripts/install.sh"

# TF2 Sentinel list for eternal_sentinel: exported here, copied straight to the server.
if [[ -n ${SENTINEL_JSON:-} ]]; then
    python3 -I tools/sentinel-export.py "$SENTINEL_JSON" build/sentinel.txt
    ssh "$SERVER" "cd / && sudo -n -u $GAME_USER mkdir -p $GAME_DIR/tf/addons/sourcemod/data/eternal"
    rsync -t --chmod=F640 --rsync-path="sudo -n -u $GAME_USER rsync" build/sentinel.txt \
        "$SERVER:$GAME_DIR/tf/addons/sourcemod/data/eternal/sentinel.txt"
fi

# Community MvM missions (tools/mvm-missions.py).
if [[ -d build/missions ]]; then
    rsync -rt --chmod=D755,F644 --rsync-path="sudo -n -u $GAME_USER rsync" build/missions/ \
        "$SERVER:$GAME_DIR/tf/custom/eternal_mvm/"
fi

ssh "$SERVER" "cd / && sudo -n -u $GAME_USER bash $SERVER_ROOT/scripts/build-fastdl.sh --clean" | tail -2
ssh "$SERVER" "cd / && sudo -n -u $GAME_USER bash $SERVER_ROOT/scripts/fastdl-r2.sh" | tail -2
