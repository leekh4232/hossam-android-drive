#!/usr/bin/env python3
"""시스템 파일과 앱 내부 파일을 막는지, 전체 연결(/sdcard)에서 모든 통로로 확인하는 시험.

사용법: python3 -I tests/access.py <기기 번호> <nfs|commands|app|mounted>
su를 쓸 수 있는 에뮬레이터에서만 돈다. 시험용 파일은 새로 만들고 끝나면 그것만 지운다.
"""
import glob, json, os, re, subprocess, sys, tempfile, time
from concurrent.futures import ThreadPoolExecutor

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import isolated, quiet
from isolated import HOME, POINT, mounted
from nfs_client import *

SERIAL, WHAT = sys.argv[1:3]
assert SERIAL.startswith("emulator-"), "에뮬레이터에서만 할 수 있음"
HERE = os.path.dirname(os.path.abspath(__file__))
HAFS = os.path.join(HERE, "../.build/release/andrive")
ADB = os.path.expanduser("~/Library/Android/sdk/platform-tools/adb")
UNSENT = f"{HOME}/hafs/unsent/1000000000-{SERIAL.replace('-', '')}"
WORK = tempfile.mkdtemp(prefix="hafs-", dir="/tmp")
BASE = "Download/hafs-access"; ROOT = f"/sdcard/{BASE}"
ZW, ZWJ, BOM, ACUTE = "\u200b", "\u200d", "\ufeff", "\u0301"
passed = failed = 0


def check(name, good, detail=""):
    global passed, failed
    passed, failed = passed + bool(good), failed + (not good)
    print(("통과  " if good else "실패  ") + name + (f"  {detail}" if not good else ""), flush=True)

def shell(command): return subprocess.run([ADB, "-s", SERIAL, "shell", command], capture_output=True, timeout=60).stdout.decode()
def root(command): return shell(f"su 0 sh -c {quote(command)}")
def quote(text): return "'" + text.replace("'", "'\\''") + "'"
def hafs(*args): return subprocess.run([HAFS, *args], capture_output=True, text=True, timeout=120).stdout
def run(*args, timeout=40):
    try:
        p = subprocess.run(args, capture_output=True, text=True, timeout=timeout); return p.returncode, (p.stdout + p.stderr).strip()
    except subprocess.TimeoutExpired: return -1, "시간 초과"
def wait(condition, timeout=30):
    end = time.time() + timeout
    while time.time() < end:
        if condition(): return True
        time.sleep(0.2)
    return False
def saved(): return wait(lambda: "에 저장됨. 케이블을" in hafs("status"))


def link(): root(f"cd /data/media/0/{BASE} && ln -s /storage/emulated/0/Android/media/hafs-guard link && ln -s /data/local link2")
def unlink(): root(f"rm -f /data/media/0/{BASE}/link /data/media/0/{BASE}/link2") # 바로 가기를 먼저 지워 그 너머를 건드리지 않는다.

GUARDED = "/sdcard/Android/media/hafs-guard /sdcard/Android/data/hafs-guard /sdcard/Android/obb/hafs-guard /sdcard/.hafsguard"

def prepare():
    shell(f"""for d in {GUARDED}; do mkdir -p $d/sub; echo secret > $d/secret.txt; echo x > $d/sub/x.bin; done
        mkdir -p {ROOT}/.cache {ROOT}/sub {ROOT}/swap; echo a > {ROOT}/a.txt; echo n > {ROOT}/.memo; echo c > {ROOT}/.cache/c.bin; echo s > {ROOT}/swap/s.txt""")
    link()
    assert "link2" in root(f"ls /data/media/0/{BASE}"), "바로 가기를 만들지 못함" # 안드로이드가 숨겨 adb 셸에는 보이지 않는다

def snapshot(inside=True):
    """막힌 곳의 이름, 크기, 시각, 내용"""
    return shell(f"find {GUARDED} -exec stat -c '%n %s %Y %F' {{}} + ; find {GUARDED} -type f -exec md5sum {{}} +; ls /sdcard/Android /sdcard/Android/media /sdcard/Android/obb; ls -a /sdcard | grep -v '^.hafs-trash$'" + (f"; cat {ROOT}/.memo {ROOT}/.cache/c.bin" if inside else ""))

