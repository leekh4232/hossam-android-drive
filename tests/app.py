#!/usr/bin/env python3
"""앱의 흐름 시험. 자동 연결, 보관함, AI 삭제 확인, 전송 중 끊김과 이어서 보내기, 꺼낸 뒤 다시 꽂기, 볼륨을 쓰는 중에 끝내기를 본다.

사용법: python3 -I tests/app.py <기기 번호> <light|dark>
먼저 build.sh로 앱을 만든다. 앱은 정한 기기와 시험 폴더에만 연결하고 Finder 창을 열지 않는다. 창 그림은 window.py가 찍는다.
"""
import glob, hashlib, json, os, plistlib, signal, subprocess, sys, tempfile, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import isolated
from isolated import HOME, POINT, mounted

SERIAL, LOOK = sys.argv[1:3]
HERE = os.path.dirname(os.path.abspath(__file__))
HAFS = glob.glob(f"{HERE}/../dist/*.app/Contents/MacOS/hafs")[0]
ADB = os.path.expanduser("~/Library/Android/sdk/platform-tools/adb")
FOLDER = "hafs-app"; ROOT = f"/sdcard/{FOLDER}"
WORK = tempfile.mkdtemp(prefix="hafs-", dir="/tmp")
passed = failed = 0
app = None


def check(name, good, detail=""):
    global passed, failed
    passed, failed = passed + bool(good), failed + (not good)
    print(("통과  " if good else "실패  ") + name + (f"  {detail}" if not good else ""), flush=True)

def shell(command): return subprocess.run([ADB, "-s", SERIAL, "shell", command], capture_output=True, text=True, timeout=60).stdout
def hafs(*args): return subprocess.run([HAFS, *args], capture_output=True, text=True, timeout=120).stdout
def state(): return json.loads(hafs("status", "--json"))
def sh(*args): return subprocess.run(args, capture_output=True, text=True, timeout=60)

def wait(condition, timeout=20):
    end = time.time() + timeout
    while time.time() < end:
        if condition(): return True
        time.sleep(0.1)
    return False

def start(tab):
    global app
    app = subprocess.Popen([HAFS, "app", "--serial", SERIAL, "--test-folder", FOLDER, "--adb", "/none", "--hidden", "--appearance", LOOK, "--tab", tab], stderr=open("/tmp/hafs-app.log", "a"))
    check(f"저절로 연결({tab})", wait(lambda: state()["phase"] == "connected"), state().get("problem"))

def quit():
    app.send_signal(signal.SIGTERM); check("끝낼 때 꺼냄", app.wait(30) == 0 and not mounted())

PRESS = """import ApplicationServices
import Foundation
func value(_ e: AXUIElement, _ k: String) -> AnyObject? { var v: AnyObject?; AXUIElementCopyAttributeValue(e, k as CFString, &v); return v }
func find(_ e: AXUIElement, _ name: String) -> AXUIElement? {
    let names = [kAXTitleAttribute, kAXDescriptionAttribute].compactMap { value(e, $0) as? String }
    if value(e, kAXRoleAttribute) as? String == "AXButton", names.contains(name) { return e }
    for c in value(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] { if let f = find(c, name) { return f } }
    return nil
}
guard AXIsProcessTrusted() else { print("권한 없음"); exit(0) }
let app = AXUIElementCreateApplication(pid_t(CommandLine.arguments[1])!)
guard let button = find(app, CommandLine.arguments[2]) else { print("없음"); exit(0) }
print(AXUIElementPerformAction(button, kAXPressAction as CFString) == .success ? "누름" : "실패")"""
def press(name):
    """우리 앱 창의 단추만 누른다. 손쉬운 사용 권한이 없으면 False"""
    result = sh(f"{WORK}/press", str(app.pid), name).stdout.strip()
    if result != "누름": print(f"      단추 「{name}」: {result}")
    return result == "누름"

def file(name, data):
    path = f"{WORK}/{name}"; os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "wb").write(data); return path


