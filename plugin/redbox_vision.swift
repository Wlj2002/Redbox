// Local-only worker. Input is a PNG, base64 or a data URL on stdin.
// The normal mode returns geometry only. --ocr is a separate, explicit request.
import Foundation
import Vision
import ImageIO

let ocr = CommandLine.arguments.dropFirst().contains("--ocr")
func emit(_ value: [String: Any]) {
    if let bytes = try? JSONSerialization.data(withJSONObject: value) {
        FileHandle.standardOutput.write(bytes)
    }
}

func readImage() -> CGImage? {
    var data = FileHandle.standardInput.readDataToEndOfFile()
    if data.starts(with: "data:".utf8), let comma = data.firstIndex(of: 44) {
        data = data[(comma+1)...]
    }
    if !data.starts(with: [137,80,78,71]) {
        guard let decoded = Data(base64Encoded: data, options: .ignoreUnknownCharacters) else { return nil }
        data = decoded
    }
    guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    // Bounding boxes need less detail than explicit OCR. Limit peak RAM for big displays.
    let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                 kCGImageSourceThumbnailMaxPixelSize: ocr ? 6144 : 3072,
                                 kCGImageSourceShouldCacheImmediately: true]
    guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
    // Short one-line crops benefit from a larger character raster.
    guard ocr, min(image.width,image.height) < 48, max(image.width,image.height) < 2048,
          let zoom = CGContext(data:nil, width:image.width*2, height:image.height*2,
            bitsPerComponent:8, bytesPerRow:0, space:CGColorSpaceCreateDeviceRGB(),
            bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
    zoom.interpolationQuality = .high
    zoom.draw(image, in:CGRect(x:0, y:0, width:zoom.width, height:zoom.height))
    return zoom.makeImage() ?? image
}

let unit = CGRect(x:0, y:0, width:1, height:1)
func topLeft(_ r: CGRect) -> CGRect {
    CGRect(x:r.minX, y:1-r.maxY, width:r.width, height:r.height).intersection(unit)
}

// Vision works well for prominent outlines. Recover low-contrast controls and cards
// by pairing horizontal edges with matching, opposite contrast and two solid sides.
func uiBoxes(_ image: CGImage) -> [CGRect] {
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

func run(_ image: CGImage) throws {
    let handler = VNImageRequestHandler(cgImage:image, options:[:])
    let text = VNRecognizeTextRequest()
    text.recognitionLevel = .accurate // Fast misses most Chinese labels
    text.recognitionLanguages = ["zh-Hans", "en-US", "zh-Hant"]
    text.usesLanguageCorrection = ocr
    if ocr {
        try handler.perform([text])
        let lines = (text.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        emit(["text":lines.joined(separator:"\n")])
        return
    }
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
    emit(["boxes": boxes])
}

guard let image = readImage() else {
    emit(ocr ? ["text":"","error":"invalid image"] : ["boxes":[],"error":"invalid image"])
    exit(1)
}
do {
    try run(image)
} catch {
    emit(ocr ? ["text":"","error":"recognition failed"] : ["boxes":[],"error":"recognition failed"])
    exit(1)
}
