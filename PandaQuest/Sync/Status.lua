-- Sync/Status.lua: what the optional AppHelper-driven sync last did, as four states.
--
-- The generated Database/Overrides/SyncInfo.lua is the one record this side reads: a timestamp,
-- two freshness thresholds and the portal's message. It is validated strictly on every call and
-- a missing, stale-shape or malformed file reads as NO_DATA, silently -- a file the portal rewrote
-- halfway, or an addon updated while the game was running, must never put an error in the chat.
--
-- Nothing here records, uploads or writes a SavedVariable: the helper owns its own outbox, and
-- every call into PQ_APPHELPER goes through ns.CallSyncHelper (pcall + strict result type).
local _, ns = ...

local M = ns.PQ:GetModule("SyncStatus")   -- an AceAddon module (Core/Const.lua)
ns.SyncStatus = M

local type, tonumber, tostring = type, tonumber, tostring
local format = string.format
local L = ns.L

-- The states, in the order a player would read them: no record, too old, fresh, helper gone.
M.NO_DATA, M.OLD, M.SYNCED, M.APP_NOT_RUNNING = 1, 2, 3, 4
local STATE_KEYS = {
    [M.NO_DATA] = "No app sync data",
    [M.OLD] = "App sync is out of date",
    [M.SYNCED] = "App sync is up to date",
    [M.APP_NOT_RUNNING] = "AppHelper is not running",
}
M.STATE_KEYS = STATE_KEYS

--- readInfo() -> the validated syncinfo table, or nil. Strict: every field has the generated type.
local function readInfo()
    local ok, info = pcall(function()
        local overrides = ns.Overrides
        if type(overrides) ~= "table" then return nil end
        local candidate = overrides.syncinfo
        if type(candidate) ~= "table" then return nil end
        if type(candidate.version) ~= "number" or candidate.version ~= 1 then return nil end
        if type(candidate.generated) ~= "string" then return nil end
        if type(candidate.lastSync) ~= "number" then return nil end
        local message = candidate.message
        if type(message) ~= "table" then return nil end
        if type(message.id) ~= "number" or type(message.msg) ~= "string" then return nil end
        local warnAfter, errorAfter = tonumber(candidate.warnAfter), tonumber(candidate.errorAfter)
        if not warnAfter or warnAfter <= 0 then return nil end
        if not errorAfter or errorAfter <= warnAfter then return nil end
        return candidate
    end)
    if not ok then return nil end
    return info
end
M.ReadInfo = readInfo

--- GetLastSync() -> unix time from the generated file, or nil when there is no usable record.
function M.GetLastSync()
    local info = readInfo()
    if not info or info.lastSync <= 0 then return nil end
    return info.lastSync
end

--- IsRunning() -> true only when PQ_APPHELPER says it is running, with a boolean answer.
function M.IsRunning()
    return ns.CallSyncHelper("IsRunning", "boolean") == true
end

--- GetMessage() -> the portal's message, or "" when there is no usable record.
function M.GetMessage()
    local info = readInfo()
    if not info then return "" end
    return info.message.msg
end

--- GetState() -> NO_DATA, SYNCED, OLD or APP_NOT_RUNNING.
-- Fresh data wins even if the helper has just stopped; in the band between the two thresholds a
-- stopped helper is the thing to report, past the error threshold the data itself is simply old.
function M.GetState()
    local info = readInfo()
    if not info or info.lastSync <= 0 then return M.NO_DATA end

    local now = (time and time()) or 0
    local age = now - info.lastSync
    if age < 0 then age = 0 end
    if age < info.warnAfter then return M.SYNCED end
    if age < info.errorAfter then
        if M.IsRunning() then return M.OLD end
        return M.APP_NOT_RUNNING
    end
    return M.OLD
end

local function formatStamp(unix)
    if not unix or unix <= 0 then return nil end
    if date then
        local ok, text = pcall(date, "%Y-%m-%d %H:%M", unix)
        if ok and type(text) == "string" then return text end
    end
    return tostring(unix)
end

--- GetFreshnessText() -> one line about when the portal data was generated.
function M.GetFreshnessText()
    local last = M.GetLastSync()
    if not last then return L["No app sync yet."] end
    return format(L["Last app sync: %s"], formatStamp(last) or tostring(last))
end

--- GetStatusLines() -> { string, ... } for `/pq sync`.
-- Helper status lines are copied only when they really are strings: the helper is optional and
-- its version is not ours, so nothing it returns is allowed to break the status output.
function M.GetStatusLines()
    local lines = {}
    local state = M.GetState()
    local key = STATE_KEYS[state] or STATE_KEYS[M.NO_DATA]
    lines[#lines + 1] = format(L["App sync status: %s"], L[key] or key)
    lines[#lines + 1] = M.GetFreshnessText()
    local message = M.GetMessage()
    if message ~= "" then lines[#lines + 1] = format(L["App sync message: %s"], message) end

    local helperLines = ns.CallSyncHelper("GetStatusLines", "table")
    if helperLines then
        for i = 1, #helperLines do
            local line = helperLines[i]
            if type(line) == "string" then lines[#lines + 1] = line end
        end
    end
    return lines
end

return M
