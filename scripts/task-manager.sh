#!/usr/bin/env bash
# task-manager.sh – Manages orchestration tasks for Claude→Codex handoff.
#
# A "task" is a unit of work Claude delegates to Codex (or vice versa):
#   - spec.md    : what Codex should do (written by Claude)
#   - output.md  : what Codex did (captured stdout/stderr from headless run)
#   - metadata.json : id, name, status, tool, workdir, timestamps, exit_code
#
# Tasks live in /data/tasks/<name>/
#
# Callable from inside the container directly, or via host 'code task' subcommand.
#
# Usage (standalone, inside container):
#   /scripts/task-manager.sh create  <name> <spec-file> [--tool codex|claude] [--workdir /path] [--session <name|id>]
#   /scripts/task-manager.sh run     <name>
#   /scripts/task-manager.sh list
#   /scripts/task-manager.sh status  <name>
#   /scripts/task-manager.sh output  <name>
#   /scripts/task-manager.sh delete  <name>
#
# Sourced by run-headless.sh to update task status during a run.
set -euo pipefail

source /scripts/lib.sh

TASKS_DIR="${TASKS_DIR:-/data/tasks}"
TASKS_LOCK="${TASKS_DIR}/.tasks.lock"

# ── Helpers ───────────────────────────────────────────────────────────────────

_task_dir()      { echo "$TASKS_DIR/$1"; }
_task_meta()     { echo "$TASKS_DIR/$1/metadata.json"; }
_task_spec()     { echo "$TASKS_DIR/$1/spec.md"; }
_task_output()   { echo "$TASKS_DIR/$1/output.md"; }

_task_exists() {
  [[ -f "$(_task_meta "$1")" ]]
}

_require_task() {
  local name="$1"
  if ! _task_exists "$name"; then
    echo "Task not found: $name" >&2
    echo "Run 'task-manager.sh list' to see available tasks." >&2
    exit 1
  fi
}

_task_get_field() {
  local name="$1" field="$2"
  jq -r "$field // empty" "$(_task_meta "$name")" 2>/dev/null || echo ""
}

_task_set_status() {
  local name="$1" status="$2"
  local meta; meta="$(_task_meta "$name")"
  { flock -x -w 10 9
    local ts; ts="$(now_iso)"
    local extra_field=""
    case "$status" in
      running)  extra_field=', "started_at": "'"$ts"'"' ;;
      done|failed) extra_field=', "finished_at": "'"$ts"'"' ;;
    esac
    jq --arg s "$status" --argjson ef "{}" \
      '. + {"status": $s, "updated_at": "'"$ts"'"} '"$extra_field" \
      "$meta" | atomic_write_file "$meta"
  } 9>"$TASKS_LOCK"
}

