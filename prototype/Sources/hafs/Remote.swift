import Foundation

/// 마운트하지 않고 휴대폰의 파일을 바로 다루는 일. 명령줄과 MCP가 함께 쓴다.
struct Remote {
    let adb: Adb
    let root: String
    /// 전송이 나아갈 때마다 부른다. 오류를 던지면 전송을 멈춘다.
    var report: (Transfer) throws -> Void = { _ in }
    /// 지우거나 덮어쓰기 전에 묻는다. 거절이면 오류를 던진다. nil이면 묻지 않는다.
    var approve: ((_ title: String, _ detail: String, _ action: String, _ items: [String]) throws -> Void)?

    struct Device: Encodable { let serial, state: String }
    struct Item: Encodable { let name, path, type: String; let size: UInt64?; let modified: String }
    struct Listing: Encodable { let path: String; let total, offset: Int; let has_more: Bool; let next_offset: Int?; let items: [Item] }
    struct Copied: Encodable { let files: Int; let bytes: UInt64; let saved, skipped: [String] }
    struct Changed: Encodable { let path: String }
    struct Deleted: Encodable { let deleted: [String]; let files: Int; let restorable: Bool }

    // MARK: 경로

    /// 「DCIM/a.jpg」와 「/sdcard/DCIM/a.jpg」를 모두 받는다. 정한 폴더 밖으로는 나가지 못한다.
    private func full(_ path: String) throws -> String {
        var path = path.precomposedStringWithCanonicalMapping
        if path.hasPrefix("/") {
            guard path == root || path.hasPrefix(root + "/") else { throw Failure("\(root) 밖의 경로는 쓸 수 없습니다: \(path)", code: 2) }
            path = String(path.dropFirst(root.count))
        }
        let parts = path.split(separator: "/").filter { $0 != "." }
        guard !parts.contains("..") else { throw Failure("경로에 ..을 쓸 수 없습니다: \(path)", code: 2) }
        return ([root] + parts.map(String.init)).joined(separator: "/")
    }

    private func existing(_ path: String) throws -> (path: String, entry: Adb.Entry) {
        let full = try full(path)
        // 휴대폰의 이름이 자모가 나뉜 모양이면 받은 그대로도 찾아본다.
        for candidate in [full, full.decomposedStringWithCanonicalMapping] {
            if let entry = try adb.stat(candidate) { return (candidate, entry) }
        }
        throw Failure("휴대폰에 없습니다: \(path). ls로 상위 폴더를 확인하세요.")
    }

    private func folder(_ path: String) throws -> String {
        let (full, entry) = try existing(path)
        guard entry.isDirectory else { throw Failure("폴더가 아닙니다: \(path)") }
        return full
    }

    private func name(_ path: String) -> String { String(path.split(separator: "/").last ?? "") }
    private func parent(_ path: String) -> String { String(path.prefix(upTo: path.lastIndex(of: "/")!)) }

    private func checkName(_ path: String) throws {
        guard (try? Store.validName(name(path))) != nil else { throw Failure("휴대폰에 쓸 수 없는 이름입니다(\" * : < > ? \\ | 금지, 255바이트까지): \(name(path))") }
    }

    private func checkNotRoot(_ path: String) throws {
        guard path != root else { throw Failure("맨 위 폴더는 바꾸거나 지울 수 없습니다.") }
    }

    // MARK: 보기

    private func children(_ folder: String) throws -> [Adb.Entry] {
        try adb.list(folder).filter { $0.name != "." && $0.name != ".." && !$0.name.hasPrefix(Store.ownPrefix) }
    }

    func list(_ path: String, limit: Int, offset: Int) throws -> Listing {
        let folder = try folder(path)
        let time = ISO8601DateFormatter()
        let entries = try children(folder).sorted { $0.name < $1.name }
        let page = entries.dropFirst(offset).prefix(limit)
        let end = offset + page.count
        return Listing(path: folder, total: entries.count, offset: offset, has_more: end < entries.count, next_offset: end < entries.count ? end : nil, items: page.map {
            Item(name: $0.name, path: folder + "/" + $0.name, type: $0.isDirectory ? "folder" : $0.isFile ? "file" : "other",
                 size: $0.isFile ? $0.size : nil, modified: time.string(from: Date(timeIntervalSince1970: TimeInterval($0.mtime))))
        })
    }

