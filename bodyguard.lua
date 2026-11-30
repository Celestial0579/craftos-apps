-- bodyguard.lua - Melee Turtle: begleitet und beschuetzt einen Spieler (Version 1)
-- Braucht kampf.lua im selben Ordner.
--
-- Ausruestung: Environment Detector (Pflicht). Optional Player Detector +
-- Funkmodem (GPS), um den Besitzer auch ausserhalb der Sensorreichweite
-- wiederzufinden. Alles, was nicht angelegt ist, ins Inventar.
--
-- Ablauf: Sie fliegt in der Naehe des Besitzers mit (auf Kopfhoehe) und
-- greift jedes Monster an, das ihm zu nahe kommt. Den Besitzer, Tiere,
-- Dorfbewohner und andere Spieler greift sie nie an. Sie baut nichts ab.
--
-- Aufruf:  bodyguard <besitzer> [abstand] [schutzradius]
--   abstand      = so nah bleibt sie beim Besitzer (Standard 3)
--   schutzradius = Monster in diesem Umkreis um den Besitzer werden
--                  angegriffen (Standard 6)
--
-- Hinweis: Eine Turtle ist langsamer als ein laufender Spieler. Beim
-- Rennen oder Reiten faellt sie zurueck und holt dann auf.

local K = require("kampf")
local args = { ... }

local SCAN_WEITE = 8     -- jeder Scan kostet Sprit; groessere Weite = teurer
local MIN_SPRIT  = 80

local besitzer = args[1]
if not besitzer then
  print("Aufruf: bodyguard <besitzer> [abstand] [schutzradius]")
  print("Test:   bodyguard test [reichweite]  - zeigt, was der Sensor sieht")
  return
end

