-- Quest/Timers.lua: countdowns for the game's quest timers, plus a small stopwatch of our own.
--
-- Nothing here invents a duration: a row exists only when the client reports a timer (GetQuestTimer,
-- C_QuestLog.GetQuestTimers or C_QuestLog.GetQuestTimeLeftMinutes). Between two client updates the
-- countdown is interpolated from GetTime, not guessed from a quest's database entry. The stopwatch
-- is a plain elapsed clock: no combat log, no sound, one movable frame and its own start/stop/reset.
-- Frame creation, anchoring and sizing wait until outside combat; combat requests are queued for
-- PLAYER_REGEN_ENABLED.
local _, ns = ...
local L = ns.L

local M = ns.PQ:GetModule("QuestTimers")
ns.QuestTimers = M

local DEFAULTS = {
    showTimers = true, warnAt = 30,
    point = "BOTTOMLEFT", relPoint = "BOTTOMLEFT", x = 24, y = 220,
    -- Appearance: every literal that used to be fixed in the frame builders is a profile value now,
    -- so the Settings window can change it and Reset Settings restores it.
    scale = 1, alpha = 0.8, width = 190, fontSize = 10, rowSpacing = 16, maxRows = 10,
    labelChars = 18,
    normalColor = { 0.843, 0.902, 1.0 },
    warnColor = { 1.0, 0.816, 0.373 },
    criticalColor = { 1.0, 0.420, 0.420 },
    backdropColor = { 0.05, 0.06, 0.08, 0.8 },
    stopwatch = { point = "CENTER", relPoint = "CENTER", x = 240, y = 180, elapsed = 0 },
    stopwatchScale = 1, stopwatchWidth = 150, stopwatchFontSize = 16,
}
ns.DEFAULTS.profile.questTimers = ns.DEFAULTS.profile.questTimers or DEFAULTS

local type, tonumber, pairs, format = type, tonumber, pairs, string.format
local floor, max, min = math.floor, math.max, math.min
local Log, Util = ns.Log, ns.Util
local timers = {}                       -- questID -> { questID, label, seconds, expiresAt, source }
local timerRows = {}
local timerFrame, timerTitle, stopFrame, stopText, stopButton
local visible, stopVisible = false, false
local running, startedAt, elapsed = false, 0, 0
local deferred, pendingRefresh, lastDraw = {}, false, 0
local generation, refreshHandle = 0, nil

-- Compat.NowMs is the addon's high resolution clock where the client offers one; both the countdown
-- interpolation and the stopwatch read it through this one helper (no GetTimePreciseSec anywhere).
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
    local p = PQ and PQ.db and PQ.db.profile and PQ.db.profile.questTimers
    return p or DEFAULTS
end

local function setting(key)
    local value = profile()[key]
    if value == nil then return DEFAULTS[key] end
    return value
end

local function numberSetting(key)
    return tonumber(setting(key)) or DEFAULTS[key]
end

local function colorSetting(key)
    local c = setting(key) or DEFAULTS[key]
    return c[1] or c.r or 0, c[2] or c.g or 0, c[3] or c.b or 0, c[4] or c.a or 1
end

local function colorCode(key)
    local r, g, b = colorSetting(key)
    local function byte(v) return floor(max(0, min(1, v)) * 255 + 0.5) end
    return format("|cff%02x%02x%02x", byte(r), byte(g), byte(b))
end

local function setFontSize(fontString, size)
    if not fontString then return end
    local font, _, flags = fontString:GetFont()
    if font then fontString:SetFont(font, size or 10, flags or "") end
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
        if not ok then Log.Error("QuestTimers", "deferred action failed: %s", tostring(err)) end
    end
end

local function setSetting(key, value)
    local Options = ns.Options
    local changed = Options and Options.Set and Options.Set("questTimers." .. key, value)
    if not changed then
        profile()[key] = value
        M.Refresh()
    end
end

-- Every client API is called through Compat's plain-value guard so a secret result from a restricted
-- client can never be compared, concatenated or put in a FontString.
local function plain(value)
    if ns.Compat and type(ns.Compat.Plain) == "function" then return ns.Compat.Plain(value) end
    return value
end

