#!/usr/bin/env python3
"""한 번 고친 결함이 다시 생기지 않는지 보는 시험. 앞쪽은 파일을 잃거나 저장되지 않은 것을 저장됐다고 알리는 일, 뒤쪽은 나머지. 마운트하지 않는다.

사용법: python3 -I tests/loss.py <에뮬레이터 번호> [hafs 실행 파일] [이름 ...]
이름마다 새 홈 폴더와 시험 폴더를 쓰므로 여러 개를 함께 돌려도 된다. 기기를 가득 채우는 phone_full만 따로 돌린다.
"""
import contextlib, glob, hashlib, json, os, re, resource, shutil, signal, socket, struct, subprocess, sys, time, traceback, unicodedata

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import isolated
from fake_adb import FakeAdb
from isolated import SUPPORT
from nfs_client import *

SERIAL = sys.argv[1]
if not SERIAL.startswith("emulator-"): sys.exit("에뮬레이터에서만 시험합니다.")
HERE = os.path.dirname(os.path.abspath(__file__))
rest = sys.argv[2:]
HAFS = os.path.abspath(rest.pop(0)) if rest and "/" in rest[0] else os.path.join(HERE, "../.build/release/andrive")
ADB = os.path.expanduser("~/Library/Android/sdk/platform-tools/adb")
FOLDER = f"hafs-loss-{os.getpid()}"
ROOT = f"/sdcard/{FOLDER}"
HOME = isolated.HOME # disk만 다른 홈을 쓴다.
passed = failed = 0


def check(name, good, detail=""):
    global passed, failed
    passed, failed = passed + bool(good), failed + (not good)
    print(("통과  " if good else "실패  ") + name + (f"  {detail}" if detail != "" and not good else ""), flush=True)

def shell(command, timeout=120): return subprocess.run([ADB, "-s", SERIAL, "shell", command], capture_output=True, timeout=timeout).stdout.decode(errors="replace")
def hafs(*args, timeout=120):
    p = subprocess.run([HAFS, *args], capture_output=True, text=True, timeout=timeout); return p.returncode, (p.stdout + p.stderr).strip()
def cli(name, *args, **more): return hafs(name, "--serial", SERIAL, "--test-folder", FOLDER, *args, **more)
def state(): return json.loads(hafs("status", "--json")[1])
def wait(condition, timeout=20):
    end = time.time() + timeout
    while time.time() < end:
        if condition(): return True
        time.sleep(0.2)
    return False
def saved(timeout=30): return wait(lambda: state()["progress"]["waiting"] == 0, timeout)
def nfc(text): return unicodedata.normalize("NFC", text)
def kept():
    """보내지 못해 맥에 남은 파일의 {이름: 내용}. 다 복사되지 않았을 수 있는 것은 이름 앞에 ?를 붙인다."""
    base = f"{HOME}/hafs/unsent"
    return {("?" if "않았을" in nfc(os.path.relpath(d, base)) else "") + nfc(n): open(f"{d}/{n}", "rb").read() for d, _, names in os.walk(base) for n in names}


class Server:
    def __init__(self, files=None, adb=None):
        limit = (lambda: resource.setrlimit(resource.RLIMIT_NOFILE, (files, files))) if files else None
        self.path = f"{isolated.HOME}/server.log"
        self.log = open(self.path, "w")
        self.process = subprocess.Popen([HAFS, "start", "--serial", SERIAL, "--test-folder", FOLDER, "--no-mount"], stdout=self.log, stderr=self.log, preexec_fn=limit,
                                        env={**os.environ, "ANDROID_ADB_SERVER_PORT": str(adb.port)} if adb else None)
        found = None
        while not found:
            if self.process.poll() is not None: raise RuntimeError(open(self.path).read())
            time.sleep(0.1); found = re.search(r"포트 (\d+) 경로 (.+)", open(self.path).read())
        self.port = int(found[1]); self.client = Client(self.port); self.root = self.client.mount(found[2])[1]
    def put(self, name, data, folder=None, commit=False, done=False):
        """done이면 Finder처럼 다 쓴 뒤 수정 시각을 적는다."""
        c = self.client; st, h = c.create(folder or self.root, name)
        for at in range(0, len(data), 65536): st = st or c.write(h, at, data[at:at + 65536])
        if commit or done: c.commit(h)
        if done: c.setattr(h, mtime=1_600_000_000)
        return st, h
    def folder(self, name): self.client.mkdir(self.root, name); return self.client.lookup(self.root, name)[1]
    def stop(self, *args):
        out = hafs("stop", *args)[1]
        try: self.process.wait(20)
        except subprocess.TimeoutExpired: self.process.kill()
        return out


