#!/usr/bin/env bash
# test-code-cli.sh – Test the host-side bin/code wrapper's argument parsing,
# error handling, and guard clauses. These tests do NOT require a running
# container (they only trigger early-exit paths).
# Runs on the HOST.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$REPO_DIR/tests/helpers.sh"

CODE="$REPO_DIR/bin/code"
REAL_ENV="$REPO_DIR/.env"
TMP_ENV="$REPO_DIR/.env.test-backup"

# ── Helpers ───────────────────────────────────────────────────────────────────

_hide_env() {
  [[ -f "$REAL_ENV" ]] && mv "$REAL_ENV" "$TMP_ENV"
  return 0
}
_restore_env() {
  [[ -f "$TMP_ENV" ]] && mv "$TMP_ENV" "$REAL_ENV"
  return 0
}
trap _restore_env EXIT

# ── Guard: no .env file ───────────────────────────────────────────────────────

section "bin/code: missing .env guard"

_hide_env
OUT="$("$CODE" ls 2>&1 || true)"
_restore_env

assert_contains "no .env shows helpful message"   "$OUT" "install.sh"
assert_contains "no .env mentions .env file"       "$OUT" ".env"

# ── Help / no args ────────────────────────────────────────────────────────────

section "bin/code: help and usage"

# These don't need a container — they exit before _ensure_running
OUT="$("$CODE" help 2>&1 || true)"
assert_contains "help shows 'code claude'"  "$OUT" "code claude"
assert_contains "help shows 'code ls'"     "$OUT" "code ls"
assert_contains "help shows 'code rm'"     "$OUT" "code rm"

OUT="$("$CODE" --help 2>&1 || true)"
assert_contains "--help works as alias" "$OUT" "code claude"

OUT="$("$CODE" -h 2>&1 || true)"
assert_contains "-h works as alias" "$OUT" "code claude"

OUT="$("$CODE" 2>&1 || true)"
assert_contains "no args shows usage" "$OUT" "code claude"

# ── Unknown command ───────────────────────────────────────────────────────────

section "bin/code: unknown command"

RC=0; "$CODE" foobar 2>/dev/null || RC=$?
assert_eq  "unknown command exits non-zero" "1" "$RC"
OUT="$("$CODE" foobar 2>&1 || true)"
assert_contains "unknown command shows error" "$OUT" "Unknown command"

# ── ls filter validation ──────────────────────────────────────────────────────

section "bin/code: ls filter validation"

# 'code ls badfilter' should fail before trying to connect to the container
RC=0; "$CODE" ls badfilter 2>/dev/null || RC=$?
assert_ne "ls with invalid filter exits non-zero" "0" "$RC"
OUT="$("$CODE" ls badfilter 2>&1 || true)"
assert_contains "ls invalid filter shows error" "$OUT" "claude"

# ── rm without argument ───────────────────────────────────────────────────────

section "bin/code: rm without argument"

RC=0; "$CODE" rm 2>/dev/null || RC=$?
assert_ne "rm without arg exits non-zero" "0" "$RC"

# ── --useApi / --useAbo flags on non-claude ───────────────────────────────────

section "bin/code: --useApi only valid for claude"

RC=0; "$CODE" codex --useApi 2>/dev/null || RC=$?
assert_ne "--useApi on codex exits non-zero" "0" "$RC"
OUT="$("$CODE" codex --useApi 2>&1 || true)"
assert_contains "--useApi on codex shows clear error" "$OUT" "claude"

summary "bin/code CLI (host-side)"
