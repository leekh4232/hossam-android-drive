import Foundation

/// 지운 파일을 휴대폰의 숨은 폴더로 옮겨 두고, 되돌리거나 비운다. 한꺼번에 지운 것은 한 묶음이 된다.
/// 같은 저장소 안에서 이름만 바꾸므로 바로 지우는 것과 걸리는 시간이 비슷하다. 대신 비울 때까지 휴대폰의 공간을 쓴다.
final class Trash {
    struct Batch: Codable, Equatable, Identifiable {
        let id: String
        let date: Date
        let title: String
        let files: Int
        let bytes: UInt64
    }
    struct Restored: Encodable { let restored: Bool; let kept: [String] }

    private static let gap: TimeInterval = 5 // 이만큼 쉬었다가 지우면 다른 묶음으로 본다.
    private let adb: Adb
    private let root: String
    private var folder: String { "\(root)/\(Store.ownPrefix)trash" }
    private let lock = NSLock()
    private var current = ""
    private var last = Date.distantPast
    private var taken = Set<String>()
    private var count = 0

    init(adb: Adb, root: String) { self.adb = adb; self.root = root }

    /// 앱 전용 폴더는 따로 붙은 저장소라 옮기면 전체 복사가 된다. 이 안의 파일은 보관하지 않는다.
    func keeps(_ path: String) -> Bool {
        !["data", "obb"].contains { (path + "/").hasPrefix("/sdcard/Android/\($0)/") }
    }

    private func place(for path: String) -> String {
        let relative = String(path.dropFirst(root.count + 1))
        return lock.sync {
            if last.timeIntervalSinceNow < -Self.gap || taken.contains(relative) {
                current = "\(Int(Date().timeIntervalSince1970 * 1000))-\(randomHex(4))"
                taken = []
            }
            last = Date()
            taken.insert(relative)
            return "\(folder)/\(current)/\(relative)"
        }
    }

    func take(_ path: String, timeout: Int = 15) throws {
        let from = Adb.quote(path)
        guard keeps(path) else {
            try adb.shell("rm -rf -- \(from)", timeout: timeout)
            return
        }
        let target = place(for: path)
        let to = Adb.quote(target), parent = Adb.quote(String(target.prefix(upTo: target.lastIndex(of: "/")!)))
        try adb.shell("mv -- \(from) \(to) 2>/dev/null || { mkdir -p -- \(parent) && touch -- \(Adb.quote(folder + "/.nomedia")) && mv -- \(from) \(to); }", timeout: timeout)
        lock.sync { count += 1 }
    }

    /// Finder는 폴더 안을 먼저 지우고 빈 폴더를 지운다. 빈 폴더도 되돌릴 수 있게 자리를 남긴다.
    func rememberFolder(_ path: String) {
        guard keeps(path) else { return }
        _ = try? adb.shell("mkdir -p -- \(Adb.quote(place(for: path)))")
    }

    /// 지우기가 잠잠해졌을 때 한 번, 그동안 보관한 수를 준다.
    func settled() -> Int? {
        lock.sync {
            guard count > 0, last.timeIntervalSinceNow < -Self.gap else { return nil }
            defer { count = 0 }
            return count
        }
    }

    func list() throws -> [Batch] {
        let text = try adb.shell("cd \(Adb.quote(folder)) 2>/dev/null || exit 0; ls; echo; find . -type f ! -name .nomedia -exec stat -c '%s %n' {} +", timeout: 60)
        let parts = text.components(separatedBy: "\n")
        let ids = parts.prefix { !$0.isEmpty }
        var files: [String: [(path: [Substring], size: UInt64)]] = [:]
        for line in parts.dropFirst(ids.count + 1) {
            guard let space = line.firstIndex(of: " "), let size = UInt64(line[..<space]) else { continue }
            let path = line[space...].dropFirst(3).split(separator: "/") // 「 ./묶음/경로」
            if let id = path.first { files[String(id), default: []].append((Array(path.dropFirst()), size)) }
        }
        return ids.reversed().compactMap { id in
            guard let milliseconds = id.split(separator: "-").first.flatMap({ TimeInterval($0) }) else { return nil }
            let inside = files[id] ?? []
            return Batch(id: id, date: Date(timeIntervalSince1970: milliseconds / 1000), title: Self.title(inside.map(\.path)), files: inside.count, bytes: inside.reduce(0) { $0 + $1.size })
        }
    }

    private static func title(_ paths: [[Substring]]) -> String {
        guard let first = paths.first else { return "빈 폴더" }
        if paths.count == 1 { return String(first.last ?? "") }
        var common = first.dropLast()
        for path in paths { while !path.starts(with: common) { common = common.dropLast() } }
        return common.isEmpty ? "\(first.last ?? "") 외 \(paths.count - 1)개" : "「\(common.joined(separator: "/"))」의 \(paths.count)개"
    }

    private func path(_ id: String) throws -> String {
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == "-") }), try adb.stat("\(folder)/\(id)") != nil else { throw Failure("보관함에 없는 묶음입니다: \(id)") }
        return Adb.quote("\(folder)/\(id)")
    }

    /// 원래 자리로 옮긴다. 그 자리에 같은 이름이 있으면 덮어쓰지 않고 보관함에 남긴다.
    func restore(_ id: String) throws -> Restored {
        let batch = try path(id)
        let text = try adb.shell("""
        cd \(batch) || exit 1
        root=\(Adb.quote(root))
        back() {
            local item name
            for item in "$1"* "$1".[!.]*; do
                [ -e "$item" ] || continue
                if [ ! -e "$root/$item" ]; then mv -- "./$item" "$root/$item" || echo "$item"
                elif [ -d "$item" ] && [ -d "$root/$item" ]; then back "$item/"
                else echo "$item"; fi
            done
        }
        back ''
        cd /; find \(batch) -depth -type d -exec rmdir {} + 2>/dev/null
        exit 0
        """, timeout: 300)
        let kept = text.split(separator: "\n").map(String.init)
        return Restored(restored: kept.isEmpty, kept: kept)
    }

    /// 되돌릴 수 없게 지운다. `id`가 없으면 전부.
    func empty(_ id: String?) throws {
        try adb.shell("rm -rf -- \(id.map(path) ?? Adb.quote(folder))", timeout: 300)
    }
}
