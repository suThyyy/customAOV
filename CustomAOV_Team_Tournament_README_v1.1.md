# CustomAOV — Team & Tournament Big Update

> **Master Product Blueprint / Business Specification — v1.1**
> 18/12/2026 · Business scope approved by PO; BE/FE contract pending repository inspection.
> Supersedes Team README v0.1 and Team & Tournament v1.0 for implementation.
> One Big Update BE, followed by one Big Update FE.

## 0. Reading guide

This document is the single source of truth for the new Team and Tournament modules. The latest PO decisions OD-01–OD-16 override contradictory earlier requirements. Do not implement old Transfer/Swap requests, invite/accept for team members, frozen tournament rosters, configurable Team capacity, manual group-count configuration or Match History API changes.

- **C — Confirmed:** product decisions explicitly approved by PO.
- **I — Implementation detail:** necessary safe implementation or proposed deterministic default; report in BE contract, not an additional feature or claim of explicit PO approval.
- **D — Deferred / excluded:** do not implement in this Big Update.

Logical names and enum values below are semantic, not pre-existing schema/API claims. Inspect the actual repo, reuse its infrastructure and normalize the contract. No production deployment or destructive migration is authorized by this document.

## 1. Vision and scope

CustomAOV supports small and medium community tournaments. Community is the social/organizational unit; Team is the competitive unit; Tournament is an event; Bracket is its operational workspace; Tournament Room runs one series; Game is one actual 5v5 match.

BTC decides how to organize the competition and places registered Teams manually. CustomAOV generates a coherent graph, runs matches using existing Room capabilities, advances results automatically and preserves user achievements. Players should not need to repeatedly visit the website to approve membership or check in for each game.

| Feature | Deliverable |
|---|---|
| TEAM-01 | Teams directory / My Team / Team detail within Community |
| TEAM-02 | Member submits Create Team request; Host approves/rejects |
| TEAM-03 | Team identity and settings; fixed capacity 10 |
| TEAM-04 | Search/select real Community Members; direct Add/Kick |
| TEAM-05 | Captain appointment / ownership handover |
| TEAM-06 | Team dissolution and preserved historical achievements |
| TOUR-01 | Tournament information, publish, registration scope, invitation link |
| TOUR-02 | Captain registers whole Team; BTC reviews; live roster |
| TOUR-03 | Automatic SE, DE or Group Stage + Knockout generator |
| TOUR-04 | Bracket workspace, Team placement, lock, scheduling |
| TOUR-05 | Match detail, create/open independent Tournament Room |
| TOUR-06 | Fixed opposing Team identities, live roster, reserve substitution, BO and existing game operations |
| TOUR-07 | Forfeit, series finalization, standings and automatic progression |
| TOUR-08 | Historical tournament achievements attached to Accounts |

Out of scope: standalone Team, Invite/Accept for Team membership, Member Apply, transfer/swap requests, transfer cooldown/penalty, free-form bracket drawing, automated seeding, Excel/CSV bracket import, Swiss, arbitrary multi-stage formats, grand-final reset, result correction/dispute, mandatory player check-in, professional referee workflows, financial payouts, automated mass forfeits, new notifications, changes to existing Match History API/integration, unrelated Custom Room redesign.

## 2. Domain architecture and invariants

```mermaid
flowchart TD
    C[Community] --> T[Team]
    A[Account] --> CM[Community Membership]
    C --> CM
    CM --> TM[Team Membership]
    T --> TM
    C --> TO[Tournament]
    T --> REG[Team Registration]
    TO --> REG
    TM --> LIVE[Live Tournament Roster]
    REG --> LIVE
    TO --> B[Bracket / Groups]
    B --> M[Bracket Match / Series]
    LIVE --> R[Tournament Room]
    M --> R
    R --> G[Game Lineup Snapshot]
    G --> S[Series Result]
    S --> B
    B --> H[Achievement Snapshot]
    H --> A
```

| Relationship | Rule |
|---|---|
| Account → Community | May join multiple Communities, using existing Account identity |
| Community → Team | One-to-many; each Team belongs to exactly one Community |
| Community/Account → active Team | At most one Team in the same Community; zero allowed |
| Team → Members | 1–10 active members including exactly one Captain; creation starts with Captain only |
| Account → Teams in different Communities | Allowed, subject to distinct tournament eligibility |
| Community → Tournament | Organizer Community context and existing Host authorization |
| Team → Registration | One registration per Team per Tournament |
| Registration → Roster | Current active members of the registered Team, continuously synchronized; not frozen at registration or Bracket lock |
| Tournament/Account → current roster | At most one participating Team in the same Tournament, even across Communities |
| Bracket Match → Tournament Room | Exactly one logical Room per valid cặp đấu; reopen, do not duplicate |
| Room → Game | One-to-many; immutable actual lineup per START |
| Achievement → Account | Historical ownership, independent of current Team membership and Team deletion |

Distinguish four independent things: Team membership (live), registration (participating Team identity), current Game preparation lineup (editable), historical Game lineup/result/achievement snapshots (immutable). Bracket lock protects graph and Team placement, not live members.

## 3. Roles & permissions

| Action | Host/BTC | Captain | Member / Viewer |
|---|---|---|---|
| View Teams | Within authorized Community | Same | Existing access |
| Submit Create Team request | If eligible member | Only if eligible (no Team) | Eligible Community Member |
| Approve/reject Team creation | Host of that Community | No | No |
| Edit Team identity, add/kick regular members | Existing authorized administration where applicable (I) | Own Team | No |
| Appoint new Captain | No new override workflow; existing admin recovery only if present | Own Team, current Captain | No |
| Dissolve Team | Authorized Host where supported (I) | Own Team (I) | No |
| Create/publish/manage Tournament | BTC for that Tournament | Only if also BTC | No |
| Register Team / accept invitation link | Only if also Captain | Own Team | No individual join |
| Approve registration, generate/assign Bracket | BTC | No | No |
| Configure BO/schedule, create Room, substitute, START, results, Forfeit | BTC | No | No |
| Read Bracket / Lobby ID | Existing access policy | Existing access policy | Existing access policy |

