-- Quest/AchievementTracker.lua: a compact window for the achievements the player is tracking.
--
-- Era and TBC may have none of the achievement-tracking API. Every call is guarded and the module
-- keeps its own bounded set as the authority: at most ten entries, never more than the client says
-- it can hold. Progress is read from the achievement's criteria, not invented. Creating or anchoring
-- a frame and changing the client's tracked list wait until outside combat; a combat request is
-- applied in one pass on PLAYER_REGEN_ENABLED.
local _, ns = ...
local L = ns.L

local M = ns.PQ:GetModule("AchievementTracker")
ns.AchievementTracker = M

local DEFAULTS = {
    maxTracked = 10, showProgress = true,
    point = "TOPLEFT", relPoint = "TOPLEFT", x = 300, y = -120,
}
ns.DEFAULTS.profile.achievementTracker = ns.DEFAULTS.profile.achievementTracker or DEFAULTS

local type, tonumber, pairs, format = type, tonumber, pairs, string.format
local min, max, floor = math.min, math.max, math.floor
local Log = ns.Log
local ROW_HEIGHT = 16
local tracked = {}                      -- [achievementID] = true
local rows = {}
local frame, titleText
local usedRows, visible, needsRebuild = 0, false, false
local deferred = {}

local function inCombat()
    if ns.Compat and ns.Compat.InCombatLockdown then return ns.Compat.InCombatLockdown() end
    return _G.InCombatLockdown and _G.InCombatLockdown() or false
end

local function profile()
    local PQ = ns.PQ
    local p = PQ and PQ.db and PQ.db.profile and PQ.db.profile.achievementTracker
    return p or DEFAULTS
end

local function setting(key)
    local value = profile()[key]
    if value == nil then return DEFAULTS[key] end
    return value
end

