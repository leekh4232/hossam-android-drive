# hafs 시제품

휴대폰의 파일을 맥 Finder의 폴더 하나(`~/hafs/Phone`)로 보여 주고, 명령줄과 MCP로도 다루는 프로그램이다. **에뮬레이터 시험은 통과했고 실제 휴대폰으로는 아직 확인하지 않았다.** 잰 값은 [시험 결과](../docs/prototype-result.md), 남은 시험은 [시험 계획](../docs/prototype-test.md)에 있다.

## 만들기와 쓰기

`./build.sh`가 Apple 칩과 Intel 맥에서 모두 도는 실행 파일 `dist/hafs`를 만듦. Command Line Tools만 필요하고, macOS 13 이상을 대상으로 하나 27.2.1에서만 확인함. 만든 파일은 git에 올리지 않음

```sh
hafs start --test-folder hafs-test   # 새 시험 폴더 하나만 연결
hafs start --all                     # /sdcard 전체 연결
hafs status                          # 휴대폰에 저장이 끝났는지 보기
hafs stop                            # 남은 전송을 마치고 꺼내기
hafs stop --force                    # 멈췄을 때 강제로 꺼내기
```

- `start`를 실행한 터미널은 켜 둔 채 사용, 나머지 명령은 다른 터미널에서 실행
- `--test-folder`나 `--all`이 없으면 시작 거절
- adb를 찾는 순서: `--adb`로 준 위치, `hafs` 옆의 `adb`나 `platform-tools/adb`, `~/Library/Android/sdk/platform-tools/adb`

**위험:** 삭제는 휴지통을 거치지 않고 휴대폰에서 바로 지움

### 연결하지 않고 바로 쓰는 명령

경로는 `/sdcard` 기준임. `--json`을 붙이면 기계가 읽는 결과가 나옴. 종료 코드는 0 성공, 1 실패, 2 잘못된 사용법, 3 삭제 확인 필요

```sh
hafs devices
hafs ls DCIM --limit 20
hafs push ~/Downloads/a.pdf Download
hafs pull DCIM/Camera ~/Desktop
hafs mkdir "Download/새 폴더"
hafs mv Download/a.pdf "Download/새 폴더"
hafs rm "Download/새 폴더" --recursive --confirm
```

- 같은 이름: `--overwrite` 없이는 실패
- 삭제: `--confirm` 없이는 대상과 파일 수만 알리고 멈춤
- `--test-folder <이름>`: 그 시험 폴더 안에서만 동작

### MCP

AI 프로그램이 `hafs mcp`를 실행하고 표준 입출력으로 대화함. 도구 8개는 위 명령과 같은 코드를 씀. 2026-07-28 규격과 이전 규격을 모두 받음. 삭제의 `confirm`은 AI도 넘길 수 있으므로 사람의 승인을 보장하지 않음

## 언어 선택

Swift로 만듦. 이 맥의 Command Line Tools에 이미 있고, 본개발의 메뉴 막대와 작은 창을 같은 언어로 이어 만들 수 있기 때문임. MCP와 명령줄도 같은 실행 파일에 넣을 수 있고, 실행 파일 하나만 옮기면 되도록 외부 라이브러리를 쓰지 않음

