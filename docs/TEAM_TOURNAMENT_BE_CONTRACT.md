# Team & Tournament Backend Contract — review candidate

## Bổ sung migration 20 · HUY-62 / HUY-56

Bản 14–19 đã được bàn giao. Human xác nhận migration 20 đã áp dụng trên Supabase DEV, preflight và postflight PASS, 30/30 assertions PASS. Codex chưa độc lập đối chiếu DEV trong vòng finalize này. Giữ nguyên chữ ký RPC và các trường hiện có.

- `read_competition` trả roster khi BTC hoặc thành viên Community của đội có quyền. Khi hoàn tất, đọc từ `historical_roster` cả dự bị, không nối ngược hồ sơ hiện tại. Ví dụ rút gọn của một phần tử mới
  `{"account_id":"…","captain":true,"display_name":"Linh","avatar_url":null,"rank":"cao-thu","lane":"mid","snapshot_at":"2026-12-21T02:00:00Z"}`.
  Bản cũ chỉ có account_id và captain vẫn hợp lệ. Trường chưa biết có thể thiếu hoặc null.
- `matches[]` có thêm `room_phase` cho graph hiện tại. Ví dụ `{"node_id":"W1-1","room_phase":"IN_GAME"}`. Giá trị null nếu phòng chưa mở, sai cặp hoặc người đọc thiếu quyền. Chỉ BTC, thành viên hai đội hoặc người có quyền Room được thấy phase. Khách và người ngoài không có quyền nhận null. Không trả lobby hoặc assignment trong match.
- OPEN, PREPARING, IN_GAME, BETWEEN_GAMES, MATCH_COMPLETE, SERIES_COMPLETE và CLOSED dùng trạng thái Core. UI ưu tiên BYE, FORFEIT và kết quả đã chốt. Chỉ dùng suy luận cũ khi thiếu khóa.
- `read_game_detail_v2` và Game trong `read_competition_room` giữ quyền Core. Ví dụ rút gọn
  `{"roster":{"players":[{"member_id":"…","account_id":"…","display_name":"Linh","rank":"cao-thu","captain":true,"preferred_lane":"mid","avatar_url":null,"snapshot_at":"2026-12-21T01:00:00Z"}]},"game":{"assignments":[{"member_id":"…","hero":"Alice","lane":"support"}]}}`.
  member_id là ID trong Room. Lane thực và Hero chỉ lấy từ assignments cùng member_id. START ghi hồ sơ, xác nhận kết quả chốt phân công. Game cũ và Custom Room giữ payload Core.
- Chỉ lưu tham chiếu HTTPS public Supabase Storage theo danh sách cho phép, bỏ URL ký tạm, query, fragment và nguồn ngoài. Không sao chép file. Chủ sở hữu vẫn có thể thay hoặc xóa ảnh. `read_competition_achievements` giữ nguyên dữ liệu giải thưởng.

## Lịch sử bản 14–19

19/12/2026 · v1.1 supplementary acceptance · **Migrations 14–19 đã apply trên DEV; contract vẫn chờ accepted handoff HUY-51**.

User cung cấp: preflight PASS, migrations APPLIED SUCCESSFULLY, Graph 372/372 PASS, Business PASS, Rework V2 PASS và postflight PASS. Codex xác minh source/DEV parity và tự chạy read-only postflight (community_lock_order=true), source tests 35/35 PASS. Supplementary Acceptance V2 **56 assertions PASS (user-provided)**; concurrency **NOT RUN**. Không suy các kết quả này thành 105-case PASS. Đợt cleanup không đổi API/business rules hoặc migration đã apply.

Supplementary runner: `db/verification/team_tournament_acceptance_tests.sql`. Runtime checks return types trước fixtures: create_community → uuid, command_community → void, open_competition_room → uuid, join_open_room → room_members, các command/read RPC v2 → jsonb. SQL test helper wrap UUID/composite bằng to_jsonb và dùng p_capture=false cho void hoặc khi bỏ kết quả; không đổi RPC signature để phù hợp fixture.

## Transport, identity và transaction

Supabase PostgREST RPC; dùng Auth hiện tại. Mutations đòi permanent authenticated Account. Team Captain lấy từ `competition_teams.captain_id`, Host review dùng Community owner/admin, BTC là `competition_tournaments.btc_id` được tạo bởi Community manager. Không global Host bypass.

