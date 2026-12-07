-- NexusGamepad: opt-in 3x4 controller crossbar HUD, Automatic Mouselook manager,
-- Stance/Potion flyouts, Vehicle crossbar swap, Free Cursor toggle, and dynamic glyph badges.
--
--   /gamepad          open the controller configuration window (also in Interface Menu as "Controller Mode")
--   /gamepad on|off   enable or disable controller HUD and automatic mouselook CVars cleanly
--   /gamepad xbox|ps|nintendo   switch controller button glyph style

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

-- Export pure helpers for offline unit tests
NexusGamepad.NormalizeGlyphStyle = NormalizeGlyphStyle
NexusGamepad.DefaultBindings = DefaultBindings
NexusGamepad.GlyphInfo = GlyphInfo
NexusGamepad.FormatChord = FormatChord
NexusGamepad.ShortSlotGlyph = ShortSlotGlyph
NexusGamepad.ActionOrder = ktActionOrder
NexusGamepad.ControllerCVars = ktControllerCVars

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
	self.strGlyphs = "xbox"
	self.strPreset = "standard"
	self.tBindings = DefaultBindings("standard")
	self.tSavedCVars = nil
	self.tOrigResourceAnchors = nil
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

function NexusGamepad:OnSave(eLevel)
	if eLevel ~= GameLib.CodeEnumAddonSaveLevel.Account then return end
	return {
		strGlyphs = self.strGlyphs,
		strPreset = self.strPreset,
		bEnabled = self.bEnabled,
		bShowUtilityBar = self.bShowUtilityBar,
		tCustomBindings = self.strPreset == "custom" and self.tBindings or nil,
		tSavedCVars = self.tSavedCVars,
	}
end

function NexusGamepad:OnRestore(eLevel, tData)
	if eLevel ~= GameLib.CodeEnumAddonSaveLevel.Account or type(tData) ~= "table" then return end
	if type(tData.tSavedCVars) == "table" then
		self.tSavedCVars = tData.tSavedCVars
	end
	if tData.strPreset == "custom" and type(tData.tCustomBindings) == "table" then
		self.strPreset = "custom"
		for k, v in pairs(tData.tCustomBindings) do
			if type(k) == "string" and type(v) == "string" and v ~= "" then
				self.tBindings[k] = v
			end
		end
	end
	if type(_G.NexusGamepad_LauncherConfig) ~= "table" then
		if tData.bEnabled ~= nil then self.bEnabled = (tData.bEnabled == true) end
		if type(tData.strGlyphs) == "string" then self.strGlyphs = NormalizeGlyphStyle(tData.strGlyphs) end
		if tData.bShowUtilityBar ~= nil then self.bShowUtilityBar = (tData.bShowUtilityBar == true) end
	end
end

function NexusGamepad:OnDocumentReady()
	if self.xmlDoc == nil then return end

	self.wndCrossbar = Apollo.LoadForm(self.xmlDoc, "NexusGamepadCrossbarForm", "FixedHudStratumHigh", self)
	self.wndFreeCursor = Apollo.LoadForm(self.xmlDoc, "NexusGamepadFreeCursorForm", "FixedHudStratumHigh", self)
	self.wndFlyout = Apollo.LoadForm(self.xmlDoc, "NexusGamepadFlyoutForm", "FixedHudStratumHigh", self)
	self.wndConfig = Apollo.LoadForm(self.xmlDoc, "NexusGamepadConfigForm", nil, self)

	self.wndCrossbar:Show(false, true)
	self.wndFreeCursor:Show(false, true)
	self.wndFlyout:Show(false, true)
	self.wndConfig:Show(false, true)

	self.wndGroup1Label = self.wndCrossbar:FindChild("Group1Label")
	self.wndGroup2Label = self.wndCrossbar:FindChild("Group2Label")
	self.wndGroup3Label = self.wndCrossbar:FindChild("Group3Label")
	self.wndVehicleBar = self.wndCrossbar:FindChild("VehicleBarContainer")
	self.wndUtilityStrip = self.wndCrossbar:FindChild("UtilityStrip")
	self.wndUtilityText = self.wndCrossbar:FindChild("UtilityText")

	self.wndEnableHudBtn = self.wndConfig:FindChild("EnableHudBtn")
	self.wndShowUtilityBtn = self.wndConfig:FindChild("ShowUtilityBtn")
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
	Apollo.RegisterEventHandler("NexusGamepad_Toggle", "OnConfigure", self)

	Apollo.RegisterSlashCommand("gamepad", "OnSlashCommand", self)
	Apollo.RegisterSlashCommand("gp", "OnSlashCommand", self)

	self.timerLayout = ApolloTimer.Create(0.15, false, "ApplyHudState", self)
	self.timerLayout:Stop()

	self:OnInterfaceMenuListHasLoaded()
	self:RefreshCrossbarBadges()
	self:RefreshConfigControls()

	if self.bEnabled then
		self:ApplyControllerCVars()
	end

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
	self:OnDeferredLayout()
end

function NexusGamepad:OnDeferredLayout()
	self:ApplyHudState()
	if self.timerLayout then
		self.timerLayout:Stop()
		self.timerLayout:Start()
	end
end

function NexusGamepad:OnUnitCombatStateChanged(unit)
	pcall(function()
		if unit == GameLib.GetPlayerUnit() then
			self:OnDeferredLayout()
			if unit:IsInCombat() and self.wndFlyout and self.wndFlyout:IsShown() then
				self.wndFlyout:Show(false)
			end
		end
	end)
end

-----------------------------------------------------------------------------------------------
-- HUD visibility, g_wndActionBarResources preservation & CVar management
-----------------------------------------------------------------------------------------------

