import Foundation

/// 이름과 판 번호는 여기서만 고친다. build.sh도 이 두 줄을 읽는다.
let appName = "말랑말랑 Andrive"
let appVersion = "0.2.0"

struct Settings: Codable, Equatable {
    var autoConnect = true
    var openFinder = true
    var allowAI = true
    var sawTrashNotice = false
    var sawGuide = false // 한 번이라도 연결했으면 처음 연결 안내를 접어 둔다.
    var sawCloseNotice = false

    static let aiIsOff = "\(appName)의 AI 제어가 꺼져 있습니다. 켜려면 앱의 「설정」에서 「AI 제어 허용」을 켜세요."
    private static let url = Session.support.appendingPathComponent("settings.json")
    /// 읽지 못한 값이 있었는지. 파일에는 적지 않는다.
    private(set) var isDamaged = false

    private enum CodingKeys: String, CodingKey { case autoConnect, openFinder, allowAI, sawTrashNotice, sawGuide, sawCloseNotice }

    static func load() -> Settings {
        do { return try JSONDecoder.standard.decode(Settings.self, from: Data(contentsOf: url)) } catch CocoaError.fileReadNoSuchFile { return Settings() } catch {
            var settings = Settings() // 꺼 둔 것인지 알 수 없으므로 AI 제어는 끈다.
            (settings.allowAI, settings.isDamaged) = (false, true)
            return settings
        }
    }

    /// 깨진 파일은 덮어쓰지 않고 이름을 바꾸어 남긴다.
    mutating func save() {
        if isDamaged {
            guard rename(Self.url.path, Self.url.path + ".broken-\(Int(Date().timeIntervalSince1970))") == 0 else { return log("깨진 설정 파일을 옮기지 못해 새로 저장하지 않음") }
            isDamaged = false
        }
        try? json.write(to: Self.url, options: .atomic)
    }
}

extension Settings {
    /// 값마다 따로 읽는다. 이전 판이 저장한 파일에 없는 설정과 읽지 못한 값만 기본값으로 채우고, 읽지 못한 AI 제어는 끈다.
    init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func read(_ key: CodingKeys, _ value: inout Bool, damaged: Bool) {
            guard values.contains(key) else { return }
            if let found = try? values.decode(Bool.self, forKey: key) { value = found } else { (value, isDamaged) = (damaged, true) }
        }
        read(.autoConnect, &autoConnect, damaged: true)
        read(.openFinder, &openFinder, damaged: true)
        read(.allowAI, &allowAI, damaged: false)
        read(.sawTrashNotice, &sawTrashNotice, damaged: false)
        read(.sawGuide, &sawGuide, damaged: false)
        read(.sawCloseNotice, &sawCloseNotice, damaged: false)
    }
}

struct Activity: Codable, Equatable, Identifiable {
    var id = UUID()
    var date = Date()
    let who, text: String
}

/// AI가 지우거나 덮어쓰기 전에 사람에게 묻는 일
struct Approval: Codable, Equatable, Identifiable {
    let id: UUID
    let title, detail, action: String // action은 허락하는 단추의 이름
    let items: [String]
}

/// 「폴더 넣기」가 끝난 뒤 알릴 말
struct FolderResult: Codable, Equatable {
    let title, text: String
    let failed: Bool
}

/// 앱의 화면과 `andrive status --json`이 함께 쓰는 지금 모습
struct Snapshot: Codable, Equatable {
    enum Phase: String, Codable { case waiting, unauthorized, connecting, connected, stalled, ejecting, ejected }
    var phase = Phase.waiting
    var serial: String?, device: String?, root: String?
    var problem: String?
    var total: UInt64?, available: UInt64?
    var cards: [Adb.Card]? // 끼워져 있는 SD 카드
    var progress = Progress()
    var unsent = 0        // 보내지 못해 맥에 남긴 파일. 이어서 보내는 동안에는 하나씩 줄어든다.
    var doubtful: Int?    // 복사가 끝나기 전이었을 수 있어 이어서 보내지 않는 파일
    var stuck: Int?       // 임시 폴더에 남아 있는 파일. 옮기지 못했거나 0.1.4까지의 앱이 남긴 것
    var resending = false // 맥에 남긴 파일을 이어서 보내는 중. 남은 파일은 progress에도 들어 있다.
    var refused: String?  // 받지 않아 넣지 않은 항목
    var refusedReason: Refused.Reason?
    var folder: FolderResult?
    var trash: [Trash.Batch] = []
    var approvals: [Approval] = []
    var activity: [Activity] = []
    var settings = Settings()

