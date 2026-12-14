# nas-sync

A small systemd daemon that keeps a folder on a NAS an exact mirror of a local folder.

- **Watches for changes** with `inotifywait` and syncs about 30 s after you stop editing.
- **Full sync every hour** as well, in case an event was missed.
- **Mirrors deletions**, but anything deleted or overwritten on the NAS is first moved to
  `Projects_old/<timestamp>/` and kept for 30 days, so mistakes can be undone.
- **Skips the sync while the NAS isn't mounted**, so an unmounted share never fills the local disk.
- Works on SMB/CIFS shares (uses `rsync -rtl --modify-window=2`).

## Install

```bash
git clone <this repo> && cd nas-sync
sudo ./install.sh
```

The installer:

1. Installs `rsync` and `inotify-tools`
2. Copies the script to `/usr/local/bin/nas-sync`
3. Creates `/etc/nas-sync.conf` from `nas-sync.conf.example` (an existing one is kept)
4. Raises `fs.inotify.max_user_watches` to 524288 so large trees can be watched
5. Enables and starts `nas-sync.service`

It runs as root because CIFS mounts are often root-owned.

## Configure

Edit `/etc/nas-sync.conf`, then `sudo systemctl restart nas-sync`.

| Setting | Default | Meaning |
|---|---|---|
| `SRC` | `~/Projects` | Local folder to mirror |
| `MOUNT` | `/mnt/pi-share` | NAS mount point; sync skipped if not mounted |
| `DEST` | `$MOUNT/home_backup/Projects` | Mirror on the NAS |
| `OLD_ROOT` | `$MOUNT/home_backup/Projects_old` | Where replaced/deleted files go (`""` = keep nothing) |
| `RETENTION_DAYS` | 30 | Delete old snapshots after this |
| `DEBOUNCE` | 30 | Seconds of quiet before syncing |
| `MAX_DELAY` | 300 | Sync at least this often while changes keep coming |
| `FULL_SYNC_INTERVAL` | 3600 | Full sync interval regardless of events |
| `EXCLUDES` | none | rsync exclude patterns, e.g. `('node_modules/' '.venv/')` |

## Use

```bash
journalctl -u nas-sync -f        # watch the log
systemctl status nas-sync        # is it running?
sudo nas-sync --dry-run          # show what a sync would change
sudo nas-sync --once             # sync right now
```

Restore a deleted file: look in `Projects_old/<timestamp>/` on the NAS.

## Uninstall

```bash
sudo ./uninstall.sh
```

Backups on the NAS are not touched.

## Troubleshooting

- **"inotifywait stopped unexpectedly"**: too many folders for the inotify limit. Raise
  `fs.inotify.max_user_watches` in `/etc/sysctl.d/90-nas-sync.conf`, or add big generated
  folders to `EXCLUDES`.
- **"NAS not mounted"**: mount the share (ideally from `/etc/fstab` so it survives reboots).
  The daemon retries every 5 minutes.
- **Every file re-copies on each sync**: the share's timestamps are coarser than 2 s;
  raise `--modify-window` in `nas-sync.sh`.