Roles must be checked server-side by actual entity relationships; no global Host bypass. Do not extend notification, public access or Lobby ID policy in this update. Invitation scope adds only the new tournament registration eligibility gate.

## 4. Team module

### 4.1. Create Team

1. Eligible Community Member enters Team name/logo and optional existing metadata; no capacity input.
2. Submit Create Team Request; no Team exists until approval.
3. Host reviews and approves/rejects. Revalidate membership, uniqueness and pending request state at approval.
4. On approval, create Team and first membership atomically; requester becomes Captain.
5. Pending requests do not change membership. Reject leaves data unchanged. Retry must not create duplicate Team.

Team can exist with fewer than 5 members; fixed max 10 counts Captain. One pending request per Account/Community and normalized Team-name uniqueness are implementation defaults inherited from v1.0; not separate feature expansions.

### 4.2. Add/Kick and cross-Team movement

- Captain opens Team Detail → Add Member → search by Account/display name in Community Members → select → Add directly.
- No user confirmation, Invite/Accept, Member Apply, movement request or Host approval for adding/kicking.
- Account must belong to Community, not already be in a Team there and fit capacity. A Team elsewhere does not itself prevent Add.
- If an Account already has Team A in that Community, attempting to add to Team B is rejected with current membership information. No automatic move.
- Captain can kick regular member; does not remove Community membership or Account. Cannot kick the Captain as a regular member.
- To move/swap, Captains coordinate outside system, kick from old Team and add to new one. No cooldown, penalty or anti-bypass check. All normal constraints continue to apply, including tournament duplicate Account check.
- Add/Kick immediately affects all live rosters of that Team in non-terminal Tournaments, including approved registrations and locked Brackets. No BTC re-approval solely due to membership change.
- A change that would violate current roster uniqueness in any affected Tournament is rejected atomically with a clear reason. No partial synchronization or silent omission of a member.

### 4.3. Captain handover

Current Captain selects an existing active member of own Team, confirms appointment, and the system changes roles atomically: old Captain becomes Member, selected Member becomes Captain immediately. No nominee acceptance or Host request. Exactly one Captain before and after; a stale/duplicate request cannot create two Captains. Team count unchanged. New Captain receives management and future registration permissions; former Captain loses them.

If Captain wishes to leave Team/Community, appoint a successor first or dissolve Team. Reuse existing Community membership removal flow, preserving invariants; no new complex succession workflow (I).

### 4.4. Dissolution and history

Allow authorized dissolution: Team is removed from active directory, live membership links released, members may join/create another Team. Do not delete Accounts, prior Games, tournament results or already-earned achievements. Implementation may retain a minimal tombstone/snapshot/reference for referential integrity; no visible archive management feature required. User-facing behavior is delete Team.

For an active Tournament, keep registered Team identity and existing Bracket placement/history. If dissolved before finalization, there are no live members left; do not silently replace the Team or regenerate locked Bracket. BTC can process affected matches through Forfeit. This is the minimal consistency interpretation, not an automatic withdrawal engine.

### 4.5. Team business rules

| ID | Rule | Status |
|---|---|---|
| TEAM-BR-01 | Team belongs to exactly one Community | C |
| TEAM-BR-02 | Member must be a real Account and Community Member | C |
| TEAM-BR-03 | Max one active Team per Account per Community | C |
| TEAM-BR-04 | Other Communities' memberships allowed | C |
| TEAM-BR-05 | Member requests Team creation; Host reviews | C |
| TEAM-BR-06 | Requester becomes Captain on successful approval | C |
| TEAM-BR-07 | Fixed max 10 including Captain; not editable | C |
| TEAM-BR-08 | Captain direct Add/Kick; no confirmation by added player | C |
| TEAM-BR-09 | Reject Add when already in another Team within Community; kick/add allowed | C |
| TEAM-BR-10 | No Apply, Transfer/Swap request or anti-bypass restrictions | C |
| TEAM-BR-11 | Revalidate all constraints at mutation time, concurrency-safe | I |
| TEAM-BR-12 | Exactly one Captain; direct atomic appointment | C |
| TEAM-BR-13 | Live tournament rosters update after membership mutation | C |
| TEAM-BR-14 | No duplicate Account in same Tournament's current participant roster | C |
| TEAM-BR-15 | Dissolve Team without removing historical results/Account awards | C |

## 5. Tournament information & registration

### 5.1. Tournament settings

| Field | Meaning |
|---|---|
| Name | Required |
| Banner/logo, description, rules | Existing upload capability and text; BTC defines rules, no rule-parser engine |
| Registration / tournament dates | Optional information; BTC opens/closes registration |
| Scope | INTERNAL, PUBLIC or INVITATION |
| Organizer Community / BTC | Authorized creator/context using current role architecture |
| Type | SE, DE, GROUP_KNOCKOUT, selected before generation |
| Points per win | Only GROUP_KNOCKOUT; BTC enters value before Generate; loss = 0 (I, simplest interpretation of one points field) |

| Scope | Eligibility |
|---|---|
| INTERNAL | Team from organizer Community only |
| PUBLIC | Team from any Community |
| INVITATION | Only via valid tournament invitation link; Captain opens link and confirms participation to join/register Team |

Invitation link is a new tournament entry mechanism, not an individual Team membership invitation. Enforce eligibility on server, do not allow linkless direct registration. Link should be unguessable and scoped to tournament (I). BTC reviews invited Team registration as with other types; no separate application from each player. Do not add a new notification or permission framework.

### 5.2. Registration lifecycle

DRAFT → REGISTRATION_OPEN → REGISTRATION_CLOSED → READY → IN_PROGRESS → COMPLETED (logical states, adapt to repo). BTC controls publishing, registration and review. READY means generated graph and valid placement; creating a Room alone does not lock the graph.

Captain registers **whole Team** under Team identity. All active members, up to 10, are included; no select-only subset, no separate maximum reserves, no player confirmation except Captain confirming invitation entry. BTC reviews/approves or rejects whole Team. Use existing Account references. Registration duplicate Team and overlapping Accounts across approved participants are rejected. Pending roster changes are visible too; revalidate at approval. Minimum 5 is necessary for actual START, not a separate roster cap or reason to delete registration; incomplete Team can be managed via Forfeit.

