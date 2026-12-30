#!/usr/bin/env bash
# Restores the latest PostgreSQL backup into a throwaway container without
# network, using only the files next to this script, and shows the rows of
# every table.
#   ./restore-postgres.sh <empty folder> [snapshot id]
set -euo pipefail
umask 077

here="$(dirname "$(readlink -f "$0")")"
dest="${1:?Usage: restore-postgres.sh <empty folder> [snapshot id]}"
name=postgres-restore-test
image="${POSTGRES_IMAGE:-postgres:19}"
# shellcheck source=/dev/null
. "$here/aws.env"
repo="${REPO%/*}/postgres"

die() { echo "$*" >&2; exit 1; }
command -v stowmark >/dev/null || die "Install stowmark first: https://github.com/bruli-lab/stowmark/releases"
command -v docker >/dev/null || die "docker is not installed"
docker container inspect "$name" >/dev/null 2>&1 && die "Remove the previous test first: docker rm -fv $name"

mkdir -p "$dest"
[ -z "$(ls -A "$dest")" ] || die "$dest is not empty"
key="$here/stowmark-private.pem"
id="${2:-$(stowmark snapshot list --json --repo "$repo" --private-key "$key" 2>/dev/null |
  sed -n 's/.*"id": "\([^"]*\)".*/\1/p' | sort | tail -1)}"
[ -n "$id" ] || die "No backups found"
stowmark snapshot restore --id "$id" --repo "$repo" --private-key "$key" --destination "$dest" --no-progress
[ -s "$dest/globals.sql" ] || die "The backup has no roles"

docker run -d --name "$name" --network none -e POSTGRES_HOST_AUTH_METHOD=trust "$image" >/dev/null
# The server restarts once while it is being created
for _ in $(seq 60); do
  docker logs "$name" 2>&1 | grep -q 'init process complete' && docker exec "$name" pg_isready -q -h 127.0.0.1 && break
  sleep 1
done
grep -v '^CREATE ROLE postgres;' "$dest/globals.sql" |
  docker exec -i "$name" psql -q -v ON_ERROR_STOP=1 -U postgres -d postgres
for f in "$dest"/*.dump; do
  docker exec -i "$name" pg_restore -U postgres --exit-on-error -C -d postgres < "$f"
  db="$(basename "$f" .dump)"
  echo "== $db"
  docker exec -i "$name" psql -U postgres -d "$db" -At -F ' ' <<'SQL'
select format('select %L, count(*) from %I.%I;', tablename, schemaname, tablename) from pg_tables
where schemaname not in ('pg_catalog', 'information_schema') order by 1 \gexec
SQL
done

cat <<TXT

Backup $id restored without errors. To look inside it:

  docker exec -it $name psql -U postgres -d <database>

When you finish:

  docker rm -fv $name && rm -r $dest
TXT
