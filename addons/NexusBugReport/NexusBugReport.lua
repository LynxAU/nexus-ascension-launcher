-- NexusBugReport: an in-game bug report window.
--
--   /bug  or  /bugreport      open the window (also in the Interface menu as "Report a Bug")
--
-- The window takes a category and a description (up to 2000 characters). On Send the addon builds one JSON document
--   {"v":1,"description":...,"category":...,"client":{...}}
-- with what the client knows cheaply (fps, latency, resolution, language, addons, recent Lua errors, target, zone,
-- position, the last few system and combat chat lines, game time) and sends it through chat, which is what the server
-- reads (crates/worldd/src/bugreport.rs):
--   !bugp <key> <i>/<n> <chunk>      the JSON, in lines of at most 440 characters, one line every 100 ms
--   !bug [-notarget] #<key> <summary> then the report itself; "-notarget" (the "Include my target" box unchecked)
--                                     tells the server to leave the selected target out of the report
-- The server swallows these lines (they are never shown as chat) and answers with a system line, "Bug report #N
-- received. Thanks!", which is shown in the window. No credentials and no names of other players are sent, and the
-- addon never types a tilde or backtick: those two characters are JSON-escaped.

require "Window"
require "Apollo"
require "GameLib"
require "ChatSystemLib"

local NexusBugReport = {}

local kMaxChars      = 2000   -- description limit
local kMinChars      = 10     -- the server refuses shorter reports
local kLineMax       = 440    -- whole chat line, including the "/s " the client needs
local kMaxChunks     = 64     -- the server's limit
local kSendInterval  = 0.1    -- seconds between chat lines
local kChatKeep      = 10     -- recent chat lines kept for the report
local kErrorKeep     = 5
local kReplyWindow   = 20     -- seconds the window listens for the server's answer after the last line

local ktCategories = {
	quest    = "Quest",
	combat   = "Combat",
	instance = "Instance",
	ui       = "UI",
	other    = "Other",
}

-----------------------------------------------------------------------------------------------
-- Pure helpers (no client API): JSON and chunking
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

