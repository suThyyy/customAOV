# Team & Tournament — Migration Review / Guide

## DEV state and provenance

Migrations 14–19 đã được **user apply thành công qua Supabase SQL Editor trên DEV**. Không replay các files này. Migration ledger có thể rỗng do manual application; không repair ledger và không suy missing migrations từ ledger.

Reviewed project: `https://mbgiwrocfacxianindfp.supabase.co`, PostgreSQL 17.11. Codex Final Audit dùng `supabase_read_only_user`, `transaction_read_only=on`; chỉ metadata/read-only postflight, không fixture/DML/DDL remote.

- User-provided: preflight PASS; apply 14–19 SUCCESS; graph 372/372 PASS; Business PASS; Rework V2 PASS; postflight PASS.
- Codex-verified: source/DEV parity trong scope; postflight PASS với community_lock_order=true; source tests 35/35 PASS; historical migrations không đổi.
- Supplementary Acceptance V2 A–F: **56 assertions PASS (user-provided)**.
- Concurrency: **NOT RUN**. Không có implicit acceptance cho 105 cases hoặc Frontend handoff.

## Actual object parity

Final Audit kiểm tra 10 module tables, 94 columns + 4 Room columns, 75 constraints bổ sung, 21 indexes valid/ready và 24 enabled triggers. 28 new function bodies/signatures + 2 private Core clones khớp source. 112 existing Core functions khớp expected patched source và metadata; 177 baseline constraints không drift. RLS/private table grants và public/private RPC ACL qua postflight. Không tuyên bố whole-database equivalence ngoài scope.

Đợt supplementary đọc lại DEV signatures/definitions trước khi viết tests, đặc biệt UUID/composite/JSONB return types và normal-match/next-series lifecycle. Không sửa business functions để accommodate test.

## Applied migration inventory — reference only

1. `20261218_14_team_tournament_schema.sql`: schema, FK/index/constraints, discriminator, integrity và RPC-only RLS.
2. `20261218_15_competition_graph.sql`: deterministic SE/DE/group compiler.
3. `20261218_16_competition_commands.sql`: Core contract pinning, Team/event/registration/placement commands và Community hooks.
4. `20261218_17_competition_progression.sql`: resolution, standings/tie, awards.
5. `20261218_18_competition_rooms.sql`: private START/confirm clones, Room guards, result/Forfeit/immutability.
6. `20261218_19_competition_reads.sql`: read contracts and explicit EXECUTE grants.

Mỗi file là one-time migration, không idempotent replay. Preflight và competition_assert_core pin baseline **trước patch**; không chạy chúng để chứng minh post-apply parity vì source Core đã được patch có chủ đích. Dùng postflight và catalog comparison trên applied DEV.

Giữ nguyên bytes của cả historical migrations lẫn 14–19 trong supplementary cleanup. Nếu phát hiện implementation bug, chuẩn bị root cause/forward migration riêng dưới human review; không sửa migration đã apply.

## Run supplementary tests in SQL Editor

File duy nhất: `db/verification/team_tournament_acceptance_tests.sql`.

1. Chọn đúng DEV/disposable project đã apply 14–19, xác nhận không phải Production. Chọn SQL Editor role postgres; suite phải tạo synthetic auth users và test authenticated RPCs bằng SET ROLE.
2. Copy **toàn bộ** file vào editor. File mặc định sẽ dừng ở ENV-01 vì không tự xác nhận môi trường.
3. Sau khi xác nhận môi trường, trong **editor buffer**, thêm dòng sau ngay dưới `BEGIN;`:

   ```sql
   SET LOCAL competition.test_database = 'isolated';
   ```

   Không lưu dòng này vào file repository. Không chạy confirmation riêng rồi chạy suite ở request khác: SQL Editor có thể đổi session.
4. Run toàn bộ buffer trong một request. Không chọn riêng đoạn setup/assertion hoặc bỏ guard. File kiểm tra contracts, tạo fixtures mới, chạy A–F, kiểm tra deferred constraints, trả detail/summary rồi `ROLLBACK;`.
5. PASS chỉ khi không có lỗi và thấy result summary hoàn chỉnh. Lưu case table, assertions_passed và ngày/operator/project vào evidence do operator cung cấp. PASS 56 assertions hiện dựa trên báo cáo runtime của user, không phải Codex tự chạy fixture.
6. Nếu lỗi, lưu testcase/error và chạy `ROLLBACK;` khi cần trước lần tiếp theo. Không bỏ assertion để vượt lỗi. Không thêm COMMIT. Không chạy file trên Production dù có ROLLBACK.

Business/Rework V2 dùng cùng cách xác nhận thủ công. Cleanup chỉ bỏ automatic SET và thêm hướng dẫn; business assertions đã PASS được giữ nguyên.

Không tạo permanent helper/table: helper functions thuộc pg_temp, results table TEMP; tất cả fixture writes nằm trong transaction rollback. UUID riêng và predicates scope theo fixture tránh chọn business rows có sẵn.

## Security, concurrency and recovery

Giữ existing grants/authorization của Custom Room; Tournament discriminators/parent-child guards và private Core clones không thay đổi. Latest cancel semantics, official-vs-actual score và audited Match ID correction giữ nguyên. Không có migration/publication/grant change trong đợt này.

Global advisory lock và deterministic row-lock approach giữ nguyên. Sequential retries trong supplementary không kiểm chứng independent-session concurrency. Operational graph budget 2048 nodes chưa được load benchmark; không phải cap 32 Teams.

Không blind DROP/DOWN hoặc repair ledger. Sau khi có data, recovery cần audited forward repair, giữ Games, receipts, historical Team identities và awards. DEV PASS không tự cho phép shared/Production deployment. HUY-51 vẫn là human-review/accepted-contract gate trước Frontend.

## Finalization evidence — 19/12/2026

User xác nhận Supplementary Acceptance V2 PASS 56 assertions trên Supabase DEV. Source fixture dùng hai Host độc lập: Host C1 duyệt Teams 1–3, Host C2 duyệt Team 4; environment confirmation chỉ được nhập thủ công trong SQL Editor. Kết quả 56/56 là human-provided runtime evidence; Codex chỉ xác minh source và source tests. Concurrency, full RPC authorization/bypass matrix, remaining DE permutations và trace 105 acceptance cases còn mở. Backend contract sẵn sàng để human review cho conditional Frontend handoff; HUY-51 chưa được coi là approved.
