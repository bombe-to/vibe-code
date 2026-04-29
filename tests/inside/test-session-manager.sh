#!/usr/bin/env bash
# inside/test-session-manager.sh – Unit tests for session-manager.sh functions.
# Executed INSIDE the container via docker exec.
set -euo pipefail

source /scripts/lib.sh
source /scripts/session-manager.sh
source "${TEST_HELPERS_DIR:-/tmp/test-helpers}/helpers.sh"

# ── Override SESSIONS_FILE to an isolated test path ───────────────────────────
TEST_TMP_DIR="${TMPDIR:-/tmp}"
TEST_WORKDIR_ROOT="${TEST_WORKDIR_ROOT:-/workspace/test-projects}"
TEST_RECOVERY_ROOT="${TEST_RECOVERY_ROOT:-$TEST_TMP_DIR/session-recovery}"
SESSIONS_FILE="$TEST_TMP_DIR/test-sessions.json"
SESSIONS_LOCK="${SESSIONS_FILE}.lock"
RAW_CLAUDE_DIR="$TEST_TMP_DIR/test-raw-claude"
RAW_CODEX_DB="$TEST_TMP_DIR/test-codex.sqlite"

_reset() {
  rm -f "$SESSIONS_FILE" "$SESSIONS_LOCK"
  rm -rf "$RAW_CLAUDE_DIR"
  rm -f "$RAW_CODEX_DB"
}

# ═══════════════════════════════════════════════════════════════════════════════

section "lib.sh: gen_uuid"

