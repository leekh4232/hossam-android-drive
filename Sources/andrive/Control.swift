import Foundation

/// 켜져 있는 앱(또는 `andrive start`)과 다른 프로세스가 한 줄에 하나씩 주고받는 말. 쓰지 않는 칸은 비운다.
struct Message: Codable {
    var command = ""
    var who: String?, title: String?, text: String?, action: String?
    var serial: String?, testFolder: String?, root: String?
    var force: Bool?, changed: Bool?, skipped: Int?
    var items: [String]?
    var transfer: Transfer?
    var state: Snapshot?
    var error: String?
    var code: Int32?
}

extension Socket {
    func send(_ message: Message) throws { try write(message.json + Data("\n".utf8)) }

    /// 상대가 닫았으면 nil
    func receive() -> Message? {
        var line = Data()
        while let byte = try? read(1), byte[0] != 10 { line.append(byte) }
        return try? JSONDecoder.standard.decode(Message.self, from: line)
    }

    /// 기다리지 않고, 상대가 연결을 닫았는지 본다.
    var isClosed: Bool {
        var byte: UInt8 = 0
        return recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT) == 0
    }
}

/// 명령줄, MCP, 앱이 만나는 통로. 본인만 열 수 있는 폴더에 둔다.
enum Control {
    static let path = Session.support.appendingPathComponent("control.sock")

    private static func withAddress(_ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return -1 }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.path.utf8) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    static func serve(_ answer: @escaping (Socket) -> Void) throws {
        try FileManager.default.createDirectory(at: Session.support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard connect() == nil else { throw Failure("이미 켜져 있습니다. andrive status로 확인하세요.") }
        unlink(path.path)
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard withAddress({ bind(listener, $0, $1) }) == 0, listen(listener, 16) == 0 else { throw Failure("제어 통로를 열지 못했습니다.") }
        Thread.detachNewThread {
            while true {
                let fd = accept(listener, nil, nil)
                guard fd >= 0 else { usleep(100_000); continue } // 파일 한도에 닿아 있는 동안 쉬지 않고 돌지 않는다.
                Thread.detachNewThread { answer(Socket(fd: fd)) }
            }
        }
    }

    /// 켜져 있지 않으면 nil
    static func connect() -> Socket? {
        let socket = Socket(fd: Darwin.socket(AF_UNIX, SOCK_STREAM, 0))
        return withAddress({ Darwin.connect(socket.fd, $0, $1) }) == 0 ? socket : nil
    }

    /// `andrive status`와 MCP가 함께 쓰는 답. 켜져 있지 않으면 `state`가 nil이다.
    static func status() -> (state: Snapshot?, text: String) {
        let reply = ask(Message(command: "status"), timeout: 5)
        return (reply?.state, reply?.text ?? reply?.error ?? "앱이 꺼져 있거나 응답이 없습니다.")
    }

    /// 켜져 있지 않거나 제한 시간 안에 답이 없으면 nil
    static func ask(_ message: Message, timeout: Int) -> Message? {
        guard let socket = connect() else { return nil }
        socket.setTimeout(timeout)
        try? socket.send(message)
        return socket.receive()
    }
}
