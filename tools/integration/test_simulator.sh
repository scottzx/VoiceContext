#!/usr/bin/env bash
# Single-simulator iOS test runner for voice_type.
# Always runs under tools/integration/sim_guard.sh so at most ONE iOS Simulator
# can ever be booted across all worktrees/branches/subagents on this Mac.
#
# Usage:
#   bash tools/integration/test_simulator.sh [--suite all|unit|smoke] [--keep-booted]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

SUITE="smoke"
GUARD_ARGS=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --suite) SUITE="${2:-smoke}"; shift 2 ;;
        --suite=*) SUITE="${1#*=}"; shift ;;
        --keep-booted) GUARD_ARGS+=(--keep-booted); shift ;;
        -h|--help)
            echo "Usage: test_simulator.sh [--suite smoke|unit|all] [--keep-booted]"
            exit 0
            ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done

if [[ "${SIM_GUARD_ACTIVE:-0}" != "1" ]]; then
    export SIM_GUARD_ACTIVE=1
    exec bash "$ROOT/tools/integration/sim_guard.sh" ${GUARD_ARGS[@]+"${GUARD_ARGS[@]}"} -- bash "$0" --suite "$SUITE"
fi

if [[ -z "${SIMULATOR_UDID:-}" ]]; then
    echo "ERROR: SIMULATOR_UDID is unset; must run via sim_guard.sh" >&2
    exit 1
fi

OUT_DIR="$ROOT/build/sim-test"
mkdir -p "$OUT_DIR"

run_unit_suite() {
    echo "==> [Simulator Suite 1] speech_noteTests on $SIMULATOR_UDID"
    xcodebuild \
        -project speech_note/speech_note.xcodeproj \
        -scheme speech_note \
        -destination "id=$SIMULATOR_UDID" \
        -derivedDataPath "$ROOT/build/SimSpeechNote" \
        -parallel-testing-enabled NO \
        -maximum-concurrent-test-simulator-destinations 1 \
        CODE_SIGNING_ALLOWED=NO \
        test
}

