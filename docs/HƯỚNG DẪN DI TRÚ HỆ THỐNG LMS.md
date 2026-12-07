## 1. Phạm vi và nguyên tắc

Di trú bao gồm:

- Mã nguồn Moodle và các tùy chỉnh (plugin, theme, `config.php`).
- Thư mục `moodledata` (tệp người dùng, cache, session).
- Cơ sở dữ liệu MariaDB.
- Cấu hình hệ thống: `docker-compose.yml`, `Caddyfile`, `.env`, `scripts/`.

Nguyên tắc bắt buộc: dừng hệ thống trước khi sao lưu và nén. Nếu sao chép khi
hệ thống đang chạy, cơ sở dữ liệu và `moodledata` có thể lệch trạng thái, dẫn
đến mất hoặc hỏng dữ liệu.

Trường hợp không còn kho mã nguồn, dựng lại khung theo tài liệu **Cấu trúc và
cấu hình hệ thống** trước, sau đó phục hồi dữ liệu theo tài liệu này.

## 2. Chuẩn bị trên máy cũ

Ghi lại các thông tin sau để đối chiếu sau khi di trú:

```bash
cd ~/moodle
docker compose ps
grep -m1 "release" moodle/version.php
grep -E "^(MOODLE_WWWROOT|MOODLE_SSLPROXY|MOODLE_DB_|REDIS_PASSWORD|RESTIC_PASSWORD)" .env
ls -1 moodle/public/mod | wc -l
```

Cần lưu lại:

- Phiên bản Moodle (dòng `release` trong `moodle/version.php`).
- Danh sách plugin cài thêm ngoài bộ chuẩn.
- Giá trị `MOODLE_WWWROOT` và `MOODLE_SSLPROXY` hiện tại.
- Nội dung `.env` (mật khẩu, tên cơ sở dữ liệu).

Kiểm tra dung lượng trước khi nén:

```bash
du -sh moodle moodledata backup
df -h
```

Ổ đĩa phải còn trống ít nhất gấp đôi dung lượng dữ liệu cần nén.

## 3. Dừng hệ thống và sao lưu

### 3.1. Sao lưu cơ sở dữ liệu và tệp

```bash
bash scripts/restic-backup.sh
docker exec moodle_web restic snapshots --latest 2
docker exec moodle_web restic ls latest --tag db /backup/dbdump
```

Một snapshot mới phải mang tag `db` với `/backup/dbdump` và một snapshot mang tag
`files` với `/var/www/moodledata`. Bản dump nằm trong kho `backup/restic`, nên bước
nén bên dưới phải chuyển cả kho; không còn tệp SQL rời trên đĩa.

### 3.2. Dừng hệ thống

```bash
docker compose down
docker compose ps
```

Không dùng `down -v`, vì lệnh đó xóa volume dữ liệu MariaDB.

### 3.3. Nén toàn bộ thư mục triển khai

```bash
tar -czf ~/moodle_move.tar.gz --exclude=./logs --exclude=./moodledata/sessions --exclude=./moodledata/cache --exclude=./moodledata/localcache --exclude=./moodledata/temp --exclude=./moodledata/muc .
```

Giải thích các mục loại trừ:

| Mục | Lý do |
|---|---|
| `logs/` | Log vận hành, máy mới tự sinh lại |
| `sessions`, `cache`, `localcache`, `temp`, `muc` | Moodle tự tạo lại; session có quyền `600` gây lỗi khi nén |

Kho `backup/restic` được giữ lại vì nó chứa bản dump cơ sở dữ liệu dùng để phục
hồi trên máy mới.

### 3.3.1. Nén bản production (không gồm `docs/` và các tệp `*.md`)

Dùng khi chỉ cần chuyển mã nguồn và cấu hình, không cần tài liệu:

