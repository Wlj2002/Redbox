import Foundation
import CoreFoundation

/// Private per-run message port. A poll contains no gaze data. Send a screen
/// coordinate only when an editor on the calibrated display has opted in.
final class EditorBridge {
    enum State: String { case offline, idle, editing, other, busy }
    private let queue = DispatchQueue(label:"local.redbox.gaze.bridge")
    private var port: CFMessagePort?
    private var missed = 0
    private var busy = false
    private var nextPoll = 0.0
    private var stopped = false
    private(set) var state: State = .offline
    private let name = "redbox.gaze." + UUID().uuidString
    var onChange: ((State) -> Void)?

    private func request(_ id: Int32, _ string: String = "") -> String? {
        guard let port, CFMessagePortIsValid(port) else { return nil }
        var reply: Unmanaged<CFData>?
        let code = CFMessagePortSendRequest(port, id, Data(string.utf8) as CFData, 0.08, 0.10,
                                                CFRunLoopMode.defaultMode.rawValue, &reply)
        guard code == kCFMessagePortSuccess, let result = reply?.takeRetainedValue() else { return nil }
        return String(data:result as Data,encoding:.utf8)
    }
    private func complete(response: String?) {
        if let state=response.flatMap(State.init(rawValue:)) {
            missed=0
            complete(state)
        } else {
            missed+=1
            complete(missed<10 ? .busy : .offline)
        }
    }
    private func complete(_ next: State) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.busy = false
            if self.state != next {
                self.state=next
                self.onChange?(next)
            }
        }
    }

    func connect(display: UInt32, resources: URL) {
        guard !busy, !stopped else { return }
        let script = resources.appendingPathComponent("redbox_bridge.lua")
        // Use only the Hammerspoon CLI supplied on this Mac. Never pass Lua
        // source on a command line and do not involve a shell.
        let installed = "/Applications/Hammerspoon.app/Contents/Frameworks/hs/hs"
        guard FileManager.default.isExecutableFile(atPath:installed),
              FileManager.default.fileExists(atPath:script.path) else { return }
        busy=true
        queue.async { [self] in
            let p = Process(), output = Pipe()
            p.executableURL = URL(fileURLWithPath:installed)
            p.arguments = ["-t","4",script.path,name,String(display)]
            p.standardOutput = output; p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { complete(.offline);return }
            p.waitUntilExit()
            guard p.terminationStatus==0, let response = try? output.fileHandleForReading.readToEnd(),
                  String(decoding:response,as:UTF8.self).contains("redbox-bridge-ready") else {
                complete(.offline);return
            }
            port=CFMessagePortCreateRemote(nil,name as CFString)
            let result = request(1)
            complete(response:result)
        }
    }
    func tick(point: XY?, error: Double, steady: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        guard !busy, !stopped, state != .offline, now >= nextPoll else { return }
        busy=true
        let editing = state == .editing
        nextPoll = now + (editing ? 0.024 : 0.16)
        let payload: String?
        if editing, let point, point.finite, error.isFinite {
            payload=String(format:"%.2f %.2f %.2f %d",locale:Locale(identifier:"en_US_POSIX"),point.x,point.y,error,steady ? 1 : 0)
        } else { payload=nil }
        queue.async { [self] in
            let result = request(editing ? (payload == nil ? 3 : 2) : 1,payload ?? "")
            complete(response:result)
        }
    }
    func disconnect() {
        if stopped { return }
        stopped=true; state = .offline; onChange=nil
        queue.async { [self] in
            _ = request(4)
            if let port { CFMessagePortInvalidate(port) }
            port=nil
        }
    }
}
