-- Standalone Lua 5.1 unit tests for addons/NexusBugReport/NexusBugReport.lua.
-- Run from launcher root: lua5.1 tests/NexusBugReport.test.lua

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
	function w:Invoke() self._shown = true end
	function w:IsShown() return self._shown end
	function w:SetCheck(b) self._checked = (b ~= false) end
	function w:IsChecked() return self._checked end
	function w:Enable(b) self._enabled = (b ~= false) end
	function w:SetFocus() end
	function w:SetMaxTextLength() end
	function w:SetTextColor() end
	function w:SetData(d) self._data = d end
	function w:GetData() return self._data end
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

-- 5. Reply line builder (800-char limit + !bugp chunking + !bugi reply <num> #<key>)
local rlines_empty, rerr_empty = A:BuildReplyLines(311, "   ")
assert_true(rlines_empty == nil and rerr_empty ~= nil)
local rlines_too_long, rerr_long = A:BuildReplyLines(311, string.rep("a", 801))
assert_true(rlines_too_long == nil and rerr_long ~= nil)

local long_reply = string.rep("Still stuck on stage 2! ", 32)
local rlines, rerr = A:BuildReplyLines(311, long_reply)
assert_true(rlines ~= nil and rerr == nil, "valid 800-char reply failed: " .. tostring(rerr))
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
local count_before = #sent_commands
A:TrySendHello()
assert_eq(#sent_commands, count_before, "TrySendHello must be a no-op once acked")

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
assert_eq(A.wndDescription._offsets[4], -130)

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
assert_eq(A.wndDescription._offsets[4], -130)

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
assert_true(new_panel_top ~= nil and new_panel_top >= 104, "NewReportPanel TAnchorOffset must be >= 104")
assert_true(tickets_panel_top ~= nil and tickets_panel_top >= 104, "MyTicketsPanel TAnchorOffset must be >= 104")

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

print("NexusBugReport.test.lua: all assertions passed")
