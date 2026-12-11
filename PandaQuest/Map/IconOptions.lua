-- Map/IconOptions.lua: pin presentation. The pulse uses its own overlay texture so PandaQuest's
-- own target glow (Map/Pins.lua) keeps its behaviour; nothing here writes to a pin's alpha.
local _, ns = ...
local L = ns.L
local M = ns.PQ:GetModule("IconOptions"); ns.IconOptions = M

local LAYERS = { "available", "objective", "turnin", "custom", "profession" }
local LAYER_LABEL = {
    available = L["Available quests"], objective = L["Quest objectives"],
    turnin = L["Quest turn-ins"], custom = L["Custom pins"], profession = L["Profession nodes"],
}
local overlay = setmetatable({}, { __mode = "k" })
local hooked = setmetatable({}, { __mode = "k" })
local hovered = setmetatable({}, { __mode = "k" })
local driver, button, fromKrowi, since = nil, nil, false, 0
local seen = {}
local MAX_PULSED = 160

local function settings()
    local p = ns.PQ and ns.PQ.db and ns.PQ.db.profile
    if type(p) ~= "table" then return {} end
    if type(p.iconOptions) ~= "table" then p.iconOptions = {} end
    local s = p.iconOptions
    -- Opt-in: the little "PQ" button was unclear on the map. Existing profiles get it switched off
    -- once; anyone who explicitly turns it back on keeps that choice.
    if s.worldMapButton == nil then s.worldMapButton = false end
    return s
end

local function active()
    return ns.IsModuleWanted("IconOptions")
        and ((settings().flash ~= false) or (settings().hover ~= false)
            or (settings().worldMapButton ~= false))
end

local function overlayFor(pin)
    local texture = overlay[pin]
    if not texture then
        if not pin.CreateTexture then return nil end
        texture = pin:CreateTexture(nil, "OVERLAY")
        texture:SetTexture("Interface\\BUTTONS\\UI-Button-Highlight")
        texture:SetBlendMode("ADD")
        texture:SetVertexColor(1, 0.82, 0.22)
        texture:SetAllPoints(pin)
        texture:SetAlpha(0)
        overlay[pin] = texture
    end
    if not hooked[pin] and pin.HookScript then
        pin:HookScript("OnEnter", function() hovered[pin] = true end)
        pin:HookScript("OnLeave", function() hovered[pin] = nil end)
        hooked[pin] = true
    end
    return texture
end

local function applyPin(pin, want, pulse)
    if want then
        local texture = overlayFor(pin)
        if texture then texture:SetAlpha(pulse) end
    else
        local texture = overlay[pin]
        if texture then texture:SetAlpha(0) end
    end
end

