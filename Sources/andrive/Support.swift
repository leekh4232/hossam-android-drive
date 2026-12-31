import Foundation

struct Failure: Error, CustomStringConvertible {
    let description: String
    var code: Int32 = 1 // 명령줄의 종료 코드
    init(_ text: String, code: Int32 = 1) { description = text; self.code = code }
}

/// 화면과 명령에 보일 오류 글. 맥의 파일 오류는 기술적인 영어 덩어리라 짧은 말로 바꾼다.
func plain(_ error: Error) -> String {
    if error is Failure || error is NFSStatus { return "\(error)" }
    let error = error as NSError, cause = error.userInfo[NSUnderlyingErrorKey] as? NSError
    let place = (error.userInfo[NSFilePathErrorKey] as? String ?? (error.userInfo[NSURLErrorKey] as? URL)?.path).map { ": \($0)" } ?? ""
    let code = error.domain == NSPOSIXErrorDomain ? error.code : cause?.domain == NSPOSIXErrorDomain ? cause!.code : 0
    return "맥의 파일을 다루지 못했습니다(\(code == 0 ? "\(error.domain) \(error.code)" : reason(Int32(code))))\(place)"
}

/// 맥의 파일 작업이 실패한 까닭
func reason(_ code: Int32) -> String {
    switch code {
    case EACCES, EPERM: "권한 없음"
    case ENOENT: "없는 경로"
    case EEXIST: "같은 이름이 이미 있음"
    case ENOSPC, EDQUOT: "저장 공간 부족"
    case EROFS: "읽기 전용"
    default: String(cString: strerror(code))
    }
}

/// 전송하다가 신호를 받아 끝날 때 치울 것. 보통 때는 전송하는 쪽이 스스로 치운다.
enum Leftovers {
    private static let lock = NSLock()
    private static var items: [UUID: () -> Void] = [:]
    static func add(_ clean: @escaping () -> Void) -> UUID {
        let id = UUID()
        lock.sync { items[id] = clean }
        return id
    }
    static func remove(_ id: UUID) { lock.sync { items[id] = nil } }
    static func cleanOnSignal() {
        onQuitSignal {
            lock.sync { items }.values.forEach { $0() }
            exit(130)
        }
    }
}

extension NSLocking {
    func sync<T>(_ body: () throws -> T) rethrows -> T {
        lock(); defer { unlock() }
        return try body()
    }
}

func randomHex(_ bytes: Int) -> String {
    (0..<bytes).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
}

func log(_ text: String) {
    let time = Date().formatted(date: .omitted, time: .standard)
    let line = Data("[\(time)] \(text)\n".utf8)
    // 표준 출력은 명령의 결과와 MCP 메시지가 쓴다. 터미널이 닫혀 있어도 멈추지 않게 결과를 무시한다.
    _ = line.withUnsafeBytes { write(STDERR_FILENO, $0.baseAddress, line.count) }
}

func sizeText(_ bytes: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
}

func fileSize(_ url: URL) -> UInt64 { UInt64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }

/// 제한 시간이 있는 소켓. 상대가 답하지 않으면 기다리지 않고 오류를 낸다.
final class Socket {
    let fd: Int32

    init(fd: Int32) {
        self.fd = fd
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    deinit { Darwin.close(fd) }

    static func loopbackAddress(port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = in_addr_t(INADDR_LOOPBACK).bigEndian
        return address
    }

    static func connect(port: UInt16) throws -> Socket {
        let socket = Socket(fd: Darwin.socket(AF_INET, SOCK_STREAM, 0))
        var address = loopbackAddress(port: port)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(socket.fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else { throw Failure("127.0.0.1:\(port) 연결 실패: \(String(cString: strerror(errno)))") }
        return socket
    }

    /// 0이면 제한 없이 기다린다.
    func setTimeout(_ seconds: Int) {
        var value = timeval(tv_sec: seconds, tv_usec: 0)
        let size = socklen_t(MemoryLayout<timeval>.size)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &value, size)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &value, size)
    }

    /// 다른 스레드에서 읽거나 쓰며 기다리는 작업까지 바로 깨운다.
    func abort() { shutdown(fd, SHUT_RDWR) }

    func read(_ count: Int) throws -> Data {
        var data = Data(count: count)
        var done = 0
        try data.withUnsafeMutableBytes { buffer in
            while done < count {
                let n = recv(fd, buffer.baseAddress! + done, count - done, 0)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw Failure(n == 0 ? "연결이 닫힘" : "응답 없음: \(String(cString: strerror(errno)))") }
                done += n
            }
        }
        return data
    }

    func readToEnd() -> Data {
        var data = Data()
        while let byte = try? read(1) { data.append(byte) }
        return data
    }

    func write(_ data: Data) throws {
        var done = 0
        try data.withUnsafeBytes { buffer in
            while done < data.count {
                let n = Darwin.send(fd, buffer.baseAddress! + done, data.count - done, 0)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw Failure("보내기 실패: \(String(cString: strerror(errno)))") }
                done += n
            }
        }
    }
}

