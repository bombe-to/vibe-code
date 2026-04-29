#!/usr/bin/env bash
# session-manager.sh – CRUD operations on /data/sessions.json
#
# Runs INSIDE the container. Sourced by run-tool.sh and called directly via
# 'docker-compose exec dev /scripts/session-manager.sh <command>'.
#
# Multi-session safety: all write operations (save, rename, delete) use flock
# on $SESSIONS_LOCK for an exclusive lock that covers the full read-modify-write
# cycle. Read-only operations (list, find) need no lock because atomic_write_file
# guarantees they always see a complete (old or new) version of the file.
#
# sessions.json schema:
# {
#   "version": 1,
#   "sessions": [
#     {
#       "id":          "uuid-v4",         # our stable internal ID
#       "name":        "my-feature",      # user-provided friendly name (optional)
#       "tool":        "claude|codex",
#       "internal_id": "tool-session-id", # ID used by claude --resume / codex resume
#       "workdir":     "/abs/path",       # working dir when session was created
#       "created_at":  "ISO8601",
#       "last_used_at":"ISO8601"
#     }
#   ]
# }

# shellcheck source=lib.sh
source /scripts/lib.sh

SESSIONS_FILE="/data/sessions.json"
SESSIONS_LOCK="${SESSIONS_FILE}.lock"   # flock target for write serialisation
SESSION_PROMPT_NAME=""                  # written by session_prompt_name, read by caller
RAW_CLAUDE_DIR="${RAW_CLAUDE_DIR:-/data/claude}"
RAW_CODEX_DB="${RAW_CODEX_DB:-/data/codex/state_5.sqlite}"

# ── Internal helpers ──────────────────────────────────────────────────────────

_ensure_sessions_file() {
  # Idempotent: initialise or repair the sessions file.
  # No locking needed here — the writes are idempotent (skeleton ← skeleton).
  mkdir -p "$(dirname "$SESSIONS_FILE")"
  if [[ ! -s "$SESSIONS_FILE" ]]; then
    sessions_json_skeleton | atomic_write_file "$SESSIONS_FILE"
    return
  fi
  if ! sessions_json_file_valid "$SESSIONS_FILE"; then
    echo "sessions.json was invalid — resetting to empty." >&2
    sessions_json_skeleton | atomic_write_file "$SESSIONS_FILE"
  fi
}

_atomic_write_json() {
  # Thin alias so callers written before lib.sh gained atomic_write_file still work.
  atomic_write_file "$SESSIONS_FILE"
}

_session_exists_by_internal_id() {
  local tool="$1" internal_id="$2"
  jq -e --arg tool "$tool" --arg iid "$internal_id" \
    '.sessions[] | select(.tool == $tool and (.internal_id // "") == $iid)' \
    "$SESSIONS_FILE" >/dev/null 2>&1
}

_claude_project_file_for_id() {
  local internal_id="$1"
  [[ -d "$RAW_CLAUDE_DIR/projects" ]] || return 1

  local file
  file="$(find "$RAW_CLAUDE_DIR/projects" -type f -name "${internal_id}.jsonl" 2>/dev/null | head -1 || true)"
  [[ -n "$file" ]] || return 1
  echo "$file"
}

_claude_workdir_for_id() {
  local internal_id="$1"
  local project_file
  project_file="$(_claude_project_file_for_id "$internal_id")" || {
    echo "${HOST_CWD:-$HOME}"
    return 0
  }

  local workdir
  workdir="$(jq -Rr 'fromjson? | .cwd? // empty' "$project_file" 2>/dev/null | head -1)"
  echo "${workdir:-${HOST_CWD:-$HOME}}"
}

