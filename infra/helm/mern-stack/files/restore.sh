#!/bin/sh
# Runs inside the restore Job (created by infra/scripts/restore.sh from the suspended
# "<release>-restore" CronJob template).
#   RESTORE_FILE=latest | mongo-<timestamp>.archive.gz
#   RESTORE_MODE=restore (default) | list
# The checksum is verified before anything is touched; collections in the archive are
# dropped and recreated (--drop), other collections are left alone.
set -eu

DIR="${BACKUP_DIR:-/backups}"
DBS="${BACKUP_DATABASES:?BACKUP_DATABASES is required}"
FILE="${RESTORE_FILE:-latest}"
MODE="${RESTORE_MODE:-restore}"

log() {
  printf '{"ts":"%s","level":"%s","service":"mongo-restore","msg":"%s"%s}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" "${3:+,$3}"
}

if [ "$MODE" = "list" ]; then
  echo "latest: $(cat "$DIR/LATEST" 2>/dev/null || echo none)"
  found=0
  for f in "$DIR"/mongo-*.archive.gz; do
    [ -e "$f" ] || continue
    found=1
    ls -lh "$f"
  done
  [ "$found" = 1 ] || echo "no backups"
  exit 0
fi

[ "$FILE" = "latest" ] && FILE="$(cat "$DIR/LATEST")"
case "$FILE" in */*|..*) log error "invalid file name" "\"file\":\"$FILE\""; exit 2 ;; esac
[ -f "$DIR/$FILE" ] || { log error "backup not found" "\"file\":\"$FILE\""; exit 1; }

started=$(date +%s)
log info "restore started" "\"file\":\"$FILE\",\"databases\":\"$DBS\""
(cd "$DIR" && sha256sum -c --quiet "$FILE.sha256")
log info "checksum ok" "\"file\":\"$FILE\""

ns=""
for db in $DBS; do ns="$ns --nsInclude=$db.*"; done
set -f   # --nsInclude=db.* must reach mongorestore literally
# shellcheck disable=SC2086
result=$(mongorestore --uri="$MONGODB_URI" --archive="$DIR/$FILE" --gzip --drop --stopOnError $ns 2>&1 | tail -n 1)
echo "$result"
log info "restore finished" "\"file\":\"$FILE\",\"result\":\"$(printf '%s' "$result" | tr -d '"\\')\",\"duration_seconds\":$(( $(date +%s) - started ))"
