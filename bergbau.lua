-- bergbau.lua - Mining Turtle (Version 1)
-- CC: Tweaked + Advanced Peripherals, Minecraft 1.21.1 (FTB Evolution)
--
-- Was sie kann:
--   * Erzabbau mit Geo Scanner: ortet Erze schichtweise und baut gezielt
--     nur die Erze ab (keine Gaenge auf Verdacht).
--   * Ohne Scanner: Streifenabbau mit Hauptgang und Seitengaengen alle
--     3 Bloecke; Erzadern an den Waenden werden komplett mitgenommen.
--   * GPS fuer Position und Blickrichtung (nach Neustarts, Chunk-Entladen).
--   * Faehrt bei vollem Inventar oder wenig Sprit heim, laedt ab, tankt aus
--     den Truhen ringsum (Kohle zuerst) und macht dort weiter.
--   * Wirft Bruchstein & Co. unterwegs weg, damit sie seltener heim muss.
--   * Merkt sich den Fortschritt: nach einem Neustart geht es weiter.
--
-- Ausruestung: Spitzhacke auf einer Seite, auf der anderen wahlweise
-- Funkmodem oder Geo Scanner; das andere Teil ins Inventar - sie tauscht selbst.
--
-- Aufrufe:
--   bergbau erz <radius> [tiefe]       - Erze im Umkreis abbauen (mit Scanner,
--                                        ohne Scanner automatisch Streifenabbau)
--   bergbau streifen <laenge> [tiefe]  - Streifenabbau erzwingen
--   bergbau                            - angefangenen Auftrag fortsetzen
--   tiefe = Bloecke unter dem Start (ohne Angabe: mit GPS bis Y -58,
--           ohne GPS 48 Bloecke tief)
--
-- Aufbau (Seitenansicht):
--               [Turtle ->] [Schacht]       <- der Schacht entsteht vor ihr
--   [Truhe]  ist HINTER der Turtle, optional [Brennstoff-Truhe] unter ihr.

local args = { ... }

-- ================= Einstellungen =================
local MIN_SPRIT      = 500   -- darunter wird nachgetankt
local TANK_ZIEL      = 2000  -- so voll tankt sie aus der Truhe
local RESERVE        = 200   -- so viel muss da sein, bevor sie losfaehrt
local SCAN_RADIUS    = 8     -- Geo-Scanner-Radius (bis 8 kostenlos)
local SCANNER_MAX    = 16
local MIN_Y          = -59   -- tiefer geht sie nie (mit GPS; darunter Grundgestein)
local STANDARD_TIEFE = 48    -- Tiefe ohne GPS und ohne Angabe
local MUELL_WEGWERFEN = true -- Bruchstein, Erde, Kies ... unterwegs wegwerfen
local KOHLE_BEHALTEN = 2     -- so viele Kohle-Stapel behaelt sie als Vorrat
local GPS_TIMEOUT    = 2
-- Nur bestimmte Erze? Teile des Namens eintragen, z. B. { "diamond", "iron" }.
-- Leer = alle Erze.
local ERZ_LISTE      = {}

local HOME_DATEI    = "berg_home"
local STATUS_DATEI  = "berg_status"
local AUFTRAG_DATEI = "berg_auftrag"

local DX = { [0] = 1, 0, -1, 0 }
local DZ = { [0] = 0, 1, 0, -1 }
local RICHTUNGSNAME = { [0] = "Ost", "Sued", "West", "Nord" }
local RICHTUNGEN = { "hoch", 0, 1, 2, 3, "runter" }

local MUELL = {
  ["minecraft:cobblestone"] = true, ["minecraft:cobbled_deepslate"] = true,
  ["minecraft:stone"] = true, ["minecraft:deepslate"] = true,
  ["minecraft:dirt"] = true, ["minecraft:coarse_dirt"] = true,
  ["minecraft:rooted_dirt"] = true, ["minecraft:gravel"] = true,
  ["minecraft:sand"] = true, ["minecraft:tuff"] = true,
  ["minecraft:granite"] = true, ["minecraft:diorite"] = true,
  ["minecraft:andesite"] = true, ["minecraft:calcite"] = true,
  ["minecraft:netherrack"] = true, ["minecraft:dripstone_block"] = true,
  ["minecraft:pointed_dripstone"] = true, ["minecraft:smooth_basalt"] = true,
  ["minecraft:basalt"] = true, ["minecraft:blackstone"] = true,
}