def moved_folder():
    """보내기 전인 파일이 든 폴더를 기기나 명령이 바꿀 때"""
    data = os.urandom(300_000)
    def safe(name): return hashlib.sha256(data).hexdigest() in shell(f"find {ROOT} -type f -exec sha256sum {{}} +") or data in kept().values()
    for title, change in (("기기에서 이름을 바꿔도", lambda: shell(f"mv {ROOT}/A {ROOT}/B")), ("기기에서 지워도", lambda: shell(f"rm -r {ROOT}/A")),
                          ("hafs mv로 옮겨도", lambda: cli("mv", "A", "C")), ("hafs rm으로 지워도", lambda: cli("rm", "A", "--recursive", "--confirm"))):
        s = Server(); a = s.folder("A"); s.put("원본.bin", data, a); change(); time.sleep(5.5); s.client.list(s.root)
        out = s.stop(); check(f"{title} 보내기 전인 파일이 남음", safe("원본.bin"), out)
        shell(f"rm -rf {ROOT}/*"); shutil.rmtree(f"{HOME}/hafs/unsent", ignore_errors=True)
    s = Server(); s.put("자료", data); shell(f"mkdir {ROOT}/자료"); time.sleep(5.5); s.client.list(s.root)
    check("같은 이름의 폴더가 생기면 파일을 맥에 남김", data in kept().values())
    check("그 까닭을 알림", "같은 이름의" in (state().get("problem") or ""), state().get("problem")); s.stop()


def blocked():
    """unsent로 옮기지 못할 때"""
    s = Server(); data = os.urandom(200_000); s.put("원본.bin", data, done=True)
    os.makedirs(f"{HOME}/hafs", exist_ok=True); open(f"{HOME}/hafs/unsent", "w").close()
    out = hafs("cancel")[1]; check("취소의 답이 옮기지 못했다고 알림", "옮기지 못해" in out, out)
    out = s.stop("--force"); check("꺼낼 때 「없습니다」라고 하지 않음", "없습니다" not in out and "옮기지 못해" in out, out)
    left = [open(p, "rb").read() for p in glob.glob(f"{SUPPORT}/staging/*/*")]; check("임시 폴더에 그대로 있음", data in left)
    os.remove(f"{HOME}/hafs/unsent"); s = Server(); check("다음에 켤 때 옮김", kept().get("원본.bin") == data, list(kept())); s.stop()
    check("임시 폴더가 비워짐", not glob.glob(f"{SUPPORT}/staging/*"))


def partial():
    """쓰다 만 파일. macOS는 쓰는 도중에도 COMMIT을 보낸다."""
    whole, half = os.urandom(300_000), os.urandom(1_000_000)
    s = Server(); s.put("다 씀.bin", whole, done=True); s.put("쓰는 중.bin", half, commit=True)
    out = hafs("cancel")[1]; check("쓰다 만 파일은 따로 남김", kept() == {"다 씀.bin": whole, "?쓰는 중.bin": half}, list(kept()))
    check("따로 남긴 것을 알림", "끝나기 전" in out and "끝나기 전" in hafs("status")[1], out)
    hafs("resend"); wait(lambda: "다 씀" in shell(f"ls {ROOT}")); time.sleep(1)
    check("이어서 보내기는 다 쓴 것만 보냄", shell(f"ls {ROOT}").split("\n")[:-1] == ["다 씀.bin"], shell(f"ls {ROOT}"))
    check("쓰다 만 파일은 맥에 그대로", kept() == {"?쓰는 중.bin": half}, list(kept())); s.stop()


