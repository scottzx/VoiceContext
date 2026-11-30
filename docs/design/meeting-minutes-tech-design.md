# 纪要整合技术设计：契约与流程（M-00）

## 文档信息

- 状态：**定稿待评审**。本文档把《会议纪要与录音整合：整体范围与 PRD》（下称《PRD》）落到可实现的技术契约，只定义契约与流程，不写产品代码。
- 日期：2026-11-16，Asia/Shanghai。
- 上游依据：[会议纪要与录音整合：整体范围与 PRD](./meeting-minutes-integration.md)、[交付任务清单](./meeting-minutes-tasks.md)、[会议纪要两步流水线（App 内）](../features/meeting-minutes-pipeline.md)、[录音整理与行动闭环：交互评审提案](./recording-ai-actions-interaction.md)、[DESIGN.md](../../DESIGN.md)。
- 输入：`Integration/App/` 与 `speech_note/speech_note/` 的既有代码。
- 范围与约束：
  - 本任务**只新建本文档**，不改动任何产品代码（M-00 副作用约束）。
  - 每项契约给出明确结论或明确的待办归属（对应 M-01–M-08），不留"实现时再说"。
  - 硬约束：不做 iOS Simulator；真机运行需用户明确授权；改动遵循最小必要（surgical），不重构无关代码、不新增未要求功能。

## 1. 背景与目标

两步纪要流水线已在真机跑通第一步：`MeetingMinutesPipeline`（`Integration/App/MeetingMinutesPipeline.swift`）在受限运行时（`MeetingMinutesRuntime.source = "meeting_minutes"`）先精修逐字稿、再生成纪要，产物落在 `Generated/<recordingID>/`（`polished-transcript.md`、`meeting-minutes.md`），来源 `Source/` 只读。

当前存在五类需要在本设计中固化的契约缺口：标签筛选的数据来源与落点、行动确认的完整调用链路、受限运行时工具面扩展、标签与行动确认态的同步、以及纪要正文到逐字稿的回跳映射与覆盖状态来源。本文档逐项给出可验证的契约，供 M-01–M-08 直接实现，M-09 按本文档做契约核对。

## 2. 契约一：标签筛选落点

### 2.1 结论

标签**唯一数据来源是转写文档的 `tags` 字段**（`TranscriptDocumentV1.tags`，`speech_note/speech_note/Features/Documents/TranscriptDocumentV1.swift:446`），通过录音元信息标签编辑写入；列表筛选在既有 `RecordingFilterCriteria` 上新增 `tagFilter` 维度，采用**多标签"任一命中即可见"（OR）**语义，未打标签录音在默认列表正常可见，不设固定分组或隔离区。

### 2.2 数据来源与规范化

- 标签存于 `TranscriptDocumentV1.tags: [String]`，随转写文档以 JSON/Markdown 双写持久化（`TranscriptDocumentStore.write`，`TranscriptDocumentV1.swift:1199-1215`），并同步进本地全文索引的 `tags` 列（`TranscriptSearchIndex.upsert`，`TranscriptSearchIndex.swift:282-311`）。转写搜索已用该字段（`TranscriptSearchIndex.swift:46`）。
- 录入落点：`RecordingDetailView.swift` 的 `EditRecordingMetadataSheet`（约 2285 行起），标签输入框拆分分隔符为 `,`、`，`、`;`、空格（`RecordingDetailView.swift:2361-2363`），保存调用 `RecordingCoreModel.saveRecordingMetadata(recordingID:title:tags:locationName:)`（`RecordingCoreModel.swift:2074`）。
- 规范化规则（唯一规则，不另立）：`TranscriptDocumentEdits.normalizedTags`（`TranscriptDocumentEdits.swift:219-230`）——逐条 trim 空白、丢弃空串、**按首次出现顺序去重**。筛选与展示均以此为准，避免同一标签两种写法产生两个分组。
- 已有展示：录音详情标签区（`RecordingDetailView.swift:523-526`）与搜索命中（`TranscriptSearchIndex.swift:87`）复用同一份 `tags`，不存在第二份标签数据。

### 2.3 `RecordingFilterCriteria` 的字段与判定

在 `speech_note/speech_note/Features/Home/RecordingFilterModel.swift` 的 `RecordingFilterCriteria`（:46）上新增：

```swift
/// 标签筛选：`.all` 表示不按标签过滤；选中集合为空也等价于 `.all`。
var tagFilter: RecordingTagFilter = .all
```

`RecordingTagFilter` 定义为：

