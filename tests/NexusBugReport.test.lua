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
	function w:SetAnchorOffsets() end
	function w:ArrangeChildrenVert() end
	function w:RecalculateContentExtents() end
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
	GetGameTime = function() return 12345 end,
	GetFrameRate = function() return 60.0 end,
	GetLatency = function() return 42 end,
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

print("NexusBugReport.test.lua: all assertions passed")
