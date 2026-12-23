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
--   update quelle [...]       - woher laden: auto | github | spiegel [name]
--                               | klartext an|aus
--   update version            - Staende auf dem Git-Spiegel anzeigen
--   update version <commit>   - diesen Stand festhalten (zurueck auf eine alte Version)
--   update version aktuell    - wieder dem neuesten Stand folgen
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
--
-- Quelle: zuerst der Git-Spiegel im CC-Netz (Name git.mc, siehe
-- gitspiegel.lua), sonst GitHub. Ueber den Spiegel braucht ein Computer kein
-- HTTP, nur das Netz (/etc/netz.cfg). Zum Spiegel geht es nur verschluesselt
-- (TLS): ein falscher Spiegel koennte sonst jedem Computer Programme
-- unterschieben. Mit /etc/tls_ca.pub gilt die CA. Ohne CA merkt sich update
-- den Schluessel des Spiegels beim ersten Aufruf von Hand (TOFU, siehe
-- tls.lua) und zeigt den Fingerabdruck; danach nimmt es nur noch diesen
-- Schluessel. Risiko: wer beim ersten Kontakt dazwischensitzt, wird gemerkt
-- (Fingerabdruck mit dem vergleichen, den "tls_ca selbst" am Spiegel
-- ausgegeben hat). Der Abgleich beim Start merkt sich nie einen Schluessel.
-- "update quelle klartext an" erlaubt den Spiegel ohne TLS, aber nur,
-- solange es keine CA gibt, und nie beim Abgleich beim Start.
-- Einen aelteren Stand als den installierten nimmt update nur, wenn er mit
-- "update version <commit>" festgehalten ist.
-- Einstellungen: /etc/update.cfg (quelle, spiegel, klartext, repo, zweig).

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local ZIEL   = "/Apps"
local STAND  = fs.combine(ZIEL, ".update_stand")
local AUSWAHL = fs.combine(ZIEL, ".update_pakete")
local VERSION = fs.combine(ZIEL, ".update_version")
local INFO   = fs.combine(ZIEL, ".update_info")      -- installierter Commit, Zeit, Repo, Zweig
local CFG    = "/etc/update.cfg"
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

-- geladene Dateien Byte fuer Byte ablegen (auch Nicht-Lua-Dateien mit Umlauten)
local function schreibeRoh(datei, inhalt)
  local f = fs.open(datei, "wb"); f.write(inhalt); f.close()
end

-- Git-SHA: genau 40 Hex-Zeichen. Commits und Datei-SHAs kommen vom Spiegel
-- oder von GitHub und landen in Adressen und in /Apps/.update_version.
local function istSha(c)
  return type(c) == "string" and #c == 40 and c:match("^%x+$") ~= nil
end

-- Paketpfade bleiben in /Apps (fs.combine("/Apps", "../startup/x.lua") laege
-- ausserhalb): nur Buchstaben, Ziffern und _ - . /, kein "/" am Anfang, kein
-- Teil nur aus Punkten. CC entfernt beim Oeffnen Zeichen wie : ? | * und
-- Leerzeichen am Rand - aus ".:." oder " .." wuerde dort "..".
local function sichererPfad(p)
  if type(p) ~= "string" or #p > 200 or not p:match("^[%w_%.%-/]+$") or p:sub(1, 1) == "/" then
    return false
  end
  for teil in p:gmatch("[^/]+") do
    if teil:match("^%.+$") then return false end
  end
  return true
end

-- Commit-Zeit wie GitHub sie liefert (2026-12-01T10:00:00Z); so geschrieben
-- laesst sie sich als Text vergleichen
local function istDatum(d)
  return type(d) == "string" and d:match("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$") ~= nil
end

-- Sekunden seit 1970 (UTC) fuer ein solches Datum (os.time rechnet in Ortszeit)
local function sekunden(d)
  local j, m, t, h, mi, s = d:match("^(%d+)%-(%d+)%-(%d+)T(%d+):(%d+):(%d+)Z$")
  j, m = tonumber(j), tonumber(m)
  if m <= 2 then j, m = j - 1, m + 12 end -- Jahr ab Maerz: der Schalttag liegt am Ende
  local tage = 365 * j + math.floor(j / 4) - math.floor(j / 100) + math.floor(j / 400)
    + math.floor((153 * (m - 3) + 2) / 5) + tonumber(t) - 719469
  return tage * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(s)
