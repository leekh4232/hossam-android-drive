import Foundation

enum NFSStatus: UInt32, Error {
    case ok = 0, perm = 1, noent = 2, io = 5, acces = 13, exist = 17, notdir = 20, isdir = 21, inval = 22
    case nospc = 28, nametoolong = 63, notempty = 66, stale = 70, badhandle = 10001, notsupp = 10004, jukebox = 10008
}

extension NFSStatus: CustomStringConvertible {
    var description: String {
        switch self {
        case .noent: "없는 경로"
        case .nospc: "맥의 저장 공간 부족"
        case .nametoolong: "너무 긴 경로"
        case .jukebox: "응답이 늦음"
        default: "파일 오류(\(rawValue))"
        }
    }
}

/// 기기에 아직 저장되지 않은 내용
final class Staged {
    let file: LocalFile
    var version = 0          // 쓸 때마다 늘어난다. 보내는 중에 바뀌었는지 알아낸다.
    var dirty = true
    var committed = false    // 맥이 「다 썼다」(COMMIT)고 알렸는지
    var lastWrite = Date()
    var uploading = false
    var sent: UInt64 = 0
    var attempts = 0
    var failure: String?

    init(_ file: LocalFile) { self.file = file }
}

/// 볼륨으로 잇달아 만든 폴더의 묶음. Finder가 폴더 하나를 복사할 때 만드는 것들이다.
/// 거절된 복사를 Finder가 치우는 것인지, 사용자가 지우는 것인지 가리는 데만 쓴다. 가릴 수 없으면 사용자가 지운 것으로 본다.
final class CopyRun {
    private var lastChange = Date()
    private var refusedAt: Date?
    private var reused = false // 쉬었다가 다시 쓴 묶음은 사용자가 쓰는 폴더일 수 있다.

    /// 사람이 새 폴더를 만들고 그 안에 복사를 시작하는 사이보다 짧게 둔다.
    var continues: Bool { lastChange.timeIntervalSinceNow > -2 }
    /// Finder는 거절 알림을 닫은 뒤에야 폴더를 치운다. 그때까지 얼마나 걸릴지 모르므로 다시 쓴 묶음에만 기한을 둔다.
    var wasRefused: Bool { refusedAt.map { !reused || $0.timeIntervalSinceNow > -30 } ?? false }
    func changed() {
        if !continues { reused = true }
        lastChange = Date()
    }
    func refuse() { if continues { refusedAt = Date() } }
}

final class Node {
    let id: UInt64
    var name: String         // 기기에 있는 그대로의 이름
    var parent: Node!        // 지울 때 children을 비워 서로 붙잡지 않게 한다.
    let isDirectory: Bool
    var size: UInt64 = 0
    var mtime = Date()
    var onPhone = false
    var localOnly = false    // .DS_Store와 ._ 파일. 맥에만 두고 보내지 않는다.
    var removed = false
    var deletedName: String? // 열린 채 지워서 macOS가 .nfs. 이름을 붙였으면, 원래 이름
    var staged: Staged?
    var download: Download?
    // 폴더일 때
    var children: [Data: Node]?
    var folded: [String: Node] = [:]
    var loadedAt = Date.distantPast
    var lifetime: TimeInterval = 5
    var changes = 0
    var changedAt = Date.distantPast // 맥 쪽에서 마지막으로 바꾼 때
    var copyRun: CopyRun?            // 볼륨으로 만든 폴더일 때만 있다.

    init(id: UInt64, name: String, parent: Node?, isDirectory: Bool) {
        self.id = id; self.name = name; self.parent = parent; self.isDirectory = isDirectory
    }

    /// Swift 문자열은 자모가 합쳐진 이름과 나뉜 이름을 같다고 보므로, 원래 이름은 바이트로 구분한다.
    static func key(_ name: String) -> Data { Data(name.utf8) }

    func add(_ child: Node) {
        child.parent = self
        children?[Node.key(child.name)] = child
        folded[child.name.lowercased()] = child
        touch()
    }

    func drop(_ child: Node) {
        children?[Node.key(child.name)] = nil
        if folded[child.name.lowercased()] === child { folded[child.name.lowercased()] = nil }
        touch()
    }

    /// 자모 분리나 대소문자만 다른 이름은 같은 파일로 본다. 안드로이드 공유 저장소도 대소문자를 구분하지 않는다.
    func child(_ name: String) -> Node? { children?[Node.key(name)] ?? folded[name.lowercased()] }

    /// 폴더 시각이 바뀌어야 맥이 목록을 다시 읽는다.
    func touch() {
        changes += 1
        changedAt = Date()
        mtime = max(Date(), mtime.addingTimeInterval(0.001))
    }
}