def killed():
    """앱이 갑자기 끝났을 때"""
    whole, half = os.urandom(300_000), os.urandom(500_000)
    os.makedirs(f"{SUPPORT}/staging/옛것"); open(f"{SUPPORT}/staging/옛것/0123456789abcdef01234567", "wb").write(b"old")
    shell(f"mkdir -p {ROOT}/폴더; touch {ROOT}/.hafs-test; echo 기기 > {ROOT}/받기.txt"); s = Server(); a = s.client.lookup(s.root, "폴더")[1]
    s.client.readfile(s.client.lookup(s.root, "받기.txt")[1], 0, 10); s.put(".DS_Store", b"mac")
    s.put("쓰는 중.bin", half, commit=True); s.put("다 씀.bin", whole, a, done=True); s.client.rename(s.root, "폴더", s.root, "새 이름")
    s.process.kill(); s.process.wait(); s = Server(); now, text = state(), hafs("status")[1]
    check("다시 켜면 원래 자리의 이름으로 옮김", kept() == {"다 씀.bin": whole, "?쓰는 중.bin": half} and glob.glob(f"{HOME}/hafs/unsent/*/새 이름/다 씀.bin"), list(kept()))
    check("남은 파일이 있다고 알림", now["unsent"] == 1 and now.get("doubtful") == 1 and "저장됨" not in text.split("\n")[0], text)
    check("무슨 일이 있었는지 알림", "지난번에" in (now.get("problem") or ""), now.get("problem"))
    check("옛 판의 이름 없는 파일은 지우지 않고 알림", now.get("stuck") == 1 and open(f"{SUPPORT}/staging/옛것/0123456789abcdef01234567", "rb").read() == b"old", now.get("stuck"))
    s.stop(); check("받은 사본과 맥 전용 파일은 치움", os.listdir(f"{SUPPORT}/staging") == ["옛것"], os.listdir(f"{SUPPORT}/staging"))


def open_deleted():
    """열린 채 지운 파일. macOS가 .nfs. 이름을 붙인 뒤 연결이 끊긴다."""
    s = Server(); a = s.folder("폴더"); s.put("문서.txt", b"hello", a, done=True); s.put("닫은 것.txt", b"bye", a, done=True); saved()
    for name, hidden in (("문서.txt", ".nfs.20260001.0001"), ("닫은 것.txt", ".nfs.20260001.0002")): s.client.rename(a, name, a, hidden)
    s.client.remove(a, ".nfs.20260001.0002"); s.client.rename(s.root, "폴더", s.root, "새 이름"); s.stop("--force")
    s = Server(); check("다음 연결에서 보관함으로 옮김", ".nfs." not in shell(f"find {ROOT}/새* -type f"), shell(f"find {ROOT}"))
    for batch in json.loads(cli("trash", "--json")[1]): cli("restore", batch["id"])
    check("원래 이름으로 되돌림", shell(f"cat '{ROOT}/새 이름/문서.txt'") == "hello" and shell(f"cat '{ROOT}/폴더/닫은 것.txt'") == "bye", shell(f"find {ROOT} -type f")); s.stop()


def trash_case():
    """대소문자만 다른 이름을 잇달아 지울 때"""
    cli("ls"); shell(f"cd {ROOT}; echo first > memo.txt; echo second > other.txt"); s = Server(); c, r = s.client, s.root; c.list(r)
    check("잇달아 지우기", c.remove(r, "memo.txt") == c.rename(r, "other.txt", r, "Memo.txt") == c.remove(r, "Memo.txt") == 0)
    texts = shell(f"cat $(find {ROOT}/.hafs-trash -type f ! -name .nomedia)").split(); check("둘 다 보관함에 있음", sorted(texts) == ["first", "second"], texts)
    time.sleep(5.5); shell(f"echo third > {ROOT}/note.txt; mkdir {ROOT}/sub; echo fourth > {ROOT}/sub/a.txt"); time.sleep(5.5); c.list(r)
    check("파일을 지운 자리와 같은 이름의 폴더 지우기", c.remove(r, "note.txt") == 0 and c.mkdir(r, "Note.txt") == 0 and c.rmdir(r, "Note.txt") == 0)
    check("그 폴더 안의 파일도", c.rename(r, "sub", r, "NOTE.txt") == 0 and c.remove(c.lookup(r, "NOTE.txt")[1], "a.txt") == 0 and c.rmdir(r, "NOTE.txt") == 0)
    texts = shell(f"cat $(find {ROOT}/.hafs-trash -type f ! -name .nomedia)").split(); check("모두 보관함에 있음", sorted(texts) == ["first", "fourth", "second", "third"], texts); s.stop()


