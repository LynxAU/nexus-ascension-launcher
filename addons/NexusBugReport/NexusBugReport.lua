-- NexusBugReport: an in-game bug report window, ticket inbox, and two-way reply client.
--
--   /bug  or  /bugreport      open the window (also in the Interface menu as "Report a Bug")
--   /bugs or  /tickets        open directly to the My Tickets tab
--   /coords or /bugloc        print current Zone + Player X, Y, Z (and Target X, Y, Z) to local chat
--
-- On Send the addon builds one flat JSON document matching bugrelay's client fields:
--   {"addon":"NexusBugReport","version":"0.9.16","description":..., fps, latency_ms, resolution, ui_scale, language, lua_errors}
-- and sends it through chat, which is what the server reads (crates/worldd/src/bugreport.rs):
--   !bugp <key> <i>/<n> <chunk>      the JSON, in lines of at most 440 characters, one line every 100 ms
--   !bug [-notarget] #<key>          triggers filing with the reassembled description and telemetry; "-notarget"
--                                    (when "Include my target" is unchecked) leaves the selected target out
-- Ticket inbox protocol (v0.8.4+):
--   !bugi hello                      marks this session as v0.8.4+ addon-capable for [NA-BUGI] frames
--   !bugi list / !bugi show <num>    fetches recent tickets / thread detail via chunked [NA-BUGI] system frames
--   !bugi reply <num> #<key>         posts a follow-up reply (up to 4000 chars) reassembling via !bugp
--   !bugi poll                       checks unread team replies
-- The server swallows these lines (they are never shown as chat), and ChatLog is hooked idempotently so
-- [NA-BUGI] protocol lines never appear in visible chat windows.

require "Window"
require "Apollo"
require "GameLib"
require "ChatSystemLib"

local NexusBugReport = {}
local MouseLook = NexusMouseLook

local kAddonVersion  = "0.9.16"
local kMaxChars      = 8000   -- new report description limit
local kReplyMaxChars = 4000   -- follow-up comment limit
local kMinChars      = 10     -- the server refuses shorter reports
local kLineMax       = 440    -- whole chat line, including the "/s " the client needs
local kMaxChunks     = 192    -- the server's limit
local kSendInterval  = 0.1    -- seconds between chat lines
local kErrorKeep     = 5
local kMaxRecentCompleted = 5
local kReplyWindow   = 20     -- seconds the window listens for the server's answer after the last line
local kBugiPrefix    = "[NA-BUGI] "
local kPlacePrefix   = "[NA-PLACE] "
local kScreenshotMarker = " [attach-screenshot]"
local kPlaceNoteMaxChars = 300
local kPlaceVerifyNoteMaxChars = 160
local kPlaceDebounceSec  = 0.08
local kPlaceSubmitTimeoutSec = 8.0
local kHelloMaxAttempts = 10
local kHelloRetrySec = 2.0
local kCoordsRefreshSec = 0.5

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
	["withdrawn"] = "Withdrawn",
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

