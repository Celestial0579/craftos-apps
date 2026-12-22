-- nat.lua - Adressuebersetzung (NAT) fuer Router im CraftOS-Netz
--
-- Wird von ipstack.lua geladen, wenn /etc/netz.cfg auf einem Router den
-- Abschnitt "nat" hat (Standard: aus):
--
--   nat = { aussen = "top" }     -- Modem (oder IP) der aeusseren Schnittstelle
--   nat = { aussen = "top", ablauf = { tcp = 300, udp = 120, icmp = 30 } }
--
-- Masquerading: Pakete aus den inneren Netzen, die der Router ueber die
-- aeussere Schnittstelle weiterleitet, bekommen die aeussere Router-Adresse
-- als Absender (TCP/UDP mit eigenem Port aus 20000-39999, Ping mit der
-- Echo-ID). Die Antworten uebersetzt der Router zurueck.
--
-- Portweiterleitung in /etc/firewall.cfg:
--   weiterleiten tcp 80 nach 10.1.0.10            -- aussen 80 -> innen 80
--   weiterleiten tcp 8080 nach 10.1.0.10 port 80  -- aussen 8080 -> innen 80
-- Eine Weiterleitung gibt den Port in der Firewall frei (Kette "weiter"),
-- solange keine ausdrueckliche "sperren"-Regel passt. Fragt ein Computer aus
-- dem inneren Netz die aeussere Adresse an (z. B. weil der DNS sie liefert),
-- wird auch sein Absender auf den Router umgeschrieben (Hairpin-NAT), damit
-- die Antwort wieder ueber den Router laeuft.
--
-- ICMP-Fehler (zeit, unerreichbar) tragen den Kopf des ausloesenden Pakets
-- im Feld "orig". Damit uebersetzt der Router auch sie zurueck (Traceroute
-- durch NAT). Aeltere Router ohne "orig": Rueckweg ueber die Echo-ID.
--
-- Jede Verbindung ist ein Eintrag mit zwei Schluesseln:
--   hin   = Paket, wie es vor der Uebersetzung ankommt  -> trans
--   rueck = Antwort auf trans                           -> Kehrwert von orig
-- Eintraege laufen nach Inaktivitaet ab; mehr als N.MAX nimmt der Router
-- nicht an (neue Verbindungen werden dann verworfen). Solange keine Antwort
-- kam, gilt die kurze Frist "offen" (30 s): eine Flut unbeantworteter
-- Anfragen fuellt die Tabelle so nicht fuer Minuten.

local N = {}

N.VON, N.BIS = 20000, 39999
N.MAX = 1000
N.ABLAUF = { tcp = 300, tcp_ende = 20, udp = 120, icmp = 30, offen = 30 }

-- ================= Hilfen =================
local function istFehler(p)
  local d = p.daten
  return p.proto == "icmp" and type(d) == "table" and (d.typ == "zeit" or d.typ == "unerreichbar")
end
N.istFehler = istFehler

local function istPort(x) return type(x) == "number" and x >= 0 and x <= 65535 and x % 1 == 0 end

-- Tupel eines Pakets: { proto, s, sp, d, dp } oder nil, wenn NAT es nicht kennt
local function tupel(p)
  local d = p.daten
  if type(d) ~= "table" or type(p.quelle) ~= "number" or type(p.ziel) ~= "number" then return nil end
  if p.proto == "tcp" or p.proto == "udp" then
    if istPort(d.qport) and istPort(d.zport) then
      return { proto = p.proto, s = p.quelle, sp = d.qport, d = p.ziel, dp = d.zport }
    end
  elseif p.proto == "icmp" and (d.typ == "echo" or d.typ == "echo_antwort")
    and (type(d.id) == "number" or type(d.id) == "string") then
    return { proto = "icmp", s = p.quelle, sp = d.id, d = p.ziel, dp = d.id }
  end
  return nil
end
N.tupel = tupel

local function schluessel(t)
  return t.proto .. "|" .. tostring(t.s) .. ":" .. tostring(t.sp) .. ">" .. tostring(t.d) .. ":" .. tostring(t.dp)
end
N.schluessel = schluessel

local function kehr(t) return { proto = t.proto, s = t.d, sp = t.dp, d = t.s, dp = t.sp } end
N.kehr = kehr

