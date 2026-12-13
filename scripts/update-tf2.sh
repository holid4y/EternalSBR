#!/usr/bin/env bash
# Updates the TF2 dedicated server (app 232250).
#
#   update-tf2.sh --check      compare versions with upstream, changes nothing
#   update-tf2.sh              stop, backup, update, check, start again if it was running
#   update-tf2.sh --validate   same, with SteamCMD validate (slow, use after a crash)
#
# MetaMod, SourceMod and plugins are only reported by --check, never updated here.
set -euo pipefail

ROOT="/srv/tf2"
GAME_ROOT="${ROOT}/server"
STEAMCMD="${ROOT}/steamcmd/steamcmd.sh"
APPID=232250
SERVICE=tf2server

log()  { printf '\n[update] %s\n' "$*"; }
info() { printf '[update]   %s\n' "$*"; }
die()  { printf '[update] ERROR: %s\n' "$*" >&2; exit 1; }

have_systemd_access() { systemctl list-unit-files "${SERVICE}.service" &>/dev/null; }

local_tf2_build()  { grep -oP '"buildid"\s*"\K[0-9]+' "$GAME_ROOT/steamapps/appmanifest_${APPID}.acf" 2>/dev/null || echo "unknown"; }
local_tf2_patch()  { grep -oP '^PatchVersion=\K.*'    "$GAME_ROOT/tf/steam.inf"                         2>/dev/null || echo "unknown"; }

remote_tf2_build() {
    # Ask Steam directly. app_info_print needs a fresh cache, hence app_info_update.
    "$STEAMCMD" +login anonymous +app_info_update 1 +app_info_print "$APPID" +quit 2>/dev/null \
      | tr -d '\r' \
      | awk '/"branches"/{b=1} b&&/"public"/{p=1} p&&/"buildid"/{gsub(/[^0-9]/,"",$2); print $2; exit}'
}

# The .so has its version inside, like "1.12.0-dev+1226" (-dev is normal on the stable branch).
local_mms() { strings "$GAME_ROOT/tf/addons/metamod/bin/metamod.2.tf2.so" 2>/dev/null \
                | grep -oE '^[0-9]+\.[0-9]+\.[0-9]+(-dev)?\+?[0-9]*$' | head -1; }

remote_pointer() {  # $1 = mms|sm ; $2 = branch
    case "$1" in
      mms) curl -fsSL --max-time 20 "https://mms.alliedmods.net/mmsdrop/$2/mmsource-latest-linux" 2>/dev/null ;;
      sm)  curl -fsSL --max-time 20 "https://sm.alliedmods.net/smdrop/$2/sourcemod-latest-linux"  2>/dev/null ;;
    esac
}

local_sm_build() {
    # SourceMod stamps its build into the plugins; read it from the installed core.
    grep -oaP '1\.12\.0\.\K[0-9]{4}' "$GAME_ROOT/tf/addons/sourcemod/bin/sourcemod.logic.so" 2>/dev/null | head -1
}

# stac.smx is compressed, so read the version from the stac.sp that comes with it.
stac_local()  { grep -oE '#define[[:space:]]+PLUGIN_VERSION[[:space:]]+"[^"]+"' \
                  "$GAME_ROOT/tf/addons/sourcemod/scripting/stac.sp" 2>/dev/null \
                | grep -oE '"[^"]+"' | tr -d '"' | head -1; }
stac_remote() { curl -fsSL --max-time 20 -H 'Accept: application/vnd.github+json' \
                  https://api.github.com/repos/sapphonie/StAC-tf2/releases/latest 2>/dev/null \
                | grep -oP '"tag_name":\s*"\K[^"]+'; }

adv_remote()  { curl -fsSL --max-time 20 -H 'Accept: application/vnd.github+json' \
                  https://api.github.com/repos/ErikMinekus/sm-advertisements/releases/latest 2>/dev/null \
                | grep -oP '"tag_name":\s*"\K[^"]+'; }

do_check() {
    log "VERSION REPORT (read-only, nothing will be changed)"

    echo
    info "TF2 dedicated server (app $APPID)"
    info "  local  buildid : $(local_tf2_build)"
    info "  local  patch   : $(local_tf2_patch)"
    local rb; rb="$(remote_tf2_build || true)"
    info "  public buildid : ${rb:-<could not query Steam>}"
    if [[ -n "$rb" && "$rb" != "$(local_tf2_build)" ]]; then
        info "  >> UPDATE AVAILABLE - run '$0' to apply"
    elif [[ -n "$rb" ]]; then
        info "  >> up to date"
    fi

    echo
    info "MetaMod:Source  (stable branch 1.12)"
    info "  installed : $(local_mms || echo unknown)"
    info "  upstream  : $(remote_pointer mms 1.12 || echo '<offline>')"

    echo
    info "SourceMod       (stable branch 1.12)"
    info "  installed : 1.12.0.$(local_sm_build || echo '????')"
    info "  upstream  : $(remote_pointer sm 1.12 || echo '<offline>')"

    echo
    info "StAC            (anti-cheat)"
    info "  installed : $(stac_local || echo unknown)"
    info "  upstream  : $(stac_remote || echo '<offline>')"

    echo
    info "Advertisements"
    info "  installed : $(grep -oE '#define[[:space:]]+PL_VERSION[[:space:]]+"[^"]+"' \
                            "$GAME_ROOT/tf/addons/sourcemod/scripting/advertisements.sp" 2>/dev/null \
                          | grep -oE '"[^"]+"' | tr -d '"' | head -1 || echo unknown)"
    info "  upstream  : $(adv_remote || echo '<offline>')"

    echo
    info "MetaMod / SourceMod / plugins are never updated automatically."
    info "      Read the upstream changelog first, then update by hand and"
    info "      check the plugins (sm plugins list) after the first start."
    echo
}

