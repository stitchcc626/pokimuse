#!/usr/bin/env bash
# Entry point for the nanoMuse Desktop shell: upstream DSH bundle (harness/dsh-nanomuse)
# and Electron shell (harness/desktop). Nothing here installs dependencies implicitly.
# Usage: muse-desktop.sh [check|install-deps|build-dsh|prepare|start]
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_common.sh"
cmd="${1:-check}"
[ "$#" -gt 0 ] && shift

DSH_DIR="$MUSE_UPSTREAM/harness/dsh-nanomuse"
DESKTOP_DIR="$MUSE_UPSTREAM/harness/desktop"

require_node() {
  command -v node >/dev/null 2>&1 || die "node not found on PATH (Node.js >= 22 required for Desktop/DSH)"
  local v major
  v="$(node --version)"
  major="${v#v}"
  major="${major%%.*}"
  [ "$major" -ge 22 ] 2>/dev/null || die "Node.js >= 22 required, found $v"
  command -v npm >/dev/null 2>&1 || die "npm not found on PATH"
}

case "$cmd" in
  check)
    [ -f "$DSH_DIR/package.json" ] || die "missing $DSH_DIR/package.json"
    [ -f "$DESKTOP_DIR/package.json" ] || die "missing $DESKTOP_DIR/package.json"
    [ -f "$DSH_DIR/build.mjs" ] || die "missing $DSH_DIR/build.mjs"
    [ -f "$DESKTOP_DIR/src/main.ts" ] || die "missing $DESKTOP_DIR/src/main.ts"
    /usr/bin/python3 - "$DSH_DIR/package.json" "$DESKTOP_DIR/package.json" <<'PY'
import json, sys
for path in sys.argv[1:]:
    with open(path, encoding="utf-8") as fh:
        data = json.load(fh)
    print(f"manifest ok: {path} ({data.get('name')} {data.get('version')})")
PY
    if ! command -v node >/dev/null 2>&1; then
      echo "desktop: node missing (Node.js >= 22 needed; upstream desktop shell not started)" >&2
      exit 1
    fi
    require_node
    node --check "$DSH_DIR/build.mjs"
    for f in "$DESKTOP_DIR"/scripts/*.mjs; do node --check "$f"; done
    echo "desktop-check-ok (node $(node --version)); dependencies are not installed by this check"
    ;;
  install-deps)
    require_node
    command -v pnpm >/dev/null 2>&1 || die "pnpm not found on PATH (upstream dsh-nanomuse uses pnpm)"
    (cd "$DSH_DIR" && pnpm install)
    (cd "$DESKTOP_DIR" && npm ci)
    ;;
  build-dsh)
    require_node
    [ -d "$DSH_DIR/node_modules" ] || die "missing $DSH_DIR/node_modules; run: muse-desktop.sh install-deps"
    (cd "$DSH_DIR" && node build.mjs)
    ;;
  prepare)
    require_node
    [ -f "$DSH_DIR/lib/index.js" ] || die "missing $DSH_DIR/lib/index.js; run: muse-desktop.sh build-dsh"
    (cd "$DESKTOP_DIR" && node scripts/prepare-dsh.mjs)
    ;;
  start)
    require_node
    [ -d "$DESKTOP_DIR/node_modules" ] || die "missing $DESKTOP_DIR/node_modules; run: muse-desktop.sh install-deps"
    if [ -z "${NANOMUSE_CLOUD_URL:-}" ] && [ -n "${MUSE_RELAY_URL:-}" ]; then
      export NANOMUSE_CLOUD_URL="$MUSE_RELAY_URL"
    fi
    export NANOMUSE_CLOUD_URL="${NANOMUSE_CLOUD_URL:-$MUSE_RELAY_URL}"
    say "starting Electron/DSH desktop (relay=${NANOMUSE_CLOUD_URL})"
    cd "$DESKTOP_DIR" && exec npm start
    ;;
  -h|--help|help)
    cat <<'EOF'
muse-desktop.sh — Electron/DSH desktop shell (upstream harness/desktop + harness/dsh-nanomuse)
  check (default)   validate manifests/source and node --check upstream .mjs files
  install-deps      pnpm install (dsh-nanomuse) + npm ci (desktop); explicit network install
  build-dsh         node build.mjs in harness/dsh-nanomuse (produces lib/)
  prepare           stage the DSH bundle into harness/desktop/dsh
  start             run npm start in harness/desktop (tsc + electron), pointing at MUSE_RELAY_URL
See docs/merge/MUSE_INTEGRATION.md for the Windows PowerShell wrapper (muse-desktop.ps1).
EOF
    ;;
  *)
    die "unknown command: $cmd (try --help)"
    ;;
esac
