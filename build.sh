#!/bin/sh
# Apple 칩과 Intel 맥에서 모두 도는 앱을 dist에 만들고 임시 서명한다. 명령줄 hafs는 앱 안의 실행 파일과 같다.
# 내려받을 압축 파일도 함께 만든다. zip 명령 대신 ditto를 써야 서명과 실행 권한이 그대로 풀린다.
# Xcode 없이는 두 구조를 한 번에 빌드할 수 없어 따로 만든 뒤 합친다.
set -e
cd "$(dirname "$0")"
constant() { sed -n "s/^let $1 = \"\(.*\)\"$/\1/p" Sources/hafs/Hub.swift; }
NAME=$(constant appName)
VERSION=$(constant appVersion)
ID="io.github.leekh4232.hossam-android-drive"

for arch in arm64 x86_64; do
    swift build -c release --triple "$arch-apple-macosx13.0" --scratch-path ".build/$arch" &
    pids="$pids $!"
done
for pid in $pids; do wait "$pid"; done

app="dist/$NAME.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
lipo -create .build/arm64/release/hafs .build/x86_64/release/hafs -output dist/hafs
cp dist/hafs "$app/Contents/MacOS/hafs"
if [ ! -f dist/icon.icns ] || [ tools/icon.swift -nt dist/icon.icns ]; then
    swift tools/icon.swift .build/icon.iconset
    iconutil -c icns .build/icon.iconset -o dist/icon.icns
fi
cp dist/icon.icns "$app/Contents/Resources/icon.icns"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleName</key><string>$NAME</string>
    <key>CFBundleDisplayName</key><string>$NAME</string>
    <key>CFBundleIdentifier</key><string>$ID</string>
    <key>CFBundleExecutable</key><string>hafs</string>
    <key>CFBundleIconFile</key><string>icon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>CFBundleDevelopmentRegion</key><string>ko</string>
    <key>LSUIElement</key><true/>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAppSleepDisabled</key><true/>
</dict></plist>
PLIST
codesign --force --sign - dist/hafs
codesign --force --sign - "$app"
codesign --verify --strict "$app"
lipo -info "$app/Contents/MacOS/hafs"

zip="dist/$(echo "$NAME" | tr ' ' '-')-$VERSION.zip"
rm -f "$zip"
ditto -c -k --norsrc --noextattr --keepParent "$app" "$zip"
echo "$zip"