end

-- Zeit fuer den Schutz vor Rueckschritten: nur ein gueltiges Datum, hoechstens
-- einen Tag in der Zukunft. Ein Commit von einem Rechner, dessen Uhr vorgeht
-- (oder mit erfundener Zeit), blockierte sonst alle spaeteren Updates.
local function commitZeit(d)
  if not istDatum(d) or sekunden(d) > os.epoch("utc") / 1000 + 86400 then return nil end
  return d
end

-- ================= Einstellungen =================
local cfg = lade(CFG)
if type(cfg) ~= "table" then cfg = {} end
local REPO    = type(cfg.repo) == "string" and cfg.repo or "Celestial0579/craftos-apps"
local ZWEIG   = type(cfg.zweig) == "string" and cfg.zweig or "main"
local SPIEGEL = type(cfg.spiegel) == "string" and cfg.spiegel or "git.mc"
local QUELLE  = (cfg.quelle == "github" or cfg.quelle == "spiegel") and cfg.quelle or "auto"
local CA_DA   = fs.exists("/etc/tls_ca.pub")
-- Klartext zum Spiegel nur, solange es keine CA gibt: mit CA immer TLS
local KLARTEXT = cfg.klartext == true and not CA_DA
-- Ohne CA: TLS per TOFU, wenn tls.lua installiert ist
local okTls, TLS = pcall(require, "tls")
if not okTls or type(TLS) ~= "table" then TLS = nil end
local function tofuSchluessel()
  return TLS and not CA_DA and TLS.tofuListe()[SPIEGEL:lower()] or nil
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

if befehl == "quelle" then
  local a, b = args[2] and args[2]:lower(), args[3] and args[3]:lower()
  if a == "auto" or a == "github" then
    cfg.quelle = a
  elseif a == "spiegel" and (not b or b:match("^[%w%.%-]+$")) then
    cfg.quelle = "spiegel"
    if b then cfg.spiegel = b end
  elseif a == "klartext" and (b == "an" or b == "aus") then
    cfg.klartext = b == "an" or nil
  elseif a then
    printError("update quelle auto | github | spiegel [name] | klartext an|aus")
    return
  end
  if a then
    if not fs.exists("/etc") then fs.makeDir("/etc") end
    speichere(CFG, cfg)
  end
  print("Quelle: " .. (cfg.quelle or "auto") .. "  (auto = erst Git-Spiegel, dann GitHub)")
  print("Git-Spiegel: " .. (cfg.spiegel or "git.mc") .. ", "
    .. (CA_DA and "nur verschluesselt (TLS)"
      or (cfg.klartext == true and "Klartext erlaubt (keine CA), nicht beim Start"
        or (TLS and ("verschluesselt ohne CA (TOFU), Schluessel "
          .. (tofuSchluessel() and TLS.fingerabdruck(tofuSchluessel()) or "noch nicht gemerkt")))
        or "aus - tls.lua fehlt")))
  if cfg.klartext == true and CA_DA then
    print("(klartext an gilt nur ohne CA - mit /etc/tls_ca.pub immer TLS)")
  end
  local v = lade(VERSION)
  if type(v) == "table" and istSha(v.commit) then
    print("Festgehalten: Stand " .. v.commit:sub(1, 7) .. " (update version aktuell)")
  end
  return
end

-- ================= GitHub =================
local KOPF = { ["User-Agent"] = "craftos-apps-update" }

local function holeText(url)
  local r, fehler, antwort = http.get({ url = url, headers = KOPF, binary = true })
  if not r then
    local code = antwort and antwort.getResponseCode and antwort.getResponseCode()
    if antwort then antwort.close() end
    return nil, tostring(fehler) .. (code and (" (HTTP " .. code .. ")") or "")
  end
  local t = r.readAll() or ""
  r.close()
  return t
end

