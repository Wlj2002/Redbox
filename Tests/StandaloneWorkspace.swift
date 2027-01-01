#if REDBOX_TESTS && REDBOX_WORKSPACE_TEST
import AppKit
import WebKit

// Runs real WKWebViews entirely offscreen using an isolated, synthetic
// account, generated bitmap and callbacks. Never opens a chat or the camera.
@main enum StandaloneWorkspaceTests {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let files = FileManager.default
        let cwd = files.currentDirectoryPath
        let root = URL(fileURLWithPath:CommandLine.arguments.dropFirst().first ?? cwd)
        let fixture = files.temporaryDirectory.appendingPathComponent("RedboxTests-" + UUID().uuidString)
        try files.createDirectory(at:fixture,withIntermediateDirectories:true)
        defer { try? files.removeItem(at:fixture) }
        let account = UUID().uuidString
        let org = UUID().uuidString
        let cliID = UUID().uuidString
        let id = "local_" + UUID().uuidString
        let resources = fixture.appendingPathComponent("Resources")
        let home = fixture.appendingPathComponent("Example")
        let empty = fixture.appendingPathComponent("Empty")
        let claude = home.appendingPathComponent("Library/Application Support/Claude")
        let session = claude.appendingPathComponent("claude-code-sessions/\(account)/\(org)")
        let logs = home.appendingPathComponent(".claude/projects/sample")
        for url in [resources,empty,session,logs] {
            try files.createDirectory(at:url,withIntermediateDirectories:true)
        }
        for name in ["editor.html","editor.js","render.js","edges.js","picker.html","gaze.js"] {
            let leaf = "redbox_" + name
            let bundled = root.appendingPathComponent(leaf)
            let source = root.appendingPathComponent(name == "gaze.js" ? "Resources":"plugin").appendingPathComponent(leaf)
            try files.copyItem(at: files.fileExists(atPath:bundled.path) ? bundled:source,
                               to: resources.appendingPathComponent(leaf))
        }
        func write(_ data:[String:Any], _ dir:URL, _ name:String) throws {
            try JSONSerialization.data(withJSONObject:data).write(to:dir.appendingPathComponent(name))
        }
        try write(["lastKnownAccountUuid":account, "lastActiveOrgUuid":org],claude,"config.json")
        try write(["sessionId":id, "cliSessionId":cliID,"title":"示例 <script>example</script>",
                   "lastActivityAt":1_772_236_800_000, "cwd":"sample"],session,id+".json")
        try write(["sessionId":cliID, "type":"last-prompt", "lastPrompt":"示例文本"], logs, cliID+".jsonl")

