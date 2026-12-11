-- Map/Landmarks.lua
-- Named, player-placed map landmarks and manual Shift-click notes. Both reuse Nav/Targets.lua's
-- custom pins, so no pin rendering is duplicated here. Landmarks persist on the profile and can
-- be shared through Comms; incoming shares are rate limited and (by default) ask before applying.
local _, ns = ...
local L = ns.L

local M = ns.PQ and ns.PQ.GetModule and ns.PQ:GetModule("Landmarks")
if not M then return end
ns.Landmarks = M

local Log = ns.Log

if ns.DEFAULTS and ns.DEFAULTS.profile then
    ns.DEFAULTS.profile.landmarks = ns.DEFAULTS.profile.landmarks or {}
    ns.DEFAULTS.profile.landmarkNotes = ns.DEFAULTS.profile.landmarkNotes or {}
    ns.DEFAULTS.profile.landmarkOpts = ns.DEFAULTS.profile.landmarkOpts or {
        autoAccept = false, shareEnabled = false, max = 200,
    }
end

local format, sub = string.format, string.sub
local insert, remove = table.insert, table.remove
local floor, min, max = math.floor, math.min, math.max

local SHARE_COOLDOWN = 2000            -- ms between shares, and between accepts from one sender
local OFFER_LIMIT = 20
local NOTE_LIMIT = 100

local lastShare, lastFrom, lastShareChannel = 0, {}, "PARTY"
local offers, offerOrder, offerFrom, byGuid = {}, {}, {}, {}
-- receivedFrom[id] and receivedOriginalId[id] use the LOCAL entry id; the latter keeps the id the
-- sender used so a later LANDMARK_REVOKE can be matched even though Add makes its own id.
local receivedFrom, receivedOriginalId, sharedByMe = {}, {}, {}
local noteSeq, selectedName = 0, nil

-- The MainWindow panel is built once by MainWindow.SelectTab and cached there. Keep module-local
-- handles on it so every data change can refresh an already-open tab instead of leaking a new panel.
local landmarkPanel, panelRefresh, refreshPanel
local tabRegistered = false

-- Everything that arrives over a comm channel is untrusted text: never let it inject a chat
-- hyperlink, a control character or an unbounded label into the UI.
local function sanitizeLabel(value, fallback)
    local text = tostring(value or ""):gsub("|", ""):gsub("%c", " ")
    text = text:gsub("^%s+", ""):gsub("%s+$", "")
    if text == "" then text = fallback or "" end
    if #text > 60 then text = sub(text, 1, 60) end
    return text
end

local function sanitizeId(value, fallback)
    local text = tostring(value or ""):gsub("[^%w%-_]", "")
    if text == "" then text = fallback or "unknown" end
    if #text > 60 then text = sub(text, 1, 60) end
    return text
end

local function now()
    local Util = ns.Util
    if Util and Util.UnixNow then return Util.UnixNow() end
    return (time and time()) or 0
end

local function nowMs()
    local Compat = ns.Compat
    if Compat and Compat.NowMs then return Compat.NowMs() end
    return (GetTime and GetTime() or 0) * 1000
end

local function inCombat()
    return ns.Compat and ns.Compat.InCombatLockdown and ns.Compat.InCombatLockdown() or false
end

local function playerName()
    local name = UnitName and UnitName("player")
    if ns.Compat and ns.Compat.Plain then name = ns.Compat.Plain(name) end
    return tostring(name or "")
end

---------------------------------------------------------------------------
-- Profile storage
---------------------------------------------------------------------------

local function profile()
    local PQ = ns.PQ
    return PQ and PQ.db and PQ.db.profile or nil
end

local function landmarkList()
    local p = profile()
    if not p then return nil end
    if type(p.landmarks) ~= "table" then p.landmarks = {} end
    return p.landmarks
end

local function noteList()
    local p = profile()
    if not p then return nil end
    if type(p.landmarkNotes) ~= "table" then p.landmarkNotes = {} end
    return p.landmarkNotes
end

local function settings()
    local p = profile()
    if not p then return { autoAccept = false, shareEnabled = false, max = 200 } end
    if type(p.landmarkOpts) ~= "table" then
        p.landmarkOpts = { autoAccept = false, shareEnabled = false, max = 200 }
    end
    return p.landmarkOpts
end

local function limit()
    local value = floor(tonumber(settings().max) or 200)
    if value < 20 then value = 20 elseif value > 200 then value = 200 end
    return value
end

---------------------------------------------------------------------------
-- Pins (delegated to Nav/Targets.lua)
---------------------------------------------------------------------------

local function removePin(entry)
    if not entry or not entry.pinKey then return end
    local Targets = ns.Targets
    if Targets and Targets.RemoveCustom then pcall(Targets.RemoveCustom, entry.pinKey) end
    entry.pinKey = nil
end

local function addPin(entry, isNote)
    removePin(entry)
    local Targets = ns.Targets
    if not (Targets and Targets.AddCustom) then return nil end
    local text = isNote and format(L["Note: %s"], entry.name) or entry.name
    local ok, target = pcall(Targets.AddCustom, entry.uiMapID, entry.x, entry.y, text)
    if not ok or not target then return nil end
    -- AddCustom has no icon argument; mark the published target so note and landmark pins differ.
    target.icon = isNote and "note" or "landmark"
    entry.pinKey = target.key
    return target.key
