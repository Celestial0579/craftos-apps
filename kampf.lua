-- kampf.lua - gemeinsame Bibliothek fuer die Melee Turtle (Version 1)
-- Wird von tierfarm, monsterabwehr, spielerabwehr und bodyguard benutzt:
--   local K = require("kampf")
--
-- Ausruestung: Schwert auf einer Seite, auf der anderen wahlweise
-- Environment Detector, Player Detector, Chat Box oder Funkmodem
-- (Advanced Peripherals / CC: Tweaked). Was gerade nicht angelegt ist,
-- liegt im Inventar - die Turtle tauscht selbst.

local K = {}

-- ================= Einstellungen =================
K.MIN_SPRIT   = 300
K.TANK_ZIEL   = 1500
K.GPS_TIMEOUT = 2
K.SCAN_MAX    = 8      -- groesste Sensor-Reichweite (bis 8 kostet der Scan nichts)
-- Der Environment Detector liefert Koordinaten relativ zur Turtle.
-- Ist die Turtle immer einen Block daneben, hier 0.5 eintragen.
K.KOORD_VERSATZ = 0

-- Feindliche Monster (englische Namen, Kleinschreibung). Endermen und
-- Zombie-Piglins fehlen absichtlich - die greifen nur an, wenn man sie reizt.
K.MONSTER = {
  "zombie", "husk", "drowned", "zombie villager", "skeleton", "stray", "bogged",
  "wither skeleton", "creeper", "spider", "cave spider", "witch", "slime",
  "magma cube", "phantom", "pillager", "vindicator", "evoker", "ravager", "vex",
  "blaze", "ghast", "hoglin", "zoglin", "piglin brute", "guardian",
  "elder guardian", "shulker", "silverfish", "endermite", "breeze",
}

local DX = { [0] = 1, 0, -1, 0 }
local DZ = { [0] = 0, 1, 0, -1 }
K.DX, K.DZ = DX, DZ
K.RICHTUNGSNAME = { [0] = "Ost", "Sued", "West", "Nord" }

-- ================= Zustand =================
K.name = "kampf"            -- Praefix fuer die Dateien, setzt das Programm
K.home = nil                -- {gps, x, y, z, f}
K.pos = { x = 0, y = 0, z = 0, f = 0 }
K.gpsDa = false
local tauschSeite = nil

-- ================= Dateien =================
function K.schreibeDatei(name, text)
  local f = fs.open(name, "w"); f.write(text); f.close()
end

function K.leseDatei(name)
  if not fs.exists(name) then return nil end
  local f = fs.open(name, "r"); local s = f.readAll(); f.close()
  return s
end

function K.speichern()
  local p = K.pos
  K.schreibeDatei(K.name .. "_status", p.x .. " " .. p.y .. " " .. p.z .. " " .. p.f)
end

function K.ladeStatus()
  local s = K.leseDatei(K.name .. "_status")
  if not s then return false end
  local x, y, z, f = s:match("^(%-?%d+) (%-?%d+) (%-?%d+) (%d+)")
  if not x then return false end
  K.pos.x, K.pos.y, K.pos.z, K.pos.f = tonumber(x), tonumber(y), tonumber(z), tonumber(f)
  return true
end

function K.speichereHome()
  local h = K.home
  K.schreibeDatei(K.name .. "_home", (h.gps and "1" or "0") .. " " .. h.x .. " " .. h.y
    .. " " .. h.z .. " " .. h.f)
end

function K.ladeHome()
  local s = K.leseDatei(K.name .. "_home")
  if not s then return false end
  local g, x, y, z, f = s:match("^([01]) (%-?%d+) (%-?%d+) (%-?%d+) (%d+)")
  if not g then return false end
  K.home = { gps = (g == "1"), x = tonumber(x), y = tonumber(y), z = tonumber(z), f = tonumber(f) }
  return true
end

-- ================= Hilfen =================
function K.hatTag(data, tag)
  if data == nil or data.tags == nil then return false end
  if data.tags[tag] == true then return true end
  for _, t in pairs(data.tags) do
    if t == tag then return true end
  end
  return false
end

function K.gleich(a, b) return a.x == b.x and a.y == b.y and a.z == b.z end

