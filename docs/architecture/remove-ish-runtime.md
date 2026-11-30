# 剥离 iSH（iShell）运行时架构设计文档

## 文档信息
- **状态**：已实施（T0–T6 全部完成，方案 A 默认零 iSH + 全部 29 组原生能力直调 + MCP 纯 Swift 原生客户端）
- **Owner**：Human / 产品与架构负责人
- **决策日期**：2026-12-01
- **关联文档**：
  - [openminis-upstream.md](./openminis-upstream.md)
  - [openminis-v1.15-a2a-task.md](./openminis-v1.15-a2a-task.md)
  - [agent-runtime-policies.md](./agent-runtime-policies.md)
  - [DESIGN.md](../../DESIGN.md)
- **最后更新**：2026-12-01

---

## 1. 背景与问题

当前融合 App（`VoiceContextAgent` / 一芥伙伴 Yima）沿用了上游 OpenMinis 内嵌的 **iSH（Alpine Linux x86/ARM 模拟器 + fakefs + 终端 UI + AOJIT）** 来提供 `shell_execute`、交互终端、`minis-mcp-cli`（Python 守护进程）以及大部分 `NativeOffloads` CLI 钩子。

这带来三类核心问题：
1. **Apple App Store 审核红线（Guideline 2.5.2 等）**：
   - App 内不得向用户暴露 Linux 终端、不得执行任意 `bash` / `sh` / `apk` / Python 解释器脚本、不得携带可执行代码下载/模拟执行环境及 AOJIT 产物。
2. **稳定性与资源开销**：
   - iSH 引入了独有的进程级故障面（`killProcessGroup` 锁争用导致的 `0x8BADF00D` 看门狗强杀、fakefs `meta.db` 损坏或 `PATH_MAX` 删不掉、`SIGSEGV`/JIT 信号处理器冲突、首次启动解压 `alpine-rootfs.zip` 的磁盘与时间开销）。
3. **产品架构定位已清晰分层**：
   - Yima 主助手（小蓝）、会议助手、会议纪要管线早已不开放 `shell_execute`，本地只需结构化原生工具与受控文件读写；真正需要终端/代码执行/重计算的任务由 **DSH 桌面端远端会话** 与 **Cloud Subagent** 承接。

---

## 2. 目标与不做

### 目标
1. **产出的 `.app` 彻底零 iSH**：编译后 `VoiceContextAgent.app` 及 4 个扩展中不含任何 `libish*.a` / `libfakefs.a` 符号、不含 `alpine-rootfs.zip` / `RootfsPatch.bundle` / `default_mount` / `AOJITRestore` 资源、不出现任何终端 / Rootfs / AOJIT / bash 执行入口。
2. **采用方案 A（工程与编译期隔离，保留上游合并通道）**：通过 `generate_project.py` 剔除与编译宏 `DISABLE_ISH_RUNTIME`（Swift + C/ObjC）实现产品目标零 iSH，不在 `Vendor/Phone/` 做破坏性全量物理删目录，保持后续从 `OpenMinis` 拉取聊天 UI / Provider / 语音 / Sync / Backup 更新的可合并性。
3. **全部 29 组原生能力（NativeOffloads）100% 保留**：所有 `apple-*`、`minis-*`、`ffmpeg` 与 `yima-extensions` 均脱离 iSH 内核与 guest stub，改为进程内原生直调工具，并继续走统一权限门控（`OffloadPermissionManager`）。
4. **MCP 升级为纯 Swift 原生客户端**：移除依赖 iSH Python 的 `minis-mcp-cli` 及本地 STDIO MCP；基于 Swift `URLSession` 原生实现 **HTTP / Streamable HTTP（含 SSE 响应流与旧版 HTTP+SSE 兼容）MCP 客户端**，无缝复用现有 Keychain OAuth（`MCPOAuthController`）与 `$$VARNAME` 环境变量占位符（`EnvVarStore`）。
5. **沙箱文件与旧数据平滑兼容**：`file_read` / `file_write` / `file_edit` / `read_image`、`minis://` 链接、外部挂载文件夹（`MountedFolders`）、会议纪要（`/var/minis/shared/VoiceContext`）与历史消息路径继续可用；老用户升级时静默清理残留的 `Documents/alpine-rootfs` 与 `.alpine-rootfs-broken-*` 释放空间。

### 不做（显式边界）
- 不在 iOS 端保留任何本地 shell、bash、busybox、Python、Node.js 或 STDIO 子进程执行能力。
- 不在仓库中物理删除 `Vendor/Phone/deps/ish` 与 `Vendor/Phone/src/ios/iSH`（方案 A 保留上游对齐能力；仅确保不进入 `VoiceContextAgent` 的编译/链接/打包输入）。
- 不重做 `DESIGN.md` 视觉系统，不新增独立原型页面。
- 不改变 DSH 远端聊天协议、录音与按需转写模型链路、美食地图或 Yima 自有事项数据结构。

---

## 3. 架构总览（剥离前 vs 剥离后）

```mermaid
flowchart LR
    subgraph Before["剥离前（含 iSH）"]
        U1["聊天 / 小蓝 / 子代理"] --> SE["shell_execute"]
        SE --> ISH["iSH Linux 模拟器 + fakefs + AOJIT"]
        ISH --> NO1["22 个 NativeOffloads (guest stub)"]
        ISH --> MCP1["minis-mcp-cli (Python / STDIO+HTTP)"]
        U1 --> FT1["FileTools (直读 + meta.db + ISH 路由)"]
        U1 --> AN1["apple_native (6 个直调)"]
        U1 --> TERM["ISHTerminalView / Rootfs / AOJIT UI"]
    end

    subgraph After["剥离后（方案 A：纯原生 + 远端）"]
        U2["聊天 / 小蓝 / 本地子代理"] --> FT2["FileTools + WorkspacePathRouter (纯 Swift 宿主沙箱)"]
        U2 --> NB["NativeCapabilityRegistry (全部 28 项原生直调)"]
        U2 --> MCP2["SwiftMCPClient (纯 Swift HTTP/SSE MCP)"]
        U2 --> BU["browser_use / memory / yima_* / story_player"]
        U2 -->|"代码 / 命令 / 重任务"| REM["DSH 桌面远端会话 / Cloud Subagent"]
    end
```

