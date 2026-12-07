Quy ước lệnh trong tài liệu này:

- Lệnh bắt đầu bằng `bash scripts/...`, `sh scripts/...`, `docker compose`, `git`, `ufw`, `rsync`, `tar`, `curl`, `ls`, `grep` chạy trên máy chủ (host).
- Lệnh bắt đầu bằng `docker exec ...` chạy bên trong container, vì các công cụ (`php`, `mariadb`, `redis-cli`, `caddy`, `restic`) chỉ có trong container.
- Luôn `cd ~/moodle` trước khi chạy lệnh host.

## 1. Kiến trúc hệ thống


Hệ thống gồm năm dịch vụ chạy trong một mạng nội bộ.

| Dịch vụ | Image | Vai trò | Cổng |
|---|---|---|---|
| `caddy` | build `./caddy` (`moodle-caddy:2.11`) | Reverse proxy (Caddy 2.11 + rate-limit), TLS tự động, header bảo mật | 80, 443, 443/udp |
| `db` | `mariadb:12.3` | MariaDB 12.3 LTS, thread pool, bật binlog | nội bộ 3306 |
| `redis` | `redis:8.12` | Cache và session | nội bộ 6379 |
| `moodle` | build `./php` (`moodle-web:5.3`) | PHP-FPM 8.5 | nội bộ 9000 |
| `cron` | dùng lại `moodle-web:5.3` | Supercronic: cron Moodle, backup restic (cơ sở dữ liệu và tệp), xoay log | không mở |

Chỉ `caddy` mở cổng ra Internet. Bốn dịch vụ còn lại (`db`, `redis`, `moodle`,
`cron`) chỉ truy cập được trong mạng `moodle_net`. Không container nào mount
`/var/run/docker.sock`: `cron` chạy Supercronic trực tiếp trong container của
mình nên không cần Docker API.

Dữ liệu được lưu ở ba nhóm:

- Bind mount trên máy chủ: `./moodle` (mã nguồn), `./moodledata` (dữ liệu
  người dùng), `./backup` (kho restic chứa dump DB và tệp), `./logs` (log từng dịch vụ).
- Named volume `moodle_data`: dữ liệu MariaDB.
- Named volume `moodle_redis_data`: dữ liệu Redis (bật AOF).
- Named volume `moodle_caddy_data`, `moodle_caddy_config`: chứng chỉ TLS và cấu hình Caddy.

Luồng xử lý yêu cầu: trình duyệt gửi yêu cầu tới Caddy; Caddy gọi trực tiếp
PHP-FPM trong `moodle_web` qua FastCGI; PHP đọc ghi `moodledata`, truy vấn
MariaDB và Redis, sau đó trả kết quả về Caddy.

Không có dịch vụ khởi tạo riêng. Mỗi container tự tạo thư mục và đặt quyền
trong entrypoint của nó, do đó `docker system prune -a` không làm mất bước khởi
tạo. Toàn bộ hệ thống dùng sáu image.

## 2. Yêu cầu hệ thống

| Hạng mục | Tối thiểu | Khuyến nghị cho khoảng 100 người dùng đồng thời |
|---|---|---|
| Hệ điều hành | Ubuntu 26.04 hoặc Debian 12 | Ubuntu 26.04 LTS |
| Docker | Engine 24 kèm Compose v2 | Bản mới nhất từ get.docker.com |
| CPU | 2 vCPU | 4 vCPU |
| RAM | 4 GB | 8 GB |
| Ổ đĩa | 50 GB SSD | 100 GB NVMe |
| Cổng công khai | 80, 443 | 80, 443 |

Dung lượng ổ đĩa phụ thuộc chủ yếu vào `moodledata` (video bài giảng là thành
phần tăng nhanh nhất). Cấu hình theo tải lớn hơn được trình bày trong README
của kho mã nguồn.

## 3. Chuẩn bị máy chủ

### 3.1. Cập nhật hệ điều hành

```bash
sudo apt update && sudo apt upgrade -y
sudo timedatectl set-timezone Asia/Ho_Chi_Minh
```

### 3.2. Cài Docker

```bash
curl -fsSL https://get.docker.com | sh
sudo usermod -aG docker $USER
newgrp docker
docker compose version
```

Lệnh cuối phải in ra phiên bản Compose v2. Nếu chưa có, cài thêm gói
`docker-compose-plugin`.

### 3.3. Tường lửa và chống dò mật khẩu

```bash
sudo apt install -y ufw fail2ban unattended-upgrades
sudo ufw allow 22/tcp
sudo ufw allow 80,443/tcp
sudo ufw --force enable
sudo ufw status
sudo systemctl enable --now fail2ban
```

Chỉ mở 22, 80 và 443. Không mở 3306 hoặc 6379 ra Internet.

### 3.4. Tài khoản triển khai

Dùng tài khoản người dùng thường có `sudo` (thường là `uid=1000`) để triển
khai, không dùng `root`. Cơ chế phân quyền của hệ thống dựa trên UID của tài
khoản này (xem mục 9).

### 3.5. Lấy mã nguồn

```bash
cd ~
git clone https://github.com/Namtran592005/MoodleLMS.git moodle
cd moodle
```

