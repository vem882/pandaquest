-- UI/Notes.lua: a small, private notebook for things to revisit. Entries live in profile.notes only --
-- never in PandaQuestSync, telemetry or another player's data. Sharing is explicit and off by default.
local _, ns = ...

local M = ns.PQ:GetModule("Notes", true) or ns.PQ:NewModule("Notes")
ns.Notes = M

local type, pairs, ipairs, tonumber, tostring = type, pairs, ipairs, tonumber, tostring
local format, find, lower = string.format, string.find, string.lower
local min, max, floor = math.min, math.max, math.floor
local tconcat, tremove = table.concat, table.remove

local function tr(key)
    local L = ns.L
    return (L and L[key]) or key
end

local KINDS = { "quest", "item", "npc", "object", "location", "free" }
local VALID_KIND = {}
for _, kind in ipairs(KINDS) do VALID_KIND[kind] = true end
local LABEL = {
    quest = "Quest", item = "Item", npc = "NPC", object = "Object",
    location = "Location", free = "Note",
}
local DB_KINDS = { quest = true, item = true, npc = true, object = true }
local DEFAULTS = { maxNotes = 300, shareNotes = false }
local MIN_NOTES, MAX_NOTES = 20, 1000
local ROW_H = 20

local function profile()
    local PQ = ns.PQ
    return (PQ and PQ.db and PQ.db.profile) or (ns.DEFAULTS and ns.DEFAULTS.profile) or {}
end

-- Our own key in the profile. Created before Options resolves the "notes.*" option paths.
local function settings()
    local p = profile()
    if type(p.notes) ~= "table" then p.notes = {} end
    local s = p.notes
    if type(s.entries) ~= "table" then s.entries = {} end
    for key, value in pairs(DEFAULTS) do
        if s[key] == nil then s[key] = value end
    end
    if type(s.nextId) ~= "number" then s.nextId = 1 end
    return s
end

local function setting(key)
    local value = settings()[key]
    if value == nil then return DEFAULTS[key] end
    return value
end

local function setSetting(key, value)
    if ns.Options and type(ns.Options.Set) == "function"
        and ns.Options.Set("notes." .. key, value) then return end
    settings()[key] = value
end

local function now()
    return (time and time()) or 0
end

local function nowMs()
    local Compat = ns.Compat
    return (Compat and type(Compat.NowMs) == "function" and Compat.NowMs()) or 0
end

local function charStore()
    local PQ = ns.PQ
    return PQ and PQ.db and PQ.db.char or nil
end

