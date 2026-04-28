#!/usr/bin/env bash
# inside/test-task-manager.sh – Unit tests for task-manager.sh CRUD functions.
# Executed INSIDE the container via docker exec.
#
# NOTE: These tests do NOT run run-headless.sh (that would require live AI).
#       They test only task state management (create/list/status/delete/metadata).
set -euo pipefail

source /scripts/lib.sh
source "${TEST_HELPERS_DIR:-/tmp/test-helpers}/helpers.sh"

# Isolate task state from production /data/tasks
TEST_TMP_DIR="${TMPDIR:-/tmp}"
export TASKS_DIR="$TEST_TMP_DIR/test-tasks-$$"
mkdir -p "$TASKS_DIR"
source /scripts/task-manager.sh

_cleanup() { rm -rf "$TASKS_DIR"; }
trap _cleanup EXIT

# ── task_create ───────────────────────────────────────────────────────────────

section "task_create: basic creation"

SPEC_FILE="$(mktemp)"
printf 'Implement a hello-world function in src/hello.ts\n' > "$SPEC_FILE"

NAME="$(task_create "hello-world" "$SPEC_FILE" --tool codex --workdir /workspace)"
assert_ne "task_create returns task name" "" "$NAME"
assert_ok "task directory was created" test -d "$TASKS_DIR/hello-world"
assert_ok "spec.md was written" test -f "$TASKS_DIR/hello-world/spec.md"
assert_ok "metadata.json was created" test -f "$TASKS_DIR/hello-world/metadata.json"
assert_json_eq "status is pending" "$TASKS_DIR/hello-world/metadata.json" '.status' "pending"
assert_json_eq "tool is codex" "$TASKS_DIR/hello-world/metadata.json" '.tool' "codex"
assert_json_eq "workdir saved" "$TASKS_DIR/hello-world/metadata.json" '.workdir' "/workspace"
assert_contains "spec contains text" "$(cat "$TASKS_DIR/hello-world/spec.md")" "hello-world"

section "task_create: inline spec text (not a file path)"

NAME2="$(task_create "inline-task" "Write a README file" --tool codex)"
assert_ok "inline task directory created" test -d "$TASKS_DIR/inline-task"
assert_contains "inline spec written to spec.md" "$(cat "$TASKS_DIR/inline-task/spec.md")" "README"

section "task_create: duplicate name rejected"

assert_fail "duplicate task name rejected" task_create "hello-world" "$SPEC_FILE"

section "task_create: invalid name rejected"

assert_fail "name with spaces rejected" task_create "has space" "$SPEC_FILE"
assert_fail "name with slash rejected"  task_create "has/slash" "$SPEC_FILE"
assert_fail "empty name rejected"       task_create "" "$SPEC_FILE"

rm -f "$SPEC_FILE"

# ── task_list ─────────────────────────────────────────────────────────────────

section "task_list: shows created tasks"

OUT="$(task_list)"
assert_contains "list shows hello-world" "$OUT" "hello-world"
assert_contains "list shows inline-task" "$OUT" "inline-task"
assert_contains "list shows tool column" "$OUT" "codex"

section "task_list: status filter"

OUT_PENDING="$(task_list --status pending)"
assert_contains "pending filter shows tasks" "$OUT_PENDING" "hello-world"

OUT_DONE="$(task_list --status done)"
if [[ "$OUT_DONE" == *"hello-world"* ]]; then
  fail "done filter should not show pending tasks"
else
  pass "done filter correctly excludes pending tasks"
fi

# ── task_status ───────────────────────────────────────────────────────────────

section "task_status: shows task details"

OUT="$(task_status "hello-world")"
assert_contains "status shows task name"   "$OUT" "hello-world"
assert_contains "status shows tool"        "$OUT" "codex"
assert_contains "status shows status"      "$OUT" "pending"
assert_contains "status shows spec preview" "$OUT" "Spec"

section "task_status: not found exits 1"

assert_fail "task_status for unknown task" task_status "does-not-exist"

# ── task_delete ───────────────────────────────────────────────────────────────

section "task_delete: removes task directory"

task_delete "inline-task"
assert_fail "task directory removed" test -d "$TASKS_DIR/inline-task"
OUT="$(task_list)"
if [[ "$OUT" == *"inline-task"* ]]; then
  fail "deleted task still appears in list"
else
  pass "deleted task does not appear in list"
fi

section "task_delete: not found exits 1"

assert_fail "delete unknown task exits 1" task_delete "does-not-exist"

section "task_delete: cannot delete running task"

# Manually set status to running to test the guard
printf '{"id":"x","name":"fake-run","status":"running","tool":"codex","workdir":"/","created_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-01T00:00:00Z"}' \
  > "$TASKS_DIR/hello-world/metadata.json"
assert_fail "cannot delete a running task" task_delete "hello-world"

# ── task_output ───────────────────────────────────────────────────────────────

section "task_output: pending task shows helpful message"

# Reset hello-world to pending
rm -rf "$TASKS_DIR/hello-world"
SPEC_FILE2="$(mktemp)"
printf 'A test task\n' > "$SPEC_FILE2"
task_create "hello-world" "$SPEC_FILE2" --tool codex >/dev/null
rm -f "$SPEC_FILE2"

OUT="$(task_output "hello-world")"
assert_contains "pending task output message" "$OUT" "pending"

section "task_output: done task shows output.md"

# Simulate a finished task by writing output.md + setting status
printf 'Codex did the thing successfully\n' > "$TASKS_DIR/hello-world/output.md"
jq '.status = "done" | .exit_code = 0' "$TASKS_DIR/hello-world/metadata.json" \
  > "$TASKS_DIR/hello-world/metadata.json.tmp" \
  && mv "$TASKS_DIR/hello-world/metadata.json.tmp" "$TASKS_DIR/hello-world/metadata.json"

OUT="$(task_output "hello-world")"
assert_contains "done task shows output content" "$OUT" "Codex did the thing"

summary "Task manager unit tests"
