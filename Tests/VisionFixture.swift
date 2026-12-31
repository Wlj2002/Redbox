import CoreImage
import CoreVideo
import Foundation

/// Manual test of exactly the Vision path used by the camera. The input is
/// scikit-image's public-domain NASA astronaut sample, not a webcam recording.
@main enum VisionFixture {
  /// Both common camera paths use a separate luma plane. Exercise the
  /// video-range offset and plane stride explicitly, without a live camera.
  static func planar(_ input: CVPixelBuffer, full: Bool) -> CVPixelBuffer {
    let w = CVPixelBufferGetWidth(input)
    let h = CVPixelBufferGetHeight(input)
    let type =
      full
      ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
      : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    var output: CVPixelBuffer?
    precondition(
      CVPixelBufferCreate(
        nil, w, h, type,
        [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary, &output)
        == kCVReturnSuccess)
    let dst = output!
    precondition(CVPixelBufferLockBaseAddress(input, .readOnly) == kCVReturnSuccess)
    precondition(CVPixelBufferLockBaseAddress(dst, []) == kCVReturnSuccess)
    defer {
      CVPixelBufferUnlockBaseAddress(input, .readOnly)
      CVPixelBufferUnlockBaseAddress(dst, [])
    }
    let source = CVPixelBufferGetBaseAddress(input)!.assumingMemoryBound(to: UInt8.self)
    let row = CVPixelBufferGetBytesPerRow(input)
    let luma = CVPixelBufferGetBaseAddressOfPlane(dst, 0)!.assumingMemoryBound(to: UInt8.self)
    let step = CVPixelBufferGetBytesPerRowOfPlane(dst, 0)
    let chroma = CVPixelBufferGetBaseAddressOfPlane(dst, 1)!
    memset(
      chroma, 128,
      CVPixelBufferGetBytesPerRowOfPlane(dst, 1) * CVPixelBufferGetHeightOfPlane(dst, 1))
    for y in 0..<h {
      for x in 0..<w {
        let i = y * row + 4 * x
        let k =
          0.114 * Double(source[i]) + 0.587 * Double(source[i + 1]) + 0.299 * Double(source[i + 2])
        luma[y * step + x] = UInt8(clamping: Int((full ? k : 16.0 + k * (219.0 / 255.0)).rounded()))
      }
    }
    return dst
  }
  static func main() throws {
    let path = CommandLine.arguments[1]
    guard let picture = CIImage(contentsOf: URL(fileURLWithPath: path)) else {
      fatalError("missing fixture")
    }
    let context = CIContext(options: [.useSoftwareRenderer: true])
    let image = picture.transformed(by: CGAffineTransform(scaleX: 2, y: 2))
    let scenarios = ["single", "blank", "pair"]
    var problems: [String] = []
    for kind in scenarios {
      var buffer: CVPixelBuffer?
      let width = kind == "pair" ? 1850 : 1024
      let height = 1024
      guard
        CVPixelBufferCreate(
          nil, width, height, kCVPixelFormatType_32BGRA,
          [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary, &buffer)
          == kCVReturnSuccess, let buffer
      else { fatalError("buffer") }
      let scene: CIImage
      switch kind {
      case "blank": scene = CIImage(color: .gray)
      case "pair":
        scene = image.composited(
          over: image.transformed(by: CGAffineTransform(translationX: 835, y: 0)))
      default: scene = image
      }
      context.render(
        scene, to: buffer, bounds: CGRect(x: 0, y: 0, width: width, height: height),
        colorSpace: CGColorSpaceCreateDeviceRGB())
      if kind == "single" {
        for full in [true, false] {
          let frame = planar(buffer, full: full)
          guard case .success(let data) = VisionEyes.analyze(frame), data.valid else {
            problems.append("unsupported luma plane, full range = \(full)")
            continue
          }
          print("PASS bi-planar luma", full ? "full range" : "video range")
        }
      }
      let result = VisionEyes.analyze(buffer)
      switch result {
      case .success(let data) where kind == "single" && data.valid:
        print("PASS one face, both eyes and appearance vector")
      case .failure(.absent) where kind == "blank": print("PASS blank frame rejected")
      case .failure(.many) where kind == "pair": print("PASS multiple faces rejected")
      case .failure(let issue): problems.append("\(kind) rejected: \(issue)")
      default: problems.append("unexpected detection: \(kind)")
      }
    }
    if !problems.isEmpty {
      print(problems)
      exit(1)
    }
  }
}
