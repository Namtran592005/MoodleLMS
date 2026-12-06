#!/bin/bash
set -e

detect_ids() {
  if [ -n "${PUID:-}" ] && [ -n "${PGID:-}" ]; then
    echo "${PUID} ${PGID}"
    return
  fi
  for d in /var/www/html /var/www/moodledata /backup; do
    [ -d "$d" ] || continue
    u="$(stat -c %u "$d")"
    g="$(stat -c %g "$d")"
    if [ "$u" -ge 1000 ] 2>/dev/null; then
      echo "${u} ${g}"
      return
    fi
  done
  echo "1000 1000"
}

read -r U G <<< "$(detect_ids)"

if [ "$(id -u www-data)" != "$U" ] || [ "$(id -g www-data)" != "$G" ]; then
  echo "Chinh www-data -> ${U}:${G} (khop tai khoan host)"
  groupmod -o -g "$G" www-data
  usermod -o -u "$U" -g "$G" www-data
fi
echo "www-data = $(id -u www-data):$(id -g www-data)"

mkdir -p /var/www/moodledata /var/log/php \
         /logs/caddy /logs/mysql /logs/redis

chown -R "${U}:${G}" /logs/caddy /var/log/php 2>/dev/null || true
chown "${U}:${G}" /logs /backup 2>/dev/null || true
chown -R "${U}:${G}" /backup 2>/dev/null || true
find /backup -perm -o+w -type d -exec chmod 755 {} + 2>/dev/null || true
find /backup -perm -o+w -type f -exec chmod 644 {} + 2>/dev/null || true
for d in /logs/mysql /logs/redis; do
  if [ -d "$d" ]; then
    chgrp -R "${G}" "$d" 2>/dev/null || true
    chmod -R g+rwX "$d" 2>/dev/null || true
  fi
done
chmod -R a+rX /logs /var/log/php 2>/dev/null || true

ensure_owner() {
  dir="$1"
  [ -d "$dir" ] || return 0
  if [ -n "$(find "$dir" \( ! -user "$U" -o ! -group "$G" -o -perm -o+w \) -print -quit 2>/dev/null)" ]; then
    echo "Fixing ownership in $dir ..."
    chown -R "${U}:${G}" "$dir" || true
    find "$dir" -perm -o+w -type d -exec chmod 755 {} + 2>/dev/null || true
    find "$dir" -perm -o+w -type f -exec chmod u+rwX,go+r-w {} + 2>/dev/null || true
  fi
}
ensure_owner /var/www/html
ensure_owner /var/www/moodledata

if [ -f "/var/www/html/composer.json" ]; then
  echo "Installing Composer dependencies..."
  mkdir -p /tmp/composer && chown "${U}:${G}" /tmp/composer
  COMPOSER_HOME=/tmp/composer setpriv --reuid www-data --regid www-data --init-groups \
    composer install --no-dev --classmap-authoritative --no-interaction
fi

