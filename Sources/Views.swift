import AppKit
import SwiftUI

#if !REDBOX_STANDALONE
final class ConsoleState: ObservableObject {
    @Published var phase: GazeSession.Phase = .off
    @Published var showDot = true
    @Published var problem: String?
    @Published var report = ""
    @Published var detail = ""
    @Published var assistant = ""
    var toggle: () -> Void = {}
    var retry: () -> Void = {}
    var changeDot: () -> Void = {}
    var settings: () -> Void = {}
    var quit: () -> Void = {}
}

private let cyan = Color(red:0.27,green:0.87,blue:0.85)
private let text2 = Color(red:0.69,green:0.76,blue:0.80)

private struct Instruction: View {
    let symbol:String
    let title:String
    let detail:String
    var body: some View {
        HStack(spacing:15) {
            Image(systemName:symbol).font(.system(size:17,weight:.medium)).foregroundStyle(cyan)
                .frame(width:36,height:36)
                .background(cyan.opacity(0.085),in:RoundedRectangle(cornerRadius:11,style:.continuous))
            VStack(alignment:.leading,spacing:4) {
                Text(title).font(.system(size:14,weight:.semibold))
                Text(detail).font(.system(size:12)).foregroundStyle(text2)
                    .lineLimit(2).fixedSize(horizontal:false,vertical:true)
            }
            Spacer(minLength:0)
        }
    }
}
struct ConsoleView: View {
    @ObservedObject var state: ConsoleState
    private var tracking: Bool { state.phase == .tracking }
    private var off: Bool { state.phase == .off }
    var body: some View {
        ZStack {
            Color(red:0.068,green:0.093,blue:0.121)
            RadialGradient(colors:[cyan.opacity(0.105),.clear], center:.topLeading,
                           startRadius:20,endRadius:320)
            VStack(alignment:.leading,spacing:0) {
                HStack(spacing:8) {
                    Image(systemName:"viewfinder.circle.fill").font(.system(size:19)).foregroundStyle(cyan)
                    Text("红框眼动").font(.system(size:13,weight:.semibold))
                    Text("实验版").font(.system(size:10,weight:.medium)).foregroundStyle(text2)
                        .padding(.horizontal,6).padding(.vertical,3)
                        .background(Color.white.opacity(0.08),in:RoundedRectangle(cornerRadius:5))
                    Spacer()
                    HStack(spacing:6) {
                        Circle().fill(off ? text2:cyan).frame(width:6,height:6)
                        Text(off ? "摄像头已关闭" : (tracking ? "眼动追踪中":"正在准备"))
                            .font(.system(size:11,weight:.medium)).foregroundStyle(off ? text2:cyan)
                    }
                }
                Spacer().frame(height:25)
                Text(tracking ? "正在跟随你的视线" : "看向哪里，框选哪里")
                    .font(.system(size:26,weight:.bold))
                Text(tracking ? state.report : "使用 Mac 内置摄像头，在内建屏幕上预选标注区域。")
                    .font(.system(size:13)).foregroundStyle(text2).padding(.top,7)
                Spacer().frame(height:22)
                VStack(alignment:.leading,spacing:16) {
                    if tracking {
                        Instruction(symbol:"eye",title:"注视信号",detail:state.detail)
                        Instruction(symbol:"macwindow",title:"红框连接",detail:state.assistant)
                    } else {
                        Instruction(symbol:"scope",title:"跟着圆点看，无需点击",detail:"9 点校准，另用 4 个位置测量偏差，约 20 秒。")
                        Instruction(symbol:"rectangle.dashed",title:"双 Option + 空格进入标注",detail:"看向目标，等青色虚线框出现。Tab 可切换候选。")
                    }
                    Instruction(symbol:"keyboard",title:"按 G 确认画框",detail:"保持鼠标可用。回车选择对话，眼动不会自动发送。")
                }.padding(18).background(Color.white.opacity(0.043),in:RoundedRectangle(cornerRadius:16,style:.continuous))
                .overlay(RoundedRectangle(cornerRadius:16,style:.continuous).stroke(Color.white.opacity(0.067),lineWidth:1))
                Spacer().frame(height:16)
                Toggle("在标注窗口外也显示注视光点",isOn:Binding(get:{state.showDot},set:{ _ in state.changeDot() }))
                    .font(.system(size:12)).toggleStyle(.switch).controlSize(.small).tint(cyan)
                    .frame(maxWidth:.infinity,alignment:.leading)
                if let problem=state.problem {
                    HStack(alignment:.center,spacing:8) {
                        Image(systemName:"info.circle.fill")
                        Text(problem).fixedSize(horizontal:false,vertical:true)
                        Spacer(minLength:0)
                        if problem.contains("系统设置") { Button("打开设置",action:state.settings).buttonStyle(.borderless) }
                    }.font(.system(size:12)).foregroundStyle(Color(red:1,green:0.8,blue:0.54))
                    .padding(.top,14)
                }
                Spacer().frame(height:21)
                HStack(spacing:10) {
                    Button(action:state.toggle) {
                        HStack(spacing:7) {
                            Image(systemName:off ? "video.fill":"stop.fill")
                            Text(off ? "开启摄像头并校准" : "停止并关闭摄像头")
                        }
                        .font(.system(size:14,weight:.semibold)).foregroundStyle(Color(red:0.04,green:0.11,blue:0.14))
                        .frame(maxWidth:.infinity,minHeight:43)
                        .background(off ? cyan : Color(red:1,green:0.66,blue:0.59),
                                    in:RoundedRectangle(cornerRadius:11,style:.continuous))
                    }.buttonStyle(.plain)
                    if tracking {
                        Button(action:state.retry) {
                            Text("重新校准").font(.system(size:13,weight:.medium)).padding(.horizontal,16)
                                .frame(height:43).background(.white.opacity(0.08),in:RoundedRectangle(cornerRadius:11))
                        }.buttonStyle(.plain)
                    }
                }
                HStack(spacing:5) {
                    Image(systemName:"lock.shield")
                    Text("仅本机处理，不录制、不上传。菜单栏眼睛图标可随时停止。")
                    Spacer()
                    Button("退出",action:state.quit).buttonStyle(.plain).foregroundStyle(cyan)
                }.font(.system(size:11)).foregroundStyle(text2).padding(.top,15)
            }.padding(.horizontal,28).padding(.top,34).padding(.bottom,23)
        }.frame(width:488).foregroundStyle(.white).preferredColorScheme(.dark)
    }
}

