local _, ns = ...
local L = ns.L

-- Main window, tabs, network indicator and the minimap button.
-- Feature modules add tabs and status lines; the shell knows none of them.
local Shell = ns:NewModule("Shell")
Shell.tabs = {}
Shell.statusSources = {}
Shell.badgeSources = {}
Shell.openCount = 0

local WIDTH, HEIGHT = 420, 440
local ROW_HEIGHT = 18

local function fill(texture, r, g, b, a)
    if texture.SetColorTexture then
        texture:SetColorTexture(r, g, b, a)
    else
        texture:SetTexture(r, g, b, a)
    end
end

local function background(frame, r, g, b, a)
    local texture = frame:CreateTexture(nil, "BACKGROUND")
    texture:SetAllPoints(frame)
    fill(texture, r, g, b, a)
    return texture
end

-- A template may be missing in this client, so fall back to a bare frame.
local function create(kind, name, parent, template)
    if template then
        local ok, frame = pcall(CreateFrame, kind, name, parent, template)
        if ok and frame then
            return frame, true
        end
    end
    return CreateFrame(kind, name, parent), false
end

local function button(parent, text, width, onClick)
    local b, templated = create("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetWidth(width)
    b:SetHeight(22)
    if not templated then
        background(b, 0.25, 0.25, 0.25, 1)
        local label = b:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        label:SetAllPoints(b)
        b.label = label
    end
    function b:SetLabel(value)
        if self.label then
            self.label:SetText(value)
        else
            self:SetText(value)
        end
    end
    b:SetLabel(text)
    b:SetScript("OnClick", onClick)
    return b
end

function Shell:CreateButton(parent, text, width, onClick)
    return button(parent, text, width, onClick)
end

function Shell:Fill(frame, r, g, b, a)
    return background(frame, r, g, b, a)
end

-- A single-line text field.
function Shell:CreateInput(parent, width)
    local input, templated = create("EditBox", nil, parent, "InputBoxTemplate")
    input:SetWidth(width)
    input:SetHeight(20)
    input:SetAutoFocus(false)
    if not templated then
        background(input, 0, 0, 0, 0.6)
        input:SetFontObject(ChatFontNormal)
    end
    input:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    return input
end

-- A scrolling list whose rows may carry one button:
-- { left = text, button = { text = label, onClick = fn } }.
function Shell:CreateActionList(parent, top)
    local list = CreateFrame("Frame", nil, parent)
    list:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, top or 0)
    list:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, 0)
    list.rows, list.lines, list.offset = {}, {}, 0
    local rowHeight = 24
    local visible = math.floor((HEIGHT - 120 + (top or 0)) / rowHeight)

    for i = 1, visible do
        local text = list:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        text:SetPoint("TOPLEFT", list, "TOPLEFT", 4, -(i - 1) * rowHeight - 5)
        text:SetJustifyH("LEFT")
        local line = { text = text }
        line.button = button(list, "", 100, function()
            if line.onClick then
                line.onClick()
                Shell:Refresh()
            end
        end)
        line.button:SetPoint("TOPRIGHT", list, "TOPRIGHT", -4, -(i - 1) * rowHeight)
        line.button:Hide()
        list.lines[i] = line
    end

    function list:Draw()
        local maxOffset = math.max(0, #self.rows - visible)
        self.offset = math.max(0, math.min(self.offset, maxOffset))
        for i = 1, visible do
            local row = self.rows[i + self.offset]
            local line = self.lines[i]
            line.text:SetText(row and row.left or "")
            if row and row.button then
                line.onClick = row.button.onClick
                line.button:SetLabel(row.button.text)
                line.button:Show()
            else
                line.onClick = nil
                line.button:Hide()
            end
        end
    end

    function list:SetRows(rows)
        self.rows = rows or {}
        self:Draw()
    end

    list:EnableMouseWheel(true)
    list:SetScript("OnMouseWheel", function(self, delta)
        self.offset = self.offset - delta * 2
        self:Draw()
    end)
    return list
end

-- A plain scrolling list: rows of { left = text, right = text }.
-- list:SetRows(rows) redraws; the mouse wheel scrolls.
function Shell:CreateList(parent, top)
    local list = CreateFrame("Frame", nil, parent)
    list:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, top or 0)
    list:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, 0)
    list.rows, list.lines, list.offset = {}, {}, 0
    local visible = math.floor((HEIGHT - 120 + (top or 0)) / ROW_HEIGHT)

    for i = 1, visible do
        local left = list:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        left:SetPoint("TOPLEFT", list, "TOPLEFT", 4, -(i - 1) * ROW_HEIGHT)
        left:SetJustifyH("LEFT")
        local right = list:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        right:SetPoint("TOPRIGHT", list, "TOPRIGHT", -4, -(i - 1) * ROW_HEIGHT)
        right:SetJustifyH("RIGHT")
        list.lines[i] = { left = left, right = right }
    end

    function list:Draw()
        local maxOffset = math.max(0, #self.rows - visible)
        self.offset = math.max(0, math.min(self.offset, maxOffset))
        for i = 1, visible do
            local row = self.rows[i + self.offset]
            self.lines[i].left:SetText(row and row.left or "")
            self.lines[i].right:SetText(row and row.right or "")
        end
    end

    function list:SetRows(rows)
        self.rows = rows or {}
        self:Draw()
    end

    list:EnableMouseWheel(true)
    list:SetScript("OnMouseWheel", function(self, delta)
        self.offset = self.offset - delta * 3
        self:Draw()
    end)
    return list
end

-- build(parent) creates the tab's widgets and returns a refresh function.
function Shell:AddTab(id, title, build)
    self.tabs[#self.tabs + 1] = { id = id, title = title, build = build }
end

-- fn() returns a number shown on the launcher button (summed over modules).
function Shell:AddBadgeSource(fn)
    self.badgeSources[#self.badgeSources + 1] = fn
end

-- fn() returns a short line for the launcher tooltip, or nil.
function Shell:AddStatusSource(fn)
    self.statusSources[#self.statusSources + 1] = fn
end

function Shell:NetworkText()
    local state, peers = ns.Network:Status()
    if state == "noguild" then
        return L["NET_NOGUILD"], 0.6, 0.6, 0.6
    elseif state == "loading" then
        return L["NET_LOADING"], 0.6, 0.6, 0.6
    elseif state == "syncing" then
        return L["NET_SYNCING"], 1, 0.82, 0
    elseif peers == 0 then
        return L["NET_ALONE"], 1, 0.4, 0.3
    elseif state == "synced" then
        return L["NET_PEERS"]:format(peers), 0.3, 1, 0.3
    end
    return L["NET_UNSYNCED"]:format(peers), 1, 0.82, 0
end

function Shell:Build()
    local frame = create("Frame", "TavernaFrame", UIParent)
    frame:SetWidth(WIDTH)
    frame:SetHeight(HEIGHT)
    frame:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    frame:SetFrameStrata("HIGH")
    background(frame, 0.05, 0.05, 0.07, 0.92)
    frame:EnableMouse(true)
    frame:SetMovable(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", function(self) self:StartMoving() end)
    frame:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)
    frame:Hide()
    if UISpecialFrames then
        table.insert(UISpecialFrames, "TavernaFrame") -- closes on Escape
    end

    local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, -10)
    title:SetText("Taverna")

    local status = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    status:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -4)
    self.status = status

    local close = button(frame, "X", 24, function() frame:Hide() end)
    close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -8, -8)

    local previous
    for _, tab in ipairs(self.tabs) do
        local tabButton = button(frame, tab.title, 100, function() self:Select(tab.id) end)
        if previous then
            tabButton:SetPoint("LEFT", previous, "RIGHT", 4, 0)
        else
            tabButton:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, -50)
        end
        previous = tabButton
        tab.button = tabButton

        local page = CreateFrame("Frame", nil, frame)
        page:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, -80)
        page:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -12, 12)
        page:Hide()
        tab.page = page
        tab.refresh = tab.build(page)
    end

    self.frame = frame
    if self.tabs[1] then
        self:Select(self.active or self.tabs[1].id)
    end
