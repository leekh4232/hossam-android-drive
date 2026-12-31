#!/usr/bin/env python3
"""창, 메뉴 막대, 저장 상태, 숨은 항목 거절을 보고, 문서에 쓰는 앱 화면 그림을 만든다.

사용법: python3 -I tests/window.py <에뮬레이터 번호> [창 그림을 둘 폴더] [names|screens|tray|refused|folder|folder-light ...]
먼저 build.sh로 앱을 만든다. 그림에 시험 폴더 문구가 없도록 에뮬레이터의 /sdcard 전체에 연결하므로 에뮬레이터만 받는다.
번들 ID를 바꾼 사본과 따로 둔 홈 폴더를 써서, 설치해 쓰고 있는 앱과 그 설정을 건드리지 않는다. 창 그림은 우리 창 하나만 찍는다.
"""
import glob, hashlib, json, os, plistlib, signal, subprocess, sys, tempfile, time, unicodedata

SERIAL = sys.argv[1]
if not SERIAL.startswith("emulator-"): sys.exit("에뮬레이터에서만 시험합니다.")
SHOTS = os.path.abspath(sys.argv[2]) if len(sys.argv) > 2 else None
PARTS = sys.argv[3:] or ["names", "screens", "tray", "refused", "folder"]
HERE = os.path.dirname(os.path.abspath(__file__))
NAME, VERSION, DEVICE = "말랑말랑 Andrive", "0.2.0", "예시 태블릿"
BUILT = os.path.abspath(f"{HERE}/../dist/{NAME}.app")
ZIP = os.path.abspath(f"{HERE}/../dist/Mallang-Andrive-{VERSION}.zip")
ADB = os.path.expanduser("~/Library/Android/sdk/platform-tools/adb")
HOME = os.path.expanduser("~/hafs-test-home"); POINT = f"{HOME}/hafs/Phone"; SUPPORT = f"{HOME}/Library/Application Support/hafs"
ENV = {**os.environ, "CFFIXED_USER_HOME": HOME}
FOLDER = "hafs-window"; ROOT = f"/sdcard/{FOLDER}"
WORK = tempfile.mkdtemp(prefix="hafs-", dir="/tmp")
APP = f"{WORK}/{NAME}.app"; HAFS = f"{APP}/Contents/MacOS/andrive"; TEST_ID = "io.github.leekh4232.hossam-android-drive.test"
REGULAR, ACCESSORY = "0", "1" # Dock에 보임, 보이지 않음
passed = failed = 0
pid = None
SILENT = {"phase": "응답 없음", "approvals": [], "trash": [], "activity": [], "unsent": -1, "resending": False, "progress": {"waiting": -1, "finished": 0, "fraction": 0, "items": []}}

TOOL = """import AppKit
let a = CommandLine.arguments, pid = pid_t(a[2])!
func value(_ e: AXUIElement, _ k: String) -> AnyObject? { var v: AnyObject?; AXUIElementCopyAttributeValue(e, k as CFString, &v); return v }
func children(_ e: AXUIElement) -> [AXUIElement] { value(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
func role(_ e: AXUIElement) -> String { value(e, kAXRoleAttribute) as? String ?? "" }
func names(_ e: AXUIElement) -> [String] { [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { value(e, $0) as? String } }
func all(_ e: AXUIElement) -> [AXUIElement] { [e] + children(e).flatMap(all) }
func press(_ e: AXUIElement?) { print(e.map { AXUIElementPerformAction($0, kAXPressAction as CFString) == .success ? "누름" : "실패" } ?? "없음") }
let app = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(app, 3)
let windows = value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
switch a[1] {
case "press": press(windows.flatMap(all).first { role($0) == "AXButton" && names($0).contains(a[3]) && value($0, kAXEnabledAttribute) as? Bool == true })
case "close": press(windows.first.flatMap { value($0, kAXCloseButtonAttribute) }.map { $0 as! AXUIElement })
case "texts": windows.flatMap(all).flatMap(names).forEach { print($0) }
case "menu":
    // 메뉴를 열면 닫힐 때까지 답하지 않으므로 짧게 기다리고 넘어간다.
    guard let bar = value(app, "AXExtrasMenuBar"), let icon = children(bar as! AXUIElement).first else { print("없음"); break }
    AXUIElementSetMessagingTimeout(icon, 0.5)
    AXUIElementPerformAction(icon, kAXPressAction as CFString)
    usleep(500_000)
    let items = all(icon).filter { role($0) == "AXMenuItem" }
    if a.count > 3 { press(items.first { names($0).contains(a[3]) }) } else {
        items.forEach { print(names($0).first ?? "", value($0, kAXEnabledAttribute) as? Bool == true ? "" : "(끔)") }
        all(icon).first { role($0) == "AXMenu" }.map { _ = AXUIElementPerformAction($0, kAXCancelAction as CFString) }
    }
case "front": // 앱을 맨 앞으로 가져오고, 그 전에 앞에 있던 앱의 번호와 결과를 알린다. 다른 창은 그대로 둔다.
    func front() -> pid_t { RunLoop.main.run(until: Date().addingTimeInterval(0.1)); return NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0 }
    let before = front()
    for _ in 0..<20 where front() != pid {
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        NSRunningApplication(processIdentifier: pid)?.activate()
    }
    print(before, front() == pid ? "앞" : "뒤")
case "dock": print(NSRunningApplication(processIdentifier: pid)?.activationPolicy.rawValue ?? -1)
case "window":
    for w in CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
    where w[kCGWindowOwnerPID as String] as? pid_t == pid && w[kCGWindowLayer as String] as? Int == 0 && (w[kCGWindowBounds as String] as! [String: Double])["Height"]! > 400 { print(w[kCGWindowNumber as String]!) }
default: // open: 로그인 항목으로 연 것처럼, 또는 사용자가 연 것처럼 연다. 로그인 항목에 등록하지 않는다.
    let c = NSWorkspace.OpenConfiguration()
    (c.arguments, c.environment) = (Array(a.dropFirst(6)), ["CFFIXED_USER_HOME": a[4]])
    if a[5] == "login" {
        let e = NSAppleEventDescriptor(eventClass: kCoreEventClass, eventID: kAEOpenApplication, targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        e.setParam(NSAppleEventDescriptor(enumCode: OSType(keyAELaunchedAsLogInItem)), forKeyword: AEKeyword(keyAEPropData))
        c.appleEvent = e
    }
    NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: a[3]), configuration: c) { app, _ in print(app?.processIdentifier ?? 0); exit(0) }
    RunLoop.main.run(until: Date().addingTimeInterval(20))
}
"""


