#!/bin/zsh
set -e
cd "$(dirname "$0")"
# App Intents (Siri, Shortcuts, Spotlight) need Metadata.appintents, which Xcode normally generates:
# the compiler emits const values for intent types, then appintentsmetadataprocessor turns them into metadata.
mkdir -p .build/intents
echo '["AppIntent","AppShortcutsProvider","AppEntity","EntityQuery","AppEnum","TransientEntity","DynamicOptionsProvider"]' > .build/intents/protocols.json
swift build -c release \
  -Xswiftc -emit-const-values-path -Xswiftc $PWD/.build/intents/TokenWatch.swiftconstvalues \
  -Xswiftc -Xfrontend -Xswiftc -const-gather-protocols-file -Xswiftc -Xfrontend -Xswiftc $PWD/.build/intents/protocols.json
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
<key>CFBundleShortVersionString</key><string>0.1.1</string>
<key>LSUIElement</key><true/>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>ATSApplicationFontsPath</key><string>Fonts</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSFocusStatusUsageDescription</key><string>TokenWatch stays quiet in the notch while a Focus is on.</string>
<key>CFBundleURLTypes</key><array><dict>
  <key>CFBundleURLName</key><string>local.tokenwatch</string>
  <key>CFBundleURLSchemes</key><array><string>tokenwatch</string></array>
</dict></array>
</dict></plist>
PLIST
ls $PWD/Sources/*.swift > .build/intents/sources.txt
echo $PWD/.build/intents/TokenWatch.swiftconstvalues > .build/intents/consts.txt
xcrun appintentsmetadataprocessor --output $APP/Contents/Resources \
  --toolchain-dir "$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain" --module-name TokenWatch \
  --sdk-root "$(xcrun --sdk macosx --show-sdk-path)" --xcode-version "$(xcodebuild -version | awk '/Build version/ {print $3}')" \
  --platform-family macOS --deployment-target 14.0 --target-triple "$(uname -m)-apple-macos14.0" \
  --source-file-list .build/intents/sources.txt --swift-const-vals-list .build/intents/consts.txt >/dev/null 2>&1 \
  || echo "warning: App Intents metadata not generated (Siri/Shortcuts unavailable)"
codesign -s - --force $APP
echo "built $PWD/$APP"
