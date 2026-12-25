#!/usr/bin/env python3
"""마운트 없이 hafs의 NFS 서버에 직접 요청을 보내는 시험.

사용법: python3 -I tests/nfs_direct.py <기기 번호> [hafs 실행 파일]
기기에는 새로 만드는 시험 폴더 하나만 쓰고, 끝나면 그 폴더의 시험 파일을 지운다.
"""
import os, re, socket, struct, subprocess, sys, time, unicodedata

SERIAL = sys.argv[1]
HERE = os.path.dirname(os.path.abspath(__file__))
HAFS = sys.argv[2] if len(sys.argv) > 2 else os.path.join(HERE, "../.build/release/hafs")
ADB = os.path.expanduser("~/Library/Android/sdk/platform-tools/adb")
FOLDER = "hafs-direct"
ROOT = f"/sdcard/{FOLDER}"
OK, NOENT, ACCES, EXIST, NOTDIR, ISDIR, INVAL, NAMETOOLONG, NOTEMPTY, STALE, BADHANDLE, NOTSUPP, JUKEBOX = \
    0, 2, 13, 17, 20, 21, 22, 63, 66, 70, 10001, 10004, 10008
passed = failed = 0


def check(name, good, detail=""):
    global passed, failed
    passed, failed = passed + bool(good), failed + (not good)
    print(("통과  " if good else "실패  ") + name + (f"  {detail}" if detail != "" else ""), flush=True)


def shell(command):
    return subprocess.run([ADB, "-s", SERIAL, "shell", command], capture_output=True, timeout=60).stdout


def opaque(data):
    return struct.pack(">I", len(data)) + data + b"\0" * (-len(data) % 4)


class Reader:
    def __init__(self, data): self.data, self.at = data, 0
    def take(self, n):
        assert self.at + n <= len(self.data), "응답이 짧음"
        self.at += n
        return self.data[self.at - n:self.at]
    def u32(self): return struct.unpack(">I", self.take(4))[0]
    def u64(self): return struct.unpack(">Q", self.take(8))[0]
    def opaque(self):
        n = self.u32(); value = self.take(n); self.take(-n % 4); return value
    def attr(self):
        kind, mode, nlink, uid, gid = (self.u32() for _ in range(5))
        size, used = self.u64(), self.u64(); self.take(8); self.u64(); fileid = self.u64()
        times = [(self.u32(), self.u32()) for _ in range(3)]
        return dict(dir=kind == 2, size=size, id=fileid, mtime=times[1][0], uid=uid)
    def post(self): return self.attr() if self.u32() else None
    def wcc(self):
        if self.u32(): self.take(24)
        return self.post()
    def end(self): assert self.at == len(self.data), f"남은 바이트 {len(self.data) - self.at}"


