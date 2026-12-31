import CoreGraphics
import Foundation
@main enum Probe {
    static func main() {
        let bridge = EditorBridge()
        let start = ProcessInfo.processInfo.systemUptime
        let mode = CommandLine.arguments.count>2 ? CommandLine.arguments[2]:"idle"
        let limit = mode=="live" ? 6.0:2.2
        var seen = false
        bridge.onChange={ state in
            print("bridge",state.rawValue)
            if state == .editing || (state == .idle && mode=="idle") {seen = true}
        }
        bridge.connect(display:CGMainDisplayID(),resources:URL(fileURLWithPath:CommandLine.arguments[1]))
        let timer = Timer.scheduledTimer(withTimeInterval:0.033,repeats:true) { timer in
            let t = ProcessInfo.processInfo.systemUptime-start
            bridge.tick(point:mode == "live" && t<4.8 ? XY(x:400,y:220):nil,error:62,steady:true)
            if t>limit {
                timer.invalidate()
                bridge.disconnect()
                DispatchQueue.main.asyncAfter(deadline:.now()+0.15){ exit(seen ? 0:1) }
            }
        }
        _ = timer
        RunLoop.main.run()
    }
}
