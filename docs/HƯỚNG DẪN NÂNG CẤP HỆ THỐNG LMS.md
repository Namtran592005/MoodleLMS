## 1. Nguyên tắc

- Luôn sao lưu trước khi nâng cấp. Không có bản sao lưu hợp lệ thì không tiếp
  tục.
- Thực hiện ngoài giờ cao điểm và thông báo trước cho người dùng.
- Bật chế độ bảo trì trong suốt quá trình.
- Nâng cấp tuần tự từng phiên bản chính, không nhảy cóc nhiều phiên bản.
- Kiểm tra tương thích của plugin và theme trước khi bắt đầu.

## 2. Chuẩn bị

### 2.1. Kiểm tra tài nguyên

```bash
df -h
free -h
docker compose ps
```

Ổ đĩa cần trống ít nhất gấp đôi dung lượng `moodle` và `moodledata` để chứa
bản sao lưu và mã nguồn mới.

### 2.2. Ghi lại trạng thái hiện tại

```bash
grep -m1 "release" moodle/version.php
```

Lưu lại phiên bản, danh sách plugin và các tùy chỉnh đang dùng để đối chiếu
sau khi nâng cấp.

### 2.3. Kiểm tra plugin và theme

Trong phần quản trị, vào **Site administration → Plugins → Plugins overview**
và kiểm tra các mục có cảnh báo. Ghi lại plugin cài thêm ngoài bộ chuẩn và
phiên bản tương ứng.

## 3. Sao lưu

### 3.1. Sao lưu cơ sở dữ liệu và tệp

```bash
bash scripts/restic-backup.sh
docker exec moodle_web restic ls latest --tag db /backup/dbdump
```

Snapshot tag `db` phải chứa `moodle.sql`. Job giữ 7 bản ngày và 4 bản tuần cho
mỗi tag, và chỉ thêm phần thay đổi, nên chạy trước khi nâng cấp là đủ để quay lui
cả cơ sở dữ liệu lẫn tệp.

### 3.2. Sao lưu mã nguồn và cấu hình

```bash
sudo tar -czf ~/moodle_before_upgrade.tar.gz .
```

Tệp nén là lớp thứ hai cho mã nguồn và cấu hình. Giữ cả `backup/restic` và tệp
nén ngoài thư mục triển khai. Không đặt bản sao lưu trong chính thư mục sẽ bị
thay thế.

## 4. Bật chế độ bảo trì

```bash
docker exec -it -u www-data moodle_web php /var/www/html/admin/cli/maintenance.php --enable
```

Kiểm tra bằng trình duyệt: trang phải hiển thị thông báo bảo trì.

## 5. Thay mã nguồn

### 5.1. Dừng hệ thống

```bash
docker compose down
```

Không dùng `down -v`.

### 5.2. Giữ lại mã nguồn cũ

```bash
mv moodle moodle-old
mkdir moodle
tar -xzf ~/moodle-5.x.tgz -C moodle --strip-components=1
```

### 5.3. Khôi phục cấu hình

Sau khi giải nén mã nguồn mới, chép lại tệp cấu hình quan trọng từ bản cũ để
không mất các tuỳ chỉnh của hệ thống:

```bash
cp moodle-old/config.php moodle/config.php
```

`moodle/config.php` đọc thông tin từ `.env`, nên nếu `.env` đã đúng thì không cần
sửa thêm. Xác nhận các biến còn đúng:

```bash
grep -E "^(MOODLE_WWWROOT|MOODLE_SSLPROXY|MOODLE_DB_)" .env
```

Kiểm tra tệp đã có mặt:

```bash
ls -l moodle/config.php
```

### 5.4. Đối chiếu tùy chỉnh

```bash
diff -rq moodle-old moodle | grep -v "config.php"
```

Các mục cần giữ lại:

| Thành phần | Vị trí |
|---|---|
| `config.php` | Thư mục gốc mã nguồn |
| Plugin cài thêm | `moodle/public/mod`, `moodle/public/blocks`, `moodle/public/local` |
| Theme tùy chỉnh | `moodle/public/theme` |
| Tệp ngôn ngữ tùy chỉnh | `moodledata/lang` |

