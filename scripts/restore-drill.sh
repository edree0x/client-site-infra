#!/usr/bin/env bash
# The part that makes the backups real: restore the newest snapshot into a
# throwaway database container and a throwaway volume, check the contents, then
# destroy them. The live site is never touched.
#
#   ./scripts/restore-drill.sh client-a
#
# Prints PASS or FAIL and exits non-zero on failure. Run it monthly; a backup
# nobody restored is a hope, not a backup.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

name="${1:-}"
[ -n "$name" ] || die "usage: restore-drill.sh NAME"
require_cmd docker restic python3

engine="$(site_field "$name" db_engine)"
volume="$(site_field "$name" files_volume 2>/dev/null || true)"
load_env "$ROOT/.env"
[ -n "${RESTIC_REPOSITORY:-}" ] || die "RESTIC_REPOSITORY is not set"

suffix="$$"
db_container="drill-db-$name-$suffix"
file_volume="drill-files-$name-$suffix"
work="$(mktemp -d)"
db_name="drilldb"
db_pass="drill-only-$(date +%s)"

cleanup() {
  docker rm -f "$db_container" >/dev/null 2>&1 || true
  docker volume rm "$file_volume" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

snapshot="$(restic snapshots --tag "site:$name" --json \
  | python3 -c 'import json,sys; s=json.load(sys.stdin); print(s[-1]["short_id"] if s else "")')"
[ -n "$snapshot" ] || die "no snapshot tagged site:$name - has backup.sh ever run?"

log "drill: $name from snapshot $snapshot"
restic restore "$snapshot" --target "$work" --quiet
dump="$(find "$work" -name db.sql.gz -print -quit)"
files="$(find "$work" -name files.tar.gz -print -quit)"
[ -n "$dump" ] || die "snapshot has no db.sql.gz"

# 1. Throwaway database, same engine and image as production.
case "$engine" in
  mariadb)
    docker run -d --name "$db_container" --network none \
      -e MARIADB_ROOT_PASSWORD="$db_pass" -e MARIADB_DATABASE="$db_name" \
      mariadb:11.4 >/dev/null
    for _ in $(seq 1 60); do
      docker exec "$db_container" sh -c "MYSQL_PWD='$db_pass' mariadb -uroot -e 'SELECT 1'" >/dev/null 2>&1 && break
      sleep 2
    done
    gunzip -c "$dump" | docker exec -i "$db_container" sh -c \
      "MYSQL_PWD='$db_pass' exec mariadb -uroot '$db_name'"
    tables="$(docker exec "$db_container" sh -c \
      "MYSQL_PWD='$db_pass' mariadb -uroot -N -B -e \"SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='$db_name'\"")"
    ;;
  postgres)
    docker run -d --name "$db_container" --network none \
      -e POSTGRES_PASSWORD="$db_pass" -e POSTGRES_DB="$db_name" \
      postgres:17.2-alpine >/dev/null
    for _ in $(seq 1 60); do
      docker exec "$db_container" pg_isready -U postgres -d "$db_name" >/dev/null 2>&1 && break
      sleep 2
    done
    gunzip -c "$dump" | docker exec -i "$db_container" \
      psql -U postgres -d "$db_name" -v ON_ERROR_STOP=1 --quiet
    tables="$(docker exec "$db_container" \
      psql -U postgres -d "$db_name" -tAc "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='public'")"
    ;;
  *) die "unknown db_engine $engine" ;;
esac

# 2. Throwaway volume for the file archive.
file_count=0
if [ -n "$files" ] && [ -n "$volume" ]; then
  docker volume create "$file_volume" >/dev/null
  gunzip -c "$files" | docker run --rm -i -v "$file_volume:/data" alpine:3.21 tar xzf - -C /data
  file_count="$(docker run --rm -v "$file_volume:/data" alpine:3.21 \
    sh -c 'find /data -type f | wc -l' | tr -d ' ')"
fi

# 3. Judge the result. An empty database is a failed backup, not a pass.
tables="${tables//[[:space:]]/}"
db_bytes="$(wc -c < "$dump" | tr -d ' ')"
result="PASS"
if [ "${tables:-0}" -lt 1 ]; then result="FAIL"; fi
if [ "$db_bytes" -lt 200 ]; then result="FAIL"; fi

printf '%s %s snapshot=%s tables=%s files=%s db_bytes=%s\n' \
  "$result" "$name" "$snapshot" "${tables:-0}" "$file_count" "$db_bytes"

mkdir -p "$ROOT/drill"
printf '%s,%s,%s,%s,%s,%s\n' \
  "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$result" "$name" "$snapshot" "${tables:-0}" "$file_count" \
  >> "$ROOT/drill/drill.log"

[ "$result" = "PASS" ] || die "restore drill failed for $name - treat the backups as broken until this passes"
log "drill passed - the backup is restorable"
