#!/bin/zsh
# Needs zsh (every Mac has /bin/zsh). Started with sh or bash by mistake: run again with zsh.
[ -n "$ZSH_VERSION" ] || { [ -x /bin/zsh ] && exec /bin/zsh "$0" "$@"; echo "This script needs zsh, which comes with macOS (/bin/zsh)." >&2; exit 1; }
# Installs the morning ring auto-sync. Undo with ./scripts/autosync_uninstall.sh
set -e
[[ "${0:A:h:t}" == "scripts" ]] && cd "${0:A:h:h}" || cd "${0:A:h}"; DIR="$PWD"
umask 077
if [[ "$DIR" == *\"* || "$DIR" == *\\* || "$DIR" == *$'\n'* ]]; then
  echo "PROBLEM: project folder path cannot contain quotes, backslashes, or newlines" >&2
  exit 1
fi
xml_esc() {
  local s="$1"
  s="${s//&/&amp;}"; s="${s//</&lt;}"; s="${s//>/&gt;}"; s="${s//\"/&quot;}"
  print -r -- "$s"
}
APP="$DIR/RingSync.app"; LABEL=local.colmi-ring.autosync
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
APP_XML=$(xml_esc "$APP")
DIR_XML=$(xml_esc "$DIR")

# 1) Tiny app bundle: macOS only grants Bluetooth to an app that declares why.
#    FROZEN once built: rebuilding/re-signing changes its code hash and can drop the
#    Bluetooth grant. Only rebuilt when missing, or with --rebuild-app.
#    It holds no folder path: it finds scripts/auto_sync.sh next to its own place, so a moved
#    project folder needs only this installer run again (it rewrites the launchd jobs), no rebuild.
#    An app built before that holds the full path of auto_sync.sh. When that path is not this
#    folder's, the morning sync would do nothing, so that app is never kept quietly.
BIN="$APP/Contents/MacOS/RingSync"
if [[ -d "$APP" && "$1" != "--rebuild-app" ]] && ! grep -q -a -F "/RingSync.app/Contents/MacOS/RingSync" "$BIN" 2>/dev/null \
     && ! grep -q -a -F "$DIR/scripts/auto_sync.sh" "$BIN" 2>/dev/null; then
  echo "PROBLEM: RingSync.app does not start $DIR/scripts/auto_sync.sh (it was built before the scripts moved, or in another folder), so the morning sync would do nothing." >&2
  echo "Nothing was changed. Run: ./scripts/autosync_install.sh --rebuild-app   (macOS then asks again whether Ring Sync may use Bluetooth)" >&2
  exit 1
fi
if [[ -d "$APP" && "$1" != "--rebuild-app" ]]; then
  echo "RingSync.app exists: not rebuilding (keeps its Bluetooth permission)"
else
mkdir -p "$APP/Contents/MacOS"
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$LABEL</string>
  <key>CFBundleName</key><string>Ring Sync</string>
  <key>CFBundleExecutable</key><string>RingSync</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSUIElement</key><true/>
  <key>NSBluetoothAlwaysUsageDescription</key><string>Ring Sync reads your Colmi ring's overnight health data each morning.</string>
</dict></plist>
PL
clang -O2 -o "$BIN" "$DIR/scripts/ringsync_launcher.c"
codesign --force --sign - "$APP" >/dev/null 2>&1 || true
codesign -dvvv "$APP" 2>&1 | sed -n 's/^CDHash=//p' > "$DIR/ringsync.cdhash"
fi

# 2) LaunchAgent: 08:00, retries 09:00 and 10:30, plus at login. A missed slot
#    (Mac asleep) runs on wake. auto_sync.sh skips once today's sync succeeded.
mkdir -p "$HOME/Library/LaunchAgents"
cat > "$PLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>/usr/bin/open</string><string>-g</string><string>-W</string><string>$APP_XML</string></array>
  <key>StartCalendarInterval</key><array>
    <dict><key>Hour</key><integer>8</integer><key>Minute</key><integer>0</integer></dict>
    <dict><key>Hour</key><integer>9</integer><key>Minute</key><integer>0</integer></dict>
    <dict><key>Hour</key><integer>10</integer><key>Minute</key><integer>30</integer></dict>
  </array>
  <key>RunAtLoad</key><true/>
  <key>StandardOutPath</key><string>$DIR_XML/logs/launchd.log</string>
  <key>StandardErrorPath</key><string>$DIR_XML/logs/launchd.log</string>
</dict></plist>
PL
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"
echo "installed: $PLIST -> $APP (08:00, retries 09:00/10:30, and at login)"

# 3) Link logger: every 5 min, record whether macOS holds the ring as a HID device.
#    Lives in Application Support so launchd never needs access to ~/Documents.
SUP="$HOME/Library/Application Support/colmi-ring"; mkdir -p "$SUP"
SUP_XML=$(xml_esc "$SUP")
cp "$DIR/scripts/link_log.sh" "$SUP/link_log.sh"; chmod +x "$SUP/link_log.sh"
LL=local.colmi-ring.linklog; LPLIST="$HOME/Library/LaunchAgents/$LL.plist"
cat > "$LPLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LL</string>
  <key>ProgramArguments</key><array><string>/bin/zsh</string><string>$SUP_XML/link_log.sh</string></array>
  <key>StartInterval</key><integer>300</integer>
  <key>RunAtLoad</key><true/>
</dict></plist>
PL
launchctl bootout "gui/$(id -u)/$LL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$LPLIST"
echo "installed: link logger every 5 min -> $SUP/link_log.csv"
