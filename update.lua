-- update.lua - haelt die gewaehlten Apps in /Apps aktuell (Repo craftos-apps)
--
-- Einmal holen:
--   wget https://raw.githubusercontent.com/Celestial0579/craftos-apps/main/update.lua /Apps/update.lua
--   /Apps/update
-- Danach reicht ueberall:  update
--
--   update                    - gewaehlte Pakete abgleichen
--   update liste              - Pakete ansehen und an-/abwaehlen (x = installiert)
--   update liste text         - Pakete nur ausgeben, ohne Eingabe (fuer Skripte)
--   update installiere <p..>  - Pakete dazunehmen (Abhaengigkeiten kommen mit)
--   update entferne <p..>     - Pakete wieder entfernen
--   update installiere alles  - alles
--   update test               - nur anzeigen, was sich aendern wuerde
--   update auto an|aus        - beim Start automatisch abgleichen (Standard: an)
--   update aufraeumen         - alte Kopien im Hauptverzeichnis loeschen
--
-- Beim ersten Start (update ohne Befehl oder update liste) fragt der
-- Updater, welche Pakete dieser Computer bzw. diese Turtle braucht, und
-- schlaegt passende vor. installiere, entferne und test fragen nie, auf
-- einem neuen Geraet beginnen sie mit leerer Auswahl; ein unbekannter Befehl
-- aendert dort nichts. Geladen werden nur die
-- gewaehlten Pakete samt ihren Abhaengigkeiten (Paketliste: pakete.lua im
-- Repo). Er loescht nur Dateien, die er selbst installiert hat - eigene
-- Programme in /Apps bleiben. Einstellungen und Spielstaende liegen
-- ausserhalb von /Apps und bleiben unberuehrt.

local REPO   = "Celestial0579/craftos-apps"
local ZWEIG  = "main"
local ZIEL   = "/Apps"
local STAND  = fs.combine(ZIEL, ".update_stand")
local AUSWAHL = fs.combine(ZIEL, ".update_pakete")
local PFAD_START = "/startup/00_apps.lua"
local AUTO_START = "/startup/01_update.lua"
local AUTO_AUS   = fs.combine(ZIEL, ".update_auto_aus")

local args = { ... }
local befehl = args[1]
local leise = befehl == "leise"

local function sag(text) if not leise then print(text) end end

local function lade(datei)
  if not fs.exists(datei) then return nil end
  local f = fs.open(datei, "r"); local t = textutils.unserialize(f.readAll() or ""); f.close()
  return t
end

local function speichere(datei, t)
  local f = fs.open(datei, "w"); f.write(textutils.serialize(t)); f.close()
end

local function schreibe(datei, text)
  local f = fs.open(datei, "w"); f.write(text); f.close()
end

