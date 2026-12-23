# stacks

Three compose files, one job each.

- `edge/` - the shared Caddy reverse proxy. One per server, started with `make edge`.
  It holds the certificates and the public ports; every site sits behind it.
- `sites/wordpress/` - reference stack: WordPress + MariaDB.
- `sites/node-postgres/` - reference stack: small Node app + Postgres.

The two site stacks are *sources*, not deployments. `scripts/new-site.sh` copies the one you
ask for into `sites/<name>/` and renders the domain into it. Editing a stack here changes what
the next site gets; it does not touch a site that is already running.

Both site stacks follow the same rules:

- the database is on an `internal: true` network and is never exposed to the edge,
- the app joins the shared `edge` network under the alias `<name>-app`, which is what the
  Caddy snippet proxies to,
- every container has a health check, a restart policy, a log size cap and a memory limit,
- images are pinned to a minor version, not `latest`.
