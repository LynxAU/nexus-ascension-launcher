-- Run from the launcher root with lua5.1 tests/NexusGuide.test.lua
for _,lib in ipairs({"ChatSystemLib","Window","Apollo","GameLib","Unit","QuestLib","Quest","Episode"}) do
    package.preload[lib]=function() return true end
end
local dir="addons/NexusGuide/"
local function file(name)
    local f=assert(io.open(dir..name))
    local s=f:read("*a")
    f:close()
    return s
end
local n=0
local function eq(a,b,why)
    n=n+1
    assert(a==b,(why or "mismatch").." expected "..tostring(b)..", got "..tostring(a))
end
local A,unit,quests,side,level,zone,shown,scans=nil,nil,{},166,1,4961,nil,0
local events,commands={},{}
local controls={}
local window={left=36,top=194}
function window:GetAnchorOffsets() return self.left,self.top end
function window:SetAnchorOffsets(l,t,r,b) self.left,self.top,self.height=l,t,b-t end
function window:Show(b) self.visible=b end
function window:FindChild(key) return assert(controls[key],"missing child "..key) end
local xml=file("NexusGuide.xml")
for name in xml:gmatch('<Control [^>]-Name="([^"]+)"') do
    assert(not controls[name],name)
    controls[name]={
        SetText=function(self,s) self.text=s end,
        SetAnchorOffsets=window.SetAnchorOffsets,Show=window.Show,
        Enable=function(self,b) self.enabled=b end,
    }
end
local compass={Show=window.Show,FindChild=window.FindChild,
    GetAnchorOffsets=window.GetAnchorOffsets,SetAnchorOffsets=window.SetAnchorOffsets,
    SetStyle=function(self,key,b) self[key]=b end}