def check(name, good, detail=""):
    global passed, failed
    passed, failed = passed + bool(good), failed + (not good)
    print(("통과  " if good else "실패  ") + name + (f"  {detail}" if not good else ""), flush=True)

def sh(*args, timeout=60):
    try: return subprocess.run(args, capture_output=True, text=True, errors="replace", timeout=timeout, env=ENV).stdout
    except subprocess.TimeoutExpired: return "시간 초과"
def shell(command): return sh(ADB, "-s", SERIAL, "shell", command)
def hafs(*args): # 앱이 죽어 있으면 직접 연결하므로, 파일을 다루는 명령에는 늘 --serial을 붙인다.
    return sh(HAFS, *args, timeout=120)
def state():
    try: return json.loads(hafs("status", "--json"))
    except ValueError: return SILENT # 답이 늦어도 시험이 중간에 멈추지 않게 한다.
def ended(process, timeout=30):
    try: return process.wait(timeout) == 0
    except subprocess.TimeoutExpired: return False
def ui(command, *args): return sh(f"{WORK}/tool", command, str(pid), *args).strip()
def press(name): return wait(lambda: ui("press", name) == "누름", 5)
def mounted(): return f" on {POINT} (nfs" in sh("/sbin/mount")
def digest(path): return hashlib.sha256(open(path, "rb").read()).hexdigest()
def busy(): return any(i["state"] == "run" and i["done"] > 0 for i in state()["progress"]["items"])

def wait(condition, timeout=20):
    end = time.time() + timeout
    while time.time() < end:
        if condition(): return True
        time.sleep(0.1)
    return False

def file(name, size):
    path = f"{WORK}/{name}"; os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        for _ in range(size >> 20): f.write(os.urandom(1 << 20))
        f.write(os.urandom(size & 0xfffff))
    return path

def prepare(**settings):
    os.makedirs(SUPPORT, exist_ok=True)
    json.dump({"openFinder": False, **settings}, open(f"{SUPPORT}/settings.json", "w")) # 이전 판의 파일처럼 일부만 적는다.
    if os.path.exists(f"{SUPPORT}/activity.json"): os.remove(f"{SUPPORT}/activity.json")

def shot(name, look):
    if not SHOTS: return
    time.sleep(0.9)
    before, taken = ui("front").partition(" ")[0], False # 선택된 창이라야 신호등 단추에 색이 있다.
    window = ui("window").split()
    for _ in range(3): # 찍는 사이에 다른 앱이 앞으로 오면 다시 찍는다.
        if not window or taken: break
        time.sleep(0.4); sh("/usr/sbin/screencapture", "-x", "-o", f"-l{window[0]}", f"{SHOTS}/{name}-{look}.png")
        taken = ui("front") == f"{pid} 앞"
    if before not in ("", "0", str(pid)): sh(f"{WORK}/tool", "front", before) # 쓰던 앱을 다시 앞에 둔다.
    check(f"창 그림 {name}-{look}", taken)

