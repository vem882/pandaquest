-- Quest/AutoQuest.lua: opt-in automatic quest accept and turn-in.
--
-- This module never touches a combat, treasure, arena or PvP quest, never chooses between rewards,
-- and never acts on a quest giver the player has blocked. It only answers the harmless gossip/
-- detail/complete events; the database decides what is safe, and a per-minute budget decides how
-- much can happen in one burst. Everything is off until the player turns it on.
--
-- The module object comes from Core/Const.lua, which also lists this module in MODULE_ORDER and
-- OPTIONAL_MODULES: Core/Init.lua enables or disables us with the profile switch, and OnDisable
-- drops every event registration.
local _, ns = ...
local L = ns.L
local M = ns.PQ:GetModule("AutoQuest")
ns.AutoQuest = M

local Const = ns.Const
local G = _G
local type, pairs, tonumber, tostring, pcall = type, pairs, tonumber, tostring, pcall
local format, gmatch = string.format, string.gmatch
local tremove, concat = table.remove, table.concat

-- T is an index, not a call: every label in this file reads T["Key"]. A plain function cannot be
-- indexed, so T is a table that resolves unknown keys through the locale (and falls back to the key).
local T = setmetatable({}, { __index = function(_, key)
    return (L and L[key]) or key
end })

local KIND_LABEL = { normal = "Normal", dungeon = "Dungeon", group = "Group", event = "Event" }

---------------------------------------------------------------------------
-- Settings (lazily defaulted: Const.lua is owned centrally)
---------------------------------------------------------------------------

-- Everything starts off: the module switch, the two action kinds and every quest kind. Nothing is
-- automated until the player opts in to the feature AND to the kind of quest on offer.
local DEFAULTS = {
    enabled = false,
    accept = false,
    turnin = false,
    kinds = { normal = true, dungeon = false, group = false, event = false },
    maxPerMinute = 12,
    excludeDailies = true,
    allowList = "",           -- comma/space separated quest IDs that bypass the level rules
    denied = {},              -- npc key -> true, persisted in the profile
}

local function profileTable()
    local PQ = ns.PQ
    local profile = PQ and PQ.db and PQ.db.profile
    if type(profile) ~= "table" then return nil end
    if type(profile.autoQuest) ~= "table" then profile.autoQuest = {} end
    return profile.autoQuest
end

local function ensureDefaults()
    local d = profileTable()
    if not d then return end
    for key, value in pairs(DEFAULTS) do
        if d[key] == nil then
            d[key] = type(value) == "table" and {} or value
        end
    end
    if type(d.denied) ~= "table" then d.denied = {} end
    if type(d.kinds) ~= "table" then d.kinds = {} end
    for kind, value in pairs(DEFAULTS.kinds) do
        if d.kinds[kind] == nil then d.kinds[kind] = value end
    end
end

local function get(key)
    local d = profileTable()
    return d and d[key]
end

local function set(key, value)
    local d = profileTable()
    if not d then return false end
    d[key] = value
    local PQ = ns.PQ
    if PQ and PQ.SendMessage then PQ:SendMessage("PQ_SETTING_CHANGED", "autoQuest." .. key, value) end
    return true
end

local function deniedTable()
    local d = profileTable()
    if not d then return nil end
    if type(d.denied) ~= "table" then d.denied = {} end
    return d.denied
end

---------------------------------------------------------------------------
-- Session state
---------------------------------------------------------------------------

local actions = {}             -- timestamps of the last automation calls (one minute window)
local localDenied = {}         -- questID -> true, local deny-list (never persisted)
local allowIDs, allowText = nil, nil
local lastNPC, lastNPCName = nil, nil
local sweeping, sweepHandle = false, nil

local function now()
    return (G.GetTime and G.GetTime()) or 0
end

local function limit()
    local value = tonumber(get("maxPerMinute")) or DEFAULTS.maxPerMinute
    if value < 1 then value = 1 elseif value > 120 then value = 120 end
    return value
end

local function prune()
    local cut = now() - 60
    for i = #actions, 1, -1 do
        if (actions[i] or 0) < cut then tremove(actions, i) end
    end
end

