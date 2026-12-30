#!/usr/bin/env bash
# Creates the encryption key, the repository of the HashiCorp Vault backups and
# a Vault token that can only take snapshots, and stores the secrets in Vault.
# Everything needed to restore stays in the given folder.
#   ./setup-vault.sh ~/dev/personal_vault/secrets_plain/cluster-backup
# Needs: stowmark, jq, curl and a tunnel to HashiCorp Vault:
#   ssh -N -L 8200:192.168.1.15:8200 casa
set -euo pipefail
umask 077

repo="${REPO:-s3://bru-li-cluster-backup/vault}"
vault="${VAULT_ADDR:-http://127.0.0.1:8200}"
folder="${1:?Usage: setup-vault.sh <folder for the secrets>}"
here="$(dirname "$(readlink -f "$0")")"

die() { echo "$*" >&2; exit 1; }
for c in stowmark jq curl; do command -v "$c" >/dev/null || die "$c is not installed"; done
curl -fsS --max-time 5 "$vault/v1/sys/health" >/dev/null || die "HashiCorp Vault does not answer: open the tunnel first"

read -rp  "AWS access key id: " AWS_ACCESS_KEY_ID
read -rsp "AWS secret access key: " AWS_SECRET_ACCESS_KEY; echo
read -rp  "healthchecks.io ping URL: " ping_url
read -rsp "HashiCorp Vault admin token: " vault_token; echo
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_REGION="${AWS_REGION:-eu-west-1}"

# Secrets go through files and stdin so that they do not show up in the process list
api() { curl -fsS -H @<(echo "X-Vault-Token: $vault_token") "$@"; }
api -o /dev/null "$vault/v1/auth/token/lookup-self" || die "The Vault token is not valid"

mkdir -p "$folder"
key="$folder/stowmark-private.pem"
if [ ! -e "$key" ]; then
  # Stowmark names the files <fingerprint>-private.pem
  stowmark key generate --folder "$folder/new"
  mv "$folder"/new/*-public.pem "$folder/stowmark-public.pem"
  mv "$folder"/new/*-private.pem "$key"
  rmdir "$folder/new"
fi
# Running the script again keeps the key and the repository
if ! stowmark snapshot list --repo "$repo" --private-key "$key" >/dev/null 2>&1; then
  stowmark init --repo "$repo" --version 3 --compression zstd \
    --public-key "$folder/stowmark-public.pem" --object-lock 30d --object-lock-mode governance
fi

# The token does not depend on the admin token and lives while every backup renews it
jq -n '{policy:"path \"sys/storage/raft/snapshot\" { capabilities = [\"read\"] }"}' |
  api -o /dev/null -X PUT --data @- "$vault/v1/sys/policies/acl/raft-snapshot"
snapshot_token="$(jq -n '{policies:["raft-snapshot"],period:"720h",display_name:"cluster-backup"}' |
  api -X POST --data @- "$vault/v1/auth/token/create-orphan" | jq -er .auth.client_token)"

cat > "$folder/aws.env" <<ENV
export AWS_REGION=$AWS_REGION
export AWS_ACCESS_KEY_ID=$AWS_ACCESS_KEY_ID
export AWS_SECRET_ACCESS_KEY=$AWS_SECRET_ACCESS_KEY
export REPO=$repo
ENV
cp -f "$here/restore-vault.sh" "$folder/"

AWS_SECRET="$AWS_SECRET_ACCESS_KEY" PING="$ping_url" SNAP="$snapshot_token" jq -n --rawfile key "$key" \
  '{data:{AWS_ACCESS_KEY_ID:env.AWS_ACCESS_KEY_ID,AWS_SECRET_ACCESS_KEY:env.AWS_SECRET,PRIVATE_KEY:$key,PING_URL:env.PING,VAULT_TOKEN:env.SNAP}}' |
  api -o /dev/null -X POST --data @- "$vault/v1/k3s/data/vault/backup"

echo "Done. Encrypt $folder now, together with the Vault unseal keys: without them the backups cannot be opened."
