"""Core PBZS v3 save stitcher for Phantom Blade Zero Boss Rematch.

Transplants a graduate player's combat build (weapons, phantom edges, accessories,
medicines, Blackstone / Sha-Chi Amber / Memory Flowers / Ability Nodes, outfits)
onto a pre-Boss world-state shell while preserving 100% of native triggers,
EventPipeline, LevelActorManager, BGM, cutscenes, and story/quest key items.

Requires an open PBZS v3 container implementation (e.g. MIT-licensed PBZ-Editor)
and a local Oodle decoder/encoder library (oo2core_*_win64.dll) supplied by the
user's own installed games. No proprietary keys or game assets are bundled.
"""
from __future__ import annotations

import copy
import json
import pathlib
from typing import Any

# Inventory fields transplanted verbatim from the graduate save slot
INVENTORY_TRANSPLANT_KEYS = (
    "MainWeaponInfos",
    "MainWeapons",
    "CurrentMainWeaponID",
    "CurrentWeaponIndex",
    "ShaChiWeaponInfo",
    "ShaqiWeapons",
    "CurrentShaqiWeaponIndex",
    "AccessoryInfos",
    "AccessoryIDs",
    "MedicineInfos",
    "TopMedicine",
    "BottomMedicine",
)

# Non-quest upgrade / reset material prefixes merged safely into InventoryInfos
SAFE_MATERIAL_PREFIXES = (
    "Weapon_Material_",
    "Ac_Material_",
    "Medi_Material_",
    "Return_",
)

# Permanent stat collectibles & traversing talisman
STAT_COLLECTIBLE_EXACT = (
    "Item_001",         # 黑石 (Attack & Guard Break +10% each, max 10 in Cycle 0)
    "Item_002",         # 杀气琥珀 (Max Sha-Chi +10% each, max 10 in Cycle 0)
    "Item_Piece_001",   # 黑石碎片
    "Item_Piece_002",   # 杀气琥珀碎片
    "Item_Traversing",  # 穿行符
)

# All Memory Flower IDs (Small / Medium / Large)
MEMORY_FLOWER_PREFIXES = (
    "F_",
    "FA_",
    "FS_",
)

# Official DataTable accessories that upgrade to +2 (all other accessories cap at +1)
ACCESSORY_MAX_LEVEL_2 = frozenset({
    "ac_chaos",
    "ac_combo",
    "ac_elementregen",
    "ac_healthresistance",
    "ac_magicweapon",
    "ac_martialweapon",
    "ac_perfectframe",
    "ac_powerweapon",
    "ac_randomdrink",
    "ac_rangedweapon",
    "ac_shachiweapon",
    "ac_spiritshadow",
    "ac_stance",
    "ac_ultimatecharge",
})


def build_maxed_source_json(
    source_json: dict[str, Any],
    accessory_caps: dict[str, int] | None = None,
) -> dict[str, Any]:
    """Upgrade all weapons, phantom edges, medicines, and accessories to legal caps:
    - Main Weapons: Level >= 30 & Snap-Soul (WoodenSwordHun preserves native snap=0)
    - Phantom Edges: Level >= 30 & Snap-Soul = True
    - Medicines: Level = 6
    - Accessories: +1 or +2 matching official DataTable cap
    """
    out = copy.deepcopy(source_json)
    inv = out["Inventory"]

    for wid, rec in inv.get("MainWeaponInfos", {}).items():
        if not isinstance(rec, dict):
            continue
        rec["WeaponLevel"] = max(rec.get("WeaponLevel", 1), 30)
        if wid != "WoodenSwordHun":
            rec["AlreadySnapSoul"] = 1

    for sid, rec in inv.get("ShaChiWeaponInfo", {}).items():
        if not isinstance(rec, dict):
            continue
        rec["ShaChiWeaponLevel"] = max(rec.get("ShaChiWeaponLevel", 1), 30)
        rec["AlreadySnapSoul"] = True
        rec.setdefault("SnapSoulCycle", 0)

    for mid, rec in inv.get("MedicineInfos", {}).items():
        if not isinstance(rec, dict):
            continue
        rec["CurrentLevel"] = max(rec.get("CurrentLevel", 0), 6)

    for aid, rec in inv.get("AccessoryInfos", {}).items():
        if not isinstance(rec, dict):
            continue
        key_l = aid.casefold()
        if accessory_caps and key_l in accessory_caps:
            cap = accessory_caps[key_l]
        else:
            cap = 2 if key_l in ACCESSORY_MAX_LEVEL_2 else 1
        rec["CurrentLevel"] = max(rec.get("CurrentLevel", 0), cap)

    return out


