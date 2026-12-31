import Foundation

/// 지운 파일을 기기의 숨은 폴더로 옮겨 두고, 되돌리거나 비운다. 한꺼번에 지운 것은 한 묶음이 된다.
/// 같은 저장소 안에서 이름만 바꾸므로 바로 지우는 것과 걸리는 시간이 비슷하다. 대신 비울 때까지 기기의 공간을 쓴다.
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
    /// SD 카드에서 지운 것은 그 카드의 보관함에 둔다. 다른 저장소로는 이름만 바꾸어 옮길 수 없다.
    private func home(_ path: String) -> String { Access.home(path) == Access.storage ? root : Access.home(path) }
    private var homes: [String] { [root] + (root == Access.storage ? adb.cards().map(\.path) : []) }
    private func folder(_ home: String) -> String { "\(home)/\(Store.ownPrefix)trash" }
    private let lock = NSLock()
    private var current = "" // 지금 묶음의 경로
    private var last = Date.distantPast
    private var count = 0
    private var changed = false // 파일 수에 넣지 않는 빈 폴더만 옮겨도 화면의 목록을 새로 읽게 한다.

    init(adb: Adb, root: String) { self.adb = adb; self.root = root }

    private func place(for path: String, fresh: Bool) -> String {
        let home = home(path), folder = folder(home)
        return lock.sync {
            if fresh || !current.hasPrefix(folder + "/") || last.timeIntervalSinceNow < -Self.gap { current = "\(folder)/\(Int(Date().timeIntervalSince1970 * 1000))-\(randomHex(4))" }
            last = Date()
            return "\(current)\(path.dropFirst(home.count))"
        }
    }

    /// 묶음의 그 자리에 먼저 지운 것이 있으면 새 묶음에 넣는다. 대소문자만 다른 이름도 안드로이드에서는 같은 자리라, 같은지는 기기에서 본다.
    /// `command`는 자리가 차 있어 옮기지 않았으면 「\(full)」을 출력한다.
    private func put(_ path: String, at original: String, timeout: Int = 15, _ command: String) throws {
        for fresh in [false, true] {
            if try adb.shell(command, [path, place(for: original, fresh: fresh), folder(home(original))], timeout: timeout) != Self.full + "\n" { return }
        }
        throw Failure("보관함에 자리를 만들지 못함: \(path)")
    }
    private static let full = "자리 있음"

    /// 폴더는 숨은 항목까지 통째로 옮긴다. `original`은 되돌릴 때 쓸 자리가 지금 경로와 다를 때 준다.
    func take(_ path: String, original: String? = nil, timeout: Int = 15) throws {
        try put(path, at: original ?? path, timeout: timeout, """
        [ -e "$1" ] || { echo '없는 파일' >&2; exit 1; }
        [ -d "${2%/*}" ] || { mkdir -p -- "${2%/*}" 2>/dev/null && touch -- "$3"/.nomedia; } || { echo '\(Self.full)'; exit 0; }
        [ ! -e "$2" ] || { echo '\(Self.full)'; exit 0; }
        mv -- "$1" "$2"
        """)
        lock.sync { count += 1; changed = true }
    }

    /// Finder는 폴더 안을 먼저 지우고 폴더를 지운다. 되돌릴 수 있게 빈 폴더의 자리를 남기고,
    /// Finder가 모르는 숨은 항목이 남아 있으면 그 자리로 함께 옮긴다. 보이는 파일이 있으면 지우지 않는다.
    /// `leftover`는 거절된 복사가 만든 폴더다. 정말 비어 있을 때만 자리를 남기지 않고 치운다.
    func takeEmptied(_ path: String, leftover: Bool) throws {
        try put(path, at: path, """
        rm -f -- "$1"/\(Store.ownPrefix)*.part
        \(leftover ? "rmdir -- \"$1\" 2>/dev/null && exit 0" : "")
        mkdir -p -- "$2" 2>/dev/null && touch -- "$3"/.nomedia || { echo '\(Self.full)'; exit 0; }
        rmdir -- "$1" 2>/dev/null && exit 0
        for item in "$1"/*; do
            [[ -L $item || ( ! -f $item && ! -d $item ) ]] || { echo '폴더가 비어 있지 않음' >&2; exit 1; }
        done
        for item in "$1"/* "$1"/.[!.]* "$1"/..?*; do
            [[ -e $item || -L $item ]] || continue
            [ ! -e "$2/${item##*/}" ] || { echo '\(Self.full)'; exit 0; }
            mv -- "$item" "$2"/ || exit 1
        done
        rmdir -- "$1"
        """)
        lock.sync { changed = true }
    }

    /// 지우기가 잠잠해졌을 때 한 번, 그동안 보관한 파일 수를 준다. 폴더만 지웠으면 0이다.
    func settled() -> Int? {
        lock.sync {
            guard changed, last.timeIntervalSinceNow < -Self.gap else { return nil }
            defer { (count, changed) = (0, false) }
            return count
        }
    }

    /// 읽지 못하는 카드가 있어도 나머지는 보인다.
    func list() throws -> [Batch] {
        try (list(in: root) + homes.dropFirst().flatMap { (try? list(in: $0)) ?? [] }).sorted { $0.id > $1.id }
    }

    private func list(in home: String) throws -> [Batch] {
        let text = try adb.shell("cd \"$1\" 2>/dev/null || exit 0; ls; echo; find . -type f ! -path ./.nomedia -exec stat -c '%s %n' {} +", [folder(home)], timeout: 60)
        let parts = text.components(separatedBy: "\n")
        let ids = parts.prefix { !$0.isEmpty }
        var files: [String: [(path: [Substring], size: UInt64)]] = [:]
        for line in parts.dropFirst(ids.count + 1) {
            guard let space = line.firstIndex(of: " "), let size = UInt64(line[..<space]) else { continue }
            let path = line[space...].dropFirst(3).split(separator: "/") // 「 ./묶음/경로」
            if let id = path.first { files[String(id), default: []].append((Array(path.dropFirst()), size)) }
        }
        return ids.compactMap { id in
            guard let milliseconds = id.split(separator: "-").first.flatMap({ TimeInterval($0) }) else { return nil }
            let inside = files[id] ?? []
            return Batch(id: id, date: Date(timeIntervalSince1970: milliseconds / 1000), title: Self.title(inside.map(\.path)), files: inside.count, bytes: inside.reduce(0) { $0 + $1.size })
        }
    }

    private static func title(_ paths: [[Substring]]) -> String {
        guard !paths.isEmpty else { return "빈 폴더" }
        let paths = paths.filter { !$0.contains { $0.hasPrefix(".") } }
        guard let first = paths.first else { return "숨은 항목만 든 폴더" }
        if paths.count == 1 { return String(first.last ?? "") }
        var common = first.dropLast()
        for path in paths { while !path.starts(with: common) { common = common.dropLast() } }
        return common.isEmpty ? "\(first.last ?? "") 외 \(paths.count - 1)개" : "「\(common.joined(separator: "/"))」의 \(paths.count)개"
    }

    private func find(_ id: String) throws -> (home: String, batch: String) {
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == "-") }),
              let home = try homes.first(where: { try adb.stat("\(folder($0))/\(id)") != nil }) else { throw Failure("보관함에 없는 묶음입니다: \(id)") }
        return (home, "\(folder(home))/\(id)")
    }

    /// 원래 자리로 옮긴다. 그 자리에 같은 이름이 있거나 맨 위의 시스템 항목이 되는 것은 보관함에 남긴다.
    func restore(_ id: String) throws -> Restored {
        let (home, batch) = try find(id)
        let names = try adb.list(batch).map(\.name)
        let allowed = names.filter { Access.allows("\(home)/\($0)") }
        // 명령 하나의 길이에는 한도가 있어, 묶음에 이름이 많으면 나누어 옮긴다.
        var groups: [[String]] = [], room = 0
        for name in allowed.map(Adb.quote) {
            room -= name.utf8.count + 1
            if room < 0 { groups.append([]); room = 30_000 - name.utf8.count }
            groups[groups.count - 1].append(name)
        }
        let text = try groups.map { try adb.shell("""
        cd "$1" || exit 1
        root=$2
        back() {
            local item
            for item in "$@"; do
                [ -e "$item" ] || continue
                if [[ ! -e $root/$item && ! -L $root/$item ]]; then mv -- "./$item" "$root/$item" || echo "$item"
                elif [[ -d $item && ! -L $item && -d $root/$item && ! -L $root/$item ]]; then back "$item"/* "$item"/.[!.]* "$item"/..?*
                else echo "$item"; fi
            done
        }
        back \($0.joined(separator: " "))
        exit 0
        """, [batch, home], timeout: 300) }.joined()
        try adb.shell("find \"$1\" -depth -type d -exec rmdir {} + 2>/dev/null; exit 0", [batch], timeout: 300)
        let kept = names.filter { !allowed.contains($0) } + text.split(separator: "\n").map(String.init)
        return Restored(restored: kept.isEmpty, kept: kept)
    }

    /// 되돌릴 수 없게 지운다. `id`가 없으면 전부.
    func empty(_ id: String?) throws {
        for path in try id.map({ [try find($0).batch] }) ?? homes.map(folder) { try adb.shell("rm -rf -- \"$1\"", [path], timeout: 300) }
    }
}
