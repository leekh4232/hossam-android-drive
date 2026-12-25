import Foundation

/// 이 앱이 다뤄도 되는 휴대폰 경로인지 정하는 유일한 곳. 주인이 직접 쓰는 파일만 허용하고, 푸는 설정은 두지 않는다.
/// 볼륨, 명령줄, MCP, 보관함, 이어서 보내기가 모두 거치고, `Adb`가 경로를 휴대폰에 넘기기 직전에 한 번 더 부른다.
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
        return parts.dropFirst(2).enumerated().allSatisfy { depth, part in
            if own, internalPrefixes.contains(where: { part.utf8.starts(with: $0.utf8) }) { return true }
            let name = folded(part)
            return !name.isEmpty && name.utf8.first != UInt8(ascii: ".") && !(depth == 0 && name == "android")
        }
    }

    static func check(_ path: String, own: Bool = false) throws {
        guard allows(path, own: own) else { throw Failure("시스템 파일과 앱 내부 파일은 이 앱으로 다룰 수 없습니다: \(path)", code: 2) }
    }
}
