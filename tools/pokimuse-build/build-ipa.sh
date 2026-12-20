#!/usr/bin/env bash
# Build PokiMuse's unsigned arm64 IPA in the local WSL/Linux simbox environment.
# Linux loose ends are handled here: Pillow-less asset generation, XcodeGen, the C fallback
# for Codex Voice, and packaging. A real libpoki_launcher.a is used when present.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
VERSION="${POKIMUSE_VERSION:-$(tr -d '[:space:]' < native/ios-app/VERSION)}"
CHANNEL="${POKIMUSE_CHANNEL:-alpha}"
OUT_DIR="${POKIMUSE_OUT_DIR:-$ROOT/dist}"
BUILD_ROOT="$ROOT/build"
# xcodebuild resolves a relative -derivedDataPath against the project directory, so keep the
# same absolute location used by the incremental staging cache on this machine.
DERIVED="$ROOT/native/ios-app/build/pokimuse-external"
mkdir -p "$BUILD_ROOT" "$OUT_DIR"

# Xcode 27.x substitute + Swift Build (sweetpad) + the x86sim tools.
export PATH="/usr/lib/llvm-18/bin:${HOME}/.swiftpm/swift-sdks/darwin.artifactbundle/Developer/Platforms/iPhoneOS.platform/Developer/usr/bin:${HOME}/.local/share/x86sim-dev/swift/usr/bin:${HOME}/.local/bin:${HOME}/.local/share/x86sim-dev/bin:/usr/local/bin:${PATH}"

# 1. XcodeGen (Linux build first when not on PATH).
if command -v xcodegen >/dev/null 2>&1; then
  XG="$(command -v xcodegen)"
elif [ -x "$HOME/projects/XcodeGen/.build/out/Products/Release-linux-x86_64/xcodegen" ]; then
  XG="$HOME/projects/XcodeGen/.build/out/Products/Release-linux-x86_64/xcodegen"
else
  echo "xcodegen not found. Install it or set it on PATH." >&2; exit 2
fi

# 2. Assets (new pokimuse brand, never Poki's protected bear art).
# Always regenerate so a replaced source icon (pokimuse-icon-1024.png) is never masked by stale
# generated assets left in the build tree.
if python3 -c 'import PIL' >/dev/null 2>&1; then
  python3 tools/pokimuse-build/make-assets-linux.py
else
  python3 tools/pokimuse-build/make-assets-fallback.py
fi
sha256sum tools/pokimuse-build/pokimuse-icon-1024.png native/ios-app/Poki/Assets.xcassets/AppIcon.appiconset/Icon-1024.png

# 3. Project (external edition: no Network Extension; free Apple ID / 全能签 friendly).
rm -rf native/ios-app/PokiExternal.xcodeproj
"$XG" generate --spec native/ios-app/project-external.yml

# 4. Static libraries. Build the two small C fallbacks only when their real library is absent.
CLANG="${POKIMUSE_CLANG:-$HOME/ios-shim/bin/clang}"
AR="${POKIMUSE_AR:-/usr/lib/llvm-18/bin/llvm-ar}"
VOICE_LIB="build/codex-voice/aarch64-apple-ios/target/aarch64-apple-ios/release/libpoki_codex_voice.a"
mkdir -p "$(dirname "$VOICE_LIB")"
VOICE_KIND="fallback"
if [ ! -f "$VOICE_LIB" ]; then
  "$CLANG" -c tools/pokimuse-build/stubs/poki_codex_voice_stub.c -o "$BUILD_ROOT/codex_voice_stub.o"
  "$AR" --format=darwin rcs "$VOICE_LIB" "$BUILD_ROOT/codex_voice_stub.o"
  echo "note: using Codex Voice fallback (subscription voice backend unavailable)."
elif [ "$(stat -c %s "$VOICE_LIB")" -gt 1000000 ]; then
  VOICE_KIND="real"