local function holeJson(url)
  local t, fehler = holeText(url)
  if not t then return nil, fehler end
  local daten = textutils.unserializeJSON(t)
  if type(daten) ~= "table" then return nil, "Antwort ist kein JSON" end
  return daten
end

local function rohUrl(commit, pfad)
  return "https://raw.githubusercontent.com/" .. REPO .. "/" .. commit .. "/" .. pfad
end

-- Eine Quelle: { name, commit, remote = { [pfad] = blob-sha }, hole = function(pfad) }
local function quelleGithub(wunsch)
  if not http then return nil, "HTTP ist abgeschaltet" end
  local sha = wunsch
  if not sha then
    local ref, fehler = holeJson("https://api.github.com/repos/" .. REPO .. "/git/ref/heads/" .. ZWEIG)
    sha = ref and type(ref.object) == "table" and ref.object.sha
    if not istSha(sha) then
      return nil, "GitHub nicht erreichbar: " .. tostring(fehler or "Zweig unbekannt")
        .. " (ohne Anmeldung 60 Abfragen pro Stunde und Server)"
    end
  end
  local baum, fehler = holeJson("https://api.github.com/repos/" .. REPO .. "/git/trees/" .. sha .. "?recursive=1")
  if not baum or type(baum.tree) ~= "table" then return nil, "Dateiliste nicht lesbar: " .. tostring(fehler) end
  local q = { name = "GitHub", commit = sha, remote = {} }
  for _, e in ipairs(baum.tree) do
    if e.type == "blob" and type(e.path) == "string" then q.remote[e.path] = e.sha end
  end
  function q.hole(pfad) return holeText(rohUrl(sha, pfad)) end
  return q
end

-- ================= Git-Spiegel (CC-Netz) =================
local netzGrund = "kein Netz eingerichtet (/etc/netz.cfg)"

-- Beim Abgleich beim Start (update auto, "leise") nie Klartext und ohne CA
-- nur mit schon gemerktem Schluessel: sonst koennte jeder, der sich git.mc
-- nennt, unbemerkt Programme auf alle Computer bringen
local function spiegelMoeglich()
  if QUELLE == "github" then return false end
  if CA_DA then return true end
  if KLARTEXT then return not leise end
  return TLS ~= nil and (not leise or tofuSchluessel() ~= nil)
end

-- Verbindung zum Spiegel: { name, anfrage(pfad, extra), staende() } oder nil, fehler
local function spiegel(ip)
  if QUELLE == "github" then return nil, "abgeschaltet (update quelle)" end
  if not spiegelMoeglich() then
    if KLARTEXT then return nil, "beim Start nicht im Klartext (update von Hand starten)" end
    if not TLS then return nil, "nur mit TLS - tls.lua fehlt (update installiere browser)" end
    return nil, "beim Start nur mit gemerktem Schluessel (ohne CA: einmal update von Hand starten)"
  end
  if not ip then return nil, netzGrund end
  local okC, cttp = pcall(require, "cttp")
  if not okC or type(cttp) ~= "table" then return nil, "cttp.lua fehlt (update installiere browser)" end
  -- mit CA nur cttps: ein Angreifer kann TLS nicht abschalten
  local basis = (KLARTEXT and "cttp://" or "cttps://") .. SPIEGEL
  local repoFelder = "repo=" .. cttp.kodiere(REPO) .. "&zweig=" .. cttp.kodiere(ZWEIG)
  local sp = { name = SPIEGEL }
  local gewarnt = false
  function sp.anfrage(pfad, extra)
    local a, fehler = cttp.hole(ip, basis .. pfad .. "?" .. repoFelder .. (extra or ""), { sekunden = 20 })
    if not a then return nil, fehler end
    sp.name = SPIEGEL .. (a.tls and " (TLS)" or " (Klartext)")
    if a.tofu == "neu" then
      print("Neuer Schluessel fuer " .. SPIEGEL .. " gemerkt (TOFU, ohne CA), Fingerabdruck "
        .. tostring(a.fingerabdruck) .. ". Mit dem Fingerabdruck am Spiegel vergleichen (tls_ca selbst).")
    end
    if not a.tls and not gewarnt then
      gewarnt = true
      printError("Warnung: " .. SPIEGEL .. " antwortet ohne TLS - Programme koennen unterwegs veraendert werden.")
    end
    if a.status ~= 200 then return nil, a.status .. " " .. tostring(a.inhalt):sub(1, 60) end
    return a.inhalt
  end
  function sp.staende()
    local t, fehler = sp.anfrage("/staende")
    local l = t and textutils.unserializeJSON(t)
    if type(l) ~= "table" then return nil, fehler or "Liste unlesbar" end
    return l
  end
  return sp
