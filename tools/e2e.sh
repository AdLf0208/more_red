#!/usr/bin/env bash
# In-game check for the More Red logic plates (SDK package 0.2.0).
#
# The package carries its content and its native code, so the game must be one the
# launcher built with `morered.hmod` installed; `GAME=` names it. `CONTROL_GAME=`
# optionally names a game without the package (the content counterfactual), and
# `SELFTEST=1` flips an assertion so the whole run must fail.
#
# AND gate at (0,64,0): facing=down, rotation=0 -> output north, inputs
# A=east, B=south, C=west; a redstone lamp at (0,64,-1) is the probe.
#  - unpowered: dark
#  - A+C only: dark (proves AND, not OR)
#  - A+B+C: lit
#  - remove C: dark again
#  - NOT gate: lit unpowered, dark with B powered
#  - OR gate with A only: lit (different function, same input)
#  - latch: unpowered -> complementary (south) lit; A sets; release holds;
#    C resets; both inputs -> both outputs dark, stored set; release holds set
#  - pulse gate: a rising edge emits for 2 ticks (sampled), stays off while B
#    stays powered, a falling edge keeps it off, a new edge pulses again; a
#    diode in the same wiring holds (differential) and stone emits nothing
#  - a pulse drives a latch (another gate), which records and holds it
#  - pulse persistence: armed from B, the rig's chunk unloaded (teleport 512
#    blocks away), then back: the block tick saved with the chunk dropped
#    `powered`; the same rig clears without leaving, and a stone gate stays
#    dark
#  - all 96 pulse states are accepted (`setblock` with every property)
#  - counterfactual: the gate replaced by stone, all inputs powered -> dark
#  - bitwise NOT: cable A channel 1 high writes channel 1 low on cable B (lamp
#    dark); removing the source writes 31 (seed 30) and lights it; a diode in
#    the same wiring passes the source, and a vanilla lamp on a diode's output
#    face stays dark (the plate has no vanilla signal)
#  - bitwise AND/OR/XOR/XNOR: per-channel truth tables on channel 1 with a
#    channel 5 control, proving channel isolation; a stone counterfactual
#  - all 144 bitwise states (6 plates x 6 facing x 4 rotation) are accepted,
#    and `input_b` is rejected as an undeclared property
#  - coloured cables: a red line lights its lamp with the plain wire's decay;
#    a blue line beside the powered red line stays dark (different dyes never
#    link); the blue line lights its own lamp from its own source; the powered
#    blue line does not feed an adjacent unpowered red line; cutting the blue
#    line darkens only its far side, and removing a source drains only its own
#    colour
#  - wire item: a click on a sturdy face adds the subwire on the wire beside
#    it (the clicked face's opposite) and keeps the existing ones; the item is
#    consumed once, an already attached face spends nothing, and a stick adds
#    nothing
#  - neighborChanged materialisation: a wire beside a cell that just became
#    air refills it with an empty corner wire (the update_shape event carries
#    the changed direction), while a no-diagonal control stays air
#  - left click: a dirt block under the crosshair is still mined and drops its
#    one item (the hook leaves non-wire digs alone); a wire's whole-block loot
#    is no longer reachable from a player click - the segment-destroy hook
#    cancels it (recorded in notes.md)
#  - segment destroy: a left click on a wire clears exactly the clicked subwire
#    (the others stay) and drops one item in survival; a second click on a face
#    with no subwire changes nothing, and in creative the state clears with no
#    drop; a coloured cable follows the same rule
#  - plate placement: a click on a floor, a wall and a ceiling support sets
#    `facing` to the clicked face's opposite and `rotation` to the clicked
#    quadrant's index (the same quadrant clicked at a yaw ~180 degrees away
#    gives the same rotation); a bitwise plate inherits the rule
#  - plate rod rotation: a wooden-rod click advances `rotation` a quarter turn
#    (coal does nothing), and the west lamp lights at rotation 1 and goes dark
#    at rotation 2
#  - bundled cable post: a bundled cable's channel 3 (29) steps down to 28 in
#    the post, the bundled spool links a second post (27), a channel-3 relay
#    lamp lights while a channel-5 relay stays dark, the source removal drains
#    both posts, cutting the link darkens the far one, six states accepted
#  - carried recipes: redwire_post, redwire_post_plate, redwire_post_relay_plate,
#    redwire_spool, bundled_cable_post, bundled_cable_spool, the sixteen
#    coloured network cables, the bundled network
#    cable and its relay plate, the thirteen gate plates, stone_plate and its
#    slab round-trip each match in a real crafting table, reach the inventory
#    with their declared count, empty their grid and consume their key
#    ingredient; dirt swaps yield no result; the two stonecutting recipes cut
#    at a real stonecutter (the offer listed, a wrong-output control, the
#    selected stone_plate result asserted in slot 650 and taken with the input
#    consumed) (tools/craft_phase.py)
#  - soldering table: its menu lists every carried morered:soldering recipe as a
#    button (sorted by result id); every button selects its own recipe from a full
#    inventory, a latch is taken with the quarter slab and three redstone
#    consumed, an unpayable recipe leaves the result empty, the bundled cable
#    post assembles from its ingredients, and a dirt inventory yields no result
#  - hexidecrubrometer: a redstone block behind a wall display reads 15, removing
#    it drains to 0, an eleven-wire line reads 5 (0 without the source), a floor
#    display reads down and a ceiling one up, a real placement faces the player,
#    and all 192 states are accepted
set -euo pipefail

CLONE=/home/adlf/Desktop/all_the_mods_10_rust_rewrite
PORT=$CLONE/ports/morered
# The package (0.2.0) carries its own content and its native code, so the game must be
# built by the launcher with this `.hmod` installed:
#   horizon-launcher native-build ports/morered --instance <i> --trust-native-code
# A game built from the sources has no way to load a native package; point GAME= at
# the launcher-built binary (and, if the instance also lays the content out as a dev
# folder, CONTENT_DIR= at that folder).
CTL=${CTL:-$PORT/target/horizon-cargo/fast/horizon-ctl}
GAME=${GAME:-$PORT/target/horizon-cargo/fast/horizon-client}
CONTENT_DIR=${CONTENT_DIR:-}
RES=${RES:-${HORIZON_RES:-/home/adlf/Desktop/horizon/.local/horizon-client/26.3}}
SOCK=${SOCK:-/tmp/opencode/morered-e2e.sock}
# SELFTEST=1 keeps the default rig but asserts the unpowered AND gate is lit,
# so the run must fail: the counterfactual proving the lamp checks can fail.
#
# CONTROL_GAME=<binary> first launches that game (one without this package) and checks
# the plate id and the spool are unknown, so the scenario proves the content comes from
# the package. It is optional because a launcher instance without it is another build.
SELFTEST=${SELFTEST:-0}
CONTROL_GAME=${CONTROL_GAME:-}
WORLD=MoreRedE2E
CONTROL_WORLD=MoreRedControl

[ -x "$CTL" ] || { echo "missing horizon-ctl: $CTL" >&2; exit 1; }
[ -x "$GAME" ] || { echo "missing horizon-client: $GAME" >&2; exit 1; }
[ -d "$RES/assets" ] || { echo "missing prepared resources: $RES" >&2; exit 1; }

SCRATCH=$(mktemp -d /tmp/opencode/morered-home.XXXXXX)
# Frames for the vision gate (`ctl screenshot`); the hosted workflow points
# SHOT_DIR at its uploaded e2e-shots/ folder. `--offscreen` (not `--headless`)
# is the launch mode that can render.
SHOT_DIR=${SHOT_DIR:-$SCRATCH/shots}
mkdir -p "$SHOT_DIR"
export HORIZON_HOME=$SCRATCH/game
export HORIZON_LAUNCHER_HOME=$SCRATCH/launcher
export XDG_DATA_HOME=$SCRATCH/data
export XDG_CONFIG_HOME=$SCRATCH/config
export HORIZON_NO_AUDIO=1
mkdir -p "$(dirname "$SOCK")"
rm -f "$SOCK"

ctl() { "$CTL" --socket "$SOCK" "$@"; }
# The script called `fail` on many error paths but never defined it, so a real
# failure died as "fail: command not found" (exit 127) with no message
# (2026-11-09). Defined here; the checks are unchanged.
fail() { echo "FAIL: $*" >&2; exit 1; }
setblock() { ctl command "execute in minecraft:the_end run setblock $1" >/dev/null; }
break_wire() {
    local reply aim
    # `ctl break X Y Z` resolves the block but needs a visible face from the
    # eye. Aim at the block without naming a face: a wire is a thin post, and
    # its south/west faces are empty (naming one reports "no face … visible").
    aim=$(ctl look-at-block "$1" "$2" "$3" 2>&1) \
        || fail "cannot aim at $1 $2 $3: $(tr -d '\n' <<<"$aim" | cut -c1-300) at $(ctl state | jq -c '.player.position')"
    ctl wait 2 >/dev/null
    reply=$(ctl break "$1" "$2" "$3") || fail "cannot break $1 $2 $3: $reply"
}
# `/setblock … destroy` runs the old block's loot table and the block-drop
# hooks: the wire loot path now that a wire left click is cancelled (segment
# destroy below).
destroy_at() { # x y z
    ctl command "execute in minecraft:the_end run setblock $1 $2 $3 minecraft:air destroy" >/dev/null
}
lamp_state() { ctl block 0 64 -1 | jq -r '.state'; }
lamp_at() { ctl block "$1" "$2" "$3" | jq -r '.state'; }
expect_lamp_at() {
    local state
    state=$(lamp_at "$1" "$2" "$3")
    if ! echo "$state" | grep -q "lit=$4"; then
        echo "FAIL: expected lamp at $1,$2,$3 lit=$4, got $state" >&2
        exit 1
    fi
    echo "lamp $1,$2,$3: $state"
}
expect_lamp() {
    local state
    state=$(lamp_state)
    if ! echo "$state" | grep -q "lit=$1"; then
        echo "FAIL: expected lit=$1, got $state" >&2
        ctl block 0 64 0 >&2 || true
        exit 1
    fi
    echo "lamp: $state"
}
expect_latch_state() {
    local state
    state=$(ctl block 0 64 0 | jq -r '.state')
    case "$state" in
        *"$1"*) echo "latch: $state" ;;
        *) echo "FAIL: expected latch state to contain $1, got $state" >&2; exit 1 ;;
    esac
}

# The block state at a position, or nothing if the read failed.
state_at() { ctl block "$1" "$2" "$3" | jq -r '.state // empty'; }
expect_state_has() { # x y z substring
    local state
    state=$(state_at "$1" "$2" "$3")
    case "$state" in
        *"$4"*) echo "state $1,$2,$3: $state" ;;
        *)
            echo "FAIL: expected state at $1,$2,$3 to contain $4, got $state" >&2
            exit 1
            ;;
    esac
}
# The block at a position is air (an unloaded read is not air).
expect_air() { # x y z
    local name
    name=$(ctl block "$1" "$2" "$3" | jq -r '.name // .block // ""')
    if [ "$name" != "minecraft:air" ]; then
        echo "FAIL: expected air at $1,$2,$3, got '$name'" >&2
        exit 1
    fi
    echo "block $1,$2,$3: air"
}
# An empty wire: the wire block with every subwire property false.
expect_empty_wire() { # x y z
    local state face
    state=$(state_at "$1" "$2" "$3")
    case "$state" in
        morered:*wire*) ;;
        *)
            echo "FAIL: expected an empty wire at $1,$2,$3, got '$state'" >&2
            exit 1
            ;;
    esac
    for face in down up north south west east; do
        case "$state" in
            *"$face=true"*)
                echo "FAIL: expected an empty wire at $1,$2,$3, got $state" >&2
                exit 1
                ;;
        esac
    done
    echo "empty wire $1,$2,$3: $state"
}

# The held stack through the server's own view (`/data get entity @s SelectedItem`).
selected_item_text() {
    ctl command "data get entity @s SelectedItem" | jq -r '.chat // [] | join(" ")'
}
expect_selected_damage() { # damage
    local text
    text=$(selected_item_text)
    case "$text" in
        *"\"minecraft:damage\": $1"*) echo "selected spool damage: $1" ;;
        *)
            echo "FAIL: expected the held spool at damage $1, got: $text" >&2
            exit 1
            ;;
    esac
}
expect_no_selected_spool() {
    local text
    text=$(selected_item_text)
    case "$text" in
        *redwire_spool*)
            echo "FAIL: the spool should be gone, got: $text" >&2
            exit 1
            ;;
        *) echo "selected item after the break: $text" ;;
    esac
}
# One post's saved link list (`connections`, relative offsets).
post_links_text() {
    ctl command "execute in minecraft:the_end run data get block $1 $2 $3 connections" \
        | jq -r '.chat // [] | join(" ")'
}
expect_post_links() { # x y z offset-text
    local text
    text=$(post_links_text "$1" "$2" "$3")
    case "$text" in
        *"$4"*) echo "post $1,$2,$3 connections: $text" ;;
        *)
            echo "FAIL: expected post $1,$2,$3 to link $4, got: $text" >&2
            exit 1
            ;;
    esac
}
expect_post_unlinked() { # x y z offset-text
    local text
    text=$(post_links_text "$1" "$2" "$3")
    case "$text" in
        *"$4"*)
            echo "FAIL: post $1,$2,$3 still links $4: $text" >&2
            exit 1
            ;;
        *) echo "post $1,$2,$3 has no link to $4: $text" ;;
    esac
}
# A click that must work: its error is the failure message instead of being
# lost in a redirect. The eye can be a tick behind a teleport, so aim first and
# retry once.
interact_at() { # x y z face
    local out
    ctl look-at-block "$1" "$2" "$3" >/dev/null 2>&1 || true
    ctl wait 2
    if ! out=$(ctl interact "$1" "$2" "$3" "$4" 2>&1); then
        ctl look-at-block "$1" "$2" "$3" >/dev/null 2>&1 || true
        ctl wait 4
        out=$(ctl interact "$1" "$2" "$3" "$4" 2>&1) \
            || fail "interact at $1,$2,$3 face $4: $out"
    fi
}
# A left click that must land on the block at x y z: aim, verify the crosshair
# names it, retry a few times (the eye can lag a teleport), then click.
click_on_block() { # x y z aimx aimy aimz
    local tries=0 hit=false
    while [ "$tries" -lt 4 ]; do
        ctl look-at "$4" "$5" "$6" >/dev/null 2>&1 || true
        ctl wait 2
        hit=$(ctl looking-at | jq -r --argjson x "$1" --argjson y "$2" --argjson z "$3" \
            '.block.pos == [$x, $y, $z]' 2>/dev/null || echo false)
        [ "$hit" = true ] && break
        tries=$((tries + 1))
    done
    [ "$hit" = true ] || fail "cannot aim at $1,$2,$3"
    ctl mouse left click >/dev/null
}
# Aim at a block with a right click: the eye can lag a teleport or a model
# update, so aim, verify the crosshair names the support, retry a few times,
# then right-click. `ctl tp` moves the client only; the server re-syncs it and
# does the use-item raycast, so callers teleport through `tp_to`.
right_click_block() { # block x y z, aim ax ay az
    local tries=0 hit=false
    while [ "$tries" -lt 4 ]; do
        ctl look-at "$4" "$5" "$6" >/dev/null 2>&1 || true
        ctl wait 2
        hit=$(ctl looking-at | jq -r --argjson x "$1" --argjson y "$2" --argjson z "$3" \
            '.block.pos == [$x, $y, $z]' 2>/dev/null || echo false)
        [ "$hit" = true ] && break
        tries=$((tries + 1))
    done
    [ "$hit" = true ] || fail "cannot aim at $1,$2,$3 (looking-at: $(ctl looking-at 2>&1 | head -c 300)) at $(ctl state | jq -c '{pos:.player.position,selected}')"
    ctl mouse right click >/dev/null 2>&1 || true
    ctl wait 4
}
# `ctl tp` sets the client position only (the server re-syncs it), so a move
# the server must see is the teleport command, as in the wire-item phase.
tp_to() { # x y z
    ctl command "execute in minecraft:the_end run tp @s $1 $2 $3" >/dev/null
}