```bash
tar -czf ~/moodle_prod.tar.gz   --exclude=./logs   --exclude=./moodledata/sessions   --exclude=./moodledata/cache   --exclude=./moodledata/localcache   --exclude=./moodledata/temp   --exclude=./moodledata/muc   --exclude=./docs   --exclude='*.md'   .
```

Kiểm tra tệp nén:

```bash
ls -lh ~/moodle_prod.tar.gz
tar -tzf ~/moodle_prod.tar.gz | grep -E '(^|/)(docs/|.*\.md$)'   && echo "CẢNH BÁO: còn docs/ hoặc tệp .md"   || echo "OK: không có docs/ hoặc tệp .md"
```

### 3.4. Kiểm tra tệp nén

```bash
ls -lh ~/moodle_move.tar.gz
tar -tzf ~/moodle_move.tar.gz | head -20
tar -tzf ~/moodle_move.tar.gz | grep -c "docker-compose.yml"
tar -tzf ~/moodle_move.tar.gz | grep -c "backup/restic/config"
```

Hai lệnh cuối phải trả về giá trị lớn hơn 0.

### 3.5. Lưu image Docker (tuỳ chọn, khuyến nghị khi máy mới không có Internet)

Nếu máy chủ mới không truy cập được registry Docker, lưu toàn bộ image đang dùng
vào một tệp duy nhất:

```bash
bash scripts/images-save.sh
```

Tệp xuất ra mặc định tại `backup/images/moodle-images.tar.gz`. Kiểm tra tệp
trước khi chuyển:

```bash
ls -lh backup/images/moodle-images.tar.gz
gzip -t backup/images/moodle-images.tar.gz && echo "gzip: OK"
```

Tệp này được chuyển cùng `moodle_move.tar.gz` ở mục 4.

## 4. Chuyển dữ liệu sang máy mới

Cách thông thường: nén xong, chuyển qua **SFTP** bằng phần mềm **Tabby** (hoặc
WinSCP/FileZilla) giữa hai máy cũ và mới, thay vì dùng `scp`/`rsync`.

### 4.1. Chuẩn bị trên máy cũ

Đảm bảo hai tệp đã sẵn sàng:

```bash
ls -lh ~/moodle_move.tar.gz
ls -lh backup/images/moodle-images.tar.gz
```

Tính băm để đối chiếu sau khi chuyển:

```bash
sha256sum ~/moodle_move.tar.gz
sha256sum backup/images/moodle-images.tar.gz
```

### 4.2. Chuyển bằng SFTP (Tabby)

1. Mở Tabby, tạo profile SFTP tới máy chủ mới (host, user, port 22).
2. Kết nối, mở thư mục đích (ví dụ `/home/user/` hoặc `~/projects/`).
3. Kéo thả (hoặc upload) hai tệp `moodle_move.tar.gz` và `moodle-images.tar.gz`.
4. Đợi truyền xong, kiểm tra kích thước trên máy mới khớp với máy cũ.

### 4.3. Kiểm tra trên máy mới

```bash
sha256sum ~/moodle_move.tar.gz
sha256sum ~/moodle-images.tar.gz
```

Hai giá trị băm phải trùng với máy cũ. Nếu lệch, truyền lại.

### 4.4. Phương án thay thế (scp/rsync)

Nếu đã quen dùng dòng lệnh, có thể dùng:

```bash
scp ~/moodle_move.tar.gz user@new-server:/home/user/
scp backup/images/moodle-images.tar.gz user@new-server:/home/user/
```

Hoặc `rsync` để tiếp tục khi đường truyền bị ngắt:

```bash
rsync -avz --partial --progress ~/moodle_move.tar.gz user@new-server:/home/user/
rsync -avz --partial --progress backup/images/moodle-images.tar.gz user@new-server:/home/user/
```



## 5. Chuẩn bị máy mới

Thực hiện theo mục 3 của tài liệu triển khai:

```bash
sudo apt update && sudo apt upgrade -y
sudo timedatectl set-timezone Asia/Ho_Chi_Minh
curl -fsSL https://get.docker.com | sh
sudo usermod -aG docker $USER
newgrp docker
docker compose version
```