RPC ghi nhận UUID command do client tạo; retry phải giữ nguyên command ID và payload. Receipt khóa theo `(actor_id,command_id)`, trả `replayed`; payload khác trả COMMAND_MISMATCH. Public tables của module không cấp quyền đọc/ghi trực tiếp. SECURITY DEFINER dùng search_path cố định. Invitation plaintext chỉ có trong kết quả RPC cấp link và receipt private, không có trong read DTO.

Mọi mutation module lấy advisory transaction lock `(18672701,1)` trước Community/Room row locks. `command_community` được bổ sung cùng lock trước row lock; đây là lựa chọn bảo toàn tính nhất quán cho quy mô nhỏ/vừa, có giới hạn throughput phải đo. Không dùng client GUC làm permission bypass. Membership và registration uniqueness kiểm tra ngay trong command, cộng deferred integrity triggers.

## Schema

| Table | Contract |
|---|---|
| competition_teams | Community FK, name/logo, một captain_id, version, deleted_at tombstone |
| competition_team_members | PK team/account; unique Community/account; FK tới real Community membership; active rows only |
| competition_team_requests | Pending/approved/rejected; unique pending Community/requester; quyết định reviewer/time |
| competition_tournaments | BTC, Community, scope/format/state, metadata/dates, invite hash private, version/graph_version, JSON graph/placements, lock/champion/completion |
| competition_registrations | Unique event/Team; pending/approved/rejected; Team identity snapshot, historical_roster khi completed |
| competition_matches | PK event/node; graph version, sides, BO/schedule, unique Room/Series, official result/score/reason/actor |
| competition_lineups | Preparation: account, side a/b, slot 1–5; unique account and side/slot per Room |
| competition_tie_orders | BTC-confirmed full group ordering; chỉ được đổi vị trí thực sự hòa |
| competition_achievements | Unique event/account/CHAMPION; immutable tournament/Team name/date |
| competition_receipts | Private actor/command/payload/result audit + retries |

`rooms.competition_tournament_id` + `competition_node_id` là discriminator/relationship riêng; `competition_team_a_id/b_id` lưu matchup mà Room được bind. Tournament dùng Room Core COMPETITIVE BO1/3/5/7. Một Room cho mỗi versioned graph node. Version bracket cũ/Room đã đóng được giữ sau regenerate. Direct DML vào Tournament Room và các child tables bị chặn ngoài execution role postgres; kiểm tra cả OLD/NEW parent. Custom Room giữ grants/RPC cũ.

## command_competition(p_command_id uuid, p_action jsonb) → jsonb

`type` bắt buộc. UUID/datetime là JSON strings; version integer; absent/null date là không cấu hình. Team edit và BTC commands nhận version đọc từ snapshot. create/request không cần version.

| type | Required payload fields ngoài type | Result chính |
|---|---|---|
| request_team | community_id,name; logo optional | request_id |
| review_team | request_id,decision approve/reject; reason optional | request_id,team_id (null nếu reject) |
| edit_team | team_id,version,name; logo optional | team_id,version |
| add_member / kick_member / appoint_captain | team_id,version,account_id | team_id,version |
| dissolve_team | team_id,version,confirm_name chính xác | team_id,version |
| create_tournament | community_id,name,scope,format; description/rules/banner,starts_at/ends_at/registration_ends_at,points_per_win optional | tournament_id = command_id,version=0 |
| edit_tournament | tournament_id,version,name,scope,format; metadata như create | tournament_id,version |
| publish / open_registration / close_registration | tournament_id,version | tournament_id,version |
| issue_invitation | tournament_id,version | tournament_id,version,token |
| register_team | tournament_id,team_id; INVITATION thêm token,confirm=true | registration_id |
| review_registration | tournament_id,version,registration_id,decision approve/reject; reason optional | tournament_id,version |
| generate | tournament_id,version | tournament_id,version |
| place | tournament_id,version,slot (initial slot number as string),team_id (null để unassign) | tournament_id,version |
| configure_match | tournament_id,version,node_id,best_of,scheduled_at nullable | tournament_id,version |

