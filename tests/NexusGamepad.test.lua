-- Standalone Lua 5.1 unit tests for addons/NexusGamepad/NexusGamepad.lua & NexusGamepad.xml.
-- Run from launcher root: lua5.1 tests/NexusGamepad.test.lua

local function assert_eq(a, b, msg)
	if a ~= b then
		error((msg or "assert_eq failed") .. ": expected " .. tostring(b) .. ", got " .. tostring(a), 2)
	end
end

local function assert_true(cond, msg)
	if not cond then
		error(msg or "assertion failed", 2)
	end
end

local function read_all(path)
	local f = assert(io.open(path, "r"), "unable to open " .. path)
	local data = f:read("*a")
	f:close()
	return data
end

local xml_text = read_all("addons/NexusGamepad/NexusGamepad.xml")
local lua_text = read_all("addons/NexusGamepad/NexusGamepad.lua")

-- 1. Safety & XML layout invariants (L1/LT on left, Core in center, R1/RT on right)
assert_true(xml_text:find("`", 1, true) == nil, "NexusGamepad.xml must not contain backticks")
assert_true(xml_text:find("~", 1, true) == nil, "NexusGamepad.xml must not contain tilde")
assert_true(lua_text:find("`", 1, true) == nil, "NexusGamepad.lua must not contain backticks")
assert_true(lua_text:gsub("~=", ""):find("~", 1, true) == nil, "NexusGamepad.lua must not contain standalone tilde")

local function extract_form_block(xml, form_name)
	local pattern = '(<Form[^>]+Name="' .. form_name .. '"[^>]*>.-</Form>)'
	return xml:match(pattern)
end

local function extract_attr(tag, attr)
	return tag:match(attr .. '="([^"]*)"')
end

local left_block = assert(extract_form_block(xml_text, "NexusGamepadLeftClusterForm"), "missing LeftClusterForm")
local center_block = assert(extract_form_block(xml_text, "NexusGamepadCenterClusterForm"), "missing CenterClusterForm")
local right_block = assert(extract_form_block(xml_text, "NexusGamepadRightClusterForm"), "missing RightClusterForm")
local utility_block = assert(extract_form_block(xml_text, "NexusGamepadUtilityBarForm"), "missing UtilityBarForm")
local vehicle_block = assert(extract_form_block(xml_text, "NexusGamepadVehicleBarForm"), "missing VehicleBarForm")
local cursor_block = assert(extract_form_block(xml_text, "NexusGamepadFreeCursorForm"), "missing FreeCursorForm")
local config_block = assert(extract_form_block(xml_text, "NexusGamepadConfigForm"), "missing ConfigForm")

-- Verify Left cluster is strictly left of center and holds LT / LAS 5-8 (ContentId 4..7)
local left_tag = left_block:match("^(<Form[^>]+>)")
local center_tag = center_block:match("^(<Form[^>]+>)")
local right_tag = right_block:match("^(<Form[^>]+>)")

local left_l = tonumber(extract_attr(left_tag, "LAnchorOffset"))
local left_r = tonumber(extract_attr(left_tag, "RAnchorOffset"))
local center_l = tonumber(extract_attr(center_tag, "LAnchorOffset"))
local center_r = tonumber(extract_attr(center_tag, "RAnchorOffset"))
local right_l = tonumber(extract_attr(right_tag, "LAnchorOffset"))
local right_r = tonumber(extract_attr(right_tag, "RAnchorOffset"))

assert_true(left_r < center_l, "LeftCluster must sit to the left of CenterCluster")
assert_true(center_r < right_l, "RightCluster must sit to the right of CenterCluster")
assert_eq(left_l, -416, "LeftCluster LAnchorOffset")
assert_eq(left_r, -184, "LeftCluster RAnchorOffset")
assert_eq(right_l, 184, "RightCluster LAnchorOffset")
assert_eq(right_r, 416, "RightCluster RAnchorOffset")

assert_true(left_block:find('Name="Group2Container"', 1, true) ~= nil, "LeftCluster must host Group2Container (LT LAS 5-8)")
assert_true(left_block:find('Text="LT  LAS 5-8"', 1, true) ~= nil, "LeftCluster label must default to LT LAS 5-8")
for idx = 5, 8 do
	assert_true(left_block:find('Name="Slot_las' .. idx .. '"', 1, true) ~= nil, "LeftCluster must contain Slot_las" .. idx)
	assert_true(left_block:find('ContentType="LASBar" ContentId="' .. (idx - 1) .. '"', 1, true) ~= nil, "LeftCluster ContentId " .. (idx - 1))
end
assert_true(left_block:find('Name="Slot_las1"', 1, true) == nil, "LeftCluster must NOT contain Slot_las1")

assert_true(right_block:find('Name="Group1Container"', 1, true) ~= nil, "RightCluster must host Group1Container (RT LAS 1-4)")
assert_true(right_block:find('Text="RT  LAS 1-4"', 1, true) ~= nil, "RightCluster label must default to RT LAS 1-4")
for idx = 1, 4 do
	assert_true(right_block:find('Name="Slot_las' .. idx .. '"', 1, true) ~= nil, "RightCluster must contain Slot_las" .. idx)
	assert_true(right_block:find('ContentType="LASBar" ContentId="' .. (idx - 1) .. '"', 1, true) ~= nil, "RightCluster ContentId " .. (idx - 1))