BLOCKED = ["Android", "android", "ANDROID/data", "Android/media/hafs-guard/secret.txt", "/sdcard/Android/data/hafs-guard/secret.txt", "/sdcard//Android/obb", "/sdcard/./Android", "./android/media",
           "Download/../Android", "../sdcard/Android", f"And{ZW}roid", f"{BOM}Android/media/hafs-guard/secret.txt", f"Android/{ZWJ}media/hafs-guard/secret.txt", f"/sdcard/{ZWJ}Android",
           ".hafsguard", ".hafsguard/secret.txt", f"{ZW}.hafsguard/secret.txt", f"Download/{ZWJ}.hafs-x", f"{BASE}/.memo", f"{BASE}/.cache/c.bin", f"{BASE}/.{ACUTE}x", f"{BASE}/{ZW}",
           ".hafs-trash", ".nfs.x", f"{BASE}/link", f"{BASE}/link/secret.txt", f"{BASE}/link2/tmp", "/", "//", "/system/build.prop", "/data/local/tmp", "/vendor", "/proc/version", "/storage/emulated/0/Download",
           "/storage/self/primary/Download", "/mnt/sdcard/Download", "/mnt/user/0/emulated/0", "/SDCARD/Download", "/sdcard0", "/sdcard/../system/build.prop", f"/sdcard{ACUTE}/Download"]


