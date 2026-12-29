#!/usr/bin/env bash
# Restores the latest backup using only the files next to this script.
#   ./restore.sh <empty folder> [snapshot id]
set -euo pipefail
umask 077

here="$(dirname "$(readlink -f "$0")")"
dest="${1:?Usage: restore.sh <empty folder> [snapshot id]}"
# shellcheck source=/dev/null
. "$here/aws.env"

command -v stowmark >/dev/null || { echo "Install stowmark first: https://github.com/bruli-lab/stowmark/releases" >&2; exit 1; }

mkdir -p "$dest"
[ -z "$(ls -A "$dest")" ] || { echo "$dest is not empty" >&2; exit 1; }
key="$here/stowmark-private.pem"
id="${2:-$(stowmark snapshot list --json --repo "$REPO" --private-key "$key" 2>/dev/null |
  sed -n 's/.*"id": "\([^"]*\)".*/\1/p' | sort | tail -1)}"
[ -n "$id" ] || { echo "No backups found" >&2; exit 1; }
stowmark snapshot restore --id "$id" --repo "$REPO" --private-key "$key" --destination "$dest" --no-progress
[ -s "$dest/db.sqlite3" ] || { echo "The backup has no database" >&2; exit 1; }

# The web vault only works over HTTPS, also on localhost
mkdir "$dest/tls"
openssl req -x509 -newkey rsa:2048 -nodes -days 7 -subj /CN=localhost \
  -addext subjectAltName=DNS:localhost \
  -keyout "$dest/tls/key.pem" -out "$dest/tls/cert.pem" 2>/dev/null
dest="$(readlink -f "$dest")"

cat <<EOF

Backup $id restored in $dest. To look inside it:

  docker run --rm --user "\$(id -u):\$(id -g)" -p 127.0.0.1:8222:8080 \\
    -e ROCKET_PORT=8080 -e DOMAIN=https://localhost:8222 \\
    -e 'ROCKET_TLS={certs="/data/tls/cert.pem",key="/data/tls/key.pem"}' \\
    -v "$dest:/data" vaultwarden/server:1.38.0-alpine

Then open https://localhost:8222, accept the certificate warning and log in.
Delete $dest afterwards.
EOF
