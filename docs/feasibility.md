# 안드로이드 파일을 Finder에 넣는 방식 비교

본개발 방식을 고르기 위한 자료다. **로컬 NFS 서버와 ADB의 조합으로 정했다.** 가장 큰 위험은 케이블이 빠졌을 때 Finder가 응답을 기다리며 멈추는 것이다. 시제품을 에뮬레이터에 연결한 시험에서는 전송 중 연결이 끊겨도 Finder가 멈추지 않았다. 실제 휴대폰으로는 아직 확인하지 않았다. 조사, 결정, 시험은 2026-12-25에 했다.

## 결론

주인이 시안 B(Finder 병합 + 작은 창)를 골랐고, Xcode 없이 만들기로 했다. File Provider와 FSKit 확장은 Xcode와 서명이 필요하고 macFUSE는 별도 설치가 필요해 쓰지 않는다. 앱이 맥 안에서만 열리는 NFS 서버를 띄우고, 맥이 그 서버를 사용자 폴더에 마운트한다. 휴대폰과는 USB 디버깅을 이용해 ADB로 통신한다.

- 결정한 조합: 로컬 NFS 서버 + ADB, 언어는 Swift
- 현재 상태: 시안 B의 작은 창이 있는 [앱 시제품](../prototype/README.md)의 에뮬레이터 [시험](prototype-result.md) 통과, [실제 휴대폰 시험](prototype-test.md) 남음
- Finder 병합이 막힐 때의 대안: 시안 C의 독립 앱 + ADB
- 가장 큰 위험: 케이블이 빠질 때 Finder의 멈춤, 그리고 Finder의 복사 완료와 휴대폰의 저장 완료가 다른 시점이라는 점

## Finder에 넣는 방식

### 한눈에 보는 비교

| 항목 | File Provider | FSKit | macFUSE | 로컬 서버(NFS·WebDAV·SMB) |
| --- | --- | --- | --- | --- |
| Finder 모습 | 사이드바의 위치 [2] | 디스크 볼륨 | 디스크 볼륨 | 네트워크 볼륨 |
| 파일 처리 | 맥에 사본을 두고 동기화 [1] | 읽고 쓸 때마다 휴대폰과 통신 | FSKit과 같음 | FSKit과 같음 |
| 처음 설정 | 앱 설치. 추가 승인 여부 미확인 | 시스템 설정에서 확장 켜기 [6] | 별도 설치. 커널 방식은 복구 모드 설정까지 필요 [9] | 앱이 관리자 암호 없이 연결(이 맥에서 확인) |
| 유료 개발자 계정 | 배포에 필요. 개인 시험은 미확인 | 개발부터 필요 [7] | 우리 앱의 개발에는 불필요, 공증 배포에는 필요 | 개발에는 불필요, 공증 배포에는 필요 |
| 판단 | 제외(Xcode 필요) | 제외(Xcode와 유료 계정 필요) | 제외 | NFS로 결정 |

### File Provider 확장

시스템이 맥 안의 사본을 관리하고, 확장은 그 사본과 원격 저장소를 맞춘다 [1]. 여기서는 휴대폰이 원격 저장소 역할을 한다.

- Finder 모습: 등록한 도메인 하나가 사이드바의 위치 하나 [2]
- 진행 표시: 올리는 중, 올림 완료, 오류 상태와 전체 진행률 API 제공 [3][4]
- 연결 끊김: 도메인을 끊어도 이미 본 내용 탐색 가능, 새 변경은 받지 못함 [5]
- 큰 파일: 맥에 사본이 먼저 생기고 휴대폰 전송은 뒤에서 진행. 앱이 휴대폰 저장 완료를 따로 알려야 함
- 큰 파일 열기: 기본은 전체 내려받기, 일부만 읽는 기능은 별도 구현 [10]
- 맥 저장 공간: 받은 사본만큼 사용. 앱이 사본을 비우도록 요청 가능 [11]
- 파일이 많은 폴더: 이름과 크기부터 나열하고 내용은 나중에 받음 [12]. 공식 속도 수치 확인 못 함
- 할 수 없는 일: 휴대폰을 진짜 디스크처럼 다루는 디스크 유틸리티 작업
- 개발 도구: 애플 예제는 Xcode와 개발팀 지정, 앱 그룹 설정 필요 [2]
- 배포: 유료 계정의 Developer ID 서명과 공증으로 앱스토어 밖 배포 가능 [8][13]

