import Foundation

/// 이 앱이 다뤄도 되는 기기 경로인지 정하는 유일한 곳. 사용자가 직접 쓰는 파일만 허용하고, 푸는 설정은 두지 않는다.
/// 볼륨, 명령줄, MCP, 보관함, 이어서 보내기가 모두 거치고, `Adb`가 경로를 기기에 넘기기 직전에 한 번 더 부른다.
enum Access {
    static let storage = "/sdcard"
    /// macOS가 열린 파일을 지울 때 잠시 붙이는 이름
    static let openDeleted = ".nfs."
    private static let internalPrefixes = [Store.ownPrefix, openDeleted]

    /// Swift의 글자 단위로 나누면 `/` 뒤에 결합 문자가 붙었을 때 나뉘지 않으므로 바이트로 나눈다.
    static func parts(_ path: String) -> [String] {
        path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    }

    /// 안드로이드 저장소는 대소문자와 자모 조합뿐 아니라 보이지 않는 문자(폭 없는 공백 등)도 무시하고 이름을 비교한다.
    private static func folded(_ name: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: name.unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint })
        return String(scalars).decomposedStringWithCanonicalMapping.lowercased()
    }

    /// `own`은 보관함과 전송용 임시 파일처럼 앱이 스스로 만든 이름까지 허용한다. 밖에서 받은 경로에는 쓰지 않는다.
    static func allows(_ path: String, own: Bool = false) -> Bool {
        let parts = parts(path)
        guard parts.starts(with: Self.parts(storage)) else { return false }
        let inCard = cardID(in: parts) != nil
        return parts.dropFirst(inCard ? 3 : 2).enumerated().allSatisfy { depth, part in
            if own, internalPrefixes.contains(where: { part.utf8.starts(with: $0.utf8) }) { return true }
            let name = folded(part)
            return !name.isEmpty && name.utf8.first != UInt8(ascii: ".") && !(depth == 0 && (name == "android" || (inCard && name == "lost.dir")))
        }
    }

    // MARK: SD 카드

    // 끼운 SD 카드는 맨 위에 「SD 카드 1234-ABCD」 폴더로 보인다. 앱 안에서는 /sdcard/SD 카드 1234-ABCD로만 쓰고, 기기에 넘길 때만 `device`가 /storage/1234-ABCD로 바꾼다.
    private static let cardPrefix = "SD 카드 ", foldedPrefix = Array(folded(cardPrefix).utf8)
    static func cardName(_ id: String) -> String { cardPrefix + id }

    /// FAT과 exFAT의 번호 모양만 받으므로 /storage의 다른 곳(emulated, self)은 가리킬 수 없다.
    static func isCardID(_ id: String) -> Bool {
        id.utf8.count == 9 && id.utf8.enumerated().allSatisfy { at, byte in (at == 4 ? "-" : "0123456789ABCDEF").utf8.contains(byte) }
    }

    /// 맨 위 폴더의 이름이 가리키는 카드의 번호
    static func cardID(_ name: String) -> String? {
        let name = folded(name).utf8
        guard name.starts(with: foldedPrefix) else { return nil }
        let id = String(decoding: name.dropFirst(foldedPrefix.count), as: UTF8.self).uppercased()
        return isCardID(id) ? id : nil
    }

    private static func cardID(in parts: [String]) -> String? { parts.count > 2 ? cardID(parts[2]) : nil }

    /// SD 카드의 맨 위 폴더인지
    static func isCard(_ path: String) -> Bool {
        let parts = parts(path)
        return parts.count == 3 && cardID(in: parts) != nil
    }

    /// 경로가 든 저장소의 맨 위 폴더. 저장소가 다르면 남은 공간과 보관함이 따로이고, 이름만 바꾸어 옮길 수 없다.
    static func home(_ path: String) -> String { cardID(in: parts(path)).map { storage + "/" + cardName($0) } ?? storage }

    /// 기기가 아는 경로
    static func device(_ path: String) -> String {
        let parts = parts(path)
        return cardID(in: parts).map { (["", "storage", $0] + parts.dropFirst(3)).joined(separator: "/") } ?? path
    }

    static func check(_ path: String, own: Bool = false) throws {
        guard allows(path, own: own) else { throw Failure("시스템 파일과 앱 내부 파일은 이 앱으로 다룰 수 없습니다: \(path)", code: 2) }
    }
}
