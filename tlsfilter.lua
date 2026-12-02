-- tlsfilter.lua - Ueber Funk nur TLS (Pocket-Computer und Zugangspunkt)
--
-- Auf Pocket-Computern ist TLS Pflicht. Damit nichts im Klartext durch die
-- Luft geht - auch nicht aus Programmen, die ent_proto nicht benutzen
-- (browser, mail) -, pruefen der Pocket-Computer (mobilnetz.lua, beim
-- Senden) und der Zugangspunkt (beide Richtungen) jeden Netzwerk-Frame:
--
--   ARP                  durch (Adressen aufloesen)
--   ICMP                 durch (ping)
--   UDP                  nur DNS (53) und DHCP (67, 68)
--   TCP ohne Daten       durch (Aufbau, Bestaetigung, Abbau)
--   TCP mit Daten        nur in TLS-Verbindungen
--   alles andere         verworfen
--
-- Eine TCP-Verbindung gilt als TLS, wenn ihr erstes Datensegment eine
-- Handshake-Zeile von tls.lua ist (v="cctls1") oder - nach einem Wechsel des
-- Zugangspunkts mitten in einer Verbindung - nur aus Hex-Zeilen besteht
-- (verschluesselte TLS-Datensaetze). Sonst ist es Klartext, und alle Daten
-- dieser Verbindung bleiben gesperrt, bis sie endet.
--
-- Das haelt Klartext aus Versehen auf (altes Programm, fehlende CA-Datei),
-- nicht ein Programm, das sich absichtlich als TLS tarnt. Die
-- Handshake-Zeile wird nur mit Mustern geprueft, nie ausgefuehrt.
--
--   local filter = require("tlsfilter").neu()
--   if filter.pruefe(frame) then ... weiterreichen ... end

local F = {}

F.VERSION = "cctls1"                          -- wie T.VERSION in tls.lua
F.UDP_PORTS = { [53] = true, [67] = true, [68] = true }
F.MAX = 256                                   -- gemerkte Verbindungen
F.RUHE = 300                                  -- Sekunden ohne Daten: vergessen

local function istHandshake(t)
  return t:find('^{[^\n]-v%s*=%s*"' .. F.VERSION .. '"') ~= nil
end

local function nurHex(t)
  return t:find("[^%x\n]") == nil
end

-- Schluessel einer TCP-Verbindung, fuer beide Richtungen gleich
local function fluss(p, s)
  local a = tostring(p.quelle) .. ":" .. tostring(s.qport)
  local b = tostring(p.ziel) .. ":" .. tostring(s.zport)
  if a < b then return a .. ">" .. b end
  return b .. ">" .. a
end

function F.neu()
  local f = { anzahl = 0 }
  local fluesse, runde = {}, 0

  local function vergiss(k)
    if fluesse[k] then
      fluesse[k] = nil
      f.anzahl = f.anzahl - 1
    end
  end

  function f.aufraeumen(jetzt)
    jetzt = jetzt or os.clock()
    runde = jetzt
    for k, e in pairs(fluesse) do
      if jetzt - e.zeit > F.RUHE then vergiss(k) end
    end
  end

  local function merke(k, tls, jetzt)
    if f.anzahl >= F.MAX then                 -- voll: die am laengsten ruhige raus
      local alt, altZeit
      for k2, e in pairs(fluesse) do
        if not altZeit or e.zeit < altZeit then alt, altZeit = k2, e.zeit end
      end
      vergiss(alt)
    end
    fluesse[k] = { tls = tls, zeit = jetzt }
    f.anzahl = f.anzahl + 1
    return fluesse[k]
  end

  -- true: Frame darf ueber Funk. false, grund: verwerfen
  function f.pruefe(msg, jetzt)
    jetzt = jetzt or os.clock()
    if jetzt - runde > 60 then f.aufraeumen(jetzt) end
    if type(msg) ~= "table" then return false, "kaputt" end
    if msg.typ == "arp" then return true end
    if msg.typ ~= "ip" then return false, "typ" end
    local p = msg.daten
    if type(p) ~= "table" then return false, "kaputt" end
    local s = p.daten
    if p.proto == "icmp" then return true end
    if p.proto == "udp" then
      if type(s) == "table" and (F.UDP_PORTS[s.zport] or F.UDP_PORTS[s.qport]) then return true end
      return false, "udp"
    end
    if p.proto ~= "tcp" or type(s) ~= "table" then return false, "proto" end
    local k = fluss(p, s)
    if s.syn and not s.ack then vergiss(k) end    -- neue Verbindung: neu einstufen
    local d = s.daten
    if d == nil or d == "" then return true end
    if type(d) ~= "string" then return false, "kaputt" end
    local e = fluesse[k] or merke(k, istHandshake(d) or nurHex(d), jetzt)
    e.zeit = jetzt
    if e.tls then return true end
    return false, "klartext"
  end

  return f
end

return F
