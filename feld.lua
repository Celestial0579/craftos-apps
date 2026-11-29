-- feld.lua - Farming Turtle (Version 1)
-- CC: Tweaked, Minecraft 1.21.1 (FTB Evolution)
--
-- Was sie kann:
--   * Faehrt ein rechteckiges Feld in Schlangenlinien ab (einen Block ueber
--     den Pflanzen), erntet nur reife Pflanzen und pflanzt sofort nach.
--   * Kennt Weizen, Karotten, Kartoffeln, Rote Bete, Netherwarzen,
--     Fackellilie, Kannenpflanze und Mod-Pflanzen nach dem Muster
--     "xyz_crop" -> "xyz_seeds" (z. B. Mystical Agriculture).
--   * Erntet Melonen und Kuerbisse (die Staengel bleiben stehen).
--   * Bepflanzt leere Felder, pfluegt dabei Erde/Gras selbst um.
--   * Duengt unreife Pflanzen mit Knochenmehl, wenn welches dabei ist.
--   * Laedt die Ernte in die Truhe unter sich, behaelt Saatgut fuer
--     die naechste Runde, tankt aus den Truhen ringsum (Kohle zuerst).
--   * GPS (optional) und Neustart-Fest: findet nach Unterbrechung heim.
--
-- Aufrufe:
--   feld <laenge> <breite> [minuten]  - Feld einrichten und starten
--   feld                              - weiterlaufen lassen (fuer startup)
--   laenge = Reihen nach vorn, breite = Spalten nach rechts,
--   minuten = Pause zwischen zwei Runden (Standard 10)
--
-- Aufbau (von der Seite):
--     [Turtle ->]                       <- Turtle schwebt auf Pflanzenhoehe + 1
--     [Truhe]    [Pflanze][Pflanze]...  <- Truhe unter der Turtle
--                [Acker  ][Acker  ]...
-- Von oben: das Feld beginnt direkt vor der Turtle und geht nach rechts.

local args = { ... }

-- ================= Einstellungen =================
local MIN_SPRIT        = 200
local TANK_ZIEL        = 1000
local STANDARD_PAUSE   = 10     -- Minuten zwischen zwei Runden
local DUENGEN          = true   -- Knochenmehl auf unreife Pflanzen
local LEER_BEPFLANZEN  = true   -- leere Felder mit Saat aus Slot 1 bepflanzen
local UMPFLUEGEN       = true   -- Erde/Gras unter leeren Feldern umpfluegen
local SAAT_BEHALTEN    = 64     -- so viel von jeder Saat behaelt sie
local GPS_TIMEOUT      = 2

local HOME_DATEI   = "feld_home"
local STATUS_DATEI = "feld_status"

-- Hoechstes Wachstumsalter, wo es nicht 7 ist
local MAX_ALTER = {
  ["minecraft:beetroots"] = 3, ["minecraft:nether_wart"] = 3,
  ["minecraft:torchflower_crop"] = 1, ["minecraft:pitcher_crop"] = 4,
}
-- Welches Item pflanzt welche Pflanze
local SAAT = {
  ["minecraft:wheat"] = "minecraft:wheat_seeds",
  ["minecraft:carrots"] = "minecraft:carrot",
  ["minecraft:potatoes"] = "minecraft:potato",
  ["minecraft:beetroots"] = "minecraft:beetroot_seeds",
  ["minecraft:nether_wart"] = "minecraft:nether_wart",
  ["minecraft:torchflower_crop"] = "minecraft:torchflower_seeds",
  ["minecraft:pitcher_crop"] = "minecraft:pitcher_pod",
}
local FRUECHTE = { ["minecraft:melon"] = true, ["minecraft:pumpkin"] = true }
local PFLUEGBAR = {
  ["minecraft:dirt"] = true, ["minecraft:grass_block"] = true,
  ["minecraft:coarse_dirt"] = true, ["minecraft:rooted_dirt"] = true,
  ["minecraft:dirt_path"] = true,
}

local DX = { [0] = 1, 0, -1, 0 }
local DZ = { [0] = 0, 1, 0, -1 }
local RICHTUNGSNAME = { [0] = "Ost", "Sued", "West", "Nord" }

-- ================= Zustand =================
local home = nil       -- {gps, x, y, z, f, laenge, breite, pause}
local pos = { x = 0, y = 0, z = 0, f = 0 }
local zustand = "home"
local gpsDa = false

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
  schreibeDatei(HOME_DATEI, (home.gps and "1" or "0") .. " " .. home.x .. " " .. home.y
    .. " " .. home.z .. " " .. home.f .. " " .. home.laenge .. " " .. home.breite
    .. " " .. home.pause)
end