무료 계정도 앱 그룹과 샌드박스 권한은 쓸 수 있다 [7]. 하지만 무료 계정으로 만든 확장을 이 맥에 등록할 수 있는지는 애플 문서에서 확인하지 못했다. 사이드바의 꺼내기 단추, 남은 용량 표시, 휴지통의 정확한 모습도 확인하지 못했다. 시안의 꺼내기 단추와 진행 표시는 목표 모습이다.

### FSKit 파일 시스템 확장

사용자 영역에서 파일 시스템을 만드는 방식이다. macOS 26부터 블록 장치가 아닌 URL도 자원으로 쓸 수 있고, 애플은 USB 위치와 네트워크 주소를 예로 든다 [14]. 형태로는 휴대폰에 맞는다.

- Finder 모습: 일반 볼륨. `FSClient`로 마운트하면 `/Volumes` 아래에 생긴다는 개발자 사례 있음 [15]
- 장점: 맥에 전체 사본을 두지 않는 구조 가능, 복사 진행이 실제 전송에 가까움
- 할 수 없는 일: 현재 판은 자원 하나에 볼륨 하나인 `FSUnaryFileSystem`만 지원 [6]
- 처음 설정: 시스템 설정의 파일 시스템 확장에서 사용자가 직접 켜기 [16]
- 계정: `FSKit Module` 권한은 유료 회원과 Developer ID에만 있고 무료 계정에는 없음 [7]
- 배포: 앱스토어 배포와 호환되는 구조 [6]
- 속도: 애플의 공식 수치 확인 못 함

안정성이 걱정된다. macFUSE 5.5.0은 macOS 26과 27의 FSKit 데이터 손상 문제를 피하는 처리를 넣었다고 밝혔다 [17]. 큰 쓰기 뒤에 속도가 0.1 MiB/s로 떨어진다는 신고도 열려 있다 [18]. 이 신고가 우리 앱에도 생기는지는 확인하지 못했다.

### macFUSE

이미 있는 FUSE 도구를 쓰기 쉬운 방식이다. Android를 마운트하는 `mtp-mount`도 FUSE로 동작한다 [19].

- Finder 모습: 볼륨. FSKit 방식의 `local` 볼륨을 Finder에서 로컬 볼륨으로 표시하고 꺼내는 문제는 5.5.0에서 수정 [17]
- 커널 방식: 성능과 기능이 가장 좋지만 Apple Silicon에서는 복구 모드로 들어가 보안을 낮춰야 함 [9]
- FSKit 방식: 복구 모드 불필요, 커널 방식보다 느리고 일부 기능 없음 [20]
- 할 수 없는 일: 앱 하나만 설치해서 끝내기. macFUSE를 따로 설치해야 함
- 속도: 5.3.0에서 읽기가 최대 15배 빨라졌다는 개발자 발표 있음 [17]. 휴대폰 연결 수치는 확인 못 함
- 배포: 우리 앱에 묶어 배포하는 사용 허락 조건 확인 못 함

사용자에게 보안 설정을 낮추게 하거나 별도 프로그램을 요구하므로 제외한다.

### 로컬 서버를 네트워크 디스크로 연결

앱이 맥 안에서만 열리는 서버를 띄우고 맥이 그 서버에 접속하는 방식이다. rclone은 macOS에서 NFS 서버를 띄워 마운트하는 기능을 실제로 제공한다 [21].

