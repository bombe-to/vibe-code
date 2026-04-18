#!/usr/bin/env bash
# session-manager.sh – CRUD operations on /data/sessions.json
#
# This script runs INSIDE the container. It is sourced by run-tool.sh and also
# called directly by the host-side 'code' script via 'docker-compose exec'.
#
# sessions.json schema:
# {
#   "version": 1,
#   "sessions": [
#     {
#       "id":          "uuid-v4",           # our internal stable ID
#       "name":        "my-feature",        # user-provided friendly name (optional)
#       "tool":        "claude|codex",
#       "internal_id": "tool-session-id",   # ID used by claude --resume / codex --resume
#       "workdir":     "/abs/path",         # working dir when session was created
#       "created_at":  "ISO8601",
#       "last_used_at":"ISO8601"
#     }
#   ]
# }

SESSIONS_FILE="/data/sessions.json"
SESSION_PROMPT_NAME=""

_now_iso() {
  python3 - <<'PY'
from datetime import datetime, timezone
print(datetime.now(timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z"))
PY
}

_ensure_sessions_file() {
  mkdir -p "$(dirname "$SESSIONS_FILE")"
  if [[ ! -s "$SESSIONS_FILE" ]]; then
    printf '{ "version": 1, "sessions": [] }\n' | _atomic_write_json
  fi
  if ! python3 -m json.tool "$SESSIONS_FILE" >/dev/null 2>&1; then
    printf '{ "version": 1, "sessions": [] }\n' | _atomic_write_json
  fi
}

_atomic_write_json() {
  local tmp_file
  tmp_file="$(mktemp "${SESSIONS_FILE}.tmp.XXXXXX")"
  cat > "$tmp_file"
  chmod 600 "$tmp_file"
  if id dev >/dev/null 2>&1; then
    chown dev:dev "$tmp_file" 2>/dev/null || true
  fi
  mv "$tmp_file" "$SESSIONS_FILE"
}

# ── session_list ──────────────────────────────────────────────────────────────
# Print a formatted table of all sessions to stdout.
# Columns: NAME (or ID if unnamed), TOOL, WORKDIR, LAST USED
session_list() {
  local filter="${1:-}"
  _ensure_sessions_file

  local rows
  rows="$(
    python3 - "$SESSIONS_FILE" "$filter" <<'PY'
import json, sys
from datetime import datetime, timezone

path, tool = sys.argv[1], sys.argv[2]
with open(path, "r", encoding="utf-8") as f:
    data = json.load(f)

today = datetime.now(timezone.utc).date().isoformat()
sessions = data.get("sessions", [])
if tool:
    sessions = [s for s in sessions if s.get("tool") == tool]
sessions.sort(key=lambda s: s.get("last_used_at", ""), reverse=True)

for s in sessions:
    name = s.get("name") or s.get("id", "")
    workdir = s.get("workdir", "")
    last_used = s.get("last_used_at", "")
    is_today = "1" if (last_used or "").startswith(today) else "0"
    print("\t".join([name, s.get("tool", ""), workdir, last_used, is_today]))
PY
  )"

  if [[ -z "$rows" ]]; then
    if [[ -n "$filter" ]]; then
      echo "No $filter sessions yet."
    else
      echo "No sessions yet."
    fi
    return 0
  fi

  printf "%-24s %-8s %-48s %s\n" "NAME/ID" "TOOL" "WORKDIR" "LAST USED"
  while IFS=$'\t' read -r name tool workdir last_used is_today; do
    [[ -z "$name" ]] && continue
    if [[ "${#workdir}" -gt 48 ]]; then
      workdir="...${workdir: -45}"
    fi
    if [[ "$is_today" == "1" && -t 1 ]]; then
      printf '\033[32m%-24s %-8s %-48s %s\033[0m\n' "$name" "$tool" "$workdir" "$last_used"
    else
      printf "%-24s %-8s %-48s %s\n" "$name" "$tool" "$workdir" "$last_used"
    fi
  done <<< "$rows"
}

# ── session_find ──────────────────────────────────────────────────────────────
# Find a session by name OR by id (prefix match allowed for IDs).
# Prints the full JSON object of the matching session, or empty string if not found.
# Usage: session_find <name_or_id> <tool>
session_find() {
  local query="$1"
  local tool="${2:-}"
  _ensure_sessions_file
  python3 - "$SESSIONS_FILE" "$query" "$tool" <<'PY'
import json, sys

path, query, tool = sys.argv[1], sys.argv[2], sys.argv[3]
with open(path, "r", encoding="utf-8") as f:
    data = json.load(f)

matches = []
for session in data.get("sessions", []):
    if tool and session.get("tool") != tool:
        continue
    if session.get("name") == query or session.get("id", "").startswith(query):
        matches.append(session)

if not matches:
    sys.exit(1)
if len(matches) > 1:
    for match in matches:
        print(json.dumps(match, separators=(",", ":")))
    sys.exit(2)

print(json.dumps(matches[0], separators=(",", ":")))
PY
}

# ── session_save ──────────────────────────────────────────────────────────────
# Add a new session or update an existing one's last_used_at and name.
# Usage: session_save <id> <tool> <internal_id> <workdir> [name]
session_save() {
  local id="$1"
  local tool="$2"
  local internal_id="$3"
  local workdir="$4"
  local name="${5:-}"
  _ensure_sessions_file

  if [[ -z "$id" ]]; then
    id="$(python3 - <<'PY'
import uuid
print(uuid.uuid4())
PY
)"
  fi

  python3 - "$SESSIONS_FILE" "$id" "$tool" "$internal_id" "$workdir" "$name" <<'PY' | _atomic_write_json
import json, sys
from datetime import datetime, timezone

path, session_id, tool, internal_id, workdir, name = sys.argv[1:]
now = datetime.now(timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")

with open(path, "r", encoding="utf-8") as f:
    data = json.load(f)

sessions = data.setdefault("sessions", [])
for session in sessions:
    if session.get("id") == session_id:
        session["tool"] = tool
        session["internal_id"] = internal_id
        session["workdir"] = workdir
        session["last_used_at"] = now
        if name:
          session["name"] = name
        print(json.dumps(data, indent=2) + "\n", end="")
        break
else:
    sessions.append({
        "id": session_id,
        "name": name,
        "tool": tool,
        "internal_id": internal_id,
        "workdir": workdir,
        "created_at": now,
        "last_used_at": now,
    })
    print(json.dumps(data, indent=2) + "\n", end="")

PY

  echo "$id"
}

# ── session_rename ────────────────────────────────────────────────────────────
# Set or update the friendly name of a session identified by id.
# Usage: session_rename <id> <new_name>
session_rename() {
  local id="$1"
  local new_name="$2"
  _ensure_sessions_file

  if [[ -z "$new_name" || ! "$new_name" =~ ^[A-Za-z0-9._-]+$ ]]; then
    echo "Invalid session name '$new_name'. Use letters, numbers, dot, underscore, or hyphen." >&2
    return 1
  fi

  python3 - "$SESSIONS_FILE" "$id" "$new_name" <<'PY' | _atomic_write_json
import json, sys

path, session_id, new_name = sys.argv[1:]
with open(path, "r", encoding="utf-8") as f:
    data = json.load(f)

sessions = data.get("sessions", [])
target = next((s for s in sessions if s.get("id") == session_id), None)
if target is None:
    print(f"No session '{session_id}'", file=sys.stderr)
    sys.exit(1)

target_tool = target.get("tool")
for session in sessions:
    if session.get("id") != session_id and session.get("tool") == target_tool and session.get("name") == new_name:
        print(f"Session name '{new_name}' is already used for {target_tool}.", file=sys.stderr)
        sys.exit(1)

target["name"] = new_name
print(json.dumps(data, indent=2) + "\n", end="")
PY
}

# ── session_delete ────────────────────────────────────────────────────────────
# Remove a session from the index (does NOT delete claude/codex data on disk).
# Usage: session_delete <id>
session_delete() {
  local id="$1"
  _ensure_sessions_file

  local match
  if match="$(session_find "$id")"; then
    :
  else
    local rc=$?
    if [[ $rc -eq 2 ]]; then
      echo "Session reference '$id' is ambiguous:" >&2
      echo "$match" >&2
      return 2
    fi
    echo "No session '$id'" >&2
    return 1
  fi

  if [[ "$match" == *$'\n'* ]]; then
    echo "Session reference '$id' is ambiguous:" >&2
    echo "$match" >&2
    return 2
  fi

  local resolved_id resolved_name resolved_tool
  resolved_id="$(python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["id"])' <<< "$match")"
  resolved_name="$(python3 -c 'import json,sys; print(json.loads(sys.stdin.read()).get("name",""))' <<< "$match")"
  resolved_tool="$(python3 -c 'import json,sys; print(json.loads(sys.stdin.read()).get("tool",""))' <<< "$match")"

  echo "Deleting session ${resolved_name:-$resolved_id} ($resolved_tool, $resolved_id)" >&2

  python3 - "$SESSIONS_FILE" "$resolved_id" <<'PY' | _atomic_write_json
import json, sys

path, session_id = sys.argv[1:]
with open(path, "r", encoding="utf-8") as f:
    data = json.load(f)

before = len(data.get("sessions", []))
data["sessions"] = [s for s in data.get("sessions", []) if s.get("id") != session_id]
if len(data["sessions"]) == before:
    print(f"No session '{session_id}'", file=sys.stderr)
    sys.exit(1)

print(json.dumps(data, indent=2) + "\n", end="")
PY
}

# ── session_prompt_name ───────────────────────────────────────────────────────
# Interactive prompt shown after a session ends: ask the user if they want to
# save the session under a friendly name.
# Usage: session_prompt_name <id> <tool>
# Reads from /dev/tty directly so it works even when stdin is piped.
session_prompt_name() {
  local id="$1"
  local tool="$2"
  SESSION_PROMPT_NAME=""

  if [[ ! -r /dev/tty ]]; then
    echo "Session ID: $id"
    return 0
  fi

  printf "Save session as a name? [Enter to skip, or type a name]: " > /dev/tty
  if IFS= read -r -t 30 SESSION_PROMPT_NAME < /dev/tty; then
    if [[ -n "$SESSION_PROMPT_NAME" ]] && session_find "$id" "$tool" >/dev/null 2>&1; then
      session_rename "$id" "$SESSION_PROMPT_NAME" || true
    fi
  fi

  echo "Session ID: $id"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  command="${1:-}"
  shift || true
  case "$command" in
    list)
      session_list "${1:-}"
      ;;
    find)
      session_find "${1:-}" "${2:-}"
      ;;
    save)
      session_save "${1:-}" "${2:-}" "${3:-}" "${4:-}" "${5:-}"
      ;;
    rename)
      session_rename "${1:-}" "${2:-}"
      ;;
    delete|rm)
      session_delete "${1:-}"
      ;;
    prompt-name)
      session_prompt_name "${1:-}" "${2:-}"
      ;;
    *)
      echo "Usage: $0 {list [tool]|find <ref> [tool]|save <id> <tool> <internal_id> <workdir> [name]|rename <id> <name>|delete <ref>|prompt-name <id> <tool>}" >&2
      exit 1
      ;;
  esac
fi