Chép lại từng thành phần từ `moodle-old` sang `moodle`, sau đó kiểm tra phiên
bản plugin tương thích với bản Moodle mới.

## 6. Nâng cấp cơ sở dữ liệu

```bash
docker compose up -d --build
sleep 20
docker exec -it -u www-data moodle_web php /var/www/html/admin/cli/upgrade.php
```

Kết quả hợp lệ có dòng `Upgrade completed successfully!`.

Nếu quá trình dừng giữa chừng:

1. Đọc thông báo lỗi để xác định plugin hoặc bảng gây lỗi.
2. Tạm thời vô hiệu hóa plugin đó nếu lỗi xuất phát từ plugin.
3. Chạy lại `upgrade.php`.

Sau khi nâng cấp xong:

```bash
docker exec -it -u www-data moodle_web php /var/www/html/admin/cli/purge_caches.php
docker exec -it -u www-data moodle_web php /var/www/html/admin/cli/maintenance.php --disable
```

## 7. Kiểm tra sau nâng cấp

| Hạng mục | Cách kiểm tra |
|---|---|
| Trang chủ và khóa học | Mở vài khóa học, kiểm tra ảnh và video |
| Đăng nhập | Thử tài khoản quản trị, giáo viên và học viên |
| Theme | Màu sắc, logo, slide, SCSS tùy chỉnh |
| Plugin | Danh sách plugin không có cảnh báo phiên bản |
| Redis | Mapping Application và Session còn đúng |
| Cron | `docker logs moodle_cron`, hoặc chạy tay `cron.php` |
| Tải tệp | Tải lên tệp khoảng 50 MB |
| Ngôn ngữ | Giao diện tiếng Việt và các gói ngôn ngữ khác |
| Log | `logs/php/error.log` không có lỗi mới |

Kiểm tra thêm bằng dòng lệnh:

```bash
docker exec -u www-data moodle_web php /var/www/html/admin/cli/cron.php
curl -s -o /dev/null -w "%{http_code}\n" http://localhost/
```

## 8. Quay lui

Điều kiện: lỗi nghiêm trọng không thể khắc phục trong thời gian cho phép.

```bash
docker compose down
rm -rf moodle
mv moodle-old moodle
docker compose up -d --build
bash scripts/restic-restore.sh --db --in-place
docker exec -it -u www-data moodle_web php /var/www/html/admin/cli/purge_caches.php
docker exec -it -u www-data moodle_web php /var/www/html/admin/cli/maintenance.php --disable
```

Sau khi quay lui, kiểm tra lại trang chủ và đăng nhập trước khi mở hệ thống cho
người dùng.

## 9. Sau khi ổn định

- Giữ `moodle-old` và bản sao lưu ít nhất 7 ngày.
- Chạy một bản backup mới và đồng bộ ra ngoài máy chủ.
- Ghi lại phiên bản mới vào sổ theo dõi vận hành.
- Xóa `moodle-old` và các bản sao lưu tạm sau khi hết thời gian theo dõi.

## 10. Lưu ý kỹ thuật

- OPcache được cấu hình `validate_timestamps=0`. Sau khi thay mã nguồn phải
  khởi động lại container `moodle`, nếu không PHP vẫn dùng mã cũ.
- Không chạy `upgrade.php` khi chế độ bảo trì chưa bật.
- Không nâng cấp plugin trước khi nâng cấp lõi.
- Nếu nâng cấp PHP cùng lúc, kiểm tra lại tiện ích mở rộng trong
  `php/Dockerfile` và chạy `docker compose up -d --build` để build lại image.
- Với cơ sở dữ liệu lớn, `upgrade.php` có thể chạy hàng chục phút. Không ngắt
  tiến trình giữa chừng.


## 11. Nâng cấp bằng Git (thay thế tarball)