    var isOpen: Bool { phase == .connected || phase == .stalled || phase == .ejecting }
    var isBusy: Bool { progress.waiting > progress.failed }
    var name: String { device ?? "기기" }
    var toCheck: Int { (doubtful ?? 0) + (stuck ?? 0) }

    /// 창과 메뉴 막대에 보일 한 줄
    var caption: String {
        let percent = "\(Int(progress.fraction * 100))%"
        return switch phase {
        case .waiting: unsent > 0 && problem != nil ? "전송 중에 연결이 끊겼습니다" : "연결되지 않음"
        case .unauthorized: "기기에서 이 컴퓨터를 허용해 주세요"
        case .connecting: "연결하는 중"
        case .stalled: "기기가 응답하지 않습니다"
        case .ejecting: isBusy ? "마저 저장한 뒤 꺼냅니다 \(percent)" : "꺼내는 중"
        case .ejected: "꺼냈습니다. 케이블을 뽑으셔도 됩니다."
        case .connected: isBusy ? "\(progress.waiting)개를 전송하는 중 \(percent)" : "USB로 연결됨"
        }
    }

    /// `andrive status`와 MCP의 답. 창, `--json`과 어긋나지 않게 이 값들로만 만든다.
    var text: String {
        var lines: [String] = []
        if !isOpen { lines.append(phase == .unauthorized || phase == .connecting ? caption : "연결된 기기가 없습니다.") } else {
            if phase == .stalled { lines.append("\(caption).") }
            lines.append(progress.waiting > 0 ? "\(name)에 아직 저장되지 않은 파일 \(progress.waiting)개. 케이블을 뽑지 마세요."
                : unsent + toCheck > 0 ? "지금 보내는 파일은 없지만 모두 저장된 것은 아닙니다."
                : "모두 \(name)에 저장됨. 케이블을 뽑기 전에 andrive stop으로 꺼내세요.")
        }
        if resending { lines.append("맥에 남아 있던 파일을 이어서 보내는 중: 남은 파일 \(unsent)개") } else if unsent > 0 {
            lines.append("보내지 못해 맥에 남은 파일 \(unsent)개: \(Unsent.folder.path)")
            lines.append((isOpen ? "" : "기기를 다시 연결한 뒤 ") + "andrive resend나 앱의 「이어서 보내기」로 다시 보낼 수 있습니다.")
        }
        lines += checkLines
        if progress.finished > 0 { lines.append("이번 전송에서 저장한 파일: \(progress.finished)개") }
        if let folder { lines.append("\(folder.title). \(folder.text)") }
        if let problem { lines.append("확인 필요: \(problem)") }
        let left = progress.items.filter { $0.state != .done }
        lines += left.map { "  \($0.name)  " + ($0.state == .run ? "\(sizeText($0.done)) / \(sizeText($0.size))" : $0.state == .fail ? "실패: \($0.note ?? "")" : "기다리는 중") }
        if progress.waiting > left.count { lines.append("  그 밖에 \(progress.waiting - left.count)개") }
        return lines.joined(separator: "\n")
    }
}

/// 기기가 받지 않아 볼륨에 만들지 않은 항목. Finder는 까닭 없이 오류만 보이므로 앱이 알린다.
struct Refused: Equatable {
    enum Reason: String, Codable {
        case hidden, link, characters, length
        var note: String {
            switch self {
            case .hidden: "숨은 항목이라"
            case .link: "바로 가기라"
            case .characters: "이름에 받지 않는 문자가 있어"
            case .length: "이름이 너무 길어"
            }
        }
    }
    let name: String, reason: Reason
}

extension Snapshot {
    /// 사용자가 직접 확인해야 하는 파일. 앱의 알림과 `andrive status`가 같은 말을 쓴다.
    var checkLines: [String] {
        var lines: [String] = []
        if let doubtful, doubtful > 0 { lines.append("복사가 끝나기 전이었을 수 있어 이어서 보내지 않는 파일 \(doubtful)개: \(Unsent.folder.path)") }
        if let stuck, stuck > 0 { lines.append("원래 자리를 모르거나 옮기지 못한 임시 파일 \(stuck)개: \(Staging.folder.path)") }
        return lines
    }
}

