-- Modpack-Apps gegen nachgebildete Peripherie (tests/lib/mock_module.lua):
-- energie.lua (Energiespeicher, Energy Detector, Energy Meter) und
-- lager.lua (ME Bridge mit Kiste als Ausgabe), jeweils mit simulierter Bedienung.
local T = require("t")
local mock = require("mock_module")

local function warte(s)
  local t = os.startTimer(s)
  repeat local e, a = os.pullEventRaw() until e == "timer" and a == t
end

local function warteBis(fn, s)
  for _ = 1, (s or 5) * 10 do
    if fn() then return true end
    warte(0.1)
  end
  return fn() and true or false
end

local function taste(k, n) for _ = 1, n or 1 do os.queueEvent("key", k, false) end end
local function schreibe(text) for c in text:gmatch(".") do os.queueEvent("char", c) end end
local function tippe(text) schreibe(text); taste(keys.enter) end

local function lies(pfad)
  local f = fs.open(pfad, "r")
  if not f then return {} end
  local t = textutils.unserialize(f.readAll() or "")
  f.close()
  return t or {}
end

-- Programm mit Bedienung laufen lassen; am Ende Strg+T
local function mitProgramm(pfad, treiber)
  local beendet = false
  parallel.waitForAll(function()
    shell.run(pfad)
    beendet = true
  end, function()
    local ok, err = pcall(treiber)
    if not ok then T.check("Treiber " .. pfad .. " ohne Lua-Fehler", false, err) end
    os.queueEvent("terminate")
    warteBis(function() return beendet end, 5)
  end)
  return beendet
end

