import Foundation
import VoiceRecording

/// Runs the two-step meeting-minutes flow for one recording.
///
/// Step one polishes the transcript into a readable version, step two writes
/// the minutes from that polished text. Both steps run in the same restricted
/// session (source `meeting_minutes`): the model may read, create and edit
/// text files, and it has no way to reach the network.
///
/// Each step is verified on disk before the next one starts, so a run that
/// stopped halfway cannot pass as a finished one, and a failed step never
/// leaves a "纪要已生成" claim behind.
@MainActor
final class MeetingMinutesPipeline: ObservableObject {
    static let shared = MeetingMinutesPipeline(recordings: VoiceRecordingWorkspace.shared)

    enum Phase: Equatable {
        case preparing
        case polishing
        case minutes
        case completed
        case current
        case failed(String)

        var message: String {
            switch self {
            case .preparing: return "正在准备逐字稿…"
            case .polishing: return "第一步：正在整理逐字稿…"
            case .minutes: return "第二步：正在生成会议纪要…"
            case .completed: return "会议纪要已生成。"
            case .current: return "精修稿和会议纪要都已覆盖当前逐字稿，无需重跑。"
            case .failed(let reason): return reason
            }
        }

        var isRunning: Bool {
            switch self {
            case .preparing, .polishing, .minutes: return true
            case .completed, .current, .failed: return false
            }
        }
    }

    struct Run: Equatable {
        let recordingID: String
        var phase: Phase
        var sessionID: String?
    }

    /// Durable status for one recording. A file is current only when its
    /// header names the transcript revision it was written from.
    struct Status: Equatable {
        var transcriptRevision: Int?
        var polishedRevision: Int?
        var minutesRevision: Int?
        var hasPolished: Bool
        var hasMinutes: Bool

        var polishedCurrent: Bool {
            guard let transcriptRevision, let polishedRevision else { return false }
            return hasPolished && polishedRevision == transcriptRevision
        }

        var minutesCurrent: Bool {
            guard let transcriptRevision, let minutesRevision else { return false }
            return hasMinutes && minutesRevision == transcriptRevision
        }
    }

    @Published private(set) var run: Run?
    @Published private(set) var statuses: [String: Status] = [:]

    private let runner = IOSAgentSessionRunner.shared
    private let recordings: VoiceRecordingWorkspace
    private var inFlight: Set<String> = []

    private init(recordings: VoiceRecordingWorkspace) {
        self.recordings = recordings
    }

    func start(recordingID: UUID) {
        Task { await execute(recordingID: recordingID) }
    }

    /// Continues from the first step whose artifact does not cover the current
    /// transcript revision. An unchanged recording does not start a model run.
    func start(recordingID: UUID, force: Bool) {
        Task { await execute(recordingID: recordingID, force: force) }
    }

    func refreshStatus(recordingID: UUID) async {
        let id = recordingID.uuidString
        let revision = try? await recordings.transcriptRevision(recordingID: recordingID)
        statuses[id] = status(recordingID: id, revision: revision)
    }

    func status(for recordingID: UUID) -> Status {
        statuses[recordingID.uuidString] ?? status(recordingID: recordingID.uuidString, revision: nil)
    }

