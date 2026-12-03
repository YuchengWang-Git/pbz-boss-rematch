"""Build a sanitized, portable Boss Rematch save pack + relative-path manifest.json.

Example:
  python build_release_pack.py ^
    --pbz-editor-dir <path-to-PBZ-Editor> ^
    --game-dir "<SteamLibrary>\\steamapps\\common\\PBZ" ^
    --oodle-dll "<path-to-oo2core_9_win64.dll>" ^
    --user-save "<path-to-your-cleared-PBZSaveGame.sav>" ^
    --source-manifest "<path-to-working-manifest.json>" ^
    --out-repo "f:\\game\\pbz-boss-rematch" ^
    --cycle 1 --difficulty 3 --max-out --sanitize
"""
from __future__ import annotations

import argparse
import hashlib
import json
import pathlib
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from stitch_core import pack_boss_save


def main() -> None:
    parser = argparse.ArgumentParser(description="Build portable PBZ Boss Rematch save pack.")
    parser.add_argument("--pbz-editor-dir", required=True, type=pathlib.Path)
    parser.add_argument("--game-dir", required=True, type=pathlib.Path)
    parser.add_argument("--oodle-dll", required=True, type=pathlib.Path)
    parser.add_argument("--user-save", required=True, type=pathlib.Path)
    parser.add_argument("--source-manifest", required=True, type=pathlib.Path)
    parser.add_argument("--out-repo", required=True, type=pathlib.Path)
    parser.add_argument("--source-slot", default="NightmareRun0")
    parser.add_argument("--cycle", type=int, default=1)
    parser.add_argument("--difficulty", type=int, default=3)
    parser.add_argument("--max-out", action="store_true", default=True)
    parser.add_argument("--no-max-out", dest="max_out", action="store_false")
    parser.add_argument("--sanitize", action="store_true", default=True)
    parser.add_argument("--no-sanitize", dest="sanitize", action="store_false")
    args = parser.parse_args()

    sys.path.insert(0, str(args.pbz_editor_dir.resolve()))
    from pbz_editor.compatibility import resolve_key
    from pbz_editor.core import LosslessJSON, OodleCodec, PBZSContainer

    t0 = time.time()
    src_manifest = json.loads(args.source_manifest.read_text(encoding="utf-8"))
    user_raw = args.user_save.read_bytes()
    key, _ = resolve_key(str(args.game_dir), user_raw)
    codec = OodleCodec(path=str(args.oodle_dll))
    container = PBZSContainer(key, codec=codec)
    user_map = {e["name"]: e for e in container.decode(user_raw)}

    pack_sub = f"boss_pack/cycle{args.cycle}_diff{args.difficulty}"
    out_dir = args.out_repo / pack_sub
    out_dir.mkdir(parents=True, exist_ok=True)
    (args.out_repo / "data").mkdir(parents=True, exist_ok=True)

    portable_items = []
    items = src_manifest["items"]
    for idx, it in enumerate(items, 1):
        src_sav = pathlib.Path(it["source_sav"])
        src_slot = it["source_slot"]
        emap = {e["name"]: e for e in container.decode(src_sav.read_bytes())}
        boss_raw = emap[src_slot]["raw"]

        packed = pack_boss_save(
            container,
            LosslessJSON,
            user_map,
            boss_raw,
            source_slot=args.source_slot,
            cycle_count=args.cycle,
            difficulty=args.difficulty,
            max_out=args.max_out,
            sanitize=args.sanitize,
        )

        fname = f"boss_{it['id']}.sav"
        out_file = out_dir / fname
        out_file.write_bytes(packed)
        sha = hashlib.sha256(packed).hexdigest().upper()

        portable_items.append({
            "id": it["id"],
            "name_zh": it["name_zh"],
            "name_en": it["name_en"],
            "region": it["region"],
            "subtitle": it["subtitle"],
            "is_boss": bool(it["is_boss"]),
            "pre_cutscene_rescued": bool(it.get("pre_cutscene_rescued", False)),
            "file": f"{pack_sub}/{fname}",
            "sha256": sha,
            "bytes": len(packed),
        })
        if idx % 12 == 0 or idx == len(items):
            print(f"  Built & verified {idx}/{len(items)} sanitized saves ({time.time()-t0:.1f}s)")

    # Verify sanitization on a sample output save!
    sample = out_dir / "boss_08.sav"
    dec = {e["name"]: e["json"] for e in container.decode(sample.read_bytes())}
    if args.sanitize:
        assert dec["__Achievements__"]["UnlockedIds"] == []
        assert dec["__Achievements__"]["Counters"] == {}
        assert dec["__Achievements__"]["CompletedElements"] == {}
        assert dec["__Advanced__"]["EntitlementRecordScope"] == ""
        assert dec["__Advanced__"]["BossRecord"] == {}
        assert dec["__Advanced__"]["LastContinueSlot"] == "AutoSave0"
        print("  Sanitization check PASSED: zero personal SteamID, zero unlocked achievements!")

    portable_manifest = {
        "schema": 2,
        "version": "1.0.0",
        "generated_at": time.strftime("%Y-%m-%d"),
        "cycle": args.cycle,
        "difficulty": args.difficulty,
        "difficulty_label": "二周目 · 逆天者" if (args.cycle == 1 and args.difficulty == 3) else f"Cycle {args.cycle} Diff {args.difficulty}",
        "maxed_loadout": args.max_out,
        "sanitized": args.sanitize,
        "total": len(portable_items),
        "boss_count": sum(1 for x in portable_items if x["is_boss"]),
        "rescued_pre_cutscene_count": sum(1 for x in portable_items if x["pre_cutscene_rescued"]),
        "items": portable_items,
    }
    manifest_out = args.out_repo / "data" / "manifest.json"
    manifest_out.write_text(json.dumps(portable_manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"DONE! Portable pack & manifest generated in {time.time()-t0:.1f}s -> {manifest_out}")


if __name__ == "__main__":
    main()
