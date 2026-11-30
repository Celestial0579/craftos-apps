-- update.lua - gleicht /Apps mit dem GitHub-Repo cc-turtles ab
--
-- Einmal holen:
--   wget https://raw.githubusercontent.com/Celestial0579/cc-turtles/main/update.lua /Apps/update.lua
--   /Apps/update
-- Danach reicht ueberall:  update
--
--   update             - neue und geaenderte Apps laden, entfernte loeschen
--   update test        - nur anzeigen, was sich aendern wuerde
--   update auto an     - bei jedem Start des Computers automatisch abgleichen
--                        (ist nach dem ersten Abgleich von selbst an)
--   update auto aus    - abschalten (bleibt dann aus)
--   update aufraeumen  - alte Kopien im Hauptverzeichnis (von install) loeschen
--
-- Was der Updater tut:
--   * holt den aktuellen Stand des Repos (eine feste Version, kein Cache-Salat)
--   * laedt nur Dateien, die neu sind oder sich geaendert haben
--   * loescht nur Dateien, die er selbst installiert hat und die es im Repo
--     nicht mehr gibt - deine eigenen Programme in /Apps fasst er nie an
--   * traegt /Apps in den Suchpfad der Shell ein (Programme ueberall startbar)
-- Einstellungen und Spielstaende der Apps (holz_home, /etc/netz.cfg ...)
-- liegen ausserhalb von /Apps und bleiben unberuehrt.

local REPO   = "Celestial0579/cc-turtles"
local ZWEIG  = "main"
local ZIEL   = "/Apps"
local STAND  = fs.combine(ZIEL, ".update_stand")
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
  if not fs.exists("/startup") then fs.makeDir("/startup") end
  if fs.exists("/startup") and not fs.isDir("/startup") then
    printError("/startup ist eine Datei - bitte nach /startup/start.lua verschieben.")
    return
  end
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
    schreibe(AUTO_AUS, "aus\n")              -- merken: nicht wieder von selbst einschalten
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

local KOPF = { ["User-Agent"] = "cc-turtles-update" }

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

-- aktueller Commit, damit alle Dateien vom selben Stand kommen
local commit, fehler = holeJson("https://api.github.com/repos/" .. REPO .. "/commits/" .. ZWEIG)
if not commit or not commit.sha then
  printError("GitHub nicht erreichbar: " .. tostring(fehler))
  printError("(Ohne Anmeldung erlaubt GitHub 60 Abfragen pro Stunde.)")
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

-- ================= Abgleich =================
if not fs.exists(ZIEL) then fs.makeDir(ZIEL) end
local stand = lade(STAND) or {}
local laden, loeschen = {}, {}
for pfad, sha in pairs(remote) do
  if stand[pfad] ~= sha or not fs.exists(fs.combine(ZIEL, pfad)) then laden[#laden + 1] = pfad end
end
for pfad in pairs(stand) do
  if not remote[pfad] then loeschen[#loeschen + 1] = pfad end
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
  print("Stand im Repo: " .. commit.sha:sub(1, 7))
  for _, p in ipairs(laden) do print((stand[p] and "  geaendert: " or "  neu:       ") .. p) end
  for _, p in ipairs(loeschen) do print("  entfernt:  " .. p) end
  if #laden + #loeschen == 0 then print("Alles aktuell.") end
  return
end

local ok, fehlgeschlagen = 0, 0
for _, pfad in ipairs(laden) do
  if not leise then write((stand[pfad] and "Aktualisiere " or "Neu: ") .. pfad .. " ... ") end
  local inhalt, f = holeText("https://raw.githubusercontent.com/" .. REPO .. "/" .. commit.sha .. "/" .. pfad)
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

-- Hinweis auf alte Kopien aus install.lua
if not leise then
  for pfad in pairs(remote) do
    if not pfad:find("/") and fs.exists("/" .. pfad) and not fs.isDir("/" .. pfad) then
      print("Hinweis: alte Kopien im Hauptverzeichnis gefunden - 'update aufraeumen' entfernt sie.")
      break
    end
  end
end
