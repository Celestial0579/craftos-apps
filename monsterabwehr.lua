-- monsterabwehr.lua - Melee Turtle: Monster abwehren (Version 1)
-- Braucht kampf.lua im selben Ordner.
--
-- Mit Environment Detector: sieht Monster im Umkreis, fliegt hin und
-- greift an. Tiere, Dorfbewohner und Spieler laesst sie in Ruhe.
-- Danach fliegt sie zurueck auf ihren Posten und laedt die Beute ab.
-- Ohne Environment Detector: steht fest und schlaegt ALLES, was direkt
-- neben ihr steht (z. B. am Ende einer Mobfarm).
--
-- Aufruf:  monsterabwehr [radius]
--   radius = so weit verlaesst sie ihren Posten (Standard 8, 0 = nie)
-- Ohne Angabe: letzte Einstellung fortsetzen (fuer startup).

local K = require("kampf")
local args = { ... }

local HOEHE_MAX   = 6     -- so viel hoeher/tiefer als der Posten jagt sie
local ABLADEN_ALLE = 60   -- Sekunden
local EINST = "monsterabwehr_einstellung"

local radius = tonumber(args[1])
if radius then
  K.schreibeDatei(EINST, tostring(radius))
else
  radius = tonumber(K.leseDatei(EINST) or "") or 8
end

K.start("monsterabwehr", args[1] ~= nil)
local mitSensor = K.hat("umwelt")
print("Monsterabwehr: Radius " .. radius .. (mitSensor and "" or " (ohne Sensor)"))
if not mitSensor then
  print("Kein Environment Detector: schlage ALLES, was direkt neben mir steht!")
end

local function imRevier(e)
  local h = K.home
  return math.max(math.abs(e.x - h.x), math.abs(e.z - h.z)) <= math.max(radius, 1)
    and math.abs(e.y - h.y) <= HOEHE_MAX
end

local letztesAbladen = os.clock()
local besiegt = 0

while true do
  local zuhause = K.gleich(K.pos, K.home)

  -- Sprit: zuhause nachtanken, unterwegs heim, wenn knapp
  if not K.genugSprit(100) then
    if zuhause then K.tankenZuhause() else K.heimFahren() end
  end

  local ziel
  if mitSensor then
    local liste = K.scanne(math.max(radius, 1) + 4) or {}
    local bester
    for _, e in ipairs(liste) do
      if K.istMonster(e.name) and imRevier(e) then
        local waag, senk = K.abstand(K.pos, e)
        local d = waag + senk
        if not bester or d < bester then ziel, bester = e, d end
      end
    end
  end

  if ziel then
    if radius == 0 then
      if K.schlage(ziel) then besiegt = besiegt + 1 end
    else
      if K.jage(ziel) then besiegt = besiegt + 1 end
    end
  elseif not mitSensor then
    K.schlageRingsum()
    sleep(0.5)
  elseif not zuhause then
    K.schrittZu(K.home.x, K.home.y, K.home.z, false)   -- zurueck auf den Posten
  else
    K.schaue(K.home.f)
    turtle.suck(); turtle.suckUp(); turtle.suckDown()
    if os.clock() - letztesAbladen > ABLADEN_ALLE then
      K.abladen()
      K.tankenZuhause()
      letztesAbladen = os.clock()
    end
    sleep(1)
  end
end
