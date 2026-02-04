#!/usr/bin/env bash
#
# Test script to reproduce the cluster subscriber() bug.
#
# This bug occurs when cluster nodes connect with `cluster: true` tokens.
# The root's subscriber() method returns `self.primary` (empty) instead of
# `self.secondary` (where leaf announcements are stored).
#
# Expected behavior: Messages published to leaf1 should be received by leaf2.
# Bug behavior: leaf2 never sees leaf1's announcements, so no messages flow.
#
# Usage:
#   ./dev/test-cluster-bug.sh
#
# The script will:
#   1. Generate auth keys/tokens if needed
#   2. Start root node (port 4443)
#   3. Start leaf1 node (port 4444)
#   4. Start leaf2 node (port 4445)
#   5. Publish clock to leaf1
#   6. Subscribe to clock from leaf2
#
# If the bug is present: subscriber will hang waiting for messages
# If the bug is fixed: subscriber will receive clock ticks

set -euo pipefail

cd "$(dirname "$0")/.."

echo "=== Building moq-relay and moq-clock ==="
cargo build --bin moq-relay --bin moq-clock

echo ""
echo "=== Generating auth keys and tokens ==="
just auth-token

echo ""
echo "=== Checking cluster token ==="
# Decode the JWT to verify it has cluster: true
# The middle part of the JWT is the payload (base64url encoded)
TOKEN=$(cat dev/root.jwt)
PAYLOAD=$(echo "$TOKEN" | cut -d'.' -f2 | base64 -d 2>/dev/null || true)
echo "Token payload: $PAYLOAD"

if echo "$PAYLOAD" | grep -q '"cluster":true'; then
    echo "✓ Token has cluster: true (required to reproduce the bug)"
else
    echo "✗ Token does NOT have cluster: true"
    echo "  Regenerating token with --cluster flag..."
    rm -f dev/root.jwt
    cargo run --quiet --bin moq-token -- --key "dev/root.jwk" sign \
        --root "" \
        --subscribe "" \
        --publish "" \
        --cluster \
        > dev/root.jwt
    echo "✓ Regenerated token with cluster: true"
fi

echo ""
echo "=== Starting cluster nodes ==="
echo "Root will listen on port 4443"
echo "Leaf1 will listen on port 4444"
echo "Leaf2 will listen on port 4445"

# Cleanup function
cleanup() {
    echo ""
    echo "=== Shutting down ==="
    kill $ROOT_PID $LEAF1_PID $LEAF2_PID $PUB_PID 2>/dev/null || true
    wait 2>/dev/null || true
}
trap cleanup EXIT

# Start root node
echo ""
echo ">>> Starting root node..."
cargo run --bin moq-relay -- dev/root.toml &
ROOT_PID=$!
sleep 2

# Start leaf1 node
echo ""
echo ">>> Starting leaf1 node..."
cargo run --bin moq-relay -- dev/leaf.toml &
LEAF1_PID=$!
sleep 2

# Start leaf2 node
echo ""
echo ">>> Starting leaf2 node..."
cargo run --bin moq-relay -- dev/leaf2.toml &
LEAF2_PID=$!
sleep 3

echo ""
echo "=== Cluster is running ==="
echo "Root: http://localhost:4443"
echo "Leaf1: http://localhost:4444"
echo "Leaf2: http://localhost:4445"

# Get the demo CLI token for publishing/subscribing
CLI_TOKEN=$(cat dev/demo-cli.jwt 2>/dev/null || echo "")
if [ -z "$CLI_TOKEN" ]; then
    echo ""
    echo ">>> Generating demo-cli token..."
    cargo run --quiet --bin moq-token -- --key "dev/root.jwk" sign \
        --root "demo" \
        --publish "" \
        > dev/demo-cli.jwt
    CLI_TOKEN=$(cat dev/demo-cli.jwt)
fi

echo ""
echo "=== Testing cluster communication ==="
echo "Publishing clock to leaf1 (port 4444)..."
echo "Subscribing to clock from leaf2 (port 4445)..."
echo ""
echo "If the bug is PRESENT: subscriber will hang (no output after 'Subscribing...')"
echo "If the bug is FIXED: subscriber will show clock ticks every second"
echo ""

# Start publisher on leaf1
cargo run --bin moq-clock -- --url "http://localhost:4444/demo?jwt=$CLI_TOKEN" --broadcast "clock" publish &
PUB_PID=$!
sleep 2

echo ">>> Publisher started on leaf1"
echo ">>> Starting subscriber on leaf2 (will show clock ticks if clustering works)..."
echo ""

# Run subscriber on leaf2 for a limited time
# If messages flow, we'll see clock ticks
# If the bug is present, no output will appear
cargo run --bin moq-clock -- --url "http://localhost:4445/demo?jwt=$CLI_TOKEN" --broadcast "clock" subscribe &
SUB_PID=$!

# Wait 15 seconds then check if subscriber received anything
sleep 15

# Kill the subscriber
kill $SUB_PID 2>/dev/null || true

echo ""
echo "=== Test complete - check output above for clock ticks ==="
echo "If you saw timestamp lines, the fix is working!"
echo "If no timestamps appeared, the bug is present."

echo ""
echo "=== Test complete ==="
