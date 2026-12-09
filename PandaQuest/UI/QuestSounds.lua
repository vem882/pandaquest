-- UI/QuestSounds.lua: five distinct audio cues for the quest events that matter.
--
--   objective  an objective's counter advances
--   complete   a quest turns from unfinished to complete (or is turned in)
--   accepted   a quest enters the log
--   landmark   a landmark is shared by another player (PQ_LANDMARK_SHARED)
--   timer      a running quest timer reaches its warning threshold
--
-- The sounds are fixed ids from the game's own SOUNDKIT table, played only with PlaySound. No
-- media library is embedded and no file is downloaded or shipped: if the client will not play
-- one of these ids, the module is silent rather than reaching outside the addon.
--
-- PQ_QUESTLOG_CHANGED arrives in bursts, so one transition is played once per quest: a
-- per-quest memory of the last cue and a short window drop the duplicates. The complete/not
-- complete memory is seeded at login from the log and from ns.Notify.WasComplete, so a quest
-- that was already complete never plays its completion cue on the first scan.
local _, ns = ...
local L = ns.L

local M = ns.PQ:GetModule("QuestSounds")  -- an AceAddon module (Core/Const.lua)
ns.QuestSounds = M

local type, pairs, tonumber, tostring = type, pairs, tonumber, tostring

local DEDUPE = 0.75                -- seconds the same cue for the same quest is ignored
local TIMER_POLL = 1               -- seconds between low-timer checks
local DEFAULT_WARNING = 30         -- seconds left when a timer warns
local MAX_MEMORY = 256             -- bounded dedupe table
local MASTER = "Master"            -- the channel that follows the game's master volume
local FALLBACK_ID = 856            -- IG_MAINMENU_OPTION_CHECKBOX_ON: quiet, always available

local DEFAULTS = { enabled = true, inCombat = false, timerWarningAt = DEFAULT_WARNING }

-- Fixed sound ids. These are the classic-client ids; a sound that cannot play falls through to
-- FALLBACK_ID once, so a missing kit never throws and never reaches for an outside file.
local SOUNDS = {
    off    = { label = L["None"], id = nil },
    quest  = { label = L["Quest complete"], id = 878 },    -- IG_QUEST_LIST_COMPLETE
    tick   = { label = L["Soft tick"], id = 856 },         -- IG_MAINMENU_OPTION_CHECKBOX_ON
    open   = { label = L["Quest accepted"], id = 875 },    -- IG_QUEST_LIST_OPEN
    bell   = { label = L["Bell"], id = 8960 },             -- READY_CHECK
    alarm  = { label = L["Alarm"], id = 12889 },           -- ALARM_CLOCK_WARNING_3
}

local KIND_DEFAULTS = {
    objective = "tick", complete = "quest", accepted = "open", landmark = "bell", timer = "alarm",
}

local KIND_LABELS = {
    objective = L["Objective progress"], complete = L["Quest complete"],
    accepted = L["Quest accepted"], landmark = L["Landmark shared"], timer = L["Low timer warning"],
}

local CHOICES = { "off", "quest", "tick", "open", "bell", "alarm" }
local KINDS = { "objective", "complete", "accepted", "landmark", "timer" }

local wasComplete = {}             -- questID -> bool
local progress = {}                -- questID -> { sum, done, complete }
local played = {}                  -- key -> { kind, t }
local warned = {}                  -- timer key -> true while its warning has played
local enabled = false
local timerHandle = nil

local function now()
    local Compat = ns.Compat
    local ms = Compat and type(Compat.NowMs) == "function" and Compat.NowMs() or 0
    return (tonumber(ms) or 0) / 1000
end

local function settings()
    local PQ = ns.PQ
    local profile = PQ and PQ.db and PQ.db.profile
    return (profile and (profile.questSounds or profile.sounds)) or DEFAULTS
end

local function option(key)
    local value = settings()[key]
    if value == nil then return DEFAULTS[key] end
    return value
end

---------------------------------------------------------------------------
-- Playing
---------------------------------------------------------------------------

