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

# ── Build the command ─────────────────────────────────────────────────────────
# TODO (Codex): Implement _build_codex_headless_cmd
#
# Requirements:
#   - Read disable_sandbox and common_args from CONFIG_PATH (same as run-tool.sh)
#   - Check `codex --help` for the non-interactive/headless input flag.
#     Likely options: `codex --input "text"` or `codex "text"` as positional arg.
#   - Add --dangerously-bypass-approvals-and-sandbox when disable_sandbox=true
#   - Use a global CMD array (the caller runs "${CMD[@]}")
#
#   SESSION REUSE (key requirement):
#   - If $CODEX_SESSION_ID is non-empty: add the resume flag BEFORE the prompt.
#     For Codex CLI the resume pattern is typically:
#       codex resume <session_id> [--input "additional prompt"]
#     OR: codex [flags] --session <session_id> "prompt"
#     Check `codex resume --help` to confirm the exact syntax.
#   - If $CODEX_SESSION_ID is empty: start a fresh session (no resume flag)
#
# Hint: look at _launch_codex in run-tool.sh for the flag logic.
_build_codex_headless_cmd() {
  # TODO: implement
  echo "_build_codex_headless_cmd: not yet implemented" >&2
  exit 1
}

# TODO (Codex): Implement _build_claude_headless_cmd
#
# Requirements:
#   - Claude Code non-interactive: `claude --print "<prompt>"` (check `claude --help`)
#     The --print flag outputs the response and exits without interactive mode.
#   - Read auth_mode, disable_permissions, common_args from CONFIG_PATH
#   - Apply same auth_mode logic as _launch_claude in run-tool.sh
#   - Do NOT use --resume
#
# Note: Claude headless is less common — Codex is the default implementation tool.
_build_claude_headless_cmd() {
  # TODO: implement
  echo "_build_claude_headless_cmd: not yet implemented" >&2
  exit 1
}

# ── Run ───────────────────────────────────────────────────────────────────────
# TODO (Codex): Wire up the execution
#
# Requirements:
#   1. Call the appropriate _build_*_headless_cmd to get CMD array
#   2. Run the command, capturing combined stdout+stderr
#   3. If OUTPUT_FILE is set: tee output to both stdout AND output file
#      (so the caller sees it AND it's persisted)
#      Use: "${CMD[@]}" 2>&1 | tee "$OUTPUT_FILE"
#   4. Propagate the exit code of the tool (not tee):
#      Use PIPESTATUS[0] after the pipe, or set -o pipefail (already set)
#   5. Print a final line to stderr: "run-headless: exit $EXIT_CODE"
#      (so callers can distinguish tool output from the wrapper message)
#
# Current placeholder: just show what would run
echo "[run-headless] TOOL=$TOOL WORKDIR=$WORKDIR SPEC_FILE=$SPEC_FILE" >&2
echo "[run-headless] Not yet implemented — TODO for Codex" >&2
exit 1
