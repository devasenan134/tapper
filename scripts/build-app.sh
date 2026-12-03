#!/bin/bash
# Builds build/Tapper.app from the Swift package.
#
#   scripts/build-app.sh            build and sign ad hoc
#   scripts/build-app.sh --open     …and launch it
#
# Signing, first match wins:
#   1. CODESIGN_IDENTITY ("Apple Development: …", "Developer ID Application: …")
#   2. "Tapper Local Signing" from scripts/make-signing-cert.sh (run it once)
#   3. ad hoc. Works, but macOS loses the permissions (Accessibility, Input
#      Monitoring, Microphone) after every rebuild, because the signature
#      changes; the app still shows as allowed in System Settings.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product tapper-app

APP=build/Tapper.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/tapper-app "$APP/Contents/MacOS/Tapper"
cp App/Info.plist "$APP/Contents/Info.plist"
cp App/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

IDENTITY="${CODESIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]] && security find-certificate -c "Tapper Local Signing" >/dev/null 2>&1; then
    IDENTITY="Tapper Local Signing"
fi
if [[ -z "$IDENTITY" ]]; then
    echo "warning: signing ad hoc; permissions reset on every rebuild (run scripts/make-signing-cert.sh)" >&2
    IDENTITY=-
fi
codesign --force --sign "$IDENTITY" --identifier app.tapper.Tapper "$APP"
codesign --verify "$APP"
echo "built $APP"

if [[ "${1:-}" == "--open" ]]; then
    pkill -x Tapper 2>/dev/null || true
    open "$APP"
fi