/// 기기 찾기, 연결과 꺼내기, 다른 프로세스와 나누는 일을 맡는다. 앱과 `andrive start`가 함께 쓴다.
final class Hub {
    struct Config {
        var adbPath: String?
        var serial: String?     // 정하면 이 기기에만 연결한다.
        var testFolder: String? // 정하면 /sdcard 대신 이 시험 폴더만 연결한다.
        var hidden = false
        var mount = true
        var hasWindow = false
        var testAnswer: Bool?   // 에뮬레이터 시험에서 확인 창을 대신 누르는 답
    }

    let config: Config
    private let lock = NSRecursiveLock()
    private let work = DispatchQueue(label: "connect")
    private var devices: [(serial: String, state: String)] = []
    private var session: Session?
    private var connecting = false, ejecting = false, ejected = false
    private var held: Set<String> = [] // 꺼냈거나 연결하지 못한 기기. 다시 꽂거나 단추를 누를 때까지 저절로 연결하지 않는다.
    private var deviceName: String?
    private var problem: String?
    private var noServer = false // problem이 adb 서버에 닿지 못한 까닭인지
    private var unsent = 0
    private var recovered: String? // 지난번에 정상으로 끝나지 않아 켤 때 옮긴 파일의 안내. 연결해도 지우지 않고, 닫을 때까지 보인다.
    private var checked: (at: Date, doubtful: Int, stuck: Int) = (.distantPast, 0, 0)
    private var resending: [Transfer] = []
    private var stopResending = false
    private var refused: Refused?
    private var folder: FolderResult?
    private var pushingFolder = false
    private var trash: [Trash.Batch] = []
    private var approvals: [(approval: Approval, answer: (Bool) -> Void)] = []
    private var activity: [Activity]
    private var shared: [ObjectIdentifier: (socket: Socket, transfer: Transfer?)] = [:] // 명령줄과 MCP가 하고 있는 전송
    private static let activityFile = Session.support.appendingPathComponent("activity.json")
    private(set) var settings = Settings.load()

    var onConnect: () -> Void = {}
    var onEnd: (Session.End) -> Void = { _ in }

    init(_ config: Config) {
        self.config = config
        activity = (try? JSONDecoder.standard.decode([Activity].self, from: Data(contentsOf: Self.activityFile))) ?? []
        if settings.isDamaged { note("앱", "설정 파일을 읽지 못해 AI 제어를 끔") }
    }

    /// 지난번에 정상으로 끝나지 않아 임시 폴더에 남은 파일을 `unsent`로 옮긴다. 다른 앱이 켜져 있지 않은 것을 확인한 뒤에 부른다.
    func recover() {
        let kept = Staging.recover()
        lock.sync {
            unsent = Unsent.all
            guard kept.whole + kept.doubtful > 0 else { return }
            recovered = "지난번에 정상으로 끝나지 않아 맥에 남은 파일을 옮겼습니다. " + kept.lines.joined(separator: "\n")
        }
        if kept.whole + kept.doubtful > 0 { note("앱", "지난번에 남은 파일 \(kept.whole + kept.doubtful)개를 unsent 폴더로 옮김") }
    }

    func update(_ body: (inout Settings) -> Void) {
        lock.sync { body(&settings); settings.save() }
        review()
    }

    func note(_ who: String, _ text: String) {
        lock.sync {
            activity.insert(Activity(who: who, text: text), at: 0)
            activity = Array(activity.prefix(200))
            try? activity.json.write(to: Self.activityFile, options: .atomic)
        }
    }

    func clearProblem() { lock.sync { (problem, recovered) = (nil, nil) } }
    func clearFolder() { lock.sync { folder = nil } }
    func clearRefused() { lock.sync { refused = nil } }

    private func refuse(_ item: Refused) {
        guard lock.sync({ defer { refused = item }; return refused != item }) else { return } // 여러 번 거절해도 한 번만 적는다.
        note("나", "\(item.reason.note) 넣지 않음: \(item.name)")
    }

    // MARK: 기기 찾기

    func watchDevices() {
        Thread.detachNewThread { [self] in
            while true {
                do {
                    try Adb.ensureServer(config.adbPath)
                    try Adb.track { found in
                        lock.sync {
                            if noServer { (noServer, problem) = (false, nil) }
                            devices = found.filter { Adb.isWanted($0.serial, config.serial) }
                        }
                        review()
                    }
                } catch {
                    lock.sync {
                        devices = []
                        if session == nil { (noServer, problem) = (true, plain(error)) }
                    }
                    review()
                }
                sleep(3)
            }
        }
    }

