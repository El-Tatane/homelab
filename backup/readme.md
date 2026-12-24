# Homelab backup

Nightly encrypted backup of the Raspberry Pi (`pi-tatane`) to the Synology NAS (`TataneServer`),
then to S3. Uses [restic](https://restic.net).

## In short

- **04:00**: the Pi backs up to the NAS (`homelab-backup`, started by cron).
- **05:30**: the NAS checks that a new backup arrived, and sends an email if not.
- **Later (for example 06:00)**: Hyper Backup sends the NAS share to S3.
- **No email means the last backup arrived.**

```mermaid
flowchart TD
    subgraph PI["Raspberry Pi: pi-tatane"]
        DATA["Service data and homelab repo<br/>/home/pi/volumes<br/>/home/pi/git/homelab"]
        COPY["Local copy<br/>/var/backups/homelab"]
        DATA -->|"04:00 rsync, services stopped"| COPY
    end
    subgraph NAS["Synology NAS: TataneServer"]
        REPO["restic repository, encrypted<br/>/volume1/backup/pi-tatane"]
        CHECK["05:30 DSM task<br/>check-pi-backup"]
        CHECK -->|"snapshot newer than 3 h?"| REPO
    end
    S3["S3 storage, encrypted"]
    MAIL["Alert email"]
    COPY -->|"restic over NFS"| REPO
    REPO -->|"Hyper Backup"| S3
    CHECK -->|"if not found"| MAIL
```

## Secrets to keep safe

> **Keep these outside the Pi, outside the NAS and outside Vaultwarden** (on paper, for example).
> After a fire or a theft, Vaultwarden is gone too.

| Secret | Needed to | Where it is used |
|---|---|---|
| restic password | Read the backups. **Without it they are lost.** | `/root/.restic-pass` on the Pi |
| Hyper Backup password **or** encryption key (`.pem` file) | Read the S3 copy. Either one is enough. | Hyper Backup task on the NAS |
| S3 credentials | Access the S3 copy | Hyper Backup task on the NAS |

The Hyper Backup key is the file downloaded when the encrypted task was created. It replaces the
password if it is lost. Do not confuse it with the S3 secret key, which only gives access to
the storage and cannot decrypt anything.

Never put a real password or a key file in this repository.

## Where things are

| What | Where |
|---|---|
| Script source | `backup/homelab-backup.sh` in this repository |
| Script that really runs | `/usr/local/bin/homelab-backup` (root only) |
| Schedule | `/etc/cron.d/homelab-backup` |
| Log of the scheduled runs | `/var/log/homelab-backup.log` |
| restic password | `/root/.restic-pass` |
| NAS mount, declared in `/etc/fstab` | `/mnt/nas-backup` |
| restic repository | `/mnt/nas-backup/pi-tatane` on the Pi, `/volume1/backup/pi-tatane` on the NAS |
| Monitoring task | DSM > Control Panel > Task Scheduler > `check-pi-backup` |

## What is backed up

| Path | Content |
|---|---|
| `/home/pi/volumes` | Service data (Vaultwarden, Technitium...) |
| `/home/pi/git/homelab` | Compose files, and the files ignored by Git such as `.env` |

**Docker named volumes are not included.** To check whether a container uses some:

```bash
docker inspect <container> --format '{{range .Mounts}}{{.Type}} {{.Source}}{{println}}{{end}}'
```

If a path starts with `/var/lib/docker/volumes/`, add it to `DIRS_TO_BACKUP` in the script.

## What the script does

1. Copies the data to `/var/backups/homelab` while the services are running.
2. Stops Gramps, Vaultwarden and Technitium, copies the differences, restarts them.
   A database copied while it is being written can be corrupted. Gramps is down for about
   one minute, Vaultwarden and the DNS for a few seconds.
3. Checks that the NAS is mounted, then runs `restic backup`.
4. Deletes old snapshots.

Services are restarted even if the copy fails.

### Retention

| Option | Keeps |
|---|---|
| `--keep-daily 3` | The last 3 days |
| `--keep-weekly 2` | The current week and the end of the previous one |
| `--keep-monthly 2` | The current month and the end of the previous one |

At most 5 snapshots. restic only stores what changed, so keeping more costs little space.

## Daily use

This alias, in `~/.bashrc`, avoids typing the repository and password file each time:

```bash
alias restic-pi='sudo restic -r /mnt/nas-backup/pi-tatane --password-file /root/.restic-pass'
```

| Command | Use |
|---|---|
| `sudo homelab-backup` | Run a backup now (output on screen, not in the log) |
| `restic-pi snapshots` | List the backups |
| `restic-pi ls latest` | List the files of the last backup |
| `restic-pi check` | Check the repository integrity |
| `sudo tail -n 50 /var/log/homelab-backup.log` | See the last scheduled run |

## I received an alert email

1. Read the log: `sudo tail -n 50 /var/log/homelab-backup.log`
2. Find the cause:

| Symptom | Likely cause | Fix |
|---|---|---|
| Pi unreachable | Pi off or SD card dead | See "Rebuild the Pi" |
| Log has no run for last night | Cron file missing | `cat /etc/cron.d/homelab-backup` |
| Stops after the services restart, no restic output | NAS not mounted | `sudo mount /mnt/nas-backup` |
| `repository is already locked` | A previous run was interrupted | `restic-pi unlock` |
| `No space left on device` | Pi or NAS full | `df -h` |
| Email says `No such file or directory` | Wrong path in the DSM task | Fix the path in `check-pi-backup` |

3. Run `sudo homelab-backup`, then `docker ps` to check that all services are up.

**Not detected by the alert:** a service that does not restart after the backup, a failed
Hyper Backup task, or the NAS itself being off.

## Restore one service

Example with Vaultwarden. Use a snapshot ID instead of `latest` to go further back.

```bash
sudo -i
export RESTIC_REPOSITORY=/mnt/nas-backup/pi-tatane
export RESTIC_PASSWORD_FILE=/root/.restic-pass

restic snapshots
restic restore latest --target /tmp/restore \
  --include /var/backups/homelab/home/pi/volumes/vaultwarden

cd /home/pi/git/homelab/vaultwarden
docker compose stop
mv /home/pi/volumes/vaultwarden /home/pi/volumes/vaultwarden.old
cp -a /tmp/restore/var/backups/homelab/home/pi/volumes/vaultwarden /home/pi/volumes/
docker compose start
```

The long path is normal: restic recreates the full original path inside `/tmp/restore`.
Copy the whole folder, including `db.sqlite3-wal`, which can hold the latest changes.

Once the service works, delete the copies, because they contain private data:

```bash
rm -r /tmp/restore /home/pi/volumes/vaultwarden.old
```

## Rebuild the Pi (dead SD card)

1. Install Raspberry Pi OS with the user `pi`, then Docker. Give the Pi the **same IP** as
   before, because the NAS only accepts that one. Use another DNS for now (for example
   `1.1.1.1`), because Technitium is not running yet.
2. Mount the NAS: see Setup, step 2.
3. Put the **saved** restic password back. Do not generate a new one, and do not run `init`.

   ```bash
   sudo nano /root/.restic-pass
   sudo chmod 600 /root/.restic-pass
   ```

4. Restore everything:

   ```bash
   sudo -i
   restic -r /mnt/nas-backup/pi-tatane --password-file /root/.restic-pass \
     restore latest --target /tmp/restore
   mkdir -p /home/pi/git
   cp -a /tmp/restore/var/backups/homelab/home/pi/volumes /home/pi/
   cp -a /tmp/restore/var/backups/homelab/home/pi/git/homelab /home/pi/git/
   chown pi:pi /home/pi/git
   ```

5. Start the services with `docker compose up -d` in each folder, in this order (Traefik
   first, because it creates the Docker networks):
   `traefik-deploy`, `technitium`, `vaultwarden`, `gramps-deploy`.
6. Install the script and the cron again: see Setup, step 4.
7. Check the services, then delete `/tmp/restore`.

**If the NAS is lost too:** first recover the `backup` share from S3 with Hyper Backup on
another Synology, using the S3 credentials and the Hyper Backup password or `.pem` key. Then
follow the steps above.

## Setup

### 1. Prepare the NAS (DSM)

NFS has no password: access is granted by **IP address**. Give the Pi and the NAS fixed IPs
in the Freebox DHCP leases, and never open the NFS port on the Freebox.

1. **Control Panel > File Services > NFS**: enable the service.
2. **Control Panel > Shared Folder > `backup` > Edit > NFS Permissions > Create**:

| Field | Value |
|---|---|
| Hostname or IP | IP of the Pi (`hostname -I`) |
| Privilege | Read/Write |
| Squash | Map all users to admin |
| Security | sys |

3. **Hyper Backup**: include the `backup` share, enable version rotation, and schedule it
   after the Pi backup (for example 06:00).

`/volume1` is the first storage volume of the NAS. The full path of a share is shown at the
bottom of the NFS Permissions window.

### 2. Mount the NAS on the Pi

`/etc/fstab` lists what Linux mounts at startup. Use the NAS IP address, not its name, because
the DNS runs on this Pi. Run the `echo` line only once, and keep `-a`: without it, `tee` erases
the file.

```bash
sudo apt install -y restic rsync nfs-common
showmount -e <NAS_IP>          # must list the share and the IP of the Pi

sudo mkdir -p /mnt/nas-backup
sudo cp /etc/fstab /etc/fstab.bak
echo '<NAS_IP>:/volume1/backup /mnt/nas-backup nfs nofail,x-systemd.automount,_netdev 0 0' | sudo tee -a /etc/fstab
sudo findmnt --verify
sudo systemctl daemon-reload
sudo timeout 30 mount -v /mnt/nas-backup
findmnt -t nfs,nfs4 /mnt/nas-backup
```

| Symptom | Likely cause |
|---|---|
| `ping <NAS_IP>` fails | Wrong IP, or NAS off |
| `showmount` or `mount` hangs | NFS disabled, or DSM firewall |
| `access denied` | IP of the Pi not allowed on the share, or wrong path |

### 3. Create the restic repository

**First setup only.** Save the password shown on screen (see "Secrets to keep safe").

```bash
openssl rand -base64 32 | sudo tee /root/.restic-pass
sudo chmod 600 /root/.restic-pass
sudo restic -r /mnt/nas-backup/pi-tatane --password-file /root/.restic-pass init
```

### 4. Install and schedule the script

```bash
cd /home/pi/git/homelab/backup
sudo install -m 700 homelab-backup.sh /usr/local/bin/homelab-backup
echo '0 4 * * * root /usr/local/bin/homelab-backup >> /var/log/homelab-backup.log 2>&1' | sudo tee /etc/cron.d/homelab-backup
sudo homelab-backup
```

**Run the `install` line again after each change to the script.** Cron runs the installed copy,
not the file in Git.

### 5. Monitor from the NAS

1. **Control Panel > Notification > Email**: configure SMTP and send a test email.
2. **Control Panel > Task Scheduler > Create > Scheduled Task > User-defined script**:

| Setting | Value |
|---|---|
| Name | `check-pi-backup` |
| User | `root` |
| Schedule | Every day at 05:30 |
| Email | Send run details, only when the script terminates abnormally |

```bash
if ! find /volume1/backup/pi-tatane/snapshots -type f -mmin -180 | grep -q .; then
  echo "No restic snapshot in the last 3 hours: check /var/log/homelab-backup.log on the Pi"
  exit 1
fi
```

It looks for a snapshot created less than 180 minutes ago. `exit 1` is what triggers the email.
If you change the time of the backup or of this task, adapt `180`.

To test the alert, replace `-180` with `-1`, run the task, then put `-180` back.

## Add a service

1. Store its data in `/home/pi/volumes/<service>`, not in the repository.
2. Add its folder name to `SERVICES_TO_STOP` in the script, otherwise it is copied while running.
3. Install the script again (Setup, step 4), then run `sudo homelab-backup`.

## Every 6 months

- [ ] `restic-pi snapshots` shows a backup from last night
- [ ] `restic-pi check` reports no error
- [ ] Restore Vaultwarden to `/tmp/restore`, without touching the running service
- [ ] The last Hyper Backup run succeeded
- [ ] The alert email still arrives (test with `-1`)
- [ ] The three secrets are still readable where you saved them