-- Einheitstest nat.lua: Uebersetzungstabelle ohne Netz, mit eigener Uhr
local T = require("t")
local N = require("nat")

local function ipZahl(t)
  local a, b, c, d = tostring(t):match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  if not a then return nil end
  return ((tonumber(a) * 256 + tonumber(b)) * 256 + tonumber(c)) * 256 + tonumber(d)
end
local A = ipZahl

local AUSSEN = { name = "top", ip = A("100.64.0.2"), maske = A("255.255.255.0") }
local INNEN = { name = "bottom", ip = A("10.0.0.1"), maske = A("255.255.255.0") }

local function imNetz(x, i) return math.floor(x / (4294967296 - i.maske)) == math.floor(i.ip / (4294967296 - i.maske)) end

local function neu(extra)
  local zeit = 0
  local belegt = {}
  local weiter = {}
  local ctx = {
    aussen = AUSSEN,
    weg = function(z) if imNetz(z, INNEN) then return INNEN end return AUSSEN end,
    belegt = function(proto, port) return belegt[proto .. port] == true end,
    weiterleitungen = function() return weiter end,
    uhr = function() return zeit end,
  }
  for k, v in pairs(extra or {}) do ctx[k] = v end
  local nat = N.neu(ctx)
  return nat, { setze = function(t) zeit = t end, belegt = belegt, weiter = weiter }
end

local function tcp(q, qp, z, zp, extra)
  local d = { qport = qp, zport = zp, seq = 1 }
  for k, v in pairs(extra or {}) do d[k] = v end
  return { quelle = A(q), ziel = A(z), ttl = 64, proto = "tcp", daten = d }
end
local function udp(q, qp, z, zp) return { quelle = A(q), ziel = A(z), ttl = 64, proto = "udp", daten = { qport = qp, zport = zp, daten = "x" } } end
local function echo(q, z, id, typ) return { quelle = A(q), ziel = A(z), ttl = 64, proto = "icmp", daten = { typ = typ or "echo", id = id } } end

