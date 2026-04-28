#!/usr/bin/env bash
# entrypoint.sh – Container startup script (runs as root, drops to 'dev' user)
#
# Responsibilities:
#   1. Remap the 'dev' user's UID/GID to match the host user
#   2. Fix ownership of mounted volumes
#   3. Initialise sessions.json if it doesn't exist yet
#   4. Ensure Claude Code skips permission prompts (we're already in Docker)
#   5. Drop privileges with gosu and exec the requested command
set -euo pipefail

# shellcheck source=lib.sh
source /scripts/lib.sh

export LANG="${LANG:-de_DE.UTF-8}"
export LC_ALL="${LC_ALL:-de_DE.UTF-8}"
DEV_HOME="$(getent passwd dev | cut -d: -f6)"
DEV_CLAUDE_DIR="${DEV_HOME}/.claude"
DEV_CODEX_DIR="${DEV_HOME}/.codex"
DEV_NPM_GLOBAL_DIR="${DEV_HOME}/.npm-global"
DEV_LOCAL_DIR="${DEV_HOME}/.local"

# ── 1. Dynamic user remapping ─────────────────────────────────────────────────
# 'dev' is created at image-build time with a placeholder UID/GID.
# At runtime we remap it to match whoever started the container on the host,
# so that files written to bind-mounted volumes are owned by the right user.
HOST_UID="${HOST_UID:-1001}"
HOST_GID="${HOST_GID:-1001}"

current_uid="$(id -u dev)"
current_gid="$(id -g dev)"

if [[ "$current_gid" != "$HOST_GID" ]]; then
  groupmod_args=(-g "$HOST_GID")
  existing_group="$(getent group "$HOST_GID" | cut -d: -f1 || true)"
  if [[ -n "$existing_group" && "$existing_group" != "dev" ]]; then
    groupmod_args=(--non-unique "${groupmod_args[@]}")
  fi
  groupmod "${groupmod_args[@]}" dev
fi

if [[ "$current_uid" != "$HOST_UID" ]]; then
  usermod_args=(-u "$HOST_UID")
  existing_user="$(getent passwd "$HOST_UID" | cut -d: -f1 || true)"
  if [[ -n "$existing_user" && "$existing_user" != "dev" ]]; then
    usermod_args=(--non-unique "${usermod_args[@]}")
  fi
  usermod "${usermod_args[@]}" dev
fi

# ── 2. Fix ownership of volumes ───────────────────────────────────────────────
# Docker creates bind-mount target directories as root; chown them to dev.
mkdir -p "$DEV_CLAUDE_DIR" "$DEV_CODEX_DIR" "$DEV_NPM_GLOBAL_DIR" "$DEV_LOCAL_DIR" /data
chown -R dev:dev "$DEV_CLAUDE_DIR"
chown -R dev:dev "$DEV_CODEX_DIR"
chown -R dev:dev "$DEV_NPM_GLOBAL_DIR"
chown -R dev:dev "$DEV_LOCAL_DIR"
chown -R dev:dev /data
chown dev:dev "$DEV_HOME" /workspace
# NOTE: Do NOT chown HOST_HOME recursively — that would touch the user's real home!

# ── 3. Initialise sessions.json ───────────────────────────────────────────────
if [[ ! -s /data/sessions.json ]]; then
  sessions_json_skeleton | atomic_write_file /data/sessions.json
fi
# Validate sessions.json schema; reset to empty skeleton if corrupt or invalid
if ! sessions_json_file_valid /data/sessions.json; then
  echo "entrypoint: sessions.json was invalid — resetting." >&2
  sessions_json_skeleton | atomic_write_file /data/sessions.json
fi
chown dev:dev /data/sessions.json

# ── 4. npm prefix for dev user ───────────────────────────────────────────────
gosu dev npm config set prefix "$DEV_NPM_GLOBAL_DIR" >/dev/null 2>&1 || true

# ── 5. Claude Code — disable permission prompts ───────────────────────────────
# Inside Docker the container IS the isolation boundary. Constant permission
# prompts are unnecessary friction. We ensure dangerouslySkipPermissions is set
# every startup because data/claude/ is a bind-mount that persists across
# machines — a new machine might get an empty directory.
CLAUDE_SETTINGS="${DEV_CLAUDE_DIR}/settings.json"
mkdir -p "$(dirname "$CLAUDE_SETTINGS")"

if [[ ! -f "$CLAUDE_SETTINGS" ]]; then
  # First run: create minimal settings file
  printf '{"dangerouslySkipPermissions":true}\n' | atomic_write_file "$CLAUDE_SETTINGS"
else
  # File exists — check if the flag is already set to avoid unnecessary writes
  if ! jq -e '.dangerouslySkipPermissions == true' "$CLAUDE_SETTINGS" >/dev/null 2>&1; then
    # Flag missing OR file is corrupt JSON. Merge with jq; fall back to reset on
    # parse error. Using a temp file so the write is atomic even if jq fails.
    if jq '. + {"dangerouslySkipPermissions":true}' "$CLAUDE_SETTINGS" 2>/dev/null | atomic_write_file "$CLAUDE_SETTINGS"; then
      :
    else
      # Corrupt JSON — replace with minimal valid settings
      printf '{"dangerouslySkipPermissions":true}\n' | atomic_write_file "$CLAUDE_SETTINGS"
    fi
  fi
fi
chown dev:dev "$CLAUDE_SETTINGS"

# ── 6. Drop privileges and exec ───────────────────────────────────────────────
# Files created by 'dev' in the mounted host-home directory will be owned by
# HOST_UID:HOST_GID on the host — matching whoever ran install.sh on this machine.
exec gosu dev "$@"
