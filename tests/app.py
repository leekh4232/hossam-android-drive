#!/usr/bin/env python3
"""앱의 흐름 시험. 자동 연결, 보관함, AI 삭제 확인, 전송 중 끊김과 이어서 보내기, 꺼낸 뒤 다시 꽂기, 볼륨을 쓰는 중에 끝내기, 기기 두 대, 설정과 메뉴, 폴더 넣기, adb가 없을 때를 본다.

사용법: python3 -I tests/app.py <기기 번호> <light|dark> [앱 안의 hafs] [이름 ...]
화면에 창을 띄우지 않는다(quiet.py). 앱 안의 hafs를 주면 그 앱을 그대로 열고, 단추를 누르는 부분만 건너뛴다. 창 그림은 quiet.py와 window.py가 찍는다.
"""
import glob, hashlib, json, os, shutil, signal, socket, subprocess, sys, tempfile, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import isolated, quiet
from fake_adb import FakeAdb
from isolated import HOME, POINT, mounted

SERIAL, LOOK = sys.argv[1:3]
HERE = os.path.dirname(os.path.abspath(__file__))
rest = sys.argv[3:]
HAFS = rest.pop(0) if rest and "/" in rest[0] else quiet.build() # quiet.build()가 만든 것을 주면 다시 만들지 않는다.
BUILT = ".app/" in HAFS
ADB = os.path.expanduser("~/Library/Android/sdk/platform-tools/adb")
FOLDER = f"hafs-app-{os.getpid()}"; ROOT = f"/sdcard/{FOLDER}"
WORK = tempfile.mkdtemp(prefix="hafs-", dir="/tmp")
passed = failed = 0
app, port = None, {} # port는 가짜 adb 서버를 쓸 때 앱과 명령에 함께 준다.


def check(name, good, detail=""):
    global passed, failed
    passed, failed = passed + bool(good), failed + (not good)
    print(("통과  " if good else "실패  ") + name + (f"  {detail}" if not good else ""), flush=True)

def shell(command): return subprocess.run([ADB, "-s", SERIAL, "shell", command], capture_output=True, text=True, timeout=60).stdout
def hafs(*args): return subprocess.run([HAFS, *args], capture_output=True, text=True, timeout=120, env={**os.environ, **port}).stdout
def state(): return json.loads(hafs("status", "--json"))
def sh(*args): return subprocess.run(args, capture_output=True, text=True, timeout=60)

def wait(condition, timeout=20):
    end = time.time() + timeout
    while time.time() < end:
        if condition(): return True
        time.sleep(0.1)
    return False

def launch(tab, adb=None, hidden=True, path="/none"):
    """adb를 주면 그 가짜 서버의 기기를 모두 쓴다."""
    global app, port
    port = {"ANDROID_ADB_SERVER_PORT": str(adb.port)} if adb else {}
    app = (quiet.opened if BUILT else quiet.Quiet)(HAFS, *([] if adb else ["--serial", SERIAL]), "--test-folder", FOLDER, "--adb", path, *(["--hidden"] if hidden else []), "--appearance", LOOK, "--tab", tab,
                                                   env=port)

def start(tab):
    launch(tab)
    check(f"저절로 연결({tab})", wait(lambda: state()["phase"] == "connected"), state().get("problem"))

def quit():
    app.send_signal(signal.SIGTERM); check("끝낼 때 꺼냄", app.wait(30) == 0 and not mounted())

def press(name):
    """우리 앱 창의 단추만 누른다. 화면이 바뀌는 중이면 나타날 때까지 기다린다."""
    end = time.time() + 5
    while (result := app.ask("press", name)) == "없음" and time.time() < end: time.sleep(0.1)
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


