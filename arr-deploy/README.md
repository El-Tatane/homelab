# Arr stack

Seerr (requests) -> Radarr / Sonarr -> Prowlarr (sources) -> qBittorrent -> NAS -> Jellyfin or Plex

All web interfaces are LAN + VPN only (`lan-only@file`).

## 1. NAS (DSM)

Create a shared folder `data`, separate from `backup`, with an NFS permission for the IP of the
Pi: Read/Write, squash "Map all users to admin", security `sys`. Then create inside it:

```
data/
├── downloads/
│   └── incomplete/
└── media/
    ├── movies/
    └── series/
```

Downloads and media must stay in this single share, so that files are hardlinked, not copied.
Exclude `data` from Hyper Backup.

## 2. DNS

Each name must resolve like the other services (`monitoring`, `status`...): publicly, because
Let's Encrypt checks it, and in Technitium. Names: `seerr`, `radarr`, `sonarr`, `prowlarr`,
`qbittorrent`, `jellyfin`.

## 3. Start

```bash
cp dist.env .env     # then edit it
mkdir -p /home/pi/volumes-no-backup/arr/{seerr,jellyfin/config,jellyfin/cache}
docker compose up -d
```

Create the folders as `pi`: Seerr and Jellyfin run as uid 1000 and can't write to root folders.

## 4. Configure, in this order

Set a password in each app. Containers reach each other by name.

1. **qBittorrent**: the temporary `admin` password is in `docker logs qbittorrent`. Change it, then
   set the default save path to `/data/downloads`, incomplete torrents to
   `/data/downloads/incomplete`, and 2 or 3 active downloads at most (the NAS is slow).
2. **Radarr**: root folder `/data/media/movies`, download client `qbittorrent` port `8080`.
3. **Sonarr**: root folder `/data/media/series`, same download client.
4. **Prowlarr**: add sources, then Settings > Apps: `http://radarr:7878` and `http://sonarr:8989`,
   with Prowlarr server `http://prowlarr:9696`. API keys are in Settings > General of each app.
5. **Jellyfin**: libraries `/data/media/movies` and `/data/media/series`.
   **Plex**: same libraries, on `http://<PI_IP>:32400/web`.
6. **Seerr**: connect Jellyfin (`http://jellyfin:8096`) or Plex (`<PI_IP>`, port `32400`), then
   Radarr and Sonarr.

## Good to know

- To switch media server, run `docker compose down`, change `COMPOSE_PROFILES`, then `up -d`.
- If the NAS was off when the Pi started, run `docker compose up -d` again.
- After changing `NAS_IP` or `NAS_DATA_PATH`: `docker compose down`, `docker volume rm arr-deploy_data`
  (this only removes the mount, not the files), then `up -d`.
- `mem_limit` needs the memory cgroup, often disabled on Raspberry Pi OS. If `docker info` shows
  `No memory limit support`, add `cgroup_enable=memory cgroup_memory=1` to the single line of
  `/boot/firmware/cmdline.txt` and reboot.
- Never open port 32400 or the web interfaces on the Freebox.
