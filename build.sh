#!/bin/bash
# Builds unstray.app. No Xcode project — swiftc straight to a bundle, which is
# enough for a menu-bar app and keeps the repo readable.
set -e
APP="build/unstray.app"
MINIMUM_MACOS=14.0
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>unstray</string>
  <key>CFBundleDisplayName</key><string>unstray</string>
  <key>CFBundleIdentifier</key><string>llc.initiator.unstray</string>
  <key>CFBundleVersion</key><string>11</string>
  <key>CFBundleShortVersionString</key><string>0.3</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleExecutable</key><string>unstray</string>
  <key>LSMinimumSystemVersion</key><string>$MINIMUM_MACOS</string>
  <key>LSUIElement</key><true/>
  <key>CFBundleIconFile</key><string>unstray</string>
  <key>NSHumanReadableCopyright</key><string>© 2026 INITIATOR LLC</string>
  <key>NSAppleEventsUsageDescription</key><string>Unstray asks an app to show a window when none appears.</string>
</dict></plist>
PLIST

echo "#import \"LegacyActivation.h\"" > build/bridge.h

build_binary() {
swiftc -O -target "$1-apple-macos$MINIMUM_MACOS" \
  -o "$2" \
  -import-objc-header build/bridge.h \
  -I unstray/Core \
  -framework Cocoa -framework SwiftUI -framework Carbon -framework ApplicationServices \
  unstray/Core/LegacyActivation.c \
  unstray/Core/Finding.swift \
  unstray/Core/SettingsCheck.swift \
  unstray/Core/ScreenSpace.swift \
  unstray/Core/WindowUse.swift \
  unstray/Core/WindowOcclusion.swift \
  unstray/Core/ProblemAge.swift \
  unstray/Core/WindowScan.swift \
  unstray/Core/WindowRescue.swift \
  unstray/Core/RepairLog.swift \
  unstray/Core/Lifecycle.swift \
  unstray/Core/ActivityWatch.swift \
  unstray/Core/PanelPlacement.swift \
  unstray/Core/WindowlessByDesign.swift \
  unstray/Core/Usability.swift \
  unstray/Core/EmptyAppPatience.swift \
  unstray/Core/EmptyAppWatch.swift \
  unstray/Core/ProblemFate.swift \
  unstray/Core/OpenProblems.swift \
  unstray/UI/Design.swift \
  unstray/UI/ScreenDiagram.swift \
  unstray/UI/PermissionPanel.swift \
  unstray/UI/VerdictView.swift \
  unstray/App.swift
}

if [ "${1:-}" = "--universal" ] || [ "${1:-}" = "--notarize" ]; then
  build_binary arm64 build/unstray.arm64
  build_binary x86_64 build/unstray.x86_64
  lipo -create build/unstray.arm64 build/unstray.x86_64 -output "$APP/Contents/MacOS/unstray"
else
  build_binary "$(uname -m)" "$APP/Contents/MacOS/unstray"
fi

# App icon (generated with gpt-image-2 via Codex's native image_gen).
#
# Not optional, and deliberately loud. Info.plist names this file, so a bundle
# without it gets a blank tile in the Dock and macOS says nothing. This guard
# used to be `if [ -f ... ]`, which silently skipped a missing icon — and v0.1
# shipped publicly with no icon at all for exactly that reason.
if [ ! -f assets/unstray.icns ]; then
  echo "error: assets/unstray.icns is missing." >&2
  echo "       Info.plist names it, so the app would ship with a blank icon." >&2
  echo "       Rebuild it with: iconutil -c icns assets/unstray.iconset -o assets/unstray.icns" >&2
  exit 1
fi
cp assets/unstray.icns "$APP/Contents/Resources/unstray.icns"