/// 파일마다 열어 두지 않지만, 소켓과 하위 프로세스가 한꺼번에 많아도 기본 한도(256)에 닿지 않게 한다.
func raiseFileLimit() {
    var limit = rlimit()
    guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return }
    limit.rlim_cur = max(limit.rlim_cur, min(limit.rlim_max, 8192))
    setrlimit(RLIMIT_NOFILE, &limit)
}

/// 맥의 임시 보관 파일. 파일이 수천 개일 수 있으므로 읽고 쓸 때만 연다.
/// 기기에 아직 없는 내용이면 원래 자리를 파일에 적는다(`label`). 적혀 있는 동안에는 연결이 어떻게 끝나도 지우지 않는다.
final class LocalFile {
    /// 파일의 확장 속성에 적는 원래 자리. 앱이 갑자기 끝나도 다음에 켤 때 알아본다.
    struct Origin: Codable {
        let serial, path: String // path는 연결한 폴더부터의 경로
        let whole: Bool          // 맥이 끝까지 다 쓴 내용인지
    }
    private static let attribute = "io.github.leekh4232.hafs.origin"
    /// 0.1.4까지는 앞부분 없이 난수만 썼고 원래 자리도 적지 않았다. 그런 파일은 지워도 되는지 알 수 없다.
    private static let prefix = "tmp-"

    private let lock = NSLock()
    private let reserve: UInt64
    private var path: String
    private var length: UInt64 = 0
    private var labelled = false, keep = false
    var isKept: Bool { lock.sync { keep } }
    var isLabelled: Bool { lock.sync { labelled } }
    var size: UInt64 { lock.sync { length } }

    /// `reserve`는 이 파일을 쓰고도 맥에 남겨 둘 공간
    init(in directory: URL, prefix: String = LocalFile.prefix, reserve: UInt64 = 0) throws {
        path = directory.appendingPathComponent(prefix + randomHex(12)).path
        self.reserve = reserve
        let fd = open(path, O_RDWR | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw Failure("임시 파일을 만들지 못함(\(reason(errno))): \(directory.path)") }
        close(fd)
    }

    deinit { if !keep && !labelled { unlink(path) } }

    private func opened<T>(_ flags: Int32, _ body: (Int32) throws -> T) throws -> T {
        let fd = open(lock.sync { path }, flags)
        guard fd >= 0 else { andrive.log("임시 파일을 열지 못함: \(String(cString: strerror(errno)))"); throw NFSStatus.io }
        defer { close(fd) }
        return try body(fd)
    }

    private static func lastError() -> NFSStatus { errno == ENOSPC ? .nospc : .io }

    private func checkRoom(_ fd: Int32, for count: UInt64) throws {
        var info = statfs()
        guard reserve > 0, fstatfs(fd, &info) == 0 else { return }
        guard UInt64(info.f_bavail) * UInt64(info.f_bsize) >= reserve + count else { throw NFSStatus.nospc }
    }

    func read(offset: UInt64, count: Int) throws -> Data {
        var data = Data(count: count)
        let n = try opened(O_RDONLY) { fd in data.withUnsafeMutableBytes { pread(fd, $0.baseAddress, count, off_t(offset)) } }
        guard n >= 0 else { throw NFSStatus.io }
        return data.prefix(n)
    }

    func write(_ data: Data, offset: UInt64) throws {
        try opened(O_WRONLY) { fd in
            try checkRoom(fd, for: UInt64(data.count))
            var done = 0
            try data.withUnsafeBytes { buffer in
                while done < data.count {
                    let n = pwrite(fd, buffer.baseAddress! + done, data.count - done, off_t(offset) + off_t(done))
                    guard n > 0 else { throw Self.lastError() }
                    done += n
                }
            }
        }
        lock.sync { length = max(length, offset + UInt64(data.count)) }
    }

    func truncate(_ size: UInt64) throws {
        try opened(O_WRONLY) { guard ftruncate($0, off_t(size)) == 0 else { throw Self.lastError() } }
        lock.sync { length = size }
    }

