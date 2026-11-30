// Verify the minutes rendering contract on the host without an iOS runtime.
//
// The parser and the action-confirmation document are copied verbatim out of
// the shipping sources, so this exercises the code that ships in the app.
//
// Usage: bash tools/integration/test_meeting_minutes_render.sh

import Foundation

enum Check {
    static var failures: [String] = []
    static var passed = 0

    static func expect(_ condition: Bool, _ label: String) {
        if condition {
            passed += 1
        } else {
            failures.append(label)
        }
    }

    static func equal<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
        if actual == expected {
            passed += 1
        } else {
            failures.append("\(label) — expected \(expected), got \(actual)")
        }
    }
}

// MARK: - Minutes document parsing

let sample = """
# 会议纪要

## 元数据
- 来源 recording_id: 0238D2DB-52D9-46CB-8D62-F82FC7D7A8C4
- 来源 revision: 7
- 模板: default-meeting-minutes
- 生成时间: 2026-11-16T10:00:00Z

## 参与人
- 张三
- 李四

## 摘要
本次讨论确认了纪要流程的落地方式。

## 讨论要点
- 单一入口，产物并入纪要
- 正文优先，精修稿按钮切换

## 决定
- 采用标签自由定义，不强行分类

## 行动项
- 输出纪要正文（负责人：张三，期限：本周五）
- 补充行动建议的确认页（负责人：待确认）
- 无明确行动项

## 未决问题
- 标签是否需要预置

## 来源摘录
- [03 分] 单一入口，产物并入纪要
- [1 分 12 秒] 正文优先
"""

let segments = [
    StubSegment(id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!, offsetMilliseconds: 10_000, text: "开场闲聊"),
    StubSegment(id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!, offsetMilliseconds: 180_000, text: "单一入口，产物并入纪要"),
]

let document = MeetingMinutesDocument.parseForHost(sample, segments: segments)

Check.equal(document.recordingIDText, "0238D2DB-52D9-46CB-8D62-F82FC7D7A8C4", "recording id is read from the source footer")
Check.equal(document.revision, 7, "revision is read from the source footer")
Check.equal(document.sections.map(\.title), ["参与人", "主题摘要", "讨论要点", "已明确决策", "行动建议", "未解决问题"], "template headings map to the workspace sections")
Check.equal(document.sections.first?.lines.count, 2, "section lines are collected")
Check.equal(document.excerpts.count, 2, "source excerpts are collected")
Check.equal(document.excerpts.first?.timeText, "3 分", "bracket minute marker is formatted")
Check.equal(document.excerpts.last?.timeText, "1 分 12 秒", "minute and second marker is formatted")
Check.equal(document.excerpts.first?.segmentID, segments[1].id, "excerpt jumps to the nearest transcript segment")
// A time marker wins over wording, so the excerpt lands on the nearest segment.
Check.equal(document.excerpts.last?.segmentID, segments[0].id, "a timed excerpt jumps to the nearest transcript segment")
let unmatched = MeetingMinutesDocument.parseForHost("## 来源摘录\n- 一句没有时间也没有对应原文的摘录\n", segments: segments)
Check.equal(unmatched.excerpts.first?.segmentID, nil, "an excerpt with neither a time nor a match keeps the jump disabled")

let actions = document.actions
Check.equal(actions.count, 2, "the explicit no-action note is not a candidate")
Check.equal(actions.first?.title, "输出纪要正文", "action title drops the labelled annotations")
Check.equal(actions.first?.ownerText, "张三", "owner is read from the labelled value")
Check.equal(actions.first?.dueText, "本周五", "due date is read from the labelled value")
Check.equal(actions.last?.ownerText, nil, "an unconfirmed owner stays 待确认 instead of being invented")
Check.equal(actions.last?.title, "补充行动建议的确认页", "action title keeps the statement when the owner is unconfirmed")
Check.equal(actions.first?.source.contains("0238D2DB"), true, "action candidate carries the source reference")

// The template writes ASCII colons; the minutes prompt asks for fullwidth ones.
let fullwidth = MeetingMinutesDocument.parseForHost(
    "## 元数据\n- 来源 recording_id：0238D2DB-52D9-46CB-8D62-F82FC7D7A8C4\n- 来源 revision：7\n", segments: [])
Check.equal(fullwidth.recordingIDText, "0238D2DB-52D9-46CB-8D62-F82FC7D7A8C4", "a fullwidth colon still yields the bare recording id")
Check.equal(fullwidth.revision, 7, "a fullwidth colon still yields the revision")

