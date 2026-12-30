#!/usr/bin/env bash
# Manages the access to InfluxDB. The values go to HashiCorp Vault and are
# never printed. Every step can be repeated.
#
#   access.sh create     one token per client, limited to the bucket
#   access.sh password   new password for the admin user
#   access.sh admin      new admin token; the old one is only deactivated
#   access.sh undo       activates again the deactivated admin tokens
#   access.sh delete     deletes the deactivated admin tokens (no way back)
#
# Needs: kubectl, jq, curl, openssl and a tunnel to HashiCorp Vault:
#   ssh -N -L 8200:192.168.1.15:8200 casa
set -euo pipefail

org=home
bucket=bonsai-data
# client:permissions
clients=(
  watersystem-data-pipeline:write
  watersystem-ml:read,write
  home-assistant:write
  grafana:read
)

die() { echo "$*" >&2; exit 1; }
case "${1:-}" in create|password|admin|undo|delete) ;; *) sed -n '2,12p' "$0" | cut -c3-; exit 1 ;; esac

vault="${VAULT_ADDR:-http://127.0.0.1:8200}"
curl -fsS --max-time 5 "$vault/v1/sys/health" >/dev/null || die "HashiCorp Vault does not answer: open the tunnel first"
read -rsp "HashiCorp Vault token: " vault_token; echo

influx="${INFLUX_ADDR:-}"
if [ -z "$influx" ]; then
  influx=http://127.0.0.1:18086
  kubectl port-forward -n influxdb svc/influxdb-influxdb2 18086:80 >/dev/null &
  trap 'kill %1 2>/dev/null || true' EXIT
fi
for _ in $(seq 20); do curl -fs --max-time 2 "$influx/health" >/dev/null && break; sleep 0.5; done
curl -fsS --max-time 2 "$influx/health" >/dev/null || die "InfluxDB does not answer"

v() { curl -sS --fail-with-body -H @<(echo "X-Vault-Token: $vault_token") "$@"; }
i() { curl -sS --fail-with-body -H @<(echo "Authorization: Token $admin") -H 'Content-Type: application/json' "$@"; }

# get <path> <property>: empty if it does not exist
get() {
  local out code
  out="$(curl -sS -w '\n%{http_code}' -H @<(echo "X-Vault-Token: $vault_token") "$vault/v1/k3s/data/$1")"
  code="${out##*$'\n'}"
  case "$code" in
    200) jq -r --arg p "$2" '.data.data[$p] // empty' <<<"${out%$'\n'*}" ;;
    404) ;;
    *) die "$1: HashiCorp Vault answers HTTP $code (403: the token has no permission)" ;;
  esac
}
# put <path> <property>: reads the value from stdin, keeps the other properties
put() {
  local value out code data version
  value="$(cat)"; [ -n "$value" ] || die "$1: empty value"
  out="$(curl -sS -w '\n%{http_code}' -H @<(echo "X-Vault-Token: $vault_token") "$vault/v1/k3s/data/$1")"
  code="${out##*$'\n'}"
  case "$code" in
    200) data="$(jq -c .data.data <<<"${out%$'\n'*}")"; version="$(jq .data.metadata.version <<<"${out%$'\n'*}")" ;;
    404) data='{}'; version="$(jq '.data.metadata.version // 0' <<<"${out%$'\n'*}")" ;;
    *) die "$1: HashiCorp Vault answers HTTP $code" ;;
  esac
  V="$value" D="$data" jq -n --arg p "$2" --argjson c "$version" \
    '{options:{cas:$c},data:((env.D|fromjson // {})+{($p):env.V})}' |
    v -o /dev/null -X POST --data @- "$vault/v1/k3s/data/$1"
}