UUID1="$(gen_uuid)"
UUID2="$(gen_uuid)"
assert_ne "gen_uuid produces non-empty value"         ""       "$UUID1"
assert_ne "gen_uuid produces unique values each call" "$UUID1" "$UUID2"
# Basic UUID format check (8-4-4-4-12 hex chars)
if [[ "$UUID1" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]; then
  pass "gen_uuid output matches UUID format"
else
  fail "gen_uuid output does not match UUID format" "$UUID1"
fi

section "lib.sh: now_iso"

NOW="$(now_iso)"
assert_ne "now_iso returns non-empty" "" "$NOW"
if [[ "$NOW" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]; then
  pass "now_iso output matches ISO 8601 format"
else
  fail "now_iso output does not match ISO 8601" "$NOW"
fi

section "lib.sh: json_field"

JSON='{"tool":"claude","name":"my-feat","nested":{"val":42}}'
assert_eq "json_field extracts string"          "claude"  "$(json_field "$JSON" '.tool')"
assert_eq "json_field extracts nested value"    "42"      "$(json_field "$JSON" '.nested.val')"
assert_eq "json_field returns fallback on null" "default" "$(json_field "$JSON" '.missing' 'default')"

section "lib.sh: json_file_valid / sessions_json_skeleton"

TMP_JSON="$(mktemp)"
printf '{}' > "$TMP_JSON"
assert_ok   "json_file_valid accepts valid JSON"  json_file_valid "$TMP_JSON"
printf 'NOT JSON' > "$TMP_JSON"
assert_fail "json_file_valid rejects invalid JSON" json_file_valid "$TMP_JSON"
sessions_json_skeleton > "$TMP_JSON"
assert_ok   "sessions_json_skeleton produces valid JSON" json_file_valid "$TMP_JSON"
assert_json_eq "skeleton has version 1" "$TMP_JSON" '.version' "1"
rm -f "$TMP_JSON"

# ═══════════════════════════════════════════════════════════════════════════════

section "session_save: new session"
_reset

ID="$(session_save "" "claude" "int-001" "$TEST_WORKDIR_ROOT/proj-a" "feat-a")"
assert_ne "session_save returns non-empty ID" "" "$ID"
assert_json_valid "sessions.json is valid after save" "$SESSIONS_FILE"
assert_json_eq    "session count is 1"           "$SESSIONS_FILE" '.sessions | length' "1"
assert_json_eq    "tool is saved correctly"      "$SESSIONS_FILE" '.sessions[0].tool' "claude"
assert_json_eq    "name is saved correctly"      "$SESSIONS_FILE" '.sessions[0].name' "feat-a"
assert_json_eq    "workdir is saved correctly"   "$SESSIONS_FILE" '.sessions[0].workdir' "$TEST_WORKDIR_ROOT/proj-a"
assert_json_eq    "internal_id is saved"         "$SESSIONS_FILE" '.sessions[0].internal_id' "int-001"
assert_ne         "created_at is set"            "" "$(jq -r '.sessions[0].created_at' "$SESSIONS_FILE")"
assert_ne         "last_used_at is set"          "" "$(jq -r '.sessions[0].last_used_at' "$SESSIONS_FILE")"

section "session_save: second session (different tool)"
session_save "" "codex" "int-002" "$TEST_WORKDIR_ROOT/proj-b" "codex-b" >/dev/null
assert_json_eq "session count is 2 after second save" "$SESSIONS_FILE" '.sessions | length' "2"

section "session_save: update existing session"
session_save "$ID" "claude" "int-001-v2" "$TEST_WORKDIR_ROOT/proj-a-v2" "feat-a" >/dev/null
assert_json_eq "session count stays at 2 after update" "$SESSIONS_FILE" '.sessions | length' "2"
assert_json_eq "internal_id updated" "$SESSIONS_FILE" \
  '.sessions[] | select(.id == "'"$ID"'") | .internal_id' "int-001-v2"

section "session_save: update without name does not clear existing name"
session_save "$ID" "claude" "int-001-v3" "$TEST_WORKDIR_ROOT/proj-a" "" >/dev/null
assert_json_eq "name preserved when save called with empty name" "$SESSIONS_FILE" \
  '.sessions[] | select(.id == "'"$ID"'") | .name' "feat-a"

# ═══════════════════════════════════════════════════════════════════════════════

section "session_find: by exact name"
_reset
session_save "" "claude" "i1" "/wd1" "my-feature" >/dev/null

FOUND="$(session_find "my-feature" "claude")"
assert_ne "session_find by name returns result" "" "$FOUND"
assert_eq "found session has correct name" \
  "my-feature" "$(json_field "$FOUND" '.name')"

section "session_find: by ID prefix"
FULL_ID="$(session_find "my-feature" | jq -r '.id')"
PREFIX="${FULL_ID:0:8}"
FOUND_BY_PREFIX="$(session_find "$PREFIX")"
assert_ne "session_find by ID prefix returns result" "" "$FOUND_BY_PREFIX"
assert_eq "found by prefix matches same ID" "$FULL_ID" "$(json_field "$FOUND_BY_PREFIX" '.id')"

section "session_find: not found returns exit 1"
assert_fail "session_find returns 1 for missing name" session_find "does-not-exist"

section "session_find: recovers missing Claude session from raw data"
_reset
CLAUDE_RAW_ID="12345678-1234-1234-1234-1234567890ab"
mkdir -p "$RAW_CLAUDE_DIR/projects/test-proj" "$RAW_CLAUDE_DIR/session-env/$CLAUDE_RAW_ID"
cat > "$RAW_CLAUDE_DIR/projects/test-proj/$CLAUDE_RAW_ID.jsonl" <<'EOF'
{"type":"user","cwd":"__RECOVERED_CLAUDE__","sessionId":"12345678-1234-1234-1234-1234567890ab"}
EOF
sed -i "s#__RECOVERED_CLAUDE__#$TEST_RECOVERY_ROOT/recovered-claude#" "$RAW_CLAUDE_DIR/projects/test-proj/$CLAUDE_RAW_ID.jsonl"
RECOVERED_CLAUDE="$(session_find "12345678-1234" "claude")"
assert_eq "recovered Claude session keeps raw internal_id" \
  "$CLAUDE_RAW_ID" "$(json_field "$RECOVERED_CLAUDE" '.internal_id')"
assert_json_eq "Claude recovery imports into sessions index" \
  "$SESSIONS_FILE" '.sessions | length' "1"
assert_json_eq "Claude recovery stores recovered workdir" \
  "$SESSIONS_FILE" '.sessions[0].workdir' "$TEST_RECOVERY_ROOT/recovered-claude"

section "session_find: recovers missing Codex session from sqlite cwd"
_reset
if command -v sqlite3 >/dev/null 2>&1; then
  sqlite3 "$RAW_CODEX_DB" <<'EOF'
CREATE TABLE threads (
  id TEXT PRIMARY KEY,
  cwd TEXT NOT NULL,
  updated_at INTEGER NOT NULL,
  updated_at_ms INTEGER,
  title TEXT
);
INSERT INTO threads (id, cwd, updated_at, updated_at_ms, title)
VALUES
  ('codex-old', '__RECOVERED_CODEX__', 1, 1000, 'old'),
  ('codex-new', '__RECOVERED_CODEX__', 2, 2000, 'new');
EOF
  sqlite3 "$RAW_CODEX_DB" \
    "UPDATE threads SET cwd = '$(printf '%s' "$TEST_RECOVERY_ROOT/recovered-codex" | sed "s/'/''/g")';"
  HOST_CWD="$TEST_RECOVERY_ROOT/recovered-codex"
  RECOVERED_CODEX="$(session_find "does-not-exist" "codex")"
  assert_eq "Codex recovery picks most recent thread for cwd" \
    "codex-new" "$(json_field "$RECOVERED_CODEX" '.internal_id')"
  assert_json_eq "Codex recovery imports into sessions index" \
    "$SESSIONS_FILE" '.sessions | length' "1"
  assert_json_eq "Codex recovery stores recovered cwd" \
    "$SESSIONS_FILE" '.sessions[0].workdir' "$TEST_RECOVERY_ROOT/recovered-codex"
else
  skip "Codex recovery test (sqlite3 not installed)"
fi

section "session_find: ambiguous returns exit 2 and multiple results"
_reset
session_save "" "claude" "ia1" "/wd" "name-a" >/dev/null
session_save "" "claude" "ia2" "/wd" "name-b" >/dev/null
# Get first two chars of each ID to create ambiguous prefix
ID_A="$(session_find "name-a" | jq -r '.id')"
ID_B="$(session_find "name-b" | jq -r '.id')"
# Find a common prefix (if any) - if not, skip this test
COMMON=""
for i in 1 2 3 4; do
  if [[ "${ID_A:0:$i}" == "${ID_B:0:$i}" ]]; then
    COMMON="${ID_A:0:$i}"
  fi
done
if [[ -n "$COMMON" ]]; then
  AMBIG_OUT="$(session_find "$COMMON" || true)"
  AMBIG_RC=0
  session_find "$COMMON" >/dev/null 2>&1 || AMBIG_RC=$?
  assert_eq "ambiguous prefix returns exit 2" "2" "$AMBIG_RC"
else
  skip "ambiguous prefix test (IDs happen to not share prefix)"
fi

section "session_find: tool filter excludes wrong tool"
_reset
session_save "" "claude" "i1" "/wd" "shared-name" >/dev/null
session_save "" "codex"  "i2" "/wd" "shared-name" >/dev/null
CLAUDE_FIND="$(session_find "shared-name" "claude")"
assert_eq "tool filter returns correct tool" "claude" "$(json_field "$CLAUDE_FIND" '.tool')"

# ═══════════════════════════════════════════════════════════════════════════════

section "session_rename: valid rename"
_reset
ID="$(session_save "" "claude" "i1" "/wd" "old-name")"
session_rename "$ID" "new-name"
assert_json_eq "name updated after rename" "$SESSIONS_FILE" \
  '.sessions[] | select(.id == "'"$ID"'") | .name' "new-name"

section "session_rename: invalid characters rejected"
assert_fail "session_rename rejects spaces"         session_rename "$ID" "has space"
assert_fail "session_rename rejects special chars"  session_rename "$ID" "has/slash"
assert_fail "session_rename rejects empty name"     session_rename "$ID" ""

section "session_rename: duplicate name rejected"
_reset
ID1="$(session_save "" "claude" "i1" "/wd" "name-x")"
ID2="$(session_save "" "claude" "i2" "/wd" "name-y")"
assert_fail "session_rename rejects duplicate name in same tool" \
  session_rename "$ID2" "name-x"
assert_json_eq "original name unchanged after rejected rename" "$SESSIONS_FILE" \
  '.sessions[] | select(.id == "'"$ID2"'") | .name' "name-y"

section "session_rename: same name allowed across tools"
_reset
ID_C="$(session_save "" "claude" "i1" "/wd" "shared")"
ID_X="$(session_save "" "codex"  "i2" "/wd" "other")"
assert_ok "rename to name used by different tool succeeds" \
  session_rename "$ID_X" "shared"

# ═══════════════════════════════════════════════════════════════════════════════

section "session_delete: by name"
_reset
session_save "" "claude" "i1" "/wd" "to-delete" >/dev/null
session_delete "to-delete" 2>/dev/null
assert_json_eq "session count is 0 after delete" "$SESSIONS_FILE" '.sessions | length' "0"

section "session_delete: not found returns exit 1"
assert_fail "session_delete returns 1 for missing session" \
  session_delete "does-not-exist" 2>/dev/null

section "session_delete: other sessions unaffected"
_reset
session_save "" "claude" "i1" "/wd" "keep-me"   >/dev/null
session_save "" "claude" "i2" "/wd" "delete-me" >/dev/null
session_delete "delete-me" 2>/dev/null
assert_json_eq "remaining session count is 1" "$SESSIONS_FILE" '.sessions | length' "1"
assert_json_eq "correct session kept" "$SESSIONS_FILE" '.sessions[0].name' "keep-me"

# ═══════════════════════════════════════════════════════════════════════════════

section "session_list: empty list"
_reset
OUT="$(session_list)"
assert_contains "empty list message shown" "$OUT" "No"

section "session_list: shows saved sessions"
_reset
session_save "" "claude" "i1" "$TEST_WORKDIR_ROOT/proj-a" "feat-alpha" >/dev/null
session_save "" "codex"  "i2" "$TEST_WORKDIR_ROOT/proj-b" "feat-beta"  >/dev/null
OUT="$(session_list)"
assert_contains "list shows claude session" "$OUT" "feat-alpha"
assert_contains "list shows codex session"  "$OUT" "feat-beta"
assert_contains "list shows tool column"    "$OUT" "claude"

section "session_list: tool filter"
_reset
session_save "" "claude" "i1" "/wd" "only-claude" >/dev/null
session_save "" "codex"  "i2" "/wd" "only-codex"  >/dev/null
OUT="$(session_list "claude")"
assert_contains     "filtered list shows claude session"   "$OUT" "only-claude"
if [[ "$OUT" == *"only-codex"* ]]; then
  fail "filtered list should NOT show codex session"
else
  pass "filtered list excludes codex session"
fi

section "session_list: shows unsaved Claude raw sessions"
_reset
UNSAVED_ID="aaaaaaaa-1234-1234-1234-1234567890ab"
mkdir -p "$RAW_CLAUDE_DIR/projects/test-proj" "$RAW_CLAUDE_DIR/session-env/$UNSAVED_ID"
cat > "$RAW_CLAUDE_DIR/projects/test-proj/$UNSAVED_ID.jsonl" <<'EOF'
{"type":"user","cwd":"__UNSAVED_CLAUDE__","sessionId":"aaaaaaaa-1234-1234-1234-1234567890ab"}
EOF
sed -i "s#__UNSAVED_CLAUDE__#$TEST_RECOVERY_ROOT/unsaved-claude#" "$RAW_CLAUDE_DIR/projects/test-proj/$UNSAVED_ID.jsonl"
OUT="$(session_list)"
assert_contains "list shows raw Claude section" "$OUT" "Claude-Sessions aus Rohdaten"
assert_contains "list marks unsaved Claude session" "$OUT" "(nicht gespeichert)"
assert_contains "list shows unsaved Claude internal_id" "$OUT" "$UNSAVED_ID"

# ═══════════════════════════════════════════════════════════════════════════════

section "_ensure_sessions_file: creates file if missing"
_reset
_ensure_sessions_file
assert_ok "sessions file was created" test -f "$SESSIONS_FILE"
assert_ok "created file is valid JSON" json_file_valid "$SESSIONS_FILE"

section "_ensure_sessions_file: repairs corrupt file"
printf 'CORRUPT' > "$SESSIONS_FILE"
_ensure_sessions_file
assert_ok "corrupt file was repaired" json_file_valid "$SESSIONS_FILE"

# ═══════════════════════════════════════════════════════════════════════════════

summary "Session manager unit tests"
