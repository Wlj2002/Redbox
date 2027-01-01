import AppKit
import ImageIO

enum RedboxImages {
  static func decode(_ data: Data) -> CGImage? {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil),
      let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
      let w = props[kCGImagePropertyPixelWidth] as? Int,
      let h = props[kCGImagePropertyPixelHeight] as? Int,
      w > 0, h > 0, w <= 8192, h <= 8192, w * h <= 36_000_000
    else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceThumbnailMaxPixelSize: max(w, h),
    ]
    return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
  }
  @MainActor static func shot(_ cg: CGImage) -> RedboxShot? {
    guard
      let s = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
        ?? NSScreen.main
    else { return nil }
    let rect = s.visibleFrame
    let w = CGFloat(cg.width)
    let h = CGFloat(cg.height)
    let ratio = min(1, (rect.width - 60) / w, (rect.height - 128) / h)
    let size = CGSize(width: w * ratio, height: h * ratio)
    let f = CGRect(
      x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width,
      height: size.height)
    return RedboxShot(image: cg, windowFrame: f, screenFrame: s.frame)
  }

  // A self-contained canvas to try the editor with no file, clipboard or
  // screen permission. These labels are fictitious, not real user data.
  @MainActor static func sample() -> CGImage? {
    let width = 1000
    let height = 586
    guard
      let cg = CGContext(
        data: nil, width: width * 2, height: height * 2, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    cg.scaleBy(x: 2, y: 2)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: false)
    defer { NSGraphicsContext.restoreGraphicsState() }
    let ink = NSColor(srgbRed: 0.09, green: 0.12, blue: 0.18, alpha: 1)
    let muted = NSColor(srgbRed: 0.37, green: 0.42, blue: 0.51, alpha: 1)
    let tint = NSColor(srgbRed: 0.98, green: 0.32, blue: 0.28, alpha: 1)
    let back = NSColor(srgbRed: 0.954, green: 0.963, blue: 0.975, alpha: 1)
    func box(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: NSColor, _ radius: Int = 0) {
      color.setFill()
      let r = NSRect(x: x, y: height - y - h, width: w, height: h)
      NSBezierPath(roundedRect: r, xRadius: CGFloat(radius), yRadius: CGFloat(radius)).fill()
    }
    func txt(
      _ text: String, _ x: Int, _ y: Int, _ size: CGFloat, _ color: NSColor,
      _ weight: NSFont.Weight = .regular
    ) {
      let attr: [NSAttributedString.Key: Any] = [
        .foregroundColor: color, .font: NSFont.systemFont(ofSize: size, weight: weight),
      ]
      (text as NSString).draw(
        at: NSPoint(x: CGFloat(x), y: CGFloat(height - y) - ceil(size * 1.24)), withAttributes: attr
      )
    }
    box(0, 0, width, height, back)
    box(0, 0, width, 64, .white)
    box(35, 20, 24, 24, tint, 6)
    txt("Redbox  /  示例画布", 72, 19, 18, ink, .semibold)
    txt("试着圈出最高的一根柱子，或给下方的文字画个框", 525, 22, 15, muted)
    txt("本周阅读", 44, 94, 30, ink, .bold)
    txt("阅读时长  ·  分钟", 45, 141, 16, muted)
    box(44, 190, 570, 350, .white, 16)
    for y in [250, 311, 372, 433] { box(78, y, 500, 1, back) }
    for (i, t) in [32, 45, 28, 55, 71, 38, 46].enumerated() {
      let x = 87 + 71 * i
      let h = t * 3
      box(
        x, 456 - h, 45, h,
        i == 4 ? tint : NSColor(srgbRed: 0.99, green: 0.78, blue: 0.74, alpha: 1), 7)
      txt(String(t), x + 12, 425 - h, 16, i == 4 ? tint : muted, .semibold)
      txt("周" + ["一", "二", "三", "四", "五", "六", "日"][i], x + 7, 474, 15, muted)
    }
    box(638, 190, 318, 155, .white, 16)
    txt("累计时长", 668, 218, 16, muted)
    txt("5 小时 15 分钟", 668, 262, 30, ink, .semibold)
    box(638, 365, 318, 175, .white, 16)
    txt("操作提示", 668, 390, 16, muted)
    txt("拖动边角可以调整大小", 668, 427, 17, ink, .medium)
    txt("⌘C  复制标注好的图片", 668, 458, 16, ink)
    txt("Esc  退出标注", 668, 490, 16, ink)
    return cg.makeImage()
  }
}

