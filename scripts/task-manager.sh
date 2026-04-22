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
source /scripts/session-manager.sh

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
    return 1
  fi
}

_task_get_field() {
  local name="$1" field="$2"
  jq -r "$field // empty" "$(_task_meta "$name")" 2>/dev/null || echo ""
}

_task_set_status() {
  local name="$1" status="$2"
  local meta; meta="$(_task_meta "$name")"
  {
    flock -x -w 10 9
    local ts; ts="$(now_iso)"
    case "$status" in
      running)
        jq --arg s "$status" --arg ts "$ts" \
          '. + {"status": $s, "updated_at": $ts, "started_at": $ts}' \
          "$meta" | atomic_write_file "$meta"
        ;;
      done|failed)
        jq --arg s "$status" --arg ts "$ts" \
          '. + {"status": $s, "updated_at": $ts, "finished_at": $ts}' \
          "$meta" | atomic_write_file "$meta"
        ;;
      *)
        jq --arg s "$status" --arg ts "$ts" \
          '. + {"status": $s, "updated_at": $ts}' \
          "$meta" | atomic_write_file "$meta"
        ;;
    esac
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
task_create() {
  local name="${1:-}"
  local spec="${2:-}"
  local tool="codex"
  local workdir="$PWD"
  local session_ref=""
  local task_dir meta_file spec_file
  local id created_at codex_session_id="" session_json=""

  shift 2 || true
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --tool)
        tool="${2:-}"
        [[ -n "$tool" ]] || { echo "Missing value for --tool" >&2; return 1; }
        shift 2
        ;;
      --workdir)
        workdir="${2:-}"
        [[ -n "$workdir" ]] || { echo "Missing value for --workdir" >&2; return 1; }
        shift 2
        ;;
      --session)
        session_ref="${2:-}"
        [[ -n "$session_ref" ]] || { echo "Missing value for --session" >&2; return 1; }
        shift 2
        ;;
      *)
        echo "Unknown option: $1" >&2
        return 1
        ;;
    esac
  done

  if [[ ! "$name" =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
    echo "Invalid task name '$name': use lowercase letters, digits, hyphens, underscores" >&2
    return 1
  fi

  if [[ "$tool" != "codex" && "$tool" != "claude" ]]; then
    echo "Invalid tool '$tool'. Use 'codex' or 'claude'." >&2
    return 1
  fi

  mkdir -p "$TASKS_DIR"
  task_dir="$(_task_dir "$name")"
  meta_file="$(_task_meta "$name")"
  spec_file="$(_task_spec "$name")"

  if [[ -e "$task_dir" ]]; then
    echo "Task already exists: $name" >&2
    return 1
  fi

  mkdir -p "$task_dir"

  if [[ -r "$spec" && -f "$spec" ]]; then
    cat "$spec" | atomic_write_file "$spec_file"
  else
    printf '%s\n' "$spec" | atomic_write_file "$spec_file"
  fi

  if [[ -n "$session_ref" ]]; then
    if ! session_json="$(session_find "$session_ref" "$tool")"; then
      echo "No $tool session '$session_ref'" >&2
      return 1
    fi
    if [[ "$session_json" == *$'\n'* ]]; then
      echo "Session reference '$session_ref' is ambiguous for $tool." >&2
      return 1
    fi
    codex_session_id="$(jq -r '.internal_id // ""' <<< "$session_json")"
  else
    codex_session_id="$(_lookup_codex_session_id "$workdir" "$tool")"
  fi

  id="$(gen_uuid)"
  created_at="$(now_iso)"

  jq -n \
    --arg id "$id" \
    --arg name "$name" \
    --arg tool "$tool" \
    --arg workdir "$workdir" \
    --arg codex_session_id "$codex_session_id" \
    --arg created_at "$created_at" \
    '{
      id: $id,
      name: $name,
      status: "pending",
      tool: $tool,
      workdir: $workdir,
      codex_session_id: $codex_session_id,
      created_at: $created_at,
      updated_at: $created_at,
      started_at: null,
      finished_at: null,
      exit_code: null
    }' | atomic_write_file "$meta_file"

  echo "$name"
}

