# 进阶自缝指南 (`stitcher/`)

如果你希望：
- 生成 **三周目 ~ 六周目**（`--cycle 2` ~ `--cycle 5`）或 **一周目**（`--cycle 0`）Boss 存档包；
- 或者用**你自己的毕业通关存档**（保留你自己的配装与等级，可加 `--no-max-out` 关闭自动满级）重新缝合；
- 或者在游戏大版本更新后重新生成存档包；

可以按以下步骤运行本目录下的 Python 工具链。

## 1. 环境准备

1. **Python 3.10+** 并安装 `cryptography`：
   ```bash
   pip install cryptography
   ```
2. **开源 PBZS v3 容器解析库**（MIT 协议）：
   ```bash
   git clone --depth 1 https://github.com/qry6868/PBZ-Editor
   ```
3. **本机 Oodle 解码/压缩库**：指向你电脑上已安装的其他正版游戏目录中自带的 `oo2core_*_win64.dll`（本仓库不提供任何闭源 DLL）。
4. **本地已安装的《影之刃零》游戏目录**：包含 `platform/steam/PBZ.exe`（仅用于本地只读提取并验签存档密钥，绝不修改游戏文件）。
5. **你自己的通关存档**（`PBZSaveGame.sav` 的备份副本）以及 **社区全 Boss 存档目录**。

## 2. 批量构建命令示例

生成 **三周目 · 逆天者（`--cycle 2 --difficulty 3`）**、全满级、脱敏防跳成就的完整存档包：

```bash
python stitcher/build_release_pack.py ^
  --pbz-editor-dir "path/to/PBZ-Editor" ^
  --game-dir "F:\SteamLibrary\steamapps\common\PBZ" ^
  --oodle-dll "path/to/oo2core_9_win64.dll" ^
  --user-save "path/to/your_backup/PBZSaveGame.sav" ^
  --source-manifest "path/to/source_manifest.json" ^
  --out-repo "." ^
  --source-slot "NightmareRun0" ^
  --cycle 2 ^
  --difficulty 3 ^
  --max-out ^
  --sanitize
```

### 参数说明
- `--cycle`：`0`=一周目，`1`=二周目，`2`=三周目 … `5`=六周目。
- `--difficulty`：`3`=逆天者（推荐，最高战斗 AI 且无删档机制）。
- `--max-out` / `--no-max-out`：是否将所有武器、影之武装升至 30 级并铸魂，所有药品升至 6 级，所有饰品按官方上限升满（默认开启）。
- `--sanitize` / `--no-sanitize`：是否清空 `__Achievements__` 并脱敏 `__Advanced__` 中的个人 SteamID 与记录（分享给他人时务必开启；仅自己使用可加 `--no-sanitize`）。

## 3. 缝合原理（安全边界）

`stitch_core.py` 使用 `LosslessJSON` 进行精准局部字段替换：
- **100% 保留（来自 Boss 前世界壳子）**：`EventPipeline`、`LevelActorManager`、`AISystem`、`Narrative`、`BellManager`、`MapSubsystem`、`BossRecord`、`ShopSystem`，以及 `InventoryInfos` 中所有剧情道具与钥匙（`I_*`、`K_*`、`T_*`、`AC_*` 等）。
- **精准移植（来自毕业存档）**：`MainWeaponInfos`、`MainWeapons`、`ShaChiWeaponInfo`、`ShaqiWeapons`、`AccessoryInfos`、`AccessoryIDs`、`MedicineInfos`、`TopMedicine`/`BottomMedicine`、`AbilityNode_RenewalHun`、`Player` 基础资源、黑石（`Item_001`）、杀气琥珀（`Item_002`）、全部大中小记忆之花（`F_*`/`FA_*`/`FS_*`）、强化/重置材料与外观配置。
- 每次封包后自动执行一次**完整解密 + 解压双向校验**，确保 100% 逐字节一致才写入磁盘。