```swift
enum RecordingTagFilter: Equatable {
    case all
    case selected(Set<String>)   // 空集合按 .all 处理
}
```

- **`matches` 判定**：在 `RecordingFilterCriteria.matches`（:65）内、时间与文件夹分支之后新增标签分支。标签不在 `Recording` 上，故 `matches` 增加一个 `tags: [String] = []` 入参（带默认值，保留既有调用点兼容）：

```swift
// 4. Tag matching (OR over the selected tags)
switch tagFilter {
case .all, .selected(let empty) where empty.isEmpty:
    break
case .selected(let selected):
    guard !selected.isEmpty else { break }
    if Set(tags).isDisjoint(with: selected) { return false }
}
```

  判定语义：**多标签录音只要持有任一选中标签即通过**（OR，非 AND）；未打标签录音在 `.all`/空集合下通过，在选中标签后不通过。这与《PRD》"多标签录音在任一选中标签下可见"一致。

- **`isFiltered` 更新**：`timePreset != .all || folderFilter != .all || originFilter != .all || tagFilter != .all`。
- **`activeFilterSummaryCount` 更新**：在既有三项基础上，`if tagFilter != .all { count += 1 }`；标签 chip 折叠为一个计数项，不按标签个数累加。
- **一致性约束**：`tagFilter` 参与 `Equatable`，`ContentView` 现有 `.onChange(of: filterCriteria)`（`ContentView.swift:934`）无需新增即可驱动筛选结果刷新。

### 2.4 列表筛选的标签来源（ContentView 侧）

`RecordingFilterCriteria.matches` 需要每条录音的 `tags`，但 `Recording`（`RecordingDomain.swift:119`）**不带标签**。结论：由 `RecordingCoreModel` 提供一个只读标签表，`ContentView` 在 `filteredRecordings`（`ContentView.swift:1277`）与 `filteredSearchHits`（:1269）处把标签传入 `matches`。

- 新增：`RecordingCoreModel` 暴露 `@Published private(set) var recordingTags: [UUID: [String]]`，在 `refresh()`（`RecordingCoreModel.swift` 内）中重建。
- 重建来源：**优先读本地全文索引的 `tags` 列**，不逐条解码整份转写文档。为避免为筛选新增一轮全量解码，给 `TranscriptDocumentStore` 增加一个只读方法：

```swift
/// 读取若干录音的标签（取自搜索索引 tags 列；无索引行时回退解码 JSON 的 tags）。
func tags(forRecordingIDs ids: Set<UUID>) throws -> [UUID: [String]]
```

  实现细节归 M-05，但契约是：返回的标签必须与 `TranscriptDocumentV1.tags` 一致（即 `normalizedTags` 后的值），缺行时该录音按空标签处理，**不报错、不阻断列表**。
- 标签表只随 `refresh()` 更新，与列表同源，避免筛选读到陈旧标签。

### 2.5 筛选 Sheet 落点

`RecordingFilterSheet`（`speech_note/speech_note/Features/Home/RecordingFilterSheet.swift`）新增一个 `Section("标签")`，位于「文件夹分类」与「记录类型」之间，作为**并列的第四个筛选维度**，沿用现有 `draftCriteria` + 「应用筛选」提交模型。

- 候选标签集合：由 `RecordingCoreModel` 暴露 `availableTags: [String]`，来自 `recordingTags` 去重，排序规则**先按使用次数降序、再按本地化字典序**（稳定、可预测，便于用户高频标签置前）。空集合时该 Section 显示占位文案，不渲染空 Picker。
- 交互：多选（勾选式列表，每个标签一个 Toggle），写入 `draftCriteria.tagFilter`；提供"清空标签"项。不设"未分类"选项——未打标签不是标签筛选维度，与《PRD》"不设固定分组或隔离区"一致。
- 无障碍：选中态用 `.isSelected` trait + 文字，不只靠颜色（[DESIGN.md](../../DESIGN.md) 无障碍底线）。

### 2.6 列表 chip 落点

`ContentView` 的 active-filter chips 区（`ContentView.swift:784-817`）新增一个标签 chip，置于文件夹/类型 chip 之后：

- 文案：`标签：<选中标签数> 项`（超过 2 个时折叠为计数，避免长串换行）。
- 移除：点击 chip 将 `filterCriteria.tagFilter = .all`；「重置」按钮沿用 `filterCriteria = RecordingFilterCriteria()` 一并清空。
- chip 由既有 `filterChip`（:1107）渲染，不新增组件。

### 2.7 默认列表与边界

