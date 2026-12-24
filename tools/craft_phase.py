#!/usr/bin/env python3
"""Craft the carried crafting-table recipes in a real crafting table.

Called from ``tools/e2e.sh`` inside its one default in-game leg, so the
frames the phase captures belong to that same leg (owner screenshot ruling
2026-12-19).  Every crafting-table recipe the package carries and that has no
machine is crafted here: the four red-alloy post/spool recipes
(``redwire_post``, ``redwire_post_plate``, ``redwire_post_relay_plate``,
``redwire_spool``), the bundled cable post and its spool, the sixteen coloured
network cables, the bundled
network cable and its relay plate, the thirteen gate plates, the
``stone_plate`` dependency and its slab round-trip.  They load with no
content warnings; this phase proves each one matches in a real grid, that
the result reaches the inventory with its declared count, and that the
ingredients were consumed.  Dirt swaps are the counterfactuals: a grid with
dirt for its key ingredient must yield no result and a click on the result
slot must not produce the item, so the positive assertions can fail.

With ``--stonecutter X Y Z`` it also cuts the two carried stonecutting
recipes in a real stonecutter: the offer list must name the recipe, a
different offer must show a different result (the selection decides it), and
the selected ``morered:stone_plate`` result is asserted in slot 650 with its
declared count, taken, and the input must be consumed.

The static half runs before the game: every recipe key is resolved through
the port's own tag files and compared with this file's spec, which was read
from the jar (More Red v1.21.1-6.0.0.3) independently of the data under
test.  An unknown tag is an empty ingredient in game
(``ports/_shared/AGENT_MOD_STRUCTURE.md`` §6), so a tag that lost its only
member fails here first, with the exact tag named.

Usage (from tools/e2e.sh, one lease)::

    python3 tools/craft_phase.py --sock "$SOCK" --ctl "$CTL" --port "$PORT" \\
        --table 48 64 62 --shot-dir "$SHOT_DIR"
"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
from pathlib import Path
from typing import Any

# The crafting table menu's slot ids (the ctl `screen` reply): the 3x3 grid is
# 100..108 row-major and the result is 200 (`horizon-ctl-commands.md`,
# `open-inventory` documents the same scheme for the 2x2 grid).
GRID = {
    "tl": 100, "tm": 101, "tr": 102,
    "ml": 103, "mm": 104, "mr": 105,
    "bl": 106, "bm": 107, "br": 108,
}
SLOT_ORDER = list(GRID.values())
RESULT = 200
GRID_SLOTS = range(100, 109)

# The sixteen cable colours in `DyeColor` order (the jar's registration order).
DYES = (
    "white", "orange", "magenta", "light_blue", "yellow", "lime", "pink", "gray",
    "light_gray", "cyan", "purple", "blue", "brown", "green", "red", "black",
)

# The thirteen logic gate plates, whose shaped recipes share the same keys.
GATES = (
    "diode", "not_gate", "and_gate", "nand_gate", "or_gate", "nor_gate",
    "xor_gate", "xnor_gate", "and_2_gate", "nand_2_gate", "multiplexer",
    "latch", "pulse_gate",
)

# The stonecutter's slot ids (the pin's own help: input 600+, result 650) and
# the 4x3 recipe grid the click targets live in (GUI-relative, as
# `click-gui` takes them; vanilla `StonecutterScreen` geometry).
STONECUT_INPUT = 600
STONECUT_RESULT = 650
GRID_X, GRID_Y = 52, 14
CELL_W, CELL_H = 16, 18
VISIBLE_CELLS = 12

# The recipes, with the concrete item each tag resolves to for the proof.
# `expect` is what the jar's recipe declares, written here from the jar (not
# read from the data), so a data edit that changes the result shows as a red
# craft.  `consume` is the ingredient the craft must use up.
SPECS: list[dict[str, Any]] = [
    {
        "file": "data/morered/recipe/redwire_post.json",
        "tag_items": {
            "#c:ingots/iron": "minecraft:iron_ingot",
            "#c:ingots/redstone_alloy": "morered:red_alloy_ingot",
        },
        "expect": {"id": "morered:redwire_post", "count": 1},
        "consume": "morered:red_alloy_ingot",
    },
    {
        "file": "data/morered/recipe/redwire_post_plate.json",
        "tag_items": {
            "#c:quarter_slabs/smooth_stone": "morered:stone_plate",
            "#c:ingots/iron": "minecraft:iron_ingot",
            "#c:ingots/redstone_alloy": "morered:red_alloy_ingot",
        },
        "expect": {"id": "morered:redwire_post_plate", "count": 1},
        "consume": "morered:red_alloy_ingot",
    },
    {
        "file": "data/morered/recipe/redwire_post_relay_plate.json",
        "tag_items": {
            "#c:quarter_slabs/smooth_stone": "morered:stone_plate",
            "#c:ingots/iron": "minecraft:iron_ingot",
            "#c:ingots/redstone_alloy": "morered:red_alloy_ingot",
            "#c:dusts/redstone": "minecraft:redstone",
        },
        "expect": {"id": "morered:redwire_post_relay_plate", "count": 1},
        "consume": "morered:red_alloy_ingot",
    },
    {
        "file": "data/morered/recipe/redwire_spool.json",
        "tag_items": {
            "#c:ingots/iron": "minecraft:iron_ingot",
            "#morered:red_alloy_wires": "morered:red_alloy_wire",
            "#c:rods/wooden": "minecraft:stick",
        },
        "expect": {"id": "morered:redwire_spool", "count": 1},
        "consume": "morered:red_alloy_wire",
    },
    # The sixteen coloured cables: eight wires round one dye -> eight cables.
    # The jar's centre is the `neoforge:intersection` of #minecraft:wool and
    # #c:dyed/<dye>; the port's recorded deviation (slice 8) uses the canonical
    # <dye>_dye item instead, so the centre is a plain item, not a tag.
    *[
        {
            "file": f"data/morered/recipe/{dye}_network_cable.json",
            "tag_items": {"#morered:red_alloy_wires": "morered:red_alloy_wire"},
            "expect": {"id": f"morered:{dye}_network_cable", "count": 8},
            "consume": "morered:red_alloy_wire",
        }
        for dye in DYES
    ],
    # Three wires in a column -> three bundled cables.
    {
        "file": "data/morered/recipe/bundled_network_cable.json",
        "tag_items": {"#morered:red_alloy_wires": "morered:red_alloy_wire"},
        "expect": {"id": "morered:bundled_network_cable", "count": 3},
        "consume": "morered:red_alloy_wire",
    },
    # Three bundled cables + an iron ingot + three quarter slabs -> one relay.
    {
        "file": "data/morered/recipe/bundled_cable_relay_plate.json",
        "tag_items": {
            "#c:quarter_slabs/smooth_stone": "morered:stone_plate",
            "#c:ingots/iron": "minecraft:iron_ingot",
            "#morered:bundled_network_cables": "morered:bundled_network_cable",
        },
        "expect": {"id": "morered:bundled_cable_relay_plate", "count": 1},
        "consume": "morered:bundled_network_cable",
    },
    # One bundled cable + one iron ingot -> one bundled cable post (shapeless).
    {
        "file": "data/morered/recipe/bundled_cable_post.json",
        "tag_items": {
            "#morered:bundled_network_cables": "morered:bundled_network_cable",
            "#c:ingots/iron": "minecraft:iron_ingot",
        },
        "expect": {"id": "morered:bundled_cable_post", "count": 1},
        "consume": "morered:bundled_network_cable",
    },
    # Three bundled cables + four iron ingots + two wooden rods -> one spool.
    {
        "file": "data/morered/recipe/bundled_cable_spool.json",
        "tag_items": {
            "#c:ingots/iron": "minecraft:iron_ingot",
            "#morered:bundled_network_cables": "morered:bundled_network_cable",
            "#c:rods/wooden": "minecraft:stick",
        },
        "expect": {"id": "morered:bundled_cable_spool", "count": 1},
        "consume": "morered:bundled_network_cable",
    },
    # The thirteen gate plates: quarter slabs, redstone dust, redstone torches
    # (the multiplexer and pulse gate take iron instead of a torch).
    *[
        {
            "file": f"data/morered/recipe/{gate}.json",
            "tag_items": {
                "#c:quarter_slabs/smooth_stone": "morered:stone_plate",
                "#c:dusts/redstone": "minecraft:redstone",
                "#c:ingots/iron": "minecraft:iron_ingot",
            },
            "expect": {"id": f"morered:{gate}", "count": 1},
            "consume": "morered:stone_plate",
        }
        for gate in GATES
    ],
    # Three smooth stone slabs -> twelve stone plates (the gates' ingredient).
    {
        "file": "data/morered/recipe/stone_plate.json",
        "tag_items": {"#c:slabs/smooth_stone": "minecraft:smooth_stone_slab"},
        "expect": {"id": "morered:stone_plate", "count": 12},
        "consume": "minecraft:smooth_stone_slab",
    },
    # The round-trip: three stone plates -> one smooth stone slab.
    {
        "file": "data/morered/recipe/smooth_stone_slab_from_stone_plate.json",
        "tag_items": {},
        "expect": {"id": "minecraft:smooth_stone_slab", "count": 1},
        "consume": "morered:stone_plate",
    },
    # The soldering table itself: three quarter slabs, four red nether
    # bricks and two blaze rods.
    {
        "file": "data/morered/recipe/soldering_table.json",
        "tag_items": {
            "#c:quarter_slabs/smooth_stone": "morered:stone_plate",
            "#c:rods/blaze": "minecraft:blaze_rod",
        },
        "expect": {"id": "morered:soldering_table", "count": 1},
        "consume": "morered:stone_plate",
    },
]

# The two carried stonecutting recipes, with the concrete input each tag
# resolves to (the jar's own tag files declare both tags) and the jar's result.
STONECUT_SPECS: list[dict[str, Any]] = [
    {
        "file": "data/morered/recipe/stone_plate_from_smooth_stone_stonecutting.json",
        "tag": "#c:smooth_stone",
        "input": "minecraft:smooth_stone",
        "expect": {"id": "morered:stone_plate", "count": 8},
    },
    {
        "file": "data/morered/recipe/stone_plate_from_smooth_stone_slab_stonecutting.json",
        "tag": "#c:slabs/smooth_stone",
        "input": "minecraft:smooth_stone_slab",
        "expect": {"id": "morered:stone_plate", "count": 4},
    },
]


# --------------------------------------------------------------------- static


def tag_members(port: Path, tag: str, seen: frozenset[str] = frozenset()) -> list[str]:
    """Every item id a `#namespace:path` item tag names, nested tags followed."""
    if not tag.startswith("#"):
        return [tag]
    if tag in seen:
        raise SystemExit(f"tag cycle at {tag}")
    ns, path = tag[1:].split(":", 1)
    file = port / "data" / ns / "tags" / "item" / f"{path}.json"
    if not file.is_file():
        raise SystemExit(f"missing tag file for {tag}: {file}")
    members: list[str] = []
    for value in json.loads(file.read_text()).get("values", []):
        name = value.get("id") if isinstance(value, dict) else value
        if name:
            members.extend(tag_members(port, name, seen | {tag}))
    return members


def recipe_placements(recipe: dict[str, Any], tag_items: dict[str, str]) -> list[tuple[str, list[int]]]:
    """`(concrete item, grid slots)` per ingredient of a crafting recipe."""
    entries: list[tuple[Any, list[int]]] = []
    if recipe.get("type") == "minecraft:crafting_shapeless":
        for index, ingredient in enumerate(recipe["ingredients"]):
            entries.append((ingredient, [SLOT_ORDER[index]]))
    else:
        placements: dict[str, list[int]] = {}
        for row, line in enumerate(recipe["pattern"]):
            for col, char in enumerate(line):
                if char != " ":
                    placements.setdefault(char, []).append(SLOT_ORDER[row * 3 + col])
        entries = [(recipe["key"][key], slots) for key, slots in placements.items()]
    result: list[tuple[str, list[int]]] = []
    for value, slots in entries:
        if isinstance(value, dict):  # historical `{"tag": …}` / `{"item": …}` form
            value = f"#{value['tag']}" if "tag" in value else value["item"]
        if value.startswith("#"):
            if value not in tag_items:
                raise SystemExit(f"recipe key {value!r} is a tag: add it to the spec's tag_items")
            result.append((tag_items[value], slots))
        else:
            result.append((value, slots))
    return result


def static_check(port: Path) -> list[tuple[dict[str, Any], list[tuple[str, list[int]]]]]:
    """Resolve each recipe through the port's tags; return the in-game plans."""
    plans = []
    for spec in SPECS:
        recipe = json.loads((port / spec["file"]).read_text())
        if recipe.get("type") not in ("minecraft:crafting_shaped", "minecraft:crafting_shapeless"):
            raise SystemExit(f"{spec['file']}: not a crafting-table recipe: {recipe.get('type')}")
        for tag, item in spec["tag_items"].items():
            members = tag_members(port, tag)
            if item not in members:
                raise SystemExit(
                    f"{spec['file']}: {tag} resolves to {members}, which does not contain {item}")
        result = recipe.get("result", {})
        if result.get("id") != spec["expect"]["id"] or result.get("count", 1) != spec["expect"]["count"]:
            raise SystemExit(
                f"{spec['file']}: the data declares {result}, the spec expects {spec['expect']}")
        plans.append((spec, recipe_placements(recipe, spec["tag_items"])))
    print(f"static: {len(plans)} carried crafting-table recipes resolve through the port's own "
          f"tags ({', '.join(s['expect']['id'] for s, _ in plans)})")
    return plans


