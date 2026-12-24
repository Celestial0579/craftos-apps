-- tls.lua - verschluesselte TCP-Verbindungen fuer das CraftOS-Netz
--
-- Angelehnt an TLS 1.3, mit ccryptolib (X25519, Ed25519, ChaCha20-Poly1305, BLAKE3):
--   1. Client -> Server: HELLO mit frischem X25519-Schluessel + Zufall
--   2. Server -> Client: frischer X25519-Schluessel, Zertifikat und Ed25519-
--      Unterschrift ueber den Handshake. Das Zertifikat hat die Root-CA
--      unterschrieben, deren oeffentlicher Schluessel in /etc/tls_ca.pub liegt.
--   3. Beide leiten je Richtung einen Schluessel ab. Jeder Datensatz ist
--      verschluesselt und gegen Aenderung geschuetzt; der Zaehler als Nonce
--      verhindert Wiederholen und Umordnen.
--
-- Sperrliste: Die CA kann Server-Schluessel sperren (tls_ca sperren). Die
-- unterschriebene Liste liegt in /etc/tls_sperrliste und hat eine laufende
-- Nummer. Der Client nennt im HELLO seine Nummer; hat der Server eine neuere
-- Liste, schickt er sie mit. Der Client prueft die CA-Unterschrift, speichert
-- sie und lehnt gesperrte Zertifikate ab. So verteilt sich eine neue Liste
-- von selbst, sobald sie auf einem Server liegt, den viele besuchen.
--
-- Vertrauen ohne CA (TOFU, "trust on first use", wie SSH known_hosts):
-- Hat ein Computer keine /etc/tls_ca.pub, merkt er sich beim ersten Kontakt
-- den Server-Schluessel unter dem Namen (oder der IP) in /etc/tls_tofu und
-- verlangt ihn danach immer wieder. Ein anderer Schluessel wird abgelehnt
-- (Hinweis auf einen Mithoerer oder einen neu eingerichteten Server; dann
-- mit "tls_ca vergessen <name>" loesen). Gemerkt wird erst, nachdem der
-- Server mit seiner Unterschrift bewiesen hat, dass er den Schluessel hat.
-- Server ohne CA erzeugen ihren Schluessel mit "tls_ca selbst".
-- Gibt es eine CA, gilt nur sie (TOFU ist dann aus).
--
-- API wie ein TCP-Socket aus ipstack:
--   local s, err, art = tls.verbinde(ip, ziel, port, sekunden, host, opt)
--         (art = "tcp": Server nicht erreichbar, "tls": Pruefung fehlgeschlagen)
--         opt.tofu = true: ohne CA per TOFU (sonst ohne CA Fehler "ca")
--         bei Erfolg: s, zert, tofu ("neu" | "bekannt" | nil = CA)
--   local s, info = tls.verbindeAuto(ip, ziel, port, tlsPort, sekunden, opt)
--         bevorzugt TLS, Klartext nur wenn der Server kein TLS anbietet
--   local l = tls.lausche(ip, port)   ->  l:annehmenRoh() + tls.annehmen(tcp, l.schluessel)
--   s:senden(text)  s:zeile(t)  s:empfangen(t)  s:offen()  s:partner()  s:schliessen()
--
-- Dateien:
--   /etc/tls_ca.pub      oeffentlicher CA-Schluessel (hex)   - auf allen Computern
--   /etc/tls_server.key  Server-Schluessel + Zertifikat      - nur auf dem Server
--   /etc/tls_ca.key      privater CA-Schluessel              - NUR am CA-Computer
--   /etc/tls_sperrliste  gesperrte Server-Schluessel (von der CA unterschrieben)
--   /etc/tls_bekannt     Namen, die schon einmal TLS gesprochen haben (nie mehr
--                        ohne TLS verbinden, wie HSTS im echten Netz)
--   /etc/tls_tofu        ohne CA: Name -> gemerkter Server-Schluessel (TOFU)
-- Verwaltung: tls_ca

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local x25519 = require("ccryptolib.x25519")
local ed25519 = require("ccryptolib.ed25519")
local aead = require("ccryptolib.aead")
local blake3 = require("ccryptolib.blake3")
local random = require("ccryptolib.random")