T.lauf(function()
  -- ===================== Energie-Monitor =====================
  T.datei("/etc/energie.cfg", { warnung = 3, alarmSeite = "back" })
  local wuerfel = mock.energiespeicher("mekanism:ultimate_energy_cube_0", "mekanism:ultimate_energy_cube", 4e6, 8e6)
  local matrix = mock.energiespeicher("mekanism:induction_port_0", "mekanism:induction_port", 1e6, 100e6)
  local detektor = mock.energieDetektor("energy_detector_0", 500, 1000)
  mock.energieZaehler("energymeter_0", 250)

  local ok = mitProgramm("/Apps/energie.lua", function()
    T.check("Energie: findet alle Geraete", warteBis(function()
      return _G.__energie and #_G.__energie.geraete == 4 end))
    local E = _G.__energie
    T.check("Energie: Summe der Speicher", E.summe == 5e6 and E.kapazitaet == 108e6, E.summe)
    T.check("Energie: Fuellstand gesamt", math.abs(E.prozent - 5e6 / 108e6 * 100) < 0.001, E.prozent)
    local namen = {}
    for i, g in ipairs(E.geraete) do namen[i] = g.titel end
    T.check("Energie: Speicher zuerst, dann Fluesse",
      table.concat(namen, ",") == "induction port 0,ultimate energy cube 0,energy detector 0,energymeter 0",
      table.concat(namen, ","))
    T.check("Energie: Detektor-Werte", E.geraete[3].rate == 500 and E.geraete[3].grenze == 1000)
    T.check("Energie: Zaehler-Wert", E.geraete[4].rate == 250)
    T.check("Energie: Zahlen kurz", E.zahl(1234567) == "1.2M" and E.zahl(999) == "999")
    T.check("Energie: kein Alarm ueber der Schwelle", not E.knapp and redstone.getOutput("back") == false)

    -- Grenze am Detektor (3. Zeile) setzen
    taste(keys.down, 2)
    warte(0.3)
    taste(keys.enter)
    T.check("Energie: Aktionen offen", warteBis(function() return E.seite == "aktionen" end))
    taste(keys.down)
    taste(keys.enter)
    warte(0.3)
    taste(keys.backspace, 8)
    tippe("2000")
    T.check("Energie: Grenze gesetzt", warteBis(function() return detektor.grenze == 2000 end), detektor.grenze)
    T.check("Energie: Meldung zur Grenze", warteBis(function() return E.meldung == "Grenze: 2.0k FE/t" end, 2),
      E.meldung)

    -- Wuerfel (2. Zeile) umbenennen
    warteBis(function() return E.seite == "start" end)
    taste(keys.up)
    warte(0.3)
    taste(keys.enter)
    warteBis(function() return E.seite == "aktionen" end)
    taste(keys.enter)
    warte(0.3)
    taste(keys.backspace, 30)
    tippe("Hauptspeicher")
    T.check("Energie: umbenannt und gespeichert", warteBis(function()
      return (lies("/etc/energie.cfg").namen or {})["mekanism:ultimate_energy_cube_0"] == "Hauptspeicher" end))
    T.check("Energie: neuer Name in der Liste", warteBis(function()
      for _, g in ipairs(E.geraete) do if g.titel == "Hauptspeicher" then return true end end end))

    -- Wenig Energie: Warnung und Redstone-Signal
    wuerfel.energie = 0
    matrix.energie = 2e5
    T.check("Energie: Alarm bei wenig Energie", warteBis(function()
      return E.knapp and redstone.getOutput("back") end, 5))

    -- Geraet abgebaut
    mock.entferne("energymeter_0")
    T.check("Energie: abgebautes Geraet verschwindet", warteBis(function() return #E.geraete == 3 end))
  end)
  T.check("Energie: Strg+T beendet", ok)
  T.check("Energie: Alarm beim Beenden aus", redstone.getOutput("back") == false)

  -- ===================== Lager-Terminal =====================
  mock.kiste("minecraft:chest_0")
  local me = mock.speichersystem("me_bridge_0", "me_bridge", {
    { name = "minecraft:iron_ingot", displayName = "Eisenbarren", count = 1000, isCraftable = true },
    { name = "minecraft:gold_ingot", displayName = "Goldbarren", count = 50 },
    { name = "minecraft:diamond", displayName = "Diamant", count = 3 },
    { name = "minecraft:piston", displayName = "Kolben", count = 0, isCraftable = true },
  }, { ["minecraft:chest_0"] = true, up = true })

  ok = mitProgramm("/Apps/lager.lua", function()
    T.check("Lager: liest das ME-System", warteBis(function()
      return _G.__lager and #_G.__lager.alle == 4 end))
    local L = _G.__lager
    T.check("Lager: ME-Bridge erkannt", L.system == "ME", L.system)
    T.check("Lager: nach Menge sortiert", L.liste[1].name == "minecraft:iron_ingot"
      and L.liste[4].name == "minecraft:piston")
    T.check("Lager: Belegung", L.belegt == 1053 and L.max == 100000, L.belegt)

    -- Suchen und auslagern; Ausgabe-Kiste beim ersten Mal waehlen
    schreibe("gold")
    T.check("Lager: Suche", warteBis(function() return #L.liste == 1 and L.liste[1].name == "minecraft:gold_ingot" end))
    taste(keys.enter)
    warteBis(function() return L.seite == "aktionen" end)
    taste(keys.enter)                       -- Auslagern
    T.check("Lager: fragt nach der Ausgabe-Kiste", warteBis(function() return L.seite == "ausgabe" end)
      and L.ziele[1] == "Kiste minecraft:chest_0", L.ziele and L.ziele[1])
    taste(keys.enter)
    warte(0.3)
    taste(keys.backspace, 4)
    tippe("20")
    T.check("Lager: ausgelagert", warteBis(function() return #me.exporte == 1 end)
      and me.exporte[1].name == "minecraft:gold_ingot" and me.exporte[1].count == 20
      and me.exporte[1].ziel == "minecraft:chest_0")
    T.check("Lager: Meldung", warteBis(function() return L.meldung == "20 x Goldbarren ausgelagert" end, 2), L.meldung)
    T.check("Lager: Ausgabe gespeichert", lies("/etc/lager.cfg").ausgabe == "minecraft:chest_0")
    T.check("Lager: Bestand neu gelesen", warteBis(function()
      return L.liste[1] and L.liste[1].count == 30 end), L.liste[1] and L.liste[1].count)

    -- Herstellen
    taste(keys.backspace, 4)
    schreibe("kolben")
    warteBis(function() return #L.liste == 1 and L.liste[1].name == "minecraft:piston" end)
    taste(keys.enter)
    warteBis(function() return L.seite == "aktionen" end)
    T.check("Lager: herstellbar -> Option Herstellen", L.optionen[2] == "Herstellen")
    taste(keys.down)
    taste(keys.enter)
    warte(0.3)
    taste(keys.backspace, 4)
    tippe("8")
    T.check("Lager: Herstellauftrag", warteBis(function() return #me.auftraege == 1 end)
      and me.auftraege[1].name == "minecraft:piston" and me.auftraege[1].count == 8)
    T.check("Lager: Meldung Auftrag", warteBis(function() return L.meldung == "Auftrag: 8 x Kolben" end, 2), L.meldung)

    -- Nicht herstellbar: keine Option
    taste(keys.backspace, 6)
    schreibe("diamant")
    warteBis(function() return #L.liste == 1 end)
    taste(keys.enter)
    warteBis(function() return L.seite == "aktionen" end)
    T.check("Lager: nicht herstellbar -> keine Option", L.optionen[2] ~= "Herstellen", L.optionen[2])
    taste(keys.backspace)
    warteBis(function() return L.seite == "start" end)

    -- Bridge abgebaut
    mock.entferne("me_bridge_0")
    T.check("Lager: fehlende Bridge gemeldet", warteBis(function()
      return L.fehler ~= nil and L.fehler:find("Keine", 1, true) ~= nil end))
  end)
  T.check("Lager: Strg+T beendet", ok)
end)