local function kopie(p)
  local q = {}
  for k, v in pairs(p) do q[k] = v end
  if type(p.daten) == "table" then
    q.daten = {}
    for k, v in pairs(p.daten) do q.daten[k] = v end
  end
  return q
end

-- Paket mit neuem Tupel (Adressen und Ports)
local function anwenden(p, t)
  local q = kopie(p)
  q.quelle, q.ziel = t.s, t.d
  if t.proto == "icmp" then q.daten.id = t.sp
  else q.daten.qport, q.daten.zport = t.sp, t.dp end
  return q
end

local function origTupel(o, ersatzId)
  if type(o) ~= "table" or type(o.quelle) ~= "number" or type(o.ziel) ~= "number" then return nil end
  if o.proto == "icmp" then
    local id = o.qport
    if id == nil then id = ersatzId end
    if id == nil then return nil end
    return { proto = "icmp", s = o.quelle, sp = id, d = o.ziel, dp = id }
  elseif (o.proto == "tcp" or o.proto == "udp") and istPort(o.qport) and istPort(o.zport) then
    return { proto = o.proto, s = o.quelle, sp = o.qport, d = o.ziel, dp = o.zport }
  end
  return nil
end

local function alsOrig(t)
  return { proto = t.proto, quelle = t.s, qport = t.sp, ziel = t.d, zport = t.dp }
end