def static_stonecut_check(port: Path) -> list[dict[str, Any]]:
    """Resolve each stonecutting recipe through the port's tags; return the plans."""
    for spec in STONECUT_SPECS:
        recipe = json.loads((port / spec["file"]).read_text())
        if recipe.get("type") != "minecraft:stonecutting":
            raise SystemExit(f"{spec['file']}: not a stonecutting recipe: {recipe.get('type')}")
        ingredient = recipe["ingredient"]
        if isinstance(ingredient, dict):  # historical `{"tag": …}` / `{"item": …}` form
            ingredient = f"#{ingredient['tag']}" if "tag" in ingredient else ingredient["item"]
        if ingredient != spec["tag"]:
            raise SystemExit(f"{spec['file']}: ingredient {ingredient}, the spec expects {spec['tag']}")
        members = tag_members(port, spec["tag"])
        if spec["input"] not in members:
            raise SystemExit(
                f"{spec['file']}: {spec['tag']} resolves to {members}, "
                f"which does not contain {spec['input']}")
        result = recipe.get("result", {})
        if result.get("id") != spec["expect"]["id"] or result.get("count", 1) != spec["expect"]["count"]:
            raise SystemExit(
                f"{spec['file']}: the data declares {result}, the spec expects {spec['expect']}")
    print(f"static: {len(STONECUT_SPECS)} carried stonecutting recipes resolve through the port's "
          f"own tags ({', '.join(s['input'] for s in STONECUT_SPECS)})")
    return STONECUT_SPECS


