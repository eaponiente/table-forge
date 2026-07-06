#!/bin/sh
# Builds a release binary and assembles a double-clickable TableClone.app
# bundle in ./build. Ad-hoc signs the bundle so Keychain access is stable
# across rebuilds.
set -eu
cd "$(dirname "$0")/.."

echo "Building release binary…"
swift build -c release

APP=build/TableClone.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp .build/release/TableClone "$APP/Contents/MacOS/TableClone"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>TableClone</string>
    <key>CFBundleIdentifier</key>
    <string>com.tableclone.TableClone</string>
    <key>CFBundleName</key>
    <string>Table Clone</string>
    <key>CFBundleDisplayName</key>
    <string>Table Clone</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.developer-tools</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP" >/dev/null 2>&1 || true

echo "Created $APP"
echo "Run it with: open $APP"