Captain does not have to register the 5 starting players. BTC selects/prepares the 5 in Tournament Room; remaining live members are reserves. Existing eligible lineup may be retained when opening next Game, with invalid members removed and missing slots shown; no automatic fill from a waiting queue.

### 5.3. Live roster contract

- Roster read model derives from current Team membership, or synchronizes transactionally with equivalent observable behavior. FE updates through existing real-time/refetch mechanisms; refresh must always show latest authoritative state.
- Approved registration remains approved when membership changes. New members become eligible immediately for upcoming Games if unique within Tournament; kicked members stop being eligible. Captain reference follows current role.
- Bracket's Team assignment does not change because members change, including after first START.
- Game currently in progress preserves the exact 5+5 at START, even if membership changes mid-game. No automatic in-game substitution. Next preparation uses updated roster and requires 5 eligible starters per Team before START.
- No historical data rewritten. If a participant leaves Team and joins another later, uniqueness refers to concurrent/current participant membership; prior Game participation remains recorded. This is the interpretation of the latest live-roster/kick-add rules (I), not a new lifetime transfer ban.
- Completed Tournament read views must show historical participation/results/achievements, not reinterpret the outcome using later membership. No live roster mutation retroactively awards a title.

### 5.4. Tournament business rules

| ID | Rule | Status |
|---|---|---|
| TOUR-BR-01 | INTERNAL/PUBLIC/INVITATION scope selected by BTC | C |
| TOUR-BR-02 | INVITATION requires valid link and Captain confirmation | C |
| TOUR-BR-03 | Captain registers Team, not individual users | C |
| TOUR-BR-04 | BTC approves whole Team; up to 10, no extra reserve cap | C |
| TOUR-BR-05 | One Team registration per event; no duplicate concurrent Account roster | C |
| TOUR-BR-06 | Roster remains live before and after Bracket lock | C |
| TOUR-BR-07 | Past Game lineups and Account achievements immutable | C |
| TOUR-BR-08 | Only approved Teams are eligible for placement | I |

## 6. Automatic Bracket Generator

### 6.1. Inputs / outputs

BTC chooses type; X = count of approved Teams selected for the tournament (integer ≥ 2). No manual G/K fields for Group Stage. BTC enters points per win only when type = GROUP_KNOCKOUT, before Generate. Generator chooses group layout, qualifier mapping, rounds, slots, BYEs and edges automatically; it does not assign identities or perform a draw. The graph must be deterministic for identical inputs, connected and reachable, with stable match/slot identifiers for each generated version. Team cards are placed by BTC.

The target is small/medium events; test arbitrary sizes and odd/even numbers through 32. 32 is test coverage, not a product hard cap unless technical limits are separately agreed. Avoid generating unbounded graphs on malformed inputs; report practical limits from tests.

Slot sources: INITIAL (manual), WINNER(match), LOSER(match), GROUP_RANK(group, rank), BYE (true empty), TBD (unresolved, never equivalent to BYE). Downstream slots system-managed. No fake match or phantom loser.

### 6.2. Type 01 — Single Elimination

For X Teams, P = next power of two ≥ X; P−X BYEs distributed across initial matchups with no BYE-vs-BYE first round. BTC assigns X Team cards to non-BYE slots. BYE advances automatically without creating Room, Game or player statistics. Winner goes to next match; loser marked eliminated. Final winner is champion. Number of decided competitive series = X−1 (excluding BYE).

| X | Slots | BYE | Series |
|---:|---:|---:|---:|
| 2 | 2 | 0 | 1 |
| 3 | 4 | 1 | 2 |
| 5 | 8 | 3 | 4 |
| 8 | 8 | 0 | 7 |
| 13 | 16 | 3 | 12 |
| 32 | 32 | 0 | 31 |

### 6.3. Type 02 — Double Elimination with Single Grand Final

WB winner advances WB; WB loser enters LB via a precomputed edge; LB winner advances LB, LB loser eliminated. WB finalist and LB finalist meet in one Grand Final. Winner is champion regardless of which branch they came from; **no reset**. For X=2, one WB match then one GF. For all Teams finishing normal graph, 2X−2 decided series (not counting BYE). For non-power-of-two sizes, propagate absence through loser sources without creating phantom opponents; wait on unresolved sources rather than treating them as BYE. Check no self-match, no duplicated routing, graph acyclic, both finalists reachable. Avoid unnecessary early rematches when feasible; not a hard guarantee.

### 6.4. Type 03 — Group Stage + Knockout (World Cup-style)

Generator automatically chooses balanced groups and qualification layout from X, then generates all single round-robin fixtures, group tables and single-elimination playoff tree in one operation. BTC sees group tables above/below bracket, places Team cards in initial group slots; no group count or top-K input. Group slot label A1 at placement must not be confused with future rank 1 of Group A.

**Implementation default (I; not a claim of an explicitly approved mathematical optimum):** aim for groups of roughly 4, balanced size (difference ≤1, minimum 2), deterministic number of groups and qualifiers; prefer two qualifiers per group and cross-group first playoff pairings. A concrete baseline: choose G = max(1, floor(X/4 + 0.5)), distribute quotient/remainder across G, choose K = min(2, smallest group size), then SE for G×K qualifiers with BYEs if needed. This handles every integer X≥2. At X=2 both qualify from one group, a redundant but valid group stage; at X=3 top two qualify. Agent may improve the policy during BE design without adding BTC config or changing the three types; document deterministic outputs, fairness tradeoffs and tests. Never silently make the user choose G/K.

| X | Example generated groups | Qualifiers | Group series | Playoff series |
|---:|---|---:|---:|---:|
| 2 | 2 | 2 | 1 | 1 |
| 3 | 3 | 2 | 3 | 1 |
| 5 | 5 | 2 | 10 | 1 |
| 8 | 4+4 | 4 | 12 | 3 |
| 13 | 5+4+4 | 6 | 22 | 5 |
| 16 | 4+4+4+4 | 8 | 24 | 7 |
| 32 | 8 groups of 4 | 16 | 48 | 15 |