local function IsPlaceChatLine(strLine)
	return type(strLine) == "string" and strLine:sub(1, #kPlacePrefix) == kPlacePrefix
end

local function ParsePlaceLine(strLine)
	if not IsPlaceChatLine(strLine) then return nil end
	local strRest = strLine:sub(#kPlacePrefix + 1)
	local strKind, strJson = strRest:match("^(%S+)%s+(.+)$")
	if not strKind or not strJson then
		return nil, nil, "malformed [NA-PLACE] line"
	end
	local vData, strErr = JsonDecode(strJson)
	if strErr or type(vData) ~= "table" then
		return strKind, nil, strErr or "expected JSON object"
	end
	return strKind, vData, nil
end

local function ParseBugiLine(strLine)
	if not IsBugiChatLine(strLine) then return nil end
	local strRest = strLine:sub(#kBugiPrefix + 1)
	local strKey, strIdx, strTotal, strChunk = strRest:match("^(%S+)%s+(%d+)/(%d+)%s(.*)$")
	if not strKey then return nil end
	local nIdx = tonumber(strIdx)
	local nTotal = tonumber(strTotal)
	if not nIdx or not nTotal or nIdx < 1 or nTotal < 1 or nIdx > nTotal or nTotal > 1280 then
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

local function ParseQaAccessLine(strLine)
	if type(strLine) ~= "string" then return nil end
	local strFlag, strRest = strLine:match("^NAQA ACCESS ([01])(.*)$")
	if not strFlag then return nil end
	if strRest == "" or strRest:match("^%s*$") then
		return strFlag == "1", nil
	end
	local strJson = strRest:match("^%s+(.+)$")
	if not strJson then return nil end
	local vData, strErr = JsonDecode(strJson)
	if strErr or type(vData) ~= "table" then
		return strFlag == "1", nil
	end
	return strFlag == "1", vData
end

local function ParsePlacementAccessLine(strLine)
	if type(strLine) ~= "string" then return nil end
	local strFlag, strRest = strLine:match("^NAPLACEMENT ACCESS ([01])(.*)$")
	if not strFlag then return nil end
	if strRest == "" or strRest:match("^%s*$") or strRest:match("^%s+.+$") then
		return strFlag == "1"
	end
	return nil
end

local function ShouldSuppressChatMessage(channel, tMessage)
	local nType = channel and channel.GetType and channel:GetType() or nil
	if ChatSystemLib and ChatSystemLib.ChatChannel_System and nType ~= nil and nType ~= ChatSystemLib.ChatChannel_System then
		return false
	end
	local strText = ExtractChatText(tMessage)
	return IsBugiChatLine(strText)
		or IsPlaceChatLine(strText)
		or ParseQaAccessLine(strText) ~= nil
		or ParsePlacementAccessLine(strText) ~= nil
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

local function FormatPlaceNum(n)
	if math.abs(n) < 1e-6 then return "0" end
	local s = string.format("%.3f", n)
	s = s:gsub("0+$", ""):gsub("%.$", "")
	if s == "-0" then return "0" end
	return s
end

local function FormatPlaceNudgeCommand(fFwd, fRight, fUp)
	return string.format("/s !place nudge %s %s %s", FormatPlaceNum(fFwd or 0), FormatPlaceNum(fRight or 0), FormatPlaceNum(fUp or 0))
end

local function TargetSupports3DTilt(tTarget)
	return type(tTarget) == "table"
		and (tTarget.supports_3d == true or (tTarget.supports_3d == nil and tTarget.yaw_only == false))
end

local function ClampPlaceScale(fScale)
	local v = tonumber(fScale) or 1.0
	if v < 0.1 then v = 0.1 elseif v > 10.0 then v = 10.0 end
	return math.floor(v * 100.0 + 0.5) / 100.0
end

local function FormatPlaceScaleCommand(fScale)
	return "/s !place scale " .. FormatPlaceNum(ClampPlaceScale(fScale))
end

local function WrapTiltDeg(fDeg)
	local d = tonumber(fDeg) or 0
	d = ((d + 180.0) % 360.0) - 180.0
	if d <= -180.0 then d = 180.0 end
	d = math.floor(d * 10.0 + 0.5) / 10.0
	if math.abs(d) < 0.05 or math.abs(math.abs(d) - 360.0) < 0.05 then return 0 end
	return d
end

local function RadToDeg(fRad)
	return WrapTiltDeg(((tonumber(fRad) or 0) * 180.0) / math.pi)
end

local function FormatPlaceTiltCommand(fPitchDeg, fRollDeg)
	return string.format(
		"/s !place tilt %s %s",
		FormatPlaceNum(WrapTiltDeg(fPitchDeg)),
		FormatPlaceNum(WrapTiltDeg(fRollDeg))
	)
end

local function HasPlaceScaleChange(tTarget)
	return type(tTarget) == "table"
		and type(tTarget.scale) == "number"
		and type(tTarget.oldScale) == "number"
		and math.abs(tTarget.scale - tTarget.oldScale) > 1e-4
end

local function HasPlaceTiltChange(tTarget)
	if type(tTarget) ~= "table" then return false end
	if type(tTarget.pitch) == "number" and type(tTarget.oldPitch) == "number"
		and math.abs(tTarget.pitch - tTarget.oldPitch) > 1e-4 then
		return true
	end
	if type(tTarget.roll) == "number" and type(tTarget.oldRoll) == "number"
		and math.abs(tTarget.roll - tTarget.oldRoll) > 1e-4 then
		return true
	end
	return false
end

local function HasPlaceEmoteChange(tTarget)
	return type(tTarget) == "table" and tTarget.emote ~= nil and tTarget.oldEmote ~= nil and tTarget.emote ~= tTarget.oldEmote
end

local function HasPlacePostureChange(tTarget)
	if type(tTarget) ~= "table" then return false end
	if tTarget.posture ~= nil and tTarget.oldPosture ~= nil and tTarget.posture ~= tTarget.oldPosture then
		return true
	end
	return HasPlaceEmoteChange(tTarget)
end

local function ResolvePlaceSubmitAction(bFlagDup, tTarget)
	if type(tTarget) == "table" and tTarget.add then return "add" end
	if type(tTarget) == "table" and tTarget.swap then return "swap" end
	if bFlagDup and not (type(tTarget) == "table" and tTarget.script_spawn) then return "remove_dup" end
	if type(tTarget) == "table" then
		local fDist = math.abs(tonumber(tTarget.dist) or 0)
		local fDyaw = math.abs(tonumber(tTarget.dyaw_deg) or 0)
		local bTilted = HasPlaceTiltChange(tTarget)
		local bScaled = HasPlaceScaleChange(tTarget)
		local bPoseChanged = tTarget.moved == true or fDist > 0 or fDyaw > 0 or bTilted
		if not bPoseChanged then
			if bScaled then return "scale" end
			if HasPlacePostureChange(tTarget) then return "posture" end
		end
		if fDist < 0.05 and (fDyaw > 0 or bTilted) then
			return "rotate"
		end
	end
	return "move"
end

local function SanitizePlaceNote(strText, nMaxChars)
	nMaxChars = nMaxChars or kPlaceNoteMaxChars
	local s = tostring(strText or ""):gsub("[%c]+", " "):gsub("[ \t]+", " ")
	s = TrimText(s)
	if Apollo and Apollo.StringLength and Apollo.StringSub and Apollo.StringLength(s) > nMaxChars then
		s = Apollo.StringSub(s, 1, nMaxChars)
	elseif not (Apollo and Apollo.StringLength and Apollo.StringSub) and #s > nMaxChars then
		s = SplitChunks(s, nMaxChars)[1] or ""
	end
	-- Also cap UTF-8 byte length so placement commands stay within WildStar's 440-byte chat limit.
	if #s > 380 then
		local tPieces = SplitChunks(s, 380)
		s = tPieces[1] or ""
	end
	return TrimText(s)
end

local function FormatPlacePatrolAddCommand(strDwell)
	local s = TrimText(tostring(strDwell or ""))
	if s == "" then return "/s !place patrol add" end
	local v = tonumber(s)
	if not v or v ~= v or v == math.huge or v == -math.huge or v < 0 or v > 300 then
		return nil, "Dwell must be 0..=300 seconds."
	end
	if v == 0 then return "/s !place patrol add" end
	local strFmt = string.format("%.2f", v):gsub("0+$", ""):gsub("%.$", "")
	return "/s !place patrol add " .. strFmt
end

local function FormatCoordNum(n)
	if type(n) ~= "number" or n ~= n or n == math.huge or n == -math.huge then return nil end
	if math.abs(n) < 0.005 then n = 0 end
	return string.format("%.2f", n)
end

local function FormatCoordsXYZ(tPos)
	if type(tPos) ~= "table" then return nil end
	local sx = FormatCoordNum(tPos.x)
	local sy = FormatCoordNum(tPos.y)
	local sz = FormatCoordNum(tPos.z)
	if not sx or not sy or not sz then return nil end
	return sx .. ", " .. sy .. ", " .. sz
end

local function FormatZoneLabel(tZone)
	if type(tZone) ~= "table" then return "" end
	local strName = TrimText(tZone.zone_name or "")
	local nZone = type(tZone.zone_id) == "number" and tZone.zone_id > 0 and math.floor(tZone.zone_id) or nil
	local nWorld = type(tZone.world_id) == "number" and tZone.world_id > 0 and math.floor(tZone.world_id) or nil
	local tMeta = {}
	if nZone then tMeta[#tMeta + 1] = "Z:" .. tostring(nZone) end
	if nWorld then tMeta[#tMeta + 1] = "W:" .. tostring(nWorld) end
	local strMeta = table.concat(tMeta, " ")
	if strName ~= "" and strMeta ~= "" then
		return strName .. " (" .. strMeta .. ")"
	elseif strName ~= "" then
		return strName
	elseif strMeta ~= "" then
		return strMeta
	end
	return ""
end

local function FormatLocationReadout(tSnap)
	if type(tSnap) ~= "table" then return "Location unavailable" end
	local strZone = FormatZoneLabel(tSnap)
	local strXYZ = FormatCoordsXYZ(tSnap.player)
	if strXYZ then
		if strZone ~= "" then
			return strXYZ .. " | " .. strZone
		end
		return strXYZ
	end
	if strZone ~= "" then
		return "Position unavailable | " .. strZone
	end
	return "Location unavailable"
end

local function FormatPlayerCoordSnippet(tSnap)
	if type(tSnap) ~= "table" then return nil end
	local strXYZ = FormatCoordsXYZ(tSnap.player)
	if not strXYZ then return nil end
	return "Pos: " .. strXYZ
end

local function FormatTargetCoordSnippet(tSnap)
	if type(tSnap) ~= "table" or type(tSnap.target) ~= "table" then return nil end
	local tT = tSnap.target
	local strXYZ = FormatCoordsXYZ(tT.pos)
	if not strXYZ then return nil end
	local strName
	if tT.is_player then
		strName = "Player"
	else
		strName = TrimText(tT.name or "")
		if strName == "" then strName = "Target" end
		if type(tT.creature_id) == "number" and tT.creature_id > 0 then
			strName = strName .. " #" .. tostring(math.floor(tT.creature_id))
		end
	end
	return "Target (" .. strName .. "): " .. strXYZ
end

local function AppendCoordSnippet(strExisting, strSnippet, nMaxChars)
	local strAdd = TrimText(strSnippet or "")
	if strAdd == "" then return nil, "No coordinates available." end
	local strCur = tostring(strExisting or "")
	local nLimit = tonumber(nMaxChars) or kMaxChars
	local strNext
	if strCur == "" then
		strNext = strAdd
	elseif strCur:sub(-1) == "\n" then
		strNext = strCur .. strAdd
	else
		strNext = strCur .. "\n" .. strAdd
	end
	if Utf8Len(strNext) > nLimit then
		return nil, "Not enough space remaining to insert coordinates (" .. tostring(nLimit) .. " char limit)."
	end
	return strNext, nil
end

local function FormatLocChatMessage(tSnap)
	if type(tSnap) ~= "table" then return "[Loc] Location unavailable." end
	local strZone = FormatZoneLabel(tSnap)
	local strPlayer = FormatPlayerCoordSnippet(tSnap)
	local strTarget = FormatTargetCoordSnippet(tSnap)
	local tParts = {}
	if strZone ~= "" then tParts[#tParts + 1] = strZone end
	if strPlayer then
		tParts[#tParts + 1] = strPlayer
	elseif not strTarget and strZone ~= "" then
		tParts[#tParts + 1] = "Position unavailable"
	end
	if strTarget then tParts[#tParts + 1] = strTarget end
	if #tParts == 0 then return "[Loc] Location unavailable." end
	return "[Loc] " .. table.concat(tParts, " | ")
end

-- Exposed for tests run outside the client.
NexusBugReport.JsonEncode = JsonEncode
NexusBugReport.JsonDecode = JsonDecode
NexusBugReport.SplitChunks = SplitChunks
NexusBugReport.IsBugiChatLine = IsBugiChatLine
NexusBugReport.IsPlaceChatLine = IsPlaceChatLine
NexusBugReport.ParseBugiLine = ParseBugiLine
NexusBugReport.ParsePlaceLine = ParsePlaceLine
NexusBugReport.ParseQaAccessLine = ParseQaAccessLine
NexusBugReport.ParsePlacementAccessLine = ParsePlacementAccessLine
NexusBugReport.NewBugiAssembler = NewBugiAssembler
NexusBugReport.ReassembleBugiLine = ReassembleBugiLine
NexusBugReport.ShouldSuppressChatMessage = ShouldSuppressChatMessage
NexusBugReport.FormatStatusLabel = FormatStatusLabel
NexusBugReport.EstimateWrappedHeight = EstimateWrappedHeight
NexusBugReport.FormatPlaceNudgeCommand = FormatPlaceNudgeCommand
NexusBugReport.FormatPlaceScaleCommand = FormatPlaceScaleCommand
NexusBugReport.FormatPlaceTiltCommand = FormatPlaceTiltCommand
NexusBugReport.TargetSupports3DTilt = TargetSupports3DTilt
NexusBugReport.HasPlaceScaleChange = HasPlaceScaleChange
NexusBugReport.HasPlaceTiltChange = HasPlaceTiltChange
NexusBugReport.HasPlaceEmoteChange = HasPlaceEmoteChange
NexusBugReport.ResolvePlaceSubmitAction = ResolvePlaceSubmitAction
NexusBugReport.SanitizePlaceNote = SanitizePlaceNote
NexusBugReport.FormatPlacePatrolAddCommand = FormatPlacePatrolAddCommand
NexusBugReport.FormatCoordNum = FormatCoordNum
NexusBugReport.FormatCoordsXYZ = FormatCoordsXYZ
NexusBugReport.FormatZoneLabel = FormatZoneLabel
NexusBugReport.FormatLocationReadout = FormatLocationReadout
NexusBugReport.FormatPlayerCoordSnippet = FormatPlayerCoordSnippet
NexusBugReport.FormatTargetCoordSnippet = FormatTargetCoordSnippet
NexusBugReport.AppendCoordSnippet = AppendCoordSnippet
NexusBugReport.FormatLocChatMessage = FormatLocChatMessage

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
	if Apollo.LoadSprites then Apollo.LoadSprites("NexusPrecisionSprites.xml") end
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
	self.bGuideRouting = false
	self.nHelloAttempts = 0
	self.bPlacementAllowed = false
	self.bPlacementHelloAcked = false
	self.nPlaceHelloAttempts = 0
	self.timerPlaceHello = nil
	self.timerPlaceSubmit = nil
	self.bPlaceSlashPending = false
	self.bPlaceSlashNotified = false
	self.bPlaceSubmitPending = false
	self.tPlaceTarget = nil
	self.nPlaceStep = 0.5
	self.bPlaceFlagDup = false
	self.fPlaceLastCmdAt = nil
	self.tTicketRowForms = {}
	self.tCommentForms = {}
	self.tQuestRowForms = {}
	self.timerCoords = nil
	self.strLastCoordsReadout = nil
	self.strLastTargetInfo = nil
	self.strLastPosBtnTip = nil
	self.strLastTargetBtnTip = nil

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
	self.wndReportFields = self.wndMain:FindChild("ReportFields")
	self.wndTicketsPanel = self.wndMain:FindChild("MyTicketsPanel")

	-- New Report controls
	self.wndDescriptionLabel = self.wndMain:FindChild("DescriptionLabel")
	self.wndDescription = self.wndMain:FindChild("Description")
	self.wndCoordsReadout = self.wndMain:FindChild("CoordsReadout")
	self.wndInsertPosBtn = self.wndMain:FindChild("InsertPosBtn")
	self.wndInsertTargetBtn = self.wndMain:FindChild("InsertTargetBtn")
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
	self.wndReplyCoordsReadout = self.wndMain:FindChild("ReplyCoordsReadout")
	self.wndReplyInsertPosBtn = self.wndMain:FindChild("ReplyInsertPosBtn")
	self.wndReplyInsertTargetBtn = self.wndMain:FindChild("ReplyInsertTargetBtn")
	self.wndWithdrawBtn = self.wndMain:FindChild("WithdrawBtn")
	self.wndWithdrawConfirm = self.wndMain:FindChild("WithdrawConfirm")
	self.wndWithdrawPrompt = self.wndMain:FindChild("WithdrawPrompt")
	self.wndReplyBox = self.wndMain:FindChild("ReplyBox")
	self.wndReplyCounter = self.wndMain:FindChild("ReplyCounter")
	self.wndReplyStatus = self.wndMain:FindChild("ReplyStatus")
	self.wndSendReplyBtn = self.wndMain:FindChild("SendReplyBtn")
	self.wndReplyClosedNotice = self.wndMain:FindChild("ReplyClosedNotice")
	if self.wndReplyBox then self.wndReplyBox:SetMaxTextLength(kReplyMaxChars) end

	self.wndReportTools = self.wndMain:FindChild("ReportToolsPanel")
	self.wndReplyScreenshot = self.wndMain:FindChild("ReplyScreenshot")
	self.wndAttachScreenshot = self.wndMain:FindChild("AttachScreenshotBtn")
	if self.wndAttachScreenshot then
		self.wndAttachScreenshot:SetCheck(false)
		self.wndAttachScreenshot:Show(false)
	end
	self.wndRetestSection = self.wndMain:FindChild("RetestSection")
	self.wndRetestCard = self.wndMain:FindChild("RetestCard")
	self.wndConfirmedFixed = self.wndMain:FindChild("ConfirmedFixedBtn")
	self.wndStillBroken = self.wndMain:FindChild("StillBrokenBtn")
	self.wndRetestGoto = self.wndMain:FindChild("RetestGotoBtn")

	-- Floating HUD notification toast
	self.wndToast = Apollo.LoadForm(self.xmlDoc, "NexusBugNotifyToast", nil, self)
	if self.wndToast then
		self.wndToast:Show(false, true)
		self.wndToastText = self.wndToast:FindChild("ToastText")
	end

	-- Trusted Tester Placement Mode (strictly hidden unless [NA-PLACE] hello {"allowed":true})
	self.wndPlacementBtn = self.wndMain:FindChild("PlacementModeBtn")
	if self.wndPlacementBtn then self.wndPlacementBtn:Show(false, true) end
	self:InitPlacementForm()

	Apollo.RegisterSlashCommand("bug", "OnSlash", self)
	Apollo.RegisterSlashCommand("bugreport", "OnSlash", self)
	Apollo.RegisterSlashCommand("bugs", "OnSlashTickets", self)
	Apollo.RegisterSlashCommand("tickets", "OnSlashTickets", self)
	Apollo.RegisterSlashCommand("coords", "OnSlashLoc", self)
	Apollo.RegisterSlashCommand("bugloc", "OnSlashLoc", self)
	Apollo.RegisterSlashCommand("place", "OnSlashPlace", self)
	Apollo.RegisterEventHandler("NexusBugReport_Toggle", "OnSlash", self)
	Apollo.RegisterEventHandler("TargetUnitChanged", "OnTargetChanged", self)
	Apollo.RegisterEventHandler("InterfaceMenuListHasLoaded", "OnInterfaceMenuListHasLoaded", self)
	Apollo.RegisterSlashCommand("bugdebug", "OnSlashBugDebug", self)
	self:OnInterfaceMenuListHasLoaded()
	self:EnsureChatLogHook()
	self:EnsureStockBugHooks()
	self:ScheduleHello()
	self:SchedulePlaceHello()
end

function NexusBugReport:OnInterfaceMenuListHasLoaded()
	Event_FireGenericEvent("InterfaceMenuList_NewAddOn", "Report a Bug",
		{ "NexusBugReport_Toggle", "", "Icon_Windows32_UI_CRB_InterfaceMenu_SupportTicket" })
end

-- Stock "Report Bug" takeover. The stock window is a top-level window named ReportBugDialog (not owned by any addon
-- we can reach, and its WindowShow event is not delivered to us), so a single 0.2 s timer polls IsShown() on it. When
-- shown we hide it and open ours. Missing window = no-op. State is exposed as NexusBugReport_StockHooks and /bugdebug.
local kStrStockBugWindow = "ReportBugDialog"
local knStockPollSeconds = 0.2

-- Opens our window (never toggles it shut: a button click means "show me").
function NexusBugReport:OpenFromStock()
	if self.wndMain == nil then return end
	if self.wndMain:IsShown() then
		pcall(function() self.wndMain:ToFront() end)
	else
		self:OpenWindow("new")
	end
end

function NexusBugReport:OnSlashBugDebug()
	local t = _G.NexusBugReport_StockHooks or {}
	local strLine = string.format("[NexusBugReport] stock dialog watch: %s, redirects=%d",
		t.dialog and "attached" or "not found", t.redirects or 0)
	if type(_G.Print) == "function" then pcall(_G.Print, strLine) end
	return strLine
end

function NexusBugReport:FindStockBugDialog()
	local tRec = _G.NexusBugReport_StockHooks
	if type(tRec) ~= "table" then
		tRec = { dialog = false, redirects = 0 }
		_G.NexusBugReport_StockHooks = tRec
	end
	local wnd = self.wndStockBug
	local bValid = false
	if wnd ~= nil then
		local ok, v = pcall(function() return wnd:IsValid() end)
		bValid = ok and v and true or false
	end
	if not bValid then
		self.wndStockBug = nil
		local ok, found = pcall(function() return Apollo.FindWindowByName(kStrStockBugWindow) end)
		if ok and found ~= nil then self.wndStockBug = found end
	end
	tRec.dialog = self.wndStockBug ~= nil
	return self.wndStockBug
end

function NexusBugReport:OnStockBugPoll()
	pcall(function()
		local wnd = self:FindStockBugDialog()
		if wnd == nil then return end
		if wnd:IsShown() then
			wnd:Close()
			local tRec = _G.NexusBugReport_StockHooks
			tRec.redirects = (tRec.redirects or 0) + 1
			self:OpenFromStock()
		end
	end)
end

-- Idempotent: call on load and every world entry. The timer is created once.
function NexusBugReport:EnsureStockBugHooks()
	pcall(function()
		self:FindStockBugDialog()
		if self.timerStockBug == nil then
			self.timerStockBug = ApolloTimer.Create(knStockPollSeconds, true, "OnStockBugPoll", self)
		end
	end)
	return _G.NexusBugReport_StockHooks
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

function NexusBugReport:SchedulePlaceHello()
	if self.bPlacementHelloAcked then return end
	if self.timerPlaceHello then self.timerPlaceHello:Stop() self.timerPlaceHello = nil end
	self.timerPlaceHello = ApolloTimer.Create(0.9, false, "TrySendPlaceHello", self)
end

function NexusBugReport:OnWorldEntered()
	self:EnsureChatLogHook()
	self:EnsureStockBugHooks()
	MouseLook.Reset(self)
	self.bHelloAcked = false
	self.bGuideRouting = false
	self.nHelloAttempts = 0
	self.bTesterFeedback = false
	self.bQaAccess = false
	self.bTemplateCharactersAccess = false
	self.nPendingRetest = nil
	if self.timerRetest then self.timerRetest:Stop() self.timerRetest = nil end
	if self.timerSimilar then self.timerSimilar:Stop() self.timerSimilar = nil end
	self.bWaitingForSimilar = false
	self.bSendAfterSimilar = false
	if self.timerSimilarPost then self.timerSimilarPost:Stop() self.timerSimilarPost = nil end
	self.bSimilarPosting = false
	if self.tQueue then self:StopSending() end
	if self.tShotReport then self:CloseWindow() end
	self.bShotCaptured = false
	self.bShotRequested = false
	if self.wndAttachScreenshot then
		self.wndAttachScreenshot:SetCheck(false)
		self.wndAttachScreenshot:Show(false)
	end
	self.tReportTools = nil
	self:ResetReplyScreenshot()
	if self.wndRetestGoto then self.wndRetestGoto:Show(false) end
	self:ClearReportEvidence()
	self:ResetEvidenceResults()
	self:RefreshEvidence(false)
	self:StopCoordsTimer()
	self.strLastCoordsReadout = nil
	self.strLastTargetInfo = nil
	self.strLastPosBtnTip = nil
	self.strLastTargetBtnTip = nil
	self:ResetPlacementSessionState()
	self:ScheduleHello()
	self:SchedulePlaceHello()
end

function NexusBugReport:TrySendHandshake(strAckField, strAttemptsField, strTimerField, strCallback, strCommand, fRetrySec)
	if self[strAckField] then return end
	local ok, unitPlayer = pcall(GameLib.GetPlayerUnit)
	if ok and unitPlayer ~= nil then
		if (self[strAttemptsField] or 0) >= kHelloMaxAttempts then
			self[strTimerField] = nil
			return
		end
		self[strAttemptsField] = (self[strAttemptsField] or 0) + 1
		pcall(ChatSystemLib.Command, strCommand)
		if self[strAttemptsField] < kHelloMaxAttempts and not self[strAckField] then
			if self[strTimerField] then self[strTimerField]:Stop() end
			self[strTimerField] = ApolloTimer.Create(fRetrySec or kHelloRetrySec, false, strCallback, self)
		else
			self[strTimerField] = nil
		end
	else
		if self[strTimerField] then self[strTimerField]:Stop() end
		self[strTimerField] = ApolloTimer.Create(1.5, false, strCallback, self)
	end
end

function NexusBugReport:TrySendHello()
	self:TrySendHandshake("bHelloAcked", "nHelloAttempts", "timerHello", "TrySendHello", "/s !bugi hello", kHelloRetrySec)
end

function NexusBugReport:OnMouseLookTick()
	MouseLook.Tick(self)
end

function NexusBugReport:TrySendPlaceHello()
	self:TrySendHandshake("bPlacementHelloAcked", "nPlaceHelloAttempts", "timerPlaceHello", "TrySendPlaceHello", "/s !place hello", kHelloRetrySec)
end

-----------------------------------------------------------------------------------------------
-- Recording what a report may carry
-----------------------------------------------------------------------------------------------

local function Truncate(s, n)
	s = tostring(s or "")
	if Apollo.StringLength(s) > n then s = Apollo.StringSub(s, 1, n) end
	return s
end

-- A new report and a ticket reply can be awaiting different receipts at once.
-- The shared timeout is needed until both waits have ended.
function NexusBugReport:AwaitingReceipt()
	return self.fReplyUntil > 0 or self.fReplyAckUntil > 0
end

function NexusBugReport:ReleaseReplyTimerIfIdle()
	if self.timerReply and not self:AwaitingReceipt() then
		self.timerReply:Stop()
		self.timerReply = nil
	end
end

function NexusBugReport:OnChatMessage(channel, tMessage)
	pcall(function()
		if channel:GetType() ~= ChatSystemLib.ChatChannel_System then return end
		local strLine = ExtractChatText(tMessage)

		local bQaAccess, tQaData = ParseQaAccessLine(strLine)
		if bQaAccess ~= nil then
			self.bQaAccess = bQaAccess
			self.bTemplateCharactersAccess = bQaAccess and type(tQaData) == "table" and tQaData.template_characters == true or false
			if self.wndRetestGoto then self.wndRetestGoto:Show(self.bQaAccess) end
			return
		end
		local bPlaceAccess = ParsePlacementAccessLine(strLine)
		if bPlaceAccess ~= nil then
			if not bPlaceAccess and self.bPlacementAllowed then
				self.bPlacementAllowed = false
				self:UpdatePlacementGateUI()
				self:RefreshPlacementReadout()
				self:RefreshPlacementControls()
			end
			return
		end
		if IsBugiChatLine(strLine) then
			self:EnsureChatLogHook()
			local strKey, vData = ReassembleBugiLine(self.tBugiState, strLine)
			if strKey ~= nil then
				self:HandleBugiPayload(strKey, vData)
			end
			return
		end

		if IsPlaceChatLine(strLine) then
			self:EnsureChatLogHook()
			local strKind, vData = ParsePlaceLine(strLine)
			if strKind ~= nil and vData ~= nil then
				self:HandlePlacePayload(strKind, vData)
				self:ObservePlaceDragReply(strKind, vData)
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
			local strShown = strLine
			if bReceived then
				local strShotHint = self.bShotCaptured and " Screenshot saved. The launcher can attach it if signed in."
					or self.bShotRequested and " The launcher can attach a recent in-game screenshot if signed in."
					or " Add screenshots at nexusascension.com/account"
				strShown = strLine .. strShotHint
			end
			self:ShowStatus(strShown, bReceived)
			if bReceived then
				self.wndDescription:SetText("")
				self:UpdateCounter()
				self:ClearReportEvidence()
				if self.wndAttachScreenshot then self.wndAttachScreenshot:SetCheck(false) end
			end
			self.bShotCaptured = false
			self.bShotRequested = false
			self.fReplyUntil = 0
			self:ReleaseReplyTimerIfIdle()
		end
	end)
end

function NexusBugReport:HandleBugiPayload(strKey, vData)
	if type(vData) ~= "table" then return end
	if not self.bHelloAcked then
		self.bHelloAcked = true
		if self.timerHello then self.timerHello:Stop() self.timerHello = nil end
	end
	if strKey == "hello" then
		self.bGuideRouting = vData.guide == true
		if vData.mouselook == true then MouseLook.Enable(self) end
		self.bTesterFeedback = vData.tester_feedback == true
		if not self.bTesterFeedback then
			self:ClearReportEvidence()
			self:ResetReplyScreenshot()
		end
		self:RefreshEvidence(true)
	elseif strKey == "guide" then
		Event_FireGenericEvent("NexusGuide_Route", vData)
	elseif strKey == "mouselook" then
		MouseLook.OnReply(self, vData)
	elseif strKey == "tools" then
		self.tReportTools = vData
		if not self.bShowingSimilar then self:RenderNearbyNpcs() end
	elseif strKey == "pin" then
		if vData.ok and self.bWaitingForPin then
			self.bWaitingForPin = false
			self.bReportPinned = true
			self.tNearbyChoice = nil
			self:RefreshTarget()
			self:ReportToolStatus("Spot and facing pinned. You can move before sending.")
		end
	elseif strKey == "similar" then
		self:OnSimilarResults(vData)
	elseif strKey == "details" then
		self:OnSimilarPosted(vData)
	elseif strKey == "withdraw" then
		local id = tonumber(vData.id)
		if not id or self.nPendingWithdraw ~= id then return end
		if self.timerWithdraw then self.timerWithdraw:Stop() self.timerWithdraw = nil end
		self.nPendingWithdraw = nil
		local d = self.tCurrentDetail
		local ok = vData.ok == true and vData.status == "withdrawn"
		if d and d.id == id and self.nSelectedTicketId == id then
			if ok then
				d.status, d.can_reply, d.can_withdraw = "withdrawn", false, false
				d.note = "Withdrawn by reporter."
				if self.wndReplyBox then self.wndReplyBox:SetText("") end
				self:RenderTicketDetail(d)
			else
				self:UpdateWithdrawal()
			end
			self:ShowTicketsStatus(ok and "Report withdrawn." or "Could not withdraw this report. Refresh to check its status.", ok)
		else
			self:UpdateWithdrawal()
		end
		if ok then pcall(ChatSystemLib.Command, "/s !bugi list") end
	elseif strKey == "retest" then
		local nId = tonumber(vData.id) or self.nPendingRetest
		if self.nPendingRetest and self.nPendingRetest ~= nId then return end
		self.nPendingRetest = nil
		if self.timerRetest then self.timerRetest:Stop() self.timerRetest = nil end
		self:SetRetestButtonsEnabled(true)
		local strResult = vData.fixed == true and "Retest recorded: confirmed fixed." or "Retest recorded: still broken."
		local d = self.tCurrentDetail
		local bReopened = vData.status == "posted" or vData.status == "new"
		local bResolved = vData.status == "resolved"
		if vData.ok == true and nId and (bReopened or bResolved) then
			if d and d.id == nId then
				d.status = vData.status
				d.retest = nil
				d.can_reply = bReopened
				if bReopened then d.note = nil end
				self:RenderTicketDetail(d)
				pcall(ChatSystemLib.Command, string.format("/s !bugi show %d", nId))
			end
			pcall(ChatSystemLib.Command, "/s !bugi list")
			strResult = bResolved and "Fix verified. This ticket is closed." or "Ticket reopened. You can add more details."
		elseif vData.ok and d and d.id == nId and type(d.retest) == "table" then
			d.retest.last_fixed = vData.fixed
			self:RenderRetestCard(d.retest)
		end
		self:ShowTicketsStatus(vData.ok and strResult or "Could not record your retest. Refresh the ticket and try again.", vData.ok)
	elseif strKey == "list" then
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
		self:ReleaseReplyTimerIfIdle()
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

function NexusBugReport:ReadUnitCoords(unit)
	local ok, tPos = pcall(function()
		if unit == nil or type(unit.GetPosition) ~= "function" then return nil end
		local p = unit:GetPosition()
		if type(p) ~= "table" then return nil end
		if not FormatCoordNum(p.x) or not FormatCoordNum(p.y) or not FormatCoordNum(p.z) then
			return nil
		end
		return { x = p.x, y = p.y, z = p.z }
	end)
	return ok and tPos or nil
end

function NexusBugReport:ReadZoneContext()
	local tCtx = { zone_name = nil, zone_id = nil, world_id = nil }
	pcall(function()
		if not GameLib then return end
		if GameLib.GetCurrentZoneId then
			local okZ, vZ = pcall(GameLib.GetCurrentZoneId)
			if okZ and type(vZ) == "number" and vZ > 0 then
				tCtx.zone_id = vZ
			end
		end
		if GameLib.GetCurrentWorldId then
			local okW, vW = pcall(GameLib.GetCurrentWorldId)
			if okW and type(vW) == "number" and vW > 0 then
				tCtx.world_id = vW
			end
		end
		if GameLib.GetCurrentZoneMap then
			local okM, tMap = pcall(GameLib.GetCurrentZoneMap)
			if okM and type(tMap) == "table" then
				local strName = TrimText(tMap.strName or "")
				if strName ~= "" then
					tCtx.zone_name = strName
				end
				if not tCtx.zone_id then
					local vMapId = tMap.id or tMap.nParentZoneId
					if type(vMapId) == "number" and vMapId > 0 then
						tCtx.zone_id = vMapId
					end
				end
			end
		end
		if not tCtx.zone_name and GameLib.GetCurrentZoneName then
			local okN, strN = pcall(GameLib.GetCurrentZoneName)
			if okN and type(strN) == "string" then
				local strClean = TrimText(strN)
				if strClean ~= "" then tCtx.zone_name = strClean end
			end
		end
	end)
	return tCtx
end

function NexusBugReport:ReadLocationSnapshot()
	local tCtx = self:ReadZoneContext()
	local tSnap = {
		zone_name = tCtx.zone_name,
		zone_id = tCtx.zone_id,
		world_id = tCtx.world_id,
		player = nil,
		target = nil,
	}
	pcall(function()
		if not GameLib or not GameLib.GetPlayerUnit then return end
		local unitPlayer = GameLib.GetPlayerUnit()
		if unitPlayer == nil then return end
		tSnap.player = self:ReadUnitCoords(unitPlayer)
		local unitTarget = unitPlayer.GetTarget and unitPlayer:GetTarget() or nil
		if unitTarget ~= nil then
			local tPos = self:ReadUnitCoords(unitTarget)
			local strType = unitTarget.GetType and unitTarget:GetType() or nil
			local bPlayer = (strType == "Player")
			local strName = bPlayer and "Player" or TrimText(unitTarget.GetName and unitTarget:GetName() or "")
			if strName == "" then strName = "Target" end
			local nCreatureId = nil
			if not bPlayer and unitTarget.GetCreatureId then
				local okId, vId = pcall(unitTarget.GetCreatureId, unitTarget)
				if okId and type(vId) == "number" and vId > 0 then
					nCreatureId = vId
				end
			end
			tSnap.target = {
				name = strName,
				creature_id = nCreatureId,
				is_player = bPlayer,
				pos = tPos,
			}
		end
	end)
	return tSnap
end

function NexusBugReport:TargetText()
	local ok, strText = pcall(function()
		local unitPlayer = GameLib.GetPlayerUnit()
		local u = unitPlayer and unitPlayer:GetTarget()
		if not u then return "No target: target the NPC first if the bug is about one." end
		local strCoords = FormatCoordsXYZ(self:ReadUnitCoords(u))
		local strCoordLine = strCoords and ("\nXYZ: " .. strCoords) or ""
		if u:GetType() == "Player" then
			return "Target: another player" .. strCoordLine
		end
		local strName = u:GetName() or "?"
		local nId
		if u.GetCreatureId then nId = u:GetCreatureId() end
		if nId then
			return "Target: " .. strName .. " (NPC " .. nId .. ")" .. strCoordLine
		end
		if strCoords then
			return "Target: " .. strName .. strCoordLine
		end
		return "Target: " .. strName .. " (NPC id not shown by this client; the server reports it)"
	end)
	return ok and strText or "Target: unknown"
end

function NexusBugReport:IncludeTarget()
	return self.wndIncludeTarget == nil or self.wndIncludeTarget:IsChecked()
end

function NexusBugReport:RefreshTarget()
	if not self.wndTargetInfo then return end
	local strTarget = self:TargetText()
	if self.bReportPinned then strTarget = "Pinned spot and facing" end
	if self.tNearbyChoice then strTarget = "Nearby NPC: " .. self:NearbyLabel(self.tNearbyChoice) end
	if self.bUseDisconnect then strTarget = strTarget .. " + last disconnect" end
	if strTarget ~= self.strLastTargetInfo then
		self.strLastTargetInfo = strTarget
		self.wndTargetInfo:SetText(strTarget)
	end
end

function NexusBugReport:StartCoordsTimer()
	if self.timerCoords == nil then
		self.timerCoords = ApolloTimer.Create(kCoordsRefreshSec, true, "OnCoordsTick", self)
	end
end

function NexusBugReport:StopCoordsTimer()
	if self.timerCoords ~= nil then
		self.timerCoords:Stop()
		self.timerCoords = nil
	end
end

function NexusBugReport:OnCoordsTick()
	if not self.wndMain or not self.wndMain:IsShown() then
		self:StopCoordsTimer()
		return
	end
	self:RefreshCoords()
end

function NexusBugReport:RefreshCoords(tSnapOverride)
	local tSnap = tSnapOverride or self:ReadLocationSnapshot()
	local strReadout = FormatLocationReadout(tSnap)
	if strReadout ~= self.strLastCoordsReadout then
		self.strLastCoordsReadout = strReadout
		if self.wndCoordsReadout then
			self.wndCoordsReadout:SetText(strReadout)
			self.wndCoordsReadout:SetTooltip(strReadout .. "\nClick and press Ctrl+C to copy.")
		end
		if self.wndReplyCoordsReadout then self.wndReplyCoordsReadout:SetText(strReadout) end
	end

	local strPlayerSnippet = FormatPlayerCoordSnippet(tSnap)
	local bHasPlayer = (strPlayerSnippet ~= nil)
	if self.wndInsertPosBtn then self.wndInsertPosBtn:Enable(bHasPlayer) end
	if self.wndReplyInsertPosBtn then self.wndReplyInsertPosBtn:Enable(bHasPlayer) end
	local strPosTip = bHasPlayer
		and ("Insert player coordinates: " .. strPlayerSnippet .. " (click again as you move to record multiple waypoints)")
		or "Player position is currently unavailable."
	if strPosTip ~= self.strLastPosBtnTip then
		self.strLastPosBtnTip = strPosTip
		if self.wndInsertPosBtn and self.wndInsertPosBtn.SetTooltip then self.wndInsertPosBtn:SetTooltip(strPosTip) end
		if self.wndReplyInsertPosBtn and self.wndReplyInsertPosBtn.SetTooltip then self.wndReplyInsertPosBtn:SetTooltip(strPosTip) end
	end

	local strTargetSnippet = FormatTargetCoordSnippet(tSnap)
	local bHasTarget = (strTargetSnippet ~= nil)
	if self.wndInsertTargetBtn then self.wndInsertTargetBtn:Enable(bHasTarget) end
	if self.wndReplyInsertTargetBtn then self.wndReplyInsertTargetBtn:Enable(bHasTarget) end
	local strTargetTip = bHasTarget
		and ("Insert target coordinates: " .. strTargetSnippet .. " (click again as the target moves)")
		or "Target an NPC or unit to insert its X, Y, Z coordinates."
	if strTargetTip ~= self.strLastTargetBtnTip then
		self.strLastTargetBtnTip = strTargetTip
		if self.wndInsertTargetBtn and self.wndInsertTargetBtn.SetTooltip then self.wndInsertTargetBtn:SetTooltip(strTargetTip) end
		if self.wndReplyInsertTargetBtn and self.wndReplyInsertTargetBtn.SetTooltip then self.wndReplyInsertTargetBtn:SetTooltip(strTargetTip) end
	end

	self:RefreshTarget()
	return tSnap
end

function NexusBugReport:InsertCoordsIntoBox(wndBox, nMaxChars, bTarget, fnUpdateCounter, fnShowStatus)
	if not wndBox then return false end
	local tSnap = self:RefreshCoords()
	local strSnippet
	if bTarget then
		strSnippet = FormatTargetCoordSnippet(tSnap)
	else
		strSnippet = FormatPlayerCoordSnippet(tSnap)
	end
	if not strSnippet then
		if fnShowStatus then
			fnShowStatus(self, bTarget and "No target with coordinates selected." or "Player position is unavailable.", false)
		end
		return false
	end
	local strNext, strErr = AppendCoordSnippet(wndBox:GetText() or "", strSnippet, nMaxChars)
	if not strNext then
		if fnShowStatus then fnShowStatus(self, strErr, false) end
		return false
	end
	wndBox:SetText(strNext)
	if fnUpdateCounter then fnUpdateCounter(self) end
	pcall(function()
		wndBox:SetFocus()
		if wndBox.SetSel then
			local nEnd = Apollo.StringLength(strNext)
			wndBox:SetSel(nEnd, nEnd)
		end
	end)
	if fnShowStatus then
		fnShowStatus(self, "Inserted " .. strSnippet, true)
	end
	return true
end

function NexusBugReport:OnInsertPlayerCoords()
	return self:InsertCoordsIntoBox(self.wndDescription, kMaxChars, false, self.UpdateCounter, self.ShowStatus)
end

function NexusBugReport:OnInsertTargetCoords()
	return self:InsertCoordsIntoBox(self.wndDescription, kMaxChars, true, self.UpdateCounter, self.ShowStatus)
end

function NexusBugReport:OnInsertReplyPlayerCoords()
	return self:InsertCoordsIntoBox(self.wndReplyBox, kReplyMaxChars, false, self.UpdateReplyCounter, self.ShowReplyStatus)
end

function NexusBugReport:OnInsertReplyTargetCoords()
	return self:InsertCoordsIntoBox(self.wndReplyBox, kReplyMaxChars, true, self.UpdateReplyCounter, self.ShowReplyStatus)
end

function NexusBugReport:OnSlashLoc()
	local tSnap = self:ReadLocationSnapshot()
	local strLine = FormatLocChatMessage(tSnap)
	local bPosted = false
	if ChatSystemLib and type(ChatSystemLib.PostOnChannel) == "function" and ChatSystemLib.ChatChannel_System ~= nil then
		local ok = pcall(ChatSystemLib.PostOnChannel, ChatSystemLib.ChatChannel_System, strLine, "")
		if ok then bPosted = true end
	end
	if not bPosted and type(_G.Print) == "function" then
		pcall(_G.Print, strLine)
	end
	return strLine
end

function NexusBugReport:OnTargetChanged()
	if self.wndMain and self.wndMain:IsShown() then
		self:RefreshCoords()
	end
end

local function MatchToolLabel(tItem)
	local strType = ktCategories[tItem.cat] or "Bug"
	local strState = tItem.status == "fixed" and "recently fixed" or "open"
	local strSummary = type(tItem.summary) == "string" and tItem.summary or ""
	local strAction = tItem.status == "fixed" and "" or "  •  Add my details"
	return string.format("Issue #%d  •  %s  •  %s%s%s", tonumber(tItem.issue) or 0, strType, strState,
		strSummary ~= "" and ("  •  " .. strSummary) or "", strAction)
end

function NexusBugReport:ClearReportEvidence()
	if self.wndAttachScreenshot then self.wndAttachScreenshot:SetCheck(false) end
	self:OnScreenshotToggle()
	self.bReportPinned = false
	self.bWaitingForPin = false
	self.bUseDisconnect = false
	self.tNearbyChoice = nil
	self:RefreshTarget()
end

function NexusBugReport:OnClearReportEvidence()
	self:ClearReportEvidence()
	self:ReportToolStatus("Selected evidence cleared.")
end

function NexusBugReport:ReportToolStatus(strText)
	if not self.wndReportTools then return end
	local wnd = self.wndReportTools:FindChild("ReportToolsStatus")
	if wnd then wnd:SetText(strText) wnd:SetTooltip(strText) end
end

function NexusBugReport:OnScreenshotToggle()
	local button = self.wndAttachScreenshot
	if not button then return end
	local label = type(GameLib.TakeScreenshot) == "function" and "Screenshot" or "Recent shot"
	button:SetText(label .. (button:IsChecked() and ": On" or ": Off"))
end

-- Evidence occupies the lower part of the form. Ordinary realms keep the
-- full-sized editor. Fetch nearby units only when the report is actually open.
function NexusBugReport:RefreshEvidence(fetch)
	if not self.wndReportTools then return end
	local show = self.bTesterFeedback == true and self.strActiveTab == "new"
	self.wndReportTools:Show(show, true)
	self.wndReportFields:Show(true, true)
	self.wndAttachScreenshot:Show(show)
	self:OnScreenshotToggle()
	self:UpdateCategoryLayout()
	if fetch and show and self.wndMain:IsShown() then
		self.wndReportTools:FindChild("DisconnectBtn"):Enable(false)
		self:OnRefreshNearby()
	end
end

function NexusBugReport:ResetEvidenceResults()
	self.bSendAfterSimilar = false
	self.bShowingSimilar = false
	if self.wndReportTools and self.tReportToolRows then
		self:RenderReportToolRows({}, "npc")
		self:ReportToolStatus("")
	end
end

function NexusBugReport:OnRefreshNearby()
	if not self.bTesterFeedback then return end
	self.bShowingSimilar = false
	self:RenderReportToolRows({}, "npc")
	self:ReportToolStatus("Looking for nearby NPCs…")
	pcall(ChatSystemLib.Command, "/s !bugi tools")
end

function NexusBugReport:NearbyLabel(tItem)
	local strName = type(tItem.name) == "string" and tItem.name or "NPC"
	local strSpawn = tonumber(tItem.spawn) and string.format(" · s%07d", tItem.spawn) or ""
	return string.format("%s (#%d, %dm%s)", strName, tonumber(tItem.creature) or 0, tonumber(tItem.metres) or 0, strSpawn)
end

function NexusBugReport:RenderReportToolRows(tItems, strMode)
	if not self.wndReportTools then return end
	local wndList = self.wndReportTools:FindChild("ReportToolsList")
	if not wndList then return end
	for _, wnd in ipairs(self.tReportToolRows or {}) do wnd:Destroy() end
	self.tReportToolRows = {}
	local wndSendNew = self.wndReportTools:FindChild("SendNewInsteadBtn")
	if wndSendNew then wndSendNew:Show(strMode == "similar") end
	for _, tItem in ipairs(tItems) do
		local wnd = Apollo.LoadForm(self.xmlDoc, "ReportToolsRow", wndList, self)
		if wnd then
			local nTop = #self.tReportToolRows * 28
			wnd:SetAnchorOffsets(0, nTop, -18, nTop + 28)
			local btn = wnd:FindChild("ToolRowBtn")
			if btn then
				btn:SetText(strMode == "npc" and self:NearbyLabel(tItem) or MatchToolLabel(tItem))
				btn:SetData({ mode = strMode, item = tItem })
				btn:Enable(strMode == "npc" or tItem.status ~= "fixed")
			end
			self.tReportToolRows[#self.tReportToolRows + 1] = wnd
		end
	end
	wndList:ArrangeChildrenVert()
end

function NexusBugReport:RenderNearbyNpcs()
	if not self.wndReportTools or not self.wndReportTools:IsShown() then return end
	local t = self.tReportTools or {}
	local tItems = t.items or {}
	local wndDisconnect = self.wndReportTools:FindChild("DisconnectBtn")
	if wndDisconnect then wndDisconnect:Enable(t.has_disconnect == true) end
	self:RenderReportToolRows(tItems, "npc")
	self:ReportToolStatus(#tItems == 0 and "No nearby NPCs found." or "Choose an NPC to include it in your report.")
end

function NexusBugReport:OnPinSpot()
	self.bWaitingForPin = true
	self:ReportToolStatus("Pinning your current position and facing…")
	pcall(ChatSystemLib.Command, "/s !bugi pin")
end

function NexusBugReport:OnUseDisconnect()
	if not self.tReportTools or not self.tReportTools.has_disconnect then return end
	self.bUseDisconnect = not self.bUseDisconnect
	self:RefreshTarget()
	local strReason = self.tReportTools.disconnect_reason or "Connection ended"
	local strZone = self.tReportTools.disconnect_zone
	if type(strZone) == "string" then strReason = strReason .. " in " .. strZone end
	self:ReportToolStatus(self.bUseDisconnect and ("Last disconnect attached. " .. strReason .. ".") or "Last disconnect removed.")
end

function NexusBugReport:FindSimilar(bThenSend)
	if self.bWaitingForSimilar or self.bSimilarPosting or self.tQueue then return end
	if self.bReportPinned or (not self.tNearbyChoice and not self:IncludeTarget()) then
		if bThenSend then self:SendReport() else self:ReportToolStatus("Choose a target or nearby NPC first. Clear any pinned position.") end
		return
	end
	self.bSendAfterSimilar = bThenSend
	self.bWaitingForSimilar = true
	self:ReportToolStatus("Checking for similar tickets…")
	if bThenSend then self:ShowStatus("Checking for similar tickets…", true) end
	local nUnit = self.tNearbyChoice and tonumber(self.tNearbyChoice.unit)
	pcall(ChatSystemLib.Command, nUnit and string.format("/s !bugi similar %d", nUnit) or "/s !bugi similar")
	self.timerSimilar = ApolloTimer.Create(3, false, "OnSimilarTimeout", self)
end

function NexusBugReport:OnFindSimilar()
	self:FindSimilar(false)
end

function NexusBugReport:OnSimilarTimeout()
	self:OnSimilarResults({ok = false})
end

function NexusBugReport:OnSimilarResults(t)
	if not self.bWaitingForSimilar then return end
	if self.timerSimilar then self.timerSimilar:Stop() self.timerSimilar = nil end
	local bThenSend = self.bSendAfterSimilar
	self.bWaitingForSimilar = false
	self.bSendAfterSimilar = false
	local tItems = t.ok and t.items or {}
	if bThenSend and #tItems == 0 and self.wndMain and self.wndMain:IsShown() and self.strActiveTab == "new" then
		self:SendReport()
		return
	end
	if not self.wndReportTools or not self.wndMain or not self.wndMain:IsShown() or self.strActiveTab ~= "new" then return end
	self.bShowingSimilar = true
	if not self.wndReportTools:IsShown() then return end
	self:RenderReportToolRows(tItems, "similar")
	self:ReportToolStatus(not t.ok and "Similar tickets are unavailable right now."
		or #tItems == 0 and "No matching tickets for this NPC."
		or "Choose an open ticket to share your notes, or send a new report.")
end

function NexusBugReport:OnReportToolsPick(wndHandler)
	local t = wndHandler and wndHandler:GetData()
	if not t or self.tQueue or self.bSimilarPosting then return end
	if t.mode == "npc" then
		self.tNearbyChoice = t.item
		self.bReportPinned = false
		self.bWaitingForPin = false
		self:RefreshTarget()
		self:ReportToolStatus("Selected " .. self:NearbyLabel(t.item))
		return
	end
	if t.item.status == "fixed" then return end
	local strNotes = TrimText(self.wndDescription:GetText())
	local tLines, strProblem = self:BuildReplyLines(t.item.id, strNotes ~= "" and strNotes or "I encountered this too.", "details")
	if not tLines then self:ReportToolStatus(strProblem) return end
	self.tQueue = tLines
	self.nTotal = #tLines
	self.strQueueMode = "details"
	self.bSimilarPosting = true
	self:ReportToolStatus("Adding your written notes to this ticket…")
	self.timerSend = ApolloTimer.Create(kSendInterval, true, "OnSendTick", self)
end

function NexusBugReport:OnSimilarPosted(t)
	if not self.bSimilarPosting then return end
	self.bSimilarPosting = false
	if self.timerSimilarPost then self.timerSimilarPost:Stop() self.timerSimilarPost = nil end
	if t.ok then
		self.wndDescription:SetText("")
		self:UpdateCounter()
		self:ClearReportEvidence()
		self:ResetEvidenceResults()
		self:ShowStatus("Your notes were added to the existing ticket.", true)
	else
		self:ReportToolStatus("Could not add your notes. Check that the ticket is open and the NPC is still selected.")
	end
end

function NexusBugReport:OnSimilarPostTimeout()
	self:OnSimilarPosted({ok = false})
end

function NexusBugReport:OnSendNewInstead()
	if self.bSimilarPosting then return end
	self:ResetEvidenceResults()
	self:SendReport()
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
	self:UpdatePlacementGateUI()
	if not self.bHelloAcked then self:TrySendHello() end
	self.strLastCoordsReadout = nil
	self.strLastTargetInfo = nil
	self.wndMain:Invoke()
	if strTab == "tickets" then
		self:SwitchTab("tickets")
	else
		self:SwitchTab("new")
		self:UpdateCategoryLayout()
		self.wndDescription:SetFocus()
		self:UpdateCounter()
		self:ShowStatus("", true)
	end
	self:RefreshCoords()
	self:StartCoordsTimer()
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
	self:OnClearSearch()
	self:ResetReplyScreenshot()
	self:OnKeepReport()
	self.strActiveTab = strTab
	self:ResetEvidenceResults()
	local bTickets = (strTab == "tickets")
	self.wndMain:FindChild("DeskActive0"):Show(not bTickets)
	self.wndMain:FindChild("DeskActive1"):Show(bTickets)
	if self.wndCategoryList then self.wndCategoryList:Show(false) end
	if self.wndCategoryBtn then self.wndCategoryBtn:SetCheck(false) end
	if self.wndQuestList then self.wndQuestList:Show(false) end
	if self.wndQuestBtn then self.wndQuestBtn:SetCheck(false) end
	if self.wndTabNew then self.wndTabNew:SetCheck(not bTickets) end
	if self.wndTabTickets then self.wndTabTickets:SetCheck(bTickets) end
	if self.wndNewPanel then self.wndNewPanel:Show(not bTickets) end
	if self.wndTicketsPanel then self.wndTicketsPanel:Show(bTickets) end
	self:RefreshEvidence(true)
	if self.wndHeader then
		self.wndHeader:SetText(bTickets and "My Bug Tickets" or "Report a Bug")
	end
	if bTickets then
		self:ShowTicketListPane()
		self:FetchTicketList()
	end
	if self.wndMain and self.wndMain:IsShown() then
		self:RefreshCoords()
	end
end

function NexusBugReport:OnTabNewReport()
	self:SwitchTab("new")
end

function NexusBugReport:OnTabMyTickets()
	self:SwitchTab("tickets")
end

-- Invoke registers each InterruptControl form with the client. Only Close
-- removes that registration. WindowClosed handles both this path and Escape.
function NexusBugReport:CloseWindow()
	if not self.wndMain then return end
	-- Close ignores hidden windows. Undo the temporary screenshot hide
	-- synchronously if the capture is cancelled or the player changes worlds.
	if self.tShotReport and not self.wndMain:IsShown() then self.wndMain:Show(true, true) end
	self.wndMain:Close()
end

function NexusBugReport:OnMainWindowClosed()
	self:OnClearSearch()
	self:ResetReplyScreenshot()
	if self.timerCapture then self.timerCapture:Stop() self.timerCapture = nil end
	self.tShotReport = nil
	self:StopCoordsTimer()
	self:OnKeepReport()
	self:ResetEvidenceResults()
	if self.wndCategoryList then self.wndCategoryList:Show(false) end
	if self.wndCategoryBtn then self.wndCategoryBtn:SetCheck(false) end
	if self.wndQuestList then self.wndQuestList:Show(false) end
	if self.wndQuestBtn then self.wndQuestBtn:SetCheck(false) end
end

function NexusBugReport:ShowStatus(strText, bGood)
	self.wndStatus:SetText(strText or "")
	self.wndStatus:SetTooltip(strText or "")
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
			self.wndDescriptionLabel:SetAnchorOffsets(16, 108, -16, 130)
		else
			self.wndDescriptionLabel:SetAnchorOffsets(16, 74, -16, 96)
		end
	end
	local top = bQuest and 108 or 74
	self.wndCounter:SetAnchorOffsets(330, top, 448, top+22)
	local bottom = self.bTesterFeedback and -315 or -111
	self.wndDescription:SetAnchorOffsets(16, top+26, -16, bottom)
	self.wndMain:FindChild("CoordsBar"):SetAnchorOffsets(16, bottom+4, -16, bottom+34)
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
	if self.strQueueMode == "details" then self.bSimilarPosting = false end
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
	self:OnKeepReport()
	self.nSelectedTicketId = nil
	self.tCurrentDetail = nil
	self:ShowReplyStatus("", true)
	self:ShowTicketListPane()
end

function NexusBugReport:RenderTicketDetail(d)
	if not self.wndTicketDetail or not self.xmlDoc then return end
	self:ResetReplyScreenshot()
	self.wndReplyScreenshot:Show(self.bTesterFeedback == true and d.can_reply == true)
	self.wndReplyScreenshot:Enable(true)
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
	local nDescH = EstimateWrappedHeight(d.desc or "", 48, 17, 42)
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
			local nNoteH = EstimateWrappedHeight(strNote, 48, 17, 26)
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
			wndAuth:SetText(bTeam and "Nexus Ascension Team" or (c.author == "other_player" and "Player" or "You"))
			wndAuth:SetTextColor(ApolloColor.new(bTeam and "ffffd166" or "UI_TextHoloTitle"))
		end
		if wndTime then
			wndTime:SetText(FormatTimestamp(c.at))
		end
		if wndBody then
			local text = (c.body or ""):gsub(" %[ticket%-screenshot:%d+%]", "  •  Screenshot requested")
				:gsub(" %[ticket%-print:%d+%]", "  •  Screenshot requested")
			wndBody:SetText(text)
			wndBody:SetTextColor(ApolloColor.new(bTeam and "UI_TextHoloBodyHighlight" or "UI_TextHoloBody"))
		end
		local nBodyH = EstimateWrappedHeight(c.body or "", 44, 17, 22)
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
	self.nConfirmWithdraw = nil
	self:UpdateWithdrawal()
	local bRetest = type(d.retest) == "table"
	if self.wndReplyClosedNotice then self.wndReplyClosedNotice:Show(not bCanReply and not bRetest) end
	if self.wndRetestSection then self.wndRetestSection:Show(bRetest) end
	if bRetest then
		self:SetRetestButtonsEnabled(not self.nPendingRetest)
		self:RenderRetestCard(d.retest)
		pcall(ChatSystemLib.Command, "/s !qa-access")
	end
	self:UpdateReplyCounter()
	self:ShowReplyStatus("", true)
end

-- Only a realm that advertises withdrawal on this particular ticket can offer it.
-- Keep the confirmation bound to the displayed id even across refreshes and late replies.
function NexusBugReport:UpdateWithdrawal()
	local d = self.tCurrentDetail
	local open = d and d.id == self.nSelectedTicketId and d.can_reply == true
	local asking = open and self.nConfirmWithdraw == d.id
	local pending = open and self.nPendingWithdraw == d.id
	if self.wndWithdrawConfirm then self.wndWithdrawConfirm:Show(asking == true) end
	if self.wndReplySection then self.wndReplySection:Show(open == true and not asking and not pending) end
	if self.wndWithdrawBtn then
		self.wndWithdrawBtn:Show(open == true and d.can_withdraw == true)
		self.wndWithdrawBtn:Enable(not self.nPendingWithdraw)
	end
end

function NexusBugReport:OnWithdrawReport()
	local d = self.tCurrentDetail
	if not d or not d.can_withdraw or not d.can_reply or not d.id or d.id ~= self.nSelectedTicketId then return end
	if self.nPendingWithdraw then return end
	if self.tQueue or self:AwaitingReceipt() then
		self:ShowTicketsStatus("A report or reply is still sending. Try Withdraw again shortly.", false)
		return
	end
	self:ShowTicketsStatus("", true)
	self.nConfirmWithdraw = d.id
	self.wndWithdrawPrompt:SetText(string.format("Withdraw report #%d? It stays in your history and cannot be reopened.", d.id))
	self:UpdateWithdrawal()
end

function NexusBugReport:OnKeepReport()
	self.nConfirmWithdraw = nil
	self:UpdateWithdrawal()
end

function NexusBugReport:OnConfirmWithdraw()
	local id = self.nConfirmWithdraw
	local d = self.tCurrentDetail
	if not id or not d or d.id ~= id or id ~= self.nSelectedTicketId or not d.can_withdraw or not d.can_reply or self.nPendingWithdraw then return end
	self.nConfirmWithdraw = nil
	self.nPendingWithdraw = id
	self:UpdateWithdrawal()
	self:ShowTicketsStatus("Withdrawing report...", true)
	self.timerWithdraw = ApolloTimer.Create(kReplyWindow, false, "OnWithdrawTimeout", self)
	pcall(ChatSystemLib.Command, string.format("/s !bugi withdraw %d", id))
end

function NexusBugReport:OnWithdrawTimeout()
	self.timerWithdraw = nil
	local id = self.nPendingWithdraw
	self.nPendingWithdraw = nil
	self:UpdateWithdrawal()
	if id and self.nSelectedTicketId == id then
		self:ShowTicketsStatus("No withdrawal confirmation yet. Refresh the ticket to check.", false)
	end
end

function NexusBugReport:RenderRetestCard(t)
	if not self.wndRetestCard then return end
	local function name(v)
		return type(v) == "table" and type(v.name) == "string" and v.name or nil
	end
	local tParts = {}
	for _, value in ipairs({ t.zone or {}, t.faction or {}, t.path or {} }) do
		local strValue = name(value)
		if strValue and strValue ~= "" then tParts[#tParts + 1] = strValue end
	end
	local strInfo = table.concat(tParts, "  •  ")
	local nQuest = tonumber(t.quest_id)
	if nQuest then
		local strQuest = type(t.quest_title) == "string" and t.quest_title or ("Quest #" .. nQuest)
		if tonumber(t.step) then strQuest = strQuest .. "  •  Step " .. t.step end
		local nHave, nNeed = tonumber(t.progress), tonumber(t.needed)
		if nHave and nNeed then strQuest = strQuest .. string.format(" (%d/%d)", nHave, nNeed) end
		strInfo = strInfo .. "\n" .. strQuest
	end
	if type(t.last_fixed) == "boolean" then
		strInfo = strInfo .. "\nLast retest: " .. (t.last_fixed and "confirmed fixed" or "still broken")
	end
	self.wndRetestCard:SetText(strInfo)
end

function NexusBugReport:SetRetestButtonsEnabled(bEnabled)
	if self.wndConfirmedFixed then self.wndConfirmedFixed:Enable(bEnabled) end
	if self.wndStillBroken then self.wndStillBroken:Enable(bEnabled) end
end

function NexusBugReport:Retest(bFixed)
	local t = self.tCurrentDetail
	if not t or type(t.retest) ~= "table" or not tonumber(t.id) or self.nPendingRetest then return end
	self.nPendingRetest = t.id
	self:SetRetestButtonsEnabled(false)
	self:ShowTicketsStatus("Sending your retest and a fresh snapshot…", true)
	pcall(ChatSystemLib.Command, string.format("/s !bugi retest %d %s", t.id, bFixed and "fixed" or "broken"))
	self.timerRetest = ApolloTimer.Create(kReplyWindow, false, "OnRetestTimeout", self)
end

function NexusBugReport:OnRetestTimeout()
	self.timerRetest = nil
	if not self.nPendingRetest then return end
	self.nPendingRetest = nil
	self:SetRetestButtonsEnabled(true)
	self:ShowTicketsStatus("No retest confirmation yet. Refresh the ticket to check.", false)
end

function NexusBugReport:OnConfirmFixed()
	self:Retest(true)
end

function NexusBugReport:OnStillBroken()
	self:Retest(false)
end

function NexusBugReport:OnRetestGoto()
	if self.bQaAccess and self.nSelectedTicketId then
		pcall(ChatSystemLib.Command, string.format("/s !qa goto ticket %d", self.nSelectedTicketId))
	end
end

function NexusBugReport:BuildReplyLines(nReportId, strBody, strKind)
	local strClean = TrimText(strBody)
	if strClean == "" then return nil, "Please write a reply first." end
	if Utf8Len(strClean) > kReplyMaxChars then
		return nil, "Replies are limited to " .. kReplyMaxChars .. " characters."
	end
	local strKey = string.format("r%d%04d", math.floor(GameLib.GetGameTime() or 0) % 100000, math.random(0, 9999))
	local nOverhead = #("/s !bugp " .. strKey .. " 192/192 ")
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
	local strCommand = strKind == "details" and "details" or "reply"
	tLines[#tLines + 1] = string.format("/s !bugi %s %d #%s", strCommand, tonumber(nReportId) or 0, strKey)
	return tLines
end

function NexusBugReport:ResetReplyScreenshot()
	if not self.wndReplyScreenshot then return end
	self.wndReplyScreenshot:SetCheck(false)
	self:OnReplyScreenshot()
end

function NexusBugReport:OnReplyScreenshot()
	local btn = self.wndReplyScreenshot
	if not btn then return end
	local on = btn:IsChecked()
	btn:SetText(on and "Screenshot on send: On" or "Attach new screenshot")
	if on then
		self:ShowReplyStatus(type(GameLib.TakeScreenshot) == "function" and "Capture on send. Enable launcher auto-attach."
			or "Press Print Screen within 5s after sending.", true)
	else
		self:ShowReplyStatus("", true)
	end
end

function NexusBugReport:OnSendReply()
	if self.tQueue or self.tShotReport or self.fReplyAckUntil > 0 then return end
	if not self.nSelectedTicketId then return end
	local strBody = TrimText(self.wndReplyBox and self.wndReplyBox:GetText() or "")
	if self.bTesterFeedback and self.wndReplyScreenshot:IsChecked() then
		local d = self.tCurrentDetail
		if not d or d.id ~= self.nSelectedTicketId or not d.can_reply or self.nPendingWithdraw or self.nConfirmWithdraw then return end
		if strBody == "" then strBody = "Screenshot update." end
		if Utf8Len(strBody) + #" [ticket-screenshot:0000000000]" > kReplyMaxChars then
			self:ShowReplyStatus("Leave 31 characters for the screenshot.", false)
			return
		end
		if type(GameLib.TakeScreenshot) ~= "function" then
			self:ResetReplyScreenshot()
			self:QueueTicketReply(d.id, strBody .. " [ticket-print:" .. os.time() .. "]")
			self:ShowTicketsStatus("Press Print Screen now for ticket #" .. d.id .. " (5 seconds).", true)
			self:PrintPlaceNotice("Press Print Screen now for ticket #" .. d.id .. " (5 seconds).")
			return
		end
		self.tShotReport = { ticket = d.id, body = strBody }
		self.wndMain:Show(false, true)
		self.timerCapture = ApolloTimer.Create(0.05, false, "OnCaptureReportScreenshot", self)
		return
	end
	self:QueueTicketReply(self.nSelectedTicketId, strBody)
end

function NexusBugReport:QueueTicketReply(ticket, strBody)
	if Apollo.StringLength(strBody) < 1 then
		self:ShowReplyStatus("Please enter a reply.", false)
		return
	end
	if Apollo.StringLength(strBody) > kReplyMaxChars then
		self:ShowReplyStatus("Replies are limited to " .. kReplyMaxChars .. " characters.", false)
		return
	end
	local tLines, strProblem = self:BuildReplyLines(ticket, strBody)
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
	if strPrefix and Utf8Len(strPrefix .. strClean) <= kMaxChars and strClean:sub(1, #strPrefix):lower() ~= strPrefix:lower() then
		strClean = strPrefix .. strClean
	end
	return strClean
end

NexusBugReport.FormatDescription = FormatDescription

-- The lines to send for one report: nil and a reason when it cannot be sent.
-- Emits "!bugp <key> <i>/<n> <chunk>" followed by "!bug [-notarget] #<key>" with no trailing text so
-- worldd extracts the full 8000-character description from the reassembled JSON document.
function NexusBugReport:BuildLines(strDescription, strCategory, tClient, bIncludeTarget, tQuest)
	local strKey = string.format("n%d%04d", math.floor(GameLib.GetGameTime() or 0) % 100000, math.random(0, 9999))
	-- the line is "/s !bugp <key> <i>/<n> <chunk>": reserve the worst case for the fraction
	local nOverhead = #("/s !bugp " .. strKey .. " 192/192 ")
	local nChunk = kLineMax - nOverhead

	local tDoc = {}
	for k, v in pairs(tClient or {}) do tDoc[k] = v end
	if not tDoc.addon then tDoc.addon = "NexusBugReport" end
	if not tDoc.version then tDoc.version = kAddonVersion end
	local tActiveQuest = (strCategory == "quest" and type(tQuest) == "table" and tQuest.id ~= nil) and tQuest or nil
	-- At the limit keep the player's full text. The quest id is sent separately.
	tDoc.description = FormatDescription(strDescription, strCategory, tActiveQuest)
	if Utf8Len(tDoc.description) > kMaxChars then return nil, "Reports are limited to " .. kMaxChars .. " characters." end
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

	local strPayload = JsonEncode(tDoc)
	local tChunks = SplitChunks(strPayload, nChunk)
	if (#strPayload > 65536 or #tChunks > kMaxChunks) and tDoc.lua_errors ~= nil then
		tDoc.lua_errors = nil
		strPayload = JsonEncode(tDoc)
		tChunks = SplitChunks(strPayload, nChunk)
	end
	if #strPayload > 65536 or #tChunks > kMaxChunks then return nil, "That report is too long to send." end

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
	if self.tQueue or self.bSimilarPosting or self.bWaitingForSimilar or self.tShotReport then return end
	local strDescription = TrimText(self.wndDescription:GetText() or "")
	if self.bTesterFeedback and Apollo.StringLength(strDescription) >= kMinChars then
		self:FindSimilar(true)
	else
		self:SendReport()
	end
end

function NexusBugReport:SendReport()
	if self.tQueue or self.bSimilarPosting or self.tShotReport then return end
	local strDescription = TrimText(self.wndDescription:GetText() or "")
	local nLen = Apollo.StringLength(strDescription)
	if nLen < kMinChars then
		self:ShowStatus("Please describe the problem in at least " .. kMinChars .. " characters.", false)
		return
	end
	local tQuest = (self.strCategory == "quest") and self.tSelectedQuest or nil
	local tClient = self:GatherClient()
	if self.bReportPinned then tClient.pinned_spot = true end
	if self.bUseDisconnect then tClient.last_disconnect = true end
	if self.tNearbyChoice then tClient.nearby_unit = self.tNearbyChoice.unit end
	local bWithTarget = self.tNearbyChoice ~= nil or (self:IncludeTarget() and not self.bReportPinned)
	local tLines, strProblem = self:BuildLines(strDescription, self.strCategory, tClient, bWithTarget, tQuest)
	if not tLines then
		self:ShowStatus(strProblem, false)
		return
	end
	self.bShotCaptured = false
	self.bShotRequested = false
	if self.bTesterFeedback and self.wndAttachScreenshot and self.wndAttachScreenshot:IsChecked() then
		local strFormatted = FormatDescription(strDescription, self.strCategory, tQuest)
		if not strFormatted:find(kScreenshotMarker:sub(2), 1, true) then
			if Apollo.StringLength(strFormatted) + #kScreenshotMarker > kMaxChars then
				self:ShowStatus("Shorten your report by a few characters to attach a screenshot.", false)
				return
			end
			strDescription = strDescription .. kScreenshotMarker
		end
		local tWithScreenshot, strShotProblem = self:BuildLines(strDescription, self.strCategory, tClient, bWithTarget, tQuest)
		if not tWithScreenshot then self:ShowStatus(strShotProblem, false) return end
		if type(GameLib.TakeScreenshot) ~= "function" then
			self.bShotRequested = true
			self:QueueNewReport(tWithScreenshot)
			return
		end
		self.tShotReport = { normal = tLines, withShot = tWithScreenshot }
		self.wndMain:Show(false, true)
		self.timerCapture = ApolloTimer.Create(0.05, false, "OnCaptureReportScreenshot", self)
		return
	end
	self:QueueNewReport(tLines)
end

function NexusBugReport:OnCaptureReportScreenshot()
	self.timerCapture = nil
	if not self.tShotReport then return end
	if self.tShotReport.ticket then
		self.tShotReport.at = os.time()
	end
	local ok, v = pcall(GameLib.TakeScreenshot)
	self.bShotCaptured = ok and v ~= false
	self.timerCapture = ApolloTimer.Create(0.10, false, "OnSendCapturedReport", self)
end

function NexusBugReport:OnSendCapturedReport()
	self.timerCapture = nil
	local t = self.tShotReport
	self.tShotReport = nil
	if not t then return end
	self.wndMain:Show(true)
	if t.ticket then
		local d = self.tCurrentDetail
		local captured = self.bShotCaptured
		self.bShotCaptured = false
		if not captured or not self.bTesterFeedback or not d or d.id ~= t.ticket or self.nSelectedTicketId ~= t.ticket
			or self.strActiveTab ~= "tickets" or not d.can_reply or self.tQueue then
			self:ShowReplyStatus("Screenshot cancelled. Reply not sent.", false)
			return
		end
		self:ResetReplyScreenshot()
		self:QueueTicketReply(t.ticket, t.body .. " [ticket-screenshot:" .. t.at .. "]")
		return
	end
	self:QueueNewReport(self.bShotCaptured and t.withShot or t.normal)
end

function NexusBugReport:QueueNewReport(tLines)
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
		elseif strMode ~= "details" then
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
		elseif strMode == "details" then
			self.timerSimilarPost = ApolloTimer.Create(kReplyWindow, false, "OnSimilarPostTimeout", self)
		else
			self.fReplyUntil = 1
			self:ShowStatus("Report sent. Waiting for the server...", true)
			if self.timerReply then self.timerReply:Stop() end
			self.timerReply = ApolloTimer.Create(kReplyWindow, false, "OnReplyTimeout", self)
		end
	end
end

function NexusBugReport:OnReplyTimeout()
	self.timerReply = nil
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

-----------------------------------------------------------------------------------------------
-- Trusted Tester Placement Studio (!place <-> [NA-PLACE])
-----------------------------------------------------------------------------------------------

local ktPlaceSteps = {
	Step_0_01 = 0.01,
	Step_0_1 = 0.1,
	Step_0_5 = 0.5,
	Step_2_0 = 2.0,
}

-- Both step pickers use the same increments. A cached older XML form lacks Fine.
local ktStepByMark = {
	Fine = ktPlaceSteps.Step_0_01,
	["0"] = ktPlaceSteps.Step_0_1,
	["1"] = ktPlaceSteps.Step_0_5,
	["2"] = ktPlaceSteps.Step_2_0,
}

local function RefreshStepMarks(self, prefix)
	for suffix, step in pairs(ktStepByMark) do
		local mark = self.fnStudioChild(prefix .. suffix)
		if mark then mark:Show((self.nPlaceStep or 0.5) == step) end
	end
end

local ktPlaceAlignCmds = {
	AlignToMeBtn     = "to_me",
	AlignToMeFaceBtn = "to_me_face",
	AlignMatchYawBtn = "match_facing",
	AlignFaceMeBtn   = "face_me",
	AlignGroundBtn   = "ground",
}

local ktPlaceNudges = {
	NudgeFwdBtn   = {  1,  0,  0 },
	NudgeBackBtn  = { -1,  0,  0 },
	NudgeRightBtn = {  0,  1,  0 },
	NudgeLeftBtn  = {  0, -1,  0 },
	NudgeUpBtn    = {  0,  0,  1 },
	NudgeDownBtn  = {  0,  0, -1 },
}

local ktPlaceTurns = {
	TurnM45Btn = -45,
	TurnM15Btn = -15,
	TurnM5Btn  = -5,
	TurnP5Btn  = 5,
	TurnP15Btn = 15,
	TurnP45Btn = 45,
	Turn180Btn = 180,
}

local ktPlaceNearbyRadii = { PlaceNearby10 = 10, PlaceNearby25 = 25, PlaceNearby50 = 50 }
local ktPlaceNearbyFilters = { PlaceNearbyAll = "all", PlaceNearbyProps = "props", PlaceNearbyEditable = "editable" }
local ktPlaceSuggestionActions = {
	move = "Move", rotate = "Rotate", remove_dup = "Flag duplicate", add = "New spawn", swap = "Swap", posture = "Posture", scale = "Scale", patrol = "Patrol",
}

local ktPlacePostureLabels = {
	[0] = "Stand", "Sit", "Lying Down (Sleep)", "State 0 (AP_State0)",
	"State 1 (AP_State1)", "State 2 (AP_State2)", "Looting (Kneel)",
	"Emote", "Still Pose", "Death Pose", "Burrowed", "State 3 (AP_State3)", "Chair", "Mannequin",
}
local ktPlacePostureChoices = { 0, 1, 2, 3, 4, 5, 6, 8, 9, 10, 11 }
local ktPlaceSubmitLabels = { add = "Submit New Spawn", swap = "Submit Swap", posture = "Submit Posture", scale = "Submit Scale", patrol = "Submit Patrol" }

local ktPlaceScaleDeltas = {
	ScaleM25Btn = -0.25,
	ScaleM10Btn = -0.1,
	ScaleP10Btn = 0.1,
	ScaleP25Btn = 0.25,
	ScaleP50Btn = 0.5,
}
local ktPlaceTiltDirs = {
	TiltPitchMBtn = { -1, 0 },
	TiltPitchPBtn = { 1, 0 },
	TiltRollMBtn  = { 0, -1 },
	TiltRollPBtn  = { 0, 1 },
}
local ktPlaceTiltSteps = { 5, 15, 45 }
local ktPlaceEmoteCategories = {
	EmoteCatAll = "all",
	EmoteCatCombat = "combat",
	EmoteCatCast = "cast",
	EmoteCatState = "state",
	EmoteCatWork = "work",
	EmoteCatSocial = "social",
	EmoteCatWildlife = "wildlife",
}
-- StandState 7 poses. The picker sends numeric Emotes.tbl IDs, including those without server aliases.
local ktPlaceEmotePresets = {
	{ id = 43,  slug = "ready",         label = "Ready (Combat)",      category = "combat", wildlife = true },
	{ id = 38,  slug = "alert",         label = "Alert",               category = "combat", wildlife = true },
	{ id = 56,  slug = "block",         label = "Block Loop",          category = "combat" },
	{ id = 71,  slug = "attack_l2r",    label = "Attack L2R",          category = "combat" },
	{ id = 72,  slug = "attack_r2l",    label = "Attack R2L",          category = "combat" },
	{ id = 41,  slug = "2h_attack_l2r", label = "2H Attack L2R",       category = "combat" },
	{ id = 44,  slug = "2h_attack_r2l", label = "2H Attack R2L",       category = "combat" },
	{ id = 85,  slug = "2h_ready",      label = "2H Ready",            category = "combat" },
	{ id = 39,  slug = "2hgun_ready",   label = "2H Gun Ready",        category = "combat" },
	{ id = 88,  slug = "aim",           label = "2H Gun Aim",          category = "combat" },
	{ id = 54,  slug = "pistols_ready", label = "Pistols Ready",       category = "combat" },
	{ id = 78,  slug = "pistols_aim",   label = "Pistols Aim",         category = "combat" },
	{ id = 86,  slug = "claws_ready",   label = "Claws Ready",         category = "combat", wildlife = true },
	{ id = 111, slug = "2hl_ready",     label = "2H Heavy Ready",      category = "combat" },
	{ id = 47,  slug = "channel",       label = "Cast Channel",        category = "cast" },
	{ id = 48,  slug = "cast",          label = "Cast Loop",           category = "cast" },
	{ id = 55,  slug = "cast2",         label = "Cast Loop 2",         category = "cast" },
	{ id = 61,  slug = "cast_forward",  label = "Cast Forward",        category = "cast" },
	{ id = 95,  slug = "hover_use",     label = "Hover Use",           category = "cast" },
	{ id = 49,  slug = "charge",        label = "Special Charge Loop", category = "cast" },
	{ id = 20,  slug = "kneel",         label = "Emote Kneel",         category = "state" },
	{ id = 42,  slug = "use_kneel",     label = "Use Kneeling",        category = "state" },
	{ id = 102, slug = "prisoner",      label = "Prisoner Kneeling",   category = "state" },
	{ id = 51,  slug = "cry_kneel",     label = "Cry Kneeling",        category = "state" },
	{ id = 98,  slug = "wounded1",      label = "Wounded Ground 1",    category = "state" },
	{ id = 99,  slug = "wounded2",      label = "Wounded Ground 2",    category = "state" },
	{ id = 100, slug = "wounded3",      label = "Wounded Ground 3",    category = "state" },
	{ id = 101, slug = "wounded",       label = "Stand Wounded",       category = "state" },
	{ id = 40,  slug = "cower",         label = "Cower",               category = "state", wildlife = true },
	{ id = 59,  slug = "stunned",       label = "Stunned",             category = "state" },
	{ id = 46,  slug = "dead_emote",    label = "Dead (Emote)",        category = "state" },
	{ id = 35,  slug = "work",          label = "Work (Default Use)",  category = "work" },
	{ id = 225, slug = "work_vfx",      label = "Work (VFX)",          category = "work" },
	{ id = 154, slug = "stir",          label = "Stir Cauldron",       category = "work" },
	{ id = 183, slug = "carry",         label = "Stand Carry",         category = "work" },
	{ id = 96,  slug = "lasersaw",      label = "Laser Saw",           category = "work" },
	{ id = 104, slug = "interact",      label = "Interact",            category = "work" },
	{ id = 248, slug = "shockpaddles",  label = "Shock Paddles",       category = "work" },
	{ id = 5,   slug = "drink",         label = "Drink",               category = "social", wildlife = true },
	{ id = 6,   slug = "eat",           label = "Eat",                 category = "social", wildlife = true },
	{ id = 75,  slug = "talk",          label = "Talk",                category = "social" },
	{ id = 74,  slug = "salute",        label = "Salute",              category = "social" },
	{ id = 53,  slug = "cheer",         label = "Cheer",               category = "social" },
	{ id = 52,  slug = "cry",           label = "Cry",                 category = "social" },
	{ id = 113, slug = "laugh",         label = "Laugh",               category = "social" },
	{ id = 122, slug = "point",         label = "Point",               category = "social" },
	{ id = 124, slug = "wave",          label = "Wave",                category = "social" },
	{ id = 125, slug = "applaud",       label = "Applaud",             category = "social" },
	{ id = 17,  slug = "flex",          label = "Flex",                category = "social" },
	{ id = 34,  slug = "dance",         label = "Dance",               category = "social" },
	-- Build 16042 ModelSequence Default_Misc_01..04 vary by model. Preview to identify the actual animation.
	{ id = 36,  label = "Sleep",            category = "wildlife" },
	{ id = 37,  label = "Sit",              category = "wildlife" },
	{ id = 180, label = "Creature Idle 1",  category = "wildlife" },
	{ id = 262, label = "Creature Idle 2",  category = "wildlife" },
	{ id = 181, label = "Creature Idle 3",  category = "wildlife" },
	{ id = 159, label = "Creature Idle 4",  category = "wildlife" },
	{ id = 222, label = "Melee Frenzy",     category = "wildlife" },
	{ id = 147, label = "Hover Idle",       category = "wildlife" },
	{ id = 171, label = "Hover Sleep",      category = "wildlife" },
	{ id = 172, label = "Hover Alert",      category = "wildlife" },
	{ id = 174, label = "Hover Ambient",    category = "wildlife" },
	{ id = 216, label = "Swim Idle",        category = "wildlife" },
	{ id = 269, label = "Swim Ready",       category = "wildlife" },
}
local ktPlaceEmoteLabels = {}
for _, tPreset in ipairs(ktPlaceEmotePresets) do
	ktPlaceEmoteLabels[tPreset.id] = tPreset.label
end

local function FormatPlaceEmote(nId)
	local n = tonumber(nId)
	if not n or n <= 0 then return "Stand" end
	local strLabel = ktPlaceEmoteLabels[n]
	if strLabel then return string.format("%s (#%d)", strLabel, n) end
	return string.format("Emote #%d", n)
end

local ktPlaceEditBtnNames = {
	"AlignToMeBtn", "AlignToMeFaceBtn", "AlignMatchYawBtn", "AlignFaceMeBtn", "AlignGroundBtn",
	"NudgeFwdBtn", "NudgeBackBtn", "NudgeLeftBtn", "NudgeRightBtn", "NudgeUpBtn", "NudgeDownBtn",
	"TurnM45Btn", "TurnM15Btn", "TurnM5Btn", "TurnP5Btn", "TurnP15Btn", "TurnP45Btn", "Turn180Btn",
}

local ktPlaceStatusColors = {
	ok   = "ff8ce99a",
	warn = "ffffb347",
	err  = "ffff6a6a",
	info = "UI_TextHoloBodyHighlight",
}

local ktPlaceEvidenceLabels = {
	pin = "Location pin",
	prop = "Map prop",
	jabbithole = "Jabbithole sighting",
	datminer = "Datamined location",
	video = "Video",
	log = "Log",
	addon = "Addon capture",
	table = "Client table",
	rig = "In-game check",
	bestguess = "Estimate",
}

local function FormatPlaceYaw(fYaw)
	local y = tonumber(fYaw)
	if y == nil then return "Yaw: -" end
	local fDeg = (y * 180.0) / math.pi
	return string.format("Yaw: %.1f° (%.4f rad)", fDeg, y)
end

local function FormatPlaceWorldZone(nWorld, nZone)
	local strWorld = (type(nWorld) == "number" and nWorld > 0) and tostring(nWorld) or "-"
	local strZone = (type(nZone) == "number" and nZone > 0) and tostring(nZone) or "-"
	return "World " .. strWorld .. " / Zone " .. strZone
end

function NexusBugReport:InitPlacementForm()
	self.wndPlacement = self.xmlDoc and Apollo.LoadForm(self.xmlDoc, "PlacementForm", nil, self) or nil
	if not self.wndPlacement then return end
	self.wndPlacement:Show(false, true)
	-- Cache the form's static controls across precision drag updates.
	local controls, wnd = {}, self.wndPlacement
	self.fnStudioChild = function(name)
		if not controls[name] then controls[name] = wnd:FindChild(name) end
		return controls[name]
	end

	self.bPrecision = self.fnStudioChild("RailX") ~= nil
	self.wndPlaceRowText = self.wndPlacement:FindChild("PlaceRowText")
	self.wndPlaceWorldText = self.wndPlacement:FindChild("PlaceWorldText")
	self.wndPlaceCreatureText = self.wndPlacement:FindChild("PlaceCreatureText")
	self.wndPlaceSourceText = self.wndPlacement:FindChild("PlaceSourceText")
	self.wndPlaceCoordsText = self.wndPlacement:FindChild("PlaceCoordsText")
	self.wndPlaceYawText = self.wndPlacement:FindChild("PlaceYawText")
	self.wndPlaceDeltaText = self.wndPlacement:FindChild("PlaceDeltaText")
	self.wndPlaceStatusText = self.wndPlacement:FindChild("PlaceStatusText")
	self.wndPlaceSelectBtn = self.wndPlacement:FindChild("PlaceSelectBtn")
	self.wndPlaceNearbyBtn = self.wndPlacement:FindChild("PlaceNearbyBtn")
	self.wndPlaceNearby = self.wndPlacement:FindChild("PlaceNearby")
	self.wndPlaceNearbyList = self.wndPlaceNearby:FindChild("PlaceNearbyList")
	self.wndPlaceNearbyStatus = self.wndPlaceNearby:FindChild("PlaceNearbyStatus")
	self.wndPlaceSimilarBtn = self.wndPlacement:FindChild("PlaceSimilarBtn")
	self.wndPlaceOriginalBtn = self.wndPlacement:FindChild("PlaceOriginalBtn")
	self.wndPlaceSimilar = self.wndPlacement:FindChild("PlaceSimilar")
	self.wndPlaceSimilarList = self.wndPlaceSimilar:FindChild("PlaceSimilarList")
	self.wndPlaceSimilarStatus = self.wndPlaceSimilar:FindChild("PlaceSimilarStatus")
	self.wndPlaceSimilarOriginal = self.wndPlaceSimilar:FindChild("PlaceSimilarOriginalBtn")
	self.wndPlaceSuggestionsBtn = self.wndPlacement:FindChild("PlaceSuggestionsBtn")
	self.wndPlaceViewingBtn = self.wndPlacement:FindChild("PlaceViewingBtn")
	self.wndPlaceQueueBtn = self.wndPlacement:FindChild("PlaceQueueBtn")
	self.wndPlaceStageBtn = self.wndPlacement:FindChild("PlaceStageBtn")
	self.wndPlaceMineBtn = self.wndPlacement:FindChild("PlaceMineBtn")
	self.wndPlaceMine = self.wndPlacement:FindChild("PlaceMine")
	self.wndPlaceMineList = self.wndPlaceMine:FindChild("PlaceMineList")
	self.wndPlaceMineStatus = self.wndPlaceMine:FindChild("PlaceMineStatus")
	self.wndPlaceMineVerify = self.wndPlaceMine:FindChild("PlaceMineVerifyActions")
	self.wndPlaceVerifyNote = self.wndPlaceMineVerify:FindChild("PlaceMineVerifyNote")
	self.wndPlaceVerifyNote:SetMaxTextLength(kPlaceVerifyNoteMaxChars)
	self.wndPlaceSuggestions = self.wndPlacement:FindChild("PlaceSuggestions")
	self.wndPlaceSuggestionsList = self.wndPlaceSuggestions:FindChild("SuggestionsList")
	self.wndPlaceSuggestionsStatus = self.wndPlaceSuggestions:FindChild("SuggestionsStatus")
	self.wndPlacePostureBtn = self.wndPlacement:FindChild("PlacePostureBtn")
	self.wndPlacePostures = self.wndPlacement:FindChild("PlacePostures")
	self.wndPlacePosturesTitle = self.wndPlacePostures:FindChild("PosturesTitle")
	self.wndPlacePostureTabs = self.wndPlacePostures:FindChild("PlacePostureTabs")
	self.wndPlacePosturesTabBtn = self.wndPlacePostureTabs:FindChild("PlacePosturesTabBtn")
	self.wndPlaceEmotesTabBtn = self.wndPlacePostureTabs:FindChild("PlaceEmotesTabBtn")
	self.wndPlaceEmoteFilters = self.wndPlacePostures:FindChild("PlaceEmoteFilters")
	self.wndPlaceEmoteClearBtn = self.wndPlacePostures:FindChild("PlaceEmoteClearBtn")
	self.wndPlacePosturesList = self.wndPlacePostures:FindChild("PosturesList")
	self.wndPlaceScaleRow = self.wndPlacement:FindChild("PlaceScaleRow")
	self.wndPlaceScaleValue = self.wndPlaceScaleRow:FindChild("PlaceScaleValue")
	self.wndPlaceScaleResetBtn = self.wndPlaceScaleRow:FindChild("ScaleResetBtn")
	self.tPlaceScaleBtns = {}
	for strName, _ in pairs(ktPlaceScaleDeltas) do
		self.tPlaceScaleBtns[strName] = self.wndPlaceScaleRow:FindChild(strName)
	end
	self.wndPlaceTiltRow = self.wndPlacement:FindChild("PlaceTiltRow")
	self.wndPlaceTiltNotice = self.wndPlaceTiltRow:FindChild("PlaceTiltNotice")
	self.wndPlaceTiltControls = self.wndPlaceTiltRow:FindChild("PlaceTiltControls")
	self.wndPlaceTiltValue = self.wndPlaceTiltControls:FindChild("PlaceTiltValue")
	self.wndPlaceTiltStepBtn = self.wndPlaceTiltControls:FindChild("TiltStepBtn")
	self.wndPlaceTiltLevelBtn = self.wndPlaceTiltControls:FindChild("TiltLevelBtn")
	self.tPlaceTiltBtns = {}
	for strName, _ in pairs(ktPlaceTiltDirs) do
		self.tPlaceTiltBtns[strName] = self.wndPlaceTiltControls:FindChild(strName)
	end
	self:InitPlaceDupRow()
	self:InitPlacementPatrolControls()
	self:InitPlaceDragControls()
	self.wndPlaceBottomSection = self.wndPlacement:FindChild("PlaceBottomSection")
	self.wndPlaceNote = self.wndPlacement:FindChild("PlaceNoteInput")
	self.wndPlaceActionHint = self.wndPlacement:FindChild("PlaceActionHint")
	self.wndPlaceResetBtn = self.wndPlacement:FindChild("PlaceResetBtn")
	self.wndPlaceSubmitBtn = self.wndPlacement:FindChild("PlaceSubmitBtn")
	self.wndActionMoveRotate = self.wndPlacement:FindChild("ActionMoveRotateBtn")
	self.wndActionRemoveDup = self.wndPlacement:FindChild("ActionRemoveDupBtn")
	self.tPlaceStepBtns = {
		Step_0_01 = self.wndPlacement:FindChild("Step_0_01"),
		Step_0_1 = self.wndPlacement:FindChild("Step_0_1"),
		Step_0_5 = self.wndPlacement:FindChild("Step_0_5"),
		Step_2_0 = self.wndPlacement:FindChild("Step_2_0"),
	}
	self.tPlaceEditBtns = {}
	for _, strName in ipairs(ktPlaceEditBtnNames) do
		self.tPlaceEditBtns[#self.tPlaceEditBtns + 1] = self.wndPlacement:FindChild(strName)
	end
	if self.wndPlaceNote then
		self.wndPlaceNote:SetMaxTextLength(kPlaceNoteMaxChars)
	end
	self:UpdatePlacementGateUI()
	self:RefreshPlacementReadout()
	self:RefreshPlacementControls()
end

function NexusBugReport:PrintPlaceNotice(strMsg)
	if type(Print) == "function" then
		pcall(Print, tostring(strMsg or ""))
	end
end

function NexusBugReport:ResetPlacementSessionState()
	self:CancelRemovalReview()
	self.strStudioPage, self.strStudioMode = "Choose", "Move"
	if self.wndPlacement then self.wndPlacement:FindChild("CreatureId"):SetText("") end
	self:StopPlaceDrag()
	self:StopPrecisionOrbit()
	self.fPlaceDragLastSent = nil
	self.bPlacementAllowed = false
	self.bPlacementHelloAcked = false
	self.nPlaceHelloAttempts = 0
	self.bPlaceSlashPending = false
	self.bPlaceSlashNotified = false
	self.bPlaceSubmitPending = false
	self.bPlaceCancelStagedPending = false
	self.tPlaceTarget = nil
	self.fPlaceLastCmdAt = nil
	self.nPlaceNearbyRadius = nil
	self.strPlaceNearbyFilter = nil
	self.tPlaceNearbyItems = nil
	self.bPlaceViews = false
	self.bPlacePostures = false
	self.bPlaceScale = false
	self.bPlaceTilt = false
	self.bPlaceEmotes = false
	self:ResetPlaceDupState()
	self.strPlacePostureTab = "postures"
	self.strPlaceEmoteCategory = "all"
	self.nPlaceTiltStep = 15
	self.bPlaceScriptSpawns = false
	self.bPlaceProposals = false
	self.bPlaceVerify = false
	self.bPlacePatrols = false
	self.tPlacePatrol = nil
	self.bPlacePatrolPickingStaged = false
	self:ClosePlacePatrol()
	self.nPlaceStageCount = nil
	self.bPlaceBatchPending = false
	self.strPlaceWithdrawing = nil
	self.tPlaceVerifying = nil
	self.strPlaceMineBefore = nil
	self.strPlaceMineNext = nil
	self:ClosePlaceMine()
	self.tPlaceViews = nil
	self.tPlaceQueue = nil
	if self.timerPlaceHello then self.timerPlaceHello:Stop() self.timerPlaceHello = nil end
	if self.timerPlaceSubmit then self.timerPlaceSubmit:Stop() self.timerPlaceSubmit = nil end
	self:UpdatePlacementGateUI()
	self:RefreshPlacementReadout()
	self:RefreshPlacementControls()
	self:ShowPlacementStatus("", "info")
end

function NexusBugReport:UpdatePlacementGateUI()
	local bAllowed = (self.bPlacementAllowed == true)
	if self.wndPlacementBtn then
		self.wndPlacementBtn:Show(bAllowed)
		local proposals = self:HasStudioProposals()
		self.wndMain:FindChild("DeskProposals"):Show(proposals)
		-- Distribute only the tabs this account can use.
		local count = (proposals and 4) or (bAllowed and 3) or 2
		local width = math.floor((self.bPrecision and 448 or 555) / count)
		local tabs = { self.wndTabTickets, self.wndTabNew, self.wndMain:FindChild("DeskProposals"), self.wndPlacementBtn }
		for i, tab in ipairs(tabs) do
			if i <= 2 or (i == 3 and proposals) or (i == 4 and bAllowed) then
				local left = (self.bPrecision and 458 or 600) - math.min(i, count) * width
				local y = self.bPrecision and 612 or 50
				local bottom = self.bPrecision and 649 or 91
				tab:SetAnchorOffsets(left, y, left + width - 5, bottom)
				if i <= 2 then
					self.wndMain:FindChild("DeskActive" .. (2-i)):SetAnchorOffsets(left, bottom, left + width - 5, bottom+3)
				end
			end
		end
	end
	if not bAllowed then
		self:ClosePlacementWindow()
	end
end

function NexusBugReport:CanEditPlacementTarget()
	return self.bPlacementAllowed == true
		and type(self.tPlaceTarget) == "table"
		and self.tPlaceTarget.editable == true
		and (not self.tPlaceTarget.script_spawn or self.bPlaceScriptSpawns == true)
end

function NexusBugReport:CanComparePlacementTarget()
	return self:CanEditPlacementTarget() and not self.tPlaceTarget.add and not self:IsEditingStaged()
end

function NexusBugReport:IsEditingStaged()
	return self.tPlaceTarget ~= nil and self.tPlaceTarget.editing_staged == true
end

function NexusBugReport:CanMovePlacementTarget()
	return self:CanEditPlacementTarget() and not self.tPlaceTarget.swap and self.tPlaceTarget.moving ~= "patrol"
end

function NexusBugReport:CanScalePlacementTarget()
	return self.bPlaceScale == true
		and self:CanEditPlacementTarget()
		and not self.bPlaceFlagDup
		and not self.bPlaceSubmitPending
end

function NexusBugReport:CanTiltPlacementTarget()
	return self.bPlaceTilt == true
		and self:CanEditPlacementTarget()
		and not self.bPlaceFlagDup
		and not self.bPlaceSubmitPending
		and TargetSupports3DTilt(self.tPlaceTarget)
		and (self.tPlaceTarget.moving ~= "patrol" or self.tPlaceTarget.swap ~= nil)
end

function NexusBugReport:CanSetPlacePosture()
	if not self.bPlacePostures or not self:CanEditPlacementTarget() or self.bPlaceFlagDup or self.bPlaceSubmitPending then return false end
	local t = self.tPlaceTarget
	return ktPlacePostureLabels[t.posture] ~= nil and t.moving ~= "patrol" and t.moving ~= "wander"
end

function NexusBugReport:CanSetPlaceEmote()
	if not self.bPlaceEmotes or not self:CanEditPlacementTarget() or self.bPlaceFlagDup or self.bPlaceSubmitPending then return false end
	local t = self.tPlaceTarget
	return t.moving ~= "patrol" and t.moving ~= "wander"
end

function NexusBugReport:CheckPlaceDebounce()
	local fNow = nil
	if GameLib and GameLib.GetGameTime then
		local ok, v = pcall(GameLib.GetGameTime)
		if ok and type(v) == "number" then fNow = v end
	end
	if fNow == nil then return true end
	local fLast = self.fPlaceLastCmdAt
	if fLast ~= nil then
		local fDelta = fNow - fLast
		if fDelta >= 0 and fDelta < kPlaceDebounceSec then
			return false
		end
	end
	self.fPlaceLastCmdAt = fNow
	return true
end

function NexusBugReport:ShowPlacementStatus(strText, strTone)
	if not self.wndPlaceStatusText then return end
	self.wndPlaceStatusText:SetText(strText or "")
	self.wndPlaceStatusText:SetTooltip(strText or "")
	self.bPlaceAlert = strTone == "warn" or strTone == "err" or strTone == "error"
		or (strTone == "ok" and not (strText or ""):match("^Selected "))
	if self.bPrecision and (self.strStudioPage == "Move" or self.strStudioPage == "More") then
		self.wndPlaceStatusText:Show(self.bPlaceAlert == true and self.wndPlaceBottomSection:IsShown())
	end
	if self.tPlaceDrag and not self.tPlaceDrag.inline and self.wndPlaceDrag then
		self.wndPlaceDrag:FindChild("DragFeedback"):SetText(self.wndPlaceCoordsText:GetText() .. "\n" .. (strText or ""))
	end
	local strColor = ktPlaceStatusColors[strTone] or ktPlaceStatusColors.info
	self.wndPlaceStatusText:SetTextColor(ApolloColor.new(strColor))
end

local function PlaceScriptSource(tItem)
	local s = tItem and tItem.script_source
	if type(s) == "string" and s ~= "" then return Truncate(s:gsub("%c", " "), 160) end
end

function NexusBugReport:RefreshPlacementSource(tTarget)
	local wnd = self.wndPlaceSourceText
	if not wnd then return end

	if tTarget and tTarget.script_spawn and tTarget.editable then
		local strSource = PlaceScriptSource(tTarget)
		wnd:SetText(strSource and ("Script source  •  " .. strSource) or "Script source unavailable")
		wnd:SetTextColor(ApolloColor.new("UI_TextHoloBody"))
		wnd:SetTooltip(strSource or "")
		wnd:Show(true)
		return
	end
	local tSource = tTarget and tTarget.source
	if type(tSource) ~= "table" then
		wnd:SetText("")
		wnd:SetTooltip("")
		wnd:Show(false)
		return
	end

	local strEvidence = ktPlaceEvidenceLabels[tSource.evidence] or "Recorded source"
	local nConfidence = tonumber(tSource.conf)
	local strConfidence = "Confidence unavailable"
	if nConfidence == 1 then
		strConfidence = "Low confidence (1/3)"
	elseif nConfidence == 2 or nConfidence == 3 then
		strConfidence = string.format("Confidence %d/3", nConfidence)
	end
	local bNeedsCheck = tSource.evidence == "bestguess" or nConfidence == 1
	wnd:SetText(string.format("Placement source  •  %s  •  %s", strEvidence, strConfidence))
	wnd:SetTextColor(ApolloColor.new(bNeedsCheck and ktPlaceStatusColors.warn or "UI_TextHoloBody"))

	local tDetails = {}
	for _, key in ipairs({ "source", "note" }) do
		local strValue = tSource[key]
		if type(strValue) == "string" and strValue ~= "" then
			tDetails[#tDetails + 1] = Truncate(strValue, 160)
		end
	end
	wnd:SetTooltip(table.concat(tDetails, "\n"))
	wnd:Show(true)
end

-- Placement Studio uses mutually exclusive task pages. The existing controls
-- inside each page still own their capability checks and server commands.
function NexusBugReport:HasStudioProposals()
	return self.bPlacementAllowed == true and (self.bPlaceProposals or self.bPlaceViews or self.bPlaceScriptSpawns) == true
end

function NexusBugReport:CanPreviewNewObject()
	-- Matches the realms that understand the "new" response.
	return self.bPlacementAllowed == true and (self.bPlacePostures or self.bPlaceScale or self.bPlaceTilt or self.bPlaceEmotes) == true
end

function NexusBugReport:RefreshPlacementLayout()
	if not self.wndPlacement then return end
	self.wndPlaceScaleRow:Show(self.bPlaceScale == true)
	self.wndPlaceTiltRow:Show(self.bPlaceTilt == true)
	self.wndPlaceDupRow:Show(self.bPlaceDuplicate == true)
	self.wndPlacePatrolRow:Show(self.bPlacePatrols == true)
end

function NexusBugReport:StudioDistance(t)
	local snap = self:ReadLocationSnapshot()
	local p = snap.player
	if not p or not t or not t.x or not t.y or not t.z then return "Distance unavailable" end
	if snap.world_id and t.world and t.world ~= tonumber(snap.world_id) then
		return "Different world. Select a nearby object."
	end
	local dy = t.y - p.y
	local dist = math.sqrt((t.x - p.x)^2 + dy^2 + (t.z - p.z)^2)
	return string.format("Last check    %.1f m away    /    %+.1f m vertically", dist, dy)
end

-- A result identifies a destination, never a command to run. Aliases cover
-- both the visible labels and common names for each control.
local ktFields = {
	{"Placement", "Choose", "Choose object / use my target", "select npc prop"},
	{"Placement", "Choose", "Creature ID / new spawn", "preview add", "CreatureId"},
	{"Placement", "Choose", "Browse nearby", "10m 25m 50m editable only props all radius"},
	{"Placement", "Details", "Object details", "source coordinates row spawn id delta"},
	{"Placement", "Move", "Position X", "across move horizontal offset", "ValueX"},
	{"Placement", "Move", "Height Y", "position move vertical offset", "ValueY"},
	{"Placement", "Move", "Position Z", "move depth offset", "ValueZ"},
	{"Placement", "Move", "Turn / yaw", "rotation facing angle degrees", "ValueTurn"},
	{"Placement", "Move", "Size / scale", "resize", "ValueSize"},
	{"Placement", "Move", "Placement note", "edit comment", "PlaceNoteInput"},
	{"Placement", "Move", "Remove object", "delete npc removal despawn"},
	{"Placement", "Steps", "Move by / step size", "distance precision fine 1 cm 0.01 0.1 0.5 2.0"},
	{"Placement", "Move", "Bring to me / snap to ground", "terrain feet"},
	{"Placement", "Steps", "Fine drag", "axis slider"},
	{"Placement", "Move", "Undo / reset", "restore discard"},
	{"Placement", "Move", "Stage / review edit", "update cancel submit fix"},
	{"Placement", "Nudge", "Nudge pad", "forward back left right up down move"},
	{"Placement", "Align", "Align facing", "match yaw face me to me"},
	{"Placement", "Rotate", "Rotation presets", "turn angle 45 90 180"},
	{"Placement", "Rotate", "Tilt / pitch / roll", "step level"},
	{"Placement", "Scale", "Size presets", "scale reset normal"},
	{"Placement", "Recover", "Find missing preview", "lift distance can't see it forward normal size draft bug report"},
	{"Tools", "More", "Orbit", "handles gizmo"},
	{"Tools", "More", "Similar props / original", "swap replace"},
	{"Tools", "More", "Report duplicate", "remove duplicate move rotate"},
	{"Tools", "Copies", "Copy / stage and duplicate", "duplicate stage & dup"},
	{"Tools", "Copies", "Row count and spacing", "copy stage row multiply"},
	{"Tools", "Emotes", "Emotes", "animations clear emote wildlife combat cast state social work", "EmoteSearch"},
	{"Tools", "Postures", "Posture", "pose stand sit"},
	{"Tools", "Patrol", "Patrol route / target", "selected staged loop ping pong"},
	{"Tools", "Patrol", "Waypoint dwell time", "patrol wait pause seconds add undo clear", "PlacePatrolDwellEdit"},
	{"Proposals", "Proposals", "Staged edits", "batch queue clear submit"},
	{"Proposals", "Proposals", "Active previews", "views nearby suggestions"},
	{"Proposals", "Proposals", "My proposals", "withdraw verify note confirm fixed unfixed newest older"},
	{"Report", "new", "Category / quest", "combat instance ui other quest picker"},
	{"Report", "new", "Include my target", "npc position coordinates"},
	{"Report", "new", "What happened?", "description expected bug report", "Description"},
	{"Evidence", "new", "Screenshot", "attach screenshot recent shot"},
	{"Evidence", "new", "Pin position", "spot facing location"},
	{"Evidence", "new", "Last disconnect", "connection"},
	{"Evidence", "new", "Nearby NPCs", "target"},
	{"Evidence", "new", "Similar reports", "send new report instead clear evidence"},
	{"Tickets", "tickets", "My tickets", "bug inbox refresh status"},
	{"Tickets", "tickets", "Reply / attach new screenshot", "update comment position target coordinates", "ReplyBox"},
	{"Tickets", "tickets", "Withdraw / retest", "confirmed fixed still broken take me there"},
}

local function matchesWords(text, query)
	text = text:lower()
	for word in query:lower():gmatch("%S+") do
		if not text:find(word, 1, true) then return false end
	end
	return true
end

function NexusBugReport:FieldAvailable(entry)
	local section, page, field = entry[1], entry[2], entry[5]
	if section == "Evidence" then return self.bTesterFeedback end
	if page == "new" or page == "tickets" then return true end
	if not self.bPlacementAllowed then return false end
	if field == "CreatureId" then return self:CanPreviewNewObject() end
	if page == "Proposals" then return self:HasStudioProposals() end
	if page == "Copies" then return self.bPlaceDuplicate end
	if page == "Scale" or field == "ValueSize" then return self.bPlaceScale end
	if page == "Emotes" then return self.bPlaceEmotes end
	if page == "Postures" then return self.bPlacePostures end
	if page == "Patrol" then return self.bPlacePatrols end
	return true
end

function NexusBugReport:RenderFieldResults()
	local q = self.tFieldSearch
	if not q then return end
	local function child(id) return q.root:FindChild(q.tag .. id) end
	local n = #q.items
	child("MatchCount"):SetText(n == 0 and "No matches. Try another term." or
		string.format("Settings and tools    %d–%d of %d", q.first, math.min(q.first+9,n), n))
	for i=1,10 do
		local btn, item = child("Match"..i), q.items[q.first+i-1]
		btn:Show(item ~= nil, true)
		btn:SetData(item)
		if item then btn:SetText(item[1] .. "   /   " .. item[3]) end
	end
	child("Prev"):Show(n > 10)
	child("Next"):Show(n > 10)
	child("Prev"):Enable(q.first > 1)
	child("Next"):Enable(q.first+10 <= n)
end

function NexusBugReport:OnOpenSearch(button)
	if self.tPlaceDrag or self.tShotReport then return end
	local studio = button:GetName() == "StudioFind"
	local box = (studio and self.wndPlacement or self.wndMain):FindChild(studio and "StudioSearch" or "DeskSearch")
	self:OnFieldSearch(box)
	box:SetFocus()
end

function NexusBugReport:OnFieldSearch(box)
	if self.bClearingSearch or self.tPlaceDrag then return end
	local query = TrimText(box:GetText() or "")
	local studio = box:GetName() == "StudioSearch"
	local root, tag = studio and self.wndPlacement or self.wndMain, studio and "Studio" or "Desk"
	root:FindChild(tag.."SearchHint"):Show(query == "")
	root:FindChild(tag.."Find"):Show(false)
	root:FindChild(studio and "PlaceTitle" or "Header"):Show(false)
	box:Show(true,true)
	local q = {root=root, tag=tag, first=1, items={}, box=box}
	self.tFieldSearch = q
	for _, entry in ipairs(ktFields) do
		if self:FieldAvailable(entry) and matchesWords(table.concat(entry, " "),query) then
			q.items[#q.items+1] = entry
		end
	end
	if studio then
		self:RefreshStudioLayers()
	else
		self.wndNewPanel:Show(false,true)
		self.wndTicketsPanel:Show(false,true)
	end
	local panel = root:FindChild(tag.."Results")
	panel:Show(true,true)
	panel:ToFront()
	self:RenderFieldResults()
end

function NexusBugReport:OnClearSearch()
	local q = self.tFieldSearch
	if not q then return end
	self.tFieldSearch = nil
	q.root:FindChild(q.tag.."Results"):Show(false,true)
	self.bClearingSearch = true
	q.root:FindChild(q.tag.."Find"):Show(true)
	q.root:FindChild(q.tag == "Desk" and "Header" or "PlaceTitle"):Show(true)
	q.box:Show(false,true)
	q.root:FindChild(q.tag.."SearchHint"):Show(false)
	if q.box:GetText() ~= "" then q.box:SetText("") end
	if q.box.ClearFocus then q.box:ClearFocus() end
	self.bClearingSearch = false
	if q.tag == "Studio" then
		self:RefreshStudioLayers()
	else
		self.wndNewPanel:Show(self.strActiveTab == "new",true)
		self.wndTicketsPanel:Show(self.strActiveTab == "tickets",true)
	end
end

function NexusBugReport:OnFieldPage(button)
	local q = self.tFieldSearch
	if not q then return end
	local first = q.first + (button:GetName() == q.tag.."Prev" and -10 or 10)
	if first >= 1 and first <= #q.items then q.first = first self:RenderFieldResults() end
end

function NexusBugReport:OnFieldReturn()
	local q = self.tFieldSearch
	if q and q.items[q.first] then self:OnFieldPick(q.root:FindChild(q.tag.."Match1")) end
end

function NexusBugReport:OnFieldPick(button)
	local q, entry = self.tFieldSearch, button:GetData()
	if not q or not entry then return end
	self:OnClearSearch()
	if not self:FieldAvailable(entry) or self.tPlaceDrag or self.tShotReport then return end
	local page, field = entry[2], entry[5]
	if page == "new" or page == "tickets" then
		if q.tag == "Studio" then self:StudioReport(page)
		elseif self.strActiveTab ~= page then self:SwitchTab(page) end
		if field == "ReplyBox" and not (self.wndTicketDetail:IsShown() and self.wndReplySection:IsShown()) then
			self:ShowTicketsStatus("Open a ticket to reply or attach a screenshot.",true)
		elseif field then self.wndMain:FindChild(field):SetFocus() end
		return
	end
	if q.tag == "Desk" then self:OnPlacementModeBtn() end
	local child = self.fnStudioChild
	self:OnStudioAction(child("GoPlacement"))
	if page == "Patrol" and not self:IsEditingStaged() then
		self:OnPlacePatrolOpen()
	elseif page == "Proposals" or page == "Choose" then
		self:OnStudioAction(child(page == "Choose" and "Choose" or "GoProposals"))
	elseif not self.tPlaceTarget then
		self:ShowPlacementStatus("Select an object first to use " .. entry[3] .. ".", "info")
		return
	elseif page == "Emotes" or page == "Postures" then
		self:OnPlacePostureMenu(child("QuickEmotes"))
		if not self.wndPlacePostures:IsShown() then
			self:ShowPlacementStatus("Select a stationary NPC to preview animations.", "warn")
			return
		end
		self:OnPlacePostureTab(child(page == "Emotes" and "PlaceEmotesTabBtn" or "PlacePosturesTabBtn"))
	elseif page == "Copies" then
		self:OnStudioAction(child("ToolCopy"))
	elseif page == "Align" or page == "Steps" then
		self.tPlaceTarget.precisionFold = page
		self:RefreshPlacementControls()
	elseif page ~= "Move" then
		self:OnStudioAction(child(({Recover="Help",Rotate="ModeRotate",Scale="ModeScale",More="ModeMore"})[page] or page))
	end
	if field and child(field):IsShown() then child(field):SetFocus() end
end

-- Apollo can deliver clicks to buttons behind a sibling panel even when
-- the panel highlights on hover. Precision drag starts below the object
-- header. All other panels cover both the header and the editing tools.
function NexusBugReport:SizePrecision(height)
	local wnd = self.wndPlacement
	if not self.bPrecision or not wnd.GetAnchorOffsets then return end
	local l,t,r,b = wnd:GetAnchorOffsets()
	if b and b-t ~= height then wnd:SetAnchorOffsets(l,t,r,t+height) end
end

function NexusBugReport:RefreshStudioLayers()
	if not self.wndPlaceBottomSection then return end
	local child = self.fnStudioChild
	local searching = self.tFieldSearch ~= nil
	for _, overlay in ipairs({self.wndPlaceNearby, self.wndPlaceSimilar, self.wndPlaceSuggestions,
		self.wndPlaceMine, self.wndPlacePostures, self.wndPlacePatrol}) do
		overlay:Enable(not searching)
	end
	child("StudioFind"):Enable(not self.tPlaceDrag)
	local covered = self.wndPlaceNearby:IsShown() or self.tFieldSearch ~= nil or self.wndPlaceSimilar:IsShown()
		or self.wndPlaceSuggestions:IsShown() or self.wndPlaceMine:IsShown()
		or self.wndPlacePostures:IsShown() or self.wndPlacePatrol:IsShown()
	local tools = not covered and not self.wndPlaceDrag:IsShown()
	local page = self.strStudioPage
	local home = self.bPrecision and page == "Move"
	local menu = self.bPrecision and page == "More"
	self:RefreshPrecisionOrbit(tools and self.bPrecision and (home or menu or page == "Nudge" or page == "Rotate" or page == "Scale"))
	local compact = tools and home and self.tPlaceTarget and not self.tPlaceTarget.precisionFold
	self:SizePrecision(compact and 556 or 654)
	self.wndPlaceBottomSection:Show(tools, true)
	child("PlaceReadoutBg"):Show(not home and not menu)
	child("ObjectPicker"):Show(home and tools)
	child("PlaceTitle"):SetText(menu and "Placement tools" or "Placement Studio")
	self.wndPlaceStatusText:Show(tools and (not home and not menu or self.bPlaceAlert == true))
	for _, name in ipairs({"ObjectIcon","ObjectKind","ObjectName","ObjectMeta"}) do
		child(name):Show(not covered and not menu and (not home or not tools), true)
	end
	local header = not covered and not menu and (not home or not tools) and not (self.tPlaceDrag and self.tPlaceDrag.orbit)
	child("Choose"):Show(header and page ~= "Choose", true)
	child("Details"):Show(header and self.tPlaceTarget ~= nil, true)
	local tabs = tools and not menu and page ~= "Proposals" and page ~= "Choose" and not home
	for _, name in ipairs({"Move","Rotate","Scale","More"}) do
		child("Mode" .. name):Show(tabs, true)
		child("Line" .. name):Show(tabs and page == name, true)
	end
end

function NexusBugReport:SetStudioOverlay(wnd, show)
	if not wnd then return end
	local refresh = show or wnd:IsShown()
	wnd:Show(show, true)
	if refresh then self:RefreshStudioLayers() end
end

function NexusBugReport:RefreshStudioPage(bCanSubmit)
	local child = self.fnStudioChild
	local t = self.tPlaceTarget
	local mode = self.strStudioMode or "Move"
	local page = self.strStudioPage or (t and mode or "Choose")
	local proposals = self:HasStudioProposals()
	if mode == "Scale" and not self.bPlaceScale then mode = "Move" end
	if (page == "Scale" and not self.bPlaceScale) or (page == "Proposals" and not proposals) then
		page = t and mode or "Choose"
	end
	if not t and page ~= "Proposals" then page = "Choose" end
	if page == "Choose" and self:IsEditingStaged() then page = mode end
	self.strStudioMode, self.strStudioPage = mode, page
	self:RefreshStudioLayers()
	local editing = page == "Nudge" or page == "Move" or page == "Rotate" or page == "Scale" or (page == "More" and not self.bPrecision)
	if self.bPrecision then child("PageNudge"):Show(page == "Nudge") end
	local review = page == "Review"
	local queue = page == "Proposals"
	local busy = self.bPlaceSubmitPending or self.tPlaceDrag ~= nil
	local canMove = self:CanMovePlacementTarget() and not busy
	local canChoose = not self:IsEditingStaged() and not busy
	for _, name in ipairs({"Move","Rotate","Scale","More","Align","Choose","Details","Recover","Review","Proposals","Reset"}) do
		child("Page" .. name):Show(page == name)
	end
	for _, name in ipairs({"Move","Rotate","Scale","More"}) do
		local tab = child("Mode" .. name)
		tab:Enable(t ~= nil and (name ~= "Scale" or self.bPlaceScale == true))
	end
	RefreshStepMarks(self, "StepMark")
	child("ActivePlacement"):Show(not queue)
	child("ActiveProposals"):Show(queue)
	child("GoProposals"):Show(proposals)
	child("QueueHelp"):Show(self.bPlaceProposals or self.bPlaceScriptSpawns)
	child("MineHelp"):Show(self.bPlaceProposals == true)
	child("SuggestHelp"):Show(self.bPlaceViews == true)
	child("ViewsHelp"):Show(self.bPlaceViews == true)
	local visible = t and (t.swap or t)
	local name = visible and visible.name or "Choose an object"
	local kind = not t and "GET STARTED" or not self:CanEditPlacementTarget() and "READ ONLY"
		or self:IsEditingStaged() and "STAGED EDIT" or t.add and "NEW PREVIEW" or "PRIVATE PREVIEW"
	child("ObjectKind"):SetText(queue and "PROPOSALS" or kind)
	child("ObjectName"):SetText(queue and "Edits and previews" or name)
	child("ObjectName"):SetTooltip(queue and "Staged edits, submissions and active previews" or name)
	local meta = t and ("#" .. tostring(visible.creature or "?")) or "Target or browse nearby."
	if t and t.scale then meta = meta .. string.format("  /  %.2fx", t.scale) end
	if t and t.yaw then meta = meta .. string.format("  /  %.0f°", RadToDeg(t.yaw)) end
	child("ObjectMeta"):SetText(queue and (t and name or "No object selected") or meta)
	child("ObjectPicker"):SetText(self:IsEditingStaged() and ("Staged edit   /   "..name) or (name.."   #"..tostring(visible and visible.creature or "?")))
	child("ObjectPicker"):SetTooltip(name .. "   " .. meta)
	child("ObjectPicker"):Enable(canChoose)
	child("Choose"):Enable(canChoose)
	child("Details"):Enable(t ~= nil)
	child("SpawnTools"):Show(self:CanPreviewNewObject())
	child("StartPatrol"):Show(self.bPlacePatrols == true)
	child("StartPatrol"):Enable(not self:IsEditingStaged() and not busy)
	self.wndPlaceCreatureText:SetTooltip(self.wndPlaceCreatureText:GetText())
	self.wndPlaceDeltaText:SetTooltip(self.wndPlaceDeltaText:GetText())
	child("Spawn"):Enable(canChoose)
	self.wndPlaceSelectBtn:Enable(canChoose)
	self.wndPlaceNearbyBtn:Enable(canChoose)
	child("Align"):Enable(canMove)
	child("Face"):Enable(canMove)
	local showTools = editing and page ~= "More"
	local hasPicker = self.bPlaceEmotes or self.bPlacePostures
	local quick = child("QuickEmotes")
	quick:Show(showTools and hasPicker == true)
	quick:SetText(self.bPlaceEmotes and "     Emotes" or "     Posture")
	quick:Enable(not busy and (self:CanSetPlaceEmote() or self:CanSetPlacePosture()))
	if t and (t.moving == "patrol" or t.moving == "wander") then
		quick:SetTooltip("Only stationary NPCs and mobs can preview animations.")
	elseif self.bPlaceEmotes then
		quick:SetTooltip("Preview an emote. Choose Wildlife / Mobs for creature animations.")
	else
		quick:SetTooltip("Preview a posture.")
	end
	if not self.bPrecision then child("Help"):SetAnchorOffsets(hasPicker and 123 or 16, 508, 236, 543) end
	child("Help"):Show(showTools)
	child("Undo"):Show(showTools)
	child("Undo"):Enable(canMove and t.studioUndo ~= nil)
	child("Reset"):Show(showTools)
	child("Reset"):Enable(self:CanEditPlacementTarget() and not busy)
	child("PlaceNoteLabel"):Show(review or (self.bPrecision and editing))
	self.wndPlaceNote:Show(review or (self.bPrecision and editing))
	child("Back"):Show(not editing and page ~= "More" and (t ~= nil or queue))
	child("ToQueue"):Show(editing and proposals)
	child("QuickStage"):Show(editing and self.bPlaceProposals == true and not self.bPlaceFlagDup)
	child("QuickStage"):SetText(self:IsEditingStaged() and "     Update" or "     Stage")
	child("QuickStage"):Enable(bCanSubmit == true)
	child("Review"):Show(editing)
	child("Review"):Enable(bCanSubmit == true and not busy)
	if self.bPrecision then
		child("Review"):SetText(self:IsEditingStaged() and "     Review" or "     Submit...")
		child("QuickStage"):Enable(bCanSubmit == true and not busy)
		local y = page == "Move" and t and not t.precisionFold and 373 or 471
		self.wndPlaceNote:SetAnchorOffsets(59,y,review and 448 or (hasPicker and 289 or 395),y+35)
		self:RefreshPrecision()
	end
	child("GoldRail"):Show(editing or review)
	self.wndPlaceSubmitBtn:Show(review)
	self.wndPlaceStageBtn:Show(review and self.bPlaceProposals == true)
	if page == "Choose" then
		child("IntroHelp"):SetText(t and "Changing objects replaces this preview. Save your edit first."
			or "Only you can see your preview.")
		child("IntroFooter"):SetText(t and "" or "Already staged? Select the copy in the world or open Staged edits.")
	elseif page == "More" then
		child("MoreTip"):Show(false)
		child("ToolChoose"):Enable(canChoose)
		child("ToolCopy"):Enable(self.bPlaceDuplicate and not self:IsEditingStaged() and not busy)
		child("ToolTilt"):Enable(canMove)
		child("ToolSteps"):Enable(not busy)
	elseif page == "Scale" then
		-- Equal visual space on either side of normal size (0.1x to 10x).
		local scale = ClampPlaceScale(t.scale)
		local x = 216 + math.floor(203 * math.log(scale) / math.log(10) + 0.5)
		child("ScaleCursor"):SetAnchorOffsets(x-4, 79, x+4, 92)
	elseif page == "Recover" then
		child("Distance"):SetText(self:StudioDistance(t))
		for _, name in ipairs({"Return","Forward","Raise","Ground"}) do child(name):Enable(canMove) end
		child("Normal"):Enable(self:CanScalePlacementTarget() and not busy)
	elseif review then
		local body = string.format("%s   /   #%s\nX %.2f     Y %.2f     Z %.2f\nMoved %.2f m     /     Turned %+.1f°",
			name, tostring(visible.creature or "?"), t.x, t.y, t.z, t.dist or 0, t.dyaw_deg or 0)
		if t.scale then body = body .. string.format("  /  %.2fx", t.scale) end
		if t.supports_3d then body = body .. string.format("\nPitch %+.1f°    /    Roll %+.1f°", t.pitch_deg or 0, t.roll_deg or 0) end
		if HasPlaceEmoteChange(t) then body = body .. "\nEmote   " .. FormatPlaceEmote(t.emote or 0)
		elseif HasPlacePostureChange(t) then body = body .. "\nPosture   " .. (ktPlacePostureLabels[t.posture] or tostring(t.posture)) end
		local removal = self.tRemovalTarget == t
		child("ReviewTitle"):SetText(removal and "Review removal" or "Review edit")
		if removal then
			self.wndPlaceActionHint:SetText("Remove spawn")
			self.wndPlaceSubmitBtn:SetText("Submit removal")
			self.wndPlaceStageBtn:SetText("Stage removal")
			body = string.format("%s   /   #%s\nSpawn   %s\nX %.2f     Y %.2f     Z %.2f", name, tostring(t.creature or "?"),
				tostring(t.row), t.ox or t.x, t.oy or t.y, t.oz or t.z)
		end
		child("ReviewBody"):SetText(body)
		child("ReviewBody"):SetTooltip(body)
		child("ReviewTip"):SetText(self:IsEditingStaged() and "Update the staged version or cancel to leave it unchanged."
			or removal and "Request removal of this spawn. Add a reason below. The live object stays until approval."
			or self.bPlaceFlagDup and "You are reporting this object as a duplicate."
			or self.bPlaceProposals and "Stage to include this edit in a batch, or submit it now for review."
			or "Submit this edit for review.")
	elseif page == "Reset" then
		local discard = t.add and not self:IsEditingStaged()
		self.wndPlaceResetBtn:SetTooltip(discard and "Remove this new preview." or "Reset the preview.")
		child("ResetInfo"):SetText(discard and "This removes the new preview. You will need to create it again."
			or self:IsEditingStaged() and "Restore the last staged version." or "Restore the original placement and clear preview changes.")
		self.wndPlaceResetBtn:SetText(discard and "Discard preview" or "Restore preview")
	end
end

-- Both forms share a top edge. Restore full height when following a dragged
-- panel when switching between the reporting and placement controls.
function NexusBugReport:SyncStudioPosition(source, dest)
	if not self.bPrecision or not source or not dest or not source.GetAnchorOffsets then return end
	local l,t,r,b = source:GetAnchorOffsets()
	if l and t and r and b then dest:SetAnchorOffsets(l,t,r,t+654) end
end

function NexusBugReport:StudioReport(tab)
	self:SyncStudioPosition(self.wndPlacement, self.wndMain)
	-- Closing the placement form would cancel a staged edit.
	if not self:IsEditingStaged() then self:ClosePlacementWindow() end
	self:OpenWindow(tab)
	self.wndMain:ToFront()
end

function NexusBugReport:DraftPreviewReport()
	local t = self.tPlaceTarget
	if not t then return end
	local obj = t.swap or t
	local body = self.wndDescription:GetText() or ""
	local details = string.format("Preview not visible: %s (#%s)\n%s\nX %.3f  Y %.3f  Z %.3f",
		obj.name or "Unknown", tostring(obj.creature or "?"), FormatPlaceWorldZone(t.world,t.zone), t.x,t.y,t.z)
	if t.scale then details = details .. string.format("  Scale %.2fx",t.scale) end
	if not body:find(details,1,true) then
		body = body .. (body ~= "" and "\n\n" or "") .. details
	end
	if Utf8Len(body) > kMaxChars then
		self:ShowPlacementStatus("Your report is full. Shorten it before adding preview details.", "warn")
		return
	end
	self.wndDescription:SetText(body)
	self:StudioReport("new")
	self:ShowStatus("Preview details added. Check the target and add what you tried.", true)
end

-- A removal is a review-only proposal for one existing spawn. The original
-- remove_dup action is the realm's removal wire format, including non-duplicates.
function NexusBugReport:CanRequestRemoval()
	local t = self.tPlaceTarget
	return self:CanEditPlacementTarget() and not self:IsEditingStaged() and not t.script_spawn
		and not t.swap and not t.add and not HasPlacePostureChange(t)
		and not HasPlaceScaleChange(t) and not HasPlaceTiltChange(t)
end

function NexusBugReport:OnRemoveObject()
	if self.tPlaceDrag or self.bPlaceSubmitPending or not self:CanRequestRemoval() then return end
	self.tRemovalTarget = self.tPlaceTarget
	self.tDuplicateTarget = nil
	self.bPlaceFlagDup = true
	self.strStudioPage = "Review"
	self:RefreshPlacementControls()
end

function NexusBugReport:CancelRemovalReview()
	if not self.tRemovalTarget and not self.tDuplicateTarget then return end
	self.tRemovalTarget, self.tDuplicateTarget = nil, nil
	self.bPlaceFlagDup = false
	if self.strStudioPage == "Review" then self.strStudioPage = self.strStudioMode or "Move" end
end

function NexusBugReport:OnStudioAction(button)
	if not self.bPlacementAllowed or not self.wndPlacement or self.tPlaceDrag then return end
	self:OnClearSearch()
	self:CancelRemovalReview()
	local action = button:GetName()
	local t = self.tPlaceTarget
	if self.bPrecision then
		if action == "BrowseQueue" or (action == "ToQueue" and self.bPlaceProposals) then
			if not self.bPlaceSubmitPending then self:OnPlaceQueue() end
			return
		elseif action == "ToolCopy" or action == "ToolSteps" then
			if not t or self.bPlaceSubmitPending then return end
			t.precisionFold = action == "ToolCopy" and "Copy" or "Steps"
			action = "ModeMove"
		elseif action == "ObjectPicker" or action == "ToolChoose" then action = "Choose"
		elseif action == "ToolRecover" then action = "Help"
		elseif action == "ToolDetails" then action = "Details"
		elseif action == "ToolTilt" then action = "ModeRotate"
		elseif action == "ToolHome" then action = "GoPlacement"
		elseif action == "PrecisionTools" then action = "ModeMore"
		elseif action == "Tilt" then action = "ModeRotate"
		elseif action == "SizePresets" then action = "ModeScale"
		elseif action == "NudgeBack" then action = "ModeMove"
		elseif t and (action == "PrecisionCopy" or action == "Align") then
			local fold = action == "PrecisionCopy" and "Copy" or "Align"
			if t.precisionFold == fold then t.precisionFold = nil else t.precisionFold = fold end
			self:RefreshPlacementControls()
			return
		elseif action:match("^PrecStep") then
			self.nPlaceStep = ktStepByMark[action:sub(9)] or self.nPlaceStep
			self:RefreshPlacementControls()
			return
		elseif action:match("^PrecAlign") then
			local ids = {PrecAlignMatch="AlignMatchYawBtn",PrecAlignFace="AlignFaceMeBtn",PrecAlignHere="AlignToMeFaceBtn"}
			return self:OnPlaceAlign(self.fnStudioChild(ids[action]))
		end
	end
	local page = self.strStudioMode or "Move"
	if action == "GoReport" or action == "GoTickets" then
		self:ClosePlaceNearby()
		self:ClosePlaceSimilar()
		self:ClosePlacePostures()
		self:ClosePlaceSuggestions()
		self:ClosePlaceMine()
		self:ClosePlacePatrol()
		return self:StudioReport(action == "GoReport" and "new" or "tickets")
	end
	if action == "DeskProposals" or action == "GoProposals" or action == "ToQueue" then
		if not self:HasStudioProposals() then return end
		page = "Proposals"
	elseif action == "Choose" then
		if self:IsEditingStaged() or self.bPlaceSubmitPending then return end
		page = "Choose"
	elseif action == "Spawn" then
		if not self:CanPreviewNewObject() or self:IsEditingStaged() or self.bPlaceSubmitPending then return end
		local value = TrimText(self.wndPlacement:FindChild("CreatureId"):GetText() or "")
		local id = value:match("^%d+$") and tonumber(value)
		if not id or id < 1 or id > 2147483647 then
			self:ShowPlacementStatus("Enter a creature ID from 1 to 2147483647.", "warn")
		elseif self:SendPlaceCommand(string.format("/s !place new %.0f",id)) then
			self:ShowPlacementStatus("Requesting a private preview...", "info")
		end
		return
	elseif action == "ModeMove" or action == "ModeRotate" or action == "ModeScale" or action == "ModeMore" then
		page = action:sub(5)
		if page == "Scale" and not self.bPlaceScale then return end
		self.strStudioMode = page
	elseif action == "GoPlacement" then
		page, self.strStudioMode = "Move", "Move"
		if t then t.precisionFold = nil end
	elseif action == "Nudge" then page = "Nudge"
	elseif action == "Help" or action == "CheckDistance" then page = "Recover"
	elseif action == "Align" or action == "Face" then page = "Align"
	elseif action == "Details" or action == "Reset" or action == "Review" then page = action
	elseif action == "QuickStage" then
		if self.bPlaceFlagDup then page = "Review"
		else return self:OnPlaceSubmit(self.wndPlaceStageBtn) end
	elseif action == "Evidence" then return self:DraftPreviewReport()
	elseif action == "Normal" then
		if self:CanScalePlacementTarget() and not self.bPlaceSubmitPending then self:SendPlaceCommand("/s !place scale 1") end
		return
	elseif action == "Undo" or action == "Return" or action == "Ground" or action == "Raise" or action == "Forward" then
		if not self:CanMovePlacementTarget() or self.bPlaceSubmitPending then return end
		if action == "Undo" then
			local p = t.studioUndo
			if p then self:SendPlaceCommand(string.format("/s !place set %.3f %.3f %.3f %.4f",p.x,p.y,p.z,p.yaw)) end
		elseif action == "Return" then self:OnPlaceAlign(self.wndPlacement:FindChild("AlignToMeBtn"))
		elseif action == "Ground" then self:OnPlaceAlign(self.wndPlacement:FindChild("AlignGroundBtn"))
		elseif action == "Raise" then self:SendPlaceCommand(FormatPlaceNudgeCommand(0,0,1))
		else self:SendPlaceCommand(FormatPlaceNudgeCommand(2,0,0)) end
		return
	elseif action ~= "GoPlacement" and action ~= "Keep" and action ~= "Back" then return end
	self:ClosePlaceNearby()
	self:ClosePlaceSimilar()
	self:ClosePlacePostures()
	self:ClosePlaceSuggestions()
	self:ClosePlaceMine()
	self:ClosePlacePatrol()
	self.strStudioPage = page
	if action == "DeskProposals" then
		self:SyncStudioPosition(self.wndMain, self.wndPlacement)
		self:CloseWindow()
		self:OpenPlacementWindow()
	else
		self:RefreshPlacementControls()
	end
end

function NexusBugReport:RefreshPlacementReadout()
	if not self.wndPlacement then return end
	local t = self.tPlaceTarget
	self:RefreshPlacementSource(t)
	if type(t) ~= "table" then
		if self.wndPlaceRowText then
			self.wndPlaceRowText:SetText("Row: No target selected")
			self.wndPlaceRowText:SetTextColor(ApolloColor.new("UI_TextHoloBody"))
			self.wndPlaceRowText:SetTooltip("")
		end
		if self.wndPlaceWorldText then self.wndPlaceWorldText:SetText("World - / Zone -") end
		if self.wndPlaceCreatureText then self.wndPlaceCreatureText:SetText("Select a target or look for nearby objects.") end
		if self.wndPlaceCoordsText then self.wndPlaceCoordsText:SetText("X: -   Y: -   Z: -") end
		if self.wndPlaceYawText then self.wndPlaceYawText:SetText("Yaw: -") end
		if self.wndPlaceDeltaText then self.wndPlaceDeltaText:SetText("Delta: dDist - | dY - | dYaw -") end
		if self.wndPlaceScaleValue then
			self.wndPlaceScaleValue:SetText("1.00x")
			self.wndPlaceScaleValue:SetTextColor(ApolloColor.new("UI_TextHoloTitle"))
		end
		if self.wndPlaceTiltValue then
			self.wndPlaceTiltValue:SetText("P0° R0°")
			self.wndPlaceTiltValue:SetTextColor(ApolloColor.new("UI_TextHoloTitle"))
		end
		if self.wndPlaceActionHint then self.wndPlaceActionHint:SetText("Mode: -") end
		return
	end

	if self.wndPlaceWorldText then
		self.wndPlaceWorldText:SetText(FormatPlaceWorldZone(t.world, t.zone))
	end
	if self.wndPlaceCreatureText then
		local tVisible = t.swap or t
		local strPrefix = t.swap and "Preview: " or ""
		self.wndPlaceCreatureText:SetText(string.format("%s%s (#%s)", strPrefix, tVisible.name or "Unknown", tostring(tVisible.creature or "?")))
	end
	if self.wndPlaceCoordsText then
		self.wndPlaceCoordsText:SetText(string.format("X: %.3f   Y: %.3f   Z: %.3f", tonumber(t.x) or 0, tonumber(t.y) or 0, tonumber(t.z) or 0))
	end
	if self.wndPlaceYawText then
		self.wndPlaceYawText:SetText(FormatPlaceYaw(t.yaw))
	end

	if self.wndPlaceScaleValue then
		local fScale = tonumber(t.scale) or 1.0
		self.wndPlaceScaleValue:SetText(string.format("%.2fx", fScale))
		self.wndPlaceScaleValue:SetTextColor(ApolloColor.new(HasPlaceScaleChange(t) and "ff2fe0d4" or "UI_TextHoloTitle"))
	end
	if self.wndPlaceTiltValue then
		local fPitchDeg = tonumber(t.pitch_deg) or 0
		local fRollDeg = tonumber(t.roll_deg) or 0
		self.wndPlaceTiltValue:SetText(string.format("P%.0f° R%.0f°", fPitchDeg, fRollDeg))
		self.wndPlaceTiltValue:SetTextColor(ApolloColor.new(HasPlaceTiltChange(t) and "ff2fe0d4" or "UI_TextHoloTitle"))
	end

	if not self:CanEditPlacementTarget() then
		if self.wndPlaceRowText then
			self.wndPlaceRowText:SetText("Row: Script spawn (read-only)")
			self.wndPlaceRowText:SetTextColor(ApolloColor.new("ffffb347"))
			self.wndPlaceRowText:SetTooltip("")
		end
		if self.wndPlaceDeltaText then
			self.wndPlaceDeltaText:SetText("Delta: Read-only script spawn (Report in Bug Tab)")
		end
		if self.wndPlaceActionHint then
			self.wndPlaceActionHint:SetText("Read-only")
		end
	else
		if self.wndPlaceRowText then
			local bPatrol = t.moving == "patrol"
			local strBadge = bPatrol and "  [Patrol]" or t.moving == "wander" and "  [Wandering]" or ""
			local strLabel = t.add and "New spawn" or t.script_spawn and "Script spawn" or ("Row: " .. tostring(t.row or "?"))
			self.wndPlaceRowText:SetText(strLabel .. strBadge)
			self.wndPlaceRowText:SetTextColor(ApolloColor.new(bPatrol and ktPlaceStatusColors.warn or "ff2fe0d4"))
			self.wndPlaceRowText:SetTooltip(bPatrol and "Report problems with this patrol route in the Bug tab." or "")
		end
		if self.wndPlaceDeltaText then
			local strDelta = string.format(
				"Delta: dDist %.3f m | dY %+.3f m | dYaw %+.1f°",
				tonumber(t.dist) or 0,
				tonumber(t.dy) or 0,
				tonumber(t.dyaw_deg) or 0
			)
			if self.bPlaceScale and (HasPlaceScaleChange(t) or (type(t.scale) == "number" and math.abs(t.scale - 1.0) > 1e-3)) then
				strDelta = strDelta .. string.format(" | %.2fx", tonumber(t.scale) or 1.0)
			end
			if self.bPlaceTilt and TargetSupports3DTilt(t)
				and (HasPlaceTiltChange(t) or math.abs(tonumber(t.pitch_deg) or 0) > 0.05 or math.abs(tonumber(t.roll_deg) or 0) > 0.05) then
				strDelta = strDelta .. string.format(" | P%+.0f° R%+.0f°", tonumber(t.pitch_deg) or 0, tonumber(t.roll_deg) or 0)
			end
			if self.bPlaceEmotes and type(t.emote) == "number" and t.emote > 0 then
				strDelta = strDelta .. " | Emote: " .. (ktPlaceEmoteLabels[t.emote] or ("#" .. tostring(t.emote)))
			end
			self.wndPlaceDeltaText:SetText(strDelta)
		end
		if self.wndPlaceActionHint then
			self.wndPlaceActionHint:SetText("Mode: " .. ResolvePlaceSubmitAction(self.bPlaceFlagDup, t))
		end
	end
end

function NexusBugReport:RefreshPlacementControls()
	self:RefreshPlaceDragButton()
	if not self.wndPlacement then return end
	self:RefreshPlacementLayout()
	local bCanEdit = self:CanEditPlacementTarget()
	local bEditingStaged = self:IsEditingStaged()
	local t = self.tPlaceTarget
	local bSwap = bCanEdit and t.swap ~= nil
	local bAdd = bCanEdit and t.add == true
	local bCanMove = self:CanMovePlacementTarget()
	local bScaleChanged = HasPlaceScaleChange(t)
	local bEmoteChanged = HasPlaceEmoteChange(t)
	local bPostureChanged = HasPlacePostureChange(t)
	local bCanFlag = self:CanRequestRemoval()
	local removal = self.tRemovalTarget or self.tDuplicateTarget
	if removal and (removal ~= t or not bCanFlag or self.strStudioPage ~= "Review") then
		self:CancelRemovalReview()
	end
	local strAction = ResolvePlaceSubmitAction(self.bPlaceFlagDup, t)
	for _, wndBtn in ipairs(self.tPlaceEditBtns or {}) do
		if wndBtn and wndBtn.Enable then wndBtn:Enable(bCanMove) end
	end

	local bCanScale = self:CanScalePlacementTarget()
	for _, wndBtn in pairs(self.tPlaceScaleBtns or {}) do
		if wndBtn and wndBtn.Enable then wndBtn:Enable(bCanScale) end
	end
	if self.wndPlaceScaleResetBtn then
		self.wndPlaceScaleResetBtn:Enable(bCanScale and type(t) == "table" and math.abs((tonumber(t.scale) or 1.0) - 1.0) > 1e-3)
	end

	local bSupports3d = bCanEdit and TargetSupports3DTilt(t)
	local bCanTilt = self:CanTiltPlacementTarget()
	local nTiltStep = self.nPlaceTiltStep or 15
	if self.wndPlaceTiltControls then
		self.wndPlaceTiltControls:Show(self.bPlaceTilt == true and bSupports3d)
	end
	if self.wndPlaceTiltNotice then
		self.wndPlaceTiltNotice:Show(self.bPlaceTilt == true and not bSupports3d)
		if bCanEdit and not bSupports3d then
			self.wndPlaceTiltNotice:SetText("Yaw only (ground NPC)")
		elseif type(t) == "table" and t.script_spawn then
			self.wndPlaceTiltNotice:SetText("Read-only")
		else
			self.wndPlaceTiltNotice:SetText("Select a prop for 3D tilt")
		end
	end
	for strName, wndBtn in pairs(self.tPlaceTiltBtns or {}) do
		if wndBtn and wndBtn.Enable then
			wndBtn:Enable(bCanTilt)
			local tDir = ktPlaceTiltDirs[strName]
			if tDir then
				local strAxis = tDir[1] ~= 0 and "P" or "R"
				local nDelta = (tDir[1] ~= 0 and tDir[1] or tDir[2]) * nTiltStep
				wndBtn:SetText(string.format("%s%+d°", strAxis, nDelta))
			end
		end
	end
	if self.wndPlaceTiltStepBtn then
		self.wndPlaceTiltStepBtn:Enable(bCanTilt)
		self.wndPlaceTiltStepBtn:SetText(string.format("%d°", nTiltStep))
	end
	if self.wndPlaceTiltLevelBtn then
		local bNonLevel = type(t) == "table" and (math.abs(tonumber(t.pitch_deg) or 0) > 0.05 or math.abs(tonumber(t.roll_deg) or 0) > 0.05)
		self.wndPlaceTiltLevelBtn:Enable(bCanTilt and bNonLevel)
	end

	self.wndPlaceResetBtn:Enable(bCanEdit)
	self.wndPlaceResetBtn:SetTooltip(bEditingStaged and "Restore the last staged pose." or "Reset the preview.")
	self.wndPlaceSimilarBtn:Enable(self:CanComparePlacementTarget())
	self.wndPlaceSimilarBtn:Show(not bSwap)
	self.wndPlaceOriginalBtn:Show(bSwap)
	self.wndPlaceOriginalBtn:Enable(bSwap)
	self.wndPlaceSimilarOriginal:Enable(bSwap)
	self:RefreshPlaceSuggestionButtons()
	self.wndPlacePostureBtn:Show(self.bPlacePostures == true or self.bPlaceEmotes == true)
	self.wndPlacePostureBtn:Enable(self:CanSetPlacePosture() or self:CanSetPlaceEmote())
	if bEmoteChanged then
		self.fnStudioChild("PlacePostureBtnTitle"):SetText("Emote edited")
	elseif bPostureChanged then
		self.fnStudioChild("PlacePostureBtnTitle"):SetText("Posture edited")
	elseif self.bPlaceEmotes then
		self.fnStudioChild("PlacePostureBtnTitle"):SetText("Posture / Emote")
	else
		self.fnStudioChild("PlacePostureBtnTitle"):SetText("Posture")
	end
	if t and type(t.emote) == "number" and t.emote > 0 then
		self.wndPlacePostureBtn:SetTooltip("Current preview: Emote — " .. FormatPlaceEmote(t.emote))
	else
		local strPosture = t and ktPlacePostureLabels[t.posture]
		self.wndPlacePostureBtn:SetTooltip(strPosture and ("Current preview: " .. strPosture) or "Select a stationary NPC or object to preview a posture.")
	end
	local bCanSubmit = (bEditingStaged or bCanMove or bSwap or bScaleChanged or (bCanFlag and self.bPlaceFlagDup)) and not self.bPlaceSubmitPending
	if self.wndPlaceSubmitBtn and self.wndPlaceSubmitBtn.Enable then
		self.wndPlaceSubmitBtn:Enable(bCanSubmit)
		self.wndPlaceSubmitBtn:SetText(bEditingStaged and "Cancel Edit" or ktPlaceSubmitLabels[strAction] or "Submit Fix")
	end
	self.wndPlaceStageBtn:Enable(bCanSubmit)
	self.wndPlaceStageBtn:SetText(bEditingStaged and "Update Staged Edit" or "Stage Edit")
	self:RefreshPlaceDupControls(bCanSubmit, strAction)
	if self.wndPlaceNote and self.wndPlaceNote.Enable then
		self.wndPlaceNote:Enable(bCanEdit)
	end
	if self.wndActionMoveRotate and self.wndActionMoveRotate.SetCheck then
		self.wndActionMoveRotate:Show(self.bPlaceFlagDup == true and not self.tRemovalTarget and not self.tDuplicateTarget)
		self.wndActionMoveRotate:Enable(bCanMove or self.bPlaceFlagDup)
		self.wndActionMoveRotate:SetCheck(bCanMove and not self.bPlaceFlagDup)
	end
	if self.wndActionRemoveDup and self.wndActionRemoveDup.SetCheck then
		self.wndActionRemoveDup:Show(not bSwap and not bAdd and not self.bPlaceFlagDup)
		self.wndActionRemoveDup:Enable(bCanFlag)
		self.wndActionRemoveDup:SetCheck(bCanFlag and self.bPlaceFlagDup == true)
	end
	for strName, fVal in pairs(ktPlaceSteps) do
		local wndStep = self.tPlaceStepBtns and self.tPlaceStepBtns[strName] or nil
		if wndStep and wndStep.SetCheck then
			wndStep:Enable(bCanMove)
			wndStep:SetCheck(math.abs((self.nPlaceStep or 0.5) - fVal) < 1e-6)
		end
	end
	if self.wndPlaceActionHint then
		if bCanEdit and self.tPlaceTarget.moving == "patrol" and not bSwap and not self.bPlaceFlagDup and not bScaleChanged then
			self.wndPlaceActionHint:SetText("Patrol route")
		elseif bCanEdit then
			self.wndPlaceActionHint:SetText("Mode: " .. strAction)
		elseif type(self.tPlaceTarget) == "table" and self.tPlaceTarget.script_spawn then
			self.wndPlaceActionHint:SetText("Read-only")
		else
			self.wndPlaceActionHint:SetText("Mode: -")
		end
	end
	self:RefreshPlacePatrolSummary()
	self:RefreshStudioPage(bCanSubmit)
end

function NexusBugReport:OpenPlacementWindow()
	if not self.bPlacementAllowed or not self.wndPlacement then return end
	self:EnsureChatLogHook()
	self:UpdatePlacementGateUI()
	self:RefreshPlacementReadout()
	self:RefreshPlacementControls()
	self.wndPlacement:Invoke()
	self:RefreshStudioLayers()
	if self.wndPlacement.ToFront then self.wndPlacement:ToFront() end
	if not self.wndPlaceOrbitOpen and not self.bOrbitLayoutWarned then
		self.bOrbitLayoutWarned = true
		self:PrintPlaceNotice("Orbit is missing from the loaded layout. Restart WildStar to reload the addon. Precision controls still work.")
	end
end

function NexusBugReport:ClosePlacementWindow()
	if self.wndPlacement then self.wndPlacement:Close() end
end

function NexusBugReport:TogglePlacementWindow()
	if not self.bPlacementAllowed or not self.wndPlacement then return end
	if self.wndPlacement:IsShown() then
		self:ClosePlacementWindow()
	else
		self:OpenPlacementWindow()
	end
end

function NexusBugReport:OnPlacementModeBtn()
	if not self.bPlacementAllowed then
		self:UpdatePlacementGateUI()
		return
	end
	self:SyncStudioPosition(self.wndMain, self.wndPlacement)
	self:CloseWindow()
	self.strStudioPage, self.strStudioMode = "Move", "Move"
	self:OpenPlacementWindow()
end

function NexusBugReport:OnPlaceClose()
	self:ClosePlacementWindow()
end

function NexusBugReport:OnPlacementClosed()
	self:StopPrecisionOrbit()
	self:OnClearSearch()
	self:CancelRemovalReview()
	if self.tPlaceDrag and self.tPlaceDrag.inline then self:StopPlaceDrag() end
	if self:IsEditingStaged() then
		self:StopPlaceDrag()
		self:CancelStagedPlacement()
	else
		self:OnPlaceDragCancel()
	end
	self:ClosePlaceMine()
	self:ClosePlaceNearby()
	self:ClosePlaceSimilar()
	self:ClosePlaceSuggestions()
	self:ClosePlacePostures()
	self:ClosePlacePatrol()
	if self.wndPlaceNote and self.wndPlaceNote.ClearFocus then
		pcall(self.wndPlaceNote.ClearFocus, self.wndPlaceNote)
	end
	local wndCreatureId = self.wndPlacement and self.wndPlacement:FindChild("CreatureId")
	if wndCreatureId and wndCreatureId.ClearFocus then
		pcall(wndCreatureId.ClearFocus, wndCreatureId)
	end
end

function NexusBugReport:OnSlashPlace(_, strArgs)
	local strArg = TrimText(strArgs or ""):lower()
	if not self.bPlacementAllowed then
		self.bPlaceSlashPending = true
		if self.bPlacementHelloAcked then
			self.bPlaceSlashNotified = true
			self:PrintPlaceNotice("Placement Studio requires Alpha Pack access. Re-checking access...")
		else
			self.bPlaceSlashNotified = false
			self:PrintPlaceNotice("Checking Placement Studio access...")
		end
		self.bPlacementHelloAcked = false
		self.nPlaceHelloAttempts = 0
		self:TrySendPlaceHello()
		return
	end
	if strArg == "hello" or strArg == "check" then
		self.bPlaceSlashPending = true
		self.bPlaceSlashNotified = false
		self.bPlacementHelloAcked = false
		self.nPlaceHelloAttempts = 0
		self:TrySendPlaceHello()
		return
	end
	self:TogglePlacementWindow()
end

function NexusBugReport:SendPlaceCommand(strCmd)
	if not self.bPlacementAllowed then return false end
	if not self:CheckPlaceDebounce() then return false end
	pcall(ChatSystemLib.Command, strCmd)
	return true
end

-- The native SliderBar thumb captures the mouse and publishes the final value through SliderBarChanged.
-- Keep the values relative to the pose at drawer open so replies cannot reset the user's sliders.
local kPlaceDragInterval = 0.10 -- cap verified on the stock-client rig
local kPlaceDragTimeout = 4
local ktPlaceDragAxes = { "x", "y", "z" }

local function SamePlaceDragPose(a, b)
	-- The server normalizes TSV yaw and rounds the state reply to four decimals.
	local yaw = tonumber(b.yaw)
	if not yaw or math.abs((a.yaw - yaw + math.pi) % (2 * math.pi) - math.pi) > 0.0002 then return false end
	for _, axis in ipairs(ktPlaceDragAxes) do
		local n = tonumber(b[axis])
		if not n or math.abs(a[axis] - n) > 0.004 then return false end
	end
	return true
end

-- The five main controls use the Orbit sender, including its one outstanding
-- command limit. Scale and movement can be changed during the same round trip.
do
local axes = {"X","Y","Z","Turn","Size"}
local function pose(t)
	return {x=t.x, y=t.y, z=t.z, yaw=t.yaw, scale=t.scale}
end

-- Teleports and ground snapping can go well beyond a slider's travel. Rebase
-- the rails on the new point without touching the saved pose used by Reset.
local function axisBase(t, axis)
	return t.precisionBase and t.precisionBase[axis] or t["o"..axis] or t[axis]
end

local function axisValue(t, p, key)
	if key == "Size" then return p.scale or 1 end
	if key == "Turn" then
		local degrees = math.deg(p.yaw - (t.oyaw or 0))
		return (degrees + 180) % 360 - 180
	end
	local axis = key:lower()
	return p[axis] - axisBase(t,axis)
end

function NexusBugReport:RefreshPrecision(sliding)
	local child, t = self.fnStudioChild, self.tPlaceTarget
	local drag = self.tPlaceDrag
	local busy = self.bPlaceSubmitPending or drag ~= nil
	local home = self.strStudioPage == "Move" and t ~= nil
	local canMove = self:CanMovePlacementTarget() and not self.bPlaceFlagDup
	if not sliding then
		local more = self.strStudioPage == "More"
		local fold = home and t.precisionFold
		local copies = self.bPlaceDuplicate and not self:IsEditingStaged()
		if not copies and fold == "Copy" then fold = nil end
		child("PrecisionTools"):Show(home)
		child("PrecisionTools"):Enable(not busy)
		child("PrecisionQuick"):Show(fold == "Steps")
		child("PrecisionAlign"):Show(fold == "Align")
		child("PrecisionCopies"):Show(fold == "Copy")
		self.wndPlaceDupRow:SetAnchorOffsets(16,373,448,462)
		child("PrecisionCopy"):SetText(fold == "Copy" and "     Close" or "     Copy")
		child("PrecisionCopy"):Enable(copies and not busy and self:CanEditPlacementTarget())
		child("Align"):SetText(fold == "Align" and "     Close" or "     Align")
		for _, name in ipairs({"PrecAlignHere","PrecAlignMatch","PrecAlignFace","AlignToMeBtn","AlignGroundBtn","Align"}) do
			child(name):Enable(canMove and not busy)
		end
		RefreshStepMarks(self, "PrecMark")
		child("Tilt"):Enable(canMove and not busy)
		child("Nudge"):Enable(canMove and not busy)
		child("SizePresets"):Enable(self:CanScalePlacementTarget() and not busy)
		child("BrowseQueue"):Show(self.bPlaceProposals == true)
		child("BrowseQueue"):SetText(string.format("Staged edits (%d)",self.nPlaceStageCount or 0))
		child("BrowseQueue"):Enable(not busy)
		child("ToQueue"):Enable(not busy)
		if self.wndPlaceOrbitOpen then self.wndPlaceOrbitOpen:Show(more) end
		local remove = child("RemoveObject")
		remove:Show(home)
		remove:Enable(not busy and self:CanRequestRemoval())
		remove:SetTooltip(self:CanRequestRemoval() and "Request removal of this spawn for review."
			or "Select an existing editable spawn without changes to its appearance.")
	end
	if not home or not (t.x and t.y and t.z and t.yaw) then return end
	local p = drag and drag.inline and drag.target == t and drag.wanted or t
	if not drag then
		for _,axis in ipairs(ktPlaceDragAxes) do
			if math.abs(t[axis] - axisBase(t,axis)) > 10.001 then
				t.precisionBase = pose(t)
				break
			end
		end
	end
	-- SetValue may synchronously raise a Changed event.
	self.bSyncPrecision = true
	for _,key in ipairs(axes) do
		-- World position follows the pending preview. The editable fields stay relative.
		if key ~= "Turn" and key ~= "Size" then
			local world = child("World"..key)
			if world then world:SetText(string.format("%s  %.3f", key, p[key:lower()])) end
		end
		local value = axisValue(t, p, key)
		local size = key == "Size"
		local limit = size and 100 or key == "Turn" and 180 or 10
		local rail = size and math.log(math.max(0.1,value)) * 100 / math.log(10) or value
		local enabled = not self.bPlaceSubmitPending and (not drag or drag.inline)
			and ((size and self:CanScalePlacementTarget()) or (not size and canMove))
		if not sliding then
			for _,prefix in ipairs({"Rail","Minus","Plus","Value"}) do child(prefix..key):Enable(enabled == true) end
		end
		local slider, field = child("Rail"..key), child("Value"..key)
		local thumb = math.max(-limit,math.min(limit,rail))
		if slider:GetValue() ~= thumb then slider:SetValue(thumb) end
		local display = size and string.format("%.2f",value) or string.format("%+.1f",value)
		if not size and key ~= "Turn" and math.abs(value*10 - math.floor(value*10+0.5)) > 0.001 then
			display = FormatPlaceNum(value)
		end
		if field:GetText() ~= display and not (field.HasFocus and field:HasFocus()) then field:SetText(display) end
	end
	self.bSyncPrecision = false
end

function NexusBugReport:StartPrecisionDrag()
	local t = self.tPlaceTarget
	local start = pose(t)
	self.tPlaceDrag = {inline=true,target=t,origin=start,applied=start,wanted=pose(t),zone=GameLib.GetCurrentZoneId()}
	return self.tPlaceDrag
end

function NexusBugReport:SetPrecisionValue(key, value)
	local t, drag = self.tPlaceTarget, self.tPlaceDrag
	if not t or not (t.x and t.y and t.z and t.yaw) or self.strStudioPage ~= "Move" or self.bPlaceSubmitPending or self.bPlaceFlagDup
		or (drag and (not drag.inline or drag.target ~= t)) then return end
	local size = key == "Size"
	if size and not self:CanScalePlacementTarget() or not size and not self:CanMovePlacementTarget() then return end
	local limit = size and 10 or key == "Turn" and 180 or 10
	if not value or value ~= value or value > limit or value < (size and 0.1 or -limit) then
		self:RefreshPrecision()
		self:ShowPlacementStatus(size and "Enter a size from 0.1 to 10." or key=="Turn" and "Enter -180 to 180 degrees."
			or "Enter an offset from -10 to 10 metres. Use Orbit or the nudge pad for longer moves.", "warn")
		return
	end
	local sliding = drag ~= nil
	if not drag then drag = self:StartPrecisionDrag() end
	if size then
		drag.wanted.scale = ClampPlaceScale(value)
	elseif key == "Turn" then
		drag.wanted.yaw = ((t.oyaw or 0) + math.rad(value)) % (2*math.pi)
	else
		local axis = key:lower()
		drag.wanted[axis] = axisBase(t,axis) + value
	end
	if sliding then self:RefreshPrecision(true) else self:RefreshPlacementControls() end
	self:WakePlaceDrag()
end

function NexusBugReport:OnPrecisionSlide(handler, control, value)
	if self.bSyncPrecision or handler ~= control then return end
	local key = control:GetName():sub(5)
	local n = tonumber(value) or control:GetValue()
	if not n then return end
	self:SetPrecisionValue(key, key=="Size" and 10^(n/100) or n)
end

function NexusBugReport:OnPrecisionStep(button)
	local key = button:GetName():match("^Plus(.+)$")
	local direction = key and 1 or -1
	key = key or button:GetName():sub(6)
	local t,drag = self.tPlaceTarget,self.tPlaceDrag
	if not t then return end
	local v = axisValue(t, drag and drag.wanted or t, key)
	local step = key=="Turn" and 5 or key=="Size" and 0.1 or self.nPlaceStep or 0.5
	local nextValue = v + step * direction
	if key=="Turn" then nextValue = (nextValue + 180) % 360 - 180 end
	self:SetPrecisionValue(key, nextValue)
end

function NexusBugReport:OnPrecisionReturn(field)
	local raw = TrimText(field:GetText() or "")
	if field.ClearFocus then field:ClearFocus() end
	self:SetPrecisionValue(field:GetName():sub(6), raw:match("^[+-]?%d*%.?%d+$") and tonumber(raw))
end
end

function NexusBugReport:InitPlaceDragControls()
	self.wndPlaceOrbitOpen = self.wndPlacement:FindChild("PlaceOrbitOpen")
	self.wndPlaceDragOpen = self.wndPlacement:FindChild("PlaceDragOpen")
	self.wndPlaceDrag = self.wndPlacement:FindChild("PlaceDrag")
	self.wndPlaceDragDone = self.wndPlaceDrag:FindChild("PlaceDragDone")
	self.tPlaceDragSliders = {}
	for _, axis in ipairs(ktPlaceDragAxes) do
		local wnd = self.wndPlaceDrag:FindChild("PlaceDragAxis" .. axis:upper())
		wnd:SetData(axis)
		self.tPlaceDragSliders[axis] = wnd
	end
end

function NexusBugReport:RefreshPlaceDragButton()
	if self.wndPlaceDragOpen then
		local ready = self.tPlaceDrag == nil and self:CanMovePlacementTarget()
			and not self.bPlaceSubmitPending and not self.bPlaceFlagDup
		self.wndPlaceDragOpen:Enable(ready)
		-- The client may still have the pre-Orbit PlacementForm after /reloadui.
		local orbit = ready and Vector3 ~= nil and GameLib.WorldLocToScreenPoint ~= nil
		if self.wndPlaceOrbitOpen then self.wndPlaceOrbitOpen:Enable(orbit) end
	end
end

function NexusBugReport:StopPlaceDragTimer()
	if self.timerPlaceDrag then
		self.timerPlaceDrag:Stop()
		self.timerPlaceDrag = nil
	end
end

function NexusBugReport:StopPlaceDrag()
	if not self.tPlaceDrag then return end
	self:StopPlaceOrbit()
	self.tPlaceDrag = nil
	self:StopPlaceDragTimer()
	self:SetStudioOverlay(self.wndPlaceDrag, false)
	self:RefreshPlacementControls()
end

function NexusBugReport:OnPlaceDragOpen()
	if not self.wndPlaceDrag or self.tPlaceDrag or not self:CanMovePlacementTarget()
		or self.bPlaceSubmitPending or self.bPlaceFlagDup then return end
	local t = self.tPlaceTarget
	if not (t.x and t.y and t.z and t.yaw) then return end
	local origin = { x = t.x, y = t.y, z = t.z, yaw = t.yaw }
	for _, slider in pairs(self.tPlaceDragSliders) do
		slider:SetValue(0)
		slider:Enable(true)
	end
	self.wndPlaceDragDone:Enable(true)
	self.tPlaceDrag = {
		target = t,
		origin = origin,
		wanted = { x = t.x, y = t.y, z = t.z, yaw = t.yaw },
		applied = origin,
		zone = GameLib.GetCurrentZoneId(),
	}
	self:RefreshPlaceDragButton()
	self.wndPlaceDrag:FindChild("DragFeedback"):SetText(self.wndPlaceCoordsText:GetText())
	self:SetStudioOverlay(self.wndPlaceDrag, true)
	self.wndPlaceDrag:ToFront()
end

function NexusBugReport:OnPlaceDragAxis(wndHandler, wndControl, value)
	local drag = self.tPlaceDrag
	if not drag or drag.orbit or drag.finishing or wndHandler ~= wndControl then return end
	local axis = wndControl:GetData()
	if self.tPlaceDragSliders[axis] ~= wndControl then return end
	local offset = tonumber(value) or wndControl:GetValue()
	if not offset or offset ~= offset then return end
	-- SliderBarChanging proposes a value without moving the stock client's thumb.
	if wndControl:GetValue() ~= offset then wndControl:SetValue(offset) end
	drag.wanted[axis] = drag.origin[axis] + offset
	self:WakePlaceDrag()
end

function NexusBugReport:FinishPlaceDrag(cancel)
	local drag = self.tPlaceDrag
	if not drag then return end
	if drag.orbit and not drag.finishing then
		if not cancel then self:OnPlaceOrbitFrame() end
		if self.tPlaceDrag ~= drag then return end
		self:StopPlaceOrbit()
	end
	drag.finishing = true
	if cancel then drag.wanted = drag.origin end
	for _, slider in pairs(self.tPlaceDragSliders) do slider:Enable(false) end
	self.wndPlaceDragDone:Enable(false)
	self:WakePlaceDrag()
end

function NexusBugReport:OnPlaceDragDone()
	self:FinishPlaceDrag(false)
end

function NexusBugReport:OnPlaceDragCancel()
	self:FinishPlaceDrag(true)
end

function NexusBugReport:WakePlaceDrag()
	if not self.timerPlaceDrag then
		self.timerPlaceDrag = ApolloTimer.Create(kPlaceDragInterval, true, "OnPlaceDragTick", self)
	end
	self:OnPlaceDragTick()
end

local function CanContinueDrag(self, drag)
	return drag.target == self.tPlaceTarget and (self:CanMovePlacementTarget()
		or (drag.inline and self:CanScalePlacementTarget() and SamePlaceDragPose(drag.wanted, drag.applied)))
end

function NexusBugReport:OnPlaceDragTick()
	local drag = self.tPlaceDrag
	if not drag then return end
	if drag.zone ~= GameLib.GetCurrentZoneId() or not CanContinueDrag(self, drag) then
		self:StopPlaceDrag()
		return
	end
	local now = GameLib.GetGameTime()
	if drag.pending then
		if now - drag.pending.sentAt >= kPlaceDragTimeout then
			if self:IsEditingStaged() then self:CancelStagedPlacement() else self.tPlaceTarget = nil end
			self:StopPlaceDrag()
			self:RefreshPlacementReadout()
			self:RefreshPlacementControls()
			self:ShowPlacementStatus("Preview timed out. Select the object again to continue.", "err")
		end
		return
	end
	local move = not SamePlaceDragPose(drag.wanted, drag.applied)
	if not move and drag.wanted.scale == drag.applied.scale then
		if drag.finishing or drag.inline then self:StopPlaceDrag() else self:StopPlaceDragTimer() end
		return
	end
	local last = self.fPlaceDragLastSent
	if last and now >= last and now - last < kPlaceDragInterval then return end

	-- Each reply acknowledges one command. Keep the other component at its
	-- last confirmed value, even when Cancel is queued during a resize.
	local pose = move and drag.wanted or drag.applied
	local p = { x = pose.x, y = pose.y, z = pose.z, yaw = pose.yaw, sentAt = now }
	local command
	if move then
		p.kind, p.scale = "state", drag.applied.scale
		command = string.format("/s !place set %.3f %.3f %.3f %.4f", p.x, p.y, p.z, p.yaw)
	else
		if not self:CanScalePlacementTarget() then self:StopPlaceDrag() return end
		p.kind, p.scale = "scale", drag.wanted.scale
		-- Preserve the third decimal of the entry scale on Cancel.
		command = "/s !place scale " .. FormatPlaceNum(p.scale)
	end
	if self:SendPlaceCommand(command) then
		self.fPlaceDragLastSent = now
		drag.pending = p
	end
end

function NexusBugReport:ObservePlaceDragReply(kind, data)
	local drag = self.tPlaceDrag
	if not drag then return end
	if not CanContinueDrag(self, drag) or kind == "reset" then
		self:StopPlaceDrag()
	elseif drag.pending and (kind == "err" or (kind == drag.pending.kind and data.ok == false)) then
		self:StopPlaceDrag()
	elseif drag.pending and kind == drag.pending.kind and data.ok == true
		and (data.row == drag.target.row or drag.target.row == "?")
		and ((kind == "state" and SamePlaceDragPose(drag.pending, data))
			or (kind == "scale" and drag.target.scale == drag.pending.scale and tonumber(data.scale) == drag.pending.scale
				and (not drag.target.add or not data.unit or data.unit == drag.target.unit))) then
		drag.applied = drag.pending
		drag.pending = nil
		self:OnPlaceDragTick()
	end
end

-- Orbit is a preview-only alternative to the sliders. Apollo owns the mouse
-- grab on each Moveable window. Read only deltas from the last known offsets,
-- never treating a camera pan or a layout change as an edit.
do
local handles = {
	{ "x", "X", "ffff8478" }, { "y", "Y", "ff80efae" }, { "z", "Z", "ff71c4ff" },
	{ "yaw", "Turn", "ffffd16d" }, { "scale", "Size", "ffdbabff" },
}
local function project(x, y, z)
	local ok, p = pcall(GameLib.WorldLocToScreenPoint, Vector3.New(x, y, z))
	if ok and p and p.x and p.y and math.abs(p.x) < 1e6 and math.abs(p.y) < 1e6 then return p end
end

local function hideHandle(h)
	if h.left then h.wnd:Show(false, true) end
	h.left, h.top, h.held = nil, nil, nil
end

local function readHandle(self, h, drag)
	if not h.left then return end
	local l, t = h.wnd:GetAnchorOffsets()
	local dx, dy = l - h.left, t - h.top
	h.held = h.held and h.wnd:ContainsMouse()
	if dx == 0 and dy == 0 then return end
	h.left, h.top, h.held = l, t, true
	-- Idle handles must never lock the editor or send a command.
	if not drag then drag = self:StartPrecisionDrag() end
	local w, axis = drag.wanted, h.axis
	if axis == "yaw" then
		w.yaw = (w.yaw + math.rad(dx)) % (2 * math.pi)
	elseif axis == "scale" then
		w.scale = ClampPlaceScale(w.scale - dy / 100)
	else
		local amount = (dx * h.ux + dy * h.uy) / h.pixels
		local start = drag.origin[axis]
		w[axis] = math.max(start - 10, math.min(start + 10, w[axis] + amount))
	end
	return drag
end

local function line(o, x, y, u, v, width, color)
	local i = o.count + 1
	o.count = i
	local a, b, c, d = math.floor(x), math.floor(y), math.floor(u), math.floor(v)
	local item = o.lines[i]
	if item then
		local n = item.pixie.loc.nOffsets
		if n[1] == a and n[2] == b and n[3] == c and n[4] == d and item.color == color and item.pixie.fWidth == width then return end
		n[1], n[2], n[3], n[4] = a, b, c, d
		item.pixie.fWidth = width
		item.color, item.pixie.cr = color, ApolloColor.new(color)
		o.canvas:UpdatePixie(item.id, item.pixie)
	else
		local pixie = { loc = { nOffsets = { a,b,c,d } }, bLine = true, fWidth = width, cr = ApolloColor.new(color) }
		o.lines[i] = { id = o.canvas:AddPixie(pixie), pixie = pixie, color = color }
	end
end

local function drawOrbit(self, w, o)
	local width, height = o.width, o.height
	local p = project(w.x, w.y, w.z)
	if not p or p.x < 0 or p.x > width or p.y < 0 or p.y > height then return false end
	local x, y = p.x, p.y
	local px, py, pz = project(w.x+.25,w.y,w.z), project(w.x,w.y+.25,w.z), project(w.x,w.y,w.z+.25)
	if not px or not py or not pz then return false end
	-- Local screen basis in pixels/metre. Keep the ring readable at different zooms.
	local ax, ay, bx, by = 4*(px.x-x), 4*(px.y-y), 4*(pz.x-x), 4*(pz.y-y)
	local span = math.sqrt(ax*ax + bx*bx)
	if span < 1 or span > 5000 then return false end
	local radius = 93 / span
	local function ring(angle)
		local s, c = -math.sin(angle)*radius, -math.cos(angle)*radius
		return x + ax*s + bx*c, y + ay*s + by*c
	end
	local l,t,r,b = self.wndPlacement:GetAnchorOffsets()
	local fl,ft,fr,fb = self.wndPlacement:GetAnchorPoints()
	l, t, r, b = l+fl*width, t+ft*height, r+fr*width, b+fb*height
	local taken = {}
	-- Reserve the pointer's handle first, so crossing another label during
	-- a long drag hides the idle label instead of stealing the mouse grab.
	for _,h in ipairs(o) do
		if h.held then taken[#taken+1] = { h.left, h.top, h.left+2*h.hw, h.top+32, h } end
	end
	local function place(h, cx, cy)
		local hw = h.hw
		local left, top = math.floor(cx-hw), math.floor(cy-16)
		if h.held then left, top = h.left, h.top end
		local right, bottom = left+2*hw, top+32
		-- Never layer an input window on top of Studio or a second handle.
		if left < 0 or top < 0 or right > width or bottom > height
			or (left < r and right > l and top < b and bottom > t) then return false end
		for _, box in ipairs(taken) do
			if h ~= box[5] and left < box[3]+4 and right > box[1]-4
				and top < box[4]+4 and bottom > box[2]-4 then return false end
		end
		if not h.held then taken[#taken+1] = { left,top,right,bottom } end
		local hidden = not h.left
		if left ~= h.left or top ~= h.top then
			h.wnd:SetAnchorOffsets(left, top, right, bottom)
			h.left, h.top = h.wnd:GetAnchorOffsets()
		end
		if hidden then h.wnd:Show(true, true) end
		return true
	end

	o.count = 0
	local u,v = ring(0)
	for i=1,32 do
		local a,b = ring(i*math.pi/16)
		line(o,u,v,a,b,2,"e0ffc562")
		u,v = a,b
	end
	-- TSV heading zero faces -Z. The spoke follows the requested yaw.
	u,v = ring(w.yaw)
	line(o,x,y,u,v,4,"ffffd16d")
	local function arrow(h, dx, dy)
		local len = math.sqrt(dx*dx+dy*dy)
		if len < 0.08*span or len > 5000 then hideHandle(h) return end
		local a,b = dx/len, dy/len
		if not h.held then h.ux,h.uy,h.pixels = a,b,math.max(24,len) end
		local shown = place(h,x+a*140,y+b*140) or place(h,x+a*185,y+b*185)
		if not shown then hideHandle(h) return end
		local tx,ty = x+a*114,y+b*114
		line(o,x,y,tx,ty,6,"dd091625")
		line(o,x,y,tx,ty,3,h.color)
		for _,side in ipairs({-1,1}) do
			line(o,tx,ty,tx-11*a+side*6*b,ty-11*b-side*6*a,3,h.color)
		end
	end
	arrow(o.x,ax,ay)
	arrow(o.y,4*(py.x-x),4*(py.y-y))
	arrow(o.z,bx,by)
	local function label(h, points)
		for _,pt in ipairs(points) do
			if place(h,x+pt[1],y+pt[2]) then
				line(o,x+pt[1]*.72,y+pt[2]*.72,x+pt[1],y+pt[2],2,h.color)
				return
			end
		end
		hideHandle(h)
	end
	label(o.yaw, {{0,math.max(40,math.sqrt(ay*ay+by*by)*radius)}, {-90,38}, {90,38}})
	if self:CanScalePlacementTarget() and w.scale then
		label(o.scale, {{90,-94},{-90,-94},{90,94},{-90,94}})
	else
		hideHandle(o.scale)
	end
	for i=#o.lines,o.count+1,-1 do
		o.canvas:DestroyPixie(o.lines[i].id)
		o.lines[i] = nil
	end
	return true
end

function NexusBugReport:OnPlaceOrbitFrame()
	local drag = self.tPlaceDrag
	local o = self.tPrecisionOrbit or (drag and drag.orbit)
	if not o or (drag and drag.finishing) then return end
	if o.target ~= self.tPlaceTarget or o.zone ~= GameLib.GetCurrentZoneId()
		or not self:CanMovePlacementTarget() or not self.wndPlacement:IsShown() then
		if self.tPrecisionOrbit then self:StopPrecisionOrbit() else self:StopPlaceDrag() end
		return
	end
	local width, height = o.canvas:GetWidth(), o.canvas:GetHeight()
	if o.width ~= width or o.height ~= height then
		-- Apollo may clamp floating forms when the screen size changes.
		for _,h in ipairs(o) do hideHandle(h) end
		o.width, o.height = width, height
	end
	local changed, started = false, not drag
	for _,h in ipairs(o) do
		if h.axis ~= "scale" or self:CanScalePlacementTarget() then
			local edit = readHandle(self,h,drag)
			if edit then drag, changed = edit, true end
		end
	end
	if changed then
		if drag.inline then
			if started then self:RefreshPlacementControls() else self:RefreshPrecision(true) end
		else
			for axis,slider in pairs(self.tPlaceDragSliders) do slider:SetValue(drag.wanted[axis]-drag.origin[axis]) end
		end
		self:WakePlaceDrag()
		if self.tPlaceDrag ~= drag then return end
	end
	if not drawOrbit(self,drag and drag.wanted or o.target,o) then
		for _,h in ipairs(o) do hideHandle(h) end
		if #o.lines > 0 then o.canvas:DestroyAllPixies() o.lines = {} end
	end
end

local function destroyOrbit(o)
	if o.timer then o.timer:Stop() end
	for _,h in ipairs(o) do h.wnd:Destroy() end
	if o.canvas then o.canvas:Destroy() end
end

local function createOrbit(self, o)
	o.target, o.zone = self.tPlaceTarget, GameLib.GetCurrentZoneId()
	o.canvas = Apollo.LoadForm(self.xmlDoc, "PlaceOrbitCanvas", nil, self)
	if not o.canvas then return false end
	o.canvas:Show(true, true)
	for _,def in ipairs(handles) do
		local wnd = Apollo.LoadForm(self.xmlDoc, "PlaceOrbitHandle", nil, self)
		if not wnd then return false end
		local h = { wnd = wnd, axis = def[1], color = def[3], hw = #def[1] == 1 and 18 or 28 }
		o[h.axis], o[#o+1] = h, h
		wnd:SetText(def[2])
		wnd:SetTextColor(ApolloColor.new(h.color))
		wnd:AddPixie({ bLine = true, fWidth = 2, cr = ApolloColor.new(h.color),
			loc = { nOffsets = { 2, 30, h.hw*2-2, 30 } } })
	end
	o.timer = ApolloTimer.Create(1/30, true, "OnPlaceOrbitFrame", self)
	return true
end

function NexusBugReport:StopPrecisionOrbit()
	if self.tPrecisionOrbit then
		destroyOrbit(self.tPrecisionOrbit)
		self.tPrecisionOrbit = nil
	end
end

-- Keep the handles alive between edits, including while an inline preview is
-- awaiting acknowledgement. Only the explicit Tools view owns Done/Cancel.
function NexusBugReport:RefreshPrecisionOrbit(editing)
	local t = self.tPlaceTarget
	if not editing or not self.wndPlacement:IsShown() or not self.wndPlaceOrbitOpen
		or not Vector3 or not GameLib.WorldLocToScreenPoint or not self:CanMovePlacementTarget()
		or self.bPlaceFlagDup or self.bPlaceSubmitPending or (self.tPlaceDrag and not self.tPlaceDrag.inline)
		or not (t.x and t.y and t.z and t.yaw) then
		self:StopPrecisionOrbit()
		return
	end
	if self.tPrecisionOrbit and self.tPrecisionOrbit.target == t then return end
	self:StopPrecisionOrbit()
	local o = {lines={}}
	if not createOrbit(self,o) then destroyOrbit(o) return end
	self.tPrecisionOrbit = o
	self:OnPlaceOrbitFrame()
end

function NexusBugReport:StopPlaceOrbit()
	local o = self.tPlaceDrag.orbit
	if not o then return end
	destroyOrbit(o)
	self.wndPlaceDrag:FindChild("DragHint"):SetText(o.hint)
	self.wndPlaceDrag:FindChild("DragTitle"):SetText(o.title)
	self.tPlaceDrag.orbit = nil
end

function NexusBugReport:OnPlaceOrbitOpen()
	if self.tPlaceDrag or not Vector3 or not GameLib.WorldLocToScreenPoint then return end
	self:OnPlaceDragOpen()
	local drag = self.tPlaceDrag
	if not drag then return end
	local title, hint = self.wndPlaceDrag:FindChild("DragTitle"), self.wndPlaceDrag:FindChild("DragHint")
	local o = { lines = {}, hint = hint:GetText(), title = title:GetText() }
	drag.orbit = o
	if self:CanScalePlacementTarget() then
		drag.origin.scale = drag.target.scale
		drag.wanted.scale = drag.origin.scale
	end
	if not createOrbit(self,o) then self:StopPlaceDrag() return end
	for _,slider in pairs(self.tPlaceDragSliders) do slider:Enable(false) end
	title:SetText("Orbit   /   Drag X, Y or Z along an arrow (up to 10 m).")
	hint:SetText("Drag Turn sideways." .. (drag.wanted.scale and " Drag Size up to enlarge or down to shrink." or "")
		.. " Adjust the camera to reveal hidden handles. Done keeps the preview. Cancel restores it.")
	self:RefreshStudioLayers()
	self:OnPlaceOrbitFrame()
end
end

function NexusBugReport:OnPlaceSelect()
	pcall(function()
		if not self.bPlacementAllowed then return end
		if self:SendPlaceCommand("/s !place select") then
			self:ClosePlaceMine()
			self:ClosePlaceNearby()
			self:ClosePlaceSimilar()
			self:ClosePlaceSuggestions()
			self:ClosePlacePostures()
			self:ShowPlacementStatus("Selecting current target...", "info")
		end
	end)
end

function NexusBugReport:ClosePlaceNearby()
	self:SetStudioOverlay(self.wndPlaceNearby, false)
end

function NexusBugReport:ScanPlaceNearby(nRadius)
	if not self.wndPlaceNearby or not self.wndPlacement:IsShown() then return end
	local bSent = self:SendPlaceCommand(string.format("/s !place nearby %d", nRadius))
	if bSent then self.nPlaceNearbyRadius = nRadius end
	for strName, nPreset in pairs(ktPlaceNearbyRadii) do
		self.wndPlaceNearby:FindChild(strName):SetCheck(nPreset == (self.nPlaceNearbyRadius or 25))
	end
	if not bSent then return end
	self:ClosePlaceMine()
	self:ClosePlaceSimilar()
	self:ClosePlaceSuggestions()
	self:ClosePlacePostures()
	self:ClosePlacePatrol()
	self.tPlaceNearbyItems = nil
	self:SetStudioOverlay(self.wndPlaceNearby, true)
	self:RenderPlaceNearby()
end

function NexusBugReport:OnPlaceNearby()
	self:ScanPlaceNearby(self.nPlaceNearbyRadius or 25)
end

function NexusBugReport:OnPlaceNearbyRadius(wndHandler)
	local nRadius = ktPlaceNearbyRadii[wndHandler:GetName()]
	if nRadius then self:ScanPlaceNearby(nRadius) end
end

function NexusBugReport:OnPlaceNearbyFilter(wndHandler)
	self.strPlaceNearbyFilter = ktPlaceNearbyFilters[wndHandler:GetName()]
	self:RenderPlaceNearby()
end

function NexusBugReport:RenderPlaceNearby()
	local wndList = self.wndPlaceNearbyList
	for _, wnd in ipairs(self.tPlaceNearbyRows or {}) do wnd:Destroy() end
	self.tPlaceNearbyRows = {}
	local strFilter = self.strPlaceNearbyFilter or "all"
	for strName, strPreset in pairs(ktPlaceNearbyFilters) do
		self.wndPlaceNearby:FindChild(strName):SetCheck(strPreset == strFilter)
	end
	local tItems = self.tPlaceNearbyItems
	for _, tItem in ipairs(tItems or {}) do
		local nRow = tonumber(tItem.row) or 0
		local bUntargetable = tItem.t == false
		local stage = tonumber(tItem.stage)
		local bScript = self.bPlaceScriptSpawns and tItem.script_spawn == true and nRow == 0
		if strFilter == "all" or (strFilter == "props" and bUntargetable) or (strFilter == "editable" and (stage or nRow > 0 or bScript)) then
			local wnd = Apollo.LoadForm(self.xmlDoc, "PlaceNearbyRow", wndList, self)
			local nTop = #self.tPlaceNearbyRows * 42
			wnd:SetAnchorOffsets(0, nTop, -18, nTop + 42)
			wnd:SetData(tItem.eid)
			local strName = tItem.name ~= "" and tItem.name or nil
			wnd:FindChild("NearbyName"):SetText(strName or string.format("Creature #%.0f", tonumber(tItem.cid) or 0))
			local wndBadges = wnd:FindChild("NearbyBadges")
			local strSource = stage and string.format("Staged #%d  •  Edit preview",stage) or nRow > 0 and string.format("s%07.0f", nRow)
				or bScript and "[Script spawn]" or self.bPlaceScriptSpawns and "[Read-only]" or "[Script]"
			wndBadges:SetText((bUntargetable and "[Untargetable]  " or "") .. strSource)
			if stage then
				wndBadges:SetTextColor(ApolloColor.new("ff88edc6"))
				wnd:SetTooltip("Edit this staged preview. Update saves it in the same queue slot.")
			elseif bScript then wnd:SetTooltip(PlaceScriptSource(tItem) or "Script spawn. Suggestions are applied manually.")
			elseif nRow == 0 then wndBadges:SetTextColor(ApolloColor.new("ff93a5b3")) end
			wnd:FindChild("NearbyDistance"):SetText(string.format("%.1fm", tonumber(tItem.d) or 0))
			self.tPlaceNearbyRows[#self.tPlaceNearbyRows + 1] = wnd
		end
	end
	wndList:ArrangeChildrenVert()
	if not tItems then
		self.wndPlaceNearbyStatus:SetText("Looking for nearby objects...")
	elseif #self.tPlaceNearbyRows == 0 then
		self.wndPlaceNearbyStatus:SetText(#tItems == 0 and "No nearby objects found." or "No objects match this filter.")
	else
		self.wndPlaceNearbyStatus:SetText(string.format("Showing %d of %d within %dm.", #self.tPlaceNearbyRows, #tItems, self.nPlaceNearbyRadius))
	end
end

function NexusBugReport:OnPlaceNearbyRow(wndHandler)
	if not self.wndPlaceNearby:IsShown() then return end
	local nEntity = wndHandler:GetData()
	if type(nEntity) ~= "number" or nEntity < 1 or nEntity > 4294967295 or nEntity ~= math.floor(nEntity) then return end
	if self:SendPlaceCommand(string.format("/s !place select %.0f", nEntity)) then
		self:ClosePlaceNearby()
		self:ShowPlacementStatus("Selecting nearby object...", "info")
	end
end

function NexusBugReport:OnPlaceSimilar()
	if not self:CanComparePlacementTarget() or not self:SendPlaceCommand("/s !place similar") then return end
	self:ClosePlaceNearby()
	self:ClosePlaceSuggestions()
	self:ClosePlacePostures()
	self:ClosePlacePatrol()
	self.tPlaceSimilar = nil
	self:SetStudioOverlay(self.wndPlaceSimilar, true)
	self:RenderPlaceSimilar()
end

function NexusBugReport:ClosePlaceSimilar()
	self:SetStudioOverlay(self.wndPlaceSimilar, false)
	self.tPlaceSimilar = nil
end

function NexusBugReport:RenderPlaceSimilar()
	for _, wnd in ipairs(self.tPlaceSimilarRows or {}) do wnd:Destroy() end
	self.tPlaceSimilarRows = {}
	local tResults = self.tPlaceSimilar
	local tTarget = self.tPlaceTarget
	local bReadOnly = not self:CanComparePlacementTarget() or (tResults and tResults.read_only == true)
	local tSwap = tTarget.swap
	for _, tItem in ipairs(tResults and tResults.items or {}) do
		local wnd = Apollo.LoadForm(self.xmlDoc, "PlaceSimilarRow", self.wndPlaceSimilarList, self)
		local nTop = #self.tPlaceSimilarRows * 42
		wnd:SetAnchorOffsets(0, nTop, -18, nTop + 42)
		wnd:SetData(tItem.creature)
		wnd:Enable(not bReadOnly)
		local strName = tItem.name ~= "" and tItem.name or ("Creature #" .. tostring(tItem.creature))
		wnd:FindChild("SimilarName"):SetText(strName)
		wnd:FindChild("SimilarModel"):SetText(tItem.model or "")
		wnd:FindChild("SimilarPreview"):Show(tSwap ~= nil and tSwap.creature == tItem.creature)
		self.tPlaceSimilarRows[#self.tPlaceSimilarRows + 1] = wnd
	end
	self.wndPlaceSimilarList:ArrangeChildrenVert()
	local strStatus = "Choose a model to preview. Use Back to submit a swap."
	if not tResults then
		strStatus = "Looking for similar props..."
	elseif bReadOnly then
		strStatus = "This object is read-only. Report suggested changes in the Bug tab."
	elseif #tResults.items == 0 then
		strStatus = "No similar props found."
	elseif tSwap then
		strStatus = "Previewing " .. tSwap.name .. ". Use Original to compare."
	end
	self.wndPlaceSimilarStatus:SetText(strStatus)
end

function NexusBugReport:OnPlaceSimilarRow(wndHandler)
	if not self.wndPlaceSimilar:IsShown() or not self:CanComparePlacementTarget() or not self.tPlaceSimilar
		or self.tPlaceSimilar.read_only then return end
	local nCreature = wndHandler:GetData()
	if type(nCreature) ~= "number" or nCreature < 1 or nCreature > 2147483647 or nCreature ~= math.floor(nCreature) then return end
	if self:SendPlaceCommand(string.format("/s !place swap %.0f", nCreature)) then
		self.wndPlaceSimilarStatus:SetText("Loading preview...")
	end
end

function NexusBugReport:OnPlaceOriginal()
	if self:CanEditPlacementTarget() and self.tPlaceTarget.swap then
		self:SendPlaceCommand("/s !place original")
	end
end

function NexusBugReport:RefreshPlaceSuggestionButtons()
	local bShow = self.bPlacementAllowed and self.bPlaceViews
	local tPending = self.tPlaceTarget and self.tPlaceTarget.pending
	self.wndPlaceSuggestionsBtn:Show(bShow == true)
	self.wndPlaceSuggestionsBtn:Enable(self:CanComparePlacementTarget())
	self.wndPlaceViewingBtn:Show(bShow == true)
	self.wndPlaceViewingBtn:Enable(not self:IsEditingStaged())
	local bProposals = self.bPlacementAllowed and self.bPlaceProposals == true
	self.wndPlaceQueueBtn:Show(bProposals or self.bPlaceScriptSpawns == true)
	self.wndPlaceQueueBtn:SetText(bProposals and string.format("Staged (%d)", self.nPlaceStageCount or 0) or "Queue")
	if self.bPrecision then self.fnStudioChild("BrowseQueue"):SetText(string.format("Staged edits (%d)",self.nPlaceStageCount or 0)) end
	self.wndPlacement:FindChild("ToQueue"):SetText(bProposals and string.format("     Queue  %d", self.nPlaceStageCount or 0) or "Proposals")
	self.wndPlaceMineBtn:Show(bProposals)
	self.wndPlaceSuggestionsBtn:SetText(tPending and ("Suggestions (" .. #tPending .. ")") or "Suggestions")
	self.wndPlaceViewingBtn:SetText("Viewing (" .. #(self.tPlaceViews or {}) .. ")")
end

function NexusBugReport:OpenPlaceSuggestions(bViewing, bQueue)
	self:ClosePlaceMine()
	self:ClosePlaceNearby()
	self:ClosePlaceSimilar()
	self:ClosePlacePostures()
	self:ClosePlacePatrol()
	self.bPlaceShowingViews = bViewing
	self.bPlaceShowingQueue = bQueue
	self:SetStudioOverlay(self.wndPlaceSuggestions, true)
	self:RenderPlaceSuggestions()
end

function NexusBugReport:OnPlaceSuggestions()
	if self.bPlaceViews and self:CanComparePlacementTarget() then
		self:OpenPlaceSuggestions(false)
	end
end

function NexusBugReport:OnPlaceShowViews()
	if not self.bPlaceViews or not self.bPlacementAllowed then return end
	self:OpenPlaceSuggestions(true)
	if self.bPlaceScriptSpawns then self:SendPlaceCommand("/s !place views") end
end

function NexusBugReport:OnPlaceQueue()
	if (not self.bPlaceScriptSpawns and not self.bPlaceProposals) or not self:SendPlaceCommand("/s !place batch") then return end
	self.tPlaceQueue = nil
	self:OpenPlaceSuggestions(false, true)
end

function NexusBugReport:ClosePlaceSuggestions()
	self:SetStudioOverlay(self.wndPlaceSuggestions, false)
	self.bPlaceShowingQueue = false
end

function NexusBugReport:OnPlaceBatchAction(wndHandler)
	if not self.bPlaceProposals or not self.bPlaceShowingQueue or not self.wndPlaceSuggestions:IsShown()
		or self:IsEditingStaged() or self.bPlaceSubmitPending or #(self.tPlaceQueue or {}) == 0 then return end
	local bSubmit = wndHandler:GetName() == "PlaceBatchSubmit"
	if self:SendPlaceCommand(bSubmit and "/s !place batch submit" or "/s !place batch clear") then
		self.bPlaceBatchPending = true
		self.bPlaceSubmitPending = true
		self.timerPlaceSubmit = ApolloTimer.Create(kPlaceSubmitTimeoutSec, false, "OnPlaceSubmitTimeout", self)
		self:RenderPlaceSuggestions()
		self.wndPlaceSuggestionsStatus:SetText(bSubmit and "Submitting batch..." or "Clearing staged edits...")
	end
end

function NexusBugReport:OnPlaceStageRemove(wndHandler)
	if not self.bPlaceProposals or not self.bPlaceShowingQueue or not self.wndPlaceSuggestions:IsShown()
		or self:IsEditingStaged() or self.bPlaceSubmitPending then return end
	local nIndex = wndHandler:GetData()
	if type(nIndex) == "number" and self.tPlaceQueue and self.tPlaceQueue[nIndex]
		and self:SendPlaceCommand(string.format("/s !place batch remove %d", nIndex)) then
		self.bPlaceBatchPending = true
		self.bPlaceSubmitPending = true
		self.timerPlaceSubmit = ApolloTimer.Create(kPlaceSubmitTimeoutSec, false, "OnPlaceSubmitTimeout", self)
		self:RenderPlaceSuggestions()
	end
end

local function IsPositivePlaceId(id)
	return type(id) == "number" and id >= 1 and id < 2^53 and id == math.floor(id)
end

local function IsPlaceProposalId(id)
	return type(id) == "string" and #id <= 19 and id:match("^[1-9]%d*$") ~= nil
end

local ktPlaceReviewStatus = { pending = "Pending", approved = "Approved", applied = "Applied", rejected = "Rejected" }
local ktPlaceVerdict = { fixed = "Confirmed fixed", unfixed = "Unfixed" }

function NexusBugReport:ClosePlaceMine()
	if self.timerPlaceMine then self.timerPlaceMine:Stop() self.timerPlaceMine = nil end
	self:SetStudioOverlay(self.wndPlaceMine, false)
	self.tPlaceMineLoad = nil
	self.tPlaceMinePicked = nil
	if self.wndPlaceVerifyNote then self.wndPlaceVerifyNote:SetText("") end
end

function NexusBugReport:RequestPlaceMine(strBefore)
	if not self.bPlaceProposals or not self.wndPlaceMine:IsShown() or self.strPlaceWithdrawing or self.tPlaceVerifying then return false end
	if strBefore ~= "0" and not IsPlaceProposalId(strBefore) then return false end
	local strCommand = strBefore == "0" and "/s !place mine" or "/s !place mine " .. strBefore
	if not self:SendPlaceCommand(strCommand) then return false end
	self.strPlaceMineBefore = strBefore
	self.tPlaceMineLoad = nil
	return true
end

function NexusBugReport:OnPlaceMine()
	if not self.bPlaceProposals or not self.bPlacementAllowed then return end
	self:ClosePlaceNearby()
	self:ClosePlaceSimilar()
	self:ClosePlaceSuggestions()
	self:ClosePlacePostures()
	self:ClosePlacePatrol()
	if not self.wndPlaceMine:IsShown() then
		self.tPlaceMineRows = nil
		self.strPlaceMineNext = nil
		self:SetStudioOverlay(self.wndPlaceMine, true)
		self:RenderPlaceMine()
		self.timerPlaceMine = ApolloTimer.Create(8, true, "OnPlaceMineRefresh", self)
	end
	self:RequestPlaceMine("0")
end

function NexusBugReport:OnPlaceMineOlder()
	self:RequestPlaceMine(self.strPlaceMineNext)
end

function NexusBugReport:OnPlaceMineRefresh()
	self:RequestPlaceMine(self.strPlaceMineBefore or "0")
end

function NexusBugReport:RenderPlaceMine()
	if not self.wndPlaceMine:IsShown() then return end
	local strPicked = self.tPlaceMinePicked and self.tPlaceMinePicked.id
	self.tPlaceMinePicked = nil
	for _, wnd in ipairs(self.tPlaceMineWindows or {}) do wnd:Destroy() end
	self.tPlaceMineWindows = {}
	for _, tItem in ipairs(self.tPlaceMineRows or {}) do
		local wnd = Apollo.LoadForm(self.xmlDoc, "PlaceMineRow", self.wndPlaceMineList, self)
		local nTop = #self.tPlaceMineWindows * 66
		wnd:SetAnchorOffsets(0, nTop, -18, nTop + 66)
		wnd:SetData(tItem)
		local strAction = ktPlaceSuggestionActions[tItem.action] or "Edit"
		wnd:FindChild("PlaceMineRowTitle"):SetText(string.format("#%s  %s", tItem.id, strAction))
		local strStatus = ktPlaceReviewStatus[tItem.status]
		if self.bPlaceVerify and tItem.status == "applied" then
			strStatus = ktPlaceVerdict[tItem.verification_status] or "Awaiting retest"
		end
		wnd:FindChild("PlaceMineRowStatus"):SetText(strStatus)
		local strNote = type(tItem.reviewer_note) == "string" and tItem.reviewer_note ~= ""
			and ("Reviewer: " .. tItem.reviewer_note) or "No reviewer note."
		local strTarget = string.format("World %s  •  Creature #%s", tostring(tItem.world), tostring(tItem.creature or "?"))
		if IsPositivePlaceId(tItem.row) then strTarget = strTarget .. string.format("  •  s%07d", tItem.row) end
		local strBatch = IsPlaceProposalId(tItem.batch) and ("Batch #" .. tItem.batch .. "\n") or ""
		wnd:FindChild("PlaceMineRowNote"):SetText(strTarget .. "\n" .. strNote)
		local strVerdictNote = self.bPlaceVerify and type(tItem.verification_note) == "string" and tItem.verification_note ~= ""
			and ("\nTester: " .. tItem.verification_note) or ""
		wnd:SetTooltip(strBatch .. strTarget .. "\n" .. strNote .. strVerdictNote)
		if tItem.id == strPicked then self.tPlaceMinePicked = tItem end
		self.tPlaceMineWindows[#self.tPlaceMineWindows + 1] = wnd
	end
	self.wndPlaceMineList:ArrangeChildrenVert()
	self.wndPlaceMine:FindChild("PlaceMineOlder"):Enable(IsPlaceProposalId(self.strPlaceMineNext))
	self:RefreshPlaceMineActions()
end

function NexusBugReport:RefreshPlaceMineActions()
	local tItem = self.tPlaceMinePicked
	local bPending = tItem ~= nil and tItem.status == "pending"
	local bVerify = self.bPlaceVerify and tItem ~= nil and tItem.status == "applied"
	local bReady = not self.bPlaceSubmitPending
	local wnd = self.wndPlaceMine:FindChild("PlaceMineWithdraw")
	wnd:Show(not bVerify)
	wnd:Enable(bPending and bReady)
	wnd:SetText(bPending and ("Withdraw #" .. tItem.id) or "Withdraw Selected")
	self.wndPlaceMineList:SetAnchorOffsets(10, 107, -10, bVerify and -82 or -49)
	self.wndPlaceMineVerify:Show(bVerify)
	self.wndPlaceMineVerify:FindChild("PlaceMineConfirmFixed"):Enable(bVerify and bReady)
	self.wndPlaceMineVerify:FindChild("PlaceMineUnfixed"):Enable(bVerify and bReady)
	self.wndPlaceVerifyNote:Enable(bVerify and bReady)
	self.wndPlaceMineStatus:SetText(not self.tPlaceMineRows and "Loading proposals..."
		or #self.tPlaceMineRows == 0 and "No proposals on this page."
		or bVerify and (ktPlaceVerdict[tItem.verification_status]
			and ("Retest recorded for #" .. tItem.id .. ".")
			or ("Record the in-game result for #" .. tItem.id .. "."))
		or self.bPlaceVerify and "Select a proposal to retest or withdraw."
		or "Select a pending proposal to withdraw it.")
end

function NexusBugReport:OnPlaceMineRow(wndHandler)
	if not self.bPlaceProposals or not self.wndPlaceMine:IsShown() then return end
	local tItem = wndHandler:GetData()
	if not self.tPlaceMinePicked or self.tPlaceMinePicked.id ~= tItem.id then
		self.wndPlaceVerifyNote:SetText("")
	end
	self.tPlaceMinePicked = tItem
	self:RefreshPlaceMineActions()
end

function NexusBugReport:OnPlaceMineWithdraw()
	local tItem = self.tPlaceMinePicked
	if not self.bPlaceProposals or not self.wndPlaceMine:IsShown() or self.bPlaceSubmitPending
		or not tItem or tItem.status ~= "pending" or not IsPlaceProposalId(tItem.id) then return end
	if self:SendPlaceCommand("/s !place withdraw " .. tItem.id) then
		self.strPlaceWithdrawing = tItem.id
		self.bPlaceSubmitPending = true
		self.timerPlaceSubmit = ApolloTimer.Create(kPlaceSubmitTimeoutSec, false, "OnPlaceSubmitTimeout", self)
		self:RefreshPlaceMineActions()
		self.wndPlaceMineStatus:SetText("Withdrawing proposal #" .. tItem.id .. "...")
	end
end

function NexusBugReport:OnPlaceMineVerify(wndHandler)
	local tItem = self.tPlaceMinePicked
	if not self.bPlaceVerify or not self.wndPlaceMine:IsShown() or self.bPlaceSubmitPending
		or not tItem or tItem.status ~= "applied" or not IsPlaceProposalId(tItem.id) then return end
	local strVerdict = wndHandler:GetName() == "PlaceMineConfirmFixed" and "fixed" or "unfixed"
	local strNote = SanitizePlaceNote(self.wndPlaceVerifyNote:GetText(), kPlaceVerifyNoteMaxChars)
	local strCommand = "/s !place verify " .. tItem.id .. " " .. strVerdict
	if strNote ~= "" then strCommand = strCommand .. " " .. strNote end
	if self:SendPlaceCommand(strCommand) then
		self.tPlaceMineLoad = nil
		self.tPlaceVerifying = { id = tItem.id, verdict = strVerdict }
		self.bPlaceSubmitPending = true
		self.timerPlaceSubmit = ApolloTimer.Create(kPlaceSubmitTimeoutSec, false, "OnPlaceSubmitTimeout", self)
		self:RefreshPlaceMineActions()
		self.wndPlaceMineStatus:SetText("Saving retest for #" .. tItem.id .. "...")
	end
end

function NexusBugReport:HandlePlaceMinePayload(strKind, data)
	if not self.bPlaceProposals then return end
	if strKind == "withdrawn" then
		if data.id ~= self.strPlaceWithdrawing then return end
		self:ClearPlaceSubmitPending()
		for i, tItem in ipairs(self.tPlaceMineRows or {}) do
			if tItem.id == data.id then table.remove(self.tPlaceMineRows, i) break end
		end
		self:RenderPlaceMine()
		self.wndPlaceMineStatus:SetText("Proposal #" .. data.id .. " withdrawn.")
		return
	end
	if strKind == "verified" then
		local tSent = self.tPlaceVerifying
		if not self.bPlaceVerify or not tSent or data.id ~= tSent.id or data.verification_status ~= tSent.verdict then return end
		self:ClearPlaceSubmitPending()
		for _, tItem in ipairs(self.tPlaceMineRows or {}) do
			if tItem.id == data.id then
				tItem.verification_status = data.verification_status
				tItem.verification_note = data.verification_note
				break
			end
		end
		if self.tPlaceMinePicked and self.tPlaceMinePicked.id == data.id then self.wndPlaceVerifyNote:SetText("") end
		self:RenderPlaceMine()
		self.wndPlaceMineStatus:SetText("Retest saved for #" .. data.id .. ".")
		return
	end
	if self.tPlaceVerifying then return end
	if not self.wndPlaceMine:IsShown() then return end
	if strKind == "mine" then
		if data.before ~= self.strPlaceMineBefore or type(data.n) ~= "number" or data.n < 0 or data.n > 10 then return end
		self.tPlaceMineLoad = { count = data.n, next = data.next, items = {} }
	elseif self.tPlaceMineLoad and IsPlaceProposalId(data.id) and ktPlaceReviewStatus[data.status] then
		local items = self.tPlaceMineLoad.items
		items[#items + 1] = data
	end
	local tPage = self.tPlaceMineLoad
	if tPage and #tPage.items == tPage.count then
		self.tPlaceMineRows = tPage.items
		self.strPlaceMineNext = tPage.next
		self.tPlaceMineLoad = nil
		self:RenderPlaceMine()
	end
end

function NexusBugReport:RenderPlaceSuggestions()
	if not self.wndPlaceSuggestions:IsShown() then return end
	for _, wnd in ipairs(self.tPlaceSuggestionRows or {}) do wnd:Destroy() end
	self.tPlaceSuggestionRows = {}

	local tActive = self.tPlaceViews or {}
	local tTarget = self.tPlaceTarget
	local tPending = tTarget and tTarget.pending
	local bViewing = self.bPlaceShowingViews
	local bQueue = self.bPlaceShowingQueue
	local tItems = tPending
	if bViewing then tItems = tActive end
	if bQueue then tItems = self.tPlaceQueue end
	local tViewed = {}
	for _, tView in ipairs(tActive) do
		if type(tView) == "table" and IsPositivePlaceId(tView.id) then tViewed[tView.id] = true end
	end
	for nIndex, tItem in ipairs(tItems or {}) do
		if type(tItem) == "table" and (bQueue or IsPositivePlaceId(tItem.id)) then
			local wnd = Apollo.LoadForm(self.xmlDoc, "PlaceSuggestionRow", self.wndPlaceSuggestionsList, self)
			local nTop = #self.tPlaceSuggestionRows * 50
			wnd:SetAnchorOffsets(0, nTop, -18, nTop + 50)
			local bViewed = tViewed[tItem.id] == true
			if bQueue then wnd:SetData(tItem.edit_key) else wnd:SetData(tItem.id) end
			local bRemove = bQueue and self.bPlaceProposals == true
			local bReopen = bRemove and IsPositivePlaceId(tItem.edit_key)
			wnd:Enable((bRemove and not self:IsEditingStaged()) or (not bQueue and not bViewed and not bViewing))
			local strAction = ktPlaceSuggestionActions[tItem.action] or "Suggestion"
			wnd:FindChild("SuggestionTitle"):SetText(bReopen and string.format("#%d   %s    /    Edit", nIndex, strAction) or bQueue and strAction or string.format("#%.0f  %s", tItem.id, strAction))
			wnd:FindChild("SuggestionState"):SetText(bRemove and "" or bQueue and "Queued" or bViewed and "Viewing" or "View")
			local wndRemove = wnd:FindChild("PlaceStageRemove")
			wndRemove:Show(bRemove)
			wndRemove:Enable(bRemove and not self:IsEditingStaged() and not self.bPlaceSubmitPending)
			wndRemove:SetData(nIndex)
			local bSelectedSuggestion = not bViewing and not bQueue
			local bScript = self.bPlaceScriptSpawns and (tItem.script_spawn == true
				or (bSelectedSuggestion and tTarget and tTarget.script_spawn))
			local strDetail
			if bViewing or bQueue then
				if bScript then strDetail = "Script spawn"
				elseif IsPositivePlaceId(tItem.row) then strDetail = string.format("s%07d", tItem.row)
				elseif bQueue and type(tItem.row) == "string" and tItem.row ~= "" then strDetail = tItem.row
				else strDetail = "New spawn" end
				if tItem.action == "remove_dup" and tItem.hidden then
					strDetail = strDetail .. "  •  Original hidden"
				elseif tItem.action ~= "remove_dup" and tItem.creature then
					strDetail = strDetail .. "  •  Creature #" .. tostring(tItem.creature)
				end
			else
				strDetail = tItem.status == "approved" and "Approved" or "Pending"
				if bScript then strDetail = "Script spawn  •  " .. strDetail end
				if tItem.mine == true then strDetail = strDetail .. "  •  Mine" end
				if tItem.action == "swap" and tItem.creature then
					strDetail = strDetail .. "  •  Creature #" .. tostring(tItem.creature)
				end
			end
			local strPosture = ktPlacePostureLabels[tItem.posture]
			local nItemEmote = tonumber(tItem.emote)
			local fItemScale = tonumber(tItem.scale)
			local fItemPitch, fItemRoll = tonumber(tItem.pitch), tonumber(tItem.roll)
			local tTooltip = {}
			if bReopen then tTooltip[#tTooltip + 1] = "Click to reopen this staged preview." end
			if bScript then
				local strSource = PlaceScriptSource(tItem) or (bSelectedSuggestion and PlaceScriptSource(tTarget))
				tTooltip[#tTooltip + 1] = strSource or "Script spawn. Suggestions are applied manually."
			end
			if tItem.action ~= "remove_dup" and nItemEmote and nItemEmote > 0 then
				local strEmote = FormatPlaceEmote(nItemEmote)
				tTooltip[#tTooltip + 1] = "Emote: " .. strEmote
				if tItem.action == "posture" then strDetail = strDetail .. "  •  " .. strEmote end
			elseif tItem.action ~= "remove_dup" and strPosture then
				tTooltip[#tTooltip + 1] = "Posture: " .. strPosture
				if tItem.action == "posture" then strDetail = strDetail .. "  •  " .. strPosture end
			end
			if tItem.action ~= "remove_dup" and fItemScale and math.abs(fItemScale - 1.0) > 1e-3 then
				local strScale = string.format("%.2fx", fItemScale)
				tTooltip[#tTooltip + 1] = "Scale: " .. strScale
				if tItem.action == "scale" then strDetail = strDetail .. "  •  " .. strScale end
			end
			if tItem.action ~= "remove_dup" and ((fItemPitch and math.abs(fItemPitch) > 1e-4) or (fItemRoll and math.abs(fItemRoll) > 1e-4)) then
				tTooltip[#tTooltip + 1] = string.format("Tilt: P %+.1f°, R %+.1f°", RadToDeg(fItemPitch or 0), RadToDeg(fItemRoll or 0))
			end
			local nPatrolWps = tonumber(tItem.patrol_n)
			if nPatrolWps and nPatrolWps > 0 then
				local strMode = tItem.patrol_mode == "ping_pong" and "Ping-Pong" or "Loop"
				local strPatrol = string.format("Patrol: %d WPs (%s)", nPatrolWps, strMode)
				tTooltip[#tTooltip + 1] = strPatrol
				strDetail = strDetail .. "  •  " .. strPatrol
			end
			if type(tItem.note) == "string" and #tItem.note > 0 then
				tTooltip[#tTooltip + 1] = Truncate(tItem.note, 160)
				if tItem.action ~= "posture" then strDetail = strDetail .. "  •  " .. Truncate(tItem.note, 52) end
			end
			if bReopen and tItem.x and tItem.y and tItem.z then
				tTooltip[#tTooltip+1] = strDetail
				strDetail = string.format("#%d    X %.1f    Y %.1f    Z %.1f", tItem.creature or 0, tItem.x,tItem.y,tItem.z)
			end
			wnd:SetTooltip(table.concat(tTooltip, "\n"))
			wnd:FindChild("SuggestionDetail"):SetText(strDetail)
			self.tPlaceSuggestionRows[#self.tPlaceSuggestionRows + 1] = wnd
		end
	end
	self.wndPlaceSuggestionsList:ArrangeChildrenVert()
	self.wndPlaceSuggestions:FindChild("SuggestionsTitle"):SetText(bQueue and (self.bPlaceProposals and "Staged Edits" or "Queued Edits") or bViewing and "Active Previews" or "Suggestions for Selected Object")
	self.wndPlaceSuggestions:FindChild("SuggestionsNearby"):Show(not bQueue)
	self.wndPlaceSuggestions:FindChild("SuggestionsClear"):Show(not bQueue)
	self.wndPlaceSuggestions:FindChild("SuggestionsClear"):Enable(#tActive > 0)
	for _, name in ipairs({ "PlaceBatchSubmit", "PlaceBatchClear" }) do
		local wnd = self.wndPlaceSuggestions:FindChild(name)
		wnd:Show(bQueue and self.bPlaceProposals == true)
		wnd:Enable(not self:IsEditingStaged() and not self.bPlaceSubmitPending and #(self.tPlaceQueue or {}) > 0)
	end

	local strStatus
	if bQueue then
		if not self.tPlaceQueue then strStatus = "Loading edits..."
		elseif #self.tPlaceQueue == 0 then strStatus = "No staged edits."
		elseif self:IsEditingStaged() then strStatus = "Update or cancel the current draft before submitting the batch."
		elseif self.bPlaceProposals then strStatus = string.format("%d staged. Click an editable draft to reopen it.", #self.tPlaceQueue)
		else strStatus = string.format("%d queued. Use !place batch submit to send.", #self.tPlaceQueue) end
	elseif bViewing then
		strStatus = #tActive == 0 and "No active previews." or string.format("%d active. Only you can see these previews.", #tActive)
	elseif not self:CanComparePlacementTarget() then
		strStatus = "Select a placed NPC or object to see its suggestions."
	elseif not tPending then
		strStatus = "Suggestions are unavailable right now. Select the object again to retry."
	elseif #self.tPlaceSuggestionRows == 0 then
		strStatus = "No pending or approved suggestions for this object."
	else
		strStatus = "Select a suggestion to preview it. Use Back to pick another object."
	end
	self.wndPlaceSuggestionsStatus:SetText(strStatus)
end

function NexusBugReport:OnPlaceViewSuggestion(wndHandler)
	if self.bPlaceShowingQueue and self.wndPlaceSuggestions:IsShown() then
		local key = wndHandler:GetData()
		if self.bPlaceProposals and not self:IsEditingStaged() and not self.bPlaceSubmitPending and IsPositivePlaceId(key)
			and self:SendPlaceCommand(string.format("/s !place batch edit %.0f", key)) then
			self.bPlaceSubmitPending = true
			self.timerPlaceSubmit = ApolloTimer.Create(kPlaceSubmitTimeoutSec, false, "OnPlaceSubmitTimeout", self)
			self.wndPlaceSuggestionsStatus:SetText("Opening staged preview...")
		end
		return
	end
	if not self.bPlaceViews or not self:CanComparePlacementTarget() or not self.wndPlaceSuggestions:IsShown()
		or self.bPlaceShowingViews or self.bPlaceShowingQueue then return end
	local nId = wndHandler:GetData()
	if IsPositivePlaceId(nId) and self:SendPlaceCommand(string.format("/s !place view %.0f", nId)) then
		self.wndPlaceSuggestionsStatus:SetText("Loading preview...")
	end
end

function NexusBugReport:OnPlaceViewNearby()
	if self.bPlaceViews and not self.bPlaceShowingQueue and self.wndPlaceSuggestions:IsShown()
		and self:SendPlaceCommand("/s !place view nearby 40") then
		self.bPlaceShowingViews = true
		self:RenderPlaceSuggestions()
		self.wndPlaceSuggestionsStatus:SetText("Loading nearby suggestions...")
	end
end

function NexusBugReport:OnPlaceClearViews()
	if self.bPlaceViews and not self.bPlaceShowingQueue and self.wndPlaceSuggestions:IsShown()
		and self:SendPlaceCommand("/s !place view clear") then
		self.wndPlaceSuggestionsStatus:SetText("Clearing previews...")
	end
end

function NexusBugReport:ClosePlacePostures()
	self:SetStudioOverlay(self.wndPlacePostures, false)
end

function NexusBugReport:OnEmoteSearch()
	if self.wndPlacePostures:IsShown() and self.strPlacePostureTab == "emotes" then
		self:RenderPlacePosturePicker()
		if self.wndPlacePosturesList.SetVScrollPos then self.wndPlacePosturesList:SetVScrollPos(0) end
	end
end

function NexusBugReport:OnClearEmoteSearch()
	self.wndPlacePostures:FindChild("EmoteSearch"):SetText("")
	self:OnEmoteSearch()
end

function NexusBugReport:RenderPlacePosturePicker()
	if not self.wndPlacePostures or not self.tPlaceTarget then return end
	for _, wnd in ipairs(self.tPlacePostureOptions or {}) do wnd:Destroy() end
	self.tPlacePostureOptions = {}
	for _, wnd in ipairs(self.tPlaceEmoteOptions or {}) do wnd:Destroy() end
	self.tPlaceEmoteOptions = {}

	local t = self.tPlaceTarget
	local bEmotesCap = (self.bPlaceEmotes == true)
	local bPosturesCap = (self.bPlacePostures == true)
	local bEmoteTab = bEmotesCap and (not bPosturesCap or self.strPlacePostureTab == "emotes")
	self.strPlacePostureTab = bEmoteTab and "emotes" or "postures"

	if self.wndPlacePosturesTitle then self.wndPlacePosturesTitle:Show(not bEmotesCap) end
	if self.wndPlacePostureTabs then
		self.wndPlacePostureTabs:Show(bEmotesCap)
		if self.wndPlacePosturesTabBtn then
			self.wndPlacePosturesTabBtn:Show(bPosturesCap)
			self.wndPlacePosturesTabBtn:Enable(self:CanSetPlacePosture())
			self.wndPlacePosturesTabBtn:SetCheck(not bEmoteTab)
		end
		if self.wndPlaceEmotesTabBtn then
			self.wndPlaceEmotesTabBtn:Enable(self:CanSetPlaceEmote())
			self.wndPlaceEmotesTabBtn:SetCheck(bEmoteTab)
		end
	end
	if self.wndPlaceEmoteFilters then
		self.wndPlaceEmoteFilters:Show(bEmoteTab)
		local strCat = self.strPlaceEmoteCategory or "all"
		for strName, strVal in pairs(ktPlaceEmoteCategories) do
			local wndCat = self.wndPlaceEmoteFilters:FindChild(strName)
			if wndCat and wndCat.SetCheck then wndCat:SetCheck(strVal == strCat) end
		end
	end
	if self.wndPlaceEmoteClearBtn then
		self.wndPlaceEmoteClearBtn:Show(bEmoteTab)
		self.wndPlaceEmoteClearBtn:Enable(self:CanSetPlaceEmote() and (tonumber(t.emote) or 0) > 0)
	end
	for _, name in ipairs({"EmoteLabel","EmoteSearch","EmoteReset"}) do
		self.wndPlacePostures:FindChild(name):Show(bEmoteTab)
	end
	local query = self.wndPlacePostures:FindChild("EmoteSearch"):GetText() or ""
	if self.wndPlacePosturesList and self.wndPlacePosturesList.SetAnchorOffsets then
		local nListTop = bEmoteTab and 181 or 40
		self.wndPlacePosturesList:SetAnchorOffsets(6, nListTop, -6, -6)
	end

	if bEmoteTab then
		local nCurrentEmote = tonumber(t.emote) or 0
		local strCat = self.strPlaceEmoteCategory or "all"
		for _, tPreset in ipairs(ktPlaceEmotePresets) do
			local bWildlife = tPreset.category == "wildlife" or tPreset.wildlife
			if (strCat == "all" or tPreset.category == strCat or (strCat == "wildlife" and bWildlife))
				and matchesWords(tPreset.label .. " #" .. tPreset.id .. " " .. tPreset.category,query) then
				local wnd = Apollo.LoadForm(self.xmlDoc, "PlaceEmoteOption", self.wndPlacePosturesList, self)
				local nIndex = #self.tPlaceEmoteOptions + 1
				local nTop = (nIndex - 1) * 24
				wnd:SetAnchorOffsets(0, nTop, -10, nTop + 24)
				wnd:SetData(tPreset.id)
				wnd:SetText(string.format("%s (#%d)%s", tPreset.label, tPreset.id, tPreset.id == nCurrentEmote and "  •  Current" or ""))
				if bWildlife then
					wnd:SetTooltip("Preview on this creature before submitting. Available animations vary by model.")
				end
				wnd:Enable(tPreset.id ~= nCurrentEmote)
				self.tPlaceEmoteOptions[nIndex] = wnd
			end
		end
	else
		local nCurrent = t.posture
		for nIndex, nPosture in ipairs(ktPlacePostureChoices) do
			local wnd = Apollo.LoadForm(self.xmlDoc, "PlacePostureOption", self.wndPlacePosturesList, self)
			local nTop = (nIndex - 1) * 24
			wnd:SetAnchorOffsets(0, nTop, -10, nTop + 24)
			wnd:SetData(nPosture)
			wnd:SetText(ktPlacePostureLabels[nPosture] .. (nPosture == nCurrent and "  •  Current" or ""))
			wnd:Enable(nPosture ~= nCurrent)
			self.tPlacePostureOptions[nIndex] = wnd
		end
	end
	self.wndPlacePostures:FindChild("EmoteEmpty"):Show(bEmoteTab and #self.tPlaceEmoteOptions == 0)
	self.wndPlacePosturesList:ArrangeChildrenVert()
end

function NexusBugReport:OnPlacePostureMenu(wndHandler)
	if self.tPlaceDrag then return end
	if self.wndPlacePostures:IsShown() then
		self:ClosePlacePostures()
		return
	end
	if not self:CanSetPlacePosture() and not self:CanSetPlaceEmote() then return end
	self:ClosePlaceMine()
	self:ClosePlaceNearby()
	self:ClosePlaceSimilar()
	self:ClosePlaceSuggestions()
	self:ClosePlacePatrol()
	local nCurrentEmote = self.tPlaceTarget and tonumber(self.tPlaceTarget.emote) or 0
	local quick = wndHandler and wndHandler:GetName() == "QuickEmotes"
	if self:CanSetPlaceEmote() and (quick or not self:CanSetPlacePosture() or nCurrentEmote > 0) then
		self.strPlacePostureTab = "emotes"
	else
		self.strPlacePostureTab = "postures"
	end
	self:RenderPlacePosturePicker()
	self:SetStudioOverlay(self.wndPlacePostures, true)
end

function NexusBugReport:OnPlacePostureTab(wndHandler)
	if not self.bPlaceEmotes or not self.wndPlacePostures:IsShown() then return end
	local strName = wndHandler and wndHandler.GetName and wndHandler:GetName() or ""
	if strName == "PlaceEmotesTabBtn" then
		self.strPlacePostureTab = "emotes"
	elseif self.bPlacePostures then
		self.strPlacePostureTab = "postures"
	end
	self:RenderPlacePosturePicker()
end

function NexusBugReport:OnPlaceEmoteCategory(wndHandler)
	if not self.bPlaceEmotes or not self.wndPlacePostures:IsShown() then return end
	local strName = wndHandler and wndHandler.GetName and wndHandler:GetName() or ""
	local strCat = ktPlaceEmoteCategories[strName]
	if strCat then
		self.strPlaceEmoteCategory = strCat
		self:RenderPlacePosturePicker()
	end
end

function NexusBugReport:OnPlacePosturePick(wndHandler)
	if not self.wndPlacePostures:IsShown() or not self:CanSetPlacePosture() then return end
	local nPosture = wndHandler:GetData()
	for _, nChoice in ipairs(ktPlacePostureChoices) do
		if nPosture == nChoice and nChoice ~= self.tPlaceTarget.posture then
			if self:SendPlaceCommand(string.format("/s !place posture %d", nChoice)) then
				self:ClosePlacePostures()
				self:ShowPlacementStatus("Loading posture preview...", "info")
			end
			return
		end
	end
end

function NexusBugReport:OnPlaceEmotePick(wndHandler)
	if not self.wndPlacePostures:IsShown() or not self:CanSetPlaceEmote() then return end
	local nEmote = wndHandler and wndHandler:GetData()
	if type(nEmote) ~= "number" or nEmote < 1 or nEmote > 16383 or nEmote ~= math.floor(nEmote) then return end
	if nEmote == (tonumber(self.tPlaceTarget.emote) or 0) then return end
	if self:SendPlaceCommand(string.format("/s !place emote %d", nEmote)) then
		self:ClosePlacePostures()
		self:ShowPlacementStatus("Loading emote preview...", "info")
	end
end

function NexusBugReport:OnPlaceEmoteClear()
	if not self.wndPlacePostures:IsShown() or not self:CanSetPlaceEmote() then return end
	if (tonumber(self.tPlaceTarget.emote) or 0) == 0 then return end
	if self:SendPlaceCommand("/s !place emote 0") then
		self:ClosePlacePostures()
		self:ShowPlacementStatus("Clearing emote...", "info")
	end
end

function NexusBugReport:OnPlaceScale(wndHandler)
	pcall(function()
		if not self:CanScalePlacementTarget() then return end
		local strName = wndHandler and wndHandler.GetName and wndHandler:GetName() or ""
		local fDelta = ktPlaceScaleDeltas[strName]
		if not fDelta then return end
		local fCur = tonumber(self.tPlaceTarget.scale) or 1.0
		local strCmd = FormatPlaceScaleCommand(fCur + fDelta)
		self:SendPlaceCommand(strCmd)
	end)
end

function NexusBugReport:OnPlaceScaleReset()
	pcall(function()
		if not self:CanScalePlacementTarget() then return end
		if math.abs((tonumber(self.tPlaceTarget.scale) or 1.0) - 1.0) <= 1e-3 then return end
		self:SendPlaceCommand("/s !place scale 1")
	end)
end

function NexusBugReport:OnPlaceTilt(wndHandler)
	pcall(function()
		if not self:CanTiltPlacementTarget() then return end
		local strName = wndHandler and wndHandler.GetName and wndHandler:GetName() or ""
		local tDir = ktPlaceTiltDirs[strName]
		if not tDir then return end
		local nStep = self.nPlaceTiltStep or 15
		local fPitch = (tonumber(self.tPlaceTarget.pitch_deg) or 0) + tDir[1] * nStep
		local fRoll = (tonumber(self.tPlaceTarget.roll_deg) or 0) + tDir[2] * nStep
		self:SendPlaceCommand(FormatPlaceTiltCommand(fPitch, fRoll))
	end)
end

function NexusBugReport:OnPlaceTiltStep()
	pcall(function()
		local nCur = self.nPlaceTiltStep or 15
		local nNext = ktPlaceTiltSteps[1]
		for i, nVal in ipairs(ktPlaceTiltSteps) do
			if nVal == nCur then
				nNext = ktPlaceTiltSteps[(i % #ktPlaceTiltSteps) + 1]
				break
			end
		end
		self.nPlaceTiltStep = nNext
		self:RefreshPlacementControls()
	end)
end

function NexusBugReport:OnPlaceTiltLevel()
	pcall(function()
		if not self:CanTiltPlacementTarget() then return end
		if math.abs(tonumber(self.tPlaceTarget.pitch_deg) or 0) <= 0.05
			and math.abs(tonumber(self.tPlaceTarget.roll_deg) or 0) <= 0.05 then
			return
		end
		self:SendPlaceCommand("/s !place tilt 0 0")
	end)
end

function NexusBugReport:OnPlaceAlign(wndHandler)
	pcall(function()
		if not self:CanMovePlacementTarget() then return end
		local strName = wndHandler and wndHandler.GetName and wndHandler:GetName() or ""
		local strSub = ktPlaceAlignCmds[strName]
		if strSub then
			self:SendPlaceCommand("/s !place " .. strSub)
		end
	end)
end

function NexusBugReport:OnPlaceStep(wndHandler)
	pcall(function()
		local strName = wndHandler and wndHandler.GetName and wndHandler:GetName() or ""
		local fStep = ktPlaceSteps[strName]
		if fStep then
			self.nPlaceStep = fStep
			self:RefreshPlacementControls()
		end
	end)
end

function NexusBugReport:OnPlaceNudge(wndHandler)
	pcall(function()
		if not self:CanMovePlacementTarget() then return end
		local strName = wndHandler and wndHandler.GetName and wndHandler:GetName() or ""
		local tDir = ktPlaceNudges[strName]
		if not tDir then return end
		local fStep = self.nPlaceStep or 0.5
		local strCmd = FormatPlaceNudgeCommand(tDir[1] * fStep, tDir[2] * fStep, tDir[3] * fStep)
		self:SendPlaceCommand(strCmd)
	end)
end

function NexusBugReport:OnPlaceTurn(wndHandler)
	pcall(function()
		if not self:CanMovePlacementTarget() then return end
		local strName = wndHandler and wndHandler.GetName and wndHandler:GetName() or ""
		local nDeg = ktPlaceTurns[strName]
		if not nDeg then return end
		self:SendPlaceCommand(string.format("/s !place turn %d", nDeg))
	end)
end

function NexusBugReport:OnPlaceAction(wndHandler)
	pcall(function()
		local strName = wndHandler and wndHandler.GetName and wndHandler:GetName() or ""
		if not self:CanEditPlacementTarget() or self.tPlaceTarget.swap then return end
		if self.tPlaceTarget.add then return end
		local bAnyExtra = HasPlacePostureChange(self.tPlaceTarget) or HasPlaceScaleChange(self.tPlaceTarget) or HasPlaceTiltChange(self.tPlaceTarget)
		if strName == "ActionRemoveDupBtn" and (self.tPlaceTarget.script_spawn or bAnyExtra) then return end
		if strName == "ActionMoveRotateBtn" and not self.bPlaceFlagDup and not self:CanMovePlacementTarget() then return end
		self.bPlaceFlagDup = (strName == "ActionRemoveDupBtn")
		if self.bPlaceFlagDup and self.strStudioPage == "More" then
			self.strStudioPage = "Review"
			self.tDuplicateTarget = self.tPlaceTarget
		end
		self:RefreshPlacementControls()
	end)
end

function NexusBugReport:OnPlaceNoteReturn()
	if self.wndPlaceNote and self.wndPlaceNote.ClearFocus then
		pcall(self.wndPlaceNote.ClearFocus, self.wndPlaceNote)
	end
end

function NexusBugReport:OnPlaceReset()
	pcall(function()
		if not self:CanEditPlacementTarget() then return end
		if self:SendPlaceCommand("/s !place reset") then
			self:ClosePlacePostures()
			self:ShowPlacementStatus("Resetting preview...", "info")
		end
	end)
end

function NexusBugReport:CancelStagedPlacement()
	if not self:IsEditingStaged() or self.bPlaceCancelStagedPending then return end
	self.bPlaceCancelStagedPending = true
	self.bPlaceSubmitPending = true
	if self.timerPlaceSubmit then self.timerPlaceSubmit:Stop() end
	self.timerPlaceSubmit = ApolloTimer.Create(kPlaceSubmitTimeoutSec, false, "OnPlaceSubmitTimeout", self)
	self:RefreshPlacementControls()
	self:ShowPlacementStatus("Restoring staged preview...", "info")
	pcall(ChatSystemLib.Command, "/s !place batch cancel")
end

function NexusBugReport:OnPlaceSubmitTimeout()
	if self.bPlaceSubmitPending then
		local bReviewing = self.strPlaceWithdrawing ~= nil or self.tPlaceVerifying ~= nil
		self:ClearPlaceSubmitPending()
		self:RefreshPlacementControls()
		if bReviewing and self.wndPlaceMine:IsShown() then
			self:RefreshPlaceMineActions()
			self.wndPlaceMineStatus:SetText("No confirmation received. Refresh to check the proposal.")
		elseif self.bPlaceShowingQueue then
			self:RenderPlaceSuggestions()
			self.wndPlaceSuggestionsStatus:SetText("No confirmation received. Reopen Staged Edits to check.")
		end
		self:ShowPlacementStatus("No response from server yet. Check target and try again.", "warn")
	end
end

function NexusBugReport:OnPlaceSubmit(wndHandler)
	if self.tPlaceDrag then return end
	pcall(function()
		if not self:CanEditPlacementTarget() then return end
		if self.bPlaceSubmitPending then return end
		local strBtn = wndHandler and wndHandler:GetName() or ""
		local bThenDup = strBtn == "PlaceStageDupBtn"
		local bStage = strBtn == "PlaceStageBtn" or bThenDup
		if self:IsEditingStaged() then
			if bThenDup then return end
			if not bStage then self:CancelStagedPlacement() return end
		end
		if bStage and not self.bPlaceProposals then return end
		if bThenDup and not self.bPlaceDuplicate then return end
		local strAction = ResolvePlaceSubmitAction(self.bPlaceFlagDup, self.tPlaceTarget)
		local removal = self.tRemovalTarget or self.tDuplicateTarget
		if removal and (removal ~= self.tPlaceTarget or self.strStudioPage ~= "Review"
			or not self:CanRequestRemoval() or strAction ~= "remove_dup") then return end
		if bThenDup and strAction == "remove_dup" then return end
		if self.tPlaceTarget.moving == "patrol" and (strAction == "move" or strAction == "rotate") then
			self:ShowPlacementStatus("Report patrol route issues in the Bug tab.", "warn")
			return
		end
		if not self:CheckPlaceDebounce() then return end
		local strNote = SanitizePlaceNote(self.wndPlaceNote and self.wndPlaceNote:GetText() or "")
		if self.tRemovalTarget and strNote == "" then strNote = "Request removal of this spawn." end
		local strCmd = "/s !place " .. (bThenDup and "stagedup " or bStage and "stage " or "submit ") .. strAction
		self.strPlaceDupNote = bThenDup and strNote or nil
		if strNote ~= "" then strCmd = strCmd .. " " .. strNote end

		self.bPlaceSubmitPending = true
		self:ClosePlacePostures()
		if self.timerPlaceSubmit then self.timerPlaceSubmit:Stop() end
		self.timerPlaceSubmit = ApolloTimer.Create(kPlaceSubmitTimeoutSec, false, "OnPlaceSubmitTimeout", self)
		if self.wndPlaceNote and self.wndPlaceNote.ClearFocus then
			pcall(self.wndPlaceNote.ClearFocus, self.wndPlaceNote)
		end
		self:RefreshPlacementControls()
		self:ShowPlacementStatus(bThenDup and "Staging edit and copying it..." or bStage and "Staging edit..." or ("Submitting proposal (" .. strAction .. ")..."), "info")
		pcall(ChatSystemLib.Command, strCmd)
	end)
end

-----------------------------------------------------------------------------------------------
-- Placement Studio: Duplicate / Multiply (Batch 47)
--   Duplicate      `!place dup`: an unedited selection becomes a new-spawn preview 2 m to its right
--   Stage & Dup    `!place stagedup <action> [note]`: stage the edit, then preview a copy beside it
--   Multiply       `!place multiply <n> <spacing>`: stage n copies in a row (the batch caps it at 25)
-- Shown only when the server's hello says {"duplicate":true}.
-----------------------------------------------------------------------------------------------
local ktPlaceMultiplyCounts = { 2, 3, 5, 10 }
local ktPlaceMultiplySpacings = { 1, 2, 3, 5 }
local kPlaceBatchMax = 25

local function CycleNext(tList, vCur)
	for i, v in ipairs(tList) do
		if v == vCur then return tList[(i % #tList) + 1] end
	end
	return tList[1]
end

-- Whether the selection shows an edit the server would lose on a plain Duplicate.
local function IsPlaceTargetEdited(t)
	if type(t) ~= "table" then return false end
	return t.add == true or t.swap ~= nil or t.moved == true
		or math.abs(tonumber(t.dist) or 0) > 1e-3 or math.abs(tonumber(t.dyaw_deg) or 0) > 0.05
		or HasPlaceScaleChange(t) or HasPlaceTiltChange(t) or HasPlacePostureChange(t)
end

function NexusBugReport:ResetPlaceDupState()
	self.bPlaceDuplicate = false
	self.bPlaceDupPending = false
	self.strPlaceDupNote = nil
	self.nPlaceMultiplyCount = self.nPlaceMultiplyCount or 3
	self.nPlaceMultiplySpacing = self.nPlaceMultiplySpacing or 2
end

function NexusBugReport:InitPlaceDupRow()
	self.wndPlaceDupRow = self.wndPlacement:FindChild("PlaceDupRow")
	if not self.wndPlaceDupRow then return end
	self.wndPlaceDupBtn = self.wndPlaceDupRow:FindChild("PlaceDupBtn")
	self.wndPlaceStageDupBtn = self.wndPlaceDupRow:FindChild("PlaceStageDupBtn")
	self.wndPlaceMultiplyCountBtn = self.wndPlaceDupRow:FindChild("PlaceMultiplyCountBtn")
	self.wndPlaceMultiplySpacingBtn = self.wndPlaceDupRow:FindChild("PlaceMultiplySpacingBtn")
	self.wndPlaceMultiplyBtn = self.wndPlaceDupRow:FindChild("PlaceMultiplyBtn")
	self.nPlaceMultiplyCount = self.nPlaceMultiplyCount or 3
	self.nPlaceMultiplySpacing = self.nPlaceMultiplySpacing or 2
end

function NexusBugReport:CanDuplicatePlacementTarget()
	return self.bPlaceDuplicate == true and not self.tPlaceDrag
		and self:CanEditPlacementTarget()
		and not self:IsEditingStaged()
		and not self.bPlaceSubmitPending
		and not IsPlaceTargetEdited(self.tPlaceTarget)
end

function NexusBugReport:CanMultiplyPlacementTarget()
	return self.bPlaceDuplicate == true and not self.tPlaceDrag
		and self.bPlaceProposals == true
		and self:CanEditPlacementTarget()
		and not self:IsEditingStaged()
		and not self.tPlaceTarget.swap
		and not self.bPlaceFlagDup
		and not self.bPlaceSubmitPending
		and (self.nPlaceStageCount or 0) < kPlaceBatchMax
end

function NexusBugReport:RefreshPlaceDupControls(bCanSubmit, strAction)
	if not self.wndPlaceDupRow then return end
	local bCanDup = self:CanDuplicatePlacementTarget()
	local bEdited = self:CanEditPlacementTarget() and IsPlaceTargetEdited(self.tPlaceTarget)
	if self.wndPlaceDupBtn then
		self.wndPlaceDupBtn:Enable(bCanDup)
		self.wndPlaceDupBtn:SetTooltip(bEdited
			and "Stage & copy saves your current edit and previews the next copy."
			or "Preview a copy 2 m to its right, ready to nudge.")
	end
	if self.wndPlaceStageDupBtn then
		self.wndPlaceStageDupBtn:Enable(self.bPlaceDuplicate == true and self.bPlaceProposals == true
			and not self:IsEditingStaged() and not self.tPlaceDrag and bCanSubmit == true and strAction ~= "remove_dup")
	end
	local bCanMultiply = self:CanMultiplyPlacementTarget()
	local nFree = math.max(0, kPlaceBatchMax - (self.nPlaceStageCount or 0))
	if self.wndPlaceMultiplyCountBtn then
		self.wndPlaceMultiplyCountBtn:Enable(bCanMultiply)
		self.wndPlaceMultiplyCountBtn:SetText(string.format("%d copies", self.nPlaceMultiplyCount or 3))
	end
	if self.wndPlaceMultiplySpacingBtn then
		self.wndPlaceMultiplySpacingBtn:Enable(bCanMultiply)
		self.wndPlaceMultiplySpacingBtn:SetText(string.format("%d m apart", self.nPlaceMultiplySpacing or 2))
	end
	if self.wndPlaceMultiplyBtn then
		self.wndPlaceMultiplyBtn:Enable(bCanMultiply)
		self.wndPlaceMultiplyBtn:SetTooltip(string.format("Stage %d copies %d m apart to its right (%d batch slots free).",
			self.nPlaceMultiplyCount or 3, self.nPlaceMultiplySpacing or 2, nFree))
	end
end

function NexusBugReport:OnPlaceDuplicate()
	pcall(function()
		if not self:CanDuplicatePlacementTarget() then return end
		if self:SendPlaceCommand("/s !place dup") then
			self:ClosePlacePostures()
			self.bPlaceDupPending = true
			self.strPlaceDupNote = nil
			self:ShowPlacementStatus("Placing a copy...", "info")
		end
	end)
end

function NexusBugReport:OnPlaceMultiplyCount()
	self.nPlaceMultiplyCount = CycleNext(ktPlaceMultiplyCounts, self.nPlaceMultiplyCount)
	self:RefreshPlacementControls()
end

function NexusBugReport:OnPlaceMultiplySpacing()
	self.nPlaceMultiplySpacing = CycleNext(ktPlaceMultiplySpacings, self.nPlaceMultiplySpacing)
	self:RefreshPlacementControls()
end

function NexusBugReport:OnPlaceMultiply()
	pcall(function()
		if not self:CanMultiplyPlacementTarget() then return end
		if not self:CheckPlaceDebounce() then return end
		local nCount = self.nPlaceMultiplyCount or 3
		local nSpacing = self.nPlaceMultiplySpacing or 2
		self.bPlaceSubmitPending = true
		self:ClosePlacePostures()
		if self.timerPlaceSubmit then self.timerPlaceSubmit:Stop() end
		self.timerPlaceSubmit = ApolloTimer.Create(kPlaceSubmitTimeoutSec, false, "OnPlaceSubmitTimeout", self)
		self:RefreshPlacementControls()
		self:ShowPlacementStatus(string.format("Staging %d copies...", nCount), "info")
		pcall(ChatSystemLib.Command, string.format("/s !place multiply %d %d", nCount, nSpacing))
	end)
end

-- `[NA-PLACE] multiplied {"made":k,"asked":n,"n":staged,...}`: the copies are staged; the selection stays.
function NexusBugReport:HandlePlaceMultiplied(vData)
	self:ClearPlaceSubmitPending()
	if vData.ok ~= true then
		self:RefreshPlacementControls()
		self:ShowPlacementStatus(tostring(vData.msg or "Multiply failed."), "err")
		return
	end
	local nMade = tonumber(vData.made) or 0
	local nAsked = tonumber(vData.asked) or nMade
	self.nPlaceStageCount = tonumber(vData.n) or self.nPlaceStageCount
	self:RefreshPlacementControls()
	if self.bPlaceShowingQueue and self.wndPlaceSuggestions and self.wndPlaceSuggestions:IsShown() then
		self:SendPlaceCommand("/s !place batch")
	end
	local nStaged = self.nPlaceStageCount or 0
	if nMade < nAsked then
		self:ShowPlacementStatus(string.format("Staged %d of %d copies. Batch full (%d/%d). Open Staged to edit.", nMade, nAsked, nStaged, kPlaceBatchMax), "warn")
	else
		self:ShowPlacementStatus(string.format("Staged %d copies (%d/%d). Select one or open Staged to adjust it.", nMade, nStaged, kPlaceBatchMax), "ok")
	end
end

-- A `new` reply that answers Duplicate / Stage & Dup: carries the note over and says what to do next.
function NexusBugReport:FinishPlaceDupCopy()
	if not self.bPlaceDupPending then return false end
	self.bPlaceDupPending = false
	local strNote = self.strPlaceDupNote
	self.strPlaceDupNote = nil
	if strNote and strNote ~= "" and self.wndPlaceNote then self.wndPlaceNote:SetText(strNote) end
	self:ShowPlacementStatus("Position this copy, then use Stage & copy to continue.", "ok")
	return true
end

function NexusBugReport:ClearPlaceSubmitPending()
	self.bPlaceSubmitPending = false
	self.bPlaceCancelStagedPending = false
	self.bPlaceBatchPending = false
	self.strPlaceWithdrawing = nil
	self.tPlaceVerifying = nil
	if self.timerPlaceSubmit then self.timerPlaceSubmit:Stop() self.timerPlaceSubmit = nil end
end

function NexusBugReport:FinishPlacementSubmission(strMessage, strTone)
	self.tPlaceTarget = nil
	self.bPlaceFlagDup = false
	if self.tPlacePatrol and self.tPlacePatrol.target == "selected" then
		self.tPlacePatrol = nil
	end
	self:ClosePlaceNearby()
	self:ClosePlaceSimilar()
	self:ClosePlaceSuggestions()
	self:ClosePlacePostures()
	self:ClosePlacePatrol()
	if self.wndPlaceNote then self.wndPlaceNote:SetText("") end
	self:RefreshPlacementReadout()
	self:RefreshPlacementControls()
	self:ShowPlacementStatus(strMessage, strTone)
end

function NexusBugReport:HandlePlacePayload(strKind, vData)
	if type(vData) ~= "table" then return end

	if strKind == "hello" then
		self.bPlacementHelloAcked = true
		if self.timerPlaceHello then self.timerPlaceHello:Stop() self.timerPlaceHello = nil end
		local bAllowed = (vData.allowed == true)
		self.bPlacementAllowed = bAllowed
		self.bPlaceViews = bAllowed and vData.views == true
		self.bPlacePostures = bAllowed and vData.postures == true
		self.bPlaceScale = bAllowed and vData.scale == true
		self.bPlaceTilt = bAllowed and vData.tilt == true
		self.bPlaceEmotes = bAllowed and vData.emotes == true
		self.bPlaceDuplicate = bAllowed and vData.duplicate == true
		self.bPlaceScriptSpawns = bAllowed and vData.script_spawns == true
		self.bPlaceProposals = bAllowed and vData.proposals == true
		self.bPlaceVerify = self.bPlaceProposals and vData.verify == true
		self.bPlacePatrols = bAllowed and vData.patrols == true
		if self.bPlaceProposals then self.nPlaceStageCount = tonumber(vData.queued) or 0 end
		if not self.bPlacePatrols then
			self.tPlacePatrol = nil
			self.bPlacePatrolPickingStaged = false
			self:ClosePlacePatrol()
		end
		if not self.bPlaceProposals then
			self:ClosePlaceMine()
		elseif self.wndPlaceMine:IsShown() then
			self:RenderPlaceMine()
		end
		if not self.bPlaceViews then self.tPlaceViews = nil end
		if not self.bPlaceEmotes then self.strPlacePostureTab = "postures" end
		if not self:CanSetPlacePosture() and not self:CanSetPlaceEmote() then
			self:ClosePlacePostures()
		elseif self.wndPlacePostures:IsShown() then
			self:RenderPlacePosturePicker()
		end
		if not self.bPlaceScriptSpawns then
			self.tPlaceQueue = nil
			if self.bPlaceShowingQueue then self:ClosePlaceSuggestions() end
		end
		if not bAllowed or (not self.bPlaceScriptSpawns and self.tPlaceTarget and self.tPlaceTarget.script_spawn) then
			self.tPlaceTarget = nil
			self:ClearPlaceSubmitPending()
			self:ClosePlaceSimilar()
			self:ClosePlaceSuggestions()
			self:ClosePlacePostures()
			self:ClosePlacePatrol()
		end
		self:UpdatePlacementGateUI()
		self:RefreshPlacementReadout()
		self:RefreshPlacementControls()
		if self.bPlaceSlashPending then
			local bWasNotified = self.bPlaceSlashNotified
			self.bPlaceSlashPending = false
			self.bPlaceSlashNotified = false
			if bAllowed then
				self:OpenPlacementWindow()
			elseif not bWasNotified then
				self:PrintPlaceNotice("Placement Studio requires Alpha Pack access.")
			end
		end
		return
	end

	if strKind == "mine" or strKind == "mine_item" or strKind == "withdrawn" or strKind == "verified" then
		self:HandlePlaceMinePayload(strKind, vData)
		return
	end

	if strKind == "multiplied" then
		self:HandlePlaceMultiplied(vData)
		return
	end

	if strKind == "patrol" or strKind == "patrol_attached" then
		self:HandlePlacePatrolPayload(strKind, vData)
		return
	end

	if strKind == "edit_cancelled" then
		if self:IsEditingStaged() then
			self:ClearPlaceSubmitPending()
			self:FinishPlacementSubmission("Staged edit left unchanged.", "info")
		end
		return
	end

	if strKind == "staged" then
		if self.bPlaceProposals then
			self:ClearPlaceSubmitPending()
			self.nPlaceStageCount = tonumber(vData.n) or 0
			local strDupNote = self.strPlaceDupNote
			local strMsg = vData.replaced and "Staged edit updated." or strDupNote and "Edit staged. Placing a copy beside it..."
				or "Edit staged. Select another object or open Staged Edits."
			self:FinishPlacementSubmission(strMsg, "ok")
			self.strPlaceDupNote = strDupNote
			self.bPlaceDupPending = strDupNote ~= nil
		end
		return
	end

	if strKind == "view" or strKind == "views" then
		if not self.bPlacementAllowed or not self.bPlaceViews then return end
		-- Older realms sent the list without an ok flag, including after a clear.
		local bList = strKind == "views" and type(vData.items) == "table" and vData.ok ~= false
		if not bList and vData.ok ~= true then
			self.wndPlaceSuggestionsStatus:SetText(tostring(vData.msg or "Preview unavailable."))
			return
		end
		if bList then
			self.tPlaceViews = vData.items
		elseif strKind == "view" and IsPositivePlaceId(vData.id) then
			local tActive = {}
			local tSameScript = {}
			local tTarget = self.tPlaceTarget
			if self.bPlaceScriptSpawns and vData.script_spawn == true and tTarget and tTarget.script_spawn then
				for _, tProposal in ipairs(tTarget.pending or {}) do
					if IsPositivePlaceId(tProposal.id) then tSameScript[tProposal.id] = true end
				end
			end
			for _, tView in ipairs(self.tPlaceViews or {}) do
				local bSameRow = IsPositivePlaceId(vData.row) and vData.row == tView.row
				local bSameScript = tSameScript[vData.id] and tSameScript[tView.id]
				if not bSameRow and not bSameScript and vData.id ~= tView.id then tActive[#tActive + 1] = tView end
			end
			tActive[#tActive + 1] = vData
			self.tPlaceViews = tActive
		else
			return
		end
		self:RefreshPlaceSuggestionButtons()
		self:RenderPlaceSuggestions()
		return
	end

	if strKind == "queued" or strKind == "batch" then
		if not self.bPlaceScriptSpawns and not self.bPlaceProposals then return end
		if strKind == "batch" and type(vData.items) == "table" then
			if self.bPlaceBatchPending then self:ClearPlaceSubmitPending() end
			self.tPlaceQueue = vData.items
			self.nPlaceStageCount = #vData.items
			self:RefreshPlaceSuggestionButtons()
			if self.bPlaceShowingQueue then self:RenderPlaceSuggestions() end
			if self.bPlacePatrolPickingStaged and self.wndPlacePatrol and self.wndPlacePatrol:IsShown() then
				self:RenderPlacePatrol()
			end
		elseif strKind == "queued" and vData.ok == true and type(vData.item) == "table" then
			self.nPlaceStageCount = tonumber(vData.n) or 0
			self:RefreshPlaceSuggestionButtons()
			local strLabel = vData.item.script_spawn == true and "Script spawn queued" or "Edit queued"
			self:ShowPlacementStatus(string.format("%s (%s/%s).", strLabel, tostring(vData.n or "?"), tostring(vData.max or "?")), "ok")
			if self.bPlaceShowingQueue then self:SendPlaceCommand("/s !place batch") end
		end
		return
	end

	if strKind == "nearby" then
		if self.bPlacementAllowed and self.wndPlaceNearby and self.wndPlaceNearby:IsShown()
			and vData.ok == true and vData.r == self.nPlaceNearbyRadius and type(vData.items) == "table"
		then
			self.tPlaceNearbyItems = vData.items
			self:RenderPlaceNearby()
		end
		return
	end

	if strKind == "similar" then
		if self:CanComparePlacementTarget() and self.wndPlaceSimilar and self.wndPlaceSimilar:IsShown()
			and vData.ok == true and vData.of == self.tPlaceTarget.creature
			and type(vData.items) == "table"
		then
			self.tPlaceSimilar = vData
			self:RenderPlaceSimilar()
		end
		return
	end

	if strKind == "swap" or strKind == "original" then
		local t = self.tPlaceTarget
		if not self:CanEditPlacementTarget() or vData.ok ~= true or vData.row ~= t.row or vData.creature ~= t.creature then return end
		if strKind == "swap" then
			t.swap = { creature = vData.swap, name = vData.name ~= "" and vData.name or ("Creature #" .. tostring(vData.swap)) }
		else
			t.swap = nil
		end
		if self.bPlacePostures and ktPlacePostureLabels[vData.posture] then t.posture = vData.posture end
		if self.bPlaceScale and tonumber(vData.scale) then t.scale = tonumber(vData.scale) end
		if self.bPlaceTilt then
			if tonumber(vData.pitch) then t.pitch = tonumber(vData.pitch) t.pitch_deg = tonumber(vData.pitch_deg) or RadToDeg(t.pitch) end
			if tonumber(vData.roll) then t.roll = tonumber(vData.roll) t.roll_deg = tonumber(vData.roll_deg) or RadToDeg(t.roll) end
			if vData.supports_3d ~= nil or vData.yaw_only ~= nil then t.supports_3d = TargetSupports3DTilt(vData) end
		end
		if self.bPlaceEmotes and tonumber(vData.emote) then t.emote = tonumber(vData.emote) end
		self:RefreshPlacementReadout()
		self:RefreshPlacementControls()
		if self.wndPlaceSimilar:IsShown() then self:RenderPlaceSimilar() end
		self:ShowPlacementStatus(t.swap and ("Previewing " .. t.swap.name .. ".") or "Original model restored.", "info")
		return
	end

	if strKind == "posture" then
		local t = self.tPlaceTarget
		if not self.bPlacePostures or not self:CanEditPlacementTarget() or vData.row ~= t.row then return end
		if t.add and vData.unit ~= nil and vData.unit ~= t.unit then return end
		if vData.ok ~= true then
			self:ShowPlacementStatus(tostring(vData.msg or "Posture preview failed."), "err")
			return
		end
		local strLabel = ktPlacePostureLabels[vData.posture]
		if not strLabel then return end
		t.posture = vData.posture
		if ktPlacePostureLabels[vData.old] then t.oldPosture = vData.old end
		if self.bPlaceEmotes then t.emote = tonumber(vData.emote) or 0 end
		self:RefreshPlacementReadout()
		self:RefreshPlacementControls()
		self:ShowPlacementStatus("Previewing posture: " .. strLabel .. ".", "info")
		return
	end

	if strKind == "scale" then
		local t = self.tPlaceTarget
		if not self.bPlaceScale or not self:CanEditPlacementTarget() or vData.row ~= t.row then return end
		if t.add and vData.unit ~= nil and vData.unit ~= t.unit then return end
		if vData.ok ~= true then
			self:ShowPlacementStatus(tostring(vData.msg or "Scale preview failed."), "err")
			return
		end
		local fScale = tonumber(vData.scale)
		if not fScale or fScale < 0.1 or fScale > 10.0 then return end
		t.scale = fScale
		local fOld = tonumber(vData.old)
		if fOld and fOld >= 0.1 and fOld <= 10.0 then t.oldScale = fOld end
		self:RefreshPlacementReadout()
		self:RefreshPlacementControls()
		self:ShowPlacementStatus(string.format("Previewing scale: %.2fx.", fScale), "info")
		return
	end

	if strKind == "tilt" then
		local t = self.tPlaceTarget
		if not self.bPlaceTilt or not self:CanEditPlacementTarget() or vData.row ~= t.row then return end
		if t.add and vData.unit ~= nil and vData.unit ~= t.unit then return end
		if vData.ok ~= true then
			self:ShowPlacementStatus(tostring(vData.msg or "Tilt preview failed."), "err")
			return
		end
		local fPitch = tonumber(vData.pitch)
		local fRoll = tonumber(vData.roll)
		if not fPitch or not fRoll then return end
		t.pitch = fPitch
		t.roll = fRoll
		t.pitch_deg = tonumber(vData.pitch_deg) or RadToDeg(fPitch)
		t.roll_deg = tonumber(vData.roll_deg) or RadToDeg(fRoll)
		if vData.supports_3d ~= nil or vData.yaw_only ~= nil then
			t.supports_3d = TargetSupports3DTilt(vData)
		end
		self:RefreshPlacementReadout()
		self:RefreshPlacementControls()
		self:ShowPlacementStatus(string.format("Previewing tilt: Pitch %+.1f°, Roll %+.1f°.", t.pitch_deg, t.roll_deg), "info")
		return
	end

	if strKind == "emote" then
		local t = self.tPlaceTarget
		if not self.bPlaceEmotes or not self:CanEditPlacementTarget() or vData.row ~= t.row then return end
		if t.add and vData.unit ~= nil and vData.unit ~= t.unit then return end
		if vData.ok ~= true then
			self:ShowPlacementStatus(tostring(vData.msg or "Emote preview failed."), "err")
			return
		end
		local nEmote = tonumber(vData.emote)
		if nEmote == nil or nEmote < 0 or nEmote > 16383 or nEmote ~= math.floor(nEmote) then return end
		t.emote = nEmote
		local nOldEmote = tonumber(vData.old_emote)
		if nOldEmote ~= nil and nOldEmote >= 0 and nOldEmote <= 16383 and nOldEmote == math.floor(nOldEmote) then
			t.oldEmote = nOldEmote
		end
		if ktPlacePostureLabels[vData.posture] then
			t.posture = vData.posture
		elseif self.bPlacePostures then
			t.posture = nEmote ~= 0 and 7 or 0
		end
		self:RefreshPlacementReadout()
		self:RefreshPlacementControls()
		if nEmote == 0 then
			self:ShowPlacementStatus("Cleared emote (Stand).", "info")
		else
			local strLabel = ktPlaceEmoteLabels[nEmote] or (type(vData.label) == "string" and vData.label ~= "" and vData.label) or FormatPlaceEmote(nEmote)
			self:ShowPlacementStatus("Previewing emote: " .. strLabel .. ".", "info")
		end
		return
	end

	if strKind == "select" or (strKind == "new" and self:CanPreviewNewObject()) then
		if not self.bPlacementAllowed then return end
		self:ClearPlaceSubmitPending()
		self:ClosePlaceSimilar()
		self:ClosePlaceSuggestions()
		self:ClosePlacePostures()
		self.bPlaceFlagDup = false
		local bAdd = strKind == "new"
		local bRowless = not bAdd and (tonumber(vData.row_id) == 0 or vData.row == "s0000000" or vData.script_spawn == true)
		local bScript = bRowless and self.bPlaceScriptSpawns and vData.script_spawn == true and vData.row_id == 0
		if vData.ok == true and (not bRowless or bScript) then
			local t = self.tPlaceTarget
			local bEditingStaged = vData.editing_staged == true
			if bAdd and not bEditingStaged and t and t.add and vData.unit ~= nil and t.unit == vData.unit then
				if ktPlacePostureLabels[vData.posture] then t.posture = vData.posture end
				if self.bPlaceScale and tonumber(vData.scale) then t.scale = tonumber(vData.scale) end
				if self.bPlaceTilt then
					if tonumber(vData.pitch) then t.pitch = tonumber(vData.pitch) t.pitch_deg = tonumber(vData.pitch_deg) or RadToDeg(t.pitch) end
					if tonumber(vData.roll) then t.roll = tonumber(vData.roll) t.roll_deg = tonumber(vData.roll_deg) or RadToDeg(t.roll) end
					if vData.supports_3d ~= nil or vData.yaw_only ~= nil then t.supports_3d = TargetSupports3DTilt(vData) end
				end
				if self.bPlaceEmotes and tonumber(vData.emote) then t.emote = tonumber(vData.emote) end
				self:RefreshPlacementReadout()
				self:RefreshPlacementControls()
				return
			end
			self.strStudioPage, self.strStudioMode = "Move", "Move"
			local strRow = bAdd and "s0000000" or vData.row or (vData.row_id and string.format("s%07d", tonumber(vData.row_id) or 0)) or "?"
			local fX = tonumber(vData.x) or 0
			local fY = tonumber(vData.y) or 0
			local fZ = tonumber(vData.z) or 0
			local fYaw = tonumber(vData.yaw) or 0
			local nPosture = self.bPlacePostures and ktPlacePostureLabels[vData.posture] and vData.posture or nil
			local fScale = self.bPlaceScale and (tonumber(vData.scale) or 1.0) or nil
			local fPitch = self.bPlaceTilt and (tonumber(vData.pitch) or 0) or nil
			local fRoll = self.bPlaceTilt and (tonumber(vData.roll) or 0) or nil
			local nEmote = self.bPlaceEmotes and (tonumber(vData.emote) or 0) or nil
			local bSupports3d = TargetSupports3DTilt(vData)
			self.tPlaceTarget = {
				editable = true,
				editing_staged = bEditingStaged,
				script_spawn = bScript == true,
				script_source = bScript and vData.script_source or nil,
				add = bAdd,
				unit = vData.unit,
				row = strRow,
				row_id = bAdd and 0 or tonumber(vData.row_id),
				source = vData.src,
				pending = type(vData.pending) == "table" and vData.pending or nil,
				moving = vData.moving,
				supports_3d = bSupports3d,
				yaw_only = not bSupports3d,
				oldPosture = bAdd and not bEditingStaged and 0 or nPosture,
				posture = nPosture,
				oldScale = bAdd and not bEditingStaged and (self.bPlaceScale and 1.0 or nil) or fScale,
				scale = fScale,
				oldPitch = bAdd and not bEditingStaged and (self.bPlaceTilt and 0 or nil) or fPitch,
				pitch = fPitch,
				oldRoll = bAdd and not bEditingStaged and (self.bPlaceTilt and 0 or nil) or fRoll,
				roll = fRoll,
				pitch_deg = self.bPlaceTilt and (tonumber(vData.pitch_deg) or RadToDeg(fPitch or 0)) or nil,
				roll_deg = self.bPlaceTilt and (tonumber(vData.roll_deg) or RadToDeg(fRoll or 0)) or nil,
				oldEmote = bAdd and not bEditingStaged and (self.bPlaceEmotes and 0 or nil) or nEmote,
				emote = nEmote,
				creature = tonumber(vData.creature),
				name = tostring(vData.name or "Unknown"),
				world = tonumber(vData.world),
				zone = tonumber(vData.zone),
				x = fX,
				y = fY,
				z = fZ,
				yaw = fYaw,
				ox = tonumber(vData.ox) or fX,
				oy = tonumber(vData.oy) or fY,
				oz = tonumber(vData.oz) or fZ,
				oyaw = tonumber(vData.oyaw) or fYaw,
				dx = 0,
				dy = 0,
				dz = 0,
				dist = 0,
				dyaw_deg = 0,
			}
			self:RefreshPlacementReadout()
			self:RefreshPlacementControls()
			if bEditingStaged then
				self.wndPlaceNote:SetText(type(vData.note) == "string" and vData.note or "")
				self:ShowPlacementStatus("Editing staged preview. Update saves this copy in place.", "info")
			elseif bAdd and self:FinishPlaceDupCopy() then
				-- Duplicate / Stage & Dup: the copy is the new selection
			elseif bAdd then
				self:ShowPlacementStatus("Previewing new spawn.", "info")
			elseif vData.moving == "patrol" then
				self:ShowPlacementStatus("Patrolling NPC. Report route issues in the Bug tab.", "warn")
			elseif bScript then
				self:ShowPlacementStatus("Script spawn selected. Suggestions are applied manually.", "info")
			else
				self:ShowPlacementStatus(string.format("Selected %s (%s).", strRow, self.tPlaceTarget.name), "ok")
			end
		elseif vData.reason == "script_spawn" or bRowless then
			self.strStudioPage = "Details"
			self.tPlaceTarget = {
				editable = false,
				script_spawn = true,
				reason = "script_spawn",
				row = "Script spawn (read-only)",
				row_id = nil,
				creature = tonumber(vData.creature),
				name = tostring(vData.name or "Unknown"),
				world = tonumber(vData.world),
				zone = tonumber(vData.zone),
				x = tonumber(vData.x) or 0,
				y = tonumber(vData.y) or 0,
				z = tonumber(vData.z) or 0,
				yaw = tonumber(vData.yaw) or 0,
				dx = 0,
				dy = 0,
				dz = 0,
				dist = 0,
				dyaw_deg = 0,
			}
			self:RefreshPlacementReadout()
			self:RefreshPlacementControls()
			self:ShowPlacementStatus("Script spawn (read-only) — Report in Bug Tab.", "warn")
		else
			self.tPlaceTarget = nil
			self:RefreshPlacementReadout()
			self:RefreshPlacementControls()
			self:ShowPlacementStatus(tostring(vData.msg or vData.reason or "Target cannot be edited."), "err")
		end
		return
	end

	if strKind == "state" then
		if not self:CanEditPlacementTarget() then return end
		if vData.ok == false then
			self:ShowPlacementStatus(tostring(vData.msg or "Preview update failed."), "err")
			return
		end
		local t = self.tPlaceTarget
		if vData.row ~= nil and t.row ~= "?" and t.row ~= vData.row then return end
		local before = { x=t.x, y=t.y, z=t.z, yaw=t.yaw }
		if vData.x ~= nil then t.x = tonumber(vData.x) or t.x end
		if vData.y ~= nil then t.y = tonumber(vData.y) or t.y end
		if vData.z ~= nil then t.z = tonumber(vData.z) or t.z end
		if vData.yaw ~= nil then t.yaw = tonumber(vData.yaw) or t.yaw end
		if self.bPlacePostures and ktPlacePostureLabels[vData.posture] then t.posture = vData.posture end
		if self.bPlaceScale and tonumber(vData.scale) then t.scale = tonumber(vData.scale) end
		if self.bPlaceTilt then
			if tonumber(vData.pitch) then t.pitch = tonumber(vData.pitch) t.pitch_deg = tonumber(vData.pitch_deg) or RadToDeg(t.pitch) end
			if tonumber(vData.roll) then t.roll = tonumber(vData.roll) t.roll_deg = tonumber(vData.roll_deg) or RadToDeg(t.roll) end
			if vData.supports_3d ~= nil or vData.yaw_only ~= nil then t.supports_3d = TargetSupports3DTilt(vData) end
		end
		if self.bPlaceEmotes and tonumber(vData.emote) then t.emote = tonumber(vData.emote) end
		t.dx = tonumber(vData.dx) or 0
		t.dy = tonumber(vData.dy) or 0
		t.dz = tonumber(vData.dz) or 0
		t.dist = tonumber(vData.dist) or 0
		t.dyaw_deg = tonumber(vData.dyaw_deg) or 0
		t.moved = vData.moved == true
		if before.x ~= t.x or before.y ~= t.y or before.z ~= t.z or before.yaw ~= t.yaw then
			t.studioUndo = self.tPlaceDrag and self.tPlaceDrag.inline and self.tPlaceDrag.origin or before
		end
		self:RefreshPlacementReadout()
		self:RefreshPlacementControls()
		self:ShowPlacementStatus(string.format("Moved %.2f m from start    /    Turned %+.1f°", t.dist, t.dyaw_deg), "info")
		return
	end

	if strKind == "reset" then
		self:ClearPlaceSubmitPending()
		if vData.ok == false then
			self:RefreshPlacementControls()
			self:ShowPlacementStatus(tostring(vData.msg or "Reset failed."), "err")
			return
		end
		local t = self.tPlaceTarget
		if t and t.add then
			self:FinishPlacementSubmission("New spawn preview cleared.", "info")
			return
		end
		if type(t) == "table" then
			t.swap = nil
			t.posture = ktPlacePostureLabels[vData.posture] and vData.posture or t.oldPosture
			if self.bPlaceScale then
				local fResetScale = tonumber(vData.scale)
				t.scale = (fResetScale and fResetScale >= 0.1 and fResetScale <= 10.0) and fResetScale or t.oldScale
			end
			if self.bPlaceTilt then
				t.pitch = tonumber(vData.pitch) or t.oldPitch
				t.roll = tonumber(vData.roll) or t.oldRoll
				t.pitch_deg = tonumber(vData.pitch_deg) or RadToDeg(t.pitch or 0)
				t.roll_deg = tonumber(vData.roll_deg) or RadToDeg(t.roll or 0)
			end
			if self.bPlaceEmotes then
				local nResetEmote = tonumber(vData.emote)
				t.emote = (nResetEmote and nResetEmote >= 0 and nResetEmote <= 16383) and nResetEmote or t.oldEmote
			end
			if t.ox ~= nil then t.x = t.ox end
			if t.oy ~= nil then t.y = t.oy end
			if t.oz ~= nil then t.z = t.oz end
			if t.oyaw ~= nil then t.yaw = t.oyaw end
			t.dx = 0
			t.dy = 0
			t.dz = 0
			t.dist = 0
			t.dyaw_deg = 0
			t.moved = false
			t.studioUndo = nil
			self.strStudioPage = self.strStudioMode or "Move"
		end
		local strRow = t and t.script_spawn and "script spawn" or tostring(vData.row or (t and t.row) or "target")
		self:RefreshPlacementReadout()
		self:RefreshPlacementControls()
		self:ShowPlacementStatus("Reset preview for " .. strRow .. ".", "ok")
		return
	end

	if strKind == "submitted" or strKind == "batch_submitted" then
		self:ClearPlaceSubmitPending()
		if vData.ok ~= true then
			self:RefreshPlacementControls()
			self:ShowPlacementStatus(tostring(vData.msg or "Submit failed."), "err")
			return
		end
		local strMessage = strKind == "batch_submitted"
			and string.format("Submitted batch #%s.", tostring(vData.batch or "?"))
			or string.format("Submitted proposal #%s.", tostring(vData.id or "?"))
		if strKind == "batch_submitted" then
			self.tPlaceQueue = nil
			self.nPlaceStageCount = 0
		end
		self:FinishPlacementSubmission(strMessage, "ok")
		return
	end

	if strKind == "err" then
		self:ClearPlaceSubmitPending()
		self.bPlaceDupPending = false
		self.strPlaceDupNote = nil
		local strCode = tostring(vData.code or "")
		local strMsg = tostring(vData.msg or "Placement command failed.")
		if strCode == "denied" then
			self:ResetPlacementSessionState()
			self.bPlacementHelloAcked = true
			self:PrintPlaceNotice(strMsg)
			return
		elseif strCode == "duplicate" then
			self:FinishPlacementSubmission(string.format("Already submitted as proposal #%s.", tostring(vData.id or "?")), "info")
			return
		elseif strCode == "no_target" then
			self.tPlaceTarget = nil
			if self.tPlacePatrol and self.tPlacePatrol.target == "selected" then
				self.tPlacePatrol = nil
			end
			self:ClosePlaceSimilar()
			self:ClosePlacePostures()
			self:RefreshPlacementReadout()
		end
		self:RefreshPlacementControls()
		self:ShowPlacementStatus(strMsg, "err")
		if self.wndPlaceNearby and self.wndPlaceNearby:IsShown() then
			self.wndPlaceNearbyStatus:SetText(strMsg)
		end
		if self.wndPlaceSimilar and self.wndPlaceSimilar:IsShown() then
			self.wndPlaceSimilarStatus:SetText(strMsg)
		end
		if self.wndPlaceSuggestions and self.wndPlaceSuggestions:IsShown() then
			self:RenderPlaceSuggestions()
			self.wndPlaceSuggestionsStatus:SetText(strMsg)
			if self.bPlaceShowingQueue and strCode == "duplicate_batch" then
				self:SendPlaceCommand("/s !place batch")
			end
		end
		if self.wndPlaceMine and self.wndPlaceMine:IsShown() then
			self:RefreshPlaceMineActions()
			self.wndPlaceMineStatus:SetText(strMsg)
		end
		if self.wndPlacePatrol and self.wndPlacePatrol:IsShown() and self.wndPlacePatrolStatus then
			self.wndPlacePatrolStatus:SetText(strMsg)
		end
	end
end

-- === Placement Studio: Patrol Route Authoring ===

local ktPatrolDwellCycle = { 0, 2, 5, 10 }

function NexusBugReport:InitPlacementPatrolControls()
	self.wndPlacePatrolRow = self.wndPlacement:FindChild("PlacePatrolRow")
	self.wndPlacePatrolSummary = self.wndPlacement:FindChild("PlacePatrolSummary")
	self.wndPlacePatrolOpenBtn = self.wndPlacement:FindChild("PlacePatrolOpenBtn")
	self.wndPlacePatrol = self.wndPlacement:FindChild("PlacePatrol")
	self.wndPlacePatrolTargetText = self.wndPlacePatrol:FindChild("PlacePatrolTargetText")
	self.wndPlacePatrolTargetSelBtn = self.wndPlacePatrol:FindChild("PlacePatrolTargetSelBtn")
	self.wndPlacePatrolTargetStagedBtn = self.wndPlacePatrol:FindChild("PlacePatrolTargetStagedBtn")
	self.wndPlacePatrolModeLoopBtn = self.wndPlacePatrol:FindChild("PlacePatrolModeLoopBtn")
	self.wndPlacePatrolModePingPongBtn = self.wndPlacePatrol:FindChild("PlacePatrolModePingPongBtn")
	self.wndPlacePatrolDwellEdit = self.wndPlacePatrol:FindChild("PlacePatrolDwellEdit")
	self.wndPlacePatrolAddBtn = self.wndPlacePatrol:FindChild("PlacePatrolAddBtn")
	self.wndPlacePatrolUndoBtn = self.wndPlacePatrol:FindChild("PlacePatrolUndoBtn")
	self.wndPlacePatrolClearBtn = self.wndPlacePatrol:FindChild("PlacePatrolClearBtn")
	self.wndPlacePatrolList = self.wndPlacePatrol:FindChild("PlacePatrolList")
	self.wndPlacePatrolStatus = self.wndPlacePatrol:FindChild("PlacePatrolStatus")
	self.wndPlacePatrolStageBtn = self.wndPlacePatrol:FindChild("PlacePatrolStageBtn")
	self.wndPlacePatrolSubmitBtn = self.wndPlacePatrol:FindChild("PlacePatrolSubmitBtn")
	self.tPlacePatrolRows = {}
	if self.wndPlacePatrolDwellEdit then
		self.wndPlacePatrolDwellEdit:SetMaxTextLength(6)
		self.wndPlacePatrolDwellEdit:SetText("0")
	end
end

function NexusBugReport:ClosePlacePatrol()
	self:SetStudioOverlay(self.wndPlacePatrol, false)
	self.bPlacePatrolPickingStaged = false
end

function NexusBugReport:RefreshPlacePatrolSummary()
	if not self.wndPlacePatrolRow then return end
	if not self.bPlacePatrols then
		self.wndPlacePatrolRow:Show(false)
		return
	end
	local tPatrol = type(self.tPlacePatrol) == "table" and self.tPlacePatrol or nil
	local nWps = tPatrol and #(tPatrol.waypoints or {}) or 0
	if self.wndPlacePatrolOpenBtn then
		self.wndPlacePatrolOpenBtn:Enable(self.bPlacementAllowed == true and not self:IsEditingStaged())
	end
	if self.wndPlacePatrolSummary then
		if tPatrol and (nWps > 0 or tPatrol.target ~= nil) then
			local strMode = tPatrol.mode == "ping_pong" and "Ping-Pong" or "Loop"
			local strWho = tPatrol.target == "staged"
				and ("Staged #" .. tostring(tPatrol.staged or "?"))
				or tostring(tPatrol.row or "target")
			self.wndPlacePatrolSummary:SetText(string.format("Patrol (%s): %d WPs (%s)", strWho, nWps, strMode))
		else
			self.wndPlacePatrolSummary:SetText("Patrol: none")
		end
	end
	if self.wndPlacePatrol and self.wndPlacePatrol:IsShown() then
		self:RenderPlacePatrol()
	end
end

function NexusBugReport:OnPlacePatrolOpen()
	if not self.bPlacementAllowed or not self.bPlacePatrols or not self.wndPlacePatrol then return end
	self:ClosePlaceMine()
	self:ClosePlaceNearby()
	self:ClosePlaceSimilar()
	self:ClosePlaceSuggestions()
	self:ClosePlacePostures()
	self.bPlacePatrolPickingStaged = false
	self:SetStudioOverlay(self.wndPlacePatrol, true)
	if self.wndPlacePatrolStatus then self.wndPlacePatrolStatus:SetText("") end
	if (not self.tPlacePatrol or self.tPlacePatrol.target == nil) and self.tPlaceTarget ~= nil then
		self:SendPlaceCommand("/s !place patrol target")
	else
		self:SendPlaceCommand("/s !place patrol status")
	end
	self:RenderPlacePatrol()
end

function NexusBugReport:OnPlacePatrolClose()
	self:ClosePlacePatrol()
	self:RefreshPlacePatrolSummary()
end

function NexusBugReport:OnPlacePatrolTargetSelected()
	if not self.bPlacePatrols then return end
	self.bPlacePatrolPickingStaged = false
	self:SendPlaceCommand("/s !place patrol target")
end

function NexusBugReport:OnPlacePatrolPickStaged()
	if not self.bPlacePatrols or (not self.bPlaceProposals and not self.bPlaceScriptSpawns) then return end
	self.bPlacePatrolPickingStaged = true
	if self.wndPlacePatrolStatus then self.wndPlacePatrolStatus:SetText("Select a staged edit to attach patrol...") end
	self:SendPlaceCommand("/s !place batch")
	self:RenderPlacePatrol()
end

function NexusBugReport:OnPlacePatrolStagedChoose(wndHandler)
	if not self.bPlacePatrols then return end
	local nIdx = wndHandler and wndHandler:GetData()
	if type(nIdx) ~= "number" or nIdx < 1 then return end
	self.bPlacePatrolPickingStaged = false
	self:SendPlaceCommand(string.format("/s !place patrol target staged %d", nIdx))
end

function NexusBugReport:OnPlacePatrolMode(wndHandler)
	if not self.bPlacePatrols or not wndHandler then return end
	local strMode = wndHandler:GetName() == "PlacePatrolModePingPongBtn" and "ping_pong" or "loop"
	self:SendPlaceCommand("/s !place patrol mode " .. strMode)
end

function NexusBugReport:OnPlacePatrolAddWp()
	if not self.bPlacePatrols then return end
	local strDwell = self.wndPlacePatrolDwellEdit and self.wndPlacePatrolDwellEdit:GetText() or "0"
	local strCmd, strErr = FormatPlacePatrolAddCommand(strDwell)
	if not strCmd then
		if self.wndPlacePatrolStatus then self.wndPlacePatrolStatus:SetText(strErr) end
		return
	end
	if self.wndPlacePatrolStatus then self.wndPlacePatrolStatus:SetText("") end
	self:SendPlaceCommand(strCmd)
end

function NexusBugReport:OnPlacePatrolUndo()
	if not self.bPlacePatrols then return end
	self:SendPlaceCommand("/s !place patrol undo")
end

function NexusBugReport:OnPlacePatrolClear()
	if not self.bPlacePatrols then return end
	self:SendPlaceCommand("/s !place patrol clear")
end

function NexusBugReport:OnPlacePatrolWpDwellCycle(wndHandler)
	if not self.bPlacePatrols or not wndHandler then return end
	local nWp = wndHandler:GetData()
	local tWps = self.tPlacePatrol and self.tPlacePatrol.waypoints
	if type(nWp) ~= "number" or not tWps or not tWps[nWp] then return end
	local fCur = tonumber(tWps[nWp].dwell_s) or 0
	local fNext = ktPatrolDwellCycle[1]
	for i, fPreset in ipairs(ktPatrolDwellCycle) do
		if fCur < fPreset - 0.05 then
			fNext = fPreset
			break
		elseif math.abs(fCur - fPreset) <= 0.05 then
			fNext = ktPatrolDwellCycle[(i % #ktPatrolDwellCycle) + 1]
			break
		end
	end
	self:SendPlaceCommand(string.format("/s !place patrol dwell %d %s", nWp, tostring(fNext)))
end

function NexusBugReport:SubmitPlacePatrolCommand(bStage)
	if not self.bPlacePatrols or self.bPlaceSubmitPending then return end
	local tPatrol = type(self.tPlacePatrol) == "table" and self.tPlacePatrol or nil
	if not tPatrol or not tPatrol.target or #(tPatrol.waypoints or {}) < 2 then return end
	if bStage and (tPatrol.target == "staged" or not self.bPlaceProposals) then return end
	local strNote = SanitizePlaceNote(self.wndPlaceNote and self.wndPlaceNote:GetText() or "")
	local strVerb = bStage and "stage" or "submit"
	local strCmd = "/s !place patrol " .. strVerb .. (strNote ~= "" and (" " .. strNote) or "")
	if not self:SendPlaceCommand(strCmd) then return end
	self.bPlaceSubmitPending = true
	if self.timerPlaceSubmit then self.timerPlaceSubmit:Stop() end
	self.timerPlaceSubmit = ApolloTimer.Create(kPlaceSubmitTimeoutSec, false, "OnPlaceSubmitTimeout", self)
	if self.wndPlacePatrolStatus then
		self.wndPlacePatrolStatus:SetText(
			tPatrol.target == "staged" and "Attaching patrol to staged edit..."
			or (bStage and "Staging patrol route..." or "Submitting patrol route...")
		)
	end
	self:RenderPlacePatrol()
end

function NexusBugReport:OnPlacePatrolStage()
	self:SubmitPlacePatrolCommand(true)
end

function NexusBugReport:OnPlacePatrolSubmit()
	self:SubmitPlacePatrolCommand(false)
end

function NexusBugReport:HandlePlacePatrolPayload(strKind, vData)
	if not self.bPlacePatrols then return end
	if strKind == "patrol_attached" then
		self:ClearPlaceSubmitPending()
		self.tPlacePatrol = nil
		self.bPlacePatrolPickingStaged = false
		self:ClosePlacePatrol()
		self:RefreshPlacementControls()
		local strMode = vData.mode == "ping_pong" and "Ping-Pong" or "Loop"
		self:ShowPlacementStatus(
			string.format("Attached %d-waypoint patrol (%s) to staged #%s.", tonumber(vData.n) or 0, strMode, tostring(vData.staged or "?")),
			"ok"
		)
		return
	end
	if vData.ok ~= true then return end
	self.tPlacePatrol = {
		target = vData.target,
		staged = tonumber(vData.staged),
		row = vData.row,
		creature = tonumber(vData.creature) or 0,
		mode = vData.mode == "ping_pong" and "ping_pong" or "loop",
		n = tonumber(vData.n) or #(type(vData.waypoints) == "table" and vData.waypoints or {}),
		max = tonumber(vData.max) or 32,
		length_m = tonumber(vData.length_m) or 0,
		waypoints = type(vData.waypoints) == "table" and vData.waypoints or {},
	}
	if self.wndPlacePatrolStatus and self.wndPlacePatrol and self.wndPlacePatrol:IsShown() then
		self.wndPlacePatrolStatus:SetText("")
	end
	self:RefreshPlacePatrolSummary()
end

function NexusBugReport:RenderPlacePatrol()
	if not self.wndPlacePatrol then return end
	for _, wnd in ipairs(self.tPlacePatrolRows or {}) do wnd:Destroy() end
	self.tPlacePatrolRows = {}
	local tPatrol = type(self.tPlacePatrol) == "table" and self.tPlacePatrol or {}
	local tWps = type(tPatrol.waypoints) == "table" and tPatrol.waypoints or {}
	local nWps = #tWps
	local nMax = tonumber(tPatrol.max) or 32
	local strMode = tPatrol.mode == "ping_pong" and "ping_pong" or "loop"
	local bHasTarget = tPatrol.target ~= nil
	local bStaged = tPatrol.target == "staged"

	if self.wndPlacePatrolTargetText then
		if bStaged then
			self.wndPlacePatrolTargetText:SetText(string.format(
				"Target: Staged #%s (%s)  •  %d/%d WPs  •  %.1fm",
				tostring(tPatrol.staged or "?"), tostring(tPatrol.row or "new"), nWps, nMax, tonumber(tPatrol.length_m) or 0
			))
		elseif tPatrol.target == "selected" then
			self.wndPlacePatrolTargetText:SetText(string.format(
				"Target: %s (#%d)  •  %d/%d WPs  •  %.1fm",
				tostring(tPatrol.row or "new"), tonumber(tPatrol.creature) or 0, nWps, nMax, tonumber(tPatrol.length_m) or 0
			))
		else
			self.wndPlacePatrolTargetText:SetText("Target: None — click Use Target or Attach Staged")
		end
	end
	if self.wndPlacePatrolTargetSelBtn then self.wndPlacePatrolTargetSelBtn:Enable(self.tPlaceTarget ~= nil and not self.bPlaceSubmitPending) end
	if self.wndPlacePatrolTargetStagedBtn then
		local bCanStaged = (self.bPlaceProposals == true or self.bPlaceScriptSpawns == true)
		self.wndPlacePatrolTargetStagedBtn:Show(bCanStaged)
		self.wndPlacePatrolTargetStagedBtn:Enable(bCanStaged and not self.bPlaceSubmitPending)
	end
	if self.wndPlacePatrolModeLoopBtn then
		self.wndPlacePatrolModeLoopBtn:SetCheck(strMode == "loop")
		self.wndPlacePatrolModeLoopBtn:Enable(not self.bPlaceSubmitPending)
	end
	if self.wndPlacePatrolModePingPongBtn then
		self.wndPlacePatrolModePingPongBtn:SetCheck(strMode == "ping_pong")
		self.wndPlacePatrolModePingPongBtn:Enable(not self.bPlaceSubmitPending)
	end
	if self.wndPlacePatrolAddBtn then self.wndPlacePatrolAddBtn:Enable(bHasTarget and nWps < nMax and not self.bPlaceSubmitPending) end
	if self.wndPlacePatrolUndoBtn then self.wndPlacePatrolUndoBtn:Enable(nWps > 0 and not self.bPlaceSubmitPending) end
	if self.wndPlacePatrolClearBtn then self.wndPlacePatrolClearBtn:Enable(nWps > 0 and not self.bPlaceSubmitPending) end

	if self.bPlacePatrolPickingStaged then
		local tQueue = self.tPlaceQueue or {}
		if #tQueue == 0 and self.wndPlacePatrolStatus then
			self.wndPlacePatrolStatus:SetText("No staged edits available.")
		end
		for nIdx, tItem in ipairs(tQueue) do
			local strAct = tostring(tItem.action or "")
			if strAct == "add" or strAct == "move" or strAct == "rotate" or strAct == "swap" or strAct == "scale" or strAct == "patrol" then
				local wnd = Apollo.LoadForm(self.xmlDoc, "PlacePatrolStagedRow", self.wndPlacePatrolList, self)
				local strRow = (type(tItem.row) == "string" and tItem.row ~= "") and tItem.row or "new"
				local strLabel = string.format("#%d  %s  (%s  #%s)", nIdx, ktPlaceSuggestionActions[strAct] or strAct, strRow, tostring(tItem.creature or "?"))
				if tonumber(tItem.patrol_n) and tonumber(tItem.patrol_n) > 0 then
					strLabel = strLabel .. string.format(" [%d WPs]", tonumber(tItem.patrol_n))
				end
				wnd:FindChild("PlacePatrolStagedText"):SetText(strLabel)
				wnd:SetData(nIdx)
				self.tPlacePatrolRows[#self.tPlacePatrolRows + 1] = wnd
			end
		end
	else
		for nIdx, tWp in ipairs(tWps) do
			local wnd = Apollo.LoadForm(self.xmlDoc, "PlacePatrolWpRow", self.wndPlacePatrolList, self)
			local fDwell = tonumber(tWp.dwell_s) or 0
			wnd:FindChild("PlacePatrolWpText"):SetText(string.format(
				"#%d  (%.1f, %.1f, %.1f)  •  dwell %.1fs",
				tonumber(tWp.i) or nIdx, tonumber(tWp.x) or 0, tonumber(tWp.y) or 0, tonumber(tWp.z) or 0, fDwell
			))
			local wndDwell = wnd:FindChild("PlacePatrolWpDwellBtn")
			wndDwell:SetText(string.format("%.0fs Dwell", fDwell))
			wndDwell:SetData(nIdx)
			wndDwell:Enable(not self.bPlaceSubmitPending)
			self.tPlacePatrolRows[#self.tPlacePatrolRows + 1] = wnd
		end
	end
	if self.wndPlacePatrolList then
		self.wndPlacePatrolList:ArrangeChildrenVert()
	end
	local bCanSave = bHasTarget and nWps >= 2 and not self.bPlaceSubmitPending
	if self.wndPlacePatrolStageBtn then
		local bShowStage = self.bPlaceProposals == true and not bStaged
		self.wndPlacePatrolStageBtn:Show(bShowStage)
		self.wndPlacePatrolStageBtn:Enable(bShowStage and bCanSave)
	end
	if self.wndPlacePatrolSubmitBtn then
		self.wndPlacePatrolSubmitBtn:SetText(bStaged and "Attach to Staged" or "Submit Patrol")
		self.wndPlacePatrolSubmitBtn:Enable(bCanSave)
	end
end

local NexusBugReportInst = NexusBugReport:new()
NexusBugReportInst:Init()
