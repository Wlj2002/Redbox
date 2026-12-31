-- Installed only for this process via the user's existing Hammerspoon CLI.
-- No file writes, hotkeys, camera access, broadcast channel or network socket.
local name = assert(_cli.args[2])
local display = assert(tonumber(_cli.args[3]))
assert(name:match("^redbox%.gaze%.[a-fA-F0-9%-]+$") and #name==48)
local path = assert(_cli.args[1]:match("^(.*)/[^/]+$"))
local file = assert(io.open(path.."/redbox_gaze.js", "r"))
local source = file:read("*a");file:close()
local module = package.loaded.chatgpt_redbox
assert(module and module.hotkey, "Redbox needs to be running")
if _G.__redboxGazeBridge then _G.__redboxGazeBridge.close() end
local bridge = {seen=hs.timer.absoluteTime()}
local function detach()
    local old=bridge.view
    bridge.view=nil
    bridge.ready=false
    if old then pcall(function() old:evaluateJavaScript("window.redboxGaze?.close()") end) end
end
local function close()
    if bridge.closed then return end
    bridge.closed=true
    if bridge.timer then bridge.timer:stop() end
    detach()
    if bridge.port then bridge.port:delete();bridge.port=nil end
    if _G.__redboxGazeBridge==bridge then _G.__redboxGazeBridge=nil end
end
bridge.close=close
local function target()
    local active=module.active
    if not active or active.choosing or active.panel then return nil end
    local e=active.editor
    if not e or e.closed or e.hidden or not e.initialized or not e.view then return nil end
    return e.view
end
local function matches(view)
    local f=view:frame()
    for _,screen in ipairs(hs.screen.allScreens()) do
        if screen:id()==display then
            local screenRect=screen:fullFrame()
            return f.x+f.w/2>=screenRect.x and f.x+f.w/2<screenRect.x+screenRect.w and
                f.y+f.h/2>=screenRect.y and f.y+f.h/2<screenRect.y+screenRect.h
        end
    end
    return false
end
local function answer(_,id,msg)
    if bridge.closed then return "closed" end
    if id==4 then
        bridge.closing=hs.timer.doAfter(0.01,close)
        return "bye"
    end
    if _G.__redboxGazeBridge~=bridge or package.loaded.chatgpt_redbox~=module then return "closed" end
    bridge.seen=hs.timer.absoluteTime()
    local v=target()
    if bridge.view and bridge.view~=v then detach() end
    if not v then
        if module.active then return "busy" end
        return "idle"
    end
    if not bridge.view then
        if not matches(v) then return "other" end
        bridge.view=v
        bridge.ready=false
        v:evaluateJavaScript(source,function(ok,err)
            if bridge.view==v then bridge.ready=ok==true and (not err or err.code==0) end
        end)
    end
    if not bridge.ready then return "busy" end
    if id==2 then
        if type(msg)~="string" or #msg>128 then return "invalid" end
        local x,y,err,steady=msg:match("^([%d%.%-]+) ([%d%.%-]+) ([%d%.]+) ([01])$")
        x,y,err=tonumber(x),tonumber(y),tonumber(err)
        if not x or not y or not err or math.abs(x)>50000 or math.abs(y)>50000 or err>8000 then return "invalid" end
        local rect=v:frame()
        if rect.w<=0 or rect.h<=0 then return "busy" end
        local args={ (x-rect.x)/rect.w, (y-rect.y)/rect.h,err,steady=="1" }
        v:evaluateJavaScript("window.redboxGaze?.update(..."..hs.json.encode(args)..")")
    elseif id==3 then
        v:evaluateJavaScript("window.redboxGaze?.waiting()")
    end
    return "editing"
end
bridge.port=assert(hs.ipc.localPort(name,function(...)
    local ok,res=pcall(answer,...)
    return ok and res or "error"
end))
bridge.timer=hs.timer.doEvery(1,function()
    if hs.timer.absoluteTime()-bridge.seen>4000000000 then close()
    elseif bridge.view and target()~=bridge.view then detach() end
end)
_G.__redboxGazeBridge=bridge
print("redbox-bridge-ready")
