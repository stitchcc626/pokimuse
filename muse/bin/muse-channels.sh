#!/usr/bin/env bash
# Entry point for chat channels (Feishu, DingTalk, WeCom, Telegram).
# No real bot credentials are needed for check/status; vendor SDKs are optional extras.
# Usage: muse-channels.sh [check|status|pending|approve <code>|deny <code>|test <name>|login ...]
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_common.sh"
cmd="${1:-check}"
[ "$#" -gt 0 ] && shift

case "$cmd" in
  check)
    muse_bootstrap_venv
    muse_python_env
    mkdir -p "$NANOMUSE_DATA_DIR" "$NANOMUSE_WORKSPACE"
    "$MUSE_VENV/bin/python" - <<'PY'
import importlib
import importlib.util
from pathlib import Path
from nanomuse.channels.manager import CHANNEL_TYPES

import nanomuse.channels as pkg
print("channels package:", Path(pkg.__file__).resolve())
ok = True
for cls in CHANNEL_TYPES:
    name = cls.name
    mod = importlib.import_module(f"nanomuse.channels.{name}")
    sdk = getattr(cls, "sdk_module", "") or ""
    have = bool(importlib.util.find_spec(sdk)) if sdk else True
    print(f"  {name}: module={Path(mod.__file__).resolve()} sdk={sdk or '(none)'} installed={have}")
    if not Path(mod.__file__).is_file():
        ok = False
print("channels-ok" if ok else "channels-failed")
raise SystemExit(0 if ok else 1)
PY
    ;;
  status|pending|approve|deny|login|test)
    muse_bootstrap_venv
    muse_python_env
    mkdir -p "$NANOMUSE_DATA_DIR" "$NANOMUSE_WORKSPACE"
    exec "$MUSE_VENV/bin/python" -m nanomuse channels "$cmd" "$@"
    ;;
  -h|--help|help)
    cat <<'EOF'
muse-channels.sh — chat channel entry (wraps nanomuse channels)
  check (default)          import the four channel modules and report optional SDK presence
  status                   connection status (JSON via: status --json)
  pending | approve <code> | deny <code> | test <name> | login feishu

Configure with [channels.<name>] in your MUSE_CONFIG file (see muse/config/channels.example.toml).
Setup details: third_party/nanoMuse/docs/channels.md
EOF
    ;;
  *)
    die "unknown command: $cmd (try --help)"
    ;;
esac