# ── task_run ──────────────────────────────────────────────────────────────────
# Signature:
#   task_run <name> [--wait]
#
# IMPORTANT: Default is ASYNC (SSH-resilient). If connection drops, Codex keeps running.
#   --wait: block and stream output live (for when user is watching)
#
# Async pattern:
#   Launch run-headless.sh as background process (nohup + disown), return immediately.
#   The background subshell updates status/exit_code in metadata when done.
#   Output accumulates in output.md continuously.
#
# Sync pattern (--wait):
#   Block, tee output to both stdout and output.md, update metadata on exit.
task_run() {
  local name="${1:-}"
  local wait_mode=false
  [[ "${2:-}" == "--wait" ]] && wait_mode=true

  local status tool workdir codex_session_id output_file meta_file spec_file tasks_lock

  _require_task "$name" || return 1

  status="$(_task_get_field "$name" '.status')"
  case "$status" in
    pending|failed) ;;
    running) echo "Task '$name' is already running." >&2; return 1 ;;
    done)    echo "Task '$name' is already done. Delete it first to re-run." >&2; return 1 ;;
    *)       echo "Task '$name' has unsupported status '$status'." >&2; return 1 ;;
  esac

  tool="$(_task_get_field "$name" '.tool')"
  workdir="$(_task_get_field "$name" '.workdir')"
  codex_session_id="$(_task_get_field "$name" '.codex_session_id')"
  output_file="$(_task_output "$name")"
  meta_file="$(_task_meta "$name")"
  spec_file="$(_task_spec "$name")"
  tasks_lock="$TASKS_LOCK"

  _task_set_status "$name" "running"

  if [[ "$wait_mode" == true ]]; then
    # Sync: block and stream live output — use when you want to watch Codex work
    local exit_code=0
    CODEX_SESSION_ID="$codex_session_id" \
      /scripts/run-headless.sh "$tool" "$spec_file" \
        --workdir "$workdir" --output-file "$output_file" || exit_code=$?
    { flock -x -w 10 9
      jq --argjson ec "$exit_code" '. + {"exit_code": $ec}' "$meta_file" \
        | atomic_write_file "$meta_file"
    } 9>"$tasks_lock"
    local fs; fs="$([ "$exit_code" -eq 0 ] && echo done || echo failed)"
    _task_set_status "$name" "$fs"
    echo "Task '$name' finished: $fs (exit $exit_code)"
    return "$exit_code"
  fi

  # Async (default): setsid creates a new process session — survives SSH disconnect.
  # The background process updates metadata.json when done.
  local q_session q_tool q_spec q_workdir q_output q_meta q_lock q_name
  q_session=$(printf '%q' "$codex_session_id")
  q_tool=$(printf '%q' "$tool")
  q_spec=$(printf '%q' "$spec_file")
  q_workdir=$(printf '%q' "$workdir")
  q_output=$(printf '%q' "$output_file")
  q_meta=$(printf '%q' "$meta_file")
  q_lock=$(printf '%q' "$tasks_lock")
  q_name=$(printf '%q' "$name")

  setsid bash -c "
    source /scripts/lib.sh
    ec=0
    CODEX_SESSION_ID=$q_session /scripts/run-headless.sh $q_tool $q_spec \
      --workdir $q_workdir --output-file $q_output || ec=\$?
    { flock -x -w 10 9
      jq --argjson ec \"\$ec\" '. + {\"exit_code\": \$ec}' $q_meta \
        | atomic_write_file $q_meta
    } 9>$q_lock
    source /scripts/task-manager.sh
    _task_set_status $q_name \"\$([ \"\$ec\" -eq 0 ] && echo done || echo failed)\"
  " </dev/null >>"$output_file" 2>&1 &
  disown $!

  echo "Task '$name' running in background."
  echo "  Watch:  tail -f $output_file"
  echo "  Status: task_status $name"
}

