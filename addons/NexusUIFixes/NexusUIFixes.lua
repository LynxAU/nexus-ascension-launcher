-- NexusUIFixes: small guards around stock (Carbine) addons whose own code errors on the final client. Nothing here
-- replaces a stock addon or copies its code: each fix wraps one method of the running addon at load time.
--
-- AbilityVendor (the ability trainer window, e.g. 54658 M.A.C. in Settler's Reach; ticket #620). Its OnClose calls
-- Event_CancelTraining() while the window is still up. While the client's interaction is the trainer (type 0x2A),
-- that ends the interaction and fires AbilitiesWindowClose, whose handler is OnClose again: the nested call destroys
-- the window and empties tWndRefs, then the outer call reads tWndRefs.wndMain and stops with "attempt to index field
-- 'wndMain' (a nil value)" (AbilityVendor.lua:88) every time the window is closed with its X or Escape. The guard
-- lets the nested call return at once, so the outer call finishes its own save-and-destroy. Walking out of range
-- already worked (the client ends the interaction before the event, so there is no nested call) and still does.

require "Apollo"

local NexusUIFixes = {}

-- Exposed for the unit tests (tests/NexusUIFixes.test.lua).
NexusUIFixes_Module = NexusUIFixes

function NexusUIFixes:new(o)
    o = o or {}
    setmetatable(o, self)
    self.__index = self
    return o
end

function NexusUIFixes:Init()
    Apollo.RegisterAddon(self)
end

-- Wraps addon[strMethod] so a call made while one is already running returns at once. The flag is cleared even when
-- the wrapped method errors, and the error still reaches the client's addon-error report. Returns true when wrapped
-- (now or before), false when the addon or the method is missing.
function NexusUIFixes.GuardReentry(tAddon, strMethod)
    if type(tAddon) ~= "table" or type(tAddon[strMethod]) ~= "function" then
        return false
    end
    tAddon.tNexusGuarded = tAddon.tNexusGuarded or {}
    if tAddon.tNexusGuarded[strMethod] then
        return true
    end
    local fnOriginal = tAddon[strMethod]
    local bRunning = false
    tAddon[strMethod] = function(...)
        if bRunning then
            return
        end
        bRunning = true
        local tResult = { pcall(fnOriginal, ...) }
        bRunning = false
        if not tResult[1] then
            error(tResult[2], 0)
        end
        return unpack(tResult, 2)
    end
    tAddon.tNexusGuarded[strMethod] = true
    return true
end

-- Applies every guard whose addon is loaded; true when all are in place.
function NexusUIFixes:Apply()
    self.bAbilityVendor = NexusUIFixes.GuardReentry(Apollo.GetAddon("AbilityVendor"), "OnClose")
    return self.bAbilityVendor
end

function NexusUIFixes:OnLoad()
    -- Stock addons load before this one, so the guard normally goes on here. If AbilityVendor was not up yet, the
    -- trainer window's open event (which AbilityVendor handles too) puts it on before the window can be closed.
    if not self:Apply() then
        Apollo.RegisterEventHandler("ToggleAbilitiesWindow", "OnToggleAbilitiesWindow", self)
    end
end

function NexusUIFixes:OnToggleAbilitiesWindow()
    if self:Apply() then
        Apollo.RemoveEventHandler("ToggleAbilitiesWindow", self)
    end
end

local NexusUIFixesInst = NexusUIFixes:new()
NexusUIFixesInst:Init()
