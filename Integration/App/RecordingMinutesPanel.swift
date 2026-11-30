import Foundation
import SwiftUI
import VoiceRecording

/// Per-candidate creation result, shown as a receipt in the workspace.
private enum ActionOutcome: Equatable {
    case created(String)
    case failed(String)

    var isCreated: Bool { if case .created = self { return true } else { return false } }
    var isFailed: Bool { if case .failed = self { return true } else { return false } }
}

/// A candidate frozen into the exact `yima_items` create arguments at the
/// confirm tap. The payload is not rebuilt on retry, so a retry reuses the same
/// `request_id` and the same field values instead of silently changing them.
private struct FrozenAction: Identifiable {
    let id: String
    let requestID: String
    let args: [String: Any]
    let title: String
}

/// Unified minutes workspace for one recording, presented as a system Sheet.
///
/// The coverage status, actions, body and generated artifacts all live on this
/// screen. The minutes body is shown by default and the polished transcript is
/// reached with a button; the artifact files stay previewable here, so the old
/// standalone artifact sheet is no longer opened.
struct RecordingMinutesPanel: View {
    let recordingID: UUID
    @ObservedObject private var minutes = MeetingMinutesPipeline.shared
    @State private var polishedText: String?
    @State private var minutesText: String?
    @State private var segmentLocations: [VoiceRecordingWorkspace.TranscriptSegmentLocation] = []
    @State private var bodyTab: BodyTab = .minutes
    @State private var conversationOpen = false
    @State private var minutesDocument: MeetingMinutesDocument?
    @State private var selectedActionIDs: Set<String> = []
    @State private var actionResults: [String: ActionOutcome] = [:]
    @State private var frozenActions: [String: FrozenAction] = [:]
    @State private var restoredConfirmations = false
    @State private var reviewPresented = false
    @State private var isCreatingActions = false
    @Environment(\.dismiss) private var dismiss

    private enum BodyTab: String, CaseIterable, Identifiable {
        case minutes
        case polished

        var id: String { rawValue }

        var title: String {
            switch self {
            case .minutes: return "纪要正文"
            case .polished: return "精修稿"
            }
        }
    }

    private var status: MeetingMinutesPipeline.Status {
        minutes.status(for: recordingID)
    }

    private var phase: MeetingMinutesPipeline.Phase? {
        guard let run = minutes.run, run.recordingID == recordingID.uuidString else { return nil }
        return run.phase
    }

    private var isPolishing: Bool {
        phase?.isRunning == true && phase == .polishing
    }