# The wire's saved per-face power (`Data get block`; upstream
# `WireBlockEntity.POWER` is a six-int array in doubled units).
wire_power_text() {
    ctl command "execute in minecraft:the_end run data get block $1 $2 $3 power" \
        | jq -r '.chat // [] | join(" ")'
}
expect_wire_power() { # x y z expected-down-raw
    local text first
    text=$(wire_power_text "$1" "$2" "$3")
    # `|| true`: a reply with no `[I; ...` must report the assertion, not kill
    # the script under `set -e`.
    first=$(printf '%s' "$text" | grep -oE '\[I; *-?[0-9]+' | grep -oE -- '-?[0-9]+$' || true)
    if [ -z "$first" ]; then
        # A wire with nothing stored replies "Found no elements matching power"
        # at this pin (an unpowered wire saves no array). That is power 0, but
        # only for a block that is still our wire: check that first.
        local state
        state=$(ctl block "$1" "$2" "$3" | jq -r '.block // ""')
        case "$state" in
            morered:*wire*|morered:*cable*)
                if [ "$4" = 0 ]; then
                    echo "wire $1,$2,$3: no stored power at $state (0)"
                    return 0
                fi ;;
        esac
        echo "FAIL: expected wire $1,$2,$3 down power $4, got: '${text}' (block '${state}')" >&2
        exit 1
    fi
    if [ "$first" != "$4" ]; then
        echo "FAIL: expected wire $1,$2,$3 down power $4, got: '${text}'" >&2
        exit 1
    fi
    echo "wire $1,$2,$3 power: $text"
}

# A bundled cable's saved channel power: `power.<face>` is a sixteen-int array
# (`BundledCableBlockEntity`'s per-face per-channel table, doubled units).
cable_channel_power() { # x y z face channel
    local text
    text=$(ctl command "execute in minecraft:the_end run data get block $1 $2 $3 power.$4" \
        | jq -r '.chat // [] | join(" ")')
    printf '%s' "$text" \
        | sed -E 's/.*\[I; *([0-9, ]+)\].*/\1/' \
        | awk -v slot="$5" -F',' '{ value=$(slot + 1); gsub(/[^0-9]/,"",value); print value }'
}
expect_cable_power() { # x y z face channel expected
    local got
    got=$(cable_channel_power "$1" "$2" "$3" "$4" "$5")
    if [ "$got" != "$6" ]; then
        echo "FAIL: expected cable $1,$2,$3 $4 channel $5 raw $6, got '$got'" >&2
        ctl command "execute in minecraft:the_end run data get block $1 $2 $3 power.$4" >&2 || true
        exit 1
    fi
    echo "cable $1,$2,$3 $4 channel $5: $got"
}

# A bitwise plate's stored per-channel power (`ChanneledPowerStorageBlockEntity`
# `power`, a 16-byte array; printed as `[B; 31b, 0b, ...]`).
bitwise_channel_power() { # x y z channel
    local text
    text=$(ctl command "execute in minecraft:the_end run data get block $1 $2 $3 power" \
        | jq -r '.chat // [] | join(" ")')
    printf '%s' "$text" \
        | sed -E 's/.*\[B; *([0-9, b]+)\].*/\1/' \
        | awk -v slot="$4" -F',' '{ value=$(slot + 1); gsub(/[^0-9]/,"",value); print value }'
}
expect_bitwise_power() { # x y z channel expected
    local got
    got=$(bitwise_channel_power "$1" "$2" "$3" "$4")
    if [ "$got" != "$5" ]; then
        echo "FAIL: expected bitwise plate $1,$2,$3 channel $4 raw $5, got '$got'" >&2
        ctl command "execute in minecraft:the_end run data get block $1 $2 $3 power" >&2 || true
        exit 1
    fi
    echo "bitwise plate $1,$2,$3 channel $4: $got"
}

# A bundled cable post's saved channel power
# (`BundledCablePostBlockEntity.POWER`, a 16-byte array).
bundled_post_channel_power() { # x y z channel
    local text
    text=$(ctl command "execute in minecraft:the_end run data get block $1 $2 $3 power" \
        | jq -r '.chat // [] | join(" ")')
    printf '%s' "$text" \
        | sed -E 's/.*\[B; *([0-9, b]+)\].*/\1/' \
        | awk -v slot="$4" -F',' '{ value=$(slot + 1); gsub(/[^0-9]/,"",value); print value }'
}
expect_bundled_post_power() { # x y z channel expected
    local got
    got=$(bundled_post_channel_power "$1" "$2" "$3" "$4")
    if [ "$got" != "$5" ]; then
        echo "FAIL: expected bundled post $1,$2,$3 channel $4 raw $5, got '$got'" >&2
        ctl command "execute in minecraft:the_end run data get block $1 $2 $3 power" >&2 || true
        exit 1
    fi
    echo "bundled post $1,$2,$3 channel $4: $got"
}

# The two-input rig's two output lamps: channel 1 at (0,65,41), channel 5 at
# (1,65,42).
expect_outputs() { # channel-1 lit, channel-5 lit
    expect_lamp_at 0 65 41 "$1"
    expect_lamp_at 1 65 42 "$2"
}

SAMPLES=$SCRATCH/pulse-samples.txt
SAMPLE_IN=$SCRATCH/pulse-samples.in
# Raise B at (0,64,1) and sample the pulse gate and its lamp in the same
# script, one command per tick. The lamp records the pulse: it stays lit four
# ticks after the pulse's power drops (RedstoneLampBlock schedules its off),
# so the 2-tick `powered` window is observable through it even though a ctl
# read lags the world by about a tick. Fails unless a lit lamp sample is
# followed by the gate's clear (`input_b=true,powered=false`).
pulse_sample() {
    local seen_lit=0 cleared=0 line state
    {
        echo "command execute in minecraft:the_end run setblock 0 64 1 minecraft:redstone_block"
        for _ in $(seq 1 12); do
            # `script` runs lines back to back, so without an explicit tick
            # between samples all reads land in the same tick.
            echo "wait 1"
            echo "block 0 64 -1"
            echo "block 0 64 0"
        done
    } > "$SAMPLE_IN"
    ctl script "$SAMPLE_IN" > "$SAMPLES" || true
    echo "-- pulse samples (lamp, gate) --"
    while IFS= read -r line; do
        state=$(echo "$line" | jq -r '.state // empty')
        [ -n "$state" ] || continue
        case "$state" in
            *redstone_lamp*lit=true*) seen_lit=1; echo "  lamp lit: $state" ;;
            *pulse_gate*input_b=true,powered=false*)
                if [ "$seen_lit" = 1 ]; then
                    cleared=1
                    echo "  gate cleared: $state"
                    break
                fi
                ;;
        esac
    done < "$SAMPLES"
    if [ "$seen_lit" != 1 ]; then
        echo "FAIL: the pulse never lit the lamp after the rising edge" >&2
        exit 1
    fi
    if [ "$cleared" != 1 ]; then
        echo "FAIL: the sample never showed the pulse clear (input_b=true,powered=false)" >&2
        exit 1
    fi
    echo "pulse: lit the lamp and cleared in the sampled window"
}

cleanup() {
    local status=$?
    ctl quit >/dev/null 2>&1 || true
    sleep 1
    if [ -f "$SCRATCH/logs/latest.log" ]; then
        cp "$SCRATCH/logs/latest.log" "$PORT/target/last-game.log" 2>/dev/null || true
    fi
    rm -rf "$SCRATCH" 2>/dev/null || true
    # Last line of every run: `check-e2e-logs.py` reads it as the verdict.
    echo "EXIT:$status"
}
trap cleanup EXIT

trap cleanup EXIT

launch() { # launch [WORLD] [GAME]
    local world=${1:-$WORLD}
    local game=${2:-$GAME}
    rm -f "$SOCK"
    cd "$SCRATCH"
    local args=(--game "$game" --world "$world" --seed 20261103 --creative --offscreen --wait
                --resources "$RES")
    if [ -n "$CONTENT_DIR" ]; then
        args+=(--dev-mod "$CONTENT_DIR")
    fi
    local reply
    if ! reply=$("$CTL" --socket "$SOCK" launch "${args[@]}" 2>&1); then
        fail "launch (${args[*]}): $reply"
    fi
    ctl wait-ready 120
}

# CONTROL_GAME=...: a game without the package must know neither the plate nor the
# spool. That is what makes the scenario's ids evidence of the package.
control_leg() {
    echo "== control: a game without this package =="
    launch "$CONTROL_WORLD" "$CONTROL_GAME"
    ctl command "execute in minecraft:the_end run tp @s 0.5 64 0.5" >/dev/null
    ctl wait 40
    ctl command "execute in minecraft:the_end run fill -6 63 -6 6 63 6 minecraft:stone" >/dev/null
    ctl command "execute in minecraft:the_end run fill -6 64 -6 6 70 6 minecraft:air" >/dev/null
    ctl wait 6
    ctl command "execute in minecraft:the_end run setblock 0 64 0 morered:and_gate[facing=down,rotation=0,input_a=false,input_b=false,input_c=false]" >/dev/null 2>&1 || true
    ctl wait 6
    local name
    name=$(ctl block 0 64 0 | jq -r '.name // .block // empty')
    [ "$name" = "minecraft:air" ] || fail "the control game holds $name, so the plate id was known"
    ctl command "item replace entity @s hotbar.0 with morered:redwire_spool 1" >/dev/null 2>&1 || true
    ctl wait 4
    ctl inventory | jq -e '[.hotbar[], .main[] | select(.item == "morered:redwire_spool")] | length == 0' >/dev/null \
        || fail "the control game has a redwire spool, so the package did not supply it"
    echo "  without the package: no spool item, the plate cell stayed $name"
    ctl quit >/dev/null 2>&1 || true
    # The process exits after the quit reply; launching the next game in the
    # same home while it still runs is refused (ctl launch exit 3).
    for _ in $(seq 1 60); do
        ctl state >/dev/null 2>&1 || break
        sleep 1
    done
    # The socket closes before the process finishes writing its log.
    sleep 3
}

echo "== launch (The End, the launcher-built game) =="
if [ -n "$CONTROL_GAME" ]; then control_leg; fi
launch
ctl command "execute in minecraft:the_end run tp @s 0.5 64 0.5"
ctl wait 10
ctl command "execute in minecraft:the_end run fill -6 63 -6 6 63 6 minecraft:stone"
ctl command "execute in minecraft:the_end run fill -6 64 -6 6 70 6 minecraft:air"
# The wire rigs: a floor and clear air in five bands (a three-wire lamp rig,
# the decay line, the counterfactual line, the diode input, the lever and
# repeater rig).
ctl command "execute in minecraft:the_end run fill -2 63 8 40 63 12 minecraft:stone"
ctl command "execute in minecraft:the_end run fill -2 64 8 40 67 12 minecraft:air"
ctl command "execute in minecraft:the_end run fill 0 63 13 33 63 15 minecraft:stone"
ctl command "execute in minecraft:the_end run fill 0 64 13 33 67 15 minecraft:air"
ctl command "execute in minecraft:the_end run fill 0 63 16 21 63 17 minecraft:stone"
ctl command "execute in minecraft:the_end run fill 0 64 16 21 67 17 minecraft:air"
ctl command "execute in minecraft:the_end run fill 0 63 20 6 63 22 minecraft:stone"
ctl command "execute in minecraft:the_end run fill 0 64 20 6 67 22 minecraft:air"
ctl command "execute in minecraft:the_end run fill 9 63 23 12 63 26 minecraft:stone"
ctl command "execute in minecraft:the_end run fill 9 64 23 12 67 26 minecraft:air"
ctl command "execute in minecraft:the_end run fill 13 63 27 21 63 29 minecraft:stone"
ctl command "execute in minecraft:the_end run fill 13 64 27 21 67 29 minecraft:air"
# The bundled cable band: relay bridges, a three-cable line and a red alloy
# wire differential on the same floor.
ctl command "execute in minecraft:the_end run fill -2 63 30 8 63 34 minecraft:stone"
ctl command "execute in minecraft:the_end run fill -2 64 30 8 67 34 minecraft:air"
# The bitwise rigs: a floor for the NOT/diode band (z=36..39) and the
# two-input truth-table band (z=41..46).
ctl command "execute in minecraft:the_end run fill -4 63 36 8 63 46 minecraft:stone"
ctl command "execute in minecraft:the_end run fill -4 64 36 8 68 46 minecraft:air"
# The coloured-cable band: a red line, a blue line beside it and an
# unpowered red line that the powered blue line must not feed. (z=54..58 is
# beyond the wire-post band, which owns z=48..52.)
ctl command "execute in minecraft:the_end run fill -4 63 53 10 63 58 minecraft:stone"
ctl command "execute in minecraft:the_end run fill -4 64 53 10 68 58 minecraft:air"
# The plate-placement band (z=59..67): a floor, a wall support and a ceiling
# support, plus the rod-rotation rig. Nothing is placed here at launch.
ctl command "execute in minecraft:the_end run fill -4 63 59 12 63 67 minecraft:stone"
ctl command "execute in minecraft:the_end run fill -4 64 59 12 72 67 minecraft:air"
ctl command "execute in minecraft:the_end run tp @s 3.5 64 3.5"
ctl wait 5

echo "== AND gate: unpowered is dark =="
setblock "0 64 -1 minecraft:air"
setblock "0 64 -1 minecraft:redstone_lamp"
setblock "0 64 0 morered:and_gate[facing=down,rotation=0,input_a=false,input_b=false,input_c=false]"
ctl wait 6
if [ "$SELFTEST" = 1 ]; then
    # The hosted inverted leg accepts a failed run only when this marker is in
    # the log (ports/_shared/github-actions-pipeline.md); the assertion below
    # must then fail, because the unpowered gate is dark.
    echo "(selftest, must fail): the unpowered AND gate is asserted lit"
    expect_lamp true   # selftest: the unpowered gate is asserted lit (must FAIL)
else
    expect_lamp false
fi

echo "== A+C only is still dark (AND, not OR) =="
setblock "1 64 0 minecraft:redstone_block"
setblock "-1 64 0 minecraft:redstone_block"
ctl wait 6
ctl block 0 64 0 | jq -r '.state' | grep -q "input_a=true,input_b=false,input_c=true" || {
    echo "FAIL: the gate did not store A+C, state=$(ctl block 0 64 0 | jq -r '.state')" >&2
    exit 1
}
expect_lamp false

echo "== all three inputs light the lamp =="
setblock "0 64 1 minecraft:redstone_block"
ctl wait 6
expect_lamp true

echo "== removing C darkens it again =="
setblock "-1 64 0 minecraft:air"
ctl wait 6
expect_lamp false

echo "== NOT gate: dark input lights, powered B darkens =="
setblock "1 64 0 minecraft:air"
setblock "0 64 1 minecraft:air"
setblock "0 64 -1 minecraft:air"
setblock "0 64 -1 minecraft:redstone_lamp"
setblock "0 64 0 morered:not_gate[facing=down,rotation=0,input_b=false]"
ctl wait 6
expect_lamp true
setblock "0 64 1 minecraft:redstone_block"
ctl wait 6
expect_lamp false

echo "== OR gate with A only lights (same input, different function) =="
setblock "0 64 1 minecraft:air"
setblock "0 64 -1 minecraft:air"
setblock "0 64 -1 minecraft:redstone_lamp"
setblock "0 64 0 morered:or_gate[facing=down,rotation=0,input_a=false,input_b=false,input_c=false]"
setblock "1 64 0 minecraft:redstone_block"
ctl wait 6
expect_lamp true

echo "== multiplexer: B selects C, otherwise A =="
setblock "1 64 0 minecraft:air"
setblock "0 64 1 minecraft:air"
setblock "-1 64 0 minecraft:air"
setblock "0 64 -1 minecraft:air"
setblock "0 64 -1 minecraft:redstone_lamp"
setblock "0 64 0 morered:multiplexer[facing=down,rotation=0,input_a=false,input_b=false,input_c=false]"
ctl wait 6
expect_lamp false
setblock "1 64 0 minecraft:redstone_block"
ctl wait 6
expect_lamp true
setblock "1 64 0 minecraft:air"
setblock "-1 64 0 minecraft:redstone_block"
ctl wait 6
expect_lamp false
setblock "0 64 1 minecraft:redstone_block"
ctl wait 6
expect_lamp true
setblock "-1 64 0 minecraft:air"
ctl wait 6
expect_lamp false
setblock "1 64 0 minecraft:redstone_block"
ctl wait 6
expect_lamp false
setblock "0 64 1 minecraft:air"
ctl wait 6
expect_lamp true

