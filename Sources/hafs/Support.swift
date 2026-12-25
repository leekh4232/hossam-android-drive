import Foundation

struct Failure: Error, CustomStringConvertible {
    let description: String
    var code: Int32 = 1 // 명령줄의 종료 코드
    init(_ text: String, code: Int32 = 1) { description = text; self.code = code }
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

/// 맥의 임시 보관 파일. 아무도 쓰지 않으면 스스로 지워진다.
final class LocalFile {
    let fd: Int32
    private(set) var url: URL
    private var keep = false
    var isKept: Bool { keep }

    init(in directory: URL, prefix: String = "") throws {
        url = directory.appendingPathComponent(prefix + randomHex(12))
        fd = open(url.path, O_RDWR | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw Failure("임시 파일을 만들지 못함: \(String(cString: strerror(errno)))") }
    }

    deinit {
        close(fd)
        if !keep { unlink(url.path) }
    }

    var size: UInt64 {
        var info = stat()
        return fstat(fd, &info) == 0 ? UInt64(info.st_size) : 0
    }

    func read(offset: UInt64, count: Int) throws -> Data {
        var data = Data(count: count)
        let n = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress, count, off_t(offset)) }
        guard n >= 0 else { throw NFSStatus.io }
        return data.prefix(n)
    }

    func write(_ data: Data, offset: UInt64) throws {
        var done = 0
        try data.withUnsafeBytes { buffer in
            while done < data.count {
                let n = pwrite(fd, buffer.baseAddress! + done, data.count - done, off_t(offset) + off_t(done))
                guard n > 0 else { throw errno == ENOSPC ? NFSStatus.nospc : NFSStatus.io }
                done += n
            }
        }
    }

    func truncate(_ size: UInt64) throws {
        guard ftruncate(fd, off_t(size)) == 0 else { throw errno == ENOSPC ? NFSStatus.nospc : NFSStatus.io }
    }

    func copyContents(from other: LocalFile) throws {
        guard fcopyfile(other.fd, fd, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else { throw NFSStatus.nospc }
    }

    /// 다 받은 파일에 원래 이름을 붙인다. 그 사이 생긴 같은 이름은 overwrite가 아니면 덮어쓰지 않는다.
    func moveOut(to target: URL, mtime: Date, overwrite: Bool) throws {
        fchmod(fd, 0o644)
        try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: url.path)
        guard renamex_np(url.path, target.path, overwrite ? 0 : UInt32(RENAME_EXCL)) == 0 else {
            throw Failure("맥에 저장하지 못함: \(target.path): \(String(cString: strerror(errno)))")
        }
        url = target
        keep = true
    }

    /// 기기에 보내지 못한 파일을 사용자가 찾을 수 있는 자리로 옮긴다.
    func moveOut(to target: URL) throws {
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url, to: target)
        url = target
        keep = true
    }
}

/// 정해진 시간 안에 끝나지 않는 명령을 기다리지 않는다. 출력은 파일로 받아 파이프 때문에 멈추는 일을 막는다.
func run(_ path: String, _ arguments: [String], timeout: TimeInterval) -> (status: Int32, output: String) {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("hafs-\(randomHex(8))")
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

    func run<T>(_ key: String, patience: TimeInterval = Jobs.patience, _ body: @escaping () throws -> T) throws -> T {
        let job: Job = lock.sync {
            jobs = jobs.filter { $0.value.finishedAt.map { $0.timeIntervalSinceNow > -90 } ?? true }
            if let job = jobs[key] { return job }
            let job = Job()
            jobs[key] = job
            job.group.enter()
            queue.addOperation {
                let result = Result<Any, Error> { try body() }
                self.lock.sync { job.result = result; job.finishedAt = Date() }
                job.group.leave()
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