    private var isGeneratingMinutes: Bool {
        phase?.isRunning == true && phase == .minutes
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: YimaDesign.Layout.sectionGap) {
                statusSection
                actionSection
                bodySection
                actionsSuggestionSection
                artifactsSection
            }
            .padding(YimaDesign.Layout.pageInset)
        }
        .background(YimaDesign.Color.canvas)
        .task(id: recordingID) { await reload() }
        .onChange(of: minutes.run?.phase) { _, _ in Task { await reload() } }
        .onChange(of: minutesText) { _, _ in resetActionState() }
        .sheet(isPresented: $reviewPresented) {
            MinutesActionReviewSheet(
                candidates: (actionCandidates ?? []).filter { selectedActionIDs.contains($0.id) },
                results: actionResults,
                isCreating: isCreatingActions,
                onConfirm: { confirmActions() },
                onRetryFailed: { retryFailedActions() },
                onDismiss: { reviewPresented = false }
            )
        }
    }

    private var statusSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("状态")
                .font(YimaDesign.Typography.section)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, YimaDesign.Space.sm)

            statusRow(title: "逐字稿版本", value: revisionText)
            Divider()
            statusRow(title: "精修稿", value: polishedStatusText)
            Divider()
            statusRow(title: "会议纪要", value: minutesStatusText)

            if let phase {
                Divider()
                HStack(alignment: .top, spacing: YimaDesign.Space.sm) {
                    if phase.isRunning { ProgressView().controlSize(.small) }
                    Text(phase.message)
                        .font(YimaDesign.Typography.compactMetadata)
                        .foregroundStyle(YimaDesign.Color.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, YimaDesign.Space.sm)
            }
        }
    }

    private func statusRow(title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(YimaDesign.Typography.metadata)
                .foregroundStyle(YimaDesign.Color.muted)
            Spacer(minLength: YimaDesign.Space.sm)
            Text(value)
                .font(YimaDesign.Typography.metadata.weight(.medium))
                .foregroundStyle(YimaDesign.Color.ink)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, YimaDesign.Space.sm)
    }

    private var actionSection: some View {
        VStack(alignment: .leading, spacing: YimaDesign.Space.sm) {
            Text("操作")
                .font(YimaDesign.Typography.section)
                .accessibilityAddTraits(.isHeader)

            HStack(spacing: YimaDesign.Space.sm) {
                Button(actionTitle) { startMinutes() }
                    .buttonStyle(.borderedProminent)
                    .tint(YimaDesign.Color.ink)
                    .frame(minHeight: YimaDesign.Layout.hitTarget)
                    .disabled(phase?.isRunning == true || status.minutesCurrent)
                if status.hasPolished || status.hasMinutes {
                    Button("强制重新生成") {
                        MeetingMinutesPipeline.shared.start(recordingID: recordingID, force: true)
                    }
                    .buttonStyle(.bordered)
                    .frame(minHeight: YimaDesign.Layout.hitTarget)
                    .disabled(phase?.isRunning == true)
                }
            }

            if let hint = rerunHint {
                Text(hint)
                    .font(YimaDesign.Typography.compactMetadata)
                    .foregroundStyle(YimaDesign.Color.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button(conversationOpen ? "收起整理对话" : "查看整理对话") {
                conversationOpen.toggle()
            }
            .font(YimaDesign.Typography.metadata)
            .frame(minHeight: YimaDesign.Layout.hitTarget)
            .buttonStyle(.plain)

            if conversationOpen {
                RecordingMinutesProgress(recordingID: recordingID.uuidString)
            }
        }
    }

    private var bodySection: some View {
        VStack(alignment: .leading, spacing: YimaDesign.Space.md) {
            Text("正文")
                .font(YimaDesign.Typography.section)
                .accessibilityAddTraits(.isHeader)

            Picker("正文内容", selection: $bodyTab) {
                ForEach(BodyTab.allCases) { tab in
                    Text(tab.title).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("正文切换")

            bodyText
        }
    }

    @ViewBuilder
    private var bodyText: some View {
        let hasContent = bodyTab == .minutes ? status.hasMinutes : status.hasPolished
        if bodyTab == .minutes, let document = minutesDocument, !document.isEmpty {
            MinutesStructuredBody(document: document, onJumpToTranscript: jumpToTranscript)
        } else if let text = (bodyTab == .minutes ? minutesText : polishedText), !text.isEmpty {
            Text(text)
                .font(YimaDesign.Typography.body)
                .foregroundStyle(YimaDesign.Color.ink)
                .lineSpacing(YimaDesign.Document.lineSpacing)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if hasContent {
            Text("产物文件存在，但暂时读不出来。")
                .font(YimaDesign.Typography.compactMetadata)
                .foregroundStyle(YimaDesign.Color.muted)
        } else {
            Text(bodyTab == .minutes ? "还没有会议纪要正文，可先整理生成。" : "还没有精修稿，可先整理生成。")
                .font(YimaDesign.Typography.compactMetadata)
                .foregroundStyle(YimaDesign.Color.muted)
        }
    }

    /// Leaves the workspace and opens the recording's transcript at the
    /// segment a source excerpt points at, if one was resolved.
    private func jumpToTranscript(_ segmentID: UUID) {
        RecordingNavigationBridge.shared.perform(
            id: UUID(),
            routeID: "recording.detail",
            params: [
                "recording_id": recordingID.uuidString,
                "scroll_to_segment_id": segmentID.uuidString,
            ],
            requiresReceipt: false
        )
        dismiss()
    }

    private var artifactsSection: some View {
        VStack(alignment: .leading, spacing: YimaDesign.Space.sm) {
            Text("产物文件")
                .font(YimaDesign.Typography.section)
                .accessibilityAddTraits(.isHeader)
            RecordingMinutesArtifacts(recordingID: recordingID.uuidString)
        }
    }

    /// Action candidates extracted from the minutes body. The confirmation loop
    /// is: default unchecked, review the selection, then create only the frozen
    /// snapshot in Yima local todos through the existing `yima_items` tool. An
    /// empty selection never reaches a write.
    @ViewBuilder
    private var actionsSuggestionSection: some View {
        if let candidates = actionCandidates, !candidates.isEmpty {
            VStack(alignment: .leading, spacing: YimaDesign.Space.sm) {
                Text("行动建议")
                    .font(YimaDesign.Typography.section)
                    .accessibilityAddTraits(.isHeader)
                Text("尚未创建 Yima 待办。勾选后核对并确认创建，仅本机保存。")
                    .font(YimaDesign.Typography.compactMetadata)
                    .foregroundStyle(YimaDesign.Color.muted)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(candidates) { candidate in
                    MinutesActionRow(
                        candidate: candidate,
                        isSelected: selectedActionIDs.contains(candidate.id),
                        outcome: actionResults[candidate.id],
                        onToggle: { toggleAction(candidate.id) }
                    )
                }
                Button("核对所选 \(selectedActionIDs.count) 项") { reviewPresented = true }
                    .buttonStyle(.borderedProminent)
                    .tint(YimaDesign.Color.ink)
                    .frame(minHeight: YimaDesign.Layout.hitTarget)
                    .disabled(selectedActionIDs.isEmpty || isCreatingActions)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var actionCandidates: [MeetingMinutesDocument.ActionCandidate]? {
        minutesDocument?.actions
    }

    private func toggleAction(_ id: String) {
        // A created item keeps its receipt and cannot be selected again.
        guard actionResults[id]?.isCreated != true, !isCreatingActions else { return }
        if selectedActionIDs.contains(id) { selectedActionIDs.remove(id) } else { selectedActionIDs.insert(id) }
        Task { await persistActionState() }
    }

    /// Freezes a candidate into the exact `yima_items` create arguments. Called
    /// once at confirm, and reused verbatim on retry.
    private func freezeAction(_ candidate: MeetingMinutesDocument.ActionCandidate) -> FrozenAction {
        freezeAction(candidate, requestID: UUID().uuidString)
    }

    /// Builds the frozen snapshot with an existing `request_id`, so a restore or
    /// retry reuses the same intent instead of minting a second one.
    private func freezeAction(_ candidate: MeetingMinutesDocument.ActionCandidate, requestID: String) -> FrozenAction {
        var args: [String: Any] = [
            "tool_title": candidate.title,
            "action": "create",
            "kind": "todo",
            "request_id": requestID,
            "title": candidate.title,
            "evidence": actionEvidence(candidate),
        ]
        if let owner = candidate.ownerText, !owner.isEmpty { args["notes"] = "负责人：\(owner)" }
        if let due = Self.isoDue(candidate.dueText) { args["due"] = due }
        if let meetingID = YimaItemsStore.shared.meetingForRecording(recordingID.uuidString)?.id {
            args["meeting_id"] = meetingID
        }
        return FrozenAction(id: candidate.id, requestID: requestID, args: args, title: candidate.title)
    }

    /// Evidence carries the action's source excerpt plus `recording_id` and
    /// `revision`; it never invents a time position the minutes did not give.
    private func actionEvidence(_ candidate: MeetingMinutesDocument.ActionCandidate) -> String {
        let sourceID = minutesDocument?.recordingIDText ?? recordingID.uuidString
        let revision = status.transcriptRevision ?? minutesDocument?.revision
        var parts = ["行动建议：\(candidate.title)", "recording_id：\(sourceID)"]
        if let revision { parts.append("revision：\(revision)") }
        return parts.joined(separator: "；")
    }

    /// Only a complete ISO8601 date/time with an explicit UTC offset is accepted
    /// as a due date; a relative or partial date in the minutes is never guessed.
    private static func isoDue(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let pattern = "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\\.[0-9]+)?(Z|[+-][0-9]{2}:[0-9]{2})$"
        let range = NSRange(location: 0, length: text.utf16.count)
        guard (try? NSRegularExpression(pattern: pattern).firstMatch(in: text, range: range)) != nil else { return nil }
        return text
    }

    /// Creates the selected candidates. The snapshot built at this instant is
    /// the only thing authorized; an empty selection is a no-op.
    private func confirmActions() {
        guard !selectedActionIDs.isEmpty, !isCreatingActions else { return }
        let candidates = (actionCandidates ?? []).filter { selectedActionIDs.contains($0.id) }
        guard !candidates.isEmpty else { return }
        isCreatingActions = true
        defer { isCreatingActions = false }
        for candidate in candidates {
            let snapshot = frozenActions[candidate.id] ?? freezeAction(candidate)
            frozenActions[candidate.id] = snapshot
            actionResults[candidate.id] = createAction(snapshot)
            if actionResults[candidate.id]?.isCreated == true { selectedActionIDs.remove(candidate.id) }
        }
        maybeDismissReview()
        Task { await persistActionState() }
    }

    /// Retries only the failed items. The frozen `request_id` is queried first
    /// so an unclear result is resolved instead of being created a second time.
    private func retryFailedActions() {
        let failed = (actionCandidates ?? []).filter { actionResults[$0.id]?.isFailed == true }
        guard !failed.isEmpty, !isCreatingActions else { return }
        isCreatingActions = true
        defer { isCreatingActions = false }
        for candidate in failed {
            let snapshot = frozenActions[candidate.id] ?? freezeAction(candidate)
            frozenActions[candidate.id] = snapshot
            actionResults[candidate.id] = retryAction(snapshot)
            if actionResults[candidate.id]?.isCreated == true { selectedActionIDs.remove(candidate.id) }
        }
        maybeDismissReview()
        Task { await persistActionState() }
    }

    private func createAction(_ snapshot: FrozenAction) -> ActionOutcome {
        let result = YimaItemsAgentTool.execute(snapshot.args, sessionID: nil, allowsPresentation: false)
        return result.success ? .created(result.output) : .failed(result.output)
    }

    private func retryAction(_ snapshot: FrozenAction) -> ActionOutcome {
        let query: [String: Any] = [
            "tool_title": "查询行动待办",
            "action": "get",
            "kind": "todo",
            "id": snapshot.requestID,
        ]
        let lookedUp = YimaItemsAgentTool.execute(query, sessionID: nil, allowsPresentation: false)
        if lookedUp.success { return .created(lookedUp.output) }
        return createAction(snapshot)
    }

    private func resetActionState() {
        selectedActionIDs = []
        actionResults = [:]
        frozenActions = [:]
        reviewPresented = false
        restoredConfirmations = false
        Task { await restoreConfirmations() }
    }

    /// Writes the current selection and per-candidate confirmation outcomes to
    /// the per-recording confirmation document. The write is local-first; a
    /// mirror failure only raises `needs_attention` and never rolls back a
    /// confirmed action.
    private func persistActionState() async {
        let candidates = actionCandidates ?? []
        guard !candidates.isEmpty else { return }
        var entries: [ActionConfirmationDocument.Entry] = []
        for candidate in candidates {
            let snapshot = frozenActions[candidate.id]
            switch actionResults[candidate.id] {
            case .created(let receipt):
                entries.append(.init(
                    title: candidate.title,
                    requestID: snapshot?.requestID,
                    todoID: snapshot?.requestID,
                    receipt: receipt,
                    status: .created
                ))
            case .failed(let message):
                entries.append(.init(
                    title: candidate.title,
                    requestID: snapshot?.requestID,
                    receipt: message,
                    status: .failed
                ))
            case nil:
                if selectedActionIDs.contains(candidate.id) {
                    entries.append(.init(title: candidate.title, requestID: snapshot?.requestID, status: .pending))
                } else {
                    entries.append(.init(title: candidate.title, requestID: snapshot?.requestID, status: .deleted))
                }
            }
        }
        let document = ActionConfirmationDocument(
            recordingID: recordingID.uuidString,
            sourceRevision: status.transcriptRevision ?? minutesDocument?.revision,
            entries: entries
        )
        await ActionConfirmationStore.shared.save(document, for: recordingID)
    }

    /// Reapplies the persisted selection and confirmation outcomes to the
    /// current candidates. Entries are matched by title, so a regenerated
    /// minutes body with the same action text keeps its confirmations.
    private func restoreConfirmations() async {
        guard !restoredConfirmations, let candidates = actionCandidates, !candidates.isEmpty else { return }
        restoredConfirmations = true
        guard let stored = await ActionConfirmationStore.shared.document(for: recordingID) else { return }
        for entry in stored.entries {
            guard let candidate = candidates.first(where: { $0.title == entry.title }) else { continue }
            switch entry.status {
            case .created:
                actionResults[candidate.id] = .created(entry.receipt ?? "本地已保存。")
                if let requestID = entry.requestID { frozenActions[candidate.id] = freezeAction(candidate, requestID: requestID) }
            case .failed:
                actionResults[candidate.id] = .failed(entry.receipt ?? "创建失败，可重试。")
                if let requestID = entry.requestID { frozenActions[candidate.id] = freezeAction(candidate, requestID: requestID) }
            case .pending:
                selectedActionIDs.insert(candidate.id)
                if let requestID = entry.requestID { frozenActions[candidate.id] = freezeAction(candidate, requestID: requestID) }
            case .deleted:
                break
            }
        }
    }

    private func maybeDismissReview() {
        let pending = (actionCandidates ?? []).contains { actionResults[$0.id]?.isCreated != true }
        if selectedActionIDs.isEmpty && !pending { reviewPresented = false }
    }

    private var actionTitle: String {
        if status.minutesCurrent { return "纪要已是最新" }
        if status.hasPolished || status.hasMinutes { return "重新整理" }
        return "整理并生成纪要"
    }

    /// Explains which steps the primary action will rerun, so the incremental
    /// rule is visible instead of hidden behind one "整理" button.
    private var rerunHint: String? {
        guard phase?.isRunning != true, !status.minutesCurrent else { return nil }
        if status.polishedCurrent {
            return "精修稿已覆盖当前逐字稿，重新整理只重跑第二步，不重复精修。"
        }
        if status.hasPolished {
            return "精修稿落后于当前逐字稿，重新整理会先重跑第一步，再重跑第二步。"
        }
        return "重新整理将依次完成精修与纪要两步。"
    }

    private var revisionText: String {
        if let revision = status.transcriptRevision { return "第 \(revision) 版" }
        return "暂无版本"
    }

    private func coverageText(isRunning: Bool, has: Bool, current: Bool) -> String {
        if isRunning { return "处理中" }
        if current { return "已覆盖当前逐字稿" }
        if has { return "落后于当前逐字稿" }
        return "尚无"
    }

    private var polishedStatusText: String {
        coverageText(isRunning: isPolishing, has: status.hasPolished, current: status.polishedCurrent)
    }

    private var minutesStatusText: String {
        coverageText(isRunning: isGeneratingMinutes, has: status.hasMinutes, current: status.minutesCurrent)
    }

    private func startMinutes() {
        guard AIChatViewModel.resolveLatestProviderTextEntry(store: ProviderConfigStore.shared) != nil else {
            NotificationCenter.default.post(name: Notification.Name("VoiceContext.minutesNeedModel"), object: nil)
            return
        }
        MeetingMinutesPipeline.shared.start(recordingID: recordingID)
    }

    private func reload() async {
        await minutes.refreshStatus(recordingID: recordingID)
        let current = minutes.status(for: recordingID)
        segmentLocations = (try? await VoiceRecordingWorkspace.shared.transcriptSegmentLocations(recordingID: recordingID)) ?? []
        let root = AIChatViewModel.minisSharedPersistentDir.resolvingSymlinksInPath()
            .appendingPathComponent("VoiceContext/Generated/\(recordingID.uuidString)")
        polishedText = current.hasPolished
            ? await readArtifact(at: root.appendingPathComponent(MeetingMinutesRuntime.polishedArtifactName))
            : nil
        minutesText = current.hasMinutes
            ? await readArtifact(at: root.appendingPathComponent(MeetingMinutesRuntime.minutesArtifactName))
            : nil
        minutesDocument = minutesText.map { MeetingMinutesDocument.parse($0, segments: segmentLocations) }
        await restoreConfirmations()
    }

    private func readArtifact(at url: URL) async -> String? {
        await Task.detached { try? String(contentsOf: url, encoding: .utf8) }.value
    }
}

/// Latest assistant reports from the minutes session, without leaving the recording.
struct RecordingMinutesProgress: View {
    let recordingID: String
    @State private var lines: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: YimaDesign.Space.sm) {
            if lines.isEmpty {
                Text("还没有可显示的整理进度。")
                    .font(YimaDesign.Typography.compactMetadata)
                    .foregroundStyle(YimaDesign.Color.muted)
            } else {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(YimaDesign.Typography.compactMetadata)
                        .foregroundStyle(YimaDesign.Color.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: recordingID) { await reload() }
    }

    private func reload() async {
        let title = "会议纪要 · \(recordingID.prefix(8))"
        lines = await Task.detached {
            let sessions = await ChatStore.shared.listSessions()
            guard let session = sessions.first(where: { $0.source == MeetingMinutesRuntime.source && $0.title == title }) else { return [] }
            return await ChatStore.shared.loadMessages(sessionId: session.id)
                .filter { $0.role == .assistant }
                .suffix(6)
                .compactMap { message -> String? in
                    let text = message.parts.compactMap { part -> String? in
                        if case .text(let value) = part { return value.trimmingCharacters(in: .whitespacesAndNewlines) }
                        return nil
                    }.joined(separator: "\n")
                    return text.isEmpty ? nil : text
                }
        }.value
    }
}

/// A parsed, render-ready view of a generated `meeting-minutes.md` file.
///
/// The parser only recognizes the template's section headings. A section that
/// is absent from the file is simply not rendered, so missing content is never
/// fabricated. Suspected identities and "待确认" owners keep the wording the
/// run wrote; the renderer never styles them as a confirmed conclusion.
struct MeetingMinutesDocument {
    struct Section: Identifiable {
        let id: String
        let title: String
        var lines: [String]
    }

    struct Excerpt: Identifiable {
        let id: String
        let text: String
        let timeText: String?
        /// The transcript segment the excerpt points at, or nil when nothing
        /// matched. A nil value keeps the jump control disabled.
        let segmentID: UUID?
    }

    let recordingIDText: String?
    let revision: Int?
    let sections: [Section]
    let excerpts: [Excerpt]

    /// True when the file carried none of the recognized sections, so the
    /// caller falls back to the plain text rather than showing an empty body.
    var isEmpty: Bool { sections.isEmpty && excerpts.isEmpty }

    /// Template headings mapped to the sections shown in the workspace.
    private static let headingToTitle: [String: String] = [
        "摘要": "主题摘要",
        "讨论要点": "讨论要点",
        "决定": "已明确决策",
        "行动项": "行动建议",
        "未决问题": "未解决问题",
        "参与人": "参与人",
    ]

    static func parse(_ markdown: String, segments: [VoiceRecordingWorkspace.TranscriptSegmentLocation]) -> MeetingMinutesDocument {
        var recordingIDText: String?
        var revision: Int?
        var sections: [Section] = []
        var excerptLines: [String] = []
        var currentIndex: Int?
        var inExcerpts = false

        for rawLine in markdown.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") {
                let heading = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                inExcerpts = heading == "来源摘录"
                guard let title = Self.headingToTitle[heading] else {
                    currentIndex = nil
                    continue
                }
                sections.append(Section(id: title, title: title, lines: []))
                currentIndex = sections.count - 1
                continue
            }
            if inExcerpts {
                if !line.isEmpty { excerptLines.append(Self.strippedBullet(line)) }
                continue
            }
            if let index = currentIndex, !line.isEmpty {
                sections[index].lines.append(line)
            } else if line.hasPrefix("- 来源 recording_id:") || line.hasPrefix("- 来源 recording_id：") {
                // The template writes an ASCII colon, the minutes prompt asks
                // for a fullwidth one; both must yield the bare id.
                recordingIDText = line.split(maxSplits: 1, whereSeparator: { $0 == ":" || $0 == "：" }).last
                    .map { $0.trimmingCharacters(in: .whitespaces) }
            } else if line.hasPrefix("- 来源 revision:") || line.hasPrefix("- 来源 revision：") {
                revision = MeetingMinutesRuntime.sourceRevision(in: line)
            }
        }

        let excerpts = excerptLines.enumerated().map { index, line in
            let offset = Self.timeOffsetMilliseconds(from: line)
            return Excerpt(
                id: "excerpt-\(index)",
                text: line,
                timeText: offset.map(Self.formatTime(_:)),
                segmentID: Self.matchSegment(text: line, offset: offset, segments: segments)
            )
        }
        return MeetingMinutesDocument(
            recordingIDText: recordingIDText,
            revision: revision,
            sections: sections.filter { !$0.lines.isEmpty },
            excerpts: excerpts
        )
    }

    /// Reads the `[03 分]` / `[3 分 12 秒]` marker or an `MM:SS` clock stamp.
    private static func timeOffsetMilliseconds(from text: String) -> Int? {
        let range = NSRange(location: 0, length: text.utf16.count)
        if let match = try? NSRegularExpression(
            pattern: "\\[\\s*(\\d{1,3})\\s*分(?:\\s*(\\d{1,2})\\s*秒)?\\s*\\]"
        ).firstMatch(in: text, range: range) {
            return capturedInt(match.range(at: 1), in: text) * 60_000
                + capturedInt(match.range(at: 2), in: text) * 1_000
        }
        if let match = try? NSRegularExpression(
            pattern: "(\\d{1,2}):(\\d{2})(?::(\\d{2}))?"
        ).firstMatch(in: text, range: range) {
            if match.range(at: 3).length != 0 {
                return capturedInt(match.range(at: 1), in: text) * 3_600_000
                    + capturedInt(match.range(at: 2), in: text) * 60_000
                    + capturedInt(match.range(at: 3), in: text) * 1_000
            }
            return capturedInt(match.range(at: 1), in: text) * 60_000
                + capturedInt(match.range(at: 2), in: text) * 1_000
        }
        return nil
    }

    private static func capturedInt(_ range: NSRange, in text: String) -> Int {
        guard range.length != 0, let swiftRange = Range(range, in: text) else { return 0 }
        return Int(text[swiftRange]) ?? 0
    }

    private static func formatTime(_ milliseconds: Int) -> String {
        let minutes = milliseconds / 60_000
        let seconds = (milliseconds % 60_000) / 1_000
        return seconds == 0 ? "\(minutes) 分" : "\(minutes) 分 \(seconds) 秒"
    }

    private static func strippedBullet(_ line: String) -> String {
        for prefix in ["- ", "* ", "+ "] where line.hasPrefix(prefix) {
            return String(line.dropFirst(prefix.count))
        }
        return line
    }

    /// Prefers the excerpt's time position; falls back to matching its wording
    /// against the transcript so a jump still works without a time marker.
    private static func matchSegment(text: String, offset: Int?, segments: [VoiceRecordingWorkspace.TranscriptSegmentLocation]) -> UUID? {
        if let offset, let nearest = segments.min(by: {
            abs($0.offsetMilliseconds - offset) < abs($1.offsetMilliseconds - offset)
        }) {
            return nearest.id
        }
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 4 else { return nil }
        if let hit = segments.first(where: { $0.text.localizedCaseInsensitiveContains(query) }) { return hit.id }
        if query.count > 6 {
            let prefix = String(query.prefix(6))
            if let hit = segments.first(where: { $0.text.localizedCaseInsensitiveContains(prefix) }) { return hit.id }
        }
        return nil
    }
}

extension MeetingMinutesDocument {
    /// One action candidate parsed from the minutes `## 行动项` section. A
    /// missing owner or due stays `nil`, so the view can show 待确认 instead of
    /// inventing a fact.
    struct ActionCandidate: Identifiable, Equatable {
        let id: String
        let title: String
        let ownerText: String?
        let dueText: String?
        let source: String
    }

    /// Parses the action section into candidates. A missing section yields no
    /// candidates, so the suggestions area is not shown at all.
    var actions: [ActionCandidate] {
        guard let section = sections.first(where: { $0.title == "行动建议" }) else { return [] }
        return section.lines.enumerated().compactMap { index, line in
            let title = Self.actionTitle(from: line)
            guard !title.isEmpty, !Self.isNoActionLine(line) else { return nil }
            return ActionCandidate(
                id: "action-\(index)",
                title: title,
                ownerText: Self.ownerText(from: line),
                dueText: Self.dueText(from: line),
                source: sourceText
            )
        }
    }

    /// An explicit "there are no action items" note is not a candidate, so the
    /// suggestions area stays hidden when the minutes carried none.
    private static func isNoActionLine(_ line: String) -> Bool {
        let text = strippedBullet(line).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || text == "无" { return true }
        for marker in ["无明确行动项", "未形成明确行动项", "没有明确行动项", "无行动项"] where text.contains(marker) {
            return true
        }
        return false
    }

    /// Labeled owner facts only; a missing or explicitly unconfirmed value is nil.
    private static func ownerText(from line: String) -> String? {
        extract(labelPattern: "(?:负责人|责任人|负责)[：:]\\s*([^，,；;。)）\\n]+)", from: line)
    }

    /// Labeled due facts only; a missing or explicitly unconfirmed value is nil.
    private static func dueText(from line: String) -> String? {
        extract(labelPattern: "(?:期限|日期|到期|截止)[：:]\\s*([^，,；;。)）\\n]+)", from: line)
    }

    private static func extract(labelPattern: String, from line: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: labelPattern) else { return nil }
        let range = NSRange(location: 0, length: line.utf16.count)
        guard let match = regex.firstMatch(in: line, range: range),
              let valueRange = Range(match.range(at: 1), in: line) else { return nil }
        let value = String(line[valueRange]).trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty, !["待确认", "未确认", "暂无", "未知"].contains(value) else { return nil }
        return value
    }

    /// The action statement with any labeled owner/due annotation removed.
    private static func actionTitle(from line: String) -> String {
        let stripped = strippedBullet(line)
        let withoutOwner = stripping(pattern: "(?:负责人|责任人|负责)[：:]\\s*[^，,；;。)）\\n]*", from: stripped)
        let withoutDue = stripping(pattern: "(?:期限|日期|到期|截止)[：:]\\s*[^，,；;。)）\\n]*", from: withoutOwner)
        var title = withoutDue.trimmingCharacters(in: .whitespacesAndNewlines)
        // The owner and due facts are written inside brackets; removing the
        // labels can leave an empty bracket pair behind.
        title = title.replacingOccurrences(
            of: "[（(][\\s，,；;。)）]*[）)]?$",
            with: "",
            options: .regularExpression
        )
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: "；;，,。)）"))
        guard !title.isEmpty else { return stripped.trimmingCharacters(in: .whitespacesAndNewlines) }
        return title
    }

    private static func stripping(pattern: String, from text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(location: 0, length: text.utf16.count)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    }

    private var sourceText: String {
        if let id = recordingIDText, let revision { return "来源 recording_id：\(id) · 来源 revision：\(revision)" }
        if let id = recordingIDText { return "来源 recording_id：\(id)" }
        if let revision { return "来源 revision：\(revision)" }
        return "来源未标注"
    }
}

/// Renders a parsed minutes document by section, with source excerpts that can
/// jump back to the matching transcript segment.
struct MinutesStructuredBody: View {
    let document: MeetingMinutesDocument
    let onJumpToTranscript: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: YimaDesign.Layout.sectionGap) {
            metadataBlock
            ForEach(document.sections) { section in
                MinutesSectionBlock(section: section)
            }
            if !document.excerpts.isEmpty {
                excerptsBlock
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var metadataBlock: some View {
        VStack(alignment: .leading, spacing: YimaDesign.Space.xxs) {
            Text("来源")
                .font(YimaDesign.Typography.compactMetadata)
                .foregroundStyle(YimaDesign.Color.muted)
            let parts = [
                document.recordingIDText.map { "recording_id：\($0)" },
                document.revision.map { "来源 revision：\($0)" },
            ].compactMap { $0 }
            if parts.isEmpty {
                Text("产物未标注来源。")
                    .font(YimaDesign.Typography.compactMetadata)
                    .foregroundStyle(YimaDesign.Color.muted)
            } else {
                Text(parts.joined(separator: "　"))
                    .font(YimaDesign.Typography.compactMetadata)
                    .foregroundStyle(YimaDesign.Color.ink)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var excerptsBlock: some View {
        VStack(alignment: .leading, spacing: YimaDesign.Space.sm) {
            Text("来源摘录")
                .font(YimaDesign.Typography.section)
                .accessibilityAddTraits(.isHeader)
            ForEach(document.excerpts) { excerpt in
                excerptRow(excerpt)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func excerptRow(_ excerpt: MeetingMinutesDocument.Excerpt) -> some View {
        VStack(alignment: .leading, spacing: YimaDesign.Space.xs) {
            Text(excerpt.text)
                .font(YimaDesign.Typography.body)
                .foregroundStyle(YimaDesign.Color.ink)
                .lineSpacing(YimaDesign.Document.lineSpacing)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let timeText = excerpt.timeText {
                Label(timeText, systemImage: "clock")
                    .font(YimaDesign.Typography.compactMetadata)
                    .foregroundStyle(YimaDesign.Color.muted)
            }
            Button {
                if let segmentID = excerpt.segmentID { onJumpToTranscript(segmentID) }
            } label: {
                Label(excerpt.segmentID == nil ? "来源未定位" : "回跳逐字稿片段", systemImage: "doc.text.magnifyingglass")
                    .font(YimaDesign.Typography.metadata)
            }
            .buttonStyle(.bordered)
            .frame(minHeight: YimaDesign.Layout.hitTarget)
            .disabled(excerpt.segmentID == nil)
            .accessibilityLabel(excerpt.segmentID == nil ? "来源未定位，无法回跳" : "回跳逐字稿片段")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MinutesSectionBlock: View {
    let section: MeetingMinutesDocument.Section

    var body: some View {
        VStack(alignment: .leading, spacing: YimaDesign.Space.sm) {
            Text(section.title)
                .font(YimaDesign.Typography.section)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(section.lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(YimaDesign.Typography.body)
                    .foregroundStyle(isUnconfirmed(line) ? YimaDesign.Color.warningText : YimaDesign.Color.ink)
                    .lineSpacing(YimaDesign.Document.lineSpacing)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Suspected identities and unconfirmed owners are kept visibly
    /// unconfirmed: they never read as a confirmed conclusion.
    private func isUnconfirmed(_ line: String) -> Bool {
        line.contains("疑似") || line.contains("待确认")
    }
}

/// One selectable action candidate. A created item shows its receipt and is no
/// longer selectable; a failed item stays selectable and can be retried.
private struct MinutesActionRow: View {
    let candidate: MeetingMinutesDocument.ActionCandidate
    let isSelected: Bool
    let outcome: ActionOutcome?
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(alignment: .top, spacing: YimaDesign.Space.sm) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? YimaDesign.Color.ink : YimaDesign.Color.muted)
                    .frame(width: YimaDesign.Layout.hitTarget, height: YimaDesign.Layout.hitTarget)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: YimaDesign.Space.xs) {
                    Text(candidate.title)
                        .font(YimaDesign.Typography.body)
                        .foregroundStyle(YimaDesign.Color.ink)
                        .lineSpacing(YimaDesign.Document.lineSpacing)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    metaRow(label: "负责人", value: candidate.ownerText ?? "待确认")
                    metaRow(label: "期限", value: candidate.dueText ?? "待确认")
                    Text(candidate.source)
                        .font(YimaDesign.Typography.compactMetadata)
                        .foregroundStyle(YimaDesign.Color.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    receiptRow
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, YimaDesign.Layout.rowPaddingY)
            .frame(minHeight: YimaDesign.Layout.rowMinHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(outcome?.isCreated == true)
        .accessibilityLabel(outcome?.isCreated == true ? "行动建议已创建" : "选择行动建议：\(candidate.title)")
        .accessibilityValue(isSelected ? "已选择" : "未选择")
    }

    @ViewBuilder
    private var receiptRow: some View {
        if let outcome {
            if case .created(let receipt) = outcome {
                Label("已创建 Yima 待办", systemImage: "checkmark.circle")
                    .font(YimaDesign.Typography.compactMetadata)
                    .foregroundStyle(YimaDesign.Color.success)
                    .fixedSize(horizontal: false, vertical: true)
                Text(receipt)
                    .font(YimaDesign.Typography.code)
                    .foregroundStyle(YimaDesign.Color.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            } else if case .failed(let reason) = outcome {
                Label("创建失败", systemImage: "exclamationmark.triangle")
                    .font(YimaDesign.Typography.compactMetadata)
                    .foregroundStyle(YimaDesign.Color.warningText)
                    .fixedSize(horizontal: false, vertical: true)
                Text(reason)
                    .font(YimaDesign.Typography.compactMetadata)
                    .foregroundStyle(YimaDesign.Color.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }

    private func metaRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: YimaDesign.Space.xs) {
            Text(label)
                .font(YimaDesign.Typography.compactMetadata)
                .foregroundStyle(YimaDesign.Color.muted)
            Text(value)
                .font(YimaDesign.Typography.compactMetadata)
                .foregroundStyle(value == "待确认" ? YimaDesign.Color.warningText : YimaDesign.Color.ink)
        }
    }
}

/// Review sheet: shows exactly what the confirm will create, then creates only
/// the frozen selection through `yima_items`. Cancel leaves candidates intact
/// and performs no write.
private struct MinutesActionReviewSheet: View {
    let candidates: [MeetingMinutesDocument.ActionCandidate]
    let results: [String: ActionOutcome]
    let isCreating: Bool
    let onConfirm: () -> Void
    let onRetryFailed: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section(header: Text("本次将创建 \(candidates.count) 项，仅写入 Yima 本地待办。")) {
                    ForEach(candidates) { candidate in
                        reviewRow(candidate)
                    }
                }
                let failed = candidates.filter { results[$0.id]?.isFailed == true }
                if !failed.isEmpty {
                    Section {
                        Button("重试失败项（\(failed.count)）") { onRetryFailed() }
                            .frame(minHeight: YimaDesign.Layout.hitTarget)
                    }
                }
            }
            .navigationTitle("核对所选行动")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { onDismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认创建 \(candidates.count) 项") { onConfirm() }
                        .disabled(isCreating || candidates.isEmpty)
                }
            }
        }
        .tint(YimaDesign.Color.ink)
    }

    private func reviewRow(_ candidate: MeetingMinutesDocument.ActionCandidate) -> some View {
        VStack(alignment: .leading, spacing: YimaDesign.Space.xs) {
            Text(candidate.title)
                .font(YimaDesign.Typography.itemTitle)
                .foregroundStyle(YimaDesign.Color.ink)
                .fixedSize(horizontal: false, vertical: true)
            reviewMeta(label: "负责人", value: candidate.ownerText ?? "待确认")
            reviewMeta(label: "期限", value: candidate.dueText ?? "待确认")
            Text(candidate.source)
                .font(YimaDesign.Typography.compactMetadata)
                .foregroundStyle(YimaDesign.Color.muted)
                .fixedSize(horizontal: false, vertical: true)
            if let outcome = results[candidate.id] {
                switch outcome {
                case .created:
                    Label("已创建", systemImage: "checkmark.circle")
                        .font(YimaDesign.Typography.compactMetadata)
                        .foregroundStyle(YimaDesign.Color.success)
                case .failed(let reason):
                    Label("创建失败：\(reason)", systemImage: "exclamationmark.triangle")
                        .font(YimaDesign.Typography.compactMetadata)
                        .foregroundStyle(YimaDesign.Color.warningText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, YimaDesign.Space.sm)
    }

    private func reviewMeta(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: YimaDesign.Space.xs) {
            Text(label)
                .font(YimaDesign.Typography.compactMetadata)
                .foregroundStyle(YimaDesign.Color.muted)
            Text(value)
                .font(YimaDesign.Typography.compactMetadata)
                .foregroundStyle(value == "待确认" ? YimaDesign.Color.warningText : YimaDesign.Color.ink)
        }
    }
}