    func execute(recordingID: UUID, force: Bool = false) async {
        let id = recordingID.uuidString
        guard !inFlight.contains(id) else {
            publish(id, .failed("这份录音已有纪要任务在执行，请等当前任务结束。"))
            return
        }
        inFlight.insert(id)
        defer { inFlight.remove(id) }
        publish(id, .preparing)

        guard AIChatViewModel.resolveLatestProviderTextEntry(store: ProviderConfigStore.shared) != nil else {
            publish(id, .failed("尚无可用聊天模型，请先在拓展里配置模型与服务。"))
            return
        }
        let paths: PublishedTranscriptPaths
        do {
            guard let published = try await recordings.publishTranscript(recordingID: recordingID) else {
                publish(id, .failed("这份录音还没有可用的逐字稿，不能生成空纪要。"))
                return
            }
            paths = published
        } catch {
            publish(id, .failed("逐字稿暂不可用：\(error.localizedDescription)"))
            return
        }
        if let error = await MeetingWorkspaceBridge.shared.refresh() {
            publish(id, .failed("会议资料暂不可用：\(error)"))
            return
        }
        guard ensureSnapshot(paths) else {
            publish(id, .failed("逐字稿已生成，但没能交给纪要流程读取（\(paths.jsonRelativePath)）。请重试；若仍失败，请查看会议资料是否可写。"))
            return
        }
        let revision = try? await recordings.transcriptRevision(recordingID: recordingID)
        let existing = status(recordingID: id, revision: revision)
        statuses[id] = existing
        if !force, existing.polishedCurrent, existing.minutesCurrent {
            publish(id, .current)
            return
        }
        do {
            try await XiaolanAgent.ensure()
        } catch {
            publish(id, .failed(error.localizedDescription))
            return
        }
        guard let sessionID = await makeSession(recordingID: id) else {
            publish(id, .failed("未能建立纪要会话，请检查聊天模型与服务配置。"))
            return
        }
        if var active = run, active.recordingID == id {
            active.sessionID = sessionID
            run = active
        }

        if force || !existing.polishedCurrent {
        publish(id, .polishing)
        let polishStarted = Date()
        let polished = await runner.run(.init(
            sessionId: sessionID,
            prompt: MeetingMinutesPrompt.polish(
                recordingID: id,
                jsonPath: paths.jsonRelativePath,
                markdownPath: paths.markdownRelativePath
            ),
            agentId: XiaolanAgent.id,
            source: MeetingMinutesRuntime.source,
            role: "main",
            toolPolicy: "standalone",
            timeoutSeconds: 300
        ))
        if let failure = stepFailure(polished, step: "第一步") {
            publish(id, .failed(failure))
            return
        }
        guard artifactExists(recordingID: id, name: MeetingMinutesRuntime.polishedArtifactName, since: polishStarted) else {
            publish(id, .failed("第一步没有产出精修稿，请查看对话核对执行状态。"))
            return
        }
        statuses[id] = status(recordingID: id, revision: revision)
        }

        if force || !existing.minutesCurrent {
        publish(id, .minutes)
        let minutesStarted = Date()
        let minutes = await runner.run(.init(
            sessionId: sessionID,
            prompt: MeetingMinutesPrompt.minutes(recordingID: id),
            agentId: XiaolanAgent.id,
            source: MeetingMinutesRuntime.source,
            role: "main",
            toolPolicy: "standalone",
            timeoutSeconds: 300
        ))
        if let failure = stepFailure(minutes, step: "第二步") {
            publish(id, .failed(failure))
            return
        }
        guard artifactExists(recordingID: id, name: MeetingMinutesRuntime.minutesArtifactName, since: minutesStarted) else {
            publish(id, .failed("第二步没有产出会议纪要，请查看对话核对执行状态。"))
            return
        }
        statuses[id] = status(recordingID: id, revision: revision)
        }
        publish(id, .completed)
    }

    private func status(recordingID: String, revision: Int?) -> Status {
        let polished = artifactText(recordingID: recordingID, name: MeetingMinutesRuntime.polishedArtifactName)
        let minutes = artifactText(recordingID: recordingID, name: MeetingMinutesRuntime.minutesArtifactName)
        return Status(
            transcriptRevision: revision,
            polishedRevision: polished.flatMap(MeetingMinutesRuntime.sourceRevision(in:)),
            minutesRevision: minutes.flatMap(MeetingMinutesRuntime.sourceRevision(in:)),
            hasPolished: polished?.isEmpty == false,
            hasMinutes: minutes?.isEmpty == false
        )
    }

    private func artifactText(recordingID: String, name: String) -> String? {
        guard let data = try? Data(contentsOf: artifactURL(recordingID: recordingID, fileName: name)),
              let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
        return text
    }

