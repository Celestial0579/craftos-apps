-- webserver.lua - Webserver (TCP-Port 80, Protokoll CTTP/1.0)
--
--   webserver <name> [port]      z. B.  webserver shop.mc
--
-- Mit TLS-Zertifikat (/etc/tls_server.key, siehe tls_ca) zusaetzlich
-- verschluesselt als CTTPS auf Port 443. Browser mit /etc/tls_ca.pub nehmen
-- dann automatisch die verschluesselte Verbindung.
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
local cttp = require("cttp")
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

local function antwort(a)
  local datei = dateiFuer(a.nurPfad)
  if not datei then
    return 404, "ccml", "@titel Nicht gefunden\n# 404\nDie Seite " .. sicher(a.nurPfad)
      .. " gibt es hier nicht.\n\n[Zur Startseite](/)"
  end
  if datei:sub(-4) == ".lua" then
    return skript(datei, { methode = a.methode, pfad = a.nurPfad, felder = a.felder, absender = a.absender,
                           verschluesselt = a.tls })
  end
  if a.methode ~= "GET" then return 405, "text", "Nur GET erlaubt." end
  local f = fs.open(datei, "r"); local inhalt = f.readAll() or ""; f.close()
  return 200, (datei:sub(-5) == ".ccml") and "ccml" or "text", inhalt
end

local function log(von, methode, pfad, status, mitTls)
  print(os.date("%H:%M:%S") .. " " .. tostring(von) .. (mitTls and " [TLS] " or " ")
    .. tostring(methode) .. " " .. tostring(pfad) .. " " .. tostring(status))
end

ip.starte(function()
  if ip.cfg.dhcp and not ip.meineIp() then printError("Keine IP-Adresse."); return end
  ip.prozess(function()
    local ok, fehler
    for _ = 1, 30 do          -- bis zu 60 s wiederholen
      ok, fehler = ip.dnsEintragen(name)
      if ok then print("Im DNS eingetragen."); return end
      sleep(2)
    end
    printError("DNS: " .. tostring(fehler))
  end, "dns-reg")
  local info = cttp.server(ip, antwort, { port = port, log = log })
  print("Webserver " .. name .. " auf " .. ip.meineIp() .. ":" .. port
    .. (info.tls and (", verschluesselt auf " .. info.tls) or "") .. " (Strg+T beendet)")
  if info.tls then
    print("TLS aktiv (cttps://" .. name .. "/).")
  else
    print("Ohne TLS - fuer CTTPS: tls_ca ausstellen ... " .. name .. ", als /etc/tls_server.key ablegen.")
  end
  if info.warnung then printError(info.warnung) end
  if info.fehler then printError("TLS: " .. info.fehler) end
  while true do os.pullEvent("webserver_ende") end
end)
