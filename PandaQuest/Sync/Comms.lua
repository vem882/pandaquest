-- Sync/Comms.lua
-- A small, dependency-free addon-message transport for PandaQuest's native features.
-- Messages carry a schema version in the header, are escaped into a flat key/value body, are
-- sharded below the client's size limit, and are reassembled with an expiry before dispatch.
-- Every handler runs under pcall so one bad listener cannot break the others.
local _, ns = ...
local L = ns.L

local M = ns.PQ and ns.PQ.GetModule and ns.PQ:GetModule("Comms")
if not M then return end
ns.Comms = M

local Log = ns.Log

if ns.DEFAULTS and ns.DEFAULTS.profile then
    -- Sending is strictly opt-in. The addon promises to stay silent until the player says otherwise.
    ns.DEFAULTS.profile.comms = ns.DEFAULTS.profile.comms or { version = 1, sendEnabled = false }
end

local format, gsub, gmatch, byte, char, sub =
    string.format, string.gsub, string.gmatch, string.byte, string.char, string.sub
local concat, sort, floor = table.concat, table.sort, math.floor

local PREFIX = "PQLM1"                  -- registered addon-message prefix (<= 16 characters)
local SCHEMA = 1                        -- payload schema; a different schema is ignored, not decoded
local MAX_MESSAGE = 200                 -- well below the client's addon-message byte cap
local EXPIRE_MS = 30000                 -- unfinished assemblies are dropped after 30 seconds
local MAX_PENDING = 24                  -- simultaneous reassemblies kept before the oldest are reaped
local HANDSHAKE_COOLDOWN = 60000        -- one hello reply per peer per minute, never a loop

local TARGETS = { PARTY = true, RAID = true, GUILD = true, WHISPER = true }

local handlers = {}                    -- kind -> { [fn] = true }
local pending = {}                      -- sender|id -> { parts, cnt, hash, kind, t }
local incompatible = {}                 -- sender -> { version, t }
local handshakes = {}                   -- sender -> last hello ms
local stats = { sent = 0, shards = 0, received = 0, dispatched = 0, rejected = 0 }
local seq, registered = 0, false

local function nowMs()
    local Compat = ns.Compat
    if Compat and Compat.NowMs then return Compat.NowMs() end
    return (GetTime and GetTime() or 0) * 1000
end

local function playerName()
    local name = UnitName and UnitName("player")
    if ns.Compat and ns.Compat.Plain then name = ns.Compat.Plain(name) end
    return tostring(name or "")
end

-- Percent-encoding keeps spaces, commas and the delimiters '=' '&' '|' out of the body, so the
-- deterministic key/value encoding is unambiguous and survives every chat layer.
local function escape(value)
    return (gsub(tostring(value), "([^%w%-_%.~])", function(c) return format("%%%02X", byte(c)) end))
end

local function unescape(value)
    return (gsub(value, "%%(%x%x)", function(hex) return char(tonumber(hex, 16)) end))
end

-- A small order-independent checksum of the whole body. Every shard carries it so a completed
-- assembly (and a single packet) can be validated before it reaches a feature handler.
local function checksum(body)
    local sum = 0
    for i = 1, #body do sum = (sum + byte(body, i) * (i % 7 + 1)) % 65536 end
    return format("%04X", sum)
end

