-- Quest/DailyHubs.lua: groups daily, weekly, repeatable and event quests into hubs by their start NPC.
-- Completion always comes from the quest log (or its remembered complete state), never from a guess.
local _, ns = ...
local L = ns.L
local M = ns.PQ:GetModule("DailyHubs"); ns.DailyHubs = M

local format, insert, sort, ipairs, pairs = string.format, table.insert, table.sort, ipairs, pairs
local HasFlag = ns.Schema.HasFlag
local QF, SF = ns.Schema.questFlags, ns.Schema.specialFlags
local HUB_LIMIT, ROW_COUNT = 80, 16

local hubs, byID, scanning, scanHandle = {}, {}, false, nil
local panel, rows = nil, {}
local pending = false

local function settings()
    local p = ns.PQ and ns.PQ.db and ns.PQ.db.profile
    if type(p) ~= "table" then return {} end
    if type(p.dailyHubs) ~= "table" then p.dailyHubs = {} end
    return p.dailyHubs
end

local function firstSpawn(spawns)
    if type(spawns) ~= "table" then return nil end
    for areaID, points in pairs(spawns) do
        if type(points) == "table" and type(points[1]) == "table" then
            local point = points[1]
            if type(point[1]) == "number" and type(point[2]) == "number" then
                local map = ns.Zones and ns.Zones.GetUiMapIdByAreaId
                    and ns.Zones.GetUiMapIdByAreaId(areaID) or nil
                if map then return map, point[1], point[2] end
            end
        end
    end
    return nil
end

