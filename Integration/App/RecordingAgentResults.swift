import SwiftUI
import QuickLook

/// Generated-artifact list for the unified minutes workspace.
///
/// It lists every regular file under `Generated/<recordingID>/` and previews
/// it with QuickLook. The list is embedded in the minutes workspace instead of
/// opening a standalone sheet; the QuickLook preview is unchanged.
struct RecordingMinutesArtifacts: View {
    let recordingID: String
    @ObservedObject private var minutes = MeetingMinutesPipeline.shared
    @State private var files: [URL] = []
    @State private var error: String?
    @State private var preview: GeneratedFile?

    /// The live state of a minutes run for this recording, if one is going on.
    private var minutesPhase: MeetingMinutesPipeline.Phase? {
        guard let run = minutes.run, run.recordingID == recordingID else { return nil }
        return run.phase
    }

    var body: some View {
        VStack(alignment: .leading, spacing: YimaDesign.Space.sm) {
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(YimaDesign.Typography.compactMetadata)
                    .foregroundStyle(YimaDesign.Color.recordingText)
                    .fixedSize(horizontal: false, vertical: true)
            } else if files.isEmpty {
                emptyState
            } else {
                ForEach(files, id: \.self) { file in
                    Button {
                        preview = GeneratedFile(url: file)
                    } label: {
                        Label(file.lastPathComponent, systemImage: "doc.text")
                            .font(YimaDesign.Typography.itemTitle)
                            .foregroundStyle(YimaDesign.Color.ink)
                            .frame(maxWidth: .infinity, minHeight: YimaDesign.Layout.rowMinHeight, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .sheet(item: $preview) { item in GeneratedFilePreview(url: item.url) }
        .task { await load() }
        .onChange(of: minutes.run?.phase) { _, _ in Task { await load() } }
    }

    @ViewBuilder
    private var emptyState: some View {
        if let phase = minutesPhase {
            VStack(spacing: YimaDesign.Space.md) {
                if phase.isRunning { ProgressView() }
                Text(phase.message)
                    .font(YimaDesign.Typography.metadata)
                    .foregroundStyle(YimaDesign.Color.ink)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(YimaDesign.Layout.pageInset)
        } else {
            Text("暂无产物文件")
                .font(YimaDesign.Typography.compactMetadata)
                .foregroundStyle(YimaDesign.Color.muted)
        }
    }

    private func load() async {
        guard let id = UUID(uuidString: recordingID),
              id.uuidString.caseInsensitiveCompare(recordingID) == .orderedSame else {
            files = []
            error = "录音来源标识无效，无法读取产物。"
            return
        }
        let root = AIChatViewModel.minisSharedPersistentDir.resolvingSymlinksInPath()
            .appendingPathComponent("VoiceContext/Generated/\(id.uuidString)")
        let result = await Task.detached(priority: .utility) { () -> Result<[URL], Error> in
            do {
                guard root.resolvingSymlinksInPath() == root.standardizedFileURL else {
                    throw CocoaError(.fileReadInvalidFileName)
                }
                guard FileManager.default.fileExists(atPath: root.path) else { return .success([]) }
                var found: [URL] = []
                guard let enumerator = FileManager.default.enumerator(at: root,
                    includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else {
                    throw CocoaError(.fileReadNoPermission)
                }
                for case let file as URL in enumerator {
                    let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard values.isSymbolicLink != true, values.isRegularFile == true,
                          file.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") else { continue }
                    found.append(file)
                }
                return .success(found.sorted { $0.path < $1.path })
            } catch { return .failure(error) }
        }.value
        switch result {
        case .success(let items): files = items; error = nil
        case .failure(let failure): error = failure.localizedDescription
        }
    }
}

private struct GeneratedFile: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct GeneratedFilePreview: UIViewControllerRepresentable {
    let url: URL
    func makeCoordinator() -> Coordinator { Coordinator(url: url) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}
    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
}