Kho mã nguồn chỉ chứa bộ khung cấu hình và một tệp Moodle (`config.php`); mã
nguồn lõi được tải ở mục 5.

## 4. Cấu hình hệ thống

### 4.1. Tạo tệp môi trường

```bash
cd ~/moodle
cp .env.example .env
chmod 600 .env
ls -ln .env
```

Lệnh cuối phải in ra UID/GID của tài khoản triển khai. Nếu tệp được tạo bằng
`sudo`, owner là `root` và mọi lệnh đọc `.env` sẽ báo `Permission denied`, kể cả
`docker compose` và các script backup. Trả quyền lại trước khi tiếp tục:

```bash
sudo chown "$USER":"$USER" .env
chmod 600 .env
```

Các lệnh `docker compose` trong tài liệu chạy bằng tài khoản triển khai, không
dùng `sudo`. Tài khoản này đã ở nhóm `docker` sau bước 3.2.

Nội dung cần sửa trong `.env` (tệp mẫu đã liệt kê đủ biến, giá trị mặc định
an toàn cho một máy chủ đơn):

| Biến | Ý nghĩa | Ghi chú |
|---|---|---|
| `MARIADB_ROOT_PASSWORD` | Mật khẩu root MariaDB | Chỉ dùng nội bộ, không dùng để đăng nhập Moodle |
| `MOODLE_DB_HOST` | Tên máy chủ cơ sở dữ liệu | Mặc định `db` |
| `MOODLE_DB_NAME` | Tên cơ sở dữ liệu | Mặc định `moodle` |
| `MOODLE_DB_USER` | Tài khoản MariaDB cho Moodle | Mặc định `moodle_user` |
| `MOODLE_DB_PASSWORD` | Mật khẩu tài khoản trên | Nên khác mật khẩu root |
| `MOODLE_WWWROOT` | Địa chỉ công khai của Moodle | Mặc định `http://localhost`; đổi khi lên tên miền |
| `MOODLE_SSLPROXY` | Bật `$CFG->sslproxy` | `true` khi Caddy kết thúc TLS |
| `REDIS_PASSWORD` | Mật khẩu Redis | Bắt buộc, Redis không mở ra ngoài |
| `RESTIC_PASSWORD` | Mật khẩu mã hóa kho restic | Bắt buộc; mất là mất khả năng đọc kho |
| `RESTIC_REPOSITORY` | Đích kho restic | Mặc định `/backup/restic`; đổi sang `s3:`, `rclone:` hoặc `sftp:` khi đẩy ra ngoài |
| `TZ` | Múi giờ cho mọi container | Mặc định `Asia/Ho_Chi_Minh` |
| `APP_ENV` | Môi trường | `production` |
| `COMPOSE_PROJECT_NAME` | Tên dự án Compose | Giữ cố định để volume và mạng không đổi tên |
| `PUID`, `PGID` | Ép UID/GID cho `www-data` | Mặc định `1000`; đổi theo `id -u`/`id -g` nếu cần |
| `PHP_FPM_MAX_CHILDREN` | Số tiến trình PHP-FPM | Mặc định `24`; không vượt giới hạn tự tính theo CPU/RAM |
| `MOODLE_MEM_RESERVE_MB` | RAM chừa cho MariaDB, Redis, Caddy và OS | Để trống thì tự tính |
| `MOODLE_WORKER_MEM_MB` | RAM dự kiến cho mỗi worker | Mặc định `64` |
| `MARIADB_THREAD_POOL_SIZE` | Số thread trong pool MariaDB | Mặc định `4` |
| `MARIADB_THREAD_POOL_MAX` | Trần thread pool MariaDB | Mặc định `64` |
| `MARIADB_INNODB_BUFFER_POOL_SIZE` | Bộ đệm InnoDB | Mặc định `128M`; `1G` cho máy 8 GB RAM |

Mật khẩu nên có ít nhất 20 ký tự, không chứa ký tự `$` nếu không muốn phải
escape khi dùng trong shell.

### 4.2. Cấu hình Caddy

Trong giai đoạn chạy thử, `Caddyfile` giữ địa chỉ `:80` (HTTP). Khối `tls` với
`key_type p384` đã có sẵn bên trong, sẽ có hiệu lực khi bật HTTPS. Khi triển
khai với domain, thay `:80` bằng tên miền (xem tài liệu đổi domain). Nếu
Let's Encrypt từ chối, đổi `key_type p384` thành `key_type ed25519`.

### 4.3. Cấu hình PHP

`php/Dockerfile` đã đặt sẵn cấu hình production: `display_errors=Off`,
`memory_limit=1G`, OPcache 256 MB, `opcache.validate_timestamps=0`. Hai tham
số cuối cần lưu ý:

- `memory_limit=1G` phù hợp với các tác vụ quản trị nặng (backup, nâng cấp).
- `opcache.validate_timestamps=0` nghĩa là PHP không kiểm tra mã nguồn thay
  đổi. Sau khi sửa mã nguồn hoặc cài plugin thủ công phải khởi động lại
  container `moodle`.

## 5. Chuẩn bị mã nguồn Moodle

Tải bản Moodle 5.x từ trang chính thức và giải nén vào thư mục `moodle`:

