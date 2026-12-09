-- UI/Journal.lua: the in-game journal. Search the database, remember what this character did,
-- open a page for every quest / NPC / object / item, and share an entry with the group.
-- Read-only with respect to ns.DB: every table handed out by the database is only ever read.
local _, ns = ...

local M = ns.PQ:GetModule("Journal", true) or ns.PQ:NewModule("Journal")
ns.Journal = M

local type, pairs, ipairs, tonumber, tostring = type, pairs, ipairs, tonumber, tostring
local format, floor, min, max = string.format, math.floor, math.min, math.max
local lower, gsub, find = string.lower, string.gsub, string.find
local tconcat, tsort, tremove = table.concat, table.sort, table.remove

local function tr(key)
    local L = ns.L
    return (L and L[key]) or key
end

local KINDS = { "quest", "npc", "object", "item" }
local VALID_KIND = {}
for _, kind in ipairs(KINDS) do VALID_KIND[kind] = true end
local LABEL = { quest = "Quest", npc = "NPC", object = "Object", item = "Item" }
local NAMES = {
    quest = function(id) return ns.DB and ns.DB.GetQuestName and ns.DB.GetQuestName(id) end,
    npc = function(id) return ns.DB and ns.DB.GetNpcName and ns.DB.GetNpcName(id) end,
    object = function(id) return ns.DB and ns.DB.GetObjectName and ns.DB.GetObjectName(id) end,
    item = function(id) return ns.DB and ns.DB.GetItemName and ns.DB.GetItemName(id) end,
}
local GETTERS = { quest = "GetQuest", npc = "GetNpc", object = "GetObject", item = "GetItem" }
local HAS = { quest = "HasQuest", npc = "HasNpc", object = "HasObject", item = "HasItem" }
local ITER = {
    quest = function() return ns.DB and ns.DB.IterateQuestIDs and ns.DB.IterateQuestIDs() end,
    npc = function() return ns.DB and ns.DB.IterateNpcIDs and ns.DB.IterateNpcIDs() end,
    object = function() return ns.DB and ns.DB.IterateObjectIDs and ns.DB.IterateObjectIDs() end,
    item = function() return ns.DB and ns.DB.IterateItemIDs and ns.DB.IterateItemIDs() end,
}
local PLURAL_TO_KIND = { npcs = "npc", objects = "object", items = "item" }

-- Sharing is explicit and OFF by default. History lives only in this profile: nothing here writes
-- to PandaQuestSync, telemetry or any other player's data.
local DEFAULTS = { enableSharing = false, autoAccept = false, maxResults = 200 }
local HISTORY_MAX, SHARED_MAX, SEARCH_MAX = 500, 50, 500
local ROW_H = 20

local function profile()
    local PQ = ns.PQ
    return (PQ and PQ.db and PQ.db.profile) or (ns.DEFAULTS and ns.DEFAULTS.profile) or {}
end

-- The profile key is ours; create it before Options resolves "journal.*" paths.
local function settings()
    local p = profile()
    if type(p.journal) ~= "table" then p.journal = {} end
    local s = p.journal
    for key, value in pairs(DEFAULTS) do
        if s[key] == nil then s[key] = value end
    end
    if type(s.history) ~= "table" then s.history = {} end
    if type(s.shared) ~= "table" then s.shared = {} end
    return s
end

local function setting(key)
    local value = settings()[key]
    if value == nil then return DEFAULTS[key] end
    return value
end

local function setSetting(key, value)
    if ns.Options and type(ns.Options.Set) == "function"
        and ns.Options.Set("journal." .. key, value) then return end
    settings()[key] = value
end

local function now()
    return (time and time()) or 0
end

local function nowMs()
    local Compat = ns.Compat
    return (Compat and type(Compat.NowMs) == "function" and Compat.NowMs()) or 0
end

