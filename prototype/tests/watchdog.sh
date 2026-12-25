#!/bin/sh
# 시험 중 맥이 멈추지 않게 지키는 별도 프로세스. 정한 시간이 지나거나 볼륨이 답하지 않으면 강제로 꺼낸다.
# 사용법: tests/watchdog.sh <최대 초> [응답을 기다릴 초]
point="$HOME/hafs/Phone"; limit=$1; patience=${2:-20}; start=$(date +%s)
mounted() { mount | grep -q " on $point (nfs"; }
say() { echo "[$(date +%T)] 감시: $1"; }
force() {
    say "$1. 강제로 꺼냄"
    for _ in 1 2 3; do
        mounted || break
        umount -f "$point" & pid=$!; sleep 3; kill -9 $pid 2>/dev/null
    done
    mounted && say "꺼내지 못함. 시험을 멈추고 보고할 것" && exit 1
    exit 0
}
while :; do
    [ $(($(date +%s) - start)) -ge "$limit" ] && { mounted && force "시간 초과"; exit 0; }
    if mounted; then
        stat -f %z "$point" >/dev/null 2>&1 & pid=$!
        waited=0
        while kill -0 $pid 2>/dev/null; do
            sleep 0.5; waited=$((waited + 1))
            [ $waited -ge $((patience * 2)) ] && force "stat이 ${patience}초 동안 답하지 않음"
        done
    fi
    sleep 1
done
