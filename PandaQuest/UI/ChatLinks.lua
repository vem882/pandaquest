-- UI/ChatLinks.lua: chat integration for PandaQuest quests.
--
-- A link uses the client's native quest hyperlink: |Hquest:<id>:<level>|h[PandaQuest: <name>]|h
-- The game itself draws the tooltip and handles a click on it, so no custom link type and no
-- global SetHyperlink replacement is needed. A post-hook on the tooltip only adds the portal
-- page line; a post-hook on ChatFrame_OnHyperlinkShow opens the Arrow's context menu on right
-- click and inserts the link into an open chat edit box on shift-click.
--
-- ONE filter function is registered for the chat events it cares about and branches on `event`;
-- it never rewrites a message twice and it only hides repeated quest-spam lines when asked to.
-- Ordinary chat from anybody is never hidden; it is merely given clickable quest links.
--
-- Announcements are OFF for each of the three kinds until the player opts into that kind, and
-- the channel defaults to PARTY. Guild, officer, whisper and BNet channels need an explicit
-- switch, so the promise that PandaQuest sends nothing by default stays true.
--
-- Nothing here sends addon messages: ns.Comms owns that transport.
local _, ns = ...
local L = ns.L
local Log = ns.Log

local M = ns.PQ:GetModule("ChatLinks")   -- an AceAddon module (Core/Const.lua)
ns.ChatLinks = M

local type, pairs, tonumber, tostring = type, pairs, tonumber, tostring
local format, match, gsub, lower, find = string.format, string.match, string.gsub, string.lower, string.find

local LINK_FORMAT = "|Hquest:%d:%d|h%s|h"
local SPAM_WINDOW = 6                   -- seconds a repeated quest line is remembered
local ANNOUNCE_WINDOW = 2               -- ... and a repeated announcement is suppressed
local PRUNE_AT = 128                    -- prune the seen tables at this size

local CHANNELS = { "PARTY", "RAID", "INSTANCE", "SAY", "YELL" }
local ANNOUNCE_OPTION = { accepted = "announceAccepted", complete = "announceComplete",
                          progress = "announceProgress" }
local FALLBACK = { enableLinks = true, enableFilter = true, suppressSpam = false,
                   announceAccepted = false, announceComplete = false, announceProgress = false,
                   channel = "PARTY", allowPrivateChannels = false }

local enabled = false
local filterRegistered = false
local clickHooked = false
local activeLink = setmetatable({}, { __mode = "k" })   -- tooltip -> the link it was shown
local addedAt = setmetatable({}, { __mode = "k" })      -- tooltip -> { link, t }
local seen = {}         -- lowercased chat line -> time it passed the filter
local sent = {}         -- lowercased announcement -> time we sent it
local progress = {}     -- questID -> { sum, done, complete }
local announced = {}    -- questID -> { kind, t }
local wasComplete = {}  -- questID -> bool, seeded without announcing at login

local function now()
    local Compat = ns.Compat
    local ms = Compat and type(Compat.NowMs) == "function" and Compat.NowMs() or 0
    return (tonumber(ms) or 0) / 1000
end

local function settings()
    local PQ = ns.PQ
    local profile = PQ and PQ.db and PQ.db.profile
    return (profile and (profile.chatLinks or profile.chat)) or FALLBACK
end

local function option(key)
    local value = settings()[key]
    if value == nil then return FALLBACK[key] end
    return value
end

---------------------------------------------------------------------------
-- Links and names
---------------------------------------------------------------------------

local function questName(questID)
    questID = tonumber(questID)
    if not questID then return nil end
    -- The live log knows the title first; the catalog covers quests we are not on, and the
    -- database is the last resort before printing a bare id.
    local QL = ns.QuestLog
    local entry = QL and type(QL.GetQuest) == "function" and QL.GetQuest(questID)
    if entry and entry.title then return entry.title end
    local Catalog = ns.QuestCatalog
    if Catalog and type(Catalog.Get) == "function" then
        local record = Catalog.Get(questID)
        if record and record.name then return record.name end
    end
    if ns.DB and type(ns.DB.GetQuestField) == "function" then
        local ok, name = pcall(ns.DB.GetQuestField, questID, "name")
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    return nil
end
M.QuestName = questName

