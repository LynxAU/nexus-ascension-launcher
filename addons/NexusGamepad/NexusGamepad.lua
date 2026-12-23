-- NexusGamepad: opt-in 3x4 controller crossbar HUD, Automatic Mouselook manager,
-- Stance/Potion flyouts, Vehicle crossbar swap, Free Cursor toggle, unlockable/moveable HUD panels,
-- and dynamic glyph badges.
--
--   /gamepad                   open the controller configuration window (also in Interface Menu as "Controller Mode")
--   /gamepad on|off            enable or disable controller HUD and automatic mouselook CVars cleanly
--   /gamepad xbox|ps|nintendo  switch controller button glyph style
--   /gamepad unlock|lock       unlock or lock controller HUD panels for dragging
--   /gamepad resethud          reset controller HUD positions to defaults (also /gamepad reset hud)
--   /gamepad reset             reset bindings to Standard defaults (/gamepad reset all for both)

require "Window"
require "Apollo"
require "GameLib"
require "ActionSetLib"

local NexusGamepad = {}

-----------------------------------------------------------------------------------------------
-- Pure helpers (no client API; directly unit-tested with Lua 5.1 outside the client)
-----------------------------------------------------------------------------------------------

local ktGlyphTables = {
	xbox = {
		A = "A", B = "B", X = "X", Y = "Y",
		LB = "LB", RB = "RB", LT = "LT", RT = "RT",
		L3 = "L3", R3 = "R3", View = "VIEW", Menu = "MENU", Touchpad = "VIEW",
		DUp = "D-UP", DDown = "D-DN", DLeft = "D-LT", DRight = "D-RT", Bar2 = "BAR2",
	},
	playstation = {
		A = "X", B = "O", X = "SQ", Y = "TR",
		LB = "L1", RB = "R1", LT = "L2", RT = "R2",
		L3 = "L3", R3 = "R3", View = "PAD", Menu = "OPT", Touchpad = "PAD",
		DUp = "D-UP", DDown = "D-DN", DLeft = "D-LT", DRight = "D-RT", Bar2 = "BAR2",
	},
	nintendo = {
		A = "B", B = "A", X = "Y", Y = "X",
		LB = "L", RB = "R", LT = "ZL", RT = "ZR",
		L3 = "L3", R3 = "R3", View = "-", Menu = "+", Touchpad = "-",
		DUp = "D-UP", DDown = "D-DN", DLeft = "D-LT", DRight = "D-RT", Bar2 = "BAR2",
	},
}

local ktStandardBindings = {
	las1 = "RT+X",
	las2 = "RT+Y",
	las3 = "RT+B",
	las4 = "RT+A",
	las5 = "LT+X",
	las6 = "LT+Y",
	las7 = "LT+B",
	las8 = "LT+A",
	innate = "DUp",
	potion = "DLeft",
	gadget = "DRight",
	quest_path = "DDown",
	interact = "X",
	jump = "A",
	dash = "B",
	vacuum = "Y",
	mount = "LT+DUp",
	path = "LT+DDown",
	target_enemy = "RB",
	target_friend = "LB",
	autorun = "L3",
	map = "View",
	menu = "Menu",
}

local ktEsoBindings = {
	las1 = "X",
	las2 = "Y",
	las3 = "B",
	las4 = "RB",
	las5 = "Bar2+X",
	las6 = "Bar2+Y",
	las7 = "Bar2+B",
	las8 = "Bar2+RB",
	innate = "RT+A",
	potion = "LT+X",
	gadget = "LT+Y",
	quest_path = "LT+B",
	interact = "DDown",
	jump = "A",
	dash = "RT+B",
	vacuum = "DRight",
	mount = "DUp",
	path = "LT+A",
	target_enemy = "LB",
	target_friend = "RT+LB",
	autorun = "L3",
	map = "View",
	menu = "Menu",
}

local ktActionOrder = {
	{ id = "las1", label = "LAS Ability 1" },
	{ id = "las2", label = "LAS Ability 2" },
	{ id = "las3", label = "LAS Ability 3" },
	{ id = "las4", label = "LAS Ability 4" },
	{ id = "las5", label = "LAS Ability 5" },
	{ id = "las6", label = "LAS Ability 6" },
	{ id = "las7", label = "LAS Ability 7" },
	{ id = "las8", label = "LAS Ability 8" },
	{ id = "innate", label = "Class Innate / Hold: Stance" },
	{ id = "potion", label = "Medishot / Hold: Potions" },
	{ id = "gadget", label = "Gadget" },
	{ id = "quest_path", label = "Quest [T] / Path" },
	{ id = "interact", label = "Interact [F]" },
	{ id = "jump", label = "Jump" },
	{ id = "dash", label = "Directional Dash" },
	{ id = "vacuum", label = "Vacuum Loot [V]" },
	{ id = "mount", label = "Mount" },
	{ id = "path", label = "Path Action" },
	{ id = "target_enemy", label = "Target Enemy" },
	{ id = "target_friend", label = "Target Friendly / Hold: Self" },
	{ id = "autorun", label = "Toggle Auto-Run" },
	{ id = "map", label = "Zone / World Map" },
	{ id = "menu", label = "System Menu / Hold: /gamepad" },
}

local ktCycleChords = {
	"X", "Y", "B", "A", "LB", "RB",
	"RT+X", "RT+Y", "RT+B", "RT+A",
	"LT+X", "LT+Y", "LT+B", "LT+A",
	"DUp", "DLeft", "DRight", "DDown",
	"LT+DUp", "LT+DDown", "L3", "View", "Menu",
}

local ktControllerCVars = {
	{ name = "player.mouseLookWhileIdle", value = true },
	{ name = "player.mouseLookWhileMoving", value = true },
	{ name = "player.mouseLookWhileCombat", value = true },
	{ name = "player.mouseLookWhilePositionalAOESpell", value = true },
	{ name = "player.directionalDashBackward", value = true },
	{ name = "player.doubleTapToDash", value = true },
	{ name = "player.showDoubleTapToDash", value = true },
	{ name = "spell.useButtonDownForAbilities", value = true },
	{ name = "spell.holdToContinueCasting", value = true },
}

-- Canonical moveable Controller HUD elements (Left = LT/L2/ZL LAS 5-8, Center = Core, Right = RT/R2/ZR LAS 1-4)
local ktHudElementDefs = {
	{
		key = "left_cluster",
		form = "NexusGamepadLeftClusterForm",
		field = "wndLeftCluster",
		wmName = "Controller HUD - Left (LT)",
		side = "left",
		anchors = { fLeft = 0.5, fTop = 1, fRight = 0.5, fBottom = 1 },
		offsets = { nLeft = -416, nTop = -202, nRight = -184, nBottom = -36 },
		slotNames = { "Slot_las5", "Slot_las6", "Slot_las7", "Slot_las8" },
	},
	{
		key = "center_cluster",
		form = "NexusGamepadCenterClusterForm",
		field = "wndCenterCluster",
		wmName = "Controller HUD - Center Core",
		side = "center",
		anchors = { fLeft = 0.5, fTop = 1, fRight = 0.5, fBottom = 1 },
		offsets = { nLeft = -120, nTop = -202, nRight = 120, nBottom = -36 },
		slotNames = { "Slot_innate", "Slot_potion", "Slot_gadget", "Slot_quest_path" },
	},
	{
		key = "right_cluster",
		form = "NexusGamepadRightClusterForm",
		field = "wndRightCluster",
		wmName = "Controller HUD - Right (RT)",
		side = "right",
		anchors = { fLeft = 0.5, fTop = 1, fRight = 0.5, fBottom = 1 },
		offsets = { nLeft = 184, nTop = -202, nRight = 416, nBottom = -36 },
		slotNames = { "Slot_las1", "Slot_las2", "Slot_las3", "Slot_las4" },
	},
	{
		key = "utility_bar",
		form = "NexusGamepadUtilityBarForm",
		field = "wndUtilityBar",
		wmName = "Controller HUD - Utility Legend",
		side = "bottom",
		anchors = { fLeft = 0.5, fTop = 1, fRight = 0.5, fBottom = 1 },
		offsets = { nLeft = -400, nTop = -26, nRight = 400, nBottom = -4 },
	},
	{
		key = "vehicle_bar",
		form = "NexusGamepadVehicleBarForm",
		field = "wndVehicleBarForm",
		wmName = "Controller HUD - Vehicle Bar",
		side = "center",
		anchors = { fLeft = 0.5, fTop = 1, fRight = 0.5, fBottom = 1 },
		offsets = { nLeft = -240, nTop = -166, nRight = 240, nBottom = -66 },
		slotNames = {
			"VehicleSlot1", "VehicleSlot2", "VehicleSlot3",
			"VehicleSlot4", "VehicleSlot5", "VehicleSlot6",
			"VehicleDismount",
		},
	},
	{
		key = "free_cursor",
		form = "NexusGamepadFreeCursorForm",
		field = "wndFreeCursor",
		wmName = "Controller HUD - Free Cursor Banner",
		side = "top",
		anchors = { fLeft = 0.5, fTop = 0, fRight = 0.5, fBottom = 0 },
		offsets = { nLeft = -210, nTop = 28, nRight = 210, nBottom = 64 },
	},
}

