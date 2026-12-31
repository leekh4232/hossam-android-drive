import Foundation

let usage = """
\(appName) \(appVersion): 안드로이드 기기의 파일을 Finder 폴더(~/hafs/Phone)로 보여 주는 앱
앱이 켜져 있으면 아래 명령은 앱의 연결을 함께 쓴다.

  andrive start --test-folder <이름>   /sdcard 바로 아래 시험 폴더 하나만 연결 (없으면 새로 만듦)
  andrive start --all                  /sdcard의 사진, 다운로드 등 전체 연결
  andrive status [--json]              기기에 저장이 끝났는지 보기
  andrive cancel                       전송 취소. 보내지 못한 파일은 맥에 남김
  andrive resend                       보내지 못해 맥에 남은 파일을 다시 보내기
  andrive stop                         남은 전송을 마치고 안전하게 꺼내기
  andrive stop --force                 멈췄을 때 강제로 꺼내기

  start에 더할 수 있는 것
    --hidden                           Finder에 보이지 않게 연결 (시험용)
    --no-mount                         연결하지 않고 서버만 켜기 (시험용)

  andrive login on|off|status          로그인할 때 앱 열기 (앱 안에 든 andrive로만)
  andrive app                          앱 창 열기. 시험할 때 --serial, --test-folder, --adb, --hidden과
                                       --appearance light|dark, --tab 기기|전송|"AI 활동"|설정, --test-answer yes|no(에뮬레이터만)를 더할 수 있음

연결하지 않고 바로 쓰는 명령 (경로는 /sdcard 기준, --json으로 기계가 읽는 출력)
시스템 파일과 앱 내부 파일(맨 위의 Android 폴더, 점으로 시작하는 이름)은 보이지 않고 다룰 수 없음
끼운 SD 카드는 맨 위의 「SD 카드 1234-ABCD」 같은 폴더로 보임. 카드 번호는 andrive ls로 확인

  andrive devices                      연결된 기기 목록
  andrive ls [폴더] [--limit N] [--offset N]
  andrive push <맥 파일>... <폴더>      기기에 넣기 (--overwrite: 같은 이름 덮어쓰기)
  andrive pull <경로>... <맥 폴더>      맥으로 가져오기 (--overwrite)
  andrive mkdir <폴더>
  andrive mv <경로> <새 경로>           이름 바꾸기와 옮기기
  andrive rm <경로>... --confirm        기기의 보관함으로 옮기기 (폴더는 --recursive도 필요)
  andrive trash                        보관함 보기
  andrive restore <묶음>                지운 것을 원래 자리로 되돌리기
  andrive empty [묶음] --confirm        보관함을 되돌릴 수 없게 비우기
  andrive mcp                          AI 프로그램이 쓰는 MCP 서버 (표준 입출력)

  모든 명령에 더할 수 있는 것
    --serial <기기 번호>                여러 대일 때 고르기 (에뮬레이터는 반드시 지정)
    --adb <adb 위치>
    --test-folder <이름>                시험 폴더 안에서만 동작

종료 코드: 0 성공, 1 실패, 2 잘못된 사용법, 3 삭제 확인 필요
"""

/// 값을 받는 옵션, 값이 없는 옵션, 나머지 인자로 나눈다.
struct Options {
    private static let valued: Set<String> = ["--test-folder", "--serial", "--adb", "--limit", "--offset", "--appearance", "--tab", "--test-answer"]
    private var values: [String: String] = [:]
    private var flags: Set<String> = []
    private(set) var rest: [String] = []

    init(_ arguments: [String], allowed: Set<String>) throws {
        var remaining = arguments[...]
        while let argument = remaining.popFirst() {
            if argument == "--" { rest += remaining; return }
            guard argument.hasPrefix("--") else { rest.append(argument); continue }
            guard allowed.union(["--test-folder", "--serial", "--adb"]).contains(argument) else { throw Failure("모르는 옵션: \(argument)", code: 2) }
            guard Self.valued.contains(argument) else { flags.insert(argument); continue }
            guard let value = remaining.popFirst() else { throw Failure("\(argument) 다음에 값이 필요합니다.", code: 2) }
            values[argument] = value
        }
    }

