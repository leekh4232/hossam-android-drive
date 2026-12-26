#!/usr/bin/env python3
"""마운트 없이 hafs의 NFS 서버에 직접 요청을 보내는 시험.

사용법: python3 -I tests/nfs_direct.py <기기 번호> [hafs 실행 파일]
기기에는 새로 만드는 시험 폴더 하나만 쓰고, 끝나면 그 폴더의 시험 파일을 지운다.
"""
import os, re, shutil, struct, subprocess, sys, tempfile, time, unicodedata

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nfs_client import *

SERIAL = sys.argv[1]
HERE = os.path.dirname(os.path.abspath(__file__))
HAFS = sys.argv[2] if len(sys.argv) > 2 else os.path.join(HERE, "../.build/release/hafs")
ADB = os.path.expanduser("~/Library/Android/sdk/platform-tools/adb")
FOLDER = "hafs-direct"
ROOT = f"/sdcard/{FOLDER}"
# 설치해 쓰고 있는 앱과 통로를 나누지 않게 한다. 나누면 끝의 `hafs stop`이 그 앱에 연결된 기기를 꺼낸다.
HOME = tempfile.mkdtemp(prefix="hafs-", dir="/tmp"); os.environ["CFFIXED_USER_HOME"] = HOME
passed = failed = 0


def check(name, good, detail=""):
    global passed, failed
    passed, failed = passed + bool(good), failed + (not good)
    print(("통과  " if good else "실패  ") + name + (f"  {detail}" if detail != "" else ""), flush=True)


def shell(command):
    return subprocess.run([ADB, "-s", SERIAL, "shell", command], capture_output=True, timeout=60).stdout


def hafs(*args): return subprocess.run([HAFS, *args], capture_output=True, text=True, timeout=120).stdout

def saved(timeout=30):
    end = time.time() + timeout
    while time.time() < end:
        if "에 저장됨. 케이블을" in hafs("status"): return True
        time.sleep(0.3)
    return False


