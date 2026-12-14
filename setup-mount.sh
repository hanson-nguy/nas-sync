#!/usr/bin/env bash
# Add the NAS share to /etc/fstab so it can be mounted automatically
# (at boot, and by nas-sync whenever it finds the share missing).
#
#   sudo ./setup-mount.sh
#
# The password is stored in /etc/nas-sync-credentials (readable by root only),
# never in this repo.
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "Run as root: sudo ./setup-mount.sh"; exit 1; }
command -v mount.cifs >/dev/null || {
    echo "Installing cifs-utils..."
    if command -v apt-get >/dev/null; then apt-get install -y cifs-utils
    elif command -v dnf >/dev/null; then dnf install -y cifs-utils
    elif command -v pacman >/dev/null; then pacman -S --needed --noconfirm cifs-utils
    else echo "Install cifs-utils yourself, then re-run."; exit 1; fi
}

CREDS=/etc/nas-sync-credentials
CONF=/etc/nas-sync.conf

# Defaults: the mount point from nas-sync.conf, and whatever is mounted there now
mount_point="/mnt/pi-share"
if [[ -f "$CONF" ]]; then
    m="$(bash -c "source '$CONF' >/dev/null 2>&1; echo \"\${MOUNT:-}\"")"
    [[ -n "$m" ]] && mount_point="$m"
fi
share="$(findmnt -n -o SOURCE --mountpoint "$mount_point" 2>/dev/null || true)"
user="$(findmnt -n -o OPTIONS --mountpoint "$mount_point" 2>/dev/null \
        | tr ',' '\n' | sed -n 's/^username=//p')"
user="${user:-${SUDO_USER:-}}"

read -rp "Mount point         [$mount_point]: " ans; mount_point="${ans:-$mount_point}"
read -rp "Share (//host/name) [$share]: " ans;       share="${ans:-$share}"
read -rp "NAS username        [$user]: " ans;        user="${ans:-$user}"
read -rsp "NAS password: " pass; echo
[[ -n "$share" && -n "$user" ]] || { echo "Share and username are required."; exit 1; }

# Files on the share will be owned by the person who ran sudo, so you can use them too
owner="${SUDO_USER:-root}"
uid="$(id -u "$owner")"; gid="$(id -g "$owner")"

# 1. Credentials file, root-only
umask 077
printf 'username=%s\npassword=%s\n' "$user" "$pass" > "$CREDS"
chmod 600 "$CREDS"
echo "Saved credentials to $CREDS (root-only)."

# 2. fstab entry. nofail: boot never hangs if the NAS is down.
#    _netdev: wait for the network before mounting at boot.
opts="credentials=$CREDS,uid=$uid,gid=$gid,file_mode=0644,dir_mode=0755,soft,_netdev,nofail"
line="$share $mount_point cifs $opts 0 0"
cp /etc/fstab "/etc/fstab.bak.$(date +%F_%H%M%S)"
# remove any earlier entry for this mount point, then add ours
awk -v mp="$mount_point" '!($2 == mp && $1 !~ /^#/)' /etc/fstab > /etc/fstab.new
echo "$line" >> /etc/fstab.new
mv /etc/fstab.new /etc/fstab
systemctl daemon-reload
echo "Added to /etc/fstab (backup saved next to it):"
echo "  $line"

# 3. Test it: remount with the new settings
mkdir -p "$mount_point"
if mountpoint -q "$mount_point"; then
    umount "$mount_point" || { echo "Could not unmount $mount_point to test (in use?). The new entry applies next mount."; exit 0; }
fi
if mount "$mount_point"; then
    echo "OK: $share is mounted at $mount_point."
else
    echo "Mount FAILED. Check the share, username and password, then re-run."
    exit 1
fi
