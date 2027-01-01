import AppKit

/// A private camera session. Gaze is forwarded directly to our own editor.
/// Never connects to Hammerspoon or sends data to another process.
@MainActor final class GazeController {
  private let session = GazeSession()
  private var panel: CalibrationPanel?
  private var target: TargetView?
  private var frame = NSRect.zero
  private var screenID: CGDirectDisplayID?
  private var previous: NSRunningApplication?
  private var current: NSScreen? {
    NSScreen.screens.first {
      guard let id = idFor($0) else { return false }
      return CGDisplayIsBuiltin(id) != 0 && CGDisplayIsActive(id) != 0
    }
  }
  private func idFor(_ screen: NSScreen) -> CGDirectDisplayID? {
    (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
  }
  var phase: GazeSession.Phase { session.phase }
  var changed: ((GazeSession.Phase, String?, String) -> Void)?
  var look: ((NSPoint?, Double, Bool, NSRect) -> Void)?
  init() {
    session.changed = { [weak self] p, r in self?.refresh(p, r) }
    session.progress = { [weak self] info in self?.target?.update(info) }
    session.updated = { [weak self] reading in
      guard let self, let accuracy = self.session.accuracy else { return }
      switch reading {
      case .success(let r):
        let point = NSPoint(
          x: self.frame.minX + r.point.x * self.frame.width,
          y: self.frame.maxY - r.point.y * self.frame.height)
        self.look?(point, accuracy.medianPoints, r.steady, self.frame)
      case .failure:
        self.look?(nil, accuracy.medianPoints, false, self.frame)
      }
    }
  }
  func start(previous: NSRunningApplication?) {
    guard phase == .off else { return }
    guard let screen = current else {
      changed?(.off, "眼动需要 Mac 的内建屏幕和摄像头。其他功能可以正常使用。", "")
      return
    }
    self.previous = previous
    frame = screen.frame
    screenID = idFor(screen)
    session.start(using: Camera(), screenSize: XY(x: frame.width, y: frame.height))
  }
  func retry() {
    if phase == .tracking {
      session.calibrate(screenSize: XY(x: frame.width, y: frame.height))
    }
  }
  func stop(_ note: String? = nil) { session.stop(note) }
  func checkScreen() {
    guard phase != .off else { return }
    if let current, idFor(current) == screenID, frame == current.frame { return }
    stop("显示器已改变，眼动已停止。请重新校准。")
  }
  private func refresh(_ phase: GazeSession.Phase, _ reason: String?) {
    if phase != .calibration {
      panel?.orderOut(nil)
      panel = nil
      target = nil
    }
    let desc =
      session.accuracy.map {
        "中位偏差 \(Int($0.medianPoints.rounded())) pt · 注视后按 G 画框"
      } ?? ""
    changed?(phase, reason, desc)
    if phase == .off {
      previous = nil
      screenID = nil
    }
    if phase == .tracking {
      if let previous, !previous.isTerminated { previous.activate(options: []) }
      self.previous = nil
    }
    if phase == .calibration {
      let p = CalibrationPanel(
        contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
      p.isReleasedWhenClosed = false
      p.hidesOnDeactivate = false
      p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 3)
      p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
      p.isOpaque = true
      p.hasShadow = false
      p.animationBehavior = .none
      let target = TargetView(frame: NSRect(origin: .zero, size: frame.size))
      p.contentView = target
      self.target = target
      p.onCancel = { [weak self] in self?.session.stop() }
      target.onCancel = p.onCancel
      panel = p
      NSApp.activate(ignoringOtherApps: true)
      p.setFrame(frame, display: true)
      p.makeKeyAndOrderFront(nil)
    }
  }
}