- **默认列表**（`tagFilter == .all`）：未打标签录音正常出现，不打标签、不猜测、不进隔离区。
- **选中标签后**：仅命中录音出现；未打标签录音自然不出现，这是筛选的语义，不构成"未分类隔离区"。
- **`meeting_id` 关系**：录音既有会议关联是独立既有属性，与标签并存、互不覆盖；本契约不改动其存储与筛选。
- 归属：本契约全部改动归 **M-05（录音列表标签筛选）**。

## 3. 契约二：行动确认调用路径

### 3.1 结论

行动确认链路为：**纪要工作区建议区（UI 勾选）→ 冻结候选快照 → 以受限纪要会话发起一次运行，经 `yima_items` 创建 → 逐项回执**。`request_id` 由 UI 在确认时刻为每个候选生成，重试复用同一 `request_id` 与同一 payload；候选携带来源 `recording_id` + `revision`。

### 3.2 完整链路

1. **候选提取**：纪要正文 `## 行动项` 节被解析为候选列表（标题、负责人、期限、来源）。候选来源是纪要正文，不是模型自由发挥；解析与展示归 M-04/M-06。
2. **UI 勾选**：用户在纪要工作区「行动建议区」勾选候选，默认全不勾选（《PRD》E）。**未选择任何候选时，确认按钮不触发任何写操作（未选择零写入）**。
3. **冻结快照**：点击「确认创建」时，UI 为**每个选中候选**构造一份冻结快照，字段固定为：`title`（行动标题）、`notes`、`due`（纪要给出的期限，缺失则不传）、`evidence`（含来源摘录与 `recording_id`/`revision`/时间位置）、`meeting_id`（若该录音已关联会议）、`recording_id`（用于事件关联）、`request_id`（新生成的 UUID）、`kind = "todo"`、`action = "create"`。快照在确认后**不可被后续流程改写**（见 3.3）。
4. **发起纪要会话运行**：通过 `IOSAgentSessionRunner.shared.run(.init(sessionId:, prompt:, agentId: XiaolanAgent.id, source: MeetingMinutesRuntime.source, role: "main", toolPolicy: "standalone", timeoutSeconds: 300))` 在既有纪要会话（或按 M-02 工作区持有的会话）上发起一次运行。prompt 明确携带冻结快照，并指令"仅用 `yima_items` 按给定字段逐项创建，不要改动任何字段、不要新增未列出的候选"。会话按 M-07 的契约已允许 `yima_items`（见契约三）。
5. **`yima_items` 执行**：`YimaItemsAgentTool.execute`（`Integration/App/YimaItemsAgentTool.swift:33`）→ `YimaItemsStore.createTodo`（`YimaItemsStore.swift:78`）写入本地 `Yima/items.sqlite`。
6. **逐项回执**：每个候选返回实际落库状态与 `[打开事项](<scheme>://yima-todo/<id>)`（`YimaItemsAgentTool.swift:135-137`）。成功项显示回执、不再勾选；失败项保留勾选、只重试失败项。

### 3.3 payload 冻结方式

- **冻结时机**：用户点击「确认创建」的同一时刻，在 UI 侧完成快照构造；此后任何模型输出或重试都不得改写快照字段。
- **实现机制（可验证）**：快照由 UI 构造并以结构化数据随确认动作传入会话，prompt 中显式列出每个候选的字段值；模型只被允许把**这些给定值原样**传给 `yima_items`。为防止模型"顺手改写"，要求纪要会话的确认 prompt 采用"逐项、带完整 JSON 参数"的形式，并明确"不得增删、不得改写字段、不得补全未给出的负责人/日期"。
- **服务端兜底校验**：`YimaItemsStore.createTodo`（`YimaItemsStore.swift:78-90`）已按 `request_id` 记录 `YimaCreationReceipt.payload`，**同一 `request_id` 下 payload 不一致即拒绝**（"创建请求已用于其他内容，请先查询原事项"）。因此即使上层发生字段漂移，服务端也会拒绝，不会静默写入不同内容——这是"确认后 payload 不静默变更"的**结构性保证**，契约上明确以该机制为准，而非仅依赖 prompt。
- **未选择零写入**：UI 层在候选集合为空时不发起任何会话运行、不调用任何写工具；服务端在无候选时无从被调用。

### 3.4 `request_id` 生成与重试复用