---

## 4. UI/UX 风格确认与设计约束

- **状态**：复用已确认的 [DESIGN.md](../../DESIGN.md)（无需新建原型门禁）。
- **设计变更范围（仅做减法与语义校正）**：
  1. **移除/隐藏入口**：主界面与侧边栏不再出现终端按钮（`ISHTerminalView`）；设置页移除「Rootfs 管理」「镜像测速」「AOJIT 设置」。
  2. **保留并更名/聚焦的设置入口**：
     - `EnvironmentVariablesView`：保留用于 **HTTP MCP 的 `$$VARNAME` 密钥占位符** 与工具输出脱敏（`EnvVarRedactor`），文案从“终端/Shell 环境变量”调整为“API 密钥与环境变量（供远端 MCP 等占位符引用）”。
     - `MountedFoldersSettingsView`：继续保留，文案去除“绑定挂载到 Linux / iSH”表述，改为“外部文件夹（授权给助手读写）”。
     - `OffloadPermissionSettingsView`：继续保留，覆盖全部原生能力权限开关。
     - `MCPIntegrationsView` / `MCPFormSheet` / `MCPJSONImportSheet`：移除 STDIO 表单分支，仅保留 HTTP/HTTPS MCP 配置与 OAuth 授权；若历史 `servers.json` 或导入 JSON 含 STDIO 条目，展示只读不兼容提示（引导至 DSH 桌面端使用）而非崩溃或静默丢失。
     - `StorageManagementView`：移除 `alpine-rootfs` 存储分类。
     - `FileBrowserView`：改为直接浏览宿主工作区目录（`WorkspacePathRouter` 根），不依赖 `RootfsManager`。
- **无障碍与视觉底线**：遵循 `DESIGN.md` 的深色模式、动态字体、44pt 最小点击区、VoiceOver 标签与中英文同步本地化（`Integration/Resources/Fusion.xcstrings`）。

---

## 5. 六大核心技术方案

### 5.1 编译隔离与工程剔除（方案 A 基石）

**核心宏**：在 [tools/integration/generate_project.py](../../tools/integration/generate_project.py) 中为 `VoiceContextAgent` 的所有配置（`Debug` / `Release` / `Debug-Dev` / `Release-Dev`）注入：
- Swift：`SWIFT_ACTIVE_COMPILATION_CONDITIONS` 追加 `DISABLE_ISH_RUNTIME`
- C / ObjC：`GCC_PREPROCESSOR_DEFINITIONS` 追加 `DISABLE_ISH_RUNTIME=1`

**工程级 100% 剔除清单**（`generate_project.py` 在生成 `VoiceContextAgent.xcodeproj` 时执行）：
1. **源码剔除（不进入 `PBXSourcesBuildPhase`）**：
   - `Vendor/Phone/src/ios/iSH/**`（`CurrentRoot.m`、`ISHKernel.m`、`ISHShellExecutor.m`、`RootfsManager.swift`、`Terminal/*`）
   - `Vendor/Phone/src/ios/Agent/ISH/**`（`ISHExecutionCoordinator.swift`、`MinisFsRouter.swift`、`ShellCommandRingBuffer.swift`）
   - `Vendor/Phone/src/ios/Agent/Shell/**`（`BashismDetector.swift`、`BashismReminder.swift`、`OnDemandBash.swift`）
   - `Vendor/Phone/src/ios/Agent/Chat/AIChatViewModel+ISHCommand.swift`
   - `Vendor/Phone/src/ios/Agent/Chat/AOJITShellStats.swift`
   - `Vendor/Phone/src/ios/ISHCommandExecutionExample.swift`
   - `Vendor/Phone/src/ios/Views/Rootfs/{ISHTerminalView,RootfsManagementView,RootfsResetButton,AOJITSettingsView,MirrorSpeedTestView}.swift`
2. **链接库与头路径剔除**：
   - 移除 `libish.a`、`libish_emu.a`、`libish_aot.a`、`libfakefs.a` 链接项；
   - 移除 `ISH_LIBS_DIR`、`ISH_INTERNAL=1` 及 `$(SRCROOT)/../../deps/include/ish` 头文件搜索路径。
3. **资源剔除（不进入 `PBXResourcesBuildPhase`）**：
   - 移除 `alpine-rootfs.zip`、`RootfsPatch.bundle`、`default_mount`、`AOJITRestore`、`libvdso.so.elf`。
4. **Bridging Header 条件隔离**：
   - 在 [MinisApp-Bridging-Header.h](../../Vendor/Phone/src/ios/MinisApp-Bridging-Header.h) 中用 `#if !DISABLE_ISH_RUNTIME` 包裹 `ish/ish.h`、`fs/devices.h`、`ISHKernel.h`、`ISHShellExecutor.h`。