local T = {}
T.CA_PUB = "/etc/tls_ca.pub"
T.SERVER_KEY = "/etc/tls_server.key"
T.SPERRLISTE = "/etc/tls_sperrliste"
T.BEKANNT = "/etc/tls_bekannt"
T.TOFU = "/etc/tls_tofu"
T.VERSION = "cctls1"
T.MAX_SPERREN = 500

local function hex(s) return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end)) end
local function unhex(h)
  if type(h) ~= "string" or #h % 2 ~= 0 or not h:match("^%x*$") then return nil end
  return (h:gsub("%x%x", function(c) return string.char(tonumber(c, 16)) end))
end
T.hex, T.unhex = hex, unhex

-- Zufallsgenerator einmal je Programm starten. Auch ed25519.sign braucht ihn
-- (Nonce), deshalb vor jedem Unterschreiben aufrufen.
local zufallBereit = false
local function starteZufall()
  if not zufallBereit then
    random.initAuto()   -- Accelerator wenn vorhanden, sonst Timing-Entropie
    zufallBereit = true
  end
end

function T.zufall(n)
  starteZufall()
  return random.random(n)
end

local function lies(pfad)
  if not fs.exists(pfad) then return nil end
  local f = fs.open(pfad, "r")
  local t = f.readAll()
  f.close()
  return t
end
T.lies = lies

-- Schreibt erst in eine Nebendatei und tauscht dann aus: ein Absturz mitten
-- im Schreiben hinterlaesst keine halbe Datei.
local function schreibe(pfad, text)
  local dir = fs.getDir(pfad)
  if dir ~= "" and not fs.exists(dir) then fs.makeDir(dir) end
  local neu = pfad .. ".neu"
  local f = fs.open(neu, "w")
  f.write(text)
  f.close()
  if fs.exists(pfad) then fs.delete(pfad) end
  fs.move(neu, pfad)
end
T.schreibe = schreibe

-- Aenderungsstempel einer Datei (fuer Zwischenspeicher)
local function stempel(pfad)
  if not fs.exists(pfad) then return "-" end
  local ok, a = pcall(fs.attributes, pfad)
  if ok and type(a) == "table" then return tostring(a.modified) .. ":" .. tostring(a.size) end
  return "?:" .. tostring(fs.getSize(pfad))
end

local function zahl(x) return string.format("%.0f", tonumber(x) or 0) end

-- ================= Zertifikate =================
-- Zertifikat = { namen = {..}, pub = hex, bis = epoch-ms, sig = hex }
local function zertText(z)
  return T.VERSION .. "-cert:" .. table.concat(z.namen or {}, ",") .. ":" .. tostring(z.pub) .. ":" .. tostring(z.bis)
end

function T.zertPruefen(z, caPub, host)
  if type(z) ~= "table" or type(z.namen) ~= "table" then return false, "kein Zertifikat" end
  local pub, sig = unhex(z.pub), unhex(z.sig)
  if not pub or #pub ~= 32 or not sig or #sig ~= 64 then return false, "Zertifikat beschaedigt" end
  if not ed25519.verify(caPub, zertText(z), sig) then return false, "Zertifikat nicht von der CA" end
  if not tonumber(z.bis) or os.epoch("utc") > tonumber(z.bis) then return false, "Zertifikat abgelaufen" end
  local sperre = T.gesperrt(z)
  if sperre then
    return false, "Zertifikat gesperrt" .. ((sperre.grund or "") ~= "" and (" (" .. sperre.grund .. ")") or "")
  end
  if host then
    host = tostring(host):lower()
    for _, n in ipairs(z.namen) do
      if tostring(n):lower() == host then return true end
    end
    return false, "Zertifikat gilt nicht fuer " .. host
  end
  return true
end