class Mcp:
    def __init__(self): self.process = subprocess.Popen([HAFS, "mcp", "--serial", SERIAL], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=ENV)
    def send(self, method, **params): self.process.stdin.write(json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}) + "\n"); self.process.stdin.flush()
    def answer(self): return json.loads(self.process.stdout.readline())["result"]
    def delete(self, *paths): self.send("tools/call", name="andrive_delete", arguments={"paths": paths, "confirm": True})
    def status(self): self.send("tools/call", name="andrive_volume_status", arguments={}); return self.answer()["structuredContent"]


def same_status(name, mcp):
    """글, --json, MCP가 같은 때의 같은 내용을 말하는지 본다. 전송 중이면 값이 바뀌므로 앞뒤가 같을 때의 것만 견준다."""
    for _ in range(20):
        before, text, answer, after = state(), hafs("status").strip(), mcp.status(), state()
        if (before["unsent"], before["progress"]["waiting"], before["resending"]) == (after["unsent"], after["progress"]["waiting"], after["resending"]): break
    head = lambda t: [l for l in t.split("\n") if not l.startswith("  ")]
    check(f"{name}: 글, --json, MCP가 같음", head(text) == head(answer["status"]) and (answer["unsent"], answer["waiting"]) == (after["unsent"], after["progress"]["waiting"]), (after, text, answer))
    return after, text


def screens(look):
    """한 판의 화면 그림 6장. 밝은 판에서는 저장 상태의 답도 함께 본다."""
    global pid
    prepare(sawTrashNotice=True, sawGuide=True)
    process = subprocess.Popen([HAFS, "app", "--serial", SERIAL, "--adb", "/none", "--hidden", "--appearance", look], stderr=open("/tmp/hafs-window.log", "a"), env=ENV); pid = process.pid
    check(f"연결({look})", wait(lambda: state()["phase"] == "connected"), state().get("problem"))
    target = f"{POINT}/Download"
    sh("/bin/cp", "-R", f"{WORK}/녹음", target); sh("/bin/cp", f"{WORK}/예시 안내문.pdf", target)
    check("모두 저장", wait(lambda: state()["progress"]["waiting"] == 0 and "안내문" in shell("ls /sdcard/Download")))
    sh("/bin/rm", "-r", f"{target}/녹음"); time.sleep(6); sh("/bin/rm", f"{target}/예시 안내문.pdf")
    check("보관함에 두 묶음", wait(lambda: len(state()["trash"]) == 2), state()["trash"]); shot("device", look)
    folder = next(b for b in state()["trash"] if b["files"] == 3)["id"]; hafs("restore", folder, "--serial", SERIAL)
    mcp = Mcp(); mcp.delete("Download/녹음/예시 녹음 1월.m4a", "Download/녹음/예시 녹음 2월.m4a")
    check("AI 삭제 확인", wait(lambda: state()["approvals"])); shot("approval", look); check("취소하면 지우지 않음", press("취소") and mcp.answer()["isError"])
    press("설정"); shot("settings", look); press("전송")

    big = f"{WORK}/예시 강의 녹화.mp4"
    sh("/bin/cp", f"{WORK}/예시 강의안 1강.pdf", target); wait(lambda: state()["progress"]["finished"] == 1)
    sh("/bin/cp", big, target); sh("/bin/cp", f"{WORK}/예시 강의안 2강.pdf", target)
    check("전송 진행이 보임", wait(busy)); shot("transfer", look)
    if not busy(): print("      전송이 먼저 끝나 다시 넣음"); sh("/bin/cp", big, f"{target}/예시 강의 녹화 2.mp4"); wait(busy)
    sh(ADB, "-s", SERIAL, "reconnect")
    check("끊겼다가 저절로 다시 연결", wait(lambda: state()["unsent"] > 0, 10) and wait(lambda: state()["phase"] == "connected", 30)); shot("unsent", look)
    if look == "light":
        now, text = same_status("보내지 못한 파일", mcp)
        check("남은 파일 수와 다시 보내는 방법", f"맥에 남은 파일 {now['unsent']}개" in text and "andrive resend" in text and "이어서 보내기" in text and "모두 예시" not in text, text)
        check("화면과 답에 옛 표현 없음", "휴대폰" not in ui("texts") + text + hafs("--help"))
    hafs("resend")
    if look == "light":
        check("이어서 보내는 진행", wait(busy)); now, text = same_status("이어서 보내는 중", mcp)
        check("진행이 답에 나옴", now["resending"] and "이어서 보내는 중" in text and "케이블을 뽑지" in text, text)
    check("이어서 보내기 완료", wait(lambda: not state()["resending"] and state()["unsent"] == 0, 60), state().get("problem"))
    left = shell("cd /sdcard/Download; sha256sum *.mp4")
    check("이어 보낸 내용 일치", digest(big) in left, left)
    if look == "light":
        now, text = same_status("모두 저장", mcp); check("기기 이름으로 알림", f"모두 {DEVICE}에 저장됨" in text, text)
    mcp.process.terminate(); hafs("stop"); check("꺼냄", state()["phase"] == "ejected" and not mounted()); press("기기"); shot("ejected", look)
    process.send_signal(signal.SIGTERM); check("끝남", ended(process))
    shell("rm -r /sdcard/Download/* /sdcard/.hafs-trash")


