#!/usr/bin/env bash
# Copies to HashiCorp Vault the secrets that were created by hand in the
# cluster. It never prints a value nor overwrites a secret. Run it once.
# Needs: kubectl, jq, curl and a tunnel to HashiCorp Vault:
#   ssh -N -L 8200:192.168.1.15:8200 casa
set -euo pipefail

vault="${VAULT_ADDR:-http://127.0.0.1:8200}"
curl -fsS --max-time 5 "$vault/v1/sys/health" >/dev/null || { echo "HashiCorp Vault does not answer: open the tunnel first" >&2; exit 1; }
read -rsp "HashiCorp Vault token: " vault_token; echo
api() { curl -sS -H @<(echo "X-Vault-Token: $vault_token") "$@"; }

# store <namespace/secret> <key> <path in Vault> <property>
store() {
  local value current code
  value="$(kubectl get secret -n "${1%/*}" "${1#*/}" -o json | jq -er --arg k "$2" '.data[$k] | @base64d')"
  current="$(api "$vault/v1/k3s/data/$3" | jq -r --arg p "$4" '.data.data[$p] // empty')"
  if [ "$current" = "$value" ]; then echo "$3: already there"; return; fi
  # cas=0: only if the path does not exist
  code="$(V="$value" jq -n --arg p "$4" '{options:{cas:0},data:{($p):env.V}}' |
    api -o /dev/null -w '%{http_code}' -X POST --data @- "$vault/v1/k3s/data/$3")"
  [ "$code" = 200 ] || { echo "$3: not stored (HTTP $code). 403: the token has no permission. 400: it exists with another value" >&2; exit 1; }
  echo "$3: stored"
}
store networking/cloudflared-credentials token cloudflared token
store influxdb/influxdb-auth admin-password influxdb/auth admin_password
echo Done.
