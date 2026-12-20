-- Run with lua5.1 tests/NexusHousing.test.lua from the launcher root.
for _,name in ipairs({"Apollo","GameLib","HousingLib","HousingPlot","Window","XmlDoc"}) do
    package.preload[name]=function() return true end
end
local bar, home, plot, window = nil, {}, {}, {}
local handlers, events, tutorials, seen = {}, {}, {}, {}
local world, owner, warplot, count, plug, editing = 22, true, false, 0, 531, false
local controls = {}
local dir = "addons/NexusHousing/"
local f = assert(io.open(dir.."NexusHousing.xml"))
local xml = f:read("*a")
f:close()
for name in xml:gmatch('<Control Name="(%w+)" Class="Button"') do
    controls[name] = {
        icon={SetBGColor=function(self,color) self.color=color end},
        FindChild=function(self,key) assert(key=="Icon") return self.icon end,
        GetName=function() return name end,
        Enable=function(self,on) self.enabled=on end,
        SetCheck=function(self,on) self.checked=on end,
        IsChecked=function(self) return self.checked end
    }
end
function window:Show(on) self.visible=on end
function window:IsShown() return self.visible end
function window:FindChild(name) return assert(controls[name]) end
local function fire(event,...)
    local method = assert(handlers[event],event)
    bar[method](bar,...)
end
Apollo = {
    RegisterAddon=function(a) bar=a end,
    RegisterEventHandler=function(event,method,a) assert(a==bar) handlers[event]=method end,
    LoadForm=function(doc,name,parent,a) assert(a==bar and name=="SkyplotBar") return window end,
}
XmlDoc = {CreateFromFile=function()
    return {RegisterCallback=function(_,method,a) a[method](a) end}
end}
GameLib = {
    GetCurrentWorldId=function() return world end,
    IsTutorialViewed=function(id) return seen[id] end,
    CodeEnumTutorialAnchorOrientation={North=1},
}
function home:GetPlotCount() return count end
function home:IsWarplotResidence() return warplot end
function plot:GetPlugItemId() return plug end
HousingLib = {
    IsHousingWorld=function() return world==1229 end,
    IsOnMyResidence=function() return owner end,
    GetResidence=function() return home end,
    GetPlot=function(index) assert(index==1) return plot end,
    IsInEditMode=function() return editing end,
    SetEditMode=function(on) editing=on fire("HousingEditModeChanged") end,
    RefreshUI=function() fire("HousingPanelControlOpen",35,1136,false) end,
}
function Event_FireGenericEvent(...) events[#events+1]={...} end
function Event_ShowTutorial(id)
    table.insert(tutorials,id)
    if id==140 then fire("Tutorial_RequestUIAnchor",54,id,"Welcome") end
end
local function click(name)
    local control=assert(controls[name])
    bar:OnButton(control,control)
end
local function load()
    dofile(dir.."NexusHousing.lua")
    bar:OnLoad()
end
load()
fire("HousingPanelControlOpen",35,1136,false)
assert(not window.visible)
world=1229
fire("HousingPlotsRecieved")
assert(not window.visible and #tutorials==0)
count=7
fire("HousingPlotsRecieved")
assert(window.visible and controls.Landscape.enabled and tutorials[1]==140)
assert(events[1][1]=="Tutorial_ShowCallout" and events[1][2]==54 and events[1][5]==controls.Landscape)
fire("HousingPlotsRecieved")
assert(#tutorials==1 and #events==1)
click("Landscape")
assert(events[2][1]=="Tutorial_HideCallout" and events[3][1]=="HousingButtonLandscape")
assert(tutorials[2]==143)
click("Landscape")
assert(#tutorials==2)
for _,name in ipairs({"Remodel","Crate","Vendor","List"}) do
    click(name)
    assert(events[#events][1]=="HousingButton"..name)
end
controls.Edit.checked=true
click("Edit")
assert(editing)
controls.Edit.checked=false
click("Edit")
assert(not editing and events[#events][1]=="HousingExitEditMode")
editing=true
fire("HousingEditModeChanged")
assert(controls.Edit.checked)
local n=#events
fire("HousingPanelControlOpen",35,1136,true)
click("Landscape")
assert(window.visible and not controls.Landscape.enabled and #events==n)
fire("HousingPanelControlClose")
click("Crate")
assert(not window.visible and #events==n)
for _,role in ipairs({"guest","warplot"}) do
    owner,warplot=role~="guest",role=="warplot"
    fire("HousingPanelControlOpen",35,1136,false)
    click("Vendor")
    assert(not window.visible and #events==n)
end
owner,warplot=true,false
fire("HousingPanelControlOpen",99,1136,false)
assert(not window.visible)
seen[140],seen[143]=true,true
load()
assert(window.visible)
click("Landscape")
assert(#tutorials==2)
seen[140],plug=false,292
load()
assert(window.visible and #tutorials==2)
world=22
fire("ChangeWorld")
click("Landscape")
assert(not window.visible and #events==n+1)
-- Build 16042 sends ShowTutorial only once. RefreshUI closes and reopens the
-- panel during entry without changing world, sometimes before anchor delivery.
world,plug=1229,531
local pending,requests
function Event_ShowTutorial(id)
    if id==140 then
        requests=requests+1
        if requests==1 and not pending then fire("Tutorial_RequestUIAnchor",54,id,"Localized welcome") end
    end
end
local function arrive(delayed)
    events,requests,pending={},0,delayed
    load()
    assert(requests==1 and window.visible)
end
local function refresh()
    fire("HousingPanelControlClose")
    assert(not window.visible)
    fire("HousingPanelControlOpen",35,1136,false)
    fire("HousingPanelControlOpen",35,1136,false)
    assert(window.visible and requests==1)
end
arrive(false)
refresh()
assert(#events==2 and events[2][1]=="Tutorial_ShowCallout" and events[2][2]==54)
assert(events[2][3]==140 and events[2][4]=="Localized welcome" and events[2][5]==controls.Landscape)
click("Crate")
refresh()
assert(events[#events][1]=="Tutorial_ShowCallout")
click("Landscape")
assert(events[#events-1][1]=="Tutorial_HideCallout")
local after=#events
refresh()
assert(#events==after)
arrive(true)
fire("HousingPanelControlClose")
fire("Tutorial_RequestUIAnchor",54,140,"Late text")
assert(#events==0)
fire("HousingPanelControlOpen",35,1136,false)
assert(#events==1 and events[1][4]=="Late text")
fire("Tutorial_CalloutClosed",54)
refresh()
assert(#events==1, "never reopen a dismissed hint")
for _,reason in ipairs({"inside","built","world","visitor"}) do
    arrive(false)
    local active=controls.Landscape.icon.color
    if reason=="inside" then
        fire("HousingPanelControlOpen",35,1136,true)
        assert(controls.Landscape.icon.color~=active and not controls.Landscape.enabled)
    elseif reason=="built" then
        plug=292
        fire("HousingPlotsRecieved")
    elseif reason=="visitor" then
        owner=false
        fire("HousingPanelControlOpen",35,1136,false)
    else
        fire("HousingPanelControlClose")
        fire("ChangeWorld")
    end
    assert(#events==2 and events[2][1]=="Tutorial_HideCallout")
    owner,plug=true,531
    refresh()
    fire("Tutorial_RequestUIAnchor",54,140,"Stale")
    assert(#events==2 and controls.Landscape.icon.color==active)
end
print("PASS NexusHousing arrival, refresh, dismissal, plot changes, controls, interior, reload and exit")