-- Selbst unterschriebenes Zertifikat (fuer TOFU, ohne CA): der Server
-- unterschreibt Namen und Ablauf mit seinem eigenen Schluessel.
function T.selbstAusstellen(namen, tage)
  local sk = T.zufall(32)
  local pk = ed25519.publicKey(sk)
  local z = { namen = namen, pub = hex(pk), bis = os.epoch("utc") + (tage or 3650) * 86400000, selbst = true }
  z.sig = hex(ed25519.sign(sk, pk, zertText(z)))
  return sk, z
end

-- Pruefung ohne CA: Form, Ablauf, Name. Ein selbst unterschriebenes
-- Zertifikat muss zu seinem eigenen Schluessel passen. Ob der Schluessel der
-- richtige ist, entscheidet danach die Merkliste (T.tofuPruefen).
function T.zertPruefenTofu(z, host)
  if type(z) ~= "table" or type(z.namen) ~= "table" then return false, "kein Zertifikat" end
  local pub, sig = unhex(z.pub), unhex(z.sig)
  if not pub or #pub ~= 32 or not sig or #sig ~= 64 then return false, "Zertifikat beschaedigt" end
  if z.selbst and not ed25519.verify(pub, zertText(z), sig) then return false, "Zertifikat beschaedigt" end
  if not tonumber(z.bis) or os.epoch("utc") > tonumber(z.bis) then return false, "Zertifikat abgelaufen" end
  if host then
    host = tostring(host):lower()
    for _, n in ipairs(z.namen) do
      if tostring(n):lower() == host then return true end
    end
    return false, "Zertifikat gilt nicht fuer " .. host
  end
  return true
end

function T.zertAusstellen(caSk, caPk, namen, pubHex, tage)
  local z = { namen = namen, pub = pubHex, bis = os.epoch("utc") + (tage or 365) * 86400000 }
  starteZufall()
  z.sig = hex(ed25519.sign(caSk, caPk, zertText(z)))
  return z
end

function T.caPub()
  local h = lies(T.CA_PUB)
  local pub = h and unhex(h:match("%x+") or "")
  if not pub or #pub ~= 32 then return nil, "Kein CA-Schluessel in " .. T.CA_PUB end
  return pub
end

-- ================= Sperrliste =================
-- { v = "cctls1-crl", nr = 3, zeit = epoch-ms,
--   gesperrt = { { pub = hex, zeit = epoch-ms, bis = epoch-ms|0, grund = text }, ... },
--   sig = hex }   (Ed25519 der CA ueber T.sperrlisteText)
-- Gesperrt wird der oeffentliche Schluessel eines Servers: tls_ca erzeugt fuer
-- jedes Zertifikat einen neuen Schluessel, das trifft also genau dieses.
local CRL_VERSION = T.VERSION .. "-crl"

-- Grund ohne Trennzeichen und Zeilenumbrueche, damit der unterschriebene Text
-- eindeutig bleibt und die Liste in eine Handshake-Zeile passt
function T.sperrGrund(t)
  return (tostring(t or ""):gsub("[^%w %.%-_/]", ""):sub(1, 60))
end