local function serialize(payload)
    local keys = {}
    for key in pairs(payload) do
        if type(key) == "string" or type(key) == "number" then keys[#keys + 1] = key end
    end
    sort(keys, function(a, b)
        local na, nb = type(a) == "number", type(b) == "number"
        if na and nb then return a < b end
        if na then return true end
        if nb then return false end
        return tostring(a) < tostring(b)
    end)
    local parts = {}
    for i = 1, #keys do
        local key, value = keys[i], payload[keys[i]]
        local kind = type(value)
        local encoded
        if kind == "string" then
            encoded = "s" .. escape(value)
        elseif kind == "number" then
            encoded = "n" .. format("%.12g", value)
        elseif kind == "boolean" then
            encoded = value and "t" or "f"
        else
            return nil
        end
        parts[#parts + 1] = escape(key) .. "=" .. encoded
    end
    return concat(parts, "&")
end

local function deserialize(body)
    if body:find("[^%w%.%%%~%-_&=]") then return nil end
    local out = {}
    if body == "" then return out end
    for pair in gmatch(body, "[^&]+") do
        local key, encoded = pair:match("^([^=]+)=(.*)$")
        if not key then return nil end
        key = unescape(key)
        if key:match("^%d+$") then key = tonumber(key) end
        local tag, rest = sub(encoded, 1, 1), sub(encoded, 2)
        if tag == "s" then
            out[key] = unescape(rest)
        elseif tag == "n" then
            local number = tonumber(rest)
            if not number then return nil end
            out[key] = number
        elseif tag == "t" then
            out[key] = true
        elseif tag == "f" then
            out[key] = false
        else
            return nil
        end
    end
    return out
end

--- ns.Comms.IsSendEnabled() -> bool. The master opt-in: nothing is ever sent while this is false.
function M.IsSendEnabled()
    local PQ = ns.PQ
    local profile = PQ and PQ.db and PQ.db.profile
    local settings = profile and profile.comms
    return type(settings) == "table" and settings.sendEnabled == true
end

local function ensurePrefix()
    if registered then return true end
    local Chat = _G.C_ChatInfo
    if type(Chat) ~= "table" or type(Chat.RegisterAddonMessagePrefix) ~= "function" then
        registered = true
        return true                     -- no prefix API here; SendAddonMessage may still work
    end
    local ok, accepted = pcall(Chat.RegisterAddonMessagePrefix, Chat, PREFIX)
    registered = true
    return ok and accepted ~= false
end

local function sendRaw(packet, channel, targetName)
    -- There is no AceComm in this checkout: raw SendAddonMessage, guarded by type(), is the
    -- only outbound path, and M.Send checks the opt-in before it ever gets here.
    local Chat = _G.C_ChatInfo
    if type(Chat) == "table" and type(Chat.SendAddonMessage) == "function" then
        return pcall(Chat.SendAddonMessage, Chat, PREFIX, packet, channel, targetName)
    end
    if type(_G.SendAddonMessage) == "function" then
        return pcall(_G.SendAddonMessage, PREFIX, packet, channel, targetName)
    end
    return false
end

local function reap()
    local cutoff = nowMs() - EXPIRE_MS
    for key, entry in pairs(pending) do
        if entry.t < cutoff then pending[key] = nil end
    end
    for sender, entry in pairs(incompatible) do
        if entry.t and nowMs() - entry.t > 600000 then incompatible[sender] = nil end
    end
end

--- ns.Comms.Send(kind, payload, target [, targetName]) -> bool
-- kind: 1-16 word characters; payload: a flat table of strings, numbers and booleans;
-- target: "PARTY", "RAID", "GUILD" or "WHISPER" (with the recipient name as targetName).
function M.Send(kind, payload, target, targetName)
    if not M.IsSendEnabled() then return false end
    if type(kind) ~= "string" or not kind:match("^[%w_]+$") or #kind > 16 then return false end
    if type(payload) ~= "table" then return false end
    local channel = type(target) == "string" and target:upper() or "PARTY"
    if not TARGETS[channel] then return false end
    if channel == "WHISPER" and (type(targetName) ~= "string" or targetName == "") then return false end

    local body = serialize(payload)
    if not body then return false end
    if not ensurePrefix() then return false end

    seq = seq + 1
    local tag = (tostring(playerName()):gsub("[^%w]", "")):sub(1, 10)
    local id = tag .. "-" .. seq
    local head = PREFIX .. "|" .. SCHEMA .. "|" .. kind .. "|" .. id .. "|"
    local tail = "|" .. checksum(body) .. "|"
    local chunk = MAX_MESSAGE - #head - #tail - 8
    if chunk < 24 then chunk = 24 end

    local packets, count = {}, 1
    if #body <= chunk then
        packets[1] = head .. "1|1" .. tail .. body
    else
        count = floor((#body - 1) / chunk) + 1
        if count > 64 then return false end
        for i = 1, count do
            packets[i] = head .. i .. "|" .. count .. tail .. sub(body, (i - 1) * chunk + 1, i * chunk)
        end
    end
    for i = 1, count do sendRaw(packets[i], channel, targetName) end
    stats.sent = stats.sent + 1
    if count > 1 then stats.shards = stats.shards + count end
    return true
end

--- ns.Comms.Register(kind, fn) / Unregister(kind, fn)
-- fn(sender, payload) is called with pcall for every well-formed message of that kind.
function M.Register(kind, fn)
    if type(kind) ~= "string" or type(fn) ~= "function" then return false end
    handlers[kind] = handlers[kind] or {}
    handlers[kind][fn] = true
    return true
end

function M.Unregister(kind, fn)
    local list = handlers[kind]
    if not list or type(fn) ~= "function" then return false end
    list[fn] = nil
    if not next(list) then handlers[kind] = nil end
    return true
end

local function splitFields(text)
    local fields = {}
    local pos = 1
    while #fields < 8 do
        local start, finish = text:find("|", pos, true)
        if not start then
            fields[#fields + 1] = sub(text, pos)
            break
        end
        fields[#fields + 1] = sub(text, pos, start - 1)
        pos = finish + 1
    end
    return fields
end

local function onAddonMessage(_, prefix, text, channel, sender)
    if prefix ~= PREFIX or type(text) ~= "string" then return end
    -- A sender label is untrusted input: cap it so a stray peer cannot grow our state tables.
    sender = (tostring(sender or ""):gsub("[^%w%-_]", "")):sub(1, 60)
    if sender == "" or sender == playerName() then return end
    if incompatible[sender] then return end

    local fields = splitFields(text)
    if #fields ~= 8 then stats.rejected = stats.rejected + 1; return end
    local schema = tonumber(fields[2])
    local kind, id, hash, body = fields[3], fields[4], fields[7], fields[8]
    local index, count = tonumber(fields[5]), tonumber(fields[6])
    if not schema or not index or not count then stats.rejected = stats.rejected + 1; return end

    -- A peer on another schema is ignored once and quietly remembered; a single debug line per
    -- peer (not a chat message) is the only notice, and it never repeats.
    if schema ~= SCHEMA then
        incompatible[sender] = { version = schema, t = nowMs() }
        stats.rejected = stats.rejected + 1
        if not handshakes[sender] then
            handshakes[sender] = nowMs()
            if Log.Debug then
                Log.Debug("Comms", "Ignoring %s: schema %s (we use %d)", sender, tostring(schema), SCHEMA)
            end
        end
        return
    end
    if type(kind) ~= "string" or not kind:match("^[%w_]+$") or #kind > 16 or type(id) ~= "string"
        or id == "" or type(hash) ~= "string" or not (index >= 1 and count >= 1 and index <= count and count <= 64) then
        stats.rejected = stats.rejected + 1
        return
    end

    if kind == "hello" then
        if not M.IsSendEnabled() then return end
        local last = handshakes[sender]
        if not last or nowMs() - last > HANDSHAKE_COOLDOWN then
            handshakes[sender] = nowMs()
            M.Send("hello", { ack = 1 }, "WHISPER", sender)
        end
        return
    end

    local payload, key = nil, sender .. "|" .. id
    if index == 1 and count == 1 then
        if checksum(body) == hash then payload = deserialize(body) end
    else
        local entry = pending[key]
        if not entry then
            reap()
            if #pending >= MAX_PENDING then stats.rejected = stats.rejected + 1; return end
            entry = { parts = {}, cnt = count, hash = hash, kind = kind, t = nowMs() }
            pending[key] = entry
        end
        if entry.cnt ~= count or entry.hash ~= hash or entry.kind ~= kind then
            pending[key] = nil
            stats.rejected = stats.rejected + 1
            return
        end
        entry.parts[index] = body
        entry.t = nowMs()
        local complete = true
        for i = 1, count do
            if not entry.parts[i] then complete = false; break end
        end
        if complete then
            local full = concat(entry.parts)
            pending[key] = nil
            if checksum(full) == hash then payload = deserialize(full) end
        end
    end
    if not payload then stats.rejected = stats.rejected + 1; return end

    stats.received = stats.received + 1
    local list = handlers[kind]
    if not list then return end
    for fn in pairs(list) do
        local ok, err = pcall(fn, sender, payload)
        if ok then
            stats.dispatched = stats.dispatched + 1
        elseif Log.Error then
            Log.Error("Comms", "%s handler failed: %s", kind, tostring(err))
        end
    end
end

--- ns.Comms.Status() -> { diagnostic lines, ... }
function M.Status()
    reap()
    local kinds, pendingCount, peerCount = 0, 0, 0
    for _ in pairs(handlers) do kinds = kinds + 1 end
    for _ in pairs(pending) do pendingCount = pendingCount + 1 end
    for _ in pairs(incompatible) do peerCount = peerCount + 1 end
    return {
        format(L["Comms schema: %d"], SCHEMA),
        format(L["Prefix: %s"], PREFIX),
        format(L["Registered kinds: %d"], kinds),
        format(L["Messages sent: %d, received: %d, shards: %d"], stats.sent, stats.received, stats.shards),
        format(L["Rejected: %d, dispatched: %d"], stats.rejected, stats.dispatched),
        format(L["Incompatible peers: %d, pending assemblies: %d"], peerCount, pendingCount),
    }
end

--- The one setting that permits any outbound message. Default off; never turned on by this module.
function M.BuildOptions()
    return {
        type = "group",
        name = L["Addon Messages"],
        order = 56,
        args = {
            sendEnabled = {
                type = "toggle",
                name = L["Allow outgoing addon messages (opt-in)"],
                desc = L["Off by default. Nothing is sent to other players until you enable this."],
                get = function() return M.IsSendEnabled() end,
                set = function(_, value)
                    if ns.Options and ns.Options.Set then
                        ns.Options.Set("comms.sendEnabled", value and true or false)
                    else
                        local PQ = ns.PQ
                        if PQ and PQ.db and PQ.db.profile then
                            PQ.db.profile.comms = PQ.db.profile.comms or {}
                            PQ.db.profile.comms.sendEnabled = value and true or false
                        end
                    end
                end,
            },
        },
    }
end

function M:OnInitialize()
    stats.sent, stats.shards, stats.received = 0, 0, 0
    stats.dispatched, stats.rejected = 0, 0
    seq, registered = 0, false
    if ns.Options and ns.Options.AddSection then ns.Options.AddSection("comms", M.BuildOptions) end
end

function M:OnEnable()
    ensurePrefix()
    if ns.Compat and ns.Compat.RegisterEvent then
        ns.Compat.RegisterEvent(M, "CHAT_MSG_ADDON", onAddonMessage)
    elseif M.RegisterEvent then
        M:RegisterEvent("CHAT_MSG_ADDON", onAddonMessage)
    end
    -- One bounded handshake on login so a peer running another schema is known before any
    -- landmark is shared. Never sent when the player is not in a group, and never repeated.
    if M.IsSendEnabled() and M.ScheduleTimer and IsInGroup and IsInGroup() then
        M:ScheduleTimer(function() M.Send("hello", {}, "PARTY") end, 3)
    end
end
