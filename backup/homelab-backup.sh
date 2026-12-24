#!/usr/bin/env bash
set -euo pipefail

# Names required by restic
export RESTIC_REPOSITORY=/mnt/nas-backup/pi-tatane
export RESTIC_PASSWORD_FILE=/root/.restic-pass

NAS_MOUNT_POINT=/mnt/nas-backup
HOMELAB_REPO_DIR=/home/pi/git/homelab
VOLUMES_DIR=/home/pi/volumes
LOCAL_COPY_DIR=/var/backups/homelab

DIRS_TO_BACKUP=("$VOLUMES_DIR" "$HOMELAB_REPO_DIR")
SERVICES_TO_STOP=(gramps-deploy vaultwarden technitium)

stop_services() {
  for service in "${SERVICES_TO_STOP[@]}"; do
    (cd "$HOMELAB_REPO_DIR/$service" && docker compose stop)
  done
}

start_services() {
  for service in "${SERVICES_TO_STOP[@]}"; do
    (cd "$HOMELAB_REPO_DIR/$service" && docker compose start) || true
  done
}

sync_to_local_copy() {
  rsync -aR --delete "${DIRS_TO_BACKUP[@]}" "$LOCAL_COPY_DIR/"
}

check_nas_mounted() {
  ls "$NAS_MOUNT_POINT" >/dev/null
  findmnt -t nfs,nfs4 "$NAS_MOUNT_POINT" >/dev/null
}

# 1. Consistent local copy, taken while services are stopped
install -d -m 700 "$LOCAL_COPY_DIR"
sync_to_local_copy || true    # first pass while running, to shorten the downtime
trap start_services EXIT      # restart services even if something fails
stop_services
sync_to_local_copy
start_services
trap - EXIT

# 2. Encrypted backup to the NAS
check_nas_mounted
restic backup "$LOCAL_COPY_DIR"

# 3. Retention: last 3 days, end of previous week, end of previous month
#    (weekly/monthly count the current week/month as the first one)
restic forget --keep-daily 3 --keep-weekly 2 --keep-monthly 2 --prune