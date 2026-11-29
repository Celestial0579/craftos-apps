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

local SCAN_WEITE = 16
local MIN_SPRIT  = 80

local besitzer = args[1]
if not besitzer then
  print("Aufruf: bodyguard <besitzer> [abstand] [schutzradius]")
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

local letzteMeldung = 0
local function melde(text)
  if os.clock() - letzteMeldung > 10 then print(text); letzteMeldung = os.clock() end
end

while true do
  K.tanken(K.MIN_SPRIT)
  if not K.genugSprit(MIN_SPRIT) then melde("Sprit fast leer - bitte Kohle geben!") end

  local liste = K.scanne(SCAN_WEITE) or {}
  local chef
  for _, e in ipairs(liste) do
    if e.name:lower() == besitzer:lower() then chef = e; break end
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
    melde(besitzer .. " nicht in Sicht - warte.")
    sleep(1)
  else
    -- naechstes Monster in der Naehe des Besitzers
    local feind, bester
    for _, e in ipairs(liste) do
      if K.istMonster(e.name) then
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
        sleep(0.3)
      end
    end
  end
end