- Finder 모습: 네트워크 볼륨. Finder는 SMB, NFS, WebDAV 서버 연결 지원 [22]
- 장점: 특별한 서명 권한과 Xcode 없이 제작 가능
- 할 수 없는 일: 휴대폰 고유 상태, 파일별 올리기 상태와 오류의 자연스러운 표시
- 큰 파일: NFS 쓰기를 휴대폰의 통째 전송으로 바꾸려고 맥에 임시 보관. 파일 크기만큼 맥의 공간 사용
- 많은 파일: Finder가 파일마다 정보를 물을 수 있어 폴더 목록 보관 필요. 실제 속도 확인 못 함
- 연결 끊김: Finder가 응답을 기다리며 멈출 위험. `soft`와 `deadtimeout` 옵션으로 기다리는 시간 제한 [37][38], 에뮬레이터 시험에서 1.1초 뒤 볼륨이 빠지고 Finder 정상
- 보안: 다른 컴퓨터와 다른 사용자의 접속 차단 필요
- 배포: 서명 없는 앱은 받는 사람이 보안 설정에서 직접 허용해야 함 [23]

셋 가운데 NFS로 정했다. WebDAV와 SMB를 앱에 넣었을 때의 속도와 호환성은 확인하지 못했다.

## 휴대폰과 통신하는 방식

### 한눈에 보는 비교

| 항목 | ADB | MTP | 도우미 앱 |
| --- | --- | --- | --- |
| 휴대폰 준비 | USB 디버깅 켜기와 컴퓨터 허용 [24] | USB 용도를 파일 전송으로 선택 [27] | 앱 설치와 전체 파일 접근 허용 |
| 이름 바꾸기·새 폴더·삭제 | 휴대폰 셸 명령으로 가능 | 규격과 기기 구현으로 가능 [28] | 앱이 직접 구현 |
| 다른 프로그램과의 충돌 | adb 서버를 함께 사용 | 한 번에 한 프로그램, 맥의 `ptpcamerad`와 충돌 [29] | 설계에 따라 다름 |
| 큰 파일 속도 | 믿을 만한 공식 수치 확인 못 함 | 1GB 넣기 4.2~7.5초 사례 [29] | 구현 전에는 알 수 없음 |
| 판단 | 권장 | 비교 대상 | 나중에 검토 |

### ADB

주인이 USB 디버깅을 켜도 된다고 정해 기본 방식으로 삼는다. 처음 한 번은 빌드 번호를 7번 눌러 개발자 옵션을 열고, USB 디버깅을 켠 뒤 이 컴퓨터를 허용한다 [24][25].

- 기본 기능: 파일 넣기와 가져오기, 폴더 목록, 파일 정보 [26]
- 큰 파일: 4GB가 넘는 크기는 새 규격(v2)의 요청 사용 필요. 압축 전송도 v2에서 지원 [26]
- 파일이 많은 폴더: 폴더 하나의 이름, 크기, 날짜를 한 요청으로 받음 [26]. 실제 속도 확인 못 함
- 전송 중단: 기본 전송 규격에 이어받기 요청 없음. 중단된 파일은 처음부터 다시 보내는 설계
- 할 수 없는 일: 다른 앱의 전용 저장 공간 전체 접근. `Android/data` 접근 범위는 기기에서 확인 필요
- 변경 감지: 휴대폰에서 바뀐 파일을 알려 주는 요청이 전송 규격에 없음. 폴더를 열 때 다시 읽는 설계 필요
- 보안: 허용한 컴퓨터는 파일 외에 휴대폰 셸도 사용 가능. 앱에서 용도와 해제 방법 안내 필요
- 배포: 구글 SDK 약관은 SDK 재배포를 제한 [30]. 설치된 adb를 찾거나, 오픈소스 adb의 사용 허락을 따로 검토

이 맥의 `~/Library/Android/sdk/platform-tools/adb`를 시제품에 쓸 수 있다. 최근 릴리스 기록에는 macOS의 USB 처리 방식이 판마다 바뀐 내용이 있어 [31], 앱이 확인한 adb 판을 정해 두는 편이 안전하다. 이 맥에 설치된 판은 함께 든 정보 파일 기준으로 37.0.3이다.

한글 파일 이름은 맥과 휴대폰의 글자 조합 방식이 다를 수 있다. 앱에서 한 방식으로 맞추고 같은 이름을 비교해야 한다. 휴대폰 사진 앱에 새 파일이 바로 나타나는지도 확인이 필요하다.

