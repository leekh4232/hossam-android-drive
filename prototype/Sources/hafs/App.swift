import AppKit
import ServiceManagement
import SwiftUI

/// 화면의 상태. Command Line Tools에는 `@State`가 쓰는 매크로가 없어 모든 상태를 여기에 둔다.
final class AppModel: ObservableObject {
    enum Tab: String, CaseIterable { case device = "기기", transfer = "전송", ai = "AI 활동", settings = "설정" }
    enum Question { case eject, emptyTrash }

    let hub: Hub
    @Published var now = Snapshot()
    @Published var tab = Tab.device
    @Published var question: Question?
    @Published var showGuide = false
    @Published var showTrash = false
    @Published var loginError: String?
    private var timer: Timer?
    var onApproval: () -> Void = {}

    init(hub: Hub) {
        self.hub = hub
        // 휴대폰이 늦어도 화면이 멈추지 않게, 모습은 뒤에서 모아 온다.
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
        if asked { tab = .ai; onApproval() }
    }

    /// 오래 걸릴 수 있는 일은 화면 밖에서 하고 바로 다시 그린다.
    func act(_ body: @escaping (Hub) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in body(hub); refresh() }
    }

    func eject() {
        if now.isBusy { question = .eject } else { act { $0.eject(force: false) } }
    }

    func openFinder() { DispatchQueue.global().async { Mounter.openInFinder() } }
    func showUnsent() { NSWorkspace.shared.open(Unsent.folder) }

    var opensAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                try newValue ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                loginError = nil
            } catch { loginError = "바꾸지 못했습니다: \(error.localizedDescription)" }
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

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let hub: Hub
    private let model: AppModel
    private let window: NSWindow
    private var awake: NSObjectProtocol?

    init(hub: Hub, tab: AppModel.Tab) {
        self.hub = hub
        model = AppModel(hub: hub)
        model.tab = tab
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 540), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = appName
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MainView(model: model))
        window.contentMinSize = NSSize(width: 380, height: 460)
        window.contentMaxSize = NSSize(width: 380, height: 1000)
        window.center()
        window.setFrameAutosaveName(hub.config.serial == nil ? "main" : "") // 시험은 창 자리를 남기지 않는다.
        model.onApproval = { [self] in
            showWindow()
            NSApp.requestUserAttention(.criticalRequest)
        }
        hub.onConnect = { [self] in
            // 화면이 가려진 앱을 macOS가 느리게 돌리면 볼륨의 응답도 늦어진다.
            awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "휴대폰 볼륨 응답")
            if hub.settings.openFinder && !hub.config.hidden && hub.config.mount { model.openFinder() }
        }
        hub.onEnd = { [self] _ in
            awake.map(ProcessInfo.processInfo.endActivity)
            awake = nil
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMenu()
        showWindow()
        hub.watchDevices()
    }

    private func showWindow() {
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil) // 첫 단추에 초점 테두리가 그려진 채로 열리지 않게 한다.
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    /// 창을 닫아도 볼륨은 남는다. 끝낼 때는 남은 전송을 마치고 꺼낸다.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.now.isOpen else { return .terminateNow }
        if model.now.isBusy {
            let alert = NSAlert()
            alert.messageText = "아직 휴대폰에 저장하는 중입니다"
            alert.informativeText = "남은 \(model.now.progress.waiting)개를 마친 뒤 꺼내고 끝냅니다. 그때까지 케이블을 뽑지 마세요."
            alert.addButton(withTitle: "마치고 끝내기")
            alert.addButton(withTitle: "취소")
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        }
        DispatchQueue.global().async { [self] in
            let done = hub.eject(force: false)
            DispatchQueue.main.async { NSApp.reply(toApplicationShouldTerminate: done) }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) { unlink(Control.path.path) }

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
        return main
    }
}

private var delegate: AppDelegate?

func startApp(_ arguments: [String]) throws {
    let options = try Options(arguments, allowed: ["--hidden", "--appearance", "--tab", "--test-answer"])
    var config = Hub.Config(adbPath: findAdb(options["--adb"]), serial: options["--serial"], testFolder: options["--test-folder"], hidden: options.has("--hidden"), hasWindow: true)
    if let answer = options["--test-answer"] {
        guard config.serial?.hasPrefix("emulator-") == true else { throw Failure("--test-answer는 --serial로 에뮬레이터를 정했을 때만 쓸 수 있습니다.", code: 2) }
        config.testAnswer = answer == "yes"
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    if let look = options["--appearance"] { app.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua) }
    let hub = Hub(config)
    do { try Control.serve(hub.serve) } catch {
        let alert = NSAlert()
        alert.messageText = "\(appName)을 열지 못했습니다"
        alert.informativeText = "\(error)"
        alert.runModal()
        exit(1)
    }
    chdir("/")
    delegate = AppDelegate(hub: hub, tab: options["--tab"].flatMap(AppModel.Tab.init) ?? .device)
    app.delegate = delegate
    onQuitSignal {
        hub.eject(force: false)
        unlink(Control.path.path)
        exit(0)
    }
    app.run()
}
