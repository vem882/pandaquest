-- UI/Coordinates.lua: a small, movable readout of where the player is and where the mouse is.
--
-- Player x/y come from C_Map.GetBestMapForUnit + C_Map.GetPlayerMapPosition, with ns.Player's
-- cached reading as the next fallback and the legacy GetPlayerMapPosition last. The mouse line
-- is read from a post-hook on WorldMapFrame's OnUpdate: canvas geometry gives a 0..100 position
-- on the map that is open, and C_Map.GetMapInfo / GetMapInfoAtPosition supply the zone name where
-- those calls exist. Every C_* call here goes through a guard, secret values are dropped through
-- ns.Compat.Plain, and no protected frame operation (moving, scaling, dragging) runs in combat.
--
-- The frame, its font strings and its scripts are made once in OnInitialize; later changes only
-- show, hide, scale or redraw it. A hidden frame has an OnUpdate that does nothing.
local _, ns = ...
local L = ns.L
local Log = ns.Log

local M = ns.PQ:GetModule("Coordinates")  -- an AceAddon module (Core/Const.lua)
ns.Coordinates = M

local type, tonumber, format = type, tonumber, string.format

local WIDTH, HEIGHT = 208, 62
local PLAYER_INTERVAL = 0.1             -- seconds between live player reads
local CURSOR_INTERVAL = 0.1             -- ... and mouse reads on the world map
local MAX_PRECISION = 3

local FALLBACK = { showCoords = false, showCursor = true, precision = 1, frameScale = 1.0,
                   point = "CENTER", x = 0, y = -120 }

local frame, titleText, zoneText, playerText, cursorText
local hookedMap = false
local dragging = false
local accum = 0
local lastTick = 0
local lastCursorAt = 0
local playerMapID, playerX, playerY
local cursorX, cursorY, cursorZone

local function now()
    local Compat = ns.Compat
    local ms = Compat and type(Compat.NowMs) == "function" and Compat.NowMs() or 0
    return (tonumber(ms) or 0) / 1000
end

local function settings()
    local PQ = ns.PQ
    local profile = PQ and PQ.db and PQ.db.profile
    return (profile and (profile.coordinates or profile.coords)) or FALLBACK
end

local function option(key)
    local value = settings()[key]
    if value == nil then return FALLBACK[key] end
    return value
end

local function store(key, value)
    local p = settings()
    if p == FALLBACK then return end
    p[key] = value
end

local function plain(value)
    if not (ns.Compat and type(ns.Compat.Plain) == "function") then return value end
    local ok, result = pcall(ns.Compat.Plain, value)
    if ok then return result end
    return nil
end

---------------------------------------------------------------------------
-- Reading positions
---------------------------------------------------------------------------

local function mapPosition()
    local api = _G.C_Map
    if api and type(api.GetBestMapForUnit) == "function" and type(api.GetPlayerMapPosition) == "function" then
        local uiMapID = api.GetBestMapForUnit("player")
        if uiMapID then
            local ok, pos = pcall(api.GetPlayerMapPosition, uiMapID, "player")
            if ok and pos then
                local x, y
                if type(pos.GetXY) == "function" then
                    x, y = pos:GetXY()
                else
                    x, y = pos.x, pos.y
                end
                x, y = tonumber(plain(x)), tonumber(plain(y))
                if x and y and not (x == 0 and y == 0) then return uiMapID, x * 100, y * 100 end
            end
        end
    end
    -- The navigator already applies the same guards and caches the answer for 50 ms.
    local P = ns.Player
    if P and type(P.GetPosition) == "function" then
        local ok, pos = pcall(P.GetPosition)
        if ok and type(pos) == "table" then
            local x, y = tonumber(plain(pos.x)), tonumber(plain(pos.y))
            if x and y then return pos.uiMapID, x * 100, y * 100 end
        end
    end
    local legacy = _G.GetPlayerMapPosition
    if type(legacy) == "function" then
        local ok, x, y = pcall(legacy, "player")
        x, y = ok and tonumber(plain(x)), ok and tonumber(plain(y))
        if x and y then return nil, x * 100, y * 100 end
    end
    return nil
end
M.GetPlayerXY = mapPosition

local function zoneName(uiMapID)
    local api = _G.C_Map
    if api and type(api.GetMapInfo) == "function" and uiMapID then
        local ok, info = pcall(api.GetMapInfo, uiMapID)
        if ok and type(info) == "table" then
            local name = plain(info.name)
            if type(name) == "string" and name ~= "" then return name end
        end
    end
    if type(_G.GetZoneText) == "function" then
        local name = plain(_G.GetZoneText())
        if type(name) == "string" and name ~= "" then return name end
    end
    return L["Unknown zone"]
end
M.ZoneName = zoneName

