-- ChatGPT / Codex / Claude Code 红框截图。加载后调用 start() 注册热键。stop() 完全解除。
-- 只在用户确认时复制图片。不会模拟回车，也不会替换 ChatGPT 的应用快照。
local M = {}
local threads=require("redbox_threads")
local picker=require("redbox_picker")
local template=assert(io.open(hs.configdir.."/redbox_picker.html","r"))
local html=template:read("*a")
template:close()
-- Karabiner 只在按住两侧 Option 再敲空格时发出此内部组合。
local relayMods,relayKey={"ctrl","shift"},"f18"
local bundle = "com.openai.codex"
local et = hs.eventtap.event.types
local function tip(text) hs.alert.show(text, 1.8) end

local editor = dofile(hs.configdir.."/redbox_editor.lua").load(hs.configdir)
local function enabled(name) return hs.settings.get("redbox."..name)~=false end
local function toggle(name) hs.settings.set("redbox."..name,not enabled(name)) end
local function isComposer(n,choice)
    if choice and choice.provider=="Claude Code" then return threads.claude.isComposer(n,choice) end
    if not n or n.AXRole~="AXTextArea" then return false end
    local parent=n.AXParent
    return table.concat(n.AXDOMClassList or {}," "):find("ProseMirror",1,true)~=nil
        and parent~=nil and table.concat(parent.AXDOMClassList or {}," "):find("ComposerLayoutBody",1,true)~=nil
end

local function composer(app,win,choice)
    local ax=hs.axuielement.applicationElement(app)
    local current=ax.AXFocusedUIElement
    if isComposer(current,choice) and current.AXWindow==hs.axuielement.windowElement(win) then return current end
    -- ChatGPT 的输入区在控件树尾部。仅请求角色、类名与层级，不读取消息。
    local count=0
    local function visit(n, depth)
        if depth>46 or count>=450 then return end
        count=count+1
        local role=n.AXRole
        if role=="AXTextArea" then
            if isComposer(n,choice) then return n end
            return
        end
        if role~="AXWindow" and role~="AXGroup" and role~="AXScrollArea"
            and role~="AXWebArea" and role~="AXSplitGroup" then return end
        local children=n.AXChildren or {}
        for i=#children,1,-1 do
            if count>=450 then break end
            local node=visit(children[i],depth+1)
            if node then return node end
        end
    end
    return visit(hs.axuielement.windowElement(win),0)
end

local function clearPending()
    if M.pending then M.pending:stop(); M.pending=nil end
end

local function later(delay, fn)
    clearPending()
    M.pending=hs.timer.doAfter(delay,function()
        M.pending=nil
        if not pcall(fn) then M.cancel();tip("操作中断，未自动发送") end
    end)
end

-- Main web area title is distinct from the static macOS window title.
local function webTitle(win)
    local n=hs.axuielement.windowElement(win)
    for _=1,15 do
        if not n then return nil end
        if n.AXRole=="AXWebArea" then return n.AXTitle end
        n=(n.AXChildren or {})[1]
    end
end

local function attach(image,choice,owner)
    local code=choice.provider=="Claude Code"
    local destination=code and threads.claude.bundle or bundle
    local pb=hs.pasteboard
    if not pb.writeObjects(image) then tip("图片复制失败"); return end
    local version=pb.changeCount()
    local function fallback() tip("没能确认目标输入框。截图已复制，请核对对话后按 ⌘V") end
    if not threads.open(choice,owner) then fallback();return end
    local function unchanged()
        if version==pb.changeCount() then return true end
        tip("剪贴板已变化，已停止自动粘贴")
        return false
    end
    local function ready(app,win)
        if not app or not win or not app:isFrontmost() or app:bundleID()~=destination then return false end
        local w=hs.window.focusedWindow()
        local main=app:mainWindow()
        if not w or not main or main:id()~=win:id() or w:id()~=win:id() or
           not win:isStandard() or win:frame().w<340 then return false end
        if code then return threads.claude.matches(choice,owner,win) end
        return threads.matches(choice,owner,threads.route(),webTitle(win))
    end
    local stable, stableWindow, accessibilityChecked=0,nil,false
    local function attempt(n)
        if not unchanged() then return end
        local app=hs.application.get(destination)
        if app and code and not accessibilityChecked then
            accessibilityChecked=true
            pcall(function()
                local ax=hs.axuielement.applicationElement(app)
                if not ax.AXEnhancedUserInterface then ax:setAttributeValue("AXManualAccessibility",true) end
            end)
        end
        local win=app and app:mainWindow()
        if ready(app,win) then
            if win:id()~=stableWindow then stable=0;stableWindow=win:id() end
            stable=stable+1
        else
            if stable>=2 then fallback();return end
            stable=0
        end
        if stable>=2 then
            local field=composer(app,win,choice)
            if field and ready(app,win) then
                if not field.AXFocused then field:setAttributeValue("AXFocused",true) end
                later(0.10,function()
                    if not unchanged() then return end
                    local target=hs.axuielement.applicationElement(app).AXFocusedUIElement
                    local flags=hs.eventtap.checkKeyboardModifiers()
                    if not target or target~=field or not isComposer(target,choice) or not target.AXFocused
                        or flags.cmd or flags.alt or flags.ctrl or flags.shift or not ready(app,win) then
                        fallback();return
                    end
                    hs.eventtap.keyStroke({"cmd"},"v",10000,app)
                end)
                return
            end
        end
        if n>0 then later(0.125,function() attempt(n-1) end) else fallback() end
    end
    later(0.14,function() attempt(code and 72 or 38) end)