- **生成**：每个候选、每次确认尝试生成**全新的 `UUID().uuidString`**，由 UI 侧生成（宿主生成，不交给模型，避免模型伪造/复用）。`yima_items` 的 `request_id` 同时成为事项的稳定 ID（`YimaItemsAgentTool.swift:14`）。
- **重试复用**：同一候选的失败重试**复用同一 `request_id` 与完全相同的 payload**。服务端幂等：`createTodo` 命中既有 `requests[requestID]` 且 payload 一致时返回原事项 ID（`YimaItemsStore.swift:80-84`）。
- **禁止盲目重试**：结果不明时先 `list`/`get` 查询再决定；若返回"请求已用于其他内容"或"已删除，不能重试恢复"，**停止重试并提示用户查询原事项**（`YimaItemsStore.swift:60-62`、:81-83）。

### 3.5 候选来源 `recording_id` + `revision`

- 每个候选在 UI 侧绑定来源：`recording_id`（录音 UUID）+ `revision`（候选所依据的逐字稿版本）。
- 传入 `yima_items` 的方式：
  - **待办关联**：若该录音已通过 `YimaItemsStore.meetingForRecording(_:)`（`YimaItemsStore.swift:46`）关联到会议，则传 `meeting_id`（`YimaItemsAgentTool.swift:120`），行动项自动挂到该会议待办。
  - **事件关联**：若创建事件，传 `recording_id`（`YimaItemsAgentTool.swift:28`），服务端仅接受 `knownRecordingIDs` 中已登记的录音（`YimaItemsAgentTool.swift:78-80`），猜测的 UUID 会被拒绝。
  - **证据**：`evidence` 字段携带"来源摘录 + `recordingID` + `revision` + 时间位置"，与 `yima_items` 参数定义（`YimaItemsAgentTool.swift:27`）一致；不得虚构。
- 归属：本链路全部改动归 **M-06（行动建议页与确认闭环）**，工具面部分归 **M-07**。

## 4. 契约三：工具面扩展

### 4.1 结论

`MeetingMinutesRuntime.allowedTools` 由 4 项扩为 5 项，**只新增 `yima_items`**；`blockedTools` 一字不改，`shell_execute`、`browser_use`、`memory_write`、`user_ask` 及全部 `spawn_*` 继续被结构性拒绝。扩展不改变两步流水线的落盘校验与其他"只读写文本"边界。

### 4.2 具体改动

`Integration/App/MeetingMinutesRuntime.swift` 第 16 行：

```swift
// 改动前
static let allowedTools: Set<String> = ["file_read", "file_write", "file_edit", "memory_get"]
// 改动后
static let allowedTools: Set<String> = ["file_read", "file_write", "file_edit", "memory_get", "yima_items"]
```

`blockedTools`（:20-25）**保持不变**：

```swift
static let blockedTools: Set<String> = [
    "shell_execute", "browser_use",
    "spawn_subagent", "spawn_cloud_subagent", "check_subagent",
    "message_subagent", "stop_subagent",
    "memory_write", "user_ask",
]
```

### 4.3 注册侧无需改动

`Integration/App/VoiceAgentConfiguration.swift:15` 已在 `AgentRuntimePolicies.hostTools` 中注册 `YimaItemsAgentTool.definition`，`:21-29` 已用 `MeetingMinutesRuntime.allowedTools` / `blockedTools` 注册纪要运行时策略。因此**只需改 `MeetingMinutesRuntime.allowedTools` 一个常量**，注册侧不新增任何代码。`YimaItemsAgentTool` 本身只读写本地 SQLite（`YimaItemsRepository`），不触网，不写系统提醒/日历。

### 4.4 结构性拒绝机制（安全边界）

拒绝是**注册策略层**的结构性保证，不依赖提示词：

1. `AgentRuntimePolicy.filter`（`Vendor/Phone/src/ios/AgentKit/AgentRuntimePolicy.swift:37-41`）：先剔除 `blockedTools`，再按 `allowedTools` 白名单过滤工具定义。`blockedTools` 的剔除先于白名单，因此即使将来白名单被放宽，`shell_execute` / `browser_use` / `memory_write` / `user_ask` / `spawn_*` 仍不会进入工具定义集。
2. `AIChatViewModel.runtimeToolRefusal`（`Vendor/Phone/src/ios/Agent/Chat/AIChatViewModel+ToolDefinitions.swift:39-53`）在**分发前**再次拦截：命中 `blockedTools` 直接拒绝；不在注册工具集或不在白名单同样拒绝。模型即使伪造工具调用名，也在分发前被拒。
3. 纪要运行时策略为 `toolPolicyOverride: .standalone`、`headless: true`、`requiresIdle: true`（`VoiceAgentConfiguration.swift:22-27`），且 `noticeAllowedTools: []`——无通知类工具、无朗读、无自动语音。
4. `memory_get` 只读、`memory_write` 仍被 `blockedTools` 拒绝，因此纪要运行**读背景、不写长期记忆**的边界不变。

