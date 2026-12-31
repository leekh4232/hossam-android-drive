import Foundation

/// 큰쪽 끝(XDR) 형식으로 쓴다.
struct Writer {
    var data = Data()
    mutating func u32(_ value: UInt32) { withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) } }
    mutating func u64(_ value: UInt64) { withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) } }
    mutating func bool(_ value: Bool) { u32(value ? 1 : 0) }
    mutating func opaque(_ value: Data) {
        u32(UInt32(value.count))
        data.append(value)
        data.append(Data(count: (4 - value.count % 4) % 4))
    }
}

struct Reader {
    struct Short: Error {}
    private let data: Data
    private var at = 0
    init(_ data: Data) { self.data = data }

    mutating func bytes(_ count: Int) throws -> Data {
        guard count >= 0, count <= data.count - at else { throw Short() }
        defer { at += count }
        return data.subdata(in: at..<(at + count))
    }
    mutating func u32() throws -> UInt32 { try bytes(4).reduce(0) { $0 << 8 | UInt32($1) } }
    mutating func u64() throws -> UInt64 { try bytes(8).reduce(0) { $0 << 8 | UInt64($1) } }
    mutating func opaque() throws -> Data {
        let count = Int(try u32())
        let value = try bytes(count)
        _ = try bytes((4 - count % 4) % 4)
        return value
    }
    mutating func name() throws -> String {
        guard let text = String(data: try opaque(), encoding: .utf8) else { throw NFSStatus.inval }
        return text
    }
}

/// 만들기, 지우기, 이름 바꾸기에 한 답. 연결이 다시 이어지면 맥은 답을 받지 못한 요청을 같은 번호로 또 보낸다.
/// 다시 실행하면 이미 끝난 일이 「없는 파일」로 실패하거나 그 사이 새로 생긴 파일을 지우므로, 앞의 답을 그대로 준다.
private final class Answered {
    private final class Entry { let done = DispatchGroup(); var reply: Data? }
    private static let changes: Set<UInt32> = [2, 8, 9, 12, 13, 14] // SETATTR, CREATE, MKDIR, REMOVE, RMDIR, RENAME
    private let lock = NSLock()
    private var recent: [Data: Entry] = [:], older: [Data: Entry] = [:]
    private var turned = Date()

    func isChange(_ request: Data) -> Bool {
        var input = Reader(request)
        guard (try? input.bytes(12)) != nil, (try? input.u32()) == 100003, (try? input.u32()) != nil, let procedure = try? input.u32() else { return false }
        return Self.changes.contains(procedure)
    }

    /// 요청 번호까지 모두 같은 요청만 같은 것으로 본다.
    func reply(to request: Data, _ answer: (Data) -> Data?) -> Data? {
        let (entry, isNew) = lock.sync { () -> (Entry, Bool) in
            if turned.timeIntervalSinceNow < -60 { (older, recent, turned) = (recent, [:], Date()) }
            if let entry = recent[request] ?? older[request] { return (entry, false) }
            let entry = Entry()
            entry.done.enter()
            recent[request] = entry
            return (entry, true)
        }
        guard isNew else { entry.done.wait(); return entry.reply }
        entry.reply = answer(request)
        // 「잠시 뒤 다시」는 끝난 답이 아니다.
        if entry.reply?.dropFirst(24).prefix(4).elementsEqual(withUnsafeBytes(of: NFSStatus.jukebox.rawValue.bigEndian, Array.init)) != false { lock.sync { recent[request] = nil } }
        entry.done.leave()
        return entry.reply
    }
}

/// NFSv3(RFC 1813)와 MOUNT 규격 가운데 맥이 쓰는 부분. 127.0.0.1에서만 받는다.
final class NFSServer {
    static let transfer: UInt32 = 65536
    private static let largest: UInt64 = 1 << 42 // 파일 하나의 최대 크기. 더 큰 값은 맥의 파일 함수가 받지 못한다.
    let store: Store
    /// 마운트할 때 한 번만 쓰는 경로. 다른 사용자가 볼 수 있어도, 한 번 쓰고 나면 통하지 않는다.
    /// Finder가 마지막 부분을 창 제목으로 쓰므로 기기 이름을 붙인다. 한글이 들어가면 macOS가 마운트를 거절한다.
    private let exportPath: String
    private(set) var port: UInt16 = 0
    var source: String { "127.0.0.1:\(exportPath)" }
    private let handleKey = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
    private let fsid = UInt64.random(in: 1...UInt64(UInt32.max))
    private let verifier = UInt64.random(in: 1...UInt64.max)
    private let listener: Int32
    private let requests = OperationQueue()
    private let lock = NSLock()
    private var mountOpen = true
    private var connections: [ObjectIdentifier: Socket] = [:]
    private let uid = getuid(), gid = getgid()
    private let answered = Answered()

