-- energie.lua - Energie-Monitor: alle Energiespeicher und -fluesse auf einen Blick
--
--   energie
--
-- Findet selbst alles, was am Computer haengt (direkt oder ueber Kabelmodems):
--   Energiespeicher   Mekanism-Wuerfel und Induktionsmatrix, Create-Additions-
--                     Akku, EnderIO, ... (alles mit Energie in FE)
--   Energiekern       Draconic Evolution (Energy Pylon)
--   Energy Detector   Advanced Peripherals: Durchsatz, Grenze einstellbar
--   Energy Meter      Energiezaehler: gemessener Fluss
--
-- Bedienung: Pfeile oder Mausrad waehlen, Enter oder Klick = Aktionen
-- (umbenennen, Grenze setzen), Strg+T beendet.
--
-- Einstellungen in /etc/energie.cfg (werden im Programm gepflegt):
--   namen      = { ["mekanism:induction_port_0"] = "Matrix" }
--   warnung    = 20       Prozent: darunter "Energie knapp"
--   alarmSeite = "back"   Redstone-Signal, solange Energie knapp ist
--                         (z. B. Generatoren einschalten)

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local ui = require("ui")
local F = ui.F

local CFG = "/etc/energie.cfg"
local TAKT = 2

-- Zustand (auch fuer Tests sichtbar)
local E = { geraete = {}, wahl = 1, oben = 0 }
_G.__energie = E

local function ladeCfg()
  local t
  if fs.exists(CFG) then
    local f = fs.open(CFG, "r")
    t = textutils.unserialize(f.readAll() or "")
    f.close()
  end
  t = type(t) == "table" and t or {}
  t.namen = type(t.namen) == "table" and t.namen or {}
  t.warnung = tonumber(t.warnung) or 20
  return t
end

local cfg = ladeCfg()
E.cfg = cfg

local function speichereCfg()
  if not fs.exists("/etc") then fs.makeDir("/etc") end
  local f = fs.open(CFG, "w")
  f.write(textutils.serialize(cfg))
  f.close()
end

-- 1234567 -> "1.2M"
local function zahl(n)
  if type(n) ~= "number" then return "?" end
  local a = math.abs(n)
  for _, e in ipairs({ { 1e15, "P" }, { 1e12, "T" }, { 1e9, "G" }, { 1e6, "M" }, { 1e3, "k" } }) do
    if a >= e[1] then return string.format("%.1f%s", n / e[1], e[2]) end
  end
  return tostring(math.floor(n + 0.5))
end
E.zahl = zahl

local function aufruf(name, methode, ...)
  local ok, wert = pcall(peripheral.call, name, methode, ...)
  if ok and type(wert) == "number" then return wert end
end

local function art(name)
  if peripheral.hasType(name, "energy_detector") then return "detektor" end
  if peripheral.hasType(name, "energymeter") then return "zaehler" end
  if peripheral.hasType(name, "draconic_rf_storage") then return "kern" end
  if peripheral.hasType(name, "energy_storage") then return "speicher" end
end

-- "mekanism:ultimate_energy_cube_0" -> "ultimate energy cube 0"
local function titel(name)
  if cfg.namen[name] then return cfg.namen[name] end
  return (name:gsub("^[%w_%.%-]+:", ""):gsub("_", " "))
end

local REIHENFOLGE = { speicher = 1, kern = 1, detektor = 2, zaehler = 2 }

