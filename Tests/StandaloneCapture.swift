import AppKit
import CoreText

/// Pure metadata and synthetic-raster tests. Never asks macOS for a window,
/// display list, screen-recording permission, or a user's camera.
@main enum StandaloneCaptureTests {
    private static func fake(_ id: Int, _ pid: Int, layer: Int = 0, size: Int = 400,
                             visible: Bool = true, alpha: Double = 1.0) -> [String:Any] {
        let bounds = CGRect(x:-500,y:100,width:size,height:400)
        return [
            kCGWindowNumber as String:id,
            kCGWindowLayer as String:layer,
            kCGWindowOwnerPID as String:pid,
            kCGWindowIsOnscreen as String:visible,
            kCGWindowAlpha as String:alpha,
            kCGWindowBounds as String:bounds.dictionaryRepresentation
        ]
    }

    private static func pattern() -> CGImage {
        let ctx = CGContext(data:nil,width:1000,height:500,bitsPerComponent:8,bytesPerRow:0,
                            space:CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(gray:1,alpha:1)
        ctx.fill(CGRect(x:0,y:0,width:1000,height:500))
        ctx.setFillColor(gray:0.6,alpha:1)
        ctx.fill(CGRect(x:80,y:350,width:510,height:110))
        let text = NSAttributedString(string:"Redbox 2026",attributes:[
            NSAttributedString.Key(kCTFontAttributeName as String):
                CTFontCreateWithName("Helvetica-Bold" as CFString,72,nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String):CGColor(gray:0,alpha:1)
        ])
        ctx.textPosition = CGPoint(x:200,y:100)
        CTLineDraw(CTLineCreateWithAttributedString(text),ctx)
        return ctx.makeImage()!
    }

    static func main() {
        let invalid = [fake(10,999),fake(11,162,layer:4),fake(12,162,size:30),
                       fake(13,162,visible:false),fake(14,162,alpha:0)]
        let windows = invalid + [fake(15,162),fake(17,162)]
        precondition(CaptureService.frontID(invalid,pid:162) == nil)
        precondition(CaptureService.frontID(windows,pid:162) == 15)
        precondition(CaptureService.frontID(windows,pid:-1) == nil)
        precondition(CaptureService.frontID(windows,pid:1) == nil)
        let native = CaptureService.pixels(points:CGSize(width:1512,height:982),scale:2)!
        precondition(native.width == 3024 && native.height == 1964)
        let large = CaptureService.pixels(points:CGSize(width:16384,height:8192),scale:2)!
        precondition(large.width == 8192 && large.height == 4096)
        precondition(CaptureService.pixels(points:.zero,scale:1) == nil)
        precondition(CaptureService.pixels(points:CGSize(width:100,height:100),scale:.nan) == nil)
        let main = NSRect(x:0,y:0,width:1600,height:1000)
        let upperLeft = NSRect(x:-1200,y:500,width:1200,height:900)
        let frames = [main,upperLeft]
        let source = NSRect(x:-520,y:-300,width:600,height:500)
        let flipped = CaptureService.appKitFrame(source,primaryTop:main.maxY)
        precondition(flipped == CGRect(x:-520,y:800,width:600,height:500))
        precondition(CaptureService.appKitFrame(flipped,primaryTop:main.maxY) == source)
        precondition(CaptureService.screenIndex(for:flipped,frames:frames) == 1)
        precondition(CaptureService.screenIndex(for:main,frames:frames) == 0)
        precondition(CaptureService.screenIndex(for:flipped.offsetBy(dx:4000,dy:0),frames:frames) == nil)
        let image = pattern()
        let untitled = RedboxShot(image:image,windowFrame:flipped,screenFrame:upperLeft)
        precondition(CaptureService.hit(pid:0,shot:untitled,x:0.2,y:0.5).isEmpty)
        precondition(CaptureService.hit(pid:162,shot:untitled,x:0.2,y:0.5).isEmpty)
        print("PASS window ownership, front order, layer, visibility, monitor layout, Retina, AX opt-out")
        guard CommandLine.arguments.contains("--vision") else { return }
        let rows = CaptureService.detect(image)
        precondition(JSONSerialization.isValidJSONObject(rows))
        precondition(rows.allSatisfy { row in
            row.count == 5 && row.prefix(4).allSatisfy { n in
                (n as? NSNumber).map { (0...1).contains($0.doubleValue) } == true
            } && ["rect","text"].contains(row[4] as? String ?? "")
        })
        let expected = [0.08,0.08,0.51,0.22]
        precondition(rows.contains { row in
            row[4] as? String == "rect" && zip(row,expected).allSatisfy {
                abs(($0.0 as! NSNumber).doubleValue - $0.1) < 0.01
            }
        })
        precondition(rows.contains { row in
            row[4] as? String == "text" && (row[1] as! NSNumber).doubleValue > 0.5
        })
        let result = CaptureService.recognize(image).lowercased()
        precondition(result.contains("redbox") && result.contains("2026"))
        print("PASS synthetic UI rectangle, Vision text geometry and explicit OCR")
    }
}