local function callAPI(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, result = pcall(fn, ...)
    if not ok then return nil end
    return plain(result)
end

---------------------------------------------------------------------------
-- Reading the timers
---------------------------------------------------------------------------

local function readTimers(into)
    local QuestLog = ns.QuestLog
    local all = QuestLog and type(QuestLog.GetAll) == "function" and QuestLog.GetAll() or {}
    local api = _G.C_QuestLog
    local clock = now()
    for id, entry in pairs(all) do
        if type(id) == "number" then
            local listOfTimers = callAPI(api and api.GetQuestTimers, id)
            local seconds = type(listOfTimers) == "table" and tonumber(listOfTimers[1]) or nil
            if not seconds then seconds = tonumber(callAPI(_G.GetQuestTimer, id)) end
            local minutes = tonumber(callAPI(api and api.GetQuestTimeLeftMinutes, id))
            local total = seconds and (seconds > 0 and seconds or nil) or nil
            local source = "timer"
            if not total and minutes and minutes > 0 then
                total, source = minutes * 60, "minutes"
            end
            if total then
                local previous = into[id]
                local expires = (previous and previous.seconds == total and previous.expiresAt)
                    or (clock + total)
                local label = (ns.DB and type(ns.DB.GetQuestName) == "function" and ns.DB.GetQuestName(id))
                    or entry.title or tostring(id)
                into[id] = { questID = id, label = label, seconds = total, expiresAt = expires,
                    source = source }
            end
        end
    end
end

local function remaining(entry)
    if not entry then return nil end
    if tonumber(entry.expiresAt) then return max(0, entry.expiresAt - now()) end
    return tonumber(entry.seconds) or 0
end

--- QuestTimers.Get(questID) -> { questID, label, seconds, source } | nil. `seconds` is the live
-- remainder, so another module can show the same number the rows show.
function M.Get(questID)
    local entry = timers[tonumber(questID) or -1]
    if not entry then return nil end
    return { questID = entry.questID, label = entry.label, seconds = remaining(entry),
        source = entry.source }
end

--- QuestTimers.GetAll() -> { [questID] = entry }, a fresh table for other modules to keep or sort.
function M.GetAll()
    local out = {}
    for id in pairs(timers) do out[id] = M.Get(id) end
    return out
end

local function colored(seconds, text)
    local warn = numberSetting("warnAt")
    if seconds <= 10 then return colorCode("criticalColor") .. text .. "|r" end
    if seconds <= warn then return colorCode("warnColor") .. text .. "|r" end
    return colorCode("normalColor") .. text .. "|r"
end

---------------------------------------------------------------------------
-- The countdown frame
---------------------------------------------------------------------------

local function savePosition(frame, prefix)
    if not frame then return end
    local point, _, relPoint, x, y = frame:GetPoint(1)
    if not point then return end
    local p = profile()
    p[prefix .. "Point"], p[prefix .. "RelPoint"] = point, relPoint
    p[prefix .. "X"], p[prefix .. "Y"] = x, y
end

local function applyPosition(frame, prefix, defaultPoint, defaultRel, defaultX, defaultY)
    if not frame then return end
    local p = profile()
    local point = p[prefix .. "Point"] or defaultPoint
    frame:ClearAllPoints()
    frame:SetPoint(point, _G.UIParent, p[prefix .. "RelPoint"] or defaultRel or point,
        tonumber(p[prefix .. "X"]) or defaultX, tonumber(p[prefix .. "Y"]) or defaultY)
end

local function timerRow(index)
    local row = timerRows[index]
    if row then return row end
    row = timerFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row:SetJustifyH("LEFT")
    timerRows[index] = row
    return row
end

local function drawTimers()
    if not timerFrame then return end
    if setting("showTimers") == false or not visible then timerFrame:Hide(); return end
    local ids = {}
    for id in pairs(timers) do ids[#ids + 1] = id end
    table.sort(ids)
    local count, limitRows = 0, floor(numberSetting("maxRows"))
    local spacing = numberSetting("rowSpacing")
    for i = 1, #ids do
        local entry = M.Get(ids[i])
        if entry and entry.seconds > 0 then
            count = count + 1
            if count > limitRows then break end
            local row = timerRow(count)
            local label = Util and type(Util.Truncate) == "function"
                and Util.Truncate(entry.label, floor(numberSetting("labelChars"))) or entry.label
            local timeText = Util and type(Util.FormatTime) == "function"
                and Util.FormatTime(floor(entry.seconds)) or (floor(entry.seconds) .. " s")
            row:SetText(format("%s  %s", tostring(label), colored(entry.seconds, timeText)))
            row:SetPoint("TOPLEFT", timerFrame, "TOPLEFT", 6, -22 - (count - 1) * spacing)
            setFontSize(row, numberSetting("fontSize"))
            row:Show()
        end
    end
    for i = count + 1, #timerRows do timerRows[i]:Hide() end
    if timerTitle then
        timerTitle:SetText(L["Quest timers"])
        setFontSize(timerTitle, numberSetting("fontSize"))
    end
    timerFrame:SetHeight(max(28, 26 + count * spacing))
end

local function ensureTimerFrame()
    if timerFrame or not _G.CreateFrame then return timerFrame end
    if inCombat() then defer(ensureTimerFrame); return nil end
    timerFrame = _G.CreateFrame("Frame", "PandaQuestQuestTimers", _G.UIParent)
    if timerFrame.SetFrameStrata then timerFrame:SetFrameStrata("MEDIUM") end
    if timerFrame.SetClampedToScreen then timerFrame:SetClampedToScreen(true) end
    timerFrame:SetSize(numberSetting("width"), 28)
    timerFrame:SetScale(numberSetting("scale"))
    timerFrame:SetMovable(true)
    timerFrame:EnableMouse(true)
    if timerFrame.RegisterForDrag then timerFrame:RegisterForDrag("LeftButton") end
    local background = timerFrame:CreateTexture(nil, "BACKGROUND")
    background:SetAllPoints(timerFrame)
    background:SetTexture("Interface\\ChatFrame\\ChatFrameBackground")
    background:SetVertexColor(colorSetting("backdropColor"))
    timerFrame.bg = background
    timerTitle = timerFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    timerTitle:SetPoint("TOPLEFT", timerFrame, "TOPLEFT", 6, -4)
    timerTitle:SetText(L["Quest timers"])
    setFontSize(timerTitle, numberSetting("fontSize"))
    timerFrame:SetScript("OnDragStart", function(self)
        if inCombat() then return end
        self:StartMoving()
    end)
    timerFrame:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        savePosition(timerFrame, "")
    end)
    timerFrame:SetScript("OnUpdate", function(_, delta)
        lastDraw = lastDraw + (tonumber(delta) or 0)
        if lastDraw < 0.2 then return end
        lastDraw = 0
        drawTimers()
    end)
    applyPosition(timerFrame, "", DEFAULTS.point, DEFAULTS.relPoint, DEFAULTS.x, DEFAULTS.y)
    timerFrame:Hide()
    M.timerFrame = timerFrame
    return timerFrame
end

local function setShown(state)
    local wanted = state and true or false
    if inCombat() then
        defer(function() setShown(wanted) end)
        return false
    end
    local frame = ensureTimerFrame()
    if not frame then return false end
    visible = wanted
    if wanted and setting("showTimers") ~= false then frame:Show() else frame:Hide() end
    drawTimers()
    return wanted
end

function M.Show() return setShown(true) end
function M.Hide() return setShown(false) end
function M.Toggle() return setShown(not visible) end
function M.IsShown() return visible and timerFrame ~= nil and timerFrame:IsShown() == true end

--- QuestTimers.Refresh(): re-read what the client reports. The scan is a Thread job so a burst of
-- QUEST_LOG_UPDATE events cannot stack full scans on the same frame.
function M.Refresh()
    if not ns.IsModuleWanted("QuestTimers") then M.Hide(); return end
    if inCombat() then pendingRefresh = true; return end
    generation = generation + 1
    local thisGeneration = generation
    local function job()
        local fresh = {}
        readTimers(fresh)
        ns.Thread.Yield()
        if thisGeneration ~= generation then return end
        for key in pairs(timers) do timers[key] = nil end
        for key, value in pairs(fresh) do timers[key] = value end
        drawTimers()
    end
    if ns.Thread and type(ns.Thread.Run) == "function" then
        if ns.Thread.IsRunning and ns.Thread.IsRunning(refreshHandle) then
            ns.Thread.Cancel(refreshHandle)
        end
        refreshHandle = ns.Thread.Run(job, { name = "QuestTimers.refresh" })
    else
        job()
    end
end

---------------------------------------------------------------------------
-- The stopwatch
---------------------------------------------------------------------------

local function stopwatchElapsed()
    local value = tonumber(elapsed) or 0
    if running then value = value + max(0, now() - startedAt) end
    return value
end

local function stopwatchText(seconds)
    local tenthsTotal = floor((tonumber(seconds) or 0) * 10 + 0.5)
    local tenths = tenthsTotal % 10
    local secondsTotal = floor(tenthsTotal / 10)
    return format("%02d:%02d.%d", floor(secondsTotal / 60), secondsTotal % 60, tenths)
end

local function drawStopwatch()
    if not stopText then return end
    stopText:SetText(stopwatchText(stopwatchElapsed()))
    if stopButton and stopButton.SetText then
        stopButton:SetText(running and L["Stop"] or L["Start"])
    end
end

local function ensureStopwatch()
    if stopFrame or not _G.CreateFrame then return stopFrame end
    if inCombat() then defer(ensureStopwatch); return nil end
    stopFrame = _G.CreateFrame("Frame", "PandaQuestStopwatch", _G.UIParent)
    if stopFrame.SetFrameStrata then stopFrame:SetFrameStrata("MEDIUM") end
    if stopFrame.SetClampedToScreen then stopFrame:SetClampedToScreen(true) end
    stopFrame:SetSize(numberSetting("stopwatchWidth"), 54)
    stopFrame:SetScale(numberSetting("stopwatchScale"))
    stopFrame:SetMovable(true)
    stopFrame:EnableMouse(true)
    if stopFrame.RegisterForDrag then stopFrame:RegisterForDrag("LeftButton") end
    local background = stopFrame:CreateTexture(nil, "BACKGROUND")
    background:SetAllPoints(stopFrame)
    background:SetTexture("Interface\\ChatFrame\\ChatFrameBackground")
    background:SetVertexColor(colorSetting("backdropColor"))
    stopFrame.bg = background
    local label = stopFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    label:SetPoint("TOPLEFT", stopFrame, "TOPLEFT", 6, -3)
    label:SetText(L["Stopwatch"])
    setFontSize(label, numberSetting("fontSize"))
    stopText = stopFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge")
    stopText:SetPoint("TOPLEFT", stopFrame, "TOPLEFT", 6, -17)
    setFontSize(stopText, numberSetting("stopwatchFontSize"))
    local function makeButton(name, text, x, action)
        local button = _G.CreateFrame("Button", nil, stopFrame)
        button:SetSize(40, 16)
        button:SetPoint("BOTTOMLEFT", stopFrame, "BOTTOMLEFT", x, 3)
        local buttonText = button:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        buttonText:SetPoint("CENTER", button, "CENTER", 0, 0)
        buttonText:SetText(text)
        setFontSize(buttonText, numberSetting("fontSize"))
        button:SetScript("OnClick", function()
            if action == "toggle" then
                if running then M.Stop() else M.Start() end
            elseif action == "reset" then M.Reset() end
        end)
        return button
    end
    stopButton = makeButton("start", L["Start"], 6, "toggle")
    makeButton("reset", L["Reset"], 50, "reset")
    stopFrame:SetScript("OnDragStart", function(self)
        if inCombat() then return end
        self:StartMoving()
    end)
    stopFrame:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local store = profile().stopwatch
        local point, _, relPoint, x, y = self:GetPoint(1)
        if not point then return end
        store.point, store.relPoint, store.x, store.y = point, relPoint, x, y
    end)
    stopFrame:SetScript("OnUpdate", drawStopwatch)
    local store = profile().stopwatch
    applyPosition(stopFrame, "stop", store.point or DEFAULTS.stopwatch.point,
        store.relPoint or DEFAULTS.stopwatch.relPoint, store.x or DEFAULTS.stopwatch.x,
        store.y or DEFAULTS.stopwatch.y)
    stopFrame:Hide()
    M.stopFrame = stopFrame
    return stopFrame