local function questLevel(questID)
    local QL = ns.QuestLog
    local entry = QL and type(QL.GetQuest) == "function" and QL.GetQuest(questID)
    if entry then
        local level = tonumber(entry.level)
        if level then return level end
    end
    local Catalog = ns.QuestCatalog
    if Catalog and type(Catalog.Get) == "function" then
        local record = Catalog.Get(questID)
        if record then
            local level = tonumber(record.level)
            if level then return level end
        end
    end
    if ns.DB and type(ns.DB.GetQuestField) == "function" then
        local ok, level = pcall(ns.DB.GetQuestField, questID, "questLevel")
        if ok then
            level = tonumber(level)
            if level then return level end
        end
    end
    return 0
end
M.QuestLevel = questLevel

--- ChatLinks.Link(questID) -> a native quest hyperlink, or nil for an invalid id.
function M.Link(questID)
    questID = tonumber(questID)
    if not questID or questID <= 0 then return nil end
    local name = questName(questID) or format("#%d", questID)
    return format(LINK_FORMAT, questID, questLevel(questID), format(L["[PandaQuest: %s]"], name))
end

-- Native quest links and links made by an older build both parse, so a link already sitting in
-- chat is never turned into a second, differently shaped link.
local function parseLink(link)
    if type(link) ~= "string" then return nil end
    local id = match(link, "^|Hquest:(%d+):") or match(link, "pandaquest:quest:(%d+)")
    return tonumber(id)
end
M.ParseLink = parseLink

local function activeEdit()
    local get = _G.ChatEdit_GetActiveWindow
    if type(get) ~= "function" then return nil end
    local ok, box = pcall(get)
    if ok and type(box) == "table" and type(box.Insert) == "function" then return box end
    return nil
end
M.ActiveEdit = activeEdit

local function insertLink(link)
    local box = activeEdit()
    if not box then return false end
    local text = box.GetText and box:GetText() or ""
    if type(text) == "string" and find(text, link, 1, true) then return false end
    box:Insert(link)
    return true
end
M.InsertLink = insertLink

--- ChatLinks.PrintLink(questID) -> bool. This is what /pq link calls: it prints the link into
-- chat. Insertion into an open chat edit box is the separate InsertLink() path (menu / shift).
function M.PrintLink(questID)
    local link = M.Link(questID)
    if not link then
        Log.Print(L["No quest with ID %d is known."], tonumber(questID) or 0)
        return false
    end
    Log.Print(L["Quest link: %s"], link)
    return true
end

---------------------------------------------------------------------------
-- Tooltip and click
---------------------------------------------------------------------------

local function portalURL(questID)
    local W = ns.Wowhead
    if not (W and type(W.QuestUrl) == "function") then return nil end
    local ok, url = pcall(W.QuestUrl, questID)
    if ok then return url end
    return nil
end

local function appendLines(tooltip, link)
    local questID = parseLink(link)
    if not questID or type(tooltip.AddLine) ~= "function" then return end
    local t = now()
    local last = addedAt[tooltip]
    if last and last.link == link and (t - last.t) < 0.5 then return end
    addedAt[tooltip] = { link = link, t = t }
    local url = portalURL(questID)
    if url then tooltip:AddLine(format(L["Page: %s"], url), 0.72, 0.72, 0.72, true) end
    if type(tooltip.Show) == "function" then tooltip:Show() end
end

-- The client fills native quest tooltips itself. Compat.HookTooltip covers the clients whose
-- post-calls are dispatched centrally; the SetHyperlink post-hook tells us which quest link the
-- tooltip is showing on the classic clients, so the portal line can be added once.
local function onTooltipSet(tooltip)
    local link = activeLink[tooltip]
    if link then appendLines(tooltip, link) end
