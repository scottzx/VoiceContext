# A2A 任务单：OpenMinis v1.15 非 iSH 收尾与基线推进

## 任务元信息
- **任务目标**：完成已拉取的 OpenMinis `v1.15`（`1a71df0f381cefde80bf912b723de6f9831bc177`）非 iSH 部分的最终核对、原生库重建、静态装配审计、设备编译验证与上游基线推进。
- **独立 Worktree**：`.agents/worktrees/openminis-v1.15-non-ish`
- **工作分支**：`feat/openminis-v1.15-non-ish`（基于 `dev` HEAD `18ec7cb` 检出，隔离当前 `dev` 主工作区的未提交改动）
- **上游目标 SHA**：`1a71df0f381cefde80bf912b723de6f9831bc177`（`openminis/main`，Merge PR #495 `android-1.15-tailscale-fix`）
- **上一基线 SHA**：`4ef29002e88db1e20e462ec2ff46916e8a7dcb45`（v1.13）

## 背景与硬性约束
1. `bc64acf` 已通过路径映射三方合并将 `1a71df0` 的 `src/ios`、`src/shared`、`deps/rclone-mobile` 等源码合入 `Vendor/Phone/`，但因未重建原生库、未完成设备编译，[SOURCE_SNAPSHOT.json](../../Vendor/Phone/SOURCE_SNAPSHOT.json) 与 [openminis-upstream.md](./openminis-upstream.md) 仍停留在 v1.13 基线。
2. 产品已确认后续按**方案 A** 剥离 iSH 运行时（见 [remove-ish-runtime.md](./remove-ish-runtime.md)）。因此本任务 **明确跳过 iSH / AOJIT / Alpine rootfs 的更新与重建**，避免做无用功并与剥离工作冲突。
3. 严禁使用 iOS Simulator（遵循 [AGENTS.md](../../AGENTS.md)）。
4. 未获用户明确授权前，**不得安装或启动真机 App**；编译验证仅限 `generic/platform=iOS` 构建与静态审计。
5. 不得在产品分支直接执行 `git pull openminis main` 或覆盖 `Vendor/Phone/` 既有 fork 定制（DSH 远程聊天、免费转写按需下载、美食地图、小蓝主助手、会议纪要、Dev 隔离等）。

## 执行步骤

### 1. 核对 `1a71df0` 非 iSH 源码覆盖完整性
在 worktree 内对照 `4ef2900..1a71df0`（范围限定 `src/ios`、`src/apple`、`src/shared`、`deps/rclone-mobile`、`scripts` 中非 Android / 非 iSH / 非 AOJIT 文件）：
- 确认 `src/ios`（排除 `AOJITRestore/`、`iSH/`、`Views/Rootfs/AOJITSettingsView.swift`）、`src/apple`、`src/shared`、`deps/rclone-mobile` 中 v1.15 改动已完整合入 `Vendor/Phone/` 且无残留冲突标记。
- 确认以下本地定制未被回退：
  - `VOICE_AGENT_FUSION` 与 `VOICE_AGENT_DEV` 隔离门控；
  - DSH 远程聊天（`Agent/RemoteDSH`、`AIChatViewModel+DSH.swift`、`DSHChatControls.swift`）；
  - 免费转写与按需模型下载（`AppDelegate.swift`、`HardwareVoiceTranscriber.swift`、`AIChatView`）；
  - 美食地图（`yima_places` 分派与提示词）；
  - `CalendarOffload.m` 提醒回执与非法 `--due` 失败关闭；
  - `ChatStore` 保持 fork 现状，不误编译上游冲突的 `ChatStore+*` 拆分。

### 2. 重建 `Rclone.xcframework`（iphoneos arm64）
- 说明：本 worktree 已通过 APFS clone 预置主仓的 `Vendor/Phone/deps/{frameworks,include,libs,resources}`（gitignored，隔离互不影响）。若 `build/PhonePackages` 在本 worktree 尚未初始化，可先从主仓复用或去掉 `-disableAutomaticPackageResolution` 解析一次后再按 `build_device.sh` 验证。
- 基于已更新到 v1.15 的 `Vendor/Phone/deps/rclone-mobile`（Go 1.25.5 + `tailscale/wireguard-go` 出口节点修复），运行 `Vendor/Phone/deps/build_rclone_ios.sh`（确认只产出 iphoneos arm64 slice，不含 simulator slice）。
- 更新 `tools/integration/native-cache-manifest.json` 中 `Rclone.xcframework` 的指纹与重建来源说明。
- **明确不做**：不运行 `build_ish.sh`、`build_aot.sh`、`prepare_alpine_rootfs.sh`；不推进 `ishRevision`。

### 3. 工程生成、静态审计与设备编译验证
在 worktree 根目录依次执行：
```bash
python3 tools/integration/generate_project.py
python3 tools/integration/verify_fusion.py --variant development
python3 tools/integration/verify_fusion.py --variant production
bash tools/integration/build_device.sh development
bash tools/integration/build_device.sh production
```
- 若 `verify_fusion.py` 或 `generate_project.py` 因上游 v1.15 文件增删出现校验偏差，按真实状态修复，同时保留 `tools/integration/phone-source-manifest.json` 历史首次导入指纹不重算。
- 如有未编入的新增必需 Swift/ObjC 源文件或编译错误，做最小外科修复并记录。

### 4. 记录升级结论与推进基线
- 更新 `Vendor/Phone/SOURCE_SNAPSHOT.json`：
  - 将 `upstreamBaseRevision` 推进为 `1a71df0f381cefde80bf912b723de6f9831bc177`；
  - `ishRevision` 保持 `3f6384c70eefd1a370f121d3492a5f21f7767df9` 并注明“按产品架构决定跳过 iSH 升级，后续按方案 A 剥离”；
  - 更新 `upstreamIntegration` 字段指向本次记录。
- 新增 `docs/architecture/openminis-v1.15-integration.md`，并更新 [openminis-upstream.md](./openminis-upstream.md) 头部基线表，记录：目标 SHA、非 iSH 核对结果、Rclone 重建日志与指纹、冲突/修复说明、双变体编译与静态审计结果、以及验证边界（未真机运行）。

## 验收标准（Acceptance Criteria）
- [ ] `git status` 干净，所有改动提交在 `feat/openminis-v1.15-non-ish` 分支，不触碰主工作区 `dev` 的未提交文件。
- [ ] `Vendor/Phone/deps/frameworks/Rclone.xcframework` 已基于 v1.15 `deps/rclone-mobile` 重建且仅含 `ios-arm64` slice；`native-cache-manifest.json` 已同步更新。
- [ ] 未触发 `deps/ish` / `libish*.a` / `libish_aot.a` / `alpine-rootfs.zip` 重建，`SOURCE_SNAPSHOT.json` 如实标注 iSH 跳过。
- [ ] `python3 tools/integration/generate_project.py` 成功无报错。
- [ ] `bash tools/integration/build_device.sh development` 与 `bash tools/integration/build_device.sh production` 均成功通过（含自动执行的 `verify_fusion.py --products` 产物审计）。
- [ ] 现有宿主集成回归脚本（至少运行 `test_agent_runtime_policy`、`test_dsh_protocol`、`test_dsh_cache_policy`、`test_meeting_apple_native`、`test_yima_items`）无退化。
- [ ] `SOURCE_SNAPSHOT.json`、`docs/architecture/openminis-upstream.md`、`docs/architecture/openminis-v1.15-integration.md` 已更新并随代码提交。
- [ ] 全程未使用 iOS Simulator，未安装或运行真机 App。