function NexusGamepad:CaptureAndApplyCVars()
	pcall(function()
		if not self.tSavedCVars then
			self.tSavedCVars = {}
			for _, item in ipairs(ktControllerCVars) do
				self.tSavedCVars[item.name] = Apollo.GetConsoleVariable(item.name)
			end
		end
		for _, item in ipairs(ktControllerCVars) do
			Apollo.SetConsoleVariable(item.name, item.value)
		end
	end)
end

function NexusGamepad:ApplyControllerCVars()
	self:CaptureAndApplyCVars()
end

function NexusGamepad:RestoreSavedCVars()
	pcall(function()
		if type(self.tSavedCVars) ~= "table" then
			Apollo.SetConsoleVariable("player.mouseLookWhileIdle", false)
			Apollo.SetConsoleVariable("player.mouseLookWhileMoving", false)
			Apollo.SetConsoleVariable("player.mouseLookWhileCombat", false)
			Apollo.SetConsoleVariable("player.mouseLookWhilePositionalAOESpell", false)
			return
		end
		for _, item in ipairs(ktControllerCVars) do
			local orig = self.tSavedCVars[item.name]
			if orig ~= nil then
				Apollo.SetConsoleVariable(item.name, orig)
			end
		end
	end)
end

local function SetWindowVisible(wnd, bShow)
	if wnd and wnd.IsValid and wnd:IsValid() then
		wnd:Show(bShow, true)
	end
end

function NexusGamepad:ApplyHudState()
	if not self.wndCrossbar or not self.wndCrossbar:IsValid() then return end

	if self.bEnabled then
		self.wndCrossbar:Show(true, true)
		SetWindowVisible(self.wndUtilityStrip, self.bShowUtilityBar)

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
	else
		self.wndCrossbar:Show(false, true)
		self.wndFreeCursor:Show(false, true)
		self.wndFlyout:Show(false, true)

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
	if not self.wndCrossbar or not self.wndCrossbar:IsValid() then return end
	SetWindowVisible(self.wndCrossbar:FindChild("Group1Container"), not bVehicle)
	SetWindowVisible(self.wndCrossbar:FindChild("Group2Container"), not bVehicle)
	SetWindowVisible(self.wndCrossbar:FindChild("Group3Container"), not bVehicle)
	SetWindowVisible(self.wndVehicleBar, bVehicle)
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

function NexusGamepad:RefreshCrossbarBadges()
	if not self.wndCrossbar or not self.wndCrossbar:IsValid() then return end
	local s = self.strGlyphs
	local b = self.tBindings

	local strRt = GlyphInfo(s, "RT")
	local strLt = GlyphInfo(s, "LT")
	if self.strPreset == "eso" then
		self.wndGroup1Label:SetText("LAS 1-4")
		self.wndGroup2Label:SetText("BAR 2 (5-8)")
	else
		self.wndGroup1Label:SetText(strRt .. "  LAS 1-4")
		self.wndGroup2Label:SetText(strLt .. "  LAS 5-8")
	end

	local bStripTriggers = (self.strPreset == "standard")
	for i = 1, 8 do
		local id = "las" .. i
		local slot = self.wndCrossbar:FindChild("Slot_" .. id)
		if slot then
			local badge = slot:FindChild("BadgeText")
			if badge then badge:SetText(ShortSlotGlyph(s, b[id], bStripTriggers)) end
		end
	end

	local tCoreSlots = { "innate", "potion", "gadget", "quest_path" }
	for _, id in ipairs(tCoreSlots) do
		local slot = self.wndCrossbar:FindChild("Slot_" .. id)
		if slot then
			local badge = slot:FindChild("BadgeText")
			if badge then badge:SetText(FormatChord(s, b[id])) end
		end
	end

	-- Vehicle badges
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
	if not self.wndFreeCursor or not self.wndFreeCursor:IsValid() then return end
	if self.wndFreeCursor:IsShown() then
		self.wndFreeCursor:Show(false)
	else
		self.wndFreeCursor:Invoke()
	end
end

function NexusGamepad:OnFreeCursorClosed()
	if self.wndFreeCursor then
		self.wndFreeCursor:Show(false)
	end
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
		self.wndFlyout:Show(false)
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
		self.wndFlyout:Show(false)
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
	self.wndFlyout:Show(false)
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
		self.wndConfig:Show(false)
	else
		self:RefreshConfigControls()
		self.wndConfig:Invoke()
	end
end

function NexusGamepad:OnCloseConfig()
	if self.wndConfig then self.wndConfig:Show(false) end
end

function NexusGamepad:RefreshConfigControls()
	if not self.wndConfig or not self.wndConfig:IsValid() then return end

	self.wndEnableHudBtn:SetCheck(self.bEnabled)
	self.wndShowUtilityBtn:SetCheck(self.bShowUtilityBar)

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
	local arg = tostring(strArg or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
	if arg == "on" then
		self:SetEnabled(true)
		Print("NexusGamepad: Controller Mode enabled.")
	elseif arg == "off" then
		self:SetEnabled(false)
		Print("NexusGamepad: Controller Mode disabled and mouselook defaults restored.")
	elseif arg == "xbox" or arg == "ps" or arg == "playstation" or arg == "nintendo" then
		self.strGlyphs = NormalizeGlyphStyle(arg)
		self:RefreshCrossbarBadges()
		self:RefreshConfigControls()
		Print("NexusGamepad: glyph style set to " .. self.strGlyphs .. ".")
	elseif arg == "reset" then
		self:OnResetBindings()
		Print("NexusGamepad: bindings reset to Standard defaults.")
	else
		self:ToggleConfigWindow()
	end
end

local NexusGamepadInst = NexusGamepad:new()
NexusGamepadInst:Init()
return NexusGamepad