extension Date {
    var phoneTime: UInt32 { UInt32(clamping: Int64(timeIntervalSince1970)) }
}

/// 기기에서 받는 파일. 앞부분이 도착하는 대로 읽을 수 있다.
final class Download {
    private let condition = NSCondition()
    private var received: UInt64 = 0
    private var ended = false
    private var error: Error?
    private var lastUsed = Date()
    let file: LocalFile

    init(file: LocalFile) { self.file = file }

    func run(adb: Adb, path: String) {
        do {
            try adb.receive(path) { data in
                try file.write(data, offset: received)
                try condition.sync {
                    received += UInt64(data.count)
                    condition.broadcast()
                    // 미리보기만 하고 닫은 큰 파일을 끝까지 받지 않는다.
                    if lastUsed.timeIntervalSinceNow < -45 { throw Failure("읽는 프로그램이 없어 받기를 멈춤") }
                }
            }
        } catch { condition.sync { self.error = error } }
        condition.sync { ended = true; condition.broadcast() }
    }

    var failed: Bool { condition.sync { error != nil } }
    var idle: Bool { condition.sync { lastUsed.timeIntervalSinceNow < -120 } }

    /// `end`까지 받기를 기다린다. 제한 시간 안에 오지 않으면 맥에 잠시 뒤 다시 오라고 한다.
    func wait(until end: UInt64) throws {
        let deadline = Date().addingTimeInterval(Jobs.patience)
        try condition.sync {
            lastUsed = Date()
            while received < end && !ended {
                if !condition.wait(until: deadline) { throw NFSStatus.jukebox }
            }
            if error != nil { throw NFSStatus.io }
        }
    }
}

/// 기기 폴더의 모습을 기억하고, 읽기와 쓰기를 adb 작업으로 바꾼다.
/// 잠금 순서: `phoneLock`(기기를 바꾸는 작업) 다음에 `lock`(기억한 내용). `lock`을 쥔 채 기기와 통신하지 않는다.
final class Store {
    static let ownPrefix = ".hafs-"
    let adb: Adb
    let root: String
    let session: URL
    let rootNode: Node
    private let lock = NSRecursiveLock()
    private let phoneLock = SharedLock()
    private let jobs = Jobs()
    private let uploads = OperationQueue()
    private let downloads = OperationQueue()
    let parts: PartList
    let trash: Trash
    private let flusher: Flusher
    private var nodes: [UInt64: Node] = [:]
    private var nextID: UInt64 = 10
    private var offline = false
    private var draining = false
    private(set) var sentBytes: UInt64 = 0 // 늘어나는지만 본다. 기기가 살아 있다는 표시다.
    // 전송 화면에 보이는 묶음. 보낼 것이 없다가 새로 생기면 처음부터 다시 센다.
    private var idle = true
    private var batchCount = 0
    private var batchBytes: UInt64 = 0
    private var recent: [Transfer] = []
    /// 묶음을 모두 저장했을 때 파일 수와 함께 부른다.
    var onSaved: (Int) -> Void = { _ in }
    /// 숨은 이름이라 만들지 않았을 때 그 이름과 함께 부른다.
    var onRefused: (String) -> Void = { _ in }

    init(adb: Adb, root: String, session: URL, parts: PartList) {
        self.adb = adb; self.root = root; self.session = session; self.parts = parts
        trash = Trash(adb: adb, root: root)
        flusher = Flusher(adb: adb)
        rootNode = Node(id: 3, name: "", parent: nil, isDirectory: true)
        rootNode.onPhone = true
        nodes[rootNode.id] = rootNode
        uploads.maxConcurrentOperationCount = 8 // 작은 파일이 많을 때 한 개씩 보내면 확인을 기다리는 시간이 대부분이다.
        downloads.maxConcurrentOperationCount = 3
    }

    // MARK: 이름과 경로

    static func isJunk(_ name: String) -> Bool {
        name == ".DS_Store" || name.hasPrefix("._") || name == ".apdisk"
    }

    /// 사용자가 넣지 않아도 macOS가 볼륨마다 스스로 만들어 보는 이름
    private static let systemNames: Set = [".Trashes", ".fseventsd", ".Spotlight-V100", ".TemporaryItems", ".DocumentRevisions-V100"]

    private func path(_ node: Node) -> String {
        node === rootNode ? root : path(node.parent) + "/" + node.name
    }

    /// 안드로이드 공유 저장소가 거절하는 문자. 복사가 된 것처럼 보인 뒤 실패하지 않게 처음부터 막는다.
    private static func refused(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || scalar.value == 0x7f || "\"*/:<>?\\|".unicodeScalars.contains(scalar)
    }