-- Der Environment Detector meldet als "name" die Typ-ID, z. B.
-- "minecraft:cave_spider" oder "minecraft:player". Daraus wird "cave spider".
function K.typName(name)
  if not name then return "" end
  return (name:lower():gsub("^[%w_%-%.]+:", ""):gsub("_", " "))
end

function K.istSpieler(e) return e and K.typName(e.name) == "player" end

function K.istMonster(name)
  if not name then return false end
  local n = K.typName(name)
  for _, m in ipairs(K.MONSTER) do
    if n == m then return true end
  end
  return false
end

-- ================= Ausruestung =================
local ARTEN = {
  modem    = { typen = { "modem" }, item = "wireless_modem" },
  umwelt   = { typen = { "environment_detector", "environmentDetector" }, item = "environment_detector" },
  spieler  = { typen = { "player_detector", "playerDetector" }, item = "player_detector" },
  chat     = { typen = { "chat_box", "chatBox" }, item = "chat_box" },
}

local function istAusruestungsItem(d)
  if not d then return false end
  for _, a in pairs(ARTEN) do
    if d.name:find(a.item, 1, true) then return true end
  end
  return false
end
K.istAusruestungsItem = istAusruestungsItem

local function seiteVon(art)
  local a = ARTEN[art]
  for _, s in ipairs({ "left", "right" }) do
    for _, t in ipairs(a.typen) do
      if peripheral.hasType(s, t) then
        if art ~= "modem" or peripheral.call(s, "isWireless") then return s end
      end
    end
  end
end

local function slotVon(art)
  local a = ARTEN[art]
  for s = 1, 16 do
    local d = turtle.getItemDetail(s)
    if d and d.name:find(a.item, 1, true) then return s end
  end
end

function K.hat(art) return seiteVon(art) ~= nil or slotVon(art) ~= nil end

-- Legt das Teil an und gibt die Seite zurueck (oder nil)
function K.ruesteAus(art)
  local seite = seiteVon(art)
  if seite then return seite end
  local slot = slotVon(art)
  if not slot then return nil end
  local vorher = turtle.getSelectedSlot()
  turtle.select(slot)
  local seiten = tauschSeite and { tauschSeite } or { "left", "right" }
  for _, s in ipairs(seiten) do
    local anlegen = (s == "left") and turtle.equipLeft or turtle.equipRight
    if anlegen() then
      local zurueck = turtle.getItemDetail(slot)
      if zurueck and zurueck.name:find("_sword") then
        anlegen()                                -- Schwert erwischt: zuruecktauschen
      else
        tauschSeite = s
        turtle.select(vorher)
        sleep(0.2)
        return seiteVon(art)
      end
    end
  end
  turtle.select(vorher)
  return nil
end

-- ================= Sensoren =================
-- Liste der Wesen in Reichweite, mit Zellen-Koordinaten (Welt bzw. eigenes System)
function K.scanne(reichweite)
  local seite = K.ruesteAus("umwelt")
  if not seite then return nil, "Kein Environment Detector angelegt" end
  -- Bis Reichweite 8 ist der Scan kostenlos; darueber verlangt Advanced
  -- Peripherals so viel Sprit, dass er praktisch immer scheitert.
  reichweite = math.min(reichweite, K.SCAN_MAX)
  local ok, daten, fehler
  for versuch = 1, 12 do
    ok, daten, fehler = pcall(peripheral.call, seite, "scanEntities", reichweite)
    if not ok or type(daten) == "table" then break end
    local f = tostring(fehler):lower()
    if f:find("cooldown") then
      sleep(0.5)                                 -- Sensor braucht eine Pause zwischen Scans
    elseif f:find("fuel") and versuch == 1 then
      K.tanken(K.TANK_ZIEL)
    else
      break
    end
  end
  if not ok then return nil, tostring(daten) end
  if type(daten) ~= "table" then
    if tostring(fehler):lower():find("fuel") then
      return nil, "Turtle hat zu wenig Sprit (" .. tostring(turtle.getFuelLevel())
        .. ") - Kohle in die Turtle legen"
    end
    return nil, tostring(fehler or daten)
  end
  local liste = {}
  for _, e in ipairs(daten) do
    if e.x and e.y and e.z then
      local v = K.KOORD_VERSATZ
      liste[#liste + 1] = {
        name = e.name or "?", uuid = e.uuid, health = e.health,
        x = K.pos.x + math.floor(e.x + v), y = K.pos.y + math.floor(e.y + v),
        z = K.pos.z + math.floor(e.z + v),
        rx = e.x, rz = e.z,                      -- Rohwerte (fuer die Richtungsmessung)
      }
    end
  end
  return liste
