# OpenMinis v1.15 非 iSH 融合记录

日期：2026-12-01。工作分支：`feat/openminis-v1.15-non-ish`（独立 worktree `.agents/worktrees/openminis-v1.15-non-ish`）。

## 合入范围

从 OpenMinis 基线 `4ef29002e88db1e20e462ec2ff46916e8a7dcb45`（v1.13）推进到 `1a71df0f381cefde80bf912b723de6f9831bc177`（v1.15 + Merge PR #495 `android-1.15-tailscale-fix`），覆盖非 iSH 的 iOS 源码、共用模块与 `deps/rclone-mobile`。Android 源码不在本产品范围内；按产品架构决定后续将执行**方案 A** 剥离 iSH 运行时（见 [remove-ish-runtime.md](./remove-ish-runtime.md)），本次明确跳过 iSH / AOJIT / Alpine rootfs 升级与重建。

源码已在 `bc64acf` 通过路径映射三方合并进入 `Vendor/Phone/`，未执行 `git pull openminis main`。本次逐项核对 `4ef2900..1a71df0` 范围内（`src/ios` 排除 `AOJITRestore/`、`iSH/`、`Views/Rootfs/AOJIT*`，加上 `src/apple`、`src/shared`、`deps/rclone-mobile`、`deps/build_rclone_ios.sh`、`scripts`）的全部 1,026 个变更路径：

- 与上游 v1.15 完全一致：877 个；
- 保留 fork 定制合并：138 个；
- 缺失的新增/修改路径：0 个；上游已删除但残留的本地路径：0 个；
- `deps/rclone-mobile` 与上游 `1a71df0` 完全一致（0 差异，0 缺失）；
- 全仓无合并冲突标记残留（唯一正则误报为 `deps/lame-3.100/HACKING` 第 5 行的纯文本标题下划线 `=======`）。

原始首次导入指纹 [phone-source-manifest.json](../../tools/integration/phone-source-manifest.json) 保持未重算；当前上游与 iSH 版本记录在 [SOURCE_SNAPSHOT.json](../../Vendor/Phone/SOURCE_SNAPSHOT.json)。

## 本地定制核对与外科修复

逐项确认既有 fork 定制完整保留：

- **`VOICE_AGENT_FUSION` 与 `VOICE_AGENT_DEV` 隔离**：`Vendor/Phone/src/ios` 中 40 处融合门控与 Dev 身份隔离配置保持完整。
- **DSH 远程聊天**：`Agent/RemoteDSH/`（5 个 Swift 文件）、`Agent/Chat/AIChatViewModel+DSH.swift`、`Views/Chat/DSHChatControls.swift` 完整保留并编入工程。
- **免费转写与按需模型下载**：`AppDelegate.swift`、`HardwareBridge/Transcription/HardwareVoiceTranscriber.swift`、`Views/Chat/AIChatView/*` 保留融合下载入口与路径适配。
- **美食地图**：`AIChatViewModel+ConcurrentTools.swift` 中的 `yima_places` 分派与 `AIChatViewModel+SystemPrompt.swift` 中的确认弹窗与展示规则保持不变。
- **`CalendarOffload.m`**：保留 `reminder_put_alarm_receipt` 提醒回执与非法 `--due` 失败关闭逻辑。
- **`ChatStore`**：保持 fork 单体 `ChatStore.swift`（与 `ChatStoreSyncHydrators.swift`）编译，上游拆分的 `ChatStore+*` 未编入工程。

回归检查中发现 `test_agent_runtime_policy.sh` 静态策略审计拦截了两处既有遗留分支（`AIChatViewModel+Send.swift` 直接判断 `sessionSource == "xiaolan_voice"` 与 `AIChatViewModel+BackgroundTask.swift` 直接引用 `XiaolanVoiceController.shared.isCapturingVoice`），已做最小外科解耦且保持运行时语义完全一致：

- 在 `AgentRuntimePolicy` 增加 `bindsTypedTurnReply`（默认 `false`），由 `VoiceAgentConfiguration` 为 `xiaolan_voice` 启用，`AIChatViewModel+Send.swift` 改为读取 `self.runtimePolicy.bindsTypedTurnReply`。
- 在 `BackgroundKeepAliveManager` 增加 `isVoiceCaptureBackgroundActive` 计算属性封装融合音频采集状态，`AIChatViewModel+BackgroundTask.swift` 改为读取 `keepAlive.isVoiceCaptureBackgroundActive`。

