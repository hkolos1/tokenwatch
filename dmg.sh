#!/bin/zsh
# Builds TokenWatch.app and packs it into TokenWatch-<version>.dmg with an Applications shortcut,
# ready to drag-install. Ad-hoc signed, not notarized: see "Install" in the README.
set -e
cd "$(dirname "$0")"
./build.sh
V=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" TokenWatch.app/Contents/Info.plist)
STAGE=$(mktemp -d); trap 'rm -rf $STAGE' EXIT
cp -R TokenWatch.app $STAGE/
ln -s /Applications $STAGE/Applications
rm -f TokenWatch-$V.dmg
hdiutil create -volname "TokenWatch $V" -srcfolder $STAGE -fs HFS+ -format UDZO TokenWatch-$V.dmg >/dev/null
echo "built $PWD/TokenWatch-$V.dmg"
