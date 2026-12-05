-------------------------------------------------------------------------------
--  BtothedogSync
--  Liest Charakterdaten über die normale Addon-Schnittstelle und legt sie in
--  BtothedogSyncDB ab. WoW schreibt die Datei beim Ausloggen / /reload nach
--  WTF\Account\<Konto>\SavedVariables\BtothedogSync.lua – der Uploader auf dem
--  PC schickt sie von dort an die private Charakter-Seite.
--  Nur lesen: keine Aktionen, keine geschützten Funktionen, keine Chat-Hooks.
-------------------------------------------------------------------------------
local ADDON = ...
local VERSION = 5

-------------------------------------------------------------------------------
--  Quest-Liste für Raid-Vorbereitung (Attunements, Schlüssel).
--  Einfach Zeilen ergänzen: { id = <QuestID>, name = "...", group = "...", faction = "Horde"|"Alliance"|nil }
--  IDs aus Wowhead Classic; Forever übernimmt die Classic-Quests mit gleichen IDs.
--  Zusätzlich werden ALLE abgeschlossenen Quest-IDs gespeichert (questsDone),
--  fehlt hier also eine Quest, steht sie trotzdem in den Rohdaten.
-------------------------------------------------------------------------------
local QUESTS = {
  { id = 7848, name = "Attunement to the Core", group = "Molten Core" },
  { id = 7487, name = "Attunement to the Core (alte ID)", group = "Molten Core" },
  { id = 4743, name = "Seal of Ascension", group = "Schwarzfelsspitze (UBRS-Schlüssel)" },
  { id = 6602, name = "Blood of the Black Dragon Champion", group = "Onyxia", faction = "Horde" },
  { id = 6502, name = "Drakefire Amulet", group = "Onyxia", faction = "Alliance" },
  { id = 7761, name = "Blackhand's Command", group = "Pechschwingenhort (BWL)" },
}

local f = CreateFrame("Frame")
local db, me, key

local function now() return time() end
local function try(fn, ...)
  if type(fn) ~= "function" then return end
  local ok, a, b, c, d, e, g, h, i, j, k, l, m = pcall(fn, ...)
  if ok then return a, b, c, d, e, g, h, i, j, k, l, m end
end
-- Forever (moderner Client) kann in geschützten Situationen "Secret Values" liefern -> verwerfen
local function clean(v)
  if v ~= nil and issecretvalue and issecretvalue(v) then return nil end
  return v
end
local function num(v) v = clean(v); return type(v) == "number" and v or nil end
local function round(v, d) v = num(v); if not v then return nil end local m = 10 ^ (d or 2); return math.floor(v * m + 0.5) / m end

local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo

-- Gegenstände: Name + Qualität einmal global merken, Charaktere speichern nur IDs
local pendingItems = {}
local function remember(id)
  if not id or id == 0 then return end
  local it = db.items[id]
  if it and it.n then return end
  local name, _, quality = try(getInfo, id)
  if name then db.items[id] = { n = name, q = quality }
  else pendingItems[id] = true; db.items[id] = db.items[id] or {} end
end

local function itemIdFromLink(link)
  return link and tonumber(link:match("item:(%-?%d+)"))
end