local function takeAction()
    prune()
    if #actions >= limit() then return false end
    actions[#actions + 1] = now()
    return true
end

local function limitWarned()
    -- One message per burst, not one per event: a gossip frame can fire several times in a row.
    local text = format(T["AutoQuest: paused at %d actions per minute."], limit())
    if ns.Notify and type(ns.Notify.Show) == "function" then
        pcall(ns.Notify.Show, text, "info", false, "autoquest-limit")
    else
        ns.Log.Print("%s", text)
    end
end

local function notify(text, key)
    if ns.Notify and type(ns.Notify.Show) == "function" then
        pcall(ns.Notify.Show, text, "info", false, key)
    end
    ns.Log.Debug("AutoQuest", "%s", text)
end

--- A bounded, cooperative sweep of the rate-limit window. Uses ns.Thread so the work never
-- lands in one frame, and is cancelled with the rest of the threads when the addon disables.
local function scheduleSweep()
    local Thread = ns.Thread
    if not (Thread and type(Thread.Run) == "function" and type(Thread.Yield) == "function") then
        return
    end
    if sweeping then return end
    sweeping = true
    local ok, handle = pcall(Thread.Run, function()
        local cut = now() - 60
        for i = #actions, 1, -1 do
            if (actions[i] or 0) < cut then tremove(actions, i) end
            if i % 16 == 0 then Thread.Yield() end
        end
    end, { name = "AutoQuestSweep", pauseInCombat = false, onDone = function()
        sweeping, sweepHandle = false, nil
    end })
    if not ok then
        sweeping = false
        ns.Log.Error("AutoQuest", "sweep failed: %s", tostring(handle))
    else
        sweepHandle = handle
    end
end

---------------------------------------------------------------------------
-- Guarded game API access
---------------------------------------------------------------------------

-- Mutating Blizzard calls are protected in combat. We never override them, and this second check
-- means even a stale event queued from before the lockdown cannot reach one.
local function isProtected(fn)
    return fn == G.AcceptQuest or fn == G.CompleteQuest or fn == G.SelectQuestReward
        or fn == G.SelectGossipAvailableQuest or fn == G.SelectGossipActiveQuest
end

local function safeCall(fn, ...)
    if type(fn) ~= "function" then return false end
    if isProtected(fn) then
        local Compat = ns.Compat
        if type(Compat.InCombatLockdown) == "function" and Compat.InCombatLockdown() then
            return false
        end
    end
    local results = { pcall(fn, ...) }
    if not results[1] then return false end
    return true, unpack(results, 2, #results)
end

local function safeNumber(fn, ...)
    if type(fn) ~= "function" then return 0 end
    local ok, value = pcall(fn, ...)
    if not ok then return 0 end
    return tonumber(value) or 0
end

local function currentQuestID()
    local ok, id = safeCall(G.GetQuestID)
    if not ok then return nil end
    id = tonumber(id)
    if type(id) ~= "number" or id <= 0 then return nil end
    return id
end

local function choiceVisible()
    -- A real choice window (or more than one reward to pick from) means: do nothing at all.
    for _, name in ipairs({ "QuestChoiceFrame", "QuestRewardChoiceFrame" }) do
        local frame = G[name]
        if type(frame) == "table" then
            local shown = false
            if type(frame.IsShown) == "function" then shown = frame:IsShown() end
            if not shown and type(frame.IsVisible) == "function" then shown = frame:IsVisible() end
            if shown then return true end
        end
    end
    return safeNumber(G.GetNumQuestChoices) > 1
end

local function npcKey()
    local unit = "npc"
    if not (G.UnitExists and G.UnitExists(unit)) then unit = "target" end
    if not (G.UnitExists and G.UnitExists(unit)) then return nil end
    local Compat = ns.Compat
    local guid = G.UnitGUID and Compat.Plain and Compat.Plain(G.UnitGUID(unit)) or nil
    local name = G.UnitName and Compat.Plain and Compat.Plain(G.UnitName(unit)) or nil
    lastNPCName = type(name) == "string" and name or nil
    if type(guid) == "string" and guid ~= "" then return "guid:" .. guid end
    if lastNPCName then return "name:" .. lastNPCName end
    return nil
end

local function allowedIDs(textKey)
    local text = get(textKey)
    if type(text) ~= "string" then text = "" end
    if text == allowText then return allowIDs end
    allowText = text
    allowIDs = {}
    for id in gmatch(text, "%d+") do allowIDs[tonumber(id)] = true end
    return allowIDs
end

---------------------------------------------------------------------------
-- Eligibility
---------------------------------------------------------------------------

local function inBattleground()
    if type(G.UnitInBattleground) == "function" and G.UnitInBattleground("player") then return true end
    local PvP = G.C_PvP
    if type(PvP) == "table" and type(PvP.IsInBattleground) == "function" then
        local ok, inside = pcall(PvP.IsInBattleground)
        if ok and inside then return true end
    end
    return false
end

--- questAllowed(questID) -> bool, reason. Safety checks apply to allow-listed quests too.
local function questAllowed(id)
    if type(id) ~= "number" or id <= 0 then return false, "invalid" end
    -- Battlegrounds can offer player-shared quests; those and every other battleground offer are
    -- refused outright. This is also where combat, arena and PvP quests are kept out.
    if inBattleground() then return false, "battleground" end
    if localDenied[id] then return false, "denied" end
    local key = lastNPC
    local denied = deniedTable()
    if key and denied and denied[key] then return false, "npc" end

    local DB = ns.DB
    local Catalog = ns.QuestCatalog
    local Schema = ns.Schema
    local QF = Schema and Schema.questFlags
    local SF = Schema and Schema.specialFlags
    local band = ns.Compat and ns.Compat.Band64
    local function has(flags, mask)
        return type(flags) == "number" and type(mask) == "number" and band
            and band(flags, mask) ~= 0 or false
    end

    local field = DB and type(DB.GetQuestField) == "function" and DB.GetQuestField or nil
    local name, level, qflags, sflags, zone = nil, 0, 0, 0, nil
    if field then
        name = field(id, "name")
        level = tonumber(field(id, "questLevel")) or tonumber(field(id, "requiredLevel")) or 0
        qflags = tonumber(field(id, "questFlags")) or 0
        sflags = tonumber(field(id, "specialFlags")) or 0
        zone = tonumber(field(id, "zoneOrSort")) or nil
    end
    local record = Catalog and type(Catalog.Get) == "function" and Catalog.Get(id) or nil
    local kind = type(record) == "table" and record.kind or nil
    local tagID = DB and type(DB.GetQuestTagInfo) == "function" and DB.GetQuestTagInfo(id) or nil

    -- Combat, arena, PvP, treasure and player-shared quests are never automated.
    if kind == "pvp" or kind == "raid" then return false, "unsafe-kind" end
    if tagID == 41 or tagID == 62 then return false, "unsafe-tag" end
    if zone == -221 then return false, "treasure" end
    if has(qflags, QF and QF.SHARABLE) then return false, "shared" end
    local sortKey = Schema and Schema.sortKeys
    if sortKey and zone == sortKey.BATTLEGROUNDS then return false, "pvp" end

    local repeatable = has(qflags, QF and QF.DAILY) or has(qflags, QF and QF.WEEKLY)
        or has(qflags, QF and QF.MONTHLY) or has(sflags, SF and SF.REPEATABLE)
        or has(sflags, SF and SF.MONTHLY_RESET)
    local complete = type(ns.QuestLog.GetQuest) == "function" and ns.QuestLog.GetQuest(id) or nil
    if complete and tonumber(complete.frequency) and tonumber(complete.frequency) ~= 0 then
        repeatable = true
    end
    if repeatable and get("excludeDailies") ~= false then return false, "daily" end
    -- A repeatable quest is never automated even when dailies are allowed: the choice is the
    -- player's to make, and a repeat can be offered again in the same session.
    if repeatable then return false, "repeatable" end

    -- Per-kind opt-in. "normal" is the baseline; a dungeon, group or event offer needs its own
    -- switch. An unknown or unsafe classification fails closed.
    local questKind = kind or "normal"
    local kinds = type(get("kinds")) == "table" and get("kinds") or {}
    if kinds[questKind] ~= true then return false, "kind-off" end

    if allowedIDs("allowList")[id] then return true, "list" end
    if not (DB and type(DB.IsReady) == "function" and DB.IsReady()) then return false, "db-loading" end
    if type(name) ~= "string" or name == "" then return false, "unknown" end

    local playerLevel = nil
    if G.UnitLevel then
        local ok, value = pcall(G.UnitLevel, "player")
        if ok then playerLevel = tonumber(value) end
    end
    if not playerLevel or level <= 0 then return false, "no-level" end
    if level > playerLevel + 2 then return false, "high-level" end
    return true, "rules"
end

local function allowed(verb, id)
    local ok, reason = questAllowed(id)
    if not ok then
        ns.Log.Debug("AutoQuest", "skipping quest %s (%s): %s", tostring(id), verb, reason)
    end
    return ok
end

local function enabled()
    return get("enabled") == true and ns.IsModuleWanted("AutoQuest")
end

local function blockedByCombat()
    local Compat = ns.Compat
    if not Compat then return true end
    if type(Compat.InCombatLockdown) == "function" and Compat.InCombatLockdown() then return true end
    if type(Compat.IsInPetBattle) == "function" and Compat.IsInPetBattle() then return true end
    if type(Compat.UnitOnTaxi) == "function" and Compat.UnitOnTaxi("player") then return true end
    return false
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

local function onGossip()
    lastNPC = npcKey()
    if not enabled() or blockedByCombat() or choiceVisible() then return end
    -- Only a single, unambiguous quest offer is ever selected. A gossip frame with several
    -- quests, or one quest to hand in and another to accept, is left to the player.
    local available = safeNumber(G.GetNumGossipAvailableQuests)
    local active = safeNumber(G.GetNumGossipActiveQuests)
    if available + active ~= 1 then return end
    if not takeAction() then limitWarned() return end
    local ok = false
    if available == 1 then
        ok = safeCall(G.SelectGossipAvailableQuest, 1)
    elseif active == 1 then
        ok = safeCall(G.SelectGossipActiveQuest, 1)
    end
    if not ok then
        ns.Log.Debug("AutoQuest", "could not select the gossip quest")
    end
end

local function onDetail()
    if not enabled() or blockedByCombat() or choiceVisible() then return end
    if get("accept") == false then return end
    local id = currentQuestID()
    if not id or not allowed("accept", id) then return end
    local log = ns.QuestLog
    if type(log.IsOnQuest) == "function" and log.IsOnQuest(id) then return end
    if not takeAction() then limitWarned() return end
    if safeCall(G.AcceptQuest) then
        notify(format(T["AutoQuest: accepted %s."], ns.DB.GetQuestField(id, "name") or tostring(id)),
            "autoquest-accept")
    end
end

local function onComplete()
    if not enabled() or blockedByCombat() or choiceVisible() then return end
    if get("turnin") == false then return end
    local id = currentQuestID()
    if not id or not allowed("turnin", id) then return end
    if not takeAction() then limitWarned() return end
    if safeCall(G.CompleteQuest) then
        -- Zero choices completes at once; one choice can be taken blindly, more than one cannot.
        if safeNumber(G.GetNumQuestChoices) == 1 then safeCall(G.SelectQuestReward, 1) end
        notify(format(T["AutoQuest: turned in %s."], ns.DB.GetQuestField(id, "name") or tostring(id)),
            "autoquest-turnin")
    end
end

function M.OnEnable()
    ensureDefaults()
    local Compat = ns.Compat
    if type(Compat.RegisterEvent) == "function" then
        Compat.RegisterEvent(M, "GOSSIP_SHOW", onGossip)
        Compat.RegisterEvent(M, "QUEST_DETAIL", onDetail)
        Compat.RegisterEvent(M, "QUEST_COMPLETE", onComplete)
    else
        M:RegisterEvent("GOSSIP_SHOW", onGossip)
        M:RegisterEvent("QUEST_DETAIL", onDetail)
        M:RegisterEvent("QUEST_COMPLETE", onComplete)
    end
    if type(M.RegisterMessage) == "function" then
        M:RegisterMessage("PQ_SETTING_CHANGED", function(_, path)
            if type(path) == "string" and path:match("^autoQuest%.") then
                ensureDefaults()
                if path == "autoQuest.allowList" then allowIDs, allowText = nil, nil end
            end
        end)
    end
    scheduleSweep()
end

function M.OnDisable()
    if type(M.UnregisterAllEvents) == "function" then M:UnregisterAllEvents() end
    if type(M.UnregisterAllMessages) == "function" then M:UnregisterAllMessages() end
    if type(M.CancelAllTimers) == "function" then M:CancelAllTimers() end
    if sweepHandle and ns.Thread and type(ns.Thread.Cancel) == "function" then
        ns.Thread.Cancel(sweepHandle)
    end
    sweeping, sweepHandle = false, nil
end

function M.OnProfileChanged()
    ensureDefaults()
    allowIDs, allowText = nil, nil
end

---------------------------------------------------------------------------
-- Public controls and status
---------------------------------------------------------------------------

function M.EnableAutomation() set("enabled", true) end
function M.DisableAutomation() set("enabled", false) end
function M.ToggleAutomation() set("enabled", get("enabled") ~= true) end

function M.BlockCurrentNPC()
    local key = lastNPC or npcKey()
    if not key then
        ns.Log.Print(T["AutoQuest: no quest giver is open."])
        return false
    end
    local denied = deniedTable()
    if not denied then return false end
    denied[key] = true
    ns.Log.Print(T["AutoQuest: blocked %s."], lastNPCName or key)
    return true
end

function M.UnblockCurrentNPC()
    local key = lastNPC or npcKey()
    local denied = deniedTable()
    if not key or not denied[key] then return false end
    denied[key] = nil
    ns.Log.Print(T["AutoQuest: unblocked %s."], lastNPCName or key)
    return true
end

function M.DenyQuest(id)
    id = tonumber(id)
    if not id then return false end
    localDenied[id] = true
    return true
end

function M.AllowQuest(id)
    id = tonumber(id)
    if not id then return false end
    localDenied[id] = nil
    return true
end

--- OpenMenu(owner) -> "menu"|"chat"|nil. Every menu uses the addon's shared menu helper; on a
-- client without MenuUtil that helper prints the same actions to chat instead.
function M.OpenMenu(owner)
    local menu = {
        { text = Const.CHAT_PREFIX, isTitle = true, notCheckable = true },
        { text = T["Enable AutoQuest"], notCheckable = true, func = function() M.ToggleAutomation() end },
        { text = T["Accept quests"], notCheckable = true,
          func = function() set("accept", get("accept") ~= true) end },
        { text = T["Turn in quests"], notCheckable = true,
          func = function() set("turnin", get("turnin") ~= true) end },
        { text = T["Block this NPC"], notCheckable = true, func = function() M.BlockCurrentNPC() end },
        { text = T["Unblock this NPC"], notCheckable = true, func = function() M.UnblockCurrentNPC() end },
        { text = T["Show status"], notCheckable = true, func = function() M.PrintStatus() end },
    }
    local Arrow = ns.Arrow
    if Arrow and type(Arrow.ShowContextMenu) == "function" then
        return Arrow.ShowContextMenu(owner or G.UIParent, menu)
    end
    return nil
end

--- Status() -> an array of localized lines (also used by /pq autoquest status).
function M.Status()
    ensureDefaults()
    prune()
    local lines = {}
    local function add(fmt, ...) lines[#lines + 1] = format(fmt, ...) end
    add(T["AutoQuest: %s"], T[get("enabled") == true and "Enabled" or "Disabled"])
    add(T["Accept: %s, turn in: %s"], T[get("accept") ~= false and "Enabled" or "Disabled"],
        T[get("turnin") ~= false and "Enabled" or "Disabled"])
    add(T["Max actions per minute: %d (%d used)"], limit(), #actions)
    local kinds = type(get("kinds")) == "table" and get("kinds") or {}
    local enabledKinds = {}
    for _, kind in ipairs({ "normal", "dungeon", "group", "event" }) do
        if kinds[kind] == true then enabledKinds[#enabledKinds + 1] = T[KIND_LABEL[kind]] end
    end
    add(T["Quest kinds: %s"], #enabledKinds > 0 and concat(enabledKinds, ", ") or T["none"])
    local ids = allowedIDs("allowList")
    local allowedCount = 0
    for _ in pairs(ids) do allowedCount = allowedCount + 1 end
    local deniedCount = 0
    for _ in pairs(deniedTable() or {}) do deniedCount = deniedCount + 1 end
    local localCount = 0
    for _ in pairs(localDenied) do localCount = localCount + 1 end
    add(T["Allow-list: %d quests, blocked NPCs: %d, blocked quests: %d"],
        allowedCount, deniedCount, localCount)
    add(T["Last NPC: %s"], lastNPCName or T["none"])
    return lines
end

M.StatusLines = M.Status

function M.PrintStatus()
    for _, line in ipairs(M.Status()) do ns.Log.Print("%s", line) end
end

function M.ChatCommand(arg)
    local word = tostring(arg or ""):lower():match("^(%S+)") or ""
    if word == "on" then
        M.EnableAutomation()
    elseif word == "off" then
        M.DisableAutomation()
    elseif word == "deny" then
        M.BlockCurrentNPC()
    elseif word == "allow" then
        M.UnblockCurrentNPC()
    elseif word == "menu" then
        M.OpenMenu()
        return
    elseif word == "" or word == "status" then
        M.PrintStatus()
        return
    else
        ns.Log.Print(T["Usage: %s"], T["/pq autoquest on|off|status"])
        return
    end
    local state = T[get("enabled") == true and "Enabled" or "Disabled"]
    ns.Log.Print(T["AutoQuest: %s"], state)
end

---------------------------------------------------------------------------
-- Options section
---------------------------------------------------------------------------

local function addOptions()
    local Options = ns.Options
    if not (Options and type(Options.AddSection) == "function") then return end
    local function kindToggle(order, kind, name)
        return { type = "toggle", order = order, width = "full", name = name,
            desc = format(T["Allow automatic actions for %s quests."], T[KIND_LABEL[kind]]),
            get = function()
                local kinds = get("kinds")
                return type(kinds) == "table" and kinds[kind] == true
            end,
            set = function(_, v)
                local kinds = get("kinds")
                if type(kinds) ~= "table" then kinds = {}; set("kinds", kinds) end
                kinds[kind] = v and true or false
            end }
    end
    local function value(path) return Options.GetValue(path) end
    local function change(path, v) Options.Set(path, v) end
    Options.AddSection("AutoQuest", function()
        return {
            type = "group", order = 26, name = T["AutoQuest"],
            desc = T["Automatically accept and turn in ordinary quests. Off until you enable it."],
            args = {
                info = { type = "description", order = 0, fontSize = "medium",
                    name = T["Safe quests only: no combat, treasure, arena, PvP, dailies or reward choices. "
                        .. "A per-minute limit and the NPCs you block still apply."] },
                enabled = { type = "toggle", order = 1, width = "full", name = T["Enable AutoQuest"],
                    desc = T["Accept and turn in quests automatically."],
                    get = function() return get("enabled") == true end,
                    set = function(_, v) set("enabled", v and true or false) end },
                accept = { type = "toggle", order = 2, width = "full", name = T["Accept quests"],
                    get = function() return get("accept") == true end,
                    set = function(_, v) set("accept", v and true or false) end },
                turnin = { type = "toggle", order = 3, width = "full", name = T["Turn in quests"],
                    get = function() return get("turnin") == true end,
                    set = function(_, v) set("turnin", v and true or false) end },
                excludeDailies = { type = "toggle", order = 4, width = "full", name = T["Exclude dailies"],
                    desc = T["Never automate a daily, weekly or repeatable quest."],
                    get = function() return get("excludeDailies") ~= false end,
                    set = function(_, v) set("excludeDailies", v and true or false) end },
                normalKind = kindToggle(5, "normal", T["Normal quests"]),
                dungeonKind = kindToggle(6, "dungeon", T["Dungeon quests"]),
                groupKind = kindToggle(7, "group", T["Group quests"]),
                eventKind = kindToggle(8, "event", T["Event quests"]),
                maxPerMinute = { type = "range", order = 9, name = T["Max actions per minute"],
                    desc = T["Session safety limit for automatic quest actions."],
                    min = 1, max = 120, step = 1,
                    get = function() return limit() end,
                    set = function(_, v) set("maxPerMinute", tonumber(v) or DEFAULTS.maxPerMinute) end },
                allowList = { type = "input", order = 10, width = "full", name = T["Allowed quest IDs"],
                    desc = T["Quest IDs separated by commas or spaces; these skip the level rule."],
                    get = function() return tostring(value("autoQuest.allowList") or "") end,
                    set = function(_, v) change("autoQuest.allowList", tostring(v or "")) end },
                blockNPC = { type = "execute", order = 11, name = T["Block this NPC"],
                    desc = T["Never automate a quest giver you have blocked."],
                    func = function() M.BlockCurrentNPC() end },
                unblockNPC = { type = "execute", order = 12, name = T["Unblock this NPC"],
                    func = function() M.UnblockCurrentNPC() end },
                menu = { type = "execute", order = 13, name = T["Quick menu"],
                    func = function() M.OpenMenu() end },
                status = { type = "execute", order = 14, name = T["Show status"],
                    func = function() M.PrintStatus() end },
            },
        }
    end)
end

function M.OnInitialize()
    ensureDefaults()
    addOptions()
end