echo "== latch: set/hold/reset, complementary output =="
setblock "1 64 0 minecraft:air"
setblock "-1 64 0 minecraft:air"
setblock "0 64 1 minecraft:air"
setblock "0 64 -1 minecraft:air"
setblock "0 64 -1 minecraft:redstone_lamp"
setblock "0 64 1 minecraft:redstone_lamp"
setblock "0 64 0 morered:latch[facing=down,rotation=0,input_a=false,input_c=false,powered=false]"
ctl wait 6
expect_lamp false
expect_lamp_at 0 64 1 true
setblock "1 64 0 minecraft:redstone_block"
ctl wait 6
expect_lamp true
expect_lamp_at 0 64 1 false
setblock "1 64 0 minecraft:air"
ctl wait 6
expect_lamp true
setblock "-1 64 0 minecraft:redstone_block"
ctl wait 6
expect_lamp false
expect_lamp_at 0 64 1 true
# C stays on (stored reset). One command raises A, so a single evaluation
# sees A=C=true with was-reset: A sets the stored bit, both outputs go dark
# (upstream `getSignal` silences both faces while A and C are both high).
setblock "1 64 0 minecraft:redstone_block"
ctl wait 6
expect_lamp false
expect_lamp_at 0 64 1 false
expect_latch_state "input_a=true,input_c=true,powered=true"
# Release C first (A still high): the stored set bit holds.
setblock "-1 64 0 minecraft:air"
ctl wait 6
expect_lamp true
setblock "1 64 0 minecraft:air"
ctl wait 6
expect_lamp true
expect_lamp_at 0 64 1 false
expect_latch_state "input_a=false,input_c=false,powered=true"

echo "== pulse gate: a rising edge emits for two ticks, then clears =="
setblock "1 64 0 minecraft:air"
setblock "-1 64 0 minecraft:air"
setblock "0 64 1 minecraft:air"
setblock "0 64 -1 minecraft:air"
setblock "0 64 -1 minecraft:redstone_lamp"
setblock "0 64 0 morered:pulse_gate[facing=down,rotation=0,input_b=false,powered=false]"
ctl wait 6
expect_lamp false
expect_state_has 0 64 0 "input_b=false,powered=false"

echo "== rising edge: powered=true at least once, cleared in the same window =="
pulse_sample
# `ctl script` can return on the clear's tick; let the lamp's neighbour update
# flush before reading it (otherwise the read races the clear's notification).
ctl wait 2
expect_state_has 0 64 0 "input_b=true,powered=false"
expect_lamp false

echo "== not held: B stays powered and the output stays low =="
ctl wait 10
expect_state_has 0 64 0 "input_b=true,powered=false"
expect_lamp false

echo "== falling edge keeps it low; a new rising edge pulses again =="
setblock "0 64 1 minecraft:air"
ctl wait 6
expect_state_has 0 64 0 "input_b=false,powered=false"
expect_lamp false
pulse_sample
expect_state_has 0 64 0 "input_b=true,powered=false"

echo "== differential: a diode in the same wiring holds (lamp lit with B on) =="
setblock "1 64 0 minecraft:air"
setblock "-1 64 0 minecraft:air"
setblock "0 64 0 morered:diode[facing=down,rotation=0,input_b=false]"
ctl wait 6
expect_lamp true
expect_state_has 0 64 0 "input_b=true"
setblock "0 64 0 minecraft:stone"
ctl wait 6
expect_lamp false
expect_state_has 0 64 0 "minecraft:stone"

echo "== a pulse drives a latch (another gate): set and hold, reset by C =="
setblock "0 64 1 minecraft:air"
setblock "3 64 0 morered:pulse_gate[facing=down,rotation=0,input_b=false,powered=false]"
setblock "3 64 -1 morered:latch[facing=down,rotation=1,input_a=false,input_c=false,powered=false]"
setblock "4 64 -1 minecraft:redstone_lamp"
setblock "3 64 -2 minecraft:air"
ctl wait 6
expect_lamp_at 4 64 -1 false
setblock "3 64 1 minecraft:redstone_block"
ctl wait 10
expect_lamp_at 4 64 -1 true
expect_state_has 3 64 -1 "powered=true"
expect_lamp_at 4 64 -1 true
setblock "3 64 1 minecraft:air"
ctl wait 6
expect_lamp_at 4 64 -1 true
setblock "3 64 -2 minecraft:redstone_block"
ctl wait 6
expect_lamp_at 4 64 -1 false
expect_state_has 3 64 -1 "powered=false"
setblock "3 64 -2 minecraft:air"
setblock "3 64 1 minecraft:air"

echo "== all 96 pulse states are accepted (6 facing x 4 rotation x input_b x powered) =="
count=0
for facing in down up north south west east; do
    for rotation in 0 1 2 3; do
        for input_b in false true; do
            for powered in false true; do
                setblock "5 64 3 morered:pulse_gate[facing=$facing,rotation=$rotation,input_b=$input_b,powered=$powered]"
                count=$((count + 1))
            done
        done
    done
done
echo "accepted $count pulse states"
[ "$count" = 96 ] || { echo "FAIL: expected 96 states, set $count" >&2; exit 1; }
# A `command` is queued to the server thread, so let it land before reading.
setblock "5 64 3 morered:pulse_gate[facing=east,rotation=2,input_b=false,powered=false]"
ctl wait 2
expect_state_has 5 64 3 "facing=east,input_b=false,powered=false,rotation=2"
setblock "5 64 3 morered:pulse_gate[facing=up,rotation=3,input_b=false,powered=true]"
ctl wait 2
expect_state_has 5 64 3 "facing=up,input_b=false,powered=true,rotation=3"
# rotation 1 on a down attachment reads B from the west: power it so the
# stored `input_b=true` is also the world's answer and survives the tick.
setblock "4 64 3 minecraft:redstone_block"
setblock "5 64 3 morered:pulse_gate[facing=down,rotation=1,input_b=true,powered=false]"
ctl wait 2
expect_state_has 5 64 3 "facing=down"
expect_state_has 5 64 3 "rotation=1"
expect_state_has 5 64 3 "input_b=true"
setblock "5 64 3 minecraft:air"
setblock "4 64 3 minecraft:air"

echo "== counterfactual: stone in place of the gate stays dark with all inputs =="
setblock "0 64 0 minecraft:stone"
setblock "0 64 1 minecraft:redstone_block"
setblock "-1 64 0 minecraft:redstone_block"
setblock "0 64 -1 minecraft:redstone_lamp"
ctl wait 6
expect_lamp false

echo "== pulse persistence: the clear is a block tick saved with its chunk =="
# A second rig far from the origin, where only the player keeps chunks loaded
# (the dragon arena ticket holds the origin), so a teleport away really
# unloads it and the pending clear is saved with the chunk.
P_X=2000; P_Y=64; P_Z=0; FAR_X=2512
ctl command "execute in minecraft:the_end run tp @s $FAR_X.5 $P_Y $P_Z.5" >/dev/null
ctl wait 40
ctl command "execute in minecraft:the_end run fill $((FAR_X-4)) $((P_Y-1)) -4 $((FAR_X+4)) $((P_Y-1)) 4 minecraft:stone" >/dev/null
ctl command "execute in minecraft:the_end run fill $((FAR_X-4)) $P_Y -4 $((FAR_X+4)) $((P_Y+3)) 4 minecraft:air" >/dev/null
ctl command "execute in minecraft:the_end run tp @s $P_X.5 $P_Y $P_Z.5" >/dev/null
ctl wait 20
ctl command "execute in minecraft:the_end run fill $((P_X-2)) $((P_Y-1)) -2 $((P_X+2)) $((P_Y-1)) 2 minecraft:stone" >/dev/null
ctl command "execute in minecraft:the_end run fill $((P_X-2)) $P_Y -2 $((P_X+2)) $((P_Y+3)) 2 minecraft:air" >/dev/null
setblock "$P_X $P_Y -1 minecraft:redstone_lamp"
setblock "$P_X $P_Y 0 morered:pulse_gate[facing=down,rotation=0,input_b=false,powered=false]"
ctl wait 6
expect_state_has $P_X $P_Y 0 "input_b=false,powered=false"

echo "== pulse control: the same rig clears in the window without leaving =="
setblock "$P_X $P_Y 1 minecraft:redstone_block"
ctl wait 6
expect_state_has $P_X $P_Y 0 "input_b=true,powered=false"
echo "pulse control: armed and cleared without a chunk unload"

echo "== stone control: the same rig with stone stays dark =="
setblock "$P_X $P_Y 0 minecraft:stone"
setblock "$P_X $P_Y -1 minecraft:redstone_lamp"
ctl wait 4
expect_lamp_at $P_X $P_Y -1 false
setblock "$P_X $P_Y 1 minecraft:air"
setblock "$P_X $P_Y 0 morered:pulse_gate[facing=down,rotation=0,input_b=false,powered=false]"
ctl wait 4
expect_state_has $P_X $P_Y 0 "input_b=false,powered=false"

echo "== armed, chunk unloaded, back: the clear is saved, not lost =="
# Arm from B and leave in the same tick, stay away long enough for the chunk
# to unload (its pending block tick is saved with it), then return: the saved
# tick fires and drops `powered`, keeping `input_b`. The 0.2.4 package kept the
# clear in memory, so its gate came back still powered.
PULSE_RELOAD=$SCRATCH/pulse-reload.in
{
    echo "command execute in minecraft:the_end run setblock $P_X $P_Y 1 minecraft:redstone_block"
    echo "command execute in minecraft:the_end run tp @s $FAR_X.5 $P_Y $P_Z.5"
    echo "wait 100"
    echo "block $P_X $P_Y 0"
    echo "command execute in minecraft:the_end run tp @s $P_X.5 $P_Y $P_Z.5"
    echo "wait 1"
    echo "block $P_X $P_Y 0"
    echo "wait 2"
    echo "block $P_X $P_Y 0"
    echo "wait 6"
    echo "block $P_X $P_Y 0"
} > "$PULSE_RELOAD"
ctl script "$PULSE_RELOAD" > "$SCRATCH/pulse-reload.out" || true
echo "-- pulse reload timeline: away (must read loaded:false), then after the return --"
while IFS= read -r line; do
    echo "  $line"
done < "$SCRATCH/pulse-reload.out"
# The away read must show the rig's chunk unloaded: with it loaded, the clear
# would prove nothing about the saved tick.
away=$(grep -F '"pos":[2000,64,0]' "$SCRATCH/pulse-reload.out" | head -1)
if echo "$away" | jq -e '.loaded == false' >/dev/null; then
    echo "the rig's chunk was unloaded while away"
else
    echo "FAIL: the rig's chunk stayed loaded while away: $away" >&2
    exit 1
fi
expect_state_has $P_X $P_Y 0 "input_b=true,powered=false"
expect_lamp_at $P_X $P_Y -1 false
setblock "$P_X $P_Y 1 minecraft:air"
ctl wait 4
# Back to the main rig area; the far platform unloads with the player gone.
ctl command "execute in minecraft:the_end run tp @s 0.5 64 0.5" >/dev/null
ctl wait 10

echo "== wire: a three-wire line lights a lamp past its end =="
# The lamp is placed before the source so its own neighbour update sees the
# powered wire (lamps compute lit on neighbour changes).
setblock "4 64 8 minecraft:air"
setblock "4 64 8 minecraft:redstone_lamp"
setblock "1 64 8 morered:red_alloy_wire[down=true]"
setblock "2 64 8 morered:red_alloy_wire[down=true]"
setblock "3 64 8 morered:red_alloy_wire[down=true]"
setblock "0 64 8 minecraft:redstone_block"
ctl wait 10
expect_lamp_at 4 64 8 true
expect_state_has 1 64 8 "down=true"
expect_state_has 2 64 8 "down=true"
expect_state_has 3 64 8 "down=true"
expect_wire_power 1 64 8 29
expect_wire_power 2 64 8 28
expect_wire_power 3 64 8 27

echo "== wire: a subwire disconnects when its support is removed (updateShape) =="
setblock "8 64 8 morered:red_alloy_wire[down=true]"
setblock "8 63 8 minecraft:air"
ctl wait 6
expect_state_has 8 64 8 "down=false"
# A restored floor is a neighbour change: the wire is now empty and renders no
# edge, so it is removed (upstream's onRemove/neighborChanged rule). A floor
# restore never adds the subwire back: only placement does.
setblock "8 63 8 minecraft:stone"
ctl wait 6
expect_air 8 64 8

echo "== wire: power decays one per block (doubled) and reaches zero at wire 29 =="
# A 32-wire line on the floor, fed by a redstone block at its west end.
for x in $(seq 1 32); do
    setblock "$x 64 14 morered:red_alloy_wire[down=true]"
done
setblock "0 64 14 minecraft:redstone_block"
ctl wait 20
# Upstream stores power doubled: a 15 source gives 29, each step subtracts 1,
# and getSignal answers raw / 2. So wire n carries raw 30-n: 14,14,13,13,...
# and the last powered wire is 28 (raw 2); wire 29 (raw 1) already answers 0.
expect_wire_power 1 64 14 29
expect_wire_power 20 64 14 10
expect_wire_power 28 64 14 2
expect_wire_power 29 64 14 1
expect_wire_power 30 64 14 0
expect_wire_power 32 64 14 0

echo "== wire: the far lamp is dark, a lamp within 15 blocks is lit =="
setblock "30 64 15 minecraft:redstone_lamp"
ctl wait 6
expect_lamp_at 30 64 15 false
# A differential on the same rig: removing the source drops the whole line
# (data, because a lit lamp beside a wire would feed it back).
setblock "0 64 14 minecraft:air"
ctl wait 40
expect_wire_power 1 64 14 0
expect_wire_power 20 64 14 0
expect_lamp_at 30 64 15 false
setblock "0 64 14 minecraft:redstone_block"
ctl wait 20
expect_wire_power 1 64 14 29

echo "== wire: a twenty-wire line lights a lamp within 15 blocks =="
# A separate line (z=17) with the lamp placed before the source, so its own
# neighbour update sees the powered wire.
setblock "15 64 16 minecraft:redstone_lamp"
for x in $(seq 1 20); do
    setblock "$x 64 17 morered:red_alloy_wire[down=true]"
done
setblock "0 64 17 minecraft:redstone_block"
ctl wait 20
expect_lamp_at 15 64 16 true
# A redstone lamp is a signal sink, not a source: the wire keeps its own raw
# power (a 15 source gives 29 at wire 1, so wire 15 is 30 - 15 = 15).
expect_wire_power 15 64 17 15

echo "== wire: the middle wire carries the far side (lamp and data differential) =="
setblock "4 64 20 minecraft:air"
setblock "4 64 20 minecraft:redstone_lamp"
setblock "1 64 20 morered:red_alloy_wire[down=true]"
setblock "2 64 20 morered:red_alloy_wire[down=true]"
setblock "3 64 20 morered:red_alloy_wire[down=true]"
setblock "0 64 20 minecraft:redstone_block"
ctl wait 10
expect_lamp_at 4 64 20 true
expect_wire_power 1 64 20 29
expect_wire_power 3 64 20 27
setblock "2 64 20 minecraft:air"
ctl wait 10
expect_lamp_at 4 64 20 false
expect_wire_power 1 64 20 29
expect_wire_power 3 64 20 0
setblock "2 64 20 morered:red_alloy_wire[down=true]"
ctl wait 10
expect_lamp_at 4 64 20 true
expect_wire_power 3 64 20 27
# A stone block in place of the source keeps the line and lamp dead.
setblock "0 64 20 minecraft:stone"
ctl wait 40
expect_lamp_at 4 64 20 false
expect_wire_power 1 64 20 0
expect_wire_power 3 64 20 0

