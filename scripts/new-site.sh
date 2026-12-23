#!/usr/bin/env bash
# Scaffold a new site from a reference stack. Touches nothing that is running.
#
#   ./scripts/new-site.sh client-c client-c.example.com wordpress
#
# Creates sites/<name>/, renders the domain in, generates database passwords,
# writes the Caddy snippet and adds the site to sites.yaml.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

name="${1:-}"; domain="${2:-}"; stack="${3:-wordpress}"
[ -n "$name" ] && [ -n "$domain" ] || die "usage: new-site.sh NAME DOMAIN [STACK]"

case "$name" in
  *[!a-z0-9-]*|'') die "name must be lowercase letters, digits and dashes" ;;
esac
case "$domain" in
  *.*) ;;
  *) die "domain must look like a hostname, e.g. client-c.example.com" ;;
esac

src="$ROOT/stacks/sites/$stack"
[ -d "$src" ] || die "no stack named '$stack' (have: $(ls "$ROOT/stacks/sites" | tr '\n' ' '))"
dest="$ROOT/sites/$name"
[ -e "$dest" ] && die "sites/$name already exists"
grep -q "name: $name$" "$ROOT/sites.yaml" && die "sites.yaml already has a site named $name"

require_cmd python3

case "$stack" in
  wordpress)     upstream_port=80;   db_name=wordpress; db_user=wordpress; files_volume=wp_data ;;
  node-postgres) upstream_port=3000; db_name=app;       db_user=app;       files_volume="" ;;
  *) die "unknown stack $stack" ;;
esac

log "scaffolding sites/$name from stacks/sites/$stack"
mkdir -p "$dest"
cp -R "$src/." "$dest/"
rm -f "$dest/.env.example"

# Render ${SITE_NAME} / ${SITE_DOMAIN} into the compose file, then stop using
# compose interpolation for them so the .env file stays the only source.
sed -i \
  -e "s|\${SITE_NAME}|$name|g" \
  -e "s|\${SITE_DOMAIN}|$domain|g" \
  "$dest/docker-compose.yml"

db_password="$(random_secret)"
db_root_password="$(random_secret)"
sed -e "s|__SITE_NAME__|$name|g" \
    -e "s|__SITE_DOMAIN__|$domain|g" \
    -e "s|__DB_NAME__|$db_name|g" \
    -e "s|__DB_USER__|$db_user|g" \
    -e "s|__DB_PASSWORD__|$db_password|g" \
    -e "s|__DB_ROOT_PASSWORD__|$db_root_password|g" \
    "$ROOT/templates/site/.env.tmpl" > "$dest/.env"
chmod 600 "$dest/.env"

sed -e "s|__SITE_NAME__|$name|g" \
    -e "s|__SITE_DOMAIN__|$domain|g" \
    -e "s|__UPSTREAM_PORT__|$upstream_port|g" \
    "$ROOT/templates/site/site.caddy.tmpl" > "$ROOT/stacks/edge/sites/$name.caddy"

cat >> "$ROOT/sites.yaml" <<YAML

  - name: $name
    domain: $domain
    stack: $stack
    db_engine: $( [ "$stack" = "wordpress" ] && echo mariadb || echo postgres )
    files_volume: "$files_volume"
    enabled: true
    notes: scaffolded by new-site.sh on $(date -u +%Y-%m-%d)
YAML

python3 "$SITELIB" check >/dev/null || die "sites.yaml is broken after adding $name"

cat <<NEXT

  sites/$name/ is ready. Next:

    make deploy NAME=$name

  The database passwords are in sites/$name/.env (mode 600, gitignored).
  Put a copy in your password store before the first deploy.
NEXT