def _merge_inventory_infos(
    target_infos: dict[str, Any], source_infos: dict[str, Any]
) -> dict[str, Any]:
    """Preserve 100% of target quest/key/story items (I_*, K_*, T_*, AC_*);
    transplant permanent stat collectibles, all Memory Flowers, and safe materials.
    """
    merged = copy.deepcopy(target_infos)
    for item_id in STAT_COLLECTIBLE_EXACT:
        if item_id in source_infos:
            merged[item_id] = copy.deepcopy(source_infos[item_id])
    for item_id, rec in source_infos.items():
        if any(item_id.startswith(p) for p in MEMORY_FLOWER_PREFIXES):
            merged[item_id] = copy.deepcopy(rec)
    for item_id, rec in source_infos.items():
        if not any(item_id.startswith(p) for p in SAFE_MATERIAL_PREFIXES):
            continue
        if item_id not in merged:
            merged[item_id] = copy.deepcopy(rec)
        else:
            src_amt = rec.get("CurrentAmount", 0)
            dst_amt = merged[item_id].get("CurrentAmount", 0)
            if isinstance(src_amt, int) and isinstance(dst_amt, int) and src_amt > dst_amt:
                merged[item_id]["CurrentAmount"] = src_amt
                merged[item_id]["MaxAmount"] = max(merged[item_id].get("MaxAmount", 0), src_amt)
    return merged


def sanitize_achievements_bytes() -> bytes:
    """Return a clean empty __Achievements__ payload so sharing saves never pops Steam achievements."""
    empty = {
        "UnlockedIds": [],
        "Counters": {},
        "CompletedElements": {},
        "PlatformPending": [],
    }
    return json.dumps(empty, ensure_ascii=False, separators=(",", ":")).encode("utf-8")


def sanitize_advanced_bytes(user_adv_raw: bytes, lossless_cls: Any, continue_slot: str = "AutoSave0") -> bytes:
    """Strip personal SteamID64, entitlements, and personal Boss/Clear records from __Advanced__."""
    editor = lossless_cls(user_adv_raw)
    editor.set(["LastContinueSlot"], continue_slot)
    editor.set(["EntitlementRecordScope"], "")
    editor.set(["ConfirmedOwnedEntitlements"], [])
    editor.set(["ConfirmedNotOwnedEntitlements"], [])
    editor.set(["NotifiedEntitlements"], [])
    editor.set(["BossRecord"], {})
    editor.set(["FirstClearRecord"], {})
    editor.set(["bHasFinishedGame"], True)
    editor.set(["bCanSelectNightMare"], True)
    return editor.bytes()


