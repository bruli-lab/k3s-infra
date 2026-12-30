#!/usr/bin/env bash
# Creates the repository of the PostgreSQL backups with the key and the AWS
# credentials that setup-vault.sh left in the given folder, and stores the
# secrets in HashiCorp Vault.
#   ./setup-postgres.sh ~/dev/personal_vault/secrets_plain/cluster-backup
# Needs: stowmark, jq, curl and a tunnel to HashiCorp Vault:
#   ssh -N -L 8200:192.168.1.15:8200 casa
set -euo pipefail
umask 077

vault="${VAULT_ADDR:-http://127.0.0.1:8200}"
folder="${1:?Usage: setup-postgres.sh <folder with the secrets of setup-vault.sh>}"
here="$(dirname "$(readlink -f "$0")")"
key="$folder/stowmark-private.pem"

die() { echo "$*" >&2; exit 1; }
for c in stowmark jq curl; do command -v "$c" >/dev/null || die "$c is not installed"; done
[ -s "$key" ] && [ -s "$folder/aws.env" ] || die "$folder has no key or credentials: is personal_vault open?"
curl -fsS --max-time 5 "$vault/v1/sys/health" >/dev/null || die "HashiCorp Vault does not answer: open the tunnel first"
# shellcheck source=/dev/null
. "$folder/aws.env"
repo="${REPO%/*}/postgres"

read -rp  "healthchecks.io ping URL: " ping_url
read -rsp "HashiCorp Vault token: " vault_token; echo

# Running the script again keeps the repository
if ! stowmark snapshot list --repo "$repo" --private-key "$key" >/dev/null 2>&1; then
  stowmark init --repo "$repo" --version 3 --compression zstd \
    --public-key "$folder/stowmark-public.pem" --object-lock 30d --object-lock-mode governance
fi
cp -f "$here/restore-postgres.sh" "$folder/"

# Secrets go through files and stdin so that they do not show up in the process list
PING="$ping_url" jq -n --rawfile key "$key" \
  '{data:{AWS_ACCESS_KEY_ID:env.AWS_ACCESS_KEY_ID,AWS_SECRET_ACCESS_KEY:env.AWS_SECRET_ACCESS_KEY,PRIVATE_KEY:$key,PING_URL:env.PING}}' |
  curl -fsS -o /dev/null -H @<(echo "X-Vault-Token: $vault_token") -X POST --data @- "$vault/v1/k3s/data/postgres/backup"

echo "Done. Encrypt $folder now."
