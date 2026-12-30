#!/usr/bin/env bash
# Stores the credentials of the Longhorn backups in HashiCorp Vault and in the
# given folder.
#   ./setup-longhorn.sh ~/dev/personal_vault/secrets_plain/cluster-backup
# Needs: jq, curl and a tunnel to HashiCorp Vault:
#   ssh -N -L 8200:192.168.1.15:8200 casa
set -euo pipefail
umask 077

vault="${VAULT_ADDR:-http://127.0.0.1:8200}"
folder="${1:?Usage: setup-longhorn.sh <folder for the secrets>}"
curl -fsS --max-time 5 "$vault/v1/sys/health" >/dev/null || { echo "HashiCorp Vault does not answer: open the tunnel first" >&2; exit 1; }

read -rp  "AWS access key id: " id
read -rsp "AWS secret access key: " secret; echo
read -rp  "healthchecks.io ping URL: " ping_url
read -rsp "HashiCorp Vault token: " vault_token; echo

mkdir -p "$folder"
cat > "$folder/longhorn.env" <<ENV
AWS_ACCESS_KEY_ID=$id
AWS_SECRET_ACCESS_KEY=$secret
ENV
# Secrets go through files and stdin so that they do not show up in the process list
ID="$id" SECRET="$secret" PING="$ping_url" jq -n \
  '{data:{AWS_ACCESS_KEY_ID:env.ID,AWS_SECRET_ACCESS_KEY:env.SECRET,PING_URL:env.PING}}' |
  curl -fsS -o /dev/null -H @<(echo "X-Vault-Token: $vault_token") -X POST --data @- "$vault/v1/k3s/data/longhorn/backup"
echo "Done. Encrypt $folder now."
