# Cluster Subscriber Bug Test Plan

## Overview

This plan demonstrates the cluster `subscriber()` bug and verifies the fix.

**Bug Summary:** When cluster nodes connect with `cluster: true` tokens, the root's `subscriber()` method returns `self.primary` (empty) instead of `self.secondary` (where leaf announcements are stored). This prevents leaves from discovering each other.

## Prerequisites

```bash
cd ~/Projects/moq
export MOQ_CLIENT_TLS_DISABLE_VERIFY=true
```

## Test Setup

### 1. Create a test branch

```bash
git checkout -b rrueth/cluster-bug-test
```

### 2. Generate auth tokens

```bash
just auth-token
```

Verify the cluster token has `cluster: true`:
```bash
cat dev/root.jwt | cut -d'.' -f2 | base64 -d 2>/dev/null
# Should show: {"put":[""],"cluster":true,"get":[""],...}
```

### 3. Build the binaries

```bash
cargo build --bin moq-relay --bin moq-clock
```

## Phase 1: Demonstrate the Bug (Before Fix)

### 1.1 Revert the fix temporarily

```bash
# Save current state
git stash

# Verify cluster.rs has the bug (returns self.primary for cluster connections)
grep -A2 "let subscribe_origin = match token.cluster" rs/moq-relay/src/cluster.rs
# Should show: true => &self.primary  (THIS IS THE BUG)
```

### 1.2 Rebuild with the bug

```bash
cargo build --bin moq-relay
```

### 1.3 Start the cluster (3 terminals)

**Terminal 1 - Root (port 4443):**
```bash
cd ~/Projects/moq
export MOQ_CLIENT_TLS_DISABLE_VERIFY=true
cargo run --bin moq-relay -- dev/root.toml
```

**Terminal 2 - Leaf1 (port 4444):**
```bash
cd ~/Projects/moq
export MOQ_CLIENT_TLS_DISABLE_VERIFY=true
cargo run --bin moq-relay -- dev/leaf.toml
```

**Terminal 3 - Leaf2 (port 4445):**
```bash
cd ~/Projects/moq
export MOQ_CLIENT_TLS_DISABLE_VERIFY=true
cargo run --bin moq-relay -- dev/leaf2.toml
```

### 1.4 Test clock streaming (2 more terminals)

**Terminal 4 - Publisher (connects to leaf1):**
```bash
cd ~/Projects/moq
export MOQ_CLIENT_TLS_DISABLE_VERIFY=true
CLI_TOKEN=$(cat dev/demo-cli.jwt)
cargo run --bin moq-clock -- --url "http://localhost:4444/demo?jwt=$CLI_TOKEN" --broadcast clock publish
```

**Terminal 5 - Subscriber (connects to leaf2):**
```bash
cd ~/Projects/moq
export MOQ_CLIENT_TLS_DISABLE_VERIFY=true
CLI_TOKEN=$(cat dev/demo-cli.jwt)
cargo run --bin moq-clock -- --url "http://localhost:4445/demo?jwt=$CLI_TOKEN" --broadcast clock subscribe
```

### 1.5 Expected Result (BUG PRESENT)

- Publisher shows: clock ticks being published
- Subscriber shows: `waiting for broadcast to be online` (hangs forever)
- No clock ticks appear on subscriber
- Leaf1 and Leaf2 logs show NO "discovered origin" messages for each other

**Root cause:** Leaf announcements go to `secondary`, but root serves `primary` (empty) to cluster nodes.

### 1.6 Stop all processes

Press Ctrl+C in all terminals.

## Phase 2: Apply and Verify the Fix

### 2.1 Restore the fix

```bash
git stash pop

# Verify the fix is in place
grep -A2 "let subscribe_origin = match token.cluster" rs/moq-relay/src/cluster.rs
# Should show: true => &self.secondary  (THIS IS THE FIX)
```

### 2.2 Rebuild with the fix

```bash
cargo build --bin moq-relay
```

### 2.3 Start the cluster again (same 3 terminals as before)

Repeat steps 1.3 (start root, leaf1, leaf2).

### 2.4 Test clock streaming again (same 2 terminals)

Repeat steps 1.4 (start publisher on leaf1, subscriber on leaf2).

### 2.5 Expected Result (BUG FIXED)

- Publisher shows: clock ticks being published
- Subscriber shows: clock ticks being received (timestamps appear every second)
- Leaf1 and Leaf2 logs show "discovered origin" messages
- Messages flow: publisher → leaf1 → root → leaf2 → subscriber

## Summary

| Scenario | Subscriber Output | Leaf Discovery |
|----------|------------------|----------------|
| **Bug present** (`self.primary`) | Hangs on "waiting for broadcast" | No "discovered origin" logs |
| **Bug fixed** (`self.secondary`) | Shows clock ticks | "discovered origin localhost:444x" |

## Files Modified for Fix

1. `rs/moq-relay/src/cluster.rs` - Line ~90: Changed `true => &self.primary` to `true => &self.secondary`

2. `rs/moq-relay/src/auth.rs` - Line 71: Changed `Duration::from_mins(5)` to `Duration::from_secs(5 * 60)` (for stable Rust compatibility)

## Config Files Created/Modified

- `dev/leaf2.toml` - Second leaf node config (port 4445)
- `dev/root.toml` - Added `[iroh]` section, commented out `public` (conflicts with `key`)
- `dev/leaf.toml` - Added `[iroh]` section, commented out `public`