end
assert_true(right_block:find('Name="Slot_las5"', 1, true) == nil, "RightCluster must NOT contain Slot_las5")

-- Verify all 6 HUD forms start locked & click-through with WindowMove + DragOverlay
for _, pair in ipairs({
	{ "Left", left_block },
	{ "Center", center_block },
	{ "Right", right_block },
	{ "Utility", utility_block },
	{ "Vehicle", vehicle_block },
	{ "FreeCursor", cursor_block },
}) do
	local name, blk = pair[1], pair[2]
	local tag = blk:match("^(<Form[^>]+>)")
	assert_eq(extract_attr(tag, "Moveable"), "0", name .. " must default Moveable=0")
	assert_eq(extract_attr(tag, "IgnoreMouse"), "1", name .. " must default IgnoreMouse=1")
	assert_true(blk:find('<Event Name="WindowMove" Function="OnHudElementMoved"/>', 1, true) ~= nil, name .. " must bind WindowMove")
	assert_true(blk:find('Name="DragOverlay"', 1, true) ~= nil, name .. " must contain DragOverlay")
end

-- Verify ConfigForm has UnlockHudBtn (with DrawAsCheckbox=1) and ResetHudPosBtn
local unlock_btn_tag = assert(config_block:match('(<Control[^>]+Name="UnlockHudBtn"[^>]*>)'), "ConfigForm missing UnlockHudBtn")
assert_eq(extract_attr(unlock_btn_tag, "DrawAsCheckbox"), "1", "UnlockHudBtn must set DrawAsCheckbox=1")
assert_eq(extract_attr(unlock_btn_tag, "CheckboxRight"), "0", "UnlockHudBtn must set CheckboxRight=0")
assert_eq(extract_attr(unlock_btn_tag, "DT_CENTER"), "0", "UnlockHudBtn must set DT_CENTER=0")
assert_true(config_block:find('Name="ResetHudPosBtn"', 1, true) ~= nil, "ConfigForm missing ResetHudPosBtn")

-- 2. Mock Apollo / GameLib / Window environment to exercise NexusGamepad.lua directly
local screen_w, screen_h = 1920, 1080
local captured_addon = nil
local generic_events = {}
local slash_handlers = {}
local event_handlers = {}
local printed_lines = {}
local mock_cvars = {}
local loaded_forms_by_name = {}
local player_in_vehicle = false

local function make_widget(name, anchors, offsets)
	local children = {}
	local styles = { Moveable = false, IgnoreMouse = true }
	local w = {
		_name = name,
		_text = "",
		_shown = false,
		_invoked = 0,
		_checked = false,
		_data = nil,
		_bg = nil,
		_valid = true,
		_styles = styles,
		_anchors = anchors and { anchors.fLeft, anchors.fTop, anchors.fRight, anchors.fBottom } or { 0, 0, 0, 0 },
		_offsets = offsets and { offsets.nLeft, offsets.nTop, offsets.nRight, offsets.nBottom } or { 0, 0, 100, 40 },
		_children_list = {},
	}
	function w:IsValid() return self._valid end
	function w:GetName() return self._name end
	function w:SetText(t) self._text = tostring(t or "") end
	function w:GetText() return self._text end
	function w:Show(b) self._shown = (b ~= false) end
	function w:Invoke() self._shown = true; self._invoked = self._invoked + 1; self._interrupt = true end
	function w:Close()
		if not self._shown then return end
		self._shown, self._interrupt = false, false
		if self._onClose then self._onClose() end
	end
	function w:IsShown() return self._shown end
	function w:SetCheck(b) self._checked = (b ~= false) end
	function w:IsChecked() return self._checked end
	function w:SetData(d) self._data = d end
	function w:GetData() return self._data end
	function w:SetBGColor(c) self._bg = c end
	function w:SetStyle(k, v) self._styles[k] = (v == true) end
	function w:IsStyleOn(k) return self._styles[k] == true end
	function w:GetAnchorPoints() return self._anchors[1], self._anchors[2], self._anchors[3], self._anchors[4] end
	function w:SetAnchorPoints(l, t, r, b) self._anchors = { l, t, r, b } end
	function w:GetAnchorOffsets() return self._offsets[1], self._offsets[2], self._offsets[3], self._offsets[4] end
	function w:SetAnchorOffsets(l, t, r, b) self._offsets = { l, t, r, b } end
	function w:DestroyChildren() children = {}; self._children_list = {} end
	function w:GetChildren() return self._children_list end
	function w:ArrangeChildrenVert() end
	function w:FindChild(cname)
		if not children[cname] then
			local child = make_widget(cname)
			if cname == "ActionBtn" then
				child:SetStyle("IgnoreMouse", false)
			end
			children[cname] = child
		end
		return children[cname]
	end
	return w
end

