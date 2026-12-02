#!/usr/bin/env bash
# Keep only the 7 newest backups (runs on backup01 as vbackup).
set -euo pipefail

DIR=/srv/backups/vote
KEEP=7

mapfile -t all < <(find "${DIR}" -mindepth 1 -maxdepth 1 -type d -name '20??-??-??_??????' -printf '%f\n' | sort)
count=${#all[@]}
if ((count > KEEP)); then
    for d in "${all[@]:0:count-KEEP}"; do
        rm -rf -- "${DIR:?}/${d}"
    done
fi