local function lesen()
  local liste, summe, kap = {}, 0, 0
  for _, name in ipairs(peripheral.getNames()) do
    local a = art(name)
    if a then
      local g = { name = name, art = a, titel = titel(name) }
      if a == "speicher" then
        g.energie, g.kapazitaet = aufruf(name, "getEnergy"), aufruf(name, "getEnergyCapacity")
      elseif a == "kern" then
        g.energie, g.kapazitaet = aufruf(name, "getEnergyStored"), aufruf(name, "getMaxEnergyStored")
        local rein, raus = aufruf(name, "getInputPerTick"), aufruf(name, "getOutputPerTick")
        if rein and raus then g.rate = rein - raus end
      elseif a == "detektor" then
        g.rate, g.grenze = aufruf(name, "getTransferRate"), aufruf(name, "getTransferRateLimit")
      else
        g.rate = aufruf(name, "getEnergyRate")
      end
      if g.energie and g.kapazitaet and g.kapazitaet > 0 then
        g.prozent = g.energie / g.kapazitaet * 100
        summe, kap = summe + g.energie, kap + g.kapazitaet
      end
      liste[#liste + 1] = g
    end
  end
  table.sort(liste, function(x, y)
    if REIHENFOLGE[x.art] ~= REIHENFOLGE[y.art] then return REIHENFOLGE[x.art] < REIHENFOLGE[y.art] end
    if x.titel ~= y.titel then return x.titel < y.titel end
    return x.name < y.name
  end)
  E.geraete, E.summe, E.kapazitaet = liste, summe, kap
  E.prozent = kap > 0 and summe / kap * 100 or nil
  E.knapp = E.prozent ~= nil and E.prozent < cfg.warnung
  if cfg.alarmSeite then pcall(redstone.setOutput, cfg.alarmSeite, E.knapp) end
  E.wahl = math.max(1, math.min(E.wahl, #liste))
end

-- ================= Anzeige =================
local function balken(x, y, breite, prozent, knapp)
  local voll = math.floor(breite * math.max(0, math.min(100, prozent)) / 100 + 0.5)
  local farbe = knapp and F.fehler or (ui.farbig and colors.green or colors.white)
  ui.schreibe(x, y, string.rep(" ", voll), F.text, farbe)
  ui.schreibe(x + voll, y, string.rep(" ", breite - voll), F.text, colors.gray)
end

local function wert(g)
  if g.prozent then
    return zahl(g.energie) .. string.format(" %3d%%", math.floor(g.prozent))
  elseif g.rate then
    local t = zahl(g.rate) .. " FE/t"
    if g.grenze then t = t .. " max " .. zahl(g.grenze) end
    return t
  end
  return "keine Daten"
end

local zeilen = {}   -- Bildschirmzeile -> Index in E.geraete

local function zeichne()
  ui.groesse()
  term.setCursorBlink(false)
  ui.leeren()
  ui.leiste("Energie  " .. textutils.formatTime(os.time(), true))
  local W, H = ui.W, ui.H
  if E.prozent then
    ui.schreibe(2, 2, ("Gesamt %s / %s FE  %d%%"):format(zahl(E.summe), zahl(E.kapazitaet),
      math.floor(E.prozent)):sub(1, W - 2), E.knapp and F.fehler or F.text, F.hinter)
    balken(2, 3, W - 2, E.prozent, E.knapp)
  else
    ui.schreibe(2, 2, "Kein Energiespeicher gefunden", F.grau, F.hinter)
  end
  zeilen = {}
  local sichtbar = H - 5
  if E.wahl - E.oben > sichtbar then E.oben = E.wahl - sichtbar end
  if E.wahl <= E.oben then E.oben = E.wahl - 1 end
  for i = 1, sichtbar do
    local n = E.oben + i
    local g = E.geraete[n]
    if not g then break end
    local y = 4 + i
    local rechts = wert(g)
    local links = g.titel:sub(1, math.max(1, W - #rechts - 3))
    local text = " " .. links .. string.rep(" ", math.max(1, W - #links - #rechts - 2)) .. rechts
    if n == E.wahl then ui.zeile(y, text, F.auswahlTxt, F.auswahl)
    else ui.zeile(y, text, (g.prozent and g.prozent < cfg.warnung) and F.fehler or F.text, F.hinter) end
    zeilen[y] = n
  end
  if #E.geraete == 0 then
    ui.schreibe(2, 5, "Speicher, Energy Detector oder", F.grau, F.hinter)
    ui.schreibe(2, 6, "Energy Meter anschliessen.", F.grau, F.hinter)
  end
  ui.fuss(E.meldung or (E.knapp and "Energie knapp!" or "Enter=Aktionen  Strg+T=Ende"))
end

-- ================= Aktionen =================
local function aktionen(g)
  local optionen = { "Umbenennen" }
  if g.art == "detektor" then optionen[#optionen + 1] = "Grenze setzen (FE/t)" end
  optionen[#optionen + 1] = "Warnschwelle (" .. cfg.warnung .. "%)"
  optionen[#optionen + 1] = "Zurueck"
  E.seite = "aktionen"
  local w = ui.auswahl(g.titel, optionen, "Enter=waehlen  Ruecktaste=zurueck")
  local o = type(w) == "number" and optionen[w] or "Zurueck"
  ui.leeren()
  if o == "Umbenennen" then
    ui.leiste("Umbenennen")
    local n = ui.eingabe("Name:", g.titel, 3)
    if n then cfg.namen[g.name] = n; speichereCfg() end
  elseif o:sub(1, 6) == "Grenze" then
    ui.leiste("Grenze " .. g.titel)
    local n = tonumber(ui.eingabe("FE/t:", g.grenze and tostring(g.grenze) or "", 3) or "")
    if n and n >= 0 then
      local ok, err = pcall(peripheral.call, g.name, "setTransferRateLimit", math.floor(n))
      E.meldung = ok and ("Grenze: " .. zahl(math.floor(n)) .. " FE/t") or ("Fehler: " .. tostring(err))
    end
  elseif o:sub(1, 4) == "Warn" then
    ui.leiste("Warnschwelle")
    local n = tonumber(ui.eingabe("Prozent:", tostring(cfg.warnung), 3) or "")
    if n and n >= 0 and n <= 100 then cfg.warnung = n; speichereCfg() end
  end
  E.seite = "start"
end

-- ================= Hauptschleife =================
local function hauptschleife()
  lesen()
  zeichne()
  local takt = os.startTimer(TAKT)
  E.seite = "start"
  while true do
    local e, a, b, c = os.pullEventRaw()
    local auswahl
    if e == "terminate" then return
    elseif e == "timer" and a == takt then
      lesen(); zeichne(); takt = os.startTimer(TAKT)
    elseif e == "key" then
      if a == keys.up then E.wahl = math.max(1, E.wahl - 1); zeichne()
      elseif a == keys.down then E.wahl = math.min(#E.geraete, E.wahl + 1); zeichne()
      elseif a == keys.enter or a == keys.numPadEnter then auswahl = E.geraete[E.wahl] end
    elseif e == "mouse_scroll" then
      E.wahl = math.max(1, math.min(#E.geraete, E.wahl + a)); zeichne()
    elseif e == "mouse_click" and zeilen[c] then
      E.wahl = zeilen[c]; auswahl = E.geraete[E.wahl]
    elseif e == "peripheral" or e == "peripheral_detach" or e == "term_resize" then
      lesen(); zeichne()
    end
    if auswahl then
      E.meldung = nil
      local ok, err = pcall(aktionen, auswahl)
      if not ok and err ~= "Terminated" then E.meldung = "Fehler: " .. tostring(err) end
      E.seite = "start"
      lesen(); zeichne(); takt = os.startTimer(TAKT)
    end
  end
end

hauptschleife()
if cfg.alarmSeite then pcall(redstone.setOutput, cfg.alarmSeite, false) end
ui.leeren()
term.setCursorPos(1, 1)
print("Energie-Monitor beendet.")
