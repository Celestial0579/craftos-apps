-- holzfaeller.lua - Felling Turtle (Version 4)
-- CC: Tweaked + Advanced Peripherals, Minecraft 1.21.1 (FTB Evolution)
--
-- Was sie kann:
--   * Ortet den Baum mit dem Geo Scanner (Advanced Peripherals) und faehrt
--     gezielt jeden Holzblock an - kein Abtasten mehr.
--     Ohne Geo Scanner tastet sie nur zusammenhaengendes Holz ab.
--   * Nutzt GPS (gps.locate), um Position und Blickrichtung zu bestimmen -
--     nach Neustarts, Chunk-Entladen und regelmaessig zur Kontrolle.
--   * Faellt auch Riesenbaeume (dicke Staemme, 50+ Bloecke hoch).
--   * Faehrt bei vollem Inventar oder wenig Sprit zwischendurch heim.
--   * Holt sich Brennstoff aus der Truhe, wenn das Inventar leer ist.
--
-- Ausruestung: Axt auf einer Seite, auf der anderen wahlweise Funkmodem
-- oder Geo Scanner. Das jeweils andere Teil kommt ins Inventar - die Turtle
-- wechselt selbst um, wenn sie es braucht.
--
-- Aufrufe:
--   holzfaeller farm   - Farm hier einrichten und starten
--   holzfaeller wild [radius] - alle Baeume im Umkreis faellen, dann beenden
--                               (z. B. "holzfaeller wild 20"; ohne Angabe SUCH_RADIUS)
--   holzfaeller        - eingerichtete Farm weiterlaufen lassen (fuer startup)
--
-- Farm-Aufbau (Seitenansicht und von oben):
--                [Setzling-Truhe, optional]
--   [Holz-Truhe] [Turtle ->] [Setzling]
--                [Brennstoff-Truhe, optional]

local args = { ... }

-- ================= Einstellungen =================
local SETZLING_SLOT  = 1
local DUENGER_SLOT   = 2
local MIN_SPRIT      = 400  -- darunter wird nachgetankt
local TANK_ZIEL      = 1000 -- so voll tankt sie aus der Truhe
local RESERVE        = 150  -- so viel Sprit muss vor dem Faellen da sein
local MAX_HOEHE      = 80   -- so hoch ueber dem Stammfuss sucht sie hoechstens
local MAX_TIEFE      = 2    -- so tief darunter (Wurzelholz)
local RADIUS         = 12   -- so weit vom Stamm entfernt sucht sie hoechstens
local SCAN_RADIUS    = 20    -- Geo-Scanner-Radius (bis 8 kostenlos)
local SUCH_RADIUS    = 20    -- Wildmodus: so weit sucht sie nach einem Baum
                            -- (mehr als 8 kostet Energie, maximal meist 16)
local SCANNER_MAX    = 16   -- groesster Radius, den der Geo Scanner kann
local NEU_SCANNEN_AB = 5    -- nach so vielen Bloecken Abstand neu scannen
local VERBINDUNG     = 2    -- Holz gehoert zum Baum, wenn es hoechstens so
                            -- viele Bloecke vom restlichen Baum entfernt ist
                            -- (2 = auch schwebende Aeste)
local WARTEZEIT      = 10   -- Sekunden zwischen den Pruefungen (Farm)
local GPS_TIMEOUT    = 2    -- Sekunden Wartezeit auf GPS-Antwort
local GPS_PRUEF_ALLE = 25   -- alle so viele Schritte die Position pruefen

-- Suchradius beim Start angeben: holzfaeller wild <radius>
if args[1] == "wild" and args[2] then
  local r = tonumber(args[2])
  if r and r >= 1 and r <= 64 then
    SUCH_RADIUS = math.floor(r)
    print("Suchradius: " .. SUCH_RADIUS)
  else
    print("Radius '" .. args[2] .. "' ungueltig (1-64) - nehme " .. SUCH_RADIUS .. ".")
  end
end

local HOME_DATEI   = "holz_home"
local STATUS_DATEI = "holz_status"
local PFAD_DATEI   = "holz_pfad"
local STAMM_DATEI  = "holz_stamm"

-- Richtungen wie in Minecraft (F3): 0 = Ost (+X), 1 = Sued (+Z),
-- 2 = West (-X), 3 = Nord (-Z)
local DX = { [0] = 1, 0, -1, 0 }
local DZ = { [0] = 0, 1, 0, -1 }
local RICHTUNGSNAME = { [0] = "Ost", "Sued", "West", "Nord" }
local RICHTUNGEN = { "hoch", 0, 1, 2, 3, "runter" }

-- ================= Zustand =================
local home = nil                       -- {modus, gps, x, y, z, f}
local pos = { x = 0, y = 0, z = 0, f = 0 }
local zustand = "home"
local pfad = {}                        -- Schritte seit Zuhause (Abtast-Modus)
local gpsDa = false
local truheDa = false
local schritte = 0
local holz, gefaellt = {}, {}          -- bekannte und schon gefaellte Holzbloecke
local stamm = nil                      -- Wildmodus: Stammfuss des gefundenen Baums
local spritEnde = false                -- Wildmodus: nur noch Sprit fuer den Rueckweg

-- ================= Dateien =================
local function schreibeDatei(name, text)
  local f = fs.open(name, "w")
  f.write(text)
  f.close()
end

local function leseDatei(name)
  if not fs.exists(name) then return nil end
  local f = fs.open(name, "r")
  local s = f.readAll()
  f.close()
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
  schreibeDatei(HOME_DATEI, home.modus .. " " .. (home.gps and "1" or "0") .. " "
    .. home.x .. " " .. home.y .. " " .. home.z .. " " .. home.f)
end

local function ladeHome()
  local s = leseDatei(HOME_DATEI)
  if not s then return end
  local m, g, x, y, z, f = s:match("^(%a+) ([01]) (%-?%d+) (%-?%d+) (%-?%d+) (%d+)")
  if m then
    home = { modus = m, gps = (g == "1"), x = tonumber(x), y = tonumber(y),
             z = tonumber(z), f = tonumber(f) }
  end
end

-- Pfad-Protokoll: "+<richtung>" fuer einen Schritt hin, "-" fuer einen zurueck
local function kodiere(r)
  if r == "hoch" then return "u" elseif r == "runter" then return "d" end
  return tostring(r)
end

local function dekodiere(c)
  if c == "u" then return "hoch" elseif c == "d" then return "runter" end
  return tonumber(c)
