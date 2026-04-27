#!/usr/bin/env bash
# tests/run.sh – Main test runner.
#
# Usage:
#   bash tests/run.sh              # run all tests
#   bash tests/run.sh build        # only build + binary checks
#   bash tests/run.sh startup      # only container startup checks
#   bash tests/run.sh unit         # only in-container unit tests (session manager etc.)
#   bash tests/run.sh concurrent      # only concurrent write safety
#   bash tests/run.sh orchestration   # only task-manager unit tests
#   bash tests/run.sh cli          # only host-side bin/code tests
#
# The script builds the Docker image (if needed), starts a test container,
# runs all tests, then tears everything down. Exit code is 0 iff all pass.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FILTER="${1:-all}"

IMAGE="claud-dev:latest"
TEST_CONTAINER="claud-dev-test-unit"
TEST_DATA="$REPO_DIR/tests/data-unit"

if docker compose version >/dev/null 2>&1; then
  COMPOSE_CMD=(docker compose)
elif command -v docker-compose >/dev/null 2>&1; then
  COMPOSE_CMD=(docker-compose)
else
  echo "ERROR: neither 'docker compose' nor 'docker-compose' found" >&2
  exit 1
fi

# ── Counters (aggregated across test files) ───────────────────────────────────

TOTAL_PASS=0
TOTAL_FAIL=0
TOTAL_SKIP=0

_tally() {
  # Parse summary line from a test file's output and add to totals.
  local output="$1"
  local pass fail skip
  pass="$(echo "$output" | grep -oP '\d+(?= passed)'  || echo 0)"
  fail="$(echo "$output" | grep -oP '\d+(?= failed)'  || echo 0)"
  skip="$(echo "$output" | grep -oP '\d+(?= skipped)' || echo 0)"
  TOTAL_PASS=$((TOTAL_PASS + pass))
  TOTAL_FAIL=$((TOTAL_FAIL + fail))
  TOTAL_SKIP=$((TOTAL_SKIP + skip))
}

_run_host_test() {
  local file="$1"
  echo ""
  echo "▶ Running $file"
  local out
  out="$(bash "$file" 2>&1)" && RC=0 || RC=$?
  echo "$out"
  _tally "$out"
  return $RC
}

# ── Container helpers ─────────────────────────────────────────────────────────

_start_test_container() {
  rm -rf "$TEST_DATA"
  mkdir -p "$TEST_DATA/claude" "$TEST_DATA/codex" "$TEST_DATA/npm-global" "$TEST_DATA/pip-user"
  printf '{ "version": 1, "sessions": [] }\n' > "$TEST_DATA/sessions.json"

  docker run -d \
    --name "$TEST_CONTAINER" \
    -e HOST_UID="$(id -u)" \
    -e HOST_GID="$(id -g)" \
    -e HOST_HOME="$HOME" \
    -v "$TEST_DATA/claude:/home/dev/.claude" \
    -v "$TEST_DATA/codex:/home/dev/.codex" \
    -v "$TEST_DATA/npm-global:/home/dev/.npm-global" \
    -v "$TEST_DATA/pip-user:/home/dev/.local" \
    -v "$TEST_DATA:/data" \
    "$IMAGE" \
    bash -c "sleep 300" >/dev/null

  # Copy helpers into container so inside tests can source them
  docker exec "$TEST_CONTAINER" mkdir -p /tmp/test-helpers
  docker cp "$REPO_DIR/tests/helpers.sh" "$TEST_CONTAINER":/tmp/test-helpers/helpers.sh
  sleep 1
}

_stop_test_container() {
  docker rm -f "$TEST_CONTAINER" >/dev/null 2>&1 || true
  rm -rf "$TEST_DATA"
}

_run_inside_test() {
  local file="$1"
  echo ""
  echo "▶ Running (inside container) $file"
  local script_name
  script_name="$(basename "$file")"
  docker cp "$file" "$TEST_CONTAINER":/tmp/"$script_name"
  local out
  out="$(docker exec "$TEST_CONTAINER" bash /tmp/"$script_name" 2>&1)" && RC=0 || RC=$?
  echo "$out"
  _tally "$out"
  return $RC
}

_ensure_fresh_image() {
  "${COMPOSE_CMD[@]}" -f "$REPO_DIR/docker-compose.yml" build >/dev/null
}

# ── Prerequisite check ────────────────────────────────────────────────────────

echo "══════════════════════════════════════════════════════"
echo "  claud-dev test suite"
echo "══════════════════════════════════════════════════════"

if ! command -v docker >/dev/null 2>&1; then
  echo "ERROR: docker not found" >&2
  exit 1
fi
if ! command -v jq >/dev/null 2>&1; then
  echo "ERROR: jq not found on host (needed by helpers)" >&2
  exit 1
fi

OVERALL_RC=0

# ── Build tests ───────────────────────────────────────────────────────────────

if [[ "$FILTER" == "all" || "$FILTER" == "build" ]]; then
  _run_host_test "$REPO_DIR/tests/test-docker-build.sh" || OVERALL_RC=1
fi

# ── CLI tests (host-side, no container needed) ────────────────────────────────

if [[ "$FILTER" == "all" || "$FILTER" == "cli" ]]; then
  _run_host_test "$REPO_DIR/tests/test-code-cli.sh" || OVERALL_RC=1
fi

if [[ "$FILTER" == "all" || "$FILTER" == "unit" ]]; then
  _run_host_test "$REPO_DIR/tests/test-session-naming.sh" || OVERALL_RC=1
fi

# ── Container startup tests ───────────────────────────────────────────────────

if [[ "$FILTER" == "all" || "$FILTER" == "startup" ]]; then
  _run_host_test "$REPO_DIR/tests/test-container-startup.sh" || OVERALL_RC=1
fi

# ── In-container unit tests ───────────────────────────────────────────────────

if [[ "$FILTER" == "all" || "$FILTER" == "unit" || "$FILTER" == "concurrent" || "$FILTER" == "orchestration" ]]; then
  echo ""
  echo "▶ Starting test container..."
  _ensure_fresh_image
  _stop_test_container   # clean up any leftover
  _start_test_container
  trap _stop_test_container EXIT

  if [[ "$FILTER" == "all" || "$FILTER" == "unit" ]]; then
    _run_inside_test "$REPO_DIR/tests/inside/test-session-manager.sh" || OVERALL_RC=1
  fi

  if [[ "$FILTER" == "all" || "$FILTER" == "concurrent" ]]; then
    _run_inside_test "$REPO_DIR/tests/inside/test-concurrent.sh" || OVERALL_RC=1
  fi

  if [[ "$FILTER" == "all" || "$FILTER" == "orchestration" ]]; then
    _run_inside_test "$REPO_DIR/tests/inside/test-task-manager.sh" || OVERALL_RC=1
  fi

  _stop_test_container
  trap - EXIT
fi

# ── Final summary ─────────────────────────────────────────────────────────────

echo ""
echo "══════════════════════════════════════════════════════"
echo "  TOTAL: $TOTAL_PASS passed  $TOTAL_FAIL failed  $TOTAL_SKIP skipped"
echo "══════════════════════════════════════════════════════"

exit $OVERALL_RC
