**Bước 1: Bật chế độ bảo trì**

```bash
docker exec -u www-data moodle_web php /var/www/html/admin/cli/maintenance.php --enable
```

Kỳ vọng: trang web trả 503 cho người dùng thường; admin vẫn truy cập được.

---

**Bước 2: Sao lưu nhanh**

Backup restic:

```bash
bash scripts/restic-backup.sh
```

Xuất dump SQL:

```bash
bash scripts/restic-export.sh --out=/backup/pre-patch.sql
ls -lh /backup/pre-patch.sql
```

Ghi lại trạng thái:

```bash
docker compose ps > /backup/pre-patch-ps.txt
git -C moodle rev-parse HEAD > /backup/pre-patch-commit.txt 2>/dev/null || true
grep -oE "release  = '[^']*'" moodle/public/version.php > /backup/pre-patch-version.txt
```

---

**Bước 3: Cập nhật image Docker (pull + build no-cache)**

Pull image nền:

```bash
docker compose pull db redis
```

Build lại image có build (no-cache):

```bash
docker compose build --no-cache php
docker compose build --no-cache caddy
```

Recreate container:

```bash
docker compose up -d --no-deps --force-recreate moodle
docker compose up -d --no-deps --force-recreate caddy
docker compose up -d --no-deps --force-recreate cron
```

Kiểm tra:

```bash
docker compose ps
docker inspect --format='{{.State.Health.Status}}' moodle_web
docker inspect --format='{{.State.Health.Status}}' moodle_caddy
```

Kỳ vọng: tất cả `healthy`.

---

**Bước 4: Cập nhật Moodle core qua Git**

```bash
cd ~/moodle/moodle
git fetch origin
git reset --hard origin/MOODLE_503_STABLE
grep -oE "release  = '[^']*'" public/version.php
```

Nếu đã ở commit mới nhất, bước này không thay đổi gì.

---

**Bước 5: Cập nhật PHP và thư viện**

Nếu cần vá PHP hoặc composer dependency:

```bash
cd /home/ubuntu/moodle
docker compose build --no-cache php
docker compose up -d --no-deps --force-recreate moodle
docker logs moodle_web --tail=30
```

Container tự chạy `composer install` trong entrypoint.

---

**Bước 6: Quyền, restart và nâng cấp DB**

Chuẩn hoá quyền:

```bash
bash scripts/fix-perms.sh
```

Nâng cấp cơ sở dữ liệu (nếu Moodle core có thay đổi schema):

```bash
docker exec -u www-data moodle_web php /var/www/html/admin/cli/upgrade.php --non-interactive
```

Xoá cache:

```bash
docker exec -u www-data moodle_web php /var/www/html/admin/cli/purge_caches.php
```

---

**Bước 7: Tắt chế độ bảo trì**

```bash
docker exec -u www-data moodle_web php /var/www/html/admin/cli/maintenance.php --disable
```

---

**Bước 8: Xác minh sau vá**

```bash
docker compose ps
curl -s -o /dev/null -w "GET / -> %{http_code}\n" http://localhost/
curl -s -o /dev/null -w "GET /login -> %{http_code}\n" http://localhost/login/index.php
curl -sI http://localhost/ | grep -i '^Server:'
grep -oE "release  = '[^']*'" moodle/public/version.php
bash scripts/fix-perms.sh --check
docker logs moodle_cron --tail=5
```

Kỳ vọng: tất cả `healthy`, HTTP 200, `Server: LMS-System`, permissions 0 files, cron chạy.

Kiểm tra thêm trên trình duyệt: đăng nhập được bằng tài khoản admin, không có lỗi mixed content hoặc CSP trong console, upload file nhỏ thử thành công.

---

**Rollback nhanh**

Rollback code (Git):

```bash
cd ~/moodle/moodle
git reset --hard <commit-truoc>
cd ..
bash scripts/fix-perms.sh
docker compose restart moodle
```

Rollback DB:

```bash
bash scripts/restic-restore.sh --db --in-place
```

Hoặc từ dump đã xuất:

```bash
docker exec -i moodle_db sh -c 'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" mariadb -u root "$MARIADB_DATABASE"' < /backup/pre-patch.sql
```

Rollback image Docker:

```bash
docker compose pull db
docker compose up -d
```

Hoặc khôi phục từ image đã lưu:

```bash
docker load -i backup/images/moodle-images.tar.gz
docker compose up -d --no-build
```

Rollback toàn bộ (nếu mọi thứ thất bại):

```bash
bash scripts/restic-restore.sh --db --in-place
bash scripts/restic-restore.sh --files --in-place
docker compose restart moodle cron
```

---

**Lưu ý**

- Không tắt firewall hoặc rate-limit để "vá nhanh".
- Không dùng `docker compose down -v` (xoá volume).
- Giữ `--keep-alive=0` trong cron Moodle.
- Kiểm tra `opcache.validate_timestamps=0`: sau khi sửa mã nguồn phải restart container.
- Nếu có tấn công đang diễn ra, cân nhắc chặn IP nguồn qua `ufw` trước khi vá:

```bash
sudo ufw deny from <IP-tan-cong> to any
```

- Sau khi ổn định, gỡ chặn và rà soát log.