end

local function quelleSpiegel(ip, wunsch)
  local sp, fehler = spiegel(ip)
  if not sp then return nil, fehler end
  local text
  text, fehler = sp.anfrage("/stand", wunsch and ("&stand=" .. wunsch) or nil)
  if not text then return nil, fehler end
  local st = textutils.unserializeJSON(text)
  if type(st) ~= "table" or not istSha(st.commit) or type(st.alle) ~= "table" then
    return nil, "Stand unlesbar"
  end
  if wunsch and st.commit ~= wunsch then return nil, "anderer Stand geliefert" end
  local gespiegelt = type(st.gespiegelt) == "table" and st.gespiegelt or {}
  local q = { name = sp.name, commit = st.commit, remote = st.alle,
    datum = commitZeit(st.datum) }
  function q.hole(pfad)
    local groesse, sha = tonumber(gespiegelt[pfad]), q.remote[pfad]
    if not groesse or not istSha(sha) then
      -- nicht auf dem Spiegel (er spiegelt nur ausgewaehlte Pakete): von GitHub, ohne API
      if http then return holeText(rohUrl(q.commit, pfad)) end
      return nil, "nicht auf dem Git-Spiegel"
    end
    local inhalt, f = sp.anfrage("/objekt/" .. sha)
    if inhalt and groesse >= 0 and #inhalt ~= groesse then
      return nil, "unvollstaendig (" .. #inhalt .. " von " .. groesse .. " Byte)"
    end
    return inhalt, f
  end
  return q
end