    // MARK: 넣기와 가져오기

    func push(_ sources: [String], to target: String, overwrite: Bool) throws -> Copied {
        let folder = try folder(target)
        if overwrite, approve != nil {
            try askToReplace(try sources.flatMap { try replaced(URL(fileURLWithPath: $0), in: folder) }, where: "휴대폰")
        }
        var result = Tally()
        for source in sources { try push(URL(fileURLWithPath: source), into: folder, overwrite, &result) }
        try adb.shell("sync", timeout: 120)
        return result.copied
    }

    private func askToReplace(_ paths: [String], where place: String) throws {
        guard !paths.isEmpty else { return }
        try approve?("AI가 \(place)의 파일 \(paths.count)개를 덮어쓰려고 합니다", "덮어쓰면 원래 내용은 되돌릴 수 없습니다.", "\(paths.count)개 덮어쓰기", paths)
    }

    /// 넣으면 덮어쓰게 될 휴대폰의 파일
    private func replaced(_ source: URL, in folder: String) throws -> [String] {
        let path = folder + "/" + source.lastPathComponent.precomposedStringWithCanonicalMapping
        guard let old = try adb.stat(path) else { return [] }
        guard old.isDirectory, isDirectory(source.path) else { return [path] }
        return try FileManager.default.contentsOfDirectory(atPath: source.path).flatMap { try replaced(source.appendingPathComponent($0), in: path) }
    }

    /// 휴대폰에서 가져오면 덮어쓰게 될 맥의 파일
    private func replaced(_ path: String, _ entry: Adb.Entry, in folder: URL) throws -> [String] {
        let target = folder.appendingPathComponent(name(path).precomposedStringWithCanonicalMapping)
        guard FileManager.default.fileExists(atPath: target.path) else { return [] }
        guard entry.isDirectory else { return [target.path] }
        return try children(path).flatMap { try replaced(path + "/" + $0.name, $0, in: target) }
    }

    /// 보내지 못해 맥에 남긴 파일 하나를 원래 자리에 넣는다. 같은 이름이 있으면 「이름 2」처럼 바꾸어 둘 다 남긴다.
    func resend(_ file: URL, to relative: String, progress: @escaping (Transfer) -> Void) throws {
        let folder = parent(try full(relative))
        try adb.shell("mkdir -p -- \(Adb.quote(folder))")
        let base = file.deletingPathExtension().lastPathComponent, dot = file.pathExtension.isEmpty ? "" : "." + file.pathExtension
        var name = file.lastPathComponent, number = 2
        while try adb.stat(folder + "/" + name.precomposedStringWithCanonicalMapping) != nil { name = "\(base) \(number)\(dot)"; number += 1 }
        var remote = self, result = Tally()
        remote.report = progress
        try remote.push(file, into: folder, as: name, false, &result)
        try adb.shell("sync", timeout: 120)
    }

    private struct Tally {
        var bytes: UInt64 = 0, saved: [String] = [], skipped: [String] = []
        var copied: Copied { Copied(files: saved.count, bytes: bytes, saved: Array(saved.prefix(50)), skipped: Array(skipped.prefix(50))) }
    }