# ── task_list ─────────────────────────────────────────────────────────────────
task_list() {
  local tool_filter=""
  local status_filter=""
  local file name tool status workdir created
  local found=0

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --tool)
        tool_filter="${2:-}"
        shift 2
        ;;
      --status)
        status_filter="${2:-}"
        [[ -n "$status_filter" ]] || { echo "Missing value for --status" >&2; return 1; }
        shift 2
        ;;
      *)
        echo "Unknown option: $1" >&2
        return 1
        ;;
    esac
  done

  printf '%-20s %-8s %-10s %-30s %s\n' "NAME" "TOOL" "STATUS" "WORKDIR" "CREATED"

  shopt -s nullglob
  for file in "$TASKS_DIR"/*/metadata.json; do
    name="$(jq -r '.name // ""' "$file" 2>/dev/null)"
    tool="$(jq -r '.tool // ""' "$file" 2>/dev/null)"
    status="$(jq -r '.status // ""' "$file" 2>/dev/null)"
    workdir="$(jq -r '.workdir // ""' "$file" 2>/dev/null)"
    created="$(jq -r '.created_at // ""' "$file" 2>/dev/null)"

    [[ -n "$tool_filter" && "$tool" != "$tool_filter" ]] && continue
    [[ -n "$status_filter" && "$status" != "$status_filter" ]] && continue

    found=1
    printf '%-20s %-8s %-10s %-30s %s\n' "$name" "$tool" "$status" "$workdir" "$created"
  done
  shopt -u nullglob

  if [[ "$found" -eq 0 ]]; then
    echo "No tasks found."
  fi
}

# ── task_status ───────────────────────────────────────────────────────────────
task_status() {
  local name="${1:-}"
  local status exit_code
  _require_task "$name" || return 1

  status="$(_task_get_field "$name" '.status')"
  exit_code="$(_task_get_field "$name" '.exit_code')"

  printf 'Task:     %s\n' "$(_task_get_field "$name" '.name')"
  printf 'Tool:     %s\n' "$(_task_get_field "$name" '.tool')"
  if [[ -n "$exit_code" ]]; then
    printf 'Status:   %s (exit %s)\n' "$status" "$exit_code"
  else
    printf 'Status:   %s\n' "$status"
  fi
  printf 'Workdir:  %s\n' "$(_task_get_field "$name" '.workdir')"
  printf 'Created:  %s\n' "$(_task_get_field "$name" '.created_at')"
  printf 'Started:  %s\n' "$(_task_get_field "$name" '.started_at')"
  printf 'Finished: %s\n' "$(_task_get_field "$name" '.finished_at')"
  printf '\nSpec (first 5 lines):\n'
  head -5 "$(_task_spec "$name")" | sed 's/^/  /'

  if [[ -f "$(_task_output "$name")" ]]; then
    printf '\nLast output (last 10 lines):\n'
    tail -10 "$(_task_output "$name")" | sed 's/^/  /'
  fi
}

# ── task_output ───────────────────────────────────────────────────────────────
task_output() {
  local name="${1:-}"
  local status
  _require_task "$name" || return 1

  status="$(_task_get_field "$name" '.status')"
  case "$status" in
    pending)
      echo "Task '$name' is pending and has not been run yet. Use: task_run $name"
      ;;
    running)
      echo "Task '$name' is still running. Try again later."
      ;;
    done|failed)
      if [[ -f "$(_task_output "$name")" ]]; then
        cat "$(_task_output "$name")"
      else
        echo "No output captured for task '$name'."
      fi
      ;;
    *)
      echo "Task '$name' has unknown status '$status'."
      ;;
  esac
}

# ── task_delete ───────────────────────────────────────────────────────────────
task_delete() {
  local name="${1:-}"
  local status
  _require_task "$name" || return 1

  status="$(_task_get_field "$name" '.status')"
  if [[ "$status" == "running" ]]; then
    echo "Task '$name' is running and cannot be deleted." >&2
    return 1
  fi

  rm -rf "$(_task_dir "$name")"
  echo "Deleted task: $name"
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