do_update() {
    local validate_flag="${1:-}"

    [[ -x "$STEAMCMD" ]] || die "steamcmd not found at $STEAMCMD"

    local before_build before_arch
    before_build="$(local_tf2_build)"
    before_arch="$(file -b "$GAME_ROOT/srcds_linux" 2>/dev/null | cut -d, -f1)"

    # stop
    local was_running=0
    if have_systemd_access && systemctl is-active --quiet "$SERVICE"; then
        was_running=1
        log "stopping $SERVICE"
        sudo systemctl stop "$SERVICE" || die "could not stop $SERVICE"
        sleep 3
    else
        info "$SERVICE not running (or not manageable from here)"
    fi

    # backup
    log "backing up configs/addons before touching anything"
    "${ROOT}/scripts/backup-tf2.sh" || die "backup failed - ABORTING update"

    # update
    log "running SteamCMD app_update $APPID ${validate_flag:+(with validate)}"
    info "SteamCMD only replaces Valve's own files; tf/addons, tf/cfg and"
    info "tf/custom are ours and are left alone."
    "$STEAMCMD" +force_install_dir "$GAME_ROOT" \
                +login anonymous \
                +app_update "$APPID" ${validate_flag} \
                +quit || die "SteamCMD update failed"

    # check
    log "post-update verification"
    local after_build after_arch
    after_build="$(local_tf2_build)"
    after_arch="$(file -b "$GAME_ROOT/srcds_linux" 2>/dev/null | cut -d, -f1)"
    info "buildid : $before_build -> $after_build"
    info "arch    : $after_arch"

    if [[ "$before_arch" != "$after_arch" ]]; then
        info "!! ARCHITECTURE CHANGED ($before_arch -> $after_arch)"
        info "!! The server runs 32-bit srcds_linux on purpose (StAC needs it), check before starting."
    fi

    for f in tf/addons/metamod.vdf \
             tf/addons/metamod/bin/metamod.2.tf2.so \
             tf/addons/sourcemod/bin/sourcemod.2.tf2.so \
             tf/addons/sourcemod/plugins/stac.smx \
             tf/cfg/server.cfg \
             tf/cfg/mapcycle.txt; do
        if [[ -e "$GAME_ROOT/$f" ]]; then
            info "  ok      $f"
        else
            info "  MISSING $f   <-- investigate before starting!"
        fi
    done

    # stock map list
    # Add maps Valve shipped in this update. Nothing gets removed, so a custom map
    # never ends up marked as stock (backups skip stock maps).
    local STOCK_LIST="${ROOT}/stock-maps.list"
    if [[ -f "$STOCK_LIST" ]]; then
        local before after
        before=$(wc -l < "$STOCK_LIST")
        # Only maps with the same mtime as the Steam install count as stock.
        find "$GAME_ROOT/tf/maps" -maxdepth 1 -name '*.bsp' -newer "$GAME_ROOT/steamapps/appmanifest_${APPID}.acf" -printf '%f\n' 2>/dev/null \
          | sed 's/\.bsp$//' >> "$STOCK_LIST.new" || true
        if [[ -s "$STOCK_LIST.new" ]]; then
            info "$(wc -l < "$STOCK_LIST.new") map file(s) changed in this update."
            info "      Review before adding them to stock-maps.list:"
            info "      $STOCK_LIST.new"
            info "      (merge with:  sort -u \"$STOCK_LIST\" \"$STOCK_LIST.new\" -o \"$STOCK_LIST\" )"
        else
            rm -f "$STOCK_LIST.new"
            info "stock-map manifest unchanged ($before maps)"
        fi
    else
        info "WARNING: $STOCK_LIST missing - backups will skip tf/maps entirely."
    fi

    # New official MvM maps go straight into the MvM vote.
    python3 -I "$ROOT/scripts/mvm-maps.py" "$GAME_ROOT/tf" || info "could not refresh mapcycle_mvm.txt"
    python3 -I "$ROOT/scripts/items-export.py" "$GAME_ROOT/tf" "$GAME_ROOT/tf/addons/sourcemod/configs/eternal_items.cfg" || info "could not refresh the item list"

    # TF2 updates often break SourceMod gamedata, so just remind.
    info ""
    info "If plugins misbehave after this update, the usual cause is stale"
    info "SourceMod gamedata. SourceMod's own updater extension refreshes it"
    info "automatically a few minutes after boot; check with:"
    info "    journalctl -u $SERVICE | grep -i gamedata"

    # start again if it was running
    if (( was_running )); then
        log "starting $SERVICE"
        sudo systemctl start "$SERVICE"
        sleep 30
        log "startup log check"
        sudo journalctl -u "$SERVICE" -n 400 --no-pager 2>/dev/null | tr -d '\r' \
          | grep -iE 'Connection to Steam servers|FakeIP allocation|VAC secure|\[META\]|StAC version|Failed|FATAL|Unknown command' \
          | grep -viE 'qhull' | tail -25
        echo
        if systemctl is-active --quiet "$SERVICE"; then
            log "$SERVICE is running"
        else
            die "$SERVICE did NOT come back up - check 'journalctl -u $SERVICE -n 200'"
        fi
    else
        info "service was not running before; not starting it"
    fi

    log "update complete"
}

case "${1:-}" in
    --check)    do_check ;;
    --validate) do_update "validate" ;;
    ""|--update) do_update "" ;;
    -h|--help)  sed -n '2,26p' "$0" ;;
    *)          die "unknown option: $1  (try --help)" ;;
esac