-- ================= Tabelle =================
-- ctx = {
--   aussen      Schnittstelle (Tabelle mit .ip) - die aeussere Seite
--   weg(ziel)   Schnittstelle, ueber die ein Ziel erreicht wird (oder nil)
--   eigene(ip)  true, wenn ip eine Adresse dieses Routers ist
--   belegt(proto, port)  true, wenn ein eigenes Programm den Port nutzt
--   weiterleitungen()    Liste { proto, port, ziel (Zahl), zport }
--   ablauf      Sekunden je Protokoll (optional)
--   uhr()       Zeit in Sekunden (Standard os.clock)
-- }
function N.neu(ctx)
  local nat = {
    aussen = ctx.aussen, hin = {}, rueck = {}, perId = {}, anzahl = 0,
    naechster = N.VON,
    statistik = { neu = 0, uebersetzt = 0, voll = 0, abgelaufen = 0 },
  }
  local ablauf = {}
  for k, v in pairs(N.ABLAUF) do ablauf[k] = v end
  for k, v in pairs(type(ctx.ablauf) == "table" and ctx.ablauf or {}) do
    if N.ABLAUF[k] and type(v) == "number" and v > 0 then ablauf[k] = v end
  end
  nat.ablauf = ablauf
  local uhr = ctx.uhr or os.clock

  local function weiterleitungFuer(proto, port)
    for _, w in ipairs(ctx.weiterleitungen and ctx.weiterleitungen() or {}) do
      if w.proto == proto and w.port == port then return w end
    end
  end

  local function idSchluessel(ip, id) return tostring(ip) .. "#" .. tostring(id) end

  local function entfernen(e)
    nat.hin[e.k1], nat.rueck[e.k2] = nil, nil
    if e.kId and nat.perId[e.kId] == e then nat.perId[e.kId] = nil end
    nat.anzahl = nat.anzahl - 1
  end

  function nat:pflegen()
    local jetzt = uhr()
    local alt = {}
    for _, e in pairs(self.hin) do
      local grenze = ablauf[e.orig.proto] or 60
      if e.orig.proto == "tcp" and e.ende then grenze = ablauf.tcp_ende end
      if not e.beantwortet then grenze = math.min(grenze, ablauf.offen) end
      if jetzt - e.zeit > grenze then alt[#alt + 1] = e end
    end
    for _, e in ipairs(alt) do entfernen(e) end
    self.statistik.abgelaufen = self.statistik.abgelaufen + #alt
    return #alt
  end

  local function anlegen(orig, trans)
    if nat.anzahl >= N.MAX then nat:pflegen() end
    if nat.anzahl >= N.MAX then
      nat.statistik.voll = nat.statistik.voll + 1
      return nil
    end
    local e = { orig = orig, trans = trans, zeit = uhr(), k1 = schluessel(orig), k2 = schluessel(kehr(trans)) }
    if nat.hin[e.k1] or nat.rueck[e.k2] then return nil end
    nat.hin[e.k1], nat.rueck[e.k2] = e, e
    if orig.proto == "icmp" then
      e.kId = idSchluessel(trans.s, trans.sp)
      nat.perId[e.kId] = e
    end
    nat.anzahl = nat.anzahl + 1
    nat.statistik.neu = nat.statistik.neu + 1
    return e
  end

  -- Port fuer eine neue Uebersetzung mit Absender sIp zum Ziel (d, dp).
  -- Frei heisst: keine Antwort auf diesen Port ist schon vergeben, kein
  -- eigenes Programm nutzt ihn, keine Portweiterleitung liegt darauf.
  local function freierPort(proto, sIp, d, dp)
    local groesse = N.BIS - N.VON + 1
    for _ = 1, groesse do
      local p = nat.naechster
      nat.naechster = p >= N.BIS and N.VON or p + 1
      local k = schluessel({ proto = proto, s = d, sp = dp, d = sIp, dp = p })
      if not nat.rueck[k] and not (ctx.belegt and ctx.belegt(proto, p))
        and not (sIp == nat.aussen.ip and weiterleitungFuer(proto, p)) then
        return p
      end
    end
  end

  local function freieId(sIp, id, d)
    for versuch = 1, 50 do
      local k = schluessel({ proto = "icmp", s = d, sp = id, d = sIp, dp = id })
      if not nat.rueck[k] and not nat.perId[idSchluessel(sIp, id)] then return id end
      id = math.random(1, 1000000000)
      if versuch == 50 then return nil end
    end
  end

  local function neuerAbsender(t, sIp)
    local u = { proto = t.proto, s = sIp, d = t.d, dp = t.dp }
    if t.proto == "icmp" then
      u.sp = freieId(sIp, t.sp, t.d)
      u.dp = u.sp
    else
      u.sp = freierPort(t.proto, sIp, t.d, t.dp)
    end
    if u.sp == nil then return nil end
    return u
  end

  local function benutzt(e, p)
    e.zeit = uhr()
    local d = p.daten
    if p.proto == "tcp" and type(d) == "table" and (d.fin or d.rst) then e.ende = true end
  end

  function nat:suche(t)
    local k = schluessel(t)
    local e = self.hin[k]
    if e then return e, "hin" end
    e = self.rueck[k]
    if e then return e, "rueck" end
  end

  local function uebersetze(t, e, richtung)
    if richtung == "hin" then return e.trans end
    return kehr(e.orig)
  end

  -- ICMP-Fehler: das ausloesende Paket (orig) und den Empfaenger zurueckuebersetzen
  local function fehlerRein(p, inIf)
    local d = p.daten
    local P = origTupel(d.orig, d.id)
    if P then
      local frage = kehr(P)               -- so saehe eine Antwort auf P aus
      local e, richtung = nat:suche(frage)
      if not e then return p end
      benutzt(e, p)
      local P0 = kehr(uebersetze(frage, e, richtung))
      local q = kopie(p)
      q.ziel = P0.s
      q.daten.orig = alsOrig(P0)
      if P0.proto == "icmp" then q.daten.id = P0.sp end
      -- Meldung aus dem inneren Netz nach draussen: Absender verbergen
      if inIf ~= nat.aussen and ctx.weg and ctx.weg(P0.s) == nat.aussen then q.quelle = nat.aussen.ip end
      q.natFertig = true
      nat.statistik.uebersetzt = nat.statistik.uebersetzt + 1
      return q
    end
    if d.orig == nil and d.id ~= nil then
      local e = nat.perId[idSchluessel(p.ziel, d.id)]
      if e then
        benutzt(e, p)
        local q = kopie(p)
        q.ziel, q.daten.id = e.orig.s, e.orig.sp
        q.natFertig = true
        nat.statistik.uebersetzt = nat.statistik.uebersetzt + 1
        return q
      end
    end
    return p
  end

  -- Paket aus dem Netz, vor Firewall und Weiterleitung. Rueckgabe: Paket
  -- (eventuell uebersetzte Kopie) oder nil = verwerfen.
  --   q.natFertig   schon uebersetzt, beim Weiterleiten nicht noch einmal
  --   q.portfreigabe  gehoert zu einer Portweiterleitung (Firewall gibt frei)
  --   q.natVerbunden  gehoert zu einer erlaubten Verbindung (Firewall laesst durch)
  function nat:eingang(p, inIf)
    if istFehler(p) then return fehlerRein(p, inIf) end
    local t = tupel(p)
    if not t then return p end
    local e, richtung = self:suche(t)
    if e then
      benutzt(e, p)
      if richtung == "rueck" then e.beantwortet = true end
      local q = anwenden(p, uebersetze(t, e, richtung))
      q.natFertig = true
      -- Verbindungen aus dem Masquerading hat die Firewall schon beim ersten
      -- Paket erlaubt (vor der Uebersetzung), Antworten gehoeren dazu. Bei
      -- Portweiterleitungen prueft sie jedes Paket in Hinrichtung neu, damit
      -- eine Sperre auch fuer Wiederholungen gilt.
      if e.freigabe and richtung == "hin" then q.portfreigabe = true
      else q.natVerbunden = true end
      self.statistik.uebersetzt = self.statistik.uebersetzt + 1
      return q
    end
    -- Portweiterleitung: an die aeussere Adresse, neuer Fluss
    if p.ziel == self.aussen.ip and t.proto ~= "icmp" and not (t.proto == "tcp" and p.daten.rst) then
      local w = weiterleitungFuer(t.proto, t.dp)
      if w then
        local neu = { proto = t.proto, s = t.s, sp = t.sp, d = w.ziel, dp = w.zport or t.dp }
        if inIf ~= self.aussen then
          -- Hairpin: Absender auf den Router, sonst antwortet der Server direkt
          local oi = ctx.weg and ctx.weg(w.ziel)
          if oi and oi.ip then
            local u = neuerAbsender(neu, oi.ip)
            if not u then self.statistik.voll = self.statistik.voll + 1; return nil end
            neu.s, neu.sp = u.s, u.sp
          end
        end
        local eintrag = anlegen(t, neu)
        if not eintrag then return nil end
        eintrag.freigabe = true
        benutzt(eintrag, p)
        local q = anwenden(p, neu)
        q.natFertig, q.portfreigabe = true, true
        return q
      end
    end
    return p
  end

  -- Paket, das der Router weiterleitet (nach der Firewall). outIf = Schnittstelle
  -- nach draussen. Rueckgabe: Paket oder nil = verwerfen.
  function nat:ausgang(p, inIf, outIf)
    if p.natFertig then return p end
    if inIf == self.aussen then
      -- von draussen direkt an eine innere Adresse: das innere Netz bleibt
      -- verborgen, nur uebersetzte Pakete (Antworten, Weiterleitungen) kommen
      -- hinein. Durchgang draussen -> draussen bleibt erlaubt.
      if outIf ~= self.aussen then self.statistik.verborgen = (self.statistik.verborgen or 0) + 1; return nil end
      return p
    end
    if outIf ~= self.aussen or p.quelle == self.aussen.ip then return p end
    if istFehler(p) then
      -- Fehler von innen ohne passenden Eintrag: inneren Absender verbergen
      local q = kopie(p)
      q.quelle = self.aussen.ip
      q.daten.orig = nil
      return q
    end
    local t = tupel(p)
    if not t then return nil end
    if t.proto == "tcp" and p.daten.rst then return nil end
    local neu = neuerAbsender(t, self.aussen.ip)
    if not neu then self.statistik.voll = self.statistik.voll + 1; return nil end
    local e = anlegen(t, neu)
    if not e then return nil end
    benutzt(e, p)
    return anwenden(p, neu)
  end

  -- Liste fuer Anzeige und Tests
  function nat:eintraege()
    local l = {}
    for _, e in pairs(self.hin) do
      l[#l + 1] = { proto = e.orig.proto, innen = e.orig, aussen = e.trans, weiter = e.freigabe == true,
                    alter = uhr() - e.zeit }
    end
    return l
  end

  return nat
end

-- Zeile "weiterleiten <tcp|udp> <port> nach <ip> [port <n>]" (Woerter klein)
-- Rueckgabe: Regel oder nil
function N.leseWeiterleitung(w, ipZahl)
  if w[1] ~= "weiterleiten" or (w[2] ~= "tcp" and w[2] ~= "udp") then return nil end
  local port = tonumber(w[3])
  if not port or not istPort(port) or port == 0 or w[4] ~= "nach" then return nil end
  local ziel = ipZahl(w[5] or "")
  if not ziel then return nil end
  local zport
  if w[6] ~= nil then
    if w[6] ~= "port" or #w ~= 7 then return nil end
    zport = tonumber(w[7])
    if not zport or not istPort(zport) or zport == 0 then return nil end
  end
  return { proto = w[2], port = port, ziel = ziel, zport = zport }
end

return N
