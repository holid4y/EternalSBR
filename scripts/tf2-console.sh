#!/usr/bin/env bash
# Sends a command to the running server and prints the answer.
# srcds only reads from a terminal, so the service runs it in a pty fed by a FIFO.
#
#   tf2-console.sh status
#   tf2-console.sh sm plugins list
#   tf2-console.sh -f              follow the console
set -euo pipefail

FIFO="/srv/tf2/run/console.in"
UNIT="tf2server"

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

systemctl is-active --quiet "$UNIT" || die "$UNIT is not running (systemctl start $UNIT)"
[[ -p "$FIFO" ]] || die "console FIFO missing: $FIFO"

if [[ "${1:-}" == "-f" || "${1:-}" == "--follow" ]]; then
    exec journalctl -u "$UNIT" -f --no-hostname -o cat
fi

(( $# )) || die "usage: $0 <console command>   |   $0 -f"

CMD="$*"

# Remember where the journal is so we only print what this command wrote.
CURSOR="$(journalctl -u "$UNIT" -n 1 -o json --no-pager 2>/dev/null \
          | sed -n 's/.*"__CURSOR"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"

printf '%s\n' "$CMD" > "$FIFO"
sleep 1.5

if [[ -n "$CURSOR" ]]; then
    journalctl -u "$UNIT" --after-cursor "$CURSOR" --no-pager -o cat 2>/dev/null | tr -d '\r'
else
    journalctl -u "$UNIT" -n 30 --no-pager -o cat 2>/dev/null | tr -d '\r'
fi