end

function M.cancel()
    local s=M.active
    M.active=nil
    if not s then return end
    if s.guard then s.guard:stop();s.guard=nil end
    if s.panel then s.panel.dismiss();s.panel=nil end
    if s.editor then s.editor.close();s.editor=nil end
end

local function resume(s)
    if M.active~=s then return end
    if s.guard then s.guard:stop();s.guard=nil end
    s.panel=nil
    s.choosing=false
    s.editor.show()
end

local function finish(s,image)
    if M.active~=s or s.choosing then return end
    s.choosing=true
    s.guard=hs.eventtap.new({et.keyDown,et.keyUp},function(e)
        local code=e:getKeyCode()
        return code==36 or code==76
    end):start()
    s.editor.hide()
    local function present()
        if M.active~=s then return end
        local function failed()
            if M.active~=s then return end
            M.cancel()
            if hs.pasteboard.writeObjects(image) then tip("无法加载对话列表，截图已复制，可手动粘贴")
            else tip("无法加载对话列表或复制截图") end
        end
        local ok,data=pcall(threads.list)
        if not ok then failed();return end
        -- A focused editor can become frontmost. Preserve the actual Claude
        -- window's current row, but only when returned by this account's index.
        if s.claude and data.byId[s.claude] and data.byId[s.claude].provider=="Claude Code" then
            data.current=s.claude
            for _,row in ipairs(data.items) do row.current=row.id==s.claude end
            if data.byId[threads.claude.new] then data.byId[threads.claude.new].current=s.claude==threads.claude.new end
        end
        local made,panel=pcall(picker.open,{
            frame=s.screen,image=image,data=data,html=html,preview=threads.preview,
            onReady=function()
                if s.guard then s.guard:stop();s.guard=nil end
            end,
            onBack=function() if M.active==s then resume(s) end end,
            onError=failed,
            onCancel=function() if M.active==s then M.cancel() end end,
            onChoose=function(choice)
                if M.active~=s then return end
                M.cancel()
                local owner=choice.provider=="Claude Code" and data.claudeOwner or data.owner
                later(0.045,function() attach(image,choice,owner) end)
            end
        })
        if not made then failed();return end
        s.panel=panel
    end
    local function deferred()
        if M.active==s then later(0.025,present) end
    end
    if threads.claude then threads.claude.whenReady(deferred) else deferred() end
end

local function savePNG(uri)
    local dir=os.getenv("HOME").."/Downloads/"
    local name=os.date("红框截图 %Y-%m-%d %H.%M.%S ")..hs.host.uuid():sub(1,6)..".png"
    local raw=hs.base64.decode(uri:sub(23))
    if not raw or #raw<24 then return false end
    local f=io.open(dir..name,"wb")
    if not f then return false end
    local ok=f:write(raw)
    return f:close() and ok
end

local pins={}
local function removePin(c)
    local p=pins[c]
    if not p then return end
    if p.move then p.move:stop() end
    pins[c]=nil
    c:mouseCallback(nil);c:delete()
end
local function clearPins()
    while next(pins) do removePin(next(pins)) end
end
local function pin(img,f)
    local sz=img:size()
    local ratio=math.min(.75,f.w*.45/sz.w,f.h*.55/sz.h)
    local w,h=math.max(1,sz.w*ratio),math.max(1,sz.h*ratio)
    local c=hs.canvas.new({x=f.x+(f.w-w)*.5,y=f.y+(f.h-h)*.5,w=w,h=h})
       :level(hs.canvas.windowLevels.floating):behavior({"canJoinAllSpaces","fullScreenAuxiliary"}):clickActivating(false)
    local p={last=0};pins[c]=p
    c:replaceElements({type="image",image=img,imageScaling="scaleToFit",trackMouseDown=true,trackMouseUp=true})
    c:mouseCallback(function(_,message,_,x,y)
        if p.move then p.move:stop();p.move=nil end
        if message~="mouseDown" then return end
        local now=hs.timer.absoluteTime()/1e9
        if now-p.last<.36 then removePin(c);return end
        p.last=now
        p.move=hs.timer.doEvery(1/60,function()
            if not hs.mouse.getButtons().left then p.move:stop();p.move=nil;return end
            local m=hs.mouse.absolutePosition()
            c:topLeft({x=m.x-x,y=m.y-y})
        end)
    end)
    c:show()