_scan_unsaved_claude_sessions() {
  [[ -d "$RAW_CLAUDE_DIR" ]] || return 0

  find "$RAW_CLAUDE_DIR" -type d 2>/dev/null \
    | while IFS= read -r dir; do
        local internal_id workdir
        internal_id="${dir##*/}"
        [[ "$internal_id" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] || continue
        if ! _session_exists_by_internal_id "claude" "$internal_id"; then
          workdir="$(_claude_workdir_for_id "$internal_id")"
          jq -nc --arg id "$internal_id" --arg workdir "$workdir" \
            '{internal_id: $id, workdir: $workdir}'
        fi
      done \
    | sort -u
}

_recover_claude_sessions() {
  local query="$1"
  [[ -d "$RAW_CLAUDE_DIR" ]] || return 1

  local candidates
  candidates="$(
    _scan_unsaved_claude_sessions \
      | jq -c --arg q "$query" 'select((.internal_id // "") | startswith($q))' 2>/dev/null
  )"
  [[ -n "$candidates" ]] || return 1
  echo "$candidates"
}

_recover_codex_sessions() {
  local recovery_cwd="${HOST_CWD:-$PWD}"
  [[ -f "$RAW_CODEX_DB" ]] || return 1
  command -v sqlite3 >/dev/null 2>&1 || return 1

  local safe_cwd
  safe_cwd="$(printf '%s' "$recovery_cwd" | sed "s/'/''/g")"

  sqlite3 -json "$RAW_CODEX_DB" \
    "SELECT id AS internal_id, cwd AS workdir
       FROM threads
      WHERE cwd = '${safe_cwd}'
      ORDER BY COALESCE(updated_at_ms, updated_at * 1000) DESC" 2>/dev/null \
    | jq -c '.[]?' 2>/dev/null \
    | while IFS= read -r raw_json; do
        [[ -z "$raw_json" ]] && continue
        local internal_id
        internal_id="$(json_field "$raw_json" '.internal_id')"
        if ! _session_exists_by_internal_id "codex" "$internal_id"; then
          echo "$raw_json"
        fi
      done
}

_import_recovered_session() {
  local tool="$1" recovered_json="$2"
  local internal_id workdir session_id

  internal_id="$(json_field "$recovered_json" '.internal_id')"
  workdir="$(json_field "$recovered_json" '.workdir' "${HOST_CWD:-$HOME}")"
  session_id="$(session_save "" "$tool" "$internal_id" "$workdir")"
  jq -c --arg id "$session_id" --arg tool "$tool" \
    '. + {id: $id, tool: $tool}' <<< "$recovered_json"
}

_recover_missing_sessions() {
  local query="$1" tool="${2:-}"
  local recovered=""
  local claude_matches="" codex_matches=""

  if [[ -z "$tool" || "$tool" == "claude" ]]; then
    claude_matches="$(_recover_claude_sessions "$query" || true)"
    [[ -n "$claude_matches" ]] && recovered+="$claude_matches"$'\n'
  fi

  if [[ -z "$tool" || "$tool" == "codex" ]]; then
    codex_matches="$(_recover_codex_sessions || true)"
    if [[ -n "$codex_matches" ]]; then
      codex_matches="$(echo "$codex_matches" | head -1)"
      recovered+="$codex_matches"$'\n'
    fi
  fi

  recovered="$(printf '%s' "$recovered" | sed '/^$/d')"
  [[ -n "$recovered" ]] || return 1

  local count
  count="$(printf '%s\n' "$recovered" | wc -l)"
  if [[ "$count" -gt 1 ]]; then
    printf '%s\n' "$recovered"
    return 2
  fi

  if [[ -n "$claude_matches" ]]; then
    _import_recovered_session "claude" "$recovered"
  else
    _import_recovered_session "codex" "$recovered"
  fi
}