echo "== wire feeds a gate: the diode reads the wire and drives its lamp =="
# Diode at (10,64,24), facing=down, rotation=0: output north (lamp), B south.
setblock "10 64 23 minecraft:air"
setblock "10 64 23 minecraft:redstone_lamp"
setblock "10 64 24 morered:diode[facing=down,rotation=0,input_b=false]"
setblock "10 64 25 morered:red_alloy_wire[down=true]"
setblock "11 64 25 minecraft:redstone_block"
ctl wait 10
expect_state_has 10 64 24 "input_b=true"
expect_lamp_at 10 64 23 true
setblock "11 64 25 minecraft:air"
ctl wait 10
expect_wire_power 10 64 25 0
expect_state_has 10 64 24 "input_b=false"
expect_lamp_at 10 64 23 false

echo "== wire reads a vanilla lever and a repeater =="
setblock "14 64 28 minecraft:lever[face=floor,facing=north,powered=false]"
setblock "15 64 28 morered:red_alloy_wire[down=true]"
ctl wait 6
expect_wire_power 15 64 28 0
setblock "14 64 28 minecraft:lever[face=floor,facing=north,powered=true]"
ctl wait 6
expect_wire_power 15 64 28 29
# The repeater faces west, so its output is the wire to its east.
setblock "17 64 28 minecraft:redstone_block"
setblock "18 64 28 minecraft:repeater[facing=west,delay=1,locked=false,powered=false]"
setblock "19 64 28 morered:red_alloy_wire[down=true]"
ctl wait 10
expect_state_has 18 64 28 "powered=true"
expect_wire_power 19 64 28 29

echo "== wire placement: the item attaches to the face it was clicked against =="
setblock "31 64 10 minecraft:air"
ctl command "execute in minecraft:the_end run tp @s 31.5 64 12.5"
ctl wait 4
ctl give morered:red_alloy_wire 4
ctl wait 2
ctl place 31 64 10 --item morered:red_alloy_wire
ctl wait 6
expect_state_has 31 64 10 "down=true"
expect_state_has 31 64 10 "axis=y"

echo "== wire item: a click on a sturdy face adds a subwire to the wire beside it =="
# `WireBlockItem.useOn`: clicking a sturdy face with the same wire item adds
# the subwire on the wire at the far side of that face, on the face touching
# the clicked block (the clicked face's opposite), keeping the wire's other
# subwires. Clicking the south face of the stone at (0,64,69) therefore adds
# north to the floor wire at (0,64,70), whose down stays.
ctl command "execute in minecraft:the_end run fill -2 63 68 6 63 72 minecraft:stone" >/dev/null
ctl command "execute in minecraft:the_end run fill -2 64 68 6 67 72 minecraft:air" >/dev/null
setblock "0 64 70 morered:red_alloy_wire[down=true]"
setblock "0 64 69 minecraft:stone"
ctl command "execute in minecraft:the_end run tp @s 0.5 64 71.5" >/dev/null
ctl wait 6
ctl command "gamemode survival @s" >/dev/null
ctl command "clear @s" >/dev/null
ctl give morered:red_alloy_wire 2 >/dev/null
ctl wait 2
ctl select morered:red_alloy_wire >/dev/null
ctl interact 0 64 69 south >/dev/null
ctl wait 6
expect_state_has 0 64 70 "north=true"
expect_state_has 0 64 70 "down=true"
wire_count=$(ctl inventory | jq -r '.counts["morered:red_alloy_wire"] // 0')
[ "$wire_count" = 1 ] || fail "the wire item click left $wire_count wire items, expected 1 (one consumed)"
echo "the wire item was consumed by the added subwire (2 -> 1)"
# A second click on the same, already attached face adds nothing and spends
# nothing (upstream falls through to ordinary placement, which cannot place
# into the non-empty wire cell).
ctl interact 0 64 69 south >/dev/null
ctl wait 4
wire_count=$(ctl inventory | jq -r '.counts["morered:red_alloy_wire"] // 0')
[ "$wire_count" = 1 ] || fail "a click on an already attached face spent an item ($wire_count left)"
expect_state_has 0 64 70 "north=true"
# Counterfactual: a stick (not a wire item) changes nothing on the same rig.
setblock "2 64 70 morered:red_alloy_wire[down=true]"
setblock "2 64 69 minecraft:stone"
ctl command "item replace entity @s hotbar.0 with minecraft:stick 1" >/dev/null
ctl wait 2
ctl select 1
ctl interact 2 64 69 south >/dev/null
ctl wait 4
expect_state_has 2 64 70 "north=false"
expect_state_has 2 64 70 "down=true"
if [ "$SELFTEST" = 1 ]; then
    # The generic inversion already fails at the AND gate, so this line is
    # not reached there; it keeps the family's own inversion honest if the
    # earlier assertion ever changes.
    echo "(selftest, must fail): the wire item's added subwire is asserted absent"
    expect_state_has 0 64 70 "north=false"
fi
ctl command "gamemode creative @s" >/dev/null
ctl command "clear @s" >/dev/null

echo "== setPlacedBy: a placed wire materialises an empty wire only in a corner cell =="
# `AbstractWireBlock.setPlacedBy` -> `addEmptyWireToAir`: when a wire is placed,
# an adjacent air cell becomes an empty wire block only when a perpendicular
# subwire of the placed wire corners there with a diagonal wire of the same
# block attached back toward the air. A lone wire materialises nothing.
echo "  band and wire items"
ctl command "execute in minecraft:the_end run fill 8 63 76 16 63 88 minecraft:stone"
ctl command "execute in minecraft:the_end run fill 8 64 76 16 70 88 minecraft:air"
ctl give morered:red_alloy_wire 8
# A give lands on the next tick: wait before selecting it.
ctl wait 2
ctl select morered:red_alloy_wire
ctl wait 2
# Rig A, the wire item's add path (upstream's second setPlacedBy call site):
# the floor wire at (10,64,79) is placed first (only the floor is beside it).
echo "  rig A: place the floor wire"
ctl command "execute in minecraft:the_end run tp @s 10.5 64 80.5"
ctl wait 4
ctl place 10 64 79 --item morered:red_alloy_wire
ctl wait 3
expect_state_has 10 64 79 "down=true"
# Then the support and a diagonal wire attached to its top.
setblock "10 64 78 minecraft:stone"
setblock "10 65 78 morered:red_alloy_wire[down=true]"
# The wire item click on the support's south face adds north to the wire at
# (10,64,79); the materialisation then fills the corner cell above it.
echo "  rig A: click the support's south face"
ctl interact 10 64 78 south
ctl wait 5
expect_state_has 10 64 79 "north=true"
expect_empty_wire 10 65 79
# The air beside the wire's other faces stays air.
expect_air 10 64 80
# Rig B, the block-placement hook: the wire placed on the floor at (14,64,84)
# has a diagonal wire in the hole south of its support, attached back north.
echo "  rig B: place on the floor beside the diagonal wire"
ctl command "execute in minecraft:the_end run tp @s 14.5 64 86.5"
ctl wait 4
setblock "14 63 85 morered:red_alloy_wire[north=true]"
ctl place 14 64 84 --item morered:red_alloy_wire
ctl wait 5
expect_state_has 14 64 84 "down=true"
expect_empty_wire 14 64 85
# Counterfactual: a lone wire (no perpendicular/diagonal pair) materialises
# nothing beside it.
echo "  counterfactual: a lone wire"
ctl command "execute in minecraft:the_end run tp @s 12.5 64 80.5"
ctl wait 4
ctl place 12 64 79 --item morered:red_alloy_wire
ctl wait 5
expect_state_has 12 64 79 "down=true"
expect_air 12 65 79
expect_air 12 64 80
# Removing the wire takes the empty corner block with it (no edge remains).
# Stand farther south so the eye ray to the wire stays under the empty block's
# slab above it and the wire's own face is the visible one.
ctl command "execute in minecraft:the_end run tp @s 10.5 64 82.5" >/dev/null
ctl wait 4
# The wire's left click is now cancelled (segment destroy), so the whole block
# is removed through the command's destroy mode (the loot path).
destroy_at 10 64 79
ctl wait 5
expect_air 10 65 79
ctl command "execute in minecraft:the_end run tp @s 3.5 64 3.5" >/dev/null
ctl wait 2

echo "== neighborChanged: a wire refills a cell that just became air =="
# `AbstractWireBlock.neighborChanged`: a non-empty wire re-runs
# addEmptyWireToAir when a neighbour becomes air. The pin's update_shape event
# carries the changed direction, position and state; its level is read-only,
# so the write is queued and applied at the level tick.
ctl command "execute in minecraft:the_end run tp @s 10.5 64 82.5" >/dev/null
ctl wait 2
setblock "10 64 78 minecraft:stone"
setblock "10 64 79 morered:red_alloy_wire[north=true]"
setblock "10 65 78 morered:red_alloy_wire[down=true]"
setblock "10 65 79 minecraft:stone"
ctl wait 4
expect_state_has 10 64 79 "north=true"
break_wire 10 65 79
ctl wait 6
expect_state_has 10 64 79 "north=true"
expect_empty_wire 10 65 79
ctl screenshot "$SHOT_DIR/wire-rematerialise.png" >/dev/null 2>&1 || true
echo "  screenshot: wire-rematerialise.png (read-open by the agent, never committed)"
# Counterfactual: the same stone beside a wire with no diagonal wire stays air.
setblock "12 64 78 minecraft:stone"
setblock "12 64 79 morered:red_alloy_wire[north=true]"
setblock "12 65 79 minecraft:stone"
ctl wait 4
break_wire 12 65 79
ctl wait 6
expect_state_has 12 64 79 "north=true"
expect_air 12 65 79
echo "neighborChanged materialisation: the corner cell refilled, the no-diagonal cell stayed air"
ctl command "execute in minecraft:the_end run tp @s 3.5 64 3.5" >/dev/null
ctl wait 2

echo "== all 64 wire states are accepted (6 interior faces) =="
count=0
for down in false true; do
    for up in false true; do
        for north in false true; do
            for south in false true; do
                for west in false true; do
                    for east in false true; do
                        setblock "5 64 4 morered:red_alloy_wire[down=$down,up=$up,north=$north,south=$south,west=$west,east=$east]"
                        count=$((count + 1))
                    done
                done
            done
        done
    done
done
echo "accepted $count wire states"
[ "$count" = 64 ] || { echo "FAIL: expected 64 states, set $count" >&2; exit 1; }
setblock "5 64 4 morered:red_alloy_wire[down=true,east=true]"
ctl wait 2
expect_state_has 5 64 4 "down=true"
expect_state_has 5 64 4 "east=true"
expect_state_has 5 64 4 "north=false"
# Every axis value (the content shape selector) is accepted too.
for axis in x y z; do
    setblock "6 64 4 morered:red_alloy_wire[axis=$axis,down=true]"
done
ctl wait 2
expect_state_has 6 64 4 "axis=z"

echo "== bundled cable: a relay bridge lights channel 3, channel 5 stays dark =="
# The bundle has no vanilla input or output (upstream `BundledCableBlock` is
# not a signal source); the relay plate is the single-channel bridge. Relay A
# (channel 3) reads the redstone block above it and seeds cable 1's west-side
# `down` subwire; the three-cable line carries channel 3 only; relay B lights
# its lamp and the channel-5 relay stays dark.
setblock "0 64 31 morered:bundled_cable_relay_plate[channel=3]"
setblock "1 64 31 morered:bundled_network_cable[down=true]"
setblock "2 64 31 morered:bundled_network_cable[down=true]"
setblock "3 64 31 morered:bundled_network_cable[down=true]"
setblock "4 64 31 morered:bundled_cable_relay_plate[channel=3]"
setblock "4 65 31 minecraft:redstone_lamp"
setblock "2 64 32 morered:bundled_cable_relay_plate[channel=5]"
setblock "2 65 32 minecraft:redstone_lamp"
setblock "3 65 31 minecraft:redstone_lamp"
setblock "0 65 31 minecraft:redstone_block"
ctl wait 10
expect_lamp_at 4 65 31 true
expect_lamp_at 2 65 32 false
# Differential: a vanilla lamp beside a bundled cable carries nothing; the
# relay is what turns the channel into redstone.
expect_lamp_at 3 65 31 false
expect_cable_power 1 64 31 down 3 29
expect_cable_power 2 64 31 down 3 28
expect_cable_power 3 64 31 down 3 27
expect_cable_power 2 64 31 down 5 0
expect_state_has 1 64 31 "down=true"
expect_state_has 0 64 31 "channel=3"

echo "== bundled cable: the same rig with a red alloy wire lights its lamp directly =="
# The wire-to-lamp differential: a red alloy wire on the same floor and a lamp
# beside it light, while the cable's lamp above stays dark.
setblock "1 64 33 morered:red_alloy_wire[down=true]"
setblock "2 64 33 morered:red_alloy_wire[down=true]"
setblock "3 64 33 morered:red_alloy_wire[down=true]"
setblock "4 64 33 minecraft:redstone_lamp"
setblock "0 64 33 minecraft:redstone_block"
ctl wait 10
expect_lamp_at 4 64 33 true

echo "== bundled cable: removing the source drains channel 3 =="
setblock "0 65 31 minecraft:air"
ctl wait 12
expect_lamp_at 4 65 31 false
expect_cable_power 1 64 31 down 3 0
expect_cable_power 3 64 31 down 3 0
setblock "0 65 31 minecraft:redstone_block"
ctl wait 10
expect_lamp_at 4 65 31 true

echo "== bundled cable: removing a middle cable cuts the far side =="
setblock "2 64 31 minecraft:air"
ctl wait 12
expect_lamp_at 4 65 31 false
expect_cable_power 1 64 31 down 3 29
expect_cable_power 3 64 31 down 3 0
setblock "2 64 31 morered:bundled_network_cable[down=true]"
ctl wait 10
expect_lamp_at 4 65 31 true

echo "== bundled cable: stone in place of the relay bridge stays dark =="
setblock "0 64 31 minecraft:stone"
ctl wait 10
expect_lamp_at 4 65 31 false
setblock "0 64 31 morered:bundled_cable_relay_plate[channel=3]"
ctl wait 10
expect_lamp_at 4 65 31 true

echo "== all 64 bundled cable states are accepted (6 subwires) =="
count=0
for down in false true; do
    for up in false true; do
        for north in false true; do
            for south in false true; do
                for west in false true; do
                    for east in false true; do
                        setblock "5 64 4 morered:bundled_network_cable[down=$down,up=$up,north=$north,south=$south,west=$west,east=$east]"
                        count=$((count + 1))
                    done
                done
            done
        done
    done
done
echo "accepted $count cable states"
[ "$count" = 64 ] || { echo "FAIL: expected 64 cable states, set $count" >&2; exit 1; }
# The round-trip read is taken on a clean cell: the sweep leaves forced,
# unsupported states and their queued work at (5,64,4), and a run has read
# air there after the final setblock (the Rust package was unchanged; the
# sweep's own residue races the read). Its two subwires get real supports,
# because the cable solve prunes an unsupported subwire. A specific state
# that cannot be placed and read back still fails here.
setblock "5 63 6 minecraft:stone"
setblock "6 64 6 minecraft:stone"
setblock "5 64 6 morered:bundled_network_cable[down=true,east=true]"
ctl wait 2
expect_state_has 5 64 6 "down=true"
expect_state_has 5 64 6 "east=true"
expect_state_has 5 64 6 "north=false"

echo "== all 16 bundled cable relay channel states are accepted =="
count=0
for channel in $(seq 0 15); do
    setblock "6 64 4 morered:bundled_cable_relay_plate[channel=$channel]"
    count=$((count + 1))
done
echo "accepted $count relay states"
[ "$count" = 16 ] || { echo "FAIL: expected 16 relay states, set $count" >&2; exit 1; }
setblock "6 64 4 morered:bundled_cable_relay_plate[channel=9]"
ctl wait 2
expect_state_has 6 64 4 "channel=9"