-- ================= Auswahlliste =================
-- Liste zum Ankreuzen, eine Zeile je Eintrag (auf Bildschirmbreite gekuerzt).
-- Kopfzeile (Frage) und Fusszeile (Tasten) bleiben stehen, dazwischen rollt
-- die Liste: Pfeil hoch/runter, Bild auf/ab, Pos1/Ende, Mausrad. Leertaste
-- oder Klick auf eine Zeile schaltet um, A waehlt alle bzw. keine, Enter
-- uebernimmt. Passt die Liste nicht, steht rechts eine Bildlaufleiste
-- (anklicken oder ziehen). Geht ohne Farbe und ohne Maus; Strg+T bricht ab.
--   eintraege = { { name = "holz", text = "Holzfaeller ..." }, ... }
--   gewaehlt  = vorausgewaehlte Namen
-- Rueckgabe: gewaehlte Namen in Listenreihenfolge.
local function auswahlListe(frage, eintraege, gewaehlt, enterText)
  local n = #eintraege
  local an = {}
  for _, name in ipairs(gewaehlt) do an[name] = true end
  -- ohne Farbe nur Schwarz und Weiss: Cursorzeile und Schieber invertiert
  local farbig = term.isColor()
  local KOPF     = farbig and colors.blue or colors.black
  local FUSS     = farbig and colors.gray or colors.black
  local CURSOR   = farbig and colors.yellow or colors.white
  local BAHN     = farbig and colors.gray or colors.black
  local SCHIEBER = farbig and colors.lightGray or colors.white
  local hilfeLang = "Leertaste=an/aus  A=alle/keine  Enter=" .. enterText
  local hilfeKurz = "Leer=an/aus A=alle Enter=" .. enterText
  local namenBreite = 0
  for _, e in ipairs(eintraege) do namenBreite = math.max(namenBreite, #e.name) end

  local pos, oben = 1, 1   -- Eintrag unter dem Cursor, erster sichtbarer Eintrag
  local ziehen = false     -- Maustaste haelt die Bildlaufleiste
  local bild               -- Aufteilung des Bildschirms, bei jedem Zeichnen neu

  -- Text auf Zeilen der Breite b verteilen (zu lange Woerter werden geteilt)
  local function umbrechen(text, b)
    b = math.max(1, b)
    local zeilen, z = {}, ""
    for wort in text:gmatch("%S+") do
      if z ~= "" and #z + 1 + #wort <= b then
        z = z .. " " .. wort
      else
        if z ~= "" then zeilen[#zeilen + 1] = z end
        while #wort > b do zeilen[#zeilen + 1] = wort:sub(1, b); wort = wort:sub(b + 1) end
        z = wort
      end
    end
    if z ~= "" then zeilen[#zeilen + 1] = z end
    return zeilen
  end

  local function aufteilen()
    local w, h = term.getSize()
    local kopf = umbrechen(frage, w)
    local fuss = #hilfeLang <= w and { hilfeLang } or umbrechen(hilfeKurz, w)
    if #kopf + #fuss >= h then   -- zu niedrig: je eine Zeile, notfalls keine
      kopf, fuss = { frage }, { hilfeKurz }
      if h < 3 then fuss = {} end
      if h < 2 then kopf = {} end
    end
    local zeilen = h - #kopf - #fuss
    local leiste = n > zeilen and w > 1
    bild = { w = w, h = h, kopf = kopf, fuss = fuss, y0 = #kopf + 1, zeilen = zeilen,
             leiste = leiste, breite = leiste and w - 1 or w }
  end

  -- Cursor in der Liste halten, Ausschnitt folgt dem Cursor
  local function begrenzen()
    pos = math.max(1, math.min(n, pos))
    if pos < oben then oben = pos end
    if pos > oben + bild.zeilen - 1 then oben = pos - bild.zeilen + 1 end
    oben = math.max(1, math.min(math.max(1, n - bild.zeilen + 1), oben))
  end

  -- Mausrad: Ausschnitt verschieben, Cursor bleibt im Bild
  local function rollen(d)
    oben = math.max(1, math.min(math.max(1, n - bild.zeilen + 1), oben + d))
    pos = math.max(oben, math.min(oben + bild.zeilen - 1, pos))
  end

  -- Schieber der Bildlaufleiste: Lage (0 = oben), Laenge, Spielraum, groesstes oben-1
  local function schieber()
    local z = bild.zeilen
    local laenge = math.max(1, math.min(z - 1, math.floor(z * z / n + 0.5)))
    local frei, maxOben = z - laenge, n - z
    return math.floor((oben - 1) * frei / maxOben + 0.5), laenge, frei, maxOben
  end

  -- Klick oder Ziehen auf der Leiste: Schieber mittig unter den Zeiger
  local function leisteSetzen(y)
    local _, laenge, frei, maxOben = schieber()
    local lage = math.max(0, math.min(frei, y - bild.y0 - math.floor(laenge / 2)))
    oben = frei > 0 and 1 + math.floor(lage * maxOben / frei + 0.5) or 1
    pos = math.max(oben, math.min(oben + bild.zeilen - 1, pos))
  end

  local function umschalten(i)
    if eintraege[i] then an[eintraege[i].name] = not an[eintraege[i].name] end
  end

  local function zeile(y, text, vorne, hinten, breite)
    term.setCursorPos(1, y)
    term.setTextColor(vorne)
    term.setBackgroundColor(hinten)
    if #text < breite then text = text .. string.rep(" ", breite - #text) end
    term.write(text:sub(1, breite))
  end

  local function zeichnen()
    aufteilen()
    begrenzen()
    local b = bild
    for i, t in ipairs(b.kopf) do zeile(i, t, colors.white, KOPF, b.w) end
    local spalte = math.min(namenBreite, math.floor((b.breite - 4) / 2))
    for r = 0, b.zeilen - 1 do
      local e = eintraege[oben + r]
      local text = (n == 0 and r == 0) and "(leer)" or ""
      if e then
        text = (an[e.name] and "[x] " or "[ ] ") .. e.name
          .. string.rep(" ", spalte - #e.name) .. " " .. (e.text or "")
      end
      if e and oben + r == pos then
        zeile(b.y0 + r, text, colors.black, CURSOR, b.breite)
      else
        zeile(b.y0 + r, text, colors.white, colors.black, b.breite)
      end
    end
    if b.leiste then
      local lage, laenge = schieber()
      term.setTextColor(colors.white)
      for r = 0, b.zeilen - 1 do
        term.setCursorPos(b.w, b.y0 + r)
        if r >= lage and r < lage + laenge then
          term.setBackgroundColor(SCHIEBER); term.write(" ")
        else
          term.setBackgroundColor(BAHN); term.write(farbig and " " or "|")
        end
      end
    end
    for i, t in ipairs(b.fuss) do zeile(b.h - #b.fuss + i, t, colors.white, FUSS, b.w) end
  end

  -- Bildschirm sauber hinterlassen, Cursor blinkt danach wie vorher
  local blinkBekannt, blinkVorher = pcall(term.getCursorBlink)
  local function schluss()
    term.setTextColor(colors.white)
    term.setBackgroundColor(colors.black)
    term.clear()
    term.setCursorPos(1, 1)
    if blinkBekannt then term.setCursorBlink(blinkVorher == true) end
  end

  term.setCursorBlink(false)
  while true do
    zeichnen()
    local ev, a, b, c = os.pullEventRaw()
    if ev == "terminate" then
      schluss()
      error("Terminated", 0)
    elseif ev == "key" then
      local seite = math.max(1, bild.zeilen - 1)
      -- Enter nur frisch gedrueckt: eine noch gehaltene Taste vom Start zaehlt nicht
      if (a == keys.enter or a == keys.numPadEnter) and not b then break
      elseif a == keys.up then pos = pos - 1
      elseif a == keys.down then pos = pos + 1
      elseif a == keys.pageUp then pos = pos - seite
      elseif a == keys.pageDown then pos = pos + seite
      elseif a == keys.home then pos = 1
      elseif a == keys["end"] then pos = n
      elseif a == keys.space then umschalten(pos)
      end
    elseif ev == "char" and (a == "a" or a == "A") then
      local alle = n > 0
      for _, e in ipairs(eintraege) do if not an[e.name] then alle = false end end
      for _, e in ipairs(eintraege) do an[e.name] = not alle end
    elseif ev == "mouse_scroll" then
      rollen(a)
    elseif ev == "mouse_click" or ev == "mouse_drag" then
      local x, y = b, c
      if ev == "mouse_click" then
        ziehen = bild.leiste and x == bild.w and y >= bild.y0 and y < bild.y0 + bild.zeilen
      end
      if ziehen and bild.leiste then
        leisteSetzen(y)
      elseif ev == "mouse_click" and a == 1 and y >= bild.y0 and y < bild.y0 + bild.zeilen
          and eintraege[oben + y - bild.y0] then
        pos = oben + y - bild.y0
        umschalten(pos)
      end
    elseif ev == "mouse_up" then
      ziehen = false
    end
  end
  schluss()

  local t = {}
  for _, e in ipairs(eintraege) do if an[e.name] then t[#t + 1] = e.name end end
  return t
end

-- ================= Suchpfad und Autostart =================
local PFAD_SKRIPT = [[
-- von update.lua angelegt: /Apps in den Suchpfad
if not (":" .. shell.path() .. ":"):find(":/Apps:", 1, true) then
  shell.setPath(shell.path() .. ":/Apps")
end
]]

local function pfadEinrichten()
  if fs.exists("/startup") and not fs.isDir("/startup") then
    printError("/startup ist eine Datei - bitte nach /startup/start.lua verschieben.")
    return
  end
  if not fs.exists("/startup") then fs.makeDir("/startup") end
  if not fs.exists(PFAD_START) then
    schreibe(PFAD_START, PFAD_SKRIPT)
    sag("Suchpfad eingerichtet: Programme aus /Apps sind ueberall startbar.")
  end
  if not (":" .. shell.path() .. ":"):find(":/Apps:", 1, true) then
    shell.setPath(shell.path() .. ":/Apps")
  end
end

if befehl == "auto" then
  pfadEinrichten()
  if args[2] == "aus" then
    if fs.exists(AUTO_START) then fs.delete(AUTO_START) end
    schreibe(AUTO_AUS, "aus\n")
    print("Automatischer Abgleich beim Start: aus")
  else
    if fs.exists(AUTO_AUS) then fs.delete(AUTO_AUS) end
    schreibe(AUTO_START, 'shell.run("/Apps/update.lua", "leise")\n')
    print("Automatischer Abgleich beim Start: an")
  end
  return
end

-- ================= GitHub =================
if not http then
  printError("HTTP ist abgeschaltet - der Updater braucht Internet.")
  return
end

local KOPF = { ["User-Agent"] = "craftos-apps-update" }

local function holeText(url)
  local r, fehler, antwort = http.get(url, KOPF)
  if not r then
    local code = antwort and antwort.getResponseCode and antwort.getResponseCode()
    if antwort then antwort.close() end
    return nil, tostring(fehler) .. (code and (" (HTTP " .. code .. ")") or "")
  end
  local t = r.readAll()
  r.close()
  return t
end

local function holeJson(url)
  local t, fehler = holeText(url)
  if not t then return nil, fehler end
  local daten = textutils.unserializeJSON(t)
  if not daten then return nil, "Antwort ist kein JSON" end
  return daten
end

local commit, fehler = holeJson("https://api.github.com/repos/" .. REPO .. "/commits/" .. ZWEIG)
if not commit or not commit.sha then
  printError("GitHub nicht erreichbar: " .. tostring(fehler))
  printError("(Ohne Anmeldung erlaubt GitHub 60 Abfragen pro Stunde und Server.)")
  return
end
local baum
baum, fehler = holeJson("https://api.github.com/repos/" .. REPO .. "/git/trees/" .. commit.sha .. "?recursive=1")
if not baum or not baum.tree then
  printError("Dateiliste nicht lesbar: " .. tostring(fehler))
  return
end
local remote = {}       -- Pfad -> Blob-SHA
for _, e in ipairs(baum.tree) do
  if e.type == "blob" and e.path:match("%.lua$") then remote[e.path] = e.sha end
end

local function rohUrl(pfad)
  return "https://raw.githubusercontent.com/" .. REPO .. "/" .. commit.sha .. "/" .. pfad
end

-- Paketliste aus dem Repo (vom selben Stand)
local pakete
do
  local text, f = holeText(rohUrl("pakete.lua"))
  if not text then printError("Paketliste nicht ladbar: " .. tostring(f)); return end
  local fn = load(text, "=pakete", "t", {})
  local ok, t = pcall(fn or error)
  if not ok or type(t) ~= "table" then printError("Paketliste fehlerhaft."); return end
  pakete = t
end

local function sichtbarePakete()
  local namen = {}
  for n, p in pairs(pakete) do if not p.intern then namen[#namen + 1] = n end end
  table.sort(namen)
  return namen
end

-- ================= Auswahl =================
if not fs.exists(ZIEL) then fs.makeDir(ZIEL) end
local stand = lade(STAND) or {}
local auswahl = lade(AUSWAHL)

local function geraet()
  if turtle then return "turtle" end
  if term.isColor() then return "erweitert" end
  return "computer"
end

local function vorschlag()
  local g, t = geraet(), {}
  for _, n in ipairs(sichtbarePakete()) do
    local pg = pakete[n].geraet
    if pg == g or (g == "erweitert" and pg == "computer") then t[#t + 1] = n end
  end
  return t
end

-- Auswahlliste mit allen sichtbaren Paketen; nennt danach die gewaehlten
local function paketListe(frage, gewaehlt, enterText)
  local eintraege = {}
  for _, n in ipairs(sichtbarePakete()) do
    eintraege[#eintraege + 1] = { name = n, text = pakete[n].text }
  end
  local t = auswahlListe(frage, eintraege, gewaehlt, enterText)
  if #t > 0 then print("Gewaehlt: " .. table.concat(t, ", ")) end
  return t
end

-- update liste text: Pakete nur ausgeben wie frueher (fuer Skripte und Logs)
local function paketText(gewaehlt)
  local an = {}
  for _, n in ipairs(gewaehlt) do an[n] = true end
  for _, n in ipairs(sichtbarePakete()) do
    print((an[n] and "[x] " or "[ ] ") .. n .. " - " .. (pakete[n].text or ""))
  end
  print("Dazunehmen: update installiere <paket>, entfernen: update entferne <paket>")
end

-- Befehle, die bis hierher kommen (auto endet vorher). Andere Woerter sind
-- Tippfehler. NUR_ANZEIGE (und liste text) gleicht nicht ab und merkt sich
-- beim ersten Start keine Auswahl, damit "update" danach noch fragt.
local BEFEHLE = { liste = true, installiere = true, entferne = true, test = true, aufraeumen = true, leise = true }
local NUR_ANZEIGE = { test = true, aufraeumen = true }
local listeText = befehl == "liste" and args[2] == "text"

-- Rueckgabe: Auswahl, dazu true, wenn die Liste gezeigt wurde;
-- nil bei einem unbekannten Befehl auf einem neuen Geraet
local function ersteAuswahl()
  -- Umstieg vom alten Updater (alles installiert): behalten, was da ist
  if next(stand) then
    local t = {}
    for _, n in ipairs(sichtbarePakete()) do
      for _, d in ipairs(pakete[n].dateien) do
        if fs.exists(fs.combine(ZIEL, d)) then t[#t + 1] = n; break end
      end
    end
    print("Umstellung auf Pakete: behalte " .. #t .. " Pakete (update liste / update entferne ...).")
    return t
  end
  -- Tippfehler wie "update instaliere holz": nichts merken, nichts abgleichen
  if befehl and not BEFEHLE[befehl] then return nil end
  -- Gefragt wird nur bei "update" ohne Befehl und bei "update liste".
  -- installiere/entferne/test, leise, liste text beginnen leer und warten nie.
  if befehl and (befehl ~= "liste" or listeText) then return {} end
  local frage = "Welche Pakete braucht " .. (turtle and "diese Turtle" or "dieser Computer") .. "?"
  return paketListe(frage, vorschlag(), "installieren"), true
end

local function enthaelt(liste, x)
  for _, y in ipairs(liste) do if y == x then return true end end
  return false
end

local gefragt = false   -- Auswahlliste lief in diesem Aufruf schon
if not auswahl then
  auswahl, gefragt = ersteAuswahl()
  if not auswahl then
    printError("Unbekannter Befehl: " .. befehl .. " - nichts geaendert.")
    print("Moeglich: update, update liste, update installiere <paket>, update entferne <paket>, update test")
    return
  end
  -- Nur-Anzeige-Befehle merken sich nichts: der naechste Start ohne Befehl fragt dann noch
  if not (NUR_ANZEIGE[befehl] or listeText) then speichere(AUSWAHL, auswahl) end
end

if befehl == "installiere" or befehl == "entferne" then
  local namen = {}
  for i = 2, #args do namen[#namen + 1] = args[i]:lower() end
  if namen[1] == "alles" or namen[1] == "alle" then namen = sichtbarePakete() end
  for _, n in ipairs(namen) do
    if not pakete[n] or pakete[n].intern then
      printError("Unbekanntes Paket: " .. n .. " (siehe update liste)")
    elseif befehl == "installiere" and not enthaelt(auswahl, n) then
      auswahl[#auswahl + 1] = n
    elseif befehl == "entferne" then
      for i = #auswahl, 1, -1 do if auswahl[i] == n then table.remove(auswahl, i) end end
    end
  end
  speichere(AUSWAHL, auswahl)
end

-- Liste zum Ansehen und Aendern: Enter speichert und gleicht gleich ab, ohne
-- Aenderung endet es hier. Direkt nach der ersten Auswahl nicht noch einmal.
-- "update liste text" gibt die Pakete nur aus und aendert nichts.
if listeText then
  paketText(auswahl)
  return
end
if befehl == "liste" and not gefragt then
  local neu = paketListe("Pakete ([x] = installiert)", auswahl, "uebernehmen")
  -- Namen, die nicht (mehr) in der Liste stehen, nicht stillschweigend verwerfen
  for _, n in ipairs(auswahl) do
    if not pakete[n] or pakete[n].intern then neu[#neu + 1] = n end
  end
  local gleich = #neu == #auswahl
  for _, n in ipairs(neu) do if not enthaelt(auswahl, n) then gleich = false end end
  if gleich then print("Keine Aenderung."); return end
  auswahl = neu
  speichere(AUSWAHL, auswahl)
end

-- Pakete samt Abhaengigkeiten aufloesen -> Dateien
local gewollt = {}
do
  local gesehen = {}
  local function nimm(n)
    if gesehen[n] or not pakete[n] then return end
    gesehen[n] = true
    for _, d in ipairs(pakete[n].dateien or {}) do gewollt[d] = true end
    for _, b in ipairs(pakete[n].braucht or {}) do nimm(b) end
  end
  nimm("basis")
  for _, n in ipairs(auswahl) do nimm(n) end
end

-- ================= Abgleich =================
local laden, loeschen = {}, {}
for pfad in pairs(gewollt) do
  if remote[pfad] and (stand[pfad] ~= remote[pfad] or not fs.exists(fs.combine(ZIEL, pfad))) then
    laden[#laden + 1] = pfad
  end
end
for pfad in pairs(stand) do
  if not gewollt[pfad] or not remote[pfad] then loeschen[#loeschen + 1] = pfad end
end
table.sort(laden)
table.sort(loeschen)

if befehl == "aufraeumen" then
  local alte = {}
  for pfad in pairs(remote) do
    if not pfad:find("/") and fs.exists("/" .. pfad) and not fs.isDir("/" .. pfad) then alte[#alte + 1] = pfad end
  end
  if #alte == 0 then print("Keine alten Kopien im Hauptverzeichnis."); return end
  print("Diese alten Kopien im Hauptverzeichnis verdecken die Apps in /Apps:")
  print("  " .. table.concat(alte, ", "))
  write("Loeschen? (j/n) ")
  if read():lower():sub(1, 1) == "j" then
    for _, p in ipairs(alte) do fs.delete("/" .. p) end
    print(#alte .. " Dateien geloescht.")
  end
  return
end

if befehl == "test" then
  print("Stand im Repo: " .. commit.sha:sub(1, 7) .. ", Pakete: " .. table.concat(auswahl, ", "))
  for _, p in ipairs(laden) do print((stand[p] and "  geaendert: " or "  neu:       ") .. p) end
  for _, p in ipairs(loeschen) do print("  entfernt:  " .. p) end
  if #laden + #loeschen == 0 then print("Alles aktuell.") end
  for pfad in pairs(remote) do
    local drin = pfad == "pakete.lua"
    for _, p in pairs(pakete) do
      for _, d in ipairs(p.dateien or {}) do if d == pfad then drin = true end end
    end
    if not drin then print("  (nicht in pakete.lua: " .. pfad .. ")") end
  end
  return
end

local ok, fehlgeschlagen = 0, 0
for _, pfad in ipairs(laden) do
  if not leise then write((stand[pfad] and "Aktualisiere " or "Neu: ") .. pfad .. " ... ") end
  local inhalt, f = holeText(rohUrl(pfad))
  if inhalt then
    local ziel = fs.combine(ZIEL, pfad)
    local ordner = fs.getDir(ziel)
    if ordner ~= "" and not fs.exists(ordner) then fs.makeDir(ordner) end
    schreibe(ziel, inhalt)
    stand[pfad] = remote[pfad]
    ok = ok + 1
    sag("ok")
  else
    fehlgeschlagen = fehlgeschlagen + 1
    if leise then printError("Update " .. pfad .. ": " .. tostring(f)) else printError(tostring(f)) end
  end
end
for _, pfad in ipairs(loeschen) do
  local ziel = fs.combine(ZIEL, pfad)
  if fs.exists(ziel) then fs.delete(ziel) end
  stand[pfad] = nil
  sag("Entfernt: " .. pfad)
end
speichere(STAND, stand)
pfadEinrichten()

-- Standard: Autostart einschalten, ausser er wurde bewusst abgeschaltet
if not fs.exists(AUTO_START) and not fs.exists(AUTO_AUS) then
  schreibe(AUTO_START, 'shell.run("/Apps/update.lua", "leise")\n')
  sag("Automatischer Abgleich beim Start eingeschaltet (abschalten: update auto aus).")
end

if ok + #loeschen > 0 or not leise then
  print("Update " .. commit.sha:sub(1, 7) .. ": " .. ok .. " geladen, " .. #loeschen .. " entfernt"
    .. (fehlgeschlagen > 0 and (", " .. fehlgeschlagen .. " Fehler") or "") .. ".")
end
if not leise and #auswahl == 0 then
  print("Noch keine Pakete gewaehlt - auswaehlen mit: update liste")
end