local function tagList(value)
    if type(value) == "table" then return value end
    if type(value) ~= "string" then return {} end
    local tags = {}
    for tag in value:gmatch("[^,;%s]+") do
        tag = lower(tag)
        if tag ~= "" then tags[#tags + 1] = tag end
    end
    return tags
end

---------------------------------------------------------------------------
-- Custom map pins. Keys are namespaced with "note:" so a /way clear or
-- /pq reset that walks custom targets never mistakes these for waypoint pins.
---------------------------------------------------------------------------

local function pinKey(id)
    return "note:" .. tostring(id)
end

local function removePin(note)
    if not note or not note.targetKey then return false end
    local T = ns.Targets
    local ok = false
    if T and type(T.RemoveCustom) == "function" then ok = T.RemoveCustom(note.targetKey) == true end
    note.targetKey = nil
    return ok
end

-- Reuse Targets.AddCustom to get a live pin, then re-key the stored entry under "note:<id>".
-- A rebuild republishes the target set from the profile, now with the namespaced key.
local function makePin(note)
    local T = ns.Targets
    if not (T and type(T.AddCustom) == "function" and note.uiMapID) then return nil end
    local target = T.AddCustom(note.uiMapID, note.x, note.y, note.title)
    if not target then return nil end
    local generated = target.key
    local key = pinKey(note.id)
    local store = charStore()
    if store and type(store.customTargets) == "table" and store.customTargets[generated] then
        store.customTargets[key] = store.customTargets[generated]
        store.customTargets[generated] = nil
    end
    if type(T.RemoveCustom) == "function" then T.RemoveCustom(generated) end
    if type(T.Rebuild) == "function" then T.Rebuild("notes") end
    note.targetKey = key
    return key
end

local function trim()
    local s = settings()
    local limit = min(MAX_NOTES, max(MIN_NOTES, floor(tonumber(setting("maxNotes")) or DEFAULTS.maxNotes)))
    while #s.entries > limit do
        local old = tremove(s.entries, 1)
        removePin(old)
    end
end

---------------------------------------------------------------------------
-- Storage API. Every function here reads/writes profile.notes only; ns.DB is read-only.
---------------------------------------------------------------------------

local function titleFor(kind, refID, fallback)
    if type(fallback) == "string" and fallback ~= "" then return fallback end
    local DB, fn = ns.DB, nil
    if DB then
        fn = kind == "quest" and DB.GetQuestName or kind == "npc" and DB.GetNpcName
            or kind == "object" and DB.GetObjectName or kind == "item" and DB.GetItemName or nil
    end
    return (type(fn) == "function" and fn(refID)) or format(tr("%s %s"), tr(LABEL[kind] or kind), tostring(refID or "?"))
end

--- Add(kind, refID|title [, text|opts]) -> note|nil. opts = { title, text, uiMapID, x, y, tags }.
function M.Add(kind, refID, text, opts)
    if not VALID_KIND[kind] then return nil end
    opts = type(opts) == "table" and opts or {}
    local s = settings()
    local note = {
        id = s.nextId,
        kind = kind,
        refID = DB_KINDS[kind] and tonumber(refID) or nil,
        title = titleFor(kind, refID, opts.title or (not DB_KINDS[kind] and refID) or nil),
        text = type(opts.text) == "string" and opts.text or (type(text) == "string" and text or ""),
        uiMapID = tonumber(opts.uiMapID) or nil,
        x = tonumber(opts.x) or nil,
        y = tonumber(opts.y) or nil,
        createdAt = now(),
        createdMs = nowMs(),
        tags = tagList(opts.tags),
        targetKey = nil,
    }
    s.nextId = s.nextId + 1
    s.entries[#s.entries + 1] = note
    if kind == "location" and note.uiMapID and note.x and note.y then makePin(note) end
    trim()
    if ns.Log then ns.Log.Print(format(tr("Note added: %s"), note.title)) end
    return note
end

--- AddFromDB(kind, id [, text]): a note pointing at one database entry.
function M.AddFromDB(kind, id, text)
    if not DB_KINDS[kind] or type(id) ~= "number" then return nil end
    local existing = M.Find(kind, id)
    if existing then
        if ns.Log then ns.Log.Print(tr("That entry already has a note.")) end
        return existing
    end
    return M.Add(kind, id, text)
end

--- AddLocation([text]): a note at the player's current map position, with a custom map pin.
function M.AddLocation(text)
    local Player = ns.Player
    if not (Player and type(Player.GetPosition) == "function") then return nil end
    local pos = Player.GetPosition()
    if not pos or not pos.uiMapID or not pos.x or not pos.y then
        if ns.Log then ns.Log.Print(tr("No map position is available here.")) end
        return nil
    end
    return M.Add("location", nil, text, {
        title = type(text) == "string" and text ~= "" and text or tr("Current location"),
        uiMapID = pos.uiMapID,
        x = pos.x * 100,
        y = pos.y * 100,
    })
end

--- Update(id, fields): change a note's own fields. Never touches ns.DB.
function M.Update(id, fields)
    if type(fields) ~= "table" then return nil end
    local note = M.Get(id)
    if not note then return nil end
    if fields.title ~= nil then note.title = tostring(fields.title) end
    if fields.text ~= nil then note.text = tostring(fields.text) end
    if fields.tags ~= nil then note.tags = tagList(fields.tags) end
    if fields.refID ~= nil and DB_KINDS[note.kind] then note.refID = tonumber(fields.refID) or note.refID end
    local uiMapID, x, y = tonumber(fields.uiMapID) or note.uiMapID,
        tonumber(fields.x) or note.x, tonumber(fields.y) or note.y
    if note.kind == "location" and (uiMapID ~= note.uiMapID or x ~= note.x or y ~= note.y) then
        removePin(note)
        note.uiMapID, note.x, note.y = uiMapID, x, y
        if uiMapID and x and y then makePin(note) end
    end
    return note
end

--- Remove(id) -> bool. Drops the note and the custom pin it owns, nothing else.
function M.Remove(id)
    local s = settings()
    for i, note in ipairs(s.entries) do
        if note.id == id then
            removePin(note)
            tremove(s.entries, i)
            return true
        end
    end
    return false
end

--- List([filter]) -> new array. filter = { kind = key|nil, tag = string|nil, text = string|nil }.
function M.List(filter)
    filter = type(filter) == "table" and filter or {}
    local out = {}
    local kind, tag, text = filter.kind, lower(filter.tag or ""), lower(filter.text or "")
    for _, note in ipairs(settings().entries) do
        if (not kind or kind == "all" or note.kind == kind)
            and (tag == "" or M.HasTag(note, tag))
            and (text == "" or find(lower(note.title .. " " .. note.text), text, 1, true)) then
            out[#out + 1] = note
        end
    end
    return out
end

function M.Find(kind, refID)
    for _, note in ipairs(settings().entries) do
        if note.kind == kind and note.refID == refID then return note end
    end
    return nil
end

function M.Get(id)
    for _, note in ipairs(settings().entries) do
        if note.id == id then return note end
    end
    return nil
end

function M.HasTag(note, tag)
    if type(tag) ~= "string" or tag == "" then return false end
    tag = lower(tag)
    for _, value in ipairs(note.tags or {}) do
        if lower(value) == tag then return true end
    end
    return false
end

---------------------------------------------------------------------------
-- Sharing (explicit, default OFF)
---------------------------------------------------------------------------

local commsRegistered = false

local function registerComms()
    if commsRegistered then return end
    local Comms = ns.Comms
    if not (Comms and type(Comms.Register) == "function") then return end
    local ok = pcall(Comms.Register, "note", function(sender, payload)
        if not setting("shareNotes") then return end
        if type(payload) ~= "table" then return end
        local kind = payload.kind
        if not VALID_KIND[kind] then return end
        local note = M.Add(kind, payload.refID or payload.title or tr("Shared note"), payload.text, {
            title = payload.title, tags = payload.tags,
            uiMapID = payload.uiMapID, x = payload.x, y = payload.y,
        })
        if note and ns.Log then
            ns.Log.Print(format(tr("%s sent a note: %s"), tostring(sender or "?"), note.title))
        end
    end)
    if ok then commsRegistered = true end
end

--- Share(id [, target]) -> bool. One note, only when the player asked for sharing.
function M.Share(id, target)
    local note = M.Get(id)
    if not note then return false end
    if not setting("shareNotes") then
        if ns.Log then ns.Log.Print(tr("Note sharing is turned off in Notes options.")) end
        return false
    end
    local Comms = ns.Comms
    if not (Comms and type(Comms.Send) == "function") then
        if ns.Log then ns.Log.Print(tr("Sharing is not available yet.")) end
        return false
    end
    local payload = {
        kind = note.kind, refID = note.refID, title = note.title, text = note.text,
        tags = tconcat(note.tags or {}, ","), uiMapID = note.uiMapID, x = note.x, y = note.y,
    }
    local channel = target or ((IsInRaid and IsInRaid()) and "raid" or "party")
    local ok = pcall(Comms.Send, "note", payload, channel)
    if not ok and ns.Log then ns.Log.Print(tr("The note could not be shared.")) end
    return ok and true or false
end

---------------------------------------------------------------------------
-- Window
---------------------------------------------------------------------------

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

local function makeButton(parent, text, onClick, width)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetHeight(22)
    b:SetWidth(width or 78)
    b:SetText(text)
    b:SetScript("OnClick", onClick)
    return b
end

--- Render(parent): build the notebook inside one MainWindow tab panel.
function M.Render(parent)
    if type(parent) ~= "table" or parent.notesRendered then return parent end
    parent.notesRendered = true
    -- Forward declarations: the list refresher uses the action bar built further down.
    local refresh, selected, edit = nil, nil, nil
    local openBtn, navBtn, editBtn, delBtn, shareBtn

    local input = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
    input:SetPoint("TOPLEFT", parent, "TOPLEFT", 10, -10)
    input:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -10, -10)
    input:SetHeight(24)
    input:SetAutoFocus(false)
    input:SetScript("OnEnterPressed", function(self)
        M.Add("free", self:GetText(), "")
        self:SetText("")
        self:ClearFocus()
    end)

    local addBtn = makeButton(parent, tr("Add note"), function()
        local text = input:GetText() or ""
        if text ~= "" then M.Add("free", text, "") input:SetText("") end
        refresh()
    end, 86)
    addBtn:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -8, -40)
    local locBtn = makeButton(parent, tr("At player"), function() M.AddLocation() refresh() end, 80)
    locBtn:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -96, -40)

    local filterRow = CreateFrame("Frame", nil, parent)
    filterRow:SetPoint("TOPLEFT", parent, "TOPLEFT", 4, -42)
    filterRow:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -180, -42)
    filterRow:SetHeight(24)
    local filterKind, kindButtons = "all", {}
    for i, key in ipairs({ "all", "quest", "item", "npc", "object", "location", "free" }) do
        local b = makeButton(filterRow, tr(LABEL[key] or key), function() filterKind = key refresh() end, 58)
        b:SetPoint("TOPLEFT", filterRow, "TOPLEFT", (i - 1) * 62, 0)
        kindButtons[key] = b
    end
    local tagBox = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
    tagBox:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -10, -42)
    tagBox:SetWidth(164)
    tagBox:SetHeight(24)
    tagBox:SetAutoFocus(false)
    tagBox:SetScript("OnTextChanged", function() refresh() end)

    local scroll, content = makeScroll(parent)
    scroll:SetPoint("TOPLEFT", parent, "TOPLEFT", 4, -72)
    scroll:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -20, 54)
    local rows = {}
    refresh = function()
        local entries = M.List({ kind = filterKind, tag = tagBox:GetText() or "" })
        for _, row in ipairs(rows) do row:Hide() end
        for i = #entries, 1, -1 do
            local note = entries[i]
            local rowIndex = #entries - i + 1
            local row = rows[rowIndex]
            if not row then
                row = makeButton(content, "", function(self)
                    if self.note then selected = self.note.id refresh() end
                end, 200)
                row.label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightLeft")
                row.label:SetPoint("LEFT", row, "LEFT", 6, 0)
                rows[rowIndex] = row
            end
            row:SetHeight(ROW_H)
            row:SetWidth(max(120, content:GetWidth() - 8))
            row:SetPoint("TOPLEFT", content, "TOPLEFT", 4, -((rowIndex - 1) * ROW_H))
            row.note = note
            local stamp = (date and date("%Y-%m-%d", note.createdAt)) or tostring(note.createdAt)
            row.label:SetText(format("%s | %s | %s%s", stamp, tr(LABEL[note.kind] or note.kind),
                note.title, selected == note.id and " *" or ""))
            if selected == note.id then row:LockHighlight() else row:UnlockHighlight() end
            row:Show()
        end
        content:SetWidth(max(120, scroll:GetWidth()))
        content:SetHeight(max(scroll:GetHeight(), #entries * ROW_H + 4))
        scroll:SetVerticalScroll(0)
        for key, b in pairs(kindButtons) do
            if key == filterKind then b:LockHighlight() else b:UnlockHighlight() end
        end
        local note = M.Get(selected)
        openBtn:SetEnabled(note ~= nil)
        navBtn:SetEnabled(note ~= nil and note.uiMapID ~= nil)
        editBtn:SetEnabled(note ~= nil)
        delBtn:SetEnabled(note ~= nil)
        shareBtn:SetEnabled(note ~= nil)
        edit:SetText(note and note.text or "")
    end

    local function current()
        return M.Get(selected)
    end
    openBtn = makeButton(parent, tr("Open"), function()
        local note = current()
        if not note then return end
        if DB_KINDS[note.kind] and ns.Journal and type(ns.Journal.ShowEntry) == "function" then
            ns.Journal.ShowEntry(note.kind, note.refID)
        elseif note.kind == "location" and note.uiMapID and ns.Waypoint then
            ns.Waypoint.SetPoint(note.uiMapID, note.x, note.y, note.title)
        end
    end, 70)
    openBtn:SetPoint("BOTTOMLEFT", parent, "BOTTOMLEFT", 8, 24)
    navBtn = makeButton(parent, tr("Navigate"), function()
        local note = current()
        if note and note.uiMapID and ns.Waypoint and type(ns.Waypoint.SetPoint) == "function" then
            ns.Waypoint.SetPoint(note.uiMapID, note.x, note.y, note.title)
        end
    end, 80)
    navBtn:SetPoint("LEFT", openBtn, "RIGHT", 4, 0)
    editBtn = makeButton(parent, tr("Edit"), function()
        local note = current()
        if not note then return end
        M.Update(note.id, { text = edit:GetText() })
        refresh()
    end, 62)
    editBtn:SetPoint("LEFT", navBtn, "RIGHT", 4, 0)
    delBtn = makeButton(parent, tr("Delete"), function()
        local note = current()
        if note then M.Remove(note.id) selected = nil refresh() end
    end, 68)
    delBtn:SetPoint("LEFT", editBtn, "RIGHT", 4, 0)
    shareBtn = makeButton(parent, tr("Share"), function()
        if selected then M.Share(selected) end
    end, 66)
    shareBtn:SetPoint("LEFT", delBtn, "RIGHT", 4, 0)

    edit = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
    edit:SetPoint("BOTTOMLEFT", parent, "BOTTOMLEFT", 10, 4)
    edit:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -150, 4)
    edit:SetHeight(18)
    edit:SetAutoFocus(false)

    parent.notesRefresh = refresh
    refresh()
    if M.lastOpenNote then
        selected = M.lastOpenNote
        M.lastOpenNote = nil
        refresh()
    end
    return parent
end

--- Show([id]): open the notes tab, optionally on one note.
function M.Show(id)
    if id then M.lastOpenNote = id end
    local W = ns.MainWindow
    if not (W and type(W.Open) == "function") then return false end
    return W.Open(M.tabKey or "pandaNotes") or false
end

local function buildOptions()
    return {
        type = "group", order = 27, name = tr("Notes"),
        args = {
            intro = { type = "description", order = 0,
                name = tr("Notes are private to this profile. Share one explicitly with your group when you want to.") },
            maxNotes = { type = "input", order = 1, name = tr("Maximum notes"),
                desc = tr("How many notes this profile keeps (20 to 1000); the oldest are dropped."),
                get = function() return tostring(setting("maxNotes")) end,
                set = function(_, value)
                    local n = tonumber(value)
                    if n then setSetting("maxNotes", min(MAX_NOTES, max(MIN_NOTES, floor(n)))) trim() end
                end },
            shareNotes = { type = "toggle", order = 2, name = tr("Share notes"),
                desc = tr("Off by default. Allows sending and receiving one note at a time."),
                get = function() return setting("shareNotes") and true or false end,
                set = function(_, value) setSetting("shareNotes", value and true or false) end },
        },
    }
end

---------------------------------------------------------------------------
-- Chat command and lifecycle
---------------------------------------------------------------------------

local function noteCommand(arg)
    arg = tostring(arg or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if arg == "" then M.Show() return end
    local kind, rest = arg:match("^(%S+)%s*(.-)$")
    kind = kind and lower(kind) or ""
    rest = rest or ""
    if kind == "location" then
        M.AddLocation(rest ~= "" and rest or nil)
        return
    end
    if kind == "free" then
        local title, text = rest:match("^(%S+)%s*(.-)$")
        if not title then title, text = rest, "" end
        M.Add("free", title, text or "")
        return
    end
    if DB_KINDS[kind] then
        local id, text = rest:match("^(%d+)%s*(.-)$")
        if not id then
            if ns.Log then ns.Log.Print(format(tr("Usage: %s"), tr("/pq note <kind> <id|title> [text]"))) end
            return
        end
        M.Add(kind, tonumber(id), text or "")
        return
    end
    M.Add("free", arg, "")
end

local tabRegistered, optionsRegistered, commandRegistered = false, false, false
local function registerAll()
    settings()
    local W = ns.MainWindow
    if not tabRegistered and W and type(W.RegisterTab) == "function" then
        if W.RegisterTab("notes", tr("Notes"), M.Render) then
            M.tabKey = "notes"
        elseif W.RegisterTab("pandaNotes", tr("Notes"), M.Render) then
            M.tabKey = "pandaNotes"
        end
        tabRegistered = true
    end
    local O = ns.Options
    if not optionsRegistered and O and type(O.AddSection) == "function" then
        O.AddSection("notes", buildOptions)
        optionsRegistered = true
    end
    local PQ = ns.PQ
    if not commandRegistered and PQ and type(PQ.commands) == "table" and PQ.commands.note == nil then
        PQ.commands.note = noteCommand
        if ns.COMMAND_LINES then
            ns.COMMAND_LINES[#ns.COMMAND_LINES + 1] = tr("/pq note <kind> <id|title> [text] - add a note")
        end
        commandRegistered = true
    end
    registerComms()
end

registerAll()

function M.OnInitialize() registerAll() end
function M.OnEnable() registerAll() registerComms() end
function M.OnProfileChanged()
    settings()
    local W = ns.MainWindow
    local panel = W and type(W.GetPanel) == "function" and W.GetPanel(M.tabKey or "pandaNotes")
    if panel and type(panel.notesRefresh) == "function" then panel.notesRefresh() end
end
