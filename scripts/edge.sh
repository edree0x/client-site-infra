#!/usr/bin/env bash
# Start or update the shared Caddy edge. Safe to re-run; Caddy reloads in place.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

require_cmd docker
load_env "$ROOT/.env"
[ -n "${ACME_EMAIL:-}" ] || die "ACME_EMAIL is empty - set it in .env (cp .env.example .env)"

mkdir -p "$ROOT/stacks/edge/sites"
printf 'ACME_EMAIL=%s\n' "$ACME_EMAIL" > "$ROOT/stacks/edge/.env"
chmod 600 "$ROOT/stacks/edge/.env"

cd "$ROOT/stacks/edge"
docker compose -p edge up -d
log "edge is up; snippets in stacks/edge/sites/ are loaded on start and on every deploy"
