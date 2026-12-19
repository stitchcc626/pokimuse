#!/usr/bin/env bash
# Entry point for the device hub: relay (server side, WS /v1/hub) and runtime client.
# The Python runtime joins the hub automatically when signed in to the relay; there is
# no separate upstream hub daemon.
# Usage: muse-hub.sh [client|relay|check|probe|url]
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_common.sh"
bin_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cmd="${1:-check}"
[ "$#" -gt 0 ] && shift

case "$cmd" in
  relay|serve)
    exec bash "$bin_dir/muse-relay.sh" serve
    ;;
  client|start)
    exec bash "$bin_dir/muse-agent.sh" serve
    ;;
  url)
    ws_url="$(printf '%s' "$MUSE_RELAY_URL" | sed 's#^http#ws#')"
    printf '%s/v1/hub (%s/v1/hub)\n' "$MUSE_RELAY_URL" "$ws_url"
    ;;
  check)
    muse_bootstrap_venv
    muse_python_env
    "$MUSE_VENV/bin/python" - <<'PY'
import importlib
# Import order matters upstream: server pulls in hub.service through service wiring.
import nanomuse.server  # noqa: F401
import nanomuse.hub.client as client
import nanomuse.hub.service as service
import nanomuse_cloud.hub as relay_hub
print("hub modules ok:")
print("  runtime client:", client.__file__)
print("  runtime service:", service.__file__)
print("  relay hub:", relay_hub.__file__)
print("  relay endpoint: WS /v1/hub")
try:
    import websockets  # noqa: F401
    print("  websockets client: available")
except ImportError as exc:
    print("  websockets client: missing", exc)
PY
    ;;
  probe)
    muse_bootstrap_venv
    muse_python_env
    exec "$MUSE_VENV/bin/python" "$MUSE_DIR/integration/muse_probe.py" --relay-url "$MUSE_RELAY_URL" --skip-agent --skip-static "$@"
    ;;
  -h|--help|help)
    cat <<'EOF'
muse-hub.sh — device hub entry
  check (default)   verify hub Python modules and relay WS /v1/hub path
  relay             start relay that hosts WS /v1/hub (delegates to muse-relay.sh)
  client            start runtime that joins the hub (delegates to muse-agent.sh serve)
  probe             live check: relay /healthz, /app/ and invalid-key hub rejection
  url               print the hub WebSocket URL
EOF
    ;;
  *)
    die "unknown command: $cmd (try --help)"
    ;;
esac