local function waehleQuelle(ip, wunsch)
  local gruende = {}
  if QUELLE ~= "github" then
    local q, fehler = quelleSpiegel(ip, wunsch)
    if q then return q end
    gruende[#gruende + 1] = "Git-Spiegel " .. SPIEGEL .. ": " .. tostring(fehler)
    if QUELLE == "spiegel" then return nil, gruende end
  end
  local q, fehler = quelleGithub(wunsch)
  if q then
    if #gruende > 0 and spiegelMoeglich() then sag(gruende[1] .. " - nehme GitHub.") end
    return q
  end
  gruende[#gruende + 1] = tostring(fehler)
  return nil, gruende
end

-- ================= Abgleich =================
local function haupt(ip)
  local fest = lade(VERSION)
  local wunsch = type(fest) == "table" and istSha(fest.commit) and fest.commit or nil

  if befehl == "version" then
    local w = args[2] and args[2]:lower()
    if w == "aktuell" or w == "neueste" then
      if fs.exists(VERSION) then fs.delete(VERSION) end
      print("Folge wieder dem neuesten Stand.")
      wunsch = nil
    else
      local sp, fehler = spiegel(ip)
      local liste
      if sp then liste, fehler = sp.staende() end
      if not w then
        if not liste then printError("Staende gibt es nur auf dem Git-Spiegel: " .. tostring(fehler)); return end
        for _, s in ipairs(liste) do
          if type(s) == "table" and istSha(s.commit) then
            print((s.commit == wunsch and "* " or "  ") .. s.commit:sub(1, 7) .. " "
              .. tostring(s.datum or ""):sub(1, 10) .. " " .. tostring(s.nachricht or ""))
          end
        end
        if not wunsch then print("(es gilt der neueste Stand)") end
        print("Festhalten: update version <commit>, zurueck: update version aktuell")
        return
      end
      local voll = istSha(w) and w or nil
      if not voll and #w >= 4 and w:match("^%x+$") then
        for _, s in ipairs(liste or {}) do
          if type(s) == "table" and istSha(s.commit) and s.commit:sub(1, #w) == w then
            voll = s.commit
            break
          end
        end
      end
      if not voll then
        printError("Stand " .. w .. " unbekannt" .. (liste and " (update version zeigt die Liste)."
          or " - ohne Git-Spiegel den ganzen Commit (40 Zeichen) angeben."))
        return
      end
      speichere(VERSION, { commit = voll })
      print("Halte Stand " .. voll:sub(1, 7) .. " fest (zurueck: update version aktuell).")
      wunsch = voll
    end
  end

  local quelle, gruende = waehleQuelle(ip, wunsch)
  if not quelle then
    for _, g in ipairs(gruende) do printError(g) end
    return
  end
  local remote = quelle.remote       -- Pfad -> Blob-SHA

  -- Paketliste aus dem Repo (vom selben Stand)
  local pakete
  do
    local text, f = quelle.hole("pakete.lua")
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
  local BEFEHLE = { liste = true, installiere = true, entferne = true, test = true, aufraeumen = true, leise = true,
                    version = true }
  local NUR_ANZEIGE = { test = true, aufraeumen = true, version = true }
  local listeText = befehl == "liste" and args[2] == "text"

  -- Rueckgabe: Auswahl, dazu true, wenn die Liste gezeigt wurde;
  -- nil bei einem unbekannten Befehl auf einem neuen Geraet
  local function ersteAuswahl()
    -- Umstieg vom alten Updater (alles installiert): behalten, was da ist
    if next(stand) then
      local t = {}
      for _, n in ipairs(sichtbarePakete()) do
        for _, d in ipairs(pakete[n].dateien) do
          if sichererPfad(d) and fs.exists(fs.combine(ZIEL, d)) then t[#t + 1] = n; break end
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
    -- update version ohne Auswahl: Stand ist gemerkt, abgeglichen wird erst
    -- mit der Auswahl beim naechsten "update"
    if befehl == "version" then print("Pakete waehlen und abgleichen: update"); return end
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
  local gewollt, unsicher = {}, {}
  do
    local gesehen = {}
    local function nimm(n)
      if gesehen[n] or not pakete[n] then return end
      gesehen[n] = true
      for _, d in ipairs(pakete[n].dateien or {}) do
        if sichererPfad(d) then gewollt[d] = true else unsicher[#unsicher + 1] = tostring(d) end
      end
      for _, b in ipairs(pakete[n].braucht or {}) do nimm(b) end
    end
    nimm("basis")
    for _, n in ipairs(auswahl) do nimm(n) end
  end
  if #unsicher > 0 then
    printError("Paketliste: Pfade ausserhalb von /Apps abgelehnt: " .. table.concat(unsicher, ", "))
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
      if sichererPfad(pfad) and pfad:match("%.lua$") and not pfad:find("/")
        and fs.exists("/" .. pfad) and not fs.isDir("/" .. pfad) then
        alte[#alte + 1] = pfad
      end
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

  local woher = quelle.commit:sub(1, 7) .. (wunsch and " (festgehalten)" or "") .. " von " .. quelle.name

  -- Nie unbemerkt zurueck: Liefert die Quelle einen Commit, der aelter ist als
  -- der installierte, bleibt alles, wie es ist (z. B. ein Spiegel, der noch
  -- nicht nachgezogen hat). Festgehaltene Staende sind ausgenommen. Die Zeit
  -- kennt update nur von Staenden vom Spiegel. Verglichen wird nur im selben
  -- Repo und Zweig: eine andere Geschichte ist kein Rueckschritt.
  local info = lade(INFO)
  local infoZeit = type(info) == "table" and commitZeit(info.datum)
  if not wunsch and infoZeit and istSha(info.commit) and info.repo == REPO and info.zweig == ZWEIG
    and quelle.datum and quelle.commit ~= info.commit and quelle.datum < infoZeit then
    local function zeit(d) return (d:sub(1, 16):gsub("T", " ")) end
    printError(quelle.name .. " liefert " .. quelle.commit:sub(1, 7) .. " vom " .. zeit(quelle.datum)
      .. ", aelter als der installierte Stand " .. info.commit:sub(1, 7) .. " vom " .. zeit(info.datum)
      .. " - bleibe dabei (aelteren Stand holen: update version <commit>).")
    return
  end

  if befehl == "test" then
    print("Stand " .. woher .. ", Pakete: " .. table.concat(auswahl, ", "))
    for _, p in ipairs(laden) do print((stand[p] and "  geaendert: " or "  neu:       ") .. p) end
    for _, p in ipairs(loeschen) do print("  entfernt:  " .. p) end
    if #laden + #loeschen == 0 then print("Alles aktuell.") end
    for pfad in pairs(remote) do
      local drin = pfad == "pakete.lua" or not pfad:match("%.lua$")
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
    local inhalt, f = quelle.hole(pfad)
    if inhalt then
      local ziel = fs.combine(ZIEL, pfad)
      local ordner = fs.getDir(ziel)
      if ordner ~= "" and not fs.exists(ordner) then fs.makeDir(ordner) end
      schreibeRoh(ziel, inhalt)
      stand[pfad] = remote[pfad]
      ok = ok + 1
      sag("ok")
    else
      fehlgeschlagen = fehlgeschlagen + 1
      if leise then printError("Update " .. pfad .. ": " .. tostring(f)) else printError(tostring(f)) end
    end
  end
  local entfernt = 0
  for _, pfad in ipairs(loeschen) do
    -- nur innerhalb von /Apps loeschen (der Stand koennte von aussen veraendert sein)
    if sichererPfad(pfad) then
      local ziel = fs.combine(ZIEL, pfad)
      if fs.exists(ziel) then fs.delete(ziel) end
      sag("Entfernt: " .. pfad)
      entfernt = entfernt + 1
    end
    stand[pfad] = nil
  end
  speichere(STAND, stand)
  if fehlgeschlagen == 0 then
    speichere(INFO, { commit = quelle.commit, datum = quelle.datum, repo = REPO, zweig = ZWEIG })
  end
  pfadEinrichten()

  -- Standard: Autostart einschalten, ausser er wurde bewusst abgeschaltet
  if not fs.exists(AUTO_START) and not fs.exists(AUTO_AUS) then
    schreibe(AUTO_START, 'shell.run("/Apps/update.lua", "leise")\n')
    sag("Automatischer Abgleich beim Start eingeschaltet (abschalten: update auto aus).")
  end

  if ok + entfernt > 0 or not leise then
    print("Update " .. woher .. ": " .. ok .. " geladen, " .. entfernt .. " entfernt"
      .. (fehlgeschlagen > 0 and (", " .. fehlgeschlagen .. " Fehler") or "") .. ".")
  end
  if not leise and #auswahl == 0 then
    print("Noch keine Pakete gewaehlt - auswaehlen mit: update liste")
  end
end

-- ================= Start =================
-- Fuer den Git-Spiegel laeuft der Abgleich im IP-Stack: im gemeinsamen Dienst
-- des Desktops oder im eigenen - aber nur, wenn kein anderes Programm laeuft
-- (pro Computer darf nur ein Netzprogramm den Stack betreiben).
local ipMod
if spiegelMoeglich() and fs.exists(fs.combine(ZIEL, "ipstack.lua")) then
  local okI, m = pcall(require, "ipstack")
  if okI and type(m) == "table" then
    if m.istDienst then
      ipMod = m
    elseif not fs.exists("/etc/netz.cfg") then
      netzGrund = "kein Netz eingerichtet (/etc/netz.cfg)"
    elseif multishell and multishell.getCount() > 1 then
      netzGrund = "weitere Programme laufen - das Netz darf nur eines betreiben"
    else
      ipMod = m
    end
  end
end

if ipMod then
  local gelaufen, fehler = false, nil
  local okS, e = pcall(ipMod.starte, function()
    gelaufen = true
    local okH, eH = pcall(haupt, ipMod)
    if not okH then fehler = eH end
  end)
  if not gelaufen then
    netzGrund = "Netz nicht bereit: " .. tostring(e)
    haupt(nil)
  elseif fehler or not okS then
    printError(tostring(fehler or e))
  end
else
  haupt(nil)
end
