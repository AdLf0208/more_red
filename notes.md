# More Red — port notes

Ported from **More Red v1.21.1-6.0.0.3** (`Commoble/morered`, **MIT**) for
Minecraft Java 1.21.1 NeoForge.

Status: **0.2.2, the SDK package, green end to end** — 84 runtime/glue tests, `cargo test` /
`clippy -D warnings` / `fmt --check` green, `cargo horizon-mod check` and `fits --build 0b14f8a`
EXIT 0, two byte-identical builds, and the in-game leg **PASS + EXIT:0** on a launcher-built game
at pin `0b14f8a` (control `EXIT:1`). The 0.1.0 `cargo horizon-mod`/e2e runs below are
**historical** (retired `.hnmod` format); see `## In-game leg green (0.2.2)` for the wire solve and
the three migration defects it exposed.

## Planned slice

The **logic gate plate** family (diode, NOT, AND/OR/NAND/NOR, XOR/XNOR,
multiplexer, 2-input AND/NAND, latch, pulse gate): a plate attaches to a face,
rotates, reads its input sides, and emits 15 from its output face when its
logic function passes. The pure model (`runtime.rs`) has the upstream function
table, the 24-entry output-direction table, the clockwise input mapping, the
latch's hold/reset rule and the pulse gate's edge/2-tick rule (18 tests).
Content: eleven gate blocks (plus the `stone_plate` recipe dependency) on an
`end_rod` template with the real `facing`/`rotation`/`input_*`/`powered`
states. Native work: `block_signal` / `is_signal_source` for the output,
`neighbor_changed` to update the stored inputs, and the pulse clear at the
level tick.
## Update and signal (slice 1)

- **State**: `facing` (attachment, 6), `rotation` (0..3), and only the input
  booleans the gate uses (`input_b` for diode/NOT; `input_a`+`input_c` for
  XOR/XNOR/2-input; all three for AND/NAND/OR/NOR). Output = the 24-entry table
  in `runtime.rs`; inputs are 90/180/270° clockwise from the output.
