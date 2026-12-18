#!/bin/zsh
# Builds dist/MacSDS-<version>.dmg: MacSDS.app (Release, ad-hoc signed), the sdscard and sdscap tools,
# Read Me.txt and the licenses, on a background in bigjim.tv's console palette.
# Not notarized (the owner's decision, 2026-12-17): first open needs Open Anyway (see Read Me).
# Run from anywhere: tools/release/make-dmg.sh
set -euo pipefail
repo=${0:A:h:h:h}
cd "$repo"
version=$(sed -n 's/^ *MARKETING_VERSION: "\(.*\)"/\1/p' App/project.yml)
work=.build/release-dmg
stage=$work/stage
dmg=dist/MacSDS-$version.dmg
rm -rf $work && mkdir -p $stage dist

echo "== App (Release)"
(cd App && xcodegen generate --quiet)
xcodebuild -project App/MacSDS.xcodeproj -scheme MacSDS -configuration Release \
  -derivedDataPath .build/xcode-release build 2>&1 | grep -E "error:|BUILD (SUCCEEDED|FAILED)" || true
app=.build/xcode-release/Build/Products/Release/MacSDS.app
[[ -d $app ]] || { echo "app build failed"; exit 1; }
codesign --verify --strict $app

echo "== Command-line tools (release)"
swift build -c release --product sdscard >/dev/null
swift build -c release --product sdscap >/dev/null
bin=$(swift build -c release --show-bin-path)

echo "== Stage"
ditto $app $stage/MacSDS.app
mkdir -p "$stage/Command Line Tools" $stage/Licenses
cp $bin/sdscard $bin/sdscap "$stage/Command Line Tools/"
for tool in sdscard sdscap; do codesign --verify "$stage/Command Line Tools/$tool"; done
sed "s/@VERSION@/$version/g" tools/release/ReadMe.txt > "$stage/Read Me.txt"
cp LICENSE $stage/Licenses/MacSDS-GPL-3.0.txt
cp .build/checkouts/swift-argument-parser/LICENSE.txt $stage/Licenses/swift-argument-parser-Apache-2.0.txt
ln -s /Applications $stage/Applications
mkdir -p $stage/.background
swift tools/release/dmg-background.swift $stage/.background
tiffutil -cathidpicheck $stage/.background/background.png $stage/.background/background-2x.png \
  -out $work/background-raw.tiff 2>/dev/null
tiffutil -lzw $work/background-raw.tiff -out $stage/.background/background.tiff 2>/dev/null
rm $stage/.background/background*.png

echo "== Disk image"
rw=$work/rw.dmg
hdiutil create -quiet -srcfolder $stage -volname "MacSDS $version" -fs HFS+ -format UDRW -ov $rw
device=$(hdiutil attach -readwrite -noverify -noautoopen $rw | awk '/Apple_HFS/ {print $1}')
volume="/Volumes/MacSDS $version"
# Window layout through Finder. If Finder automation is not allowed, the image still works, unarranged.
osascript <<OSA || echo "(Finder layout skipped: automation not allowed)"
tell application "Finder"
  tell disk "MacSDS $version"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 840, 588}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 96
    set text size of viewOptions to 12
    set background picture of viewOptions to file ".background:background.tiff"
    set position of item "MacSDS.app" of container window to {170, 190}
    set position of item "Applications" of container window to {470, 190}
    set position of item "Read Me.txt" of container window to {140, 340}
    set position of item "Command Line Tools" of container window to {320, 340}
    set position of item "Licenses" of container window to {500, 340}
    close
    open
    update without registering applications
    delay 1
    close
  end tell
end tell
OSA
rm -rf "$volume/.fseventsd" "$volume/.Trashes"  # macOS bookkeeping from mounting it read-write
sync
hdiutil detach -quiet $device
hdiutil convert -quiet $rw -format UDZO -imagekey zlib-level=9 -ov -o $dmg
hdiutil verify -quiet $dmg
shasum -a 256 $dmg
ls -l $dmg