    private func push(_ source: URL, into folder: String, as name: String? = nil, _ overwrite: Bool, _ result: inout Tally) throws {
        let path = folder + "/" + (name ?? source.lastPathComponent).precomposedStringWithCanonicalMapping
        var info = stat()
        guard lstat(source.path, &info) == 0 else { throw Failure("맥에 없는 파일입니다: \(source.path)") }
        let kind = info.st_mode & S_IFMT
        guard kind == S_IFREG || kind == S_IFDIR, !Store.isJunk(source.lastPathComponent) else { return result.skipped.append(source.path) }
        try checkName(path)
        let old = try adb.stat(path)
        if kind == S_IFDIR {
            if let old, !old.isDirectory { throw Failure("같은 이름의 파일이 휴대폰에 있습니다: \(path)") }
            if old == nil { try adb.shell("mkdir -- \(Adb.quote(path))") }
            for name in try FileManager.default.contentsOfDirectory(atPath: source.path).sorted() {
                try push(source.appendingPathComponent(name), into: path, overwrite, &result)
            }
            return
        }
        guard old == nil || overwrite else { throw Failure("같은 이름이 휴대폰에 이미 있습니다: \(path). 덮어쓰려면 overwrite를 지정하세요.") }
        let file = try FileHandle(forReadingFrom: source)
        defer { try? file.close() }
        let size = UInt64(info.st_size)
        let part = "\(folder)/\(Store.ownPrefix)\(randomHex(8)).part"
        do {
            try adb.send(size: size, to: part, mtime: UInt32(clamping: info.st_mtimespec.tv_sec), read: { _, count in try file.read(upToCount: count) ?? Data() }, progress: reporter(path, size))
            guard try adb.stat(part)?.size == size else { throw Failure("휴대폰에 도착한 크기가 다릅니다: \(path)") }
            try adb.move(part, to: path, replacing: overwrite)
        } catch {
            _ = try? adb.shell("rm -f -- \(Adb.quote(part))")
            throw error
        }
        result.bytes += size
        result.saved.append(path)
    }

    func pull(_ paths: [String], to target: String, overwrite: Bool) throws -> Copied {
        let folder = URL(fileURLWithPath: target)
        guard isDirectory(folder.path) else { throw Failure("맥에 없는 폴더입니다: \(folder.path)") }
        var result = Tally()
        let found = try paths.map { try existing($0) }
        if overwrite, approve != nil { try askToReplace(try found.flatMap { try replaced($0.path, $0.entry, in: folder) }, where: "맥") }
        for (path, entry) in found { try pull(path, entry, into: folder, overwrite, &result) }
        return result.copied
    }

