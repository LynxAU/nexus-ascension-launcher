-- NexusBugReport: an in-game bug report window, ticket inbox, and two-way reply client.
--
--   /bug  or  /bugreport      open the window (also in the Interface menu as "Report a Bug")
--   /bugs or  /tickets        open directly to the My Tickets tab
--
-- On Send the addon builds one flat JSON document matching bugrelay's client fields:
--   {"addon":"NexusBugReport","version":"0.8.6","description":..., fps, latency_ms, resolution, ui_scale, language, lua_errors}
-- and sends it through chat, which is what the server reads (crates/worldd/src/bugreport.rs):
--   !bugp <key> <i>/<n> <chunk>      the JSON, in lines of at most 440 characters, one line every 100 ms
--   !bug [-notarget] #<key>          triggers filing with the reassembled description and telemetry; "-notarget"
--                                    (when "Include my target" is unchecked) leaves the selected target out
-- Ticket inbox protocol (v0.8.4+):
--   !bugi hello                      marks this session as v0.8.4+ addon-capable for [NA-BUGI] frames
--   !bugi list / !bugi show <num>    fetches recent tickets / thread detail via chunked [NA-BUGI] system frames
--   !bugi reply <num> #<key>         posts a follow-up reply (up to 800 chars) reassembling via !bugp
--   !bugi poll                       checks unread team replies
-- The server swallows these lines (they are never shown as chat), and ChatLog is hooked idempotently so
-- [NA-BUGI] protocol lines never appear in visible chat windows.

require "Window"
require "Apollo"
require "GameLib"
require "ChatSystemLib"

local NexusBugReport = {}

local kAddonVersion  = "0.8.6"
local kMaxChars      = 2000   -- new report description limit
local kReplyMaxChars = 800    -- follow-up comment limit
local kMinChars      = 10     -- the server refuses shorter reports
local kLineMax       = 440    -- whole chat line, including the "/s " the client needs
local kMaxChunks     = 64     -- the server's limit
local kSendInterval  = 0.1    -- seconds between chat lines
local kErrorKeep     = 5
local kMaxRecentCompleted = 5
local kReplyWindow   = 20     -- seconds the window listens for the server's answer after the last line
local kBugiPrefix    = "[NA-BUGI] "
local kHelloMaxAttempts = 10
local kHelloRetrySec = 2.0

local ktCategories = {
	quest    = "Quest",
	combat   = "Combat",
	instance = "Instance",
	ui       = "UI",
	other    = "Other",
}

local ktCategoryPrefixes = {
	quest    = "Quest: ",
	combat   = "Combat: ",
	instance = "Instance: ",
	ui       = "UI issue: ",
}

local ktStatusLabels = {
	["new"]       = "New",
	["posted"]    = "Outstanding",
	["looking"]   = "In progress",
	["fixed"]     = "Fixed",
	["resolved"]  = "Resolved",
	["duplicate"] = "Duplicate",
	["rejected"]  = "Won't fix",
}

local ktLanguages = {
	["Cancel"]    = "en",
	["Abbrechen"] = "de",
	["Annuler"]   = "fr",
}

-----------------------------------------------------------------------------------------------
-- Pure helpers (no client API): JSON encode/decode, UTF-8 chunking, and [NA-BUGI] reassembly
-----------------------------------------------------------------------------------------------