### 4.5 附带边界：`open` 动作在受限运行时不可用

`YimaItemsAgentTool.execute` 的 `open` 动作依赖 UI 呈现（`allowsPresentation`，`YimaItemsAgentTool.swift:69-72`）。纪要会话为 headless，确认链路只创建待办、不要求打开事项，因此契约要求该运行以 `allowsPresentation = false` 分发；此时 `open` 返回"当前入口只返回事项内容，请在手机主动打开详情"，不产生任何界面跳转。属实现约束，归 M-07 落实。

### 4.6 验收锚点

- `yima_items` 出现在纪要会话允许工具集内且可分发（M-07 验收 1）。
- `shell_execute`、`browser_use`、`memory_write` 在纪要会话仍被拒绝（分发前拦截，M-07 验收 2）。
- 两步流水线的落盘校验（`artifactExists`，`MeetingMinutesPipeline.swift:270`）与产物路径不变（M-07 验收 3）。

## 5. 契约四：iCloud 同步

### 5.1 结论

同步范围限定为**标签**与**行动确认态**两类数据；两者都采用**本机优先（local-first）**：本机写入永远先落本地，同步是尽力而为的镜像，**同步失败不阻断本机使用**。标签随既有公开文档镜像同步，行动确认态新增一份确认文档并纳入同一镜像层，**不引入新的同步引擎**。

### 5.2 标签同步

- **落点**：标签内嵌于转写文档（`TranscriptDocumentV1.tags`），转写文档本就由 `PublicDocumentiCloudMirror` 镜像到公开 iCloud 容器（`speech_note/speech_note/Features/Documents/PublicDocumentiCloudMirror.swift`），因此**标签无需单独的同步通道**，随转写文档 JSON/Markdown 一起同步。
- **开关**：受既有 `OnboardingPreferences().documentSyncEnabled` 控制（`PublicDocumentiCloudMirror.swift:37`），用户未开启时回退本机（`destination: .localOnly`）。
- **方向**：双向。本机发布 → 镜像到 iCloud；其他设备的 iCloud 变更由文件同步回拉，App 在 `refresh()` 时读回本地转写文档，标签随文档更新。
- **冲突**：沿用 `replacePreservingConflicts`（`PublicDocumentiCloudMirror.swift:223-252`）——按 `revision` 比较，较新 revision 占规范名，另一方保留为冲突副本，不静默覆盖任何一方。
- **离线规则**：镜像失败降级为 `localOnly`，通过 `DocumentSyncAttention` / `DocumentSyncStatusCenter` 提示（`DocumentSyncAttention.swift:188-238`）；`blocksLocalRecording == false`，标签录入与筛选在本机始终可用。

### 5.3 行动确认态同步

- **落点**：新增一份**每录音一份**的确认文档，写入公开 `VoiceContext` 目录并纳入既有 `PublicDocumentiCloudMirror` 镜像，建议路径 `Generated/<recordingID>/action-confirmations.json`（与产物同目录，命名与 `MeetingMinutesRuntime` 的 `generatedRoot` 对齐）。**不做**第二套同步引擎，不把确认态塞进 Yima 本地 SQLite 作为同步源。
- **内容**：`recording_id`、来源 `revision`、候选数组（候选内容、`request_id`、创建后的待办 ID/回执、状态：待确认/已创建/失败/已删除）、`updated_at`。仅记录确认结果，不重复存候选原文（原文在纪要正文）。
- **方向**：本机确认动作生成/更新该文档 → 镜像到 iCloud；其他设备的确认文档由文件同步回拉。确认是**追加式**的（新候选用新 `request_id`），天然降低冲突概率。
- **冲突规则**：以**每录音**为合并单元，按 `updated_at` + `revision` 取较新者为准；若两侧都有独立变更，保留双方副本并提示 `needs_attention`，**不静默覆盖**；合并时按 `request_id` 去重，同一 `request_id` 只保留一个结果。
- **离线规则**：确认动作先写本机、再尽力镜像；镜像失败仅记录 attention，**不回滚本机确认结果**，用户可继续在其他设备确认，冲突在下次同步时按上述规则处理。
- **范围边界**：本契约只承诺标签与行动确认态的同步；录音音频、精修稿、纪要产物的既有镜像行为不变，**不新增**其同步语义承诺。