    /// 기기나 설정이 바뀔 때마다, 끊긴 연결을 정리하고 새로 연결할 기기를 고른다.
    private func review() {
        let (gone, next) = lock.sync { () -> (Session?, String?) in
            let gone = held.subtracting(devices.map(\.serial))
            if !gone.isEmpty { held.subtract(gone); if held.isEmpty { ejected = false } }
            let usable = devices.filter { $0.state == "device" }.map(\.serial)
            if let session { return (usable.contains(session.adb.serial) ? nil : session, nil) }
            return (nil, config.hasWindow && settings.autoConnect && !connecting ? usable.first { !held.contains($0) } : nil)
        }
        gone?.disconnected()
        if let next { connect(next) }
    }

    // MARK: 연결과 꺼내기

    /// 단추를 눌러 연결한다. 꺼낸 기기도 다시 연결한다.
    func connect() {
        let found = lock.sync { () -> String? in
            let phone = devices.first { $0.state == "device" }?.serial
            if phone == nil, session == nil, !noServer {
                problem = devices.contains { $0.state == "unauthorized" } ? "기기 화면에서 「USB 디버깅 허용」을 눌러 주세요."
                    : "연결할 기기를 찾지 못했습니다. 케이블이 꽂혀 있는지, 기기의 USB 디버깅이 켜져 있는지, 가상 컴퓨터(Parallels 등)가 기기를 쓰고 있지 않은지 확인해 주세요."
            }
            return phone
        }
        if let found { connect(found) }
    }

    private func connect(_ serial: String) {
        let free = lock.sync { () -> Bool in
            guard session == nil, !connecting else { return false }
            (connecting, ejected, problem) = (true, false, nil)
            held.remove(serial)
            return true
        }
        guard free else { return }
        work.async { [self] in
            do {
                let adb = try Adb.checked(serial)
                try open(adb, root: config.testFolder.map { try openTestFolder($0, adb) } ?? Access.storage)
            } catch {
                log("연결하지 못함: \(error)")
                lock.sync { problem = plain(error); held.insert(serial); connecting = false }
            }
            review()
        }
    }

    /// 꺼낸 바로 뒤에는 macOS가 마운트를 드물게 거절한다. 서버는 마운트를 한 번만 받으므로 처음부터 한 번 더 연결한다.
    func open(_ adb: Adb, root: String, again: Bool = true) throws {
        let names = ((try? adb.shell("settings get global device_name; getprop ro.product.model")) ?? "").split(separator: "\n").map(String.init).filter { $0 != "null" }
        let name = names.first
        try Mounter.prepare()
        recover()
        let session = try Session(adb: adb, root: root, title: names.first { $0.allSatisfy(\.isASCII) } ?? "Phone")
        // 화면은 hub 다음에 store를 잠근다. store를 쥔 채 불린 여기서 바로 hub를 잠그면 서로 기다리게 된다.
        session.store.onSaved = { [self] count in DispatchQueue.global().async { self.note("나", "\(count)개 넣기 완료") } }
        session.store.onRefused = { [self] in refuse($0) }
        session.store.onKept = { [self] kept in
            DispatchQueue.global().async { [self] in
                lock.sync {
                    unsent = Unsent.files(adb.serial).count
                    problem = "기기에 같은 이름의 다른 항목이 생겨 보내지 못했습니다. " + kept.lines.joined(separator: "\n")
                }
            }
        }
        session.store.onMacFull = { [self] reading in
            let text = reading.map { "맥의 저장 공간이 모자라 「\($0)」 파일을 가져오지 못했습니다. 가져오는 동안 맥에 사본을 잠시 두므로 파일 크기의 두 배와 여유 공간이 필요합니다. 맥의 공간을 비운 뒤 다시 해 주세요." }
                ?? "맥의 저장 공간이 모자라 볼륨에 다 넣지 못했습니다. 기기로 보내기 전에 맥에 잠시 보관할 자리가 필요합니다. 맥의 공간을 비운 뒤 다시 넣어 주세요."
            DispatchQueue.global().async { [self] in lock.sync { problem = text } }
        }
        session.store.onCrossing = { [self] name in
            let text = "「\(name)」: 내장 저장소와 SD 카드 사이로는 바로 옮길 수 없습니다. 복사한 뒤 원래 것을 지워 주세요."
            DispatchQueue.global().async { [self] in lock.sync { problem = text } }
        }
        session.onOutside = { [self] in lock.sync { ejecting = true } }
        session.onTrash = { [self] count in
            if count > 0 { note("나", "\(count)개 삭제, 보관함에 넣음") }
            refreshTrash()
        }
        session.onEnd = { [self] in ended(session, $0, $1) }
        do { try session.start(mount: config.mount, hidden: config.hidden) } catch where again {
            log("한 번 더 연결함: \(error)")
            sleep(1)
            return try open(Adb(serial: adb.serial), root: root, again: false) // 실패한 연결은 adb도 닫아 둔다.
        }
        lock.sync {
            (self.session, deviceName, connecting, trash, refused) = (session, name, false, [], nil)
            unsent = Unsent.files(adb.serial).count
            settings.sawGuide = true
            settings.save()
        }
        note("기기", "\(name ?? "기기") 연결")
        log("연결했습니다. 기기의 \(root) → \(Mounter.point)")
        refreshTrash()
        onConnect()
    }

