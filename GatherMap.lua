-- ============================================================
-- GatherMap - Gathering node overlay for the World Map
-- ============================================================

GatherMapDB = GatherMapDB or { nodes = {} }
local GatherMap = {}  -- used as the HereBeDragons-Pins ref handle

local NODE_BORDER_COLORS = {
    Ore    = { 0.75, 0.78, 0.82, 1 },  -- silver
    Herb   = { 0.20, 0.85, 0.20, 1 },  -- green
    Lumber = { 1.00, 0.82, 0.00, 1 },  -- gold
    Fish   = { 0.20, 0.50, 1.00, 1 },  -- blue
}

local NODE_TEXTURES = {
    Ore    = "Interface\\Icons\\Trade_Mining",
    Herb   = "Interface\\Icons\\Trade_Herbalism",
    Lumber = "Interface\\Icons\\Trade_Logging",
    Fish   = "Interface\\Icons\\Trade_Fishing",
}

local ORE_SUBCLASSES    = { "metal", "ore", "stone" }
local HERB_SUBCLASSES   = { "herb" }
local LUMBER_SUBCLASSES = { "wood", "lumber", "log" }

-- Name-based fallback keywords used when subclass is "Junk" or "Other"
local HERB_NAMES   = { "dust", "petal", "spore", "pod", "seed", "leaf", "blossom" }
local ORE_NAMES    = { "nugget", "fragment", "chunk", "slag" }

-- Game object (node) name keywords for type detection at cast time.
-- Mining nodes always contain one of these words ("Copper Vein", "Iron Deposit", etc.).
-- Lumber nodes follow a similar pattern. Herb nodes are just named after the plant.
local ORE_NODE_KEYWORDS    = { "vein", "deposit", "seam", "lode" }
local LUMBER_NODE_KEYWORDS = { "timber", "lumber", "log", "sapling" }
local FISH_NODE_KEYWORDS   = { "school", "swarm", "wreckage", "hole" }

local FISH_SUBCLASSES = { "fish", "fishing" }
-- Item name keywords for fish that have generic subclasses ("Food & Drink", etc.)
local FISH_NAMES = { "fish", "snapper", "salmon", "trout", "bass", "carp", "cod", "eel", "grouper" }

-- Items that appear as secondary drops across many nodes and should never
-- be used to identify or name a node.
local IGNORED_ITEMS = {
    ["Yseralline Seed"] = true,
}

-- ============================================================
-- Map Display
-- ============================================================
local HBD     = LibStub("HereBeDragons-2.0")
local HBDPins = LibStub("HereBeDragons-Pins-2.0")

local displayedIcons  = {}
local worldMapPinPool = {}  -- pin pool (recycled between refreshes)

local minimapIcons       = {}  -- icon pool (recycled between refreshes)
local activeMinimapIcons = {}  -- icons currently registered with HBDPins

local RING_SEGMENTS = 16
local TWO_PI = math.pi * 2

-- Hue ranges per node type.  Each type occupies a distinct part of the
-- color wheel so ore/herb/lumber are instantly recognisable by family.
local TYPE_HUE_RANGES = {
    Ore    = { 200, 280 },  -- blues / purples
    Herb   = {  60, 150 },  -- greens / yellows
    Lumber = {  10,  50 },  -- oranges
    Fish   = { 170, 195 },  -- cyans / teals
}

local function HSVtoRGB(h, s, v)
    local c = v * s
    local x = c * (1 - math.abs((h / 60) % 2 - 1))
    local m = v - c
    local r, g, b
    if     h < 60  then r, g, b = c, x, 0
    elseif h < 120 then r, g, b = x, c, 0
    elseif h < 180 then r, g, b = 0, c, x
    elseif h < 240 then r, g, b = 0, x, c
    elseif h < 300 then r, g, b = x, 0, c
    else                r, g, b = c, 0, x
    end
    return r + m, g + m, b + m
end

-- Build a name→{r,g,b} table for all nodes on a map.
-- Each type's names are sorted alphabetically then spread evenly across
-- that type's hue range, guaranteeing distinct colors within each type.
local function BuildNodeColorTable(mapID)
    local nodes = GatherMapDB.nodes[mapID]
    if not nodes then return {} end

    local namesByType = {}
    local seen = {}
    for _, node in ipairs(nodes) do
        if TYPE_HUE_RANGES[node.type] and not seen[node.name] then
            seen[node.name] = true
            namesByType[node.type] = namesByType[node.type] or {}
            table.insert(namesByType[node.type], node.name)
        end
    end

    local colors = {}
    for nodeType, names in pairs(namesByType) do
        table.sort(names)
        local hMin, hMax = TYPE_HUE_RANGES[nodeType][1], TYPE_HUE_RANGES[nodeType][2]
        local count = #names
        for i, name in ipairs(names) do
            local t = count == 1 and 0.5 or (i - 1) / (count - 1)
            local r, g, b = HSVtoRGB(hMin + t * (hMax - hMin), 0.85, 0.95)
            colors[name] = { r, g, b }
        end
    end
    return colors
end

local function ShowNodeTooltip(self, node)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:ClearLines()
    GameTooltip:AddLine(node.name, 1, 1, 1)
    local pinStats = node.id and GatherMapDB.nodeStats and GatherMapDB.nodeStats[node.id]
    if pinStats and next(pinStats) then
        local totalVisits, totalItems = 0, 0
        local charLines = {}
        for charKey, ns in pairs(pinStats) do
            local v  = ns.visits or 0
            local it = ns.items  or 0
            if v > 0 then
                totalVisits = totalVisits + v
                totalItems  = totalItems  + it
                table.insert(charLines, { char = charKey, visits = v, items = it })
            end
        end
        if totalVisits > 0 then
            table.sort(charLines, function(a, b) return a.visits > b.visits end)
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine("This node:", 1, 0.82, 0)
            for _, cl in ipairs(charLines) do
                GameTooltip:AddDoubleLine("  " .. cl.char,
                    cl.visits .. "x  /  " .. cl.items .. " items",
                    0.8, 0.8, 0.8, 1, 1, 1)
            end
            if #charLines > 1 then
                GameTooltip:AddDoubleLine("  Total",
                    totalVisits .. "x  /  " .. totalItems .. " items",
                    1, 0.82, 0, 1, 1, 1)
            end
        end
    end
    GameTooltip:Show()
end

local function GetMinimapIcon(size)
    local icon = table.remove(minimapIcons)
    if not icon then
        icon = CreateFrame("Button", nil, UIParent)
        icon:EnableMouse(true)
        -- Invisible hit-rect texture so mouse events fire on the button area
        icon:SetNormalTexture("Interface\\Buttons\\WHITE8x8")
        icon:GetNormalTexture():SetAlpha(0)
        -- Pre-create ring line segments
        icon.lines = {}
        for i = 1, RING_SEGMENTS do
            local line = icon:CreateLine(nil, "OVERLAY")
            line:SetTexture("Interface\\Buttons\\WHITE8x8")
            line:SetThickness(1.5)
            icon.lines[i] = line
        end
        icon:SetScript("OnEnter", function(self)
            local node = self.nodeRef
            if not node then return end
            ShowNodeTooltip(self, node)
        end)
        icon:SetScript("OnLeave", function(self)
            if GameTooltip:GetOwner() == self then
                GameTooltip:Hide()
            end
        end)
    end
    icon:SetSize(size, size)
    -- Update line positions for current size
    local radius = (size - 2) / 2
    for i, line in ipairs(icon.lines) do
        local a1 = (i - 1) * (TWO_PI / RING_SEGMENTS)
        local a2 =  i      * (TWO_PI / RING_SEGMENTS)
        line:SetStartPoint("CENTER", math.cos(a1) * radius, math.sin(a1) * radius)
        line:SetEndPoint(  "CENTER", math.cos(a2) * radius, math.sin(a2) * radius)
    end
    return icon
end

