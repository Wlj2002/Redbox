import Foundation

final class MockCamera: EyeInput {
  var onFrame: ((Result<Features, TrackingIssue>, Double) -> Void)?
  var onError: ((CameraFailure) -> Void)?
  var onStart: (() -> Void)?
  var starts = 0, stops = 0
  func start() { starts += 1 }
  func stop() { stops += 1 }
}
@main enum Lifecycle {
  static func main() {
    let camera = MockCamera()
    var time = 1.0
    let s = GazeSession(now: { time })
    let size = XY(x: 1680, y: 1050)
    var problem: String?
    var target = XY.center
    var count = 0
    var failed = 0
    s.changed = { _, why in problem = why }
    s.progress = { info in target = info.target }
    s.updated = { reading in
      switch reading {
      case .success: count += 1
      case .failure: failed += 1
      }
    }
    precondition(s.phase == .off && camera.starts == 0)
    s.start(using: camera, screenSize: size)
    s.start(using: camera, screenSize: size)
    precondition(camera.starts == 1 && s.phase == .authorizing)
    let late = camera.onStart!
    s.stop()
    late()
    precondition(s.phase == .off && camera.stops == 1)
    s.start(using: camera, screenSize: size)
    late()
    precondition(s.phase == .authorizing)
    camera.onError?(.denied)
    precondition(s.phase == .off && problem != nil && camera.stops == 2)
    s.start(using: camera, screenSize: size)
    camera.onStart?()
    precondition(s.phase == .calibration)
    func frame(_ override: XY? = nil) {
      let observed = override ?? target
      time += 1.0 / 24
      let p = Pose(center: .center, span: 0.12, yaw: 0, pitch: 0, roll: 0)
      let data = Features(
        eyes: [0.15 * observed.x, 0.09 * observed.y, 0, 0, 0.25, 0],
        texture: [Double](repeating: 0, count: 96), pose: p)
      camera.onFrame?(.success(data), time)
      s.watchdog()
    }
    for _ in 0..<600 {
      if s.phase == .tracking { break }
      frame()
    }
    precondition(s.phase == .tracking && s.accuracy?.usable == true)
    frame()
    precondition(count == 1)
    time += 0.5
    s.watchdog()
    precondition(failed == 1)
    time += 4
    s.watchdog()
    precondition(s.phase == .off && camera.stops == 3 && s.accuracy == nil)
    frame()
    precondition(count == 1)
    s.start(using: camera, screenSize: size)
    camera.onStart?()
    for _ in 0..<670 {
      time += 0.05
      camera.onFrame?(.failure(.absent), time)
      s.watchdog()
    }
    precondition(s.phase == .off && camera.stops == 4)
    s.start(using: camera, screenSize: size)
    time += 61
    s.watchdog()
    precondition(s.phase == .off && camera.stops == 5)
    s.start(using: camera, screenSize: size)
    camera.onStart?()
    camera.onError?(.interrupted)
    s.stop()
    precondition(s.phase == .off && camera.stops == 6)
    // Validation points do not contribute to model selection. A deliberately
    // inconsistent set must tear down the session without exposing a point.
    s.start(using: camera, screenSize: size)
    camera.onStart?()
    for _ in 0..<680 {
      if s.phase != .calibration { break }
      let observed =
        Calibration.checks.contains(target) ? XY(x: 1 - target.x, y: 1 - target.y) : target
      frame(observed)
    }
    precondition(s.phase == .off && camera.stops == 7 && problem?.contains("偏差过大") == true)
    precondition(count == 1 && s.accuracy == nil)
    s.start(using: camera, screenSize: size)
    camera.onStart?()
    for _ in 0..<600 {
      if s.phase == .tracking { break }
      frame()
    }
    precondition(s.phase == .tracking && camera.starts == 8)
    // Recalibration must discard both the prior fit and display signals
    // without starting a second video session.
    s.calibrate(screenSize: size)
    precondition(s.phase == .calibration && s.accuracy == nil && target == .center)
    for _ in 0..<600 {
      if s.phase == .tracking { break }
      frame()
    }
    precondition(s.phase == .tracking && camera.starts == 8 && camera.stops == 7)
    frame()
    precondition(count == 2)
    let staleFrame = camera.onFrame
    let staleError = camera.onError
    s.stop()
    s.start(using: camera, screenSize: size)
    staleFrame?(.failure(.blink), time + 0.02)
    staleError?(.interrupted)
    precondition(s.phase == .authorizing && failed == 1 && count == 2)
    camera.onStart?()
    for i in 0..<660 {
      if s.phase == .off { break }
      if i % 3 == 0 {
        frame()
      } else {
        time += 1.0 / 24
        camera.onFrame?(.failure(.many), time)
        s.watchdog()
      }
    }
    precondition(s.phase == .off && camera.stops == 9 && problem?.contains("校准未完成") == true)
    print(
      "PASS rejected independent checks, recalibration, delayed callback isolation and stalled progress"
    )
    print(
      "PASS camera lifecycle, denied access, late callbacks, recovery, 9+4 stream, staleness, timeout, cleanup"
    )
  }
}
