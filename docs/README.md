# 一芥伙伴 · Yima 文档

本目录保存一芥伙伴（Yima）的产品、设计和工程文档；历史 VoiceContext / 听记文档继续保留。文档中的产品边界以 PRD 为准，PM 看板用于跟踪需求、任务、依赖和里程碑。

## 产品文档

- [DSH 远程聊天接入](./design/dsh-remote-chat.md)：2026-10-22 已实现聊天首页 header 切换本机/DSH 服务，复用聊天页面，通过 Tailscale 接入远程会话；[实施检查](./testing/dsh-remote-chat.md)记录编译与真实只读连接验证，完整真机对话待授权验收。

- [小蓝总管与专业伙伴：设计及改造方案](./design/xiaolan-specialist-partners.md)：2026-10-20 角色及权限方向已确认，包含美食/故事伙伴的独立上下文、长期记忆与单聊、小蓝统一交付、伙伴业务弹窗和小蓝独有页面跳转；分阶段任务与验收已整理，架构改造尚未开始。

- [美食地图：地点收藏与标签](./design/food-map.md)：2026-10-20 原型已认可，原生地图、本地收藏与标签、苹果地图导航及小蓝语音工具已接入；[实施检查与真机验收](./testing/food-map.md)记录验证边界，[原型](./design/food-map-prototype/index.html)保留作设计参考。

- [儿童故事机与锁屏小蓝](./design/children-story-player.md)：2026-10-18 用户确认本轮功能测试通过，涵盖故事库/播放、优先唤醒、完播回传、锁屏完整智能体及录音互斥；见第 17 节收尾记录。

- [共用 Agent 运行时与策略](./architecture/agent-runtime-policies.md)：配置、执行与语音适配边界，既有 spawn/notice 复用及架构验收。
- [小蓝与 Yima 的智能体分工](./design/xiaolan-yima-agent-roles.md)：独立身份、提示词、会话及 `answer_user` 交付约束，共用运行时与独立策略，复杂任务由子任务 notice 唤醒原会话。
- [小蓝语音模式：拓展入口与 App 内导航](./design/xiaolan-fullscreen.md)：2026-10-17 已实现拓展入口、录音互斥、全局路由及四类内容预览；见[开发交付记录](./testing/xiaolan-voice-delivery.md)。[可点击界面稿](./design/xiaolan-fullscreen-prototype/README.md)仅用于入口与提示设计参考。

- [CRM 首版：单人本地客户管理](./design/crm-local-first.md)：2026-10-16 设计草案，覆盖公司、客户与通讯录、商机、任务/日历来源关联、会议纪要沟通和图片往来时间轴；message 文本/截图导入为 P2。[可点击 H5 原型](./design/crm-local-first-prototype/README.md)重点验证首页、客户详情、商机详情和往来流程。

- [会议录音中的语音助手](./design/meeting-voice-assistant.md)：2026-10-11 首版范围，关键词唤起、当前会议上下文、既有 Agent 工具执行与录音期间 TTS 回复；记录显式开启、历史转写去重和真机验收边界。

- [免费转写与魔搭按需模型下载](./design/free-transcription-model-download.md)：2026-10-09 产品调整方案，取消内购与试用门禁、模型安装后主动后台下载；记录四工件兼容、旧用户升级、下载流程和交付验收，尚未实施代码。

- [2026-10-09 进展与下一步计划](./planning/2026-10-09-progress-and-next-steps.md)：按已推送的 `1853327` 核对本地事项、导航修复、录音反馈及 AI 闭环的实际交付；同步既有 Plane 项目，区分实现、验收与发布，按依赖排列下一步工作。

- [统一界面语言与 token](./design/interface-language.md)：2026-10-02 确认，2026-10-03 核心页面已接入共享字体／间距／颜色角色及字号兼容策略；沿用项目级 [`DESIGN.md`](../DESIGN.md)。[验收记录](./testing/interface-language.md)区分编译、策略检查与真机走查。

- [录音、AI 整理与行动事项闭环 PRD](./PRD-recording-ai-actions.md)：2026-10-02 需求池草案；F01–F08 覆盖文稿保护与完整性、来源版本、纪要与导图、行动确认、系统提醒关联及删除隐私。配套[交付任务清单](./design/recording-ai-actions-delivery.md)按交互设计、代码开发和测试验收拆分，Plane 沿用听记 / TINGJI 项目。

- [产品身份与定位](./design/product-identity.md)：一芥伙伴 / Yima，手机上的个人助手（Personal Agent），命名及升级兼容性约定。

