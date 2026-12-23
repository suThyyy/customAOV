# Broadcast v2

Migration `20261224_27_broadcast_v2.sql` adds separate channels, drafts, command receipts, and output presence beside v1. A Room Series trigger transfers a pre-series draft to its stable series game reference in the same transaction.

Room channel access requires the approved organizer role and current room host. Tournament channel access requires the current BTC account. Locks follow role, tournament, match, room, channel, then draft. `HIDE` takes only the channel lock after authorization. A command receipt is checked only after the channel lock, and a retry returns current state.

Errors use the contract's exception message, including `FORBIDDEN`, `REVISION_CONFLICT`, `CONTEXT_CHANGED`, `SOURCE_CHANGED`, `ROSTER_CHANGED`, `INCOMPLETE_LINEUP`, `NOTHING_TO_REPLAY`, `COMMAND_REUSED`, and `RATE_LIMITED`. The revision conflict detail carries the current revision. `HIDE` ignores expected revision and rate limits. Output ACKs are scoped to the current link and lock the channel before recording presence.

For rollback, first stop v2 frontend publication and revoke active v2 grants. Then drop the six v2 RPCs, four internal helpers, the Room Series draft trigger, and the four `broadcast_v2_*` tables in dependency order. Do not alter v1 tables or RPCs.