def many():
    """파일 한도보다 많은 파일이 한꺼번에 밀릴 때"""
    s = Server(files=256); a = s.folder("많음"); bad = sum(s.put(f"{i}.txt", b"x", a)[0] != 0 for i in range(1500))
    check("보내기 전인 파일 1,500개", bad == 0, f"{bad}개 실패"); check("열어 둔 파일 수", len(glob.glob(f"{SUPPORT}/staging/*/*")) > 0 and int(subprocess.run(f"/usr/sbin/lsof -p {s.process.pid} | wc -l", shell=True, capture_output=True, text=True).stdout) < 150)
    lines = []
    for _ in range(300):
        try: lines.append(socket.create_connection(("127.0.0.1", s.port), 5))
        except OSError: break
    time.sleep(0.5); [l.close() for l in lines]; time.sleep(1)
    try: alive = Client(s.port).raw(100003, 0, b"")[0] == 0
    except OSError: alive = False
    check("한도에 닿았다가 풀리면 연결을 다시 받음", alive)
    check("명령도 답함", '"phase"' in hafs("status", "--json", timeout=20)[1]); s.stop("--force")


def room():
    """남은 용량은 기다리는 파일만큼 줄어든다."""
    s = Server(); free = lambda: (lambda r: (r.post(), struct.unpack(">QQ", r.take(16))[1])[1])(s.client.nfs(18, opaque(s.root))[1])
    before = free(); s.put("큰 파일.bin", os.urandom(50_000_000)); check("기다리는 파일만큼 뺌", before - free() >= 49_000_000, before - free())
    s.client.remove(s.root, "큰 파일.bin"); check("지우면 돌아옴", before - free() < 20_000_000); s.stop()


def settings():
    """설정 파일이 깨졌을 때"""
    path = f"{SUPPORT}/settings.json"; os.makedirs(SUPPORT, exist_ok=True)
    cli("ls")
    def ask():
        p = subprocess.run([HAFS, "mcp", "--serial", SERIAL, "--test-folder", FOLDER], input=json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "andrive_list_files", "arguments": {}}}) + "\n", capture_output=True, text=True, timeout=30)
        return not json.loads(p.stdout.splitlines()[0])["result"].get("isError", False)
    for title, text, allowed in (("값 하나의 형식이 틀림", '{"allowAI":false,"openFinder":"yes"}', False), ("AI 값의 형식이 틀림", '{"allowAI":"no"}', False), ("잘린 파일", '{"allowAI":fal', False),
                                 ("빈 파일", "", False), ("이전 판의 파일", '{"openFinder":false}', True)):
        open(path, "w").write(text); check(f"{title}: AI 제어 {'허용' if allowed else '꺼짐'}", ask() == allowed)
    open(path, "w").write('{"allowAI":false,"autoConnect":false,"openFinder":"yes"}'); s = Server(); now = state()["settings"]
    check("읽을 수 있는 값은 그대로", (now["allowAI"], now["autoConnect"]) == (False, False), now); s.stop()
    backup = glob.glob(f"{path}.broken-*"); check("깨진 파일을 덮어쓰지 않고 남김", len(backup) == 1 and '"yes"' in open(backup[0]).read(), backup)


def retry():
    """답이 늦어 같은 요청이 다시 올 때와, 그 결과가 남은 동안 같은 이름의 새 요청이 올 때"""
    adb = FakeAdb(SERIAL); s = Server(adb=adb); c, root = s.client, s.root
    def once(proc, name, again=False): return c.raw(100003, proc, opaque(root) + opaque(name.encode()) + (b"\0" * 24 if proc == 9 else b""), again=again)[1].u32()
    s.put("a.txt", b"1", done=True); saved(); check("같은 번호로 다시 온 삭제에 같은 답", (once(12, "a.txt"), once(12, "a.txt", True)) == (0, 0))
    check("같은 번호로 다시 온 폴더 만들기에 같은 답", (once(9, "새 폴더"), once(9, "새 폴더", True)) == (0, 0))
    s.put("b.txt", b"old", done=True); saved(); adb.rules = [("mv ", 5, None)]; first = once(12, "b.txt"); time.sleep(4)
    check("늦은 삭제를 새 번호로 다시 물으면 끝난 결과를 줌", (first, once(12, "b.txt")) == (JUKEBOX, 0), first)
    adb.rules = []; s.put("c.txt", b"old", done=True); saved(); adb.rules = [("mv ", 5, None)]; first = once(12, "c.txt"); time.sleep(4); adb.rules = []
    s.put("c.txt", b"new", done=True); saved(); st = c.remove(root, "c.txt"); time.sleep(0.5)
    check("그 사이 새로 만든 같은 이름도 실제로 지움", first == JUKEBOX and st == 0 and "c.txt" not in shell(f"ls {ROOT}"), (first, st, shell(f"ls {ROOT}")))
    adb.rules = [("mkdir ", 5, None)]; first = once(9, "D"); time.sleep(4); adb.rules = []; c.rename(root, "D", root, "E"); st = c.mkdir(root, "D")
    check("이름을 바꾼 뒤 새로 만든 폴더가 따로 생김", first == JUKEBOX and st == 0 and {"D", "E"} <= set(shell(f"ls {ROOT}").split()), (first, st, shell(f"ls {ROOT}"))); s.stop()


