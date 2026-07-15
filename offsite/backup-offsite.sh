#!/usr/bin/env bash
# Offsite tier of 3-2-1: borg-push the local staging dir to an encrypted, deduplicated
# remote repository. The local snapshot tier holds fine-grained history; this coarse
# offsite tier survives a site loss. Schedule it off the pull's top-of-hour so they
# never overlap.
set -uo pipefail

SRC="/tank/backup/source"                         # what the pull produced
REPO="user@offsite.example.com:./backup.borg"
TEXTFILE_DIR="/var/lib/prometheus/node-exporter"
export BORG_PASSPHRASE="$(cat /root/.borg-passphrase)"   # passphrase from a file, never inline
export BORG_RSH="ssh -p 23 -i /root/.ssh/id_ed25519 -o BatchMode=yes"
log(){ echo "[$(date '+%F %T')] $*"; }

log "=== offsite (borg) start ==="
borg create --stats --compression zstd,3 "$REPO::backup-{now}" "$SRC" 2>&1 | tail -4
rc=${PIPESTATUS[0]}
if [ "$rc" -ne 0 ]; then log "=== borg create FAILED (rc=$rc) ==="; exit 1; fi
log "archive created"

borg prune --list --glob-archives 'backup-*' --keep-daily 7 --keep-weekly 4 --keep-monthly 6 "$REPO" 2>&1 | tail -2

ts=$(date +%s)
if [ -d "$TEXTFILE_DIR" ]; then
  printf 'backup_offsite_last_success_timestamp_seconds %s\n' "$ts" \
    > "$TEXTFILE_DIR/.backup_offsite.tmp" && mv "$TEXTFILE_DIR/.backup_offsite.tmp" "$TEXTFILE_DIR/backup_offsite.prom"
fi
log "=== offsite OK ($ts) ==="
