#!/usr/bin/env bash
# Stores in HashiCorp Vault the current password of the Grafana admin user,
# after checking that Grafana accepts it. It is never printed. Run it again
# after changing the password in Grafana.
# Needs: kubectl, jq, curl and a tunnel to HashiCorp Vault:
#   ssh -N -L 8200:192.168.1.15:8200 casa
# If the password is lost, set a new one first:
#   kubectl exec -it -n monitoring deploy/grafana -c grafana -- \
#     sh -c 'read -rs P; printf %s "$P" | grafana cli admin reset-admin-password --password-from-stdin'
set -euo pipefail

die() { echo "$*" >&2; exit 1; }
vault="${VAULT_ADDR:-http://127.0.0.1:8200}"
curl -fsS --max-time 5 "$vault/v1/sys/health" >/dev/null || die "HashiCorp Vault does not answer: open the tunnel first"

grafana="${GRAFANA_ADDR:-}"
if [ -z "$grafana" ]; then
  grafana=http://127.0.0.1:13000
  kubectl port-forward -n monitoring svc/grafana 13000:80 >/dev/null &
  trap 'kill %1 2>/dev/null || true' EXIT
fi
for _ in $(seq 20); do curl -fs --max-time 2 "$grafana/api/health" >/dev/null && break; sleep 0.5; done
curl -fsS --max-time 2 "$grafana/api/health" >/dev/null || die "Grafana does not answer"

read -rsp "Current password of the Grafana admin user: " password; echo
[ -n "$password" ] || die "Empty password"
code="$(curl -sS -o /dev/null -w '%{http_code}' \
  -H @<(printf 'Authorization: Basic %s\n' "$(printf 'admin:%s' "$password" | base64 -w0)") "$grafana/api/org")"
[ "$code" = 200 ] || die "Grafana does not accept it (HTTP $code). Nothing was stored"

read -rsp "HashiCorp Vault token: " vault_token; echo
code="$(P="$password" jq -n '{data:{admin_password:env.P}}' |
  curl -sS -o /dev/null -w '%{http_code}' -H @<(echo "X-Vault-Token: $vault_token") \
    -X POST --data @- "$vault/v1/k3s/data/grafana/auth")"
[ "$code" = 200 ] || die "Not stored (HTTP $code). 403: the token has no permission"
echo "Stored in k3s/grafana/auth"
