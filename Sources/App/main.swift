import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = HandyModel()
    private var notch: NotchController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        model.lidPhoto.restore()
        model.clipboard.start()
        model.mouse.start { [weak keyboard = model.keyboard] in
            keyboard?.isLocked == false
        }
        notch = NotchController(model: model)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        notch?.show()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.mouse.stop()
        model.keyboard.unlock()
        model.clipboard.stop()
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
