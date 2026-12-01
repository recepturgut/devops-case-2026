#!/bin/sh
# Runs inside the backup Job (mongo image: mongodump/mongorestore + coreutils).
#   1. mongodump of the instance into one gzip'ed archive (written as .partial)
#   2. verification: gzip integrity + mongorestore --dryRun (parses the whole archive)
#   3. atomic rename, sha256 checksum, LATEST pointer
#   4. retention: keep the newest $BACKUP_KEEP archives
# Any failure exits non-zero, so the Job fails and the "backup failed" alert fires.
set -eu

DIR="${BACKUP_DIR:-/backups}"
KEEP="${BACKUP_KEEP:-168}"
DBS="${BACKUP_DATABASES:?BACKUP_DATABASES is required}"

log() { # level msg [extra json fields]
  printf '{"ts":"%s","level":"%s","service":"mongo-backup","msg":"%s"%s}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" "${3:+,$3}"
}

started=$(date +%s)
name="mongo-$(date -u +%Y%m%dT%H%M%SZ).archive.gz"
tmp="$DIR/.$name.partial"
on_exit() {
  rc=$?
  if [ "$rc" -ne 0 ]; then
    rm -f "$tmp"
    log error "backup failed" "\"file\":\"$name\",\"exit_code\":$rc"
  fi
}
trap on_exit EXIT

# Left-overs of a crashed earlier run (concurrencyPolicy=Forbid: nothing else is running).
rm -f "$DIR"/.mongo-*.partial

log info "backup started" "\"file\":\"$name\",\"databases\":\"$DBS\""
# mongodump has no namespace filter for several databases, so the whole instance is dumped
# (incl. admin: user definitions with hashed credentials, which a full DR restore needs).
# Verification counts and the default restore are limited to $BACKUP_DATABASES.
if ! out=$(mongodump --uri="$MONGODB_URI" --archive="$tmp" --gzip 2>&1); then
  printf '%s\n' "$out"; exit 1
fi
# "done dumping `<db>.<coll>` (<n> documents)" -> documents/collections of the app databases
counts=$(printf '%s\n' "$out" | awk -v dbs=" $DBS " '
  /done dumping/ {
    ns = $0; sub(/.*done dumping /, "", ns); gsub(/`/, "", ns); split(ns, a, " "); split(a[1], b, ".")
    n = $0;  sub(/.*\(/, "", n);  sub(/ document.*/, "", n)
    if (index(dbs, " " b[1] " ")) { docs += n; colls++ }
  }
  END { printf "%d %d", docs, colls }')
docs=${counts% *}; colls=${counts#* }

gzip -t "$tmp"
ns=""; for db in $DBS; do ns="$ns --nsInclude=$db.*"; done
set -f   # --nsInclude=db.* must reach mongorestore literally
# shellcheck disable=SC2086
if ! verify=$(mongorestore --uri="$MONGODB_URI" --archive="$tmp" --gzip --dryRun $ns 2>&1); then
  printf '%s\n' "$verify"; exit 1
fi
set +f
log info "backup verified" "\"file\":\"$name\",\"gzip\":\"ok\",\"dry_run\":\"ok\",\"documents\":$docs,\"collections\":$colls"

mv "$tmp" "$DIR/$name"
(cd "$DIR" && sha256sum "$name" > "$name.sha256")
printf '%s\n' "$name" > "$DIR/LATEST.tmp" && mv "$DIR/LATEST.tmp" "$DIR/LATEST"

# Retention: file names sort chronologically, newest first.
removed=0
for old in $(cd "$DIR" && ls -1 mongo-*.archive.gz 2>/dev/null | sort -r | tail -n +$((KEEP + 1))); do
  rm -f "$DIR/$old" "$DIR/$old.sha256"
  removed=$((removed + 1))
done
kept=$(cd "$DIR" && ls -1 mongo-*.archive.gz 2>/dev/null | wc -l)

size=$(wc -c < "$DIR/$name")
log info "backup finished" "\"file\":\"$name\",\"size_bytes\":$size,\"documents\":$docs,\"collections\":$colls,\"duration_seconds\":$(( $(date +%s) - started )),\"kept\":$kept,\"removed\":$removed,\"sha256\":\"$(cut -d' ' -f1 "$DIR/$name.sha256")\""
