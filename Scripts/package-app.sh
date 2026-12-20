#!/usr/bin/env bash
set -euo pipefail

CONFIG="${1:-release}"
SIGN_AND_NOTARIZE="${2:-true}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="${POMNI_APP_NAME:-Pomni}"
BUNDLE_ID="${POMNI_BUNDLE_ID:-io.github.dappermint.Pomni}"
CANARY_TAG="${POMNI_CANARY_TAG:-}"
if [[ -n "$CANARY_TAG" && ! "$CANARY_TAG" =~ ^canary-[0-9]{8}-[0-9]{4}-[0-9]+-[0-9]+$ ]]; then
  echo "package-app: invalid Canary release tag" >&2
  exit 1
fi
case "$APP_NAME" in
  .|..|*/*)
    echo "package-app: the app name must be a single directory name" >&2
    exit 1
    ;;
esac
APP_DIR="$ROOT_DIR/dist/$APP_NAME.app"
GHOSTTY_LIBRARY_DIR="$("$ROOT_DIR/Scripts/ghostty-preflight.sh" print-library-dir)"
SWIFT_BUILD_ARGS=(-c "$CONFIG" --arch arm64)

# Signing identity and notarization profile
SIGNING_IDENTITY="${POMNI_SIGNING_IDENTITY:-Developer ID Application: Oliver Nikolic (VF8LDJRGFM)}"
NOTARIZE_PROFILE="${POMNI_NOTARIZE_PROFILE:-Pomni-Notarize}"
ENTITLEMENTS="$ROOT_DIR/Pomni.entitlements"

echo "Running release checks..."
make -C "$ROOT_DIR" release-check

"$ROOT_DIR/Scripts/ghostty-preflight.sh" verify

echo "Building Pomni arm64 binary ($CONFIG)..."
LIBRARY_PATH="$GHOSTTY_LIBRARY_DIR${LIBRARY_PATH:+:$LIBRARY_PATH}" swift build "${SWIFT_BUILD_ARGS[@]}"
BUILD_DIR="$(LIBRARY_PATH="$GHOSTTY_LIBRARY_DIR${LIBRARY_PATH:+:$LIBRARY_PATH}" swift build "${SWIFT_BUILD_ARGS[@]}" --show-bin-path)"
EXECUTABLE="$BUILD_DIR/Pomni"
CLI_EXECUTABLE="$BUILD_DIR/pomnictl"

echo "Verifying arm64 binaries..."
lipo -info "$EXECUTABLE"
lipo -info "$CLI_EXECUTABLE"

echo "Packaging $APP_DIR"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

cp "$EXECUTABLE" "$APP_DIR/Contents/MacOS/Pomni"
cp "$CLI_EXECUTABLE" "$APP_DIR/Contents/MacOS/pomnictl"
if [[ "$CONFIG" == "release" ]]; then
  # Trim only the packaged copies before signing. Leave build products and dSYMs for debugging.
  xcrun strip -S -x "$APP_DIR/Contents/MacOS/Pomni" "$APP_DIR/Contents/MacOS/pomnictl"
fi
cp "$ROOT_DIR/Info.plist" "$APP_DIR/Contents/Info.plist"
if command -v plutil >/dev/null 2>&1; then
  plutil -replace POMNIGitHash -string "$(git -C "$ROOT_DIR" rev-parse --short HEAD 2>/dev/null || echo SNAPSHOT)" "$APP_DIR/Contents/Info.plist"
  if [[ -n "$CANARY_TAG" ]]; then
    plutil -replace POMNICanaryTag -string "$CANARY_TAG" "$APP_DIR/Contents/Info.plist"
  fi
  if [ "$APP_NAME" != "Pomni" ] || [ "$BUNDLE_ID" != "io.github.dappermint.Pomni" ]; then
    plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$APP_DIR/Contents/Info.plist"
    plutil -replace CFBundleName -string "$APP_NAME" "$APP_DIR/Contents/Info.plist"
    plutil -replace CFBundleDisplayName -string "$APP_NAME" "$APP_DIR/Contents/Info.plist"
  fi
fi
cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
mkdir -p "$APP_DIR/Contents/Resources/Licenses"
cp "$ROOT_DIR/Resources/Licenses/"*.txt "$APP_DIR/Contents/Resources/Licenses/"
# Incremental SwiftPM builds can retain resources removed from the manifest.
BUNDLE="Pomni_Pomni.bundle/Contents"
DEST="$APP_DIR/Contents/Resources/$BUNDLE"
mkdir -p "$DEST/Resources"
cp "$BUILD_DIR/$BUNDLE/Info.plist" "$DEST/"
cp "$BUILD_DIR/$BUNDLE/Resources/"{PomniStatusTemplate.pdf,kitty-quake-control.py} "$DEST/Resources/"

if command -v plutil >/dev/null 2>&1; then
  plutil -lint "$APP_DIR/Contents/Info.plist" >/dev/null
fi

if [ "$SIGN_AND_NOTARIZE" = "true" ]; then
  echo "Signing $APP_DIR with hardened runtime..."
  codesign --force --options runtime --sign "$SIGNING_IDENTITY" --timestamp "$APP_DIR/Contents/MacOS/pomnictl"
  codesign --force --options runtime --entitlements "$ENTITLEMENTS" --sign "$SIGNING_IDENTITY" --timestamp "$APP_DIR/Contents/MacOS/Pomni"
  codesign --force --options runtime --entitlements "$ENTITLEMENTS" --sign "$SIGNING_IDENTITY" --timestamp "$APP_DIR"

  echo "Verifying signature..."
  codesign --verify --verbose "$APP_DIR"

  echo "Creating ZIP for notarization..."
  ZIP_PATH="$ROOT_DIR/dist/Pomni.zip"
  rm -f "$ZIP_PATH"
  ditto -c -k --keepParent "$APP_DIR" "$ZIP_PATH"

  echo "Submitting for notarization (this may take a few minutes)..."
  xcrun notarytool submit "$ZIP_PATH" --keychain-profile "$NOTARIZE_PROFILE" --wait --timeout "${POMNI_NOTARIZE_TIMEOUT:-30m}"

  echo "Stapling notarization ticket..."
  xcrun stapler staple "$APP_DIR"

  echo "Verifying notarization..."
  spctl --assess --verbose=2 "$APP_DIR"

  echo "Checking distribution readiness..."
  syspolicy_check distribution "$APP_DIR"

  rm -f "$ZIP_PATH"
  echo "Done! $APP_DIR is signed and notarized."
elif [ "$SIGN_AND_NOTARIZE" = "dev" ]; then
  if security find-identity -v -p codesigning | grep -qF "$SIGNING_IDENTITY"; then
    IDENTITY="$SIGNING_IDENTITY"
  else
    IDENTITY="-"
    echo "No '$SIGNING_IDENTITY' certificate found; using ad-hoc signing. macOS may request permissions again after rebuilding. See CONTRIBUTING.md for certificate setup." >&2
  fi
  echo "Signing $APP_DIR for development (identity: $IDENTITY)..."
  codesign --force --sign "$IDENTITY" "$APP_DIR/Contents/MacOS/pomnictl"
  codesign --force --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$APP_DIR/Contents/MacOS/Pomni"
  codesign --force --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$APP_DIR"
  codesign --verify --verbose "$APP_DIR"
  echo "Done. Launch with 'open $APP_DIR' so LaunchServices assigns the app identity."
else
  echo "Done. Open $APP_DIR to grant Accessibility permissions."
  echo "Note: App is not signed. Run with 'release true' to sign and notarize."
fi