### 5.4 验收锚点

- 标签与行动确认态仅本机存储并启用 iCloud 同步（M-08 验收 1）。
- 离线或同步失败时本机仍可打标签、确认行动，数据不丢失（M-08 验收 2）。
- 冲突有明确规则（不静默覆盖、不丢数据）且可验证（M-08 验收 3）。

## 6. 契约五：来源回跳与状态数据

### 6.1 结论

纪要正文关键内容到逐字稿的回跳，采用**结构化旁车文件** `Generated/<recordingID>/source-index.json` 作为映射契约，每条映射锚定**来源录音 ID + 逐字稿 `segment_id` + 时间偏移**，并携带 `recording_id` + `revision`；两步覆盖状态**唯一来源是产物文件头的 `来源 revision：<数字>`**，`minutes-state.json` 现状未被写入、不作为状态来源。

### 6.2 来源回跳映射契约

**载体选择**：不改变既有 Markdown 产物契约（`polished-transcript.md`、`meeting-minutes.md` 不变），改为由第二步运行额外写一份旁车 `source-index.json`。理由：Markdown 是给人看的文档，机读映射独立成文件更易校验、解析和版本演进，且不污染正文。

**文件结构**（每录音一份）：

```json
{
  "schema": "voice-context/minutes-source-index@1",
  "recording_id": "<uuid>",
  "revision": 3,
  "template_slug": "default-meeting-minutes",
  "generated_at": "2026-11-16T10:00:00+08:00",
  "entries": [
    {
      "section": "决定",
      "item": 1,
      "excerpt": "……关键内容原话……",
      "recording_id": "<uuid>",
      "segment_id": "<segment uuid>",
      "offset_milliseconds": 184200,
      "time_minute": 3
    }
  ]
}
```

**字段约定**：

- `recording_id` + `revision`：映射来源的录音与逐字稿版本，必须与精修稿/纪要文件头一致。
- `segment_id` + `offset_milliseconds`：锚定**原始逐字稿**（`TranscriptDocumentV1.Segment`，`TranscriptDocumentV1.swift:168`，字段 `id` 与 `offset_milliseconds`）。回跳目标就是该录音的逐字稿视图中的该片段。
- `time_minute`：精修稿段首 `[03 分]` 标记，用于人读辅助；精修稿不保留逐句时间戳，故**不能**用精修稿反推逐句定位，必须回指 `segment_id`。
- 一条关键内容可对应多个 `entries`（跨段落证据）；无对应片段时不得虚构 `segment_id`。

**回跳落点**：复用既有逐字稿跳转机制。搜索跳转已通过 `RecordingDestination(recordingID:highlightQuery:scrollToSegmentID:)`（`ContentView.swift:327`）→ `RecordingDetailView`（`scrollToSegmentID`，`RecordingDetailView.swift:18`、:2110）实现。回跳即构造同一 `RecordingDestination`（`recordingID` + `scrollToSegmentID = entry.segment_id`）。归属 **M-04（纪要正文结构化渲染与来源回跳）**。

**生成约束**：第二步 prompt（`MeetingMinutesPrompt.minutes`，`Integration/App/MeetingMinutesPrompt.swift:77`）需新增一条：除 `meeting-minutes.md` 外，用 `file_write` 写 `source-index.json`，`segment_id`/`offset_milliseconds` 必须取自来源逐字稿，不得编造。文档不存在或解析失败时，正文仍可读，来源回跳入口禁用并说明。

### 6.3 两步覆盖状态的数据来源

- **唯一来源**：`MeetingMinutesPipeline.Status`（`MeetingMinutesPipeline.swift:53-68`）由**读取产物文件头**推导：
  - `transcriptRevision`：当前逐字稿版本，来自 `VoiceRecordingWorkspace.transcriptRevision(recordingID:)`（`MeetingMinutesPipeline.swift:94`、:135）。
  - `polishedRevision` / `minutesRevision`：从 `polished-transcript.md` / `meeting-minutes.md` 头部解析 `来源 revision：<数字>`，由 `MeetingMinutesRuntime.sourceRevision(in:)`（`MeetingMinutesRuntime.swift:92-102`）完成。
  - `polishedCurrent = hasPolished && polishedRevision == transcriptRevision`；`minutesCurrent = hasMinutes && minutesRevision == transcriptRevision`。
