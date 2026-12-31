import AppKit
import ServiceManagement
import SwiftUI

/// 화면의 상태. Command Line Tools에는 `@State`가 쓰는 매크로가 없어 모든 상태를 여기에 둔다.
final class AppModel: ObservableObject {
    enum Tab: String, CaseIterable { case device = "기기", transfer = "전송", ai = "AI 활동", settings = "설정" }
    enum Question { case eject, emptyTrash }
    /// 「폴더 넣기」에서 맥의 폴더를 고른 뒤, 기기의 넣을 자리를 정하는 동안
    struct Placing { let source: URL; var path = ""; var folders: [String]?; var error: String? }

    let hub: Hub
    @Published var now = Snapshot()
    @Published var tab = Tab.device
    @Published var question: Question?
    @Published var placing: Placing?
    @Published var showGuide = false
    @Published var showTrash = false
    @Published var loginError: String?
    private var timer: Timer?
    private var chooser: NSOpenPanel?
    weak var window: NSWindow?
    /// 사람이 봐야 할 일이 생기면 부른다. 창이 닫혀 있어도 앞으로 나와야 한다.
    var onAttention: () -> Void = {}

    init(hub: Hub) {
        self.hub = hub
        // 기기가 늦어도 화면이 멈추지 않게, 모습은 뒤에서 모아 온다.
        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in self?.refresh() }
        refresh()
    }

    func refresh() {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let next = hub.snapshot()
            DispatchQueue.main.async { self.show(next) }
        }
    }

    private func show(_ next: Snapshot) {
        guard next != now else { return }
        let asked = next.approvals.count > now.approvals.count
        now = next
        if !next.isOpen { closeChooser() }
        if asked { tab = .ai; onAttention() }
    }

    /// 오래 걸릴 수 있는 일은 화면 밖에서 하고 바로 다시 그린다.
    func act(_ body: @escaping (Hub) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in body(hub); refresh() }
    }

    // MARK: 폴더 넣기

    /// 맥의 폴더를 고른다. 사용자가 이 창에서 고른 폴더는 macOS가 접근을 허용한다.
    func chooseFolder() {
        guard let window, chooser == nil, placing == nil else { return }
        let panel = NSOpenPanel()
        (panel.canChooseFiles, panel.canChooseDirectories) = (false, true)
        (panel.prompt, panel.message) = ("고르기", "기기에 복사해 넣을 폴더를 고르세요. 숨은 항목은 빼고 넣으며, 원본은 그대로 둡니다.")
        chooser = panel
        panel.beginSheetModal(for: window) { [self] response in
            chooser = nil
            guard response == .OK, let source = panel.url else { return }
            tab = .device
            act { $0.clearRefused(); $0.clearFolder() }
            placing = Placing(source: source)
            if Mounter.holds(source) { placing?.error = "이미 기기 안에 있는 폴더입니다. Finder에서 옮겨 주세요." } else { browse("") }
        }
    }

    /// 꺼내거나 끊겨 더 고를 수 없을 때 닫는다. 고르는 창이 떠 있으면 꺼내기를 묻는 창이 뜨지 못한다.
    func closeChooser() {
        chooser?.cancel(nil)
        if placing != nil { placing = nil }
    }

    func browse(_ path: String) {
        placing = placing.map { Placing(source: $0.source, path: path) }
        act { hub in
            let found = Result { try hub.folders(in: path) }
            DispatchQueue.main.async { [self] in
                guard placing?.path == path else { return }
                switch found {
                case .success(let folders): placing?.folders = folders
                case .failure(let error): placing?.error = "\(error)"
                }
            }
        }
    }

    func place() {
        guard let placing else { return }
        self.placing = nil
        tab = .transfer
        act { $0.pushFolder(placing.source, to: placing.path) }
    }

    func eject() {
        closeChooser()
        if now.isBusy { question = .eject } else { ejectNow() }
    }

    func ejectNow() {
        act { hub in
            if !hub.eject(force: false) { DispatchQueue.main.async { self.onAttention() } } // 못 꺼낸 까닭은 창에만 보인다.
        }
    }

    func openFinder() { DispatchQueue.global().async { Mounter.openInFinder() } }
    func showUnsent() { NSWorkspace.shared.open(Unsent.folder) }
    func showStaging() { NSWorkspace.shared.open(Staging.folder) }

    var opensAtLogin: Bool {
        get { LoginItem.isRequested }
        set {
            do {
                try LoginItem.set(newValue)
                loginError = nil
            } catch { loginError = LoginItem.needsApproval ? nil : "바꾸지 못했습니다: \(error.localizedDescription)" }
            objectWillChange.send()
        }
    }

    func setting(_ key: WritableKeyPath<Settings, Bool>) -> Binding<Bool> {
        Binding { self.now.settings[keyPath: key] } set: { value in
            self.now.settings[keyPath: key] = value
            self.act { $0.update { $0[keyPath: key] = value } }
        }
    }
}

