import Foundation

enum AgentToolPolicy { case standalone, orchestrator }

/// Host-boundary checks for the meeting-minutes run surface.
///
/// The production contract (`Integration/App/MeetingMinutesRuntime.swift`) is
/// compiled here unchanged, together with the runtime policy that decides
/// which tools a session may call. What is asserted is the guarantee the
/// product depends on: a minutes run can read, create and edit text files and
/// nothing else — no shell, no browser, and therefore no way to reach the
/// network.
@main struct MeetingMinutesChecks {
    @MainActor static func main() {
        func tool(_ name: String) -> AgentToolDefinition {
            .init(name: name, description: name, parameters: [:], required: [])
        }

        // The allow list is the three text tools plus read-only memory and
        // yima_items, which writes Yima's local todos and never reaches the
        // network. The heavy ones and memory writes stay blocked.
        precondition(MeetingMinutesRuntime.allowedTools == ["file_read", "file_write", "file_edit", "memory_get", "yima_items"])
        precondition(!MeetingMinutesRuntime.blockedTools.contains("yima_items"))
        precondition(MeetingMinutesRuntime.blockedTools.contains("shell_execute"))
        precondition(MeetingMinutesRuntime.blockedTools.contains("browser_use"))
        precondition(MeetingMinutesRuntime.blockedTools.contains("memory_write"))

        // Registering the minutes policy the way the host does.
        var policy = AgentRuntimePolicy()
        policy.toolPolicyOverride = .standalone
        policy.allowedTools = MeetingMinutesRuntime.allowedTools
        policy.blockedTools = MeetingMinutesRuntime.blockedTools
        policy.noticeAllowedTools = []
        AgentRuntimePolicies.register(source: MeetingMinutesRuntime.source, policy: policy)

        let registered = AgentRuntimePolicies.policy(for: MeetingMinutesRuntime.source)
        precondition(registered.toolPolicyOverride == .standalone)
        precondition(registered.allowedTools == MeetingMinutesRuntime.allowedTools)
        precondition(registered.noticeAllowedTools?.isEmpty == true)

        // A full standalone tool list collapses to the three text tools, the
        // read-only memory lookup and yima_items.
        let everything = [
            tool("shell_execute"), tool("browser_use"), tool("file_read"),
            tool("file_write"), tool("file_edit"), tool("memory_get"),
            tool("memory_write"), tool("spawn_subagent"), tool("answer_user"),
            tool("yima_items"),
        ]
        let permitted = registered.filter(everything, noticeDriven: false).map(\.name).sorted()
        precondition(permitted == ["file_edit", "file_read", "file_write", "memory_get", "yima_items"])
        precondition(!permitted.contains("shell_execute"))
        precondition(!permitted.contains("browser_use"))
        precondition(!permitted.contains("memory_write"))
        precondition(!permitted.contains("spawn_subagent"))

        // A notice round carries no tool at all.
        precondition(registered.filter(everything, noticeDriven: true).isEmpty)

        // An unregistered source keeps the ordinary defaults.
        let ordinary = AgentRuntimePolicies.policy(for: "unregistered")
        precondition(ordinary.allowedTools == nil)
        precondition(ordinary.filter(everything, noticeDriven: false).count == everything.count)

        // Paths: the source snapshot is read-only, the artifacts are written.
        // A meeting transcript is published under Meetings/, not Transcripts/.
        let id = "11111111-2222-3333-4444-555555555555"
        let meetingJSON = "Meetings/2026/11/2026-11-15_12-00-00_11111111/transcript.json"
        precondition(MeetingMinutesRuntime.sourcePath("Transcripts/\(id).json")
            == "/var/minis/shared/VoiceContext/Source/Transcripts/\(id).json")
        precondition(MeetingMinutesRuntime.sourcePath(meetingJSON)
            == "/var/minis/shared/VoiceContext/Source/\(meetingJSON)")
        precondition(MeetingMinutesRuntime.templatePath
            == "/var/minis/shared/VoiceContext/Source/Templates/default-meeting-minutes.md")
        precondition(MeetingMinutesRuntime.polishedArtifactPath(recordingID: id)
            == "/var/minis/shared/VoiceContext/Generated/\(id)/polished-transcript.md")
        precondition(MeetingMinutesRuntime.minutesArtifactPath(recordingID: id)
            == "/var/minis/shared/VoiceContext/Generated/\(id)/meeting-minutes.md")
        precondition(!MeetingMinutesRuntime.polishedArtifactPath(recordingID: id).contains("/Source/"))
        precondition(!MeetingMinutesRuntime.minutesArtifactPath(recordingID: id).contains("/Source/"))

        // A directory walk returns the resolved path. Slicing it against the
        // unresolved root drops the wrong prefix, so polish never saw the file.
        let root = "/var/mobile/Containers/Data/Application/APP/Documents/VoiceContext"
        let walked = "/private" + root + "/Meetings/2026/11/stamp/transcript.json"
        let relative = MeetingMinutesRuntime.relativePath(ofFile: walked, underRoot: root)
        precondition(relative == "Meetings/2026/11/stamp/transcript.json", relative ?? "nil")
        precondition(String(walked.dropFirst(root.count + 1)) != relative)
        precondition(MeetingMinutesRuntime.relativePath(ofFile: "/private/var/mobile/Containers/Data/Application/APP/secret.txt", underRoot: root) == nil)
        let joined = MeetingMinutesRuntime.appending(relativePath: relative!, to: URL(fileURLWithPath: root, isDirectory: true))
        precondition(joined?.path == root + "/Meetings/2026/11/stamp/transcript.json")
        precondition(MeetingMinutesRuntime.appending(relativePath: "../secret.txt", to: URL(fileURLWithPath: root)) == nil)
        precondition(MeetingMinutesRuntime.sourceRevision(in: "来源 recording_id：abc\n来源 revision：12\n正文") == 12)
        precondition(MeetingMinutesRuntime.sourceRevision(in: "没有版本标记的旧精修稿") == nil)

        print("PASS: the minutes run sees file_read/file_write/file_edit plus read-only memory_get and yima_items; shell, browser, memory writes and subagent tools stay out of the session; source snapshot is read-only and both artifacts land under Generated/<recordingID>/")
    }
}