--- Record(kind, id [, at]): one line in "what I did", newest last, bounded to HISTORY_MAX.
-- at is wall-clock time for the date column; ms is the high-resolution Compat clock for timing.
function M.Record(kind, id, at)
    if kind ~= "accepted" and kind ~= "completed" then return false end
    if type(id) ~= "number" then return false end
    local h = settings().history
    h[#h + 1] = { id = id, kind = kind, at = tonumber(at) or now(), ms = nowMs() }
    while #h > HISTORY_MAX do tremove(h, 1) end
    return true
end

local function seedHistory()
    local QL = ns.QuestLog
    if not (QL and type(QL.GetOrder) == "function" and type(QL.GetAcceptedAt) == "function") then return end
    local seen = {}
    for _, entry in ipairs(settings().history) do seen[entry.kind .. ":" .. entry.id] = true end
    for _, id in ipairs(QL.GetOrder() or {}) do
        local key = "accepted:" .. tostring(id)
        if not seen[key] then
            M.Record("accepted", id, QL.GetAcceptedAt(id))
            seen[key] = true
        end
    end
end

local function nameOf(kind, id)
    local fn = NAMES[kind]
    return type(fn) == "function" and fn(id) or nil
end

local function displayName(kind, id)
    return nameOf(kind, id) or format(tr("%s %d"), tr(LABEL[kind] or kind), id)
end

local function entity(kind, id)
    local DB, getter = ns.DB, GETTERS[kind]
    if not (DB and type(id) == "number" and getter and type(DB[getter]) == "function") then return nil end
    local ok, value = pcall(DB[getter], id)
    if ok then return value end
    return nil
end

--- Search(text, onDone): a bounded name-fragment / numeric-ID search over all four tables.
-- The walk runs in a Thread job (paused in combat) so 80 000 item names never block a frame.
local searchJob

function M.Search(text, onDone)
    if searchJob and ns.Thread and type(ns.Thread.Cancel) == "function" then
        ns.Thread.Cancel(searchJob)
        searchJob = nil
    end
    local needle = lower(tostring(text or "")):gsub("^%s+", ""):gsub("%s+$", "")
    local maxResults = min(SEARCH_MAX, max(20, floor(tonumber(setting("maxResults")) or 200)))
    local results, seen = {}, {}
    local function add(kind, id)
        local key = kind .. ":" .. tostring(id)
        if seen[key] or #results >= maxResults then return end
        seen[key] = true
        local name = nameOf(kind, id)
        if name then results[#results + 1] = { kind = kind, id = id, name = name } end
    end
    local function collect()
        local DB = ns.DB
        if not DB then return results end
        local numeric = tonumber(needle)
        if numeric then
            for i = 1, #KINDS do
                local kind, has = KINDS[i], HAS[KINDS[i]]
                if type(has) == "string" and type(DB[has]) == "function" and DB[has](numeric) then
                    add(kind, numeric)
                end
            end
            return results
        end
        if needle == "" then return results end
        for i = 1, #KINDS do
            local kind = KINDS[i]
            if type(DB.FindByName) == "function" then
                for _, id in ipairs(DB.FindByName(kind, needle) or {}) do
                    add(kind, id)
                    if #results >= maxResults then return results end
                end
            end
            local iter, get = ITER[kind](), NAMES[kind]
            if iter then
                for id in iter do
                    local name = get(id)
                    if type(name) == "string" and find(lower(name), needle, 1, true) then add(kind, id) end
                    if #results >= maxResults then return results end
                    if ns.Thread then ns.Thread.Yield() end
                end
            end
        end
        return results
    end
    local Thread = ns.Thread
    if not (Thread and type(Thread.Run) == "function") then
        if onDone then onDone(collect()) end
        return nil
    end
    searchJob = Thread.Run(collect, {
        name = "Journal.Search", pauseInCombat = true,
        onDone = function(ok, found) if ok and onDone then onDone(found or results) end end,
    })
    return searchJob
end

local function reputationText(rep)
    if type(rep) ~= "table" then return nil end
    local Browser = ns.QuestBrowser
    if type(rep[1]) ~= "nil" and Browser and type(Browser.ReputationText) == "function" then
        return Browser.ReputationText(rep)
    end
    local faction = rep.faction or rep[1]
    if not faction then return nil end
    local name = tostring(faction)
    if type(faction) == "number" and ns.Compat and type(ns.Compat.GetFactionInfoByID) == "function" then
        name = ns.Compat.GetFactionInfoByID(faction) or name
    end
    return format("%+d %s", tonumber(rep.value or rep[2]) or 0, name)
end

--- detailData(kind, id) -> { title, lines, links, raw } | nil. Never writes to the DB tables.
local function detailData(kind, id)
    local data = entity(kind, id)
    if not data then return nil end
    local lines, links = {}, {}
    local function line(text) lines[#lines + 1] = text end
    local function link(entry) links[#links + 1] = entry end
    local title = data.name or displayName(kind, id)
    line(format("%s %d", tr(LABEL[kind] or kind), id))
    line(title)
    if kind == "quest" then
        local DB = ns.DB
        if data.questLevel then line(format(tr("Level: %d"), data.questLevel)) end
        if data.requiredLevel then line(format(tr("Requires level: %d"), data.requiredLevel)) end
        if type(data.zoneOrSort) == "number" and ns.Zones and type(ns.Zones.GetAreaName) == "function" then
            line(format(tr("Zone: %s"), ns.Zones.GetAreaName(data.zoneOrSort) or tostring(data.zoneOrSort)))
        end
        local desc = DB and type(DB.GetQuestDescription) == "function" and DB.GetQuestDescription(id)
        local cat = ns.QuestCatalog
        if not desc and cat and type(cat.QuestText) == "function" then desc = cat.QuestText(id) end
        if desc then line("") line(desc) end
        local rewards = cat and type(cat.RewardSummary) == "function" and cat.RewardSummary(id)
        if rewards then line("") line(format(tr("Rewards: %s"), rewards)) end
        local rep = data.objectives and data.objectives.reputation
        local text = reputationText(rep) or reputationText(data.reputationReward)
        if text then line(format(tr("Reputation: %s"), text)) end
        if cat and type(cat.Chain) == "function" then
            local chain = cat.Chain(id)
            if chain then
                line("") line(tr("Quest chain:"))
                for i = 1, #chain.steps do
                    local step = chain.steps[i]
                    local here = i == chain.index and (" (" .. tr("here") .. ")") or ""
                    link({ label = format("%d. %s%s", i, displayName("quest", step), here),
                           kind = "quest", id = step })
                end
            end
        end
        local givers = { startedBy = tr("Starts:"), finishedBy = tr("Ends:") }
        for group, prefix in pairs(givers) do
            for groupKind, kid in pairs(PLURAL_TO_KIND) do
                for _, ref in ipairs(data[group] and data[group][groupKind] or {}) do
                    link({ label = format("%s %s", prefix, displayName(kid, ref)), kind = kid, id = ref })
                end
            end
        end
    else
        if data.subName then line(data.subName) end
        if data.minLevel then line(format(tr("Level: %d"), data.minLevel)) end
        if data.factionID then line(format(tr("Faction: %d"), data.factionID)) end
        for _, qid in ipairs(data.questStarts or {}) do
            link({ label = format(tr("Starts: %s"), displayName("quest", qid)), kind = "quest", id = qid })
        end
        for _, qid in ipairs(data.questEnds or {}) do
            link({ label = format(tr("Ends: %s"), displayName("quest", qid)), kind = "quest", id = qid })
        end
        if kind == "item" and ns.DB and type(ns.DB.GetItemSources) == "function" then
            local sources = ns.DB.GetItemSources(id) or {}
            for _, sourceKind in ipairs({ "npcs", "objects", "items" }) do
                for _, ref in ipairs(sources[sourceKind] or {}) do
                    link({ label = format("%s: %s", tr(PLURAL_TO_KIND[sourceKind]), displayName(PLURAL_TO_KIND[sourceKind], ref)),
                           kind = PLURAL_TO_KIND[sourceKind], id = ref })
                end
            end
        end
    end
    return { kind = kind, id = id, title = title, lines = lines, links = links, raw = data }
end

local function serialize(value, depth, seen, budget)
    local kind = type(value)
    if kind ~= "table" then
        if kind == "string" then return '"' .. gsub(value, '"', '\\"') .. '"' end
        return tostring(value)
    end
    if depth >= 3 or budget.n <= 0 then return "{...}" end
    if seen[value] then return "<cycle>" end
    seen[value] = true
    local parts, count = {}, 0
    for k, v in pairs(value) do
        if count >= 24 or budget.n <= 0 then parts[#parts + 1] = "..." break end
        budget.n = budget.n - 1
        count = count + 1
        local key = type(k) == "number" and ("[" .. tostring(k) .. "]") or tostring(k)
        parts[#parts + 1] = key .. "=" .. serialize(v, depth + 1, seen, budget)
    end
    seen[value] = nil
    return "{" .. tconcat(parts, ", ") .. "}"
end

local function rawText(value)
    return serialize(value, 0, {}, { n = 240 })
end

--- ZoneSummary() -> { { name, count }, ... } by descending count. Read-only.
function M.ZoneSummary()
    local DB, out, counts, names = ns.DB, {}, {}, {}
    if not (DB and type(DB.IterateQuestIDs) == "function" and type(DB.GetQuestField) == "function") then
        return out
    end
    for id in DB.IterateQuestIDs() do
        local zone = DB.GetQuestField(id, "zoneOrSort")
        if type(zone) == "number" then
            local name = names[zone]
            if name == nil then
                name = (ns.Zones and type(ns.Zones.GetAreaName) == "function"
                    and ns.Zones.GetAreaName(zone)) or format(tr("Zone %d"), zone)
                names[zone] = name
            end
            counts[name] = (counts[name] or 0) + 1
        end
    end
    for name, count in pairs(counts) do out[#out + 1] = { name = name, count = count } end
    tsort(out, function(a, b) return a.count > b.count end)
    return out
end

--- FactionSummary() -> { { name, count }, ... }. Reads rewards where they carry faction data.
function M.FactionSummary()
    local DB, out, counts, names = ns.DB, {}, {}, {}
    if not (DB and type(DB.IterateQuestIDs) == "function" and type(DB.GetQuestRewards) == "function") then
        return out
    end
    for id in DB.IterateQuestIDs() do
        local rewards = DB.GetQuestRewards(id) or {}
        local rep = rewards.faction or rewards.reputation
        if not rep then
            local quest = type(DB.GetQuest) == "function" and DB.GetQuest(id)
            rep = quest and quest.objectives and quest.objectives.reputation
        end
        local faction = type(rep) == "table" and (rep.faction or rep[1]) or nil
        if faction then
            local name = names[faction]
            if name == nil then
                name = tostring(faction)
                if type(faction) == "number" and ns.Compat and type(ns.Compat.GetFactionInfoByID) == "function" then
                    name = ns.Compat.GetFactionInfoByID(faction) or name
                end
                names[faction] = name
            end
            counts[name] = (counts[name] or 0) + 1
        end
    end
    for name, count in pairs(counts) do out[#out + 1] = { name = name, count = count } end
    tsort(out, function(a, b) return a.count > b.count end)
    return out
end

---------------------------------------------------------------------------
-- Sharing
---------------------------------------------------------------------------

local function targetChannel()
    if IsInRaid and IsInRaid() then return "raid" end
    return "party"
end

--- Share(kind, id [, target]): sends one entry through ns.Comms.
function M.Share(kind, id, target)
    if not VALID_KIND[kind] or type(id) ~= "number" then return false end
    if not setting("enableSharing") then
        if ns.Log then ns.Log.Print(tr("Sharing is turned off in Journal options.")) end
        return false
    end
    local Comms = ns.Comms
    if not (Comms and type(Comms.Send) == "function") then
        if ns.Log then ns.Log.Print(tr("Sharing is not available yet.")) end
        return false
    end
    local payload = { kind = kind, id = id, name = displayName(kind, id) }
    local ok = pcall(Comms.Send, "journal", payload, target or targetChannel())
    if not ok and ns.Log then ns.Log.Print(tr("The entry could not be shared.")) end
    return ok and true or false
end

local commsRegistered, hyperlinkHooked = false, false

local function registerComms()
    if commsRegistered then return end
    local Comms = ns.Comms
    if not (Comms and type(Comms.Register) == "function") then return end
    local ok = pcall(Comms.Register, "journal", function(sender, payload)
        if not setting("enableSharing") then return end
        if type(payload) ~= "table" then return end
        local kind, id = payload.kind, tonumber(payload.id)
        if not VALID_KIND[kind] or not id then return end
        local name = payload.name or displayName(kind, id)
        if setting("autoAccept") then
            local shared = settings().shared
            shared[#shared + 1] = { kind = kind, id = id, name = name, from = sender, at = now() }
            while #shared > SHARED_MAX do tremove(shared, 1) end
        end
        local link = format("|Hpqjournal:%s:%d|h[%s]|h", kind, id, name)
        if ns.Log then
            ns.Log.Print(format(tr("%s sent %s %s"), tostring(sender or "?"), tr(LABEL[kind]), link))
        end
    end)
    if ok then commsRegistered = true end
end

local function hookHyperlink()
    if hyperlinkHooked then return end
    if type(hooksecurefunc) ~= "function" then return end
    if type(_G.ChatFrame_OnHyperlinkShow) ~= "function" then return end
    hooksecurefunc("ChatFrame_OnHyperlinkShow", function(_, link)
        local kind, id = tostring(link or ""):match("^pqjournal:(%a+):(%d+)$")
        if kind and VALID_KIND[kind] then M.ShowEntry(kind, tonumber(id)) end
    end)
    hyperlinkHooked = true
end

---------------------------------------------------------------------------
-- Window
---------------------------------------------------------------------------

local pendingEntry

local function makeScroll(parent)
    local scroll = CreateFrame("ScrollFrame", nil, parent, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", parent, "TOPLEFT", 4, -4)
    scroll:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -20, 4)
    local content = CreateFrame("Frame", nil, scroll)
    content:SetPoint("TOPLEFT", scroll, "TOPLEFT", 0, 0)
    content:SetWidth(400)
    content:SetHeight(1)
    scroll:SetScrollChild(content)
    return scroll, content
end

local function makeList(parent)
    local scroll, content = makeScroll(parent)
    local rows = {}
    local refresh = function(items)
        items = items or {}
        for _, row in ipairs(rows) do row:Hide() end
        for i = 1, #items do
            local row = rows[i]
            if not row then
                row = CreateFrame("Button", nil, content, "UIPanelButtonTemplate")
                row:SetHeight(ROW_H)
                row.label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightLeft")
                row.label:SetPoint("LEFT", row, "LEFT", 6, 0)
                row:SetScript("OnClick", function(self, button)
                    if not self.item then return end
                    if button == "RightButton" then
                        local Arrow = ns.Arrow
                        if not (Arrow and type(Arrow.ShowContextMenu) == "function") then return end
                        local item = self.item
                        local menu = {
                            { text = item.name or "?", isTitle = true },
                            { text = tr("Open in journal"), func = function()
                                if type(item.onClick) == "function" then item:onClick() end end },
                            { text = tr("Add note"), func = function()
                                local N = ns.Notes
                                if N and type(N.AddFromDB) == "function" then N.AddFromDB(item.kind, item.id) end end },
                            { text = tr("Share"), func = function() M.Share(item.kind, item.id) end },
                        }
                        if item.kind == "quest" then
                            menu[#menu + 1] = { text = tr("Open in quest browser"), func = function()
                                local B = ns.QuestBrowser
                                if B and type(B.Open) == "function" then B.Open(item.id) end end }
                        end
                        Arrow.ShowContextMenu(self, menu)
                        return
                    end
                    if type(self.item.onClick) == "function" then self.item:onClick() end
                end)
                rows[i] = row
            end
            row:SetWidth(max(120, content:GetWidth() - 8))
            row:SetPoint("TOPLEFT", content, "TOPLEFT", 4, -((i - 1) * ROW_H))
            row.item = items[i]
            row.label:SetText(items[i].text or "")
            row:Show()
        end
        content:SetWidth(max(120, scroll:GetWidth()))
        content:SetHeight(max(scroll:GetHeight(), #items * ROW_H + 4))
        scroll:SetVerticalScroll(0)
    end
    return scroll, refresh
end

local function makeButton(parent, text, onClick, width)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetHeight(22)
    b:SetWidth(width or 92)
    b:SetText(text)
    b:SetScript("OnClick", onClick)
    return b
end

local function buildPanel(panel)
    local views, tabs = {}, {}
    -- Forward declarations: these closures call each other before they are assigned.
    local refreshResults, showDetail, showText, toggleRaw, addNote, shareEntry, makeDetail, showSummary
    local currentDetail, historyRefresh, historyContent, emptyLabel
    local function selectView(key)
        for name, view in pairs(views) do
            if name == key then view:Show() else view:Hide() end
        end
        for name, b in pairs(tabs) do b:SetSelected(name == key) end
    end
    for i, spec in ipairs({
        { key = "search", name = tr("Search") },
        { key = "history", name = tr("History") },
        { key = "notes", name = tr("Notes") },
    }) do
        local b = makeButton(panel, spec.name, function() selectView(spec.key) end, 96)
        b:SetPoint("TOPLEFT", panel, "TOPLEFT", 8 + (i - 1) * 100, -6)
        b.SetSelected = function(self, on)
            if on then self:LockHighlight() else self:UnlockHighlight() end
        end
        tabs[spec.key] = b
        local view = CreateFrame("Frame", nil, panel)
        view:SetPoint("TOPLEFT", panel, "TOPLEFT", 4, -32)
        view:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -4, 4)
        view:Hide()
        views[spec.key] = view
    end

    -- Search view: a box and two summary buttons above a result list and a detail page.
    local search = views.search
    local box = CreateFrame("EditBox", nil, search, "InputBoxTemplate")
    box:SetPoint("TOPLEFT", search, "TOPLEFT", 10, -10)
    box:SetPoint("TOPRIGHT", search, "TOPRIGHT", -10, -10)
    box:SetHeight(24)
    box:SetAutoFocus(false)
    box:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    box:SetScript("OnTextChanged", function(self)
        M.Search(self:GetText(), refreshResults)
    end)

    local zoneBtn = makeButton(search, tr("Zones"), function() showSummary("zone") end, 70)
    zoneBtn:SetPoint("TOPLEFT", search, "TOPLEFT", 10, -42)
    local factionBtn = makeButton(search, tr("Factions"), function() showSummary("faction") end, 80)
    factionBtn:SetPoint("TOPLEFT", search, "TOPLEFT", 84, -42)

    local listPane = CreateFrame("Frame", nil, search)
    listPane:SetPoint("TOPLEFT", search, "TOPLEFT", 6, -70)
    listPane:SetPoint("BOTTOMLEFT", search, "BOTTOMLEFT", 6, 4)
    listPane:SetPoint("RIGHT", search, "CENTER", -6, 0)
    local rawRefresh
    _, rawRefresh = makeList(listPane)
    refreshResults = function(found)
        local items = {}
        for _, result in ipairs(found or {}) do
            items[#items + 1] = {
                kind = result.kind, id = result.id, name = result.name,
                text = format("%s: %s  (%d)", tr(LABEL[result.kind] or result.kind), result.name, result.id),
                onClick = function() showDetail(detailData(result.kind, result.id)) end,
            }
        end
        rawRefresh(items)
    end

    local detailPane = CreateFrame("Frame", nil, search)
    detailPane:SetPoint("TOPRIGHT", search, "TOPRIGHT", -6, -70)
    detailPane:SetPoint("BOTTOMRIGHT", search, "BOTTOMRIGHT", -6, 4)
    detailPane:SetPoint("LEFT", search, "CENTER", 6, 0)
    local rawBtn = makeButton(detailPane, tr("Raw data"), function() toggleRaw() end, 80)
    rawBtn:SetPoint("TOPLEFT", detailPane, "TOPLEFT", 4, -4)
    local noteBtn = makeButton(detailPane, tr("Add note"), function() addNote() end, 80)
    noteBtn:SetPoint("TOPLEFT", detailPane, "TOPLEFT", 88, -4)
    local shareBtn = makeButton(detailPane, tr("Share"), function() shareEntry() end, 70)
    shareBtn:SetPoint("TOPLEFT", detailPane, "TOPLEFT", 172, -4)
    -- Quest pages and maps belong to the quest browser; the journal links to them instead of
    -- drawing a second full browser here.
    local browserBtn = makeButton(detailPane, tr("Browser"), function()
        local B = ns.QuestBrowser
        if currentDetail and currentDetail.kind == "quest" and B and type(B.Open) == "function" then
            B.Open(currentDetail.id)
        end
    end, 70)
    browserBtn:SetPoint("TOPLEFT", detailPane, "TOPLEFT", 246, -4)
    local mapBtn = makeButton(detailPane, tr("Map"), function()
        local B = ns.QuestBrowser
        if currentDetail and currentDetail.kind == "quest" and B and type(B.ShowOnMap) == "function" then
            B.ShowOnMap(currentDetail.id)
        end
    end, 60)
    mapBtn:SetPoint("TOPLEFT", detailPane, "TOPLEFT", 320, -4)
    local detailScroll, detailContent = makeScroll(detailPane)
    detailScroll:SetPoint("TOPLEFT", detailPane, "TOPLEFT", 4, -30)

    local fontPool, buttonPool, rawOn = {}, {}, false
    local function clearDetail()
        for _, f in ipairs(fontPool) do f:Hide() end
        for _, b in ipairs(buttonPool) do b:Hide() end
    end
    local function acquireLine()
        local f = fontPool[#fontPool + 1]
        if not f then
            f = detailContent:CreateFontString(nil, "OVERLAY", "GameFontHighlightLeft")
            fontPool[#fontPool + 1] = f
        end
        f:Show()
        return f
    end
    local function acquireLink()
        local b = buttonPool[#buttonPool + 1]
        if not b then
            b = makeButton(detailContent, "", function(self)
                if self.entry then showDetail(makeDetail(self.entry.kind, self.entry.id)) end
            end, 200)
            buttonPool[#buttonPool + 1] = b
        end
        b:Show()
        return b
    end
    local function setDetailHeight(height)
        detailContent:SetWidth(max(120, detailScroll:GetWidth()))
        detailContent:SetHeight(max(detailScroll:GetHeight(), height))
        detailScroll:SetVerticalScroll(0)
    end
    showDetail = function(detail)
        clearDetail()
        currentDetail = detail
        rawOn = false
        browserBtn:SetShown(detail ~= nil and detail.kind == "quest")
        mapBtn:SetShown(detail ~= nil and detail.kind == "quest")
        if not detail then
            local f = acquireLine()
            f:SetPoint("TOPLEFT", detailContent, "TOPLEFT", 4, -4)
            f:SetWidth(max(120, detailContent:GetWidth() - 8))
            f:SetText(tr("Nothing selected."))
            setDetailHeight(30)
            return
        end
        local y = -4
        for _, text in ipairs(detail.lines) do
            local f = acquireLine()
            f:SetPoint("TOPLEFT", detailContent, "TOPLEFT", 4, y)
            f:SetWidth(max(120, detailContent:GetWidth() - 8))
            f:SetText(text)
            y = y - max(16, f:GetStringHeight() + 3)
        end
        y = y - 6
        for _, link in ipairs(detail.links) do
            local b = acquireLink()
            b:SetPoint("TOPLEFT", detailContent, "TOPLEFT", 4, y)
            b:SetWidth(max(120, detailContent:GetWidth() - 8))
            b:SetText(link.label)
            b.entry = link
            y = y - 24
        end
        setDetailHeight(-y + 8)
    end
    showText = function(text)
        clearDetail()
        rawOn = true
        local f = acquireLine()
        f:SetPoint("TOPLEFT", detailContent, "TOPLEFT", 4, -4)
        f:SetWidth(max(120, detailContent:GetWidth() - 8))
        f:SetText(text)
        setDetailHeight(max(40, f:GetStringHeight() + 12))
    end
    toggleRaw = function()
        if not currentDetail then return end
        if rawOn then showDetail(currentDetail)
        else showText(rawText(currentDetail.raw)) end
    end
    makeDetail = function(kind, id) return detailData(kind, id) end
    addNote = function()
        if not currentDetail then return end
        local Notes = ns.Notes
        if not (Notes and type(Notes.AddFromDB) == "function") then
            if ns.Log then ns.Log.Print(tr("Notes are not available.")) end
            return
        end
        Notes.AddFromDB(currentDetail.kind, currentDetail.id)
    end
    function shareEntry()
        if currentDetail then M.Share(currentDetail.kind, currentDetail.id) end
    end
    function showSummary(which)
        local Thread = ns.Thread
        local compute = which == "faction" and M.FactionSummary or M.ZoneSummary
        local function present(rows)
            local lines = {}
            lines[#lines + 1] = which == "faction" and tr("Faction summary") or tr("Zone summary")
            for i = 1, min(#rows, 60) do
                lines[#lines + 1] = format("%d. %s - %d", i, rows[i].name, rows[i].count)
            end
            showText(tconcat(lines, "\n"))
        end
        if not (Thread and type(Thread.Run) == "function") then present(compute()) return end
        Thread.Run(function() return compute() end, {
            name = "Journal.Summary", pauseInCombat = true,
            onDone = function(ok, rows) if ok then present(rows or {}) end end,
        })
    end
    function panel:ShowEntry(kind, id)
        selectView("search")
        showDetail(detailData(kind, id))
    end

    -- History view: newest first, with a text/ID filter.
    local history = views.history
    local filter = CreateFrame("EditBox", nil, history, "InputBoxTemplate")
    filter:SetPoint("TOPLEFT", history, "TOPLEFT", 10, -10)
    filter:SetPoint("TOPRIGHT", history, "TOPRIGHT", -10, -10)
    filter:SetHeight(24)
    filter:SetAutoFocus(false)
    local historyScroll
    historyScroll, historyRefresh = makeList(history)
    historyScroll:SetPoint("TOPLEFT", history, "TOPLEFT", 4, -42)
    historyContent = historyScroll:GetScrollChild()
    emptyLabel = historyContent:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    emptyLabel:SetPoint("TOPLEFT", historyContent, "TOPLEFT", 8, -8)
    emptyLabel:SetText(tr("No history yet."))
    emptyLabel:Hide()
    local function refreshHistory()
        local needle = lower(filter:GetText() or "")
        local stored = settings().history
        local items = {}
        for i = #stored, 1, -1 do
            local entry = stored[i]
            local name = displayName("quest", entry.id)
            if needle == "" or find(lower(name), needle, 1, true)
                or find(tostring(entry.id), needle, 1, true) or find(entry.kind, needle, 1, true) then
                local stamp = (date and date("%Y-%m-%d", entry.at)) or tostring(entry.at)
                items[#items + 1] = {
                    text = format("%s  %s  %s", stamp,
                        entry.kind == "completed" and tr("Completed") or tr("Accepted"), name),
                    onClick = function()
                        selectView("search")
                        showDetail(detailData("quest", entry.id))
                    end,
                }
            end
        end
        historyRefresh(items)
        emptyLabel:SetShown(#items == 0)
    end
    filter:SetScript("OnTextChanged", refreshHistory)
    refreshHistory()

    -- Notes view: Notes.lua owns this page; we only host it.
    local notesPane = views.notes
    if ns.Notes and type(ns.Notes.Render) == "function" then
        ns.Notes.Render(notesPane)
    else
        local f = notesPane:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        f:SetPoint("TOPLEFT", notesPane, "TOPLEFT", 12, -12)
        f:SetText(tr("Notes are not available."))
    end

    selectView("search")
    if pendingEntry then
        showDetail(detailData(pendingEntry.kind, pendingEntry.id))
        pendingEntry = nil
    elseif ns.DB and type(ns.DB.IterateQuestIDs) == "function" then
        showDetail(nil)
    end
    return panel
end

--- ShowEntry(kind, id): open the journal on one entity's page, from a link or a shared chat line.
function M.ShowEntry(kind, id)
    if not VALID_KIND[kind] or type(id) ~= "number" then return false end
    pendingEntry = { kind = kind, id = id }
    local W = ns.MainWindow
    if not (W and type(W.Open) == "function") then return false end
    local tab = M.tabKey or "journal"
    if not W.Open(tab) then return false end
    local panel = type(W.GetPanel) == "function" and W.GetPanel(tab)
    if panel and type(panel.ShowEntry) == "function" then panel:ShowEntry(kind, id) end
    return true
end

function M.Show()
    local W = ns.MainWindow
    return W and type(W.Open) == "function" and W.Open(M.tabKey or "journal") or false
end

local function buildOptions()
    return {
        type = "group", order = 26, name = tr("Journal"),
        args = {
            intro = { type = "description", order = 0,
                name = tr("Search every quest, NPC, object and item, keep a history of what you did, and share entries with your group.") },
            enableSharing = { type = "toggle", order = 1, name = tr("Share journal entries"),
                desc = tr("Send a journal page to your party or raid, and accept pages they send."),
                get = function() return setting("enableSharing") and true or false end,
                set = function(_, value) setSetting("enableSharing", value and true or false) end },
            autoAccept = { type = "toggle", order = 2, name = tr("Save shared entries"),
                desc = tr("Keep entries other players share in a short list beside your history."),
                get = function() return setting("autoAccept") and true or false end,
                set = function(_, value) setSetting("autoAccept", value and true or false) end },
            maxResults = { type = "input", order = 3, name = tr("Maximum search results"),
                desc = tr("How many matches a search may return (20 to 500)."),
                get = function() return tostring(setting("maxResults")) end,
                set = function(_, value)
                    local n = tonumber(value)
                    if n then setSetting("maxResults", min(SEARCH_MAX, max(20, floor(n)))) end
                end },
        },
    }
end

---------------------------------------------------------------------------
-- Lifecycle
---------------------------------------------------------------------------

local seeded, messageRegistered = false, false
local tabRegistered, optionsRegistered, commandRegistered = false, false, false

local function registerMessages()
    if messageRegistered then return end
    local PQ = ns.PQ
    local target = type(M.RegisterMessage) == "function" and M or PQ
    if not (target and type(target.RegisterMessage) == "function") then return end
    target:RegisterMessage("PQ_QUESTLOG_CHANGED", function(_, changes)
        if type(changes) ~= "table" then return end
        for _, id in ipairs(changes.accepted or {}) do M.Record("accepted", id) end
        for _, id in ipairs(changes.turnedIn or {}) do M.Record("completed", id) end
    end)
    if ns.dbReady then
        if not seeded then seeded = true seedHistory() end
    else
        target:RegisterMessage("PQ_DB_READY", function()
            if seeded then return end
            seeded = true
            seedHistory()
        end)
    end
    messageRegistered = true
end

local function registerAll()
    settings()
    local W = ns.MainWindow
    if not tabRegistered and W and type(W.RegisterTab) == "function" then
        if W.RegisterTab("journal", tr("Journal"), buildPanel) then
            M.tabKey = "journal"
        elseif W.RegisterTab("pandaJournal", tr("Journal"), buildPanel) then
            M.tabKey = "pandaJournal"
        end
        tabRegistered = true
    end
    local O = ns.Options
    if not optionsRegistered and O and type(O.AddSection) == "function" then
        O.AddSection("journal", buildOptions)
        optionsRegistered = true
    end
    local PQ = ns.PQ
    if not commandRegistered and PQ and type(PQ.commands) == "table" and PQ.commands.journal == nil then
        PQ.commands.journal = function() M.Show() end
        if ns.COMMAND_LINES then
            ns.COMMAND_LINES[#ns.COMMAND_LINES + 1] = tr("/pq journal - open the in-game journal")
        end
        commandRegistered = true
    end
    hookHyperlink()
    registerComms()
    registerMessages()
end

-- Register at load as well as in the lifecycle: a module that is not (yet) listed in
-- ns.MODULE_ORDER is still created by NewModule here and must work all the same.
registerAll()

function M.OnInitialize() registerAll() end
function M.OnEnable() registerAll() end
function M.OnDataReady()
    if seeded then return end
    seeded = true
    seedHistory()
end