    /// The snapshot the model will read, not the recorder's private store.
    /// Meeting transcripts are published under Meetings/, so both published
    /// paths are checked rather than a fixed Transcripts/<id> name.
    private func ensureSnapshot(_ paths: PublishedTranscriptPaths) -> Bool {
        if snapshotHasText(paths) { return true }
        // The tree copy can miss a file the publisher just wrote. Copy those
        // two paths directly so polish does not start without a readable source.
        let sourceRoot = VoiceRecordingWorkspace.documentsURL
        let destination = snapshotRoot()
        let fm = FileManager.default
        for relative in [paths.jsonRelativePath, paths.markdownRelativePath] {
            guard let source = MeetingMinutesRuntime.appending(relativePath: relative, to: sourceRoot),
                  let output = MeetingMinutesRuntime.appending(relativePath: relative, to: destination),
                  let data = try? Data(contentsOf: source), !data.isEmpty else { continue }
            do {
                try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: output, options: .atomic)
            } catch {
                AppLogger(category: "VoiceContext").warning("Minutes snapshot copy failed for \(relative): \(error.localizedDescription)")
            }
        }
        return snapshotHasText(paths)
    }

    private func snapshotRoot() -> URL {
        AIChatViewModel.minisSharedPersistentDir
            .resolvingSymlinksInPath()
            .appendingPathComponent("VoiceContext", isDirectory: true)
            .appendingPathComponent("Source", isDirectory: true)
    }

    private func snapshotHasText(_ paths: PublishedTranscriptPaths) -> Bool {
        let root = snapshotRoot()
        for relative in [paths.jsonRelativePath, paths.markdownRelativePath] {
            guard let url = MeetingMinutesRuntime.appending(relativePath: relative, to: root) else { continue }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]) else { continue }
            if values.isRegularFile == true, (values.fileSize ?? 0) > 0 { return true }
        }
        return false
    }

    /// The artifact has to be written by this step, not left over from an
    /// earlier run, so the check also looks at when the file changed.
    private func artifactExists(recordingID: String, name: String, since start: Date) -> Bool {
        let url = artifactURL(recordingID: recordingID, fileName: name)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]) else { return false }
        guard values.isRegularFile == true, (values.fileSize ?? 0) > 0 else { return false }
        guard let modified = values.contentModificationDate else { return true }
        return modified >= start.addingTimeInterval(-1)
    }

    /// Host-side copy of an artifact, used to verify that a step really wrote
    /// its file before the next step starts.
    private func artifactURL(recordingID: String, fileName: String) -> URL {
        AIChatViewModel.minisSharedPersistentDir
            .resolvingSymlinksInPath()
            .appendingPathComponent("VoiceContext/Generated/\(recordingID)/\(fileName)")
    }

    private func stepFailure(_ result: AgentSessionRunResult, step: String) -> String? {
        if result.cancelled { return "\(step)已停止，已写入的内容保留在产物目录。" }
        if result.timedOut { return "\(step)超时，模型没有在时限内完成。请查看对话核对状态，我不会重复提交。" }
        if !result.accepted { return "\(step)没有被智能体接下，请检查聊天模型与服务配置。" }
        return nil
    }

    private func makeSession(recordingID: String) async -> String? {
        guard let sessionID = await runner.createSession(.init(
            agentId: XiaolanAgent.id,
            source: MeetingMinutesRuntime.source,
            role: "main",
            toolPolicy: "standalone"
        )) else { return nil }
        await ChatStore.shared.updateSessionTitle(sessionID, title: "会议纪要 · \(recordingID.prefix(8))")
        // Memory is a per-session switch, and Xiaolan's profile keeps it off.
        // A minutes run may read the confirmed notes for project background,
        // so it turns the switch on for this session only — writes stay blocked
        // by the runtime policy.
        await ChatStore.shared.setMemoryEnabled(sessionId: sessionID, enabled: true)
        let (viewModel, isFresh) = ViewModelCache.shared.getOrCreate(for: sessionID)
        if isFresh { await viewModel.loadSession() }
        viewModel.memoryEnabled = true
        return sessionID
    }

    private func publish(_ recordingID: String, _ phase: Phase) {
        run = Run(recordingID: recordingID, phase: phase)
    }
}
