-- Retail/Forever opt-out native buff renderer. The other clients keep the existing
-- hooks. Do not read aura identities/times or enumerate native frames in combat.
local _, _, _, interface = GetBuildInfo()
-- Retail Midnight from 12.1.5 onward (any 12.x patch) and Forever. Native API
-- availability is still checked at runtime before the renderer is enabled.
local isRetail = interface >= 120105 and interface < 130000
if interface ~= 16001 and not isRetail then return end

local BuffTimers = LibStub("AceAddon-3.0"):GetAddon("BuffTimers")
local Native = BuffTimers:NewModule("NativeAuras")
local root, hoverRoot, enchantHost, current, applied, active, timer, hoverDriver
local originalsHidden = false
local available = false
local buttons = {}
local warningButtons = {}
local enchantIcons = {}
-- Per weapon slot. The native container shows one enchant per slot (imbues win),
-- so further enchants on the same weapon (Forever: an imbue plus an oil) are
-- drawn in addon-owned cells. The native cell is widened to make room for them.
local enchantSlots = {}
local suppressingAlpha = false
local bbfEntries = setmetatable({}, { __mode = "k" })
local bbfActive, bbfBusy, bbfHooked = false, false, false
local hasVisibleExtraEnchants = false
local hoverActive = false
local hoverDriverShown = nil
local RestoreBBF, RefreshBBF, SafeRefresh
-- Warning flashes and the hover swap are refreshed this often instead of on every
-- rendered frame: each refresh walks every buff button.
local VISUAL_INTERVAL = 1 / 30
local sinceVisuals = VISUAL_INTERVAL
-- Share of the icon texture that the rim drawn into Blizzard's icons takes up on
-- each side, including its rounded corners.
local ICON_RIM = 0.1
local DEFAULT_BORDER_COLOR = { 0.37, 0.3, 0.3 }
local ENCHANT_BORDER_COLOR = { 0.6, 0.1, 0.6 }
local appliedValues = {}
local PROFILE_SIGNATURE_KEYS = {
    "time_stamp", "seconds", "seconds_threshold", "milliseconds",
    "yellow_text", "colored_text", "customize_text", "detailed_time_on_hover",
    "font", "font_size", "font_outline", "vertical_position",
}
local LAYOUT_SIGNATURE_KEYS = {
    "isHorizontal", "addIconsToRight", "addIconsToTop",
    "iconStride", "iconPadding", "iconScale",
}
BuffTimers.nativeOriginalsHidden = false

local function NeedsVisualDriver()
    if not active or not current then return false end
    if bbfActive then return true end
    if current.blink then return true end
    if current.profile.detailed_time_on_hover and current.showDurations then return true end
    return hasVisibleExtraEnchants
end

local function SyncVisualDriver()
    if not hoverDriver then return end
    local needed = NeedsVisualDriver()
    if needed == hoverDriverShown then return end
    hoverDriverShown = needed
    if needed then
        sinceVisuals = VISUAL_INTERVAL
        if hoverDriver.Show then hoverDriver:Show() end
    else
        if hoverDriver.Hide then hoverDriver:Hide() end
    end
end

local function BBFHost()
    local host = BBF and BBF.auraHosts and BBF.auraHosts.playerBuffs
    local container = host and host.buffs
    return host and host.frame == BuffFrame and container and container.bbfStyles
        and container.GetAuraGroupFrameCount and container.GetAuraGroupFrame and host or nil
end

-- BBF replaces Blizzard's player DebuffFrame buttons with a second native host.
-- Without BBF the existing renderer formats those debuffs, so format BBF's too.
local function BBFDebuffHost()
    local host = BBF and BBF.auraHosts and BBF.auraHosts.playerDebuffs
    local container = host and host.debuffs
    return host and DebuffFrame and host.frame == DebuffFrame and container and container.bbfStyles
        and container.GetAuraGroupFrameCount and container.GetAuraGroupFrame and host or nil
end

-- Failure cases: unsupported profiles silently losing features; private/debuff
-- anchors being hidden; incorrect growth/stride/scale; stale cached durations;
-- restricted frame access in combat; profile changes during combat; and errors
-- leaving invisible original buttons after setup. Native mode is explicit and
-- rolls back to the existing renderer when its supported configuration changes.
local function Message(text)
    print("BuffTimers: " .. text)
end

local function CanAccess(object)
    local allowed = object:CanBeAccessedInContext()
    -- Security accessors may themselves return a secret. Never branch on it.
    return not (issecretvalue and issecretvalue(allowed)) and allowed
end

local function Secret(value)
    return issecretvalue and issecretvalue(value)
end

local function AurasSecret()
    return C_Secrets and C_Secrets.ShouldAurasBeSecret and C_Secrets.ShouldAurasBeSecret()
end

local function AddOnLoaded(name)
    return C_AddOns and C_AddOns.IsAddOnLoaded and C_AddOns.IsAddOnLoaded(name)
end

local function ResetAlpha(regions)
    for _, region in ipairs(regions) do
        if CanAccess(region) then region:SetAlpha(1) end
    end
end

local function InitializeSavedVariables()
    BuffTimersNativeDB = BuffTimersNativeDB or {}
    if BuffTimersNativeDB.enabled == nil then BuffTimersNativeDB.enabled = true end
end

-- AuraContainerUtil.ApplyAccessRestrictions restricts buttons created before
-- PLAYER_LOGIN only at the first PLAYER_ENTERING_WORLD. Until then they can be
-- configured even if auras are already secret, for example after a /reload
-- during a PvP match. Every native object configuration touches must still
-- report access; BBF-owned buttons are never configured this way.
local function NativeObjectsAccessible()
    if not root or BBFHost() or not CanAccess(root) then return false end
    if (hoverRoot and not CanAccess(hoverRoot)) or (enchantHost and not CanAccess(enchantHost)) then return false end
    for _, entry in ipairs(buttons) do
        if not (CanAccess(entry.button) and CanAccess(entry.textFrame) and CanAccess(entry.text)
            and CanAccess(entry.icon) and (not entry.cell or CanAccess(entry.cell))
            and (not entry.image or CanAccess(entry.image))
            and (not entry.square or CanAccess(entry.square[1]))
            and (not entry.rounded or CanAccess(entry.rounded))) then
            return false
        end
    end
    return true
end

local function ConfigurationRestricted()
    if InCombatLockdown() then return true end
    return AurasSecret() and not NativeObjectsAccessible()
end

local function SetOriginalsVisible(visible)
    for _, button in ipairs(BuffFrame.auraFrames) do
        if not button.isAuraAnchor then
            button:SetAlpha(visible and 1 or 0)
            button:EnableMouse(visible)
        end
    end
end

local function ResizeHost(capacity)
    -- BuffFrame's fixed-capacity sizing, including space for all three native
    -- enchant slots. Never derive host dimensions from a secret visible count.
    local layout = BuffFrame.AuraContainer
    local horizontal, stride = layout.isHorizontal, layout.iconStride or 1
    local width, height = horizontal and 30 or 60, horizontal and 40 or 30
    local lines, padding = math.ceil(capacity / stride), layout.iconPadding or 0
    width = (width + padding) * (horizontal and stride or lines)
    height = (height + padding) * (horizontal and lines or stride)
    local collapse = BuffFrame.CollapseAndExpandButton
    if collapse then
        if horizontal then width = width + collapse:GetWidth()
        else height = height + collapse:GetHeight() end
    end
    local scale = layout.iconScale or 1
    BuffFrame:SetSize(width * scale, height * scale)
end

local function Restore()
    -- Stop addon-driven work first, even if native cleanup must wait. Keep the
    -- separate originalsHidden flag until the original display is restored.
    active = false
    hasVisibleExtraEnchants = false
    hoverActive = false
    SyncVisualDriver()
    if ConfigurationRestricted() then return end
    if RestoreBBF then RestoreBBF() end
    if (root and not CanAccess(root)) or (hoverRoot and not CanAccess(hoverRoot))
        or (enchantHost and not CanAccess(enchantHost)) then return end
    if root then
        root:SetEnabled(false)
        root:Hide()
    end
    if hoverRoot then
        hoverRoot:SetEnabled(false)
        hoverRoot:Hide()
    end
    -- This parent has no anchors into native aura objects. Hiding it needs no
    -- calls on the individual enchant frames, which may have become forbidden.
    if enchantHost then enchantHost:Hide() end
    for i = 1, #enchantIcons do
        enchantIcons[i].appliedShown = nil
        enchantIcons[i].appliedTexture = nil
    end
    for _, state in pairs(enchantSlots) do
        local extras = state.extras
        for i = 1, #extras do
            local extra = extras[i]
            extra.visible = false
            extra.shown = nil
            extra.appliedTexture = nil
            extra.appliedCharges = nil
        end
    end
    if originalsHidden then
        originalsHidden = false
        BuffTimers.nativeOriginalsHidden = false
        SetOriginalsVisible(true)
        if not BBFHost() then ResizeHost(BuffFrame.maxAuras) end
    end
