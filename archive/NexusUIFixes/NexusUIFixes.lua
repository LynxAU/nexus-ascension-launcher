-- NexusUIFixes: small guards around stock (Carbine) addons on the final client. Nothing here
-- replaces a stock addon or copies its code: the guards wrap methods on the running addons.
--
-- AbilityVendor (the ability trainer window, e.g. 54658 M.A.C. in Settler's Reach; ticket #620). Its OnClose calls
-- Event_CancelTraining() while the window is still up. While the client's interaction is the trainer (type 0x2A),
-- that ends the interaction and fires AbilitiesWindowClose, whose handler is OnClose again: the nested call destroys
-- the window and empties tWndRefs, then the outer call reads tWndRefs.wndMain and stops with "attempt to index field
-- 'wndMain' (a nil value)" (AbilityVendor.lua:88) every time the window is closed with its X or Escape. The guard
-- lets the nested call return at once, so the outer call finishes its own save-and-destroy. Walking out of range
-- already worked (the client ends the interaction before the event, so there is no nested call) and still does.

require "Apollo"
require "GameLib"
require "PathMission"
require "PlayerPathLib"
require "Tooltip"
require "Unit"
require "Window"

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

-- #1820. Some friendly Simple units report 1840/0. The damaged-only
-- comparison treats this as injury even though Simple has no health fill.
local function HideEmptyFriendlyBar(plates, plate)
    if not plate or plate.strUnitType ~= "Simple" or plate.bIsTarget
        or plates.bShowHealthMain or not plates.bShowHealthMainDamaged
        or plate.eDisposition ~= Unit.CodeEnumDisposition.Friendly then return end
    local unit = plate.unitOwner
    local health = plate.wnd and plate.wnd.health
    if health and health:IsShown() and unit and unit:IsValid() and unit:GetMaxHealth() == 0
        and (unit:GetHealth() or 0) > 0 and not unit:IsInCombat() then
        health:Show(false)
        plate.bShowHealth = false
    end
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
    -- The visibility timer calls a cached DrawHealth, bypassing the
    -- method used on creation and target changes.
    for _, method in ipairs({"DrawHealth", "UpdateNameplateVisibility"}) do
        local update = plates[method]
        if type(update) == "function" then
            plates[method] = function(self, plate, ...)
                update(self, plate, ...)
                HideEmptyFriendlyBar(self, plate)
            end
        end
    end
    plates.bNexusHealthHook = true
end

-- #1130. Different tracked quests can have identical marker positions even
-- when their objective hexes differ. Keep the real locations and the stock
-- quest order, including quests without a marker on this map.
-- Apollo drops whitespace-only text between adjacent <T> elements.
local pinGap = string.char(194, 160) -- UTF-8 non-breaking space
local pinLabel = '<T Font="CRB_InterfaceMedium" TextColor="UI_TextHoloTitle">#%d' .. pinGap .. '</T>'

-- Match the map's difficulty palette even when a fogged hex supplies no row.
local levelColors = {}
for name, color in pairs({
    Grey="ff9aaea3", Green="ff37ff00", Cyan="ff46ffff", Blue="ff3052fc", White="ffffffff",
    Yellow="ffffd400", Orange="ffff6a00", Red="ffff0000", Magenta="fffb00ff",
}) do
    local key = Unit.CodeEnumLevelDifferentialAttribute[name]
    if key then levelColors[key] = color end
end

-- #1202. Build 16042 puts the quest region on the child map only. Use
-- WorldZone.worldLocation2IdExit where a second source confirms the mouth.
-- One surface hex per exit (140448be0), never the underground search area.
local caveExits = {
    -- Icemaw, WL2 20373 = objective 6170 indicator. Call 2083 at WL2 27238.
    [421] = {parent=17, world=51, zone=24, hex={x=745,y=501}, at={x=2964.4343,y=-815.1353,z=-4964.7778}},
    -- Eastern Embertree and Everstar Passage, default direction entries 137 and 1405.
    [440] = {parent=5, world=51, zone=1585, hex={x=712,y=535}, at={x=1405.374,y=-900.7126,z=-3104.8157}}, -- 23812
    [397] = {parent=27, world=990, zone=1420, hex={x=697,y=531}, at={x=673.2974,y=-940.8182,z=-3334.1101}}, -- 40142
}

-- #1705. QuestDirections 233, 235 and 2098 all lead to WL2 27094
-- outside First Strike Mine (map 432). After the entry objective, Alpha
-- Strike has no static regions. A Call to Arm only marks the lower floor.
local mineEntrance = {parent=17, world=51, zone=322, hex={x=765,y=521}, at={x=3965.9456,y=-1044.3467,z=-3863.0549}}

-- #1818. Objective 12590 already points to the mouth (WL2 49400), but
-- its Queen's Lair zone places it on map 338. Mark the same hex in Webwood
-- on the Ellevar zone map only. The minimap already has the indicator.
local queenEntrance = {parent=7, world=22, zone=404, hex={x=630,y=543}, at={x=-2532.7876,y=-704.2404,z=-2663.9751}}

local exitParents = {[mineEntrance.parent]=true}
for _, exit in pairs(caveExits) do exitParents[exit.parent] = true end

local function RegionMap(r)
    local p = r.tIndicator
    if p and p.x and p.z and r.nWorldId and r.nWorldZoneId then
        return GameLib.GetZoneMap(r.nWorldId, r.nWorldZoneId, p)
    end
end

-- Visit the stock regions even if there is no extra marker to draw.
local function QuestExit(quest, parentId, remember)
    local accepted = exitParents[parentId] and quest:GetState() == 1
    local id = accepted and parentId == mineEntrance.parent and quest:GetId()
    local mine = id == 3939 or id == 4294
    local queen = remember and parentId == queenEntrance.parent and quest:GetState() == 1 and quest:GetId() == 6894
    local exit
    for _, region in pairs(quest:GetMapRegions() or {}) do
        local zone = RegionMap(region)
        if remember then remember(quest, region, zone and zone.id) end
        if queen and region.nWorldId == queenEntrance.world and region.nWorldZoneId == 1773 then
            exit = queenEntrance
        end
        -- Keep Alpha Strike's own entrance marker until it is complete.
        if mine and (region.nWorldId ~= mineEntrance.world or (zone and zone.id == parentId)) then
            mine = false
        end
        local cave = accepted and zone and caveExits[zone.id]
        if not exit and cave and cave.parent == parentId and zone.parentZoneId == parentId and region.nWorldId == cave.world then
            exit = cave
        end
    end
    return mine and mineEntrance or exit
end

local function QuestPins(map)
    local pins, regions, number = {}, {}, 0
    local function remember(quest, region, id)
        local pin = {quest=quest, region=region, n=number}
        regions[#regions+1] = pin
        if id then
            pins[id] = pins[id] or {}
            local group = pins[id]
            pin.x, pin.z = region.tIndicator.x, region.tIndicator.z
            pin.title, pin.level = quest:GetTitle() or "", quest:GetConLevel()
            pin.color = levelColors[quest:GetColoredDifficulty()] or "ffffffff"
            group[#group+1] = pin
        end
    end
    for _, episode in ipairs(map.tEpisodes or {}) do
        for _, quest in ipairs(episode:GetTrackedQuests(0, map.bQuestTrackerByDistance)) do
            if quest:IsActiveQuest() or map.tToggledIcons.bTracked then
                number = number + 1
                local exit = QuestExit(quest, map.idCurrentZone, remember)
                if exit then
                    local hexes = {exit.hex}
                    map.wndZoneMap:AddRegion(map.eObjectTypeQuest, exit.zone, hexes, quest, exit.at,
                        tostring(number), map.tPOITypes[map.eObjectTypeQuestNew].strSprite)
                    -- Include the surface copy in #1130 spacing and redraws.
                    remember(quest, {nWorldZoneId=exit.zone, tIndicator=exit.at, tRegions=hexes}, exit.parent)
                end
            end
        end
    end
    return pins, regions
end

-- Only the indicator passed to AddRegion moves. Keep the real quest, hexes,
-- navigation destination and tracker numbers. Recompute from world coordinates
-- at each zoom so nearby pins can return to their own positions.
local function SpreadPins(map)
    local wnd = map.wndZoneMap
    local pins = map.tNexusPins and map.tNexusPins[map.idCurrentZone]
    if not pins or #pins < 2 or not wnd.AddRegion or not wnd.RemoveRegionByType then return end
    local mode, modes = wnd:GetDisplayMode(), ZoneMapWindow.CodeEnumDisplayMode
    if mode ~= modes.Scaled and mode ~= modes.Panning and mode ~= modes.SuperPanning then return end
    local x, y = math.floor(wnd:GetWidth()/2), math.floor(wnd:GetHeight()/2)
    if x < 44 or y < 42 then return end
    local a, b = wnd:GetWorldLocAtPoint(x,y), wnd:GetWorldLocAtPoint(x+44,y+42)
    if not a or not b then return end
    local width, height = math.abs(b.x-a.x), math.abs(b.z-a.z)
    if width == 0 or height == 0 then return end

    -- Pack rows left to right, sharing a slot for duplicate regions of
    -- the same quest. Centre each run over its actual objective locations.
    local ordered = {}
    for i, pin in ipairs(pins) do ordered[i] = pin end
    table.sort(ordered, function(l,r)
        if l.x ~= r.x then return l.x < r.x end
        if l.z ~= r.z then return l.z < r.z end
        return l.n < r.n
    end)
    local placed, moved = {}, false
    for _, pin in ipairs(ordered) do
        local prev = placed[#placed]
        if prev and pin.n == prev.n and pin.x == prev.x and pin.z == prev.z then
            pin.twin = prev
        else
            pin.left = pin.x
            for _, other in ipairs(placed) do
                if math.abs(pin.z-other.z) < height then
                    pin.left = math.max(pin.left, other.left + width)
                end
            end
            placed[#placed+1] = pin
        end
    end
    -- The reverse pass gives the right-to-left layout. Averaging two
    -- non-overlapping layouts preserves spacing without favouring a side.
    for i = #placed, 1, -1 do
        local pin = placed[i]
        pin.right = pin.x
        for j = i+1, #placed do
            local other = placed[j]
            if math.abs(pin.z-other.z) < height then
                pin.right = math.min(pin.right, other.right - width)
            end
        end
        pin.drawX = (pin.left + pin.right)/2
        if pin.drawX ~= pin.x then moved = true end
    end
    if not moved then return end
    local sprite = map.tPOITypes[map.eObjectTypeQuestNew].strSprite
    wnd:RemoveRegionByType(map.eObjectTypeQuest)
    for _, pin in ipairs(map.tNexusRegions) do
        local r, p = pin.region, pin.region.tIndicator
        if pin.twin then pin.drawX = pin.twin.drawX end
        if pin.drawX and pin.drawX ~= pin.x then
            p = {x=pin.drawX, y=p.y, z=pin.z}
        end
        wnd:AddRegion(map.eObjectTypeQuest, r.nWorldZoneId, r.tRegions, pin.quest, p, tostring(pin.n), sprite)
    end
end

local function UpdatePins(map)
    if not map.wndZoneMap then
        map.tNexusPins, map.tNexusRegions = nil, nil
        return
    end
    map.tNexusPins, map.tNexusRegions = QuestPins(map)
    SpreadPins(map)
end

-- Convert the half-width and half-height of sprMap_QuestMarker (42 x 40)
-- to world distances at the current zoom. Sample towards the map centre.
local function StackedQuests(map, x, y)
    local pins = map.tNexusPins and map.tNexusPins[map.idCurrentZone]
    if not pins or #pins < 2 then return end
    local wnd = map.wndZoneMap
    local mode, modes = wnd:GetDisplayMode(), ZoneMapWindow.CodeEnumDisplayMode
    if mode ~= modes.Scaled and mode ~= modes.Panning and mode ~= modes.SuperPanning then return end
    local at = wnd:WindowPointToClientPoint(x, y)
    local p = wnd:GetWorldLocAtPoint(at.x, at.y)
    local corner = wnd:GetWorldLocAtPoint(at.x + (at.x < wnd:GetWidth()/2 and 21 or -21),
                                         at.y + (at.y < wnd:GetHeight()/2 and 20 or -20))
    if not p or not corner then return end
    local dx, dz = math.abs(p.x-corner.x), math.abs(p.z-corner.z)
    if dx == 0 or dz == 0 then return end
    local nearest, best
    for _, pin in ipairs(pins) do
        local u, v = math.abs((pin.drawX or pin.x)-p.x)/dx, math.abs(pin.z-p.z)/dz
        local d = u*u + v*v
        if u <= 1 and v <= 1 and (not best or d < best) then nearest, best = pin, d end
    end
    if not nearest then
        -- Also keep the shared tooltip in the small gap between two labels.
        for _, pin in ipairs(pins) do
            if pin.drawX and pin.drawX ~= pin.x and math.abs(pin.x-p.x) <= dx and math.abs(pin.z-p.z) <= dz then
                nearest = pin
                break
            end
        end
    end
    if not nearest then return end
    local rows, seen = {}, {}
    for _, pin in ipairs(pins) do
        if not seen[pin.n] and math.abs(pin.x-nearest.x) < 2*dx and math.abs(pin.z-nearest.z) < 2*dz then
            seen[pin.n] = true
            rows[#rows+1] = pin
        end
    end
    if #rows > 1 then return rows end
end

-- A hex can already name some of the quests. Reuse their formatted rows
-- (including difficulty), inserting the whole group at the first such row.
-- With no matching native rows, put the numbered list above the map details.
local function PinTooltip(group, details)
    local rows, labels, index = {}, {}, {}
    for i, pin in ipairs(group) do
        local title = pin.title:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")
        labels[i] = pinLabel:format(pin.n)
        local level = pin.level and (' <T Font="CRB_InterfaceMedium" TextColor="%s">(%d)</T>'):format(pin.color, pin.level) or ""
        rows[i] = '<P>' .. labels[i] .. '<T Font="CRB_InterfaceMedium" TextColor="ffffffff">' .. title .. level .. '</T></P>'
        index[title] = i
    end
    local first
    details = details:gsub("()(<P>.-</P>)", function(pos, row)
        -- ZoneMap formats a quest as a bullet, title and a coloured (level).
        local title = row:match(">([^<>]+) <T [^>]*>%(")
        local i = index[title]
        if not i or not row:find("^<P>%-") then return row end
        first = first or pos
        rows[i] = row:gsub("^<P>%-%s*", "<P>" .. labels[i])
        return ""
    end)
    local at = first or 1
    return details:sub(1, at-1) .. table.concat(rows) .. details:sub(at)
end

function NexusUIFixes:HookQuestPins()
    local map = Apollo.GetAddon("ZoneMap")
    if not map or map.bNexusPinHook or type(map.AddQuestIndicators) ~= "function"
        or type(map.OnGenerateTooltip) ~= "function" then return end
    local rebuild, tooltip = map.AddQuestIndicators, map.OnGenerateTooltip
    map.AddQuestIndicators = function(self, ...)
        rebuild(self, ...)
        UpdatePins(self)
    end
    -- The map may have drawn its indicators before CharacterCreated.
    if map.wndZoneMap and map.tEpisodes then UpdatePins(map) end
    local zoom = map.OnZoomChange
    if type(zoom) == "function" then
        map.OnZoomChange = function(self, ...)
            if self.wndZoneMap and self.tEpisodes then self:AddQuestIndicators() end
            return zoom(self, ...)
        end
    end
    map.OnGenerateTooltip = function(self, handler, control, kind, x, y)
        if control ~= self.wndZoneMap or kind ~= Tooltip.TooltipGenerateType_Default then
            return tooltip(self, handler, control, kind, x, y)
        end
        local group = StackedQuests(self, x, y)
        if not group then
            if self.bNexusShowingPins then
                self.bNexusShowingPins = nil
                control:SetTooltip("")
            end
            return tooltip(self, handler, control, kind, x, y)
        end
        -- Build 16042 uses the control only to write the tooltip. Keep the
        -- stock highlights and details, even when GetRegionsAt returns nil
        -- over unexplored terrain and the stock handler writes nothing.
        local details, style = "", Window.TPT_OnCursor
        tooltip(self, handler, {
            SetTooltipType = function(_, t) style = t end,
            SetTooltip = function(_, s) details = s or "" end,
        }, kind, x, y)
        control:SetTooltipType(style)
        control:SetTooltip(PinTooltip(group, details))
        self.bNexusShowingPins = true
    end
    map.bNexusPinHook = true
end

-- Native AddQuestIndicator (1406c1640) rejects objectives across the
-- WorldZone flags 0x08 boundary. The stock refresh clears QuestObjective
-- objects on every rebuild, including subzone changes and untracking.
local function AddMiniMapExits(map)
    local wnd, toggles = map.wndMiniMap, map.tToggledIcons
    if not wnd or not toggles then return end
    local current = GameLib.GetCurrentZoneMap()
    if not current or not exitParents[current.id] then return end
    for _, episode in pairs(map.tEpisodeList or {}) do
        for _, quest in pairs(episode:GetTrackedQuests(0, map.bQuestTrackerByDistance)) do
            local active = quest:IsActiveQuest()
            if active or toggles[1] then -- QuestNPC, same condition as MiniMap.lua
                local exit = QuestExit(quest, current.id)
                if exit then
                    local white = CColor.new(1, 1, 1, 1)
                    local style = {crObject=white, crEdge=white,
                        strIcon=active and "ActiveQuestIcon" or "sprMM_QuestTracked",
                        strIconEdge=active and "sprMM_QuestArrowActivate" or "sprMM_SolidPathArrow"}
                    -- Category 2 is TrackedQuest. Stock ShowObjectsByType
                    -- can reveal it later without a quest refresh.
                    wnd:AddObject(GameLib.CodeEnumMapOverlayType.QuestObjective, exit.at, quest:GetTitle(),
                        style, {bAboveOverlay=true}, not toggles[2], quest)
                end
            end
        end
    end
end

function NexusUIFixes:HookMiniMapExits()
    local map = Apollo.GetAddon("MiniMap")
    if not map or map.bNexusExitHook or type(map.OnQuestStateChanged) ~= "function" then return end
    local refresh = map.OnQuestStateChanged
    map.OnQuestStateChanged = function(self, ...)
        refresh(self, ...)
        AddMiniMapExits(self)
    end
    map.bNexusExitHook = true
    if map.tEpisodeList then AddMiniMapExits(map) end
end

-- #1794. Area and Vista nodes already have an orange range meter on the
-- tracker. The stock rapid timer paints zero before reading the ratio, and
-- the separate signal window counts every possible state as lit.
local function IsExplorerNode(pm)
    if not pm then return false end
    local kind = pm:GetType()
    return kind == PathMission.PathMissionType_Explorer_Area
        or kind == PathMission.PathMissionType_Explorer_Vista
end

local function IsHintTarget(pm)
    local hint = GameLib.GetInteractHintArrowObject()
    return hint and hint.objTarget == pm
end

local function PaintNode(check)
    local pm = check.pmMission
    local bg = check.wndListItemMeterBG
    if not bg:IsValid() then return false end
    local node = not pm:IsComplete() and pm:GetExplorerNodeInfo()
    -- fRatio is already normalized to the placement threshold and may exceed 1.
    local fill = math.max(0, math.min(1, node and node.fRatio or 0))
    local visible = node and (fill > 0 or IsHintTarget(pm)) or false
    bg:Show(visible)
    check.wndListItemMeter:SetProgress(fill)
    check.wndListItemMeter:EnableGlow(fill > 0)
    check.wndListItemCompleteBtn:Show(node and node.bCanPlace or false)
    local changed = check.bNexusVisible ~= visible
    check.bNexusVisible = visible
    return changed
end

function NexusUIFixes:HookExplorerTracker()
    local tracker = Apollo.GetAddon("PathTracker")
    if not tracker or tracker.bNexusNodeHook then return end
    local priority, update = tracker.HelperMissionHasPriority, tracker.OnRapidDistanceCheckTimer
    local open, hint = tracker.OnListItemSubscreenBtn, tracker.OnListItemHintArrow
    if not (priority and update and open and hint and tracker.BuildMission) then return end

    -- A selected mission needs an active row even outside signal range.
    -- Use the client's selection so changing targets also clears the override.
    tracker.HelperMissionHasPriority = function(self, pm)
        if IsExplorerNode(pm) and IsHintTarget(pm) and not pm:IsComplete() and pm:GetExplorerNodeInfo() then
            return true
        end
        return priority(self, pm)
    end
    tracker.OnRapidDistanceCheckTimer = function(self, ...)
        update(self, ...)
        local resize = false
        for _, check in pairs(self.tRapidDistanceChecks) do
            if IsExplorerNode(check.pmMission) and PaintNode(check) then resize = true end
        end
        if resize then self.timerResizeDelay:Start() end
    end

    local function wrapClick(original)
        return function(self, button, control, ...)
            local pm = button and button == control and button:GetData()
            if not IsExplorerNode(pm) then return original(self, button, control, ...) end
            if pm:IsComplete() then return end
            local node = pm:GetExplorerNodeInfo()
            if button:GetName() == "ListItemCompleteBtn" then
                if not node or not node.bCanPlace then return end
                -- Preserve the stock Area notification. Its strict > 1 misses
                -- the exact edge where the client already permits placement.
                if node.fRatio > 1 then return hint(self, button, control, ...) end
                PlayerPathLib.PathAction()
                return
            end
            -- The normal row click clears the new-mission indicator. Inside
            -- the target it also places a beacon, so only navigate there.
            if original == hint and (not node or node.fRatio <= 1) then
                hint(self, button, control, ...)
            else
                pm:ShowHintArrow()
                GameLib.SetInteractHintArrowObject(pm)
            end
            if not node then return end
            self.bMinimizedActive = false
            self:BuildMission(pm)
            local check = self.tRapidDistanceChecks[pm:GetId()]
            if check then PaintNode(check) end
            self.timerResizeDelay:Start()
        end
    end
    tracker.OnListItemSubscreenBtn = wrapClick(open)
    tracker.OnListItemHintArrow = wrapClick(hint)
    tracker.bNexusNodeHook = true
end

-- #1909. Starting a hunt consumes the giver's ExplorerInterest interaction.
-- Reopen only the stock clue reader, without firing a second start event.
function NexusUIFixes:OnHuntGiverClick(unit)
    if not unit or not unit:IsValid() then return end
    local kind = unit:GetType()
    if kind ~= "Simple" and kind ~= "NonPlayer" then return end
    local player = GameLib.GetPlayerUnit()
    if not player or player:GetPlayerPathType() ~= PlayerPathLib.PlayerPathType_Explorer or player:IsDead() then return end
    local a, b = player:GetPosition(), unit:GetPosition()
    if not a or not b or (a.x-b.x)^2 + (a.y-b.y)^2 + (a.z-b.z)^2 > 100 then return end

    -- PathExplorerMissions.lua registers with Apollo as PathExplorerContent.
    local explorer = Apollo.GetAddon("PathExplorerContent")
    local notice = explorer and explorer.wndExplorerHuntNotice
    if not notice or not notice:IsValid() or notice:IsShown() or not explorer.DisplayExplorerHuntNotice then return end
    -- Unit has no Creature2 ID accessor. Compare localized names within this
    -- episode and the same 10 m interaction radius the server uses for starts.
    local name = unit:GetName()
    local episode = PlayerPathLib.GetCurrentEpisode()
    if not name or name == "" or not episode then return end
    for _, pm in ipairs(episode:GetMissions() or {}) do
        if pm:GetType() == PathMission.PathMissionType_Explorer_ScavengerHunt and pm:IsStarted()
            and not pm:IsComplete() and pm:GetNumCompleted() < pm:GetNumNeeded() then
            local giver = pm:GetExplorerHuntStartCreature()
            if giver and giver > 0 and Creature_GetName(giver) == name then
                explorer:DisplayExplorerHuntNotice(pm)
                -- The last clue left this button labelled Close.
                local button = notice:FindChild("HuntNextBtn")
                if button then button:SetText(Apollo.GetString("ExplorerMissions_NextClue")) end
                return
            end
        end
    end
end

function NexusUIFixes:HookFrames()
    self:HookPlayerRing()
    self:HookNameplates()
    self:HookQuestPins()
    self:HookMiniMapExits()
    self:HookExplorerTracker()
end

-- #1131. The stock log builds rows from the episode list on QuestStateChanged.
-- A later EpisodeStateChanged only removes rows, and reopening the initialized
-- log reuses its tree. Recheck new accepts once after the event burst.
function NexusUIFixes:OnQuestStateChanged(quest, state)
    if state ~= 1 or (type(quest) ~= "userdata" and type(quest) ~= "table") or not quest.GetId then return end
    local log = Apollo.GetAddon("QuestLog")
    if not log or not log.wndMain or not log.wndMain:IsValid() then return end
    if not self.pendingLog then
        self.pendingLog = {}
        self.logTimer = ApolloTimer.Create(0.1, false, "CheckQuestRows", self)
    end
    self.pendingLog[quest:GetId()] = quest
end

function NexusUIFixes:ClearQuestRows()
    if self.logTimer then self.logTimer:Stop() end
    self.pendingLog, self.logTimer = nil, nil
end

function NexusUIFixes:CheckQuestRows()
    local pending = self.pendingLog
    self.pendingLog, self.logTimer = nil, nil
    local log = Apollo.GetAddon("QuestLog")
    if not pending or not log or not log.wndMain or not log.wndMain:IsValid()
        or not log.tTreeQuestsById or not log.arLeftTreeMap or not log.CheckLeftSideFilters
        or not log.OnTopLevelBtnCheck then return end

    for id, quest in pairs(pending) do
        local row = log.tTreeQuestsById[id]
        if (not row or not row:IsValid()) and quest:IsInLog() and log:CheckLeftSideFilters(quest) then
            local episode, category = quest:GetEpisode(), quest:GetCategory()
            if episode and category then
                local key = episode:IsWorldStory() and "CWorldStory" or "C"..category:GetId()
                local top = log.arLeftTreeMap[key]
                if (not top or not top:IsValid()) and log.RedrawLeftTree and log.ResizeTree then
                    log:RedrawLeftTree()
                    log:ResizeTree()
                    top = log.arLeftTreeMap[key]
                end
                local button = top and top:IsValid() and top:FindChild("TopLevelBtn")
                if button and button:IsChecked() then
                    log:OnTopLevelBtnCheck(button, button)
                end
            end
        end
    end
end

-- Apply the ability trainer guard when its addon is available.
function NexusUIFixes:Apply()
    self.bAbilityVendor = NexusUIFixes.GuardReentry(Apollo.GetAddon("AbilityVendor"), "OnClose")
    return self.bAbilityVendor
end

function NexusUIFixes:OnLoad()
    self:HookFrames()
    Apollo.RegisterEventHandler("CharacterCreated", "HookFrames", self)
    Apollo.RegisterEventHandler("GameClickUnit", "OnHuntGiverClick", self)

    Apollo.RegisterEventHandler("QuestStateChanged", "OnQuestStateChanged", self)
    Apollo.RegisterEventHandler("ChangeWorld", "ClearQuestRows", self)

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
