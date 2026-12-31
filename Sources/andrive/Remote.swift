import Foundation

/// 마운트하지 않고 기기의 파일을 바로 다루는 일. 명령줄과 MCP가 함께 쓴다.
struct Remote {
    let adb: Adb
    let root: String
    /// 전송이 나아갈 때마다 부른다. 오류를 던지면 전송을 멈춘다.
    var report: (Transfer) throws -> Void = { _ in }
    /// 끊겨서 기기에 남은 임시 파일을 다음 연결에서 지우게 적어 둔다. 연결을 쥔 앱만 정한다.
    var parts: PartList?
    /// 지우거나 덮어쓰기 전에 묻는다. 거절이면 오류를 던진다. nil이면 묻지 않는다.
    var approve: ((_ title: String, _ detail: String, _ action: String, _ items: [String]) throws -> Void)?

    struct Device: Encodable { let serial, state: String }
    struct Item: Encodable { let name, path, type: String; let size: UInt64?; let modified: String }
    struct Listing: Encodable { let path: String; let total, offset: Int; let has_more: Bool; let next_offset: Int?; let items: [Item] }
    struct Copied: Encodable { let files: Int; let bytes: UInt64; let saved, skipped: [String]; let skipped_count: Int }
    struct Changed: Encodable { let path: String }
    struct Deleted: Encodable { let deleted: [String]; let files: Int }

    // MARK: 경로

    /// 「DCIM/a.jpg」와 「/sdcard/DCIM/a.jpg」를 모두 받는다. 정한 폴더 밖으로는 나가지 못한다.
    private func full(_ path: String) throws -> String {
        var parts = Access.parts(path.precomposedStringWithCanonicalMapping)
        if parts.count > 1, parts[0].isEmpty {
            let top = Access.parts(root)
            guard parts.starts(with: top) else { throw Failure("\(root) 밖의 경로는 쓸 수 없습니다: \(path)", code: 2) }
            parts.removeFirst(top.count)
        }
        guard !parts.contains("..") else { throw Failure("경로에 ..을 쓸 수 없습니다: \(path)", code: 2) }
        parts = parts.filter { !$0.isEmpty && $0 != "." }
        if root == Access.storage, let card = parts.first.flatMap(Access.cardID) { parts[0] = Access.cardName(card) }
        let full = ([root] + parts).joined(separator: "/")
        try Access.check(full)
        return full
    }

    private func existing(_ path: String) throws -> (path: String, entry: Adb.Entry) {
        let full = try full(path)
        // 기기의 이름이 자모가 나뉜 모양이면 받은 그대로도 찾아본다.
        for candidate in [full, full.decomposedStringWithCanonicalMapping] {
            if let entry = try adb.stat(candidate) { return (candidate, entry) }
        }
        throw Failure("기기에 없습니다: \(path). ls로 상위 폴더를 확인하세요.")
    }

    /// 기기에 적힌 대소문자로 바꾼 경로. 다르게 적으면 안드로이드가 폴더를 옮기지 못한다. `names`에는 읽은 목록을 남겨 다시 쓴다.
    private func spelled(_ path: String, _ names: inout [String: [String]]) throws -> String {
        guard path != root else { return path }
        let folder = try spelled(parent(path), &names), name = name(path)
        let found = try names[folder] ?? adb.list(folder).map(\.name)
        names[folder] = found
        return folder + "/" + (found.contains(name) ? name : found.first { $0.lowercased() == name.lowercased() } ?? name)
    }

    private func folder(_ path: String) throws -> String {
        let (full, entry) = try existing(path)
        guard entry.isDirectory else { throw Failure("폴더가 아닙니다: \(path)") }
        return full
    }

    private func name(_ path: String) -> String { Access.parts(path).last! }
    private func parent(_ path: String) -> String { Access.parts(path).dropLast().joined(separator: "/") }

