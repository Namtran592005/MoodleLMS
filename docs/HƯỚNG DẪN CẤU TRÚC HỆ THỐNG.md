```text
moodle/
├── .dockerignore
├── .env.example
├── .gitignore
├── Caddyfile
├── LICENSE-EE.md
├── LIMITATIONS.md
├── LIMITATIONS.vi.md
├── NOTES.md
├── NOTES.vi.md
├── README.md
├── README.vi.md
├── docker-compose.yml
├── caddy/
│   └── Dockerfile
├── cron/
│   └── crontab
├── php/
│   ├── Dockerfile
│   └── entrypoint.sh
├── moodle/
│   └── config.php
├── backup/
├── docs/
├── logs/
├── moodledata/
└── scripts/
    ├── fix-perms.sh
    ├── images-load.sh
    ├── images-save.sh
    ├── log-clean.sh
    ├── log-rotate.sh
    ├── restic-backup.sh
    ├── restic-clean.sh
    ├── restic-export.sh
    ├── restic-job.sh
    └── restic-restore.sh
```

docker-compose.yml

```yaml
x-logging: &default-logging
  driver: json-file
  options:
    max-size: "10m"
    max-file: "3"

services:
  caddy:
    image: moodle-caddy:2.11
    build:
      context: ./caddy
    container_name: moodle_caddy
    restart: always
    logging: *default-logging
    environment:
      TZ: ${TZ:-Asia/Ho_Chi_Minh}
    healthcheck:
      test: ["CMD", "wget", "-q", "--spider", "http://127.0.0.1:2019/config/"]
      interval: 30s
      timeout: 5s
      retries: 3
      start_period: 10s
    entrypoint: ["/bin/sh", "-c"]
    command:
      - |
        set -e
        mkdir -p /var/log/caddy
        touch /var/log/caddy/access.log
        chmod 644 /var/log/caddy/access.log
        exec caddy run --config /etc/caddy/Caddyfile --adapter caddyfile
    ports:
      - "80:80"
      - "443:443"
      - "443:443/udp"
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile:ro
      - ./moodle/public:/var/www/html/public:ro
      - ./logs/caddy:/var/log/caddy
      - moodle_caddy_data:/data
      - moodle_caddy_config:/config
    networks:
      - moodle_net
    depends_on:
      moodle:
        condition: service_healthy

  db:
    image: mariadb:12.3
    container_name: moodle_db
    restart: always
    logging: *default-logging
    healthcheck:
      test: ["CMD-SHELL", "healthcheck.sh --connect --innodb_initialized"]
      interval: 30s
      timeout: 5s
      retries: 5
      start_period: 60s
    user: "0:0"
    entrypoint: ["/bin/sh", "-c"]
    command:
      - |
        set -e
        mkdir -p /var/log/mysql
        chown -R mysql /var/log/mysql 2>/dev/null || true
        chmod 2770 /var/log/mysql 2>/dev/null || true
        LOGOPT="--log-error=/var/log/mysql/error.log"
        if ! gosu mysql sh -c 'touch /var/log/mysql/.wtest' 2>/dev/null; then
          echo "[db] CANH BAO: khong ghi duoc /var/log/mysql -> log ra stdout" >&2
          LOGOPT=""
        fi
        rm -f /var/log/mysql/.wtest 2>/dev/null || true
        exec docker-entrypoint.sh mariadbd \
          --character-set-server=utf8mb4 \
          --collation-server=utf8mb4_unicode_ci \
          --max-allowed-packet=128M \
          --innodb-flush-log-at-trx-commit=1 \
          --innodb-buffer-pool-size=${MARIADB_INNODB_BUFFER_POOL_SIZE:-128M} \
          --sync-binlog=1 \
          --log-bin=/var/lib/mysql/mysql-bin \
          --server-id=1 \
          --binlog-format=MIXED \
          --max-binlog-size=256M \
          --binlog-expire-logs-seconds=604800 \
          --thread-handling=pool-of-threads \
          --thread-pool-size=${MARIADB_THREAD_POOL_SIZE:-4} \
          --thread-pool-max-threads=${MARIADB_THREAD_POOL_MAX:-64} \
          --performance-schema=OFF \
          --skip-name-resolve \
          --userstat=OFF \
          --feedback=OFF \
          --partition=OFF \
          --sequence=OFF \
          $$LOGOPT
    environment:
      TZ: ${TZ:-Asia/Ho_Chi_Minh}
      MARIADB_ROOT_PASSWORD: ${MARIADB_ROOT_PASSWORD}
      MARIADB_DATABASE: ${MOODLE_DB_NAME}
      MARIADB_USER: ${MOODLE_DB_USER}
      MARIADB_PASSWORD: ${MOODLE_DB_PASSWORD}
    volumes:
      - moodle_data:/var/lib/mysql
      - ./logs/mysql:/var/log/mysql
    networks:
      - moodle_net

  redis:
    image: redis:8.12
    container_name: moodle_redis
    restart: always
    logging: *default-logging
    healthcheck:
      test: ["CMD-SHELL", "REDISCLI_AUTH=\"$$REDIS_PASSWORD\" redis-cli ping | grep -q PONG"]
      interval: 30s
      timeout: 5s
      retries: 5
      start_period: 10s
    user: "0:0"
    entrypoint: ["/bin/sh", "-c"]
    command:
      - |
        set -e
        mkdir -p /var/log/redis
        chown -R redis /var/log/redis 2>/dev/null || true
        chmod 2770 /var/log/redis 2>/dev/null || true
        LOGOPT="--logfile /var/log/redis/redis.log"
        if ! setpriv --reuid redis --regid redis --clear-groups touch /var/log/redis/.wtest 2>/dev/null; then
          echo "[redis] CANH BAO: khong ghi duoc /var/log/redis -> log ra stdout" >&2
          LOGOPT=""
        fi
        rm -f /var/log/redis/.wtest 2>/dev/null || true
        exec docker-entrypoint.sh redis-server \
          --requirepass "${REDIS_PASSWORD}" \
          --appendonly yes \
          --maxmemory 256mb \
          --maxmemory-policy allkeys-lru \
          $$LOGOPT
    environment:
      TZ: ${TZ:-Asia/Ho_Chi_Minh}
      REDIS_PASSWORD: ${REDIS_PASSWORD}
    volumes:
      - ./logs/redis:/var/log/redis
      - moodle_redis_data:/data
    networks:
      - moodle_net

  moodle:
    image: moodle-web:5.3
    build:
      context: ./php
      args:
        PUID: ${PUID:-1000}
        PGID: ${PGID:-1000}
    container_name: moodle_web
    restart: always
    logging: *default-logging
    healthcheck:
      test: ["CMD-SHELL", "timeout 2 bash -c '</dev/tcp/127.0.0.1/9000'"]
      interval: 30s
      timeout: 5s
      retries: 5
      start_period: 120s
    expose:
      - "9000"
    volumes:
      - ./moodle:/var/www/html
      - ./moodledata:/var/www/moodledata
      - ./backup:/backup
      - ./scripts:/scripts:ro
      - ./logs/php:/var/log/php
      - ./logs:/logs
      - ./scripts/log-rotate.sh:/usr/local/bin/log-rotate.sh:ro
      - ./php/entrypoint.sh:/usr/local/bin/entrypoint.sh:ro
    entrypoint: ["/bin/bash", "/usr/local/bin/entrypoint.sh"]
    environment:
      TZ: ${TZ:-Asia/Ho_Chi_Minh}
      PUID: ${PUID:-}
      PGID: ${PGID:-}
      MOODLE_DB_HOST: ${MOODLE_DB_HOST:-db}
      MOODLE_DB_NAME: ${MOODLE_DB_NAME}
      MOODLE_DB_USER: ${MOODLE_DB_USER}
      MOODLE_DB_PASSWORD: ${MOODLE_DB_PASSWORD}
      MOODLE_WWWROOT: ${MOODLE_WWWROOT:-http://localhost}
      MOODLE_SSLPROXY: ${MOODLE_SSLPROXY:-false}
      APP_ENV: ${APP_ENV:-production}
      RESTIC_REPOSITORY: ${RESTIC_REPOSITORY:-/backup/restic}
      RESTIC_PASSWORD: ${RESTIC_PASSWORD}
      PHP_FPM_MAX_CHILDREN: ${PHP_FPM_MAX_CHILDREN:-24}
      MOODLE_WORKER_MEM_MB: ${MOODLE_WORKER_MEM_MB:-64}
      MOODLE_MEM_RESERVE_MB: ${MOODLE_MEM_RESERVE_MB:-}
    depends_on:
      db:
        condition: service_healthy
      redis:
        condition: service_healthy
    networks:
      - moodle_net

  cron:
    image: moodle-web:5.3
    container_name: moodle_cron
    restart: always
    logging: *default-logging
    read_only: true
    cap_drop:
      - ALL
    cap_add:
      - CHOWN
      - DAC_OVERRIDE
      - FOWNER
      - SETGID
      - SETUID
    security_opt:
      - no-new-privileges:true
    mem_limit: 1g
    memswap_limit: 1g
    pids_limit: 128
    tmpfs:
      - /tmp
    entrypoint: ["/usr/local/bin/supercronic", "-inotify", "/etc/moodle-crontab"]
    healthcheck:
      test: ["CMD-SHELL", "pgrep -x supercronic >/dev/null"]
      interval: 30s
      timeout: 5s
      retries: 3
      start_period: 10s
    environment:
      TZ: ${TZ:-Asia/Ho_Chi_Minh}
      PUID: ${PUID:-}
      PGID: ${PGID:-}
      MOODLE_DB_HOST: ${MOODLE_DB_HOST:-db}
      MOODLE_DB_NAME: ${MOODLE_DB_NAME}
      MOODLE_DB_USER: ${MOODLE_DB_USER}
      MOODLE_DB_PASSWORD: ${MOODLE_DB_PASSWORD}
      RESTIC_REPOSITORY: ${RESTIC_REPOSITORY:-/backup/restic}
      RESTIC_PASSWORD: ${RESTIC_PASSWORD}
      RESTIC_CACHE_DIR: /tmp/restic-cache
    depends_on:
      db:
        condition: service_healthy
      redis:
        condition: service_healthy
      moodle:
        condition: service_healthy
    volumes:
      - ./moodle:/var/www/html
      - ./moodledata:/var/www/moodledata
      - ./backup:/backup
      - ./scripts:/scripts:ro
      - ./logs:/logs
      - ./logs/php:/var/log/php
      - ./scripts/log-rotate.sh:/usr/local/bin/log-rotate.sh:ro
      - ./cron/crontab:/etc/moodle-crontab:ro
    networks:
      - moodle_net

volumes:
  moodle_data:
    name: moodle_data
  moodle_caddy_data:
    name: moodle_caddy_data
  moodle_caddy_config:
    name: moodle_caddy_config
  moodle_redis_data:
    name: moodle_redis_data

networks:
  moodle_net:
    name: moodle_net
    driver: bridge
```
Caddyfile