local RefreshMinimapPins = function()
    HBDPins:RemoveAllMinimapIcons(GatherMap)
    for _, icon in ipairs(activeMinimapIcons) do
        icon:Hide()
        icon:SetParent(UIParent)
        table.insert(minimapIcons, icon)
    end
    wipe(activeMinimapIcons)

    if not GatherMapCharDB.enabled then
        if GatherMapDB.debug then print("|cff00ff00GatherMap debug|r minimap: disabled, skipping") end
        return
    end
    local mapID = C_Map.GetBestMapForUnit("player")
    if not mapID then
        if GatherMapDB.debug then print("|cff00ff00GatherMap debug|r minimap: no mapID") end
        return
    end
    local nodes = GatherMapDB.nodes[mapID]
    if GatherMapDB.debug then
        local allMapIDs = {}
        for k in pairs(GatherMapDB.nodes) do table.insert(allMapIDs, k) end
        print(string.format("|cff00ff00GatherMap debug|r minimap: mapID=%d, nodeCount=%s, storedMapIDs=%s",
            mapID,
            nodes and tostring(#nodes) or "nil",
            table.concat(allMapIDs, ",")))
    end
    if not nodes then return end

    local nodeColors = BuildNodeColorTable(mapID)
    local size = GatherMapCharDB.minimapIconSize or 12
    local pinCount = 0
    for _, node in ipairs(nodes) do
        local typeEnabled = (node.type == "Ore"    and GatherMapCharDB.showOre    ~= false)
                         or (node.type == "Herb"   and GatherMapCharDB.showHerb   ~= false)
                         or (node.type == "Lumber" and GatherMapCharDB.showLumber ~= false)
                         or (node.type == "Fish"   and GatherMapCharDB.showFish   ~= false)
        local nameEnabled = not (GatherMapCharDB.hiddenNodes and GatherMapCharDB.hiddenNodes[node.name])
        if typeEnabled and nameEnabled then
            local icon = GetMinimapIcon(size)
            local col = nodeColors[node.name] or { 1, 1, 1 }
            for _, line in ipairs(icon.lines) do
                line:SetVertexColor(col[1], col[2], col[3], 0.9)
            end
            icon.nodeRef = node
            HBDPins:AddMinimapIconMap(GatherMap, icon, mapID, node.x, node.y, false, false)
            table.insert(activeMinimapIcons, icon)
            pinCount = pinCount + 1
        end
    end
    if GatherMapDB.debug then
        print(string.format("|cff00ff00GatherMap debug|r minimap: registered %d pin(s)", pinCount))
    end
end

-- Gathered this login session only — never written to disk, resets on reload/relog.
local sessionStats     = {}
local sessionStartTime = date("%m/%d/%Y %H:%M")

local function GetWorldMapPin(size)
    local icon = table.remove(worldMapPinPool)
    if not icon then
        icon = CreateFrame("Frame", nil, UIParent)
        icon:EnableMouse(true)

        icon.border = icon:CreateTexture(nil, "BACKGROUND")
        icon.border:SetAllPoints()

        icon.tex = icon:CreateTexture(nil, "ARTWORK")
        icon.tex:SetPoint("TOPLEFT",     icon, "TOPLEFT",     2, -2)
        icon.tex:SetPoint("BOTTOMRIGHT", icon, "BOTTOMRIGHT", -2, 2)

        icon:SetScript("OnEnter", function(self)
            local node = self.nodeRef
            if not node then return end
            ShowNodeTooltip(self, node)
        end)
        icon:SetScript("OnLeave", function(self)
            if GameTooltip:GetOwner() == self then
                GameTooltip:Hide()
            end
        end)
        icon.tex:SetAlpha(0.9)

        local ag = icon.tex:CreateAnimationGroup()
        ag:SetLooping("BOUNCE")
        local alphaAnim = ag:CreateAnimation("Alpha")
        alphaAnim:SetFromAlpha(0.9)
        alphaAnim:SetToAlpha(0.2)
        alphaAnim:SetDuration(0.45)
        alphaAnim:SetSmoothing("IN_OUT")
        icon.pulseAnim = ag
    end
    icon:SetSize(size, size)
    return icon
end

local function ClearPins()
    HBDPins:RemoveAllWorldMapIcons(GatherMap)
    for _, icon in ipairs(displayedIcons) do
        if icon.pulseAnim and icon.pulseAnim:IsPlaying() then
            icon.pulseAnim:Stop()
            icon.tex:SetAlpha(0.9)
        end
        icon:Hide()
        icon:SetParent(UIParent)
        table.insert(worldMapPinPool, icon)
    end
    wipe(displayedIcons)
end

local function CreatePin(node, mapID)
    local size = GatherMapCharDB.iconSize or 17
    local icon = GetWorldMapPin(size)
    -- Hand off to HereBeDragons-Pins — it places the icon at the correct
    -- map position using MapCanvasDataProviderMixin, which keeps the icon
    -- at a fixed screen size regardless of zoom level.
    icon.tex:SetTexture(node.icon or NODE_TEXTURES[node.type])
    local bc = NODE_BORDER_COLORS[node.type] or NODE_BORDER_COLORS.Lumber
    icon.border:SetColorTexture(bc[1], bc[2], bc[3], bc[4])
    icon.nodeRef = node
    HBDPins:AddWorldMapIconMap(GatherMap, icon, mapID, node.x, node.y, HBD_PINS_WORLDMAP_SHOW_PARENT)
    table.insert(displayedIcons, icon)
end

local function RefreshPins()
    ClearPins()
    local mapShown     = WorldMapFrame:IsShown()
    local addonEnabled = GatherMapCharDB.enabled
    local mapID        = mapShown and WorldMapFrame:GetMapID()
    local mapInfoData  = mapID and C_Map.GetMapInfo(mapID)
    local isContinent  = mapInfoData and mapInfoData.mapType == Enum.UIMapType.Continent

    -- On continent maps the OnUpdate hover handler owns the summary panel.
    -- On zone maps show it directly; hide it in all other cases.
    if GatherMap_ZoneSummaryPanel then
        if mapShown and addonEnabled and GatherMapCharDB.showZoneSummary ~= false and not isContinent then
            GatherMap_ZoneSummaryPanel:Refresh()
            if not GatherMap_ZoneSummaryPanel:IsShown() then
                GatherMap_ZoneSummaryPanel:Show()
            end
        else
            GatherMap_ZoneSummaryPanel:Hide()
        end
    end

    if not mapShown or not addonEnabled then return end
    if not mapID then return end

    local nodes = GatherMapDB.nodes[mapID]
    if not nodes then return end

    for _, node in ipairs(nodes) do
        local typeEnabled = (node.type == "Ore"    and GatherMapCharDB.showOre    ~= false)
                         or (node.type == "Herb"   and GatherMapCharDB.showHerb   ~= false)
                         or (node.type == "Lumber" and GatherMapCharDB.showLumber ~= false)
                         or (node.type == "Fish"   and GatherMapCharDB.showFish   ~= false)
        local nameEnabled = not (GatherMapCharDB.hiddenNodes and GatherMapCharDB.hiddenNodes[node.name])
        if typeEnabled and nameEnabled then
            CreatePin(node, mapID)
        end
    end
end

-- ============================================================
-- Shared helper: ? button in a title bar that toggles a help popup
-- ============================================================
local function CreateHelpButton(titleBar, panel, helpText)
    local btn = CreateFrame("Button", nil, titleBar)
    btn:SetSize(18, 18)

    local bg = btn:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0.15, 0.15, 0.15, 0.9)

    local lbl = btn:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    lbl:SetAllPoints()
    lbl:SetText("?")
    lbl:SetTextColor(1, 0.82, 0)
    btn:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")

    local popup = CreateFrame("Frame", nil, panel, "BackdropTemplate")
    popup:SetWidth(240)
    popup:SetFrameStrata("TOOLTIP")
    popup:SetPoint("TOPLEFT", titleBar, "BOTTOMLEFT", 0, -4)
    popup:SetBackdrop({
        bgFile   = "Interface\\Buttons\\WHITE8x8",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 16,
        insets = { left = 8, right = 8, top = 8, bottom = 8 },
    })
    popup:SetBackdropColor(0.08, 0.08, 0.08, 1)
    popup:Hide()

    local helpStr = popup:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    helpStr:SetPoint("TOPLEFT", 10, -10)
    helpStr:SetWidth(220)
    helpStr:SetJustifyH("LEFT")
    helpStr:SetJustifyV("TOP")
    helpStr:SetWordWrap(true)
    helpStr:SetText(helpText)

    -- Size the popup to fit the text once it has been laid out
    popup:SetScript("OnShow", function()
        popup:SetHeight(helpStr:GetStringHeight() + 24)
    end)

    btn:SetScript("OnClick", function()
        popup:SetShown(not popup:IsShown())
    end)

    -- Close the popup when the player clicks anywhere on the parent window
    local function closePopup() popup:Hide() end
    panel:HookScript("OnMouseDown", closePopup)
    titleBar:HookScript("OnMouseDown", closePopup)

    return btn
end

-- Counts all carried items whose ID is in itemIDSet.
-- Uses GetItemCount() so it covers all bag types including the Reagent Bag (slot 5).
local function CountBagsForIDs(itemIDSet)
    if not itemIDSet or not next(itemIDSet) then return 0 end
    local total = 0
    for id in pairs(itemIDSet) do
        total = total + (GetItemCount(id) or 0)
    end
    return total
end