- [个人智能体融合设计](./design/personal-agent-integration.md)：PM `#85`；已实现首轮工程融合，记录产品身份、完整 Agent 工程方向、四 Tab、录音优先和系统提醒事项，以及仍待真机验收的边界。涉及新范围时按此增补，v1 文档保留历史基线。
- [VoiceContext v1 产品需求文档（PRD）](./PRD.md)：v1 产品边界、用户流程、信息架构、页面清单、状态矩阵、功能需求、验收标准，以及原型任务 `#39` / `#40` 的输入与交付定义。
- [消费级对标增补 PRD](./PRD-consumer-parity-addendum.md)：相对离线转写竞品的增补需求（执行基线；含首次打开起 72 小时试用、文件夹 iCloud、视频无上限、v1 不做 Share Extension）。
- [v1 信息架构与低保真原型](./design/v1/information-architecture.md)：已通过的统一 Recording 页面树、流程、状态矩阵与可点击低保真交付。
- [v1 设计系统与高保真原型](./design/v1/design-system.md)：个人语言记事本、多人对话与会议共用的视觉 token、语音胶囊、音频播放器、SwiftUI 标注、无障碍要求与高保真原型入口。
- [0.1.0 录音核心设计](./architecture/recording-core.md)：可靠采集、60 秒 AudioChunk、journal、恢复、gap 与音频保留边界。
- [0.2.0 分钟级增量转写设计](./architecture/incremental-transcription.md)：closed chunk 立即入队、跨 chunk carry/source ranges、前后台门禁、录音与处理解耦及幂等恢复。
- [generate-meeting-minutes Codex Skill](./features/generate-meeting-minutes-skill.md)：公开 VoiceContext Skill/模板导出、Mac Codex 安装与端到端验证（`#33`）。
- [会议纪要两步流水线（App 内）](./features/meeting-minutes-pipeline.md)：按逐字稿先精修再出纪要，两步跑在只读写文本的最简运行时（无 shell、无浏览器、无联网检索），产物落在 `Generated/<recordingID>/`；2026-11-16 真机已整理出精修逐字稿。
- [听记 1.0 App Store 发布设计与提交清单](./release/1.0-app-store-submission.md)：首发永久解锁定价、商店元数据、隐私合规、审核说明与手动发布验收。

## 工程导航

- [OpenMinis v1.13 合并记录](./architecture/openminis-v1.13-integration.md)：合入范围、冲突处理、依赖重建和验证边界。

- [OpenMinis 上游维护约定](./architecture/openminis-upstream.md)：单仓开发、历史来源、直接上游及更新流程。

- [开发版、TestFlight 与正式版切换](./release/build-variants-and-release.md)：Scheme 与 Bundle ID 选择、数据隔离、版本号来源、Release 归档及发布流程。
- [个人智能体融合工程](../Integration/README.md)：workspace、容器映射、完整能力清单、构建命令和验证记录。

- [工程目录说明](./architecture/project-structure.md)：融合后的 Phone、录音与 Integration 模块边界，工程生成、版本同步、资源缓存及新增文件规则。

## 文档约定

- PRD 是产品范围和交互输入的仓库内单一事实源。
- PM 需求与任务使用 `#编号` 标识；修改产品范围时，需要同时更新 PRD 和对应 PM 条目。
- 原型、UI/UX 和设计走查产物后续统一放在 `docs/design/v1/`。
- 工程实现与 PRD 不一致时，不允许静默选择其中一方；先记录差异，再由产品负责人确认。

## PM 任务读取注意

`project-items list` 是摘要视图，会省略任务说明和验收标准。执行任务前必须使用详情和关系图命令：

```bash
/Users/scott/Documents/01-开发项目/1agents/1agents_app/build/1agents project-items get '#39' --json
/Users/scott/Documents/01-开发项目/1agents/1agents_app/build/1agents project-items graph '#39' --json
/Users/scott/Documents/01-开发项目/1agents/1agents_app/build/1agents project-items get '#40' --json
/Users/scott/Documents/01-开发项目/1agents/1agents_app/build/1agents project-items graph '#40' --json
```

对 `#39`，详情应包含 `docs/PRD.md` 输入、四类仓库内设计产物和独立验收标准；关系图应显示 `#39 → #38`，以及后续 `#40 → #39`。对 `#40`，以 `docs/design/v1/design-system.md` 和 `docs/design/v1/prototype/` 为高保真交付事实，并确认后续 `#41` 仍依赖 `#40`。
