import Foundation

/// adb 서버(127.0.0.1:5037)와 직접 이야기한다. 파일은 sync 규격, 이름 바꾸기 등은 shell_v2 규격을 쓴다.
final class Adb {
    struct Entry {
        let name: String
        let mode: UInt32
        let size: UInt64
        let mtime: UInt32
        var isDirectory: Bool { mode & 0o170000 == 0o040000 }
        var isFile: Bool { mode & 0o170000 == 0o100000 }
    }

    static let port = ProcessInfo.processInfo.environment["ANDROID_ADB_SERVER_PORT"].flatMap { UInt16($0) } ?? 5037 // adb와 같은 환경 변수
    static let chunk = 64 * 1024
    let serial: String
    private let lock = NSLock()
    private var active: [ObjectIdentifier: Socket] = [:]
    private var offline = false

    init(serial: String) { self.serial = serial }

    // MARK: adb 서버

    static func ensureServer(adbPath: String?) throws {
        if (try? Socket.connect(port: port)) != nil { return }
        guard let adbPath else { throw Failure("adb를 찾지 못했습니다. hafs 옆에 platform-tools 폴더를 두거나 --adb로 위치를 알려 주세요.") }
        let result = hafs.run(adbPath, ["start-server"], timeout: 15)
        guard result.status == 0, (try? Socket.connect(port: port)) != nil else {
            throw Failure("adb 서버를 켜지 못했습니다: \(result.output)")
        }
    }

    private static func open(_ service: String, timeout: Int) throws -> Socket {
        let socket = try Socket.connect(port: port)
        socket.setTimeout(timeout)
        try request(service, on: socket)
        return socket
    }

    private static func request(_ service: String, on socket: Socket) throws {
        let body = Data(service.utf8)
        try socket.write(Data(String(format: "%04x", body.count).utf8) + body)
        let status = try socket.read(4)
        if status == Data("OKAY".utf8) { return }
        throw Failure("adb: " + ((try? block(socket)) ?? "알 수 없는 응답"))
    }

    /// 길이(16진수 네 자리) 다음에 내용이 오는 응답
    private static func block(_ socket: Socket) throws -> String {
        guard let count = Int(String(decoding: try socket.read(4), as: UTF8.self), radix: 16) else { throw Failure("adb 응답 형식 오류") }
        return String(decoding: try socket.read(count), as: UTF8.self)
    }

    private static func parseDevices(_ text: String) -> [(serial: String, state: String)] {
        text.split(separator: "\n").compactMap {
            let parts = $0.split(separator: "\t")
            return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
        }
    }

    /// 번호를 지정하면 그 기기만, 아니면 에뮬레이터와 무선 연결을 뺀 휴대폰을 찾는다.
    static func devices(serial: String?) throws -> [(serial: String, state: String)] {
        parseDevices(try block(open("host:devices", timeout: 5))).filter { isWanted($0.serial, serial) }
    }

    static func isWanted(_ found: String, _ serial: String?) -> Bool {
        if let serial { return found == serial }
        return !found.hasPrefix("emulator-") && !found.contains(":") && !found.contains("_adb-tls")
    }

    /// 필요한 기능이 있는지 확인한 기기
    static func checked(_ serial: String) throws -> Adb {
        let features = Set(try block(open("host-serial:\(serial):features", timeout: 5)).split(separator: ",").map(String.init))
        let missing = Set(["shell_v2", "stat_v2", "ls_v2"]).subtracting(features)
        guard missing.isEmpty else { throw Failure("이 휴대폰의 안드로이드가 오래되어 쓸 수 없습니다: \(missing.sorted().joined(separator: ", "))") }
        return Adb(serial: serial)
    }

    /// 기기가 바뀔 때마다 알려 준다. adb 서버가 꺼지면 오류로 끝난다.
    static func track(_ body: ([(serial: String, state: String)]) -> Void) throws {
        let socket = try open("host:track-devices", timeout: 0)
        while true { body(parseDevices(try block(socket))) }
    }

    /// 진행 중인 모든 통신을 바로 끊는다.
    func goOffline() {
        lock.sync {
            offline = true
            active.values.forEach { $0.abort() }
        }
    }

    private func withDevice<T>(_ service: String, timeout: Int, _ body: (Socket) throws -> T) throws -> T {
        let socket = try Socket.connect(port: Self.port)
        socket.setTimeout(timeout)
        try lock.sync {
            if offline { throw Failure("휴대폰 연결 끊김") }
            active[ObjectIdentifier(socket)] = socket
        }
        defer { lock.sync { active[ObjectIdentifier(socket)] = nil } }
        try Self.request("host:transport:\(serial)", on: socket)
        try Self.request(service, on: socket)
        return try body(socket)
    }

    // MARK: 셸 명령

