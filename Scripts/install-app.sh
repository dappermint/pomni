#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SWIFTLY_BIN="${SWIFTLY_HOME_DIR:-$HOME/.swiftly}/bin"
if [ -d "$SWIFTLY_BIN" ]; then
  export PATH="$SWIFTLY_BIN:$PATH"
fi

APP_NAME="${POMNI_APP_NAME:-Pomni}"
BUNDLE_ID="${POMNI_BUNDLE_ID:-io.github.dappermint.Pomni}"
BUILT_APP="$ROOT_DIR/dist/$APP_NAME.app"
DEST_APP="${POMNI_INSTALL_PATH:-/Applications/$APP_NAME.app}"
BACKUP_ROOT="${POMNI_BACKUP_DIR:-$(mktemp -d "${TMPDIR:-/tmp}/pomni-install-backup.XXXXXX")}"

export POMNI_APP_NAME="$APP_NAME"
export POMNI_BUNDLE_ID="$BUNDLE_ID"
export POMNI_SIGNING_IDENTITY="${POMNI_SIGNING_IDENTITY:-Apollo Local Signing}"

"$ROOT_DIR/Scripts/package-app.sh" release dev

echo "Verifying packaged app..."
"$BUILT_APP/Contents/MacOS/Pomni" --check-config
codesign --verify --deep --strict "$BUILT_APP"

echo "Stopping running Pomni (if any)..."
osascript -l JavaScript - "$BUNDLE_ID" <<'JAVASCRIPT' >/dev/null || true
ObjC.import("AppKit");
function run(args) {
    const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier(args[0]);
    for (let i = 0; i < apps.count; i++) {
        apps.objectAtIndex(i).terminate;
    }
}
JAVASCRIPT

for ((attempt = 0; attempt < 40; attempt++)); do
  if ! pgrep -x Pomni >/dev/null 2>&1; then
    break
  fi
  sleep 0.25
done
if pgrep -x Pomni >/dev/null 2>&1; then
  echo "install-app: Pomni is still running; quit it manually and try again" >&2
  exit 1
fi

if [ -e "$DEST_APP" ]; then
  mkdir -p "$BACKUP_ROOT"
  BACKUP_APP="$BACKUP_ROOT/$APP_NAME-$(date +%Y%m%d-%H%M%S).app"
  echo "Backing up existing app to $BACKUP_APP"
  ditto "$DEST_APP" "$BACKUP_APP"
  rm -rf "$DEST_APP"
fi

echo "Installing $BUILT_APP -> $DEST_APP"
ditto "$BUILT_APP" "$DEST_APP"

echo "Launching $DEST_APP"
open "$DEST_APP"
