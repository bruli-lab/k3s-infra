#!/usr/bin/env bash
# Creates in PostgreSQL the user "grafana", which can only read the database
# watersystem_ml, and stores its password in HashiCorp Vault. It is never
# printed. Run it again to change the password, and then:
#   kubectl annotate externalsecret -n monitoring grafana-datasources force-sync="$(date +%s)" --overwrite
#   kubectl rollout restart -n monitoring deploy/grafana
# Needs: kubectl, jq, curl, openssl and a tunnel to HashiCorp Vault:
#   ssh -N -L 8200:192.168.1.15:8200 casa
set -euo pipefail

die() { echo "$*" >&2; exit 1; }
vault="${VAULT_ADDR:-http://127.0.0.1:8200}"
curl -fsS --max-time 5 "$vault/v1/sys/health" >/dev/null || die "HashiCorp Vault does not answer: open the tunnel first"

# The SQL goes through stdin so that the password is not in the process list
if [ -n "${PG_CONTAINER:-}" ]; then
  run=(docker exec -i "$PG_CONTAINER")
else
  run=(kubectl exec -i -n postgres statefulset/postgres-19 --)
fi
sql() { "${run[@]}" sh -c 'psql -U "$POSTGRES_USER" -d watersystem_ml -v ON_ERROR_STOP=1 -qAt'; }
[ "$(echo 'select 1' | sql)" = 1 ] || die "PostgreSQL does not answer"

read -rsp "HashiCorp Vault token: " vault_token; echo
password="$(openssl rand -hex 24)"
code="$(P="$password" jq -n '{data:{DB_USER:"grafana",DB_PASSWORD:env.P}}' |
  curl -sS -o /dev/null -w '%{http_code}' -H @<(echo "X-Vault-Token: $vault_token") \
    -X POST --data @- "$vault/v1/k3s/data/postgres/grafana")"
[ "$code" = 200 ] || die "Not stored (HTTP $code). 403: the token has no permission. PostgreSQL was not changed"
echo "Stored in k3s/postgres/grafana"

sql <<SQL
begin;
do \$\$ begin
  if not exists (select from pg_roles where rolname = 'grafana') then create role grafana; end if;
end \$\$;
alter role grafana login nosuperuser nocreatedb nocreaterole password '$password';
alter role grafana set default_transaction_read_only = on;
grant connect on database watersystem_ml to grafana;
grant usage on schema public to grafana;
grant select on all tables in schema public to grafana;
alter default privileges for role watersystem_ml in schema public grant select on tables to grafana;
commit;
SQL
echo "User grafana ready: it can only read watersystem_ml"
