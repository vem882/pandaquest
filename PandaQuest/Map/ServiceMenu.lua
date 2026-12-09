-- Map/ServiceMenu.lua: a right-click service directory built from the NPC/object database.
-- A small table of known service IDs is filled in by the database flags and names; anything the
-- database does not know simply produces no entry.
local _, ns = ...
local L = ns.L
local M = ns.PQ:GetModule("ServiceMenu"); ns.ServiceMenu = M

local Util = ns.Util
local format, lower, find, insert = string.format, string.lower, string.find, table.insert
local HasFlag = ns.Schema.HasFlag
local F = ns.Schema.npcFlags

local ORDER = { "flightMaster", "innkeeper", "classTrainer", "professionTrainer",
    "weaponTrainer", "petFoodVendor", "mailbox", "meetingStone" }
local LABEL = {
    flightMaster = L["Flight master"], innkeeper = L["Innkeeper"], classTrainer = L["Class trainer"],
    professionTrainer = L["Profession trainer"], weaponTrainer = L["Weapon trainer"],
    petFoodVendor = L["Pet food vendor"], mailbox = L["Mailbox"], meetingStone = L["Meeting stone"],
}
-- Curated IDs (general game knowledge, not copied from another addon); names and coordinates
-- always come from ns.DB, so an ID absent from this game's database is ignored.
local KNOWN = {
    [1621] = "flightMaster", [3837] = "flightMaster", [4542] = "flightMaster",
    [1218] = "innkeeper", [512] = "classTrainer", [1387] = "weaponTrainer",
}
local MAX_ENTRIES, DEFAULT_RESULTS = 1200, 10

local byID, byZone, entries = {}, {}, {}
local building, scanHandle = false, nil
local lastTooltip, lastSpec = nil, nil
local window, windowButtons, windowText = nil, {}, nil

local function settings()
    local p = ns.PQ and ns.PQ.db and ns.PQ.db.profile
    if type(p) ~= "table" then return {} end
    if type(p.serviceMenu) ~= "table" then p.serviceMenu = {} end
    if type(p.serviceMenu.categories) ~= "table" then p.serviceMenu.categories = {} end
    return p.serviceMenu
end

local function maxResults()
    local n = tonumber(settings().maxResults) or DEFAULT_RESULTS
    if n < 1 then return 1 end
    if n > 40 then return 40 end
    return n
end

local function enabled(kind)
    return settings().categories[kind] ~= false
end

local function firstPoint(spawns)
    if type(spawns) ~= "table" then return nil end
    for areaID, points in pairs(spawns) do
        if type(points) == "table" then
            local point = points[1]
            if type(point) == "table" and type(point[1]) == "number" and type(point[2]) == "number" then
                local uiMapID = ns.Zones and ns.Zones.GetUiMapIdByAreaId and ns.Zones.GetUiMapIdByAreaId(areaID)
                if uiMapID then return uiMapID, point[1], point[2], areaID end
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

