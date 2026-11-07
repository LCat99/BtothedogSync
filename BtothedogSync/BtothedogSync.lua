-------------------------------------------------------------------------------
--  BtothedogSync
--  Liest Charakterdaten über die normale Addon-Schnittstelle und legt sie in
--  BtothedogSyncDB ab. WoW schreibt die Datei beim Ausloggen / /reload nach
--  WTF\Account\<Konto>\SavedVariables\BtothedogSync.lua – der Uploader auf dem
--  PC schickt sie von dort an die private Charakter-Seite.
--  Nur lesen: keine Aktionen, keine geschützten Funktionen, keine Chat-Hooks.
-------------------------------------------------------------------------------
local ADDON = ...
local VERSION = 2

local f = CreateFrame("Frame")
local db, me, key

local function now() return time() end
local function try(fn, ...) local ok, a, b, c, d = pcall(fn, ...); if ok then return a, b, c, d end end

-- Gegenstände: Name + Qualität einmal global merken, Charaktere speichern nur IDs
local pendingItems = {}
local function remember(id)
  if not id or id == 0 then return end
  local it = db.items[id]
  if it and it.n then return end
  local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local name, _, quality = try(getInfo, id)
  if name then db.items[id] = { n = name, q = quality }
  else pendingItems[id] = true; db.items[id] = db.items[id] or {} end
end

local function itemIdFromLink(link)
  return link and tonumber(link:match("item:(%d+)"))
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

local function scanBasics()
  local className, classFile = UnitClass("player")
  local raceName, raceFile = UnitRace("player")
  me.name, me.realm = fullName() or me.name, GetRealmName()
  me.class, me.classLocal = classFile, className
  me.race, me.raceLocal = raceFile, raceName
  me.faction = UnitFactionGroup("player")
  me.sex = UnitSex("player")
  me.level = UnitLevel("player")
  me.xp, me.xpMax = UnitXP("player"), UnitXPMax("player")
  me.rested = GetXPExhaustion and GetXPExhaustion() or 0
  me.money = GetMoney()
  me.guild = GetGuildInfo("player")
  me.zone = GetRealZoneText and GetRealZoneText() or GetZoneText()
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
end

local function queueRecipes()
  if recipeTimer then return end
  recipeTimer = C_Timer.NewTimer(0.6, scanRecipes)
end

-------------------------------------------------------------------------------
--  Taschen + Bank
-------------------------------------------------------------------------------
local C = C_Container
local function numSlots(bag) return (C and C.GetContainerNumSlots or GetContainerNumSlots)(bag) or 0 end
local function slotItem(bag, slot)
  if C and C.GetContainerItemInfo then
    local i = C.GetContainerItemInfo(bag, slot)
    if i then return i.itemID, i.stackCount end
  else
    local _, count, _, _, _, _, link, _, _, id = GetContainerItemInfo(bag, slot)
    return id or itemIdFromLink(link), count
  end
end

local function readContainers(first, last, extra)
  local items, total, free = {}, 0, 0
  local function read(bag)
    local n = numSlots(bag)
    total = total + n
    for s = 1, n do
      local id, count = slotItem(bag, s)
      if id then items[id] = (items[id] or 0) + (count or 1); remember(id)
      else free = free + 1 end
    end
  end
  if extra then read(extra) end
  for bag = first, last do read(bag) end
  return items, total, free
end

local IC = (Constants and Constants.InventoryConstants) or {}
local LAST_BAG = (NUM_BAG_SLOTS or 4) + (IC.NumReagentBagSlots or 0)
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
  me.bags, me.bagSlots, me.bagFree = readContainers(0, LAST_BAG)
  me.bagsAt = now()
end

local bankOpen = false
local function scanBank()
  if not bankOpen then return end
  me.bank, me.bankSlots, me.bankFree = readContainers(BANK_FIRST, BANK_LAST, BANK_MAIN)
  me.bankAt = now()
end

-------------------------------------------------------------------------------
--  Ausrüstung + Ruf
-------------------------------------------------------------------------------
local function scanEquipment()
  me.gear = {}
  for slot = 1, 19 do
    local link = GetInventoryItemLink("player", slot)
    local id = itemIdFromLink(link)
    if id then me.gear[slot] = id; remember(id) end
  end
end

local function scanReputation()
  local rep = {}
  local R = C_Reputation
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

-------------------------------------------------------------------------------
--  Abschluss beim Ausloggen
-------------------------------------------------------------------------------
local function finalize()
  scanBasics()
  extrapolatePlayed()
  local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  for id in pairs(pendingItems) do
    local name, _, quality = try(getInfo, id)
    if name then db.items[id] = { n = name, q = quality } end
  end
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
  scanBasics(); scanProfessionList(); scanEquipment()
  C_Timer.After(3, function() scanBags(); scanReputation() end)
  C_Timer.After(15, function() if not playedSeen and RequestTimePlayed then RequestTimePlayed() end end)
end

function handlers.TIME_PLAYED_MSG(total, level) onPlayed(total, level) end
function handlers.PLAYER_MONEY() me.money = GetMoney() end
function handlers.PLAYER_LEVEL_UP() C_Timer.After(1, scanBasics) end
function handlers.PLAYER_XP_UPDATE() me.xp, me.xpMax = UnitXP("player"), UnitXPMax("player") end
function handlers.SKILL_LINES_CHANGED() scanProfessionList() end
function handlers.TRADE_SKILL_SHOW() queueRecipes() end
function handlers.TRADE_SKILL_LIST_UPDATE() queueRecipes() end
function handlers.TRADE_SKILL_DATA_SOURCE_CHANGED() queueRecipes() end
function handlers.BAG_UPDATE_DELAYED()
  if not bagTimer then bagTimer = C_Timer.NewTimer(1, scanBags) end
  if bankOpen then scanBank() end
end
function handlers.BANKFRAME_OPENED() bankOpen = true; C_Timer.After(0.3, scanBank) end
function handlers.BANKFRAME_CLOSED() scanBank(); bankOpen = false end
function handlers.PLAYERBANKSLOTS_CHANGED() scanBank() end
function handlers.PLAYER_EQUIPMENT_CHANGED() scanEquipment() end
function handlers.UPDATE_FACTION() scanReputation() end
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
  if not ok then db.lastError = event .. ": " .. tostring(err) end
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
    scanBasics(); scanProfessionList(); scanEquipment(); scanBags(); scanReputation(); queueRecipes()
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
  if db.lastError then out("  letzter Fehler: " .. db.lastError) end
  out("Speichern: /reload oder ausloggen.  /btd scan liest alles neu ein.")
end