-- Splits a string into pieces of at most nMax bytes: never inside a UTF-8 character, and never leaving a space at the
-- end or start of a piece (chat trims them; the server joins the pieces as they come).
local function SplitChunks(s, nMax)
	local tChunks = {}
	local nPos, nLen = 1, #s
	while nPos <= nLen do
		local nEnd = math.min(nPos + nMax - 1, nLen)
		if nEnd < nLen then
			-- do not cut a multi-byte character: the next byte must not be a continuation byte
			while nEnd > nPos and s:byte(nEnd + 1) >= 0x80 and s:byte(nEnd + 1) < 0xC0 do nEnd = nEnd - 1 end
			-- and not next to a space
			while nEnd > nPos and (s:byte(nEnd) == 32 or s:byte(nEnd + 1) == 32) do nEnd = nEnd - 1 end
		end
		tChunks[#tChunks + 1] = s:sub(nPos, nEnd)
		nPos = nEnd + 1
	end
	return tChunks
end

-- Exposed for tests run outside the client.
NexusBugReport.JsonEncode = JsonEncode
NexusBugReport.SplitChunks = SplitChunks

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
	self.tChat = {}
	self.tErrors = {}
	self.strCategory = "other"
	self.tQueue = nil
	self.fReplyUntil = 0

	-- record the lines a report may carry from the moment the addon loads
	Apollo.RegisterEventHandler("ChatMessage", "OnChatMessage", self)
	Apollo.RegisterEventHandler("LuaError", "OnLuaError", self)

	self.xmlDoc = XmlDoc.CreateFromFile("NexusBugReport.xml")
	self.xmlDoc:RegisterCallback("OnDocumentReady", self)
end

function NexusBugReport:OnDocumentReady()
	if self.xmlDoc == nil then return end

	self.wndMain = Apollo.LoadForm(self.xmlDoc, "NexusBugReportForm", nil, self)
	self.wndMain:Show(false, true)
	self.wndDescription = self.wndMain:FindChild("Description")
	self.wndCounter = self.wndMain:FindChild("Counter")
	self.wndStatus = self.wndMain:FindChild("Status")
	self.wndSend = self.wndMain:FindChild("SendBtn")
	self.wndTargetInfo = self.wndMain:FindChild("TargetInfo")
	self.wndIncludeTarget = self.wndMain:FindChild("IncludeTarget")
	self.wndIncludeTarget:SetCheck(true)
	self.wndCategoryBtn = self.wndMain:FindChild("CategoryBtn")
	self.wndCategoryList = self.wndMain:FindChild("CategoryList")
	self.wndDescription:SetMaxTextLength(kMaxChars)

	Apollo.RegisterSlashCommand("bug", "OnSlash", self)
	Apollo.RegisterSlashCommand("bugreport", "OnSlash", self)
	Apollo.RegisterEventHandler("NexusBugReport_Toggle", "OnSlash", self)
	Apollo.RegisterEventHandler("InterfaceMenuListHasLoaded", "OnInterfaceMenuListHasLoaded", self)
	self:OnInterfaceMenuListHasLoaded()
end

function NexusBugReport:OnInterfaceMenuListHasLoaded()
	Event_FireGenericEvent("InterfaceMenuList_NewAddOn", "Report a Bug",
		{ "NexusBugReport_Toggle", "", "Icon_Windows32_UI_CRB_InterfaceMenu_SupportTicket" })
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
	local ok = pcall(function()
		local eType = channel:GetType()
		-- only system and combat lines: say, party, whisper and the rest carry other players' names
		local bKeep = eType == ChatSystemLib.ChatChannel_System or eType == ChatSystemLib.ChatChannel_Combat
		if not bKeep then return end
		local tParts = {}
		for _, tSeg in ipairs(tMessage.arMessageSegments or {}) do tParts[#tParts + 1] = tSeg.strText end
		local strLine = table.concat(tParts)

		-- the server's answer to a report just sent
		if self.fReplyUntil > 0 and eType == ChatSystemLib.ChatChannel_System
			and (strLine:find("ug report") or strLine:find("Bug report")) then
			local bReceived = strLine:find("received") ~= nil
			self:ShowStatus(strLine, bReceived)
			if bReceived then self.wndDescription:SetText("") self:UpdateCounter() end
			self.fReplyUntil = 0
			return
		end
		table.insert(self.tChat, { c = eType == ChatSystemLib.ChatChannel_Combat and "combat" or "system", t = Truncate(strLine, 120) })
		if #self.tChat > kChatKeep then table.remove(self.tChat, 1) end
	end)
end

function NexusBugReport:OnLuaError(tAddon, strError)
	pcall(function()
		table.insert(self.tErrors, { addon = tAddon and tAddon.strName or "?", error = Truncate(strError, 200) })
		if #self.tErrors > kErrorKeep then table.remove(self.tErrors, 1) end
	end)
end

-- What the client knows cheaply. Every call is guarded: an API that is missing or fails only leaves its field out.
function NexusBugReport:GatherClient()
	local t = {}
	local function try(key, fn)
		local ok, v = pcall(fn)
		if ok and v ~= nil then t[key] = v end
	end

	try("fps", function() return math.floor(GameLib.GetFrameRate() * 10 + 0.5) / 10 end)
	try("latency_ms", function() return GameLib.GetLatency() end)
	try("display", function()
		local d = Apollo.GetDisplaySize()
		return { width = d.nWidth, height = d.nHeight, raw_width = d.nRawWidth, raw_height = d.nRawHeight, scale = d.fScale }
	end)
	-- client language: the text of a fixed client string says which text table is loaded
	try("language_sample", function() return Apollo.GetString("CRB_Cancel") end)
	try("addons", function()
		local tNames = { "NexusBugReport", "AutoEnter", "ChatLog", "Houston", "GalaxyMeter", "Rover", "Gemini", "Bijou", "QuestTracker", "VikingUnitFrames", "ForgeUI" }
		local tOut = {}
		for _, n in ipairs(tNames) do
			local info = Apollo.GetAddonInfo(n)
			if info and info.strName then tOut[#tOut + 1] = info.strName .. (info.bCarbine and "" or "*") end
		end
		return tOut
	end)
	if #self.tErrors > 0 then t.lua_errors = self.tErrors end
	try("game_time", function() return math.floor(GameLib.GetGameTime()) end)
	try("local_time", function()
		local d = GameLib.GetLocalTime()
		return string.format("%04d-%02d-%02d %02d:%02d:%02d", d.nYear or d.year, d.nMonth or d.month, d.nDay or d.day, d.nHour or d.hour, d.nMinute or d.minute, d.nSecond or d.second)
	end)

	local unitPlayer = GameLib.GetPlayerUnit()
	if unitPlayer then
		try("zone", function()
			local z = GameLib.GetCurrentZoneMap()
			if z then return { id = z.id, name = z.strName, parent_id = z.parentZoneId } end
			return { name = GetCurrentZoneName() }
		end)
		try("position", function()
			local p = unitPlayer:GetPosition()
			return { x = p.x, y = p.y, z = p.z }
		end)
		try("facing", function()
			local f = unitPlayer:GetFacing()
			return { x = f.x, y = f.y, z = f.z }
		end)
		try("target", function()
			if not self:IncludeTarget() then return nil end
			local u = unitPlayer:GetTarget()
			if not u then return nil end
			local tTarget = { id = u:GetId() }
			-- another player's name is never sent
			if u:GetType() == "Player" then tTarget.type = "Player" else tTarget.name = u:GetName(); tTarget.type = u:GetType() end
			return tTarget
		end)
	end
	if #self.tChat > 0 then t.chat = self.tChat end
	return t
end

-- The text the window shows for the current target: its name and, when the client's unit API exposes one, the
-- creature id (the server also names the target and its NPC id in its answer). Another player is never named.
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

-----------------------------------------------------------------------------------------------
-- Window
-----------------------------------------------------------------------------------------------

function NexusBugReport:OnSlash()
	if self.wndMain == nil then return end
	if self.wndMain:IsShown() then
		self:CloseWindow()
	else
		self.wndMain:Invoke()
		self.wndDescription:SetFocus()
		self:UpdateCounter()
		self:RefreshTarget()
		self:ShowStatus("", true)
	end
end

function NexusBugReport:CloseWindow()
	self.wndCategoryList:Show(false)
	self.wndCategoryBtn:SetCheck(false)
	self.wndMain:Show(false)
end

function NexusBugReport:ShowStatus(strText, bGood)
	self.wndStatus:SetText(strText or "")
	self.wndStatus:SetTextColor(ApolloColor.new(bGood and "UI_TextHoloBodyHighlight" or "ffff6a6a"))
end

function NexusBugReport:UpdateCounter()
	local nLen = Apollo.StringLength(self.wndDescription:GetText() or "")
	self.wndCounter:SetText(nLen .. " / " .. kMaxChars)
	self.wndCounter:SetTextColor(ApolloColor.new(nLen >= kMaxChars and "ffff6a6a" or "UI_TextHoloBody"))
	return nLen
end

function NexusBugReport:OnDescriptionChanged()
	self:UpdateCounter()
end

function NexusBugReport:OnCategoryOpen()
	self.wndCategoryList:Show(true)
end

function NexusBugReport:OnCategoryClose()
	self.wndCategoryList:Show(false)
end

function NexusBugReport:OnCategoryPick(wndHandler)
	local strKey = (wndHandler:GetName() or ""):gsub("^Cat_", "")
	if ktCategories[strKey] then
		self.strCategory = strKey
		self.wndCategoryBtn:SetText(ktCategories[strKey])
	end
	self.wndCategoryBtn:SetCheck(false)
	self.wndCategoryList:Show(false)
end

function NexusBugReport:OnCancel()
	if self.tQueue then self:StopSending() end
	self:CloseWindow()
end

-----------------------------------------------------------------------------------------------
-- Sending
-----------------------------------------------------------------------------------------------

-- The lines to send for one report: nil and a reason when it cannot be sent.
function NexusBugReport:BuildLines(strDescription, strCategory, tClient, bIncludeTarget)
	local strKey = string.format("n%d%04d", math.floor(GameLib.GetGameTime() or 0) % 100000, math.random(0, 9999))
	-- the line is "/s !bugp <key> <i>/<n> <chunk>": reserve the worst case for the fraction
	local nOverhead = #("/s !bugp " .. strKey .. " 64/64 ")
	local nChunk = kLineMax - nOverhead

	local tDrop = { "chat", "addons", "lua_errors" }
	local tDoc = { v = 1, description = strDescription, category = strCategory, client = tClient }
	local tChunks = SplitChunks(JsonEncode(tDoc), nChunk)
	-- too big for 64 lines: shed the optional parts, then give up
	for _, strPart in ipairs(tDrop) do
		if #tChunks <= kMaxChunks then break end
		tClient[strPart] = nil
		tChunks = SplitChunks(JsonEncode(tDoc), nChunk)
	end
	if #tChunks > kMaxChunks then return nil, "That report is too long to send." end

	local tLines = {}
	for i, strChunk in ipairs(tChunks) do
		tLines[#tLines + 1] = string.format("/s !bugp %s %d/%d %s", strKey, i, #tChunks, strChunk)
	end
	local strSummary = "[" .. strCategory .. "] " .. Truncate((strDescription:gsub("%s+", " ")), 30)
	strSummary = strSummary:gsub("[~`]", "-")
	-- "-notarget" asks the server to leave the selected target out; a server that predates it treats a plain !bug the same
	local strOption = bIncludeTarget == false and "-notarget " or ""
	tLines[#tLines + 1] = string.format("/s !bug %s#%s %s", strOption, strKey, strSummary)
	return tLines
end

function NexusBugReport:OnSend()
	if self.tQueue then return end
	local strDescription = self.wndDescription:GetText() or ""
	local nLen = Apollo.StringLength(strDescription)
	if nLen < kMinChars then
		self:ShowStatus("Please describe the problem in at least " .. kMinChars .. " characters.", false)
		return
	end
	local tLines, strProblem = self:BuildLines(strDescription, self.strCategory, self:GatherClient(), self:IncludeTarget())
	if not tLines then
		self:ShowStatus(strProblem, false)
		return
	end
	self.tQueue = tLines
	self.nTotal = #tLines
	self.wndSend:Enable(false)
	self:ShowStatus("Sending report (0/" .. self.nTotal .. ")...", true)
	self.timerSend = ApolloTimer.Create(kSendInterval, true, "OnSendTick", self)
end

function NexusBugReport:OnSendTick()
	local tQueue = self.tQueue
	if not tQueue then self:StopSending() return end
	local strLine = table.remove(tQueue, 1)
	if strLine then
		ChatSystemLib.Command(strLine)
		self:ShowStatus("Sending report (" .. (self.nTotal - #tQueue) .. "/" .. self.nTotal .. ")...", true)
	end
	if #tQueue == 0 then
		self:StopSending()
		self.fReplyUntil = 1
		self:ShowStatus("Report sent. Waiting for the server...", true)
		self.timerReply = ApolloTimer.Create(kReplyWindow, false, "OnReplyTimeout", self)
	end
end

function NexusBugReport:OnReplyTimeout()
	if self.fReplyUntil > 0 then
		self.fReplyUntil = 0
		self:ShowStatus("No answer from the server yet. Your report may still arrive.", false)
	end
end

function NexusBugReport:StopSending()
	self.tQueue = nil
	if self.timerSend then self.timerSend:Stop() self.timerSend = nil end
	self.wndSend:Enable(true)
end

local NexusBugReportInst = NexusBugReport:new()
NexusBugReportInst:Init()