end

local function makeMenu()
    local menu=assert(hs.menubar.new())
    M.menu=menu
    local c=hs.canvas.new({x=0,y=0,w=20,h=18})
    local parts={{type="rectangle",action="stroke",strokeWidth=1.5,roundedRectRadii={xRadius=2,yRadius=2},
        strokeColor={white=0},frame={x=1.8,y=2.6,w=16.4,h=12.8}}}
    for _,x in ipairs({1.8,18.2}) do
        for _,y in ipairs({2.6,15.4}) do
            parts[#parts+1]={type="rectangle",action="fill",fillColor={white=0},
                frame={x=x-1.7,y=y-1.7,w=3.4,h=3.4},roundedRectRadii={xRadius=.7,yRadius=.7}}
        end
    end
    c:replaceElements(parts)
    menu:setIcon(c:imageFromCanvas(),true)
    c:delete()
    menu:setTooltip("红框截图 · 左右 Option + 空格")
    menu:setMenu(function()
        return {
          {title=M.active and "取消截图" or "标注当前窗口　⌥⌥ 空格",fn=function()
              if M.active then M.cancel()
              elseif not M.pending then later(.16,M.capture) end
          end},
          {title="-"},
          {title="默认自动识别",checked=enabled("auto"),fn=function() toggle("auto") end},
          {title="多框自动编号",checked=enabled("numbered"),fn=function() toggle("numbered") end},
          {title="关闭所有贴图",disabled=next(pins)==nil,fn=clearPins},
          {title="-"},
          {title="单击识别框，滚轮切换层级",disabled=true},
          {title="拖动画框，按住 ⌥ 暂停吸附",disabled=true},
          {title="按住 ⇧ 在框内画新框",disabled=true},
          {title="↩ 或 ⌃ 选择对话",disabled=true}
        }
    end)
end

local function begin()
    if M.active then M.cancel();return end
    if M.pending then return end
    if not hs.screenRecordingState(false) or not hs.accessibilityState(false) then
        tip("请给 Hammerspoon 开启录屏和辅助功能权限");return
    end
    if hs.eventtap.isSecureInputEnabled() then tip("安全输入已开启，暂时不能标注");return end
    local w=hs.window.focusedWindow()
    if not w or not w:isStandard() then tip("请先选中要截图的窗口");return end
    local frame=w:frame()
    local image=w:snapshot()
    if not image or frame.w<40 or frame.h<40 then tip("无法截取这个窗口");return end
    local s={frame=frame,origin=w:application(),screen=w:screen():frame()}
    M.active=s
    if threads.claude then
        pcall(threads.claude.prefetch)
        if s.origin and s.origin:bundleID()==threads.claude.bundle then
            local ok,id=pcall(threads.claude.route,w)
            if ok then s.claude=id end
        end
    end
    s.editor=editor.open({
        frame=frame,window=w,origin=s.origin,screen=s.screen,image=image,
        auto=enabled("auto"),numbered=enabled("numbered"),
        cancel=function() if M.active==s then M.cancel() end end,
        error=function(why) if M.active==s then M.cancel();tip(why) end end,
        ocr=function(text) return M.active==s and hs.pasteboard.setContents(text) end,
        export=function(action,img,uri)
            if M.active~=s or s.choosing then return end
            if action=="choose" then finish(s,img)
            elseif action=="copy" then
                if hs.pasteboard.writeObjects(img) then M.cancel();tip("截图已复制")
                else s.editor.show();s.editor.notify("复制失败") end
            elseif action=="save" then
                if savePNG(uri) then M.cancel();tip("截图已保存到下载文件夹")
                else s.editor.show();s.editor.notify("保存失败，请检查下载文件夹权限") end
            elseif action=="pin" then
                pin(img,s.screen);M.cancel();tip("已钉住 · 拖动移动，双击关闭")
            end
        end
    })
end

function M.capture()
    local ok,err=pcall(begin)
    if not ok then M.cancel();tip("红框截图启动失败");return nil,err end
    return true
end

function M.stop()
    if threads.claude then threads.claude.stop() end
    clearPending()
    M.cancel()
    clearPins()
    if M.menu then M.menu:delete();M.menu=nil end
    if M.hotkey then M.hotkey:delete();M.hotkey=nil end
end

function M.start()
    if M.hotkey then return M end
    if not hs.hotkey.assignable(relayMods,relayKey) then return nil,"⌃⇧F18 已被占用" end
    M.hotkey=hs.hotkey.bind(relayMods,relayKey,M.capture)
    if not M.hotkey then return nil,"⌃⇧F18 注册失败" end
    local ok=pcall(makeMenu)
    if not ok or not M.menu then M.stop();return nil,"无法加载截图菜单" end
    return M
end

return M