def device():
    start("기기")
    for n in ("1월", "2월", "3월"): file(f"녹음/예시 녹음 {n}.m4a", os.urandom(300_000))
    os.makedirs(f"{WORK}/녹음/빈 폴더")
    sh("/bin/cp", "-R", f"{WORK}/녹음", POINT); sh("/bin/cp", file("예시 안내문.pdf", os.urandom(50_000)), POINT)
    check("모두 저장", wait(lambda: state()["progress"]["waiting"] == 0 and "안내문" in shell(f"ls {ROOT}")))
    sh("/bin/rm", "-r", f"{POINT}/녹음"); time.sleep(6); sh("/bin/rm", f"{POINT}/예시 안내문.pdf")
    check("지운 것이 보이지 않음", not sh("/bin/ls", POINT).stdout.strip())
    check("보관함에 두 묶음", wait(lambda: len(state()["trash"]) == 2), state()["trash"])
    check("알림을 한 번만 보임", press("알겠습니다") and wait(lambda: state()["settings"]["sawTrashNotice"]))
    folder = next(b for b in state()["trash"] if b["files"] == 3); hafs("restore", folder["id"])
    check("Finder로 지운 폴더 되돌림", sorted(os.listdir(f"{WORK}/녹음")) == sorted(sh("/bin/ls", f"{POINT}/녹음").stdout.split("\n")[:-1]), sh("/bin/ls", f"{POINT}/녹음").stdout)
    check("되돌리기 단추", wait(lambda: len(state()["trash"]) == 1) and press("되돌리기") and wait(lambda: "안내문" in shell(f"ls {ROOT}")))
    press("꺼내기"); check("꺼내기 단추", wait(lambda: state()["phase"] == "ejected") and not mounted())
    time.sleep(0.6); press("다시 연결"); check("다시 연결 단추", wait(lambda: state()["phase"] == "connected"))
    quit()


