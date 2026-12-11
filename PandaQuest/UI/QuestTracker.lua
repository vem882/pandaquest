-- UI/QuestTracker.lua: a standalone, movable quest tracker window.
--
-- This is not UI/Tracker.lua, which only writes rows into Blizzard's WatchFrame. This window owns
-- its rows: quests from ns.QuestLog, their objectives from GetObjective, sorting, collapsing, fading
-- and one super-tracked quest. Creating, anchoring, scaling and sizing a frame is not safe in combat,
-- so those actions run only out of combat and are queued for PLAYER_REGEN_ENABLED otherwise.
local _, ns = ...
local L = ns.L

local M = ns.PQ:GetModule("QuestTracker")
ns.QuestTracker = M

local DEFAULTS = {
    point = "TOPLEFT", relPoint = "TOPLEFT", x = 70, y = -110,
    width = 260, height = 340, scale = 1.0,
    sort = "order", fade = true, fadeDelay = 3, showCompleted = true,
    showObjectives = true, maxRows = 15, collapsed = {}, superTracked = nil,
}
ns.DEFAULTS.profile.questTracker = ns.DEFAULTS.profile.questTracker or DEFAULTS

--- QuestTracker.ShouldSuppressLegacyTracker() -> bool. True while this standalone window is the
-- active tracker. UI/Tracker.lua writes rows into Blizzard's WatchFrame and cannot be unhooked, so
-- the central wiring asks this before it draws anything; this file never edits that module.
function M.ShouldSuppressLegacyTracker()
    if not ns.IsModuleWanted("QuestTracker") then return false end
    if type(M.IsEnabled) == "function" then return M:IsEnabled() and true or false end
    return true
end
M.SuppressLegacyTracker = M.ShouldSuppressLegacyTracker
M.LEGACY_TRACKER_SUPPRESSED = true

local type, tonumber, ipairs, pairs, format = type, tonumber, ipairs, pairs, string.format
local min, max = math.min, math.max
local Log, Util = ns.Log, ns.Util
local ROW_HEIGHT = 16
local FADE_ALPHA = 0.15
local SORTS = { "order", "level", "zone", "proximity" }
local SORT_NAMES = {
    order = L["Quest log order"], level = L["Level"], zone = L["Zone"], proximity = L["Distance"],
}

local frame, titleBar, titleText, list, grip
local rows, deferred = {}, {}
local usedRows, selected, generation = 0, 0, 0
local refreshHandle, needsRebuild = nil, false
local dragging, visible, lastMouse, currentSuper = false, false, 0, nil
local shownIDs = {}

-- Compat.NowMs is the addon's millisecond clock (it uses debugprofilestop where the client has it).
-- Dividing by 1000 gives the same seconds as GetTime for the fade delay and drag timestamps.
local function now()
    local Compat = ns.Compat
    if Compat and type(Compat.NowMs) == "function" then return Compat.NowMs() / 1000 end
    return (_G.GetTime and _G.GetTime()) or 0
end

local function inCombat()
    if ns.Compat and ns.Compat.InCombatLockdown then return ns.Compat.InCombatLockdown() end
    return _G.InCombatLockdown and _G.InCombatLockdown() or false
end

local function profile()
    local PQ = ns.PQ
    local p = PQ and PQ.db and PQ.db.profile and PQ.db.profile.questTracker
    return p or DEFAULTS
end

local function setting(key)
    local value = profile()[key]
    if value == nil then return DEFAULTS[key] end
    return value
end