@MainActor final class PinImage: NSImageView {
  var dismiss: (() -> Void)?
  override var mouseDownCanMoveWindow: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) {
    if event.clickCount >= 2 { dismiss?() } else { window?.performDrag(with: event) }
  }
  override func rightMouseDown(with event: NSEvent) { dismiss?() }
}

@MainActor final class FloatingTools {
  private var pins: [UUID: NSPanel] = [:]
  private var messagePanel: NSPanel?
  private var hide: DispatchWorkItem?
  var hasPins: Bool { !pins.isEmpty }
  var didChange: (() -> Void)?
  func pin(_ png: Data) {
    guard let image = NSImage(data: png), let screen = NSScreen.main, image.size.width > 0,
      image.size.height > 0
    else { return }
    let f = screen.visibleFrame
    let ratio = min(1, f.width * 0.43 / image.size.width, f.height * 0.50 / image.size.height)
    let size = NSSize(
      width: ceil(image.size.width * ratio), height: ceil(image.size.height * ratio))
    let key = UUID()
    let p = NSPanel(
      contentRect: NSRect(
        x: f.midX - size.width / 2, y: f.midY - size.height / 2, width: size.width,
        height: size.height),
      styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    let view = PinImage(frame: NSRect(origin: .zero, size: size))
    view.image = image
    view.imageScaling = .scaleProportionallyUpOrDown
    view.toolTip = "拖动移动，双击或右键关闭"
    view.dismiss = { [weak self] in
      self?.pins.removeValue(forKey: key)?.orderOut(nil)
      self?.didChange?()
    }
    p.contentView = view
    p.level = .floating
    p.isReleasedWhenClosed = false
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = true
    p.hidesOnDeactivate = false
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    pins[key] = p
    p.orderFrontRegardless()
    didChange?()
  }
  func closePins() {
    pins.values.forEach { $0.orderOut(nil) }
    pins.removeAll()
    didChange?()
  }
  func clearNote() {
    hide?.cancel()
    messagePanel?.orderOut(nil)
    messagePanel = nil
  }
  func note(_ message: String) {
    clearNote()
    guard
      let f =
        (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?
        .visibleFrame
    else { return }
    let label = NSTextField(wrappingLabelWithString: message)
    label.font = NSFont.systemFont(ofSize: 14, weight: .medium)
    label.textColor = .white
    label.alignment = .center
    let width = min(f.width - 40, min(570, max(204, label.fittingSize.width + 36)))
    label.preferredMaxLayoutWidth = width - 28
    let h = ceil(label.fittingSize.height) + 23
    let p = NSPanel(
      contentRect: NSRect(x: f.midX - width / 2, y: f.minY + 66, width: width, height: h),
      styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    p.level = .popUpMenu
    p.ignoresMouseEvents = true
    p.hidesOnDeactivate = false
    p.isReleasedWhenClosed = false
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = true
    let view = NSView(frame: NSRect(x: 0, y: 0, width: width, height: h))
    view.wantsLayer = true
    view.layer?.cornerRadius = 13
    view.layer?.backgroundColor =
      NSColor(srgbRed: 0.085, green: 0.103, blue: 0.15, alpha: 0.95).cgColor
    label.frame = NSRect(x: 14, y: 11, width: width - 28, height: h - 22)
    view.addSubview(label)
    p.contentView = view
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    messagePanel = p
    p.orderFrontRegardless()
    let hide = DispatchWorkItem { [weak self] in self?.clearNote() }
    self.hide = hide
    DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: hide)
  }
}