def launch(how): return int(ui("open", APP, HOME, how, "app", "--serial", SERIAL, "--test-folder", FOLDER, "--adb", "/none", "--appearance", "light") or 0)
def shown(on): return wait(lambda: bool(ui("window")) == on and ui("dock") == (REGULAR if on else ACCESSORY), 8)
def running(): return "andrive" in sh("/bin/ps", "-p", str(pid), "-o", "comm=")


def names():
    info = plistlib.load(open(f"{BUILT}/Contents/Info.plist", "rb"))
    check("번들의 이름과 판", [info[k] for k in ("CFBundleName", "CFBundleIdentifier", "CFBundleShortVersionString")] == [NAME, "io.github.leekh4232.hossam-android-drive", VERSION], info)
    mcp = Mcp(); mcp.send("initialize", protocolVersion="2025-11-25"); told = mcp.answer()["serverInfo"]; mcp.process.terminate()
    check("MCP가 알리는 이름과 판", (told["title"], told["version"]) == (NAME, VERSION), told)
    sh("/usr/bin/ditto", "-x", "-k", ZIP, f"{WORK}/zip"); out = f"{WORK}/zip/{NAME}.app"
    check("압축을 풀어도 서명과 실행 권한 유지", subprocess.run(["/usr/bin/codesign", "--verify", "--strict", out]).returncode == 0 and os.access(f"{out}/Contents/MacOS/andrive", os.X_OK))
    check("login status", "로그인할 때 열기:" in hafs("login", "status"), hafs("login", "status"))


def tray():
    global pid
    prepare(sawTrashNotice=True)
    pid = 0; pid = launch("login")
    check("저절로 연결", wait(lambda: state()["phase"] == "connected"), state().get("problem"))
    check("로그인으로 시작하면 창과 Dock 아이콘 없음", shown(False))
    first = pid; pid = launch("user") or first
    check("다시 열면 같은 앱의 창과 Dock 아이콘", pid == first and shown(True), (first, pid)); check("창 제목", NAME in ui("texts").split("\n"))
    ui("close"); check("처음 닫을 때 알림", wait(lambda: "계속 켜져 있습니다" in ui("texts"), 5)); press("알겠습니다"); check("닫으면 Dock에서 사라짐", shown(False))
    sh("/bin/cp", f"{WORK}/예시 안내문.pdf", POINT); check("창 없이 저장", wait(lambda: "안내문" in shell(f"ls {ROOT}")) and state()["phase"] == "connected")
    mcp = Mcp(); mcp.delete("예시 안내문.pdf")
    check("AI 확인이 필요하면 창이 나옴", shown(True)); check("창에서 거절", press("취소") and mcp.answer()["isError"] and "안내문" in shell(f"ls {ROOT}")); mcp.process.terminate()
    ui("close"); check("두 번째부터 알림 없이 닫힘", shown(False))
    menu = ui("menu"); check("메뉴 막대", all(t in menu for t in (DEVICE, "USB로 연결됨", "Finder에서 열기", "꺼내기", "창 열기", "사용법", "종료")), menu)
    ui("menu", "창 열기"); check("메뉴의 창 열기", shown(True))
    hidden()
    for number in range(4): sh("/bin/cp", f"{WORK}/예시 강의 녹화.mp4", f"{POINT}/녹화 {number}.mp4") # 하나로는 메뉴를 누르기 전에 전송이 끝난다.
    wait(busy); ui("close"); shown(False)
    menu = ui("menu"); check("메뉴의 전송 상태", "개를 전송하는 중" in menu, menu)
    ui("menu", "꺼내기"); check("전송 중 꺼내기는 창에서 물음", shown(True) and wait(lambda: "그때까지 케이블을 뽑지 마세요" in ui("texts"), 5) and state()["progress"]["waiting"] > 0 and state()["phase"] == "connected", state())
    ui("press", "마친 뒤 꺼내기") # 누르면 창이 바로 닫혀 답이 「실패」로 온다. 눌렸는지는 앱의 상태로 본다.
    check("물음에 답하면 꺼내기 시작", wait(lambda: state()["phase"] in ("ejecting", "ejected"), 5), state()["phase"])
    check("마친 뒤 꺼냄", wait(lambda: state()["phase"] == "ejected", 60) and not mounted() and state()["unsent"] == 0 and str(os.path.getsize(f"{WORK}/예시 강의 녹화.mp4")) in shell(f"stat -c %s {ROOT}/*.mp4"))
    ui("close"); shown(False); ui("menu", "종료"); check("메뉴의 종료", wait(lambda: not running()))