log = open("/tmp/hafs-direct.log", "w+")
server = subprocess.Popen([HAFS, "start", "--serial", SERIAL, "--test-folder", FOLDER, "--no-mount"], stdout=log, stderr=log)
try:
    for _ in range(100):
        log.seek(0); found = re.search(r"포트 (\d+) 경로 (.+)", log.read())
        if found or server.poll() is not None: break
        time.sleep(0.1)
    if not found:
        log.seek(0); sys.exit("서버가 켜지지 않음: " + log.read())
    port, path = int(found[1]), found[2]
    c = Client(port)

    check("틀린 경로 마운트 거절", c.mount("/wrong")[0] == ACCES)
    st, root = c.mount(path)
    check("마운트", st == 0 and len(root) == 24)
    check("두 번째 마운트 거절", Client(port).mount(path)[0] == ACCES)
    check("다른 사용자 번호 거절", Client(port, uid=12345).nfs(1, opaque(root))[0] == ACCES)
    check("틀린 손잡이 거절", c.getattr(b"x" * 24)[0] == BADHANDLE)
    check("모르는 번호 거절", c.getattr(root[:16] + struct.pack(">Q", 999999))[0] == STALE)
    check("없는 프로그램 거절", c.raw(100021, 0, b"")[0] == 1)
    check("없는 절차 거절", c.raw(100003, 99, b"")[0] == 3)
    check("깨진 요청 거절", c.raw(100003, 1, b"\0\0\0\xff")[0] in (0, 4))
    st, a = c.getattr(root); check("루트 정보", st == 0 and a["dir"] and a["uid"] == os.getuid())
    for proc, name, size in ((18, "남은 용량", 52), (19, "서버 정보", 48), (20, "이름 규칙", 24)):
        st, r = c.nfs(proc, opaque(root)); r.post(); rest = r.take(size); r.end()
        check(name, st == 0, f"여유 {struct.unpack('>Q', rest[16:24])[0] / 1e9:.1f}GB" if proc == 18 else "")
    st, r = c.nfs(4, opaque(root) + struct.pack(">I", 0x3f)); r.post(); check("접근 권한", r.u32() == 0x1f)
    check("바로 가기 만들기 거절", c.nfs(10, opaque(root) + opaque(b"l") + b"\0" * 24 + opaque(b"t"))[0] == NOTSUPP)

    # 거절된 복사가 만든 폴더. 30초가 지난 뒤 맨 끝에서 지워 본다.
    for name in ("거절", "다시 씀"):
        c.mkdir(root, name); st, again = c.lookup(root, name); c.create(again, "가" * 86)
    time.sleep(2.5); st, used = c.create(again, "사용자.txt"); c.write(used, 0, b"1", 2); refused_at = time.time()

    small = os.urandom(200_001)
    st, f = c.create(root, "작은 파일.bin"); check("만들기", st == 0)
    for at in range(0, len(small), 65536): st |= c.write(f, at, small[at:at + 65536])
    check("쓰기와 COMMIT", st == 0 and c.commit(f) == 0)
    check("시각 바꾸기", c.setattr(f, mtime=1_600_000_000) == 0)
    check("기기 저장 완료 알림", saved())
    check("기기 내용 일치", shell(f"cat '{ROOT}/작은 파일.bin'") == small)
    check("기기 시각 일치", shell(f"stat -c %Y '{ROOT}/작은 파일.bin'").strip() == b"1600000000")
    st, data, eof = c.readfile(f, 0, 1000); check("앞부분 읽기", data == small[:1000] and not eof)
    st, data, eof = c.readfile(f, 200_000, 65536); check("끝부분 읽기", data == small[200_000:] and eof)
    check("끝 너머 읽기", c.readfile(f, 300_000, 10)[1:] == (b"", 1))

    names = ["it's $5 & #1.txt", "$(touch x)`id`;.txt", " 앞뒤 공백 ", "-rf", "%20 [a] {b} ~ ! = +.txt", "éü 日本 🎉.txt", "가" * 84]
    for name in names:
        st, h = c.create(root, name); ok = st == 0 and c.write(h, 0, name.encode(), 2) == 0
        check(f"특수 이름 만들기 {name[:20]!r}", ok, st or "")
    check("특수 이름 저장 완료", saved())
    got = [n for n in shell(f"cd {ROOT}; for f in * .[!.]*; do printf '%s\\0' \"$f\"; done").decode().split("\0") if n]
    check("특수 이름이 기기에 그대로 있음", set(names) <= set(got), set(names) - set(got) or "")
    check("기기가 받지 않는 문자 거절", all(c.create(root, f"a{x}b")[0] == INVAL for x in '"*:<>?\\|\n\t\x7f'))
    check("이름 길이 제한", c.create(root, "가" * 86)[0] == NAMETOOLONG)
    check("경로 문자 거절", c.create(root, "a/b")[0] == INVAL and c.create(root, "..")[0] == INVAL)

    nfd = unicodedata.normalize("NFD", "작은 파일.bin")
    check("자모 분리 이름으로 찾기", c.lookup(root, nfd) == (0, f))
    st, h = c.create(root, unicodedata.normalize("NFD", "한글.txt")); c.write(h, 0, b"1", 2); saved()
    check("자모 합쳐 저장", b"1" == shell(f"cat '{ROOT}/한글.txt'"))
    check("대소문자 다른 이름으로 찾기", c.lookup(root, "작은 파일.BIN")[0] == 0)
    check("없는 이름", c.lookup(root, "없음")[0] == NOENT)

    st, h = c.create(root, ".DS_Store"); c.write(h, 0, b"mac", 2)
    st2, h = c.create(root, "._x"); c.write(h, 0, b"mac", 2)
    check("맥 전용 파일 만들기", st == st2 == 0 and c.readfile(h, 0, 9)[1] == b"mac")
    check(".Trashes 거절", c.mkdir(root, ".Trashes") == INVAL)
    time.sleep(3)
    check("맥 전용 파일이 기기에 없음", not shell(f"ls -a {ROOT} | grep -E 'DS_Store|^[.]_'").strip())

    check("새 폴더", c.mkdir(root, "폴더") == 0 and c.mkdir(root, "폴더") == EXIST)
    st, d = c.lookup(root, "폴더")
    check("폴더로 이동", c.rename(root, "작은 파일.bin", d, "옮긴 파일.bin") == 0)
    check("이동한 내용 일치", shell(f"cat '{ROOT}/폴더/옮긴 파일.bin'") == small)
    check("차 있는 폴더 삭제 거절", c.rmdir(root, "폴더") == NOTEMPTY)
    check("폴더를 파일로 삭제 거절", c.remove(root, "폴더") == ISDIR)
    check("폴더 대소문자만 바꾸기", c.mkdir(root, "abc") == 0 and c.rename(root, "abc", root, "ABC") == 0 and b"ABC" in shell(f"ls {ROOT}"))
    check("폴더 이름 바꾸기", c.rename(root, "폴더", root, "새 폴더") == 0 and b"small" not in shell(f"ls '{ROOT}/새 폴더'"))
    st, h = c.lookup(d, "옮긴 파일.bin"); check("바꾼 폴더 안 읽기", c.readfile(h, 0, 100)[1] == small[:100])
    check("덮어쓰는 이름 바꾸기", c.rename(root, "한글.txt", d, "옮긴 파일.bin") == 0 and shell(f"cat '{ROOT}/새 폴더/옮긴 파일.bin'") == b"1")

    shell(f"printf 0123456789 > {ROOT}/edit.txt"); time.sleep(5.5)
    st, h = c.lookup(root, "edit.txt"); check("기기에서 만든 파일 보기", st == 0)
    check("일부 고치기", c.write(h, 3, b"XY", 2) == 0 and saved() and shell(f"cat {ROOT}/edit.txt") == b"012XY56789")
    check("크기 줄이기", c.setattr(h, size=4) == 0 and c.commit(h) == 0 and saved() and shell(f"cat {ROOT}/edit.txt") == b"012X")
    st, h = c.create(root, "race.txt"); shell(f"printf phone > {ROOT}/race.txt"); c.write(h, 0, b"mac", 2); time.sleep(5)
    check("기기에 생긴 같은 이름 보호", shell(f"cat {ROOT}/race.txt") == b"phone" and "race.txt" in hafs("status"))
    c.remove(root, "race.txt")
    check("파일 삭제", c.remove(root, "edit.txt") == 0 and b"edit" not in shell(f"ls {ROOT}"))
    check("없는 파일 삭제", c.remove(root, "edit.txt") == NOENT)

    shell(f"mkdir {ROOT}/many; cd {ROOT}/many; for i in $(seq 1 2000); do : > \"파일 $i.txt\"; done"); time.sleep(5.5)
    st, m = c.lookup(root, "many"); start = time.time(); st, listed = c.list(m)
    check("2천 개 폴더 목록(READDIRPLUS)", len(listed) == 2002 == len(set(listed)), f"{time.time() - start:.2f}초")
    check("2천 개 폴더 목록(READDIR)", sorted(c.list(m, False, 4096)[1]) == sorted(listed))
    big = 50_000_000; shell(f"head -c {big} /dev/urandom > {ROOT}/big.bin"); time.sleep(5.5)
    st, h = c.lookup(root, "big.bin"); st, data, _ = c.readfile(h, big - 1000, 1000)
    check("큰 파일 뒷부분 먼저 읽기", data == shell(f"tail -c 1000 {ROOT}/big.bin"))

    time.sleep(max(0, refused_at + 31 - time.time())); c.remove(again, "사용자.txt")
    check("거절된 복사의 폴더 삭제", c.rmdir(root, "거절") == c.rmdir(root, "다시 씀") == 0)
    kept = shell(f"ls {ROOT}/.hafs-trash/*").decode().split("\n")
    check("30초 뒤에 치워도 보관함에 흔적 없음", "거절" not in kept, kept)
    check("거절 뒤 다시 쓴 폴더는 보관함에 남음", "다시 씀" in kept, kept)

    log.seek(0); check("서버 살아 있음", server.poll() is None)
    print(f"가장 느린 응답 {Client.slowest:.2f}초")
    out = hafs("stop"); check("정상 종료", "볼륨을 꺼냈습니다" in out and server.wait(10) == 0, "" if "꺼냈습니다" in out else out)
    check("기기에 임시 파일이 남지 않음", not shell(f"find {ROOT} -name '.hafs-*.part'").strip())
finally:
    if server.poll() is None: server.kill()
    shutil.rmtree(HOME) # 이 시험이 방금 만든 임시 홈
    shell(f"[ -e {ROOT}/.hafs-test ] && rm -r {ROOT}")
print(f"\n통과 {passed}, 실패 {failed}. 서버 기록: /tmp/hafs-direct.log")
sys.exit(failed > 0)