### MTP

USB 디버깅 없이 쓸 수 있다는 점이 가장 큰 장점이다. 안드로이드의 MTP 서버는 넣기, 가져오기, 삭제, 이동, 복사와 일부 수정을 지원한다 [28].

- 속도 사례: Pixel 9 Pro XL과 M1 Max에서 1GB 넣기 `mtp-rs` 4.2초, `libmtp` 7.5초 [29]
- 많은 파일 사례: Galaxy S23 Ultra의 3,248개 폴더 목록 0.40초 [29]
- 전체 훑기 사례: 폴더 약 2천 개, 파일 약 2만 개에 9분 [29]
- 맥과의 충돌: 내장 `ptpcamerad`가 기기를 먼저 잡아 다른 앱의 접속을 막는 문제 [29]
- 할 수 없는 일: 비어 있지 않은 폴더를 한 번에 삭제하기(`mtp-rs` 기준) [29]
- 잠긴 화면: 일부 기기는 파일과 저장소가 없는 것처럼 응답 [32]

충돌을 피하려고 맥의 기본 프로그램을 계속 끄거나 비활성화하는 방법은 쓰지 않는 것이 좋다. 위 속도는 라이브러리 개발자의 측정값이며 이 맥의 값이 아니다.

### 휴대폰 도우미 앱

휴대폰에 앱을 설치하고 USB로 직접 통신하는 방식이다. 변경 알림, 미리보기, 이어받기를 직접 설계할 수 있지만 맥 앱과 안드로이드 앱을 둘 다 만들어야 한다.

- 권한: Android 11 이상에서 전체 파일 접근을 사용자가 직접 허용 [33]
- 할 수 없는 일: 전체 파일 접근을 받아도 다른 앱의 전용 폴더 접근 불가 [33]
- 구글 플레이 배포: 전체 파일 접근의 용도 신고와 승인 필요 [34]
- 플레이 밖 배포: 인증된 안드로이드 기기 전반에서 2027년부터 개발자 확인 절차 확대 [35]
- 속도와 많은 파일 처리: 구현에 달려 있어 미리 알 수 없음

첫 판에는 넣지 않는다. ADB만으로 변경 감지나 미리보기가 부족하다고 확인되면 다시 검토한다.

## 이 맥에서 필요한 준비

현재 macOS는 27.2.1이고 Command Line Tools만 있으며 쓸 수 있는 서명 인증서는 0개다. SDK 안에 File Provider와 FSKit 프레임워크는 들어 있지만, `xcodebuild`는 Xcode에만 포함된다 [36]. Command Line Tools만으로 확장을 만들어 등록하는 방법은 확인하지 못했다. 그래서 확장이 필요 없는 NFS로 간다.

- NFS 시제품: Command Line Tools의 Swift로 제작, 에뮬레이터로 실행 확인
- 맥북으로 옮기기: Apple 칩과 Intel을 합친 실행 파일 하나와 구글의 Platform-Tools
- 다른 사람에게 배포: 유료 계정, Developer ID 인증서, 공증 필요 [8][13]

## AI 제어 설계

Hossam Repo Sync와 Hossam SoriAmp처럼 앱 실행 파일에 `mcp` 명령을 두고, AI 프로그램이 이를 실행하는 방식으로 맞춘다. 시제품에 명령줄과 MCP를 넣었고 둘은 같은 코드를 부른다. 앱이 켜져 있으면 앱의 연결을 함께 쓴다. 사용자의 AI 프로그램에는 아직 등록하지 않았다.