echo "== bitwise NOT: cable A channel 1 high writes channel 1 low on cable B =="
# NOT at (0,64,37) facing=down, rotation=0: output north (0,64,36), input B
# south (0,64,38). Input relay ch1 at (1,64,38) reads the block above it;
# output relay ch1 at (-1,64,36) drives the lamp above.
setblock "0 64 37 morered:bitwise_not_gate[facing=down,rotation=0]"
setblock "0 64 38 morered:bundled_network_cable[down=true]"
setblock "1 64 38 morered:bundled_cable_relay_plate[channel=1]"
setblock "1 65 38 minecraft:redstone_block"
setblock "0 64 36 morered:bundled_network_cable[down=true]"
setblock "-1 64 36 morered:bundled_cable_relay_plate[channel=1]"
setblock "-1 65 36 minecraft:redstone_lamp"
ctl wait 14
expect_state_has 0 64 37 "facing=down"
expect_state_has 0 64 37 "rotation=0"
expect_cable_power 0 64 38 down 1 29
expect_cable_power 0 64 36 down 1 0
expect_lamp_at -1 65 36 false
expect_bitwise_power 0 64 37 1 0

echo "== bitwise NOT: source removed -> output 31 (seed 30) and the lamp lights =="
setblock "1 65 38 minecraft:air"
ctl wait 14
expect_cable_power 0 64 38 down 1 0
expect_cable_power 0 64 36 down 1 30
expect_lamp_at -1 65 36 true
expect_bitwise_power 0 64 37 1 31

echo "== bitwise diode differential: same cable, same source, the diode passes it =="
# A diode has the same wiring and the same 1-tick update; only its function
# differs from NOT's. The wiring therefore demonstrably can light the lamp.
setblock "0 64 37 morered:bitwise_diode[facing=down,rotation=0]"
ctl wait 14
expect_lamp_at -1 65 36 false
setblock "1 65 38 minecraft:redstone_block"
ctl wait 14
expect_lamp_at -1 65 36 true
expect_cable_power 0 64 36 down 1 30
expect_bitwise_power 0 64 37 1 31

echo "== bitwise plate has no vanilla signal: a lamp on its output face is dark =="
# A second diode at (3,64,37), output north (3,64,36): a vanilla lamp sits on
# the output face instead of a cable. The same input (cable + relay + source)
# is wired south; forcing the lamp to recompute (a neighbour placed and
# removed) must still leave it dark, because `BitwiseLogicPlateBlock` is not a
# redstone signal source. The cable rig above lights on the same plate.
setblock "3 64 38 morered:bundled_network_cable[down=true]"
setblock "4 64 38 morered:bundled_cable_relay_plate[channel=1]"
setblock "4 65 38 minecraft:redstone_block"
setblock "3 64 37 morered:bitwise_diode[facing=down,rotation=0]"
setblock "3 64 36 minecraft:redstone_lamp"
ctl wait 14
setblock "4 64 36 minecraft:stone"
ctl wait 6
setblock "4 64 36 minecraft:air"
ctl wait 6
expect_lamp_at 3 64 36 false
expect_cable_power 3 64 38 down 1 29
expect_bitwise_power 3 64 37 1 31

echo "== bitwise NOT restored: the source lights nothing, the inverted output does =="
setblock "0 64 37 morered:bitwise_not_gate[facing=down,rotation=0]"
ctl wait 14
expect_lamp_at -1 65 36 false
expect_bitwise_power 0 64 37 1 0
setblock "1 65 38 minecraft:air"
ctl wait 14
expect_lamp_at -1 65 36 true
expect_bitwise_power 0 64 37 1 31
setblock "0 64 37 minecraft:stone"
ctl wait 14
expect_lamp_at -1 65 36 false
expect_cable_power 0 64 36 down 1 0

echo "== bitwise AND: per-channel truth table with channel 5 as the control =="
# AND at (0,64,44) facing=down, rotation=0: output north (0,64,43), inputs A
# east (1,64,44) and C west (-1,64,44). Each input cable has a channel-1 relay
# and a channel-5 relay; the output cable (0,64,43)-(0,64,42) has one relay per
# channel, each with a lamp.
setblock "0 64 44 morered:bitwise_and_gate[facing=down,rotation=0]"
setblock "1 64 44 morered:bundled_network_cable[down=true]"
setblock "-1 64 44 morered:bundled_network_cable[down=true]"
setblock "2 64 44 morered:bundled_cable_relay_plate[channel=1]"
setblock "1 64 45 morered:bundled_cable_relay_plate[channel=5]"
setblock "-2 64 44 morered:bundled_cable_relay_plate[channel=1]"
setblock "-1 64 45 morered:bundled_cable_relay_plate[channel=5]"
setblock "0 64 43 morered:bundled_network_cable[down=true]"
setblock "0 64 42 morered:bundled_network_cable[down=true]"
setblock "0 64 41 morered:bundled_cable_relay_plate[channel=1]"
setblock "0 65 41 minecraft:redstone_lamp"
setblock "1 64 42 morered:bundled_cable_relay_plate[channel=5]"
setblock "1 65 42 minecraft:redstone_lamp"
ctl wait 14
expect_outputs false false
# A channel 1 only -> still dark (AND, not OR).
setblock "2 65 44 minecraft:redstone_block"
ctl wait 12
expect_outputs false false
# A and C channel 1 -> channel 1 lit, channel 5 dark.
setblock "-2 65 44 minecraft:redstone_block"
ctl wait 12
expect_outputs true false
expect_cable_power 0 64 43 down 1 30
expect_bitwise_power 0 64 44 1 31
expect_bitwise_power 0 64 44 5 0
# A channel 5 only -> channel 5 still dark: channel 1 cannot leak into 5.
setblock "1 65 45 minecraft:redstone_block"
ctl wait 12
expect_outputs true false
# Both channel 5 inputs -> channel 5 lit, channel 1 still lit.
setblock "-1 65 45 minecraft:redstone_block"
ctl wait 12
expect_outputs true true
# C channel 5 off -> only channel 5 drops.
setblock "-1 65 45 minecraft:air"
ctl wait 12
expect_outputs true false
# C channel 1 off (source removal) -> channel 1 dark.
setblock "-2 65 44 minecraft:air"
ctl wait 12
expect_outputs false false
setblock "2 65 44 minecraft:air"
setblock "1 65 45 minecraft:air"
ctl wait 12
expect_outputs false false

echo "== bitwise OR: same rig and inputs, different function =="
setblock "0 64 44 morered:bitwise_or_gate[facing=down,rotation=0]"
ctl wait 14
expect_outputs false false
setblock "2 65 44 minecraft:redstone_block"
ctl wait 12
expect_outputs true false
setblock "-2 65 44 minecraft:redstone_block"
ctl wait 12
expect_outputs true false
# A channel 5 only, with both channel 1 inputs high: channel 5 stays dark.
setblock "1 65 45 minecraft:redstone_block"
ctl wait 12
expect_outputs true true
setblock "1 65 45 minecraft:air"
ctl wait 12
expect_outputs true false
setblock "-1 65 45 minecraft:redstone_block"
ctl wait 12
expect_outputs true true
setblock "2 65 44 minecraft:air"
setblock "-2 65 44 minecraft:air"
setblock "-1 65 45 minecraft:air"
ctl wait 12
expect_outputs false false

echo "== bitwise XOR: same rig =="
setblock "0 64 44 morered:bitwise_xor_gate[facing=down,rotation=0]"
ctl wait 14
expect_outputs false false
setblock "2 65 44 minecraft:redstone_block"
ctl wait 12
expect_outputs true false
setblock "-2 65 44 minecraft:redstone_block"
ctl wait 12
expect_outputs false false
setblock "2 65 44 minecraft:air"
ctl wait 12
expect_outputs true false
setblock "1 65 45 minecraft:redstone_block"
ctl wait 12
expect_outputs true true
setblock "-2 65 44 minecraft:air"
ctl wait 12
expect_outputs false true
setblock "1 65 45 minecraft:air"
ctl wait 12
expect_outputs false false
setblock "2 65 44 minecraft:redstone_block"
setblock "-2 65 44 minecraft:redstone_block"
ctl wait 12
expect_outputs false false
setblock "2 65 44 minecraft:air"
setblock "-2 65 44 minecraft:air"
ctl wait 12
expect_outputs false false

echo "== bitwise XNOR: same rig, the inversion of XOR =="
setblock "0 64 44 morered:bitwise_xnor_gate[facing=down,rotation=0]"
ctl wait 14
expect_outputs true true
setblock "2 65 44 minecraft:redstone_block"
ctl wait 12
expect_outputs false true
setblock "-2 65 44 minecraft:redstone_block"
ctl wait 12
expect_outputs true true
setblock "1 65 45 minecraft:redstone_block"
ctl wait 12
expect_outputs true false
setblock "-1 65 45 minecraft:redstone_block"
ctl wait 12
expect_outputs true true
setblock "2 65 44 minecraft:air"
setblock "-2 65 44 minecraft:air"
setblock "1 65 45 minecraft:air"
setblock "-1 65 45 minecraft:air"
ctl wait 12
expect_outputs true true

echo "== bitwise counterfactual: stone in place of the plate stays dark =="
setblock "2 65 44 minecraft:redstone_block"
setblock "-2 65 44 minecraft:redstone_block"
setblock "1 65 45 minecraft:redstone_block"
setblock "-1 65 45 minecraft:redstone_block"
setblock "0 64 44 minecraft:stone"
ctl wait 14
expect_outputs false false

echo "== all 24 states of each bitwise plate are accepted (facing x rotation) =="
count=0
for gate in bitwise_diode bitwise_not_gate bitwise_and_gate bitwise_or_gate bitwise_xor_gate bitwise_xnor_gate; do
    for facing in down up north south west east; do
        for rotation in 0 1 2 3; do
            setblock "7 64 3 morered:$gate[facing=$facing,rotation=$rotation]"
            count=$((count + 1))
        done
    done
done
echo "accepted $count bitwise states"
[ "$count" = 144 ] || { echo "FAIL: expected 144 bitwise states, set $count" >&2; exit 1; }
setblock "7 64 3 morered:bitwise_xor_gate[facing=east,rotation=2]"
ctl wait 2
expect_state_has 7 64 3 "facing=east"
expect_state_has 7 64 3 "rotation=2"
# Counterfactual: the bitwise plates store no input booleans, so `input_b` is
# an undeclared property and must be rejected.
bitwise_reject=$(ctl command "execute in minecraft:the_end run setblock 7 64 3 morered:bitwise_and_gate[facing=down,input_b=true,rotation=0]" 2>&1 || true)
case "$bitwise_reject" in
    *"does not have property 'input_b'"* | *"unknown block property"*)
        echo "bitwise AND rejects input_b (undeclared property)" ;;
    *) echo "FAIL: expected input_b to be rejected, got: $bitwise_reject" >&2; exit 1 ;;
esac

echo "== bitwise items resolve (item definition and carried lang) =="
whence=$(ctl give morered:bitwise_and_gate 2 2>&1 || true)
case "$whence" in
    *'"given":2'* | *"Gave 2"* | *"Bitwise AND Gate"*)
        echo "gave morered:bitwise_and_gate 2" ;;
    *) echo "FAIL: give morered:bitwise_and_gate answered: $whence" >&2; exit 1 ;;
esac
# The creative tab lists all six plates (copied out before the scratch home is
# deleted, then checked below).
# The overlay is built in `mod-content/<stamp>/` at this pin (one folder
# per mod set), so the file is found rather than assumed.
CREATIVE=$(find "$SCRATCH/.horizon-cache/mod-content" -name creative-inventory.json 2>/dev/null | head -1)
if [ -n "$CREATIVE" ] && [ -f "$CREATIVE" ]; then
    for item in bitwise_diode bitwise_not_gate bitwise_and_gate bitwise_or_gate bitwise_xor_gate bitwise_xnor_gate \
        redwire_post redwire_post_plate redwire_post_relay_plate redwire_spool \
        bundled_cable_post bundled_cable_spool; do
        grep -q "morered:$item" "$CREATIVE" || {
            echo "FAIL: the creative tab does not list morered:$item" >&2
            exit 1
        }
    done
    echo "creative tab lists the six bitwise plates and the six post/spool items"
else
    echo "FAIL: no creative-inventory.json in the content cache" >&2
    exit 1
fi

echo "== wire posts: two posts 10 apart, a source at the near post's support =="
# A new floor band (z=48..52). Post A stands on a redstone block (its
# attachment side), post B on stone 10 blocks away, and the unlinked post C is
# the control. A plain post emits on the face away from its support, so the
# lamps sit above the posts.
ctl command "execute in minecraft:the_end run fill -2 63 48 34 63 52 minecraft:stone"
ctl command "execute in minecraft:the_end run fill -2 64 48 34 68 52 minecraft:air"
setblock "0 64 50 minecraft:redstone_block"
setblock "10 64 50 minecraft:stone"
setblock "5 64 51 minecraft:stone"
# The lamps first: a vanilla lamp only re-reads on a neighbour update, and a
# post placed after its lamp notifies it (as in the gate rigs).
setblock "0 66 50 minecraft:redstone_lamp"
setblock "10 66 50 minecraft:redstone_lamp"
setblock "5 66 51 minecraft:redstone_lamp"
setblock "0 65 50 morered:redwire_post[facing=down,power=0]"
setblock "10 65 50 morered:redwire_post[facing=down,power=0]"
setblock "5 65 51 morered:redwire_post[facing=down,power=0]"
ctl wait 12
# A source of 15 on the attachment side makes the post 14 (`getNewPower`).
expect_state_has 0 65 50 "power=14"
expect_state_has 10 65 50 "power=0"
expect_state_has 5 65 51 "power=0"
expect_lamp_at 0 66 50 true
expect_lamp_at 10 66 50 false
expect_lamp_at 5 66 51 false

echo "== wire posts: a spool click links the pair; the far post carries 13 =="
ctl tp 0.5 65 51.5
ctl wait 4
ctl command "execute in minecraft:the_end run clear"
ctl give morered:redwire_spool 1 >/dev/null
ctl wait 4
ctl select morered:redwire_spool >/dev/null
ctl interact 0 65 50 south >/dev/null
ctl wait 4
ctl tp 10.5 65 51.5
ctl wait 4
ctl interact 10 65 50 south >/dev/null
ctl wait 12
expect_state_has 0 65 50 "power=14"
expect_state_has 10 65 50 "power=13"
expect_lamp_at 10 66 50 true
expect_lamp_at 5 66 51 false
# The link is stored on both posts (`WirePostBlockEntity.CONNECTIONS`, relative
# offsets; A is 10 west of B).
link_a=$(ctl command "execute in minecraft:the_end run data get block 0 65 50 connections" | jq -r '.chat // [] | join(" ")')
link_b=$(ctl command "execute in minecraft:the_end run data get block 10 65 50 connections" | jq -r '.chat // [] | join(" ")')
case "$link_a" in *"10, 0, 0"*) echo "post A connections: $link_a" ;; *)
    echo "FAIL: post A has no link to B: $link_a" >&2; exit 1 ;; esac
case "$link_b" in *"-10, 0, 0"*) echo "post B connections: $link_b" ;; *)
    echo "FAIL: post B has no link to A: $link_b" >&2; exit 1 ;; esac

echo "== wire posts: unlinked control stays dark while the linked pair is lit =="
expect_lamp_at 5 66 51 false
expect_state_has 5 65 51 "power=0"

echo "== wire posts: spool-clicking the linked pair again cuts it =="
ctl tp 0.5 65 51.5
ctl wait 4
ctl interact 0 65 50 south >/dev/null
ctl wait 4
ctl tp 10.5 65 51.5
ctl wait 4
ctl interact 10 65 50 south >/dev/null
ctl wait 12
expect_state_has 0 65 50 "power=14"
expect_state_has 10 65 50 "power=0"
expect_lamp_at 10 66 50 false
# A second click on the same post clears the selection instead of linking.
ctl tp 0.5 65 51.5
ctl wait 4
ctl interact 0 65 50 south >/dev/null
ctl interact 0 65 50 south >/dev/null
ctl wait 6
expect_state_has 10 65 50 "power=0"

echo "== wire posts: relinked, then the source removed drains both =="
ctl tp 0.5 65 51.5
ctl wait 4
ctl interact 0 65 50 south >/dev/null
ctl wait 4
ctl tp 10.5 65 51.5
ctl wait 4
ctl interact 10 65 50 south >/dev/null
ctl wait 10
expect_state_has 10 65 50 "power=13"
setblock "0 64 50 minecraft:stone"
ctl wait 12
expect_state_has 0 65 50 "power=0"
expect_state_has 10 65 50 "power=0"
expect_lamp_at 0 66 50 false
expect_lamp_at 10 66 50 false
setblock "0 64 50 minecraft:redstone_block"
ctl wait 12
expect_state_has 0 65 50 "power=14"
expect_state_has 10 65 50 "power=13"
expect_lamp_at 10 66 50 true
# One frame of the proven scene: the lamp the assertion just read lit, above
# the far post. Read-open by the agent; never committed.
ctl look-at 10.5 66.5 50.5 >/dev/null
ctl screenshot "$SHOT_DIR/wire-post-lamp.png" >/dev/null 2>&1 || true
echo "  screenshot: wire-post-lamp.png (read-open by the agent, never committed)"

