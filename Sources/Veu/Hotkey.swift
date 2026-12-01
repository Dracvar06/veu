import AppKit
import CoreGraphics

/// Watches the keyboard for the key combinations set in Settings › Keys.
/// Needs Accessibility permission. It only listens: every key still reaches your app.
final class Hotkey {
    var onPress: (Action) -> Void = { _ in }
    var onRelease: (Action) -> Void = { _ in }
    /// Esc (`escape` true), or another key pressed while a combo is held (`escape` false),
    /// which means you were really using a shortcut like Fn + Shift + arrow.
    var onCancel: (_ escape: Bool) -> Void = { _ in }

    private var tap: CFMachPort?
    private var held: Action?

    /// Returns false if macOS refused (no Accessibility permission yet).
    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }
        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            if let userInfo {
                let me = Unmanaged<Hotkey>.fromOpaque(userInfo).takeUnretainedValue()
                me.handle(type: type, event: event)
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .listenOnly, eventsOfInterest: CGEventMask(mask),
                                          callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        return true
    }

    private func handle(type: CGEventType, event: CGEvent) {
        // Veu's own ⌘C / ⌘V: not you pressing another key.
        if event.getIntegerValueField(.eventSourceUserData) == Paster.ownEventMark { return }
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .flagsChanged:
            let shortcuts = Prefs.shared.shortcuts
            let now = Action.allCases.first { shortcuts[$0]?.matches(event.flags) == true }
            if let action = held {
                if now != action {
                    held = nil
                    onRelease(action)
                }
            } else if let now {
                held = now
                onPress(now)
            }
        case .keyDown:
            let escape = event.getIntegerValueField(.keyboardEventKeycode) == 53
            if escape || held != nil {
                held = nil
                onCancel(escape)
            }
        default:
            break
        }
    }
}