Thư mục `moodle/` trên máy chủ là một bản clone của
`https://github.com/moodle/moodle.git` (nhánh `MOODLE_503_STABLE`). Vì `config.php`
không nằm trong source Moodle, còn plugin/theme tuỳ chỉnh là tệp untracked, nên
`git reset --hard` chỉ cập nhật lõi và giữ nguyên tuỳ chỉnh.

### 11.0. Thu gọn lịch sử git

Sau vài lần cập nhật, `.git` có thể lớn hơn mã nguồn (837 MB so với 717 MB trong
bản triển khai này). Trang web chỉ cần commit đang chạy. Script thay `.git` bằng
bản clone depth 1 đúng commit hiện tại, không đụng mã nguồn hay plugin/theme:

```bash
cd ~/moodle
bash scripts/moodle-git-shrink.sh --dry-run
bash scripts/moodle-git-shrink.sh
```

Script từ chối chạy khi có thay đổi tracked chưa commit hoặc `HEAD` khác
`origin`, giữ `config.php` và các tệp untracked, không dừng container. Kết quả:
còn một commit shallow, `git fetch` và `git reset --hard origin/MOODLE_503_STABLE`
vẫn hoạt động. Lịch sử trước commit hiện tại bị bỏ, nên tạo bundle trước nếu cần
rollback về commit cũ:

```bash
git -C moodle bundle create ~/moodle-history.bundle --all
```

### 11.1. Kiểm tra trạng thái trước khi nâng cấp

```bash
cd ~/moodle/moodle
git status --short
git log -1 --oneline
git branch --show-current
```

### 11.2. Bật bảo trì và cập nhật code trên cùng nhánh

Bật chế độ bảo trì trước khi kéo bản mới:

```bash
docker exec -u www-data moodle_web php /var/www/html/admin/cli/maintenance.php --enable
```

Cập nhật mã nguồn trên cùng nhánh:

```bash
cd ~/moodle/moodle
git fetch origin
git reset --hard origin/MOODLE_503_STABLE
```

Kiểm tra phiên bản mới:

```bash
grep -oE "release  = '[^']*'" public/version.php
```

### 11.3. Quyền, restart và nâng cấp DB

Chuẩn hoá quyền và restart container để nhận mã nguồn mới:

```bash
cd ~/moodle
bash scripts/fix-perms.sh
docker compose restart moodle
```

Đợi container healthy, sau đó nâng cấp cơ sở dữ liệu và xoá cache:

```bash
docker exec -u www-data moodle_web php /var/www/html/admin/cli/upgrade.php --non-interactive
docker exec -u www-data moodle_web php /var/www/html/admin/cli/purge_caches.php
```

Tắt chế độ bảo trì sau khi nâng cấp xong:

```bash
docker exec -u www-data moodle_web php /var/www/html/admin/cli/maintenance.php --disable
```

### 11.4. Khi lên nhánh mới hơn

Đổi sang nhánh mới (thay `<phiên bản>` bằng số nhánh tương ứng):

```bash
cd ~/moodle/moodle
git fetch origin
git checkout -b local MOODLE_<phiên bản>_STABLE
# hoặc: git reset --hard origin/MOODLE_<phiên bản>_STABLE
```

Sau đó chạy lại mục 11.2 và 11.3.

### 11.5. Rollback nhanh

```bash
cd ~/moodle/moodle
git reset --hard <commit-cu>
cd ..
bash scripts/fix-perms.sh
docker compose restart moodle
```

Sau khi thu gọn lịch sử (mục 11.0), commit cũ không còn trong `.git`; rollback
bằng bản backup hoặc `git fetch` lại đúng commit/tag cần thiết.

### 11.6. Lưu ý

- `config.php` không bị ghi đè vì không tracked trong source Moodle.
- Plugin/theme tuỳ chỉnh là untracked, giữ nguyên qua `git reset --hard`.
- OPcache `validate_timestamps=0`: phải restart container `moodle` sau cập nhật.
- Nếu Moodle mới thêm tệp trùng tên tuỳ chỉnh, `git reset --hard` sẽ báo lỗi; kiểm tra `git status` trước.