    func copyContents(from other: LocalFile) throws {
        try opened(O_WRONLY) { fd in
            try checkRoom(fd, for: other.size)
            try other.opened(O_RDONLY) { guard fcopyfile($0, fd, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else { throw Self.lastError() } }
        }
        lock.sync { length = other.size }
    }

    func label(_ origin: Origin) throws {
        let data = origin.json
        try lock.sync {
            guard data.withUnsafeBytes({ setxattr(path, Self.attribute, $0.baseAddress, data.count, 0, 0) }) == 0 else { throw Self.lastError() }
            labelled = true
        }
    }

    /// 기기에 저장된 것을 확인했거나 사용자가 지운 내용이라, 이제 지워도 된다.
    func release() {
        lock.sync {
            guard labelled else { return }
            removexattr(path, Self.attribute, 0)
            labelled = false
        }
    }

    /// 신호를 받아 끝날 때 바로 지운다. 이미 원래 이름을 붙였으면 지우지 않는다.
    func discard() { lock.sync { if !keep { unlink(path) } } }

    /// 적어 둔 것이 없으면 nil
    static func origin(of file: URL) -> Origin? {
        var data = Data(count: 8192)
        let count = data.withUnsafeMutableBytes { getxattr(file.path, attribute, $0.baseAddress, $0.count, 0, 0) }
        return count < 0 ? nil : try? JSONDecoder.standard.decode(Origin.self, from: data.prefix(count))
    }

    /// 기기에 있는 내용의 사본이거나 이미 보낸 것인지. 조금이라도 알 수 없으면 아니라고 답한다.
    static func isDisposable(_ file: URL) -> Bool {
        file.lastPathComponent.hasPrefix(prefix) && getxattr(file.path, attribute, nil, 0, 0, 0) < 0 && errno == ENOATTR
    }

    /// 다 받은 파일에 원래 이름을 붙인다. 그 사이 생긴 같은 이름은 overwrite가 아니면 덮어쓰지 않는다.
    func moveOut(to target: URL, mtime: Date, overwrite: Bool) throws {
        try lock.sync {
            chmod(path, 0o644)
            try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: path)
            guard renamex_np(path, target.path, overwrite ? 0 : UInt32(RENAME_EXCL)) == 0 else {
                throw Failure("맥에 저장하지 못함(\(reason(errno))): \(target.path)")
            }
            (path, keep) = (target.path, true)
        }
    }

    /// 기기에 보내지 못한 파일을 사용자가 찾을 수 있는 자리로 옮긴다.
    func moveOut(to target: URL) throws {
        try lock.sync {
            try Self.moveOut(URL(fileURLWithPath: path), to: target)
            (path, keep) = (target.path, true)
        }
    }

    static func moveOut(_ file: URL, to target: URL) throws {
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: file, to: target)
        removexattr(target.path, attribute, 0)
    }
}

/// 정해진 시간 안에 끝나지 않는 명령을 기다리지 않는다. 출력은 파일로 받아 파이프 때문에 멈추는 일을 막는다.
func run(_ path: String, _ arguments: [String], timeout: TimeInterval) -> (status: Int32, output: String) {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("andrive-\(randomHex(8))")
    FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
    defer { try? FileManager.default.removeItem(at: url) }
    guard let output = try? FileHandle(forWritingTo: url) else { return (-1, "출력 파일을 만들지 못함") }
    let process = Process()
    let finished = DispatchSemaphore(value: 0)
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output
    process.standardError = output
    process.terminationHandler = { _ in finished.signal() }
    do { try process.run() } catch { return (-1, "\(error)") }
    guard finished.wait(timeout: .now() + timeout) == .success else {
        process.terminate()
        return (-1, "\(Int(timeout))초 안에 끝나지 않음")
    }
    let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    return (process.terminationStatus, text.trimmingCharacters(in: .whitespacesAndNewlines))
}

/// 오래 걸리는 기기 작업을 맡는다. 제한 시간을 넘기면 `jukebox`(잠시 뒤 다시)로 답하고,
/// 맥이 같은 요청을 다시 보내면 이미 돌고 있는 작업의 결과를 준다.
/// macOS는 jukebox를 받으면 4초부터 30초까지 쉬었다가 새 요청 번호로 다시 묻는다. 번호로는 새 요청과 가릴 수 없어, 그 결과가 지금도 맞는지 본다.
final class Jobs {
    private final class Job {
        let group = DispatchGroup()
        var result: Result<Any, Error>?
        var finishedAt: Date?
    }

    static let patience: TimeInterval = 3
    private let lock = NSLock()
    private var jobs: [String: Job] = [:]
    private let queue = OperationQueue()

    init() { queue.maxConcurrentOperationCount = 8 }

    /// `holds`는 앞서 끝난 작업의 결과가 지금도 맞는지. 아니면 그 사이 같은 이름으로 새로 온 요청이므로 다시 한다.
    func run<T>(_ key: String, patience: TimeInterval = Jobs.patience, holds: (T) -> Bool = { _ in true }, _ body: @escaping () throws -> T) throws -> T {
        let job: Job = lock.sync {
            jobs = jobs.filter { $0.value.finishedAt.map { $0.timeIntervalSinceNow > -35 } ?? true }
            if let job = jobs[key] {
                guard case .success(let old)? = job.result, !holds(old as! T) else { return job }
            }
            let job = Job()
            jobs[key] = job
            job.group.enter()
            autoreleasepool { // 끝나지 않는 스레드(watchPhone)에서도 부르므로, 넣은 작업이 그 스레드에 쌓이지 않게 한다.
                queue.addOperation {
                    let result = Result<Any, Error> { try body() }
                    self.lock.sync { job.result = result; job.finishedAt = Date() }
                    job.group.leave()
                }
            }
            return job
        }
        guard job.group.wait(timeout: .now() + patience) == .success else { throw NFSStatus.jukebox }
        let result: Result<Any, Error> = lock.sync {
            if jobs[key] === job { jobs[key] = nil }
            return job.result!
        }
        return try result.get() as! T
    }
}
