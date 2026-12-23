#!/usr/bin/env bash
# Deploy one site: validate, build/pull, start, wait for healthy, reload Caddy,
# then prove it answers on its public URL.
#
#   ./scripts/deploy-site.sh client-a
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

name="${1:-}"
[ -n "$name" ] || die "usage: deploy-site.sh NAME"
require_cmd docker curl

domain="$(site_field "$name" domain)"
log "deploying $name ($domain)"

# 1. Fail before touching anything if the compose file or env file is wrong.
site_compose "$name" config --quiet || die "compose config is invalid for $name"

# 2. Build locally if the stack has a build context, pull otherwise.
if grep -qE '^[[:space:]]+build:' "$ROOT/sites/$name/docker-compose.yml"; then
  site_compose "$name" build
else
  site_compose "$name" pull --quiet --ignore-pull-failures || warn "pull had failures, continuing with local images"
fi

# 3. Start or replace containers. Volumes are untouched.
site_compose "$name" up -d --remove-orphans

# 4. Wait for the app health check instead of guessing with sleep.
container="$(site_compose "$name" ps -q app)"
[ -n "$container" ] || die "no app container for $name after up"
status=""
for _ in $(seq 1 60); do
  status="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$container")"
  case "$status" in
    healthy|running) break ;;
    unhealthy) break ;;
    *) sleep 2 ;;
  esac
done
if [ "$status" != "healthy" ] && [ "$status" != "running" ]; then
  warn "app is $status - last 50 log lines:"
  site_compose "$name" logs --tail=50 app >&2 || true
  die "deploy failed health check for $name"
fi
log "app health: $status"

# 5. Pick up the site's Caddy snippet without dropping other sites.
caddy="$(docker ps -q -f label=com.docker.compose.project=edge -f label=com.docker.compose.service=caddy || true)"
if [ -n "$caddy" ]; then
  docker exec "$caddy" caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile \
    || warn "caddy reload failed - check 'docker logs $caddy'"
  log "edge reloaded"
else
  warn "edge container not found - run 'make edge' so $domain gets a certificate"
fi

# 6. Smoke test from outside. A 2xx or 3xx means TLS, routing and the app agree.
code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 20 "https://$domain/" || true)"
case "$code" in
  2*|3*) log "smoke test: https://$domain/ -> $code" ;;
  *)
    warn "smoke test failed: https://$domain/ -> ${code:-no response}"
    site_compose "$name" logs --tail=50 app >&2 || true
    die "deploy finished but the site does not answer"
    ;;
esac

log "done: $name is live"