-- ============================================================
-- Stats Panel
-- ============================================================
local function CreateStatsPanel()
    local panel = CreateFrame("Frame", "GatherMap_StatsPanel", UIParent, "BackdropTemplate")
    panel:SetSize(360, 480)
    panel:SetPoint("CENTER")
    panel:SetFrameStrata("DIALOG")
    panel:SetMovable(true)
    panel:EnableMouse(true)
    panel:SetBackdrop({
        bgFile   = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 32,
        insets = { left = 11, right = 12, top = 12, bottom = 11 },
    })
    panel:Hide()

    -- Title bar — drag handle and home for title text + buttons
    local titleBar = CreateFrame("Frame", nil, panel)
    titleBar:SetHeight(28)
    titleBar:SetPoint("TOPLEFT", 8, -8)
    titleBar:SetPoint("TOPRIGHT", -8, -8)
    local titleBarBg = titleBar:CreateTexture(nil, "BACKGROUND")
    titleBarBg:SetAllPoints()
    titleBarBg:SetColorTexture(0, 0, 0, 0.4)
    titleBar:EnableMouse(true)
    titleBar:RegisterForDrag("LeftButton")
    titleBar:SetScript("OnDragStart", function() panel:StartMoving() end)
    titleBar:SetScript("OnDragStop", function() panel:StopMovingOrSizing() end)

    local closeBtn = CreateFrame("Button", nil, titleBar, "UIPanelCloseButton")
    closeBtn:SetPoint("RIGHT", titleBar, "RIGHT", 4, 0)
    closeBtn:SetScript("OnClick", function() panel:Hide() end)

    -- Gear button — opens the options panel
    local gearBtn = CreateFrame("Button", nil, titleBar)
    gearBtn:SetSize(22, 22)
    gearBtn:SetPoint("RIGHT", closeBtn, "LEFT", -6, 0)

    local gearTex = gearBtn:CreateTexture(nil, "ARTWORK")
    gearTex:SetAllPoints()
    gearTex:SetTexture("Interface\\Buttons\\UI-OptionsButton")
    gearBtn:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    gearBtn:SetScript("OnClick", function()
        if GatherMap_OptionsPanel then
            GatherMap_OptionsPanel:SetShown(not GatherMap_OptionsPanel:IsShown())
        end
    end)
    gearBtn:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine("GatherMap Options", 1, 1, 1)
        GameTooltip:Show()
    end)
    gearBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)

    local statsHelpBtn = CreateHelpButton(titleBar, panel,
        "GatherMap Stats tracks your gathering node visits by zone.\n\n" ..
        "All Stats — shows all recorded stats across every session. Use the Type and Node dropdowns to filter by node type or specific node name.\n\n" ..
        "Current Session — shows only stats from the current login. Resets each time you log in or reload.\n\n" ..
        "Use the character dropdown to filter by character or view all.\n\n" ..
        "Resize the window by dragging the bottom-right corner.")
    statsHelpBtn:SetPoint("RIGHT", gearBtn, "LEFT", -6, 0)

    local title = titleBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge")
    title:SetPoint("CENTER", titleBar, "CENTER", -27, 0)
    title:SetText("GatherMap Stats")

    local viewLabel = titleBar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    viewLabel:SetPoint("LEFT", titleBar, "LEFT", 10, 0)
    viewLabel:SetText("All")
    viewLabel:SetTextColor(0.6, 0.6, 0.6)

    local selectedChar = nil  -- set on show; nil means not yet initialised

    -- Filter state
    local filterType = nil   -- nil = All, "Ore" / "Herb" / "Lumber"
    local filterName = nil   -- nil = all names for the selected type, or a specific node name
    local nameTypeMap = {}   -- nodeName → nodeType, rebuilt each Populate
    local Populate           -- forward reference; assigned below

    -- Forward-declare so init functions can reference before frame creation
    local filterNameDropdown
    local filterTypeDropdown
    local filterSubArrow

    local function InitNameDropdown(self, level)
        if not filterType then return end
        local info = UIDropDownMenu_CreateInfo()

        info.text    = "All " .. filterType
        info.value   = nil
        info.checked = (filterName == nil)
        info.func    = function()
            filterName = nil
            UIDropDownMenu_SetText(filterNameDropdown, "All " .. filterType)
            Populate()
        end
        UIDropDownMenu_AddButton(info, level)

        local names = {}
        for name, nType in pairs(nameTypeMap) do
            if nType == filterType then table.insert(names, name) end
        end
        table.sort(names)

        for _, name in ipairs(names) do
            info = UIDropDownMenu_CreateInfo()
            info.text    = name
            info.value   = name
            info.checked = (filterName == name)
            info.func    = function()
                filterName = name
                UIDropDownMenu_SetText(filterNameDropdown, name)
                Populate()
            end
            UIDropDownMenu_AddButton(info, level)
        end
    end

    local function InitTypeDropdown(self, level)
        local info = UIDropDownMenu_CreateInfo()

        info.text    = "All Types"
        info.value   = nil
        info.checked = (filterType == nil)
        info.func    = function()
            filterType = nil
            filterName = nil
            UIDropDownMenu_SetText(filterTypeDropdown, "All Types")
            filterSubArrow:Hide()
            filterNameDropdown:Hide()
            Populate()
        end
        UIDropDownMenu_AddButton(info, level)

        for _, t in ipairs({ "Ore", "Herb", "Lumber" }) do
            info = UIDropDownMenu_CreateInfo()
            info.text    = t
            info.value   = t
            info.checked = (filterType == t)
            info.func    = function()
                filterType = t
                filterName = nil
                UIDropDownMenu_SetText(filterTypeDropdown, t)
                UIDropDownMenu_SetText(filterNameDropdown, "All " .. t)
                UIDropDownMenu_Initialize(filterNameDropdown, InitNameDropdown)
                filterSubArrow:Show()
                filterNameDropdown:Show()
                Populate()
            end
            UIDropDownMenu_AddButton(info, level)
        end
    end

    local allStatsLabel = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    allStatsLabel:SetPoint("TOP", panel, "TOP", 0, -44)
    allStatsLabel:SetText("All Stats")
    allStatsLabel:SetTextColor(1, 1, 1)

    filterTypeDropdown = CreateFrame("Frame", "GatherMap_StatsTypeDropdown", panel, "UIDropDownMenuTemplate")
    filterTypeDropdown:SetPoint("TOPLEFT", 0, -64)
    UIDropDownMenu_SetWidth(filterTypeDropdown, panel:GetWidth() - 64)
    UIDropDownMenu_Initialize(filterTypeDropdown, InitTypeDropdown)
    UIDropDownMenu_SetText(filterTypeDropdown, "All Types")

    -- Hierarchical connector shown when the name dropdown is visible
    filterSubArrow = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    filterSubArrow:SetPoint("TOPLEFT", 12, -96)
    filterSubArrow:SetText("|cff666666└|r")
    filterSubArrow:Hide()

    filterNameDropdown = CreateFrame("Frame", "GatherMap_StatsNameDropdown", panel, "UIDropDownMenuTemplate")
    filterNameDropdown:SetPoint("TOPLEFT", 20, -90)
    UIDropDownMenu_SetWidth(filterNameDropdown, panel:GetWidth() - 84)
    UIDropDownMenu_Initialize(filterNameDropdown, InitNameDropdown)
    filterNameDropdown:Hide()

    local charDropdown = CreateFrame("Frame", "GatherMap_StatsCharDropdown", panel, "UIDropDownMenuTemplate")
    charDropdown:SetPoint("TOPLEFT", 0, -124)
    UIDropDownMenu_SetWidth(charDropdown, panel:GetWidth() - 64)

    -- Header shown in session mode (three lines at fixed offsets)
    local sessionTitle = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    sessionTitle:SetPoint("TOP", panel, "TOP", 0, -44)
    sessionTitle:SetText("Current Session")
    sessionTitle:SetTextColor(1, 1, 1)
    sessionTitle:Hide()

    local sessionChar = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    sessionChar:SetPoint("TOP", panel, "TOP", 0, -64)
    sessionChar:SetTextColor(0.9, 0.9, 0.9)
    sessionChar:Hide()

    local sessionTime = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    sessionTime:SetPoint("TOP", panel, "TOP", 0, -80)
    sessionTime:SetTextColor(0.65, 0.65, 0.65)
    sessionTime:Hide()

    local scrollFrame = CreateFrame("ScrollFrame", nil, panel, "UIPanelScrollFrameTemplate")

    local sessionMode = false

    local function ApplyScrollFramePosition()
        scrollFrame:ClearAllPoints()
        if sessionMode then
            scrollFrame:SetPoint("TOPLEFT", 12, -100)
        else
            scrollFrame:SetPoint("TOPLEFT", 12, -164)
        end
        scrollFrame:SetPoint("BOTTOMRIGHT", -30, 58)
    end

    ApplyScrollFramePosition()

    local scrollChild = CreateFrame("Frame", nil, scrollFrame)
    scrollChild:SetWidth(scrollFrame:GetWidth())
    scrollChild:SetHeight(1)
    scrollFrame:SetScrollChild(scrollChild)

    -- Horizontal scrollbar — shown when content is wider than the visible frame
    local hScrollBar = CreateFrame("Slider", nil, panel)
    hScrollBar:SetOrientation("HORIZONTAL")
    hScrollBar:SetHeight(14)
    hScrollBar:SetPoint("TOPLEFT",  scrollFrame, "BOTTOMLEFT",  0, -2)
    hScrollBar:SetPoint("TOPRIGHT", scrollFrame, "BOTTOMRIGHT", 0, -2)

    local hTrack = hScrollBar:CreateTexture(nil, "BACKGROUND")
    hTrack:SetAllPoints()
    hTrack:SetColorTexture(0.08, 0.08, 0.08, 0.8)

    hScrollBar:SetThumbTexture("Interface\\Buttons\\WHITE8x8")
    local hThumb = hScrollBar:GetThumbTexture()
    hThumb:SetSize(32, 10)
    hThumb:SetVertexColor(0.45, 0.45, 0.45, 1)

    hScrollBar:SetMinMaxValues(0, 0)
    hScrollBar:SetValue(0)
    hScrollBar:SetScript("OnValueChanged", function(self, value)
        scrollFrame:SetHorizontalScroll(value)
    end)
    hScrollBar:Hide()

    local rows = {}

    local COL_NODE   = 8
    local COL_VISITS = 178
    local COL_ITEMS  = 218
    local COL_BAGS   = 258

    -- Minimum content widths: right edge of last column + small margin
    local MIN_W_ALL     = COL_ITEMS + 44   -- 262 — no Bags column
    local MIN_W_SESSION = COL_BAGS  + 44   -- 302 — includes Bags column

    local function UpdateHScroll()
        local minW   = sessionMode and MIN_W_SESSION or MIN_W_ALL
        local frameW = scrollFrame:GetWidth()
        scrollChild:SetWidth(math.max(frameW, minW))
        local range = math.max(0, minW - frameW)
        if range > 0 then
            hScrollBar:SetMinMaxValues(0, range)
            hScrollBar:SetValue(math.min(hScrollBar:GetValue(), range))
            hScrollBar:Show()
        else
            hScrollBar:SetValue(0)
            scrollFrame:SetHorizontalScroll(0)
            hScrollBar:Hide()
        end
    end

    local function AddRow(y, indent, nodeText, visitsText, itemsText, font, r, g, b)
        local n = scrollChild:CreateFontString(nil, "OVERLAY", font)
        n:SetPoint("TOPLEFT", COL_NODE + indent, -y)
        n:SetWidth(165 - indent)
        n:SetJustifyH("LEFT")
        n:SetText(nodeText)
        if r then n:SetTextColor(r, g, b) end
        table.insert(rows, n)

        if visitsText then
            local v = scrollChild:CreateFontString(nil, "OVERLAY", font)
            v:SetPoint("TOPLEFT", COL_VISITS, -y)
            v:SetWidth(36)
            v:SetJustifyH("RIGHT")
            v:SetText(visitsText)
            if r then v:SetTextColor(r, g, b) end
            table.insert(rows, v)
        end

        if itemsText then
            local it = scrollChild:CreateFontString(nil, "OVERLAY", font)
            it:SetPoint("TOPLEFT", COL_ITEMS, -y)
            it:SetWidth(36)
            it:SetJustifyH("RIGHT")
            it:SetText(itemsText)
            if r then it:SetTextColor(r, g, b) end
            table.insert(rows, it)
        end
    end

    local function AddSep(y)
        local sep = scrollChild:CreateTexture(nil, "ARTWORK")
        sep:SetColorTexture(0.35, 0.35, 0.35, 0.6)
        sep:SetHeight(1)
        sep:SetPoint("TOPLEFT", 4, -y)
        sep:SetPoint("TOPRIGHT", -4, -y)
        table.insert(rows, sep)
    end

    -- Shared helper: renders zone/node rows for one block of nodeStats.
    -- nodeStats mirrors GatherMapDB.stats[charKey] or sessionStats.
    -- showBags: when true, adds a right-anchored "Bags" column (session mode only).
    local function RenderBlock(nodeStats, y, showBags)
        AddRow(y, 0, "Node Type", "Nodes", "Items", "GameFontNormalSmall", 0.6, 0.6, 0.6)
        if showBags then
            local bagsHdr = scrollChild:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            bagsHdr:SetPoint("TOPLEFT", COL_BAGS, -y)
            bagsHdr:SetWidth(36)
            bagsHdr:SetJustifyH("RIGHT")
            bagsHdr:SetText("Bags")
            bagsHdr:SetTextColor(0.6, 0.6, 0.6)
            table.insert(rows, bagsHdr)
        end
        y = y + 4
        AddSep(y)
        y = y + 8

        local zoneMap = {}
        for nodeName, entry in pairs(nodeStats) do
            if type(entry) == "table" and entry.zones then
                local typeOk = (filterType == nil) or (nameTypeMap[nodeName] == filterType)
                local nameOk = (filterName == nil) or (nodeName == filterName)
                if typeOk and nameOk then
                    for zoneName, zoneData in pairs(entry.zones) do
                        local zoneVisits = type(zoneData) == "table" and zoneData.visits or (zoneData or 0)
                        local zoneItems  = type(zoneData) == "table" and zoneData.items  or 0
                        zoneMap[zoneName] = zoneMap[zoneName] or {}
                        table.insert(zoneMap[zoneName], {
                            name    = nodeName,
                            visits  = zoneVisits,
                            items   = zoneItems,
                            itemIDs = entry.itemIDs,
                        })
                    end
                end
            end
        end

        local zones = {}
        for z in pairs(zoneMap) do table.insert(zones, z) end
        table.sort(zones)

        for _, zoneName in ipairs(zones) do
            local zLabel = scrollChild:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            zLabel:SetPoint("TOPLEFT", COL_NODE, -y)
            zLabel:SetText("|cffadd8e6" .. zoneName .. "|r")
            table.insert(rows, zLabel)
            y = y + 18

            local nodeList = zoneMap[zoneName]
            table.sort(nodeList, function(a, b) return a.visits > b.visits end)

            for _, node in ipairs(nodeList) do
                AddRow(y, 12, node.name, tostring(node.visits), tostring(node.items),
                    "GameFontHighlight", 0.9, 0.9, 0.9)
                if showBags and node.itemIDs and next(node.itemIDs) then
                    local count = CountBagsForIDs(node.itemIDs)
                    local bagFs = scrollChild:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
                    bagFs:SetPoint("TOPLEFT", COL_BAGS, -y)
                    bagFs:SetWidth(36)
                    bagFs:SetJustifyH("RIGHT")
                    bagFs:SetText(tostring(count))
                    bagFs:SetTextColor(0.9, 0.9, 0.9)
                    table.insert(rows, bagFs)
                end
                y = y + 17
            end
            y = y + 4
        end

        y = y + 6
        AddSep(y)
        y = y + 10
        return y
    end

    Populate = function()
        -- Rebuild name→type lookup from all saved nodes
        wipe(nameTypeMap)
        for _, nodes in pairs(GatherMapDB.nodes) do
            for _, node in ipairs(nodes) do
                if node.name and node.type and not nameTypeMap[node.name] then
                    nameTypeMap[node.name] = node.type
                end
            end
        end

        for _, r in ipairs(rows) do r:Hide() end
        wipe(rows)

        local y = 0

        if sessionMode then
            charDropdown:Hide()

            local charKey = UnitName("player") .. "-" .. GetRealmName()
            local sessCharStats = sessionStats[charKey]

            sessionChar:SetText(charKey)
            sessionTime:SetText("Started: " .. sessionStartTime)

            if not sessCharStats or not next(sessCharStats) then
                local lbl = scrollChild:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                lbl:SetPoint("TOPLEFT", COL_NODE, -y)
                lbl:SetText("|cff888888No stats recorded this session yet.|r")
                table.insert(rows, lbl)
                scrollChild:SetHeight(y + 20)
                return
            end

            y = RenderBlock(sessCharStats, y, true)
        else
            charDropdown:Show()

            local stats = GatherMapDB.stats
            if not stats or not next(stats) then
                local lbl = scrollChild:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                lbl:SetPoint("TOPLEFT", 4, 0)
                lbl:SetText("|cff888888No stats recorded yet.|r")
                table.insert(rows, lbl)
                scrollChild:SetHeight(20)
                return
            end

            local chars = {}
            if selectedChar == "ALL" then
                for charKey in pairs(stats) do table.insert(chars, charKey) end
                table.sort(chars)
            elseif selectedChar and stats[selectedChar] then
                chars = { selectedChar }
            end

            for _, charKey in ipairs(chars) do
                local hdr = scrollChild:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
                hdr:SetPoint("TOPLEFT", COL_NODE, -y)
                hdr:SetText("|cffffff00" .. charKey .. "|r")
                table.insert(rows, hdr)
                y = y + 22
                y = RenderBlock(stats[charKey], y)
            end
        end

        scrollChild:SetHeight(math.max(y, 20))
        UpdateHScroll()
    end

    local clearStatsBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    clearStatsBtn:SetSize(100, 20)
    clearStatsBtn:SetPoint("BOTTOMLEFT", 12, 12)
    clearStatsBtn:SetText("Clear Stats")
    clearStatsBtn:GetFontString():SetTextColor(0.6, 0.6, 0.6)
    clearStatsBtn:SetScript("OnClick", function()
        StaticPopup_Show("GATHERMAP_CONFIRM_CLEAR_STATS")
    end)

    local sessionBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    sessionBtn:SetSize(110, 22)
    sessionBtn:SetPoint("BOTTOMRIGHT", -12, 12)
    sessionBtn:SetText("Session Stats")
    sessionBtn:SetScript("OnClick", function()
        sessionMode = not sessionMode
        sessionBtn:SetText(sessionMode and "All Stats" or "Session Stats")
        viewLabel:SetText(sessionMode and "Session" or "All")
        scrollFrame:SetHorizontalScroll(0)
        hScrollBar:SetValue(0)
        if sessionMode then
            allStatsLabel:Hide()
            sessionTitle:Show()
            sessionChar:Show()
            sessionTime:Show()
            filterTypeDropdown:Hide()
            filterSubArrow:Hide()
            filterNameDropdown:Hide()
        else
            allStatsLabel:Show()
            sessionTitle:Hide()
            sessionChar:Hide()
            sessionTime:Hide()
            filterTypeDropdown:Show()
            if filterType then
                filterSubArrow:Show()
                filterNameDropdown:Show()
            end
            UIDropDownMenu_SetWidth(charDropdown, panel:GetWidth() - 64)
        end
        ApplyScrollFramePosition()
        Populate()
    end)

    local function InitDropdown(self, level)
        local info = UIDropDownMenu_CreateInfo()
        local stats = GatherMapDB.stats or {}

        info.text  = "All Characters"
        info.value = "ALL"
        info.checked = (selectedChar == "ALL")
        info.func  = function()
            selectedChar = "ALL"
            UIDropDownMenu_SetText(charDropdown, "All Characters")
            Populate()
        end
        UIDropDownMenu_AddButton(info, level)

        local chars = {}
        for charKey in pairs(stats) do table.insert(chars, charKey) end
        table.sort(chars)

        for _, charKey in ipairs(chars) do
            info = UIDropDownMenu_CreateInfo()
            info.text    = charKey
            info.value   = charKey
            info.checked = (selectedChar == charKey)
            info.func    = function()
                selectedChar = charKey
                UIDropDownMenu_SetText(charDropdown, charKey)
                Populate()
            end
            UIDropDownMenu_AddButton(info, level)
        end
    end

    UIDropDownMenu_Initialize(charDropdown, InitDropdown)

    panel:SetScript("OnShow", function()
        local w = panel:GetWidth() - 64
        if sessionMode then
            sessionTitle:Show()
            sessionChar:Show()
            sessionTime:Show()
            filterTypeDropdown:Hide()
            filterSubArrow:Hide()
            filterNameDropdown:Hide()
        else
            sessionTitle:Hide()
            sessionChar:Hide()
            sessionTime:Hide()
            UIDropDownMenu_SetWidth(filterTypeDropdown, w)
            UIDropDownMenu_SetWidth(filterNameDropdown, w - 20)
            filterTypeDropdown:Show()
            if filterType then
                filterSubArrow:Show()
                filterNameDropdown:Show()
            end
            UIDropDownMenu_SetWidth(charDropdown, w)
        end
        ApplyScrollFramePosition()
        local currentChar = UnitName("player") .. "-" .. GetRealmName()
        local stats = GatherMapDB.stats or {}
        if selectedChar == nil then
            selectedChar = stats[currentChar] and currentChar or "ALL"
        end
        UIDropDownMenu_SetText(charDropdown,
            selectedChar == "ALL" and "All Characters" or selectedChar)
        UIDropDownMenu_Initialize(charDropdown, InitDropdown)
        Populate()
    end)
    panel:SetResizable(true)
    panel:SetResizeBounds(240, 250, 700, 900)

    local resizeHandle = CreateFrame("Button", nil, panel)
    resizeHandle:SetSize(16, 16)
    resizeHandle:SetPoint("BOTTOMRIGHT", -2, 2)
    resizeHandle:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    resizeHandle:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    resizeHandle:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
    resizeHandle:SetScript("OnMouseDown", function(self, button)
        if button == "LeftButton" then panel:StartSizing("BOTTOMRIGHT") end
    end)
    resizeHandle:SetScript("OnMouseUp", function()
        panel:StopMovingOrSizing()
        local w = panel:GetWidth() - 64
        if not sessionMode then
            UIDropDownMenu_SetWidth(filterTypeDropdown, w)
            UIDropDownMenu_SetWidth(filterNameDropdown, w - 20)
            UIDropDownMenu_SetWidth(charDropdown, w)
        end
        Populate()
    end)

    panel.Refresh = Populate

    table.insert(UISpecialFrames, "GatherMap_StatsPanel")
    return panel