```text
{
	servers {
		trusted_proxies static private_ranges 173.245.48.0/20 103.21.244.0/22 103.22.200.0/22 103.31.4.0/22 141.101.64.0/18 108.162.192.0/18 190.93.240.0/20 188.114.96.0/20 197.234.240.0/22 198.41.128.0/17 162.158.0.0/15 104.16.0.0/13 104.24.0.0/14 172.64.0.0/13 131.0.72.0/22 2400:cb00::/32 2606:4700::/32 2803:f800::/32 2405:b500::/32 2405:8100::/32 2a06:98c0::/29 2c0f:f248::/32
		trusted_proxies_strict
		client_ip_headers CF-Connecting-IP X-Forwarded-For
	}
}

:80 {
	tls {
		key_type p384
		# curves x25519mlkem768 secp384r1 x25519 secp256r1
	}
	@https {
		protocol https
	}
	header @https Strict-Transport-Security "max-age=31536000; includeSubDomains; preload"

	handle {
		encode gzip

		header {
			Server "LMS-System"
			X-Content-Type-Options "nosniff"
			Referrer-Policy "strict-origin-when-cross-origin"
			Cross-Origin-Opener-Policy "same-origin"
			Permissions-Policy "unload=*"
			-Via
			Content-Security-Policy "default-src 'self'; base-uri 'self'; object-src 'none'; frame-ancestors 'self'; form-action 'self'; script-src 'self' 'unsafe-inline' 'unsafe-eval' https://www.youtube.com; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob: https://img.youtube.com; font-src 'self' data:; media-src 'self' blob: data:; connect-src 'self' blob:; frame-src 'self' https://www.youtube.com https://www.youtube-nocookie.com; worker-src 'self' blob:; manifest-src 'self'"
		}

		rate_limit {
			zone login {
				match {
					method POST
					path /login/index.php /login/token.php
				}
				key {http.vars.client_ip}
				events 500
				window 1m
				ipv6_prefix 64
			}
		}

		request_body {
			max_size 200MB
		}

		root * /var/www/html/public

		# Webroot rules: deny rules, index handling and the r.php router
		# fallback for missing paths.
		@hidden {
			path /.*
			not path /.well-known/*
		}
		@denyExt path *.bak *.config *.sql *.fla *.psd *.ini *.log *.sh *.inc *.swp *.dist
		@denyName path */install.xml */environment.xml */role_schema.xml */thirdpartylibs.xml */apis.json */licenses.json
		@denySchema path *.schema.json
		@denyLib path /lib/db/* /lib/tests/* /lib/phpunit/*

		@dirNoSlash {
			file {path}/index.php
			not path */
		}
		@dirSlash {
			path */
			file {path}index.php
		}
		@php path_regexp \.php($|/)
		@missingOnDisk {
			not file {
				try_files {path} {path}/
				split_path .php
			}
		}
		@favicon {
			path *.ico
			file {path}
		}
		@staticOther {
			file {path}
			not path *.php *.ico
		}

		route {
			respond @hidden 404
			respond @denyExt 403
			respond @denyName 403
			respond @denySchema 403
			respond @denyLib 404

			redir @dirNoSlash {path}/ 308
			rewrite @dirSlash {path}index.php
			rewrite @missingOnDisk /r.php{path}

			header @favicon Cache-Control "max-age=31536000"
			header @staticOther Cache-Control "max-age=2592000"

			reverse_proxy @php moodle:9000 {
				transport fastcgi {
					root /var/www/html/public
					split .php
					env REMOTE_ADDR {http.request.remote.host}
				}
			}

			file_server
		}
	}

	handle_errors {
		header {
			Server "LMS-System"
			-Via
		}
		respond "{err.status_code} {err.status_text}" {err.status_code}
	}

	log {
		output file /var/log/caddy/access.log {
			roll_size 100mb
			roll_keep 30
			roll_keep_for 720h
		}
		format json
	}
}
```
caddy/Dockerfile

