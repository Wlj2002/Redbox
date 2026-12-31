import Foundation

struct Calibration {
    static let targets: [XY] = [
        .center, XY(x:0.11,y:0.13), XY(x:0.50,y:0.13), XY(x:0.89,y:0.13),
        XY(x:0.89,y:0.50), XY(x:0.89,y:0.87), XY(x:0.50,y:0.87),
        XY(x:0.11,y:0.87), XY(x:0.11,y:0.50)
    ]
    static let checks: [XY] = [
        XY(x:0.71,y:0.30), XY(x:0.28,y:0.70),
        XY(x:0.29,y:0.28), XY(x:0.72,y:0.72)
    ]
    enum Outcome {
        case waiting
        case next
        case retry(String)
        case ready(GazeModel, Validation)
    }
    private(set) var index = 0
    private(set) var progress = 0.0
    private(set) var prompt = "请看圆点，尽量保持头部不动"
    private var anchor: Pose?
    private var batch: [Features] = []
    private var fitting: [Fixation] = []
    private var testing: [Fixation] = []
    private var model: GazeModel?
    private var since: Double?
    private var collectSince: Double?
    private var lastGood: Double?
    private var lastTime = -Double.infinity
    private(set) var done = false
    var checking: Bool { index >= Self.targets.count }
    var target: XY { (Self.targets+Self.checks)[min(index,Self.targets.count+Self.checks.count-1)] }
    var position: Int { checking ? index - Self.targets.count + 1 : index + 1 }
    var total: Int { checking ? Self.checks.count : Self.targets.count }

    private mutating func resetPoint() {
        batch.removeAll(keepingCapacity: true); progress = 0
        since = nil; collectSince = nil
    }

    mutating func receive(_ frame: Result<Features,TrackingIssue>, at time: Double) -> Outcome {
        guard !done, time.isFinite, time > lastTime else { return .waiting }
        lastTime = time
        if let t = lastGood, time-t > 0.34 { resetPoint() }
        switch frame {
        case .failure(let issue):
            prompt = issue.rawValue
            if issue == .many || issue == .moved { resetPoint() }
            return .waiting
        case .success(let sample):
            guard sample.valid else { resetPoint(); return .waiting }
            if let ref = anchor, !sample.pose.close(to:ref, fraction:0.85) {
                prompt = TrackingIssue.moved.rawValue; resetPoint(); return .waiting
            }
            lastGood = time
            if since == nil { since = time }
            let settle = index == 0 ? 1.05 : 0.62
            prompt = checking ? "请注视圆点，正在验证偏差" : "眼睛跟随圆点，保持头部不动"
            guard time - since! >= settle else { return .waiting }
            if collectSince == nil { collectSince = time }
            batch.append(sample)
            let elapsed = time - collectSince!
            progress = min(1, min(Double(batch.count)/9, elapsed/0.50))
            guard progress >= 1 else { return .waiting }
            guard let data = Features.aggregate(batch) else { resetPoint(); return .waiting }
            let good = batch.filter { f in
                f.pose.close(to: data.pose,fraction:0.36) &&
                hypot(f.eyes[0]-data.eyes[0], f.eyes[1]-data.eyes[1]) < 0.075
            }
            guard good.count >= max(6, batch.count*2/3), let stable = Features.aggregate(good) else {
                prompt = "请再看一下这个点";resetPoint();return .waiting
            }
            if anchor == nil { anchor = stable.pose }
            let row = Fixation(target:target, sample:stable)
            if checking { testing.append(row) } else { fitting.append(row) }
            resetPoint();index += 1
            if index == Self.targets.count {
                model = GazeModel.train(fitting)
                fitting.removeAll()
                if model == nil {
                    done = true
                    return .retry("暂时分不清注视方向。请让面部光线均匀，眼睛跟着圆点移动。")
                }
            }
            if testing.count == Self.checks.count, let fitted = model {
                done = true
                guard let result = Validation(fitted,validation:testing,size:screenSize) else {
                    return .retry("检测到位置变化，请回到原来的坐姿再试。")
                }
                return .ready(fitted, result)
            }
            return .next
        }
    }
    let screenSize: XY
    init(screenSize: XY) { self.screenSize = screenSize }
}

struct Tracker {
    let model: GazeModel
    private var lastTime = -Double.infinity
    private var previous: XY?
    private var recent: [XY] = []
    private var anchor: XY?
    private var stableSince: Double = 0
    private var blinkUntil: Double = 0
    struct Reading {
        var point: XY
        var steady: Bool
    }
    init(_ model: GazeModel) { self.model = model }

    mutating func update(_ frame: Result<Features,TrackingIssue>, at time: Double) -> Result<Reading,TrackingIssue> {
        guard time.isFinite, time > lastTime else { return .failure(.slow) }
        let dt = time - lastTime
        lastTime = time
        if dt > 0.22 { previous = nil; recent.removeAll(); anchor = nil }
        switch frame {
        case .failure(let issue):
            if issue == .blink { blinkUntil = time + 0.09 }
            previous = nil; recent.removeAll(); anchor = nil
            return .failure(issue)
        case .success(let data):
            guard time >= blinkUntil else { return .failure(.blink) }
            guard data.valid, data.pose.close(to:model.reference) else {
                previous = nil; recent.removeAll(); anchor = nil
                return .failure(.moved)
            }
            let raw = model.raw(data)
            guard raw.finite, (-0.13...1.13).contains(raw.x), (-0.13...1.13).contains(raw.y) else {
                previous = nil; recent.removeAll(); anchor = nil
                return .failure(.outside)
            }
            recent.append(raw)
            if recent.count > 3 { recent.removeFirst() }
            let p = XY(x:median(recent.map(\.x)), y:median(recent.map(\.y))).limited()
            // Smooth fixations more than saccades, independent of the frame rate.
            let dist = previous?.distance(p) ?? 0
            let tau = 0.105 / (1 + min(5, 22 * dist))
            let q = previous?.blended(p, by:1-exp(-dt/tau)) ?? p
            previous = q
            if anchor == nil || anchor!.distance(q) > 0.065 || dist > 0.15 {
                anchor = q; stableSince = time
            }
            return .success(Reading(point:q, steady:time-stableSince >= 0.18 && recent.count >= 3))
        }
    }
}