local ktHudDefByKey = {}
for _, def in ipairs(ktHudElementDefs) do
	ktHudDefByKey[def.key] = def
end

local kstrFreeCursorActiveText = "FREE CURSOR  -  Right Stick moves pointer  |  Hold R3 or ESC to resume camera"
local kstrFreeCursorUnlockText = "HUD UNLOCKED  -  Drag panels to move  |  /gamepad lock or ESC to lock"

-- Win32 VK_F13..VK_F24 delivered to Apollo SystemKeyDown handler
local kVK_F13 = 124
local kVK_F14 = 125
local kVK_F15 = 126
local kVK_F16 = 127
local kVK_F17 = 128
local kVK_F19 = 130
local kVK_F20 = 131
local kVK_F21 = 132
local kVK_F22 = 133
local kVK_F23 = 134
local kVK_F24 = 135

local function NormalizeGlyphStyle(style)
	style = tostring(style or "xbox"):lower()
	if style == "ps" or style == "ps4" or style == "ps5" then style = "playstation" end
	if ktGlyphTables[style] then return style end
	return "xbox"
end

local function NormalizePreset(preset)
	preset = tostring(preset or "standard"):lower()
	if preset == "eso" then return "eso" end
	if preset == "custom" then return "custom" end
	return "standard"
end

local function DefaultBindings(preset)
	local src = NormalizePreset(preset) == "eso" and ktEsoBindings or ktStandardBindings
	local copy = {}
	for k, v in pairs(src) do copy[k] = v end
	return copy
end

local function GlyphInfo(style, token)
	local tbl = ktGlyphTables[NormalizeGlyphStyle(style)]
	return tbl[token] or token
end

