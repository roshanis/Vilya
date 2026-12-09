#!/bin/zsh
# Consistent daily copy of ring.db: local (backups/daily/) + iCloud Drive (off-Mac).
# Never prunes. Safe to run repeatedly (same-day copy is refreshed).
# Also copies today.json (the iPhone app's summary, docs/IPHONE.md) into the same iCloud folder.
#   ./backup_db.sh               ring.db backups, then today.json
#   ./backup_db.sh --today-only  only today.json (after the morning note changed it)
#   ./backup_db.sh --no-today    only the ring.db backups (today.json is not rebuilt yet)
cd "${0:A:h}"
ICLOUD="${RING_ICLOUD_DIR:-$HOME/Library/Mobile Documents/com~apple~CloudDocs}"
DEST="$ICLOUD/Colmi Ring Backups"

# Copy today.json to iCloud: a temp file of this run's own, then rename, so a copy left behind by
# an earlier run that timed out can never write into the published file. Given 15 s; never fails
# the backup.
copy_today() {
  [[ -f today.json && -d "$ICLOUD" ]] || return 0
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
# SQLite's online backup into a temp file of this run's own, verify the COPY, then atomic rename.
rm -f backups/daily/.ring-*.db.*.tmp(N.mm+10)   # temp files of runs that stopped over 10 minutes ago
rm -f backups/daily/.ring-[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].db.tmp(N.mm+10)   # the name earlier versions used
TMP="backups/daily/.ring-$DAY.db.$$.tmp"
rm -f "$TMP"
sqlite3 -cmd ".timeout 5000" ring.db "VACUUM INTO '$TMP'" || { echo "backup: local copy FAILED"; rm -f "$TMP"; exit 1; }
CC=$(sqlite3 -cmd ".timeout 5000" "$TMP" "PRAGMA integrity_check" 2>&1 | head -1)
[[ "$CC" == "ok" ]] || { echo "backup: copy failed its integrity check ($CC); kept previous"; rm -f "$TMP"; exit 1; }
mv -f "$TMP" "backups/daily/ring-$DAY.db"
# Pruning rule: none. Old backups are never deleted.
if [[ -d "$ICLOUD" ]]; then
  # iCloud can block (upload, or a permission dialog waiting on screen): give it
  # 30 s, never hold the sync open, record the outcome in logs/backup-status.txt.
  mkdir -p "$DEST" logs
  rm -f "$DEST"/.ring-*.db.*.tmp(N.mm+10)   # temp files of copies that timed out over 10 minutes ago
  rm -f "$DEST"/.ring-[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].db.tmp(N.mm+10)   # the name earlier versions used
  ITMP="$DEST/.ring-$DAY.db.$$.tmp"
  ( cp -p "backups/daily/ring-$DAY.db" "$ITMP" && mv -f "$ITMP" "$DEST/ring-$DAY.db" ) & CP=$!
  for _ in {1..30}; do kill -0 $CP 2>/dev/null || break; sleep 1; done
  if kill -0 $CP 2>/dev/null; then
    pkill -TERM -P $CP 2>/dev/null; kill $CP 2>/dev/null; RES="icloud-timeout"
  elif wait $CP; then RES="icloud-ok"; else RES="icloud-failed"; fi
  echo "$(date '+%F %T') local-ok $RES" >> logs/backup-status.txt
  echo "backup: backups/daily/ring-$DAY.db; iCloud: $RES"
  [[ $NO_TODAY -eq 1 ]] || copy_today
else
  echo "backup: local OK (iCloud Drive not found)"
fi