# ----------------------------------------------------------------------- in game


class Ctl:
    def __init__(self, sock: str, ctl: str) -> None:
        self.sock = sock
        self.ctl = ctl

    def run(self, *args: str) -> Any:
        out = subprocess.run([self.ctl, "--socket", self.sock, *args],
                             text=True, capture_output=True)
        if out.returncode != 0:
            raise SystemExit(f"ctl {' '.join(args)} exited {out.returncode}: "
                             f"{out.stdout}{out.stderr}")
        try:
            return json.loads(out.stdout)
        except json.JSONDecodeError as error:
            raise SystemExit(f"ctl {' '.join(args)}: not JSON ({error}): {out.stdout}{out.stderr}")

    def wait(self, ticks: int = 4) -> None:
        self.run("wait", str(ticks))

    def slots(self) -> list[dict[str, Any]]:
        screen = self.run("screen")
        if "slots" not in screen:
            raise SystemExit(f"no menu is open: {screen}")
        return screen["slots"]

    def inventory(self) -> dict[str, int]:
        return self.run("inventory").get("counts", {})

    def menu_info(self) -> dict[str, Any]:
        return self.run("menu").get("info") or {}


def result_slot(ctl: Ctl) -> dict[str, Any] | None:
    stack = [s for s in ctl.slots() if s["slot"] == RESULT]
    return stack[0] if stack and stack[0].get("item") else None


