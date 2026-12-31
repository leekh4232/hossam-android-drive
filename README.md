# 말랑말랑 Andrive

안드로이드 기기를 USB로 꽂으면 그 안의 파일을 맥 Finder의 폴더(`~/hafs/Phone`)로 보여 주는 macOS 앱임. 휴대폰과 태블릿에서 쓰며, 기기에 따로 설치할 앱은 없음

- 소개 페이지: <https://hossam.kr/apps/mallang-andrive/>
- 그림으로 따라 하는 사용법: <https://hossam.kr/apps/mallang-andrive/manual.html>
- 앱에서 사용법 열기(0.1.1부터): 화면 맨 위의 「도움말」 > 「말랑말랑 Andrive 사용법」, 또는 메뉴 막대의 케이블 모양 아이콘 > 「사용법」
- 내려받기: [최신 릴리스](https://github.com/leekh4232/mallang-andrive/releases/latest)

![파일을 보내는 중인 앱 창](docs/app/transfer-light.png)

## 하는 일

- Finder에서 파일 넣기, 가져오기, 이름 바꾸기, 새 폴더, 삭제
- 끼운 SD 카드를 볼륨 맨 위의 「SD 카드 1234-ABCD」 폴더로 표시. 뒤의 번호는 카드마다 다름
- 기기에 실제로 저장이 끝났는지와 케이블을 뽑아도 되는 때 표시
- 전송 중 케이블이 빠졌을 때 남은 파일을 맥에 보관하고, 다시 꽂으면 이어서 보내기
- 숨은 항목이 든 폴더를 앱에서 골라 넣기
- 지운 파일을 기기의 보관함에 두고 되돌리기. 기기에 저장되기 전에 지운 파일은 제외
- 터미널 명령 `andrive`와 AI 프로그램용 MCP 서버
- 창을 닫으면 Dock에서 사라지고 메뉴 막대에서 계속 동작

## 필요한 것

- Apple 칩 맥, Intel 맥은 지원하지 않음
- macOS 13 이상. 27.2.1에서만 확인
- 데이터 전송이 되는 USB 케이블
- USB 디버깅을 켠 안드로이드 기기
- 구글의 `adb`. **앱에 들어 있지 않으므로 따로 설치 필요.** 앱을 Homebrew로 설치하면 함께 설치

### adb 설치

[Homebrew](https://brew.sh)가 있으면 아래 명령으로 설치함

```sh
brew install --cask android-platform-tools
```

Homebrew를 쓰지 않으면 [SDK Platform-Tools](https://developer.android.com/tools/releases/platform-tools)를 받아 푼 `platform-tools` 폴더를 앱 옆에 둠. Android Studio가 설치한 `~/Library/Android/sdk/platform-tools/adb`도 저절로 찾음

### USB 디버깅

1. 기기 설정의 「휴대전화 정보」나 「태블릿 정보」(소프트웨어 정보)에서 「빌드 번호」 7번 누르기
2. 설정에 생긴 개발자 옵션에서 「USB 디버깅」 켜기
3. 케이블을 꽂고 기기에 뜬 질문에서 「허용」 누르기

USB 디버깅을 허용한 컴퓨터는 기기의 파일과 설정을 다룰 수 있음. 본인 컴퓨터에서만 허용해야 함

## 설치

### Homebrew로 설치

맥에서 권장하는 방법임. [Homebrew](https://brew.sh/)가 없으면 터미널에서 아래 명령으로 먼저 설치하고, 끝에 나오는 「Next steps」의 명령까지 실행함

```sh
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
```

이어서 앱을 설치함. 서명이 없는 앱이라 처음 열기 전에 둘째 명령을 한 번 실행함. 이 명령은 macOS의 확인 절차를 건너뛰므로 이 방법으로 받은 앱에만 써야 함. 앱이 쓰는 `adb`도 함께 설치됨

```sh
brew install --cask leekh4232/tap/mallang-andrive
xattr -dr com.apple.quarantine "/Applications/말랑말랑 Andrive.app"
```

직접 받은 앱이 「응용 프로그램」 폴더에 있으면 설치가 멈춤. 앱을 끝내고 휴지통으로 옮긴 뒤 다시 설치함. 설정은 남음

### 업데이트와 삭제

- 맥 업데이트: 앱을 끝낸 뒤 `brew update`, `brew upgrade --cask mallang-andrive` 실행. 맥이 다시 막으면 `xattr` 명령 재실행
- 맥 삭제: `brew uninstall --cask mallang-andrive`

지우기 전에 「로그인할 때 열기」를 끄고 앱을 끝냄. 설정은 지워지지 않음

0.1.8 이하에서 올릴 때는 아래 순서로 함. 설정과 보내지 못한 파일은 그대로 이어짐

1. 앱의 「설정」에서 「로그인할 때 열기」를 끄고 앱 끝내기
2. Homebrew로 설치했으면 위의 맥 업데이트 명령 실행. 믿을 수 없는 저장소라는 안내가 나오면 `brew trust --cask leekh4232/tap/mallang-andrive`를 실행하고 다시 하기. 직접 내려받았으면 「응용 프로그램」의 `Hossam Android Drive.app`을 지우고 새로 내려받기
3. 「로그인할 때 열기」를 쓰던 경우 새 앱에서 다시 켜기
4. 터미널 별칭과 AI 프로그램의 설정에 적은 앱 경로를 아래 「터미널에서 쓰기」와 「AI 프로그램에 연결」의 경로로 바꾸기. AI 프로그램에 `hossam-android-drive`로 넣은 항목은 지우기

### 직접 내려받기

1. 릴리스의 `Mallang-Andrive-0.2.0.zip`을 풀어 「응용 프로그램」 폴더로 이동
2. 앱 열기. 애플의 공증을 받지 않아 처음에는 macOS가 막음
3. 시스템 설정의 「개인정보 보호 및 보안」에서 「그래도 열기」 선택

앱을 열면 **꽂혀 있는 기기의 공용 저장 공간(`/sdcard`) 전체에 저절로 연결함**. 창을 닫아도 메뉴 막대에서 계속 켜져 있으며, 끝내려면 메뉴 막대의 케이블 모양 아이콘에서 「종료」를 누름

### SD 카드

내장 저장 공간의 폴더는 그대로 있고, 끼운 SD 카드가 그 옆에 폴더 하나로 더 보임. 카드가 없으면 이 폴더도 없음. Finder, 「폴더 넣기」, 명령줄, AI에서 모두 같은 폴더로 씀

- 대상: FAT32나 exFAT으로 포맷한 카드. FAT32에서만 확인. FAT32 카드에는 4GB 이상 파일을 넣지 못함. 내장 저장 공간으로 합쳐 쓰는 카드는 제외
- 남은 용량: 앱 창에 내장 저장 공간과 따로 표시. Finder가 보이는 볼륨의 용량은 내장 저장 공간의 값
- 지운 파일: 그 카드의 보관함으로 이동. 카드를 빼면 보관함 목록에서도 빠짐
- 내장 저장 공간과 카드 사이의 옮기기: 바로 옮기지 못하므로 복사한 뒤 원래 것 삭제
- 카드 폴더 자체의 이름 바꾸기와 삭제: 거절
- 카드가 빠지거나 쓰기가 거부될 때: 카드로 보내던 파일만 실패하고 맥에 보관

**Finder는 내장 저장 공간의 남은 용량보다 큰 파일을 카드에 넣지 않음.** 이런 파일은 카드의 남은 용량을 보는 「폴더 넣기」나 `andrive push`로 넣음

## 케이블을 뽑기 전

**Finder의 복사가 끝난 것은 기기에 저장이 끝난 것이 아님.** Finder는 맥의 임시 보관까지만 알고, 앱이 뒤이어 기기로 보냄

- 확인: 앱의 「전송」이나 `andrive status`
- 꺼내기: 앱이나 메뉴 막대의 「꺼내기」 또는 `andrive stop`
- 저장 완료의 뜻: 보낸 내용을 기기의 저장 장치에서 다시 읽어 원본과 같은 것을 확인한 상태
- 보내지 못한 파일: `~/hafs/unsent`에 보관. 다시 꽂은 뒤 앱의 「이어서 보내기」나 `andrive resend`로 전송
- 다 복사되지 않았을 수 있는 파일: 복사 도중에 연결이 끝난 파일. `~/hafs/unsent`에서 이름 끝에 「다 복사되지 않았을 수 있음」이 붙은 폴더에 따로 보관하고 이어서 보내지 않음. 원본과 견주어 본 뒤 다시 넣기
- 앱이 갑자기 끝났을 때: 다음에 켜면 남은 파일을 `~/hafs/unsent`로 옮기고 앱에 알림
- 맥의 공간: 기기로 보내기 전에 맥에 잠시 보관하므로 넣을 크기에 500MB를 더한 여유 필요. 모자라면 복사를 멈추고 알림. 가져올 때도 파일 하나만큼의 사본과 여유 공간(10MB 미만은 50MB, 그 밖은 500MB) 필요
- **보관함의 예외**: 기기에 저장되기 전에 볼륨에서 지운 파일은 보관함에 들어가지 않고 바로 사라짐

## 터미널에서 쓰기

앱 안에 든 실행 파일을 그대로 씀. 아래처럼 별칭을 두면 `andrive`로 짧게 부를 수 있음

```sh
alias andrive='"/Applications/말랑말랑 Andrive.app/Contents/MacOS/andrive"'
```

실행 파일 옆의 `hafs`도 같은 명령임. 앱이 켜져 있으면 앱의 연결을 함께 쓰고, 꺼져 있으면 직접 연결함. 경로는 `/sdcard` 기준이며, SD 카드는 `"SD 카드 1234-ABCD/DCIM"`처럼 씀

```sh
andrive status                           # 저장이 끝났는지, 보내지 못한 파일이 있는지
andrive resend                           # 보내지 못한 파일 다시 보내기
andrive stop                             # 남은 전송을 마치고 꺼내기
andrive ls DCIM --limit 20
andrive push ~/Downloads/a.pdf Download
andrive pull DCIM/Camera ~/Desktop
andrive rm Download/a.pdf --confirm      # 보관함으로 이동
andrive trash                            # 보관함 보기
andrive login on                         # 로그인할 때 앱 열기. off, status도 사용
```

모든 명령은 `andrive help`에 있음. `--json`을 붙이면 기계가 읽는 결과가 나옴

## AI 프로그램에 연결

MCP를 지원하는 AI 프로그램에 아래 설정을 넣음

```json
{
  "mcpServers": {
    "mallang-andrive": {
      "command": "/Applications/말랑말랑 Andrive.app/Contents/MacOS/andrive",
      "args": ["mcp"]
    }
  }
}
```

- 삭제와 덮어쓰기: 앱 창에서 사람이 단추를 눌러야 실행. 앱이 꺼져 있으면 거절
- AI 제어 끄기: 앱의 「설정」에서 「AI 제어 허용」 끄기. 끄면 기기 목록과 상태도 알려 주지 않음
- **막지 못하는 것**: 셸을 쓸 수 있는 AI가 `andrive rm --confirm`이나 `adb`를 직접 실행하는 경우

## 막아 둔 것

아래 파일은 목록에 없고, 경로를 직접 적어도 읽기, 쓰기, 이름 바꾸기, 삭제가 모두 거절됨. Finder, 명령줄, AI가 같은 제한을 받으며 푸는 설정은 없음

- 공용 저장 공간 밖의 시스템 폴더
- 내장 저장 공간과 SD 카드의 맨 위 `Android` 폴더. 메신저가 `Android/media`에 저장한 사진과 파일 포함
- 안드로이드가 SD 카드 맨 위에 만드는 `LOST.DIR` 폴더
- 점으로 시작하는 숨은 항목
- 바로 가기(심볼릭 링크)

**숨은 항목이 든 맥 폴더(예: `.git`)를 Finder로 넣으면 멈추고, 앱이 까닭을 알려 줌.** 이런 폴더는 앱의 「폴더 넣기」로 넣음. 앱은 Finder가 복사하는지 옮기는지 알 수 없음. 숨은 항목만 빼고 성공했다고 답하면, 옮길 때 Finder가 맥의 원본을 지울 수 있음. 바로 가기가 든 폴더도 같음. 이름에 `" * : < > ? \ |`가 있거나 255바이트(한글만 쓰면 85자)를 넘으면 맥에서 이름을 바꾼 뒤 넣음.

### 폴더 넣기

앱의 「기기」에서 「폴더 넣기」를 눌러 맥의 폴더를 고르고, 기기의 넣을 자리를 정함. 터미널의 `andrive push`와 같은 동작임

![기기의 넣을 자리를 정하는 앱 창](docs/app/folder-light.png)

- 숨은 항목과 바로 가기만 빼고 복사한 뒤 뺀 개수 알림. 숨은 폴더는 안에 든 파일 수와 관계없이 1개로 셈
- 맥의 원본은 옮기거나 지우지 않음
- 같은 이름의 파일이 있으면 덮어쓰기 전에 앱에서 확인
- 도중에 취소하거나 끊기면 먼저 저장된 파일은 기기에 남음. 나머지는 `~/hafs/unsent`에 따로 두지 않으므로 다시 넣기

## 연결되지 않을 때

- 기기 화면의 허용 질문 확인. 보이지 않으면 케이블 다시 꽂기
- **Parallels 같은 가상 컴퓨터가 USB 기기를 차지했는지 확인**. 그동안은 adb와 앱에 기기가 보이지 않음. 가상 컴퓨터의 USB 설정에서 기기를 맥으로 돌려놓기
- 충전만 되는 케이블인지 확인
- 볼륨이 멈췄을 때 `andrive stop --force`

## 확인한 것과 확인하지 못한 것

자세한 값은 [시험 결과](docs/test-results.md)에 있음

- 실제 기기에서 확인: 갤럭시 탭(Android 16)의 시험 폴더에서 넣기, 가져오기, 이름 바꾸기, 삭제, 되돌리기, 2GB 전송 중 케이블 뽑기와 이어서 보내기. 공용 저장 공간 전체에 연결한 채 앱의 「폴더 넣기」와 덮어쓰기 확인, 도중 취소, 넣는 중 꺼내기. 끼운 SD 카드(FAT32)에서 보기, 넣기, 가져오기, 이름 바꾸기, 삭제, 되돌리기
- 에뮬레이터에서만 확인: 시스템 파일 막기, 메뉴 막대와 창, AI 확인, 「폴더 넣기」의 도중 끊김
- 확인하지 못함: exFAT 카드, 연결한 채 카드를 빼거나 끼우기, 카드의 쓰기 거부, Finder에서 내장 저장 공간과 카드 사이로 옮기기, 실제 로그인으로 저절로 열리는 동작, 다른 제조사의 기기, 다른 macOS 판, 맥이 잠들었다 깨어날 때

## 빌드

Xcode 없이 Command Line Tools만 있으면 됨

```sh
xcode-select --install   # Command Line Tools가 없을 때만
./build.sh
```

- `dist/말랑말랑 Andrive.app`: Apple 칩용 앱
- `dist/Mallang-Andrive-0.2.0.zip`: 내려받기용 압축 파일. 서명과 실행 권한 유지
- 이름과 판 번호: `Sources/andrive/Hub.swift`의 `appName`, `appVersion`

## 라이선스

누구나 무료로 쓸 수 있고, GNU Affero General Public License 3.0(`AGPL-3.0`)으로 배포함. 전문은 [`LICENSE`](LICENSE)에 있음. 고친 판을 배포하거나 네트워크 서비스로 제공하면 그 소스 코드도 같은 라이선스로 공개해야 함

외부 라이브러리는 쓰지 않음

## 더 읽을 문서

- [동작 원리와 한계](docs/internals.md)
- [시험 결과](docs/test-results.md)
- [방식을 고른 까닭](docs/feasibility.md)
- [화면 시안](design/index.html)
