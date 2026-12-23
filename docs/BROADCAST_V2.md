# Broadcast v2

Migration `20261224_27_broadcast_v2.sql` adds separate channels, drafts, command receipts, and output presence beside v1.

Room channel access requires the approved organizer role and current room host. Tournament channel access requires the current BTC account. Locks follow role, room or tournament, channel, then draft. A command receipt is checked only after the channel lock.

Errors use the contract's exception message, including `FORBIDDEN`, `REVISION_CONFLICT`, `CONTEXT_CHANGED`, `SOURCE_CHANGED`, `INCOMPLETE_LINEUP`, `NOTHING_TO_REPLAY`, and `COMMAND_REUSED`. The revision conflict detail carries the current revision. `HIDE` ignores expected revision.

For rollback, first stop v2 frontend publication and revoke active v2 grants. Then drop the six v2 RPCs, three internal helpers, and the four `broadcast_v2_*` tables in dependency order. Do not alter v1 tables or RPCs.