Mở tường lửa cho SSH, HTTP và HTTPS:

```bash
sudo apt install -y ufw fail2ban unattended-upgrades
sudo ufw allow 22/tcp
sudo ufw allow 80,443/tcp
sudo ufw --force enable
sudo ufw status
sudo systemctl enable --now fail2ban
```

Không cần cài MariaDB, PHP hoặc Redis trên máy chủ; tất cả chạy trong container.

## 6. Giải nén và khởi động

```bash
mkdir -p ~/moodle
cd ~/moodle
tar --no-same-owner -xzf ~/moodle_move.tar.gz
ls -la
```

Kiểm tra các thành phần bắt buộc trước khi chạy:

```bash
test -f docker-compose.yml && echo "compose: ok"
test -f .env && echo ".env: ok"
test -d moodle && echo "moodle: ok"
test -d moodledata && echo "moodledata: ok"
test -f backup/restic/config && echo "backup: ok"
ls -ln .env docker-compose.yml
```

Hai tệp cuối phải thuộc tài khoản đang đăng nhập. Nếu quá trình giải nén hoặc
tạo `.env` được thực hiện bằng `sudo`, trả quyền lại trước khi chạy:

```bash
sudo chown -R "$USER":"$USER" .
chmod 600 .env
```

### 6.1. Nạp image Docker (nếu đã lưu từ máy cũ)

Nếu đã dùng `bash scripts/images-save.sh` trên máy cũ và chuyển tệp
`moodle-images.tar.gz` sang máy mới, nạp image trước khi khởi động:

```bash
bash scripts/images-load.sh ~/moodle-images.tar.gz
```

Script kiểm tra tệp, nạp image và chạy `docker compose up -d --no-build`.

### 6.2. Tải image từ registry (nếu máy mới có Internet)

```bash
docker compose pull db redis cron
docker compose up -d --build
```

Chờ MariaDB khởi tạo xong (khoảng 15 đến 30 giây) rồi phục hồi cơ sở dữ liệu từ
snapshot restic:

```bash
docker compose ps
docker exec moodle_db sh -c 'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" mariadb-admin -u root ping'
bash scripts/restic-restore.sh --db --in-place
```

Nếu `moodledata/` không nằm trong tệp nén, phục hồi tệp từ cùng kho sau khi đã
chép `backup/restic` sang máy mới:

```bash
bash scripts/restic-restore.sh --files --in-place
```

## 7. Kiểm tra sau di trú

```bash
# Số bảng trong cơ sở dữ liệu
docker exec moodle_db sh -c 'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" mariadb -u root -D "$MARIADB_DATABASE" -N -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema=DATABASE();"'

# Quyền và UID
docker exec moodle_web id www-data
ls -ln moodledata | head -5

# Cron
docker exec -u www-data moodle_web php /var/www/html/admin/cli/cron.php

# Phản hồi HTTP
curl -s -o /dev/null -w "%{http_code}\n" http://localhost/
```

Danh sách kiểm tra thủ công:

- Đăng nhập bằng tài khoản quản trị.
- Mở một khóa học có video và tệp đính kèm.
- Tải lên một tệp mới, kiểm tra tệp xuất hiện trong `moodledata/filedir`.
- Kiểm tra plugin cài thêm còn hoạt động.
- Kiểm tra Redis đã được map cho Application và Session.
- Kiểm tra log không có lỗi nghiêm trọng.

## 8. Cập nhật cấu hình cho môi trường mới

Nếu địa chỉ truy cập thay đổi, thực hiện theo tài liệu **HƯỚNG DẪN THAY ĐỔI DOMAIN HỆ THỐNG LMS**.
Tóm tắt:

1. Sửa `:80` trong `Caddyfile` thành tên miền mới.
2. Đặt `MOODLE_WWWROOT` trong `.env`, kèm `MOODLE_SSLPROXY=true` khi chạy sau
   proxy HTTPS.
