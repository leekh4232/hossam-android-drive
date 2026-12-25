#!/bin/sh
# 시험용 에뮬레이터 hafs-test를 화면 없이 켜고 저장소가 준비될 때까지 기다린다. 다른 AVD와 연결된 휴대폰은 건드리지 않는다.
sdk="$HOME/Library/Android/sdk"; port=5584; serial=emulator-$port
# 다른 에뮬레이터가 이미 쓰는 포트면 그쪽에 명령을 보내게 되므로 켜지 않는다.
lsof -nP -iTCP:$port -sTCP:LISTEN >/dev/null && { echo "포트 $port를 이미 쓰는 프로그램이 있음"; exit 1; }
nohup "$sdk/emulator/emulator" -avd hafs-test -port $port -no-window -no-audio -no-boot-anim -no-snapshot \
    -gpu swiftshader_indirect >/tmp/hafs-emulator.log 2>&1 &
for _ in $(seq 1 90); do
    [ "$("$sdk/platform-tools/adb" -s $serial emu avd name 2>/dev/null | head -1 | tr -d '\r')" = hafs-test ] &&
    "$sdk/platform-tools/adb" -s $serial shell 'ls /sdcard/Android' >/dev/null 2>&1 && echo "준비됨: $serial" && exit 0
    sleep 1
done
echo "켜지지 않음. 기록: /tmp/hafs-emulator.log"; exit 1
