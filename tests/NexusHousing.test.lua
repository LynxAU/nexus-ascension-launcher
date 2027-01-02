-- Run with lua5.1 tests/NexusHousing.test.lua from the launcher root.
for _,name in ipairs({"Apollo","GameLib","HousingLib","HousingPlot","Window","XmlDoc"}) do
    package.preload[name]=function() return true end
end
local bar, home, plot, window = nil, {}, {}, {}
local handlers, events, tutorials, seen = {}, {}, {}, {}
local world, owner, warplot, count, plug, editing = 22, true, false, 0, 531, false
local controls = {}
local dir = "archive/NexusHousing/"
local f = assert(io.open(dir.."NexusHousing.xml"))
local xml = f:read("*a")
f:close()
-- The bar hosts the client's housing game commands in CodeEnumGameCommandType
-- order. The client draws, enables and runs them, so the addon has no handlers.
local order = {}
for tag in xml:gmatch("<Control [^>]*>") do
    local name = tag:match(' Name="(%w+)"')
    assert(tag:match(' Class="ActionBarButton"') and tag:match(' ContentType="GCBar"'), name)
    assert(not tag:find("<Event"), name)
    order[#order+1] = name..":"..tag:match(' ContentId="(%d+)"')
    controls[name] = {GetName=function() return name end, Enable=function(self,on) self.enabled=on end}
end
assert(table.concat(order," ")=="Landscape:30 Remodel:31 Crate:32 Vendor:33 List:34 Edit:35", table.concat(order," "))
assert(not xml:find("<Event"))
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
    RefreshUI=function() fire("HousingPanelControlOpen",35,1136,false) end,
}
function Event_FireGenericEvent(...) events[#events+1]={...} end
function Event_ShowTutorial(id)
    table.insert(tutorials,id)
    if id==140 then fire("Tutorial_RequestUIAnchor",54,id,"Welcome") end
end
-- The native Landscape command opens the stock window by firing this event.
local function landscape() fire("HousingButtonLandscape") end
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
landscape()
assert(#events==2 and events[2][1]=="Tutorial_HideCallout" and tutorials[2]==143)
landscape()
assert(#tutorials==2 and #events==2)
local n=#events
fire("HousingPanelControlOpen",35,1136,true)
landscape()
assert(window.visible and not controls.Landscape.enabled and #events==n)
fire("HousingPanelControlClose")
landscape()
assert(not window.visible and #events==n)
for _,role in ipairs({"guest","warplot"}) do
    owner,warplot=role~="guest",role=="warplot"
    fire("HousingPanelControlOpen",35,1136,false)
    assert(not window.visible and #events==n)
end
owner,warplot=true,false
fire("HousingPanelControlOpen",99,1136,false)
assert(not window.visible)
seen[140],seen[143]=true,true
load()
assert(window.visible)
landscape()
assert(#tutorials==2)
seen[140],plug=false,292
load()
assert(window.visible and #tutorials==2)
world=22
fire("ChangeWorld")
landscape()
assert(not window.visible and #events==n)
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
refresh()
assert(events[#events][1]=="Tutorial_ShowCallout")
landscape()
assert(events[#events][1]=="Tutorial_HideCallout")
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
    if reason=="inside" then
        fire("HousingPanelControlOpen",35,1136,true)
        assert(window.visible and not controls.Landscape.enabled)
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
    assert(#events==2 and window.visible and controls.Landscape.enabled)
end
print("PASS NexusHousing native GCBar layout, arrival, refresh, dismissal, plot changes, interior, reload and exit")

-- Realms with the seven-command stock shortcut set must not draw two bars.
local first = {}
local native = {IsShown=function() return true end, FindChild=function(_,name)
    assert(name == "ActionBarContainer")
    return {GetChildren=function() return {first} end}
end}
local state = {bIsVisible=true, nShortcuts=7}
local ui = {tActionBarSettings={[7]=state}, bDocked=false, bHorz=true, tActionBarsHorz={[7]=native}}
function Apollo.GetAddon(name) assert(name=="ActionBarShortcut") return ui end
events,requests,pending={},0,false
load()
assert(not window.visible and requests==1 and events[1][5]==first)
fire("HousingPlotsRecieved")
assert(not window.visible and #events==1)
state.nShortcuts=2
fire("ShowActionBarShortcut",7,true,2)
assert(window.visible and events[#events][5]==controls.Landscape)
state.nShortcuts=7
fire("ShowActionBarShortcut",7,true,7)
assert(not window.visible and events[#events][5]==first and requests==1)
ui.bDocked,ui.tActionBars=true,{[7]=native}
fire("ShowActionBarShortcutDocked",true)
assert(not window.visible)
ui.bDocked,ui.bHorz,ui.tActionBarsVert=false,false,{[7]=native}
fire("ShowActionBarShortcutDocked",false)
assert(not window.visible)
state.bIsVisible=false
fire("ShowActionBarShortcut",7,false,0)
assert(window.visible and requests==1)
fire("ChangeWorld")
fire("ShowActionBarShortcut",7,false,0)
assert(not window.visible)
print("PASS #1161 stock toolbar, dock, orientation, selector, tutorial reanchor and exit")