local function ladeHome()
  local s = leseDatei(HOME_DATEI)
  if not s then return end
  local g, x, y, z, f, l, b, p =
    s:match("^([01]) (%-?%d+) (%-?%d+) (%-?%d+) (%d+) (%d+) (%d+) (%d+)")
  if g then
    home = { gps = (g == "1"), x = tonumber(x), y = tonumber(y), z = tonumber(z),
             f = tonumber(f), laenge = tonumber(l), breite = tonumber(b), pause = tonumber(p) }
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

local function saatFuer(block)
  if SAAT[block] then return SAAT[block] end
  local s = block:gsub("_crops?$", "_seeds")
  return s
end

local function istPflanze(data)
  if not data.state or data.state.age == nil then return false end
  if data.name:find("_stem$") then return false end   -- Melonen-/Kuerbisstaengel stehen lassen
  return hatTag(data, "minecraft:crops") or hatTag(data, "c:crops")
    or SAAT[data.name] ~= nil or data.name:find("_crops?$") ~= nil
end

local function istReif(data)
  local max = MAX_ALTER[data.name] or 7
  return data.state.age >= max
end

local function istSaatItem(d)
  if d == nil then return false end
  if hatTag(d, "c:seeds") or d.name:find("_seeds$") then return true end
  for _, s in pairs(SAAT) do
    if s == d.name then return true end
  end
  return false
end

local function istKohle(d)
  return d ~= nil and (hatTag(d, "minecraft:coals") or d.name == "minecraft:coal"
    or d.name == "minecraft:charcoal" or d.name == "minecraft:coal_block")
end

local function istModemItem(d) return d ~= nil and d.name:find("wireless_modem") ~= nil end
local function istDuenger(d) return d ~= nil and d.name == "minecraft:bone_meal" end
local function gleich(a, b) return a.x == b.x and a.y == b.y and a.z == b.z end

local function weichOderLaub(data)
  return hatTag(data, "minecraft:replaceable") or hatTag(data, "minecraft:leaves")
    or hatTag(data, "minecraft:flowers") or data.name == "minecraft:snow"
end

-- ================= GPS =================
local function modemSeite()
  for _, s in ipairs({ "left", "right" }) do
    if peripheral.hasType(s, "modem") and peripheral.call(s, "isWireless") then return s end
  end
end

local function gpsOrt()
  if not gpsDa or not modemSeite() then return nil end
  local x, y, z = gps.locate(GPS_TIMEOUT)
  if not x then return nil end
  return { x = math.floor(x + 0.5), y = math.floor(y + 0.5), z = math.floor(z + 0.5) }
end

-- Blickrichtung per GPS: ein Schritt in einen freien Block und zurueck
local function bestimmeRichtung()
  local a = gpsOrt()
  if not a then return false end
  for _ = 1, 4 do
    if not turtle.detect() and turtle.forward() then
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
    turtle.turnRight()
  end
  return false
end

-- ================= Sprit =================
local function freierSlot()
  for s = 1, 16 do
    if turtle.getItemCount(s) == 0 then return s end
  end
end

local function genugSprit(ziel)
  local lvl = turtle.getFuelLevel()
  return lvl == "unlimited" or lvl >= (ziel or MIN_SPRIT)
end

-- Nur echten Brennstoff aus dem Inventar (kein Saatgut, keine Ernte)
local function tanken(ziel)
  if genugSprit(ziel) then return end
  for s = 1, 16 do
    if genugSprit(ziel) then break end
    local d = turtle.getItemDetail(s, true)
    if istKohle(d) or (d and d.name == "minecraft:lava_bucket") then
      turtle.select(s)
      while not genugSprit(ziel) and turtle.getItemCount(s) > 0 do
        if not turtle.refuel(1) then break end
      end
    end
  end
  turtle.select(1)
end

local function istStarkerBrennstoffName(name)
  return (name:find("coal") and not name:find("ore"))
    or name == "minecraft:lava_bucket" or name == "minecraft:blaze_rod"
end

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

-- ================= Bewegung =================
local function schaue(f)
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

local function inspiziere(r)
  if r == "hoch" then return turtle.inspectUp() end
  if r == "runter" then return turtle.inspectDown() end
  schaue(r); return turtle.inspect()
end

local function schritt(r)
  if r == "hoch" then return turtle.up() end
  if r == "runter" then return turtle.down() end
  schaue(r); return turtle.forward()
end

