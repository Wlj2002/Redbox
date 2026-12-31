import AppKit
import SwiftUI
import AVFoundation

final class GazeApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let state = ConsoleState()
    private let session = GazeSession()
    private var bridge: EditorBridge?
    private var calibratedDisplay: CGDirectDisplayID?
    private var frame: NSRect = .zero
    private var displayRect: CGRect = .zero
    private var status: NSStatusItem!
    private var window: NSWindow?
    private var content: NSHostingView<ConsoleView>?
    private var calibration: CalibrationPanel?
    private var target: TargetView?
    private let gazeCursor = ReticleView(frame:NSRect(x:0,y:0,width:36,height:36))
    private var cursor: NSPanel?
    private var previous: NSRunningApplication?
    private var lastLabel = 0.0
    private var lastGood = 0.0
    private var quitting = false
    private var internalScreen: NSScreen? {
        NSScreen.screens.first { screen in
            guard let id=screen.displayID else {return false}
            return CGDisplayIsBuiltin(id) != 0 && CGDisplayIsActive(id) != 0
        }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        state.toggle = { [weak self] in self?.toggle() }
        state.retry = { [weak self] in self?.recalibrate() }
        state.changeDot = { [weak self] in self?.changeDot() }
        state.quit = { NSApp.terminate(nil) }
        state.settings = {
            if let url=URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                NSWorkspace.shared.open(url)
            }
        }
        session.changed = { [weak self] phase, reason in self?.changed(to:phase,reason:reason) }
        session.progress = { [weak self] info in self?.target?.update(info) }
        session.updated = { [weak self] result in self?.update(result) }
        status=NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        refreshMenu()
        let workspace=NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.willPowerOffNotification] {
            workspace.addObserver(self,selector:#selector(suspend),name:name,object:nil)
        }
        DistributedNotificationCenter.default().addObserver(self,selector:#selector(suspend),name:NSNotification.Name("com.apple.screenIsLocked"),object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(checkDisplay),name:NSApplication.didChangeScreenParametersNotification,object:nil)
        showControls()
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool {
        if session.phase != .calibration {showControls()}
        return true
    }
    func applicationWillTerminate(_ notification: Notification) {
        quitting=true;session.stop()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }
    func applicationDidResignActive(_ notification: Notification) {
        if session.phase == .calibration { session.stop("校准窗口已离开前台，眼动已停止。") }
    }
    func windowShouldClose(_ sender:NSWindow) -> Bool {
        if session.phase == .authorizing { session.stop() }
        return true
    }
    @objc private func suspend() {
        if !Thread.isMainThread { DispatchQueue.main.async { [weak self] in self?.suspend() };return }
        session.stop()
    }
    @objc private func checkDisplay() {
        if session.phase == .off {return}
        guard let screen=internalScreen, screen.displayID == calibratedDisplay, frame == screen.frame,
              let id=calibratedDisplay, CGDisplayBounds(id)==displayRect else {
            session.stop("显示器布局变化，请重新开启眼动并校准。");return
        }
    }
    private func savePreviousApp() {
        if let app=NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previous=app
        }
    }
    @objc private func showControls() {
        if quitting || session.phase == .calibration { return }
        savePreviousApp()
        if window == nil {
            let host=NSHostingView(rootView:ConsoleView(state:state))
            let size=NSSize(width:488,height:host.fittingSize.height)
            let w=NSWindow(contentRect:NSRect(origin:.zero,size:size),styleMask:[.titled,.closable,.fullSizeContentView],
                backing:.buffered,defer:false)
            w.isReleasedWhenClosed=false
            w.title="红框眼动";w.titleVisibility = .hidden;w.titlebarAppearsTransparent=true
            w.appearance=NSAppearance(named:.darkAqua)
            w.isMovableByWindowBackground=true
            w.standardWindowButton(.zoomButton)?.isHidden=true
            w.standardWindowButton(.miniaturizeButton)?.isHidden=true
            w.contentView=host;w.delegate=self;w.center()
            w.collectionBehavior=[.moveToActiveSpace,.fullScreenAuxiliary]
            window=w;content=host
        }
        resizeConsole()
        NSApp.activate(ignoringOtherApps:true)
        window?.makeKeyAndOrderFront(nil)
    }
    private func resizeConsole() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let w=self.window, let host=self.content else {return}
            host.layoutSubtreeIfNeeded()
            let size=host.fittingSize
            if size.height > 100 && size.height < 900 {
                let old=w.frame
                w.setFrame(NSRect(x:old.minX,y:old.maxY-ceil(size.height),width:488,height:ceil(size.height)),display:true)
            }
        }
    }
    private func refreshMenu() {
        let enabled=session.phase != .off
        let tracking=session.phase == .tracking
        let icon=NSImage(systemSymbolName:enabled ? "eye.fill":"eye",accessibilityDescription:"红框眼动")
        icon?.isTemplate=true;status.button?.image=icon
        status.button?.title=enabled ? " ·":""
        status.button?.toolTip=enabled ? "红框眼动 · 摄像头已启用":"红框眼动 · 摄像头已关闭"
        let menu=NSMenu()
        func add(_ name:String,_ action:Selector?=nil,_ key:String="") -> NSMenuItem {
            let item=NSMenuItem(title:name,action:action,keyEquivalent:key)
            item.target=self;menu.addItem(item);return item
        }
        _=add(tracking ? "眼动追踪中  ·  "+state.report : (enabled ? "正在准备眼动":"红框眼动 · 摄像头已关闭"))
        menu.addItem(.separator())
        _=add(enabled ? "停止眼动并关闭摄像头":"开启眼动并校准",#selector(toggle))
        if tracking {
            _=add("重新校准",#selector(recalibrate))
            _=add("双 Option + 空格标注，G 确认")
        }
        let item=add("标注窗口外显示光点",#selector(changeDot))
        item.state=state.showDot ? .on:.off
        menu.addItem(.separator())
        _=add("打开控制面板",#selector(showControls))
        _=add("退出红框眼动",#selector(quit),"q")
        status.menu=menu
    }
    @objc private func quit(){ NSApp.terminate(nil) }
    @objc private func changeDot() {
        state.showDot.toggle()
        if !state.showDot { cursor?.orderOut(nil) }
        refreshMenu()
    }
    @objc private func toggle() {
        if session.phase != .off { session.stop();return }
        guard let screen=internalScreen,let id=screen.displayID else {
            state.problem="请打开 MacBook 上盖并启用内建屏幕，实验暂不支持外接屏幕。"
            showControls();return
        }
        savePreviousApp()
        frame=screen.frame;calibratedDisplay=id;displayRect=CGDisplayBounds(id)
        state.detail="等待双眼进入画面";state.assistant="正在连接标注窗口"
        session.start(using:Camera(),screenSize:XY(x:frame.width,y:frame.height))
    }
    @objc private func recalibrate() {
        guard session.phase == .tracking else {return}
        savePreviousApp()
        session.calibrate(screenSize:XY(x:frame.width,y:frame.height))
    }
    private func changed(to phase:GazeSession.Phase,reason:String?) {
        state.phase=phase;state.problem=reason
        if phase != .tracking {
            bridge?.disconnect();bridge=nil;cursor?.orderOut(nil)
            state.report=""
        }
        switch phase {
        case .off:
            calibration?.orderOut(nil);calibration=nil;target=nil
            calibratedDisplay=nil
            if reason != nil && !quitting && (NSApp.isActive || window?.isVisible==true) { showControls() }
        case .authorizing: break
        case .calibration:
            window?.orderOut(nil)
            let p=CalibrationPanel(contentRect:frame,styleMask:.borderless,backing:.buffered,defer:false)
            p.isReleasedWhenClosed=false;p.hidesOnDeactivate=false
            p.level=NSWindow.Level(rawValue:NSWindow.Level.statusBar.rawValue+3)
            p.collectionBehavior=[.moveToActiveSpace,.fullScreenAuxiliary,.ignoresCycle]
            p.isOpaque=true;p.hasShadow=false;p.animationBehavior = .none
            let target=TargetView(frame:NSRect(origin:.zero,size:frame.size))
            p.contentView=target;self.target=target
            p.onCancel = { [weak self] in self?.session.stop() };target.onCancel=p.onCancel
            calibration=p
            NSApp.activate(ignoringOtherApps:true)
            p.setFrame(frame,display:true);p.makeKeyAndOrderFront(nil)
        case .tracking:
            calibration?.orderOut(nil);calibration=nil;target=nil
            guard let value=session.accuracy,let display=calibratedDisplay else {session.stop();return}
            state.report = "中位偏差 \(Int(value.medianPoints.rounded())) pt" + (value.coarse ? " · 适合大区域":"")
            let link=EditorBridge();bridge=link
            state.assistant="未连接红框插件，仍可使用屏幕光点。"
            link.onChange={ [weak self] state in
                guard let self else {return}
                switch state {
                case .offline: self.state.assistant="未连接红框插件，仍可使用屏幕光点。"
                case .editing: self.state.assistant="正在预选目标。Tab 换选，G 画红框。"
                case .other: self.state.assistant="请把标注窗口移到 Mac 内建屏幕。"
                default: self.state.assistant="已连接。左右 Option + 空格进入标注。"
                }
            }
            if let resources=Bundle.main.resourceURL { link.connect(display:display,resources:resources) }
            lastGood=0;lastLabel=0
            if let previous, !previous.isTerminated {previous.activate(options:[])}
            self.previous=nil
        }
        refreshMenu();resizeConsole()
    }
    private func update(_ result:Result<Tracker.Reading,TrackingIssue>) {
        guard session.phase == .tracking,let link=bridge,let value=session.accuracy else {return}
        let now=ProcessInfo.processInfo.systemUptime
        switch result {
        case .failure(let issue):
            link.tick(point:nil,error:0,steady:false)
            cursor?.orderOut(nil)
            if now-lastGood>0.35 && now-lastLabel>0.30 {
                state.detail=issue.rawValue;lastLabel=now
            }
        case .success(let reading):
            lastGood=now
            if now-lastLabel>0.35 {
                state.detail="双眼可见，正在估计注视区域。";lastLabel=now
            }
            let p=reading.point
            let global=XY(x:displayRect.minX+p.x*displayRect.width,y:displayRect.minY+p.y*displayRect.height)
            link.tick(point:global,error:value.medianPoints,steady:reading.steady)
            if state.showDot && (link.state == .idle || link.state == .offline) {
                if cursor == nil {
                    let win=NSPanel(contentRect:gazeCursor.bounds,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
                    win.isReleasedWhenClosed=false;win.isOpaque=false;win.backgroundColor = .clear
                    win.hasShadow=false;win.ignoresMouseEvents=true;win.hidesOnDeactivate=false
                    win.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle,.transient]
                    win.level=NSWindow.Level(rawValue:NSWindow.Level.statusBar.rawValue+1)
                    win.contentView=gazeCursor;win.animationBehavior = .none
                    cursor=win
                }
                gazeCursor.steady=reading.steady
                let pos=NSPoint(x:frame.minX+p.x*frame.width-18,y:frame.maxY-p.y*frame.height-18)
                cursor?.setFrameOrigin(pos)
                if cursor?.isVisible == false {cursor?.orderFrontRegardless()}
            } else { cursor?.orderOut(nil) }
        }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value }
}
@main enum RedboxMain {
    static func main() {
        let app=NSApplication.shared
        let delegate=GazeApp()
        app.setActivationPolicy(.accessory)
        app.delegate=delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