-------------------------------------------------------------------------------
--  Itemlinks zerlegen + Details
--  item:itemID:enchantID:gem1:gem2:gem3:gem4:suffixID:uniqueID:linkLevel:specID:
--       modifiersMask:itemContext:numBonusIDs:bonusID...
-------------------------------------------------------------------------------
local function parseLink(link)
  if type(link) ~= "string" then return nil end
  local s = link:match("item:[%-%d:]*")
  if not s then return nil end
  local p = { strsplit(":", s) }
  local function n(i) return tonumber(p[i]) end
  local out = { raw = s, id = n(2), enchant = n(3) or 0, suffix = n(8) or 0, unique = n(9) or 0, linkLevel = n(10) }
  local gems = {}
  for i = 4, 7 do if n(i) and n(i) ~= 0 then gems[#gems + 1] = n(i) end end
  if #gems > 0 then out.gems = gems end
  local nb = n(14)
  if nb and nb > 0 then
    out.bonus = {}
    for i = 15, 14 + nb do if n(i) then out.bonus[#out.bonus + 1] = n(i) end end
  end
  if n(13) and n(13) ~= 0 then out.context = n(13) end
  return out
end

-- Tooltip als Textzeilen lesen. Modern: C_TooltipInfo, sonst versteckter GameTooltip.
local scanTip
local function tipLinesLegacy(setter, ...)
  if not scanTip then
    scanTip = CreateFrame("GameTooltip", "BtothedogSyncScanTip", nil, "GameTooltipTemplate")
  end
  scanTip:SetOwner(WorldFrame, "ANCHOR_NONE")
  scanTip:ClearLines()
  if not pcall(scanTip[setter], scanTip, ...) then return nil end
  local lines = {}
  for i = 1, scanTip:NumLines() do
    local l = _G["BtothedogSyncScanTipTextLeft" .. i]
    local r = _G["BtothedogSyncScanTipTextRight" .. i]
    local lt, rt = l and l:GetText(), r and r:IsShown() and r:GetText()
    if lt then
      local cr, cg, cb = l:GetTextColor()
      lines[#lines + 1] = { text = lt, right = rt, r = cr, g = cg, b = cb }
    end
  end
  scanTip:Hide()
  return lines
end

local TT = C_TooltipInfo
local LT = Enum and Enum.TooltipDataLineType or {}
local function tipLines(kind, a, b)
  -- kind: "inv" (unit, slot), "bag" (bag, slot), "link" (hyperlink)
  if TT then
    local data
    if kind == "inv" then data = try(TT.GetInventoryItem, a, b)
    elseif kind == "bag" then data = try(TT.GetBagItem, a, b)
    else data = try(TT.GetHyperlink, a) end
    if data and data.lines then
      local lines = {}
      for _, ln in ipairs(data.lines) do
        local lt = clean(ln.leftText)
        if type(lt) == "string" and lt ~= "" then
          local c = ln.leftColor
          lines[#lines + 1] = { text = lt, right = clean(ln.rightText), type = ln.type,
            r = c and c.r, g = c and c.g, b = c and c.b }
        end
      end
      return lines
    end
  end
  if kind == "inv" then return tipLinesLegacy("SetInventoryItem", a, b)
  elseif kind == "bag" then return tipLinesLegacy("SetBagItem", a, b)
  else return tipLinesLegacy("SetHyperlink", a) end
end

local function isGreen(l) return l.r and l.g and l.b and l.r < 0.2 and l.g > 0.9 and l.b < 0.2 end
local ENCH_PAT = ENCHANTED_TOOLTIP_LINE and ("^" .. ENCHANTED_TOOLTIP_LINE:gsub("%%s", "(.+)") .. "$")

-- Verzauberungstext suchen: Zeilentyp -> "Verzaubert: X" -> Vergleich mit dem unverzauberten Item
local function findEnchantText(lines, itemId)
  if not lines then return nil end
  for _, l in ipairs(lines) do
    if LT.ItemEnchantmentPermanent and l.type == LT.ItemEnchantmentPermanent then
      return (ENCH_PAT and l.text:match(ENCH_PAT)) or l.text, "linetype"
    end
  end
  if ENCH_PAT then
    for _, l in ipairs(lines) do
      local m = l.text:match(ENCH_PAT)
      if m then return m, "pattern" end
    end
  end
  local base = itemId and tipLines("link", "item:" .. itemId)
  if base then
    local seen = {}
    for _, l in ipairs(base) do seen[l.text] = true end
    for _, l in ipairs(lines) do
      if isGreen(l) and not seen[l.text] and not l.text:find("^%(") and not l.text:find(":") then
        return l.text, "diff"
      end
    end
  end
end

local function findTempEnchant(lines)
  for _, l in ipairs(lines or {}) do
    if LT.ItemEnchantmentTemporary and l.type == LT.ItemEnchantmentTemporary then return l.text end
  end
end

local function tipText(lines)
  local out = {}
  for i, l in ipairs(lines or {}) do out[i] = l.right and (l.text .. "\t" .. l.right) or l.text end
  return out
end

local function itemStats(link)
  local fn = (C_Item and C_Item.GetItemStats) or GetItemStats
  local st = try(fn, link)
  if type(st) ~= "table" then return nil end
  local out, any = {}, false
  for k, v in pairs(st) do
    v = num(v)
    if type(k) == "string" and v then out[k] = v; any = true end
  end
  return any and out or nil
end

-- Details zu einem Gegenstand; lines = Tooltipzeilen (optional)
local function itemDetail(link, lines)
  local p = parseLink(link)
  if not p or not p.id then return nil end
  local d = { link = link, id = p.id, enchantID = p.enchant, suffixID = p.suffix, uniqueID = p.unique,
              gems = p.gems, bonusIDs = p.bonus, context = p.context, linkString = p.raw }
  local name, _, quality, ilvl, minLevel, itype, isub, _, equipLoc, _, sell, classID, subclassID, bindType = try(getInfo, link)
  d.name, d.quality, d.itemLevel, d.minLevel = clean(name), quality, ilvl, minLevel
  d.type, d.subType, d.equipLoc, d.classID, d.subclassID, d.bindType, d.sellPrice = itype, isub, equipLoc, classID, subclassID, bindType, sell
  if C_Item and C_Item.GetDetailedItemLevelInfo then
    local eff = try(C_Item.GetDetailedItemLevelInfo, link)
    if eff and eff ~= ilvl then d.itemLevelEffective = eff end
  end
  d.stats = itemStats(link)
  if lines then
    d.tooltip = tipText(lines)
    if p.enchant ~= 0 then
      local txt, how = findEnchantText(lines, p.id)
      d.enchantText, d.enchantSource = txt, how
    end
    d.tempEnchant = findTempEnchant(lines)
  end
  remember(p.id)
  return d
end

local function isEquippable(link)
  local fn = (C_Item and C_Item.IsEquippableItem) or IsEquippableItem
  return try(fn, link) and true or false
end

-------------------------------------------------------------------------------
--  Grunddaten
-------------------------------------------------------------------------------
-- Forever: Charaktere tragen einen Nachnamen, UnitName liefert (Vorname, Nachname).
-- Der Vorname ist nicht eindeutig ("Btothedog Two", "Btothedog Dev", ...).
-- In geschützten Inhalten kann der Name ein Secret sein -> dann nil.
local function fullName()
  local first, surname = (UnitNameUnmodified or UnitName)("player")
  if issecretvalue and (issecretvalue(first) or issecretvalue(surname)) then return nil end
  if type(surname) ~= "string" or surname == "" then return first end
  local sep = Constants and Constants.CharacterNameSeparatorConsts
    and Constants.CharacterNameSeparatorConsts.CHARACTERNAME_SURNAME_SEPARATOR or " "
  local tail = sep .. surname
  if first:sub(-#tail) == tail then return first end
  return first .. tail
end

-- Gold: GetMoney() ist direkt nach dem Einloggen und beim Ausloggen teils 0 (Daten noch
-- nicht da bzw. schon weg). Früher wurde beim Ausloggen 0 drübergeschrieben -> immer 0 Gold.
-- Jetzt: 0 nur übernehmen, wenn sie direkt aus PLAYER_MONEY kommt (Geld wirklich ausgegeben).
local function readMoney(source)
  local m = num(GetMoney())
  me.moneyDebug = me.moneyDebug or {}
  me.moneyDebug[source] = m
  if m and (m > 0 or source == "PLAYER_MONEY") then me.money, me.moneyAt = m, now() end
end

local function scanBasics()
  local className, classFile = UnitClass("player")
  local raceName, raceFile = UnitRace("player")
  me.name = fullName() or me.name
  local realm = GetRealmName()
  if (not realm or realm == "") and GetNormalizedRealmName then realm = GetNormalizedRealmName() end
  me.realm = (realm and realm ~= "") and realm or me.realm
  me.class, me.classLocal = classFile, className
  me.race, me.raceLocal = raceFile, raceName
  me.faction = UnitFactionGroup("player")
  me.sex = UnitSex("player")
  me.level = UnitLevel("player")
  me.xp, me.xpMax = UnitXP("player"), UnitXPMax("player")
  me.rested = GetXPExhaustion and GetXPExhaustion() or 0
  me.guild = GetGuildInfo("player")
  me.zone = GetRealZoneText and GetRealZoneText() or GetZoneText()
  local build, buildNum, _, iface = GetBuildInfo()
  me.client = { build = build, buildNumber = buildNum, interface = iface, project = WOW_PROJECT_ID }
  me.addonVersion = C_AddOns and C_AddOns.GetAddOnMetadata and try(C_AddOns.GetAddOnMetadata, ADDON, "Version")
    or (GetAddOnMetadata and try(GetAddOnMetadata, ADDON, "Version"))
  me.updated = now()
end

-------------------------------------------------------------------------------
--  /played: kommt per TIME_PLAYED_MSG (eigene Anfrage nur, wenn nach dem
--  Einloggen kein anderes Addon und kein /played sie geliefert hat)
-------------------------------------------------------------------------------
local playedSeen = false
local function onPlayed(total, level)
  playedSeen = true
  me.played, me.playedLevel, me.playedAt = total, level, now()
end
local function extrapolatePlayed()
  if me.played and me.playedAt then
    local d = now() - me.playedAt
    me.played, me.playedLevel, me.playedAt = me.played + d, (me.playedLevel or 0) + d, now()
  end
end

-------------------------------------------------------------------------------
--  Berufe: Liste + Skill über GetProfessions, Rezepte beim Öffnen des Fensters
-------------------------------------------------------------------------------
local function profEntry(id, name)
  me.professions = me.professions or {}
  local p = me.professions[id]
  if not p then p = { recipes = {} }; me.professions[id] = p end
  p.name = name or p.name
  return p
end

local function scanProfessionList()
  if not GetProfessions then return end
  local seen = {}
  local list = { GetProfessions() }
  for slot = 1, 6 do
    local idx = list[slot]
    if idx then
      local name, icon, rank, max, _, _, skillLine = GetProfessionInfo(idx)
      if name and skillLine then
        local p = profEntry(skillLine, name)
        p.rank, p.max, p.icon, p.slot = rank, max, icon, slot
        seen[skillLine] = true
      end
    end
  end
  -- verlernte Berufe entfernen
  for id in pairs(me.professions or {}) do
    if not seen[id] then me.professions[id] = nil end
  end
end

-------------------------------------------------------------------------------
--  Berufs-Cooldowns (Transmutationen, Mondstoff, Salzstreuer, ...)
--  me.cooldowns[key] = { key, name, type, prof, readyAt, capturedAt }
--  readyAt = Unix-Zeit, ab der es wieder geht (liegt sie in der Vergangenheit: ready).
--  Die Website schickt zu readyAt eine Push-Nachricht – auch wenn man offline ist.
-------------------------------------------------------------------------------
local CD_ITEMS = { [15846] = { name = "Salt Shaker", prof = "Leatherworking" } }
local CD_SPELLS = { [17187] = { name = "Transmute: Arcanite", prof = "Alchemy" },
                    [18560] = { name = "Mooncloth", prof = "Tailoring" } }

-- Restzeit in Sekunden aus (start, duration) relativ zu GetTime(); nil = unbrauchbar
local function cdRemaining(start, duration)
  start, duration = num(start), num(duration)
  if not start or not duration then return nil end
  if start == 0 or duration == 0 then return 0 end
  if duration <= 1.5 then return nil end -- nur globale Abklingzeit, sagt nichts aus
  local t = GetTime()
  if start > t then start = start - 4294967.296 end -- Zählerüberlauf bei langen Cooldowns
  return math.max(0, start + duration - t)
end

local function cdStore(key, ctype, name, prof, remaining)
  if remaining == nil then return end
  me.cooldowns = me.cooldowns or {}
  local e, t = me.cooldowns[key], now()
  if remaining > 0 then
    e = e or {}
    e.readyAt = t + math.floor(remaining + 0.5)
  elseif not e then
    e = { readyAt = t }                       -- zum ersten Mal gesehen, schon bereit
  elseif (e.readyAt or 0) > t then
    e.readyAt = t                             -- früher fertig als gedacht (z. B. Tagesreset)
  end                                         -- sonst: alter readyAt bleibt, sonst gäbe es bei jedem Login neuen Alarm
  e.key, e.type, e.capturedAt = key, ctype, t
  e.name = name or e.name
  e.prof = prof or e.prof
  me.cooldowns[key] = e
end

local spellName = function(id)
  local n = (C_Spell and C_Spell.GetSpellName and try(C_Spell.GetSpellName, id)) or (GetSpellInfo and try(GetSpellInfo, id))
  return clean(n)
end

local function spellCooldown(id)
  if C_Spell and C_Spell.GetSpellCooldown then
    local c = try(C_Spell.GetSpellCooldown, id)
    if type(c) == "table" then return cdRemaining(c.startTime, c.duration) end
  end
  if GetSpellCooldown then return cdRemaining(try(GetSpellCooldown, id)) end
end

local function knowsSpell(id)
  if IsPlayerSpell and try(IsPlayerSpell, id) then return true end
  if C_SpellBook and C_SpellBook.IsSpellKnown and try(C_SpellBook.IsSpellKnown, id) then return true end
  return IsSpellKnown and try(IsSpellKnown, id) and true or false
end

-- Items + bekannte Zauber; geht ohne offenes Berufsfenster (Login, Logout, nach Benutzung)
local function scanCooldowns()
  local getCD = (C_Container and C_Container.GetItemCooldown) or GetItemCooldown
  local count = (C_Item and C_Item.GetItemCount) or GetItemCount
  for id, info in pairs(CD_ITEMS) do
    local key = "item:" .. id
    if (num(try(count, id)) or 0) > 0 or (me.cooldowns and me.cooldowns[key]) then
      local name = try(getInfo, id)
      cdStore(key, "item", clean(name) or info.name, info.prof, cdRemaining(try(getCD, id)))
    end
  end
  local spells = {}
  for id in pairs(CD_SPELLS) do if knowsSpell(id) then spells[id] = true end end
  for key, e in pairs(me.cooldowns or {}) do
    local id = tonumber(tostring(key):match("^spell:(%d+)$"))
    if id then spells[id] = true end
  end
  for id in pairs(spells) do
    local info = CD_SPELLS[id] or {}
    cdStore("spell:" .. id, "recipe", spellName(id) or info.name, info.prof, spellCooldown(id))
  end
  me.cooldownsAt = now()
end

local cdTimer
local function queueCooldowns()
  if cdTimer then return end
  cdTimer = C_Timer.NewTimer(1, function() cdTimer = nil; scanCooldowns() end)
end

-- Im offenen Berufsfenster: jedes gelernte Rezept mit laufender Abklingzeit merken
local function recipeCooldown(T, rid)
  if T.GetRecipeCooldown then
    local cd, _, charges, maxCharges = try(T.GetRecipeCooldown, rid)
    cd = num(cd)
    if cd and cd > 0 then return cd end
    if num(maxCharges) and maxCharges > 0 and num(charges) and charges < maxCharges then return nil end
    return 0
  end
  return spellCooldown(rid) -- Rezept-ID = Zauber-ID
end

local recipeTimer
local function scanRecipes()
  recipeTimer = nil
  local T = C_TradeSkillUI
  if not T or not T.GetBaseProfessionInfo then return end
  if (T.IsNPCCrafting and T.IsNPCCrafting()) or (T.IsTradeSkillGuild and T.IsTradeSkillGuild()) then return end
  if T.IsTradeSkillLinked and T.IsTradeSkillLinked() then return end

  local info = try(T.GetChildProfessionInfo)
  if not info or not info.professionID or info.professionID == 0 then info = try(T.GetBaseProfessionInfo) end
  if not info then return end
  local id = info.parentProfessionID and info.parentProfessionID ~= 0 and info.parentProfessionID or info.professionID
  if not id or id == 0 then return end

  local ids = (T.GetAllRecipeIDs and try(T.GetAllRecipeIDs)) or try(T.GetFilteredRecipeIDs) or {}
  if #ids == 0 then return end -- Fenster lädt noch

  -- gleicher Beruf unter anderer ID aus GetProfessions? Dann dessen Eintrag nehmen
  local pname = info.parentProfessionName or info.professionName
  if not (me.professions or {})[id] and pname then
    for oid, op in pairs(me.professions or {}) do
      if op.name == pname then id = oid; break end
    end
  end
  local p = profEntry(id, pname)
  if info.skillLevel and info.skillLevel > 0 then p.rank, p.max = info.skillLevel, info.maxSkillLevel end
  local learned = {}
  for _, rid in ipairs(ids) do
    local r = try(T.GetRecipeInfo, rid)
    if r and r.learned then
      learned[#learned + 1] = rid
      local key = "spell:" .. rid
      local cd = recipeCooldown(T, rid)
      if (cd and cd > 0) or (cd == 0 and (CD_SPELLS[rid] or (me.cooldowns and me.cooldowns[key]))) then
        cdStore(key, "recipe", clean(r.name), pname, cd)
      end
      if not db.recipes[rid] then
        local rec = { n = r.name, ic = r.icon }
        local cat = r.categoryID and T.GetCategoryInfo and try(T.GetCategoryInfo, r.categoryID)
        if cat and cat.name then rec.cat = cat.name end
        local out = T.GetRecipeOutputItemData and try(T.GetRecipeOutputItemData, rid)
        if out and out.itemID then rec.item = out.itemID; remember(out.itemID) end
        local sch = T.GetRecipeSchematic and try(T.GetRecipeSchematic, rid, false)
        if sch then
          if sch.quantityMin and sch.quantityMin > 1 then rec.c = sch.quantityMin end
          rec.r = {}
          for _, slot in ipairs(sch.reagentSlotSchematics or {}) do
            local rg = slot.reagents and slot.reagents[1]
            if rg and rg.itemID then
              rec.r[#rec.r + 1] = { rg.itemID, slot.quantityRequired or 1 }
              remember(rg.itemID)
            end
          end
        end
        db.recipes[rid] = rec
      end
    end
  end
  p.recipes, p.scanned = learned, now()
  me.cooldownsAt = now()
end

local function queueRecipes()
  if recipeTimer then return end
  recipeTimer = C_Timer.NewTimer(0.6, scanRecipes)
end

-------------------------------------------------------------------------------
--  Taschen, Bank, Schlüsselbund
--  items = { [itemID] = Anzahl }, gear = Liste anlegbarer Gegenstände mit Details
--  (wichtig für Upgrade-Vergleiche, z. B. "of the Monkey"-Varianten in der Tasche)
-------------------------------------------------------------------------------
local C = C_Container
local function numSlots(bag) return try(C and C.GetContainerNumSlots or GetContainerNumSlots, bag) or 0 end
local function slotItem(bag, slot)
  if C and C.GetContainerItemInfo then
    local i = C.GetContainerItemInfo(bag, slot)
    if i then return i.itemID, i.stackCount, i.hyperlink end
  else
    local _, count, _, _, _, _, link, _, _, id = GetContainerItemInfo(bag, slot)
    return id or itemIdFromLink(link), count, link
  end
end

local function readContainers(first, last, extra)
  local items, gear, total, free = {}, {}, 0, 0
  local function read(bag)
    local n = numSlots(bag)
    total = total + n
    for s = 1, n do
      local id, count, link = slotItem(bag, s)
      if id then
        items[id] = (items[id] or 0) + (count or 1); remember(id)
        if link and isEquippable(link) then
          local d = itemDetail(link, tipLines("bag", bag, s))
          if d then d.bag, d.slot = bag, s; gear[#gear + 1] = d end
        end
      else free = free + 1 end
    end
  end
  if extra then read(extra) end
  if first then for bag = first, last do read(bag) end end
  return items, total, free, gear
end

local IC = (Constants and Constants.InventoryConstants) or {}
local LAST_BAG = (NUM_BAG_SLOTS or 4) + (IC.NumReagentBagSlots or 0)
local KEYRING = (Enum and Enum.BagIndex and Enum.BagIndex.Keyring) or KEYRING_CONTAINER or -2
local BANK_MAIN, BANK_FIRST, BANK_LAST
if IC.NumCharacterBankSlots then
  BANK_FIRST = LAST_BAG + 1
  BANK_LAST = BANK_FIRST + IC.NumCharacterBankSlots - 1
else
  BANK_MAIN, BANK_FIRST, BANK_LAST = -1, (NUM_BAG_SLOTS or 4) + 1, (NUM_BAG_SLOTS or 4) + (NUM_BANKBAGSLOTS or 7)
end

local bagTimer
local function scanBags()
  bagTimer = nil
  me.bags, me.bagSlots, me.bagFree, me.bagGear = readContainers(0, LAST_BAG)
  me.bagsAt = now()
  local items, total, _, kgear = readContainers(nil, nil, KEYRING)
  if total > 0 then me.keyring, me.keyringSlots, me.keyringGear = items, total, kgear end
end

local bankOpen = false
local function scanBank()
  if not bankOpen then return end
  me.bank, me.bankSlots, me.bankFree, me.bankGear = readContainers(BANK_FIRST, BANK_LAST, BANK_MAIN)
  me.bankAt = now()
end

-------------------------------------------------------------------------------
--  Ausrüstung
--  me.gear = { [slot] = itemID } (bleibt für die Übersicht), me.gearDetail = volle Infos
-------------------------------------------------------------------------------
local function scanEquipment()
  me.gear, me.gearDetail = {}, {}
  for slot = 1, 19 do
    local link = GetInventoryItemLink("player", slot)
    local id = itemIdFromLink(link)
    if id then
      me.gear[slot] = id; remember(id)
      local d = itemDetail(link, tipLines("inv", "player", slot))
      if d then
        local cur, max = GetInventoryItemDurability(slot)
        if max and max > 0 then d.durability, d.durabilityMax = cur, max end
        d.slot = slot
        me.gearDetail[slot] = d
      end
    end
  end
  -- temporäre Waffenverzauberungen (Wetzsteine, Öle)
  local hasMH, mhExp, mhCharges, mhID, hasOH, ohExp, ohCharges, ohID = try(GetWeaponEnchantInfo)
  me.weaponTemp = {
    mainHand = hasMH and { enchantID = mhID, expiresIn = mhExp and math.floor(mhExp / 1000), charges = mhCharges } or nil,
    offHand = hasOH and { enchantID = ohID, expiresIn = ohExp and math.floor(ohExp / 1000), charges = ohCharges } or nil,
    at = now(),
  }
  me.gearAt = now()
end

-------------------------------------------------------------------------------
--  Talente + Wowhead-String (Ränge je Baum nach Reihe/Spalte, Nullen am Ende weg)
-------------------------------------------------------------------------------
-- Forever nutzt das moderne Talentsystem (C_ClassTalents / C_Traits) statt GetTalentInfo
local function scanTraits()
  local CT, TR = C_ClassTalents, C_Traits
  if not (CT and TR and CT.GetActiveConfigID and TR.GetConfigInfo) then return false end
  local configID = try(CT.GetActiveConfigID)
  if not configID then return false end
  local cfg = try(TR.GetConfigInfo, configID)
  if not cfg or not cfg.treeIDs then return false end
  local out = { system = "traits", configID = configID, configName = cfg.name, trees = {}, at = now() }
  out.exportString = TR.GenerateImportString and try(TR.GenerateImportString, configID) or nil
  if CT.GetLastSelectedSavedConfigID then
    local spec = PlayerUtil and try(PlayerUtil.GetCurrentSpecID)
    local id = spec and try(CT.GetLastSelectedSavedConfigID, spec)
    local lc = id and try(TR.GetConfigInfo, id)
    if lc then out.loadoutName = lc.name end
  end
  local spellName = (C_Spell and C_Spell.GetSpellName) or GetSpellInfo
  for _, treeID in ipairs(cfg.treeIDs) do
    local tree = { treeID = treeID, nodes = {} }
    local cur = TR.GetTreeCurrencyInfo and try(TR.GetTreeCurrencyInfo, configID, treeID, false)
    if type(cur) == "table" then
      tree.currencies = {}
      for _, c in ipairs(cur) do
        tree.currencies[#tree.currencies + 1] = { id = c.traitCurrencyID, spent = c.spent, quantity = c.quantity, max = c.maxQuantity }
      end
    end
    for _, nodeID in ipairs(try(TR.GetTreeNodes, treeID) or {}) do
      local n = try(TR.GetNodeInfo, configID, nodeID)
      if n and n.ID and n.ID ~= 0 and (n.isVisible ~= false) then
        local node = { id = n.ID, x = n.posX, y = n.posY, rank = n.ranksPurchased or n.currentRank or 0,
          activeRank = n.activeRank, maxRank = n.maxRanks, subTreeID = n.subTreeID, type = n.type }
        local entryID = (n.activeEntry and n.activeEntry.entryID) or (n.entryIDs and n.entryIDs[1])
        if n.entryIDs and #n.entryIDs > 1 then node.choices = #n.entryIDs end
        local e = entryID and try(TR.GetEntryInfo, configID, entryID)
        local def = e and e.definitionID and try(TR.GetDefinitionInfo, e.definitionID)
        if def then
          node.spellID = def.spellID or def.overriddenSpellID
          node.name = def.overrideName or (node.spellID and try(spellName, node.spellID))
          if type(node.name) == "table" then node.name = node.name.name end
        end
        tree.nodes[#tree.nodes + 1] = node
      end
    end
    out.trees[#out.trees + 1] = tree
  end
  me.talents = out
  return true
end

local function scanTalents()
  if scanTraits() then return end
  if not GetNumTalentTabs then return end
  local tabs, strParts = {}, {}
  for t = 1, (GetNumTalentTabs() or 0) do
    local r = { try(GetTalentTabInfo, t) }
    local tabName, tabId
    for _, v in ipairs(r) do
      if type(v) == "string" and not tabName then tabName = v end
    end
    if type(r[1]) == "number" then tabId = r[1] end
    local tab = { name = tabName, id = tabId, talents = {}, points = 0 }
    for i = 1, (GetNumTalents(t) or 0) do
      local name, icon, tier, column, rank, maxRank = try(GetTalentInfo, t, i)
      if name then
        local tl = { index = i, name = name, tier = tier, column = column, rank = rank or 0, maxRank = maxRank, icon = icon }
        local link = GetTalentLink and try(GetTalentLink, t, i)
        if link then tl.talentID = tonumber(link:match("talent:(%d+)")) end
        tab.talents[#tab.talents + 1] = tl
        tab.points = tab.points + (rank or 0)
      end
    end
    local sorted = {}
    for _, tl in ipairs(tab.talents) do sorted[#sorted + 1] = tl end
    table.sort(sorted, function(a, b)
      if (a.tier or 0) ~= (b.tier or 0) then return (a.tier or 0) < (b.tier or 0) end
      return (a.column or 0) < (b.column or 0)
    end)
    local s = ""
    for _, tl in ipairs(sorted) do s = s .. tostring(tl.rank or 0) end
    strParts[t] = (s:gsub("0+$", ""))
    tabs[t] = tab
  end
  local str = table.concat(strParts, "-"):gsub("%-+$", "")
  me.talents = { tabs = tabs, wowhead = str, unspent = UnitCharacterPoints and try(UnitCharacterPoints, "player"), at = now() }
end

-------------------------------------------------------------------------------
--  Charakterwerte als Snapshot pro Form (Katze, Bär, Caster, ...)
--  Nur außerhalb des Kampfes, damit Procs/Tigerfuror die Werte nicht verfälschen.
-------------------------------------------------------------------------------
local STATN = { "str", "agi", "sta", "int", "spi" }
local FORMS = { [1] = "cat", [5] = "bear", [8] = "bear", [2] = "tree", [3] = "travel", [4] = "aquatic",
                [27] = "flight", [29] = "flight", [31] = "moonkin", [35] = "moonkin" }

local function readBuffs()
  local out = {}
  for i = 1, 40 do
    local name, spellId, count, expires, source
    if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
      local a = try(C_UnitAuras.GetAuraDataByIndex, "player", i, "HELPFUL")
      if not a then break end
      name, spellId, count, expires, source = clean(a.name), clean(a.spellId), clean(a.applications), clean(a.expirationTime), clean(a.sourceUnit)
    else
      local n, _, c, _, _, e, s, _, _, sid = UnitBuff("player", i)
      if not n then break end
      name, spellId, count, expires, source = n, sid, c, e, s
    end
    if name then
      local b = { name = name, spellID = spellId }
      if num(count) and count > 1 then b.stacks = count end
      if num(expires) and expires > 0 then b.remaining = math.floor(expires - GetTime()) end
      if type(source) == "string" then b.source = source end
      out[#out + 1] = b
    end
  end
  return out
end

local function snapshotStats()
  if InCombatLockdown() then return end
  local formID = GetShapeshiftFormID and GetShapeshiftFormID()
  local form = formID and (FORMS[formID] or ("form" .. formID)) or "caster"
  local s = { at = now(), formID = formID, form = form, level = UnitLevel("player") }
  s.stats = {}
  for i, n in ipairs(STATN) do
    local base, eff, pos, neg = try(UnitStat, "player", i)
    eff, pos, neg = num(eff), num(pos) or 0, num(neg) or 0
    if eff then s.stats[n] = { effective = eff, base = eff - pos - neg, bonus = pos + neg, buffPlus = pos, buffMinus = neg, raw = num(base) } end
  end
  local apb, app, apn = try(UnitAttackPower, "player")
  apb, app, apn = num(apb), num(app) or 0, num(apn) or 0
  if apb then s.attackPower = { base = apb, bonus = app, malus = apn, effective = apb + app + apn } end
  local rb, rp, rn = try(UnitRangedAttackPower, "player")
  if num(rb) then s.rangedAttackPower = { base = rb, bonus = num(rp) or 0, malus = num(rn) or 0, effective = rb + (num(rp) or 0) + (num(rn) or 0) } end
  s.crit = round(try(GetCritChance))
  s.rangedCrit = round(try(GetRangedCritChance))
  s.hit = num(try(GetHitModifier))
  s.spellHit = num(try(GetSpellHitModifier))
  s.spellCrit = round(try(GetSpellCritChance, 4))   -- 4 = Natur
  s.spellPower = num(try(GetSpellBonusDamage, 4))
  s.healing = num(try(GetSpellBonusHealing))
  s.dodge = round(try(GetDodgeChance))
  s.parry = round(try(GetParryChance))
  s.block = round(try(GetBlockChance))
  local abase, aeff, aarmor, apos, aneg = try(UnitArmor, "player")
  s.armor = { base = num(abase), effective = num(aeff), buffPlus = num(apos), buffMinus = num(aneg) }
  s.healthMax = num(UnitHealthMax("player"))
  local PT = Enum and Enum.PowerType or {}
  s.manaMax = num(try(UnitPowerMax, "player", PT.Mana or 0))
  s.energyMax = num(try(UnitPowerMax, "player", PT.Energy or 3))
  s.rageMax = num(try(UnitPowerMax, "player", PT.Rage or 1))
  local regBase, regCast = try(GetManaRegen)
  s.manaRegen = { base = round(regBase), casting = round(regCast) }
  local mhSpeed, ohSpeed = try(UnitAttackSpeed, "player")
  s.attackSpeed = { mainHand = round(mhSpeed, 3), offHand = round(ohSpeed, 3) }
  local minD, maxD, minO, maxO, physPos, physNeg, pct = try(UnitDamage, "player")
  s.damage = { min = round(minD), max = round(maxD), physBonusPos = num(physPos), physBonusNeg = num(physNeg), percentMod = round(pct, 4) }
  local mhBase, mhMod = try(UnitAttackBothHands, "player")
  s.weaponSkill = { base = num(mhBase), mod = num(mhMod) }
  s.buffs = readBuffs()
  me.stats = me.stats or {}
  -- In Instanzen/Schlachtfeldern liefert Forever Werte als Secret Values -> unbrauchbar.
  -- Dann den letzten guten Stand behalten und nur vermerken, dass übersprungen wurde.
  if not (s.attackPower or s.stats.agi or s.crit) then
    local inInst, instType = IsInInstance()
    me.statsSkipped = { at = now(), form = form, reason = "secret", instance = inInst and instType or nil,
      zone = GetRealZoneText and GetRealZoneText() or nil }
    return
  end
  local inInst, instType = IsInInstance()
  s.instance = inInst and instType or nil
  s.zone = GetRealZoneText and GetRealZoneText() or nil
  me.stats[form] = s
end

local statTimer
local function queueStats()
  if statTimer then return end
  statTimer = C_Timer.NewTimer(1, function() statTimer = nil; snapshotStats() end)
end

-------------------------------------------------------------------------------
--  Zauberbuch
-------------------------------------------------------------------------------
local function scanSpells()
  local out = {}
  local SB = C_SpellBook
  if SB and SB.GetNumSpellBookSkillLines and SB.GetSpellBookItemInfo then
    local bank = Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player or 0
    local IT = Enum and Enum.SpellBookItemType or {}
    for line = 1, (SB.GetNumSpellBookSkillLines() or 0) do
      local li = try(SB.GetSpellBookSkillLineInfo, line)
      if li then
        for idx = li.itemIndexOffset + 1, li.itemIndexOffset + li.numSpellBookItems do
          local it = try(SB.GetSpellBookItemInfo, idx, bank)
          if it and it.spellID and (it.itemType == IT.Spell or it.itemType == IT.FutureSpell or not IT.Spell) then
            out[#out + 1] = { id = it.spellID, name = it.name, rank = it.subName ~= "" and it.subName or nil,
              tab = li.name, passive = it.isPassive or nil, notLearned = (it.itemType == IT.FutureSpell) or nil }
          end
        end
      end
    end
  elseif GetNumSpellTabs then
    for t = 1, GetNumSpellTabs() do
      local tabName, _, offset, n = GetSpellTabInfo(t)
      for i = offset + 1, offset + n do
        local name, sub = GetSpellBookItemName(i, BOOKTYPE_SPELL or "spell")
        local stype, id = GetSpellBookItemInfo(i, BOOKTYPE_SPELL or "spell")
        if name and id then
          out[#out + 1] = { id = id, name = name, rank = sub ~= "" and sub or nil, tab = tabName,
            notLearned = (stype == "FUTURESPELL") or nil }
        end
      end
    end
  end
  if #out > 0 then me.spells, me.spellsAt = out, now() end
end

local spellTimer
local function queueSpells()
  if spellTimer then return end
  spellTimer = C_Timer.NewTimer(2, function() spellTimer = nil; scanSpells(); scanTalents() end)
end

-------------------------------------------------------------------------------
--  Raid-Vorbereitung: Quests, Lockouts, Skills
-------------------------------------------------------------------------------
local function questDone(id)
  if C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted then return try(C_QuestLog.IsQuestFlaggedCompleted, id) and true or false end
  if IsQuestFlaggedCompleted then return try(IsQuestFlaggedCompleted, id) and true or false end
end

local function scanQuests()
  local q = {}
  for _, e in ipairs(QUESTS) do
    q[#q + 1] = { id = e.id, name = e.name, group = e.group, faction = e.faction, done = questDone(e.id) }
  end
  me.attunements = q
  local all = C_QuestLog and C_QuestLog.GetAllCompletedQuestIDs and try(C_QuestLog.GetAllCompletedQuestIDs)
  if type(all) == "table" and #all > 0 then
    table.sort(all); me.questsDone = all
  elseif GetQuestsCompleted then
    local t = try(GetQuestsCompleted)
    if type(t) == "table" then
      local l = {}
      for id, v in pairs(t) do if v then l[#l + 1] = id end end
      table.sort(l); if #l > 0 then me.questsDone = l end
    end
  end
  me.questsAt = now()
end

local function scanLockouts()
  if not GetNumSavedInstances then return end
  local out = {}
  for i = 1, (GetNumSavedInstances() or 0) do
    local name, lockId, reset, diff, locked, extended, _, isRaid, maxPlayers, diffName, numEnc, encProg = try(GetSavedInstanceInfo, i)
    if name then
      out[#out + 1] = { name = name, id = lockId, resetsAt = reset and (now() + reset) or nil, difficulty = diff,
        difficultyName = diffName, locked = locked, extended = extended, raid = isRaid, maxPlayers = maxPlayers,
        bosses = numEnc, bossesKilled = encProg }
    end
  end
  me.lockouts, me.lockoutsAt = out, now()
end

local function scanSkills()
  local SI = C_SkillInfo
  local getNum = GetNumSkillLines or (SI and SI.GetNumSkillLines)
  local getLine = GetSkillLineInfo or (SI and SI.GetSkillLineInfo)
  if not (getNum and getLine) then return end
  -- Moderne Variante liefert eine Tabelle statt Einzelwerten
  local first = try(getLine, 1)
  if type(first) == "table" then
    local out, header, idx = {}, nil, {}
    for i = 1, (try(getNum) or 0) do
      local t = try(getLine, i)
      local name = t and (t.skillName or t.name)
      if t and t.isHeader then header = name
      elseif name then
        -- Forever listet manche Linien doppelt (Berufe; "Feral Combat" als Talentbaum 1/1
        -- und als Waffen-Skill 299/300) -> den Eintrag mit dem höheren Maximum behalten
        local e = { name = name, category = header, rank = t.skillRank or t.rank,
          max = t.skillMaxRank or t.maxRank, mod = t.skillModifier or t.modifier, id = t.skillLineID }
        local j = idx[name]
        if not j then out[#out + 1] = e; idx[name] = #out
        elseif (num(e.max) or 0) > (num(out[j].max) or 0) then out[j] = e end
      end
    end
    if #out > 0 then me.skills = out end
    return
  end
  local GetNumSkillLines, GetSkillLineInfo = getNum, getLine
  local out, header = {}, nil
  for i = 1, (GetNumSkillLines() or 0) do
    local name, isHeader, _, rank, temp, mod, maxRank = try(GetSkillLineInfo, i)
    if name then
      if isHeader then header = name
      else out[#out + 1] = { name = name, category = header, rank = rank, max = maxRank, mod = (mod ~= 0) and mod or nil,
        temp = (temp and temp ~= 0) and temp or nil } end
    end
  end
  if #out > 0 then me.skills = out end
end

-------------------------------------------------------------------------------
--  Ruf, Währungen
-------------------------------------------------------------------------------
local function scanReputation()
  local rep = {}
  local R = C_Reputation
  -- Format je Eintrag: { name, standingID, Wert in Stufe, Stufengröße, factionID }
  if R and R.GetNumFactions and R.GetFactionDataByIndex then
    for i = 1, R.GetNumFactions() do
      local d = R.GetFactionDataByIndex(i)
      if d and d.name and (not d.isHeader or d.isHeaderWithRep) then
        rep[#rep + 1] = { d.name, d.reaction, d.currentStanding - d.currentReactionThreshold,
                          d.nextReactionThreshold - d.currentReactionThreshold, d.factionID }
      end
    end
  elseif GetNumFactions then
    for i = 1, GetNumFactions() do
      local name, _, standing, bmin, bmax, value, _, _, isHeader, _, hasRep, _, _, fid = GetFactionInfo(i)
      if name and (not isHeader or hasRep) then
        rep[#rep + 1] = { name, standing, value - bmin, bmax - bmin, fid }
      end
    end
  end
  if #rep > 0 then me.rep = rep end
end

local function scanCurrencies()
  local CI = C_CurrencyInfo
  if not (CI and CI.GetCurrencyListSize and CI.GetCurrencyListInfo) then return end
  local out = {}
  for i = 1, (try(CI.GetCurrencyListSize) or 0) do
    local c = try(CI.GetCurrencyListInfo, i)
    if c and c.name and not c.isHeader then
      out[#out + 1] = { name = c.name, id = c.currencyID, quantity = c.quantity, max = c.maxQuantity ~= 0 and c.maxQuantity or nil }
    end
  end
  me.currencies = out
end

-------------------------------------------------------------------------------
--  AV-Tracker: Frostwolf-/Sturmlanzen-Ruf beim Betreten und Verlassen des
--  Alteractals, Dauer und Ergebnis. me.av = { matches = {...}, current = {...}, lastRep = {...} }
--  Im Schlachtfeld kann der Ruf ein Secret Value sein -> dann gilt der letzte Wert von draußen.
-------------------------------------------------------------------------------
local AV_MAPS = { [30] = true, [2197] = true }       -- Alterac Valley, Korrak's Revenge
local AV_FACTION = { Horde = 729, Alliance = 730 }   -- Frostwolf Clan, Stormpike Guard
local function avFactionID() return AV_FACTION[UnitFactionGroup("player") or ""] or 729 end

local function readRepAbs(fid)
  local R = C_Reputation
  if R and R.GetFactionDataByID then
    local d = try(R.GetFactionDataByID, fid)
    local cur = d and num(d.currentStanding)
    if cur then return cur, num(d.reaction) end
  end
  if GetFactionInfoByID then
    local _, _, standing, _, _, value = try(GetFactionInfoByID, fid)
    if num(value) then return value, num(standing) end
  end
end

local function inAV()
  local name, instType, _, _, _, _, _, mapID = try(GetInstanceInfo)
  if clean(instType) ~= "pvp" then return false end
  mapID = num(mapID)
  if mapID and AV_MAPS[mapID] then return true, mapID end
  name = clean(name)
  if type(name) == "string" and name:find("Alterac") then return true, mapID end
  return false
end

local function avState()
  me.av = me.av or {}
  me.av.matches = me.av.matches or {}
  return me.av
end

local function avRememberRep()
  local fid = avFactionID()
  local v, st = readRepAbs(fid)
  if v then avState().lastRep = { factionID = fid, value = v, standing = st, at = now() } end
end

local function avWinner(w)
  local cur = me.av and me.av.current
  if not cur then return end
  w = num(w)
  if w == nil and GetBattlefieldWinner then w = num(try(GetBattlefieldWinner)) end
  if w == nil and C_PvP and C_PvP.GetActiveMatchWinner then w = num(try(C_PvP.GetActiveMatchWinner)) end
  if w == nil then return end
  -- 0 = Horde, 1 = Allianz; eigenes Team aus dem Schlachtfeld (Söldner!), sonst Fraktion
  local mine = GetBattlefieldArenaFaction and num(try(GetBattlefieldArenaFaction))
  if mine == nil then mine = UnitFactionGroup("player") == "Alliance" and 1 or 0 end
  cur.winner = w
  cur.result = (w == mine) and "win" or ((w == 0 or w == 1) and "loss" or "draw")
  local rt = GetBattlefieldInstanceRunTime and num(try(GetBattlefieldInstanceRunTime))
  if rt and rt > 0 then cur.runTime = math.floor(rt / 1000) end
end

local function avFinish()
  local av = avState()
  local cur = av.current
  av.current = nil
  if not cur then return end
  local after, st = readRepAbs(cur.factionID or avFactionID())
  local m = { start = cur.start, stop = now(), mapID = cur.mapID, factionID = cur.factionID,
    repBefore = cur.repBefore, standingBefore = cur.standingBefore, repAfter = after, standingAfter = st,
    result = cur.result, winner = cur.winner, runTime = cur.runTime, matchDuration = cur.matchDuration }
  if m.repBefore and m.repAfter then m.repGain = m.repAfter - m.repBefore end
  m.duration = m.stop - m.start
  -- im AV ausgeloggt und erst viel später wieder da -> Dauer unbrauchbar
  if m.duration > 3 * 3600 then m.incomplete = true end
  table.insert(av.matches, m)
  while #av.matches > 300 do table.remove(av.matches, 1) end
  if after then av.lastRep = { factionID = m.factionID, value = after, standing = st, at = now() } end
end

local function avCheck()
  if not me then return end
  local av = avState()
  local isAV, mapID = inAV()
  if isAV then
    if not av.current then
      local fid = avFactionID()
      local before, st = readRepAbs(fid)
      if not before and av.lastRep and av.lastRep.factionID == fid then before, st = av.lastRep.value, av.lastRep.standing end
      av.current = { start = now(), mapID = mapID, factionID = fid, repBefore = before, standingBefore = st }
    end
    avWinner()
  elseif av.current then
    avFinish()
  else
    avRememberRep()
  end
end

-------------------------------------------------------------------------------
--  Forever-Systeme: welche Schnittstellen gibt es? (für spätere Auswertung)
-------------------------------------------------------------------------------
local function probeApi()
  local ns, other = {}, {}
  for k, v in pairs(_G) do
    if type(k) == "string" then
      if k:find("^C_") and type(v) == "table" then ns[#ns + 1] = k
      elseif (k:find("Forever") or k:find("Legacy") or k:find("Camp") or k:find("Premier")) and type(v) ~= "table" then
        other[#other + 1] = k .. ":" .. type(v)
      end
    end
  end
  table.sort(ns); table.sort(other)
  -- Funktionsnamen der Namespaces, die für Forever-Systeme/Skills interessant sein könnten
  local fns = {}
  for _, name in ipairs({ "C_SkillInfo", "C_Seasons", "C_SeasonInfo", "C_ItemUpgrade", "C_PaperDollInfo", "C_LevelSquish",
      "C_Secrets", "C_RaidLocks", "C_SpecializationInfo", "C_ClassTalents", "C_PerksProgram", "C_Reincarnation", "C_ZoneAbility" }) do
    local t = _G[name]
    if type(t) == "table" then
      local l = {}
      for k, v in pairs(t) do if type(v) == "function" then l[#l + 1] = k end end
      table.sort(l); fns[name] = l
    end
  end
  db.apiProbe = { at = now(), namespaces = ns, globals = other, functions = fns }
end

-------------------------------------------------------------------------------
--  Abschluss beim Ausloggen
-------------------------------------------------------------------------------
local function finalize()
  scanBasics()
  readMoney("logout")
  extrapolatePlayed()
  pcall(scanCooldowns)
  for id in pairs(pendingItems) do
    local name, _, quality = try(getInfo, id)
    if name then db.items[id] = { n = name, q = quality } end
  end
end

local function scanAll()
  scanBasics(); readMoney("scan"); scanProfessionList(); scanEquipment(); scanBags(); scanReputation()
  scanTalents(); scanSpells(); scanQuests(); scanLockouts(); scanSkills(); scanCurrencies(); snapshotStats(); scanCooldowns()
end

-------------------------------------------------------------------------------
--  Events
-------------------------------------------------------------------------------
local handlers = {}

function handlers.ADDON_LOADED(name)
  if name ~= ADDON then return end
  BtothedogSyncDB = BtothedogSyncDB or {}
  db = BtothedogSyncDB
  db.version, db.chars, db.items, db.recipes = VERSION, db.chars or {}, db.items or {}, db.recipes or {}
end

function handlers.PLAYER_LOGIN()
  -- Die GUID ist pro Charakter eindeutig und bleibt auch nach einer Umbenennung gleich.
  key = UnitGUID("player") or ((fullName() or UnitName("player")) .. "-" .. GetRealmName())
  -- Alte Einträge "Vorname-Realm" (bis 1.0.0) wurden von allen Charakteren gemeinsam
  -- beschrieben und enthalten vermischte Daten -> verwerfen, nicht übernehmen.
  local legacy = UnitName("player") .. "-" .. GetRealmName()
  if legacy ~= key then db.chars[legacy] = nil end
  db.chars[key] = db.chars[key] or {}
  me = db.chars[key]
  me.moneyDebug = {}
  scanBasics(); readMoney("login"); scanProfessionList(); scanEquipment()
  C_Timer.After(3, function()
    readMoney("login+3s"); scanBags(); scanReputation(); scanEquipment() -- Itemdaten sind jetzt meist im Cache
    scanTalents(); scanSpells(); scanQuests(); scanSkills(); scanCurrencies(); snapshotStats(); scanCooldowns()
    if RequestRaidInfo then RequestRaidInfo() end
  end)
  C_Timer.After(10, function() readMoney("login+10s"); probeApi() end)
  C_Timer.After(15, function() if not playedSeen and RequestTimePlayed then RequestTimePlayed() end end)
end

function handlers.TIME_PLAYED_MSG(total, level) onPlayed(total, level) end
function handlers.PLAYER_MONEY() readMoney("PLAYER_MONEY") end
function handlers.PLAYER_LEVEL_UP() C_Timer.After(1, function() scanBasics(); queueSpells(); queueStats() end) end
function handlers.PLAYER_XP_UPDATE() me.xp, me.xpMax = UnitXP("player"), UnitXPMax("player") end
function handlers.SKILL_LINES_CHANGED() scanProfessionList(); scanSkills() end
function handlers.TRADE_SKILL_SHOW() queueRecipes() end
function handlers.TRADE_SKILL_LIST_UPDATE() queueRecipes() end
function handlers.TRADE_SKILL_DATA_SOURCE_CHANGED() queueRecipes() end
function handlers.BAG_UPDATE_DELAYED()
  if not bagTimer then bagTimer = C_Timer.NewTimer(1, scanBags) end
  if bankOpen then scanBank() end
end
function handlers.BAG_UPDATE_COOLDOWN() queueCooldowns() end
function handlers.SPELL_UPDATE_COOLDOWN() queueCooldowns() end
function handlers.TRADE_SKILL_UPDATE() queueRecipes() end
function handlers.BANKFRAME_OPENED() bankOpen = true; C_Timer.After(0.3, scanBank) end
function handlers.BANKFRAME_CLOSED() scanBank(); bankOpen = false end
function handlers.PLAYERBANKSLOTS_CHANGED() scanBank() end
function handlers.PLAYER_EQUIPMENT_CHANGED() scanEquipment(); queueStats() end
function handlers.UNIT_INVENTORY_CHANGED(unit) if unit == "player" then scanEquipment() end end -- Verzauberung/Wetzstein drauf
function handlers.UPDATE_FACTION()
  scanReputation()
  if not (me.av and me.av.current) and not IsInInstance() then avRememberRep() end
end
function handlers.PLAYER_ENTERING_WORLD() C_Timer.After(2, avCheck) end
function handlers.ZONE_CHANGED_NEW_AREA() C_Timer.After(2, avCheck) end
function handlers.UPDATE_BATTLEFIELD_STATUS() if me.av and me.av.current then avWinner() end end
function handlers.UPDATE_BATTLEFIELD_SCORE() if me.av and me.av.current then avWinner() end end
function handlers.PVP_MATCH_COMPLETE(w, dur)
  if me.av and me.av.current then
    avWinner(w)
    if num(dur) then me.av.current.matchDuration = num(dur) end
  end
end
function handlers.UPDATE_SHAPESHIFT_FORM() queueStats() end
function handlers.UNIT_STATS(unit) if unit == "player" then queueStats() end end
function handlers.UNIT_ATTACK_POWER(unit) if unit == "player" then queueStats() end end
function handlers.UNIT_AURA(unit) if unit == "player" then queueStats() end end
function handlers.PLAYER_REGEN_ENABLED() queueStats() end
function handlers.CHARACTER_POINTS_CHANGED() queueSpells() end
function handlers.SPELLS_CHANGED() queueSpells() end
function handlers.LEARNED_SPELL_IN_TAB() queueSpells() end
function handlers.QUEST_TURNED_IN() C_Timer.After(1, scanQuests) end
function handlers.UPDATE_INSTANCE_INFO() scanLockouts() end
function handlers.CURRENCY_DISPLAY_UPDATE() scanCurrencies() end
function handlers.GET_ITEM_INFO_RECEIVED(id, ok)
  if ok and pendingItems[id] then
    pendingItems[id] = nil
    remember(id)
  end
end
function handlers.PLAYER_LOGOUT() if me then finalize() end end

f:SetScript("OnEvent", function(_, event, ...)
  if event ~= "ADDON_LOADED" and not me and event ~= "PLAYER_LOGIN" then return end
  local ok, err = pcall(handlers[event], ...)
  if not ok then db.lastError = event .. ": " .. tostring(err); db.lastErrorAt = now() end
end)
for event in pairs(handlers) do
  if not pcall(f.RegisterEvent, f, event) then
    -- Event gibt es in diesem Client nicht – egal
  end
end

-------------------------------------------------------------------------------
--  /btd – Kurzstatus im Chat
-------------------------------------------------------------------------------
SLASH_BTOTHEDOGSYNC1 = "/btd"
SlashCmdList.BTOTHEDOGSYNC = function(msg)
  local out = function(s) print("|cffc8a46aBtothedog Sync|r " .. s) end
  if msg == "scan" then
    local ok, err = pcall(scanAll); queueRecipes()
    if not ok then db.lastError = "scan: " .. tostring(err); out("Fehler: " .. tostring(err)) end
    out("neu eingelesen. Wird beim nächsten /reload oder Ausloggen gespeichert.")
    return
  end
  local n = 0; for _ in pairs(db.chars) do n = n + 1 end
  out(n .. " Charakter(e) gespeichert.")
  for id, p in pairs(me.professions or {}) do
    out(("  %s %s/%s – %d Rezepte%s"):format(p.name or id, p.rank or "?", p.max or "?", #(p.recipes or {}),
      p.scanned and "" or " (Berufsfenster einmal öffnen)"))
  end
  out(me.bankAt and "  Bank gespeichert." or "  Bank noch nicht gespeichert – einmal zur Bank gehen.")
  local forms = {}
  for k in pairs(me.stats or {}) do forms[#forms + 1] = k end
  table.sort(forms)
  out("  Werte-Snapshots: " .. (#forms > 0 and table.concat(forms, ", ") or "noch keine")
    .. ((me.stats or {}).cat and "" or " – einmal außerhalb des Kampfes in Katzenform gehen"))
  local av = me.av or {}
  out("  AV: " .. #(av.matches or {}) .. " Matches gespeichert" .. (av.current and " (läuft gerade)" or ""))
  out("  Gold: " .. (me.money and GetCoinText and GetCoinText(me.money) or tostring(me.money)))
  for _, e in pairs(me.cooldowns or {}) do
    local left = (e.readyAt or 0) - now()
    out(("  CD %s: %s"):format(e.name or e.key, left > 0 and SecondsToTime and SecondsToTime(left) or (left > 0 and (math.floor(left / 60) .. " Min") or "ready")))
  end
  if db.lastError then out("  letzter Fehler: " .. db.lastError) end
  out("Speichern: /reload oder ausloggen.  /btd scan liest alles neu ein.")
end
