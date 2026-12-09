-- Map/ProfessionStations.lua: curated profession stations and weapon masters as custom map pins.
-- Every name and coordinate is read from ns.DB; no database row is ever written.
local _, ns = ...
local L = ns.L
local M = ns.PQ:GetModule("ProfessionStations"); ns.ProfessionStations = M

local format, concat, ipairs, pairs = string.format, table.concat, ipairs, pairs
local DEFAULT_MAX = 120

local TYPES = {
    bank = L["Bank"], forge = L["Forge"], anvil = L["Anvil"], alchemy = L["Alchemy lab"],
    cooking = L["Cooking fire"], fleece = L["Fleece"], loom = L["Loom"],
    medicine = L["Medicine man"], barber = L["Barber"], stable = L["Stable master"],
    pond = L["Fishing hole"], mill = L["Mill"],
}
local SKILLS = {
    swords = L["Swords"], axes = L["Axes"], maces = L["Maces"], daggers = L["Daggers"],
    bows = L["Bows"], guns = L["Guns"], crossbows = L["Crossbows"], staves = L["Staves"],
    fists = L["Fists"], polearms = L["Polearms"], thrown = L["Thrown"],
}
-- Curated IDs: stations are the fixed places a profession needs, weapon masters the NPCs that
-- teach a weapon skill. IDs the active game does not have are skipped without a word.
local STATIONS = {
    [1204] = "bank", [1294] = "forge", [331] = "anvil", [1667] = "alchemy",
    [1365] = "cooking", [1388] = "cooking", [4166] = "fleece", [4167] = "loom",
    [1627] = "medicine", [1289] = "barber", [1047] = "stable", [1694] = "pond",
    [1668] = "mill", [1373] = "forge", [1386] = "anvil", [1366] = "alchemy",
}
-- Station types that only help a character who actually has that profession.
local STATION_SKILL = {
    alchemy = "Alchemy", cooking = "Cooking", fleece = "Tailoring", loom = "Tailoring",
    pond = "Fishing", medicine = "First Aid", mill = "Mining",
}
local WEAPON_MASTERS = {
    [1387] = { "swords", "axes" }, [1434] = { "maces", "fists" },
    [1624] = { "daggers", "thrown" }, [1875] = { "bows", "crossbows" },
    [1876] = { "guns" }, [1877] = { "staves", "polearms" },
    [4215] = { "swords" }, [4216] = { "axes" }, [4217] = { "maces" },
    [4218] = { "daggers" }, [4219] = { "staves" }, [4220] = { "fists" },
}

local pinKeys, handle, building = {}, nil, false

local function settings()
    local p = ns.PQ and ns.PQ.db and ns.PQ.db.profile
    if type(p) ~= "table" then return {} end
    if type(p.professionStations) ~= "table" then p.professionStations = {} end
    return p.professionStations
end

local function maxPins()
    local n = tonumber(settings().maxPins) or DEFAULT_MAX
    if n < 1 then return 1 end
    if n > 120 then return 120 end
    return n
end

local function clearPins()
    local Targets = ns.Targets
    for i = 1, #pinKeys do
        if Targets and Targets.RemoveCustom then Targets.RemoveCustom(pinKeys[i]) end
    end
    pinKeys = {}
end

local function firstSpawn(spawns)
    if type(spawns) ~= "table" then return nil end
    for areaID, points in pairs(spawns) do
        if type(points) == "table" then
            for _, point in ipairs(points) do
                if type(point) == "table" and type(point[1]) == "number" and type(point[2]) == "number" then
                    local uiMapID = ns.Zones and ns.Zones.GetUiMapIdByAreaId
                        and ns.Zones.GetUiMapIdByAreaId(areaID) or nil
                    if uiMapID then return uiMapID, point[1], point[2] end
                end
            end
        end
    end
    return nil
end

local function factionAllows(id)
    local friendly = ns.DB and ns.DB.GetNpcField and ns.DB.GetNpcField(id, "friendlyToFaction")
    if friendly ~= "A" and friendly ~= "H" then return true end
    local faction = ns.Player and ns.Player.GetFaction and ns.Player.GetFaction() or "Neutral"
    if faction == "Neutral" then return true end
    return (friendly == "A" and faction == "Alliance") or (friendly == "H" and faction == "Horde")
