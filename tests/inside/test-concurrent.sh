#!/usr/bin/env bash
# inside/test-concurrent.sh – Test that concurrent writes to sessions.json
# are serialised correctly by flock. Both terminal sessions writing at the
# same time must not lose each other's data.
# Executed INSIDE the container via docker exec.
set -euo pipefail

source /scripts/lib.sh
source /scripts/session-manager.sh
source "${TEST_HELPERS_DIR:-/tmp/test-helpers}/helpers.sh"

TEST_TMP_DIR="${TMPDIR:-/tmp}"
SESSIONS_FILE="$TEST_TMP_DIR/test-concurrent-sessions.json"
SESSIONS_LOCK="${SESSIONS_FILE}.lock"

_reset() { rm -f "$SESSIONS_FILE" "$SESSIONS_LOCK"; }

section "Concurrent writes: no data loss under parallel session_save"

_reset

N=20
for i in $(seq 1 "$N"); do
  (
    # Re-source so each subshell has the functions
    source /scripts/lib.sh
    source /scripts/session-manager.sh
    SESSIONS_FILE="$TEST_TMP_DIR/test-concurrent-sessions.json"
    SESSIONS_LOCK="${SESSIONS_FILE}.lock"
    session_save "" "claude" "int-$i" "/wd/$i" "concurrent-$i" >/dev/null
  ) &
done
wait

COUNT="$(jq '.sessions | length' "$SESSIONS_FILE" 2>/dev/null || echo 0)"
assert_eq "all $N concurrent writes persisted (no data loss)" "$N" "$COUNT"
assert_ok "sessions.json is valid JSON after concurrent writes" json_file_valid "$SESSIONS_FILE"

section "Concurrent writes: mixed tools (claude + codex) no loss"

_reset

for i in $(seq 1 10); do
  (
    source /scripts/lib.sh; source /scripts/session-manager.sh
    SESSIONS_FILE="$TEST_TMP_DIR/test-concurrent-sessions.json"
    SESSIONS_LOCK="${SESSIONS_FILE}.lock"
    session_save "" "claude" "c-$i" "/wd/$i" "cl-$i" >/dev/null
  ) &
  (
    source /scripts/lib.sh; source /scripts/session-manager.sh
    SESSIONS_FILE="$TEST_TMP_DIR/test-concurrent-sessions.json"
    SESSIONS_LOCK="${SESSIONS_FILE}.lock"
    session_save "" "codex" "x-$i" "/wd/$i" "cx-$i" >/dev/null
  ) &
done
wait

CLAUDE_COUNT="$(jq '[.sessions[] | select(.tool=="claude")] | length' "$SESSIONS_FILE")"
CODEX_COUNT="$(jq '[.sessions[] | select(.tool=="codex")]  | length' "$SESSIONS_FILE")"
assert_eq "all 10 claude sessions saved"      "10" "$CLAUDE_COUNT"
assert_eq "all 10 codex sessions saved"       "10" "$CODEX_COUNT"

section "Concurrent rename + save: no corruption"

_reset
ID="$(session_save "" "claude" "base" "/wd" "original")"

for i in $(seq 1 5); do
  (
    source /scripts/lib.sh; source /scripts/session-manager.sh
    SESSIONS_FILE="$TEST_TMP_DIR/test-concurrent-sessions.json"
    SESSIONS_LOCK="${SESSIONS_FILE}.lock"
    session_save "$ID" "claude" "updated-$i" "/wd-$i" "" >/dev/null
  ) &
done
wait

assert_ok "sessions.json valid after concurrent updates to same entry" \
  json_file_valid "$SESSIONS_FILE"
assert_json_eq "still exactly 1 session after concurrent updates" \
  "$SESSIONS_FILE" '.sessions | length' "1"

summary "Concurrent write safety"