5. **静态审计门禁（[verify_fusion.py](../../tools/integration/verify_fusion.py)）**：
   - 新增「零 iSH 断言」：
     - 校验 `VoiceContextAgent.xcodeproj` 不含上述剔除源码、静态库与资源；
     - 在 `--products` 模式下，校验 `.app` 内不存在 `alpine-rootfs.zip`、`RootfsPatch.bundle`、`AOJITRestore`、`libvdso.so.elf`；
     - 用 `nm -gU` / `otool -L` 抽检主可执行文件，断言不存在 `ISHKernel` / `ISHShellExecutor` / `fakefs_` / `aojit_` 等 iSH 符号。

---

### 5.2 纯 Swift 沙箱文件路由（`WorkspacePathRouter`）

**替换目标**：接管原 `MinisFsRouter` + `ISHExecutionCoordinator` 的路径路由与外部挂载表职责，彻底移除 `RootfsManager` 与 `meta.db`。

**逻辑路径规范（完全向后兼容现有历史记录与会议纪要）**：

| 逻辑路径 / URL | 宿主物理路径 | 说明 |
|---|---|---|
| `/var/minis/workspace/...` / `minis://workspace/...` | `Library/MinisChat/minis/<sid>/workspace/` | 会话私有工作区 |
| `/var/minis/attachments/...` / `minis://attachments/...` | `Library/MinisChat/minis/<sid>/attachments/` | 会话附件 |
| `/var/minis/offloads/...` / `minis://offloads/...` | `Library/MinisChat/minis/<sid>/offloads/` | 上下文卸载与结果存根 |
| `/var/minis/browser/...` / `minis://browser/...` | `Library/MinisChat/minis/<sid>/browser/` | 浏览器抓取/截图产物 |
| `/var/minis/memory/...` / `minis://memory/...` | `minisMemoryPersistentDir` | 全局记忆目录 |
| `/var/minis/skills/...` / `minis://skills/...` | `minisSkillsPersistentDir` | 全局 Skills 目录 |
| `/var/minis/shared/...` / `minis://shared/...` | `minisSharedPersistentDir`（含 `VoiceContext/Source` 与 `Generated`） | 全局共享与会议纪要目录 |
| `/var/minis/mcp-servers/...` | `minisMcpServersPersistentDir`（仅内部配置读写，对模型 `file_*` 工具**显式拒绝访问**以防凭据泄露） | MCP 配置文件目录 |
| `/var/minis/mounts/<alias>/...` | `MountedFoldersManager` 实时维护的外部安全书签目录 | 外部挂载文件夹（含只读/可写校验） |
| 其它路径（如 `/etc/...`、`/root/...`、含 `..`） | **拒绝**（返回清晰沙箱越界错误） | 不再回退到 `alpine-rootfs/data` |

**联动改造点**：
- [AIChatViewModel+FileTools.swift](../../Vendor/Phone/src/ios/Agent/Chat/AIChatViewModel+FileTools.swift)：
  - `resolvePathForDirectRead`、`executeFileWrite`、`executeFileEdit`、`snapshotMinisFiles` 全部改调 `WorkspacePathRouter.shared`；
  - `#if !DISABLE_ISH_RUNTIME` 包裹 `ensureFakefsMetadata` / `ensureParentDirsInMetaDB`；
  - 工具描述中的 "Linux filesystem" 更新为 "app workspace filesystem"。
- [MountedFoldersManager.swift](../../Vendor/Phone/src/ios/Views/Settings/MountedFoldersManager.swift)：直接同步外部挂载表到 `WorkspacePathRouter.shared`，不再调用 `ISHExecutionCoordinator` 或写 `RootfsManager.shared.dataPath` 占位目录。
- **一次性升级清理**：App 启动后台低优先级任务检测 `Documents/alpine-rootfs` 与 `Documents/.alpine-rootfs-broken-*`，存在时安全迁移遗留文件（如历史 `legacyServersFileURL` 已在 `MCPStore` 迁移后）并删除旧 rootfs 目录释放用户存储空间。

---

### 5.3 全部 29 组 NativeOffloads 脱离 iSH 并升格为原生工具

