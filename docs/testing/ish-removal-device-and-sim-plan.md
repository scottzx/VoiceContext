# 无 iSH 版本模拟器与真机测试组织方案

更新日期：2026-12-01。

---

## 一、全局单模拟器约束（防多分支/多子代理内存爆炸）

为避免多个 git branch / worktree / A2A 子代理并行启动多台 iOS 模拟器导致本机内存耗尽，所有模拟器操作**必须**通过宿主级互斥护栏执行：

- **互斥锁脚本**：[sim_guard.sh](../../tools/integration/sim_guard.sh)
  - 使用跨 worktree / 跨分支共享的宿主原子锁 `/tmp/voice_type_ios_simulator.lock`（含 PID 死锁自动回收与排队等待）。
  - 固定复用单台模拟器（优先本机既有 `TriRecorder-Test` `B1DFA8B6-3B7B-4F0E-BFA6-169B0DADF8FC`，绝不自动新建额外模拟器）。
  - 启动前强制检查 `xcrun simctl list devices booted -j`，若发现其他已启动模拟器会自动关停并断言 `booted count <= 1`。
  - 命令结束后默认自动执行 `xcrun simctl shutdown`，释放宿主机内存。
- **一键模拟器冒烟测试入口**：[test_simulator.sh](../../tools/integration/test_simulator.sh)
  ```bash
  bash tools/integration/test_simulator.sh              # 默认执行主融合应用 VoiceContextAgentDev 零 iSH 冒烟
  bash tools/integration/test_simulator.sh --keep-booted # 如需人工在模拟器窗口继续点击，结束后手动 shutdown
  ```
  - 自动以 `generate_project.py --simulator` 生成支持 `iphonesimulator` 的工程（测试结束 `trap` 自动还原默认 `iphoneos` 工程），使用 ad-hoc 签名绑定 Dev entitlements，构建并安装 `YiJie.speech-note.dev`，启动验证 8 秒存活无崩溃、日志无 `Fatal error` / `ISHKernel` / `alpine-rootfs`，校验 `.app` 内零 iSH 产物，并输出启动截屏至 `build/sim-test/voicecontextagent-launch.png`。
  - 说明：`FFmpeg` 与 `Rclone` 为 `ios-arm64` 真机库，在 `#if TARGET_OS_SIMULATOR` / `#if targetEnvironment(simulator)` 下自动降级为提示桩；真机编译仍链接完整真机库。

### 2026-12-01 单模拟器首轮实测记录
- **模拟器**：`TriRecorder-Test`（iPhone 17 Pro，iOS 26.5，`B1DFA8B6-3B7B-4F0E-BFA6-169B0DADF8FC`），全程 `booted count = 1`，测完自动关机（`booted count = 0`）。
- **结果**：**PASS**
  - `VoiceContextAgentDev`（`YiJie.speech-note.dev`）零 iSH 模拟器编译通过（`** BUILD SUCCEEDED **`）；
  - `.app` 内零 `alpine-rootfs.zip` / `RootfsPatch.bundle` / `default_mount` / `AOJITRestore` / `libvdso.so.elf`；
  - 冷启动存活（PID `52488`，8s 稳定运行无崩溃，内存占用 `43.2 MB`，App Group 容器与 FileProvider 正常就绪）；
  - 截屏验证首屏四 Tab（`聊天 / 记录 / 提醒 / 拓展`）与 `本机 v` 切换器正常渲染，无任何终端入口；
  - 附注：独立旧工程 `speech_note.xcodeproj` 存在既有的 `MODEL_ATTRIBUTIONS.md` 同名资源展平冲突，不影响融合主工程 `VoiceContextAgent`。

---

## 二、真机测试部署与验收清单

### 1. 当前设备状态与一键部署入口
- 2026-12-01 08:57 检查 `xcrun devicectl list devices`：
  - `scottxz`（iPhone 15 Pro，`00008130-00063D581AFA001C`）当前状态为 `unavailable`（未连线或锁屏未信任），且当前 Keychain `codesigning` 身份为 `0 valid identities found`。
- **连上真机并解锁登录钥匙串后，执行以下命令一键签名并安装隔离的 Dev 版（不触碰正式版 `YiJie.speech-note`）**：
  ```bash
  bash tools/integration/deploy_device.sh          # 签名构建并安装 YiJie.speech-note.dev
  bash tools/integration/deploy_device.sh --launch # 安装后直接启动
  ```

### 2. 真机必测验收项（无 iSH + OpenMinis v1.15 非 iSH）
1. **隔离与启动**：
   - [ ] 正式版 `一芥伙伴`（`YiJie.speech-note`）未被覆盖，数据完整保留；`一芥伙伴 Dev`（`YiJie.speech-note.dev`）冷启动无崩溃。
2. **零终端 / 零 iSH 合规界面核对**：
   - [ ] 侧边栏、聊天页右上角菜单、「拓展」页、「设置」页中**完全没有**终端入口、`Rootfs 管理`、`AOJIT 设置`、`镜像测速`；
   - [ ] 设置 → 储存管理中无 `Shell Container` / `alpine-rootfs` 分类；
   - [ ] 设置 → 环境变量文案已更新为面向远端 MCP / 工具的 `$$VARNAME` 密钥占位符；
   - [ ] 设置 → 外部文件夹挂载可正常浏览授权目录且无 Linux/iSH 文案。
3. **文件与会议纪要链路（`WorkspacePathRouter`）**：
   - [ ] 录音 → 转写 → 生成润色稿与会议纪要正常读写 `/var/minis/shared/VoiceContext/...`；
   - [ ] 行动确认项（`ActionConfirmations`）与标签筛选工作正常；
   - [ ] 独立对话中 `file_read` / `file_write` / `file_edit` / `read_image` 读写工作区与外部文件夹正常，拒绝越权路径与 `/var/minis/mcp-servers`。
4. **29 组原生能力直调（免 shell）**：
   - [ ] 小蓝语音 / 会议助手调用 `apple_native`（日历、提醒、定位、地图、天气、设备）正常且触发权限弹窗；
   - [ ] 独立会话调用 `apple_core`、`apple_personal`（HealthKit / 相册 / 闹钟 / 剪贴板）、`apple_media_sensors`（Vision OCR / `ffmpeg` 真机转码 / 音频播放）、`minis_platform`（定时任务 / 配置 / 会话）、`yima_extensions` 均无需 shell 正常执行；
   - [ ] 尝试让模型“执行 bash / 打开终端”，模型不具备 `shell_execute` 工具并引导使用原生工具或切换 DSH 远端会话。
5. **纯 Swift 原生 HTTP/SSE MCP 客户端**：
   - [ ] 设置 → MCP 新增入口仅开放 HTTP/HTTPS（无 STDIO 创建入口），旧 STDIO 条目只读提示“仅桌面端 / DSH 支持”；
   - [ ] 配置远端 HTTP / Streamable HTTP MCP（含 OAuth 或 `$$VARNAME` Header 占位符），点击「刷新工具」列表正常拉取，对话内通过 `mcp_list_tools` / `mcp_call_tool` 调用成功。
6. **DSH 远端聊天 + v1.15 Rclone / Tailscale**：
   - [ ] 顶部切换 `本机 ↔ DSH 远端` 会话正常收发消息；
   - [ ] 备份/恢复模块中 `RcloneBridge.smokeTest()`（v1.15 重建的 `Rclone.xcframework`）与远端备份目标连通正常。