def hidden():
    source = f"{WORK}/숨은 시험"; os.makedirs(f"{source}/.git"); open(f"{source}/.git/config", "w").write("원본"); open(f"{source}/보통.txt", "w").write("보통")
    for verb in ("duplicate", "move"):
        out = subprocess.run(["/usr/bin/osascript", "-e", f'with timeout of 30 seconds\ntell application "Finder" to {verb} (POSIX file "{source}" as alias) to (POSIX file "{POINT}" as alias)\nend timeout'], capture_output=True, text=True, timeout=40)
        check(f"Finder {verb}: 실패로 답하고 원본 보존", out.returncode != 0 and open(f"{source}/.git/config").read() == "원본" and os.path.exists(f"{source}/보통.txt"), out.stdout + out.stderr)
    check("앱이 까닭을 알림", state().get("refused") == ".git" and any("숨은 항목이 있어" in t for t in ui("texts").split("\n")), state().get("refused"))
    hafs("mkdir", "명령", "--serial", SERIAL); pushed = json.loads(hafs("push", source, "명령", "--json", "--serial", SERIAL))
    check("hafs push는 숨은 항목만 빼고 넣음", pushed["skipped_count"] == 1 and shell(f"cat '{ROOT}/명령/숨은 시험/보통.txt'") == "보통", pushed)
    check("뺀 수가 기록에 남음", wait(lambda: any("1개는 뺌" in a["text"] for a in state()["activity"][:3]), 5), state()["activity"][:3])
    check("기기에 숨은 항목 없음", not shell(f"find {ROOT} -name .git").strip())


def refused():
    """거절된 복사가 만든 폴더는 흔적 없이 치우고, 원래 있던 것과 사용자가 만든 폴더는 그대로 두거나 보관함에 남긴다."""
    global pid
    hidden, long = ".숨은 메모", "가" * 86 # 나머지는 기기가 받지 않는 문자가 파일과 폴더 이름에 들거나, 이름이 255바이트를 넘는 경우다.
    sources = {name: f"{WORK}/거절 시험 {number}" for number, name in enumerate([hidden, "왜?.txt", "10:30 회의/메모.txt", long, f"{long}/메모.txt"])}
    for name, source in sources.items(): os.makedirs(os.path.dirname(f"{source}/1강/깊은 곳/{name}")); open(f"{source}/1강/깊은 곳/{name}", "w").write("원본"); open(f"{source}/1강/본문.txt", "w").write("본문")
    def finder(command): return subprocess.run(["/usr/bin/osascript", "-e", f'with timeout of 30 seconds\ntell application "Finder" to {command}\nend timeout'], capture_output=True, text=True, timeout=40)
    def item(path): return f'(POSIX file "{path}" as alias)'
    def trash(): return [batch["title"] for batch in json.loads(hafs("trash", "--json", "--serial", SERIAL))]
    def on_screen(count): return wait(lambda: [batch["title"] for batch in state()["trash"]] == ["빈 폴더"] * count, 12) # 지우기가 5초 잠잠해진 뒤 새로 읽는다.
    def gone(name): return wait(lambda: name not in shell(f"ls {ROOT}").split("\n"), 5)
    prepare(sawTrashNotice=True); pid = 0; pid = launch("user")
    check("내 에뮬레이터에 연결", wait(lambda: state()["phase"] == "connected") and state()["serial"] == SERIAL, state())
    shell(f"mkdir -p {ROOT}/원래/빈것 && echo 원래 > {ROOT}/원래/원래.txt"); time.sleep(6) # 맥이 새 목록을 읽게 한다.
    fits = "각" * 40 # 자모를 나누면 360바이트, 합치면 120바이트
    sh("/bin/cp", f"{WORK}/예시 안내문.pdf", f"{POINT}/{unicodedata.normalize('NFD', fits)}"); check("자모를 합치면 짧은 이름은 저장", wait(lambda: fits in shell(f"ls {ROOT}").split()))
    for name, source in sources.items():
        out = finder(f"duplicate {item(source)} to {item(POINT + '/원래')}")
        check(f"{name}: Finder 복사가 거절됨", out.returncode != 0 and state().get("refused") == hidden, (out.stdout + out.stderr, state().get("refused")))
        check(f"{name}: 만들다 만 폴더가 남지 않음", wait(lambda: sorted(shell(f"ls {ROOT}/원래").split()) == ["빈것", "원래.txt"], 5) and shell(f"cat {ROOT}/원래/원래.txt") == "원래\n", shell(f"ls -R {ROOT}"))
        time.sleep(2); check(f"{name}: 보관함에 흔적 없음", trash() == [] and not shell(f"find {ROOT}/.hafs-trash -type d 2>/dev/null").split("\n")[1:-1], (trash(), shell(f"find {ROOT}/.hafs-trash")))
        hafs("empty", "--confirm", "--serial", SERIAL) # 앞의 실패가 다음 확인에 섞이지 않게 한다.
    out = finder(f"delete {item(POINT + '/원래/빈것')}"); check("원래 있던 빈 폴더를 지우면 보관함에 남음", wait(lambda: trash() == ["빈 폴더"], 8), (out.stderr, trash()))
    check("빈 폴더만 지워도 화면의 보관함이 갱신됨", on_screen(1), state()["trash"])
    for number, (name, source) in enumerate(sources.items(), 1):
        mine = f"새로{number}"; sh("/bin/mkdir", f"{POINT}/{mine}"); time.sleep(3); finder(f"duplicate {item(source)} to {item(f'{POINT}/{mine}')}")
        time.sleep(6); finder(f"delete {item(f'{POINT}/{mine}')}") # 보관함은 5초를 쉬어야 다른 묶음으로 나눈다.
        check(f"{name}: 사용자가 만든 폴더는 거절 뒤에 지워도 보관함에 남음", gone(mine) and wait(lambda: trash() == ["빈 폴더"] * (number + 1), 8) and shell(f"ls {ROOT}/.hafs-trash/*").split().count(mine) == 1, (trash(), shell(f"ls -R {ROOT}/.hafs-trash")))
    check("화면의 보관함도 같음", on_screen(len(sources) + 1), state()["trash"])
    check("맥의 원본 보존", all(open(f"{source}/1강/깊은 곳/{name}").read() == "원본" and open(f"{source}/1강/본문.txt").read() == "본문" for name, source in sources.items()))