```bash
cd ~/moodle
mkdir -p moodle
tar -xzf ~/moodle-5.x.tgz -C moodle --strip-components=1
```

Repo đã có sẵn `moodle/config.php`. Gói Moodle không kèm tệp này nên giải nén
không ghi đè lên nó. Nội dung tối thiểu cần có:

```php
$CFG->dbtype    = 'mariadb';
$CFG->dbhost    = getenv('MOODLE_DB_HOST') ?: 'db';
$CFG->dbname    = getenv('MOODLE_DB_NAME') ?: 'moodle';
$CFG->dbuser    = getenv('MOODLE_DB_USER') ?: 'moodle_user';
$CFG->dbpass    = getenv('MOODLE_DB_PASSWORD') ?: '';
$CFG->prefix    = 'mdl_';
$CFG->wwwroot   = getenv('MOODLE_WWWROOT') ?: 'http://localhost';
$CFG->dataroot  = '/var/www/moodledata';
$CFG->directorypermissions = 0755;
$CFG->cachejs = true;
```

Mọi giá trị cơ sở dữ liệu và địa chỉ công khai đọc từ `.env`, nên đổi tên miền
hay đổi bộ `MOODLE_DB_*` chỉ cần sửa `.env` rồi tạo lại container `moodle`.

`directorypermissions` phải là `0755`. Nếu để `0777`, Moodle sẽ tạo thư mục
cache và session với quyền ghi cho mọi tài khoản trên máy chủ.

`cachejs` bật cache JavaScript phía trình duyệt và là thiết lập ảnh hưởng nhiều
nhất tới tốc độ chuyển trang. Giữ nó trong `config.php` để không mất khi phục hồi
cơ sở dữ liệu. Sau khi đổi, purge cache rồi khởi động lại container web, vì
OPcache chạy với `opcache.validate_timestamps=0`. Chi tiết ở `NOTES.vi.md`.

Nếu chưa có `config.php`, để trống và dùng trình cài đặt web ở mục 7.

Quyền sở hữu thư mục `moodle` và `moodledata` phải thuộc tài khoản triển khai:

```bash
ls -ld moodle moodledata
```

Kết quả mong đợi có UID/GID trùng với `id -u` và `id -g` của tài khoản hiện
tại. Nếu không, chạy `sh scripts/fix-perms.sh`.

## 6. Tải image và khởi động

### 6.1. Nạp image Docker (nếu đã lưu từ máy cũ)

Nếu đã dùng `bash scripts/images-save.sh` trên máy cũ và chuyển tệp
`moodle-images.tar.gz` sang máy mới, nạp image trước khi khởi động:

```bash
bash scripts/images-load.sh ~/moodle-images.tar.gz
```

### 6.2. Tải image từ registry (nếu máy mới có Internet)

```bash
docker compose pull db redis
```

Lệnh này tải hai image nền: `mariadb:12.3` và `redis:8.12`. Hai dịch vụ `moodle`
và `caddy` được build từ `./php` và `./caddy`, gắn tag `moodle-web:5.3` và
`moodle-caddy:2.11`. Caddy build từ base `caddy:2.11-alpine` và
`caddy:2.11-builder-alpine`. Image PHP tải thêm Supercronic v0.2.52 từ GitHub
release (kiểm tra SHA1) và dùng chung cho cả `moodle` lẫn `cron`.

Tách bước tải image ra riêng giúp phát hiện sự cố mạng ngay, thay vì để lệnh
`up` thất bại giữa chừng sau khi đã build PHP.

### 6.3. Khởi động toàn bộ hệ thống

```bash
docker compose up -d --build
```

Lần đầu chạy, hệ thống thực hiện tuần tự:

1. Tạo volume `moodle_data`, `moodle_redis_data`, `moodle_caddy_data`,
   `moodle_caddy_config` và mạng `moodle_net`.
2. MariaDB khởi tạo dữ liệu và tạo tài khoản theo `.env`.
3. Redis khởi động với mật khẩu và giới hạn 256 MB.
4. Container `moodle` build image PHP, dò UID/GID, chuẩn hóa quyền, chạy
   `composer install` nếu có, sau đó khởi động PHP-FPM trên cổng 9000.
5. Container `cron` dùng lại image `moodle-web:5.3` và chạy Supercronic với
   `cron/crontab`: cron Moodle mỗi phút, xoay log lúc 0 giờ và backup restic lúc
   2 giờ.
   Container chạy không cần Docker socket, filesystem chỉ đọc, chỉ thêm các
   capability cần cho `setpriv`, `chown` và ghi log.
6. Caddy khởi động và nhận cấu hình.

Thời gian hoàn tất lần đầu từ 2 đến 10 phút tùy tốc độ máy chủ và số lượng tệp
trong `moodle`/`moodledata`.

### 6.4. Kiểm tra trạng thái

```bash
docker compose ps
docker compose logs --tail=50 moodle
```

Năm container phải ở trạng thái `Up` và `(healthy)`. Trong log của `moodle` phải
thấy dòng `www-data = 1000:1000` (hoặc UID tương ứng của tài khoản triển khai).

## 7. Cài đặt Moodle

