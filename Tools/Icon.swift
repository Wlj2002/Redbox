import AppKit
let folder=URL(fileURLWithPath:CommandLine.arguments[1])
try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
for size in [16,32,128,256,512] {
    for scale in [1,2] {
        let n=size*scale
        guard let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,
                bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,
                bytesPerRow:0,bitsPerPixel:0),let context=NSGraphicsContext(bitmapImageRep:rep) else {exit(1)}
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=context
        context.cgContext.scaleBy(x:Double(n)/1024,y:Double(n)/1024)
        let boundary=NSBezierPath(roundedRect:NSRect(x:95,y:95,width:834,height:834),xRadius:189,yRadius:189)
        NSGraphicsContext.saveGraphicsState()
        let shadow=NSShadow()
        shadow.shadowBlurRadius=Double(n)*0.026
        shadow.shadowOffset=NSSize(width:0,height:-Double(n)*0.015)
        shadow.shadowColor=NSColor.black.withAlphaComponent(0.25);shadow.set()
        NSColor.black.setFill();boundary.fill()
        NSGraphicsContext.restoreGraphicsState()
        let top=NSColor(srgbRed:0.093,green:0.246,blue:0.292,alpha:1)
        let bottom=NSColor(srgbRed:0.043,green:0.085,blue:0.158,alpha:1)
        NSGradient(starting:top,ending:bottom)?.draw(in:boundary,angle:-66)
        let cyan=NSColor(srgbRed:0.26,green:0.93,blue:0.84,alpha:1)
        let edge=NSBezierPath()
        for a in [-1.0,1] {
            for b in [-1.0,1] {
                edge.move(to:NSPoint(x:512+a*161,y:512+b*240))
                edge.line(to:NSPoint(x:512+a*235,y:512+b*240))
                edge.curve(to:NSPoint(x:512+a*283,y:512+b*192),controlPoint1:NSPoint(x:512+a*264,y:512+b*240),controlPoint2:NSPoint(x:512+a*283,y:512+b*220))
                edge.line(to:NSPoint(x:512+a*283,y:512+b*133))
            }
        }
        edge.lineWidth=46;edge.lineCapStyle = .round;cyan.setStroke();edge.stroke()
        let eye=NSBezierPath()
        eye.move(to:NSPoint(x:239,y:512))
        eye.curve(to:NSPoint(x:785,y:512),controlPoint1:NSPoint(x:370,y:722),controlPoint2:NSPoint(x:654,y:722))
        eye.curve(to:NSPoint(x:239,y:512),controlPoint1:NSPoint(x:654,y:302),controlPoint2:NSPoint(x:370,y:302))
        NSColor.white.setFill();eye.fill()
        bottom.setFill();NSBezierPath(ovalIn:NSRect(x:389,y:389,width:246,height:246)).fill()
        cyan.setFill();NSBezierPath(ovalIn:NSRect(x:459,y:459,width:106,height:106)).fill()
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        let name="icon_\(size)x\(size)"+(scale==2 ? "@2x":"")+".png"
        try rep.representation(using:.png,properties:[:])!.write(to:folder.appendingPathComponent(name))
    }
}