def phones():
    """기기 없이 켤 때, 두 대일 때, Finder에서 꺼낼 때"""
    adb = FakeAdb(SERIAL, []); save = lambda auto: open(f"{isolated.SUPPORT}/settings.json", "w").write(json.dumps({"autoConnect": auto, "openFinder": False, "sawGuide": True}))
    os.makedirs(isolated.SUPPORT, exist_ok=True); save(False); shutil.rmtree(f"{HOME}/hafs/unsent", ignore_errors=True); left = f"{HOME}/hafs/unsent/1-emulator5584"; os.makedirs(left); open(f"{left}/전에 남은 글.txt", "w").write("x")
    launch("기기", adb); check("기기가 없어도 전에 남은 파일을 알림", wait(lambda: state()["unsent"] == 1, 8), state()["unsent"])
    time.sleep(1); BUILT or check("기기가 없을 때 다시 연결을 누르면 알림", press("다시 연결") and wait(lambda: "찾지 못했" in (state().get("problem") or ""), 3), state().get("problem"))
    quit(); save(True); adb.plug("FAKEA", "FAKEB"); launch("기기", adb)
    on = lambda serial: wait(lambda: (state()["phase"], state().get("serial")) == ("connected", serial), 20); check("두 대 가운데 하나에 연결", on("FAKEA"), state())
    hafs("stop"); check("꺼내면 남은 기기에 연결", on("FAKEB"), state().get("serial"))
    hafs("stop"); time.sleep(5); check("둘 다 꺼냈으면 다시 연결하지 않음", state()["phase"] == "ejected", (state()["phase"], state().get("serial")))
    adb.plug("FAKEB"); time.sleep(1); adb.plug("FAKEA", "FAKEB"); check("다시 꽂은 기기만 연결", on("FAKEA"), state().get("serial"))
    sh("/bin/ls", POINT); adb.rules = [("sync:", 4, None)]; sh("/bin/cp", file("늦은 글.txt", b"late"), POINT); adb.plug("FAKEA"); out = sh("/sbin/umount", POINT)
    check("Finder에서 꺼내면 꺼내는 중으로 보임", wait(lambda: state()["phase"] == "ejecting", 3), (state()["phase"], out.stderr)); adb.rules = []
    check("남은 전송을 마치고 꺼냄", wait(lambda: state()["phase"] == "ejected", 40) and "late" in shell(f"cat {ROOT}/늦은*"), state()["phase"]); quit()


def settle(**values): os.makedirs(isolated.SUPPORT, exist_ok=True); open(f"{isolated.SUPPORT}/settings.json", "w").write(json.dumps({"sawTrashNotice": True, "sawGuide": True, **values}))
def connected(serial=None): return wait(lambda: state()["phase"] == "connected" and serial in (None, state()["serial"]))
def says(text, timeout=8): return wait(lambda: text in app.ask("texts"), timeout)
def shown(text, timeout=8): return wait(lambda: text in app.ask("shown"), timeout)


def buttons():
    """설정, Finder에서 열기, 메뉴 막대와 화면 위의 메뉴, 창 닫기, 보관함 비우기, 강제로 꺼내기"""
    seen = f"{HOME}/hafs/Finder에서 열림"
    def finder(): found = wait(lambda: os.path.exists(seen), 3); found and os.remove(seen); return found
    adb = FakeAdb(SERIAL, ["FAKEA"]); settle(); launch("설정", adb, hidden=False)
    check("연결하면 Finder 창을 엶", connected() and finder())
    check("설정에서 끔", press("연결하면 Finder 창 열기") and wait(lambda: state()["settings"]["openFinder"] is False)); hafs("stop"); app.ask("tab", "기기"); time.sleep(0.6)
    app.ask("fail", "1"); check("마운트가 한 번 실패해도 연결하고, 끄면 Finder 창을 열지 않음", press("다시 연결") and connected() and not finder(), state().get("problem"))
    check("Finder에서 열기 단추", press("Finder에서 열기") and finder()); check("메뉴 막대의 Finder에서 열기", app.ask("menu", "Finder에서 열기") == "누름" and finder())
    app.ask("tab", "설정"); time.sleep(0.6); check("저절로 연결을 끔", press("꽂으면 저절로 연결") and wait(lambda: state()["settings"]["autoConnect"] is False))
    adb.plug("FAKEB"); wait(lambda: state()["phase"] == "waiting"); time.sleep(4); check("끄면 꽂아도 연결하지 않음", state()["phase"] == "waiting", state()["phase"])
    app.ask("tab", "기기"); time.sleep(0.6); check("단추를 누르면 연결", press("다시 연결") and connected("FAKEB"), state().get("problem"))
    app.ask("tab", "설정"); time.sleep(0.6); press("꽂으면 저절로 연결"); wait(lambda: state()["settings"]["autoConnect"]); adb.plug(); wait(lambda: state()["phase"] == "waiting"); adb.plug("FAKEB"); check("다시 켜면 저절로 연결", connected("FAKEB"))
    check("설정이 파일에 남음", (lambda s: (s["openFinder"], s["autoConnect"]) == (False, True))(json.load(open(f"{isolated.SUPPORT}/settings.json"))))
    app.ask("shown"); app.ask("menu", "창 열기"); check("메뉴 막대의 창 열기", shown("창")); app.ask("menu", "사용법"); check("메뉴 막대의 사용법", shown("https://hossam.kr/apps/hossam-android-drive/manual.html"))
    main = [item for item in app.ask("main").split("|") if not item.startswith("Close All")] # macOS가 스스로 넣는 항목은 뺀다.
    check("화면 위의 메뉴가 모두 이어짐", len(main) == 6 and all(item.endswith("true") for item in main) and "".join(item.split()[-2] for item in main if len(item.split()[-2]) == 1) == "hqwm", main)
    app.ask("close"); check("처음 닫을 때 계속 켜져 있다고 알림", shown("창을 닫아도 계속 켜져 있습니다") and wait(lambda: state()["settings"]["sawCloseNotice"])); app.ask("close"); time.sleep(0.5); check("다시 닫을 때는 묻지 않고 연결도 그대로", app.ask("shown") == "" and state()["phase"] == "connected")
    app.ask("tab", "기기")
    for number in range(5): shell(f"echo {number} > {ROOT}/{number}.txt"); hafs("rm", f"{number}.txt", "--confirm")
    check("보관함의 묶음 다섯", wait(lambda: len(state()["trash"]) == 5, 12), len(state()["trash"])); time.sleep(0.6)
    check("더 보기", "0.txt" not in app.ask("texts") and press("1개 더 보기") and says("0.txt"))
    check("비우기는 먼저 묻고, 취소하면 그대로", press("비우기") and says("되돌릴 수 없습니다") and press("취소") and len(state()["trash"]) == 5)
    time.sleep(0.6); press("비우기"); says("되돌릴 수 없습니다"); press("비우기"); check("허락하면 비움", wait(lambda: not state()["trash"]) and not shell(f"ls {ROOT}/.hafs-trash").strip(), state()["trash"])
    shell(f"echo x > {ROOT}/연_글.txt"); time.sleep(4) # 맥이 새 목록을 읽게 한다.
    reader = subprocess.Popen(["/usr/bin/tail", "-f", f"{POINT}/연_글.txt"], stdout=subprocess.DEVNULL); time.sleep(1)
    try:
        app.ask("menu", "꺼내기"); check("쓰는 프로그램이 있으면 창에서 까닭을 알림", shown("창", 45) and says("강제로 꺼내기"), state().get("problem"))
        check("강제로 꺼내기 단추", press("강제로 꺼내기") and wait(lambda: state()["phase"] == "ejected") and not mounted(), state()["phase"])
    finally: reader.kill(); reader.wait()
    app.ask("menu", "종료"); check("메뉴 막대의 종료", app.wait(20) == 0)


