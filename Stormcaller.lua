--[[
  Stormcaller - a minimal Enhancement Shaman HUD for WoW: Forever

  * Totem bar (left-click casts, right-click opens the totem picker)
  * Tremor / Poison Cleansing / Disease Cleansing alerts
  * Lightning Shield reminder + charges
  * Stormstrike ready indicator
  * Maelstrom Weapon stacks
  * Cooldown tracker (Rage of the Farseer, Earth Shock, racials ...)

  /storm for options.
]]

local ADDON = ...
local _, CLASS = UnitClass("player")
if CLASS ~= "SHAMAN" then return end

local floor, ceil, max, min, format = math.floor, math.ceil, math.max, math.min, string.format
local GetTime, ipairs, pairs, tinsert, wipe = GetTime, ipairs, pairs, table.insert, wipe

------------------------------------------------------------------------
-- Config
------------------------------------------------------------------------
local DEFAULTS = {
  locked    = true,
  scale     = 1,
  sound     = true,
  oocAlpha  = 0.55,            -- HUD opacity out of combat
  maelstrom = true,
  windfury  = true,            -- warn when no weapon has Windfury
  alerts    = { poison = true, disease = true, fear = true },
  cooldowns = { "Rage of the Farseer", "Earth Shock", "Fire Nova", "Blood Fury", "Berserking" },
  cdDur = {}, -- spell -> full cooldown length, learned out of combat
  totems    = {},              -- chosen totem per element
  observed  = {},              -- totem name -> element, learned from GetTotemInfo
  totemDur  = {},              -- totem name -> duration, learned out of combat
  pos       = {},              -- piece key -> { x, y } offset of its centre from the screen centre
  scales    = {},              -- piece key -> size (1 = normal)
  proc      = true,            -- big Lightning Bolt icon at 5 Maelstrom stacks
}

local COLOR = {
  dim     = { 0.20, 0.22, 0.26 },
  storm   = { 0.35, 0.75, 1.00 },
  gold    = { 1.00, 0.80, 0.28 },
  danger  = { 1.00, 0.25, 0.20 },
  accent  = { 0.00, 0.44, 0.87 },  -- shaman blue
}

local FONT    = "Fonts\\FRIZQT__.TTF"
local NUMFONT = "Fonts\\ARIALN.TTF"
local QMARK   = "Interface\\Icons\\INV_Misc_QuestionMark"
local GLOW    = "Interface\\Buttons\\UI-ActionButton-Border"

local TOTEM_SIZE, TOTEM_GAP, FLY_SIZE = 40, 0, 40

-- Totem slots: 1 fire, 2 earth, 3 water, 4 air
local ELEMENTS = {
  { key = "earth", slot = 2, label = "Earth", color = { 0.85, 0.60, 0.28 },
    totems = { "Strength of Earth Totem", "Stoneskin Totem", "Tremor Totem", "Earthbind Totem", "Stoneclaw Totem" } },
  { key = "fire",  slot = 1, label = "Fire",  color = { 1.00, 0.40, 0.14 },
    totems = { "Searing Totem", "Magma Totem", "Flametongue Totem", "Fire Nova Totem", "Frost Resistance Totem", "Totem of Wrath" } },
  { key = "water", slot = 3, label = "Water", color = { 0.20, 0.62, 1.00 },
    totems = { "Mana Spring Totem", "Healing Stream Totem", "Poison Cleansing Totem", "Disease Cleansing Totem", "Fire Resistance Totem", "Mana Tide Totem" } },
  { key = "air",   slot = 4, label = "Air",   color = { 0.72, 0.90, 1.00 },
    totems = { "Windfury Totem", "Grace of Air Totem", "Grounding Totem", "Nature Resistance Totem", "Windwall Totem", "Tranquil Air Totem", "Sentry Totem", "Wrath of Air Totem" } },
}
local STATIC_ELEMENT = {}
for _, el in ipairs(ELEMENTS) do for _, n in ipairs(el.totems) do STATIC_ELEMENT[n] = el.key end end

local ALERTS = {
  { key = "fear",    label = "TREMOR",  totem = "Tremor Totem",            slot = 2, prefix = "Tremor" },
  { key = "poison",  label = "POISON",  totem = "Poison Cleansing Totem",  slot = 3, prefix = "Poison Cleansing" },
  { key = "disease", label = "DISEASE", totem = "Disease Cleansing Totem", slot = 3, prefix = "Disease Cleansing" },
}

-- Debuffs / casts Tremor Totem handles (fear, charm, sleep)
local FEAR_PATTERNS = { "fear", "terrif", "terror", "psychic scream", "intimidating shout", "panic",
                        "horrif", "sleep", "charm", "seduc", "dominate mind", "mind control" }

------------------------------------------------------------------------
-- API compatibility (old global API vs. newer C_ namespaces)
------------------------------------------------------------------------
local function SpellInfo(spell)
  if not spell then return end
  if C_Spell and C_Spell.GetSpellInfo then
    local i = C_Spell.GetSpellInfo(spell)
    if i then return i.name, i.iconID, i.spellID end
    return
  end
  local name, _, icon, _, _, _, id = GetSpellInfo(spell)
  return name, icon, id
end

------------------------------------------------------------------------
-- Secret values. WoW: Forever runs on the modern engine: in combat many
-- numbers (cooldowns, totem timers, some auras) come back as "secret"
-- values that addons may pass to widgets but never compare or add.
------------------------------------------------------------------------
local issecret = issecretvalue or function() return false end

local function plain(...)
  for i = 1, select("#", ...) do
    if issecret((select(i, ...))) then return false end
  end
  return true
end

-- a value if it's readable, else nil
local function P(v)
  if issecret(v) then return nil end
  return v
end

-- Cooldown state per spell. When the numbers are secret, the game's own
-- never-secret flags (isActive) tell whether something is running, and
-- isOnGCD is only trustworthy while SPELL_UPDATE_COOLDOWN is handled, so it
-- is latched per spell there.
local gcdLatch = {}
-- Your own casts of tracked spells, and each spell's full cooldown length as
-- last read out of combat (saved), so a cooldown can be timed even while the
-- game keeps its numbers secret.
local cdMem = { castAt = {}, dur = {} }
local cdTrace = {} -- spell -> how the last status was decided (/storm debug)

-- returns running, start, duration, remain
--   running: true / false
--   start, duration: numbers (maybe secret) to hand to a Cooldown widget
--   remain: readable seconds left, or nil when the numbers are secret
local function CooldownStatus(spell, atEvent)
  local now = GetTime()
  if not (C_Spell and C_Spell.GetSpellCooldown) then
    local s, d = GetSpellCooldown(spell)
    s, d = s or 0, d or 0
    local running = d > 1.5 and s + d > now
    return running, s, d, running and (s + d - now) or 0
  end
  local ok, c = pcall(C_Spell.GetSpellCooldown, spell)
  if not ok or type(c) ~= "table" then cdTrace[spell] = "no info" return false, 0, 0, 0 end
  local s, d = c.startTime, c.duration
  if plain(s, d) and type(s) == "number" and type(d) == "number" then
    local running = d > 1.5 and s + d > now
    gcdLatch[spell] = not running
    if running then
      cdMem.dur[spell] = d -- remember the full length for combat
      if s > 0 then cdMem.castAt[spell] = s end
    else
      cdMem.castAt[spell] = nil
    end
    cdTrace[spell] = running and "readable, running" or "readable, ready"
    return running, s, d, running and (s + d - now) or 0
  end
  local active = P(c.isActive)
  if atEvent then
    local g = P(c.isOnGCD)
    if type(g) == "boolean" then gcdLatch[spell] = g end
  end
  if active == false then
    gcdLatch[spell] = true; cdMem.castAt[spell] = nil
    cdTrace[spell] = "secret, game says ready"
    return false, 0, 0, 0
  end
  -- timed from your own cast: readable numbers even in combat
  local at, len = cdMem.castAt[spell], cdMem.dur[spell]
  if at and len and at + len > now then
    cdTrace[spell] = "secret, timed from your cast"
    return true, at, len, at + len - now
  end
  if at and not len and active == true then
    cdTrace[spell] = "secret, cast seen (length not learned yet)"
    return true, s, d, nil
  end
  if active == nil then cdTrace[spell] = "secret, no flag" return false, 0, 0, 0 end
  cdTrace[spell] = gcdLatch[spell] == false and "secret, running" or "secret, gcd only"
  return gcdLatch[spell] == false, s, d, nil
end

-- the player just cast a spell: start its timer
local function NoteCast(name)
  if name then cdMem.castAt[name] = GetTime() end
end

local function SpellUsable(spell)
  local ok, usable, noMana
  if C_Spell and C_Spell.IsSpellUsable then ok, usable, noMana = pcall(C_Spell.IsSpellUsable, spell)
  else ok, usable, noMana = pcall(IsUsableSpell, spell) end
  if not ok then return nil end
  return P(usable), P(noMana)
end

local function SpellInRange(spell, unit)
  local fn = (C_Spell and C_Spell.IsSpellInRange) or IsSpellInRange
  if not fn then return nil end
  local ok, r = pcall(fn, spell, unit)
  if not ok then return nil end
  r = P(r)
  if r == nil then return nil end
  return r == true or r == 1
end

-- name, count, dispelType, duration, expires, icon - unreadable fields are nil.
-- Returns false (not nil) when an aura exists but can't be read at all.
local function AuraAt(unit, i, filter)
  if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
    local ok, a = pcall(C_UnitAuras.GetAuraDataByIndex, unit, i, filter)
    if not ok then return false end
    if a == nil then return nil end
    if issecret(a) then return false end
    local name = P(a.name)
    if not name then return false end
    return name, P(a.applications), P(a.dispelName), P(a.duration), P(a.expirationTime), a.icon, P(a.spellId)
  end
  local name, icon, count, dtype, duration, expires = UnitAura(unit, i, filter)
  return name, count, dtype, duration, expires, icon
end

-- Totems: readable GetTotemInfo when possible, otherwise a model built
-- from your own totem casts (start time + a duration learned out of combat).
local shadowTotems = {}
local function TotemState(slot)
  local ok, have, name, start, dur, icon = pcall(GetTotemInfo, slot)
  if ok and plain(have, name, start, dur) then
    if have and name and name ~= "" then
      shadowTotems[slot] = nil
      return true, name, start, dur, icon, true
    end
    shadowTotems[slot] = nil
    return false
  end
  -- the rest is hidden, but a readable "no totem here" still ends the timer
  if ok and plain(have) and not have then
    shadowTotems[slot] = nil
    return false
  end
  local s = shadowTotems[slot]
  if s and (s.dur <= 0 or s.start + s.dur > GetTime()) then
    return true, s.name, s.start, s.dur, s.icon, false
  end
  return false
