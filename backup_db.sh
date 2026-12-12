#!/bin/zsh
# Consistent daily copy of ring.db: local (backups/daily/) + iCloud Drive (off-Mac), gzip-compressed
# as ring-YYYY-MM-DD.db.gz. Skips writing a new copy when ring.db is unchanged since the newest
# verified local backup (still syncing to iCloud if iCloud lacks that file).
# After a verified copy succeeds, prunes older Mac backups using guarded GFS retention
# (7 daily / 4 weekly / 12 monthly / yearly forever, min 7 kept). Set RING_KEEP_ALL_BACKUPS=1 to disable.
# Safe to run repeatedly (same-day copy is refreshed when data changed).
# Also copies today.json (the iPhone app's summary, docs/IPHONE.md) into the same iCloud folder.
#   ./backup_db.sh               ring.db backups, then today.json
#   ./backup_db.sh --today-only  only today.json (after the morning note changed it)
#   ./backup_db.sh --no-today    only the ring.db backups (today.json is not rebuilt yet)
cd "${0:A:h}"
ICLOUD="${RING_ICLOUD_DIR:-$HOME/Library/Mobile Documents/com~apple~CloudDocs}"
DEST="$ICLOUD/Colmi Ring Backups"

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

prune_dir() {
  [[ "${RING_KEEP_ALL_BACKUPS:-0}" == "1" ]] && return 0
  [[ -f backup_retention.py ]] || return 0
  local PY=".venv/bin/python"
  [[ -x "$PY" ]] || PY="python3"
  "$PY" backup_retention.py "$1" --verified "$2" || true
}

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
# Guarded GFS pruning runs only after local backup passed integrity + gzip checks.
prune_dir "backups/daily" "$TARGET_NAME"
if [[ -d "$ICLOUD" ]]; then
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
  if [[ "$RES" == "icloud-ok" || "$RES" == "icloud-unchanged" ]]; then
    prune_dir "$DEST" "$TARGET_NAME"
  fi
  echo "$(date '+%F %T') $LOCAL_RES $RES" >> logs/backup-status.txt
  echo "backup: $TARGET; iCloud: $RES"
  [[ $NO_TODAY -eq 1 ]] || copy_today
else
  echo "backup: $LOCAL_RES ($TARGET; iCloud Drive not found)"
fi
