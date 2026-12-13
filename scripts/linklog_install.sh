#!/bin/zsh
# Needs zsh (every Mac has /bin/zsh). Started with sh or bash by mistake: run again with zsh.
[ -n "$ZSH_VERSION" ] || { [ -x /bin/zsh ] && exec /bin/zsh "$0" "$@"; echo "This script needs zsh, which comes with macOS (/bin/zsh)." >&2; exit 1; }
# Installs ONLY the 5-minute link logger (never touches the morning-sync schedule).
# Safe to run more than once. Run from the project folder: ./scripts/linklog_install.sh
SCRIPT_DIR="${0:A:h}"
[[ "${SCRIPT_DIR:t}" == "scripts" ]] && cd "${SCRIPT_DIR:h}" || cd "$SCRIPT_DIR"; DIR="$PWD"
UIDN=$(id -u)
SUP="$HOME/Library/Application Support/colmi-ring"; CSV="$SUP/link_log.csv"
LL=local.colmi-ring.linklog; LPLIST="$HOME/Library/LaunchAgents/$LL.plist"

mkdir -p "$SUP" "$HOME/Library/LaunchAgents" || { echo "PROBLEM: can't create $SUP"; exit 1; }
cp "$SCRIPT_DIR/link_log.sh" "$SUP/link_log.sh" && chmod +x "$SUP/link_log.sh" || { echo "PROBLEM: can't copy link_log.sh"; exit 1; }
cat > "$LPLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LL</string>
  <key>ProgramArguments</key><array><string>/bin/zsh</string><string>$SUP/link_log.sh</string></array>
  <key>StartInterval</key><integer>300</integer>
  <key>RunAtLoad</key><true/>
</dict></plist>
PL

ROWS_BEFORE=$( [[ -f "$CSV" ]] && wc -l < "$CSV" | tr -d ' ' || echo 0 )
launchctl bootout "gui/$UIDN/$LL" 2>/dev/null
LOADED=""
for try in 1 2 3 4 5; do            # bootout/bootstrap race: wait, then retry
  sleep 1
  if launchctl bootstrap "gui/$UIDN" "$LPLIST" 2>/dev/null; then LOADED=1; break; fi
  launchctl print "gui/$UIDN/$LL" >/dev/null 2>&1 && { LOADED=1; break; }
done

sleep 3
ROWS_AFTER=$( [[ -f "$CSV" ]] && wc -l < "$CSV" | tr -d ' ' || echo 0 )
if [[ -z "$LOADED" ]]; then
  echo "PROBLEM: the link logger schedule did not load (launchctl bootstrap failed 5 times)"
elif [[ "$ROWS_AFTER" -gt "$ROWS_BEFORE" ]]; then
  echo "OK: link logger installed, first row written: $(tail -1 "$CSV")"
else
  echo "PROBLEM: link logger loaded but wrote no row yet (check again in 5 minutes: tail \"$CSV\")"
fi
# read-only: is the morning sync still scheduled?
if launchctl print "gui/$UIDN/local.colmi-ring.autosync" >/dev/null 2>&1; then
  echo "OK: morning sync schedule (local.colmi-ring.autosync) is loaded"
else
  echo "PROBLEM: morning sync schedule (local.colmi-ring.autosync) is NOT loaded"
fi
