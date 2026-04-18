#!/usr/bin/env bash
# entrypoint.sh – Container startup script (runs as root, drops to 'dev' user)
#
# Responsibilities:
#   1. Remap the 'dev' user's UID/GID to match the host user
#   2. Fix ownership of mounted volumes
#   3. Initialise sessions.json if it doesn't exist yet
#   4. Drop privileges with gosu and exec the requested command
set -euo pipefail

# ── 1. Dynamic user remapping ─────────────────────────────────────────────────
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
# Volumes are created by Docker as root; chown them to the remapped dev user.
mkdir -p /home/dev/.claude /home/dev/.codex /home/dev/.npm-global /home/dev/.local /data

chown -R dev:dev /home/dev/.claude
chown -R dev:dev /home/dev/.codex
chown -R dev:dev /home/dev/.npm-global
chown -R dev:dev /home/dev/.local
chown dev:dev /home/dev /workspace /data
if [[ -f /data/sessions.json ]]; then
  chown dev:dev /data/sessions.json
fi
# NOTE: Do NOT chown HOST_HOME recursively - that would be the user's real home!

# ── 3. Initialise sessions.json ───────────────────────────────────────────────
if [[ ! -s /data/sessions.json ]]; then
  printf '{ "version": 1, "sessions": [] }\n' > /data/sessions.json
fi

if ! python3 -m json.tool /data/sessions.json >/dev/null 2>&1; then
  printf '{ "version": 1, "sessions": [] }\n' > /data/sessions.json
fi
chown dev:dev /data/sessions.json

# ── 4. npm prefix for dev user ───────────────────────────────────────────────
gosu dev npm config set prefix /home/dev/.npm-global >/dev/null 2>&1 || true

# ── 5. Claude Code — disable permission prompts ───────────────────────────────
# Inside Docker everything is already isolated, so constant permission prompts
# would be a pain. We write dangerouslySkipPermissions into settings.json once;
# subsequent runs read it from the persisted ~/.claude volume and keep it.
CLAUDE_SETTINGS="/home/dev/.claude/settings.json"
if [[ ! -f "$CLAUDE_SETTINGS" ]]; then
  mkdir -p "$(dirname "$CLAUDE_SETTINGS")"
  printf '{"dangerouslySkipPermissions":true}\n' > "$CLAUDE_SETTINGS"
  chown dev:dev "$CLAUDE_SETTINGS"
elif ! python3 -c "import json,sys; d=json.load(open('$CLAUDE_SETTINGS')); assert d.get('dangerouslySkipPermissions')" 2>/dev/null; then
  # File exists but flag is missing OR file is corrupt JSON.
  # Always use try/except so a corrupt file falls back to {} instead of crashing
  # the entrypoint (which runs with set -e and would exit on a json.load failure).
  python3 - "$CLAUDE_SETTINGS" <<'PY'
import json, sys
path = sys.argv[1]
try:
    with open(path, "r") as f:
        data = json.load(f)
except (json.JSONDecodeError, OSError):
    data = {}
data["dangerouslySkipPermissions"] = True
with open(path, "w") as f:
    json.dump(data, f, indent=2)
PY
  chown dev:dev "$CLAUDE_SETTINGS"
fi

# ── 6. Drop privileges and exec ───────────────────────────────────────────────
# Files created by 'dev' in the mounted host-home directory will be owned by
# HOST_UID:HOST_GID on the host — matching whoever ran install.sh on this machine.
exec gosu dev "$@"