def grid_stacks(ctl: Ctl) -> list[dict[str, Any]]:
    return [s for s in ctl.slots() if s["slot"] in GRID_SLOTS and s.get("item")]


def find(ctl: Ctl, item: str) -> int:
    for slot in ctl.slots():
        if slot.get("item") == item:
            return slot["slot"]
    raise SystemExit(f"missing ingredient {item} in the open menu")


def place(ctl: Ctl, item: str, targets: list[int]) -> None:
    for target in targets:
        slot = find(ctl, item)
        ctl.run("click-slot", str(slot))
        ctl.wait(1)
        ctl.run("click-slot", str(target), "right")
        ctl.wait(1)
        ctl.run("click-slot", str(slot))
        ctl.wait(1)


def open_table(ctl: Ctl, x: int, y: int, z: int, ingredients: list[tuple[str, int]]) -> None:
    """A fresh table, the ingredients, and the crafting menu open."""
    try:
        ctl.run("close")
    except SystemExit:
        pass
    ctl.wait(2)
    ctl.run("setblock", str(x), str(y), str(z), "minecraft:air")
    ctl.run("setblock", str(x), str(y), str(z), "minecraft:crafting_table")
    ctl.wait(2)
    # `ctl tp` moves the client only (the server re-syncs it), so a move the
    # server must see is the teleport command (a harness finding of slice 15).
    ctl.run("command", f"execute in minecraft:the_end run tp @s {x - 0.5} {y} {z + 0.5}")
    ctl.wait(4)
    ctl.run("command", "gamemode creative @s")
    ctl.run("command", "clear @s")
    for item, count in ingredients:
        ctl.run("give", item, str(count))
    ctl.wait(4)
    ctl.run("look-at-block", str(x), str(y), str(z))
    opened = ctl.run("interact", str(x), str(y), str(z))
    ctl.wait(5)
    if "slots" not in ctl.run("screen"):
        raise SystemExit(f"the crafting table did not open: interact {opened}")