local function addQuest(id, record)
    local DB, Zones = ns.DB, ns.Zones
    local area = record and record.area
    if type(area) ~= "number" then area = DB.GetQuestField(id, "zoneOrSort") or 0 end
    local started = DB.GetQuestField(id, "startedBy")
    local npcID = started and type(started[1]) == "table" and started[1][1] or nil
    local objectID = not npcID and type(started) == "table" and type(started[2]) == "table" and started[2][1] or nil
    local key = type(npcID) == "number" and ("npc:" .. npcID) or ("area:" .. tostring(area))
    local hub = byID[key]
    if not hub then
        local name
        if type(npcID) == "number" then name = DB.GetNpcName(npcID) end
        if not name and type(objectID) == "number" then name = DB.GetObjectName(objectID) end
        if not name then name = Zones and Zones.GetAreaName and Zones.GetAreaName(area) or ("#" .. tostring(area)) end
        local spawns = type(npcID) == "number" and DB.GetNpcField(npcID, "spawns")
            or (type(objectID) == "number" and DB.GetObjectField(objectID, "spawns"))
        local uiMapID, x, y = firstSpawn(spawns)
        hub = { id = key, npcID = npcID, objectID = objectID, areaID = area, name = name,
            zone = area > 0 and Zones and Zones.GetAreaName and Zones.GetAreaName(area) or L["Event quests"],
            uiMapID = uiMapID, x = x, y = y, questIDs = {}, complete = {}, completed = 0 }
        byID[key], hubs[#hubs + 1] = hub, hub
    end
    insert(hub.questIDs, id)
end

--- DailyHubs.Scan(): rebuilds the hub list in a background thread.
function M.Scan()
    if scanning or not ns.DB then return end
    local DB = ns.DB
    scanning = true
    hubs, byID = {}, {}
    if scanHandle and ns.Thread then ns.Thread.Cancel(scanHandle) end
    local count = 0
    scanHandle = ns.Thread.Run(function()
        for id in DB.IterateQuestIDs() do
            local qflags = DB.GetQuestField(id, "questFlags") or 0
            local sflags = DB.GetQuestField(id, "specialFlags") or 0
            local daily = HasFlag(qflags, QF.DAILY) or HasFlag(qflags, QF.WEEKLY)
                or HasFlag(sflags, SF.REPEATABLE) or HasFlag(sflags, SF.NEEDS_EVENT)
            local record = ns.QuestCatalog and ns.QuestCatalog.Get and ns.QuestCatalog.Get(id)
            if daily or (record and record.kind == "daily") then addQuest(id, record) end
            count = count + 1
            if count % 128 == 0 then ns.Thread.Yield() end
            if #hubs >= HUB_LIMIT then break end
        end
        sort(hubs, function(a, b) return #a.questIDs > #b.questIDs end)
    end, { name = "DailyHubs:scan", pauseInCombat = true,
        onDone = function() scanning = false; scanHandle = nil; M.RefreshCompletion() end })
end

function M.GetHubs()
    return hubs
end

function M.GetHub(id)
    return byID[id]
end

local function isComplete(questID)
    local QL, Notify = ns.QuestLog, ns.Notify
    if QL and QL.IsComplete and QL.IsComplete(questID) then return true end
    if QL and QL.IsOnQuest and QL.IsOnQuest(questID) then return false end
    return Notify and Notify.WasComplete and Notify.WasComplete(questID) and true or false
end

--- RefreshCompletion(): re-reads the log and marks only quests the log vouches for.
function M.RefreshCompletion()
    for _, hub in ipairs(hubs) do
        for k in pairs(hub.complete) do hub.complete[k] = nil end
        hub.completed = 0
        for _, questID in ipairs(hub.questIDs) do
            if isComplete(questID) then
                hub.complete[questID] = true
                hub.completed = hub.completed + 1
            end
        end
    end
    M.RefreshPanel()
end

local function targetHub(hub)
    if not hub or not hub.uiMapID or not hub.x then return false end
    if ns.Compat.InCombatLockdown and ns.Compat.InCombatLockdown() then return false end
    if not (ns.Waypoint and ns.Waypoint.SetPoint) then return false end
    return ns.Waypoint.SetPoint(hub.uiMapID, hub.x, hub.y, hub.name)
end
M.Target = targetHub

local function ensureRows()
    if not panel or #rows > 0 then return end
    for i = 1, ROW_COUNT do
        local row = CreateFrame("Frame", nil, panel)
        row:SetPoint("TOPLEFT", 8, -10 - (i - 1) * 30)
        row:SetPoint("TOPRIGHT", -8, -10 - (i - 1) * 30)
        row:SetHeight(26)
        row.label = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.label:SetPoint("TOPLEFT", 2, 0)
        row.label:SetPoint("TOPRIGHT", -70, 0)
        row.button = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
        row.button:SetSize(64, 22)
        row.button:SetPoint("TOPRIGHT", 0, 0)
        row.button:SetText(L["Target"])
        row.button:SetScript("OnClick", function() if row.hub then targetHub(row.hub) end end)
        row:Hide()
        rows[i] = row
    end
end

--- RefreshPanel(): updates the visible hub rows in place, without rebuilding frames.
function M.RefreshPanel()
    if not panel then return end
    ensureRows()
    local list = settings().showDailies == false and {} or hubs
    for i, row in ipairs(rows) do
        local hub = list[i]
        row.hub = hub
        row.label:SetText(hub and format(L["%s - %s: %d/%d done"], hub.name, hub.zone or "",
            hub.completed or 0, #hub.questIDs) or "")
        row:SetShown(hub ~= nil)
    end
end

function M.BuildPanel(parent)
    panel = parent
    M.RefreshPanel()
    return parent
end

function M.BuildOptions()
    local lines = {}
    for i, hub in ipairs(M.GetHubs()) do
        if i > 12 then break end
        lines[i] = format(L["%s - %s: %d/%d done"], hub.name, hub.zone or "",
            hub.completed or 0, #hub.questIDs)
    end
    return { type = "group", order = 12.3, name = L["Daily hubs"], args = {
        info = { type = "description", order = 0, fontSize = "medium",
            name = L["Daily and weekly quests, grouped by the NPC that starts them."] },
        showDailies = { type = "toggle", order = 1, width = "full", name = L["Show daily hub panel"],
            get = function() return settings().showDailies ~= false end,
            set = function(_, value) settings().showDailies = value and true or false; M.RefreshPanel() end },
        refreshInterval = { type = "range", order = 2, name = L["Quest-log refresh delay"],
            min = 0.2, max = 3, step = 0.1, get = function()
                local n = tonumber(settings().refreshInterval) or 0.5
                return n < 0.2 and 0.2 or n
            end, set = function(_, value) settings().refreshInterval = value end },
        hubs = { type = "description", order = 3, name = #lines > 0 and table.concat(lines, "\n")
            or L["No daily hubs found yet."] },
    } }
end

local function onLogUpdate()
    if pending or not ns.IsModuleWanted("DailyHubs") then return end
    pending = true
    local delay = tonumber(settings().refreshInterval) or 0.5
    if delay < 0.1 then delay = 0.1 end
    M:ScheduleTimer(function()
        pending = false
        if ns.QuestLog and ns.QuestLog.Refresh then ns.QuestLog.Refresh("DailyHubs:gossip") end
        M.RefreshCompletion()
    end, delay)
end

function M.OnInitialize()
    if ns.Options and ns.Options.AddSection then ns.Options.AddSection("dailyhubs", M.BuildOptions) end
    M.Scan()
end

function M.OnEnable()
    ns.Compat.RegisterEvent(M, "QUEST_LOG_UPDATE", onLogUpdate)
    M:RegisterMessage("PQ_QUESTLOG_CHANGED", M.RefreshCompletion)
    M:RegisterMessage("PQ_DB_READY", M.Scan)
    M.Scan()
end

function M.OnDataReady()
    M.Scan()
end

function M.OnProfileChanged()
    M.RefreshPanel()
end

function M.OnDisable()
    if scanHandle and ns.Thread then ns.Thread.Cancel(scanHandle) end
    scanHandle, scanning, pending = nil, false, false
end

-- The panel is registered while the TOC is still loading: MainWindow refuses tabs after its
-- frame exists. "dailies" is free in the shipped window, but nothing here assumes that forever.
if ns.MainWindow and ns.MainWindow.RegisterTab and ns.MainWindow.TABS then
    local taken = false
    for _, tab in ipairs(ns.MainWindow.TABS) do if tab.key == "dailies" then taken = true end end
    if not taken then ns.MainWindow.RegisterTab("dailies", L["Dailies"], M.BuildPanel) end
end