run_smoke_suite() {
    echo "==> [Simulator Suite 2] VoiceContextAgentDev zero-iSH Simulator build & launch smoke on $SIMULATOR_UDID"
    restore_project() {
        python3 "$ROOT/tools/integration/generate_project.py" >/dev/null
    }
    trap restore_project RETURN

    python3 "$ROOT/tools/integration/generate_project.py" --simulator

    # The pinned TranscribeCpp.xcframework simulator slice (Sep 17) predates the
    # Oct 1 transcribe_device_* query symbols present in the device slice. Provide a
    # simulator-only static shim without modifying the pinned Vendor/TranscribeKit snapshot.
    cat > "$OUT_DIR/transcribe_sim_compat.c" <<'EOF'
#include <stddef.h>
#include <stdint.h>
#include <string.h>
int transcribe_device_count(void) { return 0; }
void *transcribe_device_get(int index) { (void)index; return NULL; }
void transcribe_device_info_init(void *p) { if (p) memset(p, 0, 64); }
int transcribe_device_get_info(void *device, void *out) { (void)device; (void)out; return -2; }
void *transcribe_model_device(const void *model) { (void)model; return NULL; }
EOF
    xcrun --sdk iphonesimulator clang -arch arm64 -mios-simulator-version-min=16.0 \
        -c "$OUT_DIR/transcribe_sim_compat.c" -o "$OUT_DIR/transcribe_sim_compat.o"
    ar rcs "$OUT_DIR/libtranscribe_sim_compat.a" "$OUT_DIR/transcribe_sim_compat.o"

    xcodebuild \
        -workspace VoiceContextAgent.xcworkspace \
        -scheme VoiceContextAgentDev \
        -configuration Debug-Dev \
        -destination "id=$SIMULATOR_UDID" \
        -derivedDataPath "$ROOT/build/SimVoiceContextAgent" \
        -clonedSourcePackagesDirPath "$ROOT/build/PhonePackages" \
        -disableAutomaticPackageResolution \
        CODE_SIGN_IDENTITY="-" \
        CODE_SIGNING_ALLOWED=YES \
        CODE_SIGNING_REQUIRED=NO \
        "OTHER_LDFLAGS=\$(inherited) -L$OUT_DIR -ltranscribe_sim_compat" \
        build

    APP_PATH="$ROOT/build/SimVoiceContextAgent/Build/Products/Debug-Dev-iphonesimulator/VoiceContextAgent.app"
    if [[ ! -d "$APP_PATH" ]]; then
        echo "ERROR: Simulator app bundle missing: $APP_PATH" >&2
        exit 1
    fi

    echo "==> Verifying zero-iSH bundle artifacts in Simulator .app..."
    for forbidden in alpine-rootfs.zip RootfsPatch.bundle default_mount AOJITRestore libvdso.so.elf; do
        if [[ -e "$APP_PATH/$forbidden" ]]; then
            echo "ERROR: Forbidden iSH artifact found in simulator app: $forbidden" >&2
            exit 1
        fi
    done

    echo "==> Installing YiJie.speech-note.dev into single simulator $SIMULATOR_UDID..."
    xcrun simctl terminate "$SIMULATOR_UDID" YiJie.speech-note.dev 2>/dev/null || true
    xcrun simctl uninstall "$SIMULATOR_UDID" YiJie.speech-note.dev 2>/dev/null || true
    xcrun simctl install "$SIMULATOR_UDID" "$APP_PATH"

    echo "==> Launching YiJie.speech-note.dev..."
    SIM_STDOUT="$OUT_DIR/launch-stdout.log"
    SIM_STDERR="$OUT_DIR/launch-stderr.log"
    rm -f "$SIM_STDOUT" "$SIM_STDERR"
    LAUNCH_OUT="$(xcrun simctl launch --stdout="$SIM_STDOUT" --stderr="$SIM_STDERR" "$SIMULATOR_UDID" YiJie.speech-note.dev)"
    echo "    $LAUNCH_OUT"
    APP_PID="$(echo "$LAUNCH_OUT" | awk '{print $NF}')"

    sleep 8

    # Verify the app process is still alive (no cold-launch crash).
    if [[ -z "$APP_PID" ]] || ! ps -p "$APP_PID" >/dev/null 2>&1; then
        echo "ERROR: YiJie.speech-note.dev (pid=${APP_PID:-none}) exited within 8s!" >&2
        echo "--- launch stdout ---" >&2
        cat "$SIM_STDOUT" >&2 2>/dev/null || true
        echo "--- launch stderr ---" >&2
        cat "$SIM_STDERR" >&2 2>/dev/null || true
        exit 1
    fi

    # Verify logs contain zero fatal errors or iSH boot attempts.
    if grep -E "Fatal error|ISHKernel|alpine-rootfs" "$SIM_STDOUT" "$SIM_STDERR" 2>/dev/null; then
        echo "ERROR: Unexpected fatal or iSH log detected during simulator launch!" >&2
        exit 1
    fi

    SCREENSHOT="$OUT_DIR/voicecontextagent-launch.png"
    xcrun simctl io "$SIMULATOR_UDID" screenshot "$SCREENSHOT" >/dev/null
    echo "==> App alive after 8s (pid=$APP_PID); screenshot saved to $SCREENSHOT"

    xcrun simctl terminate "$SIMULATOR_UDID" YiJie.speech-note.dev 2>/dev/null || true
}

case "$SUITE" in
    unit) run_unit_suite ;;
    smoke) run_smoke_suite ;;
    all)
        run_unit_suite
        run_smoke_suite
        ;;
    *) echo "Unknown suite: $SUITE (expected all|unit|smoke)" >&2; exit 2 ;;
esac

echo "==> Simulator tests ($SUITE) PASSED on single simulator $SIMULATOR_UDID."
