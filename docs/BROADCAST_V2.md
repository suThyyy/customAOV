# Broadcast v2

Migration `20261224_27_broadcast_v2.sql` adds separate channels, drafts, command receipts, and output presence beside v1. A Room Series trigger transfers a pre-series draft to its stable series game reference in the same transaction.

Room channel access requires the approved organizer role and current room host. Tournament channel access requires the current BTC account. Locks follow role, tournament, match, room, channel, then draft. `HIDE` takes only the channel lock after authorization. A command receipt is checked only after the channel lock, and a retry returns current state.

Errors use the contract's exception message, including `FORBIDDEN`, `REVISION_CONFLICT`, `CONTEXT_CHANGED`, `SOURCE_CHANGED`, `ROSTER_CHANGED`, `INCOMPLETE_LINEUP`, `NOTHING_TO_REPLAY`, `COMMAND_REUSED`, and `RATE_LIMITED`. The revision conflict detail carries the current revision. `HIDE` ignores expected revision and rate limits. Output ACKs are scoped to the current link and lock the channel before recording presence.

`published.stale` is null while hidden or after a LINEUP expires. A live RESULT_FRAME compares the result of its published game reference, then every live scene compares team names, score and BO. A new game reference counts as `SCORE`, except the pre-series reference becoming the same first game at START. WAITING and LINEUP also compare their published roster; neutral WAITING includes the waiting list. Priority is RESULT, SCORE, ROSTER.

`cutout-16x9` is a DRAFT_FRAME layout; RESULT_FRAME rejects it, while WAITING, LINEUP and IN_GAME ignore the layout choice. IN_GAME carries only the shared team, score and game fields and never expires.

Migration `20261224_28_broadcast_v2_feature.sql` ties v2 to the `obs` platform switch. Switching it off hides every active channel and moves the revision of those on air; `PUBLISH` then fails with `FEATURE_OFF`, while `HIDE`, `REVOKE_LINK` and `END` still work. Switching it on does not restore old scenes. Drop its two triggers and functions first when rolling back.

For rollback, first stop v2 frontend publication and revoke active v2 grants. Then drop the six v2 RPCs, four internal helpers, the Room Series draft trigger, and the four `broadcast_v2_*` tables in dependency order. Do not alter v1 tables or RPCs.
