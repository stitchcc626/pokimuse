#!/usr/bin/env bash
# One-click local stack: relay (8787) + Python agent/Web UI (8788).
# Usage: muse-up.sh [start|stop|restart|status|logs]
# All services bind 127.0.0.1 by default. Logs are stored under muse/.runtime/logs
# with access tokens redacted; the token itself stays in agent-data/server_token (0600).
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_common.sh"
bin_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cmd="${1:-start}"
[ "$#" -gt 0 ] && shift

LOG_DIR="$MUSE_RUNTIME/logs"
PID_DIR="$MUSE_RUNTIME/pids"
RELAY_PID="$PID_DIR/relay.pid"
AGENT_PID="$PID_DIR/agent.pid"
RELAY_LOG="$LOG_DIR/relay.log"
AGENT_LOG="$LOG_DIR/agent.log"

pid_alive() { [ -f "$1" ] && kill -0 "$(cat "$1" 2>/dev/null)" 2>/dev/null; }

stop_service() {
  local pidfile="$1" pid
  if pid_alive "$pidfile"; then
    pid="$(cat "$pidfile")"
    if grep -qa 'nanomuse' "/proc/$pid/cmdline" 2>/dev/null || true; then
      kill "$pid" 2>/dev/null || true
    fi
    for _ in $(seq 1 40); do
      pid_alive "$pidfile" || break
      sleep 0.25
    done
    if pid_alive "$pidfile"; then kill -9 "$pid" 2>/dev/null || true; fi
  fi
  rm -f "$pidfile"
}

wait_url() {
  local url="$1" pidfile="${2:-}" tries="${3:-120}"
  for _ in $(seq 1 "$tries"); do
    if curl --noproxy '*' -fsS -o /dev/null --max-time 2 "$url" 2>/dev/null; then return 0; fi
    if [ -n "$pidfile" ] && ! pid_alive "$pidfile"; then return 1; fi
    sleep 0.5
  done
  return 1
}

start_stack() {
  validate_port "$MUSE_RELAY_PORT"
  validate_port "$MUSE_AGENT_PORT"
  local no_auth="${MUSE_NO_AUTH:-0}"
  require_safe_bind "$MUSE_RELAY_HOST" "relay" MUSE_ALLOW_NON_LOOPBACK
  require_loopback_or_auth "$MUSE_AGENT_HOST" "$no_auth" MUSE_ALLOW_NON_LOOPBACK "agent"
  umask 077
  muse_bootstrap_venv
  muse_python_env
  mkdir -p "$LOG_DIR" "$PID_DIR" "$NANOMUSE_DATA_DIR" "$NANOMUSE_WORKSPACE"
  local relay_db="${CLOUD_DB:-$MUSE_RUNTIME/relay-data/cloud.db}"
  [ "$relay_db" = ":memory:" ] || mkdir -p "$(dirname "$relay_db")"

  if pid_alive "$RELAY_PID"; then
    say "relay already running (pid $(cat "$RELAY_PID"))"
  else
    if curl --noproxy '*' -fsS -o /dev/null --max-time 1 "http://127.0.0.1:$MUSE_RELAY_PORT/healthz" 2>/dev/null; then
      die "port $MUSE_RELAY_PORT is already serving /healthz; stop that process or set MUSE_RELAY_PORT"
    fi
    say "starting relay on $MUSE_RELAY_HOST:$MUSE_RELAY_PORT (log: $RELAY_LOG)"
    nohup bash "$bin_dir/muse-relay.sh" serve >>"$RELAY_LOG" 2>&1 &
    echo $! >"$RELAY_PID"
    if ! wait_url "http://127.0.0.1:$MUSE_RELAY_PORT/healthz" "$RELAY_PID" 80; then
      say "relay failed to become healthy; last log lines:"
      tail -n 20 "$RELAY_LOG" >&2 || true
      stop_service "$RELAY_PID"
      exit 1
    fi
  fi

  if pid_alive "$AGENT_PID"; then
    say "agent already running (pid $(cat "$AGENT_PID"))"
  else
    if curl --noproxy '*' -fsS -o /dev/null --max-time 1 "http://127.0.0.1:$MUSE_AGENT_PORT/api/health" 2>/dev/null; then
      die "port $MUSE_AGENT_PORT already serves /api/health; stop that process or set MUSE_AGENT_PORT"
    fi
    say "starting agent + Web UI on $MUSE_AGENT_HOST:$MUSE_AGENT_PORT (log: $AGENT_LOG)"
    nohup bash "$bin_dir/muse-agent.sh" serve >>"$AGENT_LOG" 2>&1 &
    echo $! >"$AGENT_PID"
    if ! wait_url "http://127.0.0.1:$MUSE_AGENT_PORT/api/health" "$AGENT_PID" 100; then
      say "agent failed to become healthy; last log lines:"
      tail -n 30 "$AGENT_LOG" >&2 || true
      stop_service "$AGENT_PID"
      exit 1
    fi
  fi

  say "Muse stack ready"
  ws_url="$(printf '%s' "$MUSE_RELAY_URL" | sed 's#^http#ws#')"
  printf '  Relay + hub + console : %s/  (hub %s/v1/hub, console %s/app/)\n' "$MUSE_RELAY_URL" "$ws_url" "$MUSE_RELAY_URL"
  printf '  Agent API             : http://127.0.0.1:%s/api/health\n' "$MUSE_AGENT_PORT"
  printf '  Web UI                : http://127.0.0.1:%s/\n' "$MUSE_AGENT_PORT"
  printf '  Agent token           : bash muse/bin/muse-agent.sh token  (not written to logs)\n'
  printf '  Logs                  : %s , %s\n' "$RELAY_LOG" "$AGENT_LOG"
}

case "$cmd" in
  start) start_stack ;;
  stop)
    stop_service "$AGENT_PID"
    stop_service "$RELAY_PID"
    say "stopped"
    ;;
  restart)
    stop_service "$AGENT_PID"; stop_service "$RELAY_PID"; start_stack
    ;;
  status)
    for pair in "relay:$RELAY_PID:http://127.0.0.1:$MUSE_RELAY_PORT/healthz" "agent:$AGENT_PID:http://127.0.0.1:$MUSE_AGENT_PORT/api/health"; do
      name="${pair%%:*}"; rest="${pair#*:}"; pidfile="${rest%%:*}"; url="${rest#*:}"
      if pid_alive "$pidfile"; then
        if curl --noproxy '*' -fsS -o /dev/null --max-time 2 "$url" 2>/dev/null; then
          printf '%s: running (pid %s, healthy)\n' "$name" "$(cat "$pidfile")"
        else
          printf '%s: running (pid %s, not healthy yet)\n' "$name" "$(cat "$pidfile")"
        fi
      else
        printf '%s: stopped\n' "$name"
      fi
    done
    ;;
  logs)
    tail -n 60 "$RELAY_LOG" "$AGENT_LOG" 2>/dev/null || true
    ;;
  -h|--help|help)
    cat <<'EOF'
muse-up.sh — one-click local Muse stack
  start (default)   start relay + agent/Web UI in the background (127.0.0.1:8787 / :8788)
  stop | restart    stop or restart both services
  status            show pid and health without printing tokens
  logs              tail relay/agent logs from muse/.runtime/logs (tokens redacted)
EOF
    ;;
  *)
    die "unknown command: $cmd (try --help)"
    ;;
esac