local function defer(fn)
    if type(fn) ~= "function" then return end
    deferred[#deferred + 1] = fn
end

local function runDeferred()
    local work = deferred
    deferred = {}
    for i = 1, #work do
        local ok, err = pcall(work[i])
        if not ok then Log.Error("AchievementTracker", "deferred action failed: %s", tostring(err)) end
    end
end

local function requestRebuild()
    if inCombat() then needsRebuild = true else M.Redraw() end
end

local function setSetting(key, value)
    local Options = ns.Options
    local changed = Options and Options.Set and Options.Set("achievementTracker." .. key, value)
    if not changed then
        profile()[key] = value
        requestRebuild()
    end
end

---------------------------------------------------------------------------
-- Client API guards: legacy achievement tracking and C_ContentTracking
---------------------------------------------------------------------------

local function clientMaximum()
    local fn = _G.GetMaxTrackedAchievements
    if type(fn) == "function" then
        local ok, value = pcall(fn)
        local count = ok and tonumber(value) or nil
        if count and count > 0 then return floor(count) end
    end
    local constant = tonumber(_G.MAX_TRACKED_ACHIEVEMENTS)
    if constant and constant > 0 then return floor(constant) end
    return 10
end

local function limit()
    return min(clientMaximum(), max(1, tonumber(setting("maxTracked")) or 10))
end

local function contentKind()
    local api = _G.C_ContentTracking
    local enumeration = _G.Enum
    if api and enumeration and enumeration.ContentTrackingType then
        return enumeration.ContentTrackingType.Achievement
    end
    return nil
end

local function clientTrack(id)
    local api = _G.C_ContentTracking
    local kind = contentKind()
    if api and kind and type(api.StartTracking) == "function" then
        local ok = pcall(api.StartTracking, kind, id)
        if ok then return true end
    end
    if type(_G.AddTrackedAchievement) == "function" then
        local ok = pcall(_G.AddTrackedAchievement, id)
        if ok then return true end
    end
    return false
end

local function clientUntrack(id)
    local api = _G.C_ContentTracking
    local kind = contentKind()
    if api and kind and type(api.StopTracking) == "function" then
        local ok = pcall(api.StopTracking, kind, id)
        if ok then return true end
    end
    if type(_G.RemoveTrackedAchievement) == "function" then
        local ok = pcall(_G.RemoveTrackedAchievement, id)
        if ok then return true end
    end
    return false
end

local function trim()
    local ids = {}
    for id in pairs(tracked) do ids[#ids + 1] = id end
    table.sort(ids)
    local cap = limit()
    while #ids > cap do
        tracked[ids[#ids]] = nil
        ids[#ids] = nil
    end
end

-- Seed our set from what the client reports. There is no C_ContentTracking call that enumerates a
-- category, so only the legacy list can be read; on clients with neither, an empty set is the honest
-- answer and Track() still works as a local list.
local function readClientTracked()
    local countFn, infoFn = _G.GetNumTrackedAchievements, _G.GetTrackedAchievementInfo
    if type(countFn) ~= "function" or type(infoFn) ~= "function" then return end
    local ok, count = pcall(countFn)
    for i = 1, tonumber(ok and count) or 0 do
        local okInfo, id = pcall(infoFn, i)
        local value = okInfo and tonumber(id) or nil
        if value and value > 0 then tracked[value] = true end
    end
    trim()
end

--- AchievementTracker.GetTracked() -> { achievementID, ... }, sorted ascending.
function M.GetTracked()
    local ids = {}
    for id in pairs(tracked) do ids[#ids + 1] = id end
    table.sort(ids)
    return ids
end

--- AchievementTracker.Track(id) -> bool. Refuses a new entry at the client's limit or our own.
function M.Track(id)
    local achievementID = tonumber(id)
    if not achievementID or achievementID <= 0 then return false end
    if tracked[achievementID] then return true end
    local cap = limit()
    if #M.GetTracked() >= cap then
        if ns.Notify and type(ns.Notify.Show) == "function" then
            ns.Notify.Show(format(L["You can track at most %d achievements."], cap))
        end
        return false
    end
    if inCombat() then
        defer(function() clientTrack(achievementID) end)
    else
        clientTrack(achievementID)
    end
    tracked[achievementID] = true
    requestRebuild()
    return true
end

--- AchievementTracker.Untrack(id) -> bool. Right-clicking a row calls this.
function M.Untrack(id)
    local achievementID = tonumber(id)
    if not achievementID or not tracked[achievementID] then return false end
    if inCombat() then
        defer(function() clientUntrack(achievementID) end)
    else
        clientUntrack(achievementID)
    end
    tracked[achievementID] = nil
    requestRebuild()
    return true
end

---------------------------------------------------------------------------
-- Names, progress and rows
---------------------------------------------------------------------------

local function achievementName(id)
    if type(_G.GetAchievementInfo) == "function" then
        local ok, _, name = pcall(_G.GetAchievementInfo, id)
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    return format(L["Achievement %d"], id)
end

local function progressText(id)
    if setting("showProgress") == false then return "" end
    local countFn, infoFn = _G.GetAchievementNumCriteria, _G.GetAchievementCriteriaInfo
    if type(countFn) ~= "function" or type(infoFn) ~= "function" then return "" end
    local ok, count = pcall(countFn, id)
    local total = ok and tonumber(count) or 0
    if total <= 0 then return "" end
    local done = 0
    for i = 1, total do
        local okInfo, _, _, completed = pcall(infoFn, id, i)
        if okInfo and completed then done = done + 1 end
    end
    return format(L[" (%d/%d)"], done, total)
end

local function onRowClick(self, button)
    if button == "RightButton" and type(self.achievementID) == "number" then
        M.Untrack(self.achievementID)
    end
end

local function acquireRow(index)
    local row = rows[index]
    if row then return row end
    row = _G.CreateFrame("Button", nil, frame)
    row:SetHeight(ROW_HEIGHT)
    row:SetScript("OnClick", onRowClick)
    local text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    text:SetJustifyH("LEFT")
    text:SetPoint("LEFT", row, "LEFT", 4, 0)
    text:SetPoint("RIGHT", row, "RIGHT", -4, 0)
    row.text = text
    rows[index] = row
    return row
end

local function savePosition()
    if not frame then return end
    local point, _, relPoint, x, y = frame:GetPoint(1)
    if not point then return end
    local p = profile()
    p.point, p.relPoint, p.x, p.y = point, relPoint, x, y
end

local function applyPosition()
    if not frame then return end
    local p = profile()
    local point = p.point or DEFAULTS.point
    frame:ClearAllPoints()
    frame:SetPoint(point, _G.UIParent, p.relPoint or point,
        tonumber(p.x) or DEFAULTS.x, tonumber(p.y) or DEFAULTS.y)
end

local function applyGeometry()
    if not frame then
        if inCombat() then defer(applyGeometry); return false end
        if not _G.CreateFrame then return false end
        frame = _G.CreateFrame("Frame", "PandaQuestAchievementTracker", _G.UIParent)
        if frame.SetFrameStrata then frame:SetFrameStrata("MEDIUM") end
        if frame.SetClampedToScreen then frame:SetClampedToScreen(true) end
        frame:SetSize(210, 26)
        frame:SetMovable(true)
        frame:EnableMouse(true)
        if frame.RegisterForDrag then frame:RegisterForDrag("LeftButton") end
        local background = frame:CreateTexture(nil, "BACKGROUND")
        background:SetAllPoints(frame)
        background:SetTexture("Interface\\ChatFrame\\ChatFrameBackground")
        background:SetVertexColor(0.05, 0.06, 0.08, 0.86)
        titleText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        titleText:SetPoint("TOPLEFT", frame, "TOPLEFT", 6, -4)
        titleText:SetText(L["Tracked achievements"])
        frame:SetScript("OnDragStart", function(self)
            if inCombat() then return end
            self:StartMoving()
        end)
        frame:SetScript("OnDragStop", function(self)
            self:StopMovingOrSizing()
            savePosition()
        end)
        frame:Hide()
        M.frame = frame
    end
    applyPosition()
    return true
end

--- AchievementTracker.Redraw(): rebuild the list from our bounded set.
function M.Redraw()
    if not ns.IsModuleWanted("AchievementTracker") then M.Hide(); return end
    if inCombat() then needsRebuild = true; return end
    if not applyGeometry() then return end
    local ids = M.GetTracked()
    local index = 0
    for i = 1, #ids do
        local id = ids[i]
        index = index + 1
        local row = acquireRow(index)
        row.achievementID = id
        row.text:SetText(achievementName(id) .. progressText(id))
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -(4 + index * ROW_HEIGHT))
        row:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, -(4 + index * ROW_HEIGHT))
        row:Show()
    end
    for i = index + 1, #rows do rows[i]:Hide() end
    usedRows = index
    if titleText then titleText:SetText(format(L["Tracked achievements (%d)"], #ids)) end
    frame:SetHeight(max(26, 8 + index * ROW_HEIGHT))
end

local function setShown(state)
    local wanted = state and true or false
    if inCombat() then
        defer(function()
            if not applyGeometry() then return end
            visible = wanted
            if wanted then frame:Show() else frame:Hide() end
        end)
        needsRebuild = true
        return false
    end
    if not applyGeometry() then return false end
    visible = wanted
    if wanted then frame:Show() else frame:Hide() end
    if wanted then requestRebuild() end
    return wanted
end

function M.Show() return setShown(true) end
function M.Hide() return setShown(false) end
function M.Toggle() return setShown(not visible) end
function M.IsShown() return visible and frame ~= nil and frame:IsShown() == true end
function M.GetRowCount() return usedRows end

local function resetPosition()
    if inCombat() then defer(resetPosition); return end
    local p = profile()
    p.point, p.relPoint, p.x, p.y = DEFAULTS.point, DEFAULTS.relPoint, DEFAULTS.x, DEFAULTS.y
    applyPosition()
end

local function onSetting(_, path)
    if type(path) ~= "string" then return end
    if path == "achievementTracker" or path:sub(1, 19) == "achievementTracker." then
        requestRebuild()
    elseif path == "modules.AchievementTracker" then
        if ns.IsModuleWanted("AchievementTracker") then
            readClientTracked()
            if #M.GetTracked() > 0 then setShown(true) end
        else
            setShown(false)
        end
    end
end

---------------------------------------------------------------------------
-- Lifecycle and options
---------------------------------------------------------------------------

function M:OnInitialize()
    local PQ = ns.PQ
    if PQ and PQ.commands then PQ.commands.achievements = function() return M.Toggle() end end
    if ns.Options and type(ns.Options.AddSection) == "function" then
        ns.Options.AddSection("achievementTracker", M.BuildOptions)
    end
end

function M:OnEnable()
    self:RegisterEvent("PLAYER_REGEN_ENABLED", function()
        runDeferred()
        -- Every combat request folds into this one rebuild.
        if needsRebuild then needsRebuild = false; M.Redraw() end
    end)
    self:RegisterMessage("PQ_SETTING_CHANGED", onSetting)
    local Compat = ns.Compat
    if Compat and type(Compat.RegisterEvent) == "function" then
        Compat.RegisterEvent(self, "ACHIEVEMENT_UPDATED", function() requestRebuild() end)
        Compat.RegisterEvent(self, "TRACKED_ACHIEVEMENT_LIST_CHANGED", function() requestRebuild() end)
    end
    readClientTracked()
    trim()
    if #M.GetTracked() > 0 then setShown(true) end
    requestRebuild()
end

function M:OnDisable()
    if frame then frame:Hide() end
    visible = false
end

function M.OnProfileChanged()
    if inCombat() then defer(M.OnProfileChanged); return end
    applyPosition()
    trim()
    requestRebuild()
end

function M.BuildOptions()
    local function off() return not ns.IsModuleWanted("AchievementTracker") end
    return {
        type = "group", order = 4.3, name = L["Achievement tracker"], args = {
            enabled = { type = "toggle", order = 1, width = "full", name = L["Track achievements"],
                get = function() return ns.IsModuleWanted("AchievementTracker") end,
                set = function(_, value)
                    local Options = ns.Options
                    if Options and Options.Set then
                        Options.Set("modules.AchievementTracker", value and true or false)
                    end
                end },
            maxTracked = { type = "range", order = 2, name = L["Maximum tracked"], min = 1, max = 10,
                step = 1, disabled = off, desc = L["Never more than the client can hold."],
                get = function() return tonumber(setting("maxTracked")) or 10 end,
                set = function(_, value) setSetting("maxTracked", value) end },
            showProgress = { type = "toggle", order = 3, width = "full", name = L["Show progress"],
                disabled = off, desc = L["Add the completed criteria count beside each achievement."],
                get = function() return setting("showProgress") ~= false end,
                set = function(_, value) setSetting("showProgress", value and true or false) end },
            toggle = { type = "execute", order = 4, name = L["Show / hide achievements"],
                func = function() M.Toggle() end },
            resetPosition = { type = "execute", order = 5, name = L["Reset the achievement position"],
                func = function() resetPosition() end },
        },
    }
end