    subscript(_ name: String) -> String? { values[name] }
    func has(_ flag: String) -> Bool { flags.contains(flag) }
}

func findAdb(_ given: String?) -> String? {
    let beside = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().path ?? "."
    let besideApp = Bundle.main.bundleURL.deletingLastPathComponent().path
    let places = given.map { [URL(fileURLWithPath: $0).path] }
        ?? ["\(beside)/adb", "\(beside)/platform-tools/adb", "\(besideApp)/platform-tools/adb", "\(Mounter.home.path)/Library/Android/sdk/platform-tools/adb",
            "/opt/homebrew/bin/adb", "/usr/local/bin/adb"]
    return places.first { access($0, X_OK) == 0 && !isDirectory($0) }
}

func isDirectory(_ path: String) -> Bool {
    var directory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
}

func findPhone(_ serial: String?) throws -> Adb {
    var phones = try Adb.devices(serial: serial)
    for _ in 0..<5 where phones.isEmpty { // adb 서버를 막 켠 직후에는 기기가 조금 늦게 잡힌다.
        sleep(1)
        phones = try Adb.devices(serial: serial)
    }
    guard let phone = phones.first else { throw Failure("USB로 연결된 기기가 없습니다. USB 디버깅이 켜져 있는지, 가상 컴퓨터(Parallels 등)가 기기를 쓰고 있지 않은지 확인하세요.") }
    guard phones.count == 1 else { throw Failure("기기가 여러 대입니다. --serial로 고르세요: \(phones.map(\.serial).joined(separator: ", "))") }
    guard phone.state == "device" else {
        throw Failure(phone.state == "unauthorized" ? "기기 화면에서 「USB 디버깅 허용」을 누른 뒤 다시 실행하세요." : "기기가 준비되지 않았습니다(\(phone.state)).")
    }
    return try Adb.checked(phone.serial)
}

/// 시험 폴더는 이 앱이 만든 것만 쓴다. 표시 파일이 없는 폴더는 사용자의 폴더로 보고 거절한다.
func openTestFolder(_ name: String, _ adb: Adb) throws -> String {
    guard (1...64).contains(name.count), name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
        throw Failure("시험 폴더 이름에는 글자, 숫자, -, _만 쓸 수 있습니다.")
    }
    let path = Access.storage + "/" + name.precomposedStringWithCanonicalMapping
    try Access.check(path)
    let marker = path + "/\(Store.ownPrefix)test"
    if try adb.stat(path) == nil {
        // 표시 파일을 만들지 못했으면 빈 폴더를 남기지 않는다. 남기면 다음부터 사용자의 폴더로 보고 거절한다.
        try adb.shell("mkdir -- \"$1\" && { touch -- \"$2\" || { rmdir -- \"$1\"; false; }; }", [path, marker])
    }
    guard try adb.stat(marker) != nil else { throw Failure("기기에 이미 있는 폴더입니다. 다른 이름을 쓰세요: \(path)") }
    return path
}

func connect(_ options: Options) throws -> (Adb, root: String) {
    try Adb.ensureServer(options["--adb"])
    let adb = try findPhone(options["--serial"])
    return (adb, try options["--test-folder"].map { try openTestFolder($0, adb) } ?? Access.storage)
}

var signals: [DispatchSourceSignal] = []

/// 터미널을 닫거나 kill로 끝낼 때도 볼륨을 꺼낸 뒤 끝낸다.
func onQuitSignal(_ body: @escaping () -> Void) {
    signal(SIGPIPE, SIG_IGN)
    signals = [SIGINT, SIGTERM, SIGHUP].map { number in
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler(handler: body)
        source.resume()
        return source
    }
}

