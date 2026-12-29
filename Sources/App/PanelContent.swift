import AppKit
import SwiftUI

@MainActor
final class HandyModel: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case tools, clipboard, mouse, offload, settings
        var id: Self { self }
        var title: String {
            switch self {
            case .tools: return "Инструменты"
            case .clipboard: return "Буфер обмена"
            case .mouse: return "Мышь"
            case .offload: return "Сгруженные приложения"
            case .settings: return "Настройки"
            }
        }
        var symbol: String {
            switch self {
            case .tools: return "wrench.and.screwdriver"
            case .clipboard: return "clipboard"
            case .mouse: return "computermouse"
            case .offload: return "cloud"
            case .settings: return "gearshape"
            }
        }
    }
    @Published var tab = Tab.tools
    @Published var isOpen = false
    @Published var notchWidth: CGFloat = 180
    @Published var notchHeight: CGFloat = 32
    @Published var panelWidth: CGFloat = 620
    @Published var hasPhysicalNotch = true
    @Published private(set) var audioBusy = false
    @Published private(set) var audioMessage = "Перезапуск звуковой службы, если звук трещит."
    let clipboard = ClipboardStore()
    let offload = OffloadStore()
    let keyboard = KeyboardLock()
    let mouse = MouseControls()
    let lidPhoto = LidPhoto()
    var modalDepth = 0
    var setFileDialogActive: ((Bool) -> Void)?

    func withFileDialog(_ body: () -> Void) {
        modalDepth += 1
        setFileDialogActive?(true)
        defer {
            setFileDialogActive?(false)
            modalDepth -= 1
        }
        NSApp.activate(ignoringOtherApps: true)
        body()
    }
    var startDrawing: (() -> Void)?
    var takeKeyboard: (() -> Void)?
    private var audioTask: Process?

    func select(_ tab: Tab) {
        guard !keyboard.isLocked else { return }
        self.tab = tab
    }

    func restartAudio() {
        guard !audioBusy, !keyboard.isLocked else { return }
        audioBusy = true
        isOpen = true
        audioMessage = "Подтверди запрос macOS. Звук ненадолго прервётся."
        let process = Process()
        let errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "do shell script \"/usr/bin/killall coreaudiod\" with administrator privileges"]
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        audioTask = process
        process.terminationHandler = { [weak self] process in
            let error = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let code = process.terminationStatus
            DispatchQueue.main.async { self?.audioCompleted(code: code, error: error) }
        }
        do { try process.run() }
        catch { audioCompleted(code: -1, error: error.localizedDescription) }
    }

    private func audioCompleted(code: Int32, error: String) {
        audioTask = nil
        if code == 0 {
            audioMessage = "Ждём запуска звуковой службы…"
            verifyAudio(attempt: 0)
        } else {
            audioBusy = false
            audioMessage = error.contains("-128") ? "Перезапуск отменён." : "Не удалось перезапустить звук."
            if !error.contains("-128") {
                modalDepth += 1
                defer { modalDepth -= 1 }
                let alert = NSAlert()
                alert.messageText = "Не удалось перезапустить звук"
                alert.informativeText = String(error.prefix(1200))
                alert.addButton(withTitle: "Закрыть")
                alert.runModal()
            }
        }
    }

    private func verifyAudio(attempt: Int) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-x", "coreaudiod"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] process in
            let code = process.terminationStatus
            DispatchQueue.main.async {
                guard let self else { return }
                if code == 0 { self.finishAudio("Служба запущена. Проверь звук.") }
                else if attempt < 9 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.verifyAudio(attempt: attempt + 1) }
                } else { self.finishAudio("Служба пока не запустилась. Попробуй ещё раз.") }
            }
        }
        do { try process.run() }
        catch { finishAudio("Не удалось проверить запуск службы. Проверь звук.") }
    }
    private func finishAudio(_ message: String) { audioBusy = false; audioMessage = message }
}

struct PanelContent: View {
    @ObservedObject var model: HandyModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: HandyModel.Tab?
    private var shoulder: CGFloat { model.isOpen ? 12 : 0 }
    private var bodyWidth: CGFloat { model.isOpen ? model.panelWidth : model.notchWidth }
    private var bodyHeight: CGFloat { model.isOpen ? 300 : model.notchHeight }