echo "== wire posts: the empty plate carries the link but emits no vanilla signal =="
setblock "2 64 49 minecraft:redstone_block"
setblock "2 66 49 minecraft:redstone_lamp"
setblock "2 65 49 morered:redwire_post_plate[facing=down,power=0]"
ctl wait 10
expect_state_has 2 65 49 "power=0"
expect_lamp_at 2 66 49 false
# Link it to A (already 14): it stores 13 but still emits nowhere.
ctl tp 0.5 65 51.5
ctl wait 4
ctl interact 0 65 50 south >/dev/null
ctl wait 4
ctl tp 2.5 65 50.5
ctl wait 2
ctl interact 2 65 49 south >/dev/null
ctl wait 12
expect_state_has 2 65 49 "power=13"
expect_lamp_at 2 66 49 false

echo "== wire posts: the relay plate reads and emits on its four sides =="
setblock "4 64 47 minecraft:stone"
setblock "3 65 47 minecraft:redstone_block"
setblock "4 65 46 minecraft:redstone_lamp"
setblock "4 66 47 minecraft:redstone_lamp"
setblock "4 65 47 morered:redwire_post_relay_plate[facing=down,power=0]"
ctl wait 12
expect_state_has 4 65 47 "power=14"
expect_lamp_at 4 65 46 true
# The attachment side is excluded from the relay's connections, so the lamp
# above it stays dark even though the post carries 14.
expect_lamp_at 4 66 47 false
setblock "3 65 47 minecraft:stone"
ctl wait 12
expect_state_has 4 65 47 "power=0"
expect_lamp_at 4 65 46 false

echo "== wire posts: the spool wears on a link, refuses through a block, breaks at its limit =="
# `WireSpoolItem.onUseOnPost`: one `hurtAndBreak(1)` per made link, none on a
# cut or on a refused (interrupted) link, and the link is made before the wear
# can break a spool at its last point. Posts at 20 and 30 (10 apart) are the
# pair; the stone at 25 sits on the straight wire between them.
setblock "20 64 50 minecraft:stone"
setblock "30 64 50 minecraft:stone"
setblock "20 65 50 morered:redwire_post[facing=down,power=0]"
setblock "30 65 50 morered:redwire_post[facing=down,power=0]"
ctl wait 8
ctl command "gamemode survival @s" >/dev/null
ctl command "clear @s" >/dev/null
ctl give morered:redwire_spool 1 >/dev/null
ctl wait 2
selected_reply=$(ctl select morered:redwire_spool)
echo "selected: $selected_reply"
tp_to 20.5 65 51.5
ctl wait 4
interact_at 20 65 50 south
ctl wait 4
tp_to 30.5 65 51.5
ctl wait 4
interact_at 30 65 50 south
ctl wait 12
expect_post_links 20 65 50 "10, 0, 0"
expect_post_links 30 65 50 "-10, 0, 0"
expect_selected_damage 1
# Counterfactual: an already linked pair clicked again is a cut, which wears
# nothing.
tp_to 20.5 65 51.5
ctl wait 4
interact_at 20 65 50 south
ctl wait 4
tp_to 30.5 65 51.5
ctl wait 4
interact_at 30 65 50 south
ctl wait 12
expect_post_unlinked 20 65 50 "10, 0, 0"
expect_selected_damage 1
# A block on the sagging wire refuses the link (no connections on either side)
# and leaves the damage alone: upstream clears the stored post and never
# reaches `hurtAndBreak`.
setblock "25 65 50 minecraft:stone"
tp_to 20.5 65 51.5
ctl wait 4
interact_at 20 65 50 south
ctl wait 4
tp_to 30.5 65 51.5
ctl wait 4
interact_at 30 65 50 south
ctl wait 12
expect_post_unlinked 20 65 50 "10, 0, 0"
expect_post_unlinked 30 65 50 "-10, 0, 0"
expect_selected_damage 1
setblock "25 65 50 minecraft:air"
# A spool one point short of its maximum breaks on the next link, and the link
# is still made: upstream connects first, then `hurtAndBreak`.
ctl command "clear @s" >/dev/null
ctl command "give @s morered:redwire_spool[minecraft:damage=63] 1" >/dev/null
ctl wait 2
selected_reply=$(ctl select morered:redwire_spool)
echo "selected: $selected_reply"
tp_to 20.5 65 51.5
ctl wait 4
interact_at 20 65 50 south
ctl wait 4
tp_to 30.5 65 51.5
ctl wait 4
interact_at 30 65 50 south
ctl wait 12
expect_post_links 20 65 50 "10, 0, 0"
expect_post_links 30 65 50 "-10, 0, 0"
expect_no_selected_spool
if [ "$SELFTEST" = 1 ]; then
    echo "(selftest, must fail): the worn-out spool is asserted still held"
    expect_selected_damage 1
fi
ctl command "gamemode creative @s" >/dev/null
ctl command "clear @s" >/dev/null

echo "== wire posts: all 96 states of the plain post are accepted =="
post_count=0
for facing in down up north south west east; do
    for power in $(seq 0 15); do
        setblock "7 65 50 morered:redwire_post[facing=$facing,power=$power]"
        post_count=$((post_count + 1))
    done
done
echo "accepted $post_count post states"
[ "$post_count" = 96 ] || { echo "FAIL: expected 96 post states, set $post_count" >&2; exit 1; }
setblock "7 65 50 morered:redwire_post[facing=east,power=13]"
ctl wait 3
expect_state_has 7 65 50 "facing=east"
# The state was accepted at 13; with no source and no link the first solve
# corrects it to 0 (`getNewPower`), so the read-back is the solved value.
expect_state_has 7 65 50 "power=0"

echo "== wire posts: native placement attaches to the clicked face =="
# Only the north stone is a solid neighbour (the floor under the cell is
# removed), so `place` clicks its south face and the post attaches north.
setblock "8 63 50 minecraft:air"
setblock "8 64 49 minecraft:stone"
ctl tp 8.5 65 51.5
ctl wait 4
# A full hotbar would push the post into the main inventory, where `select`
# does not look (the known placement phase fragility): start empty.
ctl command "clear @s" >/dev/null
ctl give morered:redwire_post 1 >/dev/null
ctl wait 4
ctl select morered:redwire_post >/dev/null || fail "select redwire_post"
place_reply=$(ctl place 8 64 50 --item morered:redwire_post 2>&1) || fail "place: $place_reply"
echo "$place_reply" | jq -c '{ok,block,changed}'
ctl wait 3
expect_state_has 8 64 50 "facing=north"
expect_state_has 8 64 50 "power=0"

echo "== wire posts: items resolve and the creative tab lists them =="
for item in redwire_post redwire_post_plate redwire_post_relay_plate; do
    whence=$(ctl give "morered:$item" 2 2>&1 || true)
    case "$whence" in
        *'"given":2'* | *"Gave 2"*) echo "gave morered:$item 2" ;;
        *) echo "FAIL: give morered:$item answered: $whence" >&2; exit 1 ;;
    esac
done
whence=$(ctl give morered:redwire_spool 1 2>&1 || true)
case "$whence" in
    *'"given":1'* | *"Gave 1"* | *"Redwire Spool"*)
        echo "gave morered:redwire_spool 1" ;;
    *) echo "FAIL: give morered:redwire_spool answered: $whence" >&2; exit 1 ;;
esac
for item in bundled_cable_post bundled_cable_spool; do
    whence=$(ctl give "morered:$item" 1 2>&1 || true)
    case "$whence" in
        *'"given":1'* | *"Gave 1"*) echo "gave morered:$item 1" ;;
        *) echo "FAIL: give morered:$item answered: $whence" >&2; exit 1 ;;
    esac
done

echo "== bundled cable post: a cable channel steps down into the post and along a link =="
# The channel-carrying post family: `BundledCablePostBlockEntity` stores a
# `byte[16] power`, reads a neighbouring bundled cable (one step down, the
# relay plate's upstream neighbour rule) and every linked post (one more
# step), and emits no vanilla signal. Its spool is the same item class over
# `#morered:bundled_cable_posts`. New band z=89..96.
ctl command "execute in minecraft:the_end run fill -2 63 89 9 63 96 minecraft:stone"
ctl command "execute in minecraft:the_end run fill -2 64 89 9 68 96 minecraft:air"
ctl command "execute in minecraft:the_end run fill 1 64 90 3 64 90 minecraft:stone"
setblock "1 64 91 minecraft:stone"
setblock "1 64 93 minecraft:stone"
# The lamps first: a vanilla lamp re-reads on a neighbour update.
setblock "2 66 93 minecraft:redstone_lamp"
setblock "0 66 93 minecraft:redstone_lamp"
# The source: a channel-3 relay under a redstone block seeds the cable line.
setblock "0 65 90 morered:bundled_cable_relay_plate[channel=3]"
setblock "0 66 90 minecraft:redstone_block"
setblock "1 65 90 morered:bundled_network_cable[down=true]"
setblock "2 65 90 morered:bundled_network_cable[down=true]"
setblock "3 65 90 morered:bundled_network_cable[down=true]"
# Post A reads cable 1 on its north face; post B is its link target and drives
# the channel-3 probe relay, with a channel-5 relay as the isolation control.
setblock "1 65 91 morered:bundled_cable_post[facing=down]"
setblock "1 65 93 morered:bundled_cable_post[facing=down]"
setblock "2 65 93 morered:bundled_cable_relay_plate[channel=3]"
setblock "0 65 93 morered:bundled_cable_relay_plate[channel=5]"
ctl wait 14
expect_cable_power 1 65 90 down 3 29
expect_cable_power 2 65 90 down 3 28
expect_bundled_post_power 1 65 91 3 28
expect_bundled_post_power 1 65 93 3 0
expect_lamp_at 2 66 93 false
expect_lamp_at 0 66 93 false

echo "== bundled cable post: the bundled spool links the two posts (one more step) =="
# Survival: a creative player's spool takes no wear (upstream's `hurtAndBreak`).
ctl command "gamemode survival @s" >/dev/null
ctl command "clear @s" >/dev/null
ctl give morered:bundled_cable_spool 1 >/dev/null
ctl wait 4
selected_reply=$(ctl select morered:bundled_cable_spool)
echo "selected: $selected_reply"
tp_to 1.5 65 92.5
ctl wait 4
interact_at 1 65 91 south
ctl wait 4
tp_to 1.5 65 94.5
ctl wait 4
interact_at 1 65 93 south
ctl wait 14
expect_post_links 1 65 91 "0, 0, 2"
expect_post_links 1 65 93 "0, 0, -2"
expect_bundled_post_power 1 65 93 3 27
expect_lamp_at 2 66 93 true
expect_bundled_post_power 1 65 93 5 0
expect_lamp_at 0 66 93 false
expect_selected_damage 1
ctl command "gamemode creative @s" >/dev/null
# One frame of the proven scene: the channel-3 relay lamp the assertion read lit,
# seen from the side (the relay under it is a full cube and hides it from below).
tp_to 3.5 64 93.5
ctl wait 2
ctl look-at 2.5 66.5 93.5 >/dev/null
ctl screenshot "$SHOT_DIR/bundled-post-lamp.png" >/dev/null 2>&1 || true
echo "  screenshot: bundled-post-lamp.png (read-open by the agent, never committed)"

echo "== bundled cable post: removing the source drains the post chain =="
setblock "0 66 90 minecraft:stone"
ctl wait 14
expect_bundled_post_power 1 65 91 3 0
expect_bundled_post_power 1 65 93 3 0
expect_lamp_at 2 66 93 false
setblock "0 66 90 minecraft:redstone_block"
ctl wait 14
expect_bundled_post_power 1 65 91 3 28
expect_bundled_post_power 1 65 93 3 27
expect_lamp_at 2 66 93 true

echo "== bundled cable post: cutting the link darkens the far post =="
tp_to 1.5 65 92.5
ctl wait 4
interact_at 1 65 91 south
ctl wait 4
tp_to 1.5 65 94.5
ctl wait 4
interact_at 1 65 93 south
ctl wait 14
expect_post_unlinked 1 65 91 "0, 0, 2"
expect_bundled_post_power 1 65 93 3 0
expect_lamp_at 2 66 93 false

echo "== bundled cable post: all six attachment states are accepted =="
count=0
for facing in down up north south west east; do
    setblock "7 65 90 morered:bundled_cable_post[facing=$facing]"
    count=$((count + 1))
done
echo "accepted $count bundled post states"
[ "$count" = 6 ] || { echo "FAIL: expected 6 bundled post states, set $count" >&2; exit 1; }
setblock "7 65 90 morered:bundled_cable_post[facing=east]"
ctl wait 3
expect_state_has 7 65 90 "facing=east"

echo "== coloured cable: a red line lights its lamp =="
# 16 dyed cables are 16 blocks (the dye is the block id, not a state); a red
# cable is the plain wire's shape and propagation at a different dye. Same
# decay: raw 29, 28, 27 along the line. Every lamp sits north/south of its own
# colour only, so the cross-colour probes below are about the cables.
setblock "2 64 53 minecraft:air"
setblock "2 64 53 minecraft:redstone_lamp"
setblock "1 64 54 morered:red_network_cable[down=true]"
setblock "2 64 54 morered:red_network_cable[down=true]"
setblock "3 64 54 morered:red_network_cable[down=true]"
setblock "0 64 54 minecraft:redstone_block"
ctl wait 10
expect_lamp_at 2 64 53 true
expect_wire_power 1 64 54 29
expect_wire_power 2 64 54 28
expect_wire_power 3 64 54 27

echo "== coloured cable: a blue line beside the powered red line stays dark =="
# The blue line runs beside the lit red line (z=54) with a lamp but no source.
# Different dyes never share a subwire, so blue must stay at raw 0 and the red
# line must keep its own power. The lamp goes in after the cables settle: this
# engine computes a lamp's `lit` on neighbour changes, and placing it late
# avoids latching the placement-time read.
setblock "1 64 55 morered:blue_network_cable[down=true]"
setblock "2 64 55 morered:blue_network_cable[down=true]"
setblock "3 64 55 morered:blue_network_cable[down=true]"
setblock "4 64 55 morered:blue_network_cable[down=true]"
ctl wait 10
setblock "2 64 56 minecraft:air"
setblock "2 64 56 minecraft:redstone_lamp"
ctl wait 6
expect_lamp_at 2 64 56 false
expect_wire_power 1 64 55 0
expect_wire_power 1 64 54 29
expect_lamp_at 2 64 53 true

echo "== coloured cable: the blue line with its own source lights its lamp =="
setblock "0 64 55 minecraft:redstone_block"
ctl wait 10
expect_lamp_at 2 64 56 true
expect_wire_power 1 64 55 29
expect_wire_power 4 64 55 26
# The red line is unchanged by the blue line next to it.
expect_wire_power 1 64 54 29

echo "== coloured cable: the powered blue line does not feed an adjacent red line =="
# The differential: a red line continues the same row (x=5..7) with no source,
# directly beside the powered blue line. If colours were ignored, red would
# pick up raw 26 through the shared down subwire and its lamp would light.
setblock "5 64 55 morered:red_network_cable[down=true]"
setblock "6 64 55 morered:red_network_cable[down=true]"
setblock "7 64 55 morered:red_network_cable[down=true]"
ctl wait 10
setblock "6 64 56 minecraft:air"
setblock "6 64 56 minecraft:redstone_lamp"
ctl wait 6
expect_lamp_at 6 64 56 false
expect_wire_power 5 64 55 0

echo "== coloured cable: the red line with its own source lights its lamp =="
setblock "8 64 55 minecraft:redstone_block"
ctl wait 10
expect_lamp_at 6 64 56 true
expect_wire_power 7 64 55 29
expect_wire_power 5 64 55 27

