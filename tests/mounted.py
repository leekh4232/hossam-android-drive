#!/usr/bin/env python3
"""실제로 마운트해서 하는 시험. 감시 프로세스(watchdog.sh)를 함께 켠다.

사용법: python3 -I tests/mounted.py <기기 번호> <basic|big|folder|many|cut|crash|orphan|guard|freeze|replug|finder|finder-cut|soak> [크기 MB, soak는 초] [--visible]
기기에는 새로 만드는 시험 폴더만 쓴다. cut과 freeze는 에뮬레이터를 끄거나 멈추므로 에뮬레이터에서만 돈다.
"""
import glob, hashlib, os, re, signal, subprocess, sys, tempfile, threading, time, unicodedata

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import isolated
from isolated import HOME, POINT, SUPPORT, mounted

SERIAL, WHAT = sys.argv[1:3]
SIZE = int(next((a for a in sys.argv[3:] if a.isdigit()), 2048))
VISIBLE = "--visible" in sys.argv or WHAT.startswith("finder")
HERE = os.path.dirname(os.path.abspath(__file__))
HAFS = os.path.join(HERE, "../.build/release/andrive")
ADB = os.path.expanduser("~/Library/Android/sdk/platform-tools/adb")
FOLDER = "hafs-mounted"
ROOT = f"/sdcard/{FOLDER}"
WORK = tempfile.mkdtemp(prefix="hafs-", dir="/tmp")
LOG = "/tmp/hafs-mounted.log" # 감시 기록은 /tmp/hafs-watchdog.log
passed = failed = 0


def check(name, good, detail=""):
    global passed, failed
    passed, failed = passed + bool(good), failed + (not good)
    print(("통과  " if good else "실패  ") + name + (f"  {detail}" if detail != "" else ""), flush=True)


def run(*args, timeout=60):
    """마운트한 폴더는 이 프로세스가 직접 만지지 않는다. 멈춰도 시험은 계속되게 한다."""
    start = time.time()
    p = subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    try:
        out, _ = p.communicate(timeout=timeout)
        return p.returncode, out.decode(errors="replace").strip(), time.time() - start
    except subprocess.TimeoutExpired:
        p.kill()
        return -1, f"{timeout}초 안에 끝나지 않음", time.time() - start