    var body: some View {
        ZStack(alignment: .top) {
            NotchShape(shoulder: shoulder, bottom: model.isOpen ? 24 : 8)
                .fill(model.isOpen || !model.hasPhysicalNotch ? Color.black : Color.clear)
                .frame(width: bodyWidth + shoulder * 2, height: bodyHeight)
                .shadow(color: .black.opacity(model.isOpen ? 0.35 : 0), radius: 12, y: 6)
            VStack(spacing: 0) {
                HStack {
                    Text("MR HANDY").font(.system(size: 9, weight: .semibold)).tracking(1.8)
                    Spacer(minLength: 0)
                    Color.clear.frame(width: model.notchWidth)
                    Spacer(minLength: 0)
                    Text(model.tab.title).font(.system(size: 10, weight: .medium))
                }
                .foregroundStyle(.white.opacity(0.45))
                .padding(.horizontal, 22)
                .frame(height: model.notchHeight)
                .opacity(model.isOpen ? 1 : 0)
                if model.isOpen {
                    HStack(alignment: .top, spacing: 16) {
                        rail
                        pane.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
                    .padding(.bottom, 20)
                    .transition(.opacity)
                }
            }
            .frame(width: bodyWidth, height: bodyHeight, alignment: .top)
            .clipped()
        }
        .frame(width: bodyWidth + shoulder * 2, height: bodyHeight, alignment: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86), value: model.isOpen)
    }

    private var rail: some View {
        VStack(spacing: 8) {
            ForEach(HandyModel.Tab.allCases) { tab in
                Button { model.select(tab) } label: {
                    Image(systemName: tab.symbol)
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 36, height: 36)
                        .foregroundStyle(model.tab == tab ? .white : .white.opacity(0.48))
                        .background(.white.opacity(model.tab == tab ? 0.15 : hovered == tab ? 0.08 : 0),
                                    in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .disabled(model.keyboard.isLocked)
                .help(tab.title)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(model.tab == tab ? [.isSelected] : [])
                .onHover { inside in
                    if inside { hovered = tab }
                    else if hovered == tab { hovered = nil }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(width: 36)
    }

    @ViewBuilder private var pane: some View {
        switch model.tab {
        case .tools: ToolsView(model: model, keyboard: model.keyboard)
        case .clipboard: ClipboardView(store: model.clipboard) { item in
                model.withFileDialog { model.clipboard.saveImage(item) }
        }
        case .mouse: MouseView(mouse: model.mouse, requestAccess: model.keyboard.requestAccess)
        case .offload: OffloadView(model: model, store: model.offload)
        case .settings: SettingsView(model: model, photo: model.lidPhoto)
        }
    }
}

private struct ToolsView: View {
    @ObservedObject var model: HandyModel
    @ObservedObject var keyboard: KeyboardLock
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Инструменты").font(.system(size: 20, weight: .semibold))
            HStack(spacing: 12) {
                tool(
                    symbol: "pencil", title: "Карандаш",
                    caption: "Рисуй на снимке экрана. ⌘Z — отменить штрих, Esc — скопировать."
                ) {
                    model.startDrawing?()
                }
                .disabled(model.audioBusy || keyboard.isLocked)
                tool(symbol: "speaker.wave.2", title: model.audioBusy ? "Перезапускаем…" : "Перезапустить звук",
                     caption: model.audioMessage, action: model.restartAudio)
                    .disabled(model.audioBusy || keyboard.isLocked)
                tool(symbol: keyboard.isLocked ? "lock.fill" : "keyboard", title: keyboard.isLocked ? "Разблокировать" : "Почистить клавиатуру",
                     caption: keyboard.isLocked ? "Клавиши отключены. Нажми здесь мышкой, когда закончишь." : "Блокировка клавиш на время чистки. Мышь продолжит работать.") {
                    if keyboard.isLocked { keyboard.unlock() } else { keyboard.lock() }
                }
            }
            if let message = keyboard.message {
                Text(message).font(.system(size: 11)).foregroundStyle(.white.opacity(0.65))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if keyboard.needsAccess {
                Button("Разрешить в настройках macOS") { keyboard.requestAccess() }
                    .font(.system(size: 11)).buttonStyle(.borderless)
            }
            Spacer(minLength: 0)
        }
        .onChange(of: keyboard.isLocked) { _, locked in
            if locked { model.isOpen = true }
            model.objectWillChange.send()
        }
    }

    private func tool(symbol: String, title: String, caption: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: symbol).font(.system(size: 24, weight: .light))
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(caption).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 106, alignment: .topLeading)
            .padding(16)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }
}
