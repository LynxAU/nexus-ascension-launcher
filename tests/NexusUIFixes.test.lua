-- Standalone Lua 5.1 unit tests for addons/NexusUIFixes/NexusUIFixes.lua.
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

dofile("addons/NexusUIFixes/NexusUIFixes.lua")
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

print("NexusUIFixes.test.lua: " .. nAssertions .. " assertions passed")
