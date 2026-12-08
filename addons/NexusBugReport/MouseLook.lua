-- The stock client writes these switches at character exit. Checkpoint them
-- while playing so the same realm account can restore them after a crash.
local ktCVars = {
	{ "player.mouseLookWhileIdle", true },
	{ "player.mouseLookWhileMoving", true },
	{ "player.mouseLookWhileCombat", true },
	{ "player.mouseLookWhileUI" },
	{ "player.mouseLookWhilePositionalAOESpell", true },
	{ "player.mouseLookCrosshair" },
}

local MouseLook = {}
NexusMouseLook = MouseLook

local function ControllerOriginals()
	local gp = Apollo.GetAddon("NexusGamepad")
	if gp and gp.bEnabled then return true, gp.tSavedCVars end
	return false, nil
end

local function ReadFlags()
	local bController, tOriginals = ControllerOriginals()
	local nFlags = 0
	for i, tCVar in ipairs(ktCVars) do
		local bValue
		if bController and tCVar[2] then
			if not tOriginals then return nil end
			bValue = tOriginals[tCVar[1]]
		else
			bValue = Apollo.GetConsoleVariable(tCVar[1])
		end
		if type(bValue) ~= "boolean" then return nil end
		if bValue then nFlags = nFlags + 2 ^ (i - 1) end
	end
	return nFlags
end

local function ApplyFlags(nFlags)
	local bController, tOriginals = ControllerOriginals()
	if bController and not tOriginals then return false end
	for i, tCVar in ipairs(ktCVars) do
		local bValue = math.floor(nFlags / 2 ^ (i - 1)) % 2 == 1
		if bController and tCVar[2] then
			tOriginals[tCVar[1]] = bValue
		else
			Apollo.SetConsoleVariable(tCVar[1], bValue)
		end
	end
	return true
end

function MouseLook.Reset(addon)
	if addon.tMouseLook then
		addon.tMouseLook.timer:Stop()
		addon.tMouseLook = nil
	end
end

function MouseLook.Enable(addon)
	if addon.tMouseLook then return end
	addon.tMouseLook = { timer = ApolloTimer.Create(0.5, true, "OnMouseLookTick", addon) }
end

function MouseLook.Tick(addon)
	local t = addon.tMouseLook
	if not t or not GameLib.GetPlayerUnit() then return end

	if t.restore ~= nil then
		local ok, bApplied = pcall(ApplyFlags, t.restore)
		if ok and bApplied then
			t.saved = t.restore
			t.restore = nil
		end
		return
	end

	if t.retryTicks and t.retryTicks > 0 then
		t.retryTicks = t.retryTicks - 1
		return
	end

	-- A nil saved mask means the account has yet to be read. -1 means the
	-- server has no checkpoint and we can import the current preferences.
	local nFlags
	if t.saved ~= nil then
		local ok, nCurrent = pcall(ReadFlags)
		if not ok or nCurrent == nil then return end
		-- A lost reply may hide a successful write. Send the current mask
		-- again even if the player has switched back to the last acked mask.
		if nCurrent == t.saved and t.sequence == nil then return end
		nFlags = nCurrent
	end
	addon.nMouseLookSequence = ((addon.nMouseLookSequence or 0) + 1) % 4294967296
	t.sequence = addon.nMouseLookSequence
	t.sent = nFlags
	t.retryTicks = 3
	local strCommand = string.format("/s !bugi mouselook %.0f", t.sequence)
	if nFlags ~= nil then strCommand = strCommand .. string.format(" %d", nFlags) end
	pcall(ChatSystemLib.Command, strCommand)
end

function MouseLook.OnReply(addon, data)
	local t = addon.tMouseLook
	if not t or t.sequence == nil or data.seq ~= t.sequence then return end
	local nFlags = data.flags
	if data.ok ~= true then return end
	if nFlags ~= nil and (type(nFlags) ~= "number" or nFlags % 1 ~= 0 or nFlags < 0 or nFlags > 63) then return end
	if t.sent ~= nil and t.sent ~= nFlags then return end

	if t.sent ~= nil then
		t.saved = nFlags
	elseif nFlags ~= nil then
		t.restore = nFlags
	else
		t.saved = -1
	end
	t.sequence = nil
	t.retryTicks = nil
end
