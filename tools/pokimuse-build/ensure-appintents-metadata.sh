#!/usr/bin/env bash
# Write and verify Metadata.appintents for one built bundle with x86sim's App Intents processor.
#
# x86sim 0.15.0's appintentsmetadataprocessor refuses literal `table:` arguments and a provider's
# `shortcutTileColor`; the App Intent declarations in Poki/Entry and Shared/PokiEntry.swift avoid
# both forms (the table is read through a runtime property). This step runs the processor on the
# target's .swiftconstvalues after the build and fails unless Metadata.appintents contains
# extract.actionsdata and version.json with the expected actions / App Shortcuts.
#
# Usage: ensure-appintents-metadata.sh <bundle-dir> <objects-dir> [module-name]
# Env: POKIMUSE_X86SIM (x86sim binary), POKIMUSE_IOS_SDK (iPhoneOS SDK root), POKIMUSE_XCODE_VERSION
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HELPER="$ROOT/tools/pokimuse-build/appintents_metadata.py"

bundle="${1:?bundle dir}"
objects="${2:?objects dir}"
module="${3:-}"

[ -d "$bundle" ] || { echo "App Intents: bundle not found: $bundle" >&2; exit 1; }
[ -f "$bundle/Info.plist" ] || { echo "App Intents: Info.plist not found in $bundle" >&2; exit 1; }
[ -d "$objects" ] || { echo "App Intents: objects dir not found: $objects" >&2; exit 1; }

info() {
  python3 - "$bundle/Info.plist" "$1" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as handle:
    print(plistlib.load(handle).get(sys.argv[2], "") or "")
PY
}

exe="$(info CFBundleExecutable)"
bundle_id="$(info CFBundleIdentifier)"
if [ -z "$module" ]; then module="$exe"; fi
[ -n "$exe" ] && [ -n "$bundle_id" ] && [ -n "$module" ] || { echo "App Intents: incomplete Info.plist in $bundle" >&2; exit 1; }
[ -f "$bundle/$exe" ] || { echo "App Intents: executable $bundle/$exe not found" >&2; exit 1; }

x86sim_bin() {
  local candidate
  if [ -n "${POKIMUSE_X86SIM:-}" ] && [ -x "$POKIMUSE_X86SIM" ]; then
    printf '%s\n' "$POKIMUSE_X86SIM"; return 0
  fi
  candidate="$(command -v x86sim 2>/dev/null || true)"
  if [ -n "$candidate" ] && [ -x "$candidate" ]; then
    printf '%s\n' "$candidate"; return 0
  fi
  for candidate in \
    "$HOME/.local/share/x86sim/tools/launcher/target/release/x86sim" \
    "$HOME/.local/share/x86sim/app/0.15.0/tools/launcher/target/release/x86sim"; do
    if [ -x "$candidate" ]; then printf '%s\n' "$candidate"; return 0; fi
  done
  return 1
}

X86SIM="$(x86sim_bin)" || { echo "App Intents: x86sim binary not found (set POKIMUSE_X86SIM)" >&2; exit 1; }

sdk="${POKIMUSE_IOS_SDK:-}"
if [ -z "$sdk" ] && command -v xcrun >/dev/null 2>&1; then
  sdk="$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null | head -1 || true)"
fi
if [ -z "$sdk" ]; then
  for candidate in \
    "$HOME/.swiftpm/swift-sdks/darwin.artifactbundle/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk" \
    "$HOME/.swiftpm/swift-sdks/darwin.artifactbundle/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS27.3.sdk"; do
    if [ -d "$candidate" ]; then sdk="$candidate"; break; fi
  done
fi

OUT="$ROOT/build/pokimuse-intents"
mkdir -p "$OUT"
list="$OUT/$module.SwiftConstValuesFileList"
python3 "$HELPER" list "$objects" "$list"

args=(tool appintentsmetadataprocessor --module-name "$module" --bundle-identifier "$bundle_id"
  --output "$bundle" --swift-const-vals-list "$list" --binary-file "$bundle/$exe" --platform-family iOS)
if [ -n "${POKIMUSE_XCODE_VERSION:-}" ]; then args+=(--xcode-version "$POKIMUSE_XCODE_VERSION"); fi
if [ -n "$sdk" ]; then args+=(--sdk-root "$sdk"); fi

log="$OUT/$module.processor.log"
if ! "$X86SIM" "${args[@]}" > "$log" 2>&1; then
  echo "App Intents: appintentsmetadataprocessor failed for $module:" >&2
  cat "$log" >&2
  exit 1
fi
cat "$log"
python3 "$HELPER" verify "$bundle" "$module"
echo "App Intents: verified $bundle/Metadata.appintents"