local ktEscapes = { ['"'] = '\\"', ['\\'] = '\\\\', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t' }

local function JsonString(s)
	s = tostring(s)
	s = s:gsub('[%c"\\~`]', function(c)
		local e = ktEscapes[c]
		if e then return e end
		return string.format("\\u%04x", string.byte(c))
	end)
	return '"' .. s .. '"'
end

local function JsonNumber(n)
	if n ~= n or n == math.huge or n == -math.huge then return "null" end
	if n == math.floor(n) and math.abs(n) < 1e15 then return string.format("%d", n) end
	return string.format("%.3f", n)
end

local function IsArray(t)
	local n = 0
	for _ in pairs(t) do n = n + 1 end
	return n > 0 and t[1] ~= nil and #t == n
end

local function JsonEncode(v)
	local tv = type(v)
	if tv == "string" then return JsonString(v) end
	if tv == "number" then return JsonNumber(v) end
	if tv == "boolean" then return v and "true" or "false" end
	if tv ~= "table" then return "null" end
	local out = {}
	if IsArray(v) then
		for i = 1, #v do out[#out + 1] = JsonEncode(v[i]) end
		return "[" .. table.concat(out, ",") .. "]"
	end
	local keys = {}
	for k in pairs(v) do keys[#keys + 1] = tostring(k) end
	table.sort(keys)
	for _, k in ipairs(keys) do
		local val = v[k]
		if val == nil then val = v[tonumber(k)] end
		out[#out + 1] = JsonString(k) .. ":" .. JsonEncode(val)
	end
	return "{" .. table.concat(out, ",") .. "}"
end

local function CodepointToUtf8(cp)
	if cp < 0x80 then
		return string.char(cp)
	elseif cp < 0x800 then
		return string.char(0xC0 + math.floor(cp / 64), 0x80 + (cp % 64))
	elseif cp < 0x10000 then
		return string.char(
			0xE0 + math.floor(cp / 4096),
			0x80 + (math.floor(cp / 64) % 64),
			0x80 + (cp % 64)
		)
	end
	return string.char(
		0xF0 + math.floor(cp / 262144),
		0x80 + (math.floor(cp / 4096) % 64),
		0x80 + (math.floor(cp / 64) % 64),
		0x80 + (cp % 64)
	)
end

local ktUnescape = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }

-- Pure Lua 5.1 JSON decoder (returns value, err).
local function JsonDecode(str)
	if type(str) ~= "string" then return nil, "expected string" end
	local pos = 1
	local len = #str

	local function skipWs()
		local _, j = str:find("^[ \t\r\n]+", pos)
		if j then pos = j + 1 end
	end

	local parseValue

	local function parseString()
		pos = pos + 1 -- skip opening quote
		local out = {}
		while pos <= len do
			local c = str:sub(pos, pos)
			if c == '"' then
				pos = pos + 1
				return table.concat(out)
			elseif c == '\\' then
				local esc = str:sub(pos + 1, pos + 1)
				if esc == "" then return nil, "unterminated escape" end
				if esc == "u" then
					local hex = str:sub(pos + 2, pos + 5)
					if not hex:match("^%x%x%x%x$") then return nil, "bad unicode escape" end
					local cp = tonumber(hex, 16)
					pos = pos + 6
					if cp >= 0xD800 and cp <= 0xDBFF and str:sub(pos, pos + 1) == "\\u" then
						local hex2 = str:sub(pos + 2, pos + 5)
						local cp2 = hex2:match("^%x%x%x%x$") and tonumber(hex2, 16) or nil
						if cp2 and cp2 >= 0xDC00 and cp2 <= 0xDFFF then
							cp = 0x10000 + (cp - 0xD800) * 1024 + (cp2 - 0xDC00)
							pos = pos + 6
						end
					end
					out[#out + 1] = CodepointToUtf8(cp)
				else
					local rep = ktUnescape[esc]
					if not rep then return nil, "invalid escape: " .. esc end
					out[#out + 1] = rep
					pos = pos + 2
				end
			else
				local nxt = str:find('["\\]', pos)
				if not nxt then return nil, "unterminated string" end
				out[#out + 1] = str:sub(pos, nxt - 1)
				pos = nxt
			end
		end
		return nil, "unterminated string"
	end

	local function parseNumber()
		local s, e = str:find("^-?%d+%.?%d*[eE]?[+-]?%d*", pos)
		if not s then return nil, "invalid number" end
		local n = tonumber(str:sub(s, e))
		if n == nil then return nil, "bad number" end
		pos = e + 1
		return n
	end

	local function parseArray()
		pos = pos + 1
		local arr = {}
		skipWs()
		if str:sub(pos, pos) == "]" then
			pos = pos + 1
			return arr
		end
		while pos <= len do
			local val, err = parseValue()
			if err then return nil, err end
			arr[#arr + 1] = val
			skipWs()
			local ch = str:sub(pos, pos)
			if ch == "]" then
				pos = pos + 1
				return arr
			elseif ch == "," then
				pos = pos + 1
			else
				return nil, "expected , or ] in array"
			end
		end
		return nil, "unterminated array"
	end

	local function parseObject()
		pos = pos + 1
		local obj = {}
		skipWs()
		if str:sub(pos, pos) == "}" then
			pos = pos + 1
			return obj
		end
		while pos <= len do
			skipWs()
			if str:sub(pos, pos) ~= '"' then return nil, "expected object key" end
			local k, err = parseString()
			if err then return nil, err end
			skipWs()
			if str:sub(pos, pos) ~= ":" then return nil, "expected :" end
			pos = pos + 1
			local v, verr = parseValue()
			if verr then return nil, verr end
			obj[k] = v
			skipWs()
			local ch = str:sub(pos, pos)
			if ch == "}" then
				pos = pos + 1
				return obj
			elseif ch == "," then
				pos = pos + 1
			else
				return nil, "expected , or } in object"
			end
		end
		return nil, "unterminated object"
	end

	parseValue = function()
		skipWs()
		if pos > len then return nil, "unexpected end" end
		local ch = str:sub(pos, pos)
		if ch == '"' then return parseString() end
		if ch == "{" then return parseObject() end
		if ch == "[" then return parseArray() end
		if str:sub(pos, pos + 3) == "true" then pos = pos + 4 return true end
		if str:sub(pos, pos + 4) == "false" then pos = pos + 5 return false end
		if str:sub(pos, pos + 3) == "null" then pos = pos + 4 return nil end
		if ch == "-" or (ch >= "0" and ch <= "9") then return parseNumber() end
		return nil, "unexpected token at " .. pos
	end

	local val, err = parseValue()
	if err then return nil, err end
	skipWs()
	if pos <= len then return nil, "trailing characters" end
	return val, nil
end

-- Splits a string into pieces of at most nMax bytes: never inside a UTF-8 character, and never leaving a space at the
-- end or start of a piece (chat trims them; the server joins the pieces as they come).
local function SplitChunks(s, nMax)
	local tChunks = {}
	local nPos, nLen = 1, #s
	while nPos <= nLen do
		local nEnd = math.min(nPos + nMax - 1, nLen)
		if nEnd < nLen then
			-- keep both UTF-8 codepoint boundaries and non-space ends in one pass
			while nEnd > nPos and ((s:byte(nEnd + 1) >= 0x80 and s:byte(nEnd + 1) < 0xC0)
				or s:byte(nEnd) == 32 or s:byte(nEnd + 1) == 32) do
				nEnd = nEnd - 1
			end
			if nEnd < nPos then nEnd = nPos end
		end
		tChunks[#tChunks + 1] = s:sub(nPos, nEnd)
		nPos = nEnd + 1
	end
	return tChunks
end

local function IsBugiChatLine(strLine)
	return type(strLine) == "string" and strLine:sub(1, #kBugiPrefix) == kBugiPrefix
end

local function ParseBugiLine(strLine)
	if not IsBugiChatLine(strLine) then return nil end
	local strRest = strLine:sub(#kBugiPrefix + 1)
	local strKey, strIdx, strTotal, strChunk = strRest:match("^(%S+)%s+(%d+)/(%d+)%s(.*)$")
	if not strKey then return nil end
	local nIdx = tonumber(strIdx)
	local nTotal = tonumber(strTotal)
	if not nIdx or not nTotal or nIdx < 1 or nTotal < 1 or nIdx > nTotal or nTotal > 128 then
		return nil
	end
	return { key = strKey, index = nIdx, total = nTotal, chunk = strChunk }
end

local function NewBugiAssembler()
	return {}
end

-- Feed one [NA-BUGI] line into assembler state; returns (key, decodedTableOrText, err) once complete, else nil.
local function ReassembleBugiLine(tState, strLine)
	local tPart = ParseBugiLine(strLine)
	if not tPart then return nil end
	local cur = tState[tPart.key]
	if not cur or cur.total ~= tPart.total or (tPart.index == 1 and cur.parts[1] ~= nil) then
		cur = { total = tPart.total, parts = {}, count = 0 }
		tState[tPart.key] = cur
	end
	if cur.parts[tPart.index] == nil then
		cur.count = cur.count + 1
	end
	cur.parts[tPart.index] = tPart.chunk
	if cur.count >= cur.total then
		local tOrdered = {}
		for i = 1, cur.total do
			if cur.parts[i] == nil then return nil end
			tOrdered[i] = cur.parts[i]
		end
		tState[tPart.key] = nil
		local strPayload = table.concat(tOrdered)
		local vDecoded, strErr = JsonDecode(strPayload)
		return tPart.key, vDecoded, strErr, strPayload
	end
	return nil
end

local function ExtractChatText(tMessage)
	if type(tMessage) ~= "table" then return "" end
	local tParts = {}
	for _, tSeg in ipairs(tMessage.arMessageSegments or {}) do
		tParts[#tParts + 1] = tSeg.strText or ""
	end
	return table.concat(tParts)
end

local function ShouldSuppressChatMessage(channel, tMessage)
	local nType = channel and channel.GetType and channel:GetType() or nil
	if ChatSystemLib and ChatSystemLib.ChatChannel_System and nType ~= nil and nType ~= ChatSystemLib.ChatChannel_System then
		return false
	end
	return IsBugiChatLine(ExtractChatText(tMessage))
end

local function FormatStatusLabel(strCode)
	return ktStatusLabels[strCode] or tostring(strCode or "")
end

local function FormatTimestamp(nEpoch)
	if type(nEpoch) ~= "number" or nEpoch <= 0 then return "" end
	local ok, str = pcall(os.date, "%Y-%m-%d %H:%M", nEpoch)
	return ok and str or ""
end

local function TrimText(s)
	return tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

local function Utf8Len(s)
	local _, n = tostring(s or ""):gsub("[^\128-\191]", "")
	return n
end

local function EstimateWrappedHeight(strText, nCharsPerLine, nLineHeight, nMinHeight)
	local s = tostring(strText or "")
	if s == "" then return nMinHeight or 0 end
	local nTotalLines = 0
	local nPos = 1
	while true do
		local nNl = s:find("\n", nPos, true)
		local strSeg = nNl and s:sub(nPos, nNl - 1) or s:sub(nPos)
		local nChars = Utf8Len(strSeg)
		nTotalLines = nTotalLines + math.max(1, math.ceil(nChars / nCharsPerLine))
		if not nNl then break end
		nPos = nNl + 1
	end
	return math.max(nMinHeight or nLineHeight, nTotalLines * nLineHeight + 8)
end

-- Exposed for tests run outside the client.
NexusBugReport.JsonEncode = JsonEncode
NexusBugReport.JsonDecode = JsonDecode
NexusBugReport.SplitChunks = SplitChunks
NexusBugReport.IsBugiChatLine = IsBugiChatLine
NexusBugReport.ParseBugiLine = ParseBugiLine
NexusBugReport.NewBugiAssembler = NewBugiAssembler
NexusBugReport.ReassembleBugiLine = ReassembleBugiLine
NexusBugReport.ShouldSuppressChatMessage = ShouldSuppressChatMessage
NexusBugReport.FormatStatusLabel = FormatStatusLabel
NexusBugReport.EstimateWrappedHeight = EstimateWrappedHeight

-----------------------------------------------------------------------------------------------
-- Addon
-----------------------------------------------------------------------------------------------

function NexusBugReport:new(o)
	o = o or {}
	setmetatable(o, self)
	self.__index = self
	return o
end

function NexusBugReport:Init()
	Apollo.RegisterAddon(self)
end

function NexusBugReport:OnLoad()
	self.tErrors = {}
	self.strCategory = "other"
	self.tSelectedQuest = nil
	self.tRecentCompleted = self.tRecentCompleted or {}
	self.tQueue = nil
	self.strQueueMode = nil
	self.fReplyUntil = 0
	self.fReplyAckUntil = 0
	self.strActiveTab = "new"
	self.tBugiState = NewBugiAssembler()
	self.tTickets = {}
	self.nSelectedTicketId = nil
	self.tCurrentDetail = nil
	self.nUnreadCount = 0
	self.nLastToastMaxId = 0
	self.nToastReportId = nil
	self.bHelloAcked = false
	self.nHelloAttempts = 0
	self.tTicketRowForms = {}
	self.tCommentForms = {}
	self.tQuestRowForms = {}

	Apollo.RegisterEventHandler("ChatMessage", "OnChatMessage", self)
	Apollo.RegisterEventHandler("LuaError", "OnLuaError", self)
	Apollo.RegisterEventHandler("ChangeWorld", "OnWorldEntered", self)
	Apollo.RegisterEventHandler("CharacterCreated", "OnWorldEntered", self)
	Apollo.RegisterEventHandler("QuestStateChanged", "OnQuestStateChanged", self)

	self.xmlDoc = XmlDoc.CreateFromFile("NexusBugReport.xml")
	self.xmlDoc:RegisterCallback("OnDocumentReady", self)
end

function NexusBugReport:OnSave(eLevel)
	if not GameLib or not GameLib.CodeEnumAddonSaveLevel or eLevel ~= GameLib.CodeEnumAddonSaveLevel.Character then
		return nil
	end
	local tOut = {}
	for i, q in ipairs(self.tRecentCompleted or {}) do
		if i > kMaxRecentCompleted then break end
		if type(q) == "table" and type(q.id) == "number" and q.id > 0 then
			local strTitle = TrimText(q.title or "")
			if strTitle == "" then strTitle = "Quest #" .. tostring(q.id) end
			tOut[#tOut + 1] = { id = q.id, title = strTitle }
		end
	end
	return { tRecentCompleted = tOut }
end

function NexusBugReport:OnRestore(eLevel, tSavedData)
	if not GameLib or not GameLib.CodeEnumAddonSaveLevel or eLevel ~= GameLib.CodeEnumAddonSaveLevel.Character then
		return
	end
	if type(tSavedData) ~= "table" or type(tSavedData.tRecentCompleted) ~= "table" then
		return
	end
	local tRestored = {}
	local tSeen = {}
	for _, q in ipairs(tSavedData.tRecentCompleted) do
		if #tRestored >= kMaxRecentCompleted then break end
		if type(q) == "table" and type(q.id) == "number" and q.id > 0 and not tSeen[q.id] then
			tSeen[q.id] = true
			local strTitle = TrimText(q.title or "")
			if strTitle == "" then strTitle = "Quest #" .. tostring(q.id) end
			tRestored[#tRestored + 1] = { id = q.id, title = strTitle }
		end
	end
	self.tRecentCompleted = tRestored
end

function NexusBugReport:OnDocumentReady()
	if self.xmlDoc == nil then return end

	self.wndMain = Apollo.LoadForm(self.xmlDoc, "NexusBugReportForm", nil, self)
	self.wndMain:Show(false, true)
	self.wndHeader = self.wndMain:FindChild("Header")
	self.wndTabNew = self.wndMain:FindChild("TabNewReport")
	self.wndTabTickets = self.wndMain:FindChild("TabMyTickets")
	self.wndUnreadBadge = self.wndMain:FindChild("UnreadBadge")
	self.wndNewPanel = self.wndMain:FindChild("NewReportPanel")
	self.wndTicketsPanel = self.wndMain:FindChild("MyTicketsPanel")

	-- New Report controls
	self.wndDescriptionLabel = self.wndMain:FindChild("DescriptionLabel")
	self.wndDescription = self.wndMain:FindChild("Description")
	self.wndCounter = self.wndMain:FindChild("Counter")
	self.wndStatus = self.wndMain:FindChild("Status")
	self.wndSend = self.wndMain:FindChild("SendBtn")
	self.wndTargetInfo = self.wndMain:FindChild("TargetInfo")
	self.wndIncludeTarget = self.wndMain:FindChild("IncludeTarget")
	self.wndIncludeTarget:SetCheck(true)
	self.wndCategoryBtn = self.wndMain:FindChild("CategoryBtn")
	self.wndCategoryList = self.wndMain:FindChild("CategoryList")
	self.wndQuestPickerRow = self.wndMain:FindChild("QuestPickerRow")
	self.wndQuestBtn = self.wndMain:FindChild("QuestBtn")
	self.wndQuestList = self.wndMain:FindChild("QuestList")
	self.wndDescription:SetMaxTextLength(kMaxChars)
	if self.wndCategoryBtn then
		self.wndCategoryBtn:SetText(ktCategories[self.strCategory] or "Other")
	end
	self:UpdateCategoryLayout()

	-- My Tickets controls
	self.wndTicketsStatus = self.wndMain:FindChild("TicketsStatus")
	self.wndTicketsList = self.wndMain:FindChild("TicketsList")
	self.wndTicketsEmpty = self.wndMain:FindChild("TicketsEmptyLabel")
	self.wndTicketDetail = self.wndMain:FindChild("TicketDetailPanel")
	self.wndDetailHeader = self.wndMain:FindChild("DetailHeader")
	self.wndDetailScroll = self.wndMain:FindChild("DetailScroll")
	self.wndDetailDescription = self.wndMain:FindChild("DetailDescription")
	self.wndDetailResolution = self.wndMain:FindChild("DetailResolution")
	self.wndDetailComments = self.wndMain:FindChild("DetailComments")
	self.wndReplySection = self.wndMain:FindChild("ReplySection")
	self.wndReplyBox = self.wndMain:FindChild("ReplyBox")
	self.wndReplyCounter = self.wndMain:FindChild("ReplyCounter")
	self.wndReplyStatus = self.wndMain:FindChild("ReplyStatus")
	self.wndSendReplyBtn = self.wndMain:FindChild("SendReplyBtn")
	self.wndReplyClosedNotice = self.wndMain:FindChild("ReplyClosedNotice")
	if self.wndReplyBox then self.wndReplyBox:SetMaxTextLength(kReplyMaxChars) end

	-- Floating HUD notification toast
	self.wndToast = Apollo.LoadForm(self.xmlDoc, "NexusBugNotifyToast", nil, self)
	if self.wndToast then
		self.wndToast:Show(false, true)
		self.wndToastText = self.wndToast:FindChild("ToastText")
	end

	Apollo.RegisterSlashCommand("bug", "OnSlash", self)
	Apollo.RegisterSlashCommand("bugreport", "OnSlash", self)
	Apollo.RegisterSlashCommand("bugs", "OnSlashTickets", self)
	Apollo.RegisterSlashCommand("tickets", "OnSlashTickets", self)
	Apollo.RegisterEventHandler("NexusBugReport_Toggle", "OnSlash", self)
	Apollo.RegisterEventHandler("TargetUnitChanged", "OnTargetChanged", self)
	Apollo.RegisterEventHandler("InterfaceMenuListHasLoaded", "OnInterfaceMenuListHasLoaded", self)
	self:OnInterfaceMenuListHasLoaded()
	self:EnsureChatLogHook()
	self:ScheduleHello()
end

function NexusBugReport:OnInterfaceMenuListHasLoaded()
	Event_FireGenericEvent("InterfaceMenuList_NewAddOn", "Report a Bug",
		{ "NexusBugReport_Toggle", "", "Icon_Windows32_UI_CRB_InterfaceMenu_SupportTicket" })
end

function NexusBugReport:EnsureChatLogHook()
	pcall(function()
		local chatLog = Apollo.GetAddon("ChatLog")
		if chatLog and type(chatLog.OnChatMessage) == "function" and not chatLog.__naBugiHooked then
			local fnOrig = chatLog.OnChatMessage
			chatLog.__naBugiHooked = true
			chatLog.OnChatMessage = function(selfLog, channel, tMessage, ...)
				local okSuppress, bDrop = pcall(ShouldSuppressChatMessage, channel, tMessage)
				if okSuppress and bDrop then
					return
				end
				return fnOrig(selfLog, channel, tMessage, ...)
			end
		end
	end)
end

function NexusBugReport:ScheduleHello()
	if self.bHelloAcked then return end
	if self.timerHello then self.timerHello:Stop() self.timerHello = nil end
	self.timerHello = ApolloTimer.Create(0.8, false, "TrySendHello", self)
end

function NexusBugReport:OnWorldEntered()
	self:EnsureChatLogHook()
	self.bHelloAcked = false
	self.nHelloAttempts = 0
	self:ScheduleHello()
end

function NexusBugReport:TrySendHello()
	if self.bHelloAcked then return end
	local ok, unitPlayer = pcall(GameLib.GetPlayerUnit)
	if ok and unitPlayer ~= nil then
		if self.nHelloAttempts >= kHelloMaxAttempts then
			self.timerHello = nil
			return
		end
		self.nHelloAttempts = self.nHelloAttempts + 1
		pcall(ChatSystemLib.Command, "/s !bugi hello")
		if self.nHelloAttempts < kHelloMaxAttempts and not self.bHelloAcked then
			if self.timerHello then self.timerHello:Stop() end
			self.timerHello = ApolloTimer.Create(kHelloRetrySec, false, "TrySendHello", self)
		else
			self.timerHello = nil
		end
	else
		if self.timerHello then self.timerHello:Stop() end
		self.timerHello = ApolloTimer.Create(1.5, false, "TrySendHello", self)
	end
end

-----------------------------------------------------------------------------------------------
-- Recording what a report may carry
-----------------------------------------------------------------------------------------------

local function Truncate(s, n)
	s = tostring(s or "")
	if Apollo.StringLength(s) > n then s = Apollo.StringSub(s, 1, n) end
	return s
end

function NexusBugReport:OnChatMessage(channel, tMessage)
	pcall(function()
		if channel:GetType() ~= ChatSystemLib.ChatChannel_System then return end
		local strLine = ExtractChatText(tMessage)

		if IsBugiChatLine(strLine) then
			self:EnsureChatLogHook()
			local strKey, vData = ReassembleBugiLine(self.tBugiState, strLine)
			if strKey ~= nil then
				self:HandleBugiPayload(strKey, vData)
			end
			return
		end

		if strLine:find("You have ") and strLine:find("unread repl") and strLine:find("bug report") then
			local strNum = strLine:match("#(%d+)")
			local nNum = strNum and tonumber(strNum) or nil
			if self.nUnreadCount <= 0 and self.wndToast and not self.wndToast:IsShown() then
				self:ShowNotifyToast(1, nNum)
			end
			return
		end

		if self.fReplyUntil <= 0 then return end
		if strLine:find("ug report") or strLine:find("Bug report") then
			local bReceived = strLine:find("received") ~= nil
			local strShown = bReceived and (strLine .. " Add screenshots at nexusascension.com/account") or strLine
			self:ShowStatus(strShown, bReceived)
			if bReceived then self.wndDescription:SetText("") self:UpdateCounter() end
			self.fReplyUntil = 0
		end
	end)
end

function NexusBugReport:HandleBugiPayload(strKey, vData)
	if type(vData) ~= "table" then return end
	if not self.bHelloAcked then
		self.bHelloAcked = true
		if self.timerHello then self.timerHello:Stop() self.timerHello = nil end
	end
	if strKey == "list" then
		if vData.ok then
			self.tTickets = vData.tickets or {}
			self:UpdateUnreadFromTickets()
			self:RenderTicketList()
			self:ShowTicketsStatus("", true)
		else
			self:ShowTicketsStatus("Could not load tickets right now. Please try again.", false)
		end
	elseif strKey == "detail" then
		if vData.ok then
			self.tCurrentDetail = vData
			self:MarkTicketReadLocally(vData.id)
			self:RenderTicketDetail(vData)
			self:ShowTicketsStatus("", true)
		else
			self:ShowTicketsStatus("Ticket #" .. tostring(vData.id or "?") .. " could not be loaded.", false)
		end
	elseif strKey == "reply" then
		self.fReplyAckUntil = 0
		if self.timerReply then self.timerReply:Stop() self.timerReply = nil end
		if vData.ok then
			if self.wndReplyBox then self.wndReplyBox:SetText("") self:UpdateReplyCounter() end
			self:ShowReplyStatus("Reply posted!", true)
			if self.nSelectedTicketId then
				self:FetchTicketDetail(self.nSelectedTicketId)
			end
		else
			self:ShowReplyStatus(vData.msg or "Could not send reply.", false)
		end
		if self.wndSendReplyBtn then self.wndSendReplyBtn:Enable(true) end
	elseif strKey == "notify" or strKey == "unread" then
		local nUnread = tonumber(vData.unread) or 0
		local nMaxId = tonumber(vData.max_id) or 0
		local tReports = type(vData.reports) == "table" and vData.reports or {}
		self:SetUnreadBadge(nUnread)
		if strKey == "notify" and nUnread > 0 and nMaxId > self.nLastToastMaxId then
			self.nLastToastMaxId = nMaxId
			self:ShowNotifyToast(nUnread, tonumber(tReports[1]))
		end
	end
end

function NexusBugReport:SetUnreadBadge(nCount)
	nCount = tonumber(nCount) or 0
	self.nUnreadCount = nCount
	if self.wndUnreadBadge then
		if nCount > 0 then
			self.wndUnreadBadge:SetText(tostring(nCount))
			self.wndUnreadBadge:Show(true)
		else
			self.wndUnreadBadge:SetText("")
			self.wndUnreadBadge:Show(false)
		end
	end
	if self.wndTabTickets then
		if nCount > 0 then
			self.wndTabTickets:SetText("My Tickets (" .. tostring(nCount) .. ")")
		else
			self.wndTabTickets:SetText("My Tickets")
		end
	end
end

function NexusBugReport:UpdateUnreadFromTickets()
	local nUnread = 0
	for _, t in ipairs(self.tTickets or {}) do
		if (tonumber(t.unread) or 0) > 0 then
			nUnread = nUnread + 1
		end
	end
	self:SetUnreadBadge(nUnread)
end

function NexusBugReport:MarkTicketReadLocally(nId)
	local bChanged = false
	for _, t in ipairs(self.tTickets or {}) do
		if t.id == nId and (tonumber(t.unread) or 0) > 0 then
			t.unread = 0
			bChanged = true
		end
	end
	if bChanged then
		self:UpdateUnreadFromTickets()
		self:RenderTicketList()
	end
	if self.nUnreadCount == 0 and self.wndToast and self.wndToast:IsShown() then
		self.wndToast:Show(false)
	end
end

function NexusBugReport:ShowNotifyToast(nUnread, nReportId)
	self.nToastReportId = nReportId
	if not self.wndToast then return end
	local strMsg
	if nReportId then
		if nUnread > 1 then
			strMsg = string.format("You have %d unread replies (latest: #%d). Click to open.", nUnread, nReportId)
		else
			strMsg = string.format("You have a new reply on bug report #%d. Click to view.", nReportId)
		end
	else
		strMsg = string.format("You have %d unread ticket reply(s). Click to view.", nUnread)
	end
	if self.wndToastText then self.wndToastText:SetText(strMsg) end
	self.wndToast:Show(true)
end

function NexusBugReport:OnToastClick()
	if self.wndToast then self.wndToast:Show(false) end
	self:OpenWindow("tickets")
	if self.nToastReportId then
		self.nSelectedTicketId = self.nToastReportId
		self:FetchTicketDetail(self.nToastReportId)
	end
end

function NexusBugReport:OnToastDismiss()
	if self.wndToast then self.wndToast:Show(false) end
end

function NexusBugReport:OnLuaError(tAddon, strError)
	pcall(function()
		local strAddon = (tAddon and tAddon.strName and tAddon.strName ~= "") and tAddon.strName or "?"
		table.insert(self.tErrors, Truncate(strAddon .. ": " .. tostring(strError or ""), 280))
		if #self.tErrors > kErrorKeep then table.remove(self.tErrors, 1) end
	end)
end

-- Flat client telemetry matching bugrelay's rendered fields (crates/bugrelay/src/issue.rs).
function NexusBugReport:GatherClient()
	local t = { addon = "NexusBugReport", version = kAddonVersion }
	local function try(key, fn)
		local ok, v = pcall(fn)
		if ok and v ~= nil then t[key] = v end
	end

	try("fps", function() return math.floor(GameLib.GetFrameRate() * 10 + 0.5) / 10 end)
	try("latency_ms", function() return GameLib.GetLatency() end)
	try("resolution", function()
		local d = Apollo.GetDisplaySize()
		if not d then return nil end
		local w = d.nRawWidth or d.nWidth
		local h = d.nRawHeight or d.nHeight
		if type(w) == "number" and type(h) == "number" and w > 0 and h > 0 then
			return string.format("%dx%d", math.floor(w + 0.5), math.floor(h + 0.5))
		end
		return nil
	end)
	try("ui_scale", function()
		local d = Apollo.GetDisplaySize()
		if d and type(d.fScale) == "number" then return math.floor(d.fScale * 100 + 0.5) / 100 end
		return nil
	end)
	try("language", function()
		local s = Apollo.GetString("CRB_Cancel")
		if not s or s == "" then return nil end
		return ktLanguages[s] or Truncate(s, 12)
	end)
	if #self.tErrors > 0 then
		local tCopy = {}
		for i = 1, #self.tErrors do tCopy[i] = self.tErrors[i] end
		t.lua_errors = tCopy
	end
	return t
end

function NexusBugReport:TargetText()
	local ok, strText = pcall(function()
		local unitPlayer = GameLib.GetPlayerUnit()
		local u = unitPlayer and unitPlayer:GetTarget()
		if not u then return "No target: target the NPC first if the bug is about one." end
		if u:GetType() == "Player" then return "Target: another player" end
		local strName = u:GetName() or "?"
		local nId
		if u.GetCreatureId then nId = u:GetCreatureId() end
		if nId then return "Target: " .. strName .. " (NPC " .. nId .. ")" end
		return "Target: " .. strName .. " (NPC id not shown by this client; the server reports it)"
	end)
	return ok and strText or "Target: unknown"
end

function NexusBugReport:IncludeTarget()
	return self.wndIncludeTarget == nil or self.wndIncludeTarget:IsChecked()
end

function NexusBugReport:RefreshTarget()
	if self.wndTargetInfo then self.wndTargetInfo:SetText(self:TargetText()) end
end

function NexusBugReport:OnTargetChanged()
	if self.wndMain and self.wndMain:IsShown() then self:RefreshTarget() end
end

function NexusBugReport:GatherActiveQuests()
	local tOut = {}
	pcall(function()
		if not QuestLib then return end
		local tEpisodes = nil
		if QuestLib.GetAllEpisodes then
			local okEp, vEp = pcall(QuestLib.GetAllEpisodes, true, true)
			if okEp and type(vEp) == "table" then tEpisodes = vEp end
		end
		if (not tEpisodes or #tEpisodes == 0) and QuestLib.GetTrackedEpisodes then
			local okTr, vTr = pcall(QuestLib.GetTrackedEpisodes)
			if okTr and type(vTr) == "table" then tEpisodes = vTr end
		end
		if type(tEpisodes) ~= "table" then return end

		local tSeen = {}
		for _, ep in ipairs(tEpisodes) do
			if ep ~= nil then
				local tQuests = nil
				if ep.GetAllQuests then
					local okQ, vQ = pcall(ep.GetAllQuests, ep)
					if okQ and type(vQ) == "table" then tQuests = vQ end
				end
				if (not tQuests or #tQuests == 0) and ep.GetTrackedQuests then
					local okTQ, vTQ = pcall(ep.GetTrackedQuests, ep)
					if okTQ and type(vTQ) == "table" then tQuests = vTQ end
				end
				if type(tQuests) == "table" then
					for _, q in ipairs(tQuests) do
						pcall(function()
							if q == nil then return end
							local nState = q.GetState and q:GetState() or nil
							if nState ~= 1 and nState ~= 2 and nState ~= 4 then return end
							local bHide = q.ShouldHideFromQuestLog and q:ShouldHideFromQuestLog() or false
							if bHide then return end
							local nId = q.GetId and q:GetId() or nil
							if type(nId) ~= "number" or nId <= 0 or tSeen[nId] then return end
							local strTitle = TrimText(q.GetTitle and q:GetTitle() or "")
							if strTitle == "" then strTitle = "Quest #" .. tostring(nId) end
							tSeen[nId] = true
							tOut[#tOut + 1] = { id = nId, title = strTitle, state = nState }
						end)
					end
				end
			end
		end

		table.sort(tOut, function(a, b)
			local ta = string.lower(a.title or "")
			local tb = string.lower(b.title or "")
			if ta ~= tb then return ta < tb end
			return (a.id or 0) < (b.id or 0)
		end)
	end)
	return tOut
end

function NexusBugReport:OnQuestStateChanged(vQuest, eState)
	pcall(function()
		local q = nil
		local nId = nil
		if type(vQuest) == "number" then
			nId = vQuest
			if QuestLib and QuestLib.GetQuest then
				local okQ, objQ = pcall(QuestLib.GetQuest, vQuest)
				if okQ then q = objQ end
			end
		elseif vQuest ~= nil then
			q = vQuest
			if q.GetId then
				nId = q:GetId()
			end
		end
		if type(nId) ~= "number" or nId <= 0 then return end

		local nCompletedState = (Quest and Quest.QuestState_Completed) or 3
		local qState = q ~= nil and q.GetState and q:GetState() or nil
		local bCompleted = (eState == 3)
			or (eState == nCompletedState)
			or (qState == 3)
			or (qState == nCompletedState)
		if not bCompleted then return end

		if q ~= nil and q.ShouldHideFromQuestLog and q:ShouldHideFromQuestLog() then
			return
		end

		local strTitle = TrimText(q ~= nil and q.GetTitle and q:GetTitle() or "")
		if strTitle == "" then strTitle = "Quest #" .. tostring(nId) end

		self.tRecentCompleted = self.tRecentCompleted or {}
		for i = #self.tRecentCompleted, 1, -1 do
			if self.tRecentCompleted[i] and self.tRecentCompleted[i].id == nId then
				table.remove(self.tRecentCompleted, i)
			end
		end
		table.insert(self.tRecentCompleted, 1, { id = nId, title = strTitle })
		while #self.tRecentCompleted > kMaxRecentCompleted do
			table.remove(self.tRecentCompleted)
		end
	end)
end

function NexusBugReport:GatherRecentCompletedQuests(tActiveIds)
	local tOut = {}
	local tSkip = tActiveIds or {}
	local tSeen = {}

	for _, q in ipairs(self.tRecentCompleted or {}) do
		if #tOut >= kMaxRecentCompleted then break end
		if type(q) == "table" and type(q.id) == "number" and q.id > 0 and not tSkip[q.id] and not tSeen[q.id] then
			tSeen[q.id] = true
			local strTitle = TrimText(q.title or "")
			if strTitle == "" then strTitle = "Quest #" .. tostring(q.id) end
			tOut[#tOut + 1] = { id = q.id, title = strTitle, completed = true }
		end
	end

	if #tOut < kMaxRecentCompleted then
		pcall(function()
			if not QuestLib or not QuestLib.GetAllEpisodes then return end
			local okEp, tEpisodes = pcall(QuestLib.GetAllEpisodes, true, true)
			if not okEp or type(tEpisodes) ~= "table" then return end

			local nZoneId = nil
			if GameLib then
				if GameLib.GetCurrentZoneId then
					local okZ, vZ = pcall(GameLib.GetCurrentZoneId)
					if okZ and type(vZ) == "number" and vZ > 0 then nZoneId = vZ end
				end
				if not nZoneId and GameLib.GetCurrentZoneMap then
					local okM, tMap = pcall(GameLib.GetCurrentZoneMap)
					if okM and type(tMap) == "table" then
						local vMapId = tMap.id or tMap.nParentZoneId
						if type(vMapId) == "number" and vMapId > 0 then nZoneId = vMapId end
					end
				end
			end

			local tZoneEpisodes = {}
			local tOtherEpisodes = {}
			for _, ep in ipairs(tEpisodes) do
				if ep ~= nil then
					local bZoneMatch = false
					if nZoneId and ep.GetZoneId then
						local okEz, nEpZone = pcall(ep.GetZoneId, ep)
						if okEz and nEpZone == nZoneId then bZoneMatch = true end
					end
					if bZoneMatch then
						tZoneEpisodes[#tZoneEpisodes + 1] = ep
					else
						tOtherEpisodes[#tOtherEpisodes + 1] = ep
					end
				end
			end

			local nCompletedState = (Quest and Quest.QuestState_Completed) or 3
			local function collectFromEpisodes(tEpList)
				for idx = #tEpList, 1, -1 do
					if #tOut >= kMaxRecentCompleted then return end
					local ep = tEpList[idx]
					local tQuests = nil
					if ep.GetAllQuests then
						local okQ, vQ = pcall(ep.GetAllQuests, ep)
						if okQ and type(vQ) == "table" then tQuests = vQ end
					end
					if type(tQuests) == "table" then
						for qidx = #tQuests, 1, -1 do
							if #tOut >= kMaxRecentCompleted then return end
							local q = tQuests[qidx]
							pcall(function()
								if q == nil then return end
								local nState = q.GetState and q:GetState() or nil
								if nState ~= 3 and nState ~= nCompletedState then return end
								local bHide = q.ShouldHideFromQuestLog and q:ShouldHideFromQuestLog() or false
								if bHide then return end
								local nId = q.GetId and q:GetId() or nil
								if type(nId) ~= "number" or nId <= 0 or tSkip[nId] or tSeen[nId] then return end
								local strTitle = TrimText(q.GetTitle and q:GetTitle() or "")
								if strTitle == "" then strTitle = "Quest #" .. tostring(nId) end
								tSeen[nId] = true
								tOut[#tOut + 1] = { id = nId, title = strTitle, completed = true }
							end)
						end
					end
				end
			end

			collectFromEpisodes(tZoneEpisodes)
			if #tOut < kMaxRecentCompleted then
				collectFromEpisodes(tOtherEpisodes)
			end
		end)
	end

	return tOut
end

-----------------------------------------------------------------------------------------------
-- Window & Tabs
-----------------------------------------------------------------------------------------------

function NexusBugReport:OpenWindow(strTab)
	if self.wndMain == nil then return end
	self:EnsureChatLogHook()
	if not self.bHelloAcked then self:TrySendHello() end
	self.wndMain:Invoke()
	if strTab == "tickets" then
		self:SwitchTab("tickets")
	else
		self:SwitchTab("new")
		self:UpdateCategoryLayout()
		self.wndDescription:SetFocus()
		self:UpdateCounter()
		self:RefreshTarget()
		self:ShowStatus("", true)
	end
end

function NexusBugReport:OnSlash()
	if self.wndMain == nil then return end
	if self.wndMain:IsShown() then
		self:CloseWindow()
	else
		self:OpenWindow("new")
	end
end

function NexusBugReport:OnSlashTickets()
	if self.wndMain == nil then return end
	if self.wndMain:IsShown() and self.strActiveTab == "tickets" then
		self:CloseWindow()
	else
		self:OpenWindow("tickets")
	end
end

function NexusBugReport:SwitchTab(strTab)
	self.strActiveTab = strTab
	local bTickets = (strTab == "tickets")
	if self.wndCategoryList then self.wndCategoryList:Show(false) end
	if self.wndCategoryBtn then self.wndCategoryBtn:SetCheck(false) end
	if self.wndQuestList then self.wndQuestList:Show(false) end
	if self.wndQuestBtn then self.wndQuestBtn:SetCheck(false) end
	if self.wndTabNew then self.wndTabNew:SetCheck(not bTickets) end
	if self.wndTabTickets then self.wndTabTickets:SetCheck(bTickets) end
	if self.wndNewPanel then self.wndNewPanel:Show(not bTickets) end
	if self.wndTicketsPanel then self.wndTicketsPanel:Show(bTickets) end
	if self.wndHeader then
		self.wndHeader:SetText(bTickets and "My Bug Tickets" or "Report a Bug")
	end
	if bTickets then
		self:ShowTicketListPane()
		self:FetchTicketList()
	end
end

function NexusBugReport:OnTabNewReport()
	self:SwitchTab("new")
end

function NexusBugReport:OnTabMyTickets()
	self:SwitchTab("tickets")
end

function NexusBugReport:CloseWindow()
	if self.wndCategoryList then self.wndCategoryList:Show(false) end
	if self.wndCategoryBtn then self.wndCategoryBtn:SetCheck(false) end
	if self.wndQuestList then self.wndQuestList:Show(false) end
	if self.wndQuestBtn then self.wndQuestBtn:SetCheck(false) end
	if self.wndMain then self.wndMain:Show(false) end
end

function NexusBugReport:ShowStatus(strText, bGood)
	self.wndStatus:SetText(strText or "")
	self.wndStatus:SetTextColor(ApolloColor.new(bGood and "UI_TextHoloBodyHighlight" or "ffff6a6a"))
end

function NexusBugReport:ShowTicketsStatus(strText, bGood)
	if not self.wndTicketsStatus then return end
	self.wndTicketsStatus:SetText(strText or "")
	self.wndTicketsStatus:SetTextColor(ApolloColor.new(bGood and "UI_TextHoloBodyHighlight" or "ffff6a6a"))
end

function NexusBugReport:ShowReplyStatus(strText, bGood)
	if not self.wndReplyStatus then return end
	self.wndReplyStatus:SetText(strText or "")
	self.wndReplyStatus:SetTextColor(ApolloColor.new(bGood and "ff8ce99a" or "ffff6a6a"))
end

function NexusBugReport:UpdateCounter()
	local nLen = Apollo.StringLength(self.wndDescription:GetText() or "")
	self.wndCounter:SetText(nLen .. " / " .. kMaxChars)
	self.wndCounter:SetTextColor(ApolloColor.new(nLen >= kMaxChars and "ffff6a6a" or "UI_TextHoloBody"))
	return nLen
end

function NexusBugReport:UpdateReplyCounter()
	if not self.wndReplyBox or not self.wndReplyCounter then return 0 end
	local nLen = Apollo.StringLength(self.wndReplyBox:GetText() or "")
	self.wndReplyCounter:SetText(nLen .. " / " .. kReplyMaxChars)
	self.wndReplyCounter:SetTextColor(ApolloColor.new(nLen >= kReplyMaxChars and "ffff6a6a" or "UI_TextHoloBody"))
	return nLen
end

function NexusBugReport:OnDescriptionChanged()
	self:UpdateCounter()
end

function NexusBugReport:OnReplyChanged()
	self:UpdateReplyCounter()
end

function NexusBugReport:UpdateCategoryLayout()
	local bQuest = (self.strCategory == "quest")
	if self.wndQuestPickerRow then
		self.wndQuestPickerRow:Show(bQuest)
	end
	if not bQuest then
		self.tSelectedQuest = nil
		if self.wndQuestList then self.wndQuestList:Show(false) end
		if self.wndQuestBtn then
			self.wndQuestBtn:SetCheck(false)
			self.wndQuestBtn:SetText("(None / not listed)")
		end
	end
	if self.wndDescriptionLabel and self.wndDescriptionLabel.SetAnchorOffsets then
		if bQuest then
			self.wndDescriptionLabel:SetAnchorOffsets(45, 108, -45, 130)
		else
			self.wndDescriptionLabel:SetAnchorOffsets(45, 74, -45, 96)
		end
	end
	if self.wndDescription and self.wndDescription.SetAnchorOffsets then
		if bQuest then
			self.wndDescription:SetAnchorOffsets(45, 134, -45, -130)
		else
			self.wndDescription:SetAnchorOffsets(45, 100, -45, -130)
		end
	end
end

function NexusBugReport:OnCategoryOpen()
	if self.wndQuestList then self.wndQuestList:Show(false) end
	if self.wndQuestBtn then self.wndQuestBtn:SetCheck(false) end
	if self.wndCategoryList then
		self.wndCategoryList:Show(true)
		if self.wndCategoryList.ToFront then self.wndCategoryList:ToFront() end
	end
end

function NexusBugReport:OnCategoryClose()
	if self.wndCategoryList then self.wndCategoryList:Show(false) end
end

function NexusBugReport:OnCategoryPick(wndHandler)
	local strKey = (wndHandler:GetName() or ""):gsub("^Cat_", "")
	if ktCategories[strKey] then
		self.strCategory = strKey
		self.wndCategoryBtn:SetText(ktCategories[strKey])
	end
	self.wndCategoryBtn:SetCheck(false)
	self.wndCategoryList:Show(false)
	self:UpdateCategoryLayout()
end

function NexusBugReport:OnQuestOpen()
	if self.wndCategoryList then self.wndCategoryList:Show(false) end
	if self.wndCategoryBtn then self.wndCategoryBtn:SetCheck(false) end
	if not self.wndQuestList or not self.xmlDoc then return end

	for _, wndRow in ipairs(self.tQuestRowForms or {}) do
		wndRow:Destroy()
	end
	self.tQuestRowForms = {}

	local tItems = { { none = true, label = "(None / not listed)" } }
	local tActiveIds = {}
	for _, q in ipairs(self:GatherActiveQuests()) do
		tActiveIds[q.id] = true
		tItems[#tItems + 1] = {
			id = q.id,
			title = q.title,
			completed = false,
			label = string.format("%s (#%d)", q.title, q.id),
		}
	end
	for _, q in ipairs(self:GatherRecentCompletedQuests(tActiveIds)) do
		tItems[#tItems + 1] = {
			id = q.id,
			title = q.title,
			completed = true,
			label = string.format("[Completed] %s (#%d)", q.title, q.id),
		}
	end

	for idx, item in ipairs(tItems) do
		local wndRow = Apollo.LoadForm(self.xmlDoc, "QuestOptionForm", self.wndQuestList, self)
		local nTop = (idx - 1) * 26
		if wndRow.SetAnchorOffsets then
			wndRow:SetAnchorOffsets(0, nTop, -18, nTop + 26)
		end
		local btn = wndRow:FindChild("QuestOptionBtn")
		if btn then
			btn:SetText(item.label)
			if item.none then
				btn:SetData({ none = true })
			else
				btn:SetData({ id = item.id, title = item.title, completed = (item.completed == true) })
			end
		end
		self.tQuestRowForms[#self.tQuestRowForms + 1] = wndRow
	end

	if self.wndQuestList.ArrangeChildrenVert then
		self.wndQuestList:ArrangeChildrenVert()
	end
	if self.wndQuestList.RecalculateContentExtents then
		self.wndQuestList:RecalculateContentExtents()
	end
	self.wndQuestList:Show(true)
	if self.wndQuestList.ToFront then
		self.wndQuestList:ToFront()
	end
end

function NexusBugReport:OnQuestClose()
	if self.wndQuestList then self.wndQuestList:Show(false) end
end

function NexusBugReport:OnQuestPick(wndHandler)
	local tData = wndHandler and wndHandler.GetData and wndHandler:GetData() or nil
	if type(tData) == "table" and tData.id then
		local bCompleted = (tData.completed == true)
		self.tSelectedQuest = { id = tData.id, title = tData.title, completed = bCompleted }
		if self.wndQuestBtn then
			if bCompleted then
				self.wndQuestBtn:SetText(string.format("[Completed] %s (#%d)", tData.title or "", tData.id))
			else
				self.wndQuestBtn:SetText(string.format("%s (#%d)", tData.title or "", tData.id))
			end
		end
	else
		self.tSelectedQuest = nil
		if self.wndQuestBtn then
			self.wndQuestBtn:SetText("(None / not listed)")
		end
	end
	if self.wndQuestBtn then self.wndQuestBtn:SetCheck(false) end
	if self.wndQuestList then self.wndQuestList:Show(false) end
end

function NexusBugReport:OnCancel()
	if self.tQueue then self:StopSending() end
	self:CloseWindow()
end

-----------------------------------------------------------------------------------------------
-- My Tickets: fetching, rendering, and replying
-----------------------------------------------------------------------------------------------

function NexusBugReport:FetchTicketList()
	self:ShowTicketsStatus("Loading your bug reports...", true)
	pcall(ChatSystemLib.Command, "/s !bugi list")
end

function NexusBugReport:FetchTicketDetail(nTicketId)
	self:ShowTicketsStatus("Loading ticket #" .. tostring(nTicketId) .. "...", true)
	pcall(ChatSystemLib.Command, string.format("/s !bugi show %d", nTicketId))
end

function NexusBugReport:OnRefreshTickets()
	if self.wndTicketDetail and self.wndTicketDetail:IsShown() and self.nSelectedTicketId then
		self:FetchTicketDetail(self.nSelectedTicketId)
	else
		self:FetchTicketList()
	end
end

function NexusBugReport:ShowTicketListPane()
	if self.wndTicketDetail then self.wndTicketDetail:Show(false) end
	if self.wndTicketsList then self.wndTicketsList:Show(true) end
	if self.wndTicketsEmpty then self.wndTicketsEmpty:Show(#self.tTickets == 0) end
end

function NexusBugReport:RenderTicketList()
	if not self.wndTicketsList or not self.xmlDoc then return end
	for _, wndRow in ipairs(self.tTicketRowForms) do
		wndRow:Destroy()
	end
	self.tTicketRowForms = {}

	if self.wndTicketsEmpty then
		self.wndTicketsEmpty:Show((not self.wndTicketDetail or not self.wndTicketDetail:IsShown()) and #self.tTickets == 0)
	end

	for idx, t in ipairs(self.tTickets) do
		local wndRow = Apollo.LoadForm(self.xmlDoc, "TicketRowForm", self.wndTicketsList, self)
		local nTop = (idx - 1) * 66
		wndRow:SetAnchorOffsets(0, nTop, -18, nTop + 64)

		local btn = wndRow:FindChild("TicketRowBtn")
		if btn then btn:SetData(t.id) end

		local strZone = (t.zone and t.zone ~= "") and (" - " .. t.zone) or ""
		local strDate = FormatTimestamp(t.at)
		local strDatePart = strDate ~= "" and (" - " .. strDate) or ""
		local strCat = ktCategories[t.cat] or tostring(t.cat or "Other")
		local strTitle = string.format("#%d [%s] %s%s%s", t.id or 0, FormatStatusLabel(t.status), strCat, strZone, strDatePart)

		local wndTitle = wndRow:FindChild("RowTitle")
		if wndTitle then wndTitle:SetText(strTitle) end

		local wndSummary = wndRow:FindChild("RowSummary")
		if wndSummary then wndSummary:SetText(t.summary or "") end

		local nReplies = tonumber(t.replies) or 0
		local wndReplies = wndRow:FindChild("RowReplies")
		if wndReplies then
			wndReplies:SetText(nReplies == 1 and "1 reply" or (tostring(nReplies) .. " replies"))
		end

		local wndPill = wndRow:FindChild("NewReplyPill")
		if wndPill then wndPill:Show((tonumber(t.unread) or 0) > 0) end

		self.tTicketRowForms[#self.tTicketRowForms + 1] = wndRow
	end
	self.wndTicketsList:ArrangeChildrenVert()
end

function NexusBugReport:OnTicketRowClick(wndHandler)
	local nId = wndHandler and wndHandler:GetData()
	if not nId then return end
	self.nSelectedTicketId = nId
	self:FetchTicketDetail(nId)
end

function NexusBugReport:OnBackToList()
	self.nSelectedTicketId = nil
	self.tCurrentDetail = nil
	self:ShowReplyStatus("", true)
	self:ShowTicketListPane()
end

function NexusBugReport:RenderTicketDetail(d)
	if not self.wndTicketDetail or not self.xmlDoc then return end
	self.nSelectedTicketId = d.id
	if self.wndTicketsList then self.wndTicketsList:Show(false) end
	if self.wndTicketsEmpty then self.wndTicketsEmpty:Show(false) end
	self.wndTicketDetail:Show(true)

	local strZone = (d.zone and d.zone ~= "") and (" - " .. d.zone) or ""
	local strCat = ktCategories[d.cat] or tostring(d.cat or "Other")
	if self.wndDetailHeader then
		self.wndDetailHeader:SetText(string.format("#%d - %s (%s%s)", d.id or 0, FormatStatusLabel(d.status), strCat, strZone))
	end
	local nYCursor = 6
	local nDescH = EstimateWrappedHeight(d.desc or "", 64, 17, 42)
	if self.wndDetailDescription then
		self.wndDetailDescription:SetText(d.desc or "")
		if self.wndDetailDescription.SetAnchorOffsets then
			self.wndDetailDescription:SetAnchorOffsets(8, nYCursor, -22, nYCursor + nDescH)
		end
	end
	nYCursor = nYCursor + nDescH + 8

	local bHasNote = d.note ~= nil and d.note ~= ""
	if self.wndDetailResolution then
		if bHasNote then
			local strNote = "Resolution note: " .. tostring(d.note)
			local nNoteH = EstimateWrappedHeight(strNote, 64, 17, 26)
			self.wndDetailResolution:SetText(strNote)
			if self.wndDetailResolution.SetAnchorOffsets then
				self.wndDetailResolution:SetAnchorOffsets(8, nYCursor, -22, nYCursor + nNoteH)
			end
			self.wndDetailResolution:Show(true)
			nYCursor = nYCursor + nNoteH + 8
		else
			self.wndDetailResolution:SetText("")
			self.wndDetailResolution:Show(false)
		end
	end

	for _, wndC in ipairs(self.tCommentForms) do
		wndC:Destroy()
	end
	self.tCommentForms = {}

	local nY = 0
	for _, c in ipairs(d.comments or {}) do
		local wndC = Apollo.LoadForm(self.xmlDoc, "TicketCommentForm", self.wndDetailComments, self)
		local bTeam = (c.author == "team")
		local wndAuth = wndC:FindChild("CommentAuthor")
		local wndTime = wndC:FindChild("CommentTime")
		local wndBody = wndC:FindChild("CommentBody")
		if wndAuth then
			wndAuth:SetText(bTeam and "Nexus Ascension Team" or "You")
			wndAuth:SetTextColor(ApolloColor.new(bTeam and "ffffd166" or "UI_TextHoloTitle"))
		end
		if wndTime then
			wndTime:SetText(FormatTimestamp(c.at))
		end
		if wndBody then
			wndBody:SetText(c.body or "")
			wndBody:SetTextColor(ApolloColor.new(bTeam and "UI_TextHoloBodyHighlight" or "UI_TextHoloBody"))
		end
		local nBodyH = EstimateWrappedHeight(c.body or "", 60, 17, 22)
		local nH = 26 + nBodyH
		wndC:SetAnchorOffsets(0, nY, 0, nY + nH)
		nY = nY + nH + 4
		self.tCommentForms[#self.tCommentForms + 1] = wndC
	end
	if self.wndDetailComments then
		self.wndDetailComments:SetAnchorOffsets(4, nYCursor, -18, nYCursor + math.max(40, nY))
	end
	if self.wndDetailScroll then
		self.wndDetailScroll:RecalculateContentExtents()
	end

	local bCanReply = d.can_reply == true
	if self.wndReplySection then self.wndReplySection:Show(bCanReply) end
	if self.wndReplyClosedNotice then self.wndReplyClosedNotice:Show(not bCanReply) end
	self:UpdateReplyCounter()
	self:ShowReplyStatus("", true)
end

function NexusBugReport:BuildReplyLines(nReportId, strBody)
	local strClean = TrimText(strBody)
	if strClean == "" then return nil, "Please write a reply first." end
	if Utf8Len(strClean) > kReplyMaxChars then
		return nil, "Replies are limited to " .. kReplyMaxChars .. " characters."
	end
	local strKey = string.format("r%d%04d", math.floor(GameLib.GetGameTime() or 0) % 100000, math.random(0, 9999))
	local nOverhead = #("/s !bugp " .. strKey .. " 64/64 ")
	local nChunk = kLineMax - nOverhead
	local strPayload = JsonEncode({ body = strClean })
	local tChunks = SplitChunks(strPayload, nChunk)
	if #tChunks > kMaxChunks then
		return nil, "Reply is too long to send."
	end
	local tLines = {}
	for i, strChunk in ipairs(tChunks) do
		tLines[#tLines + 1] = string.format("/s !bugp %s %d/%d %s", strKey, i, #tChunks, strChunk)
	end
	tLines[#tLines + 1] = string.format("/s !bugi reply %d #%s", tonumber(nReportId) or 0, strKey)
	return tLines
end

function NexusBugReport:OnSendReply()
	if self.tQueue then return end
	if not self.nSelectedTicketId then return end
	local strBody = TrimText(self.wndReplyBox and self.wndReplyBox:GetText() or "")
	if Apollo.StringLength(strBody) < 1 then
		self:ShowReplyStatus("Please enter a reply.", false)
		return
	end
	if Apollo.StringLength(strBody) > kReplyMaxChars then
		self:ShowReplyStatus("Replies are limited to " .. kReplyMaxChars .. " characters.", false)
		return
	end
	local tLines, strProblem = self:BuildReplyLines(self.nSelectedTicketId, strBody)
	if not tLines then
		self:ShowReplyStatus(strProblem, false)
		return
	end
	self.tQueue = tLines
	self.strQueueMode = "reply"
	self.nTotal = #tLines
	if self.wndSendReplyBtn then self.wndSendReplyBtn:Enable(false) end
	self:ShowReplyStatus("Sending reply...", true)
	self.timerSend = ApolloTimer.Create(kSendInterval, true, "OnSendTick", self)
end

-----------------------------------------------------------------------------------------------
-- Sending new bug reports (existing !bugp + !bug flow)
-----------------------------------------------------------------------------------------------

local function FormatDescription(strDescription, strCategory, tQuest)
	local strClean = tostring(strDescription or ""):gsub("[ \t]+", " "):gsub("^%s+", ""):gsub("%s+$", "")
	local strPrefix = ktCategoryPrefixes[strCategory]
	if strCategory == "quest" and type(tQuest) == "table" and tQuest.id ~= nil then
		local strTitle = TrimText(tQuest.title or ""):gsub("[ \t]+", " ")
		local strSuffix = (tQuest.completed == true) and ", completed" or ""
		if strTitle ~= "" then
			strPrefix = "Quest [" .. strTitle .. " #" .. tostring(tQuest.id) .. strSuffix .. "]: "
		else
			strPrefix = "Quest [#" .. tostring(tQuest.id) .. strSuffix .. "]: "
		end
	end
	if strPrefix and strClean:sub(1, #strPrefix):lower() ~= strPrefix:lower() then
		strClean = strPrefix .. strClean
	end
	return Truncate(strClean, kMaxChars)
end

NexusBugReport.FormatDescription = FormatDescription

-- The lines to send for one report: nil and a reason when it cannot be sent.
-- Emits "!bugp <key> <i>/<n> <chunk>" followed by "!bug [-notarget] #<key>" with no trailing text so
-- worldd extracts the full 2000-character description from the reassembled JSON document.
function NexusBugReport:BuildLines(strDescription, strCategory, tClient, bIncludeTarget, tQuest)
	local strKey = string.format("n%d%04d", math.floor(GameLib.GetGameTime() or 0) % 100000, math.random(0, 9999))
	-- the line is "/s !bugp <key> <i>/<n> <chunk>": reserve the worst case for the fraction
	local nOverhead = #("/s !bugp " .. strKey .. " 64/64 ")
	local nChunk = kLineMax - nOverhead

	local tDoc = {}
	for k, v in pairs(tClient or {}) do tDoc[k] = v end
	if not tDoc.addon then tDoc.addon = "NexusBugReport" end
	if not tDoc.version then tDoc.version = kAddonVersion end
	local tActiveQuest = (strCategory == "quest" and type(tQuest) == "table" and tQuest.id ~= nil) and tQuest or nil
	tDoc.description = FormatDescription(strDescription, strCategory, tActiveQuest)
	if tActiveQuest then
		tDoc.quest_id = tonumber(tActiveQuest.id) or tActiveQuest.id
		local strTitle = TrimText(tActiveQuest.title or "")
		if strTitle ~= "" then
			tDoc.quest_title = strTitle
		end
		if tActiveQuest.completed == true then
			tDoc.quest_completed = true
		end
	end

	local tChunks = SplitChunks(JsonEncode(tDoc), nChunk)
	if #tChunks > kMaxChunks and tDoc.lua_errors ~= nil then
		tDoc.lua_errors = nil
		tChunks = SplitChunks(JsonEncode(tDoc), nChunk)
	end
	if #tChunks > kMaxChunks then return nil, "That report is too long to send." end

	local tLines = {}
	for i, strChunk in ipairs(tChunks) do
		tLines[#tLines + 1] = string.format("/s !bugp %s %d/%d %s", strKey, i, #tChunks, strChunk)
	end
	-- "-notarget" asks the server to leave the selected target out; leaving text empty makes worldd use tDoc.description
	local strOption = bIncludeTarget == false and "-notarget " or ""
	tLines[#tLines + 1] = string.format("/s !bug %s#%s", strOption, strKey)
	return tLines
end

function NexusBugReport:OnSend()
	if self.tQueue then return end
	local strDescription = TrimText(self.wndDescription:GetText() or "")
	local nLen = Apollo.StringLength(strDescription)
	if nLen < kMinChars then
		self:ShowStatus("Please describe the problem in at least " .. kMinChars .. " characters.", false)
		return
	end
	local tQuest = (self.strCategory == "quest") and self.tSelectedQuest or nil
	local tLines, strProblem = self:BuildLines(strDescription, self.strCategory, self:GatherClient(), self:IncludeTarget(), tQuest)
	if not tLines then
		self:ShowStatus(strProblem, false)
		return
	end
	self.tQueue = tLines
	self.strQueueMode = "report"
	self.nTotal = #tLines
	self.wndSend:Enable(false)
	self:ShowStatus("Sending report (0/" .. self.nTotal .. ")...", true)
	self.timerSend = ApolloTimer.Create(kSendInterval, true, "OnSendTick", self)
end

function NexusBugReport:OnSendTick()
	local tQueue = self.tQueue
	local strMode = self.strQueueMode
	if not tQueue then self:StopSending() return end
	local strLine = table.remove(tQueue, 1)
	if strLine then
		ChatSystemLib.Command(strLine)
		if strMode == "reply" then
			self:ShowReplyStatus("Sending reply (" .. (self.nTotal - #tQueue) .. "/" .. self.nTotal .. ")...", true)
		else
			self:ShowStatus("Sending report (" .. (self.nTotal - #tQueue) .. "/" .. self.nTotal .. ")...", true)
		end
	end
	if #tQueue == 0 then
		self:StopSending()
		if strMode == "reply" then
			self.fReplyAckUntil = 1
			if self.wndSendReplyBtn then self.wndSendReplyBtn:Enable(false) end
			self:ShowReplyStatus("Reply sent. Waiting for confirmation...", true)
			if self.timerReply then self.timerReply:Stop() end
			self.timerReply = ApolloTimer.Create(kReplyWindow, false, "OnReplyTimeout", self)
		else
			self.fReplyUntil = 1
			self:ShowStatus("Report sent. Waiting for the server...", true)
			if self.timerReply then self.timerReply:Stop() end
			self.timerReply = ApolloTimer.Create(kReplyWindow, false, "OnReplyTimeout", self)
		end
	end
end

function NexusBugReport:OnReplyTimeout()
	if self.fReplyUntil > 0 then
		self.fReplyUntil = 0
		self:ShowStatus("No answer from the server yet. Your report may still arrive.", false)
	end
	if self.fReplyAckUntil > 0 then
		self.fReplyAckUntil = 0
		if self.wndSendReplyBtn then self.wndSendReplyBtn:Enable(true) end
		self:ShowReplyStatus("No answer from the server yet. Click Refresh to check your thread.", false)
	end
end

function NexusBugReport:StopSending()
	self.tQueue = nil
	self.strQueueMode = nil
	if self.timerSend then self.timerSend:Stop() self.timerSend = nil end
	if self.wndSend then self.wndSend:Enable(true) end
	if self.wndSendReplyBtn then self.wndSendReplyBtn:Enable(true) end
end

local NexusBugReportInst = NexusBugReport:new()
NexusBugReportInst:Init()