```dockerfile
FROM caddy:2.11-builder-alpine AS builder

RUN xcaddy build v2.11.9 --with github.com/mholt/caddy-ratelimit

FROM caddy:2.11-alpine

RUN apk add --no-cache tzdata

COPY --from=builder /usr/bin/caddy /usr/bin/caddy
```
.env.example

```text
# MariaDB root password, used only inside the db container.
MARIADB_ROOT_PASSWORD=CHANGE_THIS_ROOT_PASSWORD
MOODLE_DB_HOST=db
MOODLE_DB_NAME=moodle
MOODLE_DB_USER=moodle_user
MOODLE_DB_PASSWORD=CHANGE_THIS_DB_PASSWORD

REDIS_PASSWORD=CHANGE_THIS_REDIS_PASSWORD

RESTIC_PASSWORD=CHANGE_THIS_RESTIC_PASSWORD
RESTIC_REPOSITORY=/backup/restic

# Tuning for 4 vCPU / 8 GB RAM
PHP_FPM_MAX_CHILDREN=24
MOODLE_MEM_RESERVE_MB=
MOODLE_WORKER_MEM_MB=64
MARIADB_THREAD_POOL_SIZE=4
MARIADB_THREAD_POOL_MAX=64
MARIADB_INNODB_BUFFER_POOL_SIZE=1G

TZ=Asia/Ho_Chi_Minh
APP_ENV=production
MOODLE_WWWROOT=http://localhost
MOODLE_SSLPROXY=false

COMPOSE_PROJECT_NAME=moodle

PUID=1000
PGID=1000
```
cron/crontab

```text
* * * * * setpriv --reuid www-data --regid www-data --init-groups php /var/www/html/admin/cli/cron.php --keep-alive=0
0 0 * * * sh /usr/local/bin/log-rotate.sh
0 2 * * * nice -n 19 sh /scripts/restic-job.sh
```
php/Dockerfile

```dockerfile
FROM php:8.5-fpm

ARG PUID=1000
ARG PGID=1000

RUN apt-get update && apt-get install -y \
    util-linux procps \
    locales \
    libpng-dev libjpeg-dev libfreetype6-dev \
    libzip-dev libicu-dev libxml2-dev libxslt1-dev \
    libonig-dev libsodium-dev zlib1g-dev \
    git unzip ghostscript restic mariadb-client \
    && rm -rf /var/lib/apt/lists/*

RUN set -eux; \
    groupmod -o -g "${PGID}" www-data; \
    usermod -o -u "${PUID}" -g "${PGID}" www-data; \
    id www-data

RUN echo "en_US.UTF-8 UTF-8" > /etc/locale.gen \
    && echo "en_AU.UTF-8 UTF-8" >> /etc/locale.gen \
    && echo "vi_VN.UTF-8 UTF-8" >> /etc/locale.gen \
    && echo "km_KH.UTF-8 UTF-8" >> /etc/locale.gen \
    && locale-gen

ENV LANG=en_US.UTF-8 \
    LANGUAGE=en_US:en \
    LC_ALL=en_US.UTF-8

COPY --from=composer:latest /usr/bin/composer /usr/bin/composer

ARG PHPREDIS_VERSION=6.3.0

# Prefer the pinned source tarball. If GitHub is unreachable, fall back to PIE
# (Packagist metadata), then to PECL as the last resort.
RUN set -eux; \
    if curl -fsSL --retry 3 --retry-delay 2 -o /tmp/phpredis.tar.gz \
        "https://github.com/phpredis/phpredis/archive/refs/tags/${PHPREDIS_VERSION}.tar.gz"; then \
        mkdir -p /tmp/phpredis; \
        tar -xzf /tmp/phpredis.tar.gz -C /tmp/phpredis --strip-components=1; \
        cd /tmp/phpredis; \
        phpize; \
        ./configure; \
        make -j"$(nproc)"; \
        make install; \
        cd /; \
        rm -rf /tmp/phpredis /tmp/phpredis.tar.gz; \
    else \
        echo "[php] GitHub tarball khong truy cap duoc, thu PIE" >&2; \
        if ! command -v pie >/dev/null 2>&1; then \
            if curl -fsSL --retry 3 --retry-delay 2 -o /tmp/pie.phar \
                "https://github.com/php/pie/releases/latest/download/pie.phar"; then \
                install -m 0755 /tmp/pie.phar /usr/local/bin/pie; \
                rm -f /tmp/pie.phar; \
            fi; \
        fi; \
        if command -v pie >/dev/null 2>&1 \
            && pie install --no-interaction "phpredis/phpredis:${PHPREDIS_VERSION}"; then \
            echo "[php] cai redis bang PIE thanh cong" >&2; \
        else \
            echo "[php] PIE that bai, cai redis qua pecl" >&2; \
            pecl install redis; \
        fi; \
    fi; \
    php -m | grep -qi '^redis$' || docker-php-ext-enable redis

ARG SUPERCRONIC_VERSION=v0.2.52
ARG SUPERCRONIC_ASSET=supercronic-linux-amd64
ARG SUPERCRONIC_SHA1SUM=ceb24d8f00dd413eae87e7ff0b3b10d065acbf98

RUN set -eux; \
    curl -fsSL --retry 3 --retry-delay 2 -o /tmp/supercronic \
        "https://github.com/aptible/supercronic/releases/download/${SUPERCRONIC_VERSION}/${SUPERCRONIC_ASSET}"; \
    echo "${SUPERCRONIC_SHA1SUM}  /tmp/supercronic" | sha1sum -c -; \
    install -m 0755 /tmp/supercronic /usr/local/bin/supercronic; \
    rm -f /tmp/supercronic

RUN docker-php-ext-configure gd --with-freetype --with-jpeg \
    && docker-php-ext-install -j$(nproc) \
    gd mysqli zip intl soap xsl mbstring exif bcmath sockets

# Only the pool generated by entrypoint.sh runs; drop the stock pool files.
RUN rm -f /usr/local/etc/php-fpm.d/*.conf

RUN { \
    echo 'expose_php=Off'; \
    echo 'display_errors=Off'; \
    echo 'display_startup_errors=Off'; \
    echo 'log_errors=On'; \
    echo 'error_reporting=E_ALL & ~E_DEPRECATED & ~E_STRICT'; \
    echo 'error_log=/var/log/php/error.log'; \
    echo 'upload_max_filesize=200M'; \
    echo 'post_max_size=200M'; \
    echo 'max_input_vars=10000'; \
    echo 'memory_limit=1G'; \
    echo 'max_execution_time=300'; \
    echo 'zend.exception_ignore_args=On'; \
    echo 'opcache.enable=1'; \
    echo 'opcache.memory_consumption=256'; \
    echo 'opcache.interned_strings_buffer=16'; \
    echo 'opcache.max_accelerated_files=20000'; \
    echo 'opcache.validate_timestamps=0'; \
    echo 'opcache.jit=tracing'; \
    echo 'opcache.jit_buffer_size=100M'; \
    } > /usr/local/etc/php/conf.d/moodle-optimizations.ini

COPY entrypoint.sh /usr/local/bin/
RUN chmod +x /usr/local/bin/entrypoint.sh

WORKDIR /var/www/html
EXPOSE 9000
STOPSIGNAL SIGTERM
ENTRYPOINT ["entrypoint.sh"]
```
php/entrypoint.sh

