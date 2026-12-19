#!/usr/bin/env bash
# Start the nanoMuse Cloud relay (upstream: python -m nanomuse_cloud serve).
# Also serves the device hub at WS /v1/hub and the web console at /app.
# Default: 127.0.0.1:8787, SQLite under muse/.runtime/relay-data, sign-in codes in the log.
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_common.sh"

cmd="${1:-serve}"
[ "$#" -gt 0 ] && shift

case "$cmd" in
  serve)
    [ "$#" -eq 0 ] || die "relay serve takes no extra arguments; configure via MUSE_RELAY_HOST / MUSE_RELAY_PORT / environment"
    validate_port "$MUSE_RELAY_PORT"
    require_safe_bind "$MUSE_RELAY_HOST" "relay" MUSE_ALLOW_NON_LOOPBACK
    if ! is_loopback_host "$MUSE_RELAY_HOST"; then
      [ -n "${CLOUD_SECRET:-}" ] || die "external relay bind requires CLOUD_SECRET (random 32-byte hex secret, kept out of the repo)"
      [ -n "${CLOUD_ADMIN_TOKEN:-}" ] || die "external relay bind requires CLOUD_ADMIN_TOKEN (admin token auth)"
    fi
    umask 077
    muse_bootstrap_venv
    muse_python_env
    export CLOUD_DB="${CLOUD_DB:-$MUSE_RUNTIME/relay-data/cloud.db}"
    if [ "$CLOUD_DB" != ":memory:" ]; then
      mkdir -p "$(dirname "$CLOUD_DB")"
    fi
    if [ -z "${PUBLIC_BASE:-}" ]; then
      if is_loopback_host "$MUSE_RELAY_HOST"; then
        export PUBLIC_BASE="http://127.0.0.1:$MUSE_RELAY_PORT"
      else
        export PUBLIC_BASE="http://$MUSE_RELAY_HOST:$MUSE_RELAY_PORT"
      fi
    fi
    # Local default: no outbound vendor calls; codes are written to the relay log only.
    export CODE_SENDER="${CODE_SENDER:-log}"
    export HUB_ENABLED="${HUB_ENABLED:-1}"
    export GITHUB_COLLECT="${GITHUB_COLLECT:-0}"
    export RECORD_TURNS="${RECORD_TURNS:-0}"
    export CLOUD_ADMIN_TOKEN="${CLOUD_ADMIN_TOKEN:-}"
    say "starting relay on $MUSE_RELAY_HOST:$MUSE_RELAY_PORT (db=$CLOUD_DB, hub=ws/v1/hub, console=/app)"
    muse_redact_stream
    exec "$MUSE_VENV/bin/python" -m nanomuse_cloud serve --host "$MUSE_RELAY_HOST" --port "$MUSE_RELAY_PORT" --log-level "${MUSE_RELAY_LOG_LEVEL:-info}"
    ;;
  url)
    printf 'http://127.0.0.1:%s/\n' "$MUSE_RELAY_PORT"
    ;;
  -h|--help|help)
    cat <<'EOF'
muse-relay.sh — nanoMuse Cloud relay + device hub + web console (WSL/Linux)
  serve (default)   start FastAPI relay on http://127.0.0.1:8787
  url               print the local relay base URL

Environment:
  MUSE_RELAY_HOST / MUSE_RELAY_PORT   default 127.0.0.1 / 8787
  CLOUD_DB                            default muse/.runtime/relay-data/cloud.db
  PUBLIC_BASE                         default http://127.0.0.1:<port>
  CODE_SENDER=log                     local sign-in codes go to the relay log only
  HUB_ENABLED=1                       device hub WS /v1/hub enabled
  GITHUB_COLLECT=0, RECORD_TURNS=0    no outbound GitHub polling, no turn recording
  External bind (MUSE_ALLOW_NON_LOOPBACK=1) also requires CLOUD_SECRET and CLOUD_ADMIN_TOKEN.
EOF
    ;;
  *)
    die "unknown command: $cmd (try --help)"
    ;;
esac