class Client:
    slowest = 0
    def __init__(self, port, uid=None):
        self.s = socket.create_connection(("127.0.0.1", port), 40)
        self.uid = os.getuid() if uid is None else uid
        self.xid = 1
    def raw(self, program, proc, body, version=3):
        self.xid += 1
        cred = struct.pack(">I", 0) + opaque(b"t") + struct.pack(">III", self.uid, 20, 0)
        msg = struct.pack(">IIIIII", self.xid, 0, 2, program, version, proc) + struct.pack(">I", 1) + opaque(cred) + b"\0" * 8 + body
        start = time.time()
        self.s.sendall(struct.pack(">I", 0x80000000 | len(msg)) + msg)
        head = struct.unpack(">I", self.read(4))[0]
        reply = Reader(self.read(head & 0x7fffffff))
        Client.slowest = max(Client.slowest, time.time() - start)
        assert reply.u32() == self.xid and reply.u32() == 1 and reply.u32() == 0
        reply.take(8)
        return reply.u32(), reply
    def read(self, n):
        data = b""
        while len(data) < n:
            part = self.s.recv(n - len(data))
            if not part: raise ConnectionError("서버가 연결을 닫음")
            data += part
        return data
    def nfs(self, proc, body):
        while True:
            accept, r = self.raw(100003, proc, body)
            assert accept == 0, f"RPC 거절 {accept}"
            status = r.u32()
            if status != JUKEBOX: return status, r
            time.sleep(0.5)

    def mount(self, path):
        _, r = self.raw(100005, 1, opaque(path.encode()))
        status = r.u32()
        return status, r.opaque() if status == 0 else None
    def getattr(self, h):
        st, r = self.nfs(1, opaque(h))
        if st: return st, None
        a = r.attr(); r.end(); return st, a
    def lookup(self, h, name):
        st, r = self.nfs(3, opaque(h) + opaque(name if isinstance(name, bytes) else name.encode()))
        if st: r.post(); r.end(); return st, None
        fh = r.opaque(); r.post(); r.post(); r.end(); return st, fh
    def create(self, h, name, mode=0):
        body = opaque(h) + opaque(name.encode()) + struct.pack(">I", mode) + (b"\0" * 8 if mode == 2 else struct.pack(">IIIIQII", 0, 0, 0, 1, 0, 0, 0))
        st, r = self.nfs(8, body)
        if st: r.wcc(); r.end(); return st, None
        assert r.u32(); fh = r.opaque(); r.post(); r.wcc(); r.end(); return st, fh
    def write(self, h, offset, data, stable=0):
        st, r = self.nfs(7, opaque(h) + struct.pack(">QII", offset, len(data), stable) + opaque(data))
        r.wcc()
        if st == 0: assert r.u32() == len(data); r.u32(); r.u64()
        r.end(); return st
    def commit(self, h):
        st, r = self.nfs(21, opaque(h) + struct.pack(">QI", 0, 0)); r.wcc()
        if st == 0: r.u64()
        r.end(); return st
    def readfile(self, h, offset, count):
        st, r = self.nfs(6, opaque(h) + struct.pack(">QI", offset, count)); r.post()
        if st: r.end(); return st, None, None
        n, eof = r.u32(), r.u32(); data = r.opaque(); assert len(data) == n; r.end(); return st, data, eof
    def simple(self, proc, h, name, extra=b"", wccs=1):
        st, r = self.nfs(proc, opaque(h) + opaque(name.encode()) + extra)
        if proc == 9 and st == 0: r.u32(); r.opaque(); r.post()
        for _ in range(wccs): r.wcc()
        r.end(); return st
    def mkdir(self, h, name): return self.simple(9, h, name, b"\0" * 24)
    def remove(self, h, name): return self.simple(12, h, name)
    def rmdir(self, h, name): return self.simple(13, h, name)
    def rename(self, h, a, h2, b): return self.simple(14, h, a, opaque(h2) + opaque(b.encode()), 2)
    def setattr(self, h, size=None, mtime=None):
        body = opaque(h) + b"\0" * 12 + (struct.pack(">IQ", 1, size) if size is not None else b"\0" * 4) + b"\0" * 4
        body += (struct.pack(">III", 2, mtime, 0) if mtime is not None else b"\0" * 4) + b"\0" * 4
        st, r = self.nfs(2, body); r.wcc(); r.end(); return st
    def list(self, h, plus=True, count=32768):
        cookie, names = 0, []
        while True:
            body = opaque(h) + struct.pack(">QQ", cookie, 0) + (struct.pack(">II", 8192, count) if plus else struct.pack(">I", count))
            st, r = self.nfs(17 if plus else 16, body)
            r.post()
            if st: return st, names
            assert len(r.data) <= count + 200
            r.u64()
            while r.u32():
                r.u64(); name = r.opaque().decode(); cookie = r.u64()
                if plus: r.post(); r.u32() and r.opaque()
                names.append(name)
            eof = r.u32(); r.end()
            if eof: return 0, names


def hafs(*args): return subprocess.run([HAFS, *args], capture_output=True, text=True, timeout=120).stdout

def saved(timeout=30):
    end = time.time() + timeout
    while time.time() < end:
        if "모두 휴대폰에 저장됨" in hafs("status"): return True
        time.sleep(0.3)
    return False


