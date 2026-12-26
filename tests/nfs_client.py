"""시험에서 쓰는 작은 NFSv3 클라이언트"""
import os, socket, struct, time

OK, NOENT, ACCES, EXIST, NOTDIR, ISDIR, INVAL, NAMETOOLONG, NOTEMPTY, STALE, BADHANDLE, NOTSUPP, JUKEBOX = \
    0, 2, 13, 17, 20, 21, 22, 63, 66, 70, 10001, 10004, 10008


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
        self.xid = int.from_bytes(os.urandom(3), "big") # 연결마다 달라야 다른 연결의 요청과 섞이지 않는다.
    def raw(self, program, proc, body, version=3, again=False):
        """again이면 앞 요청의 번호를 그대로 쓴다. 연결이 다시 이어졌을 때 macOS가 하는 일과 같다."""
        self.xid += not again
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