Mở `http://<địa-chỉ-máy-chủ>`. `config.php` đã có thông tin cơ sở dữ liệu và
địa chỉ lấy từ `.env`, nên trình cài đặt bỏ qua bước cấu hình cơ sở dữ liệu và
chỉ yêu cầu tạo tài khoản quản trị. Thư mục dữ liệu là `/var/www/moodledata`,
driver `mariadb`.

Sau khi cài đặt, kiểm tra cron:

```bash
docker exec -u www-data moodle_web php /var/www/html/admin/cli/cron.php
```

Kết quả phải có dòng `Cron run completed correctly`.

## 8. Cấu hình Redis

Redis là thành phần bắt buộc để giảm tải cơ sở dữ liệu và lưu session.

1. Đăng nhập bằng tài khoản quản trị.
2. Vào **Site administration → Plugins → Caching → Configuration**.
3. Chọn **Add instance**, chọn loại **Redis**.
4. Điền `Server: redis`, `Password: <REDIS_PASSWORD>`, các trường còn lại giữ
   mặc định.
5. Lưu, sau đó trong bảng **Mappings** gán instance vừa tạo cho
   **Application** và **Session**.
6. Xóa cache để áp dụng: **Site administration → Development → Purge caches**.

Kiểm tra kết nối:

```bash
docker exec moodle_redis sh -c 'REDISCLI_AUTH="$REDIS_PASSWORD" redis-cli ping'
```

Kết quả mong đợi: `PONG`.

## 9. Cơ chế phân quyền

Hệ thống không dùng `chmod 777`. Quyền được giải quyết bằng cách đồng nhất UID
giữa tài khoản triển khai trên máy chủ và tài khoản `www-data` trong container.

### 9.1. Nguyên tắc

- Entrypoint của container `moodle` đọc owner của `./moodle` và `./moodledata`,
  sau đó chỉnh `www-data` cho khớp bằng `usermod`/`groupmod`.
- Owner `root` và UID hệ thống nhỏ hơn 1000 bị bỏ qua; trường hợp đó dùng mặc
  định 1000.
- PHP-FPM và cron đều chạy bằng UID này.

Kết quả: tệp do Moodle tạo thuộc tài khoản triển khai, và tệp do tài khoản
triển khai tạo được Moodle đọc ghi bình thường.

### 9.2. Quyền của từng nhóm tệp

| Đường dẫn | Owner | Ghi chú |
|---|---|---|
| `moodle/`, `moodledata/` | tài khoản triển khai | Hai bên cùng toàn quyền |
| `logs/caddy`, `logs/php` | tài khoản triển khai | Container ghi, người dùng đọc và xóa được |
| `logs/mysql`, `logs/redis` | user dịch vụ (`999`) + group tài khoản triển khai | Dịch vụ ghi; group có quyền ghi nhờ mode `2775`/`664` nên người dùng đọc, ghi và xóa được |
| `backup/` | tài khoản triển khai | Kho `backup/restic` do container ghi; thư mục `dbdump` chỉ tồn tại trong lúc job chạy; thư mục phục hồi tạm `restore_*` do script tạo |

Quyền tệp tiêu chuẩn là thư mục `755` và tệp `644`. Nếu phát hiện tệp `777`
trong cây thư mục, lần khởi động kế tiếp sẽ hạ về `755`/`644`.

### 9.3. Ép UID/GID khác

Trường hợp máy chủ có nhiều tài khoản và cần chỉ định rõ:

```bash
id -u
id -g
```

Bỏ comment hai dòng sau trong `.env`, điền giá trị vừa đọc:

```text
PUID=1001
PGID=1001
```

Sau đó chạy lại:

```bash
docker compose up -d --build
```

### 9.4. Lệnh trong container

`docker exec` mặc định chạy bằng `root`. Khi cần tạo hoặc sửa tệp trong
`moodle`/`moodledata` từ container, chỉ định người dùng:

```bash
docker exec -it -u www-data moodle_web bash
```

Tệp do `root` tạo trong container sẽ không thuộc tài khoản triển khai cho đến
lần khởi động lại tiếp theo.

## 10. Kiểm tra sau triển khai

Thực hiện đủ danh sách sau trước khi chuyển sang production.

```bash
# 1. Trạng thái dịch vụ
docker compose ps

# 2. UID của www-data
docker exec moodle_web id www-data

# 3. Quyền thư mục dữ liệu
ls -ln moodledata | head -5

# 4. Ghi tệp từ tài khoản triển khai
touch moodledata/.write_test && rm -f moodledata/.write_test

# 5. Ghi tệp từ Moodle
docker exec -u www-data moodle_web php -r 'file_put_contents("/var/www/moodledata/.m_test","x");'
ls -ln moodledata/.m_test
rm -f moodledata/.m_test

# 6. Cron
docker exec -u www-data moodle_web php /var/www/html/admin/cli/cron.php

# 7. Log không có lỗi nghiêm trọng
tail -n 20 logs/php/error.log

# 8. Phản hồi HTTP
curl -s -o /dev/null -w "%{http_code}\n" http://localhost/
```

Kết quả mong đợi: năm container `Up`; UID `1000`; tệp thử có owner `1000 1000`;
cron báo hoàn tất; mã HTTP `200`.

## 11. Backup và phục hồi

