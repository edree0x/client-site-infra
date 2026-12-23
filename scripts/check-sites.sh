#!/usr/bin/env bash
# Independent uptime check. Reads sites.yaml, or checks the URLs you pass in.
#
#   ./scripts/check-sites.sh                       # every enabled site
#   ./scripts/check-sites.sh https://example.com/  # ad-hoc
#
# Exit 0 when every URL answers 2xx/3xx within the timeout, 1 otherwise.
# Deliberately does not depend on the monitoring container: if the whole box is
# sick, this still runs from a laptop or from CI.
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

timeout="${CHECK_TIMEOUT:-15}"
failures=0
checked=0

check_one() {
  local label="$1" url="$2" code time cert_days
  read -r code time <<<"$(curl -sS -o /dev/null --max-time "$timeout" \
    -w '%{http_code} %{time_total}' "$url" 2>/dev/null || echo "000 0")"
  cert_days="-"
  case "$url" in
    https://*)
      if command -v openssl >/dev/null 2>&1; then
        local host
        host="$(printf '%s' "$url" | sed -e 's|https://||' -e 's|/.*||' -e 's|:.*||')"
        local end
        end="$(printf '' | openssl s_client -servername "$host" -connect "$host:443" 2>/dev/null \
          | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2 || true)"
        if [ -n "${end:-}" ]; then
          cert_days="$(( ( $(date -d "$end" +%s) - $(date +%s) ) / 86400 ))"
        fi
      fi
      ;;
  esac
  checked=$((checked + 1))
  case "$code" in
    2*|3*)
      printf 'OK   %-22s %-40s %s  %ss  cert:%s d\n' "$label" "$url" "$code" "$time" "$cert_days"
      if [ "$cert_days" != "-" ] && [ "$cert_days" -lt 14 ]; then
        warn "certificate for $label expires in $cert_days days"
      fi
      ;;
    *)
      printf 'DOWN %-22s %-40s %s\n' "$label" "$url" "${code:-000}"
      failures=$((failures + 1))
      ;;
  esac
}

if [ "$#" -gt 0 ]; then
  for url in "$@"; do
    check_one "$(printf '%s' "$url" | sed -e 's|https\?://||' -e 's|/.*||')" "$url"
  done
else
  for name in $(site_list); do
    check_one "$name" "https://$(site_field "$name" domain)/"
  done
fi

printf '\n%d checked, %d down\n' "$checked" "$failures"
if [ "$failures" -gt 0 ]; then
  if [ -n "${ALERT_WEBHOOK_URL:-}" ]; then
    curl -fsS -m 10 -X POST -H 'content-type: application/json' \
      -d "{\"text\":\"$failures of $checked sites down\"}" "$ALERT_WEBHOOK_URL" >/dev/null 2>&1 || true
  fi
  exit 1
fi
