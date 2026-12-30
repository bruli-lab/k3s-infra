# Cluster backups

Encrypted backups with Stowmark in `s3://bru-li-cluster-backup` (`eu-west-1`),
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
