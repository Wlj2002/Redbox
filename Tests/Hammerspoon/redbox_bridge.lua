-- The only real endpoint here is a private, short-lived hs.ipc port. The Lua
-- environment below uses an isolated module table, editor, display and _G.
-- No user window, image, hotkey state or live gaze bridge is accessed.
local base = assert(_cli.args[1]:match("^(.*)/Tests/Hammerspoon/redbox_bridge%.lua$"))
local script = base.."/Resources/redbox_bridge.lua"
local display = tonumber(_cli.args[3])
local globals, module = {}, {hotkey = true}
local sent, loaded, removed, waiting = 0, 0, 0, 0
local actualDisplay = display
local view = {}
function view:frame() return {x=30, y=65, w=1200, h=630} end
function view:evaluateJavaScript(code, callback)
    if callback then
        assert(code:match("redbox%-eye%-layer"))
        loaded = loaded+1
        callback(true, {code=0})
    elseif code:find("?.close()",1,true) then
        removed = removed+1
    elseif code:find("?.waiting()",1,true) then
        waiting = waiting+1
    else
        local values = hs.json.decode(assert(code:match("(%[.*%])")))
        assert(math.abs(values[1]-370/1200)<1e-6 and math.abs(values[2]-155/630)<1e-6)
        assert(values[3]==62 and values[4]==true)
        sent = sent+1
    end
end
local screen = {id=function() return actualDisplay end, fullFrame=function()
    return {x=0,y=0,w=1512,h=982}
end}
local editor={initialized=true,view=view}
local active={editor=editor}
local step=0
local function localPort(name,handler)
    return hs.ipc.localPort(name,function(port,id,msg)
        if id==4 then return handler(port,id,msg) end
        step=step+1
        if step==1 then
            assert(id==1 and (not msg or #msg==0))
        elseif step==2 then
            module.active=active
            editor.hidden=true
        elseif step==3 then
            editor.hidden=false; editor.initialized=false
        elseif step==4 then
            editor.initialized=true; actualDisplay=display+1
        elseif step==5 then
            actualDisplay=display
        elseif step==6 then
            assert(id==2)
        elseif step==7 then
            assert(id==3)
        elseif step==8 then
            active.choosing=true
        elseif step==9 then
            active.choosing=false; active.panel={}
        elseif step==10 then
            active.panel=nil
        elseif step==11 then
            editor.hidden=true
        elseif step>=12 then
            module.active=nil
        end
        local result=handler(port,id,msg)
        if step<6 then assert(sent==0) end
        if step>=6 then assert(sent==1) end
        if step>=12 then assert(loaded==2 and removed==2 and waiting==1) end
        return result
    end)
end
local env=setmetatable({
  _G=globals,
  _cli={args={script,_cli.args[2],_cli.args[3]}},
  package={loaded={chatgpt_redbox=module}},
  hs={ipc={localPort=localPort},timer=hs.timer,json=hs.json,screen={allScreens=function()return {screen}end}},
},{__index=_G})
assert(loadfile(script,"t",env))()
