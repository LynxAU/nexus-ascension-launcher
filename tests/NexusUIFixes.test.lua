-- Standalone Lua 5.1 unit tests for archive/NexusUIFixes/NexusUIFixes.lua.
-- Run from launcher root: lua5.1 tests/NexusUIFixes.test.lua

local nAssertions = 0
local function assert_eq(a, b, msg)
	nAssertions = nAssertions + 1
	if a ~= b then
		error((msg or "assert_eq failed") .. ": expected " .. tostring(b) .. ", got " .. tostring(a), 2)
	end
end
local function assert_true(cond, msg)
	nAssertions = nAssertions + 1
	if not cond then error(msg or "assertion failed", 2) end
end

-- Apollo stubs: addons by name, event handlers by event (dispatch looks the method up on the handler at call time,
-- as the client does: the rig run of #620 showed an instance field replacing OnClose takes effect for both the
-- AbilitiesWindowClose event and the window's own close button).
local tAddons, tHandlers, registered = {}, {}, nil
Apollo = {
	RegisterAddon = function(t) registered = t end,
	GetAddon = function(name) return tAddons[name] end,
	RegisterEventHandler = function(ev, fn, t) tHandlers[ev] = { fn = fn, t = t } end,
	RemoveEventHandler = function(ev, t) if tHandlers[ev] and tHandlers[ev].t == t then tHandlers[ev] = nil end end,
}
local function fire(ev, ...)
	local h = tHandlers[ev]
	if h then return h.t[h.fn](h.t, ...) end
end
function require() end

-- A model of the client side of the trainer (#620), written for this test: the interaction pair, Event_CancelTraining
-- (ends a 0x2A interaction and fires AbilitiesWindowClose for it) and a vendor whose OnClose has the stock shape:
-- cancel the training, then read the window, destroy it and empty its references.
local interaction = 0x65
local function CancelTraining()
	if interaction == 0x2A then
		interaction = 0x65
		local v = tAddons.AbilityVendor
		v:OnClose()
	end
end
local function make_window()
	local w = { valid = true }
	function w:IsValid() return self.valid end
	function w:GetLocation() return "loc" end
	function w:Destroy() self.valid = false end
	return w
end
local function make_vendor()
	local v = { tWndRefs = {}, nCloses = 0 }
	function v:Open()
		interaction = 0x2A
		self.tWndRefs.wndMain = make_window()
	end
	function v:OnClose()
		if self.tWndRefs.wndMain and self.tWndRefs.wndMain:IsValid() then
			CancelTraining()
			self.locSaved = self.tWndRefs.wndMain:GetLocation()
			self.tWndRefs.wndMain:Destroy()
			self.tWndRefs = {}
			self.nCloses = self.nCloses + 1
		end
	end
	return v
end

Unit = {CodeEnumDisposition={Friendly=2}, CodeEnumLevelDifferentialAttribute={Green=3, Yellow=6}}
dofile("archive/NexusUIFixes/NexusUIFixes.lua")
local M = NexusUIFixes_Module
assert_true(registered ~= nil, "the addon registers itself")

-- 1. Without the guard the model fails the way the client did (AbilityVendor.lua:88 on X / Escape).
do
	local v = make_vendor(); tAddons.AbilityVendor = v
	v:Open()
	local ok, err = pcall(v.OnClose, v)
	assert_eq(ok, false, "unguarded close errors")
	assert_true(tostring(err):find("wndMain") ~= nil, "on the emptied window reference: " .. tostring(err))
end

-- 2. With the guard: close, reopen, close again, no error, one save-and-destroy per close, interaction ended.
do
	local v = make_vendor(); tAddons.AbilityVendor = v
	assert_eq(M.GuardReentry(v, "OnClose"), true, "guard applied")
	for i = 1, 2 do
		v:Open()
		local w = v.tWndRefs.wndMain
		local ok, err = pcall(v.OnClose, v)
		assert_eq(ok, true, "guarded close " .. i .. ": " .. tostring(err))
		assert_eq(w:IsValid(), false, "window destroyed")
		assert_eq(v.locSaved, "loc", "location saved")
		assert_eq(next(v.tWndRefs), nil, "references emptied")
		assert_eq(v.nCloses, i, "one completed close per close")
		assert_eq(interaction, 0x65, "interaction ended")
	end
	-- closing again with no window is a no-op, as before
	assert_eq(pcall(v.OnClose, v), true, "close with no window")
	assert_eq(v.nCloses, 2, "no extra close")
	-- applying twice does not stack wrappers
	local f = v.OnClose
	assert_eq(M.GuardReentry(v, "OnClose"), true, "second apply reports guarded")
	assert_eq(v.OnClose, f, "second apply leaves the wrapper alone")
end

-- 3. The guard keeps arguments and results, re-raises errors, and clears its flag after one.
do
	local t = { n = 0 }
	function t:Echo(a, b) self.n = self.n + 1; if a == "boom" then error("boom!", 0) end; return a, b end
	assert_eq(M.GuardReentry(t, "Echo"), true)
	local x, y = t:Echo(1, 2)
	assert_eq(x, 1); assert_eq(y, 2)
	local ok, err = pcall(t.Echo, t, "boom")
	assert_eq(ok, false, "error re-raised"); assert_eq(err, "boom!", "message kept")
	assert_eq(select(1, t:Echo(3)), 3, "flag cleared after an error")
	assert_eq(t.n, 3)
	assert_eq(M.GuardReentry(nil, "OnClose"), false, "no addon")
	assert_eq(M.GuardReentry({}, "OnClose"), false, "no method")
end

-- 4. OnLoad guards a loaded AbilityVendor at once; if it is not loaded yet, the trainer's open event does it.
do
	local inst = registered
	tAddons.AbilityVendor = make_vendor(); tHandlers = {}
	inst:OnLoad()
	assert_true(tAddons.AbilityVendor.tNexusGuarded and tAddons.AbilityVendor.tNexusGuarded.OnClose, "guarded on load")
	assert_eq(tHandlers.ToggleAbilitiesWindow, nil, "no late hook needed")

	tAddons.AbilityVendor = nil; tHandlers = {}
	inst:OnLoad()
	assert_true(tHandlers.ToggleAbilitiesWindow ~= nil, "late hook registered")
	local v = make_vendor(); tAddons.AbilityVendor = v
	fire("ToggleAbilitiesWindow", true)
	assert_true(v.tNexusGuarded and v.tNexusGuarded.OnClose, "guarded on the first open")
	assert_eq(tHandlers.ToggleAbilitiesWindow, nil, "late hook removed")
	v:Open()
	assert_eq(pcall(v.OnClose, v), true, "late-guarded close")
end

-- #1131. The accepted quest can precede the first appearance of its episode in
-- the client list. Stock reuses the tree across opens and doesn't add the row
-- when only the episode changes.
do
    local timer, visits, redraws = nil, 0, 0
    ApolloTimer = {Create=function(delay, repeating, method, obj)
        assert_true(not repeating and delay > 0 and not timer, "one deferred check per burst")
        timer = {Stop=function() timer=nil end}
        timer.tick = function() timer=nil; obj[method](obj) end
        return timer
    end}
    local top, button = make_window(), {expanded=true}
    function top:FindChild(k) assert_eq(k,"TopLevelBtn"); return button end
    function button:IsChecked() return self.expanded end
    local log = {wndMain=make_window(), arLeftTreeMap={C34=top}, tTreeQuestsById={[3889]=make_window()}}
    tAddons.QuestLog=log
    local quest = {active=true, visible=true}
    function quest:GetId() return 3785 end
    function quest:GetEpisode() return {IsWorldStory=function() return false end} end
    function quest:GetCategory() return {GetId=function() return 34 end} end
    function quest:IsInLog() return self.active end
    function log:CheckLeftSideFilters(q) return q.visible end
    function log:OnTopLevelBtnCheck(a,b)
        assert_true(a==button and b==button and button.expanded)
        visits=visits+1
        if self.ready then self.tTreeQuestsById[3785]=make_window() end
    end
    function log:RedrawLeftTree() redraws=redraws+1; self.arLeftTreeMap.C34=top end
    function log:ResizeTree() end
    local function accept() fire("QuestStateChanged",quest,1) end
    fire("QuestStateChanged",quest,3)
    assert_eq(timer,nil,"no check on completion")
    log:OnTopLevelBtnCheck(button,button)
    assert_eq(log.tTreeQuestsById[3785],nil,"stock missed new episode")
    accept(); accept()
    log.ready=true
    timer.tick()
    assert_true(log.tTreeQuestsById[3785] and log.tTreeQuestsById[3889],"new and existing quests present")
    assert_eq(visits,2)
    accept(); timer.tick()
    log.tTreeQuestsById[3785]:Destroy()
    button.expanded=false
    accept(); timer.tick()
    button.expanded,quest.visible=true,false
    accept(); timer.tick()
    quest.visible,quest.active=true,false
    accept(); timer.tick()
    assert_eq(visits,2,"skip intact rows, collapsed groups, filtered and abandoned quests")
    quest.active=true
    accept(); fire("ChangeWorld")
    assert_eq(timer,nil,"cancel before leaving world")
    log.arLeftTreeMap.C34=nil
    accept(); timer.tick()
    assert_eq(redraws,1,"missing category restored")
    assert_eq(visits,3,"invalidated row replaced")
    tAddons.QuestLog=nil
    accept()
    assert_eq(timer,nil,"no stock log loaded")
end

-- #1032. Stock updates the sprite on its slow tick and rebuilds frames on option changes.
do
	local art = { left = -7, writes = 0 }
	function art:GetSprite() return self.sprite end
	function art:GetAnchorOffsets() return self.left, -78, 37, 64 end
	function art:SetAnchorOffsets(l, t, r, b)
		assert_eq(t, -78); assert_eq(r, 37); assert_eq(b, 64)
		self.left, self.writes = l, self.writes + 1
	end
	local frame = { wndAttachment = art }
	local hud = { luaUnitFrame = frame, ticks = 0 }
	function hud:OnSlowUpdate()
		self.ticks = self.ticks + 1
		self.luaUnitFrame.wndAttachment.sprite = self.sprite
	end
	tAddons.TargetFrame = hud
	fire("CharacterCreated")
	local hooked = hud.OnSlowUpdate
	fire("CharacterCreated")
	assert_eq(hud.OnSlowUpdate, hooked, "no second hook on relog")
	local function tick(sprite, expected)
		hud.sprite = "spr_TargetFrame_Frame" .. sprite
		local before = hud.ticks
		hud:OnSlowUpdate()
		assert_eq(hud.ticks, before + 1, "one stock tick")
		assert_eq(art.left, expected, sprite)
	end
	tick("FriendlyExileFlipped", -21)
	assert_eq(297 + 37 - art.left, 122 + (361 - 128), "fixed sprite edges fit")
	tick("FriendlyExileFlipped", -21)
	assert_eq(art.writes, 1, "no repeated layout")
	frame.bShowMaxShield = true
	tick("FriendlyExileFlipped", -7)
	frame.bShowMaxShield, frame.bShowMaxAbsorb = false, true
	tick("FriendlyDominionFlipped", -7)
	frame.bShowMaxAbsorb = false
	tick("FriendlyDominionFlipped", -21)
	tick("VehicleFlipped", -7)
	tick("FriendlyIconicExileFlipped", -7)
	tick("FriendlyExile", -7)
	hud.luaTargetFrame = frame
	hud.luaUnitFrame = { wndAttachment = { GetSprite = function() return "" end } }
	hud.sprite = "spr_TargetFrame_FrameFriendlyExileFlipped"
	art.sprite = hud.sprite
	hud:OnSlowUpdate()
	assert_eq(art.left, -7, "target frame untouched")
	hud.luaUnitFrame = frame
	art.left = -13
	tick("FriendlyExileFlipped", -13) -- leave a custom layout alone
	art.left = -7
	hud.luaUnitFrame = { wndAttachment = art }
	tick("FriendlyExileFlipped", -21)
end

-- #1101. A pooled ProgressBar can carry more HP than the next unit's entire health pool.
do
	local bar = { value = 30000, max = 30000, writes = 0 }
	function bar:GetProgress() return self.value end
	function bar:SetMax(n) self.max = n end
	function bar:SetProgress(n, speed)
		self.goal = math.min(n, self.max)
		self.speed = speed
		if not speed then
			self.value = self.goal
			self.writes = self.writes + 1
		end
	end
	local function frame(delta)
		bar:SetMax(654)
		bar:SetProgress(240, 654 * 4)
		bar.value = math.max(bar.goal, bar.value - bar.speed * delta)
	end
	frame(3)
	assert_true(bar.value > bar.max, "stock fill still over max after three seconds")
	bar.max, bar.value = 30000, 30000

	local unit = { hp = 654, max = 654 }
	function unit:IsValid() return true end
	function unit:GetId() return 9 end
	function unit:GetHealth() return self.hp end
	function unit:GetMaxHealth() return self.max end
	local plates = { arUnit2Nameplate = {} }
	function plates:OnUnitCreated(u)
		if u and not self.skip then
			self.arUnit2Nameplate[u:GetId()] = { unitOwner = u, strUnitType = self.kind, wnd = { healthBar = bar } }
		end
	end
	tAddons.Nameplates = plates
	fire("CharacterCreated")
	local hooked = plates.OnUnitCreated
	fire("CharacterCreated")
	assert_eq(plates.OnUnitCreated, hooked, "only one hook across relogs")
	plates:OnUnitCreated(unit)
	assert_eq(bar.value, 654, "reused bar starts at its new owner's health")
	frame(0.05)
	assert_true(bar.value < 654 and bar.value > 240, "the next hit still animates")
	frame(0.2)
	assert_eq(bar.value, 240, "overhead fill catches up to 240/654")

	unit.hp = 240
	bar.value = 30000
	plates:OnUnitCreated(unit)
	assert_eq(bar.value, 240, "already injured on arrival")
	bar.value = 500
	plates:OnUnitCreated(unit)
	assert_eq(bar.value, 500, "in-range progress left alone")
	bar.value = 30000
	plates.kind = "Simple"
	plates:OnUnitCreated(unit)
	plates.kind, unit.hp = nil, nil
	plates:OnUnitCreated(unit)
	unit.hp, unit.max = 240, 0
	plates:OnUnitCreated(unit)
	plates.arUnit2Nameplate, plates.skip, unit.max = {}, true, 654
	plates:OnUnitCreated(unit)
	plates:OnUnitCreated(nil)
	assert_eq(bar.writes, 2, "no writes for simple units, missing health or absent plates")
end

-- #1820. Camp Alpha staff have positive health but no maximum. Stock
-- checks for unequal values, including via a cached draw on the timer.
do
	local unit = {hp=1840, max=0, combat=false}
	function unit:IsValid() return true end
	function unit:GetHealth() return self.hp end
	function unit:GetMaxHealth() return self.max end
	function unit:IsInCombat() return self.combat end
	local bar = {}
	function bar:IsShown() return self.shown end
	function bar:Show(show) self.shown=show end
	local plate = {unitOwner=unit, strUnitType="Simple", eDisposition=2, wnd={health=bar}}
	local function draw(self,p)
		p.bShowHealth=p.bIsTarget or self.bShowHealthMain or
			(self.bShowHealthMainDamaged and unit:GetHealth() ~= unit:GetMaxHealth())
		bar:Show(p.bShowHealth)
	end
	local plates = {OnUnitCreated=function() end, bShowHealthMainDamaged=true, DrawHealth=draw}
	function plates:UpdateNameplateVisibility(p) draw(self,p) end
	tAddons.Nameplates=plates
	fire("CharacterCreated")
	local direct,timer=plates.DrawHealth,plates.UpdateNameplateVisibility
	fire("CharacterCreated")
	assert_eq(plates.DrawHealth,direct)
	assert_eq(plates.UpdateNameplateVisibility,timer)
	local function check(expected,reason)
		for _,fn in ipairs({direct,timer}) do
			fn(plates,plate)
			assert_eq(bar:IsShown(),expected,reason)
			assert_eq(plate.bShowHealth,expected,reason)
		end
	end
	check(false,"no damaged-only bar at 1840/0")
	plate.bIsTarget=true
	check(true,"target")
	plate.bIsTarget,unit.combat=false,true
	check(true,"combat")
	unit.combat,unit.max=false,2000
	check(true,"real damage")
	unit.max,plate.eDisposition=0,1
	check(true,"neutral")
	plate.eDisposition,plate.strUnitType=2,"NonPlayer"
	check(true,"ordinary NPC")
	plate.strUnitType,plates.bShowHealthMain="Simple",true
	check(true,"always show")
	plates.bShowHealthMain,plates.bShowHealthMainDamaged=false,false
	check(false,"never show")
end

-- #1130. Build 16042 has shared objectives SW of Tremor Ridge (WL2 9324)
-- and shared turn-ins at Emergency Station J-7 (WL2 12361).
do
	local modes = { Scaled=0, Panning=1, SuperPanning=2, World=3 }
	ZoneMapWindow = { CodeEnumDisplayMode=modes }
	Tooltip = { TooltipGenerateType_Default=1 }
	Window = { TPT_OnCursor=7 }
	GameLib = { GetZoneMap=function(world, zone, p)
		if world == 51 and p then return { id=zone == 99 and 2 or 1 } end
	end }
	local wnd = { mode=modes.Scaled, scale=1, x=3507.407, z=-4459.2773 }
	function wnd:GetDisplayMode() return self.mode end
	function wnd:GetWidth() return 800 end
	function wnd:GetHeight() return 500 end
	function wnd:WindowPointToClientPoint(x,y) return {x=x-100, y=y-50} end
	function wnd:GetWorldLocAtPoint(x,y)
		if not self.offMap then return {x=self.x+(x-400)*self.scale, z=self.z+(y-250)*self.scale} end
	end
	function wnd:SetTooltipType(kind) self.kind=kind end
	function wnd:SetTooltip(s) self.tip=s end
	local function pin(x,z,zone) return { nWorldId=51, nWorldZoneId=zone or 26, tIndicator={x=x,z=z} } end
	local function quest(title,active,...)
		local regions={...}
		return { IsActiveQuest=function() return active end, GetTitle=function() return title end,
			GetConLevel=function() return title == "Station" and 7 or 9 end,
			GetColoredDifficulty=function() return title == "Station" and 6 or 3 end,
			GetMapRegions=function() return regions end }
	end
	local shared=pin(wnd.x,wnd.z)
	local a=quest("A & <B>",true,shared,shared)
	local b=quest("C",false,shared)
	local quests={quest("Off map",true,pin(wnd.x,wnd.z,99)), a, quest("No indicator",true,{}), b}
	local map={wndZoneMap=wnd,idCurrentZone=1,bQuestTrackerByDistance=true,tToggledIcons={bTracked=true}}
	local reads=0
	function map:OnZoomChange() self.zooms=(self.zooms or 0)+1 end
	function map:AddQuestIndicators()
		if wnd.AddRegion then
			wnd:RemoveRegionByType(self.eObjectTypeQuest)
			for n,q in ipairs(quests) do
				for _,r in ipairs(q:GetMapRegions()) do
					wnd:AddRegion(self.eObjectTypeQuest,r.nWorldZoneId,r.tRegions,q,r.tIndicator,tostring(n),"QuestMarker")
				end
			end
		end
		self.tEpisodes={{GetTrackedQuests=function(_,_,byDistance)
			assert_true(byDistance)
			reads=reads+1
			return quests
		end}}
	end
	function map:OnGenerateTooltip(_,control)
		self.hovers=(self.hovers or 0)+1
		if self.fog then return end
		control:SetTooltipType(Window.TPT_OnCursor)
		control:SetTooltip(self.details or "<P>Existing map details</P>")
	end
	local function hover(dx,dy)
		map:OnGenerateTooltip(wnd,wnd,1,500+(dx or 0),300+(dy or 0))
		return wnd.tip
	end
	map:AddQuestIndicators()
	tAddons.ZoneMap=map
	fire("CharacterCreated")
	local hook=map.OnGenerateTooltip
	fire("CharacterCreated")
	assert_eq(map.OnGenerateTooltip,hook,"hook once across relogs")
	local stock="<P>Existing map details</P>"
	local tip=hover()
	assert_true(tip:find("#2",1,true) and tip:find("#4",1,true),"use stock numbers, including off-map quests")
	assert_true(tip:find("A &amp; &lt;B&gt;",1,true),"escape quest titles")
	assert_true(not tip:find("Off map",1,true),"ignore other zones")
	assert_eq(select(2,tip:gsub("#2","")),1,"deduplicate multiple objectives")
	assert_eq(tip:sub(-#stock),stock,"preserve the stock tooltip")
	assert_eq(map.hovers,1,"stock hover and highlights still run")
	local before=reads
	assert_eq(hover(22),stock,"outside pin width")
	assert_eq(hover(0,21),stock,"outside pin height")
	assert_eq(reads,before,"mouse motion does not rebuild the quest list")
	map.fog=true
	assert_true(hover():find("#4",1,true),"unexplored hex with no native tooltip")
	assert_eq(select(2,wnd.tip:gsub("%(9%)","")),2,"both levels available through fog")
	assert_eq(wnd.kind,Window.TPT_OnCursor)
	assert_eq(hover(100),"","clear a group on leaving its hit area even over fog")
	map.fog=false
	map.tToggledIcons.bTracked=false
	map:AddQuestIndicators()
	assert_eq(hover(),stock,"active quest only, repeated regions are not a stack")
	map.tToggledIcons.bTracked=true
	wnd.x,wnd.z=3355.2998,-4885.797
	quests={quest("Station",true,pin(wnd.x,wnd.z,1991)),quest("Nearby",true,pin(wnd.x+32,wnd.z,1991))}
	map:AddQuestIndicators()
	assert_true(hover():find("Nearby",1,true),"partially overlapping icons")
	map.details=stock..'<P>Quests</P><P>-   <T Font="Medium">Nearby <T TextColor="green">(9)</T></T></P><P>Path info</P>'
	local mixed=hover()
	local gap=string.char(194,160)
	assert_true(mixed:find('#1'..gap..'</T><T ',1,true),"added marker keeps one non-breaking gap")
	assert_true(mixed:find('#2'..gap..'</T><T ',1,true),"stock marker keeps the same gap")
	assert_true(mixed:find('Station <T Font="CRB_InterfaceMedium" TextColor="ffffd400">(7)</T>',1,true),
		"added row uses its own level and difficulty")
	assert_eq(select(2,mixed:gsub("%(9%)","")),1,"native level appears only once")
	assert_eq(select(2,mixed:gsub("Nearby","")),1,"one row even when the hex already names the quest")
	assert_true(mixed:find("#1",1,true)<mixed:find("#2",1,true),"keep marker order")
	assert_true(mixed:find('TextColor="green">(9)',1,true) and mixed:find("Path info",1,true),"keep native level and other details")
	map.details=nil
	wnd.mode,wnd.scale=modes.SuperPanning,0.5
	assert_eq(hover(),stock,"separated at higher zoom")
	wnd.mode,wnd.scale=modes.Panning,1
	assert_true(hover(32):find("Station",1,true),"hover either icon")
	wnd.mode=modes.World
	assert_eq(hover(),stock,"world view untouched")
	wnd.mode,wnd.offMap=modes.Scaled,true
	assert_eq(hover(),stock,"no world point")
	wnd.offMap=false
	quests={}
	map:AddQuestIndicators()
	assert_eq(hover(),stock,"untracked markers removed")
	-- Retest. Exercise native region drawing as well as the hover fallback.
	map.eObjectTypeQuest,map.eObjectTypeQuestNew=4,5
	map.tPOITypes={[5]={strSprite="QuestMarker"}}
	function wnd:RemoveRegionByType(kind)
		assert_eq(kind,4,"only quest indicators")
		self.drawn={}
	end
	function wnd:AddRegion(kind,zone,hexes,q,p,label,sprite)
		assert_eq(kind,4)
		assert_eq(sprite,"QuestMarker")
		table.insert(self.drawn,{zone=zone,hexes=hexes,quest=q,point=p,label=label})
	end
	local left,right=pin(wnd.x,wnd.z),pin(wnd.x,wnd.z)
	left.tIndicator.y,right.tIndicator.y=-989,-990
	left.tRegions,right.tRegions={1,2},{7,8}
	local other=pin(wnd.x,wnd.z,99)
	quests={quest("Off map",true,other),quest("Hounds",true,left,left),
		quest("No indicator",true,{}),quest("Deadstar",true,right)}
	map:AddQuestIndicators()
	assert_eq(#wnd.drawn,5,"retain every quest region")
	assert_eq(wnd.drawn[1].point,other.tIndicator,"other maps keep native coordinates")
	assert_eq(wnd.drawn[2].point.x,wnd.x-22,"first label left")
	assert_eq(wnd.drawn[3].point.x,wnd.x-22,"duplicate hex group takes one slot")
	assert_eq(wnd.drawn[4].point,nil,"region without an indicator is valid")
	assert_eq(wnd.drawn[5].point.x,wnd.x+22,"second label right")
	assert_eq(wnd.drawn[5].point.y,-990)
	assert_eq(wnd.drawn[5].point.z,wnd.z)
	assert_eq(wnd.drawn[5].hexes,right.tRegions)
	assert_eq(wnd.drawn[5].quest,quests[4])
	assert_eq(wnd.drawn[5].label,"4")
	assert_eq(left.tIndicator.x,wnd.x,"do not move navigation targets")
	assert_eq(right.tIndicator.x,wnd.x)
	map.fog=true
	for _,dx in ipairs({-39,0,39}) do
		local t=hover(dx)
		assert_true(t:find("#2",1,true) and t:find("#4",1,true),"both labels keep the grouped tooltip")
	end
	map.fog=false
	wnd.mode,wnd.scale=modes.SuperPanning,0.5
	map:OnZoomChange()
	assert_eq(wnd.drawn[5].point.x-wnd.drawn[2].point.x,22,"44 px apart after zoom")
	right.tIndicator.x=wnd.x+32
	map:AddQuestIndicators()
	assert_eq(wnd.drawn[5].point,right.tIndicator,"separate objectives return to their own pins")
	wnd.mode,wnd.scale=modes.Scaled,1
	map:OnZoomChange()
	assert_eq(wnd.drawn[5].point.x-wnd.drawn[2].point.x,44,"partial collision")
	assert_eq(wnd.drawn[2].point.x,wnd.x-6,"only move as far as needed")
	assert_eq(map.zooms,2,"preserve stock zoom handler")
	wnd.mode=modes.World
	map:OnZoomChange()
	assert_eq(wnd.drawn[2].point,left.tIndicator,"no nudges on world map")
	quests={}
	map:AddQuestIndicators()
	assert_eq(#wnd.drawn,0)
end

-- #1202. A surface copy uses just the table exit, retaining real quest
-- userdata, quest numbers, native underground hexes and the two map filters.
do
	local kind, current, quests = 3, 17, {}
	GameLib.CodeEnumMapOverlayType = {QuestObjective=kind}
	GameLib.GetCurrentZoneMap = function() return {id=current} end
	CColor = {new=function() return "white" end}
	local children = {[1773]={338,7}, [404]={7,0}, [81]={7,0}, [1838]={432,17}, [948]={421,17}, [1639]={440,5}, [2432]={397,27}, [666]={363,6}}
	GameLib.GetZoneMap = function(world, zone, point)
		assert_true(point and point.x, "GetZoneMap needs an indicator")
		local ids=children[zone]
		if ids then return {id=ids[1], parentZoneId=ids[2]} end
		return {id=17, parentZoneId=0}
	end
	local function makeQuest(zone,world,point)
		local q={state=1, regions={{nWorldId=world, nWorldZoneId=zone, tIndicator=point,
			tRegions={{x=745,y=501}}}}}
		function q:GetMapRegions() return self.regions end
		function q:GetState() return self.state end
	function q:GetId() return 4530 end
		function q:GetTitle() return "Survey" end
		function q:GetColoredDifficulty() return 3 end
		function q:GetConLevel() return 7 end
		function q:IsActiveQuest() return self.active end
		return q
	end
	local episodes={{GetTrackedQuests=function() return quests end}}
	local wnd={drawn={}}
	function wnd:GetDisplayMode() return ZoneMapWindow.CodeEnumDisplayMode.Scaled end
	function wnd:GetWidth() return 800 end
	function wnd:GetHeight() return 500 end
	function wnd:GetWorldLocAtPoint(x,y) return {x=x,z=y} end
	function wnd:RemoveRegionByType() self.drawn={} end
	function wnd:AddRegion(_,zone,hexes,q,point,n)
		table.insert(self.drawn,{zone=zone,hexes=hexes,q=q,point=point,n=n})
	end
	local map={idCurrentZone=current, wndZoneMap=wnd, tToggledIcons={bTracked=true},
		eObjectTypeQuest=4, eObjectTypeQuestNew=5, tPOITypes={[5]={strSprite="QuestMarker"}}}
	function map:OnGenerateTooltip() end
	function map:AddQuestIndicators()
		self.tEpisodes=episodes
		wnd:RemoveRegionByType()
		for n,q in ipairs(quests) do
			if q.active or self.tToggledIcons.bTracked then
				for _,r in pairs(q.regions) do
					wnd:AddRegion(4,r.nWorldZoneId,r.tRegions,q,r.tIndicator,tostring(n))
				end
			end
		end
	end
	local mini={wndMiniMap={},tToggledIcons={true,true}}
	function mini:OnQuestStateChanged()
		self.tEpisodeList=episodes
		self.wndMiniMap.drawn={}
	end
	function mini.wndMiniMap:AddObject(k,point,title,style,opts,hidden,q)
		assert_eq(k,kind)
		assert_eq(title,q:GetTitle())
		table.insert(self.drawn,{point=point,style=style,hidden=hidden,q=q})
	end
	tAddons.ZoneMap,tAddons.MiniMap=map,mini
	local q=makeQuest(948,51,{x=2964.4343,y=-815.1353,z=-4964.7778})
	quests={makeQuest(24,51,{x=3192,z=-4970}),q}
	map:AddQuestIndicators()
	mini:OnQuestStateChanged()
	fire("CharacterCreated")
	fire("CharacterCreated")
	local function check(n,icons)
		assert_eq(#wnd.drawn,n)
		assert_eq(#mini.wndMiniMap.drawn,icons)
	end
	local function refresh(id,n,icons)
		current,map.idCurrentZone=id,id
		map:AddQuestIndicators()
		mini:OnQuestStateChanged()
		check(n,icons)
	end
	check(3,1)
	local pin=wnd.drawn[3]
	assert_eq(pin.zone,24)
	assert_eq(pin.n,"2")
	assert_eq(pin.q,q)
	assert_eq(pin.hexes[1].x,745)
	assert_eq(pin.hexes[1].y,501)
	assert_eq(mini.wndMiniMap.drawn[1].q,q)
	assert_eq(mini.wndMiniMap.drawn[1].style.strIconEdge,"sprMM_SolidPathArrow")
	refresh(421,2,0)
	assert_eq(wnd.drawn[2].point,q.regions[1].tIndicator)
	assert_eq(wnd.drawn[2].hexes,q.regions[1].tRegions)
	refresh(17,3,1)
	map.tToggledIcons.bTracked,mini.tToggledIcons[1]=false,false
	refresh(17,0,0)
	q.active,mini.tToggledIcons[2]=true,false
	refresh(17,2,1)
	assert_true(mini.wndMiniMap.drawn[1].hidden)
	assert_eq(mini.wndMiniMap.drawn[1].style.strIconEdge,"sprMM_QuestArrowActivate")
	map.tToggledIcons.bTracked,mini.tToggledIcons=true,{true,true}
	local yeti=makeQuest(948,51,{x=2979,y=-819,z=-4976})
	yeti.regions[2]=yeti.regions[1]
	quests={q,yeti}
	refresh(17,5,2)
	assert_eq(mini.wndMiniMap.drawn[2].point.x,2964.4343)
	assert_true(wnd.drawn[2].point.x < 2964.4343 and wnd.drawn[5].point.x > 2964.4343)
	assert_eq(yeti.regions[1].tIndicator.x,2979)
	q.state=2
	quests={q}
	refresh(17,1,0)
	quests={}
	refresh(17,0,0)
	for _,row in ipairs({{1639,51,5,440,23812,1405.374,712,535},{2432,990,27,397,40142,673.2974,697,531}}) do
		quests={makeQuest(row[1],row[2],{x=100,z=100})}
		refresh(row[3],2,1)
		assert_eq(wnd.drawn[2].point.x,row[6],"WL2 "..row[5])
		assert_eq(wnd.drawn[2].hexes[1].x,row[7])
		assert_eq(wnd.drawn[2].hexes[1].y,row[8])
		refresh(row[4],1,0)
	end
	quests={makeQuest(666,22,{x=10,z=10})}
	refresh(6,1,0)
	quests={makeQuest(948,22,{x=10,z=10})}
	refresh(17,1,0)

	-- #1818. The Queen's Lair region is on the child map even though its
	-- indicator is at the entrance. Keep the second quest's turn-in intact.
	local queen=makeQuest(1773,22,{x=-2532.7876,y=-704.2404,z=-2663.9751})
	function queen:GetId() return 6894 end
	local discoveries=makeQuest(81,22,{x=-2944.312,y=-765.61,z=-2835.292})
	function discoveries:GetId() return 6908 end
	discoveries.state=2
	quests={queen,discoveries}
	refresh(7,3,0)
	assert_eq(wnd.drawn[2].point,discoveries.regions[1].tIndicator)
	assert_eq(wnd.drawn[2].n,"2")
	local entrance=wnd.drawn[3]
	assert_eq(entrance.q,queen)
	assert_eq(entrance.n,"1")
	assert_eq(entrance.zone,404)
	assert_eq(entrance.hexes[1].x,630)
	assert_eq(entrance.hexes[1].y,543)
	assert_eq(entrance.point.x,queen.regions[1].tIndicator.x)
	assert_eq(entrance.point.z,queen.regions[1].tIndicator.z)
	refresh(338,2,0)
	assert_eq(wnd.drawn[1].zone,1773)
	assert_eq(wnd.drawn[1].hexes,queen.regions[1].tRegions)
	refresh(7,3,0)
	map.tToggledIcons.bTracked=false
	refresh(7,0,0)
	map.tToggledIcons.bTracked=true
	queen.state=2
	refresh(7,2,0)
	quests={makeQuest(1773,22,queen.regions[1].tIndicator)}
	refresh(7,1,0)

	-- #1705. Alpha Strike loses its only surface region after entering the
	-- mine. A Call to Arm has only a basement region, even at pickup.
	local alpha=makeQuest(322,51,{x=3978.46,y=-1044.47,z=-3879.98})
	local arm=makeQuest(1838,51,{x=4129.49,y=-1074.91,z=-3548.04})
	function alpha:GetId() return 3939 end
	function arm:GetId() return 4294 end
	quests={alpha,arm}
	refresh(17,3,1)
	assert_eq(wnd.drawn[1].q,alpha)
	assert_eq(wnd.drawn[1].hexes,alpha.regions[1].tRegions)
	assert_eq(alpha.regions[1].tIndicator.x,3978.46)
	assert_eq(wnd.drawn[3].q,arm)
	assert_eq(wnd.drawn[3].zone,322)
	assert_eq(wnd.drawn[3].hexes[1].x,765)
	assert_eq(wnd.drawn[3].hexes[1].y,521)
	assert_eq(mini.wndMiniMap.drawn[1].point.z,-3863.0549)
	alpha.regions={}
	refresh(17,3,2)
	assert_eq(wnd.drawn[1].n,"1")
	assert_eq(wnd.drawn[3].n,"2")
	assert_true(wnd.drawn[1].point.x < 3965.9456 and wnd.drawn[3].point.x > 3965.9456)
	assert_eq(mini.wndMiniMap.drawn[1].point.x,3965.9456)
	assert_eq(mini.wndMiniMap.drawn[2].point.x,3965.9456)
	refresh(432,1,0)
	assert_eq(wnd.drawn[1].point,arm.regions[1].tIndicator)
	refresh(5,1,0)
	map.tToggledIcons.bTracked,mini.tToggledIcons[1]=false,false
	refresh(17,0,0)
	alpha.active=true
	refresh(17,1,1)
	assert_eq(mini.wndMiniMap.drawn[1].q,alpha)
	map.tToggledIcons.bTracked,mini.tToggledIcons[1]=true,true
	arm.regions[1].nWorldId=22
	refresh(17,2,1)
	assert_eq(mini.wndMiniMap.drawn[1].q,alpha)
	arm.regions[1].nWorldId=51
	alpha.state=2
	refresh(17,2,1)
	quests={alpha}
	refresh(17,0,0)
	quests={makeQuest(1838,51,{x=4129,z=-3548})}
	refresh(17,1,0)
end

-- #1794. The stock rapid callback clears the bar even when the client has
-- a good distance. A click should track the node without opening the dialog.
do
	PathMission = {PathMissionType_Explorer_Area=3, PathMissionType_Explorer_Vista=15}
	local target, popups, actions, hints, ticks, layouts = nil, 0, 0, 0, 0, 0
	GameLib.GetInteractHintArrowObject = function() return {objTarget=target} end
	GameLib.SetInteractHintArrowObject = function(pm) target=pm end
	PlayerPathLib = {PathAction=function() actions=actions+1 end}
	local function control(name)
		local c=make_window()
		function c:GetName() return name end
		function c:GetData() return self.pm end
		function c:Show(b) self.visible=b end
		function c:IsShown() return self.visible end
		function c:SetProgress(n) self.value=n end
		function c:EnableGlow(b) self.glow=b end
		return c
	end
	local arrow, row, ready = control("ListItemSubscreenBtn"), control("ListItemBigBtn"), control("ListItemCompleteBtn")
	local meter, bg = control("ListItemMeter"), control("ListItemMeterBG")
	local pm={kind=15, node={fRatio=-1,bCanPlace=false}}
	function pm:GetType() return self.kind end
	function pm:GetId() return 81 end
	function pm:IsComplete() return false end
	function pm:GetExplorerNodeInfo() return self.node end
	function pm:ShowHintArrow() hints=hints+1 end
	arrow.pm,row.pm,ready.pm=pm,pm,pm
	local tracker={tRapidDistanceChecks={}, bMinimizedActive=true,
		timerResizeDelay={Start=function() layouts=layouts+1 end}}
	function tracker:HelperMissionHasPriority(m) return m.kind==99 end
	function tracker:BuildMission(m)
		if self:HelperMissionHasPriority(m) then
			self.tRapidDistanceChecks[m:GetId()]={eType=m.kind,pmMission=m,
				wndListItemMeterBG=bg,wndListItemMeter=meter,wndListItemCompleteBtn=ready}
		end
	end
	function tracker:OnRapidDistanceCheckTimer()
		ticks=ticks+1
		bg:Show(false)
		meter:SetProgress(0)
		meter:EnableGlow(false)
		ready:Show(false)
	end
	function tracker:OnListItemSubscreenBtn(h,c) if h==c then popups=popups+1 end end
	function tracker:OnListItemHintArrow(h,c)
		if h~=c then return end
		if h.pm.node and h.pm.node.fRatio>1 then
			self.notified=true
			PlayerPathLib.PathAction()
		else
			h.pm:ShowHintArrow()
			GameLib.SetInteractHintArrowObject(h.pm)
		end
	end
	tAddons.PathTracker=tracker
	registered:HookFrames()
	registered:HookFrames()
	tracker:OnListItemSubscreenBtn(arrow,row)
	assert_eq(target,nil)
	tracker:OnListItemSubscreenBtn(arrow,arrow)
	assert_eq(popups,0,"vista stays in tracker")
	assert_eq(target,pm)
	assert_eq(tracker.bMinimizedActive,false)
	assert_true(tracker:HelperMissionHasPriority(pm))
	tracker:OnRapidDistanceCheckTimer()
	assert_true(bg.visible,"selected far node has an empty meter")
	assert_eq(meter.value,0)
	assert_eq(ready.visible,false)
	local initialLayouts=layouts
	pm.node.fRatio=0.45
	tracker:OnRapidDistanceCheckTimer()
	assert_eq(meter.value,0.45)
	assert_true(meter.glow)
	assert_eq(ticks,2,"one native callback per tick")
	assert_eq(layouts,initialLayouts,"distance changes do not trigger reflow")
	pm.node={fRatio=1,bCanPlace=true}
	tracker:OnRapidDistanceCheckTimer()
	assert_true(ready.visible)
	assert_eq(actions,0,"reaching the target does not place it")
	tracker:OnListItemHintArrow(ready,ready)
	assert_eq(actions,1,"explicit place at the exact boundary")
	pm.node={fRatio=1.32,bCanPlace=true}
	tracker:OnRapidDistanceCheckTimer()
	assert_eq(meter.value,1)
	tracker:OnListItemHintArrow(row,row)
	assert_eq(actions,1,"selecting a row never places")
	tracker:OnListItemHintArrow(ready,ready)
	assert_eq(actions,2)
	assert_true(tracker.notified,"ready button preserves native side effects")
	pm.node={fRatio=0.2,bCanPlace=false}
	tracker:OnListItemHintArrow(ready,ready)
	assert_eq(actions,2,"stale ready click after leaving range")
	tracker:OnRapidDistanceCheckTimer()
	assert_eq(ready.visible,false)
	assert_eq(meter.value,0.2)
	pm.node=nil
	tracker:OnListItemSubscreenBtn(arrow,arrow)
	assert_eq(popups,0,"lost node does not open a stale signal window")
	tracker:OnRapidDistanceCheckTimer()
	assert_eq(bg.visible,false)
	assert_eq(meter.value,0)
	assert_eq(tracker:HelperMissionHasPriority(pm),false)
	assert_true(layouts>initialLayouts)
	pm.kind,pm.node,target=3,{fRatio=0.03,bCanPlace=false},nil
	tracker:OnListItemHintArrow(row,row)
	assert_eq(target,pm,"area row selects its own node")
	assert_eq(hints,4,"one navigation request per selection")
	tracker:OnRapidDistanceCheckTimer()
	assert_eq(meter.value,0.03)
	target=nil
	assert_eq(tracker:HelperMissionHasPriority(pm),false,"selection follows hint target")
	pm.kind=99
	tracker:OnRapidDistanceCheckTimer()
	assert_eq(meter.value,0,"unrelated rapid entries keep their native result")
	tracker:OnListItemSubscreenBtn(arrow,arrow)
	assert_eq(popups,1,"other missions still open their own UI")
	assert_true(tracker:HelperMissionHasPriority(pm))
	tracker.tRapidDistanceChecks={}
	tracker:OnRapidDistanceCheckTimer()
	assert_eq(meter.value,0,"destroyed rows stay gone")
end

-- #1909. Repeat clicks must only page through the original notice. There is no
-- mission start, dig, hint arrow, or server interaction in this mock.
do
	local missions, path, episode = {}, 3, {}
	local function unit(kind, name, x)
		local u = {kind=kind, name=name, pos={x=x,y=0,z=0}}
		function u:IsValid() return not self.invalid end
		function u:GetType() return self.kind end
		function u:GetName() return self.name end
		function u:GetPosition() return self.pos end
		function u:IsDead() return self.dead end
		function u:GetPlayerPathType() return path end
		return u
	end
	local me = unit("Player","Explorer",0)
	GameLib.GetPlayerUnit = function() return me end
	PlayerPathLib = {PlayerPathType_Explorer=3, GetCurrentEpisode=function() return episode end}
	function episode:GetMissions() return missions end
	PathMission.PathMissionType_Explorer_ScavengerHunt = 13
	local names = {[31080]="Leona Kaspikan", [32976]="Miki (localisé)"}
	Creature_GetName = function(id) return names[id] end
	Apollo.GetString = function(key) return key end
	local function hunt(id)
		local m = {kind=13, giver=id, started=true, found=1, needed=3}
		function m:GetType() return self.kind end
		function m:IsStarted() return self.started end
		function m:IsComplete() return self.complete end
		function m:GetNumNeeded() return self.needed end
		function m:GetNumCompleted() return self.found end
		function m:GetExplorerHuntStartCreature() return self.giver end
		return m
	end
	local leona, miki = hunt(31080), hunt(32976)
	miki.needed, miki.found = 2, 0
	missions = {hunt(0), leona, miki}
	local button, notice, addon = {text="Close"}, {}, {}
	function button:SetText(value) self.text=value end
	function notice:IsValid() return not self.invalid end
	function notice:IsShown() return self.shown end
	function notice:FindChild(name) if name=="HuntNextBtn" then return button end end
	local opens=0
	function addon:DisplayExplorerHuntNotice(pm)
		opens=opens+1
		notice.shown,notice.mission=true,pm
	end
	addon.wndExplorerHuntNotice=notice
	tAddons.PathExplorerContent=addon
	local npc = unit("Simple",names[31080],10)
	-- The stock client delivered two events per left click on both givers.
	local function click(u)
		fire("GameClickUnit",u)
		fire("GameClickUnit",u)
	end
	leona.started=false
	click(npc)
	assert_eq(opens,0,"leave initial interaction to the client")
	leona.started=true
	click(npc)
	assert_eq(opens,1,"reopen active hunt at 10 metres")
	assert_eq(notice.mission,leona)
	assert_eq(button.text,"ExplorerMissions_NextClue","reset last page caption")
	click(npc)
	assert_eq(opens,1,"do not reset an open page")
	notice.shown=false
	local trader = unit("NonPlayer",names[32976],2)
	miki.started=false
	click(trader)
	assert_eq(opens,1,"leave Miki's first interaction to the client")
	miki.started=true
	click(trader)
	assert_eq(miki.found,0,"reopening Miki at 0/2 preserves progress")
	assert_eq(notice.mission,miki,"localised name selects the right giver")
	assert_eq(opens,2)
	notice.shown=false
	click(nil)
	click(unit("Player",names[31080],1))
	click(unit("NonPlayer","unrelated",1))
	npc.pos.y=1
	click(npc)
	npc.pos.y=0
	npc.invalid=true
	click(npc)
	npc.invalid=false
	me.dead=true
	click(npc)
	me.dead=false
	path=2
	click(npc)
	path=3
	leona.complete=true
	click(npc)
	leona.complete=false
	leona.found=3
	click(npc)
	leona.found=1
	notice.invalid=true
	click(npc)
	notice.invalid=false
	tAddons.PathExplorerContent=nil
	click(npc)
	tAddons.PathExplorerContent=addon
	episode=nil
	click(npc)
	assert_eq(opens,2,"ignore remote, unavailable, completed and unrelated interactions")
	assert_eq(leona.found,1,"no progress change")
end

print("NexusUIFixes.test.lua: " .. nAssertions .. " assertions passed")
