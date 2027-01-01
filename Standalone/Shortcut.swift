import AppKit
import ApplicationServices

/// Optional, local shortcut. No event data is stored. When not enabled the
/// tap does not exist. Other apps retain normal Option and input switching.
final class CaptureShortcut {
  private var tap: CFMachPort?
  private var source: CFRunLoopSource?
  private var swallowingSpace = false
  var trigger: (() -> Void)?
  var enabled: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

  static func matches(code: Int64, flags: CGEventFlags, left: Bool, right: Bool) -> Bool {
    code == 49 && left && right && flags.contains(.maskAlternate)
      && flags.intersection([.maskCommand, .maskShift, .maskControl, .maskSecondaryFn]).isEmpty
  }
  func enable() -> Bool {
    guard !enabled else { return true }
    disable()
    guard AXIsProcessTrusted() else { return false }
    let mask =
      (CGEventMask(1) << CGEventType.keyDown.rawValue)
      | (CGEventMask(1) << CGEventType.keyUp.rawValue)
    let handle = Unmanaged.passUnretained(self).toOpaque()
    guard
      let port = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .headInsertEventTap,
        options: .defaultTap, eventsOfInterest: mask,
        callback: { _, type, event, ref in
          let pass = Unmanaged.passUnretained(event)
          guard let ref else { return pass }
          let key = Unmanaged<CaptureShortcut>.fromOpaque(ref).takeUnretainedValue()
          if type == .tapDisabledByTimeout {
            if let port = key.tap { CGEvent.tapEnable(tap: port, enable: true) }
            key.swallowingSpace = false
            return pass
          }
          guard type == .keyDown || type == .keyUp else { return pass }
          let code = event.getIntegerValueField(.keyboardEventKeycode)
          guard code == 49 else { return pass }
          if type == .keyUp {
            defer { key.swallowingSpace = false }
            return key.swallowingSpace ? nil : pass
          }
          if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            return key.swallowingSpace ? nil : pass
          }
          key.swallowingSpace = false
          guard
            CaptureShortcut.matches(
              code: code, flags: event.flags,
              left: CGEventSource.keyState(.combinedSessionState, key: 58),
              right: CGEventSource.keyState(.combinedSessionState, key: 61))
          else { return pass }
          key.swallowingSpace = true
          DispatchQueue.main.async { [weak key] in key?.trigger?() }
          return nil
        }, userInfo: handle)
    else { return false }
    guard let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
      CFMachPortInvalidate(port)
      return false
    }
    self.tap = port
    self.source = source
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    CGEvent.tapEnable(tap: port, enable: true)
    return enabled
  }
  func disable() {
    if let tap {
      CGEvent.tapEnable(tap: tap, enable: false)
      CFMachPortInvalidate(tap)
    }
    if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    tap = nil
    source = nil
    swallowingSpace = false
  }
  deinit { disable() }
}