def shell(command, timeout=120): return subprocess.run([ADB, "-s", SERIAL, "shell", command], capture_output=True, timeout=timeout).stdout
def hafs(*args): return run(HAFS, *args, timeout=600)[1]
def digest(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while block := f.read(1 << 22): h.update(block)
    return h.hexdigest()

def saved(timeout=60):
    end = time.time() + timeout
    while time.time() < end:
        if "에 저장됨. 케이블을" in hafs("status"): return True
        time.sleep(0.2)
    return False

def wait(condition, timeout):
    start = time.time()
    while time.time() - start < timeout:
        if condition(): return time.time() - start
        time.sleep(0.1)
    return None

def random_file(name, megabytes):
    path = f"{WORK}/{name}"
    with open(path, "wb") as f:
        for _ in range(megabytes // 4): f.write(os.urandom(1 << 22))
    return path

def emulator():
    out = run("/usr/bin/pgrep", "-f", f"qemu-system.*-avd hafs-test -port {SERIAL.split('-')[1]} ")[1].split()
    assert SERIAL.startswith("emulator-") and len(out) == 1, "에뮬레이터 하나만 대상으로 할 수 있음"
    return int(out[0])


def basic():
    big = random_file("보낼 파일 20MB.bin", 20)
    names = ["한글 이름.txt", "it's $5 & #1.txt", unicodedata.normalize("NFD", "자모 분리.txt"), " 앞 공백.txt", "[a] %20 🎉.txt"]
    os.mkdir(f"{WORK}/묶음")
    for n in names: open(f"{WORK}/묶음/{n}", "w").write(n)
    code, out, took = run("/bin/cp", big, POINT); check("cp로 넣기", code == 0, f"{took:.2f}초 {out}")
    code, out, took = run("/bin/cp", "-R", f"{WORK}/묶음", POINT); check("cp -R로 폴더 넣기", code == 0, out)
    check("기기 저장 완료", saved())
    check("기기 내용 일치", shell(f"sha256sum '{ROOT}/보낼 파일 20MB.bin'").split()[0].decode() == digest(big))
    on_phone = shell(f"ls -a '{ROOT}/묶음'").decode()
    check("이름이 기기에 그대로 있음", all(unicodedata.normalize("NFC", n) in on_phone for n in names))
    code, out, _ = run("/bin/ls", f"{POINT}/묶음"); check("ls로 보기", code == 0 and len(out.splitlines()) == 5, out if code else "")
    code, out, _ = run("/bin/cp", "-R", f"{POINT}/묶음", f"{WORK}/받음"); check("폴더 가져오기", code == 0, out)
    contents = lambda d: sorted((unicodedata.normalize("NFC", n), open(f"{d}/{n}", "rb").read()) for n in os.listdir(d))
    check("가져온 폴더 일치", contents(f"{WORK}/묶음") == contents(f"{WORK}/받음"))
    shell(f"head -c 30000000 /dev/urandom > {ROOT}/phone.bin"); time.sleep(6)
    code, out, took = run("/bin/cp", f"{POINT}/phone.bin", WORK); check("기기에서 만든 파일 가져오기", code == 0, f"{took:.2f}초 {out}")
    check("가져온 내용 일치", digest(f"{WORK}/phone.bin").encode() == shell(f"sha256sum {ROOT}/phone.bin").split()[0])
    check("이름 바꾸기", run("/bin/mv", f"{POINT}/phone.bin", f"{POINT}/바꾼 이름.bin")[0] == 0 and "바꾼 이름.bin" in shell(f"ls {ROOT}").decode())
    check("새 폴더", run("/bin/mkdir", f"{POINT}/새 폴더")[0] == 0)
    check("폴더로 이동", run("/bin/mv", f"{POINT}/바꾼 이름.bin", f"{POINT}/새 폴더")[0] == 0 and "바꾼" in shell(f"ls '{ROOT}/새 폴더'").decode())
    check("덧붙이기", run("/bin/sh", "-c", f'echo 끝 >> "{POINT}/묶음/한글 이름.txt"')[0] == 0 and saved() and shell(f"cat '{ROOT}/묶음/한글 이름.txt'").decode() == "한글 이름.txt끝\n")
    check("기기가 받지 않는 문자는 바로 오류", run("/usr/bin/touch", f"{POINT}/a?b")[0] != 0)
    run("/usr/bin/touch", f"{POINT}/.DS_Store", f"{POINT}/._x")
    code, out, _ = run("/bin/rm", "-r", f"{POINT}/묶음", f"{POINT}/새 폴더"); check("폴더째 삭제", code == 0 and "묶음" not in shell(f"ls {ROOT}").decode(), out)
    code, out, _ = run("/bin/df", "-h", POINT); check("남은 용량", code == 0, out.splitlines()[-1])
    time.sleep(2)
    check("맥 전용 파일이 기기에 없음", not shell(f"find {ROOT} -name .DS_Store -o -name '._*'").strip())


def big():
    path = random_file("큰 파일.bin", SIZE); size = os.path.getsize(path); want = digest(path)
    poke = Poke()
    code, out, took = run("/bin/cp", path, POINT, timeout=600)
    check(f"{SIZE}MB 맥에 임시 보관", code == 0, f"{took:.1f}초, {size / took / 1e6:.0f}MB/s {out}")
    start = time.time(); ok = saved(900); took2 = time.time() - start
    check("기기 저장 완료", ok, f"복사 뒤 {took2:.1f}초, 처음부터 {size / (took + took2) / 1e6:.0f}MB/s")
    check("기기 내용 일치", shell(f"sha256sum '{ROOT}/큰 파일.bin'", 600).split()[0].decode() == want)
    os.remove(path)
    code, out, took = run("/bin/cp", f"{POINT}/큰 파일.bin", path, timeout=600)
    check("가져오기", code == 0, f"{took:.1f}초, {size / took / 1e6:.0f}MB/s {out}")
    check("가져온 내용 일치", code == 0 and digest(path) == want)
    poke.report(10)


def folder():
    shell(f"mkdir {ROOT}/many; cd {ROOT}/many; for i in $(seq 1 2000); do echo $i > \"파일 $i.txt\"; done")
    for title in ("처음", "다시"):
        code, out, took = run("/bin/ls", "-l", f"{POINT}/many"); check(f"2천 개 ls -l ({title})", len(out.splitlines()) == 2001, f"{took:.2f}초")
    code, out, took = run("/bin/cp", "-R", f"{POINT}/many", WORK, timeout=300); check("2천 개 가져오기", len(os.listdir(f"{WORK}/many")) == 2000, f"{took:.1f}초 {out[:200]}")
    code, out, took = run("/bin/cp", "-R", f"{WORK}/many", f"{POINT}/back", timeout=300); check("2천 개 넣기(맥 보관)", code == 0, f"{took:.1f}초 {out[:200]}")
    start = time.time(); ok = saved(600)
    check("2천 개 기기 저장", ok and int(shell(f"ls {ROOT}/back | wc -l")) == 2000, f"{time.time() - start:.1f}초")
    code, out, took = run("/bin/rm", "-r", f"{POINT}/many", timeout=600); check("2천 개 삭제", code == 0, f"{took:.1f}초 {out[:200]}")


def many():
    """앱이 한꺼번에 열 수 있는 파일보다 훨씬 많은 1만 개. 몇 개라도 빠지거나 비면 안 된다."""
    count = 10_000; want = sorted(f"{i}\n".encode() for i in range(count))
    contents = lambda d: sorted(open(f"{d}/{n}", "rb").read() for n in os.listdir(d))
    shell(f"mkdir {ROOT}/many; cd {ROOT}/many; for k in 0 1 2 3 4 5 6 7; do for i in $(seq $k 8 {count - 1}); do echo $i > \"파일 $i.txt\"; done & done; wait", timeout=600)
    code, out, took = run("/bin/cp", "-R", f"{POINT}/many", WORK, timeout=400); check("1만 개 가져오기", code == 0 and contents(f"{WORK}/many") == want, f"{took:.1f}초 {out[:200]}")
    code, out, took = run("/bin/cp", "-R", f"{WORK}/many", f"{POINT}/back", timeout=400); check("1만 개 넣기(맥 보관)", code == 0, f"{took:.1f}초 {out[:200]}")
    start = time.time(); ok = saved(600)
    check("1만 개 기기 저장", ok and shell(f"cd {ROOT}/back; cat * | sort -n | sha256sum").split()[0].decode() == hashlib.sha256(b"".join(sorted(want, key=int))).hexdigest(), f"{time.time() - start:.1f}초")


class Poke:
    """시험하는 동안 다른 프로그램처럼 볼륨을 계속 써 보고, 가장 오래 막힌 시간을 잰다."""
    def __init__(self, write=False):
        self.slowest, self.stop = {}, threading.Event()
        targets = [("stat", "/usr/bin/stat", POINT), ("ls", "/bin/ls", "-l", POINT), ("df", "/bin/df"), ("상위 폴더 보기", "/bin/ls", "-l", os.path.dirname(POINT))]
        if write: targets.append(("쓰기", "/bin/sh", "-c", f'echo x > "{POINT}/poke.txt"'))
        self.threads = [threading.Thread(target=self.loop, args=t, daemon=True) for t in targets]
        for t in self.threads: t.start()
    def loop(self, name, *args):
        while not self.stop.is_set():
            self.slowest[name] = max(self.slowest.get(name, 0), run(*args, timeout=90)[2]); time.sleep(0.05)
    def report(self, limit):
        self.stop.set()
        for t in self.threads: t.join()
        check(f"다른 프로그램이 {limit}초 넘게 막히지 않음", max(self.slowest.values()) < limit, "가장 오래 막힌 시간: " + ", ".join(f"{k} {v:.2f}초" for k, v in self.slowest.items()))


def soak():
    """계속 쓰면서 켜 두어, 볼륨이 스스로 빠지거나 느려지지 않는지 본다."""
    poke = Poke(write=True); time.sleep(SIZE)
    check(f"{SIZE}초 동안 볼륨 유지", mounted()); poke.report(10); check("기기 저장 완료", saved())


def interrupted(break_it, limit):
    """전송 중 끊고, 볼륨이 사라지는 시간과 그동안 다른 프로그램이 막힌 시간을 잰다."""
    path = random_file("큰 파일.bin", SIZE)
    code, _, _ = run("/bin/cp", path, POINT, timeout=600); check("맥에 임시 보관", code == 0)
    # 끊기는 순간에도 볼륨을 쓰고 있는 프로그램들
    poke = Poke(write=True)
    started = wait(lambda: re.search(r"큰 파일.bin  \d+.* / ", hafs("status")), 60)
    check("전송 중", started is not None, hafs("status").splitlines()[-1])
    start = time.time(); break_it()
    gone = wait(lambda: not mounted(), limit)
    check(f"볼륨 사라짐({limit}초 안)", gone is not None, f"{gone and round(gone, 2)}초")
    time.sleep(2); poke.report(30)
    return path


def rescued(path):
    server.wait(60)
    found = max(glob.glob(f"{HOME}/hafs/unsent/*/큰 파일.bin"), key=os.path.getmtime, default=None)
    check("보내지 못한 파일이 맥에 그대로 남음", found and digest(found) == digest(path), found)


def cut():
    pid = emulator()
    rescued(interrupted(lambda: os.kill(pid, signal.SIGKILL), 60))


def crash():
    interrupted(lambda: server.kill(), 60)
    check("임시 파일이 맥에 남음", glob.glob(f"{SUPPORT}/staging/*/*"))


def freeze():
    """연결된 채 얼어붙은 기기. 아무것도 하지 않아도 60초 남짓 뒤 스스로 꺼내야 한다."""
    pid = emulator()
    try: rescued(interrupted(lambda: os.kill(pid, signal.SIGSTOP), 90))
    finally: os.kill(pid, signal.SIGCONT)


def replug():
    """기기는 켜진 채 연결만 끊긴 경우. 다시 켜면 남은 임시 파일을 치우는지도 본다."""
    global server
    rescued(interrupted(lambda: subprocess.run([ADB, "-s", SERIAL, "reconnect"]), 60))
    print("      끊긴 직후 기기의 임시 파일:", shell(f"ls -a {ROOT} | grep part").decode().split() or "없음")
    server = subprocess.Popen([HAFS, "start", "--serial", SERIAL, "--test-folder", FOLDER, "--hidden"], stdout=log, stderr=log, start_new_session=True)
    check("다시 연결", wait(mounted, 20) is not None)
    check("남은 임시 파일 정리", not shell(f"ls -a {ROOT} | grep part").strip())
    check("정상 종료", "볼륨을 꺼냈습니다" in hafs("stop"))


def osa(script, timeout=60): return run("/usr/bin/osascript", "-e", script, timeout=timeout)
def tell(command, timeout=60): return osa(f'tell application "Finder" to {command}', timeout)
def item(path): return f'(POSIX file "{path}" as alias)'


def finder():
    path = random_file("파인더 20MB.bin", 20); open(f"{WORK}/한글 이름.txt", "w").write("시험")
    os.mkdir(f"{WORK}/받음")
    for name in ("파인더 20MB.bin", "한글 이름.txt"):
        code, out, took = tell(f'duplicate {item(f"{WORK}/{name}")} to {item(POINT)}'); check(f"Finder로 넣기: {name}", code == 0, f"{took:.1f}초 {out if code else ''}")
    check("기기 저장 완료", saved())
    check("기기 내용 일치", shell(f"sha256sum '{ROOT}/파인더 20MB.bin'").split()[0].decode() == digest(path))
    code, out, _ = tell(f'set name of {item(POINT + "/한글 이름.txt")} to "바꾼 이름.txt"'); check("Finder로 이름 바꾸기", code == 0 and "바꾼 이름.txt" in shell(f"ls {ROOT}").decode(), out)
    code, out, _ = tell(f'make new folder at {item(POINT)} with properties {{name:"새 모음"}}'); check("Finder로 새 폴더", code == 0 and "새 모음" in shell(f"ls {ROOT}").decode(), out if code else "")
    code, out, _ = tell(f'move {item(POINT + "/바꾼 이름.txt")} to {item(POINT + "/새 모음")}'); check("Finder로 옮기기", code == 0 and "바꾼" in shell(f"ls '{ROOT}/새 모음'").decode(), out if code else "")
    code, out, took = tell(f'duplicate {item(POINT + "/파인더 20MB.bin")} to {item(WORK + "/받음")}'); check("Finder로 가져오기", code == 0 and digest(f"{WORK}/받음/파인더 20MB.bin") == digest(path), f"{took:.1f}초 {out if code else ''}")
    print("      Finder가 보는 볼륨:", tell("get {name, format, ejectable, local volume, capacity, free space} of every disk")[1])
    code, out, took = tell(f'delete {item(POINT + "/새 모음")}', 20); time.sleep(1)
    left = shell(f"ls -a {ROOT}").decode().split("\n"); check("Finder로 삭제", code == 0 and "새 모음" not in left, f"{took:.1f}초 {out} 남은 것 {left}")
    check("맥 전용 파일이 기기에 없음", not shell(f"find {ROOT} -name .DS_Store -o -name '._*'").strip())


def finder_cut():
    """Finder 창을 띄우고 Finder로 넣은 파일을 보내는 중에 끊는다. Finder가 답하지 않는 가장 긴 시간을 잰다."""
    path = random_file("큰 파일.bin", SIZE); pid = emulator()
    tell(f"open {item(POINT)}")
    code, out, took = tell(f'duplicate {item(path)} to {item(POINT)}', 300); check("Finder로 넣기", code == 0, f"{took:.1f}초 {out if code else ''}")
    check("전송 중", wait(lambda: re.search(r"큰 파일.bin  \d+.* / ", hafs("status")), 60) is not None, hafs("status").splitlines()[-1])
    os.kill(pid, signal.SIGKILL); start = time.time(); slow, gone = 0, None
    while time.time() - start < 25:
        slow = max(slow, tell("get name of every window", 90)[2])
        if gone is None and not mounted(): gone = time.time() - start
    check("볼륨 사라짐", gone is not None, f"{gone and round(gone, 2)}초")
    check("Finder가 멈추지 않음", slow < 10, f"가장 느린 답 {slow:.2f}초")
    print("      남은 Finder 창:", tell("get name of every window")[1])
    rescued(path)


def guard_name():
    """이 시험의 감시 프로세스만 찾는 이름. 볼륨 주소가 없으면 설치해 쓰고 있는 앱의 것까지 잡으므로 멈춘다."""
    source = isolated.source()
    assert source, "마운트한 볼륨이 없음"
    return f"andrive __guard {re.escape(source)}"


def guard():
    """앞 연결의 감시 프로세스가 늦게 깨어나도 새 볼륨을 끄지 않고, 끝난 뒤 남지도 않는지 본다."""
    ours = guard_name(); guards = lambda: run("/usr/bin/pgrep", "-f", ours)[1].split()
    check("감시 프로세스 하나", len(guards()) == 1, guards())
    old = subprocess.Popen([HAFS, "__guard", "127.0.0.1:/0123"], stdin=subprocess.PIPE)
    old.stdin.close(); check("앞 감시 프로세스 끝남", old.wait(10) == 0)
    time.sleep(1); check("새 볼륨 유지", mounted())
    check("정상 종료", "볼륨을 꺼냈습니다" in hafs("stop")); time.sleep(1); check("남은 감시 프로세스 없음", not guards(), guards())


def orphan():
    """감시 프로세스까지 함께 죽으면 macOS의 deadtimeout만 남는다."""
    ours = guard_name()
    def both():
        subprocess.run(["/usr/bin/pkill", "-9", "-f", ours]); server.kill()
    interrupted(both, 90)


dog = isolated.watchdog(1800 if WHAT == "many" else 900 if WHAT in ("big", "folder", "soak") else 240, 80 if WHAT == "orphan" else 20)
signal.signal(signal.SIGTERM, lambda *_: sys.exit("시간 제한으로 멈춤")) # 멈춰도 아래 뒷정리는 한다.
log = open(LOG, "w")
start = time.time()
server = subprocess.Popen([HAFS, "start", "--serial", SERIAL, "--test-folder", FOLDER] + ([] if VISIBLE else ["--hidden"]),
                          stdout=log, stderr=log, stdin=subprocess.DEVNULL, start_new_session=True)
try:
    up = wait(lambda: mounted() or server.poll() is not None, 40)
    check("관리자 암호 없이 마운트", mounted(), f"{time.time() - start:.1f}초")
    if mounted():
        time.sleep(0.5)
        globals()[WHAT.replace("-", "_")]()
        if WHAT in ("basic", "big", "folder", "many", "finder", "soak"):
            out = hafs("stop"); check("정상 종료", "볼륨을 꺼냈습니다" in out and not mounted(), out if mounted() else "")
            check("임시 파일이 기기에 없음", not shell(f"find {ROOT} -name '.hafs-*.part'").strip())
finally:
    if mounted(): print("뒷정리: 강제로 꺼냄", hafs("stop", "--force"))
    dog.terminate()
    if "cut" not in WHAT: shell(f"[ -e {ROOT}/.hafs-test ] && rm -r {ROOT}")
    isolated.remove()
    subprocess.run(["/bin/rm", "-r", WORK]) # 이 시험이 방금 만든 임시 폴더
print(f"\n통과 {passed}, 실패 {failed}. 기록: {LOG}")
if failed: print(open(LOG).read()[-3000:])
sys.exit(failed > 0)