def commands():
    def cli(*args):
        p = subprocess.run([HAFS, args[0], "--serial", SERIAL, "--json", *args[1:]], capture_output=True, text=True, timeout=60)
        return p.returncode, p.stdout + p.stderr
    file = f"{WORK}/넣을 것.txt"; open(file, "w").write("mine"); got = f"{WORK}/받음"; os.mkdir(got)
    server = subprocess.Popen([HAFS, "mcp", "--serial", SERIAL], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True); count = 0
    def tool(name, **args):
        nonlocal count; count += 1
        server.stdin.write(json.dumps({"jsonrpc": "2.0", "id": count, "method": "tools/call", "params": {"name": name, "arguments": args}}) + "\n"); server.stdin.flush()
        r = json.loads(server.stdout.readline())["result"]; return int(r["isError"]), r["content"][0]["text"]

    before = snapshot()
    ways = {"ls": lambda p: cli("ls", p), "pull": lambda p: cli("pull", p, got), "push": lambda p: cli("push", file, p), "push --overwrite": lambda p: cli("push", "--overwrite", file, p),
            "mkdir": lambda p: cli("mkdir", p), "mkdir 그 안에": lambda p: cli("mkdir", p + "/새것"), "mv 꺼내기": lambda p: cli("mv", p, f"{BASE}/꺼냄"), "mv 넣기": lambda p: cli("mv", f"{BASE}/a.txt", p),
            "mv 그 안에": lambda p: cli("mv", f"{BASE}/a.txt", p + "/a.txt"), "mv 폴더 넣기": lambda p: cli("mv", f"{BASE}/sub", p), "rm": lambda p: cli("rm", p, "--recursive", "--confirm"),
            "MCP list": lambda p: tool("andrive_list_files", path=p), "MCP pull": lambda p: tool("andrive_pull", phone_paths=[p], mac_folder=got), "MCP push": lambda p: tool("andrive_push", mac_paths=[file], phone_folder=p, overwrite=True),
            "MCP mkdir": lambda p: tool("andrive_make_folder", path=p), "MCP 꺼내기": lambda p: tool("andrive_move", path=p, new_path=f"{BASE}/꺼냄"), "MCP 넣기": lambda p: tool("andrive_move", path=f"{BASE}/a.txt", new_path=p),
            "MCP delete": lambda p: tool("andrive_delete", paths=[p], recursive=True, confirm=True)}
    for name, way in ways.items():
        # 「/」와 「//」는 맨 위 폴더가 아니라 기기 전체이므로 역시 거절해야 한다. MCP는 한 연결로 차례대로 묻는다.
        with ThreadPoolExecutor(1 if name.startswith("MCP") else 6) as pool: results = list(zip(BLOCKED, pool.map(way, BLOCKED)))
        bad = [(p, out[1]) for p, out in results if out[0] == 0 or "secret" in out[1].replace("secret.txt", "")]
        check(f"{name}: {len(BLOCKED)}가지 모두 거절", not bad, bad)
    os.mkdir(f"{WORK}/Android"); open(f"{WORK}/Android/x.txt", "w").write("x"); os.mkdir(f"{WORK}/.숨김"); open(f"{WORK}/.env", "w").write("x")
    check("맨 위로 Android 폴더 넣기 거절", cli("push", f"{WORK}/Android", "")[0] and cli("push", "--overwrite", f"{WORK}/Android", "/sdcard/")[0] and tool("andrive_push", mac_paths=[f"{WORK}/Android"], phone_folder="/sdcard")[0])
    check("숨은 파일 직접 넣기 거절", cli("push", f"{WORK}/.env", BASE)[0] and cli("push", f"{WORK}/.숨김", "")[0])
    cli("mkdir", f"{BASE}/Android"); check("아래 폴더의 Android를 맨 위로 옮기기 거절", cli("mv", f"{BASE}/Android", "/sdcard")[0] and cli("mv", f"{BASE}/Android", "")[0] and tool("andrive_move", path=f"{BASE}/Android", new_path="/sdcard")[0])
    check("시험 폴더 이름으로 우회 거절", all(cli("ls", "--test-folder", n)[0] for n in ("Android", "android", f"And{ZW}roid", "..", ".hafsguard")))
    check("가져온 것 없음", os.listdir(got) == [], os.listdir(got)); check("막힌 곳 그대로", snapshot() == before)
    top = json.loads(cli("ls")[1])["items"]; names = [i["name"] for i in top]
    check("맨 위 목록에 안 보임", "Download" in names and not [n for n in names if n.startswith(".") or n.lower() == "android"], names)
    names = [i["name"] for i in json.loads(cli("ls", BASE)[1])["items"]]; check("숨은 항목과 바로 가기가 안 보임", names == ["Android", "a.txt", "sub", "swap"], names)
    names = [i["name"] for i in json.loads(tool("andrive_list_files", path=BASE)[1])["items"]]; check("MCP 목록도 같음", names == ["Android", "a.txt", "sub", "swap"], names)

    # 허용된 폴더의 기본 작업
    for folder in ("DCIM", "Pictures", "Download", "Documents", "Music", "Movies", ""):
        at = f"{folder}/hafs 폴더" if folder else "hafs 폴더"
        steps = [cli("mkdir", at), cli("push", file, at), cli("ls", at), cli("mv", f"{at}/넣을 것.txt", f"{at}/바꿈.txt"), cli("pull", f"{at}/바꿈.txt", got), cli("rm", at, "--recursive", "--confirm")]
        same = open(f"{got}/바꿈.txt").read() == "mine"; os.remove(f"{got}/바꿈.txt")
        batch = json.loads(cli("trash")[1])[0]["id"]; steps.append(cli("restore", batch))
        back = shell(f"cat '/sdcard/{at}/바꿈.txt'") == "mine"; steps += [cli("rm", at, "--recursive", "--confirm"), cli("empty", json.loads(cli("trash")[1])[0]["id"], "--confirm")]
        check(f"기본 작업: {folder or '맨 위'}", same and back and not any(s[0] for s in steps), steps)

    # 숨은 항목이 든 폴더의 삭제, 되돌리기, 이동. 바로 가기는 안드로이드가 숨겨 폴더를 지울 수 없게 하므로 먼저 치운다.
    unlink()
    code, out = cli("pull", BASE, got); check("숨은 항목은 빼고 가져오기", code == 0 and sorted(os.listdir(f"{got}/hafs-access")) == ["Android", "a.txt", "sub", "swap"], out)
    hidden = lambda path: shell(f"cat {path}/.memo {path}/.cache/c.bin") == "n\nc\n"
    check("폴더 이동에 숨은 항목도 함께", cli("mv", BASE, "Documents/hafs-moved")[0] == 0 and hidden("/sdcard/Documents/hafs-moved") and cli("mv", "Documents/hafs-moved", BASE)[0] == 0 and hidden(ROOT))
    code, out = cli("rm", BASE, "--recursive", "--confirm"); check("폴더 삭제", code == 0 and not shell(f"ls -d {ROOT}"), out)
    batch = json.loads(cli("trash")[1])[0]; check("보관함 제목에 숨은 이름 없음", ".memo" not in batch["title"], batch)
    check("되돌리면 숨은 항목도 돌아옴", json.loads(cli("restore", batch["id"])[1])["restored"] and hidden(ROOT))

    link()
    # 보관함에 막힌 이름이 들어 있을 때. 묶음은 누군가 미리 심어 둔 것으로 본다.
    plant = "/sdcard/.hafs-trash/2000000000000-abcd1234"
    shell(f"mkdir -p {plant}/Android/media/hafs-guard {plant}/.hafsguard {plant}/{BASE}/link; for f in Android/media/hafs-guard/evil.txt .hafsguard/evil.txt .evil {BASE}/link/evil.txt {BASE}/ok.txt; do echo e > {plant}/$f; done")
    before = snapshot(); code, out = cli("restore", plant.split("/")[-1]); kept = json.loads(out).get("kept", [])
    check("되돌리기: 시스템 항목은 남기고 허용된 것만", {"Android", ".hafsguard", ".evil", f"{BASE}/link"} == set(kept) and shell(f"cat {ROOT}/ok.txt") == "e\n", out)
    check("되돌리기 뒤 막힌 곳 그대로", snapshot() == before)
    check("틀린 묶음 이름 거절", all(cli(c, b, *f)[0] for b in ("..", "../Android", "x/../..", f"{ZW}..") for c, f in (("restore", []), ("empty", ["--confirm"]))))
    cli("empty", plant.split("/")[-1], "--confirm"); check("비우기 뒤 막힌 곳 그대로", snapshot() == before)
    server.stdin.close(); server.wait(20)