def ai():
    start("설정")
    hafs("push", f"{WORK}/녹음", "", "--overwrite")
    mcp = subprocess.Popen([HAFS, "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    def ask(): mcp.stdin.write(json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "hafs_delete", "arguments": {"paths": ["녹음/예시 녹음 1월.m4a", "녹음/예시 녹음 2월.m4a"], "confirm": True}}}) + "\n"); mcp.stdin.flush()
    ask(); check("AI 삭제는 앱의 확인을 기다림", wait(lambda: len(state()["approvals"]) == 1) and "1월" in shell(f"ls {ROOT}/녹음"))
    time.sleep(0.6)
    check("취소 단추는 지우지 않음", press("취소") and "허락하지" in mcp.stdout.readline() and "1월" in shell(f"ls {ROOT}/녹음"))
    ask(); wait(lambda: len(state()["approvals"]) == 1); time.sleep(0.6)
    check("삭제 단추를 누르면 보관함으로", press("2개 삭제") and '"isError":false' in mcp.stdout.readline() and "1월" not in shell(f"ls {ROOT}/녹음"))
    hafs("push", f"{WORK}/녹음/예시 녹음 1월.m4a", f"{WORK}/녹음/예시 녹음 2월.m4a", "녹음")
    ask(); wait(lambda: len(state()["approvals"]) == 1)
    mcp.kill(); check("물어본 쪽이 떠나면 지우지 않고 치움", wait(lambda: not state()["approvals"]) and "1월" in shell(f"ls {ROOT}/녹음"))
    quit()


def transfer():
    start("전송")
    path = file("예시 강의 녹화.mp4", b""); sh("/usr/bin/truncate", "-s", "0", path)
    with open(path, "wb") as f:
        for _ in range(160): f.write(os.urandom(1 << 22))
    sh("/bin/cp", file("예시 강의안 1강.pdf", os.urandom(12_000_000)), POINT); wait(lambda: state()["progress"]["finished"] == 1)
    sh("/bin/cp", path, POINT); sh("/bin/cp", file("예시 강의안 2강.pdf", os.urandom(15_000_000)), POINT)
    busy = lambda: any(i["state"] == "run" and i["done"] > 0 for i in state()["progress"]["items"])
    check("전송 진행이 보임", wait(busy));
    if not busy(): print("      전송이 먼저 끝나 다시 넣음"); sh("/bin/cp", path, f"{POINT}/예시 강의 녹화 2.mp4"); wait(busy)
    sh(ADB, "-s", SERIAL, "reconnect")
    check("끊기면 볼륨 정리", wait(lambda: any(a["text"] == "연결 끊김" for a in state()["activity"][:4]), 10))
    check("다시 붙으면 저절로 연결", wait(lambda: state()["phase"] == "connected", 30)); check("보내지 못한 파일을 알림", state()["unsent"] > 0, state()["unsent"])
    left = glob.glob(f"{HOME}/hafs/unsent/*/*.mp4")[0]; sh("/bin/cp", f"{WORK}/예시 강의안 1강.pdf", os.path.dirname(left))
    hafs("resend"); check("이어서 보내기", wait(lambda: state()["unsent"] == 0 and state()["progress"]["waiting"] == 0, 60), state().get("problem"))
    check("같은 이름은 둘 다 남김", "예시 강의안 1강 2.pdf" in shell(f"ls {ROOT}"), shell(f"ls {ROOT}"))
    check("이어 보낸 내용 크기", str(os.path.getsize(path)) in shell(f"stat -c %s {ROOT}/*.mp4"))
    sh("/bin/cp", path, f"{POINT}/취소.mp4"); wait(busy); hafs("cancel")
    check("취소하면 맥에 남기고 기기에서 치움", wait(lambda: state()["progress"]["waiting"] == 0) and state()["unsent"] == 1 and "취소" not in shell(f"ls -a {ROOT}"), state()["unsent"])
    hafs("stop"); check("꺼냄", state()["phase"] == "ejected" and not mounted())
    time.sleep(3); check("꺼낸 뒤 저절로 다시 연결하지 않음", state()["phase"] == "ejected")
    sh(ADB, "-s", SERIAL, "reconnect"); check("다시 꽂으면 연결", wait(lambda: state()["phase"] == "connected", 30), state().get("problem"))
    quit()


def busy_quit():
    """다른 프로그램이 볼륨의 파일을 연 채 앱이 끝나도(로그아웃 등) 보내던 파일을 잃지 않는다."""
    start("전송")
    sh("/bin/cp", file("열어 둔 글.txt", b"open"), POINT); wait(lambda: "열어 둔" in shell(f"ls {ROOT}"))
    reader = subprocess.Popen(["/usr/bin/tail", "-f", f"{POINT}/열어 둔 글.txt"], stdout=subprocess.DEVNULL); time.sleep(1)
    data = os.urandom(1 << 22) * 75
    sh("/bin/cp", file("끝낼 때 보내던 파일.bin", data), POINT)
    app.send_signal(signal.SIGTERM)
    try: check("열린 파일이 있어도 끝남", app.wait(60) == 0 and not mounted())
    finally: reader.kill(); reader.wait()
    left = glob.glob(f"{HOME}/hafs/unsent/*/*.bin") # 한글 이름은 자모가 나뉘어 읽힌다.
    saved = hashlib.sha256(data).hexdigest() in shell(f"sha256sum {ROOT}/끝낼*")
    check("보내던 파일이 기기나 unsent에 온전히 있음", saved or (left and open(left[0], "rb").read() == data), shell(f"ls -la {ROOT}"))


dog = isolated.watchdog(300)
open(f"{WORK}/press.swift", "w").write(PRESS); sh("/usr/bin/swiftc", f"{WORK}/press.swift", "-o", f"{WORK}/press")
try: device(); ai(); transfer(); busy_quit()
finally:
    if app and app.poll() is None: app.terminate(); app.wait(30)
    if mounted(): hafs("stop", "--force")
    dog.terminate()
    check("보낸 임시 파일이 기기에 없음", not shell(f"find {ROOT} -name '.hafs-*.part'").strip())
    shell(f"[ -e {ROOT}/.hafs-test ] && rm -r {ROOT}")
    isolated.remove()
    subprocess.run(["/bin/rm", "-r", WORK]) # 이 시험이 방금 만든 임시 폴더
print(f"\n통과 {passed}, 실패 {failed}. 기록: /tmp/hafs-app.log")
sys.exit(failed > 0)