def tree(path): return {os.path.relpath(os.path.join(d, f), path): (digest(os.path.join(d, f)), os.stat(os.path.join(d, f)).st_mtime) for d, _, files in os.walk(path) for f in files}
def result(): return state().get("folder") or {}

def defaults(*args): subprocess.run(["/usr/bin/defaults", *args], capture_output=True)

def pick(source, tab="기기"):
    """「폴더 넣기」를 누르고, 고르는 창이 처음 보여 주는 폴더를 그대로 고른다. 시험용 번들 ID의 설정이라 다른 앱에 남지 않는다."""
    defaults("delete", TEST_ID, "NSOSPLastRootDirectory"); defaults("write", TEST_ID, "NSNavLastRootDirectory", "-string", source)
    press(tab)
    if not press("폴더 넣기"): return False
    time.sleep(1.5); ui("press", "고르기") # 고르면 창이 닫혀 답이 「실패」로 올 수 있다.
    return wait(lambda: f"「{os.path.basename(source)}」 폴더를 넣을 자리" in ui("texts"), 8)

def put(source): return pick(source) and press("Download") and wait(lambda: "> Download" in ui("texts") and "읽는 중" not in ui("texts"), 5) and press("여기에 넣기")


def folder(look, only_shots=False):
    global pid
    def finish(): process.send_signal(signal.SIGTERM); check("끝남", ended(process)); shell(f"rm -r {device}/* /sdcard/.hafs-trash")
    prepare(sawTrashNotice=True, sawGuide=True, sawCloseNotice=True)
    process = subprocess.Popen([HAFS, "app", "--serial", SERIAL, "--adb", "/none", "--appearance", look], stderr=open("/tmp/hafs-window.log", "a"), env=ENV); pid = process.pid
    check(f"연결({look})", wait(lambda: state()["phase"] == "connected"), state().get("problem"))
    target, device = f"{POINT}/Download", "/sdcard/Download"
    source = f"{WORK}/예시 수업자료"; os.makedirs(f"{source}/1강/.git", exist_ok=True)
    for name, text in (("안내.txt", "처음"), ("1강/예시 강의안.txt", "강의"), (".숨은 메모", "비밀"), ("1강/.git/config", "설정")): open(f"{source}/{name}", "w").write(text)
    before = tree(source)
    if look == "dark":
        sh("/bin/cp", "-R", f"{WORK}/녹음", target); sh("/bin/cp", f"{WORK}/예시 안내문.pdf", target)
        wait(lambda: state()["progress"]["waiting"] == 0 and "안내문" in shell(f"ls {device}"))
    else: # 알림에서 이어지기. 「전송」에는 알림의 단추 하나뿐이다.
        sh("/bin/mkdir", f"{target}/.git"); check("거절 알림", wait(lambda: state().get("refused") == ".git"))
        check("거절 알림에서 폴더 넣기로 이어짐", pick(source, "전송") and wait(lambda: not state().get("refused"), 5)); press("취소")
        sh("/bin/cp", "-R", f"{WORK}/녹음", target); sh("/bin/cp", f"{WORK}/예시 안내문.pdf", target)
        wait(lambda: state()["progress"]["waiting"] == 0 and "안내문" in shell(f"ls {device}"))
    sh("/bin/rm", "-r", f"{target}/녹음"); time.sleep(6); sh("/bin/rm", f"{target}/예시 안내문.pdf"); wait(lambda: len(state()["trash"]) == 2); press("기기"); shot("device", look)
    check("맥의 폴더 고르기", pick(source)); wait(lambda: "Download" in ui("texts"), 5); shot("folder", look); press("취소")
    if only_shots: finish(); return
    big = [f"{WORK}/예시 큰 {kind}" for kind in ("취소", "끊김", "꺼내기", "종료")]
    for path in big:
        if os.path.exists(path): continue # 앞선 판에서 만든 것
        os.makedirs(path)
        for number in range(1, 7): sh("/bin/cp", "-c", f"{WORK}/예시 강의 녹화.mp4", f"{path}/예시 녹화 {number}.mp4")
    size = os.path.getsize(f"{WORK}/예시 강의 녹화.mp4")
    def whole(path): return shell(f"stat -c %s '{device}/{os.path.basename(path)}'/*.mp4").split() == [str(size)] * 6
    def left_parts(): # 끊긴 동안의 빈 답을 「없음」으로 보지 않는다.
        found = shell("find /sdcard -name '.hafs-*.part'; echo 끝").split()
        return found[:-1] if found[-1:] == ["끝"] else "답 없음"
    def same(path): return len(os.listdir(path)) == 6 and all(os.path.getsize(f"{path}/{n}") == size for n in os.listdir(path))

    if look == "dark": # 종료 때의 확인과 Finder로 넣은 전송의 꺼내기
        ui("close"); shown(False)
        with open(f"{WORK}/예시 긴 녹화.mp4", "wb") as out:
            for _ in range(4): out.write(open(f"{WORK}/예시 강의 녹화.mp4", "rb").read())
        long = f"{WORK}/예시 긴 녹화.mp4"; sh("/bin/cp", long, target); wait(busy)
        first = state()["progress"]; ui("menu", "꺼내기"); asked = wait(lambda: "그때까지 케이블을 뽑지 마세요" in ui("texts"), 5); second = state()
        print("      누르기 전:", [(i["name"], i["state"], i["done"], i["size"]) for i in first["items"][:1]], "물은 뒤:", second["phase"], [(i["name"], i["state"], i["done"], i["size"]) for i in second["progress"]["items"][:1]])
        check("전송 중 메뉴의 꺼내기는 창에서 먼저 물음", asked and first["waiting"] > 0 and second["progress"]["waiting"] > 0 and second["phase"] == "connected" and ui("dock") == REGULAR, second["phase"])
        press("마친 뒤 꺼내기"); check("마친 뒤 꺼냄", wait(lambda: state()["phase"] == "ejected", 60) and not mounted() and shell(f"stat -c %s '{device}/예시 긴 녹화.mp4'").strip() == str(size * 4) and state()["unsent"] == 0)
        shell(f"rm '{device}/예시 긴 녹화.mp4'"); press("기기"); press("다시 연결"); wait(lambda: state()["phase"] == "connected")
        check("큰 폴더 넣기 시작", put(big[3]) and wait(busy)); ui("menu", "종료")
        check("전송 중 종료는 먼저 물음", wait(lambda: ui("press", "마치고 끝내기") == "누름", 5) and process.poll() is None)
        check("마치고 끝남", ended(process, 90) and whole(big[3]) and same(big[3]) and not mounted())
        shell(f"rm -r {device}/* /sdcard/.hafs-trash"); return

    check("폴더 넣기", put(source) and wait(lambda: result())); now = result()
    check("뺀 개수를 알림", now.get("failed") is False and "파일 2개" in now["text"] and "2개는 뺐습니다" in now["text"] and wait(lambda: now["title"] in ui("texts"), 5) and now["title"] in hafs("status"), now)
    there = f"{device}/예시 수업자료"
    check("숨은 항목만 빠짐", shell(f"cd '{there}'; find . -type f | sort").split("\n")[:-1] == ["./1강/예시 강의안.txt", "./안내.txt"], shell(f"find '{there}'"))
    open(f"{source}/안내.txt", "w").write("고침"); before = tree(source)
    check("같은 이름은 덮어쓰기 전에 물음", put(source) and wait(lambda: state()["approvals"]) and "2개를 덮어쓰려고" in state()["approvals"][0]["title"] and "AI" not in state()["approvals"][0]["title"], state()["approvals"])
    check("취소하면 그대로", press("취소") and wait(lambda: result().get("failed")) and shell(f"cat '{there}/안내.txt'") == "처음", result())
    check("허락하면 덮어씀", put(source) and wait(lambda: state()["approvals"]) and press("2개 덮어쓰기") and wait(lambda: result().get("failed") is False) and shell(f"cat '{there}/안내.txt'") == "고침", result())
    check("맥의 원본 그대로", tree(source) == before)

    check("큰 폴더의 진행", put(big[0]) and wait(busy)); now = state()["progress"]; check("남은 수와 전체 비율", now["waiting"] > 1 and now["fraction"] < 1 and f"{now['waiting']}개" in hafs("status") or state()["progress"]["waiting"] > 1, now)
    check("전송 취소", press("전송 취소") and wait(lambda: result().get("failed")) and wait(lambda: state()["progress"]["waiting"] == 0, 5) and not left_parts() and same(big[0]), (result(), left_parts()))
    shell(f"rm -r '{device}/{os.path.basename(big[0])}'")
    put(big[1]); wait(busy); sh(ADB, "-s", SERIAL, "reconnect")
    check("끊기면 알리고 원본 유지", wait(lambda: result().get("failed"), 15) and same(big[1]), result()); print("      끊김 알림:", result().get("text"))
    check("다시 연결되면 임시 파일 정리", wait(lambda: state()["phase"] == "connected", 30) and wait(lambda: not left_parts(), 30), left_parts())
    shell(f"rm -r '{device}/{os.path.basename(big[1])}'")
    check("다시 넣기 시작", put(big[2]) and wait(busy)); ui("close"); ui("menu", "꺼내기")
    check("폴더를 넣는 중 꺼내기도 먼저 물음", wait(lambda: "그때까지 케이블을 뽑지 마세요" in ui("texts"), 5) and state()["progress"]["waiting"] > 0 and state()["phase"] == "connected", state()["phase"])
    press("마친 뒤 꺼내기"); check("폴더를 다 넣은 뒤 꺼냄", wait(lambda: state()["phase"] == "ejected", 90) and whole(big[2]) and same(big[2]) and not mounted() and result().get("failed") is False, (state()["phase"], result()))
    finish()