end

--- ApplyAppearance(): push every appearance setting into the frames that exist. Creation also reads
-- the settings, so this is only needed after a change; combat requests wait for the regen event.
function M.ApplyAppearance()
    if inCombat() then defer(M.ApplyAppearance); return end
    if timerFrame then
        timerFrame:SetScale(numberSetting("scale"))
        timerFrame:SetWidth(numberSetting("width"))
        if timerFrame.bg then timerFrame.bg:SetVertexColor(colorSetting("backdropColor")) end
        setFontSize(timerTitle, numberSetting("fontSize"))
    end
    for i = 1, #timerRows do setFontSize(timerRows[i], numberSetting("fontSize")) end
    if stopFrame then
        stopFrame:SetScale(numberSetting("stopwatchScale"))
        stopFrame:SetWidth(numberSetting("stopwatchWidth"))
        if stopFrame.bg then stopFrame.bg:SetVertexColor(colorSetting("backdropColor")) end
        setFontSize(stopText, numberSetting("stopwatchFontSize"))
    end
    drawTimers()
    drawStopwatch()
end

local function setStopwatchShown(state)
    local wanted = state and true or false
    if inCombat() then
        defer(function() setStopwatchShown(wanted) end)
        return false
    end
    local frame = ensureStopwatch()
    if not frame then return false end
    stopVisible = wanted
    if wanted then frame:Show(); drawStopwatch() else frame:Hide() end
    return wanted
