import Foundation

final class MockCamera: EyeInput {
    var onFrame: ((Result<Features,TrackingIssue>, Double) -> Void)?
    var onError: ((CameraFailure) -> Void)?
    var onStart: (() -> Void)?
    var starts = 0, stops = 0
    func start() { starts += 1 }
    func stop() { stops += 1 }
}
@main enum Lifecycle {
    static func main() {
        let camera=MockCamera()
        var time=1.0
        let s=GazeSession(now:{time})
        let size=XY(x:1680,y:1050)
        var problem: String?, target=XY.center, count=0, failed=0
        s.changed={_,why in problem=why }
        s.progress={ info in target=info.target }
        s.updated={reading in switch reading {case .success:count+=1;case .failure:failed+=1} }
        precondition(s.phase == .off && camera.starts==0)
        s.start(using:camera,screenSize:size)
        s.start(using:camera,screenSize:size)
        precondition(camera.starts==1 && s.phase == .authorizing)
        let late=camera.onStart!
        s.stop();late();precondition(s.phase == .off && camera.stops==1)
        s.start(using:camera,screenSize:size)
        late();precondition(s.phase == .authorizing)
        camera.onError?(.denied)
        precondition(s.phase == .off && problem != nil && camera.stops==2)
        s.start(using:camera,screenSize:size);camera.onStart?()
        precondition(s.phase == .calibration)
        func frame() {
            time+=1.0/24
            let p=Pose(center:.center,span:0.12,yaw:0,pitch:0,roll:0)
            let data=Features(eyes:[0.15*target.x,0.09*target.y,0,0,0.25,0],texture:[Double](repeating:0,count:96),pose:p)
            camera.onFrame?(.success(data),time)
            s.watchdog()
        }
        for _ in 0..<600 { if s.phase == .tracking {break};frame() }
        precondition(s.phase == .tracking && s.accuracy?.usable==true)
        frame();precondition(count==1)
        time+=0.5;s.watchdog();precondition(failed==1)
        time+=4;s.watchdog();precondition(s.phase == .off && camera.stops==3 && s.accuracy==nil)
        frame();precondition(count==1)
        s.start(using:camera,screenSize:size);camera.onStart?()
        for _ in 0..<670 {
            time+=0.05;camera.onFrame?(.failure(.absent),time);s.watchdog()
        }
        precondition(s.phase == .off && camera.stops==4)
        s.start(using:camera,screenSize:size);time+=61;s.watchdog()
        precondition(s.phase == .off && camera.stops==5)
        s.start(using:camera,screenSize:size);camera.onStart?();camera.onError?(.interrupted)
        s.stop();precondition(s.phase == .off && camera.stops==6)
        print("PASS camera lifecycle, denied access, late callbacks, recovery, 9+4 stream, staleness, timeout, cleanup")
    }
}
