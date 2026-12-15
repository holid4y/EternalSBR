#!/usr/bin/env bash
# Mirrors the FastDL folder (and the welcome page in it) to a Cloudflare R2 bucket, which
# players download from much faster than from this machine. Needs rclone and
# /srv/tf2/r2.env (server only, never in git), with:
#   R2_ACCOUNT_ID=...   R2_ACCESS_KEY_ID=...   R2_SECRET_ACCESS_KEY=...   R2_BUCKET=...
# Without that file it does nothing, so FastDL keeps working from here.
set -euo pipefail

ENV=/srv/tf2/r2.env
FASTDL=/srv/tf2/fastdl

if [[ ! -r $ENV ]]; then
    echo "r2: no $ENV, skipped"
    exit 0
fi
command -v rclone >/dev/null || { echo "r2: rclone is not installed" >&2; exit 1; }

# shellcheck disable=SC1090
source "$ENV"
export RCLONE_CONFIG=/dev/null   # everything comes from the variables below
export RCLONE_CONFIG_R2_TYPE=s3
export RCLONE_CONFIG_R2_PROVIDER=Cloudflare
export RCLONE_CONFIG_R2_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID"
export RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY"
export RCLONE_CONFIG_R2_ENDPOINT="https://$R2_ACCOUNT_ID.r2.cloudflarestorage.com"
export RCLONE_CONFIG_R2_NO_CHECK_BUCKET=true

if [[ ${1:-} == --only ]]; then
    # one file, quietly (status.js every minute)
    rclone copyto "$FASTDL/$2" "r2:$R2_BUCKET/$2" --header-upload "Cache-Control: no-cache"
    exit 0
fi
# New files first, then the Eternal Sync list that names them, and only then the deletions: a player
# in the middle of an install never reads a list with files that aren't there.
LIST=eternal-sync.json
opts=(--exclude "/$LIST" --exclude /status.js --exclude "/.eternal-sync-cache.json" --fast-list --transfers 8 --checkers 16 --stats-one-line --stats 0)
rclone copy "$FASTDL" "r2:$R2_BUCKET" "${opts[@]}"
if [[ -f $FASTDL/$LIST ]]; then
    rclone copyto "$FASTDL/$LIST" "r2:$R2_BUCKET/$LIST" --header-upload "Cache-Control: no-cache"
fi
rclone sync "$FASTDL" "r2:$R2_BUCKET" "${opts[@]}"
echo "r2: $(rclone size "r2:$R2_BUCKET" --json | python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(d["count"], "files,", round(d["bytes"]/2**30, 2), "GiB")')"
