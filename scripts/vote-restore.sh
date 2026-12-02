#!/usr/bin/env bash
# Restore the vote database from backup01 (runs on app01).
# Usage: vote-restore.sh <YYYY-MM-DD_HHMMSS|latest>
set -euo pipefail

TARGET=${1:-}
if [ -z "${TARGET}" ]; then
    echo "usage: $0 <folder|latest>" >&2
    exit 2
fi

REMOTE=vbackup@backup01
KEY=/root/.ssh/id_backup
COMPOSE=(docker compose -p vote -f /opt/vote/compose.yaml)
SSH_CMD="ssh -i ${KEY} -o BatchMode=yes -o StrictHostKeyChecking=accept-new"
PATTERN='^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}$'

exec > >(tee -a /var/log/vote-restore.log) 2>&1

if [ "${TARGET}" = "latest" ]; then
    FOLDER=$(rsync -e "${SSH_CMD}" "${REMOTE}:vote/" | awk '{print $NF}' | grep -E "${PATTERN}" | sort | tail -n 1)
else
    FOLDER=${TARGET}
fi
if ! [[ "${FOLDER}" =~ ${PATTERN} ]]; then
    echo "no valid backup folder found: '${FOLDER}'" >&2
    exit 1
fi
echo "Restoring from ${FOLDER}"

WORK=$(mktemp -d /var/tmp/vote-restore.XXXXXX)
cleanup() {
    "${COMPOSE[@]}" up -d worker || true
    rm -rf "${WORK}"
}
trap cleanup EXIT

rsync -a -e "${SSH_CMD}" "${REMOTE}:vote/${FOLDER}/" "${WORK}/"
(cd "${WORK}" && sha256sum -c SHA256SUMS)

# make sure the database container is up (works even if the data dir was lost)
"${COMPOSE[@]}" up -d db
for _ in $(seq 1 60); do
    if "${COMPOSE[@]}" exec -T db pg_isready -U postgres -q; then
        break
    fi
    sleep 2
done
"${COMPOSE[@]}" exec -T db pg_isready -U postgres -q

# stop only the worker: vote keeps accepting votes into Redis and the worker drains them afterwards
"${COMPOSE[@]}" stop worker

{
    echo 'DROP SCHEMA public CASCADE; CREATE SCHEMA public;'
    zcat "${WORK}/db.sql.gz"
} | "${COMPOSE[@]}" exec -T db psql -v ON_ERROR_STOP=1 --single-transaction -q -U postgres -d postgres

echo "Restore of ${FOLDER} finished"