end

local function MakeFormatter(profile)
    local rounding = Enum.NumericRuleFormatRounding
    local hourMode = profile.time_stamp == "hm"
    local secondsBefore = profile.seconds and (profile.seconds_threshold or 30) * 60 or 0
    local thresholds, seen = {}, {}
    -- All branching here uses public profile settings and fixed breakpoints.
    -- The native formatter selects the actual rule from secret remaining time.
    for _, threshold in ipairs({ 0, 5, 60, 3600, secondsBefore, 86400 }) do
        if not seen[threshold] then
            thresholds[#thresholds + 1] = threshold
            seen[threshold] = true
        end
    end
    table.sort(thresholds)
    local rules = {}
    for _, threshold in ipairs(thresholds) do
        local rule = { threshold = threshold }
        if threshold >= 86400 then
            -- Preserve the existing day policy, based on completed hours.
            rule.step, rule.rounding = 3600, rounding.Down
            rule.format = "%dd"
            rule.components = { { div = 86400, step = 1, rounding = rounding.Up } }
        elseif threshold < 60 then
            local tenths = profile.milliseconds and threshold < 5
            rule.format = tenths and "%.1fs" or "%ds"
            rule.step, rule.rounding = tenths and 0.1 or 1, rounding.Down
        elseif threshold < secondsBefore then
            if hourMode and threshold >= 3600 then
                rule.format = "%d:%02d:%02d"
                rule.components = {
                    { div = 3600, step = 1, rounding = rounding.Down },
                    { div = 60, mod = 60, step = 1, rounding = rounding.Down },
                    { mod = 60, step = 1, rounding = rounding.Down },
                }
            else
                rule.format = "%d:%02d"
                rule.components = {
                    { div = 60, step = 1, rounding = rounding.Down },
                    { mod = 60, step = 1, rounding = rounding.Down },
                }
            end
        elseif hourMode and threshold >= 3600 then
            -- Round the whole input before splitting hours/minutes so :60 can
            -- never appear when the rounded minute carries into the next hour.
            rule.step, rule.rounding = 60, rounding.Up
            rule.format = "%d:%02dh"
            rule.components = {
                { div = 3600, step = 1, rounding = rounding.Down },
                { div = 60, mod = 60, step = 1, rounding = rounding.Down },
            }
        else
            rule.format = "%dm"
            rule.components = { { div = 60, step = 1, rounding = rounding.Up } }
        end
        rules[#rules + 1] = rule
    end
    local f = C_StringUtil.CreateNumericRuleFormatter()
    f:SetBreakpoints(rules)
    -- Exercise the real native formatter with public values before adopting it.
    local showSeconds = 6300 < secondsBefore
    local expected = showSeconds and (hourMode and "1:45:00" or "105:00") or (hourMode and "1:45h" or "105m")
    local nextExpected = showSeconds and (hourMode and "1:45:01" or "105:01") or (hourMode and "1:46h" or "106m")
    assert(f:FormatNumber(6300) == expected and f:FormatNumber(6301) == nextExpected,
        "native timer formatter failed its checks")
    return f
end

local function MakeColorCurve(profile, blinking)
    local curve = C_CurveUtil.CreateColorCurve()
    curve:SetType(Enum.LuaCurveType.Step)
    local yellow = { 0.99999779462814, 0.81960606575012, 0 }
    local short = profile.yellow_text and yellow or (profile.colored_text and { 1, 0.1, 0.1 } or { 1, 1, 1 })
    local function point(seconds, color, alpha)
        curve:AddPoint(seconds, CreateColor(color[1], color[2], color[3], alpha))
    end
    -- Keep the established step-based RGB policy. Sample only the warning alpha
    -- at 8 Hz using public constants; interpolation must not change text colors.
    -- The opaque zero point, 247 warning samples and at most three boundaries
    -- fit the 256-point cap. The native binding still evaluates live remaining
    -- time, including refreshes.
    -- Permanent auras have no remaining time, so their binding samples zero.
    -- Keep that point opaque: an in-place refresh of a permanent aura sets the
    -- warning clock with clearIfZero=false (ApplyDurationCooldown in Update mode),
    -- so it stays shown and UpdateWarnings would copy this alpha to the icon.
    point(0, short, 1)
    if blinking then
        for sample = 1, 247 do
            local seconds = sample / 8
            point(seconds, short, 0.65 + 0.35 * math.cos((31 - seconds) * math.pi / 0.75))
        end
    end
    point(31, short, 1)
    point(60, yellow, 1)
    if profile.colored_text and not profile.yellow_text then
        point(600, { 0.1, 1, 0.1 }, 1)
    end
    -- Validate the actual client implementation with public inputs, rather than
    -- relying only on the local curve simulation for color/alpha compatibility.
    -- The API does not promise double-precision color round-trips. Permit one
    -- 8-bit channel step, including alpha (0.3 is not exactly representable).
    local tolerance = 1 / 255 + 0.000001
    local function verify(seconds, expected, alpha)
        local r, g, b, a = curve:EvaluateUnpacked(seconds)
        assert(math.abs(r - expected[1]) <= tolerance and math.abs(g - expected[2]) <= tolerance
            and math.abs(b - expected[3]) <= tolerance and math.abs(a - alpha) <= tolerance,
            ("native timer color curve failed its checks at %.2fs (RGBA %.6f, %.6f, %.6f, %.6f)")
                :format(seconds, r, g, b, a))
    end
    verify(6300, profile.colored_text and not profile.yellow_text and { 0.1, 1, 0.1 } or yellow, 1)
    verify(31, short, 1)
    verify(30.25, short, blinking and 0.3 or 1)
    verify(0, short, 1)
    return curve
end

local function MakeHoverFormatter(profile)
    local down = Enum.NumericRuleFormatRounding.Down
    local f = C_StringUtil.CreateNumericRuleFormatter()
    f:SetBreakpoints({
        { threshold = 0, format = profile.milliseconds and "%.1fs" or "%ds",
            step = profile.milliseconds and 0.1 or 1, rounding = down },
        { threshold = 5, format = "%ds", step = 1, rounding = down },
        { threshold = 60, format = "%02d:%02d", components = {
            { div = 60, step = 1, rounding = down },
            { mod = 60, step = 1, rounding = down },
        } },
        { threshold = 3600, format = "%02d:%02d:%02d", components = {
            { div = 3600, step = 1, rounding = down },
            { div = 60, mod = 60, step = 1, rounding = down },
            { mod = 60, step = 1, rounding = down },
        } },
    })
    assert(f:FormatNumber(59) == "59s" and f:FormatNumber(60) == "01:00"
        and f:FormatNumber(6300) == "01:45:00", "native detailed hover formatter failed its checks")
    return f
end

-- BetterBlizzFrames owns native player aura containers on Retail and Forever.
-- Adapt their timer channels instead of creating another competing buff grid.
local function ConfigureBBFButton(button, style)
    if not button.bbfTimer or not style then return end
    local entry = bbfEntries[button]
    if entry and entry.config == current then return end
    if not entry then
        entry = { button = button, text = button.bbfTimer, art = {} }
        entry.compact = button.bbfTextLayer or button.bbfTimer:GetParent()
        -- BBF deliberately clears its ordinary imbue cooldown when swipes are
        -- disabled. Use a separate clock for that public duration binding.
        entry.duration = button.bbfDuration
        entry.binding = button.bbfBinding
        entry.cooldown = not entry.binding and button.bbfCooldown or nil
        if not entry.cooldown then
            entry.cooldown = CreateFrame("Cooldown", nil, button,
                "DisableUntrustedScriptsTemplate,DisableUntrustedLayoutScriptsTemplate")
            entry.cooldown:SetAllPoints(button.bbfIcon or button)
            entry.cooldown:SetDrawSwipe(false)
            entry.cooldown:SetDrawEdge(false)
            entry.cooldown:SetDrawBling(false)
            entry.ownsCooldown = true
        end
        entry.oldFormatter = entry.cooldown:GetCountdownFormatter()
        entry.oldHideNumbers = entry.cooldown:GetHideCountdownNumbers()
        entry.hoverText = entry.cooldown:GetCountdownFontString()
        entry.hit = CreateFrame("Frame", nil, BuffFrame, "DisableUntrustedLayoutScriptsTemplate")
        entry.hit:SetAllPoints(button)
        bbfEntries[button] = entry
    end
    entry.art = {}
    for _, key in ipairs({ "bbfIcon", "bbfEnchantIcon", "bbfCount", "bbfBorder" }) do
        if button[key] then entry.art[#entry.art + 1] = button[key] end
    end
    entry.managed, entry.style = true, style
    local profile, text, cooldown = current.profile, entry.text, entry.cooldown
    if profile.customize_text then
        local outline = profile.font_outline
        if outline == "THICK" then outline = "THICKOUTLINE" end
        text:SetFont(BuffTimersLibSharedMedia:Fetch("font", profile.font), profile.font_size,
            outline ~= "" and outline or nil)
        text:ClearAllPoints()
        text:SetPoint("BOTTOM", button, "TOP", 0, profile.vertical_position)
    end
    entry.compact:SetAlpha(1)
    text:SetShown(current.showDurations and style.showTimerText ~= false)
    if button.bbfBinding then
        button.bbfBinding:SetFormatter(current.formatter)
        button.bbfBinding:SetTextColorCurve(current.color, Enum.DurationTextBindingProperty.RemainingDuration)
    else
        button:SetDurationText(text, { textFormatter = current.formatter,
            textColor = { curve = current.color, property = Enum.DurationTextBindingProperty.RemainingDuration } })
        button:SetDurationCooldown(cooldown)
    end
    cooldown:SetMinimumCountdownDuration(0)
    cooldown:SetCountdownFormatter(current.hoverFormatter or current.formatter)
    cooldown:SetHideCountdownNumbers(not (profile.detailed_time_on_hover and current.showDurations
        and style.showTimerText ~= false))
    -- BBF keeps its optional swipe and skin; only the native countdown text is
    -- used for detailed hover. No aura identity or remaining-time read is needed.
    local hoverText = entry.hoverText
    hoverText:SetFont(text:GetFont())
    hoverText:ClearAllPoints()
    -- GetPoint can return secret layout values (or no anchor). Anchor to the
    -- existing label itself, using only public arguments, instead of copying it.
    hoverText:SetPoint("CENTER", text, "CENTER", 0, 0)
    hoverText:SetDrawLayer("OVERLAY", 7)
    hoverText:SetAlpha(0)
    entry.config = current
end

local function RefreshBBFImbues()
    if not bbfActive or not current then return end
    local host = BBFHost()
    local imbueButtons = host and host.imbueHolder and host.imbueHolder.bbfButtons
    if not imbueButtons then return end
    for i = 1, #imbueButtons do
        local button = imbueButtons[i]
        if CanAccess(button) then ConfigureBBFButton(button, host.enchantStyle) end
    end
end

local function HookBBFContainer(container, host)
    if not container or container.buffTimersHooked then return end
    container.buffTimersHooked = true
    for _, method in ipairs({ "AddAuraGroup", "AddItemEnchantment" }) do
        local original = container[method]
        local enchantment = method == "AddItemEnchantment"
        if original then
            container[method] = function(self, key, filterOrOptions, groupOptions)
                local options = CopyTable((enchantment and filterOrOptions or groupOptions) or {})
                local initialize = options.initializeFrame
                options.initializeFrame = function(button)
                    if initialize then initialize(button) end
                    -- Blizzard permits initialization before restricting the new
                    -- button, including buttons allocated while auras are secret.
                    if available and bbfActive and BuffTimersNativeDB.enabled then
                        ConfigureBBFButton(button, enchantment and host.enchantStyle
                            or self.bbfStyles and self.bbfStyles[key])
                    end
                end
                if enchantment then return original(self, key, options) end
                return original(self, key, filterOrOptions, options)
            end
        end
    end
end

RestoreBBF = function()
    local hasManaged = bbfActive
    for _, entry in pairs(bbfEntries) do if entry.managed then hasManaged = true; break end end
    if not hasManaged then return end
    bbfActive = false
    bbfBusy = true
    local pending = false
    for button, entry in pairs(bbfEntries) do
        local accessible = CanAccess(button) and CanAccess(entry.text) and CanAccess(entry.compact)
            and CanAccess(entry.hoverText) and CanAccess(entry.cooldown)
        for _, region in ipairs(entry.art) do if not CanAccess(region) then accessible = false end end
        if entry.managed and accessible then
            entry.compact:SetAlpha(1)
            entry.hoverText:SetAlpha(0)
            entry.cooldown:SetHideCountdownNumbers(entry.oldHideNumbers)
            entry.cooldown:SetCountdownFormatter(entry.oldFormatter)
            if entry.ownsCooldown then
                if not entry.binding then button:ClearDurationCooldown() end
                entry.cooldown:Hide()
            end
            if button.bbfBinding then
                button.bbfBinding:SetFormatter(AuraContainerInbound.GetDefaultAuraDurationFormatter())
                button.bbfBinding:SetTextColorCurve(entry.style.durationCurve, Enum.DurationTextBindingProperty.RemainingDuration)
            else
                button:SetDurationText(entry.text, { textColor = {
                    curve = entry.style.durationCurve, property = Enum.DurationTextBindingProperty.RemainingDuration } })
            end
            -- Force BBF's own style pass to restore its timer color binding.
            button.bbfDurationCurve = nil
            ResetAlpha(entry.art)
            entry.managed, entry.config = false, nil
        elseif entry.managed then
            pending = true
        end
    end
    if pending then bbfBusy = false; return end
    local ok, reason = pcall(function()
        if BBF and BBF.RestyleAuraButtons then BBF.RestyleAuraButtons(true) end
        if BBF and BBF.RefreshPlayerAuraFrames then BBF.RefreshPlayerAuraFrames() end
    end)
    bbfBusy = false
    if not ok then error(reason) end
end

RefreshBBF = function()
    local host = BBFHost()
    if not host or not current or not BuffTimersNativeDB.enabled then return end
    bbfActive = true
    local seen = {}
    local function configureContainers(auraHost, keys)
        for _, key in ipairs(keys) do
            local container = auraHost[key]
            if container and not seen[container] and container.bbfStyles then
                seen[container] = true
                HookBBFContainer(container, auraHost)
                for group, style in pairs(container.bbfStyles) do
                    for i = 1, container:GetAuraGroupFrameCount(group) do
                        local button = container:GetAuraGroupFrame(group, i)
                        if button and CanAccess(button) then ConfigureBBFButton(button, style) end
                    end
                end
            end
        end
    end
    configureContainers(host, { "buffs", "blockTop", "blockBottom", "filtered" })
    local debuffHost = BBFDebuffHost()
    if debuffHost then configureContainers(debuffHost, { "debuffs", "blockTop", "blockBottom" }) end
    for _, button in ipairs(host.enchantButtons or {}) do
        if CanAccess(button) then ConfigureBBFButton(button, host.enchantStyle) end
    end
    for _, button in ipairs(host.imbueHolder and host.imbueHolder.bbfButtons or {}) do
        if CanAccess(button) then ConfigureBBFButton(button, host.enchantStyle) end
    end
end

local function HookBBF()
    if bbfHooked or not BBF or not BBF.RestyleAuraButtons then return end
    bbfHooked = true
    local function restyled()
        if bbfBusy or not available or not BuffTimersNativeDB.enabled or not BBFHost() then return end
        if not bbfActive then
            if not ConfigurationRestricted() then SafeRefresh() end
            return
        end
        for _, entry in pairs(bbfEntries) do entry.config = nil end
        if ConfigurationRestricted() then RefreshBBFImbues() else RefreshBBF() end
    end
    for _, method in ipairs({ "RestyleAuraButtons", "RefreshPlayerAuraFrames", "HookPlayerAndTargetAuras", "AnchorPlayerAuraContainer" }) do
        if BBF[method] then hooksecurefunc(BBF, method, restyled) end
    end
end

local function UpdateBBFVisuals()
    if not bbfActive or not active or not current then return end
    -- These are BBF's ordinary weapon-enchant cells, not private aura buttons.
    -- New imbues can appear in combat; configure them without aura enumeration.
    RefreshBBFImbues()
    local blink = current.blink
    local showHover = current.profile.detailed_time_on_hover and current.showDurations
    for _, entry in pairs(bbfEntries) do
        local text, hover, cooldown = entry.text, entry.hoverText, entry.cooldown
        if entry.managed and CanAccess(text) and CanAccess(entry.compact) and CanAccess(hover)
            and CanAccess(cooldown) and CanAccess(entry.hit) then
            if entry.binding then
                entry.binding:SetEnabled(true)
                cooldown:SetCooldownFromDurationObject(entry.duration, true)
            end
            local wantHover = showHover and entry.style.showTimerText ~= false
            if blink or wantHover then
                local r, g, b, a = text:GetTextColor()
                if blink then
                    local timed = cooldown:IsShown()
                    local art = entry.art
                    for i = 1, #art do
                        local region = art[i]
                        if CanAccess(region) then region:SetAlphaFromBoolean(timed, a, 1) end
                    end
                end
                if wantHover then
                    hover:SetTextColor(r, g, b, a)
                    local over = entry.hit:IsMouseOver()
                    entry.compact:SetAlphaFromBoolean(over, 0, 1)
                    hover:SetAlphaFromBoolean(over, 1, 0)
                    entry.hoverShown = true
                elseif entry.hoverShown then
                    entry.compact:SetAlpha(1)
                    hover:SetAlpha(0)
                    entry.hoverShown = false
                end
            elseif entry.hoverShown then
                entry.compact:SetAlpha(1)
                hover:SetAlpha(0)
                entry.hoverShown = false
            end
        end
    end
end

-- Size of a native enchant cell holding `count` enchants, along the flow axis.
local function EnchantSpanSize(count)
    local extra = (count or 1) - 1
    return current.width + math.abs(current.stepX) * extra, current.height + math.abs(current.stepY) * extra
end

local function EnchantLayout()
    -- No fixed element size: each native enchant cell is sized to its enchants.
    local padding = current.padding
    return { elementSpacing = padding, lineSpacing = padding, groupSpacing = padding }
end

local function StyleTimerText(text, base, icon)
    local config = current
    text:ClearAllPoints()
    if config.profile.customize_text then
        local profile = config.profile
        local outline = profile.font_outline
        if outline == "THICK" then outline = "THICKOUTLINE" end
        text:SetFont(BuffTimersLibSharedMedia:Fetch("font", profile.font), profile.font_size,
            outline ~= "" and outline or nil)
        text:SetPoint("BOTTOM", base, "TOP", 0, profile.vertical_position)
    else
        text:SetFontObject(GameFontNormalSmall)
        text:SetPoint(config.durationPoint, icon, config.durationRelativePoint,
            config.inwardX * 3 * config.borderLine, config.inwardY * 3 * config.borderLine)
    end
end

-- Square icons have a colored line between two black ones, drawn as three solid
-- squares behind the icon, from the outside in. They stay put while an expiring
-- icon flashes, which then fades to black inside its border.
local function CreateSquareBorder(parent)
    local square = {}
    for i = 1, 3 do
        square[i] = parent:CreateTexture(nil, "BACKGROUND", nil, i - 8)
        square[i]:Hide()
    end
    return square
end

-- Blizzard's border for temporary weapon enchants, for icons that are not square.
local function CreateEnchantBorder(parent, icon)
    local rounded = parent:CreateTexture(nil, "OVERLAY")
    rounded:SetTexture("Interface\\Buttons\\UI-TempEnchant-Border")
    rounded:SetSize(32, 32)
    rounded:SetPoint("CENTER", icon, "CENTER")
    return rounded
end

-- icon holds the place, image is the texture that is drawn there (the same one,
-- except for weapon enchants). Blizzard's renderer only calls SetTexture on aura
-- icons, so the crop stays in place when an icon changes, also in combat.
local function StyleIcon(icon, base, image, square, rounded)
    local config = current
    local line = config.borderLine
    icon:ClearAllPoints()
    -- The outer line is just outside the icon's cell, the other two are inside.
    icon:SetSize(30 - 4 * line, 30 - 4 * line)
    icon:SetPoint(config.iconPoint, base, config.iconPoint, config.inwardX * 2 * line, config.inwardY * 2 * line)
    if not square then return end
    local rim = line > 0 and ICON_RIM or 0
    image:SetTexCoord(rim, 1 - rim, rim, 1 - rim)
    local color = rounded and ENCHANT_BORDER_COLOR or config.borderColor
    for i, texture in ipairs(square) do
        local offset = line * (4 - i)
        texture:SetPoint("TOPLEFT", icon, "TOPLEFT", -offset, offset)
        texture:SetPoint("BOTTOMRIGHT", icon, "BOTTOMRIGHT", offset, -offset)
        if i == 2 then
            texture:SetColorTexture(color[1], color[2], color[3])
        else
            texture:SetColorTexture(0, 0, 0)
        end
        texture:SetShown(line > 0)
    end
    if rounded then rounded:SetShown(line == 0) end
end

local function Configure(entry)
    local config, button, icon, text = current, entry.button, entry.icon, entry.text
    -- Enchant buttons can span several cells; their own art uses the first one.
    local base = entry.cell or button
    entry.textFrame:SetAlpha(entry.hover and 0 or 1)
    if entry.cell then
        entry.cell:SetSize(config.width, config.height)
        entry.cell:ClearAllPoints()
        entry.cell:SetPoint(config.cellPoint, button, config.cellPoint)
    end
    button:SetSize(EnchantSpanSize(entry.state and entry.state.span))
    StyleIcon(icon, base, entry.image or icon, entry.square, entry.rounded)
    StyleTimerText(text, base, icon)
    if not entry.hover or (config.showDurations and config.profile.detailed_time_on_hover) then
        -- Keep the compact binding alive when timer numbers are hidden: its
        -- native color alpha also drives expiration flashing for the icon.
        text:SetShown(config.showDurations)
        button:SetDurationText(text, {
            textFormatter = entry.hover and config.hoverFormatter or config.formatter,
            textColor = { curve = config.color, property = Enum.DurationTextBindingProperty.RemainingDuration },
        })
    else
        button:ClearDurationText()
        text:Hide()
    end
end

local function EnchantSlotState(enchant)
    if not (enchant and C_Item and C_Item.GetWeaponEnchantInfo and C_PaperDollInfo
        and C_PaperDollInfo.GetTemporaryEnchantmentInfo and AuraContainerItemEnchantmentToInventorySlot
        and Enum.WeaponSlot) then
        return nil
    end
    local state = enchantSlots[enchant]
    if not state then
        local weaponSlots = {
            [AuraContainerItemEnchantmentSlot.MainHand] = Enum.WeaponSlot.MainHand,
            [AuraContainerItemEnchantmentSlot.OffHand] = Enum.WeaponSlot.OffHand,
            [AuraContainerItemEnchantmentSlot.Ranged] = Enum.WeaponSlot.Ranged,
        }
        -- span: cells the native buttons currently occupy; want: cells needed.
        state = { span = 1, want = 1, entries = {}, extras = {},
            inventorySlot = AuraContainerItemEnchantmentToInventorySlot[enchant], weaponSlot = weaponSlots[enchant] }
        enchantSlots[enchant] = state
    end
    return state
end

local function InitializeButton(button, enchant, hover, container)
    local icon = button:CreateTexture(nil, "BACKGROUND")
    local warningArt = {}
    local state = EnchantSlotState(enchant)
    local cell, image, square, rounded
    if state then
        -- The first cell of a native enchant button that may be widened.
        cell = CreateFrame("Frame", nil, button,
            "DisableUntrustedScriptsTemplate,DisableUntrustedLayoutScriptsTemplate")
    end
    if not hover then
        if state then
            -- Keep this icon addon-owned: fixed enchant information is public,
            -- while adopted native aura regions become inaccessible in combat.
            -- Anchoring to the native icon proxy follows its secret layout
            -- without querying coordinates, visibility or aura identities.
            if not enchantHost then enchantHost = CreateFrame("Frame", nil, BuffFrame) end
            local frame = CreateFrame("Frame", nil, enchantHost, "DisableUntrustedLayoutScriptsTemplate")
            frame:SetAllPoints(icon)
            frame:SetFrameLevel(container:GetFrameLevel())
            image = frame:CreateTexture(nil, "ARTWORK")
            warningArt[#warningArt + 1] = image
            image:SetAllPoints()
            square = CreateSquareBorder(frame)
            frame:Hide()
            enchantIcons[#enchantIcons + 1] = { frame = frame, texture = image, state = state,
                inventorySlot = state.inventorySlot, weaponSlot = state.weaponSlot,
                pendingExtras = {}, pendingExtraCount = 0, appliedShown = false }
        else
            button:SetIcon(icon)
            warningArt[#warningArt + 1] = icon
            square = CreateSquareBorder(button)
        end
        local count = button:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
        count:SetPoint("BOTTOMRIGHT", icon, "BOTTOMRIGHT", -2, 2)
        button:SetApplicationCount(count)
        warningArt[#warningArt + 1] = count
    end
    -- Keep opacity on a separate parent so the native duration binding can
    -- update the FontString's color/alpha without revealing both timer labels.
    local textFrame = CreateFrame("Frame", nil, button,
        "DisableUntrustedScriptsTemplate,DisableUntrustedLayoutScriptsTemplate")
    textFrame:SetAllPoints(button)
    local text = textFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    text:SetDrawLayer("OVERLAY", 1)
    -- This sibling stays addon-owned, including when native buttons restrict
    -- access in combat. Its geometry follows the button without reading it.
    local hoverRegion = CreateFrame("Frame", nil, BuffFrame, "DisableUntrustedLayoutScriptsTemplate")
    hoverRegion:SetAllPoints(cell or button)
    if not hover and enchant then
        rounded = CreateEnchantBorder(button, icon)
        warningArt[#warningArt + 1] = rounded
    end
    -- Native aura buttons propagate input. Only the main renderer cancels auras,
    -- so the overlay cannot turn one right-click into two cancellation attempts.
    button:SetCancelAuraButtons(not hover and "RightButtonUp" or nil)
    local entry = { button = button, icon = icon, text = text, hover = hover, cell = cell, state = state,
        textFrame = textFrame, hoverRegion = hoverRegion, warningArt = warningArt,
        image = image, square = square, rounded = rounded }
    if state then
        state.entries[#state.entries + 1] = entry
        if not hover then state.main = entry end
    end
    if not hover then
        -- Native cooldown visibility distinguishes timed/permanent assignments,
        -- including reuse of a formerly flashing slot for a permanent buff. An
        -- in-place refresh leaves it shown for a permanent aura; the opaque zero
        -- point of the color curve keeps that case at full opacity.
        local cooldown = CreateFrame("Cooldown", nil, button,
            "DisableUntrustedScriptsTemplate,DisableUntrustedLayoutScriptsTemplate")
        cooldown:SetAllPoints(icon)
        cooldown:SetDrawSwipe(false)
        cooldown:SetDrawEdge(false)
        cooldown:SetDrawBling(false)
        cooldown:SetHideCountdownNumbers(true)
        cooldown:SetAlpha(0)
        button:SetDurationCooldown(cooldown)
        entry.warningCooldown = cooldown
        warningButtons[#warningButtons + 1] = entry
    end
    buttons[#buttons + 1] = entry
    -- Containers created while the addon loads have no configuration yet;
    -- Refresh configures their buttons on PLAYER_LOGIN.
    if current then Configure(entry) end
end

local function UpdateWarnings()
    if not active or bbfActive or not current or not current.blink then return end
    for i = 1, #warningButtons do
        local entry = warningButtons[i]
        local cooldown = entry.warningCooldown
        if CanAccess(cooldown) and CanAccess(entry.text) then
            local _, _, _, alpha = entry.text:GetTextColor()
            -- Both values can be secret. Only native display setters consume
            -- them; no comparison, arithmetic, or branching on aura state.
            local timed = cooldown:IsShown()
            local warningArt = entry.warningArt
            for j = 1, #warningArt do
                local region = warningArt[j]
                if CanAccess(region) then region:SetAlphaFromBoolean(timed, alpha, 1) end
            end
        end
    end
end

-- Warning updates skip native buttons while a restriction (combat, a PvP match)
-- denies access, which would freeze an icon mid-pulse until it ends.
-- ADDON_RESTRICTION_STATE_CHANGED reports Activating before the restriction is
-- enforced, so full opacity can still be restored then.
local function ResetWarningArt()
    if not active then return end
    for i = 1, #warningButtons do ResetAlpha(warningButtons[i].warningArt) end
    for _, entry in pairs(bbfEntries) do
        if entry.managed then ResetAlpha(entry.art) end
    end
end

local function ResetHoverAlpha()
    for i = 1, #buttons do
        if not CanAccess(buttons[i].textFrame) then return false end
    end
    for i = 1, #buttons do
        local entry = buttons[i]
        entry.textFrame:SetAlpha(entry.hover and 0 or 1)
    end
    return true
end

local function UpdateHover()
    if not active or bbfActive or not current or not current.showDurations or not current.profile.detailed_time_on_hover then
        return
    end
    if BuffFrame.IsMouseOver then
        local nearBuffs = BuffFrame:IsMouseOver(96, -96, -96, 96)
        if not Secret(nearBuffs) and not nearBuffs then
            if hoverActive and ResetHoverAlpha() then
                hoverActive = false
            end
            return
        end
    end
    -- Keep both labels in their previous state if any related frame is locked;
    -- updating only one side of the swap could expose overlapping text.
    for i = 1, #buttons do
        local entry = buttons[i]
        if not CanAccess(entry.textFrame) or not CanAccess(entry.hoverRegion) then return end
    end
    hoverActive = true
    for i = 1, #buttons do
        local entry = buttons[i]
        -- Mouseover can be secret when anchored to a secret layout. Pass
        -- it straight to the native alpha setter; never branch on it in Lua.
        entry.textFrame:SetAlphaFromBoolean(entry.hoverRegion:IsMouseOver(),
            entry.hover and 1 or 0, entry.hover and 0 or 1)
    end
end

local function CreateNativeContainer(hover)
    local container = CreateFrame("AuraContainer", nil, BuffFrame, "CustomAuraContainerTemplate")
    container:SetEnabled(false)
    container:SetEditModePreviewEnabled(false)
    container:SetUnit("player")
    container:AddAuraGroup("buffs", "HELPFUL", {
        maxFrameCount = BuffFrame.maxAuras,
        sortMethod = AuraContainerSortMethod.AuraInstanceIDOnly,
        initializeFrame = function(button) InitializeButton(button, nil, hover, container) end,
    })
    for _, slot in ipairs({ AuraContainerItemEnchantmentSlot.MainHand, AuraContainerItemEnchantmentSlot.OffHand,
        AuraContainerItemEnchantmentSlot.Ranged }) do
        container:AddItemEnchantment(slot, { initializeFrame = function(button) InitializeButton(button, slot, hover, container) end })
    end
    return container
end

local function ContainersMissing(profile)
    return not root or (profile.detailed_time_on_hover and not hoverRoot)
end

local function EnsureContainers(profile)
    if not root then root = CreateNativeContainer(false) end
    if profile.detailed_time_on_hover and not hoverRoot then hoverRoot = CreateNativeContainer(true) end
end

local function ConfigureContainer(container, layout)
    local horizontal, right, top = layout.isHorizontal, layout.addIconsToRight, layout.addIconsToTop
    local anchor = (top and "BOTTOM" or "TOP") .. (right and "LEFT" or "RIGHT")
    container:ClearAllPoints()
    container:SetPoint(anchor, layout, anchor)
    container:SetScale(layout.iconScale or 1)
    container:SetFlowLayoutAnchorPoint(anchor)
    container:SetFlowLayoutAxis(horizontal and AnchorUtil.FlowLayoutAxis.Horizontal or AnchorUtil.FlowLayoutAxis.Vertical)
    container:SetFlowLayoutGrowthDirection(right and AnchorUtil.FlowDirection.Right or AnchorUtil.FlowDirection.Left,
        top and AnchorUtil.FlowDirection.Up or AnchorUtil.FlowDirection.Down)
    local padding = layout.iconPadding or 0
    container:SetAuraGroupLayout("buffs", { elementSpacing = padding, lineSpacing = padding,
        elementWidth = current.width, elementHeight = current.height })
    container:SetItemEnchantmentLayout(EnchantLayout())
    container:SetFlowLayoutMaximumLineSize((layout.iconStride or 1) *
        ((horizontal and current.width or current.height) + padding) - padding)
end

local function ExtraAccessible(extra)
    return CanAccess(extra.frame) and CanAccess(extra.icon) and CanAccess(extra.square[1]) and CanAccess(extra.rounded)
        and CanAccess(extra.count) and CanAccess(extra.text) and CanAccess(extra.detail) and CanAccess(extra.hit)
end

local function CreateExtraEnchant()
    local frame = CreateFrame("Frame", nil, enchantHost, "DisableUntrustedLayoutScriptsTemplate")
    local icon = frame:CreateTexture(nil, "ARTWORK")
    local square, rounded = CreateSquareBorder(frame), CreateEnchantBorder(frame, icon)
    local count = frame:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
    count:SetPoint("BOTTOMRIGHT", icon, "BOTTOMRIGHT", -2, 2)
    local text = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    text:SetDrawLayer("OVERLAY", 1)
    local detail = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    detail:SetDrawLayer("OVERLAY", 1)
    detail:SetAlpha(0)
    -- This cell follows the native layout, so its mouseover state is secret
    -- (IsMouseOver is SecretWhenAnchoringSecret) and addon OnEnter scripts
    -- cannot show a tooltip here. Let mouse motion through to the widened
    -- native button underneath, whose own tooltip is the same weapon tooltip.
    -- Keep clicks: the native right-click cancels the weapon's imbue first
    -- (CancelTemporaryEnchantment), which would be the wrong enchant here.
    frame:EnableMouse(true)
    frame:EnableMouseMotion(false)
    -- Detailed hover uses the same secret-safe alpha swap as native buttons.
    local hit = CreateFrame("Frame", nil, enchantHost, "DisableUntrustedLayoutScriptsTemplate")
    hit:SetAllPoints(frame)
    frame:Hide()
    return { frame = frame, icon = icon, square = square, rounded = rounded, count = count, text = text, detail = detail,
        hit = hit, art = { icon, rounded, count }, shown = false }
end

local function ConfigureExtraEnchant(extra, state, index)
    local config, frame = current, extra.frame
    frame:SetSize(config.width, config.height)
    frame:ClearAllPoints()
    -- Follow the native cell's secret layout through anchoring alone, one
    -- cell further along the flow per extra enchant.
    frame:SetPoint(config.cellPoint, state.main.cell, config.cellPoint, config.stepX * index, config.stepY * index)
    -- Above both native containers, so the extra cell receives the clicks.
    frame:SetFrameLevel(config.extraLevel)
    StyleIcon(extra.icon, frame, extra.icon, extra.square, extra.rounded)
    StyleTimerText(extra.text, frame, extra.icon)
    StyleTimerText(extra.detail, frame, extra.icon)
    extra.config = config
end

-- Enchant times are public numbers, so the addon formats and colors these
-- timers itself with the same formatter and curve the native bindings use.
local function RenderExtraEnchant(extra, now)
    local text, detail, alpha = extra.text, extra.detail, 1
    if extra.expires then
        local remaining = math.max(extra.expires - now, 0)
        local r, g, b, a = current.color:EvaluateUnpacked(remaining)
        text:SetText(current.formatter:FormatNumber(remaining))
        text:SetTextColor(r, g, b, a)
        detail:SetText((current.hoverFormatter or current.formatter):FormatNumber(remaining))
        detail:SetTextColor(r, g, b, a)
        alpha = a
    else
        text:SetText("")
        detail:SetText("")
    end
    text:SetShown(current.showDurations)
    detail:SetShown(current.showDurations and current.hoverFormatter ~= nil)
    for _, region in ipairs(extra.art) do region:SetAlpha(alpha) end
    if current.showDurations and current.hoverFormatter then
        -- Mouseover can be secret; pass it straight to the native alpha setter.
        local over = extra.hit:IsMouseOver()
        text:SetAlphaFromBoolean(over, 0, 1)
        detail:SetAlphaFromBoolean(over, 1, 0)
    else
        text:SetAlpha(1)
        detail:SetAlpha(0)
    end
end

local function UpdateExtraEnchants()
    if not active or bbfActive or not current or not hasVisibleExtraEnchants then return end
    local now = GetTime()
    for _, state in pairs(enchantSlots) do
        local extras = state.extras
        for i = 1, #extras do
            local extra = extras[i]
            if extra.visible and ExtraAccessible(extra) then RenderExtraEnchant(extra, now) end
        end
    end
end

-- Widening native buttons is configuration: it waits for the same conditions
-- as Refresh. Until then, extra enchants that do not fit stay hidden.
local function ApplyEnchantSpans()
    if not root or ConfigurationRestricted() then return end
    local changed = false
    for _, state in pairs(enchantSlots) do
        if state.want ~= state.span then
            state.span = state.want
            for _, entry in ipairs(state.entries) do entry.button:SetSize(EnchantSpanSize(state.span)) end
            changed = true
        end
    end
    if changed then
        -- Element sizes are read at layout time; request a new layout pass.
        root:SetItemEnchantmentLayout(EnchantLayout())
        if hoverRoot then hoverRoot:SetItemEnchantmentLayout(EnchantLayout()) end
    end
end

local function UpdateEnchantIcons()
    if not active or bbfActive then return end
    if #enchantIcons == 0 then return end
    local spellIcons = CVarCallbackRegistry:GetCVarValueBool("displayTemporaryEnchantIcon")
    local spanNeedsUpdate = false
    local anyExtraShown = false
    for i = 1, #enchantIcons do
        local entry = enchantIcons[i]
        local state = entry.state
        local info = C_PaperDollInfo.GetTemporaryEnchantmentInfo(entry.inventorySlot)
        local selected
        local pendingExtras = entry.pendingExtras
        local prevCount = entry.pendingExtraCount
        local extraCount = 0
        if info and not Secret(info.enchantID) then
            local enchants = C_Item.GetWeaponEnchantInfo(entry.weaponSlot)
            for j = 1, #enchants do
                local enchant = enchants[j]
                -- Documented as public; if a client ever returns secrets, show
                -- no extras rather than comparing them.
                if Secret(enchant.hasEnchant) or Secret(enchant.enchantID) or Secret(enchant.timeLeft)
                    or Secret(enchant.charges) then
                    selected = nil
                    extraCount = 0
                    break
                end
                if enchant.hasEnchant then
                    if not selected and enchant.enchantID == info.enchantID then
                        selected = enchant
                    else
                        extraCount = extraCount + 1
                        pendingExtras[extraCount] = enchant
                    end
                end
            end
            -- Without the native cell's enchant in the list, extras could
            -- duplicate it.
            if not selected then extraCount = 0 end
        end
        for j = extraCount + 1, prevCount do
            pendingExtras[j] = nil
        end
        entry.pendingInfo = info
        entry.pendingSelected = selected
        entry.pendingExtraCount = extraCount
        state.want = extraCount + 1
        if state.want ~= state.span then spanNeedsUpdate = true end
    end
    if spanNeedsUpdate then ApplyEnchantSpans() end
    local now
    for i = 1, #enchantIcons do
        local entry = enchantIcons[i]
        local state = entry.state
        local info = entry.pendingInfo
        local selected = entry.pendingSelected
        entry.pendingInfo = nil
        entry.pendingSelected = nil
        if info then
            local texture = (spellIcons and selected) and selected.enchantIconID
                or GetInventoryItemTexture("player", entry.inventorySlot)
            if texture ~= entry.appliedTexture or entry.appliedShown ~= true then
                -- A frame being addon-created does not guarantee continued access once
                -- it depends on native aura layout. Keep its last icon until accessible.
                if CanAccess(entry.frame) and CanAccess(entry.texture) then
                    entry.texture:SetTexture(texture)
                    entry.frame:Show()
                    entry.appliedTexture = texture
                    entry.appliedShown = true
                end
            end
        elseif entry.appliedShown ~= false then
            if CanAccess(entry.frame) and CanAccess(entry.texture) then
                entry.frame:Hide()
                entry.appliedShown = false
                entry.appliedTexture = nil
            end
        end
        local shown = math.min(entry.pendingExtraCount, state.span - 1)
        local existingExtras = state.extras
        local limit = math.max(shown, #existingExtras)
        if limit > 0 then
            if shown > 0 and not now then now = GetTime() end
            local pendingExtras = entry.pendingExtras
            for index = 1, limit do
                local extra = existingExtras[index]
                if index <= shown and not extra then
                    extra = CreateExtraEnchant()
                    existingExtras[index] = extra
                end
                if extra and ExtraAccessible(extra) then
                    if index <= shown then
                        local enchant = pendingExtras[index]
                        if extra.config ~= current then ConfigureExtraEnchant(extra, state, index) end
                        local timeLeft = enchant.timeLeft or 0
                        extra.expires = timeLeft > 0 and now + timeLeft / 1000 or nil
                        local extraTexture = spellIcons and enchant.enchantIconID
                            or GetInventoryItemTexture("player", state.inventorySlot)
                        if extra.appliedTexture ~= extraTexture then
                            extra.icon:SetTexture(extraTexture)
                            extra.appliedTexture = extraTexture
                        end
                        local charges = enchant.charges or 0
                        local chargeText = charges > 1 and charges or ""
                        if extra.appliedCharges ~= chargeText then
                            extra.count:SetText(chargeText)
                            extra.appliedCharges = chargeText
                        end
                        extra.visible = true
                        anyExtraShown = true
                        RenderExtraEnchant(extra, now)
                        if extra.shown ~= true then
                            extra.frame:Show()
                            extra.shown = true
                        end
                    elseif extra.visible or extra.shown ~= false then
                        extra.visible = false
                        extra.shown = false
                        extra.appliedTexture = nil
                        extra.appliedCharges = nil
                        extra.frame:Hide()
                    end
                elseif extra and extra.visible then
                    anyExtraShown = true
                end
            end
        end
    end
    if anyExtraShown ~= hasVisibleExtraEnchants then
        hasVisibleExtraEnchants = anyExtraShown
        SyncVisualDriver()
    end
end

local function UnsupportedReason()
    -- BlizzBuffsFacade adds Blizzard's original BuffFrame.auraFrames to Masque.
    -- Native mode hides those buttons, which would hide every Masque skin.
    if AddOnLoaded("BlizzBuffsFacade") then
        return "BlizzBuffsFacade skins Blizzard's buff buttons. Using the existing renderer so its skins stay visible."
    end
    if InputUtil.IsGamepadUIEnabled() then
        return "Native mode does not support gamepad navigation. Using the existing renderer."
    end
    if not BuffFrame:IsExpanded() then
        return "Expand your buffs to use native mode. Using the existing renderer while buffs are collapsed."
    end
end

local function ConfigUnchanged(profile, layout, showDurations, blink, borderLine, borderColor, hasHost)
    if applied ~= true then return false end
    local idx = 0
    for i = 1, #PROFILE_SIGNATURE_KEYS do
        idx = idx + 1
        if appliedValues[idx] ~= profile[PROFILE_SIGNATURE_KEYS[i]] then return false end
    end
    for i = 1, #LAYOUT_SIGNATURE_KEYS do
        idx = idx + 1
        if appliedValues[idx] ~= layout[LAYOUT_SIGNATURE_KEYS[i]] then return false end
    end
    if appliedValues[idx + 1] ~= showDurations then return false end
    if appliedValues[idx + 2] ~= blink then return false end
    if appliedValues[idx + 3] ~= borderLine then return false end
    if appliedValues[idx + 4] ~= borderColor then return false end
    if appliedValues[idx + 5] ~= hasHost then return false end
    return true
end

local function SaveAppliedConfig(profile, layout, showDurations, blink, borderLine, borderColor, hasHost)
    local idx = 0
    for i = 1, #PROFILE_SIGNATURE_KEYS do
        idx = idx + 1
        appliedValues[idx] = profile[PROFILE_SIGNATURE_KEYS[i]]
    end
    for i = 1, #LAYOUT_SIGNATURE_KEYS do
        idx = idx + 1
        appliedValues[idx] = layout[LAYOUT_SIGNATURE_KEYS[i]]
    end
    appliedValues[idx + 1] = showDurations
    appliedValues[idx + 2] = blink
    appliedValues[idx + 3] = borderLine
    appliedValues[idx + 4] = borderColor
    appliedValues[idx + 5] = hasHost
    applied = true
end

-- Thickness of one border line: one UI unit in whole screen pixels, whatever the
-- icon size. 0 stands for Blizzard's rounded icons.
local function BorderLine(layout)
    if not BuffTimersNativeDB.squareIcons then return 0 end
    local scale = BuffFrame:GetEffectiveScale() * (layout.iconScale or 1)
    return PixelUtil.GetNearestPixelSize(UIParent:GetEffectiveScale() / scale, scale, 1)
end

local function Refresh()
    -- Configuration touches native button objects. Their engine-driven updates
    -- continue in combat; addon configuration waits until combat ends and,
    -- unless the buttons are still accessible, until auras are readable.
    if ConfigurationRestricted() then return end
    HookBBF()
    if not BuffTimersNativeDB.enabled then Restore(); return end
    local profile, layout = BuffTimers.db.profile, BuffFrame.AuraContainer
    local host = BBFHost()
    local reason = not host and UnsupportedReason()
    if reason then
        Restore()
        -- Collapsing buffs is a routine user action; fall back silently.
        local collapsed = reason == "Expand your buffs to use native mode. Using the existing renderer while buffs are collapsed."
        if applied ~= reason and not collapsed then Message(reason) end
        applied = reason
        return
    end
    if not host and BuffFrame:IsEditing() then Restore(); applied = nil; return end

    local showDurations = CVarCallbackRegistry:GetCVarValueBool("buffDurations")
    local blink = BuffTimersNativeDB.blink ~= false
    local hasHost = host ~= nil
    local borderLine = hasHost and 0 or BorderLine(layout)
    -- A new color is a new table, so comparing tables notices the change.
    local borderColor = BuffTimersNativeDB.borderColor or DEFAULT_BORDER_COLOR
    local unchanged = ConfigUnchanged(profile, layout, showDurations, blink, borderLine, borderColor, hasHost)
    if active and unchanged and not host then return end
    if not host and AurasSecret() and ContainersMissing(profile) then
        -- A container created now would have its buttons restricted right after
        -- initialization, before this code could finish configuring them.
        return
    end

    if host and originalsHidden then Restore() end
    if bbfActive and not unchanged then RestoreBBF() end

    local horizontal, right, top = layout.isHorizontal, layout.addIconsToRight, layout.addIconsToTop
    local width, height, padding = horizontal and 30 or 60, horizontal and 40 or 30, layout.iconPadding or 0
    if not active or not current or not unchanged then current = {
        profile = CopyTable(profile),
        formatter = MakeFormatter(profile), color = MakeColorCurve(profile, blink),
        hoverFormatter = profile.detailed_time_on_hover and MakeHoverFormatter(profile) or nil,
        showDurations = showDurations,
        blink = blink,
        borderLine = borderLine, borderColor = borderColor,
        width = width, height = height, padding = padding,
        -- Where the first cell of a widened enchant button sits (the edge the
        -- flow starts from), and the offset from one of its cells to the next.
        cellPoint = horizontal and (right and "LEFT" or "RIGHT") or (top and "BOTTOM" or "TOP"),
        stepX = horizontal and (right and 1 or -1) * (width + padding) or 0,
        stepY = horizontal and 0 or (top and 1 or -1) * (height + padding),
        iconPoint = horizontal and (top and "BOTTOM" or "TOP") or (right and "LEFT" or "RIGHT"),
        -- From the edge the icon sits on towards the timer text.
        inwardX = horizontal and 0 or (right and 1 or -1),
        inwardY = horizontal and (top and 1 or -1) or 0,
        durationPoint = horizontal and (top and "BOTTOM" or "TOP") or (right and "LEFT" or "RIGHT"),
        durationRelativePoint = horizontal and (top and "TOP" or "BOTTOM") or (right and "RIGHT" or "LEFT"),
    } end
    if host then
        RefreshBBF()
        active = true
        SaveAppliedConfig(profile, layout, showDurations, blink, borderLine, borderColor, hasHost)
        SyncVisualDriver()
        return
    end
    EnsureContainers(profile)
    current.extraLevel = root:GetFrameLevel() + 10
    -- Never index frames by aura order or transplant adopted FontStrings.
    for i = 1, #buttons do Configure(buttons[i]) end
    ConfigureContainer(root, layout)
    if hoverRoot then
        ConfigureContainer(hoverRoot, layout)
        hoverRoot:SetFrameLevel(root:GetFrameLevel() + 1)
        local showHover = profile.detailed_time_on_hover and showDurations
        hoverRoot:SetEnabled(showHover)
        hoverRoot:SetShown(showHover)
    end
    root:Show()
    root:SetEnabled(true)
    if enchantHost then
        -- Extra enchant cells are sized and offset in container units.
        enchantHost:SetScale(layout.iconScale or 1)
        enchantHost:Show()
    end
    active = true
    if not blink then ResetWarningArt() end
    if not (profile.detailed_time_on_hover and showDurations) then hoverActive = false end
    UpdateHover()
    SetOriginalsVisible(false)
    originalsHidden = true
    BuffTimers.nativeOriginalsHidden = true
    ResizeHost(BuffFrame.maxAuras + 3)
    SaveAppliedConfig(profile, layout, showDurations, blink, borderLine, borderColor, hasHost)
    SyncVisualDriver()
end

local function RefreshAll()
    Refresh()
    UpdateEnchantIcons()
end

SafeRefresh = function()
    local ok, reason = pcall(RefreshAll)
    if not ok then
        local wasEnabled = BuffTimersNativeDB.enabled
        -- Persist the fallback before cleanup. An error in recovery must not
        -- leave the failing renderer enabled and retrying every ticker pulse.
        BuffTimersNativeDB.enabled = false
        active = false
        SyncVisualDriver()
        pcall(Restore)
        if wasEnabled then Message("Native mode stopped: " .. tostring(reason)) end
    end
end

function Native:GetNativeEnabled()
    return not BuffTimersNativeDB or BuffTimersNativeDB.enabled ~= false
end

function Native:IsNativeAvailable()
    return available
end

function Native:IsNativeActive()
    return active == true
end

function Native:SetNativeEnabled(enabled)
    if ConfigurationRestricted() or not available then return false end
    BuffTimersNativeDB.enabled = enabled == true
    SafeRefresh()
    return true
end

function Native:GetBlinkEnabled()
    return not BuffTimersNativeDB or BuffTimersNativeDB.blink ~= false
end

function Native:SetBlinkEnabled(enabled)
    if ConfigurationRestricted() or not available then return false end
    BuffTimersNativeDB.blink = enabled == true
    SafeRefresh()
    return true
end

-- BetterBlizzFrames draws and styles its own icons.
function Native:CanStyleIcons()
    return available and not BBFHost()
end

function Native:GetSquareIconsEnabled()
    return BuffTimersNativeDB ~= nil and BuffTimersNativeDB.squareIcons == true
end

function Native:SetSquareIconsEnabled(enabled)
    if ConfigurationRestricted() or not available then return false end
    BuffTimersNativeDB.squareIcons = enabled == true
    SafeRefresh()
    return true
end

function Native:GetBorderColor()
    return unpack(BuffTimersNativeDB and BuffTimersNativeDB.borderColor or DEFAULT_BORDER_COLOR)
end

-- The color picker calls this on every mouse move; the ticker applies the result.
function Native:SetBorderColor(r, g, b)
    BuffTimersNativeDB.borderColor = { r, g, b }
end

function Native:GetStatus()
    if not self:GetNativeEnabled() then return "" end
    if not available then return "Native aura APIs are unavailable on this client. Using the existing renderer." end
    if bbfActive and active then return "" end
    local reason = UnsupportedReason()
    if reason then return reason end
    if BuffFrame:IsEditing() then return "Native buff timers are paused during Edit Mode." end
    if active then return "" end
    return "Native buff timers will resume after combat."
end

local function NativeAPIsAvailable()
    return (BuffFrame and BuffFrame.AuraContainer and BuffFrame.auraFrames and BuffFrame.UpdateSize
        and BuffFrame.IsExpanded and BuffFrame.IsEditing and C_StringUtil and C_StringUtil.CreateNumericRuleFormatter
        and C_CurveUtil and C_CurveUtil.CreateColorCurve and AuraContainerSortMethod and AuraContainerItemEnchantmentSlot
        and Enum and Enum.NumericRuleFormatRounding and Enum.DurationTextBindingProperty and Enum.LuaCurveType
        and AnchorUtil and AnchorUtil.FlowLayoutAxis and AnchorUtil.FlowDirection
        and CVarCallbackRegistry and CVarCallbackRegistry.GetCVarValueBool
        and InputUtil and InputUtil.IsGamepadUIEnabled and C_Timer and C_Timer.NewTicker) and true or false
end

function Native:OnInitialize()
    InitializeSavedVariables()
    -- Create the standalone containers while the addon loads, so their buttons
    -- are only restricted from the first PLAYER_ENTERING_WORLD. That lets Refresh
    -- configure them on PLAYER_LOGIN even if auras are already secret (a /reload
    -- during a PvP match). They stay disabled until Refresh enables them. BBF
    -- keeps its own player buff host, so nothing is created for it.
    if not BuffTimersNativeDB.enabled or IsLoggedIn() or not NativeAPIsAvailable() or BBFHost()
        or AddOnLoaded("BetterBlizzFrames") then
        return
    end
    EnsureContainers(BuffTimers.db.profile)
end

function Native:OnEnable()
    InitializeSavedVariables()
    if not NativeAPIsAvailable() then
        if BuffTimersNativeDB.enabled then Message(self:GetStatus()) end
        return
    end
    available = true
    hooksecurefunc(BuffFrame, "UpdateSize", function()
        if active and not bbfActive and not BBFHost() then ResizeHost(BuffFrame.maxAuras + 3) end
    end)
    -- The legacy OnUpdate reapplies warning-flash alpha every tick. Keep those
    -- original buttons suppressed without inspecting its potentially secret alpha.
    for _, button in ipairs(BuffFrame.auraFrames) do
        if not button.isAuraAnchor then
            hooksecurefunc(button, "SetAlpha", function(original)
                if originalsHidden and not suppressingAlpha then
                    suppressingAlpha = true
                    original:SetAlpha(0)
                    suppressingAlpha = false
                end
            end)
        end
    end
    hoverDriver = CreateFrame("Frame")
    hoverDriverShown = nil
    sinceVisuals = VISUAL_INTERVAL
    hoverDriver:SetScript("OnUpdate", function(_, elapsed)
        sinceVisuals = sinceVisuals + (elapsed or 0)
        if sinceVisuals < VISUAL_INTERVAL then return end
        sinceVisuals = 0
        UpdateBBFVisuals(); UpdateWarnings(); UpdateHover(); UpdateExtraEnchants()
    end)
    if Enum.AddOnRestrictionState and C_EventUtils and C_EventUtils.IsEventValid
        and C_EventUtils.IsEventValid("ADDON_RESTRICTION_STATE_CHANGED") then
        hoverDriver:RegisterEvent("ADDON_RESTRICTION_STATE_CHANGED")
        hoverDriver:SetScript("OnEvent", function(_, _, _, state)
            if state == Enum.AddOnRestrictionState.Activating then ResetWarningArt() end
        end)
    end
    timer = C_Timer.NewTicker(0.25, SafeRefresh)
    SafeRefresh()
    SyncVisualDriver()
end

function Native:OnDisable()
    available = false
    if hoverDriver then
        hoverDriver:SetScript("OnUpdate", nil)
        hoverDriver:UnregisterAllEvents()
        hoverDriver = nil
    end
    hoverDriverShown = nil
    if timer then timer:Cancel(); timer = nil end
    Restore()
end
