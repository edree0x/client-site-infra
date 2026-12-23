#!/usr/bin/env bash
# Nightly backup: dump every enabled site, archive its files, push off-box with
# restic, rotate old copies.
#
#   ./scripts/backup.sh              # real run (this is what cron calls)
#   DRY_RUN=1 ./scripts/backup.sh    # print the commands, touch nothing
#
# Exit codes: 0 all good, 1 at least one site failed, 2 backups are local only.
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

load_env "$ROOT/.env"

WORKDIR="${BACKUP_WORKDIR:-$ROOT/backups}"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
KEEP_DAILY="${BACKUP_KEEP_DAILY:-7}"
KEEP_WEEKLY="${BACKUP_KEEP_WEEKLY:-4}"
FILES_IMAGE="alpine:3.21"
failures=0
sites_done=0
skipped=0
offbox_ok=0

mkdir -p "$WORKDIR"
LOCK="$WORKDIR/.backup.lock"
exec 9>"$LOCK"
if ! flock -n 9; then
  die "another backup is already running (lock: $LOCK)"
fi

cleanup_partial() {
  if [ "${DRY_RUN:-0}" != "1" ] && [ -d "$WORKDIR/$STAMP" ]; then
    local produced
    produced="$(find "$WORKDIR/$STAMP" -name '*.gz' | wc -l)"
    if [ "$produced" -eq 0 ]; then
      rm -rf "$WORKDIR/$STAMP"
    fi
  fi
}
trap cleanup_partial EXIT

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
  else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

dump_database() {
  local name="$1" engine="$2" out="$3" rc=0
  case "$engine" in
    mariadb)
      site_compose "$name" exec -T db sh -c \
        'MYSQL_PWD="$MARIADB_PASSWORD" exec mariadb-dump --single-transaction --quick --routines --events -u "$MARIADB_USER" "$MARIADB_DATABASE"' \
        | gzip -9 > "$out" || rc=$?
      ;;
    postgres)
      site_compose "$name" exec -T db sh -c \
        'exec pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" --clean --if-exists' \
        | gzip -9 > "$out" || rc=$?
      ;;
    *) warn "unknown db_engine '$engine' for $name"; return 1 ;;
  esac
  if [ "$rc" -ne 0 ]; then
    warn "dump command failed for $name (exit $rc)"
    return 1
  fi
  # gzip writes a valid empty file even when the dump produced nothing; a real
  # dump is never smaller than a few hundred bytes.
  local size
  size="$(wc -c < "$out" | tr -d ' ')"
  [ "$size" -gt 200 ] || { warn "database dump for $name looks empty ($size bytes)"; return 1; }
}

archive_files() {
  local name="$1" volume="$2" out="$3"
  if [ -z "$volume" ]; then
    log "  no file volume for $name - skipping file archive"
    return 0
  fi
  run docker run --rm \
    -v "${name}_${volume}:/data:ro" \
    -v "$(dirname "$out"):/out" \
    "$FILES_IMAGE" tar czf "/out/$(basename "$out")" -C /data .
}

write_manifest() {
  local name="$1" dir="$2" engine="$3"
  python3 - "$name" "$dir" "$engine" "$STAMP" <<'PY'
import hashlib, json, os, sys
name, directory, engine, stamp = sys.argv[1:5]
files = []
for entry in sorted(os.listdir(directory)):
    path = os.path.join(directory, entry)
    if not os.path.isfile(path):
        continue
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    files.append({"name": entry, "bytes": os.path.getsize(path), "sha256": digest.hexdigest()})
manifest = {"site": name, "stamp": stamp, "db_engine": engine, "files": files}
with open(os.path.join(directory, "manifest.json"), "w", encoding="utf-8") as handle:
    json.dump(manifest, handle, indent=2)
    handle.write("\n")
PY
}

backup_one() {
  local name="$1"
  local engine volume dir
  if [ ! -f "$ROOT/sites/$name/docker-compose.yml" ]; then
    warn "sites/$name is in sites.yaml but not on this box - skipped"
    skipped=$((skipped + 1))
    return 0
  fi
  engine="$(site_field "$name" db_engine)"
  volume="$(site_field "$name" files_volume 2>/dev/null || true)"
  dir="$WORKDIR/$STAMP/$name"
  mkdir -p "$dir"
  log "backing up $name (engine: $engine)"

  if ! dump_database "$name" "$engine" "$dir/db.sql.gz"; then
    warn "database backup failed for $name"
    return 1
  fi
  if ! archive_files "$name" "$volume" "$dir/files.tar.gz"; then
    warn "file archive failed for $name"
    return 1
  fi
  write_manifest "$name" "$dir" "$engine"

  if [ -n "${RESTIC_REPOSITORY:-}" ]; then
    if restic backup "$dir" \
        --tag "site:$name" --tag "run:$STAMP" --tag automatic \
        --host "$(hostname -s)" --quiet; then
      log "  pushed $name off-box"
    else
      warn "restic push failed for $name"
      return 1
    fi
  fi
  return 0
}

if ! command -v docker >/dev/null 2>&1 && [ "${DRY_RUN:-0}" != "1" ]; then
  die "docker is not installed"
fi
if [ -n "${RESTIC_REPOSITORY:-}" ] && ! command -v restic >/dev/null 2>&1; then
  die "RESTIC_REPOSITORY is set but restic is not installed"
fi
if [ -z "${RESTIC_REPOSITORY:-}" ]; then
  warn "RESTIC_REPOSITORY is empty - backups will stay on this box"
fi

log "backup run $STAMP -> $WORKDIR/$STAMP"
for name in $(site_list); do
  sites_done=$((sites_done + 1))
  if backup_one "$name"; then
    :
  else
    failures=$((failures + 1))
  fi
done

# Off-box retention. restic forget is per repository, so one pass covers every site.
if [ -n "${RESTIC_REPOSITORY:-}" ]; then
  if run restic forget --keep-daily "$KEEP_DAILY" --keep-weekly "$KEEP_WEEKLY" --prune --quiet; then
    offbox_ok=1
  else
    warn "restic forget/prune failed"
  fi
fi

# Local copies are only a staging area; keep two runs worth for quick restores.
if [ "${DRY_RUN:-0}" != "1" ]; then
  find "$WORKDIR" -maxdepth 1 -type d -name '20*' -mtime +2 -exec rm -rf {} + 2>/dev/null || true
fi

log "summary: $sites_done sites, $failures failed, $skipped skipped, off-box: $([ "$offbox_ok" = 1 ] && echo ok || echo no)"

if [ "$failures" -eq 0 ] && [ "$offbox_ok" -eq 1 ] && [ "$skipped" -lt "$sites_done" ]; then
  if [ -n "${HEALTHCHECK_PING_URL:-}" ]; then
    curl -fsS -m 10 -o /dev/null "$HEALTHCHECK_PING_URL" \
      && log "dead-man's switch pinged" \
      || warn "dead-man's switch ping failed"
  fi
  log "backup finished cleanly"
  exit 0
fi

if [ "$failures" -gt 0 ]; then
  warn "backup finished with $failures failure(s) - see docs/runbook.md"
  exit 1
fi
warn "backup finished, but nothing left the box"
exit 2
