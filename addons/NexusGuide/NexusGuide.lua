-- Build 16042 / Apollo API 16. The optional route preview never moves the character.
require "Window"
require "ChatSystemLib"
require "Apollo"
require "GameLib"
require "Unit"
require "QuestLib"
require "Quest"
require "Episode"

local G, book = NexusGuideLogic, NexusGuideBook
local A = {}
local function call(fn, ...)
    if type(fn) ~= "function" then return end
    local ok,v = pcall(fn,...)
    if ok then return v end
end
local function read(obj, key, ...)
    if type(obj)=="userdata" or type(obj)=="table" then return call(obj[key],obj,...) end
end
local function text(s)
    return (tostring(s or ""):gsub("<[^>]*>", ""):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end
local function short(s,n)
    s = text(s)
    if #s <= n then return s end
    local stop = n-3
    while stop>0 and s:byte(stop+1)>=128 and s:byte(stop+1)<192 do stop=stop-1 end
    return s:sub(1,stop).."..."
end
local function defaults()
    return {skip={}, history={}, x=36, y=194, visible=false, arrow=true, ax=-210, ay=34}
end
A.pref = defaults()

function A:OnSave(level)
    if level ~= GameLib.CodeEnumAddonSaveLevel.Character then return end
    if self.wnd then self.pref.x,self.pref.y = self.wnd:GetAnchorOffsets() end
    if self.compass then self.pref.ax,self.pref.ay=self.compass:GetAnchorOffsets() end
    return self.pref
end
function A:OnRestore(level, data)
    if level ~= GameLib.CodeEnumAddonSaveLevel.Character or type(data)~="table" then return end
    local p = defaults()
    p.visible, p.small = data.visible==true, data.small==true
    p.arrow=data.arrow~=false
    p.ax,p.ay=tonumber(data.ax) or p.ax,tonumber(data.ay) or p.ay
    p.x, p.y = tonumber(data.x) or p.x, tonumber(data.y) or p.y
    if book.byKey[data.pin] then
        p.pin=data.pin
    end
    if book.byQuest[data.focus] then p.focus=data.focus end
    if book.byKey[data.last] then p.last=data.last end
    if type(data.history)=="table" then
        for _,id in ipairs(data.history) do
            if book.byQuest[id] and not p.skip[id] then
                p.skip[id]=true
                p.history[#p.history+1]=id
            end
        end
    end
    self.pref=p
    if self.wnd then self:Layout(true) self:Refresh() end
end

function A:OnLoad()
    for _,name in ipairs({"guide","ng"}) do Apollo.RegisterSlashCommand(name,"OnSlash",self) end
    Apollo.RegisterEventHandler("QuestStateChanged","OnQuest",self)
    Apollo.RegisterEventHandler("QuestObjectiveUpdated","OnDirty",self)
    Apollo.RegisterEventHandler("ChangeWorld","OnWorld",self)
    Apollo.RegisterEventHandler("CharacterCreated","OnWorld",self)
    Apollo.RegisterEventHandler("InterfaceMenuListHasLoaded","OnMenu",self)
    Apollo.RegisterEventHandler("NexusGuide_Route","OnRoute",self)
    Apollo.RegisterEventHandler("NexusGuide_Open","OnSlash",self)
    self:OnMenu()
    self.xml = XmlDoc.CreateFromFile("NexusGuide.xml")
    self.xml:RegisterCallback("OnReady",self)
end
function A:OnMenu()
    call(Event_FireGenericEvent,"InterfaceMenuList_NewAddOn","Nexus Guide",
        {"NexusGuide_Open","","Icon_Windows32_UI_CRB_InterfaceMenu_Map"})
end
-- Sample screen-right at the player so orbiting the camera works even while
-- standing still. Unit facing also works when projection is unavailable.
local function heading(unit,pos)
    if Vector3 and GameLib.WorldLocToScreenPoint and pos.y then
        local function screenX(dx,dz)
            local p=call(GameLib.WorldLocToScreenPoint,Vector3.New(pos.x+dx,pos.y,pos.z+dz))
            return p and p.x
        end
        local e,w,s,n=screenX(.25,0),screenX(-.25,0),screenX(0,.25),screenX(0,-.25)
        if e and w and s and n then
            local x,z=e-w,s-n
            local len=x*x+z*z
            if len>0.001 and len<math.huge then return {x=z,z=-x} end
        end
    end
    return read(unit,"GetFacing")
end

-- A two-tone pointer with a dark edge for contrast against bright terrain.
-- The line pixies are allocated once and only move when the bearing changes.
local function pointer(canvas)
    local lines={}
    local function line(x1,y1,x2,y2,width,color)
        local pixie={loc={nOffsets={0,0,0,0}},bLine=true,fWidth=width,cr=ApolloColor.new(color)}
        lines[#lines+1]={id=canvas:AddPixie(pixie),pixie=pixie,x1=x1,y1=y1,x2=x2,y2=y2}
    end
    -- Fill each facet with parallel strokes, then trim the outline.
    for _,side in ipairs({-1,1}) do
        for x=1,19,2 do
            line(side*x,2*x-23,side*x,7+x/2,3,side<0 and "ffffbe37" or "fffa7809")
        end
    end
    line(0,-21,0,7,2,"ffffe99a")
    line(0,-21,-18,15,2,"ffffde74")
    for _,side in ipairs({-1,1}) do
        line(0,-24,side*21,18,3,"ff351a03")
        line(0,7,side*21,18,3,"ff351a03")
    end
    return lines
end
function A:Point(x,y)
    self.needle:Show(x~=nil,true)
    if not x then return end
    if self.dx and math.abs(x-self.dx)+math.abs(y-self.dy)<0.008 then return end
    self.dx,self.dy=x,y
    for _,l in ipairs(self.lines) do
        local t=l.pixie.loc.nOffsets
        t[1],t[2]=30-y*l.x1-x*l.y1,30+x*l.x1-y*l.y1
        t[3],t[4]=30-y*l.x2-x*l.y2,30+x*l.x2-y*l.y2
        self.needle:UpdatePixie(l.id,l.pixie)
    end
end

-- A route belongs to one target in one world. The private addon handshake
-- advertises support, so standalone installs and older realms stay local.
local actions={enter="Entrance",exit="Exit",pad="Pad",cross="Cross",more="Next",goal=""}
function A:OnRoute(data)
    local pending=self.pending
    if not pending or type(data)~="table" or data.seq~=pending.seq or data.world~=self.world then return end
    self.pending=nil
    if not actions[data.action] or type(data.points)~="table" or #data.points<1 or #data.points>12 then
        self.retryAt=pending.time+6
        return
    end
    local points={}
    for _,p in ipairs(data.points) do
        if type(p)~="table" then return end
        for k=1,3 do
            if type(p[k])~="number" or not (math.abs(p[k])<=100000) then return end
        end
        points[#points+1]={x=p[1],y=p[2],z=p[3]}
    end
    self.route={points=points,at=1,from=pending.from,action=data.action}
end

-- Distance from the current walk segment, including elevation. A portal can
-- leave x and z unchanged while moving to a different floor.
local function offCourse(p,a,b)
    local dx,dy,dz=b.x-a.x,b.y-a.y,b.z-a.z
    local x,y,z=p.x-a.x,p.y-a.y,p.z-a.z
    local t=math.max(0,math.min(1,(x*dx+y*dy+z*dz)/math.max(.01,dx*dx+dy*dy+dz*dz)))
    return (x-t*dx)^2+(y-t*dy)^2+(z-t*dz)^2>36
end

local function reached(pos,p)
    return (pos.x-p.x)^2+(pos.z-p.z)^2<=1.8^2 and math.abs(pos.y-p.y)<2.4
end

local function canRoute()
    local bridge=call(Apollo.GetAddon,"NexusBugReport")
    return bridge and bridge.bGuideRouting
end

function A:Waypoint(pos,now)
    local target=self.target
    if not pos.y or not target.y then return target end
    local r=self.route
    if r then
        local p=r.points[r.at]
        while r.at<#r.points and reached(pos,p) do
            r.from,r.at=p,r.at+1
            p=r.points[r.at]
        end
        local finished=r.at==#r.points and (r.action=="more" or r.action=="cross") and reached(pos,p)
        if not finished and not offCourse(pos,r.from,p) then
            if r.at<#r.points then return p,"Turn" end
            -- A crossing ends with the takeoff and landing. Only prompt
            -- on the uphill leg, after reaching the takeoff.
            if r.action=="cross" and r.at>1 and p.y-r.from.y>2.5
                and (p.x-r.from.x)^2+(p.z-r.from.z)^2<=9^2 then
                return p,"Double jump"
            end
            return p,actions[r.action]
        end
        self.route=nil
    end
    if not now or now<(self.lastQuery or -2)+1.1 or now<(self.retryAt or 0) then return target end
    if self.pending and now-self.pending.time<4 then return target end
    if not canRoute() then return target end
    self.serial=((self.serial or 0)+1)%1000000000
    self.lastQuery=now
    self.pending={seq=self.serial,time=now,from={x=pos.x,y=pos.y,z=pos.z}}
    call(ChatSystemLib.Command,("/s !bugi guide %d %d %.2f %.2f %.2f"):format(
        self.serial,self.world,target.x,target.y,target.z))
    return target
end

-- Seconds to the indicated waypoint at the current pace. Ignore jumps
-- caused by teleports, loading, and long pauses between samples.
function A:Estimate(pos,now,metres)
    if not now then return end
    local prev=self.sample
    local elapsed=prev and now-prev.time
    if not elapsed or elapsed<0 or elapsed>=0.5 then
        self.sample={x=pos.x,z=pos.z,time=now}
        local speed=elapsed and elapsed>=0.5 and elapsed<=2
            and math.sqrt((pos.x-prev.x)^2+(pos.z-prev.z)^2)/elapsed
        self.speed=speed and speed>=1 and speed<=30 and speed or nil
    end
    if self.speed and metres>=5 then return math.ceil(metres/self.speed) end
end

function A:Navigate()
    if not self.target then return end
    local unit=GameLib.GetPlayerUnit()
    local pos=read(unit,"GetPosition")
    if not pos or call(GameLib.GetCurrentWorldId)~=self.world then
        self:StopNavigation()
        self:OnDirty()
        return
    end
    local now=call(GameLib.GetGameTime)
    local waypoint,label=self:Waypoint(pos,now)
    local m,x,y=G.bearing(pos,waypoint,heading(unit,pos))
    self:Point(x,y)
    local eta=self:Estimate(pos,now,m)
    if self.metres~=m or self.label~=label or self.eta~=eta then
        self.metres,self.label,self.eta=m,label,eta
        local prefix=label and label~="" and label.."  " or ""
        self.range:SetText(prefix..m.." m"..(eta and "  ~"..eta.."s" or ""))
    end
end

function A:StopNavigation()
    self.target,self.metres=nil,nil
    self.sample,self.speed,self.lastQuery=nil,nil,nil
    self.pending,self.route,self.retryAt=nil,nil,nil
    self.compass:Show(false,true)
    self.navTimer:Stop()
end

function A:GuideStep(id,state,goals,caption)
    if not self.pref.arrow then return self:StopNavigation() end
    if self.moving then caption="Drag here, then type /guide move to lock." end
    local width=call(Apollo.GetTextWidth,"CRB_InterfaceMedium_B",caption) or 400
    local half=math.min(210,math.ceil(width/2)+12)
    self.caption:SetAnchorOffsets(210-half,86,210+half,width>400 and 132 or 112)
    self.caption:SetText(caption)
    self.compass:Show(true,true)
    self.world=call(GameLib.GetCurrentWorldId)
    local target
    if state==2 or (state==1 and self.index~=nil) then
        -- A surface entrance can stay in GetMapRegions on both sides of
        -- a door. Give the route planner the actual objective or receiver.
        local destinations=book.destinations[id]
        local point=destinations and destinations[state==2 and "turnin" or self.index]
        if point and point.world==self.world and canRoute() then
            target=point
        else
            target=G.destination(read(self.selected,"GetMapRegions"),goals,self.index,self.world,
                read(GameLib.GetPlayerUnit(),"GetPosition"))
        end
    elseif state==nil or state==0 or state==5 then
        local pickup=book.pickups[id]
        if pickup and pickup.world==self.world then target=pickup end
    end
    local old=self.target
    if not old or not target or old.x~=target.x or old.y~=target.y or old.z~=target.z then
        self.pending,self.route,self.retryAt=nil,nil,nil
    end
    self.range:Show(target~=nil,true)
    if target then
        if not self.target then self.navTimer:Start() end
        self.target=target
        self:Navigate()
    else
        self.target=nil
        self.navTimer:Stop()
        self:Point(nil)
    end
end

function A:OnReady()
    self.compass=Apollo.LoadForm(self.xml,"Compass",nil,self)
    self.needle=self.compass:FindChild("Needle")
    self.caption=self.compass:FindChild("Caption")
    self.range=self.compass:FindChild("Range")
    self.lines=pointer(self.needle)
    self.navTimer=ApolloTimer.Create(0.1,true,"Navigate",self)
    self:StopNavigation()
    self.wnd=Apollo.LoadForm(self.xml,"Guide",nil,self)
    self.ui={}
    for _,k in ipairs({"Steps","Routes","Level","Size","Chapter","Step","Fill","Action","Counts","Title","Objective","Hint",
            "Arrow","Explore","Skip","Undo","ListTitle","Auto","Prev","Next","Page"}) do
        self.ui[k]=self.wnd:FindChild(k)
    end
    for i=1,6 do self.ui[i]=self.wnd:FindChild("Row"..i) end
    self:Layout(true)
    self:Refresh()
    -- Coalesce quest bursts. A hidden guide does no journal scans.
    self.timer=ApolloTimer.Create(0.5,true,"Tick",self)
end
function A:Layout(reset)
    if not self.wnd then return end
    local p = self.pref
    local x,y = self.wnd:GetAnchorOffsets()
    if reset then x,y=p.x,p.y end
    local d = call(Apollo.GetDisplaySize) or {}
    local h = p.small and 130 or self.list and 500 or 260
    x = math.max(0,math.min(x,(d.nWidth or 1920)-400))
    y = math.max(0,math.min(y,(d.nHeight or 1080)-h))
    self.wnd:SetAnchorOffsets(x,y,x+400,y+h)
    if reset then
        -- The compass is anchored to the top centre. Keep the entire
        -- caption reachable after changing resolution or UI scale.
        local half=math.floor((d.nWidth or 1920)/2)
        local ax=math.max(-half,math.min(p.ax,half-420))
        local ay=math.max(0,math.min(p.ay,(d.nHeight or 1080)-132))
        self.compass:SetAnchorOffsets(ax,ay,ax+420,ay+132)
    end
    if not p.visible then self.moving=false end
    self.compass:SetStyle("IgnoreMouse",not self.moving)
    self.ui.Size:SetText(p.small and "+" or "-")
    for _,key in ipairs({"Objective","Hint","Divider","Arrow","Routes","Steps","Explore","Skip","Undo"}) do
        self.wnd:FindChild(key):Show(not p.small,true)
    end
    local expanded=not p.small and self.list~=nil
    for _,key in ipairs({"ListLine","ListTitle","Auto","Prev","Page","Next"}) do
        self.wnd:FindChild(key):Show(expanded,true)
    end
    for i=1,6 do self.ui[i]:Show(expanded,true) end
    self.wnd:Show(p.visible,true)
    if not p.visible then self:StopNavigation() end
end
function A:OnDirty() self.dirty=true end
function A:OnWorld()
    if self.compass then self:StopNavigation() end
    self.log,self.recent,self.live=nil,nil,{}
    self:OnDirty()
end
function A:OnQuest(q,state)
    local id=type(q)=="number" and q or read(q,"GetId")
    if id and book.byQuest[id] then
        if state==1 then self.recent=book.byQuest[id] end
        -- Hidden tutorial quests may be absent from the episode list.
        self.live=self.live or {}
        if type(q)~="number" then self.live[id]=q end
    end
    self:OnDirty()
end
function A:Tick()
    if not self.pref.visible then return end
    self.ticks=(self.ticks or 0)+1
    if self.dirty or self.ticks>=10 then self:Refresh()
    elseif self.player then self:Level() end
end
function A:Level()
    local n,base,xp=call(GetXpToNextLevel),call(GetXpToCurrentLevel),call(GetXp)
    local value="LV "..self.player.level
    if n and n>0 and base and xp then
        value=value..("   /   %d%% XP"):format(math.max(0,math.min(100,math.floor(100*(xp-base)/n))))
    end
    self.ui.Level:SetText(value)
end
function A:ReadLog()
    local unit=GameLib.GetPlayerUnit()
    if not unit or not QuestLib or call(QuestLib.IsInitialized)==false then return end
    local faction=call(GameLib.GetPlayerBaseFaction) or read(unit,"GetFaction")
    local ids=Unit and Unit.CodeEnumFaction or {}
    local side
    if faction and (faction==ids.DominionPlayer or faction==166) then side="D"
    elseif faction and (faction==ids.ExilesPlayer or faction==167) then side="E" end
    local log={}
    local function add(q)
        local id=read(q,"GetId")
        if not id or log[id] then return end
        local st=read(q,"GetState")
        if not st or (st~=1 and st~=2 and st~=4 and not book.byQuest[id]) then return end
        log[id]={state=st, quest=q}
        if st==1 or st==2 or st==4 then
            log[id].title=read(q,"GetTitle")
            log[id].level=read(q,"GetConLevel")
            log[id].hidden=read(q,"ShouldHideFromQuestLog")
            local ch=book.byKey[book.byQuest[id]]
            if not side and ch then side=ch.side end
        end
    end
    local episodes=call(QuestLib.GetAllEpisodes,true,true)
    for _,ep in pairs(episodes or {}) do
        for _,q in pairs(read(ep,"GetAllQuests") or {}) do add(q) end
    end
    for _,ep in pairs(call(QuestLib.GetTrackedEpisodes) or {}) do
        for _,q in pairs(read(ep,"GetTrackedQuests",0,false) or {}) do add(q) end
    end
    for _,q in pairs(self.live or {}) do add(q) end
    -- A reload can occur between the hidden movement lessons. Some clients
    -- expose direct lookup. Accept only handles with the requested ID.
    if side and QuestLib.GetQuest and (read(unit,"GetLevel") or 1)<=3 then
        for _,s in ipairs(book.byKey["virtuality-"..side].steps) do
            if not log[s.id] then
                local q=call(QuestLib.GetQuest,s.id)
                if read(q,"GetId")==s.id then add(q) end
            end
        end
    end
    if not side then return end
    self.player={side=side, race=read(unit,"GetRaceId"), level=read(unit,"GetLevel") or 1,
                 zone=call(GameLib.GetCurrentZoneId), recent=self.recent}
    self.log=log
    return true
end

function A:Refresh()
    if not self.wnd or not self.pref.visible then return end
    local ui,p=self.ui,self.pref
    self.ticks,self.dirty=0,false
    self.selected,self.index,self.plan=nil,nil,nil
    ui.Fill:Show(false)
    ui.Arrow:Enable(false)
    ui.Skip:Enable(false)
    ui.Undo:Enable(#p.history>0)
    ui.Explore:SetText("Explore")
    for _,k in ipairs({"Title","Step","Counts","Objective","Hint"}) do ui[k]:SetText("") end
    for _,name in ipairs({"Routes","Explore","Prev","Next","Auto"}) do ui[name]:Enable(false) end
    ui.Steps:Enable(false)
    if not self:ReadLog() then
        self:StopNavigation()
        self.player,self.log,self.items=nil,nil,nil
        if self.list then
            for i=1,6 do ui[i]:Enable(false) ui[i]:SetText("") end
        end
        ui.Chapter:SetText("Connecting to quest log")
        ui.Level:SetText("")
        ui.Action:SetText("WAITING")
        ui.Title:SetText("Enter the world to start")
        self.dirty=true
        return
    end
    ui.Explore:Enable(true)
    ui.Routes:Enable(true)
    ui.Auto:Enable(true)
    self:Level()
    local log=self.log
    if p.focus and log[p.focus] and log[p.focus].state==3 then p.focus=nil end
    local ch=book.byKey[self.returnTo] or G.route(self.player,p,log)
    ui.Steps:Enable(ch~=nil)
    local r=ch and G.plan(ch,self.player,p,log)
    self.plan=r
    if ch then
        -- Retain the source of a suggested handoff until the log catches up.
        for _,row in ipairs(r.rows) do
            if log[row.id] and log[row.id].state>0 then p.last=ch.key break end
        end
    end
    local current=r and r.current
    local s=current and current.step
    local detour=log[self.detour]
    if detour and (detour.state==1 or detour.state==2 or detour.state==4) then
        s={id=self.detour,name=detour.title}
        ui.Explore:SetText("Return")
    else self.detour,self.returnTo=nil,nil end
    ui.Chapter:SetText(short(ch and ch.name or "Nexus  /  Choose a chapter",40))
    if r then
        ui.Step:SetText(("%d / %d"):format(current and current.index or r.total,r.total))
        if r.done>0 then
            ui.Fill:SetAnchorOffsets(16,70,16+math.floor(368*r.done/r.total),73)
            ui.Fill:Show(true)
        end
    end
    if not s then
        self:StopNavigation()
        read(ui.Steps,"SetTooltip","Browse chapter steps")
        ui.Action:SetText(r and "ROUTE END" or "ROUTES")
        ui.Title:SetText(r and "Choose your next chapter" or "Where to next?")
        ui.Objective:SetText(r and ("%d of %d turned in. %d skipped."):format(r.done,r.total,r.skipped)
            or "Choose Routes to browse chapters for your faction.")
        local onward=ch and book.byKey[ch.onward]
        ui.Hint:SetText(onward and "Next chapter   /   "..onward.name or "Use Auto to follow your quest log, or Explore to focus on an active side quest.")
    else
        local q=log[s.id] or {}
        local state=q.state
        local goals=state==1 and read(q.quest,"GetVisibleObjectiveData")
        local o=goals and G.objective(goals)
        local action,goal="PICK UP",s.giver and ("Start with "..s.giver..".") or ""
        if state==1 then
            action="OBJECTIVE"
            goal=o and o.text or "Check the quest tracker for the next instruction."
            if o and o.priority==1 then action="OPTIONAL" end
        elseif state==2 then
            action="TURN IN"
            if s.receiver=="" then goal="Wait for the next stage of the simulation."
            elseif s.receiver then goal="Report to "..s.receiver.."."
            else goal="Follow the quest tracker to the turn-in." end
        elseif state==4 then action,goal="RETRY","Retry this quest from the quest log."
        elseif s.receiver=="" then action,goal="TUTORIAL",s.giver
        elseif state==5 then action="CHECK OFFER" end
        if self.detour then action="SIDE  /  "..action end
        ui.Action:SetText(action)
        ui.Title:SetText(short(q.title or s.name,36))
        local progress=""
        if o and o.need>1 then progress=("%d / %d    "):format(o.have,o.need) end
        ui.Counts:SetText(progress.."Q"..s.id)
        ui.Objective:SetText(short(goal,83))
        local nextStep=r and r.queue[2]
        local hint
        if self.detour then hint="Return to "..(ch and ch.name or "your route").." with Return."
        elseif s.tip and state~=2 then hint=s.tip
        elseif nextStep then hint="Next   /   "..nextStep.step.name
        else hint="Use Routes to choose your next chapter." end
        ui.Hint:SetText(short(hint,104))
        read(ui.Steps,"SetTooltip",text(q.title or s.name).."\n"..text(goal).."\n"..text(hint).."\nBrowse chapter steps")
        self.selected,self.index=q.quest,o and o.index or nil
        local caption=goal
        if state~=1 and state~=2 then caption=(q.title or s.name).."  /  "..goal end
        self:GuideStep(s.id,state,goals,progress..short(caption,83))
        ui.Arrow:Enable(state==1 or state==2)
        ui.Skip:Enable(not self.detour)
    end
    if self.list then self:DrawList() end
end

function A:DrawList()
    local ui=self.ui
    local routes=self.list=="routes"
    local steps=self.list=="steps"
    if routes then self.items=G.chapters(self.player.side)
    elseif steps then self.items=self.plan and self.plan.rows or {}
    else self.items=G.detours(self.log,self.player.level,self.plan and self.plan.chapter) end
    self.pages=math.max(1,math.ceil(#self.items/6))
    self.page=math.max(1,math.min(self.page or 1,self.pages))
    ui.ListTitle:SetText(routes and "SELECT CHAPTER" or steps and "PICK A STEP" or "SIDE TRIP   /   YOUR QUEST LOG")
    ui.Auto:SetText((routes or steps) and "Auto" or "Back")
    ui.Prev:Enable(self.page>1)
    ui.Next:Enable(self.page<self.pages)
    ui.Page:SetText(("%d  /  %d"):format(self.page,self.pages))
    for i=1,6 do
        local item=self.items[(self.page-1)*6+i]
        ui[i]:Enable(item~=nil)
        local line=""
        if item then
            if routes then
                local mark=self.plan and self.plan.chapter==item and "> " or ""
                line=mark.."L"..item.levels.."   "..item.name
            elseif steps then
                local q=self.log[item.id] or {}
                local status=q.state==3 and "Done" or q.state==2 and "Turn in" or self.pref.skip[item.id] and "Skipped"
                    or q.state==1 and "Active" or tostring((self.page-1)*6+i)
                line=status.."   "..(q.title or item.name)
                ui[i]:Enable(q.state~=3)
            else line=(item.level and "L"..item.level.."   " or "")..item.title end
        elseif i==1 then line=steps and "Choose a chapter first." or "No other active quests in your log." end
        ui[i]:SetText(short(line,48))
    end
end
function A:Panel(which)
    self.list,self.page=which,1
    if which=="steps" and self.plan and self.plan.current then self.page=math.ceil(self.plan.current.index/6) end
    if which=="routes" and self.player and self.plan then
        for i,c in ipairs(G.chapters(self.player.side)) do
            if c==self.plan.chapter then self.page=math.ceil(i/6) end
        end
    end
    self.pref.small=false
    self:Layout()
    self:Refresh()
end
function A:OnPick(_,control)
    if not self.items then return end
    for i=1,6 do
        if self.ui[i]==control then
            local item=self.items[(self.page-1)*6+i]
            if not item then return end
            local p=self.pref
            if self.list=="routes" then
                p.pin,p.focus,self.detour,self.returnTo=item.key,nil,nil,nil
            elseif self.list=="steps" then
                if self.log[item.id] and self.log[item.id].state==3 then return end
                p.pin,p.focus,self.detour,self.returnTo=self.plan.chapter.key,item.id,nil,nil
                if p.skip[item.id] then
                    p.skip[item.id]=nil
                    for j=#p.history,1,-1 do
                        if p.history[j]==item.id then table.remove(p.history,j) end
                    end
                end
            else
                self.returnTo=self.plan and self.plan.chapter.key
                self.detour=item.id
            end
            self:Panel()
            return
        end
    end
end
function A:OnPrev() self.page=self.page-1 self:DrawList() end
function A:OnNext() self.page=self.page+1 self:DrawList() end
function A:OnAuto()
    if self.list~="explore" then self.pref.pin,self.pref.focus,self.detour,self.returnTo=nil,nil,nil,nil end
    self:Panel()
end
function A:OnSteps() self:Panel(self.list~="steps" and "steps" or nil) end
function A:OnRoutes() self:Panel(self.list~="routes" and "routes" or nil) end
function A:OnExplore()
    if self.detour then self.detour=nil self:Panel()
    else self:Panel(self.list~="explore" and "explore" or nil) end
end
function A:OnSkip()
    local c=self.plan and self.plan.current
    if not c or self.detour then return end
    local p,id=self.pref,c.step.id
    if p.focus==id then
        local nextStep=self.plan.queue[2]
        p.focus=nextStep and nextStep.step.id
    end
    p.skip[id]=true
    p.history[#p.history+1]=id
    self:Refresh()
end
function A:OnUndo()
    local id=table.remove(self.pref.history)
    if not id then return end
    self.pref.skip[id]=nil
    self.detour,self.returnTo=nil,nil
    if not self.plan or self.plan.chapter.key~=book.byQuest[id] then self.pref.pin=book.byQuest[id] end
    self.pref.focus=id
    self:Refresh()
end
function A:OnArrow()
    local q=self.selected
    if not q or not q.ShowHintArrow then return end
    local ok
    if self.index~=nil then ok=pcall(q.ShowHintArrow,q,self.index)
    else ok=pcall(q.ShowHintArrow,q) end
    if not ok then self.ui.Hint:SetText("No direction available. Check your quest log.") end
end
function A:OnSize()
    self.pref.small=not self.pref.small
    self.list=nil
    self:Layout()
    self:Refresh()
end
function A:OnClose()
    self.pref.visible=false
    self:Layout()
end
function A:OnSlash(_,arg)
    local cmd=text(arg):lower()
    if cmd=="hide" then self.pref.visible=false self:Layout() return end
    self.pref.visible=true
    if cmd=="reset" then
        self.pref.x,self.pref.y,self.pref.small,self.list=36,194,false,nil
        self.pref.ax,self.pref.ay,self.moving=-210,34,false
        self:Layout(true)
    elseif cmd=="move" then
        self.pref.arrow=true
        self.moving=not self.moving
    elseif cmd=="arrow" then
        self.moving=false
        self.pref.arrow=not self.pref.arrow
    elseif cmd=="auto" then self.pref.pin,self.pref.focus,self.detour,self.returnTo,self.list=nil,nil,nil,nil,nil
    elseif cmd=="routes" or cmd=="steps" or cmd=="explore" then return self:Panel(cmd)
    elseif cmd=="undo" then self:OnUndo() end
    self:Layout()
    self:Refresh()
end
Apollo.RegisterAddon(A)