configure_php_fpm() {
  cpus="$(nproc 2>/dev/null || echo 2)"
  [ "$cpus" -ge 1 ] 2>/dev/null || cpus=2

  if [ -r /sys/fs/cgroup/cpu.max ]; then
    read -r quota period < /sys/fs/cgroup/cpu.max || true
    if [ -n "${quota:-}" ] && [ "$quota" != "max" ] && [ "${period:-0}" -gt 0 ] 2>/dev/null; then
      cpus=$(( (quota + period - 1) / period ))
    fi
  elif [ -r /sys/fs/cgroup/cpu/cpu.cfs_quota_us ]; then
    quota="$(cat /sys/fs/cgroup/cpu/cpu.cfs_quota_us 2>/dev/null || echo -1)"
    period="$(cat /sys/fs/cgroup/cpu/cpu.cfs_period_us 2>/dev/null || echo 0)"
    if [ "$quota" -gt 0 ] 2>/dev/null && [ "$period" -gt 0 ] 2>/dev/null; then
      cpus=$(( (quota + period - 1) / period ))
    fi
  fi
  [ "$cpus" -ge 1 ] 2>/dev/null || cpus=2

  host_mb="$(awk '/^MemTotal:/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null || true)"
  [ -n "$host_mb" ] && [ "$host_mb" -ge 512 ] 2>/dev/null || host_mb=4096

  limit_mb="$host_mb"
  if [ -r /sys/fs/cgroup/memory.max ]; then
    limit="$(cat /sys/fs/cgroup/memory.max 2>/dev/null || echo max)"
    if [ "$limit" != "max" ] && [ "$limit" -gt 0 ] 2>/dev/null; then
      limit_mb=$(( limit / 1024 / 1024 ))
    fi
  elif [ -r /sys/fs/cgroup/memory/memory.limit_in_bytes ]; then
    limit="$(cat /sys/fs/cgroup/memory/memory.limit_in_bytes 2>/dev/null || echo 0)"
    if [ "$limit" -gt 0 ] 2>/dev/null; then
      limit_mb=$(( limit / 1024 / 1024 ))
    fi
  fi
  if [ "$limit_mb" -le 0 ] || [ "$limit_mb" -gt $((host_mb * 4)) ]; then
    limit_mb="$host_mb"
  fi

  if [ -n "${MOODLE_MEM_RESERVE_MB:-}" ]; then
    reserve_mb="$MOODLE_MEM_RESERVE_MB"
  elif [ "$limit_mb" -lt $((host_mb * 9 / 10)) ]; then
    reserve_mb=256
  else
    reserve_mb=$((host_mb / 4))
    [ "$reserve_mb" -lt 1536 ] && reserve_mb=1536
    [ "$reserve_mb" -gt 2048 ] && reserve_mb=2048
  fi
  [ "$reserve_mb" -ge 0 ] 2>/dev/null || reserve_mb=1536
  [ "$reserve_mb" -lt "$limit_mb" ] || reserve_mb=$((limit_mb / 4))

  worker_mb="${MOODLE_WORKER_MEM_MB:-64}"
  [ "$worker_mb" -ge 16 ] 2>/dev/null || worker_mb=64

  by_cpu=$((cpus * 16))
  by_mem=$(( (limit_mb - reserve_mb) / worker_mb ))
  [ "$by_mem" -ge 1 ] 2>/dev/null || by_mem=1

  max_children="$by_mem"
  [ "$by_cpu" -lt "$max_children" ] && max_children="$by_cpu"
  [ "$max_children" -gt 150 ] && max_children=150
  [ "$max_children" -ge 2 ] 2>/dev/null || max_children=2

  fpm_children="${PHP_FPM_MAX_CHILDREN:-24}"
  case "$fpm_children" in
    *[!0-9]*|'')
      echo "[fpm] PHP_FPM_MAX_CHILDREN khong hop le, dung 24" >&2
      fpm_children=24
      ;;
  esac
  [ "$fpm_children" -ge 1 ] 2>/dev/null || fpm_children=1
  [ "$fpm_children" -gt "$max_children" ] && fpm_children="$max_children"

  start_servers=$((cpus * 2))
  [ "$start_servers" -lt 2 ] && start_servers=2
  [ "$start_servers" -gt "$fpm_children" ] && start_servers="$fpm_children"

  min_spare="$cpus"
  [ "$min_spare" -lt 2 ] && min_spare=2
  [ "$min_spare" -gt "$start_servers" ] && min_spare="$start_servers"

  max_spare=$((cpus * 4))
  [ "$max_spare" -lt 4 ] && max_spare=4
  [ "$max_spare" -gt "$fpm_children" ] && max_spare="$fpm_children"
  [ "$max_spare" -lt "$min_spare" ] && max_spare="$min_spare"
  [ "$start_servers" -gt "$max_spare" ] && max_spare="$start_servers"

  conf=/usr/local/etc/php-fpm.d/zz-moodle.conf
  cat > "$conf" <<EOF
[www]
user = www-data
group = www-data
listen = 0.0.0.0:9000
pm = dynamic
pm.max_children = ${fpm_children}
pm.start_servers = ${start_servers}
pm.min_spare_servers = ${min_spare}
pm.max_spare_servers = ${max_spare}
pm.max_requests = 500
request_terminate_timeout = 900s
catch_workers_output = yes
decorate_workers_output = no
clear_env = no
EOF
  chmod 644 "$conf"

  echo "[fpm] CPU=${cpus}, RAM=${limit_mb}MB, du phong=${reserve_mb}MB, ${worker_mb}MB/worker"
  echo "[fpm] pm.max_children=${fpm_children}, start=${start_servers}, min_spare=${min_spare}, max_spare=${max_spare}"

  if ! php-fpm -t >/tmp/php-fpm-test.log 2>&1; then
    echo "[fpm] Cau hinh PHP-FPM khong hop le:" >&2
    cat /tmp/php-fpm-test.log >&2
    exit 1
  fi
  rm -f /tmp/php-fpm-test.log
}

configure_timezone() {
  [ -n "${TZ:-}" ] || return 0
  conf=/usr/local/etc/php/conf.d/zz-timezone.ini
  printf '[Date]\ndate.timezone = %s\n' "$TZ" > "$conf"
  chmod 644 "$conf"
}

check_moodle_settings() {
  wwwroot="${MOODLE_WWWROOT:-http://localhost}"
  if [ "${APP_ENV:-production}" = "production" ]; then
    case "$wwwroot" in
      http://localhost|http://localhost/*|http://127.0.0.1|http://127.0.0.1/*)
        echo "[canh bao] MOODLE_WWWROOT=${wwwroot} trong moi truong production: dat ten mien that trong .env de tranh link, cookie va redirect sai." >&2
        ;;
    esac
  fi
  if [ "${MOODLE_SSLPROXY:-false}" = "true" ]; then
    case "$wwwroot" in
      https://*) ;;
      *) echo "[canh bao] MOODLE_SSLPROXY=true nhung MOODLE_WWWROOT khong bat dau bang https://." >&2 ;;
    esac
  fi
}

configure_php_fpm
configure_timezone
check_moodle_settings

echo "Starting PHP-FPM on 0.0.0.0:9000..."
exec php-fpm -F
