-- ipstack.lua - IPv4-Netzwerkstack fuer CraftOS 1.9 (CC: Tweaked)
--
-- Schichten:
--   Ethernet  Frames ueber Modems (Kanal 6500), MAC = Computer-ID
--   ARP       IP -> MAC, mit Warteschlange fuer Pakete
--   IPv4      Adressen, Subnetzmaske, Gateway, statische Routen, TTL,
--             Weiterleiten (Router-Betrieb mit mehreren Modems)
--   ICMP      Echo (Ping), Zeit ueberschritten (Traceroute), unerreichbar
--   UDP       Datagramme an Ports
--   TCP       Verbindungen mit Handshake, Sequenznummern, Bestaetigungen,
--             Wiederholung, geordneter Zustellung und Abbau (FIN/RST)
--   DHCP      Client (holt Adresse, Maske, Gateway, DNS)
--   DNS       Resolver (Namen -> IP) und Eintragen beim DNS-Server
--
-- Benutzung in einem Programm:
--   local ip = require("ipstack")
--   ip.starte(function()
--     local s = ip.tcpVerbinde("www.test", 80)
--     ...
--   end)
-- ip.starte laeuft, bis die Hauptfunktion endet. ip.prozess(fn) startet
-- weitere parallele Ablaeufe (z. B. eine Verbindung pro Client).
--
-- Konfiguration: /etc/netz.cfg (anlegen mit "netzwerk einrichten").
-- Pro Computer immer nur EIN Netzwerkprogramm gleichzeitig laufen lassen -
-- ausser unter dem Desktop: der startet den Stack einmal als Dienst
-- (ip.dienst + ip.netzSchleife), und alle Programme in seinen Fenstern
-- teilen sich diese eine Instanz.

-- Laeuft der Stack schon als gemeinsamer Dienst, dieselbe Instanz nehmen.
if _G.__ipstack then return _G.__ipstack end

local S = {}

S.KANAL        = 6500
S.MTU          = 512     -- Zeichen pro TCP-Segment
S.TCP_TIMEOUT  = 0.6     -- Sekunden bis zur Wiederholung
S.TCP_VERSUCHE = 12
S.KONFIG       = "/etc/netz.cfg"
S.HOSTS        = "/etc/hosts"
S.FIREWALL     = "/etc/firewall.cfg"

local MAC = os.getComputerID()
S.mac = MAC
S.cfg = nil
S.ifs = {}               -- Schnittstellen {name, modem, ip, maske, groesse}
S.dynRouten = {}         -- gelernte Routen {netz, maske, via} (von bgp.lua)
S.statistik = { gesendet = 0, empfangen = 0, weitergeleitet = 0, verworfen = 0, gesperrt = 0 }

local ALLE = 4294967295  -- 255.255.255.255

-- ================= Adressen =================
function S.ipZahl(ip)
  if type(ip) == "number" then return ip end
  if type(ip) ~= "string" then return nil end
  local a, b, c, d = ip:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  if not a then return nil end
  a, b, c, d = tonumber(a), tonumber(b), tonumber(c), tonumber(d)
  if a > 255 or b > 255 or c > 255 or d > 255 then return nil end
  return ((a * 256 + b) * 256 + c) * 256 + d
end

function S.ipText(n)
  if type(n) == "string" then return n end
  if not n then return "?" end
  return string.format("%d.%d.%d.%d", math.floor(n / 16777216) % 256,
    math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256)
end

-- "255.255.255.0" oder "24" -> Zahl
function S.maskeZahl(m)
  local p = tonumber(m)
  if p and p >= 0 and p <= 32 then return 4294967296 - 2 ^ (32 - p) end
  return S.ipZahl(m)
end

local function blockGroesse(maske) return 4294967296 - maske end

function S.imNetz(ip, netz, maske)
  local g = blockGroesse(maske)
  return math.floor(ip / g) == math.floor(netz / g)
end

local function broadcastVon(iface)
  if not iface.ip then return nil end
  local g = blockGroesse(iface.maske)
  return math.floor(iface.ip / g) * g + g - 1
end

local function istEigene(ip)
  for _, i in ipairs(S.ifs) do
    if i.ip == ip then return true end
  end
  return false
end

function S.meineIp()
  for _, i in ipairs(S.ifs) do
    if i.ip then return S.ipText(i.ip) end
  end
end

-- ================= Konfiguration =================
function S.ladeKonfig()
  local cfg
  if fs.exists(S.KONFIG) then
    local f = fs.open(S.KONFIG, "r")
    cfg = textutils.unserialize(f.readAll() or "")
    f.close()
  end
  if type(cfg) ~= "table" then
    cfg = { dhcp = true, schnittstellen = { { modem = "auto" } } }
  end
  cfg.schnittstellen = cfg.schnittstellen or { { modem = "auto" } }
  cfg.routen = cfg.routen or {}
  S.cfg = cfg
  return cfg
end

function S.speichereKonfig(cfg)
  if not fs.exists("/etc") then fs.makeDir("/etc") end
  local f = fs.open(S.KONFIG, "w")
  f.write(textutils.serialize(cfg))
  f.close()
end

local function ersterModem(belegt)
  for _, n in ipairs(peripheral.getNames()) do
    if peripheral.hasType(n, "modem") and not belegt[n] then return n end
  end
end

