#!/usr/bin/env bash
# Install nas-sync as a systemd service. Run with: sudo ./install.sh
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "Run as root: sudo ./install.sh"; exit 1; }
cd "$(dirname "$0")"

# 1. Dependencies
if command -v apt-get >/dev/null; then
    apt-get install -y rsync inotify-tools
elif command -v dnf >/dev/null; then
    dnf install -y rsync inotify-tools
elif command -v pacman >/dev/null; then
    pacman -S --needed --noconfirm rsync inotify-tools
else
    echo "Install rsync and inotify-tools yourself, then re-run."; exit 1
fi

# 2. Script
install -m 755 nas-sync.sh /usr/local/bin/nas-sync

# 3. Config (never overwrite an existing one)
if [[ ! -f /etc/nas-sync.conf ]]; then
    user_home="$(getent passwd "${SUDO_USER:-root}" | cut -d: -f6)"
    sed "s|/home/YOUR_USER|$user_home|" nas-sync.conf.example > /etc/nas-sync.conf
    echo "Created /etc/nas-sync.conf (SRC=$user_home/Projects). Edit it if needed."
else
    echo "Keeping existing /etc/nas-sync.conf"
fi

# 4. Allow enough inotify watches for big project trees (default is often 65536)
echo "fs.inotify.max_user_watches=524288" > /etc/sysctl.d/90-nas-sync.conf
sysctl -q -p /etc/sysctl.d/90-nas-sync.conf

# 5. Service
install -m 644 systemd/nas-sync.service /etc/systemd/system/nas-sync.service
systemctl daemon-reload
systemctl enable nas-sync
# restart so a re-install picks up the new script (rsync resumes where it left off)
systemctl restart nas-sync

echo
echo "nas-sync is running. Watch it with: journalctl -u nas-sync -f"
findmnt --fstab --mountpoint "$(bash -c 'source /etc/nas-sync.conf; echo "$MOUNT"')" >/dev/null \
  || echo "Tip: run sudo ./setup-mount.sh so the NAS gets mounted automatically."