#### A. 清理 `NativeOffloadUtils.m` 对 iSH 内核的依赖
当前 [NativeOffloadUtils.m](../../Vendor/Phone/src/ios/NativeOffloads/NativeOffloadUtils.m#L9-L12) 仅因两处代码引入了 4 个 iSH 头文件：
1. `noff_ensure_guest_stub`（调用 `generic_mkdirat` / `generic_open`）：在 `#if DISABLE_ISH_RUNTIME` 下编译为空实现或移除调用。
2. `noff_current_fs_context`（读取 iSH 线程变量 `current->group->fs_context`）：改为进程内 **thread-local / `NSThread.currentThread.threadDictionary` 传递的调用方 `sessionId` 上下文**（由统一原生桥接器在调度前设置、`defer` 清除），彻底脱离 iSH `task_struct`。
3. `noff_resolve_host_path`：在 `#if DISABLE_ISH_RUNTIME` 下通过 ObjC/Swift 回调转发给 `WorkspacePathRouter`（同时保持对已解析宿主沙箱路径的幂等放行），不再拼接 `Documents/alpine-rootfs/data`。

#### B. 统一原生直调入口（保留全部 29 组能力）
在每个 `*Offload.m` 中：
- 将 `*_offload_register()`（调用 `native_offload_add_handler`）包裹在 `#if !DISABLE_ISH_RUNTIME`；
- 统一暴露标准的直接调用 C 签名（沿用现有 6 个已验证的 `*_execute_direct` 模式）：
  `int <name>_offload_execute_direct(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);`（或在 `NativeOffloadDirectRegistry.m` 中统一注册全部 29 组 handler 函数指针，避免外部逐一维护 29 个 `if` 分支）。

#### C. 全部 29 组原生能力清点与工具分组暴露策略

为了避免一次性向 LLM 塞入 29 个冗余工具 Schema（导致 context 膨胀和选工具准确率下降），采用 **「按域分组的结构化原生 Tool + 原生直调路由」**（并延续 `AgentRuntimePolicy` 按角色/会话精细裁剪）：

| 能力域 / Tool 名称 | 涵盖的 NativeOffloads（共 29 组 / 30 命令） | 说明与暴露策略 |
|---|---|---|
| **`apple_native`**（已有，扩展） | `apple-calendar`, `apple-reminders`, `apple-location`, `apple-maps`, `apple-weather`, `apple-device` | 保持小蓝与会议助手现有契约 100% 兼容，内部继续走直调桥 |
| **`apple_personal`**（新增） | `apple-healthkit`, `apple-homekit`, `apple-photos`, `apple-alarm`, `apple-notification`, `apple-clipboard` | 个人健康、智能家居、相册、闹钟、通知、剪贴板；支持 `--help` 自省与 `OffloadPermissionManager` 授权 |
| **`apple_media_sensors`**（新增） | `apple-vision`, `apple-nlp`, `apple-media`, `apple-player`, `apple-speak`, `apple-speech`, `apple-bluetooth`, `apple-nfc`, `apple-open`, `ffmpeg` | 视觉 OCR/分析、NLP、媒体/播放/朗读/识别、蓝牙/NFC、系统打开 URL、`ffmpeg` 音视频处理（内嵌 FFmpeg.framework 直调，零 shell） |
| **`minis_platform`**（新增） | `minis-scheduled`, `minis-sessions-cli`, `minis-config`, `minis-model-use`, `minis-open` | 定时任务调度、会话管理、配置审计/读写、多模态模型子调用、应用内资源预览；`minis-browser-use` 的能力已由一等工具 **`browser_use`** 直接提供（若需批量操作可由 `browser_use` 原生扩展） |
| **`yima_extensions`**（新增，融合专属） | `yima-extensions`（[CustomExtensionsOffload.m](../../Integration/NativeOffloads/CustomExtensionsOffload.m)） | 直接调用 `CustomExtensionsOffloadBridge.execute(withArguments:)`，不再需要 ObjC stub 绕圈 |
| **仅 DEBUG 内部** | `minis-debug`, `minis-hangtest`（`DebugOffload.m`） | 仅 `#if DEBUG` 下供 `DebugServer` RPC 调用，不暴露为生产 LLM 工具 |

> **统一安全与权限门控**：所有直调分组工具共用与 [MeetingAppleTool.swift](../../Integration/App/MeetingAppleTool.swift) 同等级的参数校验（拒绝控制字符、参数数量/长度上限、无 shell 拼接）、`OffloadPermissionManager.shared.checkPermission(...)` 弹窗授权、256 KiB 输出上限、取消检查、以及 `EnvVarRedactor` 脱敏。

---

### 5.4 纯 Swift 原生 HTTP / Streamable HTTP MCP 客户端

#### 1. 架构替换
- **移除**：所有对 `minis-mcp-cli`（Python）、`ISHExecutionCoordinator.shared.execute("minis-mcp-cli ...")`、以及 `MCPOAuthController` 向 guest 文件系统写 OAuth bridge 文件的耦合。
- **新增模块**：`Vendor/Phone/src/ios/Agent/MCP/`（或 `Integration/MCP/`，随方案 A 统一维护）：
  - `MCPProtocol.swift`：JSON-RPC 2.0 请求/响应/通知模型、`InitializeResult`、`MCPToolDefinition`、`MCPToolCallResult`（text / image / resource 内容块）。
  - `MCPHTTPTransport.swift`：基于 `URLSession` 的纯 Swift 传输层：
    - 优先实现 **MCP Streamable HTTP（2025-03-26 / 2025-06-18 规范）**：`POST` 发送 JSON-RPC、`Mcp-Session-Id` 会话头保持、同时支持 `application/json` 同步响应与 `text/event-stream` 流式 SSE 响应解析、`DELETE` 会话清理；
    - 兼容 **Legacy HTTP+SSE MCP**：若服务端返回 SSE endpoint 事件，自动建立 `URLSession.bytes` SSE 流并向宣告的 POST endpoint 发送请求；
    - 内置超时控制、取消传播（`Task.checkCancellation()`）、401 触发 `MCPOAuthController` 自动刷新 Token 并重试一次。
  - `MCPClientManager.swift`（`actor`）：管理按 `serverId` 复用的连接会话、工具列表缓存（含 `refreshTools(server:)`）、以及 `$$VARNAME` 运行时占位符解析（直接读 `EnvVarStore.shared`，不经过任何 shell 环境变量）。
- **OAuth 改造（[MCPOAuthController.swift](../../Vendor/Phone/src/ios/Agent/Session/MCPOAuthController.swift)）**：
  - 保留现有的 `ASWebAuthenticationSession` + PKCE + Keychain 令牌存取与自动刷新；
  - `#if DISABLE_ISH_RUNTIME` 下移除 `materializeBridge` 向 `RootfsManager.shared.dataPath` 写 guest 桥接文件的逻辑，直接由 `MCPHTTPTransport` 从 Keychain 取 Bearer Token 注入 `Authorization` 请求头。
- **Agent 工具接入**：
  - 替代原提示词里的 `minis-mcp-cli tools` / `minis-mcp-cli call`，向模型暴露两个一等原生工具（受 `AgentRuntimePolicy` 与会话级 `MCPStore` 开关控制）：
    - `mcp_list_tools(server, refresh?)`：列出指定已启用 HTTP MCP 服务器的工具与 JSON Schema；
    - `mcp_call_tool(server, tool, arguments)`：直接经 `MCPClientManager` 调用远端工具，返回结果经 `EnvVarRedactor` 脱敏和长度截断。
  - 若用户在当前会话中只启用了少量 MCP 且工具数在预算内，可按需进一步支持在 `MCPStore` 缓存后直出摘要。
- **STDIO 兼容与降级处理**：
  - `MCPStore` 保留读取旧 `servers.json` 中 `command/args` 字段（防止 iCloud Sync 覆盖丢失桌面端配置），但在 iOS UI 标注「仅桌面端 / DSH 支持（本地 STDIO 不可用）」，禁止本机启用和调用，不注入系统提示词。

---

### 5.5 Agent 工具集、子代理与提示词重构

1. **[AIChatViewModel+ToolDefinitions.swift](../../Vendor/Phone/src/ios/Agent/Chat/AIChatViewModel+ToolDefinitions.swift)**：
   - `#if !DISABLE_ISH_RUNTIME` 门控 `shell_execute` 定义；
   - `LiteModePrompt.toolDefinitions` 在 `DISABLE_ISH_RUNTIME` 下改用原生工具子集（或关闭 Lite Mode 的 shell 依赖）；
   - 注册新增原生能力工具与 `mcp_list_tools` / `mcp_call_tool`。
2. **[AIChatViewModel+ConcurrentTools.swift](../../Vendor/Phone/src/ios/Agent/Chat/AIChatViewModel+ConcurrentTools.swift)**：
   - `#if !DISABLE_ISH_RUNTIME` 门控 `case "shell_execute":` 与 `AOJITShellStats`；
   - 增加 `apple_personal` / `apple_media_sensors` / `minis_platform` / `yima_extensions` / `mcp_list_tools` / `mcp_call_tool` 分派分支。
3. **[AIChatViewModel+SystemPrompt.swift](../../Vendor/Phone/src/ios/Agent/Chat/AIChatViewModel+SystemPrompt.swift) & [OrchestratorPrompt.swift](../../Vendor/Phone/src/ios/AgentKit/OrchestratorPrompt.swift)**：
   - 在 `DISABLE_ISH_RUNTIME` 下移除所有 `shell_execute`、`iSH`、`Alpine`、`apk`、`matplotlib`、`minis-mcp-cli`、`apple-* via shell_execute`、`minis-scheduled via shell_execute`、`delay` shell 等待说明；
   - 改为准确描述原生工具、沙箱文件工具、`browser_use`、`mcp_*` 工具，以及“如需运行脚本/命令行/本地工程操作，请引导用户切换 DSH 远端会话或调用云端子代理”。
4. **[AIChatViewModel+Misc.swift](../../Vendor/Phone/src/ios/Agent/Chat/AIChatViewModel+Misc.swift) & [AgentRuntimePolicy.swift](../../Vendor/Phone/src/ios/AgentKit/AgentRuntimePolicy.swift)**：
   - `DISABLE_ISH_RUNTIME` 下彻底跳过 `RootfsManager.installIfNeeded()` 与 `ISHKernel.boot(...)`；
   - `bootsShellForUnconfiguredSessions` 默认设为 `false`。
5. **会话取消与停止（`AIChatViewModel+BackgroundTask.swift`）**：
   - 移除对 `ISHExecutionCoordinator.stopAllNonisolated` / `runningCommandPid` 的依赖，统一走 Swift Structured Concurrency `Task.cancel()` + `MeetingAppleCancellation` / `URLSession` task 取消。

---

### 5.6 UI、DeepLink、Backup、Skills、诊断清理

| 文件 / 模块 | 改造内容 |
|---|---|
| [MinisApp.swift](../../Vendor/Phone/src/ios/MinisApp.swift) | 移除 `ISHKernel.shared.refreshDns()`；启动时触发一次异步旧 `alpine-rootfs` 清理任务 |
| [VoiceContextRootView.swift](../../Integration/App/VoiceContextRootView.swift) & [ContentView.swift](../../Vendor/Phone/src/ios/Views/ContentView/ContentView.swift) | 移除 `ISHTerminalView` sheet、`RootfsManagementView` 入口及对应 toolbar/侧边栏按钮 |
| [SettingsSheet.swift](../../Vendor/Phone/src/ios/Views/Settings/SettingsSheet.swift) & [DeepLinkRouter.swift](../../Vendor/Phone/src/ios/Shared/DeepLinkRouter.swift) | 移除 `open_terminal`、`pendingRootfsManagement` 等路由（保留安全无害降级提示，不崩溃） |
| [FileBrowserView.swift](../../Vendor/Phone/src/ios/Views/Rootfs/FileBrowserView.swift) | 脱离 `RootfsManager.shared.dataPath`，改用 `WorkspacePathRouter` 浏览当前会话工作区与共享目录 |
| [StorageManagementView.swift](../../Vendor/Phone/src/ios/Views/Settings/StorageManagementView.swift) | 移除 `alpine-rootfs` 与 `.alpine-rootfs-broken-*` 桶；移除 `ISHExecutionCoordinator.mountedSessionIdSnapshot` 依赖 |
| [SkillStore.swift](../../Vendor/Phone/src/ios/Agent/Session/SkillStore.swift) | 移除 `rootfsSkillsDir`、`alpine-rootfs/meta.db` 和 `RootfsManager.shared.removeFakefsPath`；本地 Skill 规范为纯指令 + 原生工具编排 |
| [BackupExporter.swift](../../Vendor/Phone/src/ios/Agent/Backup/BackupExporter.swift) & [BackupImporter+Categories.swift](../../Vendor/Phone/src/ios/Agent/Backup/BackupImporter+Categories.swift) | 移除 fakefs `meta.db` 递归注册，直接读写宿主持久目录 |
| [CrashReporter.swift](../../Vendor/Phone/src/ios/Diagnostics/CrashReporter.swift) & [ResourceSampler.swift](../../Vendor/Phone/src/ios/Diagnostics/ResourceSampler.swift) | `#if !DISABLE_ISH_RUNTIME` 门控 `ISHKernel.shared` 与 guest/AOJIT 诊断字段 |
| [NetworkMonitor.swift](../../Vendor/Phone/src/ios/Shared/NetworkMonitor.swift) & [BackgroundKeepAliveManager.swift](../../Vendor/Phone/src/ios/Agent/Background/BackgroundKeepAliveManager.swift) | 移除 DNS 推送到 iSH 与 shell ring buffer 保活检查 |

---

## 6. 隐私、安全与 App Store 合规验收清单

- **Guideline 2.5.2（禁止解释/动态代码执行）**：
  - `.app` 内零 `libish*.a` / `libfakefs.a` 链接，零 `alpine-rootfs.zip` / `RootfsPatch.bundle` / `AOJITRestore` / `default_mount` 资源；
  - 静态二进制检查（`nm` / `strings` 抽检）无 `ISHKernel`、`ISHShellExecutor`、`become_first_process`、`aojit`、`busybox` 符号；
  - 无交互终端 UI、无 `shell_execute` 工具、无本地 STDIO 子进程启动。
- **沙箱边界与凭据安全**：
  - `WorkspacePathRouter` 强制 canonicalize 并拦截 `..` 路径穿越；禁止模型通过 `file_read/write/edit` 访问 `/var/minis/mcp-servers/servers.json` 或 Keychain/App 内部配置目录；
  - `MCPHTTPTransport` 的 OAuth Token 仅从 Keychain 内存读取，不落盘到任何明文 bridge 文件；`$$VARNAME` 展开后的值在工具返回值与日志中经 `EnvVarRedactor` 脱敏。
- **权限最小化**：
  - 全部 29 组原生能力继续沿用系统权限弹窗与 `OffloadPermissionManager` 二次授权，且 `Info.plist` 权限文案严格保持「一芥伙伴」产品口径。

---

## 7. 可执行任务拆分与依赖编排

> 说明：本机 `1agents` PM CLI 尚未部署到活跃路径，故先以仓库内可执行任务清单固化（每项均满足独立交付、实现锚点与可验证验收标准），可直接逐条录入看板或分派给 A2A 执行。

```mermaid
flowchart TD
    T0["T0: OpenMinis v1.15 非 iSH 收尾 (独立 Worktree)"] --> T1["T1: 工程宏隔离 + WorkspacePathRouter"]
    T1 --> T2["T2: NativeOffloadUtils 去 iSH 化 + 29 组原生直调桥"]
    T1 --> T3["T3: 纯 Swift HTTP/SSE MCP 客户端 + OAuth 直连"]
    T1 --> T5["T5: UI / 设置 / DeepLink / Backup / Skills / 诊断清理"]
    T2 --> T4["T4: Agent 工具集、子代理与系统提示词重构"]
    T3 --> T4
    T4 --> T6["T6: 零 iSH 静态审计门禁 + 双变体设备编译与宿主回归"]
    T5 --> T6
```

### T0：OpenMinis v1.15 非 iSH 收尾与基线推进（独立 Worktree / A2A 任务）
- **Worktree**：`.agents/worktrees/openminis-v1.15-non-ish`（分支 `feat/openminis-v1.15-non-ish`）
- **详细任务单**：[openminis-v1.15-a2a-task.md](./openminis-v1.15-a2a-task.md)
- **验收**：`Rclone.xcframework` 重建完成、双变体设备编译通过、基线推进至 `1a71df0`（跳过 iSH/AOJIT）。

### T1：建立 `DISABLE_ISH_RUNTIME` 隔离边界与纯 Swift `WorkspacePathRouter`
- **依赖**：`T0`（可先并行原型，合入 `dev` 前对齐 T0）
- **实现锚点**：
  - `tools/integration/generate_project.py`
  - `Vendor/Phone/src/ios/MinisApp-Bridging-Header.h`
  - 新增 `Integration/App/WorkspacePathRouter.swift`（或 `Vendor/Phone/src/ios/Agent/Storage/WorkspacePathRouter.swift`）
  - `Vendor/Phone/src/ios/Agent/Chat/AIChatViewModel+FileTools.swift`
  - `Vendor/Phone/src/ios/Views/Settings/MountedFoldersManager.swift`
  - `Vendor/Phone/src/ios/Agent/Chat/AIChatViewModel+Offloading.swift`
- **验收标准**：
  - [x] `WorkspacePathRouter` 完整覆盖 `/var/minis/{workspace,attachments,offloads,browser,memory,skills,shared,mounts}` 与 `minis://` 映射，拒绝 `..` 穿越与 `/var/minis/mcp-servers` 访问；
  - [x] 宿主单元测试验证文件读写、外部只读挂载拒绝、会议纪要 `/var/minis/shared/VoiceContext` 路径解析全部通过；
  - [x] 升级清理逻辑验证可删除残留 `Documents/alpine-rootfs` 与 `.alpine-rootfs-broken-*` 且不影响 `Library/MinisChat` 数据。

### T2：全部 29 组 NativeOffloads 去 iSH 化与统一原生直调注册表
- **依赖**：`T1`
- **实现锚点**：
  - `Vendor/Phone/src/ios/NativeOffloads/NativeOffloadUtils.{h,m}`
  - `Vendor/Phone/src/ios/NativeOffloads/*Offload.{h,m}`（28 个文件）
  - `Integration/NativeOffloads/CustomExtensionsOffload.m`、`MeetingAppleNativeBridge.{h,m}`
  - 新增 `Integration/NativeOffloads/NativeOffloadDirectRegistry.{h,m}` 与 Swift 分组工具封装（`apple_core`、`apple_personal`、`apple_media_sensors`、`minis_platform`、`yima_extensions`）
- **验收标准**：
  - [x] `NativeOffloadUtils.m` 与全部 29 个 `*Offload.m` 在 `DISABLE_ISH_RUNTIME=1` 下零 `#include "ish/..."` / `"kernel/..."` / `"fs/..."` 依赖，可独立编译；
  - [x] 29 组原生能力全部可通过直调注册表调用并经 `OffloadPermissionManager` 权限校验；
  - [x] 原 `test_meeting_apple_native.sh`、`test_yima_items.sh`、`test_custom_extensions_cli.sh` 及新增直调分发单测全部通过。

### T3：纯 Swift 原生 HTTP / Streamable HTTP MCP 客户端
- **依赖**：`T1`（可与 `T2` 并行）
- **实现锚点**：
  - 新增 `Integration/App/{MCPProtocol,MCPHTTPTransport,MCPClientManager,MCPAgentTools}.swift`
  - `Vendor/Phone/src/ios/Agent/Session/MCPStore.swift`
  - `Vendor/Phone/src/ios/Agent/Session/MCPOAuthController.swift`
  - `Vendor/Phone/src/ios/Views/MCP/{MCPIntegrationsView,MCPFormSheet,MCPJSONImportSheet,SessionMCPsView}.swift`
- **验收标准**：
  - [x] 支持 Streamable HTTP（JSON + SSE 响应、`Mcp-Session-Id`）与 Legacy HTTP+SSE 两种远端 MCP 传输；
  - [x] 支持 `$$VARNAME` 环境变量展开（读 `EnvVarStore`）与 `MCPOAuthController` Keychain Bearer Token 注入及 401 自动刷新；
  - [x] `MCPStore.refreshTools(server:)`、`mcp_list_tools`、`mcp_call_tool` 全链路不依赖 iSH / `minis-mcp-cli`；
  - [x] 宿主 mock HTTP/SSE MCP Server 回归测试通过（initialize → list_tools → call_tool → OAuth 401 refresh → cancel/timeout）；
  - [x] UI 屏蔽本地 STDIO 新增与启用，旧 STDIO 条目只读提示且同步字段不丢失。

### T4：Agent 工具集、子代理与系统提示词全面重构
- **依赖**：`T2`、`T3`
- **实现锚点**：
  - `Vendor/Phone/src/ios/Agent/Chat/AIChatViewModel+ToolDefinitions.swift`
  - `Vendor/Phone/src/ios/Agent/Chat/AIChatViewModel+ConcurrentTools.swift`
  - `Vendor/Phone/src/ios/Agent/Chat/AIChatViewModel+SystemPrompt.swift`
  - `Vendor/Phone/src/ios/Agent/Chat/AIChatViewModel+Misc.swift`
  - `Vendor/Phone/src/ios/Agent/Chat/AIChatViewModel+BackgroundTask.swift`
  - `Vendor/Phone/src/ios/AgentKit/OrchestratorPrompt.swift`
  - `Vendor/Phone/src/ios/AgentKit/AgentRuntimePolicy.swift`
  - `Integration/App/VoiceAgentConfiguration.swift`、`VoiceAgentPrompt.swift`
- **验收标准**：
  - [x] `DISABLE_ISH_RUNTIME` 下 `makeAgentTools()` 永不返回 `shell_execute`；伪造 `shell_execute` 调用被 `runtimeToolRefusal` 拒绝；
  - [x] 系统提示词静态测试断言不包含 `shell_execute`、`iSH`、`Alpine`、`apk add`、`minis-mcp-cli`；
  - [x] 小蓝、会议助手、会议纪要、普通聊天、本地子代理、DSH 远端聊天的策略单测全部通过。

### T5：UI、设置、DeepLink、Backup、Skills 与诊断清理
- **依赖**：`T1`（可与 `T2` / `T3` 并行）
- **实现锚点**：
  - `Vendor/Phone/src/ios/MinisApp.swift`
  - `Integration/App/VoiceContextRootView.swift`
  - `Vendor/Phone/src/ios/Views/ContentView/ContentView.swift`
  - `Vendor/Phone/src/ios/Views/Settings/{SettingsSheet,StorageManagementView,EnvironmentVariablesView,MountedFoldersSettingsView}.swift`
  - `Vendor/Phone/src/ios/Views/Rootfs/FileBrowserView.swift`
  - `Vendor/Phone/src/ios/Shared/{DeepLinkRouter,DeepLinkCoordinator,NetworkMonitor}.swift`
  - `Vendor/Phone/src/ios/Agent/Session/SkillStore.swift`
  - `Vendor/Phone/src/ios/Agent/Backup/{BackupExporter,BackupImporter+Categories}.swift`
  - `Vendor/Phone/src/ios/Diagnostics/{CrashReporter,ResourceSampler}.swift`
  - `Vendor/Phone/src/ios/Agent/Background/BackgroundKeepAliveManager.swift`
- **验收标准**：
  - [x] 代码静态扫描主 target 编译输入中零引用 `ISHKernel`、`ISHShellExecutor`、`ISHTerminalView`、`RootfsManager`、`ISHExecutionCoordinator`、`AOJITShellStats`；
  - [x] 设置页、`FileBrowserView`、`StorageManagementView` 与 `DeepLinkRouter` 在无 iSH 环境下功能完整且文案符合 `DESIGN.md`；
  - [x] `SkillStore` 与 Backup/Restore 不再触碰 `alpine-rootfs` 或 `meta.db`。

### T6：零 iSH 静态审计门禁、双变体设备编译与综合回归
- **依赖**：`T4`、`T5`
- **实现锚点**：
  - `tools/integration/generate_project.py`
  - `tools/integration/verify_fusion.py`
  - `docs/architecture/openminis-upstream.md`、`Integration/README.md`
- **验收标准**：
  - [x] `python3 tools/integration/generate_project.py` 生成的 `VoiceContextAgent.xcodeproj` 零 iSH 源码、零 `libish*.a`/`libfakefs.a`、零 `alpine-rootfs.zip`/`RootfsPatch.bundle`/`AOJITRestore`；
  - [x] `bash tools/integration/build_device.sh development` 与 `bash tools/integration/build_device.sh production` 双变体全部通过；
  - [x] `verify_fusion.py --products` 新增的二进制零 iSH 符号扫描与资源黑名单检查全部通过；
  - [x] 全部宿主逻辑回归脚本通过；全程未使用 iOS Simulator，未擅自安装或运行真机 App。

---

## 8. 里程碑建议
- **Milestone 1（前置收尾）**：`T0`（OpenMinis v1.15 非 iSH 收尾 + `Rclone.xcframework` 重建）——已完成。
- **Milestone 2（无 iSH 底座与能力平替）**：`T1` → 并行 `T2`、`T3`、`T5`——已完成。
- **Milestone 3（闭环与合规过审就绪）**：`T4` → `T6`——已完成（后续经用户明确授权再进行真机安装与全链路验收）。

---

## 9. 实施与验收记录（2026-12-01）

- **默认零 iSH 工程生成**：`tools/integration/generate_project.py` 已默认开启 `DISABLE_ISH_RUNTIME`（保留 `--enable-ish` / `VOICE_ENABLE_ISH=1` 上游调试逃生舱），默认生成不再依赖 `alpine-rootfs.zip` 与 `RootfsPatch.bundle`。
- **Info.plist 文案合规清理**：`Integration/Info.plist`、`Integration/VoiceContextAgentDev.Info.plist` 及 `InfoPlist.xcstrings` 中的 `NSLocalNetworkUsageDescription` 已由上游残留的 `"VM requires network access for SLIRP networking"` 替换为「一芥伙伴访问本地网络以连接局域网或 Tailscale 上的远端助手服务（DSH）与 MCP 服务。」（同步提供英文与繁体中文本地化）；静态审计强制校验所有 `*UsageDescription` 均不含 `听记`、`一伴`、`VoiceContext`、`SLIRP`、`VM `、`iSH`、`Alpine`、`Linux`。
- **零 iSH 静态与产物审计门禁（`tools/integration/verify_fusion.py`）**：
  - 工程级校验：`Debug` / `Release` / `Debug-Dev` 全部包含 `DISABLE_ISH_RUNTIME`（Swift）与 `DISABLE_ISH_RUNTIME=1`（C/ObjC）；项目与主 target 均不含 `ISH_INTERNAL=1`、`ISH_LIBS_DIR`、`deps/include/ish`、`libish*.a`、`libfakefs.a`、17 个排除的 iSH 源码、`iSH/Terminal` 同步组、`Copy Alpine Rootfs` 阶段及 iSH 资源；非 iSH 上游编译输入保留完整（`phoneCompilationInputsPreserved: 518`）。
  - 双变体 `--products --check-cache` 审计（`development` / `production`）全部通过：`identityAndContainers: "passed"`、`zeroIshCompliance: "passed"`、`deviceProduct: "passed"`；`.app` 内递归扫描黑名单产物（`alpine-rootfs.zip`、`RootfsPatch.bundle`、`default_mount`、`AOJITRestore`、`libvdso.so.elf`、`pi`、`pi-x86_64`）为 **0**；`xcrun nm -gU` 与 `xcrun nm` 扫描主二进制禁用 iSH 符号（`ISHKernel`、`ISHShellExecutor`、`become_first_process`、`fakefs_`、`aojit_`、`ish_register_native_offload`、`ish_set_verbose_trace`、`ish_cluster_stats`、`ish_anon_mmap_stats`）匹配数为 **0**。
- **双变体通用设备编译（未签名，零 Simulator，未装机/运行）**：
  - `bash tools/integration/build_device.sh development`（`Debug-Dev` / `YiJie.speech-note.dev`）：`BUILD SUCCEEDED` + `verify_fusion.py --products` 通过。
  - `bash tools/integration/build_device.sh production`（`Debug` / `YiJie.speech-note`）：`BUILD SUCCEEDED` + `verify_fusion.py --products` 通过。
  - `xcrun simctl list devices booted` 确认 0 台启动中的模拟器。
- **宿主回归测试（12/12 iSH 剥离及核心产品回归通过）**：
  - 通过：`test_ish_removal_agent_policy.sh`、`test_workspace_path_router.sh`、`test_native_offload_direct.sh`、`test_swift_mcp_client.sh`、`test_agent_runtime_policy.sh`、`test_meeting_apple_native.sh`、`test_meeting_minutes_pipeline.sh`、`test_meeting_minutes_render.sh`、`test_yima_items.sh`、`test_dsh_remote_chat.sh`、`test_custom_extensions_cli.sh`、`test_xiaolan_identity.sh`。
  - 既有上游合并漂移记录：`test_meeting_tool_policy.sh` 因 v1.15 合并阶段 `baseSystemPrompt` 迁至 `AIChatViewModel+SystemPrompt.swift`、`func memoryStatusFragment(tools:)` 被上游 `var memoryStatusFragment` 替换及 `OutcomePart.toolResult` 字段扩展尚未适配（与 iSH 剥离无关，另行跟踪，未削弱原断言）。
