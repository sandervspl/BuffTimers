-- Run once per client in a fresh Lua VM, setting BUFFTIMERS_TEST_INTERFACE to
-- 120107 (Retail) or 16001 (Forever). Defaults to Forever for the standalone CLI.
-- lua Tests/forever-native-replay.lua
-- Replays addon configuration and lifecycle, not WoW's secret/taint engine.
-- Failure scenarios: accidental other-client activation, duplicate legacy art,
-- combat access to adopted objects, lost settings, hide/show, and failed setup.
-- Additional failure cases: an icon/frame becoming forbidden independently of
-- combat; secret access-check results; cleanup failing after an update error;
-- and aura restrictions continuing after combat ends.
-- Also: a permanent aura refreshed in place keeping its warning clock shown;
-- an icon freezing mid-flash when a restriction starts; and a /reload while
-- auras are already secret (for example during a PvP match).
local extraCell
local function check(value, message)
    assert(value, message)
    print("PASS " .. message)
end

for _, interface in ipairs({ 50504, 38002, 20506, 11509 }) do
    function GetBuildInfo() return nil, nil, nil, interface end
    function LibStub() error("native module ran on a different client") end
    dofile("NativeAuras.lua")
end
check(true, "all other supported clients return before accessing addon/native APIs")

for _, interface in ipairs({ 120105, 120107, 120200 }) do
    function GetBuildInfo() return nil, nil, nil, interface end
    local reached = false
    function LibStub() reached = true; error("stop") end
    pcall(dofile, "NativeAuras.lua")
    check(reached, "Retail " .. interface .. " loads the native module")
end
for _, interface in ipairs({ 110207, 130000 }) do
    function GetBuildInfo() return nil, nil, nil, interface end
    function LibStub() error("native module ran outside Retail 12.x") end
    dofile("NativeAuras.lua")
end
check(true, "Retail builds outside 12.1.5-12.x return before accessing addon/native APIs")

local combat, showDurations, editing, expanded, gamepad = false, true, false, true, false
local loadedAddOns = {}
C_AddOns = { IsAddOnLoaded = function(name) return loadedAddOns[name] == true end }
local aurasSecret = false
local secretAccess = {}
function issecretvalue(value) return value == secretAccess end
C_Secrets = { ShouldAurasBeSecret = function() return aurasSecret end }
local loggedIn = true
function IsLoggedIn() return loggedIn end
C_EventUtils = { IsEventValid = function(event) return event == "ADDON_RESTRICTION_STATE_CHANGED" end }
local eventDriver, eventHandler
local showEnchantSpellIcon = true
local modules, ticker, root, messages = {}, nil, nil, {}
local containers = {}
local profile = { time_stamp = "m", seconds = false, seconds_threshold = 30, detailed_time_on_hover = false,
    milliseconds = true, customize_text = true, font = "test", font_size = 10,
    font_outline = "", vertical_position = -42 }
function GetBuildInfo() return nil, nil, nil, BUFFTIMERS_TEST_INTERFACE or 16001 end
function InCombatLockdown() return combat end
function CopyTable(value)
    local copy = {}
    for key, item in pairs(value) do copy[key] = type(item) == "table" and CopyTable(item) or item end
    return copy
end
local addon = { db = { profile = profile } }
function addon:NewModule(name) local module = {}; modules[name] = module; return module end
function addon:GetModule(name) return modules[name] end
function addon:SetTextCustomizationEnabled(value) self.db.profile.customize_text = value end
local uiOptions
local locale = setmetatable({}, { __index = function(_, key) return key end })
local libraries = {
    ["AceAddon-3.0"] = { GetAddon = function() return addon end },
    ["AceLocale-3.0"] = { GetLocale = function() return locale end },
    ["AceConfigRegistry-3.0"] = {
        RegisterOptionsTable = function(_, _, options) uiOptions = options end,
        NotifyChange = function() end,
    },
    ["AceConfigDialog-3.0"] = { AddToBlizOptions = function() end },
    ["AceDBOptions-3.0"] = { GetOptionsTable = function() return { args = {} } end },
    ["AceGUI-3.0"] = {},
}
function LibStub(name)
    if name == "LibSharedMedia-3.0" then return BuffTimersLibSharedMedia end
    return assert(libraries[name], name)