    static func validName(_ name: String) throws -> String {
        let name = name.precomposedStringWithCanonicalMapping
        guard !name.isEmpty, name != ".", name != ".." else { throw NFSStatus.inval }
        guard !name.unicodeScalars.contains(where: Self.refused) else {
            hafs.log("기기가 받지 않는 문자(\" * : < > ? \\ | 와 줄바꿈 등)가 이름에 있어 거절함: \(name.debugDescription)")
            throw NFSStatus.inval
        }
        guard name.utf8.count <= 255 else { throw NFSStatus.nametoolong }
        return name
    }

    /// 새로 만들 이름을 확인한다. 받지 않는 문자나 길이로 거절하면 Finder가 만들다 만 폴더를 치우므로 그 묶음에 적어 둔다.
    private func newName(_ name: String, in dir: Node) throws -> String {
        do { return try Self.validName(name) } catch {
            lock.sync { dir.copyRun?.refuse() }
            throw error
        }
    }

    private func checkAccess(_ dir: Node, _ name: String) throws {
        let path = lock.sync { self.path(dir) + "/" + name }
        guard Access.allows(path) else {
            hafs.log("시스템 파일이나 앱 내부 파일의 이름이라 거절함: \(path)")
            if !Self.systemNames.contains(name) {
                lock.sync { dir.copyRun?.refuse() }
                onRefused(name)
            }
            // 만들지 않고 성공으로 답하면, Finder의 「옮기기」가 하나뿐인 원본을 지운다. acces면 Finder가 관리자 암호를 묻는다.
            throw NFSStatus.inval
        }
    }

    private func makeNode(_ name: String, in parent: Node, isDirectory: Bool) -> Node {
        let node = Node(id: nextID, name: name, parent: parent, isDirectory: isDirectory)
        nextID += 1
        nodes[node.id] = node
        parent.add(node)
        return node
    }

    private func forget(_ node: Node) {
        node.parent.drop(node)
        func erase(_ node: Node) {
            node.removed = true; node.staged = nil; node.download = nil
            nodes[node.id] = nil
            node.children?.values.forEach(erase)
            node.children = nil; node.folded = [:]
        }
        erase(node)
    }

    func node(_ id: UInt64) throws -> Node {
        try lock.sync {
            if offline { throw NFSStatus.io }
            guard let node = nodes[id] else { throw NFSStatus.stale }
            return node
        }
    }

