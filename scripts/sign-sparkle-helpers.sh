#!/usr/bin/env bash
# Sparkle's SwiftPM binary ships its helper executables ad-hoc signed, and the
# Xcode archive keeps them that way. Notarization rejects ad-hoc nested code, so
# only the Developer ID export used to fix them. Sign the helpers here, then the
# framework, with the app's Developer ID and a secure timestamp, so the archive
# is notarizable on its own. Other identities (Apple Development, ad-hoc) are
# left alone.
set -euo pipefail

[[ "${CODE_SIGNING_ALLOWED:-YES}" != NO ]] || exit 0
IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" || "$IDENTITY" == "-" ]] ||
   ! security find-identity -v -p codesigning | grep -q "$IDENTITY.*Developer ID Application:"; then
  echo "sign-sparkle-helpers: not a Developer ID build; leaving Sparkle as shipped"
  exit 0
fi

SPARKLE="$CODESIGNING_FOLDER_PATH/Contents/Frameworks/Sparkle.framework"
[[ -d "$SPARKLE" ]] || exit 0

sign() {
  codesign --force --options runtime --timestamp --preserve-metadata=entitlements \
    --sign "$IDENTITY" "$1"
}

# Nested code first, framework last, so each seal covers the signed contents.
for helper in \
  "$SPARKLE/Versions/B/XPCServices/Installer.xpc" \
  "$SPARKLE/Versions/B/XPCServices/Downloader.xpc" \
  "$SPARKLE/Versions/B/Updater.app" \
  "$SPARKLE/Versions/B/Autoupdate"; do
  [[ -e "$helper" ]] && sign "$helper"
done
sign "$SPARKLE"
echo "sign-sparkle-helpers: signed Sparkle helpers with Developer ID"