end

local function restorePins()
    byGuid = {}
    noteSeq = 0
    for _, entry in ipairs(landmarkList() or {}) do addPin(entry, false) end
    for _, entry in ipairs(noteList() or {}) do
        addPin(entry, true)
        if entry.guid then byGuid[entry.guid] = entry.id end
        local n = tonumber(tostring(entry.id):match("note%-(%d+)$"))
        if n and n > noteSeq then noteSeq = n end
    end
end

local function clearPins()
    for _, entry in ipairs(landmarkList() or {}) do removePin(entry) end
    for _, entry in ipairs(noteList() or {}) do removePin(entry) end
end

local function playerPos()
    local Player = ns.Player
    if Player and Player.GetPosition then
        local p = Player.GetPosition()
        if p and p.uiMapID and p.x and p.y then return p.uiMapID, p.x * 100, p.y * 100 end
    end
    local Map = _G.C_Map
    if Map and Map.GetBestMapForUnit and Map.GetPlayerMapPosition then
        local id = Map.GetBestMapForUnit("player")
        if id then
            local ok, point = pcall(Map.GetPlayerMapPosition, id, "player")
            if ok and point then
                local x, y
                if point.GetXY then x, y = point:GetXY() else x, y = point.x, point.y end
                if x and y and not (x == 0 and y == 0) then return id, x * 100, y * 100 end
            end
        end
    end
    return nil
end

local function zoneName(uiMapID)
    local Zones = ns.Zones
    if Zones then
        local area = Zones.GetAreaIdByUiMapId and Zones.GetAreaIdByUiMapId(uiMapID)
        local name = area and Zones.GetAreaName and Zones.GetAreaName(area)
        if name then return name end
    end
    local Map = _G.C_Map
    if Map and Map.GetMapInfo then
        local ok, info = pcall(Map.GetMapInfo, uiMapID)
        if ok and info and info.name then return info.name end
    end
    return tostring(uiMapID)
end

local function nameTaken(name)
    local lower = tostring(name):lower()
    for _, entry in ipairs(landmarkList() or {}) do
        if tostring(entry.name):lower() == lower then return true end
    end
    for _, entry in ipairs(noteList() or {}) do
        if tostring(entry.name):lower() == lower then return true end
    end
    return false
end

--- The player must opt in twice before anything leaves the client: the Comms master switch and
--- this module's own share switch. Both default to off; receiving is always allowed.
local function canSend()
    local Comms = ns.Comms
    return settings().shareEnabled == true and Comms and type(Comms.IsSendEnabled) == "function"
        and Comms.IsSendEnabled() and type(Comms.Send) == "function"
end