    /// 기기 쪽 오류를 맥이 아는 오류로 바꾸고 까닭을 남긴다.
    @discardableResult
    private func phone<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch let status as NFSStatus { throw status } catch {
            hafs.log("오류: \(error)")
            throw NFSStatus.io
        }
    }

    // MARK: 폴더

    private func load(_ dir: Node) throws {
        guard dir.isDirectory else { throw NFSStatus.notdir }
        let known = try lock.sync { () -> Bool in
            if dir.removed { throw NFSStatus.stale }
            return dir.children != nil
        }
        guard known else { return try fetch(dir) }
        let fresh = lock.sync { () -> Bool in
            let age = -dir.loadedAt.timeIntervalSinceNow
            // 우리가 바꾸는 중인 폴더는 새 목록이 도착할 때마다 이미 옛것이라, 파일마다 목록을 기다리게 된다. 잠시 미룬다.
            return age < dir.lifetime || (age < 30 && dir.changedAt.timeIntervalSinceNow > -3)
        }
        if fresh { return }
        // 새 목록이 늦으면 아는 목록으로 답하고, 다음 요청들도 잠시 기다리지 않게 한다.
        do { try fetch(dir, patience: 1) } catch NFSStatus.jukebox { lock.sync { dir.loadedAt = Date() } }
    }

    private func fetch(_ dir: Node, patience: TimeInterval = Jobs.patience) throws {
        try jobs.run("list \(dir.id)", patience: patience) { [self] in
            for attempt in 1...3 {
                let (path, changes) = lock.sync { (self.path(dir), dir.changes) }
                let start = Date()
                let entries = try phone { try adb.visible(path) }
                let merged = lock.sync { () -> Bool in
                    // 목록을 받는 사이 이 폴더를 바꿨으면 오래된 목록으로 덮지 않는다.
                    guard dir.changes == changes || (attempt == 3 && dir.children == nil) else { return false }
                    merge(entries, into: dir)
                    dir.loadedAt = Date()
                    dir.lifetime = max(5, -start.timeIntervalSinceNow * 10)
                    return true
                }
                if merged { return }
            }
        }
    }

    private func merge(_ entries: [Adb.Entry], into dir: Node) {
        if dir.children == nil { dir.children = [:] }
        var seen = Set<Data>()
        for entry in entries {
            let key = Node.key(entry.name)
            seen.insert(key)
            var node = dir.children?[key]
            if let old = node, old.isDirectory != entry.isDirectory { forget(old); node = nil }
            let found = node ?? makeNode(entry.name, in: dir, isDirectory: entry.isDirectory)
            // 보내기 전인 파일과 같은 이름이 기기에 새로 생겼으면 남의 파일로 보고, 보낼 때 덮어쓰지 않는다.
            if found.staged == nil { found.onPhone = true }
            let time = Date(timeIntervalSince1970: TimeInterval(entry.mtime))
            if entry.isDirectory {
                if node == nil { found.mtime = time }
            } else if found.staged == nil {
                if found.size != entry.size || found.mtime != time { found.download = nil }
                found.size = entry.size
                found.mtime = time
            }
        }
        for (key, node) in dir.children ?? [:] where !seen.contains(key) && node.deletedName == nil {
            if node.staged != nil { node.onPhone = false } else { forget(node) }
        }
    }

    func lookup(_ dir: Node, _ name: String) throws -> Node {
        if name == "." { return dir }
        if name == ".." { return dir === rootNode ? dir : dir.parent }
        try load(dir)
        return try lock.sync {
            guard let node = dir.child(name) else { throw NFSStatus.noent }
            return node
        }
    }

    /// 번호는 늘기만 하므로, 읽는 도중 파일이 생기거나 없어져도 빠지거나 겹치지 않는다.
    /// 맥 전용 파일은 이름으로 찾을 때만 보인다. macOS가 원본과 함께 ._ 파일을 지워서, 목록에 있으면 폴더 삭제가 오류로 끝난다.
    func entries(_ dir: Node, after id: UInt64) throws -> [Node] {
        try load(dir)
        return lock.sync { (dir.children ?? [:]).values.filter { $0.id > id && !$0.localOnly && $0.deletedName == nil }.sorted { $0.id < $1.id } }
    }

    struct Attributes { let id: UInt64, isDirectory: Bool, size: UInt64, mtime: Date }

    func attributes(_ node: Node) -> Attributes {
        lock.sync { Attributes(id: node.id, isDirectory: node.isDirectory, size: node.staged?.file.size ?? node.size, mtime: node.mtime) }
    }

    func displayName(_ node: Node) -> String { lock.sync { node.name.precomposedStringWithCanonicalMapping } }

    /// 열어 둔 폴더에 기기가 새로 만든 파일이 있는지 본다.
    func refresh(_ node: Node) throws {
        if node.isDirectory && lock.sync({ node.children != nil }) { try load(node) }
    }

    // MARK: 읽기

    func read(_ node: Node, offset: UInt64, count: Int) throws -> Data {
        guard !node.isDirectory else { throw NFSStatus.isdir }
        if let staged = lock.sync({ node.staged }) { return try staged.file.read(offset: offset, count: count) }
        let size = lock.sync { node.size }
        guard offset < size else { return Data() }
        let download = try startDownload(node)
        try download.wait(until: min(offset + UInt64(count), size))
        return try download.file.read(offset: offset, count: count)
    }

    private func startDownload(_ node: Node) throws -> Download {
        try lock.sync {
            if let download = node.download, !download.failed { return download }
            guard node.onPhone else { throw NFSStatus.io }
            let free = try FileManager.default.attributesOfFileSystem(forPath: session.path)[.systemFreeSize] as? UInt64 ?? 0
            guard free > node.size + 1_000_000_000 else { hafs.log("맥의 남은 공간이 모자라 받지 않음: \(node.name)"); throw NFSStatus.io }
            let download = Download(file: try LocalFile(in: session))
            let path = self.path(node)
            node.download = download
            downloads.addOperation { [adb] in download.run(adb: adb, path: path) }
            return download
        }
    }

    // MARK: 쓰기

    private func stage(_ node: Node) throws -> Staged {
        if let staged = lock.sync({ node.staged }) { return staged }
        // 일부만 고치는 쓰기는 원래 내용을 먼저 받아 온다.
        let download = try startDownload(node)
        try download.wait(until: .max)
        return try jobs.run("stage \(node.id)") { [self] in
            let staged = Staged(try LocalFile(in: session))
            staged.dirty = false
            try staged.file.copyContents(from: download.file)
            return lock.sync {
                if let other = node.staged { return other }
                node.staged = staged
                return staged
            }
        }
    }

    private func edit(_ node: Node, _ body: (Staged) throws -> Void) throws {
        while true {
            let staged = try stage(node)
            let done = try lock.sync { () -> Bool in
                if node.removed { throw NFSStatus.stale }
                // 준비하는 사이 전송이 끝나 보관 파일이 치워졌으면 다시 준비한다.
                guard node.staged === staged else { return false }
                try body(staged)
                staged.version += 1
                staged.dirty = true; staged.committed = false; staged.lastWrite = Date()
                staged.attempts = 0; staged.failure = nil
                node.mtime = Date()
                node.download = nil
                if !node.localOnly { node.parent.copyRun?.changed() } // .DS_Store는 사용자가 만든 폴더에도 Finder가 아무 때나 쓴다.
                return true
            }
            if done { return }
        }
    }

    func write(_ node: Node, offset: UInt64, data: Data, stable: Bool) throws {
        guard !node.isDirectory else { throw NFSStatus.isdir }
        try edit(node) { try $0.file.write(data, offset: offset) }
        if stable { commit(node) }
    }

    func setSize(_ node: Node, _ size: UInt64) throws {
        guard !node.isDirectory else { throw NFSStatus.isdir }
        guard attributes(node).size != size else { return }
        if size == 0 { // 모두 지우고 새로 쓸 파일은 원래 내용을 받지 않는다.
            let empty = Staged(try LocalFile(in: session))
            lock.sync { if node.staged == nil { node.staged = empty } }
        }
        try edit(node) { try $0.file.truncate(size) }
    }

    /// 아직 보내기 전이면 전송에 실어 보내고, 이미 저장됐으면 기기의 시각만 고친다.
    func setTime(_ node: Node, _ time: Date) throws {
        guard !node.isDirectory else { return }
        let path: String? = lock.sync {
            node.mtime = time
            return node.staged?.dirty != true && node.onPhone ? self.path(node) : nil
        }
        guard let path else { return }
        try jobs.run("time \(node.id) \(time)") { [self] in touch(path, time) }
    }

    private func touch(_ path: String, _ time: Date) {
        do { try adb.shell("touch -c -m -d @\(time.phoneTime) -- \"$1\"", [path]) } catch { hafs.log("수정 시각을 바꾸지 못함: \(error)") }
    }

    /// 여기서는 맥의 임시 보관까지만 끝난다. 기기 저장은 뒤이어 하고 따로 알린다.
    func commit(_ node: Node) {
        lock.sync { node.staged?.committed = true }
    }

    func create(_ dir: Node, _ name: String, exclusive: Bool) throws -> Node {
        let name = try newName(name, in: dir)
        if !Self.isJunk(name) { try checkAccess(dir, name) }
        try load(dir)
        let file = try LocalFile(in: session)
        return try lock.sync {
            if dir.removed { throw NFSStatus.stale }
            if let node = dir.child(name) {
                if node.isDirectory { throw NFSStatus.isdir }
                if exclusive { throw NFSStatus.exist }
                return node
            }
            let node = makeNode(name, in: dir, isDirectory: false)
            node.localOnly = Self.isJunk(name)
            node.staged = Staged(file)
            return node
        }
    }

    // MARK: 기기를 바꾸는 작업

    func mkdir(_ dir: Node, _ name: String) throws -> Node {
        let name = try newName(name, in: dir)
        try checkAccess(dir, name)
        try load(dir)
        return try jobs.run("mkdir \(dir.id) \(name)") { [self] in
            try phoneLock.sync {
                let (path, run) = try lock.sync { () -> (String, CopyRun) in
                    if dir.child(name) != nil { throw NFSStatus.exist }
                    let run = dir.copyRun.flatMap { $0.continues ? $0 : nil } ?? CopyRun()
                    return (self.path(dir) + "/" + name, run)
                }
                try phone { try adb.shell("mkdir -- \"$1\"", [path]) }
                return lock.sync {
                    let node = makeNode(name, in: dir, isDirectory: true)
                    node.onPhone = true
                    node.children = [:]
                    node.loadedAt = Date()
                    node.copyRun = run
                    run.changed()
                    return node
                }
            }
        }
    }

    func remove(_ dir: Node, _ name: String, directory: Bool) throws {
        try jobs.run("remove \(dir.id) \(name)") { [self] in
            let node = try lookup(dir, name)
            guard node.isDirectory == directory else { throw directory ? NFSStatus.notdir : NFSStatus.isdir }
            // macOS는 파일마다 ._ 파일을 만들었다 지운다. 보낼 일이 없는 파일이므로 기기 작업이 끝나기를 기다리지 않는다.
            let local = lock.sync { () -> Bool in
                if node.localOnly { forget(node) }
                return node.localOnly
            }
            if local { return }
            if directory { try load(node) }
            try phoneLock.sync {
                let path = try lock.sync { () -> String? in
                    if directory, node.children?.values.contains(where: { !$0.localOnly }) == true { throw NFSStatus.notempty }
                    return node.onPhone ? self.path(node) : nil
                }
                if let path {
                    let (original, leftover) = lock.sync { (node.deletedName.map { self.path(node.parent) + "/" + $0 }, node.copyRun?.wasRefused == true) }
                    try phone { try directory ? trash.takeEmptied(path, leftover: leftover) : trash.take(path, original: original) }
                }
                lock.sync { forget(node) }
            }
        }
    }

    func rename(_ from: Node, _ oldName: String, _ to: Node, _ newName: String) throws {
        let newName = try Self.validName(newName)
        try jobs.run("rename \(from.id) \(oldName) \(to.id) \(newName)") { [self] in
            let node = try lookup(from, oldName)
            let deleting = newName.hasPrefix(Access.openDeleted) && !node.isDirectory && !node.localOnly
            if !deleting && !Self.isJunk(newName) { try checkAccess(to, newName) }
            try load(to)
            var target = lock.sync { to.child(newName) }
            if target === node { target = nil } // 대소문자나 자모 조합만 바꾸는 경우
            if let target {
                guard target.isDirectory == node.isDirectory else { throw NFSStatus.exist }
                if target.isDirectory { try load(target) }
            }
            try phoneLock.sync {
                let (source, destination, emptyFolder) = try lock.sync { () -> (String?, String, String?) in
                    if node.onPhone && Self.isJunk(newName) { throw NFSStatus.acces }
                    if target?.children?.isEmpty == false { throw NFSStatus.notempty }
                    return (node.onPhone ? path(node) : nil, path(to) + "/" + newName, target?.isDirectory == true ? path(target!) : nil)
                }
                if let source {
                    try phone {
                        // 숨은 항목이 든 폴더는 비어 보여도 대신하지 않는다.
                        if let emptyFolder { do { try adb.shell("rmdir -- \"$1\"", [emptyFolder]) } catch { throw NFSStatus.notempty } }
                        if node.isDirectory && target == nil && lock.sync({ to.child(newName) === node }) {
                            // 대소문자만 바꾸는 폴더는 목적지가 자기 자신이라 다른 이름을 거친다.
                            try adb.shell(#"mv -- "$1" "$2" && { mv -- "$2" "$3" || { mv -- "$2" "$1"; false; }; }"#, [source, "\(source).hafs-\(randomHex(4))", destination])
                        } else {
                            try adb.move(source, to: destination, replacing: !node.isDirectory && lock.sync { to.child(newName) != nil })
                        }
                    }
                }
                lock.sync {
                    // 아직 보내지 않은 파일이 기기의 파일을 대신하면, 보낸 뒤 이름을 바꿀 때 덮어쓴다.
                    let replaced = target?.onPhone == true
                    if let target { forget(target) }
                    node.parent.drop(node)
                    node.deletedName = deleting ? node.deletedName ?? node.name : nil
                    node.name = newName
                    node.onPhone = node.onPhone || (replaced && source == nil)
                    node.localOnly = Self.isJunk(newName)
                    node.copyRun = nil // 이름을 바꾸거나 옮긴 폴더는 사용자의 것으로 본다.
                    to.add(node)
                }
            }
        }
    }

    // MARK: 기기로 보내기

    /// 0.5초마다 불린다. 다 쓴 파일을 찾아 보내기 줄에 세운다.
    func tick() {
        lock.sync {
            guard !offline else { return }
            var waiting = false
            defer {
                if waiting && idle { (batchCount, batchBytes, recent) = (0, 0, []) }
                if !waiting && !idle && batchCount > 0 { onSaved(batchCount) }
                idle = !waiting
            }
            for node in nodes.values {
                if let download = node.download, download.idle { node.download = nil }
                guard let staged = node.staged, !node.localOnly else { continue }
                if staged.dirty { waiting = true }
                guard !staged.uploading, staged.failure == nil else { continue }
                let quiet = -staged.lastWrite.timeIntervalSinceNow
                if !staged.dirty {
                    if quiet > 60 { node.staged = nil }
                } else if draining || (staged.committed && quiet > 1.5) || quiet > (staged.file.size == 0 ? 4 : 20) { // 빈 파일에는 COMMIT이 오지 않는다.
                    staged.uploading = true
                    uploads.addOperation { self.upload(node, staged) }
                }
            }
        }
    }

    private func upload(_ node: Node, _ staged: Staged) {
        struct Changed: Error {}
        let (version, folder, name, mtime) = lock.sync { (staged.version, path(node.parent), node.name, node.mtime) }
        let size = staged.file.size
        let part = "\(folder)/\(Self.ownPrefix)\(randomHex(8)).part"
        func check() throws {
            try lock.sync {
                if node.removed || node.localOnly || node.staged !== staged || staged.version != version || path(node.parent) != folder { throw Changed() }
            }
        }
        do {
            try check()
            hafs.log("보내는 중: \(name) (\(sizeText(size)))")
            parts.add(part)
            try adb.send(size: size, to: part, mtime: mtime.phoneTime, read: staged.file.read) { sent in
                lock.sync { staged.sent = sent; sentBytes += 1 }
                try check()
            }
            let final = try phoneLock.shared {
                try check()
                let (final, replacing) = lock.sync { (path(node), node.onPhone) }
                try adb.move(part, to: final, replacing: replacing, size: size)
                lock.sync { node.onPhone = true; node.parent.changes += 1; node.parent.changedAt = Date() } // 이름을 바꾸기 전에 읽은 목록을 버리게 한다.
                return final
            }
            parts.remove(part)
            let latest = lock.sync { node.mtime }
            if latest != mtime { touch(final, latest) } // 보내는 동안 맥이 시각만 고친 경우
            try flusher.flush()
            guard try adb.stat(final)?.size == size else { throw Failure("저장한 뒤 다시 확인하지 못함") }
            lock.sync {
                staged.uploading = false
                guard staged.version == version, node.staged === staged else { return }
                node.size = size
                node.mtime = Date(timeIntervalSince1970: latest.timeIntervalSince1970.rounded(.down))
                node.staged = nil
                batchCount += 1
                batchBytes += size
                recent.insert(Transfer(id: "\(node.id)", name: name, state: .done, done: size, size: size), at: 0)
                if recent.count > Self.shown { recent.removeLast() }
                hafs.log("기기 저장 완료: \(final) (\(sizeText(size)))")
            }
        } catch {
            // 보내는 사이 폴더 이름이 바뀌었으면 임시 파일도 새 폴더에 있다.
            let moved = lock.sync { node.removed ? folder : path(node.parent) } + part.dropFirst(folder.count)
            if (try? adb.shell("rm -f -- \"$1\" \"$2\"", [part, moved])) != nil { parts.remove(part) }
            lock.sync {
                staged.uploading = false
                staged.sent = 0
                if error is Changed || node.removed || node.staged !== staged { return }
                staged.attempts += 1
                hafs.log("보내기 실패(\(staged.attempts)번째): \(name): \(error)")
                if staged.attempts >= 3 { staged.failure = "\(error)" }
            }
        }
    }

    // MARK: 상태와 마무리

    private static let shown = 50 // 화면에 보일 줄의 수
    private var unsent: [Node] { nodes.values.filter { $0.staged?.dirty == true && !$0.localOnly }.sorted { $0.id < $1.id } }

    /// 화면에 보일 전송. 파일이 아주 많아도 앞부분만 보내고 수는 따로 센다.
    var progress: Progress {
        lock.sync {
            let waiting = unsent
            var total = batchBytes, done = batchBytes
            let items = waiting.map { node -> Transfer in
                let staged = node.staged!, size = staged.file.size
                total += size
                done += staged.sent
                return Transfer(id: "\(node.id)", name: node.name, state: staged.failure != nil ? .fail : staged.uploading ? .run : .wait, done: staged.sent, size: size, note: staged.failure)
            }
            let order: [Transfer.State] = [.fail, .run, .wait]
            let first = order.flatMap { state in items.filter { $0.state == state } }.prefix(Self.shown)
            return Progress(items: first + recent, waiting: items.count, failed: items.count { $0.state == .fail }, finished: batchCount,
                            fraction: total == 0 ? (items.isEmpty ? 1 : 0) : Double(done) / Double(total))
        }
    }

    func retryFailed() {
        lock.sync { unsent.forEach { $0.staged!.failure = nil; $0.staged!.attempts = 0 } }
    }

    /// 전송을 취소한다. Finder에서 「옮기기」를 한 파일은 맥에 원본이 없으므로 버리지 않고 `folder`에 남긴다.
    func cancel(movingTo folder: URL) -> Int {
        lock.sync {
            let count = rescue(to: folder)
            for node in unsent where node.staged!.file.isKept {
                if node.onPhone { node.staged = nil; node.download = nil } else { forget(node) }
                node.parent.loadedAt = .distantPast
            }
            return count
        }
    }

    /// 볼륨을 거치지 않고 기기를 바꾼 뒤, 아는 목록을 다시 읽게 한다.
    func reload() {
        lock.sync {
            for node in nodes.values where node.isDirectory { node.loadedAt = .distantPast; node.changes += 1; node.changedAt = .distantPast }
        }
    }

    /// 볼륨을 꺼낸 뒤 남은 전송을 마저 한다. 더 할 것이 없으면 true
    func drain() -> Bool {
        lock.sync {
            draining = true
            return offline || unsent.allSatisfy { $0.staged?.failure != nil }
        }
    }

    func goOffline() {
        lock.sync { offline = true }
        adb.goOffline()
    }

    /// 보내지 못한 파일을 맥의 따로 정한 폴더에 남긴다.
    func rescue(to folder: URL) -> Int {
        lock.sync {
            unsent.filter { node in
                let relative = String(path(node).dropFirst(root.count + 1))
                do { try node.staged!.file.moveOut(to: folder.appendingPathComponent(relative)); return true } catch {
                    hafs.log("옮기지 못함: \(relative): \(error)")
                    return false
                }
            }.count
        }
    }

    // MARK: 남은 용량

    struct Space { let total: UInt64, available: UInt64 }
    private var space: (at: Date, value: Space)?
    var knownSpace: Space? { lock.sync { space?.value } }

    func freeSpace() throws -> Space {
        guard let known = lock.sync({ space }) else { return try readSpace() }
        if known.at.timeIntervalSinceNow > -10 { return known.value }
        do { return try readSpace(patience: 1) } catch NFSStatus.jukebox {
            lock.sync { space = (Date(), known.value) } // 기기가 늦으면 아는 값으로 답한다.
            return known.value
        }
    }

    private func readSpace(patience: TimeInterval = Jobs.patience) throws -> Space {
        try jobs.run("space", patience: patience) { [self] in
            let text = try phone { try adb.shell("stat -f -c '%S %b %a' -- \"$1\"", [root]) }
            let numbers = text.split(whereSeparator: \.isWhitespace).compactMap { UInt64($0) }
            guard numbers.count == 3 else { hafs.log("남은 용량을 읽지 못함: \(text)"); throw NFSStatus.io }
            let value = Space(total: numbers[0] * numbers[1], available: numbers[0] * numbers[2])
            lock.sync { space = (Date(), value) }
            return value
        }
    }
}