fi
LAUNCHER_LIB="native/launcher/target/aarch64-apple-ios/release/libpoki_launcher.a"
# The fallback is written to the path the Xcode project links (-lpoki_launcher), so an existing
# file is not proof of a real build: the archive member name decides, and the C fallback is
# rebuilt on every run so stub source or header changes always take effect.
launcher_is_real() {
  [ -f "$LAUNCHER_LIB" ] || return 1
  local members
  members="$("$AR" -t "$LAUNCHER_LIB" 2>/dev/null || true)"
  [ -n "$members" ] && ! grep -qx 'launcher_stub.o' <<< "$members"
}
if launcher_is_real; then
  LAUNCHER_KIND="real"
else
  LAUNCHER_KIND="fallback"
  mkdir -p "$(dirname "$LAUNCHER_LIB")"
  rm -f "$LAUNCHER_LIB"
  "$CLANG" -c tools/pokimuse-build/stubs/poki_launcher_stub.c -Inative/launcher/include -o "$BUILD_ROOT/launcher_stub.o"
  "$AR" --format=darwin rcs "$LAUNCHER_LIB" "$BUILD_ROOT/launcher_stub.o"
  echo "note: using PokiLauncher fallback; automation/signing that needs the Rust library is unavailable."
fi

# 5. Release build for arm64 iOS, unsigned.
echo "building PokiMuse $VERSION ($CHANNEL), launcher=$LAUNCHER_KIND ..."
XCODEBUILD_LOG="$BUILD_ROOT/pokimuse-xcodebuild.log"
run_xcodebuild() {
  xcodebuild build -project native/ios-app/PokiExternal.xcodeproj -scheme Poki -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$DERIVED" -jobs 6 \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= DEVELOPMENT_TEAM= \
    ARCHS=arm64 MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="${POKIMUSE_BUILD_NUMBER:-11}" \
    SWIFT_COMPILATION_MODE=incremental -skipPackagePluginValidation -skipMacroValidation \
    > "$1" 2>&1
}
# swiftc can emit one type into two files' const-values (an extension file that references a type
# declared elsewhere). Swift Build's metadata step refuses duplicates, x86sim then retries with
# LM_SKIP_METADATA_EXTRACTION=YES. Prune duplicates before building, and rebuild if a compile
# re-emitted one, so the recorded pokimuse-xcodebuild.log is a pass that extracted metadata.
prune_intents_constvalues() {
  local dir
  for dir in "$DERIVED"/Build/Intermediates.noindex/PokiExternal.build/Release-iphoneos/*.build/Objects-normal/arm64; do
    [ -d "$dir" ] || continue
    python3 tools/pokimuse-build/appintents_metadata.py prune "$dir"
  done
}
prune_intents_constvalues
attempt=1
while :; do
  set +e
  run_xcodebuild "$XCODEBUILD_LOG"
  RC=$?
  set -e
  [ $RC -eq 0 ] || break
  grep -q 'LM_SKIP_METADATA_EXTRACTION' "$XCODEBUILD_LOG" || break
  [ $attempt -lt 3 ] || break
  echo "note: xcodebuild skipped App Intents metadata (pass $attempt); pruning duplicate const-values and rebuilding ..."
  cp "$XCODEBUILD_LOG" "$BUILD_ROOT/pokimuse-xcodebuild.skip-pass-$attempt.log"
  prune_intents_constvalues
  attempt=$((attempt+1))
done
if [ $RC -ne 0 ]; then
  echo "xcodebuild failed (rc=$RC). Errors:" >&2
  grep -E 'error:|BUILD FAILED|ARCHIVE FAILED' "$XCODEBUILD_LOG" | tail -40 >&2 || true
  tail -30 "$XCODEBUILD_LOG" >&2
  exit $RC
fi
echo "xcodebuild succeeded."

# 5b. App Intents metadata. x86sim retries xcodebuild with LM_SKIP_METADATA_EXTRACTION=YES when its
# App Intents processors refuse the project, leaving the app without Metadata.appintents. Fail on
# that, then write and verify metadata for the app and each extension from the current
# .swiftconstvalues (drops stale incremental duplicates; see ensure-appintents-metadata.sh).
APP="$DERIVED/Build/Products/Release-iphoneos/Poki.app"
[ -d "$APP" ] || { echo "missing app bundle at $APP" >&2; exit 3; }
if grep -q 'LM_SKIP_METADATA_EXTRACTION' "$XCODEBUILD_LOG"; then
  echo "xcodebuild skipped App Intents metadata (LM_SKIP_METADATA_EXTRACTION=YES); see $XCODEBUILD_LOG" >&2
  exit 4
fi
ensure_intents_metadata() {
  local bundle="$1" exe objects
  exe="$(python3 -c 'import plistlib,sys; print(plistlib.load(open(sys.argv[1],"rb")).get("CFBundleExecutable",""))' "$bundle/Info.plist")"
  [ -n "$exe" ] || { echo "no CFBundleExecutable in $bundle/Info.plist" >&2; return 1; }
  objects="$DERIVED/Build/Intermediates.noindex/PokiExternal.build/Release-iphoneos/$exe.build/Objects-normal/arm64"
  bash tools/pokimuse-build/ensure-appintents-metadata.sh "$bundle" "$objects" "$exe"
}
ensure_intents_metadata "$APP"
for appex in "$APP"/PlugIns/*.appex; do
  [ -d "$appex" ] || continue
  ensure_intents_metadata "$appex"
done

# 6. Package Payload/Poki.app and record build facts.
if [[ "$VERSION" == *"-$CHANNEL" ]]; then
  ARCHIVE_NAME="PokiMuse-${VERSION}.ipa"
else
  ARCHIVE_NAME="PokiMuse-${VERSION}-${CHANNEL}.ipa"
fi
PAYLOAD_ROOT="$BUILD_ROOT/pokimuse-payload"
rm -rf "$PAYLOAD_ROOT"; mkdir -p "$PAYLOAD_ROOT/Payload"
cp -R "$APP" "$PAYLOAD_ROOT/Payload/Poki.app"
(cd "$PAYLOAD_ROOT" && rm -f "$OUT_DIR/$ARCHIVE_NAME" && zip -qry "$OUT_DIR/$ARCHIVE_NAME" Payload)
SHA256="$(sha256sum "$OUT_DIR/$ARCHIVE_NAME" | awk '{print $1}')"
BYTES="$(stat -c %s "$OUT_DIR/$ARCHIVE_NAME")"
python3 - "$APP/Info.plist" "$OUT_DIR/BUILD-INFO.json" "$ARCHIVE_NAME" "$SHA256" "$BYTES" "$LAUNCHER_KIND" "$VOICE_KIND" "$APP/Metadata.appintents/extract.actionsdata" <<'PY'
import json, plistlib, sys, datetime
plist, out, ipa, sha, size, launcher, voice_kind, actions = sys.argv[1:]
with open(plist, 'rb') as f: info = plistlib.load(f)
with open(actions) as f: shortcuts = [s.get('actionIdentifier') for s in json.load(f).get('autoShortcuts', [])]
json.dump({'name': 'PokiMuse', 'version': info.get('CFBundleShortVersionString'), 'build': info.get('CFBundleVersion'), 'bundle_id': info.get('CFBundleIdentifier'), 'display_name': info.get('CFBundleDisplayName'), 'minimum_os': info.get('MinimumOSVersion'), 'arch': 'arm64', 'signed': False, 'ipa': ipa, 'size_bytes': int(size), 'sha256': sha, 'launcher': launcher, 'codex_voice': voice_kind, 'app_shortcuts': shortcuts, 'built_at': datetime.datetime.now().astimezone().isoformat()}, open(out, 'w'), ensure_ascii=False, indent=2)
PY
echo "IPA=$OUT_DIR/$ARCHIVE_NAME"
echo "SHA256=$SHA256"
echo "BYTES=$BYTES"

# 7. Verify when the simbox helper is installed on this host.
VERIFY="$HOME/.dsh/skills/simbox-ios-build/scripts/verify-ipa.sh"
if [ -x "$VERIFY" ]; then bash "$VERIFY" "$OUT_DIR/$ARCHIVE_NAME"; else echo "verify-ipa.sh not found; skipped external verification."; fi
