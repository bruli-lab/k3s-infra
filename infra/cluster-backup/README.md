# Cluster backups

- HashiCorp Vault and PostgreSQL: encrypted with Stowmark (below).
- Volumes: Longhorn (at the end).

The Stowmark ones are in `s3://bru-li-cluster-backup` (`eu-west-1`),
one repository per application. Every backup is kept, with a 30-day S3 Object
Lock renewed daily. The cluster credentials cannot delete backups.
Vaultwarden has its own: see `infra/vaultwarden-backup`.

## HashiCorp Vault

Every night at 04:00 the `vault-backup` CronJob
(`apps/vault/manifests/backup-cronjob.yaml`) takes a Raft snapshot of the Vault
in `home-server`, encrypts it with Stowmark and uploads it to
`s3://bru-li-cluster-backup/vault`. healthchecks.io sends an alert when the final
ping does not arrive.

The Vault token of the backup can only take snapshots. Every backup renews it: it
expires after 30 days without backups, and then `setup-vault.sh` has to be run
again.

A backup can only be opened with 3 of the 5 original unseal keys. Keep them in
`personal_vault`, with the folder that `setup-vault.sh` writes.

### Set up (once, before merging the manifests)

1. Run `aws-setup.sh` in AWS CloudShell. Keep the access key it prints.
2. In healthchecks.io, create a check with a period of 1 day and a grace time of
   2 hours. Copy its ping URL.
3. Open a tunnel to HashiCorp Vault:

   ```bash
   ssh -N -L 8200:192.168.1.15:8200 casa
   ```

4. Create the key, the repository and the snapshot token, and encrypt the folder:

   ```bash
   (cd ~/dev/personal_vault && task open)
   infra/cluster-backup/setup-vault.sh ~/dev/personal_vault/secrets_plain/cluster-backup
   (cd ~/dev/personal_vault && task close)
   ```

### Back up now

```bash
kubectl create job -n vault --from=cronjob/vault-backup manual-$(date +%s)
```

### Restore test (every 6 months)

It runs in a container without network. It asks for 3 unseal keys and a Vault
token, and lists the names of the secrets, not their values:

```bash
(cd ~/dev/personal_vault && task open)
bash ~/dev/personal_vault/secrets_plain/cluster-backup/restore-vault.sh ~/vault-restore
(cd ~/dev/personal_vault && task clean)
```

### Restore for real

On a new Vault of the same version with Raft storage: initialise and unseal it,
run `vault operator raft snapshot restore -force vault.snap`, and unseal it again
with the original keys. Then set up the automatic unseal again.

## PostgreSQL

Every night at 04:20 the `postgres-backup` CronJob
(`apps/postgresql/manifests/backup-cronjob.yaml`) exports the roles and every
database, encrypts them with Stowmark and uploads them to
`s3://bru-li-cluster-backup/postgres`. healthchecks.io sends an alert when the
final ping does not arrive. New databases are included without changes.

### Set up (once, after the one of HashiCorp Vault and before merging)

1. In healthchecks.io, create a check with a period of 1 day and a grace time of
   2 hours. Copy its ping URL.
2. With the tunnel to HashiCorp Vault open:

   ```bash
   (cd ~/dev/personal_vault && task open)
   infra/cluster-backup/setup-postgres.sh ~/dev/personal_vault/secrets_plain/cluster-backup
   (cd ~/dev/personal_vault && task close)
   ```

### Back up now

```bash
kubectl create job -n postgres --from=cronjob/postgres-backup manual-$(date +%s)
```

### Restore test (every 6 months)

It runs in a container without network and shows the rows of every table:

```bash
(cd ~/dev/personal_vault && task open)
bash ~/dev/personal_vault/secrets_plain/cluster-backup/restore-postgres.sh ~/postgres-restore
(cd ~/dev/personal_vault && task clean)
```

To recover one database in the cluster, use its `.dump` file with `pg_restore`.

## Volumes (Longhorn)

Longhorn copies the volumes listed in `longhorn-volumes.sh` to
`s3://bru-li-longhorn-backup` (`eu-west-1`): 7 daily copies (05:00 UTC) and 4
weekly ones (Sundays, 07:00 UTC). Only the changed blocks are uploaded, and old
copies are deleted. A volume that is not in the list is never copied.

- **Not encrypted before leaving home**, only by AWS at rest. That is why
  PostgreSQL, HashiCorp Vault and Vaultwarden are not here.
- The credentials can delete the copies: Longhorn needs it for the retention.
- `backup-check` runs every day at 09:00 and pings healthchecks.io only if every
  volume has a recent copy.
- AWS Budgets sends an email at 4 USD in a month, or if the month is going to
  exceed 5 USD, for the whole account. It does not stop anything.

### Set up (once, before merging the manifests)

1. Run `aws-setup-longhorn.sh` in AWS CloudShell. Keep the access key it prints.
2. In healthchecks.io, create a check with a period of 1 day and a grace time of
   2 hours. Copy its ping URL.
3. With the tunnel to HashiCorp Vault open:

   ```bash
   (cd ~/dev/personal_vault && task open)
   infra/cluster-backup/setup-longhorn.sh ~/dev/personal_vault/secrets_plain/cluster-backup
   (cd ~/dev/personal_vault && task close)
   ```

4. Merge, and then choose the volumes:

   ```bash
   infra/cluster-backup/longhorn-volumes.sh
   ```

### Restore a volume

In the Longhorn UI (http://longhorn.192.168.1.20.nip.io), Backup: choose the
volume and a copy, and restore it with a new name to look inside it. To replace
the original, stop the application first and create the PV and PVC from the
restored volume with their original names.

## Rebuild the cluster from zero

1. HashiCorp Vault, if `home-server` is also lost: "Restore for real", above.
2. Install k3s, and then kube-vip and Traefik: see `infra/kube-vip/README.md`.
3. Install ArgoCD, from the root of this repository, with the version and the
   values that are in Git:

   ```bash
   version="$(sed -n 's/^ *targetRevision: \([0-9].*\)/\1/p' apps/argocd/app.yaml)"
   helm install argo-cd argo-cd --repo https://argoproj.github.io/argo-helm \
     --version "$version" --namespace argocd --create-namespace --wait \
     -f infra/argocd/values.yaml
   ```

4. Create by hand the only secret that is not in Git nor comes from Vault: the
   token that lets External Secrets read Vault.

   ```bash
   kubectl create namespace external-secrets
   read -rs T && kubectl create secret generic vault-token -n external-secrets --from-literal=token="$T"; unset T
   ```

5. `kubectl apply -f infra/argocd/root.yaml`. The rest of the secrets are created
   from Vault, and ArgoCD starts to manage itself (`apps/argocd/app.yaml`).
6. When the `argocd` application is `Synced`, delete the record of Helm. From then
   on, ArgoCD is only changed in Git, and `helm uninstall` would delete it:

   ```bash
   kubectl delete secret -n argocd -l owner=helm,name=argo-cd
   ```

7. Before the applications write new data, restore their volumes from Longhorn
   and the databases from the PostgreSQL backup, and Vaultwarden from its own.

This order has not been tested as a whole.

`store-secrets.sh` was used once, to copy to Vault the secrets created by hand.
