#!/usr/bin/env bash
# Run the offline Muse smoke tests under WSL (no real accounts, keys, or network egress).
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_common.sh"
muse_bootstrap_venv
muse_python_env
exec "$MUSE_VENV/bin/python" -m pytest -q -p no:cacheprovider "$MUSE_DIR/tests" "$@"