Một job restic sao lưu cả cơ sở dữ liệu lẫn tệp người dùng thành hai snapshot,
chạy tự động hằng ngày, giữ 7 bản ngày và 4 bản tuần cho mỗi tag, và chạy tay
được từ host.

### 11.1. Cơ chế tự động

Supercronic trong container `cron` chạy ba tác vụ: cron Moodle mỗi phút, xoay log
lúc 0 giờ và backup restic lúc 2 giờ. Mọi container nhận `TZ` từ `.env` (mặc định
`Asia/Ho_Chi_Minh`), nên mốc giờ là giờ Việt Nam và khớp với Location settings của
Moodle.

`scripts/restic-job.sh` chạy trực tiếp trong container `cron` và làm theo thứ tự:

1. Khởi tạo `backup/restic` nếu kho chưa có.
2. Dump cơ sở dữ liệu ra `/backup/dbdump/moodle.sql` bằng
   `mariadb-dump --single-transaction --quick --skip-lock-tables`, dùng tài khoản
   Moodle và kết nối `db`. Image PHP cài `mariadb-client` (client MariaDB)
   và `restic`; tệp dump có quyền `600`.
3. Dừng nếu dump rỗng hoặc thiếu `CREATE TABLE`, trước khi chạm vào kho.
4. Backup thư mục dump thành snapshot host `moodle`, tag `db`.
5. Backup `moodledata` thành snapshot host `moodle`, tag `files`; loại trừ
   `cache`, `localcache`, `temp`, `sessions`, `muc`, `environment`,
   `antivirus_quarantine` và `trashdir`.
6. Xóa tệp SQL gốc ngay sau khi restic xong, nên `backup/` không giữ bản không
   mã hóa.
7. Dọn theo từng tag: `--tag db` và `--tag files`, mỗi tag `--keep-daily 7`
   `--keep-weekly 4`, rồi một lần `restic prune` để giải phóng khối không còn dùng.

Hai snapshot thay vì một là điều kiện để dọn theo từng tag: snapshot gộp chỉ giữ
hoặc bỏ được cả cụm. Mỗi tag giữ tối đa 7 bản ngày và 4 bản tuần; các bản trùng
nhau được tính một lần. Restic khử trùng lặp và nén theo khối, nên mỗi bản dump
22 MB gần như không đổi chỉ thêm khoảng 1 MB.

`--single-transaction` cho một ảnh chụp InnoDB nhất quán khi site vẫn chạy. Tệp
được đọc sau đó vài giây nên có thể mới hơn bản ghi trỏ tới nó; tệp thừa không
ảnh hưởng. Backup lỗi không chạy bước dọn, nên các bản tốt cuối cùng vẫn còn.

### 11.2. Backup thủ công

```bash
bash scripts/restic-backup.sh
```

Wrapper gọi đúng job trong container nên chạy tay và chạy tự động dùng chung
logic, sau đó in 3 snapshot mới nhất và dung lượng kho.

Kết quả mong đợi:

- Hai snapshot mới trong `backup/restic`: một tag `db` cho `/backup/dbdump`, một
  tag `files` cho `/var/www/moodledata`.
- `docker exec moodle_web restic ls latest --tag db /backup/dbdump` thấy
  `moodle.sql`.
- `backup/dbdump` trên host rỗng sau khi job xong, vì bản SQL đã bị xóa.
- Dung lượng kho chỉ tăng theo phần thay đổi.

### 11.3. Phục hồi cơ sở dữ liệu

```bash
bash scripts/restic-restore.sh --db
```

Script phục hồi dump ra `backup/restore_<thời-gian>/backup/dbdump/moodle.sql` và
in lệnh import, không đụng cơ sở dữ liệu đang chạy. Khi đã kiểm tra, dùng
`--db --in-place`: script hỏi xác nhận, dừng `moodle` và `cron`, import bằng
`root` trong `moodle_db`, khởi động lại, xóa cache và tự xóa thư mục tạm. Dump có
`DROP TABLE IF EXISTS` cho từng bảng, và script bỏ dòng
`SET @@GLOBAL.GTID_PURGED` còn sót trước khi import.

### 11.4. Phục hồi tệp

`--files` phục hồi `moodledata` ra thư mục tạm:

```bash
bash scripts/restic-restore.sh --files
```

Khi đã kiểm tra, dùng `--files --in-place`; script dừng site trong lúc chép, kiểm
tra chủ sở hữu, khởi động lại, xóa cache và tự xóa thư mục tạm.

Không truyền cờ nào để phục hồi cả hai phần. Có thể truyền ID snapshot lấy từ
`docker exec moodle_web restic snapshots`:

```bash
bash scripts/restic-restore.sh 9711dea3 --db
bash scripts/restic-restore.sh 9711dea3 --files --in-place
```

### 11.5. Xuất dump ra tệp SQL rời

`restic-export.sh` phục hồi snapshot `db` mới nhất trong container rồi chép
`moodle.sql` ra host, mặc định ghi ngoài thư mục triển khai với quyền `600`:

```bash
bash scripts/restic-export.sh
bash scripts/restic-export.sh --out=/media/usb/moodle.sql
bash scripts/restic-export.sh 9711dea3 --out=~/old.sql
```