- **`minutes-state.json` 的现状**：`MeetingMinutesRuntime.stateFileName`（`MeetingMinutesRuntime.swift:39`）已声明，但全仓库**无任何写入方**（已检索确认）。结论：**不把它作为覆盖状态来源**，本轮不新增写入，避免引入第二份状态导致双源不一致。契约上以产物头为唯一事实来源。
- **风险标注**：`minutes-state.json` 是"已声明、未使用"的常量（见第 10 节 R-05），是否在 M-03 中删除或改为真正写入，由 M-03 实现时二选一，但**状态判定必须以产物头为准**。
- 归属：状态显式化与按需重跑归 **M-03**；来源回跳渲染归 **M-04**。

## 7. 数据模型

| 数据 | 载体 / 类型 | 读写方 | 唯一来源 |
| --- | --- | --- | --- |
| 录音标签 | `TranscriptDocumentV1.tags: [String]` | 标签编辑（`EditRecordingMetadataSheet`）写；筛选/详情/搜索读 | 转写文档 |
| 标签规范化 | `TranscriptDocumentEdits.normalizedTags` | 编辑链路 | trim + 顺序去重 |
| 录音标签表 | `RecordingCoreModel.recordingTags: [UUID: [String]]` | `refresh()` 重建，筛选读 | 本地全文索引 `tags` 列 |
| 标签筛选 | `RecordingFilterCriteria.tagFilter: RecordingTagFilter` | 筛选 Sheet 写，`matches` 读 | UI 选择 |
| 行动候选 | 纪要正文 `## 行动项` 解析 | 建议区读 | 纪要正文 |
| 冻结快照 | 候选字段 + `request_id` | UI 确认时构造 | UI 确认动作 |
| 事项 | `YimaTodo` / `YimaEvent`（`YimaItemsRepository.swift:25/4`） | `yima_items` → `YimaItemsStore` | 本地 SQLite |
| 创建幂等收据 | `YimaCreationReceipt(id:payload:)`（:46） | `YimaItemsStore.createTodo/createEvent` | `request_id` 键 |
| 来源映射 | `Generated/<recordingID>/source-index.json` | 第二步运行写，回跳读 | 来源逐字稿 `segment_id` |
| 覆盖状态 | `MeetingMinutesPipeline.Status` | 流水线读产物头 | 产物头 `来源 revision：N` |
| 行动确认态 | `Generated/<recordingID>/action-confirmations.json` | 确认动作写，同步镜像 | 本机确认结果 |

## 8. 接口

### 8.1 标签筛选接口

- `RecordingFilterCriteria.tagFilter` / `matches(recording:tags:folderID:calendar:)` / `isFiltered` / `activeFilterSummaryCount`（`RecordingFilterModel.swift`）。
- `RecordingCoreModel.recordingTags: [UUID: [String]]`、`RecordingCoreModel.availableTags: [String]`（新增，M-05）。
- `TranscriptDocumentStore.tags(forRecordingIDs:) throws -> [UUID: [String]]`（新增只读方法，M-05）。
- `RecordingFilterSheet` 新增「标签」Section（M-05）。

### 8.2 行动确认接口

- `YimaItemsAgentTool.definition`（已存在，`YimaItemsAgentTool.swift:5-31`）：`yima_items` 的 `create` 需要 `request_id`（新 UUID）、`title`、`kind = "todo"`、`meeting_id` / `recording_id`、`evidence`。
- `YimaItemsAgentTool.execute(_:sessionID:store:allowsPresentation:)`（:33）：纪要运行以 `allowsPresentation = false` 调用。
- `YimaItemsStore.createTodo(_:requestID:) throws -> String`（`YimaItemsStore.swift:78`）：幂等与 payload 一致性校验入口。
- `YimaItemsStore.meetingForRecording(_:)`（:46）、`linkRecording(_:meetingID:)`（:135）：候选到会议的关联。

### 8.3 运行时工具面接口

- `MeetingMinutesRuntime.allowedTools`（新增 `yima_items`）、`blockedTools`（不变）。
- `AgentRuntimePolicies.register(source: MeetingMinutesRuntime.source, ...)`（`VoiceAgentConfiguration.swift:21`）：仅引用上述常量，注册代码不变。

### 8.4 同步接口

- `PublicDocumentiCloudMirror.mirror(publishResult:documentState:)`（`PublicDocumentiCloudMirror.swift:69`）：标签随转写文档、行动确认态随新增确认文档走同一镜像。
- `DocumentSyncStatusCenter.record(...)`（`DocumentSyncAttention.swift:201`）：同步失败提示。
- `PublicDocumentiCloudMirror.Configuration.atomicWriter`（:32）：确认文档镜像可注入原子写以便测试。

