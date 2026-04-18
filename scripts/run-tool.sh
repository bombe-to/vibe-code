#!/usr/bin/env bash
# run-tool.sh – Runs inside the container; wraps claude or codex with session management.
#
# Called by the host 'code' script via:
#   docker-compose exec dev /scripts/run-tool.sh <tool> [session_name_or_id]
#
# Flow:
#   1. Parse tool (claude|codex) and optional session reference
#   2. Resolve session reference → internal tool session ID
#   3. cd to the workdir stored in the session (or use current dir for new sessions)
#   4. Launch the tool (resuming if we have an internal_id)
#   5. Capture the session ID the tool used/created
#   6. On exit: call session_prompt_name, then session_save
set -euo pipefail

# shellcheck source=session-manager.sh
source /scripts/session-manager.sh

TOOL="${1:-}"
SESSION_REF="${2:-}"   # name or ID, empty = new session
HOST_CWD="${HOST_CWD:-$PWD}"
EXIT_CODE=0

# ── 1. Validate tool argument ─────────────────────────────────────────────────
if [[ "$TOOL" != "claude" && "$TOOL" != "codex" ]]; then
  echo "Usage: $0 <claude|codex> [session_name_or_id]" >&2
  exit 1
fi

# ── 2. Resolve session reference ─────────────────────────────────────────────
INTERNAL_ID=""
WORKDIR="$HOST_CWD"
SESSION_ID=""

if [[ -n "$SESSION_REF" ]]; then
  if SESSION_JSON="$(session_find "$SESSION_REF" "$TOOL")"; then
    :
  else
    rc=$?
    if [[ $rc -eq 2 ]]; then
      echo "Ambiguous session '$SESSION_REF' for $TOOL:" >&2
      echo "$SESSION_JSON" >&2
    else
      echo "No session '$SESSION_REF' for $TOOL" >&2
    fi
    exit 1
  fi

  INTERNAL_ID="$(python3 -c 'import json,sys; print(json.loads(sys.stdin.read()).get("internal_id",""))' <<< "$SESSION_JSON")"
  WORKDIR="$(python3 -c 'import json,sys; print(json.loads(sys.stdin.read()).get("workdir",""))' <<< "$SESSION_JSON")"
  SESSION_ID="$(python3 -c 'import json,sys; print(json.loads(sys.stdin.read()).get("id",""))' <<< "$SESSION_JSON")"
fi

# ── 3. Change to working directory ───────────────────────────────────────────
if [[ -d "$WORKDIR" ]]; then
  cd "$WORKDIR"
else
  echo "Working directory '$WORKDIR' no longer exists; falling back to $HOME" >&2
  WORKDIR="$HOME"
  cd "$WORKDIR"
fi

# ── 4. Launch the tool ───────────────────────────────────────────────────────
# The tool is launched in a subshell so we can capture its exit code cleanly.

_discover_claude_internal_id() {
  python3 - "$WORKDIR" <<'PY'
import os, sys

root = os.path.expanduser("~/.claude/projects")
latest = ("", -1.0)
if os.path.isdir(root):
    for dirpath, _, filenames in os.walk(root):
        for filename in filenames:
            if not filename.endswith(".jsonl"):
                continue
            path = os.path.join(dirpath, filename)
            try:
                mtime = os.path.getmtime(path)
            except OSError:
                continue
            if mtime > latest[1]:
                latest = (os.path.splitext(filename)[0], mtime)

print(latest[0])
PY
}

_discover_codex_internal_id() {
  python3 - "$WORKDIR" <<'PY'
import os, sqlite3, sys

workdir = sys.argv[1]
db_path = os.path.expanduser("~/.codex/state_5.sqlite")
if not os.path.exists(db_path):
    print("")
    raise SystemExit(0)

conn = sqlite3.connect(db_path)
cur = conn.cursor()
rows = cur.execute(
    """
    SELECT id
    FROM threads
    WHERE cwd = ?
    ORDER BY COALESCE(updated_at_ms, updated_at * 1000) DESC
    LIMIT 1
    """,
    (workdir,),
).fetchall()
print(rows[0][0] if rows else "")
PY
}

_launch_claude() {
  # dangerouslySkipPermissions is already set via settings.json in entrypoint.sh,
  # but we also pass the flag so ad-hoc 'claude' calls outside this wrapper work.
  if [[ -n "$INTERNAL_ID" ]]; then
    claude --dangerously-skip-permissions --resume "$INTERNAL_ID"
  else
    claude --dangerously-skip-permissions
  fi
}

_launch_codex() {
  # Use Codex's documented full-access flag because this container is already
  # the outer isolation boundary.
  if [[ -n "$INTERNAL_ID" ]]; then
    codex resume --dangerously-bypass-approvals-and-sandbox "$INTERNAL_ID"
  else
    codex --dangerously-bypass-approvals-and-sandbox
  fi
}

# ── 4. Run the tool ───────────────────────────────────────────────────────────
_run_tool() {
  if [[ "$TOOL" == "claude" ]]; then
    _launch_claude || EXIT_CODE=$?
  else
    _launch_codex || EXIT_CODE=$?
  fi
}

# ── 5. Capture the internal session ID after the tool exits ──────────────────
_capture_session_id() {
  if [[ -z "$INTERNAL_ID" ]]; then
    if [[ "$TOOL" == "claude" ]]; then
      INTERNAL_ID="$(_discover_claude_internal_id)"
    else
      INTERNAL_ID="$(_discover_codex_internal_id)"
    fi
  fi

  if [[ -z "$SESSION_ID" ]]; then
    if [[ -n "$INTERNAL_ID" ]]; then
      SESSION_ID="$INTERNAL_ID"
    else
      SESSION_ID="$(python3 -c 'import uuid; print(uuid.uuid4())')"
    fi
  fi
}

# ── 6. Prompt for name and persist the session ───────────────────────────────
_post_session() {
  session_prompt_name "$SESSION_ID" "$TOOL"
  local name="${SESSION_PROMPT_NAME:-}"
  session_save "$SESSION_ID" "$TOOL" "$INTERNAL_ID" "$WORKDIR" "$name" >/dev/null
}

_run_tool
_capture_session_id
_post_session
exit "$EXIT_CODE"
