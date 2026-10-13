# Plan: proximity ownership ("nearest player is truth")

Branch `netcode-redo`, off e70f18c (v0.4.43). Replaces the 2026-10-13 phased idea: one full cut-over, no phase
where some entities are host-truth and some aren't. Nothing tested until the code is down (Tim, 2026-10-13).

## The line

Two kinds of authority, and nothing in between:

| Authority | Who | Covers |
|---|---|---|
| **Session** | host | roster/handshake, join snapshot, level load/finish/reset, saves, cutscene start/skip/pacing, loadout menus, dialogue choices, host rules (FF, lives setting), zombie wave spawns, **ownership arbitration** |
| **Simulation** | the entity's **owner** | everything that moves, thinks or takes damage in the world |

The host stays the hub (star topology, it relays) and the referee for *who* owns what, but its world is just
another copy: entities owned by a joiner are puppets on the host exactly like host-owned ones are on joiners.

## Owners

- **Players** own themselves, always: movement (already), health, down/death, bleed-out, lives left.
- **Goons/NPCs, doors, security cameras, breaker boxes, corpses**: owned by the nearest eligible player
  (alive, loaded in). Host computes, with hysteresis.
- Lamps, glass/walls, disruptor, interactions (`int`/`dact`), weapon drops: already symmetric event relays, not
  host-truth. Kept as they are.

### Scoring (host, 5 Hz)

Attention point A = where a player's crosshair ray meets the first wall (own machine, raycast on WALL fixtures
only; doors/NPCs/props don't stop it), sent in `ps` as `ax`/`ay`. Body B = `ps` x/y.
- `score = distance(A, entity)`; no A yet: distance(B, entity).
- Doors/cameras/boxes: B within `REACH` (46 units) -> score 0.
- Goons: B within `GOON_NEAR` (61) -> score * `GOON_BODY_FACTOR` (0.75).
- Challenger takes over when `score < owner_score * SWITCH_MARGIN (0.7)` for `HOLD` (0.3 s doors, 1.5 s goons),
  or immediately if the owner is gone/dead/loading/silent > 1 s. Best score past `MAX_RANGE` (25 m): no switch.
- No reassignment while a hand-off window is open. All knobs in the `own` table (`coop/net/own.lua`).
- ponytail: intact glass blocks the ray (every WALL fixture does). Let window wall types through if that's wrong.

### Claims (player-initiated, any entity kind)

Touching a door, a door action, picking up/carrying a body: the local machine sends `claim {id}` and treats the
entity as its own *right away* (ignores incoming states for it) until the host's `own` answer arrives or 0.5 s
passes. The host grants unless the current owner is itself within `REACH`. This replaces `cdoors` + seq/ack +
`pending`/`known`/`coopLocalMove`.

## Wire protocol (new module `coop/net/own.lua`)

- `own {l = {{id, owner, gen}, ...}}` reliable, host -> all. Full table on join/load + every 5 s; changes at once.
- Every entity state entry carries `g` (gen). A receiver applies a state only if `msg.n == owner(id)` and
  `g == gen(id)`. Stale and wrong-sender packets are dropped. One rule for every kind.
