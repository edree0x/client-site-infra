# Why it is built this way

Nine small sites do not need Kubernetes, and they do not survive being run from memory either.
These are the decisions I made, and what I gave up for each.

## One compose project per site, not one big compose file

Each site is its own project (`sites/<name>/`), with its own `.env`, its own volumes and its own
lifecycle.

- A broken site is `make down NAME=that-site` and nothing else moves.
- A client leaving is a directory to delete, not a line to untangle from a shared file.
- `docker compose -p <name>` keeps the blast radius to one project: recreating a site cannot touch
  another site's containers.

The cost: nine `docker compose` invocations to do anything fleet-wide, which is what the scripts in
`scripts/` are for.

## One shared edge, not a proxy per site

A single Caddy container owns ports 80 and 443 and proxies to every site by container name.

- Certificates, HTTP/2 and HTTP/3, compression and security headers are configured once.
- Sites never bind a public port, so a stray `ports:` line cannot expose a database.
- Only the app container joins the `edge` network. The database sits on an `internal: true` bridge
  with no route off the host.

The cost: the edge is a shared dependency. If it dies, every site is down at once - which is why the
edge has a health check, a restart policy and its certificate volume backed up. It is one small
container with one config file; the failure modes are few and the runbook covers them.

Caddy rather than Traefik or nginx because automatic TLS with no per-site configuration file is the
entire point: a new site is a DNS record and one Caddyfile block that the scaffold script writes for
you.

## Health checks everywhere, and a deploy that refuses to lie

Every container has a health check that tests the thing the client cares about - the app answering a
real page, the database accepting connections - not just "the process started".

`deploy-site.sh` uses them: it starts the stack, waits for the app to report healthy, then fetches
`https://<domain>/` and fails if it does not get a 2xx or 3xx. A deploy that ends with an error is
better than a deploy that ends quietly with a broken site.

## Backups as a restore problem

`backup.sh` produces logical dumps and a file archive, pushes them to an encrypted off-box restic
repository, and rotates. That part is ordinary.

The design choice that matters is `restore-drill.sh`: a scheduled drill that restores the newest
snapshot into throwaway containers and fails loudly if the database has no tables. It runs on the
live server, uses the same engine image as production, and touches nothing that serves traffic.
Without the drill, "we have backups" is an opinion.

## Monitoring outside the box

Uptime Kuma runs on the same server, which is the wrong place for monitoring and the right place for
a freelancer's budget. So it is not the only check: `check-sites.sh` is a plain curl loop that runs
from anywhere - my laptop, a cron on another box, CI - and it exits non-zero. When the box itself is
the problem, something outside it has to notice, and that something is the dead-man's switch on the
backup and the external check.

## What I deliberately did not build

- **No orchestration.** Nine sites on two boxes: compose is the right level of abstraction and the
  one I can debug at 2am.
- **No CI/CD deploy pipeline.** Deploys are `make deploy` from a shell on the box. A pipeline would be
  more moving parts than the change rate justifies. `make lint` validates the repo instead.
- **No multi-tenancy.** No per-client users, no control panel, no billing. Each client is a site I
  know by name.
- **No secrets manager.** `.env` files with 600 permissions, values duplicated in a password manager.
  A vault is the next step if this ever grows past what one person can hold in their head.
