import Foundation

/// 기기 한 대와 볼륨 하나의 연결. 끝나는 길은 여럿이지만 뒷정리와 `onEnd`는 한 번만 한다.
final class Session {
    enum End { case ejected, disconnected, frozen }

    static let support = Mounter.home.appendingPathComponent("Library/Application Support/hafs")
    static let pidFile = support.appendingPathComponent("pid")
    static let staging = support.appendingPathComponent("staging")
    private static let frozenLimit: TimeInterval = 60

    let adb: Adb
    let root: String
    let store: Store
    private let server: NFSServer
    private let folder: URL
    private var guardPipe: Pipe?
    private var timer: DispatchSourceTimer?
    private let ending = NSLock()
    private var ended: (done: Bool, message: String)?
    private var left = false
    private let lock = NSLock()
    private var lastAnswer = Date()
    private var unplugged = false
    var onEnd: (End, String) -> Void = { _, _ in }
    /// 보관함에 넣은 수. 지우기가 잠잠해진 뒤 부른다.
    var onTrash: (Int) -> Void = { _ in }

    init(adb: Adb, root: String, title: String) throws {
        self.adb = adb; self.root = root
        let manager = FileManager.default
        try manager.createDirectory(at: Self.staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if try !manager.contentsOfDirectory(atPath: Self.staging.path).isEmpty {
            log("지난번에 정상으로 끝나지 않아 임시 파일이 남아 있습니다. 지우지 않았습니다: \(Self.staging.path)")
        }
        folder = Self.staging.appendingPathComponent(randomHex(8))
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let parts = PartList(url: Self.support.appendingPathComponent("parts-\(adb.serial.filter { $0.isLetter || $0.isNumber }).json"))
        parts.clean(adb: adb, root: root)
        store = Store(adb: adb, root: root, session: folder, parts: parts)
        server = try NFSServer(store: store, title: title)
    }

    func start(mount: Bool, hidden: Bool) throws {
        do {
            guard (try? store.freeSpace()) != nil else { throw Failure("기기의 남은 용량을 읽지 못해 연결하지 않았습니다.") }
            server.start()
            guardPipe = try Mounter.startGuard(server.source)
            try "\(getpid())".write(to: Self.pidFile, atomically: true, encoding: .utf8)
            if mount {
                try Mounter.mount(server.source, port: server.port, hidden: hidden)
                server.closeMounting()
            } else {
                log("서버만 켰습니다. 포트 \(server.port) 경로 \(server.source.dropFirst("127.0.0.1:".count))")
            }
        } catch {
            Mounter.forceUnmount(server.source)
            cleanUp()
            throw error
        }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "tick"))
        var outside = false
        timer.schedule(deadline: .now(), repeating: 0.5)
        timer.setEventHandler { [self] in
            store.tick()
            // Finder에서 꺼냈으면 남은 전송을 마치고 끝낸다.
            if mount && !outside && !Mounter.isMounted(server.source) {
                outside = true
                log("볼륨이 밖에서 꺼졌습니다.")
                Thread.detachNewThread { self.finish(.ejected, self.stop(force: false)) }
            }
        }
        timer.resume()
        self.timer = timer
        Thread.detachNewThread { [self] in watchPhone() }
    }

    /// 기기가 연결된 채 얼어붙었는지 본다. 케이블이 빠진 것은 adb 서버가 따로 알려 준다.
    private func watchPhone() {
        var sent: UInt64 = 0
        while !ending.sync({ left }) {
            if (try? adb.stat(root)) != nil { lock.sync { lastAnswer = Date() } }
            let now = store.sentBytes
            if now != sent { sent = now; lock.sync { lastAnswer = Date() } } // 보내는 중이면 살아 있다.
            if silence > Self.frozenLimit {
                log("기기가 \(Int(Self.frozenLimit))초 넘게 응답하지 않습니다. 볼륨을 꺼냅니다.")
                return finish(.frozen, stop(force: true))
            }
            if silence < 5 {
                _ = try? store.freeSpace()
                if let count = store.trash.settled() { onTrash(count) }
            }
            sleep(2)
        }
    }

    private var silence: TimeInterval { lock.sync { -lastAnswer.timeIntervalSinceNow } }
    var isStalled: Bool { silence > 15 }

    /// 케이블이 빠졌다. 기다리던 요청을 모두 바로 오류로 끝내고 볼륨을 꺼낸다.
    func disconnected() {
        guard lock.sync({ defer { unplugged = true }; return !unplugged }) else { return }
        store.goOffline()
        log("기기 연결이 끊겼습니다. 볼륨을 꺼냅니다.")
        Thread.detachNewThread { [self] in
            sleep(1)
            finish(.disconnected, stop(force: true))
        }
    }

    /// 다른 프로그램이 볼륨을 쓰고 있으면 꺼내지 않고 done이 false인 까닭을 준다. 답을 전한 뒤 `finish`를 불러야 끝난다.
    func stop(force: Bool) -> (done: Bool, message: String) {
        if force {
            store.goOffline() // 정상 종료가 기다리고 있었다면 그것도 함께 끝난다.
            Mounter.forceUnmount(server.source)
        }
        return ending.sync {
            if let ended { return ended }
            if let reason = force ? nil : Mounter.unmount(server.source) {
                return (false, "다른 프로그램이 쓰고 있어 꺼내지 못했습니다. 열린 파일과 Finder 창을 닫고 다시 하거나 강제로 꺼내세요(hafs stop --force).\n\(reason)")
            }
            while !store.drain() { usleep(200_000) }
            let older = Unsent.files(adb.serial).count
            let unsent = Unsent.newFolder(adb.serial)
            let count = store.rescue(to: unsent)
            var lines = [Mounter.isMounted(server.source) ? "볼륨을 꺼내지 못했습니다. hafs stop --force를 다시 실행하세요." : "볼륨을 꺼냈습니다."]
            if count > 0 { lines.append("기기에 보내지 못한 파일 \(count)개를 맥에 남겼습니다: \(unsent.path)") }
            if older > 0 { lines.append("전에 보내지 못한 파일 \(older)개도 맥에 남아 있습니다: \(Unsent.folder.path)") }
            if count + older == 0 { lines.append("기기에 보내지 못한 파일은 없습니다. 케이블을 뽑아도 됩니다.") }
            let result = (true, lines.joined(separator: "\n"))
            ended = result
            return result
        }
    }

    func finish(_ end: End, _ result: (done: Bool, message: String)) {
        guard result.done else { return log(result.message) }
        guard ending.sync({ defer { left = true }; return !left }) else { return }
        log(result.message)
        cleanUp()
        onEnd(end, result.message)
    }

    private func cleanUp() {
        timer?.cancel()
        store.goOffline()
        server.stop()
        guardPipe = nil // 파이프가 닫히면 감시 프로세스도 끝난다.
        for url in [folder, Self.pidFile] { try? FileManager.default.removeItem(at: url) }
        if !Mounter.isMounted() { rmdir(Mounter.point) }
    }
}

/// 기기에 보내지 못해 맥에 남긴 파일. 다른 기기에 보내지 않도록 폴더 이름에 기기 번호를 적는다.
enum Unsent {
    static let folder = Mounter.home.appendingPathComponent("hafs/unsent")

    private static func suffix(_ serial: String) -> String { "-" + serial.filter { $0.isLetter || $0.isNumber } }

    static func newFolder(_ serial: String) -> URL {
        folder.appendingPathComponent("\(Int(Date().timeIntervalSince1970))\(suffix(serial))")
    }

    static func files(_ serial: String) -> [(file: URL, relative: String)] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(suffix(serial)) }.sorted()
        return names.flatMap { name -> [(URL, String)] in
            let base = folder.appendingPathComponent(name)
            let paths = FileManager.default.enumerator(atPath: base.path)?.compactMap { $0 as? String } ?? []
            return paths.filter { !Store.isJunk(($0 as NSString).lastPathComponent) && !isDirectory(base.appendingPathComponent($0).path) }.map { (base.appendingPathComponent($0), $0) }
        }
    }
}