def craft_one(ctl: Ctl, spec: dict[str, Any], placements: list[tuple[str, list[int]]],
              table: tuple[int, int, int], shot: Path | None) -> None:
    x, y, z = table
    want = spec["expect"]
    gives = [(item, len(slots)) for item, slots in placements]
    open_table(ctl, x, y, z, gives)
    for item, targets in placements:
        place(ctl, item, targets)
    got = result_slot(ctl)
    print(f"  {Path(spec['file']).name}: result slot {json.dumps(got)}")
    if not got or got.get("item") != want["id"] or got.get("count") != want["count"]:
        print(f"    grid: {json.dumps(grid_stacks(ctl))}", file=sys.stderr)
        raise SystemExit(f"FAIL recipe: expected {want['count']} {want['id']}, got {got}")
    if shot is not None:
        ctl.run("screenshot", str(shot))
        print(f"  screenshot: {shot.name}")
    ctl.run("click-slot", str(RESULT), "shift")
    ctl.wait(4)
    made = ctl.inventory().get(want["id"], 0)
    left = ctl.inventory().get(spec["consume"], 0)
    held = grid_stacks(ctl)
    if made != want["count"]:
        raise SystemExit(f"FAIL recipe: the crafted stack reached the inventory as {made}")
    if held:
        raise SystemExit(f"FAIL recipe: the grid still holds {json.dumps(held)} after the craft")
    if left != 0:
        raise SystemExit(f"FAIL recipe: {spec['consume']} was not consumed ({left} left)")
    print(f"    the result reached the inventory ({made} {want['id']}), the grid emptied, "
          f"and {spec['consume']} was consumed")


