#!/usr/bin/env python3
"""앱을 화면에 창을 띄우지 않고 시험한다.

- opened(): 배포할 앱을 로그인 항목으로 연 것처럼 연다. 이때 앱은 창을 띄우지 않으므로 단추는 누르지 못한다.
- Quiet: 같은 소스로 창을 화면에 올리지 않는 시험용 앱을 만들어 켠다. 단추를 누르고 창의 모습을 그림으로 뽑을 수 있다.
  맥의 폴더 고르기, 묻는 창, Finder와 브라우저 열기는 화면에 띄우지 않고 무엇을 띄우려 했는지 적으며(shown), 답은 미리 정해 둔다(answer).

바로 실행하면 창의 모든 상태를 밝은 화면과 어두운 화면으로 그린다. 기기는 쓰지 않는다.
사용법: python3 -I tests/quiet.py <그림을 둘 폴더>
"""
import copy, glob, json, os, plistlib, shutil, signal, subprocess, sys, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import isolated

TOP = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TEST_ID = "io.github.leekh4232.hossam-android-drive.test"
OPEN = """import AppKit
let a = CommandLine.arguments, c = NSWorkspace.OpenConfiguration()
(c.arguments, c.createsNewApplicationInstance) = (Array(a.dropFirst(3)), true)
c.environment = try! JSONDecoder().decode([String: String].self, from: Data(a[2].utf8))
let e = NSAppleEventDescriptor(eventClass: kCoreEventClass, eventID: kAEOpenApplication, targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
e.setParam(NSAppleEventDescriptor(enumCode: OSType(keyAELaunchedAsLogInItem)), forKeyword: AEKeyword(keyAEPropData))
c.appleEvent = e
NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: a[1]), configuration: c) { app, _ in print(app?.processIdentifier ?? 0); exit(0) }
RunLoop.main.run(until: Date().addingTimeInterval(20))
"""
HOOK = """import AppKit
import SwiftUI
var quietFrozen = false, quietShown: [String] = [], quietAnswer = "", quietFails = 0
func quietShow(_ text: String) { DispatchQueue.main.async { quietShown.append(text) } }
func quietOpen(_ url: URL) { quietShow(url.isFileURL ? url.path : url.absoluteString) }
/// 맥의 폴더 고르기와 묻는 창을 대신한다.
final class QuietPanel {
    var canChooseFiles = true, canChooseDirectories = false, prompt = "", message = ""
    var url: URL? { URL(fileURLWithPath: quietAnswer) }
    func beginSheetModal(for window: NSWindow, _ done: @escaping (NSApplication.ModalResponse) -> Void) {
        quietShow("폴더 고르기 \\(canChooseFiles) \\(canChooseDirectories)")
        DispatchQueue.main.async { done(quietAnswer.isEmpty ? .cancel : .OK) }
    }
    func cancel(_ sender: Any?) {}
}
final class QuietAlert {
    var messageText = "", informativeText = "", buttons: [String] = []
    func addButton(withTitle title: String) { buttons.append(title) }
    func runModal() -> NSApplication.ModalResponse {
        quietShow(messageText + " " + informativeText)
        return .init(rawValue: 1000 + (buttons.firstIndex(of: quietAnswer) ?? 0))
    }
    func beginSheetModal(for window: NSWindow, _ done: @escaping (NSApplication.ModalResponse) -> Void) { let answer = runModal(); DispatchQueue.main.async { done(answer) } }
}
extension View {
    func quietAlert<A: View, M: View>(_ title: String, isPresented: Binding<Bool>, @ViewBuilder actions: () -> A, @ViewBuilder message: () -> M) -> some View {
        VStack { if isPresented.wrappedValue { Text(title); message(); HStack { actions() } }; self }
    }
}
func quiet(_ window: NSWindow, _ model: AppModel) {
    let view = window.contentView!
    NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface")) // 켜야 SwiftUI가 단추의 정보를 만든다.
    func all(_ e: AnyObject) -> [AnyObject] { [e] + ((e.accessibilityChildren?() ?? nil) ?? []).flatMap { all($0 as AnyObject) } }
    func value(_ e: AnyObject) -> Any? { e.responds(to: Selector(("accessibilityValue"))) ? e.perform(Selector(("accessibilityValue")))?.takeUnretainedValue() : nil }
    func answer(_ words: [String]) -> String {
        view.layoutSubtreeIfNeeded()
        switch words[0] {
        case "press":
            let items = all(view), name = words[1]
            let button = items.first { e in e.accessibilityRole?() == .button && [e.accessibilityLabel?() ?? nil, e.accessibilityTitle?() ?? nil].contains(name) }
            let at = items.firstIndex { value($0) as? String == name }, found = button ?? at.flatMap { items.dropFirst($0 + 1).first as? NSSwitch } // 설정의 스위치는 글 바로 다음에 있다.
            guard let found else { return "없음" }
            if let toggle = found as? NSSwitch { toggle.performClick(nil); return "누름" }
            return found.isAccessibilityEnabled?() == false ? "꺼짐" : found.accessibilityPerformPress?() == true ? "누름" : "실패"
        case "texts": return all(view).flatMap { e in [e.accessibilityLabel?() ?? nil, value(e) as? String] }.compactMap { $0 }.joined(separator: " ").replacingOccurrences(of: "\\n", with: " ")
        case "tab": model.tab = AppModel.Tab(rawValue: words[1])!; return "바꿈"
        case "fail": quietFails = Int(words[1])!; return "정함" // 다음 마운트를 이만큼 실패시킨다.
        case "answer": quietAnswer = words[1]; return "정함"
        case "shown": defer { quietShown = [] }; return quietShown.joined(separator: "|").replacingOccurrences(of: "\\n", with: " ")
        case "close": window.performClose(nil); return "닫음"
        case "menu": // 메뉴 막대의 메뉴. 이름을 주면 누른다.
            let menu = NSMenu(); menu.autoenablesItems = false
            (NSApp.delegate as! AppDelegate).menuNeedsUpdate(menu)
            guard words.count > 1 else { return menu.items.map { $0.title + ($0.isEnabled ? "" : "(꺼짐)") }.joined(separator: "|") }
            guard let item = menu.items.first(where: { $0.title == words[1] }), item.isEnabled, let action = item.action else { return "없음" }
            RunLoop.main.perform { NSApp.sendAction(action, to: item.target, from: item) } // 큐 안에서 끝내면 앱이 큐로 보내는 답을 받지 못한다.
            return "누름"
        case "main": // 화면 위의 메뉴. 받을 곳이 있는지와 단축키를 준다.
            return NSApp.mainMenu!.items.flatMap { $0.submenu!.items }.filter { !$0.isSeparatorItem }.map { item in
                let target: NSObject = (item.target as? NSObject) ?? (window.responds(to: item.action!) ? window : NSApp!)
                return "\\(item.title) \\(item.keyEquivalent) \\(target.responds(to: item.action!))"
            }.joined(separator: "|")
        case "state":
            quietFrozen = true
            (model.tab, NSApp.appearance) = (AppModel.Tab(rawValue: words[1])!, NSAppearance(named: words[2] == "dark" ? .darkAqua : .aqua))
            do { model.now = try JSONDecoder.standard.decode(Snapshot.self, from: Data(words[3].utf8)) } catch { return "\\(error)" }
            return "바꿈"
        default: // shot 경로 높이
            window.setContentSize(NSSize(width: 380, height: Double(words[2])!))
            view.layoutSubtreeIfNeeded()
            let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: image)
            try! image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: words[1]))
            return window.isVisible ? "창이 보임" : "그림"
        }
    }
    Thread.detachNewThread {
        while let line = readLine() { print(DispatchQueue.main.sync { answer(line.components(separatedBy: "\\t")) }); fflush(stdout) }
    }
}
"""
INSTEAD = [("App.swift", "NSOpenPanel", "QuietPanel"), ("App.swift", "NSAlert()", "QuietAlert()"), ("Views.swift", "        .alert(", "        .quietAlert("),
           ("App.swift", "NSWorkspace.shared.open(", "quietOpen("), ("Mounter.swift", '"/usr/bin/open"', '"/usr/bin/touch"'), ("Mounter.swift", 'strdup(point), nil]', 'strdup(point + "/../Finder에서 열림"), nil]')]