        let width = 1000, height = 560
        let context = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
                                space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x:0,y:0,width:width,height:height))
        let shot = RedboxShot(image:context.makeImage()!,
                              windowFrame:CGRect(x:120,y:160,width:500,height:280),
                              screenFrame:CGRect(x:30,y:40,width:1024,height:690))
        var picked:[String]=[]
        var pinned:Data?
        var count=0,issues:[String]=[]
        func wait(_ check: String, until: () -> Bool) {
            let t = Date().addingTimeInterval(10)
            while Date() < t && !until() {
                RunLoop.main.run(until:Date().addingTimeInterval(0.015))
            }
            precondition(until(), "FAIL: \(check) \(issues)")
        }
        func eval(_ web:WKWebView?,_ code:String, want:String="true") {
            guard let web else { preconditionFailure("Missing page") }
            var result:String?
            web.evaluateJavaScript("String((()=>{\(code)})())") { data,error in
                if let error { print(error);result = "ERROR" }
                else { result = data as? String }
            }
            wait(code,until:{result != nil})
            precondition(result == want,"unexpected result \(result ?? "nil") for \(code)")
        }
        func openShot(_ location:URL) -> AnnotationWorkspace {
            let w=AnnotationWorkspace(resources: resources)
            w.testCatalog=ConversationCatalog(home:location)
            w.onPick={data,_,id in if data.count>0 { picked.append(id) }}
            w.onEnd={ count+=1 }
            w.onPin={ pinned=$0 }
            w.onMessage={ issues.append($0) }
            w.show(shot:shot,pid:0,auto:false,numbered:true)
            wait("editor loaded"){ w.testWebView?.isHidden == false }
            return w
        }
        let w=openShot(home)
        eval(w.testWebView, "return [W,H,F.x,F.y,F.r,tools.children.length>14,document.getElementById('writing').hidden].join(',')",want:"1000,560,90,290,2,true,true")
        eval(w.testWebView, """
            // Simulate a visible editor while the actual test panel stays offscreen.
            const offscreen = document.hidden;
            if (offscreen) Object.defineProperty(document,'hidden',{configurable:true,value:false});
            window.installGaze();
            if(!window.redboxGaze) return false;
            const press = () => window.dispatchEvent(new KeyboardEvent('keydown',
                {key:'g',code:'KeyG',bubbles:true,cancelable:true}));
            window.redboxGaze.update(0.3,0.59,45,false);
            press();
            if (items.length !== 0) return false;
            window.redboxGaze.update(0.3,0.59,45,true);
            if (items.length !== 0) return false;
            press(); press();
            window.redboxGaze.close();
            if (offscreen) delete document.hidden;
            return items.length===1 && items[0].type==='rect' && items[0].color==='#ff302a';
            """)
        print("PASS scaled coordinates and G draws exactly one confirmed box")
        eval(w.testWebView,"command('choose');return true")
        wait("picker loaded"){ w.testPicker?.window?.isVisible == true }
        eval(w.testPicker, "return document.querySelector('.row .name').textContent.endsWith('</script>') && !!document.querySelector('#copyImage')")
        eval(w.testPicker, "post('choose','invalid');return true")
        wait("reject invalid id"){ w.testPicker == nil && picked.isEmpty }
        eval(w.testWebView,"command('choose');return true")
        wait("picker open again"){ w.testPicker?.window?.isVisible == true }
        eval(w.testPicker, "peeking=true;render(selection.r.id);return true")
        var loadedPreview = false, previewPending = false
        wait("preview loaded") {
            if !loadedPreview && !previewPending {
                previewPending = true
                w.testPicker?.evaluateJavaScript("document.getElementById('snippet')?.textContent") { value,_ in
                    loadedPreview = value as? String == "示例文本"
                    previewPending = false
                }
            }
            return loadedPreview
        }
        eval(w.testPicker, "post('back');return true")
        wait("back"){ w.testPicker == nil }
        eval(w.testWebView,"return items.length === 1 && !locked")
        eval(w.testWebView,"command('choose');return true")
        wait("picker second pass"){ w.testPicker?.window?.isVisible == true }
        eval(w.testPicker,"choose(selection.r);return true")
        wait("selection"){ count==1 && picked==[id] && w.testWebView == nil }
        print("PASS isolated real catalog, escaped title, preview, invalid selection, redraw and explicit handoff")
        let second=openShot(empty)
        eval(second.testWebView,"command('choose');return true")
        wait("empty picker"){ second.testPicker?.window?.isVisible == true }
        eval(second.testPicker,"return document.getElementById('copyImage').textContent.includes('复制图片') && !document.getElementById('place')")
        eval(second.testPicker,"back();return true")
        wait("empty back"){ second.testPicker == nil }
        eval(second.testWebView, "crop={x:100,y:100,w:150,h:55};command('pin');return true")
        wait("pin"){ pinned != nil && count==2 }
        if let pinned, let data=NSBitmapImageRep(data:pinned) {
            precondition(data.pixelsWide==150 && data.pixelsHigh==55)
        } else { preconditionFailure("missing PNG") }
        let third=openShot(empty)
        eval(third.testWebView,"command('cancel');return true")
        wait("cancel"){ count==3 }
        third.close()
        precondition(count==3 && issues.isEmpty)
        print("PASS no-account fallback, cropped PNG, single cleanup. No camera or real chat access.")
    }
}
#endif