def counterfactual(ctl: Ctl, table: tuple[int, int, int], label: str,
                   ingredients: list[tuple[str, int]],
                   placements: list[tuple[str, list[int]]], result: str) -> None:
    """The grid with dirt swapped in for its key ingredient: no result, no item."""
    x, y, z = table
    open_table(ctl, x, y, z, ingredients)
    for item, targets in placements:
        place(ctl, item, targets)
    got = result_slot(ctl)
    if got is not None:
        raise SystemExit(f"FAIL counterfactual ({label}): the dirt grid yielded {got}")
    try:
        ctl.run("click-slot", str(RESULT))
    except SystemExit as refused:
        print(f"  the result click refused: {refused}")
    ctl.wait(2)
    made = ctl.inventory().get(result, 0)
    held = grid_stacks(ctl)
    if made != 0:
        raise SystemExit(f"FAIL counterfactual ({label}): the dirt grid produced {made} {result}")
    if not held:
        raise SystemExit(
            f"FAIL counterfactual ({label}): the click consumed the grid, so it matched a recipe")
    print(f"  [{label}] the dirt grid yields no result and the click made nothing "
          f"(grid kept {json.dumps(held)})")


# ---------------------------------------------------------------- stonecutter


def open_stonecutter(ctl: Ctl, x: int, y: int, z: int) -> dict[str, Any]:
    """Place a stonecutter, stand beside it, open it and return its menu reply."""
    try:
        ctl.run("close")
    except SystemExit:
        pass
    ctl.wait(2)
    ctl.run("setblock", str(x), str(y), str(z), "minecraft:stonecutter")
    ctl.wait(2)
    ctl.run("command", f"execute in minecraft:the_end run tp @s {x - 0.5} {y} {z + 0.5}")
    ctl.wait(4)
    # An empty hand opens the stonecutter; a held block would try to place.
    ctl.run("command", "clear @s")
    ctl.wait(1)
    ctl.run("look-at-block", str(x), str(y), str(z))
    opened = ctl.run("interact", str(x), str(y), str(z))
    ctl.wait(5)
    menu = ctl.run("menu")
    if menu.get("station") != "Stonecutter":
        raise SystemExit(f"the stonecutter did not open: interact {opened}, menu {menu}")
    return menu


def put_input(ctl: Ctl, item: str) -> None:
    """Clear, give one item, and move it into the stonecutter's input (600)."""
    ctl.run("command", "clear @s")
    ctl.wait(1)
    ctl.run("give", item, "1")
    ctl.wait(3)
    source = None
    for entry in ctl.slots():
        if entry.get("item") == item and entry["slot"] <= 35:
            source = entry["slot"]
            break
    if source is None:
        raise SystemExit(f"missing {item} in the inventory")
    ctl.run("click-slot", str(source))
    ctl.wait(1)
    ctl.run("click-slot", str(STONECUT_INPUT))
    ctl.wait(2)
    if not any(s["slot"] == STONECUT_INPUT and s.get("item") for s in ctl.slots()):
        raise SystemExit(f"{item} did not go into the stonecutter input")


