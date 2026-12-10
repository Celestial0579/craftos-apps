-- lager.lua - Lager-Terminal fuer ME- und RS-Systeme
--
--   lager
--
-- Braucht eine ME Bridge (Applied Energistics 2) oder RS Bridge (Refined
-- Storage) von Advanced Peripherals, direkt am Computer oder ueber
-- Kabelmodems. Bedienung ohne Vorkenntnisse:
--   Tippen         sucht (Name oder ID), Ruecktaste loescht
--   Pfeile/Mausrad waehlen, Enter oder Klick = Aktionen:
--     Auslagern    Menge in die Ausgabe-Kiste
--     Herstellen   Auftrag ans Lager (nur bei herstellbaren, mit "+")
--   Strg+T         beendet
-- Die Ausgabe-Kiste wird beim ersten Auslagern gewaehlt (Kiste am Netz
-- oder Seite der Bridge) und in /etc/lager.cfg gespeichert (ausgabe = ...).

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local ui = require("ui")
local F = ui.F

local CFG = "/etc/lager.cfg"
local TAKT = 5

-- Zustand (auch fuer Tests sichtbar)
local L = { suche = "", alle = {}, liste = {}, wahl = 1, oben = 0, seite = "start" }
_G.__lager = L

local function ladeCfg()
  local t
  if fs.exists(CFG) then
    local f = fs.open(CFG, "r")
    t = textutils.unserialize(f.readAll() or "")
    f.close()
  end
  return type(t) == "table" and t or {}
end

local cfg = ladeCfg()

local function speichereCfg()
  if not fs.exists("/etc") then fs.makeDir("/etc") end
  local f = fs.open(CFG, "w")
  f.write(textutils.serialize(cfg))
  f.close()
end

local function zahl(n)
  if type(n) ~= "number" then return "?" end
  if n < 100000 then return tostring(math.floor(n)) end
  for _, e in ipairs({ { 1e9, "G" }, { 1e6, "M" }, { 1e3, "k" } }) do
    if n >= e[1] then return string.format("%.1f%s", n / e[1], e[2]) end
  end
end

local function findeBridge()
  for _, typ in ipairs({ "me_bridge", "rs_bridge" }) do
    for _, n in ipairs(peripheral.getNames()) do
      if peripheral.hasType(n, typ) then return n, typ == "me_bridge" and "ME" or "RS" end
    end
  end
end

-- Aufruf an die Bridge; Fehler kommen als nil, Text zurueck
local function rufe(methode, ...)
  if not L.bridge then return nil, "keine Bridge" end
  local r = table.pack(pcall(peripheral.call, L.bridge, methode, ...))
  if not r[1] then return nil, r[2] end
  return table.unpack(r, 2, r.n)
end

local function anzeigeName(a) return tostring(a.displayName or a.name or "?") end