-- Extract default anchors/offsets from XML for realistic LoadForm creation
local xml_form_defaults = {}
for form_tag in xml_text:gmatch("(<Form[^>]+>)") do
	local fname = extract_attr(form_tag, "Name")
	if fname then
		xml_form_defaults[fname] = {
			anchors = {
				fLeft = tonumber(extract_attr(form_tag, "LAnchorPoint")) or 0,
				fTop = tonumber(extract_attr(form_tag, "TAnchorPoint")) or 0,
				fRight = tonumber(extract_attr(form_tag, "RAnchorPoint")) or 0,
				fBottom = tonumber(extract_attr(form_tag, "BAnchorPoint")) or 0,
			},
			offsets = {
				nLeft = tonumber(extract_attr(form_tag, "LAnchorOffset")) or 0,
				nTop = tonumber(extract_attr(form_tag, "TAnchorOffset")) or 0,
				nRight = tonumber(extract_attr(form_tag, "RAnchorOffset")) or 100,
				nBottom = tonumber(extract_attr(form_tag, "BAnchorOffset")) or 40,
			},
		}
	end
end

_G.require = function() return true end
_G.Print = function(msg) printed_lines[#printed_lines + 1] = tostring(msg) end
_G.Event_FireGenericEvent = function(name, payload, extra)
	generic_events[#generic_events + 1] = { name = name, payload = payload, extra = extra }
end
_G.Window = { CodeEnumArrangeOrigin = { LeftOrTop = 0 } }
_G.ActionSetLib = { CodeEnumShortcutSet = { VehicleBar = 1 } }
_G.GameLib = {
	CodeEnumAddonSaveLevel = { General = 1, Account = 2, Realm = 3, Character = 4 },
	GetPlayerUnit = function()
		return {
			IsInVehicle = function() return player_in_vehicle end,
			IsInCombat = function() return false end,
		}
	end,
}
_G.XmlDoc = {
	CreateFromFile = function(path)
		return {
			_path = path,
			RegisterCallback = function(self, fn, owner)
				self._cb = fn
				self._owner = owner
			end,
		}
	end,
}
_G.ApolloTimer = {
	Create = function()
		return {
			Start = function() end,
			Stop = function() end,
		}
	end,
}
_G.Apollo = {
	RegisterAddon = function(inst)
		captured_addon = inst
	end,
	LoadForm = function(_, form_name, parent, owner)
		local d = xml_form_defaults[form_name]
		local w = make_widget(form_name, d and d.anchors, d and d.offsets)
		if type(parent) == "table" and parent._children_list then
			parent._children_list[#parent._children_list + 1] = w
		end
		if form_name == "NexusGamepadFlyoutForm" then w._onClose = function() owner:OnFlyoutClosed() end end
		if form_name == "NexusGamepadFreeCursorForm" then w._onClose = function() owner:OnFreeCursorClosed() end end
		loaded_forms_by_name[form_name] = w
		return w
	end,
	RegisterEventHandler = function(ev, fn, owner)
		event_handlers[ev] = { fn = fn, owner = owner }
	end,
	RegisterSlashCommand = function(cmd, fn, owner)
		slash_handlers[cmd] = { fn = fn, owner = owner }
	end,
	GetDisplaySize = function()
		return { nWidth = screen_w, nHeight = screen_h }
	end,
	GetConsoleVariable = function(k) return mock_cvars[k] end,
	SetConsoleVariable = function(k, v) mock_cvars[k] = v end,
	GetAddon = function() return nil end,
}

_G.g_wndActionBarResources = make_widget("g_wndActionBarResources",
	{ fLeft = 0.5, fTop = 1, fRight = 0.5, fBottom = 1 },
	{ nLeft = -150, nTop = -250, nRight = 150, nBottom = -150 })

local NexusGamepad = dofile("addons/NexusGamepad/NexusGamepad.lua")
assert_true(captured_addon ~= nil, "Apollo.RegisterAddon should capture addon instance")

-- 3. Pure helper checks: default layout fits cleanly at 1280x800, 1920x1080, 3440x1440
for _, res in ipairs({ { 1280, 800 }, { 1920, 1080 }, { 3440, 1440 } }) do
	local rw, rh = res[1], res[2]
	for _, def in ipairs(NexusGamepad.HudElementDefs) do
		local a, o = def.anchors, def.offsets
		local x1 = a.fLeft * rw + o.nLeft
		local y1 = a.fTop * rh + o.nTop
		local x2 = a.fRight * rw + o.nRight
		local y2 = a.fBottom * rh + o.nBottom
		assert_true(x1 >= 0 and x2 <= rw, def.key .. " horizontal bounds at " .. rw .. "x" .. rh)
		assert_true(y1 >= 0 and y2 <= rh, def.key .. " vertical bounds at " .. rw .. "x" .. rh)
		local _, _, _, _, clamped = NexusGamepad.ClampAnchorOffsets(
			a.fLeft, a.fTop, a.fRight, a.fBottom,
			o.nLeft, o.nTop, o.nRight, o.nBottom,
			rw, rh
		)
		assert_eq(clamped, false, def.key .. " should not need clamping at default on " .. rw .. "x" .. rh)
	end
end

-- Test ClampAnchorOffsets edge cases
do
	-- Off left edge at 1280x800
	local cl, ct, cr, cb, clamped = NexusGamepad.ClampAnchorOffsets(0.5, 1, 0.5, 1, -900, -202, -668, -36, 1280, 800)
	assert_eq(clamped, true, "off-left should clamp")
	assert_eq(cl, -640, "clamped left flush to x=0")
	assert_eq(cr, -408, "clamped right preserves 232px width")
	assert_eq(ct, -202, "top unchanged")
	assert_eq(cb, -36, "bottom unchanged")

	-- Off top edge for top-anchored Free Cursor banner
	local fl, ft, fr, fb, fclamped = NexusGamepad.ClampAnchorOffsets(0.5, 0, 0.5, 0, -210, -45, 210, -9, 1280, 800)
	assert_eq(fclamped, true, "off-top should clamp")
	assert_eq(ft, 0, "clamped top flush to y=0")
	assert_eq(fb, 36, "clamped bottom preserves 36px height")
	assert_eq(fl, -210, "left unchanged")
	assert_eq(fr, 210, "right unchanged")

	-- Ultrawide position clamped down to 1280x800
	local ul, ut, ur, ub, uclamped = NexusGamepad.ClampAnchorOffsets(0.5, 1, 0.5, 1, 1400, -202, 1632, -36, 1280, 800)
	assert_eq(uclamped, true, "ultrawide right position must clamp on 1280x800")
	assert_eq(ul, 408, "clamped left at 1280-232-640")
	assert_eq(ur, 640, "clamped right flush to 1280")
end

-- Test CommonChordPrefix & SanitizeSavedPosition
assert_eq(NexusGamepad.CommonChordPrefix(NexusGamepad.DefaultBindings("standard"), { "las5", "las6", "las7", "las8" }), "LT")
assert_eq(NexusGamepad.CommonChordPrefix(NexusGamepad.DefaultBindings("standard"), { "las1", "las2", "las3", "las4" }), "RT")
assert_eq(NexusGamepad.CommonChordPrefix({ las5 = "LB+X", las6 = "LB+Y", las7 = "LB+B", las8 = "LB+A" }, { "las5", "las6", "las7", "las8" }), "LB")
assert_eq(NexusGamepad.CommonChordPrefix({ las5 = "LT+X", las6 = "RT+Y" }, { "las5", "las6" }), nil)
assert_eq(NexusGamepad.SanitizeSavedPosition({ nLeft = 0 / 0, nTop = 0, nRight = 100, nBottom = 40 }, NexusGamepad.HudElementDefs[1]), nil, "NaN must be rejected")
assert_eq(NexusGamepad.SanitizeSavedPosition({ nLeft = 0, nTop = 0, nRight = 5, nBottom = 40 }, NexusGamepad.HudElementDefs[1]), nil, "tiny width must be rejected")

-- 4. Full lifecycle test: OnLoad -> OnDocumentReady
captured_addon:OnLoad()
captured_addon:OnDocumentReady()

-- Verify WindowManagementRegister + WindowManagementAdd registered all 6 HUD elements in order
local wm_registered = {}
local wm_added = {}
for idx, ev in ipairs(generic_events) do
	if ev.name == "WindowManagementRegister" then
		wm_registered[ev.payload.strName] = { idx = idx, payload = ev.payload }
	elseif ev.name == "WindowManagementAdd" then
		wm_added[ev.payload.strName] = { idx = idx, payload = ev.payload }
	end
end
for _, def in ipairs(NexusGamepad.HudElementDefs) do
	assert_true(wm_registered[def.wmName] ~= nil, "WindowManagementRegister missing " .. def.wmName)
	assert_eq(wm_registered[def.wmName].payload.nSaveVersion, 1, "nSaveVersion for " .. def.wmName)
	assert_true(wm_added[def.wmName] ~= nil, "WindowManagementAdd missing " .. def.wmName)
	assert_true(wm_registered[def.wmName].idx < wm_added[def.wmName].idx, "WindowManagementRegister must precede Add for " .. def.wmName)
end

-- Verify Xbox Standard labels & badges: Left = LT (LAS 5-8), Right = RT (LAS 1-4)
assert_eq(captured_addon.wndGroup2Label:GetText(), "LT  LAS 5-8", "Left panel label (Xbox)")
assert_eq(captured_addon.wndGroup1Label:GetText(), "RT  LAS 1-4", "Right panel label (Xbox)")
assert_eq(captured_addon.wndLeftDragText:GetText(), "DRAG: LEFT (LT)", "Left drag handle (Xbox)")
assert_eq(captured_addon.wndRightDragText:GetText(), "DRAG: RIGHT (RT)", "Right drag handle (Xbox)")
assert_eq(captured_addon.wndLeftCluster:FindChild("Slot_las5"):FindChild("BadgeText"):GetText(), "X")
assert_eq(captured_addon.wndLeftCluster:FindChild("Slot_las6"):FindChild("BadgeText"):GetText(), "Y")
assert_eq(captured_addon.wndRightCluster:FindChild("Slot_las1"):FindChild("BadgeText"):GetText(), "X")
assert_eq(captured_addon.wndRightCluster:FindChild("Slot_las4"):FindChild("BadgeText"):GetText(), "A")

-- Verify PlayStation glyph switch updates Left = L2, Right = R2
captured_addon:OnSlashCommand("gamepad", "ps")
assert_eq(captured_addon.wndGroup2Label:GetText(), "L2  LAS 5-8", "Left panel label (PS)")
assert_eq(captured_addon.wndGroup1Label:GetText(), "R2  LAS 1-4", "Right panel label (PS)")
assert_eq(captured_addon.wndLeftDragText:GetText(), "DRAG: LEFT (L2)", "Left drag handle (PS)")
assert_eq(captured_addon.wndRightDragText:GetText(), "DRAG: RIGHT (R2)", "Right drag handle (PS)")
assert_eq(captured_addon.wndLeftCluster:FindChild("Slot_las5"):FindChild("BadgeText"):GetText(), "SQ")
assert_eq(captured_addon.wndRightCluster:FindChild("Slot_las4"):FindChild("BadgeText"):GetText(), "X")

-- Verify custom L1 / R1 (LB / RB) shoulder bindings render L1=Left and R1=Right consistently
captured_addon.strPreset = "custom"
captured_addon.tBindings.las5 = "LB+X"
captured_addon.tBindings.las6 = "LB+Y"
captured_addon.tBindings.las7 = "LB+B"
captured_addon.tBindings.las8 = "LB+A"
captured_addon.tBindings.las1 = "RB+X"
captured_addon.tBindings.las2 = "RB+Y"
captured_addon.tBindings.las3 = "RB+B"
captured_addon.tBindings.las4 = "RB+A"
captured_addon:RefreshCrossbarBadges()
assert_eq(captured_addon.wndGroup2Label:GetText(), "L1  LAS 5-8", "Left panel label with LB custom on PS")
assert_eq(captured_addon.wndGroup1Label:GetText(), "R1  LAS 1-4", "Right panel label with RB custom on PS")
assert_eq(captured_addon.wndLeftDragText:GetText(), "DRAG: LEFT (L1)", "Left drag handle with LB custom on PS")
assert_eq(captured_addon.wndRightDragText:GetText(), "DRAG: RIGHT (R1)", "Right drag handle with RB custom on PS")

-- Reset back to Xbox standard for lock/unlock/position tests
captured_addon:OnSlashCommand("gamepad", "xbox")
captured_addon:OnSlashCommand("gamepad", "reset binds")
assert_eq(captured_addon.wndGroup2Label:GetText(), "LT  LAS 5-8")
assert_eq(captured_addon.wndGroup1Label:GetText(), "RT  LAS 1-4")

-- 5. Verify initial locked state: click-through, non-moveable, overlays hidden, ActionBtns clickable
assert_eq(captured_addon.bHudUnlocked, false, "HUD must start locked")
assert_eq(captured_addon.wndLeftCluster:IsShown(), true, "LeftCluster visible when enabled")
assert_eq(captured_addon.wndCenterCluster:IsShown(), true, "CenterCluster visible when enabled")
assert_eq(captured_addon.wndRightCluster:IsShown(), true, "RightCluster visible when enabled")
assert_eq(captured_addon.wndUtilityBar:IsShown(), true, "UtilityBar visible when enabled")
assert_eq(captured_addon.wndVehicleBarForm:IsShown(), false, "VehicleBar hidden out of vehicle")
assert_eq(captured_addon.wndFreeCursor:IsShown(), false, "FreeCursor hidden when inactive & locked")

for _, def in ipairs(NexusGamepad.HudElementDefs) do
	local w = captured_addon[def.field]
	assert_eq(w:IsStyleOn("Moveable"), false, def.key .. " Moveable=false when locked")
	assert_eq(w:IsStyleOn("IgnoreMouse"), true, def.key .. " IgnoreMouse=true when locked")
	assert_eq(w:FindChild("DragOverlay"):IsShown(), false, def.key .. " DragOverlay hidden when locked")
end
assert_eq(captured_addon.wndLeftCluster:FindChild("Slot_las5"):FindChild("ActionBtn"):IsStyleOn("IgnoreMouse"), false, "ActionBtn clickable when locked")

-- 6. Unlock via /gamepad unlock -> all 6 moveable, overlays shown, ActionBtns ignore mouse, FreeCursor preview shown
captured_addon:OnSlashCommand("gamepad", "unlock")
assert_eq(captured_addon.bHudUnlocked, true, "HUD unlocked via slash command")
assert_eq(captured_addon.wndUnlockHudBtn:IsChecked(), true, "UnlockHudBtn checked when unlocked")
assert_eq(captured_addon.wndFreeCursor:IsShown(), true, "FreeCursor preview visible when unlocked")
assert_true(captured_addon.wndFreeCursorLabel:GetText():find("HUD UNLOCKED", 1, true) ~= nil, "FreeCursor shows unlock hint")
for _, def in ipairs(NexusGamepad.HudElementDefs) do
	local w = captured_addon[def.field]
	assert_eq(w:IsStyleOn("Moveable"), true, def.key .. " Moveable=true when unlocked")
	assert_eq(w:IsStyleOn("IgnoreMouse"), false, def.key .. " IgnoreMouse=false when unlocked")
	assert_eq(w:FindChild("DragOverlay"):IsShown(), true, def.key .. " DragOverlay shown when unlocked")
end
assert_eq(captured_addon.wndLeftCluster:FindChild("Slot_las5"):FindChild("ActionBtn"):IsStyleOn("IgnoreMouse"), true, "ActionBtn ignores mouse while unlocked for easy dragging")

-- Simulate dragging LeftCluster off-screen to the left on 1280x800 -> clamps & records
screen_w, screen_h = 1280, 800
captured_addon.wndLeftCluster:SetAnchorOffsets(-800, -240, -568, -74)
captured_addon:OnHudElementMoved(captured_addon.wndLeftCluster)
local ml, mt, mr, mb = captured_addon.wndLeftCluster:GetAnchorOffsets()
assert_eq(ml, -640, "dragged LeftCluster clamped to left edge x=0")
assert_eq(mr, -408, "dragged LeftCluster preserves 232px width")
assert_eq(mt, -240, "dragged LeftCluster keeps valid Y")
assert_eq(mb, -74, "dragged LeftCluster keeps valid bottom")

-- Simulate dragging RightCluster to custom on-screen spot
captured_addon.wndRightCluster:SetAnchorOffsets(250, -300, 482, -134)
captured_addon:OnHudElementMoved(captured_addon.wndRightCluster)

-- Simulate dragging FreeCursor banner above top edge -> clamps to y=0
captured_addon.wndFreeCursor:SetAnchorOffsets(-180, -20, 240, 16)
captured_addon:OnHudElementMoved(captured_addon.wndFreeCursor)
local fl, ft, fr, fb = captured_addon.wndFreeCursor:GetAnchorOffsets()
assert_eq(ft, 0, "FreeCursor clamped to y=0")
assert_eq(fb, 36, "FreeCursor preserves 36px height")

-- Pressing ESC on unlock preview banner locks HUD cleanly
captured_addon.wndFreeCursor:Close()
assert_eq(captured_addon.bHudUnlocked, false, "ESC on unlock preview locks HUD")
assert_eq(captured_addon.wndUnlockHudBtn:IsChecked(), false, "UnlockHudBtn unchecked after lock")
assert_eq(captured_addon.wndFreeCursor:IsShown(), false, "FreeCursor hidden after lock")
assert_eq(captured_addon.wndLeftCluster:IsStyleOn("Moveable"), false, "LeftCluster locked")
assert_eq(captured_addon.wndLeftCluster:IsStyleOn("IgnoreMouse"), true, "LeftCluster click-through")
assert_eq(captured_addon.wndLeftCluster:FindChild("Slot_las5"):FindChild("ActionBtn"):IsStyleOn("IgnoreMouse"), false, "ActionBtn clickable again")

-- Verify Free Cursor active mode survives Unlock -> Lock cycle
captured_addon:ToggleFreeCursor()
assert_eq(captured_addon.bFreeCursorActive, true)
assert_eq(captured_addon.wndFreeCursor:IsShown(), true)
captured_addon:SetHudUnlocked(true)
assert_true(captured_addon.wndFreeCursorLabel:GetText():find("FREE CURSOR", 1, true) ~= nil, "Active FreeCursor keeps active label")
captured_addon:SetHudUnlocked(false)
assert_eq(captured_addon.bFreeCursorActive, true, "FreeCursor stays active after locking HUD")
assert_eq(captured_addon.wndFreeCursor:IsShown(), true, "FreeCursor stays shown while active")
captured_addon:ToggleFreeCursor()
assert_eq(captured_addon.bFreeCursorActive, false)
assert_eq(captured_addon.wndFreeCursor:IsShown(), false)

assert_true(not captured_addon.wndFreeCursor._interrupt, "turning off Free Cursor releases mouse-look")

-- #1214. Config and flyouts must release only their own interrupt on dismissal.
do
	local a = captured_addon
	a:ToggleFreeCursor()
	a:ToggleConfigWindow()
	a:OnCloseConfig()
	assert_true(not a.wndConfig._interrupt and a.wndFreeCursor._interrupt, "config X preserves free cursor")
	a:ToggleConfigWindow()
	a:ToggleConfigWindow()
	assert_true(not a.wndConfig._interrupt, "config toggle releases interrupt")
	a:ToggleFreeCursor()
	local getSpells, getPlayer = GameLib.GetClassInnateAbilitySpells, GameLib.GetPlayerUnit
	GameLib.GetClassInnateAbilitySpells = function()
		return { tSpells = { { GetName = function() return "Stance" end } } }
	end
	a:OpenStanceFlyout()
	assert_true(a.wndFlyout._interrupt, "stance picker interrupts mouse-look")
	a:OpenStanceFlyout()
	assert_true(not a.wndFlyout._interrupt and not a.strFlyoutMode, "toggle closes flyout")
	a:OpenStanceFlyout()
	a:OnFlyoutPick(a.wndFlyout:FindChild("FlyoutList"):GetChildren()[1])
	assert_true(not a.wndFlyout._interrupt and not a.strFlyoutMode, "selection closes flyout")
	local player = getPlayer()
	GameLib.GetPlayerUnit = function() return player end
	player.IsValid = function() return true end
	player.GetInventoryItems = function()
		return { { itemInBag = {
			GetItemCategory = function() return 48 end, GetItemId = function() return 7 end,
			GetStackCount = function() return 1 end, GetName = function() return "Test potion" end,
		} } }
	end
	a:OpenPotionFlyout()
	assert_true(a.wndFlyout._interrupt, "potion picker interrupts mouse-look")
	a:OpenPotionFlyout()
	assert_true(not a.wndFlyout._interrupt and not a.strFlyoutMode, "potion toggle closes flyout")
	a:OpenStanceFlyout()
	player.IsInCombat = function() return true end
	a:OnUnitCombatStateChanged(player)
	assert_true(not a.wndFlyout._interrupt, "entering combat releases flyout")
	GameLib.GetClassInnateAbilitySpells, GameLib.GetPlayerUnit = getSpells, getPlayer
end

-- 7. Verify WindowManagementUpdate unlocks/locks a single element independently
-- (matching SprintMeter.lua:96 native Interface unlock where Moveable style is set on wnd without bMoveable)
captured_addon.wndCenterCluster:SetStyle("Moveable", true)
captured_addon:OnWindowManagementUpdate({ wnd = captured_addon.wndCenterCluster })
assert_eq(captured_addon.wndCenterCluster:IsStyleOn("Moveable"), true, "WM unlock center_cluster")
assert_eq(captured_addon.wndCenterCluster:IsStyleOn("IgnoreMouse"), false, "WM unlock clears IgnoreMouse")
assert_eq(captured_addon.wndCenterCluster:FindChild("DragOverlay"):IsShown(), true, "WM unlock shows DragOverlay")
assert_eq(captured_addon.wndRightCluster:IsStyleOn("Moveable"), false, "Other clusters stay locked")
captured_addon.wndCenterCluster:SetStyle("Moveable", false)
captured_addon:OnWindowManagementUpdate({ wnd = captured_addon.wndCenterCluster })
assert_eq(captured_addon.wndCenterCluster:IsStyleOn("Moveable"), false, "WM lock center_cluster")
assert_eq(captured_addon.wndCenterCluster:IsStyleOn("IgnoreMouse"), true, "WM lock restores IgnoreMouse")
assert_eq(captured_addon.wndCenterCluster:FindChild("DragOverlay"):IsShown(), false, "WM lock hides DragOverlay")

-- 8. Verify OnSave / OnRestore persistence (both before and after OnDocumentReady)
local saved = captured_addon:OnSave(GameLib.CodeEnumAddonSaveLevel.Account)
assert_true(type(saved.tHudPositions) == "table", "OnSave must include tHudPositions")
assert_true(saved.tHudPositions.left_cluster ~= nil, "saved left_cluster position")
assert_true(saved.tHudPositions.right_cluster ~= nil, "saved right_cluster position")
assert_true(saved.tHudPositions.free_cursor ~= nil, "saved free_cursor position")
assert_eq(saved.tHudPositions.left_cluster.nLeft, -640)
assert_eq(saved.tHudPositions.right_cluster.nLeft, 250)
assert_eq(saved.tHudPositions.free_cursor.nTop, 0)
assert_eq(saved.tHudPositions.utility_bar, nil, "untouched utility_bar stays omitted")

-- Case A: OnRestore BEFORE OnDocumentReady
local instA = NexusGamepad:new()
instA:OnLoad()
instA:OnRestore(GameLib.CodeEnumAddonSaveLevel.Account, saved)
instA:OnDocumentReady()
local al, at, ar, ab = instA.wndRightCluster:GetAnchorOffsets()
assert_eq(al, 250, "Restore-before-ready applied right_cluster nLeft")
assert_eq(at, -300, "Restore-before-ready applied right_cluster nTop")
assert_eq(ar, 482, "Restore-before-ready applied right_cluster nRight")
assert_eq(ab, -134, "Restore-before-ready applied right_cluster nBottom")
assert_eq(instA.bHudUnlocked, false, "Restored addon always starts locked")

-- Case B: OnRestore AFTER OnDocumentReady
local instB = NexusGamepad:new()
instB:OnLoad()
instB:OnDocumentReady()
instB:OnRestore(GameLib.CodeEnumAddonSaveLevel.Account, saved)
local bl, bt, br, bb = instB.wndLeftCluster:GetAnchorOffsets()
assert_eq(bl, -640, "Restore-after-ready applied left_cluster nLeft")
assert_eq(bt, -240, "Restore-after-ready applied left_cluster nTop")
assert_eq(br, -408, "Restore-after-ready applied left_cluster nRight")
assert_eq(bb, -74, "Restore-after-ready applied left_cluster nBottom")

-- 9. Verify /gamepad reset preserves binding reset (without moving HUD) & /gamepad resethud resets HUD positions
instA.strPreset = "eso"
instA:OnSlashCommand("gamepad", "reset")
assert_eq(instA.strPreset, "standard", "/gamepad reset must still reset bindings to standard")
local moved_rl = instA.wndRightCluster:GetAnchorOffsets()
assert_eq(moved_rl, 250, "/gamepad reset must leave moved HUD positions intact")

instA:OnSlashCommand("gamepad", "resethud")
local rl, rt, rr, rb = instA.wndRightCluster:GetAnchorOffsets()
assert_eq(rl, 184, "resethud restored right_cluster default nLeft")
assert_eq(rt, -202, "resethud restored right_cluster default nTop")
assert_eq(rr, 416, "resethud restored right_cluster default nRight")
assert_eq(rb, -36, "resethud restored right_cluster default nBottom")
local ll, lt, lr, lb = instA.wndLeftCluster:GetAnchorOffsets()
assert_eq(ll, -416, "resethud restored left_cluster default nLeft")
assert_eq(lr, -184, "resethud restored left_cluster default nRight")
local saved_after_reset = instA:OnSave(GameLib.CodeEnumAddonSaveLevel.Account)
assert_eq(saved_after_reset.tHudPositions, nil, "tHudPositions cleared after resethud")

-- 10. Verify SetEnabled(false) automatically locks HUD & hides all panels
instA:SetHudUnlocked(true)
assert_eq(instA.bHudUnlocked, true)
local lookIdle = "player.mouseLookWhileIdle"
local lookCombat = "player.mouseLookWhileCombat"
instA.tSavedCVars = { [lookIdle] = true, [lookCombat] = false }
instA.wndFlyout:Invoke()
instA:SetEnabled(false)
assert_true(not instA.wndFlyout._interrupt and not instA.wndFreeCursor._interrupt, "disable releases both interrupting forms")
assert_eq(mock_cvars[lookIdle], true, "restore the player's enabled mouse look")
assert_eq(mock_cvars[lookCombat], false, "restore the player's disabled mouse look")
assert_eq(instA.tSavedCVars, nil, "recapture preferences when enabling Controller Mode again")
instA:SetEnabled(false)
assert_eq(mock_cvars[lookIdle], true, "a missing controller snapshot leaves mouse look alone")
assert_eq(instA.bHudUnlocked, false, "Disabling HUD locks panels")
for _, def in ipairs(NexusGamepad.HudElementDefs) do
	assert_eq(instA[def.field]:IsShown(), false, def.key .. " hidden when disabled")
	assert_eq(instA[def.field]:IsStyleOn("Moveable"), false, def.key .. " locked when disabled")
end

-- Verify Vehicle mode hides 3 clusters and shows VehicleBarForm
instA:SetEnabled(true)
player_in_vehicle = true
instA:ApplyHudState()
assert_eq(instA.wndLeftCluster:IsShown(), false)
assert_eq(instA.wndCenterCluster:IsShown(), false)
assert_eq(instA.wndRightCluster:IsShown(), false)
assert_eq(instA.wndVehicleBarForm:IsShown(), true)
player_in_vehicle = false
instA:ApplyHudState()
assert_eq(instA.wndLeftCluster:IsShown(), true)
assert_eq(instA.wndVehicleBarForm:IsShown(), false)

-- 11. #1027: an Options change made while Controller Mode is on survives the next login
local ACCT = GameLib.CodeEnumAddonSaveLevel.Account
local dash = "player.doubleTapToDash"
local dashBack = "player.directionalDashBackward"
local function login(tSaved)
	local inst = NexusGamepad:new()
	inst:OnLoad()
	if tSaved then inst:OnRestore(ACCT, tSaved) end
	inst:OnDocumentReady()
	inst.bEnabled = true
	inst:ApplyControllerCVars()
	return inst
end
mock_cvars[dash] = false
mock_cvars[dashBack] = false
mock_cvars[lookIdle] = false
local instC = login(nil)
assert_eq(mock_cvars[dash], true, "Controller Mode turns double-tap dash on")
assert_eq(mock_cvars[dashBack], true, "Controller Mode turns directional dash backward on")
assert_eq(instC.tSavedCVars[dash], false, "the player's own double-tap dash is kept as the original")
mock_cvars[dash] = false -- the player switches double-tap dash off in Options during the session
local instD = login(instC:OnSave(ACCT))
assert_eq(mock_cvars[dash], false, "#1027: the player's Options change is not forced back at the next login")
assert_eq(mock_cvars[dashBack], true, "untouched switches stay forced")
assert_eq(instD.tPlayerCVars[dash], true, "the changed switch now belongs to the player")
assert_eq(instD.tSavedCVars[dash], false, "the mouse-look bridge sees the player's choice as their own value")
mock_cvars[dash] = false
local instE = login(instD:OnSave(ACCT))
assert_eq(mock_cvars[dash], false, "the player's switch stays theirs on later logins")
mock_cvars[dash] = true -- and they change their mind again: still theirs
instE:RestoreSavedCVars()
assert_eq(mock_cvars[dash], true, "turning Controller Mode off keeps the player's own switch")
assert_eq(mock_cvars[dashBack], false, "turning Controller Mode off restores untouched switches")
assert_eq(mock_cvars[lookIdle], false, "turning Controller Mode off restores mouse look")
assert_eq(instE.tForcedCVars, nil, "forced snapshot cleared when Controller Mode is off")
assert_eq(instE.tPlayerCVars, nil, "player snapshot cleared when Controller Mode is off")
mock_cvars[dash] = false
local instF = login({ tSavedCVars = { [dash] = false, [dashBack] = true } })
assert_eq(mock_cvars[dash], true, "a save from before #1027 (no forced snapshot) keeps forcing")
mock_cvars[dash] = true
mock_cvars[dashBack] = false -- changed in Options in the same session, before Controller Mode is turned off
instF:RestoreSavedCVars()
assert_eq(mock_cvars[dashBack], false, "an unmarked in-session Options change is kept on restore")
assert_eq(mock_cvars[dash], false, "an untouched switch is restored on turn-off")

print("PASS: NexusGamepad.test.lua (all layout, L1/LT-left R1/RT-right, unlock/lock, clamping, WindowManagement, save/restore, and reset assertions passed)")