-- Ein Block in Richtung r. Raeumt nur Gras/Laub weg, verscheucht Mobs.
local function bewege(r, versuche)
  for _ = 1, versuche or 1000000 do
    if schritt(r) then
      local dx, dy, dz = delta(r)
      pos.x, pos.y, pos.z = pos.x + dx, pos.y + dy, pos.z + dz
      speichern()
      return true
    end
    local ok, data = inspiziere(r)
    if not ok then
      if r == "hoch" then turtle.attackUp() elseif r == "runter" then turtle.attackDown()
      else turtle.attack() end
    elseif weichOderLaub(data) then
      if r == "hoch" then turtle.digUp() elseif r == "runter" then turtle.digDown()
      else turtle.dig() end
    elseif not versuche then
      print("Block im Weg (" .. data.name .. ") - bitte entfernen.")
      sleep(5)
    else
      return false
    end
    sleep(0.3)
  end
  return false
end

-- Waagerecht einen Schritt; ist etwas im Weg, oben drueber.
local function fahre(r)
  if bewege(r, 5) then return true end
  if not bewege("hoch", 5) then return false end
  return fahre(r)
end

-- Nach dem Fahren wieder auf Arbeitshoehe (home.y) absinken, wenn frei
local function aufArbeitshoehe()
  while pos.y > home.y do
    if not bewege("runter", 3) then return false end
  end
  while pos.y < home.y do
    if not bewege("hoch", 3) then return false end
  end
  return true
end

local function rechts() return (home.f + 1) % 4 end

-- Weltkoordinaten der Feldzelle (Reihe i nach vorn, Spalte j nach rechts)
local function zelle(i, j)
  return home.x + DX[home.f] * (i + 1) + DX[rechts()] * j,
         home.z + DZ[home.f] * (i + 1) + DZ[rechts()] * j
end

local function geheZu(tx, tz)
  while pos.x ~= tx do
    if not fahre(tx > pos.x and 0 or 2) then return false end
  end
  while pos.z ~= tz do
    if not fahre(tz > pos.z and 1 or 3) then return false end
  end
  aufArbeitshoehe()
  return true
end

local function heimFahren()
  aufArbeitshoehe()
  -- erst quer zur ersten Spalte, dann nach vorn/hinten bis nach Hause
  local haupt = (home.f % 2 == 0) and "x" or "z"
  if haupt == "x" then
    while pos.z ~= home.z do
      if not fahre(home.z > pos.z and 1 or 3) then sleep(5) end
    end
  else
    while pos.x ~= home.x do
      if not fahre(home.x > pos.x and 0 or 2) then sleep(5) end
    end
  end
  while not (pos.x == home.x and pos.z == home.z) do
    if not geheZu(home.x, home.z) then sleep(5) end
  end
  aufArbeitshoehe()
  schaue(home.f)
end

-- ================= Zuhause: abladen, tanken =================
local function abladen()
  if not peripheral.hasType("bottom", "inventory") then
    print("Keine Truhe unter mir - Ernte bleibt im Inventar.")
    return
  end
  local behalten = {}      -- Item-Name -> schon behaltene Menge
  for s = 1, 16 do
    local d = turtle.getItemDetail(s, true)
    if d then
      local menge = behalten[d.name] or 0
      local bleibt = istModemItem(d) or istDuenger(d)
        or (istKohle(d) and menge < 64)
        or (istSaatItem(d) and menge < SAAT_BEHALTEN)
      if bleibt then
        behalten[d.name] = menge + d.count
      else
        turtle.select(s)
        if not turtle.dropDown() then print("Truhe ist voll! Slot " .. s .. " bleibt drin.") end
      end
    end
  end
  turtle.select(1)
end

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

local function spritFuerRunde()
  return home.laenge * home.breite + 2 * (home.laenge + home.breite) + 20
end

local function sicherSprit()
  tankenZuhause()
  while not genugSprit(spritFuerRunde()) do
    print("Zu wenig Sprit (" .. turtle.getFuelLevel() .. ", brauche "
      .. spritFuerRunde() .. "). Bitte Kohle in die Turtle oder Truhe legen.")
    local t = os.startTimer(30)
    repeat
      local e, id = os.pullEvent()
    until e == "turtle_inventory" or (e == "timer" and id == t)
    tankenZuhause()
  end
end

-- ================= Pflanzen =================
local function findeSlot(name)
  for s = 1, 16 do
    local d = turtle.getItemDetail(s)
    if d and d.name == name then return s end
  end
end

local function standardSaat()
  local d = turtle.getItemDetail(1, true)
  if istSaatItem(d) then return d.name end
end

-- Pflanzt in den Block unter der Turtle. Pfluegt notfalls vorher um.
local function pflanze(saatName)
  local slot = saatName and findeSlot(saatName)
  if not slot then
    local std = standardSaat()
    slot = std and findeSlot(std)
  end
  if not slot then return false end
  turtle.select(slot)
  local ok = turtle.placeDown()
  if not ok and UMPFLUEGEN then
    -- vielleicht Erde statt Acker: runter, umpfluegen, wieder hoch
    if turtle.down() then
      pos.y = pos.y - 1; speichern()
      local okU, unten = turtle.inspectDown()
      if okU and PFLUEGBAR[unten.name] then turtle.digDown() end   -- Hacke pfluegt
      turtle.select(slot)
      bewege("hoch")
      ok = turtle.placeDown()
    end
  end
  turtle.select(1)
  return ok
