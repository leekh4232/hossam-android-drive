#!/bin/sh
# Apple 칩과 Intel 맥에서 모두 도는 실행 파일 하나를 dist/hafs에 만든다.
# Xcode 없이는 두 구조를 한 번에 빌드할 수 없어 따로 만든 뒤 합친다.
set -e
cd "$(dirname "$0")"
for arch in arm64 x86_64; do
    swift build -c release --triple "$arch-apple-macosx13.0" --scratch-path ".build/$arch" &
    pids="$pids $!"
done
for pid in $pids; do wait "$pid"; done
mkdir -p dist
lipo -create .build/arm64/release/hafs .build/x86_64/release/hafs -output dist/hafs
codesign --force --sign - dist/hafs
lipo -info dist/hafs