# ── _lookup_codex_session_id ──────────────────────────────────────────────────
# Look up an existing Codex session internal_id for a given workdir from
# sessions.json. Returns the internal_id (empty string if none found).
_lookup_codex_session_id() {
  local workdir="$1" tool="${2:-codex}"
  local sessions_file="${SESSIONS_FILE:-/data/sessions.json}"
  [[ -f "$sessions_file" ]] || { echo ""; return 0; }
  jq -r --arg wd "$workdir" --arg tool "$tool" '
    [ .sessions[]
      | select(.tool == $tool and .workdir == $wd and (.internal_id // "") != "")
    ]
    | sort_by(.last_used_at) | reverse | first
    | .internal_id // ""
  ' "$sessions_file" 2>/dev/null || echo ""
}

# ── task_create ───────────────────────────────────────────────────────────────
# TODO (Codex): Implement task_create
#
# Signature:
#   task_create <name> <spec-file-or-inline-text> [--tool codex|claude] [--workdir /path] [--session <name|id>]
#
# Requirements:
#   - name must match [a-z0-9][a-z0-9_-]* (same rules as session names)
#   - if <spec-file-or-inline-text> is a readable file path → copy it as spec.md
#     otherwise treat the value as inline spec text and write it directly to spec.md
#   - default tool: codex
#   - default workdir: $PWD
#   - fail if task with that name already exists (no silent overwrite)
#   - create $TASKS_DIR/<name>/ directory
#
#   SESSION REUSE (important!):
#   - If --session <name|id> is given: source session-manager.sh, call session_find
#     to get the session JSON, extract .internal_id → store as codex_session_id
#   - If --session is NOT given: call _lookup_codex_session_id "$workdir" "$tool"
#     to auto-detect the most recently used session for that workdir+tool combo
#   - Store the result (may be empty string if no prior session) in metadata.json
#     as "codex_session_id". run-headless.sh will use this for --resume.
#
#   - write metadata.json with fields:
#       id (gen_uuid), name, status="pending", tool, workdir, codex_session_id,
#       created_at (now_iso), updated_at, started_at=null, finished_at=null, exit_code=null
#   - print the task name to stdout on success
#
# Exit codes: 0 success, 1 error
task_create() {
  # TODO: implement
  echo "task_create: not yet implemented" >&2
  exit 1
}

# ── task_run ──────────────────────────────────────────────────────────────────
# TODO (Codex): Implement task_run
#
# Signature:
#   task_run <name>
#
# Requirements:
#   - require task to exist and be in status "pending" or "failed"
#     (allow re-running failed tasks; reject if already running or done)
#   - set status → "running" via _task_set_status
#   - read tool, workdir, codex_session_id from metadata via _task_get_field
#   - pass codex_session_id to run-headless.sh via CODEX_SESSION_ID env var
#     so Codex resumes its existing project session instead of starting fresh
#   - capture combined stdout+stderr from run-headless.sh into output.md
#   - on exit: set status → "done" (exit 0) or "failed" (exit ≠ 0)
#   - write exit_code into metadata.json
#   - print a one-line summary: "Task <name> finished: done|failed (exit N)"
#
# Exit codes: mirror the underlying run-headless.sh exit code
task_run() {
  # TODO: implement
  echo "task_run: not yet implemented" >&2
  exit 1
}

# ── task_list ─────────────────────────────────────────────────────────────────
# TODO (Codex): Implement task_list
#
# Signature:
#   task_list [--tool codex|claude] [--status pending|running|done|failed]
#
# Requirements:
#   - scan $TASKS_DIR for directories containing metadata.json
#   - apply optional filters (tool, status)
#   - print a formatted table with columns:
#       NAME  TOOL  STATUS  WORKDIR  CREATED  (aligned, similar to session_list)
#   - if no tasks match, print "No tasks found."
#
# Exit codes: 0 always
task_list() {
  # TODO: implement
  echo "No tasks found."
}

# ── task_status ───────────────────────────────────────────────────────────────
# TODO (Codex): Implement task_status
#
# Signature:
#   task_status <name>
#
# Requirements:
#   - print a human-readable summary of the task (all metadata fields)
#   - include spec preview (first 5 lines of spec.md) under a "Spec:" header
#   - if output.md exists, include last 10 lines under "Last output:"
#
# Exit codes: 0 found, 1 not found
task_status() {
  # TODO: implement
  echo "task_status: not yet implemented" >&2
  exit 1
}

# ── task_output ───────────────────────────────────────────────────────────────
# TODO (Codex): Implement task_output
#
# Signature:
#   task_output <name>
#
# Requirements:
#   - if output.md exists: print its full contents
#   - if status is "running": print "Task is still running. Try again later."
#   - if status is "pending": print "Task has not been run yet."
#
# Exit codes: 0 found, 1 not found
task_output() {
  # TODO: implement
  echo "task_output: not yet implemented" >&2
  exit 1
}

# ── task_delete ───────────────────────────────────────────────────────────────
# TODO (Codex): Implement task_delete
#
# Signature:
#   task_delete <name>
#
# Requirements:
#   - refuse to delete a task with status "running"
#   - remove the entire $TASKS_DIR/<name>/ directory
#   - print "Deleted task: <name>"
#
# Exit codes: 0 success, 1 error/not-found
task_delete() {
  # TODO: implement
  echo "task_delete: not yet implemented" >&2
  exit 1
}

# ── Dispatch (when called directly, not sourced) ──────────────────────────────
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  CMD="${1:-}"
  shift || true
  case "$CMD" in
    create) task_create "$@" ;;
    run)    task_run    "$@" ;;
    list)   task_list   "$@" ;;
    status) task_status "$@" ;;
    output) task_output "$@" ;;
    delete) task_delete "$@" ;;
    *)
      echo "Usage: task-manager.sh <create|run|list|status|output|delete> [args]" >&2
      exit 1
      ;;
  esac
fi
