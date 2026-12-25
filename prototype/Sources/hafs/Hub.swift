import Foundation

/// 화면에 보이는 이름은 여기서만 읽는다. 바꾸려면 build.sh의 NAME을 고친다.
let appName = Bundle.main.infoDictionary?["CFBundleName"] as? String ?? "hafs"

struct Settings: Codable, Equatable {
    var autoConnect = true
    var openFinder = true
    var allowAI = true
    var sawTrashNotice = false
    var sawGuide = false // 한 번이라도 연결했으면 처음 연결 안내를 접어 둔다.

    private static let url = Session.support.appendingPathComponent("settings.json")
    static func load() -> Settings { (try? JSONDecoder.standard.decode(Settings.self, from: Data(contentsOf: url))) ?? Settings() }
    func save() { try? json.write(to: Self.url, options: .atomic) }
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

/// 앱의 화면과 `hafs status --json`이 함께 쓰는 지금 모습
struct Snapshot: Codable, Equatable {
    enum Phase: String, Codable { case waiting, unauthorized, connecting, connected, stalled, ejecting, ejected }
    var phase = Phase.waiting
    var serial: String?, device: String?, root: String?
    var problem: String?
    var total: UInt64?, available: UInt64?
    var progress = Progress()
    var unsent = 0        // 지난 연결에서 보내지 못해 맥에 남긴 파일
    var trash: [Trash.Batch] = []
    var approvals: [Approval] = []
    var activity: [Activity] = []
    var settings = Settings()

    var isOpen: Bool { phase == .connected || phase == .stalled || phase == .ejecting }
    var isBusy: Bool { progress.waiting > progress.failed }
}

/// 휴대폰 찾기, 연결과 꺼내기, 다른 프로세스와 나누는 일을 맡는다. 앱과 `hafs start`가 함께 쓴다.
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
    private var held: String? // 꺼냈거나 연결하지 못한 기기. 다시 꽂거나 단추를 누를 때까지 저절로 연결하지 않는다.
    private var deviceName: String?
    private var problem: String?
    private var unsent = 0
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

    func clearProblem() { lock.sync { problem = nil } }

    // MARK: 휴대폰 찾기

    func watchDevices() {
        Thread.detachNewThread { [self] in
            while true {
                do {
                    try Adb.ensureServer(adbPath: config.adbPath)
                    try Adb.track { found in
                        lock.sync { devices = found.filter { Adb.isWanted($0.serial, config.serial) } }
                        review()
                    }
                } catch {
                    lock.sync {
                        devices = []
                        if session == nil { problem = "\(error)" }
                    }
                    review()
                }
                sleep(3)
            }
        }
    }

    /// 기기나 설정이 바뀔 때마다, 끊긴 연결을 정리하고 새로 연결할 휴대폰을 고른다.
    private func review() {
        let (gone, next) = lock.sync { () -> (Session?, String?) in
            if let held, !devices.contains(where: { $0.serial == held }) { self.held = nil; ejected = false }
            let usable = devices.filter { $0.state == "device" }.map(\.serial)
            if let session { return (usable.contains(session.adb.serial) ? nil : session, nil) }
            return (nil, config.hasWindow && settings.autoConnect && !connecting ? usable.first { $0 != held } : nil)
        }
        gone?.disconnected()
        if let next { connect(next) }
    }

    // MARK: 연결과 꺼내기

    /// 단추를 눌러 연결한다. 꺼낸 기기도 다시 연결한다.
    func connect() {
        if let phone = lock.sync({ devices.first { $0.state == "device" }?.serial }) { connect(phone) }
    }

    private func connect(_ serial: String) {
        let free = lock.sync { () -> Bool in
            guard session == nil, !connecting else { return false }
            (connecting, ejected, problem, held) = (true, false, nil, nil)
            return true
        }
        guard free else { return }
        work.async { [self] in
            do {
                let adb = try Adb.checked(serial)
                try open(adb, root: config.testFolder.map { try openTestFolder($0, adb) } ?? Access.storage)
            } catch {
                log("연결하지 못함: \(error)")
                lock.sync { problem = "\(error)"; held = serial; connecting = false }
            }
            review()
        }
    }