- Go 제외: 이 맥에 없음. 검토한 [go-nfs](https://github.com/willscott/go-nfs)(Apache-2.0)는 스스로 최소한만 시험했다고 밝힌 상태
- Rust 제외: 이 맥에 없음. 검토한 [nfsserve](https://github.com/xetdata/nfsserve)는 받지 않음
- Node·Python 제외: 맥북에 실행 환경이 따로 필요

NFS 서버를 직접 쓴 까닭은 모든 요청의 응답 시간과 임시 보관을 직접 다루기 위해서임. 대신 널리 쓰인 라이브러리가 아니므로 시험을 스크립트로 남김

## 구조

| 파일 | 맡은 일 |
| --- | --- |
| `main.swift` | 명령 해석, 휴대폰 찾기, 시험 폴더 확인 |
| `Session.swift` | 켜기, 끄기, 끊김 처리, 다른 터미널의 명령 받기 |
| `Mounter.swift` | 마운트, 꺼내기, 강제로 꺼내는 감시 프로세스 |
| `NFSServer.swift` | NFSv3와 MOUNT 규격 |
| `Store.swift` | 폴더 목록 보관, 읽기, 임시 보관, 휴대폰으로 보내기 |
| `Remote.swift` | 마운트 없이 파일을 다루는 일과 명령줄 |
| `McpServer.swift` | MCP 규격과 도구 |
| `Adb.swift` | adb 서버와의 통신 |
| `Support.swift` | 소켓, 임시 파일, 제한 시간이 있는 작업 |

## 연결이 끊길 때

- 끊김 감지: adb 서버의 기기 변화 알림 사용
- 기다리던 요청: 통신을 바로 끊고 모두 오류로 응답
- 볼륨: 약 1초 뒤 강제로 꺼내기
- 늦은 응답: 약 3초를 넘는 휴대폰 작업에는 「잠시 뒤 다시」로 답해 응답 없는 상태 방지
- 프로그램이 죽을 때: 감시 프로세스가 볼륨을 강제로 꺼내기
- 볼륨이 빠진 빈 폴더: 쓰기 금지. 다른 프로그램이 여기에 쓰고 휴대폰에 넣은 줄 아는 일 방지
- 마지막 안전장치: 마운트 옵션 `soft`와 `deadtimeout=10`으로 macOS가 스스로 포기

보내지 못한 파일은 `~/hafs/unsent/<시각>`에 남김. 단, `hafs`가 죽었으면 이름 없는 임시 파일이 `~/Library/Application Support/hafs/staging`에 남고 자동으로 지우지 않음

## 휴대폰에 저장하는 순서

Finder의 복사 완료는 맥의 임시 보관이 끝났다는 뜻임. 휴대폰 저장 완료는 `hafs status`와 「휴대폰 저장 완료」 로그로 확인함

1. 맥의 임시 파일에 모으기
2. 같은 휴대폰 폴더에 `.hafs-<난수>.part` 이름으로 보내기
3. 도착한 크기 확인 뒤 원래 이름으로 변경
4. 휴대폰의 저장 장치까지 쓰게 하고 크기를 다시 확인한 뒤 완료로 기록

- 덮어쓰기: 맥이 알고 있던 파일만 대체, 그 사이 휴대폰에 생긴 같은 이름의 파일은 덮어쓰지 않고 실패 처리
- 실패: 3번까지 다시 보낸 뒤 `status`에 까닭 표시
- 휴대폰이 받지 않는 문자: `" * : < > ? \ |`와 제어 문자가 든 이름은 처음부터 오류. 까닭은 `start`를 실행한 터미널에 표시
- 맥 전용 파일: `.DS_Store`, `._*`, `.apdisk`는 맥에만 보관
- 한글 이름: 자모를 합친 모양으로 저장, 자모가 나뉜 이름과 같은 파일로 처리
- 특수 문자: 이름 전체를 작은따옴표로 감싸 셸의 해석 방지

## 접속 보호와 남는 위험

- 주소: `127.0.0.1`의 임의 포트에서만 받기
- 마운트: 추측할 수 없는 경로로 한 번만 허용
- 파일 접근: 요청마다 128비트 비밀값이 든 손잡이 확인
- 사용자 번호: 본인과 root가 아니면 거절, 보낸 쪽이 적는 값이라 보조 수단

남는 위험은 다음과 같음

- 같은 사용자로 도는 다른 프로그램과 root는 막지 못함
- 마운트 명령을 실행하는 짧은 순간에 다른 사용자가 경로를 보고 먼저 접속할 가능성. 이때는 우리 마운트가 실패하고 서버 종료
- adb 서버의 5037 포트에는 암호가 없어 이 맥의 다른 사용자도 휴대폰에 접근 가능
- NFS 통신은 암호화하지 않음. 맥 안에서만 오감

## 알려진 한계

- 큰 파일의 뒷부분 먼저 읽기: 앞부분부터 받아야 하므로 약 35초 안에 닿지 못하면 실패 가능
- 큰 파일의 일부만 고치기: 원래 내용을 먼저 모두 받아야 하므로 같은 제한 적용
- 폴더 안에 숨은 `.DS_Store`나 특수 파일이 휴대폰에 이미 있으면 Finder에서 비어 보여도 폴더 삭제 실패
- 맥이 잠들면 USB 연결이 끊겨 볼륨도 꺼질 가능성
- 바로 가기와 권한 변경은 지원하지 않음
- 휴대폰이 연결된 채 얼어붙으면 `hafs stop --force`를 할 때까지 폴더 보기가 몇 초씩 느려짐
- 2천 개처럼 파일이 많으면 넣고 저장하는 데 약 50초. 파일마다 저장을 확인하기 때문

## 시험 스크립트

에뮬레이터 `hafs-test`(새 AVD)가 필요함. 마운트하는 시험은 한 번에 하나만 돌림

```sh
tests/emulator.sh                                  # 포트 5584로 켜기
python3 -I tests/nfs_direct.py emulator-5584       # 마운트 없이 서버 확인
python3 -I tests/commands.py emulator-5584         # 명령줄과 MCP
python3 -I tests/mounted.py emulator-5584 basic    # 마운트, 그 밖에 finder, big, folder, cut, crash 등
```