/// 로그인할 때 열기. 설정 화면과 `andrive login`이 함께 쓴다.
enum LoginItem {
    /// 켜 달라고 했는지. macOS의 허용을 기다리는 동안에도 끌 수 있어야 한다.
    static var isRequested: Bool { [.enabled, .requiresApproval].contains(SMAppService.mainApp.status) }
    static var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }
    static let approval = "시스템 설정의 「일반 > 로그인 항목 및 확장 프로그램」에서 \(appName)를 허용해야 켜집니다."

    static func set(_ on: Bool) throws {
        if on == isRequested { return }
        try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
    }

    static func command(_ arguments: [String]) throws {
        guard arguments.count == 1, ["on", "off", "status"].contains(arguments[0]) else { throw Failure("andrive login on, off, status 가운데 하나를 쓰세요.", code: 2) }
        guard Bundle.main.bundlePath.hasSuffix(".app") else { throw Failure("앱 안에 든 andrive로 실행하세요: \"/Applications/\(appName).app/Contents/MacOS/andrive\" login \(arguments[0])") }
        if arguments[0] != "status" { try set(arguments[0] == "on") }
        switch SMAppService.mainApp.status {
        case .enabled: print("로그인할 때 열기: 켬")
        case .requiresApproval: throw Failure(approval)
        default: print("로그인할 때 열기: 끔")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private let hub: Hub
    private let model: AppModel
    private let window: NSWindow
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    // 창이 없어도 기기 감지와 AI 확인이 늦어지거나 macOS가 앱을 저절로 끝내지 않게 켜져 있는 내내 쥔다.
    private let running = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "기기 감지")
    private var awake: NSObjectProtocol?

    init(hub: Hub, tab: AppModel.Tab) {
        self.hub = hub
        model = AppModel(hub: hub)
        model.tab = tab
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 540), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = appName
        window.isReleasedWhenClosed = false
        window.delegate = self
        model.window = window
        window.contentView = NSHostingView(rootView: MainView(model: model))
        window.contentMinSize = NSSize(width: 380, height: 460)
        window.contentMaxSize = NSSize(width: 380, height: 1000)
        window.center()
        window.setFrameAutosaveName(hub.config.serial == nil ? "main" : "") // 시험은 창 자리를 남기지 않는다.
        statusItem.button?.image = NSImage(systemSymbolName: "cable.connector", accessibilityDescription: appName)
        statusItem.menu = NSMenu()
        statusItem.menu?.autoenablesItems = false
        statusItem.menu?.delegate = self
        model.onAttention = { [self] in
            showWindow()
            NSApp.requestUserAttention(.criticalRequest)
        }
        hub.onConnect = { [self] in
            // 화면이 가려진 앱을 macOS가 느리게 돌리면 볼륨의 응답도 늦어진다.
            awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "기기 볼륨 응답")
            if hub.settings.openFinder && !hub.config.hidden && hub.config.mount { model.openFinder() }
        }
        hub.onEnd = { [self] _ in
            awake.map(ProcessInfo.processInfo.endActivity)
            awake = nil
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMenu()
        if !openedAtLogin { showWindow() }
        hub.watchDevices()
    }

    /// macOS는 로그인 항목으로 연 앱에 이 표시를 준다(AERegistry.h). 표시가 없으면 사용자가 연 것으로 보고 창을 보인다.
    private var openedAtLogin: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }

    // MARK: 창과 Dock

    @objc private func showWindow() {
        NSApp.setActivationPolicy(.regular)
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil) // 첫 단추에 초점 테두리가 그려진 채로 열리지 않게 한다.
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if hub.settings.sawCloseNotice { return true }
        let alert = NSAlert()
        alert.messageText = "창을 닫아도 계속 켜져 있습니다"
        alert.informativeText = "연결과 전송은 그대로 이어집니다. 창을 다시 열거나 앱을 끝내려면 화면 위 메뉴 막대의 케이블 모양 아이콘을 누르세요."
        alert.addButton(withTitle: "알겠습니다")
        alert.beginSheetModal(for: window) { [self] _ in
            hub.update { $0.sawCloseNotice = true }
            window.close()
        }
        return false
    }

    /// 창이 없는 동안에는 Dock에서 빠지고 메뉴 막대에만 남는다.
    func windowWillClose(_ notification: Notification) { NSApp.setActivationPolicy(.accessory) }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    /// 창을 닫아도 볼륨은 남는다. 끝낼 때는 남은 전송을 마치고 꺼낸다.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.now.isOpen else { return .terminateNow }
        model.closeChooser()
        if model.now.isBusy {
            NSApp.activate(ignoringOtherApps: true) // 메뉴 막대에서 끝내면 다른 앱 뒤에 가려질 수 있다.
            let alert = NSAlert()
            alert.messageText = "아직 \(model.now.name)에 저장하는 중입니다"
            alert.informativeText = "남은 \(model.now.progress.waiting)개를 마친 뒤 꺼내고 끝냅니다. 그때까지 케이블을 뽑지 마세요."
            alert.addButton(withTitle: "마치고 끝내기")
            alert.addButton(withTitle: "취소")
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        }
        DispatchQueue.global().async { [self] in
            let done = hub.eject(force: false)
            DispatchQueue.main.async {
                NSApp.reply(toApplicationShouldTerminate: done)
                if !done { self.showWindow() }
            }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) { unlink(Control.path.path) }

    // MARK: 메뉴

    /// 메뉴 막대의 메뉴는 열 때마다 지금 모습으로 다시 만든다.
    func menuNeedsUpdate(_ menu: NSMenu) {
        let now = model.now
        func item(_ title: String, _ action: Selector?, enabled: Bool = true) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            (item.target, item.isEnabled) = (self, enabled && action != nil)
            return item
        }
        var items = now.isOpen ? [item(now.name, nil)] : []
        items.append(item(now.caption, nil))
        if now.unsent > 0 { items.append(item("보내지 못한 파일 \(now.unsent)개", nil)) }
        if now.toCheck > 0 { items.append(item("확인할 파일 \(now.toCheck)개", nil)) }
        if now.folder?.failed == true { items.append(item("폴더를 다 넣지 못함", nil)) }
        items += [
            .separator(),
            item("Finder에서 열기", #selector(openFinder), enabled: now.isOpen && now.phase != .ejecting),
            item("꺼내기", #selector(eject), enabled: now.isOpen && now.phase != .ejecting),
            .separator(),
            item("창 열기", #selector(showWindow)),
            item("사용법", #selector(openManual)),
            item("종료", #selector(quit)),
        ]
        menu.items = items
    }

    @objc private func openFinder() { model.openFinder() }
    @objc private func openManual() { NSWorkspace.shared.open(URL(string: "https://hossam.kr/apps/mallang-andrive/manual.html")!) }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func eject() {
        if model.now.isBusy { showWindow() } // 전송 중이면 창에서 묻는다.
        model.eject()
    }

    private func makeMenu() -> NSMenu {
        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let item = NSMenuItem(), menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            item.submenu = menu
            return item
        }
        let main = NSMenu()
        main.addItem(menu(appName, [
            NSMenuItem(title: "\(appName)에 관하여", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: ""),
            .separator(),
            NSMenuItem(title: "\(appName) 가리기", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"),
            NSMenuItem(title: "\(appName) 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"),
        ]))
        main.addItem(menu("윈도우", [
            NSMenuItem(title: "닫기", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"),
            NSMenuItem(title: "최소화", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"),
        ]))
        let manual = NSMenuItem(title: "\(appName) 사용법", action: #selector(openManual), keyEquivalent: "")
        manual.target = self
        let help = menu("도움말", [manual])
        main.addItem(help)
        NSApp.helpMenu = help.submenu
        return main
    }
}

private var delegate: AppDelegate?

func startApp(_ arguments: [String]) throws {
    let options = try Options(arguments, allowed: ["--hidden", "--appearance", "--tab", "--test-answer"])
    var config = Hub.Config(adbPath: options["--adb"], serial: options["--serial"], testFolder: options["--test-folder"], hidden: options.has("--hidden"), hasWindow: true)
    if let answer = options["--test-answer"] {
        guard config.serial?.hasPrefix("emulator-") == true else { throw Failure("--test-answer는 --serial로 에뮬레이터를 정했을 때만 쓸 수 있습니다.", code: 2) }
        config.testAnswer = answer == "yes"
    }
    let app = NSApplication.shared
    if let look = options["--appearance"] { app.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua) }
    let hub = Hub(config)
    do { try Control.serve(hub.serve) } catch {
        let alert = NSAlert()
        alert.messageText = "\(appName)를 열지 못했습니다"
        alert.informativeText = "\(error)"
        alert.runModal()
        exit(1)
    }
    raiseFileLimit()
    hub.recover()
    chdir("/")
    delegate = AppDelegate(hub: hub, tab: options["--tab"].flatMap(AppModel.Tab.init) ?? .device)
    app.delegate = delegate
    onQuitSignal {
        // 볼륨을 쓰는 프로그램이 있어도 앱은 끝난다. 보내지 못한 파일을 먼저 맥에 남긴다.
        if !hub.eject(force: false) { hub.eject(force: true) }
        unlink(Control.path.path)
        exit(0)
    }
    app.run()
}
