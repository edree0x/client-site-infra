#!/usr/bin/env bash
# Shared helpers. Sourced by every script here; never executed on its own.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SITELIB="$ROOT/scripts/sitelib.py"

log()  { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"; }
warn() { printf '%s WARN %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >&2; }
die()  { printf '%s ERROR %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >&2; exit 1; }

require_cmd() {
  for cmd in "$@"; do
    command -v "$cmd" >/dev/null 2>&1 || die "missing required command: $cmd"
  done
}

# Load the root .env without exporting anything the caller did not ask for.
# Values already set in the environment win, so `RESTIC_REPOSITORY=... make backup` works.
load_env() {
  local file="${1:-$ROOT/.env}"
  [ -f "$file" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      ''|'#'*) continue ;;
      *=*) ;;
      *) continue ;;
    esac
    local key="${line%%=*}"
    local value="${line#*=}"
    key="$(printf '%s' "$key" | tr -d '[:space:]')"
    case "$key" in
      ''|*[!A-Za-z0-9_]*) continue ;;
    esac
    if [ -z "${!key+x}" ]; then
      export "$key=$value"
    fi
  done < "$file"
}

site_field() { python3 "$SITELIB" get "$1" "$2"; }
site_list()  { python3 "$SITELIB" list; }

# Compose wrapper: always the same project name, file and env file.
site_compose() {
  local name="$1"; shift
  local dir="$ROOT/sites/$name"
  [ -f "$dir/docker-compose.yml" ] || die "no stack at sites/$name"
  [ -f "$dir/.env" ] || die "sites/$name/.env is missing - copy it from your password store"
  ( cd "$dir" && docker compose -p "$name" --env-file "$dir/.env" "$@" )
}

# Run a command, or print it when DRY_RUN=1. Used so the backup and restore
# scripts can be exercised without touching a real server.
run() {
  if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY_RUN: %s\n' "$*"
    return 0
  fi
  "$@"
}

random_secret() { openssl rand -hex 24; }
