import AppKit
import ApplicationServices
import Foundation
import SQLite3

// Read only. A failed lookup must never create a database on a clean Mac.
private final class CatalogDB {
    enum Failure: Error { case unavailable }
    typealias Row = [String:String]
    private let handle: OpaquePointer
    init(_ file: URL) throws {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_NOFOLLOW
        guard sqlite3_open_v2(file.path, &db, flags, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            throw Failure.unavailable
        }
        handle = db
        sqlite3_busy_timeout(db, 50)
    }
    deinit { sqlite3_close(handle) }
    func rows(_ sql: String, _ values: [String] = []) throws -> [Row] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw Failure.unavailable
        }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() {
            guard sqlite3_bind_text(statement, Int32(index+1), value, -1,
                                    unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK else {
                throw Failure.unavailable
            }
        }
        let keys = (0..<sqlite3_column_count(statement)).map { String(cString: sqlite3_column_name(statement, $0)) }
        var result = [Row]()
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return result
            case SQLITE_ROW:
                var row = Row()
                for (i, key) in keys.enumerated() {
                    if let p = sqlite3_column_text(statement, Int32(i)) {
                        row[key] = String(cString: p)
                    }
                }
                result.append(row)
            default: throw Failure.unavailable
            }
        }
    }
    func setting(_ scope: String, _ key: String) throws -> Any? {
        let sql = "SELECT value FROM settings WHERE scope=? AND key=? LIMIT 1"
        guard let value = try rows(sql,[scope,key]).first?["value"] else { return nil }
        return try JSONSerialization.jsonObject(with: Data(value.utf8), options: .fragmentsAllowed)
    }
}