3. Tạo lại container `moodle`: `docker compose up -d moodle`.
4. Chạy công cụ thay URL trong cơ sở dữ liệu.
5. Xóa cache.

Nếu giữ nguyên địa chỉ, bỏ qua bước này.

## 9. Dọn dẹp máy cũ

Không xóa máy cũ ngay. Giữ nguyên trạng thái ít nhất 7 ngày để có thể quay
lui.

Trình tự:

1. Ghi lại thời điểm chuyển đổi và phiên bản Moodle.
2. Dừng hệ thống trên máy cũ: `docker compose down`.
3. Giữ nguyên volume và thư mục dữ liệu, không chạy `down -v`.
4. Sau thời gian theo dõi, sao lưu lần cuối rồi mới giải phóng máy chủ.

## 10. Phương án không có Internet

Nếu máy mới không truy cập được Docker Hub, chuyển image bằng tệp:

```bash
# Trên máy cũ
docker save moodle-caddy:2.11 moodle-web:5.3 mariadb:12.3 redis:8.12 | gzip > images.tar.gz
scp images.tar.gz user@new-server:/home/user/

# Trên máy mới
docker load -i /home/user/images.tar.gz
docker compose up -d --build
```

Image của dịch vụ `moodle` được build từ `./php` trên máy mới, tag
`moodle-web:5.3`; bước build tải Supercronic từ GitHub nên máy mới cần Internet.
Nếu không có Internet, chuyển luôn `moodle-web:5.3` như lệnh trên (container
`cron` dùng lại chính image này). Dịch vụ `caddy` cũng được build từ `./caddy`
với tag `moodle-caddy:2.11`; nếu máy mới không truy cập được kho Go module thì
chuyển luôn image này. Máy mới vẫn cần truy cập kho gói của hệ điều hành nếu
phải cài Docker.

## 11. Sự cố thường gặp

| Hiện tượng | Nguyên nhân | Cách xử lý |
|---|---|---|
| `pull` thất bại | Mạng hoặc registry bị chặn | Chạy lại, hoặc dùng phương án `docker save`/`docker load` |
| MariaDB không khởi động | Volume còn dữ liệu của lần chạy trước | `docker compose down -v`, `up -d`, phục hồi lại |
| `The designated data directory /var/lib/mysql/ is unusable` | Volume có dữ liệu không hợp lệ | Xóa volume, khởi động lại, phục hồi từ dump |
| Trang web báo lỗi kết nối cơ sở dữ liệu | `.env` khác với thông tin trong `config.php` | Đối chiếu `MOODLE_DB_*` với `config.php` |
| Ảnh và tệp không hiển thị | `moodledata` thiếu hoặc sai quyền | Kiểm tra `ls -ln moodledata`, chạy `sh scripts/fix-perms.sh` |
| Người dùng bị đăng xuất | Session cũ trong Redis không còn | Bình thường sau khi đổi máy chủ |
| Sai địa chỉ trong liên kết | `MOODLE_WWWROOT` chưa cập nhật | Sửa `.env`, tạo lại container, chạy công cụ thay URL và xóa cache |
| Cron không chạy | Container `cron` chưa khởi động | `docker compose ps`, `docker logs moodle_cron` |
| Tệp log báo `Permission denied` | Tệp log cũ thuộc `root` | Chạy lại `docker compose up -d` để container chown lại |
| `grep: .env: Permission denied` | `.env` được tạo bằng `sudo` nên thuộc `root` | `sudo chown "$USER":"$USER" .env`, `chmod 600 .env` |

## 12. Quay lui

Nếu máy mới không đáp ứng yêu cầu:

```bash
# Trên máy cũ
cd ~/moodle
docker compose up -d
```

Dữ liệu trên máy cũ vẫn nguyên vì đã dùng `down` mà không dùng `down -v`. Cập
nhật lại bản ghi DNS nếu đã trỏ sang máy mới.
