-- NexusUIFixes: small guards around stock (Carbine) addons on the final client. Nothing here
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

-- #1032. At compact width the flipped player frame gives the decoration 297+7+37 = 341 units.
-- The two non-iconic friendly faction sprites need 122+(361-128) = 355 before the middle
-- can stretch. Give the transparent left edge 14 more units. Keep the portrait side fixed.
local function AlignPlayerRing(frame)
    local art = frame and frame.wndAttachment
    if not art then return end
    local sprite = (art:GetSprite() or ""):match("[^:]+$")
    local compact = not frame.bShowMaxShield and not frame.bShowMaxAbsorb
    local adjust = compact and (sprite == "spr_TargetFrame_FrameFriendlyExileFlipped"
                            or sprite == "spr_TargetFrame_FrameFriendlyDominionFlipped")
    local adjusted = frame.bNexusRingAdjusted == true
    if adjust == adjusted then return end

    local left, top, right, bottom = art:GetAnchorOffsets()
    if left ~= (adjusted and -21 or -7) or top ~= -78 or right ~= 37 or bottom ~= 64 then return end
    art:SetAnchorOffsets(adjust and -21 or -7, top, right, bottom)
    frame.bNexusRingAdjusted = adjust
end

-- Run after the stock half-second sprite update. Options can recreate the individual frames.
function NexusUIFixes:HookPlayerRing()
    local hud = Apollo.GetAddon("TargetFrame")
    if not hud or type(hud.OnSlowUpdate) ~= "function" or hud.bNexusRingHook then return end
    local update = hud.OnSlowUpdate
    hud.OnSlowUpdate = function(frames, ...)
        update(frames, ...)
        AlignPlayerRing(frames.luaUnitFrame)
    end
    hud.bNexusRingHook = true
end

-- #1101. Stock Nameplates reuses the previous unit's bar. SetMax leaves its displayed
-- value intact and animated SetProgress only changes the goal. Draining 30000 HP at
-- 4 * 654 HP/s leaves a Feeder looking full for 11 seconds. Repair overflow once at
-- assignment so subsequent damage and healing still animate at the stock speed.
function NexusUIFixes:HookNameplates()
    local plates = Apollo.GetAddon("Nameplates")
    if not plates or type(plates.OnUnitCreated) ~= "function" or plates.bNexusHealthHook then return end
    local create = plates.OnUnitCreated
    plates.OnUnitCreated = function(self, unit, ...)
        create(self, unit, ...)
        if not unit or not unit:IsValid() or not self.arUnit2Nameplate then return end
        local plate = self.arUnit2Nameplate[unit:GetId()]
        if not plate or plate.unitOwner ~= unit or plate.strUnitType == "Simple" then return end
        local bar = plate.wnd and plate.wnd.healthBar
        if not bar or not bar.GetProgress then return end
        local max = unit:GetMaxHealth()
        local displayed = bar:GetProgress()
        if not max or max <= 0 or not displayed or displayed <= max then return end
        local hp = unit:GetHealth()
        if hp then
            bar:SetMax(max)
            bar:SetProgress(hp)
        end
    end
    plates.bNexusHealthHook = true
end

function NexusUIFixes:HookFrames()
    self:HookPlayerRing()
    self:HookNameplates()
end

-- Apply the ability trainer guard when its addon is available.
function NexusUIFixes:Apply()
    self.bAbilityVendor = NexusUIFixes.GuardReentry(Apollo.GetAddon("AbilityVendor"), "OnClose")
    return self.bAbilityVendor
end

function NexusUIFixes:OnLoad()
    self:HookFrames()
    Apollo.RegisterEventHandler("CharacterCreated", "HookFrames", self)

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