local function addEntry(id, kind, name, spawns, areaID, object)
    if not enabled(kind) or #entries >= MAX_ENTRIES then return end
    if not object and not factionAllows(id) then return end
    local uiMapID, x, y, pointArea = firstPoint(spawns)
    local zone = areaID or pointArea
    local entry = { id = id, kind = kind, name = name, object = object or false,
        uiMapID = uiMapID, x = x, y = y, areaID = zone }
    if not uiMapID then return end
    entries[#entries + 1] = entry
    local list = byID[id]
    if not list then list = {}; byID[id] = list end
    list[#list + 1] = entry
    byZone[uiMapID] = byZone[uiMapID] or {}
    insert(byZone[uiMapID], entry)
    if zone and zone ~= uiMapID then
        byZone[zone] = byZone[zone] or {}
        insert(byZone[zone], entry)
    end
end

local PROFESSION_WORDS = { "alchemy", "blacksmith", "leatherworking", "engineering", "tailor",
    "cooking", "fishing", "first aid", "inscription", "jewelcrafting", "mining", "herbalism", "skinning" }
local WEAPON_WORDS = { "weapon", "sword", "axe", "mace", "dagger", "bow", "gun", "crossbow",
    "staff", "fist", "polearm", "thrown" }

local function npcServices(id, name, subName, flags)
    local list, text = {}, lower((name or "") .. " " .. (subName or ""))
    local function put(kind)
        for _, existing in ipairs(list) do if existing == kind then return end end
        if enabled(kind) then list[#list + 1] = kind end
    end
    if HasFlag(flags, F.FLIGHT_MASTER) then put("flightMaster") end
    if HasFlag(flags, F.INNKEEPER) then put("innkeeper") end
    if HasFlag(flags, F.TRAINER) then
        local weapon = false
        for _, word in ipairs(WEAPON_WORDS) do
            if find(text, word, 1, true) then weapon = true; break end
        end
        if weapon then
            put("weaponTrainer")
        else
            local profession = false
            for _, word in ipairs(PROFESSION_WORDS) do
                if find(text, word, 1, true) then profession = true; break end
            end
            put(profession and "professionTrainer" or "classTrainer")
        end
    end
    if HasFlag(flags, F.VENDOR) and (find(text, "pet") or find(text, "food")) then put("petFoodVendor") end
    if KNOWN[id] then put(KNOWN[id]) end
    return list
end

local function clear()
    byID, byZone, entries = {}, {}, {}
end

--- ServiceMenu.Scan(): rebuilds the directory in a background thread (the database is large).
function M.Scan()
    if building then return end
    local DB = ns.DB
    if not (DB and DB.IterateNpcIDs and DB.GetNpcField) then return end
    clear()
    building = true
    if scanHandle and ns.Thread then ns.Thread.Cancel(scanHandle) end
    scanHandle = ns.Thread.Run(function()
        local count = 0
        for id in DB.IterateNpcIDs() do
            local flags = DB.GetNpcField(id, "npcFlags")
            if type(flags) == "number" or KNOWN[id] then
                local name = DB.GetNpcName(id)
                for _, kind in ipairs(npcServices(id, name, DB.GetNpcField(id, "subName"), flags)) do
                    addEntry(id, kind, name, DB.GetNpcField(id, "spawns"), DB.GetNpcField(id, "zoneID"))
                end
            end
            count = count + 1
            if count % 128 == 0 then ns.Thread.Yield() end
        end
        if DB.IterateObjectIDs then
            for id, row in DB.IterateObjectIDs() do
                local name = row and row[1]
                if type(name) == "string" then
                    local lowerName = lower(name)
                    local kind
                    if find(lowerName, "mailbox", 1, true) then kind = "mailbox"
                    elseif find(lowerName, "meeting stone", 1, true) then kind = "meetingStone" end
                    if kind then addEntry(id, kind, name, row[4], row[5], true) end
                end
                count = count + 1
                if count % 128 == 0 then ns.Thread.Yield() end
            end
        end
    end, { name = "ServiceMenu:scan", pauseInCombat = true,
        onDone = function() building = false; scanHandle = nil end })
end

function M.GetServicesForNpc(id)
    return byID[id] or {}
end

function M.GetZoneServices(uiMapID, areaID)
    return byZone[uiMapID] or (areaID and byZone[areaID]) or {}
end

local function zoneOf(spec)
    local target = spec and spec.targets and spec.targets[1]
    local id = target and (target.entityType == "npc" and target.entityID or target.sourceID)
    local own = type(id) == "number" and M.GetServicesForNpc(id) or {}
    local uiMapID = (own[1] and own[1].uiMapID) or (spec and spec.uiMapID)
    return own, M.GetZoneServices(uiMapID, own[1] and own[1].areaID)
end

local function appendLines(tooltip, own, list, lines)
    local shown, seen = 0, {}
    local function header(text)
        if lines then lines[#lines + 1] = text
        elseif tooltip and tooltip.AddLine then tooltip:AddLine(text, 0.4, 0.8, 1) end
    end
    local function add(entry)
        if shown >= maxResults() or seen[entry.id .. ":" .. entry.kind] then return end
        seen[entry.id .. ":" .. entry.kind] = true
        shown = shown + 1
        local text = format("%s - %s", entry.name or ("#" .. entry.id), LABEL[entry.kind] or entry.kind)
        if lines then lines[#lines + 1] = text
        elseif tooltip and tooltip.AddLine then tooltip:AddLine(text, 1, 0.86, 0.45, true) end
    end
    if #own > 0 then
        header(L["PandaQuest services"])
        for _, entry in ipairs(own) do add(entry) end
    end
    if #list > 0 then
        header(L["Services in this zone"])
        for _, entry in ipairs(list) do add(entry) end
    end
    return shown
end

--- Adds the section to a unit tooltip or a map pin tooltip (used through safe hooks).
function M.AppendSection(tooltip, spec, lines)
    if not ns.IsModuleWanted("ServiceMenu") then return 0 end
    if not lines and tooltip == lastTooltip and spec == lastSpec then return 0 end
    lastTooltip, lastSpec = tooltip, spec
    local own, list
    if spec then
        own, list = zoneOf(spec)
    else
        local unit = tooltip and tooltip.GetUnit and select(2, tooltip:GetUnit()) or nil
        local guid = unit and UnitGUID and ns.Compat.Plain(UnitGUID(unit)) or nil
        local id = guid and Util.NpcIdFromGuid and Util.NpcIdFromGuid(guid) or nil
        own = type(id) == "number" and M.GetServicesForNpc(id) or {}
        list = M.GetZoneServices(own[1] and own[1].uiMapID, own[1] and own[1].areaID)
        if #list == 0 and ns.Zones and ns.Zones.GetPlayerAreaId then
            local area = ns.Zones.GetPlayerAreaId()
            list = M.GetZoneServices(nil, area)
        end
    end
    if #own == 0 and #list == 0 then return 0 end
    return appendLines(tooltip, own, list, lines)
end

function M.OnTooltipSetUnit(tooltip)
    if not tooltip or not tooltip.GetUnit then return end
    M.AppendSection(tooltip, nil, nil)
end

local function targetService(entry)
    if not entry or not entry.uiMapID or not entry.x then return false end
    if ns.Compat.InCombatLockdown and ns.Compat.InCombatLockdown() then return false end
    local label = format("%s - %s", entry.name or "", LABEL[entry.kind] or "")
    if ns.Targets and ns.Targets.AddCustom then ns.Targets.AddCustom(entry.uiMapID, entry.x, entry.y, label) end
    if ns.Waypoint and ns.Waypoint.SetPoint then return ns.Waypoint.SetPoint(entry.uiMapID, entry.x, entry.y, label) end
    return false
end
M.TargetService = targetService

--- ServiceMenu.BuildMenu(spec): service entries appended to the existing pin menu.
function M.BuildMenu(spec)
    local _, list = zoneOf(spec)
    local menu = { { text = L["Nearby services"], isTitle = true, notCheckable = true } }
    for i = 1, math.min(#list, maxResults()) do
        local entry = list[i]
        menu[#menu + 1] = { text = format("%s - %s", entry.name or "", LABEL[entry.kind] or ""),
            notCheckable = true, func = function() targetService(entry) end }
    end
    if #menu == 1 then menu[#menu + 1] = { text = L["No services found in this zone."], notCheckable = true } end
    menu[#menu + 1] = { text = L["Show nearby services"], notCheckable = true,
        func = function() M.ShowWindow() end }
    return menu
end

--- ShowMenu(owner, spec): the MenuUtil shim in Nav/Arrow.lua renders this classic menu array.
function M.ShowMenu(owner, spec)
    if not ns.Arrow or not ns.Arrow.ShowContextMenu then return nil end
    return ns.Arrow.ShowContextMenu(owner, M.BuildMenu(spec))
end

local function buildWindow()
    if window then return window end
    window = CreateFrame("Frame", "PandaQuestServiceMenu", UIParent, BackdropTemplateMixin and "BackdropTemplate")
    window:SetSize(320, 300)
    window:SetPoint("CENTER")
    window:SetFrameStrata("DIALOG")
    if window.SetBackdrop then
        window:SetBackdrop({ bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 12,
            insets = { left = 4, right = 4, top = 4, bottom = 4 } })
    end
    local title = window:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("TOP", 0, -12)
    title:SetText(L["Nearby services"])
    local close = CreateFrame("Button", nil, window, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", 2, 2)
    close:SetScript("OnClick", function() window:Hide() end)
    windowText = window:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    windowText:SetPoint("TOPLEFT", 12, -34)
    windowText:SetPoint("TOPRIGHT", -12, -34)
    windowText:SetText(L["No services found in this zone."])
    for i = 1, 10 do
        local button = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
        button:SetSize(270, 22)
        button:SetPoint("TOPLEFT", 20, -54 - (i - 1) * 24)
        button:SetScript("OnClick", function()
            local entry = button.entry
            if entry then targetService(entry); window:Hide() end
        end)
        button:Hide()
        windowButtons[i] = button
    end
    window:Hide()
    return window
end

function M.ShowWindow()
    buildWindow()
    local area = ns.Zones and ns.Zones.GetPlayerAreaId and ns.Zones.GetPlayerAreaId()
    local list = M.GetZoneServices(nil, area)
    for i, button in ipairs(windowButtons) do
        local entry = list[i]
        button.entry = entry
        button:SetText(entry and format("%s - %s", entry.name or "", LABEL[entry.kind] or "") or "")
        button:SetShown(entry ~= nil)
    end
    windowText:SetShown(#list == 0)
    window:Show()
    return true
end

function M.BuildOptions()
    local args = { info = { type = "description", order = 0, fontSize = "medium",
        name = L["Lists nearby services on NPC tooltips, map pins and the right-click menu."] } }
    for i, kind in ipairs(ORDER) do
        args[kind] = { type = "toggle", order = i, width = "full", name = LABEL[kind],
            get = function() return enabled(kind) end,
            set = function(_, value) settings().categories[kind] = value and true or false end }
    end
    args.maxResults = { type = "range", order = 20, name = L["Maximum results"],
        min = 3, max = 40, step = 1, get = function() return maxResults() end,
        set = function(_, value) settings().maxResults = value end }
    args.open = { type = "execute", order = 21, name = L["Show nearby services"],
        func = function() M.ShowWindow() end }
    return { type = "group", order = 12.1, name = L["Service directory"], args = args }
end

local originalMenu, wrapper = nil, nil
local function installHooks()
    if ns.Pins and ns.Pins.BuildMenu and not wrapper then
        originalMenu = ns.Pins.BuildMenu
        wrapper = function(spec)
            local menu = originalMenu(spec)
            if type(menu) ~= "table" then return menu end
            for _, entry in ipairs(M.BuildMenu(spec)) do menu[#menu + 1] = entry end
            return menu
        end
        ns.Pins.BuildMenu = wrapper
    end
    if not hooksecurefunc then return end
    if ns.Pins and ns.Pins.BuildTooltipLines then
        hooksecurefunc(ns.Pins, "BuildTooltipLines", function(spec, lines)
            if type(lines) == "table" then M.AppendSection(nil, spec, lines) end
        end)
    end
    if ns.NodeTooltip and ns.NodeTooltip.Fill then
        hooksecurefunc(ns.NodeTooltip, "Fill", function(tooltip, spec) M.AppendSection(tooltip, spec, nil) end)
    end
end

function M.OnInitialize()
    if ns.Options and ns.Options.AddSection then ns.Options.AddSection("services", M.BuildOptions) end
    if ns.PQ and ns.PQ.commands and not ns.PQ.commands.services then
        ns.PQ.commands.services = function() M.ShowWindow() end
    end
    -- Init.lua prints each COMMAND_LINES entry through L[], so this string is an L key.
    local key = "/pq services - list services in your current zone"
    if ns.COMMAND_LINES then
        local present = false
        for _, existing in ipairs(ns.COMMAND_LINES) do if existing == key then present = true end end
        if not present then insert(ns.COMMAND_LINES, key) end
    end
    M.Scan()
end

function M.OnEnable()
    if not ns.Compat.HookTooltip then return end
    ns.Compat.HookTooltip(_G.GameTooltip, "Unit", M.OnTooltipSetUnit)
    installHooks()
    M:RegisterMessage("PQ_DB_READY", M.Scan)
end

function M.OnDataReady()
    M.Scan()
end

function M.OnDisable()
    if wrapper and ns.Pins and ns.Pins.BuildMenu == wrapper then ns.Pins.BuildMenu = originalMenu end
    if window then window:Hide() end
    if scanHandle and ns.Thread then ns.Thread.Cancel(scanHandle) end
    scanHandle, building = nil, false
    lastTooltip, lastSpec = nil, nil
end
