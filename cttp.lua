-- cttp.lua - Web-Protokoll CTTP/1.0 fuer Browser, Webserver und Git-Spiegel
--
-- Anfrage:  GET /pfad CTTP/1.0          Antwort:  CTTP/1.0 200 OK
--           Host: web.mc                          Inhalt-Typ: ccml | text | json
--           Laenge: 0                             Laenge: 1234
--           (Leerzeile, dann Inhalt)              (Leerzeile, dann Inhalt)
--
-- Erweiterungen:
--   CTTPS              dasselbe verschluesselt ueber TLS (tls.lua) auf TCP 443
--   Verbindung: halten Verbindung bleibt fuer weitere Anfragen offen (spart
--                      den TLS-Handshake bei jeder Seite)
--
-- Client:
--   local cttp = require("cttp")
--   local a, fehler = cttp.hole(ip, "web.mc/seite", { methode = "POST", felder = { name = "x" } })
--   a.status, a.typ, a.inhalt, a.tls, a.adresse ("cttps://web.mc/seite")
--   a.tofu = "neu": ohne CA, Server-Schluessel eben gemerkt (a.fingerabdruck)
-- Adressen:  cttps://name/pfad  nur verschluesselt
--            cttp://name/pfad   Klartext (ausser der Name ist als TLS-Server bekannt)
--            name/pfad          verschluesselt, wenn moeglich (siehe tls.verbindeAuto)
-- Server (innerhalb von ip.starte):
--   local info = cttp.server(ip, function(anfrage) return 200, "ccml", "# Hallo" end)
--   lauscht auf 80 und - wenn /etc/tls_server.key da ist - auf 443.

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local C = {}
C.PORT, C.TLS_PORT = 80, 443
C.MAX_ANFRAGE = 20000
C.TEXTE = {
  [200] = "OK", [304] = "Unveraendert", [400] = "Ungueltige Anfrage", [403] = "Verboten",
  [404] = "Nicht gefunden", [405] = "Nicht erlaubt", [500] = "Serverfehler", [503] = "Nicht bereit",
}
C.statistik = { neu = 0, wieder = 0 }

-- tls.lua erst laden, wenn es gebraucht wird (ccryptolib ist gross)
local tlsMod
function C.tls()
  if tlsMod == nil then
    local ok, m = pcall(require, "tls")
    tlsMod = ok and m or false
  end
  return tlsMod or nil
end

-- ================= Adressen =================
-- Liefert { schema = "cttp"|"cttps"|nil, host, port, pfad } oder nil, fehler.
-- basis: Adresse der aktuellen Seite fuer relative Links ("/pfad").
function C.zerlege(adresse, basis)
  adresse = tostring(adresse or "")
  local schema, rest = adresse:match("^(%a+)://(.*)$")
  if schema then
    schema = schema:lower()
    if schema ~= "cttp" and schema ~= "cttps" then return nil, "Unbekanntes Schema: " .. schema end
    adresse = rest
  end
  if adresse:sub(1, 1) == "/" then
    if not basis or not basis.host then return nil, "Adresse ohne Namen" end
    return { schema = schema or basis.schema, host = basis.host, port = basis.port, pfad = adresse }
  end
  local hostTeil, pfad = adresse:match("^([^/]+)(/.*)$")
  if not hostTeil then hostTeil, pfad = adresse, "/" end
  local host, port = hostTeil:match("^(.-):(%d+)$")
  if not host then host = hostTeil end
  if host == "" or not host:match("^[%w%.%-]+$") then return nil, "Ungueltige Adresse: " .. adresse end
  return { schema = schema, host = host:lower(), port = tonumber(port), pfad = pfad }
end

function C.adresse(z)
  return (z.schema and (z.schema .. "://") or "") .. z.host .. (z.port and (":" .. z.port) or "") .. z.pfad
end

function C.kodiere(s)
  return (tostring(s):gsub("[^%w%-_%.~]", function(c) return string.format("%%%02X", c:byte()) end))
end

function C.dekodiere(s)
  s = tostring(s or ""):gsub("+", " ")
  return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