    private func ended(_ session: Session, _ end: Session.End, _ message: String) {
        lock.sync {
            self.session = nil
            shared.values.forEach { $0.socket.abort() } // 볼륨이 빠졌는데 명령이나 「폴더 넣기」만 계속 보내지 않게 한다.
            (ejecting, trash) = (false, [])
            ejected = end == .ejected
            if end != .disconnected { held.insert(session.adb.serial) } // 케이블을 뽑은 것이면 다시 꽂을 때 바로 연결한다.
            unsent = Unsent.files(session.adb.serial).count
            problem = switch end {
            case .ejected: nil
            case .disconnected: unsent > 0 ? "전송 중에 연결이 끊겼습니다." : nil
            case .frozen: "기기가 응답하지 않아 볼륨을 꺼냈습니다. 케이블을 다시 꽂아 주세요."
            }
            if Mounter.isMounted() || session.kept.stuck > 0 { problem = message }
        }
        if message.contains(Session.stillMounted) { forgetWhenUnmounted(message) }
        note("기기", end == .ejected ? "꺼냄" : end == .frozen ? "응답이 없어 꺼냄" : "연결 끊김")
        onEnd(end)
        review()
    }

    /// 강제로 꺼낸 볼륨은 조금 늦게 사라지기도 한다. 사라졌는데 「꺼내지 못했습니다」가 화면에 남지 않게 한다.
    private func forgetWhenUnmounted(_ message: String) {
        Thread.detachNewThread { [self] in
            while Mounter.isMounted() { sleep(1) }
            lock.sync {
                guard problem == message else { return }
                let rest = message.replacingOccurrences(of: Session.stillMounted, with: Session.unmounted)
                problem = rest.contains(Staging.folder.path) ? rest : nil
            }
        }
    }

    /// 꺼냈거나 꺼낼 것이 없으면 true. `andrive start`는 뒷정리와 함께 끝나므로 결과는 그 전에 `answer`로 알린다.
    @discardableResult
    func eject(force: Bool, answer: (String) -> Void = { _ in }) -> Bool {
        guard let session = current else {
            if force { Mounter.forceUnmount() }
            answer("연결된 기기가 없습니다.")
            return true
        }
        lock.sync { ejecting = true; problem = nil }
        // 볼륨을 거치지 않는 전송도 마치고 꺼낸다. 기다리는 사이 연결이 끝나면 멈춘다.
        while !force && lock.sync({ self.session === session && (!resending.isEmpty || shared.values.contains { $0.transfer != nil }) }) { usleep(200_000) }
        let result = session.stop(force: force)
        answer(result.message)
        if !result.done { lock.sync { ejecting = false; problem = result.message } }
        session.finish(.ejected, result)
        return result.done
    }

    private var current: Session? { lock.sync { session } }

    // MARK: 전송과 보관함

    func retryFailed() { current?.store.retryFailed() }

    /// 한 일을 알리는 글을 준다.
    @discardableResult
    func cancelTransfers() -> String {
        lock.sync {
            shared.values.filter { $0.transfer != nil }.forEach { $0.socket.abort() }
            stopResending = true
        }
        guard let session = current else { return "연결된 기기가 없습니다." }
        let kept = session.store.cancel()
        if !kept.isEmpty { note("나", "전송 취소. \(kept.whole + kept.doubtful)개를 맥에 남김" + (kept.stuck > 0 ? ", \(kept.stuck)개는 옮기지 못함" : "")) }
        lock.sync { unsent = Unsent.files(session.adb.serial).count }
        return (["전송을 취소했습니다."] + kept.lines).joined(separator: "\n")
    }

