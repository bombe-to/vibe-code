#!/usr/bin/env bash
# install.sh – One-time setup script, run once per machine after git clone.
#
# What it does:
#   1. Creates .env from .env.example if it doesn't exist
#   2. Writes HOST_UID, HOST_GID, HOST_HOME into .env for this machine
#   3. Clones DATA_REPO_URL into data/ if set in .env, else creates empty structure
#   4. Adds <repo>/bin to the user's PATH (via ~/.bashrc or ~/.zshrc)
#   5. Makes all scripts executable
#   6. Optionally builds the Docker image immediately
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
ENV_FILE="$REPO_DIR/.env"
DATA_DIR="$REPO_DIR/data"
CONFIG_DIR="$REPO_DIR/config"
CONFIG_FILE="$CONFIG_DIR/settings.yml"

replace_env_value() {
  local key="$1"
  local value="$2"

  if grep -q "^${key}=" "$ENV_FILE"; then
    sed -i "s|^${key}=.*|${key}=${value}|" "$ENV_FILE"
  else
    printf '%s=%s\n' "$key" "$value" >> "$ENV_FILE"
  fi
}

detect_shell_rc() {
  local shell_name
  shell_name="$(basename "${SHELL:-bash}")"
  case "$shell_name" in
    zsh) printf '%s\n' "$HOME/.zshrc" ;;
    *) printf '%s\n' "$HOME/.bashrc" ;;
  esac
}

if docker compose version >/dev/null 2>&1; then
  COMPOSE_CMD=(docker compose)
elif command -v docker-compose >/dev/null 2>&1; then
  COMPOSE_CMD=(docker-compose)
else
  echo "Neither 'docker compose' nor 'docker-compose' is available." >&2
  exit 1
fi

# ── 1. Create .env ────────────────────────────────────────────────────────────
if [[ ! -f "$ENV_FILE" ]]; then
  cp "$REPO_DIR/.env.example" "$ENV_FILE"
  echo "Created $ENV_FILE from .env.example"
fi
mkdir -p "$CONFIG_DIR"
if [[ ! -f "$CONFIG_FILE" ]]; then
  cat > "$CONFIG_FILE" <<'EOF'
version: 1

defaults:
  claude:
    auth_mode: abo
    disable_permissions: true
    common_args: []
    abo_args: []
    api_args: []

  codex:
    disable_sandbox: true
    sandbox_mode: workspace-write
    approval_policy: on-request
    common_args: []
EOF
  echo "Created $CONFIG_FILE"
fi
echo "You can add API keys and API endpoints to $ENV_FILE later."
echo "You can change wrapper settings like sandbox and Claude auth mode in $CONFIG_FILE later."

# ── 2. Write machine-specific values into .env ────────────────────────────────
HOST_UID="$(id -u)"
HOST_GID="$(id -g)"
HOST_HOME="$HOME"

replace_env_value "HOST_UID" "$HOST_UID"
replace_env_value "HOST_GID" "$HOST_GID"
replace_env_value "HOST_HOME" "$HOST_HOME"
echo "Wrote HOST_UID=$HOST_UID, HOST_GID=$HOST_GID, HOST_HOME=$HOST_HOME to $ENV_FILE"

# ── 3. Set up data/ (clone private repo or create empty structure) ────────────
DATA_REPO_URL=""
if [[ -f "$ENV_FILE" ]]; then
  DATA_REPO_URL="$(grep -E '^DATA_REPO_URL=' "$ENV_FILE" | cut -d= -f2- | tr -d '"' | tr -d "'")"
fi

if [[ -n "$DATA_REPO_URL" ]]; then
  if [[ -d "$DATA_DIR/.git" ]]; then
    echo "data/ already a git repo — pulling latest..."
    git -C "$DATA_DIR" pull --ff-only
  elif [[ -z "$(ls -A "$DATA_DIR" 2>/dev/null | grep -v '\.gitkeep')" ]]; then
    echo "Cloning data repo from $DATA_REPO_URL..."
    # Clone into a temp dir, then move contents so existing .gitkeep is replaced
    tmp="$(mktemp -d)"
    git clone "$DATA_REPO_URL" "$tmp/data"
    cp -a "$tmp/data/." "$DATA_DIR/"
    rm -rf "$tmp"
    echo "Cloned data repo into data/"
  else
    echo "WARNING: data/ has content but no .git — skipping clone. Manually run:"
    echo "  git -C $DATA_DIR init && git -C $DATA_DIR remote add origin $DATA_REPO_URL && git -C $DATA_DIR pull"
  fi
fi

mkdir -p "$DATA_DIR/claude" "$DATA_DIR/codex" "$DATA_DIR/npm-global" "$DATA_DIR/pip-user" "$DATA_DIR/tasks"
if [[ ! -f "$DATA_DIR/sessions.json" ]]; then
  printf '{ "version": 1, "sessions": [] }\n' > "$DATA_DIR/sessions.json"
fi
if ! chown -R "$HOST_UID:$HOST_GID" "$DATA_DIR" 2>/dev/null; then
  sudo chown -R "$HOST_UID:$HOST_GID" "$DATA_DIR"
fi


# ── 4. Add bin/ to PATH ───────────────────────────────────────────────────────
RC_FILE="$(detect_shell_rc)"
PATH_LINE="export PATH=\"$REPO_DIR/bin:\$PATH\""
touch "$RC_FILE"
if ! grep -Fqx "$PATH_LINE" "$RC_FILE"; then
  printf '\n%s\n' "$PATH_LINE" >> "$RC_FILE"
  echo "Added $REPO_DIR/bin to PATH in $RC_FILE — restart your shell or run: source $RC_FILE"
fi

# ── 5. Make scripts executable ───────────────────────────────────────────────
chmod +x "$REPO_DIR/bin/code"
chmod +x "$REPO_DIR"/scripts/*.sh

# ── 6. Optional: build Docker image ──────────────────────────────────────────
read -r -p "Build Docker image now? [Y/n]: " BUILD_NOW
BUILD_NOW="${BUILD_NOW:-Y}"
if [[ "$BUILD_NOW" =~ ^[Yy]$ ]]; then
  "${COMPOSE_CMD[@]}" -f "$REPO_DIR/docker-compose.yml" --env-file "$ENV_FILE" build
fi

echo "Run 'code claude' to start your first session"
