# Team & Tournament — Backend Test Report

## 21/12/2026 · Migration 20 validation

Người vận hành xác nhận trên Supabase DEV: preflight PASS, migration 20 áp dụng thành công, postflight PASS và 30/30 behavioral assertions PASS. Đây là bằng chứng do human cung cấp. Codex không chạy lại SQL hoặc kiểm tra database DEV trong vòng finalize này. Concurrency và Supabase UI integration vẫn chưa chạy.

Codex tự chạy lại 35/35 backend source tests bằng Node 22. Frontend workspace được kiểm tra lại riêng khi finalize. Kết quả 30/30 chỉ áp dụng cho fixture migration 20, không hàm ý toàn bộ 105 acceptance cases đã PASS.

## 21/12/2026 · HUY-62 · Kết quả local

- Node 22.24.0 chạy 35/35 source tests. Node 20 mặc định ở thư mục backend không nạp được các test ESM. Các test hiện có không thực thi migration 20.
- Đối chiếu source 07, 17, 18, 19 cho bốn vị trí thay thế duy nhất và tám hash trước/sau. Chưa đối chiếu DEV do Supabase OAuth.
- FE 459 test web, 89 contracts, 18 team-core. Typecheck và hai build thành công. Lint còn hai cảnh báo Fast Refresh ở AppContext. Chrome Mock kiểm tra roster cũ, roster mới, thẻ và modal IN_GAME, 10 starter sau reload.
- Human báo cáo PASS cho preflight, apply, postflight và 30/30 assertions SQL. Codex không tự chạy lại. Concurrency và tích hợp Supabase UI vẫn NOT RUN. Fixture gồm P01–P12 (quyền, phase, stale, xử thua), G01–G05 (START, assignment, bất biến), T01–T07 (dự bị, awards, đổi hồ sơ, chuyển đội trưởng, giải thể, legacy) và ba kiểm tra mỗi chế độ Custom. PREPARING, CLOSED và sai cặp được mô phỏng trên dòng fixture.

## Lịch sử bản 14–19

19/12/2026 · Sau Final Backend Audit; Supplementary Acceptance V2: human-run 56 assertions PASS.

## Evidence ledger

| Check | Result | Nguồn và giới hạn |
|---|---|---|
| Preflight trước apply | PASS | User báo cáo; không replay preflight baseline sau patch |
| Migrations 14–19 | APPLIED SUCCESSFULLY | User chạy SQL Editor trên DEV |
| Graph Tests | PASS 372/372 | User cung cấp; ba formats, 2–32 Teams, bốn deterministic patterns |
| Business Tests | PASS | User cung cấp; Team/registration smoke, không phải toàn bộ T/R cases |
| Rework Tests V2 | PASS | User cung cấp; placement/live BO3/stale Room/active Forfeit/snapshots/standings/negative paths |
| Postflight | PASS | User báo cáo; Codex tự xác minh lại read-only, community_lock_order=true |
| Source ↔ DEV | Verified trong scope | Codex Final Audit: new schema/functions, Core patches, owner/path/ACL/RLS/triggers/indexes |
| Node22 source tests | PASS 35/35 | Codex chạy local; không phải SQL runtime proof |
| Supplementary RPC catalog checks | PASS 18/18 | Codex read-only: exact signatures, return types và authenticated EXECUTE; không gọi mutation RPC |
| git diff --cached --check | PASS sau staging | Codex; reviewed staged deliverables |
| Historical migration checksums | 31/31 unchanged tại Final Audit | Codex; đợt supplementary còn kiểm tra toàn bộ 37 migration files không đổi |
| Supplementary acceptance A–F | **PASS 56 assertions** | User cung cấp kết quả Supplementary Acceptance V2; Codex chưa chạy lại SQL fixture |
| Independent-session concurrency | **NOT RUN** | Không được thay bằng sequential retry tests |

Không có 105-case PASS claim. Không cài infrastructure hoặc chạy lại fixtures remote trong đợt supplementary. Linear HUY-39–51 được rà lại theo evidence mới; trạng thái chỉ đổi khi đủ acceptance criteria.

## Fixture guard cleanup

Business và Rework V2 bỏ automatic `SET LOCAL competition.test_database='isolated'`. Assertions nghiệp vụ, BEGIN, guard và ROLLBACK giữ nguyên. So sánh phần từ `do $$` đến EOF với bản trước cleanup để bảo đảm không nới assertion.

SQL Editor có thể đổi connection giữa các lần Run. Operator xác nhận project DEV/disposable và role postgres, rồi thêm confirmation SET LOCAL ngay sau BEGIN **chỉ trong editor buffer**, chạy toàn bộ buffer cùng một request. Không lưu SET tự xác nhận trong repository. Hướng dẫn chi tiết ở Migration Review/Guide.

## Single-file supplementary runner

