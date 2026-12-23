# client-site-infra

Infrastructure as code for the small client sites I host as a freelancer.

I run nine small sites for clients - mostly WordPress, a couple of small Node apps - on two VPS boxes.
For a long time that setup lived in my head: a container started here, a Caddy snippet pasted there,
a backup script I only ran when I remembered. This repo is that setup written down and made repeatable.

Everything here is templates and placeholders: no client names, no real domains, no credentials, no
customer data. `client-a.example.com` is as real as it gets.

## What it gives you

- **One compose stack per site** - app container, database, health checks, restart policy, log rotation.
- **One shared edge** - a single Caddy container that terminates TLS for every site and gets
  certificates automatically from Let's Encrypt.
- **Backups you can restore from** - a script that dumps the database and files, rotates old copies,
  and pushes them off the box; plus a documented restore procedure and a restore drill you can run
  any time.
- **Uptime monitoring** - Uptime Kuma with the check list kept in the repo, and a cron-friendly
  `check-sites.sh` that exits non-zero when a site is down.
- **A runbook** - site down, certificate expired, disk full, database corrupt, backup failed.
- **A deploy path from nothing** - `make new-site` scaffolds a site, `make deploy` brings it up and
  smoke-tests it.

## The stack

```mermaid
graph LR
  V[Visitor] -->|443| C["Caddy edge<br/>automatic TLS"]
  C --> A["client-a app<br/>wordpress"]
  C --> B["client-b app<br/>node"]
  A --> DA[(mariadb)]
  B --> DB[(postgres)]
  BK["backup.sh<br/>nightly cron"] -->|"dump + tar"| R[("restic repo<br/>off-box")]
  UK["Uptime Kuma"] -.->|"HTTP checks"| C
```

Each site is its own compose project (`sites/<name>/docker-compose.yml`) attached to two networks:

- `edge` - the shared external network the Caddy container also joins. Only the app container joins it;
  the database is never reachable from the edge.
- `<name>_internal` - a private, `internal: true` bridge between the app and its database.

The app container answers health checks inside its own container, so a broken app is caught by
`docker compose ps` and by the deploy script instead of by a client phone call.

## Layout

| Path | What it is |
| --- | --- |
| `sites.yaml` | The fleet: name, domain, stack, database engine for each site. Single source of truth. |
| `stacks/edge/` | Shared Caddy reverse proxy: Dockerfile-free compose file, `Caddyfile`, per-site snippets in `sites/`. |
| `stacks/sites/wordpress/` | Reference stack: WordPress + MariaDB. |
| `stacks/sites/node-postgres/` | Reference stack: small Node app + Postgres. |
| `templates/site/` | Files `new-site.sh` renders for a new site. |
| `scripts/` | `new-site.sh`, `deploy-site.sh`, `backup.sh`, `restore.sh`, `restore-drill.sh`, `check-sites.sh`, `sitelib.py`. |
| `monitoring/` | Uptime Kuma compose file, `monitors.yaml`, setup notes. |
| `docs/runbook.md` | What to do, in order, when something breaks. |
| `docs/backup-and-restore.md` | Backup design, retention, restore procedure, drill. |
| `docs/architecture.md` | Why it is built this way. |
| `scripts/lint.sh` | One command that checks the lot: `bash -n` on every script, YAML parses, every compose file validates, no secrets in tracked files. |

## Deploying a new site

Prerequisites on the server: Docker Engine with the compose plugin, `make`, `python3` with
`python3-yaml`, `restic`, `curl`, and DNS for the site already pointing at the box.

```bash
git clone https://github.com/edree0x/client-site-infra.git && cd client-site-infra
cp .env.example .env          # edge email, backup target, alert webhook
make edge                     # start the shared Caddy edge once per server

make new-site NAME=client-c DOMAIN=client-c.example.com STACK=wordpress
$EDITOR sites/client-c/.env   # generated passwords are already in there
make deploy NAME=client-c
```

`make new-site` copies `templates/site/`, renders the domain into the compose file and the Caddy
snippet, generates random database passwords, and adds the site to `sites.yaml`. It does not touch
anything running.

`make deploy` validates the env file, pulls images, starts the stack, waits for the app health check
to go green, reloads Caddy, and then fetches `https://<domain>/` and fails if it does not answer
with a 2xx or 3xx. If the smoke test fails it prints the last 50 log lines for the app container.

Removing a site is `make down NAME=client-c` followed by deleting `sites/client-c/` and its Caddy
snippet - deliberately manual, because removing a site deletes data.

## Backups

`scripts/backup.sh` runs nightly from cron. For every enabled site in `sites.yaml` it:

1. dumps the database with `mariadb-dump` or `pg_dump` inside the database container,
2. archives the app's upload volume,
3. writes a `manifest.json` with sizes and sha256 checksums,
4. pushes the whole thing to an off-box restic repository (Backblaze B2 or any S3-compatible bucket),
5. prunes with `restic forget --keep-daily 7 --keep-weekly 4`,
6. pings a dead-man's-switch URL only if every site succeeded.

A lock file stops overlapping runs, each site is backed up independently so one broken site does not
stop the rest, and the script exits non-zero if anything failed - which is what the cron mail and the
dead-man's switch are for.

Restore:

```bash
make restore NAME=client-a SNAPSHOT=latest     # restores db + files into the running stack
make drill   NAME=client-a                     # restores into a throwaway stack and verifies it
```

`make drill` is the part that matters. It restores the latest snapshot into a scratch compose project,
checks that the database answers a row count and that the upload volume is not empty, then tears the
scratch stack down and prints PASS or FAIL. A backup you have never restored is a hope, not a backup.
See `docs/backup-and-restore.md` for the step-by-step procedure and the drill log format.

## Monitoring

`monitoring/docker-compose.yml` runs Uptime Kuma with a persistent volume, bound to localhost only
and reached through the edge if you want a public status page. `monitoring/monitors.yaml` lists the
checks that should exist for each site (HTTP 200 on `/`, TLS expiry warning, keyword check on the
homepage) and `scripts/monitors.sh` prints the list in the shape of the Uptime Kuma import format so
the monitors can be recreated quickly after a rebuild. Notifications are Telegram and email, set up
once per instance; the setup steps are in `monitoring/README.md`.

`scripts/check-sites.sh` is the independent check: it curls every site in `sites.yaml` with a timeout
and exits non-zero if any is unhealthy. It is what CI and my own shell use; it does not depend on the
monitoring container being up.

## Runbook

`docs/runbook.md` covers, in order, with the exact commands:

- site down
- certificate expired or failing to renew
- disk full
- database corrupt
- backup failed

## What this demonstrates

- Turning manual server work into a repo someone else can read and run.
- Compose stacks that are boring on purpose: pinned images, health checks, restart policies, log
  rotation, resource limits, no database on the edge network.
- Backups treated as a restore problem, not a copy problem: retention, off-box storage, checksums,
  a drill that actually runs.
- Operational writing: a runbook with commands, not vague advice.
- Secrets kept out of git - `.env` files are ignored, only `*.example` files are committed.

## Honest notes

This codifies a real freelance setup, rewritten with placeholders. The sites it describes are real;
the names, domains and passwords in this repo are not. It is not a hosting product and it is not
multi-tenant: each site is a stack, each server is a box I know the name of. That is the right size
for nine sites and it would be the wrong size for nine hundred.

## License

MIT - see `LICENSE`.