Team fixed max 10, creation chỉ Captain; direct Add/Kick. Đổi Captain atomic không có nomination acceptance. Dissolve giải phóng membership, giữ Team identity. Community member removal chặn Captain chưa handover/dissolve; regular member bị xóa khỏi Team. Community deletion dissolve Teams nhưng giữ Tournament identity/results để BTC xử lý Forfeit.

State: DRAFT → REGISTRATION_OPEN → REGISTRATION_CLOSED → READY (generate) → IN_PROGRESS (START/Forfeit) → COMPLETED. Registration scope không đổi khi đã có registration; format/points có thể đổi trước lock nhưng invalidate graph và đóng Room cũ, yêu cầu Generate lại. Generate lấy toàn bộ approved pool; chưa có subset selector. Review registration trước graph generation. Membership vẫn thay đổi sau lock, approval không bị reset.

## Graph và standings

Internal `competition_graph(text,integer)` không cấp client EXECUTE. Graph JSON `{format,count,initial:[{kind:INITIAL,slot,group?}],groups:[{id,size,offset}],nodes:[{id,stage,group?,sources:[source,source]}],final}`.

Source: `{kind:INITIAL,slot}`; `{kind:WINNER|LOSER,match}`; `{kind:GROUP_RANK,group,rank}`; `{kind:BYE}`. Unresolved dependency được biểu diễn bằng source chưa resolved, không tự coi là BYE. Graph node IDs được prefix `vN:` khi persisted; identity ổn định trong một version. Structural BYE node không tạo Room/Game/player statistics.

SE next power of two, không BYE-vs-BYE round đầu. DE loser sources đi LB, single GF kể cả X=2. Group G=max(1,floor(X/4+0.5)), balanced groups, top 2; round robin mọi cặp một lần; cross-pair adjacent groups khi có thể, odd final group dùng deterministic mapping. Proposed operational budget trong candidate: **2048 structural nodes**, tính trước khi allocate graph; giới hạn overflow 65536 vẫn là lớp bảo vệ đầu vào. JSONB concatenation và repeated progression scans có chi phí quadratic dưới global advisory lock; budget hạn chế transaction work, chưa phải throughput benchmark. Không có product cap 32 Teams; test thêm SE64. Điều chỉnh budget sau load test và human review.

Placement/move/swap/unassign và regeneration gọi rebuild resolution trong cùng transaction. Read graph trả known participants và structural BYE ngay; không cần mở Room. Rebuild chỉ được chạy trước lock, xóa preparation đã stale, discard Core drafts/selected queue và bind lại Room còn hợp lệ. Không có Game nào được phép tồn tại khi rebind; nếu có, transaction fail.

Standings `{complete,unresolved,rows:[{team_id,points,difference,played,h2h,tied,fallback}]}`. Points từ official series result, difference official score, H2H wins giữa tập hòa points/difference. Chưa giải quyết tie thì không propagate qualifiers.

`resolve_competition_tie(p_tournament_id uuid,p_version bigint,p_group integer,p_order uuid[]) → void`: BTC, group complete và unresolved; p_order chứa đúng toàn bộ Teams group một lần, không được vượt ranking points/difference/H2H. Ghi quyết định rồi propagate. Đây là I fallback trong spec, không phải configurable tie engine.

## Tournament Room

`open_competition_room(p_tournament_id uuid,p_node_id text) → uuid`: BTC, resolved current node; create-or-get. Trước reuse, khóa match/Room, kiểm tra graph version, resolved sources, stored matchup, discriminator, status và phase. BYE/TBD/stale graph không được reuse. Placement giữ UUID logical Room và invalidate prep; regeneration đóng Room của version cũ. Tạo Room chưa lock graph.

`command_competition_room(p_room_id uuid,p_version bigint,p_command_id uuid,p_action jsonb) → {room_id,version,game_id,replayed}`:

| type | Payload | Semantics |
|---|---|---|
| lineup | players:[{account_id,side:a/b,slot:1…5}] | 0…10 prepared starters; reserves = live members chưa chọn; same-Team, outside active Game |
| start | Không thêm fields | Đủ assigned initial slots và đúng live 5v5; snapshot + first lock atomic |
| result | game_id,match_id nullable,winner:a/b,confirm:true | Latest confirm Core; persist score_a/b sau mỗi confirmed Game, chỉ full series mới propagate |
| forfeit | loser_team_id,reason,confirm:true | Official winner threshold/loser actual wins; active Game có ended_at/cancelled_at như cancel_game_v2, không tạo next draft vì series đã terminal; không fake Game/revision/stat |