-- ================= Zustand =================
local home = nil            -- {gps, x, y, z, f}
local auftrag = nil         -- {modus, radius, tiefe, fortschritt}
local pos = { x = 0, y = 0, z = 0, f = 0 }
local zustand = "home"
local gpsDa = false
local truheDa = false
local gegraben = {}
local tauschSeite = nil

-- ================= Dateien =================
local function schreibeDatei(name, text)
  local f = fs.open(name, "w"); f.write(text); f.close()
end

local function leseDatei(name)
  if not fs.exists(name) then return nil end
  local f = fs.open(name, "r"); local s = f.readAll(); f.close()
  return s
end

local function speichern()
  schreibeDatei(STATUS_DATEI, zustand .. " " .. pos.x .. " " .. pos.y .. " "
    .. pos.z .. " " .. pos.f)
end

local function ladeStatus()
  local s = leseDatei(STATUS_DATEI)
  if not s then return false end
  local z, x, y, zz, r = s:match("^(%S+) (%-?%d+) (%-?%d+) (%-?%d+) (%d+)")
  if not z then return false end
  zustand = z
  pos.x, pos.y, pos.z, pos.f = tonumber(x), tonumber(y), tonumber(zz), tonumber(r)
  return true
end

local function speichereHome()
  schreibeDatei(HOME_DATEI, (home.gps and "1" or "0") .. " " .. home.x .. " "
    .. home.y .. " " .. home.z .. " " .. home.f)
end

local function ladeHome()
  local s = leseDatei(HOME_DATEI)
  if not s then return end
  local g, x, y, z, f = s:match("^([01]) (%-?%d+) (%-?%d+) (%-?%d+) (%d+)")
  if g then
    home = { gps = (g == "1"), x = tonumber(x), y = tonumber(y), z = tonumber(z),
             f = tonumber(f) }
  end
end

local function speichereAuftrag()
  schreibeDatei(AUFTRAG_DATEI, auftrag.modus .. " " .. auftrag.radius .. " "
    .. auftrag.tiefe .. " " .. auftrag.fortschritt)
end

local function ladeAuftrag()
  local s = leseDatei(AUFTRAG_DATEI)
  if not s then return end
  local m, r, t, f = s:match("^(%a+) (%d+) (%d+) (%d+)")
  if m then
    auftrag = { modus = m, radius = tonumber(r), tiefe = tonumber(t), fortschritt = tonumber(f) }
  end
end

-- ================= Erkennung =================
local function hatTag(data, tag)
  if data == nil or data.tags == nil then return false end
  if data.tags[tag] == true then return true end
  for _, t in pairs(data.tags) do
    if t == tag then return true end
  end
  return false
end

local function istErz(data)
  if data == nil or data.name == nil then return false end
  local erz = hatTag(data, "c:ores") or hatTag(data, "forge:ores")
    or data.name:find("_ore$") ~= nil or data.name == "minecraft:ancient_debris"
  if not erz then return false end
  if #ERZ_LISTE == 0 then return true end
  for _, teil in ipairs(ERZ_LISTE) do
    if data.name:find(teil, 1, true) then return true end
  end
  return false
end

-- Diese Bloecke graebt sie nie ab
local function istGeschuetzt(data)
  local n = data.name
  return n == "minecraft:bedrock" or n:find("chest") or n:find("barrel")
    or n:find("shulker_box") or n:find("^computercraft:") or n:find("spawner")
    or n == "minecraft:reinforced_deepslate" or n:find("portal")
end

local function istFluessig(data)
  return data.name == "minecraft:water" or data.name == "minecraft:lava"
end

local function istModemItem(d) return d ~= nil and d.name:find("wireless_modem") ~= nil end
local function istScannerItem(d) return d ~= nil and d.name:find("geo_scanner") ~= nil end
local function istAusruestung(d) return istModemItem(d) or istScannerItem(d) end

local function istKohle(d)
  return d ~= nil and (hatTag(d, "minecraft:coals") or d.name == "minecraft:coal"
    or d.name == "minecraft:charcoal" or d.name == "minecraft:coal_block")
end

local function istMuell(d)
  return d ~= nil and (MUELL[d.name] or hatTag(d, "c:cobblestones")
    or hatTag(d, "c:stones") or hatTag(d, "c:gravels") or hatTag(d, "c:sands"))
end

local function gleich(a, b) return a.x == b.x and a.y == b.y and a.z == b.z end
local function schluessel(x, y, z) return x .. "," .. y .. "," .. z end

-- ================= Ausruestung wechseln =================
local function modemSeite()
  for _, s in ipairs({ "left", "right" }) do
    if peripheral.hasType(s, "modem") and peripheral.call(s, "isWireless") then return s end
  end
end

