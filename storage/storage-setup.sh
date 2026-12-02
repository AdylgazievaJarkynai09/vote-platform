#!/usr/bin/env bash
# Part A: LVM on /dev/sdb, mounts by UUID with nofail. Run once on app01 as root, BEFORE installing Docker.
set -euo pipefail

DISK=/dev/sdb

if vgs vg_data >/dev/null 2>&1; then
    echo "vg_data already exists, nothing to do"
    exit 0
fi

pvcreate "${DISK}"
vgcreate vg_data "${DISK}"
lvcreate -L 5G -n lv_docker vg_data
lvcreate -L 2G -n lv_pgdata vg_data
mkfs.ext4 /dev/vg_data/lv_docker
mkfs.ext4 /dev/vg_data/lv_pgdata

mkdir -p /var/lib/docker /srv/pgdata
for pair in "lv_docker:/var/lib/docker" "lv_pgdata:/srv/pgdata"; do
    lv=${pair%%:*}
    mp=${pair##*:}
    uuid=$(blkid -s UUID -o value "/dev/vg_data/${lv}")
    grep -q "${uuid}" /etc/fstab || echo "UUID=${uuid} ${mp} ext4 defaults,nofail 0 2" >>/etc/fstab
done
systemctl daemon-reload
mount -a
findmnt /var/lib/docker /srv/pgdata
vgs vg_data
