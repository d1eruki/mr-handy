import AppKit
import ScreenCaptureKit

@MainActor
final class ScreenDrawing: NSObject, NSWindowDelegate {
    private var overlay: NotchPanel?
    private var completion: (() -> Void)?

    func start(on screen: NSScreen, completion: @escaping () -> Void) {
        self.completion = completion
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            fail("Разреши Mr Handy запись экрана в системных настройках конфиденциальности и повтори попытку.")
            return
        }
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(
                    false, onScreenWindowsOnly: true)
                guard completionPending else { return }
                let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
                guard let display = content.displays.first(where: { $0.displayID == number?.uint32Value }) else {
                    fail("Экран недоступен. Открой «Карандаш» ещё раз.")
                    return
                }
                let ownApps = content.applications.filter {
                    $0.processID == ProcessInfo.processInfo.processIdentifier
                }
                let filter = SCContentFilter(
                    display: display, excludingApplications: ownApps, exceptingWindows: [])
                let config = SCStreamConfiguration()
                config.width = Int(screen.frame.width * screen.backingScaleFactor)
                config.height = Int(screen.frame.height * screen.backingScaleFactor)
                config.showsCursor = false
                let image = try await SCScreenshotManager.captureImage(
                    contentFilter: filter, configuration: config)
                guard completionPending else { return }
                present(image, on: screen)
            } catch {
                fail("Не удалось сделать снимок экрана. Проверь доступ к записи экрана и повтори попытку.")
            }
        }
    }

    private var completionPending: Bool { completion != nil }

    private func present(_ image: CGImage, on screen: NSScreen) {
        let panel = NotchPanel(
            contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.collectionBehavior = [.fullScreenAuxiliary, .canJoinAllSpaces, .stationary]
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.setFrame(screen.frame, display: false)
        let canvas = DrawingCanvas(frame: NSRect(origin: .zero, size: screen.frame.size), image: image)
        canvas.finish = { [weak self, weak canvas] in
            guard let self, let canvas else { return }
            if canvas.copyImage(to: .general) {
                self.cancel()
            } else {
                self.fail("Не удалось скопировать снимок в буфер обмена.")
            }
        }
        panel.contentView = canvas
        overlay = panel
        panel.delegate = self
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(canvas)
    }

    func windowDidResignKey(_ notification: Notification) {
        cancel()
    }

    func cancel() {
        overlay?.delegate = nil
        overlay?.orderOut(nil)
        overlay = nil
        let done = completion
        completion = nil
        done?()
    }

    private func fail(_ message: String) {
        guard completionPending else { return }
        cancel()
        let alert = NSAlert()
        alert.messageText = "Карандаш"
        alert.informativeText = message
        alert.runModal()
    }
}

private final class DrawingCanvas: NSView {
    private let image: CGImage
    private var strokes: [CGMutablePath] = []
    private var current: CGMutablePath?
    var finish: (() -> Void)?

    init(frame: NSRect, image: CGImage) {
        self.image = image
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let path = CGMutablePath()
        path.move(to: point)
        path.addLine(to: point)
        strokes.append(path)
        current = path
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let current else { return }
        let last = current.currentPoint
        let point = convert(event.locationInWindow, from: nil)
        current.addLine(to: point)
        setNeedsDisplay(
            CGRect(x: last.x, y: last.y, width: point.x - last.x, height: point.y - last.y)
                .standardized.insetBy(dx: -4, dy: -4))
    }

    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        current = nil
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
            event.charactersIgnoringModifiers == "z" || event.keyCode == 6
        {
            current = nil
            _ = strokes.popLast()
            needsDisplay = true
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { finish?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        render(in: context)
    }

    private func render(in context: CGContext) {
        context.draw(image, in: bounds)
        context.setStrokeColor(CGColor(srgbRed: 1, green: 0.12, blue: 0.12, alpha: 1))
        context.setLineWidth(5)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for stroke in strokes {
            context.addPath(stroke)
            context.strokePath()
        }
    }

    func copyImage(to board: NSPasteboard) -> Bool {
        guard
            let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        context.scaleBy(x: CGFloat(image.width) / bounds.width, y: CGFloat(image.height) / bounds.height)
        render(in: context)
        guard let result = context.makeImage(),
            let png = NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:])
        else { return false }
        board.clearContents()
        return board.setData(png, forType: .png)
    }
}
