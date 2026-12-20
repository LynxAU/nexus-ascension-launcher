-- The final Housing addon listens for HousingButton* events. Its older
-- Datachron menu waits for a loader event and sends different button names.
-- Use the stock windows for plot selection, preview, confirmation and payment.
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
local actions = {
    Landscape = "HousingButtonLandscape",
    Remodel = "HousingButtonRemodel",
    Crate = "HousingButtonCrate",
    Vendor = "HousingButtonVendor",
    List = "HousingButtonList",
}

local function ownPlot()
    if GameLib.GetCurrentWorldId() ~= SKY_WORLD or not HousingLib.IsHousingWorld()
        or not HousingLib.IsOnMyResidence() then return end
    local home = HousingLib.GetResidence()
    if not home or home:IsWarplotResidence() or (home:GetPlotCount() or 0) < 1 then return end
    return HousingLib.GetPlot(1) -- Lua indexes the central house plot first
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
    Apollo.RegisterEventHandler("HousingPlotsRecieved", "OnPlots", self)
    Apollo.RegisterEventHandler("HousingEditModeChanged", "OnEdit", self)
    Apollo.RegisterEventHandler("Tutorial_RequestUIAnchor", "OnAnchor", self)
    Apollo.RegisterEventHandler("Tutorial_CalloutClosed", "OnCalloutClosed", self)
    -- A UI reload can happen after the panel has already opened.
    if GameLib.GetCurrentWorldId() == SKY_WORLD then HousingLib.RefreshUI() end
end

function Bar:ShowHint()
    local hint = self.hint
    if hint and hint.anchor and not hint.shown and self.open and self.window:IsShown() then
        hint.shown = true
        Event_FireGenericEvent("Tutorial_ShowCallout", hint.anchor, WELCOME, hint.text,
            self.window:FindChild("Landscape"), GameLib.CodeEnumTutorialAnchorOrientation.North)
    end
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

function Bar:OnEdit()
    if self.open and self.window:IsShown() then
        self.window:FindChild("Edit"):SetCheck(HousingLib.IsInEditMode())
    end
end

function Bar:Refresh()
    local plot = self.open and ownPlot()
    if not plot then
        self:HideHint()
        self.window:Show(false, true)
        return
    end
    local landscape = self.window:FindChild("Landscape")
    landscape:Enable(not self.inside)
    landscape:FindChild("Icon"):SetBGColor(self.inside and "887d858f" or "ff4bffac")
    self.window:Show(true, true)
    self:OnEdit()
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

function Bar:OnButton(handler, control)
    if handler ~= control or not self.open or not ownPlot() then return end
    local name = control:GetName()
    if name == "Edit" then
        local checked = control:IsChecked()
        if checked ~= HousingLib.IsInEditMode() then
            HousingLib.SetEditMode(checked)
            if not checked then Event_FireGenericEvent("HousingExitEditMode") end
        end
        return
    end
    local event = actions[name]
    if not event or (name == "Landscape" and self.inside) then return end
    if name == "Landscape" then self:HideHint() end
    Event_FireGenericEvent(event)
    if name == "Landscape" and not self.costsShown and not GameLib.IsTutorialViewed(COSTS) then
        self.costsShown = true
        Event_ShowTutorial(COSTS)
    end
end

Apollo.RegisterAddon(Bar)