def refused():
    """기기가 받지 않는 항목을 넣을 때"""
    s = Server(); c = s.client; now = lambda: (state().get("refused"), state().get("refusedReason"))
    s.put("문서.txt", b"x", done=True); saved()
    for name in (".문서.txt.swp", ".~lock.문서.txt#", ".#문서.txt"): c.create(s.root, name)
    check("편집기의 임시 파일은 알리지 않음", now() == (None, None), now())
    for reason, name, make in (("hidden", ".git", c.create), ("characters", "a?b", c.create), ("length", "가" * 86, c.create),
                               ("link", "바로 가기", lambda h, n: c.nfs(10, opaque(h) + opaque(n.encode()) + b"\0" * 24 + opaque(b"/tmp")))):
        folder = s.folder(f"묶음 {reason}"); st = make(folder, name)[0]; seen = now(); c.rmdir(s.root, f"묶음 {reason}")
        check(f"거절한 까닭을 알림({reason})", st != 0 and seen == (name, reason), (st, seen))
    check("Finder가 치운 폴더가 보관함에 남지 않음", "묶음" not in cli("trash", "--json")[1], cli("trash", "--json")[1])
    saved(); st = c.rename(s.root, "문서.txt", s.root, "문서.TXT"); check("파일 이름의 대소문자만 바꾸기", st == 0 and "문서.TXT" in shell(f"ls {ROOT}"), shell(f"ls {ROOT}")); s.stop()


def huge():
    """파일이 가질 수 없는 크기와 위치"""
    s = Server(); st, h = s.put("a.txt", b"abc", done=True); saved(); answers = []
    for at in (1 << 43, 1 << 63, (1 << 64) - 1):
        for ask in (lambda: s.client.write(h, at, b"x"), lambda: s.client.readfile(h, at, 10)[0], lambda: s.client.setattr(h, size=at)):
            try: answers.append(ask())
            except OSError as error: answers.append(repr(error)); break
    check("오류로 답함", all(isinstance(a, int) for a in answers) and 0 not in answers[::3] + answers[2::3], answers)
    check("앱이 끝나지 않고 파일도 그대로", s.process.poll() is None and shell(f"cat {ROOT}/a.txt") == "abc"); s.stop()


def resent():
    """이어서 보낸 뒤 unsent에 빈 폴더가 남지 않음"""
    s = Server(); a = s.folder("가"); s.client.mkdir(a, "나"); b = s.client.lookup(a, "나")[1]; s.put("x.txt", b"x", b, done=True); hafs("cancel")
    where = [d for d, _, n in os.walk(f"{HOME}/hafs/unsent") if "x.txt" in n]; open(f"{where[0]}/.DS_Store", "w").close(); hafs("resend")
    check("이어서 보냄", wait(lambda: state()["unsent"] == 0 and "x.txt" in shell(f"ls {ROOT}/가/나")), hafs("status")[1]); time.sleep(0.5)
    left = [d for d, _, _ in os.walk(f"{HOME}/hafs/unsent")][1:]; check("빈 폴더를 치움", not left, left); s.stop()