end
local originalPrint = print
function print(message)
    if message:sub(1, 12) == "BuffTimers: " then messages[#messages + 1] = message end
    originalPrint(message)
end
function hooksecurefunc(object, name, callback)
    local original = object[name]
    object[name] = function(...) original(...); callback(...) end
end
SlashCmdList = {}
C_Timer = { NewTicker = function(_, callback) ticker = callback; return { Cancel = function() end } end }
InputUtil = { IsGamepadUIEnabled = function() return gamepad end }
CVarCallbackRegistry = { GetCVarValueBool = function(_, name)
    if name == "displayTemporaryEnchantIcon" then return showEnchantSpellIcon end
    return showDurations
end }
BuffTimersLibSharedMedia = { Fetch = function(_, _, name) return name .. ".ttf" end }
GameFontNormalSmall = "native-font"
Enum = { NumericRuleFormatRounding = { Down = 0, Up = 1 }, LuaCurveType = { Step = 0, Cosine = 2 },
    DurationTextBindingProperty = { RemainingDuration = 0 },
    AddOnRestrictionType = { Combat = 0, PvPMatch = 3 },
    AddOnRestrictionState = { Inactive = 0, Activating = 1, Active = 2 } }
AnchorUtil = { FlowLayoutAxis = { Horizontal = 0, Vertical = 1 },
    FlowDirection = { Left = 0, Right = 1, Up = 2, Down = 3 } }
AuraContainerSortMethod = { AuraInstanceIDOnly = 8 }
AuraContainerItemEnchantmentSlot = { MainHand = 0, OffHand = 1, Ranged = 2 }
local enchantInfo, weaponEnchants, iconFrames = {}, {}, {}
-- Retail gained C_Item.GetWeaponEnchantInfo in 12.1.7 (Forever already had it),
-- so both clients exercise the addon-owned weapon-enchant icon path.
AuraContainerItemEnchantmentToInventorySlot = { [0] = 16, [1] = 17, [2] = 18 }
Enum.WeaponSlot = { MainHand = 0, OffHand = 1, Ranged = 2 }
enchantInfo[16] = { enchantID = 7 }
weaponEnchants[0] = { { hasEnchant = true, enchantID = 7, enchantIconID = 111 } }
C_PaperDollInfo = { GetTemporaryEnchantmentInfo = function(slot) return enchantInfo[slot] end }
C_Item = { GetWeaponEnchantInfo = function(slot) return weaponEnchants[slot] or {} end }
function GetInventoryItemTexture(_, slot) return "weapon" .. slot end
local now = 1000
function GetTime() return now end
function CreateColor(...) return { ... } end
local failColorCurve = false
C_CurveUtil = { CreateColorCurve = function()
    return {
        points = {}, SetType = function(self, kind) self.kind = kind end,
        AddPoint = function(self, x, color)
            assert(#self.points < 256, "attempted to assign too many points to a curve (expected no more than 256 points)")
            self.points[#self.points + 1] = { x, color }
        end,
        EvaluateUnpacked = function(self, x)
            if failColorCurve then return 1, 1, 1, 1 end
            local values = { unpack(self:Evaluate(x)) }
            if BUFFTIMERS_TEST_COLOR_BYTES then
                for i = 1, 4 do values[i] = math.floor(values[i] * 255 + 0.5) / 255 end
            end
            return unpack(values)
        end,
        Evaluate = function(self, x)
            local previous = self.points[1]
            for _, point in ipairs(self.points) do
                if x < point[1] then
                    if self.kind ~= Enum.LuaCurveType.Cosine then return previous[2] end
                    local f = (1 - math.cos(math.pi * math.max(0, x - previous[1]) / (point[1] - previous[1]))) / 2
                    local color = {}
                    for i = 1, 4 do color[i] = previous[2][i] + (point[2][i] - previous[2][i]) * f end
                    return color
                end
                previous = point
            end
            return previous[2]
        end,
    }
end }

local failFormatter = false
C_StringUtil = { CreateNumericRuleFormatter = function()
    return {
        SetBreakpoints = function(self, rules) self.rules = rules end,
        FormatNumber = function(self, value)
            if failFormatter then return "wrong" end
            local rule
            for _, candidate in ipairs(self.rules) do
                if value >= candidate.threshold then rule = candidate end
            end
            local function round(number, step, direction)
                if not step then return number end
                local n = number / step
                return (direction == Enum.NumericRuleFormatRounding.Up and math.ceil(n) or math.floor(n)) * step
            end
            value = round(value, rule.step, rule.rounding)
            if not rule.components then return string.format(rule.format, value) end
            local args = {}
            for _, component in ipairs(rule.components) do
                local v = value / (component.div or 1)
                if component.mod then v = v % component.mod end
                args[#args + 1] = round(v, component.step, component.rounding)
            end
            return string.format(rule.format, unpack(args))
        end,
    }
end }

local hoverUpdate, hoverScript, visualDriver
local mouseover = {}
local mouseOn, mouseOff = {}, {}
local alphaTokens = {}
local function region(restricted)
    local object = { alpha = 1, mouse = true }
    function object:CanBeAccessedInContext()
        if self.secretAccess then return secretAccess end
        -- restrictionPending models AuraContainerUtil.ApplyAccessRestrictions:
        -- buttons created before PLAYER_LOGIN are restricted only at the first
        -- PLAYER_ENTERING_WORLD.
        return not (self.denied or (restricted and not self.initializing and not self.restrictionPending
            and (combat or aurasSecret)))
    end
    local function assertAccessible(self)
        assert(not self.secretAccess and self:CanBeAccessedInContext(), "accessed forbidden display object")
    end
    local function write(self, key, ...)
        assertAccessible(self)
        self[key] = { ... }
    end
    function object:SetAlpha(alpha) assertAccessible(self); self.alpha = alpha end
    function object:SetAlphaFromBoolean(value, yes, no)
        assertAccessible(self)
        assert(value == mouseOn or value == mouseOff, "mouseover is passed directly to native alpha selection")
        local selected = value == mouseOn and yes or no
        self.alpha = alphaTokens[selected] or selected
    end
    function object:IsMouseOver()
        assertAccessible(self)
        assert(not restricted, "queried restricted aura button")
        return mouseover[self.SetAllPointsArgs[1]] and mouseOn or mouseOff
    end
    function object:EnableMouse(enabled) self.mouse, self.mouseMotion = enabled, enabled end
    function object:EnableMouseMotion(enabled) self.mouseMotion = enabled end
    function object:IsShown()
        assertAccessible(self)
        -- CustomAuraButtonPrivateMixin:ApplyDurationCooldown clears a zero duration
        -- only on assignment. An in-place refresh (Update mode) passes
        -- clearIfZero=false, so a permanent aura's warning clock stays shown.
        if self.owner.inPlaceRefresh then return mouseOn end
        return self.owner.seconds == 0 and mouseOff or mouseOn
    end
    function object:GetTextColor()
        assertAccessible(self)
        local curve = self.owner.duration[2].textColor.curve
        -- After an in-place refresh the binding has sampled zero remaining time.
        local color = self.owner.seconds == 0 and (self.owner.inPlaceRefresh and curve:Evaluate(0) or self.lastColor)
            or curve:Evaluate(self.owner.seconds or 6300)
        self.lastColor = color
        local alpha = {}
        alphaTokens[alpha] = color[4]
        return color[1], color[2], color[3], alpha
    end
    for _, method in ipairs({ "SetSize", "SetPoint", "SetFont", "SetFontObject", "SetDrawLayer", "SetTexture", "SetAllPoints",
        "SetColorTexture", "SetTextColor", "SetText", "SetScale", "SetTexCoord" }) do
        object[method] = function(self, ...) write(self, method .. "Args", ...) end
    end
    function object:ClearAllPoints() write(self, "SetPointArgs") end
    function object:Show() write(self, "shown", true) end
    function object:Hide() write(self, "shown", false) end
    function object:SetShown(value) write(self, "shown", value) end
    function object:SetFrameLevel(value) self.level = value end
    function object:GetFrameLevel() return self.level or 1 end
    function object:SetScript(name, callback) self.scripts = self.scripts or {}; self.scripts[name] = callback end
    function object:GetParent() return self.parent end
    function object:GetFont() return unpack(self.SetFontArgs or { "bbf.ttf", 12, "OUTLINE" }) end
    function object:GetNumPoints() return self.SetPointArgs and 1 or 0 end
    function object:GetPoint() return unpack(self.SetPointArgs) end
    function object:CreateTexture(_, layer, _, sublevel)
        local texture = region(false)
        texture.layer, texture.sublevel = layer, sublevel or 0
        self.textures = self.textures or {}
        self.textures[#self.textures + 1] = texture
        return texture
    end
    function object:CreateFontString(_, layer)
        local text = region(false)
        text.layer = layer
        text.parent = self
        self.texts = self.texts or {}
        self.texts[#self.texts + 1] = text
        return text
    end
    function object:SetIcon(icon) self.icon = icon end
    function object:SetApplicationCount(count) self.count = count end
    function object:SetCancelAuraButtons(buttons) self.cancel = buttons end
    function object:SetDurationText(text, options) text.owner = self; write(self, "duration", text, options) end
    function object:SetDurationCooldown(cooldown) self.cooldown = cooldown; cooldown.owner = self end
    function object:ClearDurationCooldown() self.cooldown = nil end
    function object:ClearDurationText() write(self, "duration") end
    -- The frame provider updates a new button's display after restricting it,
    -- still under the taint of the addon call that created the container.
    function object:UpdateAuraDisplay() assertAccessible(self) end
    return object
end

local legacy, private = region(false), region(false)
private.isAuraAnchor = true
BuffFrame = {
    auraFrames = { legacy, private }, maxAuras = 32,
    AuraContainer = { isHorizontal = true, addIconsToRight = false, addIconsToTop = false,
        iconStride = 8, iconPadding = 5, iconScale = 1 },
    IsEditing = function() return editing end,
    IsExpanded = function() return expanded end,
    SetSize = function(self, width, height) self.size = { width, height } end,
    UpdateSize = function() end,
    GetEffectiveScale = function() return 0.8 end,
}
UIParent = { GetEffectiveScale = function() return 0.8 end }
-- Blizzard_SharedXML/PixelUtil.lua on a 3840x2160 screen.
local PIXEL = 768 / 2160
PixelUtil = { GetNearestPixelSize = function(size, scale, minPixels)
    return math.max(math.floor(size * scale / PIXEL + 0.5), minPixels) * PIXEL / scale
end }
function CreateFrame(frameType, _, parent, template)
    if frameType == "Cooldown" then
        local cooldown = region(false)
        for _, method in ipairs({ "SetDrawSwipe", "SetDrawEdge", "SetDrawBling", "SetHideCountdownNumbers" }) do
            cooldown[method] = function(self, value) self[method .. "Value"] = value end
        end
        function cooldown:GetCountdownFormatter() return self.formatter end
        function cooldown:SetCountdownFormatter(formatter) self.formatter = formatter end
        function cooldown:GetHideCountdownNumbers() return self.SetHideCountdownNumbersValue ~= false end
        function cooldown:GetCountdownFontString()
            if not self.countdownText then self.countdownText = region(false) end
            return self.countdownText
        end
        function cooldown:SetMinimumCountdownDuration(value) self.minimum = value end
        function cooldown:SetCooldownFromDurationObject(duration) self.owner = duration.owner end
        return cooldown
    end
    if frameType == "Frame" then
        if not parent then
            local driver = { events = {}, shown = true }
            visualDriver = driver
            function driver:Show() self.shown = true end
            function driver:Hide() self.shown = false end
            function driver:IsShown() return self.shown end
            function driver:SetScript(name, callback)
                if name == "OnUpdate" then
                    -- hoverUpdate() stands for a frame long enough to refresh; hoverScript gets real frame times.
                    hoverScript = callback
                    hoverUpdate = callback and function() callback(self, 1) end
                else
                    assert(name == "OnEvent")
                    eventDriver, eventHandler = self, callback
                end
            end
            function driver:RegisterEvent(event)
                assert(C_EventUtils.IsEventValid(event), "registered an unknown event")
                self.events[event] = true
            end
            function driver:UnregisterAllEvents() self.events = {} end
            return driver
        end
        if parent == BuffFrame and not template then
            local host = region(false)
            host.isEnchantHost = true
            return host
        end
        check(template == ((parent == BuffFrame or parent.isEnchantHost) and "DisableUntrustedLayoutScriptsTemplate"
            or "DisableUntrustedScriptsTemplate,DisableUntrustedLayoutScriptsTemplate"),
            "addon-owned display frames opt into required script restrictions")
        local frame = region(false)
        frame.parent = parent
        if parent == BuffFrame or parent.isEnchantHost then
            local createTexture = frame.CreateTexture
            function frame:CreateTexture(...)
                if not self.textures then iconFrames[#iconFrames + 1] = self end
                return createTexture(self, ...)
            end
        end
        return frame
    end
    check(frameType == "AuraContainer" and parent == BuffFrame, "container belongs to existing buff host")
    local container = region(false)
    if not root then root = container end
    containers[#containers + 1] = container
    local root = container
    root.children = {}
    function root:SetEnabled(value) self.enabled = value end
    function root:SetEditModePreviewEnabled() end
    function root:SetUnit(value) self.unit = value end
    function root:GetFrameLevel() return 1 end
    function root:SetFrameLevel(value) self.level = value end
    -- AuraContainerCustomFrameProviderMixin:CreateFrame: initialize, restrict
    -- (deferred to PLAYER_ENTERING_WORLD before login), then update the display.
    local function createButton(self, initializeFrame)
        local child = region(true)
        child.restrictionPending = not loggedIn
        self.children[#self.children + 1] = child
        child.initializing = true
        initializeFrame(child)
        child.initializing = false
        child:UpdateAuraDisplay()
    end
    function root:AddAuraGroup(_, filter, options)
        self.filter, self.options = filter, options
        for _ = 1, 2 do createButton(self, options.initializeFrame) end
    end
    function root:AddItemEnchantment(_, options)
        createButton(self, options.initializeFrame)
    end
    for _, method in ipairs({ "SetScale", "SetFlowLayoutAnchorPoint", "SetFlowLayoutAxis", "SetFlowLayoutGrowthDirection",
        "SetAuraGroupLayout", "SetItemEnchantmentLayout", "SetFlowLayoutMaximumLineSize" }) do
        root[method] = function(self, ...) self[method .. "Args"] = { ... } end
    end
    return root
end

-- First PLAYER_ENTERING_WORLD: Blizzard applies the deferred button restrictions.
local function enterWorld()
    for _, container in ipairs(containers) do
        for _, child in ipairs(container.children) do child.restrictionPending = nil end
    end
end
-- ADDON_RESTRICTION_STATE_CHANGED is dispatched with Activating before the
-- restriction is enforced, so buttons are still accessible during the handler.
local function restrictionActivating()
    if eventHandler and eventDriver.events.ADDON_RESTRICTION_STATE_CHANGED then
        eventHandler(eventDriver, "ADDON_RESTRICTION_STATE_CHANGED",
            Enum.AddOnRestrictionType.PvPMatch, Enum.AddOnRestrictionState.Activating)
    end
end
-- AceAddon calls OnInitialize on ADDON_LOADED (before PLAYER_LOGIN) when defined.
local function initialize(module)
    if module.OnInitialize then module:OnInitialize() end
end

local bbfFixture
if BUFFTIMERS_TEST_BBF then
    bbfFixture = dofile("Tests/bbf-native-replay.lua")({
        region = region, check = check, profile = profile, containers = containers, legacy = legacy,
        setCombat = function(value) combat = value end, setSecret = function(value) aurasSecret = value end,
        tick = function() ticker() end, update = function() hoverUpdate() end,
        setMouse = function(button, value) mouseover[button] = value end,
        restrictionActivating = restrictionActivating,
    })
end
dofile("NativeAuras.lua")
dofile("Options.lua")
modules.Config:OnInitialize()
loggedIn = false
initialize(modules.NativeAuras)
loggedIn = true
modules.NativeAuras:OnEnable()
enterWorld()
if bbfFixture then bbfFixture(uiOptions, modules.NativeAuras); return end
local nativeGroup = uiOptions.args.time.args.nativeTimers
local toggle = nativeGroup.args.enabled
local blinking = nativeGroup.args.blinking
local squareIcons, borderColor = nativeGroup.args.squareIcons, nativeGroup.args.borderColor
local function near(a, b) return math.abs(a - b) < 0.000001 end
-- Blizzard's look: the full art in a 30x30 cell without a border behind it.
local function isRounded(icon, image, square)
    local left, right, top, bottom = unpack(image.SetTexCoordArgs)
    for i = 1, 3 do if square[i].shown[1] then return false end end
    return icon.SetSizeArgs[1] == 30 and icon.SetSizeArgs[2] == 30 and icon.SetPointArgs[5] == 0
        and left == 0 and right == 1 and top == 0 and bottom == 1
end
-- A cropped icon on three squares: black, the given color, black.
local function isSquare(icon, image, square, r, g, b)
    local scale = 0.8 * (BuffFrame.AuraContainer.iconScale or 1)
    local line = 2 * PIXEL / scale -- One UI unit at 4K and UI scale 0.8 is 2.25 pixels.
    local left, right, top, bottom = unpack(image.SetTexCoordArgs)
    if not (near(icon.SetSizeArgs[1], 30 - 4 * line) and near(icon.SetSizeArgs[2], 30 - 4 * line)
        and icon.SetPointArgs[1] == "TOP" and near(icon.SetPointArgs[5], -2 * line)
        and left == 0.1 and right == 0.9 and top == 0.1 and bottom == 0.9) then return false end
    for i = 1, 3 do
        local color, point = square[i].SetColorTextureArgs, square[i].SetPointArgs
        local expected = i == 2 and { r, g, b } or { 0, 0, 0 }
        for j = 1, 3 do if color[j] ~= expected[j] then return false end end
        if not (square[i].shown[1] and point[1] == "BOTTOMRIGHT" and point[2] == icon and near(point[4], (4 - i) * line)
            and near(point[5], (i - 4) * line) and square[i].layer == "BACKGROUND" and square[i].sublevel == i - 8) then
            return false
        end
    end
    return true
end
local function squares(textures) return { textures[2], textures[3], textures[4] } end
check(blinking.get() and not blinking.disabled(), "expiration blinking is enabled by default in the options menu")
check(not nativeGroup.hidden() and not toggle.disabled() and toggle.get(), "options expose enabled native timers on supported clients")
check(nativeGroup.args.status.hidden() and nativeGroup.args.status.name() == "", "active renderer has no redundant status text")
check(not SlashCmdList.BUFFTIMERSNATIVE and not SLASH_BUFFTIMERSNATIVE1, "native slash command is removed")
check(root and root.enabled and BuffTimersNativeDB.enabled, "native mode starts enabled without a saved preference")
check(root.enabled and root.filter == "HELPFUL" and root.unit == "player", "enabling delegates real player buffs to native container")
check(legacy.alpha == 0 and not legacy.mouse and private.alpha == 1, "only original buff buttons are suppressed")
check(addon.nativeOriginalsHidden == true and visualDriver.shown == true,
    "active native renderer flags hidden originals and runs the visual driver while blinking is enabled")
check(BuffFrame.size[2] == 225, "fixed host capacity reserves room for full buffs plus all weapon enchants")
local secret = setmetatable({}, { __tostring = function() error("secret conversion") end })
legacy:SetAlpha(secret)
check(legacy.alpha == 0, "native warning-flash updates cannot reveal duplicate original art")
local child = root.children[1]
local timerText = child.duration[1]
local nativeFormatter = child.duration[2].textFormatter
check(child.cooldown.alpha == 0 and child.cooldown.SetDrawSwipeValue == false
    and child.cooldown.SetHideCountdownNumbersValue == true, "native warning clock draws no cooldown artwork or numbers")
local warningCurve = child.duration[2].textColor.curve
check(#warningCurve.points <= 251, "warning waveform and color boundaries stay within the native 256-point cap")
check(warningCurve.kind == Enum.LuaCurveType.Step and warningCurve:Evaluate(6300)[1] > 0.99
    and warningCurve:Evaluate(6300)[2] > 0.81 and warningCurve:Evaluate(6300)[3] == 0,
    "long buff timers keep the established step-based yellow color while warnings are enabled")
check(math.abs(warningCurve:Evaluate(29.125)[4] - 0.65) < 0.000001
    and math.abs(warningCurve:Evaluate(29.125)[4] - warningCurve:Evaluate(27.625)[4]) < 0.000001,
    "warning fades smoothly and repeats every 1.5 seconds")
combat = true
for _, sample in ipairs({ { 31.01, 1 }, { 31, 1 }, { 30.25, 0.3 }, { 29.5, 1 }, { 28.75, 0.3 }, { 27.25, 0.3 } }) do
    child.seconds = sample[1]
    root.children[3].seconds = sample[1]
    hoverUpdate()
    local icon = child.icon
    check(math.abs(icon.alpha - sample[2]) < 0.000001 and math.abs(child.count.alpha - sample[2]) < 0.000001,
        "combat expiration warning flashes icon and stacks at " .. sample[1] .. " seconds")
    local enchantArt = #iconFrames > 0 and iconFrames[1].textures[1] or root.children[3].icon
    check(math.abs(enchantArt.alpha - sample[2]) < 0.000001, "weapon enchant shares the expiration warning at " .. sample[1])
end
child.seconds, root.children[3].seconds = 0, 0
hoverUpdate()
check(child.icon.alpha == 1 and child.count.alpha == 1,
    "reusing a flashing slot for a permanent buff resets artwork opacity despite stale binding color")
-- Recasting a permanent buff (for example Battle Shout) updates it in place:
-- the warning clock stays shown and the binding samples zero remaining time.
child.inPlaceRefresh = true
hoverUpdate()
check(child.icon.alpha == 1 and child.count.alpha == 1,
    "refreshing a permanent buff in place keeps its artwork fully opaque")
child.inPlaceRefresh = nil
child.seconds, root.children[3].seconds = 6300, 6300
hoverUpdate()
check(child.icon.alpha == 1 and child.count.alpha == 1, "refreshing during combat stops the expiration warning")
-- The warning art is refreshed about 30 times a second, not on every rendered frame.
child.seconds = 30.25
hoverScript(nil, 0.001)
check(child.icon.alpha == 1, "a frame shorter than the refresh interval leaves the warning artwork alone")
hoverScript(nil, 0.04)
check(math.abs(child.icon.alpha - 0.3) < 0.000001, "the warning artwork updates once the refresh interval has passed")
child.seconds = 6300
hoverUpdate()
child.seconds = 30.25
child.icon.denied = true
hoverUpdate()
check(child.icon.alpha == 1 and math.abs(child.count.alpha - 0.3) < 0.000001,
    "a forbidden warning region is skipped while accessible artwork continues")
child.icon.denied = false
child.seconds = nil
hoverUpdate()
combat = false
blinking.set(nil, false)
child.seconds, root.children[3].seconds = 30.25, 30.25
hoverUpdate()
check(not blinking.get() and root.enabled and child.icon.alpha == 1 and child.count.alpha == 1
    and child.duration[2].textColor.curve:Evaluate(30.25)[4] == 1,
    "turning blinking off immediately restores full icon, stack and timer opacity")
check(not visualDriver.shown, "visual driver sleeps when blinking, detailed hover and extra enchants are all off")
local enchantArt = #iconFrames > 0 and iconFrames[1].textures[1] or root.children[3].icon
check(enchantArt.alpha == 1 and child.duration[2].textColor.curve:Evaluate(6300)[3] == 0,
    "disabling blinking also stops weapon enchant flashes without changing long-buff yellow")
combat = true
blinking.set(nil, true)
ticker()
hoverUpdate()
check(blinking.disabled() and not blinking.get() and child.icon.alpha == 1,
    "blinking changes are blocked in combat while the saved disabled preference remains active")
combat = false
blinking.set(nil, true)
hoverUpdate()
check(blinking.get() and math.abs(child.icon.alpha - 0.3) < 0.000001,
    "turning blinking back on restores the expiration pulse")
check(visualDriver.shown, "turning blinking back on wakes the visual driver")
local enchantButton = root.children[3]
local enchantProxy = enchantButton.textures[1]
local hasEnchantFrames = #iconFrames > 0
local enchantSquare = squares(hasEnchantFrames and iconFrames[1].textures or enchantButton.textures)
local enchantRounded = enchantButton.textures[hasEnchantFrames and 2 or 5]
local buffSquare = squares(child.textures)
local function allRounded()
    return isRounded(child.icon, child.icon, buffSquare) and isRounded(enchantProxy, enchantArt, enchantSquare)
        and enchantRounded.shown[1]
end
local function allSquare(r, g, b)
    return isSquare(child.icon, child.icon, buffSquare, r, g, b)
        and isSquare(enchantProxy, enchantArt, enchantSquare, 0.6, 0.1, 0.6) and not enchantRounded.shown[1]
end
check(not squareIcons.get() and not squareIcons.disabled() and borderColor.disabled() and allRounded(),
    "icons keep Blizzard's rounded rim by default")
squareIcons.set(nil, true)
check(squareIcons.get() and BuffTimersNativeDB.squareIcons and allSquare(0.37, 0.3, 0.3),
    "square icons are cropped and get a thin border, purple for weapon enchants")
hoverUpdate()
check(near(child.icon.alpha, 0.3) and buffSquare[1].alpha == 1 and buffSquare[2].alpha == 1 and buffSquare[3].alpha == 1,
    "the border stays put while an expiring icon flashes")
BuffFrame.AuraContainer.iconScale = 1.6
ticker()
check(allSquare(0.37, 0.3, 0.3), "border lines keep their thickness in whole pixels at another icon size")
BuffFrame.AuraContainer.iconScale = 1
ticker()
check(not borderColor.disabled() and borderColor.get() == 0.37, "the border color can be changed while square icons are on")
borderColor.set(nil, 0.1, 0.2, 0.3)
ticker()
check(select(3, borderColor.get()) == 0.3 and allSquare(0.1, 0.2, 0.3),
    "a picked border color applies to buffs and leaves weapon enchants purple")
combat = true
squareIcons.set(nil, false)
ticker()
check(squareIcons.disabled() and borderColor.disabled() and squareIcons.get() and allSquare(0.1, 0.2, 0.3),
    "square icons cannot be changed in combat and keep their look")
combat = false
-- Once a restriction (combat, a PvP match) is enforced, warning updates stop
-- reaching restricted buttons, so an icon mid-pulse would stay faded until it
-- ends. Reset opacity while the Activating state still permits access.
child.count.denied = true
restrictionActivating()
check(child.icon.alpha == 1 and enchantArt.alpha == 1 and math.abs(child.count.alpha - 0.3) < 0.000001,
    "an addon restriction about to start restores full opacity on accessible warning artwork")
child.count.denied = false
hoverUpdate()
check(math.abs(child.icon.alpha - 0.3) < 0.000001, "the pulse resumes wherever warning updates are still permitted")
child.seconds, root.children[3].seconds = nil, nil
hoverUpdate()
check(nativeFormatter:FormatNumber(86400) == "1d" and nativeFormatter:FormatNumber(61) == "2m"
    and nativeFormatter:FormatNumber(4.9) == "4.9s", "native rules cover days, ceil minutes and suffixed tenths")
check(child.SetSizeArgs[1] == 30 and child.SetFontArgs == nil and child.duration[1].SetFontArgs[2] == 10,
    "buff dimensions and configured timer font are applied")
if #iconFrames > 0 then
    check(iconFrames[1].shown[1] and iconFrames[1].textures[1].SetTextureArgs[1] == 111,
        "selected temporary-enchant icon is shown instead of equipped weapon texture")
    combat = true
    weaponEnchants[0][1].enchantID, weaponEnchants[0][1].enchantIconID = 8, 222
    enchantInfo[16].enchantID = 8
    ticker()
    check(iconFrames[1].textures[1].SetTextureArgs[1] == 222,
        "switching imbues in combat updates the public icon without touching restricted aura frames")
    weaponEnchants[0][2] = { hasEnchant = true, enchantID = 9, enchantIconID = 333 }
    ticker()
    check(iconFrames[1].textures[1].SetTextureArgs[1] == 222,
        "multiple enchant types use the icon matching the native duration's selected enchant")
    showEnchantSpellIcon = false
    ticker()
    check(iconFrames[1].textures[1].SetTextureArgs[1] == "weapon16", "weapon-icon preference is respected in combat")
    showEnchantSpellIcon = true
    enchantInfo[16] = nil
    ticker()
    check(not iconFrames[1].shown[1], "removing an enchant hides its independent icon")
    enchantInfo[16] = { enchantID = 8 }
    combat = false
    ticker()
    check(iconFrames[1].shown[1] and not iconFrames[2].shown[1] and not iconFrames[3].shown[1],
        "only active enchant slots have visible icons")
    enchantInfo[17] = { enchantID = 44 }
    weaponEnchants[1] = { { hasEnchant = true, enchantID = 44, enchantIconID = 555 } }
    ticker()
    check(iconFrames[1].textures[1].SetTextureArgs[1] == 222 and iconFrames[2].textures[1].SetTextureArgs[1] == 555,
        "main-hand and off-hand enchant icons remain associated with their own slots")
    -- An imbue plus an oil on one weapon: the native cell shows the imbue only
    -- (C_PaperDollInfo.GetTemporaryEnchantmentInfo prefers imbues).
    local mainHand, offHand = root.children[3], root.children[4]
    local extraFrame = iconFrames[4]
    check(extraFrame and extraFrame.shown[1] and extraFrame.parent == iconFrames[1].parent,
        "a second enchant on the same weapon gets its own addon-owned cell")
    check(mainHand.SetSizeArgs[1] == 65 and mainHand.SetSizeArgs[2] == 40 and offHand.SetSizeArgs[1] == 30
        and root.SetItemEnchantmentLayoutArgs[1].elementWidth == nil,
        "the native main-hand cell widens by one cell and padding while the off-hand keeps one cell")
    local mainCell = mainHand.textures[1].SetPointArgs[2]
    check(mainCell.SetPointArgs[1] == "RIGHT" and mainCell.SetPointArgs[2] == mainHand
        and extraFrame.SetPointArgs[2] == mainCell and extraFrame.SetPointArgs[4] == -35 and extraFrame.SetPointArgs[5] == 0,
        "native art stays in the first cell and the extra cell follows it along the growth direction")
    check(extraFrame.textures[1].SetTextureArgs[1] == 333, "the extra cell shows the second enchant's icon")
    local extraIcon, extraSquare, extraRounded = extraFrame.textures[1], squares(extraFrame.textures), extraFrame.textures[5]
    check(isSquare(extraIcon, extraIcon, extraSquare, 0.6, 0.1, 0.6) and not extraRounded.shown[1],
        "the extra cell follows the square icons option")
    squareIcons.set(nil, false)
    check(isRounded(extraIcon, extraIcon, extraSquare) and extraRounded.shown[1] and allRounded(),
        "turning square icons off restores the full art everywhere")
    squareIcons.set(nil, true)
    weaponEnchants[0][2].timeLeft, weaponEnchants[0][2].charges = 1800 * 1000, 5
    ticker()
    check(extraFrame.texts[2].SetTextArgs[1] == "30m" and extraFrame.texts[1].SetTextArgs[1] == 5,
        "the extra cell shows its own timer and charges")
    now = now + 1769.75
    hoverUpdate()
    check(extraFrame.texts[2].SetTextArgs[1] == "30s" and math.abs(extraFrame.textures[1].alpha - 0.3) <= 1 / 255,
        "the extra timer counts down and shares the expiration warning")
    -- Its mouseover state is secret, so addon OnEnter scripts cannot show a
    -- tooltip. Motion reaches the widened native button and its weapon tooltip;
    -- clicks stop here so a right-click cannot cancel the imbue instead.
    check(extraFrame.mouse and extraFrame.mouseMotion == false and not extraFrame.scripts,
        "the extra cell passes hover to the native weapon tooltip but keeps clicks")
    extraCell = extraFrame
    now = now - 1769.75
    combat = true
    table.remove(weaponEnchants[0], 2)
    ticker()
    check(not extraFrame.shown[1] and mainHand.SetSizeArgs[1] == 65,
        "an extra enchant ending in combat hides its cell without resizing native buttons")
    weaponEnchants[0][2] = { hasEnchant = true, enchantID = 9, enchantIconID = 333 }
    ticker()
    check(extraFrame.shown[1], "the cell returns when an extra enchant is reapplied while the native cell still fits it")
    table.remove(weaponEnchants[0], 2)
    combat = false
    ticker()
    check(not extraFrame.shown[1] and mainHand.SetSizeArgs[1] == 30, "after combat the native cell shrinks back")
    weaponEnchants[0][2] = { hasEnchant = true, enchantID = 9, enchantIconID = 333 }
    ticker()
    local icon = iconFrames[1]
    icon.denied = true
    weaponEnchants[0][1].enchantIconID = 666
    for _ = 1, 4 do ticker() end
    check(root.enabled and BuffTimersNativeDB.enabled and icon.textures[1].SetTextureArgs[1] == 222,
        "forbidden enchant frames are left alone without disabling the renderer or retrying Hide")
    icon.denied = false
    icon.textures[1].secretAccess = true
    ticker()
    check(root.enabled and icon.textures[1].SetTextureArgs[1] == 222,
        "a secret texture access result is not tested as a Lua boolean or mutated")
    icon.textures[1].secretAccess = false
    ticker()
    check(icon.textures[1].SetTextureArgs[1] == 666, "enchant icon catches up when access returns")
    icon.denied = true
    toggle.set(nil, false)
    check(not root.enabled and legacy.alpha == 1 and not icon.parent.shown[1],
        "opting out hides the independent icon host even while an icon frame is forbidden")
    icon.denied = false
    toggle.set(nil, true)
else
    check(root.children[3].icon ~= nil, "clients without the spell-icon API retain native weapon icons")
end
profile.detailed_time_on_hover = true
ticker()
local hoverRoot = containers[2]
check(root.enabled and hoverRoot.enabled and nativeGroup.args.status.hidden(),
    "enabling detailed hover keeps the replacement renderer active")
local hoverChild = hoverRoot.children[1]
if extraCell then
    local compact, detailed = extraCell.texts[2], extraCell.texts[3]
    weaponEnchants[0][2].timeLeft = 6300 * 1000
    ticker()
    check(compact.SetTextArgs[1] == "105m" and detailed.SetTextArgs[1] == "01:45:00" and detailed.alpha == 0,
        "the extra cell prepares a detailed timer hidden until hovered")
    combat = true
    mouseover[extraCell] = true
    hoverUpdate()
    check(compact.alpha == 0 and detailed.alpha == 1, "hovering the extra cell swaps to its detailed timer in combat")
    mouseover[extraCell] = nil
    hoverUpdate()
    check(compact.alpha == 1 and detailed.alpha == 0, "leaving the extra cell restores its compact timer")
    combat = false
    weaponEnchants[0][2].timeLeft = nil
    ticker()
end
local hoverText = hoverChild.duration[1]
local hoverFormatter = hoverChild.duration[2].textFormatter
check(hoverText.SetDrawLayerArgs[1] == "OVERLAY" and not hoverChild.icon and not hoverChild.count,
    "hover overlay only draws detailed text without duplicate icons or stacks")
check(math.abs(hoverChild.duration[2].textColor.curve:Evaluate(30.25)[4] - 0.3) < 0.000001,
    "detailed hover text uses the same native warning fade as compact text")
check(hoverChild.cancel == nil and child.cancel == "RightButtonUp",
    "only the main native button can cancel a buff")
check(#hoverChild.textures == 1 and not hoverText.parent.textures,
    "detailed hover creates no background texture")
check(hoverRoot.options.sortMethod == root.options.sortMethod
    and hoverRoot.SetPointArgs[1] == root.SetPointArgs[1] and hoverRoot.level == 2,
    "native containers use identical assignment ordering and aligned layout")
-- The mocked native methods consume opaque mouseover tokens. Addon code must
-- forward them without inspecting them or touching restricted aura objects.
local function display(base, hover, seconds, mouseover)
    local text = mouseover and hover.duration or base.duration
    return text[2].textFormatter:FormatNumber(seconds)
end
combat = true
mouseover[child], mouseover[hoverChild] = true, true
hoverUpdate()
check(timerText.parent.alpha == 0 and hoverText.parent.alpha == 1,
    "combat hover hides compact text and shows detailed text with no backplate")
check(root.children[2].duration[1].parent.alpha == 1 and hoverRoot.children[2].duration[1].parent.alpha == 0,
    "other buffs retain only their compact timers")
mouseover[child], mouseover[hoverChild] = nil, nil
hoverUpdate()
check(timerText.parent.alpha == 1 and hoverText.parent.alpha == 0,
    "leaving combat hover restores compact text without overlapping labels")
mouseover[child], mouseover[hoverChild] = true, true
timerText.parent.denied = true
hoverUpdate()
check(timerText.parent.alpha == 1 and hoverText.parent.alpha == 0,
    "a forbidden hover parent defers both sides of the swap without overlap or errors")
timerText.parent.denied = false
hoverUpdate()
check(timerText.parent.alpha == 0 and hoverText.parent.alpha == 1,
    "hover swapping resumes after frame access returns")
mouseover[child], mouseover[hoverChild] = nil, nil
hoverUpdate()
combat = false
aurasSecret = true
profile.font_size = 17
ticker()
check(child.duration[1].SetFontArgs[2] == 10 and BuffTimersNativeDB.enabled,
    "aura restrictions after combat defer native reconfiguration")
check(not modules.NativeAuras:SetNativeEnabled(false) and BuffTimersNativeDB.enabled,
    "a restricted out-of-combat toggle cannot mutate the native renderer")
aurasSecret = false
ticker()
check(child.duration[1].SetFontArgs[2] == 17, "deferred configuration resumes once aura access returns")
profile.font_size = 10
ticker()
for _, sample in ipairs({ { 6300, "01:45:00" }, { 3600, "01:00:00" }, { 3599.9, "59:59" },
    { 60, "01:00" }, { 59, "59s" }, { 4.9, "4.9s" } }) do
    check(display(child, hoverChild, sample[1], true) == sample[2], "hover sample " .. sample[1])
end
check(display(child, hoverChild, 6300, false) == "105m", "leaving hover reveals the live compact timer")
check(display(child, hoverChild, 7200, true) == "02:00:00"
    and display(root.children[2], hoverRoot.children[2], 300, false) == "5m",
    "a refreshed hovered buff changes immediately while another buff keeps compact text")
combat = true
profile.font_size = 18
ticker()
check(toggle.disabled(), "native options toggle is disabled in combat")
toggle.set(nil, false)
check(root.enabled and hoverRoot.enabled and BuffTimersNativeDB.enabled and child.duration[1].SetFontArgs[2] == 10,
    "combat ticks and commands defer configuration without touching adopted objects")
legacy:SetAlpha(secret)
check(legacy.alpha == 0, "original art stays suppressed during combat")
combat = false
ticker()
check(child.duration[1].SetFontArgs[2] == 18, "profile changes apply after combat")
check(hoverChild.duration[1].SetFontArgs[2] == 18, "hover label follows the updated timer font")
showDurations = false
ticker()
check(child.duration[1] == timerText and timerText.shown[1] == false, "duration CVar hides numbers while retaining the native warning binding")
child.seconds = 30.25
combat = true
hoverUpdate()
check(math.abs(child.icon.alpha - 0.3) < 0.000001, "expiration warning continues in combat with timer numbers hidden")
child.seconds = nil
combat = false
check(not hoverRoot.enabled and not hoverChild.duration[1], "duration CVar disables hover bindings too")
showDurations = true
ticker()
check(child.duration[1] ~= nil, "duration CVar restores native binding")
BuffFrame.AuraContainer.isHorizontal = false
BuffFrame.AuraContainer.addIconsToRight = true
BuffFrame.AuraContainer.addIconsToTop = true
BuffFrame.AuraContainer.iconStride = 3
BuffFrame.AuraContainer.iconScale = 1.5
ticker()
check(child.SetSizeArgs[1] == 60 and root.SetFlowLayoutMaximumLineSizeArgs[1] == 100
    and root.SetFlowLayoutAnchorPointArgs[1] == "BOTTOMLEFT" and root.SetScaleArgs[1] == 1.5,
    "vertical growth, stride and scale follow existing layout settings")
check(hoverRoot.SetFlowLayoutAnchorPointArgs[1] == "BOTTOMLEFT" and hoverRoot.SetScaleArgs[1] == 1.5,
    "hover overlay follows vertical layout and scale")
profile.detailed_time_on_hover = false
ticker()
check(root.enabled and not hoverRoot.enabled, "disabling detailed hover keeps compact native timers active")
check(timerText.parent.alpha == 1 and hoverText.parent.alpha == 0,
    "disabling hover resets timer opacity to compact only")
profile.detailed_time_on_hover = true
ticker()
check(hoverRoot.enabled and #containers == 2, "re-enabling hover reuses its native container")
local formats = uiOptions.args.time.args.formatGroup.args
local secondsOptions = uiOptions.args.time.args.secondsThresholdGroup.args
local formatCases = {
    { "m", false, 30, false, { { 4.99, "4s" }, { 59.9, "59s" }, { 61, "2m" },
        { 3599, "60m" }, { 6300, "105m" }, { 86399, "1440m" }, { 86400, "1d" }, { 86401, "1d" }, { 90000, "2d" } } },
    { "m", true, 30, true, { { 4.99, "4.9s" }, { 60, "1:00" }, { 61, "1:01" },
        { 1799.9, "29:59" }, { 1800, "30m" } } },
    { "m", true, 120, true, { { 6299, "104:59" }, { 6300, "105:00" }, { 7199, "119:59" }, { 7200, "120m" } } },
    { "hm", false, 30, true, { { 3599, "60m" }, { 3600, "1:00h" }, { 3600.1, "1:01h" },
        { 3659, "1:01h" }, { 3660, "1:01h" }, { 6300, "1:45h" }, { 6301, "1:46h" },
        { 7140, "1:59h" }, { 7140.1, "2:00h" }, { 7199, "2:00h" }, { 7200, "2:00h" },
        { 86399, "24:00h" }, { 86400, "1d" } } },
    { "hm", true, 120, true, { { 3599, "59:59" }, { 3600, "1:00:00" }, { 3659, "1:00:59" },
        { 6300, "1:45:00" }, { 7199, "1:59:59" }, { 7200, "2:00h" } } },
    { "hm", true, 60, false, { { 4.99, "4s" }, { 3599, "59:59" }, { 3600, "1:00h" } } },
    { "hm", true, 1, false, { { 59, "59s" }, { 60, "1m" }, { 61, "2m" }, { 3600, "1:00h" } } },
}
for _, case in ipairs(formatCases) do
    formats.timeFormat.set(nil, case[1])
    secondsOptions.showSeconds.set(nil, case[2])
    secondsOptions.secondsThreshold.set(nil, case[3])
    secondsOptions.showMilliseconds.set(nil, case[4])
    ticker()
    check(root.enabled and hoverRoot.enabled, "formatting options keep both native renderers active")
    local formatter = child.duration[2].textFormatter
    for _, sample in ipairs(case[5]) do
        check(formatter:FormatNumber(sample[1]) == sample[2],
            case[1] .. " seconds=" .. tostring(case[2]) .. " threshold=" .. case[3] .. ": " .. sample[1] .. " = " .. sample[2])
    end
    check(display(child, hoverChild, 6300, true) == "01:45:00", "detailed hover works with each format/seconds configuration")
    for _, seconds in ipairs({ 4.9, 5, 59 }) do
        check(display(child, hoverChild, seconds, true) == formatter:FormatNumber(seconds),
            "hover preserves short timer formatting at " .. seconds .. " seconds")
    end
end

-- Drive the remaining display options through their actual menu callbacks.
local colors = uiOptions.args.textGroup.args.colorGroup.args
colors.coloredText.set(nil, true)
ticker()
local curve = child.duration[2].textColor.curve
check(curve:Evaluate(59)[1] == 1 and curve:Evaluate(59)[2] == 0.1
    and curve:Evaluate(60)[2] > 0.8 and curve:Evaluate(600)[2] == 1,
    "colored timers select red, yellow and green bands natively")
check(colors.coloredText.desc() == "Use different colors based on remaining time",
    "color option describes native thresholds without the legacy-only restriction")
colors.yellowText.set(nil, true)
ticker()
curve = child.duration[2].textColor.curve
check(curve:Evaluate(0)[2] > 0.8 and curve:Evaluate(600)[1] > 0.99,
    "always-yellow overrides colored thresholds")
colors.coloredText.set(nil, false)
colors.yellowText.set(nil, false)
ticker()
check(child.duration[2].textColor.curve:Evaluate(59)[2] == 1,
    "disabling color overrides restores native white short timers")
local customization = uiOptions.args.textGroup.args.customizeTextGroup.args
customization.enableCustomizeText.set(nil, false)
ticker()
check(child.duration[1].SetFontObjectArgs[1] == GameFontNormalSmall
    and hoverChild.duration[1].SetFontObjectArgs[1] == GameFontNormalSmall,
    "disabling text customization restores both native font objects")
customization.enableCustomizeText.set(nil, true)
customization.verticalPosition.set(nil, -65)
local fonts = customization.fontGroup.args
fonts.font.set(nil, "alternate-font")
fonts.fontSize.set(nil, 22)
for _, outline in ipairs({ "", "OUTLINE", "THICKOUTLINE", "MONOCHROME" }) do
    fonts.fontOutline.set(nil, outline)
    ticker()
    local font = hoverChild.duration[1].SetFontArgs
    check(font[1] == "alternate-font.ttf" and font[2] == 22 and font[3] == (outline ~= "" and outline or nil)
        and hoverChild.duration[1].SetPointArgs[5] == -65,
        "font, size, vertical position and outline option " .. (outline ~= "" and outline or "None") .. " reach native hover text")
end
local savedProfile = profile
addon.db.profile = CopyTable(profile)
addon.db.profile.time_stamp = "m"
addon.db.profile.seconds = false
ticker()
check(root.enabled and toggle.get() and child.duration[2].textFormatter:FormatNumber(6300) == "105m",
    "switching profile tables updates formatting without changing the renderer preference")
addon.db.profile = savedProfile
combat = true
formats.timeFormat.set(nil, "hm")
secondsOptions.showSeconds.set(nil, true)
secondsOptions.secondsThreshold.set(nil, 120)
ticker()
check(root.enabled and child.duration[2].textFormatter:FormatNumber(6300) == "105m",
    "profile changes during combat leave the current native binding running")
combat = false
ticker()
check(child.duration[2].textFormatter:FormatNumber(6300) == "1:45:00", "format changes apply after combat")
gamepad = true
ticker()
check(not root.enabled and legacy.alpha == 1 and legacy.mouse, "unsupported gamepad navigation restores original rendering and input")
check(colors.coloredText.desc():find("Blizzard's colors", 1, true), "color option explains restrictions while the legacy renderer is active")
gamepad = false
ticker()
check(root.enabled and legacy.alpha == 0, "mouse/keyboard navigation reactivates existing native container")
loadedAddOns.BlizzBuffsFacade = true
ticker()
check(not root.enabled and legacy.alpha == 1 and legacy.mouse,
    "BlizzBuffsFacade keeps Blizzard's Masque-skinned buttons visible and clickable")
check(messages[#messages]:find("BlizzBuffsFacade", 1, true), "BlizzBuffsFacade fallback explains why the existing renderer is used")
loadedAddOns.BlizzBuffsFacade = nil
ticker()
check(root.enabled and legacy.alpha == 0, "native mode resumes when BlizzBuffsFacade is not loaded")
editing = true
ticker()
check(not root.enabled and legacy.alpha == 1, "Edit Mode restores Blizzard previews")
editing = false
ticker()
expanded = false
ticker()
check(not root.enabled and legacy.alpha == 1, "collapsed view uses original rendering")
expanded = true
ticker()
if #iconFrames > 0 then
    -- Reproduce a primary update error with a second, forbidden icon present.
    -- The original implementation then threw from Restore's per-icon Hide.
    local savedInfo = C_PaperDollInfo.GetTemporaryEnchantmentInfo
    C_PaperDollInfo.GetTemporaryEnchantmentInfo = function() error("simulated enchant metadata failure") end
    iconFrames[1].denied = true
    local messageCount = #messages
    combat = true
    ticker()
    check(not BuffTimersNativeDB.enabled and not modules.NativeAuras:IsNativeActive() and #messages == messageCount + 1,
        "an update failure disables the renderer before deferred cleanup and reports once")
    for _ = 1, 4 do ticker(); hoverUpdate() end
    legacy:SetAlpha(secret)
    check(#messages == messageCount + 1 and legacy.alpha == 0,
        "repeated restricted ticks do not rethrow cleanup errors or reveal duplicate original buffs")
    combat, aurasSecret = false, true
    ticker()
    check(legacy.alpha == 0 and root.enabled, "failed-renderer cleanup waits for post-combat aura restrictions")
    aurasSecret = false
    ticker()
    check(legacy.alpha == 1 and legacy.mouse and not root.enabled and not iconFrames[1].parent.shown[1],
        "deferred fallback restores originals and hides the icon host without touching the forbidden icon")
    ticker()
    check(#messages == messageCount + 1, "cleanup remains silent on subsequent ticks")
    C_PaperDollInfo.GetTemporaryEnchantmentInfo = savedInfo
    iconFrames[1].denied = false
    toggle.set(nil, true)
    check(root.enabled and legacy.alpha == 0, "native mode can be re-enabled after the failure is resolved")
end
toggle.set(nil, false)
check(not toggle.get() and nativeGroup.args.status.hidden() and nativeGroup.args.status.name() == "",
    "options toggle persists disabled state without redundant status text")
check(not root.enabled and legacy.alpha == 1 and legacy.mouse, "explicit opt-out restores originals")
check(addon.nativeOriginalsHidden == false and not visualDriver.shown,
    "opt-out clears hidden-originals flag and stops the visual driver")
for _, frame in ipairs(iconFrames) do check(not frame.parent.shown[1], "opting out hides independent enchant icons") end
check(BuffFrame.size[1] == 1072.5, "opt-out restores legacy host capacity for the active layout")
failFormatter = true
toggle.set(nil, true)
check(not root.enabled and not BuffTimersNativeDB.enabled and legacy.alpha == 1,
    "failed native formatter self-check disables mode without hiding original buffs")
failFormatter = false
failColorCurve = true
toggle.set(nil, true)
check(not root.enabled and not BuffTimersNativeDB.enabled and legacy.alpha == 1,
    "a client returning white instead of the configured yellow fails the native color check and restores originals")
failColorCurve = false
-- Reload the module with the given login state at load time and aura secrecy.
local function reload(loggedInAtLoad, secret)
    ticker, eventDriver, eventHandler = nil, nil, nil
    loggedIn, aurasSecret = loggedInAtLoad, secret
    dofile("NativeAuras.lua")
    initialize(modules.NativeAuras)
    loggedIn = true
    modules.NativeAuras:OnEnable()
end
-- /reload during a PvP match: auras are already secret on PLAYER_LOGIN.
BuffTimersNativeDB.enabled = true
local before = #containers
reload(false, true)
local reloadedRoot, reloadedHover = containers[before + 1], containers[before + 2]
check(reloadedRoot and reloadedRoot.enabled and reloadedHover and reloadedHover.enabled
    and modules.NativeAuras:IsNativeActive() and legacy.alpha == 0 and nativeGroup.args.status.hidden(),
    "a reload while auras are secret configures the containers created during addon loading")
local reloadedChild = reloadedRoot.children[1]
check(reloadedChild.icon and reloadedChild.SetSizeArgs[1] == (BuffFrame.AuraContainer.isHorizontal and 30 or 60)
    and reloadedChild.duration[2].textFormatter:FormatNumber(6300) == "1:45:00",
    "buttons created during addon loading receive the full profile configuration at login")
enterWorld()
profile.font_size = 23
ticker()
check(reloadedChild.duration[1].SetFontArgs[2] ~= 23 and modules.NativeAuras:IsNativeActive(),
    "after PLAYER_ENTERING_WORLD restricts those buttons, reconfiguration waits for aura access")
aurasSecret = false
ticker()
check(reloadedChild.duration[1].SetFontArgs[2] == 23, "deferred reconfiguration applies when aura access returns")
modules.NativeAuras:SetNativeEnabled(false)
-- A container created after login is restricted before addon code could
-- configure it, so secret auras still defer that setup.
BuffTimersNativeDB.enabled = true
before = #containers
reload(true, true)
check(#containers == before and not modules.NativeAuras:IsNativeActive() and legacy.alpha == 1
    and BuffTimersNativeDB.enabled and nativeGroup.args.status.name():find("resume", 1, true),
    "without containers from addon loading, secret auras defer setup without touching restricted buttons")
aurasSecret = false
ticker()
check(#containers == before + 2 and modules.NativeAuras:IsNativeActive() and legacy.alpha == 0,
    "setup completes once aura access returns")
modules.NativeAuras:SetNativeEnabled(false)
blinking.set(nil, false)
dofile("NativeAuras.lua")
modules.NativeAuras:OnEnable()
check(not BuffTimersNativeDB.enabled and not root.enabled and legacy.alpha == 1,
    "a saved disabled preference remains disabled after addon initialization")
check(not blinking.get(), "the disabled blinking preference survives addon initialization")
check(squareIcons.get() and squareIcons.disabled() and borderColor.get() == 0.1,
    "square icons stay saved and are unavailable without the replacement renderer")
-- A supported interface number is not enough if a client lacks required APIs.
C_StringUtil.CreateNumericRuleFormatter = nil
ticker = nil
BuffTimersNativeDB.enabled = true
dofile("NativeAuras.lua")
modules.NativeAuras:OnEnable()
check(toggle.disabled() and not nativeGroup.args.status.hidden() and nativeGroup.args.status.name():find("unavailable", 1, true),
    "options disable native control and explain missing APIs")
toggle.set(nil, true)
check(not ticker and not root.enabled and legacy.alpha == 1 and legacy.mouse,
    "missing native APIs leave original rendering and input untouched")
modules.NativeAuras = nil
check(nativeGroup.hidden(), "native options are hidden when the client has no native renderer module")
originalPrint("PASS native lifecycle replay; combat renderer still requires in-game verification")