# Bundle Outfit so the app looks right on a Mac that does not have it installed.
#
# The font lives in the repo (SIL Open Font License 1.1, assets/OFL-Outfit.txt),
# so a build depends on nothing outside the checkout. This used to copy from
# ~/Library/Fonts behind `if [ -f ]`, which on any other Mac shipped the app
# with no font and said nothing — the same silent skip that cost v0.1 its icon.
FONT=assets/Outfit-VariableFont_wght.ttf
if [ ! -f "$FONT" ]; then
  echo "error: $FONT is missing. The app would ship in a fallback font." >&2
  exit 1
fi
cp "$FONT" "$APP/Contents/Resources/"
cp LICENSE assets/OFL-Outfit.txt "$APP/Contents/Resources/"
/usr/libexec/PlistBuddy -c "Add :ATSApplicationFontsPath string ." "$APP/Contents/Info.plist"

# Sign with a stable identity, not ad-hoc.
#
# An ad-hoc signature gives the app a NEW code identity on every rebuild, so
# macOS quietly revokes the Accessibility permission each time and the app
# silently stops being able to move anything — the precise failure mode this
# app exists to fix. Signing with Developer ID keeps one identity forever, so
# the permission is granted once and stays granted.
# Which identity to sign with.
#
# A team can hold both a personal-name and an organisation certificate. The name
# in the certificate is what a stranger sees in Gatekeeper when they open the
# app, so prefer the organisation one and fall back to whatever exists.
# Override with UNSTRAY_SIGN_ID.
if [ -n "${UNSTRAY_SIGN_ID:-}" ]; then
  SIGN_ID="$UNSTRAY_SIGN_ID"
else
  ALL_IDS=$(security find-identity -v -p codesigning 2>/dev/null \
    | grep -o "Developer ID Application: .*" | sed 's/"$//')
  # An organisation certificate has no comma and is not a personal name; there is
  # no reliable flag for it, so prefer an explicit preference file if present.
  SIGN_ID=$(echo "$ALL_IDS" | grep -i "LLC\|Inc\|Ltd\|GmbH\|Corp" | head -1)
  [ -z "$SIGN_ID" ] && SIGN_ID=$(echo "$ALL_IDS" | head -1)
fi

if [ -n "$SIGN_ID" ] && security find-identity -v -p codesigning 2>/dev/null | grep -qF "$SIGN_ID"; then
  codesign --force --deep --options runtime --sign "$SIGN_ID" "$APP"
  echo "signed with: $SIGN_ID"
else
  # Ad-hoc fallback. Never swallow the failure: an unsigned bundle that reports
  # "built" is exactly the kind of silent failure this app exists to fix.
  if ! codesign --force --deep --sign - "$APP"; then
    echo "ERROR: code signing failed — refusing to ship an unsigned bundle" >&2
    exit 1
  fi
  echo "WARNING: signed ad-hoc — Accessibility permission will be revoked on every rebuild"
fi

# Prove it actually got signed rather than trusting the exit code alone.
if ! codesign --verify --deep --strict "$APP" 2>/dev/null; then
  echo "ERROR: signature verification failed" >&2
  exit 1
fi
echo "built: $APP"

# ---------------------------------------------------------------------------
# Notarization (optional, required for public distribution)
#
# Apple requires notarization for any app distributed outside the Mac App Store.
# Without it, macOS 26 shows a hard block and the only way in is System Settings
# > Privacy & Security > "Open Anyway" — the right-click bypass was removed in
# Sequoia. Homebrew also removes non-notarized casks from the official tap in
# September 2026.
#
# One-time setup (needs an app-specific password from appleid.apple.com):
#   xcrun notarytool store-credentials unstray \
#     --apple-id "you@example.com" --team-id TEAMID --password "app-specific-pw"
#
# Then:  ./build.sh --notarize
# ---------------------------------------------------------------------------
if [ "${1:-}" = "--notarize" ]; then
  echo "==> notarizing (this takes a few minutes)"
  ZIP="build/unstray.zip"
  ditto -c -k --keepParent "$APP" "$ZIP"
  xcrun notarytool submit "$ZIP" --keychain-profile "unstray" --wait
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP" && echo "==> notarized and stapled"
  rm -f "$ZIP"
fi
