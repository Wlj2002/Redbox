import AppKit
import ApplicationServices
import ScreenCaptureKit
import Vision

/// Both public rectangles are global AppKit points, with the origin at bottom left.
/// The optional Quartz coordinates are retained for background accessibility lookups.
struct RedboxShot {
    let image: CGImage
    let windowFrame: NSRect
    let screenFrame: NSRect
    let sourcePID: pid_t?
    fileprivate let sourceBounds: CGRect?
    fileprivate let sourceID: CGWindowID?

    init(image: CGImage, windowFrame: NSRect, screenFrame: NSRect, sourcePID: pid_t? = nil,
         sourceBounds: CGRect? = nil, sourceID: CGWindowID? = nil) {
        self.image = image
        self.windowFrame = windowFrame
        self.screenFrame = screenFrame
        self.sourcePID = sourcePID
        self.sourceBounds = sourceBounds
        self.sourceID = sourceID
    }
}

enum CaptureService {
    private enum Failure: LocalizedError {
        case access, window, display, picker, busy, changed, failed
        var errorDescription: String? {
            switch self {
            case .access: return "请在系统设置中允许红框录制屏幕，或使用系统窗口选择器。"
            case .window: return "找不到可截图的窗口。请先点一下目标窗口，再按截图快捷键。"
            case .display: return "找不到可用显示器。请将鼠标移到要截取的屏幕再试。"
            case .picker: return "系统窗口选择器未能打开，请稍后重试。"
            case .busy: return "请先完成当前的窗口选择。"
            case .changed: return "目标窗口或显示器已变化，请重新截图。"
            case .failed: return "无法截取当前内容。请检查屏幕录制权限，或选择其他窗口。"
            }
        }
    }

