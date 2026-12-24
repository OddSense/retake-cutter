#!/bin/zsh
# Builds Retake Cutter and puts it in Applications.
set -e
cd "$(dirname "$0")"
version=1.5.0
# Not on the Desktop: iCloud tags files there, and a tagged app can't be signed.
work=$(mktemp -d)
app="$work/Retake Cutter.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swiftc -O -swift-version 5 -enable-bare-slash-regex -target arm64-apple-macos14.0 Sources/*.swift -o "$app/Contents/MacOS/Retake Cutter"
python3 Icon/make.py "$work/icon.iconset"
iconutil -c icns "$work/icon.iconset" -o "$app/Contents/Resources/icon.icns"
cat > "$app/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Retake Cutter</string>
<key>CFBundleIdentifier</key><string>com.studiobing.retake.cutter</string>
<key>CFBundleExecutable</key><string>Retake Cutter</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$version</string>
<key>CFBundleIconFile</key><string>icon</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>Recording</string>
<key>CFBundleTypeRole</key><string>Viewer</string>
<key>LSHandlerRank</key><string>None</string>
<key>LSItemContentTypes</key><array><string>public.movie</string></array>
</dict></array>
</dict></plist>
P
codesign --force --sign - "$app"
rm -rf "/Applications/Retake Cutter.app"
cp -R "$app" /Applications/
rm -rf "$work"
echo "Installed Retake Cutter $version"
