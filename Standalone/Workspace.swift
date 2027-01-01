import AppKit
import ImageIO
import UniformTypeIdentifiers
import WebKit

/// A borderless key window so the editor can accept keyboard input without
/// registering an event tap, reading keys in other apps or requiring AX access.
@MainActor
private final class AnnotationPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    var onControl: (() -> Void)?
    var onCancel: (() -> Void)?
    var onShortcut: ((NSEvent) -> Bool)?
    private var controlDown = false

    override func sendEvent(_ event: NSEvent) {
        // Escape also works while the page is still hidden and cannot handle
        // its own key events. During editing WebKit handles text/drag cancellation.
        if event.type == .keyDown, event.keyCode == 53, onShortcut?(event) == true { return }
        switch event.type {
        case .flagsChanged:
            let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
            let control = event.keyCode == 59 || event.keyCode == 62
            if control && flags.isEmpty && controlDown {
                controlDown = false
                onControl?()
            } else {
                controlDown = control && flags == [.control]
            }
        case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown:
            controlDown = false
        default: break
        }
        super.sendEvent(event)
    }

    override func resignKey() {
        controlDown = false
        super.resignKey()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command) { controlDown = false }
        if onShortcut?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

@MainActor
private final class AnnotationPage: WKWebView {
    // Do not expose WebKit's default "Share", "Look Up" and navigation commands.
    override func menu(for event: NSEvent) -> NSMenu? { nil }
}

/// WebKit retains the script message handler. Keep the reference back to the
/// workspace weak even if a tab or renderer is lost before normal teardown.
@MainActor
private final class AnnotationPort: NSObject, WKScriptMessageHandler {
    weak var owner: AnnotationWorkspace?
    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any],
              let view = message.webView else { return }
        owner?.receive(body, from: view)
    }
}

@MainActor
final class AnnotationWorkspace: NSObject, NSWindowDelegate, WKNavigationDelegate {
    var onEnd: (() -> Void)?
    var onPick: ((Data, ConversationCatalog, String) -> Void)?
    var onPin: ((Data) -> Void)?
    var onMessage: ((String) -> Void)?

    private enum Stage { case idle, opening, editing, loadingList, openingList, selecting, saving, closed }
    private var stage: Stage = .idle
    private let resources: URL
    private let catalogQueue = DispatchQueue(label: "redbox.conversations", qos: .userInitiated)
    private let geometryQueue = DispatchQueue(label: "redbox.geometry", qos: .userInteractive)

    private var editorPanel: AnnotationPanel?
    private var editor: WKWebView?
    private var cover: NSImageView?
    private var shot: RedboxShot?
    private var sourcePID: pid_t = 0
    private var autoDetect = true, numbered = true
    private var detected = false, pageReady = false, showingGaze = false
    private var imageSource: String?
    private var mostRecentHit = -1
    private var savePanel: NSSavePanel?
    private var deadline: DispatchWorkItem?
    private var ocrToken: UUID?
    private var listToken: UUID?
    private var pickerPanel: AnnotationPanel?
    private var picker: WKWebView?
    private var catalog: ConversationCatalog?
    private var exported: Data?
    private var allowedIDs = Set<String>()
    private var listPayload: [String: Any]?

    init(resources: URL = Bundle.main.resourceURL!) {
        self.resources = resources
        super.init()
    }

