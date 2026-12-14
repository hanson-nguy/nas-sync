#!/usr/bin/env bash
# nas-sync: keep a NAS folder an exact mirror of a local folder.
#
#   nas-sync              run as a daemon (watch for changes, sync, repeat)
#   nas-sync --once       sync one time and exit
#   nas-sync --dry-run    show what --once would change, change nothing
#
# Settings come from /etc/nas-sync.conf (override with NAS_SYNC_CONF=...).
# Files that get deleted or overwritten on the NAS are moved to OLD_ROOT/<timestamp>/
# and pruned after RETENTION_DAYS, so a mistake on the laptop is recoverable.

set -uo pipefail

CONF="${NAS_SYNC_CONF:-/etc/nas-sync.conf}"

# ---- defaults (override in the config file) ----
SRC=""                    # local folder to mirror
DEST=""                   # folder on the NAS to mirror into
OLD_ROOT=""               # where replaced/deleted files go (empty = keep nothing)
MOUNT=""                  # NAS mount point; sync is skipped if it is not mounted (empty = no check)
DEBOUNCE=30               # seconds of no changes before syncing
MAX_DELAY=300             # sync at least this often while changes keep coming
FULL_SYNC_INTERVAL=3600   # full sync this often even with no events (catches anything missed)
RETRY_INTERVAL=300        # retry this soon after a failed sync (e.g. NAS offline)
POLL_INTERVAL=300         # used only if inotifywait is not installed
RETENTION_DAYS=30         # delete OLD_ROOT snapshots older than this
LOCK_FILE="/run/nas-sync.lock"
EXCLUDES=()               # rsync exclude patterns, e.g. ('node_modules/' '*.tmp')

if [[ -f "$CONF" ]]; then
    # shellcheck source=/dev/null
    source "$CONF"
fi

log() { echo "[$(date '+%F %T')] $*"; }
die() { log "ERROR: $*"; exit 1; }

[[ -n "$SRC" && -n "$DEST" ]] || die "SRC and DEST must be set in $CONF"
[[ -d "$SRC" ]] || die "SRC does not exist: $SRC"
command -v rsync >/dev/null || die "rsync is not installed"
SRC="${SRC%/}"
DEST="${DEST%/}"
OLD_ROOT="${OLD_ROOT%/}"

DRY_RUN=0

# ---- one sync pass ----
sync_once() {
    if [[ -n "$MOUNT" ]] && ! mountpoint -q "$MOUNT"; then
        log "NAS not mounted at $MOUNT, skipping sync."
        return 1
    fi

    local args=(-rtl --modify-window=2 --delete --stats)
    # -rtl instead of -a: SMB/CIFS shares can't store Linux owners or permissions.
    # --modify-window=2: SMB timestamps are coarse; without this every file looks changed.
    local stamp
    stamp="$(date +%F_%H%M%S)"
    if [[ -n "$OLD_ROOT" ]]; then
        args+=(--backup "--backup-dir=$OLD_ROOT/$stamp")
    fi
    local pat
    for pat in "${EXCLUDES[@]}"; do
        args+=("--exclude=$pat")
    done
    if (( DRY_RUN )); then
        args+=(--dry-run --itemize-changes)
    fi

    mkdir -p "$DEST" || { log "Cannot create $DEST"; return 1; }

    log "Sync started: $SRC/ -> $DEST/"
    local start=$SECONDS rc
    rsync "${args[@]}" "$SRC/" "$DEST/" \
        | grep -E '^(Number of (regular )?files transferred|Number of deleted files|Total transferred file size|[<>ch.*][fdLDS])'
    rc=${PIPESTATUS[0]}

    # 24 = some files vanished while syncing (normal for files being edited)
    if (( rc != 0 && rc != 24 )); then
        log "Sync FAILED (rsync exit code $rc)."
        return 1
    fi
    log "Sync finished in $((SECONDS - start))s."
    (( DRY_RUN )) || prune_old
    return 0
}

# ---- delete snapshots in OLD_ROOT older than RETENTION_DAYS ----
prune_old() {
    [[ -n "$OLD_ROOT" && -d "$OLD_ROOT" ]] || return 0
    local cutoff dir name
    cutoff="$(date -d "-${RETENTION_DAYS} days" +%F_%H%M%S)"
    for dir in "$OLD_ROOT"/*/; do
        [[ -d "$dir" ]] || continue
        name="$(basename "$dir")"
        # only touch folders this script made (YYYY-MM-DD_HHMMSS)
        [[ "$name" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}$ ]] || continue
        if [[ "$name" < "$cutoff" ]]; then
            log "Pruning old snapshot $name"
            rm -rf -- "$OLD_ROOT/$name"
        fi
    done
}

# ---- sync with a lock so --once and the daemon never overlap ----
locked_sync() {
    (
        flock -w 3600 9 || { log "Could not get lock $LOCK_FILE"; exit 1; }
        sync_once
    ) 9>"$LOCK_FILE"
}

# ---- daemon using inotify: sync shortly after files change ----
run_watch() {
    log "Watching $SRC for changes (debounce ${DEBOUNCE}s, full sync every ${FULL_SYNC_INTERVAL}s)."
    local fd
    # Start watching BEFORE the first sync so nothing changed during it is missed.
    exec {fd}< <(exec inotifywait -m -r -q \
        -e close_write,create,delete,move,attrib \
        --format '%w%f' "$SRC")

    local next_due=0 now rc burst_start line
    while true; do
        now=$(date +%s)
        if (( now >= next_due )); then
            if locked_sync; then
                next_due=$(( $(date +%s) + FULL_SYNC_INTERVAL ))
            else
                next_due=$(( $(date +%s) + RETRY_INTERVAL ))
            fi
            continue
        fi

        # Wait for a change, or until the next scheduled sync.
        read -r -t "$(( next_due - now ))" line <&"$fd"
        rc=$?
        if (( rc > 128 )); then
            continue                  # timed out: scheduled sync is due
        elif (( rc != 0 )); then
            die "inotifywait stopped unexpectedly (too many folders? see README)."
        fi

        # A change happened. Wait until things are quiet for DEBOUNCE seconds,
        # but no longer than MAX_DELAY in total.
        burst_start=$(date +%s)
        while (( $(date +%s) - burst_start < MAX_DELAY )); do
            read -r -t "$DEBOUNCE" line <&"$fd" || break
        done
        next_due=0                    # sync now
    done
}

# ---- daemon without inotify: sync every POLL_INTERVAL seconds ----
run_poll() {
    log "inotifywait not found; syncing every ${POLL_INTERVAL}s instead."
    while true; do
        locked_sync
        sleep "$POLL_INTERVAL"
    done
}

case "${1:-}" in
    --once)    locked_sync ;;
    --dry-run) DRY_RUN=1; locked_sync ;;
    "")
        if command -v inotifywait >/dev/null; then run_watch; else run_poll; fi ;;
    -h|--help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//' ;;
    *) die "Unknown option: $1 (try --help)" ;;
esac