    func open(_ adb: Adb, root: String) throws {
        let names = ((try? adb.shell("settings get global device_name; getprop ro.product.model")) ?? "").split(separator: "\n").map(String.init).filter { $0 != "null" }
        let name = names.first
        try Mounter.prepare()
        let session = try Session(adb: adb, root: root, title: names.first { $0.allSatisfy(\.isASCII) } ?? "Phone")
        // 화면은 hub 다음에 store를 잠근다. store를 쥔 채 불린 여기서 바로 hub를 잠그면 서로 기다리게 된다.
        session.store.onSaved = { [self] count in DispatchQueue.global().async { self.note("나", "\(count)개 넣기 완료") } }
        session.onTrash = { [self] in note("나", "\($0)개 삭제, 보관함에 넣음"); refreshTrash() }
        session.onEnd = { [self] in ended(session, $0, $1) }
        try session.start(mount: config.mount, hidden: config.hidden)
        lock.sync {
            (self.session, deviceName, connecting, trash) = (session, name, false, [])
            unsent = Unsent.files(adb.serial).count
            settings.sawGuide = true
            settings.save()
        }
        note("기기", "\(name ?? "휴대폰") 연결")
        log("연결했습니다. 휴대폰의 \(root) → \(Mounter.point)")
        refreshTrash()
        onConnect()
    }

    private func ended(_ session: Session, _ end: Session.End, _ message: String) {
        lock.sync {
            self.session = nil
            (ejecting, trash) = (false, [])
            ejected = end == .ejected
            if end != .disconnected { held = session.adb.serial } // 케이블을 뽑은 것이면 다시 꽂을 때 바로 연결한다.
            unsent = Unsent.files(session.adb.serial).count
            problem = switch end {
            case .ejected: nil
            case .disconnected: unsent > 0 ? "전송 중에 연결이 끊겼습니다." : nil
            case .frozen: "휴대폰이 응답하지 않아 볼륨을 꺼냈습니다. 케이블을 다시 꽂아 주세요."
            }
            if Mounter.isMounted() { problem = message }
        }
        note("기기", end == .ejected ? "꺼냄" : end == .frozen ? "응답이 없어 꺼냄" : "연결 끊김")
        onEnd(end)
        review()
    }

    /// 꺼냈거나 꺼낼 것이 없으면 true. `hafs start`는 뒷정리와 함께 끝나므로 결과는 그 전에 `answer`로 알린다.
    @discardableResult
    func eject(force: Bool, answer: (String) -> Void = { _ in }) -> Bool {
        guard let session = current else {
            if force { Mounter.forceUnmount() }
            answer("연결된 휴대폰이 없습니다.")
            return true
        }
        lock.sync { ejecting = true; problem = nil }
        let result = session.stop(force: force)
        answer(result.message)
        if !result.done { lock.sync { ejecting = false; problem = result.message } }
        session.finish(.ejected, result)
        return result.done
    }

    private var current: Session? { lock.sync { session } }

    // MARK: 전송과 보관함

    func retryFailed() { current?.store.retryFailed() }

    func cancelTransfers() {
        lock.sync { shared.values.filter { $0.transfer != nil }.forEach { $0.socket.abort() } }
        guard let session = current else { return }
        let folder = Unsent.newFolder(session.adb.serial)
        let count = session.store.cancel(movingTo: folder)
        if count > 0 { note("나", "전송 취소. \(count)개를 맥에 남김") }
        lock.sync { unsent = Unsent.files(session.adb.serial).count }
    }