-- Mouse position inside the open world map, as 0..100 on that map. There is no Convert* call
-- for screen->map coordinates on this client, so the canvas rectangle is used; if a future
-- client offers one, GetMapInfoAtPosition is consulted for the sub-zone name (guarded either way).
local function cursorPosition()
    local wm = _G.WorldMapFrame
    if not wm or type(wm.IsShown) ~= "function" or not wm:IsShown() then return nil end
    if type(_G.GetCursorPosition) ~= "function" then return nil end
    local mapID
    if type(wm.GetMapID) == "function" then mapID = wm:GetMapID() end
    if not mapID then mapID = mapPosition() end
    if not mapID then return nil end

    local canvas
    if type(wm.GetCanvas) == "function" then
        local ok, c = pcall(wm.GetCanvas, wm)
        if ok then canvas = c end
    end
    if not canvas then canvas = _G.WorldMapScrollFrame end
    if not canvas or type(canvas.GetLeft) ~= "function" then return nil end

    local okCursor, cx, cy = pcall(_G.GetCursorPosition)
    if not okCursor then return nil end
    local scale = _G.UIParent and type(_G.UIParent.GetEffectiveScale) == "function"
        and _G.UIParent:GetEffectiveScale() or 1
    cx, cy = tonumber(cx), tonumber(cy)
    if not cx or not cy or not scale or scale <= 0 then return nil end
    cx, cy = cx / scale, cy / scale

    local okGeom, left, right, top, bottom = pcall(function()
        return canvas:GetLeft(), canvas:GetRight(), canvas:GetTop(), canvas:GetBottom()
    end)
    if not okGeom then return nil end
    left, right, top, bottom = tonumber(left), tonumber(right), tonumber(top), tonumber(bottom)
    if not left or not right or not top or not bottom or right <= left or top <= bottom then return nil end
    local x = (cx - left) / (right - left) * 100
    local y = (cy - bottom) / (top - bottom) * 100
    if x < 0 or x > 100 or y < 0 or y > 100 then return nil end

    local name
    local api = _G.C_Map
    if api and type(api.GetMapInfoAtPosition) == "function" then
        local ok, info = pcall(api.GetMapInfoAtPosition, mapID, x / 100, y / 100)
        if ok and type(info) == "table" then name = plain(info.name) end
    end
    return x, y, (type(name) == "string" and name ~= "") and name or zoneName(mapID)
end
M.GetCursorXY = cursorPosition

---------------------------------------------------------------------------
-- Drawing
---------------------------------------------------------------------------

local function precision()
    local value = tonumber(option("precision"))
    if not value then value = 1 end
    value = math.floor(value)
    if value < 0 then value = 0 elseif value > MAX_PRECISION then value = MAX_PRECISION end
    return value
end

local function coordinate(value)
    return format("%." .. precision() .. "f", value)
end

local function refreshText()
    if not (titleText and zoneText and playerText and cursorText) then return end
    titleText:SetText(L["PandaQuest coordinates"])
    zoneText:SetText(format(L["Zone: %s"], zoneName(playerMapID or nil) or L["Unknown zone"]))
    if playerX then
        playerText:SetText(format(L["You: %s, %s"], coordinate(playerX), coordinate(playerY)))
    else
        playerText:SetText(L["No map coordinates"])
    end
    if option("showCursor") ~= false and cursorX then
        cursorText:SetText(format(L["Cursor: %s, %s"], coordinate(cursorX), coordinate(cursorY)))
    else
        cursorText:SetText("")
    end
end

local function applyScale()
    if not frame or ns.Compat.InCombatLockdown() then return end
    local scale = tonumber(option("frameScale")) or 1
    if scale <= 0 then scale = 1 end
    frame:SetScale(scale)
end

local function applyPosition()
    if not frame then return end
    local point = option("point") or "CENTER"
    frame:ClearAllPoints()
    -- A hand-edited profile can hold a bad anchor; never let that keep the addon from loading.
    pcall(frame.SetPoint, frame, point, _G.UIParent, point,
        tonumber(option("x")) or 0, tonumber(option("y")) or -120)
end

---------------------------------------------------------------------------
-- The frame
---------------------------------------------------------------------------

local function onDragStart()
    if dragging or not frame or option("locked") == true then return end
    if ns.Compat.InCombatLockdown() then return end
    dragging = true
    frame:StartMoving()
end

local function onDragStop()
    if not dragging then return end
    dragging = false
    frame:StopMovingOrSizing()
    local point, _, _, x, y = frame:GetPoint(1)
    if point then
        store("point", point)
        store("x", x)
        store("y", y)
    end
end

local function onFrameUpdate()
    local t = now()
    local step = t - lastTick
    lastTick = t
    if step < 0 or step > 1 then step = 0 end   -- a loading screen must not skip ahead
    accum = accum + step
    if accum < PLAYER_INTERVAL then return end
    accum = 0
    playerMapID, playerX, playerY = mapPosition()
    refreshText()
