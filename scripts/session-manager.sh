#!/usr/bin/env bash
# session-manager.sh – CRUD operations on /data/sessions.json
#
# Runs INSIDE the container. Sourced by run-tool.sh and called directly via
# 'docker-compose exec dev /scripts/session-manager.sh <command>'.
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
SESSION_PROMPT_NAME=""   # written by session_prompt_name, read by caller

# ── Internal helpers ──────────────────────────────────────────────────────────

_ensure_sessions_file() {
  mkdir -p "$(dirname "$SESSIONS_FILE")"
  if [[ ! -s "$SESSIONS_FILE" ]]; then
    printf '{ "version": 1, "sessions": [] }\n' | _atomic_write_json
    return
  fi
  # Validate JSON; reset if corrupt
  if ! jq '.' "$SESSIONS_FILE" >/dev/null 2>&1; then
    echo "sessions.json was corrupt — resetting to empty." >&2
    printf '{ "version": 1, "sessions": [] }\n' | _atomic_write_json
  fi
}

_atomic_write_json() {
  # Reads JSON from stdin, writes to a temp file, then atomically renames it.
  # Using a temp file in the same directory guarantees mv is a rename, not a copy
  # (same filesystem). This is safe for bind-mounted directories.
  local tmp
  tmp="$(mktemp "${SESSIONS_FILE}.tmp.XXXXXX")"
  cat > "$tmp"
  chmod 600 "$tmp"
  chown dev:dev "$tmp" 2>/dev/null || true
  mv "$tmp" "$SESSIONS_FILE"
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
       | .[] | [(.name // .id), .tool, (.workdir // ""), (.last_used_at // "")] | @tsv' \
      "$SESSIONS_FILE" 2>/dev/null || true)"
  else
    rows="$(jq -r \
      '.sessions | sort_by(.last_used_at) | reverse
       | .[] | [(.name // .id), .tool, (.workdir // ""), (.last_used_at // "")] | @tsv' \
      "$SESSIONS_FILE" 2>/dev/null || true)"
  fi

  if [[ -z "$rows" ]]; then
    echo "No ${filter:+$filter }sessions yet."
    return 0
  fi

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
}

# ── session_find ──────────────────────────────────────────────────────────────
# Find a session by name (exact) or ID (prefix match).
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
      '.sessions[] | select(.tool == $tool and (.name == $q or (.id | startswith($q))))' \
      "$SESSIONS_FILE" 2>/dev/null || true)"
  else
    matches="$(jq -c --arg q "$query" \
      '.sessions[] | select(.name == $q or (.id | startswith($q)))' \
      "$SESSIONS_FILE" 2>/dev/null || true)"
  fi

  [[ -z "$matches" ]] && return 1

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
# Usage: session_save <id> <tool> <internal_id> <workdir> [name]
session_save() {
  local id="${1:-}"
  local tool="$2"
  local internal_id="$3"
  local workdir="$4"
  local name="${5:-}"
  _ensure_sessions_file

  [[ -z "$id" ]] && id="$(gen_uuid)"

  local now
  now="$(now_iso)"

  local exists
  exists="$(jq -r --arg id "$id" '[.sessions[] | select(.id == $id)] | length' "$SESSIONS_FILE")"

  if [[ "$exists" -gt 0 ]]; then
    # Update existing entry; only overwrite name when a new name is provided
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
    # Append new entry
    jq --arg id "$id" --arg tool "$tool" --arg iid "$internal_id" \
       --arg wd "$workdir" --arg now "$now" --arg name "$name" \
       '.sessions += [{id: $id, name: $name, tool: $tool, internal_id: $iid, workdir: $wd, created_at: $now, last_used_at: $now}]' \
       "$SESSIONS_FILE" | _atomic_write_json
  fi

  echo "$id"
}

# ── session_rename ────────────────────────────────────────────────────────────
# Set or update the friendly name of a session by its ID.
# Usage: session_rename <id> <new_name>
session_rename() {
  local id="$1"
  local new_name="$2"
  _ensure_sessions_file

  if [[ -z "$new_name" || ! "$new_name" =~ ^[A-Za-z0-9._-]+$ ]]; then
    echo "Invalid name '$new_name'. Use letters, numbers, dot, underscore, or hyphen." >&2
    return 1
  fi

  local target_json
  target_json="$(jq -c --arg id "$id" '.sessions[] | select(.id == $id)' "$SESSIONS_FILE" 2>/dev/null || true)"
  if [[ -z "$target_json" ]]; then
    echo "No session '$id'" >&2
    return 1
  fi

  local target_tool
  target_tool="$(json_field "$target_json" '.tool')"

  local collision
  collision="$(jq -r --arg id "$id" --arg name "$new_name" --arg tool "$target_tool" \
    '[.sessions[] | select(.id != $id and .tool == $tool and .name == $name)] | length' \
    "$SESSIONS_FILE")"
  if [[ "$collision" -gt 0 ]]; then
    echo "Name '$new_name' is already used by another $target_tool session." >&2
    return 1
  fi

  jq --arg id "$id" --arg name "$new_name" \
    '(.sessions[] | select(.id == $id)) |= . + {name: $name}' \
    "$SESSIONS_FILE" | _atomic_write_json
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

  # session_find already guarantees single result at exit 0, but guard anyway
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

  jq --arg id "$resolved_id" \
    '.sessions |= map(select(.id != $id))' \
    "$SESSIONS_FILE" | _atomic_write_json
}

# ── session_prompt_name ───────────────────────────────────────────────────────
# Interactive prompt after a session ends: ask the user for a friendly name.
# Sets SESSION_PROMPT_NAME for the caller to read.
# Reads from /dev/tty so it works even when stdin is redirected.
# Usage: session_prompt_name <id> <tool>
session_prompt_name() {
  local id="$1"
  local tool="$2"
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
