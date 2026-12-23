#!/usr/bin/env bash
# Print the monitor list derived from sites.yaml, in the shape Uptime Kuma's
# "import monitors" dialog accepts. One HTTP monitor per site, one TLS-expiry
# monitor per site.
#
#   ./scripts/monitors.sh > /tmp/monitors.json
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
python3 - "$ROOT/sites.yaml" <<'PY'
import json, sys, yaml

data = yaml.safe_load(open(sys.argv[1], encoding="utf-8")) or {}
monitors = []
for site in data.get("sites", []):
    if str(site.get("enabled", True)).lower() not in ("1", "true", "yes", "on"):
        continue
    name, domain = site["name"], site["domain"]
    monitors.append({
        "name": "%s - homepage" % name,
        "type": "http",
        "url": "https://%s/" % domain,
        "method": "GET",
        "interval": 60,
        "retryInterval": 60,
        "maxretries": 3,
        "accepted_statuscodes": ["200-299", "300-399"],
        "timeout": 20,
        "description": "HTTP 200 on the homepage, checked from outside the box",
    })
    monitors.append({
        "name": "%s - certificate" % name,
        "type": "http",
        "url": "https://%s/" % domain,
        "method": "GET",
        "interval": 3600,
        "maxretries": 1,
        "accepted_statuscodes": ["200-399"],
        "description": "fails when the TLS certificate expires or stops validating",
    })
print(json.dumps(monitors, indent=2))
PY
