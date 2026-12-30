#!/usr/bin/env bash
# Restores the latest HashiCorp Vault backup into a throwaway container without
# network, using only the files next to this script.
#   ./restore-vault.sh <empty folder> [snapshot id]
# Asks for the original unseal keys and a Vault token, and lists the names (not
# the values) of the secrets found.
set -euo pipefail
umask 077

here="$(dirname "$(readlink -f "$0")")"
dest="${1:?Usage: restore-vault.sh <empty folder> [snapshot id]}"
name=vault-restore-test
image="${VAULT_IMAGE:-hashicorp/vault:1.16.2}"
# shellcheck source=/dev/null
. "$here/aws.env"

die() { echo "$*" >&2; exit 1; }
command -v stowmark >/dev/null || die "Install stowmark first: https://github.com/bruli-lab/stowmark/releases"
for c in docker jq; do command -v "$c" >/dev/null || die "$c is not installed"; done
docker container inspect "$name" >/dev/null 2>&1 && die "Remove the previous test first: docker rm -fv $name"

mkdir -p "$dest"
[ -z "$(ls -A "$dest")" ] || die "$dest is not empty"
key="$here/stowmark-private.pem"
id="${2:-$(stowmark snapshot list --json --repo "$REPO" --private-key "$key" 2>/dev/null |
  sed -n 's/.*"id": "\([^"]*\)".*/\1/p' | sort | tail -1)}"
[ -n "$id" ] || die "No backups found"
stowmark snapshot restore --id "$id" --repo "$REPO" --private-key "$key" --destination "$dest" --no-progress
[ -s "$dest/vault.snap" ] || die "The backup has no Vault snapshot"

config='{"storage":{"raft":{"path":"/vault/file","node_id":"restore"}},"listener":{"tcp":{"address":"127.0.0.1:8200","tls_disable":true}},"api_addr":"http://127.0.0.1:8200","cluster_addr":"http://127.0.0.1:8201","disable_mlock":true}'
docker run -d --name "$name" --network none -e SKIP_SETCAP=1 -e "VAULT_LOCAL_CONFIG=$config" \
  -e VAULT_ADDR=http://127.0.0.1:8200 "$image" server >/dev/null
v() { docker exec "$name" vault "$@" </dev/null; }
# Tokens and keys go through stdin so that they do not show up in the process list
vt() { printf '%s\n' "$token" | docker exec -i "$name" sh -c 'read -r VAULT_TOKEN; export VAULT_TOKEN; exec vault "$@"' _ "$@"; }
unseal() { printf '%s' "$1" | docker exec -i "$name" sh -c 'k=$(cat); printf "{\"key\":\"%s\"}" "$k" | vault write -format=json sys/unseal -' >/dev/null; }
progress() { v status -format=json 2>/dev/null | jq -r '"\(.progress + 1) of \(.t)"' || true; }
sealed() { v status -format=json 2>/dev/null | jq -r .sealed; }

for _ in $(seq 30); do [ -n "$(sealed || true)" ] && break; sleep 1; done
init="$(v operator init -key-shares=1 -key-threshold=1 -format=json)"
unseal "$(jq -r '.unseal_keys_b64[0]' <<<"$init")"
token="$(jq -r .root_token <<<"$init")"
for _ in $(seq 30); do vt token lookup >/dev/null 2>&1 && break; sleep 1; done
docker cp -q "$dest/vault.snap" "$name:/tmp/vault.snap"
docker exec -u 0 "$name" chmod 644 /tmp/vault.snap
vt operator raft snapshot restore -force /tmp/vault.snap
docker restart "$name" >/dev/null

echo "Backup $id restored. Now the ORIGINAL unseal keys, one by one:"
for _ in $(seq 30); do [ -n "$(sealed || true)" ] && break; sleep 1; done
while [ "$(sealed || true)" = true ]; do
  read -rsp "Unseal key ($(progress)): " k; echo
  # A wrong key is only noticed with the last one, and then all are needed again
  unseal "$k" 2>/dev/null || echo "Not accepted. Unless the counter goes on, start again with the first key"
done
echo "Unsealed: the backup and the keys are good."

read -rsp "Vault token (to list the secret names): " token; echo
for _ in $(seq 30); do vt token lookup >/dev/null 2>&1 && break; sleep 1; done
list() {
  local e
  while read -r e; do
    case "$e" in "") ;; */) list "$1$e" ;; *) echo "$1$e" ;; esac
  done < <(vt kv list -format=json "$1" 2>/dev/null | jq -r '.[]?')
}
vt secrets list -format=json | jq -r 'to_entries[] | select(.value.type=="kv") | .key' > "$dest/engines"
while read -r mount; do list "$mount"; done < "$dest/engines" | tee "$dest/secrets.txt"
echo "$(wc -l < "$dest/secrets.txt") secrets found."

cat <<TXT

Nothing left your computer: the container has no network. When you finish:

  docker rm -fv $name && rm -r $dest
TXT
