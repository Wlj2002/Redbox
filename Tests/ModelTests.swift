import Foundation
import CoreVideo

var checks = 0
func check(_ condition: @autoclosure () -> Bool, _ label: String, line: UInt = #line) {
    if !condition() { fatalError("line \(line) failed: \(label)") }
    checks += 1
}
let pose = Pose(center:XY(x:0.5,y:0.48),span:0.13,yaw:0,pitch:0,roll:0)
func synthetic(_ p: XY, noise: Double = 0, head: Pose = pose, mode: Int = 0) -> Features {
    let u = p.x - 0.5, v = p.y - 0.5
    var eyes = [-0.17*u+0.013*v,0.10*v-0.015*u,0.10*u,0.07*v,0.28+0.045*v,0.1*u+0.2*v]
    for i in eyes.indices { eyes[i] += noise*sin(Double(i)+noise) }
    var patches = [Double]()
    for i in 0..<96 {
        let a = sin(Double(i)*1.1)
        let b = cos(Double(i)*0.47)
        patches.append(a*u+b*v+noise*10)
    }
    if mode == 1 { eyes = [0,0,0,0,0.25,0] }
    if mode == 2 { patches = [Double](repeating:0,count:96) }
    return Features(eyes:eyes,texture:patches,pose:head)
}
func training(_ formula: (XY)->Features) -> [Fixation] {
    Calibration.targets.map { Fixation(target:$0,sample:formula($0)) }
}
func validation(_ formula: (XY)->Features) -> [Fixation] {
    Calibration.checks.map { Fixation(target:$0,sample:formula($0)) }
}
func sampler(_ location: XY, angle: Double = 0, open: Double = 0.15, lit: Bool = true, pupil: Bool = true) throws -> Features {
    func eye(_ cx: Double) -> EyeLandmarks {
        let point: (Double,Double)->XY = { x,y in
            XY(x:cx+40*(x*cos(angle)-y*sin(angle)),y:260+40*(y*cos(angle)+x*sin(angle)))
        }
        let shape = [point(-0.5,0),point(-0.28,-open),point(0,-open),point(0.29,-open),point(0.5,0),
                     point(0.25,open),point(0,open),point(-0.27,open)]
        return EyeLandmarks(outline:shape,pupil:pupil ? point(location.x,location.y):nil)
    }
    return try EyeSampler.measure(EyePair(left:eye(480),right:eye(370),yaw:0,pitch:0),width:900,height:560) { x,y in
        if !lit { return 4 }
        let cx: Double = x < 420 ? 370:480
        let u = ((x-cx)*cos(angle)+(y-260)*sin(angle))/40
        let v = ((y-260)*cos(angle)-(x-cx)*sin(angle))/40
        let d = hypot(u-location.x,v-location.y)
        return 175-146*exp(-d*d*50)
    }
}
struct PRNG {
    var state: UInt64 = 0x2458
    mutating func sample() -> Double {
        state = state &* 6364136223846793005 &+ 1
        return Double(state >> 32) / Double(UInt32.max)
    }
}
@main enum TestRunner {
    static func main() throws {
        let size = XY(x:1728,y:1117)
        for mode in 0...2 {
            let model = GazeModel.train(training({ synthetic($0,mode:mode) }))!
            let score = Validation(model,validation:validation({synthetic($0,mode:mode)}),size:size)!
            check(score.usable && score.medianPoints < 32,"accurate clean model")
            check(model.raw(synthetic(XY(x:0.3,y:0.8),mode:mode)).distance(XY(x:0.3,y:0.8)) < 0.045,"sign and axes")
            print("fixture \(mode) / \(model.family), error \(Int(score.medianPoints)) pt (synthetic only)")
        }
        let fixed = synthetic(.center)
        check(GazeModel.train(training { _ in fixed }) == nil,"stationary")
        check(GazeModel.train(training { p in synthetic(XY(x:p.x,y:0.5)) }) == nil,"horizontal only")
        let nan = Features(eyes:[.nan],texture:[],pose:pose)
        check(GazeModel.train(training { _ in nan }) == nil,"invalid")
        check(GazeModel.train([]) == nil,"empty data")
        let model = GazeModel.train(training { synthetic($0) })!
        let reversed = Validation(model,validation:validation({ synthetic(XY(x:1-$0.x,y:1-$0.y)) }),size:size)!
        check(!reversed.usable,"independent check rejects wrong mapping")
        check(Validation(model,validation:[],size:size) == nil,"no empty validation")
        var calibration = Calibration(screenSize:size)
        var result: Validation?
        for i in 0..<1700 {
            let time = Double(i)/25
            let valid = synthetic(calibration.target,noise:0.002*sin(Double(i)))
            let frame: Result<Features,TrackingIssue> = i%31 == 0 ? .failure(.blink):.success(valid)
            let step = calibration.receive(frame,at:time)
            if case let .ready(_,score) = step { result=score;break }
        }
        check(result?.usable == true && calibration.done,"complete 9+4 cycle")
        var blocked = Calibration(screenSize:size)
        for i in 0..<100 {
            _ = blocked.receive(i%8 == 0 ? .failure(.many):.success(fixed),at:Double(i)/15)
        }
        check(blocked.index==0,"multi-person samples do not advance")
        for _ in 0..<40 { _ = blocked.receive(.success(fixed),at:9.1) }
        check(blocked.index==0,"duplicate timestamps rejected")
        var tracker = Tracker(model)
        for i in 0..<10 {
            if case .success(let r) = tracker.update(.success(fixed),at:Double(i)/24) {
                if i==0 { check(!r.steady,"no instant fixation") }
                if i==9 { check(r.steady,"steady fixation") }
            } else { fatalError("steady fixture") }
        }
        if case .failure(.blink) = tracker.update(.failure(.blink),at:0.5) { checks += 1 } else { fatalError("blink") }
        if case .failure(.blink) = tracker.update(.success(fixed),at:0.55) { checks += 1 } else { fatalError("blink refractory") }
        var moved = pose; moved.yaw=0.6
        if case .failure(.moved) = tracker.update(.success(synthetic(.center,head:moved)),at:0.7) { checks += 1 } else { fatalError("drift") }
        if case .failure(.outside) = tracker.update(.success(synthetic(XY(x:1.4,y:0.5))),at:0.9) { checks += 1 } else { fatalError("off display") }
        if case .failure(.slow) = tracker.update(.success(fixed),at:0.85) { checks += 1 } else { fatalError("stale") }
        if case .success(let r) = tracker.update(.success(fixed),at:2.0) { check(!r.steady,"reset after gap") } else { fatalError("gap") }
        let a = try sampler(XY(x:-0.10,y:-0.06)), b = try sampler(XY(x:0.12,y:0.07))
        check(a.valid && b.valid && a.eyes[0]<b.eyes[0] && a.eyes[1]<b.eyes[1],"binocular features")
        check(a.eyes[2] < b.eyes[2] && a.eyes[3] < b.eyes[3],"texture centroid")
        let rotated = try sampler(XY(x:0.12,y:0.07),angle:0.18)
        check(abs(rotated.eyes[0]-b.eyes[0])<0.00001,"rotation")
        let noPupil = try sampler(XY(x:0.1,y:0.02),pupil:false)
        check(noPupil.valid && noPupil.eyes[0]>0.01,"texture fallback")
        do { _ = try sampler(.center,open:0.02);fatalError("closed") } catch TrackingIssue.blink { checks += 1 }
        do { _ = try sampler(.center,lit:false);fatalError("dark") } catch TrackingIssue.light { checks += 1 }
        var rng = PRNG()
        var errors = [Double]()
        for _ in 0..<100 {
            let fit = GazeModel.train(training { synthetic($0,noise:0.006*(2*rng.sample()-1)) })!
            for _ in 0..<20 {
                let p = XY(x:rng.sample(),y:rng.sample())
                errors.append(fit.raw(synthetic(p,noise:0.006*(2*rng.sample()-1))).distance(p))
            }
        }
        check(median(errors)<0.09,"regression stress")
        print("PASS \(checks) checks + \(errors.count) simulated predictions, no camera")
    }
}