    /// 보내지 못해 맥에 남긴 파일을 원래 자리로 다시 보낸다.
    func resendUnsent() {
        guard let session = current else { return }
        let files = Unsent.files(session.adb.serial)
        let started = lock.sync { () -> Bool in
            guard resending.isEmpty else { return false }
            resending = files.map { Transfer(id: $0.file.path, name: $0.file.lastPathComponent, state: .wait, done: 0, size: fileSize($0.file)) }
            (stopResending, unsent) = (false, files.count)
            return !files.isEmpty
        }
        guard started else { return }
        work.async { [self] in
            var remote = Remote(adb: Adb(serial: session.adb.serial), root: session.root)
            remote.parts = session.store.parts
            func mayContinue() -> Bool { self.session === session && !stopResending }
            var sent = 0, failure: Error?
            for (index, (file, relative)) in files.enumerated() where lock.sync(mayContinue) {
                do {
                    lock.sync { resending[index].state = .run }
                    try remote.resend(file, to: relative) { transfer in
                        try self.lock.sync {
                            guard mayContinue() else { throw Failure("이어서 보내기를 멈췄습니다.") }
                            self.resending[index].done = transfer.done
                        }
                    }
                    try FileManager.default.trashItem(at: file, resultingItemURL: nil)
                    Unsent.dropEmptyFolders(above: file)
                    sent += 1
                    lock.sync { (resending[index].state, resending[index].done) = (.done, resending[index].size); unsent -= 1 }
                } catch {
                    failure = error
                    lock.sync { (resending[index].state, resending[index].note) = (.fail, plain(error)) }
                }
            }
            lock.sync {
                resending = []
                unsent = Unsent.files(session.adb.serial).count
                if let failure, mayContinue() { problem = "\(unsent)개를 보내지 못했습니다. \(plain(failure))" }
            }
            if sent > 0 { note("나", "\(sent)개 이어서 보내기 완료") }
            session.store.reload()
        }
    }

    /// 「폴더 넣기」에서 고를 수 있는 기기의 폴더
    func folders(in path: String) throws -> [String] {
        guard let session = current else { throw Failure("기기가 연결되어 있지 않습니다.") }
        return try Remote(adb: Adb(serial: session.adb.serial), root: session.root).list(path, limit: .max, offset: 0).items.filter { $0.type == "folder" }.map(\.name)
    }