end

--- QuestTimers.Start()/Stop()/Reset(): the stopwatch controls. Every protected action is deferred
-- until combat ends; the clock itself is plain GetTime arithmetic.
function M.Start()
    if inCombat() then defer(M.Start); return false end
    if running then return false end
    running, startedAt = true, now()
    drawStopwatch()
    return true
end

function M.Stop()
    if inCombat() then defer(M.Stop); return false end
    if not running then return false end
    elapsed = stopwatchElapsed()
    running = false
    drawStopwatch()
    return true
end

function M.Reset()
    if inCombat() then defer(M.Reset); return false end
    elapsed, startedAt = 0, now()
    drawStopwatch()
    return true
end

function M.GetElapsed()
    return stopwatchElapsed()
end

function M.IsRunning()
    return running
end

function M.ToggleStopwatch()
    if stopVisible then
        setStopwatchShown(false)
        M.Stop()
    else
        setStopwatchShown(true)
        M.Start()
    end
    return stopVisible
end

function M.ShowStopwatch() return setStopwatchShown(true) end
function M.HideStopwatch() return setStopwatchShown(false) end

local function resetPositions()
    if inCombat() then defer(resetPositions); return end
    local p = profile()
    p.point, p.relPoint, p.x, p.y = DEFAULTS.point, DEFAULTS.relPoint, DEFAULTS.x, DEFAULTS.y
    local store = p.stopwatch
    store.point, store.relPoint = DEFAULTS.stopwatch.point, DEFAULTS.stopwatch.relPoint
    store.x, store.y = DEFAULTS.stopwatch.x, DEFAULTS.stopwatch.y
    applyPosition(timerFrame, "", p.point, p.relPoint, p.x, p.y)
    applyPosition(stopFrame, "stop", store.point, store.relPoint, store.x, store.y)
