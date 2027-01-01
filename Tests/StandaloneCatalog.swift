// Isolated catalog tests. No personal data, real app launches, clipboard,
// accessibility prompts, camera access or network calls.
import Foundation
import SQLite3
import Darwin

@main enum StandaloneCatalogTests {
    private enum FixtureError: Error { case sqlite }
    private static func database(_ file: URL, _ sql: String) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(file.path, &db) == SQLITE_OK, sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK else {
            throw FixtureError.sqlite
        }
    }

    static func main() throws {
        let fm = FileManager.default
        // /var is a symlink to /private/var on macOS. SQLite's NOFOLLOW
        // checks every path component, and Foundation can shorten it back
        // to /var even after resolvingSymlinksInPath(). Canonicalize only
        // the trusted fixture parent, keeping the catalog's checks intact.
        guard let base = realpath(fm.temporaryDirectory.path, nil) else { throw FixtureError.sqlite }
        defer { free(base) }
        let home = URL(fileURLWithPath:String(cString:base),isDirectory:true)
            .appendingPathComponent("redbox-catalog-" + UUID().uuidString)
        let directory: (String) throws -> URL = { name in
            let url = home.appendingPathComponent(name)
            try fm.createDirectory(at:url,withIntermediateDirectories:true)
            return url
        }
        func json(_ value: Any) throws -> String {
            String(decoding:try JSONSerialization.data(withJSONObject:value,options:.fragmentsAllowed),as:UTF8.self)
        }
        func write(_ file: URL, _ value: Any) throws {
            try JSONSerialization.data(withJSONObject:value).write(to:file)
        }
        let catalog = ConversationCatalog(home:home)
        precondition(catalog.load().items.isEmpty)
        precondition(!fm.fileExists(atPath:home.path), "Load created files")
        precondition(catalog.bundleID("new") == nil && !catalog.open("new"))
        let codex = try directory(".codex")
        defer { try? fm.removeItem(at:home) }
        let db = codex.appendingPathComponent(".codex-global-state.sqlite")
        let threads = try directory(".codex/sqlite").appendingPathComponent("codex.db")
        let state = codex.appendingPathComponent("state_11.sqlite")
        let history = codex.appendingPathComponent("thread_history_7.sqlite")
        let local = UUID().uuidString, cloud = UUID().uuidString, foreign = UUID().uuidString
        let archived = UUID().uuidString, child = UUID().uuidString, orphan = UUID().uuidString
        let key = try json(["account","user","local"])
        let alternate = try json(["another","user","local"])
        let owner = try json([key:true])
        let projects = try json(["example":["name":"文档项目"]])
        let assignments = try json([local:["projectId":"example"]])
        let route = try json(["route":"/local/" + local + "?trace"])
        try database(db,"""
        CREATE TABLE settings(scope TEXT,key TEXT,value TEXT);
        INSERT INTO settings VALUES
        ('global','electron-renderer-content-owner','"test-owner"'),
        ('electron-owner-atoms:test-owner','desktop-last-route-v1','\(route)'),
        ('electron-owner-atoms:test-owner','settings-workspace-owner-v1','\(owner)'),
        ('global','local-projects','\(projects)'),
        ('global','thread-project-assignments','\(assignments)');
        """)
        try database(codex.appendingPathComponent("state_9.sqlite"),"CREATE TABLE obsolete(id TEXT)")
        try database(state,"""
        CREATE TABLE threads(id TEXT,creator_account_id TEXT,creator_user_id TEXT,archived INT,
          source TEXT,thread_source TEXT,agent_path TEXT,attached_thread_parent_id TEXT,recency_at INT,preview TEXT);
        INSERT INTO threads VALUES
        ('\(local)','account','user',0,'cli','automation',NULL,NULL,605,'fallback'),
        ('\(foreign)','else','user',0,'cli','cli',NULL,NULL,900,'hidden'),
        ('\(archived)','account','user',1,'appServer','cli',NULL,NULL,311,'hidden'),
        ('\(child)','account','user',0,'vscode','cli','child',NULL,444,'hidden');
        """)
        try database(threads,"""
        CREATE TABLE local_thread_catalog(thread_id TEXT,display_title TEXT,source_recency_at INT,
         source_kind TEXT,cwd TEXT,thread_source TEXT,project_id TEXT,host_id TEXT,missing_candidate INT);
        INSERT INTO local_thread_catalog VALUES
        ('\(local)','红框测试',10,'codex','/example/local','cli','none','local',0),
        ('\(local)','Duplicate',9,'codex','/example/local','cli','none','local',0),
        ('\(foreign)','Foreign',20,'codex','','cli','none','local',0),
        ('\(archived)','Archived',21,'codex','','cli','none','local',0),
        ('\(child)','Child',24,'codex','','cli','none','local',0),
        ('\(cloud)','Cloud',30,'chatgpt','','app','none','chatgpt:account:user',0),
        ('\(orphan)','Other owner',31,'chatgpt','','app','none','chatgpt:else:user',0);
        """)
        let message = try json(["content":[["type":"text","text":"# Files mentioned by the user: image.png\n## My request: hello"]]])
        try database(history,"""
        CREATE TABLE thread_items(thread_id TEXT,item_type TEXT,rollout_ordinal INT,item_json TEXT);
        INSERT INTO thread_items VALUES
        ('\(local)','userMessage',4,'\(message)'),
        ('\(local)','agentMessage',5,'{}');
        """)
        let openAI = catalog.load()
        precondition(openAI.items.count == 2)
        precondition(openAI.config["codex"] as? Bool == true && openAI.config["claude"] as? Bool == false)
        let first = openAI.items[0]
        precondition(first["title"] as? String == "红框测试" && first["current"] as? Bool == true)
        precondition(first["project"] as? String == "文档项目" && first["folder"] as? String == "local")
        precondition(first["auto"] as? Bool == true && first["time"] as? Int64 == 605)
        precondition((first["py"] as? String)?.contains(" ") == true)
        precondition(catalog.bundleID("new") == "com.openai.codex")
        precondition(catalog.bundleID(foreign) == nil && !catalog.open(archived))
        precondition(catalog.preview(local) == "hello" && catalog.preview(cloud).isEmpty)
        precondition(catalog.preview(child).isEmpty && !catalog.matches(local,windowTitle:"红框测试",pid:-1))
        try database(history,"DELETE FROM thread_items")
        precondition(catalog.preview(local) == "fallback")
        let ambiguous = try json([key:true,alternate:true])
        try database(db,"UPDATE settings SET value='\(ambiguous)' WHERE key='settings-workspace-owner-v1'")
        precondition(catalog.preview(local).isEmpty && !catalog.open(local))
        precondition(catalog.load().items.isEmpty && catalog.bundleID("new") == nil)
        try database(db,"UPDATE settings SET value='\(owner)' WHERE key='settings-workspace-owner-v1'")

        let root = try directory("Library/Application Support/Claude")
        let config = root.appendingPathComponent("config.json")
        let account = UUID().uuidString, org = UUID().uuidString, sid = UUID().uuidString
        let settings = ["lastKnownAccountUuid":account,"lastActiveOrgUuid":org]
        try write(config,settings)
        let sessions = try directory("Library/Application Support/Claude/claude-code-sessions/\(account)/\(org)")
        let id = "local_" + UUID().uuidString
        let visible: [String:Any] = ["sessionId":id,"cliSessionId":sid,"cwd":"/example/project",
                                     "title":"A draft","lastActivityAt":777_000]
        let desktopFile = sessions.appendingPathComponent(id+".json")
        try write(desktopFile,visible)
        for flag in ["isArchived","sshConfig","transcriptUnavailable"] {
            let other = "local_" + UUID().uuidString
            try write(sessions.appendingPathComponent(other+".json"),["sessionId":other, flag:true])
        }
        let linked = "local_" + UUID().uuidString
        let outside = home.appendingPathComponent("skip.json")
        try write(outside,["sessionId":linked])
        try fm.createSymbolicLink(at:sessions.appendingPathComponent(linked+".json"),withDestinationURL:outside)
        let project = try directory(".claude/projects/-example-project")
        let transcript = project.appendingPathComponent(sid+".jsonl")
        let entries: [[String:Any]] = [
            ["sessionId":sid,"type":"user","message":["role":"user","content":[["type":"text","text":"question"]]]],
            ["sessionId":sid,"type":"user","message":["role":"user","content":[["type":"text","text":"no"],["type":"tool_result"]]]],
            ["sessionId":sid,"type":"last-prompt","isSidechain":true,"lastPrompt":"hidden"],
            ["sessionId":UUID().uuidString,"type":"last-prompt","lastPrompt":"foreign"],
            ["sessionId":sid,"type":"assistant","message":["role":"assistant","content":"hidden"]]
        ]
        try entries.map { try json($0) }.joined(separator:"\n").write(to:transcript,atomically:true,encoding:.utf8)
        let all = catalog.load()
        precondition(all.items.count == 3 && all.config["claude"] as? Bool == true)
        precondition(all.items.first?["provider"] as? String == "Claude Code")
        precondition(catalog.bundleID("new-claude") == "com.anthropic.claudefordesktop")
        precondition(catalog.preview(id) == "question" && catalog.bundleID(linked) == nil)
        precondition(JSONSerialization.isValidJSONObject(all.items) && JSONSerialization.isValidJSONObject(all.config))
        DispatchQueue.concurrentPerform(iterations:24) { index in
            switch index % 4 {
            case 0: precondition(catalog.load().items.count == 3)
            case 1: precondition(catalog.bundleID(id) == "com.anthropic.claudefordesktop")
            case 2: precondition(catalog.preview(local) == "fallback")
            default: precondition(catalog.preview(id) == "question")
            }
        }
        try write(config,["lastKnownAccountUuid":account,"lastActiveOrgUuid":UUID().uuidString])
        precondition(catalog.preview(id).isEmpty && !catalog.open(id))
        try write(config,settings)
        try write(desktopFile,["sessionId":id,"isArchived":true])
        precondition(catalog.preview(id).isEmpty && !catalog.open(id))
        try database(state,"UPDATE threads SET archived=1")
        precondition(catalog.preview(local).isEmpty && !catalog.open(local))
        precondition(catalog.load().items.count == 1)
        precondition(!catalog.open("../../nonexistent"))
        print("PASS standalone catalog, concurrent snapshots, account, route, preview, archive and symlink guards")
    }
}
