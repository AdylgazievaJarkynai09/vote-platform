# vote-platform

Self-healing voting site (Docker Example Voting App) on two VirtualBox VMs.
Everything except the VMs and storage is automated with Ansible.

| VM | IP | Role |
|----|----|------|
| app01 | 192.168.56.10 | nginx + vote + result + worker + redis + db  |
| backup01 | 192.168.56.20 | receives backups in `/srv/backups/vote/`  |

## Структура репозитория

- `opt/vote/` - `compose.yaml` и `nginx/default.conf` (копируется в `/opt/vote`)
- `scripts/` - `vote-backup.sh`, `vote-restore.sh` (app01), `vote-prune.sh` (backup01)
- `systemd/` - `vote.service` (старт после перезагрузки), `vote-backup.service/.timer`, logrotate
- `storage/storage-setup.sh` - Часть A (LVM)
- `ansible/` - `inventory.ini`, `site.yml`
- `.github/workflows/ci.yml` - yamllint, shellcheck, `docker compose config`

## Сборка с нуля

### 1. Вручную (VirtualBox)
1. Две VM Ubuntu Server 24.04, адаптер 1 NAT, адаптер 2 Host-only (192.168.56.0/24).
   app01: 2 CPU / 3 GB / диск 25 GB + второй диск 10 GB (`sdb`). backup01: 1 CPU / 1 GB / 20 GB.
2. Пользователь с sudo, статические IP 192.168.56.10 и .20 на host-only адаптере.
3. SSH по ключу с машины Ansible на обе VM (`ssh-copy-id user@192.168.56.10` и `.20`).
4. Snapshot обеих VM сразу после установки.
5. Windows: в `C:\Windows\System32\drivers\etc\hosts` добавить `192.168.56.10 vote.lab result.lab`.

### 2. Хранилище (Часть A, делается руками на app01 ДО Docker)

```bash
sudo pvcreate /dev/sdb
sudo vgcreate vg_data /dev/sdb
sudo lvcreate -L 5G -n lv_docker vg_data
sudo lvcreate -L 2G -n lv_pgdata vg_data
sudo mkfs.ext4 /dev/vg_data/lv_docker
sudo mkfs.ext4 /dev/vg_data/lv_pgdata
sudo mkdir -p /var/lib/docker /srv/pgdata
echo "UUID=$(sudo blkid -s UUID -o value /dev/vg_data/lv_docker) /var/lib/docker ext4 defaults,nofail 0 2" | sudo tee -a /etc/fstab
echo "UUID=$(sudo blkid -s UUID -o value /dev/vg_data/lv_pgdata) /srv/pgdata ext4 defaults,nofail 0 2" | sudo tee -a /etc/fstab
sudo systemctl daemon-reload && sudo mount -a
findmnt /var/lib/docker /srv/pgdata
sudo vgs vg_data        # VFree >= 2 GB
```

То же самое одним скриптом: `sudo bash storage/storage-setup.sh`.

### 3. Ansible

```bash
sudo apt install ansible           # или pip install ansible
ansible-galaxy collection install ansible.posix
git clone https://github.com/<you>/vote-platform && cd vote-platform/ansible
# в inventory.ini поменять ansible_user на своего sudo-пользователя
ansible-playbook site.yml -K       # первый запуск
ansible-playbook site.yml -K       # второй: changed=0
```

Playbook ставит Docker, копирует `/opt/vote`, поднимает приложение, создаёт ключ
`/root/.ssh/id_backup`, пользователя `vbackup`, ограниченный `authorized_keys`
(`command="/usr/bin/rrsync /srv/backups",restrict`), скрипты, таймеры и очистку старых бэкапов.

### 4. Проверка
- `http://vote.lab` и `http://result.lab` (счётчик обновляется сам).
- `sudo ./check_platform_lite.sh`
- Ручной бэкап: `sudo systemctl start vote-backup.service; tail /var/log/vote-backup.log`
- Восстановление: `sudo /usr/local/sbin/vote-restore.sh latest`

## Как это устроено
- **Перезагрузка:** `restart: unless-stopped` + `vote.service` (enabled) + drop-in
  `docker.service.d/mounts.conf` с `RequiresMountsFor`, чтобы Docker и БД не стартовали на пустом диске
  при неудавшемся mount (`nofail`).
- **Бэкап:** `pg_dump | gzip`, проверки (`gzip -t`, размер, строка "dump complete"), `SHA256SUMS`,
  `rsync` на backup01, затем скачивание обратно и проверка контрольных сумм. Любая ошибка -> `set -euo pipefail` -> exit != 0.
- **Restore:** проверка SHA256, остановка только worker (голоса копятся в Redis), пересоздание схемы `public`
  и загрузка дампа в одной транзакции, затем старт worker.
- **Хранение 7 бэкапов:** cron пользователя `vbackup` на backup01 запускает `vote-prune.sh` в 03:30.

## Шпаргалка для хаос-защиты
| Симптом | Куда смотреть |
|---------|---------------|
| Диск полон | `df -h`, `du -xh /var/lib/docker /var/log \| sort -h \| tail`, `docker system df`, `lvextend -r` (в vg_data есть свободное место) |
| База потеряна | `ls /srv/pgdata/data`, `docker compose logs db`, `vote-restore.sh latest` |
| Сломан конфиг | `docker compose -f /opt/vote/compose.yaml config`, `docker exec vote-nginx-1 nginx -t`, восстановить из Git: `ansible-playbook site.yml -K` |
| Остановлен сервис | `docker compose -p vote ps`, `systemctl status docker vote.service`, `journalctl -u docker` |
| Проблема после reboot | `findmnt`, `/etc/fstab`, `systemctl is-enabled docker vote.service vote-backup.timer` |
| Бэкап молча сломан | `systemctl list-timers`, `tail /var/log/vote-backup.log`, `ls -l /root/.ssh`, `ssh -i /root/.ssh/id_backup vbackup@backup01`, размер `db.sql.gz` |

Шаблон записки: `docs/incident-template.md`.