end

------------------------------------------------------------------------
-- Spellbook
------------------------------------------------------------------------
local known = {}

local function ScanSpellbook()
  wipe(known)
  if C_SpellBook and C_SpellBook.GetNumSpellBookSkillLines and C_SpellBook.GetSpellBookItemName then
    local bank = Enum.SpellBookSpellBank.Player
    for t = 1, C_SpellBook.GetNumSpellBookSkillLines() do
      local line = C_SpellBook.GetSpellBookSkillLineInfo(t)
      if line then
        for i = line.itemIndexOffset + 1, line.itemIndexOffset + line.numSpellBookItems do
          local name = C_SpellBook.GetSpellBookItemName(i, bank)
          if name then known[name] = true end
        end
      end
    end
  else
    for t = 1, GetNumSpellTabs() do
      local _, _, offset, num = GetSpellTabInfo(t)
      for i = offset + 1, offset + num do
        local name = GetSpellBookItemName(i, BOOKTYPE_SPELL or "spell")
        if name then known[name] = true end
      end
    end
  end
end

------------------------------------------------------------------------
-- State
------------------------------------------------------------------------
local DB
local preview = false
local needRebuild, needLayout = false, false
local scanDirty, lastScan = true, 0
local fearIncomingUntil, lastSound = 0, 0
local scan = { poison = 0, disease = 0, fear = 0 }
local playerBuffs = {}
local buffsReadable = true
local alertWasActive = {}
local fearCache = {}

local HUD, Bar, MW, Row, AlertRow, Proc, Buffs
local lsButton, ssButton, wfButton
local cdButtons = {}
local alertButtons = {}

local function Print(msg) print("|cff3fa9ffStorm|rcaller: " .. msg) end

local function Fmt(t)
  if t >= 60 then return format("%dm", ceil(t / 60)) end
  if t >= 10 then return format("%d", ceil(t)) end
  return format("%.1f", t)
end

local function IsFearLike(name)
  if not name then return false end
  local v = fearCache[name]
  if v == nil then
    v = false
    local l = name:lower()
    if not l:find("fear ward", 1, true) then
      for _, p in ipairs(FEAR_PATTERNS) do
        if l:find(p, 1, true) then v = true break end
      end
    end
    fearCache[name] = v
  end
  return v
end

local function TotemUp(slot, prefix)
  local have, name = TotemState(slot)
  return have and name and name:find(prefix, 1, true) ~= nil
end

------------------------------------------------------------------------
-- Visual building blocks
------------------------------------------------------------------------
local function AddBorder(f)
  local b = {}
  for i = 1, 4 do b[i] = f:CreateTexture(nil, "OVERLAY", nil, 7) end
  b[1]:SetPoint("TOPLEFT");    b[1]:SetPoint("TOPRIGHT");    b[1]:SetHeight(1)
  b[2]:SetPoint("BOTTOMLEFT"); b[2]:SetPoint("BOTTOMRIGHT"); b[2]:SetHeight(1)
  b[3]:SetPoint("TOPLEFT");    b[3]:SetPoint("BOTTOMLEFT");  b[3]:SetWidth(1)
  b[4]:SetPoint("TOPRIGHT");   b[4]:SetPoint("BOTTOMRIGHT"); b[4]:SetWidth(1)
  function b:SetColor(r, g, bl, a)
    if self.r == r and self.g == g and self.b == bl and self.a == a then return end
    self.r, self.g, self.b, self.a = r, g, bl, a
    for i = 1, 4 do self[i]:SetColorTexture(r, g, bl, a or 1) end
  end
  b:SetColor(0, 0, 0, 1)
  return b
end

-- A crisp square icon: soft shadow, 1px black edge, 1px coloured ring,
-- cropped icon, cooldown swipe, pulsing glow, centre timer and a stack count.
local function MakeIcon(parent, size, name, template)
  local b = CreateFrame(template and "Button" or "Frame", name, parent, template)
  b:SetSize(size, size)

  local icon = b:CreateTexture(nil, "ARTWORK")
  icon:SetAllPoints()
  icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  icon:SetTexture(QMARK)
  b.icon = icon

  local cd = CreateFrame("Cooldown", nil, b, "CooldownFrameTemplate")
  cd:SetAllPoints()
  if cd.SetDrawEdge then cd:SetDrawEdge(false) end
  if cd.SetHideCountdownNumbers then cd:SetHideCountdownNumbers(true) end
  cd.noCooldownCount = true -- OmniCC: we draw our own numbers
  -- The game's own countdown is used when the numbers are secret (combat on
  -- Forever); style it like ours and keep it off the global cooldown.
  if cd.SetMinimumCountdownDuration then pcall(cd.SetMinimumCountdownDuration, cd, 2000) end
  if cd.SetCountdownMillisecondsThreshold then pcall(cd.SetCountdownMillisecondsThreshold, cd, 10) end
  if cd.GetCountdownFontString then
    local ok, fs = pcall(cd.GetCountdownFontString, cd)
    if ok and fs then
      fs:SetFont(NUMFONT, max(13, floor(size * 0.5)), "THICKOUTLINE")
      fs:ClearAllPoints(); fs:SetPoint("CENTER", 0, 0)
      b.cdText = fs
    end
  end
  b.cd = cd

  local over = CreateFrame("Frame", nil, b)
  over:SetAllPoints()
  over:SetFrameLevel(cd:GetFrameLevel() + 2)
  b.over = over

  -- borderless: state is shown with glow, desaturation and fading instead
  b.ring = { SetColor = function() end }

  local glow = over:CreateTexture(nil, "OVERLAY")
  glow:SetTexture(GLOW); glow:SetBlendMode("ADD")
  glow:SetPoint("CENTER"); glow:SetSize(size * 1.8, size * 1.8)
  glow:Hide()
  local ag = glow:CreateAnimationGroup()
  ag:SetLooping("BOUNCE")
  local a = ag:CreateAnimation("Alpha")
  a:SetFromAlpha(1); a:SetToAlpha(0.25); a:SetDuration(0.55)
  if a.SetSmoothing then a:SetSmoothing("IN_OUT") end
  b.glow, b.glowAnim = glow, ag

  b.time = over:CreateFontString(nil, "OVERLAY")
  b.time:SetFont(NUMFONT, max(13, floor(size * 0.5)), "THICKOUTLINE")
  b.time:SetPoint("CENTER", 0, 0)

  b.count = over:CreateFontString(nil, "OVERLAY")
  b.count:SetFont(NUMFONT, max(10, floor(size * 0.36)), "OUTLINE")
  b.count:SetPoint("BOTTOMRIGHT", -2, 2)
  return b
end

local function SetGlow(b, on, c)
  if on then
    if c then b.glow:SetVertexColor(c[1], c[2], c[3]) end
    if not b.glow:IsShown() then b.glow:Show(); b.glowAnim:Play() end
  elseif b.glow:IsShown() then
    b.glowAnim:Stop(); b.glow:Hide()
  end
end

local function EngineNumbers(b, show)
  if b.cd.SetHideCountdownNumbers and b.engineNums ~= show then
    b.engineNums = show
    b.cd:SetHideCountdownNumbers(not show)
  end
end

-- Draw a cooldown on an icon. Readable numbers: our own sweep + text.
-- Secret numbers: the game draws the sweep and the countdown itself.
local function ApplyCooldown(b, spell, running, start, dur, remain)
  if not running then
    if b.cdOn then
      b.cdOn, b.cdStart, b.cdDur, b.secretCD = false, nil, nil, false
      if b.cd.Clear then b.cd:Clear() else b.cd:SetCooldown(0, 0) end
    end
    EngineNumbers(b, false)
    return
  end
  b.cdOn = true
  if remain then
    b.secretCD = false
    if b.cdStart ~= start or b.cdDur ~= dur then
      b.cdStart, b.cdDur = start, dur
      b.cd:SetCooldown(start, dur)
    end
    EngineNumbers(b, false)
  else
    if not b.secretCD or b.cdDirty then
      b.secretCD, b.cdDirty, b.cdStart, b.cdDur = true, false, nil, nil
      local done = false
      if C_Spell and C_Spell.GetSpellCooldownDuration and b.cd.SetCooldownFromDurationObject then
        local ok, d = pcall(C_Spell.GetSpellCooldownDuration, spell)
        if ok and d then done = pcall(b.cd.SetCooldownFromDurationObject, b.cd, d) end
      end
      if not done then pcall(b.cd.SetCooldown, b.cd, start, dur) end
    end
    EngineNumbers(b, true)
  end
end

local function SetTime(b, remain, warnAt)
  if remain and remain > 0 then
    -- keep the numbers above the cooldown swipe even if frame levels get reshuffled
    local lvl = b.cd:GetFrameLevel() + 2
    if b.over:GetFrameLevel() < lvl and not InCombatLockdown() then b.over:SetFrameLevel(lvl) end
    b.time:SetText(Fmt(remain))
    if warnAt and remain <= warnAt then b.time:SetTextColor(COLOR.gold[1], COLOR.gold[2], COLOR.gold[3])
    else b.time:SetTextColor(1, 1, 1) end
  else
    b.time:SetText("")
  end
end

local function ShowTooltip(self, spell, hint)
  if not spell then return end
  GameTooltip:SetOwner(self, "ANCHOR_TOP")
  local _, _, id = SpellInfo(spell)
  if id and GameTooltip.SetSpellByID then GameTooltip:SetSpellByID(id) else GameTooltip:SetText(spell) end
  if hint then GameTooltip:AddLine(hint, 0.45, 0.75, 1) end
  GameTooltip:Show()
end

------------------------------------------------------------------------
-- Positioning & movers
------------------------------------------------------------------------
-- Every piece (Maelstrom bar, icon row, alerts, proc icon, totem bar) moves
-- and scales on its own. Positions are kept in screen units from the screen
-- centre, so a piece stays put when its size changes.
local pieces = {}

local function PieceScale(f)
  return min(3, max(0.4, DB.scales[f.pieceKey] or 1))
end

local function PlacePiece(f)
  if f:IsProtected() and InCombatLockdown() then return end
  local s = DB.pos[f.pieceKey]
  local x, y = f.defX, f.defY
  if type(s) == "table" and type(s.x) == "number" then x, y = s.x, s.y end
  local k = UIParent:GetEffectiveScale() / f:GetEffectiveScale()
  f:ClearAllPoints()
  f:SetPoint("CENTER", UIParent, "CENTER", x * k, y * k)
end