end

-- Namen der Spieler in Reichweite (Player Detector)
function K.spielerInReichweite(reichweite)
  local seite = K.ruesteAus("spieler")
  if not seite then return nil end
  local ok, namen = pcall(peripheral.call, seite, "getPlayersInRange", reichweite)
  if not ok or type(namen) ~= "table" then return nil end
  return namen
end

-- Weltposition eines Spielers (Player Detector); braucht GPS zum Vergleichen
function K.spielerPos(name)
  local seite = K.ruesteAus("spieler")
  if not seite then return nil end
  local ok, p = pcall(peripheral.call, seite, "getPlayerPos", name)
  if not ok or type(p) ~= "table" or not p.x then return nil end
  return { x = math.floor(p.x), y = math.floor(p.y), z = math.floor(p.z), uuid = p.uuid }
end

-- UUID eines Spielers (Player Detector), um ihn im Sensor-Scan zu finden
function K.spielerUuid(name)
  local p = K.spielerPos(name)
  return p and p.uuid
end

function K.chat(text, an)
  local seite = K.ruesteAus("chat")
  if not seite then return false end
  if an then
    return pcall(peripheral.call, seite, "sendMessageToPlayer", text, an, "Turtle")
  end
  return pcall(peripheral.call, seite, "sendMessage", text, "Turtle")
end

-- ================= GPS =================
function K.gpsOrt()
  if not K.gpsDa then return nil end
  if not K.ruesteAus("modem") then return nil end
  local x, y, z = gps.locate(K.GPS_TIMEOUT)
  if not x then return nil end
  return { x = math.floor(x + 0.5), y = math.floor(y + 0.5), z = math.floor(z + 0.5) }
end

function K.bestimmeRichtung()
  local a = K.gpsOrt()
  if not a then return false end
  for _ = 1, 4 do
    if not turtle.detect() and turtle.forward() then
      local b = K.gpsOrt()
      local zurueckOk = false
      for _ = 1, 10 do
        if turtle.back() then zurueckOk = true; break end
        sleep(0.5)
      end
      if b then
        for f = 0, 3 do
          if b.x - a.x == DX[f] and b.z - a.z == DZ[f] then
            local hier = zurueckOk and a or b
            K.pos.x, K.pos.y, K.pos.z, K.pos.f = hier.x, hier.y, hier.z, f
            K.speichern()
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

-- ================= Bewegung =================
function K.schaue(f)
  local diff = (f - K.pos.f) % 4
  if diff == 1 then turtle.turnRight()
  elseif diff == 2 then turtle.turnRight(); turtle.turnRight()
  elseif diff == 3 then turtle.turnLeft() end
  if diff ~= 0 then K.pos.f = f; K.speichern() end
end

function K.delta(r)
  if r == "hoch" then return 0, 1, 0 end
  if r == "runter" then return 0, -1, 0 end
  return DX[r], 0, DZ[r]
end

local function schritt(r)
  if r == "hoch" then return turtle.up() end
  if r == "runter" then return turtle.down() end
  K.schaue(r); return turtle.forward()
end

-- Ein Block in Richtung r. Graebt NIE etwas ab (keine Schaeden am Bau).
-- Steht ein Wesen im Weg, wartet sie kurz (angreifen nur, wenn erlaubt).
function K.bewege(r, versuche, angreifenErlaubt)
  for _ = 1, versuche or 5 do
    if schritt(r) then
      local dx, dy, dz = K.delta(r)
      K.pos.x, K.pos.y, K.pos.z = K.pos.x + dx, K.pos.y + dy, K.pos.z + dz
      K.speichern()
      return true
    end
    local frei
    if r == "hoch" then frei = not turtle.detectUp()
    elseif r == "runter" then frei = not turtle.detectDown()
    else frei = not turtle.detect() end
    if not frei then return false end            -- Block im Weg
    if angreifenErlaubt then
      if r == "hoch" then turtle.attackUp() elseif r == "runter" then turtle.attackDown()
      else turtle.attack() end
    end
    sleep(0.3)
  end
  return false
