# Vaultwarden backups

Every night at 03:30 the `vaultwarden-backup` CronJob
(`apps/vaultwarden/manifests/backup-cronjob.yaml`) takes a consistent copy of
the database, encrypts it with Stowmark and uploads it to
`s3://bru-li-vaultwarden-backup/vaultwarden` (`eu-west-1`).

- Every backup is kept, with a 30-day S3 Object Lock renewed daily. The cluster
  credentials cannot delete backups or bypass the lock.
- `forget` is not used: renewing the lock covers every backup, so it could never
  delete any. To clean up, suspend the CronJob for 30 days and then run
  `stowmark forget --prune` with credentials that can delete.
- healthchecks.io sends an alert when the final ping does not arrive.

## Set up (once)

1. Run `aws-setup.sh` in AWS CloudShell. Keep the access key it prints.
2. In healthchecks.io, create a check with a period of 1 day and a grace time of
   2 hours. Copy its ping URL.
3. Install Stowmark 1.15.0 or later. Open a tunnel to HashiCorp Vault:

   ```bash
   ssh -N -L 8200:192.168.1.15:8200 casa
   ```

4. Generate the key into `personal_vault`, encrypt it and push:

   ```bash
   (cd ~/dev/personal_vault && task open)
   infra/vaultwarden-backup/setup.sh ~/dev/personal_vault/secrets_plain/vaultwarden-backup
   (cd ~/dev/personal_vault && task close)
   ```

The folder has what is needed to restore: the private key, the AWS credentials
and `restore.sh`. `personal_vault` can only be opened with the GPG private key:
keep a copy of that key and of the GitHub recovery codes outside the laptop, the
cluster and Vaultwarden.

## Back up now

```bash
kubectl create job -n vaultwarden --from=cronjob/vaultwarden-backup manual-$(date +%s)
```

Do it before merging a Vaultwarden update.

## Restore test (every 6 months)

With `personal_vault`, the master password and the second factor only:

```bash
(cd ~/dev/personal_vault && task open)
bash ~/dev/personal_vault/secrets_plain/vaultwarden-backup/restore.sh ~/vault-restore
(cd ~/dev/personal_vault && task clean)
```

It prints how to open the restored copy on this computer. Delete
`~/vault-restore` afterwards.

## Restore into the cluster

Suspend automatic sync of the `vaultwarden` application, scale the deployment to
0, replace the contents of the `vaultwarden-data` volume with the restored files
(owner `1000:1000`, without `db.sqlite3-wal` or `db.sqlite3-shm`) and scale it
back to 1.
