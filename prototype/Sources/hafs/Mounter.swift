import Foundation

/// 관리자 암호 없이 사용자 폴더에 마운트하고 꺼낸다.
/// hafs는 마운트한 폴더 안을 읽지 않는다. 자기 서버의 답을 자기가 기다리면 멈출 수 있다.
enum Mounter {
    static let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
    static let point = home.appendingPathComponent("hafs/Phone").path

    /// soft: 답이 없으면 끝없이 기다리지 않고 오류를 낸다. deadtimeout: 응답이 끊긴 볼륨을 macOS가 스스로 꺼낸다.
    /// mutejukebox: 「잠시 뒤 다시」라는 답을 응답 없음으로 세지 않는다. nfc: 맥이 보내는 한글 이름의 자모를 합친다.
    private static func options(port: UInt16, hidden: Bool) -> String {
        (["vers=3", "tcp", "inet", "port=\(port)", "mountport=\(port)", "soft", "intr", "timeo=50", "retrans=3", "retrycnt=0",
         "deadtimeout=10", "mutejukebox", "locallocks", "nonegnamecache", "actimeo=2", "rdirplus", "nfc", "noquota",
         "nosuid", "nodev", "noexec", "rsize=\(NFSServer.transfer)", "wsize=\(NFSServer.transfer)"] + (hidden ? ["nobrowse"] : [])).joined(separator: ",")
    }

    /// 응답을 기다리지 않는 방식으로 확인한다. 우리가 만든 볼륨(127.0.0.1의 NFS)만 센다.
    static var isMounted: Bool {
        var list: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&list, MNT_NOWAIT)
        guard count > 0 else { return true } // 확인하지 못했으면 꺼진 것으로 여기지 않는다.
        defer { free(list) }
        func text<T>(_ field: T) -> String { withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
        return (0..<Int(count)).contains {
            text(list![$0].f_mntonname) == point && text(list![$0].f_fstypename) == "nfs" && text(list![$0].f_mntfromname).hasPrefix("127.0.0.1:/")
        }
    }

    static func prepare() throws {
        guard !isMounted else { throw Failure("이미 \(point)에 연결된 볼륨이 있습니다. 먼저 hafs stop --force를 실행하세요.") }
        try FileManager.default.createDirectory(atPath: point, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try FileManager.default.contentsOfDirectory(atPath: point).isEmpty else { throw Failure("\(point) 폴더가 비어 있지 않아 연결하지 않았습니다.") }
        // 볼륨이 빠진 뒤 다른 프로그램이 이 빈 폴더에 쓰고 휴대폰에 넣은 줄 아는 일을 막는다.
        chmod(point, 0o500)
    }

    static func mount(port: UInt16, path: String, hidden: Bool) throws {
        let result = run("/sbin/mount", ["-t", "nfs", "-o", options(port: port, hidden: hidden), "127.0.0.1:\(path)", point], timeout: 20)
        guard result.status == 0, isMounted else { throw Failure("마운트하지 못했습니다: \(result.output)") }
    }

    /// 쓰는 프로그램이 있으면 실패한다. 꺼내지 못한 까닭을 돌려준다.
    static func unmount() -> String? {
        guard isMounted else { return nil }
        let result = run("/sbin/umount", [point], timeout: 40)
        return isMounted ? result.output : nil
    }

    @discardableResult
    static func forceUnmount() -> Bool {
        for (tool, arguments) in [("/sbin/umount", ["-f", point]), ("/usr/sbin/diskutil", ["unmount", "force", point])] where isMounted {
            _ = run(tool, arguments, timeout: 5)
        }
        return !isMounted
    }

    /// 본체가 어떤 까닭으로든 죽으면 볼륨을 강제로 꺼내는 작은 감시 프로세스.
    /// 본체가 쥔 파이프가 닫히는 것으로 죽음을 안다.
    static func startGuard() throws -> Pipe {
        let pipe = Pipe()
        let process = Process()
        process.executableURL = Bundle.main.executableURL
        process.arguments = ["__guard"]
        process.standardInput = pipe.fileHandleForReading
        try process.run()
        return pipe
    }

    static func runGuard() {
        [SIGINT, SIGTERM, SIGHUP].forEach { signal($0, SIG_IGN) }
        _ = FileHandle.standardInput.readDataToEndOfFile()
        for _ in 0..<5 where !forceUnmount() { sleep(1) }
    }
}
