-- UI/Diagnostics.lua: opt-in profiler, version check, status page and cache validation.
--
-- Everything here is read-only about the game and about PandaQuest's data. Profiling wraps a small,
-- fixed set of public functions only while it is switched on; a version peer is warned about once;
-- cache validation runs as a bounded, yielding ns.Thread job and never writes a database row.
local _, ns = ...
local L = ns.L
local M = ns.PQ:GetModule("Diagnostics")
ns.Diagnostics = M

local Const = ns.Const
local G = _G
local type, pairs, ipairs, tostring, tonumber, pcall, format = type, pairs, ipairs, tostring, tonumber, pcall, format
local floor = math.floor
local sort, concat, unpack = table.sort, table.concat, unpack

-- T is indexed as T["Key"] throughout this file, so it must be a table, not a function. The
-- metatable resolves every key through the locale and falls back to the key itself.
local T = setmetatable({}, { __index = function(_, key)
    return (L and L[key]) or key
end })

-- One clock for every measurement: Compat already owns the high-resolution fallback, so no client
-- API is called directly here.
local function clock()
    local Compat = ns.Compat
    if Compat and type(Compat.NowMs) == "function" then return Compat.NowMs() end
    return 0
end

---------------------------------------------------------------------------
-- Settings
---------------------------------------------------------------------------

local DEFAULTS = { enableProfiling = false, versionCheck = true, sampleInterval = 1 }

local function profileTable()
    local PQ = ns.PQ
    local profile = PQ and PQ.db and PQ.db.profile
    if type(profile) ~= "table" then return nil end
    if type(profile.diagnostics) ~= "table" then profile.diagnostics = {} end
    return profile.diagnostics
end

local function ensureDefaults()
    local d = profileTable()
    if not d then return end
    for key, value in pairs(DEFAULTS) do
        if d[key] == nil then d[key] = value end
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
    if PQ and PQ.SendMessage then PQ:SendMessage("PQ_SETTING_CHANGED", "diagnostics." .. key, value) end
    return true
end

---------------------------------------------------------------------------
-- Profiler
---------------------------------------------------------------------------

-- Only these functions are wrapped, and at most MAX_WRAPS of them: a profiler that instruments
-- every getter would cost more than the questing it measures. The names are looked up on the
-- modules Core/Const.lua created, in MODULE_ORDER.
local WATCH = {
    DB = { "Load", "GetQuest", "GetQuestField", "GetQuestRewards", "IsReady" },
    QuestLog = { "Refresh", "GetAll", "GetQuest" },
    Targets = { "Rebuild", "GetAll" },
    Router = { "Update", "GetSorted", "GetCurrent" },
    Availability = { "Recalculate" },
    Options = { "GetTable" },
    AutoQuest = { "Status" },
}
local MAX_WRAPS = 24

local wrapped, samples = {}, {}
local profiling = false
local debugLib = type(G.debug) == "table" and G.debug or nil
local hooksAvailable = debugLib and type(debugLib.gethook) == "function"
    and type(debugLib.sethook) == "function"