end

local function onWorldMapUpdate()
    if not (frame and frame:IsShown()) or option("showCursor") == false then return end
    local t = now()
    if t - lastCursorAt < CURSOR_INTERVAL then return end
    lastCursorAt = t
    local x, y, zone = cursorPosition()
    if x then
        cursorX, cursorY, cursorZone = x, y, zone
    else
        cursorX, cursorY, cursorZone = nil, nil, nil
    end
    refreshText()
end

local function hookWorldMap()
    local wm = _G.WorldMapFrame
    if hookedMap or not wm or type(wm.HookScript) ~= "function" then return end
    if ns.Compat.InCombatLockdown() then return end
    if pcall(wm.HookScript, wm, "OnUpdate", onWorldMapUpdate) then hookedMap = true end
end

local function createFrame()
    if frame or type(_G.CreateFrame) ~= "function" then return frame end
    frame = _G.CreateFrame("Frame", "PandaQuestCoordinates", _G.UIParent)
    if frame.SetFrameStrata then frame:SetFrameStrata("MEDIUM") end
    if frame.SetClampedToScreen then frame:SetClampedToScreen(true) end
    frame:SetSize(WIDTH, HEIGHT)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    if frame.RegisterForDrag then frame:RegisterForDrag("LeftButton") end

    titleText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    titleText:SetPoint("TOPLEFT", frame, "TOPLEFT", 6, -5)
    zoneText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    zoneText:SetPoint("TOPLEFT", frame, "TOPLEFT", 6, -20)
    playerText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    playerText:SetPoint("TOPLEFT", frame, "TOPLEFT", 6, -34)
    cursorText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    cursorText:SetPoint("TOPLEFT", frame, "TOPLEFT", 6, -48)

    frame:SetScript("OnDragStart", onDragStart)
    frame:SetScript("OnDragStop", onDragStop)
    frame:SetScript("OnUpdate", onFrameUpdate)
    lastTick = now()
    frame:Hide()
    M.frame = frame
    applyScale()
    applyPosition()
    refreshText()
    return frame
end

---------------------------------------------------------------------------
-- Public controls
---------------------------------------------------------------------------

function M.Show()
    local f = createFrame()
    if not f then return false end
    store("showCoords", true)
    f:Show()
    playerMapID, playerX, playerY = mapPosition()
    refreshText()
    return true
end

function M.Hide()
    store("showCoords", false)
    if frame then frame:Hide() end
end

function M.Toggle()
    if frame and frame:IsShown() then M.Hide() else M.Show() end
    return frame and frame:IsShown() or false
end

--- /pq where: print the current coordinates, or say plainly that this map has none.
function M.Where()
    local mapID, x, y = mapPosition()
    if not x then
        Log.Print(L["No map position is available here."])
        return false
    end
    Log.Print(L["You are in %s at %s, %s"], zoneName(mapID), coordinate(x), coordinate(y))
    return true
end

function M.ResetPosition()
    local defaults = FALLBACK
    store("point", defaults.point)
    store("x", defaults.x)
    store("y", defaults.y)
    applyPosition()
end

function M.GetState()
    return {
        shown = frame and frame:IsShown() or false,
        zone = zoneName(playerMapID or nil),
        player = playerX and { x = playerX, y = playerY, mapID = playerMapID } or nil,
        cursor = cursorX and { x = cursorX, y = cursorY, zone = cursorZone } or nil,
    }
end

M.OPTION_KEYS = { "showCoords", "showCursor", "precision", "frameScale" }
M.OPTION_LABELS = {
    showCoords = L["Show coordinates"],
    showCursor = L["Show cursor coordinates on the world map"],
    precision = L["Decimal places"],
    frameScale = L["Frame scale"],
}

function M.OnInitialize()
    createFrame()
    local PQ = ns.PQ
    if not (PQ and PQ.commands) then return end
    -- The slash commands are declared centrally too; fill them in only when they are absent.
    if type(PQ.commands.coords) ~= "function" then
        PQ.commands.coords = function() M.Toggle() end
    end
    if type(PQ.commands.where) ~= "function" then
        PQ.commands.where = function() M.Where() end
    end
end

function M.OnEnable()
    createFrame()
    applyScale()
    applyPosition()
    hookWorldMap()
    if option("showCoords") == true then
        if frame then frame:Show() end
    elseif frame then
        frame:Hide()
    end
end

function M.OnDisable()
    if frame then frame:Hide() end
end

function M.OnProfileChanged()
    if not frame then return end
    applyScale()
    applyPosition()
    if option("showCoords") == true then frame:Show() else frame:Hide() end
    refreshText()
end
