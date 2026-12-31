-- Read the desktop app's own catalog. No token, transcript scan or second app server.
local T = {}
local C=require("redbox_claude")
T.claude=C
local home = os.getenv("HOME").."/.codex/"
local dbglobal = home..".codex-global-state.sqlite"
local dbcatalog = home.."sqlite/codex.db"
local function versioned(stem)
    local best=0
    for f in hs.fs.dir(home) do
        local v=tonumber(f:match("^"..stem.."_(%d+)%.sqlite$"))
        if v and v>best then best=v end
    end
    return home..stem.."_"..best..".sqlite"
end
local state,history=versioned("state"),versioned("thread_history")
local pattern = "^"..("x"):rep(8).."%-xxxx%-xxxx%-xxxx%-"..("x"):rep(12).."$"
pattern=pattern:gsub("x","%%x")
local function uuid(s) return type(s)=="string" and s:match(pattern) end

local function withDB(path, fn)
    local db=assert(hs.sqlite3.open(path,hs.sqlite3.OPEN_READONLY))
    db:busy_timeout(65)
    local function rows(sql, ...)
        local st=assert(db:prepare(sql))
        if select("#",...)>0 then st:bind_values(...) end
        local list={}
        local ok,err=pcall(function() for row in st:nrows() do list[#list+1]=row end end)
        st:finalize()
        if not ok then error(err) end
        return list
    end
    local ok,value=pcall(fn,rows)
    db:close()
    if not ok then error(value) end
    return value
end
local function setting(rows,scope,key)
    local row=rows("SELECT value FROM settings WHERE scope=? AND key=?",scope,key)[1]
    if row then return hs.json.decode(row.value) end
end
local function info(rows,wantList)
    local owner=assert(setting(rows,"global","electron-renderer-content-owner"))
    local scope="electron-owner-atoms:"..owner
    local value=setting(rows,scope,"desktop-last-route-v1")
    local r=type(value)=="table" and value.route or value
    r=type(r)=="string" and r:match("^[^?#]+") or ""
    local id=r:match("^/local/([%x%-]+)$") or r:match("^/c/([%x%-]+)$") or r:match("^/g/[^/]+/c/([%x%-]+)$")
    local result={owner=owner,route=r,id=uuid(id),new=(value==nil or r=="/" or r=="/new")}
    if wantList then
        for k in pairs(setting(rows,scope,"settings-workspace-owner-v1") or {}) do
            local v=hs.json.decode(k)
            if type(v)=="table" and v[3]=="local" then
                assert(not result.account,"ambiguous local account")
                result.account,result.user=v[1],v[2]
            end
        end
        assert(result.account and result.user,"no local account")
        result.projects=setting(rows,"global","local-projects") or {}
        result.assign=setting(rows,"global","thread-project-assignments") or {}
    end
    return result
end
function T.route()
    local ok,r=pcall(withDB,dbglobal,info)
    if ok then return r end
end

local function pinyin(items)
    -- Batch through the local Foundation transliterator. No user data is executed.
    local labels={}
    for i,row in ipairs(items) do labels[i]=(row.title.." "..row.project):gsub("|"," ") end
    local encoded=hs.json.encode({table.concat(labels,"|")})
    local ok,translated=hs.osascript.javascript(
        'ObjC.import("Foundation");var labels='..encoded..';ObjC.unwrap($(labels[0]).stringByApplyingTransformReverse($.NSStringTransformMandarinToLatin,false))')
    if not ok or type(translated)~="string" then return end
    local i=1
    for s in (translated.."|"):gmatch("(.-)|") do
        if items[i] then items[i].py=s end
        i=i+1
    end
end
local function openAI()
    local ctx=withDB(dbglobal,function(rows) return info(rows,true) end)
    local ids=withDB(state,function(rows)
        local result={}
        for _,r in ipairs(rows([[
          SELECT id,thread_source AS source,recency_at AS stamp, name FROM threads
           WHERE creator_account_id=? AND creator_user_id=? AND archived=0
             AND source IN ('vscode','cli','appServer') AND agent_path IS NULL
             AND attached_thread_parent_id IS NULL
        ]],ctx.account,ctx.user)) do result[r.id]=r end
        return result
    end)
    local cloud="chatgpt:"..ctx.account..":"..ctx.user
    local rows=withDB(dbcatalog,function(sql)
        return sql([[
          SELECT thread_id AS id,display_title AS title,source_recency_at AS stamp,
                 source_kind AS kind,cwd,thread_source AS source,project_id AS project
            FROM local_thread_catalog
           WHERE missing_candidate=0 AND
             (host_id='local' OR (host_id=? AND source_kind='chatgpt'))
           ORDER BY source_recency_at DESC
        ]],cloud)
    end)
    local items,byId={},{}
    for _,r in ipairs(rows) do
        local localrow=ids[r.id]
        local isCloud=r.kind=="chatgpt"
        if uuid(r.id) and not byId[r.id] and (localrow or isCloud) and r.title:match("%S") then
            local assignment=ctx.assign[r.id]
            local project=ctx.projects[(assignment and assignment.projectId) or r.project or ""]
            local folder=(r.cwd or ""):match("/([^/]+)/?$") or ""
            local row={id=r.id,title=r.title,project=project and project.name or "",
                provider=isCloud and "ChatGPT" or "Codex",
                auto=(r.source=="automation" or (localrow and localrow.source=="automation")) or false,
                time=math.max(r.stamp or 0,localrow and localrow.stamp or 0),
                folder=folder,current=(ctx.id==r.id)}
            items[#items+1]=row
            byId[r.id]=row
        end
    end
    local new={id="new",title="新对话",project="",provider="Codex",current=ctx.new}
    byId.new=new
    return {items=items,byId=byId,owner=ctx.owner,current=ctx.id or (ctx.new and "new" or "")}
end

function T.list()
    local ok,data=pcall(openAI)
    if not ok then data={items={},byId={},current=""} end
    local found,rows,owner,current=pcall(C.list)
    if found and owner then
        data.claudeOwner=owner
        if current then
            for _,r in ipairs(data.items) do r.current=false end
            data.current=current
        end
        for _,r in ipairs(rows) do
            data.items[#data.items+1]=r
            data.byId[r.id]=r
        end
        data.byId[C.new]={provider=C.provider,id=C.new,title="新建 Claude Code",project="",current=current==C.new}
    end
    assert(ok or data.claudeOwner,"No local catalogs")
    table.sort(data.items,function(a,b) return a.time>b.time end)
    pcall(pinyin,data.items)
    return data
end

function T.preview(row,reply,owner)
    if row.provider==C.provider then return C.preview(row,owner,reply) end
    if not uuid(row.id) or row.provider~="Codex" then return "" end
    local message
    local ok,line=pcall(withDB,history,function(sql)
        return sql([[SELECT item_json AS body FROM thread_items
          WHERE thread_id=? AND item_type='userMessage' ORDER BY rollout_ordinal DESC LIMIT 1]],row.id)[1]
    end)
    if ok and line then
        local parts={}
        for _,entry in ipairs(hs.json.decode(line.body).content or {}) do
            if entry.type=="text" and type(entry.text)=="string" then parts[#parts+1]=entry.text end
        end
        message=table.concat(parts," ")
    end
    if not message or message=="" then
        local rowData=withDB(state,function(sql)
            return sql("SELECT substr(preview,1,3000) AS preview FROM threads WHERE id=? AND archived=0",row.id)[1]
        end)
        message=rowData and rowData.preview or ""
    end
    message=message:match("## My request:%s*(.+)") or message
    if message:find("# Files mentioned by the user:",1,true) or message:find("<environment_context>",1,true) then return "" end
    local cutoff=utf8.offset(message,561)
    return cutoff and (message:sub(1,cutoff-1).."…") or message
end

function T.matches(row, owner, route, title)
    if not route or route.owner~=owner then return false end
    if row.id=="new" then return route.new and (title=="ChatGPT" or title=="Codex" or title=="New chat" or title=="新聊天" or title=="新对话") end
    return row.id==route.id and row.title==title
end
function T.open(row,owner)
    if row.provider==C.provider then return C.open(row,owner) end
    local r=T.route()
    if not r or r.owner~=owner then return false end
    if row.id~="new" and not uuid(row.id) then return false end
    if r.id==row.id then
        local app=hs.application.get("com.openai.codex")
        if app and app:mainWindow() then
            app:activate()
            app:mainWindow():focus()
            return true
        end
    end
    local prefix=row.provider=="ChatGPT" and "https://chatgpt.com/c/" or "codex://threads/"
    return hs.urlevent.openURLWithBundle(prefix..row.id,"com.openai.codex")
end
return T