| 일 | MCP 도구 | 명령줄 | 확인 |
| --- | --- | --- | --- |
| 기기 목록 | `hafs_list_devices` | `devices` | 없음 |
| 폴더 보기 | `hafs_list_files` | `ls [폴더]` | 없음 |
| 넣기 | `hafs_push` | `push <맥 파일>... <폴더>` | 덮어쓸 때 `overwrite` |
| 가져오기 | `hafs_pull` | `pull <경로>... <맥 폴더>` | 덮어쓸 때 `overwrite` |
| 이름 바꾸기와 옮기기 | `hafs_move` | `mv <경로> <새 경로>` | 없음, 덮어쓰기 거절 |
| 새 폴더 | `hafs_make_folder` | `mkdir <폴더>` | 없음 |
| 삭제(보관함으로) | `hafs_delete` | `rm <경로>...` | 항상 `confirm`, AI는 앱에서 사람이 확인 |
| 보관함 보기 | `hafs_list_deleted` | `trash` | 없음 |
| 되돌리기 | `hafs_restore` | `restore <묶음>` | 없음, 덮어쓰기 거절 |
| Finder 볼륨 상태 | `hafs_volume_status` | `status` | 없음 |

- 명령줄 관례: 기계가 읽는 `--json`, 묻느라 멈추지 않는 실행, 결과별 종료 코드
- 이름이 겹칠 때: 기본은 덮어쓰지 않고 이유 반환
- 확인이 필요할 때: 지울 대상과 파일 수를 알려 주고 멈춤. AI의 삭제와 덮어쓰기는 앱에 확인 화면을 띄우고 답할 때까지 대기
- 취소나 무응답: 삭제와 덮어쓰기 실행 안 함
- 도구 표시: 읽기 전용과 되돌릴 수 없는 작업을 MCP 주석으로 구분

Repo Sync의 이력 초기화는 AI가 `confirm: true`를 넘기면 실행된다. 이 앱은 사람이 화면에서 눌러야 하므로 더 엄격하고, 앱이 꺼져 있으면 거절한다. 단, 셸을 쓸 수 있는 AI가 `hafs rm --confirm`이나 adb를 직접 실행하면 이 확인을 거치지 않는다.

## 결정한 방식

로컬 NFS 서버와 ADB를 묶는다. Xcode와 서명 권한 없이 Finder 안에 휴대폰을 넣을 수 있기 때문이다. 대신 File Provider가 주는 파일별 전송 상태를 Finder에 표시할 수 없고, 응답이 늦거나 끊길 때의 처리를 직접 만들어야 한다.

시안 B의 작은 창이 그 빈자리를 채운다. Finder에서 복사가 끝나도 휴대폰 전송은 계속될 수 있어, 실제 완료와 케이블을 뽑아도 되는 때를 보여 줄 자리가 필요하다. 시안의 사이드바 표시와 꺼내기 단추는 목표 모습이며 시험에서 확인한다.

### 실제 휴대폰으로 확인할 것

관리자 암호 없는 마운트, Finder 작업, 끊김, 4GB가 넘는 파일, 파일 2천 개 폴더는 에뮬레이터에서 통과했다. 아래는 휴대폰이 있어야만 알 수 있다. 앞의 3개는 [시험 계획](prototype-test.md)에 넣었다.

1. 케이블을 실제로 뽑았을 때 Finder의 반응
2. 새 사진이 휴대폰의 갤러리에 나타나는 시점
3. USB 전송 속도
4. 제조사 Android의 파일 이름 규칙과 `Android/data` 접근 범위

## 확인하지 못한 점

- Finder 사이드바에 볼륨이 저절로 나타나는지. AppleScript의 디스크 목록에는 나타남
- 다른 macOS 판에서의 동작. 시험은 27.2.1에서만 함
- macOS 27.2.1의 Finder에 나타나는 꺼내기 단추, 용량, 휴지통의 실제 모습
- 주인 휴대폰의 기종, Android 판, USB 속도와 ADB 전송 속도
- USB 디버깅을 켰을 때 은행이나 회사 앱의 제한 여부
- 오픈소스 adb를 우리 앱에 넣어 배포할 때의 전체 조건

## 출처

