-- Claude Code desktop. Use only the signed-in account and active organization.
local C={bundle="com.anthropic.claudefordesktop",provider="Claude Code",new="new-claude"}
local home=os.getenv("HOME")
local base=home.."/Library/Application Support/Claude/"
local pattern=("^"..("x"):rep(8).."%-xxxx%-xxxx%-xxxx%-"..("x"):rep(12).."$"):gsub("x","%%x")
local function uuid(v) return type(v)=="string" and v:match(pattern) end
local function validId(id) return type(id)=="string" and id:sub(1,6)=="local_" and uuid(id:sub(7)) end
local function read(path)
    local f=io.open(path,"rb")
    if not f then return nil end
    local buf=f:read("*a");f:close()
    return buf
end
local function settings()
    local s=read(base.."config.json")
    if not s then return nil end
    local a=s:match('"lastKnownAccountUuid"%s*:%s*"([%x%-]+)"')
    local o=s:match('"lastActiveOrgUuid"%s*:%s*"([%x%-]+)"')
    if uuid(a) and uuid(o) then return a.."/"..o end
end
local function dir(owner) return base.."claude-code-sessions/"..owner.."/" end
-- Hammerspoon handles input on the main thread. Parse the large desktop files off it.
local script=hs.configdir.."/redbox_claude_index.py"
local snapshot,job,previewJob,deadline,waiting
local function finishScan(result)
    if deadline then deadline:stop();deadline=nil end
    job=nil
    snapshot=result
    local cb=waiting;waiting=nil
    if cb then cb() end
end
function C.prefetch()
    if job then return end
    local owner=settings()
    if not owner then snapshot=nil;return end
    local task
    task=hs.task.new("/usr/bin/python3",function(code,stdout)
        if job~=task then return end
        local ok,data=pcall(hs.json.decode,stdout or "")
        if code==0 and owner==settings() and ok and data and type(data.items)=="table" then
            finishScan({owner=owner,items=data.items})
        else finishScan(nil) end
    end,{"-I","-B",script,"list"})
    job=task
    if not task or not task:start() then finishScan(nil);return end
    deadline=hs.timer.doAfter(2.6,function()
        if job==task then task:terminate();finishScan(nil) end
    end)
end
function C.whenReady(cb)
    if job then waiting=cb else cb() end
end
function C.stop()
    waiting=nil
    if job then job:terminate();job=nil end
    if deadline then deadline:stop();deadline=nil end
    if previewJob then previewJob:terminate();previewJob=nil end
    snapshot=nil
end

local function webID(area)
    if not area or area.AXRole~="AXWebArea" then return nil end
    local value=area.AXURL
    local u=type(value)=="table" and value.url or value
    if type(u)~="string" then return nil end
    local path=u:match("^https://claude%.ai(/[^?#]*)")
    if path=="/epitaxy" or path=="/epitaxy/" then return C.new end
    local id=path and path:match("^/epitaxy/(local_[%x%-]+)/?$")
    if validId(id) then return id end
end

function C.route(win)
    if not win then return end
    local count=0
    local function walk(n,depth)
        if not n or depth>19 or count>65 then return end
        count=count+1
        local role=n.AXRole
        if role=="AXWebArea" then return webID(n) end
        if role~="AXWindow" and role~="AXGroup" and role~="AXScrollArea" and role~="AXSplitGroup" then return end
        for _,child in ipairs(n.AXChildren or {}) do
            local id=walk(child,depth+1)
            if id then return id end
        end
    end
    return walk(hs.axuielement.windowElement(win),0)
end

function C.list()
    local owner=settings()
    if not owner then return {},nil end
    local rows={}
    local app=hs.application.get(C.bundle)
    local current=app and app:isFrontmost() and C.route(app:mainWindow()) or nil
    if snapshot and snapshot.owner==owner then
        for _,r in ipairs(snapshot.items) do
            if validId(r.id) and type(r.title)=="string" then
                rows[#rows+1]={id=r.id,title=r.title,project=r.project or "",folder=r.project or "",
                    provider=C.provider,auto=false,time=r.time,current=(current==r.id)}
            end
        end
    end
    return rows,owner,current
end

local function allowed(row,owner)
    if not owner or settings()~=owner or not row or row.provider~=C.provider then return false end
    if row.id==C.new then return true end
    if not validId(row.id) or not snapshot or snapshot.owner~=owner then return false end
    for _,r in ipairs(snapshot.items) do
        if r.id==row.id then return hs.fs.symlinkAttributes(dir(owner)..r.id..".json","mode")=="file" end
    end
    return false
end
function C.open(row,owner)
    if not allowed(row,owner) then return false end
    local url=row.id==C.new and "claude://code/new" or ("claude://claude.ai/epitaxy/"..row.id)
    return hs.urlevent.openURLWithBundle(url,C.bundle)
end
function C.matches(row,owner,win)
    return allowed(row,owner) and C.route(win)==row.id
end

local function has(n,token)
    for _,s in ipairs(n.AXDOMClassList or {}) do if s==token then return true end end
    return false
end
function C.isComposer(n,row)
    if not n or n.AXRole~="AXTextArea" or not has(n,"tiptap") or not has(n,"ProseMirror") then return false end
    local prompt,primary=false,false
    for _=1,35 do
        n=n.AXParent
        if not n then return false end
        if n.AXRole=="AXWebArea" then return prompt and primary and webID(n)==row.id end
        if has(n,"epitaxy-prompt") then prompt=true end
        if has(n,"dframe-pane-primary") then primary=true end
    end
    return false
end

function C.preview(row,owner,reply)
    if not allowed(row,owner) or row.id==C.new then return "" end
    if previewJob then previewJob:terminate();previewJob=nil end
    local task
    task=hs.task.new("/usr/bin/python3",function(code,stdout)
        if previewJob~=task then return end
        previewJob=nil
        local ok,data=pcall(hs.json.decode,stdout or "")
        if code==0 and owner==settings() and ok and data and type(data.text)=="string" then reply(data.text)
        else reply("") end
    end,{"-I","-B",script,"preview",row.id})
    previewJob=task
    if not task or not task:start() then previewJob=nil;return "" end
end
return C
