import SwiftUI

/// 화면의 색. 말랑말랑 디자인의 민트와 잉크 색을 쓴다.
private enum Tint {
    static let accent = pair(0x14735a, 0x1c7d63)
    static let accentText = pair(0x14735a, 0x6fd8b5)
    static let danger = pair(0xc4231a, 0xc93a30)
    static let dangerText = pair(0xb01c14, 0xff9c94)
    static let dangerBack = pair(0xfdeceb, 0x40211f)
    static let goodText = pair(0x14735a, 0x6fd8b5)
    static let goodBack = pair(0xe6f8f1, 0x1b3a36)
    static let window = pair(0xffffff, 0x1c1b2c)
    static let fill = pair(0xe0f3eb, 0x35354c)
    static let line = pair(0xdcdbe7, 0x403f58)
    static let text = pair(0x1f1e38, 0xf2f1f8)
    static let text2 = pair(0x5b5a78, 0xb9b8cc)

    private static func pair(_ light: Int, _ dark: Int) -> Color {
        func color(_ hex: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? color(dark) : color(light) })
    }
}

struct MainView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            DeviceHeader(now: model.now).padding(EdgeInsets(top: 16, leading: 16, bottom: 12, trailing: 16))
            Tint.line.frame(height: 1)
            TabBar(model: model).padding(EdgeInsets(top: 12, leading: 16, bottom: 0, trailing: 16))
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let problem = model.now.problem { ProblemNotice(model: model, text: problem) }
                    if let name = model.now.refused { RefusedNotice(model: model, item: Refused(name: name, reason: model.now.refusedReason ?? .hidden)) }
                    if let result = model.now.folder { FolderNotice(model: model, result: result) }
                    switch model.tab {
                    case .device: DevicePanel(model: model)
                    case .transfer: TransferPanel(model: model)
                    case .ai: ActivityPanel(model: model)
                    case .settings: SettingsPanel(model: model)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EdgeInsets(top: 14, leading: 16, bottom: 16, trailing: 16))
            }
        }
        .font(.system(size: 13))
        .foregroundColor(Tint.text)
        .background(Tint.window)
        .frame(width: 380)
        .alert("아직 \(model.now.name)에 저장하는 중입니다", isPresented: asking(.eject)) {
            Button("마친 뒤 꺼내기") { model.ejectNow() }
            Button("취소", role: .cancel) {}
        } message: { Text("남은 전송을 모두 마친 뒤 꺼냅니다. 그때까지 케이블을 뽑지 마세요.") }
        .alert("보관함을 비울까요?", isPresented: asking(.emptyTrash)) {
            Button("비우기", role: .destructive) { model.act { $0.emptyTrash() } }
            Button("취소", role: .cancel) {}
        } message: { Text("보관한 파일이 \(model.now.name)에서 완전히 사라지며 되돌릴 수 없습니다.") }
    }

    private func asking(_ question: AppModel.Question) -> Binding<Bool> {
        Binding { model.question == question } set: { if !$0 { model.question = nil } }
    }
}

// MARK: 연결 선