end

local function hookTooltip(tooltip)
    if not tooltip then return end
    pcall(ns.Compat.HookTooltip, tooltip, "Item", onTooltipSet)
    local hook = _G.hooksecurefunc
    if type(hook) == "function" and type(tooltip.SetHyperlink) == "function" then
        pcall(hook, tooltip, "SetHyperlink", function(self, link)
            local questID = parseLink(link)
            if questID then
                activeLink[self] = link
                if enabled and option("enableLinks") then appendLines(self, link) end
            else
                activeLink[self] = nil
            end
        end)
    end
    if type(tooltip.HookScript) == "function" then
        pcall(tooltip.HookScript, tooltip, "OnHide", function(self) activeLink[self] = nil end)
    end
end

local function questMenu(owner, questID)
    local link = M.Link(questID)
    local menu = {
        { text = format(L["PandaQuest: %s"], questName(questID) or format("#%d", questID)), isTitle = true },
        { text = L["Open in quest browser"], notCheckable = true, func = function()
            if ns.QuestBrowser and type(ns.QuestBrowser.Open) == "function" then
                ns.QuestBrowser.Open(questID)
            end
        end },
        { text = L["Copy the portal page link"], notCheckable = true, func = function()
            local url = portalURL(questID)
            if url and ns.Wowhead and type(ns.Wowhead.ShowCopyDialog) == "function" then
                ns.Wowhead.ShowCopyDialog(url)
            end
        end },
        { text = L["Insert the quest link into chat"], notCheckable = true, func = function()
            if link then insertLink(link) end
        end },
    }
    if type(ns.Arrow.ShowContextMenu) == "function" then
        ns.Arrow.ShowContextMenu(owner or _G.UIParent, menu)
    end
    M.lastMenu = menu
    return menu
end
M.QuestMenu = questMenu

local function onHyperlinkClick(_, link, _, button)
    if not (enabled and option("enableLinks")) then return end
    local questID = parseLink(link)
    if not questID then return end
    if button == "RightButton" then
        questMenu(nil, questID)
    elseif type(_G.IsShiftKeyDown) == "function" and _G.IsShiftKeyDown() then
        -- The client normally inserts a native quest link itself; only fill in the gap when
        -- no chat window currently has the link. ChatEdit_GetActiveWindow decides that.
        insertLink(link)
    end
end

---------------------------------------------------------------------------
-- One chat filter, branching on the event
---------------------------------------------------------------------------

local function escapePattern(text)
    return (gsub(text, "([^%w])", "%%%1"))
end

local base = ns.Const and ns.Const.HUB_BASE or nil
local urlPattern = base and (escapePattern(base) .. "quests/(%d+)") or nil

-- Returns the quest id when this line is a plain pq:<id> mention or a portal quest URL.
local function questSpamID(msg)
    if type(msg) ~= "string" then return nil end
    local id = match(msg, "pq:(%d+)")
    if id then return tonumber(id) end
    if urlPattern then
        id = match(msg, urlPattern)
        if id then return tonumber(id) end
    end
    return nil
end

local function linkify(msg)
    local changed = false
    local out = gsub(msg, "pq:(%d+)", function(id)
        local link = M.Link(tonumber(id))
        if link then changed = true end
        return link or ("pq:" .. id)
    end)
    if urlPattern then
        out = gsub(out, urlPattern, function(id)
            local link = M.Link(tonumber(id))
            if link then changed = true end
            return link or (base .. "quests/" .. id)
        end)
    end
    return out, changed
end

local function prune(tableToPrune, t)
    local count = 0
    for _ in pairs(tableToPrune) do count = count + 1 end
    if count < PRUNE_AT then return end
    for key, when in pairs(tableToPrune) do
        if t - when > SPAM_WINDOW then tableToPrune[key] = nil end
    end
end