end

-- Einen Schritt naeher an ein Ziel. Erst waagerecht, sonst hoch/runter.
-- Gibt false zurueck, wenn es gerade nicht weitergeht.
function K.schrittZu(tx, ty, tz, angreifenErlaubt)
  local p = K.pos
  local wege = {}
  local dx, dz = tx - p.x, tz - p.z
  if math.abs(dx) >= math.abs(dz) then
    if dx ~= 0 then wege[#wege + 1] = dx > 0 and 0 or 2 end
    if dz ~= 0 then wege[#wege + 1] = dz > 0 and 1 or 3 end
  else
    if dz ~= 0 then wege[#wege + 1] = dz > 0 and 1 or 3 end
    if dx ~= 0 then wege[#wege + 1] = dx > 0 and 0 or 2 end
  end
  if ty > p.y then wege[#wege + 1] = "hoch" elseif ty < p.y then wege[#wege + 1] = "runter" end
  for _, r in ipairs(wege) do
    if K.bewege(r, 2, angreifenErlaubt) then return true end
  end
  -- alles versperrt: nach oben ausweichen
  return K.bewege("hoch", 2, angreifenErlaubt)
end

function K.abstand(a, b)
  return math.max(math.abs(a.x - b.x), math.abs(a.z - b.z)), math.abs(a.y - b.y)
end

-- Ganz zum Ziel fahren (fuer den Heimweg)
function K.geheZu(tx, ty, tz, maxSchritte)
  for _ = 1, maxSchritte or 500 do
    if K.pos.x == tx and K.pos.y == ty and K.pos.z == tz then return true end
    if not K.schrittZu(tx, ty, tz, false) then sleep(0.5) end
  end
  return K.pos.x == tx and K.pos.y == ty and K.pos.z == tz
end

function K.heimFahren()
  local h = K.home
  if not h then return end
  if not K.gleich(K.pos, h) then K.geheZu(h.x, h.y, h.z) end
  K.schaue(h.f)
end

-- ================= Angreifen =================
-- Greift ein Wesen an, das direkt neben/ueber/unter der Turtle ist.
-- verboten: Zelle, in die nie geschlagen werden darf (z. B. der Besitzer).
function K.schlage(ziel, verboten)
  local p = K.pos
  local dx, dy, dz = ziel.x - p.x, ziel.y - p.y, ziel.z - p.z
  local function frei(x, z)
    return not (verboten and verboten.x == x and verboten.z == z
      and math.abs(verboten.y - p.y) <= 1)
  end
  if dx == 0 and dz == 0 then
    if dy > 0 then return turtle.attackUp() end
    if dy < 0 then return turtle.attackDown() end
    return false
  end
  local r
  if math.abs(dx) >= math.abs(dz) then r = dx > 0 and 0 or 2 else r = dz > 0 and 1 or 3 end
  if not frei(p.x + DX[r], p.z + DZ[r]) then return false end
  K.schaue(r)
  if turtle.attack() then return true end
  if dy < 0 and turtle.attackDown() then return true end
  if dy > 0 and turtle.attackUp() then return true end
  return false
end

-- Naeher ran und zuschlagen. true = getroffen.
function K.jage(ziel, verboten)
  local waag, senk = K.abstand(K.pos, ziel)
  if waag <= 1 and senk <= 1 then
    if K.schlage(ziel, verboten) then return true end
  end
  -- auf Hoehe der Fuesse des Ziels fliegen und ranfahren
  K.schrittZu(ziel.x, ziel.y, ziel.z, false)
  return false
end

-- Ohne Sensor: alles angreifen, was direkt an der Turtle steht
function K.schlageRingsum()
  local getroffen = false
  if turtle.attackUp() then getroffen = true end
  if turtle.attackDown() then getroffen = true end
  for _ = 1, 4 do
    if turtle.attack() then getroffen = true end
    turtle.turnRight()
  end
  return getroffen
end

-- ================= Sprit und Truhen =================
local function freierSlot()
  for s = 1, 16 do
    if turtle.getItemCount(s) == 0 then return s end
  end
end
K.freierSlot = freierSlot

function K.genugSprit(ziel)
  local lvl = turtle.getFuelLevel()
  return lvl == "unlimited" or lvl >= (ziel or K.MIN_SPRIT)
end

local function istStarkerBrennstoffName(name)
  return (name:find("coal") and not name:find("ore"))
    or name == "minecraft:lava_bucket" or name == "minecraft:blaze_rod"
end
K.istBrennstoffName = istStarkerBrennstoffName

function K.tanken(ziel)
  if K.genugSprit(ziel) then return end
  for s = 1, 16 do
    if K.genugSprit(ziel) then break end
    local d = turtle.getItemDetail(s)
    if d and istStarkerBrennstoffName(d.name) then
      turtle.select(s)
      while not K.genugSprit(ziel) and turtle.getItemCount(s) > 0 do
        if not turtle.refuel(1) then break end
      end
    end
  end
  turtle.select(1)
end

local function holeAus(saugen, ablegen)
  local zurueckLegen = {}
  for _ = 1, 8 do
    if K.genugSprit(K.TANK_ZIEL) then break end
    local s = freierSlot()
    if not s then break end
    turtle.select(s)
    if not saugen() then break end
    local d = turtle.getItemDetail(s)
    if d and istStarkerBrennstoffName(d.name) and turtle.refuel(0) then
      while not K.genugSprit(K.TANK_ZIEL) and turtle.getItemCount(s) > 0 do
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

local SAUGEN = {
  front  = { turtle.suck, turtle.drop },
  top    = { turtle.suckUp, turtle.dropUp },
  bottom = { turtle.suckDown, turtle.dropDown },
}

local function holeAusSeite(seite)
  for _ = 1, 6 do
    if K.genugSprit(K.TANK_ZIEL) then return end
    local ok, inhalt = pcall(peripheral.call, seite, "list")
    if not ok or type(inhalt) ~= "table" then return end
    local slot
    for i, item in pairs(inhalt) do
      if istStarkerBrennstoffName(item.name) and (not slot or i < slot) then slot = i end
    end
    if not slot then return end
    print("Hole Kohle aus einer Truhe ...")
    if slot ~= 1 then                            -- Kohle nach vorn schieben
      if inhalt[1] then
        local okG, groesse = pcall(peripheral.call, seite, "size")
        if okG then
          for i = 2, groesse do
            if not inhalt[i] then
              pcall(peripheral.call, seite, "pushItems", seite, 1, 64, i)
              break
            end
          end
        end
      end
      pcall(peripheral.call, seite, "pushItems", seite, slot, 64, 1)
    end
    holeAus(SAUGEN[seite][1], SAUGEN[seite][2])
  end
end

-- Nur zuhause: Inventar, dann alle Truhen ringsum
function K.tankenZuhause()
  K.tanken()
  if K.genugSprit() then return end
  for _, s in ipairs({ "bottom", "top" }) do
    if not K.genugSprit() and peripheral.hasType(s, "inventory") then holeAusSeite(s) end
  end
  local start = K.pos.f
  for i = 0, 3 do
    if K.genugSprit() then break end
    K.schaue((start + i) % 4)
    if peripheral.hasType("front", "inventory") then holeAusSeite("front") end
  end
  if K.home then K.schaue(K.home.f) end
end

-- Beute in eine Truhe (unten bevorzugt, sonst hinten). behalten(d) = true
-- fuer Items, die bleiben sollen (Futter, Schere ...).
function K.abladen(behalten)
  local seite, ablegen
  if peripheral.hasType("bottom", "inventory") then
    ablegen = turtle.dropDown
  elseif K.home then
    K.schaue((K.home.f + 2) % 4)
    if peripheral.hasType("front", "inventory") then ablegen = turtle.drop end
  end
  if ablegen then
    local kohle = 0
    for s = 1, 16 do
      local d = turtle.getItemDetail(s)
      if d then
        local bleibt = istAusruestungsItem(d) or (behalten and behalten(d))
        if istStarkerBrennstoffName(d.name) and kohle < 1 then bleibt = true; kohle = 1 end
        if not bleibt then
          turtle.select(s)
          ablegen()
        end
      end
    end
    turtle.select(1)
  end
  if K.home then K.schaue(K.home.f) end
  return seite
end

-- ================= Einrichtung =================
-- Blickrichtung ohne GPS: scannen, einen Schritt fahren, wieder scannen.
-- Die Wesen ringsum (am besten der Besitzer, der still steht) scheinen sich
-- genau gegen die Fahrtrichtung zu bewegen - daraus ergibt sich die Richtung.
function K.richtungPerSensor()
  local vorher, f1 = K.scanne(K.SCAN_MAX)
  if not vorher then return false, "Scan vorher: " .. tostring(f1) end
  if #vorher == 0 then return false, "niemand in Sensorreichweite" end
  local gefahren = false
  for _ = 1, 4 do
    if not turtle.detect() and turtle.forward() then gefahren = true; break end
    turtle.turnRight()
  end
  if not gefahren then return false, "kein Platz zum Fahren" end
  local nachher, f2 = K.scanne(K.SCAN_MAX)
  for _ = 1, 10 do
    if turtle.back() then break end
    sleep(0.3)
  end
  if not nachher then return false, "Scan nachher: " .. tostring(f2) end
  local stimmen = { [0] = 0, 0, 0, 0 }
  for _, a in ipairs(vorher) do
    for _, b in ipairs(nachher) do
      if a.uuid and a.uuid == b.uuid then
        local dx = math.floor(a.rx - b.rx + 0.5)
        local dz = math.floor(a.rz - b.rz + 0.5)
        for f = 0, 3 do
          if dx == DX[f] and dz == DZ[f] then stimmen[f] = stimmen[f] + 1 end
        end
      end
    end
  end
  local beste, anzahl = nil, 0
  for f = 0, 3 do
    if stimmen[f] > anzahl then beste, anzahl = f, stimmen[f] end
  end
  if not beste then return false, "keine passende Verschiebung erkannt" end
  K.pos.f = beste
  K.speichern()
  return true
end

local function frageRichtung()
  print("Wohin schaut die Turtle? (F3, 'Facing')  n/o/s/w:")
  local m = { n = 3, o = 0, e = 0, s = 1, w = 2 }
  while true do
    local a = (read() or ""):lower():sub(1, 1)
    if m[a] then return m[a] end
    print("Bitte n, o, s oder w eingeben.")
  end
end

K.frageRichtung = frageRichtung

-- Zuhause hier festlegen (neu = true) oder altes laden und heimfahren
function K.start(name, neu)
  K.name = name
  K.tanken()
  K.gpsDa = K.hat("modem")
  local hatte = K.ladeHome()
  local hatStatus = K.ladeStatus()
  if hatte and not K.home.gps then K.gpsDa = false end
  if hatte and not hatStatus then
    K.pos.x, K.pos.y, K.pos.z, K.pos.f = K.home.x, K.home.y, K.home.z, K.home.f
  end
  -- Neustart: erst heim (mit dem alten Zuhause)
  if hatte then
    local ist = K.gpsOrt()
    if ist then
      K.pos.x, K.pos.y, K.pos.z = ist.x, ist.y, ist.z
      K.bestimmeRichtung()
    end
    if not K.gleich(K.pos, K.home) then
      print("Fahre erst nach Hause ...")
      K.heimFahren()
    end
  end
  if neu or not hatte then
    K.gpsDa = K.hat("modem")
    local ort = K.gpsOrt()
    local f = 0
    if ort then
      K.pos.x, K.pos.y, K.pos.z = ort.x, ort.y, ort.z
      if K.bestimmeRichtung() then f = K.pos.f else f = frageRichtung() end
    else
      K.pos.x, K.pos.y, K.pos.z = 0, 0, 0
      -- ohne GPS: Richtung per Sensor messen, sonst fragen
      print("Messe meine Blickrichtung ...")
      if K.hat("umwelt") and K.richtungPerSensor() then f = K.pos.f else f = frageRichtung() end
    end
    K.pos.f = f
    K.home = { gps = (ort ~= nil), x = K.pos.x, y = K.pos.y, z = K.pos.z, f = f }
    K.speichereHome()
    K.speichern()
  end
  K.schaue(K.home.f)
end

return K
