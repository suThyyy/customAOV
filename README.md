# CustomAOV Backend

Repository Backend của CustomAOV: Supabase SQL, RPC, RLS, authorization, business rules và verification. Ứng dụng React, website deployment, Mock và Supabase SDK nằm trong [customaov-platform](https://github.com/suThyyy/customaov-platform).

## Phạm vi hiện tại

- `db/migrations/`: SQL canonical, giữ nguyên bytes và checksum.
- `db/verification/`: preflight/postflight và security verification.
- `tests/`: migration/security assertions, disposable PostgreSQL/PGlite regression.
- `docs/`: operational runbooks và release history.
- `db/legacy/fastify/`: archive Drizzle lịch sử; **không phải migration Supabase, không apply**.
- `db_script.sql`: baseline lịch sử, không dùng để replay Production.

Room Modes v2 đã được PO nghiệm thu localhost với Supabase thật. Production đã apply **01–07 → 09 → 08**, postflight do PO xác nhận PASS. Git release Backend main: `8b4e60a8885ad56e92f96e956c08f4018ee2c51b`; Frontend main: `87be3e3426361727a303092a64226a3ae905a682`. Không suy Git release thành hosted E2E/deployment PASS; HUY-38 vẫn cần Preview evidence.

Xem [admin correction runbook](docs/ADMIN_RESULT_CORRECTION_RUNBOOK.md), [release register](https://github.com/suThyyy/customaov-platform/blob/main/docs/product/ROOM_MODES_RELEASE_REGISTER.md) và [Phase B separation](docs/ARCHITECTURE_SEPARATION.md).

## Verification độc lập

Dùng Node.js >=22 và npm. Không cần Frontend node_modules.

```powershell
npm ci --ignore-scripts --omit=optional
npm test
npm run test:phase3
```

`npm test` chạy các assertion migration/security bằng Node. `test:phase3` dùng PGlite disposable trong memory, bao gồm BO3/5/7.

Các suite native `test:foundation`, `test:room-modes`, `test:admin-correction`, `test:audit`, `test:concurrency` cần PostgreSQL disposable với pgcrypto. Chỉ dùng runtime đã có và được chấp thuận; không cài Docker/WSL/PostgreSQL để thay thế một check bị BLOCKED. Fixture fingerprint/private metadata phải có đúng định dạng yêu cầu của runner; không dùng Production connection làm fallback. Native optional dependency không được cài trong đợt này.

## Website cũ đã retire trong source local

Legacy HTML/JS/CSS/assets và test browser/client đã được loại khỏi working tree theo PO approval. Có thể phục hồi từ Git lịch sử; xem manifest trong tài liệu separation. Không có product website mới được build từ repository này.

**GitHub Pages setting chưa bị tắt trong đợt này.** Website cũ tại `https://suthyyy.github.io/customAOV/` có thể tiếp tục phục vụ bản đã publish; xóa source local không tự thu hồi site. Người có quyền quản trị cần xử lý Pages/deployment riêng sau review.

Fastify không được chuyển vào Backend. Community/Tournament và các module demo sẽ có Backend Supabase trong công việc tương lai; archive không phải backend đang hỗ trợ.

## Quy tắc vận hành

Không replay migration đã áp dụng. Không commit env, credentials, private Production exports hoặc dữ liệu người chơi. Thay đổi database, release gates, Git push/merge và deployment cần đúng approval riêng. Lịch sử sản phẩm/UI trước separation vẫn nằm trong Git; không áp các hướng dẫn browser cũ như yêu cầu Backend hiện hành.