end

---------------------------------------------------------------------------
-- Lifecycle and options
---------------------------------------------------------------------------

local function onSetting(_, path)
    if type(path) ~= "string" then return end
    if path == "questTimers" or path:sub(1, 12) == "questTimers." then
        M.ApplyAppearance()
        if setting("showTimers") == false then
            M.Hide()
        elseif ns.IsModuleWanted("QuestTimers") and not visible then
            M.Show()
        end
        M.Refresh()
    end
end

function M:OnInitialize()
    local PQ = ns.PQ
    if PQ and PQ.commands then PQ.commands.stopwatch = function() return M.ToggleStopwatch() end end
    if ns.Options and type(ns.Options.AddSection) == "function" then
        ns.Options.AddSection("questTimers", M.BuildOptions)
    end
end

function M:OnEnable()
    self:RegisterEvent("PLAYER_REGEN_ENABLED", function()
        runDeferred()
        if pendingRefresh then pendingRefresh = false; M.Refresh() end
    end)
    self:RegisterMessage("PQ_SETTING_CHANGED", onSetting)
    local Compat = ns.Compat
    if Compat and type(Compat.RegisterEvent) == "function" then
        Compat.RegisterEvent(self, "QUEST_TIMERS_UPDATED", function() M.Refresh() end)
        Compat.RegisterEvent(self, "C_QUEST_UPDATE_MESSAGE", function() M.Refresh() end)
        Compat.RegisterEvent(self, "QUEST_LOG_UPDATE", function() M.Refresh() end)
    end
    if setting("showTimers") ~= false then setShown(true) end
    M.ApplyAppearance()
    M.Refresh()
end

function M:OnDisable()
    if timerFrame then timerFrame:Hide() end
    if stopFrame then stopFrame:Hide() end
    visible, stopVisible = false, false
    if ns.Thread and ns.Thread.Cancel and ns.Thread.IsRunning and ns.Thread.IsRunning(refreshHandle) then
        ns.Thread.Cancel(refreshHandle)
    end
end

