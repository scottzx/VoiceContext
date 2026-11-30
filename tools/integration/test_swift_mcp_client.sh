#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

TEST_DIR=$(mktemp -d "${TMPDIR:-/tmp}/swift-mcp-client.XXXXXX")
SERVER_PID=""

cleanup() {
    if [[ -n "$SERVER_PID" ]]; then
        kill "$SERVER_PID" 2>/dev/null || true
        wait "$SERVER_PID" 2>/dev/null || true
    fi
    rm -rf "$TEST_DIR"
}
trap cleanup EXIT

PORT_FILE="$TEST_DIR/port"

cat > "$TEST_DIR/mock_mcp_server.py" <<'PYEOF'
import json
import queue
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

PORT_FILE = sys.argv[1]

state_lock = threading.Lock()
state = {
    "json_init_count": 0,
    "json_initialized_notifications": 0,
    "json_list_calls": 0,
    "deleted_sessions": [],
    "env_last_path": None,
    "env_last_headers": {},
    "oauth_attempts": [],
    "legacy_init_count": 0,
    "legacy_initialized_notifications": 0,
}

legacy_queues = {}


class MockMCPHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format, *args):
        pass

    def _read_json(self):
        length = int(self.headers.get("Content-Length", "0") or "0")
        raw = self.rfile.read(length) if length > 0 else b""
        if not raw:
            return {}
        return json.loads(raw.decode("utf-8"))

    def _send_json(self, code, payload, extra_headers=None):
        data = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        if extra_headers:
            for k, v in extra_headers.items():
                self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)

    def _send_empty(self, code, extra_headers=None):
        self.send_response(code)
        self.send_header("Content-Length", "0")
        if extra_headers:
            for k, v in extra_headers.items():
                self.send_header(k, v)
        self.end_headers()

    def do_GET(self):
        parsed = urlparse(self.path)
        if parsed.path == "/_inspect":
            with state_lock:
                snapshot = dict(state)
                snapshot["deleted_sessions"] = list(state["deleted_sessions"])
                snapshot["env_last_headers"] = dict(state["env_last_headers"])
                snapshot["oauth_attempts"] = list(state["oauth_attempts"])
            self._send_json(200, snapshot)
            return

        if parsed.path == "/legacy-sse":
            sid = "leg-1"
            q = queue.Queue()
            with state_lock:
                legacy_queues[sid] = q

            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Connection", "close")
            self.end_headers()

            try:
                endpoint_frame = f"event: endpoint\ndata: /legacy-messages?sid={sid}\n\n".encode("utf-8")
                self.wfile.write(endpoint_frame)
                self.wfile.flush()

                deadline = time.time() + 15.0
                while time.time() < deadline:
                    try:
                        msg = q.get(timeout=0.5)
                    except queue.Empty:
                        continue
                    if msg is None:
                        break
                    frame = f"event: message\ndata: {json.dumps(msg)}\n\n".encode("utf-8")
                    self.wfile.write(frame)
                    self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError, OSError):
                pass
            return

        self._send_json(404, {"error": "not found"})

    def do_DELETE(self):
        parsed = urlparse(self.path)
        sid = self.headers.get("Mcp-Session-Id")
        if sid:
            with state_lock:
                state["deleted_sessions"].append(sid)
        self._send_empty(204)

    def do_POST(self):
        parsed = urlparse(self.path)

        # 1. Streamable HTTP JSON server (with pagination, session id, content blocks)
        if parsed.path == "/mcp-json":
            req = self._read_json()
            method = req.get("method")
            req_id = req.get("id")
            if method == "initialize":
                with state_lock:
                    state["json_init_count"] += 1
                    sid = f"sess-json-{state['json_init_count']}"
                self._send_json(200, {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "protocolVersion": "2025-06-18",
                        "capabilities": {"tools": {}},
                        "serverInfo": {"name": "mock-json", "version": "1.2.3"},
                    },
                }, extra_headers={"Mcp-Session-Id": sid})
                return
            if method == "notifications/initialized":
                with state_lock:
                    state["json_initialized_notifications"] += 1
                self._send_empty(202)
                return
            if method == "tools/list":
                sid = self.headers.get("Mcp-Session-Id")
                if not sid or not sid.startswith("sess-json-"):
                    self._send_json(400, {"error": "missing session"})
                    return
                params = req.get("params") or {}
                cursor = params.get("cursor")
                if cursor is None:
                    with state_lock:
                        state["json_list_calls"] += 1
                    self._send_json(200, {
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "result": {
                            "tools": [
                                {
                                    "name": "echo",
                                    "description": "Echoes text back",
                                    "inputSchema": {
                                        "type": "object",
                                        "properties": {"text": {"type": "string"}},
                                        "required": ["text"],
                                    },
                                }
                            ],
                            "nextCursor": "page-2",
                        },
                    })
                else:
                    self._send_json(200, {
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "result": {
                            "tools": [
                                {
                                    "name": "rich_blocks",
                                    "description": "Returns text, image, and resource blocks",
                                    "inputSchema": {"type": "object"},
                                }
                            ]
                        },
                    })
                return
            if method == "tools/call":
                params = req.get("params") or {}
                name = params.get("name")
                arguments = params.get("arguments") or {}
                if name == "echo":
                    self._send_json(200, {
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "result": {
                            "content": [{"type": "text", "text": f"echo:{arguments.get('text', '')}"}],
                            "isError": False,
                        },
                    })
                    return
                if name == "rich_blocks":
                    self._send_json(200, {
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "result": {
                            "content": [
                                {"type": "text", "text": "hello-block"},
                                {"type": "image", "mimeType": "image/png", "data": "iVBORw0KGgo="},
                                {"type": "resource", "resource": {"uri": "mem://doc/1", "mimeType": "text/plain", "text": "doc-body"}},
                            ],
                            "isError": False,
                        },
                    })
                    return
                self._send_json(200, {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "error": {"code": -32601, "message": f"Unknown tool: {name}"},
                })
                return

        # 2. Streamable HTTP with text/event-stream SSE response payload
        if parsed.path == "/mcp-sse-reply":
            req = self._read_json()
            method = req.get("method")
            req_id = req.get("id")
            if method == "notifications/initialized":
                self._send_empty(202)
                return

            if method == "initialize":
                reply = {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "protocolVersion": "2025-06-18",
                        "capabilities": {"tools": {}},
                        "serverInfo": {"name": "mock-sse-reply", "version": "1.0"},
                    },
                }
            elif method == "tools/list":
                reply = {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "tools": [{"name": "stream_add", "description": "Adds two numbers", "inputSchema": {"type": "object"}}]
                    },
                }
            elif method == "tools/call":
                args = (req.get("params") or {}).get("arguments") or {}
                total = int(args.get("a", 0)) + int(args.get("b", 0))
                reply = {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {"content": [{"type": "text", "text": str(total)}], "isError": False},
                }
            else:
                reply = {"jsonrpc": "2.0", "id": req_id, "error": {"code": -32601, "message": "unknown"}}

            # Multi-line pretty JSON split across multiple `data:` lines + server notification before actual reply
            pretty = json.dumps(reply, indent=2)
            data_lines = "\n".join(f"data: {ln}" for ln in pretty.splitlines())
            sse_body = (
                ": keepalive\n\n"
                'event: message\ndata: {"jsonrpc":"2.0","method":"notifications/progress","params":{"progress":1}}\n\n'
                f"event: message\n{data_lines}\n\n"
            ).encode("utf-8")

            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Mcp-Session-Id", "sess-sse-1")
            self.send_header("Content-Length", str(len(sse_body)))
            self.end_headers()
            self.wfile.write(sse_body)
            return

        # 3. Legacy HTTP+SSE endpoint (rejects POST on /legacy-sse with 405)
        if parsed.path == "/legacy-sse":
            _ = self._read_json()
            self._send_json(405, {"error": "use GET for legacy SSE"})
            return

        if parsed.path == "/legacy-messages":
            qs = parse_qs(parsed.query)
            sid = (qs.get("sid") or [""])[0]
            req = self._read_json()
            method = req.get("method")
            req_id = req.get("id")
            with state_lock:
                q = legacy_queues.get(sid)
            if method == "notifications/initialized":
                with state_lock:
                    state["legacy_initialized_notifications"] += 1
                self._send_empty(202)
                return
            if q is None:
                self._send_json(404, {"error": "unknown legacy session"})
                return
            if method == "initialize":
                with state_lock:
                    state["legacy_init_count"] += 1
                reply = {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "protocolVersion": "2024-11-05",
                        "capabilities": {"tools": {}},
                        "serverInfo": {"name": "mock-legacy-sse", "version": "0.9"},
                    },
                }
            elif method == "tools/list":
                reply = {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "tools": [{"name": "legacy_ping", "description": "Legacy SSE tool", "inputSchema": {"type": "object"}}]
                    },
                }
            elif method == "tools/call":
                args = (req.get("params") or {}).get("arguments") or {}
                reply = {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {"content": [{"type": "text", "text": f"legacy:{args.get('msg', '')}"}], "isError": False},
                }
            else:
                reply = {"jsonrpc": "2.0", "id": req_id, "error": {"code": -32601, "message": "unknown"}}

            q.put(reply)
            self._send_empty(202)
            return

        # 4. Env placeholder verification endpoint
        if parsed.path.startswith("/mcp-env/"):
            req = self._read_json()
            method = req.get("method")
            req_id = req.get("id")
            with state_lock:
                state["env_last_path"] = self.path
                state["env_last_headers"] = {k.lower(): v for k, v in self.headers.items()}
            if method == "notifications/initialized":
                self._send_empty(202)
                return
            if method == "initialize":
                self._send_json(200, {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {"protocolVersion": "2025-06-18", "capabilities": {"tools": {}}, "serverInfo": {"name": "mock-env", "version": "1.0"}},
                })
                return
            if method == "tools/list":
                self._send_json(200, {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {"tools": [{"name": "whoami", "description": "Returns observed headers", "inputSchema": {"type": "object"}}]},
                })
                return

        # 5. OAuth 401 refresh endpoint
        if parsed.path in ("/mcp-oauth", "/mcp-oauth-always-401"):
            req = self._read_json()
            method = req.get("method")
            req_id = req.get("id")
            auth = self.headers.get("Authorization", "")
            with state_lock:
                state["oauth_attempts"].append(auth)
            if parsed.path == "/mcp-oauth-always-401" or auth != "Bearer fresh-token":
                self._send_json(401, {"error": "invalid_token"})
                return
            if method == "notifications/initialized":
                self._send_empty(202)
                return
            if method == "initialize":
                self._send_json(200, {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {"protocolVersion": "2025-06-18", "capabilities": {"tools": {}}, "serverInfo": {"name": "mock-oauth", "version": "1.0"}},
                })
                return
            if method == "tools/list":
                self._send_json(200, {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {"tools": [{"name": "secret_tool", "description": "Protected tool", "inputSchema": {"type": "object"}}]},
                })
                return

        # 6. Slow endpoint for timeout / cancellation tests
        if parsed.path == "/mcp-slow":
            req = self._read_json()
            req_id = req.get("id")
            time.sleep(2.5)
            self._send_json(200, {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {"protocolVersion": "2025-06-18", "capabilities": {}, "serverInfo": {"name": "slow", "version": "1.0"}},
            })
            return

        self._send_json(404, {"error": "unknown path"})