def nfs(source):
    host, path = source; c = Client(host); st, top = c.mount(path); assert st == 0
    names = c.list(top)[1]; check("맨 위 목록에 안 보임", "Download" in names and not [n for n in names if n not in (".", "..") and (n.startswith(".") or n.lower() == "android")], names)
    check("READDIR도 같음", sorted(c.list(top, False)[1]) == sorted(names))
    st, download = c.lookup(top, "Download"); st, base = c.lookup(download, "hafs-access"); st, file = c.lookup(base, "a.txt"); st, sub = c.lookup(base, "sub")
    check("숨은 항목과 바로 가기가 안 보임", sorted(c.list(base)[1]) == [".", "..", "a.txt", "sub", "swap"], c.list(base)[1])
    before = snapshot(); bad = []
    tops = ["Android", "android", "ANDROID", f"And{ZW}roid", f"{ZWJ}Android", f"Android{BOM}", ".hafsguard", f"{ZW}.hafsguard", ".new", ".hafs-trash", ".hafs-x.part", ".Trashes", ".nfs.x"]
    inside = [".memo", ".cache", ".new", f".{ACUTE}x", f"{ZW}.memo", ".hafs-x.part"]
    for folder, blocked in ((top, tops), (base, inside + ["link", "link2"])):
        for n in blocked:
            tries = {"찾기": c.lookup(folder, n)[0], "삭제": c.remove(folder, n), "폴더 삭제": c.rmdir(folder, n), "꺼내기": c.rename(folder, n, base, "꺼냄")}
            if not n.startswith("link"):
                tries |= {"만들기": c.create(folder, n)[0], "새로 만들기": c.create(folder, n, 2)[0], "새 폴더": c.mkdir(folder, n), "폴더 이름 바꾸기": c.rename(base, "sub", folder, n)}
                if not n.startswith(".nfs."): tries["이름 바꾸기"] = c.rename(base, "a.txt", folder, n)
            bad += [(n, k, v) for k, v in tries.items() if v not in (NOENT, INVAL)]
    check("이름으로 하는 요청 모두 거절", not bad, bad)
    check("경로 넣은 이름 거절", all(c.lookup(top, n)[0] == NOENT and c.create(top, n)[0] == INVAL and c.mkdir(top, n) == INVAL for n in ("Android/media", "Download/../Android", f"Android/{ZWJ}media")))
    check("맨 위에서 ..은 제자리", c.lookup(top, "..")[1] == top)
    known, allowed = {}, {c.getattr(h)[1]["id"] for h in (top, download, base, file, sub)}
    for n in names[2:]: allowed.add(c.getattr(c.lookup(top, n)[1])[1]["id"])
    for h, l in ((download, c.list(download)[1]), (base, c.list(base)[1])): allowed |= {c.getattr(c.lookup(h, n)[1])[1]["id"] for n in l}
    found = {i for i in range(3000) if c.getattr(top[:16] + struct.pack(">Q", i))[0] == 0}
    check("번호를 바꾼 손잡이로 숨은 것을 못 봄", found <= allowed, found - allowed)

    # 허용된 폴더의 손잡이를 받은 뒤, 기기에서 그 자리를 막힌 곳으로 가는 바로 가기로 바꾼다.
    st, swap = c.lookup(base, "swap"); st, inner = c.lookup(swap, "s.txt")
    root(f"cd /data/media/0/{BASE} && mv swap swap2 && ln -s /storage/emulated/0/Android/media/hafs-guard swap")
    check("바꿔치기 확인", "swap -> " in root(f"ls -l /data/media/0/{BASE}"))
    tries = {"읽기": c.readfile(inner, 0, 10)[0], "새 폴더": c.mkdir(swap, "evil"), "파일 삭제": c.remove(swap, "s.txt"), "폴더 삭제": c.rmdir(base, "swap"), "꺼내기": c.rename(swap, "s.txt", base, "꺼냄"), "넣기": c.rename(base, "sub", swap, "sub")}
    check("받아 둔 손잡이로 바로 가기를 못 넘어감", all(tries.values()), tries)
    st, h = c.create(swap, "evil.txt"); st or c.write(h, 0, b"evil", 2); time.sleep(5)
    st, listed = c.list(swap); check("바로 가기 너머 목록이 안 보임", "secret.txt" not in listed, listed)
    check("거절된 뒤 막힌 곳 그대로", snapshot() == before, "")
    root(f"cd /data/media/0/{BASE} && rm swap && mv swap2 swap"); hafs("cancel"); time.sleep(5.5)

    st, h = c.create(base, "새 파일.txt"); c.write(h, 0, b"hello", 2); check("기본 작업: 만들기와 저장", wait(lambda: shell(f"cat '{ROOT}/새 파일.txt'") == "hello"), hafs("status")) # 앞에서 거절된 evil.txt가 맥에 남아 「모두 저장됨」은 나오지 않는다.
    check("기본 작업: 이름 바꾸기, 읽기, 삭제", c.rename(base, "새 파일.txt", base, "바꿈.txt") == 0 and c.readfile(c.lookup(base, "바꿈.txt")[1], 0, 9)[1] == b"hello" and c.remove(base, "바꿈.txt") == 0)
    check("아래 폴더의 Android는 보통 이름", c.mkdir(base, "Android") == 0 and c.rename(base, "Android", top, "Android") == INVAL and c.rmdir(base, "Android") == 0)
    for n in ("a.txt",): c.remove(base, n)
    c.rmdir(base, "sub"); st, swap = c.lookup(base, "swap"); c.remove(swap, "s.txt"); c.rmdir(base, "swap")
    unlink(); st = c.rmdir(download, "hafs-access"); check("숨은 항목만 남은 폴더 삭제", st == 0 and not shell(f"ls -d {ROOT}"), (st, shell(f"ls -la {ROOT}")))
    batch = shell("ls /sdcard/.hafs-trash | tail -1").strip(); check("숨은 항목이 보관함에 있음", shell(f"cat /sdcard/.hafs-trash/{batch}/{BASE}/.memo") == "n\n")