```bash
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
```
moodle/config.php

```php
<?php

unset($CFG);
global $CFG;
$CFG = new stdClass();

$CFG->dbtype    = 'mariadb';
$CFG->dblibrary = 'native';
$CFG->dbhost    = getenv('MOODLE_DB_HOST') ?: 'db';
$CFG->dbname    = getenv('MOODLE_DB_NAME') ?: 'moodle';
$CFG->dbuser    = getenv('MOODLE_DB_USER') ?: 'moodle_user';
$CFG->dbpass    = getenv('MOODLE_DB_PASSWORD') ?: '';
$CFG->prefix    = 'mdl_';
$CFG->dboptions = array (
  'dbpersist' => 0,
  'dbport' => 3306,
  'dbsocket' => '',
  'dbcollation' => 'utf8mb4_unicode_ci',
);

$CFG->wwwroot   = getenv('MOODLE_WWWROOT') ?: 'http://localhost';
$CFG->dataroot  = '/var/www/moodledata';
$CFG->admin     = 'admin';

$CFG->routerconfigured = true;
if (getenv('MOODLE_SSLPROXY') === 'true') {
    $CFG->sslproxy = true;
}

$CFG->directorypermissions = 0755;

$CFG->cachejs = true;

require_once(__DIR__ . '/lib/setup.php');
```
scripts/restic-job.sh

```bash
#!/bin/sh
# Sao luu moodledata bang restic.
# Chay trong container moodle: RESTIC_PASSWORD lay tu .env,
# repo dat tai /backup/restic (bind mount ./backup).
set -eu

: "${RESTIC_PASSWORD:?RESTIC_PASSWORD chua duoc dat trong .env}"
: "${MOODLE_DB_HOST:?MOODLE_DB_HOST chua duoc dat}"
: "${MOODLE_DB_NAME:?MOODLE_DB_NAME chua duoc dat}"
: "${MOODLE_DB_USER:?MOODLE_DB_USER chua duoc dat}"
: "${MOODLE_DB_PASSWORD:?MOODLE_DB_PASSWORD chua duoc dat}"

DATA=/var/www/moodledata
DUMP_DIR=/backup/dbdump
DUMP="$DUMP_DIR/moodle.sql"
TMP="$DUMP.tmp"
export RESTIC_REPOSITORY="${RESTIC_REPOSITORY:-/backup/restic}"
export RESTIC_PASSWORD

case "$RESTIC_REPOSITORY" in
    /*) mkdir -p "$RESTIC_REPOSITORY" ;;
esac

mkdir -p "$DUMP_DIR"
umask 077

OWNER="${PUID:-1000}:${PGID:-1000}"
cleanup() {
    rm -f "$TMP" "$DUMP"
    case "$RESTIC_REPOSITORY" in
        /*) chown -R "$OWNER" "$RESTIC_REPOSITORY" 2>/dev/null || true ;;
    esac
}
trap cleanup EXIT INT TERM

if ! restic snapshots >/dev/null 2>&1; then
    echo "[restic] khoi tao repo $RESTIC_REPOSITORY"
    restic init
fi

echo "[restic] dump $MOODLE_DB_NAME tu $MOODLE_DB_HOST"
if ! MYSQL_PWD="$MOODLE_DB_PASSWORD" mariadb-dump \
    -h "$MOODLE_DB_HOST" -u "$MOODLE_DB_USER" --skip-ssl \
    --default-character-set=utf8mb4 --single-transaction --quick \
    --skip-lock-tables --no-tablespaces --routines --events \
    --triggers "$MOODLE_DB_NAME" > "$TMP"; then
    echo "[restic] dump that bai, giu nguyen ban cu" >&2
    exit 1
fi

if [ ! -s "$TMP" ] || ! grep -q 'CREATE TABLE' "$TMP"; then
    echo "[restic] dump rong hoac thieu bang, giu nguyen ban cu" >&2
    exit 1
fi
mv "$TMP" "$DUMP"
echo "[restic] dump xong $(du -h "$DUMP" | cut -f1)"

echo "[restic] bat dau $(date -u '+%F %T UTC')"
restic backup "$DUMP_DIR" \
    --host moodle \
    --tag db

restic backup "$DATA" \
    --host moodle \
    --tag files \
    --exclude=/var/www/moodledata/cache \
    --exclude=/var/www/moodledata/localcache \
    --exclude=/var/www/moodledata/temp \
    --exclude=/var/www/moodledata/sessions \
    --exclude=/var/www/moodledata/muc \
    --exclude=/var/www/moodledata/environment \
    --exclude=/var/www/moodledata/antivirus_quarantine \
    --exclude=/var/www/moodledata/trashdir

echo "[restic] don ban cu: 7 ban ngay, 4 ban tuan moi tag"
restic forget \
    --host moodle \
    --group-by host \
    --tag db \
    --keep-daily 7 \
    --keep-weekly 4
restic forget \
    --host moodle \
    --group-by host \
    --tag files \
    --keep-daily 7 \
    --keep-weekly 4
restic prune
echo "[restic] xong $(date -u '+%F %T UTC')"
```
scripts/restic-backup.sh

```bash
#!/bin/bash
set -e

# Usage: bash scripts/restic-backup.sh
# Chay tren host. Viec backup van thuc hien trong container moodle
# (noi co restic va duong dan /var/www/moodledata).
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
cd "$PROJECT_DIR"

docker inspect -f '{{.State.Running}}' moodle_web 2>/dev/null | grep -q true \
  || { echo "Container moodle_web khong chay" >&2; exit 1; }

docker exec moodle_web sh /scripts/restic-job.sh

echo
docker exec moodle_web restic snapshots --latest 3
docker exec moodle_web du -sh /backup/restic
```
scripts/restic-restore.sh