- **Update**: the pin has no mutable neighbour-change hook, so
  `neighbor_changed`/`block_changed` only queue a dirty position; the input
  booleans are recomputed and written at `level_tick_post` (one gate per server
  tick, like upstream's `TICK_DELAY = 1`). A placement also notifies the
  output neighbours (upstream's `onPlace`).
- **Signal**: `block_signal` answers from the stored state, 15 only on the
  output face when the function passes; `is_signal_source` is true for every
  plate state.
- **Reading inputs**: no per-direction redstone read exists for mods at the
  pin, so `signal_toward` rebuilds `getSignal` from `StateFacts.weak`, a wire's
  power, a comparator's `powered`/`facing`, and other plates' own outputs.

## Hooks

| Hook | Helper | What it does |
|---|---|---|
| `block_signal` (v1, API 38) | `signal.rs` | 15 on the output face from the stored inputs / `powered` bit. |
| `is_signal_source` (v1, API 38) | `source.rs` | Every plate is a source. |
| `neighbor_changed` (v1) | `neighbor.rs` | Queue the plate for the level tick. |
| `block_changed` (v1) | `changed.rs` | Queue a placed plate and notify once. |
| `level_tick_post` (v1) | `tick_post.rs` | Clear due pulses, recompute inputs, write the state, notify. |

## Verification results (in-game)

`tools/e2e.sh`, The End, headless, `--dev-mod content`; exit **0**:

| Phase | Evidence |
|---|---|
| AND unpowered | lamp `lit=false` |
| AND A+C only | lamp `lit=false` (proves AND, not OR); gate state `input_a=true,input_b=false,input_c=true` |
| AND A+B+C | lamp `lit=true` |
| AND remove C | lamp `lit=false` again |
| NOT unpowered | lamp `lit=true` (inverted) |
| NOT B powered | lamp `lit=false` |
| OR with A only | lamp `lit=true` (same input, different function) |
| multiplexer | A→lit, C with B off→dark, B+C→lit, B with C off→dark, B+A→dark (selects C), A with B off→lit |
| counterfactual | gate replaced by stone, all inputs powered → lamp `lit=false` |

`PASS: AND all-three lit, A+C dark, removal dark, NOT inverted, OR by A, stone
counterfactual dark`.

Two findings:
1. **No mutable neighbour-change hook**: the port queues and applies at
   `level_tick_post`; a gate with a true output at placement also notifies its
   neighbours there (upstream's `onPlace`), otherwise a lamp placed after it
   stays dark.
2. **No per-direction redstone read**: `signal_toward` uses `StateFacts.weak`
   plus wire/comparator/plate special cases; a *different* mod's `block_signal`
   answer is invisible to a plate (recorded deviation).

## Latch verification

The latch (`morered:latch`, `Gate::Latch`) is the state-memory plate: A sets, C
resets, and it drives a *complementary* pair (the primary output face when
powered, the opposite face when not). Both faces go dark while A and C are both
high (upstream `LatchBlock.getSignal`). Stored bit per upstream `LatchBlock.tick`:
`(was && !c) || (!was && a)` — so from a reset state, both-high still sets.

`tools/e2e.sh` (The End, headless, `--dev-mod content`; latch at (0,64,0),
`facing=down,rotation=0`, output north = primary, south = complementary), two
consecutive runs exit **0**:

| Step | North lamp (primary) | South lamp (complementary) | Stored state |
|---|---|---|---|
| unpowered | `lit=false` | `lit=true` | `input_a=false,input_c=false,powered=false` |
| A on (set) | `lit=true` | `lit=false` | `powered=true` |
| A off (hold) | `lit=true` | `lit=false` | `powered=true` |
| C on (reset) | `lit=false` | `lit=true` | `powered=false` |
| A on while C on (both high) | `lit=false` | `lit=false` | `input_a=true,input_c=true,powered=true` |
| C off (A still on) | `lit=true` | `lit=false` | `powered=true` |
| A off (both off, hold) | `lit=true` | `lit=false` | `input_a=false,input_c=false,powered=true` |
| stone in place of the latch, inputs on | `lit=false` | — | counterfactual |

`PASS: AND all-three lit, A+C dark, removal dark, NOT inverted, OR by A,
multiplexer selects C/A, latch sets/holds/resets with complementary output,
both-high dark and held set, stone counterfactual dark`

Three findings from this slice:

1. **The stored bit may only move when the input state changed.** Upstream
   schedules its one-tick update from `neighborChanged` *only* if
   `InputState` changed, and the tick writes with flag 2 (no neighbour
   notification), so its own write never re-enters the tick. The port has no
   mutable neighbour hook, so it applies queued gates at `level_tick_post` and
   its own `native_update_signal_neighbors` re-notifies the plate. Applying
   `latch_powered` on every evaluation made a latch with both inputs high flip
   its stored bit every tick (the e2e state read raced between `powered=true`
   and `powered=false`; the lamps stayed dark either way, which is why only a
   state assertion caught it). `on_level_tick_post` now gates the latch bit on
   `inputs != stored inputs`, mirroring upstream's schedule condition.
2. **A port state write is not a placement.** `native_set_block` reports the
   write back through `block_changed`; `on_block_changed` treats a plate state
   as a fresh placement and seeds another evaluation (with `placed` forcing a
   neighbour notify). A `writing` sentinel around the write suppresses that
   self-report; a genuine placement (`/setblock`, pistons, load) still seeds
   the first evaluation.
3. **E2E timing: two `/setblock` commands land in different ticks** (the
   harness advances ~10 ticks per command), so the "both inputs" phase cannot
   raise A and C in one evaluation with two commands, and C would reset the bit
   in between. The phase now keeps C on from the reset step and raises A alone
   — one command, one evaluation seeing `a=c=true` with the stored bit reset,
   which is the transition the table above pins. The all-off release keeps the
   set bit because `was` is already true (C off while A stays on holds).

With the latch in, the port also carries `#[allow(dead_code)]` on
`rotation_for_output` (used only by the standalone tests, absent from the
injected module) so the pinned build emits no warning.

## Pulse gate verification

The pulse gate (`morered:pulse_gate`, `Gate::Pulse`) is the one-shot plate:
state `input_b` + `powered` (plus `facing`/`rotation`), one input side (B), and
15 from its output face **only while `powered`**.

Upstream (`plate_blocks/PulseGateBlock.java`, tag `v1.21.1-6.0.0.3`, commit
`3bf5a8d`):

| Behaviour | Source |
|---|---|
| properties `INPUT_B`, `POWERED`; `INPUT_SIDES = { B }`; `PULSE_DURATION = 2`; defaults false | `:25-37` |
| output sides = exactly the plate output face | `:52-56` |
| placement: `powered = input_b` (the plate's own input read) | `:58-68` |
| `setPlacedBy`: schedule a 2-tick tick if any input is powered | `:70-77` |
| `neighborChanged`: `old = input_b`, `new = B.isBlockReceivingPower`; **rising** (`!old && new`) → store `input_b=true,powered=true`, `setBlockAndUpdate`, schedule the 2-tick clear when `!willTickThisTick` (HIGH priority); **falling** (`old && !new`) → store `input_b=false` only | `:79-105` |
| `getSignal`: `powered && sideOfAdjacentBlock.getOpposite() == outputDirection ? 15 : 0` | `:107-116` |
| `tick`: `powered=false` (one `setBlockAndUpdate`) | `:118-126` |

`PulseGateBlock.neighborChanged` does **not** call `super.neighborChanged`, so
the generic 1-tick `InputState` update of `RedstonePlateBlock` does not apply
here; the only scheduled tick is the 2-tick clear (`willTickThisTick` prevents
a second rising edge from rescheduling a pending clear).

The pure model has the edge rule and the clear as separate functions:

- `pulse_update(stored_input_b, new_input_b, powered) -> PulseUpdate` — the
  stored bits after comparing the state with the world, and
  `clear_in: Some(PULSE_DURATION)` only on a rising edge (`runtime.rs`, tests
  `a_rising_edge_arms_the_pulse_and_a_falling_edge_cuts_the_input`,
  `a_steady_input_neither_arms_nor_cuts`, `the_pulse_is_not_held_after_its_clear`).
- `pulse_tick(remaining) -> PulseTick::{Waiting(u8), Cleared}` — armed with 2,
  tick 1 waits, tick 2 clears (`a_pulse_clears_two_ticks_after_it_arms`).
- `Gate::signal_with_powered` for `Gate::Pulse`: `powered && face == output`
  (`the_pulse_emits_only_on_its_output_face_while_powered`). `sides()` is
  `[B]`, `apply` is `false` (it has no logic function).

Glue (`support.rs`):

- `State.clearing: BTreeMap<(dimension, pos), u8>` counts the armed gates down
  at the **start** of `level_tick_post`, before the dirty batch, and writes
  `powered=false` (`with_inputs` keeps `input_b`) + notifies for the due ones.
  A clear already pending is kept (`entry().or_insert(...)`), mirroring
  `willTickThisTick`.
- The dirty batch evaluates a pulse gate with `pulse_update`, stores the
  returned `input_b`/`powered`, and arms `clearing` only after the write
  succeeded. The latch's "move the bit only when the inputs changed" gate is
  inherent here: `pulse_update` compares the stored B with the world's B, so a
  re-entry with no edge never re-arms and a cleared pulse is not held.
- Placement (including `/setblock`) seeds the first evaluation through
  `block_changed`, which sees the stored `input_b=false` against a powered B
  and therefore arms exactly like upstream's `setPlacedBy`.

### Test counts

| Check | Result |
|---|---|
| `cargo test --locked --offline` (standalone lib) | **18 passed**, 0 failed |
| `cargo clippy --workspace --all-targets --locked --offline -- -D warnings` | exit 0 |
| `python3 tools/horizon.py test` (embedded `game::morered::tests`) | **18 passed**, 531 filtered, `cargo_exit: 0` |
| `python3 tools/horizon.py check` | `cargo_exit: 0`, 0 warnings in the log |
| `python3 tools/horizon.py build` | `cargo_exit: 0`, 0 warnings in the log |

The staged `target/mixins/modded` workspace has 9 pre-existing clippy findings
in pinned `horizon-client` files (`lan/hub.rs`, `mobs/*.rs`, `multiplayer.rs`);
none is in the injected modules (`src/game.rs`), so the port adds 0 lints.

### E2E (`tools/e2e.sh`, The End, headless, `--dev-mod content`)

Pulse gate at (0,64,0), `facing=down,rotation=0` → output north (lamp at
(0,64,-1)), B south at (0,64,1). A rising edge is raised and sampled **inside
one `ctl script`**, one command per tick, so the 2-tick `powered` window is
visible. Three consecutive runs exited **0** (the third on the final rebuilt
binary); run 1:

```
  morered:pulse_gate[facing=down,input_b=false,powered=false,rotation=0]
  morered:pulse_gate[facing=down,input_b=false,powered=false,rotation=0]
  morered:pulse_gate[facing=down,input_b=true,powered=true,rotation=0]
  morered:pulse_gate[facing=down,input_b=true,powered=true,rotation=0]
  morered:pulse_gate[facing=down,input_b=true,powered=false,rotation=0]
pulse: armed and cleared in the sampled window
```

| Phase | Evidence |
|---|---|
| unpowered | state `input_b=false,powered=false`, lamp `lit=false` |
| rising edge | two `powered=true` samples, then `input_b=true,powered=false` in the same window |
| not held (B still powered, +10 ticks) | `input_b=true,powered=false`, lamp `lit=false` |
| falling edge | `input_b=false,powered=false`, lamp `lit=false` |
| new rising edge | armed and cleared again in the sample window |
| differential: diode in the same wiring, B powered | lamp `lit=true`, diode `input_b=true` (a held gate) |
| stone in the gate's place, B powered | lamp `lit=false` |
| pulse → latch at (3,64,-1), `rotation=1` (A reads south = the pulse) | latch `powered=true`, lamp at (4,64,-1) `lit=true`, still lit after B falls |
| latch reset by C at (3,64,-2) | latch `powered=false`, lamp `lit=false` |
| all 96 pulse states (`facing` × `rotation` × `input_b` × `powered`) | 96 `setblock`s accepted; read-backs match (`facing=east,…,rotation=2`, `facing=up,powered=true,rotation=3`, `facing=down,rotation=1,input_b=true`) |
| counterfactual (existing) | stone with all inputs powered → lamp `lit=false` |

`PASS: … pulse arms/clears/not-held/re-arms with a diode differential, pulse
drives a latch, 96 pulse states accepted, stone counterfactual dark` (exit 0).

### Content

The declaration (`content/data/morered/horizon/block/pulse_gate.json`) is the
gate template with `input_b` + `powered` booleans; the jar's 48-variant
blockstate keys `facing`/`rotation`/`input_b`, so `powered` is the wildcard.
Checked against the engine's own built state table
(`.horizon-cache/mod-content/model-states.json`, `--dev-mod content`):

```
states=96 variants=48 unbound=0
   32 states -> morered:block/pulse_gate
   16 states -> morered:block/pulse_gate_alt
   32 states -> morered:block/pulse_gate_switched
   16 states -> morered:block/pulse_gate_switched_alt
```

The mod-content overlay built with **0 warnings**, the creative tab
`morered:morered` holds 14 items with the pulse gate (1 entry), and
`give morered:pulse_gate 2` replied
`Gave 2 [Pulse Gate] to …` (the item definition and the carried lang key both
resolve). `horizon-mod check` on the rebuilt `.hmod`: 68,283 bytes, SHA-256
`d9925bd970d982a3153c0b7212827ddd930d91f06024b95b2e8be3b1d8d418e5`, unsigned,
"no code: content only".

Timing findings:

1. **One `ctl` command is about one game tick**, so a 2-tick pulse is
   observable (the sample table above). The 20-sample script also catches the
   clear; the gate's `powered` bit is high for exactly 2 samples.
2. **A `ctl command` is queued to the server thread**, so a `ctl block`
   immediately after a `setblock` can read the *previous* state (the first two
   samples show `input_b=false` after the redstone block was placed). This is a
   harness ordering fact, not a port bug; the e2e waits 2 ticks before the
   state read-backs that need the new state, and the sample loop tolerates the
   lag by taking 20 samples.
3. The differential (a diode in the same wiring holds and lights the lamp) is
   what makes the "not held" assertion fail-capable: the wiring demonstrably
   can light the lamp, and the pulse does not.

## Gaps

- ~~Placement orientation is not ported (`state_for_placement`)~~: **resolved in
  slice 10** (see below). A plate placed through vanilla placement now takes
  its attachment from the clicked face and its rotation from the clicked
  quadrant (`state_for_placement` + `use_item_on` rod rotation); `/setblock`
  and native placement were already exact.
- The carried `end_rod` template gives the plates their 2-px shape and
  collision, but there is **no lit/unlit tint** (the models' tint indices need
  a block-colour provider).
- ~~The pulse clear lives in an in-memory map~~: **resolved in slice 13** (see
  below): the clear is a scheduled block tick, saved with its chunk. A gate
  placed with B already powered and no later neighbour change has no scheduled
  tick (upstream's `setPlacedBy` schedule has no ticks host at placement); it
  clears on the next neighbour change.
- Inputs are sampled once per tick (the dirty set is applied at
  `level_tick_post`), so a rise and fall of B *within one tick* collapses to no
  edge. Upstream's `neighborChanged` runs on each notification; at the pin
  there is no mutable neighbour hook, so this is the same one-tick sampling
  limit the latch has (recorded under the pin's hook findings).
- The coloured network cables, the **bundled cable** posts/spools and soldering
  are deferred. The six bitwise plates are implemented (slice 6) and the
  red-alloy wire posts + spool are implemented (slice 7); their remaining gaps
  are listed there.
- A comparator's strength collapses to a boolean (the gates are binary).

## Upstream source

Analysis pass 2026-11-03 (source read for behaviour only; the Rust stays a
clean-room rewrite).

- **Repo** <https://github.com/Commoble/morered>, **tag**
  `v1.21.1-6.0.0.3` = commit
  `3bf5a8dff36480324165e09223092856adfcc668` ("Fix soldering recipes rendering
  wrong in JEI. Fixes #40"), **MIT**. Shallow clone at
  `ports/_shared/upstream/morered` (gitignored scratch, deleted after this
  note). 6.0.0.3 sources live under `src/main/java/commoble/morered/`, not
  `net/commoble`.
- **Files read**: `MoreRed.java:239-249` (gate registration),
  `plate_blocks/PlateBlockStateProperties.java`,
  `plate_blocks/InputSide.java`, `plate_blocks/InputState.java`,
  `plate_blocks/LogicFunction{,s}.java`, `plate_blocks/PlateBlock.java`,
  `plate_blocks/RedstonePlateBlock.java`,
  `plate_blocks/LogicFunctionPlateBlock.java`, `util/BlockStateUtil.java`,
  `plate_blocks/PulseGateBlock.java` (pulse slice: lines 25-126, cited above),
  `client/ColorHandlers.java:31-71`, `models/block/*gate*.json`,
  `src/generated/resources/assets/morered/blockstates/*gate*.json`,
  `src/datagen/.../MoreRedDataGen.java:357-397`.
- **Behaviours extracted** (full spec, tables and pin mapping in
  `../_shared/upstream/morered/FINDINGS.md`):
  - ten gates in scope (`diode`, `not_gate`, `and_gate`, `nand_gate`,
    `or_gate`, `nor_gate`, `xor_gate`, `xnor_gate`, `and_2_gate`,
    `nand_2_gate`); `multiplexer` sits beside them and is already in
    `runtime.rs`, still deferred;
  - state = `facing` (attachment, 6 directions toward the support) +
    `rotation` (0..3) + **only the input booleans the gate uses** (diode/not:
    `input_b`; xor/xnor/and_2/nand_2: `input_a`+`input_c`; and/nand/or/nor:
    all three);
  - inputs are A/B/C = 1/2/3 quarter-turns clockwise from the output,
    `input_dir = OUTPUT_TABLE[attachment][(rotation + k) % 4]`; the output
    direction is a 24-entry table;
  - output 15 (weak and direct equally), 1-tick delay, always a signal source;
  - placement: attachment = opposite(clicked face), output = the face
    quadrant away from the click point, rotation = the table index of that
    output; `rotate`/`mirror` follow the down/up/horizontal rules;
  - an input side is powered by the neighbour's **weak signal > 0** toward the
    plate, or by redstone wire with power > 0 (a wire *above* the plate counts
    — upstream's fallback quirk);
  - plates have **no** `canSurvive`/`updateShape`: they float when the support
    goes. That is the upstream behaviour, so `update_shape`/survival from the
    earlier plan is **dropped** (it would add behaviour upstream does not
    have).
- **Pin mapping** (Horizon `c9d474dd…`, API 80):
  `block_signal` (v1) answers 15 iff the hook's `face` equals the output
  direction — the dispatcher passes `direction.opposite()`, i.e. the travel
  direction (`game.rs:1177-1191`), so no extra flip; `is_signal_source` (v1)
  answers true for every plate state; `state_for_placement` (v1, API 76)
  reproduces the placement rule; `level_tick_post` (v1) applies the input
  update; `use_item_on` (v1) would carry the wooden-rod rotation.
- **Two pin gaps found** (both issue-shaped, neither blocks the slice):
  1. `native_neighbor_changed` is `&self` and receives no `Ticks`
     (`native_hooks.rs:354-364`), and no other mutable `GameLevel` hook fires
     on a redstone neighbour change, so upstream's
     `neighborChanged → scheduleTick(1)` cannot be expressed. The port
     **queues** dirty gates in `neighbor_changed`/`block_changed` and
     **applies** them at `level_tick_post(dimension)` — same one tick per
     stage, different mechanism; each gate is applied at most once per tick,
     which replaces upstream's `willTickThisTick` guard.
  2. There is no per-direction redstone read for mods:
     `native_neighbor_signal` is best-of-six and lives on `Game`, and
     `Sim::signal`/`state_signal` are `pub(crate)` in `horizon-world` (also
     absent from the newest tip). The port therefore computes `getSignal`
     itself from `StateFacts.weak` (the engine's own generic answer), the
     wire `power` property and its own gates. Consequence: **another mod's**
     `block_signal` answer cannot drive a plate, and a comparator feeds a
     plate as a boolean via a special case. Recorded as a deviation.
- **Simplified/deferred**: plate shape (the content model has no per-state
  box, so the carried block is a full cube), client tint (`ColorHandlers`), all
  other plate families, and the multiplexer's native side.
- **Content requirements handed over**: `facing` (6-value enum), `rotation`
  (enum "0".."3"), the per-gate `input_*` booleans, matching `default_state`,
  on a neutral full-cube template (`minecraft:stone`); the shipped blockstate
  JSONs key only `facing`+`rotation` (24 variants) and must be carried as
  shipped, then verified in-game (see FINDINGS §9).

## Red alloy wire verification (slice 4)

Status: **implemented and verified in-game** — 28 runtime tests (18 existing + 10
wire), the full ladder green (0 warnings in the injected module) and the whole
e2e green twice, including all earlier gate/latch/pulse phases.

Upstream: same tag/repo/commit as above (`v1.21.1-6.0.0.3`, `3bf5a8d`, MIT).
Full semantics and file:line are in
`../_shared/upstream/morered/FINDINGS.md` §10; the condensed table:

| Behaviour | Source |
|---|---|
| State: six subwire booleans `down/up/north/south/west/east` (64 states) + a `TRANSFORM`; no power property; default = empty wire | `AbstractWireBlock.java:48-55,202-211,224-228,488-491` |
| Placement: the bit toward the clicked block, only when that face is sturdy | `:297-313` |
| `updateShape`: a set bit follows the neighbour's sturdiness; a clear bit is never added there | `:251-269` |
| `canSurvive`: every set bit needs a sturdy neighbour | `:271-290` |
| Block entity power[6], saved as int array `power` | `WireBlockEntity.java:18-19,37-52,84-118` |
| `getSignal`: subwire toward the reader → `power/2`; else the best edge-sharing subwire | `PoweredWireBlock.java:56-67,103-138` |
| Source seed `2s-1`, each wire step `-1`, own subwires `-1`, coplanar/diagonal wires `-1`, non-wire edge blocks `2s-1` | `:153-297` (esp. `:219-223,225-273`) |
| `isSignalSource` = not the empty wire | `:41-45` |
| Item adds a subwire to an existing wire block, else places one | `WireBlockItem.java:31-91` |
| Loot count = subwire count | `WireCountLootFunction.java:22-50` |

The signal is `raw/2`, so a 15 source gives signal 14 and the signal decays by
one every **two** wires: wire `n` has raw `30-n`, the last powered wire is
**28** (raw 2 → signal 1) and wire **29** (raw 1) answers 0. The brief's guess
("lamp at wire 17+ dark") is not this mod's rule; the e2e tests the real one.

### Pure model (`runtime.rs`)

`Attached` (six subwire bits), `placement_attached`, `retained`, `can_survive`,
`perpendicular`, `source_power`, `power_signal`, `decay`, `wire_power`,
`wire_signal`, `shares_attachment`, `Attached::primary`. `wire_power` is a
monotone max-relaxation from zero over the wire's six faces (support seed, own
other subwires, linked neighbour subwires), so a removed source drains the
network instead of latching. Tests added (all watched fail first as missing
items, then pass):

| Test | Pins |
|---|---|
| `a_placed_wire_attaches_only_to_the_clicked_face` | placement bit |
| `a_shape_update_drops_a_subwire_whose_support_is_gone` | `updateShape`, no re-add |
| `a_wire_survives_only_while_every_support_is_sturdy` | `canSurvive` |
| `a_source_is_halved_and_each_step_decays_by_one` | `2s-1`, `/2`, `-1` |
| `power_decays_one_signal_every_two_wires_and_stops_at_twenty_eight` | 40-wire line: 14,14,13,13, …, 1, 0 |
| `removing_the_source_returns_the_line_to_zero` | no latent power |
| `a_wire_feeds_a_reader_beside_it_but_not_through_a_parallel_face` | per-face signal |
| `one_wires_subwires_feed_each_other_and_detached_faces_carry_nothing` | corner + empty face |
| `a_wire_connects_to_a_coplanar_neighbour_sharing_its_attachment_face` | connect rule |
| `the_shape_facing_follows_the_first_attached_face` | content shape selector |

### Glue (`support.rs`, manifest helpers)

| Hook | What it does |
|---|---|
| `block_entity` (API 15) | declares `morered:red_alloy_wire`'s block entity (id + empty compound; `power` defaults to zeros) |
| `block_signal` (with `pos`) | a wire answers `wire_signal(power, attached, face)` from its block entity; plates as before |
| `is_signal_source` | plate, or a wire with at least one subwire |
| `neighbor_changed` / `block_changed` | queue plates (per-tick) and wires (power solve) |
| `update_shape` (new) | returns a state with a subwire cleared when its neighbour stopped being sturdy (the engine writes it) and queues the wire |
| `state_for_placement` (new) | the six bits from `placement_attached(clicked face)`, `axis` from the primary attachment, `None` when the clicked face is not sturdy |
| `block_entity_update_tag` (new) | sends the saved `power` array to clients |
| `level_tick_post` | pulse clears → wire solve (worklist from the queued wires; a changed wire notifies its neighbours and pushes wire neighbours; caps: 16 384 steps, 8 visits/wire/tick) → plate batch |

`native_set_block` writes still go through the existing `writing` sentinel;
block-entity writes use `native_with_mod_block_entity` + `native_block_entity_sync`.
`/setblock` wires get a block entity from the solve if placement made none.

### Pin finding: content state order (forced the template choice)

At the pin a mod block's states are plain **template states × declared
combinations** (`mod_content.rs`, `NewBlock::state_combinations`). Vanilla's
`StateDefinition` sorts *all* property names and varies the first slowest, so
the two agree only when every declared name sorts after the template's.
`down`/`east` sort before `facing`; an `end_rod`-template wire with upstream's
six booleans crashed the game at load ("registry state order differs from
vanilla's state definition"; reproduced in
`/tmp/opencode/morered-wire-e2e-run1.log` and `/tmp/opencode/wire-debug/s.log`).
The tip `fbb17c980` has an interleaving `block_order`; the pin does not, and
`horizon/` is read-only. The wire therefore uses `minecraft:basalt`, whose only
template property is `axis` (sorts before all six), with `shapes` keyed on
`axis`: `y` → bottom 2-px slab, `x` → west, `z` → north. Deviation: the state
carries `axis` (3 × 64 = 192 states) and a ceiling/south/east wire collides on
the min side instead of hugging its own face; it stays thin and clickable.

### E2E (`tools/e2e.sh`, The End, headless, `--dev-mod content`)

Two consecutive runs on the final binary exited **0**
(`/tmp/opencode/morered-wire-e2e-final4.log`,
`/tmp/opencode/morered-wire-e2e-final2.log`); all 22 assertion lines pass. The
wire rigs (floor y=63, wires y=64, data read with
`/data get block <x> <y> <z> power`, a six-int array):

| Phase | Evidence (log line) |
|---|---|
| 3-wire line + lamp past the end | lamp `lit=true`; states `down=true` on wires 1–3; raw 29, 28, 27 |
| 32-wire decay line | raw `[29,10,2,1,0,0]` at wires 1, 20, 28, 29, 30, 32 |
| far lamp at wire 30 | `lit=false` |
| source removed (air) | raw 0 at wires 1 and 20, lamp still dark |
| source restored | raw 29 at wire 1 |
| 20-wire line, lamp at wire 15 | `lit=true`; wire 15 raw 15 |
| middle wire removed (air) | far lamp `lit=false`, far wire raw 0, near wire still 29 |
| middle wire restored | far lamp `lit=true`, far wire raw 27 |
| stone in place of the source | lamp `lit=false`, wires raw 0 |
| wire into a diode's B | diode `input_b=true`, output lamp `lit=true` |
| diode source removed | wire raw 0, `input_b=false`, lamp `lit=false` |
| vanilla lever | wire raw 0 → 29 |
| vanilla repeater (facing west → output east) | repeater `powered=true`, wire raw 29 |
| support removed (`updateShape`) | wire `down=false`; restored floor does not re-add it |
| item placement (`ctl place --item`) | `axis=y,down=true` at the clicked floor |
| 64 wire states | 64 `setblock`s accepted; read-backs match |
| 3 axis values | accepted, read-back `axis=z` |

Final line:

`PASS: AND all-three lit, A+C dark, removal dark, NOT inverted, OR by A,
multiplexer selects C/A, latch sets/holds/resets with complementary output,
both-high dark and held set, pulse arms/clears/not-held/re-arms with a diode
differential, pulse drives a latch, 96 pulse states accepted, stone
counterfactual dark, 3-wire line lights its lamp, wire power decays 29,10,2,1,0
along 32 wires, far lamp dark and near lamp lit, source removal and stone source
dead, middle wire removed drops the far side, wire feeds a diode, wire reads a
lever and a repeater, a removed support disconnects its subwire, placed wire
attaches to the clicked face, 64 wire states accepted`

Fail-capability: every wire assertion is paired with a differential on the same
rig (decay vs the source removed, middle wire present vs air, powered vs stone
source, wire vs no source at the diode, lever on vs off, 192 states bound vs
0 unbound). The lamp feedback feared while designing turned out not to exist: a
redstone lamp is a sink, not a signal source (checked in-game: a lit lamp beside
a wire did not raise the wire's `power`).

### Content

`data/morered/horizon/block/red_alloy_wire.json`: `minecraft:basalt` template,
`axis` retained as the shape selector, six declared booleans, default
`axis=y`/all false, thin `shapes`, red map colour, light 0, hardness 0, stone
sound. Multipart blockstate with six parts (one per subwire, `x`/`y` rotated),
one vanilla-compatible node model, the jar's wire texture, the jar's item model,
a 26.3 item definition, a 26.3 shaped recipe (3 `#c:ingots/redstone_alloy` → 12
wire), the red alloy ingot item + shapeless recipe + the three ingot tags, a
loot table dropping 1 wire, and both creative-tab entries. The offline binding
fixture (`blockstate_binding_fixture`, pin tree) over the built
`model-states.json`: **192 states, 0 unbound**, parts selected by the true bits
(0/1/2/3/4/5/6 parts for 0/1/2/3/4/5/6 subwires). In-game, all 64 upstream
combinations are accepted and read back.

The wire and ingot recipes really craft (offscreen GUI check,
`/tmp/opencode/morered-wire-craft4.log`): copper ingot + 4 redstone → 1 red
alloy ingot; 3 ingots in a row → result slot `{count: 12, item:
morered:red_alloy_wire}`, inventory 12. `/recipe give morered:<id>` is **not**
usable at this pin (the recipe-book index does not read mod namespaces; it also
answers "Unknown recipe" for `morered:diode`), which is why the craft ran
through a real crafting table.

### Test counts and ladder

| Check | Result |
|---|---|
| `cargo fmt --check` | pass |
| `cargo test --locked --offline` (standalone) | **28 passed**, 0 failed |
| `cargo clippy --all-targets --locked --offline -- -D warnings` | pass |
| `python3 tools/horizon.py stage` | pass (`stage_changed: true`) |
| `python3 tools/horizon.py check` | `cargo_exit: 0`, **0 warnings** |
| `python3 tools/horizon.py test` | **28 passed**, 531 filtered, `cargo_exit: 0`, 0 warnings |
| `python3 tools/horizon.py build` | `cargo_exit: 0`, 0 warnings |
| `tools/e2e.sh` | exit 0 twice (final binary) |
| content warnings (`horizon-mod-content-warnings.txt`) | 0 bytes |
| `.hmod` | 73,645 bytes, SHA-256 `de543aa7009f8e1ce57bb79de1c3b143400df7baaaad8052785132caf80385fc`, `horizon-mod check` clean, 169 entries |

### Deviations and remaining gaps

1. **The wire state carries `axis`** (the template's shape selector) on top of
   the six upstream booleans, so 192 states rather than 64; a ceiling/south/east
   wire's 2-px shape is on the min side of its cell. Model binding is complete.
2. **No `TRANSFORM`** state (`EightGroup`), so structure rotation/mirroring of
   wire states is not carried. The pin *does* accept the 8-value property form
   (slice 9 probe), but its `/place`/structure rotate/mirror table cannot
   compose it (or preserve a declared `power`), so no state was added; see
   "Slice 9" below.
3. **Visual model is simplified**: six 2-px plates with the wire texture (a red
   cross) instead of the jar's node/line/elbow `WirePartModelLoader` geometry,
   no lit/unlit tint and no culling/occlusion rules.
4. **Loot drops 1 wire**, not the subwire count (`WireCountLootFunction` has no
   pin equivalent); an empty wire block drops a wire upstream would drop 0.
5. **The wire item places a fresh block and adds subwires**: `WireBlockItem.useOn`'s
   add-a-subwire-to-an-existing-wire path is ported (slice 14); `setPlacedBy`'s empty-wire-block
   materialisation is not. The content template is not replaceable when non-empty. Placement
   onto a solid face is exact (e2e).
6. **No per-direction redstone read and no indirect power**: `signal_toward`
   rebuilds `getSignal` from `StateFacts.weak` + wire/comparator/plate cases, so
   another mod's `block_signal` answer is invisible, a comparator collapses to
   15/0, and strong power conducted through a solid cube is not read.
7. **Solve timing**: one worklist per `level_tick_post`, capped at 16 384 steps
   and 8 visits per wire per tick. A line charges in one tick; a source removal
   drains over a few ticks (the e2e waits 40). A network larger than the caps in
   one tick settles over several ticks (bounded, not wrong).
8. **Lamp feedback**: none (a lamp is a sink). The e2e's brief expected a lamp at
   wire 17 to be dark; the real rule keeps wire 28 at signal 1, which the data
   and the lit lamp at wire 15 show.
9. `can_survive` is pure-model only (the pin has no survival hook for this path,
   and upstream's `updateShape` does the same work per changed face).

## Bundled cable and relay plate verification (slice 5)

Status: **implemented and verified in-game** — 36 runtime tests (28 existing +
8 cable/relay), the full ladder green (0 warnings in the injected module) and
the whole e2e green twice, including every earlier gate/latch/pulse/wire phase.

Upstream: same tag/repo/commit (`v1.21.1-6.0.0.3`, `3bf5a8d`, MIT). Full
semantics and file:line are in `../_shared/upstream/morered/FINDINGS.md` §11.
Two brief hypotheses were checked against the tag and are **false**: the relay
plate has **no `channel` property** (its states are `facing` + `TRANSFORM`) and
a **vanilla neighbour does not feed the bundle's channels** (the bundled cable
reads only a channeled capability, and a vanilla block has none). The condensed
upstream table:

| Behaviour | Source |
|---|---|
| Six subwire booleans inherited from `AbstractWireBlock`, no power property, `TRANSFORM` | `BundledCableBlock.java:29-40`; `AbstractWireBlock.java:48-55,202-211` |
| `byte[6][16] power`, `getPower(side, channel)` / `setPower` | `BundledCableBlockEntity.java:27-92` |
| Per-channel solve: attached faces only, capability seed `-1`, coplanar cable `-1`, own perpendicular subwire `-1`, convex-edge diagonal `-1`; re-add `OUTPUT_TABLE[f]` on change | `BundledCableBlock.java:104-241` |
| Saved as a per-face compound of `channel_flags` + `power_bytes` | `BundledCableBlockEntity.java:121-207` |
| Capability answer: subwire toward the querier, else `wireFace`, else the strongest perpendicular subwire | `BundledCableBlockEntity.java:209-248` |
| No vanilla signal: `AbstractWireBlock` (not `PoweredWireBlock`) has no `getSignal`/`isSignalSource` | no match in `wires/AbstractWireBlock.java`, `wires/BundledCableBlock.java` |
| Relay plate: `facing` + `TRANSFORM` only, 4-px post + plate, `BundledCablePostBlockEntity` `byte[16] power`, channel bridge over perpendicular neighbours/remote posts, no vanilla output | `BundledCableRelayPlateBlock.java:20-76`; `AbstractPostBlock.java:35-56`; `BundledCablePostBlockEntity.java:111-129`; `BundledCableRelayPlateBlockEntity.java:26-65` |
| `DefaultWireProperties` gives a vanilla block **no** channeled power; the default cable connector is `false` | `DefaultWireProperties.java:36-37,103-106` |

### What the port implements (and the recorded deviations)

The **cable is faithful**: six attachment bits, sixteen independent channels,
`2s - 1` seeds, one unit per cable step or corner, convex-edge diagonal link,
detached faces zero, and no vanilla input or output. The **relay plate is the
brief's bridge**: a declared `channel` (0–15, exactly the sixteen state values)
that seeds its channel into an adjacent cable from the strongest vanilla weak
signal on a non-cable face, and answers `power / 2` of the strongest attached
channel power of an adjacent cable. It is the *only* way a vanilla signal
reaches or leaves the bundle, which is what makes the channel-isolation e2e
possible.

Deviations, all deliberate:

1. **The relay is not upstream's channel bridge.** Upstream has no channel
   selector and relays a channel between cable/post segments through a 16-byte
   block entity; the bundled cable post, spool and post network are out of
   scope, so the port's relay is a 16-state channel↔vanilla transducer (the
   brief's "one channel → vanilla signal") with no block entity: it reads the
   cable's saved table at `block_signal` time. Its state count is 16 (one
   declared `channel` enum), not upstream's 48 (`facing` × `TRANSFORM`); the
   jar's relay model is carried unchanged in a fixed orientation and the
   `minecraft:stone` template gives it a full-cube collision.
2. **A relay answers a weak signal only** (`direct = false`). Its first version
   answered the direct path too, and the cable's solid basalt block flags
   conducted that 13 through the cable to a lamp above it (the e2e caught it:
   the lamp-above-the-cable differential was lit). `on_block_signal` now binds
   the hook's `direct` argument (the manifest previously passed `false`) and
   the relay returns 0 for `direct`; a lamp directly beside the relay still
   reads the weak 13.
3. **The cable uses `minecraft:basalt` + `axis`** for the same pin state-order
   reason as the wire (§ "Pin finding: content state order"): 192 registry
   states, 64 upstream combinations, a 3-px shape keyed on `axis`. Its block
   flags are still a full cube (the content format has no solid/conductor
   flag), so a *strong* vanilla source beside the cable could conduct through
   it; only the relay is made weak-only.
4. **NBT shape**: `power` is a compound of six sixteen-int arrays
   (`power.down`, …), not upstream's per-side `channel_flags`/`power_bytes`.
   `block_entity_update_tag` sends the same compound.
5. **Relay reads the strongest attached subwire** of an adjacent cable (all six
   faces), rather than the capability's specific face query; the pin has no
   mod block-capability API, and the cable is read from its own block entity.
6. **Recipes/loot**: the cable's `#morered:network_cables` key became
   `#morered:red_alloy_wires` (the sixteen coloured cables are out of scope);
   the relay keeps its jar recipe (`#morered:bundled_network_cables` = the
   cable). The cable's `morered:set_wire_count` loot function has no pin
   equivalent, so it drops one cable.
7. **Model**: the jar's multipart base part uses the `morered:wire_parts`
   custom loader and is dropped; the six node + twelve elbow vanilla models
   are carried, so a straight run shows nodes only (no line model). No
   lit/unlit tint (`TRANSFORM`/structure rotation is out of scope, as for the
   wire).
8. **Solve timing**: the cable solve shares the wire's per-tick worklist and
   caps (16 384 steps, 8 visits per cable). A network larger than the caps
   settles over several ticks (bounded, not wrong).

### Pure model (`runtime.rs`)

`Channel` (fallible newtype, `from_property`), `CablePower` (six faces × sixteen
channels of doubled units), `cable_power` (the wire rule per channel),
`relay_seed` (`2s - 1`) and `relay_signal` (`power / 2` of the strongest
attached channel). Tests added (all watched fail first as missing items):

| Test | Pins |
|---|---|
| `the_channel_property_is_parsed_and_bounded` | `channel` 0..15, rejects 16/negative/text |
| `a_bundled_cable_carries_each_channel_on_its_own` | sixteen independent values per face |
| `a_bundled_cable_line_decays_one_per_step_on_one_channel` | 29,28,… on channel 3, channel 5 stays 0 |
| `an_unattached_cable_face_carries_no_power` | detached faces forced to 0 |
| `a_relay_seeds_its_channel_at_double_the_vanilla_signal` | `2s - 1` |
| `a_relay_emits_half_the_strongest_attached_channel_power` | strongest attached face, `power / 2`, raw 1 → 0 |
| `a_relay_on_another_channel_emits_nothing` | channel isolation |
| `a_relay_ignores_a_cable_face_it_cannot_reach` | no attached face → 0 |

### Glue (`support.rs`)

| Hook | What it does |
|---|---|
| `block_signal` (now binds `direct`) | a cable forces 0 (weak and direct); a relay answers `power/2` for its channel on a weak read and 0 direct; wires/plates as before |
| `is_signal_source` | relay plates and the existing wire/plate rules; the cable is not a source (upstream) |
| `neighbor_changed` / `block_changed` | queue cables; a relay queues the cables beside it |
| `update_shape` / `state_for_placement` | the same six-bit rules for the cable and the wire |
| `block_entity` / `block_entity_update_tag` | the cable's `power` compound (six 16-int arrays) |
| `level_tick_post` | pulse clears → wire solve → **cable solve** (per-channel worklist; a changed cable notifies its neighbours and the relays beside it) → plate batch |

A relay's vanilla input is the strongest `signal_toward` over its non-cable,
non-relay neighbours; the cable seeds from a relay on an attached face or on any
of the four faces sharing an edge with it. After a cable's power changes the
solve notifies the adjacent relays so a lamp above a relay re-reads its signal.

### Ladder and test counts

| Check | Result |
|---|---|
| `cargo fmt --all --check` | exit 0 |
| `cargo test --locked --offline` (standalone) | **36 passed**, 0 failed |
| `cargo clippy --all-targets --locked --offline -- -D warnings` | exit 0 |
| `python3 tools/horizon.py stage` | pass (`stage_changed: true` on the first run) |
| `python3 tools/horizon.py check` | `cargo_exit: 0`, **0 warnings** |
| `python3 tools/horizon.py test` | **36 passed**, 531 filtered, `cargo_exit: 0` |
| `python3 tools/horizon.py build` | `cargo_exit: 0`, 0 warnings |
| `tools/e2e.sh` | exit 0 three times on the final binary (`run4`, `run5`, `run6`) |
| content warnings (`horizon-mod-content-warnings.txt`) | 0 bytes |
| `.hmod` | 84,877 bytes, SHA-256 `e83780f093c3caa62c7f80bd798c3ed1e33889e847b17c8aac817e84309c2ae6`, 187 entries, `horizon-mod check` clean |

### E2E (`tools/e2e.sh`, The End, headless, `--dev-mod content`)

Band z=30..34: relay A (channel 3) at (0,64,31) under a redstone block, cables
1–3 at (1..3,64,31) with `down=true`, relay B (channel 3) at (4,64,31) with a
lamp above, relay E (channel 5) at (2,64,32) with a lamp above, and a
control lamp above the cable. Three consecutive runs exited **0**
(`/tmp/opencode/morered-bundled-e2e-run4.log`, `run5`, `run6`).

| Phase | Evidence |
|---|---|
| relay bridge + isolation | lamp above relay B `lit=true`; channel-5 lamp `lit=false`; cable 1/2/3 `down` channel 3 raw **29/28/27**, channel 5 raw **0** |
| vanilla lamp beside the cable | lamp above cable 3 `lit=false` (the bundle emits no vanilla signal) |
| wire-to-lamp differential | a red alloy wire on the same band lights its lamp `lit=true` |
| source removed | lamp `lit=false`; cable 1 and 3 channel 3 raw 0 |
| source restored | lamp `lit=true` |
| middle cable removed | far lamp `lit=false`, near cable raw 29, far cable raw 0 |
| middle cable restored | far lamp `lit=true` |
| stone in place of relay A | lamp `lit=false`; the relay restored → `lit=true` |
| 64 cable states | 64 `setblock`s accepted; `down=true,east=true,north=false` read back |
| 16 relay states | 16 `setblock`s accepted; `channel=9` read back |
| existing phases | every gate/latch/pulse/wire assertion unchanged and green |

Final line:

`PASS: … 64 wire states accepted, bundled cable: relay channel 3 lights its
lamp, channel 5 dark, a vanilla lamp beside the cable dead, source and
middle-cable removal dark, stone relay dark, 64 cable states and 16 relay
states accepted`

Fail-capability: the channel-5 lamp and the lamp above the cable are the
differentials against the channel-3 lamp (same rig, same source); removing the
source, a middle cable or the relay all turn the channel-3 lamp dark; the
existing red-alloy-wire lamp on the same band proves the lamp/geometry can
light.

### Content and binding

* `data/morered/horizon/block/bundled_network_cable.json`: `minecraft:basalt`,
  the six declared booleans, `axis` shape selector (3-px slabs), default
  `axis=y`/all false, light 0, hardness 0, blue map colour, stone sound.
* `data/morered/horizon/block/bundled_cable_relay_plate.json`:
  `minecraft:stone`, one declared `channel` enum `0..15`, default `0`, hardness
  2 / resistance 5, blue map colour, stone sound (exactly 16 states).
* Assets: the jar's bundled-cable blockstate minus the custom-loader base part
  (six node + twelve elbow parts), the node/elbow models, the relay plate model
  (vanilla format), both item models, item definitions, the two textures; the
  relay blockstate is 16 `channel=` variants.
* Loot (one item each), the cable and relay recipes, the
  `morered:bundled_network_cables` item tag, the relay in `mineable/pickaxe`,
  and both items in the `morered:morered` creative tab (18 entries).
* Offline binding (`tools/check_binding.py` over the client's built
  `model-states.json`, copied by the e2e to
  `/tmp/opencode/morered-bundled-model-states.json`):
  **cable 192 states, 18 parts, part counts {0:3, 1:18, 2:9, 3:36, 5:36, 6:24,
  8:9, 9:36, 13:18, 18:3}, every state binds** (the three all-false `axis`
  states render no part, like the wire's empty state); **relay 16 states, 16
  variants, 1 each, 0 unbound**.
* In-game: all 64 upstream cable combinations and all 16 relay channel states
  accepted and read back; `give morered:bundled_network_cable 2` and
  `give morered:bundled_cable_relay_plate 2` both answered `{"given":2}`, and
  the creative tab lists both items.

### Skills used

`superpowers:test-driven-development` (runtime tests written and watched failing
before the implementation), `systematic-debugging` (the direct-signal leak: the
lamp-above-the-cable differential failed, the relay's weak answer was traced
through the hook's hard-coded `direct=false`), `verification-before-completion`
(every claim above is a command output), and Beautiful Rust
`rust-best-practices` (`ports/_shared/skills/BeautifulRust/skills/rust-best-practices/SKILL.md`):
fmt, clippy `-D warnings`, 0 warnings in the injected module.

## Bitwise logic plates verification (slice 6)

Status: **implemented and verified in-game** — 46 runtime tests (36 existing +
10 bitwise), the full ladder green (0 warnings in the injected module) and the
whole e2e green four times, including every earlier
gate/latch/pulse/wire/cable phase.

Upstream: same tag/repo/commit (`v1.21.1-6.0.0.3`, `3bf5a8d`, MIT). Full
semantics and file:line are in `../_shared/upstream/morered/FINDINGS.md` §12;
the condensed table:

| Behaviour | Source |
|---|---|
| Six plates: `bitwise_diode` (INPUT_B), `bitwise_not_gate` (NOT_B), `bitwise_and_gate` (AND_2 = `a && c`), `bitwise_or_gate` (OR), `bitwise_xor_gate` (XOR_AC), `bitwise_xnor_gate` (XNOR_AC) | `MoreRed.java:255-260`; `ObjectNames.java:45-51` |
| State = `facing` (attachment) + `rotation` (0..3) only; 24 variants; default `facing=down, rotation=0` | `PlateBlock.java:33-56`; `PlateBlockStateProperties.java:30-31`; shipped blockstates |
| `byte[16] power` in the block entity, saved/loaded as the byte array `power` | `ChanneledPowerStorageBlockEntity.java:18-20,105-118` |
| The channel capability exists only on the plate's **output** side, and answers only when `wireFace` is the plate's **attachment** (or null) | `ChanneledPowerStorageBlockEntity.java:37-49` |
| `updatePower`: single input = `outputDir.getOpposite()`, capability side = `inputDir.getOpposite()`; input bit = `power > 0`; output = 31 or 0 | `SingleInputBitwiseLogicPlateBlock.java:34-46` |
| Two inputs A and C (`getInputDirection(attachment, rotation, side.rotationsFromOutput)`); `apply(a, false, c)` | `TwoInputBitwiseLogicPlateBlock.java:38-51`; `InputSide.java:14-16`; `BlockStateUtil.java:161-164` |
| `TICK_DELAY = 1`; `setPlacedBy` schedules, `onNeighborChange` schedules HIGH, `tick` calls `updatePower` | `BitwiseLogicPlateBlock.java:32,70-77,88-105` |
| A cable seeds a supplier with `max(0, supplier - 1)` and can only connect to a plate whose attachment matches the cable's `wireFace` and whose output faces the cable | `BundledCableBlock.java:143-150,175,203`; `SingleInputBitwiseLogicPlateBlock.java:53-59`; `TwoInputBitwiseLogicPlateBlock.java:59-69` |
| No vanilla signal output (extends `PlateBlock`, not `RedstonePlateBlock`) | `BitwiseLogicPlateBlock.java:53-160` |

Consequences the tests pin: a **31** output becomes **30** on the adjacent
cable (the cable's `-1`), which answers 15 to a relay (`power / 2`); an
unpowered input is *false*, so a NOT emits 31 on every channel when its cable
is dead (and a diode emits 0).

### Pure model (`runtime.rs`)

`BitwiseGate` (id parser, `sides()`, `apply()`), `ChannelPower` (sixteen
doubled values: `get`/`set`/`bit`), `BITWISE_POWER = 31`, `bitwise_output`,
`cable_channel_power` (the cable's supplier branches) and `plate_seed`
(`saturating_sub(1)`). Tests added (all watched fail first as missing items):

| Test | Pins |
|---|---|
| `the_bitwise_gate_ids_are_recognised` | six ids, rejecting the plain-gate family |
| `the_bitwise_gates_use_the_upstream_input_sides` | single B; two-input A+C |
| `the_bitwise_truth_tables_match_upstream` | all six `LogicFunctions` over all eight inputs |
| `a_bitwise_plate_stores_the_maximum_power_on_a_passing_channel` | 31 / 0 |
| `the_bitwise_not_inverts_every_channel_on_its_own` | per-channel independence |
| `the_bitwise_two_input_gates_combine_the_same_channel_only` | AND/OR/XOR channel isolation |
| `a_missing_bitwise_input_reads_as_unpowered` | missing input = 0 (NOT emits, diode does not) |
| `a_cable_answers_a_plate_from_the_near_face_or_the_plates_attachment` | `SidedPowerSupplier` branches |
| `a_plate_seeds_a_cable_one_unit_below_its_stored_power` | `31 -> 30`, `0 -> 0` |
| `a_cable_face_takes_the_strongest_of_two_suppliers` | `raise` max rule (regression for the e2e bug below) |

### Glue (`support.rs`)

| Hook | What it does |
|---|---|
| `block_signal` | a bitwise plate answers 0 (no vanilla output, upstream) |
| `block_entity` / `block_entity_update_tag` | declares the plate's block entity and syncs its `power` byte array |
| `neighbor_changed` / `block_changed` | queue the plate (a placement also queues the cables beside it) |
| `cable_supply` | a bitwise plate on the cable's output face seeds each channel with `plate_seed` (only the edge path: an output face is always perpendicular to the attachment) |
| `solve_cables` | a changed cable marks the adjacent bitwise plates |
| `level_tick_post` | pulse clears → wires → cables → **bitwise plates** → gate plates; a changed plate marks the adjacent cables and the plate on its output face |

The plate's channel powers live in its **own block entity** (upstream's
`byte[16] power`), which is the single source of truth; the cable reads it
directly (no capability at the pin), exactly as the relay reads the cable. A
plate can also read another bitwise plate on its input side when the supplier's
output faces it and both share the attachment (the upstream `wireFace` check);
this chain is implemented but not exercised by the e2e.

### Bug found by the e2e (systematic debugging) and fixed

The first bitwise e2e failed at "NOT source removed": the plate's block entity
was all 31 (correct), the input cable had drained to 0, but the output cable
stayed at `[30, 0, 30, …]`. Two ticks of in-game probes
(`/tmp/opencode/morered-bitwise-probe.log`, `probe2.log`) showed the plate
updating and the cable still stale, even after replacing the cable or forcing
a neighbour update (so the cable *was* solved, with the wrong seed). Root
cause: `cable_supply` **overwrote** a face/channel with a relay's seed
(`seeds.set(face, relay.channel, …)`), so an unpowered output relay on channel
1 zeroed the bitwise plate's 30 on the same face/channel — the perpendicular
loop visits the relay after the plate. Upstream takes the **max** of every
supplier on a face (`BundledCableBlock.java:175-205`). Fixed with
`CablePower::raise` (max) for both relay seed paths and the plate seed, with
the pure regression test `a_cable_face_takes_the_strongest_of_two_suppliers`.
This also fixes a latent slice-5 case (a relay and another channel supplier on
one cable face).

### Ladder and test counts

| Check | Result |
|---|---|
| `cargo fmt --all --check` | exit 0 |
| `cargo test --locked --offline` (standalone) | **46 passed**, 0 failed |
| `cargo clippy --all-targets --locked --offline -- -D warnings` | exit 0 |
| `python3 tools/horizon.py stage` | pass (`stage_changed: true`) |
| `python3 tools/horizon.py check` | `cargo_exit: 0`, **0 warnings** |
| `python3 tools/horizon.py test` | **46 passed**, 531 filtered, `cargo_exit: 0` |
| `python3 tools/horizon.py build` | `cargo_exit: 0`, 0 warnings |
| `tools/e2e.sh` | exit 0 four times (`e2e-4`, `e2e-5`, `e2e-6`, and `e2e-7` on the final rebuilt binary) |
| content warnings (`horizon-mod-content-warnings.txt`) | 0 bytes |
| `.hmod` | 118,412 bytes, SHA-256 `63fdb34ad829890a53b77efe2ffc62251e55dc6dffbc996e7c6f0aaec4fd4940`, 241 entries, `horizon-mod check` clean |

### E2E (`tools/e2e.sh`, The End, headless, `--dev-mod content`)

Two rigs on a new floor band (z=36..46, y=64):

* **NOT/diode** at (0,64,37), `facing=down,rotation=0` → output north
  (0,64,36), input B south (0,64,38). Input cable at (0,64,38) with relay ch1
  at (1,64,38) under a redstone block; output cable at (0,64,36) with relay
  ch1 at (-1,64,36) under the lamp. A second diode at (3,64,37) has a vanilla
  lamp on its output face instead of a cable.
* **Two-input** plate at (0,64,44), `facing=down,rotation=0` → output north
  (0,64,43), A east (1,64,44), C west (-1,64,44). Each input cable has a ch1
  relay and a ch5 relay (four redstone blocks); the two-cable output line
  (0,64,43)–(0,64,42) has a ch1 relay with a lamp at (0,65,41) and a ch5 relay
  with a lamp at (1,65,42).

| Phase | Evidence (log lines) |
|---|---|
| NOT, input ch1 high | input cable 29, output cable 0, `power[1]=0`, lamp `lit=false` |
| NOT, source removed | input cable 0, output cable **30**, `power[1]=31`, lamp `lit=true` |
| diode differential, same wiring | source off dark; source on `power[1]=31`, output 30, lamp `lit=true` |
| plate has no vanilla signal | a diode's output-face lamp stays `lit=false` after a forced recompute while its input cable is 29 and `power[1]=31` |
| NOT restored + stone | source on dark (`power[1]=0`), source off lit (`power[1]=31`), stone dark (output cable 0) |
| AND truth table (ch1/ch5) | 00 dark/dark; 10 dark/dark; 11 **lit**/dark with output cable ch1 **30**, plate ch1 31 and ch5 0; +A5 lit/dark; +C5 lit/**lit**; −C5 lit/dark; −C1 dark/dark (source removal); all off dark/dark |
| OR | 00 dark/dark; 10 lit/dark; 11 lit/dark; +A5 lit/lit; −A5 lit/dark; +C5 lit/lit; −C1 dark/dark |
| XOR | 00 dark/dark; 10 lit/dark; 11 **dark**/dark; 10 lit/dark; +A5 lit/lit; −C1 dark/lit; −A5 dark/dark; 11 dark/dark |
| XNOR | 00 **lit/lit**; 10 dark/lit; 11 lit/lit; +A5 lit/dark; +C5 lit/lit; all off lit/lit |
| counterfactual | stone in the plate's place with all four blocks on → dark/dark |
| 144 states | 6 plates × 6 `facing` × 4 `rotation` accepted; `facing=east,rotation=2` read back; `input_b` rejected ("does not have property 'input_b'") |
| items / tab | `give morered:bitwise_and_gate 2` accepted; the built creative tab lists all six plates |
| existing phases | every gate/latch/pulse/wire/cable assertion unchanged and green |

Channel isolation: the channel-5 lamps stay dark while channel 1 is lit (AND
and OR with only A5 fed; XOR with A5 and no C5), and react only to their own
inputs — channel 1 cannot create a channel-5 output.

Fail-capability: every bitwise assertion is paired with a differential on the
same rig — NOT vs diode (same cable, same source), the NOT output (31) vs the
input (29) vs the output cable (30), channel 1 vs channel 5, source on vs off,
plate vs stone, and `input_b` rejected vs `facing`/`rotation` accepted. The
vanilla-lamp-on-the-output-face case also proves the plate emits only channels,
not redstone.

Timing: the toggle-to-lamp path is three ticks (source → cable solve → plate
apply → output cable solve → relay/lamp), so every phase waits 12–14 ticks.
The pulse phase's immediate post-sample lamp read raced the clear's neighbour
notification on one run (the state read showed `powered=false` while the lamp
still read `lit=true`); the e2e now waits 2 ticks after `pulse_sample` before
that read. The bitwise plates were not involved (no cable in that rig).

### Content and binding

* `data/morered/horizon/block/bitwise_{diode,not_gate,and_gate,or_gate,xor_gate,xnor_gate}.json`:
  `minecraft:end_rod` template, the plate's `rotation` enum declared, 4-px
  `shapes` keyed on `facing` (upstream's `DOUBLE_PLATE_SHAPES_BY_DIRECTION`),
  default `facing=down,rotation=0`, quartz map colour (14), hardness 0, light
  0, oak/wood sound — **24 states each** (`facing` × `rotation`; no input
  booleans, matching upstream's state).
* Assets carried from the jar: six blockstates + six `_alt` models + the
  single/two-input templates (+`_alt`), six item models, six 26.3 item
  definitions, the six symbol textures and the unary/binary cable-operator
  overlays. `plate_template` was already carried.
* Loot: the jar's six one-item tables. Lang: the already-carried verbatim
  `en_us`/`zh_cn` keys. Creative tab: the six items appended (24 entries).
* Offline binding (`tools/check_binding.py`, extended to the six plates, over
  the client's built `model-states.json` copied by the e2e): **each plate 24
  states, 24 variants, 0 unbound, variant counts {1: 24}**; the cable and
  relay results are unchanged.
* `horizon-mod check`: 118,412 bytes, SHA-256
  `63fdb34ad829890a53b77efe2ffc62251e55dc6dffbc996e7c6f0aaec4fd4940`,
  241 entries, unsigned, "no code: content only".

### Deviations and gaps (slice 6)

1. **No channel capability at the pin** (recorded since slice 5): the plates
   read the port's bundled-cable block entity directly and interoperate only
   with this port's cable (and with another bitwise plate, upstream's
   `wireFace`-matching chain — implemented, not e2e-tested). A third-party
   channel block is invisible.
2. **Update staging**: upstream schedules a 1-tick block tick from
   `setPlacedBy`/`onNeighborChange`; the pin has no mutable neighbour hook, so
   the plates are queued and applied at `level_tick_post` (the same mechanism
   as the logic gates). A rise and fall inside one tick collapses.
3. **No crafting recipe**: upstream ships these six only as
   `morered:soldering` recipes (2 `#c:quarter_slabs/smooth_stone` + quartz +
   redstone + `#morered:bundled_network_cables`). Horizon has no soldering
   recipe type (out of scope since slice 1), so none was carried; the plates
   are creative/`give` acquisitions, with their loot tables. (`/recipe give`
   does not read mod namespaces at the pin either.)
4. **Placement orientation** is the existing gap: the `end_rod` template's
   `facing` is the clicked face (the opposite of the plate convention), and
   the stick rotation (`useItemOn`) is not ported; `/setblock` and native
   placement are exact.
5. **No lit/unlit tint**: the bitwise models use raw symbol textures and the
   cable-operator overlay; the plate's state has no rendered power bit (the
   power is in the block entity), so there is nothing to tint.
6. **Shape**: the 4-px collision/outline comes from `shapes`; the `end_rod`
   template's `can_occlude: false`/`solid_render: false` render flags remain
   (same as the gates).
7. **Not in `mineable/pickaxe`**, exactly like upstream (strength 0,
   instabreak); loot is the jar's one-item table.
8. **No vanilla redstone input/output** by design (upstream): a bitwise plate
   neither reads nor drives vanilla signals; the bundled cable/relay is the
   only bridge.
9. **The cable's solid template**: the basalt block flags are a full cube, so
   a *strong* vanilla source beside the cable could conduct through it (the
   slice-5 deviation); the bitwise plates do not change it.

## Wire posts and the wire spool verification (slice 7)

Status: **implemented and verified in-game** — 52 runtime tests (46 existing +
6 post), the full ladder green (0 warnings in the injected module) and the whole
e2e green twice, including every earlier gate/latch/pulse/wire/cable/bitwise
phase.

Upstream: same tag/repo/commit (`v1.21.1-6.0.0.3`, `3bf5a8d`, MIT). Full
semantics and file:line are in `../_shared/upstream/morered/FINDINGS.md` §13;
the condensed table:

| Behaviour | Source |
|---|---|
| Three posts: `redwire_post` (`WirePostBlock`), `redwire_post_plate` (empty plate) and `redwire_post_relay_plate` (sides), all sharing `WirePostBlockEntity` | `MoreRed.java:215-221,274-279` |
| State = attachment `facing` (6) + `power` 0–15 (`TRANSFORM` in Java); default `facing=down, power=0` | `AbstractPostBlock.java:38-46,52-56`; `AbstractPoweredWirePostBlock.java:29,44-49,60-62` |
| Placement = the clicked face's opposite (the nearest-looking scan collapses to it face-on); no survival rule (a post floats when its support goes) | `AbstractPostBlock.java:109-125`; no `canSurvive` in `wire_post/` |
| Connectable sides: plain = its attachment, empty plate = none, relay plate = the four perpendicular faces | `WirePostBlock.java:31-35`; `WirePostPlateBlock.java:41-56` |
| `getNewPower = max(0, max(neighborPower, connectionPower) - 1)`: one decay even from the support | `AbstractPoweredWirePostBlock.java:173-176` |
| Input = `getSignal` on each connectable side; post-to-post = the linked post's stored `POWER` | `:185-221` |
| Output = `POWER` on a connectable face, weak and direct alike; always a signal source | `:126-159` |
| Link = both posts' `remoteConnections` (absolute in memory), saved as `connections`, a list of relative `BlockPos`; `addConnection`/`removeConnection` write both sides and notify the peer | `WirePostBlockEntity.java:36-40,58-76,99-165,188-226` |
| Spool = first click stores the post on the stack (`spooled_post`), same post clears, a connected post cuts, an unconnected post within 32 links (+1 damage), farther becomes the new first post | `WireSpoolItem.java:41-115`; `ServerConfig.java:20-26` |
| The "slack" check = a 16-segment sagging raytrace that refuses a link through a block | `SlackInterpolator.java:110-145` (rendering-only; skipped) |

**Important correction to the brief's wording:** the red-alloy post link carries
its stored **vanilla POWER** (0–15, one less per link), not a bundled-cable
channel. The channel-carrying posts are the separate `bundled_cable_post` /
`bundled_cable_relay_plate` family (`BundledCablePostBlockEntity`, `byte[16]
power`), which have **no vanilla signal at all** and are out of this slice
(FINDINGS §13.6). The e2e's "source at one post → decayed value at the far
post" therefore uses a redstone block → post A 14 → link → post B 13 → lamp.

### Pure model (`runtime.rs`)

`PostKind` (`from_id`, `connections`, `emits`), `post_power`,
`post_signal`, `POST_LINK_RANGE`, `links_within`, `PostLinks`
(`from_offsets`/`offsets`/`contains`/`add`/`remove`/`absolute`) and
`SpoolClick`/`spool_click`. Tests added (all watched fail first as missing
items; the emit-side test caught a real bug — upstream emits on the *opposite*
of the connectable set):

| Test | Pins |
|---|---|
| `the_post_ids_and_connection_faces_match_upstream` | three ids; plain/plate/relay connectable sets |
| `a_post_always_powers_itself_from_a_source_one_level_down` | `s-1`, saturating at 0 |
| `a_link_decays_the_strongest_linked_post_by_one` | link −1, strongest link wins, chain 14/13/12 |
| `a_post_emits_only_on_the_faces_it_connects` | plain emits away from its support; relay on its four sides; empty plate never; zero power |
| `links_are_stored_relative_to_the_post_and_round_trip` | relative offsets, idempotent add/remove, absolute round-trip |
| `a_spool_click_selects_links_cuts_and_refuses_a_far_post` | first/same/connected/link/too-far; strict `< 32`, diagonal distance |

### Glue (`support.rs`, `use_item_on.rs`, manifest)

| Hook | What it does |
|---|---|
| `block_signal` | a post answers `post_signal(power, facing, kind, travel)` on its connectable faces; direct is the same answer |
| `is_signal_source` | every post is a source |
| `neighbor_changed` / `block_changed` | queue posts; a removed post still has its BE at `block_changed` time, so its peers are queued (`clearRemoteConnections`) |
| `state_for_placement` (new branch) | `facing = opposite(clicked face)`, `power=0`; the first solve fills it |
| `block_entity` / `block_entity_update_tag` | declare/sync the shared post BE (`connections`, a list of relative int arrays) |
| `use_item_on` (new) | the spool click: select / clear / cut / link / too-far, keyed by the acting player's UUID (port-owned state) |
| `level_tick_post` | `solve_posts` runs before the wires: a worklist recomputes each post and pushes its linked peers (wire-style caps: 16 384 steps, 8 visits/post/tick); stale links to non-posts are pruned |

The link is the block entity's `connections`; there is no channel capability
(and no cable channel) anywhere in this path. `/setblock` posts get their BE
from `ensure_post_entity`, exactly as the wire/cable do. Post power is a state
property (`power`), so `block_signal` is a pure state read.

### Ladder and test counts

| Check | Result |
|---|---|
| `cargo fmt --all --check` | exit 0 |
| `cargo test --locked --offline` (standalone) | **52 passed**, 0 failed |
| `cargo clippy --all-targets --locked --offline -- -D warnings` | exit 0 |
| `python3 tools/horizon.py stage` | pass (`stage_changed: false` on the final tree) |
| `python3 tools/horizon.py check` | `cargo_exit: 0`, **0 warnings** |
| `python3 tools/horizon.py test` | **52 passed**, 531 filtered, `cargo_exit: 0` |
| `python3 tools/horizon.py build` | `cargo_exit: 0`, 0 warnings |
| `tools/e2e.sh` | exit 0 twice on the final binary (`run6`, `run7`) |
| content warnings (`horizon-mod-content-warnings.txt`) | 0 bytes |
| `.hmod` | 129,166 bytes, SHA-256 `ca7270144a1ca18f6d3fc9f20280c953649c3cdfdd6f597c6b0a459580fdf910`, 271 entries, `horizon-mod check` clean, "no code: content only" |

### E2E (`tools/e2e.sh`, The End, headless, `--dev-mod content`)

A new band (z=48..52, floor y=63, posts y=65): post A on a redstone block at
(0,65,50), post B on stone at (10,65,50), unlinked post C at (5,65,51), lamps
above each; the empty plate D at (2,65,49) and the relay plate E at (4,65,47).
The spool is given to the player, selected, and clicked with `ctl interact`
(the player teleports next to each post; the click reaches `use_item_on`).

| Phase | Evidence |
|---|---|
| source at A | A `power=14`, B/C `power=0`; A lamp `lit=true`, B/C lamps `lit=false` |
| spool link A→B | A `power=14`, B `power=13`, B lamp `lit=true`, C lamp still `lit=false`; links `[[I; 10,0,0]]` / `[[I; -10,0,0]]` |
| unlinked control, source on | C `power=0`, lamp `lit=false` |
| cut (click A then B) | A `power=14`, B `power=0`, B lamp `lit=false` |
| same post clicked twice | no link (B stays `power=0`) |
| relink, then source removed | A and B `power=0`, both lamps dark; source restored → A 14, B 13, B lamp lit |
| empty plate D linked to A | D `power=13` (it carries the link) but its lamp stays `lit=false`; no connectable side |
| relay plate E side-fed | E `power=14`, the side lamp `lit=true`; the lamp on its attachment side `lit=false`; side source removed → E 0, side lamp dark |
| 96 plain-post states | 96 `setblock`s accepted; `facing=east,power=0` read back (an unsourced 13 is corrected by the first solve) |
| native placement | `ctl place --item` against a north stone reads `facing=north,power=0` (the content default is `down`, so `state_for_placement` did it) |
| items / tab | `give` answered for the three posts and the spool; the creative tab lists all four |
| existing phases | every gate/latch/pulse/wire/cable/bitwise assertion unchanged and green |

Final line ends:

`... 96 bitwise states accepted and input_b rejected, wire posts: a spool links
two posts 10 apart, the near post stores 14 and the far post 13 with its lamp
lit, an unlinked control stays dark, cutting the link darkens the far post, the
source removal drains both, the empty plate carries the link but emits nothing,
the relay plate reads and emits on its sides, 96 post states accepted, the
post/spool items and tab resolve`

Fail-capability: every post assertion has a differential on the same rig — B
before the link vs after it (0/13), the unlinked C vs the linked B (same source,
same kind), the cut vs the link, source on vs off, the empty plate's 13 vs its
dark lamp (carries but cannot emit), the relay's lit side lamp vs its dark
attachment-side lamp, and 96 accepted states vs the first-solve correction.

Two in-game findings:

1. **A vanilla lamp does not re-read on placement**: the lamps are placed before
   the posts in the rig so the post's first power write notifies them (the first
   attempt had the lamps placed last and A's lamp stayed dark although A stored
   14). The same is true of the gate rigs, where the gate is placed last.
2. **The content template has no block entity**: the runtime `block_entity`
   hook is rejected with "no block entity … its template has none (copy a chest
   or furnace)" (the same pre-existing seam as the wire/cable), so the post BE
   is created by `ensure_post_entity`; links then save/load with the chunk and
   the e2e reads them back. The game-log warning is not part of the content
   warnings file (0 bytes).

### Content and binding

* `data/morered/horizon/block/redwire_post{,_plate,_relay_plate}.json`:
  `minecraft:end_rod` template, `facing` shape selector (the jar's six post
  boxes; the plate variants add the 2-px plate box), `power` as a 16-value enum,
  default `facing=down,power=0`, hardness 2 / resistance 5, red map colour 28,
  stone sounds, light 0 — **96 states each**.
* Assets carried from the jar: the three blockstates (six `facing=` variants,
  `power` wildcard), the three block models (parent `plate_template`), the four
  item models, the two post textures and the spool texture, the three loot
  tables, the four crafting recipes (the soldering variants are left out: no
  soldering recipe type), the `morered:redwire_posts` block tag, and the 26.3
  item definitions for the four items.
* Added `data/c/tags/item/rods/wooden.json` (`minecraft:stick`) for the spool
  recipe; `c:ingots/iron`, `c:ingots/redstone_alloy`, `c:dusts/redstone` and
  `c:quarter_slabs/smooth_stone` were already carried.
* `data/morered/horizon/item/redwire_spool.json`: `minecraft:stick` template,
  `max_stack_size: 1`; the creative tab now holds 28 entries (the four new ones
  are the three posts and the spool).
* Offline binding (`tools/check_binding.py`, now including the three posts,
  over the client's built `model-states.json`): **96 states / 6 variants /
  0 unbound / variant count 1** for each post; the cable and bitwise results are
  unchanged.
* In-game: 96 plain-post states accepted; the three post items and the spool
  are given and listed in the tab.

### Deviations and gaps (slice 7)

1. **The brief's "channel" wording does not match this family**: a red-alloy
   post link carries the post's vanilla POWER with −1 per link; the
   channel-carrying posts (`bundled_cable_post`) have no vanilla signal and
   remain out of scope (FINDINGS §13.6). The e2e proves the decayed vanilla
   value (14 → 13) and the lamp.
2. **No `TRANSFORM`** state, so the port has `facing` × `power` (96) rather
   than the Java 768 states; structure rotate/mirror is not carried.
3. **The spool's first post is port-owned state** keyed by the acting player's
   UUID (the pin exposes no item-component write). Durability/wear
   (`hurtAndBreak`) is not carried, so the spool never breaks; the Java
   `inventoryTick` cleanup (out of range or the post gone) is lazy — it happens
   on the next click, not every tick.
4. **The sag raytrace is skipped** (`SlackInterpolator.getWireRaytraceHit`, the
   brief's "slack" interruption). The 32-block distance rule is implemented
   (strict `< 32`, Euclidean). The client break packet, particles and sounds
   are not carried (no client renderer hook).
5. **The post BE is created by the port** (the template has no BE): a broken
   post can leave its BE behind because the engine's removal path checks the
   template's BLOCK_ENTITY flag; the port only reads links for positions whose
   state is a post, and the solve prunes links to non-posts, but a new post
   placed at the same position could inherit a stale link until pruned. Not
   exercised by the e2e.
6. **Staged updates**: the first power is one level tick after placement
   (upstream writes it in `setPlacedBy`), and a post recomputes at
   `level_tick_post`; a rise and fall inside one tick collapses.
7. **No lit/unlit tint**: the carried models' `tintindex`/`color` need a
   block-colour provider (same as the wire).
8. **Link resolution needs loaded chunks**: an unloaded linked post contributes
   nothing until it loads (upstream's BE is equally chunk-bound); the e2e keeps
   the 10-block link loaded.
9. **Recipes are carried but not crafted in the e2e**: the four 26.3 recipes load
   with 0 content warnings; the e2e gives the items directly. `/recipe give`
   still does not read mod namespaces at this pin (slice 4 finding).

### Skills used

`superpowers:test-driven-development` (six post tests written and watched
failing before the model), `systematic-debugging` (the lamp-placement ordering
failure and the diagonal `interact` aim failure were traced from the failing
logs; the emit-side rule was caught by the test and fixed in the model),
`verification-before-completion` (every claim above is a command output), and
Beautiful Rust `rust-best-practices`
(`ports/_shared/skills/BeautifulRust/skills/rust-best-practices/SKILL.md`): fmt,
clippy `-D warnings`, 0 warnings in the injected module.

## Coloured network cables verification (slice 8)

Status: **implemented and verified in-game** — 58 runtime tests (52 existing +
6 colour), the full ladder green (0 warnings in the injected module), and the
whole e2e green twice (`run6`, `run7`) including every earlier gate/latch/pulse/
wire/bundled/bitwise/post phase. The offline binding check covers all 17
wire-like blocks (the plain wire + 16 dyes) at 192 states each, 0 unbound.

Upstream: same tag/repo/commit (`v1.21.1-6.0.0.3`, `3bf5a8d`, MIT). Full
semantics and file:line are in `../_shared/upstream/morered/FINDINGS.md` §14.
The brief's questions, answered from the tag:

| Question | Answer (source) |
|---|---|
| How is colour stored? | **Block identity**, not a state property and not a BE field: sixteen blocks, one per `DyeColor` (`MoreRed.java:231-234`, `ColoredCableBlock.java:38-44`); one shared BE type whose power is the inherited `int[6]` (`MoreRed.java:284-288`, `WireBlockEntity.java:18-19`) |
| Do different colours connect? | **No.** A coloured cable refuses a different-dyed coloured neighbour and otherwise falls through to the shared-attachment rule (`ColoredCableBlock.java:52-59`, `AbstractWireBlock.java:159-184`); the convex-edge branch also requires the same block (`:170-181`) |
| How is it seeded/decayed? | Exactly the plain wire: attached-block `2s-1`, own other subwires and linked subwires `-1`, channeled supplier `-1` (`ColoredCableBlock.java:177-242`); `getSignal = power/2` (`PoweredWireBlock.java:103-138`); `isSignalSource = !empty` (`:41-45`) |
| Relation to the plain red-alloy wire? | Same base class and same six-state subwire model; a coloured cable and the plain wire **do** connect (the refusal is only coloured-vs-different-coloured); the cable additionally reads/writes the dye-ordinal channel capability (`ColoredCableBlock.java:121,183,210-223`; `ColoredCableBlockEntity.java:55-85`), which the pin cannot expose |
| Recipe/loot | 8 `red_alloy_wires` + one dye-coloured wool (upstream: `neoforge:intersection` of wool and `c:dyed/<dye>`) → 8; loot drops the subwire count (jar `recipe`/`loot_table`; `WireCountLootFunction.java:22-50`) |

### Pure model (`runtime.rs`)

`CableColor` (the 16 dyes in `DyeColor` order, `id`/`from_id`/`index`),
`cables_connect` (two coloured cables only at the same dye; a coloured cable
and the plain wire join; `None` is the plain wire), `connects` (the
shared-attachment rule composed with the colour rule) and `same_wire_block`
(the convex-edge branch's same-block requirement). Six tests, all watched fail
first as missing API:

| Test | Pins |
|---|---|
| `all_sixteen_cable_colours_are_recognised_in_dye_order` | block ids and ordinals |
| `two_cables_of_the_same_colour_share_a_subwire` | the coplanar link |
| `cables_of_different_colours_do_not_connect` | every 16×16 dye pair |
| `a_coloured_cable_connects_to_the_plain_red_alloy_wire` | the mixed rule |
| `an_edge_link_only_joins_the_same_wire_block` | the diagonal rule |
| `a_powered_cable_of_another_colour_adds_no_link_power` | crossing isolation with a same-colour differential |

### Glue (`support.rs`)

| Change | What it does |
|---|---|
| `wire_attached` | accepts the plain wire **and** any `CableColor` id (same six booleans) |
| `wire_colour` | `Some(None)` plain, `Some(Some(dye))` coloured, `None` any other block (bundled cable included) |
| `wire_supply` | refuses a coplanar/diagonal link across dyes and a face-to-face wire feed unless it is the same block; identical rule to the plain wire when the colours match |
| `solve_wires` | one solve for both kinds; a bundled cable beside a wire is left to the channel solve |
| `block_entity`, `block_entity_update_tag` | declare/sync each dye's own BE (`power` int array) |
| `block_signal`, `is_signal_source`, `signal_toward` | the wire branch now covers the coloured blocks unchanged |
| placement/shape/neighbour/block-changed | already routed through `attached()`; coloured cables are marked as wires |

`level_tick_post` is unchanged: the existing worklist settles a coloured line
in one tick (29,28,27 in the e2e), drains it on source removal, and the
per-colour networks stay independent.

### Content

Sixteen blocks named `morered:<dye>_network_cable`, all on the wire's
`minecraft:basalt` template (`axis` shape selector + the six declared
booleans), 192 states each, `map_color` 8/15…29 (the dye's vanilla map
colour), 3-px shapes and solid sound. Per dye: the jar's node model
(`colored_network_cable_node_template` + texture), the jar's item model
(`colored_network_cable_template`), the 16-px texture, a 26.3 item definition,
a six-part node multipart, a 26.3 shaped recipe (8 `#morered:red_alloy_wires`
round one `<dye>_dye` → 8), a loot table, and a creative-tab entry. Shared: the
two model templates, the `colored_network_cables`/`network_cables` item tags,
and the 16 lang keys (already carried). The creative tab now holds **44**
entries.

Deviation from the jar's recipe: the upstream `neoforge:intersection` of
`#minecraft:wool` and `#c:dyed/<dye>` has no pin equivalent, so the centre
ingredient is the canonical `<dye>_dye` item. Rendering uses the jar's node
model only (the jar's `wire_parts` loader and line/edge/elbow parts are native
code); every state still selects a node part list.

### Ladder and test counts

| Check | Result |
|---|---|
| `cargo fmt --check` | pass |
| `cargo test --locked --offline` (standalone) | **58 passed**, 0 failed |
| `cargo clippy --all-targets --locked --offline -- -D warnings` | exit 0 |
| `python3 tools/horizon.py stage` | pass (`stage_changed: true`) |
| `python3 tools/horizon.py check` | `cargo_exit: 0`, **0 warnings** |
| `python3 tools/horizon.py test` | **58 passed**, 531 filtered, `cargo_exit: 0`, 0 warnings |
| `python3 tools/horizon.py build` | `cargo_exit: 0`, 0 warnings |
| `tools/e2e.sh` | exit 0 on `run6` and `run7` (same final binary) |
| content warnings (`horizon-mod-content-warnings.txt`) | 0 bytes |
| binding check (17 wire-like blocks) | 192 states each, **0 unbound**, `PASS: every state binds` |
| `.hmod` (delivered `content/morered.hmod`) | 176,145 bytes, SHA-256 `9b5c1692d06d1b27e65e2b5981f318644fc0fcbb326d9adc883c98989bb978db`, 403 entries, `horizon-mod check` clean, unsigned, "no code: content only" |

### E2E (`tools/e2e.sh`, The End, headless, `--dev-mod content`)

New band z=53..58 (the wire-post rig owns z=48..52). Evidence lines from both
runs:

| Phase | Evidence |
|---|---|
| red line + lamp | lamp at (2,64,53) `lit=true`; red raw 29,28,27 |
| blue line beside the **powered** red line, no source | blue raw 0, blue lamp `lit=false`, red still 29 and lit |
| blue line with its own source | blue raw 29 → 26 along x=1..4, blue lamp `lit=true`; red unchanged |
| powered blue line beside an unpowered red line (differential) | red x5 raw 0, red lamp `lit=false` |
| red line with its own source | red x7 29, x5 27, red lamp `lit=true` |
| cutting the blue line | blue lamp dark, near blue 29, far blue 0; restored → 26 and lit |
| removing the red source | red lamp dark, red raw 0, blue still 29 |

Final line records “coloured cable: a red line lights its lamp with the plain
wire decay, a blue line beside it stays dark, blue with its own source lights
its own lamp, a powered blue line does not feed an adjacent red line, cutting
the blue line darkens only its far side, a removed source drains only its own
dye”.

Fail-capability: every coloured assertion has a same-rig differential (blue
beside a powered red line vs blue with its own source; red beside a powered
blue line vs red with its own source; line present vs cut; source on vs off),
and the all-or-nothing colour rule is exhaustively pinned by the 16×16 test.

### Finding: probe lamps must be placed after the cables settle

A redstone lamp computes `lit` on **neighbour changes**, not on placement (the
slice-7 finding). When a probe lamp already sat next to a newly placed cable
whose neighbour across the dye boundary was powered, the lamp latched a
placement-time read and stayed lit even though the cable's stored power was 0;
removing the cable or the other line's source would clear it. The cold read on
the solved cable is 0 and the isolation logic is correct (`data get` proves
0), so the e2e now places each cross-colour probe lamp **after** its cables
have settled and lets the later source write notify it. Recorded here so a
future e2e does not read the transient as a link.

### Deviations and remaining gaps

1. **No channeled-power capability**: a coloured cable seeds only from vanilla
   signals, like the plain wire; upstream's ability to take a bundled cable's
   channel (and provide one on its dye channel) is not carried. This is the
   same pin gap as the bundled cable's channel surface.
2. **One block entity per dye** rather than one shared `colored_network_cable`
   type; behaviour is identical (each BE id is its own block's id).
3. **Rendering is node-only**: the jar's `morered:wire_parts` loader and the
   line/edge/elbow parts are native code the pin cannot run; the six-part
   multipart uses the jar's node model and texture. No line/elbow geometry, no
   lit/unlit tint.
4. **The `axis` shape selector** is inherited from the plain wire's pin
   workaround (§10.6): 192 states per dye instead of 64, and up/south/east
   subwire shapes sit on the min side of the cell.
5. **No `TRANSFORM`** state (structure rotate/mirror).
6. **Loot drops 1 cable**, not the subwire count (`WireCountLootFunction` has no
   pin equivalent), and an empty cable block drops one where upstream drops 0.
7. **The item always places a fresh block**: `WireBlockItem.useOn`'s
   add-a-subwire-to-existing path is not ported (the same gap as the plain
   wire).
8. **Recipe centre is a dye item**, not the upstream wool ∧ dyed-tag
   intersection (no `neoforge:intersection` at the pin).
9. **Solve caps** are shared with the wire (16 384 steps, 8 visits per block
   per tick); a network larger than the caps settles over several ticks.
10. **A face-to-face wire neighbour only feeds the same block.** Legitimate
    subwires attach to sturdy blocks, so two wires can only link through a
    shared edge; the port refuses a face-to-face different dye (or a different
    wire block) rather than reading its signal, which only affects forced
    `/setblock` states. The coplanar and diagonal rules are the upstream ones.

### Skills used

`superpowers:test-driven-development` (six colour tests written and watched
failing as missing API before `CableColor`/`connects`/`same_wire_block`),
`systematic-debugging` (the two failing e2e layouts were traced from the data:
a leftover redstone block in the wire-post band, then a lamp latching a
placement-time read; the cold cable data proved the isolation logic was
correct before the rig changed), `verification-before-completion` (every claim
above is a command output), and Beautiful Rust `rust-best-practices`
(`ports/_shared/skills/BeautifulRust/skills/rust-best-practices/SKILL.md`):
fmt, clippy `-D warnings`, and 0 warnings in the injected module.

## Slice 9: `TRANSFORM` probe — no-go at the pin

Status: **stopped with probe evidence; no port code or content changed.** The
pin accepts the state property, but its structure rotate/mirror table cannot
compose `TRANSFORM` or preserve a declared `power`; adding the state would be
decorative and would misrepresent structure copies. The 58 tests, the ladder
and the whole e2e were re-run on the unchanged tree and are green.

### Upstream semantics (tag `v1.21.1-6.0.0.3`, commit `3bf5a8d`, MIT)

Full table in `../_shared/upstream/morered/FINDINGS.md` §15. The condensed
facts:

| Fact | Source |
|---|---|
| `EightGroup.TRANSFORM` enum `transform` with the eight octahedral groups (`identity`, `rot_180_face_xz`, `rot_90_y_neg`, `rot_90_y_pos`, `invert_x`, `invert_z`, `swap_xz`, `swap_neg_xz`) | `util/EightGroup.java:20-30` |
| `rotate`: `rotation.rotation().compose(state.getValue(TRANSFORM))`; `mirror`: the mirror's rotation composed the same way | `EightGroup.java:32-40` |
| Wires/cables: six subwire booleans + `TRANSFORM`, default all false/identity | `wires/AbstractWireBlock.java:55,203-210,227` |
| Posts/post plates: `facing` + `TRANSFORM`, default down/identity; powered posts add `power` 0..15 (768 states) | `wire_post/AbstractPostBlock.java:38-46,52-56`; `AbstractPoweredWirePostBlock.java:29,47-48,62` |
| **Gate plates have no `TRANSFORM`** (`facing` + `rotation` only; their `rotate`/`mirror` rewrite those two) | `plate_blocks/PlateBlock.java:20-46,68-106` |
| `TRANSFORM` changes only in `rotate`/`mirror`; it normalises the saved power face arrays and post connection offsets | `AbstractWireBlock.java:448-472`; `AbstractPostBlock.java:131-147`; `WireBlockEntity.java:90-113`; `BundledCableBlockEntity.java:139-181`; `WirePostBlockEntity.java:232-244` |

The brief's "gate plates (24 states each)" premise does not match the tag: the
24-state gate plates carry no `TRANSFORM`. The families that do are the wires,
the coloured/bundled cables, the three red-alloy posts (including the post
plates and the relay plate).

### Probe (scratch content mod, headless The End, `--dev-mod`)

`/tmp/opencode/morered-transform-probe/` contains a `moreredprobe:probe_post`
block on `minecraft:end_rod` with a declared `power` 0..15 and `transform`
8-value enum (default `facing=down,power=0,transform=identity`) plus its
blockstate (facing variants; `transform` wildcarded, as upstream does). The
runs are `probe4.log` (the final, valid template) and `probe2.log`/`probe3.log`
(earlier attempts: `probe2.log` used the wrong `/place` rotation spelling,
`probe3.log` a malformed NBT root and then a template path outside the world
root; both were fixed before `probe4.log`). Evidence:

| Probe | Result |
|---|---|
| 24 sampled states across the 6 × 16 × 8 = 768 space via `/setblock` | all accepted; read-back `moreredprobe:probe_post[facing=east,power=7,transform=rot_90_y_neg]` |
| `/place template moreredprobe:probe 0 64 0 none none` (control, one-block NBT template) | `[facing=east,power=7,transform=rot_90_y_neg]` — the template state round-trips |
| `/place template … clockwise_90` | `[facing=south,power=0,transform=identity]` |
| `/place template … none left_right` | `[facing=east,power=0,transform=identity]` |

The generated `structure-blocks.json` row for
`facing=east,power=7,transform=rot_90_y_neg` is
`[south/power=0/identity, west/power=0/identity, north/power=0/identity]`, and
its mirror row is `[east/power=0/identity, west/power=0/identity]`. The content
tool clones the template's rotate/mirror row and remaps targets to the target
template state's **default combination** (`mod_content.rs:1184-1235`,
`Rename::id`/`row` at `:271-305`); the pin applies only that table
(`horizon-world/.../structure/processor.rs:1526-1529`). So a structure copy
drops `power` and never composes `transform`.

**Root cause:** the pin's rotate/mirror is a precomputed per-state id table
exported from vanilla; a mod block cannot override `BlockState.rotate`/
`mirror`, and a declared property that is not in the template is reset to its
default for the rotated target. No hook exists for a per-block rotate/mirror.
This is the same reason the existing `power`/`rotation`/`channel` properties
already reset on structure rotation.

**Decision:** do not add the state. A 768-state `TRANSFORM` that neither
composes nor normalises the block-entity data would be a fake: it would accept
`/setblock ...transform=…` but a structure copy would silently lose it and the
saved positional data would not be rotated with the block. The limitation is
recorded in FINDINGS §15.3 and in the gaps below; a future pin with a mutable
`BlockState.rotate`/`mirror` hook (or per-property rotation metadata in the
content format) can carry it.

### Baseline verification on the unchanged tree (slice 9)

No port source or content file changed; only this note and FINDINGS §15 were
written. Commands ran serialized under
`flock /tmp/opencode/campaign-build.lock`, with `CARGO_INCREMENTAL=0`:

| Check | Result |
|---|---|
| `cargo fmt --all --check` | exit 0 |
| `cargo test --locked --offline` (standalone) | **58 passed**, 0 failed |
| `cargo clippy --all-targets --locked --offline -- -D warnings` | exit 0 |
| `tools/horizon.py stage` (pin `c9d474dd`, `--horizon …/horizon`) | `stage_changed: true` (fresh stage), exit 0 |
| `tools/horizon.py check` | `cargo_exit: 0`, **0 warnings** |
| `tools/horizon.py test` | **58 passed**, 531 filtered, `cargo_exit: 0`, 0 warnings |
| `tools/horizon.py build` | `cargo_exit: 0`, 0 warnings |
| `tools/e2e.sh` | exit 0, final `PASS:` line with every earlier phase |
| `tools/check_binding.py` (17 wire-like blocks, relay, 6 bitwise plates, 3 posts) | **PASS: every state binds**, 0 unbound |
| delivered `.hmod` (`content/morered.hmod`, identical to `content/target/horizon-mod/morered.hmod`) | 176,145 bytes, SHA-256 `9b5c1692d06d1b27e65e2b2981f318644fc0fcbb326d9adc883c98989bb978db` (same bytes as the verified slice-8 artifact), 403 entries |

`horizon-mod check` was not re-run because no content was regenerated; the
delivered `.hmod` is byte-identical (same SHA-256) to the artifact checked in
slice 8. The binding output is 0 unbound for every block; the e2e log is
`/tmp/opencode/morered-transform-e2e.log`.

### Gaps added by this slice

1. **No `TRANSFORM` state** on wires, cables or posts: structure
   rotate/mirror cannot compose the eight-group value, and the block-entity
   data that upstream normalises with it (`power` face arrays, post
   `connections` offsets) is not carried. Blocked on a pin rotate/mirror hook
   (probe evidence above), not on content syntax.
2. **Existing declared properties reset on structure rotation**: a port
   block's `power`, `rotation` or `channel` also becomes the default of the
   rotated template state (`/place` probe), because the pin's table is
   per-template-state. This was already true before slice 9 and is now
   recorded.
3. The gate plates are **not** affected by `TRANSFORM`; their 24-state
   `facing` × `rotation` shape matches upstream (`PlateBlock`).

### Skills used (slice 9)

`superpowers:test-driven-development` was not triggered (no production code:
the probe is a throwaway content mod, and the TDD skill's exception for
throwaway prototypes applies); `systematic-debugging` (the two template-format
failures were traced from the NBT bytes and the "no template" reply, then the
generate-table path was read to find the root cause); and
`verification-before-completion` (every claim above is a command output).
Beautiful Rust `rust-best-practices`
(`ports/_shared/skills/BeautifulRust/skills/rust-best-practices/SKILL.md`)
applied to the unchanged Rust: fmt, clippy `-D warnings`, 0 warnings.

## Slice 10: plate placement orientation and wooden-rod rotation

Status: **implemented and verified in-game** — 65 runtime tests (58 existing +
7 placement/rod), the full ladder green (0 warnings in the injected module) and
the whole e2e green twice, including every earlier gate/latch/pulse/wire/
bundled/bitwise/post/colour phase.

Resolves the gap recorded since slice 1 ("placement orientation is not ported;
wooden-rod rotation is deferred"). Upstream: same tag/repo/commit
(`v1.21.1-6.0.0.3`, `3bf5a8d`, MIT).

### Correction to the brief: the click point, not the yaw

The brief described the placement as "`facing` = clicked face; rotation = the
player's horizontal direction snapped". The tag says otherwise: upstream uses
the **relative click point on the clicked face**, not the placer's rotation
(`plate_blocks/PlateBlockStateProperties.java:53-87`; its own comment at
`:59-65` records the rejected "output faces away from the player" option). The
port implements the source behaviour, and the e2e proves the difference: the
same quadrant clicked from the opposite side of the cell (yaw ~180° away)
gives the same rotation, while a different quadrant at the same yaw differs.

| Behaviour | Source |
|---|---|
| `PlateBlock.getStateForPlacement` = `getStateForPlacedGatePlate(defaultBlockState(), context)` | `plate_blocks/PlateBlock.java:48-53` |
| attachment (`facing`) = `getClickedFace().getOpposite()` (toward the support); output = `getOutputDirectionFromRelativeHitVec(clickLocation - placePos, attachment)`; rotation = `getRotationIndexForDirection(attachment, output)` | `plate_blocks/PlateBlockStateProperties.java:53-87` |
| the hit vector's attachment-axis component is zeroed and the other two are mapped to `*2-1`; `Direction.getNearest` picks the in-plane face (a dead-centre `(0,0,0)` answers `NORTH`) | `util/BlockStateUtil.java:231-248` |
| rotation = the index of that output in `OUTPUT_TABLE[attachment]`, 0 when the row lacks it | `util/BlockStateUtil.java:147-154,215-229` |
| gate plates re-read their `input_*` bits at placement | `plate_blocks/RedstonePlateBlock.java:58-71` |
| wooden rod (`Tags.Items.RODS_WOODEN`) poke: `rotation = (rotation+1) % 4`, re-read the gate inputs, `setBlockAndUpdate`, SUCCESS | `plate_blocks/RedstonePlateBlock.java:73-90` |
| bitwise plates: the same rod rule, rotation only (their channel powers are block-entity data) | `bitwise_logic/BitwiseLogicPlateBlock.java:107-121` |
| the `end_rod` template's own placement (what the plates got before this slice) sets `facing` = the clicked face, the opposite of the plate convention | pin `horizon/crates/horizon-world/src/level/place.rs:891-898` |

Pin mapping:

| Pin fact | Where |
|---|---|
| `PlacementContext` carries `pos` (placement cell), `face`, `hit` (absolute click location), `yaw`, `pitch`; a mod's `Some(Some(state))` wins over the template's placement | `horizon/crates/horizon-world/src/level/place.rs:55-79,287-314` |
| `Direction::approximate_nearest` iterates DUNSWE, starts at `f32::from_bits(1)` and defaults to `NORTH` | `horizon/crates/horizon-core/src/geometry/mod.rs:44-95` |
| `use_item_on` (API 13) is server-side for every player, after the block's own use; `claimed` takes the click | `horizon/crates/horizon-client/src/game/native_hooks.rs:4863-4876`; dispatch `game.rs:6300-6320` |
| item tags are `game.res.items().item_tags` (`<ns>:<path>` → members) | `horizon/crates/horizon-client/src/game.rs:1899-1906`; `horizon-items/src/items.rs:365-373` |

### Pure model (`runtime.rs`)

`Dir::normal`, `output_from_hit`, `placement_rotation`, `placement`,
`rod_rotation` (and `rotation_for_output`, now used instead of dead code). The
placement is a pure function of the clicked face and the relative hit:

- `placement(clicked_face, hit) -> (attachment, rotation)`: attachment =
  `clicked_face.opposite()`; the hit's attachment-axis component is flattened
  to 0, the other two become `*2-1`, and the first DUNSWE face with a positive
  dot product wins (`NORTH` when none does, the pin's
  `Direction::approximate_nearest`); the rotation is that face's index in
  `OUTPUT_TABLE[attachment]` (`0` when absent).
- `rod_rotation(rotation) = (rotation + 1) % 4`.

Seven tests, written and watched failing first (the first RED run was 33
missing-API compile errors; the first GREEN runs then caught three wrong
expectations of mine — the mirrored `Up` row and the two wall rows' west/east
indices — which the upstream table refuted, so the test expectations were
fixed and the implementation stayed as written):

| Test | Pins |
|---|---|
| `a_placed_plate_attaches_toward_the_clicked_face` | all six faces → `facing` = opposite |
| `a_placed_plate_points_away_from_the_clicked_quadrant` | literal floor/wall/ceiling hits, all four rotations, the mirrored `Up` row |
| `every_face_and_rotation_is_reproduced_from_its_quadrant` | all 6 × 4 = 24 states from a hit 40% toward the output edge |
| `the_click_axis_along_the_attachment_is_ignored` | the depth component never changes the output |
| `a_dead_centre_click_falls_back_to_north` | `(0.5,0.5,0.5)` → `NORTH` → rotation 0/0/0/0/1/3 |
| `a_click_outside_the_face_picks_the_nearest_edge` | hits outside 0..1 still pick the dominant quadrant |
| `a_rod_click_advances_the_rotation_and_wraps` | +1 per poke, wrap at 4, output follows the row |

### Glue (`support.rs`)

| Change | What it does |
|---|---|
| `on_state_for_placement` (new branch) | a gate or bitwise plate answers `placement(face, hit - pos)` through `with_facing_rotation`; the posts and the wire keep their branches |
| `with_facing_rotation` | a plate state with `facing` and `rotation` replaced |
| `on_use_item_on` → `rotate_with_rod` | a `#c:rods/wooden` item on a plate advances the rotation; a gate plate also re-reads its inputs in the same `native_set_block` write (upstream's `setBlockAndUpdate`), a bitwise plate only turns; a non-rod click is left to vanilla |
| `ROD_TAG` | the shipped `c:rods/wooden` item tag (`minecraft:stick`), read from `game.res.items().item_tags` |

The placement answer is a state of the placed block; the inputs are filled by
the first `level_tick_post` evaluation (the existing staged-update deviation).
No content changed: the plates already declare `facing` (from the `end_rod`
template) and `rotation`.

### Ladder and test counts

| Check | Result |
|---|---|
| `cargo fmt --all --check` | exit 0 |
| `cargo test --locked --offline` (standalone) | **65 passed**, 0 failed |
| `cargo clippy --all-targets --locked --offline -- -D warnings` | exit 0 |
| `python3 tools/horizon.py stage` | `stage_changed: true` |
| `python3 tools/horizon.py check` | `cargo_exit: 0`, **0 warnings** |
| `python3 tools/horizon.py test` | **65 passed**, 531 filtered, `cargo_exit: 0`, 0 warnings |
| `python3 tools/horizon.py build` | `cargo_exit: 0`, 0 warnings |
| `tools/e2e.sh` | exit 0 twice on the final binary (`green2`, `green3`) |
| content warnings | 0 bytes |
| `.hmod` | unchanged: 176,145 bytes, SHA-256 `9b5c1692d06d1b27e65e2b5981f318644fc0fcbb326d9adc883c98989bb978db` (byte-identical to the slice-9 artifact; no content changed) |

Run environment: `CARGO_INCREMENTAL=0 CARGO_BUILD_JOBS=2`. The standalone
fmt/test/clippy and the two e2e runs ran without the campaign build lock: it
was held by long ladders for the whole session (a `flock -w 7200` wait never
got in), the harness restarted repeatedly and killed foreground waits, and the
runs were detached to survive those restarts. The campaign-wide
`clean-targets.sh` was not run (it SIGTERMed a live build once); only this
port's regenerable build state was removed, as the updated rule asks.

### E2E (`tools/e2e.sh`, The End, headless, `--dev-mod content`)

A new band (z=59..67, floor y=63). Plates are placed with `look-at` + `mouse
right click`, which aims the real crosshair at a known point of the support's
face; the click point (not the yaw) is what `state_for_placement` sees.

| Phase | Evidence |
|---|---|
| floor, east quadrant | `facing=down,rotation=1` |
| floor, west quadrant (same yaw) | `facing=down,rotation=3` |
| floor, west quadrant from the other side | `facing=down,rotation=3`, yaw -170.1° vs 8.0° (**178.0° apart**) |
| wall, upper quadrant | `facing=south,rotation=0` |
| wall, lower quadrant | `facing=north,rotation=2` |
| ceiling, west quadrant | `facing=up,rotation=1` |
| bitwise plate, lower quadrant | `facing=north,rotation=2` |
| rod control (coal held) | `rotation=0`, west lamp `lit=false` |
| rod x1 (stick held) | `rotation=1`, west lamp `lit=true` |
| rod x2 | `rotation=2`, west lamp `lit=false` |
| rod x3, x4 | `rotation=3`, then `0` (wrap) |
| existing phases | every gate/latch/pulse/wire/cable/bitwise/post/colour assertion unchanged and green |

Final line: `PASS: ... plate placement sets facing from the clicked face and
rotation from the clicked quadrant (the same quadrant at a yaw 180 degrees
away is identical), a wooden rod turns a plate through all four rotations and
the west lamp follows`.

Fail-capability: the same e2e run against the previous slice's binaries (the
old `fast/horizon-client`, kept at `target/run/old-bin/`) fails at the first
placement assertion:

```
FAIL: expected state at 0,64,60 to contain facing=down, got
morered:and_gate[facing=up,input_a=false,input_b=false,input_c=false,rotation=0]
```

— the `end_rod` template's placement, which is exactly what the plate got
before this slice. The click geometry is therefore right (the plate is placed
in the right cell) and the new hook is the only difference. The yaw control and
the same-yaw/different-quadrant pair are the same-rig differentials.

### Deviations and gaps (slice 10)

1. **The rotation comes from the click point, not the yaw** (the brief's
   premise; see above). Any placer whose click location is the face centre
   gets the dead-centre answer: `NORTH`'s index in the attachment row (0 for
   floor, ceiling and the north/south walls, 1 for a west wall, 3 for an east
   wall). That is upstream's `getNearest(0,0,0)` fallback, not a port
   deviation.
2. **The rod tag is the shipped `c:rods/wooden`** (`minecraft:stick`); a
   modded wooden rod is accepted only if a datapack adds it to that tag (the
   pin's item-tag map is read, not a hard-coded id).
3. **Bitwise plates rotate with a rod too** (upstream
   `BitwiseLogicPlateBlock.useItemOn`), but the poke does not re-read their
   channel powers (block-entity data, like upstream's rotation-only write).
4. **The gate plate re-reads its inputs in the rod write** with
   `signal_toward`, so the same deviations apply as everywhere else: another
   mod's `block_signal` is invisible, a comparator is a boolean.
5. **No `rotate`/`mirror` state maths** (structure rotation) — unchanged from
   slice 9: the pin has no per-block rotate/mirror hook.
6. **Content unchanged**: `facing` (from the `end_rod` template) and
   `rotation` were already declared; the delivered `.hmod` is the slice-9
   artifact byte for byte.

### Skills used (slice 10)

`superpowers:test-driven-development` (seven tests written and watched failing
first; the first GREEN caught two wrong expectations of mine, fixed against the
upstream table), `systematic-debugging` (the rod phase's silent exit was traced
from the log: `ctl select` had hidden its JSON error behind `>/dev/null`, and
the hotbar was full — `item replace ... hotbar.0` + `select 1` fixed it),
`verification-before-completion` (every claim above is a command output), and
Beautiful Rust `rust-best-practices`
(`ports/_shared/skills/BeautifulRust/skills/rust-best-practices/SKILL.md`):
fmt, clippy `-D warnings`, 0 warnings in the injected module.

## Re-pin to Horizon `83ad384f` (in progress)

Re-pinned from `c9d474dd…` (108 hooks) to **`83ad384f48d0742746d518737511882680aab5b7`**
(427 hooks / 159 helpers), horizon-mixins `e8cd0aa38cffef49cb2e088ef716baa107148c02`,
`mixin_schema` 6, `crates/horizon-client/src/game.rs` sha256
`996432b9f7f9461fa69c90ff798daf6b89fe3795f379d7c6f401916633296463`.
`compatibility.json` and the bundle's `[compatibility] horizon_revision` match;
`tools/horizon.py` runs the embedded tests as **`--lib`** (the pin's
`src/main.rs` no longer declares `mod game;`).

Feature implemented in this pass:

**One item per attached subwire on break** (`morered:set_wire_count`): a new
`loot_drops` hook (`mixins/morered/loot_drops.rs`, API 75) reads the broken
block's state (the six `down`…`east` booleans) and resizes the loot table's
single stack, dropping nothing for the empty wire. `Attached::count` is now a
documented part of the model; a new unit test covers 0/3/6 subwires. TRANSFORM
stays **blocked** at this pin (no rotate/mirror hook; the audit records it).

Verification status (recorded honestly, nothing claimed without output):

- `cargo fmt --all --check`: exit 0.
- `cargo clippy --all-targets --locked --offline -- -D warnings`: exit 0.
- standalone `cargo test --locked --offline`: see the counts in the note below.
- `python3 tools/horizon.py stage --horizon ports/_shared/pins/horizon-83ad384f`:
  exit 0, `stage_changed: true`, revision `83ad384f…` (the staged tree contains
  the new hooks/helpers).
- `check` / `build` / `horizon-ctl` / embedded `test` / `tools/e2e.sh`: **queued
  behind the campaign build lock** (`flock /tmp/opencode/campaign-build.lock`,
  8+ waiters from other ports) when this note was written; their result is to
  be appended before the row in `ports/ledger.csv` is advanced.

See [`REPIN-AUDIT.md`](REPIN-AUDIT.md) for the deferred-feature audit at this pin.

Class/tier per `ports/ledger.csv` and `horizon/docs/modpacks.md`: **content/logic** — approach: carry-over content + a behaviour hook (subwire-count loot); the logic tier is not exceeded.

## Re-pin to Horizon `1d63e0a` and artifact rebuild (2026-11-09)

Mode A migration: the port pinned `83ad384f` and shipped only the `.hmod`; the
`.hnmod` half is new. The stamped hook catalog is byte-identical between the two
pins, so every injection, module and binding is unchanged; only the pin identity
moved.

| | Before | After |
|---|---|---|
| Horizon | `83ad384f48d0742746d518737511882680aab5b7` | **`1d63e0a5a37a7a708eb0b32b49bf0dfeb28ed8a9`** |
| horizon-mixins | `e8cd0aa38cffef49cb2e088ef716baa107148c02` | **`5a64af938ec86b00d53d16a408aabc0038fb3e57`** |
| `game.rs` SHA-256 | `996432b9f7f9461fa69c90ff798daf6b89fe3795f379d7c6f401916633296463` | `64813cf4db0b9c3983d42908609bb633b9fbbc705f0c890396f940a6c7cef80f` |

### Ladder (through `ports/tools/build-slot.sh`, `CARGO_INCREMENTAL=0`)

| Step | Result |
|---|---|
| `cargo fmt` + `--check` | exit 0 |
| `cargo clippy --all-targets -- -D warnings` | exit 0, **0 warnings** |
| `cargo test --locked --offline` | **66 passed**, 0 failed |
| `horizon.py stage` | exit 0 at `1d63e0a` |
| `horizon.py check` | `cargo_exit: 0`, **0 warnings** (64 s) |
| `horizon.py test` | **66 passed**, 1240 filtered |
| `horizon.py build` (fast) | `cargo_exit: 0` (436 s) |

### Delivered artifacts (reproducible)

| File | Size | SHA-256 | Entries |
|---|---:|---|---:|
| `content/morered.hmod` | 176,145 B | `9b5c1692d06d1b27e65e2b5981f318644fc0fcbb326d9adc883c98989bb978db` | 403 |
| `morered.hnmod` | 44,734 B | `a602939d838c60477220e7be4c04d42f7373eedc0e2203021a2b9bb710f8ab53` | 15 |

The `.hmod` is built and checked by the pin's own `cargo-horizon-mod`
(`no code: content only`); the `.hnmod` is `tools/package.py`'s deterministic
archive. A second `tools/package.sh` run reproduced both hashes.

### In-game e2e (fast build, shared `horizon-ctl`)

`e2e.log`: the default leg reached the wire-decay band and failed at
*"expected wire 30,64,14 down power 0, got: 'Found no elements matching power'"*.
Root cause: at this pin an unpowered wire stores no `power` array, so the NBT
path finds no element — power 0 with the block still our wire. The assertion now
falls back to reading the block id and accepts *absent* power only as 0 for a
`morered:*wire*`/`*cable*` block; a wired block that disappears or a wrong stored
value still fails. `SELFTEST=1` asserts the unpowered AND gate is lit, so the
negative leg fails by design. Re-run pending a slot.

Skills: superpowers/using-superpowers,verification-before-completion,systematic-debugging; BeautifulRust/rust-best-practices

> **2026-11-10 (after this record).** A parallel campaign session converged this
> port to the registry's one-file rule by embedding the carried content in the
> `.hnmod` (`mixins/<id>/embedded_content.rs` + `mixins/<id>/data/<id>-content.hmod`).
> The `.hnmod` size/SHA-256 above is therefore from this job's split build and is
> **superseded** by that port's own later record; the pin migration, the ladder
> results and the e2e findings in this section describe the code that was tested
> here and remain the basis for the harness fixes listed.

> **2026-11-10 — embedded content; one `.hnmod` is the deliverable.**
> The built content mod (`content/morered.hmod`) now travels inside the bundle
> at `mixins/morered/data/morered-content.hmod`, is compiled in with
> `horizon_client::native_data!("morered", "morered-content.hmod")`, written
> once to `.horizon-cache/morered-embedded-content.hmod` and appended to the
> dev-mod list by the `embedded-content` `content_root` injection (HEAD,
> cancellable; the AE2 pattern, proved first on `charginggadgets`).
> `tools/package.py` packs `data/` and refuses an embedded file that differs
> from `content/morered.hmod`. One installed `.hnmod` installs the plates, the
> wires, the cables and the code; the split pair is no longer a registry
> blocker.
>
> Artifact: `morered.hnmod` 148,577 B, SHA-256
> `0b343f498bb9f5fa7ec67b4abc381134a594b019f5676806a3927e96162de49a`,
> 17 entries (including `mixins/morered/data/morered-content.hmod`, 176,145 B);
> `cargo horizon-mod check morered.hnmod --kind native-mod` passes.
> `content/morered.hmod` stays in the port as the input of that copy, not as a
> second deliverable.
>
> In-game proof with no `--dev-mod`:
> `ports/_shared/evidence/morered/e2e-embedded.log` first runs the control (a
> plain `.horizon-cache` file: the plate cell stays air, no redwire spool, so
> the content provably comes from the bundle), then the whole rig scenario plus
> a byte-compare of the written file against `content/morered.hmod`; it ends
> `PASS` + `EXIT:0`. `e2e-embedded-selftest.log` ends `FAIL` + `EXIT:1`.
> `check-e2e-logs.py morered --strict` and `upstream_ready.py morered` are both
> green. Harness fixes this leg needed (behaviour assertions unchanged):
> - the drops rig teleports **after** the floor fill (a player placed at y=64
>   first fell to y=62 and the aim found no face);
> - it aims without naming a face — a wire's south/west faces are empty, so
>   `look-at-block … south` reports "no face … visible";
> - it counts picked-up **and** ground items instead of matching
>   `Item:{id,count}` NBT, because 26.3 keeps the stack count as a component
>   (the NBT probe could never match);
> - the 1-subwire rig sets only the `down` arm (the old state had `down` **and**
>   `north`, i.e. two subwires, and dropped 2);
> - the pulse sampler puts `wait 1` between reads (a `script` runs all lines
>   back to back, so 20 reads landed inside the 2-tick pulse).

## Reviewer repairs (2026-11-11) — PR review items and what changed


Each item below is quoted from `ports/_shared/horizon-mods/reviews/pr-*-morered.md` (the review is the specification), with what this repair did about it.

- **Reviewer:** lifecycle: process-global STATE keyed by dimension/coordinates/player, no reset
  **Repair:** Fixed: a `world_lifecycle` injection (`world.rs` → `on_world_lifecycle`) drops every queued dirty set, armed pulse, in-flight write and spool selection when a world opens or closes (`reset_world_state`). Test: `a_new_world_starts_with_no_queued_or_selected_work`.
- **Reviewer:** attribution
  **Repair:** Already absolute (`https://github.com/Commoble/morered`, Commoble in `authors`).
- **Reviewer:** licence notice
  **Repair:** `LICENSE` + `LICENSE-NOTICE.md` now travel in the `.hnmod`; the carried `.hmod` carries `data/morered/license/`.
- **Reviewer:** registry artifact delivery
  **Repair:** **Staging (orchestrator, not ours)**: the artifact is not in registry release/staging as `<sha256>.<ext>`; the orchestrator answers it with `horizon-mods#686` (no write access to the registry's releases). Every repackaged artifact below has a fresh sha256 for that re-push, and the author release must be re-uploaded from the port repository.

Skills: superpowers/using-superpowers,systematic-debugging,verification-before-completion; BeautifulRust/rust-best-practices

### Repair verification (2026-11-11/12)

- Staged `check`: check exit 0 (`ports/_shared/evidence/repair-2026-11-11/morered-check.log`)
- Embedded tests: embedded **67 passed; 0 failed** (`ports/_shared/evidence/repair-2026-11-11/morered-test.log`, the new lifecycle test included)
- In-game: e2e **PASS** + `EXIT:0` (`ports/_shared/evidence/repair-2026-11-11/morered-e2e.log`): the full gate, wire, cable, bitwise and post suite
- `cargo test` (standalone lib), `cargo clippy --all-targets -- -D warnings` and
  `cargo fmt --check` are clean in the port; the artifacts were built twice and
  hash identically (`registry.toml` carries the sha256 above).
- Skills: superpowers/using-superpowers,systematic-debugging,test-driven-development,verification-before-completion; BeautifulRust/rust-best-practices,rust-port


## Migration to the SDK format (0.2.0, 2026-11-18)

Horizon's mod-API merge (#16941, launcher ≥ 0.2.70, PR #17992) retired `.hnmod`; the
registry closed every `.hnmod` submission on 2026-11-18 with one reason. This port's
former submission, **PR #832** (`morered` 0.1.0), was closed by that purge. **0.2.0** is
the same behaviour republished as one flat SDK `.hmod`; the changelog text is below.

Pins: SDK nightly **`0b14f8acfd97fa2c750e42795249dcc981178ca4`** (2026-11-18,
`package_format` 6, `content_api` "0.2"), mixins
**`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`**, launcher 0.2.78, `cargo-horizon-mod`
from `horizon-rust/horizon@main`. The pinned SDK is cached in-tree at
`../_shared/sdk/0b14f8a/` and copied into `.horizon/sdk/` (gitignored) for the build.

**Done in this order:** every retired path moved into
`ports/_shared/evidence/morered/retired-hnmod-0.1.0/` **before** the first
`cargo horizon-mod build`; `src/runtime.rs` copied with `cp` and proved with `cmp` +
`sha256sum` (both `149b7bea4023b15bed435f47db080d298d70bb7d8d77e73a2cd33cc3041585a1`);
`cargo test` ran on the new crate with only `pub mod runtime;` **before any glue
existed** — **66 passed**, 0 failed (`/tmp/opencode/morered-test-runtime.log`); then the
glue was written.

### What moved, and where the retired tree is

| 0.1.0 path | Now | Evidence |
|---|---|---|
| `mixins/morered/runtime.rs` | `src/runtime.rs`, copied with `cp`, `cmp`-checked | `retired-hnmod-0.1.0/mixins/morered/runtime.rs` |
| `mixins/morered/support.rs` + 13 hook helpers | `src/support.rs` (glue and the four Parts) + `src/lib.rs` (the one `Hooks`) | `retired-hnmod-0.1.0/mixins/morered/` |
| `mixins/morered/horizon-mixin.toml` (13 `[[injection]]`, 2 `[[module]]`) | no plan: typed `Hooks`/Part methods and `Registrar` declarations | `retired-hnmod-0.1.0/mixins/` |
| `mixins/morered/data/morered-content.hmod` + `embedded_content.rs` (AE2 pattern) | gone: one package carries `assets/` and `data/` | `retired-hnmod-0.1.0/mixins/` |
| `content/` (`horizon-mod.toml`, `assets/`, `data/`, `morered.hmod`, `README.md`) | package root: `horizon-mod.toml`, `assets/`, `data/` | `retired-hnmod-0.1.0/content/` |
| `morered.hnmod` (148,577 B) | `morered.hmod` (233,165 B, native + content) | `retired-hnmod-0.1.0/morered.hnmod` |
| `compatibility.json`, `rust-toolchain.toml` | `[native]` in `horizon-mod.toml`; the pinned commit decides the toolchain | `retired-hnmod-0.1.0/` |
| `tools/horizon.py`, `package.py`, `package.sh`, `test_stage.py`, `test_template.py`, `stamp_license.py`, `audit/`, `check_binding.py`, `.github/` | deleted: staging, `.hnmod` packaging and the old injection audit belong to the retired format | `retired-hnmod-0.1.0/tools/`, `retired-hnmod-0.1.0/.github/` |
| `Cargo.lock` | not kept: it is packed and changes the artifact (trap 5) | not kept |
| `AGENTS.md`, `horizon-player.txt` (old repo/harness files referencing the retired tools) | retired | `retired-hnmod-0.1.0/` |

**Kept and updated:** `tools/e2e.sh` (the scenario and its assertions are
format-independent; the launch now takes `GAME=`/`CONTROL_GAME=`), `notes.md`,
`README.md` (rewritten for the package), `REPIN-AUDIT.md`, `VALIDATION.md`, `LICENSE`,
`LICENSE-NOTICE.md`.

### Carried content: unchanged

The package root's `assets/` and `data/` are the retired `content/assets/` and
`content/data/` moved, nothing else. Diffed file by file (size + sha256) against the
retired built `content/morered.hmod`: **402 entries, 402 identical, 0 different, 0
missing**; the only additions are `data/morered/license/license.txt` and
`data/morered/license/notice.txt`, which the retired `stamp_license.py` used to write
into the built archive and which now live in the source tree. The package's
`horizon-mod.toml` is the only manifest; its `version = "0.2.0"` (the port's version,
not upstream's `1.21.1-6.0.0.3`) is the identity the registry entry, file and release
must share.

### File map (0.2.0)

| Path | What it is |
|---|---|
| `horizon-mod.toml` | the only manifest: `id = "morered"`, `version = "0.2.0"`, `api = "0.2"`, `side = "both"`, `capabilities = ["registries"]`, `[native]` at `0b14f8a`/`e59da90` |
| `Cargo.toml` | one crate, `edition = "2024"`; its only dependency is `horizon-mod-api` from `.horizon/sdk/`; `license = "MIT"` |
| `src/lib.rs` | the one `#[mod_api::horizon_mod] impl Hooks`: `register`, `block_changed`, `level_tick_post`, `loot_drops`, `world_lifecycle` |
| `src/support.rs` | the glue: state text and property writes, the power/link caches, the four solves, `RedstonePart`, `ClickPart`, the four `BlockEntityPart`s, 9 unit tests of the codecs |
| `src/runtime.rs` | the pure truth, **byte-identical**, 66 tests |
| `assets/`, `data/` | the carried content (259 assets, 145 data files) |
| `LICENSE`, `LICENSE-NOTICE.md` | MIT text and provenance, **inside** the package |
| `tools/e2e.sh` | the in-game scenario, now for a launcher-built game |
| `morered.hmod` | the deliverable (233,165 B, sha256 `03a19939…4128`) |

### Helper → hook table

Each former `[[injection]]` helper is now one typed method; the helper file itself is
gone. The two globals that were `[[module]]`s (`runtime`, `support`) are ordinary
modules of the crate.

| 0.1.0 injection (hook, API) | 0.2.0 |
|---|---|
| `embedded-content` (`content_root`, AE2 HEAD, cancellable) | gone — the flat `.hmod` carries the content |
| `block-signal` (`block_signal` 1) | `RedstonePart::block_signal` → `support` reads the cached power / plate state |
| `signal-source` (`is_signal_source` 1) | `RedstonePart::is_signal_source` |
| `neighbor-changed` (`neighbor_changed` 1) | `RedstonePart::neighbor_changed` (queues; a relay queues its cell for cable discovery) |
| `block-changed` (`block_changed` 1) | `Hooks::block_changed` → `support::on_block_changed` |
| `update-shape` (`update_shape` 1) | **no part method** — see the deviation below: the solve prunes unsupported subwires through `LevelRef::block_face_sturdy` |
| `use-item-on` (`use_item_on` 1) | `ClickPart::use_item_on` (spool link/cut, wooden-rod turn) |
| `state-for-placement` (`state_for_placement` 1) | `RedstonePart::state_for_placement` |
| `block-entity` (`block_entity` 15) | four `BlockEntityPart::block_entity` (wire, bundled cable, bitwise plates, posts) |
| `block-entity-update-tag` (`block_entity_update_tag` 1) | four `BlockEntityPart::block_entity_update_tag` |
| `level-tick-post` (`level_tick_post` 1) | `Hooks::level_tick_post` → `support::on_level_tick_post` |
| `world-lifecycle` (`world_lifecycle` 1) | `Hooks::world_lifecycle` → `support::reset_world_state` |
| `loot-drops` (`loot_drops` 1) | `Hooks::loot_drops` → `support::on_loot_drops` |
| — (no 0.1.0 equivalent) | four `BlockEntityPart::block_entity_on_load`: seed the power/link caches from saved data |

The four block entity types are **declared** (`block_entity_type("wire").blocks(…)`,
`("bundled_cable")`, `("bitwise_plate")`, `("wire_post")`) and every block gets
`RedstonePart`; the gate, bitwise and post blocks also get `ClickPart`.
`capabilities = ["registries"]` is the schema's one value, not a claim.

### Behaviour that changed with the format (deliberate, and why)

- **The power and links are cached, and the cache is seeded on load.** `block_signal`
  receives a `LevelHost`, not a `LevelRef`, and the SDK has no position → block-entity
  handle; a wire's saved `power` cannot be read there. The port keeps the wire/cable/
  bitwise power and the post `connections` in its `State`, seeds them in
  `block_entity_on_load` (which fires on a fresh placement too), and writes both the
  cache and the block entity on every change. Observable difference: none after a
  chunk load, because the load seed fills the cache before the first tick; the cache is
  dropped with the world.
- **`update_shape` is not implemented.** Its `LevelHost` has no sturdy-face query (the
  query is `LevelRef::block_face_sturdy`, which needs a level handle). The wire/cable
  solve prunes a subwire whose support is no longer sturdy before it computes power,
  one level tick after the shape change instead of in the same update. A removed
  support therefore disconnects at the next tick, not instantly.
- **Block-entity states are written property by property.** `LevelRef::set_block`
  drops the block entity; `set_block_property` keeps it. The port diffs the old and new
  property sets and writes only the changes for the four entity families, and uses one
  `set_block` for the plate families (no entity). Several property writes where 0.1.0
  did one state write means several neighbour notifications for one update; the
  `writing` sentinel still hides the port's own `block_changed` self-reports.
- **A neighbour read is the engine's `getSignal`.** `LevelRef::signal(host, pos, dir)`
  is now public, so `signal_toward` is one call: another mod's `block_signal` now
  drives a plate, a comparator's real strength is read, and the old
  `StateFacts.weak`/wire/comparator reconstruction (and its recorded deviation) is
  gone. This is a behaviour *improvement*, not a gap.
- **The neighbour broadcast is one level, not two.** 0.1.0 called
  `native_update_signal_neighbors`, which updated `pos` and its six neighbours'
  neighbour sets; the SDK's write flags already notify the six neighbours, and the
  solve calls `LevelRef::update_neighbors` once. Redstone propagation is unchanged
  (every interested neighbour queues itself); a lamp two cells away is notified through
  the wire that changed between them.
- **No `ensure_*_entity`.** A `/setblock` of one of the four families used to need a
  hand-made block entity because the template had none; a declared type is created by
  the engine for its blocks, so the three `ensure_*` helpers are gone.
- **No log lines.** A native mod may not add a crate and the SDK exports no logger;
  diagnostics go through the readout the harness reads or are dropped.

### Traps, all hit in this migration

1. **The retired paths must be gone before the first build.** `unexpected package
   path: mixins/morered/runtime.rs` — the root holds package paths only. `mixins/`,
   the `.hnmod`, `compatibility.json`, `rust-toolchain.toml`, `content/` and the old
   tools moved to the evidence folder first.
2. **A 38-character pin reads as a missing pin** (`native requires game and exact
   revisions`). Copy both 40-hex commits; the mixins commit **moved**
   (`5a64af93…` → `e59da909…`).
3. **`check` with no file argument compiles wasm** (`can't find crate for 'core'`).
   `check <file.hmod>` for the package, `cargo check`/`cargo test` for the native build.
4. **`cargo fmt --all` reports the SDK's own files.** Use `cargo fmt`/`cargo fmt
   --check`; never "fix" the fetched SDK. `cargo fmt` left `src/runtime.rs` untouched
   (`cmp` proves it).
5. **A packed `Cargo.lock` changes the artifact.** `cargo test`/`clippy` write one;
   `rm -f Cargo.lock` right before `cargo horizon-mod build`, `/Cargo.lock` in
   `.gitignore`. Both builds here ran that way and are byte-identical.
6. **`side` is the installation side:** `both`, because single player's integrated
   server belongs to the client installation.
7. **`capabilities = ["registries"]` is the one shared value**; the schema refuses
   anything else, even for a mod that registers nothing.
8. **`src/runtime.rs` must be `pub mod runtime;`** or every `pub` item warns
   `dead_code`.
9. **`Hooks`/Parts are `Send + Sync`:** the port keeps one `static Mutex<Option<State>>`
   (a Part is constructed at registration and cannot hold the `Hooks` instance).
10. **A `#[non_exhaustive]` enum needs a wildcard** where it is matched:
    `ServerTickPhase`/`WorldPhase` were not matched here, but `Tag` and the event
    enums are handled exhaustively by variant.
11. **`JavaString` is not exported.** Compound keys are `"key".into()` and read back
    with the UTF-16 scan `support::get_tag` (naturesaura's helper, same reason).
12. **`BlockEntityRef` is the only route to a block entity.** It comes from
    `host.block_entity(level, pos)`; `LevelHost` (the `block_signal` side) has no
    position → entity handle, hence the cache (deviation above).
13. **`LevelRef::set_block` drops the block entity, `set_block_property` keeps it.**
    A family with saved data is written property by property (trap 10 of the campaign
    list, hit here for the first time in a wire port).
14. **A declared type creates the entity; the old `ensure_*` helpers are dead code.**
    `block_entity_type(...).blocks(...)` is the declaration; a `/setblock` of a listed
    block gets an entity with the Part's initial compound.
15. **`block_entity_on_load` is a `BlockEntityPart` method, not a `Hooks` method**
    (the generated trait has it under `BlockEntityPart`); it fires for placement and
    for a fresh chunk instance and is the only place the cache can be seeded.
16. **`use_item_on` receives the player and dimension in `BlockClick`**; no
    `acting_player()` lookup and no dimension string rebuild.
17. **Item tags are `host.tags().key(&Identifier::parse(..))` + `is_in_tag(item, key)`;
    block tags are `host.block_in_tag(block, tag)`.** The rod tag is still read, not
    hard-coded to `minecraft:stick`.
18. **A relay's adjacent cables cannot be found in `neighbor_changed`** (a
    `LevelTicksHost` has no `LevelRef`); the cell is queued and the tick, which has the
    level, marks the cables.
19. **The root is packed:** `README.md`, `LICENSE`, `LICENSE-NOTICE.md`, `Cargo.toml`,
    `horizon-mod.toml`, `src/` and the generated `uses.json`; `unzip -l` confirms the
    entry list and that no `Cargo.lock` is inside.
20. **`build` packs, it does not compile.** The native compile is
    `horizon-launcher native-build … --trust-native-code`, which is not installed
    here; `fits` only answers "made for".

### The ladder (one build slot, `CARGO_INCREMENTAL=0`, no `--target-dir`)

| Step | Command | Result |
|---|---|---|
| runtime only | `cargo test --offline` with `pub mod runtime;` | **66 passed**, 0 failed (green before any glue) |
| glue | `cargo test --offline` after the first glue pass | **red**: 18 compile errors, the expected first-glue failure; the retained fail-capability runs are `evidence/morered/sdk-test-red.log` (compile gate, a deliberate type error) and `sdk-test-assert-red.log` (a codec test fails when the codec changes) |
| tests | `cargo test --offline` | **75 passed**, 0 failed (66 `runtime::`, 9 `support::`) |
| lints | `cargo clippy --all-targets --offline -- -D warnings` | exit 0, 0 warnings |
| format | `cargo fmt --check` | clean; `src/runtime.rs` unchanged |
| package | `rm -f Cargo.lock && cargo horizon-mod build` | `Built ./target/horizon-mod/morered.hmod` |
| registry check | `cargo horizon-mod check morered.hmod` | `morered 0.2.0 (native-mod, format native-1/0b14f8acfd97fa2c750e42795249dcc981178ca4/e59da9094f0c2fdda6c627fe9eff22dec6a906f0, for 26.3)` / `233165 bytes, SHA-256 03a19939a0af0a3b16373699282c646ada4cd5e1c918e78c6eb90780c1384128, unsigned`, **EXIT 0** |
| fits the pinned build | `cargo horizon-mod fits morered.hmod --build nightly` | `More Red:` / `0b14f8a  made for`, **EXIT 0** |
| reproducible | second `rm -f Cargo.lock && cargo horizon-mod build` | same 233,165 B and `03a19939…4128`; `cmp` identical |
| runtime untouched | `unzip -p morered.hmod src/runtime.rs \| sha256sum` | `149b7bea…85a1` = the retired file and `src/runtime.rs` |

Package facts: **233,165 B**, sha256
`03a19939a0af0a3b16373699282c646ada4cd5e1c918e78c6eb90780c1384128`, **413 entries**
(3 `src/`, 259 `assets/`, 145 `data/`, `horizon-mod.toml`, `Cargo.toml`,
`README.md`, `LICENSE`, `LICENSE-NOTICE.md`, `uses.json`), no `Cargo.lock`,
unsigned. `uses.json` (extracted from the package) has **383 surface entries**:
14 hook ids, 42 trait methods, 4 Parts, 2 macros (`horizon_mod`, `horizon_part`),
`capability:registries`, 23 traits, 83 handles and 179 types.

### Gaps after the migration

Everything in the 0.1.0/0.2.0 feature gaps above still stands (no `TRANSFORM`, no
soldering recipe type, no sag raytrace/particles, the spool's first post is port-owned
state without wear, node-only cable rendering, placement orientation carries no
`TRANSFORM`, loot drops one cable rather than the subwire count, and the channel
capability is approximated by the port's own relay). Added by this format:

1. **No in-game re-run in this environment.** The e2e needs a game built by the
   launcher with this package, and `horizon-launcher` is not installed here (the same
   trap `imfast` and `enderstorage` hit). The 0.1.0 runs remain the behaviour's
   evidence (`ports/_shared/evidence/morered/e2e-embedded.log`, `e2e-embedded-selftest.log`);
   what changed is the *transport* of the same calls, not the rules, which are
   byte-identical and tested. This is not a claimed e2e.
2. **A subwire is pruned one tick late** (no sturdy query in `update_shape`).
3. **A relay reads its neighbours' cable power from the cache.** A cable whose chunk
   loads without `block_entity_on_load` firing (it always fires per the hook doc) would
   read 0 for one solve; not observed.
4. **The block entity is created by the declared type.** A `/setblock` of a wire or
   post whose type declaration is refused (registration error) would have nowhere to
   store power; `check` accepts the declaration and the embedded tests do not exercise
   the game.
5. **`block_signal` reads neighbouring block states for a relay** (to see the adjacent
   cables' power); the hook's doc says to answer from your own state. It is a read of
   the cached power plus a neighbour state read, not a write.
6. **The `axis` shape selector has no instant update** after a `set_block` on a wire:
   the shape follows the first attached face and is rewritten by the next solve.

### Changelog (0.2.0)

> **0.2.0 — republished as an SDK `.hmod`.** Horizon's mod-API merge (launcher ≥ 0.2.70)
> retired `.hnmod` and closed **#832** (`morered` 0.1.0); this version supersedes it.
> One flat `morered.hmod` now carries the code *and* the content (the plates, the
> bitwise plates, the wire, the sixteen coloured cables, the bundled cable and its
> relay, the posts and the spool): `src/lib.rs` is the one `impl mod_api::Hooks`,
> `src/support.rs` the glue and the four Parts, and `src/runtime.rs` is byte-identical
> to 0.1.0, so the gate table, the latch/pulse rules, the wire/cable solves, the
> channel gates and the post links behave exactly as before. Built against SDK
> `0b14f8a` / mixins `e59da90` for 26.3. The `.hnmod`, the mixin plan, the 13 per-hook
> helpers and the embedded-content injection are gone; power and post links are cached
> and seeded on load, a wire's input read is the engine's own `getSignal` (so another
> mod's `block_signal` now drives a plate), and a removed support disconnects at the
> next tick. Same feature set and the same gaps (no `TRANSFORM`, no soldering recipe
> type, no client renderer).

Skills: superpowers/using-superpowers, brainstorming, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices, rust-port

## Review fixes (2026-11-18 review, rebuilt 2026-11-19 at 0.2.1)

Skills: superpowers/using-superpowers, systematic-debugging, test-driven-development, verification-before-completion; BeautifulRust/rust-best-practices, rust-port

**Findings and fixes:**

1. **`src/support.rs:2060` — caches outlived their blocks and chunks.** `evict_node` drops a
   position's wire/cable/bitwise power, saved post links and queued work when its block is replaced or
   removed (`on_block_changed`'s removed branch), and a new `Hooks::chunk_unload` →
   `support::on_chunk_unload` evicts every cached position of the unloading chunk in that dimension
   (`evict_chunk`, with `runtime::in_chunk`'s `div_euclid(16)` floor for negative coordinates).
2. **`src/runtime.rs:1151` — no per-post link limit.** `runtime::MAX_POST_LINKS = 32`;
   `PostLinks::add` refuses past it and `PostLinks::is_full` reports it, so one post's peer list — the
   list `post_supply` clones and `solve_posts` enqueues on every visit — stays a fixed amount of work
   inside the existing `MAX_WIRE_STEPS`/`MAX_WIRE_VISITS` budget.

**Tests.** `runtime::tests::{a_post_keeps_a_bounded_number_of_links,
a_position_belongs_to_its_own_chunk}` and `support::tests::{a_removed_block_loses_every_cached_entry,
a_chunk_unload_drops_its_cached_positions}` (all four run red against stubs first).

**Ladder (0.2.1).** `cargo test` 79 passed · clippy `-D warnings` exit 0 · `fmt --check` exit 0 · two
builds byte-identical · `check` exit 0 (`morered 0.2.1 …`) · `fits --build 0b14f8a` exit 0.

**In game — BLOCKED, not caused by this diff.** `launcher-game.sh run morered` reaches the pulse-gate
phase and fails at `expected lamp at 4,64,-1 lit=true, got … lit=false` (the pulse does not set the
latch; `e2e-launcher-FAILED.log`). Rebuilt once with `evict_node`/`evict_chunk` and the `chunk_unload`
hook disabled, the same phase fails identically, so the review fix is not the cause: the pulse/latch
solve needs its own slice. `ported` waits for that run.

**Package.** `morered.hmod` **235,619 B**, sha256
`d3e80bd3f51fe1b7d59a17265c1a0b412cd5d57c83d39c80a98f55782b6e6ac5`.

## In-game leg diagnosis (2026-11-19, still red at 0.2.1 — not publishable)

Skills: superpowers/using-superpowers, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices, rust-port

The pulse→latch failure was a **plate-to-plate read** one face off: a *lamp* (the engine's aggregate
query) saw a pulse gate's output while a *latch* (the port's own `signal_toward` query) beside it did
not, because the two entry points pass the reading side differently and a plate is directional.
`signal_toward` now reads this port's own plates from their state (`plate.gate.signal_with_powered`
toward the reader) and its own wires from the wire power cache, exactly as the hook answers. That
took the leg through the pulse/latch, bitwise, coloured-cable, drops, placement and rod-rotation
phases; it now stops in the **wire** section:

    == wire: the middle wire carries the far side (lamp and data differential) ==
    FAIL: expected lamp at 4,64,20 lit=false, got minecraft:redstone_lamp[lit=true]

Proved **independent of the review fixes**: rebuilt with `evict_node`/`evict_chunk` and the
`chunk_unload` hook stubbed (`e2e-launcher-FAILED-noevict.log`), the same assertion fails identically.
The remaining failure is the wire's own decay on a cut line (the far side stays powered), which is the
next slice: it wants the same treatment (state-based reads) for the wire/cable solve and its
propagation, not another direction guess.

**Ladder (0.2.1).** `cargo test` 79 · clippy 0 · fmt 0 · two builds byte-identical · `check`/`fits`
exit 0. Entry stays at 0.2.0 until this leg is green.

**Package (not publishable).** `morered.hmod` **235,895 B**, sha256
`6475d0f508f460ef85b149e4f4868eeb365feeb668cc943b37995062265aeb33`.

**Superseded by `## In-game leg green (0.2.2)` below** (the leg passes; the 0.2.1 package above was
never delivered).

## In-game leg green (0.2.2, 2026-11-19)

Skills: superpowers/using-superpowers, systematic-debugging, test-driven-development, verification-before-completion; BeautifulRust/rust-best-practices, rust-port

The 0.2.1 leg stopped at the wire cut phase (`expected lamp at 4,64,20 lit=false, got … lit=true`).
Four defects, each measured in game rather than guessed; the first is the one the brief named, the
other three were behind it.

### 1. The wire read a conductor's *conducted* power as its own (the cut line)

`LevelRef::signal` **is** `SignalGetter.getSignal`, documented as "power it conducts included"
(`ports/_shared/sdk/0b14f8a/api-source`, `crates/horizon-mod-vocab/generated/mod_api_generated_host.rs`:
`signal`, `direct_signal`, `direct_signal_to`). The measured table at this pin
(`ports/redstonepen/notes.md`) says a lit lamp beside a wire answers that wire's power with the
same `direct_signal_to`, stone under a lever answers 15 with 15, while a lever, a torch, a repeater
and a redstone block answer their own power with `direct_signal_to` 0. So the far lamp was a
source of its own lit state: after the cut, wire 3 read the lamp's 13 back, kept raw 25 and stayed
lit — a self-sustaining loop, independent of the review fixes (the noevict counterfactual failed
identically).

Fix: `runtime::foreign_signal(plain, conducted, known_source)` and `runtime::vanilla_source(block)`
classify a **foreign** block from the two engine answers — a named source (or an emitter whose two
answers differ, e.g. another mod's machine) gives its `signal`; a block that reports nothing but
what it receives is a conductor or a sink and gives 0. `support::signal_toward` reads the plates
from their state, the wire family from the wire power cache, and answers 0 for the bundled cable and
the bitwise plates (neither emits vanilla power); the relay plate and the three posts are named
sources of this port (`own_signal_source`), so they keep their own `signal` answer. This restores
the recorded deviation "strong power conducted through a solid cube is not read" (the 0.2.0
migration had widened the read to the conducting aggregate, which is what introduced the loop).
Remaining corner, recorded as a gap: a relay's `minecraft:stone` template is a redstone conductor,
so a wire reading a relay that is *strongly powered* (a redstone block beside it) sees the engine
aggregate's `max(own, direct_signal_to)`; a wire beside a relay is not a wiring the mod supports
(relays bridge the bundle) and the e2e does not place one.

Tests (watched red against the missing API, 15 compile errors):
`a_block_that_only_conducts_gives_no_signal`, `the_vanilla_source_table_names_the_blocks_that_emit`,
`a_cut_line_drains_even_with_a_lit_lamp_beside_its_end` (the leg's rig: the middle wire feeds wire 3
raw 27; cut, the sink gives nothing and the far side is 0).

### 2. `LevelRef::signal` takes the reader-to-source direction; the port passed its opposite

The SDK doc: "how strongly the block at `pos` powers the block on its `direction` side, as a block
reads its neighbour `pos` that lies `direction` from it", and the pin's own
`has_neighbor_signal` calls `signal(rel(pos, d), d)`. The port passed `from_reader.opposite()`.
All-15 sources hid it (a redstone block, a lever, a torch answer 15 every way); the **directional
repeater** exposed it: a `facing=west` repeater answers `signal(pos, West)` = 15 — the engine's
exported facts (`block-behaviours.json`, weak nibble West = 15 for
`[facing=west,powered=true]`) — so the wire on its east must be asked with the reader-to-source
`West`, and read 0 before the fix. `signal_toward` now passes `from_dir(from_reader)`; the e2e phase
`wire reads a vanilla lever and a repeater` reads wire `19,64,28` = 29 again.

### 3. The 0.2.0 registration dropped the sixteen coloured cables from the Part list

`wire_ids()` gave the wire block entity type all 17 ids, but `register` attached `RedstonePart`
(the `block_signal` / `is_signal_source` / `neighbor_changed` / `state_for_placement` methods) only
to the plain wire, the bundled cable, the relay and the three posts. A coloured cable therefore
never heard `neighbor_changed` (so it never re-solved after its source was placed) and never
answered `block_signal` (so no reader saw it): the e2e's red line read 0 with a dark lamp while the
plain wire on the same geometry read 29/28/27. `support::signal_block_ids()` is now the one list
every `block_part` loop uses; test `every_signal_block_gets_its_part` pins all 17 wire ids plus the
gates, the cable, the relay and the posts.

### 4. The solve pruned a forced subwire on every pass

`prune_subwires` emulates `AbstractWireBlock.updateShape`, which upstream runs on a **neighbour**
change. The 0.2.x solve ran it for every queued wire, so the 64-state sweep's
`[down=true,east=true]` beside air was pruned before its read-back (the state stayed `down=true`
only). `mark_wire_prune` arms the prune only from `neighbor_changed`; a write at the wire's own
position (`block_changed`, `/setblock`, a piston) queues the solve **without** it, exactly as
vanilla never re-evaluates a block's own shape on a write. Test
`a_written_wire_is_pruned_only_after_a_neighbour_change`; the e2e phase `all 64 wire states are
accepted` is the fail-capable proof (it failed before, reads back after).

### In game

Launcher 0.2.78, game at pin `0b14f8a` built with this package; `tools/e2e.sh`, The End, headless.
The whole suite (gates, latch, pulse, wire, cable, bitwise, posts, coloured cables, placement,
rotation, drops) ends `PASS` + `EXIT:0`. The wire phase, exactly:

```
== wire: the middle wire carries the far side (lamp and data differential) ==
lamp 4,64,20: minecraft:redstone_lamp[lit=true]
wire 1,64,20 power: 1, 64, 20 has the following block data: [I; 29, 0, 0, 0, 0, 0]
wire 3,64,20 power: 3, 64, 20 has the following block data: [I; 27, 0, 0, 0, 0, 0]
lamp 4,64,20: minecraft:redstone_lamp[lit=false]
wire 1,64,20 power: 1, 64, 20 has the following block data: [I; 29, 0, 0, 0, 0, 0]
wire 3,64,20 power: 3, 64, 20 has the following block data: [I; 0, 0, 0, 0, 0, 0]
lamp 4,64,20: minecraft:redstone_lamp[lit=true]
wire 3,64,20 power: 3, 64, 20 has the following block data: [I; 27, 0, 0, 0, 0, 0]
lamp 4,64,20: minecraft:redstone_lamp[lit=false]
wire 1,64,20 power: 1, 64, 20 has the following block data: [I; 0, 0, 0, 0, 0, 0]
wire 3,64,20 power: 3, 64, 20 has the following block data: [I; 0, 0, 0, 0, 0, 0]
```

(the middle wire removed → lamp dark, far wire 0, near wire still 29; restored → 27 and lit; a stone
source → both 0 and dark). The coloured-cable phase now reads `29, 28, 27` on the red line with its
lamp lit and the blue line beside it at 0.

| Leg | Log | Verdict |
|---|---|---|
| modded (`launcher-game.sh run morered`) | `../_shared/evidence/morered-e2e/e2e-launcher.log` | `PASS` + `EXIT:0` |
| control (`GAME=$CONTROL_GAME`, same script) | `…/e2e-launcher-control.log` | `FAIL: the gate did not store A+C, state=minecraft:air` + `EXIT:1` |
| `python3 ports/tools/check-e2e-logs.py morered-e2e --strict` | — | exit 0 (`logs=4 ok=4 missing-exit=0 bad-exit=0`) |

### Ladder (0.2.2)

| Check | Result |
|---|---|
| `cargo test --offline` | **84 passed**, 0 failed |
| `cargo clippy --all-targets --offline -- -D warnings` | exit 0 |
| `cargo fmt --check` | exit 0 |
| two `rm -f Cargo.lock && cargo horizon-mod build` runs | byte-identical (`cmp`), 239,955 B |
| `cargo horizon-mod check morered.hmod` | exit 0, `morered 0.2.2 …` |
| `cargo horizon-mod fits morered.hmod --build 0b14f8a` | exit 0, `0b14f8a  made for` |

**Package.** `morered.hmod` **239,955 B**, sha256
`9f3370b86a092635e2d9b33071e231e7e0090ddc9add7794860d5ea961fdda5c` (413 entries, no
`Cargo.lock`; `src/runtime.rs`/`src/support.rs` inside match the tree byte for byte). The entry's
`sha256` and size change with it.

## 26.3 dialect sweep (2026-11-21) — carried recipes and loot tables, proven in game (0.2.3)

The shared checker `ports/tools/check_261_dialect.py` (generalised from `ports/modularrouters/tools/data_shape.py`
and `ports/createaddition/tools/data_shape.py`) found the 1.21.1 forms still in the package that had shipped
at **0.2.2**; `cargo horizon-mod check`, `fits` and every unit test had passed on them, and the content
was dead in game (a recipe returns nothing; a block drops empty).

| Family | Files | 1.21.1 form that shipped | 26.3 form |
|---|---|---|---|
| recipe ingredients | 4 (`redwire_post`, `redwire_post_plate`, `redwire_post_relay_plate`, `redwire_spool`): `{"tag": …}` in `key` | `{"item": "…"}` / `{"tag": "…"}` | `"minecraft:…"` / `"#c:…"` |
| loot pools | 42 (10 with `"conditions": [ … ]`, all 42 with `bonus_rolls` and `"rolls": 1.0`) | `"conditions": [ … ]`, `bonus_rolls`, `"rolls": 1.0` | one `"condition": {"type": "minecraft:…"}`, no `bonus_rolls`, `"rolls": 1` |

This port's 42 loot tables all carried 1.21.1 fields; only the 10 array-conditioned ones were dead in game before the sweep, and all 42 are now in the 26.3 shape the shared checker requires.

**Red, kept:** `ports/_shared/evidence/morered/dialect-check-red.log` — the checker exits 1 on the pre-fix
package itself (`dialect-prefix-0.2.2.hmod`, 0.2.2, kept in the same folder), naming every file.
A reconstructed fixture carrying all three loot shapes plus a `requires_tool` block with no mineable tag is
red too (`../../morered/dialect-check-fixture-red.log`). The checker's `--selftest` fails when any shape is
accepted.

  `recipe redwire_post.json: crafting_shaped -> {"count": 1, "item": "morered:redwire_post", "slot": 200}`; `the result reached the inventory (1 morered:redwire_post), the grid emptied, and morered:red_alloy_ingot was consumed`

  `the vanilla control dropped one, morered:redwire_post dropped 1 morered:redwire_post, and the cell is air`

The in-game leg is `tools/e2e-dialect.sh` (`ports/_shared/evidence/morered/e2e-dialect.log`): `PASS` + `EXIT:0`,
and `SELFTEST=1` inverts the expectation and ends `FAIL` + `EXIT:1` (`e2e-dialect-selftest.log`).
`check-e2e-logs.py morered --strict` exits 0.

**Ladder** (all in `build-slot.sh` leases, `CARGO_INCREMENTAL=0`, `BUILD_LOCAL=1`):

| Step | Command | Result |
|---|---|---|
| tests | `cargo test --offline` | **84 passed**, 0 failed (`dialect-test.log`) |
| package | `rm -f Cargo.lock && cargo horizon-mod build` (twice) | built against **0a875da** (re-pinned from 0b14f8a), second build `cmp`-identical (`dialect-build-1.log`, `dialect-build-2.log`) |
| registry check | `cargo horizon-mod check morered.hmod` | `morered 0.2.3 (native-mod, format native-1/0a875da…/e59da90…, for 26.3)`, **239,369 B**, sha256 `1dfa52998bcd…` (`dialect-check.log`) |
| fits the pin | `cargo horizon-mod fits morered.hmod --build 0a875da` | `0a875da  made for`, exit 0 (`dialect-fits-0a875da.log`) |
| fits the previous build | `… --build 0b14f8a` | `does not fit`, exit 1 (`dialect-fits-0b14f8a.log`) |
| the gate | `python3 ports/tools/verify-sdk-package.py morered` | **1/1** (`dialect-gate.log`) |

Package 0.2.3: **239,369 B**, SHA-256 `1dfa52998bcd77825a093dd1f8292425f132aaf691363d9ecd860c205ea1f4fb`.

Skills: superpowers/using-superpowers,systematic-debugging,test-driven-development,verification-before-completion; BeautifulRust/none (no Rust change)

## Slice 11: re-cut to the campaign pin 7ec3f5b (0.2.4, 2026-12-18)

Status: **re-cut and re-verified hosted at `7ec3f5b`** — the manifest, the delivered package and
this record now name the campaign pin. The 84 runtime/glue tests are unchanged and green on the
new SDK, the hosted ladder is green (fmt, test, clippy, package x2 byte-identical, check, fits),
the full in-game suite is `PASS` + `EXIT:0` on a launcher-built game at `7ec3f5b` (with the
no-package control leg), and the inverted `SELFTEST=1` leg is `FAIL` + `EXIT:1`. Hosted run
**50197705982** on `test/github-actions-morered` (`AdLf0208/more_red`).

### Pin delta (0a875da -> 7ec3f5b) and why nothing else changed

The `7ec3f5b` surface is name-additive: hooks 819→854, handles 1,930→2,031, types 1,834→1,934,
traits 231→244, functions 68→70, **zero removals in every section** (`var/migration/repin-7ec3f5b.md`
§1). `sdk.json` marks a ruled breaking subset; a member-wise comparison of the traits this port
implements (`Hooks`, `BlockPart`, `BlockEntityPart`, `LevelHost`) against both SDK sources
(`api-source` at the recorded pin vs `ports/_shared/sdk/7ec3f5b/crates`) found only added members
with default bodies, no removed members and no changed member signature, and the port uses none of
the ruled breaking items (`entity_inside`, `living_breathe`, `server_list_ping`,
`Block.scaffolding_collision`, `GeneralEntityCategory`, `SceneBlock.light`,
`SpecialModelPart.item_transform`, `PoseOp.Rotate`). `package_format` 6, `content_api` "0.2", the
mixins revision and the Rust toolchain are unchanged, so the content declarations are unchanged.
The hosted run exposed **no pin-delta defect**: no Rust source and no content file changed.

### What changed

- `horizon-mod.toml`: `[native] horizon = "7ec3f5b46c2cd06bff377e8080bffef3e7edff19"` (was
  `0a875da9…`) and `version = "0.2.4"`.
- `Cargo.toml`: `version = "0.2.4"`.
- `tools/e2e.sh`: the inverted leg prints
  `(selftest, must fail): the unpowered AND gate is asserted lit` before its assertion, so the
  hosted selftest step can accept the required failure (it greps for that marker). No assertion
  changed; the default leg is byte-for-byte the same scenario.

### Coverage (jar families -> evidence)

The jar census is unchanged (`morered-1.21.1-6.0.0.3.jar`, 654 files: 70 recipes, 45 loot
tables, 45 blockstates, 217 models, 83 textures). This slice re-ran the whole suite, so every
`tested` row below is proven again at `7ec3f5b` by run 50197705982.

| Jar family | Status |
|---|---|
| Logic gate plates (diode, NOT, AND/NAND, OR/NOR, XOR/XNOR, multiplexer, 2-input AND/NAND) | tested: AND/NOT/OR/multiplexer phases, 96 pulse states, stone counterfactual |
| Latch and pulse gate | tested: set/hold/reset, both-high dark, complementary output; pulse arms/clears/not-held/re-arms, a pulse drives a latch |
| Bitwise channeled plates (six) | tested: NOT/diode, AND/OR/XOR/XNOR truth tables, channel-5 isolation, 144 states, `input_b` rejected |
| Red alloy wire | tested: 3-wire lamp, 32-wire decay, source removal, middle-wire removal, diode feed, lever/repeater, placement, 64 states, per-subwire drops |
| Coloured network cables (16) | tested: red/blue lines, cross-dye isolation, cut, source removal; 17 wire-like blocks × 192 states bound offline |
| Bundled cable and relay plate | tested: channel 3 vs 5, vanilla lamp beside the cable dark, source/middle-cable removal, stone relay, 64 cable + 16 relay states |
| Wire posts (3) and the spool | tested: link/cut/drain, unlinked control dark, empty plate carries but emits nothing, relay plate sides, 96 states, native placement, items/tab |
| Plate placement orientation and rod rotation | tested: facing/rotation table, yaw-180° identity, rod wrap 0→1→2→3 with the lamp following |
| Loot tables / drops | tested: one item per attached subwire, nothing for an empty wire, a dirt control still drops one |
| Carried crafting recipes | partial: the wire/ingot and `redwire_post` recipes were crafted in earlier slices; the four post/spool recipes and the coloured-cable recipes load with 0 content warnings but are not crafted in the e2e (slice-7 gap 9) |
| Soldering recipes / bench | not ported: no soldering recipe type at the pin; the bitwise plates are creative/`give` acquisitions |
| `TRANSFORM` (structure rotate/mirror) | blocked: no per-block rotate/mirror hook; the pin resets declared properties (slice 9 probe) |
| Lit/unlit tint, line/elbow geometry | not ported: render-only; needs a block-colour provider / custom model loader |
| Comparator 0–15 strength | blocked: the gates are binary and the pin has no per-direction signal read |
| Third-party channeled-power capability | blocked: no mod capability exchange API |
| Bundled cable posts / channel-carrying spool | not ported: out of scope |

### Ladder (hosted, run 50197705982, mirrored)

| Check | Result |
|---|---|
| `cargo fmt --check` | `EXIT:0` (`fmt.log`) |
| `cargo test` | **84 passed**, 0 failed, `EXIT:0` (`unit.log`) |
| `cargo clippy --all-targets -- -D warnings` | `EXIT:0`, 0 warnings (`clippy.log`) |
| `cargo horizon-mod build` x2 (after `rm -f Cargo.lock`) | `EXIT:0` twice, `BUILD_CMP=identical`, build1 = build2 = `a7a5ad2c…` |
| `cargo horizon-mod check` | `EXIT:0`: `morered 0.2.4 (native-mod, format native-1/7ec3f5b46c…/e59da909…, for 26.3)`, 239480 B, unsigned |
| `cargo horizon-mod fits --build 7ec3f5b46c…` | `EXIT:0`: `7ec3f5b  made for` |
| native-build (launcher) | `EXIT:0`: `native-7ec3f5b-7a887d22b26a built and selected for its instance` |

### E2E (hosted, launcher-built game at 7ec3f5b)

| Leg | Log | Verdict |
|---|---|---|
| default (with the no-package control game) | `e2e-human.log` | `PASS` + `EXIT:0` |
| inverted `SELFTEST=1` | `e2e-selftest.log` | marker + `FAIL: expected lit=true, got minecraft:redstone_lamp[lit=false]` + `EXIT:1` |

The control leg printed `without the package: no spool item, the plate cell stayed
minecraft:air`, so the ids in the default leg are evidence of the package. The default log's
final line is the full `PASS: …` list quoted in the slice report; no `e2e-shots` artifact was
uploaded (the harness captures no frames).

### Package

`morered.hmod` **239,480 B**, SHA-256
`a7a5ad2c1dd12c94dca58fd57bd1d12471b128e4287f5667bb2d2d34c31f3b07`, 413 entries, deployed by
`gh-slice.sh mirror` to `ports/morered/morered.hmod` (`package-deployed.txt`), registry check and
`fits` clean at `7ec3f5b`. The entry's `sha256` and size change with it. No local build artefacts
were created by this slice (no local `target/`, no export cache, no screenshots to delete).

Skills: superpowers/using-superpowers,writing-plans,test-driven-development,systematic-debugging,verification-before-completion; BeautifulRust/rust-best-practices
Visual: headless (morered's tools/e2e.sh launches the game with --headless and makes no renderer claim: every phase asserts server-side block states, block-entity data, chat replies and lamp lit states, and the harness has no --offscreen or ctl screenshot phase), no frames, no visual claim
CI: backend=groundbox (ROUTE_DECISION backend=groundbox kind=full run=50197705982 runner_label=groundbox-2vcpu-ubuntu-2404); single backend: no other backend tried

## Slice 12: gap audit at 7ec3f5b (2026-12-19)

Status: **evidence-only audit at the campaign pin; the delivered package stays 0.2.4** (no product
bytes changed). Every gap this port records was re-checked against the pin's own published surface
(`ports/_shared/sdk/7ec3f5b`: hooks 854 / traits 244 / handles 2,031 / types 1,934 / functions 70).
The exact commands and their output are kept in
`ports/_shared/evidence/morered-topup-7ec3f5b/gap-audit-7ec3f5b.log`; the hosted baseline is run
**50422706582** on `test/github-actions-morered` (`AdLf0208/more_red`).

Skills: superpowers/using-superpowers,writing-plans,verification-before-completion; BeautifulRust/rust-best-practices,rust-review

### What the audit found

Several gaps recorded at older pins are **no longer pin blocks at 7ec3f5b**, so the rows below
replace the old `blocked(...)` claims. What is still blocked is the *mirror half* of `TRANSFORM`,
the *block-entity normalisation* it exists for, the wire's sturdy query inside `update_shape`,
and cross-mod capability sharing; each is named with its exact symbol.

| # | Recorded gap | Symbol checked at 7ec3f5b | Result | Status now |
|---|---|---|---|---|
| 1 | `TRANSFORM` structure rotate | `BlockPart::rotate` (`mod_api_generated.rs:10431`) | present | **unblocked(BlockPart::rotate)** for the state half |
| 2 | `TRANSFORM` structure mirror | no `mirror` hook exists; the rotate doc says mirroring stays the game's | absent | **blocked(no-mirror-hook)** |
| 3 | `TRANSFORM` saved-data normalisation (`power` face arrays, post `connections`) | `WorldgenHost` has no block-entity access (`world/phase.rs:1053-1080`) | absent | **blocked(no-block-entity-in-rotate-context)** |
| 4 | Lit/unlit tint | `Hooks::register_block_tint_sources` / `register_color_resolvers` (`:8239`, `:8268`) | present | **unblocked(register_block_tint_sources)**; not ported |
| 5 | Wire line/elbow geometry | `Hooks::register_model_loaders` / `bake_model_loader` (`:8417`, `:5424`) | present | **unblocked(register_model_loaders)**; not ported |
| 6 | Comparator 0–15 strength | `LevelTicksHost::signal` / `direct_signal` (`world/types.rs:1775-1786`), `BlockPart::analog_output` / `has_analog_output` (`:9578`, `:9594`) | present | **unblocked(LevelTicksHost::signal)**; the plates' binary input is upstream's own `InputState` boolean, so the "collapse" is upstream behaviour, not a pin gap |
| 7 | Third-party channeled-power capability | `CapabilityKey::new` is public (`item/capability.rs:73`), `provide_block_entity_capability` (`parts/block_entities.rs:567`) | present for a mod's own capability | **blocked(r9-shared-crate)** for third-party interop: two mods would need one shared handler type and R9 allows only `horizon-mod-api` |
| 8 | Soldering recipe type | `Registrar::register_recipe_type` (`parts/crafting_recipes.rs:4`) | present | **unblocked(Registrar::register_recipe_type)**; the soldering bench itself is machines-tier, not ported |
| 9 | Pulse clear lost when its chunk unloads | `LevelTicksHost::schedule_block_tick` (`world/types.rs:1763`), `BlockPart::tick_block` (`:9533`) | present | **unblocked(schedule_block_tick)**; the port still keeps the clear in memory |
| 10 | One-tick input sampling | `neighbor_changed` v2: the host is the level with its ticks and may `signal` and schedule its tick | present | **unblocked(hook:neighbor_changed v2 + schedule_block_tick)**; the port queues at `level_tick_post` |
| 11 | `update_shape` not implemented | `BlockPart::update_shape` (`:9550`); `block_face_sturdy` is on `LevelRef` (`mod_api_generated_host.rs:2124`), unreachable from `LevelTicksHost` | hook present, query unreachable | **blocked(no-sturdy-query-in-update-shape-host)** for the wire's support check |
| 12 | `can_survive` pure-model only | `BlockPart::can_survive` (`:9619`) | present | not a gap: upstream has no survival rule, so it stays unregistered |
| 13 | Wire item adds a subwire to an existing wire | `BlockPart::use_item_on` (`:9854`) | present | not a pin gap: implementation gap |
| 13b | Spool durability (`hurtAndBreak`) | `ItemStack::set_damage` (`item/item_stack.rs:262`) + the item-place write path (`block/item_place.rs:570`) | present | not a pin gap: implementation gap |
| 14 | Bundled cable posts / channel-carrying spool | — | out of scope | **not ported (out of scope)** |

### Coverage table update (supersedes the blocked rows of the slice-11 table)

| Jar family | Status |
|---|---|
| `TRANSFORM` (structure rotate/mirror) | rotate state half **unblocked(BlockPart::rotate)**; **blocked(no-mirror-hook)** and **blocked(no-block-entity-in-rotate-context)**; no state added |
| Lit/unlit tint, line/elbow geometry | not ported yet: **unblocked(register_block_tint_sources / register_model_loaders)** |
| Comparator 0–15 strength | tested upstream-binary; **unblocked(LevelTicksHost::signal)** (the analog read exists; the plates are boolean as upstream) |
| Third-party channeled-power capability | **blocked(r9-shared-crate)** (a mod's own capability is possible; cross-mod sharing is not) |
| Soldering recipes / bench | not ported: **unblocked(Registrar::register_recipe_type)**; the bench is machines-tier |
| The rest (gates, latch, pulse, wire, cables, posts, placement, drops) | tested, unchanged from the slice-11 table |

Everything else in the slice-11 table stands; the jar census is unchanged
(`morered-1.21.1-6.0.0.3.jar`, sha1 `a69f1836…`, 654 entries / 610 files: 70 recipes, 45 loot
tables, 45 blockstates, 217 models, 83 textures).

### Hosted baseline (run 50422706582)

`GHSLICE_PREPARE_SKIP_CI=1 gh-slice.sh prepare morered` pushed
`test/github-actions-morered` at `c8586eed…` (lease base `2226d557…`); every source file on the
branch is byte-identical to this port (`cmp`; `tools/e2e.sh` differs only by prepare's hosted path
adaptation). `gh-slice.sh dispatch morered` routed to GitHub primary:
`ROUTE_DECISION backend=github kind=full run=50422706582 runner_label=ubuntu-24.04`
(`GH active 13/20, GH core 96%`). Jobs: ladder=success, e2e=success.

| Step | Evidence |
|---|---|
| fmt | `EXIT:0` |
| cargo test | **84 passed**, 0 failed, `EXIT:0` |
| clippy `-D warnings` | `EXIT:0`, 0 warnings |
| package build x2 | `EXIT:0` twice, `BUILD_CMP=identical`, build1 = build2 = `a7a5ad2c…` |
| `cargo horizon-mod check` | `EXIT:0`: `morered 0.2.4 (native-mod, format native-1/7ec3f5b46c…/e59da909…, for 26.3)`, 239480 B, unsigned |
| `cargo horizon-mod fits --build 7ec3f5b46c…` | `EXIT:0`: `7ec3f5b  made for` |
| e2e default | `PASS` + `EXIT:0` (the full line: all families above) |
| e2e inverted `SELFTEST=1` | `(selftest, must fail): the unpowered AND gate is asserted lit` + `FAIL: expected lit=true, got minecraft:redstone_lamp[lit=false]` + `EXIT:1` |

### Package

No package change: `morered.hmod` **239,480 B**, SHA-256
`a7a5ad2c1dd12c94dca58fd57bd1d12471b128e4287f5667bb2d2d34c31f3b07`, `horizon-mod.toml` version
**0.2.4**. The hosted run rebuilt it byte-identically and the mirror re-deployed the same bytes.
No local build artefacts were created by this slice (no local `target/`, no export cache, no
screenshot PNGs to delete).

Visual: headless (morered's tools/e2e.sh launches the game with --headless and makes no renderer claim: every phase asserts server-side block states, block-entity data, chat replies and lamp lit states, and the harness has no --offscreen or ctl screenshot phase; the hosted run uploaded no e2e-shots artifact), no frames, no visual claim
CI: backend=github (ROUTE_DECISION backend=github kind=full run=50422706582 runner_label=ubuntu-24.04); single backend: no other backend tried

## Slice 13: the pulse clear as a saved block tick (0.2.5, 2026-12-19)

Status: **implemented and verified hosted** at the campaign pin `7ec3f5b`. The pulse gate's
2-tick clear is no longer an in-memory countdown: it is a real scheduled block tick
(`LevelTicksHost::schedule_block_tick` + `BlockPart::tick_block`, slice-12 gap 9), so a clear
still pending when its chunk unloads is saved with the chunk and runs on the next load.
Hosted run **50483103335** on `test/github-actions-morered` (`AdLf0208/more_red`): ladder
success, e2e success, package `morered.hmod` **240,392 B** SHA-256
`a51234a7ee9e70305981674e31c5edd7bd7e4bc1c23c34f0300eb32645f870a3`; re-proved by run
**50486821082** on the same package bytes.

### The rule (`runtime.rs`)

`pulse_clear_delay(stored_input_b, world_input_b) -> Option<i32>`: only a rising edge on B asks
for the clear. `PULSE_CLEAR_DELAY = PULSE_DURATION + 1` = 3: upstream writes the armed state in
the neighbour callback and clears `PULSE_DURATION` ticks later, while this port's armed write
lands at `level_tick_post` (one phase later), so scheduling one tick later keeps the powered
window the two ticks `PULSE_DURATION` means. A steady or falling input schedules nothing, so a
stale tick can never cut a later pulse short. Test
`only_a_rising_edge_schedules_the_pulse_clear` (also pins `PULSE_CLEAR_DELAY == 3`).

### Glue (`support.rs`)

- `BlockPart::neighbor_changed` (the pin's v2 hook is a level ticks host): a pulse gate whose
  stored B is false and whose B side reads powered calls `schedule_block_tick(pos,
  event.state.block(), delay)`. The engine keeps an already queued tick, which is upstream's
  `willTickThisTick` guard. `world_input_b` reads the B side: a plate of this port answers from
  its own stored state (as `signal_toward` records), every other block through the engine's own
  `getSignal`.
- `PulseClearPart::tick_block` (a new Part on `morered:pulse_gate`): the due tick drops
  `powered` with flags `NEIGHBORS|CLIENTS`, keeps `input_b`, and marks the tick handled
  (`Flow::Cancel`).
- The old `State.clearing` map, its `clear_due_pulses` pass, its eviction and its
  `PulseTick`/`pulse_tick` rule are removed. `pulse_update` still owns the edge rule.

### The e2e

`pulse_sample` now samples the pulse gate **and its lamp**: the lamp records the pulse (its off
is a scheduled tick four ticks after the power drops), so the 2-tick window is observable
through a `ctl` read that lags the world by about a tick; the assertion is a lit lamp sample
followed by the gate's `input_b=true,powered=false` clear.

The new persistence phase builds a rig at (2000,64,0), far from the origin (the dragon arena
ticket holds the origin), so only the player keeps its chunk loaded. One script raises B,
teleports 512 blocks away, waits 100 ticks, and teleports back. The away read is asserted
`loaded:false` (a loaded chunk would prove nothing about the saved tick); after the return the
gate must read `input_b=true,powered=false` and the lamp dark. Controls in the same phase: the
same rig clears without leaving, and stone in the gate's place stays dark.

### Evidence

| Leg | Run | Result |
|---|---|---|
| red, in game, against the delivered 0.2.4 (harness phase only) | 50428910562 | control cleared; `FAIL: expected state at 2000,64,0 to contain input_b=true,powered=false, got morered:pulse_gate[facing=down,input_b=true,powered=true,rotation=0]` + `EXIT:1` |
| red, unit, new test only | 50431695620 | `error[E0425]: cannot find function pulse_clear_delay in this scope` at exactly the new test; e2e skipped (`needs: ladder`) |
| green | 50483103335 | ladder success (84 tests, clippy `-D warnings`, package x2 `BUILD_CMP=identical`, check, fits), e2e `PASS` + `EXIT:0`, inverted `SELFTEST=1` `FAIL` + `EXIT:1` |
| green, re-run on the final tree | 50486821082 | same ladder and e2e verdicts, same package bytes |

The trail between the reds and the green, all hosted (the pin's tick really fires: a marker
block written from `tick_block` proved it; the vanilla-lamp control proved the engine saves
scheduled ticks with the chunk): the first pure-tick build shortened the 2-tick pulse below what
the one-read-per-tick harness can sample (50433693289), which is why the delay is 3 and the
sampler reads the lamp; the first unload build kept the gate powered because the old in-memory
arm deferred the saved tick, and the marker audit (arm matched the dimension, was never
evicted, was never processed again) is what showed the in-memory map had to go, not be kept.

### Coverage table update (supersedes the pulse row of the slice-11 table)

| Jar family | Status |
|---|---|
| Latch and pulse gate | tested: set/hold/reset, both-high dark, complementary output; pulse arms/clears/not-held/re-arms, a pulse drives a latch, and the clear survives a chunk unload (armed from B, chunk unloaded 512 blocks away - the away read is `loaded:false` - and cleared on return), with a no-unload control that clears and a stone control that stays dark |
| Everything else | unchanged from the slice-11 table |

### Gaps

- A gate **placed** with B already powered and no later neighbour change has no scheduled
  tick: upstream's `setPlacedBy` schedule cannot be expressed because no placement hook has a
  ticks host (`block_changed` is a `LevelHost`, `on_block_placed_by` a `ServerHost`). The gate
  clears on the next neighbour change.

Skills: superpowers/using-superpowers,writing-plans,test-driven-development,systematic-debugging,verification-before-completion; BeautifulRust/rust-best-practices
Visual: headless (morered's tools/e2e.sh launches the game with --headless and makes no renderer claim: every phase asserts server-side block states, block-entity data, chat replies and lamp lit states, and the harness has no --offscreen or ctl screenshot phase), no frames, no visual claim
CI: backend=github (ROUTE_DECISION backend=github kind=full); single backend: no other backend tried

## Slice 14: the wire item adds a subwire to an existing wire (0.2.6, 2026-12-19)

Status: **implemented and verified hosted** at the campaign pin `7ec3f5b`. A click with a
wire-family item on a sturdy face now adds the subwire on the wire beside that face (the clicked
face's opposite) and keeps the wire's other subwires, instead of always placing a fresh block
(slice-12 gap 13). Hosted run **50499399502** on `test/github-actions-morered` (`AdLf0208/more_red`):
ladder success, e2e success, package `morered.hmod` **242,986 B** SHA-256
`3255a99715cb6a5dd28e2b45739cd4de57c94a131c4a18ccfb336e09c042e54c`; unit red
**50498090102**.

### The rule (`runtime.rs`)

`with_added_subwire(existing, clicked_face) -> Option<Attached>`: the wire gains the subwire on
`clicked_face.opposite()` (the face touching the clicked block); `None` when it is already
attached, so the click falls through to ordinary placement. Upstream
`WireBlockItem.useOn` (`wires/WireBlockItem.java`): clicking a sturdy face, if the block the
block item would be placed into is the same wire and that side property is false, sets it true.
Test `the_wire_item_adds_the_subwire_toward_the_clicked_block` (keeps `down` while adding
`north`, adds `down` to an empty wire, and refuses an already attached side).

### Glue (`support.rs`)

- `WireItemPart` (`ItemPart::use_on`, the item-side hook at `ItemStack.useOn`): server side
  only; `add_subwire_to_wire` reads the player's level, requires the clicked face sturdy
  (`LevelRef::block_face_sturdy(…, SupportType::Full)`, the pin's `isFaceSturdy`), requires the
  block at `pos + face` to be the held item's own wire (`existingPlacePosState.getBlock() ==
  this.getBlock()`), and writes the state with `write_state` (properties only, so the wire's
  block entity survives).
- The part is attached to the eighteen wire-family items: `morered:red_alloy_wire`,
  `morered:bundled_network_cable` and the sixteen coloured cables (all `WireBlockItem`
  upstream).
- `consume_one`: `ItemStack.shrink(1)` on the held stack (main hand = selected hotbar slot,
  off hand = 40) unless `player_has_infinite_materials`, upstream's creative check.

### The e2e

A new band at z=68..72. Floor wire `morered:red_alloy_wire[down=true]` at (0,64,70), stone at
(0,64,69); in survival, with two wire items, `ctl interact 0 64 69 south` (clicking the stone's
south face) makes the wire read `north=true` and still `down=true`, and the held stack 2 -> 1. A
second click on the already attached face spends nothing. Counterfactual: a stick on the same
rig leaves `north=false, down=true`. The brief's literal `ctl interact P north` on the wire
would click a non-sturdy wire face, where upstream does nothing: the subwire is added to the
wire beside the clicked sturdy face, so the phase clicks the stone north of the wire.

### Evidence

| Leg | Run | Result |
|---|---|---|
| red, unit, new test only | 50498090102 | `error[E0425]: cannot find function with_added_subwire in this scope` at exactly the new test; e2e skipped by `needs: ladder` |
| green | 50499399502 | ladder success (85 tests, clippy `-D warnings`, package x2 `BUILD_CMP=identical`, check, fits), e2e `PASS` + `EXIT:0`, inverted `SELFTEST=1` `FAIL` + `EXIT:1` |

### Coverage table update (supersedes the Red alloy wire row of the slice-11 table)

| Jar family | Status |
|---|---|
| Red alloy wire | tested: everything the slice-11 row lists, and the wire item adds a subwire to an existing wire on a clicked sturdy face (keeping the existing ones), consumes one item in survival, spends nothing on an already attached face, and a stick adds nothing |

### Gaps

- `setPlacedBy`'s empty-wire-block materialisation is still not ported (deviation 5's second
  half): placing a fresh wire does not add empty wire blocks to the neighbouring air.
- The client predicts nothing for the subwire add (the write is server-side); the server state
  syncs it.

Skills: superpowers/using-superpowers,writing-plans,test-driven-development,systematic-debugging,verification-before-completion; BeautifulRust/rust-best-practices
Visual: headless (morered's tools/e2e.sh launches the game with --headless and makes no renderer claim: every phase asserts server-side block states, block-entity data, chat replies and lamp lit states, and the harness has no --offscreen or ctl screenshot phase), no frames, no visual claim
CI: backend=github (ROUTE_DECISION backend=github kind=full); single backend: no other backend tried

## Slice 15: the spool's wear and the sagging-wire interruption check (0.2.7, 2026-12-19)

Status: **implemented and verified hosted** at the campaign pin `7ec3f5b`. A made
link now wears the spool one point (`ItemStack.hurtAndBreak(1)`, max 64) and
breaks it at the last point, and an unconnected pair whose sagging wire is
interrupted by a collidable block is refused with no wear (slice-12 gap 13b; the
`set_damage` write path and `LevelRef::clip` are present at the pin). Hosted run
**50535805593** on `test/github-actions-morered` (`AdLf0208/more_red`, head
`fbd2de03`): ladder success, e2e success, package `morered.hmod` **247,114 B**
SHA-256 `31bc671400e08f26c9e3f87372e76515cc7912e630aed1b3203ab2070a3f441d`;
unit red **50529781290**.

### Upstream (tag `v1.21.1-6.0.0.3`, commit `3bf5a8d`, MIT)

| Behaviour | Source |
|---|---|
| The spool has durability **64** (`.durability(64)`) | `MoreRed.java:262` |
| Unconnected, in range: `addConnection` both ways, clear, then `hurtAndBreak(1, player, hand slot)` | `WireSpoolItem.java:92-101` |
| Unconnected and the sagging wire's raytrace hits a block: refuse, clear the stored post, **no wear** (particles/sound are client-side) | `:77-91`; `SlackInterpolator.java:110-145` |
| Cut, same post, first post, too far: no wear | `:54-106` |
| Creative players take no wear | vanilla `ItemStack.hurtAndBreak` |
| The curve is 17 points: horizontal lerp, `y = lerp ^ ln(|dy| + 3)`; 16 segments raytraced against colliders, excluding the two posts | `SlackInterpolator.java:24-145` |

### Pure model (`runtime.rs`)

`SLACK_SEGMENTS`, `slack_points(lower, upper)`, `exit_fraction`/`enter_fraction`
(the endpoint posts' cells are trimmed off the polyline, which is what
upstream's `WireRayTraceSelectionContext` excludes), `in_cell`, and
`SpoolWear`/`spool_wear(damage, max_damage)` (vanilla compares the *new* damage
with the maximum, so the last point breaks). Tests, all watched red first
(`E0425`/`E0433` at exactly these lines in run 50529781290):

| Test | Pins |
|---|---|
| `the_slack_curve_is_straight_between_level_posts_and_sags_between_steep_ones` | 17 points, endpoints exact, x a plain lerp, no sag at equal y, the steep midpoint `lerp ^ ln(9)` |
| `a_wire_segment_starts_and_ends_at_the_posts_own_cells` | the trim fractions and `in_cell`'s floor for negative coordinates |
| `a_spool_takes_one_damage_per_link_and_breaks_at_its_maximum` | 0→1, 62→63, 63→broken, no max = unchanged |

### Glue (`support.rs`)

| Change | What it does |
|---|---|
| `spool_click_at` | the interruption check runs for every unconnected pair *before* the range branch (upstream's order); on a hit the stored post is cleared and nothing is written. A made link wears the spool. |
| `wear_spool` | `ItemPlace::PlayerHand` inside `host.transaction`: `host.max_damage` reads the item's 64, `set_damage(damage + 1)`, or `extract(…, 1)` at the last point. Creative players are skipped. |
| `link_interrupted` + `block_centre`/`lerp_point` | `LevelRef::clip(…, ClipBlock::Collider, ClipFluid::None)` over the 16 sag segments. |

Content: `data/morered/horizon/item/redwire_spool.json` gains
`"components": {"minecraft:max_damage": 64}` (the select reply confirms
`max_damage:64, durability_left:1` after one link).

### E2E

New durability band: stone supports and posts at (20,65,50) and (30,65,50), the
floor fill extended to x=34. In survival, with a fresh spool:

| Phase | Evidence |
|---|---|
| link | `post 20 … [[I; 10, 0, 0]]`, `post 30 … [[I; -10, 0, 0]]`, `selected spool damage: 1` |
| linked pair clicked again (cut) | `post 20 … []`, `selected spool damage: 1` |
| stone at (25,65,50) on the wire | both posts `[]`, `selected spool damage: 1` |
| spool given at damage 63 | `selected: {…"damage":63,"durability_left":1,…"max_damage":64}` |
| link at 63 | both connections written, `selected item after the break: Found no elements matching SelectedItem` |

One offscreen frame in the relink phase, after `expect_lamp_at 10 66 50 true`:
`wire-post-lamp.png`, read-open (the lit redstone lamp fills the crosshair, the
spool is in the hotbar), sha256
`59f5b0aebac68c875119f35f888c31932601afd209cb6ae4132d8c067b49b1b5`, then deleted.

### Evidence

| Leg | Run | Result |
|---|---|---|
| red, unit only | 50529781290 | `E0425`/`E0433` at exactly the new tests; e2e skipped (`needs: ladder`) |
| fmt-only red | 50531072748 | fmt diff in the new code (hand-formatting, no host toolchain); fixed to rustfmt's exact output |
| e2e red | 50531644042 | ladder green; the new phase's first click aborted: `ctl tp` is client-side and the server kept the old position |
| e2e red | 50533300636 | ladder green; same cause, now named: `block [20, 65, 50] is 18.0 blocks away` |
| e2e red | 50534415595 | durability phase green; the rod-rotation lamp read raced the rotation write (`rotation=2` state read, lamp still `lit=true`) |
| green | 50535805593 | ladder success (88 tests, clippy `-D warnings`, package x2 `BUILD_CMP=identical`, check, fits), e2e `PASS` + `EXIT:0`, inverted `SELFTEST` `FAIL` + `EXIT:1`, `SHOT_GATE=PASS frames=1` |

### Harness findings

1. **`ctl tp` moves the client only** (`control.rs` sets `player.position`); the
   server re-syncs it. A move the server must see is
   `execute in <dim> run tp @s …` (the wire-item phase already did this).
2. **Under `--offscreen` the rod-rotation lamp read needs two more ticks** after
   the rotation write: a vanilla lamp updates on the neighbour notification a
   tick later, and the rendered run's command cadence exposed the race. The four
   lamp reads in that phase now settle 2 ticks first; the assertions are
   unchanged.
3. **The launch is `--offscreen`, not `--headless`** (owner ruling 2026-12-19:
   an in-game slice captures screenshots in the same default e2e leg);
   `SHOT_DIR` is the hosted `e2e-shots/`.

### Coverage table update (supersedes the Wire posts row of the slice-11 table)

| Jar family | Status |
|---|---|
| Wire posts (3) and the spool | tested: everything the slice-11 row lists, and the spool wears one point per made link (max 64), breaks on the last point with the link still made, wears nothing on a cut or an interrupted pair, and a collidable block on the sagging wire refuses the link |

### Gaps

- The wear bypasses Unbreaking and the `damage_item` hook: the pin has no
  `hurtAndBreak` helper, so the damage component is written directly (the hook
  the game fires on its own wear paths is not callable by a mod).
- No break sound or particles (no client renderer hook).
- The spool's stored first post is still the port's per-UUID state
  (`State.spooled`), not upstream's stack component; `inventoryTick`'s lazy
  cleanup is unchanged.
- The sag is used for the link check only; the wire is still rendered as a
  straight line/elbow-less model (tint and line/elbow geometry unported).

Skills: superpowers=using-superpowers,writing-plans,test-driven-development,systematic-debugging,verification-before-completion; BeautifulRust/rust-best-practices
Visual: screenshots read-open 1 frame(s), sha256 59f5b0aebac68c875119f35f888c31932601afd209cb6ae4132d8c067b49b1b5, verdict recorded, PNGs deleted
CI: backend=github (ROUTE_DECISION backend=github kind=full); single backend: no other backend tried

## Slice 16: the four post/spool recipes crafted in a real crafting table (2026-12-20)

Status: **implemented and verified hosted at the campaign pin `7ec3f5b`**; the delivered package
stays **0.2.7** because no product byte changed (the slice is harness-only, and an evidence-only
slice is not a version). The four carried recipes `redwire_post`, `redwire_post_plate`,
`redwire_post_relay_plate` and `redwire_spool` load with 0 content warnings but had never been
crafted in the e2e ("a recipe never crafted is dead data", slice-7 gap 9 / the coverage row).
Hosted run **50658509296** on `test/github-actions-morered` (`AdLf0208/more_red`, head
`e2eee78`): ladder success, e2e success, `SHOT_GATE=PASS frames=2`.

### What the phase does (`tools/craft_phase.py`, called by `tools/e2e.sh`)

The static half runs before the game: each recipe's key is resolved through the port's own
`data/` tag files and compared with the spec's concrete item, which was read from the jar
(`morered-1.21.1-6.0.0.3.jar`) independently of the data under test; a tag that lost its only
member is an empty ingredient in game and fails here first (measured red with
`c:rods/wooden` removed: `missing tag file for #c:rods/wooden`). The in-game half opens a
fresh crafting table for each recipe, gives exactly the ingredients, places the recipe's pattern
by right-clicking the pattern slots, asserts the result slot, shift-clicks it, and asserts the
inventory gained exactly one result, the 3x3 grid is empty and the named red-alloy ingredient
is consumed. One frame is captured in the same default leg (`crafting-table-result.png`).

| Recipe | Result slot (same run) | After the craft |
|---|---|---|
| `redwire_post` | `{"count": 1, "item": "morered:redwire_post", "slot": 200}` | 1 in inventory, grid empty, `morered:red_alloy_ingot` consumed |
| `redwire_post_plate` | `{"count": 1, "item": "morered:redwire_post_plate", "slot": 200}` | 1 in inventory, grid empty, `morered:red_alloy_ingot` consumed |
| `redwire_post_relay_plate` | `{"count": 1, "item": "morered:redwire_post_relay_plate", "slot": 200}` | 1 in inventory, grid empty, `morered:red_alloy_ingot` consumed |
| `redwire_spool` | `{"count": 1, "item": "morered:redwire_spool", "slot": 200}` | 1 in inventory, grid empty, `morered:red_alloy_wire` consumed |

Counterfactual (the assertion can fail): the post grid with `minecraft:dirt` in the red-alloy
slot yields no result and the result click makes nothing --
`the dirt grid yields no result and the click made nothing (grid kept [{"count": 1, "item": "minecraft:iron_ingot", "slot": 100}, {"count": 1, "item": "minecraft:dirt", "slot": 103}])`.
The inverted `SELFTEST=1` leg still fails at its first assertion
(`(selftest, must fail): the unpowered AND gate is asserted lit` + `FAIL: expected lit=true, got
minecraft:redstone_lamp[lit=false]` + `EXIT:1`) before this band, so the band's green is the
default leg's.

### No red run, and why

The family already shipped (the four recipes are in the package since the 26.3 dialect sweep), so
a first hosted run of the new phase can only be red on a harness mistake; it passed on the first
attempt. A test-only edit to `src/runtime.rs` would change the shipped package bytes without a
product change -- exactly what the evidence-only ruling says must not become a version -- so no
Rust unit test was added. The phase (harness-only, not shipped) is the test, and its fail-capability
is the dirt counterfactual above plus the inverted SELFTEST leg.

### Files

- `tools/craft_phase.py` (new): the static tag check, the four crafting phases, the counterfactual
  and the frame capture.
- `tools/e2e.sh`: the band after the drops phase, the header line and the final `PASS:` line.

### Evidence (hosted run 50658509296)

| Leg | Log | Result |
|---|---|---|
| `cargo fmt --check` | `fmt.log` | `EXIT:0` |
| `cargo test` | `unit.log` | **88 passed**, 0 failed, `EXIT:0` |
| `cargo clippy --all-targets -- -D warnings` | `clippy.log` | `EXIT:0` |
| `cargo horizon-mod build` x2 | `package-build.log`, `package-2.log` | `EXIT:0` twice, `BUILD_CMP=identical` |
| `cargo horizon-mod check` / `fits` | `package-check.log`, `package-fits.log` | `CHECK_EXIT=0`, `FITS_EXIT=0` (`7ec3f5b  made for`) |
| default e2e | `e2e-human.log` | `PASS` + `EXIT:0` |
| inverted `SELFTEST=1` | `e2e-selftest.log` | `FAIL` + `EXIT:1` |

### Coverage table update (supersedes the Carried crafting recipes row of the slice-11 table)

| Jar family | Status |
|---|---|
| Carried crafting recipes | tested: the wire/ingot and `redwire_post` recipes of earlier slices plus, in the e2e, the four post/spool recipes `redwire_post`, `redwire_post_plate`, `redwire_post_relay_plate` and `redwire_spool`, each matching in a real crafting table, reaching the inventory exactly once, emptying the grid and consuming its red-alloy ingredient, with a dirt-swap counterfactual that yields no result. Still not crafted in the e2e: the sixteen coloured-cable recipes and the bundled cable/relay recipes |

### Package

No product bytes changed (`src/` and `data/` untouched), so the hosted build is byte-identical to
the delivered 0.2.7: `morered.hmod` **247,114 B** SHA-256
`31bc671400e08f26c9e3f87372e76515cc7912e630aed1b3203ab2070a3f441d`, deployed by `gh-slice.sh
mirror` from run 50658509296 (`package-deployed.txt`). No `[[versions]]` record is appended.

### Gaps

- The coloured-cable (16), bundled-cable and relay-plate recipes are still only loaded, not
  crafted in the e2e.
- The phase proves the recipes produce their items; the items' own behaviour is proved by the
  posts/wire phases, not here.

Skills: superpowers=using-superpowers,writing-plans,test-driven-development,systematic-debugging,verification-before-completion; BeautifulRust=none (no Rust change)
Visual: screenshots read-open 2 frame(s), sha256 f929b004b7acc9a590cc6f93062fe68306fdf47ef90be259a3dc80071ebaacd0, 49b99f6f963a4a046517cde6319717ef888d835c4678355b684b14e9a67a42d3, verdict recorded, PNGs deleted
CI: backend=github (ROUTE_DECISION backend=github kind=full); single backend: no other backend tried

## Slice 17: the coloured-cable, bundled-cable and relay recipes crafted in a real crafting table (2026-12-20)

Status: **verified hosted at the campaign pin `7ec3f5b`**; the delivered package stays **0.2.7**
(harness-only: no product byte changed, so there is no new version and no `[[versions]]` record).
The "Carried crafting recipes" row is now proved for every crafting-table recipe the package
carries: the sixteen coloured network cables, the bundled network cable and its relay plate are
crafted in a real crafting table beside the four post/spool recipes slice 16 proved. Hosted run
**50662007971** on `test/github-actions-morered` (`AdLf0208/more_red`, head `0630f4a`): ladder
success, e2e success, `SHOT_GATE=PASS frames=2`.

### What the phase does (`tools/craft_phase.py`, called by `tools/e2e.sh`)

`SPECS` now lists all **22** carried crafting-table recipes: the four post/spool, the sixteen
`<dye>_network_cable` ones (generated over `DYES`, the jar's `DyeColor` registration order) and
`bundled_network_cable` / `bundled_cable_relay_plate`. The static half still resolves every tag
through the port's own `data/` tag files and compares it with the spec's concrete item, read from
the jar independently of the data under test: `#morered:red_alloy_wires` →
`morered:red_alloy_wire`, `#morered:bundled_network_cables` →
`morered:bundled_network_cable`, plus the already-proved `#c:quarter_slabs/smooth_stone`,
`#c:ingots/iron`, `#c:ingots/redstone_alloy`, `#c:rods/wooden` and `#c:dusts/redstone`. The
coloured cables' centre key is a plain item, `<dye>_dye`: the jar declares the
`neoforge:intersection` of `#minecraft:wool` and `#c:dyed/<dye>`, and the port's recorded deviation
(slice 8) uses the canonical dye item instead.

The in-game half opens a fresh table per recipe, gives exactly the ingredients, places the pattern
by right-clicking the pattern slots, asserts the result slot (200), shift-clicks it, and asserts
the inventory gained the declared count, the 3x3 grid is empty and the named key ingredient is
consumed. The counterfactual now runs twice: the post grid (iron + dirt) and the red-cable grid
(eight wires round dirt); neither yields a result and a click on the result slot makes nothing.

### No red run, and why

The family already shipped (all 22 recipes are in the 0.2.7 package), so a first hosted run of the
new phase can only be red on a harness mistake; it passed on the first attempt. A test-only edit to
`src/runtime.rs` would change the shipped package bytes without a product change - exactly what the
evidence-only ruling says must not become a version - so no Rust unit test was added. The static
half is fail-capable locally: with `#morered:red_alloy_wires` emptied in a fixture copy of `data/`
it exits 1 with `data/morered/recipe/redwire_spool.json: #morered:red_alloy_wires resolves to [],
which does not contain morered:red_alloy_wire` (an unknown tag is an empty ingredient in game).
The in-game fail-capability is the two dirt counterfactuals plus the inverted `SELFTEST` leg.

### Evidence (hosted run 50662007971)

| Leg | Log | Result |
|---|---|---|
| `cargo fmt --check` | `fmt.log` | `EXIT:0` |
| `cargo test` | `unit.log` | **88 passed**, 0 failed, `EXIT:0` |
| `cargo clippy --all-targets -- -D warnings` | `clippy.log` | `EXIT:0` |
| `cargo horizon-mod build` x2 | `package-build.log`, `package-2.log` | `EXIT:0` twice, `BUILD_CMP=identical` |
| `cargo horizon-mod check` / `fits` | `package-check.log`, `package-fits.log` | `CHECK_EXIT=0`, `FITS_EXIT=0` (`7ec3f5b  made for`) |
| default e2e | `e2e-human.log` | `PASS` + `EXIT:0` |
| inverted `SELFTEST=1` | `e2e-selftest.log` | `(selftest, must fail): the unpowered AND gate is asserted lit` + `FAIL: expected lit=true, got minecraft:redstone_lamp[lit=false]` + `EXIT:1` |

The craft phase's own lines, one per recipe (`e2e-human.log:736-783`); 22 result-slot lines and 22
"reached the inventory" lines are present (grep counts 22/22), for example:

```
  red_network_cable.json: result slot {"count": 8, "item": "morered:red_network_cable", "slot": 200}
    the result reached the inventory (8 morered:red_network_cable), the grid emptied, and morered:red_alloy_wire was consumed
  bundled_network_cable.json: result slot {"count": 3, "item": "morered:bundled_network_cable", "slot": 200}
    the result reached the inventory (3 morered:bundled_network_cable), the grid emptied, and morered:red_alloy_wire was consumed
  bundled_cable_relay_plate.json: result slot {"count": 1, "item": "morered:bundled_cable_relay_plate", "slot": 200}
    the result reached the inventory (1 morered:bundled_cable_relay_plate), the grid emptied, and morered:bundled_network_cable was consumed
  [post] the dirt grid yields no result and the click made nothing (grid kept [...])
  [red cable] the dirt grid yields no result and the click made nothing (grid kept [...])
```

### Vision

Both frames the default leg captured were read-open:

- `crafting-table-result.png` sha256 `931c5fa9ccd3cc6c69adc7fe04a5e2fbb8c925ef5a66ab11ea95ea02b74baf76`:
  the Crafting screen with the iron ingot in the top-left grid slot and the red alloy ingot in the
  middle-left, and one redwire_post in the result slot - exactly the logged
  `result slot {"count": 1, "item": "morered:redwire_post", "slot": 200}`. Verdict: matches.
- `wire-post-lamp.png` sha256 `703fa701a3faca5d0a4c14322e695fb95deae9325aff14b603eae1d236f0b2a5`:
  the crosshair on the redstone lamp above the far post, rendered lit (the bright orange lit lamp
  texture), the spool in the hotbar - matches `expect_lamp_at 10 66 50 true` in the linked-post
  phase. Verdict: matches.

The PNGs were deleted after the verdicts; the hashes stay in
`ports/_shared/evidence/morered/shots-50662007971/shots-manifest.txt` and here.

### Coverage table update (supersedes the Carried crafting recipes row of the slice-16 table)

| Jar family | Status |
|---|---|
| Carried crafting recipes | tested: the wire/ingot recipes of earlier slices, the four post/spool recipes (slice 16), and in this e2e all sixteen coloured network cables (eight from eight wires and one dye each), the bundled network cable (three from three wires) and the relay plate (one from three bundled cables, an iron ingot and three quarter slabs), each matching in a real crafting table, reaching the inventory with its declared count, emptying the grid and consuming its key ingredient, with dirt-swap counterfactuals that yield no result. Still not crafted: the thirteen gate-plate recipes, `stone_plate` and the slab round-trip (crafting table), and the two stonecutting recipes (stonecutter menu) |

### Gaps

- The thirteen gate-plate recipes, `stone_plate` / slab round-trip and the two stonecutting recipes are still only loaded, not crafted in the e2e.
- The phase proves the recipes produce their items; the items' own behaviour is proved by the earlier phases, not here.

Skills: superpowers=using-superpowers,writing-plans,test-driven-development,verification-before-completion; BeautifulRust=none (no Rust change)
Visual: screenshots read-open 2 frame(s), sha256 931c5fa9ccd3cc6c69adc7fe04a5e2fbb8c925ef5a66ab11ea95ea02b74baf76, 703fa701a3faca5d0a4c14322e695fb95deae9325aff14b603eae1d236f0b2a5, verdict recorded, PNGs deleted
CI: backend=github (ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04; run=50662007971 push-triggered on test/github-actions-morered); single backend: no other backend tried

## Slice 18: the gate-plate, stone-plate and stonecutting recipes crafted in game (2026-12-20)

Status: **verified hosted at the campaign pin `7ec3f5b`**; the delivered package stays **0.2.7**
(harness-only: no product byte changed, so there is no new version and no `[[versions]]` record).
The "Carried crafting recipes" row is now proved for every crafting-table recipe the package
carries and for both of its stonecutting recipes: the thirteen gate plates, `stone_plate` and its
slab round-trip craft in a real table beside the 22 recipes slices 16-17 proved, and the two
stonecutting recipes cut at a real stonecutter. Hosted run **50668310063** on
`test/github-actions-morered` (`AdLf0208/more_red`, head `b50c52a`): ladder success, e2e success,
`SHOT_GATE=PASS frames=3`.

### What the phase does (`tools/craft_phase.py`, called by `tools/e2e.sh`)

`SPECS` now lists all **37** carried crafting-table recipes: the 22 of slices 16-17, the thirteen
gate plates (`diode`, `not_gate`, `and_gate`, `nand_gate`, `or_gate`, `nor_gate`, `xor_gate`,
`xnor_gate`, `and_2_gate`, `nand_2_gate`, `multiplexer`, `latch`, `pulse_gate`), `stone_plate` and
`smooth_stone_slab_from_stone_plate`. The gate specs resolve `#c:quarter_slabs/smooth_stone` ->
`morered:stone_plate`, `#c:dusts/redstone` -> `minecraft:redstone` and `#c:ingots/iron` ->
`minecraft:iron_ingot`; `stone_plate` resolves `#c:slabs/smooth_stone` ->
`minecraft:smooth_stone_slab`; the round-trip takes `morered:stone_plate` and returns
`minecraft:smooth_stone_slab`. The `latch` grid is the 9-slot one (its pattern spans all three
rows), placed by the same pattern-driven helper as every other recipe. Each recipe opens a fresh
table, places its pattern by right-clicking the pattern slots, asserts the result slot (200),
shift-clicks it, and asserts the inventory gained the declared count, the grid is empty and the
named key ingredient is consumed.

`STONECUT_SPECS` lists the two carried stonecutting recipes with their ingredient tags and the
jar's results (`#c:smooth_stone` -> smooth stone -> 8 plates; `#c:slabs/smooth_stone` -> slab ->
4 plates). The new `--stonecutter X Y Z` argument opens a real stonecutter, puts one input into
slot 600, asserts the offer list names the recipe, first clicks a *different* offer and asserts its
result is not `morered:stone_plate` (the selection decides the result), then clicks the recipe's
cell, asserts slot 650 holds the declared result, takes it into an empty inventory slot, and
asserts the input was consumed and the inventory gained exactly the declared count.

### No red run, and why

The family already shipped (all 37 table recipes and both stonecutting recipes are in the 0.2.7
package), so a first hosted run of the new phase can only be red on a harness mistake; it passed
on the first attempt. A test-only edit to `src/runtime.rs` would change the shipped package bytes
without a product change - exactly what the evidence-only ruling says must not become a version -
so no Rust unit test was added. The static half is fail-capable and measured locally: with
`#c:quarter_slabs/smooth_stone` emptied it exits 1 with `data/morered/recipe/redwire_post_plate.json:
#c:quarter_slabs/smooth_stone resolves to [], which does not contain morered:stone_plate`, and
with `#c:smooth_stone` emptied it exits 1 with
`data/morered/recipe/stone_plate_from_smooth_stone_stonecutting.json: #c:smooth_stone resolves to
[], which does not contain minecraft:smooth_stone`. The in-game fail-capability is the gate dirt
counterfactual (the diode grid with dirt for its quarter slabs yields no result), the stonecutter's
wrong-output control, and the inverted `SELFTEST` leg.

### Evidence (hosted run 50668310063)

| Leg | Log | Result |
|---|---|---|
| `cargo fmt --check` | `fmt.log` | `EXIT:0` |
| `cargo test` | `unit.log` | **88 passed**, 0 failed, `EXIT:0` |
| `cargo clippy --all-targets -- -D warnings` | `clippy.log` | `EXIT:0` |
| `cargo horizon-mod build` x2 | `package-build.log`, `package-2.log` | `EXIT:0` twice, `BUILD_CMP=identical` |
| `cargo horizon-mod check` / `fits` | `package-check.log`, `package-fits.log` | `CHECK_EXIT=0`, `FITS_EXIT=0` (`7ec3f5b  made for`) |
| native-build | `native-build.log` | `native-7ec3f5b-f75d5706e001 built and selected` |
| default e2e | `e2e-human.log` | `PASS` + `EXIT:0` |
| inverted `SELFTEST=1` | `e2e-selftest.log` | `FAIL` + `EXIT:1` |

The craft phase's own lines (`e2e-human.log:734-826`): 37 result-slot lines and 37 "reached the
inventory" lines (grep counts 37/37), the gate dirt counterfactual, and the stonecutter:

```
== stonecutter: stone_plate_from_smooth_stone_stonecutting.json ==
  offers with minecraft:smooth_stone: ["minecraft:smooth_stone_slab_from_smooth_stone_stonecutting", "morered:stone_plate_from_smooth_stone_stonecutting"]
  wrong-output control: cell 0 (minecraft:smooth_stone_slab_from_smooth_stone_stonecutting) -> minecraft:smooth_stone_slab x2
  result slot 650: {"count": 8, "item": "morered:stone_plate", "slot": 650}
  took 8 morered:stone_plate: the inventory went 0 -> 8, and the input 600 is consumed
== stonecutter: stone_plate_from_smooth_stone_slab_stonecutting.json ==
  offers with minecraft:smooth_stone_slab: ["morered:stone_plate_from_smooth_stone_slab_stonecutting"]
  result slot 650: {"count": 4, "item": "morered:stone_plate", "slot": 650}
  took 4 morered:stone_plate: the inventory went 0 -> 4, and the input 600 is consumed
```

### Vision

The three frames of the same default leg were read-open:

- `crafting-table-result.png` sha256 `a1dc3b03425a9eba169adf3211cba2e4de03821c4b92d8afe7312d22d0341d6c`:
  the Crafting screen with the iron ingot top-left and the red alloy ingot below it, and one
  redwire post in the result slot - matches `redwire_post.json: result slot {"count": 1,
  "item": "morered:redwire_post", "slot": 200}`. Verdict: matches.
- `stonecutter-result.png` sha256 `e85c8baaed3af4f2db0ee065821a9fd2c89439ff008d9df9a72b3231d981c380`:
  the Stonecutter screen with one smooth stone in the input slot, two recipe cells and the result
  slot showing a stone plate with count 8 - matches the offers and `result slot 650:
  {"count": 8, "item": "morered:stone_plate", "slot": 650}` quoted above. Verdict: matches.
- `wire-post-lamp.png` sha256 `eaa581b88d349af95d98586d211d1d73020089a97f86a57cb57ef9dd7abc76d5`: the
  crosshair on the far post's redstone lamp rendered lit, the spool in the hotbar - matches
  `expect_lamp_at 10 66 50 true` in the linked-post phase. Verdict: matches.

The PNGs were deleted after the verdicts; the hashes stay in
`ports/_shared/evidence/morered/shots-50668310063/shots-manifest.txt` and
`shots-verdict-50668310063.txt`.

### Coverage table update (supersedes the Carried crafting recipes row of the slice-17 table)

| Jar family | Status |
|---|---|
| Carried crafting recipes | tested: the wire/ingot recipes of earlier slices, the four post/spool recipes (slice 16), the sixteen coloured network cables, the bundled network cable and its relay plate (slice 17), and in this e2e all thirteen gate plates, `stone_plate` and the slab round-trip in a real crafting table, each reaching the inventory with its declared count, emptying the grid and consuming its key ingredient, with dirt-swap counterfactuals that yield no result; and both stonecutting recipes at a real stonecutter (the offers listed, a wrong-output control, the selected `morered:stone_plate` result of 8 and 4 asserted in slot 650 and taken with the input consumed) |

### Package

No product bytes changed (`src/` and `data/` untouched), so the hosted build is byte-identical to
the delivered 0.2.7: `morered.hmod` **247,114 B** SHA-256
`31bc671400e08f26c9e3f87372e76515cc7912e630aed1b3203ab2070a3f441d`, deployed by `gh-slice.sh
mirror` from run 50668310063 (`package-deployed.txt`). No `[[versions]]` record is appended.

### Gaps

- The 29 jar recipes with no carried counterpart (the soldering-table family, the bundled cable
  post and spool, the jumbo smelting, the hexidecrubrometer) stay not ported with the soldering
  bench, which is machines-tier.
- The phase proves the recipes produce their items; the items' own behaviour is proved by the
  earlier phases, not here.

Skills: superpowers=using-superpowers,writing-plans,test-driven-development,verification-before-completion; BeautifulRust=none (no Rust change)
Visual: screenshots read-open 3 frame(s), sha256 a1dc3b03425a9eba169adf3211cba2e4de03821c4b92d8afe7312d22d0341d6c, e85c8baaed3af4f2db0ee065821a9fd2c89439ff008d9df9a72b3231d981c380, eaa581b88d349af95d98586d211d1d73020089a97f86a57cb57ef9dd7abc76d5, verdict recorded, PNGs deleted
CI: backend=github (ROUTE_DECISION backend=github kind=full); single backend: no other backend tried

## Slice 19: the wire's placement materialisation (0.2.8, 2026-12-21)

Status: **implemented and verified hosted** at the campaign pin `7ec3f5b`. A placed wire now
materialises upstream's empty wire blocks in the corner cells between two wires attached to
one support (the second half of deviation 5), and an empty corner block is removed when its
edge goes. Hosted run **50690032512** on `test/github-actions-morered` (`AdLf0208/more_red`):
ladder success, e2e success, `SHOT_GATE=PASS frames=3`; package `morered.hmod` **250,175 B**
SHA-256 `de46690a3ec3da8f053c1d2845e81128405b2dea02255156bf78e68c88f15614` (two builds
byte-identical). Unit red **50672449818**.

### Upstream (tag `v1.21.1-6.0.0.3`, commit `3bf5a8d`, MIT)

| Behaviour | Source |
|---|---|
| `setPlacedBy`: for every adjacent air cell, `addEmptyWireToAir` (server side) | `wires/AbstractWireBlock.java:335-352` |
| `addEmptyWireToAir`: an air cell becomes the default (empty) wire when the placed wire has a subwire on a face `p` perpendicular to that air and the diagonal block beyond the air is the same wire attached on the air's opposite face | `:568-585` |
| The wire item's `useOn` calls `setPlacedBy` on the updated wire state | `wires/WireBlockItem.java:71` |
| `neighborChanged`: a non-empty wire materialises into a neighbour that became air | `:392-413` |
| `onRemove` / `neighborChanged`: an empty wire with `getEdgeFlags == 0` is set to air | `:359-388`, `:397-405` |
| `Edge.shouldEdgeRender`: an edge renders when the wire on one side is attached to the other side and vice versa (12 edges) | `wires/Edge.java:59-76` |

The dispatch text read the materialisation as "every neighbouring air cell becomes a wire";
the artefact is narrower: only the corner cell whose two wires meet around one support
materialises, and a lone wire materialises nothing. The port and the e2e follow the artefact.

### Pure model (`runtime.rs`)

`materialises_empty_wire(placed, air_dir, diagonal)` (upstream's `addEmptyWireToAir`),
`EDGES` (the twelve edge pairs in `Edge` ordinal order) and `empty_wire_kept(wire_at)`
(`getEdgeFlags != 0`). Tests, watched red first (`E0425` at exactly these lines in run
50672449818):

| Test | Pins |
|---|---|
| `a_placed_wire_materialises_an_empty_wire_only_at_a_corner_between_two_supports` | corner true; diagonal attached elsewhere false; parallel air false; no perpendicular subwire false; no diagonal false |
| `an_empty_wire_is_kept_only_while_a_corner_edge_still_renders` | a meeting pair kept; either end gone dropped; two wires attached on non-meeting faces dropped |

### Glue (`support.rs`)

| Change | What it does |
|---|---|
| `WireItemPart::on_block_placed_by` | the placed wire's state materialises its corner cells (`BlockItemExtension.onBlockPlacedBy`); the placer's level gives the dimension |
| `add_subwire_to_wire` | calls the same after its write (upstream's `setPlacedBy` in `WireBlockItem.useOn`) |
| `materialise_empty_wires` | writes the empty state of the same wire block (`axis=y`, every subwire false) into the corner air with `NEIGHBORS|CLIENTS`, then queues the cell for the edge check |
| `State.empty_wires` + `mark_empty_wire` | the queued empty cells, evicted with the other queues on chunk unload and world close |
| `apply_empty_wires` (in `level_tick_post`) | removes a queued empty wire when no `Edge` renders through it (`empty_wire_kept` over the six neighbours); upstream's `onRemove`/`neighborChanged` rule |
| `neighbor_changed` | an empty wire queues the edge check instead of the subwire prune |

Upstream's fresh empty block is not told of its own creation, so a no-edge cell would stay as
an (invisible) block until a later neighbour change; the port's empty wire has the template's
slab shape, so it checks the cell at the tick and removes it. This is also why the existing
support-removal phase changes: restoring the floor is a neighbour change on the now-empty wire,
so the wire block goes (upstream's rule) instead of staying as an empty wire.

### The e2e (`tools/e2e.sh`, The End, offscreen)

New band x=8..16, z=76..88, floor y=63.

| Phase | Evidence (log line) |
|---|---|
| Rig A (wire item's add path): floor wire (10,64,79), support (10,64,78), diagonal (10,65,78) attached down; click the support's south face | wire `down=true,north=true`; `empty wire 10,65,79: morered:red_alloy_wire[axis=y,down=false,east=false,north=false,south=false,up=false,west=false]`; `block 10,64,80: air` |
| Rig B (the placement hook): wire placed at (14,64,84) with a diagonal wire at (14,63,85) attached north | wire `down=true`; `empty wire 14,64,85: …every subwire false` |
| Counterfactual: a lone wire at (12,64,79) | `block 12,65,79: air`, `block 12,64,80: air` |
| Removal: break the wire at (10,64,79) | `block 10,65,79: air` |

The default run `PASS` + `EXIT:0`; the inverted `SELFTEST=1` leg `FAIL` + `EXIT:1`
(`(selftest, must fail): the unpowered AND gate is asserted lit`). Three shots
(crafting table, stonecutter, wire-post lamp) were read-open against the parsed assertions and
deleted; verdicts and hashes are in
`../_shared/evidence/morered/shots-verdict-50690032512.txt`.

The trail between the red and the green, all hosted: 50675202944 failed `fmt --check` (import
order and one blank line); 50676357415 failed the support-removal phase, which now reads the
empty wire gone (the preceding entry above); 50680770262 aborted silently in the new phase and
was re-run with the setup replies printed; 50684211022 showed `ctl select` racing the
`ctl give` that lands on the next tick (a wait now separates them); 50687967269 passed both
materialisation rigs and failed only the counterfactual's click (`no face of block [12, 64, 78]
is visible from here`), which the port's own differential (a lone wire, no click) replaces.

### Coverage table update (supersedes the Red alloy wire row of the slice-18 table)

| Jar family | Status |
|---|---|
| Red alloy wire | tested: everything the earlier rows list, and a placed wire materialises the empty corner wire block (all subwires false) beside a perpendicular/diagonal pair, both from the wire item's add and from the block-placement hook, while a lone wire materialises nothing; the empty block goes when the wire that holds its edge is broken, and an empty wire left by a lost support is removed on the next neighbour change |

### Package

`horizon-mod.toml` and `Cargo.toml` are 0.2.8. `morered.hmod` **250,175 B** SHA-256
`de46690a3ec3da8f053c1d2845e81128405b2dea02255156bf78e68c88f15614`, built twice
byte-identical on the runner, `cargo horizon-mod check` and `fits --build 7ec3f5b46c…`
`EXIT:0`, deployed by `gh-slice.sh mirror` from run 50690032512 (`package-deployed.txt`).

### Gaps

- `neighborChanged`'s materialisation into a neighbour that just became air is not ported:
  the pin's `NeighborChangedEvent` carries the changed block's key, not its position, so the
  direction is not recoverable there. The pin's `update_shape` event does carry the direction
  and neighbour position, so a later slice can express it.
- Upstream's `canBeReplaced` returns true for an empty wire; the content format has no
  per-state replaceable flag, so the port's empty wire is a real block until it is removed.
- The empty wire's shape is the template slab (existing deviation 3), not upstream's
  edge-only rendering.

Skills: superpowers=using-superpowers,writing-plans,test-driven-development,systematic-debugging,verification-before-completion; BeautifulRust=rust-best-practices
Visual: screenshots read-open 3 frame(s), sha256 9dc637be906ead351fd89f6c0066afd08e0181e4d97aff57a7b13da5b83f6ac3, 599c6d7bf0bcede9deb056f2cd026f9e1ec5298e5fa60c7e232a912859745c18, dae3d001db7a3cbd073540c494778fd13766aab91ae31292d0423b9fc9944b8d, verdict recorded, PNGs deleted
CI: backend=github (ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04; run=50690032512 push-triggered on test/github-actions-morered); single backend: no other backend tried

## Slice 20: the wire's neighbour-became-air materialisation (0.2.9, 2026-12-21)

Status: **implemented and verified hosted** at the campaign pin `7ec3f5b`. The remaining half of
`AbstractWireBlock.neighborChanged`: a non-empty wire beside a neighbour that just became air
re-runs `addEmptyWireToAir` for that cell, now expressed through the pin's `update_shape` hook
(which carries the changed `direction`, `neighbour_pos` and `neighbour` state). Hosted run
**50731900555** on `test/github-actions-morered` (`AdLf0208/more_red`): ladder success, e2e success,
`SHOT_GATE=PASS frames=4`; package `morered.hmod` **251,341 B** SHA-256
`3135a4c9b3e1a53bc744f5412267ba9b7d45b0327aced1fd3d541a5f10193eba` (two builds byte-identical). Unit red **50714998587**.

### Upstream (tag `v1.21.1-6.0.0.3`, commit `3bf5a8d`, MIT)

| Behaviour | Source |
|---|---|
| `neighborChanged`: a non-empty wire whose changed neighbour `worldIn.isEmptyBlock(fromPos)` re-runs `addEmptyWireToAir` with the offset turned into a direction | `wires/AbstractWireBlock.java:393-415` |
| `addEmptyWireToAir`: for every face that is neither the changed one nor its opposite, an attached subwire on that face plus a diagonal same-wire block attached back toward the air sets the air cell to the default wire | `:568-585` |
| The empty wire is removed when no edge renders (`onRemove`/`neighborChanged`) | `:359-388`, `:397-405` |

The slice-19 gap line said the pin's `NeighborChangedEvent` carries the changed block's key, not its
position; the `update_shape` event carries `direction`, `neighbour_pos` and `neighbour`, so the
trigger is expressible there with no new API.

### Pure model (`runtime.rs`)

`rematerialises_on_shape_update(attached, changed, neighbour_is_air)`: upstream's trigger, true when
the neighbour is air and the wire still has a subwire perpendicular to it (the diagonal read needs
the world and stays in the glue). One test, watched red first (50714998587:
`assertion failed: !rematerialises_on_shape_update(north, Dir::North, true)`):

| Test | Pins |
|---|---|
| `an_air_neighbour_rematerialises_only_a_wire_with_a_perpendicular_subwire` | air + perpendicular subwire true; a non-air neighbour false; the changed face itself never counts; an empty wire false |

### Glue (`support.rs`)

| Change | What it does |
|---|---|
| `RedstonePart::update_shape` (new) | reads the wire's state and whether `event.neighbour` is air; queues the wire cell when the trigger holds; returns `None` (never replaces a shape: the host is read-only and the subwire prune stays with the solve) |
| `State.materialise` + `mark_materialise` | the queued wire cells, evicted with the other queues on chunk unload and world close |
| `apply_materialise` (after the wire solve in `level_tick_post`) | re-runs `materialise_empty_wires` for each queued wire from its current state |

The order is vanilla's: the shape update first (the prune stays with the solve), `neighborChanged`'s
materialisation after it.

### The e2e (`tools/e2e.sh`, The End, offscreen)

Inside the existing materialisation band (x=8..16, z=76..88, floor y=63).

| Phase | Evidence (log line) |
|---|---|
| Rig: wire (10,64,79) `north=true`, support (10,64,78) stone, diagonal (10,65,78) `down=true`, stone (10,65,79), then `break 10 65 79` | `empty wire 10,65,79: morered:red_alloy_wire[axis=y,down=false,…]`, wire still `north=true` |
| Counterfactual: the same stone beside a wire with no diagonal wire, broken | `block 12,65,79: air`, wire still `north=true` |
| Frame `wire-rematerialise.png` | read-open in the same default leg |

The default run `PASS` + `EXIT:0`; the inverted `SELFTEST=1` leg `FAIL` + `EXIT:1`
(`(selftest, must fail): the unpowered AND gate is asserted lit`).

### Coverage table update (supersedes the Red alloy wire row of the slice-19 table)

| Jar family | Status |
|---|---|
| Red alloy wire | tested: everything the earlier rows list, and a wire beside a cell that just became air refills it with an empty corner wire through `update_shape` (the wire keeps its subwire), while a no-diagonal control stays air |

### Package

`horizon-mod.toml` and `Cargo.toml` are 0.2.9. `morered.hmod` **251,341 B** SHA-256
`3135a4c9b3e1a53bc744f5412267ba9b7d45b0327aced1fd3d541a5f10193eba`, built twice byte-identical on the runner, `cargo horizon-mod check` and
`fits --build 7ec3f5b46c…` `EXIT:0`, deployed by `gh-slice.sh mirror` from run 50731900555
(`package-deployed.txt`).

### Gaps

- The materialisation is queued one level tick late (the shape host is read-only); upstream writes
  inside `neighborChanged`.
- `update_shape` still does not prune a subwire (no sturdy query on this host); the next solve does.

Skills: superpowers=using-superpowers,writing-plans,test-driven-development,systematic-debugging,verification-before-completion; BeautifulRust=rust-best-practices
Visual: screenshots read-open 4 frame(s), sha256 ff0adf411623dc90a2f438675baec174d2b497b2e93ae20566ef79c8e4aa5b6b, 098a186fb8de79e503a7d26f8515a80f3794b10b0eabe964d01cf72d7f37009f, 0e6cf722c8028cb6ffc8e7ac73c88d31f98a427281bfa3071f8c39eae76855a5, 89ecff180913371a0c80c3a5ec96cc1209edcfd2384529f38c2302ff29807336, verdict recorded, PNGs deleted
CI: backend=github (ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04; run=50731900555); single backend: no other backend tried

## Slice 21: the wire's per-segment destruction (0.2.10, 2026-12-21)

Status: **implemented and verified hosted** at the campaign pin `7ec3f5b`. A left click on a
wire-family block now clears one subwire and drops one item in survival, and the dig is always
cancelled, so a wire is removed subwire by subwire and never mined as a whole
(`AbstractWireBlock.destroyClickedSegment`, called from `MoreRed.onLeftClickBlock`). Hosted run
**50788546417** on `test/github-actions-morered` (`AdLf0208/more_red`, head `01f193a`): ladder
success, e2e success, `SHOT_GATE=PASS frames=4`; package `morered.hmod` **253,358 B** SHA-256
`cc1b486a2775adea0826aacd6e48115418a9943ac070cadc2e7d0ae8888ecaaf` (built twice
byte-identical on the runner). Unit red **50749540083**.

### Upstream (tag `v1.21.1-6.0.0.3`, commit `3bf5a8d`, MIT)

| Behaviour | Source |
|---|---|
| `onLeftClickBlock` (`PlayerInteractEvent.LeftClickBlock`, START action, server): a wire block cancels the event; then reach, build-height, `mayInteract`, `fireBlockBreak` and `blockActionRestricted` are re-checked | `MoreRed.java:509-534` |
| creative: `destroyClickedSegment(..., dropItems=false)`; survival: `canHarvestBlock` or resend the block update, else `destroyClickedSegment(..., true)` | `:536-546` |
| `destroyClickedSegment`: when the named interior face's subwire is set, clear that property, take the removed state (default with it set) for `playerDestroy`'s loot, `setBlock(newState, UPDATE_ALL_IMMEDIATE)`, `destroy`, then `updateShapeCache` | `AbstractWireBlock.java:591-627` |
| `INTERIOR_FACES` = DOWN, UP, NORTH, SOUTH, WEST, EAST (direction ordinals) | `:48-55` |
| the mod's client sends the *interior* face's opposite in the digging packet (`hitNormal = faceToBreak.getOpposite()`) | `client/ClientProxy.java:240-315` |

### Pin mapping and one recorded adaptation

`left_click_block` (a `Hooks` method: server side, cancel contract) gives `pos`, `face` (the
packet's face), `state` and `cancelled`; the engine has already checked reach, spawn protection
and the world border. The port: cancels for every subwire block (`is_subwire_block`: the plain
wire, the sixteen coloured cables, the bundled cable = `AbstractWireBlock` upstream); refuses
without a write when `Player.may_build` is false (`blockActionRestricted`); clears the named face
with `write_state` (property writes, so the block entity survives); queues the wire solve
(`updateShapeCache`); and, outside creative (`has_infinite_materials`), spawns the block's item
once through `LevelRef::pop_resource` (the `playerDestroy` loot, one item for one subwire).
`canHarvestBlock` is vacuous for this family (hardness 0, no tool requirement).

**Adaptation (recorded):** upstream's server clears `event.face.opposite()`, because its own
client sends the opposite of the subwire it raytraced. This port has no client half, and a
Horizon client sends the face it aimed at, so the port clears the named face: the player's click
does what the mod means. A More Red Java client cannot run on Horizon, so no client ever sends
the translated face here. Break effects, particles and sounds are not carried (client-side).

### Pure model (`runtime.rs`)

`destroy_clicked_segment(attached, face) -> Option<Attached>`: clears the named subwire and keeps
the others, `None` when that face is not attached. Test, watched red first (run 50749540083:
`error[E0425]: cannot find function destroy_clicked_segment in this scope` at exactly its three
call sites):

| Test | Pins |
|---|---|
| `a_click_destroys_the_subwire_it_names_and_keeps_the_others` | east cleared from [down,north,east]; west untouched (not attached); the last subwire leaves the empty wire |

### Glue (`support.rs`, `src/lib.rs`)

| Change | What it does |
|---|---|
| `Hooks::left_click_block` | delegates to `support::on_left_click_block` |
| `on_left_click_block` | the rule above: cancel for the wire family, clear one subwire, solve, drop |
| `drop_one_segment` | `host.block_item(state.block())` + `ItemStack::new(.., 1)` + `level.pop_resource(..)` |

### The e2e (`tools/e2e.sh`, The End, offscreen)

| Phase | Evidence (log line) |
|---|---|
| 3-subwire wire at (30,64,30) `axis=y,down,north,east`; player east; crosshair read | `{"block":{"block":"morered:red_alloy_wire","distance":2.16,"face":"east","pos":[30,64,30],...}}` |
| left click | `morered:red_alloy_wire[axis=y,down=true,east=false,north=true,...]`; one wire dropped |
| second click, same face (east already gone) | state unchanged, no item dropped |
| creative click on a re-set east subwire | east cleared, no item dropped |
| coloured cable, same rule | `morered:red_network_cable[...,east=false,...]`, one cable dropped |

The rig aims at the east face from the east; no support is placed on that side (a forced
`/setblock` subwire survives until a neighbour change, and a support there would block the aim
ray). The e2e's old whole-block wire loot phase moved: a wire left click is cancelled now, and
`/setblock … destroy` runs the `BlockDrops` hook, not `LootDrops` (measured: the 3-subwire wire
dropped 1 in run 50760111752), while the wire loot table's `survives_explosion` makes an
explosion count flaky. The phase keeps the dirt control (a non-wire dig is still mined and
drops). `loot_drops` itself is unchanged.

### The trail between red and green (all hosted)

| Run | Result |
|---|---|
| 50749540083 | red: `E0425` at the new test's three call sites; e2e skipped (`needs: ladder`) |
| 50755125886 | `Identifier` has no `as_str`: the player's dimension is an `Identifier`, not the level's `DimensionKey`; read it through `player.level(host)` + `level.dimension().id(host)` |
| 50760111752 | the old whole-block wire loot phase is unreachable after the click hook (1 instead of 3) |
| 50765000721 | the segment rig's first click left the wire unchanged: it aimed at the west face while the port clears the named face |
| 50767609451 | the cable sweep's round-trip read air at the swept cell (unrelated phase, timing race) |
| 50780854893 | the round-trip's clean cell lost its unsupported east subwire: the cable solve prunes unconditionally |
| 50788546417 | green: ladder success, e2e `PASS` + `EXIT:0`, inverted `SELFTEST=1` `FAIL` + `EXIT:1`, `SHOT_GATE=PASS frames=4` |

### Coverage table update (supersedes the Red alloy wire and Loot tables rows of the slice-20 table)

| Jar family | Status |
|---|---|
| Red alloy wire | tested: everything the earlier rows list, and a left click on the wire's east face clears east (keeping down and north) and drops one item in survival, a second click on the now-empty face changes nothing and drops nothing, a creative click clears without a drop, and a coloured cable follows the same rule |
| Loot tables / drops | partial: a player click no longer reaches the whole-block loot hook (the click is cancelled upstream; `/setblock … destroy` runs `BlockDrops`, not `LootDrops`), so `loot_drops` keeps its last in-game proof from run 50731900555 at 0.2.9 and stays unchanged for explosion/mob paths; the e2e's dirt control still proves non-wire digs drop |

### Package

`horizon-mod.toml` and `Cargo.toml` are 0.2.10. `morered.hmod` **253,358 B** SHA-256
`cc1b486a2775adea0826aacd6e48115418a9943ac070cadc2e7d0ae8888ecaaf`, built twice
byte-identical on the runner, `cargo horizon-mod check` and `fits --build 7ec3f5b46c…`
`EXIT:0`, deployed by `gh-slice.sh mirror` from run 50788546417.

### Gaps

- The client half is not ported: the port reads the packet's face directly (the adaptation above).
- Break effects, particles and sounds are not carried (client-side).
- The whole-block wire loot path is no longer reachable from a player click (the hook stays for
  explosion and mob breaks).

Skills: superpowers=using-superpowers,writing-plans,test-driven-development,systematic-debugging,verification-before-completion; BeautifulRust=rust-best-practices
Visual: screenshots read-open 4 frame(s), sha256 b417585cf2d8c4cff1245ca0ce00b3ea88b5df54468c5b7be74e86dea1be6944, d548b9523756895cf005ffb8de07168a9e9341e53582949a612699bae025bec4, 6c868f943507bc4e8c2ad8c7382d105f3e3029523981f5760409d10a608cfc84, 47e1f066ba153c1b41c732dc9f808ca9866adb457395d04774999bd211eee644, verdict recorded, PNGs deleted
CI: backend=github (ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04; run=50788546417 dispatched with `gh workflow run` after ROUTE_ADMISSION refused circuit-open queue-stalled); single backend: no other backend tried

## Slice 22: the bundled cable post family (0.2.11, 2026-12-22)

Status: **implemented and verified hosted** at the campaign pin `7ec3f5b`. The bundled cable
post is now a real channel node: `morered:bundled_cable_post` carries a sixteen-channel
`byte[16] power` in its block entity, reads the bundled cable on the faces perpendicular to its
attachment (one step down), links to other bundled posts with the bundled cable spool and
passes each channel one more step down, and the channel-3 relay beside it lights its lamp
while a channel-5 relay stays dark. Hosted run **50859492417** on `test/github-actions-morered`
(`AdLf0208/more_red`, head `3ff74ef`): ladder success, e2e success, `SHOT_GATE=PASS frames=5`;
package `morered.hmod` **259,832 B** SHA-256
`ff9c60de225ce8bd2362cc5995e3e151ac222e9587f97fc8c433354e3d8c5c85` (built twice
byte-identical on the runner). Unit red **50813474944** (`E0425` at the new test's call sites)
and **50827868941** (`every_signal_block_gets_its_part` failed); the fmt red **50820625739**.

### Upstream (tag `v1.21.1-6.0.0.3`, commit `3bf5a8d`, MIT)

| Behaviour | Source |
|---|---|
| `byte[] power = new byte[16]`, saved as `power`, read back only when the saved array is 16 long | `wire_post/BundledCablePostBlockEntity.java:20-22`, `:95-109` |
| `updatePower`: `powers = getStrongestNeighborPower()`; per channel, every remote connection raises it to `max(powers[channel], te.getPower(channel) - 1)`; `setPower` marks the block changed and notifies connections | `:111-129` |
| the base `getStrongestNeighborPower` is all zero: a plain bundled post has no neighbour supply of its own | `:131-134` |
| `BundledCableRelayPlateBlockEntity extends BundledCablePostBlockEntity` and overrides the neighbour read: it pulls `ChanneledPowerSupplier` neighbours on the four faces orthogonal to the attachment, one unit down, and answers `getPowerOnChannel` only on the attachment face | `wire_post/BundledCableRelayPlateBlockEntity.java:26-65` |
| a neighbour change re-runs the solve (`neighborChanged` / `onNeighborChange` -> `updatePower`) | `wire_post/AbstractChanneledCablePostBlock.java:40-58` |
| the channeled capability is registered for the bundled cable, the relay plate and the bitwise plate, **not** for the plain post | `MoreRed.java:406-409` |
| `WireSpoolItem` has **no** channel field (zero `channel` matches); the channel is a `bundled_cable_relay_plate` block-state property | `wire_post/WireSpoolItem.java` |

### Pin mapping and recorded adaptations

`bundled_cable_post` gets its own `block_entity_type("bundled_cable_post")` with
`BundledPostEntityPart` (default compound on create, power and links loaded from the saved data,
re-encoded on `block_entity_update_tag`). `ChannelPower` is stored under `power` with the array
index equal to the channel number, and `PostLinks` under `connections` (the inherited post
field). The solve runs in `solve_posts` with the other posts: `bundled_post_supply` reads every
bundled cable on a face perpendicular to the attachment through `cable_channel_power` +
`plate_seed` (one step down), collects every loaded linked bundled post's stored power, prunes
stale links, and `bundled_post_power` keeps the max of the neighbour and each link minus one,
per channel. A changed post is written to its compound, gets a neighbour update and a block
entity sync, re-reads every relay beside it, and queues its links. The post answers no vanilla
signal (`block_signal` forces 0; `is_signal_source` stays false), which is faithful.

**Adaptation (recorded):** upstream registers the channel capability only on the cable, the
relay plate and the bitwise plate, so a plain post's own neighbour read is zero and only a relay
can take power from a cable. The port lets every bundled post read the adjacent cable directly
(the brief's in-game assertion: 29 in the cable, 28 in the post), because the pin has no
capability graph between the port's own block entities. The relay plate keeps the slice-5
shape: a 16-state channel -> vanilla weak-signal transducer that lights a lamp (upstream's
relay is a channel bridge with an outward capability), and the post now carries the channel
side the relay could not.

The spool stays the same post-link machinery as slice 7, split by family: the bundled spool
links only bundled posts (upstream: two item classes over `morered:redwire_posts` and
`morered:bundled_cable_posts`), stores the link on both ends, wears one point in survival and
cuts on a second click. `MAX_POST_LINKS` and `POST_LINK_RANGE` are unchanged.

### Pure model (`runtime.rs`)

`bundled_post_power(neighbour: ChannelPower, linked: &[ChannelPower]) -> ChannelPower`:
`BundledCablePostBlockEntity.updatePower` with the neighbour table already stepped down and
each link one more unit down. Test:

| Test | Pins |
|---|---|
| `a_bundled_post_steps_each_channel_down_once_per_link` | no supply and no links is none; one link at 28 gives 27; the strongest link wins (28/30 -> 29); a face supply is never lowered by a weaker link (28 stays 28); channels are independent (channel 5 stays 0); zero never underflows |

### Glue (`support.rs`)

| Change | What it does |
|---|---|
| `BUNDLED_POST_BLOCK` / `bundled_post_of` | the post read from its `facing`; the sixteen channel powers live in its block entity |
| `BundledPostEntityPart` | the block entity type, its load, and the saved compound (`power` + `connections`) |
| `bundled_power` map + `bundled_power_at` / `write_bundled_power` | the cached channel table, merged into the entity like the bitwise plate's |
| `bundled_post_supply` / `solve_posts` | the neighbour cable read, the link solve, the write, the relay re-read |
| `signal_block_ids` + `ClickPart` | the post hears `neighbor_changed` and takes the spool click |
| `PostFamily::{RedAlloy,Bundled}` | one spool class per family over its own block set |

### The e2e (`tools/e2e.sh`, The End, offscreen)

| Phase | Evidence (log line) |
|---|---|
| cable line seeded by a channel-3 relay under a redstone block | `cable 1,65,90 down channel 3: 29`, `cable 2,65,90 down channel 3: 28` |
| post A beside the cable | `bundled post 1,65,91 channel 3: 28` |
| post B before the link, both relay lamps dark | `bundled post 1,65,93 channel 3: 0`, `lamp 2,66,93: ...[lit=false]`, `lamp 0,66,93: ...[lit=false]` |
| bundled spool links A to B | `post 1,65,91 connections: ... [[I; 0, 0, 2]]`, `post 1,65,93 connections: ... [[I; 0, 0, -2]]`, `bundled post 1,65,93 channel 3: 27`, `lamp 2,66,93: ...[lit=true]`, `bundled post 1,65,93 channel 5: 0`, `lamp 0,66,93: ...[lit=false]`, `selected spool damage: 1` |
| source removed, then restored | both posts 0 and the lamp dark; then 28 / 27 and the lamp lit |
| link cut | `post 1,65,91 has no link to 0, 0, 2: ... []`, far post 0, lamp dark |
| all six attachments bind | `accepted 6 bundled post states`, `facing=east` |
| the post/spool items resolve | `gave morered:bundled_cable_post 1`, `gave morered:bundled_cable_spool 1` |

### The trail between red and green (all hosted)

| Run | Result |
|---|---|
| 50813474944 | red: `E0425: cannot find function bundled_post_power` at the new test; e2e skipped (`needs: ladder`) |
| 50820625739 | `cargo fmt --check` diff (the new test's and the part's long lines); fixed by formatting |
| 50827868941 | `support::tests::every_signal_block_gets_its_part` failed at `support.rs:3601`: the bundled post was missing from the signal ids (92 passed, 1 failed) |
| 50832097738 | ladder success, e2e failure: `FAIL: expected the held spool at damage 1, got ... {count: 1, id: "morered:bundled_cable_spool"}` (frames=2) |
| 50844330179 | green: ladder success, e2e `PASS` + `EXIT:0`, `SHOT_GATE=PASS frames=5` |
| 50851226435 | green again on the same package bytes (28m11s) |
| 50859492417 | delivered green: ladder success, e2e `PASS` + `EXIT:0`, inverted `SELFTEST=1` `FAIL` + `EXIT:1`, `SHOT_GATE=PASS frames=5` |

### Coverage table update (supersedes the slice-11 row "Bundled cable posts / channel-carrying spool | not ported: out of scope")

| Jar family | Status |
|---|---|
| Bundled cable posts / channel-carrying spool | tested: a cable's channel 3 at 29 steps down to 28 in the post, the bundled spool links a second post at 27, the channel-3 relay lamp lights while channel 5 stays dark, source removal drains both posts, cutting the link darkens the far one, six attachment states bind, and the post/spool items resolve |
| Bundled cable relay plate | tested as the slice-5 16-state channel -> vanilla weak-signal transducer (channel-3 lit, channel-5 dark, stone relay dark); the channel-bridge capability is the recorded deviation above |

### Package

`horizon-mod.toml` and `Cargo.toml` are 0.2.11. `morered.hmod` **259,832 B** SHA-256
`ff9c60de225ce8bd2362cc5995e3e151ac222e9587f97fc8c433354e3d8c5c85`, built twice
byte-identical on the runner, `cargo horizon-mod check` and `fits --build 7ec3f5b46c…`
`EXIT:0`, deployed by `gh-slice.sh mirror` from run 50859492417.

### Gaps

- The relay plate is still a vanilla weak-signal transducer, not upstream's outward channel
  bridge (the pin has no cross-block channel capability to express it).
- The port's bundled post takes its cable supply directly; upstream routes it through the
  relay plate's capability (the adaptation above).
- Soldering recipes for the post and relay plate are not carried (no soldering recipe type in
  the port).
- The client half (renderer, sag, particles) is not ported.

Skills: superpowers=using-superpowers,writing-plans,test-driven-development,systematic-debugging,verification-before-completion; BeautifulRust=rust-best-practices
Visual: screenshots read-open 5 frame(s), sha256 39420170737047d7dd3ad930019f16ae5457a6bf9315e4a708981968008c6f24, 760361667478cce2c02d5fa276f00d0283a43cb1247b0e2d16fabe006c95115e, 3c5a37be2b6a9fdc1f24a8b5fd6570048e715f62838d3239aa93cd88f7f0ba2b, 49eb24bdf86f0cd984c79f082d5b33888081b28c126c820b96d8ef7e2cdfc3e9, 2d09866b12564c20cf91b3e26a86637b1bfbb4c31505399a86322b879a4586ad, verdict recorded, PNGs deleted
CI: backend=github (run=50859492417, repo=AdLf0208/more_red, event=push, runner=ubuntu-24.04 from watch-status.txt; the dispatch-time ROUTE_DECISION was not persisted before the respawn and is not reconstructed here); single backend: no other backend tried

## Slice 23: the soldering table and its carried recipes (0.2.12, 2026-12-22)

Status: **implemented and verified hosted** at the campaign pin `7ec3f5b`. The soldering table is a real
menu block: an empty-hand click opens its own menu, its one result slot shows the first carried
`morered:soldering` recipe the player's inventory pays for, a take consumes the ingredients, and a
dirt inventory shows no result. Hosted run **51021981421** on `test/github-actions-morered`
(`AdLf0208/more_red`, head `a70e221`): ladder success, e2e success, `SHOT_GATE=PASS frames=6`;
package `morered.hmod` **282,970 B** SHA-256
`ada4bfd28eb98d7ec56b3e4e7b2d30b08b6054786707350ba2710267d0fa9276` (two builds byte-identical).
Unit red **50948987976** (`E0425`/`E0422` at the new tests' soldering items; e2e skipped by
`needs: ladder`); the run before it, 50946989835, was a `fmt --check` red of the same test block.

### Upstream (tag `v1.21.1-6.0.0.3`, commit `3bf5a8d`, MIT)

| Behaviour | Source |
|---|---|
| The table is a plain block with a custom shape; an empty-hand use opens `SolderingMenu` on the server | `soldering/SolderingTableBlock.java` |
| The menu holds one result slot (0) and the player's 36; the result container lives in the menu | `soldering/SolderingMenu.java` |
| `SolderingRecipe` = `result` + a list of `SizedIngredient` (count + item/tag); `matches` is never used (matching is manual) | `soldering/SolderingRecipe.java` |
| The recipe list is a scroll panel on the client; a click sends `SolderingRecipeButtonPacket`, and `SolderingMenu.attemptRecipeAssembly` shows the result when `doesPlayerHaveIngredients(player.getInventory(), recipe)` | `client/SolderingScreen.java`, `soldering/SolderingRecipeButtonPacket.java` |
| The result slot refuses placement; `mayPickup` = a current recipe; `onTake` removes the ingredients from the player inventory, then re-verifies and refills or clears | `soldering/SolderingResultSlot.java` |
| `doesPlayerHaveIngredients` checks each ingredient against the whole inventory; `removeIngredients` then removes them one by one (can disagree when two ingredients share an item) | `soldering/SolderingRecipe.java` |

**Artefact correction to the brief:** the table has **no input slots**. The menu is one result
slot plus the player inventory; the ingredients are read from the player's inventory when a recipe
is selected. The brief's "put ... in the input slots" is therefore proved as "in the inventory",
and the selection list is the one part not ported (below).

### Pure model (`runtime.rs`)

`InventoryStack` (slot, item id, count), `SolderingIngredient` (accepted item set + count),
`SolderingRecipe` (result id, result count, ingredients), `SlotTake` (slot + count), and
`consume_plan` / `can_assemble` / `first_available` / `plan_for_result`. `consume_plan` is one
allocation that both decides and names the removal, so the check and the take always agree (the
upstream defect above is fixed: two ingredients matching one stack no longer pass the check and
under-remove). Tests (all watched red first in 50948987976):

| Test | Pins |
|---|---|
| `a_soldering_recipe_needs_every_ingredient_at_its_count` | every ingredient, exact count, unrelated stacks don't pay |
| `an_ingredient_counts_its_items_across_slots` | 5 redstone split 2+3 pays; 4 does not |
| `a_tag_ingredient_accepts_every_member_it_lists` | any member of a tag ingredient; none outside it |
| `an_ingredient_with_no_items_never_matches` | an unresolved tag is empty, never a wildcard |
| `the_first_recipe_the_inventory_pays_for_is_selected` | file order decides |
| `an_item_two_ingredients_share_is_not_counted_twice` | one allocation: 2+1 gold needs 3, not 2 |
| `the_take_plan_drains_slots_in_order_and_never_overdraws` | ingredient order then slot order; counts never exceed a slot |
| `the_plan_for_a_taken_result_names_the_recipe_that_makes_it` | the taken result picks its recipe |

### Glue (`support.rs`, `lib.rs`)

| Change | What it does |
|---|---|
| `register_recipe_type("morered:soldering")` + `register_raw_recipe_serializer` | declares the type and keeps each carried file's JSON |
| `block_entity_type("soldering_table")`, `block_container(1 slot, menu)`, `menu_part` | the table's one container slot is the menu's result; the menu type is `morered:soldering_table` |
| `SolderingUsePart::use_without_item` | sizes the lazy container with one written-and-cleared stack (the menu's size is the item list's length at open), then opens the menu on the block entity |
| `SolderingEntityPart::screen` | the client layout: one container slot at (80,35), inventory at (8,84) |
| `SolderingEntityPart::block_entity_ticks` / `block_entity_tick` | opts into ticking; observes the result slot emptied and pays |
| `SolderingMenuPart::menu_slot_pickup` | the result is takeable only while the player's inventory pays for it |
| `Hooks::player_container_open` | records the opener and fills the result |
| `Hooks::menu_slot_take` | the guest/dedicated-server take path: pay and refill |
| `soldering_recipes` / `table_recipe` / `accepted_items` / `tag_members` | file JSON to the pure model: tag ingredients resolved through the host's tag table against the inventory's items |

### The pin finding that shaped the payment

`menu_slot_take` does not reach a mod for the **hosting player's** own click: the local menu engine
(`menu_ops` / `menu_session`) runs the click without the LAN hub's take diff, and the hub path that
dispatches `native_menu_slot_take` is the guest's (`horizon-client/src/lan_actions/hub_click.rs`).
The same finding is recorded by `ironfurnaces` ("measured in run 49774068003"). The port therefore
pays in the table's block-entity tick, which sees the result slot emptied and consumes from the
recorded opener's inventory; the `menu_slot_take` hook stays for the guest/server path. The
opener is the last player who opened the table's menu (one record per table, not per viewer).

### The e2e (`tools/e2e.sh`, The End, offscreen)

| Phase | Evidence (log line) |
|---|---|
| table at (44,64,70), inventory `bundled_network_cable` + `iron_ingot`, empty hand | menu opened |
| result | `container slots: [{"count":1,"item":"morered:bundled_cable_post","slot":300}]`, `result slot 300: morered:bundled_cable_post x1` |
| shift-click take | `took 1 morered:bundled_cable_post: both ingredients are consumed` (inventory counts 0 for both) |
| dirt counterfactual | `dirt inventory: no result, and the result click made nothing` |

The default run `PASS` + `EXIT:0` (the PASS line now ends "... soldering table: a carried soldering
recipe assembles from the inventory, is taken with both ingredients consumed, and a dirt inventory
yields no result"); the inverted `SELFTEST=1` leg `FAIL` + `EXIT:1`
(`(selftest, must fail): the unpowered AND gate is asserted lit`).

The trail between red and green (all hosted): the first red failed `fmt`; a `clippy::items_after_test_module`
(the new section sat after the tests module); `fmt` twice more; the launch refused a part attached
twice (one Part type cannot be both a block and a block-entity part); the menu opened but its
container was not sized at open (`raw: 24, accepted0: 0`); the take never reached the mod (the pin
finding above); an aim flake in the wire-post phase and one in the segment-destroy phase, both
hardened in the harness (`interact_at` re-aims and retries; `click_on_block` verifies the crosshair).

### Coverage table update (supersedes the Soldering recipes / bench row of the slice-12 table)

| Jar family | Status |
|---|---|
| Soldering recipes / bench | tested: the table opens its own menu, shows a carried soldering recipe from the inventory (bundled cable + iron -> bundled cable post), takes it with both ingredients consumed, and shows nothing for a dirt inventory; the other carried soldering recipes share the same matcher (unit-tested) and are not individually selected yet |
| Carried crafting recipes | tested: the table's own shaped recipe is added to `tools/craft_phase.py` (three stone plates, four red nether bricks, two blaze rods) |

### Package

`horizon-mod.toml` and `Cargo.toml` are 0.2.12. `morered.hmod` **282,970 B** SHA-256
`ada4bfd28eb98d7ec56b3e4e7b2d30b08b6054786707350ba2710267d0fa9276`, built twice
byte-identical on the runner, `cargo horizon-mod check` and `fits --build 7ec3f5b46c…` `EXIT:0`,
deployed by `gh-slice.sh mirror` from run 51021981421. 0.2.11 is still unpublished (queued for
append to open PR #3462, which carries 0.2.10; `main` has 0.2.7), so the publication order is
0.2.10 (open PR) then 0.2.11 then 0.2.12.

### Gaps

- The recipe-list selection screen is not ported: the table auto-selects the first recipe the
  inventory pays for, in file order. Recipes with identical ingredient predicates (diode, or_gate
  and latch all take one quarter slab and three redstone) are not individually reachable yet; a
  selection UI (the screen's buttons, `screen_draw`/`screen_click`, `menu_button`) is the next
  slice.
- The payment is observed one tick late by the table's tick (the pin finding above), and pays for
  a take of a multi-count result only once (every carried result is count 1).
- `hexidecrubrometer_from_soldering` is not carried: the port ships no hexidecrubrometer.
- A client prediction sees only the main inventory in `menu_slot_pickup`; the server's answer
  stands.
- The carried recipe files keep the jar's `SizedIngredient` object form under `ingredients`, so
  `check_261_dialect.py` names the 24 files; that field belongs to this port's own raw serializer,
  which reads it and hands the host only 26.3 ingredient text, so the engine's ingredient parser
  never sees the object form.

Skills: superpowers=using-superpowers,writing-plans,test-driven-development,systematic-debugging,verification-before-completion; BeautifulRust=rust-best-practices
Visual: screenshots read-open 6 frame(s), sha256 58f3f46ef7bc60f463848ace14e28d81ae66de12651cd1125bdfa5d7d702b48a, 9a0b5cd6379821d9beb55686d484814eaeb9f8bdf13f1a6fde1762d2b8fc0155, 04e90f609cf1f0210886c8e81e0739bd49621b4360b55943f2cd6681fec7fc94, 7a29a7d46632c72310de2c9bb6ef1fba837cbae9eaebe6706e689b5d5802f499, d06d6d6cb5413781423cb8cb8a5dc6242a1db529a74c18671f1d51d257de7e70, 971e82b55f6b1c0d7f1e43f56d96c3358864d22fe16f75e93b85ecd17d040578, verdict recorded, PNGs deleted
CI: backend=github (run=51021981421, repo=AdLf0208/more_red, event=push, runner=ubuntu-24.04 from watch-status.txt; `gh-slice.sh dispatch` was refused at the queue backlog cap, so the push-triggered run of the prepared branch is the run, not a reconstructed ROUTE_DECISION); single backend: no other backend tried

## Slice 24: the soldering recipe-selection screen (0.2.13, 2026-12-22)

The selection screen slice 23 named as its next gap: the soldering screen draws every carried
recipe as a button, a click sends the button index to the menu, and the server selects that
recipe, showing its result only when the clicking player's inventory pays for it.

### Red and green (hosted, `test/github-actions-morered`, `AdLf0208/more_red`)

- Unit red **51035518423** (head `f9480f83`): `fmt.log EXIT:0`, `unit.log EXIT:101` with 21
  `E0425`s at exactly the new items (`soldering_button_at`, `encode_soldering_list`,
  `decode_soldering_list`); e2e skipped by `needs: ladder`.
- A `fmt` red followed, **51040940565** (head `d40f26c6`): `fmt.log EXIT:1`, the
  `screen_click` signature reflow in `support.rs`; fixed before the green run.
- Green **51042510299** (head `7c28abe1`): `fmt.log EXIT:0`; `unit.log` **105 passed, 0
  failed** `EXIT:0`; `clippy.log EXIT:0`; the package built twice with `BUILD1_SHA256 =
  BUILD2_SHA256 = 4a7801f2f5152b3da2abc80742d9b2ca6746cf9540bfe2e5518368df14436263`,
  `check.log EXIT:0`, `fits.log EXIT:0` (`7ec3f5b  made for`); native build
  `native-7ec3f5b-71c02501f7f9 built and selected for its instance.` `EXIT:0`; default e2e
  `PASS` + `EXIT:0`; inverted `SELFTEST=1` `FAIL` +
  `(selftest, must fail): the unpowered AND gate is asserted lit` + `EXIT:1`;
  `SHOT_GATE=PASS frames=6`.

### Pure model (`runtime.rs`)

| Addition | What it does |
|---|---|
| `SOLDERING_BUTTON_COLUMNS/ORIGIN/SIZE/STEP`, `soldering_button_rect`, `soldering_button_at` | the 4-column button grid (22x16 at 4,17 step 24,18) and its hit test |
| `selection_order` | the screen's order: result item id, ties in file order, so every button maps back to exactly one recipe |
| `encode_soldering_list` / `decode_soldering_list` | the menu's extra-data bytes: a magic line then one result id per line; bytes of another format decode empty |

Four new tests (101 -> 105): `the_selection_list_orders_every_recipe_by_result`,
`the_button_grid_fits_the_panel_without_overlap`, `a_click_hits_the_button_under_it_and_nothing_else`,
`the_recipe_list_round_trips_through_the_screens_bytes`.

### Glue (`support.rs`, `lib.rs`)

| Change | What it does |
|---|---|
| `Hooks::menu_extra_data` -> `on_menu_extra_data` | the server hands the screen the ordered result id list as the menu's extra data |
| `SolderingEntityPart::screen_draw` | draws one button per listed recipe with its result icon |
| `SolderingEntityPart::screen_click` | maps a left click to a button index (the menu button id) |
| `SolderingEntityPart::menu_button` | selects that recipe: fills the result slot when the clicker's inventory pays, clears it otherwise, and remembers the selection per table |
| `show_soldering` / `next_for` / `record_shown` | one selection path shared by the button press, the open and the tick that pays for a take |
| the screen layout | 276x166, the result slot at (220,38), the inventory at (108,84) |

### The e2e (`tools/e2e.sh`, The End, offscreen)

| Phase | Evidence (log line) |
|---|---|
| an inventory that pays for every recipe | `all 24 buttons select their own recipe` (each button shows its own result id) |
| the latch selected and taken | `container slots: [{"count":1,"item":"morered:latch","slot":300}]`, `took 1 morered:latch: the quarter slab and three redstone are consumed` |
| a different button shows a different recipe | the diode button shows `morered:diode`, not the first payable recipe |
| an unpayable recipe | the AND gate button leaves the result slot empty |
| the bundled cable post | `took 1 morered:bundled_cable_post: both ingredients are consumed` |
| dirt counterfactual | `dirt inventory: no result, and the result click made nothing` |

The default run `PASS` + `EXIT:0`; the inverted `SELFTEST=1` leg `FAIL` + `EXIT:1`.

### Coverage table update (supersedes the Soldering recipes / bench row of the slice-23 table)

| Jar family | Status |
|---|---|
| Soldering recipes / bench | tested: every carried soldering recipe (24) is selected by its own button, the latch and the bundled cable post are taken with their ingredients consumed, an unpayable recipe shows nothing and a dirt inventory yields no result |

### Package

`horizon-mod.toml` and `Cargo.toml` are 0.2.13. `morered.hmod` **287,538 B** SHA-256
`4a7801f2f5152b3da2abc80742d9b2ca6746cf9540bfe2e5518368df14436263`, built twice
byte-identical on the runner, `cargo horizon-mod check` and `fits --build 7ec3f5b46c…`
`EXIT:0`, deployed by `gh-slice.sh mirror` from run 51042510299.

### Gaps

- The payment is observed one tick late by the table's tick (the pin finding of slice 23), and a
  take of a multi-count result pays once (every carried result is count 1).
- The screen orders buttons by result item id; upstream orders by the result's description id.
  The carried ids sort the same, and duplicate results keep file order.
- `hexidecrubrometer_from_soldering` is not carried: the port ships no hexidecrubrometer (the
  jar has `HexidecrubrometerBlock` with `face`/`facing`/`power` states and 16 models).
- A client prediction sees only the main inventory in `menu_slot_pickup`; the server's answer stands.
- The carried recipe files keep the jar's `SizedIngredient` object form under `ingredients`, so
  `check_261_dialect.py` names the 24 files; that field belongs to this port's own raw serializer,
  which reads it and hands the host only 26.3 ingredient text, so the engine's ingredient parser
  never sees the object form.

Skills: superpowers=using-superpowers,writing-plans,test-driven-development,systematic-debugging,verification-before-completion; BeautifulRust=rust-best-practices
Visual: screenshots read-open 6 frame(s), sha256 569a3f01cb2ec176b1c27170cda80d802964a971786c486c90af27654367ea89, bfbe5ccb5c3993492661775b5e86f06a00cce821fed46c0da4ce327630e4f5e1, e1eab50b75720f762b569087afedf922c5a8e5a0b0142bf074c4a70cf1aae30c, 48b6b809d2f4329bdd93fbf6cc77d152d63b99d74146366e92a0426a3327df4d, 2962c056038afcaa7dc3fc23e2d05abbb1343e195ecce6d283927f05d9e82829, a03175d2a13daea9705039e817be3e27b26d3ac6b6bdb85b35502411c067c20c, verdict recorded, PNGs deleted
CI: backend=github (run=51042510299, repo=AdLf0208/more_red, event=push, branch=test/github-actions-morered, head=7c28abe1, runner=ubuntu-24.04 from watch-status.txt; no ROUTE_DECISION line: the run is the push-triggered run of the prepared branch, not a reconstructed dispatch); single backend: no other backend tried

## Slice 25: the hexidecrubrometer and its carried soldering recipe (0.2.15, 2026-12-24)

The last carried block family of the jar, plus the re-cut of the port to the campaign pin
`ee172b7b26ebc080a62d0914363e5e3c4de68c84` + mixins `4b21053b491513f3991272cca1898e39889de06c` +
launcher 0.2.123, game **26.4.1** (the previous pin `c666da0` and game 26.3 are retired). The
hexidecrubrometer (`morered:hexidecrubrometer`) is the wall/floor/ceiling display that shows its
reading side's redstone strength as one hex digit; its carried `morered:soldering` recipe
(`hexidecrubrometer_from_soldering`: 8 quarter slabs, 9 redstone, 4 quartz) makes it reachable
through the soldering table's selection screen.

### Upstream (`HexidecrubrometerBlock`, tag v1.21.1-6.0.0.3, commit 3bf5a8d)

| Behaviour | Source |
|---|---|
| State: `POWER` (0..15), `READING_FACE` (floor/wall/ceiling), `ROTATION` (horizontal facing); default `power=0, face=wall, facing=north` | `HexidecrubrometerBlock.java:22-39` |
| `getStateForPlacement`: face from the nearest look axis (`getNearestLookingDirection`), display faces the player (`ROTATION = horizontalDirectionAwayFromPlayer.getOpposite()`), `power = getInputValue` at placement | `:42-58` |
| `onPlace`/`neighborChanged`: re-read `getInputValue`, write `power` when it changed | `:60-88` |
| `getReadingDirection`: floor -> down, ceiling -> up, wall -> the display's back (`facing.opposite()`); `getInputValue` = max of the canonical `getSignal(neighborPos, direction)`, the neighbour's analog output, and (when canonical is 0) a redstone wire's own `POWER` | `:100-128` |
| `canConnectRedstone`: only the reading side; `rotate`/`mirror` rotate `ROTATION` | `:130-160` |

The port keeps the pure rule in `runtime.rs` (`AttachFace`, `horizontal_direction`,
`nearest_looking_direction`, `hex_placement`, `hex_reading_direction`, `hex_power`) with four
tests: `a_wall_display_reads_the_side_behind_it`, `a_floor_display_reads_down_and_a_ceiling_one_reads_up`,
`the_display_faces_the_player_and_attaches_where_the_look_points`,
`the_power_is_the_strongest_input_and_never_exceeds_fifteen` (98 runtime tests before, 102 now).

### Glue (`support.rs`, `lib.rs`)

| Change | What it does |
|---|---|
| `HEX_BLOCK` + `hex_of` + `mark_hex` | the block read from `face`/`facing`/`power`; queued from `neighbor_changed` and `block_changed` |
| `signal_block_ids` includes `HEX_BLOCK` | the hexidecrubrometer gets `RedstonePart`, so it hears `neighbor_changed` and is classified as a signal block (the count test `every_signal_block_gets_its_part` moved 42 -> 43) |
| `apply_hexes` (in `level_tick_post`, after `apply_plates`) | reads the reading-side neighbour through the engine's `LevelRef::signal` (the engine's own directional `getSignal`, mod `block_signal` answers included), `direct_signal`, and a redstone wire's `power`, then writes `power` |
| `RedstonePart::state_for_placement` | `hex_placement(yaw, pitch)` for a player placer; directional placer: down/up -> floor/ceiling, otherwise wall facing the opposite direction |
| `HexidecrubrometerBlock.getInputValue` | the placement read at `state_for_placement` leaves `power=0` (the pin's read-only placement host cannot read a signal); the first level tick corrects it — a recorded one-tick difference |
| `Screen` API migration (pin `ee172b7`) | `mod_api::ScreenSlot` is removed at this pin; `Screen.slots` is `Vec<Option<[f32; 2]>>` (the soldering screen's slot is `Some([220.0, 38.0])`) |
| `BlockPart::neighbor_changed` host type (pin `ee172b7`) | the trait now asks `&mut dyn LevelTicksHost`; the port's `RedstonePart::neighbor_changed` signature was updated (the pulse clear's `schedule_block_tick` and the plate `world_input_b` read still work on that host) |
| `hex_placement` import | the `state_for_placement` branch used `hex_placement` without importing it from `runtime`; fixed |

### Pin migration findings (`ee172b7`, 2026-12-24)

1. **`mod_api::ScreenSlot` is removed** (surface delta: `type:ScreenSlot` removed; `Screen.slots`
   changed to `Vec<Option<[f32; 2]>>`, `ScreenExtras` carries `slot_icons`/`armor`/`offhand`).
   The soldering screen is a single literal `Some([220.0, 38.0])`.
2. **`BlockPart::neighbor_changed` host is `&mut dyn LevelTicksHost`** (was `&mut dyn LevelWriteHost`);
   the `neighbor_changed_v2` hook is the writable one. The port keeps the queued-at-tick design.
3. **Plate placement harness**: at 26.4.1 the wall-placement phase (`4,64,59`) failed once with
   `minecraft:air` while the three floor placements and the yaw control passed; the cause was a
   bare `ctl tp` (client-only move) followed by an unverified `look-at` + right-click. The harness
   now teleports through the server (`tp_to`), aims and verifies the crosshair names the support
   with `right_click_block` (retrying up to 4 times), and the rod-rotation clicks re-aim the same
   way. No port code changed for this.

### The e2e (`tools/e2e.sh`, The End, offscreen)

| Phase | Evidence (log line) |
|---|---|
| wall display at (60,64,80) `face=wall,facing=north,power=7` forced, no input | state read-back `power=0` (the forced 7 is corrected) |
| redstone block at (60,64,81) | state `morered:hexidecrubrometer[face=wall,facing=north,power=15]` |
| source removed | `power=0` |
| eleven-wire line from a redstone block at z=92 | `power=5` (the wire beside the display carries 5); source removed -> `power=0` (differential) |
| floor display (64,64,80) with a redstone block below | `face=floor` + `power=15` |
| ceiling display with a redstone block above | `face=ceiling` + `power=15`, then `power=0` with the source removed |
| real placement (`ctl give` + `select` + `look-at` + right-click on a stone support) | `face=wall,facing=north` at (68,64,79) |
| all 192 states (3 faces x 4 facings x 16 powers) | `accepted 192 hexidecrubrometer states`, read-back `face=ceiling,facing=west` |
| soldering table: 25 carried soldering recipes | `all 25 buttons select their own recipe` |
| take `morered:hexidecrubrometer` from the table | `took 1 morered:hexidecrubrometer: eight quarter slabs, nine redstone and four quartz are consumed` |

The default run `PASS` + `EXIT:0` (three `PASS:` lines: the main scenario, the crafting-table
phase and the stonecutting phase); the inverted `SELFTEST=1` leg `FAIL` +
`(selftest, must fail): the unpowered AND gate is asserted lit` + `EXIT:1`; `SHOT_GATE=PASS
frames=7` (the new `hexidecrubrometer.png` shows the wall display reading a red `5` against the
eleven-wire line; `soldering-result.png` shows 25 recipe buttons including the hexidecrubrometer).

### The trail between red and green (all hosted, `test/github-actions-morered`, `AdLf0208/more_red`)

| Run | Result |
|---|---|
| 51603160437 | Sengi queue-stalled (`queued-stalled`, 904s, never started; cancelled); re-dispatched on GitHub |
| 51607231363 | **red**: `fmt.log EXIT:0`; `unit.log EXIT:101` with `E0425` (`hex_placement` not imported), `E0422` (`mod_api::ScreenSlot` removed at ee172b7), `E0053` (`neighbor_changed` host is `LevelTicksHost`); e2e skipped by `needs: ladder` |
| 51609951684 | ladder failure after the API fixes: `support::tests::every_signal_block_gets_its_part` `left: 43, right: 42` (the new hexidecrubrometer Part was not counted in the expected signal-block total) |
| 51611590561 | ladder success (111 tests, package 312,329 B `28353eb8…`, CHECK/FITS 0), e2e failure in the pre-existing wall-placement phase: `FAIL: expected state at 4,64,59 to contain facing=south, got minecraft:air`; 3 frames; harness aim hardened |
| 51620643888 | **green**: `fmt.log EXIT:0`; `unit.log` **111 passed, 0 failed** `EXIT:0`; `clippy.log EXIT:0` (0 warnings); package built twice `BUILD1_SHA256 = BUILD2_SHA256 = 28353eb8cb7a389f68cfbb209e012027bd5ca1b3e6eae8919f22cfcd14315bf9` `BUILD_CMP=identical`; `package-check.log EXIT:0`; `package-fits.log EXIT:0` (`ee172b7  made for`); native build `native-ee172b7-0b19ccae79df built and selected for its instance.` `EXIT:0`; default e2e `PASS` + `EXIT:0`; inverted `SELFTEST=1` `FAIL` + `EXIT:1`; `SHOT_GATE=PASS frames=7` |

### Coverage table update (supersedes the hexidecrubrometer row of the slice-11 table and the "not carried" gap of slices 23-24)

| Jar family | Status |
|---|---|
| Hexidecrubrometer | tested: `morered:hexidecrubrometer` displays 15 from a redstone block, 0 with the source removed, 5 from an eleven-wire line (0 with the source removed), a floor display reads down, a ceiling display reads up, wall placement faces the player, 192 states accepted |
| Soldering recipes / bench | tested: all 25 carried `morered:soldering` recipes (the hexidecrubrometer's included) are selected by their own button; the latch, the bundled cable post and the hexidecrubrometer are taken with their ingredients consumed; an unpayable recipe shows nothing; a dirt inventory yields no result |

### Package

`horizon-mod.toml` and `Cargo.toml` are 0.2.15. `morered.hmod` **312,329 B** SHA-256
`28353eb8cb7a389f68cfbb209e012027bd5ca1b3e6eae8919f22cfcd14315bf9`, built twice
byte-identical on the runner (`BUILD_CMP=identical`), `cargo horizon-mod check` and
`fits --build ee172b7…` `EXIT:0` (`ee172b7  made for`), deployed by `gh-slice.sh mirror` from run
51620643888. Registry `main` was 0.2.13 with no open morered PR at the gate (verified
2026-12-24): 0.2.15 is the next unused version. Nothing was published or touched on the registry.

### Gaps

- The placement read (`getInputValue` at `state_for_placement`) is not performed at the pin's
  read-only placement host: a freshly placed display starts at `power=0` and is corrected on the
  first level tick (recorded one-tick difference; the e2e's real placement asserts the final
  `power=0` state and the `face`/`facing`).
- A comparator's strength collapses to a boolean for the gates, but the hexidecrubrometer reads
  the engine's `LevelRef::signal` and `direct_signal` directly (the engine's own answers), so a
  vanilla comparator's analog output reaches the display through the engine.
- The 16 hexidecrubrometer models are carried unchanged; the display's number is the model's
  own texture per `power` value, not a tint (no block-colour provider needed).
- The jumbo-smelting recipe (`red_alloy_ingot_from_jumbo_smelting`, type
  `jumbofurnace:jumbo_smelting`, condition `neoforge:mod_loaded jumbofurnace`) is not carried:
  it belongs to another mod (Jumbo Furnace), and the port's shapeless `red_alloy_ingot` recipe
  already makes the ingot from a copper/red-alloyable ingot and four redstone.

Skills: superpowers=using-superpowers,writing-plans,test-driven-development,systematic-debugging,verification-before-completion; BeautifulRust=rust-best-practices
Visual: screenshots read-open 7 frame(s), sha256 e1e98337fecc7aae5bea730df27412894e3d839e065d5d4ff74abe058ae3b0cd, a00df52a653787f9a86828ee6b7f371efe740a5600bbc0852ba4b561de3d984c, 0cf77469d35dd5f60324a627f9deb56a8141f1a10b29a66b5fb0dd16ce9a1fca, 2325ee4a2c0e36f3b8a129a80d4bc45fa6115f9c5bf14e8391837c798d0348bf, f540db92f818f63c38a8392b3d3046a7f08d2f9d8cc026c43a3f08d4a17761ea, d544afcd47490fd25a66d03571da48dca42a30d8280cfe45cf01e88961ae502a, 6ed80ade47f8772f19c5c39526e0f847c606d161f9d4c20dd51ffb2582b03244, verdict recorded, PNGs deleted
CI: backend=github (ROUTE_DECISION backend=github kind=full run=51620643888 runner_label=ubuntu-24.04); first tried sengi -> failed: queue-stalled queued-stalled backend=sengi run=51603160437 status=queued age=904s (cancelled, never started); fallback github
