-- update.lua - haelt die gewaehlten Apps in /Apps aktuell (Repo craftos-apps)
--
-- Einmal holen:
--   wget https://raw.githubusercontent.com/Celestial0579/craftos-apps/main/update.lua /Apps/update.lua
--   /Apps/update
-- Danach reicht ueberall:  update
--
--   update                    - gewaehlte Pakete abgleichen
--   update liste              - alle Pakete anzeigen (x = installiert)
--   update installiere <p..>  - Pakete dazunehmen (Abhaengigkeiten kommen mit)
--   update entferne <p..>     - Pakete wieder entfernen
--   update installiere alles  - alles
--   update test               - nur anzeigen, was sich aendern wuerde
--   update auto an|aus        - beim Start automatisch abgleichen (Standard: an)
--   update aufraeumen         - alte Kopien im Hauptverzeichnis loeschen
--
-- Beim ersten Start fragt der Updater, welche Pakete dieser Computer bzw.
-- diese Turtle braucht, und schlaegt passende vor. Geladen werden nur die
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
  if pocket then return "pocket" end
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
  if leise then return {} end
  local namen = sichtbarePakete()
  local vor = vorschlag()
  local istVor = {}
  for _, n in ipairs(vor) do istVor[n] = true end
  print("Welche Pakete braucht " .. (turtle and "diese Turtle" or "dieser Computer") .. "?")
  for i, n in ipairs(namen) do
    print(string.format("%2d %s %-13s %s", i, istVor[n] and "*" or " ", n, pakete[n].text or ""))
  end
  print("Nummern mit Leerzeichen, Enter = Vorschlag (*), 'alle' = alles:")
  write("> ")
  local eingabe = read()
  if eingabe == "" then return vor end
  if eingabe:lower() == "alle" then return namen end
  local t = {}
  for z in eingabe:gmatch("%d+") do
    local n = namen[tonumber(z)]
    if n then t[#t + 1] = n end
  end
  return t
end

local function enthaelt(liste, x)
  for _, y in ipairs(liste) do if y == x then return true end end
  return false
end

if not auswahl then
  auswahl = ersteAuswahl()
  speichere(AUSWAHL, auswahl)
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

if befehl == "liste" then
  for _, n in ipairs(sichtbarePakete()) do
    print((enthaelt(auswahl, n) and "[x] " or "[ ] ") .. n .. " - " .. (pakete[n].text or ""))
  end
  print("Dazunehmen: update installiere <paket>, entfernen: update entferne <paket>")
  return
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
  print("Noch keine Pakete gewaehlt: update liste, dann update installiere <paket>.")
end