    /// 맥의 폴더를 복사해 넣는다. `andrive push`와 같은 길이라 진행, 취소, 덮어쓰기 확인, 꺼낼 때 기다리기를 함께 쓴다.
    func pushFolder(_ source: URL, to target: String) {
        guard let session = current, lock.sync({ defer { pushingFolder = true }; return !pushingFolder }) else { return }
        let name = source.lastPathComponent, place = target.isEmpty ? "맨 위" : target
        lock.sync { folder = nil }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let result: FolderResult
            do {
                let options = try Options(["--serial", session.adb.serial], allowed: [])
                let copied = try withRemote("나", "「\(name)」 폴더를 「\(place)」에 넣기", options, changes: true) { remote in
                    var remote = remote
                    remote.parts = session.store.parts
                    return try remote.push([source.path], to: target, overwrite: true)
                }
                let names = copied.skipped.prefix(3).map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
                let skipped = copied.skipped_count == 0 ? "뺀 항목은 없습니다." : "숨은 항목이나 바로 가기 \(copied.skipped_count)개는 뺐습니다(\(names)\(copied.skipped_count > 3 ? " 등" : ""))."
                result = FolderResult(title: "「\(name)」 폴더를 넣었습니다", text: "파일 \(copied.files)개를 「\(place)」에 저장했습니다. \(skipped) 맥의 원본은 그대로 있습니다.", failed: false)
            } catch {
                let reason = plain(error).trimmingCharacters(in: ["."])
                result = FolderResult(title: "「\(name)」 폴더를 다 넣지 못했습니다", text: "\(reason). 맥의 원본은 그대로 있습니다. 먼저 저장된 파일은 기기에 남으며, 다시 넣으면 같은 이름을 덮어쓸지 묻습니다.", failed: true)
            }
            lock.sync { (folder, pushingFolder) = (result, false) }
        }
    }

    private func refreshTrash() {
        guard let session = current else { return }
        DispatchQueue.global().async { [self] in
            guard let found = try? session.store.trash.list() else { return }
            lock.sync { if self.session === session { trash = found } }
        }
    }

    private func changeTrash(_ body: @escaping (Trash) throws -> String) {
        guard let session = current else { return }
        DispatchQueue.global().async { [self] in
            do { note("나", try body(session.store.trash)) } catch { lock.sync { problem = plain(error) } }
            session.store.reload()
            refreshTrash()
        }
    }

    func restore(_ batch: Trash.Batch) {
        changeTrash {
            let kept = try $0.restore(batch.id).kept
            guard kept.isEmpty else { throw Failure("같은 이름이 이미 있어 \(kept.count)개는 보관함에 남겼습니다: \(kept.prefix(3).joined(separator: ", "))") }
            return "\(batch.title) 되돌림"
        }
    }

    func emptyTrash() { changeTrash { try $0.empty(nil); return "보관함 비움" } }

    // MARK: 확인

    func answer(_ id: UUID, _ yes: Bool) {
        lock.sync { approvals.first { $0.approval.id == id } }?.answer(yes)
    }

    /// 사람이 누를 때까지 기다린다. 물어본 쪽이 떠나거나 5분이 지나면 거절로 본다.
    private func ask(_ approval: Approval, from socket: Socket) -> Bool {
        if let answer = config.testAnswer { return answer }
        let done = DispatchSemaphore(value: 0)
        var agreed = false
        lock.sync { approvals.append((approval, { agreed = $0; done.signal() })) }
        defer { lock.sync { approvals.removeAll { $0.approval.id == approval.id } } }
        for _ in 0..<600 {
            if done.wait(timeout: .now() + 0.5) == .success { return agreed }
            if socket.isClosed { return false }
        }
        return false
    }

    // MARK: 다른 프로세스

    func serve(_ socket: Socket) {
        socket.setTimeout(5)
        guard let message = socket.receive() else { return }
        func reply(_ body: (inout Message) -> Void) {
            var message = Message()
            body(&message)
            try? socket.send(message)
        }
        switch message.command {
        case "status":
            let now = snapshot()
            reply { $0.text = now.text; $0.state = now }
        case "stop": eject(force: message.force == true) { text in reply { $0.text = text } }
        case "resend":
            guard current != nil else { return reply { $0.error = "기기가 연결되어 있지 않습니다." } }
            resendUnsent()
            let now = snapshot()
            reply { $0.text = now.resending ? "맥에 남은 파일 \(now.unsent)개를 이어서 보냅니다. 진행은 andrive status로 볼 수 있습니다." : "다시 보낼 파일이 없습니다." }
        case "cancel":
            let text = cancelTransfers()
            reply { $0.text = text }
        case "begin": share(message, socket, reply)
        default: reply { $0.error = "모르는 명령입니다. 앱과 andrive의 판이 다를 수 있습니다."; $0.code = 2 }
        }
    }

    /// 명령줄과 MCP는 이 연결의 기기와 폴더를 받아 직접 전송하고, 진행 상황과 결과를 여기에 알린다.
    private func share(_ begin: Message, _ socket: Socket, _ reply: ((inout Message) -> Void) -> Void) {
        let who = begin.who ?? "명령"
        guard who != "AI" || lock.sync({ settings.allowAI }) else { return reply { $0.error = Settings.aiIsOff } }
        guard let session = current else { return reply { $0.error = "기기가 연결되어 있지 않습니다. \(appName) 앱의 창에서 연결 상태를 확인하세요." } }
        guard begin.serial == nil || begin.serial == session.adb.serial, begin.testFolder == nil || "/sdcard/" + begin.testFolder! == session.root else {
            return reply { $0.error = "앱은 \(session.adb.serial)의 \(session.root)에 연결되어 있습니다. 다른 기기나 폴더를 쓰려면 앱에서 먼저 꺼내세요." }
        }
        let key = ObjectIdentifier(socket)
        let open = lock.sync { () -> Bool in
            guard self.session === session, !ejecting else { return false }
            shared[key] = (socket, nil)
            return true
        }
        guard open else { return reply { $0.error = "꺼내는 중이라 새로 시작하지 않았습니다." } }
        defer { lock.sync { shared[key] = nil } }
        reply { $0.serial = session.adb.serial; $0.root = session.root }
        socket.setTimeout(0)
        var result = "중단됨"
        while let message = socket.receive() {
            switch message.command {
            case "transfer": lock.sync { shared[key]?.transfer = message.transfer }
            case "approve":
                let yes = config.hasWindow && ask(Approval(id: UUID(), title: message.title ?? "", detail: message.text ?? "", action: message.action ?? "허락", items: message.items ?? []), from: socket)
                reply { if !yes { $0.error = config.hasWindow ? "사용자가 허락하지 않았습니다." : "사람의 확인이 필요합니다. \(appName) 앱을 켜고 다시 하세요." } }
            case "end":
                result = message.error.map { "실패: \($0)" } ?? "완료" + (message.skipped.map { ", 숨은 항목이나 바로 가기 \($0)개는 뺌" } ?? "")
                if message.changed == true { session.store.reload(); refreshTrash() }
            default: break
            }
        }
        note(who, "\(begin.title ?? "") \(result)")
    }

    // MARK: 지금 모습

    func snapshot() -> Snapshot {
        lock.sync {
            if checked.at.timeIntervalSinceNow < -5 { checked = (Date(), Unsent.doubtful, Staging.count(except: session?.store.session)) } // 사용자가 Finder에서 정리하면 알림도 사라진다.
            var now = Snapshot(problem: problem ?? recovered, unsent: unsent, doubtful: checked.doubtful, stuck: checked.stuck, resending: !resending.isEmpty, refused: refused?.name, refusedReason: refused?.reason, folder: folder, trash: trash, approvals: approvals.map(\.approval), activity: activity, settings: settings)
            if let session {
                now.phase = ejecting ? .ejecting : session.isStalled ? .stalled : .connected
                (now.serial, now.device, now.root) = (session.adb.serial, deviceName, session.root)
                (now.total, now.available) = (session.store.knownSpace?.total, session.store.knownSpace?.available)
                now.cards = session.store.knownCards
                now.progress = session.store.progress
                let others = shared.values.compactMap(\.transfer) + resending
                if !others.isEmpty {
                    now.progress.items = others.filter { $0.state != .done }.prefix(50) + now.progress.items
                    if now.progress.waiting == 0 {
                        let done = others.reduce(0) { $0 + $1.done + ($1.batch?.done ?? 0) }, size = others.reduce(0) { $0 + ($1.batch?.size ?? $1.size) }
                        now.progress.fraction = Double(done) / Double(max(1, size))
                    }
                    let finished = others.reduce(0) { $0 + ($1.state == .done ? 1 : 0) + ($1.batch?.finished ?? 0) }
                    now.progress.waiting += others.reduce(0) { $0 + ($1.state == .done ? 0 : 1) + ($1.batch?.left ?? 0) }
                    now.progress.finished += finished
                }
            } else {
                now.device = deviceName
                now.phase = connecting ? .connecting : devices.contains { $0.state == "unauthorized" } ? .unauthorized : ejected ? .ejected : .waiting
            }
            return now
        }
    }
}