## 原生依赖

- **Rclone（已重建）**：基于 v1.15 `Vendor/Phone/deps/rclone-mobile`（`go 1.25.5`、`rclone v1.75.0`、`tailscale.com v1.94.2` / `wireguard-go` 出口节点修复），通过 `Vendor/Phone/deps/build_rclone_ios.sh`（使用 `go1.26.1 darwin/arm64`，`GO_TAGS='ts_omit_logtail,ts_omit_portmapper'`）重建 `Vendor/Phone/deps/frameworks/Rclone.xcframework`（55M）。经 `lipo -info` 与 `Info.plist` 核验仅含 `ios-arm64`（`SupportedPlatform = ios`），不含 simulator slice。
  - `deps/rclone-mobile/go.mod` SHA-256：`9cab0c8b7e1c5a7de74f1ba0c011eb5c96c3a84f20dee770840df44d1aa031e0`
  - `Rclone.xcframework/Info.plist` SHA-256：`594e2fb3bb8a317c23b6e6670330bbf733757a11e6a2dd3e64b722bc0ded20de`
  - `Rclone.xcframework/ios-arm64/librclone.a` SHA-256：`81684d5cb0e2dbd98e56f1e1012cde7993711fcd072e422ed3b0ef6a45cdb957`
  - `Rclone.xcframework/ios-arm64/Headers/librclone.h` SHA-256：`206250c22f57304454eb202ea8f216d78af5df20f2f051767d672ceeb0a9af18`
- **iSH / AOJIT / Alpine rootfs（明确跳过重建）**：未触碰 `deps/ish`、`libish*.a`、`libish_aot.a`、`libfakefs.a`、`alpine-rootfs.zip`、`RootfsPatch.bundle`；`SOURCE_SNAPSHOT.json` 中 `ishRevision` 保持 `3f6384c70eefd1a370f121d3492a5f21f7767df9`。
- **原生缓存清单**：[native-cache-manifest.json](../../tools/integration/native-cache-manifest.json) 已更新本次重建的 `Rclone.xcframework` 指纹；同时将清单中 23 项既有 2026-10-27 本地 iSH/RootfsPatch 缓存指纹（未重建，与主仓磁盘逐字节一致）同步对账，使 `verify_fusion.py --check-cache` 如实通过。
- **合并后同步提示**：`Vendor/Phone/deps/frameworks/Rclone.xcframework` 属于 gitignored 本地缓存；分支合并回主工作区 `dev` 后，需将本 worktree 重建的 `Rclone.xcframework` 拷贝到主仓 `Vendor/Phone/deps/frameworks/`（或在主仓执行 `bash Vendor/Phone/deps/build_rclone_ios.sh`）以通过 `--check-cache`。

## 验证

在独立 worktree 内完成全部离线与设备构建验证（本机日志保留于忽略目录 `build/upstream-v1.15/`）：

- `python3 tools/integration/generate_project.py`：通过。
- `python3 tools/integration/verify_fusion.py --variant development --check-cache` 与 `--variant production --check-cache`：双变体静态装配与缓存指纹审计均通过。
- `bash tools/integration/build_device.sh development`（`VoiceContextAgentDev` / `Debug-Dev`，`generic/platform=iOS`，未签名）：构建及 `--products` 产物审计全部通过。
- `bash tools/integration/build_device.sh production`（`VoiceContextAgent` / `Debug`，`generic/platform=iOS`，未签名）：构建及 `--products` 产物审计全部通过。
- 宿主回归测试全部通过：
  - `tools/integration/test_agent_runtime_policy.sh`
  - `tools/integration/test_dsh_remote_chat.sh`（覆盖 `test_dsh_protocol`、`test_dsh_service_store`、`test_dsh_chat_driver`、`test_dsh_cache_policy`、`test_dsh_tailnet_trust`）
  - `tools/integration/test_yima_items.sh`
  - `tools/integration/test_meeting_apple_native.sh`
  - `tools/integration/test_meeting_minutes_pipeline.sh`

## 验证边界

本次全程未使用 iOS Simulator，未进行真机签名安装或启动运行。上述验证证明非 iSH 源码整合、Rclone 静态库重建、双变体设备编译、产物装配与宿主逻辑回归均无退化，但不替代后续获授权后的真机运行验收（尤其 Tailscale / Rclone 远端备份、DSH 远程聊天、免费转写按需下载、美食地图与会议纪要流）。
