#!/usr/bin/env bash
# Shared helpers for muse/bin/*.sh. Runs under WSL/Linux bash.
# Security: binds loopback by default; loads Python only from a repo-local venv
# created from the root-owned system interpreter and a pinned requirements lock.
set -euo pipefail

_muse_bin_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MUSE_ROOT="$(cd "$_muse_bin_dir/../.." && pwd)"
MUSE_DIR="$MUSE_ROOT/muse"
MUSE_UPSTREAM="${MUSE_UPSTREAM:-$MUSE_ROOT/third_party/nanoMuse}"
MUSE_RUNTIME="${MUSE_RUNTIME_DIR:-$MUSE_DIR/.runtime}"
MUSE_VENV="${MUSE_VENV_DIR:-$MUSE_DIR/.venv}"
MUSE_LOCK="$MUSE_DIR/config/requirements.lock.txt"
MUSE_DEFAULT_CONFIG="$MUSE_DIR/config/muse.example.toml"

# Default ports: relay 8787 (also /v1/hub and /app console), agent + Web UI 8788.
MUSE_RELAY_HOST="${MUSE_RELAY_HOST:-127.0.0.1}"
MUSE_RELAY_PORT="${MUSE_RELAY_PORT:-8787}"
MUSE_AGENT_HOST="${MUSE_AGENT_HOST:-127.0.0.1}"
MUSE_AGENT_PORT="${MUSE_AGENT_PORT:-8788}"
MUSE_RELAY_URL="${MUSE_RELAY_URL:-http://127.0.0.1:${MUSE_RELAY_PORT}}"

die() { printf 'muse: %s\n' "$*" >&2; exit 2; }
say() { printf '[muse] %s\n' "$*" >&2; }

is_loopback_host() {
  case "${1:-}" in
    127.0.0.1|localhost|::1) return 0 ;;
    *) return 1 ;;
  esac
}

validate_port() {
  local port="${1:-}"
  case "$port" in
    ''|*[!0-9]*) die "invalid port: $port" ;;
  esac
  if [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then
    die "port out of range: $port"
  fi
}

# External binding is opt-in and never allowed with authentication disabled.
require_safe_bind() {
  local host="$1" service="$2" allow_env="$3"
  if ! is_loopback_host "$host"; then
    if [ "${!allow_env:-0}" != "1" ]; then
      die "$service: refusing to bind $host (default is 127.0.0.1). Set $allow_env=1 only after reading docs/merge/MUSE_INTEGRATION.md and enabling token authentication."
    fi
  fi
}

require_loopback_or_auth() {
  local host="$1" no_auth="$2" allow_env="$3" service="$4"
  require_safe_bind "$host" "$service" "$allow_env"
  if ! is_loopback_host "$host" && [ "$no_auth" = "1" ]; then
    die "$service: --no-auth / MUSE_NO_AUTH=1 is allowed only on 127.0.0.1 (host is $host)"
  fi
}

# Create/refresh muse/.venv from the root-owned system Python and the pinned lock.
muse_bootstrap_venv() {
  local base_py="${MUSE_BASE_PYTHON:-/usr/bin/python3}"
  if [ ! -x "$MUSE_VENV/bin/python" ]; then
    [ -x "$base_py" ] || die "base Python not found: $base_py (WSL: /usr/bin/python3, 3.11-3.12)"
    local owner mode tailmode
    owner="$(stat -Lc '%u' "$base_py")"
    mode="$(stat -Lc '%a' "$base_py")"
    tailmode="${mode: -2}"
    [ "$owner" = "0" ] || die "base Python $base_py must be root-owned, not from a user-writable directory"
    case "$tailmode" in
      *[2367]*) die "base Python $base_py is group/world-writable ($mode); refusing" ;;
    esac
    "$base_py" -c 'import sys; raise SystemExit(0 if (3,11) <= sys.version_info[:2] <= (3,12) else 1)' \
      || die "base Python $base_py must be Python 3.11 or 3.12 (locked for this runtime)"
    say "creating repo-local venv at muse/.venv"
    "$base_py" -m venv "$MUSE_VENV"
  fi

  local want marker
  want="$(sha256sum "$MUSE_LOCK" | awk '{print $1}')"
  marker="$MUSE_VENV/.muse-requirements.sha256"
  if [ ! -f "$marker" ] || [ "$(cat "$marker" 2>/dev/null || true)" != "$want" ]; then
    say "installing locked Python requirements (muse/config/requirements.lock.txt)"
    "$MUSE_VENV/bin/python" -m pip install --disable-pip-version-check --no-input --quiet -r "$MUSE_LOCK"
    printf '%s\n' "$want" > "$marker"
  fi
}

# Environment shared by the Python agent, relay and helper commands.
muse_python_env() {
  export PYTHONPATH="$MUSE_UPSTREAM:$MUSE_UPSTREAM/cloud"
  export PYTHONDONTWRITEBYTECODE=1
  export PYTHONNOUSERSITE=1
  export PYTHONUNBUFFERED=1
  export NANOMUSE_DATA_DIR="${MUSE_AGENT_DATA_DIR:-$MUSE_RUNTIME/agent-data}"
  export NANOMUSE_WORKSPACE="${MUSE_AGENT_WORKSPACE:-$MUSE_RUNTIME/workspace}"
  export NANOMUSE_CONFIG="${MUSE_CONFIG:-$MUSE_DEFAULT_CONFIG}"
  export NANOMUSE_CLOUD_BASE_URL="${NANOMUSE_CLOUD_BASE_URL:-$MUSE_RELAY_URL}"
  export NANOMUSE_NO_UPDATE_CHECK=1
}

# Keep access tokens out of captured logs/stdout. Tokens live only in
# <agent-data>/server_token (mode 0600), never in this repository.
muse_redact_stream() {
  exec > >(sed -u -E 's/(#?token=)[A-Za-z0-9._~-]+/\1[redacted]/g; s/(Authorization: Bearer )[A-Za-z0-9._~-]+/\1[redacted]/g')
  exec 2>&1
}

muse_agent_data_dir() { printf '%s' "${MUSE_AGENT_DATA_DIR:-$MUSE_RUNTIME/agent-data}"; }
