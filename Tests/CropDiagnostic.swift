import CoreGraphics
import Foundation
import ImageIO

// Diagnostic only. Eye strips have no face or landmarks. Use equivalent fixed
// ranges as defined by the crop. No labels inform these rectangles.
func extract(_ file: URL) throws -> Features {
  let url = file as CFURL
  guard let source = CGImageSourceCreateWithURL(url, nil),
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
  else { throw TrackingIssue.absent }
  let w = image.width
  let h = image.height
  let gray = CGColorSpaceCreateDeviceGray()
  let ctx = CGContext(
    data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: gray,
    bitmapInfo: CGImageAlphaInfo.none.rawValue)!
  ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
  let px = ctx.data!.assumingMemoryBound(to: UInt8.self)
  func eye(_ x: Double) -> EyeLandmarks {
    let width = Double(w) * 0.339
    func pt(_ dx: Double, _ dy: Double) -> XY {
      XY(x: x * Double(w) + dx * width, y: 0.574 * Double(h) + dy * width)
    }
    return EyeLandmarks(
      outline: [
        pt(-0.5, 0), pt(-0.25, -0.148), pt(0, -0.183), pt(0.25, -0.148), pt(0.5, 0), pt(0, 0.183),
      ], pupil: nil)
  }
  let result = try EyeSampler.measure(
    EyePair(left: eye(1.0 / 6), right: eye(5.0 / 6), yaw: 0, pitch: 0), width: w, height: h
  ) { x, y in
    let col = Int(x)
    let row = Int(y)
    let u = x - Double(col)
    let v = y - Double(row)
    let a = row * w + col
    let b = a + w
    let s = Double(px[a]) * (1 - u) + Double(px[a + 1]) * u
    let t = Double(px[b]) * (1 - u) + Double(px[b + 1]) * u
    return s * (1 - v) + t * v
  }
  withExtendedLifetime(ctx) {}
  return result
}
/// Small held-out diagnostic on the public eye-gaze-rgb-dataset. Each strip
/// is a single image. No multi-frame smoothing, Vision or live camera is used.
/// Sampled by target coordinates alone, before examining predictions:
/// first 450 rows, nearest unused to the 3x3 calibration and 6x6 cell centers,
/// then rows [800,2000), nearest unused to 4x4 cell centers.
@main enum CropDiagnostic {
  enum Failure: Error { case missingData, invalidCoordinate }
  private static let training = [415, 420, 86, 175, 98, 144, 432, 102, 67]
  private static let early = [
    344, 221, 309, 169, 127, 87, 412, 311, 153, 217, 392, 367, 177, 199, 257, 375, 380, 139,
    210, 201, 77, 62, 204, 355, 130, 74, 402, 318, 356, 148, 71, 183, 434, 248, 247, 246,
  ]
  private static let late = [
    904, 1898, 1317, 976, 1831, 913, 963, 1884, 1838, 950, 921, 1562, 940, 1872, 1290, 1678,
  ]

  static func main() throws {
    precondition(Set(training + early + late).count == 61)
    let root = URL(fileURLWithPath: CommandLine.arguments[1])
    let csv = try String(contentsOf: root.appendingPathComponent("coords.csv"), encoding: .utf8)
    var targets = [String: XY]()
    // The published coordinate maxima are 1439 and 899. This size is an inference.
    let width = 1440.0
    let height = 900.0
    for line in csv.split(whereSeparator: \.isNewline) {
      let fields = line.split(separator: ",")
      guard fields.count == 3, let x = Double(fields[1]), let y = Double(fields[2]),
        (0..<width).contains(x), (0..<height).contains(y)
      else { throw Failure.invalidCoordinate }
      targets[String(fields[0])] = XY(x: x / width, y: y / height)
    }
    func read(_ id: Int) throws -> Fixation {
      let name = String(format: "eye_%04d.png", id)
      guard let target = targets[name] else { throw Failure.missingData }
      let file = root.appendingPathComponent("images").appendingPathComponent(name)
      return Fixation(target: target, sample: try extract(file))
    }
    guard let model = GazeModel.train(try training.map(read)) else {
      print("The nine eye crops did not pass the calibration fit check.")
      exit(1)
    }
    print("Diagnostic only. Selected family:", model.family)
    func error(_ a: XY, _ b: XY) -> Double {
      hypot(width * (a.x - b.x), height * (a.y - b.y)) / hypot(width, height)
    }
    for (label, ids) in [("early", early), ("late", late), ("all", early + late)] {
      var errors = [Double]()
      var baseline = [Double]()
      var hits = 0
      for row in try ids.map(read) {
        let p = model.raw(row.sample)
        errors.append(error(p, row.target))
        baseline.append(error(.center, row.target))
        if (p.x >= 0.5) == (row.target.x >= 0.5) && (p.y >= 0.5) == (row.target.y >= 0.5) {
          hits += 1
        }
      }
      print(
        label, "median fraction of diagonal", median(errors),
        "fixed center", median(baseline), "quadrant hits", hits, "of", ids.count)
    }
  }
}