def command():
    """명령줄에서 고친 것"""
    base = isolated.HOME; cli("ls")
    def mac(path, data=b"x"): os.makedirs(os.path.dirname(f"{base}/{path}"), exist_ok=True); open(f"{base}/{path}", "wb").write(data); return f"{base}/{path}"
    code, out = cli("push", "--overwrite", mac("가/x.txt", b"1"), mac("나/X.txt", b"2"), ""); check("이름이 겹치는 것을 함께 넣으면 거절", code == 2 and "x.txt" not in shell(f"ls {ROOT}").lower(), (code, out))
    shell(f"mkdir {ROOT}/A {ROOT}/B; echo 1 > {ROOT}/A/x.txt; echo 2 > {ROOT}/A/y.txt; echo 3 > {ROOT}/B/x.txt"); os.mkdir(f"{base}/받음")
    code, out = cli("pull", "A/x.txt", "B/x.txt", f"{base}/받음"); check("이름이 겹치는 것을 함께 가져오면 거절", code == 2 and not os.listdir(f"{base}/받음"), (code, out))
    code, out = cli("rm", "A/x.txt", "A", "A", "--recursive", "--confirm", "--json"); check("폴더와 그 안의 것을 함께 지우면 한 번만 셈", code == 0 and json.loads(out)["files"] == 2, out)
    cli("restore", json.loads(cli("trash", "--json")[1])[0]["id"]); check("제자리로 되돌아옴", shell(f"cd {ROOT}; find A -type f | sort").split() == ["A/x.txt", "A/y.txt"], shell(f"find {ROOT}"))
    shell(f"cd {ROOT}; mkdir -p Case/Inner; echo 1 > Case/Inner/x.txt; echo 2 > Case/File.txt")
    for name, real in (("case/file.TXT", "Case/File.txt"), ("case/inner", "Case/Inner"), ("case", "Case")):
        code, out = cli("rm", name, "--recursive", "--confirm", "--json"); check(f"대소문자를 다르게 적어도 지움: {name}", code == 0 and json.loads(out)["deleted"] == [f"{ROOT}/{real}"] and shell(f"[ -e {ROOT}/{real} ] && echo 있음") == "", (code, out))
    for batch in json.loads(cli("trash", "--json")[1])[:3]: cli("restore", batch["id"])
    code, out = cli("mv", "case", "옮김"); check("대소문자를 다르게 적어도 옮기고, 되돌린 것도 온전함", code == 0 and shell(f"cd {ROOT}/옮김; find . -type f | sort").split() == ["./File.txt", "./Inner/x.txt"], (code, out, shell(f"find {ROOT}")))
    names = "긴 이름을 가진 파일 여러 개를 한꺼번에 지웠다가 되돌리는 시험" * 2; shell(f"cd {ROOT}; mkdir 많음; i=0; while [ $i -lt 400 ]; do : > \"{names} $i.txt\"; i=$((i+1)); done")
    paths = [f"{names} {i}.txt" for i in range(400)]; before = shell(f"ls {ROOT} | wc -l")
    code, out = cli("rm", *paths, "--confirm", timeout=300); found = json.loads(cli("trash", "--json")[1])
    codes = [cli("restore", b["id"])[0] for b in found]; check("이름이 긴 400개를 한 번에 되돌림", code == 0 and set(codes) == {0} and shell(f"ls {ROOT} | wc -l") == before, (code, out[-300:], codes, shell(f"ls {ROOT} | wc -l"), before))
    for args in (("status", "--jsn"), ("stop", "--forse"), ("stop", "지금"), ("resend", "x"), ("cancel", "--all")):
        code, out = hafs(*args); check(f"틀린 옵션 거절: {' '.join(args)}", code == 2, (code, out))
    secret = mac("비밀.txt"); os.chmod(secret, 0); code, out = cli("push", secret, ""); check("권한이 없으면 짧은 한국어로 알림", code == 1 and "권한 없음" in out and "Error" not in out and len(out) < 200, out)
    adb = FakeAdb(SERIAL); adb.rules = [("touch --", 0, lambda text: text.replace("touch --", "false --"))]; fresh = f"{FOLDER}-new"
    p = subprocess.run([HAFS, "ls", "--serial", SERIAL, "--test-folder", fresh], capture_output=True, env={**os.environ, "ANDROID_ADB_SERVER_PORT": str(adb.port)}, timeout=30)
    check("시험 폴더를 다 만들지 못하면 빈 폴더를 남기지 않음", p.returncode == 1 and shell(f"[ -e /sdcard/{fresh} ] && echo 있음") == "", p.stderr.decode()); shell(f"rmdir /sdcard/{fresh}")