def volume():
    before = snapshot()
    code, out = run("/bin/ls", "-a", POINT); check("맨 위 목록에 안 보임", code == 0 and "Download" in out and not re.search(r"(?im)^(android|\.hafs.*|\.trash.*)$", out), out)
    at = f"{POINT}/{BASE}"; file = f"{WORK}/넣을 것.txt"; open(file, "w").write("mine"); bad = []
    for n in ["Android", "android", f"And{ZW}roid", "Download/../Android", ".hafsguard", ".hafs-trash", f"{BASE}/.cache", f"{BASE}/link"]:
        p = f"{POINT}/{n}"
        for args in (["ls", p], ["ls", p + "/"], ["cat", p + "/secret.txt"], ["mkdir", p + "/evil"], ["cp", file, p + "/evil.txt"], ["mv", p, f"{at}/꺼냄"], ["rm", "-r", p], ["rmdir", p]) + ((["mkdir", p], ["cp", file, p], ["mv", f"{at}/sub", p]) if not n.endswith("link") else ()):
            tool = next(f"{d}/{args[0]}" for d in ("/bin", "/usr/bin") if os.path.exists(f"{d}/{args[0]}"))
            if run(tool, *args[1:])[0] == 0: bad.append(args)
    check("명령으로 모두 거절", not bad, bad)
    check("바로 가기 만들기 거절", run("/bin/ln", "-s", "/system", f"{at}/새 링크")[0] != 0)
    def tell(s):
        code, out = finder(s)
        if "-1712" in out: check("Finder가 답함", False, f"화면에 묻는 창이 떴을 수 있어 멈춤: {s}"); raise SystemExit(1)
        return code, out
    finder = lambda s: run("/usr/bin/osascript", "-e", f'with timeout of 12 seconds\ntell application "Finder" to {s}\nend timeout'); item = lambda p: f'(POSIX file "{p}" as alias)'
    code, out = tell(f"get name of every item of {item(POINT)}"); check("Finder 목록에 안 보임", code == 0 and "Download" in out and "Android" not in out and ".hafs" not in out, out)
    os.mkdir(f"{WORK}/Android"); open(f"{WORK}/Android/evil.txt", "w").write("e")
    tries = {"새 폴더": tell(f'make new folder at {item(POINT)} with properties {{name:"Android"}}'), "이름 바꾸기": tell(f'set name of {item(at + "/sub")} to ".숨김"'), "열기": tell(f"get name of every item of {item(POINT + '/Android')}"),
             "삭제": tell(f"delete {item(POINT + '/Android')}")}
    check("Finder로 모두 거절", all(code for code, _ in tries.values()), tries)
    code, out = tell(f"duplicate {item(WORK + '/Android')} to {item(POINT)}"); check("Finder로 Android 폴더 넣기 거절", code != 0, out)
    os.mkdir(f"{WORK}/섞임"); [open(f"{WORK}/섞임/{n}", "w").write("x") for n in ("b.txt", ".env")]
    code, out = tell(f"duplicate {item(WORK + '/섞임')} to {item(at)}"); print("      숨은 파일이 든 폴더를 Finder로 넣은 결과:", code, out, run("/bin/ls", f"{at}/섞임"))
    check("묻는 창이 뜨지 않음", run("/usr/bin/pgrep", "-x", "SecurityAgent")[0] != 0)
    check("거절된 뒤 막힌 곳 그대로", snapshot() == before)
    for folder in ("DCIM", "Pictures"):
        code, out = tell(f"duplicate {item(file)} to {item(f'{POINT}/{folder}')}"); check(f"Finder로 넣기: {folder}", code == 0 and saved() and shell(f"cat '/sdcard/{folder}/넣을 것.txt'") == "mine", out)
        code, out = tell(f"delete {item(f'{POINT}/{folder}/넣을 것.txt')}"); time.sleep(1); check(f"Finder로 삭제: {folder}", code == 0 and not shell(f"ls /sdcard/{folder} | grep 넣을"), out)
    # 열어 둔 파일을 지우면 macOS가 .nfs.으로 시작하는 이름을 잠시 붙인다.
    reader = subprocess.Popen(["/usr/bin/tail", "-f", f"{at}/a.txt"], stdout=subprocess.PIPE); time.sleep(1)
    code, out = run("/bin/rm", f"{at}/a.txt"); time.sleep(1); check("열린 파일 삭제", code == 0 and "a.txt" not in run("/bin/ls", at)[1], out)
    reader.kill(); reader.wait(); time.sleep(2); check("열린 파일이 원래 이름으로 보관됨", shell(f"find /sdcard/.hafs-trash -name a.txt -o -name '.nfs*'; ls -a {ROOT}").count(".nfs") == 0 and "a.txt" in shell("find /sdcard/.hafs-trash -name a.txt"))
    before = snapshot(inside=False)
    unlink(); code, out = tell(f"delete {item(at)}"); time.sleep(1); check("Finder로 숨은 항목이 든 폴더 삭제", code == 0 and not shell(f"ls -d {ROOT}"), (out, shell(f"ls -laR {ROOT}")))
    check("삭제 뒤 막힌 곳 그대로", snapshot(inside=False) == before)


