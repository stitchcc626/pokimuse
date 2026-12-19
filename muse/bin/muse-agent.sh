#!/usr/bin/env bash
# Start the nanoMuse Python agent and bundled Web UI (upstream: nanomuse serve).
# Usage: muse-agent.sh [serve|web|chat|run|channels|token|url|doctor] [args...]
# Default: serve on 127.0.0.1:8788 with auth enabled; access token stays in
# <agent-data>/server_token and is redacted from captured logs.
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_common.sh"

cmd="${1:-serve}"
[ "$#" -gt 0 ] && shift

agent_url() {
  local host="$MUSE_AGENT_HOST"
  case "$host" in 0.0.0.0|::|'') host=127.0.0.1 ;; esac
  printf 'http://%s:%s/' "$host" "$MUSE_AGENT_PORT"
}

case "$cmd" in
  serve|web)
    [ "$#" -eq 0 ] || die "serve takes no extra arguments; configure via MUSE_AGENT_HOST / MUSE_AGENT_PORT / MUSE_CONFIG"
    validate_port "$MUSE_AGENT_PORT"
    local_no_auth="${MUSE_NO_AUTH:-0}"
    require_loopback_or_auth "$MUSE_AGENT_HOST" "$local_no_auth" MUSE_ALLOW_NON_LOOPBACK "agent"
    umask 077
    muse_bootstrap_venv
    muse_python_env
    mkdir -p "$NANOMUSE_DATA_DIR" "$NANOMUSE_WORKSPACE"
    say "starting agent + Web UI at $(agent_url) (bind $MUSE_AGENT_HOST:$MUSE_AGENT_PORT, auth=$([ "$local_no_auth" = "1" ] && echo off || echo on))"
    muse_redact_stream
    if [ "$local_no_auth" = "1" ]; then
      exec "$MUSE_VENV/bin/python" -m nanomuse serve --host "$MUSE_AGENT_HOST" --port "$MUSE_AGENT_PORT" --no-qr --no-auth
    else
      exec "$MUSE_VENV/bin/python" -m nanomuse serve --host "$MUSE_AGENT_HOST" --port "$MUSE_AGENT_PORT" --no-qr
    fi
    ;;
  token)
    data_dir="${MUSE_AGENT_DATA_DIR:-$(muse_agent_data_dir)}"
    token_file="$data_dir/server_token"
    if [ ! -f "$token_file" ]; then
      die "no token file at $token_file (start muse-agent.sh serve with auth enabled first)"
    fi
    cat "$token_file"
    ;;
  url)
    agent_url
    printf '\n'
    ;;
  chat|run|doctor)
    muse_bootstrap_venv
    muse_python_env
    mkdir -p "$NANOMUSE_DATA_DIR" "$NANOMUSE_WORKSPACE"
    exec "$MUSE_VENV/bin/python" -m nanomuse "$cmd" "$@"
    ;;
  channels)
    muse_bootstrap_venv
    muse_python_env
    mkdir -p "$NANOMUSE_DATA_DIR" "$NANOMUSE_WORKSPACE"
    exec "$MUSE_VENV/bin/python" -m nanomuse channels "$@"
    ;;
  -h|--help|help)
    cat <<'EOF'
muse-agent.sh — nanoMuse Python agent + bundled Web UI (WSL/Linux)
  serve (default) | web   start FastAPI agent and Web UI on http://127.0.0.1:8788
  token                   print the agent access token from <agent-data>/server_token
  url                     print the Web UI base URL (without token)
  chat | run | doctor     delegate to the upstream nanomuse CLI
  channels <args>         delegate to nanomuse channels (status/pending/approve/...)

Environment:
  MUSE_AGENT_HOST         default 127.0.0.1 (external hosts require MUSE_ALLOW_NON_LOOPBACK=1 + auth)
  MUSE_AGENT_PORT         default 8788
  MUSE_CONFIG             config.toml path (default muse/config/muse.example.toml)
  MUSE_RUNTIME_DIR        runtime dir for data/logs (default muse/.runtime)
  MUSE_NO_AUTH=1          disable bearer auth on 127.0.0.1 only
EOF
    ;;
  *)
    die "unknown command: $cmd (try --help)"
    ;;
esac
