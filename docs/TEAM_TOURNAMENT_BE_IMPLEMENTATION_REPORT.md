# Team & Tournament — Backend Implementation Report

## 21/12/2026 · HUY-62 · Migration 20 đã áp dụng trên DEV

Nhánh `feat/competition-historical-snapshot` từ main local 08ea76b. Human xác nhận đã áp dụng migration 20 trên Supabase DEV. Preflight, postflight và 30/30 assertions PASS do human thực hiện. Codex chưa kiểm tra database DEV độc lập trong vòng finalize này. Bản 14–19 bên dưới là lịch sử trước đợt bổ sung.

- `competition_progress` gọi `competition_snapshot_member` trong UPDATE hiện có. Chỉ lấy tên, hạng và đường sở trường qua community_person, avatar được lọc, account_id, captain và thời điểm. Giữ điều kiện hoàn tất, danh sách thành viên, tên/logo và khóa chống trùng giải thưởng.
- `command_competition_room` bổ sung một INSERT sau START thành công. Bảng riêng `competition_game_snapshots` dùng game_id làm PK và FK tới header đã seal, JSONB theo đúng 10 member_id. Không mở rộng SELECT trực tiếp của game_players. RLS không có policy cho client, thu hồi quyền trực tiếp và chặn UPDATE/DELETE/TRUNCATE. Không tạo bản ghi từ BYE hay xử thua.
- Tên room_members có thể cũ khi tái sử dụng. `competition_detail_roster` gọi read_game_roster trước rồi ghép hồ sơ lúc START cho Game có snapshot, giữ thứ tự Core. Không thay đổi assignment, tỷ số, lịch sử cũ hay eligibility.
- `read_competition` nối rooms theo PK, giải, node và hai đội, giữ lọc graph_version và thứ tự. Không thêm RPC cho từng trận. FE dùng cùng matchLabel cho thẻ và chi tiết. Lưu lineup chỉ cập nhật version theo migration 18.

## Lịch sử bản 14–19

19/12/2026 · Supplementary acceptance & cleanup · branch `feat/tournament_v1.1`.

## Current state and evidence

Migrations 14–19 **đã được user apply thành công trên Supabase DEV**. Các sửa CASE/manual fixture đã được đồng bộ vào source. Đợt supplementary này không sửa bất kỳ migration nào, không apply/replay và không chạy SQL fixture trên Supabase.

| Validation | Status | Evidence owner |
|---|---|---|
| Preflight trước apply | PASS | User cung cấp |
| Migrations 14–19 | APPLIED SUCCESSFULLY | User cung cấp; objects thực tế được Codex kiểm tra |
| Graph Tests | PASS 372/372; SE/DE/GROUP_KNOCKOUT, X=2–32 | User cung cấp |
| Business Tests | PASS | User cung cấp |
| Rework Tests V2 | PASS | User cung cấp |
| Postflight | PASS, community_lock_order=true | User cung cấp và Codex tự chạy lại read-only trong Final Audit |
| Source tests | PASS 35/35 | Codex tự chạy |
| Source ↔ DEV parity | Verified trong phạm vi migrations/dependencies | Codex read-only Final Audit |
| Supplementary A–F | **PASS 56 assertions** | User chạy Supplementary Acceptance V2 trên DEV; Codex chưa chạy lại SQL fixture |
| Independent-session concurrency | **NOT RUN** | Chưa có evidence |

Final Audit xác minh 10 tables, 94 columns mới + 4 Room columns, 75 constraints bổ sung, 21 valid/ready indexes, 24 triggers bổ sung; 28 function definitions mới + 2 Core clones và 112 Core functions sau expected patches khớp. 177 baseline constraints và Core metadata không drift. Đây không phải tuyên bố toàn bộ schema ngoài scope tương đương.

Không coi source tests là runtime acceptance. Không tuyên bố toàn bộ 105 acceptance cases PASS. Linear HUY-39–51 được rà lại theo evidence mới; HUY-51 giữ human approval gate. Conditional FE handoff chỉ sau khi contract được chấp nhận rõ ràng.

## Changed files trong đợt supplementary

- `db/verification/team_tournament_business_tests.sql`: bỏ automatic environment confirmation, thêm hướng dẫn SQL Editor; business assertions giữ nguyên.
- `db/verification/team_tournament_rework_tests.sql`: cùng cleanup guard, giữ nguyên V2 business body/assertions.
- `db/verification/team_tournament_acceptance_tests.sql`: một file standalone A–F, synthetic UUID fixtures, public RPCs dưới authenticated role, pg_temp helpers, result summary, BEGIN/ROLLBACK.
- Bốn tài liệu hiện tại: Implementation Report, Backend Contract, Backend Test Report và Migration Review/Guide.