echo "== coloured cable: cutting the blue line darkens its lamp =="
setblock "2 64 55 minecraft:air"
ctl wait 40
expect_lamp_at 2 64 56 false
expect_wire_power 1 64 55 29
expect_wire_power 4 64 55 0
setblock "2 64 55 morered:blue_network_cable[down=true]"
ctl wait 20
expect_lamp_at 2 64 56 true
expect_wire_power 4 64 55 26
# Removing the red source drains the red line, not the blue one.
setblock "8 64 55 minecraft:air"
ctl wait 40
expect_lamp_at 6 64 56 false
expect_wire_power 5 64 55 0
expect_wire_power 1 64 55 29

echo "== plate placement: the click face sets facing, the click quadrant sets rotation =="
# `PlateBlockStateProperties.getStateForPlacedGatePlate` (tag v1.21.1-6.0.0.3,
# commit 3bf5a8d): `facing` is the clicked face's opposite (toward the support)
# and `rotation` is the index of the clicked quadrant's face in that
# attachment's `BlockStateUtil.OUTPUT_TABLE` row
# (`getOutputDirectionFromRelativeHitVec` + `getRotationIndexForDirection`).
# The click *point*, not the player's yaw, is the driver: the same quadrant
# clicked from the opposite side of the cell (yaw differs by ~180 degrees) must
# give the same rotation. `look-at` + `mouse right click` aims the real
# crosshair at a known point of the support's face, so the engine hands the
# placement hook that point. Before this slice the plates took the `end_rod`
# template's placement (`facing` = the clicked face, `rotation=0`).
ctl give morered:and_gate 16 >/dev/null
ctl give morered:bitwise_and_gate 1 >/dev/null
ctl give morered:not_gate 1 >/dev/null
ctl wait 4
# Floor, east quadrant: facing=down (support below), rotation=1 (output east).
tp_to 0.5 64 62.5
ctl wait 4
ctl select morered:and_gate >/dev/null
yaw_south=$(ctl look-at 0.85 64.0 60.5 | jq -r '.yaw')
right_click_block 0 63 60 0.85 64.0 60.5
expect_state_has 0 64 60 "facing=down"
expect_state_has 0 64 60 "rotation=1"
# The same floor, the west quadrant: rotation=3 (same yaw, other quadrant).
tp_to 1.5 64 62.5
ctl wait 4
ctl select morered:and_gate >/dev/null
right_click_block 1 63 60 1.15 64.0 60.5
expect_state_has 1 64 60 "facing=down"
expect_state_has 1 64 60 "rotation=3"
# Yaw control: the same west quadrant clicked from the other side of the cell.
tp_to 2.5 64 58.0
ctl wait 4
ctl select morered:and_gate >/dev/null
yaw_north=$(ctl look-at 2.15 64.0 60.5 | jq -r '.yaw')
right_click_block 2 63 60 2.15 64.0 60.5
expect_state_has 2 64 60 "facing=down"
expect_state_has 2 64 60 "rotation=3"
yaw_turn=$(awk -v a="$yaw_south" -v b="$yaw_north" 'BEGIN { d = a - b; if (d < 0) d = -d; d = d % 360; if (d > 180) d = 360 - d; printf "%.1f", d }')
if ! awk -v d="$yaw_turn" 'BEGIN { exit !(d > 90) }'; then
    echo "FAIL: the yaw control did not turn (south $yaw_south, north $yaw_north)" >&2
    exit 1
fi
echo "yaw control: the same quadrant at yaw $yaw_south and yaw $yaw_north ($yaw_turn deg apart) gives rotation=3"
# Wall, upper quadrant of the support's north face: facing=south, rotation=0
# (output up); lower quadrant: facing=north, rotation=2 (output down).
setblock "4 64 60 minecraft:stone"
setblock "5 64 60 minecraft:stone"
setblock "8 68 60 minecraft:stone"
setblock "10 64 60 minecraft:stone"
ctl wait 2
tp_to 4.5 64 58.0
ctl wait 4
ctl select morered:and_gate >/dev/null
right_click_block 4 64 60 4.5 64.9 60.0
expect_state_has 4 64 59 "facing=south"
expect_state_has 4 64 59 "rotation=0"
tp_to 5.5 64 62.5
ctl wait 4
ctl select morered:and_gate >/dev/null
right_click_block 5 64 60 5.5 64.1 61.0
expect_state_has 5 64 61 "facing=north"
expect_state_has 5 64 61 "rotation=2"
# Ceiling: the support's bottom face, west quadrant -> facing=up, rotation=1.
tp_to 8.5 64 62.5
ctl wait 4
ctl select morered:and_gate >/dev/null
right_click_block 8 68 60 8.15 68.0 60.5
expect_state_has 8 67 60 "facing=up"
expect_state_has 8 67 60 "rotation=1"
# A bitwise plate inherits `PlateBlock.getStateForPlacement` too.
tp_to 10.5 64 62.5
ctl wait 4
ctl select morered:bitwise_and_gate >/dev/null
right_click_block 10 64 60 10.5 64.1 61.0
expect_state_has 10 64 61 "facing=north"
expect_state_has 10 64 61 "rotation=2"

echo "== plate rod rotation: a wooden rod turns the plate a quarter turn =="
# `RedstonePlateBlock.useItemOn`: any `#c:rods/wooden` item advances
# `rotation` by one and re-reads the inputs; a non-rod click does nothing. The
# NOT plate attaches to the wall south of it, rotation 0 -> output up, so the
# west lamp starts dark. The lamp is placed before the plate (a lamp reads
# `lit` on neighbour changes, not placement), and the rod write notifies it.
setblock "7 64 60 minecraft:stone"
setblock "6 64 59 minecraft:redstone_lamp"
ctl wait 2
tp_to 7.5 64 58.0
ctl wait 4
ctl select morered:not_gate >/dev/null
right_click_block 7 64 60 7.5 64.9 60.0
ctl wait 2
expect_state_has 7 64 59 "facing=south"
expect_state_has 7 64 59 "rotation=0"
ctl wait 2
expect_lamp_at 6 64 59 false
# Control: coal is not a wooden rod, so the click changes nothing. The item
# goes into hotbar slot 1 (`give` lands in the main inventory once the hotbar
# is full, and `select` would then fail silently behind `>/dev/null`).
ctl command "item replace entity @s hotbar.0 with minecraft:coal 1" >/dev/null
ctl wait 2
ctl select 1
ctl look-at 7.5 64.5 59.875
ctl wait 2
ctl mouse right click
ctl wait 4
expect_state_has 7 64 59 "rotation=0"
ctl wait 2
expect_lamp_at 6 64 59 false
# A wooden rod: rotation 1, output west, so the west lamp lights.
ctl command "item replace entity @s hotbar.0 with minecraft:stick 1" >/dev/null
ctl wait 2
ctl select 1
ctl look-at 7.5 64.5 59.875
ctl wait 2
ctl mouse right click
ctl wait 4
expect_state_has 7 64 59 "rotation=1"
ctl wait 2
expect_lamp_at 6 64 59 true
# Rotation 2 points down into the floor: the lamp goes dark.
ctl look-at 7.5 64.5 59.875
ctl wait 2
ctl mouse right click >/dev/null
ctl wait 4
expect_state_has 7 64 59 "rotation=2"
ctl wait 2
expect_lamp_at 6 64 59 false
# Rotation 3 points east (no lamp there), then 0 wraps back to up.
ctl look-at 7.5 64.5 59.875
ctl wait 2
ctl mouse right click >/dev/null
ctl wait 4
expect_state_has 7 64 59 "rotation=3"
ctl look-at 7.5 64.5 59.875
ctl wait 2
ctl mouse right click >/dev/null
ctl wait 4
expect_state_has 7 64 59 "rotation=0"
ctl wait 2
expect_lamp_at 6 64 59 false

echo "== left click: a non-wire block still mines, a wire is dismantled =="
ctl command "gamemode survival @s" >/dev/null
ctl command "clear @s" >/dev/null
ctl command "execute in minecraft:the_end run fill 28 63 28 34 63 32 minecraft:stone" >/dev/null
ctl command "execute in minecraft:the_end run fill 28 64 28 34 67 32 minecraft:air" >/dev/null
# Teleport after the floor exists: a player put at y=64 before the fill falls
# through the missing floor and ends up below it (measured: y=62).
ctl command "execute in minecraft:the_end run tp @s 30.5 64 31.5" >/dev/null
ctl wait 10
echo "  drops rig player at $(ctl state | jq -c '{dimension,position:.player.position}')"
ctl wait 6
# 26.3 has no `Item.count` in entity NBT (the count is a component), so a
# `nbt={Item:{id:…,count:N}}` probe never matches. Count the dropped item
# entities instead, as the other ports' item scenarios do.
drops_of() { # drops_of ITEM: picked up plus still on the ground
    local held ground
    held=$(ctl inventory | jq -r --arg i "$1" '.counts[$i] // 0')
    ground=$(ctl entities 48 item \
        | jq --arg item "$1" '[.entities[] | select(.kind == "item" and .item.item == $item) | .item.count] | add // 0')
    echo $((held + ground))
}
# A left click on a block that is not a wire is left to the game: the dirt is
# mined and drops. A wire's click is cancelled and clears one subwire instead
# (the next phase); the whole-block wire loot path this phase used to prove is
# no longer reachable from a player click, which notes.md records.
ctl command "execute in minecraft:the_end run setblock 30 64 30 minecraft:dirt" >/dev/null
ctl wait 2
break_wire 30 64 30
ctl wait 3
n=$(drops_of minecraft:dirt)
[ "$n" -eq 1 ] || fail "the dirt control dropped $n, expected one"
echo "the dirt control still dropped one item"
ctl command "gamemode creative @s" >/dev/null
ctl wait 2

echo "== segment destroy: a left click clears the clicked subwire and drops one item =="
# Upstream cancels every left click on a wire and destroys one subwire instead,
# so the click is the only way to remove one. The packet carries the face the
# crosshair hit; the port clears the named face (More Red's own client would
# send the opposite of the interior face, but a Horizon client sends what it
# aimed at; recorded in notes.md).
ctl command "gamemode survival @s" >/dev/null
ctl command "clear @s" >/dev/null
ctl command "kill @e[type=minecraft:item]" >/dev/null
# axis=y is the bottom 2-px slab: aim low on the east face so the ray enters
# it. No support is placed east: a `/setblock` subwire stays until a neighbour
# change prunes it, and a stone there would block the aim ray.
ctl command "execute in minecraft:the_end run setblock 30 64 29 minecraft:stone" >/dev/null
ctl command "execute in minecraft:the_end run setblock 30 64 30 morered:red_alloy_wire[axis=y,down=true,up=false,north=true,south=false,west=false,east=true]" >/dev/null
tp_to 32.5 64 30.5
ctl wait 6
echo "  crosshair: $(ctl looking-at | jq -c . 2>/dev/null)"
click_on_block 30 64 30 30.99 64.06 30.5
ctl wait 4
expect_state_has 30 64 30 "east=false"
expect_state_has 30 64 30 "down=true"
expect_state_has 30 64 30 "north=true"
n=$(drops_of morered:red_alloy_wire)
[ "$n" -eq 1 ] || fail "a left click on one subwire dropped $n wire items, expected one"
echo "a left click on the east face cleared east, kept down and north, and dropped one wire"
# Counterfactual: the same click with east already gone changes nothing. The
# drop is cleared first so the item entity cannot sit in the aim ray.
ctl command "kill @e[type=minecraft:item]" >/dev/null
ctl command "clear @s" >/dev/null
click_on_block 30 64 30 30.99 64.06 30.5
ctl wait 4
expect_state_has 30 64 30 "east=false"
expect_state_has 30 64 30 "north=true"
n=$(drops_of morered:red_alloy_wire)
[ "$n" -eq 0 ] || fail "a click with no subwire on that face dropped $n items"
echo "a click on a face with no subwire left the wire and dropped nothing"
# Creative passes dropItems=false upstream: the state clears, nothing drops.
ctl command "kill @e[type=minecraft:item]" >/dev/null
ctl command "clear @s" >/dev/null
ctl command "gamemode creative @s" >/dev/null
ctl command "execute in minecraft:the_end run setblock 30 64 30 morered:red_alloy_wire[axis=y,down=true,up=false,north=true,south=false,west=false,east=true]" >/dev/null
ctl wait 4
click_on_block 30 64 30 30.99 64.06 30.5
ctl wait 4
expect_state_has 30 64 30 "east=false"
n=$(drops_of morered:red_alloy_wire)
[ "$n" -eq 0 ] || fail "a creative click dropped $n items"
echo "a creative click cleared the subwire and dropped nothing"
# The coloured cables are the same AbstractWireBlock family.
ctl command "gamemode survival @s" >/dev/null
ctl command "clear @s" >/dev/null
ctl command "kill @e[type=minecraft:item]" >/dev/null
ctl command "execute in minecraft:the_end run setblock 30 64 30 morered:red_network_cable[axis=y,down=true,up=false,north=true,south=false,west=false,east=true]" >/dev/null
ctl wait 4
click_on_block 30 64 30 30.99 64.06 30.5
ctl wait 4
expect_state_has 30 64 30 "east=false"
n=$(drops_of morered:red_network_cable)
[ "$n" -eq 1 ] || fail "a left click on a coloured cable dropped $n, expected one"
echo "a coloured cable follows the same per-segment rule"
ctl command "gamemode creative @s" >/dev/null
ctl wait 2

