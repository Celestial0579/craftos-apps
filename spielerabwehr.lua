-- spielerabwehr.lua - Melee Turtle: fremde Spieler abwehren (Version 1)
-- Braucht kampf.lua im selben Ordner.
--
-- Ausruestung: Player Detector (Pflicht), dazu am besten Environment
-- Detector (zum Orten ohne GPS) und Chat Box (zum Warnen). Alles, was
-- nicht angelegt ist, ins Inventar - die Turtle tauscht selbst.
--
-- Ablauf: Kommt ein Spieler, der NICHT auf der Liste steht, in den Umkreis,
-- warnt sie ihn per Chat. Ist er nach der Wartezeit noch da, fliegt sie
-- hin und greift an. Verlaesst er das Gebiet, kehrt sie auf den Posten zurueck.
--
-- Aufruf:  spielerabwehr <radius> <erlaubt1> [erlaubt2 ...]
--   z. B.  spielerabwehr 12 Steve Alex
-- Ohne Angaben: letzte Einstellung fortsetzen (fuer startup).
--
-- Hinweis: Ob Turtles Spielern schaden koennen, haengt vom Server ab
-- (PvP an/aus, FTB-Chunks-Schutz). Nur mit Einverstaendnis aller nutzen.

local K = require("kampf")
local args = { ... }

local WARNZEIT  = 10     -- Sekunden zwischen Warnung und Angriff
local HOEHE_MAX = 8
local EINST = "spielerabwehr_einstellung"

local radius, erlaubt = nil, {}
if args[1] then
  radius = tonumber(args[1])
  for i = 2, #args do erlaubt[#erlaubt + 1] = args[i] end
  K.schreibeDatei(EINST, (radius or 12) .. " " .. table.concat(erlaubt, " "))
else
  local s = K.leseDatei(EINST)
  if s then
    local teile = {}
    for w in s:gmatch("%S+") do teile[#teile + 1] = w end
    radius = tonumber(teile[1])
    for i = 2, #teile do erlaubt[#erlaubt + 1] = teile[i] end
  end
end
if not radius or #erlaubt == 0 then
  print("Aufruf: spielerabwehr <radius> <erlaubt1> [erlaubt2 ...]")
  print("Mindestens einen erlaubten Spieler angeben (dich selbst!).")
  return
end

K.start("spielerabwehr", args[1] ~= nil)
if not K.hat("spieler") then
  print("Kein Player Detector - ohne ihn kann ich Spieler nicht erkennen.")
  return
end
local mitSensor = K.hat("umwelt")
if not mitSensor and not K.home.gps then
  print("Ohne Environment Detector brauche ich GPS, um Spieler zu orten.")
  return
end
print("Spielerabwehr: Radius " .. radius .. ", erlaubt: " .. table.concat(erlaubt, ", "))

local function istErlaubt(name)
  for _, n in ipairs(erlaubt) do
    if n:lower() == name:lower() then return true end
  end
  return false
end

-- Der Sensor nennt Spieler nur "minecraft:player"; zuordnen per UUID
-- (die liefert der Player Detector)
local uuids = {}
local function finde(name, liste)
  if liste then
    uuids[name] = uuids[name] or K.spielerUuid(name)
    for _, e in ipairs(liste) do
      if K.istSpieler(e) and e.uuid and e.uuid == uuids[name] then return e end
    end
  end
  if K.home.gps then return K.spielerPos(name) end
end

local function imRevier(e)
  local h = K.home
  return math.max(math.abs(e.x - h.x), math.abs(e.z - h.z)) <= radius
    and math.abs(e.y - h.y) <= HOEHE_MAX
end

local gewarnt = {}       -- Name -> Zeitpunkt der Warnung

while true do
  if not K.genugSprit(100) then
    if K.gleich(K.pos, K.home) then K.tankenZuhause() else K.heimFahren() end
  end

  local namen = K.spielerInReichweite(radius + 4) or {}
  local fremde = {}
  for _, n in ipairs(namen) do
    if not istErlaubt(n) then fremde[#fremde + 1] = n end
  end
  -- wer weg ist, wird vergessen
  for n in pairs(gewarnt) do
    local noch = false
    for _, f in ipairs(fremde) do if f == n then noch = true end end
    if not noch then gewarnt[n] = nil end
  end

  local ziel
  if #fremde > 0 then
    local liste = mitSensor and K.scanne(radius + 4) or nil
    for _, n in ipairs(fremde) do
      if not gewarnt[n] then
        gewarnt[n] = os.clock()
        print("Fremder Spieler: " .. n .. " - Warnung.")
        K.chat("Privatgelaende! Bitte in " .. WARNZEIT .. " Sekunden verlassen.", n)
      elseif os.clock() - gewarnt[n] >= WARNZEIT then
        local e = finde(n, liste)
        if e and imRevier(e) then ziel = e; break end
      end
    end
  end

  if ziel then
    K.jage(ziel)
  elseif not K.gleich(K.pos, K.home) then
    K.schrittZu(K.home.x, K.home.y, K.home.z, false)
  else
    K.schaue(K.home.f)
    sleep(1)
  end
end