`set_competition_game_side(p_room_id uuid,p_version bigint,p_command_id uuid,p_blue_side text) → {room_id,version,game_no,blue_side,replayed}` (migration `20261225_30_game_sides.sql`, HUY-114): BTC chọn đội `a` hoặc `b` ở bên xanh (bên chọn tướng trước). Server tự chọn ván: ván đang đấu, nếu không có thì ván kế tiếp; ván đã xong không đổi được. Cùng version check và receipts với `command_competition_room`, tăng `rooms.version`. Chữ `a`/`b` vẫn là hai đội ở mọi nơi khác, nên đổi bên không đụng tỉ số, người thắng hay snapshot. Lưu ở `competition_game_sides` (RLS, không cấp quyền trực tiếp). Kiểm tra bằng `npm run test:game-sides`.

Hero/Lane và Lobby ID giữ RPC hiện hữu `assign_game_v2`, `set_game_lobby_code_v2`, `read_game_lobby_code_v2` và timing/access hiện tại. Private clones `competition_core_start`/`competition_core_confirm` reuse core internals, không có client grants. Generic/legacy room mutations bị guard, kể cả SQL wrappers qua `room_v2_queue_command`; ordinary Custom Room giữ đường đi cũ. Không expose queue/guest/random/rotate/cross-Team swap trong adapter Tournament.

## Read RPCs

| RPC | Response / access |
|---|---|
| read_competition_teams(p_community_id uuid,p_team_id uuid default null) | `{teams:[Team+capacity/can_manage/members],requests:[...]}`; Community member; requests chỉ requester/manager |
| search_competition_members(p_team_id uuid,p_query text) | Max 50 real Community persons + account_id/current_team_id; current Captain |
| read_competition(p_tournament_id uuid default null,p_community_id uuid default null) | List hoặc detail; public published overview/graph, draft chỉ BTC; invite_hash luôn bỏ; roster chỉ BTC hoặc Team Community member |
| read_competition_room(p_room_id uuid) | Room version/phase/can_manage/match/locked; live_roster, preparation, actual_score, official_score, can_read_games, active_game, completed_games, cancelled_games; BTC, live participant hoặc existing Room read authority |
| read_competition_game_sides(p_room_id uuid) | `[{game_no,blue_side}]` theo số ván, chỉ gồm ván BTC đã chọn; ván không có dòng thì giữ bên của ván trước gần nhất, mặc định đội a bên xanh; quyền như read_competition_room |
| read_competition_achievements(p_account_id uuid) | Historical award array, authenticated |
| validate_competition_invitation(p_tournament_id uuid,p_token text) | `{tournament_id,name,confirmation_required:true}`; valid open INVITATION, authenticated |

Persons reuse `community_person`: user_id/display_name/handle/rank/lane. Team roster adds account_id and Captain flag. Existing Game/History RPCs không đổi shape. Room membership snapshot and current Team membership là hai quan hệ khác nhau.

- `live_roster`: thành viên Team đang eligible, không chứa snapshot slot.
- `preparation`: `{editable,players}`; players được lọc lại theo live membership, editable chỉ BTC ngoài IN_GAME và trước finalization.
- `active_game`: existing `read_game_detail_v2`, bao gồm sealed `read_game_roster` snapshot. Kick/rename/membership change không diễn giải lại đội hình đang chơi.
- `completed_games` và `cancelled_games`: hai collections riêng dùng cùng Core detail/snapshot contract. Không coi Game canceled là recorded win.
- `actual_score`: số actual confirmed, noncancelled Game wins. `official_score`: live score trước terminal, official Forfeit score sau terminal, kèm result_type.

Quyền Game reads/lobby vẫn theo Core Room membership/snapshot policy. Eligible reserve chưa có Room membership nhận `can_read_games=false`, active_game=null và history arrays rỗng; live Team membership không tự cấp lobby access. Starter bị kick khỏi Team trong Game vẫn giữ actual snapshot và quyền lobby nếu Room membership còn active. Sau khi Game kết thúc, Core không trả current lobby code. Đây là bảo toàn policy hiện hữu, không bổ sung quyền bằng Team roster.