log = open("/tmp/hafs-direct.log", "w+")
server = subprocess.Popen([HAFS, "start", "--serial", SERIAL, "--test-folder", FOLDER, "--no-mount"], stdout=log, stderr=log)
try:
    for _ in range(100):
        log.seek(0); found = re.search(r"포트 (\d+) 경로 (\S+)", log.read())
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

    small = os.urandom(200_001)
    st, f = c.create(root, "작은 파일.bin"); check("만들기", st == 0)
    for at in range(0, len(small), 65536): st |= c.write(f, at, small[at:at + 65536])
    check("쓰기와 COMMIT", st == 0 and c.commit(f) == 0)
    check("시각 바꾸기", c.setattr(f, mtime=1_600_000_000) == 0)
    check("휴대폰 저장 완료 알림", saved())
    check("휴대폰 내용 일치", shell(f"cat '{ROOT}/작은 파일.bin'") == small)
    check("휴대폰 시각 일치", shell(f"stat -c %Y '{ROOT}/작은 파일.bin'").strip() == b"1600000000")
    st, data, eof = c.readfile(f, 0, 1000); check("앞부분 읽기", data == small[:1000] and not eof)
    st, data, eof = c.readfile(f, 200_000, 65536); check("끝부분 읽기", data == small[200_000:] and eof)
    check("끝 너머 읽기", c.readfile(f, 300_000, 10)[1:] == (b"", 1))

    names = ["it's $5 & #1.txt", "$(touch x)`id`;.txt", " 앞뒤 공백 ", "-rf", "%20 [a] {b} ~ ! = +.txt", "éü 日本 🎉.txt", "가" * 84]
    for name in names:
        st, h = c.create(root, name); ok = st == 0 and c.write(h, 0, name.encode(), 2) == 0
        check(f"특수 이름 만들기 {name[:20]!r}", ok, st or "")
    check("특수 이름 저장 완료", saved())
    got = [n for n in shell(f"cd {ROOT}; for f in * .[!.]*; do printf '%s\\0' \"$f\"; done").decode().split("\0") if n]
    check("특수 이름이 휴대폰에 그대로 있음", set(names) <= set(got), set(names) - set(got) or "")
    check("휴대폰이 받지 않는 문자 거절", all(c.create(root, f"a{x}b")[0] == INVAL for x in '"*:<>?\\|\n\t\x7f'))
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
    check(".Trashes 거절", c.mkdir(root, ".Trashes") == ACCES)
    time.sleep(3)
    check("맥 전용 파일이 휴대폰에 없음", not shell(f"ls -a {ROOT} | grep -E 'DS_Store|^[.]_'").strip())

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
    st, h = c.lookup(root, "edit.txt"); check("휴대폰에서 만든 파일 보기", st == 0)
    check("일부 고치기", c.write(h, 3, b"XY", 2) == 0 and saved() and shell(f"cat {ROOT}/edit.txt") == b"012XY56789")
    check("크기 줄이기", c.setattr(h, size=4) == 0 and c.commit(h) == 0 and saved() and shell(f"cat {ROOT}/edit.txt") == b"012X")
    st, h = c.create(root, "race.txt"); shell(f"printf phone > {ROOT}/race.txt"); c.write(h, 0, b"mac", 2); time.sleep(5)
    check("휴대폰에 생긴 같은 이름 보호", shell(f"cat {ROOT}/race.txt") == b"phone" and "race.txt" in hafs("status"))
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

    log.seek(0); check("서버 살아 있음", server.poll() is None)
    print(f"가장 느린 응답 {Client.slowest:.2f}초")
    out = hafs("stop"); check("정상 종료", "볼륨을 꺼냈습니다" in out and server.wait(10) == 0, "" if "꺼냈습니다" in out else out)
    check("휴대폰에 임시 파일이 남지 않음", not shell(f"find {ROOT} -name '.hafs-*.part'").strip())
finally:
    if server.poll() is None: server.kill()
    shell(f"[ -e {ROOT}/.hafs-test ] && rm -r {ROOT}")
print(f"\n통과 {passed}, 실패 {failed}. 서버 기록: /tmp/hafs-direct.log")
sys.exit(failed > 0)
