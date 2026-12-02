-- webserver.lua - Webserver (TCP-Port 80, Protokoll CTTP/1.0)
--
--   webserver <name> [port]      z. B.  webserver shop.mc
--
-- Liefert Dateien aus /www:
--   .ccml  Seiten im Seitenformat (siehe /www/hilfe.ccml)
--   .txt   reiner Text
--   .lua   Server-Skripte: bekommen "anfrage" (methode, pfad, felder,
--          absender) und geben den Seitentext zurueck. Zum Speichern:
--          daten.lade(name) / daten.speichere(name, wert). Siehe gaestebuch.lua.
-- Beim ersten Start wird eine Beispielseite mit Gaestebuch angelegt.
-- Der Name wird beim DNS-Server eingetragen.

local ip = require("ipstack")
local args = { ... }

local WWW, DATEN = "/www", "/www_daten"
local name = args[1]
local port = tonumber(args[2]) or 80
if not name then
  print("Aufruf: webserver <name> [port]")
  return
end

-- ================= Beispielseiten =================
local function schreibe(pfad, text)
  local f = fs.open(pfad, "w"); f.write(text); f.close()
end

if not fs.exists(WWW) then
  fs.makeDir(WWW)
  schreibe(fs.combine(WWW, "index.ccml"), table.concat({
    "@titel Willkommen",
    "# Willkommen auf " .. name,
    "Das ist die Startseite dieses Webservers. Du findest sie unter /www/index.ccml.",
    "",
    "## Seiten",
    "* [Gaestebuch](/gaestebuch) - ein Server-Skript mit Formular",
    "* [Seitenformat](/hilfe) - so schreibt man Seiten",
    "",
    "---",
    "{grau}Betrieben mit webserver.lua{}",
  }, "\n"))
  schreibe(fs.combine(WWW, "hilfe.ccml"), table.concat({
    "@titel Seitenformat",
    "# Seitenformat (ccml)",
    "Jede Zeile ist ein Absatz. Lange Zeilen werden umgebrochen.",
    "",
    "## Zeilen",
    "* # Text - grosse Ueberschrift",
    "* ## Text - kleine Ueberschrift",
    "* Stern und Leerzeichen am Anfang - Aufzaehlung",
    "* > Text - Zitat",
    "* --- - Trennlinie",
    "* @titel Text - Titel der Seite (oben im Browser)",
    "",
    "## Im Text",
    "* Link: [Text](ziel) - ziel ist /pfad oder name/pfad",
    "* Farbe: {rot}Text{} - Farben: weiss orange magenta hellblau gelb hellgruen rosa grau hellgrau cyan lila blau braun gruen rot",
    "",
    "## Formulare",
    "* ?feld name Beschriftung - Eingabefeld",
    "* ?passwort name Beschriftung - verdecktes Feld",
    "* ?knopf /ziel Text - schickt alle Felder an /ziel",
    "",
    "[Zurueck](/)",
  }, "\n"))
  schreibe(fs.combine(WWW, "gaestebuch.lua"), [[
-- Beispiel fuer ein Server-Skript
local liste = daten.lade("gaestebuch") or {}
local f = anfrage.felder
if anfrage.methode == "POST" and f.text and f.text ~= "" then
  table.insert(liste, 1, {
    name = sicher(f.name ~= "" and f.name or "Gast"):sub(1, 20),
    text = sicher(f.text):sub(1, 300),
    zeit = os.date("%d.%m. %H:%M"),
  })
  while #liste > 30 do table.remove(liste) end
  daten.speichere("gaestebuch", liste)
end
local s = { "@titel Gaestebuch", "# Gaestebuch", "?feld name Name", "?feld text Nachricht",
            "?knopf /gaestebuch Eintragen", "---" }
for _, e in ipairs(liste) do
  s[#s + 1] = "{gelb}" .. e.name .. "{} {grau}" .. e.zeit .. "{}"
  s[#s + 1] = e.text
  s[#s + 1] = ""
end
if #liste == 0 then s[#s + 1] = "Noch keine Eintraege." end
s[#s + 1] = "[Zurueck](/)"
return table.concat(s, "\n")
]])
  print("Beispielseiten in " .. WWW .. " angelegt.")
end
if not fs.exists(DATEN) then fs.makeDir(DATEN) end

-- ================= Hilfen =================
local function dekodiere(s)
  s = s:gsub("+", " ")
  return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

local function felderAus(text, felder)
  for paar in (text or ""):gmatch("[^&]+") do
    local k, v = paar:match("^([^=]*)=?(.*)$")
    if k and k ~= "" then felder[dekodiere(k)] = dekodiere(v) end
  end
  return felder
end

-- Steuerzeichen des Seitenformats aus Benutzereingaben entfernen
local function sicher(t)
  t = tostring(t or ""):gsub("[%[%]{}]", ""):gsub("\n", " ")
  t = t:gsub("^[#%?@>%*%-]+", "")
  return t
end

local function dateiFuer(pfad)
  local p = fs.combine(WWW, pfad)
  if p ~= "www" and p:sub(1, 4) ~= "www/" then return nil end   -- kein Ausbruch aus /www
  if fs.isDir(p) then
    for _, idx in ipairs({ "index.ccml", "index.lua", "index.txt" }) do
      if fs.exists(fs.combine(p, idx)) then return fs.combine(p, idx) end
    end
    return nil
  end
  if fs.exists(p) then return p end
  for _, e in ipairs({ ".ccml", ".lua", ".txt" }) do
    if fs.exists(p .. e) then return p .. e end
  end
end

local function sauberName(n) return (tostring(n):gsub("[^%w%-_]", "")):sub(1, 32) end

local function skript(datei, anfrage)
  local env = {
    string = string, table = table, math = math, tostring = tostring, tonumber = tonumber,
    pairs = pairs, ipairs = ipairs, type = type, select = select, pcall = pcall,
    textutils = { serialize = textutils.serialize, unserialize = textutils.unserialize },
    os = { date = os.date, time = os.time, epoch = os.epoch, day = os.day },
    anfrage = anfrage, sicher = sicher,
    daten = {
      lade = function(n)
        local p = fs.combine(DATEN, sauberName(n))
        if not fs.exists(p) then return nil end
        local f = fs.open(p, "r"); local t = textutils.unserialize(f.readAll() or ""); f.close()
        return t
      end,
      speichere = function(n, wert)
        local f = fs.open(fs.combine(DATEN, sauberName(n)), "w")
        f.write(textutils.serialize(wert)); f.close()
      end,
    },
  }
  local fn, fehler = loadfile(datei, "t", env)
  if not fn then return 500, "text", "Skriptfehler: " .. tostring(fehler) end
  local ok, erg = pcall(fn)
  if not ok then return 500, "text", "Skriptfehler: " .. tostring(erg) end
  if type(erg) == "table" then
    return erg.status or 200, erg.typ or "ccml", tostring(erg.inhalt or "")
  end
  return 200, "ccml", tostring(erg or "")
end

local TEXTE = { [200] = "OK", [404] = "Nicht gefunden", [405] = "Nicht erlaubt", [500] = "Serverfehler" }

local function antwort(methode, pfad, felder, absender)
  local nurPfad, abfrage = pfad:match("^([^%?]*)%??(.*)$")
  felderAus(abfrage, felder)
  local datei = dateiFuer(nurPfad)
  if not datei then
    return 404, "ccml", "@titel Nicht gefunden\n# 404\nDie Seite " .. sicher(nurPfad)
      .. " gibt es hier nicht.\n\n[Zur Startseite](/)"
  end
  if datei:sub(-4) == ".lua" then
    return skript(datei, { methode = methode, pfad = nurPfad, felder = felder, absender = absender })
  end
  if methode ~= "GET" then return 405, "text", "Nur GET erlaubt." end
  local f = fs.open(datei, "r"); local inhalt = f.readAll() or ""; f.close()
  return 200, (datei:sub(-5) == ".ccml") and "ccml" or "text", inhalt
end

local function bediene(s)
  local von = s:partner()
  local erste = s:zeile(10)
  if not erste then s:schliessen(); return end
  local methode, pfad = erste:match("^(%u+)%s+(%S+)")
  local laenge = 0
  while true do
    local z = s:zeile(10)
    if not z or z == "" then break end
    local k, v = z:match("^([^:]+):%s*(.*)$")
    if k and k:lower() == "laenge" then laenge = tonumber(v) or 0 end
  end
  local body = laenge > 0 and s:lese(math.min(laenge, 20000), 15) or ""
  local status, typ, inhalt
  if not methode then
    status, typ, inhalt = 400, "text", "Ungueltige Anfrage."
  else
    status, typ, inhalt = antwort(methode, pfad, felderAus(body, {}), von)
  end
  s:senden("CTTP/1.0 " .. status .. " " .. (TEXTE[status] or "") .. "\nInhalt-Typ: " .. typ
    .. "\nLaenge: " .. #inhalt .. "\n\n" .. inhalt)
  s:leeren(15)
  s:schliessen()
  print(os.date("%H:%M:%S") .. " " .. von .. " " .. tostring(methode) .. " " .. tostring(pfad) .. " " .. status)
end

ip.starte(function()
  if ip.cfg.dhcp and not ip.meineIp() then printError("Keine IP-Adresse."); return end
  print("Webserver " .. name .. " auf " .. ip.meineIp() .. ":" .. port .. " (Strg+T beendet)")
  ip.prozess(function()
    local ok, fehler
    for _ = 1, 30 do          -- bis zu 60 s wiederholen
      ok, fehler = ip.dnsEintragen(name)
      if ok then print("Im DNS eingetragen."); return end
      sleep(2)
    end
    printError("DNS: " .. tostring(fehler))
  end, "dns-reg")
  local l = ip.tcpLausche(port)
  while true do
    local s = l:annehmen()
    if s then ip.prozess(function() bediene(s) end, "cttp") end
  end
end)