/// 전송끼리는 함께 쥐고(`shared`), 이름 바꾸기와 지우기는 혼자 쥔다(`sync`).
final class SharedLock {
    private let lock = UnsafeMutablePointer<pthread_rwlock_t>.allocate(capacity: 1)
    init() { pthread_rwlock_init(lock, nil) }
    deinit { pthread_rwlock_destroy(lock); lock.deallocate() }

    func sync<T>(_ body: () throws -> T) rethrows -> T {
        pthread_rwlock_wrlock(lock); defer { pthread_rwlock_unlock(lock) }
        return try body()
    }
    func shared<T>(_ body: () throws -> T) rethrows -> T {
        pthread_rwlock_rdlock(lock); defer { pthread_rwlock_unlock(lock) }
        return try body()
    }
}

/// 화면의 전송 한 줄
struct Transfer: Codable, Equatable, Identifiable {
    enum State: String, Codable { case wait, run, done, fail }
    /// 여러 파일을 한꺼번에 넣을 때 이 파일을 뺀 나머지. done과 size는 묶음 전체의 크기
    struct Batch: Codable, Equatable { let left, finished: Int, done, size: UInt64 }
    let id, name: String
    var state: State
    var done, size: UInt64
    var note: String?
    var who = "나"
    var batch: Batch?
}

