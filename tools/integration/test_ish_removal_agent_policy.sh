#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

TEST_DIR=$(mktemp -d "${TMPDIR:-/tmp}/ish-removal-agent-policy.XXXXXX")
trap 'rm -rf "$TEST_DIR"' EXIT

# Extract AgentToolDefinition / AgentToolParam from AgentProvider.swift
sed -n '1,/\/\/ MARK: - Agent Messages/p' \
    Vendor/Phone/src/ios/Providers/AgentProvider.swift > "$TEST_DIR/AgentToolTypes.swift"

# Prepare macOS-host-compilable copies of files that import UIKit/etc. (code untouched)
python3 - "$TEST_DIR" <<'PY'
from pathlib import Path
import sys

out = Path(sys.argv[1])

def strip_ios_imports(src: str) -> str:
    blocked = {
        "import UIKit",
        "import AVFoundation",
        "import ImageIO",
        "import SQLite3",
        "import Combine",
        "import CryptoKit",
        "import os.log",
    }
    return "\n".join(
        line for line in src.splitlines()
        if line.strip() not in blocked
    ) + "\n"

sys_prompt = Path("Vendor/Phone/src/ios/Agent/Chat/AIChatViewModel+SystemPrompt.swift").read_text()
(out / "SystemPrompt.swift").write_text(strip_ios_imports(sys_prompt))

soul = Path("Vendor/Phone/src/ios/Agent/Session/SoulStore.swift").read_text()
marker = "enum SystemPromptBuilder {"
start = soul.index(marker)
opening = soul.index("{", start)
depth, end = 1, opening + 1
while depth:
    if soul[end] == "{":
        depth += 1
    elif soul[end] == "}":
        depth -= 1
    end += 1
(out / "SystemPromptBuilder.swift").write_text("import Foundation\n\n" + soul[start:end] + "\n")
PY

xcrun swiftc \
    -default-isolation MainActor \
    -D VOICE_AGENT_FUSION \
    -D DISABLE_ISH_RUNTIME \
    "$TEST_DIR/AgentToolTypes.swift" \
    "$TEST_DIR/SystemPromptBuilder.swift" \
    Vendor/Phone/src/ios/AgentKit/AgentRuntimePolicy.swift \
    Vendor/Phone/src/ios/AgentKit/ChatMode.swift \
    Vendor/Phone/src/ios/AgentKit/OrchestratorPrompt.swift \
    Vendor/Phone/src/ios/AgentKit/SubagentTools.swift \
    Vendor/Phone/src/ios/Agent/Jobs/ScheduledPresetToolCall.swift \
    Vendor/Phone/src/ios/Agent/Chat/AIChatViewModel+ToolDefinitions.swift \
    "$TEST_DIR/SystemPrompt.swift" \
    Integration/App/MeetingMinutesRuntime.swift \
    Integration/App/VoiceAgentConfiguration.swift \
    Integration/App/VoiceAgentPrompt.swift \
    Integration/App/NativeCapabilityTools.swift \
    Integration/App/MCPProtocol.swift \
    Integration/App/MCPAgentTools.swift \
    tools/integration/test_ish_removal_agent_policy.swift \
    -o "$TEST_DIR/check"

"$TEST_DIR/check"
