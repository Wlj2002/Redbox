import AppKit
import SwiftUI

@main
enum ViewSmoke {
    @MainActor static func main() throws {
        let app=NSApplication.shared
        app.setActivationPolicy(.accessory)
        let dir=URL(fileURLWithPath:CommandLine.arguments[1])
        func render(_ view:NSView,_ name:String) throws {
            let w=NSWindow(contentRect:view.bounds,styleMask:[.borderless],backing:.buffered,defer:false)
            w.isReleasedWhenClosed=false
            w.setFrameOrigin(NSPoint(x:-6200,y:-9000))
            w.appearance=NSAppearance(named:.darkAqua)
            w.contentView=view
            w.orderBack(nil)
            RunLoop.current.run(until:Date().addingTimeInterval(0.18))
            view.layoutSubtreeIfNeeded()
            view.display()
            let rep=view.bitmapImageRepForCachingDisplay(in:view.bounds)!
            view.cacheDisplay(in:view.bounds,to:rep)
            try rep.representation(using:.png,properties:[:])!.write(to:dir.appendingPathComponent(name+".png"))
            print(name,view.bounds.width,view.bounds.height)
            w.orderOut(nil)
        }
        for which in 0...2 {
            let state=ConsoleState()
            if which==1 {
                state.problem="摄像头权限未开启。请在「系统设置 › 隐私与安全性 › 摄像头」中允许红框眼动。"
            } else if which==2 {
                state.phase = .tracking;state.report="中位偏差 152 pt · 适合大区域"
                state.detail="双眼可见，正在估计注视区域。";state.assistant="已连接。左右 Option + 空格进入标注。"
            }
            let root=NSHostingView(rootView:ConsoleView(state:state))
            root.setFrameSize(root.fittingSize)
            try render(root,"panel-\(which)")
        }
        let target=TargetView(frame:NSRect(x:0,y:0,width:1112,height:696))
        target.update(Calibration(screenSize:XY(x:1112,y:696)))
        try render(target,"calibration")
    }
}