```bash
#!/bin/bash
set -e

# Usage:
#   bash scripts/restic-restore.sh
#       Menu tuong tac: chon phuc hoi toan bo, chi DB, chi tep, hoac thoat.
#   bash scripts/restic-restore.sh [snapshot] [--in-place] [--db|--files]
#       snapshot    latest (mac dinh) hoac ID lay tu "restic snapshots"
#       --in-place  chep de len moodledata/ ngay, co dung site trong luc chep
#
# Mac dinh chi phuc hoi ra backup/restore_<thoi-gian>, khong dung du lieu that.
# Chay tren host, trong thu muc project.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
cd "$PROJECT_DIR"

SNAP=latest
IN_PLACE=0
WANT_DB=0
WANT_FILES=0
SKIP_CONFIRM=0
for arg in "$@"; do
  case "$arg" in
    --in-place) IN_PLACE=1 ;;
    --db) WANT_DB=1 ;;
    --files) WANT_FILES=1 ;;
    -*) echo "Tuy chon khong hop le: $arg" >&2; exit 1 ;;
    *) SNAP="$arg" ;;
  esac
done

# Khong truyen tham so: hien menu tuong tac.
if [ "$#" -eq 0 ]; then
  while :; do
    cat <<'EOF'
Chon kieu phuc hoi:
  1) Toan bo (DB + tep)
  2) Chi DB
  3) Chi tep (moodledata)
  4) Thoat
EOF
    printf 'Chon [1-4]: '
    read -r CHOICE || { echo; echo "Khong co lua chon." >&2; exit 1; }
    case "$CHOICE" in
      1) WANT_DB=1; WANT_FILES=1; break ;;
      2) WANT_DB=1; break ;;
      3) WANT_FILES=1; break ;;
      4) echo "Da thoat."; exit 0 ;;
      *) echo "Lua chon khong hop le: $CHOICE" >&2; echo ;;
    esac
  done

  echo
  while :; do
    cat <<'EOF'
Ap dung vao du lieu that?
  y = phuc hoi truc tiep (dung site trong luc chay)
  n = chi phuc hoi ra ban tam, khong dung du lieu that
  c = huy
EOF
    printf 'Chon [y/n/c]: '
    read -r MODE || { echo; echo "Khong co lua chon." >&2; exit 1; }
    case "$MODE" in
      y|Y) IN_PLACE=1; break ;;
      n|N) IN_PLACE=0; break ;;
      c|C) echo "Da huy."; exit 0 ;;
      *) echo "Lua chon khong hop le: $MODE" >&2; echo ;;
    esac
  done
  SKIP_CONFIRM=1
fi

if [ "$WANT_DB" -eq 0 ] && [ "$WANT_FILES" -eq 0 ]; then
  WANT_DB=1
  WANT_FILES=1
fi

docker inspect -f '{{.State.Running}}' moodle_web 2>/dev/null | grep -q true \
  || { echo "Container moodle_web khong chay" >&2; exit 1; }

docker exec moodle_web sh -c 'test -n "$RESTIC_PASSWORD"' \
  || { echo "Thieu RESTIC_PASSWORD trong .env" >&2; exit 1; }

STAMP=$(date +%F_%H-%M-%S)
TARGET_CT="/backup/restore_${STAMP}"
TARGET_HOST="backup/restore_${STAMP}"
DUMP_HOST=""  # se tim sau khi phuc hoi

INCLUDES=()
[ "$WANT_FILES" -eq 1 ] && INCLUDES+=(--include /var/www/moodledata)
[ "$WANT_DB" -eq 1 ] && INCLUDES+=(--include /backup/dbdump)

echo "Snapshot: $SNAP"
docker exec moodle_web restic snapshots --latest 4

echo
if [ "$IN_PLACE" -eq 1 ]; then
  echo "Phuc hoi ra ban tam $TARGET_HOST truoc khi ap dung"
else
  echo "Phuc hoi ra $TARGET_HOST (khong dung du lieu that)"
fi
if [ "$SNAP" = latest ]; then
  if [ "$WANT_DB" -eq 1 ]; then
    docker exec moodle_web restic restore latest \
      --tag db --target "$TARGET_CT"
  fi
  if [ "$WANT_FILES" -eq 1 ]; then
    docker exec moodle_web restic restore latest \
      --tag files --target "$TARGET_CT"
  fi
else
  docker exec moodle_web restic restore "$SNAP" \
    --target "$TARGET_CT"
fi
docker exec moodle_web chown -R www-data:www-data "$TARGET_CT"

# Dam bao thu muc tam doc duoc boi tai khoan host (uid/gid hien tai), phong
# truong hop uid cua www-data trong container khac uid tai khoan host.
docker exec moodle_web chown -R "$(id -u):$(id -g)" "$TARGET_CT" 2>/dev/null || true
docker exec moodle_web chmod -R u+rX "$TARGET_CT" 2>/dev/null || true

# Tim file dump trong snapshot da phuc hoi (duong dan co the khac nhau
# tuy phien ban restic-job.sh). Tim theo ten moodle.sql, neu khong co thi tim *.sql.
if [ "$WANT_DB" -eq 1 ]; then
  DUMP_CT=$(docker exec moodle_web find "$TARGET_CT" -type f -name "moodle.sql" 2>/dev/null | head -n 1)
  if [ -z "$DUMP_CT" ]; then
    DUMP_CT=$(docker exec moodle_web find "$TARGET_CT" -type f -name "*.sql" 2>/dev/null | head -n 1)
  fi
  if [ -z "$DUMP_CT" ]; then
    echo "Khong tim thay dump SQL trong snapshot. Cau truc da phuc hoi:" >&2
    docker exec moodle_web find "$TARGET_CT" -type f 2>/dev/null | head -20 >&2
    exit 1
  fi
  DUMP_HOST="${DUMP_CT#/}"
  echo "Tim thay dump: $DUMP_HOST"
fi

if [ "$WANT_FILES" -eq 1 ]; then
  RESTORED=$(docker exec moodle_web find "$TARGET_CT/var/www/moodledata/filedir" -type f 2>/dev/null | wc -l)
  CURRENT=$(find moodledata/filedir -type f | wc -l)
  echo
  echo "Tep trong ban phuc hoi: $RESTORED"
  echo "Tep dang dung:           $CURRENT"
  echo "Duong dan:               $TARGET_HOST/var/www/moodledata"
fi

if [ "$WANT_DB" -eq 1 ]; then
  if [ ! -f "$DUMP_HOST" ]; then
    # Thu tim tren host (phong truong hop duong dan khac)
    FOUND_HOST=$(find "$TARGET_HOST" -type f -name "moodle.sql" 2>/dev/null | head -n 1)
    if [ -n "$FOUND_HOST" ]; then
      DUMP_HOST="$FOUND_HOST"
    else
      echo "Khong thay dump trong snapshot: $DUMP_HOST" >&2
      echo "Cau truc thu muc da phuc hoi:" >&2
      find "$TARGET_HOST" -type f 2>/dev/null | head -20 >&2
      exit 1
    fi
  fi
  echo
  echo "Dump co so du lieu:       $DUMP_HOST ($(du -h "$DUMP_HOST" | cut -f1))"
fi

if [ "$IN_PLACE" -eq 0 ]; then
  cat <<EOF

Chua dung vao du lieu that. Khi can phuc hoi that:

  docker compose stop moodle cron
EOF
  if [ "$WANT_DB" -eq 1 ]; then
    cat <<EOF
  sed -E '/^SET @@GLOBAL\\.GTID_PURGED/d' $DUMP_HOST \\
    | docker exec -i moodle_db sh -c 'MYSQL_PWD="\$MARIADB_ROOT_PASSWORD" mariadb -u root --default-character-set=utf8mb4 "\$MARIADB_DATABASE"'
EOF
  fi
  if [ "$WANT_FILES" -eq 1 ]; then
    cat <<EOF
  cp -a $TARGET_HOST/var/www/moodledata/. moodledata/
EOF
  fi
  cat <<EOF
  bash scripts/fix-perms.sh
  docker compose start moodle cron
  docker exec -u www-data moodle_web php /var/www/html/admin/cli/purge_caches.php

Hoac chay lai voi --in-place de tu dong dung site va phuc hoi.
EOF
  exit 0
fi

WHAT=""
[ "$WANT_DB" -eq 1 ] && WHAT="DB"
[ "$WANT_FILES" -eq 1 ] && WHAT="${WHAT:+$WHAT + }tep"
if [ "$SKIP_CONFIRM" -eq 0 ]; then
  echo
  read -p "Phuc hoi $WHAT tu $SNAP? [y/N] " CONFIRM
  [[ "$CONFIRM" =~ ^[yY]$ ]] || { echo "Da huy."; exit 0; }
fi

echo
echo "Dung site trong luc phuc hoi"
docker compose stop moodle cron

if [ "$WANT_DB" -eq 1 ]; then
  echo "Import co so du lieu"
  sed -E '/^SET @@GLOBAL\.GTID_PURGED/d' "$DUMP_HOST" \
    | docker exec -i moodle_db sh -c 'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" mariadb -u root --default-character-set=utf8mb4 "$MARIADB_DATABASE"'
fi

if [ "$WANT_FILES" -eq 1 ]; then
  echo "Chep tep"
  cp -a "$TARGET_HOST/var/www/moodledata/." moodledata/

  if find moodledata -not -user "$(id -u)" -print -quit | grep -q .; then
    echo "Canh bao: con tep khong thuoc $(id -un), chay: bash scripts/fix-perms.sh" >&2
  fi
fi

echo "Khoi dong lai"
docker compose start moodle cron
STATUS=unknown
for _ in $(seq 1 40); do
  STATUS=$(docker inspect -f '{{.State.Health.Status}}' moodle_web 2>/dev/null || echo unknown)
  [ "$STATUS" = healthy ] && break
  sleep 3
done
echo "moodle_web: $STATUS"

docker exec -u www-data moodle_web php /var/www/html/admin/cli/purge_caches.php

if rm -rf "$TARGET_HOST" 2>/dev/null; then
  cat <<EOF

Xong. Da xoa ban tam $TARGET_HOST.
Kiem tra site tren trinh duyet.
EOF
else
  cat <<EOF

Xong, nhung khong xoa duoc ban tam $TARGET_HOST.
Xoa tay bang: rm -rf $TARGET_HOST
EOF
fi
```
scripts/restic-export.sh