- Hand-off is **make-before-break** (Tim, 2026-10-13): two owners during the window, never zero.
  1. Host sends `own {id, new, gen+1}`.
  2. Old owner sends `hand {id, g, to, d}` (goons: the game's own `goon:save()`, decomp goon.lua:6747) and
     **keeps simulating and streaming under its old gen**.
  3. New owner applies `d` (AI state only; keeps the puppet's current position, which is fresher), starts
     simulating, sends `took {id, g}`. No hand within 1 s: starts from its own copy.
  4. On `took` (or the new owner's first state) the old owner stops and viewers switch streams. Old owner
     stops anyway after 2 s.
  - Viewers follow exactly one streamer at a time (`own.accept`); terminal events (death, removal) are taken
    from either owner of an open window (`own.acceptTerminal`).
  - A granted claim skips the wait: the claimer already simulated it.
- Host leaving still ends the session (unchanged). A joiner leaving: host reassigns its entities (timeout path).
- RELAY gains every stream/event type so joiner-owned entities reach the other joiners via the host.

## Damage: one rule

**The world that simulates the attacker decides the hit; the target's owner applies it.**
- Hook `actor.takeDamage` / `playerActor.takeDamage` / goon `takeDamage` + door/lock damage (all bullets,
  melee, explosions, knives, bashes go through these with the attacker: decomp actor.lua:1890-1924).
- Attacker is a copy here (remote player's copy, puppet goon, their grenade/bullet): ignore (effects still play).
- Attacker is local, target owned here: apply.
- Attacker is local, target owned elsewhere: send `hit {id, dmg, type, att}` to the owner, don't apply.
- No attacker (fire, gas, falling, window): the target's owner applies its own.
- Knockouts (choke, KO melee) on a goon owned elsewhere: `hit` with `ko = true`.
- Replaces: host `hp` authority, joiner damage/setHealth/_die blocks, goon puppet damage blocks, host-only door
  damage. Fixes "I hit him but it didn't count" as a side effect.

## Module by module

| File | Change |
|---|---|
| `net/own.lua` (new, ~350) | owner/gen table, host scoring + arbitration, claims, `hand` send/apply, `isMine(e)`, `isPuppet(e)`, F8 overlay: entity tinted in owner's roster colour + hand-offs/min |
| `net/sync_npcs.lua` | rewrite (~same size): `puppets()` -> `own.isPuppet(npc)` in every hook (finishUpdate, update idle, setState alertness, _die, setUnconscious, hearing, talk, fire, die). Each machine streams `npcs`/`nchk` for what it owns; `ndie`/`nfire`/`ntalk`/`nrem` sent by owner. Dead NPCs (corpses) stay owned, positions streamed low-rate. Zombies: host spawns (session), then normal ownership. |
| `net/sync_world.lua` doors | rewrite the door section: one `doors` stream per owner (same state format + `g`), `applyDoor` for puppets; door own code (auto-close, NPC push, damage) runs only on owner. Delete cdoors/acks/pending/known/coopLocalMove/touchedBy-gating. Cameras + boxes: same stream pattern, owner sends. Everything below "Client rules" (session) untouched. |
| `net/sync_players.lua` | `hp` from each player's own machine about itself (was: host about everyone). Remove client damage/setHealth/_die blocks; damage goes through the hit rule. `harmless(attacker)` kept. |
| `revive.lua` | downed player's machine runs its own bleed-out + lives and broadcasts `bleed` for itself; reviver's machine runs the hold and sends `revdone` to the target, whose machine revives itself. Host keeps everyone's last `bleed` for saves and the "everyone down" reset. |
| `ai.lua` | host-only checks -> per goon `own.isMine(npc)` (split detection, escort retarget, catch on hurt). `ai.caught` shared: a catch sends `caught {p}` to all; each machine forgets when no goon it knows of is alert/combat (alertness comes in the streams). |
| `net/session.lua` | RELAY list; nothing else. |
| `net/snapshot.lua` | after a join/load, host sends the full `own` table; joiner's goons start as puppets until owned + handed. |
| `net/sync_log.lua`, `tools/sync_diff.py` | follow the renamed/removed fields; owner per entity in the log. |
| `players.lua:842` | check, likely `isMine`. |

Untouched: transport, steam, menu, cutscene/loadout/dialogue/level flow, input, camera, spectate, pointer.

## Order of work (one commit per step on the branch, all untested until step 8)

1. `own.lua`: table, gen, scoring, arbitration, claims, `hand` plumbing, F8 overlay. Owner of everything = host
   at first, so nothing else changes behaviour yet.
2. Damage rule (`hit`), player `hp`/death ownership, revive/bleed ownership.
3. `sync_npcs.lua` rewrite on `isPuppet`, goon `hand` via save/load.
4. Doors, cameras, breaker boxes on the owner stream; delete cdoors.
5. `ai.lua` per-goon + shared `caught`.
6. RELAY, snapshot `own` table, sync_log/sync_diff.
7. Grep audit: every `isHost`/`isClient`/`puppets`/`applying` left must be session authority. List in MODLOG.
8. Testing (version is 0.5.0 from the start): `regress.py early`, `doors.py`, a forced hand-off case (two players, one
   goon, walk the goon's owner away mid-combat), `regress.py full`.

## Known risks

- Hand-off window: nobody simulates an entity for up to RTT (goon freezes briefly). Acceptable; 1 s cap.
- `goon:load()` on a live actor (not a fresh one) is untried: may need `removeAllTasks`/`postLoad`/re-setting
  the state, and `enemies` references by ID. First thing to check in testing.
- A joiner's bad connection now affects what the others see of entities it owns. Joiner silent > 1 s: host
  reassigns its entities.
- Bandwidth: joiner-owned NPC streams go joiner -> host -> others (double hop). Same rates as today.
- Objectives/quests, combat music, game over (VIP death) read each world's local copies; they're only as right
  as the streams. Same as joiners today, now on the host too.