local function scannerSeite()
  for _, s in ipairs({ "left", "right" }) do
    if peripheral.hasType(s, "geo_scanner") or peripheral.hasType(s, "geoScanner") then
      return s
    end
  end
end

local function findeItem(pruefe)
  for s = 1, 16 do
    if pruefe(turtle.getItemDetail(s)) then return s end
  end
end

local function ruesteAus(istItem, findeSeite)
  local seite = findeSeite()
  if seite then return seite end
  local slot = findeItem(istItem)
  if not slot then return nil end
  local vorher = turtle.getSelectedSlot()
  turtle.select(slot)
  local seiten = tauschSeite and { tauschSeite } or { "left", "right" }
  for _, s in ipairs(seiten) do
    local anlegen = (s == "left") and turtle.equipLeft or turtle.equipRight
    if anlegen() then
      local zurueck = turtle.getItemDetail(slot)
      if zurueck and zurueck.name:find("pickaxe") then
        anlegen()                                -- Spitzhacke erwischt: zurueck
      else
        tauschSeite = s
        turtle.select(vorher)
        sleep(0.2)
        return findeSeite()
      end
    end
  end
  turtle.select(vorher)
  return nil
end

-- ================= GPS =================
local function gpsOrt()
  if not gpsDa then return nil end
  if not ruesteAus(istModemItem, modemSeite) then return nil end
  local x, y, z = gps.locate(GPS_TIMEOUT)
  if not x then return nil end
  return { x = math.floor(x + 0.5), y = math.floor(y + 0.5), z = math.floor(z + 0.5) }
end

-- Blickrichtung messen: ein Schritt, GPS vergleichen, zurueck.
-- nurFrei = true: nichts dafuer abbauen (zuhause).
local function bestimmeRichtung(nurFrei)
  local a = gpsOrt()
  if not a then return false end
  for _ = 1, 4 do
    local ok, data = turtle.inspect()
    local frei = not ok or (not nurFrei and not istGeschuetzt(data))
    if frei then
      if ok then turtle.dig() end
      if turtle.forward() then
        local b = gpsOrt()
        local zurueckOk = false
        for _ = 1, 10 do
          if turtle.back() then zurueckOk = true; break end
          sleep(0.5)
        end
        if b then
          for f = 0, 3 do
            if b.x - a.x == DX[f] and b.z - a.z == DZ[f] then
              local hier = zurueckOk and a or b
              pos.x, pos.y, pos.z, pos.f = hier.x, hier.y, hier.z, f
              speichern()
              return true
            end
          end
        end
        if not zurueckOk then return false end
      end
    end
    turtle.turnRight()
  end
  return false
end

-- ================= Sprit =================
local function istBrennbar(d)
  return d ~= nil and not istAusruestung(d)
end

local function tanken(ziel)
  ziel = ziel or MIN_SPRIT
  local lvl = turtle.getFuelLevel()
  if lvl == "unlimited" or lvl >= ziel then return end
  for s = 1, 16 do
    if turtle.getFuelLevel() >= ziel then break end
    local d = turtle.getItemDetail(s, true)
    if istBrennbar(d) then
      turtle.select(s)
      if turtle.refuel(0) then
        while turtle.getFuelLevel() < ziel and turtle.getItemCount(s) > 0 do
          if not turtle.refuel(1) then break end
        end
      end
    end
  end
  turtle.select(1)
end

local function genugSprit(ziel)
  local lvl = turtle.getFuelLevel()
  return lvl == "unlimited" or lvl >= (ziel or MIN_SPRIT)
end

local function freierSlot()
  for s = 1, 16 do
    if turtle.getItemCount(s) == 0 then return s end
  end
end

local function istStarkerBrennstoffName(name)
  return (name:find("coal") and not name:find("ore"))
    or name == "minecraft:lava_bucket" or name == "minecraft:blaze_rod"
end

