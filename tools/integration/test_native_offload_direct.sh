#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

CHECK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/native-offload-direct.XXXXXX")
trap 'rm -rf "$CHECK_DIR"' EXIT

echo "=== 1. Compile & run NativeOffloadUtils.m with -DDISABLE_ISH_RUNTIME=1 and ZERO iSH include paths ==="
xcrun clang -fobjc-arc -Wall -Werror -Wno-nullability-completeness -DDISABLE_ISH_RUNTIME=1 \
    -IVendor/Phone/src/ios/NativeOffloads \
    Vendor/Phone/src/ios/NativeOffloads/NativeOffloadUtils.m \
    tools/integration/test_native_offload_direct.m \
    -framework Foundation \
    -o "$CHECK_DIR/test_noff_utils"
"$CHECK_DIR/test_noff_utils"

echo "=== 2. Static DISABLE_ISH_RUNTIME=1 preprocessor & registry audit across all 29 offload modules ==="
python3 - <<'PY'
from pathlib import Path
import re

def active_lines_when_disable_ish(text: str, lang: str) -> list[tuple[int, str]]:
    """Return (lineno, line) pairs that remain active when DISABLE_ISH_RUNTIME=1."""
    stack: list[tuple[bool, bool]] = []  # (parent_active, branch_active)
    out: list[tuple[int, str]] = []
    for idx, raw in enumerate(text.splitlines(), 1):
        s = raw.strip()
        parent_active = all(b for _, b in stack)
        if re.match(r'^#if\s+!\s*DISABLE_ISH_RUNTIME\b', s):
            stack.append((parent_active, False))
            continue
        if re.match(r'^#if\s+DISABLE_ISH_RUNTIME\b', s):
            stack.append((parent_active, parent_active))
            continue
        if re.match(r'^#if(?:def|ndef)?\b', s):
            stack.append((parent_active, parent_active))
            continue
        if re.match(r'^#else\b', s):
            if stack:
                p, cur = stack.pop()
                # Toggle branch only for DISABLE_ISH_RUNTIME guards; for other #if, keep active to be conservative.
                stack.append((p, p and (not cur)))
            continue
        if re.match(r'^#elif\b', s):
            if stack:
                p, _ = stack.pop()
                if re.search(r'!\s*DISABLE_ISH_RUNTIME\b', s):
                    stack.append((p, False))
                else:
                    stack.append((p, p))
            continue
        if re.match(r'^#endif\b', s):
            if stack:
                stack.pop()
            continue
        if all(b for _, b in stack):
            out.append((idx, raw))
    return out

offload_dir = Path("Vendor/Phone/src/ios/NativeOffloads")
offload_m_files = sorted(offload_dir.glob("*Offload.m")) + [Path("Integration/NativeOffloads/CustomExtensionsOffload.m")]
offload_h_files = sorted(offload_dir.glob("*Offload.h"))
assert len(offload_m_files) == 29, f"Expected 29 *Offload.m files, got {len(offload_m_files)}"
assert len(offload_h_files) == 28, f"Expected 28 *Offload.h files, got {len(offload_h_files)}"

forbidden_objc_patterns = [
    (r'#include\s+"(?:kernel|fs|ish)/', "iSH kernel/fs/ish header"),
    (r'\bnative_offload_add_handler\b', "native_offload_add_handler"),
    (r'\bnative_offload_set_abort_handler\b', "native_offload_set_abort_handler"),
    (r'\bISHKernel\b', "ISHKernel"),
    (r'\bISHShellExecutor\b', "ISHShellExecutor"),
    (r'\bRootfsManager\b', "RootfsManager"),
    (r'\balpine-rootfs\b', "alpine-rootfs"),
]

for f in offload_m_files + offload_h_files + [
    offload_dir / "NativeOffloadUtils.h",
    offload_dir / "NativeOffloadUtils.m",
    Path("Integration/NativeOffloads/NativeOffloadDirectRegistry.h"),
    Path("Integration/NativeOffloads/NativeOffloadDirectRegistry.m"),
]:
    txt = f.read_text()
    for lineno, line in active_lines_when_disable_ish(txt, "objc"):
        # Ignore pure single-line comments
        code = re.sub(r'//.*$', '', line)
        for pat, label in forbidden_objc_patterns:
            assert not re.search(pat, code), f"{f}:{lineno} has unguarded {label} under DISABLE_ISH_RUNTIME=1: {line.strip()}"