admin="$(get influxdb/bonsai token)"
[ -n "$admin" ] || die "influxdb/bonsai has no token"
i -o /dev/null "$influx/api/v2/authorizations" || die "InfluxDB does not accept the admin token of HashiCorp Vault"
org_id="$(i "$influx/api/v2/orgs?org=$org" | jq -er '.orgs[0].id')"
auths() { i "$influx/api/v2/authorizations"; }
own_id="$(auths | T="$admin" jq -er '.authorizations[] | select(.token==env.T).id')"
# the admin tokens are the ones that can write authorizations
old_admins() { auths | jq -r --arg s "$1" --arg own "$own_id" '.authorizations[]
  | select(.id!=$own and .status==$s and any(.permissions[]; .action=="write" and .resource.type=="authorizations")).id'; }

create() {
  local bucket_id entry name token out id
  bucket_id="$(i "$influx/api/v2/buckets?name=$bucket&orgID=$org_id" | jq -er '.buckets[0].id')"
  for entry in "${clients[@]}"; do
    name="${entry%%:*}"
    token="$(get "influxdb/$name" token)"
    if [ -n "$token" ] && auths | T="$token" jq -e 'any(.authorizations[]; .token==env.T and .status=="active")' >/dev/null; then
      echo "$name: already there"; continue
    fi
    out="$(jq -n --arg o "$org_id" --arg b "$bucket_id" --arg n "$name" --arg a "${entry#*:}" \
      '{orgID:$o,description:$n,permissions:[$a|split(",")[]|{action:.,resource:{type:"buckets",id:$b,orgID:$o}}]}' |
      i -X POST --data @- "$influx/api/v2/authorizations")"
    id="$(jq -er .id <<<"$out")"
    if ! jq -er .token <<<"$out" | put "influxdb/$name" token; then
      i -X DELETE "$influx/api/v2/authorizations/$id"
      die "$name: not stored in HashiCorp Vault; its token was removed"
    fi
    echo "$name: created (${entry#*:})"
  done
}

password() {
  local user_id new
  user_id="$(i "$influx/api/v2/users?name=admin" | jq -er '.users[0].id')"
  new="$(openssl rand -base64 33 | tr '+/' '-_')"
  # first HashiCorp Vault: if the next call fails, repeating the step fixes it
  put influxdb/auth admin_password <<<"$new"
  V="$new" jq -n '{password:env.V}' | i -X POST --data @- "$influx/api/v2/users/$user_id/password"
  curl -fsS -o /dev/null -X POST -K <(printf 'user = "admin:%s"\n' "$new") "$influx/api/v2/signin" || die "The new password does not work"
  echo "admin password: changed and checked"
}

admin() {
  local out new old
  # a new one only if there is no other: repeating the step does not add more
  if [ -z "$(old_admins inactive)" ]; then
    out="$(auths | jq --arg own "$own_id" --arg o "$org_id" '.authorizations[] | select(.id==$own)
      | {orgID:$o,description:"admin (HashiCorp Vault)",permissions}' |
      i -X POST --data @- "$influx/api/v2/authorizations")"
    new="$(jq -er .token <<<"$out")"
    if ! put influxdb/bonsai token <<<"$new"; then
      i -X DELETE "$influx/api/v2/authorizations/$(jq -r .id <<<"$out")"
      die "Not stored in HashiCorp Vault; the new token was removed"
    fi
    admin="$new"; own_id="$(jq -r .id <<<"$out")"
    echo "admin token: created and stored"
  fi
  for old in $(old_admins active); do
    i -o /dev/null -X PATCH --data '{"status":"inactive"}' "$influx/api/v2/authorizations/$old"
    echo "old admin token $old: deactivated"
  done
}

undo() {
  local old
  for old in $(old_admins inactive); do
    i -o /dev/null -X PATCH --data '{"status":"active"}' "$influx/api/v2/authorizations/$old"
    echo "old admin token $old: active again"
  done
}

delete() {
  local old answer
  for old in $(old_admins inactive); do
    read -rp "Delete the deactivated admin token $old? It cannot be undone (yes/no): " answer
    [ "$answer" = yes ] || { echo "not deleted"; continue; }
    i -X DELETE "$influx/api/v2/authorizations/$old"
    echo "old admin token $old: deleted"
  done
}

"$1"
echo Done.
