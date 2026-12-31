import Foundation

/// Session ownership is deliberately independent of the UI. A stopped input
/// cannot reopen the camera or deliver late readings after a restart.
final class GazeSession {
    enum Phase: Equatable { case off, authorizing, calibration, tracking }
    private(set) var phase: Phase = .off
    private var input: EyeInput?
    private var calibration: Calibration?
    private var tracker: Tracker?
    private var lastFrame = 0.0, lastSeen = 0.0, lastStep = 0.0
    private var stale = false
    private var epoch = 0
    private var timer: Timer?
    private let now: () -> Double
    private(set) var accuracy: Validation?
    var changed: ((Phase, String?) -> Void)?
    var progress: ((Calibration) -> Void)?
    var updated: ((Result<Tracker.Reading,TrackingIssue>) -> Void)?
    init(now: @escaping ()->Double = { ProcessInfo.processInfo.systemUptime }) { self.now = now }
    func start(using source: EyeInput, screenSize: XY) {
        guard phase == .off else { return }
        epoch += 1
        let run = epoch
        phase = .authorizing
        input = source
        source.onFrame = { [weak self] sample, time in
            guard let self, run == self.epoch else { return }
            self.process(sample,at:time)
        }
        source.onError = { [weak self] reason in
            guard let self, run == self.epoch else { return }
            self.stop(reason.localizedDescription)
        }
        source.onStart = { [weak self] in
            guard let self, run == self.epoch, self.phase == .authorizing else { return }
            self.calibrate(screenSize:screenSize)
        }
        lastStep = now()
        timer = Timer(timeInterval:0.10,repeats:true) { [weak self] _ in self?.watchdog() }
        RunLoop.main.add(timer!,forMode:.common)
        changed?(.authorizing,nil)
        source.start()
    }
    func calibrate(screenSize: XY) {
        guard input != nil else { return }
        calibration = Calibration(screenSize:screenSize)
        tracker = nil; accuracy=nil
        phase = .calibration
        lastFrame=now();lastSeen=lastFrame;lastStep=lastFrame;stale=false
        changed?(phase,nil)
        progress?(calibration!)
    }
    func stop(_ reason: String? = nil) {
        guard phase != .off else { return }
        epoch += 1
        timer?.invalidate();timer=nil
        phase = .off
        input?.stop();input=nil
        calibration=nil; tracker=nil;accuracy=nil
        changed?(.off,reason)
    }
    func watchdog() {
        let t = now()
        if phase == .authorizing {
            if t-lastStep>60 { stop("等待摄像头权限超时，已取消。") }
            return
        }
        guard phase != .off else { return }
        if t-lastFrame>4 {stop(CameraFailure.ended.localizedDescription);return}
        if t-lastSeen>22 {stop("长时间未检测到有效视线，摄像头已关闭。");return}
        if phase == .calibration && t-lastStep>25 {stop("校准未完成。请检查光线和坐姿后重新开启。");return}
        if phase == .tracking && t-lastFrame>0.26 && !stale {
            stale=true
            updated?(.failure(.slow))
        }
    }
    private func process(_ data: Result<Features,TrackingIssue>, at time: Double) {
        guard phase == .calibration || phase == .tracking else { return }
        let t=now()
        guard time.isFinite, time > lastFrame, time <= t+0.05, t-time<0.25 else { return }
        lastFrame=time;stale=false
        if phase == .calibration {
            if case .success = data { lastSeen=time }
            guard let outcome=calibration?.receive(data,at:time) else { return }
            switch outcome {
            case .waiting: progress?(calibration!)
            case .next: lastStep=t; progress?(calibration!)
            case .retry(let reason):stop(reason)
            case .ready(let model, let error):
                guard error.usable else {
                    stop("校准偏差过大。中位偏差为 \(Int(error.medianPoints.rounded())) pt，最大偏差为 \(Int(error.worstPoints.rounded())) pt。请保持坐姿，重新校准。")
                    return
                }
                calibration=nil;accuracy=error
                tracker=Tracker(model);phase = .tracking
                lastSeen=t
                changed?(.tracking,nil)
            }
        } else if let result=tracker?.update(data,at:time) {
            if case .success = result { lastSeen=time }
            updated?(result)
        }
    }
}
