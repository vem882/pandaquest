-- UI/Options.lua: the AceConfig-3.0 options table.
--
-- Every option addresses a settings key by path ("arrow.scale"); paths that start with "global."
-- live under db.global, the rest under db.profile. Setting one writes the value, fires
-- PQ_SETTING_CHANGED and calls the module that has to react, so nothing needs a reload.
local _, ns = ...
local L = ns.L

local Const, Log = ns.Const, ns.Log

local M = ns.PQ:GetModule("Options")   -- an AceAddon module (Core/Const.lua)
ns.Options = M

local type, pairs, ipairs, tonumber, tostring, format = type, pairs, ipairs, tonumber, tostring, string.format

local APP_NAME = "PandaQuest"

local options                       -- the built table (cached)
local blizFrame, blizCategory       -- AddToBlizOptions results
local registered = false
local sections = {}                 -- key -> function returning an AceConfig group (AddSection)

local function db()
    local PQ = ns.PQ
    return PQ and PQ.db
end

---------------------------------------------------------------------------
-- Path resolution
---------------------------------------------------------------------------

-- Resolves "arrow.scale" / "global.telemetry.enabled" to (table, lastKey).
local function resolve(path)
    local store = db()
    if not store or type(path) ~= "string" then return nil, nil end
    local globalPath = path:match("^global%.(.+)$")
    local node, rest
    if globalPath then
        node, rest = store.global, globalPath
    else
        node, rest = store.profile, path
    end
    if not node then return nil, nil end
    local last
    for part in rest:gmatch("[^%.]+") do
        if last then
            node = node[last]
            if type(node) ~= "table" then return nil, nil end
        end
        last = part
    end
    return node, last
end

function M.GetValue(path)
    local node, key = resolve(path)
    if not node then return nil end
    return node[key]
end

---------------------------------------------------------------------------
-- Appliers: what has to happen after a key changes
---------------------------------------------------------------------------

local function refreshArrow()
    if ns.Arrow and ns.Arrow.Refresh then ns.Arrow.Refresh() end
end

local function refreshPins()
    if ns.Pins and ns.Pins.Redraw then ns.Pins.Redraw() end
end

local function rebuildTargets()
    if ns.Targets and ns.Targets.Rebuild then ns.Targets.Rebuild("options") end
end

local function recalcAvailability()
    if ns.Availability and ns.Availability.Recalculate then ns.Availability.Recalculate("options") end
    rebuildTargets()
end

local function refreshTracker()
    if ns.Tracker and ns.Tracker.Refresh then ns.Tracker.Refresh() end
end

local function refreshMinimapButton()
    if ns.MinimapButton and ns.MinimapButton.Refresh then ns.MinimapButton.Refresh() end
end

-- path prefix -> applier. The longest matching prefix wins.
local APPLIERS = {
    ["units"] = function() refreshArrow(); refreshTracker() end,
    ["arrow"] = refreshArrow,
    ["nav.mode"] = function() if ns.Router and ns.Router.Update then ns.Router.Update(true) end end,
    ["nav.focusQuestID"] = function() if ns.Router and ns.Router.Update then ns.Router.Update(true) end end,
    ["nav"] = rebuildTargets,
    ["map.lowLevelQuests"] = recalcAvailability,
    ["map.showRepeatable"] = recalcAvailability,
    ["map.showDungeon"] = recalcAvailability,
    ["map.showRaid"] = recalcAvailability,
    ["map.showPvP"] = recalcAvailability,
    ["map.showPetBattle"] = recalcAvailability,
    ["map"] = refreshPins,
    -- A profession toggle changes which nodes exist, not just which pins are shown, so
    -- the per-map node lists are dropped before the pins are rebuilt.
    ["professions"] = function()
        if ns.Professions and ns.Professions.Redraw then ns.Professions.Redraw() else refreshPins() end
    end,
    ["tooltips"] = function() if ns.Tooltips and ns.Tooltips.InvalidateCache then ns.Tooltips.InvalidateCache() end end,
    -- The page reads its switches as it is drawn, so an open one is drawn again.
    ["browser"] = function() if ns.QuestBrowser and ns.QuestBrowser.Refresh then ns.QuestBrowser.Refresh() end end,
    ["tracker"] = refreshTracker,
    ["notify"] = function() end,
    ["minimapButton"] = refreshMinimapButton,
    ["debug.level"] = function() if Log.SetLevel then Log.SetLevel(M.GetValue("debug.level")) end end,
    ["debug"] = refreshArrow,
    ["global.telemetry"] = function()
        if ns.Telemetry and ns.Telemetry.ApplySettings then ns.Telemetry.ApplySettings() end
    end,
    ["global.telemetry.recordOwnAuctions"] = function()
        local extension = ns.AuctionExtension
        if extension and extension.ApplyOwnSettings then extension.ApplyOwnSettings() end
    end,
    -- The bar re-reads its own size and lock; the tooltip line reads its switch on every hover, so
    -- nothing has to be told about that one.
    ["flight"] = function()
        if ns.FlightBar and ns.FlightBar.ApplySettings then ns.FlightBar.ApplySettings() end
    end,
    -- The snapshot switch is read every time the window toggles, so only the bar has to
    -- be told - its size, its lock and its switch all live on a frame that is already built.
    ["archaeology"] = function()
        if ns.DigSiteBar and ns.DigSiteBar.Refresh then ns.DigSiteBar.Refresh() end
    end,
    -- The window's size and place (UI/MainWindow.lua).
    ["window"] = function() if ns.MainWindow and ns.MainWindow.ApplyGeometry then ns.MainWindow.ApplyGeometry() end end,
    -- Options > Modules: enable or disable the AceAddon modules to match (Core/Init.lua).
    ["modules"] = function() if ns.ApplyModuleStates then ns.ApplyModuleStates() end end,
}

