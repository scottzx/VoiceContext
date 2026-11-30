#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
TEST_DIR=$(mktemp -d "${TMPDIR:-/tmp}/workspace-path-router.XXXXXX")
trap 'rm -rf "$TEST_DIR"' EXIT
xcrun swiftc -DDISABLE_ISH_RUNTIME \
    Integration/App/WorkspacePathRouter.swift \
    tools/integration/test_workspace_path_router.swift \
    -o "$TEST_DIR/check"
"$TEST_DIR/check"
