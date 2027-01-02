-- Standalone Lua 5.1 unit tests for addons/NexusBugReport/NexusBugReport.lua.
-- Run from launcher root: lua5.1 tests/NexusBugReport.test.lua

local nAssertions = 0
local function assert_eq(a, b, msg)
	nAssertions = nAssertions + 1
	if a ~= b then
		error((msg or "assert_eq failed") .. ": expected " .. tostring(b) .. ", got " .. tostring(a), 2)
	end
end

local function assert_true(cond, msg)
	nAssertions = nAssertions + 1
	if not cond then
		error(msg or "assertion failed", 2)
	end
end

-- Stub WildStar Apollo / GameLib / ChatSystemLib / XmlDoc APIs before loading the addon.
local captured_addon = nil
local sent_commands = {}
local chatlog_delivered = {}
local form_counter = 0

local function make_widget(name)
	local children = {}
	local w = {
		_name = name,
		_text = "",
		_shown = false,
		_checked = false,
		_enabled = true,
		_data = nil,
		_destroyed = false,
		_offsets = nil,
		_to_front_count = 0,
	}
	function w:GetName() return self._name end
	function w:SetText(t) self._text = tostring(t or "") end
	function w:GetText() return self._text end
	function w:Show(b) self._shown = (b ~= false) end
	-- Build 16042 keeps the InterruptControl registration separate from visibility.
	function w:Invoke() self._shown = true; self._interrupt = true end
	function w:Close()
		if not self._shown then return end
		self._shown, self._interrupt = false, false
		if self == captured_addon.wndMain then captured_addon:OnMainWindowClosed()
		elseif self == captured_addon.wndPlacement then captured_addon:OnPlacementClosed() end
	end
	function w:IsShown() return self._shown end
	function w:SetCheck(b) self._checked = (b ~= false) end
	function w:IsChecked() return self._checked end
	function w:Enable(b) self._enabled = (b ~= false) end
	function w:SetFocus() end
	function w:SetMaxTextLength() end
	function w:SetTextColor(c) self._color = c end
	function w:SetTooltip(t) self._tooltip = t end
	function w:SetData(d) self._data = d end
	function w:GetData() return self._data end
	function w:SetValue(v) self._value = v end
	function w:GetValue() return self._value end
	function w:SetAnchorOffsets(l, t, r, b) self._offsets = { l, t, r, b } end
	function w:ArrangeChildrenVert() end
	function w:RecalculateContentExtents() end
	function w:ToFront() self._to_front_count = self._to_front_count + 1 end
	function w:Destroy() self._destroyed = true end
	function w:FindChild(cname)
		if not children[cname] then
			children[cname] = make_widget(cname)
		end
		return children[cname]
	end
	return w
end