local function SavePos(f)
  local cx, cy = f:GetCenter()
  if not cx then return end
  local es, ue = f:GetEffectiveScale(), UIParent:GetEffectiveScale()
  local ux, uy = UIParent:GetCenter()
  DB.pos[f.pieceKey] = { x = floor(cx * es / ue - ux + 0.5), y = floor(cy * es / ue - uy + 0.5) }
  PlacePiece(f)
end

local function ApplyPiece(f)
  if f:IsProtected() and InCombatLockdown() then return end
  -- the totem bar hangs on UIParent, the rest on the HUD (which carries /storm scale)
  f:SetScale(PieceScale(f) * (f.ownScale and DB.scale or 1))
  PlacePiece(f)
  if f.mover then
    f.mover.text:SetText(("%s  |cffaaaaaa%d%%|r"):format(f.pieceLabel, floor(PieceScale(f) * 100 + 0.5)))
  end
end

local function MakeMover(f, label)
  f:SetMovable(true)
  f:SetClampedToScreen(true)
  local m = CreateFrame("Frame", nil, f)
  m:SetPoint("TOPLEFT", -4, 4); m:SetPoint("BOTTOMRIGHT", 4, -4)
  m:SetFrameStrata("DIALOG")
  local bg = m:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints(); bg:SetColorTexture(COLOR.accent[1], COLOR.accent[2], COLOR.accent[3], 0.25)
  AddBorder(m):SetColor(COLOR.storm[1], COLOR.storm[2], COLOR.storm[3], 0.9)
  local t = m:CreateFontString(nil, "OVERLAY")
  t:SetFont(FONT, 11, "OUTLINE"); t:SetPoint("BOTTOM", m, "TOP", 0, 3)
  t:SetText(label); t:SetTextColor(COLOR.storm[1], COLOR.storm[2], COLOR.storm[3])
  m.text = t
  m:EnableMouse(true)
  m:EnableMouseWheel(true)
  m:RegisterForDrag("LeftButton")
  m:SetScript("OnDragStart", function()
    if f:IsProtected() and InCombatLockdown() then return end
    f:StartMoving()
  end)
  m:SetScript("OnDragStop", function() f:StopMovingOrSizing(); SavePos(f) end)
  -- mouse wheel: bigger / smaller
  m:SetScript("OnMouseWheel", function(_, delta)
    if f:IsProtected() and InCombatLockdown() then return end
    DB.scales[f.pieceKey] = floor((PieceScale(f) + delta * 0.1) * 10 + 0.5) / 10
    ApplyPiece(f)
  end)
  -- right-click: back to where it started, normal size
  m:SetScript("OnMouseUp", function(_, button)
    if button ~= "RightButton" or (f:IsProtected() and InCombatLockdown()) then return end
    DB.pos[f.pieceKey], DB.scales[f.pieceKey] = nil, nil
    ApplyPiece(f)
  end)
  m:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:SetText(label)
    GameTooltip:AddLine("Drag: move", 1, 1, 1)
    GameTooltip:AddLine("Mouse wheel: size", 1, 1, 1)
    GameTooltip:AddLine("Right-click: reset", 1, 1, 1)
    GameTooltip:Show()
  end)
  m:SetScript("OnLeave", GameTooltip_Hide)
  m:Hide()
  f.mover = m
end