PATCH = [("Mounter.swift", "static func mount(_ source: String, port: UInt16, hidden: Bool) throws {\n", "if quietFails > 0 { quietFails -= 1; throw Failure(\"시험\") }\n"),
         ("App.swift", "@objc private func showWindow() {\n", "quietShow(\"창\"); if true { return }\n"), ("App.swift", "        hub.watchDevices()\n", "        quiet(window, model)\n"),
         ("App.swift", "    func refresh() {\n", "        if quietFrozen { return }\n")]


def build():
    """시험용 앱의 실행 파일"""
    folder = f"{TOP}/.build/quiet"; shutil.rmtree(folder, ignore_errors=True); shutil.copytree(f"{TOP}/Sources/andrive", folder)
    for name, after, added in PATCH:
        text = open(f"{folder}/{name}").read(); assert text.count(after) == 1, after
        open(f"{folder}/{name}", "w").write(text.replace(after, after + added))
    for name, old, new in INSTEAD:
        text = open(f"{folder}/{name}").read(); assert old in text, old
        open(f"{folder}/{name}", "w").write(text.replace(old, new))
    open(f"{folder}/Quiet.swift", "w").write(HOOK)
    subprocess.run(["/usr/bin/swiftc", "-O", "-suppress-warnings", *glob.glob(f"{folder}/*.swift"), "-o", f"{folder}/andrive"], check=True)
    return f"{folder}/andrive"


