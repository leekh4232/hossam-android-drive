import Foundation

/// 기기 한 대와 볼륨 하나의 연결. 끝나는 길은 여럿이지만 뒷정리와 `onEnd`는 한 번만 한다.
final class Session {
    enum End { case ejected, disconnected, frozen }

    static let support = Mounter.home.appendingPathComponent("Library/Application Support/hafs")
    static let pidFile = support.appendingPathComponent("pid")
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
    private var mounts = false
    private(set) var kept = Kept() // `stop`이 끝난 뒤의 값
    private let lock = NSLock()
    private var lastAnswer = Date()
    private var unplugged = false
    var onEnd: (End, String) -> Void = { _, _ in }
    /// Finder 등 밖에서 볼륨을 꺼내 남은 전송을 마치기 시작할 때 부른다.
    var onOutside: () -> Void = {}
    static let unmounted = "볼륨을 꺼냈습니다."
    static let stillMounted = "볼륨을 꺼내지 못했습니다. andrive stop --force를 다시 실행하세요."
    /// 보관함에 넣은 수. 지우기가 잠잠해진 뒤 부른다.
    var onTrash: (Int) -> Void = { _ in }

    init(adb: Adb, root: String, title: String) throws {
        self.adb = adb; self.root = root
        let manager = FileManager.default
        try manager.createDirectory(at: Staging.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        folder = Staging.folder.appendingPathComponent(randomHex(8))
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        func list(_ name: String) -> URL { Self.support.appendingPathComponent("\(name)-\(adb.serial.filter { $0.isLetter || $0.isNumber }).json") }
        let parts = PartList(url: list("parts")), openDeleted = OpenDeleted(url: list("deleted"))
        parts.clean(adb: adb, root: root)
        store = Store(adb: adb, root: root, session: folder, parts: parts, openDeleted: openDeleted)
        openDeleted.clean(adb: adb, root: root, trash: store.trash)
        server = try NFSServer(store: store, title: title)
    }

    func start(mount: Bool, hidden: Bool) throws {
        mounts = mount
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
                onOutside()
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
                if autoreleasepool(invoking: store.refreshCards) { onTrash(0) } // 카드의 보관함도 함께 나타나거나 사라진다.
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
            let clean = !mounts || Mounter.isMounted(server.source)
            if let reason = force ? nil : Mounter.unmount(server.source) {
                return (false, "다른 프로그램이 쓰고 있어 꺼내지 못했습니다. 열린 파일과 Finder 창을 닫고 다시 하거나 강제로 꺼내세요(andrive stop --force).\n\(reason)")
            }
            while !store.drain(clean: clean) { usleep(200_000) }
            let older = Unsent.files(adb.serial).count, olderDoubtful = Unsent.doubtful
            kept = store.rescueAll()
            var lines = [Mounter.isMounted(server.source) ? Self.stillMounted : Self.unmounted]
            lines += kept.lines
            if older > 0 { lines.append("전에 보내지 못한 파일 \(older)개도 맥에 남아 있습니다: \(Unsent.folder.path)") }
            if olderDoubtful > 0 { lines.append("전에 따로 남긴, 다 복사되지 않았을 수 있는 파일 \(olderDoubtful)개도 맥에 있습니다: \(Unsent.folder.path)") }
            if kept.isEmpty && older + olderDoubtful == 0 { lines.append("기기에 보내지 못한 파일은 없습니다. 케이블을 뽑아도 됩니다.") }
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
        Staging.clear(folder)
        try? FileManager.default.removeItem(at: Self.pidFile)
        if !Mounter.isMounted() { rmdir(Mounter.point) }
    }
}

/// 볼륨에 넣은 내용을 기기로 보낼 때까지 두는 곳. 규칙은 하나다.
/// 기기에 온전히 저장됐거나 `unsent`로 옮긴 것을 확인한 파일만 지운다. 나머지는 연결이 어떻게 끝나도 남기고 있는 곳을 알린다.
enum Staging {
    static let folder = Session.support.appendingPathComponent("staging")

    private static func contents(_ url: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted().map { url.appendingPathComponent($0) }
    }

