#!/usr/bin/env bash
# Static checks: shell syntax, YAML parses, compose files validate, no obvious
# secrets in tracked files. Runs in CI (.github/workflows/validate.yml) and locally.
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

status=0
say() { printf '%-8s %s\n' "$1" "$2"; }

# 1. Shell syntax.
for script in "$ROOT"/scripts/*.sh; do
  if bash -n "$script"; then say ok "bash -n $(basename "$script")"
  else say FAIL "bash -n $(basename "$script")"; status=1; fi
done

# 2. Every YAML file parses, and the registry is consistent.
if python3 - "$ROOT" <<'PY'
import glob, os, sys, yaml
root = sys.argv[1]
bad = 0
for path in glob.glob(os.path.join(root, "**", "*.yml"), recursive=True) + \
            glob.glob(os.path.join(root, "**", "*.yaml"), recursive=True):
    try:
        yaml.safe_load(open(path, encoding="utf-8"))
    except Exception as exc:
        print("invalid YAML:", path, exc)
        bad = 1
sys.exit(bad)
PY
then say ok "yaml parses"; else say FAIL "yaml parses"; status=1; fi

if python3 "$ROOT/scripts/sitelib.py" check >/dev/null; then say ok "sites.yaml"
else say FAIL "sites.yaml"; status=1; fi

# 3. Compose files validate against the schema (needs docker).
if command -v docker >/dev/null 2>&1; then
  if docker compose -f "$ROOT/stacks/edge/docker-compose.yml" config --quiet; then
    say ok "compose: edge"
  else say FAIL "compose: edge"; status=1; fi
else
  say skip "compose validation (docker not installed)"
fi

# 4. No real-looking secrets in tracked files.
if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
  leaks="$(git -C "$ROOT" grep -nEI '(BEGIN [A-Z ]*PRIVATE KEY|B2_ACCOUNT_KEY=[^[:space:]]+|RESTIC_PASSWORD=[^[:space:]]+)' -- \
    ':!*.example' ':!.github' ':!scripts/lint.sh' 2>/dev/null || true)"
  if [ -n "$leaks" ]; then
    printf '%s\n' "$leaks"
    say FAIL "possible secret in a tracked file"
    status=1
  else
    say ok "no obvious secrets"
  fi
fi

exit "$status"