/// 이 앱의 상징. 맥과 기기를 잇는 선 하나로 연결, 진행, 끊김을 모두 보여 준다.
private struct DeviceHeader: View {
    let now: Snapshot

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                end(MacShape(), "이 맥")
                line.frame(height: 6)
                end(PhoneShape(), now.name)
            }
            Text(now.caption).fontWeight(.semibold).foregroundColor(now.phase == .stalled ? Tint.dangerText : Tint.text)
            if now.isOpen, let total = now.total, let available = now.available, total > 0 {
                room(total, available)
                ForEach(now.cards ?? [], id: \.id) { card in room(card.total, card.available, "\(card.name): ") }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func room(_ total: UInt64, _ available: UInt64, _ name: String = "") -> some View {
        VStack(spacing: 4) {
            Meter(value: 1 - Double(available) / Double(max(1, total)), color: Tint.text2)
            HStack {
                Text("\(name)\(sizeText(available)) 남음").fontWeight(.semibold)
                Spacer()
                Text("전체 \(sizeText(total))").foregroundColor(Tint.text2)
            }
        }
        .padding(.top, 6)
    }

    private func end(_ shape: some Shape, _ name: String) -> some View {
        VStack(spacing: 2) {
            shape.stroke(style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round)).frame(width: 34, height: 34)
            Text(name).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
        }
        .frame(maxWidth: 110)
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder private var line: some View {
        if now.isOpen { Meter(value: now.isBusy ? now.progress.fraction : 1, color: now.phase == .stalled ? Tint.danger : Tint.accentText) } else {
            GeometryReader { box in
                Path { path in
                    for (from, to) in [(0, 0.38), (0.62, 1)] {
                        path.move(to: CGPoint(x: box.size.width * from, y: 3))
                        path.addLine(to: CGPoint(x: box.size.width * to, y: 3))
                    }
                }
                .stroke(Tint.text2, style: StrokeStyle(lineWidth: 3, dash: [6, 5]))
            }
        }
    }
}

private struct Meter: View {
    let value: Double
    let color: Color
    var body: some View {
        GeometryReader { box in
            ZStack(alignment: .leading) {
                Capsule().fill(Tint.line)
                Capsule().fill(color).frame(width: box.size.width * min(1, max(0, value)))
            }
        }
        .frame(height: 6)
        .accessibilityValue("\(Int(value * 100))%")
    }
}

/// 24칸 눈금에 그린 그림
private struct MacShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path(roundedRect: CGRect(x: 4.5, y: 5, width: 15, height: 10), cornerRadius: 1.5)
        path.move(to: CGPoint(x: 2.5, y: 18.5))
        path.addLine(to: CGPoint(x: 21.5, y: 18.5))
        return path.applying(CGAffineTransform(scaleX: rect.width / 24, y: rect.height / 24))
    }
}

private struct PhoneShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path(roundedRect: CGRect(x: 7, y: 2.5, width: 10, height: 19), cornerRadius: 2.5)
        path.move(to: CGPoint(x: 10.5, y: 18.5))
        path.addLine(to: CGPoint(x: 13.5, y: 18.5))
        return path.applying(CGAffineTransform(scaleX: rect.width / 24, y: rect.height / 24))
    }
}

// MARK: 조각

private struct TabBar: View {
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppModel.Tab.allCases, id: \.self) { tab in
                let on = model.tab == tab
                Button { model.tab = tab } label: {
                    Text(title(tab)).fontWeight(on ? .semibold : .regular).lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .background(RoundedRectangle(cornerRadius: 7).fill(on ? Tint.window : .clear).shadow(color: .black.opacity(on ? 0.2 : 0), radius: 1, y: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 9).fill(Tint.fill))
    }

    private func title(_ tab: AppModel.Tab) -> String {
        let count = tab == .ai ? model.now.approvals.count : tab == .transfer ? model.now.progress.failed : 0
        return count > 0 ? "\(tab.rawValue) \(count)" : tab.rawValue
    }
}

private struct Push: ButtonStyle {
    enum Kind { case plain, primary, danger }
    var kind = Kind.plain
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.lineLimit(1).padding(.horizontal, 12).frame(minHeight: 28)
            .foregroundColor(kind == .plain ? Tint.text : .white)
            .background(RoundedRectangle(cornerRadius: 7).fill(kind == .plain ? Tint.fill : kind == .primary ? Tint.accent : Tint.danger))
            .brightness(configuration.isPressed ? -0.1 : 0)
            .opacity(enabled ? 1 : 0.45)
    }
}

private struct Actions<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View { HStack(spacing: 8) { Spacer(minLength: 0); content } }
}

private struct Notice<Content: View>: View {
    enum Kind { case bad, plain }
    let kind: Kind
    let title: String
    let text: String
    @ViewBuilder let actions: Content