def folder():
    """폴더 넣기, 실패한 전송 다시 보내기, 전송 중 꺼내기와 종료"""
    adb = FakeAdb(SERIAL, ["FAKEA"]); settle(); launch("기기", adb); check("연결", connected(), state().get("problem")); shell(f"mkdir -p {ROOT}/자리/안쪽"); time.sleep(0.6)
    source = f"{WORK}/예시 수업자료"; result = lambda: state().get("folder") or {}
    for name, text in (("안내.txt", b"old"), ("1강/강의안.txt", b"1"), (".숨은 메모", b"secret"), ("1강/.git/config", b"secret")): file(f"예시 수업자료/{name}", text)
    check("고르기를 취소하면 그대로", press("폴더 넣기") and shown("폴더 고르기 false true") and "넣을 자리" not in app.ask("texts"))
    def pick(path): time.sleep(0.6); app.ask("tab", "기기"); app.ask("answer", path); return press("폴더 넣기") and says("폴더를 넣을 자리")
    def put(path): return pick(path) and says("자리") and press("자리") and says("안쪽") and press("여기에 넣기")
    check("볼륨 안의 폴더는 고르지 못함", pick(f"{POINT}/자리") and says("이미 기기 안에 있는 폴더") and app.ask("press", "여기에 넣기") == "꺼짐"); press("취소")
    check("폴더를 드나들며 자리를 고름", pick(source) and says("안쪽", 1) is False and press("자리") and says("안쪽") and press("안쪽") and says("> 자리 > 안쪽") and press("상위 폴더") and says("안쪽") and press("취소"))
    check("폴더 넣기", put(source) and wait(result) and result()["failed"] is False and "파일 2개" in result()["text"] and "2개는 뺐습니다" in result()["text"] and says(result()["title"]), result())
    there = f"{ROOT}/자리/예시 수업자료"; check("숨은 항목만 빠짐", shell(f"cd '{there}' && find . -type f | sort").split("\n")[:-1] == ["./1강/강의안.txt", "./안내.txt"], shell(f"find '{there}'"))
    file("예시 수업자료/안내.txt", b"new"); asked = lambda: wait(lambda: state()["approvals"])
    check("같은 이름은 덮어쓰기 전에 물음", put(source) and asked() and "2개를 덮어쓰려고" in state()["approvals"][0]["title"], state()["approvals"]); time.sleep(0.6)
    check("취소하면 그대로", press("취소") and wait(lambda: result().get("failed")) and shell(f"cat '{there}/안내.txt'") == "old", result())
    check("허락하면 덮어씀", put(source) and asked() and (time.sleep(0.6) or press("2개 덮어쓰기")) and wait(lambda: result().get("failed") is False) and shell(f"cat '{there}/안내.txt'") == "new", result())
    check("맥의 원본 그대로", sorted(n for _, _, names in os.walk(source) for n in names) == sorted([".숨은 메모", "config", "강의안.txt", "안내.txt"]))
    sync = [("sync:", 0, lambda text: "없는 일:")]; sh("/bin/ls", POINT); adb.rules = sync; sh("/bin/cp", file("실패할 글.txt", b"again"), POINT); app.ask("tab", "전송")
    check("보내지 못하면 알림", wait(lambda: state()["progress"]["failed"] == 1, 40) and says("보내지 못함"), state()["progress"]); adb.rules = []; time.sleep(0.6)
    check("다시 보내기 단추", press("다시 보내기") and wait(lambda: state()["progress"]["waiting"] == 0 and shell(f"cat {ROOT}/실패할*") == "again"), state()["progress"])
    slow = lambda: setattr(adb, "rules", [("sync:", 3, None)]); busy = lambda: wait(lambda: state()["progress"]["waiting"] > 0, 5)
    slow(); sh("/bin/cp", file("취소할 글.txt", b"cancel"), POINT); busy(); time.sleep(0.6)
    check("전송 취소 단추는 맥에 남기고 알림", press("전송 취소") and wait(lambda: state()["unsent"] == 1) and says("1개를 보내지 못했습니다"), state()["unsent"]); adb.rules = []; app.ask("shown"); time.sleep(1)
    check("남은 파일을 Finder에서 보기", press("Finder에서 보기") and shown(f"{HOME}/hafs/unsent")); check("이어서 보내기 단추", press("이어서 보내기") and wait(lambda: state()["unsent"] == 0) and shell(f"cat {ROOT}/취소할*") == "cancel", state()["unsent"])
    slow(); sh("/bin/cp", file("꺼낼 때.txt", b"eject"), POINT); busy(); time.sleep(0.6)
    app.ask("menu", "꺼내기"); check("전송 중 꺼내기는 먼저 묻고, 취소하면 그대로", says("그때까지 케이블을 뽑지 마세요") and press("취소") and state()["phase"] == "connected")
    slow(); sh("/bin/cp", file("꺼낼 때 2.txt", b"eject"), POINT); busy(); time.sleep(0.6); app.ask("menu", "꺼내기")
    check("마친 뒤 꺼냄", says("그때까지 케이블을 뽑지 마세요") and press("마친 뒤 꺼내기") and wait(lambda: state()["phase"] == "ejected", 40) and shell(f"cat {ROOT}/꺼낼*") == "ejecteject" and state()["unsent"] == 0, state()["phase"])
    adb.rules = []; app.ask("tab", "기기"); time.sleep(0.6); press("다시 연결"); connected()
    slow(); sh("/bin/cp", file("끝낼 때.txt", b"quit"), POINT); busy(); time.sleep(0.6); app.ask("shown"); app.ask("answer", "취소"); app.ask("menu", "종료")
    check("전송 중 종료는 먼저 묻고, 취소하면 그대로", shown("저장하는 중입니다") and state()["phase"] == "connected" and app.poll() is None)
    slow(); sh("/bin/cp", file("끝낼 때 2.txt", b"quit"), POINT); busy(); time.sleep(0.6); app.ask("answer", "마치고 끝내기"); app.ask("menu", "종료")
    check("마치고 끝남", app.wait(60) == 0 and not mounted() and shell(f"cat {ROOT}/끝낼*") == "quitquit", shell(f"ls -la {ROOT}"))