end

function Shell:Select(id)
    self.active = id
    for _, tab in ipairs(self.tabs) do
        if tab.page then
            if tab.id == id then
                tab.page:Show()
            else
                tab.page:Hide()
            end
        end
    end
    self:Refresh()
end

function Shell:Refresh()
    self:UpdateLauncher()
    if not self.frame or not self.frame:IsShown() then
        return
    end
    local text, r, g, b = self:NetworkText()
    local newer = ns.Network.started and ns.kernel.sync.newerVersion
    if newer then
        text = text .. "  |cffffd100" .. L["UPDATE_AVAILABLE"]:format(newer) .. "|r"
    end
    self.status:SetText(text)
    self.status:SetTextColor(r, g, b)
    for _, tab in ipairs(self.tabs) do
        if tab.id == self.active and tab.refresh then
            tab.refresh()
        end
    end
end

function Shell:Toggle()
    if not self.frame then
        self:Build()
    end
    if self.frame:IsShown() then
        self.frame:Hide()
    else
        self.openCount = self.openCount + 1
        self.frame:Show()
        self:Refresh()
    end
end

-- The launcher: an always-visible button that opens the window.
-- It does not rely on the minimap or on any particular texture existing in
-- this client: a dark square with a letter is drawn first, the icon on top.
-- It can be dragged anywhere; the position is remembered per character.
function Shell:PlaceLauncher(reset)
    local b = self.launcher
    local saved = ns.chardb.launcher
    b:ClearAllPoints()
    if saved and not reset then
        b:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", saved.x, saved.y)
    elseif reset then
        ns.chardb.launcher = nil
        b:SetPoint("CENTER", UIParent, "CENTER", 0, 200)
    elseif Minimap then
        b:SetPoint("TOPRIGHT", Minimap, "BOTTOMLEFT", 6, 6)
    else
        b:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", -220, -20)
    end