#endif

final class CalibrationPanel: NSPanel {
    override var canBecomeKey:Bool { true }
    var onCancel: (() -> Void)?
    override func keyDown(with event:NSEvent) {
        if event.keyCode == 53 { onCancel?() }
        else if event.modifierFlags.contains(.command) { super.keyDown(with:event) }
    }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}
final class TargetView: NSView {
    override var isFlipped: Bool { true }
    private var step = 0, total = 9
    private var checking = false
    private var message = ""
    private var point = XY.center, progress = 0.0
    private let accent = NSColor(srgbRed:0.25,green:0.90,blue:0.86,alpha:1)
    var onCancel: (() -> Void)?
    func update(_ info:Calibration) {
        step=info.position;total=info.total;checking=info.checking
        point=info.target;progress=info.progress;message=info.prompt
        needsDisplay=true
    }
    private var cancelRect:NSRect { NSRect(x:bounds.width-152,y:20,width:124,height:34) }
    override func mouseDown(with event: NSEvent) {
        if cancelRect.contains(convert(event.locationInWindow,from:nil)) {onCancel?()}
    }
    override func resetCursorRects() { addCursorRect(cancelRect,cursor:.pointingHand) }
    override func draw(_ dirtyRect:NSRect) {
        let back=NSColor(srgbRed:0.052,green:0.073,blue:0.100,alpha:1)
        let muted=NSColor(srgbRed:0.72,green:0.79,blue:0.84,alpha:1)
        back.setFill();bounds.fill()
        func text(_ s:String,_ x:Double,_ y:Double,_ size:Double,_ color:NSColor,_ center:Bool=false) {
            let attr:[NSAttributedString.Key:Any]=[.font:NSFont.systemFont(ofSize:size,weight:.medium),.foregroundColor:color]
            let str=s as NSString
            str.draw(at:NSPoint(x:x-(center ? str.size(withAttributes:attr).width/2:0),y:y),withAttributes:attr)
        }
        let w=bounds.width,h=bounds.height
        text(checking ? "验证偏差   \(step) / \(total)" : "眼动校准   \(step) / \(total)",30,28,15,.white)
        NSColor.white.withAlphaComponent(0.09).setFill()
        NSBezierPath(roundedRect:cancelRect,xRadius:10,yRadius:10).fill()
        text("停止   Esc",cancelRect.midX,28,14,muted,true)
        let gap=7.0, segment=23.0, length=Double(total)*(gap+segment)-gap
        for i in 0..<total {
            let x=(w-length)/2+Double(i)*(gap+segment)
            let box=NSRect(x:x,y:36,width:segment,height:4)
            (i<step-1 ? accent : (i==step-1 ? .white : muted.withAlphaComponent(0.2))).setFill()
            NSBezierPath(roundedRect:box,xRadius:2,yRadius:2).fill()
        }
        text(message,w/2,h-47,16,muted,true)
        let x=w*point.x, y=h*point.y
        func circle(_ radius:Double,_ color:NSColor) {
            color.setFill();NSBezierPath(ovalIn:NSRect(x:x-radius,y:y-radius,width:2*radius,height:2*radius)).fill()
        }
        let tint=checking ? NSColor(srgbRed:0.50,green:0.73,blue:1.0,alpha:1):accent
        circle(33,tint.withAlphaComponent(0.055));circle(24,tint.withAlphaComponent(0.13))
        let ring=NSBezierPath()
        ring.appendArc(withCenter:NSPoint(x:x,y:y),radius:22,startAngle:-90,endAngle:-90+360*max(0.002,progress))
        ring.lineCapStyle = .round;ring.lineWidth=3;tint.setStroke();ring.stroke()
        circle(10,.white);circle(6,tint);circle(2.5,back)
    }
}
final class ReticleView: NSView {
    var steady = false {didSet{ if oldValue != steady { needsDisplay=true } }}
    override func draw(_ dirtyRect:NSRect) {
        let color=NSColor(srgbRed:0.0,green:0.81,blue:0.88,alpha:1)
        for (size,ink) in [(30.0,color.withAlphaComponent(0.15)),(20,color.withAlphaComponent(0.30)),(13,.white),(9,color)] {
            ink.withAlphaComponent(ink.alphaComponent*(steady ? 1:0.60)).setFill()
            NSBezierPath(ovalIn:NSRect(x:(bounds.width-size)/2,y:(bounds.height-size)/2,width:size,height:size)).fill()
        }
    }
}