function S.oeffneSchnittstellen()
  S.ifs = {}
  local belegt = {}
  for _, e in ipairs(S.cfg.schnittstellen) do
    local name = e.modem
    if not name or name == "auto" then name = ersterModem(belegt) end
    if name and peripheral.hasType(name, "modem") then
      belegt[name] = true
      local m = peripheral.wrap(name)
      m.open(S.KANAL)
      local iface = { name = name, modem = m }
      if e.ip and not S.cfg.dhcp then
        iface.ip = S.ipZahl(e.ip)
        iface.maske = S.maskeZahl(e.maske or "255.255.255.0")
      end
      S.ifs[#S.ifs + 1] = iface
    end
  end
  if #S.ifs == 0 then error("Kein Modem angeschlossen.", 0) end
end

local function ifaceVon(name)
  for _, i in ipairs(S.ifs) do
    if i.name == name then return i end
  end
end

-- ================= Ethernet + ARP =================
local arp = {}           -- ip -> {mac, iface, zeit}
local wartend = {}       -- ip -> {pakete = {...}, iface, seit, letzteFrage}
S.arp = arp

-- vonIp = Adresse der sendenden Schnittstelle. Damit nimmt der Empfaenger
-- einen Frame nur auf der Schnittstelle im selben Netz an: Alle Ender-Modems
-- hoeren sich gegenseitig, ein Router mit zwei Ender-Modems bekaeme sonst
-- jeden Frame doppelt (und jeder Hop verdoppelt erneut).
local function sendeFrame(iface, an, typ, daten)
  iface.modem.transmit(S.KANAL, S.KANAL,
    { cceth = 1, von = MAC, an = an, typ = typ, daten = daten, vonIp = iface.ip })
end

local function arpFrage(iface, ip)
  sendeFrame(iface, "*", "arp", { op = "frage", frageIp = ip, absIp = iface.ip or 0 })
end

local function lerne(ip, mac, iface)
  if not ip or ip == 0 or ip == ALLE then return end
  arp[ip] = { mac = mac, iface = iface, zeit = os.clock() }
  local w = wartend[ip]
  if w then
    wartend[ip] = nil
    for _, p in ipairs(w.pakete) do sendeFrame(iface, mac, "ip", p) end
  end
end

-- naechster Schritt: Schnittstelle, Zwischenziel-IP, Broadcast?
local function weg(ziel)
  if ziel == ALLE then return S.ifs[1], nil, true end
  for _, i in ipairs(S.ifs) do
    if i.ip and S.imNetz(ziel, i.ip, i.maske) then
      if ziel == broadcastVon(i) then return i, nil, true end
      return i, ziel, false
    end
  end
  -- feste und gelernte Routen (bgp.lua): die genaueste (laengste Maske) gewinnt
  local besteIf, besteVia, besteMaske
  local function pruefe(r)
    local netz, maske, via = S.ipZahl(r.netz), S.maskeZahl(r.maske), S.ipZahl(r.via)
    if netz and maske and via and S.imNetz(ziel, netz, maske)
      and (not besteMaske or maske > besteMaske) then
      for _, i in ipairs(S.ifs) do
        if i.ip and S.imNetz(via, i.ip, i.maske) then
          besteIf, besteVia, besteMaske = i, via, maske
          break
        end
      end
    end
  end
  for _, r in ipairs(S.cfg.routen) do pruefe(r) end
  for _, r in ipairs(S.dynRouten) do pruefe(r) end
  if besteIf then return besteIf, besteVia, false end
  local gw = S.ipZahl(S.cfg.gateway)
  if gw then
    for _, i in ipairs(S.ifs) do
      if i.ip and S.imNetz(gw, i.ip, i.maske) then return i, gw, false end
    end
  end
  return nil
end

-- Schickt ein IP-Paket. Nie blockierend: unbekannte MACs werden per ARP
-- erfragt, das Paket wartet so lange.
function S.sendeIp(ziel, proto, daten, opt)
  opt = opt or {}
  ziel = S.ipZahl(ziel)
  if not ziel then return false, "Ungueltige Adresse" end
  if istEigene(ziel) then
    os.queueEvent("ip_lokal", { quelle = ziel, ziel = ziel, ttl = 64, proto = proto, daten = daten })
    return true
  end
  local iface, hop, bc = weg(ziel)
  if not iface then
    S.statistik.verworfen = S.statistik.verworfen + 1
    return false, "Kein Weg zu " .. S.ipText(ziel)
  end
  local paket = { quelle = opt.quelle or iface.ip or 0, ziel = ziel, ttl = opt.ttl or 64,
                  proto = proto, daten = daten }
  S.statistik.gesendet = S.statistik.gesendet + 1
  if not opt.quelle then S.merkeFluss(paket) end      -- eigenes Paket: Antwort erlauben
  if bc then sendeFrame(iface, "*", "ip", paket); return true end
  local eintrag = arp[hop]
  if eintrag then sendeFrame(eintrag.iface, eintrag.mac, "ip", paket); return true end
  local w = wartend[hop]
  if not w then
    w = { pakete = {}, iface = iface, seit = os.clock(), letzteFrage = os.clock() }
    wartend[hop] = w
    arpFrage(iface, hop)
  end
  if #w.pakete < 50 then w.pakete[#w.pakete + 1] = paket end
  return true
end

local function arpPflege()
  local jetzt = os.clock()
  for ip, w in pairs(wartend) do
    if jetzt - w.seit > 3 then
      wartend[ip] = nil
      S.statistik.verworfen = S.statistik.verworfen + #w.pakete
    elseif jetzt - w.letzteFrage >= 1 then
      w.letzteFrage = jetzt
      arpFrage(w.iface, ip)
    end
  end
  for ip, e in pairs(arp) do
    if jetzt - e.zeit > 600 then arp[ip] = nil end
  end
end

-- ================= ICMP =================
local function icmpAntwort(an, typ, id, quelle, orig)
  S.sendeIp(an, "icmp", { typ = typ, id = id, orig = orig }, { quelle = quelle })
end

-- Kopf des Pakets, das einen ICMP-Fehler ausloest (fuer NAT-Router auf dem
-- Rueckweg, siehe nat.lua). Bei Ping steht die Echo-ID in qport/zport.
local function kopfVon(p)
  local d = type(p.daten) == "table" and p.daten or {}
  local o = { proto = p.proto, quelle = p.quelle, ziel = p.ziel, qport = d.qport, zport = d.zport }
  if p.proto == "icmp" then o.qport, o.zport = d.id, d.id end
  return o
end

-- ================= UDP =================
-- Coroutine -> Plan des ip.starte-Aufrufs, zu dem sie gehoert (siehe unten)
local zuordnung = setmetatable({}, { __mode = "k" })

-- Merkt sich, was beim Ende des Programms wieder freigegeben werden muss
-- (wichtig beim gemeinsamen Stack im Desktop: sonst bleiben Ports belegt)
local function beimEnde(fn)
  local plan = zuordnung[coroutine.running()]
  if plan then plan.aufraeumen[#plan.aufraeumen + 1] = fn end
end

local udpPorts = {}
local tcpPorts = {}

local function freierPort()
  for _ = 1, 1000 do
    local p = math.random(49152, 65535)
    if not udpPorts[p] and not tcpPorts[p] then return p end
  end
  error("Keine freien Ports mehr", 0)
end

local function warte(bedingung, sekunden)
  local t = sekunden and os.startTimer(sekunden)
  while true do
    local r = bedingung()
    if r then return r end
    local e, a = os.pullEvent()
    if e == "timer" and a == t then return bedingung() end
  end
end
S.warte = warte

-- UDP-Socket. port = nil: zufaelliger Port.
function S.udp(port)
  port = port or freierPort()
  if udpPorts[port] then error("UDP-Port " .. port .. " ist belegt", 0) end
  local schlange = {}
  udpPorts[port] = schlange
  local sock = { port = port }
  function sock:senden(ziel, zport, daten, opt)
    return S.sendeIp(ziel, "udp", { qport = port, zport = zport, daten = daten }, opt)
  end
  -- gibt daten, absenderIp, absenderPort zurueck (oder nil bei Zeitablauf)
  function sock:empfangen(sekunden)
    warte(function() return #schlange > 0 end, sekunden)
    local m = table.remove(schlange, 1)
    if not m then return nil end
    return m.daten, S.ipText(m.ip), m.port
  end
  function sock:schliessen()
    if udpPorts[port] == schlange then udpPorts[port] = nil end
  end
  beimEnde(function() sock:schliessen() end)
  return sock
end

-- ================= TCP =================
local verb = {}          -- Schluessel -> Verbindung
local timerVerb = {}     -- Timer-ID -> Verbindung
local loeschTimer = {}   -- Timer-ID -> Schluessel
local lauscher = {}      -- Port -> {schlange}
local naechsteId = 0

local function vSchluessel(lport, rip, rport) return lport .. ":" .. rip .. ":" .. rport end

local function signal(c) os.queueEvent("ip_tcp", c.id) end

local function tcpSende(c, seg)
  seg.qport, seg.zport = c.lport, c.rport
  S.sendeIp(c.rip, "tcp", seg)
end

local function ackSenden(c) tcpSende(c, { ack = c.erwartet }) end

local function entfernen(c, spaeter)
  if spaeter then
    loeschTimer[os.startTimer(spaeter)] = c.schluessel
  else
    verb[c.schluessel] = nil
    tcpPorts[c.lport] = (tcpPorts[c.lport] or 1) - 1
    if tcpPorts[c.lport] <= 0 then tcpPorts[c.lport] = nil end
  end
end

local function neueVerbindung(lport, rip, rport)
  naechsteId = naechsteId + 1
  local c = { id = naechsteId, lport = lport, rip = rip, rport = rport, seq = 0, erwartet = nil,
              puffer = {}, eingang = "", zustand = "NEU", schluessel = vSchluessel(lport, rip, rport) }
  verb[c.schluessel] = c
  tcpPorts[lport] = (tcpPorts[lport] or 0) + 1
  return c
end

local function pumpe(c)
  if c.ausstehend or #c.puffer == 0 then return end
  local s = table.remove(c.puffer, 1)
  s.seq = c.seq
  s.ack = c.erwartet
  c.ausstehend = s
  c.versuche = 0
  tcpSende(c, { seq = s.seq, ack = s.ack, syn = s.syn, fin = s.fin, daten = s.daten })
  c.timer = os.startTimer(S.TCP_TIMEOUT)
  timerVerb[c.timer] = c
end

local function ackVerarbeiten(c, ack)
  local a = c.ausstehend
  if not a or ack ~= a.seq + 1 then return end
  c.ausstehend = nil
  c.timer = nil
  c.seq = c.seq + 1
  if a.syn and c.zustand == "SYN_EMPFANGEN" then
    c.zustand = "VERBUNDEN"
    local l = lauscher[c.lport]
    if l then l.schlange[#l.schlange + 1] = c end
  end
  if a.fin then
    c.finBestaetigt = true
    if c.gegenseiteZu then entfernen(c, 3) end
  end
  pumpe(c)
  signal(c)
end

local function tcpEingang(rip, seg)
  local c = verb[vSchluessel(seg.zport, rip, seg.qport)]
  if seg.rst then
    if c then c.zustand = "ABGEBROCHEN"; entfernen(c); signal(c) end
    return
  end
  if not c then
    local l = lauscher[seg.zport]
    if seg.syn and not seg.ack and l then
      c = neueVerbindung(seg.zport, rip, seg.qport)
      c.zustand = "SYN_EMPFANGEN"
      c.erwartet = seg.seq + 1
      c.puffer[1] = { syn = true }
      pumpe(c)                                   -- SYN+ACK
    else
      S.sendeIp(rip, "tcp", { qport = seg.zport, zport = seg.qport, rst = true })
    end
    return
  end
  if seg.ack then ackVerarbeiten(c, seg.ack) end
  if seg.syn then
    if c.zustand == "SYN_GESENDET" then
      c.erwartet = seg.seq + 1
      if not c.ausstehend then c.zustand = "VERBUNDEN" end
      signal(c)
    end
    ackSenden(c)
    return
  end
  if seg.daten or seg.fin then
    if c.erwartet and seg.seq == c.erwartet then
      c.erwartet = c.erwartet + 1
      if seg.daten then c.eingang = c.eingang .. seg.daten end
      if seg.fin then
        c.gegenseiteZu = true
        if c.finBestaetigt then entfernen(c, 3) end
      end
      signal(c)
    end
    ackSenden(c)
  end
end

local function tcpWiederholen(c)
  local a = c.ausstehend
  if not a then return end
  c.versuche = c.versuche + 1
  if c.versuche > S.TCP_VERSUCHE then
    c.zustand = "ABGEBROCHEN"
    tcpSende(c, { rst = true })
    entfernen(c)
    signal(c)
    return
  end
  tcpSende(c, { seq = a.seq, ack = c.erwartet, syn = a.syn, fin = a.fin, daten = a.daten })
  c.timer = os.startTimer(S.TCP_TIMEOUT)
  timerVerb[c.timer] = c
end

local function socket(c)
  local s = {}
  function s:offen() return c.zustand == "VERBUNDEN" and not c.gegenseiteZu end
  function s:partner() return S.ipText(c.rip), c.rport end
  function s:senden(text)
    if c.zustand ~= "VERBUNDEN" then return false end
    text = tostring(text)
    for i = 1, #text, S.MTU do c.puffer[#c.puffer + 1] = { daten = text:sub(i, i + S.MTU - 1) } end
    pumpe(c)
    return true
  end
  -- wartet, bis alles bestaetigt ist
  function s:leeren(sekunden)
    return warte(function()
      return (#c.puffer == 0 and not c.ausstehend) or c.zustand == "ABGEBROCHEN"
    end, sekunden or 10) and c.zustand ~= "ABGEBROCHEN"
  end
  local function zu() return c.gegenseiteZu or c.zustand == "ABGEBROCHEN" end
  -- liefert alles, was gerade da ist (nil = Verbindung zu bzw. Zeitablauf)
  function s:empfangen(sekunden)
    warte(function() return #c.eingang > 0 or zu() end, sekunden)
    if #c.eingang == 0 then return nil end
    local d = c.eingang
    c.eingang = ""
    return d
  end
  -- eine Zeile ohne Zeilenumbruch
  function s:zeile(sekunden)
    warte(function() return c.eingang:find("\n", 1, true) or zu() end, sekunden or 30)
    local p = c.eingang:find("\n", 1, true)
    if p then
      local z = c.eingang:sub(1, p - 1)
      c.eingang = c.eingang:sub(p + 1)
      return (z:gsub("\r$", ""))
    end
    if zu() and #c.eingang > 0 then
      local z = c.eingang; c.eingang = ""; return z
    end
    return nil
  end
  -- genau n Zeichen (oder weniger, wenn die Verbindung endet)
  function s:lese(n, sekunden)
    warte(function() return #c.eingang >= n or zu() end, sekunden or 30)
    local d = c.eingang:sub(1, n)
    c.eingang = c.eingang:sub(n + 1)
    return d
  end
  -- alles bis zum Verbindungsende
  function s:alles(sekunden)
    warte(zu, sekunden or 30)
    local d = c.eingang; c.eingang = ""
    return d
  end
  -- ohneWarten = true: nicht auf die Bestaetigung der Gegenseite warten
  -- (z. B. wenn sie nicht mehr antwortet)
  function s:schliessen(ohneWarten)
    if c.zustand == "VERBUNDEN" and not c.finGesendet then
      c.finGesendet = true
      c.puffer[#c.puffer + 1] = { fin = true }
      pumpe(c)
      if not ohneWarten then
        warte(function() return c.finBestaetigt or c.zustand == "ABGEBROCHEN" end, 5)
      end
      if not c.gegenseiteZu then entfernen(c, 10) end
    elseif c.zustand ~= "VERBUNDEN" then
      entfernen(c)
    end
  end
  return s
end

-- Verbindung aufbauen. ziel = IP oder Name (wird per DNS aufgeloest).
function S.tcpVerbinde(ziel, port, sekunden)
  local ip = S.ipZahl(ziel)
  if not ip then
    local text, fehler = S.aufloesen(ziel)
    if not text then return nil, fehler end
    ip = S.ipZahl(text)
  end
  local c = neueVerbindung(freierPort(), ip, port)
  c.zustand = "SYN_GESENDET"
  c.puffer[1] = { syn = true }
  pumpe(c)
  warte(function() return c.zustand == "VERBUNDEN" or c.zustand == "ABGEBROCHEN" end, sekunden or 8)
  if c.zustand ~= "VERBUNDEN" then
    local abgelehnt = c.zustand == "ABGEBROCHEN"
    c.zustand = "ABGEBROCHEN"
    entfernen(c)
    return nil, abgelehnt and "Verbindung abgelehnt (Port " .. port .. ")" or "Zeitueberschreitung"
  end
  return socket(c)
end

-- Auf einem Port lauschen. :annehmen(sekunden) liefert neue Verbindungen.
function S.tcpLausche(port)
  if lauscher[port] then error("TCP-Port " .. port .. " ist belegt", 0) end
  local l = { schlange = {} }
  lauscher[port] = l
  local obj = {}
  function obj:annehmen(sekunden)
    warte(function() return #l.schlange > 0 end, sekunden)
    local c = table.remove(l.schlange, 1)
    return c and socket(c)
  end
  function obj:schliessen()
    if lauscher[port] == l then lauscher[port] = nil end
  end
  beimEnde(function() obj:schliessen() end)
  return obj
end

function S.verbindungen()
  local liste = {}
  for _, c in pairs(verb) do
    liste[#liste + 1] = { lokal = c.lport, ip = S.ipText(c.rip), port = c.rport, zustand = c.zustand }
  end
  return liste
end

-- ================= Eingang =================
local function weiterleiten(p, iface)
  if p.ttl <= 1 then
    local id = (p.proto == "icmp" and type(p.daten) == "table") and p.daten.id or nil
    icmpAntwort(p.quelle, "zeit", id, iface and iface.ip, kopfVon(p))
    return
  end
  if S.nat then
    local raus = weg(p.ziel)
    local q = S.nat:ausgang(p, iface, raus)
    if not q then S.statistik.verworfen = S.statistik.verworfen + 1; return end
    p = q
  end
  S.statistik.weitergeleitet = S.statistik.weitergeleitet + 1
  local ok = S.sendeIp(p.ziel, p.proto, p.daten, { ttl = p.ttl - 1, quelle = p.quelle })
  if not ok then
    local id = (p.proto == "icmp" and type(p.daten) == "table") and p.daten.id or nil
    icmpAntwort(p.quelle, "unerreichbar", id, iface and iface.ip, kopfVon(p))
  end
end

local function verarbeite(p, iface)
  S.statistik.empfangen = S.statistik.empfangen + 1
  local d = p.daten
  if type(d) ~= "table" then return end
  if p.proto == "icmp" then
    if d.typ == "echo" then
      icmpAntwort(p.quelle, "echo_antwort", d.id, (iface and iface.ip) or p.ziel)
    else
      os.queueEvent("ip_icmp", { quelle = p.quelle, typ = d.typ, id = d.id })
    end
  elseif p.proto == "udp" then
    local q = udpPorts[d.zport]
    if q and #q < 100 then
      q[#q + 1] = { daten = d.daten, ip = p.quelle, port = d.qport }
      os.queueEvent("ip_udp", d.zport)
    end
  elseif p.proto == "tcp" then
    tcpEingang(p.quelle, d)
  end
end

-- ================= Firewall =================
-- /etc/firewall.cfg, eine Regel je Zeile (# = Kommentar):
--   standard <ein|weiter> <erlauben|sperren>
--   <erlauben|sperren> <ein|weiter> [tcp|udp|icmp] [von NETZ] [nach NETZ] [port N]
--   weiterleiten <tcp|udp> PORT nach IP [port N]   (Portweiterleitung, nur mit NAT)
-- ein = Pakete an diesen Computer, weiter = Pakete, die ein Router durchleitet.
-- NETZ = 10.1.0.0/24, eine einzelne IP oder *. Die erste passende Regel gilt.
-- Antworten auf erlaubte Verbindungen kommen immer durch (Verbindungsverfolgung),
-- ICMP-Antworten (Ping-Antwort, Traceroute) ebenso.
-- Mit NAT (nat.lua) prueft die Kette "weiter" die inneren Adressen: bei
-- Portweiterleitungen das Ziel nach der Uebersetzung, beim Masquerading den
-- Absender vor der Uebersetzung. Eine Portweiterleitung gibt ihren Port frei,
-- solange keine ausdrueckliche Regel davor "sperren" sagt.
local verfolgung = {}    -- Fluss -> Zeit

local function fluss(proto, q, qp, z, zp)
  return tostring(proto) .. ":" .. tostring(q) .. ":" .. tostring(qp) .. ">" .. tostring(z) .. ":" .. tostring(zp)
end

local function netzRegel(t)
  if not t or t == "*" then return nil end
  local a, p = t:match("^([%d%.]+)/(%d+)$")
  if a and S.ipZahl(a) then return { netz = S.ipZahl(a), maske = S.maskeZahl(p) } end
  if S.ipZahl(t) then return { netz = S.ipZahl(t), maske = 4294967295 } end
  return false
end

function S.ladeFirewall()
  S.firewall = nil
  if not fs.exists(S.FIREWALL) then return end
  local fw = { standard = { ein = "erlauben", weiter = "erlauben" }, regeln = {}, fehler = {},
               weiterleitungen = {} }
  local f = fs.open(S.FIREWALL, "r")
  local nr = 0
  while true do
    local l = f.readLine()
    if not l then break end
    nr = nr + 1
    local w = {}
    for x in l:gsub("#.*$", ""):gmatch("%S+") do w[#w + 1] = x:lower() end
    if #w > 0 then
      if w[1] == "standard" and (w[2] == "ein" or w[2] == "weiter")
        and (w[3] == "erlauben" or w[3] == "sperren") then
        fw.standard[w[2]] = w[3]
      elseif (w[1] == "erlauben" or w[1] == "sperren") and (w[2] == "ein" or w[2] == "weiter") then
        local r, i, ok = { aktion = w[1], kette = w[2] }, 3, true
        while i <= #w do
          local x = w[i]
          if x == "tcp" or x == "udp" or x == "icmp" then r.proto = x; i = i + 1
          elseif x == "von" then r.von = netzRegel(w[i + 1]); ok = ok and r.von ~= false; i = i + 2
          elseif x == "nach" then r.nach = netzRegel(w[i + 1]); ok = ok and r.nach ~= false; i = i + 2
          elseif x == "port" then r.port = tonumber(w[i + 1]); ok = ok and r.port ~= nil; i = i + 2
          else ok = false; i = i + 1 end
        end
        if ok then fw.regeln[#fw.regeln + 1] = r else fw.fehler[#fw.fehler + 1] = nr end
      elseif w[1] == "weiterleiten" then
        local okN, N = pcall(S.natModul)
        local r = okN and N.leseWeiterleitung(w, S.ipZahl) or nil
        local doppelt = false
        for _, a in ipairs(fw.weiterleitungen) do
          if r and a.proto == r.proto and a.port == r.port then doppelt = true end
        end
        if r and not doppelt then fw.weiterleitungen[#fw.weiterleitungen + 1] = r
        else fw.fehler[#fw.fehler + 1] = nr end
      else
        fw.fehler[#fw.fehler + 1] = nr
      end
    end
  end
  f.close()
  S.firewall = fw
end

local function regelPasst(r, p, d)
  if r.proto and r.proto ~= p.proto then return false end
  if r.von and not S.imNetz(p.quelle, r.von.netz, r.von.maske) then return false end
  if r.nach and not S.imNetz(p.ziel, r.nach.netz, r.nach.maske) then return false end
  if r.port and d.zport ~= r.port then return false end
  return true
end

local function erlaubt(p, kette)
  local fw = S.firewall
  if not fw then return true end
  local d = type(p.daten) == "table" and p.daten or {}
  local zurueck = fluss(p.proto, p.ziel, d.zport, p.quelle, d.qport)
  if verfolgung[zurueck] then verfolgung[zurueck] = os.clock(); return true end
  if p.natVerbunden then return true end    -- erlaubte Verbindung mit NAT (nat.lua)
  if p.proto == "icmp" and d.typ ~= "echo" then return true end
  local aktion, getroffen = fw.standard[kette], false
  for _, r in ipairs(fw.regeln) do
    if r.kette == kette and regelPasst(r, p, d) then aktion = r.aktion; getroffen = true; break end
  end
  if not getroffen and p.portfreigabe and kette == "weiter" then aktion = "erlauben" end
  if aktion == "erlauben" then
    verfolgung[fluss(p.proto, p.quelle, d.qport, p.ziel, d.zport)] = os.clock()
    return true
  end
  S.statistik.gesperrt = S.statistik.gesperrt + 1
  return false
end

-- eigene ausgehende Pakete merken, damit die Antworten hereindürfen
function S.merkeFluss(paket)
  if not S.firewall then return end
  local d = type(paket.daten) == "table" and paket.daten or {}
  verfolgung[fluss(paket.proto, paket.quelle, d.qport, paket.ziel, d.zport)] = os.clock()
end

local function verfolgungPflegen()
  local jetzt = os.clock()
  for k, t in pairs(verfolgung) do
    if jetzt - t > 300 then verfolgung[k] = nil end
  end
end

local function ipEingang(p, iface)
  if type(p) ~= "table" or not p.ziel then return end
  if S.nat and iface then
    p = S.nat:eingang(p, iface)
    if not p then S.statistik.verworfen = S.statistik.verworfen + 1; return end
  end
  local fuerMich = p.ziel == ALLE or istEigene(p.ziel)
  if not fuerMich and iface and p.ziel == broadcastVon(iface) then fuerMich = true end
  if fuerMich then
    if iface and not erlaubt(p, "ein") then return end
    verarbeite(p, iface)
  elseif S.cfg.weiterleiten then
    if not erlaubt(p, "weiter") then return end
    weiterleiten(p, iface)
  end
end

local function frameEingang(seite, kanal, msg)
  if kanal ~= S.KANAL or type(msg) ~= "table" or not msg.cceth then return end
  if msg.von == MAC or (msg.an ~= "*" and msg.an ~= MAC) then return end
  local iface = ifaceVon(seite)
  if not iface then return end
  -- Frame aus einem anderen Netz (gleiches Funknetz, andere Schnittstelle)?
  if iface.ip and type(msg.vonIp) == "number" and msg.vonIp ~= 0
    and not S.imNetz(msg.vonIp, iface.ip, iface.maske) then
    return
  end
  local d = msg.daten
  if msg.typ == "arp" and type(d) == "table" then
    lerne(d.absIp, msg.von, iface)
    if d.op == "frage" and iface.ip and d.frageIp == iface.ip then
      sendeFrame(iface, msg.von, "arp", { op = "antwort", absIp = iface.ip })
    end
  elseif msg.typ == "ip" and type(d) == "table" then
    if iface.ip and d.quelle and d.quelle ~= 0 and S.imNetz(d.quelle, iface.ip, iface.maske) then
      lerne(d.quelle, msg.von, iface)
    end
    ipEingang(d, iface)
  end
end

local function netzSchleife()
  local pflege = os.startTimer(1)
  while true do
    local e, a, b, c, d = os.pullEventRaw()
    if e == "modem_message" then
      frameEingang(a, b, d)
    elseif e == "timer" then
      if timerVerb[a] then
        local v = timerVerb[a]
        timerVerb[a] = nil
        if v.timer == a then tcpWiederholen(v) end
      elseif loeschTimer[a] then
        local k = loeschTimer[a]
        loeschTimer[a] = nil
        if verb[k] then entfernen(verb[k]) end
      elseif a == pflege then
        arpPflege()
        verfolgungPflegen()
        if S.nat then S.nat:pflegen() end
        pflege = os.startTimer(1)
      end
    elseif e == "ip_lokal" then
      ipEingang(a, nil)
    end
  end
end

-- ================= DHCP-Client =================
function S.dhcpHolen()
  local iface = S.ifs[1]
  local sock = S.udp(68)
  local function warteAuf(typ, sekunden)
    local ende = os.clock() + sekunden
    while os.clock() < ende do
      local d = sock:empfangen(ende - os.clock())
      if type(d) == "table" and d.typ == typ and d.mac == MAC then return d end
    end
  end
  for _ = 1, 5 do
    sock:senden(ALLE, 67, { typ = "suche", mac = MAC })
    local angebot = warteAuf("angebot", 2)
    if angebot then
      sock:senden(ALLE, 67, { typ = "anfrage", mac = MAC, ip = angebot.ip })
      local ok = warteAuf("bestaetigt", 2)
      if ok then
        iface.ip = S.ipZahl(ok.ip)
        iface.maske = S.maskeZahl(ok.maske)
        S.cfg.gateway = ok.gateway
        S.cfg.dns = ok.dns
        sock:schliessen()
        return true
      end
    end
  end
  sock:schliessen()
  return false
end

-- ================= DNS =================
local dnsCache = {}

local function hostsDatei(name)
  if not fs.exists(S.HOSTS) then return nil end
  local f = fs.open(S.HOSTS, "r")
  local treffer
  while true do
    local l = f.readLine()
    if not l then break end
    local ip, n = l:match("^%s*(%d+%.%d+%.%d+%.%d+)%s+(%S+)")
    if n and n:lower() == name then treffer = ip; break end
  end
  f.close()
  return treffer
end

function S.aufloesen(name, rtype)
  rtype = type(rtype) == "string" and rtype:upper() or "A"
  if rtype == "A" and S.ipZahl(name) then return name end
  name = name:lower()
  if rtype == "A" and name == "localhost" then return S.meineIp() end
  if rtype == "A" then
    local h = hostsDatei(name)
    if h then return h end
  end
  local cacheKey = rtype .. ":" .. name
  local c = dnsCache[cacheKey]
  if c and os.clock() - c.zeit < 120 then return c.wert end
  if not S.cfg.dns then return nil, "Kein DNS-Server eingestellt." end
  local sock = S.udp()
  for _ = 1, 3 do
    sock:senden(S.cfg.dns, 53, { typ = "frage", name = name, rtype = rtype })
    local ende = os.clock() + 1.5
    while os.clock() < ende do
      local d = sock:empfangen(ende - os.clock())
      if type(d) == "table" and d.typ == "antwort" and d.name == name
        and ((d.rtype or "A"):upper() == rtype) then
        sock:schliessen()
        local wert = d.wert ~= nil and d.wert or d.ip
        if wert then
          dnsCache[cacheKey] = { wert = wert, zeit = os.clock() }
          return wert
        end
        return nil, "Name unbekannt: " .. name
      end
    end
  end
  sock:schliessen()
  return nil, "DNS-Server antwortet nicht."
end

-- Eigenen Namen beim DNS-Server eintragen (fuer Server)
-- Aufruf: ip.dnsEintragen(name) -> A-Record mit eigener IP
--         ip.dnsEintragen(name, "MX", { pref = 10, host = "mail.firestrike.mc" })
--         ip.dnsEintragen(name, "SRV", { prio = 10, weight = 0, port = 389, target = "dc.ad.local" })
function S.dnsEintragen(name, rtype, wert)
  if not S.cfg.dns then return false, "Kein DNS-Server eingestellt." end
  rtype = type(rtype) == "string" and rtype:upper() or "A"
  local sock = S.udp()
  for _ = 1, 3 do
    sock:senden(S.cfg.dns, 53, {
      typ = "eintragen",
      name = name:lower(),
      rtype = rtype,
      ip = S.meineIp(),
      wert = wert,
    })
    local d = sock:empfangen(1.5)
    if type(d) == "table" and d.typ == "eingetragen" then
      sock:schliessen()
      return d.ok, d.fehler
    end
  end
  sock:schliessen()
  return false, "DNS-Server antwortet nicht."
end

-- ================= Ping =================
-- Gibt Antworttyp, Absender-IP, Millisekunden zurueck (oder nil)
function S.ping(ziel, sekunden, ttl)
  local ip = S.ipZahl(ziel)
  if not ip then
    local t, fehler = S.aufloesen(ziel)
    if not t then return nil, fehler end
    ip = S.ipZahl(t)
  end
  local id = math.random(1, 1000000000)
  local start = os.epoch("utc")
  local ok, fehler = S.sendeIp(ip, "icmp", { typ = "echo", id = id }, { ttl = ttl })
  if not ok then return nil, fehler end
  local t = os.startTimer(sekunden or 2)
  while true do
    local e, a = os.pullEvent()
    if e == "ip_icmp" and a.id == id then
      return a.typ, S.ipText(a.quelle), os.epoch("utc") - start
    elseif e == "timer" and a == t then
      return nil, "Zeitueberschreitung"
    end
  end
end

-- ================= NAT =================
-- Option je Router, Standard aus: /etc/netz.cfg  nat = { aussen = "<modem oder IP>" }
-- Ablauf und Regeln: siehe nat.lua. S.nat ist nil, solange NAT aus ist.
S.nat = nil

function S.natModul()
  if not package.path:find("/Apps/?.lua", 1, true) then
    package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
  end
  local ok, N = pcall(require, "nat")
  if not ok or type(N) ~= "table" then error("NAT: nat.lua fehlt (update installiere router)", 0) end
  return N
end

-- Ist ein Port auf diesem Computer schon von einem Programm belegt?
function S.portBelegt(proto, port)
  if proto == "udp" then return udpPorts[port] ~= nil end
  if proto == "tcp" then return tcpPorts[port] ~= nil or lauscher[port] ~= nil end
  return false
end

function S.ladeNat()
  S.nat = nil
  local c = S.cfg.nat
  if not c or not S.cfg.weiterleiten then return end
  local name = type(c) == "table" and c.aussen or nil
  local aussen
  for _, i in ipairs(S.ifs) do
    if name and (i.name == name or (i.ip and S.ipText(i.ip) == name)) then aussen = i end
  end
  if not aussen or not aussen.ip then
    error("NAT: aeussere Schnittstelle '" .. tostring(name) .. "' nicht gefunden (/etc/netz.cfg: nat.aussen)", 0)
  end
  S.nat = S.natModul().neu({
    aussen = aussen,
    weg = function(ziel) local i = weg(ziel); return i end,
    belegt = S.portBelegt,
    weiterleitungen = function() return S.firewall and S.firewall.weiterleitungen or {} end,
    ablauf = type(c) == "table" and c.ablauf or nil,
  })
end

-- ================= Gemeinsamer Dienst =================
-- Fuer den Desktop: Konfiguration und Modems einmal oeffnen, danach liefert
-- require("ipstack") in jedem Programm diese Instanz. Der Aufrufer muss
-- S.netzSchleife (und S.dhcpWennNoetig) selbst als Hintergrundablauf
-- laufen lassen und ihm ALLE Ereignisse ausser Tastatur/Maus geben.
S.istDienst = false
S.netzSchleife = netzSchleife

function S.dienst()
  if S.istDienst then return S end
  S.ladeKonfig()
  S.oeffneSchnittstellen()
  S.ladeFirewall()
  S.ladeNat()
  S.istDienst = true
  _G.__ipstack = S
  return S
end

function S.dienstStoppen()
  if _G.__ipstack == S then _G.__ipstack = nil end
  S.istDienst = false
end

function S.dhcpWennNoetig()
  if S.cfg.dhcp and not S.ifs[1].ip then
    print("Hole Adresse per DHCP ...")
    if S.dhcpHolen() then
      print("Adresse: " .. S.meineIp())
      return true
    end
    printError("Kein DHCP-Server gefunden.")
    return false
  end
  return true
end

-- ================= Ablaufsteuerung =================
-- Jeder Aufruf von S.starte hat seine eigene Prozessliste ("Plan"). Neue
-- Prozesse (S.prozess) landen im Plan des Ablaufs, der sie startet - so
-- kommen sich zwei Programme mit gemeinsamem Stack nicht in die Quere.

function S.prozess(fn, name)
  local plan = zuordnung[coroutine.running()]
  if not plan then error("ip.prozess geht nur innerhalb von ip.starte", 2) end
  local p = { co = coroutine.create(fn), name = name or "prozess" }
  zuordnung[p.co] = plan
  plan.prozesse[#plan.prozesse + 1] = p
end

function S.starte(haupt)
  local plan = { prozesse = {}, aufraeumen = {} }
  local function abschluss()
    for _, fn in ipairs(plan.aufraeumen) do pcall(fn) end
    plan.aufraeumen = {}
  end
  local hauptP
  if S.istDienst then
    -- Stack laeuft schon (Desktop): nur das Programm selbst ausfuehren
    hauptP = { co = coroutine.create(function()
      if S.cfg.dhcp and not S.meineIp() then
        print("Warte auf Adresse ...")
        warte(function() return S.meineIp() end, 15)
      end
      return haupt()
    end), name = "haupt" }
    plan.prozesse = { hauptP }
  else
    S.ladeKonfig()
    S.oeffneSchnittstellen()
    S.ladeFirewall()
    S.ladeNat()
    hauptP = { co = coroutine.create(function()
      S.dhcpWennNoetig()
      return haupt()
    end), name = "haupt" }
    plan.prozesse = { { co = coroutine.create(netzSchleife), name = "netz" }, hauptP }
  end
  for _, p in ipairs(plan.prozesse) do zuordnung[p.co] = plan end
  local ereignis = { n = 0 }
  while true do
    local liste = {}
    for _, p in ipairs(plan.prozesse) do liste[#liste + 1] = p end
    for _, p in ipairs(liste) do
      if coroutine.status(p.co) ~= "dead" then
        local ok, filter
        if not p.gestartet then
          p.gestartet = true
          ok, filter = coroutine.resume(p.co)
        elseif p.filter == nil or p.filter == ereignis[1] or ereignis[1] == "terminate" then
          ok, filter = coroutine.resume(p.co, table.unpack(ereignis, 1, ereignis.n))
        else
          ok = true; filter = p.filter
        end
        if not ok then
          if p == hauptP then abschluss(); error(filter, 0) end
          printError(p.name .. ": " .. tostring(filter))
        else
          p.filter = filter
        end
      end
    end
    if coroutine.status(hauptP.co) == "dead" then abschluss(); return end
    local neu = {}
    for _, p in ipairs(plan.prozesse) do
      if coroutine.status(p.co) ~= "dead" then neu[#neu + 1] = p end
    end
    plan.prozesse = neu
    -- neu gestartete Prozesse sofort anlaufen lassen
    local frisch = false
    for _, p in ipairs(plan.prozesse) do if not p.gestartet then frisch = true end end
    if frisch then
      ereignis = { n = 0, "ip_start" }
      ereignis.n = 1
    else
      ereignis = table.pack(os.pullEventRaw())
    end
  end
end

return S