    private func pull(_ path: String, _ entry: Adb.Entry, into folder: URL, _ overwrite: Bool, _ result: inout Tally) throws {
        let target = folder.appendingPathComponent(name(path).precomposedStringWithCanonicalMapping)
        let exists = FileManager.default.fileExists(atPath: target.path)
        if entry.isDirectory {
            if !exists { try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false) }
            guard isDirectory(target.path) else { throw Failure("같은 이름의 파일이 맥에 있습니다: \(target.path)") }
            for child in try children(path) {
                try pull(path + "/" + child.name, child, into: target, overwrite, &result)
            }
            return
        }
        guard entry.isFile else { return result.skipped.append(path) }
        guard !exists || (overwrite && !isDirectory(target.path)) else { throw Failure("같은 이름이 맥에 이미 있습니다: \(target.path). 덮어쓰려면 overwrite를 지정하세요.") }
        let part = try LocalFile(in: folder, prefix: Store.ownPrefix)
        var size: UInt64 = 0
        let report = reporter(path, entry.size)
        try adb.receive(path) { data in
            try part.write(data, offset: size)
            size += UInt64(data.count)
            try report(size)
        }
        guard size == entry.size else { throw Failure("받은 크기가 다릅니다. 받는 동안 휴대폰에서 바뀌었을 수 있습니다: \(path)") }
        try part.moveOut(to: target, mtime: Date(timeIntervalSince1970: TimeInterval(entry.mtime)), overwrite: overwrite)
        result.bytes += size
        result.saved.append(target.path)
    }

    /// 0.2초에 한 번만 알린다.
    private func reporter(_ path: String, _ size: UInt64) -> (UInt64) throws -> Void {
        var last = Date.distantPast
        return { done in
            guard last.timeIntervalSinceNow < -0.2 else { return }
            last = Date()
            try report(Transfer(id: path, name: name(path), state: .run, done: done, size: size))
        }
    }

    // MARK: 바꾸기

    func makeFolder(_ path: String) throws -> Changed {
        let path = try full(path)
        try checkNotRoot(path)
        try checkName(path)
        guard try adb.stat(path) == nil else { throw Failure("같은 이름이 이미 있습니다: \(path)") }
        guard try adb.stat(parent(path))?.isDirectory == true else { throw Failure("상위 폴더가 없습니다: \(parent(path))") }
        try adb.shell("mkdir -- \(Adb.quote(path))")
        return Changed(path: path)
    }

    func move(_ path: String, to target: String) throws -> Changed {
        let source = try existing(path).path
        var target = try full(target)
        try checkNotRoot(source)
        let found = try adb.stat(target)
        let sameName = source.lowercased() == target.lowercased() // 대소문자만 바꾸면 자기 자신이 보인다.
        if found?.isDirectory == true && !sameName { target += "/" + name(source) } // 있는 폴더를 고르면 그 안으로 옮긴다.
        try checkName(target)
        guard !(target + "/").hasPrefix(source + "/") else { throw Failure("자기 자신이나 자기 안으로는 옮길 수 없습니다: \(target)") }
        if sameName {
            let middle = "\(parent(source))/\(Store.ownPrefix)\(randomHex(8))"
            try adb.move(source, to: middle, replacing: false)
            do { try adb.move(middle, to: target, replacing: false) } catch {
                try? adb.move(middle, to: source, replacing: false)
                throw error
            }
        } else {
            guard try adb.stat(target) == nil else { throw Failure("같은 이름이 이미 있습니다: \(target)") }
            try adb.move(source, to: target, replacing: false)
        }
        return Changed(path: target)
    }

    /// 휴대폰의 보관함으로 옮긴다. 확인 없이 부르면 무엇이 지워질지 알려 주고 멈춘다.
    func delete(_ paths: [String], recursive: Bool, confirm: Bool) throws -> Deleted {
        let targets = try paths.map { try existing($0) }
        var files = 0
        for (path, entry) in targets {
            try checkNotRoot(path)
            guard entry.isDirectory else { files += 1; continue }
            guard recursive else { throw Failure("폴더입니다: \(path). 안의 파일까지 지우려면 recursive를 지정하세요.") }
            files += Int(try adb.shell("find \(Adb.quote(path)) -type f | wc -l", timeout: 60).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        }
        guard confirm else {
            throw Failure("지우지 않았습니다. 지우려면 confirm이 필요합니다. 대상: \(targets.map(\.path).joined(separator: ", ")) (파일 \(files)개)", code: 3)
        }
        let restorable = targets.allSatisfy { trash.keeps($0.path) }
        try approve?("AI가 파일 \(files)개를 삭제하려고 합니다", restorable ? "휴대폰의 보관함으로 옮깁니다. 비우기 전까지 되돌릴 수 있습니다." : "앱 전용 폴더의 파일은 보관하지 않고 바로 지웁니다. 되돌릴 수 없습니다.", "\(files)개 삭제", targets.map(\.path))
        let trash = trash
        for (path, _) in targets { try trash.take(path, timeout: 300) }
        return Deleted(deleted: targets.map(\.path), files: files, restorable: restorable)
    }

    var trash: Trash { Trash(adb: adb, root: root) }
}

extension Encodable {
    var json: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try! encoder.encode(self)
    }
}

extension JSONDecoder {
    static var standard: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// 사람과 스크립트가 쓰는 명령줄
enum Command {
    static let names: Set<String> = ["devices", "ls", "push", "pull", "mkdir", "mv", "rm", "trash", "restore", "empty"]

    private struct Problem: Encodable { let error: String; let code: Int32 }