function M.OnProfileChanged()
    if inCombat() then defer(M.OnProfileChanged); return end
    applyPosition(timerFrame, "", setting("point"), setting("relPoint"), setting("x"), setting("y"))
    local store = profile().stopwatch
    applyPosition(stopFrame, "stop", store.point, store.relPoint, store.x, store.y)
    M.ApplyAppearance()
    M.Refresh()
end

function M.BuildOptions()
    local function off() return not ns.IsModuleWanted("QuestTimers") end
    local function range(order, key, name, desc, minValue, maxValue, step)
        return { type = "range", order = order, name = name, desc = desc, min = minValue,
            max = maxValue, step = step, disabled = off, arg = "questTimers." .. key,
            get = function() return numberSetting(key) end,
            set = function(_, value) setSetting(key, value) end }
    end
    local function color(order, key, name, desc)
        return { type = "color", order = order, name = name, desc = desc, disabled = off,
            arg = "questTimers." .. key,
            get = function() return colorSetting(key) end,
            set = function(_, r, g, b, a)
                -- A new table: Options.Set compares by reference, so mutating the old one would
                -- look like no change and no PQ_SETTING_CHANGED would reach ApplyAppearance.
                setSetting(key, { r, g, b, a })
            end }
    end
    return {
        type = "group", order = 4.2, name = L["Quest timers"], args = {
            enabled = { type = "toggle", order = 1, width = "full", name = L["Show quest timers"],
                get = function() return ns.IsModuleWanted("QuestTimers") end,
                set = function(_, value)
                    local Options = ns.Options
                    if Options and Options.Set then Options.Set("modules.QuestTimers", value and true or false) end
                end },
            showTimers = { type = "toggle", order = 2, width = "full", name = L["Show the timer rows"],
                disabled = off, arg = "questTimers.showTimers",
                get = function() return setting("showTimers") ~= false end,
                set = function(_, value) setSetting("showTimers", value and true or false) end },
            warnAt = { type = "range", order = 3, name = L["Warn at (seconds)"], min = 5, max = 60,
                step = 1, disabled = off, arg = "questTimers.warnAt",
                desc = L["The countdown turns yellow at this point and red at ten seconds."],
                get = function() return numberSetting("warnAt") end,
                set = function(_, value) setSetting("warnAt", value) end },
            timerPosition = { type = "execute", order = 4, name = L["Reset the timer position"],
                disabled = off, func = function() resetPositions() end },

            lookHeader = { type = "header", order = 10, name = L["Timer appearance"] },
            scale = range(11, "scale", L["Frame scale"], L["The size of the countdown frame."],
                0.6, 1.6, 0.05),
            width = range(12, "width", L["Frame width"], L["The width of the countdown frame."],
                120, 360, 2),
            alpha = range(13, "alpha", L["Frame opacity"], L["How see-through the frame is."],
                0.2, 1, 0.05),
            fontSize = range(14, "fontSize", L["Text size"], L["The size of the timer text."],
                8, 20, 1),
            rowSpacing = range(15, "rowSpacing", L["Row spacing"], L["The space between timer rows."],
                12, 30, 1),
            maxRows = range(16, "maxRows", L["Maximum rows"], L["How many timers can be shown at once."],
                1, 20, 1),
            labelChars = range(17, "labelChars", L["Name length"], L["How much of a quest name a row shows."],
                8, 40, 1),
            normalColor = color(18, "normalColor", L["Normal colour"], L["Colour when there is time left."]),
            warnColor = color(19, "warnColor", L["Warning colour"], L["Colour near the warning threshold."]),
            criticalColor = color(20, "criticalColor", L["Critical colour"], L["Colour in the last ten seconds."]),
            backdropColor = color(21, "backdropColor", L["Frame background"], L["The frame's background colour and opacity."]),

            stopHeader = { type = "header", order = 30, name = L["Stopwatch"] },
            stopwatch = { type = "execute", order = 31, name = L["Show / hide the stopwatch"],
                func = function() M.ToggleStopwatch() end },
            stopScale = range(32, "stopwatchScale", L["Stopwatch scale"],
                L["The size of the stopwatch frame."], 0.6, 2, 0.05),
            stopWidth = range(33, "stopwatchWidth", L["Stopwatch width"],
                L["The width of the stopwatch frame."], 100, 320, 2),
            stopFontSize = range(34, "stopwatchFontSize", L["Stopwatch text size"],
                L["The size of the stopwatch clock."], 10, 28, 1),
            stopPosition = { type = "execute", order = 35, name = L["Reset the stopwatch position"],
                func = function() resetPositions() end },
        },
    }
end