# Audit all Swift bridges in NativeOffloads
swift_bridges = sorted(offload_dir.glob("*OffloadBridge.swift"))
forbidden_swift_patterns = [
    (r'\bISHExecutionCoordinator\b', "ISHExecutionCoordinator"),
    (r'\bRootfsManager\b', "RootfsManager"),
    (r'\bMinisFsRouter\b', "MinisFsRouter"),
    (r'\bISHKernel\b', "ISHKernel"),
    (r'\bISHShellExecutor\b', "ISHShellExecutor"),
]
for f in swift_bridges:
    txt = f.read_text()
    for lineno, line in active_lines_when_disable_ish(txt, "swift"):
        code = re.sub(r'//.*$', '', line)
        for pat, label in forbidden_swift_patterns:
            assert not re.search(pat, code), f"{f}:{lineno} has unguarded {label} under DISABLE_ISH_RUNTIME: {line.strip()}"

# Verify every offload exposes a direct C entry point and is registered in NativeOffloadDirectRegistry.m
registry_txt = Path("Integration/NativeOffloads/NativeOffloadDirectRegistry.m").read_text()
expected_release_commands = [
    "apple-calendar", "apple-reminders", "apple-location", "apple-maps", "apple-weather", "apple-device",
    "apple-healthkit", "apple-homekit", "apple-photos", "apple-alarm", "apple-notification", "apple-clipboard",
    "apple-vision", "apple-nlp", "apple-media", "apple-player", "apple-speak", "apple-speech",
    "apple-bluetooth", "apple-nfc", "apple-open", "ffmpeg",
    "minis-browser-use", "minis-config", "minis-model-use", "minis-scheduled", "minis-sessions-cli",
    "yima-extensions",
]
for cmd in expected_release_commands:
    assert f'"{cmd}"' in registry_txt, f"Missing command {cmd} in NativeOffloadDirectRegistry.m"

# Verify minis-debug and minis-hangtest are ONLY inside #if DEBUG
debug_block = re.search(r'#if\s+DEBUG\b(.*?)#endif', registry_txt, re.S)
assert debug_block, "Missing #if DEBUG block in NativeOffloadDirectRegistry.m"
assert '"minis-debug"' in debug_block.group(1), "minis-debug must be inside #if DEBUG"
assert '"minis-hangtest"' in debug_block.group(1), "minis-hangtest must be inside #if DEBUG"
outside_debug = registry_txt[:debug_block.start()] + registry_txt[debug_block.end():]
assert '"minis-debug"' not in outside_debug, "minis-debug must NOT appear outside #if DEBUG"
assert '"minis-hangtest"' not in outside_debug, "minis-hangtest must NOT appear outside #if DEBUG"

# Verify Bridging Header imports NativeOffloadDirectRegistry.h under VOICE_AGENT_FUSION
bridging = Path("Vendor/Phone/src/ios/MinisApp-Bridging-Header.h").read_text()
assert "NativeOffloadDirectRegistry.h" in bridging

print(f"Static audit passed: 29 offload modules, {len(swift_bridges)} Swift bridges, 28 release + 2 DEBUG-only registry commands, zero unguarded iSH refs.")
PY

echo "=== 3. Compile & run NativeCapabilityTools Swift host tests ==="
sed -n '1,/\/\/ MARK: - Agent Messages/p' Vendor/Phone/src/ios/Providers/AgentProvider.swift > "$CHECK_DIR/AgentToolTypes.swift"
xcrun swiftc -default-isolation MainActor \
    -module-cache-path "$CHECK_DIR/modules" \
    "$CHECK_DIR/AgentToolTypes.swift" \
    Integration/App/NativeCapabilityTools.swift \
    tools/integration/test_native_offload_direct.swift \
    -o "$CHECK_DIR/test_native_capability_tools"
"$CHECK_DIR/test_native_capability_tools"
