-- tierfarm.lua - Melee Turtle: Tiere zuechten und schlachten (Version 1)
-- Braucht kampf.lua im selben Ordner.
--
-- Die Turtle steht fest am oder im Gehege. Mit Environment Detector zaehlt
-- sie die Tiere und schlachtet nur, wenn mehr als <bestand> da sind.
-- Sie fuettert Tiere neben sich (Vermehrung), schert Schafe, wenn eine
-- Schere dabei ist, und bringt die Beute in die Truhe unter oder hinter ihr.
-- Ohne Environment Detector schlaegt sie alles, was direkt neben ihr steht
-- (fuer eine Toetungskammer, in die die Tiere fallen/laufen).
--
-- Aufruf:  tierfarm <tier> [bestand] [radius]
--   tier:    kuh, schwein, schaf, huhn, kaninchen, ziege (oder englisch)
--   bestand: so viele Tiere bleiben mindestens am Leben (Standard 6)
--   radius:  in diesem Umkreis zaehlt sie (Standard 6)
-- Ohne Angaben: letzte Einstellung fortsetzen (fuer startup).

local K = require("kampf")
local args = { ... }

local PAUSE        = 2      -- Sekunden zwischen den Durchgaengen
local FUETTERN_ALLE = 300   -- Sekunden (Tiere koennen alle 5 Minuten werfen)
local MAX_FAKTOR   = 3      -- ab bestand * MAX_FAKTOR wird nicht mehr gefuettert

local TIERE = {
  kuh = "cow", schwein = "pig", schaf = "sheep", huhn = "chicken",
  kaninchen = "rabbit", ziege = "goat",
}
local FUTTER = {
  cow = { "minecraft:wheat" }, sheep = { "minecraft:wheat" },
  goat = { "minecraft:wheat" },
  pig = { "minecraft:carrot", "minecraft:potato", "minecraft:beetroot" },
  chicken = { "minecraft:wheat_seeds", "minecraft:beetroot_seeds",
              "minecraft:melon_seeds", "minecraft:pumpkin_seeds" },
  rabbit = { "minecraft:carrot", "minecraft:golden_carrot", "minecraft:dandelion" },
}

local EINST = "tierfarm_einstellung"

-- ---------- Einstellung ----------
local tier, bestand, radius
if args[1] then
  tier = TIERE[args[1]:lower()] or args[1]:lower()
  bestand = tonumber(args[2]) or 6
  radius = tonumber(args[3]) or 6
  K.schreibeDatei(EINST, tier .. " " .. bestand .. " " .. radius)
else
  local s = K.leseDatei(EINST)
  if s then
    local t, b, r = s:match("^(%S+) (%d+) (%d+)")
    tier, bestand, radius = t, tonumber(b), tonumber(r)
  end
end
if not tier then
  print("Aufruf: tierfarm <tier> [bestand] [radius]")
  print("Tiere: kuh, schwein, schaf, huhn, kaninchen, ziege")
  return
end

K.start("tierfarm", args[1] ~= nil)
local mitSensor = K.hat("umwelt")
print("Tierfarm: " .. tier .. ", Bestand " .. bestand .. ", Radius " .. radius)
if not mitSensor then
  print("Kein Environment Detector: schlage ALLES, was direkt neben mir steht!")
end

-- ---------- Hilfen ----------
local function istFutter(d)
  if not d then return false end
  for _, n in ipairs(FUTTER[tier] or {}) do
    if d.name == n then return true end
  end
  return false
end

local function istSchere(d) return d ~= nil and d.name == "minecraft:shears" end

local function findeSlot(pruefe)
  for s = 1, 16 do
    if pruefe(turtle.getItemDetail(s)) then return s end
  end
end

-- Benutzt ein Item auf ein Tier neben der Turtle (fuettern, scheren)
local function benutzeAuf(tierZelle, slot)
  local p = K.pos
  local dx, dz = tierZelle.x - p.x, tierZelle.z - p.z
  if math.abs(dx) + math.abs(dz) ~= 1 then return false end
  local r
  if dx == 1 then r = 0 elseif dx == -1 then r = 2 elseif dz == 1 then r = 1 else r = 3 end
  K.schaue(r)
  turtle.select(slot)
  local ok = turtle.place()
  turtle.select(1)
  return ok
end

local function nebenMir(e)
  local waag, senk = K.abstand(K.pos, e)
  return waag <= 1 and senk <= 1
end

-- ---------- Hauptschleife ----------
local letztesFuettern = -FUETTERN_ALLE
local geschlachtet = 0
while true do
  if mitSensor then
    local liste = K.scanne(radius) or {}
    local tiere = {}
    for _, e in ipairs(liste) do
      if K.typName(e.name) == tier:gsub("_", " ") then tiere[#tiere + 1] = e end
    end

    -- schlachten, wenn zu viele
    if #tiere > bestand then
      for _, t in ipairs(tiere) do
        if nebenMir(t) and K.schlage(t) then
          geschlachtet = geschlachtet + 1
          break
        end
      end
    end

    -- scheren (Schafe)
    local schere = findeSlot(istSchere)
    if schere then
      for _, t in ipairs(tiere) do
        if nebenMir(t) then benutzeAuf(t, schere) end
      end
    end

    -- fuettern, damit sie sich vermehren
    local jetzt = os.clock()
    if #tiere < bestand * MAX_FAKTOR and jetzt - letztesFuettern >= FUETTERN_ALLE then
      local gefuettert = 0
      for _, t in ipairs(tiere) do
        local slot = findeSlot(istFutter)
        if not slot then break end
        if nebenMir(t) and benutzeAuf(t, slot) then gefuettert = gefuettert + 1 end
      end
      if gefuettert > 0 then
        print("Gefuettert: " .. gefuettert .. " Tiere (" .. #tiere .. " gezaehlt)")
      end
      letztesFuettern = jetzt
    end
  else
    K.schlageRingsum()
  end

  -- herumliegende Beute einsammeln, ab und zu abladen
  turtle.suck(); turtle.suckUp()
  local frei = 0
  for s = 1, 16 do
    if turtle.getItemCount(s) == 0 then frei = frei + 1 end
  end
  if frei < 4 then
    K.abladen(function(d) return istFutter(d) or istSchere(d) end)
  end
  K.schaue(K.home.f)
  sleep(PAUSE)
end
