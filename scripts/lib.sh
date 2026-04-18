#!/usr/bin/env bash
# lib.sh – Shared helper functions sourced by all container scripts.
# Do NOT execute directly.

# ── Command utilities ─────────────────────────────────────────────────────────

command_exists() {
  command -v "$1" >/dev/null 2>&1
}

require_command() {
  local cmd="$1"
  if ! command_exists "$cmd"; then
    echo "Required command not found: $cmd" >&2
    return 1
  fi
}

# ── YAML config helpers (require yq) ─────────────────────────────────────────

config_string() {
  local file="$1"
  local query="$2"
  local fallback="$3"
  require_command yq || return 1
  yq -r "$query // \"$fallback\"" "$file"
}

config_bool() {
  local file="$1"
  local query="$2"
  local fallback="$3"
  require_command yq || return 1
  yq -r "$query // $fallback" "$file"
}

config_list() {
  local file="$1"
  local query="$2"
  require_command yq || return 1
  yq -r "$query[]?" "$file"
}

# ── JSON field extraction (require jq) ───────────────────────────────────────
# Usage: json_field <json_string> <jq_filter> [fallback]
# Prints the field value, or the fallback string if the field is null/missing.
json_field() {
  local json="$1"
  local filter="$2"
  local fallback="${3:-}"
  jq -r "$filter // \"$fallback\"" <<< "$json" 2>/dev/null || echo "$fallback"
}

# ── Timestamps ────────────────────────────────────────────────────────────────
# ISO 8601 UTC timestamp at seconds precision, e.g. 2026-04-18T10:30:00Z
now_iso() {
  date -u +"%Y-%m-%dT%H:%M:%SZ"
}

# ── UUID generation ───────────────────────────────────────────────────────────
# Uses the kernel random source (always available on Linux) with uuidgen as
# fallback, and a timestamp+PID as last resort.
gen_uuid() {
  cat /proc/sys/kernel/random/uuid 2>/dev/null \
    || uuidgen 2>/dev/null \
    || printf '%s-%s' "$(date +%s)" "$$"
}