end

local function pfadLog(text)
  local f = fs.open(PFAD_DATEI, "a")
  f.writeLine(text)
  f.close()
end

local function pfadLeeren()
  pfad = {}
  if fs.exists(PFAD_DATEI) then fs.delete(PFAD_DATEI) end
end

local function pfadLaden()
  pfad = {}
  if not fs.exists(PFAD_DATEI) then return end
  local f = fs.open(PFAD_DATEI, "r")
  while true do
    local l = f.readLine()
    if not l then break end
    if l == "-" then
      table.remove(pfad)
    elseif l:sub(1, 1) == "+" then
      pfad[#pfad + 1] = dekodiere(l:sub(2))
    end
  end
  f.close()
end

-- ================= Erkennung =================
-- Tags kommen von turtle.inspect als Map, vom Geo Scanner als Liste.
local function hatTag(data, tag)
  if data == nil or data.tags == nil then return false end
  if data.tags[tag] == true then return true end
  for _, t in pairs(data.tags) do
    if t == tag then return true end
  end
  return false
end

local function istStamm(ok, data) return ok and hatTag(data, "minecraft:logs") end
local function istLaub(ok, data) return ok and hatTag(data, "minecraft:leaves") end
-- Gras, Farn, Ranken, Schneeschicht usw. - darf zum Durchfahren weg
local function istWeich(ok, data)
  return ok and (hatTag(data, "minecraft:replaceable") or hatTag(data, "minecraft:flowers")
    or data.name == "minecraft:snow")
end
local function istSetzling(ok, data) return ok and hatTag(data, "minecraft:saplings") end
local function istDuenger(d) return d ~= nil and d.name == "minecraft:bone_meal" end

local function istKohle(d)
  return d ~= nil and (hatTag(d, "minecraft:coals")
    or d.name == "minecraft:coal" or d.name == "minecraft:charcoal"
    or d.name == "minecraft:coal_block")
end

local function istModemItem(d) return d ~= nil and d.name:find("wireless_modem") ~= nil end
local function istScannerItem(d) return d ~= nil and d.name:find("geo_scanner") ~= nil end

-- Alles darf verbrannt werden, ausser Setzlingen, Knochenmehl und Ausruestung.
-- Ob es wirklich brennt, prueft danach turtle.refuel(0).
local function istBrennbar(d)
  return d ~= nil and not hatTag(d, "minecraft:saplings") and not istDuenger(d)
    and not istModemItem(d) and not istScannerItem(d)
end

local function gleich(a, b) return a.x == b.x and a.y == b.y and a.z == b.z end

local function schluessel(x, y, z) return x .. "," .. y .. "," .. z end

local function zelle(k)
  local x, y, z = k:match("^(%-?%d+),(%-?%d+),(%-?%d+)$")
  return tonumber(x), tonumber(y), tonumber(z)
end

-- ================= Ausruestung wechseln =================
local tauschSeite = nil   -- die Seite ohne Axt

local function modemSeite()
  for _, s in ipairs({ "left", "right" }) do
    if peripheral.hasType(s, "modem") and peripheral.call(s, "isWireless") then
      return s
    end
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

-- Legt das gewuenschte Teil an (Modem oder Scanner) und gibt die Seite zurueck.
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
      if zurueck and zurueck.name:find("_axe") then
        anlegen()                                -- Axt erwischt: zuruecktauschen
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
-- ohneTausch = true: nur fragen, wenn das Modem gerade angelegt ist
local function gpsOrt(ohneTausch)
  if not gpsDa then return nil end
  if ohneTausch then
    if not modemSeite() then return nil end
  elseif not ruesteAus(istModemItem, modemSeite) then
    return nil
  end
  local x, y, z = gps.locate(GPS_TIMEOUT)
  if not x then return nil end
  return { x = math.floor(x + 0.5), y = math.floor(y + 0.5), z = math.floor(z + 0.5) }
end

-- Bestimmt die Blickrichtung: einen Schritt fahren, GPS vergleichen,
-- zurueckfahren. nurFrei = true: nur in Luft fahren (zuhause, damit der
-- Setzling stehen bleibt). Sonst darf sie Holz/Laub dafuer wegmachen.
local function bestimmeRichtung(nurFrei)
  local a = gpsOrt()
  if not a then return false end
  for _ = 1, 4 do
    local ok, data = turtle.inspect()
    local frei = not ok or (not nurFrei and (istStamm(ok, data) or istLaub(ok, data)))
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
local function tanken(ziel)
  ziel = ziel or MIN_SPRIT
  local lvl = turtle.getFuelLevel()
  if lvl == "unlimited" or lvl >= ziel then return end
  for durchgang = 1, 2 do            -- 1. Kohle & Co., 2. Holz
    for s = 1, 16 do
      if turtle.getFuelLevel() >= ziel then break end
      local d = turtle.getItemDetail(s, true)
      if istBrennbar(d) then
        local istHolz = hatTag(d, "minecraft:logs")
        if (durchgang == 1) ~= istHolz then
          turtle.select(s)
          -- refuel(0) prueft nur, ob das Item als Sprit taugt
          if turtle.refuel(0) then
            while turtle.getFuelLevel() < ziel and turtle.getItemCount(s) > 0 do
              if not turtle.refuel(1) then break end
            end
          end
        end
      end
    end
  end
  turtle.select(SETZLING_SLOT)
end

local function freierSlot()
  for s = 1, 16 do
    if turtle.getItemCount(s) == 0 then return s end
  end
end

local function genugSprit()
  local lvl = turtle.getFuelLevel()
  return lvl == "unlimited" or lvl >= MIN_SPRIT
end

-- Kohle, Holzkohle, Kohleblock, Lava & Co. (keine Erze)
local function istStarkerBrennstoffName(name)
  return (name:find("coal") and not name:find("ore"))
    or name == "minecraft:lava_bucket" or name == "minecraft:blaze_rod"
end

local function istHolzName(name)
  return name:find("_log") or name:find("_wood") or name:find("_stem")
end

-- Nimmt Stapel aus einer Truhe, verbrennt passenden Brennstoff, legt den
-- Rest zurueck. nurStark = true: nur Kohle & Co., kein Holz.
local function holeAus(saugen, ablegen, nurStark)
  local zurueckLegen = {}
  for _ = 1, 8 do
    if turtle.getFuelLevel() >= TANK_ZIEL then break end
    local s = freierSlot()
    if not s then break end
    turtle.select(s)
    if not saugen() then break end
    local d = turtle.getItemDetail(s, true)
    local passt = istBrennbar(d) and (not nurStark or istStarkerBrennstoffName(d.name))
    if passt and turtle.refuel(0) then
      while turtle.getFuelLevel() < TANK_ZIEL and turtle.getItemCount(s) > 0 do
        if not turtle.refuel(1) then break end
      end
    end
    if turtle.getItemCount(s) > 0 then zurueckLegen[#zurueckLegen + 1] = s end
  end
  for _, s in ipairs(zurueckLegen) do
    turtle.select(s)
    ablegen()
  end
  turtle.select(SETZLING_SLOT)
end

-- Schaut per Peripherie-API in die Truhe: in welchen Slots liegt Brennstoff?
local function brennstoffSlots(seite, nurStark)
  local ok, inhalt = pcall(peripheral.call, seite, "list")
  if not ok or type(inhalt) ~= "table" then return nil end
  local slots = {}
  for slot, item in pairs(inhalt) do
    if istStarkerBrennstoffName(item.name) or (not nurStark and istHolzName(item.name)) then
      slots[#slots + 1] = slot
    end
  end
  table.sort(slots)
  return slots, inhalt
end

-- turtle.suck nimmt immer den ersten belegten Slot. Darum den Brennstoff
-- innerhalb der Truhe nach vorn in Slot 1 schieben (klappt bei den meisten Truhen).
local function nachVorne(seite, slot, inhalt)
  if slot == 1 then return true end
  if inhalt[1] then
    local okG, groesse = pcall(peripheral.call, seite, "size")
    if not okG then return false end
    local frei
    for i = 2, groesse do
      if not inhalt[i] then frei = i; break end
    end
    if not frei then return false end
    if not pcall(peripheral.call, seite, "pushItems", seite, 1, 64, frei) then return false end
  end
  local ok, n = pcall(peripheral.call, seite, "pushItems", seite, slot, 64, 1)
  return ok and type(n) == "number" and n > 0
end

local SAUGEN = {
  front  = { turtle.suck, turtle.drop },
  top    = { turtle.suckUp, turtle.dropUp },
  bottom = { turtle.suckDown, turtle.dropDown },
}

local function holeAusSeite(seite, nurStark, name)
  local slots, inhalt = brennstoffSlots(seite, nurStark)
  if not slots or #slots == 0 then return end
  print("Hole " .. (nurStark and "Kohle" or "Holz") .. " aus der Truhe " .. name .. " ...")
  for _ = 1, 6 do
    if turtle.getFuelLevel() >= TANK_ZIEL then break end
    slots, inhalt = brennstoffSlots(seite, nurStark)
    if not slots or #slots == 0 then break end
    nachVorne(seite, slots[1], inhalt)
    holeAus(SAUGEN[seite][1], SAUGEN[seite][2], nurStark)
  end
end

-- Nur zuhause: erst Inventar, dann alle Truhen ringsum (oben, unten, alle
-- vier Seiten). Zuerst ueberall Kohle, erst danach Holz.
local function tankenZuhause()
  tanken()
  if genugSprit() then return end
  local NAMEN = { [0] = "im Osten", "im Sueden", "im Westen", "im Norden" }
  for durchgang = 1, 2 do
    local nurStark = (durchgang == 1)
    for _, seite in ipairs({ "bottom", "top" }) do
      if not genugSprit() and peripheral.hasType(seite, "inventory") then
        holeAusSeite(seite, nurStark, seite == "top" and "oben" or "unten")
      end
    end
    for i = 0, 3 do
      if genugSprit() then break end
      local f = (home.f + 2 + i) % 4                 -- hinten zuerst
      schaue(f)
      if peripheral.hasType("front", "inventory") then
        holeAusSeite("front", nurStark, home.gps and NAMEN[f] or "daneben")
      end
    end
    schaue(home.f)
    if genugSprit() then return end
  end
  tanken()
end

local function sicherSprit()
  tankenZuhause()
  local lvl = turtle.getFuelLevel()
  while lvl ~= "unlimited" and lvl < RESERVE do
    print("Zu wenig Sprit (" .. lvl .. "). Bitte Kohle in die Turtle oder Truhe legen.")
    local t = os.startTimer(30)
    repeat
      local e, id = os.pullEvent()
    until e == "turtle_inventory" or (e == "timer" and id == t)
    tankenZuhause()
    lvl = turtle.getFuelLevel()
  end
end

-- ================= Bewegung =================
function schaue(f)   -- global, weil tankenZuhause sie schon vorher braucht
  local diff = (f - pos.f) % 4
  if diff == 1 then
    turtle.turnRight(); pos.f = (pos.f + 1) % 4; speichern()
  elseif diff == 2 then
    turtle.turnRight(); turtle.turnRight(); pos.f = (pos.f + 2) % 4; speichern()
  elseif diff == 3 then
    turtle.turnLeft(); pos.f = (pos.f + 3) % 4; speichern()
  end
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

local function gpsKontrolle()
  schritte = schritte + 1
  if not gpsDa or schritte % GPS_PRUEF_ALLE ~= 0 then return end
  local a = gpsOrt(true)
  if a and not gleich(a, pos) then
    print("GPS-Korrektur: " .. pos.x .. "," .. pos.y .. "," .. pos.z
      .. " -> " .. a.x .. "," .. a.y .. "," .. a.z)
    pos.x, pos.y, pos.z = a.x, a.y, a.z
    speichern()
  end
end

-- Ein Block in Richtung r. Graebt nur Holz und Laub weg.
-- versuche = nil: so lange probieren, bis es klappt.
-- log = true: Schritt im Pfad merken (Abtast-Modus).
local function bewege(r, versuche, log)
  if log then pfadLog("+" .. kodiere(r)) end
  local n = 0
  while true do
    if schritt(r) then
      local dx, dy, dz = delta(r)
      pos.x, pos.y, pos.z = pos.x + dx, pos.y + dy, pos.z + dz
      speichern()
      if log then pfad[#pfad + 1] = r end
      local k = schluessel(pos.x, pos.y, pos.z)
      if holz[k] then holz[k] = nil; gefaellt[k] = true end
      gpsKontrolle()
      return true
    end
    n = n + 1
    if versuche and n >= versuche then
      if log then pfadLog("-") end
      return false
    end
    local ok, data = inspiziere(r)
    if istStamm(ok, data) or istLaub(ok, data) or istWeich(ok, data) then
      grabe(r)
    elseif not ok then
      angreifen(r)                 -- vermutlich ein Mob im Weg
    elseif versuche then
      if log then pfadLog("-") end
      return false
    else
      print("Fester Block im Weg (" .. data.name .. ") - bitte entfernen.")
      sleep(5)
    end
    sleep(0.3)
  end
end

-- Geht den Schritt r wieder zurueck. log = true: aus dem Pfad streichen.
local function zurueck(r, log)
  local fertig = false
  if r ~= "hoch" and r ~= "runter" and pos.f == r and turtle.back() then
    pos.x, pos.z = pos.x - DX[r], pos.z - DZ[r]   -- rueckwaerts spart das Umdrehen
    speichern()
    gpsKontrolle()
    fertig = true
  end
  if not fertig then
    if r == "hoch" then bewege("runter")
    elseif r == "runter" then bewege("hoch")
    else bewege((r + 2) % 4) end
  end
  if log then
    table.remove(pfad)
    pfadLog("-")
  end
end

local function pfadZurueck()
  while #pfad > 0 do zurueck(pfad[#pfad], true) end
end

-- Stammfuss: in der Farm direkt vor der Turtle, im Wildmodus der gefundene Baum
local function basis()
  if stamm then return stamm.x, stamm.y, stamm.z end
  return home.x + DX[home.f], home.y, home.z + DZ[home.f]
end

local function speichereStamm()
  schreibeDatei(STAMM_DATEI, stamm.x .. " " .. stamm.y .. " " .. stamm.z)
end

local function ladeStamm()
  local s = leseDatei(STAMM_DATEI)
  if not s then return end
  local x, y, z = s:match("^(%-?%d+) (%-?%d+) (%-?%d+)")
  if x then stamm = { x = tonumber(x), y = tonumber(y), z = tonumber(z) } end
end

-- Faehrt zu einer Zielzelle (und graebt sie dabei ab).
-- Reihenfolge: hoch, waagerecht, runter. Ist ein Weg versperrt (kein
-- Baumblock), nimmt sie den naechsten; geht nichts, weicht sie nach oben aus.
local function geheZu(tx, ty, tz, maxUmwege)
  maxUmwege = maxUmwege or 8
  local umwege = 0
  while not (pos.x == tx and pos.y == ty and pos.z == tz) do
    local wege = {}
    if ty > pos.y then wege[#wege + 1] = "hoch" end
    if pos.x ~= tx then wege[#wege + 1] = (tx > pos.x) and 0 or 2 end
    if pos.z ~= tz then wege[#wege + 1] = (tz > pos.z) and 1 or 3 end
    if ty < pos.y then wege[#wege + 1] = "runter" end
    local geschafft = false
    for _, r in ipairs(wege) do
      if bewege(r, 5) then geschafft = true; break end
    end
    if not geschafft then
      umwege = umwege + 1
      if umwege > maxUmwege or not bewege("hoch", 5) then return false end
    end
  end
  return true
end

-- Direkt zum Startpunkt (Wildmodus), Hindernisse oben umfahren
local function heimDirekt()
  while not geheZu(home.x, home.y, home.z, 40) do
    print("Heimweg versperrt - bitte Weg freimachen.")
    sleep(5)
  end
  schaue(home.f)
end

-- Heimweg ueber Koordinaten: hoch ueber die Truhen, zur Stammsaeule,
-- runter zum Stammfuss, einen Schritt zurueck nach Hause.
local function koordinatenHeim()
  if gleich(pos, home) then schaue(home.f); return end
  if stamm or home.modus == "wild" then
    heimDirekt()
    return
  end
  local bx, by, bz = basis()
  if not (pos.x == bx and pos.z == bz) then
    while pos.y < by + 2 do bewege("hoch") end
  end
  while pos.x ~= bx do bewege(pos.x < bx and 0 or 2) end
  while pos.z ~= bz do bewege(pos.z < bz and 1 or 3) end
  while pos.y > by do bewege("runter") end
  while pos.y < by do bewege("hoch") end
  bewege((home.f + 2) % 4)
  schaue(home.f)
end

-- ================= Inventar =================
local function setzlingeSammeln()
  for s = 1, 16 do
    if s ~= SETZLING_SLOT then
      local d = turtle.getItemDetail(s, true)
      if d and hatTag(d, "minecraft:saplings") then
        turtle.select(s)
        turtle.transferTo(SETZLING_SLOT)
      end
    end
  end
  turtle.select(SETZLING_SLOT)
end

local function inventarVoll()
  return freierSlot() == nil
end

-- Nur zuhause: alles in die Holz-Truhe, ausser Setzlingen, Knochenmehl,
-- Kohle und Ausruestung (Modem/Scanner).
local function abladen()
  tanken()
  if truheDa then
    schaue((home.f + 2) % 4)
    for s = 1, 16 do
      local d = turtle.getItemDetail(s, true)
      local behalten = (s == SETZLING_SLOT and d and hatTag(d, "minecraft:saplings"))
        or (s == DUENGER_SLOT and istDuenger(d))
        or istKohle(d) or istModemItem(d) or istScannerItem(d)
      if d and not behalten then
        turtle.select(s)
        if not turtle.drop() then
          print("Holz-Truhe ist voll! Slot " .. s .. " bleibt in der Turtle.")
        end
      end
    end
    schaue(home.f)
  end
  setzlingeSammeln()
  tankenZuhause()
end

local function setzlingeNachfuellen()
  if not peripheral.hasType("top", "inventory") then return end
  local fehlt = 64 - turtle.getItemCount(SETZLING_SLOT)
  if fehlt > 0 then
    turtle.select(SETZLING_SLOT)
    turtle.suckUp(fehlt)
  end
end

local function pflanzen()
  setzlingeSammeln()
  setzlingeNachfuellen()
  local d = turtle.getItemDetail(SETZLING_SLOT, true)
  if not (d and hatTag(d, "minecraft:saplings")) then
    print("Keine Setzlinge in Slot 1! Warte ...")
    return false
  end
  turtle.select(SETZLING_SLOT)
  return turtle.place()
end

local function duengen()
  local d = turtle.getItemDetail(DUENGER_SLOT)
  if istDuenger(d) then
    turtle.select(DUENGER_SLOT)
    turtle.place()
    turtle.select(SETZLING_SLOT)
    return true
  end
  return false
end

-- ================= Bereich =================
local function imBereich(x, y, z)
  local bx, by, bz = basis()
  -- Beim Abtasten im Wildmodus kann der Fundort hoeher liegen als der Stammfuss
  local tiefe = (stamm and home.modus == "wild") and 30 or MAX_TIEFE
  return y >= by - tiefe and y <= by + MAX_HOEHE
    and math.abs(x - bx) <= RADIUS and math.abs(z - bz) <= RADIUS
end

local function abstandHome()
  return math.abs(pos.x - home.x) + math.abs(pos.y - home.y) + math.abs(pos.z - home.z) + 10
end

local function heimWeg()
  local bx, by, bz = basis()
  return math.abs(pos.x - bx) + math.abs(pos.z - bz) + math.abs(pos.y - by) + 10
end

local function spritReichtFuer(weg)
  local lvl = turtle.getFuelLevel()
  if lvl == "unlimited" then return true end
  if lvl < weg + 30 then tanken(); lvl = turtle.getFuelLevel() end
  return lvl >= weg + 30
end

-- ================= Faellen mit Geo Scanner =================
local function scanne(radius)
  local seite = ruesteAus(istScannerItem, scannerSeite)
  if not seite then return nil end
  for _ = 1, 10 do
    local daten = peripheral.call(seite, "scan", math.min(radius or SCAN_RADIUS, SCANNER_MAX))
    if daten then return daten end
    sleep(1)                                     -- Scanner hat Abklingzeit
  end
  return nil
end

-- Traegt gefundenes Holz ein. Gibt -1 zurueck, wenn die Koordinaten nicht
-- passen (Scanner liefert Weltkoordinaten, aber Turtle hat kein GPS).
local function istAbsolut(daten, radius)
  for _, b in ipairs(daten) do
    if math.abs(b.x) > radius + 1 or math.abs(b.y) > radius + 1
      or math.abs(b.z) > radius + 1 then
      return true
    end
  end
  return false
end

local function scanAuswerten(daten)
  local absolut = istAbsolut(daten, math.max(SCAN_RADIUS, SUCH_RADIUS))
  if absolut and not home.gps then return -1 end
  local neu = 0
  for _, b in ipairs(daten) do
    if hatTag(b, "minecraft:logs") then
      local x, y, z = b.x, b.y, b.z
      if not absolut then x, y, z = pos.x + x, pos.y + y, pos.z + z end
      local k = schluessel(x, y, z)
      if imBereich(x, y, z) and not holz[k] and not gefaellt[k] then
        holz[k] = true
        neu = neu + 1
      end
    end
  end
  return neu
end

-- Wildmodus: naechsten Baum im SUCH_RADIUS finden und seinen Stammfuss merken.
-- ignoriert: Liste von Stellen {x, z}, an denen nichts zu holen war
local function sucheBaum(ignoriert)
  ignoriert = ignoriert or {}
  print("Suche Baum im Umkreis von " .. math.min(SUCH_RADIUS, SCANNER_MAX) .. " Bloecken ...")
  local daten = scanne(SUCH_RADIUS)
  if not daten then
    print("Ohne Geo Scanner kann ich nicht suchen.")
    return false
  end
  local absolut = istAbsolut(daten, SUCH_RADIUS)
  if absolut and not home.gps then
    print("Scanner liefert Weltkoordinaten - dafuer wird GPS gebraucht.")
    return false
  end
  local logs, bester, abstand = {}, nil, math.huge
  for _, b in ipairs(daten) do
    if hatTag(b, "minecraft:logs") then
      local x, y, z = b.x, b.y, b.z
      if not absolut then x, y, z = pos.x + x, pos.y + y, pos.z + z end
      logs[schluessel(x, y, z)] = true
      local auslassen = false
      for _, s in ipairs(ignoriert) do
        if math.abs(x - s.x) <= 2 and math.abs(z - s.z) <= 2 then auslassen = true end
      end
      -- waagerecht zaehlt mehr: lieber der Stamm nebenan als ein Ast oben
      local d = math.abs(x - pos.x) + math.abs(z - pos.z) + math.abs(y - pos.y) * 0.5
      if not auslassen and d < abstand then bester, abstand = { x = x, y = y, z = z }, d end
    end
  end
  if not bester then return false end
  -- in der Saeule nach unten bis zum untersten Holzblock
  while logs[schluessel(bester.x, bester.y - 1, bester.z)] do
    bester.y = bester.y - 1
  end
  stamm = bester
  speichereStamm()
  print("Baum gefunden bei " .. stamm.x .. "," .. stamm.y .. "," .. stamm.z)
  return true
end

-- Welche bekannten Holzbloecke gehoeren zu diesem Baum? Ausgehend vom
-- Stammfuss alles, was ueber hoechstens VERBINDUNG Bloecke zusammenhaengt.
local function baumTeile()
  local bx, _, bz = basis()
  local liste, gesehen = {}, {}
  local function dazu(k)
    if not gesehen[k] then gesehen[k] = true; liste[#liste + 1] = k end
  end
  for k in pairs(holz) do
    local x, _, z = zelle(k)
    if math.abs(x - bx) <= 2 and math.abs(z - bz) <= 2 then dazu(k) end
  end
  for k in pairs(gefaellt) do dazu(k) end
  local i = 1
  while i <= #liste do
    local x, y, z = zelle(liste[i])
    i = i + 1
    for dx = -VERBINDUNG, VERBINDUNG do
      for dy = -VERBINDUNG, VERBINDUNG do
        for dz = -VERBINDUNG, VERBINDUNG do
          local k = schluessel(x + dx, y + dy, z + dz)
          if holz[k] or gefaellt[k] then dazu(k) end
        end
      end
    end
  end
  local ziele = {}
  for _, k in ipairs(liste) do
    if holz[k] then ziele[k] = true end
  end
  return ziele
end

local function naechstesZiel(ziele, gesperrt)
  local bester, abstand = nil, math.huge
  for k in pairs(ziele) do
    if holz[k] and not gesperrt[k] then
      local x, y, z = zelle(k)
      local d = math.abs(x - pos.x) + math.abs(y - pos.y) * 1.1 + math.abs(z - pos.z)
      if d < abstand then bester, abstand = k, d end
    end
  end
  return bester
end

local function zwischendurchHeim(grund)
  print(grund .. " - kurz nach Hause ...")
  koordinatenHeim()
  abladen()
  if home.modus ~= "wild" then sicherSprit() end
end

-- Gibt die Zahl gefaellter Bloecke zurueck, oder nil, wenn das Scannen
-- nicht geht (dann wird abgetastet).
local function faellenScan()
  holz, gefaellt = {}, {}
  local daten = scanne()
  if not daten then return nil end
  zustand = "im_baum"; speichern()
  if scanAuswerten(daten) < 0 then
    print("Scanner liefert Weltkoordinaten - dafuer wird GPS gebraucht.")
    zustand = "home"; speichern()
    return nil
  end
  local ziele = baumTeile()
  local letzterScan = { x = pos.x, y = pos.y, z = pos.z }
  local frisch = true
  local gesperrt = {}
  local anzahl = 0

  while true do
    local weg = math.max(math.abs(pos.x - letzterScan.x),
      math.abs(pos.y - letzterScan.y), math.abs(pos.z - letzterScan.z))
    if weg >= NEU_SCANNEN_AB then
      local d = scanne()
      if d then scanAuswerten(d) end
      letzterScan = { x = pos.x, y = pos.y, z = pos.z }
      ziele = baumTeile()
      frisch = true
    end

    local k = naechstesZiel(ziele, gesperrt)
    if not k then
      if frisch then break end
      local d = scanne()                       -- zur Sicherheit noch einmal schauen
      if d then scanAuswerten(d) end
      letzterScan = { x = pos.x, y = pos.y, z = pos.z }
      ziele = baumTeile()
      frisch = true
    else
      local x, y, z = zelle(k)
      local hinweg = math.abs(x - pos.x) + math.abs(y - pos.y) + math.abs(z - pos.z)
      if inventarVoll() and truheDa then
        zwischendurchHeim("Inventar voll")
      elseif not spritReichtFuer(hinweg * 2 + math.max(heimWeg(), abstandHome())) then
        if home.modus == "wild" then
          print("Sprit reicht nur noch fuer den Rueckweg.")
          spritEnde = true
          break
        end
        zwischendurchHeim("Sprit wird knapp")
      end
      if geheZu(x, y, z) then
        anzahl = anzahl + 1
        frisch = false
      else
        gesperrt[k] = true                     -- nicht erreichbar, auslassen
      end
    end
  end

  koordinatenHeim()
  zustand = "home"; speichern()
  return anzahl
end

-- ================= Faellen ohne Scanner (Abtasten) =================
-- Folgt nur zusammenhaengendem Holz - kein Herumfahren durch Laub.
-- startR: Richtung zum ersten Holzblock. Ohne Angabe: zuhause, Blick nach vorn.
-- bleib = true: danach am Fundort bleiben (Wildmodus sucht dort weiter).
local function faellenTasten(startR, bleib)
  startR = startR or home.f
  local bx, by, bz = basis()
  local besucht = {}
  local abbrechen = false
  besucht[schluessel(home.x, home.y, home.z)] = true
  besucht[schluessel(bx, by, bz)] = true
  pfadLeeren()
  zustand = "im_baum"; speichern()
  if not bewege(startR, 10, true) then
    pfadLeeren()
    zustand = "home"; speichern()
    return 0
  end
  local stapel = { { i = 0 } }
  local anzahl = 1
  while #stapel > 0 do
    local st = stapel[#stapel]
    st.i = st.i + 1
    if abbrechen or st.i > #RICHTUNGEN then
      table.remove(stapel)
      zurueck(pfad[#pfad], true)
    else
      local r = RICHTUNGEN[st.i]
      local dx, dy, dz = delta(r)
      local nx, ny, nz = pos.x + dx, pos.y + dy, pos.z + dz
      local k = schluessel(nx, ny, nz)
      if not besucht[k] and imBereich(nx, ny, nz) then
        besucht[k] = true
        if istStamm(inspiziere(r)) then
          if inventarVoll() and truheDa then
            local kopie = {}
            for i, s in ipairs(pfad) do kopie[i] = s end
            print("Inventar voll - kurz nach Hause ...")
            pfadZurueck()
            if stamm then
              -- Wildmodus: Baum steht nicht neben dem Startpunkt
              local fundort = { x = pos.x, y = pos.y, z = pos.z }
              heimDirekt()
              abladen()
              while not geheZu(fundort.x, fundort.y, fundort.z, 40) do sleep(5) end
            else
              abladen()
            end
            for _, s in ipairs(kopie) do bewege(s, nil, true) end
          end
          if not spritReichtFuer(#pfad + abstandHome()) then
            abbrechen = true
            print("Sprit wird knapp - komme zurueck.")
          elseif bewege(r, 10, true) then
            stapel[#stapel + 1] = { i = 0 }
            anzahl = anzahl + 1
          end
        end
      end
    end
  end
  pfadLeeren()
  if bleib then
    if abbrechen then spritEnde = true end
    return anzahl, abbrechen
  end
  if stamm then heimDirekt() end               -- Wildmodus: zurueck zum Start
  zustand = "home"; speichern()
  schaue(home.f)
  if abbrechen then return nil, true end
  return anzahl
end

-- ================= Wildmodus ohne Scanner: Umkreis abtasten =================
-- Ringe um den Startpunkt, von innen nach aussen
local function spiralZiele(radius)
  local liste = {}
  for d = 1, radius do
    for x = -d, d do liste[#liste + 1] = { x, -d } end
    for z = -d + 1, d do liste[#liste + 1] = { d, z } end
    for x = d - 1, -d, -1 do liste[#liste + 1] = { x, d } end
    for z = d - 1, -d + 1, -1 do liste[#liste + 1] = { -d, z } end
  end
  return liste
end

-- Ein Schritt am Boden entlang. Gibt "holz", richtung zurueck, wenn Holz
-- im Weg ist; true, wenn sie weitergekommen ist; false, wenn nicht.
local function laufSchritt(r)
  local ok, data = inspiziere(r)
  if istStamm(ok, data) then return "holz", r end
  if bewege(r, 5) then
    -- dem Boden nach unten folgen
    while pos.y > home.y - 10 do
      local okU, unten = turtle.inspectDown()
      if istStamm(okU, unten) then return "holz", "runter" end
      if okU and not istWeich(okU, unten) and not istLaub(okU, unten) then break end
      if not bewege("runter", 3) then break end
    end
    return true
  end
  -- versperrt (Huegel, Fels): hoch und nochmal versuchen
  if pos.y < home.y + 10 and bewege("hoch", 3) then return laufSchritt(r) end
  return false
end

local function laufeZu(tx, tz)
  while pos.x ~= tx or pos.z ~= tz do
    local r
    if pos.x ~= tx then r = (tx > pos.x) and 0 or 2 else r = (tz > pos.z) and 1 or 3 end
    local e, richtung = laufSchritt(r)
    if e == "holz" then return "holz", richtung end
    if not e then return false end               -- nicht erreichbar: naechstes Ziel
  end
  return true
end

-- Wildmodus, zuhause: abladen, aus den Truhen tanken. true = genug Sprit
-- fuer eine weitere Runde, dann geht es weiter.
local function wildNachtanken()
  abladen()
  local lvl = turtle.getFuelLevel()
  if lvl == "unlimited" or lvl >= RESERVE + SUCH_RADIUS * 4 then
    spritEnde = false
    print("Nachgetankt (" .. tostring(lvl) .. ") - weiter geht's.")
    return true
  end
  print("Kein Brennstoff mehr da (" .. lvl .. ") - Schluss.")
  return false
end

-- Wildmodus ohne Scanner: den ganzen Umkreis in Ringen ablaufen und jeden
-- Baum faellen, auf den sie stoesst. Gibt die Zahl der Baeume zurueck.
local function wildTasten()
  local ziele = spiralZiele(SUCH_RADIUS)
  local i, baeume = 1, 0
  local gewarnt = false
  print("Taste den Umkreis von " .. SUCH_RADIUS .. " Bloecken ab ("
    .. #ziele .. " Felder) ...")

  if istStamm(turtle.inspect()) then            -- erst der Baum direkt davor
    stamm = nil
    local n, abgebrochen = faellenTasten(home.f)
    if abgebrochen then spritEnde = true end
    if n and n > 0 then baeume = 1 end
    if spritEnde and not wildNachtanken() then return baeume end
  end

  zustand = "suche"; speichern()
  while i <= #ziele do
    if spritEnde or not spritReichtFuer(abstandHome() + 50) then
      print("Sprit reicht nur noch fuer den Rueckweg.")
      heimDirekt()
      if not wildNachtanken() then break end
      zustand = "suche"; speichern()
    end
    if inventarVoll() then
      if truheDa then
        print("Inventar voll - bringe Holz heim ...")
        heimDirekt()
        abladen()
        zustand = "suche"; speichern()
      elseif not gewarnt then
        print("Inventar voll, keine Truhe - weiteres Holz bleibt liegen.")
        gewarnt = true
      end
    end

    local o = ziele[i]
    local e, r = laufeZu(home.x + o[1], home.z + o[2])
    if e == "holz" then
      local dx, dy, dz = delta(r)
      stamm = { x = pos.x + dx, y = pos.y + dy, z = pos.z + dz }
      speichereStamm()
      print("Baum " .. (baeume + 1) .. " bei " .. stamm.x .. "," .. stamm.y .. ","
        .. stamm.z .. " (Feld " .. i .. "/" .. #ziele .. ")")
      local n = faellenTasten(r, true)
      zustand = "suche"; speichern()
      if n and n > 0 then
        baeume = baeume + 1
      else
        i = i + 1                                -- kommt nicht ran: weiter
      end
    else
      i = i + 1
    end
  end
  stamm = nil
  heimDirekt()
  zustand = "home"; speichern()
  return baeume
end

-- Wildmodus mit Scanner: Baum orten, faellen, heim, naechsten orten -
-- bis im Umkreis nichts mehr steht oder der Brennstoff alle ist.
local function wildScan()
  local baeume, ignoriert = 0, {}
  for _ = 1, 500 do
    local gefunden
    if istStamm(turtle.inspect()) then
      stamm = nil                                -- Baum direkt davor
      gefunden = true
    else
      gefunden = sucheBaum(ignoriert)
    end
    if not gefunden then break end
    local n = faellenScan()
    if n == nil then
      print("Scannen klappt nicht - taste stattdessen ab.")
      return baeume + wildTasten()
    end
    if n > 0 then
      baeume = baeume + 1
      print(baeume .. ". Baum fertig (" .. n .. " Bloecke).")
    elseif stamm then
      ignoriert[#ignoriert + 1] = { x = stamm.x, z = stamm.z }
    else
      break                                      -- Baum vor mir nicht zu fassen
    end
    if spritEnde then
      if not wildNachtanken() then break end
    else
      abladen()
      local lvl = turtle.getFuelLevel()
      if lvl ~= "unlimited" and lvl < RESERVE then
        print("Sprit-Reserve erreicht - Schluss.")
        break
      end
    end
  end
  stamm = nil
  return baeume
end

local function faellen(startR)
  local anzahl
  if not startR and (scannerSeite() or findeItem(istScannerItem)) then
    anzahl = faellenScan()
  end
  if anzahl == nil then
    if not startR then print("Kein Geo Scanner - taste den Baum ab.") end
    for _ = 1, 3 do                              -- bei Spritmangel: tanken, weiter
      local n, abgebrochen = faellenTasten(startR)
      anzahl = (anzahl or 0) + (n or 0)
      if not abgebrochen then break end
      abladen()
      sicherSprit()
    end
  end
  print("Baum fertig: " .. (anzahl or 0) .. " Holzbloecke.")
end

-- ================= Neustart nach Unterbrechung =================
local function erwartetePos()
  local x, y, z = home.x, home.y, home.z
  for _, r in ipairs(pfad) do
    local dx, dy, dz = delta(r)
    x, y, z = x + dx, y + dy, z + dz
  end
  return { x = x, y = y, z = z }
end

-- Gibt true zurueck, wenn ein Baum unterbrochen wurde.
local function wiederherstellen()
  pfadLaden()
  local ist = gpsOrt()
  if ist then
    pos.x, pos.y, pos.z = ist.x, ist.y, ist.z
    if bestimmeRichtung(gleich(ist, home)) then
      print("GPS: " .. pos.x .. "," .. pos.y .. "," .. pos.z
        .. ", Blick " .. RICHTUNGSNAME[pos.f])
    else
      print("Blickrichtung per GPS nicht messbar - nutze gespeicherten Wert.")
    end
  elseif gpsDa then
    print("GPS antwortet gerade nicht - nutze gespeicherte Position.")
  end

  local unterbrochen = (zustand == "im_baum")
  if (unterbrochen or zustand == "suche") and home.modus == "wild"
    and not gleich(pos, home) then
    -- Wildmodus: der Pfad beginnt nicht zuhause - direkt heim
    print("Unterbrochene Arbeit gefunden - kehre zum Start zurueck ...")
    pfadLeeren()
    heimDirekt()
  elseif unterbrochen and not gleich(pos, home) then
    print("Unterbrochene Arbeit gefunden - kehre zurueck ...")
    local erw = erwartetePos()
    if not gleich(pos, erw) and #pfad > 0 then
      -- Neustart genau zwischen Merken und Fahren: letzten Schritt streichen
      local dx, dy, dz = delta(pfad[#pfad])
      if pos.x == erw.x - dx and pos.y == erw.y - dy and pos.z == erw.z - dz then
        table.remove(pfad)
        pfadLog("-")
        erw = erwartetePos()
      end
    end
    if #pfad > 0 and gleich(pos, erw) then
      pfadZurueck()
    else
      koordinatenHeim()
    end
  end
  pfadLeeren()
  zustand = "home"; speichern()
  schaue(home.f)
  if not gpsDa and peripheral.hasType("front", "inventory") then
    -- ohne GPS: Truhe vorne heisst, sie schaut falsch herum
    turtle.turnLeft(); turtle.turnLeft()
    pos.f = home.f; speichern()
  end
  return unterbrochen
end

-- ================= Einrichtung =================
local function frageRichtung()
  print("Wohin schaut die Turtle? (F3, 'Facing')")
  print("n = Nord, o = Ost, s = Sued, w = West:")
  local m = { n = 3, o = 0, e = 0, s = 1, w = 2 }
  while true do
    local a = (read() or ""):lower():sub(1, 1)
    if m[a] then return m[a] end
    print("Bitte n, o, s oder w eingeben.")
  end
end

local function neuesHome(modus)
  local ort = gpsOrt()
  local f = 0
  if ort then
    pos.x, pos.y, pos.z = ort.x, ort.y, ort.z
    if bestimmeRichtung(true) then
      f = pos.f
    else
      print("Konnte die Richtung nicht messen (keine Seite frei).")
      f = frageRichtung()
    end
  else
    pos.x, pos.y, pos.z = 0, 0, 0       -- ohne GPS: eigenes Koordinatensystem
  end
  pos.f = f
  home = { modus = modus, gps = (ort ~= nil), x = pos.x, y = pos.y, z = pos.z, f = f }
  speichereHome()
  pfadLeeren()
  stamm = nil
  if fs.exists(STAMM_DATEI) then fs.delete(STAMM_DATEI) end
  zustand = "home"; speichern()
  print("Zuhause: " .. home.x .. "," .. home.y .. "," .. home.z
    .. (home.gps and (", Blick " .. RICHTUNGSNAME[f]) or " (ohne GPS)"))
end

local function einrichten()
  tanken()        -- Sprit aus dem Inventar, damit sie fuer die Richtungsmessung fahren kann
  gpsDa = modemSeite() ~= nil or findeItem(istModemItem) ~= nil
  if not gpsDa then
    print("Kein Funk-/Endermodem - arbeite ohne GPS.")
  elseif not gpsOrt() then
    print("Modem da, aber GPS antwortet nicht.")
  end
  if not (scannerSeite() or findeItem(istScannerItem)) then
    print("Kein Geo Scanner - Baeume werden abgetastet statt geortet.")
  end

  ladeHome()
  local hatStatus = ladeStatus()
  local modus = args[1]

  if modus == "farm" or modus == "wild" then
    if home and hatStatus and zustand == "im_baum" then
      print("Erst die unterbrochene Arbeit zu Ende bringen ...")
    else
      if gpsDa and not gpsOrt() then gpsDa = false end
      neuesHome(modus)
    end
  elseif not home then
    print("Noch nicht eingerichtet. Aufruf:")
    print("  holzfaeller farm  - Farm hier einrichten")
    print("  holzfaeller wild [radius]  - Baeume im Umkreis faellen")
    return false
  end

  if home.modus == "wild" then ladeStamm() end   -- unterbrochener Wildbaum

  -- Ein ohne GPS eingerichtetes Zuhause nutzt eigene Koordinaten: GPS aus
  if not home.gps then gpsDa = false end
  if not hatStatus then
    pos.x, pos.y, pos.z, pos.f = home.x, home.y, home.z, home.f
  end
  return true
end

-- ================= Hauptprogramm =================
if not einrichten() then return end
truheDa = false
local unterbrochen = wiederherstellen()
truheDa = peripheral.hasType("back", "inventory")
if not truheDa then
  print("Hinweis: keine Truhe hinter der Turtle - Holz bleibt im Inventar.")
end
turtle.select(SETZLING_SLOT)

if home.modus == "wild" then
  sicherSprit()
  -- Laeuft, bis im Umkreis kein Baum mehr steht oder der Brennstoff nur noch
  -- fuer den Rueckweg reicht. Nach einer Unterbrechung wird neu gesucht.
  local baeume
  if scannerSeite() or findeItem(istScannerItem) then
    baeume = wildScan()
  else
    baeume = wildTasten()
  end
  abladen()
  print("Gefaellt: " .. baeume .. " Baeume.")
  fs.delete(HOME_DATEI)
  fs.delete(STATUS_DATEI)
  if fs.exists(STAMM_DATEI) then fs.delete(STAMM_DATEI) end
  pfadLeeren()
  print("Wildmodus fertig.")
  return
end

if unterbrochen then
  sicherSprit()
  faellen()
  abladen()
  pflanzen()
end

print("Holzfaeller v4 laeuft. Strg+T zum Beenden.")
while true do
  -- Regelmaessig per GPS pruefen, ob sie wirklich zuhause steht
  if gpsDa then
    local a = gpsOrt()
    if a and not gleich(a, home) then
      print("GPS: nicht zuhause - fahre zurueck.")
      pos.x, pos.y, pos.z = a.x, a.y, a.z
      bestimmeRichtung(false)
      koordinatenHeim()
    end
  end

  sicherSprit()
  local ok, data = turtle.inspect()
  if istStamm(ok, data) then
    print("Baum gewachsen - faelle ...")
    faellen()
    abladen()
    pflanzen()
  elseif not ok then
    if not pflanzen() then sleep(WARTEZEIT) end
  elseif istSetzling(ok, data) then
    if duengen() then sleep(1) else sleep(WARTEZEIT) end
  else
    print("Unbekannter Block vor mir: " .. data.name)
    sleep(WARTEZEIT)
  end
end
