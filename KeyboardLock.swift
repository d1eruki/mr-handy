import AppKit
import ApplicationServices
import Carbon
import Combine

@MainActor
final class KeyboardLock: ObservableObject {
    @Published private(set) var isLocked = false
    @Published private(set) var message: String?
    @Published private(set) var needsAccess = false
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var healthTimer: Timer?
    private static let systemDefined = CGEventType(rawValue: 14)!

    func requestAccess() {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func lock() {
        guard !isLocked else { return }
        needsAccess = !AXIsProcessTrusted()
        guard !needsAccess else {
            message = "Для блокировки клавиш разреши Mr Handy «Универсальный доступ», затем нажми ещё раз."
            return
        }
        guard !IsSecureEventInputEnabled() else {
            message = "Другое приложение защищает ввод. Закрой поле пароля или защищённый ввод в Терминале и попробуй ещё раз."
            return
        }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, Self.systemDefined]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let created = CGEvent.tapCreate(
            tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let lock = Unmanaged<KeyboardLock>.fromOpaque(context).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    MainActor.assumeIsolated {
                        if let tap = lock.tap, lock.isLocked { CGEvent.tapEnable(tap: tap, enable: true) }
                    }
                    return Unmanaged.passUnretained(event)
                }
                // Mouse, trackpad and scrolling are never part of this tap's mask.
                return nil
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            message = "Не удалось заблокировать клавиши. Проверь «Универсальный доступ» для Mr Handy."
            return
        }
        guard let createdSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0) else {
            CFMachPortInvalidate(created)
            message = "Не удалось включить блокировку. Попробуй ещё раз."
            return
        }
        tap = created
        source = createdSource
        CFRunLoopAddSource(CFRunLoopGetMain(), createdSource, .commonModes)
        CGEvent.tapEnable(tap: created, enable: true)
        guard CGEvent.tapIsEnabled(tap: created) else {
            unlock()
            message = "macOS не разрешила блокировку клавиш. Проверь разрешения приложения."
            return
        }
        isLocked = true
        message = "Чисти клавиатуру. Для отключения нажми «Разблокировать» мышью."
        // This observes whether the lock still works; it NEVER times out or unlocks.
        let monitor = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkHealth() }
        }
        healthTimer = monitor
        RunLoop.main.add(monitor, forMode: .common)
    }

    private func checkHealth() {
        guard isLocked else { return }
        if !AXIsProcessTrusted() || IsSecureEventInputEnabled() {
            message = "Блокировка сейчас не защищает ввод: изменились разрешения или включён защищённый ввод. Прекрати чистку и нажми «Разблокировать»."
        } else if let tap, !CGEvent.tapIsEnabled(tap: tap) {
            CGEvent.tapEnable(tap: tap, enable: true)
            message = CGEvent.tapIsEnabled(tap: tap)
                ? "Чисти клавиатуру. Для отключения нажми «Разблокировать» мышью."
                : "macOS отключила перехват клавиш. Прекрати чистку и нажми «Разблокировать»."
        } else {
            message = "Чисти клавиатуру. Для отключения нажми «Разблокировать» мышью."
        }
    }

    func unlock() {
        healthTimer?.invalidate()
        healthTimer = nil
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
            CFMachPortInvalidate(tap)
        }
        tap = nil
        source = nil
        isLocked = false
        message = nil
    }
}