```bash
#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
cd "$PROJECT_DIR"

SNAP=latest
OUT=""
for arg in "$@"; do
  case "$arg" in
    --out=*) OUT="${arg#*=}" ;;
    -*) echo "Tuy chon khong hop le: $arg" >&2; exit 1 ;;
    *) SNAP="$arg" ;;
  esac
done

docker inspect -f '{{.State.Running}}' moodle_web 2>/dev/null | grep -q true \
  || { echo "Container moodle_web khong chay" >&2; exit 1; }

docker exec moodle_web sh -c 'test -n "$RESTIC_PASSWORD"' \
  || { echo "Thieu RESTIC_PASSWORD trong .env" >&2; exit 1; }

STAMP=$(date +%F_%H-%M-%S)
OUT="${OUT:-$HOME/moodle-dump_${STAMP}.sql}"
case "$OUT" in
  /*) ;;
  *) OUT="$PWD/$OUT" ;;
esac
mkdir -p "$(dirname "$OUT")"

TMP_CT="/tmp/dbdump-export-${STAMP}"
trap 'docker exec moodle_web rm -rf "$TMP_CT" >/dev/null 2>&1 || true' EXIT

echo "Snapshot: $SNAP"
docker exec moodle_web restic snapshots --latest 2 --tag db

echo
echo "Trich dump ra $OUT"
if [ "$SNAP" = latest ]; then
  docker exec moodle_web restic restore latest \
    --tag db --target "$TMP_CT" --include /backup/dbdump
else
  docker exec moodle_web restic restore "$SNAP" \
    --target "$TMP_CT" --include /backup/dbdump
fi

DUMP_CT="$TMP_CT/backup/dbdump/moodle.sql"
docker exec moodle_web test -s "$DUMP_CT" \
  || { echo "Khong thay dump trong snapshot $SNAP" >&2; exit 1; }

docker exec moodle_web cat "$DUMP_CT" > "$OUT"
chmod 600 "$OUT"

if ! grep -q 'CREATE TABLE' "$OUT"; then
  echo "Canh bao: tep khong co CREATE TABLE, kiem tra lai" >&2
fi

echo
cat <<EOF

Tep SQL:     $OUT
Dung luong:  $(du -h "$OUT" | cut -f1)
Quyen:       $(ls -l "$OUT" | cut -d' ' -f1)

Import thu cong vao co so du lieu that (can than):

  docker exec -i moodle_db sh -c 'MYSQL_PWD="\$MARIADB_ROOT_PASSWORD" mariadb -u root "\$MARIADB_DATABASE"' < "$OUT"

Neu import bao loi GTID, loc dong do truoc:

  sed -E '/^SET @@GLOBAL\.GTID_PURGED/d' "$OUT" > "$OUT.clean"

Tep nay khong ma hoa. Chuyen di roi xoa khoi may:

  rm -f "$OUT"
EOF
```
scripts/restic-clean.sh

```bash
#!/bin/bash
set -e

# Usage: bash scripts/restic-clean.sh [--dry-run] [--repo]
#   mac dinh   xoa toan bo snapshot, giu kho va mat khau
#   --repo     xoa ca thu muc backup/restic, lan backup sau tu khoi tao moi
#   --dry-run  chi in ra se lam gi, khong xoa
#
# Chi dung khi that su muon bo lich su backup. Khong dung trong van hanh binh thuong.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
cd "$PROJECT_DIR"

DRY=0
REPO=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY=1 ;;
    --repo) REPO=1 ;;
    -*) echo "Tuy chon khong hop le: $arg" >&2; exit 1 ;;
    *) echo "Tham so khong hop le: $arg" >&2; exit 1 ;;
  esac
done

RUNNING=0
docker inspect -f '{{.State.Running}}' moodle_web 2>/dev/null | grep -q true && RUNNING=1 || true

if [ "$REPO" -eq 1 ]; then
  SIZE="?"
  if [ "$RUNNING" -eq 1 ]; then
    SIZE=$(docker exec moodle_web du -sh /backup/restic 2>/dev/null | cut -f1 || echo "?")
  fi
  echo "Se xoa toan bo kho restic: backup/restic (${SIZE})"
  echo "Mat khau trong .env giu nguyen; lan backup sau se tao kho moi."
  if [ "$DRY" -eq 1 ]; then
    echo "Dry-run: khong xoa gi."
    exit 0
  fi
  read -p "Go 'XOA' de xac nhan: " ANSWER
  [ "$ANSWER" = "XOA" ] || { echo "Da huy."; exit 0; }
  if [ "$RUNNING" -eq 1 ]; then
    docker exec moodle_web rm -rf /backup/restic
  else
    sudo rm -rf backup/restic
  fi
  echo "Da xoa backup/restic."
  exit 0
fi

[ "$RUNNING" -eq 1 ] || { echo "Container moodle_web khong chay" >&2; exit 1; }
docker exec moodle_web sh -c 'test -n "$RESTIC_PASSWORD"' \
  || { echo "Thieu RESTIC_PASSWORD trong .env" >&2; exit 1; }

echo "Snapshot hien co:"
docker exec moodle_web restic snapshots

FORGET="restic forget --host moodle --group-by host --keep-last 0 --prune --unsafe-allow-remove-all"
if [ "$DRY" -eq 1 ]; then
  echo
  echo "Dry-run: se xoa toan bo snapshot cua host moodle (ca DB va tep)."
  docker exec moodle_web sh -c "$FORGET --dry-run"
  exit 0
fi

read -p "Go 'XOA' de xoa toan bo snapshot: " ANSWER
[ "$ANSWER" = "XOA" ] || { echo "Da huy."; exit 0; }

docker exec moodle_web sh -c "$FORGET"

echo
echo "Con lai:"
docker exec moodle_web restic snapshots || true
docker exec moodle_web du -sh /backup/restic
```
scripts/fix-perms.sh