func start(_ arguments: [String]) throws -> Never {
    let options = try Options(arguments, allowed: ["--all", "--hidden", "--no-mount"])
    guard options.rest.isEmpty, (options["--test-folder"] != nil) != options.has("--all") else {
        throw Failure("--test-folder <이름>과 --all 가운데 하나를 고르세요.", code: 2)
    }
    guard getuid() != 0 else { throw Failure("sudo 없이 실행하세요.") }
    let hub = Hub(Hub.Config(adbPath: options["--adb"], serial: options["--serial"], hidden: options.has("--hidden"), mount: !options.has("--no-mount")))
    try Control.serve(hub.serve)
    raiseFileLimit()
    let (adb, root) = try connect(options)
    chdir("/")
    hub.onEnd = { _ in
        unlink(Control.path.path)
        exit(0)
    }
    try hub.open(adb, root: root)
    onQuitSignal { hub.eject(force: false) }
    hub.watchDevices()
    log("Finder에서 보려면 다른 터미널에서: open ~/hafs/Phone")
    dispatchMain()
}

func stop(force: Bool) throws {
    if let reply = Control.ask(Message(command: "stop", force: force), timeout: force ? 15 : 0) { return print(reply.text ?? reply.error ?? "") }
    guard force else { throw Failure("켜져 있지 않거나 응답이 없습니다. 볼륨이 남아 있으면 andrive stop --force를 쓰세요.") }
    let removed = Mounter.forceUnmount()
    if let text = try? String(contentsOf: Session.pidFile, encoding: .utf8), let pid = pid_t(text), pid > 1 {
        var name = [CChar](repeating: 0, count: 64)
        proc_name(pid, &name, UInt32(name.count))
        // 0.1.8까지의 실행 파일은 hafs다.
        if ["andrive", "hafs"].contains(String(cString: name)) { kill(pid, SIGKILL) }
    }
    guard removed else { throw Failure("강제로 꺼내지 못했습니다. 맥을 다시 시작하면 사라집니다.") }
    print("강제로 꺼냈습니다. 보내지 못한 파일이 있었다면 다음에 앱을 켤 때 여기로 옮깁니다: \(Unsent.folder.path)")
}

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    /// 앱에 묻는 명령의 옵션을 확인한다. 틀린 옵션을 무시하면 --force를 잘못 적은 stop이 끝없이 기다린다.
    func only(_ allowed: Set<String> = []) throws -> Options {
        let options = try Options(Array(arguments.dropFirst()), allowed: allowed)
        guard options.rest.isEmpty else { throw Failure("쓰지 않는 인자: \(options.rest.joined(separator: " "))", code: 2) }
        return options
    }
    switch arguments.first {
    case "start": try start(Array(arguments.dropFirst()))
    case "app": try startApp(Array(arguments.dropFirst()))
    case nil where Bundle.main.bundlePath.hasSuffix(".app") && getppid() == 1: try startApp([])
    case "status":
        let json = try only(["--json"]).has("--json"), (state, text) = Control.status()
        print(json ? String(decoding: (state ?? Snapshot()).json, as: UTF8.self) : text)
    case let name? where ["resend", "cancel"].contains(name):
        _ = try only()
        guard let reply = Control.ask(Message(command: name), timeout: 5) else { throw Failure("켜져 있지 않거나 응답이 없습니다.") }
        if let error = reply.error { throw Failure(error) }
        print(reply.text ?? "")
    case "stop": try stop(force: only(["--force"]).has("--force"))
    case "login": try LoginItem.command(Array(arguments.dropFirst()))
    case "__guard": Mounter.runGuard(arguments[1])
    case "mcp": try McpServer(only()).run()
    case let name? where Command.names.contains(name): exit(Command.run(name, Array(arguments.dropFirst())))
    case nil, "help", "--help": print(usage)
    case let name?: throw Failure("모르는 명령: \(name)\n\n\(usage)", code: 2)
    }
} catch {
    FileHandle.standardError.write(Data("\(plain(error))\n".utf8))
    exit((error as? Failure)?.code ?? 1)
}