`db/verification/team_tournament_acceptance_tests.sql` tạo temp results/helpers và synthetic Accounts/Communities/Teams/events/Rooms. Setup và actions dùng actual public RPCs dưới SET LOCAL ROLE authenticated; fixture operator chỉ seed auth Accounts và cấp organizer role cho Account mới. Không dùng dữ liệu nghiệp vụ có sẵn; không insert fake Game/result/award.

| Test IDs | Coverage | Expected |
|---|---|---|
| ENV-01/02, CONTRACT-01 | Environment/operator guard; 18 RPC signatures/return types/EXECUTE | Fail-fast trước fixture nếu sai contract |
| BO5-01…05 | BO5 A thắng Game1 rồi forfeits; actual/official score, Game/revision count, retry, champion | 1–3 official / 1–0 actual; đúng một Game; replay không đổi state |
| BO7-SCORE-1…7, BO7-OPEN-1…6, BO7-FINAL, BO7-TERMINAL | Seven-game series a/b/a/b/a/b/a, intermediate state, four-win threshold, terminal START | Chỉ finalize tại 4–3; không thêm Game |
| DE-BYE, DE-SELF-*, DE-ROUTE-*, DE-ELIMINATED, DE-RETRY-*, DE-FINAL, DE-SINGLE-GF | Persisted DE3, old/current graph separation, actual START/result, both edge types, eliminated LB loser, LB finalist thắng GF | 4 real series, structural BYEs không Games, single GF/no reset, đúng champion |
| AW-A01…A05 | Live recipients trước title; later Add; recipient Kick; rename/dissolve/read; final retry | Award snapshot không thay đổi hoặc được kế thừa |
| REG-APPROVAL, REG-APPROVAL-ATOMIC | Overlapping Account trong hai Communities' Teams | Second approval bị reject; pending status/version/receipt unchanged |
| REG-LIVE-ADD, REG-LIVE-ATOMIC | Add overlap sau khi cả hai Teams approved | Membership/version/receipt rollback |
| CUSTOM-CREATE/CONFIRM/CANCEL/HISTORY-NORMAL/COMPETITIVE | Core create/join/configure/prepare/5v5/start/confirm; rotate keep hoặc next series; cancel/restart | Guards không chặn Custom; 3 actual Games/Room, một canceled, hai confirmed, snapshot cũ giữ nguyên |
| INTEGRITY-FINAL | Deferred constraints trước summary | Không có deferred fixture failure bị bỏ qua |

`tt_check` fail nếu condition FALSE hoặc NULL. `tt_reject` chỉ chấp nhận exact expected message và SQLSTATE; mọi lỗi khác được raise. Table result chỉ được trả sau khi toàn bộ DO block và deferred checks thành công, trước ROLLBACK. Không coi partial output/notice là suite PASS.

Replay tests giữ nguyên command ID, original version và payload, so sánh event/matches/Rooms/Series/Games/revisions/awards trước/sau. Đây là sequential idempotency evidence nếu chạy PASS, **không** là concurrency evidence.

## Remaining acceptance gaps

- Supplementary Acceptance V2 đã chạy trên DEV theo user: 56 assertions PASS. Chưa có independent Codex SQL rerun hoặc exhaustive case trace.
- Concurrency: Add/Add final slot; approval/approval; cross-Community approval/Add; placement/START; create/create; result/Forfeit; finalization/membership/award; retry race.
- Full scope/token/role matrix, full generic/legacy bypass matrix, Community leave/delete và approval membership-change edge cases chưa đầy đủ.
- DE fixture là X=3 với một deterministic actual-result path; graph sweep 372 simulations không thay thế mọi persisted DE/Forfeit permutation.
- Custom regression mới cover lifecycle hai modes, không cover toàn bộ Hero/Lane, queue refresh/requeue, notifications hoặc mọi legacy endpoint.
- Awards A01–A05 và BO5/BO7 nằm trong 56 assertions PASS theo user; HUY-48/49/50 còn acceptance gaps riêng.
- Benchmark/load và toàn bộ 105 acceptance cases còn cần trace rõ từng kết quả.

## Failure triage

Nếu testcase fail: lưu case ID, SQLSTATE/message và output; ROLLBACK nếu session còn aborted. Phân biệt lỗi fixture với lỗi implementation theo exact DEV contract. Không đổi expected business result hoặc nuốt exception để PASS. Bug implementation thật cần root cause và đề xuất forward migration riêng; không sửa/replay migrations 14–19 đã apply. Dừng HUY-51 để human review.

## Finalization evidence — 19/12/2026

User xác nhận Supplementary Acceptance V2 PASS 56 assertions trên Supabase DEV. Source fixture dùng hai Host độc lập: Host C1 duyệt Teams 1–3, Host C2 duyệt Team 4; environment confirmation chỉ được nhập thủ công trong SQL Editor. Kết quả 56/56 là human-provided runtime evidence; Codex chỉ xác minh source và source tests. Concurrency, full RPC authorization/bypass matrix, remaining DE permutations và trace 105 acceptance cases còn mở. Backend contract sẵn sàng để human review cho conditional Frontend handoff; HUY-51 chưa được coi là approved.