class Quiet(subprocess.Popen):
    def __init__(self, hafs, *args, env=None):
        super().__init__([hafs, "app", *args], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, stderr=open("/tmp/hafs-app.log", "a"), env={**os.environ, **(env or {})})
    def ask(self, *words): self.stdin.write("\t".join(words) + "\n"); self.stdin.flush(); return self.stdout.readline().strip()


class Opened:
    """LaunchServices가 켠 앱. 우리 자식이 아니라 종료 코드는 모른다."""
    def __init__(self, pid): self.pid = pid
    def send_signal(self, number): os.kill(self.pid, number)
    def terminate(self): self.send_signal(signal.SIGTERM)
    def poll(self): return None if "andrive" in subprocess.run(["/bin/ps", "-p", str(self.pid), "-o", "comm="], capture_output=True, text=True).stdout else 0
    def wait(self, timeout):
        end = time.time() + timeout
        while self.poll() is None:
            if time.time() > end: raise subprocess.TimeoutExpired("andrive", timeout)
            time.sleep(0.1)
        subprocess.run(["/usr/bin/defaults", "delete", TEST_ID], capture_output=True)
        return 0


def opened(hafs, *args, env=None):
    """설치해 쓰고 있는 앱과 섞이지 않게 사본의 ID를 바꾸어 연다."""
    app = f"{isolated.HOME}/app/말랑말랑 Andrive.app"; tool = f"{isolated.HOME}/app/open"
    if not os.path.exists(app):
        subprocess.run(["/usr/bin/ditto", hafs[:hafs.index(".app/") + 4], app], check=True)
        info = plistlib.load(open(f"{app}/Contents/Info.plist", "rb")); info["CFBundleIdentifier"] = TEST_ID; plistlib.dump(info, open(f"{app}/Contents/Info.plist", "wb"))
        subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", app], check=True, capture_output=True)
        open(f"{tool}.swift", "w").write(OPEN); subprocess.run(["/usr/bin/swiftc", f"{tool}.swift", "-o", tool], check=True)
    env = {"CFFIXED_USER_HOME": isolated.HOME, **(env or {})}
    return Opened(int(subprocess.run([tool, app, json.dumps(env), "app", *args], capture_output=True, text=True, check=True).stdout))


