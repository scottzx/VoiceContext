#!/bin/zsh
# Start an independent DSH web for experiments.
# The phone, the desktop app, and the normal browser entry stay on the desktop
# process: Tailscale :3080 → 127.0.0.1:3466. This command does not take that entry.
set -euo pipefail

port="${1:-3470}"
if [[ ! "$port" =~ ^[0-9]+$ ]] || (( port < 1 || port > 65535 )); then
  echo "Usage: $0 [port]" >&2
  exit 2
fi
if (( port == 3466 || port == 3080 || port == 3082 || port == 8326 )); then
  echo "Port $port belongs to the shared desktop entry. Pick another port, for example 3470." >&2
  exit 2
fi

echo "Independent test web: http://127.0.0.1:${port}/"
echo "Phone and desktop stay on https://scott-mac.tailfb4720.ts.net:3080"
echo "This is a second writer over the same sessions. A session open in the desktop app can still return session/writer-held."

exec "${HOME}/.local/bin/dsh" --profile web --no-open --host 127.0.0.1 --port "$port"