```bash
#!/bin/sh
# Usage: sh scripts/fix-perms.sh
# Chuẩn hóa owner về user SSH hiện tại; .env phải thuộc user này để đọc được
set -e
cd "$(dirname "$0")/.."

CHECK=0
OWNER_USER=""
while [ $# -gt 0 ]; do
  case "$1" in
    --check) CHECK=1; shift ;;
    --user) OWNER_USER="${2:?--user can ten tai khoan}"; shift 2 ;;
    -h|--help)
      echo "Dung: sh scripts/fix-perms.sh [--check] [--user <tai khoan>]"
      echo "  --check  chi liet ke muc tai khoan host khong doc duoc"
      echo "  --user   chi dung khi chay bang root, mac dinh lay SUDO_USER"
      exit 0 ;;
    *) echo "Tham so khong hop le: $1" >&2; exit 2 ;;
  esac
done

if [ "$(id -u)" -eq 0 ]; then
  OWNER_USER="${OWNER_USER:-${SUDO_USER:-}}"
  if [ -z "$OWNER_USER" ]; then
    echo "Dang chay bang root: them --user <tai khoan> hoac chay bang sudo tu tai khoan do." >&2
    exit 2
  fi
  if ! command -v setpriv >/dev/null 2>&1; then
    echo "Thieu setpriv (goi util-linux) de kiem tra quyen." >&2
    exit 2
  fi
  SUDO=""
else
  if [ -n "$OWNER_USER" ] && [ "$OWNER_USER" != "$(id -un)" ]; then
    echo "--user chi dung khi chay bang root." >&2
    exit 2
  fi
  OWNER_USER="$(id -un)"
  SUDO="sudo"
fi

U="$(id -u "$OWNER_USER")"
G="$(id -g "$OWNER_USER")"

run_as_owner() {
  if [ "$(id -u)" -eq 0 ]; then
    setpriv --reuid "$U" --regid "$G" --clear-groups "$@"
  else
    "$@"
  fi
}

check_unreadable() {
  LIST="$(mktemp)"
  run_as_owner find moodle moodledata backup logs -xdev ! -readable -print \
    > "$LIST" 2>/dev/null || true
  COUNT="$(wc -l < "$LIST" | tr -d ' ')"
  if [ "$COUNT" -gt 0 ]; then
    echo "Khong doc duoc ${COUNT} muc (hien thi toi da 20):"
    head -20 "$LIST" | sed 's/^/  /'
  else
    echo "Moi muc deu doc duoc boi ${OWNER_USER}."
  fi
  rm -f "$LIST"
}

if [ "$CHECK" -eq 1 ]; then
  check_unreadable
  [ "$COUNT" -eq 0 ]
  exit
fi

echo "Chuan hoa quyen ve ${U}:${G} (${OWNER_USER})"

for d in moodle moodledata backup; do
  [ -d "$d" ] || continue
  echo "  - $d"
  $SUDO chown -R "${U}:${G}" "$d"
done

for d in logs/caddy logs/php; do
  [ -d "$d" ] || continue
  echo "  - $d"
  $SUDO chown -R "${U}:${G}" "$d"
done
if [ -d logs ]; then
  $SUDO chown "${U}:${G}" logs
fi
for d in logs/mysql logs/redis; do
  [ -d "$d" ] || continue
  echo "  - $d (giu chu so huu cua container, mo quyen doc cho nhom ${G})"
  $SUDO chgrp -R "$G" "$d" 2>/dev/null || true
  $SUDO chmod -R g+rX "$d" 2>/dev/null || true
done

for f in .env docker-compose.yml Caddyfile; do
  [ -f "$f" ] || continue
  echo "  - $f"
  $SUDO chown "${U}:${G}" "$f"
done
[ -f .env ] && $SUDO chmod 600 .env

find moodle -perm -o+w -type d -exec $SUDO chmod 755 {} +
find moodle -perm -o+w -type f -exec $SUDO chmod u+rwX,go+r-w {} +
find moodledata -perm -o+w -type d -exec $SUDO chmod 750 {} +
find moodledata -perm -o+w -type f -exec $SUDO chmod u+rwX,go-w,o-rwx {} +
find backup -perm -o+w -type d -exec $SUDO chmod 700 {} +
find backup -perm -o+w -type f -exec $SUDO chmod u+rwX,go-rwx {} +

echo
check_unreadable
[ "$COUNT" -eq 0 ]
```
scripts/log-clean.sh

```bash
#!/bin/bash
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
cd "$PROJECT_DIR" || exit 1

LOG_DIR="logs"

DRY=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY=1 ;;
    -*) echo "Tuy chon khong hop le: $arg" >&2; exit 1 ;;
    *) echo "Tham so khong hop le: $arg" >&2; exit 1 ;;
  esac
done

[ -d "$LOG_DIR" ] || { echo "Khong co thu muc $LOG_DIR/"; exit 0; }

# Dung ngay cua container de khop ten tep log dang mo, phong khi TZ khac host.
TODAY=$(date +%F)
if [ "$(docker inspect -f '{{.State.Running}}' moodle_web 2>/dev/null)" = "true" ]; then
  TODAY=$(docker exec moodle_web date +%F 2>/dev/null || date +%F)
fi

mapfile -d '' FILES < <(find "$LOG_DIR" -mindepth 2 -type f -print0 | sort -z)

if [ "${#FILES[@]}" -eq 0 ]; then
  echo "Khong co tep log nao trong $LOG_DIR/."
  exit 0
fi

# Tep dang mo phai truncate, khong duoc xoa: xoa se lam mat dung luong cho toi khi
# tien trinh dong file. Tep da xoay vong thi xoa han cho sach thu muc.
is_active() {
  local f="$1" name stem age
  name=$(basename "$f")
  stem="${name%.gz}"

  case "$name" in
    *.gz) return 1 ;;
  esac

  # Khong co ngay YYYY-MM-DD: day la log goc dang duoc ghi.
  if ! [[ "$stem" =~ [0-9]{4}-[0-9]{2}-[0-9]{2} ]]; then
    return 0
  fi

  # Ten co ngay hom nay: file cua hom nay dang duoc ghi.
  case "$stem" in
    *"$TODAY"*) return 0 ;;
  esac

  # Vua duoc ghi trong 24 gio: coi nhu con mo, truncate cho an toan.
  age=$(( $(date +%s) - $(stat -c %Y "$f" 2>/dev/null || echo 0) ))
  [ "$age" -lt 86400 ]
}

TRUNC=0
DELETE=0
BYTES=0
ERRORS=0
LIST=()

for f in "${FILES[@]}"; do
  size=$(stat -c %s "$f" 2>/dev/null || echo 0)
  BYTES=$((BYTES + size))
  if is_active "$f"; then
    TRUNC=$((TRUNC + 1))
    LIST+=("truncate  $f")
  else
    DELETE=$((DELETE + 1))
    LIST+=("xoa       $f")
  fi
done

echo "Thu muc: $LOG_DIR/  (ngay container: $TODAY)"
echo "Se truncate $TRUNC tep dang ghi, xoa $DELETE tep da xoay vong."
echo "Dung luong hien tai: $(du -sh "$LOG_DIR" 2>/dev/null | cut -f1), tong ${BYTES} byte."

if [ "$DRY" -eq 1 ]; then
  echo
  printf '  %s\n' "${LIST[@]}"
  echo
  echo "Dry-run: khong thay doi gi."
  exit 0
fi

read -p "Go 'XOA' de xac nhan: " ANSWER
[ "$ANSWER" = "XOA" ] || { echo "Da huy."; exit 0; }

for f in "${FILES[@]}"; do
  if is_active "$f"; then
    if ! truncate -s 0 "$f" 2>/dev/null; then
      echo "Khong truncate duoc: $f" >&2
      ERRORS=$((ERRORS + 1))
    fi
  else
    if ! rm -f "$f" 2>/dev/null; then
      echo "Khong xoa duoc: $f" >&2
      ERRORS=$((ERRORS + 1))
    fi
  fi
done

echo
echo "Da don xong. Dung luong con lai: $(du -sh "$LOG_DIR" 2>/dev/null | cut -f1)."
[ "$ERRORS" -eq 0 ] || echo "Co $ERRORS tep khong xu ly duoc (kiem tra quyen)." >&2
echo "Thu muc con giu nguyen:"
find "$LOG_DIR" -mindepth 1 -maxdepth 1 -type d | sort
```
scripts/log-rotate.sh