    private func checkName(_ path: String) throws {
        try Access.check(path)
        guard (try? Store.validName(name(path))) != nil else { throw Failure("기기에 쓸 수 없는 이름입니다(\" * : < > ? \\ | 금지, 255바이트까지): \(name(path))") }
    }

    private func checkNotRoot(_ path: String) throws {
        guard path != root, !Access.isCard(path) else { throw Failure("맨 위 폴더와 SD 카드 폴더는 바꾸거나 지울 수 없습니다.") }
    }

    // MARK: 보기

    func list(_ path: String, limit: Int, offset: Int) throws -> Listing {
        let folder = try folder(path)
        let time = ISO8601DateFormatter()
        let entries = try adb.visible(folder).sorted { $0.name < $1.name }
        let page = entries.dropFirst(offset).prefix(limit)
        let end = offset + page.count
        return Listing(path: folder, total: entries.count, offset: offset, has_more: end < entries.count, next_offset: end < entries.count ? end : nil, items: page.map {
            Item(name: $0.name, path: folder + "/" + $0.name, type: $0.isDirectory ? "folder" : "file",
                 size: $0.isFile ? $0.size : nil, modified: time.string(from: Date(timeIntervalSince1970: TimeInterval($0.mtime))))
        })
    }

    // MARK: 넣기와 가져오기

    func push(_ sources: [String], to target: String, overwrite: Bool) throws -> Copied {
        let folder = try folder(target)
        for source in sources { try Access.check(folder + "/" + URL(fileURLWithPath: source).lastPathComponent) }
        try checkOverlap(sources.map { URL(fileURLWithPath: $0).lastPathComponent })
        var result = Tally(), overwrite = overwrite
        if overwrite, approve != nil {
            let old = try sources.flatMap { try replaced(URL(fileURLWithPath: $0), in: folder) }
            try askToReplace(old, where: "기기")
            overwrite = !old.isEmpty // 물어보지 않은 파일은 그 사이 생겼어도 덮어쓰지 않는다.
        }
        for source in sources { try measure(URL(fileURLWithPath: source), into: folder, &result) }
        for source in sources { try push(URL(fileURLWithPath: source), into: folder, overwrite, &result) }
        try adb.shell("sync", timeout: 120)
        return result.copied
    }

    /// 한 폴더에 넣을 것끼리 이름이 같으면 뒤의 것이 앞의 것을 덮어쓴다.
    private func checkOverlap(_ names: [String]) throws {
        var seen = Set<String>()
        for name in names where !seen.insert(name.lowercased()).inserted {
            throw Failure("이름이 같은 것을 한 번에 같은 폴더로 옮길 수 없습니다: \(name). 나누어 실행하세요.", code: 2)
        }
    }

    private func askToReplace(_ paths: [String], where place: String) throws {
        guard !paths.isEmpty else { return }
        try approve?("\(place)의 파일 \(paths.count)개를 덮어쓰려고 합니다", "덮어쓰면 원래 내용은 되돌릴 수 없습니다.", "\(paths.count)개 덮어쓰기", paths)
    }

    /// 넣을 파일이나 폴더인지 본다. 숨은 항목과 바로 가기, 연결한 볼륨 자신이면 nil
    private func info(_ source: URL, to path: String) throws -> stat? {
        guard Access.allows(path), !Mounter.holds(source) else { return nil } // 볼륨 안을 읽으면 자기 답을 기다리며 멈출 수 있다.
        var info = stat()
        guard lstat(source.path, &info) == 0 else { throw Failure("맥에 없는 파일입니다: \(source.path)") }
        return [S_IFREG, S_IFDIR].contains(info.st_mode & S_IFMT) ? info : nil
    }

    /// 진행을 보이려고 넣을 파일의 수와 크기를 미리 센다.
    private func measure(_ source: URL, into folder: String, _ result: inout Tally) throws {
        let path = folder + "/" + source.lastPathComponent
        guard let info = try info(source, to: path) else { return }
        guard info.st_mode & S_IFMT == S_IFDIR else {
            (result.files, result.size) = (result.files + 1, result.size + UInt64(info.st_size))
            return
        }
        for name in try FileManager.default.contentsOfDirectory(atPath: source.path) { try measure(source.appendingPathComponent(name), into: path, &result) }
    }

