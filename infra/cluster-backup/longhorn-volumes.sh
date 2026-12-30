#!/usr/bin/env bash
# Chooses the volumes that Longhorn copies to S3. Run it again after adding a
# volume to the list or creating it again, and update EXPECTED in
# apps/longhorn/manifests/backup-check.yaml.
#   ./longhorn-volumes.sh [--dry-run=server]
# Left out on purpose:
#   prometheus-server, storage-loki-0, tempo-minio: big, always changing, not needed
#   vaultwarden-data, postgres: they have their own encrypted backups
#   nats-js-nats-*: messages in transit
#   unifi-*: not in use
set -euo pipefail

volumes=(
  home-assistant/home-assistant-home-assistant-0
  home-automation/esphome-config
  influxdb/influxdb-influxdb2
  monitoring/grafana
  mycalendar/mycalendar-data
  ntfy/ntfy-ntfy-data
  storage/seaweedfs-all-in-one-data
  watersystem-admin/watersystem-admin-data
  watersystem-ml/watersystem-ml-models
)
for v in "${volumes[@]}"; do
  kubectl label pvc -n "${v%/*}" "${v#*/}" --overwrite "$@" \
    recurring-job.longhorn.io/source=enabled recurring-job-group.longhorn.io/s3=enabled
done
