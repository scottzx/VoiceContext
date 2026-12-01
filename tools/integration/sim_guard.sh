#!/usr/bin/env bash
# Global single-simulator guard shared across all branches, worktrees, and subagents.
# Enforces strictly AT MOST ONE booted iOS Simulator on this Mac at any time.
#
# Usage:
#   bash tools/integration/sim_guard.sh [--keep-booted] [--udid <UDID>] -- <command...>
#
# Inside <command...>, SIMULATOR_UDID is exported to the single active simulator.
set -euo pipefail

LOCK_DIR="${SIM_GUARD_LOCK_DIR:-/tmp/voice_type_ios_simulator.lock}"
WAIT_SECONDS="${SIM_GUARD_WAIT_SECONDS:-600}"
KEEP_BOOTED=0
REQUESTED_UDID="${VOICE_SIMULATOR_UDID:-}"

usage() {
    cat <<'EOF'
Usage: sim_guard.sh [--keep-booted] [--udid <UDID>] -- <command...>

Serializes all iOS Simulator usage across branches/worktrees using a host-wide
lock (/tmp/voice_type_ios_simulator.lock) and guarantees at most ONE simulator
is booted at any time to prevent memory exhaustion.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --keep-booted) KEEP_BOOTED=1; shift ;;
        --udid) REQUESTED_UDID="${2:-}"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        --) shift; break ;;
        *) echo "sim_guard: unknown option '$1' (pass '--' before command)" >&2; usage >&2; exit 2 ;;
    esac
done

if [[ $# -eq 0 ]]; then
    echo "sim_guard: missing command after '--'" >&2
    usage >&2
    exit 2
fi

LOCK_ACQUIRED=0
SIMULATOR_UDID=""

acquire_lock() {
    local deadline=$(( $(date +%s) + WAIT_SECONDS ))
    while true; do
        if mkdir "$LOCK_DIR" 2>/dev/null; then
            LOCK_ACQUIRED=1
            {
                echo "pid=$$"
                echo "cwd=$(pwd)"
                echo "branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)"
                echo "started=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
            } > "$LOCK_DIR/owner"
            return 0
        fi
        # Reclaim stale lock if owning process is gone.
        if [[ -f "$LOCK_DIR/owner" ]]; then
            local owner_pid
            owner_pid="$(awk -F= '$1=="pid"{print $2}' "$LOCK_DIR/owner" 2>/dev/null || true)"
            if [[ -n "$owner_pid" ]] && ! kill -0 "$owner_pid" 2>/dev/null; then
                echo "[sim_guard] reclaiming stale lock from dead pid $owner_pid" >&2
                rm -rf "$LOCK_DIR"
                continue
            fi
        fi
        if [[ $(date +%s) -ge $deadline ]]; then
            echo "[sim_guard] timed out after ${WAIT_SECONDS}s waiting for $LOCK_DIR" >&2
            cat "$LOCK_DIR/owner" >&2 2>/dev/null || true
            exit 1
        fi
        echo "[sim_guard] another branch/task holds the simulator lock; waiting..." >&2
        sleep 3
    done
}

pick_single_simulator() {
    python3 - "$REQUESTED_UDID" <<'PY'
import json, subprocess, sys

requested = sys.argv[1].strip()
raw = subprocess.check_output(['xcrun', 'simctl', 'list', 'devices', 'available', '-j'], text=True)
data = json.loads(raw)

candidates = []
for runtime, devices in data.get('devices', {}).items():
    if 'iOS' not in runtime:
        continue
    for d in devices:
        if not d.get('isAvailable', True):
            continue
        udid = d['udid']
        name = d['name']
        if requested and udid == requested:
            print(udid)
            sys.exit(0)
        candidates.append((runtime, name, udid))

if requested:
    sys.exit(f"Requested simulator UDID not found/available: {requested}")

# Prefer the existing canonical TriRecorder-Test simulator, else first available iPhone.
for runtime, name, udid in candidates:
    if name == 'TriRecorder-Test':
        print(udid)
        sys.exit(0)
for runtime, name, udid in sorted(candidates, reverse=True):
    if 'iPhone' in name:
        print(udid)
        sys.exit(0)
if candidates:
    print(candidates[0][2])
    sys.exit(0)
sys.exit("No available iOS Simulator found. Create ONE simulator first.")
PY
}

list_booted_udids() {
    python3 - <<'PY'
import json, subprocess
data = json.loads(subprocess.check_output(['xcrun', 'simctl', 'list', 'devices', 'booted', '-j'], text=True))
for devices in data.get('devices', {}).values():
    for d in devices:
        if d.get('state') == 'Booted':
            print(d['udid'])
PY
}

enforce_single_booted() {
    local target="$1"
    local booted
    booted="$(list_booted_udids || true)"
    while IFS= read -r uid; do
        [[ -z "$uid" ]] && continue
        if [[ "$uid" != "$target" ]]; then
            echo "[sim_guard] shutting down extra booted simulator $uid (strict limit: 1)" >&2
            xcrun simctl shutdown "$uid" 2>/dev/null || true
        fi
    done <<< "$booted"

    if ! echo "$booted" | grep -qx "$target"; then
        echo "[sim_guard] booting single simulator $target" >&2
        xcrun simctl boot "$target" 2>/dev/null || true
    fi
    xcrun simctl bootstatus "$target" -b

    local count
    count="$(list_booted_udids | grep -c . || true)"
    if [[ "$count" -gt 1 ]]; then
        echo "[sim_guard] FATAL: expected <=1 booted simulator, found $count" >&2
        exit 1
    fi
    echo "[sim_guard] active simulator locked: $target (booted count: $count)" >&2
}

cleanup() {
    local rc=$?
    if [[ -n "$SIMULATOR_UDID" && "$KEEP_BOOTED" -eq 0 ]]; then
        echo "[sim_guard] shutting down simulator $SIMULATOR_UDID to free memory" >&2
        xcrun simctl shutdown "$SIMULATOR_UDID" 2>/dev/null || true
    fi
    if [[ "$LOCK_ACQUIRED" -eq 1 ]]; then
        rm -rf "$LOCK_DIR"
    fi
    exit "$rc"
}

trap cleanup EXIT INT TERM

acquire_lock
SIMULATOR_UDID="$(pick_single_simulator)"
enforce_single_booted "$SIMULATOR_UDID"
export SIMULATOR_UDID

"$@"
