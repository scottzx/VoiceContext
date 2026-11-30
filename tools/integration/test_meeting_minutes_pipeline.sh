#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
MINUTES_CHECK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/meeting-minutes.XXXXXX")
trap 'rm -rf "$MINUTES_CHECK_DIR"' EXIT
sed -n '1,/\/\/ MARK: - Agent Messages/p' Vendor/Phone/src/ios/Providers/AgentProvider.swift > "$MINUTES_CHECK_DIR/ToolTypes.swift"
xcrun swiftc -default-isolation MainActor \
    "$MINUTES_CHECK_DIR/ToolTypes.swift" \
    Vendor/Phone/src/ios/AgentKit/AgentRuntimePolicy.swift \
    Integration/App/MeetingMinutesRuntime.swift \
    tools/integration/test_meeting_minutes_pipeline.swift -o "$MINUTES_CHECK_DIR/check"
"$MINUTES_CHECK_DIR/check"
python3 - <<'PY'
from pathlib import Path
import re

config = Path('Integration/App/VoiceAgentConfiguration.swift').read_text()
runtime = Path('Integration/App/MeetingMinutesRuntime.swift').read_text()
pipeline = Path('Integration/App/MeetingMinutesPipeline.swift').read_text()
prompts = Path('Integration/App/MeetingMinutesPrompt.swift').read_text()

# 1. The host registers the minutes policy from the shared contract, with the
#    standalone tool base and an empty notice tool set.
block = config.split('AgentRuntimePolicies.register(source: MeetingMinutesRuntime.source', 1)
assert len(block) == 2, 'the minutes runtime policy is not registered'
registration = block[1]
assert 'toolPolicyOverride: .standalone' in registration
assert 'allowedTools: MeetingMinutesRuntime.allowedTools' in registration
assert 'blockedTools: MeetingMinutesRuntime.blockedTools' in registration
assert 'noticeAllowedTools: []' in registration
assert 'MeetingMinutesPrompt.systemPrompt(memoryEnabled: memoryEnabled)' in registration

# 2. The allow list is the three text tools plus read-only memory and
#    yima_items (local Yima todos, no network); the heavy ones and memory
#    writes stay blocked.
allowed = re.search(r'allowedTools: Set<String> = \[(.*?)\]', runtime, re.S)
assert allowed, 'no allow list in the minutes contract'
names = sorted(re.findall(r'"([a-z_]+)"', allowed.group(1)))
assert names == ['file_edit', 'file_read', 'file_write', 'memory_get', 'yima_items'], names
for blocked in ('shell_execute', 'browser_use', 'spawn_subagent', 'memory_write'):
    assert f'"{blocked}"' in runtime, blocked
blocked_list = re.search(r'blockedTools: Set<String> = \[(.*?)\]', runtime, re.S)
assert blocked_list, 'no blocked list in the minutes contract'
assert '"yima_items"' not in blocked_list.group(1), 'yima_items must not be blocked'

# 3. The memory switch is opened for the minutes session only, and the run
#    never reaches for a memory write.
assert 'setMemoryEnabled(sessionId: sessionID, enabled: true)' in pipeline
assert 'memoryEnabled = true' in pipeline
assert 'memory_write' not in pipeline
assert 'systemPrompt(memoryEnabled: memoryEnabled)' in config
assert 'memory_get' in prompts
assert 'memory_write' not in prompts

# 4. Both steps run in the minutes source, and the run verifies each artifact
#    before moving on.
assert pipeline.count('source: MeetingMinutesRuntime.source') == 3
assert pipeline.count('toolPolicy: "standalone"') == 3
assert 'MeetingMinutesRuntime.polishedArtifactName' in pipeline
assert 'MeetingMinutesRuntime.minutesArtifactName' in pipeline
assert pipeline.index('MeetingMinutesPrompt.polish') < pipeline.index('MeetingMinutesPrompt.minutes')

# 4. Nothing in the flow writes into the read-only source snapshot: the
#    prompts address the source only through the contract's read paths, and the
#    two write targets are the artifacts.
assert re.findall(r'"(/var/minis[^"]+)"', prompts) == []
assert 'MeetingMinutesRuntime.sourcePath(jsonPath)' in prompts
assert 'MeetingMinutesRuntime.sourcePath(markdownPath)' in prompts
assert 'jsonPath: String, markdownPath: String' in prompts
assert 'MeetingMinutesRuntime.templatePath' in prompts
assert 'MeetingMinutesRuntime.polishedArtifactPath(recordingID: recordingID)' in prompts
assert 'MeetingMinutesRuntime.minutesArtifactPath(recordingID: recordingID)' in prompts
assert '/Source/' not in runtime.split('static func polishedArtifactPath')[1]
assert '/Source/' not in runtime.split('static func minutesArtifactPath')[1]

# 5. The prompts keep the fidelity rules that make the output trustworthy.
for rule in ('疑似X', '未确认', '不改变语义', '未覆盖范围'):
    assert rule in prompts, rule

print('PASS: the minutes policy is registered from the shared contract; both steps run in that source; artifacts are the only write targets; prompt keeps 疑似/未确认/不改变语义/未覆盖范围 rules')
PY
