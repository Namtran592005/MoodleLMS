## 1. Điều kiện trước khi thực hiện

- [ ] Tên miền đã trỏ bản ghi `A` về IP máy chủ.
- [ ] Cổng 80 và 443 mở từ Internet.
- [ ] Đã sao lưu cơ sở dữ liệu và tệp: `bash scripts/restic-backup.sh`.
- [ ] Đã ghi lại địa chỉ cũ đang dùng trong `MOODLE_WWWROOT`.
- [ ] Có quyền sửa `Caddyfile` và `.env`.

Kiểm tra DNS trước khi tiếp tục:

```bash
nslookup lms.example.vn
```

Kết quả phải trả về đúng IP máy chủ. Caddy cần cổng 80 để xác thực tên miền
khi cấp chứng chỉ.

## 2. Dừng hệ thống

```bash
docker compose down
```

Dừng hoàn toàn để Caddy nhả cổng và nhận cấu hình mới ở lần khởi động sau.
Không dùng `down -v`.

## 3. Cập nhật Caddyfile

Mở `Caddyfile`, thay dòng đầu:

```text
:80 {
```

thành:

```text
lms.example.vn {
```

Giữ nguyên toàn bộ nội dung còn lại: header bảo mật, CSP, HSTS, cấu hình
`reverse_proxy` và log.

Trong khối `tls`, bỏ comment dòng `curves` để bật bộ đường cong TLS mới:

```caddyfile
tls {
	key_type p384
	curves x25519mlkem768 secp384r1 x25519 secp256r1
}
```

Dòng này chỉ hợp lệ khi site chạy HTTPS; giữ comment khi còn `:80`.

## 4. Cập nhật cấu hình Moodle

Đặt trong `.env`:

```bash
MOODLE_WWWROOT=https://lms.example.vn
MOODLE_SSLPROXY=true
```

Rồi tạo lại container:

```bash
docker compose up -d moodle
```

`MOODLE_SSLPROXY=true` bắt buộc khi Caddy kết thúc TLS và chuyển tiếp HTTP vào
PHP-FPM. Thiếu giá trị này, Moodle sinh liên kết `http://` và có thể gây vòng lặp
chuyển hướng. Không cần sửa `config.php`.

`config.php` trong repo đã đặt `$CFG->directorypermissions = 0755` để Moodle
không tạo thư mục với quyền `777`.

## 5. Khởi động và thay địa chỉ trong cơ sở dữ liệu

```bash
docker compose up -d
sleep 20
docker exec -it -u www-data moodle_web php /var/www/html/public/admin/tool/replace/cli/replace.php --search=http://localhost --replace=https://lms.example.vn --shorten --non-interactive
docker exec -it -u www-data moodle_web php /var/www/html/admin/cli/purge_caches.php
```

Thay `http://localhost` bằng địa chỉ cũ thực tế. Công cụ `replace` quét toàn bộ
cơ sở dữ liệu nên thời gian chạy tỉ lệ với kích thước dữ liệu. Không ngắt
tiến trình giữa chừng.

Kiểm tra địa chỉ Moodle đang dùng:

```bash
docker exec -u www-data moodle_web php -r 'define("CLI_SCRIPT", true); require("/var/www/html/config.php"); echo $CFG->wwwroot, PHP_EOL;'
```

Kết quả phải là địa chỉ mới.

## 6. Kiểm tra

```bash
curl -sI https://lms.example.vn | grep -iE "HTTP|strict-transport|content-security-policy"
```

| Hạng mục | Điều kiện đạt |
|---|---|
| Trang chủ | Mã HTTP 200, tự chuyển sang HTTPS |
| Chứng chỉ | Trình duyệt không cảnh báo, tên miền khớp |
| HSTS | Có header `Strict-Transport-Security` |
| Đăng nhập | Thành công, không có vòng lặp chuyển hướng |
| Khóa học | Nội dung, ảnh, video nhúng hiển thị đầy đủ |
| Tệp đính kèm | Tải lên và tải xuống bình thường |
| Cron và Redis | Hoạt động như trước khi đổi địa chỉ |

Kiểm tra thêm liên kết cũ trong nội dung khóa học và trong cấu hình plugin.

## 7. Phương án không gián đoạn

Khi hệ thống đang chạy và không thể dừng, có thể nạp lại cấu hình Caddy mà
không dừng container:

```bash
docker exec moodle_caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile
```

Sau đó vẫn phải cập nhật `MOODLE_WWWROOT` và `MOODLE_SSLPROXY` trong `.env`, tạo
lại container `moodle`, chạy công cụ thay địa chỉ và xóa cache.
Phương án này phù hợp với lần đổi tên miền tiếp theo; lần đầu bật HTTPS nên
dùng `down`/`up` để tránh trạng thái chứng chỉ chưa sẵn sàng.

## 8. Quay lui

```bash
docker compose down
```

Sửa `Caddyfile` về `:80` và đặt lại trong `.env`:

```bash
MOODLE_WWWROOT=http://localhost
MOODLE_SSLPROXY=false
```

Tạo lại container `moodle`, rồi thay địa chỉ theo chiều ngược:

```bash
docker compose up -d moodle
docker exec -it -u www-data moodle_web php /var/www/html/public/admin/tool/replace/cli/replace.php --search=https://lms.example.vn --replace=http://localhost --shorten --non-interactive
docker exec -it -u www-data moodle_web php /var/www/html/admin/cli/purge_caches.php
```

## 9. Sự cố thường gặp

| Hiện tượng | Nguyên nhân | Cách xử lý |
|---|---|---|
| Caddy không lấy được chứng chỉ | DNS chưa trỏ đúng IP, hoặc cổng 80/443 bị chặn | Kiểm tra `nslookup`, tường lửa và nhà cung cấp VPS |
| Vòng lặp chuyển hướng HTTP và HTTPS | Chưa đặt `MOODLE_SSLPROXY=true` | Thêm biến trong `.env`, tạo lại container và xóa cache |
| Ảnh và tệp vẫn trỏ địa chỉ cũ | Chưa chạy công cụ thay địa chỉ | Chạy lại với đúng giá trị `--search` |
| Trang hiển thị nhưng CSS/JS lỗi | CSP chặn tên miền mới | Kiểm tra console trình duyệt, cập nhật `Caddyfile` nếu cần |
| Lỗi 502 sau khi đổi cấu hình | PHP-FPM chưa sẵn sàng | Chờ 1 đến 2 phút, kiểm tra `docker compose logs moodle` |
| Chứng chỉ hết hạn | Caddy không gia hạn được | Kiểm tra DNS và dung lượng ổ đĩa, xem log Caddy |
| Đăng nhập thất bại sau đổi địa chỉ | Cookie gắn với tên miền cũ | Xóa cache trình duyệt, đăng nhập lại |
