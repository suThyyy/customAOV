# Apply migration 24–26 (Super Admin) lên Supabase

**Trạng thái: ĐÃ APPLY 24/12/2026.** Project `mbgiwrocfacxianindfp`, Owner duyệt, agent chạy qua Supabase SQL Editor. Preflight `READY` (61/61), postflight `DONE` (221/221); trước và sau đều 48 tài khoản, 63 phòng, 4 cộng đồng, 4 giải, 129 tướng. Không chạy lại ba file này.

Mỗi file được gửi dưới dạng một lệnh `DO` chứa nguyên nội dung đã commit (bỏ `begin;` và `commit;` ngoài cùng, mã hóa base64), có kiểm tra md5 trước khi chạy. SQL Editor tự thụt dòng khi nhận chữ gõ, nên không nhập thẳng file nhiều dòng bằng công cụ tự động.

## Cách đã định

Copy file bằng PowerShell, mở ở thư mục repo. Phải có `-Encoding UTF8`, nếu không chữ tiếng Việt sẽ hỏng:

```powershell
Get-Content -Raw -Encoding UTF8 <file> | Set-Clipboard
```

| Bước | File | Được đi tiếp khi |
|---|---|---|
| 1 | `db/verification/release_24_26_preflight.sql` | Cột `verdict` là `READY` |
| 2 | `db/migrations/20261222_24_platform_admin_accounts.sql` | Không báo lỗi |
| 3 | `db/migrations/20261222_25_platform_admin_config.sql` | Không báo lỗi |
| 4 | `db/migrations/20261222_26_platform_admin_moderation.sql` | Không báo lỗi |
| 5 | `db/verification/release_24_26_postflight.sql` | Cột `verdict` là `DONE`, dòng `90 info` giống bước 1 |

Chạy bước 5 trước khi ai đó sửa cấu hình hay khóa tài khoản, vì nó kiểm tra trạng thái ban đầu. Bước 2–4 có thể hiện cảnh báo thao tác phá hủy: file có `drop constraint` (thay ngay bằng bản có thêm `CANCELLED`) và các hàm chứa `delete`.

## Khi có trục trặc

- `STOP`: dừng lại, gửi các dòng có `ok = false` (nằm trên cùng). Không tự sửa database.
- Bước 2, 3 hoặc 4 báo lỗi: mỗi file là một transaction nên file đó không để lại gì. Dừng và gửi lỗi, không chạy file sau.
- Không biết đã chạy chưa: không chạy lại, chạy `postflight` để xem.
- Bước 1 và 5 chỉ đọc, chạy lại bao nhiêu lần cũng được.

## Ảnh hưởng và cách lùi

- Có hiệu lực ngay với web hiện tại: mỗi người mở tối đa 5 phòng cùng lúc (không tính phòng của kèo và giải). Các công tắc đều bật, các giới hạn khác giữ như cũ.
- Thêm trigger ghi trên mọi bảng `public` và trigger đăng ký trên `auth.users`.
- Chưa có script hoàn tác sau khi đã commit; có lỗi thì viết migration sửa tiếp. Đã apply thì giữ nguyên byte của ba file.

## Sau khi apply

1. Supabase Auth > Multi-Factor: TOTP phải ở trạng thái bật.
2. Super Admin đăng nhập, mở `/platform-admin`, cài mã xác thực ngay. Trước lúc đó, ai có mật khẩu đều cài được mã của họ.

## SHA-256 (xuống dòng LF)

| File | SHA-256 |
|---|---|
| `_24` | `cf375878de88d38e14792853e53ae61e42cc9d86da07c25675109e6d8c98a426` |
| `_25` | `619354be077b723a22d6a5f37cbeeee554bd5bb27ec7269dbedfa69c33e72ab6` |
| `_26` | `1776ab21667e6fb702d79d29aa8916320a34ea91c0774daad24fee805bdfb0f3` |

## Kiểm tra trên Postgres local

`npm run test:release-24-26`: preflight, apply với xuống dòng CRLF và quyền mặc định của Supabase, postflight, chạy sai thứ tự, lỗi giữa file, chạy lần hai, và các trường hợp phải báo `STOP`.