-- Testmodus: einmal scannen und alles anzeigen, was der Sensor meldet
if besitzer == "test" then
  K.name = "bodyguard"
  local weite = tonumber(args[2]) or 8
  if not K.hat("umwelt") then print("Kein Environment Detector (weder angelegt noch im Inventar)."); return end
  local seite = K.ruesteAus("umwelt")
  print("Sensor an Seite: " .. tostring(seite) .. ", Typ: " .. tostring(seite and peripheral.getType(seite)))
  local liste, fehler = K.scanne(weite)
  if not liste then printError("Scan fehlgeschlagen: " .. tostring(fehler)); return end
  print(#liste .. " Wesen in Reichweite " .. weite .. ":")
  for _, e in ipairs(liste) do
    print("  " .. K.typName(e.name) .. "  bei " .. (e.x - K.pos.x) .. "," .. (e.y - K.pos.y) .. ","
      .. (e.z - K.pos.z) .. (e.uuid and ("  " .. tostring(e.uuid):sub(1, 8)) or ""))
  end
  return
end
local abstand = tonumber(args[2]) or 3
local schutz = tonumber(args[3]) or 6

K.name = "bodyguard"
K.tanken()
if not K.hat("umwelt") then
  print("Kein Environment Detector - ohne ihn sehe ich nichts.")
  return
end
K.gpsDa = K.hat("modem")
local ort = K.gpsOrt()
if ort then
  K.pos.x, K.pos.y, K.pos.z = ort.x, ort.y, ort.z
  K.bestimmeRichtung()
end
local mitGps = ort ~= nil and K.hat("spieler")
print("Bodyguard fuer " .. besitzer .. " (Abstand " .. abstand .. ", Schutz " .. schutz .. ")")

local scanWeite = SCAN_WEITE
local BESITZER_DATEI = "bodyguard_besitzer"

-- Der Sensor nennt Spieler nur "minecraft:player" - wer wer ist, erkennt
-- man an der UUID. Die holt sie vom Player Detector, sonst bindet sie sich
-- an den Spieler, der beim Start direkt neben ihr steht.
local chefUuid
do
  local s = K.leseDatei(BESITZER_DATEI)
  local n, u = (s or ""):match("^(%S+) (%S+)")
  if n and n:lower() == besitzer:lower() then chefUuid = u end
end
if not chefUuid and K.hat("spieler") then chefUuid = K.spielerUuid(besitzer) end
if not chefUuid then
  print("Stell dich direkt neben die Turtle - ich merke mir dich ...")
  for _ = 1, 30 do
    local liste = K.scanne(4)
    local naechster, bester
    for _, e in ipairs(liste or {}) do
      if K.istSpieler(e) and e.uuid then
        local w, s = K.abstand(K.pos, e)
        if w <= 2 and s <= 2 and (not bester or w + s < bester) then naechster, bester = e, w + s end
      end
    end
    if naechster then chefUuid = naechster.uuid; break end
    sleep(1)
  end
  if not chefUuid then
    printError("Niemand neben mir gefunden (oder der Sensor liefert keine UUID).")
    return
  end
end
K.schreibeDatei(BESITZER_DATEI, besitzer .. " " .. chefUuid)
print("Besitzer erkannt (" .. tostring(chefUuid):sub(1, 8) .. "...).")

-- Ohne GPS kennt die Turtle ihre Blickrichtung nicht - dann fuehre sie in
-- die falsche Richtung und schluege daneben. Darum messen.
if not ort then
  print("Bleib kurz stehen - ich messe meine Blickrichtung ...")
  if K.richtungPerSensor() then
    print("Blickrichtung: " .. K.RICHTUNGSNAME[K.pos.f])
  else
    print("Messen ging nicht (kein Platz zum Fahren?).")
    K.pos.f = K.frageRichtung()
  end
end
local letzteListe = {}
local letzteMeldung = 0
local function melde(text)
  if os.clock() - letzteMeldung > 10 then print(text); letzteMeldung = os.clock() end
end

while true do
  K.tanken(K.MIN_SPRIT)
  if not K.genugSprit(MIN_SPRIT) then melde("Sprit fast leer - bitte Kohle geben!") end

  local liste, fehler = K.scanne(scanWeite)
  if not liste then
    local f = tostring(fehler):lower()
    if (f:find("range") or f:find("radius") or f:find("reichweite")) and scanWeite > 4 then
      scanWeite = math.floor(scanWeite / 2)     -- Reichweite zu gross: kleiner versuchen
      melde("Sensor: " .. tostring(fehler) .. " - nehme Reichweite " .. scanWeite)
    elseif f:find("cooldown") then
      sleep(0.5)                                 -- Abklingzeit: alte Liste weiter nutzen
    else
      melde("Sensor: " .. tostring(fehler))
    end
    liste = letzteListe
  else
    letzteListe = liste
  end
  local chef
  for _, e in ipairs(liste) do
    if K.istSpieler(e) and e.uuid == chefUuid then chef = e; break end
  end
  if not chef and mitGps then
    -- ausserhalb der Sensorreichweite: per Player Detector + GPS suchen
    local p = K.spielerPos(besitzer)
    local hier = K.gpsOrt()
    if p and hier then
      K.pos.x, K.pos.y, K.pos.z = hier.x, hier.y, hier.z
      chef = p
    end
  end

  if not chef then
    local gesehen = {}
    for i = 1, math.min(5, #liste) do gesehen[i] = K.typName(liste[i].name) end
    melde(besitzer .. " nicht in Sicht. Ich sehe: " .. (#gesehen > 0 and table.concat(gesehen, ", ") or "niemanden"))
    sleep(1)
  else
    -- naechstes Monster in der Naehe des Besitzers
    local feind, bester
    for _, e in ipairs(liste) do
      if not K.istSpieler(e) and K.istMonster(e.name) then
        local waag, senk = K.abstand(e, chef)
        if waag <= schutz and senk <= 4 then
          local w2, s2 = K.abstand(K.pos, e)
          if not bester or w2 + s2 < bester then feind, bester = e, w2 + s2 end
        end
      end
    end

    if feind then
      K.jage(feind, chef)                        -- nie in Richtung Besitzer schlagen
    else
      local waag, senk = K.abstand(K.pos, chef)
      if waag > abstand or senk > 2 then
        K.schrittZu(chef.x, chef.y + 1, chef.z, false)  -- auf Kopfhoehe nachfliegen
      else
        sleep(1)                                 -- in Ruhe seltener scannen (spart Sprit)
      end
    end
  end
end