/// 명령줄과 MCP가 기기를 쓰는 길. 앱이 켜져 있으면 앱의 연결을 함께 쓰고, 아니면 직접 연결한다.
func withRemote<T: Encodable>(_ who: String, _ title: String, _ options: Options, changes: Bool = false, _ body: (Remote) throws -> T) throws -> T {
    let isAI = who == "AI"
    guard let app = Control.connect() else {
        guard !isAI || Settings.load().allowAI else { throw Failure(Settings.aiIsOff) }
        let (adb, root) = try connect(options)
        var remote = Remote(adb: adb, root: root)
        if isAI { remote.approve = { _, _, _, _ in throw Failure("AI가 지우거나 덮어쓰려면 사람의 확인이 필요합니다. \(appName) 앱을 켜고 다시 하세요.") } }
        return try body(remote)
    }
    app.setTimeout(10)
    try app.send(Message(command: "begin", who: who, title: title, serial: options["--serial"], testFolder: options["--test-folder"]))
    func answer() throws -> Message {
        guard let reply = app.receive() else { throw Failure("앱이 답하지 않습니다.") }
        if let error = reply.error { throw Failure(error, code: reply.code ?? 1) }
        return reply
    }
    let granted = try answer()
    var remote = Remote(adb: Adb(serial: granted.serial!), root: granted.root!)
    remote.report = { transfer in
        guard !app.isClosed else { throw Failure("앱에서 전송을 취소했거나 연결이 끝났습니다.") }
        var transfer = transfer
        transfer.who = who
        try app.send(Message(command: "transfer", transfer: transfer))
    }
    if who != "명령" { // 터미널에서는 --overwrite와 --confirm이 확인을 대신한다.
        remote.approve = { title, detail, action, items in
            app.setTimeout(0)
            try app.send(Message(command: "approve", title: (isAI ? "AI가 " : "") + title, text: detail, action: action, items: items))
            _ = try answer()
        }
    }
    do {
        let result = try body(remote)
        let skipped = (result as? Remote.Copied)?.skipped_count ?? 0
        try? app.send(Message(command: "end", changed: changes, skipped: skipped > 0 ? skipped : nil))
        return result
    } catch {
        try? app.send(Message(command: "end", changed: changes, error: plain(error)))
        throw error
    }
}
