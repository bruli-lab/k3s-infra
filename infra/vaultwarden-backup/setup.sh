#!/usr/bin/env bash
# Creates the encryption key and the backup repository, and stores the secrets
# in HashiCorp Vault. Everything needed to restore stays in the given folder.
#   ./setup.sh ~/dev/personal_vault/secrets_plain/vaultwarden-backup
# Needs: stowmark, jq, curl and a tunnel to HashiCorp Vault:
#   ssh -N -L 8200:192.168.1.15:8200 casa
set -euo pipefail
umask 077

repo="${REPO:-s3://bru-li-vaultwarden-backup/vaultwarden}"
vault="${VAULT_ADDR:-http://127.0.0.1:8200}"
folder="${1:?Usage: setup.sh <folder for the secrets>}"
here="$(dirname "$(readlink -f "$0")")"

die() { echo "$*" >&2; exit 1; }
for c in stowmark jq curl; do command -v "$c" >/dev/null || die "$c is not installed"; done
curl -fsS --max-time 5 "$vault/v1/sys/health" >/dev/null || die "HashiCorp Vault does not answer: open the tunnel first"

read -rp  "AWS access key id: " AWS_ACCESS_KEY_ID
read -rsp "AWS secret access key: " AWS_SECRET_ACCESS_KEY; echo
read -rp  "healthchecks.io ping URL: " ping_url
read -rsp "HashiCorp Vault token: " vault_token; echo
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_REGION="${AWS_REGION:-eu-west-1}"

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

cat > "$folder/aws.env" <<EOF
export AWS_REGION=$AWS_REGION
export AWS_ACCESS_KEY_ID=$AWS_ACCESS_KEY_ID
export AWS_SECRET_ACCESS_KEY=$AWS_SECRET_ACCESS_KEY
export REPO=$repo
EOF
cp -f "$here/restore.sh" "$folder/"

# Secrets go through files and stdin so that they do not show up in the process list
AWS_SECRET="$AWS_SECRET_ACCESS_KEY" PING="$ping_url" jq -n --rawfile key "$key" \
  '{data:{AWS_ACCESS_KEY_ID:env.AWS_ACCESS_KEY_ID,AWS_SECRET_ACCESS_KEY:env.AWS_SECRET,PRIVATE_KEY:$key,PING_URL:env.PING}}' |
  curl -fsS -o /dev/null -H @<(echo "X-Vault-Token: $vault_token") -X POST --data @- \
    "$vault/v1/k3s/data/vaultwarden/backup"

echo "Done. Encrypt $folder now: without stowmark-private.pem the backups cannot be read."
