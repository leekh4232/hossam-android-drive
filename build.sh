#!/bin/sh
# Apple 칩 맥에서 도는 앱을 dist에 만들고 임시 서명한다. 명령줄 andrive는 앱 안의 실행 파일과 같고, hafs는 그 실행 파일을 가리키는 링크다.
# 내려받을 압축 파일도 함께 만든다. zip 명령 대신 ditto를 써야 서명과 실행 권한이 그대로 풀린다.
set -e
cd "$(dirname "$0")"
constant() { sed -n "s/^let $1 = \"\(.*\)\"$/\1/p" Sources/andrive/Hub.swift; }
NAME=$(constant appName)
VERSION=$(constant appVersion)
# 설정이 이어지도록 처음 정한 ID를 그대로 쓴다.
ID="io.github.leekh4232.hossam-android-drive"

swift build -c release --triple arm64-apple-macosx13.0

app="dist/$NAME.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/andrive dist/andrive
cp dist/andrive "$app/Contents/MacOS/andrive"
ln -sf andrive "$app/Contents/MacOS/hafs"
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
    <key>CFBundleExecutable</key><string>andrive</string>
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
codesign --force --sign - dist/andrive
codesign --force --sign - "$app"
codesign --verify --strict "$app"
lipo -info "$app/Contents/MacOS/andrive"

# GitHub은 내려받을 파일 이름의 한글을 바꾸므로 영문으로 쓴다.
zip="dist/Mallang-Andrive-$VERSION.zip"
rm -f "$zip"
ditto -c -k --norsrc --noextattr --keepParent "$app" "$zip"
echo "$zip"