Each group of m Teams has m(m−1)/2 fixtures; odd group has round rest, not a win/BYE point. Pairing can use circle method; BTC sets schedules independently. Precompute mapping of Group A Rank 1, Group B Rank 2 etc. Prefer cross-group opponent in first playoff round, then stable deterministic mapping and BYEs. Example 4 groups: A1–B2, C1–D2, B1–A2, D1–C2. Resolve qualifying Team IDs automatically from completed standings; do not draw again, drag again or require registration again. Teams not qualifying are eliminated. Playoff winners advance through SE graph.

### 6.5. Ranking (Type 03 group phase only)

BTC configures points per series win before Generate (e.g., 3; default shown in form is an implementation choice). Loss = 0; no draw in odd BO. No points field or points calculation in SE or DE; knockout progression does not use group points.

Order: (1) total points descending, (2) total official series game wins minus game losses descending, (3) direct head-to-head result. For two tied Teams use their direct series. For multiple tied Teams use head-to-head among tied group where it distinguishes them; if still unresolved, display tie and do not arbitrarily promote by name/ID. Minimal fallback from prior blueprint: BTC confirms qualification order when required (I); no sophisticated tie-break engine or additional configurable rule. Lock scoring configuration along with graph.

Example with configured win=3: A scores 2–0, 2–1, 1–2 → 6 points, +2 game difference; B 2–1, 2–1, 0–2 → 6 points, 0 difference. A ranks above B. Forfeit counts by official series score, not fabricated actual Games.

### 6.6. Generator rules

| ID | Rule | Status |
|---|---|---|
| BRK-BR-01 | Three types SE, DE single GF, Group+Knockout | C |
| BRK-BR-02 | Generate from X≥2 and type, no manual G/K | C |
| BRK-BR-03 | BTC assigns initial Team cards; no automatic Team seeding | C |
| BRK-BR-04 | Deterministic valid graph, BYE distinct from TBD, no fake loser/game | I |
| BRK-BR-05 | Group fixture/BXH and playoff graph generated together | C |
| BRK-BR-06 | Points input before gen only for group; ranking points → BO difference → H2H | C |
| BRK-BR-07 | Group qualifiers and all downstream winner/loser slots autofill | C |
| BRK-BR-08 | No Grand Final reset, result correction or free-form drawing | C |

## 7. Bracket workspace & lock

Workspace: Team pool with name/logo/Captain/current roster count and assignment state; render rounds, group fixtures, standings, BYE/TBD, match cards, series scores and eliminated/winner states. Drag/drop Team cards into initial slots only; click/select fallback for keyboard/mobile. Occupied slot move/swap or explicit replacement must remain unique. BTC can choose BO1/3/5/7 per series and set/update schedule; changing BO after series START not allowed. Check existing BO Core support, extend only Tournament-specific format where necessary, no unrelated behavior change.

Before first START: BTC may adjust graph configuration/initial placements and regenerate. If an unstarted Room becomes stale after placement change, invalidate/reconcile safely before allowing START. Require all initial slots valid/assigned and selected graph coherent. A Team short of 5 may still be handled administratively; START of actual Game checks 5 eligible players on both sides.

**Lock trigger (C): first successful Game START in Tournament.** If first official action is Forfeit without a Game, also lock at finalization (I necessary to preserve already propagated outcome). Room creation alone does not lock. Server-authoritative persisted lock prevents type, graph, points and initial placement edits; does **not** freeze current Team membership, block reserve substitution, or prevent system autofill. BTC can configure BO of unstarted series and schedule. On result, mark loser eliminated only if format says so (WB loser routes to LB; group loss does not eliminate immediately). No manual downstream replacement. Confirmed result immutable; no correction flow.

Match states (logical): TBD → READY → ROOM_CREATED → IN_PROGRESS → COMPLETED. BYE is system-resolved without Room. A confirmed Forfeit can complete a created Room without START. Bracket advances only after full series finalization, never after a single Game win unless that wins the series.

## 8. Tournament Room

### 8.1. Boundary and feature matrix

Separate Room type/entry route/operation policy. Reuse existing Room Core/Series/Game, presentation primitives, current ID handling and win/lose declaration. Do not copy whole engine or change ordinary Custom Room behavior. Only BTC opening a valid Bracket Match can create Tournament Room. Ordinary Create Room must not offer or permit Tournament Room creation. Reopen same logical Room from card; direct route still checks existing authorization.

| Feature | Custom Room | Tournament Room |
|---|:---:|:---:|
| Ordinary Create Room | ✓ | – |
| Create/open from Bracket | – | ✓ |
| Gathering, Quick Add guest, Random/Tier/Rank/Mâm, balancing | ✓ | – |
| Cross-team swap, Keep/Rotate | ✓ | – |
| Waiting Queue, Kick/Requeue/auto-fill | ✓ | – |
| Fixed opposing Team identities | – | ✓ |
| Live Team roster, 5 starters + reserves per Team | – | ✓ |
| Same-Team substitution | – | ✓ |
| Forfeit with reason | – | ✓ |
| BO, Lobby ID, Lane/Hero, Win/Lose, existing History | Existing | Reuse |
| Automatic bracket/standing propagation | – | ✓ |

### 8.2. Flow and roster

```mermaid
flowchart TD
    B[Bracket Match READY] --> R[Create or open Room]
    R --> P[Prepare 5 starters per Team from live roster]
    P --> S[START and snapshot lineup]
    S --> G[Game in progress]
    G --> W[Declare Win/Lose using existing flow]
    W --> Q{Series finished?}
    Q -->|No| P
    Q -->|Yes| F[Finalize Series]
    P -->|Forfeit| V[Confirm Forfeit and reason]
    G -->|Forfeit| V
    F --> U[Update Bracket / BXH]
    V --> U
```

