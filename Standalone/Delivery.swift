import AppKit
import ApplicationServices

/// No Return or “send” action. The only generated key is Command-V, routed
/// to a single verified process, and only for an explicit user selection.
@MainActor final class ImageDelivery {
  var notify: ((String) -> Void)?
  private var operation: Task<Void, Never>?
  func cancel() {
    operation?.cancel()
    operation = nil
  }

  private func read(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
    AXUIElementSetMessagingTimeout(node, 0.045)
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(node, key as CFString, &value) == .success else {
      return nil
    }
    return value
  }
  private func element(_ node: AXUIElement, _ key: String) -> AXUIElement? {
    guard let v = read(node, key), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    return (v as! AXUIElement)
  }
  private func isComposer(_ node: AXUIElement, window: AXUIElement, claude: Bool, id: String)
    -> Bool
  {
    guard read(node, "AXRole") as? String == "AXTextArea",
      let w = element(node, "AXWindow"), CFEqual(w, window)
    else { return false }
    func classes(_ item: AXUIElement) -> [String] {
      read(item, "AXDOMClassList") as? [String] ?? []
    }
    let list = classes(node)
    guard list.contains("ProseMirror") else { return false }
    guard claude else {
      guard let parent = element(node, "AXParent") else { return false }
      return classes(parent).contains { $0.contains("ComposerLayoutBody") }
    }
    guard list.contains("tiptap") else { return false }
    var prompt = false
    var primary = false
    var cur = node
    for _ in 0..<35 {
      guard let parent = element(cur, "AXParent") else { return false }
      cur = parent
      if read(parent, "AXRole") as? String == "AXWebArea" {
        guard prompt && primary, let raw = read(parent, "AXURL") else { return false }
        let url = (raw as? URL) ?? URL(string: (raw as? String) ?? "")
        guard let url, url.scheme == "https", url.host == "claude.ai" else { return false }
        return id == "new-claude"
          ? ["/epitaxy", "/epitaxy/"].contains(url.path) : url.path == "/epitaxy/" + id
      }
      let c = classes(parent)
      if c.contains("epitaxy-prompt") { prompt = true }
      if c.contains("dframe-pane-primary") { primary = true }
    }
    return false
  }
  private func focused(_ pid: pid_t, _ bundle: String, _ id: String, _ catalog: ConversationCatalog)
    -> AXUIElement?
  {
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
      NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == bundle
    else { return nil }
    let app = AXUIElementCreateApplication(pid)
    guard let win = element(app, "AXFocusedWindow"), let main = element(app, "AXMainWindow"),
      CFEqual(win, main),
      let field = element(app, "AXFocusedUIElement"), read(field, "AXFocused") as? Bool == true,
      isComposer(field, window: win, claude: bundle == "com.anthropic.claudefordesktop", id: id),
      catalog.matches(id, windowTitle: read(win, "AXTitle") as? String ?? "", pid: pid)
    else { return nil }
    return field
  }
  func deliver(_ png: Data, _ catalog: ConversationCatalog, _ id: String) {
    cancel()
    let pb = NSPasteboard.general
    pb.clearContents()
    guard pb.setData(png, forType: .png) else {
      notify?("复制失败，请再试一次。")
      return
    }
    let count = pb.changeCount
    let manual = "截图已复制，核对目标对话后按 ⌘V 粘贴。"
    guard let bundle = catalog.bundleID(id), catalog.open(id) else {
      notify?(manual)
      return
    }
    guard AXIsProcessTrusted(), UserDefaults.standard.bool(forKey: "paste") else {
      notify?(manual)
      return
    }
    operation = Task { [weak self] in
      guard let self else { return }
      var previous: AXUIElement?
      var target: pid_t?
      let limit = ProcessInfo.processInfo.systemUptime + 4.0
      while !Task.isCancelled && ProcessInfo.processInfo.systemUptime < limit {
        try? await Task.sleep(nanoseconds: 160_000_000)
        guard !Task.isCancelled else { return }
        guard count == pb.changeCount else {
          notify?("剪贴板已更新，已停止粘贴。")
          return
        }
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == bundle
        else {
          if target != nil { break }
          continue
        }
        if target != nil && target != app.processIdentifier { break }
        let pid = app.processIdentifier
        target = pid
        guard let field = focused(pid, bundle, id, catalog) else {
          previous = nil
          continue
        }
        guard let old = previous, CFEqual(old, field) else {
          previous = field
          continue
        }
        guard count == pb.changeCount,
          NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
          NSApp.currentEvent?.type != .keyDown,
          NSEvent.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty,
          let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
          let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false)
        else { break }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        up.postToPid(pid)
        return
      }
      if !Task.isCancelled { notify?(manual) }
    }
  }
}