local function soundFor(kind)
    local p = settings()
    local sounds = p.sounds or p.sound or {}
    local value = sounds[kind]
    if value == nil then value = p[kind .. "Sound"] end
    if value == nil then value = p[kind] end
    if value == nil then value = KIND_DEFAULTS[kind] end
    return value
end

local function soundID(value)
    if type(value) == "number" then return value end
    if type(value) == "string" then
        local entry = SOUNDS[value]
        if entry then return entry.id end
        local numeric = tonumber(value)
        if numeric then return numeric end
    end
    return nil
end

local function play(id)
    if not id or id <= 0 or type(_G.PlaySound) ~= "function" then return false end
    local ok, willPlay = pcall(_G.PlaySound, id, MASTER)
    if ok and willPlay then return true end
    if id ~= FALLBACK_ID and type(_G.PlaySound) == "function" then
        local okFallback, fallbackPlayed = pcall(_G.PlaySound, FALLBACK_ID, MASTER)
        return okFallback and fallbackPlayed or false
    end
    return false
end

--- QuestSounds.Play(kind) -> bool played. Honours the switches; no per-quest dedupe, so an
-- options preview always makes a noise when the module is allowed to.
function M.Play(kind)
    if not enabled then return false end
    if type(kind) ~= "string" or not KIND_DEFAULTS[kind] then return false end
    local p = settings()
    if p.enabled == false or p.master == false or p.enable == false then return false end
    if ns.Compat.InCombatLockdown() and option("inCombat") ~= true then return false end
    local value = soundFor(kind)
    if value == false or value == "off" or value == "" then return false end
    local id = soundID(value) or soundID(KIND_DEFAULTS[kind])
    return play(id)
end

local function prune()
    local count = 0
    for _ in pairs(played) do count = count + 1 end
    if count < MAX_MEMORY then return end
    local t = now()
    for key, entry in pairs(played) do
        if t - entry.t > DEDUPE then played[key] = nil end
    end
end

local function playOnce(kind, key)
    local t = now()
    local last = played[key]
    if last and last.kind == kind and (t - last.t) < DEDUPE then return false end
    played[key] = { kind = kind, t = t }
    prune()
    return M.Play(kind)
end
M.PlayOnce = playOnce

---------------------------------------------------------------------------
-- Quest log transitions
---------------------------------------------------------------------------

local function signal(questID)
    local QL = ns.QuestLog
    local entry = QL and type(QL.GetQuest) == "function" and QL.GetQuest(questID)
    if not entry then return nil end
    local objs = entry.objectives or {}
    local sum, done = 0, 0
    for i = 1, #objs do
        sum = sum + (tonumber(objs[i].numFulfilled) or 0)
        if objs[i].finished then done = done + 1 end
    end
    return sum, done, entry.isComplete == 1
end

local function syncComplete()
    for key in pairs(wasComplete) do wasComplete[key] = nil end
    for key in pairs(progress) do progress[key] = nil end
    local QL = ns.QuestLog
    local all = QL and type(QL.GetAll) == "function" and QL.GetAll() or nil
    if type(all) ~= "table" then return end
    for questID in pairs(all) do
        local sum, done, complete = signal(questID)
        if sum then progress[questID] = { sum = sum, done = done, complete = complete } end
        local notifySays = ns.Notify and type(ns.Notify.WasComplete) == "function"
            and ns.Notify.WasComplete(questID)
        wasComplete[questID] = (complete or notifySays) and true or false
    end
end