-- Stapel aus einer Truhe nehmen, Brennstoff verbrennen, Rest zuruecklegen.
local function holeAus(saugen, ablegen)
  local zurueckLegen = {}
  for _ = 1, 8 do
    if genugSprit(TANK_ZIEL) then break end
    local s = freierSlot()
    if not s then break end
    turtle.select(s)
    if not saugen() then break end
    local d = turtle.getItemDetail(s)
    if d and istStarkerBrennstoffName(d.name) and turtle.refuel(0) then
      while not genugSprit(TANK_ZIEL) and turtle.getItemCount(s) > 0 do
        if not turtle.refuel(1) then break end
      end
    end
    if turtle.getItemCount(s) > 0 then zurueckLegen[#zurueckLegen + 1] = s end
  end
  for _, s in ipairs(zurueckLegen) do
    turtle.select(s)
    ablegen()
  end
  turtle.select(1)
end

local function brennstoffSlot(seite)
  local ok, inhalt = pcall(peripheral.call, seite, "list")
  if not ok or type(inhalt) ~= "table" then return nil end
  local best
  for slot, item in pairs(inhalt) do
    if istStarkerBrennstoffName(item.name) and (not best or slot < best) then best = slot end
  end
  return best, inhalt
end

-- Brennstoff in der Truhe nach vorn (Slot 1) schieben, damit suck ihn greift
local function nachVorne(seite, slot, inhalt)
  if slot == 1 then return end
  if inhalt[1] then
    local okG, groesse = pcall(peripheral.call, seite, "size")
    if not okG then return end
    local frei
    for i = 2, groesse do
      if not inhalt[i] then frei = i; break end
    end
    if not frei then return end
    pcall(peripheral.call, seite, "pushItems", seite, 1, 64, frei)
  end
  pcall(peripheral.call, seite, "pushItems", seite, slot, 64, 1)
end

local SAUGEN = {
  front  = { turtle.suck, turtle.drop },
  top    = { turtle.suckUp, turtle.dropUp },
  bottom = { turtle.suckDown, turtle.dropDown },
}

local function holeAusSeite(seite, name)
  for _ = 1, 6 do
    if genugSprit(TANK_ZIEL) then return end
    local slot, inhalt = brennstoffSlot(seite)
    if not slot then return end
    print("Hole Kohle aus der Truhe " .. name .. " ...")
    nachVorne(seite, slot, inhalt)
    holeAus(SAUGEN[seite][1], SAUGEN[seite][2])
  end
end

-- Nur zuhause: Inventar, dann alle Truhen ringsum (oben, unten, 4 Seiten)
local function tankenZuhause()
  tanken()
  if genugSprit() then return end
  for _, seite in ipairs({ "bottom", "top" }) do
    if not genugSprit() and peripheral.hasType(seite, "inventory") then
      holeAusSeite(seite, seite == "top" and "oben" or "unten")
    end
  end
  for i = 0, 3 do
    if genugSprit() then break end
    schaue((home.f + 2 + i) % 4)
    if peripheral.hasType("front", "inventory") then holeAusSeite("front", "daneben") end
  end
  schaue(home.f)
end

local function sicherSprit()
  tankenZuhause()
  while not genugSprit(RESERVE) do
    print("Zu wenig Sprit (" .. turtle.getFuelLevel() .. "). Bitte Kohle in die Turtle oder Truhe legen.")
    local t = os.startTimer(30)
    repeat
      local e, id = os.pullEvent()
    until e == "turtle_inventory" or (e == "timer" and id == t)
    tankenZuhause()
  end
end

-- ================= Bewegung =================
function schaue(f)   -- global, weil tankenZuhause sie vorher schon braucht
  local diff = (f - pos.f) % 4
  if diff == 1 then turtle.turnRight()
  elseif diff == 2 then turtle.turnRight(); turtle.turnRight()
  elseif diff == 3 then turtle.turnLeft() end
  if diff ~= 0 then pos.f = f; speichern() end
end

local function delta(r)
  if r == "hoch" then return 0, 1, 0 end
  if r == "runter" then return 0, -1, 0 end
  return DX[r], 0, DZ[r]
end

local function gegenteil(r)
  if r == "hoch" then return "runter" end
  if r == "runter" then return "hoch" end
  return (r + 2) % 4
end

local function inspiziere(r)
  if r == "hoch" then return turtle.inspectUp() end
  if r == "runter" then return turtle.inspectDown() end
  schaue(r); return turtle.inspect()
end

local function grabe(r)
  if r == "hoch" then return turtle.digUp() end
  if r == "runter" then return turtle.digDown() end
  schaue(r); return turtle.dig()
end

local function angreifen(r)
  if r == "hoch" then return turtle.attackUp() end
  if r == "runter" then return turtle.attackDown() end
  schaue(r); return turtle.attack()
end

local function schritt(r)
  if r == "hoch" then return turtle.up() end
  if r == "runter" then return turtle.down() end
  schaue(r); return turtle.forward()
end

-- Ein Block in Richtung r, graebt dabei alles weg ausser geschuetzten Bloecken.
-- versuche = nil: so lange probieren, bis es klappt.
local function bewege(r, versuche)
  local n = 0
  while true do
    if schritt(r) then
      local dx, dy, dz = delta(r)
      pos.x, pos.y, pos.z = pos.x + dx, pos.y + dy, pos.z + dz
      speichern()
      gegraben[schluessel(pos.x, pos.y, pos.z)] = true
      return true
    end
    n = n + 1
    if versuche and n >= versuche then return false end
    local ok, data = inspiziere(r)
    if not ok then
      angreifen(r)                               -- Mob im Weg
    elseif istGeschuetzt(data) then
      if versuche then return false end
      print("Geschuetzter Block im Weg (" .. data.name .. ") - warte ...")
      sleep(5)
    elseif not istFluessig(data) then
      grabe(r)                                   -- Kies/Sand faellt nach: nochmal
    end
    if n > 3 then sleep(0.3) end
  end
end

local function basis()
  return home.x + DX[home.f], home.y, home.z + DZ[home.f]
end

-- Hauptachse = Blickrichtung der Turtle zuhause, Querachse = rechtwinklig dazu
local function achsen()
  if home.f % 2 == 0 then return "x", "z" end
  return "z", "x"
end

local function achseFahren(achse, ziel, versuche)
  while pos[achse] ~= ziel do
    local r
    if achse == "x" then r = (ziel > pos.x) and 0 or 2
    elseif achse == "z" then r = (ziel > pos.z) and 1 or 3
    else r = (ziel > pos.y) and "hoch" or "runter" end
    if not bewege(r, versuche) then return false end
  end
  return true
end

-- Ueber den Schacht fahren: erst quer, dann laengs zur Schachtsaeule, im
-- Schacht hoch/runter, dann laengs und quer zum Ziel. So benutzt sie die
-- vorhandenen Gaenge statt neue zu graben.
local function ueberSchacht(tx, ty, tz)
  local haupt, quer = achsen()
  local bx, _, bz = basis()
  local saeule = { x = bx, z = bz }
  local ziel = { x = tx, y = ty, z = tz }
  if pos.y ~= ty then
    achseFahren(quer, saeule[quer])
    achseFahren(haupt, saeule[haupt])
    achseFahren("y", ty)
  end
  achseFahren(haupt, ziel[haupt])
  achseFahren(quer, ziel[quer])
end

-- Direkt zu einer Zelle (fuer Erze nah beieinander). false = nicht erreichbar.
local function direktZu(tx, ty, tz)
  local umwege = 0
  while not (pos.x == tx and pos.y == ty and pos.z == tz) do
    local wege = {}
    if ty < pos.y then wege[#wege + 1] = "runter" end
    if ty > pos.y then wege[#wege + 1] = "hoch" end
    if pos.x ~= tx then wege[#wege + 1] = (tx > pos.x) and 0 or 2 end
    if pos.z ~= tz then wege[#wege + 1] = (tz > pos.z) and 1 or 3 end
    local geschafft = false
    for _, r in ipairs(wege) do
      if bewege(r, 6) then geschafft = true; break end
    end
    if not geschafft then
      umwege = umwege + 1
      if umwege > 6 or not bewege("hoch", 6) then return false end
    end
  end
  return true
end

local function heimFahren()
  if gleich(pos, home) then schaue(home.f); return end
  local bx, by, bz = basis()
  ueberSchacht(bx, by, bz)
  achseFahren("y", by)
  bewege((home.f + 2) % 4)
  schaue(home.f)
end

local function heimWeg()
  local bx, by, bz = basis()
  return math.abs(pos.x - bx) + math.abs(pos.z - bz) + math.abs(pos.y - by) + 5
end

-- ================= Inventar =================
local function platzMachen()
  if not MUELL_WEGWERFEN then return end
  for s = 1, 16 do
    if istMuell(turtle.getItemDetail(s, true)) then
      turtle.select(s)
      turtle.dropUp()
    end
  end
  turtle.select(1)
end

local function inventarVoll()
  if freierSlot() then return false end
  platzMachen()
  return freierSlot() == nil
end

-- Nur zuhause: alles in die Truhe hinter ihr, ausser Ausruestung und etwas Kohle
local function abladen()
  tanken()
  if truheDa then
    schaue((home.f + 2) % 4)
    local kohle = 0
    for s = 1, 16 do
      local d = turtle.getItemDetail(s, true)
      local behalten = istAusruestung(d)
      if istKohle(d) and kohle < KOHLE_BEHALTEN then
        behalten = true
        kohle = kohle + 1
      end
      if d and not behalten then
        turtle.select(s)
        if not turtle.drop() then print("Truhe ist voll! Slot " .. s .. " bleibt drin.") end
      end
    end
    turtle.select(1)
    schaue(home.f)
  end
  tankenZuhause()
end

-- Heim, abladen, tanken und zurueck an dieselbe Stelle
local function zwischendurchHeim(grund)
  print(grund .. " - fahre kurz heim ...")
  local merke = { x = pos.x, y = pos.y, z = pos.z }
  zustand = "heimweg"; speichern()
  heimFahren()
  abladen()
  sicherSprit()
  zustand = "unterwegs"; speichern()
  bewege(home.f)
  ueberSchacht(merke.x, merke.y, merke.z)
end

local function vorbereiten(weg)
  if inventarVoll() then
    if truheDa then zwischendurchHeim("Inventar voll") else platzMachen() end
  end
  if not genugSprit(weg + heimWeg() + 20) then
    tanken(MIN_SPRIT)
    if not genugSprit(weg + heimWeg() + 20) then zwischendurchHeim("Sprit wird knapp") end
  end
end

-- ================= Erzadern =================
-- Baut eine Ader ab, die in Richtung r beginnt, und kommt zurueck.
local function aderAbbauen(r)
  local start = { x = pos.x, y = pos.y, z = pos.z }
  if not bewege(r, 10) then return 0 end
  local pfad = { r }
  local stapel = { { i = 0 } }
  local besucht = { [schluessel(start.x, start.y, start.z)] = true }
  besucht[schluessel(pos.x, pos.y, pos.z)] = true
  local anzahl = 1
  while #stapel > 0 do
    local st = stapel[#stapel]
    st.i = st.i + 1
    if st.i > #RICHTUNGEN then
      table.remove(stapel)
      bewege(gegenteil(table.remove(pfad)))
    else
      local rr = RICHTUNGEN[st.i]
      local dx, dy, dz = delta(rr)
      local k = schluessel(pos.x + dx, pos.y + dy, pos.z + dz)
      if not besucht[k] then
        besucht[k] = true
        local ok, data = inspiziere(rr)
        if ok and istErz(data) and pos.y + dy >= home.y - auftrag.tiefe - 2 then
          if inventarVoll() then platzMachen() end
          if bewege(rr, 10) then
            pfad[#pfad + 1] = rr
            stapel[#stapel + 1] = { i = 0 }
            anzahl = anzahl + 1
          end
        end
      end
    end
  end
  return anzahl
end

-- Schaut ringsum (ohne die Richtung, aus der sie kam) nach Erz
local function erzeRingsum(kamAus)
  local n = 0
  for _, r in ipairs(RICHTUNGEN) do
    if r ~= kamAus then
      local ok, data = inspiziere(r)
      if ok and istErz(data) then n = n + aderAbbauen(r) end
    end
  end
  return n
end

-- ================= Geo Scanner =================
local function scanne(radius)
  local seite = ruesteAus(istScannerItem, scannerSeite)
  if not seite then return nil end
  for _ = 1, 10 do
    local daten = peripheral.call(seite, "scan", math.min(radius or SCAN_RADIUS, SCANNER_MAX))
    if daten then return daten end
    sleep(1)
  end
  return nil
end

local function istAbsolut(daten, radius)
  for _, b in ipairs(daten) do
    if math.abs(b.x) > radius + 1 or math.abs(b.y) > radius + 1 or math.abs(b.z) > radius + 1 then
      return true
    end
  end
  return false
end

local function untersteEbene()
  local unten = home.y - auftrag.tiefe
  if home.gps then unten = math.max(unten, MIN_Y) end
  return unten
end

local function imAuftrag(x, y, z)
  local bx, by, bz = basis()
  return y < by and y >= untersteEbene()
    and math.abs(x - bx) <= auftrag.radius and math.abs(z - bz) <= auftrag.radius
end

-- Scanpunkte: Schichten von oben nach unten, je Schicht ein Raster
-- (Abstand 2x Scanradius), Schlangenlinie fuer kurze Wege.
local function scanPunkte()
  local bx, by, bz = basis()
  local haupt, _ = achsen()
  local abstand = 2 * SCAN_RADIUS
  local n = math.max(0, math.ceil((auftrag.radius - SCAN_RADIUS) / abstand))
  local liste = {}
  local y = by - 1 - SCAN_RADIUS
  local unten = untersteEbene()
  local schicht = 0
  while true do
    local yy = math.max(y, unten)
    for a = -n, n do
      local reihe = {}
      for b = -n, n do reihe[#reihe + 1] = b end
      if (a + n + schicht) % 2 == 1 then
        local umgedreht = {}
        for i = #reihe, 1, -1 do umgedreht[#umgedreht + 1] = reihe[i] end
        reihe = umgedreht
      end
      for _, b in ipairs(reihe) do
        local px, pz
        if haupt == "x" then px, pz = bx + a * abstand, bz + b * abstand
        else px, pz = bx + b * abstand, bz + a * abstand end
        liste[#liste + 1] = { x = px, y = yy, z = pz }
      end
    end
    if yy - SCAN_RADIUS <= unten then break end
    y = y - (2 * SCAN_RADIUS + 1)
    schicht = schicht + 1
  end
  return liste
end

-- Scannt an der aktuellen Stelle und baut alle Erze im Auftragsgebiet ab
local function erzeAnPunkt()
  local daten = scanne()
  if not daten then return nil end
  local absolut = istAbsolut(daten, SCAN_RADIUS)
  if absolut and not home.gps then
    print("Scanner liefert Weltkoordinaten - dafuer wird GPS gebraucht.")
    return nil
  end
  local ziele = {}
  for _, b in ipairs(daten) do
    if istErz(b) then
      local x, y, z = b.x, b.y, b.z
      if not absolut then x, y, z = pos.x + x, pos.y + y, pos.z + z end
      if imAuftrag(x, y, z) then ziele[#ziele + 1] = { x = x, y = y, z = z } end
    end
  end
  local anzahl = 0
  while #ziele > 0 do
    local besterI, bester = nil, math.huge
    for i, z in ipairs(ziele) do
      local d = math.abs(z.x - pos.x) + math.abs(z.y - pos.y) + math.abs(z.z - pos.z)
      if d < bester then besterI, bester = i, d end
    end
    local z = table.remove(ziele, besterI)
    if not gegraben[schluessel(z.x, z.y, z.z)] then
      vorbereiten(bester * 2)
      if direktZu(z.x, z.y, z.z) then anzahl = anzahl + 1 end
    end
  end
  return anzahl
end

local function erzAbbau()
  local punkte = scanPunkte()
  print("Erzabbau: " .. #punkte .. " Scanpunkte, Radius " .. auftrag.radius
    .. ", bis Y " .. untersteEbene())
  local summe = 0
  for i = auftrag.fortschritt + 1, #punkte do
    local p = punkte[i]
    vorbereiten(math.abs(p.x - pos.x) + math.abs(p.y - pos.y) + math.abs(p.z - pos.z))
    ueberSchacht(p.x, p.y, p.z)
    local n = erzeAnPunkt()
    if n == nil then return false end
    summe = summe + n
    print("Punkt " .. i .. "/" .. #punkte .. ": " .. n .. " Erze (gesamt " .. summe .. ")")
    auftrag.fortschritt = i
    speichereAuftrag()
  end
  return true
end

-- ================= Streifenabbau (ohne Scanner) =================
local function streifenAbbau()
  local bx, by, bz = basis()
  local ebene = untersteEbene()
  local haupt, quer = achsen()
  local d = home.f
  local seiten = { (d + 1) % 4, (d + 3) % 4 }
  local L = auftrag.radius
  local summe = 0
  print("Streifenabbau auf Y " .. ebene .. ": Hauptgang " .. L
    .. ", Seitengaenge alle 3 Bloecke")
  for i = auftrag.fortschritt, L do
    local mx, mz = bx + DX[d] * i, bz + DZ[d] * i
    vorbereiten(5)
    ueberSchacht(mx, ebene, mz)
    summe = summe + erzeRingsum((d + 2) % 4)
    if i > 0 and i % 3 == 0 then
      for _, s in ipairs(seiten) do
        for j = 1, L do
          vorbereiten(j + 2)
          ueberSchacht(mx + DX[s] * j, ebene, mz + DZ[s] * j)
          summe = summe + erzeRingsum((s + 2) % 4)
        end
        ueberSchacht(mx, ebene, mz)              -- zurueck in den Hauptgang
      end
    end
    auftrag.fortschritt = i + 1
    speichereAuftrag()
    print("Hauptgang " .. i .. "/" .. L .. " - Erzbloecke bisher: " .. summe)
  end
  return true
end

-- ================= Neustart nach Unterbrechung =================
local function wiederherstellen()
  local ist = gpsOrt()
  if ist then
    pos.x, pos.y, pos.z = ist.x, ist.y, ist.z
    if bestimmeRichtung(gleich(ist, home)) then
      print("GPS: " .. pos.x .. "," .. pos.y .. "," .. pos.z .. ", Blick " .. RICHTUNGSNAME[pos.f])
    else
      print("Blickrichtung per GPS nicht messbar - nutze gespeicherten Wert.")
    end
  elseif gpsDa then
    print("GPS antwortet nicht - nutze gespeicherte Position.")
  end
  if not gleich(pos, home) then
    print("Bin nicht zuhause - fahre ueber den Schacht zurueck ...")
    heimFahren()
  end
  zustand = "home"; speichern()
  schaue(home.f)
end

-- ================= Einrichtung =================
local function frageRichtung()
  print("Wohin schaut die Turtle? (F3, 'Facing')  n/o/s/w:")
  local m = { n = 3, o = 0, e = 0, s = 1, w = 2 }
  while true do
    local a = (read() or ""):lower():sub(1, 1)
    if m[a] then return m[a] end
    print("Bitte n, o, s oder w eingeben.")
  end
end

local function neuesHome()
  local ort = gpsOrt()
  local f = 0
  if ort then
    pos.x, pos.y, pos.z = ort.x, ort.y, ort.z
    if bestimmeRichtung(true) then f = pos.f
    else
      print("Konnte die Richtung nicht messen (keine Seite frei).")
      f = frageRichtung()
    end
  else
    pos.x, pos.y, pos.z = 0, 0, 0
  end
  pos.f = f
  home = { gps = (ort ~= nil), x = pos.x, y = pos.y, z = pos.z, f = f }
  speichereHome()
  zustand = "home"; speichern()
  print("Zuhause: " .. home.x .. "," .. home.y .. "," .. home.z
    .. (home.gps and (", Blick " .. RICHTUNGSNAME[f]) or " (ohne GPS)"))
end

local function hilfe()
  print("Aufruf:")
  print("  bergbau erz <radius> [tiefe]")
  print("  bergbau streifen <laenge> [tiefe]")
  print("  bergbau   (Auftrag fortsetzen)")
end

local function einrichten()
  tanken()
  gpsDa = modemSeite() ~= nil or findeItem(istModemItem) ~= nil
  if not gpsDa then print("Kein Funk-/Endermodem - arbeite ohne GPS.")
  elseif not gpsOrt() then print("Modem da, aber GPS antwortet nicht.") end

  ladeHome()
  ladeAuftrag()
  local hatStatus = ladeStatus()
  local modus = args[1]

  if modus == "erz" or modus == "streifen" then
    local radius = tonumber(args[2])
    if not radius or radius < 1 or radius > 128 then
      print("Bitte einen Radius/eine Laenge von 1 bis 128 angeben.")
      hilfe()
      return false
    end
    if home and hatStatus and zustand ~= "home" then
      print("Hole die Turtle erst zurueck ...")
      if not home.gps then gpsDa = false end
      if not hatStatus then pos.x, pos.y, pos.z, pos.f = home.x, home.y, home.z, home.f end
      wiederherstellen()
    end
    if gpsDa and not gpsOrt() then gpsDa = false end
    neuesHome()
    local tiefe = tonumber(args[3])
    if not tiefe then
      tiefe = home.gps and math.max(8, home.y - (MIN_Y + 1)) or STANDARD_TIEFE
    end
    if modus == "erz" and not (scannerSeite() or findeItem(istScannerItem)) then
      print("Kein Geo Scanner - mache Streifenabbau.")
      modus = "streifen"
    end
    auftrag = { modus = modus, radius = math.floor(radius), tiefe = math.floor(tiefe),
                fortschritt = 0 }
    speichereAuftrag()
    return true
  end

  if not home or not auftrag then
    print("Kein angefangener Auftrag.")
    hilfe()
    return false
  end
  if not home.gps then gpsDa = false end
  if not hatStatus then pos.x, pos.y, pos.z, pos.f = home.x, home.y, home.z, home.f end
  wiederherstellen()
  return true
end

-- ================= Hauptprogramm =================
if not einrichten() then return end
truheDa = peripheral.hasType("back", "inventory")
if not truheDa then print("Hinweis: keine Truhe hinter der Turtle - alles bleibt im Inventar.") end
turtle.select(1)
sicherSprit()

zustand = "unterwegs"; speichern()
local fertig
if auftrag.modus == "erz" then
  fertig = erzAbbau()
  if not fertig then
    print("Scannen klappt nicht - wechsle zum Streifenabbau.")
    auftrag.modus = "streifen"
    auftrag.fortschritt = 0
    speichereAuftrag()
  end
end
if auftrag.modus == "streifen" then
  fertig = streifenAbbau()
end

zustand = "heimweg"; speichern()
heimFahren()
zustand = "home"; speichern()
abladen()
if fertig then
  fs.delete(AUFTRAG_DATEI)
  print("Auftrag fertig.")
end
