import Foundation

/// AI 프로그램이 `andrive mcp`로 실행하는 MCP 서버. 표준 입출력으로 한 줄에 메시지 하나씩 주고받는다.
/// 요청마다 판을 적는 2026-07-28 규격과, initialize로 시작하는 이전 규격을 모두 받는다.
final class McpServer {
    private static let modern = "2026-07-28"
    private static let legacy = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private static let versionKey = "io.modelcontextprotocol/protocolVersion"
    private static let info = ["name": "mallang-andrive", "title": appName, "version": appVersion]
    private static let instructions = """
    USB로 연결한 안드로이드 기기의 공유 저장소(/sdcard)를 다룬다. 경로는 DCIM/Camera처럼 /sdcard 기준이다. 끼운 SD 카드는 맨 위의 「SD 카드 1234-ABCD」 같은 폴더로 보인다. 내장 저장소와 SD 카드 사이로는 옮길 수 없다. 시스템 파일과 앱 내부 파일(맨 위의 Android 폴더, 점으로 시작하는 이름)은 보이지 않고 다룰 수 없다. \
    넣기와 가져오기가 성공으로 끝나면 저장까지 끝난 것이다. 지운 파일은 기기의 보관함에 남아 andrive_restore로 되돌릴 수 있다. \
    andrive_delete는 먼저 confirm 없이 불러 대상을 사용자에게 보여 주고, 사용자가 동의한 뒤에만 confirm: true로 다시 부른다. \
    삭제와 덮어쓰기는 앱 화면에서 사람이 한 번 더 확인하며, 그동안 도구의 답이 늦을 수 있다. 앱이 꺼져 있으면 실패한다.
    """

    private struct Tool {
        let name, title, description: String
        let properties: [String: [String: Any]]
        let required: [String]
        let output: [String: Any]
        var readOnly = false, destructive = false, idempotent = false
        let call: (Arguments) throws -> Encodable
    }

    /// 형식이 틀린 인자를 도구 오류로 알려 준다.
    private struct Arguments {
        let values: [String: Any]
        private func bad(_ name: String, _ kind: String) -> Failure { Failure("\(name)에는 \(kind)이 필요합니다.") }
        /// JSON의 1과 true는 Swift에서 서로 바뀌므로 원래 종류를 확인한다.
        private func isBoolean(_ value: Any) -> Bool { CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID() }
        func text(_ name: String) throws -> String {
            guard let value = values[name] as? String, !value.isEmpty else { throw bad(name, "빈칸이 아닌 문자열") }
            return value
        }
        func texts(_ name: String) throws -> [String] {
            guard let value = values[name] as? [String], !value.isEmpty, !value.contains("") else { throw bad(name, "하나 이상의 문자열 배열") }
            return value
        }
        func flag(_ name: String) throws -> Bool {
            guard let value = values[name] else { return false }
            guard isBoolean(value), let flag = value as? Bool else { throw bad(name, "true나 false 값") }
            return flag
        }
        func number(_ name: String, _ standard: Int, _ range: ClosedRange<Int>) throws -> Int {
            guard let value = values[name] else { return standard }
            guard !isBoolean(value), let number = value as? Int, range.contains(number) else { throw bad(name, "\(range.lowerBound)~\(range.upperBound)의 정수 값") }
            return number
        }
        /// 서버의 작업 폴더를 AI가 알 수 없으므로 맥 경로는 전체 경로만 받는다.
        func macPath(_ path: String) throws -> String {
            let path = NSString(string: path).expandingTildeInPath
            guard path.hasPrefix("/") else { throw Failure("맥의 경로는 /나 ~로 시작하는 전체 경로여야 합니다: \(path)") }
            return path
        }
    }

    private let options: Options
    private let output = NSLock()
    private let calls = DispatchGroup()
    private lazy var tools = makeTools()

    init(_ options: Options) { self.options = options }

    // MARK: 주고받기

