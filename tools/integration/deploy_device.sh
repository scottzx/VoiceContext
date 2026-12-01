#!/usr/bin/env bash
# Build signed VoiceContextAgentDev (YiJie.speech-note.dev) and install it onto
# a connected physical iPhone without touching the production app (YiJie.speech-note).
#
# Usage:
#   bash tools/integration/deploy_device.sh [--udid <UDID>] [--launch]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

TARGET_UDID=""
DO_LAUNCH=0
for arg in "$@"; do
    case "$arg" in
        --udid) shift; TARGET_UDID="${1:-}" ;;
        --udid=*) TARGET_UDID="${arg#*=}" ;;
        --launch) DO_LAUNCH=1 ;;
        -h|--help)
            echo "Usage: deploy_device.sh [--udid <UDID>] [--launch]"
            exit 0
            ;;
        *) echo "Unknown argument: $arg" >&2; exit 2 ;;
    esac
done

echo "==> Checking connected physical iOS devices..."
DEVICE_JSON="$(mktemp)"
trap 'rm -f "$DEVICE_JSON"' EXIT
xcrun devicectl list devices --json-output "$DEVICE_JSON" >/dev/null

RESOLVED_UDID="$(python3 - "$DEVICE_JSON" "$TARGET_UDID" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
wanted = sys.argv[2].strip()
devices = data.get('result', {}).get('devices', [])
available = []
all_physical = []
for d in devices:
    hw = d.get('hardwareProperties', {})
    if hw.get('reality') != 'physical':
        continue
    udid = hw.get('udid', '')
    name = d.get('deviceProperties', {}).get('name', 'unknown')
    conn = d.get('connectionProperties', {})
    tunnel = conn.get('tunnelState', 'unavailable')
    transport = conn.get('transportType', '')
    all_physical.append((name, udid, tunnel, transport))
    if tunnel in ('connected', 'available'):
        if not wanted or udid == wanted:
            available.append((name, udid))
if available:
    print(available[0][1])
    sys.exit(0)
print("NO_CONNECTED_DEVICE", file=sys.stderr)
for name, udid, tunnel, transport in all_physical:
    print(f"  known device: {name} ({udid}) state={tunnel} transport={transport}", file=sys.stderr)
sys.exit(1)
PY
)" || {
    echo "ERROR: No connected physical iPhone available. Connect USB / unlock iPhone and retry." >&2
    exit 1
}

echo "==> Target physical device UDID: $RESOLVED_UDID"
if ! security find-identity -v -p codesigning | grep -q "valid identities found" || security find-identity -v -p codesigning | grep -q "0 valid identities found"; then
    echo "WARNING: Keychain currently reports 0 valid codesigning identities. Ensure login keychain is unlocked or Xcode automatic signing is configured." >&2
fi

echo "==> Building signed isolated Dev variant (YiJie.speech-note.dev)..."
bash tools/integration/build_device.sh development --signed

APP_PATH="build/VoiceContextAgent/Build/Products/Debug-Dev-iphoneos/VoiceContextAgent.app"
echo "==> Installing $APP_PATH onto $RESOLVED_UDID (production YiJie.speech-note untouched)..."
xcrun devicectl device install app --device "$RESOLVED_UDID" "$APP_PATH"

if [[ "$DO_LAUNCH" -eq 1 ]]; then
    echo "==> Launching YiJie.speech-note.dev on $RESOLVED_UDID..."
    xcrun devicectl device process launch --device "$RESOLVED_UDID" YiJie.speech-note.dev
fi
echo "==> Dev physical-device deploy complete."
