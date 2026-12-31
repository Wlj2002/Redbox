-- The editor is a private, offline WKWebView. Pixels stay in memory until the
-- user explicitly saves, copies, pins or chooses a conversation.
local E={}
local function read(path)
    local file=assert(io.open(path,"rb"))
    local result=file:read("*a")
    file:close()
    return result
end
local function json(value)
    return hs.json.encode(value):gsub("\226\128\168","\\u2028"):gsub("\226\128\169","\\u2029")
end
function E.load(root)
    local html=read(root.."/redbox_editor.html")
    for _,name in ipairs({"render","edges","editor"}) do
        local src=read(root.."/redbox_"..name..".js")
        html=html:gsub("<!%-%- "..name.." %-%->",function() return "<script>\n"..src.."\n</script>" end)
    end
    E.html=html
    E.helper=root.."/redbox_vision"
    return E
end

-- Only query geometry in the captured application. Ignore windows that
-- moved since the snapshot, siblings and popovers belonging to other windows.
local function hit(options,p)
    local f=options.frame
    if not options.window or not options.origin or type(p.x)~="number" or type(p.y)~="number"
        or p.x<0 or p.x>1 or p.y<0 or p.y>1 then return {} end
    local win=hs.axuielement.windowElement(options.window)
    win:setTimeout(0.04)
    local r=win.AXFrame
    if not r or math.abs(r.x-f.x)+math.abs(r.y-f.y)+math.abs(r.w-f.w)+math.abs(r.h-f.h)>4 then return {} end
    local app=hs.axuielement.applicationElement(options.origin)
    app:setTimeout(0.045)
    local x,y=f.x+p.x*f.w,f.y+p.y*f.h
    local node=app:elementAtPosition(x,y)
    if not node then return {} end
    node:setTimeout(0.04)
    if node.AXWindow~=win then return {} end
    local rows={}
    local start=hs.timer.absoluteTime()
    for _=1,12 do
        if not node or node==win or hs.timer.absoluteTime()-start>45000000 then break end
        node:setTimeout(0.035)
        local a=node.AXFrame
        if a and a.w>=6 and a.h>=5 and a.x<=x and a.y<=y and a.x+a.w>=x and a.y+a.h>=y
            and a.w<=f.w+2 and a.h<=f.h+2 then
            rows[#rows+1]={(a.x-f.x)/f.w,(a.y-f.y)/f.h,a.w/f.w,a.h/f.h,"ax"}
        end
        node=node.AXParent
    end
    return rows
end
local function kill(handle,k)
    local job=handle[k]
    handle[k]=nil
    if job then pcall(function() job:terminate() end) end
    local kTimer=k.."Timer"
    if handle[kTimer] then handle[kTimer]:stop();handle[kTimer]=nil end
end
local function run(handle,key,source,cb)
    kill(handle,key)
    local task
    local function done(value)
        if handle.closed or handle[key]~=task then return end
        handle[key]=nil
        if handle[key.."Timer"] then handle[key.."Timer"]:stop();handle[key.."Timer"]=nil end
        cb(value)
    end
    task=hs.task.new(E.helper,function(code,stdout)
        local ok,data=pcall(hs.json.decode,stdout or "")
        if code==0 and ok and type(data)=="table" then done(data) else done(nil) end
    end,key=="ocr" and {"--ocr"} or {})
    handle[key]=task
    if not task or not task:setInput(source):start() then done(nil);return end
    handle[key.."Timer"]=hs.timer.doAfter(10,function()
        if handle[key]==task then kill(handle,key);if not handle.closed then cb(nil) end end
    end)
end
local function png(uri)
    return type(uri)=="string" and uri:sub(1,22)=="data:image/png;base64,"
end
function E.open(o)
    local handle={hidden=true}
    local port=hs.webview.usercontent.new("annotation")
    local view=hs.webview.new(o.screen,{privateBrowsing=true,javaScriptCanOpenWindowsAutomatically=false},port)
    handle.view=view;handle.port=port
    local function evaluate(script)
        if not handle.closed then view:evaluateJavaScript(script) end
    end
    local function cancelTimer(k)
        if handle[k] then handle[k]:stop();handle[k]=nil end
    end
    function handle.hide()
        handle.hidden=true
        if handle.tap then handle.tap:stop() end
        handle.ctrl=false
        cancelTimer("idle");cancelTimer("focus")
        view:hide()
    end
    function handle.close()
        if handle.closed then return end
        handle.closed=true
        kill(handle,"ocr");kill(handle,"vision")
        cancelTimer("startup")
        if handle.loading then handle.loading:stop();handle.loading=nil end
        if handle.cover then handle.cover:delete();handle.cover=nil end
        port:setCallback(nil);view:windowCallback(nil)
        handle.hide()
        handle.dispose=hs.timer.doAfter(0.04,function()
            view:delete();handle.view=nil;handle.port=nil;handle.tap=nil;handle.dispose=nil
        end)
    end
    local function idle()
        cancelTimer("idle")
        handle.idle=hs.timer.doAfter(600,function() if not handle.closed then o.cancel() end end)
    end
    function handle.show()
        if handle.closed then return end
        handle.hidden=false
        if handle.loading then handle.loading:stop();handle.loading=nil end
        if handle.cover then handle.cover:delete();handle.cover=nil end
        idle()
        view:show()
        if not o.passive then
            local win=view:hswindow()
            if win then win:focus() end
            if handle.tap then handle.tap:start() end
        end
        evaluate("resumeEditor()")
    end
    local function errorOut(why)
        if not handle.closed then handle.close();o.error(why) end
    end
    function handle.notify(s)
        evaluate("notice("..json({s}).."[0])")
    end
    local function detect()
        if handle.vision or handle.detected then return end
        local ok=pcall(run,handle,"vision",handle.source,function(result)
            handle.detected=true
            if result and result.boxes then evaluate("detected("..json(result.boxes)..")")
            else evaluate("detected([])") end
        end)
        if not ok then evaluate("detected([])") end
    end
    local function receive(msg)
        if handle.closed then return end
        local b=msg.body or msg
        local a=b.type
        if a=="ready" and not handle.source then
            -- hs.window:snapshot() on this host already returns a pixel-sized
            -- NSImage. Encoding with scale=false adds a second Retina pass.
            handle.source=assert(o.image:encodeAsURLString(true,"PNG"))
            if handle.source:find("\n",1,true) then handle.source=handle.source:gsub("%s+","") end
            assert(png(handle.source),"png")
            local f,s=o.frame,o.screen
            local params=json({x=f.x-s.x,y=f.y-s.y,w=f.w,h=f.h,auto=o.auto~=false,numbered=o.numbered~=false})
            view:evaluateJavaScript("startEditor("..params..",'"..handle.source.."')",function(_,err)
                if err and err.code~=0 then errorOut("加载截图失败") end
            end)
        elseif a=="loaded" and not handle.initialized then
            handle.initialized=true
            cancelTimer("startup")
            handle.show()
            if o.auto~=false then detect() end
            if o.ready then o.ready(view,handle) end
        elseif a=="failure" then errorOut("无法显示截图")
        elseif not handle.initialized or handle.hidden then return
        elseif a=="cancel" then o.cancel()
        elseif a=="hit" and type(b.seq)=="number" then
            local ok,rows=pcall(hit,o,b)
            evaluate("axReply("..tostring(b.seq)..","..(ok and #rows>0 and json(rows) or "[]")..")")
        elseif a=="detect" then detect()
        elseif a=="active" then idle()
        elseif a=="export" and png(b.uri) then
            local action=b.action
            if action=="ocr" then
                local function finish(result)
                    local value=result and result.text or ""
                    local message="未识别到文字"
                    if not result then message="本地识别暂不可用"
                    elseif #value>0 then
                        if o.ocr(value) then message="已复制识别文字" else message="复制失败" end
                    end
                    evaluate("ocrDone("..json({message}).."[0])")
                end
                if not pcall(run,handle,"ocr",b.uri,finish) then finish(nil) end
            elseif action=="choose" or action=="save" or action=="pin" or action=="copy" then
                local image=hs.image.imageFromURL(b.uri)
                if image then o.export(action,image,b.uri) else evaluate("resumeEditor();notice('图片生成失败')") end
            end
        end
    end
    port:setCallback(function(msg)
        local ok=pcall(receive,msg)
        if not ok then errorOut("标注处理失败，已停止") end
    end)
    view:windowStyle({"borderless"}):transparent(true):shadow(false):allowNewWindows(false)
        :allowTextEntry(not o.passive):closeOnEscape(false)
        :level(o.passive and hs.canvas.windowLevels.desktop or hs.canvas.windowLevels.overlay)
        :behavior(hs.canvas.windowBehaviors.fullScreenAuxiliary + hs.canvas.windowBehaviors.moveToActiveSpace)
    if not o.passive then
        local types=hs.eventtap.event.types
        -- Freeze the source immediately. Avoid forwarding a quick Return
        -- or first click to the window underneath while WebKit is loading.
        local f=o.frame
        handle.cover=hs.canvas.new(f):level(hs.canvas.windowLevels.overlay)
            :behavior({"fullScreenAuxiliary","moveToActiveSpace"}):clickActivating(false)
        handle.cover:replaceElements({type="image",image=o.image,imageScaling="scaleToFit"},
            {type="rectangle",action="fill",fillColor={white=0,alpha=.07}})
        handle.cover:show()
        handle.loading=hs.eventtap.new({types.keyDown,types.keyUp,types.leftMouseDown,types.rightMouseDown},function(e)
            if handle.closed or handle.initialized then return false end
            if e:getType()==types.keyDown and e:getKeyCode()==53 then o.cancel();return true end
            if e:getType()==types.leftMouseDown or e:getType()==types.rightMouseDown then
                local p=e:location()
                return p.x>=f.x and p.x<=f.x+f.w and p.y>=f.y and p.y<=f.y+f.h
            end
            if e:getFlags().cmd and e:getKeyCode()==48 then o.cancel();return false end
            return e:getKeyCode()==36 or e:getKeyCode()==76
        end):start()
        handle.tap=hs.eventtap.new({types.flagsChanged,types.keyDown,types.leftMouseDown,types.rightMouseDown},function(e)
            if handle.hidden or handle.closed then return false end
            if e:getType()==types.flagsChanged and (e:getKeyCode()==59 or e:getKeyCode()==62) then
                local flags=e:getFlags()
                if flags.ctrl then handle.ctrl=not (flags.alt or flags.shift or flags.cmd)
                elseif handle.ctrl then handle.ctrl=false;evaluate("controlReleased()") end
            else handle.ctrl=false end
            return false
        end)
        view:windowCallback(function(event,_,focus)
            if handle.closed or handle.hidden then return end
            if event=="closing" then o.cancel()
            elseif event=="focusChange" then
                cancelTimer("focus")
                if focus then handle.hadFocus=true
                elseif handle.hadFocus then
                    handle.focus=hs.timer.doAfter(0.4,function()
                        if not handle.closed and not handle.hidden then o.cancel() end
                    end)
                end
            end
        end)
    end
    handle.startup=hs.timer.doAfter(8,function()
        if not handle.initialized then errorOut("标注启动超时") end
    end)
    view:html(E.html)
    return handle
end
return E
