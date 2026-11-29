-- AutoEnter: skips the character-select click after login.
--
-- The login screen itself is engine-native and addon-invisible; the launcher's one-time game login signs the client
-- in there. This addon takes over from there: when the character list arrives it fires the same "SelectCharacter"
-- event the Character screen's Enter button uses, dropping you straight into the world.
--
--   /autoenter <name>   pin a specific character (exact name, e.g. "Voreth Axebringer")
--   /autoenter          unpin — picks most-recently-played

require "Apollo"
require "PreGameLib"

local AutoEnter = {}

function AutoEnter:new(o)
    local o = o or {}
    setmetatable(o, self)
    self.__index = self
    return o
end

function AutoEnter:Init()
    Apollo.RegisterAddon(self)
end

function AutoEnter:OnLoad()
    self.bEntered = false
    self.strCharacterName = nil

    Apollo.RegisterEventHandler("CharacterList", "OnCharacterList", self)
    Apollo.RegisterSlashCommand("autoenter", "OnSlashCommand", self)

    -- If world entry fails (server rejects the select, queue hiccup), re-arm so the next
    -- CharacterList can try again instead of leaving the addon one-shot dead.
    self.timerRearm = ApolloTimer.Create(15, false, "OnRearm", self)
end

function AutoEnter:OnSave(_, tLevel)
    if tLevel ~= GameLib.CodeEnumAddonSaveLevel.Character then return end
    return { strCharacterName = self.strCharacterName }
end

function AutoEnter:OnRestore(_, tData)
    if tData and type(tData.strCharacterName) == "string" then
        self.strCharacterName = tData.strCharacterName ~= "" and tData.strCharacterName or nil
    end
end

-- Packet→Lua field names differ from the wire model; try the known variants.
local function Field(entry, ...)
    for i = 1, select("#", ...) do
        local value = entry[(select(i, ...))]
        if value ~= nil then return value end
    end
end

function AutoEnter:OnCharacterList(nMaxNumCharacters, arCharacters, arCharacterInWorld, eFactionRestriction)
    if self.bEntered or not arCharacters or #arCharacters == 0 then return end

    local target = nil

    -- 1. a character already in-world (reconnect recovery)
    if type(arCharacterInWorld) == "table" and #arCharacterInWorld > 0 then
        for i = 1, #arCharacters do
            local id = Field(arCharacters[i], "Id", "id", "nId")
            for j = 1, #arCharacterInWorld do
                if arCharacterInWorld[j] == id then target = arCharacters[i] end
            end
        end
    end

    -- 2. the pinned character
    if target == nil and self.strCharacterName then
        for i = 1, #arCharacters do
            if Field(arCharacters[i], "strName", "Name", "sName") == self.strCharacterName then
                target = arCharacters[i]
            end
        end
    end

    -- 3. most recently played, else last in the list
    if target == nil then
        local best = math.huge
        for i = 1, #arCharacters do
            local days = Field(arCharacters[i], "LastLoggedOutDays", "fLastLoggedOutDays")
            if days ~= nil and days < best then
                best = days
                target = arCharacters[i]
            end
        end
    end
    if target == nil then target = arCharacters[#arCharacters] end

    local id = Field(target, "Id", "id", "nId")
    if id ~= nil then
        self.bEntered = true
        self.timerRearm:Start()
        Print("AutoEnter: entering as " .. tostring(Field(target, "strName", "Name", "sName")))
        PreGameLib.Event_FireGenericEvent("SelectCharacter", id)
    end
end

function AutoEnter:OnSlashCommand(_, args)
    local name = args and args:match("^%s*(.-)%s*$") or ""
    if name == "" then
        self.strCharacterName = nil
        Print("AutoEnter: unpinned — will enter with most-recently-played character")
    else
        self.strCharacterName = name
        Print("AutoEnter: pinned to '" .. name .. "'")
    end
end

function AutoEnter:OnRearm()
    self.bEntered = false
end

AutoEnter:Init()