function M.OnQuestLogChanged(_, changes)
    if type(changes) ~= "table" then return end
    if changes.initial then syncComplete() return end
    local choices = {}      -- questID -> the one cue this transition deserves

    local accepted = changes.accepted or {}
    for i = 1, #accepted do
        local id = accepted[i]
        local sum, done, complete = signal(id)
        progress[id] = sum and { sum = sum, done = done, complete = complete } or nil
        wasComplete[id] = complete and true or false
        if not complete then choices[id] = "accepted" end
    end
    local turnedIn = changes.turnedIn or {}
    for i = 1, #turnedIn do
        local id = turnedIn[i]
        progress[id] = nil
        wasComplete[id] = nil
        choices[id] = "complete"
    end
    local removed = changes.removed or {}
    for i = 1, #removed do
        progress[removed[i]] = nil
        wasComplete[removed[i]] = nil
    end
    local updated = changes.updated or {}
    for i = 1, #updated do
        local id = updated[i]
        local sum, done, complete = signal(id)
        if sum then
            local old = progress[id]
            if complete and not wasComplete[id] then
                wasComplete[id] = true
                choices[id] = "complete"
            elseif not complete then
                wasComplete[id] = false
                if old and (done > old.done or sum > old.sum) and not choices[id] then
                    choices[id] = "objective"
                end
            end
            progress[id] = { sum = sum, done = done, complete = complete }
        end
    end
    for id, kind in pairs(choices) do playOnce(kind, "quest:" .. tostring(id)) end
end

--- The Landmarks module sends PQ_LANDMARK_SHARED when another player's landmark arrives.
function M.OnLandmarkShared()
    playOnce("landmark", "landmark")
end

---------------------------------------------------------------------------
-- Running quest timers (optional: the QuestTimers module may not be installed)
---------------------------------------------------------------------------

local function remaining(timer)
    if type(timer) ~= "table" then return nil end
    local value = timer.remaining or timer.timeLeft or timer.left or timer.secondsLeft
    if value == nil then
        local ends = timer.expiresAt or timer.endsAt or timer.endTime
        if ends then value = tonumber(ends) - now() end
    end
    value = tonumber(value)
    if value and ns.Compat.Plain then value = ns.Compat.Plain(value) end
    return value
end

local function checkTimers()
    local T = ns.QuestTimers
    if not (T and type(T.GetAll) == "function") then return end
    local ok, all = pcall(T.GetAll)
    if not ok or type(all) ~= "table" then return end
    local threshold = tonumber(option("timerWarningAt")) or DEFAULT_WARNING
    if threshold <= 0 then threshold = DEFAULT_WARNING end
    local low = {}
    for key, timer in pairs(all) do
        local id = (type(timer) == "table" and (timer.id or timer.questID or timer.key)) or key
        local left = remaining(timer)
        if left and left > 0 and left <= threshold then
            low[id] = true
            if not warned[id] then
                warned[id] = true
                playOnce("timer", "timer:" .. tostring(id))
            end
        end
    end
    for id in pairs(warned) do
        if not low[id] then warned[id] = nil end
    end
end

---------------------------------------------------------------------------
-- Lifecycle and public option description
---------------------------------------------------------------------------

M.KINDS = KINDS
M.SOUND_CHOICES = CHOICES
M.SOUND_LABELS = {}
M.KIND_LABELS = KIND_LABELS
M.DEFAULTS = DEFAULTS
for i = 1, #CHOICES do M.SOUND_LABELS[CHOICES[i]] = SOUNDS[CHOICES[i]].label end

M.OPTION_KEYS = { "enabled", "inCombat", "timerWarningAt", "sounds" }
M.OPTION_LABELS = {
    enabled = L["Sound effects"],
    inCombat = L["Play sounds in combat"],
    timerWarningAt = L["Timer warning threshold"],
    sounds = L["Sound for each event"],
}

function M.OnInitialize()
    syncComplete()
end

function M.OnEnable()
    enabled = true
    M:RegisterMessage("PQ_QUESTLOG_CHANGED", M.OnQuestLogChanged)
    M:RegisterMessage("PQ_LANDMARK_SHARED", M.OnLandmarkShared)
    local hasTimers = ns.QuestTimers and type(ns.QuestTimers.GetAll) == "function"
    if hasTimers and not timerHandle then
        local ok, handle = pcall(M.ScheduleRepeatingTimer, M, checkTimers, TIMER_POLL)
        if ok then timerHandle = handle end
    end
end

function M.OnDisable()
    enabled = false
    if timerHandle then
        pcall(M.CancelTimer, M, timerHandle)
        timerHandle = nil
    end
end

function M.Refresh()
    for key in pairs(played) do played[key] = nil end
    for key in pairs(warned) do warned[key] = nil end
    syncComplete()
end

function M.OnProfileChanged()
    M.Refresh()
end