end

function Shell:BuildLauncher()
    local b = CreateFrame("Button", "TavernaLauncher", UIParent)
    b:SetWidth(36)
    b:SetHeight(36)
    b:SetFrameStrata("MEDIUM")
    b:SetFrameLevel(60)
    b:SetClampedToScreen(true)
    background(b, 0.12, 0.09, 0.05, 0.95)

    local letter = b:CreateFontString(nil, "BORDER", "GameFontNormalLarge")
    letter:SetPoint("CENTER", b, "CENTER", 0, 0)
    letter:SetText("T")

    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetPoint("TOPLEFT", b, "TOPLEFT", 2, -2)
    icon:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", -2, 2)
    icon:SetTexture("Interface\\Icons\\INV_Drink_05")

    -- Number of things waiting for the player, fed by the modules.
    local badge = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    badge:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", -1, 1)
    self.badge = badge

    b:SetMovable(true)
    b:RegisterForDrag("LeftButton")
    b:SetScript("OnDragStart", function(owner) owner:StartMoving() end)
    b:SetScript("OnDragStop", function(owner)
        owner:StopMovingOrSizing()
        local x, y = owner:GetLeft(), owner:GetBottom()
        if x and y then
            ns.chardb.launcher = { x = x, y = y }
        end
    end)
    b:SetScript("OnClick", function() self:Toggle() end)
    b:SetScript("OnEnter", function(owner)
        if not GameTooltip then
            return
        end
        GameTooltip:SetOwner(owner, "ANCHOR_LEFT")
        GameTooltip:AddLine("Taverna")
        local text, r, g, bl = self:NetworkText()
        GameTooltip:AddLine(text, r, g, bl)
        for _, source in ipairs(self.statusSources) do
            local ok, line = pcall(source)
            if ok and line then
                GameTooltip:AddLine(line, 1, 1, 1)
            end
        end
        GameTooltip:AddLine(L["LAUNCHER_HINT"], 0.6, 0.6, 0.6)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function()
        if GameTooltip then
            GameTooltip:Hide()
        end
    end)
    self.launcher = b
    self:PlaceLauncher()
    b:Show()
end

function Shell:UpdateLauncher()
    if not self.badge then
        return
    end
    local total = 0
    for _, source in ipairs(self.badgeSources) do
        local ok, n = pcall(source)
        if ok and type(n) == "number" then
            total = total + n
        end
    end
    self.badge:SetText(total > 0 and tostring(total) or "")
end

function Shell:OnEnable()
    self:BuildLauncher()
    ns.Network:OnChange(function()
        self:Refresh()
    end)
end

-- /taverna icon: bring the launcher back to the middle of the screen.
function ns.commands.icon()
    Shell:PlaceLauncher(true)
    Shell.launcher:Show()
    ns:Print(L["LAUNCHER_RESET"])
end

function ns.commands.show()
    Shell:Toggle()
end

function ns.commands.net()
    local text = Shell:NetworkText()
    ns:Print(text)
    if ns.Network.started then
        local peers = ns.kernel.sync:peers()
        if #peers > 0 then
            ns:Print(L["NET_PEER_LIST"]:format(table.concat(peers, ", ")))
        end
        local stats = ns.Transport.link.stats
        ns:Debug("sent", stats.sent, "throttled", stats.throttled, "dropped", stats.dropped)
    end
end
