-- fackeln.lua - Licht-Turtle (Version 1)
-- CC: Tweaked, Minecraft 1.21.1; optional Advanced Peripherals 0.8
--
-- Was sie kann:
--   * Leuchtet ein Gebiet so aus, dass dort keine Monster mehr spawnen:
--     sie sucht die dunklen Stellen und setzt moeglichst wenige Fackeln
--     (oder Laternen).
--   * Erkundet das Gebiet selbst: mit Geo Scanner schnell, ohne Scanner
--     tastet sie sich mit inspect() ueber den Boden.
--   * Rechnet das Blocklicht aus (Fackeln, Laternen, Lava, Glowstone ...).
--     Mit Environment Detector misst sie unterwegs das echte Licht und
--     nimmt es als Grundlage dazu.
--   * Verteilt die Lichter optimiert: auf freier Flaeche im Rautengitter
--     (eine Fackel je 365 Bloecke), in Raeumen und Hoehlen per
--     Mengenueberdeckung mit Nachbesserung.
--   * Baut nie etwas ab und faehrt nie in Bloecke - auch nicht in Gras.
--   * Tankt und holt Nachschub aus Truhen am Start, kommt immer heim.
--   * Neustart-fest: nach Chunk-Entladen oder Neustart geht es weiter.
--
-- Aufrufe:
--   fackeln flaeche <breite> <laenge> [optionen]  Rechteck ab der Turtle
--   fackeln hoehle <radius> [optionen]            alles im Umkreis
--   fackeln plan flaeche ... / plan hoehle ...    nur erkunden + rechnen
--   fackeln setzen [ja]                           gespeicherten Plan setzen
--   fackeln                                       Auftrag fortsetzen
--   fackeln heim | status | abbrechen | zuhause | hilfe
--   breite = nach rechts, laenge = nach vorn (die Turtle steht in der Ecke)
--
-- Optionen:
--   ziel=N      Mindest-Blocklicht an jeder Spawnstelle (Standard 1;
--               im Nether 8, erkennt sie mit Environment Detector selbst)
--   licht=fackel|laterne|seelenfackel|seelenlaterne   (Standard fackel)
--   hoehe=N     so weit ueber/unter dem Start wird gesucht (Standard 3)
--   ersetzen    Gras, Blumen, Schnee duerfen durch Licht ersetzt werden
--   messen=aus  Environment Detector nicht benutzen
--   ja          ohne Rueckfrage loslegen
--
-- Aufbau (von oben):
--   [Truhe][Turtle ->] . . . . .   <- Gebiet: ab der Turtle <laenge> nach
--                      . . . . .      vorn und <breite> nach rechts
--   Truhen mit Fackeln und Kohle direkt neben, ueber oder unter dem Start.
--   Optional als Upgrade: Geo Scanner und/oder Environment Detector.
--
-- Hintergrund und Grenzen: docs/fackeln.md

local args = { ... }

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end
local K = require("fackeln_kern")
local KL, N6, DK = K.KL, K.N6, K.DK
local B, BB = K.B, K.BB

-- ================= Einstellungen =================
local VERZ           = "/var/fackeln"
local D_AUFTRAG      = VERZ .. "/auftrag"
local D_POS          = VERZ .. "/pos"
local D_KARTE        = VERZ .. "/karte"
local D_SPUR         = VERZ .. "/spur"
local D_MESS         = VERZ .. "/messung"
local D_PLAN         = VERZ .. "/plan"
local D_BERICHT      = VERZ .. "/bericht.txt"
local AUTOSTART      = "/startup/60_fackeln.lua"

local RESERVE        = 20    -- Sprit-Puffer zusaetzlich zum Heimweg
local TANK_ZIEL      = 1000  -- so voll tankt sie am Start
local SCAN_RADIUS    = 8     -- Geo Scanner: bis 8 kostenlos
local MAX_RUNDEN     = 4     -- Nachbesserungen nach misslungenen Lichtern
local STANDARD_HOEHE = 3
local MAX_GROESSE    = 64
local MAX_RADIUS     = 24
local KARTE_ALLE     = 100   -- Karte nach so vielen Aenderungen sichern
local GEDULD         = 5     -- Versuche, wenn ein Tier im Weg steht

local T = turtle
local HOME = K.schluessel(0, 0, 0)

-- ================= Zustand =================
local pos = { x = 0, y = 0, z = 0, f = 0 }
local A                     -- Auftrag (wird gespeichert)
local LICHT                 -- Eintrag aus K.LICHTER
local welt = {}             -- Karte: Schluessel -> Blockklasse
local mess = {}             -- gemessenes Blocklicht (Kopfzelle -> Wert)
local messEnde = {}         -- Messungen auf dem Heimweg (nach dem Setzen)
local gesperrt = {}         -- dauerhaft: Schutzgebiet, Weltgrenze
local stau = {}             -- vorlaeufig: Tier oder Spieler im Weg
local sperre = setmetatable({}, { __index = function(_, k) return gesperrt[k] or stau[k] end })
local bereich, wissen       -- Arbeitsbereich und Bereich + 1 Block
local aenderungen, luftZahl = 0, 0
local detektor, scanner
local scannerOk = true

-- ================= Dateien =================
local MARKE = "\n#ende\n"
local verzDa = false

local function verzeichnis()
  if not verzDa then
    if not fs.exists(VERZ) then fs.makeDir(VERZ) end
    verzDa = true
  end
end

local function schreibe(pfad, text)
  verzeichnis()
  local neu = pfad .. ".neu"
  local f = fs.open(neu, "w")
  f.write(text .. MARKE)
  f.close()
  if fs.exists(pfad) then fs.delete(pfad) end
  fs.move(neu, pfad)
end