    /// 지난 연결에서 보내지 못한 파일을 원래 자리로 다시 보낸다.
    func resendUnsent() {
        guard let session = current else { return }
        work.async { [self] in
            let id = "resend"
            let remote = Remote(adb: Adb(serial: session.adb.serial), root: session.root)
            var sent = 0, failure: Error?
            for (file, relative) in Unsent.files(session.adb.serial) where current === session {
                do {
                    try remote.resend(file, to: relative) { transfer in
                        self.lock.sync { self.resending = Transfer(id: id, name: transfer.name, state: .run, done: transfer.done, size: transfer.size) }
                    }
                    try FileManager.default.trashItem(at: file, resultingItemURL: nil)
                    sent += 1
                } catch { failure = error }
            }
            lock.sync {
                resending = nil
                unsent = Unsent.files(session.adb.serial).count
                if let failure { problem = "\(unsent)개를 보내지 못했습니다. \(failure)" }
            }
            if sent > 0 { note("나", "\(sent)개 이어서 보내기 완료") }
            session.store.reload()
        }
    }
    private var resending: Transfer?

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
            do { note("나", try body(session.store.trash)) } catch { lock.sync { problem = "\(error)" } }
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
            let text = current?.store.status() ?? "연결된 휴대폰이 없습니다."
            reply { $0.text = text; $0.state = snapshot() }
        case "stop": eject(force: message.force == true) { text in reply { $0.text = text } }
        case "resend":
            guard current != nil else { return reply { $0.error = "휴대폰이 연결되어 있지 않습니다." } }
            resendUnsent()
            reply { $0.text = "보내지 못한 파일을 다시 보냅니다." }
        case "cancel":
            cancelTransfers()
            reply { $0.text = "전송을 취소했습니다. 보내지 못한 파일은 맥에 남겼습니다: \(Unsent.folder.path)" }
        case "begin": share(message, socket, reply)
        default: reply { $0.error = "모르는 명령입니다. 앱과 hafs의 판이 다를 수 있습니다."; $0.code = 2 }
        }
    }

    /// 명령줄과 MCP는 이 연결의 기기와 폴더를 받아 직접 전송하고, 진행 상황과 결과를 여기에 알린다.
    private func share(_ begin: Message, _ socket: Socket, _ reply: ((inout Message) -> Void) -> Void) {
        let who = begin.who ?? "명령"
        guard who != "AI" || lock.sync({ settings.allowAI }) else { return reply { $0.error = "\(appName) 앱의 설정에서 AI 제어를 꺼 두었습니다." } }
        guard let session = current else { return reply { $0.error = "휴대폰이 연결되어 있지 않습니다. \(appName) 앱의 창에서 연결 상태를 확인하세요." } }
        guard begin.serial == nil || begin.serial == session.adb.serial, begin.testFolder == nil || "/sdcard/" + begin.testFolder! == session.root else {
            return reply { $0.error = "앱은 \(session.adb.serial)의 \(session.root)에 연결되어 있습니다. 다른 기기나 폴더를 쓰려면 앱에서 먼저 꺼내세요." }
        }
        let key = ObjectIdentifier(socket)
        lock.sync { shared[key] = (socket, nil) }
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
                result = message.error.map { "실패: \($0)" } ?? "완료"
                if message.changed == true { session.store.reload(); refreshTrash() }
            default: break
            }
        }
        note(who, "\(begin.title ?? "") \(result)")
    }

    // MARK: 지금 모습

    func snapshot() -> Snapshot {
        lock.sync {
            var now = Snapshot(problem: problem, unsent: unsent, trash: trash, approvals: approvals.map(\.approval), activity: activity, settings: settings)
            if let session {
                now.phase = ejecting ? .ejecting : session.isStalled ? .stalled : .connected
                (now.serial, now.device, now.root) = (session.adb.serial, deviceName, session.root)
                (now.total, now.available) = (session.store.knownSpace?.total, session.store.knownSpace?.available)
                now.progress = session.store.progress
                let others = shared.values.compactMap(\.transfer) + [resending].compactMap { $0 }
                if !others.isEmpty {
                    now.progress.items = others + now.progress.items
                    if now.progress.waiting == 0 { now.progress.fraction = Double(others.reduce(0) { $0 + $1.done }) / Double(max(1, others.reduce(0) { $0 + $1.size })) }
                    now.progress.waiting += others.count
                }
            } else {
                now.device = deviceName
                now.phase = connecting ? .connecting : devices.contains { $0.state == "unauthorized" } ? .unauthorized : ejected ? .ejected : .waiting
            }
            return now
        }
    }
}

/// 명령줄과 MCP가 휴대폰을 쓰는 길. 앱이 켜져 있으면 앱의 연결을 함께 쓰고, 아니면 직접 연결한다.
func withRemote<T: Encodable>(_ who: String, _ title: String, _ options: Options, changes: Bool = false, _ body: (Remote) throws -> T) throws -> T {
    let isAI = who == "AI"
    guard let app = Control.connect() else {
        guard !isAI || Settings.load().allowAI else { throw Failure("\(appName) 앱의 설정에서 AI 제어를 꺼 두었습니다.") }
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
        guard !app.isClosed else { throw Failure("앱에서 전송을 취소했습니다.") }
        var transfer = transfer
        transfer.who = who
        try app.send(Message(command: "transfer", transfer: transfer))
    }
    if isAI {
        remote.approve = { title, detail, action, items in
            app.setTimeout(0)
            try app.send(Message(command: "approve", title: title, text: detail, action: action, items: items))
            _ = try answer()
        }
    }
    do {
        let result = try body(remote)
        try? app.send(Message(command: "end", changed: changes))
        return result
    } catch {
        try? app.send(Message(command: "end", changed: changes, error: "\(error)"))
        throw error
    }
}
