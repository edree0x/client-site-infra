# Runbook

Five things go wrong on a small hosting setup. This is what I do, in order, with the commands.
Everything assumes you are in the repo root on the server.

Start every incident the same way:

```bash
make check                 # is it one site or all of them?
docker ps --format '{{.Names}}\t{{.Status}}' | sort
docker system df           # disk, images, volumes
```

`make check` answers "is this me or is this the site" before you touch anything.

---

## 1. Site down

**Symptom:** the client says the site is not loading, or `make check` reports DOWN.

1. Is it DNS? `dig +short client-a.example.com` - it must return the server's IP. Wrong or empty
   answer: the problem is at the registrar, not here.
2. Is it the edge? `curl -sS -o /dev/null -w '%{http_code}\n' https://client-a.example.com/` and
   `docker logs --tail=50 edge-caddy-1`.
   - `502`/`504` means Caddy is fine and the app is not: go to step 3.
   - Connection refused or a timeout means Caddy is not listening: `docker compose -p edge up -d`.
3. Is the app container up and healthy?
   ```bash
   cd sites/client-a && docker compose -p client-a ps
   docker compose -p client-a logs --tail=100 app
   ```
   - `Restarting` in a loop: the app is crashing on boot. Read the log line before the restart.
   - `unhealthy`: the health check is failing while the process runs. `docker exec -it <app> sh`
     and curl the health path from inside.
4. Is the database up? `docker compose -p client-a ps db`. If the db is unhealthy, the app will
   usually be up but answering 500s.
5. Fix and redeploy: `make deploy NAME=client-a`. That path re-checks health and the public URL and
   is safer than `docker start`.
6. If it still fails, restore: `make drill NAME=client-a` first to prove the backup is good, then
   `make restore NAME=client-a`. See `docs/backup-and-restore.md`.

**Do not** delete volumes to "start clean" during an incident. That deletes the client's data.

---

## 2. Certificate expired or not renewing

**Symptom:** browser warning, `curl` fails with a TLS error, `make check` shows `cert: -1 d`.

```bash
docker logs --tail=200 edge-caddy-1 2>&1 | grep -i -E 'acme|tls|certificate'
```

1. Check the site actually resolves to this box: `dig +short client-a.example.com`. Caddy cannot get
   a certificate for a name that points elsewhere, and Let's Encrypt rate-limits failed attempts.
2. Check port 80 is reachable from outside. The HTTP-01 challenge needs it:
   `curl -I http://client-a.example.com/.well-known/acme-challenge/test`.
   A firewall change is the usual cause.
3. Force a reload after fixing DNS or the firewall:
   ```bash
   docker exec edge-caddy-1 caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile
   ```
   Renewal happens automatically; Caddy retries on its own schedule, so a fixed cause clears within
   a few hours.
4. If you are rate-limited, switch to the staging CA in `stacks/edge/Caddyfile` temporarily, confirm
   the flow works, then switch back. Never leave staging on: browsers will reject the certificate.
5. Certificates live in the `edge_caddy_data` volume. Losing that volume means every site re-issues;
   it is included in the backup list for that reason.

---

## 3. Disk full

**Symptom:** containers restart, writes fail, the database goes read-only.

```bash
df -h /
docker system df
du -sh /var/lib/docker/volumes/* | sort -h | tail
```

1. Free space immediately, in this order (least destructive first):
   ```bash
   docker image prune -af          # unused images
   docker builder prune -af        # build cache
   journalctl --vacuum-time=7d     # logs
   find /var/log -type f -name '*.gz' -mtime +14 -delete
   ```
2. Check the backups: `du -sh backups/* | sort -h | tail`. Old local runs are staging only - once
   `restic snapshots` shows them off-box, they can go.
3. Check container logs are capped. Every service in this repo has `max-size` set; if you added one
   by hand without it, add it now.
4. If a database volume is the biggest thing, that is a data conversation, not a cleanup: talk to the
   client before archiving anything.
5. After freeing space, `docker compose -p client-a up -d` to bring back anything that died, then
   `make check`.

**Prevent it:** the alert to watch is disk above 80%. Set it in Uptime Kuma as a push monitor fed by
a five-minute cron entry running `df --output=pcent / | tail -1`.

---

## 4. Database corrupt

**Symptom:** the app answers 500s, the database log shows InnoDB or Postgres errors, `mariadb-check`
or `pg_dump` fails.

1. Stop the app so it cannot write over the evidence: `make down NAME=client-a`.
2. Copy the broken data directory aside before anything else:
   ```bash
   docker run --rm -v client-a_db_data:/data -v "$PWD":/out alpine:3.21 \
     tar czf /out/client-a-db-broken-$(date -u +%Y%m%dT%H%M%SZ).tar.gz -C /data .
   ```
3. For MariaDB, try a repair on a copy first: `docker run --rm -it -v client-a_db_data:/var/lib/mysql mariadb:11.4 mariadb-check --all-databases --auto-repair`.
4. If repair fails or the engine will not start, restore the newest good snapshot:
   `make drill NAME=client-a` (proves the snapshot restores), then `make restore NAME=client-a`.
5. `make deploy NAME=client-a`, then verify real pages, not just a 200: log in, open the newest
   content, submit the contact form.
6. Tell the client what was lost and when the last good backup was. That number comes from
   `restic snapshots --tag site:client-a`, not from memory.

---

## 5. Backup failed

**Symptom:** cron mail, the dead-man's switch fires, or `backup.sh` exits non-zero.

```bash
tail -100 /var/log/client-site-infra/backup.log
RESTIC_REPOSITORY=... restic snapshots --tag site:client-a | tail -5
```

Work through it in this order:

1. **Local disk full** - see scenario 3. The dump needs roughly the size of the database free.
2. **restic cannot reach the bucket** - credentials or network. `restic check` tells you if the repo
   itself is fine. A wrong `B2_ACCOUNT_KEY` after a rotation is the usual cause.
3. **A single site failed** - the script backs up each site independently and exits 1 with the
   failing site named. Dump that site by hand to see the real error:
   ```bash
   docker compose -p client-a exec -T db sh -c \
     'MYSQL_PWD="$MARIADB_PASSWORD" exec mariadb-dump --single-transaction -u "$MARIADB_USER" "$MARIADB_DATABASE"' \
     | gzip -9 > /tmp/client-a.sql.gz
   ```
4. **The dump is tiny** - the script fails a dump under 200 bytes on purpose. Check the database is
   actually up and the credentials in `sites/<name>/.env` still match the container.
5. **Nothing has left the box for more than 24h**: treat the backups as broken, run
   `make drill NAME=<site>` for each site. If the drill fails, the newest snapshot is not restorable
   and the previous one is the one to trust.

The dead-man's switch is deliberately dumb: `backup.sh` pings it only when every site succeeded and
the off-box push worked. Silence means something is wrong.
