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
-- API wie ein TCP-Socket aus ipstack:
--   local s, err = tls.verbinde(ip, ziel, port, sekunden, host)
--   local l = tls.lausche(ip, port)   ->  l:annehmenRoh() + tls.annehmen(tcp, l.schluessel)
--   s:senden(text)  s:zeile(t)  s:empfangen(t)  s:offen()  s:partner()  s:schliessen()
--
-- Dateien:
--   /etc/tls_ca.pub     oeffentlicher CA-Schluessel (hex)   - auf allen Computern
--   /etc/tls_server.key Server-Schluessel + Zertifikat      - nur auf dem Server
--   /etc/tls_ca.key     privater CA-Schluessel              - NUR am CA-Computer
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
T.VERSION = "cctls1"

local function hex(s) return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end)) end
local function unhex(h)
  if type(h) ~= "string" or #h % 2 ~= 0 or not h:match("^%x*$") then return nil end
  return (h:gsub("%x%x", function(c) return string.char(tonumber(c, 16)) end))
end
T.hex, T.unhex = hex, unhex

local zufallBereit = false
function T.zufall(n)
  if not zufallBereit then
    random.initAuto()   -- Accelerator wenn vorhanden, sonst Timing-Entropie
    zufallBereit = true
  end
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
  z.sig = hex(ed25519.sign(caSk, caPk, zertText(z)))
  return z
end

function T.caPub()
  local h = lies(T.CA_PUB)
  local pub = h and unhex(h:match("%x+") or "")
  if not pub or #pub ~= 32 then return nil, "Kein CA-Schluessel in " .. T.CA_PUB end
  return pub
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

-- ================= Client =================
-- host: Name, fuer den das Zertifikat gelten muss. Standard: ziel, wenn es
-- ein Name ist. Bei reiner IP wird nur die CA-Unterschrift geprueft.
function T.verbinde(ip, ziel, port, sekunden, host)
  local caPub, err = T.caPub()
  if not caPub then return nil, err end
  if host == nil and type(ziel) == "string" and not ip.ipZahl(ziel) then host = ziel end
  local tcp, terr = ip.tcpVerbinde(ziel, port, sekunden)
  if not tcp then return nil, terr end
  local sk, cRand = T.zufall(32), T.zufall(32)
  local pk = x25519.publicKey(sk)
  tcp:senden(ser({ v = T.VERSION, pub = hex(pk), rand = hex(cRand) }))
  local z = tcp:zeile(sekunden or 15)
  local a = z and textutils.unserialize(z)
  if type(a) ~= "table" or a.v ~= T.VERSION then tcp:schliessen(); return nil, "TLS: Server spricht kein " .. T.VERSION end
  local sPub, sig = unhex(a.pub), unhex(a.sig)
  if not sPub or #sPub ~= 32 or not sig or #sig ~= 64 then tcp:schliessen(); return nil, "TLS: Antwort beschaedigt" end
  local ok, zerr = T.zertPruefen(a.zert, caPub, host)
  if not ok then tcp:schliessen(); return nil, "TLS: " .. zerr end
  local tr = transkript(pk, cRand, sPub, a.zert)
  if not ed25519.verify(unhex(a.zert.pub), tr, sig) then
    tcp:schliessen()
    return nil, "TLS: Server besitzt den Schluessel des Zertifikats nicht"
  end
  local c2s, s2c = ableiten(x25519.exchange(sk, sPub), tr)
  return kanal(tcp, c2s, s2c), a.zert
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
  local h = z and textutils.unserialize(z)
  if type(h) ~= "table" or h.v ~= T.VERSION then tcp:schliessen(); return nil, "kein TLS-Hello" end
  local cPub, cRand = unhex(h.pub), unhex(h.rand)
  if not cPub or #cPub ~= 32 or not cRand or #cRand ~= 32 then tcp:schliessen(); return nil, "Hello beschaedigt" end
  local sk = T.zufall(32)
  local pk = x25519.publicKey(sk)
  local tr = transkript(cPub, cRand, pk, schl.zert)
  local sig = ed25519.sign(schl.sk, schl.pk, tr)
  tcp:senden(ser({ v = T.VERSION, pub = hex(pk), zert = schl.zert, sig = hex(sig) }))
  local c2s, s2c = ableiten(x25519.exchange(sk, cPub), tr)
  return kanal(tcp, s2c, c2s)
end

function T.lausche(ip, port, pfad)
  local schl, err = T.ladeServerSchluessel(pfad)
  if not schl then return nil, err end
  local l = ip.tcpLausche(port)
  return { schluessel = schl,
    annehmenRoh = function(_, sek) return l:annehmen(sek) end,
    schliessen = function() l:schliessen() end }
end

return T