    func show(shot: RedboxShot, pid: pid_t, auto: Bool, numbered: Bool) {
        guard stage == .idle else { return }
        guard shot.windowFrame.width > 0, shot.windowFrame.height > 0,
              shot.screenFrame.width > 0, shot.screenFrame.height > 0 else {
            finish("截图尺寸无效，请重新截图。")
            return
        }
        stage = .opening
        self.shot = shot
        self.sourcePID = pid
        self.autoDetect = auto
        self.numbered = numbered
        let html: String
        do { html = try editorHTML() }
        catch { finish("缺少标注组件，请重新安装应用。"); return }

        let (panel, web) = makePanel(shot.screenFrame, name: "annotation")
        editorPanel = panel
        editor = web
        panel.onControl = { [weak self] in
            guard let self, self.stage == .editing else { return }
            self.editor?.evaluateJavaScript("controlReleased()")
        }

        // Freeze the image immediately. While WebKit and the lossless PNG
        // are loading, accidental quick keystrokes stay in this app.
        let f = shot.windowFrame
        let imageView = NSImageView(frame: f.offsetBy(dx: -shot.screenFrame.minX, dy: -shot.screenFrame.minY))
        imageView.image = NSImage(cgImage: shot.image, size: f.size)
        imageView.imageScaling = .scaleAxesIndependently
        panel.contentView?.addSubview(imageView)
        cover = imageView
        web.isHidden = true
        present(panel)
        armTimeout(15)
        web.loadHTMLString(html, baseURL: nil)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let source = WorkspaceImage.uri(shot.image)
            DispatchQueue.main.async {
                guard let self, self.stage == .opening else { return }
                guard let source else { self.finish("无法编码截图。"); return }
                self.imageSource = source
                self.startIfReady()
            }
        }
    }

    func close() { finish() }

    /// The annotation surface uses an upper-left viewport origin. Gaze points
    /// arrive in global AppKit coordinates; no camera data enters WebKit.
    func gaze(point: NSPoint?, error: Double, steady: Bool, enabled: Bool) {
        guard let editor, let panel = editorPanel else { return }
        guard enabled, stage == .editing, panel.isKeyWindow else {
            disableGaze()
            return
        }
        showingGaze = true
        let bounds = panel.frame
        var args = [String: Any]()
        if let point, error.isFinite, error >= 0, bounds.contains(point) {
            args["sample"] = [(point.x - bounds.minX) / bounds.width,
                              (bounds.maxY - point.y) / bounds.height, error, steady] as [Any]
        } else { args["sample"] = NSNull() }
        js(editor, """
        if (!window.redboxGaze) window.installGaze?.();
        if (sample) window.redboxGaze?.update(...sample);
        else window.redboxGaze?.waiting();
        """, args)
    }

    private func disableGaze() {
        if showingGaze { editor?.evaluateJavaScript("window.redboxGaze?.close()") }
        showingGaze = false
    }

    private func finish(_ message: String? = nil, action: (() -> Void)? = nil) {
        guard stage != .closed else { return }
        stage = .closed
        deadline?.cancel()
        deadline = nil
        ocrToken = nil
        savePanel?.cancel(nil)
        savePanel = nil
        dismissPicker()
        dispose(editorPanel, editor)
        editorPanel = nil
        editor = nil
        shot = nil
        cover = nil
        imageSource = nil
        if let message { onMessage?(message) }
        action?()
        onEnd?()
        onEnd = nil
        onPin = nil
        onMessage = nil
        onPick = nil
    }

    private func dispose(_ panel: AnnotationPanel?, _ web: WKWebView?) {
        web?.configuration.userContentController.removeAllScriptMessageHandlers()
        web?.navigationDelegate = nil
        web?.stopLoading()
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel?.close()
    }

    private func armTimeout(_ seconds: Double) {
        deadline?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            switch self.stage {
            case .opening: self.finish("截图加载超时，请重试。")
            case .openingList, .loadingList: self.back("暂时无法加载对话，仍可用 ⌘C 复制。")
            case .selecting: self.back()
            case .editing: self.finish("标注已因长时间无操作关闭。")
            default: break
            }
        }
        deadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func resource(_ name: String) throws -> String {
        try String(contentsOf: resources.appendingPathComponent(name), encoding: .utf8)
    }

    private func editorHTML() throws -> String {
        var page = try resource("redbox_editor.html")
        for name in ["render", "edges", "editor"] {
            let script = try resource("redbox_\(name).js")
            page = page.replacingOccurrences(of: "<!-- \(name) -->", with: "<script>\n\(script)\n</script>")
        }
        // Install the optional gaze layer only on demand, after photo.onload.
        if let gaze = try? resource("redbox_gaze.js") {
            page = page.replacingOccurrences(of: "</body>",
                with: "<script>window.installGaze = function(){\n\(gaze)\n};</script></body>")
        }
        return page.replacingOccurrences(of: "保存 PNG 到下载文件夹", with: "保存 PNG…  ⌘S")
            .replacingOccurrences(of: "#11162570", with: "#20242d")
    }

    private func makePanel(_ rect: NSRect, name: String) -> (AnnotationPanel, WKWebView) {
        let list = name == "redbox"
        let panel = AnnotationPanel(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.hasShadow = list
        panel.backgroundColor = .clear
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + (list ? 3 : 2))
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        panel.animationBehavior = .none
        panel.acceptsMouseMovedEvents = true
        panel.isRestorable = false
        panel.delegate = self
        panel.title = list ? "选择对话" : "截图标注"
        panel.setFrame(rect, display: true)
        let bounds = NSRect(origin: .zero, size: rect.size)
        let host = NSView(frame: bounds)
        host.wantsLayer = true
        host.layer?.backgroundColor = (list ? NSColor(white: 0.08, alpha: 1)
                                      : NSColor(white: 0.14, alpha: 1)).cgColor
        host.layer?.cornerRadius = list ? 19 : 0
        host.layer?.masksToBounds = true
        panel.contentView = host
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = false
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        let port = AnnotationPort()
        port.owner = self
        cfg.userContentController.add(port, name: name)
        let page = AnnotationPage(frame: bounds, configuration: cfg)
        page.navigationDelegate = self
        page.isInspectable = false
        page.underPageBackgroundColor = .clear
        page.allowsBackForwardNavigationGestures = false
        page.allowsMagnification = false
        page.autoresizingMask = [.width, .height]
        host.addSubview(page)
        panel.onShortcut = { [weak self] in self?.shortcut($0) == true }
        panel.onCancel = { [weak self] in self?.escape() }
        return (panel, page)
    }

    private func present(_ panel: AnnotationPanel) {
        #if REDBOX_WORKSPACE_TEST
        panel.setFrameOrigin(NSPoint(x: -9000, y: -9000))
        panel.orderBack(nil)
        #else
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        #endif
    }

    // The sole main navigation is loadHTMLString. The page's CSP permits
    // inline bundled code and data images, with no outgoing connections.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let allow = action.targetFrame?.isMainFrame == true &&
            action.navigationType == .other && action.request.url?.absoluteString == "about:blank"
        decisionHandler(allow ? .allow : .cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === editor { finish("标注页面意外关闭，请重新截图。") }
        else if webView === picker { back("对话页面已关闭，可以复制图片。") }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let panel = notification.object as? AnnotationPanel else { return }
        DispatchQueue.main.asyncAfter(deadline: .now()+0.35) { [weak self, weak panel] in
            guard let self, let panel, !panel.isKeyWindow else { return }
            if (panel === self.editorPanel && [.opening, .editing, .loadingList, .openingList].contains(self.stage))
                || (panel === self.pickerPanel && self.stage == .selecting) {
                self.close()
            }
        }
    }

    private func escape() {
        switch stage {
        case .selecting: picker?.evaluateJavaScript("back()")
        case .loadingList, .openingList: back()
        case .editing: editor?.evaluateJavaScript("document.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape'}))")
        case .opening: close()
        default: break
        }
    }

    private func shortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        if event.keyCode == 53 && [.opening,.loadingList,.openingList].contains(stage) { escape(); return true }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags == [.command] || flags == [.shift, .command],
              let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        if key == "w" { escape(); return true }
        guard stage == .editing || stage == .selecting else { return false }
        let web = stage == .editing ? editor : picker
        guard let web else { return false }
        if stage == .selecting && (key == "n" || ["1","2","3","4","5"].contains(key)) {
            if !event.isARepeat {
                js(web, "document.dispatchEvent(new KeyboardEvent('keydown',{key:keyName,metaKey:true,shiftKey:shift}))",
                   ["keyName":key, "shift":flags.contains(.shift)])
            }
            return true
        }
        if stage == .editing && ["c","s","z"].contains(key) {
            let id = key == "c" ? "copy" : key == "s" ? "save" : flags.contains(.shift) ? "redo":"undo"
            js(web, "if (entry && op !== 'save') document.execCommand(op); else command(op);", ["op":id])
            return true
        }
        if let selector = ["v":"paste:","x":"cut:","a":"selectAll:","c":"copy:"][key] {
            return NSApp.sendAction(NSSelectorFromString(selector), to: nil, from: web)
        }
        return false
    }

    /// Arguments are bridged as values. Neither conversation metadata, OCR
    /// text nor image bytes are ever interpolated into executable code.
    private func js(_ web: WKWebView, _ body: String, _ arguments: [String: Any] = [:],
                    completion: ((Bool) -> Void)? = nil) {
        web.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { result in
            if case .success = result { completion?(true) }
            else { completion?(false) }
        }
    }

    private func startIfReady() {
        guard stage == .opening, pageReady, let source = imageSource, let shot, let editor else { return }
        imageSource = nil
        let f = shot.windowFrame, s = shot.screenFrame
        let config: [String: Any] = [
            "x":f.minX-s.minX, "y":s.maxY-f.maxY, "w":f.width, "h":f.height,
            "auto":autoDetect, "numbered":numbered
        ]
        js(editor, "startEditor(config, source)", ["config":config, "source":source]) { [weak self] ok in
            if !ok { self?.finish("无法显示截图。") }
        }
    }

    fileprivate func receive(_ body: [String: Any], from web: WKWebView) {
        guard let type = body["type"] as? String else { return }
        if web === picker { handleList(type, id: body["id"] as? String ?? ""); return }
        guard web === editor else { return }
        if stage == .opening {
            switch type {
            case "ready": pageReady = true; startIfReady()
            case "failure": finish("无法显示截图。")
            case "loaded":
                stage = .editing
                armTimeout(600)
                web.isHidden = false
                cover?.removeFromSuperview()
                cover = nil
                editorPanel?.makeFirstResponder(web)
                if autoDetect { detect() }
            default: break
            }
            return
        }
        if (stage == .loadingList || stage == .openingList) && type == "cancel" { back(); return }
        guard stage == .editing else { return }
        switch type {
        case "active": armTimeout(600)
        case "cancel": close()
        case "detect": detect()
        case "hit":
            guard let seq = body["seq"] as? Int, let x = body["x"] as? Double,
                  let y = body["y"] as? Double, (0...1).contains(x), (0...1).contains(y),
                  sourcePID > 0, let shot else { return }
            mostRecentHit = seq
            let pid = sourcePID
            geometryQueue.async { [weak self] in
                let boxes = CaptureService.hit(pid: pid, shot: shot, x: x, y: y)
                DispatchQueue.main.async {
                    guard let self, self.stage == .editing, self.mostRecentHit == seq,
                          let editor = self.editor else { return }
                    self.js(editor, "axReply(token, boxes)", ["token":seq,"boxes":boxes])
                }
            }
        case "export":
            guard let action = body["action"] as? String,
                  let uri = body["uri"] as? String, let data = WorkspaceImage.png(uri) else {
                resume("图片生成失败。")
                return
            }
            export(action, data)
        default: break
        }
    }

    private func detect() {
        guard !detected, let image = shot?.image else { return }
        detected = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let boxes = CaptureService.detect(image)
            DispatchQueue.main.async {
                guard let self, let editor = self.editor else { return }
                self.js(editor, "detected(boxes)", ["boxes":boxes])
            }
        }
    }

    private func export(_ action: String, _ data: Data) {
        switch action {
        case "choose": openPicker(data)
        case "copy": copyPNG(data)
        case "pin":
            guard let onPin else { resume("暂时无法贴图。"); return }
            finish { onPin(data) }
        case "save": save(data)
        case "ocr": recognize(data)
        default: resume("暂时无法导出。")
        }
    }

    private func copyPNG(_ data: Data) {
        let board = NSPasteboard.general
        board.clearContents()
        if board.setData(data, forType: .png) { finish("截图已复制，可按 ⌘V 粘贴。") }
        else { back("无法写入剪贴板，请保存图片。") }
    }

    private func save(_ data: Data) {
        guard let panel = editorPanel else { return }
        stage = .saving
        deadline?.cancel()
        disableGaze()
        let dialog = NSSavePanel()
        dialog.allowedContentTypes = [.png]
        dialog.canCreateDirectories = true
        dialog.isExtensionHidden = false
        let date = DateFormatter()
        date.dateFormat = "yyyy-MM-dd HH.mm.ss"
        dialog.nameFieldStringValue = "红框截图 " + date.string(from: Date()) + ".png"
        savePanel = dialog
        dialog.beginSheetModal(for: panel) { [weak self, weak dialog] result in
            guard let self, self.stage == .saving else { return }
            self.savePanel = nil
            guard result == .OK, let url = dialog?.url else { self.resume(); return }
            do {
                try data.write(to: url, options: .atomic)
                self.finish("已保存至 " + url.lastPathComponent)
            } catch { self.resume("无法写入该位置，请选择其他文件夹。") }
        }
    }

    private func recognize(_ data: Data) {
        guard let editor, ocrToken == nil else { return }
        let token = UUID()
        ocrToken = token
        let done: (String) -> Void = { [weak self, weak editor] text in
            guard let self, let editor, self.stage == .editing, self.ocrToken == token else { return }
            self.ocrToken = nil
            let message: String
            if text.isEmpty { message = "未识别到文字" }
            else {
                let board = NSPasteboard.general
                board.clearContents()
                message = board.setString(text, forType: .string) ? "已复制识别文字" : "复制失败"
            }
            self.js(editor, "ocrDone(msg)", ["msg":message])
        }
        DispatchQueue.main.asyncAfter(deadline: .now()+15) { done("") }
        DispatchQueue.global(qos: .userInitiated).async {
            let text = WorkspaceImage.image(data).map { CaptureService.recognize($0) } ?? ""
            DispatchQueue.main.async { done(text) }
        }
    }

    private func resume(_ message: String = "") {
        guard let editor, let panel = editorPanel, stage != .closed else { return }
        stage = .editing
        armTimeout(600)
        if !panel.isVisible { present(panel) }
        panel.makeFirstResponder(editor)
        js(editor, "resumeEditor(); if (msg) notice(msg)", ["msg":message])
    }

    #if REDBOX_TESTS
    var testWebView: WKWebView? { editor }
    var testPicker: WKWebView? { picker }
    var testCatalog: ConversationCatalog?
    #endif

    private func openPicker(_ data: Data) {
        guard let editor else { return }
        stage = .loadingList
        disableGaze()
        armTimeout(15)
        let token = UUID()
        listToken = token
        exported = data
        js(editor, "notice('正在读取本机对话…')")
        #if REDBOX_TESTS
        // Never fall through to real account data from a test build.
        let requested = testCatalog ?? ConversationCatalog(home: URL(fileURLWithPath: "/dev/null"))
        #else
        let requested = ConversationCatalog()
        #endif
        catalogQueue.async { [weak self] in
            let (items, config) = requested.load()
            let thumbnail = WorkspaceImage.thumbnail(data) ?? ""
            DispatchQueue.main.async {
                guard let self, self.listToken == token, self.stage == .loadingList else { return }
                self.catalog = requested
                self.allowedIDs = Set(items.compactMap { $0["id"] as? String })
                if config["codex"] as? Bool == true { self.allowedIDs.insert("new") }
                if config["claude"] as? Bool == true { self.allowedIDs.insert("new-claude") }
                self.listPayload = ["entries":items, "thumbnail":thumbnail, "settings":config,
                                    "empty":self.allowedIDs.isEmpty]
                self.loadPicker()
            }
        }
    }

    private func loadPicker() {
        guard let s = shot?.screenFrame, let html = try? resource("redbox_picker.html") else {
            back("无法加载对话界面，请按 ⌘C 复制。")
            return
        }
        let width = min(allowedIDs.isEmpty ? 600 : 1200, s.width-40)
        let height = min(allowedIDs.isEmpty ? 340 : min(630, max(450,s.height*0.72)), s.height-36)
        let rect = NSRect(x: floor(s.midX-width/2), y: floor(s.minY+(s.height-height)*0.61),
                          width: width, height: height)
        let (panel, page) = makePanel(rect, name: "redbox")
        pickerPanel = panel
        picker = page
        stage = .openingList
        armTimeout(8)
        page.loadHTMLString(html, baseURL: nil)
    }

    private func handleList(_ type: String, id: String) {
        guard let picker, let panel = pickerPanel else { return }
        if type == "ready", stage == .openingList, let payload = listPayload {
            listPayload = nil
            js(picker, """
            const copyButton = document.createElement('button');
            copyButton.textContent = '仅复制';
            copyButton.id = 'copyImage';
            copyButton.style.cssText = 'white-space:nowrap;border-radius:9px;padding:9px 13px;color:#f4f5f8;background:#333943';
            copyButton.onclick = () => post('copy');
            el('place').before(copyButton);
            if (empty) {
              el('thumb').src = thumbnail;
              el('place').remove();
              el('q').style.display = 'none';
              document.querySelector('.tools').style.display = 'none';
              const heading = add(document.querySelector('header'),'span','','使用已标注的截图');
              heading.style.fontSize = '17px';
              main.style.cssText = 'display:flex;flex-direction:column;align-items:center;justify-content:center;text-align:center;gap:12px;padding:20px';
              add(main,'strong','','本机暂未找到可用的对话').style.fontSize = '20px';
              add(main,'span','empty','可以先复制图片，再到任意应用按 ⌘V 粘贴。').style.margin = '0';
              const hint = add(main,'span','empty','使用对话选择器需要在本机登录兼容的 Codex 或 Claude 桌面客户端。');
              hint.style.cssText = 'margin:0;max-width:420px';
              el('name').textContent = '截图已准备好';
              el('meta').textContent = 'Esc 返回标注';
              copyButton.textContent = '复制图片  ↩';
              copyButton.style.cssText += ';color:#142443;background:#d4e1ff';
              window.addEventListener('keydown', e => {
                if (e.key === 'Enter' && !e.repeat) {
                  e.preventDefault(); e.stopImmediatePropagation(); post('copy');
                }
              },true);
            } else {
              startPicker(entries,thumbnail,settings);
            }
            """, payload) { [weak self, weak picker, weak panel] ok in
                guard let self, let picker, let panel, self.stage == .openingList,
                      picker === self.picker else { return }
                guard ok else { self.back("无法显示对话，请按 ⌘C 复制。"); return }
                self.stage = .selecting
                self.armTimeout(180)
                self.present(panel)
                panel.makeFirstResponder(picker)
                self.editorPanel?.orderOut(nil)
                picker.evaluateJavaScript("document.getElementById('q').focus()")
            }
            return
        }
        guard stage == .selecting, let data = exported, let catalog else { return }
        armTimeout(180)
        switch type {
        case "copy": copyPNG(data)
        case "back": back()
        case "choose":
            guard allowedIDs.contains(id), let onPick else { back("对话已不可用，请重新选择。"); return }
            finish { onPick(data, catalog, id) }
        case "preview":
            guard allowedIDs.contains(id), id != "new" && id != "new-claude" else { return }
            catalogQueue.async { [weak self, weak picker] in
                let text = catalog.preview(id)
                DispatchQueue.main.async {
                    guard let self, self.stage == .selecting, let picker, picker === self.picker else { return }
                    self.js(picker, "showSnippet(rowID,text)", ["rowID":id,"text":text])
                }
            }
        default: break
        }
    }

    private func dismissPicker() {
        listToken = nil
        dispose(pickerPanel, picker)
        pickerPanel = nil
        picker = nil
        catalog = nil
        exported = nil
        listPayload = nil
        allowedIDs.removeAll()
    }

    private func back(_ message: String = "") {
        dismissPicker()
        resume(message)
    }
}

private enum WorkspaceImage {
    static func uri(_ image: CGImage) -> String? {
        let bytes = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return "data:image/png;base64," + bytes.base64EncodedString()
    }

    static func png(_ uri: String) -> Data? {
        let prefix = "data:image/png;base64,"
        guard uri.hasPrefix(prefix),
              let data = Data(base64Encoded: String(uri.dropFirst(prefix.count))),
              data.starts(with: [137,80,78,71,13,10,26,10]) else { return nil }
        return data
    }

    static func image(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    static func thumbnail(_ data: Data) -> String? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceThumbnailMaxPixelSize: 204] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return uri(thumb)
    }
}