BTC sees two fixed registered Teams and live member list. Pick 5 eligible starters each, others reserve (max 5 reserves with Team size 10). Before START and after previous Win/Lose is successfully recorded, freely substitute within current Team, unlimited changes; outgoing starter becomes reserve if still member. New members eligible, removed members excluded for next Game. No guests, inter-Team swap or Room-side Add/Kick membership. If fewer than 5 available, actual START disabled with reason; BTC may Forfeit. During Game, snapshot frozen. Revalidate lineup membership at START in same consistency boundary; a concurrent kick cannot create an invalid new snapshot. Existing Game/Lane/Hero timing preserved. Terminal series no further Game or substitutions.

### 8.3. BO and Forfeit

BO1/3/5/7 thresholds = 1/2/3/4 wins respectively. Official normal series score from actual Games. Existing manual Win/Lose path remains as-is; no work on automated Match History or new verification adapter.

BTC creates Room even if Team absent/withdrawn. Select losing Team, mandatory nonblank reason, preview official score, confirm. Finalize entire series, not one Game. Winner's official score becomes threshold; loser's score remains its actually recorded wins. Preserve all actual Games and stats. No fabricated Games, match IDs, KDA or history for administrative wins. Forfeit can be made before first Game or between Games; if Game in progress terminate according to existing Room semantics without inventing a completed result. One confirmed outcome only, retry idempotent.

| BO | Before play, loser–winner | Example after real Games |
|---|---|---|
| BO1 | 0–1 | No partial completed Game before series ends |
| BO3 | 0–2 | A 1–0 B, A forfeits → A 1–2 B |
| BO5 | 0–3 | A 1–0 B, A forfeits → A 1–3 B |
| BO7 | 0–4 | A 2–1 B, A forfeits → A 2–4 B |

SE: winner advances, loser eliminated. DE: route winner/loser per graph. Group: update points and official game difference. Final: champion. If a whole Team withdraws, BTC handles each affected match through Room/Forfeit; do not add mass forfeiture. Both Teams absent without designated winner: no arbitrary choice; BTC follows external rules and decides a valid winner before confirm.

### 8.4. Tournament Room rules

| ID | Rule | Status |
|---|---|---|
| TRM-BR-01 | Only create from valid Bracket Match; separate from ordinary flow | C |
| TRM-BR-02 | One logical Room per match, reopen same | C |
| TRM-BR-03 | No queue, guest add, balance, random, rank, mâm, rotate or cross-Team swap | C |
| TRM-BR-04 | Fixed Team identities, live eligible roster and same-Team reserves | C |
| TRM-BR-05 | Unlimited substitutions before START / after declared result while series open | C |
| TRM-BR-06 | Immutable lineup per START; no substitution mid-Game | C |
| TRM-BR-07 | BO1/3/5/7, thresholds 1/2/3/4 | C |
| TRM-BR-08 | Forfeit whole series by BTC, reason mandatory, keep loser actual score | C |
| TRM-BR-09 | No fake Games/statistics; full series only propagates | C |
| TRM-BR-10 | Preserve existing Match History, Lobby ID and notification behavior | C |
| TRM-BR-11 | Server checks type, phase, eligibility and authorization | I |

## 9. Results, history and Account achievements

| Result type | Meaning | Player stats |
|---|---|---|
| PLAYED | Full series decided by actual recorded Games | Existing actual Game data |
| FORFEIT | Administrative series decision; official score as above | Only actual Games already played |
| BYE | Structural automatic advancement | None |

Use existing Game result workflow and provenance unchanged. Finalize series + winner/loser routing + standing update exactly once logically, even if retry/reload. Recompute standings from official results or maintain consistent idempotent projection. Set Tournament COMPLETED when champion determined and required graph results resolved. Preserve match/result history when Team membership, Captain, name or Team existence changes.

**User achievement is historical, not a property inherited from current Team.** At the time an achievement is earned (champion on finalization), capture active members of winning Team and award immutable Account-linked record per eligible member, including tournament ID/name, Team ID/name snapshot, achievement title and date. Example: “Vô địch giải ABC cùng Team Temple A — 18/12/2026”. New member added afterward does not receive old achievement; member leaving afterward retains it. User awards remain readable after Team deletion/rename. No payout, wallet, asset transfer or prize calculation. Champion achievement is the core use case; do not invent runner-up/MVP award schemes. Capture members at award finalization as the simplest interpretation of “tại thời điểm đó” (I). Existing game performance stats follow actual per-Game snapshot, independently of award recipients. If a Team was dissolved, do not award to unrelated new members or recreate historical recipients arbitrarily. Account-award insert must be idempotent per tournament, achievement type and Account.

## 10. FE / UX screens

Reuse CustomAOV design language, current Mock architecture and responsive primitives. Do not constrain visual design beyond functional needs. No static mock pretending to persist changes.

| Screen | Required content/actions |
|---|---|
| TEAM-UI-01 Community Teams | Directory, My Team, search, count /10, logo, Captain |
| TEAM-UI-02 Create Team | Request form and status; Host inbox approve/reject |
| TEAM-UI-03 Team Detail | Member list, roles, capacity, direct search/select Add, Kick |
| TEAM-UI-04 Settings | Edit identity, appoint Captain (confirm), dissolve Team (confirm) |
| TOUR-UI-01 Directory/Overview | Tournament info, dates/rules/status/scope |
| TOUR-UI-02 Create/Edit | Publish, scope, invite link action if applicable, registration controls |
| TOUR-UI-03 Registration | Current Captain's whole Team, live member list, confirm participation via link if invitation, status |
| TOUR-UI-04 BTC Registration | Team cards, live counts and rosters, approve/reject, duplicates/error states |
| TOUR-UI-05 Generate | Type, X from approved pool, points field only for Group, preview generated groups/qualifiers/BYEs; no G/K inputs |
| TOUR-UI-06 Bracket workspace | Drag/drop or click-select, initial slots and downstream sources, standings, match status and lock |
| TOUR-UI-07 Match Detail | Resolved Teams, BO1/3/5/7, schedule, create/open Room, series score |
| TOUR-UI-08 Tournament Room | Fixed opposing Team identity, current starters/reserves, START and existing Game ID/Lane/Hero/Win-Lose, Forfeit, back to Bracket |
| TOUR-UI-09 Forfeit | Select loser, reason, official score preview, confirm |
| TOUR-UI-10 Tournament read view | Bracket/BXH/fixtures/results according to current access policy |
| TOUR-UI-11 User achievements / history | Historical title, tournament, Team snapshot, date, existing history |