    var body: some View {
        let color = kind == .bad ? Tint.dangerText : Tint.text
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: kind == .bad ? "exclamationmark.triangle" : "info.circle").foregroundColor(color)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).fontWeight(.semibold).foregroundColor(color)
                    Text(text).fixedSize(horizontal: false, vertical: true)
                }
            }
            Actions { actions }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9).fill(kind == .bad ? Tint.dangerBack : Tint.fill.opacity(0.6)))
    }
}

private struct ProblemNotice: View {
    @ObservedObject var model: AppModel
    let text: String
    var body: some View {
        Notice(kind: .bad, title: "확인이 필요합니다", text: text) {
            if model.now.isOpen { Button("강제로 꺼내기") { model.act { $0.eject(force: true) } }.buttonStyle(Push()) }
            Button("닫기") { model.act { $0.clearProblem() } }.buttonStyle(Push())
        }
    }
}

/// Finder가 복사하는지 옮기는지 볼륨은 알 수 없다. 숨은 항목만 몰래 빼면 옮길 때 원본이 지워지므로 거절하고 까닭을 알린다.
private struct RefusedNotice: View {
    @ObservedObject var model: AppModel
    let item: Refused
    var body: some View {
        let skips = item.reason == .hidden || item.reason == .link // 「폴더 넣기」가 빼고 넣어 주는 것
        Notice(kind: .plain, title: "\(title) 다 넣지 못했습니다",
               text: "\(detail) 이런 항목이 든 폴더를 Finder로 넣으면 폴더 전체가 멈춥니다. 원본은 맥에 그대로 있습니다. \(skips ? "이런 항목만 빼고 복사하려면 「폴더 넣기」를 누르세요." : "맥에서 이름을 바꾼 뒤 다시 넣으세요.")") {
            Button("닫기") { model.act { $0.clearRefused() } }.buttonStyle(Push())
            if skips { FolderButton(model: model, kind: .primary) }
        }
    }

    private var title: String {
        switch item.reason {
        case .hidden: "숨은 항목이 있어"
        case .link: "바로 가기가 있어"
        case .characters: "이름에 쓸 수 없는 문자가 있어"
        case .length: "이름이 너무 길어"
        }
    }

    private var detail: String {
        let name = item.name.count > 60 ? item.name.prefix(60) + "…" : item.name
        return switch item.reason {
        case .hidden: "「\(name)」처럼 점으로 시작하는 항목과 맨 위의 Android 폴더는 넣을 수 없습니다."
        case .link: "「\(name)」 같은 바로 가기(심볼릭 링크)는 안드로이드의 공용 저장 공간에 둘 수 없습니다."
        case .characters: "「\(name)」에 기기가 받지 않는 문자가 있습니다. \" * : < > ? \\ |와 Finder에 /로 보이는 문자는 쓸 수 없습니다."
        case .length: "「\(name)」의 이름이 기기의 한도인 255바이트(한글만 쓰면 85자)를 넘습니다."
        }
    }
}

private struct FolderButton: View {
    @ObservedObject var model: AppModel
    var kind = Push.Kind.plain
    var body: some View {
        Button("폴더 넣기") { model.chooseFolder() }.buttonStyle(Push(kind: kind)).disabled(model.now.phase != .connected || model.now.isBusy)
    }
}

private struct FolderNotice: View {
    @ObservedObject var model: AppModel
    let result: FolderResult
    var body: some View {
        Notice(kind: result.failed ? .bad : .plain, title: result.title, text: result.text) {
            Button("닫기") { model.act { $0.clearFolder() } }.buttonStyle(Push())
        }
    }
}

