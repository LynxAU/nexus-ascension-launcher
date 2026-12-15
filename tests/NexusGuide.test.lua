-- Run from the launcher root with lua5.1 tests/NexusGuide.test.lua
for _,lib in ipairs({"Window","Apollo","GameLib","Unit","QuestLib","Quest","Episode"}) do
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
Apollo={
    RegisterAddon=function(addon) A=addon end,
    RegisterEventHandler=function(ev,method) events[ev]=method end,
    RegisterSlashCommand=function(cmd,method) commands[cmd]=method end,
    LoadForm=function(_,form) eq(form,"Guide") return window end,
    GetDisplaySize=function() return {nWidth=1280,nHeight=720} end
}
ApolloTimer={Create=function(_,_,method,obj) assert(obj[method]) return {} end}
XmlDoc={CreateFromFile=function()
    return {RegisterCallback=function(_,fn,a) a[fn](a) end}
end}
GameLib={CodeEnumAddonSaveLevel={Character=2},
    GetPlayerUnit=function() return unit end,
    GetCurrentZoneId=function() return zone end,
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
A:OnLoad()
eq(window.visible,false)
eq(events.NexusGuide_Open,"OnSlash")
eq(commands.guide,"OnSlash")
eq(commands.ng,"OnSlash")
eq(scans,0)
A:OnSlash("guide","")
eq(controls.Action.text,"WAITING")
unit={GetRaceId=function() return 13 end,GetLevel=function() return level end}
A:Tick()
eq(controls.Level.text,"LV 1   /   50% XP")
A:OnQuest(10521,1)
A:OnQuest(quest(10521,1,"Movement"),1)
A:Tick()
eq(controls.Title.text,"Movement")
A:OnWorld()
level,zone=3,622
quests={quest(5596,1,"Ordnance Recovery",goals),quest(90001,1,"Bonus"),quest(90002,2,"Hidden",{},true)}
A:Tick()
eq(controls.Objective.text,"Recover charges")
eq(controls.Counts.text,"2 / 3    Q5596")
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
A:OnDirty()
A:Tick()
eq(controls.Action.text,"TURN IN")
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
A:OnClose()
local before=scans
for i=1,20 do A:Tick() end
eq(scans,before)
print(("PASS  %d chapters, %d distinct quests checked at acceptance and turn-in, %d other assertions"):format(#B.chapters,count,n))
