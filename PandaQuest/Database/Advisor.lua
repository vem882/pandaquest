-- Database/Advisor.lua: "where to find what" hints read from the hub's shared suggestions export.
--
-- The companion writes Database/Overrides/Advisor.lua into the PandaQuestDB database (loaded before
-- this addon) exactly as
--
--     ns.PQ_ADVISOR = { version = 1, items = { [itemID] = { ... } }, quests = { [questID] = { ... } } }
--
-- A suggestion is { kind = "npc"|"object"|"zone", id = int|nil, zone = string, x = number|nil,
-- y = number|nil, score = number, n = int }, strongest first. This module is the only reader in the
-- addon: it copies what it returns, never holds a reference into the export, makes no remote call and
-- writes nothing. When the export is absent every accessor returns nil and tooltips stay as they were.
local _, ns = ...

local type, floor, format = type, math.floor, string.format

local Advisor = {}
ns.Advisor = Advisor

local MAX_SUGGESTIONS = 5

local function tr(key)
    local L = ns.L
    return (L and L[key]) or key
end

local function topFor(tableName, id)
    local data = ns.PQ_ADVISOR
    if type(data) ~= "table" or type(id) ~= "number" then return nil end
    local bucket = data[tableName]
    if type(bucket) ~= "table" then return nil end
    local list = bucket[id]
    if type(list) ~= "table" or #list == 0 then return nil end
    return list
end

local function copyTop(list)
    local out = {}
    local limit = #list < MAX_SUGGESTIONS and #list or MAX_SUGGESTIONS
    for i = 1, limit do
        local s = list[i]
        if type(s) == "table" then
            out[#out + 1] = {
                kind = s.kind, id = s.id, zone = s.zone, x = s.x, y = s.y,
                score = s.score, n = s.n,
            }
        end
    end
    if #out == 0 then return nil end
    return out
end

--- Advisor.GetItemSources(itemID) -> { suggestion, ... }|nil. A fresh copy, strongest first.
function Advisor.GetItemSources(itemID)
    local list = topFor("items", itemID)
    return list and copyTop(list) or nil
end

--- Advisor.GetQuestTargets(questID) -> { suggestion, ... }|nil. A fresh copy, strongest first.
function Advisor.GetQuestTargets(questID)
    local list = topFor("quests", questID)
    return list and copyTop(list) or nil
end

--- Advisor.Format(suggestion) -> "Dread Wastes · 52,43 (12 reports)"|nil. Zone alone, or coordinates
-- alone, are enough for a line; a suggestion with neither has nothing honest to say.
function Advisor.Format(suggestion)
    if type(suggestion) ~= "table" then return nil end
    local zone = type(suggestion.zone) == "string" and suggestion.zone ~= "" and suggestion.zone or nil
    local x, y = suggestion.x, suggestion.y
    local hasCoords = type(x) == "number" and type(y) == "number"
    local text
    if zone and hasCoords then
        text = format(tr("%s · %d,%d"), zone, floor(x + 0.5), floor(y + 0.5))
    elseif zone then
        text = zone
    elseif hasCoords then
        text = format("%d,%d", floor(x + 0.5), floor(y + 0.5))
    else
        return nil
    end
    local n = suggestion.n
    if type(n) == "number" and n > 0 then
        text = text .. format(tr(" (%d reports)"), floor(n))
    end
    return text
end
