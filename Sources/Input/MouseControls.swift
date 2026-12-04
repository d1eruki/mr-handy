import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Combine

private enum SideButton: Int64, Hashable {
    case lower = 3
    case upper = 4

    var arrow: CGKeyCode {
        switch self {
        case .upper: return CGKeyCode(kVK_LeftArrow)
        case .lower: return CGKeyCode(kVK_RightArrow)
        }
    }
}

@MainActor
private final class MouseEventFilter {
    var reverseWheel = true
    var switchSpaces = true
    var canPostShortcut: @MainActor () -> Bool = { true }

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var heldButtons: Set<SideButton> = []

    private var isIdle: Bool {
        !reverseWheel && !switchSpaces && heldButtons.isEmpty
    }

    func start() -> Bool {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: true)
            return CGEvent.tapIsEnabled(tap: tap)
        }

        let mask = [CGEventType.scrollWheel, .otherMouseDown, .otherMouseUp, .otherMouseDragged]
            .reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard
            let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: { _, type, event, context in
                    guard let context else { return Unmanaged.passUnretained(event) }
                    let filter = Unmanaged<MouseEventFilter>.fromOpaque(context)
                        .takeUnretainedValue()
                    return MainActor.assumeIsolated { filter.handle(type, event) }
                },
                userInfo: Unmanaged.passUnretained(self).toOpaque()
            ), let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        else {
            return false
        }

        self.tap = tap
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return CGEvent.tapIsEnabled(tap: tap)
    }

    func stop() {
        if let tap {
            CFMachPortInvalidate(tap)
        }
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        tap = nil
        source = nil
        heldButtons.removeAll()
    }

    func stopIfIdle() {
        if isIdle {
            stop()
        }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let original = Unmanaged.passUnretained(event)

        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
        case .scrollWheel:
            if reverseWheel {
                Self.invertVerticalWheel(event)
            }
        case .otherMouseDown, .otherMouseUp, .otherMouseDragged:
            guard
                let button = SideButton(
                    rawValue: event.getIntegerValueField(.mouseEventButtonNumber)),
                switchSpaces || heldButtons.contains(button)
            else { return original }

            if type == .otherMouseUp {
                heldButtons.remove(button)
                if isIdle {
                    DispatchQueue.main.async { [weak self] in self?.stopIfIdle() }
                }
            } else if type == .otherMouseDown, heldButtons.insert(button).inserted {
                // Finish filtering the mouse event before posting the keyboard shortcut.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.switchSpaces, self.canPostShortcut() else { return }
                    Self.sendShortcut(for: button)
                }
            }
            return nil
        default:
            break
        }
        return original
    }

    fileprivate static func invertVerticalWheel(_ event: CGEvent) {
        guard event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 else { return }

        let delta = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let pointDelta = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
        let fixedDelta = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 0 &- delta)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 0 &- pointDelta)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -fixedDelta)
    }

    fileprivate static func shortcutEvents(for button: SideButton) -> [CGEvent]? {
        let control = CGKeyCode(kVK_Control)
        guard let source = CGEventSource(stateID: .hidSystemState),
            let controlDown = CGEvent(
                keyboardEventSource: source, virtualKey: control, keyDown: true),
            let arrowDown = CGEvent(
                keyboardEventSource: source, virtualKey: button.arrow, keyDown: true),
            let arrowUp = CGEvent(
                keyboardEventSource: source, virtualKey: button.arrow, keyDown: false),
            let controlUp = CGEvent(
                keyboardEventSource: source, virtualKey: control, keyDown: false)
        else { return nil }

        // Mission Control expects the navigation-key flags and a separate Control press.
        let arrowFlags: CGEventFlags = [.maskControl, .maskSecondaryFn, .maskNumericPad]
        controlDown.flags = .maskControl
        arrowDown.flags = arrowFlags
        arrowUp.flags = arrowFlags
        controlUp.flags = []
        return [controlDown, arrowDown, arrowUp, controlUp]
    }

    private static func sendShortcut(for button: SideButton) {
        guard let events = shortcutEvents(for: button) else { return }
        for event in events {
            event.post(tap: .cghidEventTap)
        }
    }
}

@MainActor
final class MouseControls: NSObject, ObservableObject {
    private enum Setting {
        static let reverseWheel = "MouseReverseVerticalWheel"
        static let switchSpaces = "MouseSideButtonsSwitchSpaces"
        static let askedForAccess = "MouseDidRequestAccessibility"
    }

    enum Status: Equatable {
        case inactive, needsAccess, active, unavailable
    }

    @Published var reverseWheel: Bool {
        didSet {
            defaults.set(reverseWheel, forKey: Setting.reverseWheel)
            refresh()
            if reverseWheel { requestAccessIfNeeded() }
        }
    }
    @Published var switchSpaces: Bool {
        didSet {
            defaults.set(switchSpaces, forKey: Setting.switchSpaces)
            refresh()
            if switchSpaces { requestAccessIfNeeded() }
        }
    }
    @Published private(set) var status: Status = .inactive

    private let defaults: UserDefaults
    private let filter = MouseEventFilter()

    init(
        defaults: UserDefaults = .standard,
        legacy: UserDefaults? = UserDefaults(suiteName: "local.lightmouse.app")
    ) {
        self.defaults = defaults
        reverseWheel =
            defaults.object(forKey: Setting.reverseWheel) as? Bool
            ?? legacy?.object(forKey: "ReverseVerticalWheel") as? Bool ?? true
        switchSpaces =
            defaults.object(forKey: Setting.switchSpaces) as? Bool
            ?? legacy?.object(forKey: "SideButtonsSwitchSpaces") as? Bool ?? true
        super.init()
        defaults.set(reverseWheel, forKey: Setting.reverseWheel)
        defaults.set(switchSpaces, forKey: Setting.switchSpaces)
    }

    func start(canPostShortcut: @escaping @MainActor () -> Bool) {
        filter.canPostShortcut = canPostShortcut
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(workspaceDidActivate),
            name: NSWorkspace.didActivateApplicationNotification, object: nil
        )
        refresh()
        DispatchQueue.main.async { [weak self] in self?.requestAccessIfNeeded() }
    }

    func stop() {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        filter.stop()
        status = .inactive
    }

    func refresh() {
        filter.reverseWheel = reverseWheel
        filter.switchSpaces = switchSpaces
        let updated: Status
        if !reverseWheel && !switchSpaces {
            filter.stopIfIdle()
            updated = .inactive
        } else if !AXIsProcessTrusted() {
            filter.stop()
            updated = .needsAccess
        } else {
            updated = filter.start() ? .active : .unavailable
        }

        if status != updated {
            status = updated
        }
    }

    private func requestAccessIfNeeded() {
        guard status == .needsAccess, !defaults.bool(forKey: Setting.askedForAccess) else { return }
        defaults.set(true, forKey: Setting.askedForAccess)
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
    }

    @objc private func workspaceDidActivate() {
        if status != .inactive {
            refresh()
        }
    }
}
