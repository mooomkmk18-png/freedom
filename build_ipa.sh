#!/bin/bash
# Run on a Mac with Xcode, in the folder that has Launcher.swift:  bash build_ipa.sh
set -euo pipefail

APP=build/Payload/FFLauncher.app
rm -rf build FFLauncher.ipa
mkdir -p "$APP"

xcrun -sdk iphoneos swiftc -target arm64-apple-ios16.0 -parse-as-library -O \
  Launcher.swift -o "$APP/FFLauncher"

cat > "$APP/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>FFLauncher</string>
  <key>CFBundleIdentifier</key><string>com.j2k.freedom</string>
  <key>CFBundleName</key><string>Freedom</string>
  <key>CFBundleDisplayName</key><string>Freedom</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.32</string>
  <key>CFBundleVersion</key><string>28</string>
  <key>CFBundleSupportedPlatforms</key><array><string>iPhoneOS</string></array>
  <key>MinimumOSVersion</key><string>16.0</string>
  <key>LSRequiresIPhoneOS</key><true/>
  <key>UIDeviceFamily</key><array><integer>1</integer></array>
  <key>UILaunchScreen</key><dict/>
  <key>UISupportedInterfaceOrientations</key><array>
    <string>UIInterfaceOrientationPortrait</string>
    <string>UIInterfaceOrientationLandscapeLeft</string>
    <string>UIInterfaceOrientationLandscapeRight</string>
  </array>
  <key>UIFileSharingEnabled</key><true/>
  <key>LSSupportsOpeningDocumentsInPlace</key><true/>
</dict>
</plist>
PLIST

(cd build && zip -qr ../FFLauncher.ipa Payload)
echo "Done: FFLauncher.ipa"