end

local function professionAllows(kind)
    local skill = STATION_SKILL[kind]
    if not skill then return true end
    local Prof = ns.Professions
    if not (Prof and Prof.OnlyMyProfessions and Prof.OnlyMyProfessions()) then return true end
    return Prof.GetSkillRank and Prof.GetSkillRank(skill) and true or false
end

local function addPin(id, label)
    if #pinKeys >= maxPins() then return end
    if ns.Compat.InCombatLockdown and ns.Compat.InCombatLockdown() then return end
    local DB, Targets = ns.DB, ns.Targets
    if not (DB and Targets and Targets.AddCustom) then return end
    if not factionAllows(id) then return end
    local name = DB.GetNpcName and DB.GetNpcName(id) or nil
    if not name then return end
    local uiMapID, x, y = firstSpawn(DB.GetNpcField and DB.GetNpcField(id, "spawns"))
    if not uiMapID then return end
    local target = Targets.AddCustom(uiMapID, x, y, format("%s: %s", name, label))
    if target and target.key then pinKeys[#pinKeys + 1] = target.key end
end

local function skillLabel(skills)
    local names = {}
    for i, token in ipairs(skills) do names[i] = SKILLS[token] or token end
    return concat(names, ", ")
end

--- ProfessionStations.Refresh(): rebuilds the pins from the curated tables and the database.
function M.Refresh()
    if building then return end
    clearPins()
    if not ns.IsModuleWanted("ProfessionStations") then return end
    local showStations = settings().showStations ~= false
    local showWeapons = settings().showWeaponMasters ~= false
    if not showStations and not showWeapons then return end
    building = true
    local count = 0
    if handle and ns.Thread then ns.Thread.Cancel(handle) end
    handle = ns.Thread.Run(function()
        if showStations then
            for id, kind in pairs(STATIONS) do
                if #pinKeys >= maxPins() then break end
                if professionAllows(kind) then
                    addPin(id, format("%s: %s", L["Profession station"], TYPES[kind] or kind))
                end
                count = count + 1
                if count % 16 == 0 then ns.Thread.Yield() end
            end
        end
        if showWeapons then
            for id, skills in pairs(WEAPON_MASTERS) do
                if #pinKeys >= maxPins() then break end
                addPin(id, format(L["Teaches: %s"], skillLabel(skills)))
                count = count + 1
                if count % 16 == 0 then ns.Thread.Yield() end
            end
        end
    end, { name = "ProfessionStations:pins", pauseInCombat = true,
        onDone = function() building = false; handle = nil end })
end

function M.GetPinCount()
    return #pinKeys
end

function M.BuildOptions()
    local function toggle(order, key, name, desc)
        return { type = "toggle", order = order, width = "full", name = name, desc = desc,
            get = function() return settings()[key] ~= false end,
            set = function(_, value) settings()[key] = value and true or false; M.Refresh() end }
    end
    return { type = "group", order = 12.2, name = L["Profession stations"], args = {
        info = { type = "description", order = 0, fontSize = "medium",
            name = L["Show banks, forges and other profession stations, and the skills weapon masters teach, as map pins."] },
        stations = toggle(1, "showStations", L["Show profession stations"]),
        weapons = toggle(2, "showWeaponMasters", L["Show weapon masters"]),
        maxPins = { type = "range", order = 3, name = L["Maximum map pins"],
            min = 20, max = 120, step = 10, get = function() return maxPins() end,
            set = function(_, value) settings().maxPins = value; M.Refresh() end },
    } }
end

function M.OnInitialize()
    if ns.Options and ns.Options.AddSection then ns.Options.AddSection("stations", M.BuildOptions) end
end

function M.OnEnable()
    M:RegisterMessage("PQ_DB_READY", M.Refresh)
    M.Refresh()
end

function M.OnDataReady()
    M.Refresh()
end

function M.OnProfileChanged()
    M.Refresh()
end

function M.OnDisable()
    if handle and ns.Thread then ns.Thread.Cancel(handle) end
    handle, building = nil, false
    clearPins()
end
