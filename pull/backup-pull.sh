#!/usr/bin/env bash
# Pull-based backup: rsync a remote host's DATA into a local staging dir, dumping
# SQLite databases consistently first (online `.backup`, no torn live copies), then
# letting a snapshotting filesystem (ZFS/btrfs) own the point-in-time history instead
# of rsync --link-dest. A freshness marker is written ONLY on a fully successful run,
# so downstream monitoring can alert on a stale backup.
#
# Fill in the CONFIG block, then run on a schedule (see ../systemd/).
set -uo pipefail

# ---- CONFIG ----------------------------------------------------------------
REMOTE="root@backup-source.example.com"          # host to pull from
PORT=22
DEST="/tank/backup/source"                       # local staging dir (on a snapshotting FS)
TEXTFILE_DIR="/var/lib/prometheus/node-exporter" # node_exporter textfile dir; "" to disable
SNAPSHOT_CMD="/usr/sbin/sanoid --cron"           # run after a good pull; "" to skip

# SQLite DBs to dump consistently on the remote before rsync:
SQLITE_DBS=(
  /var/lib/app/app.db
)
# Paths to mirror, "remote_path  local_subdir" (--delete keeps an exact mirror;
# history lives in filesystem snapshots, not in copies here):
SYNC_PATHS=(
  "/var/www/     www"
  "/etc/app/     app-config"
  "/var/lib/app/ app-data"
)
# ----------------------------------------------------------------------------

SSH="ssh -p $PORT -o BatchMode=yes -o ConnectTimeout=20"
fail=0
log(){ echo "[$(date '+%F %T')] $*"; }
mkdir -p "$DEST"
log "=== backup-pull start ==="

# 1. consistent SQLite snapshots on the remote (avoids torn live copies)
for db in "${SQLITE_DBS[@]}"; do
  if $SSH "$REMOTE" "sqlite3 '$db' \".backup '$db.bak'\""; then log "dump ok  $(basename "$db")"
  else log "DUMP FAIL $db"; fail=1; fi
done

# 2. pull each path (--delete mirrors exactly; snapshots hold the history)
for pair in "${SYNC_PATHS[@]}"; do
  read -r remote sub <<<"$pair"
  mkdir -p "$DEST/$sub"
  if rsync -az --delete -e "$SSH" "$REMOTE:$remote" "$DEST/$sub/"; then log "ok   $remote"
  else log "FAIL $remote"; fail=1; fi
done

# 3. freshness marker (only on full success) -> node_exporter textfile -> alerting
if [ "$fail" -eq 0 ]; then
  ts=$(date +%s); echo "$ts" > "$DEST/.last_success"
  if [ -n "$TEXTFILE_DIR" ] && [ -d "$TEXTFILE_DIR" ]; then
    printf 'backup_pull_last_success_timestamp_seconds %s\n' "$ts" \
      > "$TEXTFILE_DIR/.backup_pull.tmp" && mv "$TEXTFILE_DIR/.backup_pull.tmp" "$TEXTFILE_DIR/backup_pull.prom"
  fi
  # snapshot AFTER a complete pull (never mid-rsync), then prune per retention
  [ -n "$SNAPSHOT_CMD" ] && { $SNAPSHOT_CMD >/dev/null 2>&1 && log "snapshot take+prune ok" || log "snapshot WARN"; }
  log "=== backup-pull OK ($ts) ==="; exit 0
else
  log "=== backup-pull FAILURES, freshness not updated ==="; exit 1
fi