/// 기기의 폴더를 눌러 들어가며 넣을 자리를 정한다.
private struct PlacePanel: View {
    @ObservedObject var model: AppModel
    let placing: AppModel.Placing

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("「\(placing.source.lastPathComponent)」 폴더를 넣을 자리").font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            Text(([model.now.name] + placing.path.split(separator: "/").map(String.init)).joined(separator: " > ")).fixedSize(horizontal: false, vertical: true)
        }
        Fine("숨은 항목은 빼고 복사합니다. 맥의 원본은 그대로 둡니다. 같은 이름의 파일이 있으면 덮어쓰기 전에 묻습니다.")
        Actions {
            Button("취소") { model.placing = nil }.buttonStyle(Push())
            Button("여기에 넣기") { model.place() }.buttonStyle(Push(kind: .primary)).disabled(placing.folders == nil || model.now.phase != .connected)
        }
        if let error = placing.error { Text(error).foregroundColor(Tint.dangerText).fixedSize(horizontal: false, vertical: true) }
        else if placing.folders == nil { Fine("폴더를 읽는 중입니다.") }
        LazyVStack(spacing: 0) {
            if !placing.path.isEmpty { row("상위 폴더", "arrow.up", (placing.path as NSString).deletingLastPathComponent) }
            ForEach(placing.folders ?? [], id: \.self) { row($0, "folder", placing.path.isEmpty ? $0 : placing.path + "/" + $0) }
        }
    }

    private func row(_ name: String, _ icon: String, _ path: String) -> some View {
        Button { model.browse(path) } label: {
            VStack(spacing: 0) {
                HStack(spacing: 9) {
                    Image(systemName: icon).foregroundColor(Tint.text2).frame(width: 18)
                    Text(name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 8)
                Tint.line.frame(height: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }
}

private struct Fine: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 12)).foregroundColor(Tint.text2).fixedSize(horizontal: false, vertical: true) }
}

// MARK: 기기

private struct DevicePanel: View {
    @ObservedObject var model: AppModel
    private var now: Snapshot { model.now }

    var body: some View {
        if now.isOpen, let placing = model.placing { PlacePanel(model: model, placing: placing) } else if now.isOpen {
            if !now.settings.sawTrashNotice {
                Notice(kind: .plain, title: "지운 파일은 맥의 휴지통으로 가지 않습니다",
                       text: "Finder에서 지우면 「바로 삭제된다」고 묻습니다. 실제로는 \(now.name)의 숨은 보관함으로 옮기므로 이 창에서 되돌릴 수 있습니다. 비우기 전까지는 기기의 공간을 씁니다. 덮어쓴 파일의 원래 내용은 되돌릴 수 없습니다. 시스템 파일과 앱 내부 파일은 보이지 않습니다.") {
                    Button("알겠습니다") { model.setting(\.sawTrashNotice).wrappedValue = true }.buttonStyle(Push(kind: .primary))
                }
            }
            Text("Finder에서 파일을 끌어다 넣고, 이름을 바꾸고, 지우실 수 있습니다.").fixedSize(horizontal: false, vertical: true)
            if let root = now.root, root != "/sdcard" { Fine("시험용 폴더 \(root)만 연결했습니다.") }
            Actions {
                Button("Finder에서 열기") { model.openFinder() }.buttonStyle(Push(kind: .primary)).disabled(now.phase == .ejecting)
                FolderButton(model: model)
                Button { model.eject() } label: { Label("꺼내기", systemImage: "eject") }.buttonStyle(Push()).disabled(now.phase == .ejecting)
            }
            if !now.trash.isEmpty { TrashList(model: model) }
        } else {
            if now.unsent > 0 { UnsentNotice(model: model) }
            CheckNotice(model: model)
            if now.phase == .ejected || !now.settings.autoConnect || now.problem != nil {
                Actions { Button("다시 연결") { model.act { $0.connect() } }.buttonStyle(Push(kind: .primary)) }
            }
            if now.phase == .unauthorized || !now.settings.sawGuide || model.showGuide { Guide(asking: now.phase == .unauthorized) } else if now.phase != .ejected {
                Text("USB 케이블을 꽂으면 " + (now.settings.autoConnect ? "저절로 연결합니다." : "연결할 수 있습니다."))
                Actions { Button("처음 연결 안내 보기") { model.showGuide = true }.buttonStyle(Push()) }
            }
        }
    }
}