Immutable result guard cho phép field Match ID đi qua cơ chế `admin_correct_game_match_id` có audit của Core; Core guard vẫn bắt buộc receipt hợp lệ. Winner/result/actual statistics không được sửa.

## Errors và FE handoff

Business errors trong PostgreSQL message (P0001), stale version 40001 khi được chỉ định; constraints cũng có SQLSTATE 23502/23503/23505/23514. Không parse arbitrary error detail làm UI markup.

Codes: INVALID_INPUT, NOT_FOUND, NOT_MEMBER, NOT_CAPTAIN, NOT_BTC, ALREADY_IN_TEAM (detail current Team ID), TEAM_FULL, NOT_TEAM_MEMBER, CAPTAIN_HANDOVER_REQUIRED, REQUEST_FINALIZED, INVALID_DECISION, CONFIRMATION_REQUIRED, COMMAND_MISMATCH, STALE_VERSION, REGISTRATION_CLOSED, REGISTRATION_FINALIZED, TEAM_DISSOLVED, SCOPE_DENIED, INVITATION_REQUIRED, INVALID_INVITATION, INVALID_SCOPE, REGISTRATION_SCOPE_IN_USE, GRAPH_LOCKED, GRAPH_EXISTS, GRAPH_LOCKED_OR_INVALID_STATE, GRAPH_LOCKED_OR_MISSING, INVALID_INITIAL_SLOT, TEAM_NOT_APPROVED, POINTS_REQUIRED, INVALID_BO, MATCH_STARTED_OR_MISSING, TOURNAMENT_ACCOUNT_DUPLICATE, TOURNAMENT_FINALIZED, UNKNOWN_COMMAND, INVALID_GRAPH_INPUT, GRAPH_RESOURCE_LIMIT, NO_UNRESOLVED_TIE, INVALID_TIE_ORDER, TIE_ORDER_OVERRIDES_SCORE, STALE_GRAPH, STALE_MATCHUP, MATCH_NOT_READY, NOT_TOURNAMENT_ROOM, ROOM_CLOSED, SERIES_FINALIZED, GAME_IN_PROGRESS, INVALID_LINEUP, INELIGIBLE_STARTER, ELIGIBLE_5V5_REQUIRED, PLACEMENTS_INCOMPLETE, FORFEIT_CONFIRMATION_REQUIRED, INVALID_LOSER, UNKNOWN_ROOM_COMMAND, TOURNAMENT_OPERATION_REQUIRED, TOURNAMENT_RESULT_IMMUTABLE, HISTORICAL_RECORD_IMMUTABLE. Existing Community/Core errors still possible; preserve original message/error mapping.

Refetch contract: no new table grants/publication. FE polls active roster/Room at bounded interval (proposed 2s), refetches after mutation/focus/reconnect and discards stale responses. Tournament version alone is not a membership ETag: Team mutation can change roster without changing tournament version. Polling interval is implementation default, not measured realtime SLA. Room existing publication can trigger extra refetch. Unsubscribe/stop polling when route unmounts/session changes.

Mock phải mô phỏng cùng transitions, live roster, unique Account per event, snapshot, errors và lock; không dùng frozen members.length(5)/subs.max(2), không authoritative client progression ở Supabase mode. Không bắt đầu HUY-52 đến khi HUY-51 acceptance hoàn tất.

## Finalization evidence — 19/12/2026

User xác nhận Supplementary Acceptance V2 PASS 56 assertions trên Supabase DEV. Source fixture dùng hai Host độc lập: Host C1 duyệt Teams 1–3, Host C2 duyệt Team 4; environment confirmation chỉ được nhập thủ công trong SQL Editor. Kết quả 56/56 là human-provided runtime evidence; Codex chỉ xác minh source và source tests. Concurrency, full RPC authorization/bypass matrix, remaining DE permutations và trace 105 acceptance cases còn mở. Backend contract sẵn sàng để human review cho conditional Frontend handoff; HUY-51 chưa được coi là approved.
