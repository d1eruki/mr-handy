import AppKit
import SwiftUI

final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class NotchController {
    private let model: HandyModel
    private let panel: NotchPanel
    private var timer: Timer?
    private var outsideSince: TimeInterval?
    private var expandedAt: TimeInterval = 0
    private var drawing: ScreenDrawing?
    private var sleeping = false
    private var screen: NSScreen? {
        NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main
    }
    private var width: CGFloat = 620
    private let bodyHeight: CGFloat = 300
    private var centerX: CGFloat = 0
    private var topY: CGFloat = 0

    init(model: HandyModel) {
        self.model = model
        panel = NotchPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.appearance = NSAppearance(named: .darkAqua)
        let hosting = NSHostingView(rootView: PanelContent(model: model))
        hosting.sizingOptions = []
        panel.contentView = hosting
        model.startDrawing = { [weak self] in self?.startDrawing() }
        model.takeKeyboard = { [weak self] in self?.panel.makeKey() }
        model.setFileDialogActive = { [weak self] active in
            guard let self else { return }
            if active {
                self.panel.resignKey()
                self.panel.ignoresMouseEvents = true
                self.panel.level = .floating
            } else {
                self.panel.level = .statusBar
                self.outsideSince = nil
                self.track()
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(didWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        workspace.addObserver(self, selector: #selector(spaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        position()
        panel.orderFrontRegardless()
        timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.track() }
        }
        if let timer { timer.tolerance = 0.01; RunLoop.main.add(timer, forMode: .common) }
    }

    private func position() {
        guard let screen else { return }
        let frame = screen.frame
        topY = frame.maxY
        centerX = frame.midX
        width = min(620, frame.width - 24)
        model.panelWidth = width
        if screen.safeAreaInsets.top > 0,
           let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            centerX = (left.maxX + right.minX) / 2
            model.notchWidth = max(120, right.minX - left.maxX)
            model.notchHeight = screen.safeAreaInsets.top
            model.hasPhysicalNotch = true
        } else {
            model.notchWidth = 180
            model.notchHeight = max(24, frame.maxY - screen.visibleFrame.maxY)
            model.hasPhysicalNotch = false
        }
        panel.setFrame(NSRect(x: centerX - (width + 48) / 2,
                              y: topY - bodyHeight - 36, width: width + 48,
                              height: bodyHeight + 36), display: true)
    }

    private var trigger: NSRect {
        NSRect(x: centerX - model.notchWidth / 2, y: topY - model.notchHeight - 5,
               width: model.notchWidth, height: model.notchHeight + 5)
    }
    private var expandedRect: NSRect {
        NSRect(x: centerX - width / 2, y: topY - bodyHeight, width: width, height: bodyHeight)
    }

    private func track() {
        guard !sleeping, drawing == nil, panel.level == .statusBar else { return }
        let point = NSEvent.mouseLocation
        let now = ProcessInfo.processInfo.systemUptime
        let inside = trigger.contains(point) || (model.isOpen && expandedRect.insetBy(dx: -5, dy: -5).contains(point))
        // Transparent padding never blocks clicks on the application underneath.
        let closing = !model.isOpen && now - expandedAt < 0.32
        panel.ignoresMouseEvents = !(inside || (closing && expandedRect.contains(point)))
        if model.keyboard.isLocked || model.audioBusy || model.modalDepth > 0 {
            if !model.isOpen { show() }
            outsideSince = nil
            return
        }
        if inside {
            outsideSince = nil
            if !model.isOpen { show() }
        } else if model.isOpen {
            if outsideSince == nil { outsideSince = now }
            if now - (outsideSince ?? now) >= 0.18 { close() }
        }
    }

    func show() {
        guard !sleeping, drawing == nil else { return }
        expandedAt = ProcessInfo.processInfo.systemUptime
        model.isOpen = true
        outsideSince = nil
        panel.orderFrontRegardless()
    }

    private func close() {
        guard !model.keyboard.isLocked else { return }
        model.isOpen = false
        expandedAt = ProcessInfo.processInfo.systemUptime
        panel.resignKey()
    }

    private func startDrawing() {
        guard let screen, drawing == nil, !model.keyboard.isLocked, !model.audioBusy else { return }
        close()
        panel.orderOut(nil)
        let session = ScreenDrawing()
        drawing = session
        session.start(on: screen) { [weak self] in
            guard let self else { return }
            self.drawing = nil
            if !self.sleeping { self.panel.orderFrontRegardless() }
        }
    }

    @objc private func screenChanged() {
        drawing?.cancel()
        position()
    }
    @objc private func spaceChanged() {
        drawing?.cancel()
        if !model.audioBusy && model.modalDepth == 0 { close() }
    }
    @objc private func willSleep() {
        // Preserve a keyboard lock across sleep; only the mouse can end it.
        sleeping = true
        drawing?.cancel()
        panel.orderOut(nil)
    }
    @objc private func didWake() {
        sleeping = false
        position()
        panel.orderFrontRegardless()
    }
}

/// Concave shoulders connect the panel to the screen edge instead of drawing
/// a detached rounded rectangle underneath the camera.
struct NotchShape: Shape {
    var shoulder: CGFloat
    var bottom: CGFloat
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(shoulder, bottom) }
        set { shoulder = newValue.first; bottom = newValue.second }
    }
    func path(in r: CGRect) -> Path {
        let s = min(shoulder, r.height / 2)
        let b = min(bottom, r.height / 2)
        var p = Path()
        p.move(to: CGPoint(x: 0, y: 0))
        p.addLine(to: CGPoint(x: r.width, y: 0))
        p.addQuadCurve(to: CGPoint(x: r.width - s, y: s), control: CGPoint(x: r.width - s, y: 0))
        p.addLine(to: CGPoint(x: r.width - s, y: r.height - b))
        p.addQuadCurve(to: CGPoint(x: r.width - s - b, y: r.height), control: CGPoint(x: r.width - s, y: r.height))
        p.addLine(to: CGPoint(x: s + b, y: r.height))
        p.addQuadCurve(to: CGPoint(x: s, y: r.height - b), control: CGPoint(x: s, y: r.height))
        p.addLine(to: CGPoint(x: s, y: s))
        p.addQuadCurve(to: .zero, control: CGPoint(x: s, y: 0))
        p.closeSubpath()
        return p
    }
}
