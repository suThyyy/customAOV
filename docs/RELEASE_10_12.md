# Apply migration 10–12 lên Supabase

**Trạng thái: ĐÃ APPLY 11/12/2026.** Project `mbgiwrocfacxianindfp`, Owner duyệt, agent chạy qua Supabase SQL Editor trong Edge của Owner. Preflight `READY` (78/78), postflight `DONE` (104/104); trước và sau đều 31 phòng, 0 phòng mở, 0 ván đang chạy, 6 tài khoản. Không chạy lại ba file này.

Mỗi file được dán dưới dạng một lệnh `DO` chứa nguyên nội dung đã commit (bỏ `begin;` và `commit;` ngoài cùng), có kiểm tra md5 trước khi chạy. Postflight xác nhận mã nguồn hàm khớp.

## Cách đã định

Copy file bằng PowerShell (mở ở thư mục repo). Phải có `-Encoding UTF8`, nếu không chữ tiếng Việt sẽ hỏng:

```powershell
Get-Content -Raw -Encoding UTF8 <file> | Set-Clipboard
```

| Bước | File | Được đi tiếp khi |
|---|---|---|
| 1 | `db/verification/release_10_12_preflight.sql` | Cột `verdict` là `READY` |
| 2 | `db/migrations/20261210_10_room_flow_v2.sql` | Không báo lỗi |
| 3 | `db/migrations/20261210_11_community_core.sql` | Không báo lỗi |
| 4 | `db/migrations/20261210_12_community_event_rooms.sql` | Không báo lỗi |
| 5 | `db/verification/release_10_12_postflight.sql` | Cột `verdict` là `DONE` |

## Khi có trục trặc

- `STOP`: dừng lại, gửi các dòng có `ok = false` (nằm trên cùng). Không tự sửa database.
- Bước 2, 3 hoặc 4 báo lỗi: mỗi file là một transaction nên file đó không để lại gì. Dừng và gửi lỗi, không chạy file sau.
- Mất mạng giữa chừng, không biết đã chạy chưa: không chạy lại, chạy `postflight` để xem.
- Bước 1 và 5 chỉ đọc, chạy lại bao nhiêu lần cũng được.

## Ảnh hưởng và cách lùi

- `_10` có hiệu lực ngay với web Production hiện tại: chủ phòng tự vào hàng chờ khi tạo phòng, Match ID không bắt buộc, lịch sử ẩn ván bị hủy.
- `_11`, `_12` chủ yếu thêm mới; web chỉ dùng khi `COMMUNITY_RPC_APPLIED = true`. `_12` định nghĩa lại `require_room_organizer` để chủ phòng của kèo điều hành được phòng đó.
- Chưa có script hoàn tác `_10` sau khi đã commit; có lỗi thì viết migration sửa tiếp.
- Đã apply thì giữ nguyên byte của ba file này.

## SHA-256 (xuống dòng LF)

| File | SHA-256 |
|---|---|
| `_10` | `66b28a5c1857c3f3c76647366f8a3c9b4f24e42b72f2bf3c7f63042dadd6fd97` |
| `_11` | `f5ac6195b8e14a6bff1f6d29f3339e87d2ec5fc49e5d518649d63ad40bca60a3` |
| `_12` | `d97a7b13af35b1b19d59e38b2fbe9deeef5f13f630516400bee3c2dacdadffc3` |

## Kiểm tra trên Postgres local

`npm run test:release-10-12`: preflight, apply với xuống dòng CRLF và quyền mặc định của Supabase, postflight, và các trường hợp phải báo `STOP`.