end

local function duenge()
  local slot
  for s = 1, 16 do
    if istDuenger(turtle.getItemDetail(s)) then slot = s; break end
  end
  if not slot then return end
  turtle.select(slot)
  turtle.placeDown()
  turtle.select(1)
end

-- Ein Feld bearbeiten. Gibt true zurueck, wenn geerntet wurde.
local function bearbeiteFeld()
  local ok, data = turtle.inspectDown()
  if ok and FRUECHTE[data.name] then
    turtle.digDown()
    return true
  end
  if ok and istPflanze(data) then
    if istReif(data) then
      local saat = saatFuer(data.name)
      turtle.select(1)
      turtle.digDown()                           -- ernten (Drops ins Inventar)
      pflanze(saat)
      return true
    elseif DUENGEN then
      duenge()
    end
    return false
  end
  if not ok and LEER_BEPFLANZEN then pflanze(nil) end
  return false
end

-- ================= Eine Runde =================
local function runde()
  local ernte = 0
  zustand = "feld"; speichern()
  for i = 0, home.laenge - 1 do
    for k = 0, home.breite - 1 do
      local j = (i % 2 == 0) and k or (home.breite - 1 - k)   -- Schlangenlinie
      local x, z = zelle(i, j)
      if geheZu(x, z) and pos.y == home.y then
        if bearbeiteFeld() then ernte = ernte + 1 end
      end
      if not freierSlot() then
        print("Inventar voll - kurz abladen ...")
        heimFahren()
        abladen()
        geheZu(x, z)
      end
    end
  end
  heimFahren()
  zustand = "home"; speichern()
  abladen()
  return ernte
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

local function einrichten()
  tanken()
  gpsDa = modemSeite() ~= nil
  ladeHome()
  local hatStatus = ladeStatus()

  local laenge, breite = tonumber(args[1]), tonumber(args[2])
  if laenge and breite then
    -- war sie noch unterwegs? erst mit altem Zuhause heimfahren
    if home and hatStatus and zustand ~= "home" then
      print("Hole die Turtle erst zurueck ...")
      heimFahren()
    end
    local ort = gpsDa and gpsOrt() or nil
    local f = 0
    if ort then
      pos.x, pos.y, pos.z = ort.x, ort.y, ort.z
      if bestimmeRichtung() then f = pos.f else
        print("Konnte die Richtung nicht messen (keine Seite frei).")
        f = frageRichtung()
      end
    else
      pos.x, pos.y, pos.z = 0, 0, 0
    end
    pos.f = f
    local pause = tonumber(args[3]) or STANDARD_PAUSE
    home = { gps = (ort ~= nil), x = pos.x, y = pos.y, z = pos.z, f = f,
             laenge = math.floor(laenge), breite = math.floor(breite),
             pause = math.max(0, math.floor(pause)) }
    speichereHome()
    zustand = "home"; speichern()
    print("Feld " .. home.laenge .. " x " .. home.breite .. ", Pause " .. home.pause
      .. " min" .. (home.gps and (", Blick " .. RICHTUNGSNAME[f]) or ""))
    return true
  end

  if not home then
    print("Aufruf: feld <laenge> <breite> [minuten]")
    return false
  end
  if not home.gps then gpsDa = false end
  if not hatStatus then pos.x, pos.y, pos.z, pos.f = home.x, home.y, home.z, home.f end
  -- Neustart: per GPS pruefen, wo sie ist, und heimfahren
  local ist = gpsOrt()
  if ist then
    pos.x, pos.y, pos.z = ist.x, ist.y, ist.z
    if not bestimmeRichtung() then print("Richtung per GPS nicht messbar - nutze gespeicherte.") end
  end
  if not gleich(pos, home) then
    print("Nicht zuhause - fahre zurueck ...")
    heimFahren()
  end
  zustand = "home"; speichern()
  schaue(home.f)
  return true
end

-- ================= Hauptprogramm =================
if not einrichten() then return end
print("Farming Turtle laeuft. Strg+T zum Beenden.")
local nr = 0
while true do
  sicherSprit()
  nr = nr + 1
  local ernte = runde()
  print("Runde " .. nr .. ": " .. ernte .. " Pflanzen geerntet. Naechste Runde in "
    .. home.pause .. " min.")
  tankenZuhause()
  sleep(home.pause * 60)
end