local function FormatChord(style, chord)
	if not chord or chord == "" then return "" end
	local tbl = ktGlyphTables[NormalizeGlyphStyle(style)]
	local parts = {}
	for part in tostring(chord):gmatch("[^+]+") do
		parts[#parts + 1] = tbl[part] or part
	end
	return table.concat(parts, "+")
end

-- Extract just the final button token from a chord like "RT+X" -> "X" (used when diamond header already shows RT/LT)
local function ShortSlotGlyph(style, chord, stripTriggerPrefix)
	if not chord or chord == "" then return "" end
	if stripTriggerPrefix then
		local tail = chord:match("([^+]+)$")
		return GlyphInfo(style, tail or chord)
	end
	return FormatChord(style, chord)
end

-- Return the shared modifier prefix (e.g. "LT", "RT", "LB", "RB") if every slot in tSlotIds uses "PREFIX+KEY"
local function CommonChordPrefix(tBindings, tSlotIds)
	if type(tBindings) ~= "table" or type(tSlotIds) ~= "table" or #tSlotIds == 0 then
		return nil
	end
	local strPrefix = nil
	for _, id in ipairs(tSlotIds) do
		local chord = tBindings[id]
		if type(chord) ~= "string" then return nil end
		local p, tail = chord:match("^([^+]+)%+([^+]+)$")
		if not p or not tail then return nil end
		if strPrefix == nil then
			strPrefix = p
		elseif strPrefix ~= p then
			return nil
		end
	end
	return strPrefix
end

local function IsFiniteNumber(v)
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function SanitizeSavedPosition(tPos, def)
	if type(tPos) ~= "table" or type(def) ~= "table" then return nil end
	local nLeft = tPos.nLeft
	local nTop = tPos.nTop
	local nRight = tPos.nRight
	local nBottom = tPos.nBottom
	if not (IsFiniteNumber(nLeft) and IsFiniteNumber(nTop) and IsFiniteNumber(nRight) and IsFiniteNumber(nBottom)) then
		return nil
	end
	local fLeft = IsFiniteNumber(tPos.fLeft) and tPos.fLeft or def.anchors.fLeft
	local fTop = IsFiniteNumber(tPos.fTop) and tPos.fTop or def.anchors.fTop
	local fRight = IsFiniteNumber(tPos.fRight) and tPos.fRight or def.anchors.fRight
	local fBottom = IsFiniteNumber(tPos.fBottom) and tPos.fBottom or def.anchors.fBottom
	if fLeft < 0 or fLeft > 1 or fTop < 0 or fTop > 1 or fRight < 0 or fRight > 1 or fBottom < 0 or fBottom > 1 then
		return nil
	end
	if fLeft == fRight and (nRight - nLeft) < 20 then return nil end
	if fTop == fBottom and (nBottom - nTop) < 12 then return nil end
	return {
		fLeft = fLeft,
		fTop = fTop,
		fRight = fRight,
		fBottom = fBottom,
		nLeft = nLeft,
		nTop = nTop,
		nRight = nRight,
		nBottom = nBottom,
	}
end

local function ClampAnchorOffsets(fLeft, fTop, fRight, fBottom, nLeft, nTop, nRight, nBottom, nScreenW, nScreenH)
	if not (IsFiniteNumber(fLeft) and IsFiniteNumber(fTop) and IsFiniteNumber(fRight) and IsFiniteNumber(fBottom)
		and IsFiniteNumber(nLeft) and IsFiniteNumber(nTop) and IsFiniteNumber(nRight) and IsFiniteNumber(nBottom)) then
		return nLeft, nTop, nRight, nBottom, false
	end
	if not (IsFiniteNumber(nScreenW) and IsFiniteNumber(nScreenH)) or nScreenW < 320 or nScreenH < 200 then
		return nLeft, nTop, nRight, nBottom, false
	end

	local x1 = fLeft * nScreenW + nLeft
	local y1 = fTop * nScreenH + nTop
	local x2 = fRight * nScreenW + nRight
	local y2 = fBottom * nScreenH + nBottom
	local w = x2 - x1
	local h = y2 - y1

	local maxX1 = math.max(0, nScreenW - w)
	local maxY1 = math.max(0, nScreenH - h)
	local cx1 = math.max(0, math.min(x1, maxX1))
	local cy1 = math.max(0, math.min(y1, maxY1))
	local dx = cx1 - x1
	local dy = cy1 - y1

	if math.abs(dx) < 0.5 and math.abs(dy) < 0.5 then
		return nLeft, nTop, nRight, nBottom, false
	end

	local cl = math.floor(nLeft + dx + 0.5)
	local ct = math.floor(nTop + dy + 0.5)
	local cr = math.floor(nRight + dx + 0.5)
	local cb = math.floor(nBottom + dy + 0.5)
	return cl, ct, cr, cb, true
end

local function AnchorsDifferFromDefault(pos, def)
	if type(pos) ~= "table" or type(def) ~= "table" then return false end
	return math.abs(pos.fLeft - def.anchors.fLeft) > 0.001
		or math.abs(pos.fTop - def.anchors.fTop) > 0.001
		or math.abs(pos.fRight - def.anchors.fRight) > 0.001
		or math.abs(pos.fBottom - def.anchors.fBottom) > 0.001
		or math.abs(pos.nLeft - def.offsets.nLeft) >= 1
		or math.abs(pos.nTop - def.offsets.nTop) >= 1
		or math.abs(pos.nRight - def.offsets.nRight) >= 1
		or math.abs(pos.nBottom - def.offsets.nBottom) >= 1
end

-- Export pure helpers for offline unit tests
NexusGamepad.NormalizeGlyphStyle = NormalizeGlyphStyle
NexusGamepad.NormalizePreset = NormalizePreset
NexusGamepad.DefaultBindings = DefaultBindings
NexusGamepad.GlyphInfo = GlyphInfo
NexusGamepad.FormatChord = FormatChord
NexusGamepad.ShortSlotGlyph = ShortSlotGlyph
NexusGamepad.CommonChordPrefix = CommonChordPrefix
NexusGamepad.IsFiniteNumber = IsFiniteNumber
NexusGamepad.SanitizeSavedPosition = SanitizeSavedPosition
NexusGamepad.ClampAnchorOffsets = ClampAnchorOffsets
NexusGamepad.ActionOrder = ktActionOrder
NexusGamepad.ControllerCVars = ktControllerCVars
NexusGamepad.HudElementDefs = ktHudElementDefs

-----------------------------------------------------------------------------------------------
-- Addon lifecycle
-----------------------------------------------------------------------------------------------

function NexusGamepad:new(o)
	o = o or {}
	setmetatable(o, self)
	self.__index = self
	return o
end

function NexusGamepad:Init()
	Apollo.RegisterAddon(self, true, "Controller Mode", { "ActionBarFrame", "PathFrame" })
end

function NexusGamepad:OnLoad()
	self.bEnabled = true
	self.bShowUtilityBar = true
	self.bHudUnlocked = false
	self.bFreeCursorActive = false
	self.bInVehicle = false
	self.bClampingMove = false
	self.strGlyphs = "xbox"
	self.strPreset = "standard"
	self.tBindings = DefaultBindings("standard")
	self.tSavedCVars = nil
	self.tForcedCVars = nil
	self.tPlayerCVars = nil
	self.tOrigResourceAnchors = nil
	self.tHudPositions = {}
	self.tWmUnlocked = {}
	self.tHudWindowsByKey = {}
	self.tHudKeyByWindow = {}
	self.nSelectedConfigRow = 1
	self.nSelectedFlyoutRow = 1
	self.strFlyoutMode = nil

	self:LoadLauncherConfig()

	self.xmlDoc = XmlDoc.CreateFromFile("NexusGamepad.xml")
	self.xmlDoc:RegisterCallback("OnDocumentReady", self)
end

function NexusGamepad:LoadLauncherConfig()
	local lc = _G.NexusGamepad_LauncherConfig
	if type(lc) ~= "table" then return end
	if lc.enabled ~= nil then self.bEnabled = (lc.enabled == true) end
	if lc.showUtilityBar ~= nil then self.bShowUtilityBar = (lc.showUtilityBar == true) end
	if type(lc.glyphs) == "string" then self.strGlyphs = NormalizeGlyphStyle(lc.glyphs) end
	if type(lc.preset) == "string" then self.strPreset = NormalizePreset(lc.preset) end
	if type(lc.bindings) == "table" then
		self.tBindings = DefaultBindings(self.strPreset)
		for k, v in pairs(lc.bindings) do
			if type(k) == "string" and type(v) == "string" and v ~= "" then
				self.tBindings[k] = v
			end
		end
	end
end

function NexusGamepad:CloneSavedHudPositions()
	if type(self.tHudPositions) ~= "table" then return nil end
	local tOut = {}
	local bAny = false
	for _, def in ipairs(ktHudElementDefs) do
		local clean = SanitizeSavedPosition(self.tHudPositions[def.key], def)
		if clean then
			tOut[def.key] = clean
			bAny = true
		end
	end
	return bAny and tOut or nil
end

function NexusGamepad:OnSave(eLevel)
	if eLevel ~= GameLib.CodeEnumAddonSaveLevel.Account then return end
	self:CaptureHudPositions()
	return {
		strGlyphs = self.strGlyphs,
		strPreset = self.strPreset,
		bEnabled = self.bEnabled,
		bShowUtilityBar = self.bShowUtilityBar,
		tCustomBindings = self.strPreset == "custom" and self.tBindings or nil,
		tSavedCVars = self.tSavedCVars,
		tForcedCVars = self.tForcedCVars,
		tPlayerCVars = self.tPlayerCVars,
		tHudPositions = self:CloneSavedHudPositions(),
	}
end

function NexusGamepad:OnRestore(eLevel, tData)
	if eLevel ~= GameLib.CodeEnumAddonSaveLevel.Account or type(tData) ~= "table" then return end
	if type(tData.tSavedCVars) == "table" then
		self.tSavedCVars = tData.tSavedCVars
	end
	if type(tData.tForcedCVars) == "table" then
		self.tForcedCVars = tData.tForcedCVars
	end
	if type(tData.tPlayerCVars) == "table" then
		self.tPlayerCVars = tData.tPlayerCVars
	end
	if tData.strPreset == "custom" and type(tData.tCustomBindings) == "table" then
		self.strPreset = "custom"
		for k, v in pairs(tData.tCustomBindings) do
			if type(k) == "string" and type(v) == "string" and v ~= "" then
				self.tBindings[k] = v
			end
		end
	end
	if type(tData.tHudPositions) == "table" then
		self.tHudPositions = {}
		for _, def in ipairs(ktHudElementDefs) do
			local clean = SanitizeSavedPosition(tData.tHudPositions[def.key], def)
			if clean then
				self.tHudPositions[def.key] = clean
			end
		end
	end
	if type(_G.NexusGamepad_LauncherConfig) ~= "table" then
		if tData.bEnabled ~= nil then self.bEnabled = (tData.bEnabled == true) end
		if type(tData.strGlyphs) == "string" then self.strGlyphs = NormalizeGlyphStyle(tData.strGlyphs) end
		if tData.bShowUtilityBar ~= nil then self.bShowUtilityBar = (tData.bShowUtilityBar == true) end
	end
	if self.wndLeftCluster and self.wndLeftCluster.IsValid and self.wndLeftCluster:IsValid() then
		self:ApplyHudPositions()
		self:RefreshCrossbarBadges()
		self:RefreshConfigControls()
	end
end

function NexusGamepad:OnDocumentReady()
	if self.xmlDoc == nil then return end

	self.tHudWindowsByKey = {}
	self.tHudKeyByWindow = {}
	for _, def in ipairs(ktHudElementDefs) do
		local wnd = Apollo.LoadForm(self.xmlDoc, def.form, "FixedHudStratumHigh", self)
		self[def.field] = wnd
		self.tHudWindowsByKey[def.key] = wnd
		if wnd then
			self.tHudKeyByWindow[wnd] = def.key
			wnd:Show(false, true)
		end
	end

	self.wndFlyout = Apollo.LoadForm(self.xmlDoc, "NexusGamepadFlyoutForm", "FixedHudStratumHigh", self)
	self.wndConfig = Apollo.LoadForm(self.xmlDoc, "NexusGamepadConfigForm", nil, self)

	self.wndFlyout:Show(false, true)
	self.wndConfig:Show(false, true)

	self.wndGroup2Label = self.wndLeftCluster:FindChild("Group2Label")
	self.wndLeftDragText = self.wndLeftCluster:FindChild("DragHandleText")
	self.wndGroup3Label = self.wndCenterCluster:FindChild("Group3Label")
	self.wndGroup1Label = self.wndRightCluster:FindChild("Group1Label")
	self.wndRightDragText = self.wndRightCluster:FindChild("DragHandleText")
	self.wndUtilityStrip = self.wndUtilityBar:FindChild("UtilityStrip")
	self.wndUtilityText = self.wndUtilityBar:FindChild("UtilityText")
	self.wndVehicleBar = self.wndVehicleBarForm:FindChild("VehicleBarContainer")
	self.wndFreeCursorLabel = self.wndFreeCursor:FindChild("FreeCursorLabel")

	self.wndEnableHudBtn = self.wndConfig:FindChild("EnableHudBtn")
	self.wndShowUtilityBtn = self.wndConfig:FindChild("ShowUtilityBtn")
	self.wndUnlockHudBtn = self.wndConfig:FindChild("UnlockHudBtn")
	self.wndResetHudPosBtn = self.wndConfig:FindChild("ResetHudPosBtn")
	self.wndBindingList = self.wndConfig:FindChild("BindingList")
	self.wndConfigStatus = self.wndConfig:FindChild("ConfigStatus")
	self.wndApplyKeybindsBtn = self.wndConfig:FindChild("ApplyKeybindsBtn")

	Apollo.RegisterEventHandler("ActionBarLoaded", "OnDeferredLayout", self)
	Apollo.RegisterEventHandler("CharacterCreated", "OnCharacterCreated", self)
	Apollo.RegisterEventHandler("PlayerChanged", "OnDeferredLayout", self)
	Apollo.RegisterEventHandler("PlayerLevelChange", "OnDeferredLayout", self)
	Apollo.RegisterEventHandler("ResolutionChanged", "OnDeferredLayout", self)
	Apollo.RegisterEventHandler("ApplicationWindowSizeChanged", "OnDeferredLayout", self)
	Apollo.RegisterEventHandler("OptionsUpdated_HUDPreferences", "OnDeferredLayout", self)
	Apollo.RegisterEventHandler("UnitEnteredCombat", "OnUnitCombatStateChanged", self)
	Apollo.RegisterEventHandler("UnitExitedCombat", "OnUnitCombatStateChanged", self)
	Apollo.RegisterEventHandler("ShowActionBarShortcut", "OnShowActionBarShortcut", self)
	Apollo.RegisterEventHandler("InteractiveUnitChanged", "OnInteractiveUnitChanged", self)
	Apollo.RegisterEventHandler("SystemKeyDown", "OnSystemKeyDown", self)
	Apollo.RegisterEventHandler("InterfaceMenuListHasLoaded", "OnInterfaceMenuListHasLoaded", self)
	Apollo.RegisterEventHandler("WindowManagementReady", "OnWindowManagementReady", self)
	Apollo.RegisterEventHandler("WindowManagementUpdate", "OnWindowManagementUpdate", self)
	Apollo.RegisterEventHandler("NexusGamepad_Toggle", "OnConfigure", self)

	Apollo.RegisterSlashCommand("gamepad", "OnSlashCommand", self)
	Apollo.RegisterSlashCommand("gp", "OnSlashCommand", self)

	self.timerLayout = ApolloTimer.Create(0.15, false, "ApplyHudState", self)
	self.timerLayout:Stop()

	self:ApplyHudPositions()
	self:ApplyAllHudLockStates()
	self:OnWindowManagementReady()
	self:OnInterfaceMenuListHasLoaded()
	self:RefreshCrossbarBadges()
	self:RefreshConfigControls()

	if GameLib.GetPlayerUnit() ~= nil then
		self:OnCharacterCreated()
	end
end

function NexusGamepad:OnConfigure()
	self:ToggleConfigWindow()
end

function NexusGamepad:OnInterfaceMenuListHasLoaded()
	Event_FireGenericEvent("InterfaceMenuList_NewAddOn", "Controller Mode",
		{ "NexusGamepad_Toggle", "", "Icon_Windows32_UI_CRB_InterfaceMenu_Options" })
end

function NexusGamepad:OnCharacterCreated()
	if self.bEnabled then
		self:ApplyControllerCVars()
	end
	self:OnDeferredLayout()
end

function NexusGamepad:OnDeferredLayout()
	self:ApplyHudState()
	if self.timerLayout then
		self.timerLayout:Stop()
		self.timerLayout:Start()
	end
end

-- Show(false) hides an invoked InterruptControl form but leaves its ID in
-- the client's mouse-look interruption set. Close only the form we own.
local function CloseInterruptForm(wnd)
	if wnd and wnd:IsValid() and wnd:IsShown() then wnd:Close() end
end

function NexusGamepad:OnUnitCombatStateChanged(unit)
	pcall(function()
		if unit == GameLib.GetPlayerUnit() then
			self:OnDeferredLayout()
			if unit:IsInCombat() then
				CloseInterruptForm(self.wndFlyout)
			end
		end
	end)
end

-----------------------------------------------------------------------------------------------
-- HUD Positioning, Unlock/Lock & WildStar WindowManagement Integration
-----------------------------------------------------------------------------------------------

local function SetWindowVisible(wnd, bShow)
	if wnd and wnd.IsValid and wnd:IsValid() then
		wnd:Show(bShow, true)
	end
end

function NexusGamepad:GetScreenDimensions()
	local nW, nH = nil, nil
	pcall(function()
		if Apollo and Apollo.GetDisplaySize then
			local tSize = Apollo.GetDisplaySize()
			if type(tSize) == "table" and IsFiniteNumber(tSize.nWidth) and IsFiniteNumber(tSize.nHeight) then
				nW, nH = tSize.nWidth, tSize.nHeight
			end
		end
		if (not nW or not nH) and Apollo and Apollo.GetScreenSize then
			local sw, sh = Apollo.GetScreenSize()
			if IsFiniteNumber(sw) and IsFiniteNumber(sh) then
				nW, nH = sw, sh
			end
		end
	end)
	return nW, nH
end

function NexusGamepad:ReadWindowPosition(wnd, def)
	if not (wnd and wnd.IsValid and wnd:IsValid()) then return nil end
	local fLeft, fTop, fRight, fBottom = def.anchors.fLeft, def.anchors.fTop, def.anchors.fRight, def.anchors.fBottom
	if wnd.GetAnchorPoints then
		local ok, fl, ft, fr, fb = pcall(function() return wnd:GetAnchorPoints() end)
		if ok and IsFiniteNumber(fl) and IsFiniteNumber(ft) and IsFiniteNumber(fr) and IsFiniteNumber(fb) then
			fLeft, fTop, fRight, fBottom = fl, ft, fr, fb
		end
	end
	if not wnd.GetAnchorOffsets then return nil end
	local ok, nLeft, nTop, nRight, nBottom = pcall(function() return wnd:GetAnchorOffsets() end)
	if not (ok and IsFiniteNumber(nLeft) and IsFiniteNumber(nTop) and IsFiniteNumber(nRight) and IsFiniteNumber(nBottom)) then
		return nil
	end
	return {
		fLeft = fLeft,
		fTop = fTop,
		fRight = fRight,
		fBottom = fBottom,
		nLeft = nLeft,
		nTop = nTop,
		nRight = nRight,
		nBottom = nBottom,
	}
end

function NexusGamepad:ApplyPositionToWindow(wnd, pos)
	if not (wnd and wnd.IsValid and wnd:IsValid() and type(pos) == "table") then return pos end
	local nScreenW, nScreenH = self:GetScreenDimensions()
	local cl, ct, cr, cb = ClampAnchorOffsets(
		pos.fLeft, pos.fTop, pos.fRight, pos.fBottom,
		pos.nLeft, pos.nTop, pos.nRight, pos.nBottom,
		nScreenW, nScreenH
	)
	local prevClamping = self.bClampingMove
	self.bClampingMove = true
	pcall(function()
		if wnd.SetAnchorPoints then
			wnd:SetAnchorPoints(pos.fLeft, pos.fTop, pos.fRight, pos.fBottom)
		end
		if wnd.SetAnchorOffsets then
			wnd:SetAnchorOffsets(cl, ct, cr, cb)
		end
	end)
	self.bClampingMove = prevClamping
	return {
		fLeft = pos.fLeft,
		fTop = pos.fTop,
		fRight = pos.fRight,
		fBottom = pos.fBottom,
		nLeft = cl,
		nTop = ct,
		nRight = cr,
		nBottom = cb,
	}
end

function NexusGamepad:ApplyHudPositions()
	if type(self.tHudWindowsByKey) ~= "table" then return end
	local nScreenW, nScreenH = self:GetScreenDimensions()
	for _, def in ipairs(ktHudElementDefs) do
		local wnd = self.tHudWindowsByKey[def.key]
		if wnd and wnd.IsValid and wnd:IsValid() then
			local saved = SanitizeSavedPosition(self.tHudPositions and self.tHudPositions[def.key], def)
			if saved then
				self.tHudPositions[def.key] = self:ApplyPositionToWindow(wnd, saved)
			else
				local current = self:ReadWindowPosition(wnd, def)
				if current then
					local cl, ct, cr, cb, bClamped = ClampAnchorOffsets(
						current.fLeft, current.fTop, current.fRight, current.fBottom,
						current.nLeft, current.nTop, current.nRight, current.nBottom,
						nScreenW, nScreenH
					)
					if bClamped then
						local prevClamping = self.bClampingMove
						self.bClampingMove = true
						pcall(function() wnd:SetAnchorOffsets(cl, ct, cr, cb) end)
						self.bClampingMove = prevClamping
					end
				end
			end
		end
	end
end

function NexusGamepad:CaptureHudPositions()
	if type(self.tHudWindowsByKey) ~= "table" then return end
	if type(self.tHudPositions) ~= "table" then self.tHudPositions = {} end
	local nScreenW, nScreenH = self:GetScreenDimensions()
	for _, def in ipairs(ktHudElementDefs) do
		local wnd = self.tHudWindowsByKey[def.key]
		local pos = self:ReadWindowPosition(wnd, def)
		if pos then
			local cl, ct, cr, cb = ClampAnchorOffsets(
				pos.fLeft, pos.fTop, pos.fRight, pos.fBottom,
				pos.nLeft, pos.nTop, pos.nRight, pos.nBottom,
				nScreenW, nScreenH
			)
			pos.nLeft, pos.nTop, pos.nRight, pos.nBottom = cl, ct, cr, cb
			if self.tHudPositions[def.key] ~= nil or AnchorsDifferFromDefault(pos, def) then
				self.tHudPositions[def.key] = pos
			end
		end
	end
end

function NexusGamepad:OnHudElementMoved(wndHandler)
	if self.bClampingMove or not wndHandler then return end
	local key = self.tHudKeyByWindow and self.tHudKeyByWindow[wndHandler]
	if not key then return end
	local def = ktHudDefByKey[key]
	if not def then return end

	local pos = self:ReadWindowPosition(wndHandler, def)
	if not pos then return end

	local nScreenW, nScreenH = self:GetScreenDimensions()
	local cl, ct, cr, cb, bClamped = ClampAnchorOffsets(
		pos.fLeft, pos.fTop, pos.fRight, pos.fBottom,
		pos.nLeft, pos.nTop, pos.nRight, pos.nBottom,
		nScreenW, nScreenH
	)
	if bClamped and wndHandler.SetAnchorOffsets then
		self.bClampingMove = true
		pcall(function() wndHandler:SetAnchorOffsets(cl, ct, cr, cb) end)
		self.bClampingMove = false
	end

	pos.nLeft, pos.nTop, pos.nRight, pos.nBottom = cl, ct, cr, cb
	if type(self.tHudPositions) ~= "table" then self.tHudPositions = {} end
	self.tHudPositions[key] = pos
end

function NexusGamepad:ApplyHudElementLockState(strKey)
	local def = ktHudDefByKey[strKey]
	local wnd = self.tHudWindowsByKey and self.tHudWindowsByKey[strKey]
	if not (def and wnd and wnd.IsValid and wnd:IsValid()) then return end

	local bUnlocked = (self.bHudUnlocked == true) or (self.tWmUnlocked and self.tWmUnlocked[strKey] == true)
	if wnd.SetStyle then
		wnd:SetStyle("Moveable", bUnlocked)
		wnd:SetStyle("IgnoreMouse", not bUnlocked)
	end
	local overlay = wnd:FindChild("DragOverlay")
	if overlay then
		SetWindowVisible(overlay, bUnlocked)
	end
	if def.slotNames then
		for _, slotName in ipairs(def.slotNames) do
			local slot = wnd:FindChild(slotName)
			local btn = slot and slot:FindChild("ActionBtn")
			if btn and btn.SetStyle then
				btn:SetStyle("IgnoreMouse", bUnlocked)
			end
		end
	end
end

function NexusGamepad:ApplyAllHudLockStates()
	for _, def in ipairs(ktHudElementDefs) do
		self:ApplyHudElementLockState(def.key)
	end
end

function NexusGamepad:UpdateFreeCursorBanner(bInvokeOnShow)
	if not (self.wndFreeCursor and self.wndFreeCursor.IsValid and self.wndFreeCursor:IsValid()) then return end
	if not self.bEnabled then
		self.bFreeCursorActive = false
		CloseInterruptForm(self.wndFreeCursor)
		return
	end

	local bWmFreeCursor = self.tWmUnlocked and self.tWmUnlocked.free_cursor == true
	if self.bFreeCursorActive then
		if self.wndFreeCursorLabel then
			self.wndFreeCursorLabel:SetText(kstrFreeCursorActiveText)
		end
		if bInvokeOnShow and self.wndFreeCursor.Invoke then
			self.wndFreeCursor:Invoke()
		else
			self.wndFreeCursor:Show(true, true)
		end
	elseif self.bHudUnlocked or bWmFreeCursor then
		if self.wndFreeCursorLabel then
			self.wndFreeCursorLabel:SetText(kstrFreeCursorUnlockText)
		end
		if bInvokeOnShow and self.wndFreeCursor.Invoke then
			self.wndFreeCursor:Invoke()
		else
			self.wndFreeCursor:Show(true, true)
		end
	else
		CloseInterruptForm(self.wndFreeCursor)
	end
end

function NexusGamepad:SetHudUnlocked(bUnlocked)
	self.bHudUnlocked = (bUnlocked == true)
	if not self.bHudUnlocked then
		self.tWmUnlocked = {}
		self:CaptureHudPositions()
	end
	self:ApplyAllHudLockStates()
	self:UpdateFreeCursorBanner(self.bHudUnlocked)
	if self.wndUnlockHudBtn and self.wndUnlockHudBtn.IsValid and self.wndUnlockHudBtn:IsValid() then
		self.wndUnlockHudBtn:SetCheck(self.bHudUnlocked)
	end
	if self.wndConfigStatus and self.wndConfigStatus.IsValid and self.wndConfigStatus:IsValid() then
		if self.bHudUnlocked then
			self.wndConfigStatus:SetText("HUD unlocked: drag any controller panel, then lock when done.")
		else
			self.wndConfigStatus:SetText("HUD locked and panel positions saved.")
		end
	end
end

function NexusGamepad:ResetHudPositions()
	self.tHudPositions = {}
	for _, def in ipairs(ktHudElementDefs) do
		local wnd = self.tHudWindowsByKey and self.tHudWindowsByKey[def.key]
		if wnd and wnd.IsValid and wnd:IsValid() then
			self:ApplyPositionToWindow(wnd, {
				fLeft = def.anchors.fLeft,
				fTop = def.anchors.fTop,
				fRight = def.anchors.fRight,
				fBottom = def.anchors.fBottom,
				nLeft = def.offsets.nLeft,
				nTop = def.offsets.nTop,
				nRight = def.offsets.nRight,
				nBottom = def.offsets.nBottom,
			})
		end
	end
	if self.wndConfigStatus and self.wndConfigStatus.IsValid and self.wndConfigStatus:IsValid() then
		self.wndConfigStatus:SetText("Reset all controller HUD positions to defaults.")
	end
end

function NexusGamepad:OnWindowManagementReady()
	if type(self.tHudWindowsByKey) ~= "table" then return end
	for _, def in ipairs(ktHudElementDefs) do
		local wnd = self.tHudWindowsByKey[def.key]
		if wnd and wnd.IsValid and wnd:IsValid() then
			Event_FireGenericEvent("WindowManagementRegister", {
				strName = def.wmName,
				nSaveVersion = 1,
			})
			Event_FireGenericEvent("WindowManagementAdd", {
				wnd = wnd,
				strName = def.wmName,
			})
		end
	end
end

function NexusGamepad:OnWindowManagementUpdate(tSettings)
	if type(tSettings) ~= "table" or not tSettings.wnd then return end
	local key = self.tHudKeyByWindow and self.tHudKeyByWindow[tSettings.wnd]
	if not key then return end

	local bMoveable = false
	if tSettings.bMoveable ~= nil then
		bMoveable = (tSettings.bMoveable == true)
	elseif tSettings.wnd.IsStyleOn then
		local ok, val = pcall(function() return tSettings.wnd:IsStyleOn("Moveable") end)
		if ok then bMoveable = (val == true) end
	end

	if type(self.tWmUnlocked) ~= "table" then self.tWmUnlocked = {} end
	self.tWmUnlocked[key] = bMoveable
	self:ApplyHudElementLockState(key)
	if key == "free_cursor" then
		self:UpdateFreeCursorBanner(false)
	end
	self:OnHudElementMoved(tSettings.wnd)
end

-----------------------------------------------------------------------------------------------
-- HUD visibility, g_wndActionBarResources preservation & CVar management
-----------------------------------------------------------------------------------------------

-- tSavedCVars: the player's own values (restored when Controller Mode is turned off; NexusMouseLook reads them).
-- tForcedCVars: what Controller Mode last wrote. A switch that no longer matches was changed by the player in
-- Options, so it becomes theirs (tPlayerCVars) and is never forced again until Controller Mode is turned off.
-- Without this, every login re-forced all nine switches over the player's Options choices.
function NexusGamepad:CaptureAndApplyCVars()
	pcall(function()
		if type(self.tSavedCVars) ~= "table" then
			self.tSavedCVars = {}
			for _, item in ipairs(ktControllerCVars) do
				self.tSavedCVars[item.name] = Apollo.GetConsoleVariable(item.name)
			end
			self.tForcedCVars = {}
			self.tPlayerCVars = {}
		end
		if type(self.tForcedCVars) ~= "table" then self.tForcedCVars = {} end
		if type(self.tPlayerCVars) ~= "table" then self.tPlayerCVars = {} end
		for _, item in ipairs(ktControllerCVars) do
			local name = item.name
			local cur = Apollo.GetConsoleVariable(name)
			local forced = self.tForcedCVars[name]
			if not self.tPlayerCVars[name] and forced ~= nil and cur ~= nil and cur ~= forced then
				self.tPlayerCVars[name] = true
				self.tForcedCVars[name] = nil
			end
			if self.tPlayerCVars[name] then
				if cur ~= nil then self.tSavedCVars[name] = cur end
			else
				Apollo.SetConsoleVariable(name, item.value)
				self.tForcedCVars[name] = item.value
			end
		end
	end)
end

function NexusGamepad:ApplyControllerCVars()
	self:CaptureAndApplyCVars()
end

function NexusGamepad:RestoreSavedCVars()
	if type(self.tSavedCVars) ~= "table" then return end
	pcall(function()
		local tForced = type(self.tForcedCVars) == "table" and self.tForcedCVars or {}
		local tPlayer = type(self.tPlayerCVars) == "table" and self.tPlayerCVars or {}
		for _, item in ipairs(ktControllerCVars) do
			local orig = self.tSavedCVars[item.name]
			local cur = Apollo.GetConsoleVariable(item.name)
			local bChangedByPlayer = tPlayer[item.name] or (tForced[item.name] ~= nil and cur ~= nil and cur ~= tForced[item.name])
			if orig ~= nil and not bChangedByPlayer then
				Apollo.SetConsoleVariable(item.name, orig)
			end
		end
		self.tSavedCVars = nil
		self.tForcedCVars = nil
		self.tPlayerCVars = nil
	end)
end

function NexusGamepad:ApplyHudState()
	if not (self.wndLeftCluster and self.wndLeftCluster.IsValid and self.wndLeftCluster:IsValid()) then return end

	if self.bEnabled then
		self:ApplyHudPositions()
		SetWindowVisible(self.wndUtilityBar, self.bShowUtilityBar)

		pcall(function()
			local abf = Apollo.GetAddon("ActionBarFrame")
			if abf then
				SetWindowVisible(abf.wndMain, false)
				SetWindowVisible(abf.wndArt, false)
				SetWindowVisible(abf.wndShadow, false)
				SetWindowVisible(abf.wndBar2, false)
				SetWindowVisible(abf.wndBar3, false)
				SetWindowVisible(abf.wndMountFlyout, false)
				SetWindowVisible(abf.wndPotionFlyout, false)
			end
			local pf = Apollo.GetAddon("PathFrame")
			if pf then
				SetWindowVisible(pf.wndMain, false)
			end
			local res = _G.g_wndActionBarResources
			if res and res.IsValid and res:IsValid() then
				if not self.tOrigResourceAnchors then
					self.tOrigResourceAnchors = { res:GetAnchorOffsets() }
				end
				local l, _, r, _ = res:GetAnchorOffsets()
				res:Show(true, true)
				res:SetAnchorOffsets(l, -315, r, -205)
			end
		end)

		local bInVehicle = false
		pcall(function()
			local u = GameLib.GetPlayerUnit()
			bInVehicle = (u ~= nil and u:IsInVehicle())
		end)
		self:SetVehicleMode(bInVehicle)
		self:ApplyAllHudLockStates()
		self:UpdateFreeCursorBanner(false)
	else
		self.bHudUnlocked = false
		self.bFreeCursorActive = false
		self.tWmUnlocked = {}
		self:ApplyAllHudLockStates()
		SetWindowVisible(self.wndLeftCluster, false)
		SetWindowVisible(self.wndCenterCluster, false)
		SetWindowVisible(self.wndRightCluster, false)
		SetWindowVisible(self.wndUtilityBar, false)
		SetWindowVisible(self.wndVehicleBarForm, false)
		CloseInterruptForm(self.wndFreeCursor)
		CloseInterruptForm(self.wndFlyout)

		pcall(function()
			local res = _G.g_wndActionBarResources
			if res and res.IsValid and res:IsValid() and self.tOrigResourceAnchors then
				res:SetAnchorOffsets(unpack(self.tOrigResourceAnchors))
			end
			local abf = Apollo.GetAddon("ActionBarFrame")
			if abf and abf.RedrawBarVisibility then
				abf:RedrawBarVisibility()
			end
			local pf = Apollo.GetAddon("PathFrame")
			if pf and pf.DrawPathAbilityList then
				pf:DrawPathAbilityList()
			end
		end)
	end
end

function NexusGamepad:SetVehicleMode(bVehicle)
	self.bInVehicle = (bVehicle == true)
	local bShowClusters = self.bEnabled and (not self.bInVehicle)
	local bShowVehicle = self.bEnabled and self.bInVehicle
	SetWindowVisible(self.wndLeftCluster, bShowClusters)
	SetWindowVisible(self.wndCenterCluster, bShowClusters)
	SetWindowVisible(self.wndRightCluster, bShowClusters)
	SetWindowVisible(self.wndVehicleBarForm, bShowVehicle)
end

function NexusGamepad:OnShowActionBarShortcut(eWhichBar, bIsVisible)
	pcall(function()
		if ActionSetLib and ActionSetLib.CodeEnumShortcutSet and eWhichBar == ActionSetLib.CodeEnumShortcutSet.VehicleBar then
			if self.bEnabled then
				self:SetVehicleMode(bIsVisible == true)
			end
		end
	end)
end

-----------------------------------------------------------------------------------------------
-- Badges, Interact Prompt Override & Tooltips
-----------------------------------------------------------------------------------------------

local ktRightSlotIds = { "las1", "las2", "las3", "las4" }
local ktLeftSlotIds = { "las5", "las6", "las7", "las8" }
local ktCoreSlotIds = { "innate", "potion", "gadget", "quest_path" }

function NexusGamepad:RefreshCrossbarBadges()
	if not (self.wndLeftCluster and self.wndLeftCluster.IsValid and self.wndLeftCluster:IsValid()) then return end
	local s = self.strGlyphs
	local b = self.tBindings

	local strLeftPrefix = CommonChordPrefix(b, ktLeftSlotIds)
	local strRightPrefix = CommonChordPrefix(b, ktRightSlotIds)

	local bStripLeft = false
	local bStripRight = false

	if self.strPreset == "eso" then
		if self.wndGroup2Label then self.wndGroup2Label:SetText("BAR 2 (5-8)") end
		if self.wndGroup1Label then self.wndGroup1Label:SetText("LAS 1-4") end
		if self.wndLeftDragText then self.wndLeftDragText:SetText("DRAG: LEFT (BAR 2)") end
		if self.wndRightDragText then self.wndRightDragText:SetText("DRAG: RIGHT (LAS 1-4)") end
	else
		if strLeftPrefix then
			local strLeftGlyph = GlyphInfo(s, strLeftPrefix)
			if self.wndGroup2Label then self.wndGroup2Label:SetText(strLeftGlyph .. "  LAS 5-8") end
			if self.wndLeftDragText then self.wndLeftDragText:SetText("DRAG: LEFT (" .. strLeftGlyph .. ")") end
			bStripLeft = true
		else
			if self.wndGroup2Label then self.wndGroup2Label:SetText("LAS 5-8") end
			if self.wndLeftDragText then self.wndLeftDragText:SetText("DRAG: LEFT (LAS 5-8)") end
		end

		if strRightPrefix then
			local strRightGlyph = GlyphInfo(s, strRightPrefix)
			if self.wndGroup1Label then self.wndGroup1Label:SetText(strRightGlyph .. "  LAS 1-4") end
			if self.wndRightDragText then self.wndRightDragText:SetText("DRAG: RIGHT (" .. strRightGlyph .. ")") end
			bStripRight = true
		else
			if self.wndGroup1Label then self.wndGroup1Label:SetText("LAS 1-4") end
			if self.wndRightDragText then self.wndRightDragText:SetText("DRAG: RIGHT (LAS 1-4)") end
		end
	end

	-- Left cluster: LAS 5-8 (LT / L2 / ZL)
	for _, id in ipairs(ktLeftSlotIds) do
		local slot = self.wndLeftCluster:FindChild("Slot_" .. id)
		if slot then
			local badge = slot:FindChild("BadgeText")
			if badge then badge:SetText(ShortSlotGlyph(s, b[id], bStripLeft)) end
		end
	end

	-- Right cluster: LAS 1-4 (RT / R2 / ZR)
	for _, id in ipairs(ktRightSlotIds) do
		local slot = self.wndRightCluster and self.wndRightCluster:FindChild("Slot_" .. id)
		if slot then
			local badge = slot:FindChild("BadgeText")
			if badge then badge:SetText(ShortSlotGlyph(s, b[id], bStripRight)) end
		end
	end

	-- Center cluster: Core 4 (Innate, Potion, Gadget, Quest/Path)
	for _, id in ipairs(ktCoreSlotIds) do
		local slot = self.wndCenterCluster and self.wndCenterCluster:FindChild("Slot_" .. id)
		if slot then
			local badge = slot:FindChild("BadgeText")
			if badge then badge:SetText(FormatChord(s, b[id])) end
		end
	end

	-- Vehicle badges
	if self.wndVehicleBar then
		local tVeh = {
			{ name = "VehicleSlot1", chord = "RT+X" },
			{ name = "VehicleSlot2", chord = "RT+Y" },
			{ name = "VehicleSlot3", chord = "RT+B" },
			{ name = "VehicleSlot4", chord = "RT+A" },
			{ name = "VehicleSlot5", chord = "LT+X" },
			{ name = "VehicleSlot6", chord = "LT+Y" },
		}
		for _, item in ipairs(tVeh) do
			local vslot = self.wndVehicleBar:FindChild(item.name)
			if vslot and vslot:FindChild("BadgeText") then
				vslot:FindChild("BadgeText"):SetText(FormatChord(s, item.chord))
			end
		end
		local vExit = self.wndVehicleBar:FindChild("VehicleDismount")
		if vExit and vExit:FindChild("BadgeText") then
			vExit:FindChild("BadgeText"):SetText("HOLD " .. GlyphInfo(s, "B"))
		end
	end

	if self.wndUtilityText then
		local strLegend = string.format("[%s] Jump   [%s] Dash   [%s] Interact   [%s] Loot   [%s] Target   [%s] Map   [Hold %s] /gamepad",
			FormatChord(s, b.jump),
			FormatChord(s, b.dash),
			FormatChord(s, b.interact),
			FormatChord(s, b.vacuum),
			FormatChord(s, b.target_enemy),
			FormatChord(s, b.map),
			GlyphInfo(s, "Menu"))
		self.wndUtilityText:SetText(strLegend)
	end
end

function NexusGamepad:OnInteractiveUnitChanged(unitArg, strArg)
	if not self.bEnabled or unitArg == nil or strArg == nil then return end
	pcall(function()
		local hud = Apollo.GetAddon("HUDInteract")
		if hud and hud.wndMain and hud.wndMain:IsValid() and hud.wndMain:IsShown() then
			local strGlyph = FormatChord(self.strGlyphs, self.tBindings.interact)
			local lbl = hud.wndMain:FindChild("AlertItemKeybindText") or hud.wndMain:FindChild("AlertItemKeybind")
			if lbl then lbl:SetText(strGlyph) end
		end
	end)
end

function NexusGamepad:OnGenerateTooltip(wndControl, wndHandler, eType, arg1, arg2)
	pcall(function()
		if Tooltip == nil then return end
		if (eType == Tooltip.TooltipGenerateType_ItemInstance or eType == Tooltip.TooltipGenerateType_ItemData)
			and Tooltip.GetItemTooltipForm then
			Tooltip.GetItemTooltipForm(self, wndControl, arg1, {})
		elseif eType == Tooltip.TooltipGenerateType_Spell and Tooltip.GetSpellTooltipForm then
			Tooltip.GetSpellTooltipForm(self, wndControl, arg1)
		elseif eType == Tooltip.TooltipGenerateType_GameCommand or eType == Tooltip.TooltipGenerateType_Macro
			or eType == Tooltip.TooltipGenerateType_PetCommand then
			local xml = XmlDoc.new()
			xml:AddLine(tostring(arg2 or arg1 or ""))
			wndControl:SetTooltipDoc(xml)
		end
	end)
end

-----------------------------------------------------------------------------------------------
-- Free Cursor, Flyouts & Bridge Virtual Keys (F13-F24)
-----------------------------------------------------------------------------------------------

function NexusGamepad:ToggleFreeCursor()
	if not (self.wndFreeCursor and self.wndFreeCursor:IsValid()) then return end
	self.bFreeCursorActive = not self.bFreeCursorActive
	self:UpdateFreeCursorBanner(self.bFreeCursorActive)
end

function NexusGamepad:OnFreeCursorClosed()
	if self.bFreeCursorActive then
		self.bFreeCursorActive = false
	elseif self.bHudUnlocked then
		self:SetHudUnlocked(false)
		return
	end
	self:UpdateFreeCursorBanner(false)
end

function NexusGamepad:OpenStanceFlyout()
	if not self.wndFlyout or not self.wndFlyout:IsValid() then return end
	local bInCombat = false
	pcall(function()
		local u = GameLib.GetPlayerUnit()
		bInCombat = u ~= nil and u:IsInCombat()
	end)
	if bInCombat then return end

	if self.wndFlyout:IsShown() and self.strFlyoutMode == "stance" then
		CloseInterruptForm(self.wndFlyout)
		return
	end

	local wndList = self.wndFlyout:FindChild("FlyoutList")
	wndList:DestroyChildren()
	self.wndFlyout:FindChild("FlyoutTitle"):SetText("Select Class Stance")
	self.strFlyoutMode = "stance"
	self.nSelectedFlyoutRow = 1

	local nCount = 0
	pcall(function()
		local tInnate = GameLib.GetClassInnateAbilitySpells()
		if tInnate and tInnate.tSpells then
			local nStance = 0
			for idx, splObj in pairs(tInnate.tSpells) do
				if idx % 2 == 1 then
					nStance = nStance + 1
					nCount = nCount + 1
					local wndRow = Apollo.LoadForm(self.xmlDoc, "FlyoutOptionItem", wndList, self)
					wndRow:SetText("  " .. (splObj:GetName() or ("Stance " .. nStance)))
					wndRow:SetData({ kind = "stance", value = nStance })
				end
			end
		end
	end)

	if nCount == 0 then return end
	wndList:ArrangeChildrenVert(Window.CodeEnumArrangeOrigin.LeftOrTop)
	self.wndFlyout:Invoke()
end

function NexusGamepad:OpenPotionFlyout()
	if not self.wndFlyout or not self.wndFlyout:IsValid() then return end
	local bInCombat = false
	pcall(function()
		local u = GameLib.GetPlayerUnit()
		bInCombat = u ~= nil and u:IsInCombat()
	end)
	if bInCombat then return end

	if self.wndFlyout:IsShown() and self.strFlyoutMode == "potion" then
		CloseInterruptForm(self.wndFlyout)
		return
	end

	local wndList = self.wndFlyout:FindChild("FlyoutList")
	wndList:DestroyChildren()
	self.wndFlyout:FindChild("FlyoutTitle"):SetText("Select Medishot")
	self.strFlyoutMode = "potion"
	self.nSelectedFlyoutRow = 1

	local tSeen = {}
	pcall(function()
		local unitPlayer = GameLib.GetPlayerUnit()
		local tItems = unitPlayer and unitPlayer:IsValid() and unitPlayer:GetInventoryItems() or {}
		for _, tEntry in pairs(tItems) do
			local item = tEntry and tEntry.itemInBag
			if item and item:GetItemCategory() == 48 then
				local id = item:GetItemId()
				if not tSeen[id] then
					tSeen[id] = { item = item, count = item:GetStackCount() }
				else
					tSeen[id].count = tSeen[id].count + item:GetStackCount()
				end
			end
		end
	end)

	local nCount = 0
	for id, info in pairs(tSeen) do
		nCount = nCount + 1
		local wndRow = Apollo.LoadForm(self.xmlDoc, "FlyoutOptionItem", wndList, self)
		wndRow:SetText(string.format("  %s (%d)", info.item:GetName() or "Medishot", info.count))
		wndRow:SetData({ kind = "potion", value = id })
	end

	if nCount == 0 then return end
	wndList:ArrangeChildrenVert(Window.CodeEnumArrangeOrigin.LeftOrTop)
	self.wndFlyout:Invoke()
end

function NexusGamepad:OnFlyoutPick(wndHandler)
	local data = wndHandler and wndHandler:GetData()
	CloseInterruptForm(self.wndFlyout)
	if type(data) ~= "table" then return end
	pcall(function()
		if data.kind == "stance" then
			GameLib.SetCurrentClassInnateAbilityIndex(data.value)
		elseif data.kind == "potion" then
			GameLib.SetShortcutPotion(data.value)
		end
	end)
end

function NexusGamepad:OnFlyoutClosed()
	self.strFlyoutMode = nil
end

function NexusGamepad:OnSystemKeyDown(iKey)
	if not self.bEnabled and iKey ~= kVK_F23 then return end

	if iKey == kVK_F19 then
		pcall(function()
			if GameLib.GetTargetUnit and GameLib.GetTargetUnit() ~= nil then
				GameLib.SetTargetUnit(nil)
			end
		end)
	elseif iKey == kVK_F20 then
		self:OpenStanceFlyout()
	elseif iKey == kVK_F21 then
		self:ToggleFreeCursor()
	elseif iKey == kVK_F22 then
		pcall(function()
			if GameLib.GetTargetUnit and GameLib.GetTargetUnit() ~= nil then
				GameLib.SetTargetUnit(nil)
			end
		end)
	elseif iKey == kVK_F23 then
		self:ToggleConfigWindow()
	elseif iKey == kVK_F24 then
		self:OpenPotionFlyout()
	elseif iKey == kVK_F13 or iKey == kVK_F14 then
		self:StepFocusedList(iKey == kVK_F13 and -1 or 1)
	elseif iKey == kVK_F15 or iKey == kVK_F16 then
		if self.wndConfig and self.wndConfig:IsShown() then
			self:CycleSelectedBinding(iKey == kVK_F15 and -1 or 1)
		end
	elseif iKey == kVK_F17 then
		self:ActivateFocusedListItem()
	end
end

function NexusGamepad:StepFocusedList(nDelta)
	if self.wndFlyout and self.wndFlyout:IsShown() then
		local rows = self.wndFlyout:FindChild("FlyoutList"):GetChildren()
		if #rows == 0 then return end
		self.nSelectedFlyoutRow = ((self.nSelectedFlyoutRow - 1 + nDelta) % #rows) + 1
		self:HighlightListRow(rows, self.nSelectedFlyoutRow)
		return
	end
	if self.wndConfig and self.wndConfig:IsShown() then
		local rows = self.wndBindingList:GetChildren()
		if #rows == 0 then return end
		self.nSelectedConfigRow = ((self.nSelectedConfigRow - 1 + nDelta) % #rows) + 1
		self:HighlightListRow(rows, self.nSelectedConfigRow)
		if self.wndBindingList.EnsureChildVisible then
			pcall(function() self.wndBindingList:EnsureChildVisible(rows[self.nSelectedConfigRow]) end)
		end
	end
end

function NexusGamepad:HighlightListRow(rows, nActiveIdx)
	for i, row in ipairs(rows) do
		row:SetBGColor(i == nActiveIdx and "FF2FE0D4" or "ffffffff")
	end
end

function NexusGamepad:ActivateFocusedListItem()
	if self.wndFlyout and self.wndFlyout:IsShown() then
		local rows = self.wndFlyout:FindChild("FlyoutList"):GetChildren()
		local active = rows[self.nSelectedFlyoutRow]
		if active then self:OnFlyoutPick(active) end
		return
	end
	if self.wndConfig and self.wndConfig:IsShown() then
		self:CycleSelectedBinding(1)
	end
end

function NexusGamepad:CycleSelectedBinding(nDelta)
	local entry = ktActionOrder[self.nSelectedConfigRow]
	if not entry then return end
	local current = self.tBindings[entry.id] or ""
	local curIdx = 1
	for i, chord in ipairs(ktCycleChords) do
		if chord == current then curIdx = i break end
	end
	local nextIdx = ((curIdx - 1 + nDelta) % #ktCycleChords) + 1
	self.strPreset = "custom"
	self.tBindings[entry.id] = ktCycleChords[nextIdx]
	self:RefreshCrossbarBadges()
	self:RefreshConfigControls()
end

-----------------------------------------------------------------------------------------------
-- Configuration UI (/gamepad)
-----------------------------------------------------------------------------------------------

function NexusGamepad:ToggleConfigWindow()
	if not self.wndConfig or not self.wndConfig:IsValid() then return end
	if self.wndConfig:IsShown() then
		CloseInterruptForm(self.wndConfig)
	else
		self:RefreshConfigControls()
		self.wndConfig:Invoke()
	end
end

function NexusGamepad:OnCloseConfig()
	CloseInterruptForm(self.wndConfig)
end

function NexusGamepad:RefreshConfigControls()
	if not self.wndConfig or not self.wndConfig:IsValid() then return end

	if self.wndEnableHudBtn then self.wndEnableHudBtn:SetCheck(self.bEnabled) end
	if self.wndShowUtilityBtn then self.wndShowUtilityBtn:SetCheck(self.bShowUtilityBar) end
	if self.wndUnlockHudBtn then self.wndUnlockHudBtn:SetCheck(self.bHudUnlocked) end

	for _, name in ipairs({ "xbox", "playstation", "nintendo" }) do
		local btn = self.wndConfig:FindChild("Glyph_" .. name)
		if btn then btn:SetCheck(self.strGlyphs == name) end
	end

	local presetStd = self.wndConfig:FindChild("Preset_standard")
	local presetEso = self.wndConfig:FindChild("Preset_eso")
	if presetStd then presetStd:SetCheck(self.strPreset == "standard") end
	if presetEso then presetEso:SetCheck(self.strPreset == "eso") end

	self:RebuildBindingRows()
	self:PrepareKeybindSyncAction()
end

function NexusGamepad:RebuildBindingRows()
	if not self.wndBindingList then return end
	self.wndBindingList:DestroyChildren()
	for idx, item in ipairs(ktActionOrder) do
		local row = Apollo.LoadForm(self.xmlDoc, "BindingRowItem", self.wndBindingList, self)
		row:SetText("  " .. item.label)
		row:SetData({ index = idx, actionId = item.id })
		local badge = row:FindChild("ChordBadge")
		if badge then
			badge:SetText(FormatChord(self.strGlyphs, self.tBindings[item.id] or ""))
		end
	end
	self.wndBindingList:ArrangeChildrenVert(Window.CodeEnumArrangeOrigin.LeftOrTop)
end

function NexusGamepad:PrepareKeybindSyncAction()
	if not self.wndApplyKeybindsBtn or not self.wndApplyKeybindsBtn:IsValid() then return end
	pcall(function()
		if GameLib.GetKeyBindings and GameLib.CodeEnumConfirmButtonType and self.wndApplyKeybindsBtn.SetActionData then
			local arBindings = GameLib.GetKeyBindings()
			if arBindings then
				self.wndApplyKeybindsBtn:SetActionData(GameLib.CodeEnumConfirmButtonType.SaveKeyBinding, arBindings)
			end
		end
	end)
end

function NexusGamepad:OnToggleHudBtn(wndHandler)
	self:SetEnabled(wndHandler:IsChecked())
end

function NexusGamepad:OnToggleUtilityBtn(wndHandler)
	self.bShowUtilityBar = wndHandler:IsChecked()
	self:ApplyHudState()
end

function NexusGamepad:OnToggleUnlockHudBtn(wndHandler)
	self:SetHudUnlocked(wndHandler:IsChecked())
end

function NexusGamepad:OnResetHudPositionsBtn()
	self:ResetHudPositions()
end

function NexusGamepad:OnGlyphBtn(wndHandler)
	local strStyle = (wndHandler:GetName() or ""):gsub("^Glyph_", "")
	self.strGlyphs = NormalizeGlyphStyle(strStyle)
	self:RefreshCrossbarBadges()
	self:RefreshConfigControls()
	self.wndConfigStatus:SetText("Glyph style set to " .. self.strGlyphs .. ".")
end

function NexusGamepad:OnPresetBtn(wndHandler)
	local strPreset = (wndHandler:GetName() or ""):gsub("^Preset_", "")
	self.strPreset = NormalizePreset(strPreset)
	self.tBindings = DefaultBindings(self.strPreset)
	self:RefreshCrossbarBadges()
	self:RefreshConfigControls()
	self.wndConfigStatus:SetText("Loaded " .. self.strPreset .. " controller preset.")
end

function NexusGamepad:OnBindingRowClick(wndHandler)
	local data = wndHandler and wndHandler:GetData()
	if type(data) ~= "table" then return end
	self.nSelectedConfigRow = data.index or 1
	self:CycleSelectedBinding(1)
	self.wndConfigStatus:SetText("Updated badge for " .. tostring(data.actionId) .. " (visual/addon display).")
end

function NexusGamepad:OnResetBindings()
	self.strPreset = "standard"
	self.tBindings = DefaultBindings("standard")
	self:RefreshCrossbarBadges()
	self:RefreshConfigControls()
	self.wndConfigStatus:SetText("Reset bindings to Standard 3x4 Crossbar.")
end

function NexusGamepad:OnKeyBindingsSynced()
	self.wndConfigStatus:SetText("Client keybindings saved.")
end

function NexusGamepad:SetEnabled(bOn)
	self.bEnabled = (bOn == true)
	if self.bEnabled then
		self:ApplyControllerCVars()
	else
		self:RestoreSavedCVars()
	end
	self:ApplyHudState()
	self:RefreshCrossbarBadges()
	self:RefreshConfigControls()
end

function NexusGamepad:OnSlashCommand(_, strArg)
	local arg = tostring(strArg or ""):lower():gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
	if arg == "on" then
		self:SetEnabled(true)
		Print("NexusGamepad: Controller Mode enabled.")
	elseif arg == "off" then
		self:SetEnabled(false)
		Print("NexusGamepad: Controller Mode disabled.")
	elseif arg == "xbox" or arg == "ps" or arg == "playstation" or arg == "nintendo" then
		self.strGlyphs = NormalizeGlyphStyle(arg)
		self:RefreshCrossbarBadges()
		self:RefreshConfigControls()
		Print("NexusGamepad: glyph style set to " .. self.strGlyphs .. ".")
	elseif arg == "unlock" then
		if not self.bEnabled then
			Print("NexusGamepad: enable Controller Mode first (/gamepad on) before unlocking HUD.")
			return
		end
		self:SetHudUnlocked(true)
		Print("NexusGamepad: HUD unlocked. Drag panels to reposition, then /gamepad lock.")
	elseif arg == "lock" then
		self:SetHudUnlocked(false)
		Print("NexusGamepad: HUD locked and panel positions saved.")
	elseif arg == "resethud" or arg == "reset hud" or arg == "hud reset" or arg == "reset positions" then
		self:ResetHudPositions()
		Print("NexusGamepad: HUD positions reset to defaults.")
	elseif arg == "reset" or arg == "reset binds" or arg == "reset bindings" or arg == "resetbinds" then
		self:OnResetBindings()
		Print("NexusGamepad: bindings reset to Standard defaults.")
	elseif arg == "reset all" then
		self:ResetHudPositions()
		self:OnResetBindings()
		Print("NexusGamepad: HUD positions and bindings reset to defaults.")
	else
		self:ToggleConfigWindow()
	end
end

local NexusGamepadInst = NexusGamepad:new()
NexusGamepadInst:Init()
return NexusGamepad