local function wrapOne(moduleName, fnName)
    local owner = ns[moduleName]
    if type(owner) ~= "table" or type(owner[fnName]) ~= "function" then return false end
    local byName = wrapped[moduleName]
    if not byName then byName = {}; wrapped[moduleName] = byName end
    if byName[fnName] then return false end
    local original = owner[fnName]
    byName[fnName] = original
    local label = moduleName .. "." .. fnName

    owner[fnName] = function(...)
        local rec = samples[label]
        if not rec then
            rec = { calls = 0, total = 0, max = 0 }
            samples[label] = rec
        end
        rec.calls = rec.calls + 1
        local interval = tonumber(get("sampleInterval")) or 1
        if interval < 1 then interval = 1 elseif interval > 20 then interval = 20 end
        interval = floor(interval)
        local timed = (rec.calls % interval == 0)
        local start = timed and clock() or 0
        local results = { pcall(original, ...) }
        if timed then
            local elapsed = clock() - start
            if elapsed < 0 then elapsed = 0 end
            rec.total = rec.total + elapsed
            if elapsed > rec.max then rec.max = elapsed end
        end
        if not results[1] then
            local handler = G.geterrorhandler and G.geterrorhandler()
            if handler then pcall(handler, results[2]) end
            error(results[2], 0)
        end
        return unpack(results, 2, #results)
    end
    return true
end

--- StartProfiling() -> bool. With no debug library there is no safe hook, so nothing is wrapped.
function M.StartProfiling()
    if profiling then return true end
    if not hooksAvailable then return false end
    -- Respect a debugger that already owns the hook: wrapping works with or without one, and
    -- replacing somebody else's hook would change the whole addon's frame budget.
    pcall(debugLib.gethook)
    local count = 0
    for _, name in ipairs(ns.MODULE_ORDER or {}) do
        for _, fnName in ipairs(WATCH[name] or {}) do
            if count >= MAX_WRAPS then break end
            if wrapOne(name, fnName) then count = count + 1 end
        end
    end
    profiling = true
    ns.Log.Debug("Diagnostics", "profiling %d functions", count)
    return true
end

function M.StopProfiling()
    if not profiling then return false end
    for name, fns in pairs(wrapped) do
        local owner = ns[name]
        if type(owner) == "table" then
            for fnName, original in pairs(fns) do owner[fnName] = original end
        end
    end
    wrapped = {}
    profiling = false
    return true
end

function M.ResetProfile()
    samples = {}
    ns.Log.Print(T["Profiler: results cleared."])
end

--- ProfileLines() -> sorted top-10 lines, heaviest by total time first.
function M.ProfileLines()
    local rows = {}
    for label, rec in pairs(samples) do
        rows[#rows + 1] = { label = label, calls = rec.calls, total = rec.total, max = rec.max }
    end
    sort(rows, function(a, b) return a.total > b.total end)
    local lines = {}
    local state = T[profiling and "Enabled" or "Disabled"]
    lines[#lines + 1] = format(T["Profiling: %s, sample interval: %d"], state,
        floor(tonumber(get("sampleInterval")) or 1))
    if not hooksAvailable then
        lines[#lines + 1] = T["The Lua debug library is unavailable; profiling cannot run."]
    end
    if #rows == 0 then
        lines[#lines + 1] = T["No profiler samples yet."]
        return lines
    end
    for i = 1, math.min(10, #rows) do
        local row = rows[i]
        lines[#lines + 1] = format(T["%d. %s: %d calls, %.2f ms total, %.2f ms max"],
            i, row.label, row.calls, row.total, row.max)
    end
    return lines
end

function M.PrintProfile()
    for _, line in ipairs(M.ProfileLines()) do ns.Log.Print("%s", line) end
end

---------------------------------------------------------------------------
-- Version check through ns.Comms
---------------------------------------------------------------------------

local peers, warned = {}, {}
local announced, registeredVersion, registeredMethod = false, false, nil
local REGISTER = { "RegisterHandler", "RegisterCallback", "On", "Listen" }
local UNREGISTER = { RegisterHandler = "UnregisterHandler", RegisterCallback = "UnregisterCallback",
                     On = "Off", Listen = "Unlisten" }

local function localVersion()
    local version
    -- Const.lua reads ## Version through C_AddOns; Compat.GetAddOnMetadata is the same guarded
    -- C_AddOns path, so both sources are the addon's declared version, not a build-time guess.
    local Compat = ns.Compat
    if Compat and type(Compat.GetAddOnMetadata) == "function" then
        local name = Const and Const.ADDON_NAME or "PandaQuest"
        local ok, metadata = pcall(Compat.GetAddOnMetadata, name, "Version")
        if ok and type(metadata) == "string" and metadata ~= "" then version = metadata end
    end
    if type(version) ~= "string" or version == "" then version = Const and Const.VERSION end
    if type(version) ~= "string" or version == "" then version = "0.0.0" end
    return version
end

local function onVersionMessage(a, b, c)
    local payload, sender
    for _, value in ipairs({ a, b, c }) do
        if type(value) == "table" then
            if type(value.version) == "string" or type(value.v) == "string" then
                payload = value
                sender = value.sender or value.from or value.name or sender
            end
        elseif type(value) == "string" and value ~= "version" then
            sender = sender or value
        end
    end
    if type(payload) ~= "table" then return end
    local peerVersion = tostring(payload.version or payload.v or payload.ver or "")
    if peerVersion == "" then return end
    if type(sender) == "table" then sender = sender.name or sender.sender or nil end
    sender = tostring(sender or "peer")
    peers[sender] = peerVersion

    local mine = localVersion()
    local key = sender .. "|" .. peerVersion
    if peerVersion == mine or warned[key] then return end
    warned[key] = true
    local text = format(T["%s runs PandaQuest %s; you run %s."], sender, peerVersion, mine)
    ns.Log.Warn("Diagnostics", "%s", text)
    if ns.Notify and type(ns.Notify.Show) == "function" then
        pcall(ns.Notify.Show, text, "info", false, "pq-version-" .. sender)
    end
end

local function registerVersion()
    local Comms = ns.Comms
    if type(Comms) ~= "table" or registeredVersion then return end
    for _, name in ipairs(REGISTER) do
        local fn = Comms[name]
        if type(fn) == "function" then
            local ok = pcall(fn, Comms, "version", onVersionMessage)
            if ok then
                registeredVersion, registeredMethod = true, name
                return
            end
        end
    end
end

local function unregisterVersion()
    local Comms = ns.Comms
    if type(Comms) ~= "table" or not registeredVersion then return end
    local name = UNREGISTER[registeredMethod]
    if type(name) == "string" and type(Comms[name]) == "function" then
        pcall(Comms[name], Comms, "version", onVersionMessage)
    end
    registeredVersion, registeredMethod = false, nil
end

local function announceVersion()
    if get("versionCheck") == false or announced then return false end
    announced = true
    local Comms = ns.Comms
    if type(Comms) ~= "table" then return false end
    local profile = ns.PQ and ns.PQ.db
    local sender = profile and type(profile.GetCurrentProfile) == "function" and profile:GetCurrentProfile()
    local payload = { version = localVersion(), sender = sender or nil }
    for _, name in ipairs({ "Send", "Broadcast" }) do
        local fn = Comms[name]
        if type(fn) == "function" then
            local ok = pcall(fn, Comms, "version", payload)
            if ok then return true end
        end
    end
    return false
end

---------------------------------------------------------------------------
-- Cache validation (read-only, bounded and yielding)
---------------------------------------------------------------------------

local MAX_CHECKS = 20000
local validation = { running = false, done = false, checked = 0, problems = 0, at = 0 }

local function bad()
    validation.problems = validation.problems + 1
end

local function checkRef(DB, kind, id)
    if type(id) ~= "number" or id <= 0 then return end
    local has
    if kind == "quest" then has = DB.HasQuest
    elseif kind == "npc" then has = DB.HasNpc
    elseif kind == "object" then has = DB.HasObject
    elseif kind == "item" then has = DB.HasItem end
    if type(has) == "function" and not has(id) then bad() end
end

local function checkList(DB, Thread, kind, list)
    if type(list) ~= "table" then return end
    for i = 1, #list do
        checkRef(DB, kind, list[i])
        if i % 128 == 0 then Thread.Yield() end
        if validation.checked >= MAX_CHECKS then return end
    end
end

local function scan(DB, Thread, iteratorName, fieldFn, inspect)
    local iterator = DB[iteratorName]
    if type(iterator) ~= "function" then return end
    local n = 0
    for id in iterator do
        n = n + 1
        validation.checked = validation.checked + 1
        if type(id) ~= "number" or id <= 0 then bad() end
        local name = type(fieldFn) == "function" and fieldFn(id, 1) or nil
        if type(name) ~= "string" or name == "" then bad() end
        if type(inspect) == "function" then inspect(id, fieldFn) end
        if n % 128 == 0 then Thread.Yield() end
        if validation.checked >= MAX_CHECKS then return end
    end
end

local function validateEntities(DB, Thread)
    scan(DB, Thread, "IterateQuestIDs", DB.GetQuestField, function(id, field)
        local started = field(id, "startedBy")
        if type(started) == "table" then
            checkList(DB, Thread, "npc", started[1])
            checkList(DB, Thread, "object", started[2])
            checkList(DB, Thread, "item", started[3])
        end
        local finished = field(id, "finishedBy")
        if type(finished) == "table" then
            checkList(DB, Thread, "npc", finished[1])
            checkList(DB, Thread, "object", finished[2])
        end
        checkRef(DB, "quest", field(id, "nextQuestInChain"))
        checkRef(DB, "quest", field(id, "parentQuest"))
    end)
    scan(DB, Thread, "IterateNpcIDs", DB.GetNpcField, function(id, field)
        checkList(DB, Thread, "quest", field(id, "questStarts"))
        checkList(DB, Thread, "quest", field(id, "questEnds"))
    end)
    scan(DB, Thread, "IterateObjectIDs", DB.GetObjectField, function(id, field)
        checkList(DB, Thread, "quest", field(id, "questStarts"))
        checkList(DB, Thread, "quest", field(id, "questEnds"))
    end)
    scan(DB, Thread, "IterateItemIDs", DB.GetItemField, function(id, field)
        checkRef(DB, "quest", field(id, "startQuest"))
        checkList(DB, Thread, "quest", field(id, "questRewards"))
        checkList(DB, Thread, "quest", field(id, "relatedQuests"))
        checkList(DB, Thread, "npc", field(id, "npcDrops"))
        checkList(DB, Thread, "object", field(id, "objectDrops"))
    end)
end

local function validateCatalog(DB, Thread)
    local Catalog = ns.QuestCatalog
    if not (Catalog and type(Catalog.Count) == "function" and type(Catalog.Get) == "function") then
        return
    end
    if Catalog.Count() <= 0 or type(DB.IterateQuestIDs) ~= "function" then return end
    local n = 0
    for id in DB.IterateQuestIDs do
        local record = Catalog.Get(id)
        if type(record) == "table" then
            if record.id ~= id or type(record.name) ~= "string" then bad() end
        elseif type(DB.GetQuestField) == "function" and type(DB.GetQuestField(id, "name")) == "string" then
            bad()  -- a database quest the ready catalog does not list
        end
        n = n + 1
        if n % 256 == 0 then Thread.Yield() end
        if n >= MAX_CHECKS or validation.checked >= MAX_CHECKS then return end
    end
end

local function runValidation()
    local DB = ns.DB
    local Thread = ns.Thread
    validateEntities(DB, Thread)
    validateCatalog(DB, Thread)
end

local function finishValidation(ok, err)
    validation.running = false
    validation.done = true
    validation.at = (G.time and G.time()) or (G.GetTime and G.GetTime()) or 0
    if not ok then
        bad()
        ns.Log.Error("Diagnostics", "validation failed: %s", tostring(err))
    end
    local text = format(T["Cache validation: %d problems in %d checked entries."],
        validation.problems, validation.checked)
    ns.Log.Print("%s", text)
    if ns.Notify and type(ns.Notify.Show) == "function" then
        pcall(ns.Notify.Show, text, "info", false, "pq-validate")
    end
end

--- Validate() -> bool. Starts a bounded, yielding job; results are printed when it finishes.
function M.Validate()
    if validation.running then
        ns.Log.Print(T["Cache validation is already running."])
        return false
    end
    local DB = ns.DB
    if not (DB and type(DB.IsReady) == "function" and DB.IsReady()) then
        ns.Log.Print(T["Cache validation cannot run: the database is not ready."])
        return false
    end
    validation.running, validation.done = true, false
    validation.checked, validation.problems = 0, 0
    local Thread = ns.Thread
    if not (Thread and type(Thread.Run) == "function" and type(Thread.Yield) == "function") then
        local ok, err = pcall(runValidation)
        finishValidation(ok, err)
        return true
    end
    local ok, err = pcall(Thread.Run, runValidation,
        { name = "DiagnosticsValidate", pauseInCombat = true, onDone = finishValidation })
    if not ok then
        validation.running = false
        ns.Log.Error("Diagnostics", "could not start validation: %s", tostring(err))
        return false
    end
    ns.Log.Print(T["Cache validation started."])
    return true
end

function M.ValidationStatus()
    return { running = validation.running, done = validation.done, checked = validation.checked,
             problems = validation.problems, at = validation.at }
end

---------------------------------------------------------------------------
-- Status
---------------------------------------------------------------------------

-- QuestLog owns the log scan, including its zone-transition retry. We only consume the message it
-- publishes and keep a bounded summary; there is no second scan and no second retry here.
local lastLogChange = nil

local function onQuestLogChanged(_, changes)
    if type(changes) ~= "table" then return end
    local function size(key)
        local list = changes[key]
        return type(list) == "table" and #list or 0
    end
    lastLogChange = { at = clock(), accepted = size("accepted"), removed = size("removed"),
                      turnedIn = size("turnedIn"), updated = size("updated") }
end

local function countKeys(tbl, cap)
    if type(tbl) ~= "table" then return 0 end
    local n = 0
    for _ in pairs(tbl) do
        n = n + 1
        if n >= cap then return n end
    end
    return n
end

local function commsStatus()
    local Comms = ns.Comms
    if type(Comms) ~= "table" then return T["Comms: not loaded"] end
    for _, name in ipairs({ "GetStatusLines", "GetStatus", "Status" }) do
        local fn = Comms[name]
        if type(fn) == "function" then
            local ok, result = pcall(fn, Comms)
            if ok then
                if type(result) == "string" then
                    return format(T["Comms: %s"], result)
                elseif type(result) == "table" then
                    return format(T["Comms: %s"], concat(result, "; ", 1, math.min(3, #result)))
                end
            end
        end
    end
    return T["Comms: loaded"]
end

--- StatusLines() -> compact status page; also the body of /pq status.
function M.StatusLines()
    ensureDefaults()
    local lines = {}
    local function add(fmt, ...) lines[#lines + 1] = format(fmt, ...) end
    local DB = ns.DB
    local ready = type(DB.IsReady) == "function" and DB.IsReady()
    add(T["Database: %s"], T[ready and "ready" or "loading"])
    if ready then
        local stats = type(DB.GetStats) == "function" and DB.GetStats() or nil
        local counts = type(stats) == "table" and stats.counts or {}
        add(T["DB counts: quests %d, NPCs %d, objects %d, items %d"],
            tonumber(counts.quests) or 0, tonumber(counts.npcs) or 0,
            tonumber(counts.objects) or 0, tonumber(counts.items) or 0)
    end
    local Catalog = ns.QuestCatalog
    local catalogReady = Catalog and type(Catalog.IsReady) == "function" and Catalog.IsReady()
    add(T["Catalog: %s, %d quests"], T[catalogReady and "ready" or "loading"],
        Catalog and type(Catalog.Count) == "function" and Catalog.Count() or 0)
    local Log = ns.QuestLog
    add(T["Quests in log: %d"], type(Log.GetCount) == "function" and Log.GetCount() or 0)
    if lastLogChange then
        add(T["Last quest log change: %d accepted, %d removed, %d turned in, %d updated"],
            lastLogChange.accepted, lastLogChange.removed, lastLogChange.turnedIn, lastLogChange.updated)
    end
    local targets = ns.Targets and type(ns.Targets.GetAll) == "function" and ns.Targets.GetAll()
    add(T["Targets: %d, pins: %d"], type(targets) == "table" and #targets or 0,
        ns.Pins and type(ns.Pins.GetPinCount) == "function" and ns.Pins.GetPinCount() or 0)
    local enabledCount, wantedCount, offCount = 0, 0, 0
    local off = {}
    for _, name in ipairs(ns.MODULE_ORDER or {}) do
        local handle = ns.PQ:GetModule(name, true)
        local isOn = handle and type(handle.IsEnabled) == "function" and handle:IsEnabled() or false
        local wanted = ns.IsModuleWanted(name)
        if isOn then enabledCount = enabledCount + 1 end
        if wanted then wantedCount = wantedCount + 1 end
        if wanted and not isOn then
            offCount = offCount + 1
            if #off < 6 then off[#off + 1] = name end
        end
    end
    add(T["Modules: %d enabled, %d wanted, %d off"], enabledCount, wantedCount, offCount)
    if #off > 0 then
        add(T["Not enabled: %s%s"], concat(off, ", "), offCount > #off and ", ..." or "")
    end
    local store = G.PandaQuestDB or {}
    add(T["Saved variables (approx keys): profile %d, global %d, char %d, sync %d, recipes %d"],
        countKeys(store.profile, 10000), countKeys(store.global, 10000), countKeys(store.char, 10000),
        countKeys(G.PandaQuestSync, 10000), countKeys(G.PandaQuestProf, 10000))
    add("%s", commsStatus())
    local peerCount = 0
    for _ in pairs(peers) do peerCount = peerCount + 1 end
    add(T["Version peers seen: %d"], peerCount)
    if validation.running then
        add(T["Cache validation: running (%d checked)."], validation.checked)
    elseif validation.done then
        add(T["Cache validation: %d problems in %d checked entries."],
            validation.problems, validation.checked)
    else
        add(T["Cache validation: not run yet."])
    end
    return lines
end

M.Status = M.StatusLines

--- AppendStatusLines(lines): adds our section to an existing status table. Core/Init.lua keeps
-- ownership of ns.StatusLines; it can append this section without either file replacing the other.
function M.AppendStatusLines(lines)
    if type(lines) ~= "table" then return lines end
    for _, line in ipairs(M.StatusLines()) do lines[#lines + 1] = line end
    return lines
end

function M.PrintStatus()
    for _, line in ipairs(M.StatusLines()) do ns.Log.Print("%s", line) end
end

---------------------------------------------------------------------------
-- Commands and options
---------------------------------------------------------------------------

function M.ChatCommand(arg)
    local word = tostring(arg or ""):lower():match("^(%S+)") or ""
    if word == "reset" then
        M.ResetProfile()
    elseif word == "on" or word == "start" then
        set("enableProfiling", true)
        if not M.StartProfiling() then
            ns.Log.Print(T["The Lua debug library is unavailable; profiling cannot run."])
        end
    elseif word == "off" or word == "stop" then
        set("enableProfiling", false)
        M.StopProfiling()
        ns.Log.Print(T["Profiling: %s"], T["Disabled"])
    elseif word == "status" then
        M.PrintStatus()
        return
    elseif word == "validate" then
        M.Validate()
        return
    else
        M.PrintProfile()
        return
    end
end

M.ProfileCommand = function(arg)
    if tostring(arg or ""):lower():match("^%s*reset") then
        M.ResetProfile()
        return
    end
    M.PrintProfile()
end
M.StatusCommand = function() M.PrintStatus() end
M.ValidateCommand = function() M.Validate() end

local function addOptions()
    local Options = ns.Options
    if not (Options and type(Options.AddSection) == "function") then return end
    Options.AddSection("Diagnostics", function()
        return {
            type = "group", order = 27, name = T["Diagnostics"],
            desc = T["Profiling, version check, status and read-only cache validation."],
            args = {
                info = { type = "description", order = 0, fontSize = "medium",
                    name = T["Profiling is off by default. Version differences are reported once per peer."] },
                enableProfiling = { type = "toggle", order = 1, width = "full", name = T["Enable profiling"],
                    desc = T["Time a small, fixed set of PandaQuest functions."],
                    get = function() return get("enableProfiling") == true end,
                    set = function(_, v)
                        set("enableProfiling", v and true or false)
                        if v then M.StartProfiling() else M.StopProfiling() end
                    end },
                versionCheck = { type = "toggle", order = 2, width = "full", name = T["Version check"],
                    desc = T["Compare versions with peers through the shared comms module."],
                    get = function() return get("versionCheck") ~= false end,
                    set = function(_, v) set("versionCheck", v and true or false) end },
                sampleInterval = { type = "range", order = 3, name = T["Sample interval"],
                    desc = T["Time one call in every N; 1 times them all."],
                    min = 1, max = 20, step = 1,
                    get = function() return floor(tonumber(get("sampleInterval")) or 1) end,
                    set = function(_, v) set("sampleInterval", floor(tonumber(v) or 1)) end },
                profile = { type = "execute", order = 4, name = T["Show profiler results"],
                    func = function() M.PrintProfile() end },
                reset = { type = "execute", order = 5, name = T["Reset profiler results"],
                    func = function() M.ResetProfile() end },
                validate = { type = "execute", order = 6, name = T["Validate cached data"],
                    func = function() M.Validate() end },
                status = { type = "execute", order = 7, name = T["Show status"],
                    func = function() M.PrintStatus() end },
            },
        }
    end)
end

---------------------------------------------------------------------------
-- Lifecycle
---------------------------------------------------------------------------

function M.OnInitialize()
    ensureDefaults()
    addOptions()
end

function M.OnEnable()
    ensureDefaults()
    if type(M.RegisterMessage) == "function" then
        M:RegisterMessage("PQ_SETTING_CHANGED", function(_, path)
            if type(path) ~= "string" then return end
            if path == "diagnostics.enableProfiling" then
                if get("enableProfiling") == true then M.StartProfiling() else M.StopProfiling() end
            elseif path == "diagnostics.versionCheck" and get("versionCheck") ~= false then
                announceVersion()
            end
        end)
        M:RegisterMessage("PQ_QUESTLOG_CHANGED", onQuestLogChanged)
    end
    local Compat = ns.Compat
    if type(M.RegisterEvent) == "function" then
        local register = type(Compat.RegisterEvent) == "function" and Compat.RegisterEvent
            or function(target, event, fn) target:RegisterEvent(event, fn) end
        register(M, "PLAYER_ENTERING_WORLD", function()
            if not announced then announceVersion() end
        end)
    end
    registerVersion()
    announceVersion()
    if get("enableProfiling") == true then M.StartProfiling() end
end

function M.OnDisable()
    if type(M.UnregisterAllEvents) == "function" then M:UnregisterAllEvents() end
    if type(M.UnregisterAllMessages) == "function" then M:UnregisterAllMessages() end
    if type(M.CancelAllTimers) == "function" then M:CancelAllTimers() end
    unregisterVersion()
    M.StopProfiling()
end

function M.OnProfileChanged()
    ensureDefaults()
    if get("enableProfiling") == true then M.StartProfiling() else M.StopProfiling() end
end