Show loading/error/empty/unauthorized, full Team, duplicate membership, stale roster/Room, pending requests, locked graph and eliminated Team states. Real-time roster updates using existing mechanism. Desktop bracket can pan/scroll in container; mobile click-select alternative. Server mutation rejection rolls back optimistic changes. Do not show success before authoritative confirmation. Keep current notification/access/Lobby ID behavior; no new push, dispatch or access redesign.

## 11. Logical data model & BE contracts

The following is a logical inventory, not SQL or mandatory table names. Inspect Account, Community, existing Room/Match/Game, Mock, Supabase/RLS/RPC and current access rules before implementation.

| Entity | Minimum information |
|---|---|
| Team | id, communityId, name, logo, optional metadata, active/deleted status, single Captain source; fixed capacity 10 |
| TeamMember | teamId, accountId, communityId or derivation, role, active status/timestamps |
| TeamCreationRequest | requester, community, requested info, state, reviewer/time/reason |
| Tournament | id, organizerCommunity, name/banner/rules, scope, registration/lifecycle, invite token reference where needed |
| Registration | tournamentId, Team identity reference, review status, timestamps, identity snapshot for history; live roster derived or synchronized |
| TournamentStructure | tournamentId, type, X, generated G/K, graph version, scoring config where applicable, lock |
| Group/Round/Match | stable ids, group/round, slot sources, resolved Team/registration references, BO, schedule, Room reference, result/state |
| Slot/Edge | initial manual / winner / loser / group-rank / BYE; target side; version |
| GroupStanding | derived or materialized from official series results |
| Room extension | Tournament type, bracketMatchId, tournamentId, fixed registration references, current preparation lineup; reuse Core |
| Game | existing entity, immutable actual lineup snapshot and existing result/history linkage |
| SeriesResult | matchId, winner/loser, official score, result type, reason, actor/time, idempotency |
| AccountAchievement | accountId, tournamentId/title snapshot, Team identity/name snapshot, achievement type/title, earnedAt, uniqueness key |

No TeamMembershipRequest, TeamMovementRequest, rosterLockedAt or dedicated Match History adapter needed. A logical live roster projection is not an independent frozen copy. Retain historical identity references or snapshots before removing active Team. Do not depend on a deleted Team row to display an achievement.

| Domain | Required operations (semantic) |
|---|---|
| Team | list/detail, request creation/review, edit identity, direct add/kick, appoint Captain, dissolve |
| Tournament | create/edit/publish, open/close registration, invitation link issue/validate, submit/review whole Team, list live rosters |
| Bracket | generate/preview type+X, assign/unassign/move initial slot, read graph and standings, validate/lock |
| Match/Room | configure BO/schedule, create-or-get from match, read current roster, substitute, START, existing game operations, Forfeit |
| Result | finalize series, propagate winner/loser/qualifier, standing update, complete tournament, award snapshot |
| Account | read achievements and existing Game history |

### 11.1. Integrity requirements

1. Enforce unique active Community/Account Team membership, max 10, exactly one Captain; concurrency-safe Add/approval/appointment.
2. Enforce current Tournament/Account uniqueness across registered approved Teams even if different Communities; serialize/validate mutations impacting multiple live rosters and approval. Prevent partial update.
3. No independent roster freeze. Keep live membership separate from immutable Game and achievement snapshots.
4. Bracket lock, START snapshot and first official result consistent under concurrent operations. Room create-or-get idempotent; stale unstarted Room cannot start with wrong matchup.
5. Server validates room type/action/phase and eligible starters. Do not rely on hidden buttons.
6. Series/Forfeit results have exactly-once logical effects and immutable terminal state. No client-side authoritative propagation or point calculation.
7. Preserve result/history and Account awards on Team dissolution, rename, Kick or Captain handover. Referential integrity and audit of key mutations, no destructive historical cascade.
8. Reuse existing security policies and data access; new invitation authorization only. Existing Lobby ID, Match History API and notifications remain unchanged; do not expose secrets.
9. Keep Mock and non-production tests isolated; no production mutations, commits, pushes, merges or deployment without explicit authorization.

## 12. Decision register — OD-01 to OD-16 (closed)

| ID | Approved decision |
|---|---|
| OD-01 | Team max 10 including Captain |
| OD-02 | Direct Add, no confirmation by added user |
| OD-03 | No Member Apply |
| OD-04 | No Transfer/Swap requests; reject duplicate membership, Captains coordinate Kick+Add; Tournament rosters realtime |
| OD-05 | Delete Team, preserve Account achievements earned at time; direct Captain appointment, exactly one Captain |
| OD-06 | No cooldown / block on Kick+Add movement beyond normal rules |
| OD-07 | INTERNAL, PUBLIC, INVITATION only by link + confirmation |
| OD-08 | Whole Team registration up to 10, no extra roster limits, no duplicate Account in same Tournament |
| OD-09 | Auto generate from X and type; no BTC group-count/top-K fields |
| OD-10 | Auto generate group qualifier/knockout graph and progress from Room outcome |
| OD-11 | BTC configures points before generation only for group type; points → BO difference → H2H |
| OD-12 | BO1/3/5/7 Forfeit thresholds 1/2/3/4; preserve losing Team actual wins |
| OD-13 | BTC sets BO/schedule; lock Bracket on first START |
| OD-14 | Match History API/integration unchanged, excluded |
| OD-15 | Notification/public access/Lobby ID unchanged, excluded |
| OD-16 | Small/medium tournaments; test odd/even sizes and common sizes through 32 |

No additional business workshop is required for these 16 items. Implementation defaults explicitly labeled I (e.g., group sizing heuristic, tie fallback, first Forfeit lock, champion award snapshot timing, live duplicate check semantics and loss=0) should be normalized and documented in the BE handoff. They are not separate features or proof of PO approval. Report material contradictions or technical blockers, not cosmetic design choices.

## 13. Acceptance tests