def stopped():
    """전송을 신호로 멈출 때"""
    cli("ls"); shell(f"fallocate -l 800000000 {ROOT}/큰.bin"); inbox = f"{isolated.HOME}/받음"; os.mkdir(inbox); big = f"{isolated.HOME}/보냄.bin"; open(big, "wb").truncate(800_000_000)
    for number in (signal.SIGINT, signal.SIGTERM):
        for args, seen in ((("pull", "큰.bin", inbox), lambda: os.listdir(inbox)), (("push", big, ""), lambda: [n for n in shell(f"ls -A {ROOT}").split() if n.endswith(".part")])):
            p = subprocess.Popen([HAFS, args[0], "--serial", SERIAL, "--test-folder", FOLDER, *args[1:]], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            started = wait(seen, 15); p.send_signal(number); code = p.wait(20); time.sleep(0.5); check(f"{args[0]}을 {number.name}으로 멈추면 임시 파일을 치움", started and code != 0 and not seen(), (started, code, seen()))


def ai_off():
    """AI 제어를 껐을 때"""
    os.makedirs(SUPPORT, exist_ok=True); open(f"{SUPPORT}/settings.json", "w").write('{"allowAI":false}')
    names = ("andrive_list_devices", "andrive_volume_status", "andrive_list_files", "andrive_list_deleted", "andrive_delete")
    asks = "".join(json.dumps({"jsonrpc": "2.0", "id": i, "method": "tools/call", "params": {"name": n, "arguments": {}}}) + "\n" for i, n in enumerate(names))
    p = subprocess.run([HAFS, "mcp", "--serial", SERIAL], input=asks, capture_output=True, text=True, timeout=30)
    replies = {r["id"]: r["result"] for r in map(json.loads, p.stdout.splitlines())}
    for i, name in enumerate(names):
        text = replies[i]["content"][0]["text"]; check(f"{name}: 꺼져 있다는 것과 켜는 법만 답함", replies[i].get("isError") and "AI 제어 허용" in text and SERIAL not in text, text)


def disk_read():
    """맥의 공간이 1GB보다 적을 때 가져오기. 작은 디스크 이미지를 홈으로 쓴다."""
    cli("ls"); shell(f"cd {ROOT}; echo -n small > 작은.txt; fallocate -l 400000000 큰.bin; for i in 1 2 3 4 5; do fallocate -l 60000000 $i.bin; done")
    with small_disk() as point:
        s = Server(); find = lambda name: s.client.lookup(s.root, name)[1]
        st, data = s.client.readfile(find("작은.txt"), 0, 100)[:2]; check("작은 파일은 받음", st == 0 and data == b"small", (st, shutil.disk_usage(point).free)); done = []
        for i in range(1, 6):
            h = find(f"{i}.bin"); done.append(all(s.client.readfile(h, at, 65536)[0] == 0 for at in range(0, 60_000_000, 65536))); time.sleep(6)
        check("이미 가져온 파일의 사본이 자리를 차지하지 않음", all(done), done)
        st = s.client.readfile(find("큰.bin"), 0, 100)[0]; check("모자라면 이름과 까닭을 알림", st != 0 and wait(lambda: "큰.bin" in nfc(state().get("problem") or ""), 3), (st, state().get("problem"))); s.stop()


@contextlib.contextmanager
def small_disk():
    global HOME
    image, point = f"{isolated.HOME}/disk.dmg", f"{isolated.HOME}/disk"; os.mkdir(point); run = lambda *a: subprocess.run(a, capture_output=True, text=True, check=True)
    run("/usr/bin/hdiutil", "create", "-size", "750m", "-fs", "APFS", "-volname", f"hafs-loss-{os.getpid()}", image); run("/usr/bin/hdiutil", "attach", "-nobrowse", "-mountpoint", point, image)
    HOME = os.environ["CFFIXED_USER_HOME"] = point
    try: yield point
    finally:
        if os.path.exists(f"{point}/Library/Application Support/hafs/control.sock"): hafs("stop", "--force")
        os.environ["CFFIXED_USER_HOME"] = isolated.HOME; run("/usr/bin/hdiutil", "detach", "-force", point); os.remove(image); os.rmdir(point)


def disk():
    """맥의 디스크가 모자랄 때. 작은 디스크 이미지를 홈으로 쓴다."""
    with small_disk() as point:
        s = Server(); s.put("앞서 넣은 것.txt", b"only", done=True); st, h = s.client.create(s.root, "큰 영상.mp4"); block, at = os.urandom(65536), 0
        while st == 0 and at < 800_000_000: st = s.client.write(h, at, block); at += 65536
        free = shutil.disk_usage(point).free; check("맥의 디스크를 끝까지 채우지 않음", st == 28 and free > 400_000_000, (st, free))
        check("까닭을 알림", wait(lambda: "맥의 저장 공간" in (state().get("problem") or ""), 3), state().get("problem"))
        time.sleep(3); check("덜 쓴 파일을 보내지 않음", "큰 영상" not in shell(f"ls {ROOT}"))
        s.stop("--force"); left = kept(); check("앞서 넣은 파일은 무사", "only" in shell(f"cat '{ROOT}/앞서 넣은 것.txt'") or left.get("앞서 넣은 것.txt") == b"only", list(left))
        check("덜 쓴 파일은 따로 남김", "?큰 영상.mp4" in left, list(left))


def phone_full():
    """기기의 저장 공간이 모자랄 때. 크기와 해시는 기기의 메모리에서 읽히면 맞아 보이므로, 캐시를 비우고 견준다."""
    fill = "/data/local/tmp/hafs-fill"; big = f"{isolated.HOME}/큰 파일.bin"; data = os.urandom(98_304_000); open(big, "wb").write(data); want = hashlib.sha256(data).hexdigest()
    def leave(megabytes):
        shell(f"rm -f {fill}"); free, unit = map(int, shell("stat -f -c '%a %S' /sdcard").split()); shell(f"fallocate -l {free * unit - megabytes * 1_000_000} {fill}")
    def good(name):
        shell("sync; su 0 sh -c 'echo 3 > /proc/sys/vm/drop_caches'"); return shell(f"sha256sum '{ROOT}/{name}'").startswith(want)
    try:
        cli("ls"); leave(60); code, out = cli("push", big, ""); check("push: 모자라면 실패", code == 1 and "공간" in out, (code, out)); check("push: 덜 쓴 파일을 남기지 않음", "큰 파일" not in shell(f"ls -a {ROOT}"))
        leave(150); jobs = [] # 둘 다 시작할 때는 자리가 있어 보인다.
        for name in "ab":
            os.mkdir(f"{isolated.HOME}/{name}"); os.link(big, f"{isolated.HOME}/{name}/{name}.bin")
            jobs.append(subprocess.Popen([HAFS, "push", "--serial", SERIAL, "--test-folder", FOLDER, f"{isolated.HOME}/{name}/{name}.bin", ""], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True))
        ends = {name: (p.communicate()[1], p.returncode)[1] for name, p in zip("ab", jobs)}
        check("push: 보내는 사이 모자라져도, 성공이라고 한 파일은 온전함", all(good(f"{n}.bin") for n, code in ends.items() if code == 0) and 1 in ends.values(), ends)
        shell(f"rm -f {ROOT}/*.bin"); leave(60); s = Server(); s.put("큰 파일.bin", data, done=True)
        check("볼륨: 실패로 알림", wait(lambda: state()["progress"]["failed"] == 1, 15) and "공간" in hafs("status")[1] and "모두" not in hafs("status")[1].split("\n")[0], hafs("status")[1])
        s.stop(); check("볼륨: 맥에 남김", kept().get("큰 파일.bin") == data, list(kept()))
        shell(f"rm {fill}"); s = Server(); hafs("resend"); check("자리가 나면 이어서 보냄", wait(lambda: state()["unsent"] == 0, 30) and good("큰 파일.bin")); s.stop()
    finally: shell(f"rm -f {fill}")


TESTS = [moved_folder, blocked, partial, killed, open_deleted, trash_case, many, room, settings, disk,
         retry, refused, huge, resent, command, stopped, ai_off, disk_read, phone_full]
try:
    for test in TESTS:
        if rest and test.__name__ not in rest: continue
        print(f"[{test.__name__}] {test.__doc__.splitlines()[0]}", flush=True)
        try: test()
        except Exception: check(f"{test.__name__}가 끝까지 돎", False, traceback.format_exc()[-600:])
        finally:
            if os.path.exists(f"{SUPPORT}/control.sock"): subprocess.run([HAFS, "stop", "--force"], capture_output=True, timeout=30)
            shell(f"rm -rf {ROOT}")
            for left in glob.glob(f"{isolated.HOME}/*") + glob.glob(f"{SUPPORT}/*"):
                if os.path.basename(left) != "Library": shutil.rmtree(left, ignore_errors=True) if os.path.isdir(left) else os.remove(left)
finally: isolated.remove()
print(f"\n통과 {passed}, 실패 {failed}")
sys.exit(failed > 0)