/// adb에는 허용을 기다리는 기기만 보인다. 그 앞 단계는 어디까지 했는지 알 수 없어 모두 펼쳐 둔다.
private struct Guide: View {
    let asking: Bool
    private static let steps = [
        ("USB 케이블로 연결", "데이터 전송이 되는 케이블을 써 주세요."),
        ("개발자 옵션 켜기", "기기 설정의 「휴대전화 정보」나 「태블릿 정보」(소프트웨어 정보)에서 「빌드 번호」를 7번 누릅니다."),
        ("USB 디버깅 켜기", "설정의 개발자 옵션에서 「USB 디버깅」을 켭니다."),
        ("이 컴퓨터 허용", "기기에 뜬 질문에서 「허용」을 누릅니다. 질문이 안 보이면 케이블을 다시 꽂아 주세요."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(0..<Self.steps.count, id: \.self) { index in
                let done = asking && index < 3, now = asking && index == 3
                HStack(alignment: .top, spacing: 10) {
                    ZStack {
                        Circle().fill(done ? Tint.goodBack : now ? Tint.accent : Tint.fill)
                        if done { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundColor(Tint.goodText) } else {
                            Text("\(index + 1)").font(.system(size: 12, weight: .semibold)).foregroundColor(now ? .white : Tint.text)
                        }
                    }
                    .frame(width: 22, height: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.steps[index].0).fontWeight(.semibold)
                        if !done { Text(Self.steps[index].1).foregroundColor(Tint.text2).fixedSize(horizontal: false, vertical: true) }
                    }
                }
            }
            Fine("허용했는데도 연결되지 않으면 Parallels 같은 가상 컴퓨터가 USB 기기를 쓰고 있는지 확인해 주세요. 그동안은 맥에서 보이지 않습니다.")
            Fine("USB 디버깅을 허용한 컴퓨터는 기기의 파일과 설정을 다룰 수 있습니다. 본인 컴퓨터에서만 허용해 주세요.")
        }
    }
}

private struct TrashList: View {
    @ObservedObject var model: AppModel
    var body: some View {
        let trash = model.now.trash
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("보관함").fontWeight(.semibold)
                Text("\(trash.reduce(0) { $0 + $1.files })개, \(sizeText(trash.reduce(0) { $0 + $1.bytes }))").foregroundColor(Tint.text2)
                Spacer()
                Button("비우기") { model.question = .emptyTrash }.buttonStyle(Push())
            }
            ForEach(trash.prefix(model.showTrash ? 200 : 4)) { batch in
                HStack(spacing: 9) {
                    Image(systemName: "trash").foregroundColor(Tint.text2).frame(minWidth: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(batch.title).lineLimit(1).truncationMode(.middle)
                        Fine("\(timeText(batch.date)), \(sizeText(batch.bytes))")
                    }
                    Spacer(minLength: 0)
                    Button("되돌리기") { model.act { $0.restore(batch) } }.buttonStyle(Push())
                }
                .padding(.vertical, 7)
                Tint.line.frame(height: 1)
            }
            if trash.count > 4 && !model.showTrash {
                Actions { Button("\(trash.count - 4)개 더 보기") { model.showTrash = true }.buttonStyle(Push()) }
            }
        }
    }
}

// MARK: 전송

private struct UnsentNotice: View {
    @ObservedObject var model: AppModel
    var body: some View {
        let open = model.now.isOpen
        Notice(kind: .bad, title: "\(model.now.unsent)개를 보내지 못했습니다",
               text: "보내지 못한 파일은 맥에 남겨 두었습니다. " + (open ? "이어서 보내면 남은 파일만 원래 폴더에 넣습니다. 같은 이름이 이미 있으면 「이름 2」로 넣어 둘 다 남깁니다." : "케이블을 다시 꽂으면 이어서 보낼 수 있습니다.")) {
            Button("Finder에서 보기") { model.showUnsent() }.buttonStyle(Push())
            Button("이어서 보내기") { model.act { $0.resendUnsent() } }.buttonStyle(Push(kind: .primary)).disabled(!open || model.now.isBusy)
        }
    }
}