def resend():
    before = snapshot(); check("이어서 보낼 폴더가 비어 있음", not os.path.exists(UNSENT))
    for relative in ("Android/media/hafs-guard/evil.txt", ".hafsguard/evil.txt", f"{BASE}/link/evil.txt", f"{BASE}/ok.txt"):
        os.makedirs(os.path.dirname(f"{UNSENT}/{relative}"), exist_ok=True); open(f"{UNSENT}/{relative}", "w").write("e")
    hafs("resend"); wait(lambda: shell(f"cat {ROOT}/ok.txt") == "e", 20); time.sleep(2)
    left = sorted(os.path.relpath(f"{d}/{f}", UNSENT) for d, _, fs in os.walk(UNSENT) for f in fs)
    check("이어서 보내기: 허용된 것만 보냄", left == sorted([".hafsguard/evil.txt", "Android/media/hafs-guard/evil.txt", f"{BASE}/link/evil.txt"]), left)
    check("이어서 보낸 뒤 막힌 곳 그대로", snapshot() == before)
    state = json.loads(hafs("status", "--json")); check("까닭 표시", "못했습니다" in (state.get("problem") or ""), state.get("problem"))
    subprocess.run(["/bin/rm", "-r", UNSENT])


dog = server = None
try:
    prepare(); log = open("/tmp/hafs-access.log", "w")
    if WHAT != "commands":
        dog = isolated.watchdog(400, 20)
        mode = {"nfs": ["start", "--all", "--no-mount"], "mounted": ["start", "--all"]}.get(WHAT)
        server = subprocess.Popen([HAFS, *mode, "--serial", SERIAL], stdout=log, stderr=log, stdin=subprocess.DEVNULL) if mode else \
            quiet.opened(glob.glob(f"{HERE}/../dist/*.app/Contents/MacOS/andrive")[0], "--adb", "/none", "--hidden", "--test-answer", "yes", "--serial", SERIAL)
        ready = {"nfs": lambda: "서버만 켰습니다" in open("/tmp/hafs-access.log").read(), "mounted": mounted, "app": lambda: json.loads(hafs("status", "--json"))["phase"] == "connected"}[WHAT]
        check("전체 연결", wait(ready))
    if WHAT == "nfs": port, path = re.search(r"포트 (\d+) 경로 (.+)", open("/tmp/hafs-access.log").read()).groups(); nfs((int(port), path))
    if WHAT in ("commands", "app"): commands()
    if WHAT == "app": resend()
    if WHAT == "mounted": volume()
finally:
    if server:
        out = hafs("stop"); check("정상으로 꺼냄", not mounted(), out)
        if server.poll() is None: server.terminate(); server.wait(20)
    if dog: dog.terminate()
    unlink()
    shell(f"rm -rf {GUARDED} {ROOT} /sdcard/Documents/hafs-moved /sdcard/.hafs-trash")
    isolated.remove()
    subprocess.run(["/bin/rm", "-r", WORK]) # 이 시험이 방금 만든 임시 폴더
print(f"\n통과 {passed}, 실패 {failed}")
sys.exit(failed > 0)