Use real Account/Community identities in fixtures; include Host, Captain, ordinary Member, two Communities, full Team, small Team, cross-Community overlapping Account, active and completed Tournament. Test against actual BE contract in non-production, plus interactive Mock and browser checks. A Mock pass is not evidence of DB enforcement.

### 13.1. Team

| TC | Scenario | Expected |
|---|---|---|
| T01 | Eligible Member submits creation request | Pending, no Team yet |
| T02 | Host approves valid request | Team and Captain created atomically; count 1/10 |
| T03 | Reject request | No Team or membership created |
| T04 | Requester already in another Team when approving | Reject without partial mutation |
| T05 | Duplicate approve/retry | No duplicated Team or membership |
| T06 | Captain searches eligible Community Member | Real Account appears, direct Add succeeds without recipient confirmation |
| T07 | Add same Account again | Rejected; no duplicate count |
| T08 | Add Account in another Team in same Community | Rejected; display existing Team |
| T09 | Add Account in another Community's Team | Allowed unless Tournament overlap violates rule |
| T10 | Add tenth member | Succeeds, count 10/10 |
| T11 | Add eleventh or concurrent final-slot adds | Only allowed capacity persists |
| T12 | Add non-Community Account | Rejected |
| T13 | Kick regular member | Leaves Team only, history unchanged |
| T14 | Kick then add to different Team | Allowed immediately, no movement request/cooldown |
| T15 | Swap manually by both Captains kicking then adding | Allowed subject to capacity/uniqueness |
| T16 | Member attempts unauthorized Add/Kick | Rejected on server |
| T17 | Captain appoints current regular member | Immediately exactly one Captain, old Captain Member, same count |
| T18 | Appoint outsider / stale Captain request | Rejected, current Captain unchanged |
| T19 | Kick current Captain directly | Rejected; use appointment/dissolve |
| T20 | Dissolve Team | Removed from active directory, members released, past results/awards retained |
| T21 | Member Apply or Transfer/Swap request entry | No such feature or endpoint introduced |
| T22 | Team with 1–4 members | Allowed to exist |

### 13.2. Tournament registration and live roster

| TC | Scenario | Expected |
|---|---|---|
| R01 | Internal, Team in organizer Community | Eligible to register |
| R02 | Internal, Team in other Community | Rejected |
| R03 | Public, Team in other Community | Eligible |
| R04 | Invitation without valid link | Cannot register |
| R05 | Invitation link opened by valid Captain, confirms | Whole Team registration submitted |
| R06 | Invalid/other tournament link | Rejected |
| R07 | Register Team with 10 members | All 10 included, no reserve cap or individual confirmation |
| R08 | Ordinary Member submits registration instead of Captain | Rejected |
| R09 | BTC approves valid Team | Appears in approved Team pool |
| R10 | Duplicate Team registration | Rejected, one record |
| R11 | Same Account in two cross-Community Teams in same approved Tournament | Second approval rejected until duplicate resolved |
| R12 | Approved Team adds eligible new member before lock | Live roster updates immediately, no reapproval |
| R13 | Approved Team kicks member after lock | Live roster updates, bracket placement unchanged |
| R14 | Add would duplicate Account in affected Tournament | Rejected atomically, no partial roster changes |
| R15 | Kick old Team then add to other registered Team | Current roster unique, prior Game history preserved |
| R16 | Change Captain after registration | Registration remains, current Captain authority updates |
| R17 | Roster changes while Game in progress | Current membership updates, START snapshot unchanged |
| R18 | Roster drops below 5 | Upcoming Game START blocked; Forfeit available |
| R19 | Team dissolved during event | Keep bracket identity/history, no eligible roster, BTC can Forfeit |
| R20 | Completed Tournament, new member joins Team | Historical award and results unchanged |

### 13.3. Bracket generation and workspace

| TC | Scenario | Expected |
|---|---|---|
| B01 | X=0/1/noninteger or invalid type | Reject invalid config |
| B02 | Generate SE X=2/3/5/8/13/32 | Correct slots, X−1 decided series, BYEs no fake Games |
| B03 | Generate DE X=2/3/5/8/13/32 | Valid WB/LB edges, 2X−2 decisions, single GF |
| B04 | DE odd size with missing loser source | No phantom loser; BYE vs TBD handled correctly |
| B05 | DE WB loser | Routes LB, not eliminated prematurely |
| B06 | DE LB loser | Eliminated |
| B07 | DE LB finalist wins GF | Champion immediately, no reset |
| B08 | Generate Group X=2/3/5/8/13/16/32 | Auto group sizing, qualifier mapping, complete graph; no G/K user inputs |
| B09 | Odd-sized group | Pair every Team once, rest not awarded points |
| B10 | Group generation with configured points | Field only visible/used for group; scoring persisted before gen |
| B11 | Generate same config again | Deterministic structure; no unintended Team auto assignment |
| B12 | Drag valid approved Team into initial slot | Correct placement, no duplicate |
| B13 | Drop onto BYE / downstream slot / duplicate | Invalid mutation rejected |
| B14 | Move/swap before lock | Consistent single placement per Team |
| B15 | Create Room then change pre-lock placement | Stale unstarted Room cannot start wrong matchup |
| B16 | First valid Game START | Bracket locked, lineup snapshot captured |
| B17 | Invalid/failed START | No new lock/Game from failed transaction |
| B18 | First action Forfeit before actual Game | Lock on confirmed result, propagate once |
| B19 | Post-lock change type, points, graph or initial placement | Rejected server-side |
| B20 | Post-lock edit schedule / BO of unstarted match | Allowed as specified |
| B21 | Game 1 win in BO3 | No bracket progression yet |
| B22 | SE series complete | Winner autofills, loser eliminated |
| B23 | Group series loss | BXH updates; no premature elimination |
| B24 | Equal points; different BO difference | Higher difference ranked first |
| B25 | Equal points/difference; H2H | Direct winner ranked first |
| B26 | Unresolved multi-Team tie | Do not silently select qualifier; expose minimal BTC fallback |
| B27 | Group phase completed | Qualifiers autofill playoff slots, nonqualifiers eliminated |
| B28 | Playoff BYE / TBD | BYE advances only when true empty; TBD waits |
| B29 | Final completes | Champion and Tournament terminal status set once |
| B30 | Sweep X=2…32 for each format | Valid graph, all participants reachable, no self-match, deadlock or duplicate progression; record performance |