struct Progress: Codable, Equatable {
    var items: [Transfer] = []
    var waiting = 0, failed = 0, finished = 0
    var fraction = 1.0
}

/// 기기의 메모리에만 있던 내용까지 저장 장치에 쓴다. 여러 전송이 한꺼번에 기다리면 한 번으로 함께 끝낸다.
final class Flusher {
    private let adb: Adb
    private let lock = NSLock(), running = NSLock()
    private var asked = 0, finished = 0

    init(adb: Adb) { self.adb = adb }

    func flush() throws {
        let mine = lock.sync { asked += 1; return asked }
        try running.sync {
            guard finished < mine else { return }
            let covered = lock.sync { asked } // 지금까지 부른 쪽은 모두 이름 바꾸기를 마친 뒤다.
            try adb.shell("sync", timeout: 120)
            finished = covered
        }
    }
}

/// 끊긴 전송이 기기에 남긴 임시 파일의 목록. 다음에 켤 때 이 목록에 있는 것만 지운다.
final class PartList {
    private let url: URL
    private let lock = NSLock()
    private(set) var paths: [String]

    init(url: URL) {
        self.url = url
        paths = (try? JSONDecoder.standard.decode([String].self, from: Data(contentsOf: url))) ?? []
    }

    func add(_ path: String) { lock.sync { paths.append(path); save() } }
    func remove(_ path: String) { lock.sync { paths.removeAll { $0 == path }; save() } }
    private func save() { try? JSONEncoder().encode(paths).write(to: url, options: .atomic) }

    func clean(adb: Adb, root: String) {
        for path in paths where path.hasPrefix(root + "/") {
            guard let name = path.split(separator: "/").last, name.hasPrefix(Store.ownPrefix), name.hasSuffix(".part") else { continue }
            if (try? adb.shell("rm -f -- \"$1\"", [path])) != nil { remove(path) }
        }
    }
}
