#!/bin/zsh
# Needs zsh (every Mac has /bin/zsh). Started with sh or bash by mistake: run again with zsh.
[ -n "$ZSH_VERSION" ] || { [ -x /bin/zsh ] && exec /bin/zsh "$0" "$@"; echo "This script needs zsh, which comes with macOS (/bin/zsh)." >&2; exit 1; }
# One command: pull all ring history into ring.db, rebuild the dashboard, open it.
# Run from Terminal.app (needs Bluetooth permission).
#   Run from the project folder: ./scripts/ring_sync.sh (or ./vilya sync)
[[ "${0:A:h:t}" == "scripts" ]] && cd "${0:A:h:h}" || cd "${0:A:h}"
umask 077
if [[ ! -x .venv/bin/python ]]; then
  echo "Set up first: the .venv folder is missing in $PWD. Run: python3 -m venv .venv && .venv/bin/pip install -r requirements.txt"
  exit 1
fi
LOG="sync-$(date +%Y%m%d-%H%M%S).txt"
PYTHONUNBUFFERED=1 .venv/bin/python mac/ring_sync.py 2>&1 | grep --line-buffered -vE 'Did not expect this packet|^Details:' | tee "$LOG"
if [[ ${pipestatus[1]} -ne 0 ]]; then
  echo "SYNC FAILED: dashboard not updated. Put the ring on, keep it near the Mac, and rerun." | tee -a "$LOG"
  exit 1
fi
./scripts/backup_db.sh --no-today | tee -a "$LOG"   # today.json follows after the dashboard
if .venv/bin/python mac/build_dashboard.py | tee -a "$LOG"; [[ ${pipestatus[1]} -eq 0 ]]; then
  ./scripts/backup_db.sh --today-only | tee -a "$LOG"   # the phone app's copy of today.json
  open dashboard.html
fi