local function filtern()
  local s = L.suche:lower()
  local t = {}
  for _, a in ipairs(L.alle) do
    if s == "" or anzeigeName(a):lower():find(s, 1, true) or tostring(a.name):lower():find(s, 1, true) then
      t[#t + 1] = a
    end
  end
  L.liste = t
  L.wahl = math.max(1, math.min(L.wahl, #t))
end

local function laden()
  L.bridge, L.system = findeBridge()
  L.alle = {}
  if not L.bridge then
    L.fehler = "Keine ME- oder RS-Bridge gefunden"
  else
    local items, err = rufe("getItems")
    if type(items) ~= "table" then
      L.fehler = "Lager antwortet nicht: " .. tostring(err)
    else
      L.fehler = nil
      table.sort(items, function(a, b)
        local ca, cb = tonumber(a.count) or 0, tonumber(b.count) or 0
        if ca ~= cb then return ca > cb end
        return anzeigeName(a) < anzeigeName(b)
      end)
      L.alle = items
      L.belegt, L.max = rufe("getUsedItemStorage"), rufe("getMaxItemStorage")
    end
  end
  filtern()
end

-- ================= Anzeige =================
local zeilen = {}

local function zeichne()
  ui.groesse()
  ui.leeren()
  local kopf = "Lager" .. (L.system and (" (" .. L.system .. ")") or "")
  if type(L.belegt) == "number" and type(L.max) == "number" and L.max > 0 then
    kopf = kopf .. ("  %d%% belegt"):format(math.floor(L.belegt / L.max * 100))
  end
  ui.leiste(kopf)
  ui.zeile(2, " Suche: " .. L.suche, F.feldText, F.feld)
  zeilen = {}
  if L.fehler then
    ui.schreibe(2, 4, L.fehler:sub(1, ui.W - 2), F.fehler, F.hinter)
  elseif #L.liste == 0 then
    ui.schreibe(2, 4, L.suche == "" and "Lager ist leer" or "Nichts gefunden", F.grau, F.hinter)
  end
  local sichtbar = ui.H - 4
  if L.wahl - L.oben > sichtbar then L.oben = L.wahl - sichtbar end
  if L.wahl <= L.oben then L.oben = L.wahl - 1 end
  for i = 1, sichtbar do
    local n = L.oben + i
    local a = L.liste[n]
    if not a then break end
    local y = 3 + i
    local text = ("%7s %s %s"):format(zahl(tonumber(a.count) or 0), a.isCraftable and "+" or " ", anzeigeName(a))
    if n == L.wahl then ui.zeile(y, text, F.auswahlTxt, F.auswahl) else ui.zeile(y, text, F.text, F.hinter) end
    zeilen[y] = n
  end
  ui.fuss(L.meldung or ("Tippen=suchen  Enter=Aktionen  Strg+T=Ende"))
  -- Cursor ans Suchfeld, damit man sieht, wohin getippt wird
  term.setCursorPos(math.min(ui.W, 10 + #L.suche), 2)
  ui.farbe(F.feldText, F.feld)
  term.setCursorBlink(true)
end

-- ================= Aktionen =================
local RICHTUNGEN = {
  { "up", "oben an der Bridge" }, { "down", "unten an der Bridge" },
  { "north", "Norden der Bridge" }, { "south", "Sueden der Bridge" },
  { "east", "Osten der Bridge" }, { "west", "Westen der Bridge" },
}

local function waehleAusgabe()
  local ziele, eintraege = {}, {}
  for _, n in ipairs(peripheral.getNames()) do
    if n ~= L.bridge and peripheral.hasType(n, "inventory") then
      ziele[#ziele + 1] = n
      eintraege[#eintraege + 1] = "Kiste " .. n
    end
  end
  for _, r in ipairs(RICHTUNGEN) do
    ziele[#ziele + 1] = r[1]
    eintraege[#eintraege + 1] = r[2]
  end
  L.seite = "ausgabe"
  L.ziele = eintraege
  local w = ui.auswahl("Ausgabe-Kiste waehlen", eintraege, "Enter=waehlen  Ruecktaste=abbrechen")
  if type(w) ~= "number" then return nil end
  cfg.ausgabe = ziele[w]
  speichereCfg()
  return cfg.ausgabe
end

local function menge(frage, vorgabe)
  ui.leeren()
  ui.leiste(frage)
  local n = tonumber(ui.eingabe("Menge:", tostring(vorgabe), 3) or "")
  if n and n >= 1 then return math.floor(n) end
end

local function auslagern(a)
  local ziel = cfg.ausgabe or waehleAusgabe()
  if not ziel then return end
  local n = menge("Auslagern: " .. anzeigeName(a), math.max(1, math.min(64, tonumber(a.count) or 1)))
  if not n then return end
  local raus, err = rufe("exportItem", { name = a.name, fingerprint = a.fingerprint, count = n }, ziel)
  if type(raus) == "number" and raus > 0 then
    L.meldung = raus .. " x " .. anzeigeName(a) .. " ausgelagert"
  else
    L.meldung = "Nichts ausgelagert: " .. tostring(err or "Ausgabe voll oder nicht erreichbar")
  end
end

local function herstellen(a)
  local n = menge("Herstellen: " .. anzeigeName(a), 1)
  if not n then return end
  local auftrag, err = rufe("craftItem", { name = a.name, fingerprint = a.fingerprint, count = n })
  if auftrag then
    L.meldung = "Auftrag: " .. n .. " x " .. anzeigeName(a)
  else
    L.meldung = "Nicht herstellbar: " .. tostring(err or "keine Vorlage oder CPU frei")
  end
end

local function aktionen(a)
  local optionen = { "Auslagern" }
  if a.isCraftable then optionen[#optionen + 1] = "Herstellen" end
  optionen[#optionen + 1] = "Ausgabe-Kiste waehlen"
  optionen[#optionen + 1] = "Zurueck"
  L.seite = "aktionen"
  L.optionen = optionen
  term.setCursorBlink(false)
  local w = ui.auswahl(anzeigeName(a) .. " (" .. zahl(tonumber(a.count) or 0) .. ")", optionen,
    "Enter=waehlen  Ruecktaste=zurueck")
  local o = type(w) == "number" and optionen[w] or "Zurueck"
  if o == "Auslagern" then auslagern(a)
  elseif o == "Herstellen" then herstellen(a)
  elseif o == "Ausgabe-Kiste waehlen" then
    if waehleAusgabe() then L.meldung = "Ausgabe: " .. cfg.ausgabe end
  end
end

-- ================= Hauptschleife =================
local function hauptschleife()
  laden()
  zeichne()
  local takt = os.startTimer(TAKT)
  while true do
    local e, a, b, c = os.pullEventRaw()
    local gewaehlt
    if e == "terminate" then return
    elseif e == "timer" and a == takt then
      laden(); zeichne(); takt = os.startTimer(TAKT)
    elseif e == "char" then
      L.suche = L.suche .. a; L.wahl, L.oben, L.meldung = 1, 0, nil
      filtern(); zeichne()
    elseif e == "key" then
      if a == keys.backspace then
        L.suche = L.suche:sub(1, -2); L.wahl, L.oben = 1, 0
        filtern(); zeichne()
      elseif a == keys.up then L.wahl = math.max(1, L.wahl - 1); zeichne()
      elseif a == keys.down then L.wahl = math.min(math.max(1, #L.liste), L.wahl + 1); zeichne()
      elseif a == keys.enter or a == keys.numPadEnter then gewaehlt = L.liste[L.wahl] end
    elseif e == "mouse_scroll" then
      L.wahl = math.max(1, math.min(math.max(1, #L.liste), L.wahl + a)); zeichne()
    elseif e == "mouse_click" and zeilen[c] then
      L.wahl = zeilen[c]; gewaehlt = L.liste[L.wahl]
    elseif e == "peripheral" or e == "peripheral_detach" or e == "term_resize" then
      laden(); zeichne()
    end
    if gewaehlt then
      L.meldung = nil
      local ok, err = pcall(aktionen, gewaehlt)
      if not ok and err ~= "Terminated" then L.meldung = "Fehler: " .. tostring(err) end
      L.seite = "start"
      laden(); zeichne(); takt = os.startTimer(TAKT)
    end
  end
end

hauptschleife()
term.setCursorBlink(false)
ui.leeren()
term.setCursorPos(1, 1)
print("Lager beendet.")
