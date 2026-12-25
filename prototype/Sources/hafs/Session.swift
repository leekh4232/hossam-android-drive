import Foundation

/// 켜져 있는 동안의 연결 하나. 끝내는 길은 셋이다: 정상 종료, 강제 종료, 케이블 빠짐.
final class Session {
    static let support = Mounter.home.appendingPathComponent("Library/Application Support/hafs")
    static let pidFile = support.appendingPathComponent("pid")
    static let staging = support.appendingPathComponent("staging")

    private let adb: Adb
    private let store: Store
    private let server: NFSServer
    private let folder: URL
    private var guardPipe: Pipe?
    private var timer: DispatchSourceTimer?
    private let ending = NSLock()
    private var ended: (done: Bool, message: String)?

    init(adb: Adb, root: String) throws {
        self.adb = adb
        let manager = FileManager.default
        try manager.createDirectory(at: Self.staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if try !manager.contentsOfDirectory(atPath: Self.staging.path).isEmpty {
            log("지난번에 정상으로 끝나지 않아 임시 파일이 남아 있습니다. 지우지 않았습니다: \(Self.staging.path)")
        }
        folder = Self.staging.appendingPathComponent(randomHex(8))
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let serialName = adb.serial.filter { $0.isLetter || $0.isNumber }
        let parts = PartList(url: Self.support.appendingPathComponent("parts-\(serialName).json"))
        parts.clean(adb: adb, root: root)
        store = Store(adb: adb, root: root, session: folder, parts: parts)
        server = try NFSServer(store: store)
    }

    func start(mount: Bool, hidden: Bool) throws {
        do {
            guard (try? store.freeSpace()) != nil else { throw Failure("휴대폰의 남은 용량을 읽지 못해 연결하지 않았습니다.") }
            server.start()
            guardPipe = try Mounter.startGuard()
            try "\(getpid())".write(to: Self.pidFile, atomically: true, encoding: .utf8)
            if mount {
                try Mounter.mount(port: server.port, path: server.exportPath, hidden: hidden)
                server.closeMounting()
            } else {
                log("서버만 켰습니다. 포트 \(server.port) 경로 \(server.exportPath)")
            }
            try Control.serve(self)
        } catch {
            Mounter.forceUnmount()
            cleanUp()
            throw error
        }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "tick"))
        var ejected = false
        timer.schedule(deadline: .now(), repeating: 0.5)
        timer.setEventHandler { [self] in
            store.tick()
            // Finder에서 꺼냈으면 남은 전송을 마치고 끝낸다.
            if mount && !ejected && !Mounter.isMounted {
                ejected = true
                log("볼륨이 밖에서 꺼졌습니다.")
                Thread.detachNewThread { self.leave(self.stop(force: false)) }
            }
        }
        timer.resume()
        self.timer = timer
        Thread.detachNewThread { [self] in
            adb.waitUntilDisconnected()
            store.goOffline() // 기다리던 요청이 모두 바로 오류로 끝난다.
            log("휴대폰 연결이 끊겼습니다. 볼륨을 꺼냅니다.")
            sleep(1)
            leave(stop(force: true))
        }
    }

    func status() -> String { store.status() }

    /// 끝났으면 done이 true. 다른 프로그램이 볼륨을 쓰고 있으면 끝내지 않는다.
    func stop(force: Bool) -> (done: Bool, message: String) {
        if force {
            store.goOffline() // 정상 종료가 기다리고 있었다면 그것도 함께 끝난다.
            Mounter.forceUnmount()
        }
        return ending.sync {
            if let ended { return ended }
            if let reason = force ? nil : Mounter.unmount() {
                return (false, "다른 프로그램이 쓰고 있어 꺼내지 못했습니다. 열린 파일과 Finder 창을 닫고 다시 하거나 hafs stop --force를 쓰세요.\n\(reason)")
            }
            while !store.drain() { usleep(200_000) }
            let unsent = Mounter.home.appendingPathComponent("hafs/unsent/\(Int(Date().timeIntervalSince1970))")
            let count = store.rescue(to: unsent)
            var lines = [Mounter.isMounted ? "볼륨을 꺼내지 못했습니다. hafs stop --force를 다시 실행하세요." : "볼륨을 꺼냈습니다."]
            lines.append(count == 0 ? "휴대폰에 보내지 못한 파일은 없습니다. 케이블을 뽑아도 됩니다."
                                    : "휴대폰에 보내지 못한 파일 \(count)개를 맥에 남겼습니다: \(unsent.path)")
            let result = (true, lines.joined(separator: "\n"))
            ended = result
            return result
        }
    }

    func leave(_ result: (done: Bool, message: String)) {
        guard result.done else { return log(result.message) }
        ending.lock() // 풀지 않는다. 여러 길로 함께 끝나도 뒷정리는 한 번만 한다.
        log(result.message)
        usleep(300_000) // stop을 부른 터미널에 답이 전해질 틈
        cleanUp()
        exit(0)
    }

    private func cleanUp() {
        for url in [folder, Self.pidFile, Control.path] { try? FileManager.default.removeItem(at: url) }
        if !Mounter.isMounted { rmdir(Mounter.point) }
    }
}

/// 다른 터미널의 status와 stop을 받는 통로. 본인만 열 수 있는 폴더에 둔다.
enum Control {
    static let path = Session.support.appendingPathComponent("control.sock")

    private static func withAddress(_ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return -1 }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.path.utf8) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    static func serve(_ session: Session) throws {
        unlink(path.path)
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard withAddress({ bind(listener, $0, $1) }) == 0, listen(listener, 4) == 0 else { throw Failure("제어 통로를 열지 못했습니다.") }
        Thread.detachNewThread {
            while true {
                let fd = accept(listener, nil, nil)
                guard fd >= 0 else { continue }
                Thread.detachNewThread { answer(Socket(fd: fd), session) }
            }
        }
    }

    private static func answer(_ socket: Socket, _ session: Session) {
        socket.setTimeout(5)
        let command = String(decoding: socket.readToEnd(), as: UTF8.self)
        guard command.hasPrefix("stop") else {
            try? socket.write(Data(session.status().utf8))
            return
        }
        let result = session.stop(force: command == "stop force")
        try? socket.write(Data(result.message.utf8))
        socket.abort()
        session.leave(result)
    }

    /// 켜져 있지 않거나 제한 시간 안에 답이 없으면 nil
    static func send(_ command: String, timeout: Int) -> String? {
        let connection = Socket(fd: socket(AF_UNIX, SOCK_STREAM, 0))
        guard withAddress({ connect(connection.fd, $0, $1) }) == 0 else { return nil }
        connection.setTimeout(timeout)
        try? connection.write(Data(command.utf8))
        shutdown(connection.fd, SHUT_WR)
        let reply = connection.readToEnd()
        return reply.isEmpty ? nil : String(decoding: reply, as: UTF8.self)
    }
}