-- key: used in saved settings and /storm size <key> <n>
local function RegisterPiece(f, key, label, defX, defY, ownScale)
  f.pieceKey, f.pieceLabel, f.defX, f.defY, f.ownScale = key, label, defX, defY, ownScale
  MakeMover(f, label)
  pieces[#pieces + 1] = f
  ApplyPiece(f)
end

------------------------------------------------------------------------
-- Totem bar (secure)
------------------------------------------------------------------------
local function UpdateMainIcon(b)
  local spell = b:GetAttribute("spell")
  local _, icon = SpellInfo(spell)
  b.icon:SetTexture(icon or QMARK)
  local el = b.element
  for _, fb in ipairs(b.flyout.buttons) do
    if fb:IsShown() and fb:GetAttribute("spell") == spell then
      fb.ring:SetColor(el.color[1], el.color[2], el.color[3], 1)
    else
      fb.ring:SetColor(COLOR.dim[1], COLOR.dim[2], COLOR.dim[3], 1)
    end
  end
end

local FLY_CLICK = [[
  if not down then
    local main = self:GetFrameRef("main")
    main:SetAttribute("spell", self:GetAttribute("spell"))
    self:GetParent():Hide()
  end
]]

local MAIN_CLICK = [[
  local f = self:GetFrameRef("flyout")
  if button == "RightButton" then
    if not down then
      local open = f:IsShown()
      for i = 1, 4 do
        local o = self:GetFrameRef("fly" .. i)
        if o then o:Hide() end
      end
      if not open then f:Show() end
    end
    return false
  end
  if not down then f:Hide() end
]]

local function CreateFlyButton(el, i)
  local fly = el.flyout
  local fb = MakeIcon(fly, FLY_SIZE, nil, "SecureActionButtonTemplate")
  fb:RegisterForClicks("AnyUp", "AnyDown")
  fb:SetAttribute("type", "spell")
  fb:SetPoint("BOTTOM", fly, "BOTTOM", 0, (i - 1) * FLY_SIZE)
  SecureHandlerSetFrameRef(fb, "main", el.button)
  Bar:WrapScript(fb, "OnClick", FLY_CLICK)
  fb:SetScript("OnEnter", function(self) ShowTooltip(self, self:GetAttribute("spell"), "Click: cast and set as default") end)
  fb:SetScript("OnLeave", GameTooltip_Hide)
  fly.buttons[i] = fb
  return fb
end

local function BuildTotemLists()
  local lists, seen = {}, {}
  for _, el in ipairs(ELEMENTS) do lists[el.key] = {} end
  local function add(name, key)
    if not seen[name] and known[name] and lists[key] then
      seen[name] = true
      tinsert(lists[key], name)
    end
  end
  for _, el in ipairs(ELEMENTS) do
    for _, n in ipairs(el.totems) do add(n, DB.observed[n] or el.key) end
  end
  for n, key in pairs(DB.observed) do add(n, key) end
  return lists
end

local function RebuildTotems()
  if not Bar then return end
  if InCombatLockdown() then needRebuild = true return end
  needRebuild = false
  local lists = BuildTotemLists()
  for _, el in ipairs(ELEMENTS) do
    local b, fly, list = el.button, el.flyout, lists[el.key]
    local chosen = DB.totems[el.key]
    if not (chosen and known[chosen]) then chosen = list[1] end
    for i, name in ipairs(list) do
      local fb = fly.buttons[i] or CreateFlyButton(el, i)
      fb:SetAttribute("spell", name)
      local _, icon = SpellInfo(name)
      fb.icon:SetTexture(icon or QMARK)
      fb:Show()
    end
    for i = #list + 1, #fly.buttons do fly.buttons[i]:Hide() end
    fly:SetHeight(max(1, #list * FLY_SIZE))
    if b:GetAttribute("spell") ~= chosen then b:SetAttribute("spell", chosen) end
    UpdateMainIcon(b)
  end
end

local function CreateTotemBar()
  Bar = CreateFrame("Frame", "StormcallerTotems", UIParent, "SecureHandlerBaseTemplate")
  Bar:SetSize(4 * TOTEM_SIZE + 3 * TOTEM_GAP, TOTEM_SIZE + 6)

  for i, el in ipairs(ELEMENTS) do
    local b = MakeIcon(Bar, TOTEM_SIZE, "StormcallerTotem" .. el.label, "SecureActionButtonTemplate")
    b:SetPoint("TOPLEFT", (i - 1) * (TOTEM_SIZE + TOTEM_GAP), 0)
    b:RegisterForClicks("AnyUp", "AnyDown")
    b:SetAttribute("type", "spell")
    b.element = el
    el.button = b

    -- duration bar under the icon
    local tbg = b:CreateTexture(nil, "BACKGROUND")
    tbg:SetPoint("TOPLEFT", b, "BOTTOMLEFT", 0, -3); tbg:SetPoint("TOPRIGHT", b, "BOTTOMRIGHT", 0, -3)
    tbg:SetHeight(3); tbg:SetColorTexture(0, 0, 0, 0)
    local tf = b:CreateTexture(nil, "ARTWORK")
    tf:SetPoint("TOPLEFT", tbg, "TOPLEFT"); tf:SetHeight(3)
    tf:SetColorTexture(el.color[1], el.color[2], el.color[3], 1)
    tf:Hide()
    b.timer = tf

    -- small badge when the active totem isn't the chosen one
    local badge = b.over:CreateTexture(nil, "OVERLAY", nil, 6)
    badge:SetSize(15, 15); badge:SetPoint("TOPRIGHT", 3, 3)
    badge:SetTexCoord(0.08, 0.92, 0.08, 0.92); badge:Hide()
    b.badge = badge

    b.time:SetFont(NUMFONT, 18, "THICKOUTLINE")

    local fly = CreateFrame("Frame", nil, Bar, "SecureHandlerBaseTemplate")
    fly:SetPoint("BOTTOM", b, "TOP", 0, 0)
    fly:SetSize(FLY_SIZE, 1)
    fly:SetFrameStrata("HIGH")
    fly.buttons = {}
    fly:Hide()
    el.flyout = fly
    b.flyout = fly

    SecureHandlerSetFrameRef(b, "flyout", fly)
    Bar:WrapScript(b, "OnClick", MAIN_CLICK)

    b:HookScript("OnAttributeChanged", function(self, name, value)
      if name == "spell" then
        if value then DB.totems[self.element.key] = value end
        UpdateMainIcon(self)
      end
    end)
    b:SetScript("OnEnter", function(self)
      ShowTooltip(self, self:GetAttribute("spell"), "Right-click: choose " .. el.label:lower() .. " totem")
    end)
    b:SetScript("OnLeave", GameTooltip_Hide)
  end

  for _, el in ipairs(ELEMENTS) do
    for i, other in ipairs(ELEMENTS) do
      SecureHandlerSetFrameRef(el.button, "fly" .. i, other.flyout)
    end
  end
  RegisterPiece(Bar, "totems", "Totems", 0, -235, true)
  RebuildTotems()
end

local function Observe(name, key)
  local base = (name:gsub("%s+[IVXL]+$", ""))
  if known[base] and (DB.observed[base] or STATIC_ELEMENT[base]) ~= key then
    DB.observed[base] = key
    needRebuild = true
  end
end

local function UpdateTotems(now)
  if not Bar then return end
  for _, el in ipairs(ELEMENTS) do
    local b = el.button
    local have, name, start, dur, icon, readable = TotemState(el.slot)
    if preview and el.key ~= "water" then
      have, name, start, dur, icon, readable = true, b:GetAttribute("spell") or "", now - 40, 120, nil, false
    end
    if have and name and name ~= "" then
      if readable then
        Observe(name, el.key)
        if dur and dur > 0 then DB.totemDur[(name:gsub("%s+[IVXL]+$", ""))] = dur end
      end
      local c = el.color
      b.ring:SetColor(c[1], c[2], c[3], 1)
      b.icon:SetAlpha(1)
      if dur and dur > 0 then
        local remain = start + dur - now
        SetTime(b, remain, 10)
        b.timer:SetWidth(max(1, (b:GetWidth()) * min(1, max(0, remain / dur))))
        b.timer:Show()
      else
        SetTime(b, nil); b.timer:Hide()
      end
      local chosen = b:GetAttribute("spell")
      if icon and chosen and not name:find(chosen:gsub(" Totem$", ""), 1, true) then
        b.badge:SetTexture(icon); b.badge:Show()
      else
        b.badge:Hide()
      end
    else
      b.ring:SetColor(COLOR.dim[1], COLOR.dim[2], COLOR.dim[3], 1)
      b.icon:SetAlpha(0.5)
      SetTime(b, nil); b.timer:Hide(); b.badge:Hide()
    end
  end
end

------------------------------------------------------------------------
-- HUD: Maelstrom pips, Lightning Shield, Stormstrike, cooldowns, alerts
------------------------------------------------------------------------
local PIP_W, PIP_H, PIP_GAP = 26, 9, 3
local MW_COLORS = {
  { 0.12, 0.38, 0.85 }, { 0.12, 0.38, 0.85 },
  { 0.22, 0.58, 1.00 }, { 0.22, 0.58, 1.00 },
  { 0.70, 0.95, 1.00 },
}

local function CreateMaelstrom()
  MW = CreateFrame("Frame", "StormcallerMaelstrom", HUD)
  MW:SetSize(5 * PIP_W + 4 * PIP_GAP, PIP_H)
  MW.pips = {}
  for i = 1, 5 do
    local p = CreateFrame("Frame", nil, MW)
    p:SetSize(PIP_W, PIP_H)
    p:SetPoint("LEFT", (i - 1) * (PIP_W + PIP_GAP), 0)
    local fill = p:CreateTexture(nil, "ARTWORK")
    fill:SetAllPoints()
    local sheen = p:CreateTexture(nil, "ARTWORK", nil, 1)
    sheen:SetPoint("TOPLEFT", fill); sheen:SetPoint("TOPRIGHT", fill); sheen:SetHeight(2)
    sheen:SetColorTexture(1, 1, 1, 0.25)
    p.fill, p.sheen = fill, sheen
    MW.pips[i] = p
  end

  local tbg = MW:CreateTexture(nil, "BACKGROUND")
  tbg:SetPoint("TOPLEFT", MW, "BOTTOMLEFT", 0, -3); tbg:SetPoint("TOPRIGHT", MW, "BOTTOMRIGHT", 0, -3)
  tbg:SetHeight(2); tbg:SetColorTexture(0, 0, 0, 0)
  MW.timerBg = tbg
  local tf = MW:CreateTexture(nil, "ARTWORK")
  tf:SetPoint("TOPLEFT", tbg); tf:SetHeight(2)
  tf:SetColorTexture(COLOR.storm[1], COLOR.storm[2], COLOR.storm[3], 0.9)
  MW.timer = tf

  local function MakeLabel(parent)
    local label = parent:CreateFontString(nil, "OVERLAY")
    label:SetFont(FONT, 10, "OUTLINE")
    label:SetPoint("BOTTOM", MW, "TOP", 0, 3)
    label:SetText("MAELSTROM")
    label:SetTextColor(0.75, 0.95, 1)
    local ag = label:CreateAnimationGroup()
    ag:SetLooping("BOUNCE")
    local a = ag:CreateAnimation("Alpha")
    a:SetFromAlpha(1); a:SetToAlpha(0.35); a:SetDuration(0.45)
    return label, ag
  end
  MW.MakeLabel = MakeLabel
  MW.label, MW.pulse = MakeLabel(MW)
  MW.label:Hide()

  -- Layer the game draws into (WoW: Forever hides buff stacks from addons in combat).
  MW.eng = CreateFrame("Frame", nil, MW)
  MW.eng:SetAllPoints(MW)
  MW.eng:SetFrameLevel(MW:GetFrameLevel() + 3)
end

------------------------------------------------------------------------
-- Maelstrom "engine": an AuraContainer slot filtered to the buff. The game
-- shows its button only while the buff is on you and shows each pip bar only
-- from N stacks, so the pips are right in combat without Lua ever reading
-- the (hidden) stack count. Built out of combat, never touched in combat.
------------------------------------------------------------------------
local MW_BUFF_IDS = { 408505 } -- WoW: Forever's Maelstrom Weapon buff
local mwEngine = nil -- nil: not tried, false: not available, table: built
local mwButtons = {}
local mwDiag = {}    -- what happened, saved for troubleshooting (/storm debug)

-- Build only out of combat. (The game's C_Secrets.ShouldAurasBeSecret is only
-- recorded: on Forever it never said "no", which kept the engine from ever
-- being built; some buffs can also stay hidden out of combat.)
local function AurasLocked()
  if C_Secrets and C_Secrets.ShouldAurasBeSecret then
    local ok, v = pcall(C_Secrets.ShouldAurasBeSecret)
    mwDiag.secretCheck = (not ok and "error") or (issecret(v) and "secret") or tostring(v)
  end
  return InCombatLockdown()
end

-- The game keeps one fill bar per aura button, so every part gets its own
-- container (as ShamanPower does): 5 pips, the 5-stack label, number + timer.
local function PrepButton(button, area)
  button:ClearAllPoints()
  button:SetAllPoints(area or MW)
  if button.SetMouseClickEnabled then pcall(button.SetMouseClickEnabled, button, false) end
  if button.SetMouseMotionEnabled then pcall(button.SetMouseMotionEnabled, button, false) end
  -- hide whatever the template draws itself (icon, count, border)
  for _, r in ipairs({ button:GetRegions() }) do pcall(r.SetAlpha, r, 0) end
end

local MW_PARTS = {}
local interp = Enum and Enum.StatusBarInterpolation and Enum.StatusBarInterpolation.Immediate
for i = 1, 5 do
  -- one pip, filled by the game: empty below i stacks, full from i
  MW_PARTS[#MW_PARTS + 1] = function(button)
    local bar = CreateFrame("StatusBar", nil, button)
    bar:SetAllPoints(MW.pips[i])
    bar:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
    local c = MW_COLORS[i]
    bar:SetStatusBarColor(c[1], c[2], c[3], 1)
    bar:SetMinMaxValues(i - 1, i); bar:SetValue(i - 1)
    bar:EnableMouse(false)
    local sheen = bar:CreateTexture(nil, "OVERLAY")
    sheen:SetPoint("TOPLEFT", bar:GetStatusBarTexture()); sheen:SetPoint("TOPRIGHT", bar:GetStatusBarTexture())
    sheen:SetHeight(2); sheen:SetColorTexture(1, 1, 1, 0.25)
    local ok = pcall(button.SetApplicationBar, button, bar,
      { minApplications = i - 1, maxApplications = i, interpolation = interp })
    mwDiag.bars = (mwDiag.bars or 0) + (ok and 1 or 0)
    return bar
  end
end
-- "MAELSTROM" label: a bar the game shows only at 5 stacks
MW_PARTS[#MW_PARTS + 1] = function(button)
  local five = CreateFrame("StatusBar", nil, button)
  five:SetAllPoints(MW)
  five:SetMinMaxValues(5, 5); five:SetValue(5)
  five:EnableMouse(false)
  local _, pulse = MW.MakeLabel(five)
  pulse:Play()
  pcall(button.SetApplicationBar, button, five, { minApplications = 5, maxApplications = 5 })
  return five
end
-- time left, counted down by the game
MW_PARTS[#MW_PARTS + 1] = function(button)
  local carrier = CreateFrame("Frame", nil, button)
  carrier:SetAllPoints(MW)
  carrier:EnableMouse(false)

  local dir = Enum and Enum.StatusBarTimerDirection and Enum.StatusBarTimerDirection.RemainingTime
  if dir and button.SetDurationBar then
    local tbar = CreateFrame("StatusBar", nil, button)
    tbar:SetPoint("TOPLEFT", MW.timerBg); tbar:SetPoint("BOTTOMRIGHT", MW.timerBg)
    tbar:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
    tbar:SetStatusBarColor(COLOR.storm[1], COLOR.storm[2], COLOR.storm[3], 0.9)
    tbar:EnableMouse(false)
    pcall(button.SetDurationBar, button, tbar, { direction = dir })
  end
  return carrier
end

-- Big Lightning Bolt icon (own piece): a bar filled by the game from 4 to 5
-- stacks, so it is empty below 5 and the full icon at 5. A second one is its glow.
local PROC_PARTS = {
  function(button)
    local glow = CreateFrame("StatusBar", nil, button)
    glow:SetPoint("CENTER", Proc, "CENTER")
    glow:SetSize(Proc:GetWidth() * 1.9, Proc:GetHeight() * 1.9)
    glow:SetStatusBarTexture(GLOW)
    local gt = glow:GetStatusBarTexture()
    if gt then gt:SetBlendMode("ADD") end
    glow:SetStatusBarColor(COLOR.storm[1], COLOR.storm[2], COLOR.storm[3], 1)
    glow:SetMinMaxValues(4, 5); glow:SetValue(4)
    glow:EnableMouse(false)
    local ag = glow:CreateAnimationGroup()
    ag:SetLooping("BOUNCE")
    local a = ag:CreateAnimation("Alpha")
    a:SetFromAlpha(1); a:SetToAlpha(0.3); a:SetDuration(0.5)
    ag:Play()
    pcall(button.SetApplicationBar, button, glow, { minApplications = 4, maxApplications = 5, interpolation = interp })
    return glow
  end,
  function(button)
    local bar = CreateFrame("StatusBar", nil, button)
    bar:SetAllPoints(Proc)
    bar:SetStatusBarTexture(Proc.iconFile)
    bar:SetMinMaxValues(4, 5); bar:SetValue(4)
    bar:EnableMouse(false)
    local ok = pcall(button.SetApplicationBar, button, bar, { minApplications = 4, maxApplications = 5, interpolation = interp })
    mwDiag.proc = ok
    return bar
  end,
}

local function MakeMWContainer(n, ids, build, host, area)
  host, area = host or MW.eng, area or MW
  local ok, c = pcall(CreateFrame, "AuraContainer", nil, host, "CustomAuraContainerTemplate")
  if not (ok and c and type(c.AddAuraSlot) == "function") then return nil, "no AuraContainer: " .. tostring(c) end
  c:ClearAllPoints(); c:SetAllPoints(area)
  c:SetFrameLevel(host:GetFrameLevel() + n)
  if c.SetEditModePreviewEnabled then pcall(c.SetEditModePreviewEnabled, c, false) end
  local okSlot = pcall(c.AddAuraSlot, c, "mw" .. n, "HELPFUL|PLAYER", {
    candidateFilters = { includeSpellIDs = ids },
    initializeFrame = function(button)
      mwDiag.inits = (mwDiag.inits or 0) + 1
      mwDiag.initInCombat = InCombatLockdown() and true or false
      if button.scPart then return end
      local okB, res = pcall(function() PrepButton(button, area); return build(button) end)
      if okB then
        button.scPart = res
        mwButtons[n] = button
      else
        mwDiag.err = tostring(res); Print("|cffff5555maelstrom error:|r " .. tostring(res))
      end
    end,
  })
  if not okSlot then pcall(c.SetEnabled, c, false); c:Hide(); return nil, "AddAuraSlot failed" end
  mwDiag.unitOK = pcall(c.SetUnit, c, "player")
  mwDiag.enableOK = pcall(c.SetEnabled, c, true)
  if c.UpdateAllAuras then pcall(c.UpdateAllAuras, c) end
  return c
end

local function BuildMWEngine()
  if mwEngine ~= nil then return end
  DB.mwDiag = mwDiag
  if AurasLocked() then mwDiag.waits = (mwDiag.waits or 0) + 1 return end
  mwEngine = false
  if not issecretvalue then mwDiag.state = "classic" return end -- buffs are always readable there
  if C_AddOns and C_AddOns.LoadAddOn then pcall(C_AddOns.LoadAddOn, "Blizzard_AuraContainer") end
  local ids = {}
  for _, id in ipairs(MW_BUFF_IDS) do ids[id] = true end
  if DB.mwSpellID then ids[DB.mwSpellID] = true end
  local list = {}
  for n, build in ipairs(MW_PARTS) do
    local c, err = MakeMWContainer(n, ids, build)
    if not c then mwDiag.state = err return end
    list[n] = c
  end
  for i, build in ipairs(PROC_PARTS) do
    local c, err = MakeMWContainer(#MW_PARTS + i, ids, build, Proc.eng, Proc)
    if not c then mwDiag.state = err return end
    list[#list + 1] = c
  end
  mwDiag.state = "built x" .. #list
  mwEngine = { containers = list }
end

local function UpdateMaelstrom(now)
  local aura = playerBuffs["Maelstrom Weapon"]
  if aura and aura.id and DB.mwSpellID ~= aura.id then
    DB.mwSpellID = aura.id -- remember the real ID for the engine (used from next login)
  end
  BuildMWEngine()
  if not DB.maelstrom then MW:Hide() return end
  MW:Show()

  -- With the engine the game draws pips, label and timer itself; we only draw
  -- the empty slots (and the preview while moving frames).
  -- In combat (buffs hidden) the game's bars are the truth; out of combat we
  -- also draw our own pips underneath, so the bar works even if the engine doesn't.
  if mwEngine and not preview and not buffsReadable then
    MW.eng:Show()
    for _, p in ipairs(MW.pips) do
      p.fill:SetColorTexture(0.11, 0.13, 0.17, 1); p.sheen:Hide()
    end
    MW.timer:Hide(); MW.label:Hide()
    if MW.pulse:IsPlaying() then MW.pulse:Stop() end
    return
  end
  if mwEngine then MW.eng:SetShown(not preview) end

  local stacks, remain, dur = 0, 0, 0
  if aura then
    stacks = (aura.count and aura.count > 0) and aura.count or 1
    dur = aura.dur or 0
    remain = (aura.exp and aura.exp > 0) and (aura.exp - now) or 0
  elseif not buffsReadable and MW.last then
    -- the game is hiding some buffs right now: keep what we last knew
    stacks, remain, dur = MW.last.stacks, MW.last.exp - now, MW.last.dur
    if remain <= 0 then stacks = 0 end
  end
  if aura then MW.last = { stacks = stacks, exp = now + remain, dur = dur } end
  if preview then stacks, remain, dur = 3, 20, 30 end
  stacks = min(5, stacks)

  for i, p in ipairs(MW.pips) do
    if i <= stacks then
      local c = MW_COLORS[i]
      p.fill:SetColorTexture(c[1], c[2], c[3], 1)
      p.sheen:Show()
    else
      p.fill:SetColorTexture(0.11, 0.13, 0.17, 1)
      p.sheen:Hide()
    end
  end

  if stacks > 0 and dur > 0 and remain > 0 then
    MW.timer:SetWidth(max(1, MW:GetWidth() * min(1, remain / dur)))
    MW.timer:Show()
  else
    MW.timer:Hide()
  end

  if stacks >= 5 then
    MW.label:Show()
    if not MW.pulse:IsPlaying() then MW.pulse:Play() end
  else
    MW.label:Hide()
    if MW.pulse:IsPlaying() then MW.pulse:Stop() end
  end
end

local function UpdateProc(now)
  if not DB.proc then Proc:Hide() return end
  Proc:Show()
  if mwEngine then Proc.eng:SetShown(not preview) end
  -- our own copy: the preview, and clients where the game can't draw it
  local aura = playerBuffs["Maelstrom Weapon"]
  local five = aura and (aura.count or 0) >= 5
  local on = preview or (not mwEngine and five)
  Proc.icon:SetShown(on)
  SetGlow(Proc, on, COLOR.storm)
end

local function LayoutRow()
  needLayout = false
  local items = {}
  if known["Stormstrike"] or preview then tinsert(items, ssButton) end
  for _, b in ipairs(cdButtons) do b:Hide() end
  for i, name in ipairs(DB.cooldowns) do
    if known[name] then
      local b = cdButtons[i]
      if not b then
        b = MakeIcon(Row, 34)
        b:EnableMouse(true)
        b:SetScript("OnEnter", function(self) ShowTooltip(self, self.spell) end)
        b:SetScript("OnLeave", GameTooltip_Hide)
        cdButtons[i] = b
      end
      b.spell = name
      b.wasReady = nil
      local _, icon = SpellInfo(name)
      b.icon:SetTexture(icon or QMARK)
      tinsert(items, b)
    end
  end
  ssButton:Hide()

  local gap, x = 0, 0
  for i, b in ipairs(items) do
    b:ClearAllPoints()
    b:SetPoint("LEFT", Row, "LEFT", x, 0)
    b:Show()
    x = x + b:GetWidth() + (i < #items and gap or 0)
  end
  Row:SetWidth(max(1, x))
end

-- Shield and Windfury sit on their own bar, which only shows what is missing.
-- Lightning Shield spell IDs (every rank, Classic to Wrath); the buff carries the same ID.
local LS_IDS = { [324] = true, [325] = true, [905] = true, [945] = true, [8134] = true, [10431] = true,
                 [10432] = true, [25469] = true, [25472] = true, [49280] = true, [49281] = true }

-- Ask the game directly whether the shield is on. Works even where the buff
-- list is hidden (instances, combat on WoW: Forever).
-- Returns true (there), false (the game says no) or nil (couldn't ask), plus a trace.
local function LookupShield(myId)
  if not C_UnitAuras then return nil, "no lookup" end
  local asked, trace = false, {}
  local function ask(label, fn, ...)
    if not fn then return false end
    local ok, a = pcall(fn, ...)
    if not ok then trace[#trace + 1] = label .. "=error"; return false end
    asked = true
    if issecret(a) then trace[#trace + 1] = label .. "=hidden"; return true end
    trace[#trace + 1] = label .. "=" .. (a ~= nil and "yes" or "no")
    return a ~= nil
  end
  local found = ask("byName", C_UnitAuras.GetAuraDataBySpellName, "player", "Lightning Shield", "HELPFUL")
  if myId and ask("byId", C_UnitAuras.GetPlayerAuraBySpellID, myId) then found = true end
  if found then return true, table.concat(trace, " ") end
  if asked then return false, table.concat(trace, " ") end
  return nil, table.concat(trace, " ")
end

-- Is Lightning Shield on you? Returns found, how, and the game lookup's answer.
local function HasLightningShield()
  local _, _, myId = SpellInfo("Lightning Shield")
  myId = P(myId)
  local look, trace = LookupShield(myId)
  if playerBuffs["Lightning Shield"] then return true, "buff list", look, trace end
  for name, e in pairs(playerBuffs) do
    if (e.id and (LS_IDS[e.id] or e.id == myId)) or name:find("Lightning Shield", 1, true) then
      return true, "buff list (id)", look, trace
    end
  end
  if look then return true, "game lookup", look, trace end
  return false, "not found", look, trace
end

local LS_DURATION = 600 -- seconds; used only when nothing else can tell

local function UpdateLightningShield(now)
  local b = lsButton
  if not b then return end
  b.need = false
  b.avail = known["Lightning Shield"] and true or false
  if not (b.avail or preview) then return end
  local has, how, look = HasLightningShield()
  b.how = how
  -- the game lookup has seen the shield: from now on its "no" can be trusted too
  if look == true then DB.lsLookupOK = true end
  if has then
    b.up = true
    if how ~= "game lookup" then b.seenAt = now end
  elseif b.castAt and now - b.castAt < 3 then
    b.up = true          -- just cast: the buff can arrive a moment after the cast
  elseif buffsReadable then
    b.up = false         -- the whole buff list is readable and it isn't there
  elseif look == false and DB.lsLookupOK then
    b.up = false         -- buff list hidden, but the game lookup says it's gone
  elseif b.up and b.castAt and now - b.castAt > LS_DURATION then
    b.up = false         -- nothing can tell: assume it ran out after its full length
  end                    -- otherwise keep the last state
  b.need = preview or not b.up
end

------------------------------------------------------------------------
-- Windfury weapon check
------------------------------------------------------------------------
-- Temporary-enchant IDs of every Windfury Weapon rank (Classic + later ranks).
local WF_ENCHANTS = { [283] = true, [284] = true, [525] = true, [1669] = true, [2636] = true,
                      [3785] = true, [3786] = true, [3787] = true }
local wfById = {}   -- enchant ID -> true/false, learned from the weapon tooltip
local wfSlotState = {} -- slot -> last known { wf = bool, exp = absolute time }

local function TooltipSaysWindfury(slot)
  if InCombatLockdown() then return nil end
  if C_TooltipInfo and C_TooltipInfo.GetInventoryItem then
    local ok, data = pcall(C_TooltipInfo.GetInventoryItem, "player", slot)
    if ok and data and data.lines then
      for _, line in ipairs(data.lines) do
        local t = line.leftText
        if type(t) == "string" and not issecret(t) and t:find("Windfury") then return true end
      end
      return false
    end
  end
  return nil
end

-- Returns: hasWF (true/false), seconds left (or nil), readable
local function WeaponWindfury(now)
  local ok, hasMH, mhExp, _, mhID, hasOH, ohExp, _, ohID = pcall(GetWeaponEnchantInfo)
  if not ok then return nil end
  local readableAll = true
  local best
  for _, w in ipairs({ { 16, hasMH, mhExp, mhID }, { 17, hasOH, ohExp, ohID } }) do
    local slot, has, exp, id = w[1], w[2], w[3], w[4]
    local st = wfSlotState[slot]
    if issecret(has) then
      readableAll = false
      if st and st.wf and st.exp > now then best = max(best or 0, st.exp - now) end
    elseif has then
      local isWF
      if id and not issecret(id) then
        if WF_ENCHANTS[id] then isWF = true
        elseif wfById[id] ~= nil then isWF = wfById[id]
        else
          isWF = TooltipSaysWindfury(slot)
          if isWF ~= nil then wfById[id] = isWF end
        end
      else
        isWF = TooltipSaysWindfury(slot)
      end
      if isWF == nil then isWF = st and st.wf or false; readableAll = false end
      local e = (exp and not issecret(exp)) and (now + exp / 1000) or (st and st.exp) or now
      wfSlotState[slot] = { wf = isWF, exp = e }
      if isWF then best = max(best or 0, e - now) end
    else
      wfSlotState[slot] = nil
    end
  end
  return best ~= nil, best, readableAll
end

local function UpdateWindfury(now)
  local b = wfButton
  if not b then return end
  b.need = false
  b.avail = (known["Windfury Weapon"] and DB.windfury) and true or false
  if not (b.avail or preview) then return end
  local has, left = WeaponWindfury(now)
  if has == nil then has, left = b.lastHas, b.lastLeft and (b.lastLeft - now) end
  b.lastHas, b.lastLeft = has, left and (now + left)
  local weapon = P(GetInventoryItemID("player", 16))
  b.need = preview or (weapon and not has) or false
end

-- The two buttons are secure (click to cast), so they can only be shown, hidden
-- or moved out of combat. Out of combat: only the missing ones, side by side,
-- and no bar at all while both are up. When combat starts every button you can
-- use is put in place; during combat only its picture comes and goes.
local function LayoutBuffs(forCombat)
  if InCombatLockdown() then return end
  local x = 0
  for _, b in ipairs({ lsButton, wfButton }) do
    if b.need or (forCombat and b.avail) then
      b:ClearAllPoints()
      b:SetPoint("LEFT", Buffs, "LEFT", x, 0)
      b:Show()
      x = x + b:GetWidth()
    else
      b:Hide()
    end
  end
  Buffs:SetWidth(max(1, x))
  Buffs:SetShown(x > 0)
end

local function ShowFace(b, on)
  b.icon:SetShown(on)
  b.time:SetShown(on)
  SetGlow(b, on, COLOR.gold)
end

local function UpdateBuffBar()
  if not Buffs then return end
  if not InCombatLockdown() then
    local sig = (lsButton.need and 1 or 0) + (wfButton.need and 2 or 0)
    if Buffs.sig ~= sig then Buffs.sig = sig; LayoutBuffs(false) end
  end
  ShowFace(lsButton, lsButton.need and lsButton:IsShown())
  ShowFace(wfButton, wfButton.need and wfButton:IsShown())
end

local function CreateBuffBar()
  Buffs = CreateFrame("Frame", "StormcallerBuffs", UIParent, "SecureHandlerBaseTemplate")
  Buffs:SetSize(1, 40)
  local function make(name, spell, fallback)
    local b = MakeIcon(Buffs, 40, name, "SecureActionButtonTemplate")
    b:RegisterForClicks("AnyUp", "AnyDown")
    b:SetAttribute("type", "spell")
    b:SetAttribute("spell", spell)
    b.icon:SetTexture(select(2, SpellInfo(spell)) or fallback)
    b.time:SetText("!")
    b.time:SetTextColor(COLOR.gold[1], COLOR.gold[2], COLOR.gold[3])
    b:Hide()
    return b
  end
  lsButton = make("StormcallerShieldButton", "Lightning Shield", "Interface\\Icons\\Spell_Nature_LightningShield")
  lsButton.spell = "Lightning Shield"
  wfButton = make("StormcallerWindfuryButton", "Windfury Weapon", "Interface\\Icons\\Spell_Nature_Cyclone")
  Buffs:Hide()
  RegisterPiece(Buffs, "buffs", "Shield & Windfury", 0, 20, true)
end

local function UpdateStormstrike(now)
  local b = ssButton
  if not b:IsShown() then return end
  local running, start, dur, remain = CooldownStatus("Stormstrike")
  if preview then running = false end
  ApplyCooldown(b, "Stormstrike", running, start, dur, remain)

  if running then
    b.icon:SetDesaturated(true)
    b.icon:SetVertexColor(1, 1, 1)
    b.icon:SetAlpha(0.8)
    SetTime(b, remain, 2) -- nil when secret: the game's countdown shows instead
    SetGlow(b, false)
    return
  end

  b.icon:SetDesaturated(false)
  SetTime(b, nil)
  local hasTarget = P(UnitExists("target")) and P(UnitCanAttack("player", "target")) and not P(UnitIsDead("target"))
  if preview then hasTarget = true end
  local usable, noMana = SpellUsable("Stormstrike")
  local inRange = hasTarget and SpellInRange("Stormstrike", "target")

  if not hasTarget then
    b.icon:SetVertexColor(1, 1, 1); b.icon:SetAlpha(0.6)
    b.ring:SetColor(COLOR.storm[1] * 0.5, COLOR.storm[2] * 0.5, COLOR.storm[3] * 0.5, 1)
    SetGlow(b, false)
  elseif inRange == false then
    b.icon:SetVertexColor(1, 0.35, 0.35); b.icon:SetAlpha(1)
    b.ring:SetColor(COLOR.danger[1], COLOR.danger[2], COLOR.danger[3], 1)
    SetGlow(b, false)
  elseif noMana or (usable == false and not preview) then
    b.icon:SetVertexColor(0.45, 0.55, 1); b.icon:SetAlpha(1)
    b.ring:SetColor(COLOR.dim[1], COLOR.dim[2], COLOR.dim[3], 1)
    SetGlow(b, false)
  else
    b.icon:SetVertexColor(1, 1, 1); b.icon:SetAlpha(1)
    b.ring:SetColor(COLOR.storm[1], COLOR.storm[2], COLOR.storm[3], 1)
    SetGlow(b, true, COLOR.storm)
  end
end

local function UpdateCooldowns(now)
  for _, b in ipairs(cdButtons) do
    if b:IsShown() and b.spell then
      local running, start, dur, remain = CooldownStatus(b.spell)
      local buff = playerBuffs[b.spell]
      local buffUp = buff and buff.exp and buff.exp > now
      ApplyCooldown(b, b.spell, running and not buffUp, start, dur, remain)
      if buffUp then
        -- ability is active right now: show the buff timer
        b.icon:SetDesaturated(false); b.icon:SetAlpha(1)
        SetTime(b, buff.exp - now, 5)
        b.time:SetTextColor(COLOR.storm[1], COLOR.storm[2], COLOR.storm[3])
        b.ring:SetColor(COLOR.storm[1], COLOR.storm[2], COLOR.storm[3], 1)
        SetGlow(b, true, COLOR.storm)
        b.wasReady = false
      elseif running then
        b.icon:SetDesaturated(true); b.icon:SetAlpha(0.8)
        SetTime(b, remain, 5) -- nil when secret: the game's countdown shows instead
        b.ring:SetColor(COLOR.dim[1], COLOR.dim[2], COLOR.dim[3], 1)
        SetGlow(b, false)
        b.wasReady = false
      else
        if b.wasReady == false then b.readyAt = now end -- just came off cooldown
        b.wasReady = true
        b.icon:SetDesaturated(false); b.icon:SetAlpha(1)
        SetTime(b, nil)
        b.ring:SetColor(COLOR.gold[1], COLOR.gold[2], COLOR.gold[3], 1)
        SetGlow(b, b.readyAt and (now - b.readyAt) < 2.5, COLOR.gold)
      end
    end
  end
end

------------------------------------------------------------------------
-- Alerts (poison / disease / fear)
------------------------------------------------------------------------
local function GroupUnits()
  local units = {}
  if IsInRaid() then
    for i = 1, GetNumGroupMembers() do units[#units + 1] = "raid" .. i end
  else
    units[1] = "player"
    for i = 1, GetNumSubgroupMembers() do units[#units + 1] = "party" .. i end
  end
  return units
end

local function ScanGroup()
  scan.poison, scan.disease, scan.fear = 0, 0, 0
  for _, unit in ipairs(GroupUnits()) do
    if P(UnitExists(unit)) and P(UnitIsConnected(unit)) and not P(UnitIsDeadOrGhost(unit)) then
      local p, d, f = false, false, false
      for i = 1, 40 do
        local name, _, dtype = AuraAt(unit, i, "HARMFUL")
        if name == nil then break end
        if dtype == "Poison" then p = true
        elseif dtype == "Disease" then d = true end
        if name and IsFearLike(name) then f = true end
      end
      if p then scan.poison = scan.poison + 1 end
      if d then scan.disease = scan.disease + 1 end
      if f then scan.fear = scan.fear + 1 end
    end
  end
end

local function CreateAlerts()
  AlertRow = CreateFrame("Frame", "StormcallerAlerts", HUD)
  AlertRow:SetSize(1, 40)
  for _, def in ipairs(ALERTS) do
    local b = MakeIcon(AlertRow, 40)
    local label = b:CreateFontString(nil, "OVERLAY")
    label:SetFont(FONT, 11, "OUTLINE")
    label:SetPoint("TOP", b, "BOTTOM", 0, -4)
    label:SetText(def.label)
    label:SetTextColor(COLOR.danger[1], COLOR.danger[2], COLOR.danger[3])
    b.ring:SetColor(COLOR.danger[1], COLOR.danger[2], COLOR.danger[3], 1)
    b.def = def
    b:Hide()
    alertButtons[#alertButtons + 1] = b
  end
end

local function UpdateAlerts(now)
  local shown, anyNew = {}, false
  for _, b in ipairs(alertButtons) do
    local def = b.def
    local n = scan[def.key] or 0
    local active = false
    if DB.alerts[def.key] and known[def.totem] and not TotemUp(def.slot, def.prefix) then
      if def.key == "fear" then
        active = n > 0 or now < fearIncomingUntil
      else
        active = n > 0
      end
    end
    if preview then active, n = true, 2 end

    if active then
      if not alertWasActive[def.key] then anyNew = true end
      local _, icon = SpellInfo(def.totem)
      b.icon:SetTexture(icon or QMARK)
      b.count:SetText(n > 1 and n or "")
      SetGlow(b, true, COLOR.danger)
      shown[#shown + 1] = b
    else
      SetGlow(b, false)
      b:Hide()
    end
    alertWasActive[def.key] = active
  end

  local w = #shown * 40 + max(0, #shown - 1) * 14
  AlertRow:SetWidth(max(40, w))
  for i, b in ipairs(shown) do
    b:ClearAllPoints()
    b:SetPoint("LEFT", AlertRow, "LEFT", (i - 1) * 54, 0)
    b:Show()
  end

  if anyNew and DB.sound and not preview and now - lastSound > 4 then
    lastSound = now
    PlaySound((SOUNDKIT and SOUNDKIT.RAID_WARNING) or 8959, "Master")
  end
  return #shown > 0
end

------------------------------------------------------------------------
-- HUD construction
------------------------------------------------------------------------
local function CreateHUD()
  -- invisible holder: carries the overall scale and the out-of-combat fade
  HUD = CreateFrame("Frame", "StormcallerHUD", UIParent)
  HUD:SetSize(1, 1)
  HUD:SetPoint("CENTER")
  HUD:SetScale(DB.scale)

  CreateMaelstrom()

  Row = CreateFrame("Frame", "StormcallerIcons", HUD)
  Row:SetSize(48, 48)

  -- big Lightning Bolt icon at 5 Maelstrom stacks
  Proc = CreateFrame("Frame", "StormcallerProc", HUD)
  Proc:SetSize(64, 64)
  Proc.iconFile = select(2, SpellInfo("Lightning Bolt")) or 136048
  local pi = Proc:CreateTexture(nil, "ARTWORK")
  pi:SetAllPoints(); pi:SetTexture(Proc.iconFile); pi:Hide()
  Proc.icon = pi
  local pg = Proc:CreateTexture(nil, "OVERLAY")
  pg:SetTexture(GLOW); pg:SetBlendMode("ADD")
  pg:SetPoint("CENTER"); pg:SetSize(64 * 1.9, 64 * 1.9); pg:Hide()
  local ag = pg:CreateAnimationGroup()
  ag:SetLooping("BOUNCE")
  local a = ag:CreateAnimation("Alpha")
  a:SetFromAlpha(1); a:SetToAlpha(0.3); a:SetDuration(0.5)
  Proc.glow, Proc.glowAnim = pg, ag
  Proc.eng = CreateFrame("Frame", nil, Proc)
  Proc.eng:SetAllPoints(Proc)
  Proc.eng:SetFrameLevel(Proc:GetFrameLevel() + 3)

  ssButton = MakeIcon(Row, 48)
  ssButton.icon:SetTexture(select(2, SpellInfo("Stormstrike")) or "Interface\\Icons\\Ability_Shaman_Stormstrike")
  ssButton.time:SetFont(NUMFONT, 26, "THICKOUTLINE")
  ssButton:EnableMouse(true)
  ssButton:SetScript("OnEnter", function(self) ShowTooltip(self, "Stormstrike") end)
  ssButton:SetScript("OnLeave", GameTooltip_Hide)

  CreateAlerts()
  LayoutRow()

  RegisterPiece(MW, "maelstrom", "Maelstrom", 0, -121)
  RegisterPiece(Row, "icons", "Icons", 0, -160)
  RegisterPiece(AlertRow, "alerts", "Alerts", 0, -60)
  RegisterPiece(Proc, "bolt", "Lightning Bolt", 0, 100)
end

------------------------------------------------------------------------
-- Main loop
------------------------------------------------------------------------
local function CollectPlayerBuffs()
  for _, v in pairs(playerBuffs) do v.seen = false end
  buffsReadable = true
  for i = 1, 40 do
    local name, count, _, dur, exp, _, id = AuraAt("player", i, "HELPFUL")
    if name == nil then break end
    if name == false then
      buffsReadable = false -- this buff is hidden from addons right now
    else
      local e = playerBuffs[name]
      if not e then e = {}; playerBuffs[name] = e end
      e.count, e.dur, e.exp, e.seen, e.id = count, dur or 0, exp or 0, true, id
    end
  end
  for k, v in pairs(playerBuffs) do if not v.seen then playerBuffs[k] = nil end end
end

-- Run one part of the update; if it fails, say so once and keep the rest going.
local reported = {}
local function Safe(key, fn, now)
  local ok, res = pcall(fn, now)
  if ok then return res end
  if not reported[key] then
    reported[key] = true
    Print("|cffff5555" .. key .. " error:|r " .. tostring(res))
  end
end

local elapsed = 0
local function OnUpdate(_, dt)
  elapsed = elapsed + dt
  if elapsed < 0.08 then return end
  elapsed = 0
  local now = GetTime()

  if needRebuild and not InCombatLockdown() then Safe("totem list", RebuildTotems) end
  if needLayout then Safe("layout", LayoutRow) end
  if scanDirty and now - lastScan > 0.25 then
    scanDirty, lastScan = false, now
    Safe("group scan", ScanGroup)
  end

  Safe("buffs", CollectPlayerBuffs)
  Safe("totems", UpdateTotems, now)
  Safe("maelstrom", UpdateMaelstrom, now)
  Safe("proc", UpdateProc, now)
  Safe("lightning shield", UpdateLightningShield, now)
  Safe("windfury", UpdateWindfury, now)
  Safe("buff bar", UpdateBuffBar, now)
  Safe("stormstrike", UpdateStormstrike, now)
  Safe("cooldowns", UpdateCooldowns, now)
  local alerting = Safe("alerts", UpdateAlerts, now)

  local fight = InCombatLockdown() or P(UnitAffectingCombat("player"))
  local a = (fight or alerting or preview) and 1 or DB.oocAlpha
  HUD:SetAlpha(a)
  -- the totem bar is a protected frame: only touch it out of combat
  if Bar and Bar.alpha ~= a and not InCombatLockdown() then
    Bar.alpha = a
    Bar:SetAlpha(a)
  end
  if Buffs and Buffs.alpha ~= a and not InCombatLockdown() then
    Buffs.alpha = a
    Buffs:SetAlpha(a)
  end
end

------------------------------------------------------------------------
-- Slash commands
------------------------------------------------------------------------
local function SetLocked(locked)
  DB.locked = locked
  preview = not locked
  for _, f in ipairs(pieces) do f.mover:SetShown(not locked) end
  needLayout = true
end

local function ApplyScale()
  if InCombatLockdown() then Print("can't rescale in combat.") return end
  HUD:SetScale(DB.scale)
  for _, f in ipairs(pieces) do ApplyPiece(f) end
end

local function onoff(v) return v and "|cff55ff55on|r" or "|cffff5555off|r" end

SLASH_STORMCALLER1 = "/storm"
SLASH_STORMCALLER2 = "/stormcaller"
SlashCmdList.STORMCALLER = function(msg)
  local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
  cmd = cmd:lower()
  if cmd == "unlock" or cmd == "move" then
    SetLocked(false); Print("unlocked - drag a box to move it, mouse wheel to resize, right-click to reset. /storm lock when done.")
  elseif cmd == "lock" then
    SetLocked(true); Print("locked.")
  elseif cmd == "scale" or cmd == "size" then
    local a, b = rest:match("^(%S*)%s*(%S*)$")
    local n, key = tonumber(a), nil
    if not n then key, n = a and a:lower(), tonumber(b) end
    if key and key ~= "" then
      local f
      for _, p in ipairs(pieces) do if p.pieceKey == key then f = p end end
      if not f then
        local keys = {}
        for _, p in ipairs(pieces) do keys[#keys + 1] = p.pieceKey end
        Print("pieces: " .. table.concat(keys, ", "))
      elseif n and n >= 0.4 and n <= 3 then
        if InCombatLockdown() then Print("can't resize in combat.") return end
        DB.scales[key] = n; ApplyPiece(f); Print(f.pieceLabel .. " size " .. n)
      else Print("usage: /storm size " .. key .. " 0.4 - 3") end
    elseif n and n >= 0.5 and n <= 2.5 then DB.scale = n; ApplyScale(); Print("overall scale " .. n)
    else Print("usage: /storm scale 0.5 - 2.5   or   /storm size <piece> 0.4 - 3") end
  elseif cmd == "proc" or cmd == "bolt" then
    DB.proc = not DB.proc; Print("lightning bolt icon " .. onoff(DB.proc))
  elseif cmd == "alpha" then
    local n = tonumber(rest)
    if n and n >= 0 and n <= 1 then DB.oocAlpha = n; Print("out-of-combat opacity " .. n)
    else Print("usage: /storm alpha 0 - 1") end
  elseif cmd == "sound" then
    DB.sound = not DB.sound; Print("alert sound " .. onoff(DB.sound))
  elseif cmd == "maelstrom" or cmd == "mw" then
    DB.maelstrom = not DB.maelstrom; Print("maelstrom bar " .. onoff(DB.maelstrom))
  elseif cmd == "debug" then
    local d = mwDiag
    local firstErr
    local function sv(f, m)
      if not f then return "-" end
      local ok, v = pcall(f[m], f)
      if not ok then firstErr = firstErr or tostring(v); return "err" end
      if issecret(v) then return "secret" end
      return tostring(v)
    end
    Print(("maelstrom engine: %s  secretCheck=" .. tostring(d.secretCheck) .. "  waits=%s inits=%s(inCombat=%s) bars=%s unit=%s enable=%s err=%s")
      :format(tostring(d.state), tostring(d.waits), tostring(d.inits), tostring(d.initInCombat), tostring(d.bars),
              tostring(d.unitOK), tostring(d.enableOK), tostring(d.err)))
    local c = mwEngine and mwEngine.containers and mwEngine.containers[1]
    Print(("container shown=%s visible=%s  eng visible=%s  buttons=%d")
      :format(sv(c, "IsShown"), sv(c, "IsVisible"), sv(MW.eng, "IsVisible"), #mwButtons))
    Print("in combat=" .. tostring(InCombatLockdown()) ..
          "  buffs readable=" .. tostring(buffsReadable) .. (firstErr and ("  first error: " .. firstErr) or ""))
    if lsButton then
      local has, how, look, trace = HasLightningShield()
      local names = {}
      for n, e in pairs(playerBuffs) do names[#names + 1] = n .. "#" .. tostring(e.id) end
      local at = lsButton.castAt
      Print(("shield: found=%s (%s) up=%s missing=%s  lookup=%s [%s] trusted=%s  cast=%s  your buffs: %s")
        :format(tostring(has), how, tostring(lsButton.up), tostring(lsButton.need), tostring(look), trace,
                tostring(DB.lsLookupOK or false), at and (floor(GetTime() - at) .. "s ago") or "-",
                table.concat(names, ", ")))
    end
    for _, name in ipairs(DB.cooldowns) do
      local _, _, id = SpellInfo(name)
      local at = cdMem.castAt[name]
      Print(("cd %s: known=%s id=%s length=%s cast=%s  %s"):format(name, tostring(known[name] or false),
        tostring(id), tostring(cdMem.dur[name] or "?"), at and (floor(GetTime() - at) .. "s ago") or "-",
        tostring(cdTrace[name] or "not checked")))
    end
  elseif cmd == "wf" or cmd == "windfury" then
    DB.windfury = not DB.windfury; Print("windfury warning " .. onoff(DB.windfury)); needLayout = true
  elseif cmd == "poison" or cmd == "disease" or cmd == "fear" or cmd == "tremor" then
    local k = (cmd == "tremor") and "fear" or cmd
    DB.alerts[k] = not DB.alerts[k]; Print(k .. " alert " .. onoff(DB.alerts[k]))
  elseif cmd == "cd" then
    local sub, name = rest:match("^(%S+)%s*(.-)$")
    sub = sub and sub:lower()
    if sub == "add" and name ~= "" then
      tinsert(DB.cooldowns, name); needLayout = true; Print("tracking " .. name)
    elseif sub == "remove" and name ~= "" then
      for i = #DB.cooldowns, 1, -1 do
        if DB.cooldowns[i]:lower() == name:lower() then table.remove(DB.cooldowns, i) end
      end
      needLayout = true; Print("removed " .. name)
    else
      Print("cooldowns: " .. table.concat(DB.cooldowns, ", "))
      Print("/storm cd add <spell>  |  /storm cd remove <spell>")
    end
  elseif cmd == "reset" then
    if InCombatLockdown() then Print("can't reset in combat.") return end
    wipe(DB.pos); wipe(DB.scales)
    for _, f in ipairs(pieces) do ApplyPiece(f) end
    Print("positions and sizes reset.")
  else
    Print("commands:")
    print("  /storm unlock | lock - move and resize each piece (shows a preview)")
    print("  /storm scale <n> - everything   /storm size <piece> <n> - one piece")
    print("  /storm alpha <0-1>   /storm bolt " .. onoff(DB.proc) .. " - Lightning Bolt icon at 5 stacks")
    print("  /storm sound " .. onoff(DB.sound) .. "   /storm mw " .. onoff(DB.maelstrom) .. "   /storm wf " .. onoff(DB.windfury))
    print("  /storm poison " .. onoff(DB.alerts.poison) .. "  disease " .. onoff(DB.alerts.disease) .. "  tremor " .. onoff(DB.alerts.fear))
    print("  /storm cd [add|remove] <spell>   /storm reset")
  end
end

------------------------------------------------------------------------
-- Events
------------------------------------------------------------------------
local function CopyDefaults(src, dst)
  for k, v in pairs(src) do
    if dst[k] == nil then
      if type(v) == "table" then
        dst[k] = {}
        CopyDefaults(v, dst[k])
      else
        dst[k] = v
      end
    elseif type(v) == "table" and type(dst[k]) == "table" and k == "alerts" then
      CopyDefaults(v, dst[k])
    end
  end
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("ADDON_LOADED")
ev:RegisterEvent("PLAYER_LOGIN")
-- If the game ever blocks Stormcaller again, record exactly what it was.
pcall(ev.RegisterEvent, ev, "ADDON_ACTION_FORBIDDEN")
pcall(ev.RegisterEvent, ev, "ADDON_ACTION_BLOCKED")
ev:SetScript("OnEvent", function(self, event, ...)
  if event == "ADDON_LOADED" then
    if ... == ADDON then
      StormcallerDB = StormcallerDB or {}
      DB = StormcallerDB
      CopyDefaults(DEFAULTS, DB)
      -- 1.0.2: Fire Nova joined the default cooldowns; add it once to saved lists
      if not DB.addedFireNova then
        DB.addedFireNova = true
        local has, at = false, #DB.cooldowns + 1
        for i, n in ipairs(DB.cooldowns) do
          if n == "Fire Nova" then has = true end
          if n == "Earth Shock" then at = i + 1 end
        end
        if not has then tinsert(DB.cooldowns, at, "Fire Nova") end
      end
      cdMem.dur = DB.cdDur
    end

  elseif event == "PLAYER_LOGIN" then
    ScanSpellbook()
    CreateHUD()
    if InCombatLockdown() then
      needRebuild = true
      self.pendingBar = true
    else
      CreateTotemBar()
      CreateBuffBar()
    end
    SetLocked(DB.locked)
    HUD:SetScript("OnUpdate", OnUpdate)
    -- some events are restricted on newer clients: register each one on its own
    for _, e in ipairs({ "SPELLS_CHANGED", "LEARNED_SPELL_IN_TAB", "PLAYER_REGEN_ENABLED", "PLAYER_REGEN_DISABLED",
                         "UNIT_AURA", "GROUP_ROSTER_UPDATE", "SPELL_UPDATE_COOLDOWN",
                         "UNIT_SPELLCAST_SUCCEEDED", "PLAYER_TOTEM_UPDATE", "PLAYER_DEAD",
                         "PLAYER_ENTERING_WORLD" }) do
      pcall(self.RegisterEvent, self, e)
    end
    -- The combat log is off-limits to addons on the modern engine (WoW: Forever):
    -- registering for it there is a forbidden action. Only use it on classic clients.
    if not issecretvalue then pcall(self.RegisterEvent, self, "COMBAT_LOG_EVENT_UNFILTERED") end
    -- On the modern engine the game draws the countdown during combat, and it
    -- only does so with "Show Numbers for Cooldowns" on.
    -- (only a hint: an addon changing game settings can be blocked as protected)
    if issecretvalue and GetCVarBool and not GetCVarBool("countdownForCooldowns") then
      Print("tip: turn on |cffffd100Show Numbers for Cooldowns|r in the game's options so cooldown timers can show in combat.")
    end

  elseif event == "ADDON_ACTION_FORBIDDEN" or event == "ADDON_ACTION_BLOCKED" then
    local who, fn = ...
    if who == ADDON and DB then
      DB.blockLog = DB.blockLog or {}
      tinsert(DB.blockLog, { event = event, fn = tostring(fn), combat = InCombatLockdown() and true or false,
                             when = date and date("%Y-%m-%d %H:%M:%S") or "" })
      while #DB.blockLog > 20 do table.remove(DB.blockLog, 1) end
      Print("|cffff5555blocked:|r " .. tostring(fn) .. " - please tell the author.")
    end

  elseif event == "PLAYER_REGEN_DISABLED" then
    -- fires just before combat lockdown starts: last safe moment to show the bar fully
    if Bar and not InCombatLockdown() then Bar.alpha = 1; Bar:SetAlpha(1) end
    if Buffs and not InCombatLockdown() then
      Buffs.alpha = 1; Buffs:SetAlpha(1)
      LayoutBuffs(true); Buffs.sig = nil -- lay it out again after combat
    end

  elseif event == "SPELL_UPDATE_COOLDOWN" then
    -- the one moment isOnGCD can be trusted: latch it for every spell we show
    CooldownStatus("Stormstrike", true)
    ssButton.cdDirty = true
    for _, b in ipairs(cdButtons) do
      if b.spell then CooldownStatus(b.spell, true); b.cdDirty = true end
    end

  elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
    local unit, _, spellID = ...
    if unit ~= "player" or not plain(spellID) or not spellID then return end
    local name = SpellInfo(spellID)
    if not name or not plain(name) then return end
    local base = (name:gsub("%s+[IVXL]+$", ""))
    if base == "Stormstrike" then NoteCast(base); ssButton.cdDirty = true end
    if base == "Lightning Shield" and lsButton then lsButton.castAt, lsButton.up = GetTime(), true end
    for _, b in ipairs(cdButtons) do
      if b.spell == name or b.spell == base then NoteCast(b.spell); b.cdDirty = true end
    end
    local key = DB.observed[base] or STATIC_ELEMENT[base]
    if key then
      for _, el in ipairs(ELEMENTS) do
        if el.key == key then
          local _, icon = SpellInfo(base)
          shadowTotems[el.slot] = { name = base, start = GetTime(), dur = DB.totemDur[base] or 120, icon = icon }
        end
      end
    elseif base:find("Totemic Call", 1, true) or base:find("Totemic Recall", 1, true) then
      wipe(shadowTotems)
    end

  elseif event == "PLAYER_TOTEM_UPDATE" then
    -- A totem slot changed. If we didn't just place a totem there, the old one
    -- is gone: killed, out of range, timed out or replaced by something else.
    local slot = ...
    if plain(slot) and type(slot) == "number" then
      local s = shadowTotems[slot]
      if s and GetTime() - s.start > 0.5 then shadowTotems[slot] = nil end
    end

  elseif event == "PLAYER_DEAD" or event == "PLAYER_ENTERING_WORLD" then
    -- dying or changing zones takes all your totems with it
    wipe(shadowTotems)

  elseif event == "SPELLS_CHANGED" or event == "LEARNED_SPELL_IN_TAB" then
    ScanSpellbook()
    needRebuild, needLayout = true, true

  elseif event == "PLAYER_REGEN_ENABLED" then
    if self.pendingBar then
      self.pendingBar = nil
      CreateTotemBar()
      CreateBuffBar()
      if not DB.locked then Bar.mover:Show(); Buffs.mover:Show() end
    end
    if needRebuild then RebuildTotems() end

  elseif event == "UNIT_AURA" then
    local unit = ...
    if unit == "player" or (unit and (unit:find("^party") or unit:find("^raid"))) then
      scanDirty = true
    end

  elseif event == "GROUP_ROSTER_UPDATE" then
    scanDirty = true

  elseif event == "COMBAT_LOG_EVENT_UNFILTERED" then
    if not CombatLogGetCurrentEventInfo then return end
    local ok, _, sub, _, _, _, srcFlags, _, _, _, _, _, _, spellName = pcall(CombatLogGetCurrentEventInfo)
    if not ok or not plain(sub, srcFlags, spellName) then return end
    if (sub == "SPELL_CAST_START" or sub == "SPELL_CAST_SUCCESS")
       and srcFlags and bit.band(srcFlags, COMBATLOG_OBJECT_REACTION_HOSTILE) > 0
       and P(UnitAffectingCombat("player")) and IsFearLike(spellName) then
      fearIncomingUntil = GetTime() + 8
    end
  end
end)