/// 앱이 대신 정할 수 없어 사용자가 직접 확인해야 하는 파일
private struct CheckNotice: View {
    @ObservedObject var model: AppModel
    var body: some View {
        let doubtful = model.now.doubtful ?? 0, stuck = model.now.stuck ?? 0
        if doubtful > 0 {
            Notice(kind: .bad, title: "\(doubtful)개는 다 복사되지 않았을 수 있습니다",
                   text: "복사가 끝나기 전에 연결이 끝났을 수 있어 이어서 보내지 않습니다. 원본과 견주어 본 뒤 다시 넣거나 지우세요. 지우면 이 알림도 사라집니다.") {
                Button("Finder에서 보기") { model.showUnsent() }.buttonStyle(Push())
            }
        }
        if stuck > 0 {
            Notice(kind: .plain, title: "임시 폴더에 파일 \(stuck)개가 남아 있습니다",
                   text: "맥에 옮기지 못했거나, 0.1.4까지의 앱이 비정상으로 끝나며 이름 없이 남긴 파일입니다. 보내지 못한 파일일 수 있어 지우지 않았습니다. 확인한 뒤 지우면 이 알림도 사라집니다.") {
                Button("Finder에서 보기") { model.showStaging() }.buttonStyle(Push())
            }
        }
    }
}

private struct TransferPanel: View {
    @ObservedObject var model: AppModel
    var body: some View {
        let progress = model.now.progress, busy = model.now.isBusy
        if model.now.unsent > 0 && !model.now.resending { UnsentNotice(model: model) }
        CheckNotice(model: model)
        if busy {
            Text("완료될 때까지 케이블을 뽑지 마세요.").fontWeight(.semibold)
            Fine("Finder의 복사가 끝난 뒤에도 \(model.now.name)에 저장하는 일이 이어집니다.")
        }
        if progress.items.isEmpty && model.now.unsent + model.now.toCheck == 0 {
            Text("진행 중인 전송이 없습니다. Finder에서 파일을 끌어다 놓으면 여기에 나타납니다.").foregroundColor(Tint.text2)
                .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 28)
        }
        if busy || progress.failed > 0 {
            Actions {
                Button("전송 취소") { model.act { $0.cancelTransfers() } }.buttonStyle(Push())
                if progress.failed > 0 { Button("다시 보내기") { model.act { $0.retryFailed() } }.buttonStyle(Push(kind: .primary)) }
            }
        }
        if !progress.items.isEmpty {
            VStack(spacing: 0) {
                if progress.waiting + progress.finished > progress.items.count {
                    HStack { Text("남은 것 \(progress.waiting)개, 완료 \(progress.finished)개").foregroundColor(Tint.text2); Spacer() }
                }
                ForEach(progress.items) { TransferRow(item: $0) }
            }
        }
    }
}

private struct TransferRow: View {
    let item: Transfer
    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: icon).foregroundColor(item.state == .done ? Tint.goodText : item.state == .fail ? Tint.dangerText : Tint.text2).frame(width: 18)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    if item.state == .run { Meter(value: Double(item.done) / Double(max(1, item.size)), color: Tint.accentText) }
                    Text(detail).font(.system(size: 12)).monospacedDigit().foregroundColor(item.state == .fail ? Tint.dangerText : Tint.text2).lineLimit(3)
                }
                Spacer(minLength: 0)
                if item.who == "AI" { Badge(who: item.who) }
            }
            .padding(.vertical, 7)
            Tint.line.frame(height: 1)
        }
    }

    private var icon: String { [.wait: "doc", .run: "doc", .done: "checkmark", .fail: "exclamationmark.triangle"][item.state]! }

    private var detail: String {
        switch item.state {
        case .wait: "기다리는 중, \(sizeText(item.size))"
        case .run: "\(sizeText(item.done)) / \(sizeText(item.size))"
        case .done: "기기에 저장됨, \(sizeText(item.size))"
        case .fail: "보내지 못함. \(item.note ?? "")"
        }
    }
}

