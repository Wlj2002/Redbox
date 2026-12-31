-- Local WebKit panel. No network, disk cache or injected titles in the HTML.
local P={}
local function thumb(image)
    local z=image:size()
    local width,height=204,132
    local scale=math.min(width/z.w,height/z.h)
    local canvas=hs.canvas.new({x=0,y=0,w=math.max(1,math.floor(z.w*scale)),h=math.max(1,math.floor(z.h*scale))})
    canvas:replaceElements({type="image",image=image,imageScaling="shrinkToFit"})
    local out=canvas:imageFromCanvas():encodeAsURLString(true,"PNG")
    canvas:delete()
    return out
end
local function quote(x)
    return (hs.json.encode(x):gsub("\226\128\168","\\u2028"):gsub("\226\128\169","\\u2029"))
end

function P.open(options)
    local data=options.data
    local f=options.frame
    local w=math.min(1200,f.w-40)
    local h=math.min(630,math.max(450,f.h*0.72),f.h-36)
    local rect={x=math.floor(f.x+(f.w-w)/2),y=math.floor(f.y+(f.h-h)*0.32),w=w,h=h}
    local handle={}
    local port=hs.webview.usercontent.new("redbox")
    local view=hs.webview.new(rect,{privateBrowsing=true,javaScriptCanOpenWindowsAutomatically=false},port)
    handle.view=view
    handle.port=port
    local function close(action,choice)
        if handle.closed then return end
        handle.closed=true
        if handle.timeout then handle.timeout:stop() end
        if handle.startup then handle.startup:stop() end
        if handle.focusTimer then handle.focusTimer:stop() end
        port:setCallback(nil)
        view:windowCallback(nil)
        view:hide()
        handle.dispose=hs.timer.doAfter(0.025,function()
            view:delete()
            handle.view=nil
            handle.port=nil
            if action then action(choice) end
        end)
    end
    handle.dismiss=function() close() end
    local function handleMessage(msg)
        if handle.closed then return end
        local body=msg.body or msg
        local action=body.type
        if action=="ready" and not handle.ready then
            handle.ready=true
            local items=#data.items>0 and quote(data.items) or "[]"
            local image=thumb(options.image)
            local config=quote({claude=data.claudeOwner~=nil,codex=data.byId.new~=nil,current=data.current or ""})
            view:evaluateJavaScript("startPicker("..items..","..quote({image}).."[0],"..config..")",function(_,err)
                if handle.closed then return end
                if err and err.code~=0 then close(options.onError,hs.inspect(err));return end
                handle.initialized=true
                if not options.passive then
                    view:show()
                    local win=view:hswindow()
                    if win then win:focus() end
                    view:evaluateJavaScript("document.getElementById('q').focus()")
                end
                if options.onReady then options.onReady(view) end
            end)
        elseif action=="back" then close(options.onBack)
        elseif action=="choose" and handle.initialized and data.byId[body.id] then
            close(options.onChoose,data.byId[body.id])
        elseif action=="preview" and handle.initialized and data.byId[body.id] then
            local function reply(value)
                if handle.closed then return end
                local pair=quote({body.id,value or ""})
                view:evaluateJavaScript("showSnippet(..."..pair..")")
            end
            local ok,value=pcall(options.preview,data.byId[body.id],reply,data.claudeOwner)
            if not ok then reply("") elseif value~=nil then reply(value) end
        end
    end
    port:setCallback(function(msg)
        local ok,err=pcall(handleMessage,msg)
        if not ok then close(options.onError,tostring(err)) end
    end)
    view:windowStyle({"borderless"}):transparent(true):shadow(true)
        :allowTextEntry(true):allowNewWindows(false):closeOnEscape(false)
        :level(hs.canvas.windowLevels.overlay+1):behavior(hs.canvas.windowBehaviors.fullScreenAuxiliary + hs.canvas.windowBehaviors.moveToActiveSpace)
    view:windowCallback(function(event,_,focused)
        if handle.closed then return end
        if event=="closing" then
            handle.closed=true
            if handle.timeout then handle.timeout:stop() end
            port:setCallback(nil)
            options.onCancel()
        elseif event=="focusChange" and not options.passive then
            if handle.focusTimer then handle.focusTimer:stop(); handle.focusTimer=nil end
            if focused then handle.hadFocus=true
            elseif handle.hadFocus then
                handle.focusTimer=hs.timer.doAfter(0.24,function() close(options.onCancel) end)
            end
        end
    end)
    handle.timeout=hs.timer.doAfter(150,function() close(options.onCancel) end)
    handle.startup=hs.timer.doAfter(5,function()
        if not handle.initialized and not handle.closed then close(options.onError,"timeout") end
    end)
    view:html(options.html)
    return handle
end
return P
