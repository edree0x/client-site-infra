#!/usr/bin/env bash
# Restore one site from the newest (or a named) restic snapshot.
#
#   ./scripts/restore.sh client-a --yes          # newest snapshot
#   ./scripts/restore.sh client-a --yes 4f2a1c9  # a specific snapshot id
#
# This overwrites the live database and the app's file volume for that site.
# Read docs/backup-and-restore.md before running it on a site that is up.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

name=""; snapshot="latest"; assume_yes=0
for arg in "$@"; do
  case "$arg" in
    --yes|-y) assume_yes=1 ;;
    -*) die "unknown option $arg" ;;
    *) if [ -z "$name" ]; then name="$arg"; else snapshot="$arg"; fi ;;
  esac
done
[ -n "$name" ] || die "usage: restore.sh NAME [--yes] [SNAPSHOT]"
require_cmd docker restic python3

engine="$(site_field "$name" db_engine)"
volume="$(site_field "$name" files_volume 2>/dev/null || true)"
load_env "$ROOT/.env"
[ -n "${RESTIC_REPOSITORY:-}" ] || die "RESTIC_REPOSITORY is not set - nothing to restore from"

if [ "$assume_yes" -ne 1 ]; then
  printf 'Restore %s from %s and OVERWRITE its live database and files? [y/N] ' "$name" "$snapshot"
  read -r answer
  case "$answer" in y|Y|yes) ;; *) die "aborted" ;; esac
fi

# 1. Find the snapshot.
if [ "$snapshot" = "latest" ]; then
  snapshot="$(restic snapshots --tag "site:$name" --json \
    | python3 -c 'import json,sys; s=json.load(sys.stdin); print(s[-1]["short_id"] if s else "")')"
  [ -n "$snapshot" ] || die "no snapshot tagged site:$name"
fi
log "restoring $name from snapshot $snapshot"

# 2. Pull it down to a scratch directory.
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
restic restore "$snapshot" --target "$work" --quiet
dump="$(find "$work" -name db.sql.gz -print -quit)"
files="$(find "$work" -name files.tar.gz -print -quit)"
[ -n "$dump" ] || die "snapshot $snapshot has no db.sql.gz"

# 3. Database. The dump is a plain logical dump, so it restores into the
#    database the container already created from .env.
log "restoring database"
case "$engine" in
  mariadb)
    gunzip -c "$dump" | site_compose "$name" exec -T db sh -c \
      'MYSQL_PWD="$MARIADB_PASSWORD" exec mariadb -u "$MARIADB_USER" "$MARIADB_DATABASE"'
    ;;
  postgres)
    gunzip -c "$dump" | site_compose "$name" exec -T db sh -c \
      'exec psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 --quiet'
    ;;
  *) die "unknown db_engine $engine" ;;
esac

# 4. Files, if the site has a file volume.
if [ -n "$files" ] && [ -n "$volume" ]; then
  log "restoring files into volume ${name}_${volume}"
  gunzip -c "$files" | docker run --rm -i -v "${name}_${volume}:/data" alpine:3.21 tar xzf - -C /data
elif [ -n "$files" ]; then
  warn "snapshot has files.tar.gz but sites.yaml lists no files_volume for $name - skipped"
fi

log "restore finished for $name. Next: make deploy NAME=$name, then click through the site."
