#!/usr/bin/env bash
# Entry point for the bundled nanoMuse Web UI (served by the Python agent).
# Usage: muse-web.sh [serve|url|probe]
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_common.sh"
bin_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cmd="${1:-serve}"
[ "$#" -gt 0 ] && shift

case "$cmd" in
  serve|web|start)
    exec bash "$bin_dir/muse-agent.sh" serve
    ;;
  url)
    exec bash "$bin_dir/muse-agent.sh" url
    ;;
  probe)
    muse_bootstrap_venv
    muse_python_env
    agent_url="http://127.0.0.1:$MUSE_AGENT_PORT/"
    data_dir="$(muse_agent_data_dir)"
    args=(--agent-url "$agent_url" --skip-relay --skip-hub)
    [ -f "$data_dir/server_token" ] && args+=(--agent-token-file "$data_dir/server_token")
    exec "$MUSE_VENV/bin/python" "$MUSE_DIR/integration/muse_probe.py" "${args[@]}" "$@"
    ;;
  -h|--help|help)
    cat <<'EOF'
muse-web.sh — bundled nanoMuse Web UI (React SPA from nanomuse/server/static)
  serve (default)   start the Python agent that serves the Web UI on 127.0.0.1:8788
  url               print the Web UI base URL (no token)
  probe             check /api/health, auth, index.html and /assets/* of a running server
EOF
    ;;
  *)
    die "unknown command: $cmd (try --help)"
    ;;
esac