    /// 넣으면 덮어쓰게 될 기기의 파일
    private func replaced(_ source: URL, in folder: String) throws -> [String] {
        let path = folder + "/" + source.lastPathComponent.precomposedStringWithCanonicalMapping
        guard let info = try info(source, to: path), let old = try adb.stat(path) else { return [] }
        guard old.isDirectory, info.st_mode & S_IFMT == S_IFDIR else { return [path] }
        return try FileManager.default.contentsOfDirectory(atPath: source.path).flatMap { try replaced(source.appendingPathComponent($0), in: path) }
    }

    /// 기기에서 가져오면 덮어쓰게 될 맥의 파일
    private func replaced(_ path: String, _ entry: Adb.Entry, in folder: URL) throws -> [String] {
        let target = folder.appendingPathComponent(name(path).precomposedStringWithCanonicalMapping)
        guard FileManager.default.fileExists(atPath: target.path) else { return [] }
        guard entry.isDirectory else { return [target.path] }
        return try adb.visible(path).flatMap { try replaced(path + "/" + $0.name, $0, in: target) }
    }

    /// 보내지 못해 맥에 남긴 파일 하나를 원래 자리에 넣는다. 같은 이름이 있으면 「이름 2」처럼 바꾸어 둘 다 남긴다.
    func resend(_ file: URL, to relative: String, progress: @escaping (Transfer) throws -> Void) throws {
        let folder = parent(try full(relative))
        guard !adb.isAway(folder) else { throw Failure(Adb.cardIsAway) }
        try adb.shell("mkdir -p -- \"$1\"", [folder])
        let base = file.deletingPathExtension().lastPathComponent, dot = file.pathExtension.isEmpty ? "" : "." + file.pathExtension
        var name = file.lastPathComponent, number = 2
        while try adb.stat(folder + "/" + name.precomposedStringWithCanonicalMapping) != nil { name = "\(base) \(number)\(dot)"; number += 1 }
        var remote = self, result = Tally()
        remote.report = progress
        try remote.push(file, into: folder, as: name, false, &result)
        try adb.shell("sync", timeout: 120)
    }

    private struct Tally {
        var files = 0, size: UInt64 = 0 // 넣어야 할 전체
        var bytes: UInt64 = 0, saved: [String] = [], skipped: [String] = []
        var copied: Copied { Copied(files: saved.count, bytes: bytes, saved: Array(saved.prefix(50)), skipped: Array(skipped.prefix(50)), skipped_count: skipped.count) }
    }