# ── session_list ──────────────────────────────────────────────────────────────
# Print a formatted table of all sessions sorted by most-recently-used.
# Columns: NAME/ID, TOOL, WORKDIR, LAST USED
# Today's sessions are highlighted green when writing to a terminal.
# Usage: session_list [tool_filter]
session_list() {
  local filter="${1:-}"
  _ensure_sessions_file
  local today
  today="$(date -u +"%Y-%m-%d")"

  local rows
  if [[ -n "$filter" ]]; then
    rows="$(jq -r --arg tool "$filter" \
      '[.sessions[] | select(.tool == $tool)] | sort_by(.last_used_at) | reverse
       | .[] | [((if ((.name // "") | length) > 0 then .name else .id end) // .id), .tool, (.workdir // ""), (.last_used_at // "")] | @tsv' \
      "$SESSIONS_FILE" 2>/dev/null || true)"
  else
    rows="$(jq -r \
      '.sessions | sort_by(.last_used_at) | reverse
       | .[] | [((if ((.name // "") | length) > 0 then .name else .id end) // .id), .tool, (.workdir // ""), (.last_used_at // "")] | @tsv' \
      "$SESSIONS_FILE" 2>/dev/null || true)"
  fi

  if [[ -n "$rows" ]]; then
    printf "%-24s %-8s %-48s %s\n" "NAME/ID" "TOOL" "WORKDIR" "LAST USED"
    while IFS=$'\t' read -r name tool workdir last_used; do
      [[ -z "$name" ]] && continue
      if [[ "${#workdir}" -gt 48 ]]; then
        workdir="...${workdir: -45}"
      fi
      if [[ "$last_used" == "${today}"* && -t 1 ]]; then
        printf '\033[32m%-24s %-8s %-48s %s\033[0m\n' "$name" "$tool" "$workdir" "$last_used"
      else
        printf "%-24s %-8s %-48s %s\n" "$name" "$tool" "$workdir" "$last_used"
      fi
    done <<< "$rows"
  else
    echo "No ${filter:+$filter }sessions yet."
  fi

  if [[ -z "$filter" || "$filter" == "claude" ]]; then
    local unsaved
    unsaved="$(_scan_unsaved_claude_sessions)"
    if [[ -n "$unsaved" ]]; then
      echo ""
      echo "Claude-Sessions aus Rohdaten:"
      printf "%-24s %-8s %-48s %s\n" "NAME/ID" "TOOL" "WORKDIR" "STATUS"
      while IFS= read -r raw_json; do
        [[ -z "$raw_json" ]] && continue
        local internal_id workdir
        internal_id="$(json_field "$raw_json" '.internal_id')"
        workdir="$(json_field "$raw_json" '.workdir')"
        if [[ "${#workdir}" -gt 48 ]]; then
          workdir="...${workdir: -45}"
        fi
        printf "%-24s %-8s %-48s %s\n" "$internal_id" "claude" "$workdir" "(nicht gespeichert)"
      done <<< "$unsaved"
    fi
  fi
}

# ── session_find ──────────────────────────────────────────────────────────────
# Find a session by name (exact), ID (prefix match), or internal_id (exact/prefix).
# Read-only, no lock.
# Prints one compact JSON object per match to stdout.
# Exit codes: 0 = exactly one match, 1 = no match, 2 = ambiguous (multiple)
# Usage: session_find <name_or_id> [tool]
session_find() {
  local query="$1"
  local tool="${2:-}"
  _ensure_sessions_file

  local matches
  if [[ -n "$tool" ]]; then
    matches="$(jq -c --arg q "$query" --arg tool "$tool" \
      '.sessions[]
       | select(
           .tool == $tool and (
             .name == $q
             or (.id | startswith($q))
             or ((.internal_id // "") == $q)
             or ((.internal_id // "") | startswith($q))
           )
         )' \
      "$SESSIONS_FILE" 2>/dev/null || true)"
  else
    matches="$(jq -c --arg q "$query" \
      '.sessions[]
       | select(
           .name == $q
           or (.id | startswith($q))
           or ((.internal_id // "") == $q)
           or ((.internal_id // "") | startswith($q))
         )' \
      "$SESSIONS_FILE" 2>/dev/null || true)"
  fi

  if [[ -z "$matches" ]]; then
    _recover_missing_sessions "$query" "$tool"
    return $?
  fi

  local count
  count="$(echo "$matches" | wc -l)"
  if [[ "$count" -gt 1 ]]; then
    echo "$matches"
    return 2
  fi

  echo "$matches"
}

# ── session_save ──────────────────────────────────────────────────────────────
# Add a new session or update an existing one (last_used_at, and name if given).
# Prints the session ID to stdout.
# The read-modify-write is wrapped in an exclusive flock so concurrent saves
# from two terminal sessions do not overwrite each other's entry.
# Usage: session_save <id> <tool> <internal_id> <workdir> [name]
session_save() {
  local id="${1:-}" tool="$2" internal_id="$3" workdir="$4" name="${5:-}"
  _ensure_sessions_file
  [[ -z "$id" ]] && id="$(gen_uuid)"
  local now; now="$(now_iso)"
  local exists
  local duplicate_id=""

  {
    flock -x -w 10 9
    if [[ -n "$internal_id" ]]; then
      duplicate_id="$(jq -r --arg tool "$tool" --arg iid "$internal_id" \
        '.sessions[] | select(.tool == $tool and (.internal_id // "") == $iid) | .id' \
        "$SESSIONS_FILE" | head -1)"
      if [[ -n "$duplicate_id" ]]; then
        id="$duplicate_id"
      fi
    fi

    exists="$(jq -r --arg id "$id" '[.sessions[] | select(.id == $id)] | length' "$SESSIONS_FILE")"
    if [[ "$exists" -gt 0 ]]; then
      if [[ -n "$name" ]]; then
        jq --arg id "$id" --arg tool "$tool" --arg iid "$internal_id" \
           --arg wd "$workdir" --arg now "$now" --arg name "$name" \
           '(.sessions[] | select(.id == $id)) |= . + {tool: $tool, internal_id: $iid, workdir: $wd, last_used_at: $now, name: $name}' \
           "$SESSIONS_FILE" | _atomic_write_json
      else
        jq --arg id "$id" --arg tool "$tool" --arg iid "$internal_id" \
           --arg wd "$workdir" --arg now "$now" \
           '(.sessions[] | select(.id == $id)) |= . + {tool: $tool, internal_id: $iid, workdir: $wd, last_used_at: $now}' \
           "$SESSIONS_FILE" | _atomic_write_json
      fi
    else
      jq --arg id "$id" --arg tool "$tool" --arg iid "$internal_id" \
         --arg wd "$workdir" --arg now "$now" --arg name "$name" \
         '.sessions += [{id: $id, name: $name, tool: $tool, internal_id: $iid, workdir: $wd, created_at: $now, last_used_at: $now}]' \
         "$SESSIONS_FILE" | _atomic_write_json
    fi
  } 9>"$SESSIONS_LOCK"

  echo "$id"
}

# ── session_rename ────────────────────────────────────────────────────────────
# Set or update the friendly name of a session by its ID.
# The collision check and write are in one flock block to prevent TOCTOU
# (two sessions renaming to the same name simultaneously).
# Usage: session_rename <id> <new_name>
session_rename() {
  local id="$1" new_name="$2"
  _ensure_sessions_file

  if [[ -z "$new_name" || ! "$new_name" =~ ^[A-Za-z0-9._-]+$ ]]; then
    echo "Invalid name '$new_name'. Use letters, numbers, dot, underscore, or hyphen." >&2
    return 1
  fi

  local target_json="" target_tool="" collision=0

  {
    flock -x -w 10 9
    target_json="$(jq -c --arg id "$id" '.sessions[] | select(.id == $id)' "$SESSIONS_FILE" 2>/dev/null || true)"
    if [[ -n "$target_json" ]]; then
      target_tool="$(json_field "$target_json" '.tool')"
      collision="$(jq -r --arg id "$id" --arg name "$new_name" --arg tool "$target_tool" \
        '[.sessions[] | select(.id != $id and .tool == $tool and .name == $name)] | length' \
        "$SESSIONS_FILE")"
      if [[ "$collision" -eq 0 ]]; then
        jq --arg id "$id" --arg name "$new_name" \
          '(.sessions[] | select(.id == $id)) |= . + {name: $name}' \
          "$SESSIONS_FILE" | _atomic_write_json
      fi
    fi
  } 9>"$SESSIONS_LOCK"

  [[ -z "$target_json" ]]  && { echo "No session '$id'" >&2; return 1; }
  [[ "$collision" -gt 0 ]] && { echo "Name '$new_name' is already used by another $target_tool session." >&2; return 1; }
  return 0
}

# ── session_delete ────────────────────────────────────────────────────────────
# Remove a session from the index (does NOT delete claude/codex history on disk).
# Usage: session_delete <name_or_id>
session_delete() {
  local ref="$1"
  _ensure_sessions_file

  local match
  if ! match="$(session_find "$ref")"; then
    local rc=$?
    if [[ $rc -eq 2 ]]; then
      echo "Session reference '$ref' is ambiguous:" >&2
      echo "$match" >&2
      return 2
    fi
    echo "No session '$ref'" >&2
    return 1
  fi

  if [[ "$match" == *$'\n'* ]]; then
    echo "Session reference '$ref' is ambiguous:" >&2
    echo "$match" >&2
    return 2
  fi

  local resolved_id resolved_name resolved_tool
  resolved_id="$(json_field "$match" '.id')"
  resolved_name="$(json_field "$match" '.name')"
  resolved_tool="$(json_field "$match" '.tool')"

  echo "Deleting session ${resolved_name:-$resolved_id} ($resolved_tool, $resolved_id)" >&2

  {
    flock -x -w 10 9
    jq --arg id "$resolved_id" \
      '.sessions |= map(select(.id != $id))' \
      "$SESSIONS_FILE" | _atomic_write_json
  } 9>"$SESSIONS_LOCK"
}

# ── session_prompt_name ───────────────────────────────────────────────────────
# Interactive prompt after a session ends: ask the user for a friendly name.
# Sets SESSION_PROMPT_NAME for the caller to read.
# Reads from /dev/tty so it works even when stdin is redirected.
# Usage: session_prompt_name <id> <tool>
session_prompt_name() {
  local id="$1" tool="$2"
  SESSION_PROMPT_NAME=""

  if [[ ! -r /dev/tty ]]; then
    echo "Session ID: $id"
    return 0
  fi

  printf '\nSave session as a name? [Enter to skip, or type a name]: ' > /dev/tty
  if IFS= read -r -t 30 SESSION_PROMPT_NAME < /dev/tty; then
    SESSION_PROMPT_NAME="$(echo "$SESSION_PROMPT_NAME" | tr -d '[:space:]')"
    if [[ -n "$SESSION_PROMPT_NAME" ]]; then
      session_rename "$id" "$SESSION_PROMPT_NAME" 2>/dev/null || SESSION_PROMPT_NAME=""
    fi
  fi

  echo "Session ID: $id"
}

# ── Direct invocation dispatch ────────────────────────────────────────────────
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  cmd="${1:-}"
  shift || true
  case "$cmd" in
    list)         session_list    "${1:-}" ;;
    find)         session_find    "${1:-}" "${2:-}" ;;
    save)         session_save    "${1:-}" "${2:-}" "${3:-}" "${4:-}" "${5:-}" ;;
    rename)       session_rename  "${1:-}" "${2:-}" ;;
    delete|rm)    session_delete  "${1:-}" ;;
    prompt-name)  session_prompt_name "${1:-}" "${2:-}" ;;
    *)
      echo "Usage: $0 {list [tool]|find <ref> [tool]|save <id> <tool> <iid> <wd> [name]|rename <id> <name>|delete <ref>|prompt-name <id> <tool>}" >&2
      exit 1
      ;;
  esac
fi
