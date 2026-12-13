#!/bin/zsh
# Needs zsh (every Mac has /bin/zsh). Started with sh or bash by mistake: run again with zsh.
[ -n "$ZSH_VERSION" ] || { [ -x /bin/zsh ] && exec /bin/zsh "$0" "$@"; echo "This script needs zsh, which comes with macOS (/bin/zsh)." >&2; exit 1; }
# Removes the old morning ring auto-sync (LaunchAgent + RingSync.app) and the link logger from a Mac
# that installed them before they were removed from the project. Data stays.
LABEL=local.colmi-ring.autosync
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
ROOT="${0:A:h}"; [[ "${ROOT:t}" == "scripts" ]] && ROOT="${ROOT:h}"
rm -rf "$ROOT/RingSync.app"
launchctl bootout "gui/$(id -u)/local.colmi-ring.linklog" 2>/dev/null
rm -f "$HOME/Library/LaunchAgents/local.colmi-ring.linklog.plist"
# the link log CSV in ~/Library/Application Support/colmi-ring is kept (it's data)
echo "auto-sync removed"