    private func push(_ source: URL, into folder: String, as name: String? = nil, _ overwrite: Bool, _ result: inout Tally) throws {
        let path = folder + "/" + (name ?? source.lastPathComponent).precomposedStringWithCanonicalMapping
        guard let info = try info(source, to: path) else { return result.skipped.append(source.path) }
        try checkName(path)
        let old = try adb.stat(path)
        if info.st_mode & S_IFMT == S_IFDIR {
            if let old, !old.isDirectory { throw Failure("같은 이름의 파일이 기기에 있습니다: \(path)") }
            if old == nil { try adb.shell("mkdir -- \"$1\"", [path]) }
            for name in try FileManager.default.contentsOfDirectory(atPath: source.path).sorted() {
                try push(source.appendingPathComponent(name), into: path, overwrite, &result)
            }
            return
        }
        guard old == nil || overwrite else { throw Failure("같은 이름이 기기에 이미 있습니다: \(path). 덮어쓰려면 overwrite를 지정하세요.") }
        let file = try FileHandle(forReadingFrom: source)
        defer { try? file.close() }
        let size = UInt64(info.st_size)
        let part = "\(folder)/\(Store.ownPrefix)\(randomHex(8)).part"
        let leftover = Leftovers.add { _ = try? Adb(serial: adb.serial).shell("rm -f -- \"$1\"", [part], timeout: 5) }
        defer { Leftovers.remove(leftover) }
        let batch = result.files > 0 ? Transfer.Batch(left: result.files - result.saved.count - 1, finished: result.saved.count, done: result.bytes, size: result.size) : nil
        parts?.add(part)
        do {
            let digest = try adb.send(size: size, to: part, mtime: UInt32(clamping: info.st_mtimespec.tv_sec), read: { _, count in try file.read(upToCount: count) ?? Data() }, progress: reporter(path, size, batch))
            try adb.verify(part, size: size, digest: digest)
            try adb.move(part, to: path, replacing: overwrite)
            parts?.remove(part)
        } catch {
            if adb.discard(part) { parts?.remove(part) }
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
        try checkOverlap(found.map { name($0.path) })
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
            for child in try adb.visible(path) {
                try pull(path + "/" + child.name, child, into: target, overwrite, &result)
            }
            return
        }
        guard entry.isFile else { return result.skipped.append(path) }
        guard !exists || (overwrite && !isDirectory(target.path)) else { throw Failure("같은 이름이 맥에 이미 있습니다: \(target.path). 덮어쓰려면 overwrite를 지정하세요.") }
        let part = try LocalFile(in: folder, prefix: Store.ownPrefix)
        let leftover = Leftovers.add { part.discard() }
        defer { Leftovers.remove(leftover) }
        var size: UInt64 = 0
        let report = reporter(path, entry.size)
        try adb.receive(path) { data in
            try part.write(data, offset: size)
            size += UInt64(data.count)
            try report(size)
        }
        guard size == entry.size else { throw Failure("받은 크기가 다릅니다. 받는 동안 기기에서 바뀌었을 수 있습니다: \(path)") }
        try part.moveOut(to: target, mtime: Date(timeIntervalSince1970: TimeInterval(entry.mtime)), overwrite: overwrite)
        result.bytes += size
        result.saved.append(target.path)
    }

    /// 0.2초에 한 번만 알린다.
    private func reporter(_ path: String, _ size: UInt64, _ batch: Transfer.Batch? = nil) -> (UInt64) throws -> Void {
        var last = Date.distantPast
        return { done in
            guard last.timeIntervalSinceNow < -0.2 else { return }
            last = Date()
            try report(Transfer(id: path, name: name(path), state: .run, done: done, size: size, batch: batch))
        }
    }

    // MARK: 바꾸기

    func makeFolder(_ path: String) throws -> Changed {
        let path = try full(path)
        try checkNotRoot(path)
        try checkName(path)
        guard try adb.stat(path) == nil else { throw Failure("같은 이름이 이미 있습니다: \(path)") }
        guard try adb.stat(parent(path))?.isDirectory == true else { throw Failure("상위 폴더가 없습니다: \(parent(path))") }
        try adb.shell("mkdir -- \"$1\"", [path])
        return Changed(path: path)
    }