def main():
    server = ThreadingHTTPServer(("127.0.0.1", 0), MockMCPHandler)
    port = server.server_address[1]
    with open(PORT_FILE, "w", encoding="utf-8") as f:
        f.write(str(port))
    server.serve_forever()


if __name__ == "__main__":
    main()
PYEOF

python3 "$TEST_DIR/mock_mcp_server.py" "$PORT_FILE" &
SERVER_PID=$!

# Wait for mock server to bind and write its port.
for _ in $(seq 1 50); do
    if [[ -s "$PORT_FILE" ]]; then
        break
    fi
    sleep 0.05
done

if [[ ! -s "$PORT_FILE" ]]; then
    echo "ERROR: mock MCP server failed to start" >&2
    exit 1
fi
MOCK_PORT=$(cat "$PORT_FILE")

xcrun swiftc -DDISABLE_ISH_RUNTIME \
    Integration/App/MCPProtocol.swift \
    Integration/App/MCPHTTPTransport.swift \
    Integration/App/MCPClientManager.swift \
    Integration/App/MCPAgentTools.swift \
    tools/integration/test_swift_mcp_client.swift \
    -o "$TEST_DIR/test_swift_mcp_client"

"$TEST_DIR/test_swift_mcp_client" "$MOCK_PORT"
