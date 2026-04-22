#!/usr/bin/env bash
# test-docker-build.sh – Verify the Docker image builds and contains all
# required binaries and files.
# Runs on the HOST (not inside the container).
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$REPO_DIR/tests/helpers.sh"

IMAGE="claud-dev:latest"

if docker compose version >/dev/null 2>&1; then
  COMPOSE_CMD=(docker compose)
elif command -v docker-compose >/dev/null 2>&1; then
  COMPOSE_CMD=(docker-compose)
else
  echo "Neither 'docker compose' nor 'docker-compose' is available." >&2
  exit 1
fi

# ── Build ─────────────────────────────────────────────────────────────────────

section "Docker image build"

assert_ok "docker-compose build succeeds" \
  "${COMPOSE_CMD[@]}" -f "$REPO_DIR/docker-compose.yml" build --no-cache

# ── Required binaries ─────────────────────────────────────────────────────────

section "Required binaries exist in image"

_img_has() {
  docker run --rm "$IMAGE" which "$1" >/dev/null 2>&1
}

for bin in claude codex jq yq sqlite3 flock gosu git curl wget node npm python3; do
  if _img_has "$bin"; then
    pass "$bin is present"
  else
    fail "$bin is missing"
  fi
done

# ── Required scripts ──────────────────────────────────────────────────────────

section "Scripts are present and executable"

for script in /scripts/lib.sh /scripts/entrypoint.sh /scripts/run-tool.sh /scripts/session-manager.sh; do
  if docker run --rm "$IMAGE" test -x "$script" 2>/dev/null; then
    pass "$script is executable"
  else
    fail "$script missing or not executable"
  fi
done

# ── CLAUDE.md ─────────────────────────────────────────────────────────────────

section "Static files"

assert_ok "CLAUDE.md exists in image" \
  docker run --rm "$IMAGE" test -f /home/dev/CLAUDE.md

# ── Node tools version check ──────────────────────────────────────────────────

section "Tool versions"

CLAUDE_VER="$(docker run --rm "$IMAGE" claude --version 2>&1 || true)"
assert_ne "claude --version returns something" "" "$CLAUDE_VER"

CODEX_VER="$(docker run --rm "$IMAGE" codex --version 2>&1 || true)"
assert_ne "codex --version returns something" "" "$CODEX_VER"

summary "Docker build"
