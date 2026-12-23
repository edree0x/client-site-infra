# Backups and restores

## What is backed up

Per enabled site in `sites.yaml`:

| Piece | How | Where it ends up |
| --- | --- | --- |
| Database | `mariadb-dump --single-transaction --quick --routines --events` or `pg_dump --clean --if-exists`, piped through `gzip -9` | `db.sql.gz` |
| Uploaded files | `tar czf` of the site's file volume, mounted read-only | `files.tar.gz` |
| Integrity | sha256 + size of every file, written by `backup.sh` | `manifest.json` |

One directory per site per run: `backups/<UTC stamp>/<site>/`.

Not backed up on purpose: container images (rebuildable), Caddy's certificates (re-issued in seconds),
the `.env` files (they hold credentials - they live in the password manager, not in a backup bucket),
and anything a client stores in a third-party service.

## Where it goes

1. **Local staging** - `backups/` on the box, kept for two days so a restore does not need a download.
2. **Off-box** - a restic repository (`RESTIC_REPOSITORY`), one snapshot per site per run, tagged
   `site:<name>` and `run:<stamp>`. Backblaze B2 in my setup; any S3-compatible or SFTP backend works.

The repository is encrypted with `RESTIC_PASSWORD` from `.env`. **Lose that password and the backups
are gone.** It is in the password manager, twice.

## Schedule and retention

```cron
# /etc/cron.d/client-site-infra
15 3 * * *  root  cd /opt/client-site-infra && ./scripts/backup.sh >> /var/log/client-site-infra/backup.log 2>&1
30 4 1 * *  root  cd /opt/client-site-infra && for s in $(python3 scripts/sitelib.py list); do ./scripts/restore-drill.sh "$s"; done >> /var/log/client-site-infra/drill.log 2>&1
```

- Nightly at 03:15 UTC, database dump plus file archive plus push.
- Retention: `restic forget --keep-daily 7 --keep-weekly 4 --prune` - a week of dailies and a month of
  weeklies, so roughly five weeks of history at every granularity that matters.
- A restore drill on the first of the month, per site.

**RPO** (how much data can be lost): up to 24 hours. **RTO** (how long a restore takes): 15-30 minutes
for these site sizes, most of it the download.

## Restore procedure

Restoring overwrites the live database and file volume of one site. Nothing else is touched.

1. **Confirm what you are restoring.** The newest snapshot is usually right, but not after a bad
   deploy that wrote garbage for a day:
   ```bash
   restic snapshots --tag site:client-a
   ```
2. **Prove it restores before you overwrite anything.**
   ```bash
   make drill NAME=client-a
   ```
   A `PASS` line means the snapshot opens, the dump loads into a real database container of the same
   engine, and the file archive extracts. A `FAIL` means stop and pick an older snapshot.
3. **Put the site into maintenance** so it stops writing while the database is replaced:
   `make down NAME=client-a`.
4. **Restore.**
   ```bash
   make restore NAME=client-a SNAPSHOT=latest          # or a short id from step 1
   ```
   The script pulls the snapshot to a temp directory, loads the dump into the site's database
   container, and extracts the file archive into the site's volume.
5. **Bring it back up and look at it.**
   ```bash
   make deploy NAME=client-a
   ```
   Then check real behaviour: log in, open the newest post, submit the contact form. A 200 on the
   homepage does not mean the database is the right one.
6. **Record it.** Note the snapshot id, what was lost and when you told the client. If the restore
   came from an older snapshot, say so in plain words.

## Restore drill

The drill is the whole point of this document. It runs the restore path against throwaway
infrastructure - a temporary database container and a temporary volume - so it can run on a live
server at any time.

```bash
$ make drill NAME=client-a
2026-12-01T04:30:02Z drill: client-a from snapshot 4f2a1c9
PASS client-a snapshot=4f2a1c9 tables=23 files=1841 db_bytes=4823911
```

What each field means:

- `PASS` / `FAIL` - did the database open with at least one table, and did the archive extract.
- `tables` - number of tables restored. Zero is a failure even if the dump was large.
- `files` - files extracted from the file volume. Zero is fine for a site with no uploads.
- `db_bytes` - compressed dump size, for spotting a suspiciously small backup.

Each run appends a CSV line to `drill/drill.log` (gitignored), so the history is visible:

```
2026-11-01T04:30:11Z,PASS,client-a,9c1f0ab,23,1841
2026-12-01T04:30:02Z,PASS,client-a,4f2a1c9,23,1841
```

## If the box is gone

1. Provision a new VPS, install Docker, `make`, `python3`, `python3-yaml`, `restic`.
2. Clone this repo, `cp .env.example .env`, put the real values in (password manager).
3. `make edge` - Caddy gets fresh certificates once DNS points at the new IP.
4. For each site: `make new-site NAME=... DOMAIN=... STACK=...` using the same names as before, so
   the volumes and tags line up, then `make restore NAME=...`.
5. `make check` when DNS has propagated.

The one thing that cannot be recovered from the bucket is the `.env` files, which is why they are in
the password manager and not only on the box.