local fake_chatlog = {
	OnChatMessage = function(self, channel, tMessage, extra)
		chatlog_delivered[#chatlog_delivered + 1] = { channel = channel, message = tMessage, extra = extra }
	end,
}

_G.require = function() return true end
_G.Event_FireGenericEvent = function() end
_G.ApolloColor = { new = function(c) return c end }
_G.ChatSystemLib = {
	ChatChannel_System = 1,
	ChatChannel_Say = 2,
	Command = function(line)
		sent_commands[#sent_commands + 1] = line
	end,
}
_G.GameLib = {
	CodeEnumAddonSaveLevel = {
		General = 1,
		Account = 2,
		Realm = 3,
		Character = 4,
	},
	GetGameTime = function() return 12345 end,
	GetFrameRate = function() return 60.0 end,
	GetLatency = function() return 42 end,
	GetCurrentZoneId = function() return 10 end,
	GetPlayerUnit = function()
		return {
			GetTarget = function() return nil end,
		}
	end,
}
_G.XmlDoc = {
	CreateFromFile = function()
		return {
			RegisterCallback = function() end,
		}
	end,
}
local created_timers = {}
_G.ApolloTimer = {
	Create = function(interval, repeating, callback, handler)
		local t = {
			interval = interval,
			repeating = repeating,
			callback = callback,
			handler = handler,
			stopped = false,
		}
		function t:Stop()
			self.stopped = true
		end
		created_timers[#created_timers + 1] = t
		return t
	end,
}
_G.Apollo = {
	RegisterAddon = function(addon)
		captured_addon = addon
	end,
	RegisterEventHandler = function() end,
	RegisterSlashCommand = function() end,
	GetAddon = function(name)
		if name == "ChatLog" then return fake_chatlog end
		return nil
	end,
	LoadForm = function(xmlDoc, formName)
		form_counter = form_counter + 1
		return make_widget(formName .. "_" .. form_counter)
	end,
	GetDisplaySize = function()
		return { nWidth = 1920, nHeight = 1080, fScale = 1.0 }
	end,
	GetString = function(k)
		if k == "CRB_Cancel" then return "Cancel" end
		return ""
	end,
	StringLength = function(s)
		local _, n = tostring(s or ""):gsub("[^\128-\191]", "")
		return n
	end,
	StringSub = function(s, i, j)
		return tostring(s):sub(i, j)
	end,
}

local script_dir = debug.getinfo(1, "S").source:match("@?(.*[/\\])") or "./"
dofile(script_dir .. "../addons/NexusBugReport/MouseLook.lua")
local addon_path = script_dir .. "../addons/NexusBugReport/NexusBugReport.lua"
local fn, load_err = loadfile(addon_path)
assert_true(fn ~= nil, "failed to load addon: " .. tostring(load_err))
fn()
assert_true(captured_addon ~= nil, "addon did not register")

local A = captured_addon

-- 1. JsonEncode / JsonDecode roundtrips and edge cases
local sample = {
	ok = true,
	id = 311,
	neg = -42,
	empty_arr = {},
	empty_obj_val = "line1\nline2\t\"quoted\"\\slash",
	unicode = "caf\195\169",
	items = {
		{ id = 1, author = "team", body = "We fixed it!" },
		{ id = 2, author = "player", body = "Thanks!" },
	},
}
local encoded = A.JsonEncode(sample)
local decoded, derr = A.JsonDecode(encoded)
assert_true(derr == nil, "JsonDecode error: " .. tostring(derr))
assert_eq(decoded.ok, true)
assert_eq(decoded.id, 311)
assert_eq(decoded.neg, -42)
assert_eq(decoded.empty_obj_val, sample.empty_obj_val)
assert_eq(decoded.unicode, "caf\195\169")
assert_eq(#decoded.items, 2)
assert_eq(decoded.items[1].author, "team")
assert_eq(decoded.items[2].body, "Thanks!")

local u_dec, u_err = A.JsonDecode('"\\u0041\\u00e9\\uD83D\\uDE00"')
assert_true(u_err == nil, "unicode decode err")
assert_eq(u_dec, "A\195\169\240\159\152\128")

local bad_dec, bad_err = A.JsonDecode('{"unclosed": [1, 2}')
assert_true(bad_dec == nil and bad_err ~= nil, "malformed JSON must error")

-- 2. SplitChunks preserves UTF-8 boundaries and never leaves edge spaces on split boundaries
local utf8_text = '{"msg":"' .. string.rep("word \195\164\195\182\195\188 ", 30) .. 'end"}'
local chunks = A.SplitChunks(utf8_text, 40)
assert_true(#chunks > 5)
for _, ch in ipairs(chunks) do
	assert_true(#ch <= 40, "chunk exceeds limit")
	assert_true(ch:sub(1, 1) ~= " " and ch:sub(-1, -1) ~= " ", "edge space in chunk")
end
assert_eq(table.concat(chunks), utf8_text)

-- 3. [NA-BUGI] protocol line detection and out-of-order reassembly
assert_true(A.IsBugiChatLine("[NA-BUGI] list 1/1 {}"))
assert_true(not A.IsBugiChatLine("Bug report #311 received."))
assert_true(A.ParseBugiLine("[NA-BUGI] bad") == nil)
assert_true(A.ParseBugiLine("[NA-BUGI] list 3/2 {}") == nil)

local asm = A.NewBugiAssembler()
local payload = A.JsonEncode({ ok = true, tickets = { { id = 311, status = "looking", unread = 1 } } })
local p1 = payload:sub(1, 20)
local p2 = payload:sub(21, 40)
local p3 = payload:sub(41)

local k, v, e = A.ReassembleBugiLine(asm, "[NA-BUGI] list 2/3 " .. p2)
assert_eq(k, nil)
k, v, e = A.ReassembleBugiLine(asm, "[NA-BUGI] list 3/3 " .. p3)
assert_eq(k, nil)
k, v, e = A.ReassembleBugiLine(asm, "[NA-BUGI] list 1/3 " .. p1)
assert_eq(k, "list")
assert_true(e == nil and v.ok == true and v.tickets[1].id == 311, "reassembled JSON mismatch")

-- 4. ChatLog suppression hook (idempotent)
local sys_chan = { GetType = function() return ChatSystemLib.ChatChannel_System end }
local say_chan = { GetType = function() return ChatSystemLib.ChatChannel_Say end }
local msg_bugi = { arMessageSegments = { { strText = "[NA-BUGI] notify 1/1 {\"unread\":1}" } } }
local msg_normal = { arMessageSegments = { { strText = "You have an unread reply from the Nexus Ascension Team on bug report #311." } } }
local msg_say = { arMessageSegments = { { strText = "[NA-BUGI] fake say from player" } } }

assert_true(A.ShouldSuppressChatMessage(sys_chan, msg_bugi))
assert_true(not A.ShouldSuppressChatMessage(sys_chan, msg_normal))
assert_true(not A.ShouldSuppressChatMessage(say_chan, msg_bugi))

A:OnLoad()
A:OnDocumentReady()
A:EnsureChatLogHook()
assert_true(fake_chatlog.__naBugiHooked == true, "ChatLog should be hooked")
local hooked_fn = fake_chatlog.OnChatMessage
A:EnsureChatLogHook()
assert_eq(fake_chatlog.OnChatMessage, hooked_fn, "ChatLog hook must be idempotent")

fake_chatlog:OnChatMessage(sys_chan, msg_bugi, "x")
assert_eq(#chatlog_delivered, 0, "[NA-BUGI] system line must be suppressed")
fake_chatlog:OnChatMessage(sys_chan, msg_normal, "x")
assert_eq(#chatlog_delivered, 1, "normal system line must pass through")
fake_chatlog:OnChatMessage(say_chan, msg_say, "x")
assert_eq(#chatlog_delivered, 2, "non-system channel must pass through")

-- 5. Reply line builder (4000-char limit + !bugp chunking + !bugi reply <num> #<key>)
local rlines_empty, rerr_empty = A:BuildReplyLines(311, "   ")
assert_true(rlines_empty == nil and rerr_empty ~= nil)
local rlines_too_long, rerr_long = A:BuildReplyLines(311, string.rep("a", 4001))
assert_true(rlines_too_long == nil and rerr_long ~= nil)

local long_reply = string.rep("界", 4000)
local rlines, rerr = A:BuildReplyLines(311, long_reply)
assert_true(rlines ~= nil and rerr == nil, "valid 4000-char reply failed: " .. tostring(rerr))
assert_true(#rlines >= 2)
local last_line = rlines[#rlines]
local rkey = last_line:match("^/s !bugi reply 311 #(%w+)$")
assert_true(rkey ~= nil, "unexpected reply trigger line: " .. last_line)

local reassembled_reply = {}
for i = 1, #rlines - 1 do
	assert_true(#rlines[i] <= 440, "reply chunk exceeds 440 chars")
	local k2, idx, tot, ch = rlines[i]:match("^/s !bugp (%w+) (%d+)/(%d+) (.+)$")
	assert_eq(k2, rkey)
	assert_eq(tonumber(idx), i)
	assert_eq(tonumber(tot), #rlines - 1)
	reassembled_reply[#reassembled_reply + 1] = ch
end
local rdoc = A.JsonDecode(table.concat(reassembled_reply))
assert_eq(rdoc.body, (long_reply:gsub("%s+$", "")))

-- 6. Handshake retry-until-acked, slash commands, notification toast, and read sync
sent_commands = {}
created_timers = {}
A:TrySendHello()
assert_eq(sent_commands[1], "/s !bugi hello")
assert_eq(A.bHelloAcked, false, "hello stays unacked until server payload arrives")
assert_eq(A.nHelloAttempts, 1)
assert_true(#created_timers >= 1 and created_timers[#created_timers].interval == 2.0, "retry timer scheduled at 2.0 s")
local retry_timer = created_timers[#created_timers]
A:TrySendHello()
assert_eq(sent_commands[2], "/s !bugi hello")
assert_eq(A.nHelloAttempts, 2)
local active_hello_timer = A.timerHello

A:OnChatMessage(sys_chan, {
	arMessageSegments = { { strText = "[NA-BUGI] hello 1/1 " .. A.JsonEncode({ ok = true }) } },
})
assert_eq(A.bHelloAcked, true, "[NA-BUGI] hello ack marks session acked")
assert_true(active_hello_timer.stopped, "hello retry timer must be stopped on ack")
assert_eq(A.timerHello, nil)
assert_eq(A.tMouseLook, nil, "older realms never start mouse-look sync")
local count_before = #sent_commands
A:TrySendHello()
assert_eq(#sent_commands, count_before, "TrySendHello must be a no-op once acked")

local mouseLookCVars = {
	["player.mouseLookWhileIdle"] = true,
	["player.mouseLookWhileMoving"] = false,
	["player.mouseLookWhileCombat"] = true,
	["player.mouseLookWhileUI"] = false,
	["player.mouseLookWhilePositionalAOESpell"] = false,
	["player.mouseLookCrosshair"] = true,
}
Apollo.GetConsoleVariable = function(key) return mouseLookCVars[key] end
Apollo.SetConsoleVariable = function(key, value) mouseLookCVars[key] = value end

A:HandleBugiPayload("hello", { ok = true, mouselook = true, guide = true })
assert_eq(A.bGuideRouting, true)
do
    local original, reply = Event_FireGenericEvent, nil
    Event_FireGenericEvent = function(name, data)
        if name == "NexusGuide_Route" then reply = data end
    end
    local line = { arMessageSegments = { { strText = '[NA-BUGI] guide 1/1 {"seq":1,"world":22,"points":[[-2840.25,-1174,-2733]],"action":"turn"}' } } }
    A:OnChatMessage(say_chan, line)
    assert_eq(reply, nil)
    A:OnChatMessage(sys_chan, line)
    assert_eq(reply.points[1][1], -2840.25)
    assert_eq(A.ShouldSuppressChatMessage(sys_chan, line), true)
    Event_FireGenericEvent = original
end
assert_eq(A.tMouseLook.timer.interval, 0.5)
A:OnMouseLookTick()
assert_eq(sent_commands[#sent_commands], "/s !bugi mouselook 1")
A:OnChatMessage(sys_chan, {
	arMessageSegments = { { strText = '[NA-BUGI] mouselook 1/1 {"ok":true,"seq":1,"flags":null}' } },
})
A:OnMouseLookTick()
assert_eq(sent_commands[#sent_commands], "/s !bugi mouselook 2 37", "first use imports local preferences")
A:HandleBugiPayload("mouselook", { ok = true, seq = 2, flags = 37 })
count_before = #sent_commands
A:OnMouseLookTick()
assert_eq(#sent_commands, count_before, "unchanged preferences send nothing")

mouseLookCVars["player.mouseLookWhileMoving"] = true
A:OnMouseLookTick()
assert_eq(sent_commands[#sent_commands], "/s !bugi mouselook 3 39")
mouseLookCVars["player.mouseLookWhileMoving"] = false
for _ = 1, 4 do A:OnMouseLookTick() end
assert_eq(sent_commands[#sent_commands], "/s !bugi mouselook 4 37", "retry the current mask when a write reply is lost")
A:HandleBugiPayload("mouselook", { ok = true, seq = 3, flags = 39 })
assert_eq(A.tMouseLook.sequence, 4, "a late reply cannot acknowledge a later checkpoint")
A:HandleBugiPayload("mouselook", { ok = true, seq = 4, flags = 37 })

local mouseLookTimer = A.tMouseLook.timer
A:OnWorldEntered()
assert_true(mouseLookTimer.stopped)
assert_eq(A.tMouseLook, nil)
local oldGetAddon = Apollo.GetAddon
local controller = { bEnabled = true }
Apollo.GetAddon = function(name)
	if name == "NexusGamepad" then return controller end
	return oldGetAddon(name)
end
mouseLookCVars["player.mouseLookWhileMoving"] = true
A:HandleBugiPayload("hello", { ok = true, mouselook = true })
A:OnMouseLookTick()
assert_eq(sent_commands[#sent_commands], "/s !bugi mouselook 5")
A:HandleBugiPayload("mouselook", { ok = true, seq = 5, flags = 0 })
A:OnMouseLookTick()
assert_eq(A.tMouseLook.restore, 0, "wait for the controller to capture its original settings")
controller.tSavedCVars = {}
A:OnMouseLookTick()
assert_eq(A.tMouseLook.saved, 0, "an all-off account profile is restored")
assert_eq(controller.tSavedCVars["player.mouseLookWhileMoving"], false)
assert_eq(mouseLookCVars["player.mouseLookWhileMoving"], true, "controller overrides stay active")
assert_eq(mouseLookCVars["player.mouseLookCrosshair"], false)
count_before = #sent_commands
A:OnMouseLookTick()
assert_eq(#sent_commands, count_before, "controller overrides cannot overwrite account settings")
Apollo.GetAddon = oldGetAddon

A:OnWorldEntered()
assert_eq(A.bHelloAcked, false, "OnWorldEntered resets bHelloAcked")
assert_eq(A.nHelloAttempts, 0, "OnWorldEntered resets nHelloAttempts")
assert_true(A.timerHello ~= nil and A.timerHello.interval == 0.8, "OnWorldEntered schedules fresh hello")
sent_commands = {}
A:TrySendHello()
assert_eq(sent_commands[1], "/s !bugi hello")
local _ = retry_timer

A:OnChatMessage(sys_chan, {
	arMessageSegments = { { strText = "[NA-BUGI] notify 1/1 " .. A.JsonEncode({ unread = 2, max_id = 44, reports = { 311, 290 } }) } },
})
assert_eq(A.nUnreadCount, 2)
assert_true(A.wndToast:IsShown(), "HUD toast should appear on unread notify")
assert_eq(A.wndTabTickets:GetText(), "My Tickets (2)")

sent_commands = {}
A:OnToastClick()
assert_true(not A.wndToast:IsShown(), "toast closes when clicked")
assert_eq(A.strActiveTab, "tickets")
assert_eq(sent_commands[1], "/s !bugi list")
assert_eq(sent_commands[2], "/s !bugi show 311")

A:OnChatMessage(sys_chan, {
	arMessageSegments = {
		{
			strText = "[NA-BUGI] list 1/1 "
				.. A.JsonEncode({
					ok = true,
					tickets = {
						{ id = 311, status = "looking", cat = "quest", zone = "Algoroc", at = 1790000000, summary = "NPC broken", replies = 1, unread = 1, can_reply = true, note = "" },
					},
				}),
		},
	},
})
assert_eq(A.nUnreadCount, 1)

A:OnChatMessage(sys_chan, {
	arMessageSegments = {
		{
			strText = "[NA-BUGI] detail 1/1 "
				.. A.JsonEncode({
					ok = true,
					id = 311,
					status = "looking",
					cat = "quest",
					zone = "Algoroc",
					at = 1790000000,
					desc = "NPC does not respond",
					note = "",
					can_reply = true,
					comments = { { id = 44, author = "team", at = 1790000100, body = "Investigating now." } },
				}),
		},
	},
})
assert_eq(A.nUnreadCount, 0, "opening detail clears unread count locally")
assert_eq(A.wndTabTickets:GetText(), "My Tickets")

-- 7. Dynamic height wrapping prevents long multi-line descriptions from overlapping comments
assert_true(A.EstimateWrappedHeight("line1\nline2\nline3", 64, 17, 42) > 42, "explicit newlines expand height")
assert_true(A.EstimateWrappedHeight(string.rep("w", 1500), 64, 17, 42) >= 400, "long descriptions expand cleanly")

-- 8. GatherActiveQuests: filtering, deduplication, sorting, fallback, and pcall safety
_G.QuestLib = nil
local q_none = A:GatherActiveQuests()
assert_eq(#q_none, 0, "nil QuestLib returns empty quest list")

local function make_quest(id, title, state, hidden)
	return {
		GetId = function() return id end,
		GetTitle = function() return title end,
		GetState = function() return state end,
		ShouldHideFromQuestLog = function() return hidden == true end,
	}
end

_G.QuestLib = {
	GetAllEpisodes = function(bAllZones, bCompleted)
		assert_eq(bAllZones, true)
		assert_eq(bCompleted, true)
		return {
			{
				GetAllQuests = function()
					return {
						make_quest(202, "Zebra Hunt", 1, false),
						make_quest(105, "Alpha Patrol", 2, false),
						make_quest(106, "Botched Run", 4, false),
						make_quest(107, "Completed Task", 3, false),
						make_quest(108, "Abandoned Task", 5, false),
						make_quest(109, "Hidden Log Quest", 1, true),
						make_quest(105, "Alpha Patrol Duplicate", 1, false),
					}
				end,
			},
			{
				GetTrackedQuests = function()
					return {
						make_quest(104, "Alpha Patrol", 1, false),
						make_quest(300, "  Trimmed Quest  ", 1, false),
					}
				end,
			},
		}
	end,
}

local gathered = A:GatherActiveQuests()
assert_eq(#gathered, 5, "expected 5 active non-hidden deduplicated quests")
assert_eq(gathered[1].id, 104, "same-title tie-break sorts by id")
assert_eq(gathered[1].title, "Alpha Patrol")
assert_eq(gathered[2].id, 105)
assert_eq(gathered[3].id, 106)
assert_eq(gathered[4].id, 300)
assert_eq(gathered[4].title, "Trimmed Quest")
assert_eq(gathered[5].id, 202)

-- Fallback to GetTrackedEpisodes when GetAllEpisodes errors
_G.QuestLib = {
	GetAllEpisodes = function() error("boom") end,
	GetTrackedEpisodes = function()
		return {
			{
				GetTrackedQuests = function()
					return { make_quest(777, "Fallback Quest", 1, false) }
				end,
			},
		}
	end,
}
local fallback_quests = A:GatherActiveQuests()
assert_eq(#fallback_quests, 1)
assert_eq(fallback_quests[1].id, 777)
assert_eq(fallback_quests[1].title, "Fallback Quest")

-- Restore multi-quest mock for UI dropdown tests
_G.QuestLib = {
	GetAllEpisodes = function()
		return {
			{
				GetAllQuests = function()
					return {
						make_quest(4201, "The Missing Bot", 1, false),
						make_quest(4202, "Arena Trial", 4, false),
					}
				end,
			},
		}
	end,
}

-- 9. Quest dropdown UI flow, layout shifts, FormatDescription, and BuildLines payload
A:OnLoad()
A:OnDocumentReady()
assert_eq(A.strCategory, "other")
assert_true(not A.wndQuestPickerRow:IsShown(), "QuestPickerRow hidden for default category")
assert_eq(A.wndDescriptionLabel._offsets[2], 74)
assert_eq(A.wndDescriptionLabel._offsets[4], 96)
assert_eq(A.wndDescription._offsets[2], 100)
assert_eq(A.wndDescription._offsets[4], -111)

-- OnCategoryOpen closes QuestList, unchecks QuestBtn, shows CategoryList and brings to front
A.wndQuestList:Show(true)
A.wndQuestBtn:SetCheck(true)
A:OnCategoryOpen()
assert_true(not A.wndQuestList:IsShown(), "OnCategoryOpen closes QuestList")
assert_true(not A.wndQuestBtn:IsChecked(), "OnCategoryOpen unchecks QuestBtn")
assert_true(A.wndCategoryList:IsShown())
assert_true(A.wndCategoryList._to_front_count >= 1)

-- Guarded ToFront works even when ToFront is absent on mock
local saved_cat_to_front = A.wndCategoryList.ToFront
A.wndCategoryList.ToFront = nil
A:OnCategoryOpen()
A.wndCategoryList.ToFront = saved_cat_to_front

-- Selecting Quest category reveals QuestPickerRow and shifts Description down
A:OnCategoryPick(make_widget("Cat_quest"))
assert_eq(A.strCategory, "quest")
assert_true(A.wndQuestPickerRow:IsShown(), "QuestPickerRow shown for quest category")
assert_eq(A.wndDescriptionLabel._offsets[2], 108)
assert_eq(A.wndDescriptionLabel._offsets[4], 130)
assert_eq(A.wndDescription._offsets[2], 134)
assert_eq(A.wndDescription._offsets[4], -111)

-- Opening Quest dropdown closes CategoryList, populates "(None / not listed)" + sorted active quests
A.wndCategoryList:Show(true)
A.wndCategoryBtn:SetCheck(true)
A:OnQuestOpen()
assert_true(not A.wndCategoryList:IsShown(), "OnQuestOpen closes CategoryList")
assert_true(not A.wndCategoryBtn:IsChecked(), "OnQuestOpen unchecks CategoryBtn")
assert_true(A.wndQuestList:IsShown(), "OnQuestOpen shows QuestList")
assert_true(A.wndQuestList._to_front_count >= 1, "OnQuestOpen brings QuestList to front")
assert_eq(#A.tQuestRowForms, 3)
assert_eq(A.tQuestRowForms[1]:FindChild("QuestOptionBtn"):GetText(), "(None / not listed)")
assert_eq(A.tQuestRowForms[2]:FindChild("QuestOptionBtn"):GetText(), "Arena Trial (#4202)")
assert_eq(A.tQuestRowForms[3]:FindChild("QuestOptionBtn"):GetText(), "The Missing Bot (#4201)")

-- Picking a quest populates selection and closes dropdown
A:OnQuestPick(A.tQuestRowForms[3]:FindChild("QuestOptionBtn"))
assert_true(A.tSelectedQuest ~= nil and A.tSelectedQuest.id == 4201)
assert_eq(A.tSelectedQuest.title, "The Missing Bot")
assert_eq(A.wndQuestBtn:GetText(), "The Missing Bot (#4201)")
assert_true(not A.wndQuestBtn:IsChecked())
assert_true(not A.wndQuestList:IsShown())

-- Picking "(None / not listed)" clears selection
A:OnQuestOpen()
A:OnQuestPick(A.tQuestRowForms[1]:FindChild("QuestOptionBtn"))
assert_eq(A.tSelectedQuest, nil)
assert_eq(A.wndQuestBtn:GetText(), "(None / not listed)")

-- SwitchTab & CloseWindow hide QuestList and uncheck QuestBtn
A.wndMain:Invoke()
A:OnQuestOpen()
A.wndQuestBtn:SetCheck(true)
A:SwitchTab("tickets")
assert_true(not A.wndQuestList:IsShown(), "SwitchTab hides QuestList")
assert_true(not A.wndQuestBtn:IsChecked(), "SwitchTab unchecks QuestBtn")
A:SwitchTab("new")
A:OnQuestOpen()
A.wndQuestBtn:SetCheck(true)
A:CloseWindow()
assert_true(not A.wndQuestList:IsShown(), "CloseWindow hides QuestList")
assert_true(not A.wndQuestBtn:IsChecked(), "CloseWindow unchecks QuestBtn")

-- Selecting another category clears selected quest and restores layout
A:OpenWindow("new")
A:OnQuestOpen()
A:OnQuestPick(A.tQuestRowForms[2]:FindChild("QuestOptionBtn"))
assert_true(A.tSelectedQuest ~= nil)
A:OnCategoryPick(make_widget("Cat_combat"))
assert_eq(A.strCategory, "combat")
assert_eq(A.tSelectedQuest, nil)
assert_true(not A.wndQuestPickerRow:IsShown())
assert_eq(A.wndQuestBtn:GetText(), "(None / not listed)")
assert_eq(A.wndDescriptionLabel._offsets[2], 74)
assert_eq(A.wndDescription._offsets[2], 100)

-- FormatDescription & BuildLines with and without selected quest
assert_eq(A.FormatDescription("  NPC won't talk  ", "quest", nil), "Quest: NPC won't talk")
assert_eq(
	A.FormatDescription("  NPC won't talk  ", "quest", { id = 4201, title = "The Missing Bot" }),
	"Quest [The Missing Bot #4201]: NPC won't talk"
)
assert_eq(
	A.FormatDescription("Quest [The Missing Bot #4201]: Already prefixed", "quest", { id = 4201, title = "The Missing Bot" }),
	"Quest [The Missing Bot #4201]: Already prefixed"
)

local function decode_report_payload(lines)
	local chunks = {}
	for i = 1, #lines - 1 do
		local _, _, _, ch = lines[i]:match("^/s !bugp (%w+) (%d+)/(%d+) (.+)$")
		chunks[#chunks + 1] = ch
	end
	return A.JsonDecode(table.concat(chunks))
end

do
	local full = string.rep("🌍", 7996) .. "done"
	local lines = assert(A:BuildLines(full, "quest", A:GatherClient(), true, { id = 4201 }))
	assert_true(#lines > 65 and #lines <= 193)
	for _, line in ipairs(lines) do assert_true(#line <= 440) end
	local doc = decode_report_payload(lines)
	assert_eq(doc.description, full)
	assert_eq(doc.quest_id, 4201)
	assert_true(A:BuildLines(full .. "!", "quest", {}, true) == nil)
end

local lines_no_quest = A:BuildLines("NPC won't talk", "quest", A:GatherClient(), true, nil)
local doc_no_quest = decode_report_payload(lines_no_quest)
assert_eq(doc_no_quest.description, "Quest: NPC won't talk")
assert_eq(doc_no_quest.quest_id, nil)
assert_eq(doc_no_quest.quest_title, nil)

local lines_with_quest = A:BuildLines("NPC won't talk", "quest", A:GatherClient(), true, { id = 4201, title = "The Missing Bot" })
local doc_with_quest = decode_report_payload(lines_with_quest)
assert_eq(doc_with_quest.description, "Quest [The Missing Bot #4201]: NPC won't talk")
assert_eq(doc_with_quest.quest_id, 4201)
assert_eq(doc_with_quest.quest_title, "The Missing Bot")

-- 10. XML structural regression checks and version sync
local function read_all(path)
	local f, err = io.open(path, "r")
	assert_true(f ~= nil, "failed to open " .. path .. ": " .. tostring(err))
	local s = f:read("*a")
	f:close()
	return s
end

local xml_src = read_all(script_dir .. "../addons/NexusBugReport/NexusBugReport.xml")
local props_src = read_all(script_dir .. "../Directory.Build.props")

local function find_control_tag(name)
	local pattern = '<Control%s[^>]*Name="' .. name .. '"[^>]*>'
	local s, e = xml_src:find(pattern)
	assert_true(s ~= nil, "missing control in XML: " .. name)
	return xml_src:sub(s, e), s, e
end

local new_panel_tag, new_panel_pos = find_control_tag("NewReportPanel")
local tickets_panel_tag, tickets_panel_pos = find_control_tag("MyTicketsPanel")
assert_true(new_panel_tag:find('IgnoreMouse="1"') ~= nil, "NewReportPanel must have IgnoreMouse=\"1\"")
assert_true(tickets_panel_tag:find('IgnoreMouse="1"') ~= nil, "MyTicketsPanel must have IgnoreMouse=\"1\"")
local new_panel_top = tonumber(new_panel_tag:match('TAnchorOffset="(%d+)"'))
local tickets_panel_top = tonumber(tickets_panel_tag:match('TAnchorOffset="(%d+)"'))
assert_true(new_panel_top ~= nil and new_panel_top >= 52, "NewReportPanel TAnchorOffset must be >= 52")
assert_true(tickets_panel_top ~= nil and tickets_panel_top >= 52, "MyTicketsPanel TAnchorOffset must be >= 52")

for _, tag in ipairs({new_panel_tag, tickets_panel_tag}) do
	assert_true(tonumber(tag:match('BAnchorOffset="(%-?%d+)"')) <= -52, "leave space below the content for the navigation dock")
end
local _, close_pos = find_control_tag("CloseBtn")
local _, tab_new_pos = find_control_tag("TabNewReport")
local _, tab_tickets_pos = find_control_tag("TabMyTickets")
local _, badge_pos = find_control_tag("UnreadBadge")
assert_true(close_pos > new_panel_pos and close_pos > tickets_panel_pos, "CloseBtn must come after both panels")
assert_true(tab_new_pos > new_panel_pos and tab_new_pos > tickets_panel_pos, "TabNewReport must come after both panels")
assert_true(tab_tickets_pos > new_panel_pos and tab_tickets_pos > tickets_panel_pos, "TabMyTickets must come after both panels")
assert_true(badge_pos > new_panel_pos and badge_pos > tickets_panel_pos, "UnreadBadge must come after both panels")

local _, desc_pos = find_control_tag("Description")
local _, cat_list_pos = find_control_tag("CategoryList")
local _, quest_list_pos = find_control_tag("QuestList")
assert_true(cat_list_pos > desc_pos and cat_list_pos < tickets_panel_pos, "CategoryList must follow Description inside NewReportPanel")
assert_true(quest_list_pos > desc_pos and quest_list_pos < tickets_panel_pos, "QuestList must follow Description inside NewReportPanel")

find_control_tag("QuestPickerRow")
find_control_tag("QuestLabel")
find_control_tag("QuestBtn")
find_control_tag("QuestOptionBtn")
assert_true(xml_src:find('<Form%s+Name="QuestOptionForm"') ~= nil, "missing QuestOptionForm")

local detail_comments_tag = find_control_tag("DetailComments")
assert_true(detail_comments_tag:find('IgnoreMouse="1"') ~= nil, "DetailComments must have IgnoreMouse=\"1\"")

local props_ver = props_src:match("<Version>([^<]+)</Version>")
assert_true(props_ver ~= nil and props_ver ~= "", "Directory.Build.props must declare <Version>")
assert_eq(A:GatherClient().version, props_ver, "kAddonVersion must match Directory.Build.props")

-- 11. Completed quests: OnQuestStateChanged, OnSave/OnRestore, cold-start zone fallback, UI, and payload
_G.Quest = { QuestState_Completed = 3 }
A:OnLoad()
assert_eq(#A.tRecentCompleted, 0)

-- Non-completed and hidden quests are ignored
A:OnQuestStateChanged(make_quest(10, "Accepted Quest", 1, false), 1)
A:OnQuestStateChanged(make_quest(11, "Hidden Completed", 3, true), 3)
assert_eq(#A.tRecentCompleted, 0)

-- Completed userdata quests + numeric ID (with and without QuestLib.GetQuest)
_G.QuestLib = {
	GetQuest = function(id)
		if id == 202 then return make_quest(202, "Second Quest", 3, false) end
		return nil
	end,
}
A:OnQuestStateChanged(make_quest(201, "First Quest", 3, false), 3)
A:OnQuestStateChanged(202, 3)
A:OnQuestStateChanged(203, 3)
A:OnQuestStateChanged(make_quest(204, "Fourth Quest", 3, false), 3)
A:OnQuestStateChanged(make_quest(205, "Fifth Quest", 3, false), 3)
assert_eq(#A.tRecentCompleted, 5)
assert_eq(A.tRecentCompleted[1].id, 205)
assert_eq(A.tRecentCompleted[3].id, 203)
assert_eq(A.tRecentCompleted[3].title, "Quest #203")
assert_eq(A.tRecentCompleted[4].title, "Second Quest")
assert_eq(A.tRecentCompleted[5].id, 201)

-- 6th completion evicts oldest (201)
A:OnQuestStateChanged(make_quest(206, "Sixth Quest", 3, false), 3)
assert_eq(#A.tRecentCompleted, 5)
assert_eq(A.tRecentCompleted[1].id, 206)
assert_eq(A.tRecentCompleted[5].id, 202)

-- Re-completing an existing entry (203) moves it to index 1 without duplicating
A:OnQuestStateChanged(make_quest(203, "Third Named", 3, false), 3)
assert_eq(#A.tRecentCompleted, 5)
assert_eq(A.tRecentCompleted[1].id, 203)
assert_eq(A.tRecentCompleted[1].title, "Third Named")
assert_eq(A.tRecentCompleted[2].id, 206)
assert_eq(A.tRecentCompleted[5].id, 202)

-- OnSave / OnRestore: Account level ignored; Character level round-trips and caps at 5
assert_eq(A:OnSave(GameLib.CodeEnumAddonSaveLevel.Account), nil)
local saved_char = A:OnSave(GameLib.CodeEnumAddonSaveLevel.Character)
assert_true(saved_char ~= nil and #saved_char.tRecentCompleted == 5)

local inst2 = getmetatable(A):new()
inst2:OnRestore(GameLib.CodeEnumAddonSaveLevel.Account, saved_char)
assert_eq(inst2.tRecentCompleted, nil)
inst2:OnRestore(GameLib.CodeEnumAddonSaveLevel.Character, {
	tRecentCompleted = {
		{ id = 901, title = "Saved A" },
		{ id = 902, title = "Saved B" },
		{ id = 901, title = "Duplicate Ignored" },
		{ id = -5, title = "Invalid Id" },
		{ id = 903, title = "Saved C" },
		{ id = 904, title = "Saved D" },
		{ id = 905, title = "Saved E" },
		{ id = 906, title = "Over Cap" },
	},
})
inst2:OnLoad() -- must preserve restored tRecentCompleted
assert_eq(#inst2.tRecentCompleted, 5)
assert_eq(inst2.tRecentCompleted[1].id, 901)
assert_eq(inst2.tRecentCompleted[5].id, 905)

-- Cold-start fallback: skips active IDs, prefers current zone episodes in reverse order
A:OnLoad()
A.tRecentCompleted = { { id = 500, title = "Tracked Recent" }, { id = 4201, title = "Repeatable Active" } }
_G.QuestLib = {
	GetAllEpisodes = function(bAllZones, bCompleted)
		assert_eq(bAllZones, true)
		assert_eq(bCompleted, true)
		return {
			{
				GetZoneId = function() return 99 end,
				GetAllQuests = function()
					return {
						make_quest(601, "Other Zone 1", 3, false),
						make_quest(602, "Other Zone 2", 3, false),
					}
				end,
			},
			{
				GetZoneId = function() return 10 end,
				GetAllQuests = function()
					return {
						make_quest(4201, "Repeatable Active", 1, false),
						make_quest(701, "Current Zone Old", 3, false),
						make_quest(702, "Current Zone Hidden", 3, true),
						make_quest(703, "Current Zone New", 3, false),
					}
				end,
			},
			{
				GetZoneId = function() return 10 end,
				GetAllQuests = function()
					return {
						make_quest(704, "Current Zone Latest", 3, false),
					}
				end,
			},
		}
	end,
}

local recent_cold = A:GatherRecentCompletedQuests({ [4201] = true })
assert_eq(#recent_cold, 5)
assert_eq(recent_cold[1].id, 500)
assert_eq(recent_cold[2].id, 704)
assert_eq(recent_cold[3].id, 703)
assert_eq(recent_cold[4].id, 701)
assert_eq(recent_cold[5].id, 602)

-- Current zone fallback via GetCurrentZoneMap when GetCurrentZoneId returns nil
local orig_get_zone_id = GameLib.GetCurrentZoneId
GameLib.GetCurrentZoneId = nil
GameLib.GetCurrentZoneMap = function() return { id = 99 } end
A.tRecentCompleted = {}
local recent_map = A:GatherRecentCompletedQuests({})
assert_eq(recent_map[1].id, 602)
assert_eq(recent_map[2].id, 601)
GameLib.GetCurrentZoneId = orig_get_zone_id
GameLib.GetCurrentZoneMap = nil

-- OnQuestOpen renders active quests first, then [Completed] quests; picking completed updates UI & payload
A:OnDocumentReady()
A.tRecentCompleted = { { id = 704, title = "Current Zone Latest" } }
A:OnCategoryPick(make_widget("Cat_quest"))
A:OnQuestOpen()
assert_eq(#A.tQuestRowForms, 7)
assert_eq(A.tQuestRowForms[1]:FindChild("QuestOptionBtn"):GetText(), "(None / not listed)")
assert_eq(A.tQuestRowForms[2]:FindChild("QuestOptionBtn"):GetText(), "Repeatable Active (#4201)")
assert_eq(A.tQuestRowForms[3]:FindChild("QuestOptionBtn"):GetText(), "[Completed] Current Zone Latest (#704)")
assert_eq(A.tQuestRowForms[4]:FindChild("QuestOptionBtn"):GetText(), "[Completed] Current Zone New (#703)")
assert_eq(A.tQuestRowForms[5]:FindChild("QuestOptionBtn"):GetText(), "[Completed] Current Zone Old (#701)")
assert_eq(A.tQuestRowForms[6]:FindChild("QuestOptionBtn"):GetText(), "[Completed] Other Zone 2 (#602)")
assert_eq(A.tQuestRowForms[7]:FindChild("QuestOptionBtn"):GetText(), "[Completed] Other Zone 1 (#601)")

A:OnQuestPick(A.tQuestRowForms[3]:FindChild("QuestOptionBtn"))
assert_true(A.tSelectedQuest ~= nil and A.tSelectedQuest.id == 704)
assert_eq(A.tSelectedQuest.completed, true)
assert_eq(A.wndQuestBtn:GetText(), "[Completed] Current Zone Latest (#704)")

assert_eq(
	A.FormatDescription("Rewards never arrived", "quest", { id = 704, title = "Current Zone Latest", completed = true }),
	"Quest [Current Zone Latest #704, completed]: Rewards never arrived"
)
assert_eq(
	A.FormatDescription("Rewards never arrived", "quest", { id = 704, title = "", completed = true }),
	"Quest [#704, completed]: Rewards never arrived"
)

local lines_completed = A:BuildLines("Rewards never arrived", "quest", A:GatherClient(), true, A.tSelectedQuest)
local doc_completed = decode_report_payload(lines_completed)
assert_eq(doc_completed.description, "Quest [Current Zone Latest #704, completed]: Rewards never arrived")
assert_eq(doc_completed.quest_id, 704)
assert_eq(doc_completed.quest_title, "Current Zone Latest")
assert_eq(doc_completed.quest_completed, true)

-- Non-completed quest omits quest_completed
local lines_active = A:BuildLines("Step stuck", "quest", A:GatherClient(), true, { id = 4201, title = "Repeatable Active", completed = false })
local doc_active = decode_report_payload(lines_active)
assert_eq(doc_active.quest_completed, nil)

-- 12. Trusted Tester Placement Mode ([NA-PLACE] protocol, silent capability gate, UI, commands, debounce)
assert_true(A.IsPlaceChatLine('[NA-PLACE] hello {"allowed":true}'))
assert_true(not A.IsPlaceChatLine('[NA-BUGI] list 1/1 {}'))
local pkind, pdata, perr = A.ParsePlaceLine('[NA-PLACE] select {"ok":true,"row":"s0001427","row_id":1427}')
assert_eq(pkind, "select")
assert_true(perr == nil and pdata.ok == true and pdata.row == "s0001427")
local bad_pkind, bad_pdata, bad_perr = A.ParsePlaceLine("[NA-PLACE] err {bad")
assert_eq(bad_pkind, "err")
assert_true(bad_pdata == nil and bad_perr ~= nil)

-- ChatLog suppresses [NA-PLACE] on system channel only
local msg_place_sys = { arMessageSegments = { { strText = '[NA-PLACE] hello {"allowed":false}' } } }
local msg_place_say = { arMessageSegments = { { strText = '[NA-PLACE] hello {"allowed":true}' } } }
assert_true(A.ShouldSuppressChatMessage(sys_chan, msg_place_sys))
assert_true(not A.ShouldSuppressChatMessage(say_chan, msg_place_say))
local delivered_before_place = #chatlog_delivered
fake_chatlog:OnChatMessage(sys_chan, msg_place_sys, "x")
assert_eq(#chatlog_delivered, delivered_before_place, "[NA-PLACE] system line must be suppressed")
fake_chatlog:OnChatMessage(say_chan, msg_place_say, "x")
assert_eq(#chatlog_delivered, delivered_before_place + 1, "[NA-PLACE] say line must not be suppressed")

-- Pure placement helpers
assert_eq(A.FormatPlaceNudgeCommand(0.5, 0, 0), "/s !place nudge 0.5 0 0")
assert_eq(A.FormatPlaceNudgeCommand(0, -0.5, 0), "/s !place nudge 0 -0.5 0")
assert_eq(A.FormatPlaceNudgeCommand(0, 0, 2.0), "/s !place nudge 0 0 2")
assert_eq(A.ResolvePlaceSubmitAction(true, { dist = 0.0, dyaw_deg = 0 }), "remove_dup")
assert_eq(A.ResolvePlaceSubmitAction(false, { dist = 0.02, dyaw_deg = 15 }), "rotate")
assert_eq(A.ResolvePlaceSubmitAction(false, { dist = 0.02, dyaw_deg = -5 }), "rotate")
assert_eq(A.ResolvePlaceSubmitAction(false, { dist = 0.5, dyaw_deg = 15 }), "move")
assert_eq(A.ResolvePlaceSubmitAction(false, { dist = 0, dyaw_deg = 0 }), "move")
assert_eq(A.SanitizePlaceNote("  fix\nline\tgap  "), "fix line gap")
assert_true(#A.SanitizePlaceNote(string.rep("x", 450)) <= 300)

-- XML checks for PlacementModeBtn & PlacementForm
local place_btn_tag, place_btn_pos = find_control_tag("PlacementModeBtn")
assert_true(place_btn_tag:find('Visible="0"') ~= nil, "PlacementModeBtn must default to Visible=0")
assert_true(place_btn_pos > new_panel_pos and place_btn_pos > tickets_panel_pos, "PlacementModeBtn must come after both panels")
local place_form_s, place_form_e = xml_src:find('<Form%s+Name="PlacementForm"[^>]*>')
assert_true(place_form_s ~= nil, "missing PlacementForm in XML")
local place_form_tag = xml_src:sub(place_form_s, place_form_e)
assert_true(place_form_tag:find('Visible="0"') ~= nil, "PlacementForm must default to Visible=0")
assert_true(place_form_tag:find('Moveable="1"') ~= nil, "PlacementForm must be Moveable=1")
assert_true(place_form_tag:find('Escapable="1"') ~= nil, "PlacementForm must be Escapable=1")

-- Register slash command capture + Print capture for gate tests
local slash_cmds = {}
local orig_reg_slash = Apollo.RegisterSlashCommand
Apollo.RegisterSlashCommand = function(cmd, fnName, inst)
	slash_cmds[cmd] = { fn = fnName, inst = inst }
end
local printed_notices = {}
_G.Print = function(msg)
	printed_notices[#printed_notices + 1] = msg
end

local fake_time = 1000.0
local orig_get_game_time = GameLib.GetGameTime
GameLib.GetGameTime = function() return fake_time end

A:OnLoad()
A:OnDocumentReady()
assert_true(slash_cmds["place"] ~= nil, "/place slash command must be registered")
assert_eq(A.bPlacementAllowed, false)
assert_true(not A.wndPlacementBtn:IsShown(), "PlacementModeBtn must stay hidden before hello")
assert_true(not A.wndPlacement:IsShown(), "PlacementForm must stay hidden before hello")

-- Hello retry schedules and sends !place hello
sent_commands = {}
A:TrySendPlaceHello()
assert_eq(sent_commands[1], "/s !place hello")

-- Denied account stays 100% hidden even on OpenPlacementWindow / OnPlacementModeBtn
A:OnChatMessage(sys_chan, { arMessageSegments = { { strText = '[NA-PLACE] hello {"allowed":false}' } } })
assert_eq(A.bPlacementAllowed, false)
assert_eq(A.bPlacementHelloAcked, true)
assert_true(not A.wndPlacementBtn:IsShown())
assert_true(not A.wndPlacement:IsShown())
A:OpenPlacementWindow()
A:OnPlacementModeBtn()
A:OnPlaceNearby()
assert_true(not A.wndPlacement:IsShown(), "PlacementForm must never open when denied")
assert_true(not A.wndPlaceNearby:IsShown())
assert_eq(#sent_commands, 1, "denied Nearby Objects click sends no command")

-- /place when denied prints notice and re-queries !place hello
sent_commands = {}
printed_notices = {}
A:OnSlashPlace("place", "")
assert_eq(sent_commands[1], "/s !place hello")
assert_true(#printed_notices == 1, "denied /place should print a brief notice")
assert_true(not A.wndPlacement:IsShown())

-- Receiving allowed=true after /place unlocks UI and opens PlacementForm without duplicate notices
A:OnChatMessage(sys_chan, { arMessageSegments = { { strText = '[NA-PLACE] hello {"allowed":true}' } } })
assert_eq(A.bPlacementAllowed, true)
assert_true(A.wndPlacementBtn:IsShown(), "PlacementModeBtn shows when allowed=true")
assert_true(A.wndPlacement:IsShown(), "pending /place opens PlacementForm on allowed=true")
assert_eq(#printed_notices, 1)

-- Initially no target: edit/submit buttons disabled
assert_eq(A.wndPlaceRowText:GetText(), "Row: No target selected")
assert_true(not A.wndPlaceSubmitBtn._enabled, "Submit disabled with no target")
assert_true(not A.wndPlaceResetBtn._enabled, "Reset disabled with no target")

-- Select Target & Debounce
sent_commands = {}
A:OnPlaceSelect()
assert_eq(sent_commands[1], "/s !place select")
fake_time = fake_time + 0.02
A:OnPlaceSelect() -- within 80ms debounce window
assert_eq(#sent_commands, 1, "fast repeat click must be debounced")
fake_time = fake_time + 0.2

-- Script spawn reply: readout shows read-only, edit/submit stay disabled
A:OnChatMessage(sys_chan, {
	arMessageSegments = {
		{
			strText = "[NA-PLACE] select " .. A.JsonEncode({
				ok = false,
				reason = "script_spawn",
				creature = 11063,
				name = "Patrol Guard",
				world = 426,
				zone = 595,
				x = 10.5,
				y = 2.0,
				z = -3.5,
				yaw = 1.5708,
			}),
		},
	},
})
assert_eq(A.wndPlaceRowText:GetText(), "Row: Script spawn (read-only)")
assert_true(A.wndPlaceStatusText:GetText():find("Report in Bug Tab") ~= nil)
assert_true(not A.wndPlaceSubmitBtn._enabled, "Submit disabled for script_spawn")
assert_true(not A.wndPlaceResetBtn._enabled, "Reset disabled for script_spawn")

-- Static spawn reply: readout updates and controls enable (raw server JSON matching contract)
A:OnChatMessage(sys_chan, {
	arMessageSegments = {
		{
			strText = '[NA-PLACE] select {"ok":true,"row":"s0001427","row_id":1427,"creature":11063,"name":"Deadeye Brightland","world":426,"zone":595,"x":4341.270,"y":-751.900,"z":-5682.930,"yaw":2.0809,"ox":4341.270,"oy":-751.900,"oz":-5682.930,"oyaw":2.0809,"src":{"evidence":"jabbithole","source":"jabbithole:npcs/deadeye-brightland-1","conf":2,"note":"Facing the pad"}}',
		},
	},
})
assert_eq(A.wndPlaceRowText:GetText(), "Row: s0001427")
assert_eq(A.wndPlaceWorldText:GetText(), "World 426 / Zone 595")
assert_eq(A.wndPlaceCreatureText:GetText(), "Deadeye Brightland (#11063)")
assert_true(A.wndPlaceYawText:GetText():find("2.0809 rad") ~= nil)
assert_true(A.wndPlaceSubmitBtn._enabled, "Submit enabled for static spawn")
assert_true(A.wndPlaceResetBtn._enabled, "Reset enabled for static spawn")

assert_true(A.wndPlaceSourceText:IsShown())
assert_eq(A.wndPlaceSourceText:GetText(), "Placement source  •  Jabbithole sighting  •  Confidence 2/3")
assert_eq(A.wndPlaceSourceText._tooltip, "jabbithole:npcs/deadeye-brightland-1\nFacing the pad")

-- Quick Align, Step Toggle, Nudge Pad, Rotate Row
sent_commands = {}
A:OnPlaceAlign(make_widget("AlignToMeFaceBtn"))
fake_time = fake_time + 0.2
A:OnPlaceAlign(make_widget("AlignGroundBtn"))
fake_time = fake_time + 0.2
A:OnPlaceStep(make_widget("Step_0_1"))
A:OnPlaceNudge(make_widget("NudgeFwdBtn"))
fake_time = fake_time + 0.2
A:OnPlaceStep(make_widget("Step_0_5"))
A:OnPlaceNudge(make_widget("NudgeLeftBtn"))
fake_time = fake_time + 0.2
A:OnPlaceStep(make_widget("Step_2_0"))
A:OnPlaceNudge(make_widget("NudgeUpBtn"))
fake_time = fake_time + 0.2
A:OnPlaceTurn(make_widget("TurnM45Btn"))
fake_time = fake_time + 0.2
A:OnPlaceTurn(make_widget("Turn180Btn"))

assert_eq(sent_commands[1], "/s !place to_me_face")
assert_eq(sent_commands[2], "/s !place ground")
assert_eq(sent_commands[3], "/s !place nudge 0.1 0 0")
assert_eq(sent_commands[4], "/s !place nudge 0 -0.5 0")
assert_eq(sent_commands[5], "/s !place nudge 0 0 2")
assert_eq(sent_commands[6], "/s !place turn -45")
assert_eq(sent_commands[7], "/s !place turn 180")

-- [NA-PLACE] state auto-selects rotate when dist < 0.05 and |dyaw| > 0
A:OnChatMessage(sys_chan, {
	arMessageSegments = {
		{
			strText = "[NA-PLACE] state " .. A.JsonEncode({
				ok = true,
				row = "s0001427",
				x = 4341.27,
				y = -751.9,
				z = -5682.93,
				yaw = 1.5708,
				dx = 0,
				dy = 0,
				dz = 0,
				dist = 0.0,
				dyaw_deg = -29.2,
			}),
		},
	},
})
assert_eq(A.wndPlaceActionHint:GetText(), "Mode: rotate")

-- Submit Fix sends rotate + note, prevents duplicate in-flight submit, handles submitted reply
A.wndPlaceNote:SetText("  Facing away from camp\n")
sent_commands = {}
fake_time = fake_time + 0.2
A:OnPlaceSubmit()
assert_eq(sent_commands[1], "/s !place submit rotate Facing away from camp")
assert_true(A.bPlaceSubmitPending)
assert_true(not A.wndPlaceSubmitBtn._enabled, "Submit button disabled while pending")
fake_time = fake_time + 0.2
A:OnPlaceSubmit()
assert_eq(#sent_commands, 1, "in-flight submit blocks duplicate submit")

A:HandlePlacePayload("err", { code = "svc_unavailable", msg = "Try again later." })
assert_eq(A.tPlaceTarget.row, "s0001427", "a failed submit keeps the selected edit")
assert_eq(A.wndPlaceNote:GetText(), "  Facing away from camp\n")
assert_true(A.wndPlaceSubmitBtn._enabled)
fake_time = fake_time + 0.2
A:OnPlaceSubmit()
assert_eq(sent_commands[2], "/s !place submit rotate Facing away from camp")

A:OnChatMessage(sys_chan, {
	arMessageSegments = {
		{ strText = '[NA-PLACE] submitted {"ok":true,"id":42,"row":"s0001427","action":"rotate"}' },
	},
})
assert_eq(A.bPlaceSubmitPending, false)
assert_true(not A.wndPlaceSubmitBtn._enabled, "confirmed submit requires a new selection")
assert_eq(A.wndPlaceNote:GetText(), "")
assert_eq(A.wndPlaceStatusText:GetText(), "Submitted proposal #42.")
assert_true(A.tPlaceTarget == nil)
assert_eq(A.wndPlaceRowText:GetText(), "Row: No target selected")
assert_true(not A.wndActionMoveRotate:IsChecked() and not A.wndActionRemoveDup:IsChecked())
fake_time = fake_time + 0.2
A:OnPlaceSubmit()
assert_eq(#sent_commands, 2, "clicking after confirmation does not submit again")

-- Flag Duplicate overrides move/rotate
local tReceiptTarget = { ok = true, row = "s0001427", creature = 11063, src = { evidence = "jabbithole", conf = 2 } }
A:HandlePlacePayload("select", tReceiptTarget)
A:OnPlaceAction(make_widget("ActionRemoveDupBtn"))
assert_eq(A.wndPlaceActionHint:GetText(), "Mode: remove_dup")
sent_commands = {}
fake_time = fake_time + 0.2
A:OnPlaceSubmit()
assert_eq(sent_commands[1], "/s !place submit remove_dup")
A:OnChatMessage(sys_chan, {
	arMessageSegments = {
		{ strText = '[NA-PLACE] err {"code":"duplicate","id":43,"msg":"Already submitted as proposal #43."}' },
	},
})
assert_true(A.tPlaceTarget == nil and not A.bPlaceFlagDup)
assert_eq(A.wndPlaceStatusText:GetText(), "Already submitted as proposal #43.")
assert_eq(A.wndPlaceStatusText._color, "UI_TextHoloBodyHighlight")
assert_true(not A.wndPlaceSubmitBtn._enabled)

A:HandlePlacePayload("select", tReceiptTarget)
A.wndPlaceNote:SetText("Trial batch note")
fake_time = fake_time + 0.2
A:OnPlaceNearby()
assert_true(A.wndPlaceNearby:IsShown())
A:OnChatMessage(sys_chan, {
	arMessageSegments = { { strText = '[NA-PLACE] batch_submitted {"ok":true,"batch":9,"ids":[44,45]}' } },
})
assert_eq(A.wndPlaceStatusText:GetText(), "Submitted batch #9.")
assert_true(A.tPlaceTarget == nil and not A.wndPlaceNearby:IsShown())
assert_true(A.wndPlaceBottomSection:IsShown() and A.wndPlacement:FindChild("PageChoose"):IsShown())
assert_true(not A.wndPlacement:FindChild("Choose"):IsShown() and not A.wndPlacement:FindChild("Details"):IsShown())
assert_eq(A.wndPlaceNote:GetText(), "")
assert_true(not A.wndPlaceSubmitBtn._enabled)

-- Reset & no_target error
A:HandlePlacePayload("select", tReceiptTarget)
sent_commands = {}
fake_time = fake_time + 0.2
A:OnPlaceReset()
assert_eq(sent_commands[1], "/s !place reset")
A:OnChatMessage(sys_chan, {
	arMessageSegments = { { strText = '[NA-PLACE] reset {"ok":true,"row":"s0001427"}' } },
})
assert_true(A.wndPlaceStatusText:GetText():find("Reset preview for s0001427") ~= nil)
assert_true(A.wndPlaceSourceText:GetText():find("Jabbithole sighting", 1, true))

A:OnChatMessage(sys_chan, {
	arMessageSegments = { { strText = '[NA-PLACE] err {"code":"no_target","msg":"Target an NPC or static object first."}' } },
})
assert_eq(A.wndPlaceRowText:GetText(), "Row: No target selected")
assert_true(not A.wndPlaceSubmitBtn._enabled)
assert_true(not A.wndPlaceSourceText:IsShown())

-- Missing, estimated, and low-confidence evidence remain distinct after switching targets.
A:HandlePlacePayload("select", { ok = true, row = "s0001428", src = { evidence = "bestguess", conf = 2 } })
assert_true(A.wndPlaceSourceText:GetText():find("Estimate", 1, true))
assert_eq(A.wndPlaceSourceText._color, "ffffb347")
A:HandlePlacePayload("select", { ok = true, row = "s0001428", src = { evidence = "log", conf = 1 } })
assert_true(A.wndPlaceSourceText:GetText():find("Low confidence (1/3)", 1, true))
assert_eq(A.wndPlaceSourceText._color, "ffffb347")
A:HandlePlacePayload("select", { ok = true, row = "s0001429" })
assert_true(not A.wndPlaceSourceText:IsShown(), "servers without source data leave the row hidden")
assert_eq(A.wndPlaceSourceText._tooltip, "")

-- Nearby looks up IDs over system chat and uses the existing selection replies.
do
	local function placeChat(str)
		A:OnChatMessage(sys_chan, { arMessageSegments = { { strText = "[NA-PLACE] " .. str } } })
	end
	local picker = A.wndPlaceNearby
	sent_commands = {}
	fake_time = fake_time + 0.2
	A:OnPlaceNearby()
	assert_eq(sent_commands[1], "/s !place nearby 25")
	assert_true(picker:IsShown())
	placeChat([[nearby {"ok":true,"r":25,"n":3,"items":[{"eid":4294967295,"cid":27028,"row":1429,"d":3.2,"t":false,"name":"Holo Arrow \u2014 Guidance"},{"eid":16778241,"cid":11063,"row":1427,"d":8,"t":true,"name":"Deadeye Brightland"},{"eid":16778242,"cid":27029,"row":0,"d":9,"t":false,"name":""}]}]])
	assert_eq(#A.tPlaceNearbyRows, 3)
	assert_eq(A.tPlaceNearbyRows[1]:FindChild("NearbyName"):GetText(), "Holo Arrow — Guidance")
	assert_eq(A.tPlaceNearbyRows[1]:FindChild("NearbyBadges"):GetText(), "[Untargetable]  s0001429")
	assert_eq(A.tPlaceNearbyRows[1]:FindChild("NearbyDistance"):GetText(), "3.2m")
	assert_eq(A.tPlaceNearbyRows[3]:FindChild("NearbyName"):GetText(), "Creature #27029")
	assert_eq(A.tPlaceNearbyRows[3]:FindChild("NearbyBadges"):GetText(), "[Untargetable]  [Script]")

	A:OnPlaceNearbyFilter(picker:FindChild("PlaceNearbyProps"))
	assert_eq(#A.tPlaceNearbyRows, 2)
	assert_eq(A.tPlaceNearbyRows[2]:GetData(), 16778242)
	A:OnPlaceNearbyFilter(picker:FindChild("PlaceNearbyEditable"))
	assert_eq(#A.tPlaceNearbyRows, 2)
	assert_eq(A.tPlaceNearbyRows[2]:GetData(), 16778241)
	assert_eq(#sent_commands, 1, "filtering uses the received list")

	fake_time = fake_time + 0.2
	A:OnPlaceNearbyRow(A.tPlaceNearbyRows[1])
	assert_eq(sent_commands[2], "/s !place select 4294967295")
	assert_true(not picker:IsShown())
	placeChat([[select {"ok":true,"row":"s0001429","row_id":1429,"creature":27028,"name":"Holo Arrow","x":1,"y":2,"z":3}]])
	assert_true(A:CanEditPlacementTarget())
	assert_eq(A.tPlaceTarget.row, "s0001429")

	fake_time = fake_time + 0.2
	A:OnPlaceNearby()
	fake_time = fake_time + 0.2
	A:OnPlaceNearbyRadius(picker:FindChild("PlaceNearby50"))
	assert_eq(sent_commands[4], "/s !place nearby 50")
	placeChat([[nearby {"ok":true,"r":25,"n":0,"items":[]}]])
	assert_eq(A.wndPlaceNearbyStatus:GetText(), "Looking for nearby objects...")
	placeChat([[nearby {"ok":true,"r":50,"n":1,"items":[{"eid":16778242,"cid":27029,"row":0,"d":29,"t":false,"name":""}]}]])
	assert_eq(A.wndPlaceNearbyStatus:GetText(), "No objects match this filter.")
	A:OnPlaceNearbyFilter(picker:FindChild("PlaceNearbyAll"))
	fake_time = fake_time + 0.2
	A:OnPlaceNearbyRow(A.tPlaceNearbyRows[1])
	assert_eq(sent_commands[5], "/s !place select 16778242")
	placeChat([[select {"ok":false,"reason":"script_spawn","creature":27029,"name":"Script VFX Marker","x":1,"y":2,"z":3}]])
	assert_true(A.tPlaceTarget.script_spawn)
	assert_true(not A:CanEditPlacementTarget())

	fake_time = fake_time + 0.2
	A:OnPlaceNearby()
	fake_time = fake_time + 0.2
	A:OnPlaceNearbyRadius(picker:FindChild("PlaceNearby10"))
	assert_eq(sent_commands[7], "/s !place nearby 10")
	placeChat([[nearby {"ok":true,"r":10,"n":0,"items":[]}]])
	assert_eq(A.wndPlaceNearbyStatus:GetText(), "No nearby objects found.")
end

-- Similar Props compares models without losing the current pose, and submits a distinct swap.
do
	local function placeChat(str)
		A:OnChatMessage(sys_chan, { arMessageSegments = { { strText = "[NA-PLACE] " .. str } } })
	end
	local function click(fn, ...)
		fake_time = fake_time + 0.2
		fn(A, ...)
	end
	sent_commands = {}
	assert_true(A.wndPlaceNearby:IsShown())
	placeChat([[select {"ok":true,"row":"s4701636","creature":72051,"name":"Single Arrow","x":10,"y":20,"z":30,"yaw":0.5}]])
	placeChat([[state {"ok":true,"row":"s4701636","x":12,"y":20,"z":30,"yaw":1,"dx":2,"dist":2,"dyaw_deg":28.6}]])
	click(A.OnPlaceSimilar)
	assert_eq(sent_commands[1], "/s !place similar")
	assert_true(A.wndPlaceSimilar:IsShown())
	assert_true(not A.wndPlaceNearby:IsShown())
	assert_true(not A.wndPlaceSimilarOriginal._enabled, "Original is available once a swap is showing")
	placeChat([[similar {"ok":true,"of":1,"read_only":false,"n":0,"items":[]}]])
	assert_eq(A.wndPlaceSimilarStatus:GetText(), "Looking for similar props...")

	placeChat([[similar {"ok":true,"of":72051,"read_only":false,"n":2,"items":[{"creature":72052,"name":"Double Arrow","model":"directional_000_dbl","scale":2,"why":"family"},{"creature":72053,"name":"Triple Arrow","model":"directional_000_trip","scale":2,"why":"family"}]}]])
	assert_eq(#A.tPlaceSimilarRows, 2)
	assert_eq(A.tPlaceSimilarRows[1]:FindChild("SimilarModel"):GetText(), "directional_000_dbl")
	click(A.OnPlaceSimilarRow, A.tPlaceSimilarRows[1])
	assert_eq(sent_commands[2], "/s !place swap 72052")
	placeChat([[swap {"ok":true,"row":"s4701636","unit":101,"creature":72051,"swap":72052,"name":"Double Arrow","x":12,"y":20,"z":30,"yaw":1}]])
	assert_eq(A.wndPlaceCreatureText:GetText(), "Preview: Double Arrow (#72052)")
	assert_true(A.wndPlaceSimilarOriginal._enabled)
	assert_true(A.tPlaceSimilarRows[1]:FindChild("SimilarPreview"):IsShown())
	assert_true(not A.tPlaceSimilarRows[2]:FindChild("SimilarPreview"):IsShown())
	assert_true(not A.wndPlacement:FindChild("NudgeFwdBtn")._enabled)
	assert_true(A.wndPlaceResetBtn._enabled)
	click(A.OnPlaceNudge, make_widget("NudgeFwdBtn"))
	assert_eq(#sent_commands, 2, "moves are blocked while the substitute is previewed")
	click(A.OnPlaceOriginal)
	assert_eq(sent_commands[3], "/s !place original")
	placeChat([[original {"ok":true,"row":"s4701636","unit":100,"creature":72051,"moved":true}]])
	assert_true(A.tPlaceTarget.swap == nil)
	assert_eq(A.tPlaceTarget.x, 12, "Original restores the model and preserves the move")
	assert_eq(A.tPlaceTarget.yaw, 1)
	assert_true(A.wndPlaceSimilar:IsShown())
	assert_true(not A.tPlaceSimilarRows[1]:FindChild("SimilarPreview"):IsShown())
	assert_true(A.wndPlacement:FindChild("NudgeFwdBtn")._enabled)

	click(A.OnPlaceSimilarRow, A.tPlaceSimilarRows[2])
	assert_eq(sent_commands[4], "/s !place swap 72053")
	placeChat([[swap {"ok":true,"row":"s4701636","unit":102,"creature":72051,"swap":72053,"name":"Triple Arrow","x":12,"y":20,"z":30,"yaw":1}]])
	A:ClosePlaceSimilar()
	assert_true(A.wndPlaceOriginalBtn:IsShown())
	assert_eq(A.wndPlaceSubmitBtn:GetText(), "Submit Swap")
	A.wndPlaceNote:SetText("Compare the longer marker")
	click(A.OnPlaceSubmit)
	assert_eq(sent_commands[5], "/s !place submit swap Compare the longer marker")
	placeChat([[submitted {"ok":true,"id":55,"row":"s4701636","action":"swap"}]])
	assert_eq(A.wndPlaceStatusText:GetText(), "Submitted proposal #55.")
	assert_eq(A.wndPlaceNote:GetText(), "")
	assert_true(A.tPlaceTarget == nil)
	assert_true(not A.wndPlaceOriginalBtn:IsShown())
	assert_true(not A.wndPlaceSubmitBtn._enabled)
	click(A.OnPlaceReset)
	assert_eq(#sent_commands, 5, "receipted swap clears its reset control")

	placeChat([[select {"ok":true,"row":"s4701636","creature":72051,"name":"Single Arrow","x":10,"y":20,"z":30,"yaw":0.5}]])
	placeChat([[swap {"ok":true,"row":"s4701636","unit":103,"creature":72051,"swap":72053,"name":"Triple Arrow","x":10,"y":20,"z":30,"yaw":0.5}]])
	click(A.OnPlaceReset)
	assert_eq(sent_commands[6], "/s !place reset")
	placeChat([[reset {"ok":true,"row":"s4701636"}]])
	assert_true(A.tPlaceTarget.swap == nil)
	assert_eq(A.tPlaceTarget.x, 10)
	assert_true(not A.wndPlaceOriginalBtn:IsShown())
	assert_eq(A.wndPlaceSubmitBtn:GetText(), "Submit Fix")

	placeChat([[select {"ok":false,"reason":"script_spawn","creature":72051,"name":"Script Arrow","x":12,"y":20,"z":30,"yaw":1}]])
	assert_true(not A.wndPlaceSimilarBtn._enabled, "read-only selections cannot request similar props")
	click(A.OnPlaceSimilar)
	assert_eq(#sent_commands, 6)
	assert_true(not A.wndPlaceSimilar:IsShown())
end

-- Saved suggestions can be compared across targets while ordinary edits stay independent.
do
	local function placeChat(str)
		A:OnChatMessage(sys_chan, { arMessageSegments = { { strText = "[NA-PLACE] " .. str } } })
	end
	local function click(fn, ...)
		fake_time = fake_time + 0.2
		fn(A, ...)
	end
	sent_commands = {}
	assert_true(not A.wndPlaceSuggestionsBtn:IsShown(), "older servers do not advertise views")
	placeChat([[hello {"allowed":true,"views":true}]])
	assert_true(A.wndPlaceSuggestionsBtn:IsShown())

	placeChat([[select {"ok":true,"row":"s0000010","creature":20,"moving":"none","pending":[{"id":101,"action":"rotate","status":"pending","mine":true,"note":"Faces the door"},{"id":102,"action":"swap","status":"approved","creature":22}]}]])
	assert_eq(A.wndPlaceSuggestionsBtn:GetText(), "Suggestions (2)")
	click(A.OnPlaceSuggestions)
	assert_eq(#A.tPlaceSuggestionRows, 2)
	local tRow = A.tPlaceSuggestionRows[1]
	assert_eq(tRow:FindChild("SuggestionDetail"):GetText(), "Pending  •  Mine  •  Faces the door")
	assert_eq(A.tPlaceSuggestionRows[2]:FindChild("SuggestionDetail"):GetText(), "Approved  •  Creature #22")
	click(A.OnPlaceViewSuggestion, tRow)
	assert_eq(sent_commands[1], "/s !place view 101")
	placeChat([[view {"ok":true,"id":101,"row":10,"unit":9001,"action":"rotate","creature":20}]])
	assert_eq(A.wndPlaceViewingBtn:GetText(), "Viewing (1)")
	assert_eq(A.tPlaceSuggestionRows[1]:FindChild("SuggestionState"):GetText(), "Viewing")
	click(A.OnPlaceViewSuggestion, A.tPlaceSuggestionRows[2])
	assert_eq(sent_commands[2], "/s !place view 102")
	placeChat([[view {"ok":true,"id":102,"row":10,"unit":9002,"action":"swap","creature":22,"hidden":true}]])
	assert_eq(A.wndPlaceViewingBtn:GetText(), "Viewing (1)", "a second proposal for the same row replaces the preview")
	assert_eq(A.tPlaceSuggestionRows[1]:FindChild("SuggestionState"):GetText(), "View")
	placeChat([[err {"code":"not_found","msg":"No stored suggestion for this spawn."}]])
	assert_eq(A.wndPlaceSuggestionsStatus:GetText(), "No stored suggestion for this spawn.")
	assert_eq(A.wndPlaceViewingBtn:GetText(), "Viewing (1)")

	placeChat([[select {"ok":true,"row":"s0000011","creature":21,"moving":"patrol","pending":[{"id":103,"action":"remove_dup","status":"pending"}]}]])
	assert_true(not A.wndPlaceSuggestions:IsShown())
	assert_true(A:CanEditPlacementTarget())
	assert_true(not A:CanMovePlacementTarget())
	assert_true(A.wndPlaceRowText:GetText():find("[Patrol]", 1, true) ~= nil)
	assert_true(not A.wndPlaceSubmitBtn._enabled)
	assert_true(A.wndActionRemoveDup._enabled)
	click(A.OnPlaceNudge, make_widget("NudgeFwdBtn"))
	click(A.OnPlaceSubmit)
	assert_eq(#sent_commands, 2)

	click(A.OnPlaceSuggestions)
	click(A.OnPlaceViewSuggestion, A.tPlaceSuggestionRows[1])
	assert_eq(sent_commands[3], "/s !place view 103")
	placeChat([[view {"ok":true,"id":103,"row":11,"unit":0,"action":"remove_dup","creature":21,"hidden":true}]])
	click(A.OnPlaceShowViews)
	assert_eq(A.wndPlaceViewingBtn:GetText(), "Viewing (2)")
	assert_eq(#A.tPlaceSuggestionRows, 2)
	assert_eq(A.tPlaceSuggestionRows[1]:FindChild("SuggestionDetail"):GetText(), "s0000010  •  Creature #22")
	assert_eq(A.tPlaceSuggestionRows[2]:FindChild("SuggestionDetail"):GetText(), "s0000011  •  Original hidden")
	click(A.OnPlaceViewNearby)
	assert_eq(sent_commands[4], "/s !place view nearby 40")
	placeChat([[views {"n":4,"items":[{"id":102,"row":10,"action":"swap","creature":22,"hidden":true},{"id":103,"row":11,"action":"remove_dup","hidden":true},{"id":104,"row":0,"action":"add","creature":23},{"id":105,"row":0,"action":"add","creature":24}]}]])
	assert_eq(A.wndPlaceViewingBtn:GetText(), "Viewing (4)")
	assert_eq(A.tPlaceSuggestionRows[3]:FindChild("SuggestionDetail"):GetText(), "New spawn  •  Creature #23")
	assert_eq(A.tPlaceSuggestionRows[4]:FindChild("SuggestionDetail"):GetText(), "New spawn  •  Creature #24")
	click(A.OnPlaceClearViews)
	assert_eq(sent_commands[5], "/s !place view clear")
	placeChat([[views {"ok":false,"n":0,"items":[]}]])
	assert_eq(#A.tPlaceViews, 4, "failed responses keep the active list")
	placeChat([[views {"n":0,"items":[]}]])
	assert_eq(A.wndPlaceSuggestionsStatus:GetText(), "No active previews.")
	assert_true(not A.wndPlaceSuggestions:FindChild("SuggestionsClear")._enabled)

	A:ClosePlaceSuggestions()
	click(A.OnPlaceAction, A.wndActionRemoveDup)
	assert_true(A.wndPlaceSubmitBtn._enabled, "patrol blocks edits to the pose, but not duplicate reports")
	click(A.OnPlaceSubmit)
	assert_eq(sent_commands[6], "/s !place submit remove_dup")
	placeChat([[submitted {"ok":true,"id":106}]])

	placeChat([[select {"ok":true,"row":"s0000012","creature":23,"moving":"wander","pending":[]} ]])
	assert_true(A:CanMovePlacementTarget())
	assert_true(A.wndPlaceRowText:GetText():find("[Wandering]", 1, true) ~= nil)
	click(A.OnPlaceSuggestions)
	assert_eq(A.wndPlaceSuggestionsStatus:GetText(), "No pending or approved suggestions for this object.")
	placeChat([[select {"ok":true,"row":"s0000012","creature":23,"moving":"wander","pending":null}]])
	click(A.OnPlaceSuggestions)
	assert_true(A.wndPlaceSuggestionsStatus:GetText():find("unavailable", 1, true) ~= nil)
end

-- Postures use the server's preview state and keep the correct submit action.
do
	local function placeChat(str)
		A:OnChatMessage(sys_chan, { arMessageSegments = { { strText = "[NA-PLACE] " .. str } } })
	end
	local function click(fn, ...)
		fake_time = fake_time + 0.2
		fn(A, ...)
	end
	local function pick(nPosture)
		click(A.OnPlacePostureMenu)
		assert_true(A.wndPlacePostures:IsShown())
		assert_eq(#A.tPlacePostureOptions, 11)
		for _, wnd in ipairs(A.tPlacePostureOptions) do
			local nId = wnd:GetData()
			assert_true(nId ~= 7 and nId ~= 12 and nId ~= 13)
			if nId == nPosture then
				click(A.OnPlacePosturePick, wnd)
			end
		end
	end

	sent_commands = {}
	assert_true(not A.wndPlacePostureBtn:IsShown(), "a views-only server does not expose postures")
	placeChat([[hello {"allowed":true,"views":true,"postures":true}]])
	assert_true(A.wndPlacePostureBtn:IsShown())
	assert_true(not A.wndPlacePostureBtn._enabled, "a wanderer cannot hold a posture")
	click(A.OnPlacePostureMenu)
	assert_true(not A.wndPlacePostures:IsShown())
	placeChat([[select {"ok":true,"row":"s0000009","creature":99,"moving":"patrol","posture":0}]])
	assert_true(not A.wndPlacePostureBtn._enabled)

	local strSelect = [[select {"ok":true,"row":"s0000010","creature":20,"moving":"none","posture":0}]]
	placeChat(strSelect)
	assert_true(A.wndPlacePostureBtn._enabled)
	pick(6)
	assert_eq(sent_commands[1], "/s !place posture 6")
	assert_eq(A.tPlaceTarget.posture, 0, "wait for the server before changing the posture")
	placeChat([[posture {"ok":true,"row":"s0000009","posture":6,"old":0}]])
	assert_eq(A.tPlaceTarget.posture, 0, "ignore a previous target's reply")
	placeChat([[posture {"ok":true,"row":"s0000010","posture":6,"label":"Looting (Kneel)","old":0}]])
	assert_eq(A.tPlaceTarget.posture, 6)
	assert_eq(A.wndPlaceSubmitBtn:GetText(), "Submit Posture")
	assert_true(not A.wndActionRemoveDup._enabled)
	A.wndPlaceNote:SetText("Kneel by the crate")
	click(A.OnPlaceSubmit)
	assert_eq(sent_commands[2], "/s !place submit posture Kneel by the crate")
	placeChat([[submitted {"ok":true,"id":601,"action":"posture"}]])
	assert_true(A.tPlaceTarget == nil)

	placeChat(strSelect)
	placeChat([[posture {"ok":true,"row":"s0000010","posture":6,"old":0}]])
	placeChat([[state {"ok":true,"row":"s0000010","x":0,"dist":0,"dyaw_deg":0,"moved":true,"posture":6}]])
	assert_eq(A.wndPlaceSubmitBtn:GetText(), "Submit Fix")
	click(A.OnPlaceSubmit)
	assert_eq(sent_commands[3], "/s !place submit move")
	placeChat([[submitted {"ok":true,"id":602,"action":"move"}]])

	placeChat(strSelect)
	placeChat([[swap {"ok":true,"row":"s0000010","creature":20,"swap":22,"name":"Replacement","posture":0}]])
	pick(2)
	assert_eq(sent_commands[4], "/s !place posture 2")
	placeChat([[posture {"ok":true,"row":"s0000010","posture":2,"old":0}]])
	assert_eq(A.wndPlaceSubmitBtn:GetText(), "Submit Swap")
	placeChat([[original {"ok":true,"row":"s0000010","creature":20,"posture":2}]])
	assert_eq(A.wndPlaceSubmitBtn:GetText(), "Submit Posture")
	click(A.OnPlaceReset)
	assert_eq(sent_commands[5], "/s !place reset")
	placeChat([[reset {"ok":true,"row":"s0000010","posture":0}]])
	assert_eq(A.tPlaceTarget.posture, 0)
	assert_true(A.wndActionRemoveDup._enabled)

	placeChat([[new {"ok":true,"unit":2501,"creature":21,"world":22,"x":1,"y":2,"z":3,"yaw":0,"posture":0}]])
	assert_true(A.tPlaceTarget.add)
	pick(1)
	assert_eq(sent_commands[6], "/s !place posture 1")
	placeChat([[posture {"ok":true,"row":"s0000000","unit":2501,"posture":1,"old":0}]])
	assert_eq(A.tPlaceTarget.posture, 1)
	assert_eq(A.wndPlaceSubmitBtn:GetText(), "Submit New Spawn")
	click(A.OnPlaceSubmit)
	assert_eq(sent_commands[7], "/s !place submit add")
	placeChat([[submitted {"ok":true,"id":603,"action":"add"}]])
end

-- Script-spawn edits require the capability and an editable selection from the realm.
do
	local function placeChat(str)
		A:OnChatMessage(sys_chan, { arMessageSegments = { { strText = "[NA-PLACE] " .. str } } })
	end
	local function click(fn, ...)
		fake_time = fake_time + 0.2
		fn(A, ...)
	end
	local scriptSelect = [[select {"ok":true,"row":"s0000000","row_id":0,"script_spawn":true,"script_source":"map/3460","creature":72051,"name":"Guide Arrow","x":10,"y":20,"z":30,"yaw":0.5,"moving":"none","posture":0,"pending":[{"id":301,"action":"move"},{"id":302,"action":"swap","creature":72053}]}]]
	sent_commands = {}
	assert_true(not A.wndPlaceQueueBtn:IsShown())
	placeChat(scriptSelect)
	assert_true(not A:CanEditPlacementTarget(), "an older realm cannot unlock script edits")
	assert_true(not A.wndPlaceSimilarBtn._enabled)
	click(A.OnPlaceSimilar)
	click(A.OnPlaceQueue)
	assert_eq(#sent_commands, 0)

	placeChat([[hello {"allowed":true,"views":true,"postures":true,"script_spawns":true}]])
	assert_true(A.wndPlaceQueueBtn:IsShown())
	placeChat([[select {"ok":false,"reason":"script_spawn","script_spawn":false,"script_source":null,"creature":72051}]])
	assert_true(not A:CanEditPlacementTarget())
	assert_true(not A.wndPlaceSimilarBtn._enabled)
	assert_true(not A.wndPlaceSuggestionsBtn._enabled)
	click(A.OnPlaceNearby)
	placeChat(string.format([[nearby {"ok":true,"r":%d,"items":[{"eid":501,"cid":72051,"row":0,"d":3,"t":false,"script_spawn":true},{"eid":502,"cid":72052,"row":0,"d":5,"t":false},{"eid":503,"cid":72053,"row":10,"d":7}]}]], A.nPlaceNearbyRadius))
	A:OnPlaceNearbyFilter(A.wndPlaceNearby:FindChild("PlaceNearbyAll"))
	assert_eq(A.tPlaceNearbyRows[1]:FindChild("NearbyBadges"):GetText(), "[Untargetable]  [Script spawn]")
	assert_eq(A.tPlaceNearbyRows[2]:FindChild("NearbyBadges"):GetText(), "[Untargetable]  [Read-only]")
	A:OnPlaceNearbyFilter(A.wndPlaceNearby:FindChild("PlaceNearbyEditable"))
	assert_eq(#A.tPlaceNearbyRows, 2)
	assert_eq(A.tPlaceNearbyRows[1]:GetData(), 501)
	assert_eq(A.tPlaceNearbyRows[2]:GetData(), 503)
	click(A.OnPlaceNearbyRow, A.tPlaceNearbyRows[1])
	assert_eq(sent_commands[#sent_commands], "/s !place select 501")
	placeChat(scriptSelect)
	assert_true(A:CanEditPlacementTarget())
	assert_true(A:CanMovePlacementTarget())
	assert_true(not A.tPlaceTarget.add)
	assert_eq(A.wndPlaceRowText:GetText(), "Script spawn")
	assert_eq(A.wndPlaceSourceText._tooltip, "map/3460")
	assert_true(A.wndPlaceSimilarBtn._enabled)
	assert_true(A.wndPlacePostureBtn._enabled)
	assert_true(A.wndPlaceSubmitBtn._enabled)
	assert_true(not A.wndActionRemoveDup._enabled)
	click(A.OnPlaceAction, A.wndActionRemoveDup)
	assert_true(not A.bPlaceFlagDup)

	click(A.OnPlaceSuggestions)
	assert_eq(A.tPlaceSuggestionRows[1]:FindChild("SuggestionDetail"):GetText(), "Script spawn  •  Pending")
	assert_eq(A.tPlaceSuggestionRows[1]._tooltip, "map/3460")
	click(A.OnPlaceViewSuggestion, A.tPlaceSuggestionRows[1])
	assert_eq(sent_commands[#sent_commands], "/s !place view 301")
	placeChat([[view {"ok":true,"id":301,"row":0,"unit":570,"action":"move","script_spawn":true}]])
	click(A.OnPlaceViewSuggestion, A.tPlaceSuggestionRows[2])
	placeChat([[view {"ok":true,"id":302,"row":0,"unit":571,"action":"swap","script_spawn":true}]])
	assert_eq(A.wndPlaceViewingBtn:GetText(), "Viewing (1)")
	click(A.OnPlaceShowViews)
	assert_eq(sent_commands[#sent_commands], "/s !place views")
	placeChat([[views {"ok":true,"items":[{"id":302,"row":0,"action":"swap","creature":72053,"script_spawn":true},{"id":303,"row":0,"action":"add","creature":20}]}]])
	assert_eq(A.tPlaceSuggestionRows[1]:FindChild("SuggestionDetail"):GetText(), "Script spawn  •  Creature #72053")
	assert_eq(A.tPlaceSuggestionRows[2]:FindChild("SuggestionDetail"):GetText(), "New spawn  •  Creature #20")

	placeChat([[queued {"ok":true,"n":1,"max":25,"item":{"row":"","creature":72051,"action":"move","script_spawn":true}}]])
	assert_eq(A.wndPlaceStatusText:GetText(), "Script spawn queued (1/25).")
	click(A.OnPlaceQueue)
	assert_eq(sent_commands[#sent_commands], "/s !place batch")
	placeChat([[batch {"n":2,"max":25,"items":[{"row":"","creature":72051,"action":"move","script_spawn":true},{"row":"","creature":20,"action":"add","script_spawn":false}]}]])
	assert_eq(A.wndPlaceSuggestions:FindChild("SuggestionsTitle"):GetText(), "Queued Edits")
	assert_eq(A.tPlaceSuggestionRows[1]:FindChild("SuggestionDetail"):GetText(), "Script spawn  •  Creature #72051")
	assert_eq(A.tPlaceSuggestionRows[2]:FindChild("SuggestionDetail"):GetText(), "New spawn  •  Creature #20")
	assert_true(not A.tPlaceSuggestionRows[1]._enabled)
	assert_true(not A.wndPlaceSuggestions:FindChild("SuggestionsClear"):IsShown())
	A:ClosePlaceSuggestions()

	click(A.OnPlaceNudge, make_widget("NudgeFwdBtn"))
	assert_true(sent_commands[#sent_commands]:find("/s !place nudge ", 1, true) == 1)
	click(A.OnPlaceTurn, make_widget("TurnP15Btn"))
	assert_true(sent_commands[#sent_commands]:find("/s !place turn ", 1, true) == 1)
	placeChat([[state {"ok":true,"row":"s0000000","x":11,"y":20,"z":30,"dist":1,"dyaw_deg":15,"moved":true,"posture":0}]])
	assert_eq(A.tPlaceTarget.x, 11)
	assert_eq(A.wndPlaceSourceText._tooltip, "map/3460")
	click(A.OnPlacePostureMenu)
	local wndKneel = make_widget("Kneel")
	wndKneel:SetData(6)
	click(A.OnPlacePosturePick, wndKneel)
	assert_eq(sent_commands[#sent_commands], "/s !place posture 6")
	placeChat([[posture {"ok":true,"row":"s0000000","posture":6,"old":0}]])
	assert_eq(A.tPlaceTarget.posture, 6)

	click(A.OnPlaceSimilar)
	assert_eq(sent_commands[#sent_commands], "/s !place similar")
	placeChat([[similar {"ok":true,"of":72051,"read_only":true,"items":[{"creature":72053,"name":"Triple Arrow"}]}]])
	assert_true(not A.tPlaceSimilarRows[1]._enabled)
	local nSent = #sent_commands
	click(A.OnPlaceSimilarRow, A.tPlaceSimilarRows[1])
	assert_eq(#sent_commands, nSent)
	placeChat([[similar {"ok":true,"of":72051,"read_only":false,"items":[{"creature":72053,"name":"Triple Arrow"}]}]])
	assert_true(A.tPlaceSimilarRows[1]._enabled)
	click(A.OnPlaceSimilarRow, A.tPlaceSimilarRows[1])
	assert_eq(sent_commands[#sent_commands], "/s !place swap 72053")
	placeChat([[swap {"ok":true,"row":"s0000000","creature":72051,"swap":72053,"name":"Triple Arrow","posture":6}]])
	A:ClosePlaceSimilar()
	click(A.OnPlaceSubmit)
	assert_eq(sent_commands[#sent_commands], "/s !place submit swap")
	placeChat([[submitted {"ok":true,"id":304,"action":"swap"}]])
	assert_true(A.tPlaceTarget == nil)
	assert_eq(A.wndPlaceStatusText:GetText(), "Submitted proposal #304.")

	placeChat([[select {"ok":true,"row":"s0000000","row_id":0,"script_spawn":true,"script_source":null,"creature":72051,"posture":0}]])
	assert_true(A:CanEditPlacementTarget(), "missing source text does not revoke editing")
	assert_eq(A.wndPlaceSourceText:GetText(), "Script source unavailable")
	assert_eq(A.wndPlaceSourceText._tooltip, "")
	placeChat([[state {"ok":true,"row":"s0000000","x":5,"dist":5,"moved":true,"posture":0}]])
	click(A.OnPlaceSubmit)
	assert_eq(sent_commands[#sent_commands], "/s !place submit move")

	placeChat(scriptSelect)
	placeChat([[reset {"ok":true,"row":"s0000000","posture":0}]])
	assert_eq(A.wndPlaceRowText:GetText(), "Script spawn")
	placeChat([[hello {"allowed":true,"views":true,"postures":true}]])
	assert_true(not A.wndPlaceQueueBtn:IsShown())
	placeChat([[state {"ok":true,"row":"s0000000","x":99}]])
	assert_true(not A:CanEditPlacementTarget(), "a preview update cannot restore a revoked edit")
	placeChat([[hello {"allowed":true,"views":true,"postures":true,"script_spawns":true}]])
end

-- My Proposals reads server statuses, and staging keeps the edit server-side.
do
	local function placeChat(payload)
		A:OnChatMessage(sys_chan, { arMessageSegments = { { strText = "[NA-PLACE] " .. payload } } })
	end
	local function placeClick(fn, wnd)
		A.fPlaceLastCmdAt = nil
		fn(A, wnd)
	end
	assert_true(not A.wndPlaceMineBtn:IsShown(), "older realms do not show review or staging buttons")
	placeChat([[hello {"allowed":true,"views":true,"postures":true,"script_spawns":true,"proposals":true}]])
	assert_true(A.wndPlaceMineBtn:IsShown())
	placeClick(A.OnPlaceMine)
	assert_eq(sent_commands[#sent_commands], "/s !place mine")
	placeChat([[mine {"before":"0","n":2,"next":"11"}]])
	placeChat([[mine_item {"id":"9007199254740993","action":"move","world":22,"status":"pending","reviewer_note":""}]])
	placeChat([[mine_item {"id":"11","batch":"10","action":"rotate","world":22,"status":"applied","reviewer_note":"Looks good now"}]])
	assert_eq(#A.tPlaceMineWindows, 2)
	assert_eq(A.tPlaceMineWindows[2]:FindChild("PlaceMineRowStatus"):GetText(), "Applied")
	assert_true(A.tPlaceMineWindows[2]._tooltip:find("Looks good now", 1, true) ~= nil)
	placeClick(A.OnPlaceMineRow, A.tPlaceMineWindows[2])
	assert_true(not A.wndPlaceMine:FindChild("PlaceMineWithdraw")._enabled)
	local nBefore = #sent_commands
	placeClick(A.OnPlaceMineWithdraw)
	assert_eq(#sent_commands, nBefore, "an applied proposal cannot be withdrawn")
	placeClick(A.OnPlaceMineRow, A.tPlaceMineWindows[1])
	assert_true(A.wndPlaceMine:FindChild("PlaceMineWithdraw")._enabled)
	placeClick(A.OnPlaceMineWithdraw)
	assert_eq(sent_commands[#sent_commands], "/s !place withdraw 9007199254740993", "keep a bigint ID exact")
	placeChat([[withdrawn {"id":"9007199254740993"}]])
	assert_eq(#A.tPlaceMineWindows, 1)
	placeClick(A.OnPlaceMineOlder)
	assert_eq(sent_commands[#sent_commands], "/s !place mine 11")
	placeChat([[mine {"before":"11","n":1}]])
	placeChat([[mine_item {"id":"10","action":"move","world":22,"status":"approved","reviewer_note":"Approved on retest"}]])
	assert_eq(A.tPlaceMineWindows[1]:FindChild("PlaceMineRowStatus"):GetText(), "Approved")
	placeClick(A.OnPlaceMineRefresh)
	assert_eq(sent_commands[#sent_commands], "/s !place mine 11", "refresh the page already open")
	local verify = A.wndPlaceMineVerify
	local fixed = verify:FindChild("PlaceMineConfirmFixed")
	local unfixed = verify:FindChild("PlaceMineUnfixed")
	assert_true(not verify:IsShown(), "legacy realms keep retest controls hidden")
	placeChat([[hello {"allowed":true,"proposals":true,"script_spawns":true,"verify":true}]])
	placeClick(A.OnPlaceMine)
	placeChat([[mine {"before":"0","n":2}]])
	placeChat([[mine_item {"id":"10","action":"move","world":22,"status":"approved"}]])
	placeChat([[mine_item {"id":"9007199254740993","action":"rotate","world":22,"status":"applied"}]])
	placeClick(A.OnPlaceMineRow, A.tPlaceMineWindows[1])
	assert_true(not verify:IsShown(), "an approved proposal is still waiting for rollout")
	nBefore = #sent_commands
	placeClick(A.OnPlaceMineVerify, fixed)
	assert_eq(#sent_commands, nBefore)
	placeClick(A.OnPlaceMineRow, A.tPlaceMineWindows[2])
	assert_eq(A.tPlaceMineWindows[2]:FindChild("PlaceMineRowStatus"):GetText(), "Awaiting retest")
	assert_true(verify:IsShown())
	assert_true(fixed._enabled and unfixed._enabled)
	assert_true(not A.wndPlaceMine:FindChild("PlaceMineWithdraw"):IsShown())
	A.wndPlaceVerifyNote:SetText("  Clear\npath now  ")
	placeClick(A.OnPlaceMineVerify, fixed)
	assert_eq(sent_commands[#sent_commands], "/s !place verify 9007199254740993 fixed Clear path now")
	assert_true(not fixed._enabled and not unfixed._enabled)
	placeChat([[verified {"id":"10","verification_status":"fixed"}]])
	assert_true(A.bPlaceSubmitPending, "ignore an acknowledgement for another proposal")
	placeChat([[verified {"id":"9007199254740993","verification_status":"fixed","verification_note":"Clear path now"}]])
	assert_eq(A.tPlaceMineWindows[2]:FindChild("PlaceMineRowStatus"):GetText(), "Confirmed fixed")
	assert_true(A.tPlaceMineWindows[2]._tooltip:find("Tester: Clear path now", 1, true) ~= nil)
	assert_eq(A.wndPlaceVerifyNote:GetText(), "")
	placeClick(A.OnPlaceMineVerify, unfixed)
	assert_eq(sent_commands[#sent_commands], "/s !place verify 9007199254740993 unfixed")
	placeChat([[err {"code":"verify_unavailable","msg":"Refresh My Proposals."}]])
	assert_true(unfixed._enabled)
	assert_eq(A.wndPlaceMineStatus:GetText(), "Refresh My Proposals.")
	placeClick(A.OnPlaceMineVerify, unfixed)
	placeChat([[verified {"id":"9007199254740993","verification_status":"unfixed","verification_note":""}]])
	assert_eq(A.tPlaceMineWindows[2]:FindChild("PlaceMineRowStatus"):GetText(), "Unfixed")

	local refresh = A.timerPlaceMine
	A:ClosePlaceMine()
	assert_true(refresh.stopped)

	placeChat([[select {"ok":true,"row":"s0000010","creature":20,"moving":"none","posture":0}]])
	placeChat([[state {"ok":true,"row":"s0000010","x":8,"dist":2,"dyaw_deg":0,"moved":true,"posture":0}]])
	A.wndPlaceNote:SetText("Next to steps")
	placeClick(A.OnPlaceSubmit, A.wndPlaceStageBtn)
	assert_eq(sent_commands[#sent_commands], "/s !place stage move Next to steps")
	placeChat([[staged {"n":1}]])
	assert_eq(A.wndPlaceQueueBtn:GetText(), "Staged (1)")
	assert_eq(A.tPlaceTarget, nil, "staging releases the selection")
	placeClick(A.OnPlaceQueue)
	placeChat([[batch {"n":1,"max":25,"items":[{"row":"s0000010","action":"move","creature":20}]}]])
	assert_eq(A.wndPlaceSuggestions:FindChild("SuggestionsTitle"):GetText(), "Staged Edits")
	local wndRemove = A.tPlaceSuggestionRows[1]:FindChild("PlaceStageRemove")
	assert_true(wndRemove:IsShown())
	placeClick(A.OnPlaceStageRemove, wndRemove)
	assert_eq(sent_commands[#sent_commands], "/s !place batch remove 1")
	placeChat([[batch {"n":1,"max":25,"items":[{"row":"s0000011","action":"move","creature":20}]}]])
	placeClick(A.OnPlaceBatchAction, A.wndPlaceSuggestions:FindChild("PlaceBatchSubmit"))
	assert_eq(sent_commands[#sent_commands], "/s !place batch submit")
	placeChat([[batch_submitted {"ok":true,"batch":12,"ids":[12]}]])
	assert_eq(A.wndPlaceQueueBtn:GetText(), "Staged (0)")
	assert_eq(A.wndPlaceStatusText:GetText(), "Submitted batch #12.")
end

-- Denied err + OnWorldEntered both re-lock Placement Mode
A:OnChatMessage(sys_chan, {
	arMessageSegments = { { strText = '[NA-PLACE] err {"code":"denied","msg":"Placement access is not enabled for this account."}' } },
})
assert_eq(A.bPlacementAllowed, false)
assert_true(not A.wndPlacementBtn:IsShown())
assert_true(not A.wndPlacement:IsShown())
assert_true(not A.wndPlaceNearby:IsShown())
assert_true(not A.wndPlaceSimilar:IsShown())
assert_true(not A.wndPlaceSuggestions:IsShown())
assert_true(not A.wndPlaceSuggestionsBtn:IsShown())
assert_true(not A.wndPlacePostureBtn:IsShown())
assert_true(not A.wndPlaceQueueBtn:IsShown())

-- World transition resets allowed gate until fresh hello
A:OnChatMessage(sys_chan, { arMessageSegments = { { strText = '[NA-PLACE] hello {"allowed":true}' } } })
A:OnSlashPlace("place", "")
assert_true(A.wndPlacement:IsShown())
A:OnWorldEntered()
assert_eq(A.bPlacementAllowed, false)
assert_true(not A.wndPlacementBtn:IsShown())
assert_true(not A.wndPlacement:IsShown())

-- Report tools, picked NPC evidence, and privacy of the screenshot opt-in.
A.wndMain:Show(true)
A:SwitchTab("new")
A:HandleBugiPayload("hello", {ok = true, tester_feedback = true})
assert_true(A.wndReportTools:IsShown() and A.wndReportFields:IsShown())
sent_commands = {}
A:RefreshEvidence(true)
assert_eq(sent_commands[1], "/s !bugi tools")
A:HandleBugiPayload("tools", {
	ok = true, has_disconnect = true, disconnect_zone = "Lightreach",
	items = {{unit = 47, name = "Congregant", creature = 35574, metres = 9, spawn = 22601}},
})
local rowButton = A.tReportToolRows[1]:FindChild("ToolRowBtn")
assert_true(rowButton:GetText():find("s0022601", 1, true) ~= nil)
A:OnReportToolsPick(rowButton)
assert_eq(A.tNearbyChoice.unit, 47)
A:OnUseDisconnect()
assert_true(A.bUseDisconnect)
A:OnPinSpot()
assert_eq(sent_commands[#sent_commands], "/s !bugi pin")
A:HandleBugiPayload("pin", {ok = true})
assert_true(A.bReportPinned)
assert_eq(A.tNearbyChoice, nil)
A:ResetEvidenceResults()
A.tQueue = {"draft note"}
A.strQueueMode = "details"
A.bSimilarPosting = true
A:OnCancel()
assert_true(not A.bSimilarPosting, "canceling a queued follow-up must allow the next report")
A.wndMain:Invoke()
A.wndDescription:SetText("Something is missing from this spot.")

local captures = 0
GameLib.TakeScreenshot = function()
	assert_true(not A.wndMain:IsShown(), "only the game should be visible during capture")
	captures = captures + 1
end
A.wndAttachScreenshot:SetCheck(true)
A:OnSend()
assert_eq(A.tQueue, nil, "submit waits until the screenshot is taken")
A:OnCaptureReportScreenshot()
A:OnSendCapturedReport()
assert_eq(captures, 1)
assert_true(A.wndMain._interrupt and A.wndMain:IsShown(), "capture returns to the same modal")
assert_true(table.concat(A.tQueue, " "):find("[attach-screenshot]", 1, true) ~= nil)
assert_true(table.concat(A.tQueue, " "):find('"pinned_spot":true', 1, true) ~= nil)
assert_true(table.concat(A.tQueue, " "):find('"last_disconnect":true', 1, true) ~= nil)
A:StopSending()

GameLib.TakeScreenshot = function() return false end
A:OnSend()
A:OnCaptureReportScreenshot()
A:OnSendCapturedReport()
assert_true(table.concat(A.tQueue, " "):find("[attach-screenshot]", 1, true) == nil, "no upload opt-in on capture failure")
A:StopSending()
A.wndAttachScreenshot:SetCheck(false)
A:OnSend()
assert_true(table.concat(A.tQueue, " "):find("[attach-screenshot]", 1, true) == nil, "unchecked reports never request a screenshot")
A:StopSending()
A.wndAttachScreenshot:SetCheck(true)
A:OnSend()
assert_true(A.tShotReport and not A.wndMain:IsShown(), "screenshot temporarily hides the form")
A:OnCancel()
A:OnSendCapturedReport()
assert_true(not A.wndMain._interrupt and not A.wndMain:IsShown(), "interrupted screenshot releases mouse-look and stays closed")
A.wndMain:Invoke()
GameLib.TakeScreenshot = nil
A.wndAttachScreenshot:SetCheck(true)
A:OnSend()
assert_eq(A.tShotReport, nil, "stock clients without the capture API can still opt in to attaching a recent screenshot")
assert_true(table.concat(A.tQueue, " "):find("[attach-screenshot]", 1, true) ~= nil)
assert_true(A.bShotRequested)
A:StopSending()
A.wndAttachScreenshot:SetCheck(false)

-- Retest commands carry only the local ticket number and selected verdict.
A.tCurrentDetail = {id = 47, retest = {quest_id = 700}}
sent_commands = {}
A:OnStillBroken()
assert_eq(sent_commands[1], "/s !bugi retest 47 broken")
A:HandleBugiPayload("retest", {ok = true, id = 47, fixed = false})
assert_eq(A.tCurrentDetail.retest.last_fixed, false)
A.nSelectedTicketId = 47
A:OnChatMessage(sys_chan, {arMessageSegments = {{strText = "NAQA ACCESS 0"}}})
assert_eq(A.bQaAccess, false)
assert_eq(A.bTemplateCharactersAccess, false)
assert_true(not A.wndRetestGoto:IsShown(), "RetestGotoBtn stays hidden on bare NAQA ACCESS 0")
A:OnRetestGoto()
assert_eq(#sent_commands, 1)
A:OnChatMessage(sys_chan, {arMessageSegments = {{strText = "NAQA ACCESS 1"}}})
assert_eq(A.bQaAccess, true)
assert_eq(A.bTemplateCharactersAccess, false)
assert_true(A.wndRetestGoto:IsShown(), "RetestGotoBtn shows on bare NAQA ACCESS 1")
A:OnRetestGoto()
assert_eq(sent_commands[2], "/s !qa goto ticket 47")

-- Alpha Pack probe lines with trailing JSON and NAPLACEMENT ACCESS probes must be suppressed
-- in chat and parsed cleanly for both public (0) and Alpha Pack (1) accounts.
do
	local say_chan = { GetType = function() return ChatSystemLib.ChatChannel_Say end }
	local qa_pub = 'NAQA ACCESS 0 {"template_characters":false}'
	local qa_alpha_tpl = 'NAQA ACCESS 1 {"template_characters":true}'
	local qa_alpha_notpl = 'NAQA ACCESS 1 {"template_characters":false}'
	local place_pub = "NAPLACEMENT ACCESS 0"
	local place_alpha = "NAPLACEMENT ACCESS 1"

	for _, line in ipairs({ "NAQA ACCESS 0", "NAQA ACCESS 1", qa_pub, qa_alpha_tpl, qa_alpha_notpl, place_pub, place_alpha }) do
		assert_true(
			A.ShouldSuppressChatMessage(sys_chan, { arMessageSegments = { { strText = line } } }),
			"system probe line must be suppressed: " .. line
		)
		assert_true(
			not A.ShouldSuppressChatMessage(say_chan, { arMessageSegments = { { strText = line } } }),
			"non-system channel must not be suppressed: " .. line
		)
	end
	assert_true(not A.ShouldSuppressChatMessage(sys_chan, { arMessageSegments = { { strText = "NAQA ACCESS 10" } } }))
	assert_true(not A.ShouldSuppressChatMessage(sys_chan, { arMessageSegments = { { strText = "NAPLACEMENT ACCESS 2" } } }))

	A:OnChatMessage(sys_chan, { arMessageSegments = { { strText = qa_pub } } })
	assert_eq(A.bQaAccess, false)
	assert_eq(A.bTemplateCharactersAccess, false)
	assert_true(not A.wndRetestGoto:IsShown(), "public NAQA ACCESS 0 JSON keeps RetestGotoBtn hidden")
	sent_commands = {}
	A:OnRetestGoto()
	assert_eq(#sent_commands, 0, "public account cannot trigger !qa goto ticket")

	A:OnChatMessage(sys_chan, { arMessageSegments = { { strText = qa_alpha_tpl } } })
	assert_eq(A.bQaAccess, true)
	assert_eq(A.bTemplateCharactersAccess, true)
	assert_true(A.wndRetestGoto:IsShown(), "Alpha Pack NAQA ACCESS 1 JSON shows RetestGotoBtn")
	A:OnRetestGoto()
	assert_eq(sent_commands[1], "/s !qa goto ticket 47")

	A:OnChatMessage(sys_chan, { arMessageSegments = { { strText = qa_alpha_notpl } } })
	assert_eq(A.bQaAccess, true)
	assert_eq(A.bTemplateCharactersAccess, false)
	assert_true(A.wndRetestGoto:IsShown())

	-- NAPLACEMENT ACCESS 0 revokes placement access cleanly if previously allowed;
	-- NAPLACEMENT ACCESS 1 alone does not bypass [NA-PLACE] hello capability negotiation.
	A:OnChatMessage(sys_chan, { arMessageSegments = { { strText = '[NA-PLACE] hello {"allowed":true}' } } })
	assert_eq(A.bPlacementAllowed, true)
	A:OnChatMessage(sys_chan, { arMessageSegments = { { strText = place_pub } } })
	assert_eq(A.bPlacementAllowed, false)
	assert_true(not A.wndPlacementBtn:IsShown(), "NAPLACEMENT ACCESS 0 hides PlacementModeBtn")
	assert_true(not A.wndPlacement:IsShown(), "NAPLACEMENT ACCESS 0 closes PlacementForm")
	A:OnChatMessage(sys_chan, { arMessageSegments = { { strText = place_alpha } } })
	assert_eq(A.bPlacementAllowed, false, "NAPLACEMENT ACCESS 1 alone must not enable Placement Studio without hello")

	-- Reset back to public state cleanly for subsequent tests.
	A:OnChatMessage(sys_chan, { arMessageSegments = { { strText = qa_pub } } })
end

-- Only an advertised, open, selected ticket can be withdrawn. Neither cancel,
-- a stale confirmation nor a double-click may send another command.
do
	local function selectOpen(id, advertised)
		A:HandleBugiPayload("detail", {ok = true, id = id, status = "posted", can_reply = true, can_withdraw = advertised})
		sent_commands = {}
	end
	-- File a report in this session before opening My Tickets, as on the rig.
	local function sendReport()
		A.wndDescription:SetText("The rock is floating above the path.")
		A:SendReport()
		assert_true(A.tQueue ~= nil)
		for i = 1, A.nTotal do A:OnSendTick() end
		assert_true(A.fReplyUntil > 0)
		return A.timerReply
	end
	local function reportReceipt()
		A:OnChatMessage(sys_chan, {arMessageSegments = {{strText = "Bug report #79 received."}}})
		assert_eq(A.fReplyUntil, 0)
	end
	for _, outcome in ipairs({"receipt", "timeout"}) do
		local timer = sendReport()
		selectOpen(79, true)
		A:OnWithdrawReport()
		assert_true(not A.wndWithdrawConfirm:IsShown(), "wait for the report response")
		if outcome == "receipt" then
			reportReceipt()
		else
			A:OnReplyTimeout()
		end
		A:OnWithdrawReport()
		assert_true(A.wndWithdrawConfirm:IsShown(), "withdraw after report " .. outcome)
		A:OnConfirmWithdraw()
		assert_eq(sent_commands[1], "/s !bugi withdraw 79")
		A:HandleBugiPayload("withdraw", {id = 79, ok = true, status = "withdrawn"})
		assert_eq(A.timerReply, nil)
		if outcome == "receipt" then assert_true(timer.stopped) end
	end

	-- An acknowledgement for one send must not strand the other pending send.
	selectOpen(80, true)
	sendReport()
	A.wndReplyBox:SetText("This happens in both directions.")
	A:OnSendReply()
	for i = 1, A.nTotal do A:OnSendTick() end
	local shared = A.timerReply
	reportReceipt()
	assert_true(A.fReplyAckUntil > 0 and not shared.stopped)
	A:OnWithdrawReport()
	assert_true(not A.wndWithdrawConfirm:IsShown())
	A:OnReplyTimeout()
	assert_eq(A.fReplyAckUntil, 0)
	A:OnWithdrawReport()
	assert_true(A.wndWithdrawConfirm:IsShown())
	A:OnKeepReport()

	selectOpen(81, true)
	A.wndReplyBox:SetText("One more detail on this ticket.")
	A:OnSendReply()
	for i = 1, A.nTotal do A:OnSendTick() end
	local timer = sendReport()
	A:HandleBugiPayload("reply", {id = 81, ok = true})
	assert_true(A.fReplyUntil > 0 and not timer.stopped)
	A:OnWithdrawReport()
	assert_true(not A.wndWithdrawConfirm:IsShown())
	reportReceipt()
	assert_true(timer.stopped and A.timerReply == nil)
	A:OnWithdrawReport()
	assert_true(A.wndWithdrawConfirm:IsShown())
	A:OnKeepReport()

	selectOpen(77, nil)
	assert_true(not A.wndWithdrawBtn:IsShown())
	A:OnWithdrawReport()
	A:OnConfirmWithdraw()
	assert_eq(#sent_commands, 0)
	selectOpen(77, true)
	assert_true(A.wndWithdrawBtn:IsShown())
	A:OnWithdrawReport()
	assert_true(A.wndWithdrawConfirm:IsShown())
	assert_true(not A.wndReplySection:IsShown())
	assert_true(A.wndWithdrawPrompt:GetText():find("#77", 1, true) ~= nil)
	A:OnKeepReport()
	A:OnConfirmWithdraw()
	assert_eq(#sent_commands, 0)
	assert_true(A.wndReplySection:IsShown())
	A:OnWithdrawReport()
	selectOpen(78, true)
	A:OnConfirmWithdraw()
	assert_eq(#sent_commands, 0)
	A:OnWithdrawReport()
	A:OnConfirmWithdraw()
	A:OnConfirmWithdraw()
	assert_eq(#sent_commands, 1)
	assert_eq(sent_commands[1], "/s !bugi withdraw 78")
	A:HandleBugiPayload("withdraw", {id = 77, ok = true, status = "withdrawn"})
	assert_eq(A.nPendingWithdraw, 78)
	A:OnWithdrawTimeout()
	assert_true(A.wndReplySection:IsShown())
	A:OnWithdrawReport()
	A:OnConfirmWithdraw()
	A:HandleBugiPayload("withdraw", {id = 78, ok = false})
	assert_true(A.wndReplySection:IsShown())
	assert_eq(A.tCurrentDetail.status, "posted")
	A:OnWithdrawReport()
	A:OnConfirmWithdraw()
	A:HandleBugiPayload("withdraw", {id = 78, ok = true, status = "withdrawn"})
	assert_eq(sent_commands[#sent_commands], "/s !bugi list")
	assert_eq(A.tCurrentDetail.status, "withdrawn")
	assert_eq(A.FormatStatusLabel("withdrawn"), "Withdrawn")
	assert_true(not A.wndReplySection:IsShown())
	assert_true(not A.wndWithdrawBtn:IsShown())
	assert_true(A.wndReplyClosedNotice:IsShown())
end

-- A retest receipt updates the open ticket immediately and refreshes the list and thread.
do
	local function selectFixed(id)
		A:HandleBugiPayload("detail", {
			ok = true, id = id, status = "fixed", can_reply = false, note = "Fixed in a patch.",
			retest = {quest_id = 700},
		})
		sent_commands = {}
		assert_true(A.wndRetestSection:IsShown())
	end
	selectFixed(48)
	A:OnConfirmFixed()
	assert_eq(sent_commands[1], "/s !bugi retest 48 fixed")
	assert_true(not A.wndConfirmedFixed._enabled)
	assert_true(not A.wndStillBroken._enabled)
	A:HandleBugiPayload("retest", {ok = true, id = 48, fixed = true, status = "resolved"})
	assert_eq(A.tCurrentDetail.status, "resolved")
	assert_eq(A.tCurrentDetail.note, "Fixed in a patch.")
	assert_true(not A.wndRetestSection:IsShown())
	assert_true(not A.wndReplySection:IsShown())
	assert_eq(sent_commands[2], "/s !bugi show 48")
	assert_eq(sent_commands[3], "/s !bugi list")
	A:OnStillBroken()
	assert_eq(#sent_commands, 3)

	selectFixed(49)
	A:OnStillBroken()
	assert_eq(sent_commands[1], "/s !bugi retest 49 broken")
	A:HandleBugiPayload("retest", {ok = true, id = 49, fixed = false, status = "posted"})
	assert_eq(A.tCurrentDetail.status, "posted")
	assert_true(A.wndReplySection:IsShown())
	assert_true(not A.wndRetestSection:IsShown())
	assert_true(not A.wndDetailResolution:IsShown())
	assert_eq(sent_commands[2], "/s !bugi show 49")
	assert_eq(sent_commands[3], "/s !bugi list")

	selectFixed(49)
	A:OnStillBroken()
	A:OnRetestTimeout()
	assert_true(A.wndRetestSection:IsShown())
	assert_true(A.wndStillBroken._enabled)
	A:OnStillBroken()
	A:HandleBugiPayload("retest", {ok = false, err = "not_found"})
	assert_true(A.wndRetestSection:IsShown())
	assert_true(A.wndConfirmedFixed._enabled)
end

-- 13. Placement Studio Scale, 3D Prop Tilt, and Looping Emotes
do
	local function placeChat(str)
		A:OnChatMessage(sys_chan, { arMessageSegments = { { strText = "[NA-PLACE] " .. str } } })
	end
	local function click(fn, ...)
		fake_time = fake_time + 0.2
		fn(A, ...)
	end

	-- XML structural checks for Scale, Tilt, BottomSection, Tabs, Emotes
	find_control_tag("PlaceScaleRow")
	find_control_tag("PlaceScaleValue")
	find_control_tag("ScaleResetBtn")
	find_control_tag("PlaceTiltRow")
	find_control_tag("PlaceTiltControls")
	find_control_tag("PlaceTiltNotice")
	find_control_tag("PlaceTiltValue")
	find_control_tag("TiltStepBtn")
	find_control_tag("TiltLevelBtn")
	find_control_tag("PlaceBottomSection")
	find_control_tag("PlacePostureTabs")
	find_control_tag("PlaceEmoteFilters")
	find_control_tag("EmoteCatWildlife")
	find_control_tag("PlaceEmoteClearBtn")
	assert_true(xml_src:find('<Form%s+Name="PlaceEmoteOption"') ~= nil, "missing PlaceEmoteOption form")

	-- Pure helpers: scale clamp, tilt wrap, 3D support check, submit action resolution
	assert_eq(A.FormatPlaceScaleCommand(1.5), "/s !place scale 1.5")
	assert_eq(A.FormatPlaceScaleCommand(0.01), "/s !place scale 0.1")
	assert_eq(A.FormatPlaceScaleCommand(12.5), "/s !place scale 10")
	assert_eq(A.FormatPlaceTiltCommand(15, -15), "/s !place tilt 15 -15")
	assert_eq(A.FormatPlaceTiltCommand(195, -195), "/s !place tilt -165 165")
	assert_eq(A.FormatPlaceTiltCommand(360, -360), "/s !place tilt 0 0")
	assert_true(A.TargetSupports3DTilt({ supports_3d = true }))
	assert_true(not A.TargetSupports3DTilt({ supports_3d = false }))
	assert_true(A.TargetSupports3DTilt({ yaw_only = false }))
	assert_true(not A.TargetSupports3DTilt({ yaw_only = true }))
	assert_true(not A.TargetSupports3DTilt({ supports_3d = false, yaw_only = false }))

	assert_eq(A.ResolvePlaceSubmitAction(false, {
		dist = 0, dyaw_deg = 0, moved = false, oldScale = 1.0, scale = 1.5,
	}), "scale")
	assert_eq(A.ResolvePlaceSubmitAction(false, {
		dist = 0, dyaw_deg = 0, moved = false, oldScale = 1.0, scale = 1.5, oldEmote = 0, emote = 74, oldPosture = 0, posture = 7,
	}), "scale", "scale takes precedence over posture when both changed cleanly")
	assert_eq(A.ResolvePlaceSubmitAction(false, {
		dist = 0, dyaw_deg = 0, moved = false, oldPitch = 0, pitch = 0.26, oldRoll = 0, roll = 0,
	}), "rotate", "tilt-only change resolves to rotate")
	assert_eq(A.ResolvePlaceSubmitAction(false, {
		dist = 0, dyaw_deg = 0, moved = false, oldEmote = 0, emote = 74, oldPosture = 7, posture = 7,
	}), "posture", "emote-only change resolves to posture")
	assert_eq(A.ResolvePlaceSubmitAction(false, {
		dist = 0.8, dyaw_deg = 0, moved = true, oldScale = 1.0, scale = 1.5,
	}), "move", "translated + scaled target submits move")

	-- Older realm without scale/tilt/emotes keeps new rows & emote tabs hidden
	A:ResetPlacementSessionState()
	placeChat([[hello {"allowed":true,"views":true,"postures":true}]])
	assert_true(not A.wndPlaceScaleRow:IsShown(), "older realm hides Scale row")
	assert_true(not A.wndPlaceTiltRow:IsShown(), "older realm hides Tilt row")
	placeChat([[select {"ok":true,"row":"s0000500","creature":500,"moving":"none","posture":0}]])
	click(A.OnPlacePostureMenu)
	assert_true(A.wndPlacePosturesTitle:IsShown())
	assert_true(not A.wndPlacePostureTabs:IsShown())
	assert_eq(#A.tPlacePostureOptions, 11)
	A:ClosePlacePostures()

	-- Modern realm advertises all capabilities alongside proposals
	placeChat([[hello {"allowed":true,"views":true,"postures":true,"script_spawns":true,"proposals":true,"queued":0,"scale":true,"tilt":true,"emotes":true}]])
	assert_true(A.wndPlaceScaleRow:IsShown())
	assert_true(A.wndPlaceTiltRow:IsShown())
	assert_true(not A.wndPlaceTiltControls:IsShown(), "tilt controls hidden with no target selected")
	assert_true(A.wndPlaceTiltNotice:IsShown())

	-- Upright ground NPC (supports_3d=false / yaw_only=true): Scale & Emotes enabled, Tilt hidden + notice shown
	sent_commands = {}
	placeChat([[select {"ok":true,"row":"s0000600","row_id":600,"creature":11063,"unit_kind":0,"supports_3d":false,"name":"Guard","world":426,"zone":595,"x":10,"y":20,"z":30,"yaw":1.0,"moving":"none","posture":0,"scale":1.0,"pitch":0,"roll":0,"emote":0}]])
	assert_true(A.tPlaceScaleBtns.ScaleP25Btn._enabled)
	assert_true(not A.wndPlaceScaleResetBtn._enabled, "ScaleResetBtn disabled at 1.0x")
	assert_true(not A.wndPlaceTiltControls:IsShown(), "ground NPC hides pitch/roll controls")
	assert_true(A.wndPlaceTiltNotice:IsShown())
	assert_eq(A.wndPlaceTiltNotice:GetText(), "Yaw only (ground NPC)")
	assert_true(not A.tPlaceTiltBtns.TiltPitchPBtn._enabled)

	-- Scale steppers + server reply + submit scale + stage scale
	click(A.OnPlaceScale, A.tPlaceScaleBtns.ScaleP25Btn)
	assert_eq(sent_commands[#sent_commands], "/s !place scale 1.25")
	placeChat([[scale {"ok":true,"row":"s0000600","unit":1,"scale":1.25,"old":1.0}]])
	assert_eq(A.wndPlaceScaleValue:GetText(), "1.25x")
	assert_true(A.wndPlaceDeltaText:GetText():find("1.25x", 1, true) ~= nil)
	assert_true(A.wndPlaceScaleResetBtn._enabled)
	assert_true(not A.wndActionRemoveDup._enabled, "Flag Duplicate disabled when scaled")
	assert_eq(A.wndPlaceSubmitBtn:GetText(), "Submit Scale")
	click(A.OnPlaceSubmit)
	assert_eq(sent_commands[#sent_commands], "/s !place submit scale")
	placeChat([[submitted {"ok":true,"id":701,"row":"s0000600","action":"scale"}]])

	-- Stage scale edit and verify Codex My Proposals / Staged Edits stay intact
	placeChat([[select {"ok":true,"row":"s0000601","row_id":601,"creature":11063,"unit_kind":0,"supports_3d":false,"name":"Guard","world":426,"zone":595,"x":10,"y":20,"z":30,"yaw":1.0,"moving":"none","posture":0,"scale":1.0,"pitch":0,"roll":0,"emote":0,"pending":[{"id":801,"action":"scale","status":"pending","scale":1.75,"emote":74,"note":"Bigger salute"}]}]])
	click(A.OnPlaceScale, A.tPlaceScaleBtns.ScaleM10Btn)
	assert_eq(sent_commands[#sent_commands], "/s !place scale 0.9")
	placeChat([[scale {"ok":true,"row":"s0000601","unit":2,"scale":0.9,"old":1.0}]])
	click(A.OnPlaceSubmit, A.wndPlaceStageBtn)
	assert_eq(sent_commands[#sent_commands], "/s !place stage scale")
	placeChat([[staged {"n":1}]])
	assert_eq(A.wndPlaceQueueBtn:GetText(), "Staged (1)")

	-- Also check pending item detail renders scale/emote info in Suggestions
	placeChat([[select {"ok":true,"row":"s0000601","row_id":601,"creature":11063,"unit_kind":0,"supports_3d":false,"name":"Guard","world":426,"zone":595,"x":10,"y":20,"z":30,"yaw":1.0,"moving":"none","posture":0,"scale":1.0,"pitch":0,"roll":0,"emote":0,"pending":[{"id":801,"action":"scale","status":"pending","scale":1.75,"emote":74,"note":"Bigger"}]}]])
	click(A.OnPlaceSuggestions)
	assert_true(A.tPlaceSuggestionRows[1]:FindChild("SuggestionDetail"):GetText():find("1.75x", 1, true) ~= nil)
	assert_true(A.tPlaceSuggestionRows[1]._tooltip:find("Scale: 1.75x", 1, true) ~= nil)
	assert_true(A.tPlaceSuggestionRows[1]._tooltip:find("Emote: Salute (#74)", 1, true) ~= nil)
	A:ClosePlaceSuggestions()

	-- Looping Emote workflow: switch to Emotes tab, filter category, pick Salute (#74), clear back to Stand, reset
	assert_eq(A.fnStudioChild("PlacePostureBtnTitle"):GetText(), "Posture / Emote")
	click(A.OnPlacePostureMenu)
	assert_true(A.wndPlacePostures:IsShown())
	assert_true(A.wndPlacePostureTabs:IsShown())
	assert_eq(A.strPlacePostureTab, "postures")
	click(A.OnPlacePostureTab, A.wndPlaceEmotesTabBtn)
	assert_eq(A.strPlacePostureTab, "emotes")
	assert_true(A.wndPlaceEmoteFilters:IsShown())
	assert_true(A.wndPlaceEmoteClearBtn:IsShown())
	assert_true(not A.wndPlaceEmoteClearBtn._enabled)
	assert_eq(#A.tPlaceEmoteOptions, 63)
	local seen = {}
	for _, wnd in ipairs(A.tPlaceEmoteOptions) do
		assert_true(not seen[wnd:GetData()], "All must list shared presets only once")
		seen[wnd:GetData()] = true
	end
	click(A.OnPlaceEmoteCategory, A.wndPlaceEmoteFilters:FindChild("EmoteCatSocial"))
	assert_eq(#A.tPlaceEmoteOptions, 12)
	local wndSalute = nil
	for _, wnd in ipairs(A.tPlaceEmoteOptions) do
		if wnd:GetData() == 74 then wndSalute = wnd end
	end
	assert_true(wndSalute ~= nil, "Social category includes Salute (#74)")
	click(A.OnPlaceEmotePick, wndSalute)
	assert_eq(sent_commands[#sent_commands], "/s !place emote 74")
	placeChat([[emote {"ok":true,"row":"s0000601","unit":2,"posture":7,"emote":74,"label":"Salute","old_emote":0}]])
	assert_eq(A.tPlaceTarget.emote, 74)
	assert_eq(A.tPlaceTarget.posture, 7)
	assert_eq(A.fnStudioChild("PlacePostureBtnTitle"):GetText(), "Emote edited")
	assert_true(A.wndPlaceDeltaText:GetText():find("Emote: Salute", 1, true) ~= nil)
	assert_true(not A.wndActionRemoveDup._enabled, "Flag Duplicate disabled when emote changed")
	assert_eq(A.wndPlaceSubmitBtn:GetText(), "Submit Posture")

	-- Reopening Posture menu while emote active opens Emotes tab with Clear enabled
	click(A.OnPlacePostureMenu)
	assert_eq(A.strPlacePostureTab, "emotes")
	assert_true(A.wndPlaceEmoteClearBtn._enabled)
	click(A.OnPlaceEmoteClear)
	assert_eq(sent_commands[#sent_commands], "/s !place emote 0")
	placeChat([[emote {"ok":true,"row":"s0000601","unit":2,"posture":0,"emote":0,"label":"Stand","old_emote":0}]])
	assert_eq(A.tPlaceTarget.emote, 0)
	assert_true(A.wndActionRemoveDup._enabled)

	-- Creature-only presets use numeric emote previews even on servers without a named alias.
	placeChat([[select {"ok":true,"row":"s0000602","row_id":602,"creature":27136,"unit_kind":0,"name":"Wildvine Hunter","world":22,"zone":483,"x":10,"y":20,"z":30,"moving":"none","posture":0,"emote":0}]])
	click(A.OnPlacePostureMenu)
	click(A.OnPlacePostureTab, A.wndPlaceEmotesTabBtn)
	click(A.OnPlaceEmoteCategory, A.wndPlaceEmoteFilters:FindChild("EmoteCatWildlife"))
	assert_eq(#A.tPlaceEmoteOptions, 19)
	local animals = {}
	for _, wnd in ipairs(A.tPlaceEmoteOptions) do animals[wnd:GetData()] = wnd end
	for _, id in ipairs({5,6,36,37,38,40,43,86,147,159,171,172,174,180,181,216,222,262,269}) do
		assert_true(animals[id] ~= nil, "missing wildlife emote " .. id)
	end
	assert_true(animals[74] == nil, "Salute belongs to Social")
	click(A.OnPlaceEmotePick, animals[180])
	assert_eq(sent_commands[#sent_commands], "/s !place emote 180")
	placeChat([[emote {"ok":true,"row":"s0000602","unit":2,"posture":7,"emote":180,"label":"Custom Emote","old_emote":0}]])
	assert_true(A.wndPlaceStatusText:GetText():find("Creature Idle 1", 1, true) ~= nil)
	assert_true(A.wndPlaceDeltaText:GetText():find("Creature Idle 1", 1, true) ~= nil)
	assert_eq(A.wndPlaceSubmitBtn:GetText(), "Submit Posture")
	click(A.OnPlacePostureMenu)
	click(A.OnPlaceEmoteClear)
	assert_eq(sent_commands[#sent_commands], "/s !place emote 0")
	placeChat([[emote {"ok":true,"row":"s0000602","unit":2,"posture":0,"emote":0,"label":"Stand","old_emote":0}]])
	for _, moving in ipairs({"wander", "patrol"}) do
		A.tPlaceTarget.moving = moving
		assert_true(not A:CanSetPlaceEmote(), "moving creatures must keep their movement")
	end

	-- Prop (supports_3d=true) unlocks pitch/roll controls, TiltStepBtn cycling, tilt-only rotate submit, Level & Reset
	placeChat([[select {"ok":true,"row":"s0000700","row_id":700,"creature":72051,"unit_kind":10,"supports_3d":true,"name":"Crate","world":426,"zone":595,"x":10,"y":20,"z":30,"yaw":0.5,"moving":"none","posture":0,"scale":1.0,"pitch":0,"roll":0,"emote":0}]])
	assert_true(A.wndPlaceTiltControls:IsShown(), "prop shows pitch/roll controls")
	assert_true(not A.wndPlaceTiltNotice:IsShown())
	assert_true(A.tPlaceTiltBtns.TiltPitchPBtn._enabled)
	assert_true(not A.wndPlaceTiltLevelBtn._enabled, "Level disabled when P0 R0")
	click(A.OnPlaceTiltStep)
	assert_eq(A.nPlaceTiltStep, 45)
	assert_eq(A.wndPlaceTiltStepBtn:GetText(), "45°")
	assert_eq(A.tPlaceTiltBtns.TiltPitchPBtn:GetText(), "P+45°")
	click(A.OnPlaceTiltStep)
	assert_eq(A.nPlaceTiltStep, 5)
	click(A.OnPlaceTiltStep)
	assert_eq(A.nPlaceTiltStep, 15)
	click(A.OnPlaceTilt, A.tPlaceTiltBtns.TiltPitchPBtn)
	assert_eq(sent_commands[#sent_commands], "/s !place tilt 15 0")
	placeChat([[tilt {"ok":true,"row":"s0000700","unit":3,"pitch":0.2618,"roll":0,"pitch_deg":15,"roll_deg":0,"supports_3d":true}]])
	assert_eq(A.wndPlaceTiltValue:GetText(), "P15° R0°")
	assert_true(A.wndPlaceTiltLevelBtn._enabled)
	assert_true(not A.wndActionRemoveDup._enabled, "Flag Duplicate disabled when tilted")
	assert_eq(A.wndPlaceActionHint:GetText(), "Mode: rotate")
	click(A.OnPlaceTilt, A.tPlaceTiltBtns.TiltRollMBtn)
	assert_eq(sent_commands[#sent_commands], "/s !place tilt 15 -15")
	placeChat([[tilt {"ok":true,"row":"s0000700","unit":3,"pitch":0.2618,"roll":-0.2618,"pitch_deg":15,"roll_deg":-15,"supports_3d":true}]])
	assert_eq(A.wndPlaceTiltValue:GetText(), "P15° R-15°")
	local nBeforeScaleReset = #sent_commands
	click(A.OnPlaceScaleReset)
	assert_eq(#sent_commands, nBeforeScaleReset, "ScaleReset disabled at 1.0x")
	click(A.OnPlaceTiltLevel)
	assert_eq(sent_commands[#sent_commands], "/s !place tilt 0 0")
	placeChat([[tilt {"ok":true,"row":"s0000700","unit":3,"pitch":0,"roll":0,"pitch_deg":0,"roll_deg":0,"supports_3d":true}]])
	assert_true(not A.wndPlaceTiltLevelBtn._enabled)
	assert_true(A.wndActionRemoveDup._enabled)

	-- Scale + ResetBtn + Reset restores original scale/tilt/emote
	click(A.OnPlaceScale, A.tPlaceScaleBtns.ScaleP50Btn)
	assert_eq(sent_commands[#sent_commands], "/s !place scale 1.5")
	placeChat([[scale {"ok":true,"row":"s0000700","unit":3,"scale":1.5,"old":1.0}]])
	click(A.OnPlaceScaleReset)
	assert_eq(sent_commands[#sent_commands], "/s !place scale 1")
	placeChat([[scale {"ok":true,"row":"s0000700","unit":3,"scale":1.0,"old":1.0}]])
	assert_eq(A.wndPlaceScaleValue:GetText(), "1.00x")
	click(A.OnPlaceScale, A.tPlaceScaleBtns.ScaleP50Btn)
	placeChat([[scale {"ok":true,"row":"s0000700","unit":3,"scale":1.5,"old":1.0}]])
	click(A.OnPlaceTilt, A.tPlaceTiltBtns.TiltPitchMBtn)
	assert_eq(sent_commands[#sent_commands], "/s !place tilt -15 0")
	placeChat([[tilt {"ok":true,"row":"s0000700","unit":3,"pitch":-0.2618,"roll":0,"pitch_deg":-15,"roll_deg":0,"supports_3d":true}]])
	click(A.OnPlaceReset)
	assert_eq(sent_commands[#sent_commands], "/s !place reset")
	placeChat([[reset {"ok":true,"row":"s0000700","posture":0,"scale":1,"pitch":0,"roll":0,"emote":0}]])
	assert_eq(A.wndPlaceScaleValue:GetText(), "1.00x")
	assert_eq(A.wndPlaceTiltValue:GetText(), "P0° R0°")
	assert_true(A.wndActionRemoveDup._enabled)

	-- Switching from an active emote back to a standalone posture clears t.emote
	placeChat([[select {"ok":true,"row":"s0000701","row_id":701,"creature":11063,"yaw_only":true,"name":"Guard2","moving":"none","posture":0,"emote":0,"scale":1.0,"pitch":0,"roll":0}]])
	assert_true(not A.wndPlaceTiltControls:IsShown(), "yaw_only=true hides tilt controls")
	placeChat([[emote {"ok":true,"row":"s0000701","unit":4,"posture":7,"emote":74,"label":"Salute","old_emote":0}]])
	assert_eq(A.tPlaceTarget.emote, 74)
	click(A.OnPlacePostureMenu)
	click(A.OnPlacePostureTab, A.wndPlacePosturesTabBtn)
	click(A.OnPlacePosturePick, A.tPlacePostureOptions[2]) -- Sit (posture 1)
	assert_eq(sent_commands[#sent_commands], "/s !place posture 1")
	placeChat([[posture {"ok":true,"row":"s0000701","unit":4,"posture":1,"label":"Sit","old":0}]])
	assert_eq(A.tPlaceTarget.posture, 1)
	assert_eq(A.tPlaceTarget.emote, 0, "standalone posture clears active emote")
end

-- 14. Placement Studio Duplicate / Stage & Dup / Multiply (Batch 47)
do
	local function placeChat(str)
		A:OnChatMessage(sys_chan, { arMessageSegments = { { strText = "[NA-PLACE] " .. str } } })
	end
	local function click(fn, ...)
		fake_time = fake_time + 0.2
		fn(A, ...)
	end
	local function status() return A.wndPlaceStatusText:GetText() end

	-- XML: the Copy row and its buttons, wired to their handlers
	local dup_row = find_control_tag("PlaceDupRow")
	assert_true(dup_row:find('Visible="0"', 1, true) ~= nil, "Copy row hidden until hello says duplicate")
	local copy_label = find_control_tag("PlaceDupLabel")
	assert_true(copy_label:find('IgnoreMouse="0"', 1, true) ~= nil, "Copy help can be hovered while its buttons are disabled")
	assert_true(copy_label:find("Select an editable NPC or prop", 1, true) ~= nil, "Copy help explains how to start")
	assert_true(copy_label:find("Stage &amp; copy keeps your current edit", 1, true) ~= nil, "Copy help explains how to keep an edit")
	local report_duplicate = find_control_tag("ActionRemoveDupBtn")
	assert_true(find_control_tag("ActionRemoveDupBtnTitle"):find('Text="Flag duplicate"', 1, true) ~= nil, "the removal proposal is labelled as a report")
	assert_true(report_duplicate:find("Propose removing a duplicate", 1, true) ~= nil, "the report tooltip explains its effect")
	for name, fn in pairs({
		PlaceDupBtn = "OnPlaceDuplicate", PlaceStageDupBtn = "OnPlaceSubmit", PlaceMultiplyCountBtn = "OnPlaceMultiplyCount",
		PlaceMultiplySpacingBtn = "OnPlaceMultiplySpacing", PlaceMultiplyBtn = "OnPlaceMultiply",
	}) do
		local _, _, e = find_control_tag(name)
		local strEvent = xml_src:sub(e + 1, e + 120)
		assert_true(strEvent:find('Function="' .. fn .. '"', 1, true) ~= nil, name .. " calls " .. fn)
		assert_true(type(A[fn]) == "function", fn .. " exists")
	end

	-- a realm without the capability keeps the row hidden and the layout as before
	A:ResetPlacementSessionState()
	placeChat([[hello {"allowed":true,"views":true,"postures":true,"script_spawns":true,"proposals":true,"queued":0,"scale":true,"tilt":true,"emotes":true}]])
	assert_true(not A.wndPlaceDupRow:IsShown(), "no duplicate capability: Copy row hidden")

	placeChat([[hello {"allowed":true,"views":true,"postures":true,"script_spawns":true,"proposals":true,"queued":0,"scale":true,"tilt":true,"emotes":true,"verify":false,"duplicate":true}]])
	assert_true(A.bPlaceDuplicate)
	assert_true(A.wndPlaceDupRow:IsShown())
	assert_true(not A.wndPlaceDupBtn._enabled, "nothing selected")
	assert_true(not A.wndPlaceMultiplyBtn._enabled)

	-- an unedited prop duplicates in one click; the copy arrives as the new add selection
	sent_commands = {}
	placeChat([[select {"ok":true,"row":"s0000800","row_id":800,"creature":27031,"unit_kind":10,"supports_3d":true,"name":"Crates","world":426,"zone":595,"x":10,"y":20,"z":30,"yaw":0.5,"moving":"none","posture":0,"scale":1.0,"pitch":0,"roll":0,"emote":0}]])
	assert_true(A.wndPlaceDupBtn._enabled)
	assert_true(A.wndPlaceMultiplyBtn._enabled)
	assert_eq(A.wndPlaceMultiplyCountBtn:GetText(), "3 copies")
	assert_eq(A.wndPlaceMultiplySpacingBtn:GetText(), "2 m apart")
	click(A.OnPlaceDuplicate)
	assert_eq(sent_commands[#sent_commands], "/s !place dup")
	assert_eq(status(), "Placing a copy...")
	placeChat([[new {"ok":true,"unit":9001,"creature":27031,"unit_kind":10,"supports_3d":true,"name":"Crates","world":426,"zone":595,"x":11.755,"y":20,"z":29.04,"yaw":0.5,"posture":0,"scale":1.000,"pitch":0.0000,"roll":0.0000,"emote":0}]])
	assert_true(A.tPlaceTarget.add, "the copy is a new spawn")
	assert_eq(A.tPlaceTarget.unit, 9001)
	assert_eq(status(), "Position this copy, then use Stage & copy to continue.")
	assert_true(not A.wndPlaceDupBtn._enabled, "a copy not staged yet cannot be duplicated directly")
	assert_true(A.wndPlaceStageDupBtn._enabled)

	-- Stage & Dup: stages the copy as add with the note, then the next copy arrives and keeps the note
	A.wndPlaceNote:SetText("crate row")
	click(A.OnPlaceSubmit, A.wndPlaceStageDupBtn)
	assert_eq(sent_commands[#sent_commands], "/s !place stagedup add crate row")
	assert_true(A.bPlaceSubmitPending)
	assert_true(not A.wndPlaceStageDupBtn._enabled, "pending")
	placeChat([[staged {"n":1}]])
	assert_eq(A.nPlaceStageCount, 1)
	assert_eq(status(), "Edit staged. Placing a copy beside it...")
	assert_true(A.tPlaceTarget == nil)
	placeChat([[new {"ok":true,"unit":9002,"creature":27031,"unit_kind":10,"supports_3d":true,"name":"Crates","world":426,"zone":595,"x":13.5,"y":20,"z":28.1,"yaw":0.5,"posture":0,"scale":1.000,"pitch":0.0000,"roll":0.0000,"emote":0}]])
	assert_eq(A.tPlaceTarget.unit, 9002)
	assert_eq(A.wndPlaceNote:GetText(), "crate row", "the note carries over to the next stamp")
	assert_eq(status(), "Position this copy, then use Stage & copy to continue.")
	assert_eq(A.wndPlaceQueueBtn:GetText(), "Staged (1)")

	-- an edited live object: Duplicate is off (Stage & Dup keeps the edit); a remove flag cannot be stage-duplicated
	placeChat([[select {"ok":true,"row":"s0000801","row_id":801,"creature":11063,"unit_kind":0,"supports_3d":false,"name":"Guard","world":426,"zone":595,"x":10,"y":20,"z":30,"yaw":1.0,"moving":"none","posture":0,"scale":1.0,"pitch":0,"roll":0,"emote":0}]])
	assert_true(A.wndPlaceDupBtn._enabled)
	placeChat([[scale {"ok":true,"row":"s0000801","unit":5,"scale":1.25,"old":1.0}]])
	assert_true(not A.wndPlaceDupBtn._enabled, "scaled: not staged yet")
	assert_true(A.wndPlaceDupBtn._tooltip:find("Stage & copy", 1, true) ~= nil)
	local nSent = #sent_commands
	click(A.OnPlaceDuplicate)
	assert_eq(#sent_commands, nSent, "disabled Duplicate sends nothing")
	placeChat([[scale {"ok":true,"row":"s0000801","unit":5,"scale":1.0,"old":1.0}]])
	click(A.OnPlaceAction, A.wndActionRemoveDup)
	assert_true(A.bPlaceFlagDup)
	assert_true(not A.wndPlaceStageDupBtn._enabled, "remove_dup cannot be duplicated")
	assert_true(not A.wndPlaceMultiplyBtn._enabled)
	click(A.OnPlaceSubmit, A.wndPlaceStageDupBtn)
	assert_eq(#sent_commands, nSent)
	click(A.OnPlaceAction, A.wndActionMoveRotate)

	-- Multiply: the count and spacing cycle; the reply updates the staged count and keeps the selection
	click(A.OnPlaceMultiplyCount)
	assert_eq(A.wndPlaceMultiplyCountBtn:GetText(), "5 copies")
	click(A.OnPlaceMultiplySpacing)
	assert_eq(A.wndPlaceMultiplySpacingBtn:GetText(), "3 m apart")
	click(A.OnPlaceMultiply)
	assert_eq(sent_commands[#sent_commands], "/s !place multiply 5 3")
	assert_true(A.bPlaceSubmitPending)
	placeChat([[multiplied {"ok":true,"made":5,"asked":5,"spacing":3.000,"n":6,"max":25}]])
	assert_true(not A.bPlaceSubmitPending)
	assert_eq(A.nPlaceStageCount, 6)
	assert_eq(A.tPlaceTarget.row, "s0000801", "the source stays selected")
	assert_eq(status(), "Staged 5 copies (6/25). Select one or open Staged to adjust it.")
	assert_eq(A.wndPlaceQueueBtn:GetText(), "Staged (6)")
	for _ = 1, 3 do click(A.OnPlaceMultiplyCount) end
	assert_eq(A.wndPlaceMultiplyCountBtn:GetText(), "3 copies", "x5 -> x10 -> x2 -> x3")
	click(A.OnPlaceMultiply)
	placeChat([[multiplied {"ok":true,"made":2,"asked":3,"spacing":3.000,"n":25,"max":25}]])
	assert_eq(status(), "Staged 2 of 3 copies. Batch full (25/25). Open Staged to edit.")
	assert_true(not A.wndPlaceMultiplyBtn._enabled, "batch full")
	nSent = #sent_commands
	click(A.OnPlaceMultiply)
	assert_eq(#sent_commands, nSent)

	-- a server refusal clears the pending copy
	A.nPlaceStageCount = 0
	click(A.OnPlaceDuplicate)
	assert_true(A.bPlaceDupPending)
	placeChat([[err {"code":"unstaged","msg":"This edit is not staged yet: use Stage & Dup."}]])
	assert_true(not A.bPlaceDupPending)
	assert_eq(status(), "This edit is not staged yet: use Stage & Dup.")
	placeChat([[new {"ok":true,"unit":9003,"creature":500,"name":"Crate","world":426,"zone":595,"x":1,"y":2,"z":3,"yaw":0,"posture":0,"scale":1,"pitch":0,"roll":0,"emote":0}]])
	assert_eq(status(), "Previewing new spawn.", "a plain !place new is not taken for a copy")

	-- a session reset drops the capability
	A:ResetPlacementSessionState()
	assert_true(not A.bPlaceDuplicate)
	assert_true(not A.wndPlaceDupRow:IsShown())
end

-- 15. Placement Studio NPC Patrol Route / Waypoint Authoring (Batch 47)
do
	local function placeChat(str)
		A:OnChatMessage(sys_chan, { arMessageSegments = { { strText = "[NA-PLACE] " .. str } } })
	end
	local function click(fn, ...)
		fake_time = fake_time + 0.2
		fn(A, ...)
	end

	-- XML structural checks for Patrol UI & Templates
	find_control_tag("PlacePatrolRow")
	find_control_tag("PlacePatrolSummary")
	find_control_tag("PlacePatrolOpenBtn")
	find_control_tag("PlacePatrol")
	find_control_tag("PlacePatrolTargetText")
	find_control_tag("PlacePatrolTargetSelBtn")
	find_control_tag("PlacePatrolTargetStagedBtn")
	find_control_tag("PlacePatrolModeLoopBtn")
	find_control_tag("PlacePatrolModePingPongBtn")
	find_control_tag("PlacePatrolDwellEdit")
	find_control_tag("PlacePatrolAddBtn")
	find_control_tag("PlacePatrolUndoBtn")
	find_control_tag("PlacePatrolClearBtn")
	find_control_tag("PlacePatrolList")
	find_control_tag("PlacePatrolStatus")
	find_control_tag("PlacePatrolStageBtn")
	find_control_tag("PlacePatrolSubmitBtn")
	assert_true(xml_src:find('<Form%s+Name="PlacePatrolWpRow"') ~= nil, "missing PlacePatrolWpRow form")
	assert_true(xml_src:find('<Form%s+Name="PlacePatrolStagedRow"') ~= nil, "missing PlacePatrolStagedRow form")

	-- Pure dwell helper validation
	assert_eq(A.FormatPlacePatrolAddCommand(""), "/s !place patrol add")
	assert_eq(A.FormatPlacePatrolAddCommand("0"), "/s !place patrol add")
	assert_eq(A.FormatPlacePatrolAddCommand("2.50"), "/s !place patrol add 2.5")
	assert_eq(A.FormatPlacePatrolAddCommand("-1"), nil)
	assert_eq(A.FormatPlacePatrolAddCommand("301"), nil)
	assert_eq(A.FormatPlacePatrolAddCommand("abc"), nil)

	-- Capability gating: older realm hides PlacePatrolRow; patrols:true makes it available in More
	A:ResetPlacementSessionState()
	placeChat([[hello {"allowed":true,"views":true,"postures":true,"script_spawns":true,"proposals":true,"queued":0,"scale":true,"tilt":true,"emotes":true}]])
	assert_true(not A.wndPlacePatrolRow:IsShown(), "older realm hides PlacePatrolRow")

	placeChat([[hello {"allowed":true,"views":true,"postures":true,"script_spawns":true,"proposals":true,"queued":0,"scale":true,"tilt":true,"emotes":true,"patrols":true}]])
	assert_true(A.wndPlacePatrolRow:IsShown(), "patrols=true shows PlacePatrolRow")
	assert_eq(A.wndPlacePatrolSummary:GetText(), "Patrol: none")

	-- Existing NPC patrol workflow: Open -> Add WP + Dwell validation -> Mode -> Dwell cycle -> Undo -> Clear -> Submit
	sent_commands = {}
	placeChat([[select {"ok":true,"row":"s0000800","row_id":800,"creature":11063,"name":"Guard","world":426,"zone":595,"x":10,"y":20,"z":30,"yaw":1.0,"moving":"none","posture":0}]])
	click(A.OnPlacePatrolOpen)
	assert_true(A.wndPlacePatrol:IsShown())
	assert_eq(sent_commands[#sent_commands], "/s !place patrol target")
	placeChat([[patrol {"ok":true,"target":"selected","staged":null,"row":"s0000800","creature":11063,"mode":"loop","n":0,"max":32,"length_m":0.0,"waypoints":[]}]])
	assert_true(not A.wndPlacePatrolSubmitBtn._enabled, "cannot submit 0 waypoints")
	assert_true(not A.wndPlacePatrolStageBtn._enabled, "cannot stage 0 waypoints")

	local nBeforeInvalid = #sent_commands
	A.wndPlacePatrolDwellEdit:SetText("500")
	click(A.OnPlacePatrolAddWp)
	assert_eq(#sent_commands, nBeforeInvalid, "invalid dwell does not send chat command")
	assert_true(A.wndPlacePatrolStatus:GetText():find("0..=300", 1, true) ~= nil)

	A.wndPlacePatrolDwellEdit:SetText("0")
	click(A.OnPlacePatrolAddWp)
	assert_eq(sent_commands[#sent_commands], "/s !place patrol add")
	placeChat([[patrol {"ok":true,"target":"selected","staged":null,"row":"s0000800","creature":11063,"mode":"loop","n":1,"max":32,"length_m":0.0,"waypoints":[{"i":1,"x":10,"y":20,"z":30,"dwell_s":0}]}]])
	assert_true(not A.wndPlacePatrolSubmitBtn._enabled, "cannot submit fewer than 2 waypoints")

	A.wndPlacePatrolDwellEdit:SetText("2.5")
	click(A.OnPlacePatrolAddWp)
	assert_eq(sent_commands[#sent_commands], "/s !place patrol add 2.5")
	placeChat([[patrol {"ok":true,"target":"selected","staged":null,"row":"s0000800","creature":11063,"mode":"loop","n":2,"max":32,"length_m":6.0,"waypoints":[{"i":1,"x":10,"y":20,"z":30,"dwell_s":0},{"i":2,"x":16,"y":20,"z":30,"dwell_s":2.5}]}]])
	assert_true(A.wndPlacePatrolSubmitBtn._enabled, "2 waypoints enable Submit Patrol")
	assert_true(A.wndPlacePatrolStageBtn._enabled, "2 waypoints enable Stage Patrol")
	assert_eq(A.wndPlacePatrolSummary:GetText(), "Patrol (s0000800): 2 WPs (Loop)")
	assert_eq(#A.tPlacePatrolRows, 2)

	-- Cycle WP1 dwell (0 -> 2), switch mode, undo, clear
	click(A.OnPlacePatrolWpDwellCycle, A.tPlacePatrolRows[1]:FindChild("PlacePatrolWpDwellBtn"))
	assert_eq(sent_commands[#sent_commands], "/s !place patrol dwell 1 2")
	click(A.OnPlacePatrolMode, A.wndPlacePatrolModePingPongBtn)
	assert_eq(sent_commands[#sent_commands], "/s !place patrol mode ping_pong")
	placeChat([[patrol {"ok":true,"target":"selected","staged":null,"row":"s0000800","creature":11063,"mode":"ping_pong","n":2,"max":32,"length_m":6.0,"waypoints":[{"i":1,"x":10,"y":20,"z":30,"dwell_s":2.0},{"i":2,"x":16,"y":20,"z":30,"dwell_s":2.5}]}]])
	assert_true(A.wndPlacePatrolModePingPongBtn:IsChecked())
	assert_eq(A.wndPlacePatrolSummary:GetText(), "Patrol (s0000800): 2 WPs (Ping-Pong)")

	click(A.OnPlacePatrolUndo)
	assert_eq(sent_commands[#sent_commands], "/s !place patrol undo")
	click(A.OnPlacePatrolClear)
	assert_eq(sent_commands[#sent_commands], "/s !place patrol clear")

	-- Re-populate 2 waypoints and Submit Patrol with note
	placeChat([[patrol {"ok":true,"target":"selected","staged":null,"row":"s0000800","creature":11063,"mode":"ping_pong","n":2,"max":32,"length_m":6.0,"waypoints":[{"i":1,"x":10,"y":20,"z":30,"dwell_s":2.0},{"i":2,"x":16,"y":20,"z":30,"dwell_s":2.5}]}]])
	A.wndPlaceNote:SetText("Guard perimeter")
	click(A.OnPlacePatrolSubmit)
	assert_eq(sent_commands[#sent_commands], "/s !place patrol submit Guard perimeter")
	placeChat([[submitted {"ok":true,"id":910,"row":"s0000800","action":"patrol"}]])
	assert_true(not A.wndPlacePatrol:IsShown(), "submitted patrol closes overlay")
	assert_eq(A.wndPlacePatrolSummary:GetText(), "Patrol: none")
	assert_eq(A.wndPlaceNote:GetText(), "")

	-- Attach patrol to a staged edit
	click(A.OnPlacePatrolOpen)
	assert_true(A.wndPlacePatrol:IsShown())
	click(A.OnPlacePatrolPickStaged)
	assert_eq(sent_commands[#sent_commands], "/s !place batch")
	placeChat([[batch {"n":1,"max":25,"items":[{"row":"","creature":11064,"action":"add","x":10,"y":20,"z":30,"patrol_n":0,"patrol_mode":null}]}]])
	assert_eq(#A.tPlacePatrolRows, 1)
	click(A.OnPlacePatrolStagedChoose, A.tPlacePatrolRows[1])
	assert_eq(sent_commands[#sent_commands], "/s !place patrol target staged 1")
	placeChat([[patrol {"ok":true,"target":"staged","staged":1,"row":"new","creature":11064,"mode":"loop","n":2,"max":32,"length_m":5.0,"waypoints":[{"i":1,"x":10,"y":20,"z":30,"dwell_s":0},{"i":2,"x":15,"y":20,"z":30,"dwell_s":1.5}]}]])
	assert_true(not A.wndPlacePatrolStageBtn:IsShown(), "staged target hides Stage Patrol button")
	assert_eq(A.wndPlacePatrolSubmitBtn:GetText(), "Attach to Staged")
	assert_eq(A.wndPlacePatrolSummary:GetText(), "Patrol (Staged #1): 2 WPs (Loop)")

	click(A.OnPlacePatrolSubmit)
	assert_eq(sent_commands[#sent_commands], "/s !place patrol submit")
	placeChat([[patrol_attached {"ok":true,"staged":1,"mode":"loop","n":2}]])
	assert_true(not A.wndPlacePatrol:IsShown())
	assert_eq(A.wndPlacePatrolSummary:GetText(), "Patrol: none")
	assert_true(A.wndPlaceStatusText:GetText():find("Attached 2-waypoint patrol (Loop) to staged #1.", 1, true) ~= nil)
end

-- 16. Placement Studio Combined Capabilities Layout (duplicate:true + patrols:true)
do
	local function placeChat(str)
		A:OnChatMessage(sys_chan, { arMessageSegments = { { strText = "[NA-PLACE] " .. str } } })
	end
	A:ResetPlacementSessionState()
	placeChat([[hello {"allowed":true,"views":true,"postures":true,"script_spawns":true,"proposals":true,"queued":0,"scale":true,"tilt":true,"emotes":true,"verify":true,"duplicate":true,"patrols":true}]])
	assert_true(A.bPlaceDuplicate, "duplicate capability active")
	assert_true(A.bPlacePatrols, "patrols capability active")
	assert_true(A.wndPlaceScaleRow:IsShown(), "Scale row shown")
	assert_true(A.wndPlaceTiltRow:IsShown(), "Tilt row shown")
	assert_true(A.wndPlaceDupRow:IsShown(), "Copy/Dup row shown")
	assert_true(A.wndPlacePatrolRow:IsShown(), "Patrol row shown")

	-- The task panels share one fixed footprint. Only the active page can receive clicks.
	local function bounds(name)
		local tag = find_control_tag(name)
		return (tag:find('TAnchorPoint="1"') and 654 or 0) + tonumber(tag:match('TAnchorOffset="(%-?%d+)"')), (tag:find('BAnchorPoint="1"') and 654 or 0) + tonumber(tag:match('BAnchorOffset="(%-?%d+)"'))
	end
	local function inside(name, top, bottom)
		local y, b = bounds(name)
		assert_true(y >= top and b <= bottom and y < b, name .. " fits inside its panel")
	end
	local height = tonumber(place_form_tag:match('BAnchorOffset="(%-?%d+)"')) - tonumber(place_form_tag:match('TAnchorOffset="(%-?%d+)"'))
	assert_eq(height, 654, "fixed placement height fits 720p at default scale")
	inside("PlaceBottomSection", 0, height)
	inside("PlaceScaleRow", 170, 461)
	inside("PlaceTiltRow", 306, 461)
	inside("PlaceDupRow", 370, 465)
	inside("PlacePatrolRow", 309, 370)
	inside("PlaceNoteInput", 470, 508)
	inside("PlaceStatusText", 509, 552)
	inside("PlaceStageBtn", 555, 605)
	inside("PlaceSubmitBtn", 555, 605)

	-- Selecting an object enables both Copy/Dup controls and Patrol Route button together
	placeChat([[select {"ok":true,"row":"s0000802","row_id":802,"creature":27031,"unit_kind":10,"supports_3d":true,"name":"Crates","world":426,"zone":595,"x":10,"y":20,"z":30,"yaw":0.5,"moving":"none","posture":0,"scale":1.0,"pitch":0,"roll":0,"emote":0}]])
	assert_true(A.wndPlaceDupRow:IsShown() and A.wndPlaceDupBtn._enabled, "Duplicate enabled with both flags")
	assert_true(A.wndPlaceMultiplyBtn._enabled, "Multiply enabled with both flags")
	assert_true(A.wndPlacePatrolRow:IsShown() and A.wndPlacePatrolOpenBtn._enabled, "Patrol Route enabled with both flags")
end

Apollo.RegisterSlashCommand = orig_reg_slash
-- 17. Placement Studio XYZ drag keeps one preview in flight and sends the newest pose.
do
	local function reply(kind, data)
		A:OnChatMessage(sys_chan, { arMessageSegments = { { strText = "[NA-PLACE] " .. kind .. " " .. A.JsonEncode(data) } } })
	end
	local function select(row, moving)
		reply("select", { ok = true, row = row, row_id = 1, creature = 11063, name = "Guard", moving = moving,
			x = 100, y = 200, z = 300, yaw = 1.25 })
	end
	local function state(x, y, z, row)
		reply("state", { ok = true, row = row or "s0000001", x = x, y = y, z = z, yaw = 1.25, moved = true })
	end
	local function axis(name, value)
		local slider = A.tPlaceDragSliders[name]
		A:OnPlaceDragAxis(slider, slider, value)
	end
	local function tick(at)
		fake_time = at
		A:OnPlaceDragTick()
	end
	local function last()
		return sent_commands[#sent_commands]
	end

	for _, name in ipairs({ "X", "Y", "Z" }) do
		local tag, _, endTag = find_control_tag("PlaceDragAxis" .. name)
		assert_true(tag:find('Class="SliderBar"', 1, true) ~= nil)
		local events = xml_src:sub(endTag + 1, endTag + 180)
		assert_true(events:find('Name="SliderBarChanged" Function="OnPlaceDragAxis"', 1, true) ~= nil)
	end
	local background = find_control_tag("PlaceDragBackground")
	local done = find_control_tag("PlaceDragDone")
	assert_eq(tonumber(background:match(' BAnchorOffset="(%d+)"')) - tonumber(done:match(' BAnchorOffset="(%d+)"')),
		10, "drag background ends just below the buttons")

	-- A client reload can pair the new Lua with the v0.9.5 form. Run
	-- the full precision suite with that form and restore Orbit below.
	local find = A.wndPlacement.FindChild
	function A.wndPlacement:FindChild(name)
		if name ~= "PlaceOrbitOpen" then return find(self, name) end
	end
	A:InitPlaceDragControls()
	assert_eq(A.wndPlaceOrbitOpen, nil)
	A:ResetPlacementSessionState()
	reply("hello", { allowed = true, proposals = true })
	assert_true(not A.wndPlaceDragOpen._enabled, "no selection")
	local before = #printed_notices
	A:OpenPlacementWindow()
	A:OpenPlacementWindow()
	assert_eq(#printed_notices, before + 1, "warn once about the missing Orbit layout")
	assert_true(printed_notices[before + 1]:find("Restart WildStar", 1, true))

	select("s0000001", "patrol")
	assert_true(not A.wndPlaceDragOpen._enabled, "patrols cannot be moved")
	select("s0000001", "none")
	assert_true(A.wndPlaceDragOpen._enabled)
	sent_commands = {}
	fake_time = 100
	A:OnPlaceDragOpen()
	assert_true(A.wndPlaceDrag:IsShown())
	assert_true(not A.wndPlacement:FindChild("ModeMove"):IsShown() and not A.wndPlaceBottomSection:IsShown())
	assert_true(A.wndPlacement:FindChild("Details"):IsShown() and A.wndPlacement:FindChild("ObjectName"):IsShown())
	assert_eq(A.tPlaceDragSliders.x:GetValue(), 0)
	axis("x", 1)
	assert_eq(last(), "/s !place set 101.000 200.000 300.000 1.2500")
	assert_eq(A.tPlaceDragSliders.x:GetValue(), 1, "changing advances the native slider thumb")
	axis("y", 2)
	axis("z", -3)
	axis("x", A.tPlaceDragSliders.x:GetValue() + 3)
	assert_eq(A.tPlaceDragSliders.x:GetValue(), 4, "re-grabbing X continues from the previous offset")
	tick(100.2)
	assert_eq(#sent_commands, 1, "a slow reply cannot make pending inputs send in parallel")
	state(101, 200, 300, "s0000002")
	assert_eq(#sent_commands, 1, "a different row cannot acknowledge the preview")
	state(100, 200, 300)
	assert_eq(#sent_commands, 1, "an older pose cannot acknowledge the preview")
	state(101, 200, 300)
	assert_eq(last(), "/s !place set 104.000 202.000 297.000 1.2500", "the coalesced command carries all three axes")

	fake_time = 100.21
	state(104, 202, 297)
	axis("y", 3)
	A:OnPlaceDragDone()
	assert_eq(#sent_commands, 2, "release and Done still respect the rate limit")
	assert_true(A.wndPlaceDrag:IsShown(), "the latest preview must be sent and acknowledged before Done closes")
	tick(100.31)
	assert_eq(last(), "/s !place set 104.000 203.000 297.000 1.2500")
	state(104, 203, 297)
	assert_true(not A.wndPlaceDrag:IsShown())
	assert_true(A.wndPlacement:FindChild("PageMove"):IsShown() and A.wndPlaceBottomSection:IsShown())
	assert_true(A.timerPlaceDrag == nil)

	tick(101)
	A:OnPlaceDragOpen()
	axis("z", 5)
	A:OnPlaceDragCancel()
	assert_eq(last(), "/s !place set 104.000 203.000 302.000 1.2500")
	fake_time = 101.11
	state(104, 203, 302)
	assert_eq(last(), "/s !place set 104.000 203.000 297.000 1.2500", "cancel restores the pose at drag entry")
	state(104, 203, 297)
	assert_true(not A.wndPlaceDrag:IsShown())

	tick(102)
	A:OnPlaceDragOpen()
	axis("x", 1)
	axis("y", -1)
	local nSent = #sent_commands
	select("s0000002", "none")
	tick(102.5)
	assert_eq(#sent_commands, nSent, "a queued pose cannot move the next selected unit")
	assert_true(not A.wndPlaceDrag:IsShown())

	A:OnPlaceDragOpen()
	axis("x", 1)
	reply("err", { code = "bad_arg", msg = "Preview outside allowed range." })
	assert_true(not A.wndPlaceDrag:IsShown())
	assert_eq(A.wndPlaceStatusText:GetText(), "Preview outside allowed range.")

	tick(103)
	A:OnPlaceDragOpen()
	axis("x", 1)
	tick(107)
	assert_true(A.tPlaceTarget == nil, "a timeout requires resync before another edit")
	assert_true(A.timerPlaceDrag == nil)
	select("s0000002", "none")
	A:OnPlaceDragOpen()
	axis("y", 1)
	nSent = #sent_commands
	A:ResetPlacementSessionState()
	tick(108)
	assert_eq(#sent_commands, nSent, "world/session reset drops the queued preview")
	assert_true(not A.wndPlaceDrag:IsShown())

	reply("hello", { allowed = true })
	select("s0000001", "none")
	A:OnPlaceDragOpen()
	axis("x", 1)
	axis("y", 1)
	nSent = #sent_commands
	local orig_zone = GameLib.GetCurrentZoneId
	GameLib.GetCurrentZoneId = function() return 11 end
	tick(108.2)
	assert_eq(#sent_commands, nSent, "a zone change drops pending input even on the same map")
	assert_true(not A.wndPlaceDrag:IsShown())
	GameLib.GetCurrentZoneId = orig_zone
	A.wndPlacement.FindChild = find
	A:InitPlaceDragControls()
end

-- Orbit uses the native drag offsets, not hover, to request placement previews.
do
	local load, vector, project = Apollo.LoadForm, Vector3, GameLib.WorldLocToScreenPoint
	local studio = A.wndPlacement
	local shown, offsets = studio:IsShown(), studio._offsets
	local function reply(kind, data)
		A:OnChatMessage(sys_chan, { arMessageSegments = { { strText = "[NA-PLACE] " .. kind .. " " .. A.JsonEncode(data) } } })
	end
	local function getOffsets(self)
		local a = self._offsets
		return a[1],a[2],a[3],a[4]
	end
	studio.GetAnchorOffsets = getOffsets
	function studio:GetAnchorPoints() return 1,.5,1,.5 end
	studio:SetAnchorOffsets(-484,-327,-20,327)
	studio:Show(true)
	Apollo.LoadForm = function(doc,name,parent,handler)
		local w = load(doc,name,parent,handler)
		w.GetAnchorOffsets = getOffsets
		function w:ContainsMouse() return self._hover == true end
		function w:GetWidth() return self.width or 1920 end
		function w:GetHeight() return 1080 end
		function w:AddPixie(pixie) self.n = (self.n or 0)+1 return self.n end
		function w:UpdatePixie(id,pixie) self.updates = (self.updates or 0)+1 end
		function w:DestroyPixie(id) end
		function w:DestroyAllPixies() self.n = 0 end
		return w
	end
	local camera, visible = 760, true
	Vector3 = {New=function(x,y,z) return {x=x,y=y,z=z} end}
	GameLib.WorldLocToScreenPoint = function(p)
		if visible then return { x=camera+(p.x-10)*80, y=500-(p.y-20)*80+(p.z-30)*40 } end
	end
	local function open(scale)
		A:ResetPlacementSessionState()
		reply("hello",{allowed=true,proposals=true,scale=scale})
		reply("select",{ok=true,row="s0000001",name="Guard",moving="none",x=10,y=20,z=30,yaw=0,scale=1.125})
		assert_true(A.wndPlaceOrbitOpen._enabled)
		studio:Show(true)
		A:OnPlaceOrbitOpen()
		assert_true(not A.tPrecisionOrbit, "one set of handles in full Orbit mode")
		return A.tPlaceDrag.orbit
	end
	local function move(h,dx,dy)
		local l,t,r,b = h.wnd:GetAnchorOffsets()
		h.wnd:SetAnchorOffsets(l+dx,t+dy,r+dx,b+dy)
		A:OnPlaceOrbitFrame()
	end
	local function state(x,y,z,yaw)
		-- Real state replies encode yaw to four places. The addon encoder emits three.
		local packet = string.format('[NA-PLACE] state {"ok":true,"row":"s0000001","x":%f,"y":%f,"z":%f,"yaw":%.4f,"moved":true}',x,y,z,yaw)
		A:OnChatMessage(sys_chan,{arMessageSegments={{strText=packet}}})
	end
	local function scale(v)
		reply("scale",{ok=true,row="s0000001",scale=v})
	end
	-- Handles appear on selection. Watching a target must leave every normal
	-- editing control usable and must not reserve an outstanding preview.
	A:ResetPlacementSessionState()
	reply("hello",{allowed=true,proposals=true,scale=true})
	A:OpenPlacementWindow()
	local function selectOrbit(moving)
		reply("select",{ok=true,row="s0000001",name="Guard",moving=moving,x=10,y=20,z=30,yaw=0,scale=1})
	end
	selectOrbit("patrol")
	assert_true(not A.tPrecisionOrbit)
	selectOrbit("none")
	local live = A.tPrecisionOrbit
	assert_true(live and live.x.wnd:IsShown(), "automatic Orbit on selection")
	assert_true(not A.tPlaceDrag and not A.wndPlaceDrag:IsShown())
	assert_true(studio:FindChild("RailY")._enabled and studio:FindChild("ObjectPicker"):IsShown())
	sent_commands = {}
	camera = camera + 30
	A:OnPlaceOrbitFrame()
	assert_eq(#sent_commands,0)
	fake_time = 108
	move(live.y,0,40)
	assert_eq(sent_commands[1],"/s !place set 10.000 19.500 30.000 0.0000")
	assert_eq(studio:FindChild("WorldY"):GetText(),"Y  19.500")
	assert_eq(studio:FindChild("ValueY"):GetText(),"-0.5")
	assert_true(studio:FindChild("RailX")._enabled and A.tPlaceDrag.inline)
	A:OnPlaceStep(studio:FindChild("Step_0_5"))
	A:OnPrecisionStep(studio:FindChild("PlusX"))
	assert_eq(#sent_commands,1,"sliders and Orbit share the pending command")
	fake_time = 108.2
	state(10,19.5,30,0)
	assert_eq(sent_commands[2],"/s !place set 10.500 19.500 30.000 0.0000")
	state(10.5,19.5,30,0)
	assert_true(A.tPrecisionOrbit == live and not A.tPlaceDrag)
	assert_true(studio:FindChild("QuickStage")._enabled)
	A:OnOpenSearch(studio:FindChild("StudioFind"))
	assert_true(not A.tPrecisionOrbit and live.timer.stopped and live.canvas._destroyed)
	A:OnClearSearch()
	live = A.tPrecisionOrbit
	assert_true(live and live.x.wnd:IsShown())
	selectOrbit("none")
	assert_true(live.timer.stopped and live.canvas._destroyed and live ~= A.tPrecisionOrbit)
	live = A.tPrecisionOrbit
	A:ClosePlacementWindow()
	assert_true(not A.tPrecisionOrbit and live.timer.stopped and live.canvas._destroyed)
	A:OpenPlacementWindow()
	assert_true(A.tPrecisionOrbit and not A.tPlaceDrag)
	assert_eq(#sent_commands,2)
	local oldZone = GameLib.GetCurrentZoneId
	GameLib.GetCurrentZoneId = function() return 42 end
	live = A.tPrecisionOrbit
	move(live.x,80,0)
	assert_true(not A.tPrecisionOrbit and live.timer.stopped and live.canvas._destroyed)
	assert_eq(#sent_commands,2,"no stale edits across zones")
	GameLib.GetCurrentZoneId = oldZone
	reply("new",{ok=true,editing_staged=true,unit=122,creature=11063,name="Guard",
		x=10,y=20,z=30,yaw=0,scale=1})
	live = A.tPrecisionOrbit
	assert_true(A:IsEditingStaged() and live and live.scale.wnd:IsShown())
	fake_time = 108.4
	move(live.scale,0,-20)
	assert_eq(sent_commands[3],"/s !place scale 1.2")
	assert_eq(studio:FindChild("ValueSize"):GetText(),"1.20")
	reply("scale",{ok=true,row="s0000000",unit=122,scale=1.2})
	assert_true(A.tPrecisionOrbit == live and not A.tPlaceDrag)
	A:OnStudioAction(studio:FindChild("Review"))
	assert_true(not A.tPrecisionOrbit and live.timer.stopped and studio:FindChild("PageReview"):IsShown())
	A:OnStudioAction(studio:FindChild("Back"))
	assert_true(A.tPrecisionOrbit and A:IsEditingStaged())
	A:ResetPlacementSessionState()
	assert_true(not A.tPrecisionOrbit and not A.tPlaceDrag)
	camera = 760
	fake_time = 109
	local o = open(true)
	assert_true(o.canvas.n > 32)
	for _,h in ipairs(o) do assert_true(h.wnd:IsShown(),h.axis) end
	assert_true(not studio:FindChild("Details"):IsShown() and not studio:FindChild("Choose"):IsShown())
	assert_true(not studio:FindChild("ModeMove"):IsShown() and not A.wndPlaceBottomSection:IsShown())
	sent_commands = {}
	local left = o.x.left
	camera = camera + 50
	A:OnPlaceOrbitFrame()
	assert_eq(o.x.left,left+50)
	assert_true(o.canvas.updates > 0)
	camera = 1350
	A:OnPlaceOrbitFrame()
	assert_true(not o.x.wnd:IsShown(),"a handle under Studio is hidden")
	visible = false
	A:OnPlaceOrbitFrame()
	assert_eq(o.canvas.n,0)
	for _,h in ipairs(o) do assert_true(not h.wnd:IsShown()) end
	camera,visible = 760,true
	A:OnPlaceOrbitFrame()
	A:OnPlaceOrbitFrame()
	assert_eq(#sent_commands,0,"camera movement and redraws do not edit the object")
	-- Keep Apollo's resolution-change clamping separate from drag input.
	o.canvas.width = 1850
	move(o.x,-30,0)
	o.canvas.width = 1920
	A:OnPlaceOrbitFrame()
	assert_eq(#sent_commands,0)
	-- Cross a second handle without dropping the active one. Moving
	-- vertically on Turn cannot affect yaw.
	move(o.yaw,0,o.y.top-o.yaw.top)
	assert_true(o.yaw.wnd:IsShown() and o.y.top + 32 < o.yaw.top)
	A:OnPlaceOrbitFrame()
	assert_true(o.y.wnd:IsShown())
	assert_eq(#sent_commands,0)
	move(o.x,80,0)
	assert_eq(sent_commands[1],"/s !place set 11.000 20.000 30.000 0.0000")
	move(o.y,0,-80)
	move(o.z,0,40)
	move(o.yaw,-90,0)
	move(o.scale,0,-25)
	assert_eq(#sent_commands,1)
	fake_time = 109.2
	state(11,20,30,1)
	assert_eq(#sent_commands,1,"wrong yaw cannot acknowledge a move")
	state(11,20,30,0)
	assert_eq(sent_commands[2],"/s !place set 11.000 21.000 31.000 4.7124")
	state(11,21,31,4.7124)
	assert_eq(#sent_commands,2)
	fake_time = 109.4
	A:OnPlaceDragTick()
	assert_eq(sent_commands[3],"/s !place scale 1.38")
	A:OnPlaceDragCancel()
	assert_true(o.timer.stopped and o.canvas._destroyed)
	for _,h in ipairs(o) do assert_true(h.wnd._destroyed) end
	fake_time = 109.6
	reply("scale",{ok=true,row="s0000002",scale=1.38})
	assert_eq(#sent_commands,3)
	scale(1.38)
	assert_eq(sent_commands[4],"/s !place set 10.000 20.000 30.000 0.0000")
	fake_time = 109.8
	state(10,20,30,6.2832)
	assert_eq(sent_commands[5],"/s !place scale 1.125")
	scale(1.125)
	assert_true(not A.tPlaceDrag and studio:FindChild("ObjectPicker"):IsShown())
	fake_time = 110
	o = open(false)
	assert_true(not o.scale.wnd:IsShown())
	move(o.y,0,-800)
	A:OnPlaceDragDone()
	assert_true(o.timer.stopped and A.tPlaceDrag.finishing)
	state(10,30,30,0)
	assert_true(not A.tPlaceDrag)
	assert_eq(A.tPlaceTarget.y,30)
	assert_eq(studio:FindChild("WorldY"):GetText(),"Y  30.000")
	assert_eq(#sent_commands,6,"Done only previews")
	o = open(true)
	move(o.scale,0,-460)
	assert_true(not o.scale.wnd:IsShown(),"dragging a handle offscreen hides it")
	A:OnPlaceOrbitFrame()
	assert_true(o.scale.wnd:IsShown(),"hidden handles can be placed again")
	reply("hello",{allowed=true,scale=false})
	A:OnPlaceOrbitFrame()
	assert_true(not o.scale.wnd:IsShown())
	A:ResetPlacementSessionState()
	assert_true(o.timer.stopped and o.canvas._destroyed)
	studio:Show(shown)
	studio._offsets,studio.GetAnchorOffsets,studio.GetAnchorPoints = offsets,nil,nil
	Apollo.LoadForm,Vector3,GameLib.WorldLocToScreenPoint = load,vector,project
end

-- 18. Reopening a staged draft keeps the staged list until the server accepts an update.
do
	local function reply(kind, data)
		A:OnChatMessage(sys_chan, { arMessageSegments = { { strText = "[NA-PLACE] " .. kind .. " " .. A.JsonEncode(data) } } })
	end
	local function click(fn, ...)
		fake_time = fake_time + 0.2
		fn(A, ...)
	end
	local function stagedList(key)
		reply("batch", { n = 1, items = {{ row = "s0001428", edit_key = key, action = "move", x = 104 }} })
	end
	local function reopened(x)
		reply("select", { ok = true, editing_staged = true, row = "s0001428", row_id = 1428,
			creature = 27031, name = "Crates", x = x, y = 20, z = 30, yaw = 0.25, note = "move it over" })
	end
	local function last()
		return sent_commands[#sent_commands]
	end

	local hint = find_control_tag("PlacePreviewHint")
	assert_true(hint:find("Previews are live; only you see them.", 1, true) ~= nil)
	A:ResetPlacementSessionState()
	reply("hello", { allowed = true, proposals = true, scale = true })
	click(A.OnPlaceQueue)
	stagedList(41)
	for _, code in ipairs({ "stage_missing", "out_of_range" }) do
		click(A.OnPlaceViewSuggestion, A.tPlaceSuggestionRows[1])
		assert_eq(last(), "/s !place batch edit 41")
		assert_true(A.bPlaceSubmitPending, "wait for the server before changing selection")
		reply("err", { code = code, msg = "This draft is still staged." })
		assert_true(not A.bPlaceSubmitPending)
		assert_eq(A.nPlaceStageCount, 1)
		assert_eq(A.tPlaceQueue[1].edit_key, 41)
		assert_true(A.wndPlaceSuggestions:IsShown(), "the staged list remains available on failure")
		assert_eq(A.wndPlaceSuggestionsStatus:GetText(), "This draft is still staged.")
	end
	click(A.OnPlaceViewSuggestion, A.tPlaceSuggestionRows[1])
	reopened(104)
	assert_true(A:IsEditingStaged())
	assert_true(not A.wndPlaceSuggestions:IsShown())
	assert_eq(A.wndPlaceNote:GetText(), "move it over")
	assert_eq(A.wndPlaceStageBtn:GetText(), "Update Staged Edit")
	assert_eq(A.wndPlaceSubmitBtn:GetText(), "Cancel Edit")
	assert_true(A.wndPlaceDragOpen._enabled)
	reply("state", { ok = true, row = "s0001428", x = 106, moved = true })
	assert_eq(A.tPlaceQueue[1].x, 104, "live adjustment does not update the staged list")
	click(A.OnPlaceReset)
	assert_eq(last(), "/s !place reset")
	reopened(104)
	assert_eq(A.tPlaceTarget.x, 104)
	assert_eq(A.nPlaceStageCount, 1)
	click(A.OnPlaceSubmit, A.wndPlaceSubmitBtn)
	assert_eq(last(), "/s !place batch cancel")
	reply("edit_cancelled", { ok = true })
	assert_true(not A:IsEditingStaged())
	assert_eq(A.nPlaceStageCount, 1)

	click(A.OnPlaceQueue)
	stagedList(41)
	click(A.OnPlaceViewSuggestion, A.tPlaceSuggestionRows[1])
	reopened(104)
	reply("state", { ok = true, row = "s0001428", x = 108, moved = true })
	click(A.OnPlaceSubmit, A.wndPlaceStageBtn)
	assert_eq(last(), "/s !place stage move move it over")
	assert_eq(A.nPlaceStageCount, 1, "pending Stage cannot add a duplicate locally")
	reply("staged", { n = 1, replaced = true })
	assert_eq(A.nPlaceStageCount, 1)
	assert_eq(A.wndPlaceStatusText:GetText(), "Staged edit updated.")
	assert_true(not A:IsEditingStaged())
end

-- Stock "Report Bug" takeover: poll the top-level ReportBugDialog window
do
	local real_find, real_tm = Apollo.FindWindowByName, _G.ApolloTimer
	local polls = {}
	_G.ApolloTimer = { Create = function(i, rep, cb, h)
		local t = { interval = i, repeating = rep, callback = cb, handler = h }
		function t:Stop() end
		if cb == "OnStockBugPoll" then polls[#polls + 1] = t end
		return t
	end }
	local function tick() for _, t in ipairs(polls) do t.handler[t.callback](t.handler) end end
	local stock = make_widget("ReportBugDialog")
	stock._valid = true
	function stock:IsValid() return self._valid end
	local present = nil
	Apollo.FindWindowByName = function(n) if n == "ReportBugDialog" then return present end end

	A.timerStockBug, A.wndStockBug = nil, nil
	_G.NexusBugReport_StockHooks = nil
	A.wndMain:Show(false)
	-- missing window: no-op, timer still created once
	A:EnsureStockBugHooks()
	tick()
	assert_eq(#polls, 1)
	assert_eq(polls[1].interval, 0.2)
	assert_true(not A.wndMain:IsShown(), "no stock window: nothing opens")
	assert_true(A:OnSlashBugDebug():find("not found", 1, true) ~= nil)
	-- window appears later, hidden: attached but no redirect
	present = stock
	tick()
	assert_true(A:OnSlashBugDebug():find("attached, redirects=0", 1, true) ~= nil)
	assert_true(not A.wndMain:IsShown())
	-- shown: stock hidden, ours opened
	stock:Invoke()
	tick()
	assert_true(not stock:IsShown() and not stock._interrupt, "stock dialog releases its interrupt on redirect")
	assert_true(A.wndMain:IsShown(), "ours opened")
	assert_eq(_G.NexusBugReport_StockHooks.redirects, 1)
	-- ours already open: not toggled closed
	stock:Invoke()
	tick()
	assert_true(A.wndMain:IsShown(), "ours stays open")
	assert_eq(_G.NexusBugReport_StockHooks.redirects, 2)
	-- re-entry does not duplicate the timer
	A:OnWorldEntered()
	A:EnsureStockBugHooks()
	assert_eq(#polls, 1, "single timer")
	-- invalid handle is re-found
	stock._valid = false
	local stock2 = make_widget("ReportBugDialog")
	function stock2:IsValid() return true end
	present = stock2
	A.wndMain:Show(false)
	stock2:Show(true)
	tick()
	assert_true(A.wndStockBug == stock2 and A.wndMain:IsShown() and not stock2:IsShown(), "re-found after invalid")
	Apollo.FindWindowByName, _G.ApolloTimer = real_find, real_tm
	A.wndMain:Show(false)
end

-- 19. Live X, Y, Z coordinates, multi-point insert (New Report + Reply), /loc shortcut, and XML layout
do
	-- Pure coordinate formatting & edge-case guards
	assert_eq(A.FormatCoordNum(12.345), "12.35")
	assert_eq(A.FormatCoordNum(-0.001), "0.00", "negative near-zero formats as 0.00")
	assert_eq(A.FormatCoordNum(0), "0.00")
	assert_eq(A.FormatCoordNum(nil), nil)
	assert_eq(A.FormatCoordNum("123"), nil)
	assert_eq(A.FormatCoordNum(0 / 0), nil, "NaN rejected")
	assert_eq(A.FormatCoordNum(math.huge), nil, "inf rejected")
	assert_eq(A.FormatCoordNum(-math.huge), nil, "-inf rejected")

	assert_eq(A.FormatCoordsXYZ({ x = 1234.564, y = -89.126, z = -0.002 }), "1234.56, -89.13, 0.00")
	assert_eq(A.FormatCoordsXYZ({ x = 1, y = 2 }), nil, "missing axis returns nil")
	assert_eq(A.FormatCoordsXYZ(nil), nil)

	assert_eq(A.FormatZoneLabel({ zone_name = "Algoroc", zone_id = 10, world_id = 22 }), "Algoroc (Z:10 W:22)")
	assert_eq(A.FormatZoneLabel({ zone_name = "Algoroc" }), "Algoroc")
	assert_eq(A.FormatZoneLabel({ zone_id = 10, world_id = 22 }), "Z:10 W:22")
	assert_eq(A.FormatZoneLabel({}), "")

	local snapFull = {
		zone_name = "Algoroc",
		zone_id = 10,
		world_id = 22,
		player = { x = 100.5, y = -20.25, z = 300.75 },
		target = { name = "Caretaker", creature_id = 4201, is_player = false, pos = { x = 105.0, y = -20.0, z = 310.126 } },
	}
	assert_eq(A.FormatLocationReadout(snapFull), "100.50, -20.25, 300.75 | Algoroc (Z:10 W:22)")
	assert_eq(
		A.FormatLocationReadout({
			zone_name = "Protogames Academy Lobby",
			zone_id = 4509,
			world_id = 3173,
			player = { x = -29439.25, y = -775.67, z = -29386.15 },
		}),
		"-29439.25, -775.67, -29386.15 | Protogames Academy Lobby (Z:4509 W:3173)",
		"coordinates appear before long zone names"
	)
	assert_eq(A.FormatLocationReadout({ player = { x = 100.5, y = -20.25, z = 300.75 } }), "100.50, -20.25, 300.75", "missing zone omits separator")
	assert_eq(A.FormatLocationReadout({ zone_name = "   ", player = { x = 1, y = 2, z = 3 } }), "1.00, 2.00, 3.00", "whitespace-only zone omits separator")
	assert_eq(A.FormatLocationReadout({ zone_id = 10, world_id = 22, player = { x = 1, y = 2, z = 3 } }), "1.00, 2.00, 3.00 | Z:10 W:22", "missing zone name falls back to zone/world IDs")
	assert_eq(A.FormatLocationReadout({ zone_name = "Algoroc", zone_id = 10 }), "Position unavailable | Algoroc (Z:10)")
	assert_eq(A.FormatLocationReadout({}), "Location unavailable")
	assert_eq(A.FormatLocationReadout(nil), "Location unavailable")

	assert_eq(A.FormatPlayerCoordSnippet(snapFull), "Pos: 100.50, -20.25, 300.75")
	assert_eq(A.FormatPlayerCoordSnippet({}), nil)
	assert_eq(A.FormatTargetCoordSnippet(snapFull), "Target (Caretaker #4201): 105.00, -20.00, 310.13")
	assert_eq(
		A.FormatTargetCoordSnippet({ target = { name = "Scout", is_player = false, pos = { x = 1, y = 2, z = 3 } } }),
		"Target (Scout): 1.00, 2.00, 3.00"
	)
	assert_eq(
		A.FormatTargetCoordSnippet({ target = { name = "SecretPlayerName", is_player = true, pos = { x = 1, y = 2, z = 3 } } }),
		"Target (Player): 1.00, 2.00, 3.00",
		"player target name stays redacted"
	)
	assert_eq(A.FormatTargetCoordSnippet({ target = { name = "NoPos", pos = nil } }), nil)
	assert_eq(A.FormatTargetCoordSnippet({}), nil)

	assert_eq(
		A.FormatLocChatMessage(snapFull),
		"[Loc] Algoroc (Z:10 W:22) | Pos: 100.50, -20.25, 300.75 | Target (Caretaker #4201): 105.00, -20.00, 310.13"
	)
	assert_eq(
		A.FormatLocChatMessage({ zone_name = "Algoroc", zone_id = 10, player = { x = 1, y = 2, z = 3 } }),
		"[Loc] Algoroc (Z:10) | Pos: 1.00, 2.00, 3.00"
	)
	assert_eq(A.FormatLocChatMessage({}), "[Loc] Location unavailable.")

	-- AppendCoordSnippet: empty, multi-point newlines, trailing newline, exact max limit, overflow guard
	local s1, e1 = A.AppendCoordSnippet("", "Pos: 1.00, 2.00, 3.00", 8000)
	assert_eq(e1, nil)
	assert_eq(s1, "Pos: 1.00, 2.00, 3.00")
	local s2, e2 = A.AppendCoordSnippet(s1, "Pos: 4.00, 5.00, 6.00", 8000)
	assert_eq(e2, nil)
	assert_eq(s2, "Pos: 1.00, 2.00, 3.00\nPos: 4.00, 5.00, 6.00")
	local s3, e3 = A.AppendCoordSnippet("Notes:\n", "Target (NPC): 7.00, 8.00, 9.00", 8000)
	assert_eq(e3, nil)
	assert_eq(s3, "Notes:\nTarget (NPC): 7.00, 8.00, 9.00", "existing trailing newline is not doubled")
	local exactBase = string.rep("a", 8000 - #"Pos: 1.00, 2.00, 3.00" - 1)
	local sExact, eExact = A.AppendCoordSnippet(exactBase, "Pos: 1.00, 2.00, 3.00", 8000)
	assert_eq(eExact, nil)
	assert_eq(#sExact, 8000)
	local sOver, eOver = A.AppendCoordSnippet(exactBase .. "x", "Pos: 1.00, 2.00, 3.00", 8000)
	assert_eq(sOver, nil)
	assert_true(eOver ~= nil and eOver:find("8000", 1, true) ~= nil, "overflow returns limit error")
	local sEmpty, eEmpty = A.AppendCoordSnippet("abc", "   ", 8000)
	assert_eq(sEmpty, nil)
	assert_true(eEmpty ~= nil)

	-- Live UI + /loc + timer lifecycle tests
	local orig_get_player = GameLib.GetPlayerUnit
	local orig_get_zone_id = GameLib.GetCurrentZoneId
	local orig_get_world_id = GameLib.GetCurrentWorldId
	local orig_get_zone_map = GameLib.GetCurrentZoneMap
	local orig_post_channel = ChatSystemLib.PostOnChannel
	local orig_reg_slash_loc = Apollo.RegisterSlashCommand
	local orig_print = _G.Print

	local slash_map = {}
	Apollo.RegisterSlashCommand = function(cmd, fnName, inst)
		slash_map[cmd] = { fn = fnName, inst = inst }
	end

	local playerPos = { x = 10.25, y = 5.5, z = -42.75 }
	local targetPos = { x = 15.0, y = 5.5, z = -40.0 }
	local targetUnit = {
		GetName = function() return "Patrol Bot" end,
		GetType = function() return "NonPlayer" end,
		GetPosition = function() return targetPos end,
	}
	local currentTarget = targetUnit
	GameLib.GetCurrentZoneId = function() return 10 end
	GameLib.GetCurrentWorldId = function() return 22 end
	GameLib.GetCurrentZoneMap = function() return { id = 10, strName = "Algoroc" } end
	GameLib.GetPlayerUnit = function()
		return {
			GetPosition = function() return playerPos end,
			GetTarget = function() return currentTarget end,
		}
	end

	A:OnLoad()
	A:OnDocumentReady()
	assert_true(slash_map["coords"] ~= nil and slash_map["coords"].fn == "OnSlashLoc", "/coords slash command registered")
	assert_true(slash_map["bugloc"] ~= nil and slash_map["bugloc"].fn == "OnSlashLoc", "/bugloc slash command registered")
	assert_true(slash_map["loc"] == nil, "does not collide with native WildStar client /loc")

	-- Track SetText calls on CoordsReadout to verify unchanged ticks don't wipe user selection
	local readoutWrites = 0
	local origSetText = A.wndCoordsReadout.SetText
	A.wndCoordsReadout.SetText = function(selfW, txt)
		readoutWrites = readoutWrites + 1
		return origSetText(selfW, txt)
	end
	local descSel = nil
	A.wndDescription.SetSel = function(selfW, s, e) descSel = { s, e } end

	A:OpenWindow("new")
	assert_true(A.timerCoords ~= nil and A.timerCoords.repeating == true and A.timerCoords.interval == 0.5, "live coords timer starts on open")
	assert_eq(A.wndCoordsReadout:GetText(), "10.25, 5.50, -42.75 | Algoroc (Z:10 W:22)")
	assert_eq(A.wndReplyCoordsReadout:GetText(), "10.25, 5.50, -42.75 | Algoroc (Z:10 W:22)")
	assert_eq(A.wndTargetInfo:GetText(), "Target: Patrol Bot\nXYZ: 15.00, 5.50, -40.00")
	assert_true(A.wndInsertPosBtn._enabled, "+ Pos enabled when player position exists")
	assert_true(A.wndInsertTargetBtn._enabled, "+ Target enabled when target has position")
	local writesAfterOpen = readoutWrites

	-- Unchanged tick does not rewrite CoordsReadout (preserves Ctrl+C selection)
	A:OnCoordsTick()
	assert_eq(readoutWrites, writesAfterOpen, "unchanged coords skip redundant SetText")

	-- Multi-point insert in Description as NPC moves from A -> B -> C
	A.wndDescription:SetText("Escort route waypoints:")
	assert_true(A:OnInsertPlayerCoords())
	assert_true(A:OnInsertTargetCoords())
	targetPos = { x = 22.5, y = 6.0, z = -35.25 }
	A:OnCoordsTick()
	assert_eq(A.wndTargetInfo:GetText(), "Target: Patrol Bot\nXYZ: 22.50, 6.00, -35.25", "TargetInfo updates live as NPC moves")
	assert_true(A:OnInsertTargetCoords())
	targetPos = { x = 30.0, y = 6.25, z = -28.0 }
	assert_true(A:OnInsertTargetCoords(), "OnInsertTargetCoords reads fresh coords at click time")
	assert_eq(
		A.wndDescription:GetText(),
		"Escort route waypoints:\nPos: 10.25, 5.50, -42.75\nTarget (Patrol Bot): 15.00, 5.50, -40.00\nTarget (Patrol Bot): 22.50, 6.00, -35.25\nTarget (Patrol Bot): 30.00, 6.25, -28.00"
	)
	assert_true(descSel ~= nil and descSel[1] == #A.wndDescription:GetText(), "cursor moves to end after insert")
	assert_eq(A.wndCounter:GetText(), tostring(#A.wndDescription:GetText()) .. " / 8000")

	-- Moving player updates CoordsReadout on tick
	playerPos = { x = 50.0, y = 10.0, z = -10.0 }
	A:OnCoordsTick()
	assert_eq(readoutWrites, writesAfterOpen + 1, "moved player updates CoordsReadout")
	assert_eq(A.wndCoordsReadout:GetText(), "50.00, 10.00, -10.00 | Algoroc (Z:10 W:22)")

	-- Clearing target disables + Target button
	currentTarget = nil
	A:OnTargetChanged()
	assert_true(not A.wndInsertTargetBtn._enabled, "+ Target disabled when no target")
	assert_true(not A.wndReplyInsertTargetBtn._enabled, "reply + Target disabled when no target")
	assert_eq(A:OnInsertTargetCoords(), false, "inserting target coords fails cleanly when untargeted")
	assert_true(A.wndStatus:GetText():find("No target", 1, true) ~= nil)

	-- Overflow protection in Description (kMaxChars = 8000)
	local nearFull = string.rep("z", 7995)
	A.wndDescription:SetText(nearFull)
	assert_eq(A:OnInsertPlayerCoords(), false, "refuses insert exceeding 8000 chars")
	assert_eq(A.wndDescription:GetText(), nearFull, "existing description untouched on overflow")
	assert_true(A.wndStatus:GetText():find("8000", 1, true) ~= nil)

	-- ReplyBox insert + kReplyMaxChars (4000) protection
	currentTarget = targetUnit
	A:OnTargetChanged()
	A.wndReplyBox:SetText("")
	assert_true(A:OnInsertReplyPlayerCoords())
	assert_true(A:OnInsertReplyTargetCoords())
	assert_eq(
		A.wndReplyBox:GetText(),
		"Pos: 50.00, 10.00, -10.00\nTarget (Patrol Bot): 30.00, 6.25, -28.00"
	)
	assert_eq(A.wndReplyCounter:GetText(), tostring(#A.wndReplyBox:GetText()) .. " / 4000")
	local replyFull = string.rep("r", 3995)
	A.wndReplyBox:SetText(replyFull)
	assert_eq(A:OnInsertReplyPlayerCoords(), false, "refuses reply insert exceeding 4000 chars")
	assert_eq(A.wndReplyBox:GetText(), replyFull)
	assert_true(A.wndReplyStatus:GetText():find("4000", 1, true) ~= nil)

	-- CloseWindow & OnMainWindowClosed (Esc) stop coords timer
	local activeCoordsTimer = A.timerCoords
	A:CloseWindow()
	assert_true(activeCoordsTimer.stopped and A.timerCoords == nil, "CloseWindow stops coords timer")
	A:OpenWindow("new")
	local escTimer = A.timerCoords
	A:OnMainWindowClosed()
	assert_true(escTimer.stopped and A.timerCoords == nil, "OnMainWindowClosed stops coords timer")
	A:OpenWindow("new")
	local worldTimer = A.timerCoords
	A:OnWorldEntered()
	assert_true(worldTimer.stopped and A.timerCoords == nil, "OnWorldEntered stops coords timer")

	-- /loc prints to ChatSystemLib.PostOnChannel and falls back cleanly to Print
	local posted = {}
	ChatSystemLib.PostOnChannel = function(chan, msg, sender)
		posted[#posted + 1] = { chan = chan, msg = msg, sender = sender }
	end
	local locLine = A:OnSlashLoc()
	assert_eq(locLine, "[Loc] Algoroc (Z:10 W:22) | Pos: 50.00, 10.00, -10.00 | Target (Patrol Bot): 30.00, 6.25, -28.00")
	assert_eq(#posted, 1)
	assert_eq(posted[1].chan, ChatSystemLib.ChatChannel_System)
	assert_eq(posted[1].msg, locLine)
	assert_true(
		not A.ShouldSuppressChatMessage(sys_chan, { arMessageSegments = { { strText = locLine } } }),
		"[Loc] system chat line must remain visible"
	)

	-- Fallback to Print when PostOnChannel is unavailable + nil player guard
	ChatSystemLib.PostOnChannel = nil
	local printed = {}
	_G.Print = function(s) printed[#printed + 1] = s end
	GameLib.GetPlayerUnit = function() return nil end
	local locNoPlayer = A:OnSlashLoc()
	assert_eq(locNoPlayer, "[Loc] Algoroc (Z:10 W:22) | Position unavailable")
	assert_eq(printed[1], locNoPlayer)

	-- Throwing GetPosition is safely caught by pcall
	GameLib.GetPlayerUnit = function()
		return {
			GetPosition = function() error("bad unit") end,
			GetTarget = function() return nil end,
		}
	end
	local snapErr = A:ReadLocationSnapshot()
	assert_eq(snapErr.player, nil)
	assert_eq(snapErr.target, nil)

	-- XML structural & non-overlap checks for CoordsBar and ReplyCoordsBar
	assert_true(xml_src:find('Name="WindowClosed" Function="OnMainWindowClosed"', 1, true) ~= nil, "NexusBugReportForm wires WindowClosed")
	local descTag, descStart = find_control_tag("Description")
	local coordsBarTag, coordsBarStart = find_control_tag("CoordsBar")
	local coordsReadoutTag = find_control_tag("CoordsReadout")
	local insertPosTag = find_control_tag("InsertPosBtn")
	local insertTargetTag = find_control_tag("InsertTargetBtn")
	local statusTag = find_control_tag("Status")
	local _, reportToolsStart = find_control_tag("ReportToolsPanel")
	assert_true(coordsBarStart > descStart and coordsBarStart < cat_list_pos and coordsBarStart < reportToolsStart, "CoordsBar z-order sits below dropdowns and ReportToolsPanel")
	assert_true(coordsReadoutTag:find('Class="EditBox"', 1, true) ~= nil and coordsReadoutTag:find('ReadOnly="1"', 1, true) ~= nil, "CoordsReadout is a selectable ReadOnly EditBox")
	assert_true(coordsReadoutTag:find('Font="CRB_InterfaceTiny_BB"', 1, true) ~= nil, "CoordsReadout uses CRB_InterfaceTiny_BB to prevent clipping")
	assert_true(coordsReadoutTag:find('NoSelectOnFocus="1"', 1, true) == nil, "CoordsReadout allows select-on-focus for Ctrl+C")
	local descB = tonumber(descTag:match('BAnchorOffset="(%-?%d+)"'))
	local barT = tonumber(coordsBarTag:match('TAnchorOffset="(%-?%d+)"'))
	local barB = tonumber(coordsBarTag:match('BAnchorOffset="(%-?%d+)"'))
	local statusT = tonumber(statusTag:match('TAnchorOffset="(%-?%d+)"'))
	assert_eq(barB - barT, 30, "CoordsBar is 30px tall")
	assert_eq(tonumber(coordsReadoutTag:match('TAnchorOffset="(%-?%d+)"')), 0, "CoordsReadout fills full 30px CoordsBar height (top)")
	assert_eq(tonumber(coordsReadoutTag:match('BAnchorOffset="(%-?%d+)"')), 0, "CoordsReadout fills full 30px CoordsBar height (bottom)")
	assert_eq(tonumber(insertPosTag:match('TAnchorOffset="(%-?%d+)"')), 0, "InsertPosBtn aligns with 30px CoordsReadout (top)")
	assert_eq(tonumber(insertPosTag:match('BAnchorOffset="(%-?%d+)"')), 0, "InsertPosBtn aligns with 30px CoordsReadout (bottom)")
	assert_eq(tonumber(insertTargetTag:match('TAnchorOffset="(%-?%d+)"')), 0, "InsertTargetBtn aligns with 30px CoordsReadout (top)")
	assert_eq(tonumber(insertTargetTag:match('BAnchorOffset="(%-?%d+)"')), 0, "InsertTargetBtn aligns with 30px CoordsReadout (bottom)")
	assert_true(descB < barT and barB < statusT, "Description, CoordsBar, and Status do not overlap vertically")
	local roR = tonumber(coordsReadoutTag:match('RAnchorOffset="(%-?%d+)"'))
	local posL = tonumber(insertPosTag:match('LAnchorOffset="(%-?%d+)"'))
	local posR = tonumber(insertPosTag:match('RAnchorOffset="(%-?%d+)"'))
	local tgtL = tonumber(insertTargetTag:match('LAnchorOffset="(%-?%d+)"'))
	assert_true(roR < posL and posR < tgtL, "CoordsReadout, + Pos, and + Target have clean horizontal gaps")

	local detailScrollTag = find_control_tag("DetailScroll")
	local replySecTag = find_control_tag("ReplySection")
	local replyCoordsBarTag = find_control_tag("ReplyCoordsBar")
	local replyReadoutTag = find_control_tag("ReplyCoordsReadout")
	local replyBoxTag = find_control_tag("ReplyBox")
	local replyPosTag = find_control_tag("ReplyInsertPosBtn")
	local replyTargetTag = find_control_tag("ReplyInsertTargetBtn")
	assert_true(replyReadoutTag:find('Class="EditBox"', 1, true) ~= nil and replyReadoutTag:find('ReadOnly="1"', 1, true) ~= nil, "ReplyCoordsReadout is a selectable ReadOnly EditBox")
	assert_true(replyReadoutTag:find('Font="CRB_InterfaceTiny_BB"', 1, true) ~= nil, "ReplyCoordsReadout uses CRB_InterfaceTiny_BB to prevent clipping")
	local detailScrollB = tonumber(detailScrollTag:match('BAnchorOffset="(%-?%d+)"'))
	local replySecT = tonumber(replySecTag:match('TAnchorOffset="(%-?%d+)"'))
	local replyCoordsBarB = tonumber(replyCoordsBarTag:match('BAnchorOffset="(%-?%d+)"'))
	local replyBoxT = tonumber(replyBoxTag:match('TAnchorOffset="(%-?%d+)"'))
	local replyBoxB = tonumber(replyBoxTag:match('BAnchorOffset="(%-?%d+)"'))
	assert_eq(detailScrollB, -174, "DetailScroll leaves room for 30px ReplyCoordsBar")
	assert_eq(replySecT, -170, "ReplySection height accommodates 30px ReplyCoordsBar")
	assert_eq(replyCoordsBarB, 30, "ReplyCoordsBar is 30px tall")
	assert_eq(tonumber(replyReadoutTag:match('TAnchorOffset="(%-?%d+)"')), 0, "ReplyCoordsReadout fills full 30px ReplyCoordsBar height (top)")
	assert_eq(tonumber(replyReadoutTag:match('BAnchorOffset="(%-?%d+)"')), 0, "ReplyCoordsReadout fills full 30px ReplyCoordsBar height (bottom)")
	assert_eq(tonumber(replyPosTag:match('TAnchorOffset="(%-?%d+)"')), 0, "ReplyInsertPosBtn aligns with 30px ReplyCoordsReadout (top)")
	assert_eq(tonumber(replyPosTag:match('BAnchorOffset="(%-?%d+)"')), 0, "ReplyInsertPosBtn aligns with 30px ReplyCoordsReadout (bottom)")
	assert_eq(tonumber(replyTargetTag:match('TAnchorOffset="(%-?%d+)"')), 0, "ReplyInsertTargetBtn aligns with 30px ReplyCoordsReadout (top)")
	assert_eq(tonumber(replyTargetTag:match('BAnchorOffset="(%-?%d+)"')), 0, "ReplyInsertTargetBtn aligns with 30px ReplyCoordsReadout (bottom)")
	assert_eq(replyBoxT, 34, "ReplyBox sits 4px below 30px ReplyCoordsBar")
	assert_eq((-replySecT) - replyBoxT - (-replyBoxB), 72, "ReplyBox preserves 72px height")
	assert_true(detailScrollB < replySecT, "DetailScroll sits cleanly above ReplySection")
	assert_true(replyCoordsBarB < replyBoxT, "ReplyCoordsBar sits cleanly above ReplyBox")

	GameLib.GetPlayerUnit = orig_get_player
	GameLib.GetCurrentZoneId = orig_get_zone_id
	GameLib.GetCurrentWorldId = orig_get_world_id
	GameLib.GetCurrentZoneMap = orig_get_zone_map
	ChatSystemLib.PostOnChannel = orig_post_channel
	Apollo.RegisterSlashCommand = orig_reg_slash_loc
	_G.Print = orig_print
end

-- Emotes can be reached directly after selection, without going through More.
do
	local function w(name) return A.wndPlacement:FindChild(name) end
	local function selectMob(moving)
		A:HandlePlacePayload("select", {ok=true,row="s0000602",row_id=602,creature=27136,unit_kind=0,
			name="Wildvine Hunter",world=22,zone=483,x=10,y=20,z=30,yaw=0,moving=moving,posture=0,emote=0})
	end
	local _, _, buttonEnd = find_control_tag("QuickEmotes")
	assert_true(xml_src:sub(buttonEnd + 1, buttonEnd + 120):find('Name="ButtonSignal" Function="OnPlacePostureMenu"') ~= nil)
	for _, tab in ipairs({"PlacePosturesTabBtn", "PlaceEmotesTabBtn"}) do
		assert_true(find_control_tag(tab):find('BAnchorPoint="1" BAnchorOffset="0"') ~= nil, tab .. " stays inside its row")
	end
	local filters = find_control_tag("PlaceEmoteFilters")
	assert_eq(tonumber(filters:match('RAnchorOffset="(%d+)"')) - tonumber(filters:match('LAnchorOffset="(%d+)"')), 432)
	local quick = w("QuickEmotes")
	A:ResetPlacementSessionState()
	A:HandlePlacePayload("hello", {allowed=true,postures=true,emotes=true,scale=true})
	A:OpenPlacementWindow()
	assert_true(not quick:IsShown())
	selectMob("none")
	assert_true(w("PageMove"):IsShown() and quick:IsShown() and quick._enabled)
	assert_eq(quick:GetText(), "     Emotes")
	sent_commands = {}
	A:OnPlacePostureMenu(quick)
	assert_true(A.wndPlacePostures:IsShown() and A.wndPlaceEmoteFilters:IsShown())
	assert_eq(A.strPlacePostureTab, "emotes")
	assert_true(A.wndPlacePosturesList._offsets[2] > tonumber(filters:match('BAnchorOffset="(%d+)"')))
	A:OnPlaceEmoteCategory(A.wndPlaceEmoteFilters:FindChild("EmoteCatWildlife"))
	assert_eq(#A.tPlaceEmoteOptions, 19)
	assert_eq(#sent_commands, 0)
	fake_time = fake_time + 0.2
	for _, option in ipairs(A.tPlaceEmoteOptions) do
		if option:GetData() == 180 then A:OnPlaceEmotePick(option) break end
	end
	assert_eq(sent_commands[1], "/s !place emote 180")
	A:HandlePlacePayload("emote", {ok=true,row="s0000602",unit=2,posture=7,emote=180,old_emote=0})
	A:OnStudioAction(w("Review"))
	assert_true(not quick:IsShown() and w("ReviewBody"):GetText():find("Creature Idle 1", 1, true) ~= nil)
	assert_eq(#sent_commands, 1, "review does not submit a preview")
	for _, mode in ipairs({"Rotate","Scale"}) do
		A:OnStudioAction(w("Mode" .. mode))
		assert_true(quick:IsShown() and quick._enabled)
	end
	A:OnPlacePostureMenu(quick)
	assert_true(A.wndPlaceEmoteClearBtn._enabled)
	fake_time = fake_time + 0.2
	A:OnPlaceEmoteClear()
	assert_eq(sent_commands[2], "/s !place emote 0")
	A:OnStudioAction(w("ModeMore"))
	assert_true(not quick:IsShown() and A.wndPlacePostureBtn:IsShown(), "More keeps the original picker and note row")
	A:OnStudioAction(w("ModeMove"))
	for _, moving in ipairs({"wander","patrol"}) do
		selectMob(moving)
		assert_true(quick:IsShown() and not quick._enabled and not A.wndPlacePostureBtn._enabled)
		A:OnPlacePostureMenu(quick)
		assert_true(not A.wndPlacePostures:IsShown())
	end
	selectMob("none")
	A:HandlePlacePayload("hello", {allowed=true,emotes=true})
	A:OnPlacePostureMenu(quick)
	assert_true(A.wndPlaceEmoteFilters:IsShown() and not A.wndPlacePosturesTabBtn:IsShown())
	A:HandlePlacePayload("hello", {allowed=true,postures=true})
	assert_eq(quick:GetText(), "     Posture")
	assert_true(not A.wndPlaceEmoteFilters:IsShown() and #A.tPlacePostureOptions > 0)
	A:HandlePlacePayload("hello", {allowed=true})
	assert_true(not quick:IsShown() and not A.wndPlacePostures:IsShown())
end

-- The client can deliver clicks to buttons behind a visible picker.
-- Check the underlying controls themselves, including after a server refresh.
do
	local function w(name) return A.wndPlacement:FindChild(name) end
	local function tools(shown)
		for _, name in ipairs({"ObjectName","Choose","Details","ModeMove","ModeRotate","ModeScale","ModeMore",
			"LineRotate","PlaceBottomSection"}) do
			assert_eq(w(name):IsShown(), shown, "underlying control " .. name)
		end
	end
	A:ResetPlacementSessionState()
	A:HandlePlacePayload("hello", {allowed=true,postures=true,emotes=true,views=true,proposals=true,patrols=true,scale=true})
	A:OpenPlacementWindow()
	A:HandlePlacePayload("select", {ok=true,row="s0000602",row_id=602,creature=27136,unit_kind=0,
		name="Wildvine Hunter",world=22,zone=483,x=10,y=20,z=30,yaw=0,moving="none",posture=0,emote=0})
	A:OnStudioAction(w("ModeRotate"))
	tools(true)
	A:OnPlacePostureMenu(w("QuickEmotes"))
	tools(false)
	for _, category in ipairs({"Cast","Social","State","Work","Wildlife"}) do
		A:OnPlaceEmoteCategory(A.wndPlaceEmoteFilters:FindChild("EmoteCat" .. category))
		assert_eq(A.strPlaceEmoteCategory, category:lower())
		A:RefreshPlacementControls()
		assert_true(A.wndPlacePostures:IsShown() and w("GoProposals"):IsShown())
		tools(false)
	end
	A:ClosePlacePostures()
	tools(true)
	assert_eq(A.strStudioPage, "Rotate")
	A:OnPlacePostureMenu(w("QuickEmotes"))
	A:OnPlacePostureTab(A.wndPlacePosturesTabBtn)
	tools(false)
	fake_time = fake_time + 1
	A:OnPlacePosturePick(A.tPlacePostureOptions[3])
	assert_eq(sent_commands[#sent_commands], "/s !place posture 2")
	tools(true)
	for _, panel in ipairs({"Nearby","Similar","Suggestions","Mine","Patrol"}) do
		fake_time = fake_time + 1
		A["OnPlace" .. panel .. (panel == "Patrol" and "Open" or "")](A)
		assert_true(A["wndPlace" .. panel]:IsShown(), panel)
		tools(false)
		A["ClosePlace" .. panel](A)
		tools(true)
	end
	A:OnStudioAction(w("GoProposals"))
	fake_time = fake_time + 1
	A:OnPlaceMine()
	A:ClosePlaceMine()
	assert_true(w("PageProposals"):IsShown() and not w("ModeMove"):IsShown())
end

-- Studio navigation, preview recovery and non-destructive report handoff.
do
	local function w(name) return A.wndPlacement:FindChild(name) end
	local function click(name)
		fake_time = fake_time + 0.2
		A:OnStudioAction(w(name))
	end
	local function page(active)
		for _,name in ipairs({"Move","Rotate","Scale","More","Align","Choose","Recover","Details","Reset","Review","Proposals"}) do
			assert_eq(w("Page"..name):IsShown(),name == active,"while on "..active.." check "..name)
		end
	end
	local function last() return sent_commands[#sent_commands] end
	for fn in xml_src:gmatch('<Event[^>]+Function="([^"]+)"') do
		assert_true(type(A[fn]) == "function", fn .. " is wired")
	end
	A:ResetPlacementSessionState()
	sent_commands = {}
	w("CreatureId"):SetText("56803")
	click("Spawn")
	assert_eq(#sent_commands,0)
	A:HandlePlacePayload("hello",{allowed=true})
	A:OpenPlacementWindow()
	page("Choose")
	assert_true(not w("SpawnTools"):IsShown())
	click("Spawn")
	assert_eq(#sent_commands,0)
	A:HandlePlacePayload("hello",{allowed=true,scale=true,tilt=true,proposals=true,views=true})
	assert_true(w("SpawnTools"):IsShown())
	for _,value in ipairs({"","0","-5","1.2","56803 /s !place reset","2147483648","4294967295","4294967296"}) do
		w("CreatureId"):SetText(value)
		click("Spawn")
		assert_eq(#sent_commands,0)
	end
	w("CreatureId"):SetText(" 56803 ")
	click("Spawn")
	assert_eq(last(),"/s !place new 56803")
	page("Choose")
	A:HandlePlacePayload("new",{ok=true,unit=13,creature=56803,name="Eldan Force Field",x=1,y=2,z=3,yaw=0,scale=0.6})
	page("Move")
	assert_eq(w("ObjectName"):GetText(),"Eldan Force Field")
	assert_true(not w("Undo")._enabled)
	click("ModeRotate")
	page("Rotate")
	click("Face")
	page("Align")
	click("Back")
	page("Rotate")
	click("ModeScale")
	page("Scale")
	assert_true(w("ScaleCursor")._offsets[1] < 212, "0.6x appears below the 1x center mark")
	click("ModeMore")
	page("More")
	assert_true(not A.wndPlaceNote:IsShown())
	assert_true(not w("Help"):IsShown() and not w("Reset"):IsShown() and not w("Undo"):IsShown(), "note field has its own row")
	click("Details")
	page("Details")
	click("ModeMove")
	local snapshot = A.ReadLocationSnapshot
	A.ReadLocationSnapshot = function() return {player={x=1,y=6,z=6}} end
	click("Help")
	page("Recover")
	assert_true(w("Distance"):GetText():find("5.0 m away",1,true) ~= nil)
	A.ReadLocationSnapshot = function() return {} end
	click("CheckDistance")
	assert_eq(w("Distance"):GetText(),"Distance unavailable")
	A.ReadLocationSnapshot = snapshot
	click("Return")
	assert_eq(last(),"/s !place to_me")
	click("Forward")
	assert_eq(last(),"/s !place nudge 2 0 0")
	click("Ground")
	assert_eq(last(),"/s !place ground")
	click("Raise")
	assert_eq(last(),"/s !place nudge 0 0 1")
	click("Normal")
	assert_eq(last(),"/s !place scale 1")
	A:HandlePlacePayload("state",{ok=true,x=9,y=8,z=7,yaw=1,scale=1})
	page("Recover")
	click("Back")
	assert_true(w("Undo")._enabled)
	click("Undo")
	assert_eq(last(),"/s !place set 1.000 2.000 3.000 0.0000")
	click("GoProposals")
	page("Proposals")
	click("GoPlacement")
	page("Move")
	local count = #sent_commands
	click("Reset")
	page("Reset")
	click("Keep")
	page("Move")
	click("Review")
	page("Review")
	assert_eq(#sent_commands,count,"navigation must not send a proposal or reset")
	assert_true(A.wndPlaceSubmitBtn:IsShown() and A.wndPlaceStageBtn:IsShown())
	click("Back")
	assert_true(not A.wndPlaceSubmitBtn:IsShown() and not A.wndPlaceStageBtn:IsShown())
	A.wndDescription:SetText(string.rep("x",8000))
	click("Help")
	click("Evidence")
	assert_eq(A.wndDescription:GetText(),string.rep("x",8000))
	A.wndDescription:SetText("Existing notes")
	click("Evidence")
	assert_true(A.wndMain:IsShown())
	assert_true(A.wndDescription:GetText():find("Existing notes",1,true) == 1)
	assert_true(A.wndDescription:GetText():find("Eldan Force Field (#56803)",1,true) ~= nil)
	for i=count+1,#sent_commands do assert_eq(sent_commands[i],"/s !bugi hello","only handshake allowed for draft") end
	A:OnPlacementModeBtn()
	page("Move")
	A:HandlePlacePayload("select",{ok=true,row="s0000009",name="Another object",x=10,y=20,z=30,yaw=0})
	assert_true(not w("Undo")._enabled)
	click("QuickStage")
	assert_true(last():find("^/s !place stage ") ~= nil)
	A:HandlePlacePayload("select",{ok=true,row="s0000009",editing_staged=true,name="Staged crate",x=10,y=20,z=30,yaw=0})
	local pending = #sent_commands
	click("Choose")
	click("Spawn")
	assert_eq(#sent_commands,pending,"cannot replace an in-progress staged edit")
	click("GoReport")
	assert_true(A:IsEditingStaged() and A.wndPlacement:IsShown(), "report handoff preserves staged editing")
	assert_true(A.wndPlacement._interrupt and A.wndMain._interrupt, "staged Studio stays active behind report")
	A:OnCancel()
	assert_true(A.wndPlacement._interrupt and not A.wndMain._interrupt, "closing report leaves staged Studio in control")
	A:StudioReport("new")
	assert_true(last() ~= "/s !place batch cancel")
	A:OnPlacementModeBtn()
	page("Move")
	A:HandlePlacePayload("hello",{allowed=false})
	assert_true(not A.wndPlacement:IsShown())
	assert_true(not A.wndMain:FindChild("DeskProposals"):IsShown())
end

-- #1214. Closing the last interrupting window returns control to the client.
do
	local report, studio = A.wndMain, A.wndPlacement
	A:HandlePlacePayload("hello", { allowed = true })
	A:OpenWindow("new")
	A:OnCancel()
	assert_true(not report._interrupt, "X releases report")
	A:OnSlash()
	A:OnSlashTickets()
	A:OnSlashTickets()
	assert_true(not report._interrupt, "tickets toggle releases report")
	A:OnSlash()
	A:OnPlacementModeBtn()
	assert_true(not report._interrupt and studio._interrupt, "handoff to Studio")
	A:StudioReport("new")
	assert_true(report._interrupt and not studio._interrupt, "handoff to report")
	report:Close() -- Escape
	assert_true(not report._interrupt and not A.timerCoords, "Escape also performs cleanup")
	A:OnSlashPlace(nil, "")
	A:OnSlashPlace(nil, "")
	assert_true(not studio._interrupt, "placement toggle releases Studio")
	A:OpenPlacementWindow()
	A:OnPlaceClose()
	assert_true(not studio._interrupt, "Studio X releases Studio")
	A:OpenPlacementWindow()
	A:HandlePlacePayload("hello", { allowed = false })
	assert_true(not studio._interrupt, "loss of placement access releases Studio")
end

-- Precision shares the existing private preview with Orbit. A copy selected
-- from Nearby rejoins its original queue slot even at the 25-edit limit.
do
	local function w(n) return A.wndPlacement:FindChild(n) end
	local function last() return sent_commands[#sent_commands] end
	local function click(n)
		fake_time = fake_time + 0.2
		A:OnStudioAction(w(n))
	end
	local function reply(k,d)
		A:OnChatMessage(sys_chan,{arMessageSegments={{strText="[NA-PLACE] "..k.." "..A.JsonEncode(d)}}})
	end
	local function rail(k,n)
		local s=w("Rail"..k)
		A:OnPrecisionSlide(s,s,n)
	end
	local function enter(k,n)
		local field=w("Value"..k)
		field:SetText(n)
		A:OnPrecisionReturn(field)
	end
	local function tick()
		fake_time=fake_time+0.2
		A:OnPlaceDragTick()
	end
	local function state(x,y,z,yaw)
		-- The realm sends yaw to four decimals. The addon report encoder rounds to three.
		local line = string.format('[NA-PLACE] state {"ok":true,"row":"s0000000","x":%.3f,"y":%.3f,"z":%.3f,"yaw":%.4f,"moved":true}',x,y,z,yaw)
		A:OnChatMessage(sys_chan,{arMessageSegments={{strText=line}}})
	end
	local function copy()
		reply("new",{ok=true,editing_staged=true,unit=122,creature=11063,name="Guard",
			x=10,y=20,z=30,yaw=0,scale=1,note="gate"})
	end
	A:ResetPlacementSessionState()
	sent_commands={}
	reply("hello",{allowed=true,proposals=true,duplicate=true,scale=true,queued=25,postures=true})
	A:OpenPlacementWindow()
	fake_time=fake_time+1
	A:OnPlaceNearby()
	reply("nearby",{ok=true,r=A.nPlaceNearbyRadius,items={
		{eid=121,cid=11063,name="Guard",row=0,d=1,stage=4},
		{eid=122,cid=11063,name="Guard",row=0,d=2,stage=5},
		{eid=123,cid=11063,name="Guard",row=0,d=3}}})
	A:OnPlaceNearbyFilter(A.wndPlaceNearby:FindChild("PlaceNearbyEditable"))
	assert_eq(#A.tPlaceNearbyRows,2)
	assert_true(A.tPlaceNearbyRows[2]:FindChild("NearbyBadges"):GetText():find("Staged #5",1,true))
	fake_time=fake_time+0.2
	A:OnPlaceNearbyRow(A.tPlaceNearbyRows[2])
	assert_eq(last(),"/s !place select 122")
	copy()
	assert_true(A:IsEditingStaged() and A:CanMovePlacementTarget())
	assert_true(w("PageMove"):IsShown() and not w("PrecisionQuick"):IsShown())
	assert_true(not w("ModeMove"):IsShown() and not w("PageNudge"):IsShown())
	assert_eq(w("QuickStage"):GetText(),"     Update")
	assert_eq(w("ValueY"):GetText(),"+0.0")
	assert_eq(w("WorldX"):GetText(),"X  10.000")
	assert_eq(w("WorldY"):GetText(),"Y  20.000")
	assert_eq(w("WorldZ"):GetText(),"Z  30.000")
	assert_true(not w("PrecisionCopy")._enabled)
	local start=#sent_commands
	for _,k in ipairs({"X","Y","Z","Turn","Size"}) do
		local xml=find_control_tag("Rail"..k)
		assert_true(xml:find('Class="SliderBar"',1,true))
		assert_true(w("Rail"..k)._enabled)
	end
	for _,v in ipairs({"1e500","nan","-11","1 /s !place submit add",""}) do enter("Y",v) end
	assert_eq(#sent_commands,start)
	fake_time=fake_time+0.2
	rail("X",2)
	assert_eq(last(),"/s !place set 12.000 20.000 30.000 0.0000")
	rail("Y",1)
	enter("Z","-2.5")
	rail("Turn",90)
	rail("Size",-100)
	assert_eq(w("WorldX"):GetText(),"X  12.000")
	assert_eq(w("WorldY"):GetText(),"Y  21.000")
	assert_eq(w("WorldZ"):GetText(),"Z  27.500")
	assert_true(not w("QuickStage")._enabled)
	click("QuickStage")
	assert_eq(#sent_commands,start+1,"one command outstanding, cannot commit a stale pose")
	state(12,20,30,0)
	assert_eq(w("WorldZ"):GetText(),"Z  27.500","older reply must not roll back the latest input")
	assert_eq(last(),"/s !place set 12.000 21.000 27.500 1.5708")
	tick()
	state(12,21,27.5,1.5708)
	assert_eq(last(),"/s !place scale 0.1")
	reply("scale",{ok=true,row="s0000000",unit=121,scale=0.1})
	assert_true(A.tPlaceDrag and not w("QuickStage")._enabled)
	reply("scale",{ok=true,row="s0000000",unit=122,scale=0.1})
	assert_true(not A.tPlaceDrag and w("QuickStage")._enabled)
	assert_eq(w("ValueSize"):GetText(),"0.10")
	click("PrecStep0")
	A:OnPrecisionStep(w("PlusY"))
	assert_eq(last(),"/s !place set 12.000 21.100 27.500 1.5708")
	state(12,21.1,27.5,1.5708)
	click("PrecStepFine")
	assert_true(w("PrecMarkFine"):IsShown() and w("StepMarkFine"):IsShown())
	A:OnPrecisionStep(w("MinusY"))
	assert_eq(last(),"/s !place set 12.000 21.090 27.500 1.5708")
	state(12,21.09,27.5,1.5708)
	assert_eq(w("WorldY"):GetText(),"Y  21.090")
	assert_eq(w("ValueY"):GetText(),"1.09")
	click("QuickStage")
	assert_eq(last(),"/s !place stage add gate")
	reply("staged",{n=25,replaced=true})
	assert_eq(A.nPlaceStageCount,25)
	assert_true(not A:IsEditingStaged() and w("PageChoose"):IsShown())
	click("BrowseQueue")
	assert_eq(last(),"/s !place batch")
	reply("batch",{n=2,items={{action="add",creature=11063,edit_key=50,x=1,y=2,z=3},
		{action="add",creature=11063,edit_key=51,x=4,y=5,z=6}}})
	assert_true(A.tPlaceSuggestionRows[2]:FindChild("SuggestionTitle"):GetText():find("#2",1,true))
	fake_time=fake_time+0.2
	A:OnPlaceViewSuggestion(A.tPlaceSuggestionRows[2])
	assert_eq(last(),"/s !place batch edit 51")
	copy()
	click("Review")
	fake_time=fake_time+0.2
	A:OnPlaceSubmit(A.wndPlaceSubmitBtn)
	assert_eq(last(),"/s !place batch cancel")
	reply("edit_cancelled",{ok=true})
	reply("select",{ok=true,row="s0000012",unit=111,creature=11063,name="Guard",x=1,y=2,z=3,yaw=0,scale=1})
	click("PrecisionCopy")
	assert_true(w("PrecisionCopies"):IsShown() and not w("PrecisionQuick"):IsShown())
	assert_true(A.wndPlaceMultiplyBtn._enabled)
	click("Align")
	assert_true(w("PrecisionAlign"):IsShown() and not w("PrecisionCopies"):IsShown())
	click("PrecAlignHere")
	assert_eq(last(),"/s !place to_me_face")
	click("Align")
	click("Nudge")
	assert_true(w("PageNudge"):IsShown() and not w("PageMove"):IsShown())
	A:OnPlaceStep(w("Step_0_01"))
	A:OnPlaceNudge(w("NudgeDownBtn"))
	assert_eq(last(),"/s !place nudge 0 0 -0.01")
	reply("state",{ok=true,row="s0000012",x=1,y=-929.29,z=3,yaw=0,moved=true})
	click("NudgeBack")
	assert_true(w("PageMove"):IsShown())
	assert_eq(w("WorldY"):GetText(),"Y  -929.290")
	assert_eq(w("ValueY"):GetText(),"+0.0", "long moves rebase only the offsets")
	assert_true(w("PrecMarkFine"):IsShown())
	rail("Y",-0.1)
	assert_eq(w("WorldY"):GetText(),"Y  -929.390")
	reply("err",{code="bad_arg",msg="Rejected"})
	assert_eq(w("WorldY"):GetText(),"Y  -929.290", "rejection restores server position")
	fake_time=fake_time+0.2
	rail("Size",100)
	assert_eq(last(),"/s !place scale 10")
	reply("err",{code="bad_arg",msg="Rejected"})
	assert_true(not A.tPlaceDrag)
	assert_eq(w("ValueSize"):GetText(),"1.00")
	reply("state",{ok=true,row="s0000012",x=101,y=2,z=3,yaw=0,moved=true})
	assert_eq(w("ValueX"):GetText(),"+0.0")
	fake_time=fake_time+0.2
	rail("X",0.5)
	assert_eq(last(),"/s !place set 101.500 2.000 3.000 0.0000","a long move rebases the rails without teleporting back")
	reply("state",{ok=true,row="s0000012",x=101.5,y=2,z=3,yaw=0,moved=true})
	assert_eq(A.tPlaceTarget.ox,1,"reset origin preserved")
	A.bTesterFeedback=true
	A:RefreshEvidence(true)
	assert_true(A.wndReportTools:IsShown() and A.wndReportFields:IsShown())
	A:ResetEvidenceResults()
	assert_true(A.wndReportFields:IsShown() and A.wndReportTools:IsShown())
	A:ResetPlacementSessionState()
	A:ClosePlacementWindow()
end

-- Precision home is deliberately sparse. Searching reveals controls without
-- firing the matching action or silently changing the proposal.
do
	local function w(name) return A.wndPlacement:FindChild(name) end
	local function action(name) A:OnStudioAction(w(name)) end
	local function search(name)
		local field = w("StudioSearch")
		field:SetText(name)
		A:OnFieldSearch(field)
	end
	A:ResetPlacementSessionState()
	A:HandlePlacePayload("hello",{allowed=true,scale=true,proposals=true,duplicate=true,emotes=true,postures=true})
	A:OpenPlacementWindow()
	local function selectTarget()
		A:HandlePlacePayload("select",{ok=true,unit=122,creature=11063,row="s0001427",world=22,zone=11,moving="none",name="Exile Scout",x=10,y=20,z=30,yaw=0,scale=1})
	end
	selectTarget()
	sent_commands={}
	assert_true(w("ObjectPicker"):IsShown() and not w("ObjectKind"):IsShown())
	assert_true(w("RemoveObject"):IsShown() and w("RemoveObject")._enabled)
	assert_true(not w("PrecisionQuick"):IsShown() and not w("PrecisionCopies"):IsShown())
	assert_true(not A.wndPlaceOrbitOpen:IsShown(), "the full-screen controls stay on Tools")
	assert_true(not A.tPrecisionOrbit, "no projection API available")
	A:OnOpenSearch(w("StudioFind"))
	assert_true(w("StudioResults"):IsShown() and w("StudioNext"):IsShown())
	A:OnFieldPage(w("StudioNext"))
	assert_eq(A.tFieldSearch.first,11)
	search("orBIT")
	assert_eq(#A.tFieldSearch.items,1)
	A:OnFieldReturn()
	assert_true(w("PageMore"):IsShown() and A.wndPlaceOrbitOpen:IsShown())
	assert_true(not w("RemoveObject"):IsShown() and not A.wndPlaceNote:IsShown())
	action("ToolSteps")
	assert_true(w("PageMove"):IsShown() and w("PrecisionQuick"):IsShown())
	action("GoPlacement")
	assert_true(not w("PrecisionQuick"):IsShown())
	search("remove object")
	A:OnFieldReturn()
	assert_true(not A.bPlaceFlagDup and w("PageMove"):IsShown())
	A:OnRemoveObject()
	assert_true(w("PageReview"):IsShown() and A.bPlaceFlagDup)
	assert_eq(A.wndPlaceSubmitBtn:GetText(),"Submit removal")
	action("Back")
	assert_true(not A.bPlaceFlagDup and w("PageMove"):IsShown())
	assert_eq(#sent_commands,0)
	A:OnRemoveObject()
	fake_time=fake_time+1
	A.wndPlaceNote:SetText("Unwanted guard")
	A:OnPlaceSubmit(A.wndPlaceSubmitBtn)
	assert_eq(sent_commands[1],"/s !place submit remove_dup Unwanted guard")
	A:ClearPlaceSubmitPending()
	selectTarget()
	A.tPlaceTarget.editing_staged=true
	A:OnRemoveObject()
	assert_true(not A.bPlaceFlagDup and not A.tRemovalTarget)
	A.tPlaceTarget.editing_staged=nil
	A.tPlaceTarget.script_spawn=true
	A:OnRemoveObject()
	assert_true(not A.bPlaceFlagDup)
	A.tPlaceTarget.script_spawn=nil
	A.strPlaceEmoteCategory="all"
	search("Emotes")
	A:OnFieldReturn()
	assert_true(A.wndPlacePostures:IsShown())
	local box=A.wndPlacePostures:FindChild("EmoteSearch")
	box:SetText("#180")
	A:OnEmoteSearch()
	assert_eq(#A.tPlaceEmoteOptions,1)
	assert_eq(A.tPlaceEmoteOptions[1]:GetData(),180)
	box:SetText("[missing")
	A:OnEmoteSearch()
	assert_eq(#A.tPlaceEmoteOptions,0)
	assert_true(A.wndPlacePostures:FindChild("EmoteEmpty"):IsShown())
	A:OnClearEmoteSearch()
	assert_true(#A.tPlaceEmoteOptions>20)
	assert_eq(#sent_commands,1)
	A:ClosePlacePostures()
	A:ClosePlacementWindow()
	A:ResetPlacementSessionState()
end

-- Inline evidence and reply captures bind to one open, still-selected ticket.
do
	A:OpenWindow("new")
	A:HandleBugiPayload("hello",{tester_feedback=true})
	assert_true(A.wndReportFields:IsShown() and A.wndReportTools:IsShown())
	assert_eq(A.wndDescription._offsets[4],-315)
	A.wndAttachScreenshot:SetCheck(true)
	A:OnScreenshotToggle()
	assert_true(A.wndAttachScreenshot:GetText():find("On",1,true))
	A:OnClearReportEvidence()
	assert_true(not A.wndAttachScreenshot:IsChecked())
	local field=A.wndMain:FindChild("DeskSearch")
	field:SetText("orbit")
	A:OnFieldSearch(field)
	assert_eq(#A.tFieldSearch.items,0,"no placement results for ordinary accounts")
	A:OnClearSearch()
	assert_true(A.wndNewPanel:IsShown())
	A:SwitchTab("tickets")
	local function ticket(id,open)
		A:HandleBugiPayload("detail",{id=id,ok=true,status=open and "posted" or "withdrawn",can_reply=open})
	end
	local function attach()
		A.wndReplyScreenshot:SetCheck(true)
		A:OnReplyScreenshot()
		A:OnSendReply()
	end
	ticket(51,true)
	A.wndReplyBox:SetText("Door still blocked")
	GameLib.TakeScreenshot=function() return true end
	attach()
	assert_true(not A.wndMain:IsShown() and not A.tQueue)
	A:OnCaptureReportScreenshot()
	A:OnSendCapturedReport()
	assert_true(A.wndMain:IsShown() and A.tQueue[1]:find("[ticket-screenshot:",1,true))
	assert_true(A.tQueue[#A.tQueue]:find("!bugi reply 51 #",1,true))
	A:StopSending()
	assert_true(not A.wndReplyScreenshot:IsChecked())
	ticket(52,true)
	attach()
	A:OnCaptureReportScreenshot()
	ticket(53,true)
	A:OnSendCapturedReport()
	assert_true(not A.tQueue,"a delayed screenshot cannot follow the player to a different ticket")
	GameLib.TakeScreenshot=function() return false end
	attach()
	A:OnCaptureReportScreenshot()
	A:OnSendCapturedReport()
	assert_true(not A.tQueue and A.wndMain:IsShown())
	GameLib.TakeScreenshot=nil
	A.wndReplyBox:SetText("")
	attach()
	assert_true(A.tQueue[1]:find("[ticket-print:",1,true))
	assert_true(A.tQueue[#A.tQueue]:find("!bugi reply 53 #",1,true))
	A:StopSending()
	ticket(54,false)
	assert_true(not A.wndReplyScreenshot:IsShown())
	A:CloseWindow()
end

GameLib.GetGameTime = orig_get_game_time
_G.Print = nil

print(string.format("NexusBugReport.test.lua: %d assertions passed", nAssertions))