Tệp là SQL thuần, import được ở bất kỳ client MariaDB nào và chuyển cho
người không có mật khẩu restic. Chuyển đi rồi xóa, vì đây là bản không mã hóa.

### 11.6. Dọn bản backup

`restic-clean.sh` có `--dry-run` và yêu cầu gõ `XOA`:

```bash
bash scripts/restic-clean.sh --dry-run
bash scripts/restic-clean.sh
```

Mặc định script xóa toàn bộ snapshot của host `moodle` nhưng giữ kho và mật
khẩu; thêm `--repo` để xóa cả thư mục `backup/restic`, lần backup sau tự khởi tạo
kho mới. Script không đụng tới `moodledata/`.

Đổi `RESTIC_PASSWORD` trong `.env` làm các snapshot cũ không đọc được, vì mật khẩu
mã hóa khóa của kho. Muốn giữ dữ liệu thì chạy `docker exec -it moodle_web restic
key passwd` với mật khẩu cũ một lần; muốn làm lại từ đầu thì sửa `.env`, chạy
`docker compose up -d moodle`, rồi `bash scripts/restic-clean.sh --repo` và
`bash scripts/restic-backup.sh`.

### 11.7. Lưu trữ ngoài máy chủ

Bản backup nằm trên cùng ổ đĩa với hệ thống nên không đủ an toàn. Đồng bộ kho ra
ngoài bằng rsync, rclone hoặc lưu trữ đối tượng:

```bash
rclone sync backup/restic remote:moodle/restic
```

Có thể đổi `RESTIC_REPOSITORY` sang `s3:`, `rclone:` hoặc `sftp:` để restic đẩy
trực tiếp ra ngoài. Tần suất khuyến nghị: hằng ngày, sau job tự động.

## 12. Log và xoay log

| Dịch vụ | Đường dẫn | Định dạng |
|---|---|---|
| Caddy | `logs/caddy/access.log` | JSON, xoay nội bộ 100 MB, giữ 30 tệp trong 30 ngày |
| PHP | `logs/php/error.log` | Lỗi; bản xoay vòng tách theo ngày |
| MariaDB | `logs/mysql/error.log` | Chỉ log lỗi |
| Redis | `logs/redis/redis.log` | Log mức notice |

Supercronic chạy `scripts/log-rotate.sh` lúc 0 giờ (giờ Việt Nam), giữ log 30 ngày.
Khi cần giải phóng dung lượng ngay, chạy `scripts/log-clean.sh` từ host: script
duyệt mọi thư mục con của `logs/`, truncate các tệp còn đang mở và xóa tệp đã
xoay vòng nhưng giữ nguyên cây thư mục. Dùng `--dry-run` trước và gõ `XOA` để
xác nhận. Log của Docker engine được giới hạn 10 MB mỗi tệp và tối đa 3 tệp cho
mỗi container.

MariaDB chỉ bật `--log-error`. Không bật `general-log` và `slow-log` vì hai loại
này có thể sinh vài GB mỗi ngày. Khi cần phân tích truy vấn chậm, thêm tạm ba
tham số vào `command:` của dịch vụ `db`:

```text
--slow-query-log=1 --slow-query-log-file=/var/log/mysql/slow.log --long-query-time=2
```

Sau khi phân tích xong, bỏ ba tham số này và chạy lại `docker compose up -d db`.

Nếu tệp log cũ còn thuộc `root`, container `db`/`redis` tự chown lại khi khởi
động. Trường hợp hệ thống tệp không cho ghi tệp log, hai dịch vụ vẫn chạy và
chuyển log ra `docker logs` kèm cảnh báo.

## 13. Vận hành

### 13.1. Lệnh thường dùng

```bash
docker compose ps                    # trạng thái
docker compose logs -f moodle        # log trực tiếp
docker compose restart moodle        # khởi động lại web
docker compose down                  # dừng, giữ dữ liệu
docker compose up -d                 # chạy lại
docker compose pull db redis cron      # cập nhật image nền
```

### 13.2. Dọn dẹp

```bash
docker system prune -a
```

Lệnh này xóa image không dùng và container đã dừng. Volume dữ liệu được giữ
nguyên; sau khi dọn, chạy `docker compose pull db redis cron` rồi `docker compose up -d
--build` để dựng lại.

Hai lệnh sau xóa dữ liệu và chỉ được dùng khi đã có backup:

```bash
docker compose down -v
docker system prune -a --volumes
```

### 13.3. Theo dõi dung lượng

```bash
df -h
du -sh moodledata backup logs
docker system df
```

Khi `moodledata` tăng nhanh, kiểm tra dung lượng khóa học và chính sách lưu
trữ tệp trong phần quản trị Moodle.

## 14. Domain và HTTPS

Khi triển khai chính thức, thay `:80` trong `Caddyfile` bằng tên miền. Caddy
tự xin và gia hạn chứng chỉ Let's Encrypt; không cần certbot. Khối `tls` với
`key_type p384` đã có sẵn; Caddy chỉ nhận một `key_type` mỗi chính sách, nên
không có fallback tự động. HSTS đã có `preload`. OCSP stapling Caddy bật mặc
định.