local function onUpdate(_, elapsed)
    since = since + (elapsed or 0)
    if since < 0.08 then return end
    since = 0
    if not active() then
        if driver then driver:Hide() end
        return
    end
    local Pins = ns.Pins
    if not (Pins and Pins.GetSpecs and Pins.GetPin) then return end
    local specs = Pins.GetSpecs() or {}
    local currentKey = Pins.GetCurrentKey and Pins.GetCurrentKey() or nil
    local flash = settings().flash ~= false and currentKey ~= nil
    local hover = settings().hover ~= false
    local clock = ns.Compat.NowMs and ns.Compat.NowMs() / 1000 or 0
    local pulse = 0.16 + 0.16 * (0.5 + 0.5 * math.sin(clock * 4))
    wipe(seen)
    for i = 1, math.min(#specs, MAX_PULSED) do
        local spec = specs[i]
        local pin = Pins.GetPin(spec.key)
        if pin and pin.spec == spec then
            seen[pin] = true
            applyPin(pin, (hover and hovered[pin] == true)
                or (flash and spec.keys and spec.keys[currentKey]) and true or false, pulse)
        end
        if flash then
            local mini = Pins.GetPin(spec.key, true)
            if mini and mini.spec == spec then
                seen[mini] = true
                applyPin(mini, spec.keys and spec.keys[currentKey] and true or false, pulse)
            end
        end
    end
    for pin, texture in pairs(overlay) do
        if not seen[pin] then texture:SetAlpha(0) end
    end
end

local function toggleWindow()
    if not ns.IsModuleWanted("IconOptions") or settings().worldMapButton == false then return end
    if ns.QuestBrowser and ns.QuestBrowser.Toggle then ns.QuestBrowser.Toggle()
    elseif ns.MainWindow and ns.MainWindow.Open then ns.MainWindow.Open("quests")
    elseif ns.Options and ns.Options.Open then ns.Options.Open() end
end

local function installButton()
    if button then return end
    local lib = LibStub and LibStub("Krowi_WorldMapButtons-1.4", true)
    if lib and type(lib.Add) == "function" then
        local ok, created = pcall(function()
            return lib:Add({ Icon = "Interface\\Icons\\INV_Misc_QuestionMark", Func = toggleWindow,
                TooltipText = L["Toggle PandaQuest"] })
        end)
        if ok and created then button, fromKrowi = created, true; return end
    end
    local map = ns.MapCompat and ns.MapCompat.GetWorldMap and ns.MapCompat.GetWorldMap() or _G.WorldMapFrame
    if not (map and CreateFrame) then return end
    local control = CreateFrame("Button", "PandaQuestWorldMapButton", map, "UIPanelButtonTemplate")
    control:SetSize(26, 22)
    control:SetPoint("TOPLEFT", 8, -8)
    control:SetText("")
    local icon = control:CreateTexture(nil, "ARTWORK")
    icon:SetTexture("Interface\\AddOns\\PandaQuest\\Textures\\icon")
    icon:SetSize(18, 18)
    icon:SetPoint("CENTER")
    if icon.SetTexCoord then icon:SetTexCoord(0.08, 0.92, 0.08, 0.92) end
    control:SetScript("OnClick", toggleWindow)
    control:SetScript("OnEnter", function(self)
        if not GameTooltip then return end
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOMLEFT")
        GameTooltip:SetText(L["Toggle PandaQuest"], 1, 0.82, 0)
        GameTooltip:Show()
    end)
    control:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    button = control
end

local function removeButton()
    if not button then return end
    if fromKrowi then
        local lib = LibStub and LibStub("Krowi_WorldMapButtons-1.4", true)
        if lib and type(lib.Remove) == "function" then pcall(lib.Remove, lib, button) end
    else
        button:SetScript("OnClick", nil)
        button:Hide()
    end
    button, fromKrowi = nil, false
end

function M.ApplySettings()
    if settings().worldMapButton == false then removeButton() else installButton() end
    if not driver and CreateFrame then
        driver = CreateFrame("Frame", "PandaQuestIconPulse")
        driver:SetScript("OnUpdate", onUpdate)
    end
    if driver then driver:SetShown(active()) end
end

function M.BuildOptions()
    local args = {
        info = { type = "description", order = 0, fontSize = "medium",
            name = L["Pin flash, map hover highlight, layer visibility and a world-map button."] },
        flash = { type = "toggle", order = 1, width = "full", name = L["Flash the current target pin"],
            get = function() return settings().flash ~= false end,
            set = function(_, value) settings().flash = value and true or false; M.ApplySettings() end },
        hover = { type = "toggle", order = 2, width = "full", name = L["Highlight pins on hover"],
            get = function() return settings().hover ~= false end,
            set = function(_, value) settings().hover = value and true or false; M.ApplySettings() end },
        worldMapButton = { type = "toggle", order = 3, width = "full", name = L["World-map button"],
            desc = L["Off by default; adds a PandaQuest button to the world map."],
            get = function() return settings().worldMapButton ~= false end,
            set = function(_, value) settings().worldMapButton = value and true or false; M.ApplySettings() end },
        layersHeader = { type = "header", order = 10, name = L["Map layers"] },
    }
    for i, layer in ipairs(LAYERS) do
        args[layer] = { type = "toggle", order = 11 + i, width = "full", name = LAYER_LABEL[layer],
            get = function() return not (ns.Pins and ns.Pins.IsLayerVisible
                and ns.Pins.IsLayerVisible(layer) == false) end,
            set = function(_, value)
                if ns.Pins and ns.Pins.SetLayerVisible then ns.Pins.SetLayerVisible(layer, value) end
            end }
    end
    return { type = "group", order = 12.4, name = L["Map icons"], args = args }
end

function M.OnInitialize()
    if ns.Options and ns.Options.AddSection then ns.Options.AddSection("iconOptions", M.BuildOptions) end
end

function M.OnEnable()
    M.ApplySettings()
end

function M.OnProfileChanged()
    M.ApplySettings()
end

function M.OnDisable()
    removeButton()
    if driver then driver:Hide() end
    for pin, texture in pairs(overlay) do texture:SetAlpha(0); hooked[pin] = nil; hovered[pin] = nil end
    wipe(overlay)
    since = 0
end