function C.felderText(felder)
  local teile = {}
  for k, v in pairs(felder or {}) do teile[#teile + 1] = C.kodiere(k) .. "=" .. C.kodiere(v) end
  table.sort(teile)
  return table.concat(teile, "&")
end

function C.felderAus(text, felder)
  felder = felder or {}
  for paar in (text or ""):gmatch("[^&]+") do
    local k, v = paar:match("^([^=]*)=?(.*)$")
    if k and k ~= "" then felder[C.dekodiere(k)] = C.dekodiere(v) end
  end
  return felder
end

-- ================= Client =================
local offen = {}       -- "host:port:s|k" -> { s, zeit, info }
local ohneTls = {}     -- host -> Zeitpunkt (TLS-Port war zu; eine Weile nicht neu probieren)
local HALTEN = 10      -- Sekunden, die eine ungenutzte Verbindung offen bleibt

local function schluessel(host, port, mitTls) return host .. ":" .. port .. ":" .. (mitTls and "s" or "k") end

local function ausDemVorrat(k)
  local e = offen[k]
  offen[k] = nil
  if e and os.clock() - e.zeit < HALTEN and e.s:offen() then return e end
  if e then e.s:schliessen() end
end

function C.schliesseAlle()
  for k, e in pairs(offen) do e.s:schliessen(); offen[k] = nil end
end

-- Verbindung nach den TLS-Regeln aufbauen (oder eine gehaltene nehmen)
local function verbindung(ip, z, sekunden)
  local tls = C.tls()
  -- TLS geht mit CA oder ohne CA per TOFU (tls.lua): also immer, wenn tls.lua da ist
  local tlsDa = tls ~= nil
  local bekannt = tls and tls.bekannt(z.host)
  local modus
  if z.schema == "cttps" then
    modus = "tls"
  elseif z.schema == "cttp" or z.port then
    modus = (tlsDa and bekannt) and "tls" or "klar"     -- bekannte TLS-Server nie im Klartext
  else
    modus = tlsDa and "auto" or "klar"
    if modus == "auto" and not bekannt and ohneTls[z.host] and os.clock() - ohneTls[z.host] < 300 then
      modus = "klar"
    end
  end
  if modus == "tls" and not tls then return nil, "TLS nicht installiert (update installiere browser)" end
  local tlsPort = (modus == "tls" and z.port) or C.TLS_PORT
  local klarPort = z.port or C.PORT

  -- gehaltene Klartext-Verbindung nur, wenn ohnehin Klartext dran ist (sonst
  -- wuerde "auto" nach einem cttp://-Aufruf ohne TLS weitermachen)
  local e = (modus ~= "klar" and ausDemVorrat(schluessel(z.host, tlsPort, true)))
    or (modus == "klar" and ausDemVorrat(schluessel(z.host, klarPort, false)))
  if e then
    C.statistik.wieder = C.statistik.wieder + 1
    return e.s, e.info, true
  end
  local s, info, art
  if modus == "klar" then
    s, info = ip.tcpVerbinde(z.host, klarPort, sekunden)
    if s then info = { tls = false, port = klarPort } end
  else
    s, info, art = tls.verbindeAuto(ip, z.host, klarPort, tlsPort, sekunden, { modus = modus })
    if s and not info.tls and info.rueckfall then ohneTls[z.host] = os.clock() end
  end
  if not s then return nil, info, art end
  C.statistik.neu = C.statistik.neu + 1
  return s, info, false
end

local function leseAntwort(s, sekunden)
  local erste = s:zeile(sekunden)
  if not erste then return nil, "Keine Antwort vom Server." end
  local status = tonumber(erste:match("^CTTP/%S+%s+(%d+)"))
  if not status then return nil, "Keine CTTP-Antwort: " .. erste:sub(1, 40) end
  local kopf = {}
  while true do
    local zl = s:zeile(sekunden)
    if not zl then return nil, "Antwort unvollstaendig." end
    if zl == "" then break end
    local k, v = zl:match("^([^:]+):%s*(.*)$")
    if k then kopf[k:lower()] = v end
  end
  local laenge = tonumber(kopf["laenge"])
  local inhalt
  if laenge then
    -- grosse Dateien brauchen im Spiel Zeit (TCP bestaetigt jedes Segment)
    inhalt = s:lese(laenge, math.max(sekunden, 10 + laenge / 500))
    if #inhalt < laenge then
      return nil, "Antwort abgebrochen (" .. #inhalt .. " von " .. laenge .. " Zeichen)."
    end
  else
    inhalt = s:alles(sekunden)
  end
  return { status = status, typ = kopf["inhalt-typ"] or "text", inhalt = inhalt, kopf = kopf }
end

-- Holt eine Adresse. opt: { methode = "GET", felder = {..} | inhalt = text,
-- sekunden = 15, halten = true (Verbindung fuer weitere Anfragen behalten) }
-- Liefert { status, typ, inhalt, kopf, tls, zert, adresse, ziel } oder nil, fehler.
function C.hole(ip, adresse, opt)
  opt = opt or {}
  local z = type(adresse) == "table" and adresse or nil
  if not z then
    local err
    z, err = C.zerlege(adresse, opt.basis)
    if not z then return nil, err end
  end
  local methode = (opt.methode or "GET"):upper()
  local body = opt.inhalt or (methode == "POST" and C.felderText(opt.felder) or "")
  local sekunden = opt.sekunden or 15
  local halten = opt.halten ~= false
  for versuch = 1, 2 do
    local s, info, wieder = verbindung(ip, z, math.min(sekunden, 8))
    if not s then return nil, info end
    local kopf = { methode .. " " .. z.pfad .. " CTTP/1.0", "Host: " .. z.host, "Laenge: " .. #body }
    if halten then kopf[#kopf + 1] = "Verbindung: halten" end
    local a, err
    if s:senden(table.concat(kopf, "\n") .. "\n\n" .. body) then
      a, err = leseAntwort(s, sekunden)
    else
      err = "Senden fehlgeschlagen."
    end
    if a then
      if halten and (a.kopf["verbindung"] or ""):lower() == "halten" and s:offen() then
        offen[schluessel(z.host, info.port, info.tls)] = { s = s, zeit = os.clock(), info = info }
      else
        s:schliessen()
      end
      a.tls, a.zert, a.tofu, a.fingerabdruck = info.tls, info.zert, info.tofu, info.fingerabdruck
      -- eine gehaltene Verbindung meldet den neuen Schluessel nur einmal
      if info.tofu == "neu" then info.tofu = "bekannt" end
      a.ziel = { schema = info.tls and "cttps" or "cttp", host = z.host,
                 port = (info.port ~= (info.tls and C.TLS_PORT or C.PORT)) and info.port or nil, pfad = z.pfad }
      a.adresse = C.adresse(a.ziel)
      return a
    end
    s:schliessen()
    -- gehaltene Verbindung war schon zu: einmal neu verbinden (nur ohne Nebenwirkung)
    if not (wieder and methode == "GET") then return nil, err end
  end
end

-- ================= Server =================
-- handler(anfrage) -> status, typ, inhalt[, extraKopf]
-- anfrage = { methode, pfad, nurPfad, abfrage, kopf, inhalt, felder, absender, tls }
function C.bediene(s, handler, opt)
  opt = opt or {}
  local von = s:partner()
  local anzahl = 0
  while true do
    local erste = s:zeile(anzahl == 0 and 10 or 15)
    if not erste then break end
    local methode, pfad = erste:match("^(%u+)%s+(%S+)")
    local kopf = {}
    while true do
      local zl = s:zeile(10)
      if not zl or zl == "" then break end
      local k, v = zl:match("^([^:]+):%s*(.*)$")
      if k then kopf[k:lower()] = v end
    end
    local laenge = math.min(tonumber(kopf["laenge"]) or 0, C.MAX_ANFRAGE)
    local inhalt = laenge > 0 and s:lese(laenge, 15) or ""
    local status, typ, antwort, extra
    if not methode then
      status, typ, antwort = 400, "text", "Ungueltige Anfrage."
    else
      local nurPfad, abfrage = pfad:match("^([^%?]*)%??(.*)$")
      local anfrage = {
        methode = methode, pfad = pfad, nurPfad = nurPfad, abfrage = abfrage, kopf = kopf,
        inhalt = inhalt, felder = C.felderAus(abfrage, C.felderAus(inhalt)), absender = von,
        tls = opt.tls == true,
      }
      local ok
      ok, status, typ, antwort, extra = pcall(handler, anfrage)
      if not ok then status, typ, antwort = 500, "text", "Serverfehler: " .. tostring(status) end
    end
    antwort = tostring(antwort or "")
    local halten = methode ~= nil and (kopf["verbindung"] or ""):lower() == "halten" and anzahl < 100
    local zeilen = { "CTTP/1.0 " .. status .. " " .. (C.TEXTE[status] or ""), "Inhalt-Typ: " .. tostring(typ or "text"),
                     "Laenge: " .. #antwort }
    if halten then zeilen[#zeilen + 1] = "Verbindung: halten" end
    for k, v in pairs(extra or {}) do zeilen[#zeilen + 1] = k .. ": " .. tostring(v) end
    s:senden(table.concat(zeilen, "\n") .. "\n\n" .. antwort)
    anzahl = anzahl + 1
    if opt.log then opt.log(von, methode, pfad, status, opt.tls) end
    if not halten then break end
  end
  s:leeren(15)
  s:schliessen()
end

-- Startet die Lauscher als Prozesse (innerhalb von ip.starte).
-- opt: { port = 80 | false, tlsPort = 443 | false, log = fn(von, methode, pfad, status, tls) }
-- Liefert info { klar = port|nil, tls = port|nil, warnung = text, fehler = text }
function C.server(ip, handler, opt)
  opt = opt or {}
  local info = {}
  local function schleife(annehmen, schl)
    while true do
      local s = annehmen()
      if s then
        ip.prozess(function()
          local t = s
          if schl then t = C.tls().annehmen(s, schl) end
          if t then C.bediene(t, handler, { tls = schl ~= nil, log = opt.log }) end
        end, schl and "cttps" or "cttp")
      end
    end
  end
  local tlsPort = opt.tlsPort == nil and C.TLS_PORT or opt.tlsPort
  if tlsPort and fs.exists("/etc/tls_server.key") then
    local tls = C.tls()
    if not tls then
      info.fehler = "tls.lua fehlt - CTTPS aus (update installiere webserver)"
    else
      local l, err = tls.lausche(ip, tlsPort)
      if l then
        info.tls, info.warnung = tlsPort, l.warnung
        ip.prozess(function() schleife(function() return l:annehmenRoh() end, l.schluessel) end, "cttps-lauscher")
      else
        info.fehler = err
      end
    end
  end
  local port = opt.port == nil and C.PORT or opt.port
  if port then
    local l = ip.tcpLausche(port)
    info.klar = port
    ip.prozess(function() schleife(function() return l:annehmen() end, nil) end, "cttp-lauscher")
  end
  return info
end

return C