### 13.4. Tournament Room & Forfeit

| TC | Scenario | Expected |
|---|---|---|
| M01 | Ordinary Create Room requests tournament type | Rejected / no UI entry |
| M02 | BTC opens valid resolved Bracket Match | Room has fixed correct opposing Teams |
| M03 | Refresh / reopen / concurrent create | Same logical Room, no duplicates |
| M04 | Unauthorized Room operation | Server rejects |
| M05 | Quick Add/Queue/Random/Rank/Keep/Rotate/Swap cross Team | Absent UI; generic endpoint cannot perform prohibited mutation |
| M06 | Team of 10 | 5 starters + 5 reserves when full lineup selected |
| M07 | Substitute same-Team reserve before START | Unlimited valid replacements |
| M08 | Substitute opposing/guest/removed Account | Rejected |
| M09 | START with invalid or incomplete lineup | Rejected with reason |
| M10 | START valid 5v5 | Snapshot exact 10 Accounts and lock substitutions |
| M11 | Substitute during Game | Rejected |
| M12 | Declare Win/Lose successfully, series ongoing | Next preparation allows substitution |
| M13 | Declare failure / duplicate retry | No premature substitution or extra game/score |
| M14 | Kick starter during Game | Historical snapshot preserved; next lineup removes them |
| M15 | Add member during series | Eligible for upcoming Game, not mid-Game |
| M16 | Series finished | Terminal Room; no new Game/substitution |
| M17 | Forfeit blank reason | Rejected |
| M18 | BO1/3/5/7 no played Games, Forfeit | Official 0–1/2/3/4, no fake game history |
| M19 | BO5 A leads 1–0 then A forfeits | A 1–3 B, one actual Game retained |
| M20 | Group Forfeit | Points and official game difference correct |
| M21 | DE WB Forfeit | Loser route correct; not dropped from graph automatically |
| M22 | Retry confirmed Forfeit | No duplicate result, points or advancement |
| M23 | No-show / withdrawal | Create Room and Forfeit, no graph editing |
| M24 | Try modify confirmed result | No result-correction operation |
| M25 | Existing Custom Room regression | Original create, grouping, waiting queue and Game flows unchanged |
| M26 | Match History and notifications regression | Existing behavior unchanged; no new integration or notification requirement |

### 13.5. Achievements & integration

| TC | Scenario | Expected |
|---|---|---|
| A01 | Champion finalized with current Team members | Immutable Account achievements for members at award time |
| A02 | New member joins champion Team after completion | No past achievement assigned to new member |
| A03 | Award recipient later kicked/transfers | Achievement remains on Account |
| A04 | Champion Team renamed/dissolved | User record still shows tournament, historical Team name, date |
| A05 | Finalization retry | No duplicate Account achievements |
| A06 | Forfeit with no actual Games | No fabricated individual performance data |
| A07 | Mock and non-production BE test | Equivalent semantics; no claims about PROD data |

## 14. Implementation strategy & handoff

### 14.1. Big Update BE

Read this document in full, inspect AGENTS.md, repo structure, git status/branch and current Account, Community, permissions, Mock, Supabase, Room/Series/Game contracts and test conventions. Protect unrelated changes. Do not assume names or features based on this logical blueprint. Implement in dependency order within one BE update:

| Workstream | Deliverable |
|---|---|
| BE-A | Team creation/approval, membership constraints, direct Add/Kick, Captain handover, dissolution/history preservation |
| BE-B | Tournament metadata/scopes/invite link, whole-Team approval, live roster uniqueness/synchronization |
| BE-C | Three deterministic bracket generators, automatic group sizing/qualifier mapping, placement/locking and standings |
| BE-D | Independent Tournament Room type, create-or-get, fixed Team identity, live eligibility, per-Game snapshots, BO support |
| BE-E | Series finalization, Forfeit, bracket propagation, qualification and tournament completion |
| BE-F | Account achievement snapshots and historical read model |
| BE-G | Schema/migrations/contracts/permissions, non-production tests and FE handoff; no changes to Match History/notification contracts |

BE handoff must list actual changed files; schema/migration and rollback strategy; exact API/RPC requests/responses/errors, permissions and state transitions; graph slot/edge shape; live roster and snapshot semantics; scoring/automatic group policy used; one-room invariant; idempotency; test evidence for all formats and sizes 2–32; Mock adapter requirements; unresolved technical limitations. Do not call defaults approved if not explicitly confirmed. Report actual blockers; do not create scope for deferred features. Do not execute destructive production migrations or deploy.

### 14.2. Big Update FE

Read this blueprint and the actual BE handoff; do not invent endpoints/enums. Build full interactive Community Teams, Tournament registration/scope, bracket generation/placement, match operations, Tournament Room and Account achievements. Keep ordinary Create Room unaffected. Reuse existing UI stack and design system. Match Mock state and BE semantics, including live roster updates, duplicate errors, lock and Forfeit. Verify BTC/Captain/Member personas and responsive screens using Chrome DevTools MCP if available; report screenshots/actual test results, contract gaps and limitations. No API/RLS/database changes as workaround; report gap to BE. Do not commit/push/deploy without explicit authorization.

### 14.3. End-to-end completion gate

Demonstrate: Member requests Team → Host approves → Captain adds real Members directly → appoints Captain → BTC creates Tournament → Captain registers entire Team (invitation link where applicable) → BTC approves → generate each format → manually assign Team cards → create Room → START locks Bracket → win/lose and reserve substitution → live Add/Kick during event → Forfeit example → automatic advancement/BXH → champion → Account achievements → dissolve/rename Team with historical results intact. Show no changes to ordinary Room or existing Match History/notification flow.

**Two Master Prompts are implementation handoffs, not independent sources of business rules.** Use this v1.1 document as the authoritative input for both. BE establishes contracts first; FE consumes them. No further business workshop for the 16 closed decisions unless a real contradiction blocks implementation.