```bash
#!/bin/sh
set -e

# Usage: sh scripts/log-rotate.sh
# copytruncate: cac service deu ghi append nen an toan
D=$(date +%F)

chmod -R a+r /logs 2>/dev/null || true

rotate() {
  if [ -s "$1" ]; then
    cp "$1" "${1%.log}-$D.log"
    truncate -s 0 "$1"
  fi
}

rotate /logs/caddy/access.log
rotate /logs/php/error.log
rotate /logs/mysql/error.log
rotate /logs/redis/redis.log

find /logs -name '*-*.log' -mtime +30 -delete
find /logs/caddy -name 'access.log.*' -mtime +30 -delete

echo "Done: logs rotated for $D, keep 30 days"
```
scripts/images-save.sh

```bash
#!/bin/sh
# Xuất toàn bộ image của stack ra một tệp nén để nạp lại khi chạy offline.
#
# Usage: sh scripts/images-save.sh [output.tar.gz]
# Default output: backup/images/moodle-images.tar.gz
set -eu

cd "$(dirname "$0")/.."

OUT="${1:-backup/images/moodle-images.tar.gz}"
OUT_DIR="$(dirname "$OUT")"
mkdir -p "$OUT_DIR"

command -v docker >/dev/null 2>&1 || {
    echo "Cần docker trong PATH." >&2
    exit 1
}

# Lấy danh sách image từ compose để không bị lệch khi cấu hình dịch vụ đổi.
IMAGES="$(docker compose config --images | sort -u)"
[ -n "$IMAGES" ] || {
    echo "Không đọc được danh sách image từ docker compose." >&2
    exit 1
}

echo "Image sẽ xuất:"
for img in $IMAGES; do
    echo "  - $img"
done

missing=0
for img in $IMAGES; do
    if ! docker image inspect "$img" >/dev/null 2>&1; then
        echo "Thiếu image: $img" >&2
        missing=1
    fi
done
if [ "$missing" -ne 0 ]; then
    echo "Chạy 'docker compose pull' và 'docker compose build' trước khi xuất." >&2
    exit 1
fi

# Nếu đích là .gz, ghi tar tạm rồi nén, để bắt được lỗi của docker save.
TAR_OUT="$OUT"
COMPRESS=0
case "$OUT" in
    *.gz)
        COMPRESS=1
        TAR_OUT="${OUT%.gz}.tmp.tar"
        command -v gzip >/dev/null 2>&1 || {
            echo "Cần gzip cho đích .gz." >&2
            exit 1
        }
        ;;
esac

echo "Đang xuất ra $OUT ..."
if ! docker save $IMAGES -o "$TAR_OUT"; then
    rm -f "$TAR_OUT"
    echo "docker save thất bại." >&2
    exit 1
fi

if [ "$COMPRESS" -eq 1 ]; then
    if ! gzip -6 -c "$TAR_OUT" > "$OUT"; then
        rm -f "$OUT" "$TAR_OUT"
        echo "Nén thất bại." >&2
        exit 1
    fi
    rm -f "$TAR_OUT"
fi

echo "Xong: $(du -h "$OUT" | cut -f1) $OUT"
if [ "$COMPRESS" -eq 1 ]; then
    echo "Kiểm tra tệp: gzip -t \"$OUT\""
fi
```
scripts/images-load.sh

```bash
#!/bin/sh
# Nạp image từ tệp đã xuất để chạy offline, không build và không pull.
#
# Usage: sh scripts/images-load.sh [input.tar.gz]
# Default input: backup/images/moodle-images.tar.gz
set -eu

cd "$(dirname "$0")/.."

IN="${1:-backup/images/moodle-images.tar.gz}"
[ -f "$IN" ] || {
    echo "Không tìm thấy $IN" >&2
    exit 1
}

command -v docker >/dev/null 2>&1 || {
    echo "Cần docker trong PATH." >&2
    exit 1
}

echo "Đang kiểm tra tệp $IN ..."
case "$IN" in
    *.gz) gzip -t "$IN" ;;
    *.bz2) bzip2 -t "$IN" ;;
    *.xz) xz -t "$IN" ;;
esac

echo "Đang nạp image từ $IN ..."
case "$IN" in
    *.gz) gzip -dc "$IN" | docker load ;;
    *.bz2) bzip2 -dc "$IN" | docker load ;;
    *.xz) xz -dc "$IN" | docker load ;;
    *) docker load -i "$IN" ;;
esac

echo "Kiểm tra image theo docker compose:"
IMAGES="$(docker compose config --images | sort -u)"
missing=0
for img in $IMAGES; do
    if docker image inspect "$img" >/dev/null 2>&1; then
        echo "  - có: $img"
    else
        echo "  - thiếu: $img" >&2
        missing=1
    fi
done
if [ "$missing" -ne 0 ]; then
    echo "Thiếu image. Kiểm tra COMPOSE_PROJECT_NAME trong .env." >&2
    echo "Image moodle hiện có:" >&2
    docker images --format '  - {{.Repository}}:{{.Tag}}' | grep -i moodle >&2 || true
    exit 1
fi

echo "Khởi động lại stack bằng image local (không build):"
docker compose up -d --no-build

echo "Xong. Kiểm tra: docker compose ps"
```
.dockerignore

```text
.git
.github
logs
backup
moodledata
moodle
docs
scripts
*.sql
*.tar.gz
*.zip
.env
.env.*
node_modules
vendor
```
.gitignore

```text
.env
.env.*
!.env.example

moodle/*
!moodle/config.php
moodledata/
backup/
logs/

docs/
docs/gen_docs.py

*.sql
*.tar.gz
*.zip

.DS_Store
Thumbs.db
```
