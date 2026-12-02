#!/usr/bin/env bash
# Daily backup of the vote database to backup01 (runs on app01).
set -euo pipefail

LOG=/var/log/vote-backup.log
REMOTE=vbackup@backup01
KEY=/root/.ssh/id_backup
COMPOSE=(docker compose -p vote -f /opt/vote/compose.yaml)
SSH_CMD="ssh -i ${KEY} -o BatchMode=yes -o StrictHostKeyChecking=accept-new"

exec >>"${LOG}" 2>&1

STAMP=$(date +%Y-%m-%d_%H%M%S)
WORK=$(mktemp -d /var/tmp/vote-backup.XXXXXX)
trap 'rm -rf "${WORK}"' EXIT
trap 'echo "$(date -Is) FAILED at line ${LINENO} (backup ${STAMP})"' ERR

mkdir "${WORK}/upload" "${WORK}/verify"
echo "$(date -Is) START backup ${STAMP}"

# 1. dump (pipefail makes a failing pg_dump fail the whole pipe)
"${COMPOSE[@]}" exec -T db pg_dump -U postgres postgres | gzip -9 >"${WORK}/upload/db.sql.gz"

# 2. sanity checks: a "silent" broken backup must not pass
gzip -t "${WORK}/upload/db.sql.gz"
if [ "$(stat -c %s "${WORK}/upload/db.sql.gz")" -lt 500 ]; then
    echo "dump is suspiciously small" >&2
    exit 1
fi
zcat "${WORK}/upload/db.sql.gz" | tail -n 5 | grep -q 'PostgreSQL database dump complete'

# 3. checksums
(cd "${WORK}/upload" && sha256sum db.sql.gz >SHA256SUMS)

# 4. upload and verify what really arrived
rsync -a -e "${SSH_CMD}" "${WORK}/upload/" "${REMOTE}:vote/${STAMP}/"
rsync -a -e "${SSH_CMD}" "${REMOTE}:vote/${STAMP}/" "${WORK}/verify/"
(cd "${WORK}/verify" && sha256sum -c SHA256SUMS)

echo "$(date -Is) OK backup ${STAMP}"
