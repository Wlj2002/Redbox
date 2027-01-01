import AppKit
import SwiftUI

@main enum ControlsTest {
    @MainActor static func main() throws {
        for bits in 0..<128 {
            var flags=CGEventFlags()
            if bits & 1 != 0 {flags.insert(.maskAlternate)}
            if bits & 8 != 0 {flags.insert(.maskCommand)}
            if bits & 16 != 0 {flags.insert(.maskShift)}
            if bits & 32 != 0 {flags.insert(.maskControl)}
            if bits & 64 != 0 {flags.insert(.maskSecondaryFn)}
            for code in [Int64(49), Int64(1)] {
                let result=CaptureShortcut.matches(code:code,flags:flags,left:bits & 2 != 0,right:bits & 4 != 0)
                precondition(result == (bits==7 && code==49))
            }
        }
        let shortcut=CaptureShortcut()
        precondition(!shortcut.enabled)
        print("PASS 256 synthetic shortcuts, no keyboard events posted or observed")
        guard CommandLine.arguments.count>1 else { return }
        let folder=URL(fileURLWithPath:CommandLine.arguments[1])
        let app=NSApplication.shared
        app.setActivationPolicy(.accessory)
        if CommandLine.arguments.count>2 {
            app.applicationIconImage=NSImage(contentsOfFile:CommandLine.arguments[2])
        }
        let state=WelcomeState()
        precondition(!state.shortcut && !state.paste && !state.tracking)
        let sample=RedboxImages.sample()!
        let data=NSBitmapImageRep(cgImage:sample).representation(using:.png,properties:[:])!
        try data.write(to:folder.appendingPathComponent("Sample.png"))
        let photo=RedboxImages.decode(data)!
        precondition(photo.width==2000 && photo.height==1172 && RedboxImages.decode(Data("invalid".utf8))==nil)
        var out:[String]=[]
        for i in [0,1] {
            if i==1 {
                state.paste=true;state.shortcut=true;state.tracking=true
                state.report="中位偏差 88 pt · 注视后按 G 画框"
                state.message="权限或错误提示会显示在这里。"
            }
            let view=NSHostingView(rootView:WelcomeView(state:state))
            view.setFrameSize(view.fittingSize)
            let w=NSWindow(contentRect:view.bounds,styleMask:.borderless,backing:.buffered,defer:false)
            w.isReleasedWhenClosed=false
            w.setFrameOrigin(NSPoint(x:-9400,y:-9400));w.contentView=view
            w.orderBack(nil)
            RunLoop.main.run(until:Date().addingTimeInterval(0.16))
            view.layoutSubtreeIfNeeded()
            view.display()
            let rep=view.bitmapImageRepForCachingDisplay(in:view.bounds)!
            view.cacheDisplay(in:view.bounds,to:rep)
            try rep.representation(using:.png,properties:[:])!.write(to:folder.appendingPathComponent("Preview-\(i).png"))
            precondition(view.bounds.width==530 && view.bounds.height<690)
            out.append("\(view.bounds.width)x\(view.bounds.height)")
            w.orderOut(nil)
        }
        print("PASS standalone welcome, optional controls, locally generated example, image decode",out)
    }
}