-- liest nur vollstaendig geschriebene Dateien (mit Endmarke)
local function lies(pfad)
  for _, p in ipairs({ pfad .. ".neu", pfad }) do
    if fs.exists(p) then
      local f = fs.open(p, "r")
      local t = f and f.readAll()
      if f then f.close() end
      if t and #t >= #MARKE and t:sub(-#MARKE) == MARKE then
        return t:sub(1, -#MARKE - 1)
      end
    end
  end
end

local function loesche(pfad)
  for _, p in ipairs({ pfad, pfad .. ".neu" }) do
    if fs.exists(p) then fs.delete(p) end
  end
end

local function auftragSpeichern()
  schreibe(D_AUFTRAG, textutils.serialize(A))
end

local function auftragLaden()
  local t = lies(D_AUFTRAG)
  if not t then return nil end
  local ok, a = pcall(textutils.unserialize, t)
  if ok and type(a) == "table" then return a end
end

local function planSpeichern(plan)
  schreibe(D_PLAN, textutils.serialize(plan))
end

local function planLaden()
  local t = lies(D_PLAN)
  if not t then return nil end
  local ok, p = pcall(textutils.unserialize, t)
  if ok and type(p) == "table" then return p end
end

-- Position: wird vor und nach jedem Schritt geschrieben, also sparsam.
-- Zwei Dateien im Wechsel (pos, pos.neu), je mit laufender Nummer und
-- Endmarke: ist eine nicht vollstaendig, gilt die andere. Ein Oeffnen je
-- Speichern statt Schreiben, Loeschen und Umbenennen.
local posNr

local function posLesen()
  local best, bestNr
  for _, p in ipairs({ D_POS, D_POS .. ".neu" }) do
    if fs.exists(p) then
      local f = fs.open(p, "r")
      local t = f and f.readAll()
      if f then f.close() end
      if t and #t >= #MARKE and t:sub(-#MARKE) == MARKE then
        local nr, rest = t:sub(1, -#MARKE - 1):match("^#(%d+) (.*)$")
        nr = tonumber(nr)
        if nr and (not bestNr or nr > bestNr) then best, bestNr = rest, nr end
      end
    end
  end
  return best, bestNr
end

local function posSchreiben(text)
  if not posNr then
    local _, nr = posLesen()
    posNr = nr or 0
  end
  posNr = posNr + 1
  verzeichnis()
  local f = fs.open((posNr % 2 == 0) and D_POS or (D_POS .. ".neu"), "w")
  f.write("#" .. posNr .. " " .. text .. MARKE)
  f.close()
end

-- Journal der Kartenaenderungen: gepuffert, geschrieben vor jedem
-- Positions-Speichern (also vor jeder Fahrt und Drehung) und nach dem
-- Setzen eines Lichts. Geht bei einem Absturz ein Rest verloren, sind die
-- Zellen nur wieder unbekannt.
local journalPuffer = {}

local function journalSchreiben()
  if #journalPuffer == 0 then return end
  verzeichnis()
  local f = fs.open(D_SPUR, "a")
  if f then
    f.write(table.concat(journalPuffer, "\n") .. "\n")
    f.close()
  end
  journalPuffer = {}
end

local function posSpeichern(extra)
  journalSchreiben()
  posSchreiben(string.format("%d %d %d %d", pos.x, pos.y, pos.z, pos.f)
    .. (extra and (" " .. extra) or ""))
end

local function autostartAn()
  if fs.exists("/startup") and not fs.isDir("/startup") then
    print("Hinweis: /startup ist eine Datei - kein Autostart.")
    return
  end
  if not fs.exists("/startup") then fs.makeDir("/startup") end
  local prog = "fackeln"
  if shell and shell.getRunningProgram then prog = "/" .. shell.getRunningProgram() end
  local f = fs.open(AUTOSTART, "w")
  f.write("-- von fackeln angelegt: angefangenen Auftrag fortsetzen\n")
  f.write("shell.run(" .. string.format("%q", prog) .. ", \"weiter\")\n")
  f.close()
end

local function autostartAus()
  if fs.exists(AUTOSTART) then fs.delete(AUTOSTART) end
end

-- ================= Karte =================
local function hier() return K.schluessel(pos.x, pos.y, pos.z) end
local function drin(k) return K.imBereichK(bereich, k) end
local function nahe(k) return K.imBereichK(wissen, k) end

local function erweitert(b)
  local w = { x1 = b.x1 - 1, x2 = b.x2 + 1, y1 = b.y1 - 1, y2 = b.y2 + 1, z1 = b.z1 - 1, z2 = b.z2 + 1 }
  if b.r2 then
    local r = math.sqrt(b.r2) + 1.5
    w.r2 = r * r
  end
  return w
end

-- Journal: jede Aenderung seit der letzten Sicherung (fuer den Neustart).
-- Zeilen "S <zelle> <klasse>", "L <zelle>" (Luft), "M <zelle> <licht>".
local function journal(zeile)
  journalPuffer[#journalPuffer + 1] = zeile
end

-- still = true: nicht ins Journal (beim Laden, bei ganzen Scans)
local function merke(k, id, still)
  local alt = welt[k]
  if alt == id then return end
  if alt and KL[alt].luft then luftZahl = luftZahl - 1 end
  if KL[id].luft then luftZahl = luftZahl + 1 end
  welt[k] = id
  aenderungen = aenderungen + 1
  if not still then journal("S " .. tostring(k) .. " " .. KL[id].sig) end
end

local function karteSpeichern()
  schreibe(D_KARTE, K.karteText(welt))
  local t = {}
  for k, v in pairs(mess) do t[#t + 1] = tostring(k) .. " " .. tostring(v) end
  schreibe(D_MESS, table.concat(t, "\n"))
  loesche(D_SPUR)
  journalPuffer = {}   -- steckt schon in der Karte
  aenderungen = 0
end

local function sichern()
  if aenderungen >= KARTE_ALLE then karteSpeichern() end
end

-- Zellen, in denen die Turtle war (sind Luft)
local function spur(k)
  journal("L " .. tostring(k))
end

local function karteLaden()
  welt, luftZahl = {}, 0
  local t = lies(D_KARTE)
  if t then welt = K.karteLesen(t) or {} end
  for _, id in pairs(welt) do
    if KL[id].luft then luftZahl = luftZahl + 1 end
  end
  mess = {}
  local m = lies(D_MESS)
  if m then
    for k, v in m:gmatch("(%d+) (%d+)") do mess[tonumber(k)] = tonumber(v) end
  end
  if fs.exists(D_SPUR) then
    local f = fs.open(D_SPUR, "r")
    local inhalt = f and f.readAll() or ""
    if f then f.close() end
    -- nur vollstaendige Zeilen, in der geschriebenen Reihenfolge
    for zeile in inhalt:gmatch("([^\n]*)\n") do
      local art, k, rest = zeile:match("^(%a) (%d+)%s*(%S*)$")
      k = tonumber(k)
      if art == "L" and k then
        merke(k, K.LUFT, true)
      elseif art == "S" and k then
        local id = K.klasseAusSig(rest)
        if id then merke(k, id, true) end
      elseif art == "M" and k and tonumber(rest) then
        mess[k] = tonumber(rest)
      end
    end
  end
end

-- ================= Peripherie =================
local function findePeripherie()
  detektor, scanner = nil, nil
  for _, s in ipairs({ "left", "right" }) do
    if peripheral.hasType(s, "environment_detector") or peripheral.hasType(s, "environmentDetector") then
      detektor = s
    end
    if peripheral.hasType(s, "geo_scanner") or peripheral.hasType(s, "geoScanner") then
      scanner = s
    end
  end
  if A and A.messen == false then detektor = nil end
end

-- ================= Sehen und Messen =================
local function nachbar(r)
  if r == "hoch" then return hier() + B end
  if r == "runter" then return hier() - B end
  return hier() + DK[pos.f]
end

local function klasseVon(ok, d)
  if ok and type(d) == "table" and d.name then return K.klasse(d.name, d.state, d.tags) end
  return K.LUFT
end

local function inspiziere(r)
  local ok, d
  if r == "hoch" then ok, d = T.inspectUp()
  elseif r == "runter" then ok, d = T.inspectDown()
  else ok, d = T.inspect() end
  local id = klasseVon(ok, d)
  merke(nachbar(r), id)
  A.blicke = (A.blicke or 0) + 1
  return id
end

-- Blocklicht in der Zelle UEBER der Turtle (so misst der Detector)
local function messe()
  if not detektor then return end
  local kopf = hier() + B
  if welt[kopf] == nil then inspiziere("hoch") end
  if not KL[welt[kopf]].durch then return end
  local ok, v = pcall(peripheral.call, detektor, "getBlockLightLevel")
  if ok and type(v) == "number" then
    if mess[kopf] ~= v then journal("M " .. tostring(kopf) .. " " .. tostring(v)) end
    mess[kopf] = v
    if A.phase == "heim" then messEnde[kopf] = v end
    A.messungen = (A.messungen or 0) + 1
  end
end

-- ================= Bewegung =================
local function sprit()
  local l = T.getFuelLevel()
  if l == "unlimited" then return math.huge end
  return l
end

local function drehe(rechts)
  local nach = (pos.f + (rechts and 1 or 3)) % 4
  posSpeichern("d " .. nach)
  local ok
  if rechts then ok = T.turnRight() else ok = T.turnLeft() end
  if ok then pos.f = nach end
  posSpeichern()
  return ok
end

local function schaue(f)
  local diff = (f - pos.f) % 4
  if diff == 1 then drehe(true)
  elseif diff == 2 then drehe(true); drehe(true)
  elseif diff == 3 then drehe(false) end
  return pos.f == f
end

local function richtungZu(dx, dz)
  for f = 0, 3 do
    if K.DX[f] == dx and K.DZ[f] == dz then return f end
  end
end

-- Ein Schritt in eine Nachbarzelle. Vorher nachsehen: nur in Luft, nie in
-- Gras, Wasser oder sonst etwas (die Turtle wuerde es zerstoeren).
local function schritt(ziel)
  local x, y, z = K.koord(ziel)
  local r
  if x == pos.x and z == pos.z and y == pos.y + 1 then r = "hoch"
  elseif x == pos.x and z == pos.z and y == pos.y - 1 then r = "runter"
  else
    local f = (y == pos.y) and richtungZu(x - pos.x, z - pos.z)
    if not f then return false, "kein Nachbar" end
    schaue(f)
    r = "vor"
  end
  if not KL[inspiziere(r)].luft then return false, "belegt" end
  posSpeichern("m " .. r .. " " .. tostring(T.getFuelLevel()))
  local ok, err
  if r == "hoch" then ok, err = T.up()
  elseif r == "runter" then ok, err = T.down()
  else ok, err = T.forward() end
  if ok then pos.x, pos.y, pos.z = x, y, z end
  posSpeichern()
  if ok then
    spur(ziel)
    A.schritte = (A.schritte or 0) + 1
    messe()
  end
  return ok, err
end

local function schrittGeduldig(ziel)
  for _ = 1, GEDULD do
    local ok, err = schritt(ziel)
    if ok then return true end
    err = tostring(err)
    if err == "belegt" or err == "kein Nachbar" then return false, err end
    if err:find("fuel") then return false, "sprit" end
    if err:find("protected") or err:find("Too ") or err:find("world") or err:find("border") then
      gesperrt[ziel] = true
      return false, err
    end
    sleep(1)   -- "Movement obstructed": vermutlich ein Tier oder Spieler
  end
  stau[ziel] = true
  return false, "blockiert"
end

-- Faehrt ueber bekannte Luft zu Zelle ziel; plant bei Hindernissen neu.
local function fahreZu(ziel)
  for _ = 1, 10 do
    local start = hier()
    if start == ziel then return true end
    local dist, vor = K.wege(welt, start, sperre, nil, bereich)
    if not dist[ziel] then return false, "kein Weg" end
    for _, k in ipairs(K.pfad(vor, start, ziel)) do
      local ok, err = schrittGeduldig(k)
      if not ok then
        if err == "sprit" then return false, err end
        break
      end
    end
    sichern()
  end
  if hier() == ziel then return true end
  return false, "kein Weg"
end

local function heimDistanzen()
  return K.wege(welt, HOME, sperre, nil, bereich)
end

-- Reicht der Sprit fuer w Schritte bis 'ziel' und von dort heim?
local function spritReicht(w, ziel)
  local s = sprit()
  if s == math.huge then return true end
  if s >= w + luftZahl + RESERVE then return true end   -- schneller Test
  local h = heimDistanzen()[ziel] or luftZahl
  return s >= w + h + RESERVE
end

local function heim()
  if hier() ~= HOME then
    local ok, err = fahreZu(HOME)
    if not ok then return false, err end
  end
  schaue(0)
  return true
end

-- ================= Nachschub (nur am Start) =================
local function freierSlot()
  for s = 1, 16 do
    if T.getItemCount(s) == 0 then return s end
  end
end

local function istBrennstoff(name)
  return (name:find("coal") ~= nil and name:find("ore") == nil)
    or name == "minecraft:lava_bucket" or name == "minecraft:blaze_rod"
end

local function zaehleLicht()
  local n = 0
  for s = 1, 16 do
    local d = T.getItemDetail(s)
    if d and d.name == LICHT.item then n = n + d.count end
  end
  return n
end

local function waehleLicht()
  for s = 1, 16 do
    local d = T.getItemDetail(s)
    if d and d.name == LICHT.item then
      T.select(s)
      return true
    end
  end
  return false
end

local function tankeInventar(ziel)
  for s = 1, 16 do
    if sprit() >= ziel then break end
    local d = T.getItemDetail(s)
    if d and istBrennstoff(d.name) then
      T.select(s)
      while sprit() < ziel and T.getItemCount(s) > 0 do
        if not T.refuel(1) then break end
      end
    end
  end
  T.select(1)
end

local SAUG = { front = "suck", top = "suckUp", bottom = "suckDown" }
local ABLEG = { front = "drop", top = "dropUp", bottom = "dropDown" }

-- Holt passende Items aus der Truhe auf 'seite' (front/top/bottom).
-- suck() greift immer den ersten belegten Slot, darum erst umsortieren.
local function holeAusTruhe(seite, passt, genug)
  for _ = 1, 16 do
    if genug() then return end
    local ok, inhalt = pcall(peripheral.call, seite, "list")
    if not ok or type(inhalt) ~= "table" then return end
    local slot
    for i, it in pairs(inhalt) do
      if passt(it.name) and (not slot or i < slot) then slot = i end
    end
    if not slot then return end
    if slot ~= 1 then
      if inhalt[1] then
        local okG, groesse = pcall(peripheral.call, seite, "size")
        local frei
        if okG and groesse then
          for i = 2, groesse do
            if not inhalt[i] then frei = i; break end
          end
        end
        if not frei then return end
        pcall(peripheral.call, seite, "pushItems", seite, 1, 64, frei)
      end
      pcall(peripheral.call, seite, "pushItems", seite, slot, 64, 1)
    end
    local s = freierSlot()
    if not s then return end
    T.select(s)
    if not T[SAUG[seite]]() then return end
    local d = T.getItemDetail(s)
    if d and not passt(d.name) then
      T[ABLEG[seite]]()
      return
    end
  end
end

-- Alle Truhen am Start (unten, oben, vier Seiten) abklappern.
local function truhenAmStart(aktion)
  schaue(0)
  for _, s in ipairs({ "bottom", "top" }) do
    if peripheral.hasType(s, "inventory") then aktion(s) end
  end
  local seiten = { [0] = "front", "right", "back", "left" }
  local mit = {}
  for f = 0, 3 do
    local s = seiten[f]
    -- links/rechts kann ein Upgrade die Truhe verdecken: dann hindrehen
    if peripheral.hasType(s, "inventory")
      or ((s == "left" or s == "right") and peripheral.isPresent(s)) then
      mit[#mit + 1] = f
    end
  end
  for _, f in ipairs(mit) do
    schaue(f)
    if peripheral.hasType("front", "inventory") then aktion("front") end
  end
  schaue(0)
end

local function versorgen(spritZiel, lichtZiel)
  tankeInventar(spritZiel)
  local function satt() return sprit() >= spritZiel end
  local function lichtGenug() return zaehleLicht() >= lichtZiel or freierSlot() == nil end
  if satt() and lichtGenug() then return end
  truhenAmStart(function(seite)
    if not satt() then
      holeAusTruhe(seite, istBrennstoff, function()
        tankeInventar(spritZiel)
        return satt()
      end)
    end
    if not lichtGenug() then
      holeAusTruhe(seite, function(n) return n == LICHT.item end, lichtGenug)
    end
  end)
  tankeInventar(spritZiel)
  T.select(1)
end

-- Inhalt der Truhen am Start zaehlen (ohne sich zu drehen)
local function vorratAmStart(passt)
  local n = 0
  for _, s in ipairs({ "bottom", "top", "front", "back", "left", "right" }) do
    if peripheral.hasType(s, "inventory") then
      local ok, inhalt = pcall(peripheral.call, s, "list")
      if ok and type(inhalt) == "table" then
        for _, it in pairs(inhalt) do
          if passt(it.name) then n = n + (it.count or 0) end
        end
      end
    end
  end
  return n
end

local function warteAufNachschub(text)
  print(text)
  print("(Taste q: aufhoeren, Bericht schreiben)")
  local t = os.startTimer(30)
  while true do
    local e, p = os.pullEvent()
    if e == "turtle_inventory" then return true end
    if e == "timer" and p == t then return true end
    if e == "char" and (p == "q" or p == "Q") then return false end
  end
end

-- ================= Erkunden =================
local function istLauf(k)   -- Luft mit etwas darunter: hier steht man
  local u = welt[k - B]
  return u ~= nil and not KL[u].luft
end

-- Was ist von Zelle c aus noch nachzusehen? (ohne Scanner)
--   runter: Boden unbekannt
--   hoch:   Kopfzelle ueber einer Bodenzelle
--   Seiten: Nachbarn einer Bodenzelle; eine Zelle hoeher nur ueber Stufen
local function offeneBlicke(c)
  local liste = {}
  if welt[c - B] == nil and nahe(c - B) then liste[#liste + 1] = "runter" end
  local lauf = istLauf(c)
  if lauf and welt[c + B] == nil and nahe(c + B) then liste[#liste + 1] = "hoch" end
  local w = c - B
  local klettern = not lauf and welt[w] ~= nil and KL[welt[w]].luft and istLauf(w)
  if lauf or klettern then
    for f = 0, 3 do
      local n = c + DK[f]
      if welt[n] == nil and nahe(n) then
        if lauf then
          liste[#liste + 1] = f
        else
          local stufe = welt[w + DK[f]]
          if stufe and not KL[stufe].luft then liste[#liste + 1] = f end
        end
      end
    end
  end
  return liste
end

local function scanGrenze(k)   -- (mit Scanner) grenzt an Unbekanntes?
  for j = 1, 6 do
    local m = k + N6[j]
    if welt[m] == nil and nahe(m) then return true end
  end
  return false
end

local function drehKosten(von, nach)
  local d = (nach - von) % 4
  if d == 0 then return 0 end
  return (d == 2) and 2 or 1
end

local function schaueUm(blicke)
  local seiten = {}
  for _, r in ipairs(blicke) do
    if r == "runter" or r == "hoch" then inspiziere(r) else seiten[#seiten + 1] = r end
  end
  while #seiten > 0 do
    local bi, bk = 1, 9
    for i, f in ipairs(seiten) do
      local c = drehKosten(pos.f, f)
      if c < bk then bi, bk = i, c end
    end
    local f = table.remove(seiten, bi)
    if welt[hier() + DK[f]] == nil then
      schaue(f)
      inspiziere("vor")
    end
  end
end

local ABS = { [0] = { 0, -1 }, { 1, 0 }, { 0, 1 }, { -1, 0 } }   -- N, O, S, W

local function runde(v)
  v = tonumber(v)
  if not v then return nil end
  return math.floor(v + 0.5)
end

local function scanne(radius)
  local daten, err
  for _ = 1, 40 do
    local ok, a, b = pcall(peripheral.call, scanner, "scanBlocks", radius)
    if not ok then return nil, tostring(a) end
    daten, err = a, b
    if type(daten) == "table" then return daten end
    if err and tostring(err):find("cooldown") then sleep(0.25) else break end
  end
  return nil, tostring(err)
end

-- absolute Blickrichtung (0 = Norden ... 3 = Westen) aus Scan-Daten
local function absoluteRichtung(daten)
  for _, b in ipairs(daten) do
    local x, z, f, r = runde(b.x), runde(b.z), runde(b.f), runde(b.r)
    if x and z and f and r and (x ~= 0 or z ~= 0) then
      for a = 0, 3 do
        local v, rr = ABS[a], ABS[(a + 1) % 4]
        if v[1] * x + v[2] * z == f and rr[1] * x + rr[2] * z == r then return a end
      end
    end
  end
end

-- Scan-Eintrag -> Schluessel (f/r/u sind relativ zur Blickrichtung)
local function scanSchluessel(h, b)
  local vf, vr, vu = runde(b.f), runde(b.r), runde(b.u)
  if not (vf and vr and vu) then return nil end
  local fx, fz = K.DX[pos.f], K.DZ[pos.f]
  local rx, rz = K.DX[(pos.f + 1) % 4], K.DZ[(pos.f + 1) % 4]
  return h + (vf * fx + vr * rx) * BB + vu * B + (vf * fz + vr * rz), (vf == 0 and vr == 0 and vu == 0)
end

local function scanneHier()
  local daten, err = scanne(SCAN_RADIUS)
  if not daten then return false, err end
  local h = hier()
  local fest = {}
  for _, b in ipairs(daten) do
    local k, selbst = scanSchluessel(h, b)
    if not k then return false, "Scanner liefert keine f/r/u-Werte" end
    if not selbst then fest[k] = K.klasse(b.name, b.state, b.tags) end
  end
  if A.richtung0 == nil then
    local a = absoluteRichtung(daten)
    if a then
      A.richtung0 = (a - pos.f) % 4
      auftragSpeichern()
    end
  end
  local r = SCAN_RADIUS
  for dx = -r, r do
    for dy = -r, r do
      local basis = h + dx * BB + dy * B
      for dz = -r, r do
        local k = basis + dz
        if nahe(k) then merke(k, fest[k] or K.LUFT, true) end
      end
    end
    K.atme(300)
  end
  merke(h, K.LUFT, true)
  A.scans = (A.scans or 0) + 1
  karteSpeichern()
  return true
end

-- Blickrichtung je Nachbar in K.N6 (+x, -x, +z, -z)
local RICHT_N6 = { 0, 2, 1, 3 }

-- Naechste Zelle mit Arbeit suchen (Breitensuche, Drehungen mitgezaehlt)
local function naechsteArbeit(mitScan, auslassen)
  local start = hier()
  local dist, vor, richt = { [start] = 0 }, {}, { [start] = pos.f }
  local q, kopf = { start }, 1
  local best, bestKosten, bestBlicke, grenze
  while kopf <= #q do
    local k = q[kopf]
    kopf = kopf + 1
    local d = dist[k]
    if grenze and d > grenze then break end
    if not auslassen[k] then
      local kosten, blicke
      if mitScan then
        if scanGrenze(k) then kosten = d end
      else
        local b = offeneBlicke(k)
        if #b > 0 then
          local dk = 0
          for _, r in ipairs(b) do
            if type(r) == "number" then
              local c = drehKosten(richt[k], r)
              if dk == 0 or c < dk then dk = c end
            end
          end
          kosten, blicke = d * 1.2 + dk, b
        end
      end
      if kosten and (not bestKosten or kosten < bestKosten) then
        best, bestKosten, bestBlicke = k, kosten, blicke
        if not grenze then grenze = d + 2 end
      end
    end
    for j = 1, 6 do
      local m = k + N6[j]
      if dist[m] == nil then
        local id = welt[m]
        if id and KL[id].luft and not sperre[m] and drin(m) then
          dist[m] = d + 1
          vor[m] = k
          richt[m] = RICHT_N6[j] or richt[k]
          q[#q + 1] = m
        end
      end
    end
    if kopf % 1000 == 0 then K.atme(1000) end
  end
  return best, bestBlicke, dist, vor
end

local function erkunden()
  print("Erkunde das Gebiet" .. ((scanner and scannerOk) and " (Geo Scanner)" or "") .. " ...")
  local auslassen = {}
  while true do
    local mitScan = scanner ~= nil and scannerOk
    local ziel, blicke, dist, vor = naechsteArbeit(mitScan, auslassen)
    if not ziel then break end
    local start = hier()
    if not spritReicht(dist[ziel], ziel) then
      if start ~= HOME then
        local ok, err = heim()
        if not ok then return false, err end
        versorgen(TANK_ZIEL, 0)
      else
        versorgen(TANK_ZIEL, 0)
        if not spritReicht(dist[ziel], ziel) then
          if sprit() >= TANK_ZIEL then
            auslassen[ziel] = true   -- zu weit weg
          elseif not warteAufNachschub("Zu wenig Sprit (" .. sprit() .. "). Bitte Kohle in die Turtle oder eine Truhe am Start legen.") then
            return false, "sprit"
          end
        end
      end
    else
      for _, k in ipairs(K.pfad(vor, start, ziel)) do
        local ok, err = schrittGeduldig(k)
        if not ok then
          if err == "sprit" then return false, "sprit" end
          break
        end
      end
      if hier() == ziel then
        if mitScan then
          local ok, err = scanneHier()
          if not ok then
            print("Geo Scanner: " .. tostring(err) .. " - taste mich weiter.")
            scannerOk = false
          end
        else
          schaueUm(blicke)
        end
      end
      sichern()
    end
  end
  karteSpeichern()
  auftragSpeichern()
  return true
end

-- ================= Rechnen =================
local function vergleiche(mw)
  local L = K.lichtfeld(welt, nil)
  local v = { gleich = 0, heller = 0, dunkler = 0 }
  for k, m in pairs(mw) do
    local r = L[k] or 0
    if m == r then v.gleich = v.gleich + 1
    elseif m > r then v.heller = v.heller + 1
    else v.dunkler = v.dunkler + 1 end
  end
  return v
end

local function planen()
  local L = K.lichtfeld(welt, (A.messen ~= false) and mess or nil)
  local S = K.spawnstellen(welt, bereich)
  local D = {}
  for _, k in ipairs(S) do
    if (L[k] or 0) < A.ziel then D[#D + 1] = k end
  end
  local dist = heimDistanzen()
  local verboten = { [HOME] = true }
  for k in pairs(A.verboten or {}) do verboten[k] = true end
  local C = K.kandidaten(welt, bereich, LICHT.art, dist, { verboten = verboten, ersetzen = A.ersetzen })
  local R = LICHT.licht - A.ziel
  local cov, covBy = K.abdeckungen(welt, C, D, R, wissen)
  local wahl, info, unab = K.optimiere(D, C, cov, covBy, R, { seed = 7 + (A.runde or 0) })
  local plan = { aufgaben = {}, info = info, stellen = #S, dunkel = #D, unabdeckbar = #unab,
                 kandidaten = #C, runde = A.runde or 0 }
  for _, ci in ipairs(wahl) do
    plan.aufgaben[#plan.aufgaben + 1] = { k = C[ci].k, stellen = C[ci].stellen }
  end
  plan.weg = K.tourLaenge(welt, HOME, plan.aufgaben, sperre, bereich)
  return plan
end

local function zeigePlan(plan)
  local i = plan.info or {}
  print(string.format("Spawnstellen: %d, dunkel: %d", plan.stellen, plan.dunkel))
  print(string.format("Plan: %d %s (Untergrenze %d)", #plan.aufgaben, LICHT.mehrzahl, i.untergrenze or 0))
  if plan.unabdeckbar > 0 then
    print(string.format("Nicht erreichbar: %d Stellen", plan.unabdeckbar))
  end
  print(string.format("Weg ca. %d, Sprit: %s", plan.weg or 0, tostring(T.getFuelLevel())))
end

-- ================= Setzen =================
-- Kommt sie nach dem Setzen bei k von 'stand' noch heim und zu allen
-- restlichen Aufgaben? (eine Fackel kann einen Gang versperren)
local function wegFrei(k, stand, rest)
  local extra = setmetatable({ [k] = true }, { __index = sperre })
  local dist = K.wege(welt, stand, extra, nil, bereich)
  if not dist[HOME] then return false, "heim" end
  for _, a in ipairs(rest) do
    local ok = false
    for _, s in ipairs(a.stellen) do
      if dist[s.k] and s.k ~= k then ok = true; break end
    end
    if not ok then return false, "aufgabe" end
  end
  return true
end

local function setzeEine(a, s)
  local r = "runter"
  if s.art == "vorne" then
    schaue(s.f)
    r = "vor"
  end
  local id = inspiziere(r)
  if KL[id].eigen and KL[id].name == (K.LICHT_BLOCK[LICHT.item] or LICHT.item) then
    return true, "schon da"   -- z. B. nach einem Neustart direkt nach dem Setzen
  end
  if KL[id].eigen and KL[id].name:find("wall_") and LICHT.art == "fackel" then
    return true, "schon da"
  end
  local frei = KL[id].luft or (A.ersetzen and KL[id].ersetzbar and not KL[id].fluessig)
  if not frei then return false, "belegt" end
  if not waehleLicht() then return false, "leer" end
  local ok, err
  if r == "runter" then ok, err = T.placeDown() else ok, err = T.place() end
  if not ok then return false, tostring(err or "Cannot place block here") end
  inspiziere(r)
  journalSchreiben()   -- das neue Licht sofort sichern (Neustart-Abgleich)
  return true
end

local function fehler(k, grund)
  A.verboten[k] = grund
  A.fehl[grund] = (A.fehl[grund] or 0) + 1
  -- Schutzgebiete (Claims, Spawnschutz) sind gross: Nachbarzellen gleich
  -- mit meiden, sonst probiert sie Runde um Runde daneben
  if grund == "schutz" or grund == "geht nicht" then
    for dx = -2, 2 do
      for dy = -1, 1 do
        for dz = -2, 2 do
          local m = k + dx * BB + dy * B + dz
          if not A.verboten[m] then A.verboten[m] = "nahe" end
        end
      end
    end
  end
end

local function naechsteAufgabe(offen)
  local dist = K.wege(welt, hier(), sperre, nil, bereich)
  local bi, bs, bd
  for i, a in ipairs(offen) do
    for _, s in ipairs(a.stellen) do
      local d = dist[s.k]
      if d and (not bd or d < bd) then bi, bs, bd = i, s, d end
    end
  end
  return bi, bs, bd, dist
end

local function setzen(plan)
  local offen = {}
  for _, a in ipairs(plan.aufgaben) do
    if not A.erledigt[a.k] and not A.verboten[a.k] then offen[#offen + 1] = a end
  end
  if #offen > 0 then
    print(string.format("Setze %d %s ...", #offen, LICHT.mehrzahl))
  end
  while #offen > 0 do
    if zaehleLicht() == 0 then
      local ok, err = heim()
      if not ok then return false, err end
      versorgen(TANK_ZIEL, #offen)
      if zaehleLicht() == 0 and not warteAufNachschub("Keine " .. LICHT.mehrzahl
          .. " mehr. Bitte in die Turtle oder eine Truhe am Start legen.") then
        return false, "abgebrochen"
      end
    else
      local i, s, d = naechsteAufgabe(offen)
      if not i then
        for _, a in ipairs(offen) do fehler(a.k, "weg") end
        offen = {}
      elseif not spritReicht(d, s.k) then
        if hier() ~= HOME then
          local ok, err = heim()
          if not ok then return false, err end
          versorgen(TANK_ZIEL, #offen)
        else
          versorgen(TANK_ZIEL, #offen)
          if not spritReicht(d, s.k) then
            if sprit() >= TANK_ZIEL then
              fehler(offen[i].k, "weit")
              table.remove(offen, i)
            elseif not warteAufNachschub("Zu wenig Sprit (" .. sprit()
                .. "). Bitte Kohle in die Turtle oder eine Truhe am Start legen.") then
              return false, "sprit"
            end
          end
        end
      else
        local a = offen[i]
        local rest = {}
        for j, x in ipairs(offen) do
          if j ~= i then rest[#rest + 1] = x end
        end
        -- passende Stelle: von dort muss es nachher weitergehen
        local dist = K.wege(welt, hier(), sperre, nil, bereich)
        local wahl, warum
        local stellen = {}
        for _, st in ipairs(a.stellen) do
          if dist[st.k] then stellen[#stellen + 1] = st end
        end
        table.sort(stellen, function(p, q) return dist[p.k] < dist[q.k] end)
        for _, st in ipairs(stellen) do
          local frei, w = wegFrei(a.k, st.k, rest)
          if frei then wahl = st; break end
          warum = warum or w
        end
        if not wahl then
          if warum == "aufgabe" and #rest > 0 and not a.spaeter then
            a.spaeter = true
            table.remove(offen, i)
            offen[#offen + 1] = a
          else
            fehler(a.k, "sperrt")
            table.remove(offen, i)
          end
        else
          local ok, err = fahreZu(wahl.k)
          if ok then
            local ok2, err2 = setzeEine(a, wahl)
            if ok2 then
              A.erledigt[a.k] = true
              A.gesetzt = (A.gesetzt or 0) + 1
              table.remove(offen, i)
              karteSpeichern()
              auftragSpeichern()
            elseif err2 ~= "leer" then   -- "leer": die Schleife holt Nachschub
              local g = "geht nicht"
              if err2 == "belegt" then g = "belegt"
              elseif tostring(err2):find("protected") then g = "schutz" end
              fehler(a.k, g)
              table.remove(offen, i)
              auftragSpeichern()
            end
          elseif err == "sprit" then
            return false, "sprit"
          else
            a.versuche = (a.versuche or 0) + 1
            if a.versuche > 3 then
              fehler(a.k, "weg")
              table.remove(offen, i)
            end
          end
        end
      end
    end
  end
  return true
end

-- ================= Neustart: wo bin ich? =================
-- Lagen = moegliche Stellungen {x, y, z, f}. Nach einer Fahrt ist die Lage
-- dank Sprit-Trick klar, nach einer Drehung bleiben zwei Moeglichkeiten.
-- Dann tastet die Turtle die Umgebung ab und faehrt notfalls (nur durch
-- Luft) zu einer Stelle, an der sich die Lagen laut Karte unterscheiden.
-- Die Karte bleibt dabei unveraendert.
local REL6 = { { 1, 0, 0 }, { -1, 0, 0 }, { 0, 1, 0 }, { 0, -1, 0 }, { 0, 0, 1 }, { 0, 0, -1 } }
local MAX_SUCHE = 64    -- Probe-Schritte nach einem Neustart

-- Zelle relativ zur Lage c: a vor, b rechts, u hoch
local function relativ(c, a, b, u)
  local f, r = c.f, (c.f + 1) % 4
  return K.schluessel(c.x + a * K.DX[f] + b * K.DX[r], c.y + u, c.z + a * K.DZ[f] + b * K.DZ[r])
end

local function lagenText(kand)
  local t = {}
  for _, c in ipairs(kand) do t[#t + 1] = string.format("%d,%d,%d,%d", c.x, c.y, c.z, c.f) end
  return table.concat(t, ";")
end

local function lagenLesen(text)
  local kand = {}
  for x, y, z, f in (text or ""):gmatch("(%-?%d+),(%-?%d+),(%-?%d+),(%d)") do
    kand[#kand + 1] = { x = tonumber(x), y = tonumber(y), z = tonumber(z), f = tonumber(f) % 4 }
  end
  return kand
end

local function kopie(kand)
  local t = {}
  for i, c in ipairs(kand) do
    local spur = {}
    for j, k in ipairs(c.spur or {}) do spur[j] = k end
    t[i] = { x = c.x, y = c.y, z = c.z, f = c.f, spur = spur }
  end
  return t
end

-- Aktion auf alle Lagen anwenden (r/l drehen, v vor, h hoch, u runter).
-- spur: Zellen, durch die die Turtle in dieser Lage gefahren waere
local function wende(kand, akt)
  for _, c in ipairs(kand) do
    if akt == "r" then c.f = (c.f + 1) % 4
    elseif akt == "l" then c.f = (c.f + 3) % 4
    else
      if akt == "v" then c.x, c.z = c.x + K.DX[c.f], c.z + K.DZ[c.f]
      elseif akt == "h" then c.y = c.y + 1
      elseif akt == "u" then c.y = c.y - 1 end
      c.spur = c.spur or {}
      c.spur[#c.spur + 1] = K.schluessel(c.x, c.y, c.z)
    end
  end
end

-- doppelte und unmoegliche Lagen (in einem festen Block) streichen
local function bereinigen(kand)
  local neu, da = {}, {}
  for _, c in ipairs(kand) do
    local s = c.x .. "," .. c.y .. "," .. c.z .. "," .. c.f
    local w = welt[K.schluessel(c.x, c.y, c.z)]
    if not da[s] and (w == nil or KL[w].luft) then
      da[s] = true
      neu[#neu + 1] = c
    end
  end
  return neu
end

-- nur Lagen behalten, zu denen die Beobachtung id in Richtung (a, b, u) passt
local function filtern(kand, a, b, u, id)
  local neu = {}
  for _, c in ipairs(kand) do
    local w = welt[relativ(c, a, b, u)]
    if w == nil or KL[w].luft == KL[id].luft then neu[#neu + 1] = c end
  end
  return neu
end

-- eine Aktion ausfuehren; vorher Lagen + Sprit sichern (Absturz waehrenddessen)
local function probe(kand, akt)
  local c = kand[1]
  posSchreiben(string.format("%d %d %d %d q %s %s %s", c.x, c.y, c.z, c.f, akt,
    tostring(T.getFuelLevel()), lagenText(kand)))
  local ok, err
  if akt == "r" then ok = T.turnRight()
  elseif akt == "l" then ok = T.turnLeft()
  elseif akt == "v" then ok, err = T.forward()
  elseif akt == "h" then ok, err = T.up()
  else ok, err = T.down() end
  if ok then wende(kand, akt) end
  c = kand[1]
  posSchreiben(string.format("%d %d %d %d q - - %s", c.x, c.y, c.z, c.f, lagenText(kand)))
  if ok and (akt == "v" or akt == "h" or akt == "u") then A.schritte = (A.schritte or 0) + 1 end
  return ok, err
end

-- oben, unten und alle vier Seiten abtasten (dreht dabei rechtsherum)
local function umschauen(kand)
  kand = filtern(kand, 0, 0, 1, klasseVon(T.inspectUp()))
  kand = filtern(kand, 0, 0, -1, klasseVon(T.inspectDown()))
  for i = 0, 3 do
    if #kand <= 1 then return kand end
    kand = filtern(kand, 1, 0, 0, klasseVon(T.inspect()))
    if i < 3 and #kand > 1 then probe(kand, "r") end
  end
  return kand
end

-- Wie gut trennt Zelle X (Ziel, angefahren in Lage P) P von den anderen?
--   2: X oder ein Nachbar ist in beiden Lagen bekannt und verschieden
--   1: ein seitlicher Nachbar ist in einer Lage ein bekannter fester Block
--      (Truhe, Wand), in der anderen unbekannt. Ist die Lage falsch, steht
--      dort meist Luft. Boden und Decke zaehlen hier nicht, die sind fast
--      ueberall gleich und trennen nichts.
--   0: gar nicht
local function trennt(P, kand, X)
  local x, y, z = K.koord(X)
  local dx, dz = x - P.x, z - P.z
  local f, r = P.f, (P.f + 1) % 4
  local a = dx * K.DX[f] + dz * K.DZ[f]
  local b = dx * K.DX[r] + dz * K.DZ[r]
  local u = y - P.y
  local stufe = 0
  for _, Q in ipairs(kand) do
    if Q ~= P then
      local wq = welt[relativ(Q, a, b, u)]
      if wq and not KL[wq].luft then return 2 end
      for j, n in ipairs(REL6) do
        local wp = welt[relativ(P, a + n[1], b + n[2], u + n[3])]
        wq = welt[relativ(Q, a + n[1], b + n[2], u + n[3])]
        if wp and wq then
          if KL[wp].luft ~= KL[wq].luft then return 2 end
        elseif j <= 4 and ((wp and not KL[wp].luft) or (wq and not KL[wq].luft)) then
          stufe = 1
        end
      end
    end
  end
  return stufe
end

-- Karte aus Sicht der Lage P: bekannte Luft plus die eigene Fahrspur seit
-- dem Neustart (dort war die Turtle, also Luft, falls P stimmt)
local function lagenKarte(P)
  local spur = {}
  for _, k in ipairs(P.spur or {}) do spur[k] = true end
  return setmetatable({}, { __index = function(_, k)
    if spur[k] then return K.LUFT end
    return welt[k]
  end })
end

-- naechste trennende Stelle fuer Lage P: Pfad, Stufe, Ziel (oder nil).
-- versucht[P][k]: Ziel k wurde in Lage P schon ohne Ergebnis angefahren
local function suchZiel(P, kand, versucht)
  local start = K.schluessel(P.x, P.y, P.z)
  local dist, vor = K.wege(lagenKarte(P), start, nil, 48, nil)
  local liste = {}
  for k, d in pairs(dist) do
    if d > 0 then liste[#liste + 1] = k end
  end
  table.sort(liste, function(p, q)
    if dist[p] ~= dist[q] then return dist[p] < dist[q] end
    return p < q
  end)
  local schon = versucht[P] or {}
  local halb
  for i, k in ipairs(liste) do
    local st = trennt(P, kand, k)
    if st == 2 then return K.pfad(vor, start, k), 2, k end
    if st == 1 and not halb and not schon[k] then halb = k end
    if i % 500 == 0 then K.atme(500) end
  end
  if halb then return K.pfad(vor, start, halb), 1, halb end
end

-- Pfad fuer Lage P (= kand[1]) abfahren, unterwegs jede Beobachtung nutzen
local function suchFahrt(kand, pfad, budget)
  local P = kand[1]
  for _, ziel in ipairs(pfad) do
    if budget.n <= 0 then return kand, "zu weit" end
    local x, y, z = K.koord(ziel)
    local akt, a, u
    if x == P.x and z == P.z and y == P.y + 1 then akt, a, u = "h", 0, 1
    elseif x == P.x and z == P.z and y == P.y - 1 then akt, a, u = "u", 0, -1
    else
      local fr = richtungZu(x - P.x, z - P.z)
      if not fr or y ~= P.y then return kand end
      local diff = (fr - P.f) % 4
      if diff == 1 then probe(kand, "r")
      elseif diff == 2 then probe(kand, "r"); probe(kand, "r")
      elseif diff == 3 then probe(kand, "l") end
      akt, a, u = "v", 1, 0
    end
    local ok, d
    if akt == "h" then ok, d = T.inspectUp()
    elseif akt == "u" then ok, d = T.inspectDown()
    else ok, d = T.inspect() end
    local id = klasseVon(ok, d)
    kand = filtern(kand, a, 0, u, id)
    if #kand <= 1 or kand[1] ~= P then return kand end
    if not KL[id].luft then return kand end
    local gefahren, err
    for _ = 1, GEDULD do
      gefahren, err = probe(kand, akt)
      if gefahren then break end
      if tostring(err):find("fuel") then return kand, "kein Sprit" end
      sleep(1)
    end
    if not gefahren then return kand, "blockiert" end
    budget.n = budget.n - 1
    if akt == "v" then
      kand = filtern(kand, 0, 0, -1, klasseVon(T.inspectDown()))
      if #kand <= 1 or kand[1] ~= P then return kand end
    end
  end
  return kand
end

local function lageSuchen(kand)
  local budget = { n = MAX_SUCHE }
  local versucht = {}
  for _ = 1, 16 do
    if #kand <= 1 then break end
    kand = umschauen(kand)
    if #kand <= 1 then break end
    -- Ziel suchen; jede Lage darf einmal den Weg bestimmen, sicher trennende
    -- Ziele zuerst
    local wahl
    for i, P in ipairs(kand) do
      local pfad, stufe, ziel = suchZiel(P, kand, versucht)
      if pfad and (not wahl or stufe > wahl.stufe) then
        wahl = { i = i, pfad = pfad, stufe = stufe, ziel = ziel }
        if stufe == 2 then break end
      end
    end
    if not wahl then return nil, "mehrdeutig" end
    if wahl.stufe < 2 then
      local W = kand[wahl.i]
      versucht[W] = versucht[W] or {}
      versucht[W][wahl.ziel] = true
    end
    table.insert(kand, 1, table.remove(kand, wahl.i))
    local P = kand[1]
    local err
    kand, err = suchFahrt(kand, wahl.pfad, budget)
    if err and #kand > 1 then return nil, err end
    -- naechstes Mal eine andere Lage zuerst fragen
    if kand[1] == P and #kand > 1 then table.insert(kand, table.remove(kand, 1)) end
  end
  if #kand == 1 then return kand[1] end
  return nil, (#kand == 0) and "passt nicht" or "mehrdeutig"
end

-- Mit Geo Scanner: Richtung absolut, Lage per Abgleich mit der Karte
local function scanFehler(c, daten)
  local h = K.schluessel(c.x, c.y, c.z)
  local fx, fz = K.DX[c.f], K.DZ[c.f]
  local rx, rz = K.DX[(c.f + 1) % 4], K.DZ[(c.f + 1) % 4]
  local fest, n = {}, 0
  for _, b in ipairs(daten) do
    local vf, vr, vu = runde(b.f), runde(b.r), runde(b.u)
    if vf and vr and vu and not (vf == 0 and vr == 0 and vu == 0) then
      local k = h + (vf * fx + vr * rx) * BB + vu * B + (vf * fz + vr * rz)
      fest[k] = true
      local w = welt[k]
      if w and KL[w].luft then n = n + 1 end
    end
  end
  local r = SCAN_RADIUS
  for dx = -r, r do
    for dy = -r, r do
      local basis = h + dx * BB + dy * B
      for dz = -r, r do
        local k = basis + dz
        if k ~= h and not fest[k] then
          local w = welt[k]
          if w and not KL[w].luft then n = n + 1 end
        end
      end
    end
  end
  K.atme(5000)
  return n
end

local function scannerLage(kand)
  local daten = scanne(SCAN_RADIUS)
  if not daten then return nil end
  local a = (A.richtung0 ~= nil) and absoluteRichtung(daten)
  if a then
    local f = (a - A.richtung0) % 4
    local neu = {}
    for _, c in ipairs(kand) do
      if c.f == f then neu[#neu + 1] = c end
    end
    kand = neu
  end
  local best, bestN, zweitN = nil, math.huge, math.huge
  for _, c in ipairs(kand) do
    local n = scanFehler(c, daten)
    if n < bestN then
      best, bestN, zweitN = c, n, bestN
    elseif n < zweitN then
      zweitN = n
    end
  end
  if best and bestN <= 3 and zweitN > bestN then return best end
  return nil, best and (bestN <= 3 and "mehrdeutig" or "passt nicht") or "passt nicht"
end

local function lageKlaeren()
  local t = posLesen()
  if not t then
    pos = { x = 0, y = 0, z = 0, f = 0 }
    return true
  end
  local x, y, z, f, rest = t:match("^(%-?%d+) (%-?%d+) (%-?%d+) (%d)%s*(.*)$")
  if not x then return false, "Positionsdatei kaputt" end
  pos = { x = tonumber(x), y = tonumber(y), z = tonumber(z), f = tonumber(f) }
  local w = {}
  for teil in (rest or ""):gmatch("%S+") do w[#w + 1] = teil end
  local hier0 = { x = pos.x, y = pos.y, z = pos.z, f = pos.f }
  -- unterbrochene Fahrt: Sprit sagt, ob sie geklappt hat
  local function nachSprit(vorher, akt, liste)
    local jetzt = T.getFuelLevel()
    vorher = tonumber(vorher)
    if vorher and type(jetzt) == "number" and jetzt == vorher - 1 then
      wende(liste, akt)
      return liste
    elseif vorher and type(jetzt) == "number" and jetzt == vorher then
      return liste
    end
    local gefahren = kopie(liste)
    wende(gefahren, akt)
    for _, c in ipairs(gefahren) do liste[#liste + 1] = c end
    return liste
  end
  local kand
  if w[1] == "m" then
    local akt = (w[2] == "hoch" and "h") or (w[2] == "runter" and "u") or "v"
    kand = nachSprit(w[3], akt, { hier0 })
  elseif w[1] == "d" then
    kand = { hier0, { x = pos.x, y = pos.y, z = pos.z, f = (tonumber(w[2]) or pos.f) % 4 } }
  elseif w[1] == "q" then
    kand = lagenLesen(w[4])
    if w[2] == "r" or w[2] == "l" then
      local gedreht = kopie(kand)
      wende(gedreht, w[2])
      for _, c in ipairs(gedreht) do kand[#kand + 1] = c end
    elseif w[2] == "v" or w[2] == "h" or w[2] == "u" then
      kand = nachSprit(w[3], w[2], kand)
    end
  else
    kand = { hier0 }
  end
  kand = bereinigen(kand)
  local lage, err
  if #kand == 1 then
    -- eindeutig: kurze Probe, ob die Umgebung passt
    local c = kand[1]
    local k = K.schluessel(c.x, c.y, c.z)
    local n = 0
    local function pruefe(m, id)
      local v = welt[m]
      if v and KL[v].luft ~= KL[id].luft then n = n + 1 end
    end
    pruefe(k + B, klasseVon(T.inspectUp()))
    pruefe(k - B, klasseVon(T.inspectDown()))
    pruefe(k + DK[c.f], klasseVon(T.inspect()))
    if n >= 2 then
      err = "Umgebung passt nicht zur Karte"
    else
      lage = c
    end
  elseif #kand == 0 then
    err = "passt nicht"
  else
    if scanner then lage, err = scannerLage(kand) end
    if not lage and not (scanner and err == "passt nicht") then
      lage, err = lageSuchen(kand)
    end
  end
  if not lage then return false, err end
  pos = { x = lage.x, y = lage.y, z = lage.z, f = lage.f }
  posSpeichern()
  for _, k in ipairs(lage.spur or {}) do merke(k, K.LUFT) end
  merke(hier(), K.LUFT)
  -- die Probefahrt kann aus dem Gebiet fuehren: ueber bekannte Luft
  -- (meist die eigene Spur) zur naechsten Zelle im Gebiet zurueck
  if bereich and not K.imBereichK(bereich, hier()) then
    local start = hier()
    local dist, vor = K.wege(welt, start, sperre, 2 * MAX_SUCHE, nil)
    local best
    for k, d in pairs(dist) do
      if K.imBereichK(bereich, k) and (not best or d < dist[best] or (d == dist[best] and k < best)) then
        best = k
      end
    end
    if best then
      for _, k in ipairs(K.pfad(vor, start, best)) do
        if not schrittGeduldig(k) then break end
      end
    end
  end
  return true
end

-- ================= Bericht =================
local function bericht(status)
  local z = {}
  local function zeile(...) z[#z + 1] = string.format(...) end
  zeile("fackeln Bericht")
  if A.modus == "flaeche" then
    zeile("Modus: flaeche %dx%d, hoehe %d", A.breite, A.laenge, A.hoehe)
  else
    zeile("Modus: hoehle radius %d", A.radius)
  end
  zeile("Ziel: Blocklicht %d (%s)", A.ziel, tostring(A.zielGrund))
  zeile("Licht: %s (%d)", A.licht, LICHT.licht)
  zeile("Erkundet: %d Luftzellen, %d Scans, %d Blicke, %d Schritte",
    luftZahl, A.scans or 0, A.blicke or 0, A.schritte or 0)
  local p0 = A.plan0 or {}
  zeile("Spawnstellen: %d", p0.stellen or 0)
  zeile("Dunkel vorher: %d", p0.dunkel or 0)
  zeile("Plan: %d (Untergrenze %d, gierig %d, gitter %s)", p0.anzahl or 0, p0.untergrenze or 0,
    p0.gierig or 0, tostring(p0.gitter or "-"))
  zeile("Gesetzt: %d", A.gesetzt or 0)
  local f = A.fehl or {}
  local summe = 0
  for _, n in pairs(f) do summe = summe + n end
  zeile("Fehlgeschlagen: %d (schutz %d, geht nicht %d, belegt %d, weg %d, sperrt %d, weit %d)", summe,
    f.schutz or 0, f["geht nicht"] or 0, f.belegt or 0, f.weg or 0, f.sperrt or 0, f.weit or 0)
  local r = A.rest or {}
  zeile("Noch dunkel: %d (nicht abdeckbar %d)", r.dunkel or 0, r.unabdeckbar or 0)
  local v = A.vergleich or {}
  zeile("Messung: %d gleich, %d heller, %d dunkler", v.gleich or 0, v.heller or 0, v.dunkler or 0)
  local ve = A.vergleichEnde or {}
  zeile("Messung danach: %d gleich, %d heller, %d dunkler", ve.gleich or 0, ve.heller or 0, ve.dunkler or 0)
  zeile("Sprit: %s -> %s", tostring(A.sprit0), tostring(T.getFuelLevel()))
  zeile("Status: %s", status)
  if not fs.exists(VERZ) then fs.makeDir(VERZ) end
  local fh = fs.open(D_BERICHT, "w")
  fh.write(table.concat(z, "\n") .. "\n")
  fh.close()
  return z
end

local function aufraeumen()
  for _, d in ipairs({ D_AUFTRAG, D_POS, D_KARTE, D_SPUR, D_MESS, D_PLAN }) do loesche(d) end
  posNr, journalPuffer = nil, {}
  autostartAus()
end

-- ================= Ablauf =================
local function ablauf()
  while true do
    local ph = A.phase
    if ph == "erkunden" then
      local ok, err = erkunden()
      if ok then
        A.phase = "planen"
      else
        A.abbruch = err
        A.phase = "heim"
      end
      auftragSpeichern()
    elseif ph == "planen" then
      print("Rechne ...")
      if detektor then A.vergleich = vergleiche(mess) end
      local plan = planen()
      planSpeichern(plan)
      zeigePlan(plan)
      local i = plan.info or {}
      A.plan0 = { stellen = plan.stellen, dunkel = plan.dunkel, anzahl = #plan.aufgaben,
                  untergrenze = i.untergrenze, gierig = i.gierig, gitter = i.gitter,
                  unabdeckbar = plan.unabdeckbar, weg = plan.weg }
      A.rest = { dunkel = plan.dunkel, unabdeckbar = plan.unabdeckbar }
      A.phase = A.nurPlan and "planheim" or "setzen"
      auftragSpeichern()
    elseif ph == "setzen" then
      local plan = planLaden() or planen()
      local ok, err = setzen(plan)
      if not ok then
        A.abbruch = err
        A.phase = "heim"
      else
        A.runde = (A.runde or 0) + 1
        local neu = planen()
        A.rest = { dunkel = neu.dunkel, unabdeckbar = neu.unabdeckbar }
        if #neu.aufgaben > 0 and A.runde < MAX_RUNDEN then
          print(string.format("Nachbessern: %d weitere", #neu.aufgaben))
          planSpeichern(neu)
        else
          A.rest.offen = #neu.aufgaben
          A.phase = "heim"
        end
      end
      auftragSpeichern()
    elseif ph == "planheim" then
      local ok, err = heim()
      if not ok then
        print("Komme nicht heim: " .. tostring(err))
        return false
      end
      A.phase = "geplant"
      auftragSpeichern()
      autostartAus()
      bericht("geplant")
      print("Plan gespeichert. Setzen mit: fackeln setzen")
      return true
    elseif ph == "heim" then
      messe()
      local ok, err = heim()
      if not ok then
        print("Komme nicht heim: " .. tostring(err))
        print("Bitte holen; dann 'fackeln zuhause' und 'fackeln'.")
        return false
      end
      if detektor and next(messEnde) then A.vergleichEnde = vergleiche(messEnde) end
      A.phase = "fertig"
      auftragSpeichern()
    elseif ph == "fertig" then
      local z = bericht(A.abbruch and ("abgebrochen: " .. tostring(A.abbruch)) or "fertig")
      for i = 6, #z do print(z[i]) end
      print("Bericht: " .. D_BERICHT)
      aufraeumen()
      return true
    else
      print("Unbekannte Phase: " .. tostring(ph))
      return false
    end
  end
end

local function vorbereiten()
  LICHT = K.LICHTER[A.licht]
  bereich = A.bereich
  wissen = erweitert(bereich)
  A.verboten = A.verboten or {}
  A.erledigt = A.erledigt or {}
  A.fehl = A.fehl or {}
  findePeripherie()
end

-- ================= Befehle =================
local function hilfe()
  print("fackeln - Licht an dunkle Stellen")
  print(" fackeln flaeche <breite> <laenge> [opt]")
  print(" fackeln hoehle <radius> [opt]")
  print(" fackeln plan flaeche|hoehle ...")
  print(" fackeln setzen|heim|status|abbrechen")
  print(" fackeln zuhause  (steht am Start)")
  print("opt: ziel=N licht=fackel|laterne|")
  print("  seelenfackel|seelenlaterne hoehe=N")
  print("  ersetzen messen=aus ja")
end

local function frage(text)
  write(text .. " (j/n) ")
  local a = read() or ""
  return a:lower():sub(1, 1) == "j"
end

local function ganzzahl(v, min, max)
  local n = tonumber(v)
  if not n or n ~= math.floor(n) or n < min or n > max then return nil end
  return n
end

local function laeuft()
  local a = auftragLaden()
  if a and a.phase ~= "geplant" then return a end
end

local function neuerAuftrag(liste, ab, nurPlan)
  if laeuft() then
    print("Es gibt schon einen angefangenen Auftrag.")
    print("Weiter: fackeln   Verwerfen: fackeln abbrechen")
    return
  end
  local modus = liste[ab]
  local b
  local o = {}
  local rest
  A = { version = 1, modus = modus, nurPlan = nurPlan, phase = "erkunden", runde = 0,
        verboten = {}, erledigt = {}, fehl = {}, gesetzt = 0 }
  if modus == "flaeche" then
    local breite, laenge = ganzzahl(liste[ab + 1], 1, MAX_GROESSE), ganzzahl(liste[ab + 2], 1, MAX_GROESSE)
    if not breite or not laenge then
      print("Breite und Laenge: 1 bis " .. MAX_GROESSE)
      return
    end
    A.breite, A.laenge = breite, laenge
    rest = ab + 3
  elseif modus == "hoehle" then
    local r = ganzzahl(liste[ab + 1], 1, MAX_RADIUS)
    if not r then
      print("Radius: 1 bis " .. MAX_RADIUS)
      return
    end
    A.radius = r
    rest = ab + 2
  else
    hilfe()
    return
  end
  for i = rest, #liste do
    local k, v = liste[i]:match("^(%a+)=(.+)$")
    if k then o[k] = v else o[liste[i]] = true end
  end
  for k in pairs(o) do
    if not ({ ziel = 1, licht = 1, hoehe = 1, ersetzen = 1, messen = 1, ja = 1 })[k] then
      print("Unbekannte Option: " .. k)
      return
    end
  end
  A.licht = o.licht or "fackel"
  if not K.LICHTER[A.licht] then
    print("licht= fackel, laterne, seelenfackel oder seelenlaterne")
    return
  end
  A.ersetzen = o.ersetzen == true
  A.messen = o.messen ~= "aus"
  A.hoehe = ganzzahl(o.hoehe or STANDARD_HOEHE, 1, 16)
  if not A.hoehe then
    print("hoehe=1 bis 16")
    return
  end
  findePeripherie()
  -- Ziel-Licht: Nether braucht mehr (Spawnregel 1.21.1)
  A.ziel, A.zielGrund = 1, "Standard"
  if detektor then
    local ok, dim = pcall(peripheral.call, detektor, "getDimension")
    if ok and type(dim) == "string" then
      local z, art = K.zielFuerDimension(dim)
      A.ziel, A.zielGrund = z, dim
      if art == "unbekannt" then
        print("Unbekannte Dimension " .. dim .. ": nehme Ziel 1 (aendern mit ziel=N).")
      end
    end
  end
  if o.ziel then
    A.ziel = ganzzahl(o.ziel, 1, 15)
    A.zielGrund = "Option"
    if not A.ziel then
      print("ziel=1 bis 15")
      return
    end
  end
  LICHT = K.LICHTER[A.licht]
  if LICHT.licht - A.ziel < 0 then
    print(LICHT.name .. " (" .. LICHT.licht .. ") reicht nicht fuer Ziel " .. A.ziel .. ".")
    return
  end
  if modus == "flaeche" then
    b = { x1 = 0, x2 = A.laenge - 1, z1 = 0, z2 = A.breite - 1, y1 = -A.hoehe, y2 = A.hoehe }
  else
    local r = A.radius
    b = { x1 = -r, x2 = r, y1 = -r, y2 = r, z1 = -r, z2 = r, r2 = r * r }
  end
  A.bereich = b
  vorbereiten()

  local vorrat = zaehleLicht() + vorratAmStart(function(n) return n == LICHT.item end)
  print(string.format("Gebiet: %s, Ziel-Licht %d", modus == "flaeche"
    and (A.breite .. " breit x " .. A.laenge .. " lang") or ("Radius " .. A.radius), A.ziel))
  print(string.format("%s: %d dabei/in Truhen", LICHT.mehrzahl, vorrat))
  print("Sprit: " .. tostring(T.getFuelLevel()) .. (scanner and ", Geo Scanner" or "")
    .. (detektor and ", Detector" or ""))
  if A.ziel >= 8 then
    print("Nether: Ghasts, Piglins, Magmawuerfel und Lohen spawnen trotz Licht.")
  end
  if vorrat == 0 and not nurPlan then
    print("Hinweis: keine " .. LICHT.mehrzahl .. " gefunden.")
  end
  if not o.ja and not frage(nurPlan and "Gebiet erkunden und rechnen?" or "Loslegen?") then
    print("Abgebrochen.")
    return
  end

  A.sprit0 = T.getFuelLevel()
  welt, mess, luftZahl = {}, {}, 0
  merke(HOME, K.LUFT)
  pos = { x = 0, y = 0, z = 0, f = 0 }
  if fs.exists(D_BERICHT) then fs.delete(D_BERICHT) end
  loesche(D_PLAN)
  posSpeichern()
  karteSpeichern()
  auftragSpeichern()
  autostartAn()
  return ablauf()
end

local function fortsetzen(mitPause)
  A = laeuft()
  if not A then
    local g = auftragLaden()
    if g and g.phase == "geplant" then
      print("Ein Plan liegt bereit: fackeln setzen")
    else
      print("Kein angefangener Auftrag.")
      hilfe()
    end
    autostartAus()
    return
  end
  if mitPause then
    print("fackeln: Auftrag geht in 5 s weiter.")
    print("Taste druecken = anhalten.")
    local t = os.startTimer(5)
    while true do
      local e, p = os.pullEvent()
      if e == "timer" and p == t then break end
      if e == "key" or e == "char" then
        print("Angehalten. Weiter mit: fackeln")
        return
      end
    end
  end
  vorbereiten()
  karteLaden()
  local ok, err = lageKlaeren()
  if not ok then
    print("Wo bin ich? " .. tostring(err))
    print("Bitte die Turtle an den Start stellen")
    print("(Blick wie beim Start), dann:")
    print("  fackeln zuhause   und   fackeln")
    return false
  end
  return ablauf()
end

local function planSetzen(ja)
  local g = auftragLaden()
  if not g then
    print("Kein Plan. Erst: fackeln plan ...")
    return
  end
  if g.phase ~= "geplant" then
    print("Es laeuft ein Auftrag. Weiter mit: fackeln")
    return
  end
  A = g
  vorbereiten()
  karteLaden()
  local t = posLesen()
  if t and not t:match("^0 0 0 0") then
    print("Die Turtle steht nicht am Start.")
    return
  end
  pos = { x = 0, y = 0, z = 0, f = 0 }
  local plan = planLaden()
  if plan then zeigePlan(plan) end
  if not ja and not frage("Jetzt setzen?") then return end
  A.nurPlan = false
  A.phase = "setzen"
  auftragSpeichern()
  autostartAn()
  return ablauf()
end

local function status()
  local a = auftragLaden()
  if not a then
    print("Kein Auftrag.")
    if fs.exists(D_BERICHT) then print("Letzter Bericht: " .. D_BERICHT) end
    return
  end
  print("Auftrag: " .. tostring(a.modus) .. ", Phase " .. tostring(a.phase))
  print("Gesetzt: " .. tostring(a.gesetzt or 0) .. ", Runde " .. tostring(a.runde or 0))
  local t = posLesen()
  if t then print("Position: " .. t) end
end

local function abbrechen(ja)
  if not auftragLaden() then
    print("Kein Auftrag.")
    autostartAus()
    return
  end
  if not ja and not frage("Auftrag verwerfen? Die Turtle bleibt stehen.") then return end
  aufraeumen()
  print("Verworfen.")
end

local function zuhause()
  A = auftragLaden()
  if not A then
    print("Kein Auftrag.")
    return
  end
  pos = { x = 0, y = 0, z = 0, f = 0 }
  posSpeichern()
  print("Gemerkt: Turtle steht am Start. Weiter mit: fackeln")
end

local function heimHolen()
  A = laeuft()
  if not A then
    print("Kein angefangener Auftrag.")
    return
  end
  vorbereiten()
  karteLaden()
  local ok, err = lageKlaeren()
  if not ok then
    print("Wo bin ich? " .. tostring(err))
    return false
  end
  A.abbruch = "heimgeholt"
  A.phase = "heim"
  auftragSpeichern()
  return ablauf()
end

-- ================= Start =================
local befehl = args[1]
local ja = false
for _, a in ipairs(args) do
  if a == "ja" then ja = true end
end
if befehl == nil then
  return fortsetzen(false)
elseif befehl == "weiter" then
  return fortsetzen(not ja)
elseif befehl == "flaeche" or befehl == "hoehle" then
  return neuerAuftrag(args, 1, false)
elseif befehl == "plan" then
  return neuerAuftrag(args, 2, true)
elseif befehl == "setzen" then
  return planSetzen(ja)
elseif befehl == "heim" then
  return heimHolen()
elseif befehl == "status" then
  return status()
elseif befehl == "abbrechen" then
  return abbrechen(ja)
elseif befehl == "zuhause" then
  return zuhause()
else
  hilfe()
end