    init(store: Store, title: String) throws {
        self.store = store
        exportPath = "/\(randomHex(16))/\(title.filter { $0.isASCII && ($0.isLetter || $0.isNumber || " -_".contains($0)) }.prefix(40))"
        requests.maxConcurrentOperationCount = 24
        listener = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        var address = Socket.loopbackAddress(port: 0)
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, size) == 0 && listen(listener, 8) == 0 && getsockname(listener, $0, &size) == 0
            }
        }
        guard bound else { throw Failure("NFS 서버를 열지 못함: \(String(cString: strerror(errno)))") }
        port = UInt16(bigEndian: address.sin_port)
    }

    func start() {
        Thread.detachNewThread { [self] in
            while true {
                let fd = accept(listener, nil, nil)
                if fd < 0 {
                    // 파일 한도나 메모리가 잠시 모자란 것으로 끝내면 볼륨이 다시 붙지 못한다. 서버를 끄면 EBADF나 EINVAL이 온다.
                    guard [EINTR, ECONNABORTED, EMFILE, ENFILE, ENOBUFS, ENOMEM].contains(errno) else { return }
                    usleep(100_000)
                    continue
                }
                Thread.detachNewThread { self.serve(Socket(fd: fd)) }
            }
        }
    }

    /// 더 받지 않고, 열린 연결도 끊는다.
    func stop() {
        shutdown(listener, SHUT_RDWR)
        close(listener)
        lock.sync { connections.values.forEach { $0.abort() } }
    }

    func closeMounting() { lock.sync { mountOpen = false } }

    private func serve(_ socket: Socket) {
        lock.sync { connections[ObjectIdentifier(socket)] = socket }
        defer { lock.sync { connections[ObjectIdentifier(socket)] = nil } }
        let writing = NSLock()
        var message = Data()
        while let header = try? socket.read(4) {
            let mark = header.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            let length = Int(mark & 0x7fff_ffff)
            guard message.count + length <= 1 << 20, let body = try? socket.read(length) else { break }
            message.append(body)
            guard mark & 0x8000_0000 != 0 else { continue }
            let request = message
            message = Data()
            // 넣은 작업은 이 스레드의 autorelease pool에도 남는다. 연결이 끝날 때까지 도는 스레드라, 여기서 비우지 않으면 받은 요청이 모두 메모리에 쌓인다.
            autoreleasepool {
                requests.addOperation {
                    guard let reply = self.answered.isChange(request) ? self.answered.reply(to: request, self.answer) : self.answer(request) else { return socket.abort() }
                    var framed = Writer()
                    framed.u32(0x8000_0000 | UInt32(reply.count))
                    writing.sync { try? socket.write(framed.data + reply) }
                }
            }
        }
        socket.abort()
    }

    // MARK: RPC

    private func answer(_ request: Data) -> Data? {
        var input = Reader(request)
        var reply = Writer()
        do {
            let xid = try input.u32()
            guard try input.u32() == 0, try input.u32() == 2 else { return nil }
            let program = try input.u32(), version = try input.u32(), procedure = try input.u32()
            let flavor = try input.u32(), credential = try input.opaque()
            _ = try input.u32(); _ = try input.opaque()
            reply.u32(xid); reply.u32(1); reply.u32(0); reply.u32(0); reply.u32(0)
            guard program == 100003 || program == 100005 else { reply.u32(1); return reply.data }
            guard version == 3 else { reply.u32(2); reply.u32(3); reply.u32(3); return reply.data }
            let accepted = reply
            reply.u32(0)
            if procedure == 0 { return reply.data }
            do {
                if program == 100005 {
                    guard try mount(procedure, &input, &reply) else { reply = accepted; reply.u32(3); return reply.data }
                } else {
                    guard procedure <= 21 else { reply = accepted; reply.u32(3); return reply.data }
                    reply.data.append(nfs(procedure, allowed: isAllowed(flavor, credential), &input))
                }
            } catch is Reader.Short { reply = accepted; reply.u32(4) }
            return reply.data
        } catch { return nil }
    }

    /// 보낸 쪽이 적는 값이라 신원 증명은 아니다. 실제 방어는 한 번만 내주는 파일 손잡이다.
    private func isAllowed(_ flavor: UInt32, _ credential: Data) -> Bool {
        var input = Reader(credential)
        guard flavor == 1, (try? input.u32()) != nil, (try? input.opaque()) != nil, let caller = try? input.u32() else { return false }
        return caller == uid || caller == 0
    }

    private func mount(_ procedure: UInt32, _ input: inout Reader, _ reply: inout Writer) throws -> Bool {
        switch procedure {
        case 1:
            let path = String(decoding: try input.opaque(), as: UTF8.self)
            let granted = lock.sync { () -> Bool in
                guard mountOpen, path == exportPath else { return false }
                mountOpen = false
                return true
            }
            guard granted else { andrive.log("마운트 요청 거절"); reply.u32(13); return true }
            reply.u32(0); reply.opaque(handle(store.rootNode)); reply.u32(1); reply.u32(1)
        case 3, 4: break
        case 2, 5: reply.bool(false)
        default: return false
        }
        return true
    }

    // MARK: 형식

    private func handle(_ node: Node) -> Data {
        var writer = Writer()
        writer.data.append(handleKey)
        writer.u64(node.id)
        return writer.data
    }

    private func node(_ input: inout Reader) throws -> Node {
        let handle = try input.opaque()
        guard handle.count == 24, handle.prefix(16) == handleKey else { throw NFSStatus.badhandle }
        var id = Reader(handle.subdata(in: 16..<24))
        return try store.node(id.u64())
    }

    private func attributes(_ node: Node, _ out: inout Writer) {
        let info = store.attributes(node)
        out.u32(info.isDirectory ? 2 : 1)
        out.u32(info.isDirectory ? 0o700 : 0o600)
        out.u32(info.isDirectory ? 2 : 1)
        out.u32(uid); out.u32(gid)
        let size = info.isDirectory ? 4096 : info.size
        out.u64(size); out.u64(size)
        out.u32(0); out.u32(0)
        out.u64(fsid); out.u64(info.id)
        let seconds = max(0, info.mtime.timeIntervalSince1970)
        for _ in 0..<3 {
            out.u32(UInt32(clamping: Int64(seconds)))
            out.u32(UInt32(min(999_999_999, seconds.truncatingRemainder(dividingBy: 1) * 1e9)))
        }
    }

    private func present(_ node: Node, _ out: inout Writer) { out.bool(true); attributes(node, &out) }
    private func change(_ node: Node, _ out: inout Writer) { out.bool(false); present(node, &out) }

    private struct Changes { var size: UInt64?, mtime: Date? }

    private func changes(_ input: inout Reader) throws -> Changes {
        var result = Changes()
        for _ in 0..<3 where try input.u32() != 0 { _ = try input.u32() } // 권한과 소유자는 기기에서 바꿀 수 없다.
        if try input.u32() != 0 { result.size = try input.u64() }
        func time() throws -> Date? {
            switch try input.u32() {
            case 1: return Date()
            case 2:
                let seconds = try input.u32(), nanoseconds = try input.u32()
                return Date(timeIntervalSince1970: TimeInterval(seconds) + TimeInterval(nanoseconds) / 1e9)
            default: return nil
            }
        }
        _ = try time()
        result.mtime = try time()
        return result
    }

    private func apply(_ changes: Changes, to node: Node) throws {
        if let size = changes.size {
            guard size <= Self.largest else { throw NFSStatus.fbig }
            try store.setSize(node, size)
        }
        if let mtime = changes.mtime { try store.setTime(node, mtime) }
    }

    /// 실패했을 때 규격이 정한 빈 칸의 수
    private static let blanks: [UInt32: Int] = [2: 2, 3: 1, 4: 1, 5: 1, 6: 1, 7: 2, 8: 2, 9: 2, 10: 2, 11: 2, 12: 2, 13: 2, 14: 4, 15: 3, 16: 1, 17: 1, 18: 1, 19: 1, 20: 1, 21: 2]

    // MARK: NFS

    private func nfs(_ procedure: UInt32, allowed: Bool, _ input: inout Reader) -> Data {
        var out = Writer()
        out.u32(0)
        do {
            guard allowed else { throw NFSStatus.acces }
            try perform(procedure, &input, &out)
            return out.data
        } catch {
            out = Writer()
            out.u32((error as? NFSStatus ?? (error is Reader.Short ? .inval : .io)).rawValue)
            for _ in 0..<(Self.blanks[procedure] ?? 0) { out.u32(0) }
            return out.data
        }
    }

    private func perform(_ procedure: UInt32, _ input: inout Reader, _ out: inout Writer) throws {
        let node = try self.node(&input)
        switch procedure {
        case 1: // GETATTR
            try store.refresh(node)
            attributes(node, &out)
        case 2: // SETATTR
            try apply(changes(&input), to: node)
            change(node, &out)
        case 3: // LOOKUP
            let found = try store.lookup(node, input.name())
            out.opaque(handle(found)); present(found, &out); present(node, &out)
        case 4: // ACCESS: 실행을 뺀 모두
            present(node, &out)
            out.u32(try input.u32() & (node.isDirectory ? 0x1f : 0x0d))
        case 6: // READ
            let offset = try input.u64(), count = Int(min(try input.u32(), Self.transfer))
            guard offset <= Self.largest else { throw NFSStatus.inval }
            let data = try store.read(node, offset: offset, count: count)
            present(node, &out)
            out.u32(UInt32(data.count))
            out.bool(offset + UInt64(data.count) >= store.attributes(node).size)
            out.opaque(data)
        case 7: // WRITE
            let offset = try input.u64()
            _ = try input.u32()
            let stable = try input.u32() != 0, data = try input.opaque()
            guard offset <= Self.largest else { throw NFSStatus.fbig }
            try store.write(node, offset: offset, data: data, stable: stable)
            change(node, &out)
            out.u32(UInt32(data.count)); out.u32(stable ? 2 : 0); out.u64(verifier)
        case 8: // CREATE
            let name = try input.name(), mode = try input.u32()
            let wanted = mode == 2 ? Changes() : try changes(&input)
            let created = try store.create(node, name, exclusive: mode != 0)
            try apply(wanted, to: created)
            out.bool(true); out.opaque(handle(created)); present(created, &out); change(node, &out)
        case 10, 11: // SYMLINK, MKNOD
            throw try store.refuseLink(node, input.name())
        case 9: // MKDIR
            let created = try store.mkdir(node, input.name())
            out.bool(true); out.opaque(handle(created)); present(created, &out); change(node, &out)
        case 12, 13: // REMOVE, RMDIR
            try store.remove(node, input.name(), directory: procedure == 13)
            change(node, &out)
        case 14: // RENAME
            let oldName = try input.name(), target = try self.node(&input), newName = try input.name()
            try store.rename(node, oldName, target, newName)
            change(node, &out); change(target, &out)
        case 16, 17: // READDIR, READDIRPLUS
            try list(node, plus: procedure == 17, &input, &out)
        case 18: // FSSTAT
            let space = try store.roomForNew()
            present(node, &out)
            [space.total, space.available, space.available, 1 << 32, 1 << 31, 1 << 31].forEach { out.u64($0) }
            out.u32(0)
        case 19: // FSINFO
            present(node, &out)
            for _ in 0..<2 { out.u32(Self.transfer); out.u32(Self.transfer); out.u32(4096) }
            out.u32(Self.transfer); out.u64(Self.largest); out.u32(1); out.u32(0); out.u32(0x18)
        case 20: // PATHCONF
            present(node, &out)
            // 기기의 한도는 255바이트지만 맥 파일 이름의 최대(765바이트)로 답한다. 255로 답하면 macOS가 자모를 합치기 전 길이로 먼저 거절하고, 앱은 거절된 줄 모른다.
            out.u32(1); out.u32(765); [true, true, true, true].forEach { out.bool($0) }
        case 21: // COMMIT
            store.commit(node)
            change(node, &out); out.u64(verifier)
        default: throw NFSStatus.notsupp
        }
    }

    private func list(_ dir: Node, plus: Bool, _ input: inout Reader, _ out: inout Writer) throws {
        let cookie = try input.u64()
        _ = try input.u64()
        if plus { _ = try input.u32() }
        let limit = Int(min(try input.u32(), Self.transfer))
        let nodes = try store.entries(dir, after: cookie)
        present(dir, &out)
        out.u64(0)
        var entries: [(cookie: UInt64, name: String, node: Node)] = []
        if cookie < 1 { entries.append((1, ".", dir)) }
        if cookie < 2 { entries.append((2, "..", dir === store.rootNode ? dir : dir.parent)) }
        for node in nodes { entries.append((node.id, store.displayName(node), node)) }
        var complete = true, count = 0
        for entry in entries {
            var item = Writer()
            item.bool(true); item.u64(entry.node.id); item.opaque(Data(entry.name.utf8)); item.u64(entry.cookie)
            if plus { present(entry.node, &item); item.bool(true); item.opaque(handle(entry.node)) }
            guard out.data.count + item.data.count + 8 <= limit else { complete = false; break }
            out.data.append(item.data)
            count += 1
        }
        if count == 0 && !complete { throw NFSStatus.inval }
        out.bool(false); out.bool(complete)
    }
}
