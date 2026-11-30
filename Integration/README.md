# 一芥伙伴 / Yima 融合工程

需求：[#85 的设计依据](../docs/design/personal-agent-integration.md)。入口是仓库根目录 `VoiceContextAgent.xcworkspace`。日常开发选择 `VoiceContextAgentDev`；正式身份使用 `VoiceContextAgent`。

这是原听记产品延续而来的「一芥伙伴 / Yima」，定位为手机上的个人助手（Personal Agent），正式 Bundle ID 仍为 `YiJie.speech-note`。开发版使用独立的 `YiJie.speech-note.dev`，显示为「一芥伙伴 Dev / Yima Dev」，可与现有听记并存。只有安装正式身份的包才会覆盖现有听记。原 `speech_note/speech_note.xcodeproj` 继续可独立构建。

| Scheme | 配置 | Bundle ID | 用途 |
|---|---|---|---|
| `VoiceContextAgentDev` | `Debug-Dev` | `YiJie.speech-note.dev` | 日常开发、真机调试；归档也保持开发身份 |
| `VoiceContextAgent` | `Debug` / `Release` | `YiJie.speech-note` | 明确需要覆盖升级验证或正式发行时使用 |

开发版独立保存录音、文稿、聊天、模型配置和 Keychain，不自动复制或迁移正式数据。新增开发版不会将之前覆盖安装的同身份融合版自动还原为 App Store 版本。系统提醒事项等 iPhone 系统服务仍是同一份系统数据，授权后的操作仍会影响系统记录。

2026-10-06：已开始交付 [Yima 自有日程、待办与会议关联](../docs/design/yima-owned-calendar-reminders.md#11-首批实施记录2026-10-06)。本地 SQLite 事项不依赖 EventKit 权限，事项详情、提醒日历和完整工具模式的 `yima_items` 共用一个仓库。系统专属列表绑定/同步和定时通知尚未实施；现有系统来源继续按 EventKit 管理。宿主逻辑检查、通用 iPhone 编译和融合装配审计通过，未运行设备。回归入口：`bash tools/integration/test_yima_items.sh`。

## 实现边界

- `Vendor/Phone`：完整 iOS 平台源码、Apple/shared 共用代码、资源、构建脚本及 iSH 源码快照；不是只复制 AgentRunEngine。
- `Integration/App`：四 Tab、Yima 本地事项与会议关系、系统来源、音频桥接、文稿快照、录音产物预览。
- `Integration/App/YimaPlaces*.swift`、`YimaPlaceSearch.swift`：美食地图的共享本地收藏与标签、真实 MapKit 查询、原生地图/列表/详情、收藏核对弹窗、苹果地图交接和 `yima_places` 工具，供主聊天与小蓝使用。
- `Integration/Recording`：将原录音业务作为 `VoiceRecording.framework` 提供给宿主。独立 Swift 模块保留原 actor isolation，避免两套 `ContentView` 等类型冲突。
- `speech_note/speech_note`：复用原录音、转写、SQLite/journal、文稿和设置；增加宿主入口与模型按需下载。语音转文字免费开放，旧数据不搬进新 Agent 容器。
- 主模块名保留 `Minis`，以兼容 phone 原有 Objective-C/Swift 桥接与运行时类型查找；产品显示名为一芥伙伴 / Yima，签名身份沿用原产品。

录音服务由 App 层持有，四 Tab 和语言切换共用同一个实例。恢复完成后再显示会议页，避免冷启动深链先于数据恢复开始录音。

## 已接通的产品流程

1. 聊天：保留 phone 会话和完整工具执行界面。
2. 会议：承接原听记全部 Recording。详情菜单「生成会议纪要」先按录音库文稿发布快照，再跑两步流水线；不再提供「交给智能体」预填草稿。
3. 提醒：默认提供本地 Yima日历/Yima待办，支持编辑、完成、未安排、来源筛选和会议回跳；没有系统权限仍可使用。授权后另以 EventKit 查询系统提醒事项列表，默认隐藏已完成；工具栏筛选列表及显示已完成。新增优先筛选中的可写列表，否则使用系统默认可写列表。圆圈/滑动/可访问操作可完成与恢复，删除先确认；编辑可选日期、时间和独立定时提醒，保留未编辑属性，复杂时间组合引导到系统处理。读取失败、权限和无可写列表分别呈现；响应外部变更和授权撤销。与 `apple-reminders` 共用系统数据。
4. 拓展：每行四个方块入口，顶部「自定义功能」配置名称、URL 和可选 Logo，长按进入排序与删除；下方保留 Skills、模型与服务、浏览器、终端及统一「设置」入口的原顺序。Agent 通过原生 CLI `yima-extensions` 管理同一份配置，参见[配置与命令约定](../docs/design/custom-extensions.md#agent-原生-cli)。设置内保留录音与我的、模型、工具和存储等功能分组，语言与外观使用应用级偏好；继续沿用紧凑标题与系统底色。
5. 录音详情「智能体产物」预览 `Generated/<recordingID>/` 的文件。来源 revision 由草稿和 Skill 要求写入结果；当前不是独立的 session/产物关系数据库。
6. 拓展 → 美食地图：MapKit 地图/收藏列表共享筛选与本地数据，可查找真实地点、选择分店、添加/编辑标签、删除收藏并交给苹果地图。主聊天与小蓝使用 `yima_places` 操作同一份数据，收藏前在当前页面弹窗核对名称、地址、内嵌地图与标签，点确认才保存；搜索结果实时显示实际收藏状态。保存后默认停留原页面，只在用户明确要求展示或导航时跳转。原型已通过；安装与手动验收进展见[实施检查记录](../docs/testing/food-map.md)。

## 全局偏好

融合版统一读取 `appLanguage`（空字符串为跟随系统）和 `appearanceMode`（0 系统 / 1 浅色 / 2 深色）。录音模块不再显示独立的界面语言选择器；转写语言仍是独立的业务选项。若尚未保存全局语言，启动时从旧的 `app_preferred_language` 迁移一次，已有全局选择优先。切换语言保留当前 Tab，并从原入口恢复设置页；录音服务继续由 App 持有。

`Integration/Resources/Fusion.xcstrings` 保存融合页面的中英文文案，工程生成器将其合入主应用及录音 framework 使用的词表。原独立录音应用的语言行为保持原样。

仅在 macOS 运行的偏好回归检查（不启动 iOS 应用）：

```bash
xcrun swiftc -D VOICE_AGENT_FUSION -default-isolation MainActor \
  Integration/App/FusionPreferences.swift \
  speech_note/speech_note/App/AppLocalization.swift \
  tools/integration/test_global_preferences.swift -o build/test-global-preferences
build/test-global-preferences
```

## 容器及签名映射

| 用途 | 身份 |
|---|---|
| 主应用 | `YiJie.speech-note` |
| 原录音 Widget | `YiJie.speech-note.RecordWidget` |
| Agent Widget | `YiJie.speech-note.AgentWidget` |
| 分享扩展 | `YiJie.speech-note.ShareExtension` |
| FileProvider | `YiJie.speech-note.FileProvider` |
| 原文稿 iCloud | `iCloud.YiJie.speech-note` |
| Agent iCloud | `iCloud.YiJie.speech-note.agent` |
| Agent App Group | `group.YiJie.speech-note.agent` |
| 原 Keychain group | `$(AppIdentifierPrefix)com.yijie.shared_entitlements` |

生成器继承原听记的 Team、版本号、build 号，所有扩展保持一致。原文稿容器不可用时留在本地，不退到 Agent 容器。保留原 Keychain group 与既有数据相对路径以兼容升级；语音转文字免费开放，不再依赖 StoreKit 或购买凭证。模型权重不随安装包分发，首次需要时由用户在 App 内主动下载。

开发版将上表所有 `YiJie.speech-note` 前缀替换为 `YiJie.speech-note.dev`，包括四个扩展、两个 iCloud 容器和 App Group；Keychain group 为 `$(AppIdentifierPrefix)com.yijie.shared_entitlements.dev`。Swift 运行时代码通过 `VOICE_AGENT_DEV` 与签名配置选择同一组身份。录音 Widget 使用 `voicecontext-dev://`，分享扩展使用 `minis-dev://`；正式版继续使用原 scheme。第三方 OAuth 回调约定保留，不视为已完成双安装 OAuth 验收。两种身份都可免费转写，下载模型分别保存在各自的持久目录中。

2026-09-29：已通过 Xcode 自动签名完成 USB iPhone 15 Pro 的开发编译。主应用和四个扩展的 embedded provisioning profile 均包含该设备；签名中的新 App Group、iCloud 容器均由描述文件覆盖，保留原 Keychain 组。此次验证为开发签名，尚未验证发行归档与真机运行。

## 音频与文件契约

宿主 `AudioSessionCoordinator` 负责会话配置；独立听记构建走原路径。录音持有 UUID 所有权，优先于聊天采集、shell 采集、播报、媒体和后台静音。开始录音会停止聊天麦克风和播报、暂停媒体，并抑制已注册 WebView 的媒体音频；录音中的新浏览器/WebApp 麦克风请求被拒绝。系统中断是否恢复继续交给原录音状态机处理。暂停中的录音仍保有优先级。

来宾目录：`/var/minis/shared/VoiceContext/`。

- `Source/`：从原 `Documents/VoiceContext` 的 Meetings、Daily、Transcripts、Templates、Skill、Folders 复制的文字快照；单文件原子替换，排除原音频、数据库、journal、符号链接和已有 generated 目录。
- `Generated/<recordingID>/`：Agent 生成物。与原文分开；录音 ID 将结果与详情入口关联。
- `README.md` / `source-files.json`：工作区约定与本次源文件清单。清除消失源文件的旧快照，不自动删除生成结果或系统提醒事项。
- 内置 `voicecontext` Skill 经 `SkillStore` 实际登记。只在缺失时创建，不覆盖用户编辑的 Skill。

快照在启动、前台恢复、文稿发布以及「生成会议纪要」之前刷新。shell 仍是通用文件能力：Source 是与原文分离的副本，不是安全沙箱内不可写的挂载。这里不自动加入音频或自动发起模型请求；用户发起聊天后，模型请求遵循原 phone 的上下文/附件机制。

## 完整能力装配清单

下列能力均保留源码、构建输入及原启动链路；**未把编译通过计为真机运行验收**。

| 能力 | 来源（相对 `Vendor/Phone/src/ios`） | 当前验证 |
|---|---|---|
| 模型、认证、聊天、会话 | `Providers/`、`Agent/Chat/`、`Agent/Session/` | 全部非 iSH 主 target 编译输入保留 |
| 沙箱文件与工作区路由 | `Integration/App/WorkspacePathRouter.swift`、`Agent/Chat/AIChatViewModel+FileTools.swift` | 方案 A 默认开启 `DISABLE_ISH_RUNTIME`，纯 Swift 宿主沙箱路由；零 `libish*.a`/`libfakefs.a` 与零 `alpine-rootfs.zip`/`RootfsPatch.bundle` |
| Skills | `Agent/Session/SkillStore.swift`、`Views/Skills/` | 宿主目录直接加载，不再触碰 `alpine-rootfs`/`meta.db`，增加录音 Skill 登记 |
| 浏览器、WebApp | `Agent/BrowserUse/`、`WebApp/` | 管理页与工具链保留，接入录音音频抑制 |
| AgentKit、子任务、MCP、记忆 | `AgentKit/`、`Integration/App/MCP*.swift`、`Agent/Session/MCPStore.swift` | MCP 升级为纯 Swift HTTP / Streamable HTTP+SSE 原生客户端（Keychain OAuth + `$$VARNAME`），屏蔽本地 STDIO |
| 原生 Apple / 平台工具 | `NativeOffloads/`（29 组原生模块）+ `Integration/NativeOffloads/NativeOffloadDirectRegistry.m` | 全部 29 组原生能力改为进程内直调并按 `apple_core`/`apple_personal`/`apple_media_sensors`/`minis_platform`/`yima_extensions` 分组暴露；权限及系统服务尚未逐项真机运行 |
| 后台、通知、同步 | `Agent/Background/`、`Agent/Sync/`、`Shared/` | 原链路保留，新容器 ID 已映射；受 iOS 生命周期限制 |
| 分享、Agent Widget、FileProvider | `ShareExtension/`、`AgentWidget/`、`FileProvider/` | 三个扩展与原 RecordWidget 均已构建并嵌入 |
| 原录音/ASR/文档 | 原 `speech_note` 源码 | 原模块构建链保留；免费转写和模型下载的本次验证另行记录 |

## 构建与依赖

验证环境：Xcode 26.6 / build 17F113，iOS deployment target 18.0。禁止模拟器。以下命令只编译，不签名、不装机、不运行：

```bash
bash tools/integration/build_device.sh
```

默认构建隔离开发版，产物位于 `build/VoiceContextAgent/Build/Products/Debug-Dev-iphoneos/VoiceContextAgent.app`。明确需要正式身份产物时运行 `bash tools/integration/build_device.sh production`。脚本仍不自动安装。

已有工作区的依赖缓存已经就位；`build/`、原生缓存和生成资源不提交。新 checkout 需要：

1. 恢复原听记使用的 `speech_note/speech_note/Frameworks/TranscribeCpp.xcframework`（原仓库既有依赖约定）。构建保留模型清单和归因许可，四个权重由 App 按需下载；仅在开发机需要离线资源时运行 `zsh tools/fetch-model-resources.sh`。
2. 在 `Vendor/Phone` 按 `BUILDING.md` 的 **iOS 真机**流程构建 `deps/build_lame.sh`、`deps/build_ffmpeg.sh` 和 `deps/build_rclone_ios.sh`（需要 Go 1.25 或兼容工具链，仅生成 iphoneos slice），或从相同来源缓存复制 `deps/{libs,include,frameworks,resources}`。按[剥离 iSH 架构方案](../docs/architecture/remove-ish-runtime.md)（方案 A），产品默认启用 `DISABLE_ISH_RUNTIME`，**不再需要**构建 `build_ish.sh` / `prepare_alpine_rootfs.sh` 或提供 `alpine-rootfs.zip` / `RootfsPatch.bundle`（仅当显式传入 `--enable-ish` 或 `VOICE_ENABLE_ISH=1` 做上游调试时才需要）。
3. 运行 `python3 tools/integration/generate_project.py`。它默认以零 iSH 模式生成 assets/strings 和工程，并从 example 创建不含凭据的本地 provider 配置。
4. 如 SwiftPM 尚无缓存，用 Xcode 解析 workspace 内已锁定的 `Package.resolved` 依赖，再执行设备编译。不要直接搬带有另一仓库绝对 artifact 路径的 `workspace-state.json`。

`import_phone.py` 仅用于首次导入，会拒绝覆盖已有 Vendor。后续更新需对照来源清单人工合并本地补丁，不能重新覆盖。

非运行时审计：

```bash
python3 tools/integration/verify_fusion.py \
  --variant development \
  --products build/VoiceContextAgent/Build/Products/Debug-Dev-iphoneos --check-cache
```

审计正式身份产物时省略 `--variant development` 并使用 `Debug-iphoneos` 路径。两种模式都检查开发配置与正式配置的数据容器不重合、扩展身份前缀、录音 framework 的加载路径，以及**方案 A 零 iSH 合规门禁**（校验 `DISABLE_ISH_RUNTIME` 宏、剔除全部 iSH 源码/库/资源、清理 `Info.plist` 中的 `SLIRP`/`VM` 文案）。

它核对当前 Phone 工程保留的 518 个非 iSH 编译输入、首次导入的来源文件清单、产品身份、权限文案、原 Keychain、容器映射、四个扩展版本和关键资源，并确认两套工程排除四个模型权重。提供 `--products` 时还递归检查 App 内无按需模型权重、无 iSH/Alpine/AOJIT/pi 黑名单产物，并对主二进制执行 `nm -gU` / `nm` 零 iSH 符号扫描。`--check-cache` 核对本次缓存指纹；自行重建原生库后二进制可不同，需要另行记录新构建来源。

## 来源与本地补丁

- 唯一产品仓库为 `voice_type`，后续直接跟踪 [OpenMinis/OpenMinis](https://github.com/OpenMinis/OpenMinis)，不再单独维护 `1agents_phone`；见[上游维护约定](../docs/architecture/openminis-upstream.md)。
- 首次导入来自 `1agents_phone`：`02956e269857e32335b16b4d5e6af999ff14c6e1`；该快照的 OpenMinis 合入基线为 `09fc199928de0f26685e766c34e6d541c7a69e5a`。fork 定制已由本仓库承接，不将其冒记为纯上游源码。
- 已合入 OpenMinis v1.13：`4ef29002e88db1e20e462ec2ff46916e8a7dcb45` 的 iOS 及共用依赖变化；冲突处理和验证见[v1.13 合并记录](../docs/architecture/openminis-v1.13-integration.md)。
- 当前 iSH：`3f6384c70eefd1a370f121d3492a5f21f7767df9`，本次已重建设备库；首次导入为 `19c690c3b979c3addef38318231b93a2dcdbe990`。libapps/libarchive 固定版本不变。
- Android PRoot 和未启用的 Linux kernel 子模块不进入 iOS 移植范围。
- `tools/integration/phone-source-manifest.json` 保存修改前的来源指纹；审计输出列出本地补丁，包括身份映射、音频协调、入口、聊天草稿、SwiftUI 编译表达式拆分、浏览器媒体接线及快照构建支持。
- `tools/integration/native-cache-manifest.json` 保存当前缓存指纹和 iSH / Rclone 重建来源；其他缓存仍来自历史构建，不能据此推断全部依赖均与源码逐字一致。
- 未带入上游未提交 Swift/iSH 修改、登录凭据或本地 provider 秘钥配置。
- 提交前移除上游硬件桥源码内置的演示 API Key；Moss 继续使用硬件桥设置或 `MOSS_API_KEY` 配置，不随源码分发凭据。
- 保留 `Vendor/Phone/LICENSE`（GPLv3）及 `THIRD_PARTY_LICENSES.md`。原录音源码和引入代码分别保留来源；不要把仓库原 MIT 文件解释为替代第三方许可。

## 验证记录与下一步验收

2026-10-09 自定义功能全屏补充：自定义入口改为独立临时网页的全屏展示，仅保留名称和原生返回按钮；隐藏浏览器标签页、地址栏、历史控件和主 Tab。返回及网页主动关窗均直接退出，关闭时停止网页加载及音视频采集。完整开发版真机签名编译、五个 Bundle 与 13 个框架/动态库签名核验、融合装配审计通过，已通过 USB 再次增量安装到 `scottxz` 的「Yima Dev」。正式版安装信息和开发版 App Group 容器保持不变；数据容器路径由系统重新分配，未做文件内容比对。未启动应用，交互验收待执行；未使用模拟器。证据：`build/custom-extensions-usb/fullscreen-deployment.json`。

2026-10-09 自定义功能：拓展首页改为每行四个方块，顶部新增名称、URL 与可选 Logo 配置；支持长按调整顺序、删除，以及与界面共享配置的 Agent 原生命令 `yima-extensions`。宿主配置/CLI 回归、完整开发版真机签名编译、主应用及四个扩展的设备授权与签名检查、融合装配及原生缓存指纹审计通过。已通过 USB 增量安装到 `scottxz`（iPhone 15 Pro）的「Yima Dev」；正式版安装信息和开发版 App Group 容器未变。开发版数据容器路径发生迁移，只读目录检查确认历史文件仍在，未做安装前后文件内容比对。未卸载、清除数据或启动应用，未使用模拟器；视觉、网络连通性及手势交互仍待真机验收。证据仅保留在忽略的 `build/custom-extensions-usb/`，汇总为 `deployment.json`。

2026-10-08 本地事项与交互更新：第二 Tab 改为“记录”，会议安排仅在提醒页及聊天链接中打开；个人和会议录音继续保留。补齐录音就绪检查、锁屏保护、冷启动事项链接、严格日期解析和旧来源筛选迁移。提醒页返回时复用已读数据，日期计数集中计算，来源选择器复用 EventKit 会话并在展示前设置颜色；筛选状态仅在实际变化后保存。宿主事项/Agent/日期/筛选/权限回归、开发版签名构建、主应用及四扩展签名和融合装配检查通过。已通过局域网 Wi-Fi 增量安装到 `scottxz`，设备查询确认开发版更新且正式版安装信息未变；用户随后确认本轮交互检查通过。代理未启动应用，未测量真机切换耗时，未使用模拟器。2000 条待办、100 条日程的 Mac 计数对比约 75 ms → 3 ms，结果一致，不能视为真机响应时间。证据仅保留在忽略的 `build/yima-tab-latency/` 下。

2026-10-01 最小体验迭代安装：用户明确授权真机安装后，完成开发版签名编译、主应用及四个扩展的设备授权与签名检查、融合装配审计，增量安装到 `scottxz`（iPhone 15 Pro）成功。安装后确认 `YiJie.speech-note.dev` 已更新，正式版安装 URL、名称和版本保持一致。未卸载、清除数据或启动应用，运行验收仍待执行。证据：`build/yima-minimum-deployment.json`、`build/yima-minimum-install.json`、`build/yima-minimum-signing-audit.json`。

2026-10-01 最小体验迭代：待办筛选、行操作、时间与定时提醒、失败和只读状态已实现；录音整理补充模型配置入口和明确创建约定。`VoiceContextAgentDev` unsigned iphoneos 编译及融合装配审计、macOS 日期规则回归、中英文待办词条检查通过。没有安装或运行 App；工具执行、系统通知、视觉/无障碍与录音连续性仍待真机验收。见[检查记录与演示步骤](../docs/testing/yima-minimum-iteration.md)，编译日志位于本机 `build/yima-minimum-build.log`。

2026-09-29 页面与设置统一部署：用户授权部署后，完成 `VoiceContextAgentDev` 的实际 iPhone 目标签名编译；签名、五个 Bundle 的设备授权与开发版 App Group、融合装配审计通过。已将 `YiJie.speech-note.dev` 增量安装到 `scottxz`，设备查询确认开发版更新成功，正式版安装 URL 保持不变。未卸载或清除数据，未启动应用；本次安装不代替视觉和交互验收。证据：`build/fusion-unified-settings-deployment.json`、`build/fusion-unified-settings-signing-audit.json`、`build/fusion-unified-settings-install.json`。

2026-09-29 页面与设置统一：融合开发版 unsigned iPhone build、装配审计、43 条融合页面中英文词条合并检查通过；macOS 偏好回归检查覆盖旧语言迁移、已有全局选择优先、重复启动幂等和录音模块语言读取。原独立录音本地化源码的类型检查通过。未安装或启动 iOS 应用，布局、深浅色、语言切换后的设置页恢复和录音连续性仍需真机验收。日志：`build/fusion-unified-settings-build.log`、`build/fusion-unified-settings-final-build.log`。

2026-09-29 开发身份并存补充：`VoiceContextAgentDev` / `Debug-Dev` 完成实际 iPhone 目标的签名编译，主应用及四个扩展的描述文件均覆盖 `scottxz`，签名中的开发 App Group、iCloud 与 Keychain 已核对。产物及动态库审计通过，`YiJie.speech-note.dev` 已成功安装为「听记 Dev」。设备查询确认新旧两个 Bundle ID 同时存在，原 `YiJie.speech-note` 的安装 URL 和版本不变。开发版首次工具启动因锁屏被系统拒绝；用户解锁后已成功启动，同一进程持续运行 84 秒且无新增崩溃报告，再次确认原应用安装位置和版本未变。本次为启动及并存检查，不代替完整功能验收。日志与审计：`build/fusion-dev-build.log`、`build/fusion-dev-signing-audit.json`、`build/fusion-dev-coexistence-audit.json`。

2026-09-29：融合 Debug unsigned iPhone build、原独立听记同类 build、装配审计、Python/shell 语法检查通过。日志在本机 `build/`。没有执行设备测试，未使用模拟器，未安装覆盖已发布应用，未上传 TestFlight。

2026-09-29 USB 编译补充：对 `scottxz`（iPhone 15 Pro，iOS 27.0）执行实际设备目标的 Debug 开发签名编译，`BUILD SUCCEEDED`。`codesign --verify --deep --strict`、五个描述文件设备覆盖、App Group/iCloud 权限及装配审计通过。日志：`build/fusion-device-build.log`；签名核验：`build/fusion-device-signing-audit.json`。本次按「真机编译」执行，未安装或启动应用。

2026-09-29 覆盖安装补充：用户明确授权「在真机上安装，作为增量更新」后，使用 `devicectl device install app` 将融合开发签名包覆盖安装到同一台 `scottxz`，安装成功。安装前后均为 `YiJie.speech-note`、1.0（7），未执行卸载或数据清除；安装后查询已确认实际包为 `VoiceContextAgent.app`。安装前设备服务无法读取原 App Store 签名的数据容器，备份尝试未成功；安装后只读枚举确认历史音频与文稿仍在，但未做升级前后逐字节比对，也未启动应用。安装证据：`build/fusion-device-install.json`；安装后身份：`build/iphone-listening-after-update.json`；历史文件统计：`build/fusion-update-data-summary.json`。这些设备数据与证据仅保留在本机忽略的 `build/` 下。

2026-09-29 启动闪退修复：设备崩溃报告确认 dyld 在启动时尝试加载 `/Library/Frameworks/VoiceRecording.framework/VoiceRecording`，因此尚未进入界面即退出。生成器将原 app target 转为 framework 时缺少 `DYLIB_INSTALL_NAME_BASE=@rpath`；已在 Debug/Release 配置中修正，并在装配审计中核对产物 install name 与调用方依赖。新增检查在旧产物上失败、在重新签名构建的产物上通过，修正版已覆盖安装。首次启动前已成功备份 Documents（5391 个文件，389943707 字节），仅保留在本机 `build/device-backup-20260929-startup/Documents`。用户明确授权启动验证后，设备解锁时成功启动；同一进程持续运行超过两分钟，停止本机控制台读取后仍在运行，没有新增 VoiceContextAgent 崩溃报告。本次仅验证启动，未据此确认所有功能；继承的 ChatStore 首次建库还有先迁移后建表的错误日志，未在此次加载路径修复中改动。证据汇总：`build/fusion-startup-fix-report.json`。

后续真机功能验收：

- 同身份覆盖升级：录音、文稿、附件、iCloud 和 Widget 深链；旧试用、到期和已购用户均可免费转写，模型缺失时主动下载，已有有效下载在后续升级中复用。
- 长录音跨四 Tab、语言切换、聊天语音、shell 语音、TTS、浏览器媒体、锁屏/后台、来电/蓝牙切换；检查原音频连续性与 gap。
- shell 执行、Skills 加载、浏览器操作、模型认证、同步和所有原生工具的真实权限/失败路径。
- 会议 → 聊天草稿 → 读取快照 → 保存产物 → 详情预览 → 系统提醒事项的全流程。
- 提醒事项拒绝/撤销权限、只读列表、外部编辑删除、带时间/重复的事项编辑。
- 四 Tab、全局停止入口、深色、Dynamic Type、VoiceOver、Reduce Motion；phone 继承页面仍需按 `DESIGN.md` 逐屏走查，不能视为已完成视觉验收。
