import AppKit
import ApplicationServices
import SwiftUI
import UniformTypeIdentifiers

@MainActor final class RedboxApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
  private let prefs = UserDefaults.standard
  private let state = WelcomeState()
  private let hotkey = CaptureShortcut()
  private let gaze = GazeController()
  private let floating = FloatingTools()
  private let delivery = ImageDelivery()
  private var window: NSWindow?
  private var content: NSHostingView<WelcomeView>?
  private var status: NSStatusItem!
  private var previous: NSRunningApplication?
  private var editor: AnnotationWorkspace?
  private var editorScreen: NSRect?
  private var captureTask: Task<Void, Never>?
  private var launched = false, quitting = false
  private var openOnStart: URL?
  private var permissionIntent: RedboxAction?
  private var openedFromPanel = false
  private var choosingFile = false
  private var editing: Bool { editor != nil || captureTask != nil || choosingFile }
  func applicationDidFinishLaunching(_ notification: Notification) {
    prefs.register(defaults: ["auto": true, "numbered": true])
    state.send = { [weak self] action in self?.dispatch(action) }
    status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    hotkey.trigger = { [weak self] in
      guard let self else { return }
      if let editor = self.editor {
        editor.close()
        return
      }
      if self.captureTask != nil {
        self.abortCapture()
        return
      }
      self.dispatch(.front)
    }
    delivery.notify = { [weak self] value in self?.floating.note(value) }
    floating.didChange = { [weak self] in self?.updateMenu() }
    gaze.changed = { [weak self] phase, reason, report in self?.gazeChanged(phase, reason, report) }
    gaze.look = { [weak self] point, error, steady, rect in
      guard let self else { return }
      self.editor?.gaze(
        point: point, error: error, steady: steady, enabled: self.editorScreen == rect)
    }
    let ws = NSWorkspace.shared.notificationCenter
    for name in [
      NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
      NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.willPowerOffNotification,
    ] {
      ws.addObserver(self, selector: #selector(suspend), name: name, object: nil)
    }
    DistributedNotificationCenter.default().addObserver(
      self, selector: #selector(suspend),
      name: NSNotification.Name("com.apple.screenIsLocked"), object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(checkDisplay),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    launched = true
    updatePermissions()
    if let url = openOnStart {
      openOnStart = nil
      openFile(url)
    } else {
      showPanel()
    }
  }
  func applicationDidBecomeActive(_ notification: Notification) {
    if launched && !editing && gaze.phase != .calibration { updatePermissions() }
  }
  func applicationDidResignActive(_ notification: Notification) {
    if gaze.phase == .calibration { gaze.stop("已离开校准画面，摄像头已关闭。") }
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    if !editing { showPanel() }
    return true
  }
  func application(_ application: NSApplication, open urls: [URL]) {
    guard let url = urls.first, url.isFileURL else { return }
    if !launched {
      openOnStart = url
      return
    }
    if editing || gaze.phase == .calibration {
      floating.note("请先完成当前操作。")
      return
    }
    openFile(url)
  }
  func applicationWillTerminate(_ notification: Notification) {
    quitting = true
    suspend()
    hotkey.disable()
    floating.closePins()
    NSWorkspace.shared.notificationCenter.removeObserver(self)
    DistributedNotificationCenter.default().removeObserver(self)
    NotificationCenter.default.removeObserver(self)
  }
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if gaze.phase == .authorizing { gaze.stop() }
    return true
  }
  @objc private func suspend() {
    if !Thread.isMainThread {
      DispatchQueue.main.async { [weak self] in self?.suspend() }
      return
    }
    abortCapture()
    openedFromPanel = false
    editor?.close()
    delivery.cancel()
    gaze.stop()
    floating.clearNote()
  }
  @objc private func checkDisplay() {
    gaze.checkScreen()
    if let f = editorScreen, !NSScreen.screens.contains(where: { $0.frame == f }) {
      editor?.close()
    }
  }

  private func frontApp() -> NSRunningApplication? {
    guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid()
    else { return nil }
    return app
  }
  private func showPanel(_ message: String = "") {
    if quitting || editing || gaze.phase == .calibration { return }
    if let current = frontApp() { previous = current }
    state.message = message
    if window == nil {
      let host = NSHostingView(rootView: WelcomeView(state: state))
      let w = NSWindow(
        contentRect: NSRect(origin: .zero, size: host.fittingSize),
        styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
      w.title = "Redbox"
      w.titlebarAppearsTransparent = true
      w.titleVisibility = .hidden
      w.standardWindowButton(.zoomButton)?.isHidden = true
      w.standardWindowButton(.miniaturizeButton)?.isHidden = true
      w.isReleasedWhenClosed = false
      w.isMovableByWindowBackground = true
      w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
      w.appearance = NSAppearance(named: .aqua)
      w.contentView = host
      w.delegate = self
      w.center()
      window = w
      content = host
    }
    resize()
    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
  }
  private func resize() {
    DispatchQueue.main.async { [weak self] in
      guard let self, let w = self.window, let host = self.content else { return }
      host.layoutSubtreeIfNeeded()
      let size = host.fittingSize
      if size.height > 0 && size.height < 900 {
        var rect = w.frame
        rect.origin.y = rect.maxY - ceil(size.height)
        rect.size = NSSize(width: 530, height: ceil(size.height))
        w.setFrame(w.constrainFrameRect(rect, to: w.screen), display: true)
      }
    }
  }
  private func updateMenu() {
    guard launched, !quitting else { return }
    let menu = NSMenu()
    func add(
      _ title: String, _ id: String, _ symbol: String? = nil, checked: Bool? = nil, key: String = ""
    ) {
      let item = NSMenuItem(title: title, action: #selector(menuAction(_:)), keyEquivalent: key)
      item.target = self
      item.representedObject = id
      if let symbol {
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      }
      if let checked { item.state = checked ? .on : .off }
      menu.addItem(item)
    }
    let eye = gaze.phase != .off
    status.button?.image = NSImage(
      systemSymbolName: eye ? "eye.fill" : "rectangle.dashed", accessibilityDescription: "Redbox")
    status.button?.toolTip = eye ? "Redbox · 眼动已开启" : "Redbox · 截图与标注"
    if eye {
      add("停止眼动并关闭摄像头", "eye", "video.slash")
      menu.addItem(.separator())
    }
    if editing {
      add("取消当前标注", "cancel", "xmark.circle")
    } else {
      add("选择窗口…", "pick", "macwindow")
      add("标注当前窗口" + (state.shortcut ? "    ⌥⌥ 空格" : ""), "front", "viewfinder")
      add("截取整块屏幕", "display", "display")
      menu.addItem(.separator())
      add("打开图片…", "file", "photo")
      add("粘贴图片", "clipboard", "doc.on.clipboard")
      add("试用示例", "sample", "hand.draw")
    }
    if floating.hasPins { add("关闭所有贴图", "pins", "pin.slash") }
    menu.addItem(.separator())
    add("自动识别区域", "auto", checked: prefs.bool(forKey: "auto"))
    add("多个红框自动编号", "numbered", checked: prefs.bool(forKey: "numbered"))
    if !eye { add("开启摄像头并校准眼动…", "eye", "eye") }
    if gaze.phase == .tracking { add("重新校准眼动", "retry", "scope") }
    menu.addItem(.separator())
    add("Redbox 设置", "settings", "gearshape", key: ",")
    add("使用指南", "help", "questionmark.circle")
    add("退出 Redbox", "quit", "power", key: "q")
    status.menu = menu
  }
  @objc private func menuAction(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? String else { return }
    switch id {
    case "settings": showPanel()
    case "cancel":
      abortCapture()
      editor?.close()
    case "auto", "numbered":
      prefs.set(!prefs.bool(forKey: id), forKey: id)
      updateMenu()
    case "pins": floating.closePins()
    case "pick": dispatch(.pick)
    case "front": dispatch(.front)
    case "display": dispatch(.display)
    case "file": dispatch(.file)
    case "clipboard": dispatch(.clipboard)
    case "sample": dispatch(.sample)
    case "eye": dispatch(.gaze)
    case "retry": dispatch(.recalibrate)
    case "quit": dispatch(.quit)
    case "help": dispatch(.help)
    default: break
    }
  }
  private func dispatch(_ action: RedboxAction) {
    if action == .quit {
      NSApp.terminate(nil)
      return
    }
    if action == .gaze && gaze.phase != .off {
      gaze.stop()
      return
    }
    guard !editing, gaze.phase != .calibration, gaze.phase != .authorizing else {
      floating.note("请先完成或取消当前操作。")
      return
    }
    delivery.cancel()
    floating.clearNote()
    state.message = ""
    resize()
    switch action {
    case .pick, .front, .display: take(action)
    case .file:
      let picker = NSOpenPanel()
      picker.allowedContentTypes = [.jpeg, .png, .heic, .tiff]
      picker.allowsMultipleSelection = false
      picker.canChooseDirectories = false
      picker.prompt = "打开并标注"
      NSApp.activate(ignoringOtherApps: true)
      choosingFile = true
      let ok = picker.runModal() == .OK
      choosingFile = false
      if ok, let url = picker.url { openFile(url) }
    case .clipboard:
      guard
        let data = NSPasteboard.general.data(forType: .png)
          ?? NSPasteboard.general.data(forType: .tiff),
        let cg = RedboxImages.decode(data)
      else {
        showPanel("剪贴板里没有可用的图片。请先复制一张图片。")
        return
      }
      showImage(cg)
    case .sample: if let cg = RedboxImages.sample() { showImage(cg) }
    case .gaze: gaze.start(previous: frontApp() ?? previous)
    case .recalibrate: gaze.retry()
    case .shortcut, .paste: changePermission(action)
    case .privacy: permissionsPanel()
    case .help:
      if let url = Bundle.main.url(forResource: "Guide", withExtension: "html") {
        NSWorkspace.shared.open(url)
      }
    case .quit: break
    }
  }
  private func openFile(_ url: URL) {
    guard url.isFileURL,
      let attrs = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
      attrs.isRegularFile == true, (attrs.fileSize ?? Int.max) <= 100_000_000,
      let data = try? Data(contentsOf: url, options: .mappedIfSafe),
      let cg = RedboxImages.decode(data)
    else {
      showPanel("无法打开图片。请使用 100 MB 以内、最长边不超过 8192 像素的常规图片。")
      return
    }
    showImage(cg)
  }
  private func showImage(_ cg: CGImage) {
    guard let shot = RedboxImages.shot(cg) else {
      showPanel("未找到可用屏幕。")
      return
    }
    openedFromPanel = window?.isVisible == true
    window?.orderOut(nil)
    present(shot)
  }
  private func abortCapture() {
    captureTask?.cancel()
    captureTask = nil
    updateMenu()
  }
  private func take(_ action: RedboxAction) {
    let pid = frontApp()?.processIdentifier ?? previous?.processIdentifier ?? 0
    let full = action == .display
    if full && !CGPreflightScreenCaptureAccess() {
      permissionsPanel()
      return
    }
    let systemPicker = action == .pick || (!full && (pid <= 0 || !CGPreflightScreenCaptureAccess()))
    openedFromPanel = window?.isVisible == true
    window?.orderOut(nil)
    captureTask = Task { [weak self] in
      do {
        try await Task.sleep(nanoseconds: 175_000_000)
        let shot: RedboxShot
        if systemPicker {
          shot = try await CaptureService.pickWindow()
        } else {
          shot = try await CaptureService.capture(pid: pid, fullScreen: full)
        }
        try Task.checkCancellation()
        self?.captureTask = nil
        self?.present(shot)
      } catch {
        guard let self, !Task.isCancelled else { return }
        self.captureTask = nil
        self.updateMenu()
        if error is CancellationError {
          if self.openedFromPanel { self.showPanel() }
        } else {
          self.showPanel(error.localizedDescription)
        }
      }
    }
    updateMenu()
  }
  private func present(_ shot: RedboxShot) {
    guard !quitting, editor == nil else { return }
    delivery.cancel()
    let work = AnnotationWorkspace()
    editor = work
    editorScreen = shot.screenFrame
    var restore = openedFromPanel
    work.onMessage = { [weak self] msg in self?.floating.note(msg) }
    work.onPin = { [weak self] data in
      restore = false
      self?.floating.pin(data)
    }
    work.onPick = { [weak self] data, catalog, id in
      restore = false
      self?.delivery.deliver(data, catalog, id)
    }
    work.onEnd = { [weak self, weak work] in
      guard let self, self.editor === work else { return }
      self.editor = nil
      self.editorScreen = nil
      self.updateMenu()
      if restore && self.openedFromPanel && !self.quitting && NSApp.isActive { self.showPanel() }
    }
    work.show(
      shot: shot, pid: shot.sourcePID ?? 0, auto: prefs.bool(forKey: "auto"),
      numbered: prefs.bool(forKey: "numbered"))
    updateMenu()
  }
  private func gazeChanged(_ phase: GazeSession.Phase, _ reason: String?, _ report: String) {
    state.tracking = phase == .tracking
    state.pending = phase == .authorizing || phase == .calibration
    state.report = report
    if phase == .calibration { window?.orderOut(nil) }
    if phase != .tracking { editor?.gaze(point: nil, error: 0, steady: false, enabled: false) }
    if phase == .tracking { floating.note(report + "。在标注窗口中使用。") }
    if let reason, !quitting { showPanel(reason) }
    updateMenu()
    resize()
  }
  private func updatePermissions() {
    state.screen = CGPreflightScreenCaptureAccess()
    state.accessibility = AXIsProcessTrusted()
    if state.accessibility, let pending = permissionIntent {
      permissionIntent = nil
      prefs.set(true, forKey: pending == .paste ? "paste" : "shortcut")
    }
    if prefs.bool(forKey: "shortcut") && state.accessibility {
      if !hotkey.enable() { state.message = "快捷键暂时不可用。仍可在菜单栏选择窗口。" }
    } else {
      hotkey.disable()
    }
    state.shortcut = hotkey.enabled
    state.paste = state.accessibility && prefs.bool(forKey: "paste")
    updateMenu()
    resize()
  }
  private func changePermission(_ action: RedboxAction) {
    guard AXIsProcessTrusted() else {
      let alert = NSAlert()
      alert.messageText = "需要辅助功能权限"
      alert.informativeText =
        (action == .shortcut ? "此权限用于识别双 Option + 空格。" : "此权限用于确认目标对话的输入框并粘贴。")
        + "你也可以不授权，使用菜单栏截图并手动粘贴。"
      alert.addButton(withTitle: "前往设置")
      alert.addButton(withTitle: "暂不开启")
      guard alert.runModal() == .alertFirstButtonReturn else {
        permissionIntent = nil
        return
      }
      permissionIntent = action
      let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
      _ = AXIsProcessTrustedWithOptions(opts as CFDictionary)
      state.message = "请在辅助功能中允许 Redbox，然后回到此窗口。"
      resize()
      return
    }
    permissionIntent = nil
    let key = action == .paste ? "paste" : "shortcut"
    prefs.set(!prefs.bool(forKey: key), forKey: key)
    updatePermissions()
  }
  private func permissionsPanel() {
    updatePermissions()
    let a = NSAlert()
    a.messageText = "Redbox 权限"
    a.informativeText =
      "屏幕录制  ·  " + (state.screen ? "已允许" : "未允许") + "\n用于直接截取当前窗口或整屏。你可以只用系统窗口选择器。\n\n辅助功能  ·  "
      + (state.accessibility ? "已允许" : "未允许") + "\n双 Option 快捷键和自动粘贴需在面板上分别开启。\n\n摄像头仅在你主动开启眼动时使用。"
    a.addButton(withTitle: "完成")
    a.addButton(withTitle: "屏幕录制…")
    a.addButton(withTitle: "辅助功能…")
    a.addButton(withTitle: "摄像头…")
    NSApp.activate(ignoringOtherApps: true)
    let result = a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    guard (1...3).contains(result) else { return }
    if result == 1 && !state.screen && CGRequestScreenCaptureAccess() {
      updatePermissions()
      return
    }
    let key = ["Privacy_ScreenCapture", "Privacy_Accessibility", "Privacy_Camera"][result - 1]
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + key) {
      NSWorkspace.shared.open(url)
    }
  }
}

#if !REDBOX_TESTS
  @main enum RedboxMain {
    @MainActor static func main() {
      let app = NSApplication.shared
      let delegate = RedboxApp()
      app.setActivationPolicy(.accessory)
      app.delegate = delegate
      withExtendedLifetime(delegate) { app.run() }
    }
  }
#endif
