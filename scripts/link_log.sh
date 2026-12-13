#!/bin/zsh
# Needs zsh (every Mac has /bin/zsh). Started with sh or bash by mistake: run again with zsh.
[ -n "$ZSH_VERSION" ] || { [ -x /bin/zsh ] && exec /bin/zsh "$0" "$@"; echo "This script needs zsh, which comes with macOS (/bin/zsh)." >&2; exit 1; }
# Every 5 min (LaunchAgent): is the ring held by macOS as a HID device right now?
# Appends "iso_ts,linked,hid_devices" to ~/Library/Application Support/colmi-ring/link_log.csv.
#   linked = 1/0, or empty (unknown) when the ioreg parse fails or sees no HID devices at all.
# Reads ioreg only: no Bluetooth permission, never talks to the ring.
umask 077
OUT="$HOME/Library/Application Support/colmi-ring/link_log.csv"
mkdir -p "${OUT:h}"
IO=$(/usr/sbin/ioreg -r -c IOHIDDevice -l 2>/dev/null)
TOTAL=$(print -r -- "$IO" | /usr/bin/grep -c '"Product" = ')
RING=$(print -r -- "$IO" | /usr/bin/grep -cE '"Product" = "R[01][0-9]_')
if [[ -z "$IO" || "$TOTAL" -eq 0 ]]; then LINKED=""; else LINKED=$([[ $RING -gt 0 ]] && echo 1 || echo 0); fi
echo "$(date +%Y-%m-%dT%H:%M),$LINKED,$TOTAL" >> "$OUT"
