import Foundation

/// Optional test for a Mac running Hammerspoon. Only ever load the isolated
/// test wrapper. It replaces both the editor module and the bridge globals.
@main enum Probe {
  static func main() {
    let bridge = EditorBridge()
    let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("Hammerspoon")
    let expected: [EditorBridge.State] = [
      .idle, .busy, .other, .editing, .busy, .editing, .busy, .idle,
    ]
    var states: [EditorBridge.State] = []
    var sentFirst = false
    let start = ProcessInfo.processInfo.systemUptime
    bridge.onChange = { state in states.append(state) }
    bridge.connect(display: 101, resources: resources)
    let timer = Timer.scheduledTimer(withTimeInterval: 0.23, repeats: true) { timer in
      if states == expected || ProcessInfo.processInfo.systemUptime - start > 6 {
        timer.invalidate()
        bridge.disconnect()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
          guard states == expected else {
            print("Unexpected port responses", states.map(\.rawValue))
            exit(1)
          }
          print("PASS isolated IPC, alternate display, hidden editor, picker, loss and recovery")
          exit(0)
        }
        return
      }
      let valid = !sentFirst || states.count > 4
      if bridge.state == .editing { sentFirst = true }
      bridge.tick(point: valid ? XY(x: 400, y: 220) : nil, error: 62, steady: true)
    }
    _ = timer
    RunLoop.main.run()
  }
}