1. [애플, Replicated File Provider extension](https://developer.apple.com/documentation/fileprovider/replicated-file-provider-extension)
2. [애플, Synchronizing files using file provider extensions](https://developer.apple.com/documentation/fileprovider/synchronizing-files-using-file-provider-extensions)
3. [애플, NSFileProviderItemProtocol](https://developer.apple.com/documentation/fileprovider/nsfileprovideritemprotocol)
4. [애플, globalProgress(for:)](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/globalprogress(for:))
5. [애플, disconnect(reason:options:completionHandler:)](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/disconnect(reason:options:completionhandler:))
6. [애플, FSKit](https://developer.apple.com/documentation/fskit)
7. [애플, Supported capabilities (macOS)](https://developer.apple.com/help/account/reference/supported-capabilities-macos/)
8. [애플, Notarizing macOS software before distribution](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
9. [macFUSE, Getting Started](https://github.com/macfuse/macfuse/wiki/Getting-Started)
10. [애플, NSFileProviderPartialContentFetching](https://developer.apple.com/documentation/fileprovider/nsfileproviderpartialcontentfetching)
11. [애플, evictItem(identifier:completionHandler:)](https://developer.apple.com/documentation/fileprovider/nsfileprovidermanager/evictitem(identifier:completionhandler:))
12. [애플, fetchContents(for:version:request:completionHandler:)](https://developer.apple.com/documentation/fileprovider/nsfileproviderreplicatedextension/fetchcontents(for:version:request:completionhandler:))
13. [애플, 회원 종류별 비교](https://developer.apple.com/support/compare-memberships/)
14. [애플, FSGenericURLResource](https://developer.apple.com/documentation/fskit/fsgenericurlresource)
15. [애플 개발자 포럼, FSKit 글 모음(개발자 사례)](https://developer.apple.com/forums/tags/fskit)
16. [애플, Building a passthrough file system](https://developer.apple.com/documentation/fskit/building-a-passthrough-file-system)
17. [macFUSE 릴리스 기록](https://github.com/macfuse/macfuse/releases)
18. [macFUSE 이슈 1246](https://github.com/macfuse/macfuse/issues/1246)
19. [mtp-mount](https://github.com/vdavid/mtp-mount)
20. [macFUSE, FUSE Backends](https://github.com/macfuse/macfuse/wiki/FUSE-Backends)
21. [rclone nfsmount](https://rclone.org/commands/rclone_nfsmount/)
22. [애플, Mac에서 서버에 연결하기](https://support.apple.com/guide/mac-help/mchlp3015/mac)
23. [애플, Mac에서 안전하게 앱 열기](https://support.apple.com/en-us/102445)
24. [안드로이드, Android Debug Bridge](https://developer.android.com/tools/adb)
25. [안드로이드, 개발자 옵션 설정](https://developer.android.com/studio/debug/dev-options)
26. [AOSP, adb 파일 전송 규격](https://android.googlesource.com/platform/packages/modules/adb/+/refs/heads/main/file_sync_protocol.h)과 [설명 문서](https://android.googlesource.com/platform/packages/modules/adb/+/refs/heads/main/docs/dev/sync.md)
27. [구글, 컴퓨터와 안드로이드 기기 간 파일 옮기기](https://support.google.com/android/answer/9064445)
28. [AOSP, MtpServer.cpp](https://android.googlesource.com/platform/frameworks/av/+/refs/heads/main/media/mtp/MtpServer.cpp)
29. [mtp-rs 설명과 측정 결과](https://docs.rs/crate/mtp-rs/latest/source/README.md)
30. [안드로이드 SDK 약관](https://developer.android.com/studio/terms)
31. [안드로이드 SDK Platform-Tools 릴리스 기록](https://developer.android.com/tools/releases/platform-tools)
32. [libmtp README](https://github.com/libmtp/libmtp/blob/master/README)
33. [안드로이드, 저장소의 모든 파일 관리](https://developer.android.com/training/data-storage/manage-all-files)
34. [구글 플레이, 전체 파일 접근 권한 정책](https://support.google.com/googleplay/android-developer/answer/10467955)
35. [안드로이드, 개발자 확인](https://developer.android.com/developer-verification)
36. [애플, Installing the command-line tools](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools)
37. [애플, macOS NFS 클라이언트 소스](https://github.com/apple-oss-distributions/NFS/blob/main/kext/nfs_socket.c)
38. [애플, mount_nfs 소스](https://github.com/apple-oss-distributions/NFS/blob/main/mount_nfs/mount_nfs.c)