    static func clear(_ session: URL) {
        for file in contents(session) where LocalFile.isDisposable(file) { unlink(file.path) }
        rmdir(session.path) // 남은 파일이 있으면 지워지지 않는다.
    }

    /// 지난번에 정상으로 끝나지 않아 남은 파일을 `unsent`로 옮긴다. 옮기지 못한 것은 `count`로 센다. 연결이 없을 때만 부른다.
    static func recover() -> Kept {
        var kept = Kept(), folders: [String: URL] = [:]
        for session in contents(folder) {
            for file in contents(session) {
                guard let origin = LocalFile.origin(of: file) else { continue }
                let key = origin.serial + (origin.whole ? "" : "?")
                let target = folders[key] ?? Unsent.newFolder(origin.serial, whole: origin.whole)
                folders[key] = target
                do {
                    try LocalFile.moveOut(file, to: target.appendingPathComponent(origin.path))
                    if origin.whole { kept.whole += 1 } else { kept.doubtful += 1 }
                } catch { log("남은 임시 파일을 옮기지 못함: \(origin.path): \(error)") }
            }
            clear(session)
        }
        return kept
    }

    /// 옮기지 못한 파일과, 0.1.4까지의 앱이 원래 자리를 적지 않고 남긴 파일의 수
    static func count(except live: URL?) -> Int {
        contents(folder).filter { $0.lastPathComponent != live?.lastPathComponent }.reduce(0) { $0 + contents($1).count { fileSize($0) > 0 } }
    }
}

/// 기기에 보내지 못해 맥에 남긴 파일. 다른 기기에 보내지 않도록 폴더 이름에 기기 번호를 적는다.
enum Unsent {
    static let folder = Mounter.home.appendingPathComponent("hafs/unsent")

    private static func suffix(_ serial: String) -> String { "-" + serial.filter { $0.isLetter || $0.isNumber } }

    /// 복사가 끝나기 전이었을 수 있는 파일은 이 말이 붙은 폴더에 따로 둔다. 기기 번호로 끝나지 않으므로 이어서 보내지 않는다.
    private static let doubtfulMark = " 다 복사되지 않았을 수 있음"

    /// 같은 초에 두 번 만들어도 겹치지 않는, 아직 없는 폴더
    static func newFolder(_ serial: String, whole: Bool = true) -> URL {
        var time = Int(Date().timeIntervalSince1970)
        while true {
            let url = folder.appendingPathComponent("\(time)\(suffix(serial))\(whole ? "" : doubtfulMark)")
            if !FileManager.default.fileExists(atPath: url.path) { return url }
            time += 1
        }
    }

    static func files(_ serial: String) -> [(file: URL, relative: String)] { files { $0.hasSuffix(suffix(serial)) } }
    /// 기기와 관계없이 이어서 보낼 수 있는 파일의 수
    static var all: Int { files { !$0.hasSuffix(doubtfulMark) }.count }
    static var doubtful: Int { files { $0.hasSuffix(doubtfulMark) }.count }

    /// 이어서 보낸 뒤 비게 된 폴더를 치운다. Finder가 만든 .DS_Store만 남은 폴더도 빈 것으로 본다.
    static func dropEmptyFolders(above file: URL) {
        var parent = file.deletingLastPathComponent()
        while parent.path.hasPrefix(folder.path + "/"), let names = try? FileManager.default.contentsOfDirectory(atPath: parent.path), names.allSatisfy(Store.isJunk) {
            names.forEach { unlink(parent.appendingPathComponent($0).path) }
            guard rmdir(parent.path) == 0 else { return }
            parent.deleteLastPathComponent()
        }
    }

    private static func files(_ wanted: (String) -> Bool) -> [(file: URL, relative: String)] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter(wanted).sorted()
        return names.flatMap { name -> [(URL, String)] in
            let base = folder.appendingPathComponent(name)
            let paths = FileManager.default.enumerator(atPath: base.path)?.compactMap { $0 as? String } ?? []
            return paths.filter { !Store.isJunk(($0 as NSString).lastPathComponent) && !isDirectory(base.appendingPathComponent($0).path) }.map { (base.appendingPathComponent($0), $0) }
        }
    }
}