if mounted() or os.path.exists(f"{SUPPORT}/control.sock"): sys.exit("이미 연결되어 있어 시험하지 않음")
dog = subprocess.Popen([f"{HERE}/watchdog.sh", "900"], stdout=open("/tmp/hafs-watchdog.log", "a"), stderr=subprocess.STDOUT, env={**ENV, "HOME": HOME})
if SHOTS: os.makedirs(SHOTS, exist_ok=True)
sh("/usr/bin/ditto", BUILT, APP); sh("/usr/bin/plutil", "-replace", "CFBundleIdentifier", "-string", TEST_ID, f"{APP}/Contents/Info.plist")
if subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", APP], capture_output=True).returncode: sys.exit("시험용 앱을 만들지 못함")
open(f"{WORK}/tool.swift", "w").write(TOOL); sh("/usr/bin/swiftc", f"{WORK}/tool.swift", "-o", f"{WORK}/tool", timeout=120)
if not os.path.exists(f"{WORK}/tool"): sys.exit("시험 도구를 만들지 못함")
for month in ("1월", "2월", "3월"): file(f"녹음/예시 녹음 {month}.m4a", 300_000)
file("예시 안내문.pdf", 50_000); file("예시 강의안 1강.pdf", 12_000_000); file("예시 강의안 2강.pdf", 15_000_000); file("예시 강의 녹화.mp4", 640 << 20)
shell(f"settings put global device_name '{DEVICE}'")
try:
    if "names" in PARTS: names()
    if "screens" in PARTS: screens("light"); screens("dark")
    if "tray" in PARTS: tray()
    if "refused" in PARTS: refused()
    if "folder" in PARTS: folder("dark")
    if "folder" in PARTS or "folder-light" in PARTS: folder("light")
    if "folder-light" in PARTS: folder("dark", only_shots=True) # 그림은 밝은 판과 어두운 판이 짝을 이룬다.
finally:
    if pid and running(): os.kill(pid, signal.SIGTERM); wait(lambda: not running(), 30)
    if mounted(): hafs("stop", "--force")
    dog.terminate(); defaults("delete", TEST_ID)
    shell(f"[ -e {ROOT}/.hafs-test ] && rm -r {ROOT}")
    subprocess.run(["/bin/rm", "-r", WORK]) # 이 시험이 방금 만든 임시 폴더
print(f"\n통과 {passed}, 실패 {failed}. 앱의 홈 폴더: {HOME}")
sys.exit(failed > 0)