    static func appKitFrame(_ quartz: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: quartz.minX, y: primaryTop - quartz.maxY, width: quartz.width, height: quartz.height)
    }

    static func screenIndex(for window: CGRect, frames: [CGRect]) -> Int? {
        var best: Int?, area: CGFloat = 0
        for i in frames.indices {
            let visible = frames[i].intersection(window)
            guard !visible.isNull, visible.width * visible.height > area else { continue }
            area = visible.width * visible.height
            best = i
        }
        return best
    }

    // Keep native resolution up to 8K. Bound the size of the backing buffers for
    // unusually large or virtual displays before handing pixels to WebKit.
    static func pixels(points: CGSize, scale: CGFloat) -> (width: Int, height: Int)? {
        let w = points.width, h = points.height
        guard w >= 1, h >= 1, max(w,h) < 1_000_000, scale.isFinite, scale > 0 else { return nil }
        let ratio = min(scale, 8192/max(w,h), sqrt(36_000_000/(w*h)))
        return (max(1, Int((w*ratio).rounded())), max(1, Int((h*ratio).rounded())))
    }

    /// The Window Server list is front-to-back. SCShareableContent does not
    /// guarantee that order. Lock in one window ID before the first suspension.
    static func frontID(_ rows: [[String:Any]], pid: pid_t) -> CGWindowID? {
        guard pid > 0 else { return nil }
        for row in rows {
            guard (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (row[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
                  (row[kCGWindowIsOnscreen as String] as? Bool) != false,
                  let id = (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value, id > 0,
                  let bounds = row[kCGWindowBounds as String] as? [String:Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  rect.width >= 40, rect.height >= 40 else { continue }
            return id
        }
        return nil
    }

    private static func frontID(pid: pid_t) -> CGWindowID? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let rows = CGWindowListCopyWindowInfo(options,kCGNullWindowID) as? [[String:Any]] else {
            return nil
        }
        return frontID(rows,pid:pid)
    }

    @MainActor private static func pointerScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
    }

    /// Direct capture never requests permission, falls back to another process,
    /// or falls back from a window to a display. The caller owns permission UI.
    @MainActor static func capture(pid: pid_t, fullScreen: Bool) async throws -> RedboxShot {
        try Task.checkCancellation()
        guard CGPreflightScreenCaptureAccess() else { throw Failure.access }
        let pointer = pointerScreen()
        var target: CGWindowID?
        if !fullScreen {
            guard pid != getpid(), let id = frontID(pid:pid) else { throw Failure.window }
            target = id
        }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly:true)
        } catch { throw mapped(error) }
        try Task.checkCancellation()
        if let id = target {
            guard let window = content.windows.first(where: {
                $0.windowID == id && $0.owningApplication?.processID == pid &&
                $0.isOnScreen && $0.windowLayer == 0
            }), frontID(pid:pid) == id else { throw Failure.changed }
            return try await shoot(SCContentFilter(desktopIndependentWindow:window), window:window)
        }
        guard fullScreen, let screen = pointer,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let display = content.displays.first(where: { $0.displayID == number.uint32Value }) else {
            throw Failure.display
        }
        let me = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display:display,excludingApplications:me,exceptingWindows:[])
        return try await shoot(filter,display:screen)
    }

    /// Explicit one-window consent, including on a fresh installation. This path
    /// uses only the filter macOS provided. It does not enumerate other windows.
    @MainActor static func pickWindow() async throws -> RedboxShot {
        let request = WindowRequest()
        guard WindowRequest.active == nil else { throw Failure.busy }
        WindowRequest.active = request
        defer { request.finish() }
        let filter = try await request.choose()
        try Task.checkCancellation()
        guard filter.style == .window else { throw Failure.window }
        var selected: SCWindow?
        if #available(macOS 15.2, *) {
            let available = filter.includedWindows
            guard available.count <= 1 else { throw Failure.window }
            selected = available.first
        }
        return try await shoot(filter,window:selected)
    }

    private static func mapped(_ error: Error) -> Error {
        if error is CancellationError || Task.isCancelled { return CancellationError() }
        let reason = error as NSError
        if reason.domain == SCStreamErrorDomain {
            if reason.code == SCStreamError.userDeclined.rawValue { return Failure.access }
            if reason.code == SCStreamError.userStopped.rawValue { return CancellationError() }
        }
        return Failure.failed
    }

    @MainActor private static func shoot(_ filter: SCContentFilter, window: SCWindow? = nil,
                                         display: NSScreen? = nil) async throws -> RedboxShot {
        let screens = NSScreen.screens.map(\.frame)
        guard let primary = screens.first else { throw Failure.display }
        let frame, screen: CGRect
        if let display {
            frame = display.frame
            screen = frame
        } else if let window {
            let rect = appKitFrame(window.frame,primaryTop:primary.maxY)
            guard let i = screenIndex(for:rect,frames:screens) else { throw Failure.changed }
            frame = rect
            screen = screens[i]
        } else {
            // Older macOS exposes only the size of a user-picked filter.
            // Center its preview on the pointer display. Do not guess an AX owner.
            screen = pointerScreen()?.frame ?? primary
            let size = filter.contentRect.size
            frame = CGRect(x:screen.midX-size.width/2, y:screen.midY-size.height/2,
                           width:size.width,height:size.height)
        }
        guard let target = pixels(points:frame.size,scale:CGFloat(filter.pointPixelScale)) else {
            throw Failure.changed
        }
        let config = SCStreamConfiguration()
        config.width = target.width
        config.height = target.height
        config.scalesToFit = true
        config.preservesAspectRatio = true
        config.captureResolution = .best
        config.showsCursor = false
        config.capturesAudio = false
        config.ignoreShadowsSingleWindow = true
        config.ignoreGlobalClipSingleWindow = true
        if #available(macOS 14.2, *), display == nil { config.includeChildWindows = false }
        let image: CGImage
        do {
            image = try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config)
        } catch { throw mapped(error) }
        try Task.checkCancellation()
        guard NSScreen.screens.map(\.frame) == screens else { throw Failure.changed }
        return RedboxShot(image:image,windowFrame:frame,screenFrame:screen,
                          sourcePID:window?.owningApplication?.processID,sourceBounds:window?.frame,
                          sourceID:window?.windowID)
    }

    @MainActor private final class WindowRequest: NSObject, SCContentSharingPickerObserver {
        static var active: WindowRequest?
        private let picker = SCContentSharingPicker.shared
        private var previous: SCContentSharingPickerConfiguration?
        private var wasActive = false
        private var continuation: CheckedContinuation<SCContentFilter, Error>?

        func choose() async throws -> SCContentFilter {
            try Task.checkCancellation()
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { token in
                    continuation = token
                    previous = picker.defaultConfiguration
                    wasActive = picker.isActive
                    var config = SCContentSharingPickerConfiguration()
                    config.allowedPickerModes = [.singleWindow]
                    config.allowsChangingSelectedContent = false
                    if let bundle = Bundle.main.bundleIdentifier { config.excludedBundleIDs = [bundle] }
                    picker.add(self)
                    picker.defaultConfiguration = config
                    picker.isActive = true
                    picker.present(using:.window)
                }
            } onCancel: { [weak self] in
                Task { @MainActor in self?.complete(.failure(CancellationError())) }
            }
        }

        private func complete(_ result: Result<SCContentFilter, Error>) {
            let token = continuation
            continuation = nil
            token?.resume(with:result)
        }

        func finish() {
            if let previous {
                picker.remove(self)
                picker.defaultConfiguration = previous
                picker.isActive = wasActive
            }
            WindowRequest.active = nil
        }

        nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker,
                                              didCancelFor stream: SCStream?) {
            guard stream == nil else { return }
            Task { @MainActor in self.complete(.failure(CancellationError())) }
        }

        nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker,
                                              didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
            guard stream == nil else { return }
            Task { @MainActor in self.complete(.success(filter)) }
        }

        nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
            Task { @MainActor in self.complete(.failure(Failure.picker)) }
        }
    }

    private static func attribute(_ node: AXUIElement, _ name: String) -> CFTypeRef? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, name as CFString, &raw) == .success else { return nil }
        return raw
    }

    private static func element(_ node: AXUIElement, _ name: String) -> AXUIElement? {
        guard let raw = attribute(node,name), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let value = raw as! AXUIElement
        AXUIElementSetMessagingTimeout(value,0.035)
        return value
    }

    private static func bounds(_ node: AXUIElement) -> CGRect? {
        guard let pos = attribute(node,kAXPositionAttribute), CFGetTypeID(pos) == AXValueGetTypeID(),
              let size = attribute(node,kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else {
            return nil
        }
        var p = CGPoint.zero, s = CGSize.zero
        guard AXValueGetValue(pos as! AXValue,.cgPoint,&p),
              AXValueGetValue(size as! AXValue,.cgSize,&s) else { return nil }
        return CGRect(origin:p,size:s)
    }

    /// Geometry only, on a background queue. Accessibility is optional.
    static func hit(pid: pid_t, shot: RedboxShot, x: Double, y: Double) -> [[Any]] {
        guard pid > 0, pid == shot.sourcePID, let frame = shot.sourceBounds, let id = shot.sourceID,
              (0...1).contains(x), (0...1).contains(y), frame.width > 0, frame.height > 0,
              AXIsProcessTrusted(), frontID(pid:pid) == id else { return [] }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.04)
        let p = CGPoint(x:frame.minX+x*frame.width,y:frame.minY+y*frame.height)
        var raw: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app,Float(p.x),Float(p.y),&raw) == .success,
              var node = raw else { return [] }
        AXUIElementSetMessagingTimeout(node,0.035)
        guard let window = element(node,kAXWindowAttribute),
              let original = element(app,kAXFocusedWindowAttribute) ?? element(app,kAXMainWindowAttribute),
              CFEqual(original,window), let rect = bounds(window),
              abs(rect.minX-frame.minX)+abs(rect.minY-frame.minY)+abs(rect.width-frame.width)
                + abs(rect.height-frame.height) <= 4 else { return [] }
        let start = ProcessInfo.processInfo.systemUptime
        var rows = [[Any]]()
        for _ in 0..<12 {
            if CFEqual(node,window) || ProcessInfo.processInfo.systemUptime-start > 0.05 { break }
            if let r = bounds(node), r.contains(p), r.width >= 6, r.height >= 5,
               frame.insetBy(dx:-2,dy:-2).contains(r) {
                let box = r.intersection(frame)
                rows.append([(box.minX-frame.minX)/frame.width,(box.minY-frame.minY)/frame.height,
                             box.width/frame.width,box.height/frame.height,"ax"])
            }
            guard let parent = element(node,kAXParentAttribute) else { break }
            node = parent
        }
        return rows
    }

    static func detect(_ image: CGImage) -> [[Any]] {
        autoreleasepool { RedboxVision.detect(image) }
    }

    static func recognize(_ image: CGImage) -> String {
        autoreleasepool { RedboxVision.recognize(image) }
    }
}

