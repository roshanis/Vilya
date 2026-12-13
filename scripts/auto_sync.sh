#!/bin/zsh
# Needs zsh (every Mac has /bin/zsh). Started with sh or bash by mistake: run again with zsh.
[ -n "$ZSH_VERSION" ] || { [ -x /bin/zsh ] && exec /bin/zsh "$0" "$@"; echo "This script needs zsh, which comes with macOS (/bin/zsh)." >&2; exit 1; }
# Morning auto-sync, run by RingSync.app (launched by the LaunchAgent).
# Skips if a sync already succeeded today after 05:00, so the later retry slots are no-ops.
[[ "${0:A:h:t}" == "scripts" ]] && cd "${0:A:h:h}" || cd "${0:A:h}"
umask 077
LOG=logs/auto-sync.log
mkdir -p logs
# rotate at ~1 MB, keep 3 old logs
if [[ -f "$LOG" && $(stat -f%z "$LOG") -gt 1000000 ]]; then
  for i in 2 1; do [[ -f "$LOG.$i" ]] && mv "$LOG.$i" "$LOG.$((i+1))"; done
  mv "$LOG" "$LOG.1"
fi
exec > >(while IFS= read -r l; do print -r -- "$(date '+%H:%M:%S') | $l"; done >>"$LOG") 2>&1  # timestamp every line
echo "=== $(date '+%F %T') auto-sync start"
if [[ ! -x .venv/bin/python ]]; then
  echo "Set up first: the .venv folder is missing in $PWD. Run: python3 -m venv .venv && .venv/bin/pip install -r requirements.txt"
  exit 1
fi
if ! command -v sqlite3 >/dev/null 2>&1; then
  echo "The sqlite3 tool is missing. It comes with macOS (/usr/bin/sqlite3); elsewhere install the sqlite3 package."
  exit 1
fi

# Optional morning note (docs/PRIVACY.md). Runs only when morning-note.local.json exists,
# or for the self-test. Only after the sync, the dashboard and the backup all worked. Stopped after 70 s.
# Never changes how this script ends.
note_step() {
  .venv/bin/python mac/morning_note.py "$@" &
  local P=$! i
  for i in {1..70}; do kill -0 $P 2>/dev/null || break; sleep 1; done
  if kill -0 $P 2>/dev/null; then
    echo "note: stopped after 70 s (plain note kept)"
    kill -TERM $P 2>/dev/null; sleep 3; kill -KILL $P 2>/dev/null
  fi
  wait $P 2>/dev/null
  return 0
}
for a in "$@"; do  # every argument is checked, in case macOS adds one of its own
  if [[ "$a" == "--note-selftest" ]]; then note_step --self-test-background; exit 0; fi
done

# Only the ring pinned on this Mac is synced. Without a usable pin: no sync, and not a failed morning either.
# ring_pin.py only reads ring-pin.local.json (no scan, no Bluetooth): 0 usable, 3 no pin, 4 cannot be used.
# Any other exit means the check itself failed: the sync then runs and checks the pin again.
PIN_MSG=$(.venv/bin/python mac/ring_pin.py 2>&1); PIN=$?
if [[ $PIN -eq 3 ]]; then echo "no ring pinned on this Mac, so not syncing. To pin the ring, run this by hand in Terminal: .venv/bin/python mac/read_connected.py --pin"; exit 0; fi
if [[ $PIN -eq 4 ]]; then print -r -- "not syncing: $PIN_MSG"; exit 0; fi

TODAY="$(date +%F)T05:00"
DONE=$(sqlite3 ring.db "PRAGMA busy_timeout=5000; SELECT COUNT(*) FROM sync_runs WHERE synced_at >= '$TODAY' AND COALESCE(status,'ok')='ok'" 2>/dev/null | tail -n 1 || echo 0)
DONE=${DONE:-0}
if [[ "$DONE" -gt 0 && "$1" != "--force" ]]; then echo "already synced today; skipping"; exit 0; fi
if PYTHONUNBUFFERED=1 .venv/bin/python mac/ring_sync.py 2>&1 | grep -vE 'Did not expect this packet|^Details:'; [[ ${pipestatus[1]} -eq 0 ]]; then
  .venv/bin/python mac/build_dashboard.py; DASH=$?
  ./scripts/backup_db.sh; BK=$?  # local + iCloud Drive copy, never pruned; 2 = ring.db failed its integrity check
  BAT=$(sqlite3 ring.db "PRAGMA busy_timeout=5000; SELECT percent FROM battery_log WHERE percent IS NOT NULL ORDER BY ts DESC LIMIT 1" 2>/dev/null | tail -n 1)
  rm -f logs/.fails-*(N)
  echo "ok: battery ${BAT}%"
  if [[ $DASH -eq 0 && $BK -eq 0 ]]; then
    date '+%F %T' > logs/last-clean-autosync.txt
  else
    echo "dashboard ($DASH) or backup ($BK) step had a problem: not a clean run, no morning note"
  fi
  if [[ "$BAT" =~ ^[0-9]+$ ]] && (( BAT < 20 )); then
    osascript -e 'on run argv' -e 'display notification (item 1 of argv) with title "Ring Sync" sound name "Submarine"' -e 'end run' -- "Ring battery is ${BAT}%. Put it on the charger today."
  fi
  if [[ $DASH -eq 0 && $BK -eq 0 && -f morning-note.local.json ]]; then
    note_step --after-sync
    # show the final note; a failed rebuild keeps the first build's page
    .venv/bin/python mac/build_dashboard.py || true
    ./scripts/backup_db.sh --today-only || true   # the phone app's copy of today.json, with the note
  fi
else
  F=logs/.fails-$(date +%F); echo x >> "$F"; N=$(wc -l < "$F" | tr -d ' ')
  echo "sync failed ($N today) - ring out of range or asleep? will retry at the next slot"
  if [[ "$N" -eq 3 ]]; then
    osascript -e "display notification \"Couldn't reach the ring 3 times this morning. Wear it near the Mac, or run ./vilya sync.\" with title \"Ring Sync\""
  fi
fi