    /// 이름에 어떤 문자가 들어 있어도 셸이 해석하지 않게 작은따옴표로 감싼다.
    static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''", options: .literal) + "'"
    }

    @discardableResult
    func shell(_ command: String, timeout: Int = 15) throws -> String {
        try withDevice("shell,v2,raw:\(command)", timeout: timeout) { socket in
            var output = Data(), errors = Data()
            while true {
                let header = try socket.read(5)
                let body = try socket.read(Int(header.littleEndian(UInt32.self, at: 1)))
                switch header[0] {
                case 1: output.append(body)
                case 2: errors.append(body)
                case 3:
                    guard body.first == 0 else {
                        throw Failure("휴대폰 명령 실패: " + String(decoding: errors, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                    return String(decoding: output, as: UTF8.self)
                default: break
                }
            }
        }
    }

    /// 우리가 모르는 사이 휴대폰에 생긴 파일은 덮어쓰지 않는다. 목적지가 폴더면 그 안으로 들어가 버리므로 역시 막는다.
    /// `size`를 주면 원본의 크기가 같을 때만 옮긴다.
    func move(_ source: String, to destination: String, replacing: Bool, size: UInt64? = nil) throws {
        let to = Self.quote(destination)
        let check = size.map { "[ \"$(stat -c %s -- \(Self.quote(source)))\" = \($0) ] || { echo '휴대폰에 도착한 크기가 다름' >&2; exit 1; }; " } ?? ""
        try shell(check + "[ ! \(replacing ? "-d" : "-e") \(to) ] || { echo '같은 이름이 이미 있음' >&2; exit 1; }; mv -f -- \(Self.quote(source)) \(to)")
    }

    // MARK: 파일 전송 규격

    private static func syncRequest(_ id: String, _ path: String) throws -> Data {
        let body = Data(path.utf8)
        guard body.count <= 1024 else { throw NFSStatus.nametoolong }
        return Data(id.utf8) + Data(littleEndian: UInt32(body.count)) + body
    }

    private static func failure(_ socket: Socket, _ length: UInt32) -> Failure {
        let text = (try? socket.read(Int(min(length, 4096)))).map { String(decoding: $0, as: UTF8.self) }
        return Failure("휴대폰: \(text ?? "알 수 없는 오류")")
    }

    /// 없으면 nil
    func stat(_ path: String) throws -> Entry? {
        try withDevice("sync:", timeout: 10) { socket in
            try socket.write(Self.syncRequest("STA2", path))
            let reply = try socket.read(72)
            guard reply.prefix(4) == Data("STA2".utf8) else { throw Failure("휴대폰의 파일 정보 응답 형식 오류") }
            switch reply.littleEndian(UInt32.self, at: 4) {
            case 0: return Entry(name: "", header: reply)
            case 2: return nil
            case let code: throw Failure("파일 정보를 읽지 못함(\(code))")
            }
        }
    }

    func list(_ path: String) throws -> [Entry] {
        let entries: [Entry] = try withDevice("sync:", timeout: 10) { socket in
            try socket.write(Self.syncRequest("LIS2", path))
            var entries: [Entry] = []
            while true {
                let header = try socket.read(76)
                if header.prefix(4) == Data("DONE".utf8) { return entries }
                guard header.prefix(4) == Data("DNT2".utf8) else { throw Failure("휴대폰의 목록 응답 형식 오류") }
                let name = try socket.read(Int(header.littleEndian(UInt32.self, at: 72)))
                guard header.littleEndian(UInt32.self, at: 4) == 0, let text = String(validatingUTF8: name.map { CChar(bitPattern: $0) } + [0]) else { continue }
                entries.append(Entry(name: text, header: header))
            }
        }
        // 규격이 「없는 폴더」와 「빈 폴더」에 같은 답을 주므로 한 번 더 확인한다.
        if entries.isEmpty, try stat(path)?.isDirectory != true { throw NFSStatus.noent }
        return entries
    }

    /// 크기를 미리 알릴 필요가 없는 조각 전송이라 4GB가 넘어도 된다. 휴대폰이 받았다고 답해야 끝난다.
    func send(size: UInt64, to path: String, mtime: UInt32, read: (UInt64, Int) throws -> Data, progress: (UInt64) throws -> Void = { _ in }) throws {
        try withDevice("sync:", timeout: 30) { socket in
            try socket.write(Self.syncRequest("SEND", "\(path),\(0o100644)"))
            var offset: UInt64 = 0
            while offset < size {
                let data = try read(offset, Int(min(UInt64(Self.chunk), size - offset)))
                guard !data.isEmpty else { throw Failure("보내는 중에 파일이 짧아짐") }
                try socket.write(Data("DATA".utf8) + Data(littleEndian: UInt32(data.count)) + data)
                offset += UInt64(data.count)
                try progress(offset)
            }
            try socket.write(Data("DONE".utf8) + Data(littleEndian: mtime))
            socket.setTimeout(180) // 큰 파일은 휴대폰이 마지막 답을 늦게 준다. 케이블이 빠지면 goOffline이 바로 깨운다.
            let reply = try socket.read(8)
            guard reply.prefix(4) == Data("OKAY".utf8) else { throw Self.failure(socket, reply.littleEndian(UInt32.self, at: 4)) }
        }
    }

    func receive(_ path: String, into sink: (Data) throws -> Void) throws {
        try withDevice("sync:", timeout: 15) { socket in
            try socket.write(Self.syncRequest("RECV", path))
            while true {
                let header = try socket.read(8)
                let length = header.littleEndian(UInt32.self, at: 4)
                if header.prefix(4) == Data("DONE".utf8) { return }
                guard header.prefix(4) == Data("DATA".utf8), length <= UInt32(Self.chunk) else { throw Self.failure(socket, length) }
                try sink(socket.read(Int(length)))
            }
        }
    }
}

private extension Adb.Entry {
    /// stat_v2와 dent_v2는 앞부분의 배치가 같다.
    init(name: String, header: Data) {
        self.init(name: name, mode: header.littleEndian(UInt32.self, at: 24), size: header.littleEndian(UInt64.self, at: 40),
                  mtime: UInt32(clamping: header.littleEndian(Int64.self, at: 56)))
    }
}

extension Data {
    init<T: FixedWidthInteger>(littleEndian value: T) {
        self = Swift.withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    func littleEndian<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> T {
        withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
    }
}