/// In-process port of the plugin's local geometry worker. The normal path only
/// returns rectangles. Recognized strings leave this scope solely on explicit OCR.
private enum RedboxVision {
    private static func prepared(_ source: CGImage, ocr: Bool) -> CGImage {
        let longest = max(source.width,source.height)
        let small = ocr && min(source.width,source.height) < 48 && longest < 2048
        let scale: CGFloat = small ? 2 : min(1, (ocr ? 6144 : 3072) / CGFloat(longest))
        guard scale != 1, let canvas = CGContext(data:nil,
            width:max(1,Int((CGFloat(source.width)*scale).rounded())),
            height:max(1,Int((CGFloat(source.height)*scale).rounded())),
            bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),
            bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return source }
        canvas.interpolationQuality = .high
        canvas.draw(source,in:CGRect(x:0,y:0,width:canvas.width,height:canvas.height))
        return canvas.makeImage() ?? source
    }

    private static func textRequest(ocr: Bool) -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans","en-US","zh-Hant"]
        request.usesLanguageCorrection = ocr
        return request
    }

    static func recognize(_ source: CGImage) -> String {
        let image = prepared(source,ocr:true)
        let handler = VNImageRequestHandler(cgImage:image)
        let request = textRequest(ocr:true)
        do { try handler.perform([request]) } catch { return "" }
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator:"\n")
    }

    private static let unit = CGRect(x:0,y:0,width:1,height:1)
    private static func topLeft(_ r: CGRect) -> CGRect {
        CGRect(x:r.minX, y:1-r.maxY, width:r.width, height:r.height).intersection(unit)
    }

    // Vision works well for prominent outlines. Recover low-contrast controls and cards
    // by pairing horizontal edges with matching, opposite contrast and two solid sides.
    private static func uiBoxes(_ image: CGImage) -> [CGRect] {
        let scale = min(1, 2048 / CGFloat(max(image.width, image.height)))
        let w = Int(CGFloat(image.width)*scale), h = Int(CGFloat(image.height)*scale)
        guard w >= 32, h >= 20, let ctx = CGContext(data:nil, width:w, height:h, bitsPerComponent:8,
                bytesPerRow:w, space:CGColorSpaceCreateDeviceGray(), bitmapInfo:CGImageAlphaInfo.none.rawValue),
              let bytes = ctx.data else { return [] }
        defer { withExtendedLifetime(ctx) {} }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in:CGRect(x:0, y:0, width:w, height:h))
        let pixels = bytes.assumingMemoryBound(to: UInt8.self)
        struct Edge { let x, y, end, delta: Int }
        var edges = [Edge]()
        let minWidth = max(20, w/85)
        for y in 1..<(h-1) {
            let prev = (y-1)*w, next = (y+1)*w
            var x = 0
            while x <= w-minWidth {
                let a = Int(pixels[prev+x]), b = Int(pixels[next+x])
                if abs(a-b) < 7 { x += 1; continue }
                let start = x
                x += 1
                while x < w, abs(Int(pixels[prev+x])-a) < 5, abs(Int(pixels[next+x])-b) < 5 { x += 1 }
                guard x-start >= minWidth else { continue }
                if let last = edges.last, last.y+1 == y, last.x == start, last.end == x, abs(last.delta-(b-a)) < 4 { continue }
                edges.append(Edge(x:start,y:y,end:x,delta:b-a))
                if edges.count > 2500 { return [] }  // patterned textures
            }
        }
        var result = [CGRect]()
        var sideChecks = 0
        for (i,bottom) in edges.enumerated() {
            let width = bottom.end-bottom.x, tolerance = min(14, max(3,width/16))
            for top in edges[..<i].reversed() {
                let height = bottom.y-top.y
                if height < 13 || abs(top.x-bottom.x) > tolerance || abs(top.end-bottom.end) > tolerance
                    || abs(top.delta+bottom.delta) > max(5, abs(top.delta)/3) || top.delta*bottom.delta >= 0 { continue }
                let sign = top.delta > 0 ? 1 : -1
                sideChecks += 1
                if sideChecks > 8192 { return result } // striped backgrounds
                // The straight part of the side may extend outside a rounded corner.
                func side(_ x:Int, direction:Int) -> Int? {
                    var best:Int?, score = 0
                    for offset in -3...min(48,height/2) {
                        let candidate = x+offset*direction
                        guard candidate > 0 && candidate < w-1 else { continue }
                        var matches = 0
                        for j in 2...8 {
                            let k = (top.y+height*j/10)*w+candidate
                            let delta = (Int(pixels[k-direction])-Int(pixels[k+direction]))*sign
                            if delta >= max(5,abs(top.delta)/3) { matches += 1 }
                        }
                        if matches > score { score = matches; best = candidate }
                        if score == 7 { break }
                    }
                    return score >= 5 ? best : nil
                }
                guard let left = side(top.x, direction:-1), let right = side(top.end, direction:1) else { continue }
                result.append(CGRect(x:CGFloat(left)/CGFloat(w), y:CGFloat(top.y)/CGFloat(h),
                                     width:CGFloat(right-left)/CGFloat(w), height:CGFloat(height)/CGFloat(h)))
                if result.count >= 180 { return result }
                break
            }
        }
        return result
    }

    static func detect(_ source: CGImage) -> [[Any]] {
        let image = prepared(source,ocr:false)
        let handler = VNImageRequestHandler(cgImage:image)
        let text = textRequest(ocr:false)
        let rect = VNDetectRectanglesRequest()
        rect.minimumAspectRatio = 0.025
        rect.minimumSize = 0.015
        rect.minimumConfidence = 0.2
        rect.maximumObservations = 80
        rect.quadratureTolerance = 6
        var rectangles = [CGRect]()
        var boxes = [[Any]]()
        func add(_ r: CGRect, _ kind:String) {
            guard !r.isNull, r.width*CGFloat(image.width) >= 6, r.height*CGFloat(image.height) >= 5,
                  r.width*r.height < 0.94 else { return }
            if kind == "rect" {
                guard !rectangles.contains(where: { old in
                    let overlap = old.intersection(r)
                    return !overlap.isNull && overlap.width*overlap.height >= 0.9*max(old.width*old.height,r.width*r.height)
                }) else { return }
                rectangles.append(r)
            }
            boxes.append([r.minX, r.minY, r.width, r.height, kind])
        }
        for r in uiBoxes(image) { add(r, "rect") }
        // Preserve usable candidates even if macOS cannot run one of the Vision models.
        if (try? handler.perform([rect])) != nil {
            for obs in rect.results ?? [] { add(topLeft(obs.boundingBox), "rect") }
        }
        if (try? handler.perform([text])) != nil {
            for obs in (text.results ?? []).prefix(1200) { add(topLeft(obs.boundingBox), "text") }
        } else {
            let fallback = VNDetectTextRectanglesRequest()
            try? handler.perform([fallback])
            for obs in (fallback.results ?? []).prefix(1200) { add(topLeft(obs.boundingBox), "text") }
        }
        return boxes
    }
}