echo "== soldering table: the recipe list selects every carried recipe, assembles and consumes =="
# The table at (44,64,70) with its own menu: one result slot backed by the block
# entity's container, then the player's 36. The soldering recipes come from the
# package's data (morered:soldering, read by the port itself); the screen lists
# them as buttons (sorted by result id) and a button press selects one.
ctl command "execute in minecraft:the_end run fill 40 63 66 48 63 74 minecraft:stone" >/dev/null
ctl command "execute in minecraft:the_end run fill 40 64 66 48 67 74 minecraft:air" >/dev/null
ctl command "execute in minecraft:the_end run setblock 44 64 70 morered:soldering_table" >/dev/null
tp_to 44.5 64 71.5
ctl wait 8
ctl command "gamemode creative @s" >/dev/null
ctl command "clear @s" >/dev/null
ctl wait 2
# The screen's list order is the port's selection order: result item id,
# byte-sorted (upstream sorts by the result's description id; the ids carry the
# same order and both sides compute them).
SOLDERING_IDS=$(for f in "$PORT"/data/morered/recipe/*_from_soldering.json; do
    python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["result"]["id"])' "$f"
done | LC_ALL=C sort)
SOLDERING_COUNT=$(printf '%s\n' "$SOLDERING_IDS" | wc -l)
soldering_button() { # id -> zero-based button index
    local line
    line=$(printf '%s\n' "$SOLDERING_IDS" | grep -n -x -F "$1" | cut -d: -f1) \
        || fail "no soldering recipe makes $1"
    echo $(( line - 1 ))
}
[ "$SOLDERING_COUNT" -eq 25 ] || fail "expected 25 carried soldering recipes, found $SOLDERING_COUNT"
# An inventory that pays for every recipe: the sweep below proves each button.
ctl command "give @s morered:stone_plate 8" >/dev/null
ctl command "give @s minecraft:redstone 64" >/dev/null
ctl command "give @s minecraft:quartz 8" >/dev/null
ctl command "give @s morered:bundled_network_cable 8" >/dev/null
ctl command "give @s minecraft:iron_ingot 8" >/dev/null
ctl command "give @s morered:red_alloy_ingot 8" >/dev/null
ctl wait 4
# An empty hand opens the table; a held item would try to place on it.
ctl select 9 >/dev/null
ctl wait 2
ctl look-at-block 44 64 70 >/dev/null
ctl interact 44 64 70 >/dev/null
ctl wait 6
ctl screen | jq -e '.slots' >/dev/null || fail "the soldering table did not open a menu"
result_item=$(ctl screen | jq -r '[.slots[] | select(.slot == 300)][0].item // empty')
[ -z "$result_item" ] || fail "the soldering result slot showed '$result_item' before a recipe was chosen"
echo "  opened with no recipe chosen: the result slot is empty"
# The screen origin: the result slot's widget sits at the port's (220,38).
ui=$(ctl ui)
rect=$(jq -c '[.widgets[] | select(.id == "slot-300") | .bounds][0]' <<<"$ui")
[ "$rect" != null ] || fail "the soldering screen has no slot-300 widget"
ox=$(jq -r '.[0] - 220' <<<"$rect")
oy=$(jq -r '.[1] - 38' <<<"$rect")
soldering_click() { # button index: the port's 4-column grid, 22x16 at 4,17 step 24,18
    local col row
    col=$(( $1 % 4 ))
    row=$(( $1 / 4 ))
    ctl click-at "$(python3 -c "print(int($ox + 4 + 24*$col + 11))")" \
        "$(python3 -c "print(int($oy + 17 + 18*$row + 8))")" >/dev/null
    ctl wait 6
}
soldering_result() { ctl screen | jq -r '[.slots[] | select(.slot == 300)][0].item // empty'; }
# Every carried recipe is selected by its own button: this inventory pays for
# all of them, so each button must show its own result, in the list order.
index=0
while IFS= read -r id; do
    soldering_click "$index"
    shown=$(soldering_result)
    [ "$shown" = "$id" ] || fail "button $index showed '$shown', expected $id"
    index=$(( index + 1 ))
done <<< "$SOLDERING_IDS"
echo "  all $SOLDERING_COUNT buttons select their own recipe"
# One recipe taken: the table consumes the selected recipe's ingredients.
ctl command "clear @s" >/dev/null
ctl command "give @s morered:stone_plate 1" >/dev/null
ctl command "give @s minecraft:redstone 3" >/dev/null
ctl wait 4
soldering_click "$(soldering_button morered:latch)"
shown=$(soldering_result)
[ "$shown" = "morered:latch" ] || fail "the latch button showed '$shown'"
# A different button shows a different recipe (not the auto-selected first one).
soldering_click "$(soldering_button morered:diode)"
shown=$(soldering_result)
[ "$shown" = "morered:diode" ] || fail "the diode button showed '$shown'"
# A recipe this inventory cannot pay for leaves no result.
soldering_click "$(soldering_button morered:and_gate)"
shown=$(soldering_result)
[ -z "$shown" ] || fail "an unpayable recipe showed '$shown'"
# Back to the latch: take it and assert both ingredients were consumed.
soldering_click "$(soldering_button morered:latch)"
echo "  container slots: $(ctl screen | jq -c '[.slots[] | select(.slot >= 300)]')"
ctl screenshot "$SHOT_DIR/soldering-result.png" >/dev/null 2>&1 || true
echo "  screenshot: soldering-result.png (read-open by the agent, never committed)"
ctl click-slot 300 shift >/dev/null
ctl wait 6
latch=$(ctl inventory | jq -r '.counts["morered:latch"] // 0')
slab=$(ctl inventory | jq -r '.counts["morered:stone_plate"] // 0')
red=$(ctl inventory | jq -r '.counts["minecraft:redstone"] // 0')
[ "$latch" -eq 1 ] || fail "the soldered latch reached the inventory as $latch, expected 1"
[ "$slab" -eq 0 ] || fail "the quarter slab was not consumed ($slab left)"
[ "$red" -eq 0 ] || fail "the three redstone were not consumed ($red left)"
echo "  took 1 morered:latch: the quarter slab and three redstone are consumed"
# The bundled cable post recipe still assembles from its own ingredients.
ctl command "give @s morered:bundled_network_cable 1" >/dev/null
ctl command "give @s minecraft:iron_ingot 1" >/dev/null
ctl wait 4
soldering_click "$(soldering_button morered:bundled_cable_post)"
shown=$(soldering_result)
[ "$shown" = "morered:bundled_cable_post" ] || fail "the bundled cable post button showed '$shown'"
ctl click-slot 300 shift >/dev/null
ctl wait 6
post=$(ctl inventory | jq -r '.counts["morered:bundled_cable_post"] // 0')
cable=$(ctl inventory | jq -r '.counts["morered:bundled_network_cable"] // 0')
iron=$(ctl inventory | jq -r '.counts["minecraft:iron_ingot"] // 0')
[ "$post" -eq 1 ] || fail "the soldered post reached the inventory as $post, expected 1"
[ "$cable" -eq 0 ] || fail "the bundled cable was not consumed ($cable left)"
[ "$iron" -eq 0 ] || fail "the iron ingot was not consumed ($iron left)"
echo "  took 1 morered:bundled_cable_post: both ingredients are consumed"
# The hexidecrubrometer recipe also assembles from its own ingredients
# (`hexidecrubrometer_from_soldering`: 8 quarter slabs, 9 redstone, 4 quartz).
ctl command "give @s morered:stone_plate 8" >/dev/null
ctl command "give @s minecraft:redstone 9" >/dev/null
ctl command "give @s minecraft:quartz 4" >/dev/null
ctl wait 4
soldering_click "$(soldering_button morered:hexidecrubrometer)"
shown=$(soldering_result)
[ "$shown" = "morered:hexidecrubrometer" ] || fail "the hexidecrubrometer button showed '$shown'"
ctl click-slot 300 shift >/dev/null
ctl wait 6
hex=$(ctl inventory | jq -r '.counts["morered:hexidecrubrometer"] // 0')
slab=$(ctl inventory | jq -r '.counts["morered:stone_plate"] // 0')
red=$(ctl inventory | jq -r '.counts["minecraft:redstone"] // 0')
quartz=$(ctl inventory | jq -r '.counts["minecraft:quartz"] // 0')
[ "$hex" -eq 1 ] || fail "the soldered hexidecrubrometer reached the inventory as $hex, expected 1"
[ "$slab" -eq 0 ] || fail "the eight quarter slabs were not consumed ($slab left)"
[ "$red" -eq 0 ] || fail "the nine redstone were not consumed ($red left)"
[ "$quartz" -eq 0 ] || fail "the four quartz were not consumed ($quartz left)"
echo "  took 1 morered:hexidecrubrometer: eight quarter slabs, nine redstone and four quartz are consumed"
# Counterfactual: a dirt inventory shows no result, and the click makes nothing.
# (The taken latch stays in the inventory: the assertion is that no second one appears.)
ctl close >/dev/null
ctl wait 2
ctl command "give @s minecraft:dirt 1" >/dev/null
ctl wait 4
ctl select 9 >/dev/null
ctl wait 2
ctl interact 44 64 70 >/dev/null
ctl wait 6
soldering_click "$(soldering_button morered:latch)"
result_item=$(soldering_result)
[ -z "$result_item" ] || fail "the dirt inventory yielded '$result_item'"
ctl click-slot 300 shift >/dev/null 2>&1 || true
ctl wait 4
latch=$(ctl inventory | jq -r '.counts["morered:latch"] // 0')
[ "$latch" -eq 1 ] || fail "the dirt click produced a second latch ($latch total)"
echo "  dirt inventory: no result, and the result click made nothing"
ctl close >/dev/null 2>&1 || true
ctl wait 2

echo "== carried crafting recipes: the post/spool, coloured-cable, bundled-cable, relay, gate-plate and stone-plate recipes craft in a real crafting table, and the stonecutting recipes cut at a real stonecutter =="
python3 "$PORT/tools/craft_phase.py" --sock "$SOCK" --ctl "$CTL" --port "$PORT" \
    --table 48 64 62 --stonecutter 50 64 60 --shot-dir "$SHOT_DIR"
ctl command "gamemode creative @s" >/dev/null
ctl wait 2

echo "== hexidecrubrometer: the reading side's signal is displayed as a hex digit =="
# `HexidecrubrometerBlock` (tag v1.21.1-6.0.0.3, commit 3bf5a8d): a floor display
# reads DOWN, a ceiling display UP and a wall display from behind (the opposite of
# `facing`); on place and on every neighbour change it writes the strongest of the
# neighbour's `getSignal`, its analog output and a redstone wire's own POWER into
# the 0..15 `power` property.
ctl command "gamemode creative @s" >/dev/null
ctl command "clear @s" >/dev/null
ctl command "execute in minecraft:the_end run fill 56 63 76 70 63 96 minecraft:stone" >/dev/null
ctl command "execute in minecraft:the_end run fill 56 64 76 70 68 96 minecraft:air" >/dev/null
ctl wait 4
# A wall display facing north reads its south side.
setblock "60 64 80 morered:hexidecrubrometer[face=wall,facing=north,power=7]"
ctl wait 3
# No input yet: the first evaluation corrects the forced 7 to 0.
expect_state_has 60 64 80 "power=0"
setblock "60 64 81 minecraft:redstone_block"
ctl wait 3
expect_state_has 60 64 80 "power=15"
setblock "60 64 81 minecraft:air"
ctl wait 3
expect_state_has 60 64 80 "power=0"
# An eleven-wire line from a redstone block: the wire beside the display carries 5.
for z in $(seq 81 91); do setblock "60 64 $z minecraft:redstone_wire"; done
ctl wait 4
# Differential: the same line without its source leaves the display at 0.
expect_state_has 60 64 80 "power=0"
setblock "60 64 92 minecraft:redstone_block"
ctl wait 4
expect_state_has 60 64 80 "power=5"
# The frame: the lit display with its wire input, read-open by the agent.
ctl tp 60.5 64 77.5
ctl wait 3
ctl look-at 60.5 64.5 80.5 >/dev/null
ctl wait 2
ctl screenshot "$SHOT_DIR/hexidecrubrometer.png" >/dev/null 2>&1 || true
echo "  screenshot: hexidecrubrometer.png (read-open by the agent, never committed)"
setblock "60 64 92 minecraft:air"
ctl wait 4
expect_state_has 60 64 80 "power=0"
# The floor display reads down and the ceiling display up.
setblock "64 64 80 morered:hexidecrubrometer[face=floor,facing=north,power=0]"
setblock "64 63 80 minecraft:redstone_block"
ctl wait 3
expect_state_has 64 64 80 "face=floor"
expect_state_has 64 64 80 "power=15"
setblock "64 64 80 morered:hexidecrubrometer[face=ceiling,facing=north,power=0]"
setblock "64 63 80 minecraft:air"
setblock "64 65 80 minecraft:redstone_block"
ctl wait 3
expect_state_has 64 64 80 "face=ceiling"
expect_state_has 64 64 80 "power=15"
setblock "64 65 80 minecraft:air"
ctl wait 3
expect_state_has 64 64 80 "power=0"
# Real placement: the display faces the player and attaches by the look.
setblock "68 64 80 minecraft:stone"
ctl tp 68.5 64 78.0
ctl wait 4
ctl give morered:hexidecrubrometer 4 >/dev/null
ctl wait 4
ctl select morered:hexidecrubrometer >/dev/null
ctl look-at 68.5 64.9 80.0 >/dev/null
ctl mouse right click >/dev/null
ctl wait 4
expect_state_has 68 64 79 "face=wall"
expect_state_has 68 64 79 "facing=north"
# All 192 states (3 faces x 4 facings x 16 powers) are accepted.
hex_count=0
for face in floor wall ceiling; do
    for facing in north south west east; do
        for power in $(seq 0 15); do
            setblock "60 64 84 morered:hexidecrubrometer[face=$face,facing=$facing,power=$power]"
            hex_count=$((hex_count + 1))
        done
    done
done
echo "accepted $hex_count hexidecrubrometer states"
[ "$hex_count" = 192 ] || fail "expected 192 display states, set $hex_count"
setblock "60 64 84 morered:hexidecrubrometer[face=ceiling,facing=west,power=11]"
ctl wait 3
expect_state_has 60 64 84 "face=ceiling"
expect_state_has 60 64 84 "facing=west"
ctl command "gamemode creative @s" >/dev/null
ctl wait 2

# Keep the client's built state table and content warnings for the offline
# binding check (the scratch home is deleted below).
STATES=$(find "$SCRATCH/.horizon-cache/mod-content" -name model-states.json 2>/dev/null | head -1)
if [ -n "$STATES" ]; then
    cp "$STATES" /tmp/opencode/morered-bundled-model-states.json
fi
WARNINGS=$(find "$SCRATCH/.horizon-cache/mod-content" -name horizon-mod-content-warnings.txt 2>/dev/null | head -1)
if [ -n "$WARNINGS" ]; then
    cp "$WARNINGS" /tmp/opencode/morered-bundled-content-warnings.txt
fi

echo "PASS: AND all-three lit, A+C dark, removal dark, NOT inverted, OR by A, multiplexer selects C/A, latch sets/holds/resets with complementary output, both-high dark and held set, pulse arms/clears/not-held/re-arms with a diode differential, pulse drives a latch, the pulse clear survives a chunk unload (armed from B, unloaded 512 blocks away, cleared on return, no-unload control clears, stone control dark), 96 pulse states accepted, stone counterfactual dark, 3-wire line lights its lamp, wire power decays 29,10,2,1,0 along 32 wires, far lamp dark and near lamp lit, source removal and stone source dead, middle wire removed drops the far side, wire feeds a diode, wire reads a lever and a repeater, a removed support disconnects its subwire, placed wire attaches to the clicked face, a wire beside a cell that just became air refills it with an empty corner wire while a no-diagonal control stays air, the wire item adds a subwire to the wire beside a clicked sturdy face and keeps the existing ones (the item is consumed once, an already attached face spends nothing, a stick adds none), 64 wire states accepted, a dirt control still drops one item, bundled cable: relay channel 3 lights its lamp, channel 5 dark, a vanilla lamp beside the cable dead, source and middle-cable removal dark, stone relay dark, 64 cable states and 16 relay states accepted, bitwise NOT inverts cable channel 1 (source on dark, source removed 30 and lit), a diode in the same wiring passes it, a vanilla lamp on the plate's output face is dead, bitwise AND/OR/XOR/XNOR per-channel truth tables with channel 5 isolation, stone bitwise counterfactual dark, 144 bitwise states accepted and input_b rejected, wire posts: a spool links two posts 10 apart, the near post stores 14 and the far post 13 with its lamp lit, an unlinked control stays dark, cutting the link darkens the far post, the source removal drains both, the empty plate carries the link but emits nothing, the relay plate reads and emits on its sides, 96 post states accepted, the post/spool items and tab resolve, coloured cable: a red line lights its lamp with the plain wire decay, a blue line beside it stays dark, blue with its own source lights its own lamp, a powered blue line does not feed an adjacent red line, cutting the blue line darkens only its far side, a removed source drains only its own dye, plate placement sets facing from the clicked face and rotation from the clicked quadrant (the same quadrant at a yaw 180 degrees away is identical), a wooden rod turns a plate through all four rotations and the west lamp follows, every carried post/spool recipe crafts in a real table (post, plate, relay plate and spool each reach the inventory exactly once, empty their grid and consume their red-alloy ingredient, while a dirt swap yields no result), and so does every carried cable recipe (each of the sixteen coloured cables yields eight from eight wires and one dye, the bundled cable three from three wires, the relay plate one from three bundled cables, an iron ingot and three quarter slabs, each consuming its key ingredient, while dirt swaps yield no result), and so do the thirteen gate plates, stone_plate and its slab round-trip (each matches, reaches the inventory with its declared count, empties its grid and consumes its key ingredient, while a gate dirt swap yields no result), and both stonecutting recipes cut at a real stonecutter (the offer listed, a wrong-output control showing another result, the selected stone_plate result asserted in slot 650 and taken with the input consumed), and a left click on a wire clears only the clicked subwire (the others stay) and drops one item in survival while a second click on the empty face changes nothing and a creative click drops none, with a coloured cable following the same rule, bundled cable post: a cable's channel 3 steps down to 28 in the post, the bundled spool links a second post at 27 and lights the channel-3 relay lamp while channel 5 stays dark, removing the source drains both posts, cutting the link darkens the far one, six bundled post states accepted, soldering table: the recipe list selects every carried recipe by its own button, the latch is taken with the quarter slab and three redstone consumed, an unpayable recipe shows nothing, the bundled cable post assembles from its ingredients, the hexidecrubrometer assembles from eight quarter slabs, nine redstone and four quartz, and a dirt inventory yields no result, hexidecrubrometer: 15 from a redstone block, drained to 0, 5 from an eleven-wire line (0 with the source removed), floor reads down, ceiling reads up, wall placement faces the player, 192 states accepted)"
