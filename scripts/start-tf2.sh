#!/usr/bin/env bash
# Starts srcds. Run by tf2server.service; to test by hand: sudo -u tf2server scripts/start-tf2.sh
#
# Settings come from /srv/tf2/tf2server.env (mode 600, never in git):
#   TF2_GSLT            game server token (steamcommunity.com/dev/managegameservers, app 440)
#   TF2_FASTDL_URL      where clients download custom content, ending in /
#   TF2_RCON_PASSWORD   optional, local only
#   TF2_SV_PASSWORD     optional join password
# The first map is cp_badlands, or an MvM map when run/next-mode says "mvm"
# (homeserver tf2 start mvm writes it).
set -euo pipefail

ROOT=/srv/tf2
GAME_ROOT="$ROOT/server"
ENV_FILE="$ROOT/tf2server.env"
RUN_DIR="$ROOT/run"
CONSOLE_FIFO="$RUN_DIR/console.in"

TF2_MAXPLAYERS="${TF2_MAXPLAYERS:-32}"   # MvM needs the room for robots; vanilla shows 24
TF2_PORT="${TF2_PORT:-27015}"
TF2_IP="${TF2_IP:-0.0.0.0}"
TF2_EXTRA_ARGS="${TF2_EXTRA_ARGS:-}"

log() { printf '[eternal] %s\n' "$*"; }
die() { printf '[eternal] error: %s\n' "$*" >&2; exit 1; }

[[ $(id -u) -ne 0 ]] || die "don't run srcds as root"
[[ -x "$GAME_ROOT/srcds_run" ]] || die "srcds_run not found in $GAME_ROOT"
[[ -f "$GAME_ROOT/tf/cfg/server.cfg" ]] || die "tf/cfg/server.cfg missing"

TF2_GSLT="" TF2_FASTDL_URL="" TF2_RCON_PASSWORD="" TF2_SV_PASSWORD=""
if [[ -f "$ENV_FILE" ]]; then
    [[ $(stat -c '%a' "$ENV_FILE") == 600 ]] || log "warning: $ENV_FILE should be mode 600"
    set -a; source "$ENV_FILE"; set +a
fi

mode=vanilla
if [[ -f "$RUN_DIR/next-mode" ]]; then
    mode=$(<"$RUN_DIR/next-mode")
    rm -f "$RUN_DIR/next-mode"
fi
case $mode in
    mvm)      TF2_MAP="${TF2_MAP_MVM:-$(grep -m1 -E '^mvm_' "$GAME_ROOT/tf/cfg/mapcycle_mvm.txt")}" ;;
    vsh)      TF2_MAP="${TF2_MAP_VSH:-$(grep -m1 -E '^[a-z]' "$GAME_ROOT/tf/cfg/mapcycle_vsh.txt")}" ;;
    zi)       TF2_MAP="${TF2_MAP_ZI:-$(grep -m1 -E '^zi_' "$GAME_ROOT/tf/cfg/mapcycle_zi.txt")}" ;;
    medieval) TF2_MAP="${TF2_MAP_MEDIEVAL:-$(grep -m1 -E '^[a-z]' "$GAME_ROOT/tf/cfg/mapcycle_medieval.txt")}" ;;
    *)        TF2_MAP="${TF2_MAP:-cp_badlands}" ;;
esac

args=()
if [[ -n $TF2_GSLT ]]; then
    args+=(+sv_setsteamaccount "$TF2_GSLT")
    log "GSLT set"
else
    log "no GSLT: the server lists, but anonymous servers get no reputation"
fi
# On the command line "//" starts a comment, so the URL goes through a cfg instead.
printf 'sv_downloadurl "%s"\n' "$TF2_FASTDL_URL" > "$GAME_ROOT/tf/cfg/eternal/local.cfg"
# The welcome page lives next to FastDL; without a URL the game falls back to motd_text.txt.
[[ -n $TF2_FASTDL_URL ]] && printf '%smotd/index.html\n' "$TF2_FASTDL_URL" > "$GAME_ROOT/tf/cfg/motd.txt"
[[ -n $TF2_RCON_PASSWORD ]] && args+=(+rcon_password "$TF2_RCON_PASSWORD" +sv_rcon_banpenalty 15)
[[ -n $TF2_SV_PASSWORD ]] && args+=(+sv_password "$TF2_SV_PASSWORD") && log "join password set"

# Valve's srcds wants an old libcurl that recent distros don't ship.
[[ -e "$ROOT/lib32/libcurl-gnutls.so.4" ]] || die "missing $ROOT/lib32/libcurl-gnutls.so.4"
export LD_LIBRARY_PATH="$ROOT/lib32${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export HOME="$ROOT"

# srcds only takes console input from a terminal: give it a pty that reads this FIFO.
mkdir -p "$RUN_DIR"
[[ -p $CONSOLE_FIFO ]] || { rm -f "$CONSOLE_FIFO"; mkfifo -m 600 "$CONSOLE_FIFO"; }
exec 0<> "$CONSOLE_FIFO"

# No VAC: cheaters are StAC's job (and eternal_sentinel's).
cmd=(./srcds_run -game tf -console -norestart -insecure -ip "$TF2_IP" -port "$TF2_PORT"
     -enablefakeip -condebug +sv_use_steam_networking 1 +sv_lan 0
     +maxplayers "$TF2_MAXPLAYERS" +map "$TF2_MAP" "${args[@]}")
if [[ -n $TF2_EXTRA_ARGS ]]; then
    read -r -a extra <<< "$TF2_EXTRA_ARGS"
    cmd+=("${extra[@]}")
fi

log "starting $mode on $TF2_MAP, $TF2_MAXPLAYERS slots"
printf -v line '%q ' "${cmd[@]}"
exec /usr/bin/script -qfec "cd $(printf '%q' "$GAME_ROOT") && exec $line" /dev/null
