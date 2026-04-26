#!/usr/bin/env bash
# sync-data.sh – Push or pull the data/ private repo.
#
# Usage (from repo root):
#   ./scripts/sync-data.sh pull    # pull latest from remote
#   ./scripts/sync-data.sh push    # commit + push current state
#   ./scripts/sync-data.sh status  # show git status of data/
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
DATA_DIR="$REPO_DIR/data"

if [[ ! -d "$DATA_DIR/.git" ]]; then
  echo "data/ is not a git repo. Run install.sh first or:" >&2
  echo "  cd $DATA_DIR && git init && git remote add origin <url>" >&2
  exit 1
fi

CMD="${1:-status}"

case "$CMD" in
  pull)
    echo "Pulling data/..."
    git -C "$DATA_DIR" pull --ff-only
    ;;
  push)
    echo "Pushing data/..."
    git -C "$DATA_DIR" add .
    if git -C "$DATA_DIR" diff --cached --quiet; then
      echo "Nothing to commit in data/"
    else
      git -C "$DATA_DIR" commit -m "sync: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    fi
    git -C "$DATA_DIR" push
    ;;
  status)
    git -C "$DATA_DIR" status --short
    ;;
  *)
    echo "Usage: sync-data.sh <pull|push|status>" >&2
    exit 1
    ;;
esac
