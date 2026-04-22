#!/usr/bin/env bash
# helpers.sh – Minimal test framework sourced by all test files.
# Provides assert functions and a summary printer.

_T_PASS=0
_T_FAIL=0
_T_SKIP=0
_T_SECTION=""

# ── Output helpers ────────────────────────────────────────────────────────────

section() {
  _T_SECTION="$1"
  echo ""
  echo "── $1 ──"
}

pass() {
  echo "  ✓ $1"
  ((_T_PASS++)) || true
}

fail() {
  echo "  ✗ $1"
  [[ -n "${2:-}" ]] && echo "    → $2"
  ((_T_FAIL++)) || true
}

skip() {
  echo "  - $1 (skipped)"
  ((_T_SKIP++)) || true
}

# ── Assert helpers ────────────────────────────────────────────────────────────

# assert_ok "description" command [args...]
assert_ok() {
  local desc="$1"; shift
  local out
  if out="$("$@" 2>&1)"; then
    pass "$desc"
  else
    fail "$desc" "command failed: $*"$'\n'"    output: $out"
  fi
}

# assert_fail "description" command [args...]
assert_fail() {
  local desc="$1"; shift
  if ! "$@" >/dev/null 2>&1; then
    pass "$desc"
  else
    fail "$desc" "expected non-zero exit but got 0: $*"
  fi
}

# assert_eq "description" expected actual
assert_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    pass "$desc"
  else
    fail "$desc" "expected '$expected', got '$actual'"
  fi
}

# assert_ne "description" unexpected actual
assert_ne() {
  local desc="$1" unexpected="$2" actual="$3"
  if [[ "$unexpected" != "$actual" ]]; then
    pass "$desc"
  else
    fail "$desc" "expected anything except '$unexpected'"
  fi
}

# assert_contains "description" haystack needle
assert_contains() {
  local desc="$1" haystack="$2" needle="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    pass "$desc"
  else
    fail "$desc" "expected output to contain '$needle'"$'\n'"    actual: $haystack"
  fi
}

# assert_json_valid "description" file_path
assert_json_valid() {
  local desc="$1" file="$2"
  if jq '.' "$file" >/dev/null 2>&1; then
    pass "$desc"
  else
    fail "$desc" "invalid or missing JSON at $file"
  fi
}

# assert_json_eq "description" file jq_filter expected_value
assert_json_eq() {
  local desc="$1" file="$2" filter="$3" expected="$4"
  local actual
  actual="$(jq -r "$filter" "$file" 2>/dev/null || echo "__jq_error__")"
  assert_eq "$desc" "$expected" "$actual"
}

# ── Summary ───────────────────────────────────────────────────────────────────

summary() {
  local label="${1:-}"
  echo ""
  echo "══════════════════════════════"
  [[ -n "$label" ]] && echo "  $label"
  echo "  $_T_PASS passed  $_T_FAIL failed  $_T_SKIP skipped"
  echo "══════════════════════════════"
  [[ "$_T_FAIL" -eq 0 ]]
}