end

-- ============================================================
-- Confirmation Dialog
-- ============================================================
local _confirmClearNodes = false
local _confirmClearStats = false  -- shared flags; set by EditBoxOnTextChanged, checked by OnAccept

StaticPopupDialogs["GATHERMAP_CONFIRM_CLEAR"] = {
    text = "This will delete ALL nodes for ALL characters.\nType |cffff4444delete|r to confirm.",
    button1 = "Confirm",
    button2 = "Cancel",
    hasEditBox = true,
    maxLetters = 6,
    OnShow = function(self)
        _confirmClearNodes = false
        self.button1:Disable()
        self.editBox:SetFocus()
    end,
    EditBoxOnTextChanged = function(self)
        _confirmClearNodes = self:GetText():upper() == "DELETE"
        if _confirmClearNodes then
            self:GetParent().button1:Enable()
        else
            self:GetParent().button1:Disable()
        end
    end,
    EditBoxOnEnterPressed = function(self)
        if _confirmClearNodes then
            self:GetParent().button1:Click()
        end
    end,
    OnAccept = function()
        if not _confirmClearNodes then return end
        _confirmClearNodes = false
        GatherMapDB.nodes = {}
        GatherMapCharDB.hiddenNodes = {}
        RefreshPins()
        GatherMap_OptionsPanel:Hide()
        print("|cff00ff00GatherMap|r all nodes cleared.")
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

StaticPopupDialogs["GATHERMAP_CONFIRM_CLEAR_STATS"] = {
    text = "This will delete ALL stats for ALL characters.\nType |cffff4444delete|r to confirm.",
    button1 = "Confirm",
    button2 = "Cancel",
    hasEditBox = true,
    maxLetters = 6,
    OnShow = function(self)
        _confirmClearStats = false
        self.button1:Disable()
        self.editBox:SetFocus()
    end,
    EditBoxOnTextChanged = function(self)
        _confirmClearStats = self:GetText():upper() == "DELETE"
        if _confirmClearStats then
            self:GetParent().button1:Enable()
        else
            self:GetParent().button1:Disable()
        end
    end,
    EditBoxOnEnterPressed = function(self)
        if _confirmClearStats then
            self:GetParent().button1:Click()
        end
    end,
    OnAccept = function()
        if not _confirmClearStats then return end
        _confirmClearStats = false
        GatherMapDB.stats = {}
        GatherMap_StatsPanel:Hide()
        print("|cff00ff00GatherMap|r all stats cleared.")
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

-- ============================================================
-- Options Panel
-- ============================================================
local function CreateOptionsPanel(statsPanel)
    local panel = CreateFrame("Frame", "GatherMap_OptionsPanel", UIParent, "BackdropTemplate")
    panel:SetPoint("CENTER")
    panel:SetFrameStrata("DIALOG")
    panel:SetMovable(true)
    panel:EnableMouse(true)
    panel:SetBackdrop({
        bgFile   = "Interface\\Buttons\\WHITE8x8",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 32,
        insets = { left = 11, right = 12, top = 12, bottom = 11 },
    })
    panel:SetBackdropColor(0.08, 0.08, 0.08, 1)
    panel:SetScript("OnShow", function(self) self:RaiseFrameLevel() end)
    panel:Hide()

    -- Title bar — drag handle and home for title text + close button
    local titleBar = CreateFrame("Frame", nil, panel)
    titleBar:SetHeight(28)
    titleBar:SetPoint("TOPLEFT", 8, -8)
    titleBar:SetPoint("TOPRIGHT", -8, -8)
    local titleBarBg = titleBar:CreateTexture(nil, "BACKGROUND")
    titleBarBg:SetAllPoints()
    titleBarBg:SetColorTexture(0, 0, 0, 0.4)
    titleBar:EnableMouse(true)
    titleBar:RegisterForDrag("LeftButton")
    titleBar:SetScript("OnDragStart", function() panel:StartMoving() end)
    titleBar:SetScript("OnDragStop", function() panel:StopMovingOrSizing() end)

    local closeBtn = CreateFrame("Button", nil, titleBar, "UIPanelCloseButton")
    closeBtn:SetPoint("RIGHT", titleBar, "RIGHT", 4, 0)
    closeBtn:SetScript("OnClick", function() panel:Hide() end)

    local optHelpBtn = CreateHelpButton(titleBar, panel,
        "GatherMap Options\n\n" ..
        "World Map Icon Size — sets the size of node icons on the world map.\n\n" ..
        "Minimap Icon Size — sets the size of node icons on the minimap. Icons appear as colored rings, with each node name assigned a distinct color within its type's color family.\n\n" ..
        "Clear All Nodes — permanently removes all saved node locations. You will be prompted to type 'delete' to confirm.\n\n" ..
        "View Stats — opens the statistics window.\n\n" ..
        "Show Zone Summary — toggles the GatherMap Zone Summary panel, which shows a count of each node type and sub-type recorded in the current zone. The panel can be moved by dragging it. Hovering over a node type or name highlights its pins on the world map.\n\n" ..
        "Show All Ore/Herbs/Lumber — toggles an entire node type on or off.\n\n" ..
        "Node Types To Display — show or hide individual node names.")
    optHelpBtn:SetPoint("RIGHT", closeBtn, "LEFT", -6, 0)

    local title = titleBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge")
    title:SetPoint("CENTER", titleBar, "CENTER", -16, 0)
    title:SetText("GatherMap Options")

    local y = -44

    -- World map icon size slider
    local sliderLabel = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    sliderLabel:SetPoint("TOPLEFT", 20, y)
    sliderLabel:SetText("World Map Icon Size")
    y = y - 26

    local slider = CreateFrame("Slider", "GatherMapIconSizeSlider", panel, "OptionsSliderTemplate")
    slider:SetPoint("TOPLEFT", 20, y)
    slider:SetWidth(200)
    slider:SetMinMaxValues(10, 50)
    slider:SetValueStep(1)
    slider:SetValue(GatherMapCharDB.iconSize or 17)
    slider:SetObeyStepOnDrag(true)
    GatherMapIconSizeSliderLow:SetText("10")
    GatherMapIconSizeSliderHigh:SetText("50")
    GatherMapIconSizeSliderText:SetText("Size: " .. (GatherMapCharDB.iconSize or 17))
    slider:SetScript("OnValueChanged", function(self, val)
        val = math.floor(val)
        GatherMapCharDB.iconSize = val
        GatherMapIconSizeSliderText:SetText("Size: " .. val)
        RefreshPins()
    end)
    y = y - 42

    -- Minimap icon size slider
    local minimapSliderLabel = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    minimapSliderLabel:SetPoint("TOPLEFT", 20, y)
    minimapSliderLabel:SetText("Minimap Icon Size")
    y = y - 26

    local minimapSlider = CreateFrame("Slider", "GatherMapMinimapIconSizeSlider", panel, "OptionsSliderTemplate")
    minimapSlider:SetPoint("TOPLEFT", 20, y)
    minimapSlider:SetWidth(200)
    minimapSlider:SetMinMaxValues(6, 24)
    minimapSlider:SetValueStep(1)
    minimapSlider:SetValue(GatherMapCharDB.minimapIconSize or 12)
    minimapSlider:SetObeyStepOnDrag(true)
    GatherMapMinimapIconSizeSliderLow:SetText("6")
    GatherMapMinimapIconSizeSliderHigh:SetText("24")
    GatherMapMinimapIconSizeSliderText:SetText("Size: " .. (GatherMapCharDB.minimapIconSize or 12))
    minimapSlider:SetScript("OnValueChanged", function(self, val)
        val = math.floor(val)
        GatherMapCharDB.minimapIconSize = val
        GatherMapMinimapIconSizeSliderText:SetText("Size: " .. val)
        RefreshMinimapPins()
    end)
    y = y - 50

    -- Clear button
    local clearBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    clearBtn:SetSize(120, 20)
    clearBtn:SetPoint("TOPLEFT", 20, y)
    clearBtn:SetText("Clear All Nodes")
    clearBtn:GetFontString():SetTextColor(0.6, 0.6, 0.6)
    clearBtn:SetScript("OnClick", function()
        StaticPopup_Show("GATHERMAP_CONFIRM_CLEAR")
    end)
    y = y - 28

    local statsBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    statsBtn:SetSize(120, 22)
    statsBtn:SetPoint("TOPLEFT", 20, y)
    statsBtn:SetText("View Stats")
    statsBtn:SetScript("OnClick", function()
        if statsPanel:IsShown() then
            statsPanel:Hide()
        else
            statsPanel:ClearAllPoints()
            statsPanel:SetPoint("TOPLEFT", panel, "TOPRIGHT", 10, 0)
            statsPanel:Show()
        end
    end)
    y = y - 16

    -- Master type toggles
    local function AddStaticCheckbox(label, getVal, setVal)
        local cb = CreateFrame("CheckButton", nil, panel, "UICheckButtonTemplate")
        cb:SetPoint("TOPLEFT", 20, y)
        cb:SetChecked(getVal())
        cb.text:SetText(label)
        cb:SetScript("OnClick", function(self)
            setVal(self:GetChecked())
            RefreshPins()
            RefreshMinimapPins()
        end)
        y = y - 28
        return cb
    end

    AddStaticCheckbox("Show Zone Summary", function()
        return GatherMapCharDB.showZoneSummary ~= false
    end, function(val)
        GatherMapCharDB.showZoneSummary = val
    end)

    AddStaticCheckbox("Show All Ore", function()
        return GatherMapCharDB.showOre ~= false
    end, function(val)
        GatherMapCharDB.showOre = val
    end)

    AddStaticCheckbox("Show All Herbs", function()
        return GatherMapCharDB.showHerb ~= false
    end, function(val)
        GatherMapCharDB.showHerb = val
    end)

    AddStaticCheckbox("Show All Lumber", function()
        return GatherMapCharDB.showLumber ~= false
    end, function(val)
        GatherMapCharDB.showLumber = val
    end)

    AddStaticCheckbox("Show All Fish", function()
        return GatherMapCharDB.showFish ~= false
    end, function(val)
        GatherMapCharDB.showFish = val
    end)

    -- Separator
    local sep = panel:CreateTexture(nil, "ARTWORK")
    sep:SetColorTexture(0.4, 0.4, 0.4, 0.6)
    sep:SetHeight(1)
    sep:SetPoint("TOPLEFT", 16, y)
    sep:SetPoint("TOPRIGHT", -16, y)
    y = y - 14

    -- Node Types header
    local nodeHeader = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    nodeHeader:SetPoint("TOPLEFT", 20, y)
    nodeHeader:SetText("Node Types To Display")
    y = y - 26

    -- Fixed scroll frame for node list
    local SCROLL_H = 160
    local scrollFrame = CreateFrame("ScrollFrame", nil, panel, "UIPanelScrollFrameTemplate")
    scrollFrame:SetPoint("TOPLEFT", 12, y)
    scrollFrame:SetSize(220, SCROLL_H)

    local scrollChild = CreateFrame("Frame", nil, scrollFrame)
    scrollChild:SetWidth(scrollFrame:GetWidth())
    scrollChild:SetHeight(1)
    scrollFrame:SetScrollChild(scrollChild)

    panel:SetWidth(260)
    panel:SetHeight(-(y) + SCROLL_H + 20)

    -- Collapse state — starts expanded
    local collapsed = { Ore = false, Herb = false, Lumber = false, Fish = false }

    local groups = {
        { type = "Ore",    color = "|cffaaaaff" },
        { type = "Herb",   color = "|cff88ff88" },
        { type = "Lumber", color = "|cffdd9944" },
        { type = "Fish",   color = "|cff44dddd" },
    }

    local dynamicFrames = {}
    local RebuildNodeList  -- forward declare so header buttons can call it

    RebuildNodeList = function()
        for _, f in ipairs(dynamicFrames) do f:Hide() end
        wipe(dynamicFrames)

        GatherMapCharDB.hiddenNodes = GatherMapCharDB.hiddenNodes or {}

        -- Collect unique node names per group
        local names = { Ore = {}, Herb = {}, Lumber = {}, Fish = {} }
        local seen = {}
        for _, zoneNodes in pairs(GatherMapDB.nodes) do
            for _, node in ipairs(zoneNodes) do
                if node.name and node.type and not seen[node.name] then
                    seen[node.name] = true
                    if names[node.type] then
                        table.insert(names[node.type], node.name)
                    end
                end
            end
        end
        for _, g in ipairs(groups) do table.sort(names[g.type]) end

        local dy = 0
        local hasAny = false

        for _, group in ipairs(groups) do
            local groupNames = names[group.type]
            if #groupNames > 0 then
                hasAny = true

                -- Clickable header
                local headerBtn = CreateFrame("Button", nil, scrollChild)
                headerBtn:SetHeight(22)
                headerBtn:SetPoint("TOPLEFT", 2, -dy)
                headerBtn:SetPoint("TOPRIGHT", -4, -dy)

                local arrow = collapsed[group.type] and ">" or "v"
                local headerLabel = headerBtn:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                headerLabel:SetPoint("LEFT", 4, 0)
                headerLabel:SetText(group.color .. arrow .. " " .. group.type .. " (" .. #groupNames .. ")|r")

                headerBtn:SetScript("OnClick", function()
                    collapsed[group.type] = not collapsed[group.type]
                    RebuildNodeList()
                end)
                table.insert(dynamicFrames, headerBtn)
                dy = dy + 24

                -- Checkboxes (if not collapsed)
                if not collapsed[group.type] then
                    for _, name in ipairs(groupNames) do
                        local cb = CreateFrame("CheckButton", nil, scrollChild, "UICheckButtonTemplate")
                        cb:SetPoint("TOPLEFT", 10, -dy)
                        cb:SetChecked(not GatherMapCharDB.hiddenNodes[name])
                        cb.text:SetText(name)
                        cb:SetScript("OnClick", function(self)
                            if self:GetChecked() then
                                GatherMapCharDB.hiddenNodes[name] = nil
                            else
                                GatherMapCharDB.hiddenNodes[name] = true
                            end
                            RefreshPins()
                            RefreshMinimapPins()
                        end)
                        table.insert(dynamicFrames, cb)
                        dy = dy + 26
                    end
                    dy = dy + 4
                end
            end
        end

        if not hasAny then
            local lbl = scrollChild:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            lbl:SetPoint("TOPLEFT", 4, -dy)
            lbl:SetText("|cff888888No nodes discovered yet|r")
            table.insert(dynamicFrames, lbl)
            dy = dy + 20
        end

        scrollChild:SetHeight(math.max(dy, 10))
    end

    panel:SetScript("OnShow", RebuildNodeList)
    table.insert(UISpecialFrames, "GatherMap_OptionsPanel")

    return panel
end

-- ============================================================
-- Node Detection
-- ============================================================

-- Primary: identify node type from the game object's own display name,
-- read from UnitName("target") at cast time. Mining nodes consistently
-- use "Vein", "Deposit", "Seam", or "Lode"; lumber nodes use "Timber",
-- "Log", etc. Herb nodes are just named after the plant with no suffix.
local function GetNodeTypeFromNodeName(nodeName)
    if not nodeName then return nil end
    local lower = nodeName:lower()
    for _, kw in ipairs(ORE_NODE_KEYWORDS) do
        if lower:find(kw) then return "Ore" end
    end
    for _, kw in ipairs(LUMBER_NODE_KEYWORDS) do
        if lower:find(kw) then return "Lumber" end
    end
    for _, kw in ipairs(FISH_NODE_KEYWORDS) do
        if lower:find(kw) then return "Fish" end
    end
    return "Herb"
end

-- Fallback: identify node type from a looted item's subclass / name.
-- Used only when no cast was detected (instant gathers, unknown target).
local function GetNodeTypeFromItem(itemName, subclass)
    if subclass then
        local lowerSub = subclass:lower()
        for _, keyword in ipairs(ORE_SUBCLASSES) do
            if lowerSub:find(keyword) then return "Ore" end
        end
        for _, keyword in ipairs(HERB_SUBCLASSES) do
            if lowerSub:find(keyword) then return "Herb" end
        end
        for _, keyword in ipairs(LUMBER_SUBCLASSES) do
            if lowerSub:find(keyword) then return "Lumber" end
        end
        for _, keyword in ipairs(FISH_SUBCLASSES) do
            if lowerSub:find(keyword) then return "Fish" end
        end
    end
    -- Subclass too generic or "Junk" — fall back to item name
    if itemName and subclass then
        local lowerName = itemName:lower()
        local lowerSub  = subclass:lower()
        -- Lumber name check runs for any unrecognized subclass (e.g. "Other")
        for _, keyword in ipairs(LUMBER_SUBCLASSES) do
            if lowerName:find(keyword) then return "Lumber" end
        end
        -- Herb and ore name checks are gated to "junk" or "other" only
        if lowerSub == "junk" or lowerSub == "other" then
            for _, keyword in ipairs(HERB_NAMES) do
                if lowerName:find(keyword) then return "Herb" end
            end
            for _, keyword in ipairs(ORE_NAMES) do
                if lowerName:find(keyword) then return "Ore" end
            end
        end
        -- Fish name check runs for any unrecognized subclass (covers "Food & Drink", etc.)
        for _, keyword in ipairs(FISH_NAMES) do
            if lowerName:find(keyword) then return "Fish" end
        end
    end
    return nil
end

-- Dedup radius in world yards, per node type. Matches GatherMate2 defaults.
-- Lumber uses a wider radius because trees are large objects.
local DEDUP_YARDS = {
    Ore    = 15,
    Herb   = 15,
    Fish   = 15,
    Lumber = 20,
}

-- Increments visit/item counts for a zone entry, migrating old numeric format if needed.
local function BumpZone(zones, zoneName, count)
    local zd = zones[zoneName]
    if type(zd) ~= "table" then
        zd = { visits = type(zd) == "number" and zd or 0, items = 0 }
    end
    zd.visits = zd.visits + 1
    zd.items  = zd.items  + count
    zones[zoneName] = zd
end

local function SaveNode(mapID, x, y, nodeType, nodeName, nodeIcon, itemCount, itemIDs)
    local name    = nodeName or (nodeType .. " Node")
    local charKey = UnitName("player") .. "-" .. GetRealmName()
    local mapInfo = C_Map.GetMapInfo(mapID)
    local zoneName = mapInfo and mapInfo.name or "Unknown"

    GatherMapDB.nodes[mapID] = GatherMapDB.nodes[mapID] or {}

    -- Convert dedup radius from yards to map-fraction units using zone physical size.
    local zoneW, zoneH = HBD:GetZoneSize(mapID)
    local radius = DEDUP_YARDS[nodeType] or 15
    local threshSq
    if zoneW and zoneW > 0 and zoneH and zoneH > 0 then
        local fx = radius / zoneW
        local fy = radius / zoneH
        threshSq = fx * fx + fy * fy  -- ellipse threshold matching GatherMate2 style
    else
        -- Fallback if zone size is unknown: use a small fixed fraction
        threshSq = 0.002 * 0.002 * 2
    end

    -- Dedup pass 1: exact name match within threshold
    local existingNode = nil
    for _, node in ipairs(GatherMapDB.nodes[mapID]) do
        if node.name == name then
            local dx = node.x - x
            local dy = node.y - y
            if (dx * dx + dy * dy) < threshSq then
                existingNode = node
                break
            end
        end
    end

    -- Dedup pass 2: same type within threshold (catches generic→specific upgrades,
    -- e.g. "Herb Node" from a junk-only gather later identified as "Starlight Rose")
    if not existingNode then
        local genericName = nodeType .. " Node"
        for _, node in ipairs(GatherMapDB.nodes[mapID]) do
            if node.type == nodeType then
                local dx = node.x - x
                local dy = node.y - y
                if (dx * dx + dy * dy) < threshSq then
                    existingNode = node
                    -- Upgrade from generic name to specific if we now have one
                    if name ~= genericName and existingNode.name == genericName then
                        existingNode.name = name
                    end
                    break
                end
            end
        end
    end

    local nodeID
    if existingNode then
        -- Reuse existing pin, update icon if we now have one
        nodeID = existingNode.id
        if nodeIcon and not existingNode.icon then
            existingNode.icon = nodeIcon
        end
    else
        -- New node location — assign a unique ID and add to the list
        nodeID = GatherMapDB.nextNodeID
        GatherMapDB.nextNodeID = nodeID + 1
        table.insert(GatherMapDB.nodes[mapID], {
            id   = nodeID,
            x    = x,
            y    = y,
            type = nodeType,
            name = name,
            icon = nodeIcon,
        })
    end

    -- Per-node stats (per character)
    if nodeID then
        GatherMapDB.nodeStats[nodeID] = GatherMapDB.nodeStats[nodeID] or {}
        local ns = GatherMapDB.nodeStats[nodeID][charKey]
        if not ns then
            ns = { visits = 0, items = 0 }
            GatherMapDB.nodeStats[nodeID][charKey] = ns
        end
        ns.visits = ns.visits + 1
        ns.items  = ns.items + (itemCount or 1)
    end

    -- Aggregate stats (unchanged — feeds the stats window)
    GatherMapDB.stats[charKey] = GatherMapDB.stats[charKey] or {}
    local entry = GatherMapDB.stats[charKey][name]
    if type(entry) ~= "table" then
        entry = { visits = 0, items = 0, zones = {} }
        GatherMapDB.stats[charKey][name] = entry
    end
    entry.visits = (entry.visits or entry.total or 0) + 1
    entry.items  = (entry.items or entry.total or 0) + (itemCount or 1)
    entry.total  = nil
    BumpZone(entry.zones, zoneName, itemCount or 1)

    -- Session stats (resets each login, same structure as GatherMapDB.stats)
    sessionStats[charKey] = sessionStats[charKey] or {}
    local sessEntry = sessionStats[charKey][name]
    if type(sessEntry) ~= "table" then
        sessEntry = { visits = 0, items = 0, zones = {}, itemIDs = {} }
        sessionStats[charKey][name] = sessEntry
    end
    sessEntry.visits = sessEntry.visits + 1
    sessEntry.items  = sessEntry.items  + (itemCount or 1)
    BumpZone(sessEntry.zones, zoneName, itemCount or 1)
    if itemIDs then
        for id in pairs(itemIDs) do sessEntry.itemIDs[id] = true end
    end

    if WorldMapFrame:IsShown() then
        RefreshPins()
    end
    RefreshMinimapPins()
    if GatherMap_StatsPanel and GatherMap_StatsPanel:IsShown() then
        GatherMap_StatsPanel:Refresh()
    end
end

-- Set when the player starts casting at a 0-health object (a gathering node).
-- Persists through monster fights so monster-node loot is recorded at the right spot.
local pendingGather = nil

-- Last known position of a fish pool, captured via mouseover before the cast.
-- Cleared once consumed by OnSpellCastStart.
local pendingPoolPos = nil

-- Pool name captured at UNIT_SPELLCAST_SENT time (tooltip is still showing the pool
-- the player just clicked). Consumed by OnSpellCastStart. GatherMate2 technique.
local pendingPoolName = nil

-- Returns the player's current map position using UnitPosition + HBD, matching the
-- same underlying API that GatherMate2 uses for all node types.
local function GetPlayerMapPos(mapID)
    local py, px, _, instanceID = UnitPosition("player")
    if not px then return nil end
    return HBD:GetZoneCoordinatesFromWorldInstance(px, py, instanceID, mapID)
end

-- Returns the estimated map position of a floating node (fishing pool, bobber) by
-- projecting 15 yards forward from the player's current position in the direction they
-- are facing. This matches the technique used by GatherMate2 for floating nodes.
local function GetFloatingNodeMapPos(mapID)
    local py, px, _, instanceID = UnitPosition("player")
    if not px then return nil end
    local zoneW, zoneH = HBD:GetZoneSize(mapID)
    if not zoneW or zoneW == 0 then return nil end
    local facing = GetPlayerFacing()
    if not facing then return nil end
    -- GatherMate2 adds pi because it works in map coords (y increases southward).
    -- Here we work in world coords (y increases northward), so facing already
    -- points forward — no adjustment needed.
    local rad = facing
    local wx = px + math.sin(rad) * 15
    local wy = py + math.cos(rad) * 15
    return HBD:GetZoneCoordinatesFromWorldInstance(wx, wy, instanceID, mapID)
end

local function OnUpdateMouseover()
    -- Fishing pools and bobbers are game objects, not units; UnitPosition("mouseover")
    -- returns nil for them. Identify by name keywords and project from player position.
    local name = UnitName("mouseover")
    if GatherMapDB.debug then
        print(string.format("|cff00ff00GatherMap debug|r mouseover: name=%s creatureType=%s",
            tostring(name), tostring(UnitCreatureType("mouseover"))))
    end
    if not name then return end
    local lower = name:lower()

    local mapID = C_Map.GetBestMapForUnit("player")
    if not mapID then return end

    -- Case 1: hovering over a fishing pool before casting — save for OnSpellCastStart.
    -- UnitCreatureType returns a string (Beast, Humanoid, etc.) for any NPC/monster
    -- and nil for game objects like fishing pools, making it a reliable filter.
    if not lower:find("bobber", 1, true) and not UnitCreatureType("mouseover") then
        local mapX, mapY = GetFloatingNodeMapPos(mapID)
        if mapX then
            -- Read the pool name from the GameTooltip at hover time (GatherMate2 technique).
            -- UnitName("mouseover") can return nil for game objects, but the tooltip is
            -- always showing the pool name while the player hovers it.
            local tooltipName = name
            local tooltipLine = _G["GameTooltipTextLeft1"]
            if tooltipLine then
                local tooltipText = tooltipLine:GetText()
                if tooltipText and tooltipText ~= "" then
                    tooltipName = tooltipText
                end
            end
            pendingPoolPos = { mapID = mapID, x = mapX, y = mapY, name = tooltipName, time = GetTime() }
            if GatherMapDB.debug then
                print(string.format("|cff00ff00GatherMap debug|r pool candidate: %s @ %.4f, %.4f", tooltipName, mapX, mapY))
            end
        end
    end

    -- Case 2: hovering over the bobber before right-clicking to loot — update the
    -- pending gather position. The bobber is a unit (summoned NPC), so try
    -- UnitPosition("mouseover") first for accuracy; fall back to projection.
    if lower:find("bobber", 1, true) and pendingGather and pendingGather.nodeType == "Fish" then
        local by, bx, _, bInstanceID = UnitPosition("mouseover")
        local mapX, mapY
        if bx and by and bInstanceID then
            mapX, mapY = HBD:GetZoneCoordinatesFromWorldInstance(bx, by, bInstanceID, mapID)
            if GatherMapDB.debug then
                print(string.format("|cff00ff00GatherMap debug|r bobber position (unit): %.4f, %.4f", mapX, mapY))
            end
        else
            mapX, mapY = GetFloatingNodeMapPos(mapID)
            if GatherMapDB.debug then
                if mapX then
                    print(string.format("|cff00ff00GatherMap debug|r bobber position (projected): %.4f, %.4f", mapX, mapY))
                else
                    print("|cff00ff00GatherMap debug|r bobber mouseover: position failed, keeping existing")
                end
            end
        end
        if mapX then
            pendingGather.x = mapX
            pendingGather.y = mapY
        end
    end
end

-- Fires when the cursor changes icon (e.g. to an interact/gear icon over a game object).
-- UPDATE_MOUSEOVER_UNIT does not fire for game objects in Midnight, but CURSOR_CHANGED
-- does. We read the tooltip here to capture the pool name and position.
local function OnCursorChanged()
    local tooltipLine = _G["GameTooltipTextLeft1"]
    local tooltipText = tooltipLine and tooltipLine:GetText()
    if not tooltipText or tooltipText == "" then return end

    local mapID = C_Map.GetBestMapForUnit("player")
    if not mapID then return end

    local mapX, mapY = GetFloatingNodeMapPos(mapID)
    if not mapX then return end

    pendingPoolPos = { mapID = mapID, x = mapX, y = mapY, name = tooltipText, time = GetTime() }
    if GatherMapDB.debug then
        print(string.format("|cff00ff00GatherMap debug|r cursor changed: candidate = %s @ %.4f, %.4f", tooltipText, mapX, mapY))
    end
end

-- Fires the instant the player sends a cast (before the channel begins).
-- At this moment the tooltip is still showing the pool the player just clicked,
-- so we read the name here. UNIT_SPELLCAST_CHANNEL_START fires later, by which
-- point the player may have moved the mouse away. (GatherMate2 technique.)
local function OnSpellCastSent(unit, spellName, _, target)
    if unit ~= "player" then return end
    if not spellName or not spellName:lower():find("fishing") then return end
    -- target arg carries the node name in newer WoW builds (try it first)
    if target and target ~= "" then
        pendingPoolName = target
        if GatherMapDB.debug then
            print("|cff00ff00GatherMap debug|r SpellCastSent: pool name from target = " .. target)
        end
        return
    end
    -- Fall back to tooltip first line (GatherMate2's primary method).
    -- Reject if the tooltip is just showing the spell name itself (action bar hover).
    local tooltipLine = _G["GameTooltipTextLeft1"]
    local tooltipText = tooltipLine and tooltipLine:GetText()
    if tooltipText and tooltipText ~= "" and tooltipText:lower() ~= spellName:lower() then
        pendingPoolName = tooltipText
        if GatherMapDB.debug then
            print("|cff00ff00GatherMap debug|r SpellCastSent: pool name from tooltip = " .. tooltipText)
        end
    elseif GatherMapDB.debug then
        print("|cff00ff00GatherMap debug|r SpellCastSent: tooltip text = " .. tostring(tooltipText) .. " (rejected)")
    end
end

local function OnSpellCastStart(unit, _, spellID)
    if unit ~= "player" then return end

    local mapID = C_Map.GetBestMapForUnit("player")
    if not mapID then return end
    local posX, posY = GetPlayerMapPos(mapID)
    if not posX then return end

    local nodeName, nodeType

    -- Primary: player is casting at a 0-HP game object (ore, herb, lumber, or fish school).
    if UnitExists("target") and UnitMaxHealth and UnitMaxHealth("target") == 0 then
        nodeName = UnitName("target")
        nodeType = GetNodeTypeFromNodeName(nodeName)
    end

    -- Fishing fallback: detect via spell name when the pool isn't explicitly targeted,
    -- or when the pool's name doesn't match any fish keywords (falls through to "Herb").
    local spellName = spellID and (
        (C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(spellID)) or
        (GetSpellInfo and GetSpellInfo(spellID))
    )
    if not nodeType or nodeType == "Herb" then
        if spellName and spellName:lower():find("fishing") then
            -- Priority 1: name captured at UNIT_SPELLCAST_SENT time (most reliable —
            -- tooltip still shows the pool the player just clicked).
            if pendingPoolName then
                nodeName = pendingPoolName
                nodeType = "Fish"
                pendingPoolName = nil
            end
            -- Priority 2: tooltip is still visible at channel-start time.
            -- Reject if it's just showing the spell name (action bar hover).
            if not nodeType and GameTooltip:IsVisible() then
                local tooltipLine = _G["GameTooltipTextLeft1"]
                local tooltipText = tooltipLine and tooltipLine:GetText()
                if tooltipText and tooltipText ~= "" and tooltipText:lower() ~= (spellName or ""):lower() then
                    nodeName = tooltipText
                    nodeType = "Fish"
                end
            end
            -- Priority 3: a pool was hovered recently (within 60 s) before the cast.
            if not nodeType and pendingPoolPos and (GetTime() - pendingPoolPos.time) < 60 then
                nodeType = "Fish"
                nodeName = nodeName or pendingPoolPos.name
            end
            -- No pool evidence — fishing in open water, nothing to record.
            if not nodeType then
                pendingPoolName = nil
                if GatherMapDB.debug then
                    print("|cff00ff00GatherMap debug|r fishing cast with no pool detected, skipping")
                end
                return
            end
        elseif not nodeType then
            return  -- non-gathering spell with no recognized target
        end
    end

    if GatherMapDB.debug then
        local targetName = UnitExists("target") and UnitName("target") or "(no target)"
        local targetHP   = UnitExists("target") and UnitMaxHealth and UnitMaxHealth("target") or "N/A"
        print(string.format("|cff00ff00GatherMap debug|r SpellCastStart: spell=%s(%s) target=%s hp=%s → type=%s name=%s",
            tostring(spellName), tostring(spellID), targetName, tostring(targetHP),
            tostring(nodeType), tostring(nodeName)))
    end

    -- Resolve node position. For ore/herb/lumber the player stands on the node so
    -- player position is used directly. For fishing pools, prefer (in order):
    --   1. Pool position captured from hovering before cast (most accurate)
    --   2. 15-yard forward projection from player + facing (GatherMate2 method)
    --   3. Player position fallback
    local useX, useY = posX, posY
    local useMapID = mapID
    if nodeType == "Fish" then
        if pendingPoolPos then
            useMapID = pendingPoolPos.mapID
            useX, useY = pendingPoolPos.x, pendingPoolPos.y
            if not nodeName then nodeName = pendingPoolPos.name end
            pendingPoolPos = nil
            if GatherMapDB.debug then
                print(string.format("|cff00ff00GatherMap debug|r fish pos: pool mouseover @ %.4f, %.4f", useX, useY))
            end
        else
            local projX, projY = GetFloatingNodeMapPos(mapID)
            if projX then
                useX, useY = projX, projY
                if GatherMapDB.debug then
                    print(string.format("|cff00ff00GatherMap debug|r fish pos: projected @ %.4f, %.4f", useX, useY))
                end
            elseif GatherMapDB.debug then
                print("|cff00ff00GatherMap debug|r fish pos: projection failed, using player pos")
            end
        end
    end

    pendingGather = {
        mapID    = useMapID,
        x        = useX,
        y        = useY,
        time     = GetTime(),
        nodeType = nodeType,
        nodeName = nodeName,
    }
end

-- Loot session: CHAT_MSG_LOOT fires once per item, so we batch items that
-- arrive within a short window and treat them as one gather event.
local lootSession   = nil  -- { mapID, posX, posY, items={{link,qty},...} }
local lootSessionID = 0    -- incremented each new session; used to discard stale timers

local function ProcessLootSession(session)
    -- Fast path: node type and name were captured at cast time from the game
    -- object itself. No GetItemInfo calls or item analysis needed.
    if session.nodeType then
        local totalItems = 0
        local itemIDs = {}
        for _, item in ipairs(session.items) do
            totalItems = totalItems + item.qty
            itemIDs[item.id] = true
        end

        if GatherMapDB.debug then
            print(string.format("|cff00ff00GatherMap debug|r cast-id: %s (%s), %d items in %d slot(s)",
                tostring(session.nodeName), session.nodeType, totalItems, #session.items))
        end

        SaveNode(session.mapID, session.posX, session.posY,
                 session.nodeType, session.nodeName, nil, totalItems, itemIDs)
        return
    end

    -- Fallback: no cast was detected (instant gather or unknown target).
    -- Infer node type and name from item subclasses/names as before.
    local function TryProcess(attempt)
        local anyNil = false
        local qualifying = {}

        for _, item in ipairs(session.items) do
            local name, _, quality, _, _, _, subclass, _, _, icon = GetItemInfo(item.id)
            if name == nil then
                anyNil = true
            else
                local nType = GetNodeTypeFromItem(name, subclass)
                if nType and not IGNORED_ITEMS[name] then
                    table.insert(qualifying, {
                        id      = item.id,
                        nType   = nType,
                        name    = name,
                        icon    = icon,
                        quality = quality or 0,
                        qty     = item.qty,
                    })
                end
            end
        end

        table.sort(qualifying, function(a, b)
            if a.quality ~= b.quality then return a.quality > b.quality end
            return a.qty > b.qty
        end)

        local nodeType, itemName, itemIcon, totalItems, itemIDs = nil, nil, nil, 0, nil
        if qualifying[1] then
            nodeType = qualifying[1].nType
            itemIcon = qualifying[1].icon
            itemName = qualifying[1].quality > 0 and qualifying[1].name or nil
            itemIDs  = {}
            for _, item in ipairs(qualifying) do
                if item.nType == nodeType then
                    totalItems = totalItems + item.qty
                    itemIDs[item.id] = true
                end
            end
        end

        if GatherMapDB.debug and not anyNil then
            print("|cff00ff00GatherMap debug|r fallback item detection:")
            for _, item in ipairs(session.items) do
                local name, _, quality, _, _, _, subclass = GetItemInfo(item.id)
                print(string.format("  [%d] %s — subclass: %s, quality: %s",
                    item.id, tostring(name), tostring(subclass), tostring(quality)))
            end
        end

        if nodeType then
            SaveNode(session.mapID, session.posX, session.posY, nodeType, itemName, itemIcon, totalItems, itemIDs)
        elseif anyNil and attempt < 5 then
            C_Timer.After(0.5, function() TryProcess(attempt + 1) end)
        end
    end

    TryProcess(1)
end

local function OnChatMsgLoot(msg)
    if GatherMapDB.debug then
        print("|cff00ff00GatherMap debug|r CHAT_MSG_LOOT: " .. msg:gsub("|c%x+", ""):gsub("|r", ""):gsub("|H[^|]+|h([^|]+)|h", "[%1]"):sub(1, 120))
    end

    -- All item loot messages contain |Hitem:ID:...|h — extract the numeric item ID
    local itemID = tonumber(msg:match("|Hitem:(%d+)"))
    if not itemID then return end

    -- Extract stack quantity; "x5" suffix means 5, absent means 1
    local qty = tonumber(msg:match("x(%d+)")) or 1

    if not lootSession then
        -- First item of a new gather event — capture position and node info now
        local mapID, posX, posY, nodeType, nodeName
        if pendingGather and (GetTime() - pendingGather.time) <= 300 then
            mapID     = pendingGather.mapID
            posX      = pendingGather.x
            posY      = pendingGather.y
            nodeType  = pendingGather.nodeType
            nodeName  = pendingGather.nodeName
            pendingGather = nil
        else
            pendingGather = nil
            mapID = C_Map.GetBestMapForUnit("player")
            if not mapID then return end
            local pos = C_Map.GetPlayerMapPosition(mapID, "player")
            if not pos then return end
            posX, posY = pos.x, pos.y
        end

        lootSessionID = lootSessionID + 1
        local myID = lootSessionID
        lootSession = { mapID = mapID, posX = posX, posY = posY,
                        nodeType = nodeType, nodeName = nodeName, items = {} }

        -- After a short window, process everything collected so far
        C_Timer.After(0.3, function()
            if lootSessionID ~= myID then return end  -- a newer session superseded this one
            local session = lootSession
            lootSession = nil
            if session then ProcessLootSession(session) end
        end)
    end

    table.insert(lootSession.items, { id = itemID, qty = qty })
end

-- ============================================================
-- Pin Pulse Helpers  (used by the Zone Summary hover)
-- ============================================================
local function StopPulse()
    for _, icon in ipairs(displayedIcons) do
        if icon.pulseAnim and icon.pulseAnim:IsPlaying() then
            icon.pulseAnim:Stop()
            icon.tex:SetAlpha(0.9)
        end
    end
end

-- Pulses all world map pins matching filterType, optionally narrowed to filterName.
local function StartPulse(filterType, filterName)
    StopPulse()
    for _, icon in ipairs(displayedIcons) do
        local node = icon.nodeRef
        if node and node.type == filterType then
            if not filterName or node.name == filterName then
                icon.pulseAnim:Play()
            end
        end
    end
end

-- ============================================================
-- Zone Summary Panel
-- ============================================================
local function CreateZoneSummaryPanel()
    local panel = CreateFrame("Frame", "GatherMap_ZoneSummaryPanel", WorldMapFrame, "BackdropTemplate")
    panel:SetWidth(200)
    panel:SetIgnoreParentAlpha(true)
    panel:SetFrameLevel(500)
    panel:SetMovable(true)
    panel:EnableMouse(true)
    panel:RegisterForDrag("LeftButton")
    panel:SetBackdrop({
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        edgeSize = 16,
        insets = { left = 4, right = 4, top = 4, bottom = 4 },
    })
    panel:SetBackdropBorderColor(0.5, 0.5, 0.6, 1)
    -- Background at OVERLAY layer so it renders above the map tile drawing pass
    local panelBg = panel:CreateTexture(nil, "OVERLAY", nil, -8)
    panelBg:SetAllPoints()
    panelBg:SetColorTexture(0.05, 0.05, 0.08, 0.95)
    panel:SetScript("OnDragStart", function() panel:StartMoving() end)
    panel:SetScript("OnDragStop", function()
        panel:StopMovingOrSizing()
        GatherMapCharDB.summaryPanelPos = { x = panel:GetLeft(), y = panel:GetTop() }
    end)
    panel:Hide()

    local titleStr = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    titleStr:SetPoint("TOPLEFT", 8, -6)
    titleStr:SetText("GatherMap Zone Summary")
    titleStr:SetTextColor(0.7, 0.7, 0.7)

    -- Shown only during continent hover — displays the hovered zone's name
    local subtitleStr = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    subtitleStr:SetPoint("TOPLEFT", 8, -18)
    subtitleStr:SetTextColor(1, 0.82, 0)
    subtitleStr:Hide()

    local TYPE_ORDER  = { "Herb", "Ore", "Lumber", "Fish" }
    local TYPE_COLORS = {
        Herb   = "|cff88ff88",
        Ore    = "|cffaaaaff",
        Lumber = "|cffdd9944",
        Fish   = "|cff44dddd",
    }

    local collapsed = { Ore = false, Herb = false, Lumber = false, Fish = false }
    local rows = {}
    local Rebuild  -- forward declare

    Rebuild = function(targetMapID)
        targetMapID = targetMapID or WorldMapFrame:GetMapID()

        for _, r in ipairs(rows) do r:Hide() end
        wipe(rows)

        -- Show the zone name as a subtitle when hovering a zone on the continent map
        if targetMapID ~= WorldMapFrame:GetMapID() then
            local zoneMapInfo = C_Map.GetMapInfo(targetMapID)
            subtitleStr:SetText(zoneMapInfo and zoneMapInfo.name or "")
            subtitleStr:Show()
        else
            subtitleStr:Hide()
        end

        local nodes = GatherMapDB.nodes[targetMapID]
        local y = subtitleStr:IsShown() and -34 or -20

        if not nodes or #nodes == 0 then
            local lbl = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            lbl:SetPoint("TOPLEFT", 8, y)
            lbl:SetText("|cff888888No nodes recorded here.|r")
            table.insert(rows, lbl)
            panel:SetHeight(-y + 16)
            return
        end

        -- Count pins per type and per name
        local typeCounts = {}
        local nameCounts = {}
        for _, node in ipairs(nodes) do
            if node.type and node.name then
                local typeEnabled = (node.type == "Ore"    and GatherMapCharDB.showOre    ~= false)
                                 or (node.type == "Herb"   and GatherMapCharDB.showHerb   ~= false)
                                 or (node.type == "Lumber" and GatherMapCharDB.showLumber ~= false)
                local nameEnabled = not (GatherMapCharDB.hiddenNodes and GatherMapCharDB.hiddenNodes[node.name])
                if typeEnabled and nameEnabled then
                    typeCounts[node.type] = (typeCounts[node.type] or 0) + 1
                    nameCounts[node.type] = nameCounts[node.type] or {}
                    nameCounts[node.type][node.name] = (nameCounts[node.type][node.name] or 0) + 1
                end
            end
        end

        for _, nodeType in ipairs(TYPE_ORDER) do
            if typeCounts[nodeType] then
                -- Clickable header row
                local headerBtn = CreateFrame("Button", nil, panel)
                headerBtn:SetHeight(20)
                headerBtn:SetPoint("TOPLEFT",  8, y)
                headerBtn:SetPoint("TOPRIGHT", -8, y)

                local iconTex = headerBtn:CreateTexture(nil, "ARTWORK")
                iconTex:SetSize(14, 14)
                iconTex:SetPoint("LEFT", 0, 0)
                iconTex:SetTexture(NODE_TEXTURES[nodeType])

                local arrow = collapsed[nodeType] and ">" or "v"
                local headerLbl = headerBtn:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                headerLbl:SetPoint("LEFT", iconTex, "RIGHT", 4, 0)
                headerLbl:SetText(TYPE_COLORS[nodeType] .. arrow .. " " .. nodeType .. "|r")

                local countLbl = headerBtn:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                countLbl:SetPoint("RIGHT", 0, 0)
                countLbl:SetText(tostring(typeCounts[nodeType]))
                countLbl:SetTextColor(1, 1, 1)

                headerBtn:SetScript("OnClick", function()
                    collapsed[nodeType] = not collapsed[nodeType]
                    Rebuild()
                end)
                headerBtn:SetScript("OnEnter", function()
                    StartPulse(nodeType, nil)
                    headerLbl:SetTextColor(1, 1, 0.6)
                end)
                headerBtn:SetScript("OnLeave", function()
                    StopPulse()
                    headerLbl:SetTextColor(1, 1, 1)
                end)

                table.insert(rows, headerBtn)
                y = y - 20

                if not collapsed[nodeType] then
                    local names = {}
                    for name in pairs(nameCounts[nodeType]) do
                        table.insert(names, name)
                    end
                    table.sort(names)

                    for _, name in ipairs(names) do
                        local rowBtn = CreateFrame("Button", nil, panel)
                        rowBtn:SetHeight(16)
                        rowBtn:SetPoint("TOPLEFT",  22, y)
                        rowBtn:SetPoint("TOPRIGHT", -8, y)

                        local nameLbl = rowBtn:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
                        nameLbl:SetPoint("LEFT", 0, 0)
                        nameLbl:SetText(name)
                        nameLbl:SetTextColor(0.85, 0.85, 0.85)

                        local cntLbl = rowBtn:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
                        cntLbl:SetPoint("RIGHT", 0, 0)
                        cntLbl:SetText(tostring(nameCounts[nodeType][name]))
                        cntLbl:SetTextColor(1, 1, 1)

                        rowBtn:SetScript("OnEnter", function()
                            StartPulse(nodeType, name)
                            nameLbl:SetTextColor(1, 1, 0.6)
                        end)
                        rowBtn:SetScript("OnLeave", function()
                            StopPulse()
                            nameLbl:SetTextColor(0.85, 0.85, 0.85)
                        end)

                        table.insert(rows, rowBtn)
                        y = y - 16
                    end
                    y = y - 4  -- small gap after expanded section
                end
            end
        end

        panel:SetHeight(-y + 8)
    end

    panel.Refresh = function() Rebuild() end

    panel:SetScript("OnShow", function()
        if GatherMapCharDB.summaryPanelPos then
            panel:ClearAllPoints()
            panel:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT",
                GatherMapCharDB.summaryPanelPos.x,
                GatherMapCharDB.summaryPanelPos.y)
        else
            panel:ClearAllPoints()
            panel:SetPoint("BOTTOMLEFT", 10, 30)  -- inside WorldMapFrame, bottom-left corner
        end
        -- Rebuild is NOT called here; callers must invoke Refresh/Rebuild before Show().
    end)

    -- Continent map hover: show the summary for whichever zone is under the cursor
    local hoverThrottle    = 0
    local lastHoveredZoneID = nil

    WorldMapFrame:HookScript("OnUpdate", function(self, elapsed)
        hoverThrottle = hoverThrottle + elapsed
        if hoverThrottle < 0.15 then return end
        hoverThrottle = 0

        if not GatherMapCharDB.enabled or GatherMapCharDB.showZoneSummary == false then
            if lastHoveredZoneID then
                lastHoveredZoneID = nil
                panel:Hide()
            end
            return
        end

        local mapID = self:GetMapID()
        if not mapID then return end

        local mapInfoData = C_Map.GetMapInfo(mapID)
        if not mapInfoData or mapInfoData.mapType ~= Enum.UIMapType.Continent then
            -- Switched away from a continent — clear hover state
            if lastHoveredZoneID then
                lastHoveredZoneID = nil
            end
            return
        end

        -- Guard against map-replacement addons that restructure WorldMapFrame internals
        if not WorldMapFrame.ScrollContainer
        or not WorldMapFrame.GetNormalizedCursorPosition then return end

        -- Hide if the cursor is outside the map scroll area
        if not WorldMapFrame.ScrollContainer:IsMouseOver() then
            if lastHoveredZoneID then
                lastHoveredZoneID = nil
                panel:Hide()
            end
            return
        end

        local normX, normY = WorldMapFrame:GetNormalizedCursorPosition()
        if not normX then return end

        local zoneInfo = C_Map.GetMapInfoAtPosition(mapID, normX, normY)
        local zoneID   = zoneInfo and zoneInfo.mapID

        if zoneID == lastHoveredZoneID then return end  -- nothing changed
        lastHoveredZoneID = zoneID

        if zoneID then
            Rebuild(zoneID)
            if not panel:IsShown() then
                panel:Show()  -- OnShow positions at BOTTOMLEFT inside the map
            end
        else
            panel:Hide()
        end
    end)

    return panel
end

-- ============================================================
-- World Map Button Mixin
-- ============================================================
GatherMapWorldMapButtonMixin = {}

function GatherMapWorldMapButtonMixin:OnLoad() end

function GatherMapWorldMapButtonMixin:Refresh()
    self:Show()
    if GatherMapCharDB.enabled then
        self.Icon:SetVertexColor(0.2, 1, 0.2)
    else
        self.Icon:SetVertexColor(1, 0.3, 0.3)
    end
end

function GatherMapWorldMapButtonMixin:OnMouseDown()
    self.Icon:SetPoint("TOPLEFT", 8, -8)
end

function GatherMapWorldMapButtonMixin:OnMouseUp()
    self.Icon:SetPoint("TOPLEFT", 6, -6)
end

function GatherMapWorldMapButtonMixin:OnEnter()
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("GatherMap")
    if GatherMapCharDB.enabled then
        GameTooltip:AddLine("Nodes: |cff00ff00On|r", 1, 1, 1)
    else
        GameTooltip:AddLine("Nodes: |cffff4444Off|r", 1, 1, 1)
    end
    GameTooltip:AddLine("|cffffd700Left-click|r to toggle", 1, 1, 1)
    GameTooltip:AddLine("|cffffd700Right-click|r for options", 1, 1, 1)
    GameTooltip:Show()
end

function GatherMapWorldMapButtonMixin:OnLeave()
    GameTooltip:Hide()
end

function GatherMapWorldMapButtonMixin:OnClick(button)
    if button == "RightButton" then
        GatherMap_OptionsPanel:SetShown(not GatherMap_OptionsPanel:IsShown())
    else
        GatherMapCharDB.enabled = not GatherMapCharDB.enabled
        RefreshPins()
        RefreshMinimapPins()
        self:Refresh()
    end
end

-- ============================================================
-- Event Handling
-- ============================================================
local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("CHAT_MSG_LOOT")
frame:RegisterEvent("CURSOR_CHANGED")
frame:RegisterEvent("UNIT_SPELLCAST_SENT")
frame:RegisterEvent("UNIT_SPELLCAST_START")
frame:RegisterEvent("UNIT_SPELLCAST_CHANNEL_START")
frame:RegisterEvent("UPDATE_MOUSEOVER_UNIT")
frame:SetScript("OnEvent", function(self, event, ...)
    if event == "ADDON_LOADED" and ... == "GatherMap" then
        WorldMapFrame:HookScript("OnShow", RefreshPins)
        hooksecurefunc(WorldMapFrame, "SetMapID", RefreshPins)

        GatherMapCharDB = GatherMapCharDB or {}
        GatherMapCharDB.enabled         = GatherMapCharDB.enabled         ~= false
        GatherMapCharDB.showOre         = GatherMapCharDB.showOre         ~= false
        GatherMapCharDB.showHerb        = GatherMapCharDB.showHerb        ~= false
        GatherMapCharDB.showLumber      = GatherMapCharDB.showLumber      ~= false
        GatherMapCharDB.showFish        = GatherMapCharDB.showFish        ~= false
        GatherMapCharDB.iconSize        = GatherMapCharDB.iconSize        or 17
        GatherMapCharDB.minimapIconSize = GatherMapCharDB.minimapIconSize or 12
        GatherMapCharDB.hiddenNodes      = GatherMapCharDB.hiddenNodes      or {}
        GatherMapCharDB.showZoneSummary  = GatherMapCharDB.showZoneSummary  ~= false
        GatherMapCharDB.summaryPanelPos  = GatherMapCharDB.summaryPanelPos  or nil
        GatherMapDB.minimap = GatherMapDB.minimap or {}
        GatherMapDB.stats        = GatherMapDB.stats or {}
        GatherMapDB.nodeStats    = GatherMapDB.nodeStats or {}
        GatherMapDB.nextNodeID   = GatherMapDB.nextNodeID or 1

        local statsPanel      = CreateStatsPanel()
        local optionsPanel    = CreateOptionsPanel(statsPanel)
        CreateZoneSummaryPanel()

        WorldMapFrame:HookScript("OnHide", function()
            if GatherMap_ZoneSummaryPanel then GatherMap_ZoneSummaryPanel:Hide() end
        end)

        -- World map button via Krowi_WorldMapButtons
        local KWB = LibStub("Krowi_WorldMapButtons-1.4")
        local worldMapBtn = KWB:Add("GatherMapWorldMapButtonTemplate", "Button")
        worldMapBtn:Refresh()

        -- Minimap button via LibDBIcon
        local ldb  = LibStub("LibDataBroker-1.1")
        local icon = LibStub("LibDBIcon-1.0")

        local dataobj = ldb:NewDataObject("GatherMap", {
            type  = "launcher",
            icon  = "Interface\\Icons\\Trade_Mining",
            label = "GatherMap",
            OnClick = function(_, button)
                if button == "LeftButton" then
                    GatherMapCharDB.enabled = not GatherMapCharDB.enabled
                    RefreshPins()
                    RefreshMinimapPins()
                    worldMapBtn:Refresh()
                    local status = GatherMapCharDB.enabled and "|cff00ff00enabled|r" or "|cffff4444disabled|r"
                    print("|cff00ff00GatherMap|r overlay " .. status)
                elseif button == "RightButton" then
                    statsPanel:SetShown(not statsPanel:IsShown())
                end
            end,
            OnTooltipShow = function(tooltip)
                tooltip:AddLine("GatherMap")
                tooltip:AddLine("|cffffd700Left-click|r to toggle overlay", 1, 1, 1)
                tooltip:AddLine("|cffffd700Right-click|r for stats", 1, 1, 1)
            end,
        })

        icon:Register("GatherMap", dataobj, GatherMapDB.minimap)

        -- /gathermap debug — toggles loot inspection output
        SLASH_GATHERMAP1 = "/gathermap"
        SlashCmdList["GATHERMAP"] = function(msg)
            local cmd = msg:lower()
            if cmd == "debug" then
                GatherMapDB.debug = not GatherMapDB.debug
                if GatherMapDB.debug then
                    print("|cff00ff00GatherMap|r debug |cff00ff00ON|r — loot item names and subclasses will be printed when you gather a node.")
                else
                    print("|cff00ff00GatherMap|r debug |cffff4444OFF|r")
                end
            elseif cmd == "on" then
                GatherMapCharDB.enabled = true
                RefreshPins()
                RefreshMinimapPins()
                worldMapBtn:Refresh()
                print("|cff00ff00GatherMap|r overlay |cff00ff00enabled|r")
            elseif cmd == "off" then
                GatherMapCharDB.enabled = false
                RefreshPins()
                RefreshMinimapPins()
                worldMapBtn:Refresh()
                print("|cff00ff00GatherMap|r overlay |cffff4444disabled|r")
            else
                print("|cff00ff00GatherMap|r commands:  /gathermap on  |  /gathermap off  |  /gathermap debug")
            end
        end

        HBD.RegisterCallback(GatherMap, "PlayerZoneChanged", function() RefreshMinimapPins() end)
        RefreshMinimapPins()

        print("|cff00ff00GatherMap|r loaded.")

    elseif event == "CURSOR_CHANGED" then
        OnCursorChanged()
    elseif event == "UNIT_SPELLCAST_SENT" then
        OnSpellCastSent(...)
    elseif event == "UNIT_SPELLCAST_START" or event == "UNIT_SPELLCAST_CHANNEL_START" then
        OnSpellCastStart(...)
    elseif event == "UPDATE_MOUSEOVER_UNIT" then
        OnUpdateMouseover()
    elseif event == "CHAT_MSG_LOOT" then
        OnChatMsgLoot(...)
    end
end)