Quy trình đầy đủ, bao gồm thay URL trong cơ sở dữ liệu và kiểm tra, được
trình bày trong tài liệu **HƯỚNG DẪN THAY ĐỔI DOMAIN HỆ THỐNG LMS**.

## 15. Bảo mật

- Chỉ mở cổng 22, 80, 443. MariaDB và Redis không bao giờ mở ra Internet.
- Đăng nhập SSH bằng khóa, tắt xác thực mật khẩu và đăng nhập `root`:

```bash
sudo sed -i 's/^#\?PasswordAuthentication .*/PasswordAuthentication no/' /etc/ssh/sshd_config
sudo sed -i 's/^#\?PermitRootLogin .*/PermitRootLogin no/' /etc/ssh/sshd_config
sudo systemctl restart ssh
```

Chỉ thực hiện sau khi đã xác nhận đăng nhập bằng khóa hoạt động.

- Tệp `.env` phải có quyền `600`. Ba mật khẩu `MARIADB_ROOT_PASSWORD`,
  `MOODLE_DB_PASSWORD` và `REDIS_PASSWORD` phải khác nhau.
- `moodle/config.php` đọc mật khẩu cơ sở dữ liệu từ biến môi trường
  `MOODLE_DB_PASSWORD`; không lưu mật khẩu trực tiếp trong tệp.
- Caddy gửi kèm các header: `Strict-Transport-Security` (chỉ khi HTTPS),
  `Content-Security-Policy`, `X-Content-Type-Options`, `Referrer-Policy`,
  `Cross-Origin-Opener-Policy`, `Permissions-Policy`, và đặt `Server: LMS-System`
  thay vì để lộ tên máy chủ thật. Chính sách CSP chỉ cho `'self'` cộng các nguồn
  YouTube mà Moodle dùng.
- Caddy giới hạn 30 yêu cầu `POST` mỗi phút cho mỗi IP trên
  `/login/index.php` và `/login/token.php`.
- `Caddyfile` đảm nhận toàn bộ quy tắc của webroot: chặn tệp ẩn, `install.xml`,
  `environment.xml`, `role_schema.xml`, `thirdpartylibs.xml`, `apis.json`,
  `licenses.json`, `*.schema.json`, `/lib/db/`, `/lib/tests/`,
  `/lib/phpunit/` và các đuôi `*.bak`, `*.config`, `*.sql`, `*.ini`, `*.log`,
  `*.sh`, `*.inc`, `*.swp`, `*.dist`; đồng thời chuyển các đường dẫn không tồn
  tại sang `r.php` và chuẩn hóa `/thu-muc` thành `/thu-muc/`.
- Bật cập nhật bảo mật tự động của hệ điều hành và kiểm tra định kỳ:

```bash
sudo apt update && sudo apt upgrade
sudo systemctl status unattended-upgrades
```

- Đặt lịch sao lưu ngoài máy chủ và kiểm tra khả năng phục hồi định kỳ.

### 15.1. Đổi mật khẩu MariaDB và Redis

Thực hiện khi mới triển khai hoặc khi cần thay mật khẩu định kỳ. Làm theo thứ
tự dưới đây để không mất kết nối.

1. Đổi mật khẩu trong MariaDB:

```bash
docker exec -it moodle_db sh
```

Trong container, mở MariaDB bằng mật khẩu root hiện tại:

```bash
mariadb -u root -p
```

Chạy các lệnh sau, thay giá trị mẫu bằng mật khẩu mới:

```sql
ALTER USER 'moodle_user'@'%' IDENTIFIED BY 'mat-khau-moi';
ALTER USER 'root'@'localhost' IDENTIFIED BY 'mat-khau-root-moi';
ALTER USER 'root'@'%' IDENTIFIED BY 'mat-khau-root-moi';
FLUSH PRIVILEGES;
EXIT;
```

Thoát container bằng `exit`.

2. Cập nhật ba biến trong `.env` cho khớp giá trị vừa đặt. Không dùng ký tự
   `#` và `$` trong mật khẩu để tránh bị cắt khi đọc tệp.

3. Áp dụng cấu hình mới:

```bash
docker compose up -d db redis moodle
docker exec -u www-data moodle_web php admin/cli/cron.php
```

`moodle/config.php` đọc `MOODLE_DB_PASSWORD` từ biến môi trường nên không cần
sửa tệp. Redis nhận mật khẩu mới qua `--requirepass` khi container được tạo
lại; cache và phiên đăng nhập cũ bị xóa, người dùng đăng nhập lại một lần.

## 16. Xử lý sự cố

