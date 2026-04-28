#!/usr/bin/env bash
# test-session-naming.sh – Unit tests for session persistence helpers.
# Runs inside the container and does not require Docker.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$REPO_DIR/tests/helpers.sh"
source "$REPO_DIR/scripts/session-manager.sh"

TEST_TMP_ROOT="${TMPDIR:-/tmp}"
TEST_WORKDIR_ROOT="${TEST_WORKDIR_ROOT:-/workspace/test-projects}"
TEST_TMP_DIR="$(mktemp -d "$TEST_TMP_ROOT/test-session-naming.XXXXXX")"
trap 'rm -rf "$TEST_TMP_DIR"' EXIT

_reset_sessions_file() {
  SESSIONS_FILE="$TEST_TMP_DIR/sessions.json"
  SESSIONS_LOCK="${SESSIONS_FILE}.lock"
  rm -f "$SESSIONS_FILE" "$SESSIONS_LOCK"
  _ensure_sessions_file
}

section "session_save legt neue Session an"

_reset_sessions_file
SAVED_ID="$(session_save "session-001" "claude" "internal-001" "$TEST_WORKDIR_ROOT/workdir-one" "alpha")"
assert_eq "session_save gibt die Session-ID zurueck" "session-001" "$SAVED_ID"
assert_json_valid "sessions.json bleibt gueltig" "$SESSIONS_FILE"
assert_json_eq "genau eine Session wird angelegt" "$SESSIONS_FILE" '.sessions | length' "1"
assert_json_eq "id wird gespeichert" "$SESSIONS_FILE" '.sessions[0].id' "session-001"
assert_json_eq "tool wird gespeichert" "$SESSIONS_FILE" '.sessions[0].tool' "claude"
assert_json_eq "internal_id wird gespeichert" "$SESSIONS_FILE" '.sessions[0].internal_id' "internal-001"
assert_json_eq "workdir wird gespeichert" "$SESSIONS_FILE" '.sessions[0].workdir' "$TEST_WORKDIR_ROOT/workdir-one"
assert_json_eq "name wird gespeichert" "$SESSIONS_FILE" '.sessions[0].name' "alpha"

section "session_save dedupliziert per internal_id"

_reset_sessions_file
FIRST_ID="$(session_save "session-100" "claude" "internal-dup" "$TEST_WORKDIR_ROOT/workdir-a" "first-name")"
SECOND_ID="$(session_save "session-200" "claude" "internal-dup" "$TEST_WORKDIR_ROOT/workdir-b" "renamed")"
assert_eq "erneutes Speichern gibt die bestehende ID zurueck" "$FIRST_ID" "$SECOND_ID"
assert_json_eq "kein Duplikat fuer dieselbe internal_id" "$SESSIONS_FILE" '.sessions | length' "1"
assert_json_eq "urspruengliche id bleibt erhalten" "$SESSIONS_FILE" '.sessions[0].id' "session-100"
assert_json_eq "name wird beim Update aktualisiert" "$SESSIONS_FILE" '.sessions[0].name' "renamed"
assert_json_eq "workdir wird beim Update aktualisiert" "$SESSIONS_FILE" '.sessions[0].workdir' "$TEST_WORKDIR_ROOT/workdir-b"

section "session_find sucht per Name ID-Prefix und internal_id"

_reset_sessions_file
session_save "session-find-001" "claude" "internal-find-001" "$TEST_WORKDIR_ROOT/find-workdir" "find-me" >/dev/null

FOUND_BY_NAME="$(session_find "find-me" "claude")"
assert_eq "find per Name liefert die Session" "session-find-001" "$(jq -r '.id' <<< "$FOUND_BY_NAME")"

FOUND_BY_PREFIX="$(session_find "session-" "claude")"
assert_eq "find per ID-Prefix liefert die Session" "session-find-001" "$(jq -r '.id' <<< "$FOUND_BY_PREFIX")"

FOUND_BY_INTERNAL_ID="$(session_find "internal-find-001" "claude")"
assert_eq "find per internal_id liefert die Session" "session-find-001" "$(jq -r '.id' <<< "$FOUND_BY_INTERNAL_ID")"

section "session_list nutzt id als Fallback bei leerem Namen"

_reset_sessions_file
session_save "session-list-001" "claude" "internal-list-001" "$TEST_WORKDIR_ROOT/list-workdir" "" >/dev/null
LIST_OUTPUT="$(session_list "claude")"
assert_contains "session_list zeigt die Tabellenkopfzeile" "$LIST_OUTPUT" "NAME/ID"
assert_contains "leerer Name faellt auf die id zurueck" "$LIST_OUTPUT" "session-list-001"

section "_post_session speichert vor dem Rename"

POST_SESSION_BLOCK="$(sed -n '/^_post_session() {/,/^}/p' "$REPO_DIR/scripts/run-tool.sh")"
SAVE_LINE="$(grep -n 'session_save ' <<< "$POST_SESSION_BLOCK" | cut -d: -f1 | head -1 || true)"
RENAME_LINE="$(grep -n 'session_rename ' <<< "$POST_SESSION_BLOCK" | cut -d: -f1 | head -1 || true)"

if [[ -n "$SAVE_LINE" && -n "$RENAME_LINE" && "$SAVE_LINE" -lt "$RENAME_LINE" ]]; then
  pass "session_save steht in _post_session vor session_rename"
else
  fail "session_save steht in _post_session vor session_rename" "save line=${SAVE_LINE:-missing}, rename line=${RENAME_LINE:-missing}"
fi

summary "Session naming unit tests"
