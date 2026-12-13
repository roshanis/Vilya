#!/bin/zsh
# Needs zsh (every Mac has /bin/zsh). Started with sh or bash by mistake: run again with zsh.
[ -n "$ZSH_VERSION" ] || { [ -x /bin/zsh ] && exec /bin/zsh "$0" "$@"; echo "This script needs zsh, which comes with macOS (/bin/zsh)." >&2; exit 1; }
# Consistent daily copy of ring.db: local (backups/daily/) + iCloud Drive (off-Mac), gzip-compressed
# as ring-YYYY-MM-DD.db.gz. Skips writing a new copy when ring.db is unchanged since the newest
# verified local backup (still syncing to iCloud if iCloud lacks that file).
# Never prunes. Safe to run repeatedly (same-day copy is refreshed when data changed).
# Also copies today.json (the iPhone app's summary, docs/IPHONE.md) into the same iCloud folder.
# The iCloud copies are skipped when ./vilya settings icloud is off.
#   ./scripts/backup_db.sh               ring.db backups, then today.json
#   ./scripts/backup_db.sh --today-only  only today.json (after the morning note changed it)
#   ./scripts/backup_db.sh --no-today    only the ring.db backups (today.json is not rebuilt yet)
[[ "${0:A:h:t}" == "scripts" ]] && cd "${0:A:h:h}" || cd "${0:A:h}"
umask 077
if ! command -v sqlite3 >/dev/null 2>&1; then
  echo "The sqlite3 tool is missing. It comes with macOS (/usr/bin/sqlite3); elsewhere install the sqlite3 package."
  exit 1
fi
ICLOUD="${RING_ICLOUD_DIR:-$HOME/Library/Mobile Documents/com~apple~CloudDocs}"
DEST="$ICLOUD/Colmi Ring Backups"
# The iCloud copy can be turned off: ./vilya settings icloud off (settings.local.json, mac/settings.py).
# A settings file that cannot be used turns the copy off for this run and says why; the local copy is still made.
PY=.venv/bin/python; [[ -x "$PY" ]] || PY=python3
USE_ICLOUD=1; ICLOUD_WHY=""; ICLOUD_OFF_TOKEN=icloud-off
ICLOUD_MSG=$("$PY" mac/settings.py icloud-check 2>&1); case $? in
  0) ;;
  1) USE_ICLOUD=0; ICLOUD_WHY="turned off (./vilya settings icloud on turns it back on)" ;;
  *) USE_ICLOUD=0; ICLOUD_OFF_TOKEN=icloud-settings-error  # ./vilya doctor shows this as CHECK
     ICLOUD_WHY="skipped: the settings could not be read (${ICLOUD_MSG:-no message})" ;;
esac
if [[ "${RING_DISABLE_ICLOUD:-0}" == "1" ]]; then  # the same switch for one run, from the environment
  USE_ICLOUD=0; ICLOUD_WHY="turned off for this run (RING_DISABLE_ICLOUD=1)"
fi
icloud_ok() { [[ $USE_ICLOUD -eq 1 && -d "$ICLOUD" ]]; }

file_sha256() {
  if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print $1}'
  else sha256sum "$1" | awk '{print $1}'; fi
}

stdin_sha256() {
  if command -v shasum >/dev/null 2>&1; then shasum -a 256 | awk '{print $1}'
  else sha256sum | awk '{print $1}'; fi
}

file_size() {
  wc -c < "$1" | tr -d ' '
}

# Copy today.json to iCloud: a temp file of this run's own, then rename, so a copy left behind by
# an earlier run that timed out can never write into the published file. Given 15 s; never fails
# the backup.
copy_today() {
  [[ -f today.json ]] && icloud_ok || return 0
  mkdir -p "$DEST" logs
  rm -f "$DEST"/.today.json.*.tmp(N.mm+10)   # temp files of copies that timed out over 10 minutes ago
  local T="$DEST/.today.json.$$.tmp"
  ( cp -p today.json "$T" && mv -f "$T" "$DEST/today.json" ) & local CP=$! RES
  for _ in {1..15}; do kill -0 $CP 2>/dev/null || break; sleep 1; done
  if kill -0 $CP 2>/dev/null; then
    pkill -TERM -P $CP 2>/dev/null; kill $CP 2>/dev/null; RES="today-timeout"
  elif wait $CP; then RES="today-ok"; else RES="today-failed"; fi
  echo "$(date '+%F %T') $RES" >> logs/backup-status.txt
  echo "today.json: $RES"
  return 0
}
if [[ "$1" == "--today-only" ]]; then copy_today; exit 0; fi
NO_TODAY=0; [[ "$1" == "--no-today" ]] && NO_TODAY=1