T.lauf(function()
  -- ===== Masquerading TCP =====
  local nat = neu()
  local p1 = tcp("10.0.0.100", 50000, "100.64.0.3", 80)
  local p2 = tcp("10.0.0.101", 50000, "100.64.0.3", 80)
  local r1 = nat:ausgang(p1, INNEN, AUSSEN)
  local r2 = nat:ausgang(p2, INNEN, AUSSEN)
  T.check("Masquerading: Absender = aeussere Adresse", r1.quelle == AUSSEN.ip and r2.quelle == AUSSEN.ip)
  T.check("Masquerading: Port aus 20000-39999", r1.daten.qport >= N.VON and r1.daten.qport <= N.BIS, r1.daten.qport)
  T.check("Masquerading: gleicher innerer Port -> verschiedene aeussere Ports", r1.daten.qport ~= r2.daten.qport)
  T.check("Original bleibt unveraendert", p1.quelle == A("10.0.0.100") and p1.daten.qport == 50000)
  T.check("Ziel unveraendert", r1.ziel == A("100.64.0.3") and r1.daten.zport == 80 and r1.daten.seq == 1)
  local again = nat:ausgang(tcp("10.0.0.100", 50000, "100.64.0.3", 80), INNEN, AUSSEN)
  -- naechstes Paket derselben Verbindung kommt ueber eingang (Eintrag gefunden)
  local weiterPaket = nat:eingang(tcp("10.0.0.100", 50000, "100.64.0.3", 80), INNEN)
  T.check("Folgepaket: gleicher aeusserer Port, Firewall laesst durch", weiterPaket.natFertig
    and weiterPaket.natVerbunden and weiterPaket.daten.qport == r1.daten.qport,
    tostring(weiterPaket.daten.qport))
  T.check("Doppeltes Anlegen wird abgelehnt", again == nil)
  local a1 = nat:eingang(tcp("100.64.0.3", 80, "100.64.0.2", r1.daten.qport, { ack = 2 }), AUSSEN)
  local a2 = nat:eingang(tcp("100.64.0.3", 80, "100.64.0.2", r2.daten.qport, { ack = 2 }), AUSSEN)
  T.check("Antwort 1 zurueck an 10.0.0.100:50000", a1.ziel == A("10.0.0.100") and a1.daten.zport == 50000 and a1.natVerbunden)
  T.check("Antwort 2 zurueck an 10.0.0.101:50000", a2.ziel == A("10.0.0.101") and a2.daten.zport == 50000)
  T.check("Antwort: Absender bleibt der Server", a1.quelle == A("100.64.0.3") and a1.daten.qport == 80)
  local fremd = nat:eingang(tcp("100.64.0.9", 80, "100.64.0.2", r1.daten.qport), AUSSEN)
  T.check("Fremder Absender auf denselben Port: nicht uebersetzt", fremd.ziel == AUSSEN.ip and not fremd.natFertig)

  -- ===== UDP + Ablauf =====
  local u = nat:ausgang(udp("10.0.0.100", 1234, "100.65.0.53", 53), INNEN, AUSSEN)
  T.check("UDP uebersetzt", u and u.quelle == AUSSEN.ip)
  T.check("Eintraege: 3", nat.anzahl == 3, nat.anzahl)
  -- (Uhr steht bei 0) TCP 300 s, UDP 120 s
  local _, uhr = nat, nil
  nat, uhr = neu()
  local uu = nat:ausgang(udp("10.0.0.100", 1234, "100.65.0.53", 53), INNEN, AUSSEN)
  local tt = nat:ausgang(tcp("10.0.0.100", 40000, "100.65.0.53", 80), INNEN, AUSSEN)
  -- (TCP bekommt sofort eine Antwort, sonst liefe es nach 30 s ab)
  nat:eingang(tcp("100.65.0.53", 80, "100.64.0.2", tt.daten.qport, { ack = 1 }), AUSSEN)
  uhr.setze(25)
  nat:pflegen()
  local ua = nat:eingang(udp("100.65.0.53", 53, "100.64.0.2", uu.daten.qport), AUSSEN)
  T.check("UDP-Antwort nach 25 s", ua.natFertig and ua.ziel == A("10.0.0.100"))
  uhr.setze(100)
  nat:eingang(udp("10.0.0.100", 1234, "100.65.0.53", 53), INNEN)
  uhr.setze(221)
  nat:pflegen()
  ua = nat:eingang(udp("100.65.0.53", 53, "100.64.0.2", uu.daten.qport), AUSSEN)
  T.check("UDP abgelaufen 121 s nach letzter Nutzung", not ua.natFertig and nat.anzahl == 1, nat.anzahl)
  uhr.setze(299)
  nat:pflegen()
  T.check("TCP nach 299 s noch da", nat.anzahl == 1)
  -- FIN: kurze Frist
  nat:eingang(tcp("10.0.0.100", 40000, "100.65.0.53", 80, { fin = true }), INNEN)
  uhr.setze(310)
  nat:pflegen()
  T.check("TCP nach FIN: noch innerhalb 20 s", nat.anzahl == 1)
  uhr.setze(330)
  nat:pflegen()
  T.check("TCP nach FIN: nach 21 s weg", nat.anzahl == 0)
  local ta = nat:eingang(tcp("100.65.0.53", 80, "100.64.0.2", tt.daten.qport), AUSSEN)
  T.check("Antwort nach Ablauf nicht mehr uebersetzt", not ta.natFertig)

  -- ohne Antwort: kurze Frist
  nat, uhr = neu()
  nat:ausgang(tcp("10.0.0.100", 41000, "100.65.0.53", 80, { syn = true }), INNEN, AUSSEN)
  local mitAntwort = nat:ausgang(tcp("10.0.0.100", 41001, "100.65.0.53", 80, { syn = true }), INNEN, AUSSEN)
  nat:eingang(tcp("100.65.0.53", 80, "100.64.0.2", mitAntwort.daten.qport, { syn = true, ack = 1 }), AUSSEN)
  uhr.setze(31)
  nat:pflegen()
  T.check("Ohne Antwort nach 31 s weg, mit Antwort noch da", nat.anzahl == 1
    and nat:suche(N.tupel(tcp("10.0.0.100", 41001, "100.65.0.53", 80))) ~= nil, nat.anzahl)

  -- eigene Ablaufzeiten
  nat, uhr = neu({ ablauf = { udp = 10, unsinn = 5, tcp = "x" } })
  T.check("Ablauf aus netz.cfg: udp 10, tcp Standard", nat.ablauf.udp == 10 and nat.ablauf.tcp == N.ABLAUF.tcp
    and nat.ablauf.unsinn == nil)

  -- ===== Grenze =====
  local altMax = N.MAX
  N.MAX = 3
  nat, uhr = neu()
  for i = 1, 3 do nat:ausgang(udp("10.0.0.100", 1000 + i, "100.65.0.53", 53), INNEN, AUSSEN) end
  local voll = nat:ausgang(udp("10.0.0.100", 1004, "100.65.0.53", 53), INNEN, AUSSEN)
  T.check("Tabelle voll: neue Verbindung verworfen", voll == nil and nat.statistik.voll == 1)
  uhr.setze(500)
  local wieder = nat:ausgang(udp("10.0.0.100", 1005, "100.65.0.53", 53), INNEN, AUSSEN)
  T.check("Tabelle voll: alte Eintraege laufen ab, Platz wieder frei", wieder ~= nil and nat.anzahl == 1, nat.anzahl)
  N.MAX = altMax

  -- ===== Ports: belegt und Weiterleitung werden uebersprungen =====
  nat, uhr = neu()
  uhr.belegt["tcp" .. N.VON] = true
  uhr.weiter[1] = { proto = "tcp", port = N.VON + 1, ziel = A("10.0.0.80") }
  local pp = nat:ausgang(tcp("10.0.0.100", 5, "100.65.0.53", 80), INNEN, AUSSEN)
  T.check("Port: belegt und Weiterleitung uebersprungen", pp.daten.qport == N.VON + 2, pp.daten.qport)
  T.check("RST ohne Eintrag wird nicht uebersetzt", nat:ausgang(tcp("10.0.0.100", 6, "100.65.0.53", 80, { rst = true }), INNEN, AUSSEN) == nil)

  -- ===== Richtungen =====
  local durch = tcp("100.64.0.9", 7, "100.64.0.3", 80)
  T.check("Durchgang draussen -> draussen unveraendert", nat:ausgang(durch, AUSSEN, AUSSEN) == durch)
  T.check("Von draussen direkt nach innen: verworfen", nat:ausgang(tcp("100.64.0.9", 7, "10.0.0.80", 80), AUSSEN, INNEN) == nil)
  local innen = tcp("10.0.0.100", 7, "10.0.0.80", 80)
  T.check("Innen -> innen unveraendert", nat:ausgang(innen, INNEN, INNEN) == innen)
  local eigen = tcp("100.64.0.2", 7, "100.64.0.3", 80)
  T.check("Paket mit aeusserer Adresse als Absender unveraendert", nat:ausgang(eigen, INNEN, AUSSEN) == eigen)

  -- ===== Portweiterleitung =====
  nat, uhr = neu()
  uhr.weiter[1] = { proto = "tcp", port = 80, ziel = A("10.0.0.80") }
  uhr.weiter[2] = { proto = "tcp", port = 8080, ziel = A("10.0.0.80"), zport = 80 }
  local w = nat:eingang(tcp("100.64.0.9", 4000, "100.64.0.2", 80, { syn = true }), AUSSEN)
  T.check("Weiterleitung: Ziel 10.0.0.80:80", w.ziel == A("10.0.0.80") and w.daten.zport == 80 and w.portfreigabe)
  T.check("Weiterleitung: Absender bleibt (von draussen)", w.quelle == A("100.64.0.9") and w.daten.qport == 4000)
  local wa = nat:eingang(tcp("10.0.0.80", 80, "100.64.0.9", 4000, { ack = 1 }), INNEN)
  T.check("Weiterleitung: Antwort mit aeusserer Adresse", wa.quelle == AUSSEN.ip and wa.daten.qport == 80 and wa.natVerbunden)
  local w2 = nat:eingang(tcp("100.64.0.9", 4001, "100.64.0.2", 8080), AUSSEN)
  T.check("Weiterleitung 8080 -> 80", w2.ziel == A("10.0.0.80") and w2.daten.zport == 80)
  local wf = nat:eingang(tcp("100.64.0.9", 4000, "100.64.0.2", 80, { ack = 5 }), AUSSEN)
  T.check("Weiterleitung: Folgepaket wird neu geprueft (Freigabe, nicht verbunden)", wf.portfreigabe
    and not wf.natVerbunden and wf.ziel == A("10.0.0.80"))
  local wu = nat:eingang(udp("100.64.0.9", 4000, "100.64.0.2", 80), AUSSEN)
  T.check("Weiterleitung nur fuer das Protokoll der Regel", wu.ziel == AUSSEN.ip and not wu.natFertig)
  local wr = nat:eingang(tcp("100.64.0.9", 4100, "100.64.0.2", 80, { rst = true }), AUSSEN)
  T.check("RST legt keine Weiterleitung an", wr.ziel == AUSSEN.ip)
  local wx = nat:eingang(tcp("100.64.0.9", 4100, "100.64.0.3", 80), AUSSEN)
  T.check("Weiterleitung nur an die aeussere Adresse", wx.ziel == A("100.64.0.3") and not wx.natFertig)
  -- Hairpin
  local h = nat:eingang(tcp("10.0.0.100", 5000, "100.64.0.2", 80, { syn = true }), INNEN)
  T.check("Hairpin: Ziel innen, Absender Router innen", h.ziel == A("10.0.0.80") and h.quelle == INNEN.ip
    and h.daten.qport >= N.VON, tostring(h.daten.qport))
  local ha = nat:eingang(tcp("10.0.0.80", 80, "10.0.0.1", h.daten.qport), INNEN)
  T.check("Hairpin: Antwort an den Client mit aeusserer Adresse", ha.ziel == A("10.0.0.100") and ha.daten.zport == 5000
    and ha.quelle == AUSSEN.ip and ha.daten.qport == 80)

  -- ===== ICMP =====
  nat, uhr = neu()
  local e1 = nat:ausgang(echo("10.0.0.100", "100.65.0.53", 77), INNEN, AUSSEN)
  local e2 = nat:ausgang(echo("10.0.0.101", "100.65.0.53", 77), INNEN, AUSSEN)
  T.check("Ping: ID bleibt, wenn frei", e1.daten.id == 77 and e1.quelle == AUSSEN.ip)
  T.check("Ping: gleiche ID von zweitem Rechner -> neue ID", e2.daten.id ~= 77)
  local ea = nat:eingang(echo("100.65.0.53", "100.64.0.2", e2.daten.id, "echo_antwort"), AUSSEN)
  T.check("Ping-Antwort an den zweiten Rechner mit alter ID", ea.ziel == A("10.0.0.101") and ea.daten.id == 77)
  -- Fehler mit orig (Traceroute)
  local fz = { quelle = A("100.64.0.1"), ziel = AUSSEN.ip, ttl = 64, proto = "icmp",
    daten = { typ = "zeit", id = e2.daten.id, orig = { proto = "icmp", quelle = AUSSEN.ip, ziel = A("100.65.0.53"),
      qport = e2.daten.id, zport = e2.daten.id } } }
  local fr = nat:eingang(fz, AUSSEN)
  T.check("ICMP zeit (orig) zurueck an 10.0.0.101 mit ID 77", fr.ziel == A("10.0.0.101") and fr.daten.id == 77
    and fr.daten.orig.quelle == A("10.0.0.101") and fr.quelle == A("100.64.0.1"))
  -- Fehler ohne orig: ueber die Echo-ID
  local fo = nat:eingang({ quelle = A("100.64.0.1"), ziel = AUSSEN.ip, ttl = 64, proto = "icmp",
    daten = { typ = "zeit", id = 77 } }, AUSSEN)
  T.check("ICMP zeit ohne orig ueber die Echo-ID", fo.ziel == A("10.0.0.100") and fo.daten.id == 77)
  -- Fehler zu TCP
  local tp = nat:ausgang(tcp("10.0.0.100", 9000, "100.70.0.1", 80), INNEN, AUSSEN)
  local fu = nat:eingang({ quelle = A("100.64.0.1"), ziel = AUSSEN.ip, ttl = 64, proto = "icmp",
    daten = { typ = "unerreichbar", orig = { proto = "tcp", quelle = AUSSEN.ip, qport = tp.daten.qport,
      ziel = A("100.70.0.1"), zport = 80 } } }, AUSSEN)
  T.check("ICMP unerreichbar zu TCP zurueckuebersetzt", fu.ziel == A("10.0.0.100") and fu.daten.orig.qport == 9000)
  local fx = { quelle = A("100.64.0.1"), ziel = AUSSEN.ip, ttl = 64, proto = "icmp",
    daten = { typ = "unerreichbar", orig = { proto = "tcp", quelle = AUSSEN.ip, qport = 1, ziel = A("1.2.3.4"), zport = 80 } } }
  T.check("ICMP-Fehler ohne Eintrag bleibt beim Router", nat:eingang(fx, AUSSEN) == fx)
  local fi = nat:ausgang({ quelle = A("10.0.0.5"), ziel = A("100.64.0.9"), ttl = 64, proto = "icmp",
    daten = { typ = "unerreichbar", orig = { proto = "udp", quelle = A("100.64.0.9"), ziel = A("10.0.0.7"), qport = 1, zport = 2 } } },
    INNEN, AUSSEN)
  T.check("ICMP-Fehler von innen: Absender und Kopf verborgen", fi.quelle == AUSSEN.ip and fi.daten.orig == nil)
  T.check("Unbekanntes Protokoll von innen verworfen",
    nat:ausgang({ quelle = A("10.0.0.5"), ziel = A("100.64.0.9"), ttl = 64, proto = "gre", daten = {} }, INNEN, AUSSEN) == nil)
  T.check("Kaputte Ports werden nicht uebersetzt", N.tupel(tcp("10.0.0.1", "x", "1.1.1.1", 80)) == nil
    and N.tupel(tcp("10.0.0.1", 1.5, "1.1.1.1", 80)) == nil and N.tupel(tcp("10.0.0.1", 70000, "1.1.1.1", 80)) == nil)

  -- ===== Firewall-Zeilen =====
  local function lies(z)
    local w = {}
    for x in z:lower():gmatch("%S+") do w[#w + 1] = x end
    return N.leseWeiterleitung(w, ipZahl)
  end
  local r = lies("weiterleiten tcp 80 nach 10.1.0.10")
  T.check("Regel: weiterleiten tcp 80 nach 10.1.0.10", r and r.proto == "tcp" and r.port == 80
    and r.ziel == A("10.1.0.10") and r.zport == nil)
  r = lies("weiterleiten udp 5000 nach 10.1.0.10 port 53")
  T.check("Regel: mit Zielport", r and r.proto == "udp" and r.zport == 53)
  for _, z in ipairs({ "weiterleiten icmp 1 nach 10.1.0.10", "weiterleiten tcp 0 nach 10.1.0.10",
    "weiterleiten tcp 70000 nach 10.1.0.10", "weiterleiten tcp 80 zu 10.1.0.10", "weiterleiten tcp 80 nach 10.1.0",
    "weiterleiten tcp 80 nach 10.1.0.10 port", "weiterleiten tcp 80 nach 10.1.0.10 port 0",
    "weiterleiten tcp 80 nach 10.1.0.10 port 80 extra", "weiterleiten tcp 80 nach 10.1.0.10 extra",
    "weiterleiten tcp x nach 10.1.0.10" }) do
    T.check("Regel abgelehnt: " .. z, lies(z) == nil)
  end
end)