    func run() {
        Leftovers.cleanOnSignal()
        while let line = readLine() {
            guard !line.allSatisfy(\.isWhitespace) else { continue }
            guard let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                reply(NSNull(), error: -32700, "JSON을 읽지 못함")
                continue
            }
            guard let id = message["id"] else { continue } // 알림에는 답하지 않는다.
            guard let method = message["method"] as? String else { reply(id, error: -32600, "method가 없음"); continue }
            handle(id, method, message["params"] as? [String: Any] ?? [:])
        }
        calls.wait() // 진행 중인 전송은 마치고 끝낸다.
    }

    private func handle(_ id: Any, _ method: String, _ params: [String: Any]) {
        if let version = (params["_meta"] as? [String: Any])?[Self.versionKey] as? String, version != Self.modern {
            return reply(id, error: -32022, "Unsupported protocol version", data: ["supported": [Self.modern] + Self.legacy, "requested": version])
        }
        switch method {
        case "server/discover":
            reply(id, ["supportedVersions": [Self.modern] + Self.legacy, "capabilities": ["tools": [String: Any]()], "instructions": Self.instructions,
                       "ttlMs": 3_600_000, "cacheScope": "public"])
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            reply(id, ["protocolVersion": Self.legacy.contains(asked) ? asked : Self.legacy[0], "capabilities": ["tools": [String: Any]()],
                       "serverInfo": Self.info, "instructions": Self.instructions])
        case "ping": reply(id, [:])
        case "tools/list": reply(id, ["tools": tools.map(describe), "ttlMs": 3_600_000, "cacheScope": "public"])
        case "tools/call":
            // 0.1.8까지의 도구 이름 hafs_*로 불러도 받는다.
            guard let name = (params["name"] as? String)?.replacingOccurrences(of: "hafs_", with: "andrive_", options: .anchored), let tool = tools.first(where: { $0.name == name }) else {
                return reply(id, error: -32602, "모르는 도구: \(params["name"] ?? "")")
            }
            let arguments = Arguments(values: params["arguments"] as? [String: Any] ?? [:])
            DispatchQueue.global().async(group: calls) { self.call(id, tool, arguments) } // 긴 전송 중에도 다른 요청에 답한다.
        default: reply(id, error: -32601, "모르는 method: \(method)")
        }
    }

    private func call(_ id: Any, _ tool: Tool, _ arguments: Arguments) {
        do {
            // 앱이 저장하는 바로 그 파일을 본다. 끄면 기기 목록과 상태도 알려 주지 않는다.
            guard Settings.load().allowAI else { throw Failure(Settings.aiIsOff) }
            if let unknown = arguments.values.keys.sorted().first(where: { tool.properties[$0] == nil }) {
                throw Failure("모르는 인자: \(unknown). 쓸 수 있는 인자: \(tool.properties.keys.sorted().joined(separator: ", "))")
            }
            let data = try tool.call(arguments).json
            reply(id, ["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]],
                       "structuredContent": try JSONSerialization.jsonObject(with: data), "isError": false])
        } catch {
            reply(id, ["content": [["type": "text", "text": plain(error)]], "isError": true])
        }
    }

    private func reply(_ id: Any, _ result: [String: Any]) {
        var result = result
        result["resultType"] = "complete"
        result["_meta"] = ["io.modelcontextprotocol/serverInfo": Self.info]
        emit(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func reply(_ id: Any, error code: Int, _ text: String, data: [String: Any]? = nil) {
        var error: [String: Any] = ["code": code, "message": text]
        error["data"] = data
        emit(["jsonrpc": "2.0", "id": id, "error": error])
    }

    private func emit(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes, .sortedKeys]) else { return }
        output.sync { FileHandle.standardOutput.write(data + Data("\n".utf8)) }
    }

    // MARK: 도구

    private func describe(_ tool: Tool) -> [String: Any] {
        ["name": tool.name, "title": tool.title, "description": tool.description,
         "inputSchema": ["type": "object", "properties": tool.properties, "required": tool.required, "additionalProperties": false] as [String: Any],
         "outputSchema": tool.output,
         "annotations": ["title": tool.title, "readOnlyHint": tool.readOnly, "destructiveHint": tool.destructive,
                         "idempotentHint": tool.idempotent, "openWorldHint": false] as [String: Any]]
    }

    private func use<T: Encodable>(_ title: String, changes: Bool = true, _ body: (Remote) throws -> T) throws -> T {
        try withRemote("AI", title, options, changes: changes, body)
    }

    private func makeTools() -> [Tool] {
        func string(_ text: String) -> [String: Any] { ["type": "string", "description": text] }
        func strings(_ text: String) -> [String: Any] { ["type": "array", "items": ["type": "string"], "minItems": 1, "description": text] }
        func flag(_ text: String) -> [String: Any] { ["type": "boolean", "default": false, "description": text] }
        func object(_ properties: [String: Any], optional: Set<String> = []) -> [String: Any] {
            ["type": "object", "properties": properties, "required": properties.keys.filter { !optional.contains($0) }.sorted()]
        }
        let text: [String: Any] = ["type": "string"], number: [String: Any] = ["type": "integer"], texts: [String: Any] = ["type": "array", "items": text]
        let phonePath = "기기 경로. /sdcard 기준(예: DCIM/Camera)이나 /sdcard로 시작하는 전체 경로"
        let transfer = object(["files": number, "bytes": number, "saved": texts, "skipped": texts, "skipped_count": number])
        let changed = object(["path": text])
        struct Devices: Encodable { let devices: [Remote.Device] }
        struct Batches: Encodable { let batches: [Trash.Batch] }
        struct Volume: Encodable { let connected: Bool; let waiting, unsent: Int; let status: String }

        return [
            Tool(name: "andrive_list_devices", title: "기기 목록",
                 description: "USB로 연결된 기기의 번호와 상태를 돌려준다. state가 device면 쓸 수 있고, unauthorized면 사용자가 기기 화면에서 USB 디버깅을 허용해야 한다.",
                 properties: [:], required: [], output: object(["devices": ["type": "array", "items": object(["serial": text, "state": text])]]),
                 readOnly: true, idempotent: true) { [options] _ in Devices(devices: try Remote.devices(options)) },
            Tool(name: "andrive_list_files", title: "폴더 보기",
                 description: "기기 폴더 하나의 파일과 폴더를 이름순으로 돌려준다. 하위 폴더 안은 보지 않는다. has_more가 true면 next_offset으로 이어서 부른다.",
                 properties: ["path": string("\(phonePath). 없으면 맨 위 폴더"),
                              "limit": ["type": "integer", "minimum": 1, "maximum": 1000, "default": 100, "description": "한 번에 받을 개수"],
                              "offset": ["type": "integer", "minimum": 0, "default": 0, "description": "건너뛸 개수"]],
                 required: [],
                 output: object(["path": text, "total": number, "offset": number, "has_more": ["type": "boolean"], "next_offset": number,
                                 "items": ["type": "array", "items": object(["name": text, "path": text, "type": ["type": "string", "enum": ["file", "folder"]], "size": number, "modified": text], optional: ["size"])]],
                                optional: ["next_offset"]),
                 readOnly: true, idempotent: true) { arguments in
                let path = try arguments.values["path"] == nil ? "" : arguments.text("path")
                let limit = try arguments.number("limit", 100, 1...1000), offset = try arguments.number("offset", 0, 0...Int.max)
                return try self.use("「\(path.isEmpty ? "맨 위" : path)」 폴더 보기", changes: false) { try $0.list(path, limit: limit, offset: offset) }
            },
            Tool(name: "andrive_push", title: "기기에 넣기",
                 description: "맥의 파일이나 폴더를 기기의 이미 있는 폴더 안에 넣는다. 성공으로 끝나면 기기에 저장까지 끝난 것이다. 같은 이름이 있으면 overwrite가 없는 한 실패한다. 여러 개 중 하나가 실패하면 멈추며, 앞서 넣은 것은 남는다. 폴더 안의 숨은 항목과 바로 가기는 빼고 skipped로 알려 준다. 뺀 것이 있으면 사용자에게 알린다.",
                 properties: ["mac_paths": strings("맥 파일이나 폴더의 전체 경로 (예: ~/Downloads/a.pdf)"), "phone_folder": string("\(phonePath). 이미 있는 폴더"),
                              "overwrite": flag("같은 이름의 파일을 덮어쓸지. 사용자가 동의했을 때만 true")],
                 required: ["mac_paths", "phone_folder"], output: transfer, destructive: true) { arguments in
                let paths = try arguments.texts("mac_paths").map(arguments.macPath), folder = try arguments.text("phone_folder"), overwrite = try arguments.flag("overwrite")
                return try self.use("\(paths.count)개를 「\(folder)」에 넣기") { try $0.push(paths, to: folder, overwrite: overwrite) }
            },
            Tool(name: "andrive_pull", title: "맥으로 가져오기",
                 description: "기기의 파일이나 폴더를 맥의 이미 있는 폴더 안으로 복사한다. 기기의 원본은 그대로다. 같은 이름이 있으면 overwrite가 없는 한 실패한다.",
                 properties: ["phone_paths": strings(phonePath), "mac_folder": string("받을 맥 폴더의 전체 경로 (예: ~/Downloads)"),
                              "overwrite": flag("맥의 같은 이름 파일을 덮어쓸지. 사용자가 동의했을 때만 true")],
                 required: ["phone_paths", "mac_folder"], output: transfer, destructive: true) { arguments in
                let paths = try arguments.texts("phone_paths"), folder = try arguments.macPath(arguments.text("mac_folder")), overwrite = try arguments.flag("overwrite")
                return try self.use("\(paths.count)개를 맥으로 가져오기", changes: false) { try $0.pull(paths, to: folder, overwrite: overwrite) }
            },
            Tool(name: "andrive_make_folder", title: "새 폴더",
                 description: "기기에 폴더 하나를 만든다. 상위 폴더가 있어야 하고, 같은 이름이 있으면 실패한다.",
                 properties: ["path": string(phonePath)], required: ["path"], output: changed) { arguments in
                let path = try arguments.text("path")
                return try self.use("새 폴더 「\(path)」") { try $0.makeFolder(path) }
            },
            Tool(name: "andrive_move", title: "이름 바꾸기와 옮기기",
                 description: "기기의 파일이나 폴더 이름을 바꾸거나 옮긴다. new_path가 이미 있는 폴더면 그 안으로 옮긴다. 같은 이름을 덮어쓰지 않고 실패한다.",
                 properties: ["path": string(phonePath), "new_path": string("새 이름까지 적은 기기 경로 (예: DCIM/새 이름.jpg)")],
                 required: ["path", "new_path"], output: changed) { arguments in
                let path = try arguments.text("path"), target = try arguments.text("new_path")
                return try self.use("「\(path)」을 「\(target)」으로 옮기기") { try $0.move(path, to: target) }
            },
            Tool(name: "andrive_delete", title: "삭제",
                 description: "기기의 파일이나 폴더를 보관함으로 옮긴다. andrive_restore로 되돌릴 수 있다. confirm 없이 부르면 지우지 않고 대상과 파일 수를 오류로 알려 준다. 그 내용을 사용자에게 보여 주고 동의를 받은 뒤에만 confirm: true로 부른다. 그러면 앱 화면에서 사람이 한 번 더 확인한다.",
                 properties: ["paths": strings(phonePath), "recursive": flag("폴더를 안의 파일까지 지울지"), "confirm": flag("사용자가 이 대상의 삭제에 동의했을 때만 true")],
                 required: ["paths"], output: object(["deleted": texts, "files": number]), destructive: true) { arguments in
                let paths = try arguments.texts("paths"), recursive = try arguments.flag("recursive"), confirm = try arguments.flag("confirm")
                return try self.use("\(paths.count)개 삭제\(confirm ? "" : " 대상 확인")", changes: confirm) { try $0.delete(paths, recursive: recursive, confirm: confirm) }
            },
            Tool(name: "andrive_list_deleted", title: "보관함 보기",
                 description: "지운 파일을 보관한 묶음을 새것부터 돌려준다. 묶음의 id를 andrive_restore에 쓴다. 보관함을 비우는 일은 사람이 앱에서 한다.",
                 properties: [:], required: [],
                 output: object(["batches": ["type": "array", "items": object(["id": text, "date": text, "title": text, "files": number, "bytes": number])]]),
                 readOnly: true, idempotent: true) { _ in Batches(batches: try self.use("보관함 보기", changes: false) { try $0.trash.list() }) },
            Tool(name: "andrive_restore", title: "지운 것 되돌리기",
                 description: "보관함의 묶음 하나를 원래 자리로 되돌린다. 그 자리에 같은 이름이 있거나 시스템 폴더에 있던 것이면 보관함에 남기고, kept로 알려 준다.",
                 properties: ["id": string("andrive_list_deleted가 돌려준 묶음의 id")], required: ["id"],
                 output: object(["restored": ["type": "boolean"], "kept": texts])) { arguments in
                let id = try arguments.text("id")
                return try self.use("지운 것 되돌리기") { try $0.trash.restore(id) }
            },
            Tool(name: "andrive_volume_status", title: "Finder 볼륨 상태",
                 description: "Finder에 연결한 볼륨(~/hafs/Phone)이 켜져 있는지, Finder로 넣은 파일이 기기에 모두 저장됐는지 알려 준다. 케이블을 뽑아도 되는지 볼 때 쓴다. waiting은 보내는 중이거나 기다리는 파일 수, unsent는 보내지 못해 맥에 남은 파일 수다. unsent를 다시 보내는 일은 사용자가 앱의 「이어서 보내기」나 hafs resend로 한다.",
                 properties: [:], required: [], output: object(["connected": ["type": "boolean"], "waiting": number, "unsent": number, "status": text]), readOnly: true, idempotent: true) { _ in
                let (state, text) = Control.status()
                return Volume(connected: state?.isOpen == true, waiting: state?.progress.waiting ?? 0, unsent: state?.unsent ?? 0, status: text)
            },
        ]
    }
}
