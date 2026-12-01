#!/bin/zsh
set -e
cd "$(dirname "$0")"
swift build -c release
APP=TokenWatch.app
rm -rf $APP && mkdir -p $APP/Contents/MacOS
cp .build/release/TokenWatch $APP/Contents/MacOS/
mkdir -p $APP/Contents/Resources/Fonts && cp Fonts/*.ttf $APP/Contents/Resources/Fonts/
cp design/AppIcon.icns $APP/Contents/Resources/
cat > $APP/Contents/Info.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>TokenWatch</string>
<key>CFBundleIdentifier</key><string>local.tokenwatch</string>
<key>CFBundleExecutable</key><string>TokenWatch</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSUIElement</key><true/>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>ATSApplicationFontsPath</key><string>Fonts</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PLIST
codesign -s - --force $APP
echo "built $PWD/$APP"