-- Only landmarks we actually announced are revoked, and only to the group we announced them to.
-- Nothing here rebroadcasts a landmark received from somebody else.
local function sendRevoke(entries)
    if not canSend() then return false end
    local ids = {}
    for i = 1, #entries do
        local entry = entries[i]
        if entry and sharedByMe[entry.id] then ids[#ids + 1] = sanitizeId(entry.id) end
    end
    if #ids == 0 then return false end
    local payload = { count = #ids }
    for i = 1, #ids do payload[i .. ".id"] = ids[i] end
    ns.Comms.Send("LANDMARK_REVOKE", payload, lastShareChannel)
    for i = 1, #ids do sharedByMe[ids[i]] = nil end
    return true
end

---------------------------------------------------------------------------
-- Public landmark operations
---------------------------------------------------------------------------

--- ns.Landmarks.Add(name, uiMapID, x, y [, note [, owner]]) -> entry|nil
-- x and y are zone coordinates in 0..100, the convention Targets.AddCustom uses.
function M.Add(name, uiMapID, x, y, note, owner)
    name = tostring(name or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if name == "" then return nil end
    uiMapID, x, y = tonumber(uiMapID), tonumber(x), tonumber(y)
    if not uiMapID or not x or not y then return nil end
    x, y = max(0, min(100, x)), max(0, min(100, y))
    local list = landmarkList()
    if not list then return nil end
    if nameTaken(name) then
        Log.Print(L["A landmark or note named '%s' already exists."], name)
        return nil
    end
    if #list >= limit() then
        Log.Print(L["Landmark limit reached (%d). Remove one first."], limit())
        return nil
    end
    local entry = {
        id = playerName():gsub("[^%w]", "") .. "-" .. now() .. "-" .. math.random(1000, 9999),
        name = name, note = tostring(note or ""), uiMapID = uiMapID, x = x, y = y,
        icon = "landmark", createdAt = now(), owner = tostring(owner or playerName()),
    }
    list[#list + 1] = entry
    addPin(entry, false)
    Log.Print(L["Landmark added: %s"], name)
    if refreshPanel then refreshPanel() end
    return entry
end

--- ns.Landmarks.AddAtPlayer(name): drops a landmark at the current map position.
function M.AddAtPlayer(name)
    if inCombat() then Log.Print(L["Not possible in combat."]); return nil end
    local ui, x, y = playerPos()
    if not ui then
        Log.Print(L["No map coordinates available here. Open a map in a zone first."])
        return nil
    end
    return M.Add(name, ui, x, y)
end

function M.Remove(name)
    if inCombat() then Log.Print(L["Not possible in combat."]); return false end
    name = tostring(name or ""):lower()
    local list = landmarkList()
    if not list then return false end
    for i = #list, 1, -1 do
        local entry = list[i]
        if tostring(entry.name):lower() == name then
            local label = entry.name
            removePin(entry)
            remove(list, i)
            sendRevoke({ entry })
            receivedFrom[entry.id], receivedOriginalId[entry.id], sharedByMe[entry.id] = nil, nil, nil
            if selectedName and selectedName:lower() == name then selectedName = nil end
            Log.Print(L["Landmark removed: %s"], label)
            if refreshPanel then refreshPanel() end
            return true
        end
    end
    Log.Print(L["No landmark named '%s'."], name)
    return false
end

function M.List()
    local list = landmarkList() or {}
    if #list == 0 then Log.Print(L["No landmarks yet."]); return end
    Log.Print(L["Landmarks (%d/%d):"], #list, limit())
    for i, entry in ipairs(list) do
        local note = entry.note ~= "" and (" - " .. entry.note) or ""
        Log.Print(L["%d. %s%s - %s (%.1f, %.1f) by %s"], i, entry.name, note,
            zoneName(entry.uiMapID), entry.x, entry.y, tostring(entry.owner or ""))
    end
end

function M.Clear()
    local list = landmarkList()
    if not list then return false end
    sendRevoke(list)
    for _, entry in ipairs(list) do
        removePin(entry)
        receivedFrom[entry.id], receivedOriginalId[entry.id], sharedByMe[entry.id] = nil, nil, nil
    end
    for i = #list, 1, -1 do list[i] = nil end
    selectedName = nil
    Log.Print(L["All landmarks removed."])
    if refreshPanel then refreshPanel() end
    return true
end

function M.GetAll()
    return landmarkList() or {}
end

function M.ResetNotes()
    local list = noteList()
    if not list then return false end
    for _, entry in ipairs(list) do removePin(entry) end
    for i = #list, 1, -1 do list[i] = nil end
    byGuid, noteSeq = {}, 0
    Log.Print(L["Manual map notes cleared."])
    if refreshPanel then refreshPanel() end
    return true
end

function M.StatusLines()
    return {
        format(L["Landmarks: %d / %d"], #(landmarkList() or {}), limit()),
        format(L["Manual notes: %d"], #(noteList() or {})),
        format(L["Auto-accept shared landmarks: %s"], L[settings().autoAccept and "Enabled" or "Disabled"]),
        format(L["Landmark sharing: %s"], L[canSend() and "Enabled" or "Disabled"]),
    }
end

---------------------------------------------------------------------------
-- Sharing through Comms
---------------------------------------------------------------------------

function M.Share(channel)
    if inCombat() then Log.Print(L["Not possible in combat."]); return false end
    local Comms = ns.Comms
    if not (Comms and type(Comms.Send) == "function") then
        Log.Print(L["Sharing is not available."])
        return false
    end
    if not canSend() then
        Log.Print(L["Sharing is off: enable addon messages and landmark sharing in settings."])
        return false
    end
    local list = landmarkList() or {}
    if #list == 0 then Log.Print(L["No landmarks to share."]); return false end
    local target = tostring(channel or "PARTY"):upper()
    if target ~= "PARTY" and target ~= "RAID" then return false end
    local t = nowMs()
    if t - lastShare < SHARE_COOLDOWN then
        Log.Print(L["Please wait before sharing again."])
        return false
    end
    lastShare = t
    local payload = { count = #list }
    for i, entry in ipairs(list) do
        local key = i .. "."
        payload[key .. "id"] = sanitizeId(entry.id)
        payload[key .. "name"] = sanitizeLabel(entry.name)
        payload[key .. "note"] = sanitizeLabel(entry.note)
        payload[key .. "uiMapID"] = entry.uiMapID
        payload[key .. "x"] = entry.x
        payload[key .. "y"] = entry.y
        payload[key .. "icon"] = entry.icon
        payload[key .. "createdAt"] = entry.createdAt
        payload[key .. "owner"] = sanitizeLabel(entry.owner, playerName())
    end
    local ok = Comms.Send("LANDMARK_OFFER", payload, target)
    if ok then
        lastShareChannel = target
        -- Never claim a landmark we received as ours: those are never revoked or re-announced by us.
        for _, entry in ipairs(list) do
            if not receivedFrom[entry.id] then sharedByMe[entry.id] = true end
        end
        Log.Print(L["Shared %d landmarks with %s."], #list, target)
    end
    return ok
end

local function dropOldestOffer()
    while #offerOrder > OFFER_LIMIT do
        local id = remove(offerOrder, 1)
        offers[id], offerFrom[id] = nil, nil
    end
end

local function forgetOffer(id)
    offers[id], offerFrom[id] = nil, nil
    for i = #offerOrder, 1, -1 do if offerOrder[i] == id then remove(offerOrder, i) end end
end

-- One bounded message per sender per cooldown, for both offers and revokes.
local function allowedFrom(rawSender)
    local sender = sanitizeLabel(rawSender, L["Unknown sender"])
    local t = nowMs()
    if lastFrom[sender] and t - lastFrom[sender] < SHARE_COOLDOWN then return nil end
    lastFrom[sender] = t
    return sender
end

local function onOffer(rawSender, payload)
    if type(payload) ~= "table" then return end
    local sender = allowedFrom(rawSender)
    if not sender then return end
    local count = floor(tonumber(payload.count) or 0)
    if count < 1 or count > OFFER_LIMIT then return end
    for i = 1, count do
        local key = i .. "."
        local name = sanitizeLabel(payload[key .. "name"])
        local uiMapID = tonumber(payload[key .. "uiMapID"])
        local x, y = tonumber(payload[key .. "x"]), tonumber(payload[key .. "y"])
        if name ~= "" and uiMapID and x and y and x >= 0 and x <= 100 and y >= 0 and y <= 100 then
            local id = sanitizeId(payload[key .. "id"], sender .. "-" .. i)
            local note = sanitizeLabel(payload[key .. "note"])
            local owner = sanitizeLabel(payload[key .. "owner"], sender)
            if settings().autoAccept then
                -- Add rejects a name already used locally: a share never overwrites a local landmark,
                -- and adding it locally never announces it again.
                local added = M.Add(name, uiMapID, x, y, note, owner)
                if added then
                    receivedFrom[added.id], receivedOriginalId[added.id] = sender, id
                end
            else
                if not offers[id] then insert(offerOrder, id) end
                offers[id] = { name = name, note = note, uiMapID = uiMapID, x = x, y = y, owner = owner }
                offerFrom[id] = sender
                dropOldestOffer()
                local link = "|cff5fd7ff|HpqLm:" .. id .. "|h[" .. L["Accept"] .. "]|h|r"
                Log.Print(L["%s shared landmark '%s'. %s or type /pq landmark accept %s"],
                    sender, name, link, id)
            end
        end
    end
    if refreshPanel then refreshPanel() end
end

local function onRevoke(rawSender, payload)
    if type(payload) ~= "table" then return end
    local sender = allowedFrom(rawSender)
    if not sender then return end
    local count = floor(tonumber(payload.count) or 0)
    if count < 1 or count > OFFER_LIMIT then return end
    local list = landmarkList() or {}
    for i = 1, count do
        local id = sanitizeId(payload[i .. ".id"])
        for j = #list, 1, -1 do
            local entry = list[j]
            if receivedFrom[entry.id] == sender and receivedOriginalId[entry.id] == id then
                local label = entry.name
                removePin(entry)
                remove(list, j)
                receivedFrom[entry.id], receivedOriginalId[entry.id] = nil, nil
                Log.Print(L["%s revoked landmark '%s'."], sender, label)
                break
            end
        end
        if offerFrom[id] == sender then forgetOffer(id) end
    end
    if refreshPanel then refreshPanel() end
end

-- A revived legacy "landmark" message is treated as an offer; no kind ever re-announces it.
local onLandmark = onOffer

function M.Accept(id)
    if inCombat() then Log.Print(L["Not possible in combat."]); return false end
    id = tostring(id or "")
    local entry = offers[id]
    if not entry then Log.Print(L["No pending landmark with id %s."], id); return false end
    local sender = offerFrom[id]
    local added = M.Add(entry.name, entry.uiMapID, entry.x, entry.y, entry.note, entry.owner)
    forgetOffer(id)
    if added then
        receivedFrom[added.id], receivedOriginalId[added.id] = sender, id
    end
    if refreshPanel then refreshPanel() end
    return added ~= nil
end

function M.Decline(id)
    id = tostring(id or "")
    if not offers[id] then return false end
    forgetOffer(id)
    Log.Print(L["Landmark offer declined."])
    if refreshPanel then refreshPanel() end
    return true
end

---------------------------------------------------------------------------
-- Group membership: a sender who leaves the group loses the landmarks they gave us
---------------------------------------------------------------------------

local function groupMembers()
    local members = { [tostring(playerName()):lower()] = true }
    local count = _G.GetNumGroupMembers and _G.GetNumGroupMembers() or 0
    local inRaid = _G.IsInRaid and _G.IsInRaid() and true or false
    for i = 1, count do
        local name
        if inRaid and type(_G.GetRaidRosterInfo) == "function" then
            name = select(1, _G.GetRaidRosterInfo(i))
        elseif type(_G.UnitName) == "function" then
            name = _G.UnitName("party" .. i)
        end
        if ns.Compat and ns.Compat.Plain then name = ns.Compat.Plain(name) end
        if name then members[tostring(name):lower()] = true end
    end
    return members
end

local function onRosterUpdate()
    local members = groupMembers()
    local list = landmarkList() or {}
    local changed = false
    for i = #list, 1, -1 do
        local entry = list[i]
        local sender = receivedFrom[entry.id]
        if sender and not members[tostring(sender):lower()] then
            removePin(entry)
            remove(list, i)
            receivedFrom[entry.id], receivedOriginalId[entry.id], sharedByMe[entry.id] = nil, nil, nil
            changed = true
        end
    end
    for id, sender in pairs(offerFrom) do
        if not members[tostring(sender):lower()] then forgetOffer(id); changed = true end
    end
    if changed then
        Log.Print(L["Removed landmarks from players who left the group."])
        if refreshPanel then refreshPanel() end
    end
end

---------------------------------------------------------------------------
-- Chat commands
---------------------------------------------------------------------------

M.COMMAND_LINES = {
    L["/pq landmark <name> - drop a named landmark at your position"],
    L["/pq landmark remove <name> - remove a landmark"],
    L["/pq landmark list - list your landmarks"],
    L["/pq landmark clear - remove all landmarks"],
    L["/pq landmark accept <id> - accept a shared landmark"],
    L["/pq mark <name> - alias for /pq landmark"],
    L["/pq notes map reset - remove manual map notes"],
}

local function addCommandLines()
    for _, line in ipairs(M.COMMAND_LINES) do
        local known = false
        for _, existing in ipairs(ns.COMMAND_LINES or {}) do
            if existing == line then known = true; break end
        end
        if not known then
            ns.COMMAND_LINES = ns.COMMAND_LINES or {}
            ns.COMMAND_LINES[#ns.COMMAND_LINES + 1] = line
        end
    end
end

function M.Command(arg)
    local text = tostring(arg or ""):gsub("^%s+", ""):gsub("%s+$", "")
    local word, rest = text:match("^(%S+)%s*(.-)$")
    word = (word or ""):lower()
    if word == "" or word == "help" then
        for _, line in ipairs(M.COMMAND_LINES) do Log.Print("%s", line) end
        return
    end
    if word == "list" then M.List(); return end
    if word == "clear" then M.Clear(); return end
    if word == "remove" or word == "delete" then
        if rest == "" then Log.Print(L["Usage: %s"], M.COMMAND_LINES[2]); return end
        M.Remove(rest)
        return
    end
    if word == "accept" then M.Accept(rest); return end
    if word == "decline" then M.Decline(rest); return end
    if word == "share" then M.Share(rest == "raid" and "RAID" or "PARTY"); return end
    M.AddAtPlayer(text)
end

function M.NotesCommand(arg)
    local text = tostring(arg or ""):lower()
    if text == "map reset" or text == "reset" then
        M.ResetNotes()
    else
        Log.Print(L["Usage: %s"], L["/pq notes map reset - remove manual map notes"])
    end
end

---------------------------------------------------------------------------
-- Manual Shift-click notes
---------------------------------------------------------------------------

local tooltipHooked, clickHooked, hyperlinkHooked, current = false, false, false, nil

local function addNote(info, ui, x, y)
    if byGuid[info.guid] then
        Log.Print(L["A note already exists for %s."], info.name)
        return nil
    end
    local list = noteList()
    if not list then return nil end
    if #list >= NOTE_LIMIT then
        Log.Print(L["Manual note limit reached (%d)."], NOTE_LIMIT)
        return nil
    end
    noteSeq = noteSeq + 1
    local entry = {
        id = "note-" .. noteSeq, name = info.name, note = L["Manual note"], uiMapID = ui,
        x = x, y = y, icon = "note", createdAt = now(), owner = playerName(), guid = info.guid,
    }
    list[#list + 1] = entry
    byGuid[info.guid] = entry.id
    addPin(entry, true)
    Log.Print(L["Note added: %s"], info.name)
    if refreshPanel then refreshPanel() end
    return entry
end

local function onTooltipUnit(tooltip)
    if inCombat() or not (tooltip and tooltip.GetUnit) then return end
    local ok, _, unit = pcall(tooltip.GetUnit, tooltip)
    if not ok or not unit then return end
    local guid = _G.UnitGUID and _G.UnitGUID(unit)
    if ns.Compat and ns.Compat.IsSecret and ns.Compat.IsSecret(guid) then return end
    if type(guid) ~= "string" or not guid:match("^%a+%-") then return end
    local name = _G.UnitName and _G.UnitName(unit)
    if ns.Compat and ns.Compat.IsSecret and ns.Compat.IsSecret(name) then name = nil end
    current = { guid = guid, name = tostring(name or unit), t = nowMs() }
end

local function onMouseUp()
    if not (_G.IsShiftKeyDown and _G.IsShiftKeyDown()) or inCombat() then return end
    local info = current
    current = nil
    if not info or nowMs() - info.t > 5000 then return end
    local ui, x, y = playerPos()
    if not ui then
        Log.Print(L["No map coordinates available here. Open a map in a zone first."])
        return
    end
    addNote(info, ui, x, y)
end

local function hookClicks()
    if clickHooked then return end
    local World = _G.WorldFrame
    if World and World.HookScript then
        if pcall(World.HookScript, World, "OnMouseUp", onMouseUp) then clickHooked = true end
    end
    local tip = _G.GameTooltip
    if tip and tip.HookScript then pcall(tip.HookScript, tip, "OnMouseUp", onMouseUp) end
end

local function hookHyperlink()
    local hook = _G.hooksecurefunc
    if hyperlinkHooked or type(hook) ~= "function" then return end
    if type(_G.ChatFrame_OnHyperlinkShow) ~= "function" then return end
    hyperlinkHooked = true
    hook("ChatFrame_OnHyperlinkShow", function(_, link, _, button)
        local id = type(link) == "string" and link:match("^pqLm:(.+)$")
        if id and button == "LeftButton" then M.Accept(id) end
    end)
end

---------------------------------------------------------------------------
-- MainWindow tab
---------------------------------------------------------------------------

local function create(kind, parent, template)
    if type(_G.CreateFrame) ~= "function" then return nil end
    local ok, frame = pcall(_G.CreateFrame, kind, nil, parent, template)
    if ok and frame then return frame end
    local ok2, plain = pcall(_G.CreateFrame, kind, nil, parent)
    if ok2 then return plain end
    return nil
end

local function frameWidth(frame, fallback)
    if type(frame) ~= "table" and type(frame) ~= "userdata" then return fallback end
    local ok, w = pcall(function() return frame:GetWidth() end)
    if ok and tonumber(w) and w > 0 then return w end
    return fallback
end

local function setWidth(frame, w)
    if frame and type(frame.SetWidth) == "function" then frame:SetWidth(w) end
end

local function clearPoints(frame)
    if frame and type(frame.ClearAllPoints) == "function" then frame:ClearAllPoints() end
end

local function buildPanel(panel)
    if not panel then return nil end
    landmarkPanel = panel
    local pad, gap = 10, 4
    local inner = max(frameWidth(panel, 380) - pad * 2, 200)

    local addBox = create("EditBox", panel, "InputBoxTemplate")
    if not addBox then return nil end
    addBox:SetSize(inner * 0.46, 24)
    addBox:SetPoint("TOPLEFT", panel, "TOPLEFT", pad, -16)
    addBox:SetAutoFocus(false)
    addBox:SetText(L["Landmark name"])

    -- Buttons anchor to the control on their left and take a fraction of the panel width, so they
    -- stay inside even when the window is shrunk to its minimum (no hard-coded x=586 style offsets).
    local function button(label, anchor, x, y, width, onClick)
        local b = create("Button", panel, "UIPanelButtonTemplate")
        if not b then return nil end
        b:SetSize(max(width, 40), 24)
        if anchor then
            b:SetPoint("TOPLEFT", anchor, "TOPRIGHT", x, y)
        else
            b:SetPoint("TOPLEFT", panel, "TOPLEFT", x, y)
        end
        b:SetText(label)
        b:SetScript("OnClick", onClick)
        return b
    end

    local addButton = button(L["Add at player"], addBox, gap, 0, inner * 0.25, function()
        M.AddAtPlayer(addBox:GetText())
        addBox:SetText("")
        if refreshPanel then refreshPanel() end
    end)
    local removeButton = button(L["Remove"], addButton, gap, 0, inner * 0.25, function()
        if selectedName then M.Remove(selectedName) else Log.Print(L["Select a landmark first."]) end
    end)
    local shareWidth = (inner - 2 * gap) * 0.29
    local partyButton = button(L["Share party"], nil, pad, -46, shareWidth, function()
        M.Share("PARTY")
        if refreshPanel then refreshPanel() end
    end)
    local raidButton = button(L["Share raid"], partyButton, gap, 0, shareWidth, function()
        M.Share("RAID")
        if refreshPanel then refreshPanel() end
    end)
    button(L["Clear all landmarks"], raidButton, gap, 0, inner - 2 * gap - shareWidth * 2, function()
        M.Clear()
    end)

    local scroll = create("ScrollFrame", panel, "UIPanelScrollFrameTemplate")
    if not scroll then return nil end
    scroll:SetPoint("TOPLEFT", panel, "TOPLEFT", pad, -76)
    scroll:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -28, 12)
    local content = create("Frame", scroll)
    if not content then return nil end
    scroll:SetScrollChild(content)

    local function header(font)
        local fs = content:CreateFontString(nil, "ARTWORK", font)
        fs:SetPoint("TOPLEFT", content, "TOPLEFT", 4, 0)
        setWidth(fs, max(frameWidth(content, inner) - 14, 100))
        return fs
    end
    local landmarkHeader = header("GameFontNormalSmall")
    local noteHeader = header("GameFontNormalSmall")
    local empty = header("GameFontDisableSmall")
    empty:SetText(L["No landmarks yet."])

    -- Rows are created only when data needs them. The cap covers every landmark the profile can
    -- hold plus all pending offers and manual notes, instead of the old fixed 14.
    local rows = {}
    local function getRow(i)
        local row = rows[i]
        if row then return row end
        if i > limit() + OFFER_LIMIT + NOTE_LIMIT then return nil end
        row = create("Button", content)
        if not row then return nil end
        row:SetHeight(38)
        row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
        row:SetPoint("RIGHT", content, "RIGHT", 0, 0)
        row:SetScript("OnClick", function()
            if row.kind == "landmark" and row.id then
                selectedName = row.id
                if panelRefresh then panelRefresh() end
            end
        end)
        row.title = row:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
        row.title:SetPoint("TOPLEFT", row, "TOPLEFT", 4, -4)
        row.detail = row:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
        row.detail:SetPoint("TOPLEFT", row, "TOPLEFT", 4, -20)
        -- Offer actions live on the row and are anchored to its right edge.
        local actionW = max(min(frameWidth(content, inner) * 0.22, 96), 46)
        local accept = create("Button", row, "UIPanelButtonTemplate")
        if accept then
            accept:SetSize(actionW, 22)
            accept:SetPoint("TOPRIGHT", row, "TOPRIGHT", -6, -3)
            accept:SetText(L["Accept"])
            accept:SetScript("OnClick", function()
                M.Accept(row.offerId)
                if refreshPanel then refreshPanel() end
            end)
            accept:Hide()
        end
        local decline = create("Button", row, "UIPanelButtonTemplate")
        if decline then
            decline:SetSize(actionW, 22)
            decline:SetPoint("TOPRIGHT", row, "TOPRIGHT", -10 - actionW, -3)
            decline:SetText(L["Decline"])
            decline:SetScript("OnClick", function()
                M.Decline(row.offerId)
                if refreshPanel then refreshPanel() end
            end)
            decline:Hide()
        end
        row.accept, row.decline = accept, decline
        rows[i] = row
        return row
    end

    panelRefresh = function()
        local list = landmarkList() or {}
        local notes = noteList() or {}
        local offered, available = {}, M.GetOffers()
        for _, id in ipairs(offerOrder) do
            if available[id] then offered[#offered + 1] = id end
        end
        local cw = max(frameWidth(scroll, inner + 18) - 18, 200)
        content:SetWidth(cw)
        local actionW = max(min(cw * 0.22, 96), 46)
        local textW = max(cw - 14, 100)
        local y, used = 0, 0

        local function placeRow(row)
            clearPoints(row)
            row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -y)
            row:SetPoint("RIGHT", content, "RIGHT", 0, 0)
            setWidth(row.title, textW)
            setWidth(row.detail, textW)
            y = y + 38
        end
        local function placeHeader(fs, text)
            clearPoints(fs)
            fs:SetPoint("TOPLEFT", content, "TOPLEFT", 4, -y)
            setWidth(fs, textW)
            fs:SetText(text)
            y = y + 20
        end

        -- Pending shares come first, each with its own Accept and Decline buttons.
        for _, id in ipairs(offered) do
            local entry = offers[id]
            local row = getRow(used + 1)
            if not row then break end
            used = used + 1
            row.kind, row.id, row.offerId = "offer", nil, id
            placeRow(row)
            local offerW = max(textW - 2 * actionW - 12, 60)
            setWidth(row.title, offerW)
            setWidth(row.detail, offerW)
            row.title:SetText(format(L["%s  (%s)"], entry.name,
                tostring(offerFrom[id] or L["Unknown sender"])))
            row.detail:SetText(format(L["%.1f, %.1f  |  %s  |  %s"], entry.x, entry.y,
                tostring(entry.note or ""), zoneName(entry.uiMapID)))
            if row.accept then row.accept:Show() end
            if row.decline then row.decline:Show() end
            row:Show()
        end

        placeHeader(landmarkHeader, format(L["Landmarks (%d/%d):"], #list, limit()))
        if #list == 0 then
            clearPoints(empty)
            empty:SetPoint("TOPLEFT", content, "TOPLEFT", 4, -y)
            setWidth(empty, textW)
            empty:Show()
            y = y + 18
        else
            empty:Hide()
        end
        for _, entry in ipairs(list) do
            local row = getRow(used + 1)
            if not row then break end
            used = used + 1
            row.kind, row.id, row.offerId = "landmark", entry.name, nil
            placeRow(row)
            row.title:SetText(format(L["%s  (%s)"], entry.name, zoneName(entry.uiMapID)))
            row.detail:SetText(format(L["%.1f, %.1f  |  %s  |  %s"], entry.x, entry.y,
                tostring(entry.note or ""), tostring(entry.owner or "")))
            if row.accept then row.accept:Hide() end
            if row.decline then row.decline:Hide() end
            row:Show()
        end

        placeHeader(noteHeader, format(L["Manual notes: %d"], #notes))
        for _, entry in ipairs(notes) do
            local row = getRow(used + 1)
            if not row then break end
            used = used + 1
            row.kind, row.id, row.offerId = "note", nil, nil
            placeRow(row)
            row.title:SetText(format(L["%s  (%s)"], format(L["Note: %s"], entry.name),
                zoneName(entry.uiMapID)))
            row.detail:SetText(format(L["%.1f, %.1f  |  %s  |  %s"], entry.x, entry.y,
                tostring(entry.note or ""), tostring(entry.owner or "")))
            if row.accept then row.accept:Hide() end
            if row.decline then row.decline:Hide() end
            row:Show()
        end

        for i = used + 1, #rows do rows[i]:Hide() end
        content:SetHeight(max(y, 1))
    end

    refreshPanel = function()
        local refresh = panelRefresh
        if not (landmarkPanel and refresh) then return end
        if inCombat() then return end
        local ok, visible = pcall(function() return landmarkPanel:IsVisible() end)
        if ok and not visible then return end
        refresh()
    end
    M.RefreshPanel = refreshPanel
    panel:SetScript("OnShow", panelRefresh)
    panelRefresh()
    return panel
end

local function onRefreshEvent()
    if refreshPanel then refreshPanel() end
end

local function onSettingChanged(_, path)
    if type(path) == "string" and sub(path, 1, 12) == "landmarkOpts" then
        onRefreshEvent()
    end
end

local function registerTab()
    if tabRegistered then return true end
    local W = ns.MainWindow
    if not (W and type(W.RegisterTab) == "function") then return false end
    if W.RegisterTab("landmarks", L["Landmarks"], buildPanel) then
        M.tabKey = "landmarks"
    elseif W.RegisterTab("pandaLandmarks", L["Landmarks"], buildPanel) then
        M.tabKey = "pandaLandmarks"
    else
        return false
    end
    tabRegistered = true
    return true
end

-- Register while the TOC is still loading: MainWindow refuses tabs after its own frame exists.
registerTab()

--- Show(): open this module's top tab in MainWindow.
function M.Show()
    local W = ns.MainWindow
    return W and type(W.Open) == "function" and W.Open(M.tabKey or "pandaLandmarks") or false
end

---------------------------------------------------------------------------
-- Options group
---------------------------------------------------------------------------

function M.BuildOptions()
    return {
        type = "group",
        name = L["Landmarks"],
        order = 55,
        args = {
            autoAccept = {
                type = "toggle",
                name = L["Auto-accept shared landmarks"],
                desc = L["Apply shared landmarks immediately instead of asking for each one."],
                get = function() return settings().autoAccept and true or false end,
                set = function(_, value)
                    if ns.Options and ns.Options.Set then
                        ns.Options.Set("landmarkOpts.autoAccept", value and true or false)
                    else
                        settings().autoAccept = value and true or false
                    end
                end,
            },
            shareEnabled = {
                type = "toggle",
                name = L["Allow sharing landmarks (opt-in)"],
                desc = L["Off by default. Sharing also requires the Addon Messages opt-in; nothing is sent automatically."],
                get = function() return settings().shareEnabled and true or false end,
                set = function(_, value)
                    if ns.Options and ns.Options.Set then
                        ns.Options.Set("landmarkOpts.shareEnabled", value and true or false)
                    else
                        settings().shareEnabled = value and true or false
                    end
                end,
            },
            maximum = {
                type = "range",
                name = L["Maximum landmarks"],
                desc = L["How many named landmarks this profile keeps (20 to 200)."],
                min = 20, max = 200, step = 10,
                get = function() return limit() end,
                set = function(_, value)
                    local v = floor(tonumber(value) or 200)
                    if v < 20 then v = 20 elseif v > 200 then v = 200 end
                    if ns.Options and ns.Options.Set then
                        ns.Options.Set("landmarkOpts.max", v)
                    else
                        settings().max = v
                    end
                    local list = landmarkList() or {}
                    while #list > v do removePin(remove(list, 1)) end
                    if refreshPanel then refreshPanel() end
                end,
            },
            clear = {
                type = "execute",
                name = L["Clear all landmarks"],
                func = function() M.Clear() end,
            },
        },
    }
end

---------------------------------------------------------------------------
-- Lifecycle
---------------------------------------------------------------------------

function M:OnInitialize()
    local PQ = ns.PQ
    if PQ and PQ.commands then
        PQ.commands.landmark = M.Command
        PQ.commands.mark = M.Command
        -- Chain rather than clobber: another native feature may own the plain /pq notes verb.
        local previousNotes = PQ.commands.notes
        PQ.commands.notes = function(rest)
            local text = tostring(rest or ""):lower()
            if text:match("^map%s+reset$") or text == "reset" then return M.NotesCommand(rest) end
            if previousNotes then return previousNotes(rest) end
            M.NotesCommand(rest)
        end
    end
    addCommandLines()
    if ns.Options and ns.Options.AddSection then ns.Options.AddSection("landmarks", M.BuildOptions) end
    registerTab()
    restorePins()
    if refreshPanel then refreshPanel() end
end

function M:OnEnable()
    registerTab()
    if M.RegisterMessage then
        -- Register a stable function: refreshPanel is nil until the tab is actually built.
        M:RegisterMessage("PQ_DB_READY", onRefreshEvent)
        M:RegisterMessage("PQ_SETTING_CHANGED", onSettingChanged)
    end
    if ns.Comms and ns.Comms.Register then
        ns.Comms.Register("LANDMARK_OFFER", onOffer)
        ns.Comms.Register("LANDMARK_REVOKE", onRevoke)
        ns.Comms.Register("landmark", onLandmark)       -- tolerate the earlier simple kind
    end
    if ns.Compat and ns.Compat.RegisterEvent then
        ns.Compat.RegisterEvent(M, "GROUP_ROSTER_UPDATE", onRosterUpdate)
        ns.Compat.RegisterEvent(M, "PLAYER_REGEN_ENABLED", onRefreshEvent)
    elseif M.RegisterEvent then
        M:RegisterEvent("GROUP_ROSTER_UPDATE", onRosterUpdate)
        M:RegisterEvent("PLAYER_REGEN_ENABLED", onRefreshEvent)
    end
    if ns.Compat and ns.Compat.HookTooltip and _G.GameTooltip and not tooltipHooked then
        tooltipHooked = true
        pcall(ns.Compat.HookTooltip, _G.GameTooltip, "Unit", onTooltipUnit)
    end
    hookClicks()
    hookHyperlink()
    restorePins()
end

function M:OnDisable()
    if ns.Comms and ns.Comms.Unregister then
        ns.Comms.Unregister("LANDMARK_OFFER", onOffer)
        ns.Comms.Unregister("LANDMARK_REVOKE", onRevoke)
        ns.Comms.Unregister("landmark", onLandmark)
    end
    if M.UnregisterMessage then
        pcall(M.UnregisterMessage, M, "PQ_DB_READY")
        pcall(M.UnregisterMessage, M, "PQ_SETTING_CHANGED")
    end
    if M.UnregisterEvent then
        pcall(M.UnregisterEvent, M, "GROUP_ROSTER_UPDATE")
        pcall(M.UnregisterEvent, M, "PLAYER_REGEN_ENABLED")
    end
    clearPins()
end

function M.OnProfileChanged()
    if refreshPanel then refreshPanel() end
end

-- Diagnostic helper: the id of a pending offer, for the click-to-accept link and the chat command.
function M.GetOffers()
    local out = {}
    for id, entry in pairs(offers) do out[id] = entry end
    return out
end