### 8.5 来源回跳接口

- `MeetingMinutesRuntime.sourceRevision(in:)`（`MeetingMinutesRuntime.swift:92`）：产物头 revision 解析。
- `MeetingMinutesPrompt.minutes(recordingID:)`（`MeetingMinutesPrompt.swift:77`）：新增 `source-index.json` 写入要求。
- `RecordingDestination(recordingID:highlightQuery:scrollToSegmentID:)`（`ContentView.swift:327`）：回跳目标构造。

## 9. 状态与恢复

| 状态 | 判定来源 | 表现 | 恢复动作 |
| --- | --- | --- | --- |
| 无逐字稿 | 无转写文档 | 不生成空纪要 | 先完成转写 |
| 精修稿已覆盖 / 落后 | `polishedRevision` vs `transcriptRevision` | 分别显示 | 只重跑精修 |
| 纪要已覆盖 / 落后 | `minutesRevision` vs `transcriptRevision` | 分别显示 | 只重跑第二步 |
| 处理中 | `MeetingMinutesPipeline.Phase.isRunning` | 真实阶段文案，不造百分比 | 等待或取消 |
| 某步取消/超时/无产物 | `artifactExists`（`MeetingMinutesPipeline.swift:270`） | 保留已写入内容并说明 | 重试缺失步骤 |
| 重复发起 | `inFlight`（:104） | 提示已有任务在执行 | 等待当前任务结束 |
| 行动部分失败 | 逐项回执 + `request_id` 收据 | 保留候选，只重试失败项 | 同 `request_id` + 同 payload 重试 |
| 同步失败 | `DocumentSyncAttention` | 本机仍可用，提示 | 下次刷新重试镜像 |
| 来源已删除 | `source-index.json` 指向的录音不存在 | 保留派生结果，回跳禁用 | 用户重新录音后重新整理 |
| 无标签 | `tags` 为空 | 默认列表可见，无隔离区 | 用户主动打标签 |

## 10. 风险与待确认

- **R-01（工具面，低）**：`yima_items` 允许纪要会话创建待办，若模型在 prompt 之外自行扩展调用其他动作（`update`/`delete`/`complete`），工具面本身无法逐动作限制。缓解：`yima_items` 描述已声明"Only create/delete when the user authorizes that specific action"，且纪要确认 prompt 只授权本次所选候选的 `create`；验收需核对纪要会话内不出现未授权动作。**待办归属：M-07 在走查中核对。**
- **R-02（标签来源，低-中）**：`recordingTags` 依赖本地全文索引的 `tags` 列，若索引行缺失或未 `reconcile`，标签筛选会漏标。缓解：`tags(forRecordingIDs:)` 在索引缺行时回退解码 JSON 的 `tags`，且 `refresh()` 会触发 `reconcileSearchIndex`（`RecordingCoreModel.swift:2763`）。**待办归属：M-05 实现并补一条契约测试。**
- **R-03（同步冲突，中）**：行动确认态的多设备并发确认可能产生双副本。缓解：按 `request_id` 去重、较新者为准、冲突保留双方并提示，不静默覆盖。**待办归属：M-08 补冲突用例验证。**
- **R-04（来源映射质量，中）**：`source-index.json` 由模型生成，可能存在 `segment_id` 编造或缺失。缓解：回跳仅在 `segment_id` 有效且存在时启用，否则禁用并说明；不把不可信映射渲染成可跳链接。**待办归属：M-04 实现校验与降级。**
- **R-05（`minutes-state.json`，低）**：该常量已声明但无写入方，属未启用死代码。**结论：本轮不新增写入、不作为状态来源**；是否删除或改为真正写入由 M-03 二选一，状态判定始终以产物头为准。**待办归属：M-03 处理。**
- **R-06（真机，约束）**：任何真机运行需用户明确授权，禁止 iOS Simulator。**待办归属：M-10。**
- **R-07（建议页交互，中）**：候选勾选/核对/部分失败回执的具体控件与文案未在本文档固化。**待办归属：M-06 结合原型走查确定（不阻塞本设计契约）。**

## 11. 与任务清单的对应

| 契约 | 主要实现归属 |
| --- | --- |
| 一 标签筛选落点 | M-05 |
| 二 行动确认调用路径 | M-06（工具面 M-07） |
| 三 工具面扩展 | M-07 |
| 四 iCloud 同步 | M-08 |
| 五 来源回跳与状态数据 | M-04（状态 M-03） |