def screens(folder):
    from fake_adb import FakeAdb
    os.makedirs(folder, exist_ok=True); hafs = build(); adb = FakeAdb("emulator-0", []); app = Quiet(hafs, "--adb", "/none", "--hidden", env={"ANDROID_ADB_SERVER_PORT": str(adb.port)})
    status = lambda: subprocess.run([hafs, "status", "--json"], capture_output=True, text=True).stdout
    while '"waiting"' not in status(): time.sleep(0.2)
    time.sleep(1); base = json.loads(status()); base["settings"]["sawTrashNotice"] = base["settings"]["sawGuide"] = True
    day = "2026-12-26T05:12:00Z"; item = lambda name, state, done=0, note=None: {"id": name, "who": "나", "name": name, "state": state, "done": done, "size": 640_000_000, **({"note": note} if note else {})}
    on = dict(phase="connected", serial="emulator-5584", device="예시 태블릿", root="/sdcard", total=128_000_000_000, available=61_000_000_000)
    moving = {**base["progress"], "waiting": 4, "failed": 1, "finished": 2, "fraction": 0.42, "items": [item("예시 강의 녹화.mp4", "run", 270_000_000), item("아주 긴 이름을 가진 예시 강의 자료 묶음 최종본 수정본.pdf", "wait"), item("큰 파일.bin", "fail", 0, "기기의 저장 공간이 모자랍니다."), item("안내문.pdf", "done", 640_000_000)]}
    settings = base["settings"]; problem = "맥의 저장 공간이 모자라 「예시 강의 녹화.mp4」 파일을 가져오지 못했습니다. 가져오는 동안 맥에 사본을 잠시 두므로 파일 크기의 두 배와 여유 공간이 필요합니다. 맥의 공간을 비운 뒤 다시 해 주세요."
    refuse = lambda reason, name: dict(on, refused=name, refusedReason=reason)
    CASES = {
        "다 복사되지 않음": ("기기", dict(on, doubtful=2)), "임시 폴더에 남음": ("기기", dict(on, stuck=3)), "둘 다와 보내지 못함": ("전송", dict(on, unsent=5, doubtful=2, stuck=3)), "끊김": ("기기", dict(unsent=5, doubtful=2, stuck=1, problem="전송 중에 연결이 끊겼습니다.")),
        "거절 숨은 항목": ("기기", refuse("hidden", ".git")), "거절 바로 가기": ("기기", refuse("link", "node_modules/.bin")), "거절 문자": ("기기", refuse("characters", "10:30 회의?.txt")), "거절 길이": ("기기", refuse("length", "가" * 90)),
        "맥 공간 부족": ("기기", dict(on, problem=problem)), "보관함": ("기기", dict(on, settings={**settings, "sawTrashNotice": False}, trash=[{"id": "1", "date": day, "title": "녹음", "files": 3, "bytes": 900_000}, {"id": "2", "date": day, "title": "예시 안내문.pdf", "files": 1, "bytes": 50_000}])),
        "전송": ("전송", dict(on, progress=moving)), "전송 없음": ("전송", on), "꺼내는 중": ("기기", dict(on, phase="ejecting", progress=moving)), "응답 없음": ("기기", dict(on, phase="stalled")),
        "AI": ("AI 활동", dict(on, approvals=[{"id": "E621E1F8-C36C-495A-93FC-0C247A3E6E5F", "title": "파일 2개를 삭제하려고 합니다", "detail": "기기의 보관함으로 옮깁니다. 비우기 전까지 되돌릴 수 있습니다.", "action": "2개 삭제", "items": ["/sdcard/녹음/예시 녹음 1월.m4a", "/sdcard/녹음/예시 녹음 2월.m4a"]}],
               activity=[{"id": f"E621E1F8-C36C-495A-93FC-0C247A3E6E{i}0", "date": day, "who": who, "text": text} for i, (who, text) in enumerate([("AI", "「녹음」 폴더 보기 완료"), ("나", "바로 가기라 넣지 않음: 바로 가기"), ("기기", "예시 태블릿 연결")])])),
        "설정": ("설정", on), "폴더 실패": ("전송", dict(on, folder={"title": "「자료」 폴더를 다 넣지 못했습니다", "text": "기기의 저장 공간이 모자랍니다. 맥의 원본은 그대로 있습니다.", "failed": True})),
        "처음": ("기기", dict(settings={**settings, "sawGuide": False})), "허용 대기": ("기기", dict(phase="unauthorized")), "꺼냄": ("기기", dict(phase="ejected")), "연결 중": ("기기", dict(phase="connecting")), "기기 못 찾음": ("기기", dict(problem="연결할 기기를 찾지 못했습니다. 케이블이 꽂혀 있는지 확인해 주세요.")),
    }
    try:
        for name, (tab, changes) in CASES.items():
            for look in ("light", "dark"):
                said = app.ask("state", tab, look, json.dumps({**copy.deepcopy(base), **changes}, ensure_ascii=False)); time.sleep(0.15)
                print(name, look, said, app.ask("shot", f"{folder}/{name}-{look}.png", "540"))
    finally: app.terminate(); app.wait(20); isolated.remove()


if __name__ == "__main__": screens(sys.argv[1])