-- One queue for every action a combat lockdown would refuse. The same PLAYER_REGEN_ENABLED handler
-- drains it, so no other module has to know about our deferred work. Nothing in the queue rebuilds
-- rows: many requests collapse into the single rebuild the regen handler performs.
local function defer(fn)
    if type(fn) ~= "function" then return end
    deferred[#deferred + 1] = fn
end

local function runDeferred()
    local listOfWork = deferred
    deferred = {}
    for i = 1, #listOfWork do
        local ok, err = pcall(listOfWork[i])
        if not ok then Log.Error("QuestTracker", "deferred action failed: %s", tostring(err)) end
    end
end

local function requestRebuild()
    if inCombat() then needsRebuild = true else M.Refresh() end
end

local function setSetting(key, value)
    local Options = ns.Options
    local changed = Options and Options.Set and Options.Set("questTracker." .. key, value)
    if not changed then
        profile()[key] = value
        M.Apply()
    end
end

---------------------------------------------------------------------------
-- The client's super-track, with a local fallback for clients without it
---------------------------------------------------------------------------

local function superTrackSetAPI(id)
    local api = _G.C_SuperTrack
    if api and type(api.SetSuperTrackedQuestID) == "function" then
        local ok = pcall(api.SetSuperTrackedQuestID, id)
        if ok then return true end
    end
    if type(_G.SuperTrackQuest) == "function" then
        local ok = pcall(_G.SuperTrackQuest, id)
        if ok then return true end
    end
    return false
end

local function superTrackGet()
    local Compat = ns.Compat
    if Compat and type(Compat.GetSuperTrackedQuestID) == "function" then
        local ok, id = pcall(Compat.GetSuperTrackedQuestID)
        if ok and type(id) == "number" and id > 0 then return id end
    end
    local api = _G.C_SuperTrack
    if api and type(api.GetSuperTrackedQuestID) == "function" then
        local ok, id = pcall(api.GetSuperTrackedQuestID)
        if ok and type(id) == "number" and id > 0 then return id end
    end
    if type(_G.GetSuperTrackedQuestID) == "function" then
        local ok, id = pcall(_G.GetSuperTrackedQuestID)
        if ok and type(id) == "number" and id > 0 then return id end
    end
    local fallback = setting("superTracked")
    if type(fallback) == "number" and fallback > 0 then return fallback end
    return nil
end

-- applySuperTrack changes the client's state and our cached answer; it never redraws, so it is safe
-- to run from the one regen pass. Reading goes through Compat.GetSuperTrackedQuestID first (the
-- wrapper handles the classic and Mainline API shapes); the profile is the fallback on clients with
-- neither API.
local function applySuperTrack(id)
    local Compat = ns.Compat
    if Compat and type(Compat.SuperTrackQuest) == "function" then
        local ok, result = pcall(Compat.SuperTrackQuest, id)
        if ok and result ~= false then
            currentSuper = id > 0 and id or nil
            return true
        end
    end
    if superTrackSetAPI(id) then
        currentSuper = id > 0 and id or nil
        return true
    end
    profile().superTracked = id > 0 and id or nil
    currentSuper = profile().superTracked
    return true
end

--- QuestTracker.SuperTrack(questID): follow one quest; 0 or nil clears it. Uses the client's API
-- where one exists and remembers the choice in the profile everywhere else.
function M.SuperTrack(questID)
    local id = tonumber(questID) or 0
    if id < 0 then id = 0 end
    if inCombat() then
        defer(function() applySuperTrack(id) end)
        needsRebuild = true
        return false
    end
    applySuperTrack(id)
    requestRebuild()
    return true
end

function M.GetSuperTracked()
    return currentSuper
end

---------------------------------------------------------------------------
-- Reading the quest log
---------------------------------------------------------------------------

local function distanceForQuest(id)
    local Targets, Router = ns.Targets, ns.Router
    if not (Targets and type(Targets.GetForQuest) == "function" and Router
        and type(Router.GetDistanceTo) == "function") then return nil end
    local ok, targets = pcall(Targets.GetForQuest, id)
    if not ok or type(targets) ~= "table" then return nil end
    local best
    for i = 1, #targets do
        local target = targets[i]
        local okDistance, distance = pcall(Router.GetDistanceTo, target)
        if not okDistance then distance = target and target.distance end
        if ns.Compat and ns.Compat.Plain then distance = ns.Compat.Plain(distance) end
        if type(distance) == "number" and (not best or distance < best) then best = distance end
    end
    return best
end

local function catalogRecord(id)
    local Catalog = ns.QuestCatalog
    if not (Catalog and type(Catalog.Get) == "function") then return nil end
    local ok, record = pcall(Catalog.Get, id)
    if ok and type(record) == "table" then return record end
    return nil
end

local function zoneOf(id, entry)
    local zone = entry and entry.zoneOrSort
    if not zone and ns.DB and type(ns.DB.GetQuestField) == "function" then
        local ok, value = pcall(ns.DB.GetQuestField, id, "zoneOrSort")
        if ok then zone = value end
    end
    if not zone then
        local record = catalogRecord(id)
        zone = record and record.area
    end
    return tonumber(zone) or 0
end

local function levelOf(id, entry)
    local level = entry and tonumber(entry.level)
    if level then return level end
    local record = catalogRecord(id)
    return (record and tonumber(record.level)) or 0
end

-- collect() is the heavy part (a sort and possibly one distance lookup per quest); it is the body of
-- the Thread job in Refresh below. Generation checks after each yield drop a superseded result.
local function collect()
    local QuestLog = ns.QuestLog
    if not (QuestLog and type(QuestLog.GetAll) == "function" and type(QuestLog.GetOrder) == "function") then
        return {}
    end
    local all, order = QuestLog.GetAll() or {}, QuestLog.GetOrder() or {}
    local out = {}
    for i = 1, #order do
        local id = order[i]
        local entry = all[id]
        if entry and (setting("showCompleted") ~= false or not QuestLog.IsComplete(id)) then
            out[#out + 1] = id
        end
    end
    local mode = setting("sort")
    if mode == "level" then
        table.sort(out, function(a, b)
            return levelOf(a, all[a]) < levelOf(b, all[b])
        end)
    elseif mode == "zone" then
        table.sort(out, function(a, b)
            local za, zb = zoneOf(a, all[a]), zoneOf(b, all[b])
            if za ~= zb then return za < zb end
            return a < b
        end)
    elseif mode == "proximity" then
        local distances = {}
        for i = 1, #out do
            distances[out[i]] = distanceForQuest(out[i]) or math.huge
            ns.Thread.Yield()
        end
        table.sort(out, function(a, b)
            if distances[a] ~= distances[b] then return distances[a] < distances[b] end
            return a < b
        end)
    end
    local cap = max(1, tonumber(setting("maxRows")) or 15)
    while #out > cap do out[#out] = nil end
    return out
end

---------------------------------------------------------------------------
-- Navigation and row actions
---------------------------------------------------------------------------

local function targetQuest(id)
    if type(id) ~= "number" then return false end
    local Waypoint = ns.Waypoint
    if Waypoint and type(Waypoint.SetQuest) == "function" then
        local ok, done = pcall(Waypoint.SetQuest, id)
        if ok and done then return true end
    end
    local Targets, Router = ns.Targets, ns.Router
    if not (Targets and type(Targets.GetForQuest) == "function" and Router
        and type(Router.SetManualTarget) == "function") then return false end
    local ok, listOfTargets = pcall(Targets.GetForQuest, id)
    local target = ok and type(listOfTargets) == "table" and listOfTargets[1]
    if not target then return false end
    Router.SetManualTarget(target)
    return true
end

local function hideQuest(id)
    local PQ = ns.PQ
    if not (PQ and PQ.db and PQ.db.char) then return end
    PQ.db.char.hiddenQuests[id] = true
    PQ:SendMessage("PQ_SETTING_CHANGED", "char.hiddenQuests", id)
    if ns.Availability and type(ns.Availability.Recalculate) == "function" then
        ns.Availability.Recalculate("hidden")
    end
    if ns.Targets and type(ns.Targets.Rebuild) == "function" then
        ns.Targets.Rebuild("hidden")
    end
    requestRebuild()
end

local function copyLink(id)
    local Wowhead = ns.Wowhead
    if Wowhead and type(Wowhead.QuestUrl) == "function" and type(Wowhead.ShowCopyDialog) == "function" then
        Wowhead.ShowCopyDialog(Wowhead.QuestUrl(id))
    end
end

local function collapseAll(collapsed)
    local p = profile()
    p.collapsed = p.collapsed or {}
    local all = ns.QuestLog and type(ns.QuestLog.GetAll) == "function" and ns.QuestLog.GetAll() or {}
    for id in pairs(all) do p.collapsed[id] = collapsed and true or nil end
    requestRebuild()
end

local function toggleCollapse(id)
    if type(id) ~= "number" then return end
    local p = profile()
    p.collapsed = p.collapsed or {}
    p.collapsed[id] = not p.collapsed[id] or nil
    requestRebuild()
end

---------------------------------------------------------------------------
-- The menu
---------------------------------------------------------------------------

-- ns.Arrow.ShowContextMenu is the addon's MenuUtil shim: a classic EasyMenu-shaped array becomes a
-- MenuUtil context menu where the client has one and a printed list where it does not. We keep no
-- menu frame of our own, and a right click in combat opens nothing at all.
local function openMenu(owner, questID)
    if inCombat() then return nil end
    local Arrow = ns.Arrow
    if not (Arrow and type(Arrow.ShowContextMenu) == "function") then return nil end
    local menu = {}
    local function add(text, action)
        menu[#menu + 1] = { text = text, notCheckable = true, func = action }
    end
    add(L["Quest log order"], function() setSetting("sort", "order") end)
    add(L["Sort by level"], function() setSetting("sort", "level") end)
    add(L["Sort by zone"], function() setSetting("sort", "zone") end)
    add(L["Sort by proximity"], function() setSetting("sort", "proximity") end)
    if questID then
        add(L["Collapse quest"], function() toggleCollapse(questID) end)
        add(L["Super track this quest"], function() M.SuperTrack(questID) end)
        add(L["Copy portal link"], function() copyLink(questID) end)
        add(L["Hide this quest"], function() hideQuest(questID) end)
    else
        add(L["Collapse all"], function() collapseAll(true) end)
        add(L["Expand all"], function() collapseAll(false) end)
    end
    add(L["Hide tracker"], function() M.Hide() end)
    return Arrow.ShowContextMenu(owner or frame, menu)
end

---------------------------------------------------------------------------
-- The frame
---------------------------------------------------------------------------

local function savePosition()
    if not frame then return end
    local point, _, relPoint, x, y = frame:GetPoint(1)
    if not point then return end
    local p = profile()
    p.point, p.relPoint, p.x, p.y = point, relPoint, x, y
    p.width, p.height = frame:GetWidth(), frame:GetHeight()
end

local function applyPosition()
    if not frame then return end
    local p = profile()
    local point = p.point or DEFAULTS.point
    frame:ClearAllPoints()
    frame:SetPoint(point, _G.UIParent, p.relPoint or point,
        tonumber(p.x) or DEFAULTS.x, tonumber(p.y) or DEFAULTS.y)
    frame:SetSize(max(160, tonumber(p.width) or DEFAULTS.width),
        max(120, tonumber(p.height) or DEFAULTS.height))
    local scale = tonumber(setting("scale")) or 1
    frame:SetScale(scale > 0 and scale or 1)
end

local function onFrameUpdate(_, elapsed)
    local goal = 1
    if setting("fade") ~= false and not dragging then
        local delay = tonumber(setting("fadeDelay")) or 0
        if (now() - lastMouse) >= delay then goal = FADE_ALPHA end
    end
    local alpha = frame:GetAlpha() or 1
    local step = (tonumber(elapsed) or 0) * 2.5
    if alpha < goal then alpha = min(goal, alpha + step)
    elseif alpha > goal then alpha = max(goal, alpha - step) end
    frame:SetAlpha(alpha)
end

local function typingInEditBox()
    local getFocus = _G.GetCurrentFocus
    if type(getFocus) ~= "function" then return false end
    local focused = getFocus()
    return type(focused) == "table" and focused ~= frame
        and type(focused.IsObjectType) == "function" and focused:IsObjectType("EditBox")
end

local function highlightSelection()
    for i = 1, usedRows do
        local row = rows[i]
        if row and row.text then
            if i == selected then row.text:SetTextColor(1, 0.85, 0.4)
            else row.text:SetTextColor(1, 1, 1) end
        end
    end
end

local function selectByID(id)
    for i = 1, #shownIDs do
        if shownIDs[i] == id then selected = i; highlightSelection(); return end
    end
end

local function moveSelection(delta)
    local count = #shownIDs
    if count == 0 then selected = 0; return end
    selected = ((selected + delta - 1) % count) + 1
    highlightSelection()
end

--- QuestTracker.HandleKey(key) -> true when the tracker consumed the key. Public so a key can be
-- tested without a client frame. Keys are ignored in combat and while an edit box has focus.
function M.HandleKey(key)
    if type(key) ~= "string" or not visible or inCombat() or typingInEditBox() then return false end
    if key == "UP" then moveSelection(-1)
    elseif key == "DOWN" then moveSelection(1)
    elseif key == "ENTER" then
        if selected > 0 then targetQuest(shownIDs[selected]) end
    elseif key == "C" then
        if selected > 0 then toggleCollapse(shownIDs[selected]) end
    elseif key == "DELETE" then M.Hide()
    else return false end
    return true
end

local function onRowClick(self, button)
    local id = self.questID
    if not id then return end
    lastMouse = now()
    if button == "RightButton" then openMenu(self, id); return end
    selectByID(id)
    targetQuest(id)
end

local function acquireRow(index)
    local row = rows[index]
    if row then return row end
    row = _G.CreateFrame("Button", nil, list)
    row:SetHeight(ROW_HEIGHT)
    row:SetScript("OnClick", onRowClick)
    row:SetScript("OnEnter", function() lastMouse = now() end)
    local text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    text:SetJustifyH("LEFT")
    text:SetPoint("LEFT", row, "LEFT", 14, 0)
    text:SetPoint("RIGHT", row, "RIGHT", -4, 0)
    row.text = text
    local toggle = _G.CreateFrame("Button", nil, row)
    toggle:SetSize(14, ROW_HEIGHT)
    toggle:SetPoint("LEFT", row, "LEFT", 0, 0)
    toggle:SetScript("OnClick", function(self)
        if self:GetParent().questID then toggleCollapse(self:GetParent().questID) end
    end)
    row.toggle = toggle
    rows[index] = row
    return row
end

local function hideRowsFrom(index)
    for i = index, #rows do rows[i]:Hide() end
end

local function positionRow(row, index)
    local offset = -((index - 1) * ROW_HEIGHT)
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", list, "TOPLEFT", 0, offset)
    row:SetPoint("TOPRIGHT", list, "TOPRIGHT", 0, offset)
end

local function applyRows(ids)
    local QuestLog = ns.QuestLog
    if not list or not QuestLog then return end
    local all = type(QuestLog.GetAll) == "function" and QuestLog.GetAll() or {}
    local collapsedSet = setting("collapsed") or {}
    local showObjectives = setting("showObjectives") ~= false
    local index = 0
    for i = 1, #ids do
        local id = ids[i]
        local entry = all[id]
        if entry then
            index = index + 1
            local row = acquireRow(index)
            row.questID, row.objective = id, nil
            row.toggle:Show()
            row.toggle:SetText(collapsedSet[id] and "+" or "-")
            local level = tonumber(entry.level)
            local prefix = ""
            if level and Util and type(Util.QuestDifficultyColorHex) == "function" then
                prefix = format("|c%s%d|r  ", Util.QuestDifficultyColorHex(level) or "ffffff", level)
            end
            local complete = type(QuestLog.IsComplete) == "function" and QuestLog.IsComplete(id)
            local title = (complete and "|cff7f7f7f" or "") .. (entry.title or tostring(id))
                .. (complete and "|r" or "")
            row.text:SetText(prefix .. title)
            positionRow(row, index)
            row:Show()
            if showObjectives and not collapsedSet[id] then
                for objectiveIndex = 1, 30 do
                    local objective = type(QuestLog.GetObjective) == "function"
                        and QuestLog.GetObjective(id, objectiveIndex) or nil
                    if not objective then break end
                    index = index + 1
                    local objectiveRow = acquireRow(index)
                    objectiveRow.questID, objectiveRow.objective = id, objectiveIndex
                    objectiveRow.toggle:Hide()
                    local mark = objective.finished and "|cff7fdc7f*|r" or "|cff9a9a9a-|r"
                    objectiveRow.text:SetText("    " .. mark .. " " .. (objective.text or ""))
                    positionRow(objectiveRow, index)
                    objectiveRow:Show()
                end
            end
        end
    end
    hideRowsFrom(index + 1)
    usedRows, shownIDs = index, ids
    if titleText then titleText:SetText(format(L["Quest tracker (%d)"], #ids)) end
    highlightSelection()
end

local function ensureFrame()
    if frame or not _G.CreateFrame then return frame end
    if inCombat() then defer(ensureFrame); return nil end
    frame = _G.CreateFrame("Frame", "PandaQuestQuestTracker", _G.UIParent)
    if frame.SetFrameStrata then frame:SetFrameStrata("MEDIUM") end
    if frame.SetClampedToScreen then frame:SetClampedToScreen(true) end
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:EnableKeyboard(true)
    if frame.EnableMouseWheel then frame:EnableMouseWheel(true) end
    local background = frame:CreateTexture(nil, "BACKGROUND")
    background:SetAllPoints(frame)
    background:SetTexture("Interface\\ChatFrame\\ChatFrameBackground")
    background:SetVertexColor(0.06, 0.07, 0.09, 0.86)

    titleBar = _G.CreateFrame("Button", nil, frame)
    titleBar:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    titleBar:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
    titleBar:SetHeight(22)
    if titleBar.RegisterForDrag then titleBar:RegisterForDrag("LeftButton") end
    titleBar:SetScript("OnDragStart", function(self)
        if inCombat() then return end
        dragging, lastMouse = true, now()
        self:GetParent():StartMoving()
    end)
    titleBar:SetScript("OnDragStop", function(self)
        if not dragging then return end
        dragging = false
        self:GetParent():StopMovingOrSizing()
        savePosition()
        lastMouse = now()
    end)
    titleBar:SetScript("OnClick", function(self, button)
        if button == "RightButton" then openMenu(self, nil) end
    end)
    titleText = titleBar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    titleText:SetPoint("LEFT", titleBar, "LEFT", 6, 0)

    list = _G.CreateFrame("Frame", nil, frame)
    list:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -24)
    list:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -14, 4)

    grip = _G.CreateFrame("Button", nil, frame)
    grip:SetSize(14, 14)
    grip:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
    local gripText = grip:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    gripText:SetPoint("CENTER", grip, "CENTER", 0, 0)
    gripText:SetText(">")
    grip:SetScript("OnMouseDown", function(self, button)
        if button ~= "LeftButton" or inCombat() then return end
        dragging, lastMouse = true, now()
        self:GetParent():StartSizing("BOTTOMRIGHT")
    end)
    grip:SetScript("OnMouseUp", function(self)
        if not dragging then return end
        dragging = false
        self:GetParent():StopMovingOrSizing()
        savePosition()
        M.Refresh()
    end)

    frame:SetScript("OnEnter", function() lastMouse = now() end)
    frame:SetScript("OnLeave", function() lastMouse = now() end)
    frame:SetScript("OnShow", function() lastMouse = now() end)
    frame:SetScript("OnMouseDown", function(self)
        if inCombat() then return end
        lastMouse = now()
        if type(self.SetFocus) == "function" then self:SetFocus() end
    end)
    frame:SetScript("OnKeyDown", function(self, key)
        if M.HandleKey(key) then
            if self.SetPropagateKeyboardInput then self:SetPropagateKeyboardInput(false) end
        elseif self.SetPropagateKeyboardInput then
            self:SetPropagateKeyboardInput(true)
        end
    end)
    frame:SetScript("OnMouseWheel", function(_, delta)
        if inCombat() or not _G.IsControlKeyDown or not _G.IsControlKeyDown() then return end
        local scale = max(0.6, min(1.8, (tonumber(setting("scale")) or 1) + delta * 0.1))
        setSetting("scale", scale)
    end)
    frame:SetScript("OnUpdate", onFrameUpdate)
    frame:Hide()
    M.frame = frame
    return frame
end

---------------------------------------------------------------------------
-- Drawing and lifecycle
---------------------------------------------------------------------------

--- QuestTracker.Refresh(): rebuild the rows. Sorting and distance lookups run as a Thread job; a
-- new request cancels the previous one, and a stale generation never writes to the screen.
function M.Refresh()
    if not ns.IsModuleWanted("QuestTracker") then M.Hide(); return end
    if inCombat() then needsRebuild = true; return end
    if not ensureFrame() then return end
    generation = generation + 1
    local thisGeneration = generation
    local function build()
        local ids = collect()
        ns.Thread.Yield()
        if thisGeneration ~= generation then return end
        applyRows(ids)
    end
    if ns.Thread and type(ns.Thread.Run) == "function" then
        if ns.Thread.IsRunning and ns.Thread.IsRunning(refreshHandle) then
            ns.Thread.Cancel(refreshHandle)
        end
        refreshHandle = ns.Thread.Run(build, { name = "QuestTracker.refresh" })
    else
        build()
    end
end

local function applyGeometry()
    if not ensureFrame() then return false end
    applyPosition()
    frame:SetAlpha(1)
    return true
end

local function setShown(state)
    local wanted = state and true or false
    if inCombat() then
        -- Show/Hide and the frame's anchor are deferred; the rows are rebuilt once, by the regen
        -- handler, after every queued action has run.
        defer(function()
            if not applyGeometry() then return end
            visible = wanted
            if wanted then lastMouse = now(); frame:Show() else frame:Hide() end
        end)
        needsRebuild = true
        return false
    end
    local f = ensureFrame()
    if not f then return false end
    visible = wanted
    if wanted then
        lastMouse = now()
        f:Show()
        M.Refresh()
    else
        f:Hide()
    end
    return wanted
end

function M.Show() return setShown(true) end
function M.Hide() return setShown(false) end
function M.Toggle() return setShown(not visible) end

function M.IsShown()
    return visible and frame ~= nil and frame:IsShown() == true
end

--- QuestTracker.Apply(): re-read geometry and settings. Creation, anchoring and scaling only happen
-- out of combat; a request made in combat is queued for the next PLAYER_REGEN_ENABLED.
function M.Apply()
    if inCombat() then
        defer(applyGeometry)
        needsRebuild = true
        return
    end
    if not applyGeometry() then return end
    M.Refresh()
end

---------------------------------------------------------------------------
-- Blizzard's own tracker: hide it while this window is the active tracker.
---------------------------------------------------------------------------
-- The frame differs by client (Core/Game.lua): ObjectiveTrackerFrame in Forever, WatchFrame in MoP,
-- QuestWatchFrame in Era and TBC, each paired with its own layout function. Hooking that function
-- re-hides the frame after a layout pass, so Blizzard cannot bring the second tracker back. The
-- frame's original shown state is latched once, before the first hide: disabling the module restores
-- the tracker only when it was shown to begin with.
local legacyFrame, legacyUpdate, legacyWasShown, legacyHooked

local function findLegacyTracker()
    local candidates = {
        { "ObjectiveTrackerFrame", "ObjectiveTracker_Update" },
        { "WatchFrame", "WatchFrame_Update" },
        { "QuestWatchFrame", "QuestWatch_Update" },
    }
    for i = 1, #candidates do
        local frame = _G[candidates[i][1]]
        if frame and type(frame.Hide) == "function" and type(frame.Show) == "function"
            and type(frame.IsShown) == "function" then
            return frame, candidates[i][2]
        end
    end
end

-- A layout hook can fire in combat, where Show/Hide on the protected frame is refused. Defer the hide
-- to the regen handler and read the predicate again in the callback, not when it was queued.
local function hideLegacy()
    if not M.ShouldSuppressLegacyTracker() then return end
    local frame = legacyFrame
    if not frame or not frame:IsShown() then return end
    if inCombat() then
        defer(function()
            if M.ShouldSuppressLegacyTracker() and frame:IsShown() then frame:Hide() end
        end)
    else
        frame:Hide()
    end
end

local function syncLegacyTracker()
    if not legacyFrame then legacyFrame, legacyUpdate = findLegacyTracker() end
    local frame = legacyFrame
    if not frame then return end
    if legacyWasShown == nil then legacyWasShown = frame:IsShown() and true or false end

    if not legacyHooked and type(hooksecurefunc) == "function" then
        if legacyUpdate and type(_G[legacyUpdate]) == "function" then
            hooksecurefunc(legacyUpdate, hideLegacy)
        elseif type(frame.Update) == "function" then
            hooksecurefunc(frame, "Update", hideLegacy)
        end
        legacyHooked = true
    end

    if M.ShouldSuppressLegacyTracker() then
        hideLegacy()
    elseif legacyWasShown and not frame:IsShown() then
        frame:Show()
    end
end

local function requestLegacySync()
    if inCombat() then
        -- The Show/Hide below is deferred to the same regen handler as our own frame work;
        -- syncLegacyTracker re-reads the predicate once the queue drains.
        defer(syncLegacyTracker)
        return
    end
    syncLegacyTracker()
end

local function onSetting(_, path)
    if type(path) ~= "string" then return end
    if path == "modules.QuestTracker" then
        if ns.IsModuleWanted("QuestTracker") then M.Apply() else M.Hide() end
        requestLegacySync()
    elseif path == "questTracker" or path:sub(1, 13) == "questTracker." then
        M.Apply()
    end
end

function M:OnInitialize()
    local PQ = ns.PQ
    if PQ and PQ.commands then PQ.commands.tracker = function() return M.Toggle() end end
    if ns.Options and type(ns.Options.AddSection) == "function" then
        ns.Options.AddSection("questTracker", M.BuildOptions)
    end
end

function M:OnEnable()
    self:RegisterEvent("PLAYER_REGEN_ENABLED", function()
        runDeferred()
        -- One pass, one rebuild, however many requests combat collected.
        if needsRebuild then needsRebuild = false; M.Refresh() end
    end)
    self:RegisterBucketEvent("QUEST_LOG_UPDATE", 0.3, function() M.Refresh() end)
    self:RegisterMessage("PQ_QUESTLOG_CHANGED", function() M.Refresh() end)
    self:RegisterMessage("PQ_SETTING_CHANGED", onSetting)
    local Compat = ns.Compat
    if Compat and type(Compat.RegisterEvent) == "function" and type(Compat.SUPER_TRACK_EVENTS) == "table" then
        for _, event in ipairs(Compat.SUPER_TRACK_EVENTS) do
            Compat.RegisterEvent(self, event, function()
                currentSuper = superTrackGet()
                requestRebuild()
            end)
        end
    end
    currentSuper = superTrackGet()
    M.Apply()
    setShown(true)
    requestLegacySync()
end

function M:OnDisable()
    if frame then frame:Hide() end
    visible = false
    if ns.Thread and ns.Thread.Cancel and ns.Thread.IsRunning and ns.Thread.IsRunning(refreshHandle) then
        ns.Thread.Cancel(refreshHandle)
    end
    requestLegacySync()
end

function M.OnProfileChanged()
    currentSuper = superTrackGet()
    M.Apply()
    requestLegacySync()
end

function M.BuildOptions()
    local function off() return not ns.IsModuleWanted("QuestTracker") end
    local function setter(key)
        return function(_, value) setSetting(key, value) end
    end
    return {
        type = "group", order = 4.1, name = L["Quest tracker"], args = {
            enabled = { type = "toggle", order = 1, width = "full", name = L["Show standalone tracker"],
                get = function() return ns.IsModuleWanted("QuestTracker") end,
                set = function(_, value)
                    local Options = ns.Options
                    if Options and Options.Set then Options.Set("modules.QuestTracker", value and true or false) end
                end },
            toggle = { type = "execute", order = 2, name = L["Show / hide the tracker"],
                func = function() M.Toggle() end },
            scale = { type = "range", order = 3, name = L["Tracker size"], min = 0.6, max = 1.8,
                step = 0.05, isPercent = true, disabled = off, get = function() return setting("scale") end,
                set = setter("scale") },
            fade = { type = "toggle", order = 4, width = "full", name = L["Fade when the mouse is away"],
                desc = L["The tracker dims when the mouse leaves it, but never while you are dragging it."],
                disabled = off, get = function() return setting("fade") ~= false end, set = setter("fade") },
            fadeDelay = { type = "range", order = 5, name = L["Fade delay (seconds)"], min = 0, max = 15,
                step = 0.5, disabled = off, get = function() return tonumber(setting("fadeDelay")) or 0 end,
                set = setter("fadeDelay") },
            sort = { type = "select", order = 6, name = L["Sort quests"], values = SORT_NAMES,
                sorting = SORTS, disabled = off, get = function() return setting("sort") end, set = setter("sort") },
            showCompleted = { type = "toggle", order = 7, width = "full", name = L["Show completed quests"],
                disabled = off, get = function() return setting("showCompleted") ~= false end,
                set = setter("showCompleted") },
            showObjectives = { type = "toggle", order = 8, width = "full", name = L["Show objective lines"],
                disabled = off, get = function() return setting("showObjectives") ~= false end,
                set = setter("showObjectives") },
            maxRows = { type = "range", order = 9, name = L["Maximum quests shown"], min = 3, max = 40,
                step = 1, disabled = off, get = function() return tonumber(setting("maxRows")) or 15 end,
                set = setter("maxRows") },
        },
    }
end
