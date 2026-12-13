#!/usr/bin/env bash
# Backs up what SteamCMD can't download again: configs, addons, custom content,
# custom maps and the scripts. The ~15 GB of game files stay out.
#
#   backup-tf2.sh              new backup
#   backup-tf2.sh --list       list backups
#   backup-tf2.sh --prune N    keep the newest N
set -euo pipefail

ROOT="/srv/tf2"
GAME_ROOT="${ROOT}/server"
BACKUP_DIR="${ROOT}/backups"
TS="$(date +%Y%m%d-%H%M%S)"

log() { printf '[backup] %s\n' "$*"; }
die() { printf '[backup] ERROR: %s\n' "$*" >&2; exit 1; }

case "${1:-}" in
  --list)
      ls -lh "$BACKUP_DIR" 2>/dev/null || log "no backups yet"
      exit 0 ;;
  --prune)
      keep="${2:-10}"
      [[ "$keep" =~ ^[0-9]+$ ]] || die "--prune needs a number"
      mapfile -t old < <(ls -1t "$BACKUP_DIR"/atlas-*.tar.gz 2>/dev/null | tail -n +$((keep+1)))
      if ((${#old[@]}==0)); then log "nothing to prune (keeping newest $keep)"; exit 0; fi
      printf '[backup] removing %s\n' "${old[@]}"
      rm -f -- "${old[@]}"
      exit 0 ;;
  ""|--full) ;;
  *) die "unknown option: $1" ;;
esac

mkdir -p "$BACKUP_DIR"
ARCHIVE="${BACKUP_DIR}/atlas-${TS}.tar.gz"

# What goes in, relative to $GAME_ROOT. Missing paths are skipped.
declare -a GAME_ITEMS=(
    "tf/cfg"                    # server.cfg, mapcycle, cfg/sourcemod/*
    "tf/addons"                 # MetaMod, SourceMod, plugins, StAC, configs
    "tf/custom"                 # any mounted custom content
)
# tf/maps is left out on purpose (stock maps come back with SteamCMD); custom maps are added below.
STOCK_LIST="${ROOT}/stock-maps.list"

log "creating $ARCHIVE"

# A map is custom when it's not in stock-maps.list.
declare -a CUSTOM_MAPS=()
if [[ -f "$STOCK_LIST" ]]; then
    while IFS= read -r bsp; do
        name="$(basename "$bsp" .bsp)"
        grep -qxF "$name" "$STOCK_LIST" || CUSTOM_MAPS+=( "tf/maps/$name.bsp" )
    done < <(find "$GAME_ROOT/tf/maps" -maxdepth 1 -name '*.bsp' 2>/dev/null | sort)
    if (( ${#CUSTOM_MAPS[@]} )); then
        log "including ${#CUSTOM_MAPS[@]} custom map(s)"
        printf '[backup]   + %s\n' "${CUSTOM_MAPS[@]}"
    else
        log "no custom maps found - stock maps are skipped on purpose"
    fi
else
    log "WARNING: $STOCK_LIST missing; skipping tf/maps entirely so this"
    log "         backup cannot accidentally swallow ~11 GB of stock maps."
fi

# Only paths that exist.
declare -a TAR_ARGS=()
for item in "${GAME_ITEMS[@]}"; do
    if [[ -e "$GAME_ROOT/$item" ]]; then
        TAR_ARGS+=( -C "$GAME_ROOT" "$item" )
    else
        log "skip (absent): $item"
    fi
done

for m in "${CUSTOM_MAPS[@]:-}"; do
    [[ -n "$m" ]] && TAR_ARGS+=( -C "$GAME_ROOT" "$m" )
done

# Scripts and docs outside the game folder.
for item in scripts lib32 stock-maps.list; do
    [[ -e "$ROOT/$item" ]] && TAR_ARGS+=( -C "$ROOT" "$item" )
done

# tf2server.env (GSLT and passwords) never goes in the backup. Keep it somewhere safe yourself.
tar --warning=no-file-changed \
    --exclude='*/addons/sourcemod/logs/*' \
    --exclude='*/addons/sourcemod/data/SQLite*' \
    --exclude='*/tf/addons/sourcemod/data/cache*' \
    -czf "$ARCHIVE" "${TAR_ARGS[@]}" 2>/dev/null || {
        # tar exits 1 when a file changes while it reads (server running): fine for configs.
        rc=$?
        (( rc > 1 )) && die "tar failed with exit code $rc"
    }

chmod 600 "$ARCHIVE"
log "done: $(du -h "$ARCHIVE" | cut -f1)  $ARCHIVE"
log "backups on disk: $(ls -1 "$BACKUP_DIR"/atlas-*.tar.gz 2>/dev/null | wc -l)"
log "tip: '$0 --prune 10' keeps only the newest 10"
