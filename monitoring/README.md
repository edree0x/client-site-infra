# Monitoring

Uptime Kuma in a container, with its data on a named volume.

```bash
cd monitoring
docker compose -p monitoring up -d
ssh -L 3001:127.0.0.1:3001 root@server   # then open http://localhost:3001
```

The dashboard is bound to `127.0.0.1:3001` on purpose. If a public status page is wanted, add a
Caddy snippet on the edge (`status.example.com` proxying to `host.docker.internal:3001` or the
container name on a shared network) instead of publishing the port.

## First-run setup, once per instance

1. Create the admin account. Password in the password manager, not here.
2. **Notifications** - Telegram: create a bot with BotFather, send it a message, put the token and
   chat id in Settings -> Notifications. Email: SMTP settings of the mail host. Test both with the
   "Test" button; an untested alert channel is not an alert channel.
3. **Monitors** - generate the list from `sites.yaml` and paste it into
   Settings -> Import/Export -> Import:
   ```bash
   make monitors > /tmp/monitors.json
   ```
   That creates one homepage check and one certificate check per enabled site. Add a real-user path
   per site by hand where the homepage alone would not catch a broken site (a login page, a booking
   flow).
4. **Status page** (optional) - one page per client, or one private page for me. Public only if the
   client asked for it.

## What this does not cover

Uptime Kuma runs on the same box as the sites. If the box dies, the monitor dies with it and reports
nothing. Two things cover that gap:

- `scripts/check-sites.sh` from somewhere else - a laptop, a second box, CI - exits non-zero.
- `scripts/backup.sh` pings a dead-man's switch only when a run fully succeeds, so a dead box shows
  up as a missing ping.

## Disk check

Uptime Kuma cannot see the filesystem. Add a push monitor and feed it from cron:

```cron
*/5 * * * * root df --output=pcent / | tail -1 | tr -dc '0-9' | awk '{ if ($1 > 80) exit 1 }' && curl -fsS -m 10 https://uptime.example.com/api/push/XXXX >/dev/null
```
