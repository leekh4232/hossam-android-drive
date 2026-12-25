import Foundation

let usage = """
휴대폰의 파일을 Finder 폴더(~/hafs/Phone)로 보여 주는 시제품

  hafs start --test-folder <이름>   /sdcard 바로 아래 시험 폴더 하나만 연결 (없으면 새로 만듦)
  hafs start --all                  /sdcard 전체 연결
  hafs status                       휴대폰에 저장이 끝났는지 보기
  hafs stop                         남은 전송을 마치고 안전하게 꺼내기
  hafs stop --force                 멈췄을 때 강제로 꺼내기

  start에 더할 수 있는 것: --serial <기기 번호>  --adb <adb 위치>
"""

struct Options {
    var testFolder: String?, all = false, serial: String?, adb: String?

    init(_ arguments: [String]) throws {
        var rest = arguments[...]
        func value(_ name: String) throws -> String {
            guard let value = rest.popFirst() else { throw Failure("\(name) 다음에 값이 필요합니다.") }
            return value
        }
        while let argument = rest.popFirst() {
            switch argument {
            case "--test-folder": testFolder = try value(argument)
            case "--all": all = true
            case "--serial": serial = try value(argument)
            case "--adb": adb = try value(argument)
            default: throw Failure("모르는 옵션: \(argument)\n\n\(usage)")
            }
        }
        guard (testFolder != nil) != all else { throw Failure("--test-folder <이름>과 --all 가운데 하나를 고르세요.") }
    }
}

func findAdb(_ given: String?) -> String? {
    let beside = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().path ?? "."
    let places = given.map { [URL(fileURLWithPath: $0).path] }
        ?? ["\(beside)/adb", "\(beside)/platform-tools/adb", "\(Mounter.home.path)/Library/Android/sdk/platform-tools/adb"]
    return places.first { access($0, X_OK) == 0 && !isDirectory($0) }
}

func isDirectory(_ path: String) -> Bool {
    var directory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
}

func findPhone(_ serial: String?) throws -> Adb {
    func matching() throws -> [(serial: String, state: String)] { try Adb.usbDevices().filter { serial == nil || $0.serial == serial } }
    var phones = try matching()
    for _ in 0..<5 where phones.isEmpty { // adb 서버를 막 켠 직후에는 휴대폰이 조금 늦게 잡힌다.
        sleep(1)
        phones = try matching()
    }
    guard let phone = phones.first else { throw Failure("USB로 연결된 휴대폰이 없습니다. USB 디버깅이 켜져 있는지 확인하세요.") }
    guard phones.count == 1 else { throw Failure("휴대폰이 여러 대입니다. --serial로 고르세요: \(phones.map(\.serial).joined(separator: ", "))") }
    guard phone.state == "device" else {
        throw Failure(phone.state == "unauthorized" ? "휴대폰 화면에서 「USB 디버깅 허용」을 누른 뒤 다시 실행하세요." : "휴대폰이 준비되지 않았습니다(\(phone.state)).")
    }
    let adb = Adb(serial: phone.serial)
    let missing = Set(["shell_v2", "stat_v2", "ls_v2"]).subtracting(try adb.features())
    guard missing.isEmpty else { throw Failure("이 휴대폰의 안드로이드가 오래되어 쓸 수 없습니다: \(missing.sorted().joined(separator: ", "))") }
    return adb
}

/// 시험 폴더는 hafs가 만든 것만 쓴다. 표시 파일이 없는 폴더는 주인의 폴더로 보고 거절한다.
func openTestFolder(_ name: String, _ adb: Adb) throws -> String {
    guard (1...64).contains(name.count), name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
        throw Failure("시험 폴더 이름에는 글자, 숫자, -, _만 쓸 수 있습니다.")
    }
    let path = "/sdcard/" + name.precomposedStringWithCanonicalMapping
    let marker = path + "/\(Store.ownPrefix)test"
    if try adb.stat(path) == nil {
        try adb.shell("mkdir -- \(Adb.quote(path)) && touch -- \(Adb.quote(marker))")
    }
    guard try adb.stat(marker) != nil else { throw Failure("휴대폰에 이미 있는 폴더입니다. 다른 이름을 쓰세요: \(path)") }
    return path
}

var signals: [DispatchSourceSignal] = []

func start(_ arguments: [String]) throws -> Never {
    let options = try Options(arguments)
    guard getuid() != 0 else { throw Failure("sudo 없이 실행하세요.") }
    guard Control.send("status", timeout: 5) == nil else { throw Failure("이미 켜져 있습니다. hafs status로 확인하세요.") }
    let adbPath = findAdb(options.adb)
    chdir("/")
    try Mounter.prepare()
    signal(SIGPIPE, SIG_IGN)
    try Adb.ensureServer(adbPath: adbPath)
    let adb = try findPhone(options.serial)
    let root = try options.testFolder.map { try openTestFolder($0, adb) } ?? "/sdcard"
    let session = try Session(adb: adb, root: root)
    try session.start()
    signals = [SIGINT, SIGTERM, SIGHUP].map { number in
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler { session.leave(session.stop(force: false)) }
        source.resume()
        return source
    }
    log("연결했습니다. 휴대폰의 \(root) → \(Mounter.point)")
    log("Finder에서 보려면 다른 터미널에서: open ~/hafs/Phone")
    dispatchMain()
}

func stop(force: Bool) throws {
    if let reply = Control.send(force ? "stop force" : "stop", timeout: force ? 15 : 0) { return print(reply) }
    guard force else { throw Failure("켜져 있지 않거나 응답이 없습니다. 볼륨이 남아 있으면 hafs stop --force를 쓰세요.") }
    let removed = Mounter.forceUnmount()
    if let text = try? String(contentsOf: Session.pidFile, encoding: .utf8), let pid = pid_t(text), pid > 1 {
        var name = [CChar](repeating: 0, count: 64)
        proc_name(pid, &name, UInt32(name.count))
        if String(cString: name) == "hafs" { kill(pid, SIGKILL) }
    }
    guard removed else { throw Failure("강제로 꺼내지 못했습니다. 맥을 다시 시작하면 사라집니다.") }
    print("강제로 꺼냈습니다. 보내지 못한 파일이 있었다면 임시 파일이 여기 남아 있습니다: \(Session.staging.path)")
}

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    switch arguments.first {
    case "start": try start(Array(arguments.dropFirst()))
    case "status": print(Control.send("status", timeout: 5) ?? "켜져 있지 않거나 응답이 없습니다.")
    case "stop": try stop(force: arguments.dropFirst().first == "--force")
    case "__guard": Mounter.runGuard()
    default: print(usage)
    }
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
