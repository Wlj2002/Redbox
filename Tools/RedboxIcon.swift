import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
  for density in [1, 2] {
    let px = size * density
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    let outer = NSBezierPath(
      roundedRect: CGRect(x: 90, y: 90, width: 844, height: 844), xRadius: 192, yRadius: 192)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowBlurRadius = Double(px) * 0.026
    shadow.shadowOffset = NSSize(width: 0, height: -Double(px) * 0.014)
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.24)
    shadow.set()
    NSColor.black.setFill()
    outer.fill()
    NSGraphicsContext.restoreGraphicsState()
    let light = NSColor(srgbRed: 1, green: 0.35, blue: 0.29, alpha: 1)
    let dark = NSColor(srgbRed: 0.83, green: 0.05, blue: 0.17, alpha: 1)
    NSGradient(starting: light, ending: dark)?.draw(in: outer, angle: -70)
    let line = NSBezierPath(
      roundedRect: CGRect(x: 261, y: 311, width: 502, height: 402), xRadius: 53, yRadius: 53)
    line.lineWidth = 52
    NSColor.white.setStroke()
    line.stroke()
    for point in [(261, 713), (763, 713), (261, 311)] {
      let r = CGRect(x: point.0 - 48, y: point.1 - 48, width: 96, height: 96)
      let node = NSBezierPath(roundedRect: r, xRadius: 22, yRadius: 22)
      NSColor.white.setFill()
      node.fill()
      node.lineWidth = 13
      NSColor(srgbRed: 0.96, green: 0.2, blue: 0.23, alpha: 1).setStroke()
      node.stroke()
    }
    let pointer = NSBezierPath()
    pointer.move(to: NSPoint(x: 560, y: 523))
    for (x, y) in [(847, 391), (732, 356), (799, 242), (721, 198), (656, 318), (574, 237)] {
      pointer.line(to: NSPoint(x: x, y: y))
    }
    pointer.close()
    pointer.lineJoinStyle = .round
    pointer.lineWidth = 42
    NSColor.white.setStroke()
    pointer.stroke()
    NSColor(srgbRed: 0.148, green: 0.11, blue: 0.16, alpha: 1).setFill()
    pointer.fill()
    context.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    let name = "icon_\(size)x\(size)" + (density == 2 ? "@2x" : "") + ".png"
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: root.appendingPathComponent(name))
  }
}