function T.sperrlisteText(l)
  local e = {}
  for _, s in ipairs(l.gesperrt or {}) do
    e[#e + 1] = table.concat({ tostring(s.pub):lower(), zahl(s.zeit), zahl(s.bis), T.sperrGrund(s.grund) }, ",")
  end
  table.sort(e)
  return CRL_VERSION .. "|" .. zahl(l.nr) .. "|" .. zahl(l.zeit) .. "|" .. table.concat(e, ";")
end

function T.sperrlisteSignieren(caSk, caPk, l)
  l.v = CRL_VERSION
  starteZufall()
  l.sig = hex(ed25519.sign(caSk, caPk, T.sperrlisteText(l)))
  return l
end

function T.sperrlistePruefen(l, caPub)
  if type(l) ~= "table" or l.v ~= CRL_VERSION then return false, "keine Sperrliste" end
  local nr = tonumber(l.nr)
  if not nr or nr < 1 or nr % 1 ~= 0 then return false, "Sperrliste ohne gueltige Nummer" end
  if type(l.gesperrt) ~= "table" or #l.gesperrt > T.MAX_SPERREN then return false, "Sperrliste beschaedigt" end
  for _, s in ipairs(l.gesperrt) do
    if type(s) ~= "table" or type(s.pub) ~= "string" or #s.pub ~= 64 or not s.pub:match("^%x+$")
      or (s.grund ~= nil and T.sperrGrund(s.grund) ~= s.grund) then
      return false, "Sperrliste beschaedigt"
    end
  end
  local sig = unhex(l.sig)
  if not sig or #sig ~= 64 then return false, "Sperrliste ohne Unterschrift" end
  if not ed25519.verify(caPub, T.sperrlisteText(l), sig) then return false, "Sperrliste nicht von der CA" end
  return true
end

-- Nur die Felder, die zur Liste gehoeren (fuer Datei und Handshake)
local function sperrlisteKopie(l)
  local g = {}
  for i, s in ipairs(l.gesperrt) do
    g[i] = { pub = s.pub:lower(), zeit = tonumber(s.zeit) or 0, bis = tonumber(s.bis) or 0, grund = s.grund }
  end
  return { v = l.v, nr = tonumber(l.nr), zeit = tonumber(l.zeit) or 0, gesperrt = g, sig = l.sig }
end

local crl = { stempel = nil, liste = nil, index = {} }

-- Geladene und gepruefte Sperrliste (oder nil). Wird neu gelesen, sobald sich
-- die Datei aendert; die Unterschrift wird dabei jedes Mal geprueft.
function T.sperrliste()
  local st = stempel(T.SPERRLISTE) .. "|" .. stempel(T.CA_PUB)
  if st == crl.stempel then return crl.liste end
  local liste, index = nil, {}
  local caPub = T.caPub()
  local t = caPub and lies(T.SPERRLISTE)
  local l = t and textutils.unserialize(t)
  if l and T.sperrlistePruefen(l, caPub) then
    liste = sperrlisteKopie(l)
    for _, s in ipairs(liste.gesperrt) do index[s.pub] = s end
  end
  crl.stempel, crl.liste, crl.index = st, liste, index
  return liste
end

function T.sperrlisteNr()
  local l = T.sperrliste()
  return l and l.nr or 0
end

-- Sperreintrag fuer ein Zertifikat (oder nil)
function T.gesperrt(z)
  if type(z) ~= "table" or type(z.pub) ~= "string" then return nil end
  T.sperrliste()
  return crl.index[z.pub:lower()]
end

-- Uebernimmt eine Liste (vom Server mitgeschickt oder von Diskette), wenn sie
-- von der CA stammt und neuer ist als die eigene. Liefert true oder false, grund.
function T.sperrlisteUebernehmen(l)
  local caPub, err = T.caPub()
  if not caPub then return false, err end
  local ok, perr = T.sperrlistePruefen(l, caPub)
  if not ok then return false, perr end
  if tonumber(l.nr) <= T.sperrlisteNr() then return false, "nicht neuer als die eigene Liste" end
  schreibe(T.SPERRLISTE, textutils.serialize(sperrlisteKopie(l)))
  crl.stempel = nil
  return true
end

-- ================= Bekannte TLS-Server =================
-- Wer einmal mit gueltigem Zertifikat geantwortet hat, steht hier. Fuer diese
-- Namen gibt es keinen Rueckfall auf Klartext mehr (sonst koennte ein
-- Angreifer TLS einfach blockieren).
local bekannt = { stempel = nil, namen = {} }

local function ladeBekannt()
  local st = stempel(T.BEKANNT)
  if st ~= bekannt.stempel then
    local namen = {}
    for z in ((lies(T.BEKANNT) or "") .. "\n"):gmatch("([^\n]*)\n") do
      local n = z:match("^%s*(%S+)")
      if n and n:sub(1, 1) ~= "#" then namen[n:lower()] = true end
    end
    bekannt.stempel, bekannt.namen = st, namen
  end
  return bekannt.namen
end

function T.bekannt(name)
  return type(name) == "string" and ladeBekannt()[name:lower()] == true
end

-- Nur Namen und Adressen (Buchstaben, Ziffern, ". - _"): ein Zeilenumbruch
-- im Namen wuerde sonst weitere Eintraege in die Datei schreiben.
-- Liefert true, wenn der Name eingetragen wurde.
function T.merke(name)
  if type(name) ~= "string" or #name > 253 or not name:match("^[%w%.%-_]+$") or T.bekannt(name) then
    return false
  end
  local f = fs.open(T.BEKANNT, fs.exists(T.BEKANNT) and "a" or "w")
  if not f then
    if not fs.exists(fs.getDir(T.BEKANNT)) then fs.makeDir(fs.getDir(T.BEKANNT)) end
    f = fs.open(T.BEKANNT, "w")
  end
  f.write(name:lower() .. "\n")
  f.close()
  bekannt.stempel = nil
  return true
end

function T.vergiss(name)
  if not T.bekannt(name) then return false end
  local rest = {}
  for n in pairs(ladeBekannt()) do if n ~= name:lower() then rest[#rest + 1] = n end end
  table.sort(rest)
  schreibe(T.BEKANNT, #rest > 0 and (table.concat(rest, "\n") .. "\n") or "")
  bekannt.stempel = nil
  return true
end

-- ================= TOFU: gemerkte Server-Schluessel =================
-- /etc/tls_tofu: je Zeile "<name> <schluessel-hex>". Name = DNS-Name oder IP.
local function gueltigerName(name)
  return type(name) == "string" and #name <= 253 and name:match("^[%w%.%-_]+$") ~= nil
end

local function ladeTofu()
  local t = {}
  for z in ((lies(T.TOFU) or "") .. "\n"):gmatch("([^\n]*)\n") do
    local n, k = z:match("^(%S+)%s+(%x+)%s*$")
    if n and gueltigerName(n) and #k == 64 then t[n:lower()] = k:lower() end
  end
  return t
end

local function speichereTofu(t)
  local namen = {}
  for n in pairs(t) do namen[#namen + 1] = n end
  table.sort(namen)
  local zeilen = {}
  for _, n in ipairs(namen) do zeilen[#zeilen + 1] = n .. " " .. t[n] end
  schreibe(T.TOFU, #zeilen > 0 and (table.concat(zeilen, "\n") .. "\n") or "")
end

-- Kurzer Fingerabdruck zum Vergleichen am Bildschirm (BLAKE3 des Schluessels)
function T.fingerabdruck(pubHex)
  local pub = unhex(pubHex)
  if not pub then return "?" end
  local h = hex(blake3.digest(pub)):sub(1, 20)
  return (h:gsub("(%x%x%x%x)", "%1 "):gsub("%s$", ""))
end

function T.tofuListe() return ladeTofu() end

function T.tofuVergessen(name)
  if type(name) ~= "string" then return false end
  local t = ladeTofu()
  if not t[name:lower()] then return false end
  t[name:lower()] = nil
  speichereTofu(t)
  return true
end

-- Vergleicht den Schluessel mit der Merkliste. Unbekannter Name: merken.
-- Rueckgabe: "neu" | "bekannt" oder nil, fehler
function T.tofuPruefen(name, pubHex)
  if not gueltigerName(name) then return nil, "ungueltiger Name fuer TOFU: " .. tostring(name) end
  pubHex = tostring(pubHex):lower()
  local t = ladeTofu()
  local alt = t[name:lower()]
  if alt == pubHex then return "bekannt" end
  if alt then
    return nil, "Schluessel von " .. name .. " hat sich geaendert (gemerkt " .. T.fingerabdruck(alt)
      .. ", jetzt " .. T.fingerabdruck(pubHex) .. "). Moeglicher Mithoerer! Ist der Server "
      .. "wirklich neu eingerichtet: tls_ca vergessen " .. name
  end
  t[name:lower()] = pubHex
  speichereTofu(t)
  return "neu"
end

-- ================= Datensaetze =================
local function nonce(zaehler)
  local t, n = {}, zaehler
  for i = 1, 8 do t[i] = string.char(n % 256); n = math.floor(n / 256) end
  return "\0\0\0\0" .. table.concat(t)
end

local function kanal(tcp, keyRaus, keyRein)
  local raus, rein = 0, 0
  local puffer, roh = "", ""
  local kaputt = false
  local s = {}

  -- holt einen Datensatz (true) oder Ende/Zeitablauf/Manipulation (false)
  local function holeRecord(sekunden)
    while true do
      local p = roh:find("\n", 1, true)
      if p then
        local bin = unhex(roh:sub(1, p - 1))
        roh = roh:sub(p + 1)
        local klar = bin and #bin >= 16 and aead.decrypt(keyRein, nonce(rein), bin:sub(1, 16), bin:sub(17), "")
        if not klar then kaputt = true; tcp:schliessen(); return false end
        rein = rein + 1
        puffer = puffer .. klar
        return true
      end
      if kaputt then return false end
      local d = tcp:empfangen(sekunden)
      if not d then return false end
      roh = roh .. d
    end
  end

  function s:senden(text)
    if kaputt then return false end
    text = tostring(text)
    for i = 1, #text, 1024 do
      local ctx, tag = aead.encrypt(keyRaus, nonce(raus), text:sub(i, i + 1023), "")
      raus = raus + 1
      if not tcp:senden(hex(tag .. ctx) .. "\n") then return false end
    end
    return true
  end
  function s:offen() return not kaputt and (tcp:offen() or #puffer > 0) end
  function s:partner() return tcp:partner() end
  function s:leeren(t) return tcp:leeren(t) end
  function s:verschluesselt() return true end
  function s:empfangen(sekunden)
    if #puffer == 0 and not holeRecord(sekunden) then return nil end
    local d = puffer; puffer = ""
    return d
  end
  function s:zeile(sekunden)
    local ende = os.clock() + (sekunden or 30)
    while not puffer:find("\n", 1, true) do
      local rest = ende - os.clock()
      if rest <= 0 or not holeRecord(rest) then
        if #puffer > 0 and not tcp:offen() then local z = puffer; puffer = ""; return z end
        return nil
      end
    end
    local p = puffer:find("\n", 1, true)
    local z = puffer:sub(1, p - 1)
    puffer = puffer:sub(p + 1)
    return (z:gsub("\r$", ""))
  end
  function s:lese(n, sekunden)
    while #puffer < n and holeRecord(sekunden) do end
    local d = puffer:sub(1, n); puffer = puffer:sub(n + 1)
    return d
  end
  function s:alles(sekunden)
    while holeRecord(sekunden) do end
    local d = puffer; puffer = ""
    return d
  end
  function s:schliessen(ohneWarten) tcp:schliessen(ohneWarten) end
  return s
end

local function ableiten(geteilt, tr)
  local basis = blake3.digestKeyed(blake3.digest(geteilt), tr)
  return blake3.digestKeyed(basis, "c2s"), blake3.digestKeyed(basis, "s2c")
end

local function transkript(cPub, cRand, sPub, z)
  return table.concat({ T.VERSION, hex(cPub), hex(cRand), hex(sPub),
    table.concat(z.namen or {}, ","), tostring(z.pub), tostring(z.bis), tostring(z.sig) }, "|")
end

local function ser(t) return textutils.serialize(t, { compact = true }) .. "\n" end

-- Handshake-Zeilen kommen aus dem Netz. textutils.unserialize fuehrt den Text
-- als Lua aus, deshalb nur einfache Tabellen zulassen: ohne Klammern kann der
-- Text keine Funktion anlegen oder aufrufen.
local function ausText(z)
  if type(z) ~= "string" or #z > 131072 or z:find("[^%w%s{}=,\"%.%-_/:;]") then return nil end
  return textutils.unserialize(z)
end

-- ================= Client =================
-- host: Name, fuer den das Zertifikat gelten muss. Standard: ziel, wenn es
-- ein Name ist. Bei reiner IP wird nur die CA-Unterschrift geprueft.
-- Fehler: nil, text, art ("ca" = keine CA-Datei, "tcp" = Server nicht
-- erreichbar oder Port zu, "tls" = Handshake oder Pruefung fehlgeschlagen).
function T.verbinde(ip, ziel, port, sekunden, host, opt)
  opt = opt or {}
  local caPub, err = T.caPub()
  if not caPub and not opt.tofu then return nil, err, "ca" end
  if host == nil and type(ziel) == "string" and not ip.ipZahl(ziel) then host = ziel end
  -- Merkname fuer TOFU: der Name, sonst die IP
  local merkName = host or (type(ziel) == "number" and ip.ipText(ziel)) or tostring(ziel)
  local tcp, terr = ip.tcpVerbinde(ziel, port, sekunden)
  if not tcp then return nil, terr, "tcp" end
  local function abbruch(text) tcp:schliessen(); return nil, "TLS: " .. text, "tls" end
  local sk, cRand = T.zufall(32), T.zufall(32)
  local pk = x25519.publicKey(sk)
  tcp:senden(ser({ v = T.VERSION, pub = hex(pk), rand = hex(cRand), crl = T.sperrlisteNr() }))
  local z = tcp:zeile(sekunden or 15)
  local a = ausText(z)
  if type(a) ~= "table" or a.v ~= T.VERSION then return abbruch("Server spricht kein " .. T.VERSION) end
  local sPub, sig = unhex(a.pub), unhex(a.sig)
  if not sPub or #sPub ~= 32 or not sig or #sig ~= 64 then return abbruch("Antwort beschaedigt") end
  local ok, zerr
  if caPub then
    -- mitgeschickte Sperrliste zuerst uebernehmen (prueft selbst die CA-Unterschrift)
    if type(a.crl) == "table" then T.sperrlisteUebernehmen(a.crl) end
    ok, zerr = T.zertPruefen(a.zert, caPub, host)
  else
    ok, zerr = T.zertPruefenTofu(a.zert, host)
  end
  if not ok then return abbruch(zerr) end
  local tr = transkript(pk, cRand, sPub, a.zert)
  if not ed25519.verify(unhex(a.zert.pub), tr, sig) then
    return abbruch("Server besitzt den Schluessel des Zertifikats nicht")
  end
  -- TOFU erst jetzt: der Server hat bewiesen, dass er den Schluessel besitzt
  local tofu
  if not caPub then
    local terr
    tofu, terr = T.tofuPruefen(merkName, a.zert.pub)
    if not tofu then return abbruch(terr) end
  end
  local c2s, s2c = ableiten(x25519.exchange(sk, sPub), tr)
  return kanal(tcp, c2s, s2c), a.zert, tofu
end

-- Verbindet bevorzugt verschluesselt (fuer Web und Mail, wo es auch Server
-- ohne TLS gibt). tlsPort = Port des TLS-Dienstes (z. B. 443 zu 80).
-- opt.modus:  "auto" (Standard): TLS, sobald eine CA da ist. Klartext nur,
--                  wenn der TLS-Port gar nicht antwortet und der Name nicht
--                  als TLS-Server bekannt ist. Zertifikatsfehler sind endgueltig.
--             "tls":  nur TLS        "klar": nur Klartext
-- opt.host:   Name fuer die Zertifikatspruefung (Standard: ziel)
-- opt.merken: false = Erfolg nicht in /etc/tls_bekannt eintragen
-- Ohne CA verbindet "auto" per TOFU (siehe oben), "tls" ebenso.
-- Rueckgabe: sock, info { tls = bool, zert = z, port = n, rueckfall = grund,
--                         tofu = "neu"|"bekannt"|nil, fingerabdruck = text }
--            oder nil, fehler, art
function T.verbindeAuto(ip, ziel, port, tlsPort, sekunden, opt)
  opt = opt or {}
  local modus = opt.modus or "auto"
  -- Pocket-Computer und Funknetz (ent_proto.tlsPflicht): nie Klartext. Ohne
  -- CA auch dort TOFU - Risiko: im Funknetz kann jeder in Reichweite den
  -- ersten Kontakt abfangen und sich als Server ausgeben (PROTOCOL.md 8.7)
  do
    local okp, ep = pcall(require, "ent_proto")
    if okp and type(ep) == "table" and ep.tlsPflicht and ep.tlsPflicht(ip) then modus = "tls" end
  end
  local name = opt.host or ziel
  name = type(name) == "string" and name:lower() or nil
  local function klar(info)
    local s, err = ip.tcpVerbinde(ziel, port, sekunden)
    if not s then return nil, err, "tcp" end
    info.tls, info.port = false, port
    return s, info
  end
  if modus == "klar" then return klar({}) end
  local s, z, art = T.verbinde(ip, ziel, tlsPort, sekunden, opt.host, { tofu = true })
  if s then
    if opt.merken ~= false and name then T.merke(name) end
    return s, { tls = true, zert = z, port = tlsPort, tofu = art,
                fingerabdruck = art and T.fingerabdruck(z.pub) or nil }
  end
  if modus == "tls" or art ~= "tcp" then return nil, z, art end
  if name and T.bekannt(name) then
    return nil, name .. " hatte schon TLS, antwortet jetzt aber nicht verschluesselt ("
      .. tostring(z) .. "). Kein Rueckfall auf Klartext.", "tls"
  end
  return klar({ rueckfall = z })
end

-- ================= Server =================
function T.ladeServerSchluessel(pfad)
  local t = lies(pfad or T.SERVER_KEY)
  local d = t and textutils.unserialize(t)
  if type(d) ~= "table" or not unhex(d.sk or "") or type(d.zert) ~= "table" then
    return nil, "Kein Server-Schluessel in " .. (pfad or T.SERVER_KEY) .. " (tls_ca ausstellen)"
  end
  return { sk = unhex(d.sk), pk = unhex(d.zert.pub), zert = d.zert }
end

-- Handshake auf einem angenommenen TCP-Socket (im eigenen Prozess aufrufen)
function T.annehmen(tcp, schl, sekunden)
  local z = tcp:zeile(sekunden or 15)
  local h = ausText(z)
  if type(h) ~= "table" or h.v ~= T.VERSION then tcp:schliessen(); return nil, "kein TLS-Hello" end
  local cPub, cRand = unhex(h.pub), unhex(h.rand)
  if not cPub or #cPub ~= 32 or not cRand or #cRand ~= 32 then tcp:schliessen(); return nil, "Hello beschaedigt" end
  local sk = T.zufall(32)
  local pk = x25519.publicKey(sk)
  local tr = transkript(cPub, cRand, pk, schl.zert)
  local sig = ed25519.sign(schl.sk, schl.pk, tr)
  local antwort = { v = T.VERSION, pub = hex(pk), zert = schl.zert, sig = hex(sig) }
  -- Sperrliste mitschicken, wenn der Client eine aeltere hat (alte Clients
  -- ohne Feld "crl" bekommen keine)
  local l = tonumber(h.crl) and T.sperrliste()
  if l and l.nr > tonumber(h.crl) then antwort.crl = l end
  tcp:senden(ser(antwort))
  local c2s, s2c = ableiten(x25519.exchange(sk, cPub), tr)
  return kanal(tcp, s2c, c2s)
end

-- warnung: Text, wenn das eigene Zertifikat abgelaufen, gesperrt oder nicht
-- von der eingestellten CA ist (Clients wuerden den Server dann ablehnen).
function T.lausche(ip, port, pfad)
  local schl, err = T.ladeServerSchluessel(pfad)
  if not schl then return nil, err end
  -- schon beim Start, sonst wartet der erste Client auf das Sammeln der Entropie
  starteZufall()
  local warnung
  local caPub = T.caPub()
  if caPub then
    local ok, zerr = T.zertPruefen(schl.zert, caPub)
    if not ok then warnung = "Eigenes Zertifikat: " .. zerr end
  end
  local l = ip.tcpLausche(port)
  return { schluessel = schl, warnung = warnung,
    annehmenRoh = function(_, sek) return l:annehmen(sek) end,
    schliessen = function() l:schliessen() end }
end

return T