    static func run(_ name: String, _ arguments: [String]) -> Int32 {
        let json = arguments.prefix { $0 != "--" }.contains("--json")
        func show(_ value: Encodable, _ text: String) { print(json ? String(decoding: value.json, as: UTF8.self) : text) }
        do {
            let extra: Set<String> = switch name {
            case "ls": ["--limit", "--offset"]
            case "push", "pull": ["--overwrite"]
            case "rm": ["--confirm", "--recursive"]
            case "empty": ["--confirm"]
            default: []
            }
            let options = try Options(arguments, allowed: extra.union(["--json"]))
            var rest = options.rest
            func need(_ range: ClosedRange<Int>) throws {
                guard range.contains(rest.count) else { throw Failure("인자 수가 맞지 않습니다.\n\n\(usage)", code: 2) }
            }
            func number(_ flag: String, _ standard: Int) throws -> Int {
                guard let text = options[flag] else { return standard }
                guard let value = Int(text), value >= 0 else { throw Failure("\(flag)에는 0 이상의 수가 필요합니다.", code: 2) }
                return value
            }
            if name == "devices" {
                try need(0...0)
                let devices = try Remote.devices(options)
                show(devices, devices.map { "\($0.serial)\t\($0.state)" }.joined(separator: "\n"))
                return 0
            }
            switch name {
            case "ls", "empty": try need(0...1)
            case "trash": try need(0...0)
            case "mkdir", "restore": try need(1...1)
            case "mv": try need(2...2)
            case "rm": try need(1...Int.max)
            default: try need(2...Int.max)
            }
            func use<T: Encodable>(changes: Bool = true, _ body: (Remote) throws -> T) throws -> T {
                try withRemote("명령", ([name] + options.rest.filter { !$0.isEmpty }).joined(separator: " "), options, changes: changes, body)
            }
            switch name {
            case "ls":
                let (limit, offset) = try (number("--limit", .max), number("--offset", 0))
                let listing = try use(changes: false) { try $0.list(rest.first ?? "", limit: limit, offset: offset) }
                show(listing, listing.items.map { "\($0.modified)  \($0.size.map(sizeText) ?? "-")\t\($0.name)\($0.type == "folder" ? "/" : "")" }.joined(separator: "\n"))
            case "push", "pull":
                let target = rest.removeLast(), overwrite = options.has("--overwrite")
                let result = try name == "push" ? use { try $0.push(rest, to: target, overwrite: overwrite) }
                                                : use(changes: false) { try $0.pull(rest, to: target, overwrite: overwrite) }
                show(result, "\(result.files)개 저장 (\(sizeText(result.bytes)))" + (result.skipped.isEmpty ? "" : ", 건너뜀: \(result.skipped.joined(separator: ", "))"))
            case "mkdir", "mv":
                let result = try use { try name == "mkdir" ? $0.makeFolder(rest[0]) : $0.move(rest[0], to: rest[1]) }
                show(result, result.path)
            case "trash":
                let batches = try use(changes: false) { try $0.trash.list() }
                show(batches, batches.map { "\($0.id)\t\($0.files)개 \(sizeText($0.bytes))\t\($0.title)" }.joined(separator: "\n"))
            case "restore":
                let result = try use { try $0.trash.restore(rest[0]) }
                show(result, result.restored ? "되돌렸습니다." : "같은 이름이 있어 보관함에 남긴 것: \(result.kept.joined(separator: ", "))")
            case "empty":
                guard options.has("--confirm") else { throw Failure("비우지 않았습니다. 되돌릴 수 없으므로 --confirm이 필요합니다.", code: 3) }
                let done = try use { remote -> [String: Bool] in try remote.trash.empty(rest.first); return ["emptied": true] }
                show(done, "보관함을 비웠습니다.")
            default:
                let result = try use { try $0.delete(rest, recursive: options.has("--recursive"), confirm: options.has("--confirm")) }
                show(result, "파일 \(result.files)개를 " + (result.restorable ? "보관함으로 옮겼습니다. 보려면 hafs trash" : "지웠습니다. 앱 전용 폴더라 되돌릴 수 없는 것이 있습니다."))
            }
            return 0
        } catch {
            let code = (error as? Failure)?.code ?? 1
            if json { print(String(decoding: Problem(error: "\(error)", code: code).json, as: UTF8.self)) }
            else { FileHandle.standardError.write(Data("\(error)\n".utf8)) }
            return code
        }
    }
}

extension Remote {
    static func devices(_ options: Options) throws -> [Device] {
        try Adb.ensureServer(adbPath: findAdb(options["--adb"]))
        return try Adb.devices(serial: options["--serial"]).map { Device(serial: $0.serial, state: $0.state) }
    }
}