def no_adb():
    """adb가 없을 때와 나중에 생겼을 때. 진짜 adb 서버(5037)는 건드리지 않는다."""
    adb = FakeAdb(SERIAL, ["FAKEA"]); free = socket.create_server(("127.0.0.1", 0)); port = free.getsockname()[1]; free.close(); settle()
    tool = f"{WORK}/adb"; launch("기기", type("Port", (), {"port": port}), path=tool)
    check("adb가 없으면 설치 방법을 알림", says("adb가 이 맥에 없습니다") and says("brew install"), state().get("problem"))
    open(tool, "w").write(f"""#!/bin/sh
[ "$1" = start-server ] && echo "$@" >> '{WORK}/불림'
"""); os.chmod(tool, 0o755); check("adb가 켜지 못하면 알림", says("adb 서버를 켜지 못했습니다") and open(f"{WORK}/불림").read().startswith("start-server"), state().get("problem"))
    adb.serve(port); check("설치하면 저절로 연결하고 알림이 사라짐", connected("FAKEA") and not state().get("problem"), state().get("problem")); quit()


dog = isolated.watchdog(300)
TESTS = [transfer, busy_quit, phones] if BUILT else [device, ai, transfer, busy_quit, phones, buttons, folder, no_adb] # ai는 device가 만든 파일을 쓴다.
try:
    for test in TESTS:
        if not rest or test.__name__ in rest: test()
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