local function applierFor(path)
    local best, bestLen = nil, -1
    for prefix, fn in pairs(APPLIERS) do
        if path == prefix or path:sub(1, #prefix + 1) == prefix .. "." then
            if #prefix > bestLen then best, bestLen = fn, #prefix end
        end
    end
    return best
end

--- Options.Set(path, value): writes a setting, fires PQ_SETTING_CHANGED and applies it.
function M.Set(path, value)
    local node, key = resolve(path)
    if not node then return false end
    if node[key] == value then return false end
    node[key] = value
    local PQ = ns.PQ
    if PQ and PQ.SendMessage then PQ:SendMessage("PQ_SETTING_CHANGED", path, value) end
    local apply = applierFor(path)
    if apply then
        local ok, err = pcall(apply)
        if not ok then Log.Error("Options", "applying %s failed: %s", path, tostring(err)) end
    end
    return true
end

---------------------------------------------------------------------------
-- AceConfig get/set (info.arg holds the path)
---------------------------------------------------------------------------

local function get(info)
    return M.GetValue(info.arg)
end

local function set(info, value)
    M.Set(info.arg, value)
end

-- Quest ID input: "" / "0" clears the focus.
local function getFocus(info)
    local value = M.GetValue(info.arg)
    return value and tostring(value) or ""
end

local function setFocus(info, value)
    local id = tonumber(value)
    if id == 0 then id = nil end
    M.Set(info.arg, id)
end

local function toggle(order, name, desc, path, extra)
    local option = { type = "toggle", order = order, name = name, desc = desc, arg = path,
                     get = get, set = set, width = "full" }
    if extra then for k, v in pairs(extra) do option[k] = v end end
    return option
end

local function range(order, name, desc, path, minValue, maxValue, step, extra)
    local option = { type = "range", order = order, name = name, desc = desc, arg = path,
                     min = minValue, max = maxValue, step = step, get = get, set = set }
    if extra then for k, v in pairs(extra) do option[k] = v end end
    return option
end

local function header(order, name)
    return { type = "header", order = order, name = name }
end

---------------------------------------------------------------------------
-- The table
---------------------------------------------------------------------------

-- The chat command a button stands for: the same function, so the two can never disagree.
local function command(order, name, desc, verb, argument)
    return { type = "execute", order = order, name = name, desc = desc,
        func = function()
            local PQ = ns.PQ
            local fn = PQ and PQ.commands and PQ.commands[verb]
            if fn then fn(argument or "") end
        end }
end

-- Languages: the English name first, because the native one needs a font the client may not
-- have loaded for it; the native name is there for the player who reads it.
local LANGUAGE_ORDER = { "auto", "enUS", "deDE", "esES", "esMX", "fiFI", "frFR", "itIT", "koKR", "ptBR", "ruRU", "zhCN", "zhTW" }
local function languageValues()
    return {
        auto = L["Automatic (game language)"],
        enUS = "English", deDE = "German (Deutsch)", esES = "Spanish, Spain (Espa\195\177ol)",
        esMX = "Spanish, Latin America (Espa\195\177ol)", fiFI = "Finnish (Suomi)", frFR = "French (Fran\195\167ais)",
        itIT = "Italian (Italiano)", koKR = "Korean (\237\149\156\234\181\173\236\150\180)",
        ptBR = "Portuguese, Brazil (Portugu\195\170s)", ruRU = "Russian (\208\160\209\131\209\129\209\129\208\186\208\184\208\185)",
        zhCN = "Chinese, Simplified (\231\174\128\228\189\147\228\184\173\230\150\135)",
        zhTW = "Chinese, Traditional (\231\185\129\233\171\148\228\184\173\230\150\135)",
    }
end

-- Options > Modules: one switch per optional module (ns.OPTIONAL_MODULES), in that order. The name
-- and the line under it say what the player loses, in their words, not the module's.
local MODULE_TEXT = {
    Arrow = { L["Navigation arrow"], L["The arrow that points to your next quest objective."] },
    Pins = { L["Map and minimap pins"], L["Quest pins and gathering nodes on the world map and the minimap."] },
    Tooltips = { L["Quest info in tooltips"], L["Which quests an NPC or an item belongs to, on its tooltip."] },
    QuestMobs = { L["Quest mobs"], L["Marks the NPCs your unfinished quests need you to kill, on their nameplates and tooltips."] },
    Respawn = { L["Respawn timers"], L["Times how long mobs and nodes take to come back, and fades them until they do."] },
    Professions = { L["Gathering nodes"], L["Ore, herbs, fishing pools, chests and rare spawns on the maps."] },
    Tracker = { L["Quest tracker additions"], L["Distances and target buttons in the Blizzard quest tracker."] },
    Notify = { L["Notifications"], L["The short messages in the middle of the screen."] },
    DigSiteBar = { L["Dig site progress bar"], L["The archaeology bar that fills while you survey a dig site."] },
    RecipeScanner = { L["Recipe reader"], L["Reads your recipes when you open a profession window."] },
    Archaeology = { L["Archaeology reader"], L["Reads your archaeology races and artifacts when you open the archaeology window."] },
    Telemetry = { L["Quest data recording"], L["Records quest data for the community routes, once you have agreed to share it."] },
    CharacterSheet = { L["Gear recording"], L["Records your gear for the PandaQuest portal, together with the quest data."] },
}

local function moduleArgs()
    local args = {
        info = { type = "description", order = 0, fontSize = "medium",
            name = L["Switch a part of PandaQuest off completely: it stops listening to the game and shows nothing. "
                .. "The parts not listed here always run."] },
    }
    for index, name in ipairs(ns.OPTIONAL_MODULES or {}) do
        local text = MODULE_TEXT[name] or { name, nil }
        args[name] = toggle(index, text[1], text[2], "modules." .. name, {
            get = function() return ns.IsModuleWanted(name) end,
            set = function(_, value) M.Set("modules." .. name, value and true or false) end,
        })
    end
    return args
end

---------------------------------------------------------------------------
-- What used to be a chat command only: moving frames, hidden quests, status, dumps
---------------------------------------------------------------------------

-- The three frames a player can drag. Unlocking shows the two bars for a moment so they can be
-- found; the arrow is on screen whenever it has somewhere to point.
local FRAME_LOCKS = { "arrow.locked", "flight.barLocked", "archaeology.barLocked" }

local function framesUnlocked()
    for _, path in ipairs(FRAME_LOCKS) do
        if M.GetValue(path) ~= false then return false end
    end
    return true
end

local function unlockFrames(_, unlocked)
    for _, path in ipairs(FRAME_LOCKS) do M.Set(path, not unlocked) end
    if unlocked then
        if ns.FlightBar and ns.FlightBar.Preview then pcall(ns.FlightBar.Preview) end
        if ns.DigSiteBar and ns.DigSiteBar.Preview then pcall(ns.DigSiteBar.Preview) end
    end
end

local function resetPositions()
    for _, name in ipairs({ "Arrow", "FlightBar", "DigSiteBar" }) do
        local module = ns[name]
        if module and module.ResetPosition then pcall(module.ResetPosition) end
    end
    Log.Print("%s", L["The arrow, the flight bar and the dig site bar are back where they started."])
end

local function hiddenQuests()
    local store = db()
    return store and store.char and store.char.hiddenQuests or {}
end

local function questLabel(questID)
    local DB = ns.DB
    local name = DB and DB.GetQuestName and DB.GetQuestName(questID)
    return name and format("%s (%d)", name, questID) or tostring(questID)
end

local pickedHidden                 -- the quest chosen in Hidden quests, until it is shown again

local function hiddenValues()
    local values = {}
    for questID, hidden in pairs(hiddenQuests()) do
        if hidden then values[questID] = questLabel(questID) end
    end
    return values
end

local function hiddenList()
    local ids = {}
    for questID, hidden in pairs(hiddenQuests()) do
        if hidden then ids[#ids + 1] = questID end
    end
    table.sort(ids)
    if #ids == 0 then return L["No quest is hidden from the navigator."] end
    local lines = { format(L["%d quests are hidden from the navigator."], #ids) }
    for i = 1, math.min(#ids, 40) do lines[#lines + 1] = "  " .. questLabel(ids[i]) end
    if #ids > 40 then lines[#lines + 1] = format("  ... (%d)", #ids - 40) end
    return table.concat(lines, "\n")
end

local function showAllHidden()
    local PQ = ns.PQ
    local unhide = PQ and PQ.commands and PQ.commands.unhide
    local ids = {}
    for questID in pairs(hiddenQuests()) do ids[#ids + 1] = questID end
    for _, questID in ipairs(ids) do
        if unhide then unhide(tostring(questID)) else hiddenQuests()[questID] = nil end
    end
    pickedHidden = nil
end

local function statusText()
    local lines = {}
    for _, line in ipairs(ns.StatusLines and ns.StatusLines() or {}) do lines[#lines + 1] = line end
    local on, all = 0, 0
    for _, name in ipairs(ns.OPTIONAL_MODULES or {}) do
        all = all + 1
        if ns.IsModuleWanted(name) then on = on + 1 end
    end
    lines[#lines + 1] = format(L["Modules switched on: %d of %d"], on, all)
    lines[#lines + 1] = ""
    local Telemetry = ns.Telemetry
    for _, line in ipairs(Telemetry and Telemetry.GetStatusLines and Telemetry.GetStatusLines() or {}) do
        lines[#lines + 1] = line
    end
    return table.concat(lines, "\n")
end

local DUMP_KINDS = { quest = "quest", npc = "NPC", object = "object", item = "item" }
local dumpKind, dumpId = "quest", ""

local function commandList()
    local lines = { L["Every chat command still works, for macros. None of them is needed: everything is in these settings."], "" }
    for _, line in ipairs(ns.COMMAND_LINES or {}) do lines[#lines + 1] = L[line] end
    return table.concat(lines, "\n")
end

---------------------------------------------------------------------------
-- The main window's pages: Status, About & Help, Performance, Release notes, the window itself
---------------------------------------------------------------------------

local function syncStateText()
    local lines = {}
    local Telemetry, Community = ns.Telemetry, ns.Community
    local store = Telemetry and Telemetry.GetStore and Telemetry.GetStore()
    local ack = store and tonumber(store.ackUploadedThrough)
    if ack and ack > 0 and date then
        lines[#lines + 1] = format(L["Last upload the portal confirmed: %s"], date("%Y-%m-%d %H:%M", ack))
    else
        lines[#lines + 1] = L["No upload confirmed by the portal yet."]
    end
    if Telemetry and Telemetry.GetPendingSessionCount then
        lines[#lines + 1] = format(L["Sessions waiting to be uploaded: %d"], Telemetry.GetPendingSessionCount())
    end
    local fresh = Community and Community.GetFreshnessText and Community.GetFreshnessText()
    if fresh then lines[#lines + 1] = fresh end
    return table.concat(lines, "\n")
end

local function databaseText()
    local DB = ns.DB
    local meta = DB and DB.GetMeta and DB.GetMeta()
    local stats = DB and DB.GetStats and DB.GetStats()
    local counts = stats and stats.counts or {}
    local lines = {}
    if meta then
        lines[#lines + 1] = format(L["Database: %s, built %s"], tostring(meta.source or "?"), tostring(meta.built or "?"))
    end
    lines[#lines + 1] = format(L["%d quests, %d NPCs, %d objects, %d items"], counts.quests or 0, counts.npcs or 0,
        counts.objects or 0, counts.items or 0)
    return table.concat(lines, "\n")
end

-- Performance: what is cheap to ask for and needs no script profiling. Addon memory is the client's
-- own figure (UpdateAddOnMemoryUsage walks every addon, so it is asked only when the page is drawn).
local function memoryText()
    local update, usage = _G.UpdateAddOnMemoryUsage, _G.GetAddOnMemoryUsage
    if type(update) ~= "function" or type(usage) ~= "function" then return L["This client does not report addon memory."] end
    pcall(update)
    local ok, kb = pcall(usage, Const.ADDON_NAME)
    if not ok or type(kb) ~= "number" then return L["This client does not report addon memory."] end
    return format(L["Memory: %.1f MB"], kb / 1024)
end

--- M.ModuleRegistrations(name) -> events, messages, timers, buckets the module has registered now.
function M.ModuleRegistrations(name)
    local PQ = ns.PQ
    local module = PQ and PQ.GetModule and PQ:GetModule(name, true)
    if not module then return 0, 0, 0, 0 end
    local own = ns[name]
    local targets = { module }
    if own ~= module and type(own) == "table" then
        targets[#targets + 1] = own
        if type(own.listener) == "table" then targets[#targets + 1] = own.listener end
    end
    local AceEvent = LibStub("AceEvent-3.0", true)
    local AceTimer = LibStub("AceTimer-3.0", true)
    local AceBucket = LibStub("AceBucket-3.0", true)
    local events, messages, timers, buckets = 0, 0, 0, 0
    for _, target in ipairs(targets) do
        if AceEvent then
            for _, t in pairs(AceEvent.events.events) do if t[target] then events = events + 1 end end
            for _, t in pairs(AceEvent.messages.events) do if t[target] then messages = messages + 1 end end
        end
        if AceTimer then
            for _, timer in pairs(AceTimer.activeTimers) do if timer.object == target then timers = timers + 1 end end
        end
        if AceBucket then
            for _, bucket in pairs(AceBucket.buckets) do if bucket.object == target then buckets = buckets + 1 end end
        end
    end
    return events, messages, timers, buckets
end

local function modulesText()
    local PQ = ns.PQ
    local lines = {}
    local on, all = 0, 0
    for _, name in ipairs(ns.MODULE_ORDER or {}) do
        local module = PQ and PQ:GetModule(name, true)
        local enabled = module and module:IsEnabled()
        all = all + 1
        if enabled then on = on + 1 end
        local e, m, t, b = M.ModuleRegistrations(name)
        lines[#lines + 1] = format(L["%s: %s - %d events, %d messages, %d timers, %d buckets"], name,
            enabled and L["on"] or L["off"], e, m, t, b)
    end
    table.insert(lines, 1, format(L["Modules running: %d of %d"], on, all))
    return table.concat(lines, "\n")
end

local aboutGames = "PandaQuest is a quest helper and navigator for Mists of Pandaria Classic, "
    .. "Classic Era, TBC Anniversary, and WoW Forever."

local showCommands = false              -- About & Help: the Commands section, folded until asked for

local function releaseNotes()
    local args = {
        intro = { type = "description", order = 0,
            name = L["Highlights from recent versions. See changelog.txt in the addon's folder for the full list."] },
    }
    for index, release in ipairs(ns.ReleaseNotes or {}) do
        args["v" .. index] = { type = "header", order = index * 10, name = release.date and (release.version .. "  -  " .. release.date) or release.version }
        args["t" .. index] = { type = "description", order = index * 10 + 1,
            name = "- " .. table.concat(release.lines or {}, "\n- ") }
    end
    return args
end

--- The categories of the main window's Options tab, in order: each is a name, an icon from the game's own
-- icon set, and the option groups it shows (one sub-tab each when there are several). A group no category
-- names still appears, under Other, so nothing in the table can be lost from the window.
M.CATEGORIES = {
    { key = "navigation", name = L["Navigation"], icon = "Interface\\Icons\\INV_Misc_Map_01",
      groups = { "arrow", "nav", "tracker", "hidden", "questmobs" } },
    { key = "helpers", name = L["Quest helpers"], icon = "Interface\\Icons\\INV_Misc_Book_08",
      groups = { "questTracker", "achievementTracker", "journal", "notes", "landmarks",
                 "services", "stations", "dailyhubs", "iconOptions", "AutoQuest", "Diagnostics", "comms" } },
    { key = "timers", name = L["Quest timers"], icon = "Interface\\Icons\\INV_Misc_StopWatch_03",
      groups = { "questTimers" } },
    { key = "map", name = L["Map & Minimap"], icon = "Interface\\Icons\\INV_Misc_Map02", groups = { "map" } },
    { key = "tooltips", name = L["Tooltips"], icon = "Interface\\Icons\\INV_Misc_Note_01", groups = { "tooltips" } },
    { key = "flight", name = L["Flight"], icon = "Interface\\Icons\\Ability_Mount_Wyvern_01", groups = { "flight" } },
    { key = "gathering", name = L["Professions & Gathering"], icon = "Interface\\Icons\\Trade_Mining",
      groups = { "professions", "recipes", "archaeology" } },
    { key = "notify", name = L["Notifications"], icon = "Interface\\Icons\\INV_Scroll_03", groups = { "notify" } },
    { key = "privacy", name = L["Sync & Privacy"], icon = "Interface\\Icons\\INV_Misc_Key_03", groups = { "sync" } },
    { key = "appearance", name = L["Appearance"], icon = "Interface\\Icons\\Spell_Holy_MindVision",
      groups = { "window", "frames", "motion" } },
    { key = "language", name = L["Language & Units"], icon = "Interface\\Icons\\INV_Misc_Book_09", groups = { "general" } },
    { key = "modules", name = L["Modules"], icon = "Interface\\Icons\\INV_Misc_Gear_01", groups = { "modules" } },
    { key = "profiles", name = L["Profiles"], icon = "Interface\\Icons\\INV_Misc_Head_Human_01", groups = { "profiles" } },
    { key = "notes", name = L["Release notes"], icon = "Interface\\Icons\\INV_Scroll_05", groups = { "notes" } },
    -- About & Help is a sub-tab here, not a top-level tab: it is information, not a setting.
    { key = "advanced", name = L["Advanced"], icon = "Interface\\Icons\\Trade_Engineering",
      groups = { "advanced", "tools", "about" } },
}

--- The main window's top tabs that are pages of this table rather than option categories.
M.TAB_GROUPS = { status = "status", performance = "performance" }

--- Categories() -> M.CATEGORIES plus "Other" for a group no category names (and no tab is).
function M.Categories()
    local tbl = M.GetTable()
    local named = {}
    for _, category in ipairs(M.CATEGORIES) do
        for _, group in ipairs(category.groups) do named[group] = true end
    end
    for _, group in pairs(M.TAB_GROUPS) do named[group] = true end
    local list = {}
    for _, category in ipairs(M.CATEGORIES) do list[#list + 1] = category end
    local other = {}
    for key, option in pairs(tbl.args or {}) do
        if type(option) == "table" and option.type == "group" and not named[key] then other[#other + 1] = key end
    end
    if #other > 0 then
        table.sort(other)
        list[#list + 1] = { key = "other", name = L["Other"], icon = "Interface\\Icons\\INV_Misc_QuestionMark",
                            groups = other }
    end
    return list
end

--- DefaultFor(path) -> the AceDB default of a settings path ("arrow.scale", "global.telemetry.enabled").
function M.DefaultFor(path)
    if type(path) ~= "string" then return nil end
    local globalPath = path:match("^global%.(.+)$")
    local node = globalPath and ns.DEFAULTS.global or ns.DEFAULTS.profile
    for part in (globalPath or path):gmatch("[^%.]+") do
        if type(node) ~= "table" then return nil end
        node = node[part]
    end
    return node
end

local function copy(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for k, v in pairs(value) do out[k] = copy(v) end
    return out
end

--- ResetGroups(groupKeys) -> how many settings changed. Every option in those groups that stores a
-- settings path goes back to its default; an option that says how to reset itself (arg.resetValue) is
-- set to that. Nothing outside the groups is touched.
function M.ResetGroups(groupKeys)
    local tbl = M.GetTable()
    local changed = 0
    local function walk(args)
        for _, option in pairs(args or {}) do
            if type(option) == "table" then
                if option.type == "group" then
                    walk(option.args)
                elseif type(option.arg) == "string" and option.type ~= "execute" then
                    if M.Set(option.arg, copy(M.DefaultFor(option.arg))) then changed = changed + 1 end
                elseif type(option.arg) == "table" and option.arg.resetValue ~= nil and type(option.set) == "function" then
                    local before = type(option.get) == "function" and option.get({}) or nil
                    if before ~= option.arg.resetValue then
                        option.set({}, option.arg.resetValue)
                        changed = changed + 1
                    end
                end
            end
        end
    end
    for _, key in ipairs(groupKeys or {}) do
        local group = tbl.args and tbl.args[key]
        if type(group) == "table" then walk(group.args) end
    end
    local registry = LibStub and LibStub("AceConfigRegistry-3.0", true)
    if registry and registered then pcall(registry.NotifyChange, registry, APP_NAME) end
    return changed
end

local function buildTable()
    local privacy = L["Recorded when on: quests accepted and finished, objective progress, where on the map, your level, your guild name and rank, and how long it took."] -- luacheck: ignore 631 (localized text)
        .. " " .. L["Per character. Never chat, never other players' names. It stays on your computer unless you upload it with the PandaQuest app."]
    local tbl = {
        type = "group",
        name = format("%s %s", "PandaQuest", Const.VERSION),
        childGroups = "tab",
        args = {
            general = {
                type = "group", order = 1, name = L["General"], args = {
                    intro = { type = "description", order = 0, fontSize = "medium",
                        name = L["PandaQuest works out of the box. Everything below is optional."] },
                    units = { type = "select", order = 1, name = L["Distance units"],
                        desc = L["Metres are shown as '123 m', yards as '135 yd'."],
                        values = { meters = L["meters"], yards = L["yards"] },
                        arg = "units", get = get, set = set },
                    questieDB = { type = "select", order = 3, name = L["Quest database source"],
                        desc = L["Uses the QuestieDB addon, if it is installed and enabled, to complete "
                            .. "PandaQuest's own database. Takes effect after /reload."],
                        values = function()
                            local QuestieDB = ns.QuestieDB
                            return {
                                off = QuestieDB.GetModeLabel("off"),
                                gaps = QuestieDB.GetModeLabel("gaps"),
                                prefer = QuestieDB.GetModeLabel("prefer"),
                            }
                        end,
                        arg = "global.questieDB.mode", get = get, set = set },
                    -- The button's three switches live in profile.minimapButton, the table LibDBIcon
                    -- is handed: `hide`, `lock` and `showInCompartment` are LibDBIcon's own keys, so
                    -- every profile keeps its own button (UI/MinimapButton.lua).
                    minimapButton = toggle(2, L["Show minimap button"],
                        L["Left-click: browse all quests"] .. "\n" .. L["Shift-click: toggle the arrow"]
                            .. "\n" .. L["Right-click: open options"],
                        "minimapButton.hide", {
                            get = function() return not M.GetValue("minimapButton.hide") end,
                            set = function(_, value) M.Set("minimapButton.hide", not value) end,
                        }),
                    minimapLock = toggle(2.1, L["Lock the minimap button"],
                        L["A locked button cannot be dragged around the minimap."],
                        "minimapButton.lock", {
                            get = function() return M.GetValue("minimapButton.lock") and true or false end,
                            set = function(_, value) M.Set("minimapButton.lock", value and true or nil) end,
                        }),
                    -- Only on a client with an add-on compartment; 5.5.4 has none, so it is hidden.
                    minimapCompartment = toggle(2.2, L["Show in the add-on compartment"],
                        L["Adds PandaQuest to the add-on list under the minimap."],
                        "minimapButton.showInCompartment", {
                            get = function() return M.GetValue("minimapButton.showInCompartment") and true or false end,
                            set = function(_, value) M.Set("minimapButton.showInCompartment", value and true or nil) end,
                            hidden = function()
                                local Button = ns.MinimapButton
                                return not (Button and Button.IsCompartmentAvailable and Button.IsCompartmentAvailable())
                            end,
                        }),
                    browser = { type = "execute", order = 4, name = L["Open the quest browser"],
                        desc = L["Browse every quest in the database, with a page and a map for each."],
                        func = function() if ns.QuestBrowser and ns.QuestBrowser.Show then ns.QuestBrowser.Show() end end },
                    browserText = toggle(5, L["Quest text in the quest browser"],
                        L["What the quest giver says, under the objectives, as the PandaQuest portal read it off Wowhead."],
                        "browser.questText"),
                    browserRewards = toggle(6, L["Reward items and money in the quest browser"],
                        L["What a quest gives besides experience, as the PandaQuest portal read it off Wowhead."],
                        "browser.rewards"),
                    languageHeader = header(10, L["Language"]),
                    languageInfo = { type = "description", order = 11,
                        name = L["Choose the language of PandaQuest's texts. Automatic follows the game's language."] },
                    language = { type = "select", order = 12, name = L["Language"],
                        values = languageValues(), sorting = LANGUAGE_ORDER, arg = { resetValue = "auto" },
                        get = function()
                            local store = db()
                            return store and store.global and store.global.language or "auto"
                        end,
                        set = function(_, value)
                            local PQ = ns.PQ
                            if PQ and PQ.commands and PQ.commands.lang then PQ.commands.lang(value) end
                        end },
                    reload = { type = "execute", order = 13, name = L["Reload the interface"],
                        desc = L["Reloads the game's interface so a changed language applies everywhere."],
                        func = function() if ReloadUI then ReloadUI() end end },
                },
            },
            arrow = {
                type = "group", order = 2, name = L["Arrow"], args = {
                    enabled = toggle(1, L["Show the arrow"], L["Hide it to navigate by map pins only."], "arrow.enabled"),
                    locked = toggle(2, L["Lock the arrow in place"], L["When unlocked, drag the arrow to move it."], "arrow.locked"),
                    showText = toggle(3, L["Show quest text"], L["Quest name and the action to take under the arrow."], "arrow.showText"),
                    showETA = toggle(4, L["Show travel time"], L["Estimated time to the target at your current speed."], "arrow.showETA"),
                    showCommunity = toggle(5, L["Show community timings"],
                        L["Average completion time collected from other players, when available."],
                        "arrow.showCommunity"),
                    autoHideInInstance = toggle(6, L["Hide inside instances"],
                        L["The arrow cannot guide you inside a dungeon or raid."], "arrow.autoHideInInstance"),
                    arrivalFlash = toggle(7, L["Flash on arrival"], L["A short glow when you reach the target."], "arrow.arrivalFlash"),
                    lookHeader = header(10, L["Appearance"]),
                    scale = range(11, L["Size"], L["Arrow size relative to the default."], "arrow.scale", 0.5, 3, 0.05),
                    alpha = range(12, L["Opacity"], nil, "arrow.alpha", 0.1, 1, 0.05),
                    fontSize = range(13, L["Text size"], nil, "arrow.fontSize", 8, 24, 1),
                    reset = { type = "execute", order = 14, name = L["Reset position"],
                        desc = L["Moves the arrow back to the middle of the screen."],
                        func = function() if ns.Arrow and ns.Arrow.ResetPosition then ns.Arrow.ResetPosition() end end },
                },
            },
            nav = {
                type = "group", order = 3, name = L["Navigation"], args = {
                    mode = { type = "select", order = 1, name = L["Target selection"],
                        desc = L["Auto weighs priority and distance; Focused quest follows one quest."],
                        values = { auto = L["Auto"], quest = L["Focused quest"], nearest = L["Nearest"] },
                        arg = "nav.mode", get = get, set = set },
                    focusQuestID = { type = "input", order = 2, name = L["Focused quest ID"],
                        desc = L["Used by 'Focused quest'. Empty follows the quest you track in the log."],
                        arg = "nav.focusQuestID", get = getFocus, set = setFocus },
                    includeTurnIn = toggle(3, L["Route to turn-ins"],
                        L["Completed quests are routed back to their quest giver, and the Return marker is drawn over that NPC."
                            .. " Turn this off to hide the Return markers."], "nav.includeTurnIn"),
                    includeAvailable = toggle(4, L["Route to new quests"],
                        L["Nearby quests you could pick up are added to the route, and a pickup suggestion is drawn over the giver NPC."
                            .. " Turn this off to hide the quest-pickup suggestions."], "nav.includeAvailable"),
                    availableRadius = range(5, L["New quest radius"], L["How far away a pickup may be to be routed to (yards)."],
                        "nav.availableRadius", 100, 5000, 50),
                    maxAvailable = range(6, L["Maximum new quests"], L["How many pickups are routed at once."],
                        "nav.maxAvailable", 0, 20, 1),
                    arriveRadius = range(7, L["Arrival radius"], L["How close you must get before a target counts as reached (yards)."],
                        "nav.arriveRadius", 5, 100, 1),
                    tomtomHeader = header(10, L["TomTom"]),
                    tomtomMode = { type = "select", order = 11, name = L["TomTom waypoints"],
                        desc = L["Mirror sends the current target to TomTom as a waypoint."],
                        values = { off = L["Off"], mirror = L["Mirror current target"] },
                        arg = "nav.tomtomMode", get = get, set = set },
                },
            },
            map = {
                type = "group", order = 4, name = L["Map"], args = {
                    showObjectives = toggle(1, L["Show objective pins"], L["Where to go for the quests in your log."], "map.showObjectives"),
                    showTurnIn = toggle(2, L["Show turn-in pins"], L["Quest givers waiting for a completed quest."], "map.showTurnIn"),
                    showAvailable = toggle(3, L["Show available quest pins"], L["Quests you could pick up."], "map.showAvailable"),
                    showOnMinimap = toggle(4, L["Show pins on the minimap"], nil, "map.showOnMinimap"),
                    fadeMinimapEdge = toggle(5, L["Keep distant pins on the minimap edge"],
                        L["Off hides a pin as soon as it leaves the minimap."], "map.fadeMinimapEdge"),
                    clusterSpawns = toggle(6, L["Merge nearby spawns"],
                        L["One pin for a pack of mobs instead of a dozen."], "map.clusterSpawns"),
                    sizeHeader = header(10, L["Pin size"]),
                    iconScale = range(11, L["Map pin size"], nil, "map.iconScale", 0.5, 3, 0.05),
                    minimapIconScale = range(12, L["Minimap pin size"], nil, "map.minimapIconScale", 0.5, 3, 0.05),
                    nodeScale = range(13, L["Objective icon size"],
                        L["Change the size of quest objective icons."],
                        "map.nodeScale", 0.5, 3, 0.05),
                    minimapMaxNodes = range(14, L["Maximum minimap pins"],
                        L["When there are more, the ones nearest to you are kept."],
                        "map.minimapMaxNodes", 5, 300, 5),
                    minimapFade = range(15, L["Minimap edge fade"],
                        L["Pins fade and shrink past this much of the way to the minimap edge. 0 turns it off."],
                        "map.minimapFade", 0, 0.95, 0.05),
                    filterHeader = header(20, L["Which quests to show"]),
                    lowLevelQuests = toggle(21, L["Show low level quests"], L["Quests that are grey for your level."], "map.lowLevelQuests"),
                    showRepeatable = toggle(22, L["Show repeatable and daily quests"], nil, "map.showRepeatable"),
                    showDungeon = toggle(23, L["Show dungeon quests"], nil, "map.showDungeon"),
                    showRaid = toggle(24, L["Show raid quests"], nil, "map.showRaid"),
                    showPvP = toggle(25, L["Show PvP quests"], nil, "map.showPvP"),
                    showPetBattle = toggle(26, L["Show pet battle quests"], nil, "map.showPetBattle"),
                    currentObjectiveOnly = toggle(27, L["Show only the current objective"],
                        L["With the arrow pointing at an objective, only that objective's pins are drawn."],
                        "map.currentObjectiveOnly"),
                },
            },
            halo = {
                type = "group", order = 4.5, name = L["Objective halos"], args = {
                    info = { type = "description", order = 0,
                        name = L["Kill, loot and gathering targets carry a soft halo. The colour says which is which."] },
                    strength = range(1, L["Halo strength"],
                        L["How bright the halo is. 0 turns it off."], "halo.strength", 0, 1, 0.05),
                    duration = range(2, L["Halo pulse"],
                        L["Seconds for one gentle breath. 0 keeps the halo steady."], "halo.duration", 0, 8, 0.25),
                },
            },
            professions = {
                type = "group", order = 5, name = L["Gathering"], args = {
                    info = { type = "description", order = 0,
                        name = L["Ore, herbs, fishing pools, chests and rare spawns, drawn only where you or the community really found one."] },
                    enabled = toggle(1, L["Show gathering nodes"],
                        L["Turns the whole layer off, whatever the boxes below say."], "professions.enabled"),
                    kindHeader = header(5, L["Which nodes"]),
                    mining = toggle(6, L["Mining veins"],
                        L["Ore veins. Hidden when your Mining skill is too low, unless you show those too."],
                        "professions.mining"),
                    herbalism = toggle(7, L["Herbs"],
                        L["Herb spawns. Hidden when your Herbalism skill is too low, unless you show those too."],
                        "professions.herbalism"),
                    fishing = toggle(8, L["Fishing pools"],
                        L["Fishing pools on lakes, rivers and the coast."], "professions.fishing"),
                    chests = toggle(9, L["Chests and treasures"],
                        L["Chests and lockboxes in the world; no gathering skill filters these."],
                        "professions.chests"),
                    rares = toggle(10, L["Rare spawns"],
                        L["Rare creatures, at the places a rare was looted."], "professions.rares"),
                    filterHeader = header(15, L["Which of them you can gather"]),
                    onlyMyProfessions = toggle(16, L["Only my professions"],
                        L["A profession you have not learned contributes nothing at all."], "professions.onlyMyProfessions"),
                    showUngatherable = toggle(17, L["Show nodes above my skill"],
                        L["Drawn faded. Useful for planning where to level a gathering skill next."],
                        "professions.showUngatherable"),
                    respawnCountdown = toggle(18, L["Fade nodes and mobs until they respawn"],
                        L["A node you gathered or a mob you killed stays faint until its respawn timer says it is back."],
                        "professions.respawnCountdown"),
                    possibleLocations = toggle(19, L["Show possible gathering locations"],
                        L["Show faded database locations for ore, herbs and fishing pools alongside player sightings."],
                        "professions.possibleLocations"),
                },
            },
            tooltips = {
                type = "group", order = 6, name = L["Tooltips"], args = {
                    enabled = toggle(1, L["Add quest info to tooltips"],
                        L["Shows which quests an NPC or item starts, ends or counts towards."], "tooltips.enabled"),
                    showIds = toggle(2, L["Show quest IDs"], L["Useful when reporting missing data."], "tooltips.showIds"),
                    questRewards = toggle(3, L["Show quest rewards"],
                        L["Money, experience and items under a quest you can pick up, on NPCs and map pins."],
                        "tooltips.questRewards"),
                    npcTitles = toggle(4, L["Show NPC titles"],
                        L["The title under an NPC's name on map pins, such as <Innkeeper>."], "tooltips.npcTitles"),
                    itemSources = toggle(5, L["Show where items come from"],
                        L["On item tooltips: the creatures that drop it, where it is found and who sells it."],
                        "tooltips.itemSources"),
                },
            },
            tracker = {
                type = "group", order = 7, name = L["Tracker"], args = {
                    info = { type = "description", order = 0,
                        name = L["PandaQuest does not replace the Blizzard quest tracker; it only adds to it."] },
                    enhanceBlizzard = toggle(1, L["Enhance the Blizzard tracker"], nil, "tracker.enhanceBlizzard"),
                    showDistance = toggle(2, L["Show distance on tracked quests"], nil, "tracker.showDistance"),
                },
            },
            notify = {
                type = "group", order = 8, name = L["Notifications"], args = {
                    enabled = toggle(1, L["Show notifications"], L["A short message in the middle of the screen."], "notify.enabled"),
                    questComplete = toggle(2, L["Quest complete and turned in"], nil, "notify.questComplete"),
                    nextTarget = toggle(3, L["Next objective"], nil, "notify.nextTarget"),
                    sound = toggle(4, L["Play a sound"], nil, "notify.sound"),
                    test = { type = "execute", order = 10, name = L["Preview"],
                        func = function()
                            if ns.Notify and ns.Notify.Show then
                                ns.Notify.Show(L["PandaQuest is ready."], "info", true)
                            end
                        end },
                },
            },
            motion = {
                type = "group", order = 8, name = L["Animations"], args = {
                    info = { type = "description", order = 0,
                        name = L["Windows fade and settle, messages slide in, bars glide. Switch it off for a calmer interface."] },
                    enabled = toggle(1, L["Animations"], L["Turn all interface motion on or off."], "motion.enabled"),
                    speed = range(2, L["Animation speed"], L["1 is normal; 2 is twice as fast, 0.5 half as fast."],
                        "motion.speed", 0.5, 2, 0.25),
                },
            },
            sync = {
                type = "group", order = 9, name = L["Synchronisation and privacy"], args = {
                    info = { type = "description", order = 0, name = L["Optional. PandaQuest works fully without it, and never uploads anything itself."] },
                    privacy = { type = "description", order = 0.5, name = privacy },
                    consent = command(0.7, L["Ask the data sharing question"], nil, "consent"),
                    enabled = toggle(1, L["Record quest data"], nil, "global.telemetry.enabled"),
                    breadcrumbs = toggle(2, L["Record movement breadcrumbs"],
                        L["Occasional position samples that improve community routes."], "global.telemetry.breadcrumbs"),
                    breadcrumbInterval = range(3, L["Breadcrumb interval (seconds)"], nil,
                        "global.telemetry.breadcrumbInterval", 2, 60, 1),
                    maxSessions = range(4, L["Sessions to keep"], nil, "global.telemetry.maxSessions", 1, 200, 1),
                    maxEventsPerSession = range(5, L["Events per session"], nil,
                        "global.telemetry.maxEventsPerSession", 100, 50000, 100),
                },
            },
            -- On by default: reading a window the player has
            -- already opened costs them a fraction of a second and the realm nothing at all, and
            -- the only visible cost -- the list redrawing while the filters are off -- is over
            -- before it is noticed. The linked-window refusal is named here because it is the
            -- promise this switch is really making.
            recipes = {
                type = "group", order = 11, name = L["Professions"], args = {
                    info = { type = "description", order = 0,
                        name = L["PandaQuest reads an open profession window once and puts your filters and collapsed categories back."] },
                    scanOnOpen = toggle(1, L["Read my recipes when I open a profession"],
                        L["The recipes, their reagents and how hard each is for this character. Never a book opened from a link."],
                        "recipes.scanOnOpen"),
                },
            },
            -- The description says out loud what the two switches cannot do, because
            -- a player who turns them on and sees nothing at their first flight master would
            -- otherwise reasonably conclude the addon is broken.
            flight = {
                type = "group", order = 12, name = L["Flight master"], args = {
                    info = { type = "description", order = 0,
                        name = L["Times your own flights; until a route is flown twice, uses the portal's times (all players' or estimated)."] },
                    tooltipETA = toggle(1, L["Show the flight time at the flight master"],
                        L["One line in the destination's tooltip: the expected flight time and what it rests on."],
                        "flight.tooltipETA"),
                    confidence = toggle(7, L["Spell out measurement confidence"],
                        L["Adds a second tooltip line saying whether the time was measured or estimated, and labels a measured arrival clock."],
                        "flight.confidence"),
                    bar = toggle(2, L["Show the progress bar while flying"],
                        L["Progress, remaining time and arrival time. Marked estimated when nobody has measured the route."],
                        "flight.bar"),
                    barLocked = toggle(3, L["Lock the bar in place"],
                        L["Unlocked, it can be dragged with the left mouse button."], "flight.barLocked"),
                    barScale = range(4, L["Bar size"], nil, "flight.barScale", 0.5, 2, 0.05),
                    preview = { type = "execute", order = 5, name = L["Show me where it is"],
                        func = function() if ns.FlightBar then ns.FlightBar.PreviewWithReply() end end },
                    reset = { type = "execute", order = 6, name = L["Reset position"],
                        func = function() if ns.FlightBar then ns.FlightBar.ResetPosition() end end },
                },
            },
            -- Two unrelated things under one heading because they are one
            -- profession to the player: what PandaQuest writes down about their digging, and the
            -- progress bar Mists never shipped.
            archaeology = {
                type = "group", order = 12, name = L["Archaeology"], args = {
                    info = { type = "description", order = 0,
                        name = L["Mists never shipped a dig site progress bar. PandaQuest draws one from the events the game already sends."] },
                    snapshotOnOpen = toggle(1, L["Read my archaeology when I open the window"],
                        L["Your races, their keystone, your fragments and the artifacts you have. Only this character's own."],
                        "archaeology.snapshotOnOpen"),
                    barHeader = header(5, L["Dig site progress bar"]),
                    digSiteBar = toggle(6, L["Show the dig site progress bar"],
                        L["Appears when you survey and hides when you leave the dig site."], "archaeology.digSiteBar"),
                    barLocked = toggle(7, L["Lock the bar in place"],
                        L["Unlocked, it can be dragged with the left mouse button."], "archaeology.barLocked"),
                    barScale = range(8, L["Bar size"], nil, "archaeology.barScale", 0.5, 2, 0.05),
                    -- PreviewWithReply and not Preview: the button sits directly under the switch
                    -- that can refuse it and under the lock that can make its advice useless, and
                    -- it has to answer the way `/pq digsite` answers. One function, one answer.
                    show = { type = "execute", order = 9, name = L["Show me where it is"],
                        desc = L["Puts an empty bar on screen for a moment so you can find it, and drag it when it is unlocked."],
                        func = function()
                            if ns.DigSiteBar and ns.DigSiteBar.PreviewWithReply then ns.DigSiteBar.PreviewWithReply() end
                        end },
                    reset = { type = "execute", order = 10, name = L["Reset bar position"],
                        func = function() if ns.DigSiteBar and ns.DigSiteBar.ResetPosition then ns.DigSiteBar.ResetPosition() end end },
                },
            },
            tools = {
                type = "group", order = 19, name = L["Tools"], args = {
                    info = { type = "description", order = 0,
                        name = L["Everything the chat commands do, as buttons. Nothing here needs a command."] },
                    browser = { type = "execute", order = 1, name = L["Open the quest browser"],
                        desc = L["Browse every quest in the database, with a page and a map for each."],
                        func = function() if ns.QuestBrowser and ns.QuestBrowser.Show then ns.QuestBrowser.Show() end end },
                    navHeader = header(10, L["Navigation"]),
                    skip = command(11, L["Skip the current target"], L["Moves the arrow on to the next target."], "next"),
                    unpin = { type = "execute", order = 12, name = L["Stop following the pinned quest"],
                        desc = L["Clears the quest pinned with the focus setting or the map's right-click menu."],
                        func = function()
                            if ns.Router and ns.Router.SetManualTarget then ns.Router.SetManualTarget(nil) end
                        end },
                    reset = command(13, L["Reset arrow position and map pins"], nil, "reset"),
                    wowhead = command(14, L["Link to the current target's page"], nil, "wh"),
                    hiddenInfo = { type = "description", order = 15,
                        name = function()
                            local store = db()
                            local n = 0
                            for _ in pairs(store and store.char and store.char.hiddenQuests or {}) do n = n + 1 end
                            return format(L["%d quests are hidden from the navigator."], n)
                        end },
                    unhide = { type = "execute", order = 16, name = L["Show all hidden quests again"],
                        func = function()
                            local store = db()
                            if store and store.char then
                                for id in pairs(store.char.hiddenQuests or {}) do store.char.hiddenQuests[id] = nil end
                            end
                            if ns.Availability and ns.Availability.Recalculate then ns.Availability.Recalculate("hidden") end
                            if ns.Targets and ns.Targets.Rebuild then ns.Targets.Rebuild("hidden") end
                        end },
                    readHeader = header(20, L["Reading windows"]),
                    scanProfessions = command(21, L["Read my professions now"], L["Open the profession window first."],
                        "scan", "professions"),
                    scanArchaeology = command(22, L["Read my archaeology now"], L["Open the archaeology window first."],
                        "scan", "archaeology"),
                    recommend = command(23, L["Recommend a quest"], nil, "recommend"),
                    shareHeader = header(30, L["Synchronisation (optional)"]),
                    syncStatus = command(31, L["Show synchronisation status"], nil, "sync"),
                    consent = command(32, L["Ask the data sharing question"], nil, "consent"),
                    trace = command(33, L["Copy a trace export"], nil, "trace"),
                },
            },
            modules = {
                type = "group", order = 18, name = L["Modules"], args = moduleArgs(),
            },
            frames = {
                type = "group", order = 13, name = L["Moving frames"], args = {
                    info = { type = "description", order = 0,
                        name = L["The arrow, the flight bar and the dig site bar can be dragged where you want them while they are unlocked."] },
                    unlock = { type = "toggle", order = 1, width = "full", name = L["Unlock frames to move them"],
                        desc = L["Unlocks the arrow, the flight bar and the dig site bar, and shows the two bars for a moment so you can find them."],
                        get = framesUnlocked, set = unlockFrames },
                    reset = { type = "execute", order = 2, name = L["Reset positions"],
                        desc = L["Puts the arrow, the flight bar and the dig site bar back where they started."],
                        func = resetPositions },
                },
            },
            hidden = {
                type = "group", order = 14, name = L["Hidden quests"], args = {
                    list = { type = "description", order = 0, fontSize = "medium", name = hiddenList },
                    pick = { type = "select", order = 1, width = "double", name = L["Hidden quest"],
                        desc = L["A hidden quest is left out of the arrow's route and the map pins."],
                        values = hiddenValues,
                        get = function() return pickedHidden end,
                        set = function(_, value) pickedHidden = value end },
                    unhide = { type = "execute", order = 2, name = L["Show this quest again"],
                        disabled = function() return pickedHidden == nil end,
                        func = function()
                            local PQ = ns.PQ
                            if pickedHidden and PQ and PQ.commands and PQ.commands.unhide then
                                PQ.commands.unhide(tostring(pickedHidden))
                            end
                            pickedHidden = nil
                        end },
                    unhideAll = { type = "execute", order = 3, name = L["Show all hidden quests again"],
                        func = showAllHidden },
                },
            },
            status = {
                type = "group", order = 15, name = L["Status"], args = {
                    text = { type = "description", order = 0, fontSize = "medium", name = statusText },
                    syncHeader = header(5, L["Synchronisation"]),
                    sync = { type = "description", order = 6, name = syncStateText },
                    dbHeader = header(10, L["Database"]),
                    db = { type = "description", order = 11, name = databaseText },
                    refresh = { type = "execute", order = 20, name = L["Refresh"],
                        func = function() M.Rebuild() end },
                },
            },
            about = {
                type = "group", order = 16, name = L["About & Help"], args = {
                    what = { type = "description", order = 1, fontSize = "medium",
                        name = L[aboutGames] .. " "
                            .. L["An arrow to your next objective, quest pins on the map and minimap, gathering nodes with respawn timers."]
                            .. " " .. L["Flight times, archaeology and profession tools, and a page for every quest."] },
                    how = { type = "description", order = 2,
                        name = L["Type /pq to open this window. Quests lists every quest in the database; the gear opens Settings with every setting."]
                            .. " " .. L["Everything works without any of them."] },
                    siteHeader = header(10, L["The PandaQuest portal"]),
                    site = { type = "description", order = 11,
                        name = L["Quest pages, routes, the community data and the bug tracker are at https://pd.zroot.it"] },
                    siteLink = { type = "execute", order = 12, name = L["Copy the portal's address"],
                        func = function()
                            local Links = ns.Wowhead
                            if Links and Links.ShowCopyDialog then Links.ShowCopyDialog(Const.HUB_BASE or "https://pd.zroot.it/") end
                        end },
                    creditsHeader = header(20, L["Credits and licences"]),
                    credits = { type = "description", order = 21,
                        name = L["PandaQuest is free software under the GNU General Public License v3."] .. " "
                            .. L["The quest databases use data from Questie (GPLv3)."] .. " "
                            .. L["Embedded libraries keep their own licences: Ace3, LibStub, CallbackHandler, LibDataBroker, LibDBIcon, HereBeDragons."]
                            .. " " .. L["Inspired by Questie, pfQuest and TomTom; no code of theirs is copied."] },
                    commandsHeader = header(30, L["Commands"]),
                    showCommands = { type = "toggle", order = 31, width = "full", name = L["Show the chat commands"],
                        desc = L["Every chat command still works, for macros. None of them is needed."],
                        get = function() return showCommands end, set = function(_, v) showCommands = v and true or false end },
                    commands = { type = "description", order = 32, name = commandList,
                        hidden = function() return not showCommands end },
                },
            },
            performance = {
                type = "group", order = 17, name = L["Performance"], args = {
                    info = { type = "description", order = 0,
                        name = L["What PandaQuest costs right now. Nothing here measures CPU: that would need the game's script profiling."] },
                    memory = { type = "description", order = 1, fontSize = "medium", name = memoryText },
                    modulesHeader = header(5, L["Modules, events and timers"]),
                    modules = { type = "description", order = 6, name = modulesText },
                    refresh = { type = "execute", order = 10, name = L["Refresh"],
                        func = function() M.Rebuild() end },
                },
            },
            window = {
                type = "group", order = 12.5, name = L["Window"], args = {
                    scale = range(1, L["Window size"], L["The size of the PandaQuest window, on top of the game's own UI scale."],
                        "window.scale", 0.6, 1.4, 0.05),
                    reset = { type = "execute", order = 2, name = L["Reset the window"],
                        desc = L["Puts the PandaQuest window back in the middle of the screen at its first size."],
                        func = function() if ns.MainWindow and ns.MainWindow.ResetGeometry then ns.MainWindow.ResetGeometry() end end },
                },
            },
            notes = {
                type = "group", order = 25, name = L["Release notes"], args = releaseNotes(),
            },
            advanced = {
                type = "group", order = 20, name = L["Advanced"], args = {
                    level = { type = "select", order = 1, name = L["Log level"],
                        desc = L["How much PandaQuest prints to chat."],
                        values = { [0] = L["Errors"], [1] = L["Warnings"], [2] = L["Info"],
                                   [3] = L["Debug"], [4] = L["Trace"] },
                        arg = "debug.level", get = get, set = set },
                    arrowDebug = toggle(2, L["Arrow debug output"],
                        L["Prints the bearing values used by the arrow."], "debug.arrowDebug"),
                    resetPins = { type = "execute", order = 10, name = L["Redraw map pins"],
                        func = function() if ns.Pins and ns.Pins.Redraw then ns.Pins.Redraw(true) end end },
                    status = { type = "execute", order = 11, name = L["Print status to chat"],
                        func = function()
                            local PQ = ns.PQ
                            if PQ and PQ.commands and PQ.commands.status then PQ.commands.status("") end
                        end },
                    dumpHeader = header(20, L["Database entry"]),
                    dumpKind = { type = "select", order = 21, name = L["Kind"],
                        values = DUMP_KINDS, get = function() return dumpKind end,
                        set = function(_, value) dumpKind = value end },
                    dumpId = { type = "input", order = 22, name = L["ID"],
                        get = function() return dumpId end,
                        set = function(_, value) dumpId = tostring(value or ""):match("%d+") or "" end },
                    dump = { type = "execute", order = 23, name = L["Print the entry to chat"],
                        disabled = function() return dumpId == "" end,
                        func = function()
                            local PQ = ns.PQ
                            if PQ and PQ.commands and PQ.commands.dump then PQ.commands.dump(dumpKind .. " " .. dumpId) end
                        end },
                    commandsHeader = header(30, L["Chat commands"]),
                    commands = { type = "description", order = 31, name = commandList },
                    aboutHeader = header(40, L["About & Help"]),
                    about = { type = "execute", order = 41, name = L["About & Help"],
                        desc = L["Open the About & Help page inside these settings."],
                        func = function()
                            if ns.MainWindow and ns.MainWindow.Open then
                                ns.MainWindow.Open("options", "about")
                            end
                        end },
                },
            },
        },
    }

    local extension = ns.AuctionExtension
    if extension and extension.AddOptions then
        extension.AddOptions(tbl.args, toggle)
    end

    -- Tabs a module adds itself (Options.AddSection), built with the rest of the table.
    for key, build in pairs(sections) do
        local ok, group = pcall(build)
        if ok and type(group) == "table" then
            tbl.args[key] = group
        elseif not ok then
            Log.Error("Options", "section %s failed: %s", tostring(key), tostring(group))
        end
    end

    -- Profiles tab (AceDBOptions). Registered last so it always sorts to the end.
    local store = db()
    local AceDBOptions = LibStub and LibStub("AceDBOptions-3.0", true)
    if store and AceDBOptions then
        local profiles = AceDBOptions:GetOptionsTable(store)
        profiles.order = 30
        profiles.name = L["Profiles"]
        tbl.args.profiles = profiles
    end
    return tbl
end

--- Options.GetTable() -> the AceConfig options table (built once, then cached).
function M.GetTable()
    if not options then
        options = buildTable()
    end
    return options
end

--- Options.AddSection(key, build): a module's own tab. `build()` returns an AceConfig group and is
-- called whenever the table is built, so the module keeps its options next to its code.
function M.AddSection(key, build)
    if type(key) ~= "string" or type(build) ~= "function" then return false end
    sections[key] = build
    M.Rebuild()
    return true
end

--- Options.Rebuild(): drops the cached table (profile switch changes the AceDBOptions part).
function M.Rebuild()
    options = nil
    local AceConfigRegistry = LibStub and LibStub("AceConfigRegistry-3.0", true)
    if AceConfigRegistry and registered then
        pcall(AceConfigRegistry.NotifyChange, AceConfigRegistry, APP_NAME)
    end
end

---------------------------------------------------------------------------
-- Registration and opening
---------------------------------------------------------------------------

function M.OnInitialize()
    local AceConfig = LibStub and LibStub("AceConfig-3.0", true)
    if not AceConfig then
        Log.Warn("Options", "AceConfig-3.0 is missing; /pq falls back to chat commands")
        return
    end
    -- The table is passed as a function so it is built after AceDB exists.
    local ok, err = pcall(AceConfig.RegisterOptionsTable, AceConfig, APP_NAME, M.GetTable)
    if not ok then
        Log.Error("Options", "RegisterOptionsTable failed: %s", tostring(err))
        return
    end
    registered = true
end

function M.OnEnable()
    M:RegisterMessage("PQ_SETTING_CHANGED", function(...) return M.OnSettingChanged(...) end)
    if not registered or blizFrame then return end
    local AceConfigDialog = LibStub and LibStub("AceConfigDialog-3.0", true)
    -- InterfaceOptions_AddCategory does not exist on 5.5.4; AceConfigDialog uses the Settings API.
    if not AceConfigDialog or not AceConfigDialog.AddToBlizOptions then return end
    local ok, frame, category = pcall(AceConfigDialog.AddToBlizOptions, AceConfigDialog, APP_NAME, "PandaQuest")
    if not ok then
        Log.Warn("Options", "AddToBlizOptions failed: %s", tostring(frame))
        return
    end
    blizFrame, blizCategory = frame, category or (frame and frame.name)
    Log.Debug("Options", "options panel registered (%s)", tostring(blizCategory))
end

--- Options.OpenDialog([group]): the settings in their own window (AceConfigDialog), beside the quest
-- browser instead of in the game's Settings panel -- what the browser's gear opens.
function M.OpenDialog(group)
    local AceConfigDialog = LibStub and LibStub("AceConfigDialog-3.0", true)
    if registered and AceConfigDialog and AceConfigDialog.Open then
        local ok = pcall(AceConfigDialog.Open, AceConfigDialog, APP_NAME, nil, group)
        if ok then
            M.lastOpen = "dialog"
            return true
        end
    end
    return M.Open(group)
end

--- Options.Open([group]): opened by /pq options. Prefers the Blizzard settings panel, falls back to the
-- standalone AceConfigDialog window when the Settings API refuses (it does in some Classic builds).
function M.Open(group)
    -- The settings live in PandaQuest's own window now (UI/MainWindow.lua); the game's Settings panel
    -- and the AceConfigDialog window are what is left when that window cannot be built.
    local Window = ns.MainWindow
    if Window and Window.Open and Window.Open("options", group) then
        M.lastOpen = "window"
        return true
    end
    return M.OpenPanel(group)
end

--- Options.OpenPanel([group]): the same table in the game's Settings panel, or AceConfigDialog's window.
function M.OpenPanel(group)
    local AceConfigDialog = LibStub and LibStub("AceConfigDialog-3.0", true)
    local settings = _G and _G.Settings
    if blizCategory and settings and settings.OpenToCategory then
        local ok = pcall(settings.OpenToCategory, blizCategory)
        if ok then
            M.lastOpen = "settings"
            return true
        end
    end
    if AceConfigDialog and AceConfigDialog.Open then
        local ok = pcall(AceConfigDialog.Open, AceConfigDialog, APP_NAME, nil, group)
        if ok then
            M.lastOpen = "dialog"
            return true
        end
    end
    Log.Print(L["Options are not available; use /pq help for chat commands."])
    return false
end

function M.Close()
    local AceConfigDialog = LibStub and LibStub("AceConfigDialog-3.0", true)
    if AceConfigDialog and AceConfigDialog.Close then pcall(AceConfigDialog.Close, AceConfigDialog, APP_NAME) end
end

function M.GetCategory()
    return blizCategory, blizFrame
end

--- A quest hidden or shown again anywhere -- the browser, a map pin, /pq hide -- redraws an open panel.
function M.OnSettingChanged(_, path)
    if path == "char.hiddenQuests" then
        if pickedHidden and not hiddenQuests()[pickedHidden] then pickedHidden = nil end
        local AceConfigRegistry = LibStub and LibStub("AceConfigRegistry-3.0", true)
        if AceConfigRegistry and registered then pcall(AceConfigRegistry.NotifyChange, AceConfigRegistry, APP_NAME) end
    end
end

function M.OnProfileChanged()
    local AceConfigRegistry = LibStub and LibStub("AceConfigRegistry-3.0", true)
    if AceConfigRegistry and registered then
        pcall(AceConfigRegistry.NotifyChange, AceConfigRegistry, APP_NAME)
    end
end

M.APP_NAME = APP_NAME
