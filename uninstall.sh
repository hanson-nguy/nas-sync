#!/usr/bin/env bash
# Remove the nas-sync service. Backups on the NAS are left untouched.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run as root: sudo ./uninstall.sh"; exit 1; }

systemctl disable --now nas-sync 2>/dev/null || true
rm -f /etc/systemd/system/nas-sync.service /usr/local/bin/nas-sync /etc/sysctl.d/90-nas-sync.conf
systemctl daemon-reload
echo "Removed. /etc/nas-sync.conf was kept; delete it by hand if you want."
