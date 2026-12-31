import AVFoundation
import Vision
import AppKit

enum CameraFailure: LocalizedError {
    case denied, restricted, unavailable, io, interrupted, ended
    var errorDescription: String? {
        switch self {
        case .denied: return "摄像头权限未开启。请在「系统设置 › 隐私与安全性 › 摄像头」中允许红框眼动。"
        case .restricted: return "系统限制了摄像头的使用。"
        case .unavailable: return "找不到 Mac 内置摄像头。请打开电脑上盖后再试。"
        case .io: return "暂时无法启动内置摄像头。请检查是否正被其他应用占用。"
        case .interrupted: return "摄像头连接中断，眼动已停止。"
        case .ended: return "摄像头没有返回新画面，已关闭。"
        }
    }
}

enum VisionEyes {
    static func analyze(_ buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation = .up) -> Result<Features,TrackingIssue> {
        let request = VNDetectFaceLandmarksRequest()
        request.revision = VNDetectFaceLandmarksRequestRevision3
        // Pose, landmarks and sampled luma must all use the same orientation.
        let handler = VNImageRequestHandler(cvPixelBuffer:buffer,orientation:orientation)
        do { try handler.perform([request]) } catch { return .failure(.lost) }
        guard let faces = request.results, let face = faces.first else { return .failure(.absent) }
        guard faces.count == 1 else { return .failure(.many) }
        guard let lm = face.landmarks, let left = lm.leftEye, let right = lm.rightEye else { return .failure(.absent) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        func points(_ region: VNFaceLandmarkRegion2D) -> [XY] {
            // Face-relative normalized coordinates use a lower-left origin.
            let b = face.boundingBox
            return region.normalizedPoints.map { p in
                XY(x: (b.minX + b.width*p.x) * Double(width),
                   y: (1 - (b.minY + b.height*p.y)) * Double(height))
            }
        }
        let a = EyeLandmarks(outline:points(left), pupil:lm.leftPupil.flatMap { points($0).first })
        let b = EyeLandmarks(outline:points(right), pupil:lm.rightPupil.flatMap { points($0).first })
        let pair = EyePair(left:a, right:b, yaw:face.yaw?.doubleValue ?? 0, pitch:face.pitch?.doubleValue ?? 0)
        guard CVPixelBufferLockBaseAddress(buffer,.readOnly) == kCVReturnSuccess else { return .failure(.lost) }
        defer { CVPixelBufferUnlockBaseAddress(buffer,.readOnly) }
        let planar = CVPixelBufferIsPlanar(buffer)
        let pointer = planar ? CVPixelBufferGetBaseAddressOfPlane(buffer,0) : CVPixelBufferGetBaseAddress(buffer)
        let pitch = planar ? CVPixelBufferGetBytesPerRowOfPlane(buffer,0) : CVPixelBufferGetBytesPerRow(buffer)
        let kind = CVPixelBufferGetPixelFormatType(buffer)
        guard let bytes = pointer?.assumingMemoryBound(to:UInt8.self),
              (planar && (kind == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange || kind == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange))
                || (!planar && kind == kCVPixelFormatType_32BGRA) else { return .failure(.lost) }
        func gray(_ x: Int, _ y: Int) -> Double {
            if planar { return Double(bytes[y*pitch+x]) }
            let i = y*pitch+4*x
            return Double(bytes[i])*0.114 + Double(bytes[i+1])*0.587 + Double(bytes[i+2])*0.299
        }
        do {
            let value = try EyeSampler.measure(pair,width:width,height:height) { x,y in
                // The sampler bounds checks for the extra one-pixel bilinear margin.
                let i = Int(x), j = Int(y)
                let u = x - Double(i), v = y - Double(j)
                let l = gray(i,j)*(1-u) + gray(i+1,j)*u
                let r = gray(i,j+1)*(1-u) + gray(i+1,j+1)*u
                return (1-v)*l + v*r
            }
            return .success(value)
        } catch let reason as TrackingIssue { return .failure(reason) }
        catch { return .failure(.lost) }
    }
}

protocol EyeInput: AnyObject {
    var onFrame: ((Result<Features,TrackingIssue>, Double) -> Void)? { get set }
    var onError: ((CameraFailure) -> Void)? { get set }
    var onStart: (() -> Void)? { get set }
    func start()
    func stop()
}

/// Per-session object. No recording output, no audio, no network or files.
final class Camera: NSObject, EyeInput, AVCaptureVideoDataOutputSampleBufferDelegate {
    var onFrame: ((Result<Features,TrackingIssue>, Double) -> Void)?
    var onError: ((CameraFailure) -> Void)?
    var onStart: (() -> Void)?
    private let control = DispatchQueue(label:"local.redbox.gaze.session",qos:.userInitiated)
    private let processing = DispatchQueue(label:"local.redbox.gaze.vision",qos:.userInitiated)
    private let session = AVCaptureSession()
    private let video = AVCaptureVideoDataOutput()
    private var notifications: [NSObjectProtocol] = []
    private var lastSample = 0.0
    private let lock = NSLock()
    private var cancelled = false
    private var stopped: Bool {
        lock.lock(); defer { lock.unlock() }; return cancelled
    }
    func start() {
        dispatchPrecondition(condition:.onQueue(.main))
        switch AVCaptureDevice.authorizationStatus(for:.video) {
        case .authorized: configure()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for:.video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self, !self.stopped else { return }
                    if granted { self.configure() } else { self.onError?(.denied) }
                }
            }
        case .denied: onError?(.denied)
        default: onError?(.restricted)
        }
    }
    func stop() {
        dispatchPrecondition(condition:.onQueue(.main))
        lock.lock(); cancelled = true; lock.unlock()
        onFrame = nil; onError = nil; onStart = nil
        control.async { [self] in
            video.setSampleBufferDelegate(nil,queue:nil)
            for token in notifications { NotificationCenter.default.removeObserver(token) }
            notifications.removeAll()
            if session.isRunning { session.stopRunning() }
            for output in session.outputs { session.removeOutput(output) }
            for input in session.inputs { session.removeInput(input) }
        }
    }
    private func fail(_ error: CameraFailure) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.onError?(error)
        }
    }
    private func configure() {
        control.async { [self] in
            guard !stopped else { return }
            let devices = AVCaptureDevice.DiscoverySession(deviceTypes:[.builtInWideAngleCamera],mediaType:.video,position:.unspecified).devices
            guard let camera = devices.first(where:{ $0.deviceType == .builtInWideAngleCamera && !$0.isContinuityCamera && $0.isConnected }) else { fail(.unavailable);return }
            guard !stopped, let input = try? AVCaptureDeviceInput(device:camera) else { fail(.io);return }
            session.beginConfiguration()
            if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
            guard session.canAddInput(input) else { session.commitConfiguration();fail(.io);return }
            session.addInput(input)
            let formats = video.availableVideoPixelFormatTypes
            let format: OSType
            if formats.contains(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) { format = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange }
            else if formats.contains(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) { format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange }
            else { format = kCVPixelFormatType_32BGRA }
            video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: format]
            video.alwaysDiscardsLateVideoFrames = true
            video.setSampleBufferDelegate(self,queue:processing)
            guard session.canAddOutput(video) else { session.commitConfiguration();fail(.io);return }
            session.addOutput(video)
            session.commitConfiguration()
            guard !stopped else { return }
            for name in [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.wasInterruptedNotification, AVCaptureSession.didStopRunningNotification] {
                notifications.append(NotificationCenter.default.addObserver(forName:name,object:session,queue:nil) { [weak self] _ in
                    self?.fail(.interrupted)
                })
            }
            session.startRunning()
            guard session.isRunning, !stopped else { fail(.io); return }
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.stopped else { return }
                self.onStart?()
            }
        }
    }
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        autoreleasepool {
            let time = ProcessInfo.processInfo.systemUptime
            guard time-lastSample >= 1.0/32, !stopped, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            lastSample = time
            let reading = VisionEyes.analyze(buffer)
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.stopped else { return }
                let age = ProcessInfo.processInfo.systemUptime - time
                self.onFrame?(age > 0.24 ? .failure(.slow) : reading,time)
            }
        }
    }
}
