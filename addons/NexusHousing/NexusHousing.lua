-- The final Housing addon listens for HousingButton* events. Its older
-- Datachron menu waits for a loader event and sends different button names.
-- The fallback bar hosts the client's own housing game commands (GCBar 30..35), which
-- open the stock windows for plot selection, preview, confirmation, payment
-- and edit mode. This addon only decides when the bar is shown.
require "Apollo"
require "GameLib"
require "HousingLib"
require "HousingPlot"
require "Window"
require "XmlDoc"

local Bar = {}
local SKY_WORLD, SKY_PROPERTY, YARD = 1229, 35, 531
-- Tutorial IDs (not TutorialPage IDs). The client owns translation, tutorial
-- preferences, and the character's viewed state.
local WELCOME, COSTS = 140, 143

local function ownPlot()
    if GameLib.GetCurrentWorldId() ~= SKY_WORLD or not HousingLib.IsHousingWorld()
        or not HousingLib.IsOnMyResidence() then return end
    local home = HousingLib.GetResidence()
    if not home or home:IsWarplotResidence() or (home:GetPlotCount() or 0) < 1 then return end
    return HousingLib.GetPlot(1) -- Lua indexes the central house plot first
end

-- Build 16042 ActionBarShortcutSet 1553. Prefer the player's own dock,
-- orientation and hotkeys. Keep our six commands as a fallback when the
-- shortcut addon is disabled, on older realms, or during a path selector.
local function stockLandscape()
    local ui = Apollo.GetAddon and Apollo.GetAddon("ActionBarShortcut")
    local state = ui and ui.tActionBarSettings and ui.tActionBarSettings[7]
    if not state or not state.bIsVisible or state.nShortcuts ~= 7 then return end
    local rows = ui.bDocked and ui.tActionBars or (ui.bHorz and ui.tActionBarsHorz or ui.tActionBarsVert)
    local row = rows and rows[7]
    if not row or not row:IsShown() then return end
    local slots = row:FindChild("ActionBarContainer")
    return slots and slots:GetChildren()[1]
end

function Bar:OnLoad()
    self.xml = XmlDoc.CreateFromFile("NexusHousing.xml")
    self.xml:RegisterCallback("OnReady", self)
end

function Bar:OnReady()
    self.window = Apollo.LoadForm(self.xml, "SkyplotBar", nil, self)
    if not self.window then return end
    Apollo.RegisterEventHandler("HousingPanelControlOpen", "OnPanel", self)
    Apollo.RegisterEventHandler("HousingPanelControlClose", "OnClose", self)
    Apollo.RegisterEventHandler("ChangeWorld", "OnLeave", self)
    Apollo.RegisterEventHandler("ShowActionBarShortcut", "OnShortcut", self)
    Apollo.RegisterEventHandler("ShowActionBarShortcutDocked", "OnShortcutLayout", self)
    Apollo.RegisterEventHandler("HousingPlotsRecieved", "OnPlots", self)
    Apollo.RegisterEventHandler("HousingButtonLandscape", "OnLandscape", self)
    Apollo.RegisterEventHandler("Tutorial_RequestUIAnchor", "OnAnchor", self)
    Apollo.RegisterEventHandler("Tutorial_CalloutClosed", "OnCalloutClosed", self)
    -- A UI reload can happen after the panel has already opened.
    if GameLib.GetCurrentWorldId() == SKY_WORLD then HousingLib.RefreshUI() end
end

function Bar:OnShortcut(index)
    if index == 7 then self:OnShortcutLayout() end
end

function Bar:OnShortcutLayout()
    if self.open then self:Refresh() end
end

function Bar:ShowHint()
    local hint = self.hint
    if not hint or not hint.anchor or not self.open then return end
    local target = stockLandscape() or (self.window:IsShown() and self.window:FindChild("Landscape"))
    if not target or hint.shown == target then return end
    if hint.shown then Event_FireGenericEvent("Tutorial_HideCallout", hint.anchor) end
    hint.shown = target
    Event_FireGenericEvent("Tutorial_ShowCallout", hint.anchor, WELCOME, hint.text,
        target, GameLib.CodeEnumTutorialAnchorOrientation.North)
end

function Bar:HideHint()
    local hint = self.hint
    self.hint = nil
    if hint and hint.anchor then Event_FireGenericEvent("Tutorial_HideCallout", hint.anchor) end
end

function Bar:OnCalloutClosed(anchor)
    -- Respect the stock close button and 30-second timeout.
    if self.hint and self.hint.anchor == anchor then self.hint = nil end
end

function Bar:OnClose()
    -- RefreshUI closes and reopens the panel even on first arrival. Keep the
    -- one-shot anchor request. The stock callout is a child of Landscape and
    -- TutorialPrompts ignores a second show for an already visible anchor.
    if self.hint then self.hint.shown = false end
    self.open = false
    self.window:Show(false, true)
end

function Bar:OnLeave()
    self:HideHint()
    self:OnClose()
end

function Bar:OnPanel(property, zone, inside)
    if property ~= SKY_PROPERTY then return self:OnLeave() end
    self.open, self.inside = true, inside == true
    self:Refresh()
end

function Bar:OnPlots()
    -- The residence header fires this event before its plot records do.
    -- Ask the client for the panel state if we missed the entry event.
    if self.open then
        self:Refresh()
    elseif not self.refreshing and ownPlot() then
        self.refreshing = true
        HousingLib.RefreshUI()
        self.refreshing = false
    end
end

function Bar:Refresh()
    local plot = self.open and ownPlot()
    if not plot then
        self:HideHint()
        self.window:Show(false, true)
        return
    end
    -- Landscape works on the outdoor plots only. A disabled ActionBarButton
    -- also stops the native command (greyed icon, no HousingButtonLandscape).
    self.window:FindChild("Landscape"):Enable(not self.inside)
    self.window:Show(not stockLandscape(), true)
    if self.inside or plot:GetPlugItemId() ~= YARD then
        self:HideHint()
    elseif self.hint then
        self:ShowHint()
    elseif not self.welcomed and not GameLib.IsTutorialViewed(WELCOME) then
        self.welcomed = true
        self.hint = {}
        Event_ShowTutorial(WELCOME)
    end
end

function Bar:OnAnchor(anchor, id, text)
    if id == WELCOME and self.hint then
        self.hint.anchor, self.hint.text = anchor, text
        self:ShowHint()
    end
end

function Bar:OnLandscape()
    -- Fired by the native Landscape command (or any other sender) while the
    -- Landscape window opens: retire the welcome callout, then explain costs once.
    if not self.open or self.inside or not ownPlot() then return end
    self:HideHint()
    if not self.costsShown and not GameLib.IsTutorialViewed(COSTS) then
        self.costsShown = true
        Event_ShowTutorial(COSTS)
    end
end

Apollo.RegisterAddon(Bar)