    func move(_ path: String, to target: String) throws -> Changed {
        var names: [String: [String]] = [:]
        let source = try spelled(existing(path).path, &names)
        var target = try full(target)
        try checkNotRoot(source)
        let found = try adb.stat(target)
        let sameName = source.lowercased() == target.lowercased() // 대소문자만 바꾸면 자기 자신이 보인다.
        if found?.isDirectory == true && !sameName { target += "/" + name(source) } // 있는 폴더를 고르면 그 안으로 옮긴다.
        try checkName(target)
        guard Access.home(source) == Access.home(target) else { throw Failure("내장 저장소와 SD 카드 사이로는 바로 옮길 수 없습니다. 맥으로 가져온 뒤 다시 넣으세요.") }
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

    /// 기기의 보관함으로 옮긴다. 확인 없이 부르면 무엇이 지워질지 알려 주고 멈춘다.
    func delete(_ paths: [String], recursive: Bool, confirm: Bool) throws -> Deleted {
        // 함께 고른 폴더 안의 것은 폴더와 같이 옮겨진다. 따로 먼저 옮기면 되돌릴 때 자리가 어긋난다.
        var names: [String: [String]] = [:]
        let found = try paths.map { let (path, entry) = try existing($0); return (path: try spelled(path, &names), entry: entry) }, keys = found.map { $0.path.lowercased() + "/" }
        let targets = found.indices.filter { at in
            !keys.indices.contains { $0 != at && keys[at].hasPrefix(keys[$0]) && (keys[at] != keys[$0] || $0 < at) }
        }.map { found[$0] }
        var files = 0
        for (path, entry) in targets {
            try checkNotRoot(path)
            guard entry.isDirectory else { files += 1; continue }
            guard recursive else { throw Failure("폴더입니다: \(path). 안의 파일까지 지우려면 recursive를 지정하세요.") }
            files += Int(try adb.shell("find \"$1\" -type f | wc -l", [path], timeout: 60).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        }
        guard confirm else {
            throw Failure("지우지 않았습니다. 지우려면 confirm이 필요합니다. 대상: \(targets.map(\.path).joined(separator: ", ")) (파일 \(files)개)", code: 3)
        }
        try approve?("파일 \(files)개를 삭제하려고 합니다", "기기의 보관함으로 옮깁니다. 비우기 전까지 되돌릴 수 있습니다.", "\(files)개 삭제", targets.map(\.path))
        let trash = trash
        for (path, _) in targets { try trash.take(path, timeout: 300) }
        return Deleted(deleted: targets.map(\.path), files: files)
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
                Leftovers.cleanOnSignal()
                let target = rest.removeLast(), overwrite = options.has("--overwrite")
                let result = try name == "push" ? use { try $0.push(rest, to: target, overwrite: overwrite) }
                                                : use(changes: false) { try $0.pull(rest, to: target, overwrite: overwrite) }
                show(result, "\(result.files)개 저장 (\(sizeText(result.bytes)))" + (result.skipped.isEmpty ? "" : ", 숨은 항목이나 바로 가기라 뺀 것 \(result.skipped_count)개: \(result.skipped.joined(separator: ", "))"))
            case "mkdir", "mv":
                let result = try use { try name == "mkdir" ? $0.makeFolder(rest[0]) : $0.move(rest[0], to: rest[1]) }
                show(result, result.path)
            case "trash":
                let batches = try use(changes: false) { try $0.trash.list() }
                show(batches, batches.map { "\($0.id)\t\($0.files)개 \(sizeText($0.bytes))\t\($0.title)" }.joined(separator: "\n"))
            case "restore":
                let result = try use { try $0.trash.restore(rest[0]) }
                show(result, result.restored ? "되돌렸습니다." : "되돌리지 못해 보관함에 남긴 것: \(result.kept.joined(separator: ", "))")
            case "empty":
                guard options.has("--confirm") else { throw Failure("비우지 않았습니다. 되돌릴 수 없으므로 --confirm이 필요합니다.", code: 3) }
                let done = try use { remote -> [String: Bool] in try remote.trash.empty(rest.first); return ["emptied": true] }
                show(done, "보관함을 비웠습니다.")
            default:
                let result = try use { try $0.delete(rest, recursive: options.has("--recursive"), confirm: options.has("--confirm")) }
                show(result, "파일 \(result.files)개를 보관함으로 옮겼습니다. 보려면 andrive trash")
            }
            return 0
        } catch {
            let code = (error as? Failure)?.code ?? 1
            if json { print(String(decoding: Problem(error: plain(error), code: code).json, as: UTF8.self)) }
            else { FileHandle.standardError.write(Data("\(plain(error))\n".utf8)) }
            return code
        }
    }
}

extension Remote {
    static func devices(_ options: Options) throws -> [Device] {
        try Adb.ensureServer(options["--adb"])
        return try Adb.devices(serial: options["--serial"]).map { Device(serial: $0.serial, state: $0.state) }
    }
}
