"""시험에서 쓰는 가짜 adb 서버. 진짜 adb 서버로 이어 주면서 기기를 여러 대로 보이게 하거나, 정한 명령을 늦추거나 실패시킨다.

hafs는 adb와 같은 환경 변수 ANDROID_ADB_SERVER_PORT로 이 서버를 쓴다. 에뮬레이터가 아닌 기기 번호는 잇지 않는다.
"""
import socket, threading, time


class FakeAdb:
    def __init__(self, serial, names=None):
        assert serial.startswith("emulator-")
        self.serial, self.names = serial, list([serial] if names is None else names)
        self.change = threading.Condition()
        self.rules = [] # (명령에 든 글, 기다릴 초, 명령을 바꾸는 함수나 None)
        self.seen = []
        self.serve(0)

    def serve(self, port):
        self.listener = socket.create_server(("127.0.0.1", port)); self.port = self.listener.getsockname()[1]
        threading.Thread(target=self._accept, args=(self.listener,), daemon=True).start()

    def plug(self, *names):
        with self.change: self.names = list(names); self.change.notify_all()

    def _accept(self, listener):
        while True:
            c = listener.accept()[0]; threading.Thread(target=self._serve, args=(c,), daemon=True).start()

    @staticmethod
    def _read(c, n):
        data = b""
        while len(data) < n:
            part = c.recv(n - len(data))
            if not part: raise OSError
            data += part
        return data

    def _list(self):
        text = "".join(f"{n}\tdevice\n" for n in self.names).encode(); return b"%04x" % len(text) + text

    def _serve(self, c):
        up = None
        try:
            query = self._request(c)
            if query == "host:devices": return c.sendall(b"OKAY" + self._list())
            if query == "host:track-devices":
                c.sendall(b"OKAY"); last = None
                while True:
                    with self.change:
                        if self.names == last: self.change.wait(1)
                        now = list(self.names)
                    if now != last: c.sendall(self._list()); last = now
                    c.setblocking(False)
                    try:
                        if not c.recv(1): return
                    except BlockingIOError: pass
                    finally: c.setblocking(True)
            name = next((n for n in self.names if n in query), None)
            if not name: return c.sendall(b"FAIL0009not found")
            up = socket.create_connection(("127.0.0.1", 5037)); self._send(up, query.replace(name, self.serial))
            if query.startswith("host:transport:"):
                c.sendall(self._read(up, 4)); service = self._request(c)
                self.seen.append(service)
                for text, delay, instead in self.rules:
                    if text in service: time.sleep(delay); service = instead(service) if instead else service
                self._send(up, service)
            threading.Thread(target=self._pump, args=(up, c), daemon=True).start(); self._pump(c, up)
        except OSError: pass
        finally:
            c.close()
            if up: up.close()

    def _request(self, c): return self._read(c, int(self._read(c, 4), 16)).decode()
    @staticmethod
    def _send(c, text): body = text.encode(); c.sendall(b"%04x" % len(body) + body)

    @staticmethod
    def _pump(a, b):
        try:
            while data := a.recv(1 << 16): b.sendall(data)
        except OSError: pass
        for s in (a, b):
            try: s.shutdown(2)
            except OSError: pass
