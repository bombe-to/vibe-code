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
  yq -r "${query}[]?" "$file"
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

# ── JSON file helpers (require jq) ────────────────────────────────────────────

json_file_valid() {
  local path="$1"
  jq '.' "$path" >/dev/null 2>&1
}

sessions_json_file_valid() {
  local path="$1"
  jq -e '.version == 1 and (.sessions | type == "array")' "$path" >/dev/null 2>&1
}

sessions_json_skeleton() {
  printf '{ "version": 1, "sessions": [] }\n'
}

atomic_write_file() {
  # Usage: printf 'content' | atomic_write_file /path/to/file
  # Writes stdin to a temp file in the target directory, then atomically renames
  # it into place. Keeping the temp file in the same directory ensures mv is a
  # rename on the same filesystem.
  local target="$1"
  local target_dir tmp

  target_dir="$(dirname "$target")"
  mkdir -p "$target_dir"
  tmp="$(mktemp "${target}.XXXXXX")"
  trap 'rm -f "$tmp"' RETURN
  cat > "$tmp"
  chmod 600 "$tmp"
  chown dev:dev "$tmp" 2>/dev/null || true
  mv "$tmp" "$target"
  trap - RETURN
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