// MARK: AI 활동

private struct Badge: View {
    let who: String
    var body: some View {
        Text(who).font(.system(size: 11, weight: .bold)).foregroundColor(who == "AI" ? .white : Tint.text).frame(width: 32).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 5).fill(who == "AI" ? Tint.accent : Tint.fill))
    }
}

private struct ActivityPanel: View {
    @ObservedObject var model: AppModel
    var body: some View {
        ForEach(model.now.approvals) { ApprovalCard(model: model, approval: $0) }
        VStack(alignment: .leading, spacing: 4) {
            Text("AI와 내가 한 일").fontWeight(.semibold)
            if model.now.activity.isEmpty { Fine("아직 기록이 없습니다.") }
            ForEach(model.now.activity.prefix(60)) { item in
                VStack(spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Badge(who: item.who)
                        Text(item.text).lineLimit(4).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Text(timeText(item.date)).font(.system(size: 12)).foregroundColor(Tint.text2)
                    }
                    .padding(.vertical, 6)
                    Tint.line.frame(height: 1)
                }
            }
        }
    }
}

private struct ApprovalCard: View {
    @ObservedObject var model: AppModel
    let approval: Approval
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(approval.title).font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            Text(approval.detail).fixedSize(horizontal: false, vertical: true)
            ForEach(approval.items.prefix(8), id: \.self) { Label($0, systemImage: "doc").lineLimit(1).truncationMode(.middle) }
            if approval.items.count > 8 { Text("그 밖에 \(approval.items.count - 8)개") }
            Actions {
                Button("취소") { model.act { $0.answer(approval.id, false) } }.buttonStyle(Push())
                Button(approval.action) { model.act { $0.answer(approval.id, true) } }.buttonStyle(Push(kind: .danger))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Tint.dangerBack))
    }
}

// MARK: 설정

private struct SettingsPanel: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            toggle("꽂으면 저절로 연결", model.setting(\.autoConnect))
            toggle("연결하면 Finder 창 열기", model.setting(\.openFinder))
            toggle("로그인할 때 열기", Binding { model.opensAtLogin } set: { model.opensAtLogin = $0 })
            toggle("AI 제어 허용", model.setting(\.allowAI))
        }
        if LoginItem.needsApproval { Fine(LoginItem.approval) }
        if let error = model.loginError { Text(error).foregroundColor(Tint.dangerText) }
        Fine("창을 닫아도 메뉴 막대에서 계속 켜져 있습니다. 끝내려면 메뉴 막대 아이콘에서 「종료」를 누르세요.")
        Fine("AI의 삭제와 덮어쓰기는 항상 이 창에서 확인받습니다. 끌 수 없습니다.")
    }

    private func toggle(_ title: String, _ value: Binding<Bool>) -> some View {
        VStack(spacing: 0) {
            Toggle(isOn: value) { Text(title).frame(maxWidth: .infinity, alignment: .leading) }.toggleStyle(.switch).tint(Tint.accent).frame(minHeight: 38)
            Tint.line.frame(height: 1)
        }
    }
}

private func timeText(_ date: Date) -> String {
    if date.timeIntervalSinceNow > -60 { return "방금" }
    let time = date.formatted(date: .omitted, time: .shortened)
    if Calendar.current.isDateInToday(date) { return time }
    return Calendar.current.isDateInYesterday(date) ? "어제 \(time)" : date.formatted(.dateTime.month().day())
}
