#!/bin/bash
# Verify the minutes rendering and confirmation contract without an iOS runtime.
set -euo pipefail
cd "$(dirname "$0")/../.."
WORK="$(mktemp -d "${TMPDIR:-/tmp}/minutes-render.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

PANEL="Integration/App/RecordingMinutesPanel.swift"
START="$(grep -n '^struct MeetingMinutesDocument {' "$PANEL" | cut -d: -f1)"
END="$(grep -n '^/// Renders a parsed minutes document' "$PANEL" | cut -d: -f1)"
[ -n "$START" ] && [ -n "$END" ] && [ "$END" -gt "$START" ] || {
    echo "FAIL: could not locate the minutes parser in $PANEL"; exit 1; }

# The parser is copied verbatim so this checks the code that ships.
{ echo 'import Foundation'; sed -n "${START},$((END - 1))p" "$PANEL"; } > "$WORK/Parser.swift"

cat > "$WORK/Stubs.swift" <<'SWIFT'
import Foundation

/// Mirrors the shipped transcript segment shape.
struct StubSegment {
    let id: UUID
    let offsetMilliseconds: Int
    let text: String
}

/// The parser reads segments through the recording workspace; the host build
/// has no app target, so the same shape is provided here.
enum VoiceRecordingWorkspace {
    struct TranscriptSegmentLocation {
        let id: UUID
        let offsetMilliseconds: Int
        let text: String
    }
}

/// Mirrors the shipped revision reader.
enum MeetingMinutesRuntime {
    static func sourceRevision(in markdown: String) -> Int? {
        for line in markdown.split(whereSeparator: \.isNewline).prefix(12) {
            let text = String(line)
            guard text.contains("revision") else { continue }
            let digits = text.split(whereSeparator: { !$0.isNumber }).last.map(String.init) ?? ""
            if let value = Int(digits) { return value }
        }
        return nil
    }
}
SWIFT

cp tools/integration/test_meeting_minutes_render.swift "$WORK/main.swift"

cat > "$WORK/Bridge.swift" <<'SWIFT'
import Foundation

extension MeetingMinutesDocument {
    /// Adapts the host stub segments to the parser's expected input.
    static func parseForHost(_ markdown: String, segments: [StubSegment]) -> MeetingMinutesDocument {
        let located = segments.map {
            VoiceRecordingWorkspace.TranscriptSegmentLocation(
                id: $0.id, offsetMilliseconds: $0.offsetMilliseconds, text: $0.text
            )
        }
        return parse(markdown, segments: located)
    }
}
SWIFT

xcrun swiftc -swift-version 5 -o "$WORK/minutes-render" \
    "$WORK/Parser.swift" \
    "$WORK/Stubs.swift" \
    "$WORK/Bridge.swift" \
    speech_note/speech_note/Features/Documents/ActionConfirmationDocument.swift \
    "$WORK/main.swift"
"$WORK/minutes-render"
