#!/usr/bin/env bash
# test-container-startup.sh – Verify container startup: user mapping, volume
# ownership, sessions.json init, Claude settings injection.
# Runs on the HOST; spins up a dedicated test container.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$REPO_DIR/tests/helpers.sh"

IMAGE="claud-dev:latest"
TEST_CONTAINER="claud-dev-test-startup"
TEST_DATA="$REPO_DIR/tests/data-startup"
HOST_UID="$(id -u)"
HOST_GID="$(id -g)"
DEV_HOME="${DEV_HOME:-/home/dev}"
DEV_CLAUDE_DIR="${DEV_HOME}/.claude"
DEV_CODEX_DIR="${DEV_HOME}/.codex"
DEV_NPM_GLOBAL_DIR="${DEV_HOME}/.npm-global"
DEV_LOCAL_DIR="${DEV_HOME}/.local"

# ── Setup / teardown ──────────────────────────────────────────────────────────

_start_container() {
  rm -rf "$TEST_DATA"
  mkdir -p "$TEST_DATA/claude" "$TEST_DATA/codex" "$TEST_DATA/npm-global" "$TEST_DATA/pip-user"
  printf '{}' > "$TEST_DATA/sessions.json"   # intentionally invalid JSON to test repair

  docker run -d \
    --name "$TEST_CONTAINER" \
    -e HOST_UID="$HOST_UID" \
    -e HOST_GID="$HOST_GID" \
    -e HOST_HOME="$HOME" \
    -v "$TEST_DATA/claude:$DEV_CLAUDE_DIR" \
    -v "$TEST_DATA/codex:$DEV_CODEX_DIR" \
    -v "$TEST_DATA/npm-global:$DEV_NPM_GLOBAL_DIR" \
    -v "$TEST_DATA/pip-user:$DEV_LOCAL_DIR" \
    -v "$TEST_DATA:/data" \
    "$IMAGE" \
    bash -c "sleep 60" >/dev/null
  sleep 2   # give entrypoint time to finish
}

_stop_container() {
  docker rm -f "$TEST_CONTAINER" >/dev/null 2>&1 || true
  rm -rf "$TEST_DATA"
}

_exec() {
  docker exec "$TEST_CONTAINER" "$@"
}

trap _stop_container EXIT

# ── Tests ─────────────────────────────────────────────────────────────────────

section "Container startup: user mapping"

_start_container

DEV_UID="$(_exec id -u dev 2>/dev/null || echo "error")"
DEV_GID="$(_exec id -g dev 2>/dev/null || echo "error")"
assert_eq "dev user UID matches HOST_UID ($HOST_UID)" "$HOST_UID" "$DEV_UID"
assert_eq "dev group GID matches HOST_GID ($HOST_GID)" "$HOST_GID" "$DEV_GID"

section "Container startup: sessions.json init"

assert_ok "sessions.json exists" _exec test -f /data/sessions.json
assert_ok "sessions.json is valid JSON" _exec jq '.' /data/sessions.json
assert_json_eq "sessions.json has version=1" \
  <(_exec cat /data/sessions.json) '.version' "1"

# ── Claude settings ───────────────────────────────────────────────────────────

section "Container startup: Claude Code settings"

SETTINGS_FILE="$DEV_CLAUDE_DIR/settings.json"
assert_ok "settings.json was created" _exec test -f "$SETTINGS_FILE"
assert_ok "settings.json is valid JSON" _exec jq '.' "$SETTINGS_FILE"
assert_ok "dangerouslySkipPermissions is true" \
  _exec jq -e '.dangerouslySkipPermissions == true' "$SETTINGS_FILE"

section "Container startup: corrupt sessions.json is repaired"

# Write corrupt JSON directly on the host (same file, different lifecycle)
printf 'NOT JSON' > "$TEST_DATA/sessions.json"
_stop_container
trap _stop_container EXIT
_start_container   # re-run entrypoint

assert_ok "corrupt sessions.json was repaired" _exec jq '.' /data/sessions.json
assert_json_eq "repaired sessions.json has empty sessions array" \
  <(_exec cat /data/sessions.json) '.sessions | length' "0"

section "Container startup: existing Claude settings are merged, not overwritten"

# Write settings with an extra user key
docker exec "$TEST_CONTAINER" bash -c \
  "printf '{\"myCustomKey\":true}' > \"$DEV_CLAUDE_DIR/settings.json\""
_stop_container
_start_container

MERGED="$(_exec cat "$DEV_CLAUDE_DIR/settings.json")"
assert_contains "custom key preserved after restart" "$MERGED" "myCustomKey"
assert_contains "dangerouslySkipPermissions added" "$MERGED" "dangerouslySkipPermissions"

summary "Container startup"