-- Registered once per event, never twice for the same event: this single function does both
-- the rewriting and the optional suppression and selects its behaviour from `event`.
local function chatFilter(_, event, msg, sender, ...)
    if not (enabled and option("enableFilter") and option("enableLinks")) then
        return false, msg, sender, ...
    end
    local questID = questSpamID(msg)
    if not questID then return false, msg, sender, ... end
    -- Never touch a line that is already a quest hyperlink (ours or Blizzard's).
    if find(msg, "|Hquest:", 1, true) or find(msg, "|Hpandaquest:quest:", 1, true) then
        return false, msg, sender, ...
    end
    local t = now()
    local key = lower(tostring(msg))
    local whisper = event == "CHAT_MSG_WHISPER" or event == "CHAT_MSG_BN_WHISPER"
    local repeatSeen = seen[key] and (t - seen[key]) < SPAM_WINDOW
    local repeatSent = sent[key] and (t - sent[key]) < SPAM_WINDOW
    -- A direct message is never hidden, even with the spam switch on. Only repeated quest-spam
    -- lines in public channels can be suppressed, and only when the option asks for it.
    if option("suppressSpam") and not whisper and (repeatSeen or repeatSent) then return true end
    seen[key] = t
    prune(seen, t)
    local out, changed = linkify(msg)
    if not changed then return false, msg, sender, ... end
    return false, out, sender, ...
end
M.Filter = chatFilter

local FILTER_EVENTS = {
    "CHAT_MSG_SAY", "CHAT_MSG_YELL", "CHAT_MSG_PARTY", "CHAT_MSG_PARTY_LEADER",
    "CHAT_MSG_RAID", "CHAT_MSG_RAID_LEADER", "CHAT_MSG_GUILD", "CHAT_MSG_CHANNEL",
    "CHAT_MSG_WHISPER", "CHAT_MSG_BN_WHISPER",
}

local function installFilter()
    local add = _G.ChatFrame_AddMessageEventFilter
    if type(add) ~= "function" or filterRegistered then return end
    for i = 1, #FILTER_EVENTS do
        pcall(add, FILTER_EVENTS[i], chatFilter)
    end
    filterRegistered = true
end

local function removeFilter()
    local remove = _G.ChatFrame_RemoveMessageEventFilter
    if type(remove) ~= "function" or not filterRegistered then return end
    for i = 1, #FILTER_EVENTS do
        pcall(remove, FILTER_EVENTS[i], chatFilter)
    end
    filterRegistered = false
end

---------------------------------------------------------------------------
-- Progress announcements (each kind is opt-in and off by default)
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
    return sum, done, entry.isComplete == 1, objs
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

local function sendChannel()
    local requested = tostring(option("channel") or FALLBACK.channel):upper()
    for i = 1, #CHANNELS do
        if requested == CHANNELS[i] then return requested end
    end
    -- Guild/officer is reachable only with an explicit switch. Whisper and BNet are never used:
    -- this module has no recipient and sends nothing there.
    if option("allowPrivateChannels") == true
        and (requested == "GUILD" or requested == "OFFICER") then
        return requested
    end
    return FALLBACK.channel
end

local function announce(kind, questID, text)
    local opt = ANNOUNCE_OPTION[kind]
    if not opt or not option(opt) then return false end
    if ns.Compat.InCombatLockdown() then return false end
    if type(_G.SendChatMessage) ~= "function" then return false end
    local t = now()
    local last = announced[questID]
    if last and last.kind == kind and (t - last.t) < ANNOUNCE_WINDOW then return false end
    announced[questID] = { kind = kind, t = t }
    prune(announced, t)
    local link = M.Link(questID)
    local message = link and (text .. " " .. link) or text
    local ok = pcall(_G.SendChatMessage, message, sendChannel())
    if ok then
        sent[lower(message)] = t
        prune(sent, t)
    end
    return ok and true or false
end

local RANK = { progress = 1, accepted = 2, complete = 3 }

function M.OnQuestLogChanged(_, changes)
    if type(changes) ~= "table" then return end
    if changes.initial then syncComplete() return end
    local choices = {}      -- questID -> { kind, text }; one message per quest per event
    local function choose(questID, kind, text)
        local old = choices[questID]
        if not old or RANK[kind] > RANK[old.kind] then choices[questID] = { kind = kind, text = text } end
    end
    local title = function(id) return questName(id) or format("#%d", id) end

    local accepted = changes.accepted or {}
    for i = 1, #accepted do
        local id = accepted[i]
        progress[id] = nil
        wasComplete[id] = false
        choose(id, "accepted", format(L["Accepted: %s"], title(id)))
    end
    local turnedIn = changes.turnedIn or {}
    for i = 1, #turnedIn do
        local id = turnedIn[i]
        progress[id] = nil
        wasComplete[id] = false
        choose(id, "complete", format(L["Completed: %s"], title(id)))
    end
    local removed = changes.removed or {}
    for i = 1, #removed do
        progress[removed[i]] = nil
        wasComplete[removed[i]] = nil
    end
    local updated = changes.updated or {}
    for i = 1, #updated do
        local id = updated[i]
        local sum, done, complete, objs = signal(id)
        if sum then
            local old = progress[id]
            if complete and not wasComplete[id] then
                wasComplete[id] = true
                choose(id, "complete", format(L["Completed: %s"], title(id)))
            elseif not complete and old and (done > old.done or sum > old.sum) then
                local have, need = 1, 1
                for j = #objs, 1, -1 do
                    if tonumber(objs[j].numRequired) and objs[j].numRequired > 0 then
                        have, need = tonumber(objs[j].numFulfilled) or 0, objs[j].numRequired
                        break
                    end
                end
                choose(id, "progress", format(L["Progress: %s (%d/%d)"], title(id), have, need))
            elseif not complete then
                wasComplete[id] = false
            end
            progress[id] = { sum = sum, done = done, complete = complete }
        end
    end
    for id, choice in pairs(choices) do announce(choice.kind, id, choice.text) end
end

---------------------------------------------------------------------------
-- Lifecycle and public option description
---------------------------------------------------------------------------

-- The option panel and /pq config are integrated centrally; these names and L keys describe
-- exactly the settings this module reads, so the two never disagree about a switch.
M.OPTION_KEYS = { "enableLinks", "enableFilter", "suppressSpam", "announceAccepted",
                  "announceComplete", "announceProgress", "channel", "allowPrivateChannels" }
M.OPTION_LABELS = {
    enableLinks = L["Clickable quest links"],
    enableFilter = L["Filter quest chat"],
    suppressSpam = L["Suppress duplicate quest spam"],
    announceAccepted = L["Announce accepted quests"],
    announceComplete = L["Announce completed quests"],
    announceProgress = L["Announce objective progress"],
    channel = L["Announce channel"],
    allowPrivateChannels = L["Allow guild chat announcements"],
}
M.CHANNELS = CHANNELS
M.ANNOUNCE_OPTION = ANNOUNCE_OPTION

function M.OnInitialize()
    syncComplete()
    local PQ = ns.PQ
    if not (PQ and PQ.commands) then return end
    if type(PQ.commands.link) ~= "function" then
        PQ.commands.link = function(arg) M.PrintLink(arg) end
    end
end

function M.OnEnable()
    enabled = true
    installFilter()
    M:RegisterMessage("PQ_QUESTLOG_CHANGED", M.OnQuestLogChanged)
    hookTooltip(_G.GameTooltip)
    hookTooltip(_G.ItemRefTooltip)
    if not clickHooked and type(_G.hooksecurefunc) == "function"
        and type(_G.ChatFrame_OnHyperlinkShow) == "function" then
        if pcall(_G.hooksecurefunc, "ChatFrame_OnHyperlinkShow", onHyperlinkClick) then
            clickHooked = true
        end
    end
end

function M.OnDisable()
    enabled = false
    removeFilter()
    for tooltip in pairs(activeLink) do activeLink[tooltip] = nil end
end

function M.OnProfileChanged()
    syncComplete()
end
