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
#   6. On exit: call session_save, then apply naming (preset or prompt)
set -euo pipefail

# shellcheck source=lib.sh
source /scripts/lib.sh
# shellcheck source=session-manager.sh
source /scripts/session-manager.sh

TOOL="${1:-}"
SESSION_REF="${2:-}"   # name or ID to resume, OR desired name for a new session
HOST_CWD="${HOST_CWD:-$PWD}"
CONFIG_PATH="${CODE_WRAPPER_CONFIG_PATH:-}"
CLAUDE_AUTH_MODE_OVERRIDE="${CLAUDE_AUTH_MODE_OVERRIDE:-}"
EXIT_CODE=0
PRESET_NAME=""   # name pre-set by user at launch (skips end-of-session prompt)

# ── 1. Validate tool argument ─────────────────────────────────────────────────
if [[ "$TOOL" != "claude" && "$TOOL" != "codex" ]]; then
  echo "Usage: $0 <claude|codex> [session_name_or_id]" >&2
  exit 1
fi

if [[ -z "$CONFIG_PATH" || ! -f "$CONFIG_PATH" ]]; then
  echo "Missing wrapper config. Start this via the host-side 'code' wrapper." >&2
  exit 1
fi

# ── 2. Resolve session reference ─────────────────────────────────────────────
INTERNAL_ID=""
WORKDIR="$HOST_CWD"
SESSION_ID=""

if [[ -n "$SESSION_REF" ]]; then
  SESSION_JSON=""
  SESSION_FIND_RC=0
  SESSION_JSON="$(session_find "$SESSION_REF" "$TOOL")" || SESSION_FIND_RC=$?

  if [[ $SESSION_FIND_RC -eq 0 ]]; then
    # Found existing session — resume it
    INTERNAL_ID="$(jq -r '.internal_id // ""' <<< "$SESSION_JSON")"
    WORKDIR="$(jq -r '.workdir // ""' <<< "$SESSION_JSON")"
    SESSION_ID="$(jq -r '.id // ""' <<< "$SESSION_JSON")"
  elif [[ $SESSION_FIND_RC -eq 1 ]]; then
    # Not found — treat SESSION_REF as desired name for a new session
    PRESET_NAME="$SESSION_REF"
    echo "No session '$SESSION_REF' found — starting new session with that name." >&2
  elif [[ $SESSION_FIND_RC -eq 2 ]]; then
    echo "Ambiguous session '$SESSION_REF' for $TOOL:" >&2
    echo "$SESSION_JSON" >&2
    exit 1
  else
    exit 1
  fi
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
  local root="${HOME}/.claude/projects"
  [[ -d "$root" ]] || { echo ""; return 0; }
  # Find the most recently modified .jsonl file; its basename (without extension)
  # is the Claude session ID used by --resume.
  find "$root" -name "*.jsonl" -exec stat -c "%Y %n" {} \; 2>/dev/null \
    | sort -rn \
    | head -1 \
    | awk '{print $2}' \
    | xargs -r basename \
    | sed 's/\.jsonl$//'
}

_discover_codex_internal_id() {
  local db_path="${HOME}/.codex/state_5.sqlite"
  [[ -f "$db_path" ]] || { echo ""; return 0; }
  # Escape every single quote in WORKDIR before interpolating into SQL.
  local safe_wd
  safe_wd="$(printf '%s' "$WORKDIR" | sed "s/'/''/g")"
  sqlite3 "$db_path" \
    "SELECT id FROM threads WHERE cwd = '${safe_wd}'
     ORDER BY COALESCE(updated_at_ms, updated_at * 1000) DESC LIMIT 1" \
    2>/dev/null || echo ""
}

_launch_claude() {
  local auth_mode="$CLAUDE_AUTH_MODE_OVERRIDE"
  local disable_permissions
  local cmd=(claude)
  local common_args=()
  local mode_args=()

  if [[ -z "$auth_mode" ]]; then
    auth_mode="$(config_string "$CONFIG_PATH" '.defaults.claude.auth_mode' 'abo')"
  fi

  mapfile -t common_args < <(config_list "$CONFIG_PATH" '.defaults.claude.common_args')
  cmd+=("${common_args[@]}")

  disable_permissions="$(config_bool "$CONFIG_PATH" '.defaults.claude.disable_permissions' 'true')"
  if [[ "$disable_permissions" == "true" ]]; then
    cmd+=(--dangerously-skip-permissions)
  fi

  case "$auth_mode" in
    api)
      mapfile -t mode_args < <(config_list "$CONFIG_PATH" '.defaults.claude.api_args')
      if [[ -z "${ANTHROPIC_API_KEY:-}" ]]; then
        echo "Claude API mode selected but ANTHROPIC_API_KEY is empty in .env" >&2
        return 1
      fi
      ;;
    abo)
      unset ANTHROPIC_API_KEY ANTHROPIC_BASE_URL
      mapfile -t mode_args < <(config_list "$CONFIG_PATH" '.defaults.claude.abo_args')
      ;;
    *)
      echo "Unsupported Claude auth_mode in $CONFIG_PATH: $auth_mode" >&2
      return 1
      ;;
  esac

  cmd+=("${mode_args[@]}")

  if [[ -n "$INTERNAL_ID" ]]; then
    cmd+=(--resume "$INTERNAL_ID")
  fi

  "${cmd[@]}"
}

_launch_codex() {
  local disable_sandbox
  local sandbox_mode
  local approval_policy
  local cmd=(codex)
  local common_args=()

  if [[ -n "$INTERNAL_ID" ]]; then
    cmd+=(resume)
  fi

  disable_sandbox="$(config_bool "$CONFIG_PATH" '.defaults.codex.disable_sandbox' 'true')"
  if [[ "$disable_sandbox" == "true" ]]; then
    cmd+=(--dangerously-bypass-approvals-and-sandbox)
  else
    sandbox_mode="$(config_string "$CONFIG_PATH" '.defaults.codex.sandbox_mode' 'workspace-write')"
    approval_policy="$(config_string "$CONFIG_PATH" '.defaults.codex.approval_policy' 'on-request')"
    cmd+=(--sandbox "$sandbox_mode" --ask-for-approval "$approval_policy")
  fi

  mapfile -t common_args < <(config_list "$CONFIG_PATH" '.defaults.codex.common_args')
  cmd+=("${common_args[@]}")

  if [[ -n "$INTERNAL_ID" ]]; then
    cmd+=("$INTERNAL_ID")
  fi

  "${cmd[@]}"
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
      SESSION_ID="$(gen_uuid)"
    fi
  fi
}

# ── 6. Persist the session and then apply naming ─────────────────────────────
_post_session() {
  local name="${PRESET_NAME:-}"
  SESSION_ID="$(session_save "$SESSION_ID" "$TOOL" "$INTERNAL_ID" "$WORKDIR")"

  if [[ -z "$name" ]]; then
    session_prompt_name "$SESSION_ID" "$TOOL"
    name="${SESSION_PROMPT_NAME:-}"
  fi

  if [[ -n "$name" ]]; then
    session_rename "$SESSION_ID" "$name" >/dev/null
  fi
}

_on_exit() {
  _capture_session_id
  _post_session
}
trap '_on_exit' EXIT

_run_tool
exit "$EXIT_CODE"