def stitch_slot_bytes(
    target_raw: bytes,
    source_json: dict[str, Any],
    lossless_cls: Any,
    *,
    cycle_count: int = 1,
    difficulty: int = 3,
    max_out: bool = True,
    accessory_caps: dict[str, int] | None = None,
) -> bytes:
    """Losslessly transplant combat build and target Cycle/Difficulty onto a Boss slot."""
    if max_out:
        source_json = build_maxed_source_json(source_json, accessory_caps=accessory_caps)
    editor = lossless_cls(target_raw)
    target_val = editor.value
    src_inv = source_json["Inventory"]
    tgt_inv = target_val["Inventory"]

    for key in INVENTORY_TRANSPLANT_KEYS:
        if key in src_inv:
            editor.set(["Inventory", key], src_inv[key])

    merged_infos = _merge_inventory_infos(
        tgt_inv.get("InventoryInfos", {}),
        src_inv.get("InventoryInfos", {}),
    )
    editor.set(["Inventory", "InventoryInfos"], merged_infos)

    for ability_key in ("AbilityNode_RenewalHun", "AbilityNode_RenewalHun_Climax"):
        if ability_key in source_json:
            editor.set([ability_key], source_json[ability_key])

    src_player = source_json.get("Player", {})
    tgt_player = target_val.get("Player", {})
    for pkey in ("Dust", "SpiritShadow", "UltimateCharge", "UltimateChargeCount"):
        if pkey in src_player:
            editor.set(["Player", pkey], src_player[pkey])
    if "RemainingDays" in tgt_player and tgt_player["RemainingDays"] < 66:
        editor.set(["Player", "RemainingDays"], 66)

    if "PBZAppearanceComponent" in source_json:
        editor.set(["PBZAppearanceComponent"], source_json["PBZAppearanceComponent"])

    editor.set(["PBZGameSystem", "CycleCount"], cycle_count)
    editor.set(["PBZGameSystem", "DifficultModeByte"], difficulty)
    editor.set(["PBZGameSystem", "bCanSelectNightMare"], True)
    editor.set(["PBZGameSystem", "NightmareSlotIndex"], -1)
    editor.set(["PBZGameSystem", "NightmareLineageId"], "")

    src_records = source_json.get("PBZGameSystem", {}).get("CycleRecords", {})
    if cycle_count > 0 and src_records:
        editor.set(["PBZGameSystem", "CycleRecords"], src_records)

    return editor.bytes()


def pack_boss_save(
    container: Any,
    lossless_cls: Any,
    user_map: dict[str, dict[str, Any]],
    boss_slot_raw: bytes,
    *,
    source_slot: str = "NightmareRun0",
    cycle_count: int = 1,
    difficulty: int = 3,
    max_out: bool = True,
    sanitize: bool = True,
    accessory_caps: dict[str, int] | None = None,
) -> bytes:
    """Build and round-trip-verify a clean 5-slot PBZSaveGame.sav."""
    source_json = user_map[source_slot]["json"]

    if sanitize:
        adv_bytes = sanitize_advanced_bytes(user_map["__Advanced__"]["raw"], lossless_cls, "AutoSave0")
        ach_bytes = sanitize_achievements_bytes()
    else:
        adv_editor = lossless_cls(user_map["__Advanced__"]["raw"])
        adv_editor.set(["LastContinueSlot"], "AutoSave0")
        adv_bytes = adv_editor.bytes()
        ach_bytes = user_map["__Achievements__"]["raw"]

    stitched_raw = stitch_slot_bytes(
        boss_slot_raw,
        source_json,
        lossless_cls,
        cycle_count=cycle_count,
        difficulty=difficulty,
        max_out=max_out,
        accessory_caps=accessory_caps,
    )

    slot_specs = [
        ("__Advanced__", adv_bytes),
        ("__Achievements__", ach_bytes),
        ("AutoSave0", stitched_raw),
        ("AutoSave1", stitched_raw),
        ("AutoSave2", stitched_raw),
    ]
    new_entries = [
        {"name": n, "algorithm": 2, "flag": 1, "raw": r, "json": json.loads(r), "block": b""}
        for n, r in slot_specs
    ]
    replacements = {n: r for n, r in slot_specs}
    packed = container.encode(new_entries, replacements, compression="preserve")

    verified = container.decode(packed)
    if len(verified) != len(slot_specs):
        raise RuntimeError("Round-trip slot count mismatch")
    for (exp_n, exp_r), act in zip(slot_specs, verified):
        if act["name"] != exp_n or act["raw"] != exp_r:
            raise RuntimeError(f"Round-trip byte mismatch in slot {exp_n}")
    return packed
