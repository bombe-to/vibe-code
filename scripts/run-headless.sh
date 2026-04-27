#!/usr/bin/env bash
# run-headless.sh – Runs a tool (codex or claude) non-interactively with a
# prompt read from a spec file. Used by the orchestration system so Claude can
# delegate implementation work to Codex and capture the output.
#
# Usage:
#   /scripts/run-headless.sh <tool> <spec-file> [--workdir /path] [--output-file /path]
#
# Output:
#   - Combined stdout+stderr of the tool is written to --output-file (if given)
#     AND to stdout of this script (so task_run can capture it).
#   - Exit code mirrors the tool's exit code.
#
# Environment (optional, same as run-tool.sh):
#   CODE_WRAPPER_CONFIG_PATH – path to config/settings.yml (falls back to /config/settings.yml)
#   CLAUDE_AUTH_MODE_OVERRIDE – 'api' or 'abo'
set -euo pipefail

source /scripts/lib.sh

TOOL="${1:-}"
SPEC_FILE="${2:-}"
WORKDIR="${PWD}"
OUTPUT_FILE=""

# ── Argument parsing ──────────────────────────────────────────────────────────
shift 2 || true
while [[ $# -gt 0 ]]; do
  case "$1" in
    --workdir)
      WORKDIR="$2"; shift 2 ;;
    --output-file)
      OUTPUT_FILE="$2"; shift 2 ;;
    *)
      echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

# ── Validate ──────────────────────────────────────────────────────────────────
if [[ "$TOOL" != "claude" && "$TOOL" != "codex" ]]; then
  echo "Usage: run-headless.sh <claude|codex> <spec-file> [--workdir /path] [--output-file /path]" >&2
  exit 1
fi

if [[ -z "$SPEC_FILE" || ! -f "$SPEC_FILE" ]]; then
  echo "Spec file not found: $SPEC_FILE" >&2
  exit 1
fi

if [[ ! -d "$WORKDIR" ]]; then
  echo "Working directory not found: $WORKDIR" >&2
  exit 1
fi

CONFIG_PATH="${CODE_WRAPPER_CONFIG_PATH:-/config/settings.yml}"
if [[ ! -f "$CONFIG_PATH" ]]; then
  echo "Config not found: $CONFIG_PATH" >&2
  exit 1
fi

PROMPT="$(cat "$SPEC_FILE")"

cd "$WORKDIR"

# ── Optional: session ID to resume ───────────────────────────────────────────
# Passed in from task_run via env var or argument.
# If set, Codex will resume this session instead of starting fresh.
CODEX_SESSION_ID="${CODEX_SESSION_ID:-}"
CMD=()

# ── Build the command ─────────────────────────────────────────────────────────
_build_codex_headless_cmd() {
  local disable_sandbox
  local sandbox_mode
  local common_args=()

  # Use 'codex exec' for non-interactive headless execution
  CMD=(codex exec)

  disable_sandbox="$(config_bool "$CONFIG_PATH" '.defaults.codex.disable_sandbox' 'true')"
  if [[ "$disable_sandbox" == "true" ]]; then
    CMD+=(--dangerously-bypass-approvals-and-sandbox)
  else
    sandbox_mode="$(config_string "$CONFIG_PATH" '.defaults.codex.sandbox_mode' 'workspace-write')"
    CMD+=(--sandbox "$sandbox_mode")
  fi

  mapfile -t common_args < <(config_list "$CONFIG_PATH" '.defaults.codex.common_args')
  CMD+=("${common_args[@]}")

  if [[ -n "$CODEX_SESSION_ID" ]]; then
    CMD+=(resume "$CODEX_SESSION_ID")
  fi

  CMD+=("$PROMPT")
}

_build_claude_headless_cmd() {
  local auth_mode="${CLAUDE_AUTH_MODE_OVERRIDE:-}"
  local disable_permissions
  local common_args=()
  local mode_args=()

  CMD=(claude)

  if [[ -z "$auth_mode" ]]; then
    auth_mode="$(config_string "$CONFIG_PATH" '.defaults.claude.auth_mode' 'abo')"
  fi

  mapfile -t common_args < <(config_list "$CONFIG_PATH" '.defaults.claude.common_args')
  CMD+=("${common_args[@]}")

  disable_permissions="$(config_bool "$CONFIG_PATH" '.defaults.claude.disable_permissions' 'true')"
  if [[ "$disable_permissions" == "true" ]]; then
    CMD+=(--dangerously-skip-permissions)
  fi

  case "$auth_mode" in
    api)
      mapfile -t mode_args < <(config_list "$CONFIG_PATH" '.defaults.claude.api_args')
      if [[ -z "${ANTHROPIC_API_KEY:-}" ]]; then
        echo "Claude API mode selected but ANTHROPIC_API_KEY is empty in .env" >&2
        exit 1
      fi
      ;;
    abo)
      unset ANTHROPIC_API_KEY ANTHROPIC_BASE_URL
      mapfile -t mode_args < <(config_list "$CONFIG_PATH" '.defaults.claude.abo_args')
      ;;
    *)
      echo "Unsupported Claude auth_mode in $CONFIG_PATH: $auth_mode" >&2
      exit 1
      ;;
  esac

  CMD+=("${mode_args[@]}")
  CMD+=(--print "$PROMPT")
}

# ── Run ───────────────────────────────────────────────────────────────────────
if [[ "$TOOL" == "codex" ]]; then
  _build_codex_headless_cmd
else
  _build_claude_headless_cmd
fi

# Codex requires a TTY even in headless mode — wrap with script to fake one.
_run_cmd() {
  if [[ "$TOOL" == "codex" ]]; then
    script -q /dev/null -c "$(printf '%q ' "${CMD[@]}")" 2>&1
  else
    "${CMD[@]}" 2>&1
  fi
}

EXIT_CODE=0
if [[ -n "$OUTPUT_FILE" ]]; then
  _run_cmd | tee "$OUTPUT_FILE" || true
  EXIT_CODE="${PIPESTATUS[0]}"
else
  _run_cmd || EXIT_CODE=$?
fi

echo "run-headless: exit $EXIT_CODE" >&2
exit "$EXIT_CODE"