| Hiện tượng | Nguyên nhân | Cách xử lý |
|---|---|---|
| Cổng 80 hoặc 443 đã bị chiếm | Dịch vụ khác đang chạy | `sudo ss -lntp` để xác định, dừng dịch vụ đó hoặc đổi cổng |
| Trả về 502 sau khi `up` | PHP-FPM chưa sẵn sàng | Chờ 1 đến 2 phút; kiểm tra `docker compose logs moodle` |
| `up` báo thiếu image | Image bị xóa bởi `prune` | `docker compose pull db redis cron` rồi `docker compose up -d --build` |
| `pull` bị timeout | Mạng máy chủ không ổn định | Chạy lại lệnh; phần đã tải sẽ tiếp tục |
| Build báo `No releases available for package "pecl.php.net/redis"` | `pecl.php.net` gián đoạn hoặc bị chặn | Dockerfile build phpredis từ GitHub với `PHPREDIS_VERSION`; nếu GitHub lỗi thì tự chuyển sang PIE (`phpredis/phpredis`), cuối cùng mới dùng pecl. Chạy lại `docker compose build --no-cache moodle` |
| Build `caddy` lỗi tải Go module | Máy chủ không truy cập được `proxy.golang.org` | Kiểm tra mạng rồi chạy lại `docker compose build caddy`. Nếu không thể build, tạm dùng `image: caddy:2.11-alpine` và bỏ khối `rate_limit` trong `Caddyfile` |
| `Could not open file '/var/log/mysql/error.log' ... Permission denied` | Tệp log cũ thuộc `root` | `docker compose up -d` để container chown lại; nếu vẫn lỗi, xóa tệp log rồi chạy lại |
| `Can't open the log file: Permission denied` (Redis) | Tệp `logs/redis/redis.log` thuộc `root` | Như trên |
| `The designated data directory /var/lib/mysql/ is unusable` | Volume còn dữ liệu của lần khởi tạo lỗi hoặc của phiên bản MariaDB cũ | Backup, sau đó `docker compose down -v`, `up -d` và phục hồi |
| Không sửa hoặc xóa được tệp khi SSH | Sai owner | `sh scripts/fix-perms.sh` |
| `grep: .env: Permission denied` | `.env` thuộc `root` hoặc user khác | `ls -ln .env`, sau đó `sudo chown "$USER":"$USER" .env` và `chmod 600 .env` |
| Moodle báo không ghi được `moodledata` | Sai owner hoặc sai quyền | `sh scripts/fix-perms.sh`, sau đó khởi động lại `moodle` |
| Sai mật khẩu trong `.env` | Đã đổi sau khi khởi tạo | Với tài khoản MariaDB đã tạo, phải đổi trong MariaDB hoặc tạo lại volume |
| Trang quản trị báo cron chưa chạy | Supercronic chưa chạy tác vụ | `docker logs moodle_cron` và chạy tay `cron.php` |
| `cron` không khởi động | Crontab sai cú pháp hoặc image chưa có Supercronic | `docker exec moodle_cron supercronic -test /etc/moodle-crontab`, rồi `docker compose build moodle` |
| `RESTIC_PASSWORD chua duoc dat trong .env` | Thiếu biến trong `.env` hoặc container chưa nhận biến mới | Điền `RESTIC_PASSWORD` rồi `docker compose up -d moodle` |
| `wrong password or no key found` khi chạy restic | `RESTIC_PASSWORD` khác mật khẩu lúc tạo kho | Dùng đúng mật khẩu cũ; nếu mất, kho không đọc được |
| `@@GLOBAL.GTID_PURGED cannot be changed` khi import | Bản dump cũ còn dòng GTID | Dùng `scripts/restic-restore.sh --db` (tự lọc) hoặc tạo snapshot mới bằng `bash scripts/restic-backup.sh` |
| `mariadb-dump: Got error: 2025` khi backup | Client không kết nối được tới `db` | Kiểm tra `MOODLE_DB_HOST`, `MOODLE_DB_NAME`, tài khoản trong `.env`, rồi `docker logs moodle_db` |
| `No space left on device` khi backup | Snapshot tích lũy | `bash scripts/restic-clean.sh --dry-run` rồi dọn theo nhu cầu |
| Đổi mã nguồn nhưng không thấy thay đổi | OPcache không kiểm tra thời gian tệp | `docker compose restart moodle` |
| Đĩa đầy | Log hoặc bản backup tích lũy | `du -sh logs backup`, dọn theo chính sách lưu trữ |

## 17. Phụ lục

### 17.1. Đường dẫn quan trọng

| Đường dẫn | Nội dung |
|---|---|
| `/var/www/html` | Mã nguồn Moodle trong container |
| `/var/www/moodledata` | Dữ liệu Moodle trong container |
| `moodle/config.php` | Cấu hình kết nối và đường dẫn |
| `Caddyfile` | Cấu hình proxy, TLS và header |
| `.env` | Mật khẩu và tham số môi trường |
| `logs/` | Log của năm dịch vụ |
| `backup/` | Kho restic `backup/restic` chứa bản dump cơ sở dữ liệu và tệp |

### 17.2. Tên container

```text
moodle_caddy
moodle_db
moodle_redis
moodle_web
moodle_cron
```

### 17.3. Lệnh chẩn đoán nhanh

```bash
docker compose ps
docker compose logs --tail=100 moodle
docker exec moodle_web id www-data
docker exec moodle_db sh -c 'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" mariadb-admin -u root ping'
docker exec moodle_redis sh -c 'REDISCLI_AUTH="$REDIS_PASSWORD" redis-cli ping'
curl -sI http://localhost/
```

### 17.4. Tệp cấu hình

Cấu trúc thư mục và nội dung nguyên văn của toàn bộ tệp cấu hình nằm trong tài
liệu **CẤU TRÚC VÀ CẤU HÌNH HỆ THỐNG**. Tài liệu đó đủ để dựng lại khung triển
khai khi mất kho mã nguồn.