local lines={}
ApolloColor={new=function(color) return color end}
function controls.Needle:AddPixie(line)
    lines[#lines+1]=line
    return #lines
end
function controls.Needle:UpdatePixie(id,line)
    assert(self.visible and lines[id] and line.bLine)
    lines[id]=line
end
Apollo={
    RegisterAddon=function(addon) A=addon end,
    RegisterEventHandler=function(ev,method) events[ev]=method end,
    RegisterSlashCommand=function(cmd,method) commands[cmd]=method end,
    LoadForm=function(_,form) if form=="Compass" then return compass end eq(form,"Guide") return window end,
    GetDisplaySize=function() return {nWidth=1280,nHeight=720} end
}
ApolloTimer={Create=function(_,_,method,obj) assert(obj[method])
    return {Start=function(t) t.running=true end, Stop=function(t) t.running=false end} end}
XmlDoc={CreateFromFile=function()
    return {RegisterCallback=function(_,fn,a) a[fn](a) end}
end}
GameLib={CodeEnumAddonSaveLevel={Character=2},
    GetPlayerUnit=function() return unit end,
    GetCurrentZoneId=function() return zone end,
    GetCurrentWorldId=function() return 870 end,
    GetPlayerBaseFaction=function() return side end}
QuestLib={
    GetAllEpisodes=function(done,hidden)
        assert(done and hidden)
        scans=scans+1
        return {{GetAllQuests=function() return quests end}}
    end
}
function GetXp() return 250 end
function GetXpToCurrentLevel() return 200 end
function GetXpToNextLevel() return 100 end
local function quest(id,st,title,goals,hidden)
    return {GetId=function() return id end, GetState=function() return st end,
        GetTitle=function() return title end, GetVisibleObjectiveData=function() return goals end,
        GetConLevel=function() return level end, ShouldHideFromQuestLog=function() return hidden end,
        ShowHintArrow=function(_,...) shown={id,select("#",...),...} end}
end
for script in file("toc.xml"):gmatch('<Script Name="([^"]+)"') do dofile(dir..script) end
for fn in xml:gmatch('Function="([^"]+)"') do assert(A[fn],fn) end
local G,B=NexusGuideLogic,NexusGuideBook
local function snapshot(id,st) return {[id]={state=st}} end
local function who(s,r,l,z) return {side=s,race=r,level=l,zone=z} end
local p=who("D",13,3,622)
local pref={skip={}}
local count,ids,chapters=0,{},{}
for _,c in ipairs(B.chapters) do
    assert(not chapters[c.key] and #c.steps>0 and B.byKey[c.key]==c,c.key)
    chapters[c.key]=true
    if c.onward then eq(B.byKey[c.onward].side,c.side) end
    local parents={}
    for _,s in ipairs(c.steps) do
        assert(not ids[s.id] and s.giver~="" and s.name~="" and s.receiver~=nil,s.id)
        ids[s.id]=true
        if s.parent then assert(parents[s.parent]) end
        if s.alongside then assert(parents[s.alongside]) end
        assert(type(s.giver)=="string" and type(s.receiver)=="string" and (not s.tip or type(s.tip)=="string"),s.id)
        parents[s.id]=true
        if s.after then assert(B.byQuest[s.after]) end
        if s.bypass then assert(B.byQuest[s.bypass]) end
        count=count+1
        -- A returning character can join at every actual quest, including
        -- the non-default racial variant. Only a parent can defer to a child.
        local model=who(c.side,13,tonumber(c.levels:match("^%d+")),c.zone)
        local log=snapshot(s.id,1)
        assert(G.route(model,pref,log)==c,s.id)
        local current=G.plan(c,model,pref,log).current
        assert(current and (current.step.id==s.id or current.step.parent==s.id),s.id)
        log[s.id].state=2
        assert(G.plan(c,model,pref,log).current.step.id==s.id,s.id)
    end
end
local function current(key,log,race)
    local r=G.plan(B.byKey[key],{race=race or 13},pref,log)
    return r.current and r.current.step.id
end
eq(current("everstar",snapshot(6296,3),16),7499)
eq(current("everstar",snapshot(6296,3),3),8804)
eq(current("crimson",snapshot(9127,3),5),5595)
eq(current("crimson",snapshot(9127,3)),5593)
eq(current("lightreach",snapshot(5594,3)),6811)
eq(current("lightreach",snapshot(5866,3)),6602)
eq(current("lightreach",snapshot(9454,1)),9454)
eq(current("crimson",snapshot(5814,3)),5596)
eq(current("crimson",snapshot(5596,1)),5596)
eq(current("crimson",snapshot(5596,2)),5596)
eq(current("crimson",snapshot(5596,3)),5597)
-- Trial 10. The rescue call arrives while the regulator quest is open.
for _,pair in ipairs({{5573,8855,13},{5575,8856,5},{5859,5860,12},{5959,5960,12}}) do
    local first,second,race=pair[1],pair[2],pair[3]
    local key=B.byQuest[first]
    local simultaneous=snapshot(first,1)
    eq(current(key,simultaneous,race),first)
    simultaneous[second]={state=1}
    eq(current(key,simultaneous,race),second)
    simultaneous[second].state=3
    eq(current(key,simultaneous,race),first)
end
local family=snapshot(7540,1)
for _,id in ipairs({6303,6304,6305,6306}) do
    eq(current("everstar",family),id)
    family[id]={state=3}
end
eq(current("everstar",family),7540)
family[7540].state=2
eq(current("everstar",family),7540)
family[7540].state=3
eq(current("everstar",family),8784)
eq(G.route(who("E",16,1,0),pref,{}).key,"virtuality-E")
eq(G.route(p,{skip={},pin="everstar"},{}).key,"crimson")
eq(G.route(who("D",13,6,0),{skip={},last="crimson"},snapshot(5594,3)).key,"lightreach")
local goals={
    [5]={nIndex=1,nCompleted=3,nNeeded=3,strDescription="Finished"},
    [4]={nIndex=2,nCompleted=0,nNeeded=1,bIsRequired=false,strDescription="Optional"},
    [7]={nIndex=0,nCompleted=2,nNeeded=3,strDescription="Recover charges",bIsRequired=true},
}
eq(G.objective(goals).index,0)
eq(G.objective({}),nil)
-- Map regions form a compact list, even when objective 0 was completed.
local here={x=10,y=5,z=100}
local north={nWorldId=870,tIndicator={x=10,y=5,z=60}}
local east={nWorldId=870,tIndicator={x=40,y=5,z=100}}
local away={nWorldId=22,tIndicator={x=11,y=5,z=100}}
eq(G.destination({north,east},goals,0,870,here),north.tIndicator)
eq(G.destination({north,east},goals,2,870,here),east.tIndicator)
eq(G.destination({east},goals,2,870,here),nil,"ambiguous objective")
eq(G.destination({away},nil,nil,870,here),nil,"another world")
eq(G.destination({away,north,east},nil,nil,870,here),east.tIndicator,"nearest turn-in")
eq(G.destination({north},{{nIndex=3,nNeeded=1}},3,870,here),north.tIndicator)
eq(G.destination({},nil,nil,870,here),nil)
local function bearing(target,facing,m,x,y)
    local d,dx,dy=G.bearing(here,target,facing)
    eq(d,m)
    eq(dx,x)
    eq(dy,y)
end
bearing(north.tIndicator,{x=0,z=-1},40,0,-1)
bearing(east.tIndicator,{x=0,z=-1},30,1,0)
bearing(east.tIndicator,{x=0,z=1},30,-1,0)
bearing(east.tIndicator,{x=-1,z=0},30,0,1)
bearing(north.tIndicator,{x=0,z=0},40,nil,nil)
bearing(here,{x=1,z=0},0,nil,nil)
A:OnLoad()
eq(compass.visible,false)
eq(window.visible,false)
eq(events.NexusGuide_Open,"OnSlash")
eq(commands.guide,"OnSlash")
eq(commands.ng,"OnSlash")
eq(scans,0)
A:OnSlash("guide","")
eq(controls.Action.text,"WAITING")
unit={GetPosition=function() return here end, GetFacing=function() return {x=0,z=-1} end,
    GetRaceId=function() return 13 end,GetLevel=function() return level end}
A:Tick()
eq(controls.Level.text,"LV 1   /   50% XP")
A:OnQuest(10521,1)
A:OnQuest(quest(10521,1,"Movement"),1)
A:Tick()
eq(controls.Title.text,"Movement")
A:OnWorld()
level,zone=3,622
quests={quest(5596,1,"Ordnance Recovery",goals),quest(90001,1,"Bonus"),quest(90002,2,"Hidden",{},true)}
quests[1].GetMapRegions=function() return {north,east} end
A:Tick()
eq(controls.Objective.text,"Recover charges")
eq(controls.Counts.text,"2 / 3    Q5596")
eq(compass.visible,true)
eq(compass.IgnoreMouse,true)
eq(compass.left,-210)
A:OnSlash("guide","move")
eq(compass.IgnoreMouse,false)
compass:SetAnchorOffsets(-120,50,300,182)
A:OnSlash("guide","move")
eq(compass.IgnoreMouse,true)
local moved=A:OnSave(2)
A:OnRestore(2,moved)
eq(compass.left,-120)
eq(compass.top,50)
A:OnSlash("guide","reset")
eq(compass.left,-210)
eq(compass.top,34)
eq(controls.Caption.text,"2 / 3    Recover charges")
eq(controls.Range.text,"40 m")
eq(controls.Needle.visible,true)
eq(A.navTimer.running,true)
local checks=scans
local tip=lines[#lines-1].loc.nOffsets
eq(tip[1],30)
eq(tip[2],6)
-- The camera turns to face east while the character still faces north.
Vector3={New=function(x,y,z) return {x=x,y=y,z=z} end}
GameLib.WorldLocToScreenPoint=function(v) return {x=640+v.z} end
A:Navigate()
eq(tip[1],6)
eq(tip[2],30)
here.z=85
A:Navigate()
eq(controls.Range.text,"25 m")
eq(scans,checks,"bearing updates must not scan the log")
here.z=60
A:Navigate()
eq(controls.Needle.visible,false,"at destination")
here.z=100
GameLib.WorldLocToScreenPoint=nil
-- The current marker is north. A cave entrance lies east and a floor change
-- can move us directly underneath the entrance with no horizontal movement.
local now,requests,bridge=1,{},{}
GameLib.GetGameTime=function() return now end
Apollo.GetAddon=function(name) if name=="NexusBugReport" then return bridge end end
ChatSystemLib={Command=function(s) requests[#requests+1]=s end}
A:Navigate()
eq(#requests,0,"older realms stay local")
bridge.bGuideRouting=true
A:Navigate()
eq(requests[1],"/s !bugi guide 1 870 10.00 5.00 60.00")
eq(events.NexusGuide_Route,"OnRoute")
A:OnRoute({seq=1,world=22,points={{20,5,100}},action="enter"})
eq(A.route,nil,"another world")
A:OnRoute({seq=1,world=870,points={{20,5,100},{35,5,100}},action="enter"})
A:Navigate()
eq(controls.Range.text,"Turn  10 m")
here.x,now=14,1.5
A:Navigate()
eq(controls.Range.text,"Turn  6 m  ~1s","travel time at the measured pace")
now=2.1
A:Navigate()
eq(controls.Range.text,"Turn  6 m","drop ETA at rest")
eq(tip[1],54,"follow the first corner to the east")
here.x=20
A:Refresh()
eq(controls.Range.text,"Entrance  15 m","same goal keeps its path on refresh")
here.x=35
now=10
A:Navigate()
eq(#requests,1,"no polling while waiting for the door")
here.y=-75
A:Navigate()
eq(#requests,2,"same x/z on another floor")
A:OnRoute({seq=1,world=870,points={{40,5,100}},action="exit"})
eq(A.route,nil,"ignore late response")
A:OnRoute({seq=2,world=870,points={{35,-75,80},{25,-75,80}},action="more"})
A:Navigate()
eq(controls.Range.text,"Turn  20 m")
here.z=80
A:Navigate()
eq(controls.Range.text,"Next  10 m")
here.x=25
now=12
A:Navigate()
eq(#requests,3,"continue the corridor")
A:OnRoute({seq=3,world=870,points={{25,-75,60}},action="exit"})
here.x=45
now=14
A:Navigate()
eq(#requests,4,"off course")
A:OnRoute({seq=4,world=870})
now=15
A:Navigate()
eq(#requests,4,"no route backs off")
eq(controls.Range.text,"40 m","direct bearing fallback")
now=21
A:Navigate()
eq(#requests,5)
A:GuideStep(6887,nil,nil,"Not on this world")
A:OnRoute({seq=5,world=870,points={{20,5,100}},action="exit"})
eq(A.route,nil,"goal changed while waiting")
here.x,here.y,here.z=10,5,100
bridge.bGuideRouting=false
A:Refresh()
A:OnSize()
eq(compass.visible,true)
eq(controls.Needle.visible,true)
A:OnSize()
A:OnSlash("ng","arrow")
eq(compass.visible,false)
eq(A.navTimer.running,false)
local off=A:OnSave(2)
eq(off.arrow,false)
A:OnRestore(2,off)
eq(compass.visible,false)
A:OnSlash("guide","arrow")
eq(compass.visible,true)
A:OnWorld()
eq(compass.visible,false)
eq(A.navTimer.running,false)
A:Tick()
eq(compass.visible,true)
A:OnSlash("guide","hide")
eq(compass.visible,false)
A:OnSlash("guide","")
eq(compass.visible,true)
eq(shown,nil,"never auto-aim")
A:OnArrow()
eq(shown[1],5596)
eq(shown[2],1)
eq(shown[3],0)
A:OnExplore()
eq(window.height,500)
eq(controls["Row1"].text,"L3 Bonus")
eq(controls["Row2"].enabled,false)
A:OnPick(nil,controls["Row1"])
eq(controls.Title.text,"Bonus")
eq(controls.Needle.visible,false)
eq(controls.Range.visible,false)
eq(A.navTimer.running,false)
eq(controls.Skip.enabled,false)
A:OnExplore()
eq(controls.Title.text,"Ordnance Recovery")
A:OnSkip()
eq(controls.Title.text,"Dregs and Thieves")
eq(quests[1]:GetState(),1)
eq(A:OnSave(1),nil)
local saved=A:OnSave(2)
A:OnRestore(2,saved)
eq(controls.Title.text,"Dregs and Thieves")
A:OnUndo()
eq(controls.Title.text,"Ordnance Recovery")
quests[1]=quest(5596,2,"Ordnance Recovery")
quests[1].GetMapRegions=function() return {away,east} end
A:OnDirty()
A:Tick()
eq(controls.Action.text,"TURN IN")
eq(controls.Range.text,"30 m")
eq(controls.Needle.visible,true)
eq(controls.Caption.text,controls.Objective.text)
A:OnArrow()
eq(shown[2],0,"turn-in arrow has no objective")
quests[1]=quest(5596,3)
A:OnDirty()
A:Tick()
eq(controls.Title.text,"Dregs and Thieves")
A:OnRoutes()
A:OnNext()
eq(A.page,2)
A:OnPrev()
A:OnPick(nil,controls["Row1"])
eq(A.pref.pin,"virtuality-D")
A:OnSlash("ng","auto")
eq(controls.Title.text,"Dregs and Thieves")
A:OnSteps()
eq(A.page,2)
A:OnPrev()
eq(controls.Row6.enabled,false,"completed steps cannot be pinned")
A:OnNext()
A:OnPick(nil,controls.Row2)
eq(A.pref.focus,5604)
eq(controls.Title.text,"Tactical Demolitions")
A:OnSkip()
eq(controls.Title.text,"Moving Up")
A:OnUndo()
eq(controls.Title.text,"Tactical Demolitions")
A:OnSlash("ng","auto")
eq(controls.Title.text,"Dregs and Thieves")
-- A different ID returned by a direct getter must not contaminate the journal.
QuestLib.GetQuest=function() return quest(10513,1,"Wrong variant") end
A:Refresh()
eq(A.log[10513],nil)
QuestLib.GetQuest=nil
quests={quest(5594,3)}
A:OnWorld()
zone,level=0,6
A:Tick()
eq(controls.Title.text,"First Impressions")
A:Refresh()
eq(controls.Title.text,"First Impressions","handoff is stable across refresh")
eq(controls.Counts.text,"Q6811")
A:OnSize()
eq(window.height,130)
eq(controls.Objective.visible,false)
eq(controls.Row1.visible,false)
A:OnSlash("guide","reset")
eq(window.height,260)
eq(B.pickups[5596].world,870)
eq(B.pickups[6887].x,-2514.7)
eq(B.pickups[5597],nil,"communicator delivery")
for id,pin in pairs(B.pickups) do
    assert(B.byQuest[id] and pin.world>0 and pin.x and pin.y and pin.z)
end
A:GuideStep(5596,5,nil,"Start with Mondo Zax.")
eq(controls.Needle.visible,true)
eq(controls.Caption.text,"Start with Mondo Zax.")
A:GuideStep(6887,nil,nil,"Start with Nerissa.")
eq(controls.Needle.visible,false)
eq(controls.Range.visible,false)
eq(controls.Caption.text,"Start with Nerissa.")
-- :78, Q8785. Both visible objectives have identical exterior markers,
-- even after the client moves to the interior. Indices are zero-based.
GameLib.GetCurrentWorldId=function() return 22 end
local door={nWorldId=22,nWorldZoneId=37,tIndicator={x=-2056.66,y=-658.27,z=-2824.75}}
local stations={{nIndex=0,nCompleted=0,nNeeded=100},{nIndex=1,nCompleted=0,nNeeded=100}}
local regions={door,door}
A.selected={GetMapRegions=function() return regions end}
local function stationStep()
    now=now+2
    local nextGoal=G.objective(stations)
    A.index=nextGoal and nextGoal.index
    A:GuideStep(8785,nextGoal and 1 or 2,stations,"Prosperity Caverns")
end
here.x,here.y,here.z=-2048,-658,-2820
bridge.bGuideRouting=false
stationStep()
eq(A.target,door.tIndicator,"standalone installations keep the map marker")
bridge.bGuideRouting=true
stationStep()
eq(A.target.x,-2986,"route all the way to Alpha")
eq(requests[#requests],"/s !bugi guide "..A.serial.." 22 -2986.00 -1171.40 -2858.30")
A:OnRoute({seq=A.serial,world=22,action="enter",points={{-2056,-658.2,-2824}}})
A:Navigate()
eq(A.label,"Entrance")
local outside=A.serial
here.x,here.y,here.z=-2829.27,-1175.31,-2713.22
stationStep()
eq(A.serial,outside+1,"door crossing requests a new walk")
eq(A.target.y,-1171.4,"Alpha remains the destination underground")
A:OnRoute({seq=A.serial,world=22,action="more",points={{-2840,-1175,-2715},{-2850,-1175,-2720}}})
A:Navigate()
eq(A.label,"Turn")
stations[1].nCompleted=100
regions={door}
stationStep()
eq(A.target.z,-2475.1,"Beta after Alpha drops out")
eq(A.route,nil,"discard the previous walk")
stations={{nIndex=4,nNeeded=1}}
stationStep()
eq(A.target.z,-2809.9,"Delta after hidden objectives")
local foot={-2738.5,-1172.875,-2854.5}
local shelf={-2745.5,-1169.5,-2854.5}
here.x,here.y,here.z=foot[1]+4,foot[2],foot[3]
now=now+6
A:Navigate()
A:OnRoute({seq=A.serial,world=22,action="cross",points={foot,shelf}})
A:Navigate()
eq(A.label,"Turn","wait for the takeoff")
here.x=foot[1]
A:Navigate()
eq(A.label,"Double jump","climb the east lip")
here.x,here.y,here.z=unpack(shelf)
now=now+2
A:Navigate()
eq(A.route,nil,"plan from the landing")
stations={{nIndex=5,nNeeded=1}}
stationStep()
eq(A.target.z,-2797,"Delta control panel")
stations={}
stationStep()
eq(A.target.z,-2716.4,"turn in at the underground SRAC")
A:OnRoute({seq=A.serial,world=22,action="cross",points={shelf,foot}})
A:Navigate()
eq(A.label,"Cross","no jump hint going down")
GameLib.GetCurrentWorldId=function() return 51 end
stationStep()
eq(A.target,nil,"no route across worlds")
-- Both Darkloam steps have a single broad search circle.
local darkloam={nWorldId=51,tIndicator={x=1643.5,y=-1019.9,z=-2353.4}}
regions={darkloam}
A.index=0
A:GuideStep(6663,1,{{nIndex=0,nNeeded=1}},"Reliquary")
eq(A.target.x,1648.1)
A.index=1
A:GuideStep(6663,1,{{nIndex=1,nNeeded=1}},"Essence")
eq(A.target.x,1652.5)
local boravic={nWorldId=51,tIndicator={x=1664.1,y=-910.3,z=-1857}}
regions={boravic}
A.index=nil
A:GuideStep(6663,2,nil,"Report to Physician Boravic.")
eq(A.target,boravic.tIndicator,"a surface turn-in still takes the player back out")
A:OnClose()
eq(compass.visible,false)
eq(A.navTimer.running,false)
local before=scans
for i=1,20 do A:Tick() end
eq(scans,before)
print(("PASS  %d chapters, %d distinct quests checked at acceptance and turn-in, %d other assertions"):format(#B.chapters,count,n))