/// A picker publishes one immutable, value-typed snapshot. The lock protects
/// all shared state; database handles and parsed JSON stay local to each call.
/// A preview can safely overlap main-thread destination and focus checks.
final class ConversationCatalog: @unchecked Sendable {
    private enum Provider: String {
        case codex = "Codex", chatGPT = "ChatGPT", claude = "Claude Code"
        var bundle: String { self == .claude ? "com.anthropic.claudefordesktop" : "com.openai.codex" }
    }
    private struct Destination {
        let id: String
        let title: String
        let provider: Provider
        var project = ""
        var folder = ""
        var time: Int64 = 0
        var automatic = false
        func item(current: String) -> [String:Any] {
            let label = title + " " + project
            return ["id":id, "title":title, "provider":provider.rawValue, "project":project, "folder":folder,
                    "time":time, "auto":automatic, "current":id == current,
                    "py":label.applyingTransform(.mandarinToLatin,reverse:false) ?? label]
        }
    }
    private struct Account: Equatable {
        let owner: String
        let account: String
        let user: String
    }
    private struct Context {
        let account: Account
        let current: String
        var projects: [String:Any] = [:]
        var assignments: [String:Any] = [:]
    }
    private let home: URL
    private var codex: URL { home.appendingPathComponent(".codex") }
    private var claude: URL { home.appendingPathComponent("Library/Application Support/Claude") }
    private struct Snapshot {
        let byID: [String:Destination]
        let openAIAccount: Account?
        let claudeOwner: String?
    }
    private let lock = NSLock()
    private var published = Snapshot(byID:[:],openAIAccount:nil,claudeOwner:nil)
    private var preferredClaude: String?
    private var snapshot: Snapshot { lock.withLock { published } }

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) { self.home = home }

    private func validUUID(_ s: String) -> Bool { s.utf8.count == 36 && UUID(uuidString:s) != nil }
    private func isFile(_ file: URL, _ type: FileAttributeType = .typeRegular) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath:file.path)[.type] as? FileAttributeType) == type
    }
    private func json(_ file: URL) -> [String:Any]? {
        guard isFile(file), let data = try? Data(contentsOf:file, options: .mappedIfSafe) else { return nil }
        return (try? JSONSerialization.jsonObject(with:data)) as? [String:Any]
    }
    private func database(_ stem: String) throws -> CatalogDB {
        let versions = try FileManager.default.contentsOfDirectory(atPath:codex.path).compactMap { f -> Int? in
            guard f.hasPrefix(stem+"_"), f.hasSuffix(".sqlite") else { return nil }
            return Int(f.dropFirst(stem.count + 1).dropLast(7))
        }
        guard let latest = versions.max() else { throw CatalogDB.Failure.unavailable }
        return try CatalogDB(codex.appendingPathComponent("\(stem)_\(latest).sqlite"))
    }

    // Bind local threads to the single current desktop account. Ambiguous or old
    // desktop schemas fall back to the clipboard, never a scan of all owners.
    private func context(withProjects: Bool = false) throws -> Context {
        let db = try CatalogDB(codex.appendingPathComponent(".codex-global-state.sqlite"))
        guard let owner = try db.setting("global","electron-renderer-content-owner") as? String,
              !owner.isEmpty else { throw CatalogDB.Failure.unavailable }
        let scope = "electron-owner-atoms:" + owner
        let settings = try db.setting(scope,"settings-workspace-owner-v1") as? [String:Any] ?? [:]
        let accounts = settings.keys.compactMap { key -> Account? in
            guard let fields = (try? JSONSerialization.jsonObject(with:Data(key.utf8))) as? [Any],
                  fields.count >= 3, fields[2] as? String == "local",
                  let account = fields[0] as? String, !account.isEmpty,
                  let user = fields[1] as? String, !user.isEmpty else { return nil }
            return Account(owner:owner, account:account, user:user)
        }
        guard accounts.count == 1 else { throw CatalogDB.Failure.unavailable }
        let route = try db.setting(scope,"desktop-last-route-v1")
        let raw = (route as? [String:Any])?["route"] as? String ?? route as? String ?? ""
        let path = raw.prefix { $0 != "?" && $0 != "#" }
        let parts = path.split(separator:"/")
        var current = ""
        if path == "/" || path == "/new" { current = "new" }
        else if path.hasPrefix("/"), let final = parts.last, validUUID(String(final)),
                (parts.count == 2 && (parts[0] == "local" || parts[0] == "c")) ||
                (parts.count == 4 && parts[0] == "g" && parts[2] == "c") {
            current = String(final)
        }
        var ctx = Context(account:accounts[0],current:current)
        if withProjects {
            ctx.projects = (try? db.setting("global","local-projects")) as? [String:Any] ?? [:]
            ctx.assignments = (try? db.setting("global","thread-project-assignments")) as? [String:Any] ?? [:]
        }
        return ctx
    }
    private let visible = """
        FROM threads WHERE creator_account_id=? AND creator_user_id=? AND archived=0
        AND source IN ('vscode','cli','appServer') AND agent_path IS NULL AND attached_thread_parent_id IS NULL
        """
    private func openAIItems(_ ctx: Context) throws -> [Destination] {
        let a = ctx.account
        let local = (try? database("state").rows("SELECT id,thread_source,recency_at " + visible,
                                                 [a.account,a.user])) ?? []
        var index = [String:CatalogDB.Row]()
        for record in local { if let id = record["id"] { index[id] = record } }
        let db = try CatalogDB(codex.appendingPathComponent("sqlite/codex.db"))
        let cloudHost = "chatgpt:" + a.account + ":" + a.user
        let list = try db.rows("""
            SELECT thread_id, display_title, source_recency_at, source_kind, cwd, thread_source, project_id, host_id
            FROM local_thread_catalog WHERE missing_candidate=0 AND
            (host_id='local' OR (host_id=? AND source_kind='chatgpt')) ORDER BY source_recency_at DESC
            """,[cloudHost])
        var seen = Set<String>()
        return list.compactMap { record in
            guard let id = record["thread_id"], validUUID(id),
                  let title = record["display_title"], !title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
            else { return nil }
            let isCloud = record["source_kind"] == "chatgpt"
            guard (isCloud ? record["host_id"] == cloudHost : index[id] != nil),
                  seen.insert(id).inserted else { return nil }
            let assignment = ctx.assignments[id] as? [String:Any]
            let projectID = assignment?["projectId"] as? String ?? record["project_id"] ?? ""
            let project = (ctx.projects[projectID] as? [String:Any])?["name"] as? String ?? ""
            let folder = ((record["cwd"] ?? "") as NSString).lastPathComponent
            let stamp = max(Int64(record["source_recency_at"] ?? "") ?? 0,
                            Int64(index[id]?["recency_at"] ?? "") ?? 0)
            return Destination(id:id, title:title, provider:isCloud ? .chatGPT : .codex,
                               project:project, folder:folder, time:stamp,
                               automatic:record["thread_source"] == "automation" || index[id]?["thread_source"] == "automation")
        }
    }
    private func localText(_ id: String, _ account: Account) -> String {
        let query = "SELECT substr(preview,1,3000) AS preview " + visible + " AND id=?"
        guard let row = try? database("state").rows(query,[account.account,account.user,id]).first else { return "" }
        let history = """
            SELECT item_json FROM thread_items WHERE thread_id=? AND item_type='userMessage'
            ORDER BY rollout_ordinal DESC LIMIT 1
            """
        var text = ""
        if let body = try? database("thread_history").rows(history,[id]).first?["item_json"],
           let content = try? JSONSerialization.jsonObject(with:Data(body.utf8)) as? [String:Any],
           let parts = content["content"] as? [[String:Any]] {
            text = parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator:" ")
        }
        if text.isEmpty { text = row["preview"] ?? "" }
        if let marker = text.range(of:"## My request:") { text = String(text[marker.upperBound...]) }
        guard !text.contains("# Files mentioned by the user:"), !text.contains("<environment_context>") else { return "" }
        return text
    }

    private func activeClaude() -> String? {
        guard let config = json(claude.appendingPathComponent("config.json")),
              config["isLoggedIn"] as? Bool != false, config["isSignedIn"] as? Bool != false,
              config["isLoggedOut"] as? Bool != true,
              let account = config["lastKnownAccountUuid"] as? String, validUUID(account),
              let org = config["lastActiveOrgUuid"] as? String, validUUID(org) else { return nil }
        return account + "/" + org
    }
    private func directory(_ owner: String) -> URL? {
        var path = claude.appendingPathComponent("claude-code-sessions")
        guard isFile(path,.typeDirectory) else { return nil }
        for part in owner.split(separator:"/") {
            path.appendPathComponent(String(part))
            guard isFile(path,.typeDirectory) else { return nil }
        }
        return path
    }
    private func claudeSession(_ id: String, _ directory: URL) -> [String:Any]? {
        guard id.hasPrefix("local_"), validUUID(String(id.dropFirst(6))),
              let metadata = json(directory.appendingPathComponent(id+".json")), metadata["sessionId"] as? String == id,
              metadata["isArchived"] as? Bool != true, metadata["transcriptUnavailable"] as? Bool != true,
              metadata["sshConfig"] == nil || metadata["sshConfig"] is NSNull || metadata["sshConfig"] as? Bool == false
        else { return nil }
        return metadata
    }
    private func claudeItems(_ owner: String) -> [Destination] {
        guard let path = directory(owner), let names = try? FileManager.default.contentsOfDirectory(atPath:path.path)
        else { return [] }
        return names.filter { $0.hasSuffix(".json") }.compactMap { name in
            autoreleasepool { () -> Destination? in
                let id = String(name.dropLast(5))
                guard let s = claudeSession(id,path) else { return nil }
                let title = (s["title"] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
                let cwd = s["originCwd"] as? String ?? s["cwd"] as? String ?? ""
                let folder = (cwd as NSString).lastPathComponent
                let stamp = (s["lastActivityAt"] as? NSNumber ?? s["createdAt"] as? NSNumber)?.int64Value ?? 0
                return Destination(id:id,title:title.isEmpty ? "未命名会话" : String(title.prefix(600)),
                                   provider:.claude,project:folder,folder:folder,time:stamp/1000)
            }
        }
    }
    // Called only when a user explicitly requests a preview. Don't read assistant,
    // tool or sidechain text into the UI. Limit each transcript lookup to its tail.
    private func claudeText(_ session: [String:Any]) -> String {
        guard let sid = session["cliSessionId"] as? String, validUUID(sid) else { return "" }
        let base = home.appendingPathComponent(".claude/projects")
        guard isFile(base,.typeDirectory),
              let dirs = try? FileManager.default.contentsOfDirectory(at:base, includingPropertiesForKeys:nil)
        else { return "" }
        var files = dirs.filter { isFile($0,.typeDirectory) }.map { $0.appendingPathComponent(sid+".jsonl") }.filter { isFile($0) }
        if files.count > 1 {
            let names = ["originCwd","cwd"].compactMap { session[$0] as? String }.map {
                $0.replacingOccurrences(of:"[^a-zA-Z0-9]", with:"-", options:.regularExpression)
            }
            files = files.filter { names.contains($0.deletingLastPathComponent().lastPathComponent) }
        }
        guard files.count == 1, let handle = try? FileHandle(forReadingFrom:files[0]) else { return "" }
        defer { try? handle.close() }
        let limit = 4*1024*1024
        guard let end = try? handle.seekToEnd() else { return "" }
        let offset = end > limit ? end - UInt64(limit) : 0
        guard (try? handle.seek(toOffset:offset)) != nil,
              let data = try? handle.read(upToCount:limit) else { return "" }
        for line in data.split(separator:10,omittingEmptySubsequences:false).dropFirst(offset > 0 ? 1 : 0).reversed() {
            guard let e = (try? JSONSerialization.jsonObject(with:Data(line))) as? [String:Any],
                  e["sessionId"] as? String == sid, e["isSidechain"] as? Bool != true,
                  e["isMeta"] as? Bool != true, e["isCompactSummary"] as? Bool != true else { continue }
            var text = ""
            if e["type"] as? String == "last-prompt" { text = e["lastPrompt"] as? String ?? "" }
            else if e["type"] as? String == "user", let m = e["message"] as? [String:Any], m["role"] as? String == "user" {
                if let body = m["content"] as? String { text = body }
                else if let parts = m["content"] as? [[String:Any]],
                        !parts.contains(where: { $0["type"] as? String == "tool_result" }) {
                    text = parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator:" ")
                }
            }
            text = text.trimmingCharacters(in:.whitespacesAndNewlines)
            if !text.isEmpty && !text.hasPrefix("<") { return text }
        }
        return ""
    }

    func load() -> (items:[[String:Any]], config:[String:Any]) {
        var byID = [String:Destination]()
        var openAIAccount: Account?
        var claudeOwner: String?
        var records = [Destination]()
        var current = ""
        if let ctx = try? context(withProjects:true), let rows = try? openAIItems(ctx),
           (try? context().account) == ctx.account {
            records.append(contentsOf:rows)
            openAIAccount = ctx.account
            current = ctx.current
            byID["new"] = Destination(id:"new",title:"新对话",provider:.codex)
        }
        if let owner = activeClaude() {
            let rows = claudeItems(owner)
            if activeClaude() == owner {
                records.append(contentsOf:rows)
                claudeOwner = owner
                byID["new-claude"] = Destination(id:"new-claude",title:"新建 Claude Code",provider:.claude)
            }
        }
        for row in records { byID[row.id] = row }
        if let selected = lock.withLock({ preferredClaude }), byID[selected]?.provider == .claude { current = selected }
        if byID[current] == nil { current = "" }
        records.sort { $0.time == $1.time ? $0.id < $1.id : $0.time > $1.time }
        let items = records.map { $0.item(current:current) }
        lock.withLock { published = Snapshot(byID:byID,openAIAccount:openAIAccount,claudeOwner:claudeOwner) }
        return (items,["codex":openAIAccount != nil, "claude":claudeOwner != nil, "current":current])
    }

    func preview(_ id: String) -> String {
        let index = snapshot
        guard let row = index.byID[id], id != "new", id != "new-claude" else { return "" }
        let raw: String
        switch row.provider {
        case .chatGPT: return ""
        case .codex:
            guard let account = index.openAIAccount, (try? context().account) == account else { return "" }
            raw = localText(id,account)
            guard (try? context().account) == account else { return "" }
        case .claude:
            guard let owner = index.claudeOwner, activeClaude() == owner, let dir = directory(owner),
                  let session = claudeSession(id,dir) else { return "" }
            raw = claudeText(session)
            guard activeClaude() == owner else { return "" }
        }
        let text = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        return String(text.prefix(560)) + (text.count > 560 ? "…" : "")
    }

    func bundleID(_ id: String) -> String? { snapshot.byID[id]?.provider.bundle }

    private func allowed(_ row: Destination, in index: Snapshot) -> Bool {
        if row.provider == .claude {
            guard let owner = index.claudeOwner, activeClaude() == owner else { return false }
            if row.id == "new-claude" { return true }
            guard let dir = directory(owner) else { return false }
            return claudeSession(row.id,dir) != nil
        }
        guard let account = index.openAIAccount, (try? context().account) == account else { return false }
        if row.id == "new" { return true }
        if row.provider == .codex {
            let sql = "SELECT id " + visible + " AND id=? LIMIT 1"
            return (try? database("state").rows(sql,[account.account,account.user,row.id]).first) != nil
        }
        let sql = """
            SELECT thread_id FROM local_thread_catalog WHERE host_id=? AND source_kind='chatgpt'
            AND missing_candidate=0 AND thread_id=? LIMIT 1
            """
        let host = "chatgpt:" + account.account + ":" + account.user
        let file = codex.appendingPathComponent("sqlite/codex.db")
        return (try? CatalogDB(file).rows(sql,[host,row.id]).first) != nil
    }

    /// Only the user's selection can call this. A successful dispatch does not
    /// imply a correct destination. The caller must check matches before pasting.
    func open(_ id: String) -> Bool {
        let index = snapshot
        guard let row = index.byID[id], allowed(row,in:index),
              let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier:row.provider.bundle)
        else { return false }
        let address: String
        switch row.provider {
        case .codex: address = "codex://threads/" + row.id
        case .chatGPT: address = "https://chatgpt.com/c/" + row.id
        case .claude: address = row.id == "new-claude" ? "claude://code/new" : "claude://claude.ai/epitaxy/" + row.id
        }
        guard let url = URL(string:address) else { return false }
        let options = NSWorkspace.OpenConfiguration()
        options.activates = true
        options.promptsUserIfNeeded = false
        NSWorkspace.shared.open([url],withApplicationAt:app,configuration:options,completionHandler:nil)
        return true
    }

    // The application window's generic title alone cannot identify an Electron
    // conversation. Only inspect the front window's web-area title or Claude URL.
    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element,name as CFString,&value) == .success else { return nil }
        return value
    }
    private static func frontWebArea(_ pid: pid_t) -> AXUIElement? {
        guard AXIsProcessTrusted(), NSRunningApplication(processIdentifier:pid)?.isActive == true else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.05)
        guard let win = attribute(app,kAXFocusedWindowAttribute), CFGetTypeID(win) == AXUIElementGetTypeID(),
              let main = attribute(app,kAXMainWindowAttribute), CFEqual(win,main) else { return nil }
        var budget = 70
        let deadline = ProcessInfo.processInfo.systemUptime + 0.16
        func find(_ element: AXUIElement, depth: Int) -> AXUIElement? {
            guard depth < 20, budget > 0, ProcessInfo.processInfo.systemUptime < deadline else { return nil }
            budget -= 1
            AXUIElementSetMessagingTimeout(element,0.05)
            guard let role = attribute(element,kAXRoleAttribute) as? String else { return nil }
            if role == "AXWebArea" { return element }
            guard ["AXWindow","AXGroup","AXScrollArea","AXSplitGroup"].contains(role),
                  let children = attribute(element,kAXChildrenAttribute) as? [AXUIElement] else { return nil }
            for child in children.prefix(max(budget,0)) {
                if let result = find(child,depth:depth+1) { return result }
            }
            return nil
        }
        return find(win as! AXUIElement,depth:0)
    }
    private static func claudeRoute(_ area: AXUIElement) -> String? {
        let value = attribute(area,"AXURL")
        let url = value as? URL ?? (value as? String).flatMap(URL.init(string:))
        guard let url, url.scheme == "https", url.host == "claude.ai", url.port == nil,
              url.user == nil, url.password == nil else { return nil }
        if url.path == "/epitaxy" || url.path == "/epitaxy/" { return "new-claude" }
        let parts = url.path.split(separator:"/")
        guard parts.count == 2, parts[0] == "epitaxy", parts[1].hasPrefix("local_") else { return nil }
        return String(parts[1])
    }
    // Optional hint recorded before the editor takes focus. Never used to
    // authorize a route or a paste, only to highlight a row already in scope.
    func preferClaudeWindow(pid: pid_t) {
        var id: String?
        if NSRunningApplication(processIdentifier:pid)?.bundleIdentifier == Provider.claude.bundle,
           let area = Self.frontWebArea(pid) {
            id = Self.claudeRoute(area)
        }
        lock.withLock { preferredClaude = id }
    }

    func matches(_ id: String, windowTitle: String, pid: pid_t) -> Bool {
        let index = snapshot
        guard let row = index.byID[id], let app = NSRunningApplication(processIdentifier:pid),
              app.bundleIdentifier == row.provider.bundle, app.isActive,
              let area = Self.frontWebArea(pid) else { return false }
        if row.provider == .claude {
            guard let owner = index.claudeOwner, activeClaude() == owner,
                  Self.claudeRoute(area) == row.id else { return false }
            if row.id == "new-claude" { return true }
            guard let dir = directory(owner) else { return false }
            return isFile(dir.appendingPathComponent(row.id+".json"))
        }
        guard let account = index.openAIAccount, let ctx = try? context(), ctx.account == account,
              ctx.current == row.id, let title = Self.attribute(area,kAXTitleAttribute) as? String
        else { return false }
        return row.id == "new" ? ["ChatGPT","Codex","New chat","新聊天","新对话"].contains(title) : title == row.title
    }
}