let unknownHeading = MeetingMinutesDocument.parseForHost("## 未知章节\n- 内容\n", segments: [])
Check.equal(unknownHeading.sections.count, 0, "an unrecognized heading is not rendered")
Check.equal(unknownHeading.isEmpty, true, "a file with no recognized section is treated as empty")

let missingSections = MeetingMinutesDocument.parseForHost("", segments: [])
Check.equal(missingSections.isEmpty, true, "an empty file is treated as empty")
Check.equal(missingSections.actions.count, 0, "no actions are suggested when the minutes carried none")

let noActionOnly = MeetingMinutesDocument.parseForHost("## 行动项\n- 无行动项\n", segments: [])
Check.equal(noActionOnly.actions.count, 0, "an explicit no-action note hides the suggestion area")

let clockStamp = MeetingMinutesDocument.parseForHost("## 来源摘录\n- 01:30 正文优先\n", segments: [])
Check.equal(clockStamp.excerpts.first?.timeText, "1 分 30 秒", "MM:SS clock stamp is formatted")

// MARK: - Action confirmation document

let recordingID = "0238D2DB-52D9-46CB-8D62-F82FC7D7A8C4"
var local = ActionConfirmationDocument(recordingID: recordingID)
local.entries = [
    ActionConfirmationDocument.Entry(title: "输出纪要正文", requestID: "r1", status: .pending, updatedAt: Date(timeIntervalSince1970: 100))
]
var remote = ActionConfirmationDocument(recordingID: recordingID)
remote.entries = [
    ActionConfirmationDocument.Entry(title: "输出纪要正文", requestID: "r1", status: .created, updatedAt: Date(timeIntervalSince1970: 200)),
    ActionConfirmationDocument.Entry(title: "补充行动建议的确认页", requestID: "r2", status: .created, updatedAt: Date(timeIntervalSince1970: 150)),
]

local.merge(remote)
let byRequest = Dictionary(uniqueKeysWithValues: local.entries.map { ($0.requestID ?? "", $0) })
Check.equal(byRequest["r1"]?.status, .created, "the newer update wins for the same request id")
Check.equal(byRequest["r2"]?.status, .created, "an independent remote confirmation is preserved")
Check.equal(local.entries.count, 2, "merge keeps one entry per request id")
Check.equal(local.recordingID, recordingID, "merge keeps the recording scope")

var sameAge = ActionConfirmationDocument(recordingID: recordingID)
sameAge.entries = [
    ActionConfirmationDocument.Entry(title: "输出纪要正文", requestID: "r1", status: .pending, updatedAt: Date(timeIntervalSince1970: 100))
]
let older = ActionConfirmationDocument.Entry(title: "输出纪要正文", requestID: "r1", status: .created, updatedAt: Date(timeIntervalSince1970: 50))
sameAge.merge(ActionConfirmationDocument(recordingID: recordingID, entries: [older]))
Check.equal(sameAge.entries.first?.status, .pending, "an older incoming entry never overwrites the local one")

var untitled = ActionConfirmationDocument(recordingID: recordingID)
untitled.entries = [ActionConfirmationDocument.Entry(title: "无编号行动", status: .pending, updatedAt: Date(timeIntervalSince1970: 10))]
untitled.merge(ActionConfirmationDocument(recordingID: recordingID, entries: [
    ActionConfirmationDocument.Entry(title: "无编号行动", status: .created, updatedAt: Date(timeIntervalSince1970: 20))
]))
Check.equal(untitled.entries.count, 1, "entries without a request id collapse on the same title")
Check.equal(untitled.entries.first?.status, .created, "the newer untitled entry wins")

var emptyMerge = ActionConfirmationDocument(recordingID: recordingID)
emptyMerge.merge(ActionConfirmationDocument(recordingID: recordingID))
Check.equal(emptyMerge.entries.count, 0, "merging empty documents stays empty")

let roundTrip = try JSONDecoder().decode(
    ActionConfirmationDocument.self,
    from: JSONEncoder().encode(local)
)
Check.equal(roundTrip, local, "the confirmation document round-trips through JSON")
Check.equal(local.schema, "voice-context/action-confirmations@1", "the confirmation document keeps its schema")

if Check.failures.isEmpty {
    print("PASS: \(Check.passed) checks — minutes parsing, source excerpts, action candidates and confirmation merge")
    exit(0)
}
print("FAIL: \(Check.failures.count) of \(Check.passed + Check.failures.count) checks failed")
for failure in Check.failures { print("  - \(failure)") }
exit(1)
