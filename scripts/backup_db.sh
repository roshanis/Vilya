#!/bin/zsh
# Needs zsh (every Mac has /bin/zsh). Started with sh or bash by mistake: run again with zsh.
[ -n "$ZSH_VERSION" ] || { [ -x /bin/zsh ] && exec /bin/zsh "$0" "$@"; echo "This script needs zsh, which comes with macOS (/bin/zsh)." >&2; exit 1; }
# Consistent daily copy of ring.db in backups/daily/, gzip-compressed as ring-YYYY-MM-DD.db.gz.
# Skips writing a new copy when ring.db is unchanged since the newest verified backup.
# Never prunes. Safe to run repeatedly (same-day copy is refreshed when data changed).
# Local only: the old iCloud Drive copy and today.json were removed with the Mac-only extras
# (AGENTS.md). Copy backups/daily somewhere else yourself if you want an off-Mac copy.
#   ./scripts/backup_db.sh   (or ./vilya backup)
[[ "${0:A:h:t}" == "scripts" ]] && cd "${0:A:h:h}" || cd "${0:A:h}"
umask 077
if ! command -v sqlite3 >/dev/null 2>&1; then
  echo "The sqlite3 tool is missing. It comes with macOS (/usr/bin/sqlite3); elsewhere install the sqlite3 package."
  exit 1
fi
file_sha256() {
  if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print $1}'
  else sha256sum "$1" | awk '{print $1}'; fi
}

stdin_sha256() {
  if command -v shasum >/dev/null 2>&1; then shasum -a 256 | awk '{print $1}'
  else sha256sum | awk '{print $1}'; fi
}

# It takes no arguments. The old --today-only and --no-today went with the iCloud copy; any argument
# stops it here, before anything is read or written.
if (( $# > 0 )); then
  echo "backup_db.sh takes no arguments (got: $1). Nothing was changed."
  exit 2
fi
# Never back up a missing or empty database: sqlite3 would create an empty ring.db, and its copy
# could replace today's good backup.
if [[ ! -f ring.db || ! -s ring.db ]]; then
  echo "No ring.db with data in $PWD: nothing to back up. Nothing was changed."
  exit 2
fi

DAY=$(date +%F)
CHECK=("${(@f)$(sqlite3 -cmd ".timeout 5000" -readonly ring.db "PRAGMA integrity_check; SELECT count(*) FROM sqlite_master;" 2>&1)}")
IC="${CHECK[1]}"
if [[ "$IC" == "ok" && "${CHECK[-1]}" == "0" ]]; then
  echo "ring.db holds no tables: nothing to back up. Nothing was changed."
  exit 2
fi
if [[ "$IC" != "ok" ]]; then
  echo "INTEGRITY CHECK FAILED: $IC (backup skipped so a damaged DB never replaces a good copy)"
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
# A database made by store.connect() has tables before it holds a single reading (a first run, or a
# sync that failed before the ring answered). Never let such a copy replace a backup: the verified
# snapshot must hold history in at least one table that stores readings.
HIST_TABLES=(samples sleep_sessions sleep_stages raw_packets past_samples past_sleep battery_log)
PRESENT=("${(@f)$(sqlite3 -cmd ".timeout 5000" "$TMP" "SELECT name FROM sqlite_master WHERE type='table' AND name IN ('${(j:',':)HIST_TABLES}') ORDER BY name;" 2>/dev/null)}")
PRESENT=(${PRESENT:#})
HISTORY=0
if (( ${#PRESENT} > 0 )); then
  Q="SELECT 0"
  for t in $PRESENT; do Q="$Q + (SELECT count(*) FROM (SELECT 1 FROM \"$t\" LIMIT 1))"; done
  HISTORY=$(sqlite3 -cmd ".timeout 5000" "$TMP" "$Q;" 2>/dev/null)
fi
if [[ "$HISTORY" != <-> || "$HISTORY" -eq 0 ]]; then
  echo "ring.db holds no readings yet: nothing to back up. Nothing was changed."
  rm -f "$TMP"
  exit 2
fi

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
  mv -f "$GZTMP" "$TARGET" || { echo "backup: could not save $TARGET; the previous copy is kept"; rm -f "$GZTMP"; exit 1; }
  LOCAL_RES="local-ok"
else
  rm -f "$TMP"
  LOCAL_RES="local-unchanged"
fi

# Pruning rule: none. Old backups are never deleted.
mkdir -p logs
echo "$(date '+%F %T') $LOCAL_RES" >> logs/backup-status.txt
echo "backup: $LOCAL_RES ($TARGET)"
