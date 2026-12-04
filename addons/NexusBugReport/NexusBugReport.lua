-- NexusBugReport: an in-game bug report window.
--
--   /bug  or  /bugreport      open the window (also in the Interface menu as "Report a Bug")
--
-- The window takes a category, an optional "Include my target" toggle, and a description (up to 2000 characters).
-- On Send the addon builds one flat JSON document matching bugrelay's client fields:
--   {"addon":"NexusBugReport","version":"0.8.2","description":..., fps, latency_ms, resolution, ui_scale, language, lua_errors}
-- and sends it through chat, which is what the server reads (crates/worldd/src/bugreport.rs):
--   !bugp <key> <i>/<n> <chunk>      the JSON, in lines of at most 440 characters, one line every 100 ms
--   !bug [-notarget] #<key>          triggers filing with the reassembled description and telemetry; "-notarget"
--                                    (when "Include my target" is unchecked) leaves the selected target out
-- The server swallows these lines (they are never shown as chat) and answers with a system line, "Bug report #N
-- received. Thanks!", which is shown in the window alongside the website screenshot hint. No credentials and no names
-- of other players are sent, and the addon never types a tilde or backtick: those characters are JSON-escaped.

require "Window"
require "Apollo"
require "GameLib"
require "ChatSystemLib"

local NexusBugReport = {}

local kAddonVersion  = "0.8.2"
local kMaxChars      = 2000   -- description limit
local kMinChars      = 10     -- the server refuses shorter reports
local kLineMax       = 440    -- whole chat line, including the "/s " the client needs
local kMaxChunks     = 64     -- the server's limit
local kSendInterval  = 0.1    -- seconds between chat lines
local kErrorKeep     = 5
local kReplyWindow   = 20     -- seconds the window listens for the server's answer after the last line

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

local ktLanguages = {
	["Cancel"]    = "en",
	["Abbrechen"] = "de",
	["Annuler"]   = "fr",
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
	self.tErrors = {}
	self.strCategory = "other"
	self.tQueue = nil
	self.fReplyUntil = 0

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
	Apollo.RegisterEventHandler("TargetUnitChanged", "OnTargetChanged", self)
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
	pcall(function()
		if self.fReplyUntil <= 0 then return end
		if channel:GetType() ~= ChatSystemLib.ChatChannel_System then return end
		local tParts = {}
		for _, tSeg in ipairs(tMessage.arMessageSegments or {}) do tParts[#tParts + 1] = tSeg.strText end
		local strLine = table.concat(tParts)

		if strLine:find("ug report") or strLine:find("Bug report") then
			local bReceived = strLine:find("received") ~= nil
			local strShown = bReceived and (strLine .. " Add screenshots at nexusascension.com/account") or strLine
			self:ShowStatus(strShown, bReceived)
			if bReceived then self.wndDescription:SetText("") self:UpdateCounter() end
			self.fReplyUntil = 0
		end
	end)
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

function NexusBugReport:OnTargetChanged()
	if self.wndMain and self.wndMain:IsShown() then self:RefreshTarget() end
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

local function FormatDescription(strDescription, strCategory)
	local strClean = tostring(strDescription or ""):gsub("[ \t]+", " "):gsub("^%s+", ""):gsub("%s+$", "")
	local strPrefix = ktCategoryPrefixes[strCategory]
	if strPrefix and strClean:sub(1, #strPrefix):lower() ~= strPrefix:lower() then
		strClean = strPrefix .. strClean
	end
	return Truncate(strClean, kMaxChars)
end

-- The lines to send for one report: nil and a reason when it cannot be sent.
-- Emits "!bugp <key> <i>/<n> <chunk>" followed by "!bug [-notarget] #<key>" with no trailing text so
-- worldd extracts the full 2000-character description from the reassembled JSON document.
function NexusBugReport:BuildLines(strDescription, strCategory, tClient, bIncludeTarget)
	local strKey = string.format("n%d%04d", math.floor(GameLib.GetGameTime() or 0) % 100000, math.random(0, 9999))
	-- the line is "/s !bugp <key> <i>/<n> <chunk>": reserve the worst case for the fraction
	local nOverhead = #("/s !bugp " .. strKey .. " 64/64 ")
	local nChunk = kLineMax - nOverhead

	local tDoc = {}
	for k, v in pairs(tClient or {}) do tDoc[k] = v end
	if not tDoc.addon then tDoc.addon = "NexusBugReport" end
	if not tDoc.version then tDoc.version = kAddonVersion end
	tDoc.description = FormatDescription(strDescription, strCategory)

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
	local strDescription = (self.wndDescription:GetText() or ""):gsub("^%s+", ""):gsub("%s+$", "")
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
