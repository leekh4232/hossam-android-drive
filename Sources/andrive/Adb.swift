import CryptoKit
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
        var isLink: Bool { mode & 0o170000 == 0o120000 }
    }

    static let port = ProcessInfo.processInfo.environment["ANDROID_ADB_SERVER_PORT"].flatMap { UInt16($0) } ?? 5037 // adb와 같은 환경 변수
    static let chunk = 64 * 1024
    let serial: String
    private let lock = NSLock()
    private var active: [ObjectIdentifier: Socket] = [:]
    private var offline = false
    // 보내는 중인 파일과, 마지막으로 읽은 저장소마다의 남은 공간
    private final class Flight { let home: String; var left: UInt64; init(_ home: String, _ size: UInt64) { self.home = home; left = size } }
    private let roomLock = NSLock()
    private var flights: [ObjectIdentifier: Flight] = [:]
    private var rooms: [String: (at: Date, free: UInt64)] = [:]
    private var knownCards: [Card] = []

    init(serial: String) { self.serial = serial }

    // MARK: adb 서버

    /// `given`은 --adb로 받은 위치. 부를 때마다 찾으므로 앱을 켜 둔 채 설치해도 된다.
    static func ensureServer(_ given: String?) throws {
        if (try? Socket.connect(port: port)) != nil { return }
        guard let adbPath = findAdb(given) else {
            throw Failure("기기와 통신하는 adb가 이 맥에 없습니다. 터미널에서 brew install --cask android-platform-tools 를 실행하거나, https://developer.android.com/tools/releases/platform-tools 에서 받아 푼 platform-tools 폴더를 \(appName) 앱 옆에 두세요. 설치하면 저절로 다시 찾습니다.")
        }
        let result = andrive.run(adbPath, ["start-server"], timeout: 15)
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

    /// 번호를 지정하면 그 기기만, 아니면 에뮬레이터와 무선 연결을 뺀 기기를 찾는다.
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
        guard missing.isEmpty else { throw Failure("이 기기의 안드로이드가 오래되어 쓸 수 없습니다: \(missing.sorted().joined(separator: ", "))") }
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
            if offline { throw Failure("기기 연결 끊김") }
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

    /// 경로에 바로 가기(심볼릭 링크)가 끼어 있으면 허용한 곳 밖을 건드리게 되므로 멈춘다.
    private static let refuseLinks = """
    for p in "$@"; do
        r=${p#/}; q=/${r%%/*}; r=${p#"$q"}
        while [ -n "$r" ]; do
            r=${r#/}; q=$q/${r%%/*}
            [ ! -L "$q" ] || { echo '바로 가기를 거치는 경로는 다루지 않음' >&2; exit 1; }
            case $r in */*) r=/${r#*/};; *) r=;; esac
        done
    done
    """

    /// 기기 경로는 명령에 바로 적지 않고 `paths`로 넘겨 "$1", "$2"로 쓴다. 그래야 허용된 경로인지 확인한다.
    @discardableResult
    func shell(_ command: String, _ paths: [String] = [], timeout: Int = 15) throws -> String {
        for path in paths { try Access.check(path, own: true) }
        let command = paths.isEmpty ? command : "set -- \(paths.map { Self.quote(Access.device($0)) }.joined(separator: " "))\n\(Self.refuseLinks)\n\(command)"
        return try withDevice("shell,v2,raw:\(command)", timeout: timeout) { socket in
            var output = Data(), errors = Data()
            while true {
                let header = try socket.read(5)
                let body = try socket.read(Int(header.littleEndian(UInt32.self, at: 1)))
                switch header[0] {
                case 1: output.append(body)
                case 2: errors.append(body)
                case 3:
                    guard body.first == 0 else {
                        throw Failure("기기 명령 실패: " + String(decoding: errors, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                    return String(decoding: output, as: UTF8.self)
                default: break
                }
            }
        }
    }

    /// 우리가 모르는 사이 기기에 생긴 파일은 덮어쓰지 않는다. 목적지가 폴더면 그 안으로 들어가 버리므로 역시 막는다.
    func move(_ source: String, to destination: String, replacing: Bool) throws {
        try shell("[ ! \(replacing ? "-d" : "-e") \"$2\" ] || { echo '같은 이름이 이미 있음' >&2; exit 1; }; mv -f -- \"$1\" \"$2\"", [source, destination])
    }

    // MARK: SD 카드

    struct Card: Codable, Equatable {
        let id: String, modified: UInt32, total, available: UInt64
        var name: String { Access.cardName(id) }
        var path: String { Access.storage + "/" + name }
    }

    /// 끼워져 있는 SD 카드. 카드가 답하지 않아도 내장 저장소는 계속 쓰도록, 읽지 못하면 앞서 읽은 것을 준다.
    func cards() -> [Card] {
        guard let text = try? shell("""
        cd /storage || exit 0
        for c in ????-????; do [ -d "$c" ] && echo "$c $(stat -c %Y -- "$c") $(stat -f -c '%S %b %a' -- "$c")"; done
        exit 0
        """, timeout: 5) else { return lock.sync { knownCards } }
        let cards = text.split(separator: "\n").compactMap { line -> Card? in
            let parts = line.split(separator: " "), numbers = parts.dropFirst().compactMap { UInt64($0) }
            guard numbers.count == 4, Access.isCardID(String(parts[0])) else { return nil }
            return Card(id: String(parts[0]), modified: UInt32(clamping: numbers[0]), total: numbers[1] * numbers[2], available: numbers[1] * numbers[3])
        }
        lock.sync { knownCards = cards }
        return cards
    }

    static let cardIsAway = "SD 카드가 빠져 있거나 응답하지 않습니다. 카드를 다시 끼운 뒤 해 주세요."

    /// 경로가 든 SD 카드가 빠져 있는지. 빠진 동안에는 그 안의 파일을 지우는 명령이 「없는 파일」로 성공하므로, 지웠다고 믿기 전에 본다.
    func isAway(_ path: String) -> Bool {
        let home = Access.home(path)
        return home != Access.storage && (try? stat(home)) == nil
    }

    /// 임시 파일을 지운다. 정말 지웠다고 믿을 수 있을 때만 true
    func discard(_ paths: String...) -> Bool { !isAway(paths[0]) && (try? shell("rm -f -- \"$@\"", paths)) != nil }

    // MARK: 남은 공간

    struct Space { let total: UInt64, available: UInt64 }

    func space(_ path: String) throws -> Space {
        let text = try shell("stat -f -c '%S %b %a' -- \"$1\"", [path])
        let numbers = text.split(whereSeparator: \.isWhitespace).compactMap { UInt64($0) }
        guard numbers.count == 3 else { throw Failure("기기의 남은 용량을 읽지 못함: \(text)") }
        return Space(total: numbers[0] * numbers[1], available: numbers[0] * numbers[2])
    }

    /// 보내기 직전에 넣을 저장소의 남은 공간을 본다. 함께 보내는 파일의 남은 크기도 뺀다.
    /// 작은 파일마다 묻지 않도록, 1GB 넘게 남으면 2초 안에 읽은 값을 쓴다.
    private func takeOff(_ size: UInt64, to path: String) throws -> Flight {
        let home = Access.home(path)
        if isAway(home) { throw Failure(Self.cardIsAway) } // 응답 없는 카드를 기다리느라 내장 저장소로 가는 전송까지 멈추지 않게, 잠그기 전에 본다.
        return try roomLock.sync {
            let need = flights.values.filter { $0.home == home }.reduce(size + size / 500 + 4_000_000) { $0 + $1.left }
            if let room = rooms[home], room.at.timeIntervalSinceNow > -2, room.free > need + 1_000_000_000 {} else {
                let free = try space(home).available
                rooms[home] = (Date(), free)
                guard free >= need else { throw Failure("\(home == Access.storage ? "기기" : "SD 카드")의 저장 공간이 모자랍니다. 남은 공간 \(sizeText(free)), 보낼 파일 \(sizeText(size))") }
            }
            let flight = Flight(home, size)
            flights[ObjectIdentifier(flight)] = flight
            return flight
        }
    }

    /// 보낸 내용이 기기의 저장 장치에 온전히 있는지 본다. 이 확인 전에는 저장했다고 알리거나 맥의 원본을 치우지 않는다.
    /// 공간이 모자라 쓰지 못한 뒷부분도 기기의 메모리에는 남아 있어, 크기와 해시만 보면 맞는 것처럼 보인다. 못 쓴 것은 fsync만 알려 준다.
    func verify(_ path: String, size: UInt64, digest: String) throws {
        try shell("""
        e=$(dd if=/dev/null of="$1" conv=notrunc,fsync 2>&1) || { echo "저장 장치에 다 쓰지 못함: ${e%%$'\\n'*}" >&2; exit 1; }
        [ "$(stat -c %s -- "$1")" = \(size) ] || { echo '기기에 도착한 크기가 다름' >&2; exit 1; }
        e=$(sha256sum < "$1") && [ "${e%% *}" = \(digest) ] || { echo '기기에 저장된 내용이 다름' >&2; exit 1; }
        """, [path], timeout: 60 + Int(size / 10_000_000))
    }

    // MARK: 파일 전송 규격

    private static func syncRequest(_ id: String, _ path: String) throws -> Data {
        let body = Data(path.utf8)
        guard body.count <= 1024 else { throw NFSStatus.nametoolong }
        return Data(id.utf8) + Data(littleEndian: UInt32(body.count)) + body
    }

    private static func failure(_ socket: Socket, _ length: UInt32) -> Failure {
        let text = (try? socket.read(Int(min(length, 4096)))).map { String(decoding: $0, as: UTF8.self) }
        return Failure("기기: \(text ?? "알 수 없는 오류")")
    }

    /// 허용된 경로인지, 바로 가기가 끼어 있지 않은지 확인한 뒤 같은 연결로 일을 한다. `body`는 기기가 아는 경로를 받는다.
    private func withFiles<T>(_ path: String, timeout: Int, _ body: (Socket, String) throws -> T) throws -> T {
        try Access.check(path, own: true)
        let path = Access.device(path), parts = Access.parts(path)
        var step = "/" + parts[1]
        let steps = try parts.dropFirst(2).map { part in
            step += "/" + part
            return try Self.syncRequest("LST2", step)
        }
        return try withDevice("sync:", timeout: timeout) { socket in
            try socket.write(steps.reduce(Data(), +))
            for _ in steps {
                let reply = try socket.read(72)
                guard reply.prefix(4) == Data("LST2".utf8) else { throw Failure("기기의 파일 정보 응답 형식 오류") }
                if reply.littleEndian(UInt32.self, at: 4) == 0, Entry(name: "", header: reply).isLink { throw Failure("바로 가기를 거치는 경로는 다루지 않습니다: \(path)") }
            }
            return try body(socket, path)
        }
    }

    /// 없으면 nil
    func stat(_ path: String) throws -> Entry? {
        try withFiles(path, timeout: 10) { socket, path in
            try socket.write(Self.syncRequest("STA2", path))
            let reply = try socket.read(72)
            guard reply.prefix(4) == Data("STA2".utf8) else { throw Failure("기기의 파일 정보 응답 형식 오류") }
            switch reply.littleEndian(UInt32.self, at: 4) {
            case 0: return Entry(name: "", header: reply)
            case 2: return nil
            case let code: throw Failure("파일 정보를 읽지 못함(\(code))")
            }
        }
    }

    func list(_ path: String) throws -> [Entry] {
        let entries: [Entry] = try withFiles(path, timeout: 10) { socket, path in
            try socket.write(Self.syncRequest("LIS2", path))
            var entries: [Entry] = []
            while true {
                let header = try socket.read(76)
                if header.prefix(4) == Data("DONE".utf8) { return entries }
                guard header.prefix(4) == Data("DNT2".utf8) else { throw Failure("기기의 목록 응답 형식 오류") }
                let name = try socket.read(Int(header.littleEndian(UInt32.self, at: 72)))
                guard header.littleEndian(UInt32.self, at: 4) == 0, let text = String(validatingUTF8: name.map { CChar(bitPattern: $0) } + [0]) else { continue }
                entries.append(Entry(name: text, header: header))
            }
        }
        // 규격이 「없는 폴더」와 「빈 폴더」에 같은 답을 주므로 한 번 더 확인한다.
        if entries.isEmpty, try stat(path)?.isDirectory != true { throw NFSStatus.noent }
        let inside = entries.filter { $0.name != "." && $0.name != ".." }
        guard path == Access.storage else { return inside }
        return inside.filter { Access.cardID($0.name) == nil } + cards().map { Entry(name: $0.name, mode: 0o040000, size: 0, mtime: $0.modified) }
    }

    /// 사용자에게 보여도 되는 파일과 폴더만
    func visible(_ path: String) throws -> [Entry] {
        try list(path).filter { ($0.isDirectory || $0.isFile) && Access.allows(path + "/" + $0.name) }
    }

    /// 크기를 미리 알릴 필요가 없는 조각 전송이라 4GB가 넘어도 된다. 기기가 받았다고 답해야 끝난다.
    /// 보낸 내용의 SHA-256을 준다. `verify`로 확인해야 저장된 것이다.
    func send(size: UInt64, to path: String, mtime: UInt32, read: (UInt64, Int) throws -> Data, progress: (UInt64) throws -> Void = { _ in }) throws -> String {
        let flight = try takeOff(size, to: path)
        defer { roomLock.sync { flights[ObjectIdentifier(flight)] = nil } }
        return try withFiles(path, timeout: 30) { socket, path in
            var hash = SHA256()
            try socket.write(Self.syncRequest("SEND", "\(path),\(0o100644)"))
            var offset: UInt64 = 0
            while offset < size {
                let data = try read(offset, Int(min(UInt64(Self.chunk), size - offset)))
                guard !data.isEmpty else { throw Failure("보내는 중에 파일이 짧아짐") }
                try socket.write(Data("DATA".utf8) + Data(littleEndian: UInt32(data.count)) + data)
                hash.update(data: data)
                offset += UInt64(data.count)
                roomLock.sync { flight.left = size - offset }
                try progress(offset)
            }
            try socket.write(Data("DONE".utf8) + Data(littleEndian: mtime))
            socket.setTimeout(180) // 큰 파일은 기기가 마지막 답을 늦게 준다. 케이블이 빠지면 goOffline이 바로 깨운다.
            let reply = try socket.read(8)
            guard reply.prefix(4) == Data("OKAY".utf8) else { throw Self.failure(socket, reply.littleEndian(UInt32.self, at: 4)) }
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        }
    }

    func receive(_ path: String, into sink: (Data) throws -> Void) throws {
        try withFiles(path, timeout: 15) { socket, path in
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