def select_cell(ctl: Ctl, index: int) -> dict[str, Any]:
    """Click the recipe grid cell of offer `index` and return the menu info.

    The click is queued and processed on a later tick, so it is read back and
    retried once (a retry re-selects the same cell harmlessly).
    """
    if not 0 <= index < VISIBLE_CELLS:
        raise SystemExit(f"offer {index} is not in the 4x3 top view; scrolling is not implemented")
    x = GRID_X + CELL_W * (index % 4) + CELL_W // 2
    y = GRID_Y + CELL_H * (index // 4) + CELL_H // 2
    info: dict[str, Any] = {}
    for attempt in (1, 2):
        ctl.run("click-gui", str(x), str(y))
        ctl.wait(2)
        info = ctl.menu_info()
        if info.get("selected") == index:
            break
        if attempt == 1:
            print(f"  retry: cell {index} read selected {info.get('selected')}; clicking again")
    if info.get("selected") != index:
        raise SystemExit(f"cell {index} selected {info.get('selected')}, expected {index}")
    return info


def parse_result(info: dict[str, Any]) -> tuple[str | None, int]:
    text = info.get("result")
    if not text:
        return None, 0
    result_id, _, count = text.rpartition(" x")
    return result_id, int(count)


def stonecut_one(ctl: Ctl, port: Path, spec: dict[str, Any],
                 cutter: tuple[int, int, int], shot: Path | None) -> None:
    x, y, z = cutter
    want = spec["expect"]
    recipe_id = f"morered:{Path(spec['file']).stem}"
    print(f"== stonecutter: {Path(spec['file']).name} ==")
    open_stonecutter(ctl, x, y, z)
    ctl.run("command", "gamemode survival @s")
    ctl.wait(2)
    put_input(ctl, spec["input"])
    offers = ctl.menu_info().get("recipes") or []
    print(f"  offers with {spec['input']}: {json.dumps(offers)}")
    if recipe_id not in offers:
        raise SystemExit(f"the stonecutter with {spec['input']} does not offer {recipe_id}: {offers}")
    index = offers.index(recipe_id)
    # The wrong-output control: another offer's cell first shows another result,
    # so the selection decides what the result slot holds.
    other = next((i for i, offer in enumerate(offers) if offer != recipe_id), None)
    if other is not None:
        control = select_cell(ctl, other)
        control_id, _ = parse_result(control)
        if control_id in (None, want["id"]):
            raise SystemExit(
                f"the control cell ({offers[other]}) reported {control.get('result')!r}, "
                f"so the selection does not decide the result")
        print(f"  wrong-output control: cell {other} ({offers[other]}) -> {control.get('result')}")
    info = select_cell(ctl, index)
    got_id, got_count = parse_result(info)
    if (got_id, got_count) != (want["id"], want["count"]):
        raise SystemExit(
            f"the {recipe_id} cell reports {info.get('result')!r}, "
            f"expected {want['id']} x{want['count']}")
    slot = [s for s in ctl.slots() if s["slot"] == STONECUT_RESULT]
    if not slot or slot[0].get("item") != want["id"] or slot[0].get("count") != want["count"]:
        raise SystemExit(f"result slot {STONECUT_RESULT} holds {slot}, expected {want}")
    print(f"  result slot {STONECUT_RESULT}: {json.dumps(slot[0])}")
    if shot is not None:
        ctl.run("screenshot", str(shot))
        print(f"  screenshot: {shot.name}")
    before = ctl.inventory().get(want["id"], 0)
    empty = next((s["slot"] for s in ctl.slots() if s["slot"] <= 35 and not s.get("item")), None)
    if empty is None:
        raise SystemExit("no empty inventory slot to take the cut into")
    ctl.run("click-slot", str(STONECUT_RESULT))
    ctl.wait(2)
    ctl.run("click-slot", str(empty))
    ctl.wait(2)
    after = ctl.inventory().get(want["id"], 0)
    if after != before + want["count"]:
        raise SystemExit(
            f"the inventory holds {after} {want['id']}, expected {before + want['count']}")
    if any(s["slot"] == STONECUT_INPUT and s.get("item") for s in ctl.slots()):
        raise SystemExit(f"the {spec['input']} was not consumed by taking {want['id']}")
    print(f"  took {want['count']} {want['id']}: the inventory went {before} -> {after}, "
          f"and the input {STONECUT_INPUT} is consumed")
    ctl.run("close")
    ctl.wait(2)
    ctl.run("command", "gamemode creative @s")
    ctl.wait(2)


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--sock", required=True)
    parser.add_argument("--ctl", required=True)
    parser.add_argument("--port", required=True, help="the port root (its data/ is read)")
    parser.add_argument("--table", nargs=3, type=int, required=True, metavar=("X", "Y", "Z"))
    parser.add_argument("--stonecutter", nargs=3, type=int, metavar=("X", "Y", "Z"),
                        help="also cut the carried stonecutting recipes at this stonecutter")
    parser.add_argument("--shot-dir", help="where the one frame is written")
    parser.add_argument("--static-only", action="store_true",
                        help="resolve the recipes through the port's tags and stop (no game)")
    args = parser.parse_args(argv)

    port = Path(args.port)
    table = tuple(args.table)
    plans = static_check(port)
    stonecut_specs = static_stonecut_check(port)
    if args.static_only:
        return 0

    ctl = Ctl(args.sock, args.ctl)
    x, y, z = table
    ctl.run("command", f"execute in minecraft:the_end run fill {x - 4} {y - 1} {z - 2} "
                       f"{x + 4} {y - 1} {z + 2} minecraft:stone")
    ctl.run("command", f"execute in minecraft:the_end run fill {x - 4} {y} {z - 2} "
                       f"{x + 4} {y + 2} {z + 2} minecraft:air")
    ctl.run("command", f"execute in minecraft:the_end run tp @s {x - 0.5} {y} {z + 0.5}")
    ctl.wait(10)
    print(f"== carried crafting recipes: all {len(plans)} craft in a real table "
          f"at {x} {y} {z} ==")

    shot: Path | None = None
    if args.shot_dir:
        shot = Path(args.shot_dir) / "crafting-table-result.png"
    for index, (spec, placements) in enumerate(plans):
        craft_one(ctl, spec, placements, table, shot if index == 0 else None)
    counterfactual(
        ctl, table, "post",
        [("minecraft:iron_ingot", 1), ("minecraft:dirt", 1)],
        [("minecraft:iron_ingot", [GRID["tl"]]), ("minecraft:dirt", [GRID["ml"]])],
        "morered:redwire_post")
    counterfactual(
        ctl, table, "red cable",
        [("morered:red_alloy_wire", 8), ("minecraft:dirt", 1)],
        [("morered:red_alloy_wire",
          [GRID[k] for k in ("tl", "tm", "tr", "ml", "mr", "bl", "bm", "br")]),
         ("minecraft:dirt", [GRID["mm"]])],
        "morered:red_network_cable")
    # The gate grid: the diode's pattern ("trt" / "###") with dirt for its
    # quarter slabs must yield no result either.
    counterfactual(
        ctl, table, "gate",
        [("minecraft:redstone_torch", 2), ("minecraft:redstone", 1), ("minecraft:dirt", 3)],
        [("minecraft:redstone_torch", [GRID["tl"], GRID["tr"]]),
         ("minecraft:redstone", [GRID["tm"]]),
         ("minecraft:dirt", [GRID["ml"], GRID["mm"], GRID["mr"]])],
        "morered:diode")
    ctl.run("command", "clear @s")
    if args.stonecutter:
        cutter = tuple(args.stonecutter)
        ctl.run("command", f"execute in minecraft:the_end run fill {cutter[0] - 2} {cutter[1] - 1} "
                           f"{cutter[2] - 2} {cutter[0] + 2} {cutter[1] - 1} {cutter[2] + 2} minecraft:stone")
        ctl.run("command", f"execute in minecraft:the_end run fill {cutter[0] - 2} {cutter[1]} "
                           f"{cutter[2] - 2} {cutter[0] + 2} {cutter[1] + 2} {cutter[2] + 2} minecraft:air")
        ctl.wait(4)
        for index, spec in enumerate(stonecut_specs):
            stonecut_one(ctl, port, spec, cutter,
                         Path(args.shot_dir) / "stonecutter-result.png"
                         if args.shot_dir and index == 0 else None)
        print(f"PASS: every carried stonecutting recipe ({len(stonecut_specs)}) cut at a real "
              f"stonecutter: each offer was listed, a different cell showed a different result, "
              f"the selected stone_plate result matched its declared count in slot "
              f"{STONECUT_RESULT}, and taking it consumed the input")
    print("PASS: every carried crafting-table recipe crafted in a real crafting table, each "
          "result reached the inventory with its declared count, its grid emptied and its key "
          "ingredient consumed, and the dirt counterfactuals yielded no result")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