DAY=$(date +%F)
IC=$(sqlite3 -cmd ".timeout 5000" ring.db "PRAGMA integrity_check" 2>&1 | head -1)
if [[ "$IC" != "ok" ]]; then
  echo "INTEGRITY CHECK FAILED: $IC (backup skipped so a damaged DB never replaces a good copy)"
  osascript -e 'display notification "ring.db failed its integrity check. Backups were not overwritten; restore from backups/daily or iCloud." with title "Ring Sync" sound name "Basso"' 2>/dev/null
  exit 2
fi
echo "integrity: ok"
mkdir -p backups/daily
# Compacted snapshot into a temp file of this run's own, verify the COPY, gzip with verify, then atomic rename.
rm -f backups/daily/.ring-[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].db.[0-9]*.tmp(N.mm+10)   # temp files of runs that stopped over 10 minutes ago
rm -f backups/daily/.ring-[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].db.gz.[0-9]*.tmp(N.mm+10)
rm -f backups/daily/.ring-[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].db.tmp(N.mm+10)   # the name earlier versions used
TMP="backups/daily/.ring-$DAY.db.$$.tmp"
GZTMP="backups/daily/.ring-$DAY.db.gz.$$.tmp"
rm -f "$TMP" "$GZTMP"
sqlite3 -cmd ".timeout 5000" ring.db "VACUUM INTO '$TMP'" || { echo "backup: local copy FAILED"; rm -f "$TMP"; exit 1; }
CC=$(sqlite3 -cmd ".timeout 5000" "$TMP" "PRAGMA integrity_check" 2>&1 | head -1)
[[ "$CC" == "ok" ]] || { echo "backup: copy failed its integrity check ($CC); kept previous"; rm -f "$TMP"; exit 1; }

# Skip writing a duplicate backup when the verified snapshot matches the newest local .db.gz.
NEW_SHA=$(file_sha256 "$TMP")
PREV_LIST=(backups/daily/ring-[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].db.gz(NOn))
PREV="${PREV_LIST[1]}"
TARGET="backups/daily/ring-$DAY.db.gz"
CHANGED=1
if [[ -n "$PREV" && -f "$PREV" ]]; then
  if gzip -t "$PREV" 2>/dev/null; then
    PREV_SHA=$(gzip -dc "$PREV" 2>/dev/null | stdin_sha256)
    if [[ -n "$NEW_SHA" && "$NEW_SHA" == "$PREV_SHA" ]]; then
      CHANGED=0
      TARGET="$PREV"
    fi
  fi
fi

if [[ $CHANGED -eq 1 ]]; then
  ( gzip -n -c "$TMP" > "$GZTMP" && gzip -t "$GZTMP" ) || { echo "backup: gzip copy FAILED"; rm -f "$TMP" "$GZTMP"; exit 1; }
  rm -f "$TMP"
  mv -f "$GZTMP" "$TARGET"
  LOCAL_RES="local-ok"
else
  rm -f "$TMP"
  LOCAL_RES="local-unchanged"
fi

TARGET_NAME="${TARGET:t}"
# Pruning rule: none. Old backups are never deleted.
if icloud_ok; then
  # iCloud can block (upload, or a permission dialog waiting on screen): give it
  # 30 s, never hold the sync open, record the outcome in logs/backup-status.txt.
  mkdir -p "$DEST" logs
  rm -f "$DEST"/.ring-[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].db.[0-9]*.tmp(N.mm+10)   # temp files of copies that timed out over 10 minutes ago
  rm -f "$DEST"/.ring-[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].db.gz.[0-9]*.tmp(N.mm+10)
  rm -f "$DEST"/.ring-[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].db.tmp(N.mm+10)   # the name earlier versions used
  if [[ $CHANGED -eq 0 && -f "$DEST/$TARGET_NAME" && "$(file_size "$TARGET")" == "$(file_size "$DEST/$TARGET_NAME")" ]]; then
    RES="icloud-unchanged"
  else
    ITMP="$DEST/.$TARGET_NAME.$$.tmp"
    ( cp -p "$TARGET" "$ITMP" && mv -f "$ITMP" "$DEST/$TARGET_NAME" ) & CP=$!
    for _ in {1..30}; do kill -0 $CP 2>/dev/null || break; sleep 1; done
    if kill -0 $CP 2>/dev/null; then
      pkill -TERM -P $CP 2>/dev/null; kill $CP 2>/dev/null; RES="icloud-timeout"
    elif wait $CP; then RES="icloud-ok"; else RES="icloud-failed"; fi
  fi
  echo "$(date '+%F %T') $LOCAL_RES $RES" >> logs/backup-status.txt
  echo "backup: $TARGET; iCloud: $RES"
  [[ $NO_TODAY -eq 1 ]] || copy_today
elif [[ $USE_ICLOUD -eq 0 ]]; then
  mkdir -p logs
  echo "$(date '+%F %T') $LOCAL_RES $ICLOUD_OFF_TOKEN" >> logs/backup-status.txt
  echo "backup: $LOCAL_RES ($TARGET; iCloud copy $ICLOUD_WHY)"
else
  echo "backup: $LOCAL_RES ($TARGET; iCloud Drive not found)"
fi