Không sửa business rules, migration bytes, FE, package/dependencies hoặc infrastructure. Local commit được user yêu cầu sau final verification; không push/deploy.

## Supplementary coverage

| Nhóm | Assertions được chuẩn bị | Runtime |
|---|---|---|
| BO5 | Actual 1–0, official Forfeit 1–3, một Game/revision, correct champion, exact-payload retry không đổi state | PASS theo user (56 assertions chung) |
| BO7 | Bảy actual Games theo a/b/a/b/a/b/a; mỗi intermediate score/phase; chỉ 4–3 finalize; reject extra START | PASS theo user (56 assertions chung) |
| DE | Persisted DE3 qua public START/result RPCs; regenerate giữ old graph; current-version winner/loser edges; LB elimination; BYEs không Games; LB finalist thắng single GF; replay invariance | PASS theo user (56 assertions chung) |
| Awards A01–A05 | Snapshot đúng live members tại final; Add trước/sau title; Kick; rename/dissolve; read lịch sử; final retry không duplicate | PASS theo user (56 assertions chung) |
| Registration | Một Account trong hai Teams thuộc hai Communities; reject second approval và live Add; assert membership/status/version/receipt rollback | PASS theo user (56 assertions chung) |
| Custom Room | NORMAL và COMPETITIVE: create, join, configure, prepare, save 5v5, START, confirm, rotate/next series, cancel, restart; history/snapshot/discriminator | PASS theo user (56 assertions chung) |

56 assertions PASS là human-provided evidence cho toàn suite, không phải số PASS độc lập cho từng nhóm. Hai Host độc lập duyệt Teams 1–3 trong C1 và Team 4 trong C2.

Các fixture rows chỉ thuộc UUID được tạo trong suite. Không có INSERT/UPDATE trực tiếp vào Game/result/award tables để giả lập kết quả. Snapshot so sánh trước/sau retry được scope theo tournament. Helper assertion coi NULL là failure; expected-error helper kiểm tra cả SQLSTATE P0001 và exact message.

RPC return types được kiểm tra trước setup: create_community/open_competition_room là UUID, command_community là void, join_open_room là room_members composite, command/read v2 là JSONB. UUID/composite được wrap to_jsonb; actor_query dùng p_capture=false cho void và calls bỏ kết quả.

## Findings and remediation

- **M1 fixed in source:** hai scripts cũ không tự SET isolated nữa. Operator phải xác nhận đúng DEV trong cùng SQL Editor request; BEGIN, guard, ROLLBACK và toàn bộ business assertions được giữ.
- **M2 partially addressed:** đã bổ sung executable coverage A–F; đã có 56 assertions PASS theo user. Concurrency, full generic bypass/permissions matrix, exhaustive BO/DE permutations và toàn bộ 105-case mapping chưa được coi là hoàn tất.
- **L1 addressed:** các báo cáo đã tách human-provided evidence với Codex-verified evidence; không còn mô tả DEV là chưa apply.
- Không có implementation bug mới được xác nhận bằng runtime trong đợt này. Nếu suite fail, giữ nguyên assertion, lưu testcase/error và chẩn đoán; không sửa migration đã apply. Bug thực sự cần đề xuất forward migration riêng.
- Operational budget 2048 graph nodes và conservative advisory lock giữ nguyên; chưa có load/concurrency benchmark.

## Human review gate

User đã hoàn tất supplementary review và yêu cầu local backend commit. HUY-51 cần accepted contract/handoff trước Frontend. 56 supplementary assertions không thay thế concurrency suite, full authorization/bypass matrix hoặc exhaustive acceptance. Linear evidence/status được cập nhật theo acceptance thực tế; HUY-51 vẫn cần human approval. Không deploy hay migrate để đóng gate.

## Finalization evidence — 19/12/2026

User xác nhận Supplementary Acceptance V2 PASS 56 assertions trên Supabase DEV. Source fixture dùng hai Host độc lập: Host C1 duyệt Teams 1–3, Host C2 duyệt Team 4; environment confirmation chỉ được nhập thủ công trong SQL Editor. Kết quả 56/56 là human-provided runtime evidence; Codex chỉ xác minh source và source tests. Concurrency, full RPC authorization/bypass matrix, remaining DE permutations và trace 105 acceptance cases còn mở. Backend contract sẵn sàng để human review cho conditional Frontend handoff; HUY-51 chưa được coi là approved.
