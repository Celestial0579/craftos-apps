-- Pocket-Computer mit Funkmodem: echtes mobil.lua mit simulierter Bedienung.
-- Die "Luft" (Computer 0) bestimmt, welche Zugangspunkte er hoert:
--   x = -80  nur Halle (Schluessel)    x = 0    nur Zentrale
--   x = 55   Zentrale + Aussenposten   x = 150  nur Aussenposten
--   x = 400  keiner
-- Danach Endermodem (ueberall Empfang). Server: DNS, DC, SMB, AI in der
-- Zentrale (10.0.0.0/24; die Zugangspunkte Zentrale und Halle haengen am
-- selben Kabel), der Aussenposten (10.1.0.0/24) haengt am Router.
-- TLS ist Pflicht: DC, SMB und AI sprechen nur TLS (Test-CA aus
-- tests/lib/testca.lua). Der Pocket kennt die CA anfangs nicht; der Test
-- traegt erst eine fremde, dann die richtige ein (wie ein Spieler mit edit).
local T = require("t")
local DC = 2                       -- Computer-ID = MAC des DC (tests/run.py)
local MAC = os.getComputerID()
periphemu.create("back", "modem", 33)
peripheral.call("back", "open", 6599)
T.datei("/etc/ad.cfg", { domain = "ad.local", dcHost = "dc.ad.local", dcPort = 389 })

-- CraftOS-PC hat keine pocket-API: equipBack tauscht hier das Funkmodem
-- gegen ein Endermodem "aus dem Inventar" und meldet das der Luft
local ender = false
_G.pocket = {
  equipBack = function()
    if ender then return false, "Kein anderes Modem im Inventar" end
    periphemu.remove("back")
    periphemu.create("back", "modem", 33)
    peripheral.call("back", "open", 6599)
    peripheral.call("back", "transmit", 6599, 6599, { ender = true })
    ender = true
    return true
  end,
  unequipBack = function() return false, "nicht nachgebildet" end,
}

-- Zu- und Absagen der Zugangspunkte an fremde MACs (Rohtests) sammeln;
-- jede Warteschleife schaut mit, damit keine verloren geht
local postfach = {}
local function beobachte(e, b, d)
  if e == "modem_message" and b == 6500 and type(d) == "table" and d.ccfunk and d.mac ~= MAC
    and (d.typ == "angenommen" or d.typ == "abgelehnt") then
    postfach[#postfach + 1] = d
  end
end

local function warte(s)
  local t = os.startTimer(s)
  repeat
    local e, a, b, _, d = os.pullEventRaw()
    beobachte(e, b, d)
  until e == "timer" and a == t
end

local function warteBis(fn, s)
  for _ = 1, (s or 10) * 4 do
    if fn() then return true end
    warte(0.25)
  end
  return fn() and true or false
end

local function taste(k) os.queueEvent("key", k, false) end
local function zeichen(c) os.queueEvent("char", c) end
local function tippe(text)
  for c in text:gmatch(".") do zeichen(c) end
  taste(keys.enter)
end

-- Steuerkanal zur Luft: Position, Endermodem, Kabel, Mitschnitt pruefen
local luftNr = 0
local function luft(msg)
  luftNr = luftNr + 1
  msg.id = luftNr
  peripheral.call("back", "transmit", 6599, 6599, msg)
  local t = os.startTimer(3)
  while true do
    local e, a, b, _, d = os.pullEventRaw()
    beobachte(e, b, d)
    if e == "modem_message" and b == 6599 and type(d) == "table" and d.id == msg.id then return d end
    if e == "timer" and a == t then return nil end
  end
end
local function gehe(x) return luft({ pos = { x, 70, 0 } }) ~= nil end
local function gesehen(text)
  local r = luft({ frage = "gesehen", text = text })
  return r and r.gesehen
end
local function marke()
  local r = luft({})
  return r and r.nr or 0
end
local function zaehle(filter)                 -- -1: Luft antwortet nicht
  filter.frage = "zaehle"
  local r = luft(filter)
  return r and r.anzahl or -1
end
local function amKabel(frame) return luft({ kabel = frame }) ~= nil end
local function gefaelscht()
  local r = luft({ frage = "gefaelscht" })
  return r and r.gefaelscht or -1
end

-- Pruef-Frame: ARP (kommt durch den TLS-Filter), op = "pruef" macht ihn im
-- Mitschnitt kenntlich und laesst ihn bei allen Empfaengern folgenlos
local function arp(von, an, ap)
  return { cceth = 1, von = von, an = an, typ = "arp", ap = ap, daten = { op = "pruef" } }
end

-- Wie ein fremder Computer in der Funkzelle senden, Antwort des Zugangspunkts
local function funkRoh(msg)
  postfach = {}
  peripheral.call("back", "transmit", 6500, 6500, msg)
end
local function antwortVon(ap, mac, s)
  for _ = 1, (s or 3) * 4 + 1 do
    for i, d in ipairs(postfach) do
      if d.ap == ap and d.mac == mac then
        table.remove(postfach, i)
        return d
      end
    end
    warte(0.25)
  end
end
local function zeige(r) return r and (tostring(r.typ) .. "/" .. tostring(r.grund)) or "keine Antwort" end

local function netz() return _G.__mobilnetz and _G.__mobilnetz.zustand or {} end
local function oberflaeche() return _G.__mobil or {} end
local function sitzung() return _G.__ad_session end
local function verbundenMit(name)
  return function()
    local z = netz()
    return z.phase == "verbunden" and z.apName == name and z.ip ~= nil
  end
end
local function hoerbar()
  local n = {}
  for _, z in ipairs(_G.__mobilnetz.liste()) do n[#n + 1] = z.name end
  return table.concat(n, ",")
end
local function amStart() return oberflaeche().seite == "start" end

-- Menuepunkt 2: Netzlaufwerk oeffnen, willkommen.txt lesen, zurueck
local function dateiLesen()
  local A = oberflaeche()
  A.inhalt, A.pfad = nil, nil
  zeichen("2")
  if not warteBis(function() return A.pfad == "net" end, 20) then return nil, "kein /net" end
  local nr
  for i, n in ipairs(A.liste) do if n == "public" then nr = i end end
  if not nr then return nil, "Freigabe public fehlt: " .. table.concat(A.liste or {}, ",") end
  for _ = 2, nr do taste(keys.down) end
  taste(keys.enter)
  if not warteBis(function() return A.pfad == "net/public" end, 20) then return nil, "public nicht geoeffnet" end
  nr = nil
  for i, n in ipairs(A.liste) do if n == "willkommen.txt" then nr = i end end
  if not nr then return nil, "willkommen.txt fehlt" end
  for _ = 2, nr do taste(keys.down) end
  taste(keys.enter)
  warteBis(function() return A.inhalt ~= nil end, 20)
  local inhalt = A.inhalt
  taste(keys.backspace); warte(0.3)       -- Anzeige schliessen
  taste(keys.backspace); warte(0.3)       -- /net/public -> /net
  taste(keys.backspace)                   -- /net -> Startseite
  warteBis(amStart, 10)
  return inhalt
end

-- Menuepunkt 3: KI fragen (Fehler mit "API-Key" oder Antwort "Echo: ...")
local function kiFragen()
  local A = oberflaeche()
  A.antwort, A.fehler = nil, nil
  zeichen("3")
  warte(0.5)
  tippe("Hallo")
  warteBis(function() return A.antwort ~= nil or A.fehler ~= nil end, 25)
  local fehler = A.fehler or A.antwort   -- Gateway mit API-Key liefert "Echo: ..."
  taste(keys.backspace)
  warteBis(amStart, 10)
  return fehler
end

-- Menuepunkt 1: anmelden; liefert angemeldet?, Meldung danach
local function anmelden(benutzer, passwort)
  local A = oberflaeche()
  A.meldung = nil
  zeichen("1"); warte(0.5)
  tippe(benutzer); warte(0.5)
  tippe(passwort)
  warteBis(function() return A.meldung ~= nil end, 40)
  local meldung = A.meldung
  taste(keys.enter)
  warteBis(amStart, 10)
  return sitzung() ~= nil, meldung
end

-- Menuepunkt 1/2/3 ohne gueltigen CA-Schluessel: Seite "TLS fehlt"
local function gesperrt(punkt)
  local A = oberflaeche()
  A.meldung = nil
  zeichen(punkt)
  warteBis(function() return A.meldung ~= nil end, 5)
  local meldung = A.meldung
  taste(keys.backspace)
  warteBis(amStart, 5)
  return tostring(meldung)
end

-- /etc/mobil.cfg aendern wie ein Spieler mit "edit" und mobil Bescheid geben
local function mobilCfg(feld, wert)
  local cfg = _G.__mobilnetz.ladeCfg()
  cfg[feld] = wert
  _G.__mobilnetz.speichereCfg(cfg)
  os.queueEvent("mobil_cfg")
end

local beendet = false

parallel.waitForAny(function()
  shell.run("/Apps/mobil.lua")
  beendet = true
  warte(3600)
end, function()
  T.lauf(function()
    T.check("mobil startet", warteBis(function() return _G.__mobilnetz ~= nil and _G.__mobil ~= nil end, 10))
    T.check("Startseite: TLS fehlt ohne /etc/tls_ca.pub",
      warteBis(function() return oberflaeche().tlsFehlt == "TLS fehlt: tls_ca.pub" end, 5),
      oberflaeche().tlsFehlt)

    -- ===== Auswahl des Zugangspunkts (ohne Netz) =====
    local w = _G.__mobilnetz.waehle
    local aps = { [1] = { name = "A", zuletzt = 99, abstand = 10 },
                  [2] = { name = "B", zuletzt = 99, abstand = 50 } }
    T.check("Wahl: naechster Zugangspunkt", w(aps, nil, 100) == 1)
    T.check("Wahl: deutlich naeher -> wechseln", w(aps, 2, 100) == 1)
    aps[1].abstand = 40
    T.check("Wahl: nur etwas naeher -> bleiben", w(aps, 2, 100) == 2)
    T.check("Wahl: bevorzugter Name gewinnt", w(aps, 1, 100, "B") == 2)
    aps[1].zuletzt = 90
    T.check("Wahl: Bake ausgeblieben -> anderer", w(aps, 1, 100) == 2)
    aps[2].zuletzt = 90
    T.check("Wahl: keiner hoerbar -> nil", w(aps, 1, 100) == nil)
    T.check("Wahl: Gleichstand -> kleinste ID, unbekannter Abstand hinten",
      w({ [5] = { zuletzt = 99 }, [4] = { zuletzt = 99, abstand = 0 }, [3] = { zuletzt = 99, abstand = 0 } }, nil, 100) == 3)

    -- ===== TLS-Filter (tlsfilter.lua) ohne Netz =====
    local tf = require("tlsfilter")
    local f = tf.neu()
    local function seg(q, qp, z, zp, daten, extra)
      local sg = { qport = qp, zport = zp, seq = 1, ack = 1, daten = daten }
      for k, v in pairs(extra or {}) do sg[k] = v end
      return { cceth = 1, von = 1, an = 2, typ = "ip",
               daten = { quelle = q, ziel = z, proto = "tcp", ttl = 64, daten = sg } }
    end
    local function udp(zp)
      return { cceth = 1, typ = "ip", daten = { quelle = 1, ziel = 2, proto = "udp", daten = { qport = 4000, zport = zp } } }
    end
    T.check("Filter: ARP und ping durch", f.pruefe(arp(1, 2)) == true
      and f.pruefe({ cceth = 1, typ = "ip", daten = { proto = "icmp", daten = { typ = "echo", id = 1 } } }) == true)
    T.check("Filter: unbekannter Frame-Typ verworfen", f.pruefe({ cceth = 1, typ = "pruef" }) == false)
    T.check("Filter: DNS und DHCP durch, anderes UDP verworfen",
      f.pruefe(udp(53)) and f.pruefe(udp(67)) and f.pruefe(udp(68)) and f.pruefe(udp(5000)) == false)
    T.check("Filter: TCP-Aufbau ohne Daten durch", f.pruefe(seg(1, 4000, 2, 389, nil, { syn = true, ack = false })))
    T.check("Filter: TLS-Handshake, Antwort und Datensaetze durch",
      f.pruefe(seg(1, 4000, 2, 389, '{pub="ab",rand="cd",v="cctls1",}\n'))
      and f.pruefe(seg(2, 389, 1, 4000, '{sig="00",v="cctls1",zert={namen={"x",},},}\n'))
      and f.pruefe(seg(1, 4000, 2, 389, "0a1b2c3d\n")))
    T.check("Filter: Klartext gesperrt, auch die Antwort darauf",
      f.pruefe(seg(1, 4001, 2, 389, '{"op":"auth_challenge"}\n')) == false
      and f.pruefe(seg(2, 389, 1, 4001, '{"ok":true}\n')) == false)
    T.check("Filter: neue Verbindung (SYN) wird neu eingestuft",
      f.pruefe(seg(1, 4001, 2, 389, nil, { syn = true, ack = false }))
      and f.pruefe(seg(1, 4001, 2, 389, '{pub="ab",v="cctls1",}\n')))
    T.check("Filter: mitten in einer Verbindung (nach Wechsel) nur Hex durch",
      f.pruefe(seg(1, 4002, 2, 445, "0a1b2c3d\n")) and f.pruefe(seg(1, 4003, 2, 445, "GET /\n")) == false)
    local max = tf.MAX
    tf.MAX = 3
    local g = tf.neu()
    for i = 1, 5 do g.pruefe(seg(1, 5000 + i, 2, 80, "x")) end
    tf.MAX = max
    T.check("Filter: merkt sich hoechstens MAX Verbindungen", g.anzahl == 3, g.anzahl)

    -- ===== Zugangspunkt: Schluessel ohne Anfuehrungszeichen (ohne Netz) =====
    -- schluessel = 1234 darf den Zugangspunkt nicht unbemerkt offen laufen
    -- lassen: er muss sofort mit Fehlermeldung aufhoeren. Laeuft er nach 1 s
    -- noch, war er offen. Ausgabe in ein unsichtbares Fenster, damit die
    -- Startseite von mobil heil bleibt.
    local function apStart(cfg)
      T.datei("/etc/zugangspunkt.cfg", cfg)
      local alt = term.current()
      local bw, bh = alt.getSize()
      local fenster = window.create(alt, 1, 1, bw, bh, false)
      local fertig = false
      term.redirect(fenster)
      parallel.waitForAny(function()
        shell.run("/Apps/zugangspunkt.lua")
        fertig = true
      end, function() sleep(1) end)
      term.redirect(alt)
      fs.delete("/etc/zugangspunkt.cfg")
      local zeilen = {}
      for y = 1, bh do zeilen[#zeilen + 1] = (fenster.getLine(y)):gsub("%s+$", "") end
      return fertig, table.concat(zeilen, " ")
    end
    local apFertig, apText = apStart({ name = "Probe", schluessel = 1234 })
    T.check("Zugangspunkt: Zahl als Schluessel -> startet nicht, sagt warum",
      apFertig and apText:find("Anfuehrungszeichen", 1, true) ~= nil, apText)

    -- ===== Zentrale: nur ein Zugangspunkt in Reichweite =====
    T.check("Luft antwortet", warteBis(function() return gehe(0) end, 30))
    T.check("Verbunden mit Zentrale", warteBis(verbundenMit("Zentrale"), 60), netz().meldung)
    local z = netz()
    T.check("Adresse per DHCP der Zentrale", tostring(z.ip):match("^10%.0%.0%.1[0-4]%d$") ~= nil, z.ip)
    T.check("Nur Zentrale hoerbar", hoerbar() == "Zentrale", hoerbar())

    local ip = require("ipstack")          -- gemeinsamer Stack von mobil
    T.check("Gemeinsamer IP-Stack", ip.istDienst and _G.__ipstack == ip)
    T.check("Domaene erreichbar (SRV _ldap)", warteBis(function()
      return ip.aufloesen("_ldap._tcp.ad.local", "SRV") ~= nil end, 60))
    warteBis(function() return ip.aufloesen("_smb._tcp.ad.local", "SRV") ~= nil end, 30)
    warteBis(function() return ip.aufloesen("_ai._tcp.ad.local", "SRV") ~= nil end, 30)

    -- ===== TLS-Pflicht: ohne CA-Datei keine Verbindung =====
    local A = oberflaeche()
    local proto = require("ent_proto")
    local text = gesperrt("1")
    T.check("Ohne CA: Anmelden sagt, was fehlt und wie man es bekommt",
      text:find("/etc/tls_ca.pub", 1, true) ~= nil and text:find("tls_ca zeigen", 1, true) ~= nil, text)
    T.check("Ohne CA: nicht angemeldet, zurueck auf der Startseite", sitzung() == nil and amStart())
    text = gesperrt("2")
    T.check("Ohne CA: Dateien gesperrt", text:find("tls_ca.pub", 1, true) ~= nil, text)
    text = gesperrt("3")
    T.check("Ohne CA: KI gesperrt", text:find("tls_ca.pub", 1, true) ~= nil, text)
    local s0, e0 = proto.verbinde(ip, "10.0.0.10", 389, 3)
    T.check("Ohne CA: ent_proto.verbinde lehnt ab, kein Klartext", s0 == nil
      and tostring(e0):find("tls_ca.pub", 1, true) ~= nil, e0)

    -- Klartext an ent_proto vorbei (wie ein altes Programm): Aufbau ja, Daten
    -- bleiben auf dem Pocket
    local k0 = netz().klartext or 0
    local roh = ip.tcpVerbinde("10.0.0.10", 389, 8)
    T.check("Klartext-Probe: TCP-Aufbau ohne Daten geht durch", roh ~= nil)
    if roh then roh:senden("KLARTEXT-PROBE\n") end
    warteBis(function() return (netz().klartext or 0) > k0 end, 5)
    T.check("Funk-Filter: Klartext bleibt auf dem Pocket", (netz().klartext or 0) > k0
      and gesehen("KLARTEXT-PROBE") == false, netz().klartext)
    T.check("Funk-Filter: Startseite meldet gesperrten Klartext",
      tostring(netz().meldung):find("Klartext", 1, true) ~= nil, netz().meldung)

    -- ===== Falsche CA: die Zertifikate der Server passen nicht =====
    local ca = require("testca")
    T.datei("/etc/tls_ca.pub", ca.fremd() .. "\n")
    T.check("Falsche CA: Datei gueltig, Startseite ohne TLS-Hinweis",
      warteBis(function() return A.tlsFehlt == nil end, 5), A.tlsFehlt)
    local ok1, m1 = anmelden("alice", "alicepw")
    T.check("Falsche CA: Anmeldung abgelehnt", not ok1
      and tostring(m1):find("nicht von der CA", 1, true) ~= nil, m1)

    -- ===== Richtige CA, aber ein Angreifer in der Luft faelscht die Unterschrift =====
    ca.vertrauen()
    luft({ faelschen = true })
    local ok2, m2 = anmelden("alice", "alicepw")
    luft({ faelschen = false })
    T.check("Gefaelschte Unterschrift: Anmeldung abgelehnt", not ok2
      and tostring(m2):find("TLS", 1, true) ~= nil, m2)
    T.check("Gefaelschte Unterschrift: Angreifer hat genau einmal gefaelscht", gefaelscht() == 1, gefaelscht())

    -- ===== Anmelden ueber die Oberflaeche (richtige CA: TLS) =====
    local ok3, m3 = anmelden("alice", "alicepw")
    T.check("Anmelden am Pocket", ok3 and sitzung().user.uid == "alice", m3)
    T.check("Zurueck auf der Startseite", amStart())
    local token = sitzung() and sitzung().token

    local inhalt, ferr = dateiLesen()
    T.check("Netzlaufwerk lesen (Zentrale)", inhalt == "Hallo aus dem Netzlaufwerk", inhalt or ferr)
    local kerr = kiFragen()
    T.check("KI-Gateway erreichbar (Zentrale)", kerr ~= nil and (kerr:find("API%-Key") ~= nil or kerr:find("Echo", 1, true) ~= nil), kerr)

    -- ===== Mithoeren in der Luft =====
    T.check("Funk: Passwort nie im Klartext", gesehen("alicepw") == false)
    -- SMB kodiert Dateiinhalte nur (Base64); hier liegt TLS darueber
    local b64 = require("ent_krypto").b64Encode("Hallo aus dem Netzlaufwerk")
    T.check("Funk mit TLS: Dateiinhalt nicht mitlesbar", gesehen(b64) == false
      and gesehen("Hallo aus dem Netzlaufwerk") == false)
    T.check("Funk mit TLS: Token nicht mitlesbar", token ~= nil and gesehen(token) == false)
    T.check("Funk: Gegenprobe Mitschnitt sieht TCP-Daten (TLS-Handshake)", gesehen("cctls1") == true)

    -- ===== Port-Sicherheit am Zugangspunkt (wie ein Fremder in der Funkzelle) =====
    local apA = netz().ap
    funkRoh({ ccfunk = 1, typ = "anmelden", ap = apA, mac = DC })
    local r = antwortVon(apA, DC)
    T.check("Port-Sicherheit: Anmeldung mit der MAC des DC abgelehnt",
      r ~= nil and r.typ == "abgelehnt" and r.grund == "kabel", zeige(r))
    local m = marke()
    amKabel(arp(98, DC))
    amKabel(arp(98, MAC))
    warte(1)
    T.check("Port-Sicherheit: Frames an den DC nicht in der Luft",
      zaehle({ wo = "luft", quelle = "ap_a", an = DC, seit = m }) == 0)
    T.check("Port-Sicherheit: Gegenprobe Frame an den Pocket in der Luft",
      zaehle({ wo = "luft", quelle = "ap_a", an = MAC, op = "pruef", seit = m }) >= 1)

    m = marke()
    funkRoh(arp(77, "*", apA))
    funkRoh(arp(MAC, "*", apA))
    warte(1)
    T.check("Port-Sicherheit: Frame ohne Anmeldung nicht am Kabel",
      zaehle({ wo = "kabel", von = 77, seit = m }) == 0)
    T.check("Port-Sicherheit: Gegenprobe Frame des Pocket am Kabel",
      zaehle({ wo = "kabel", von = MAC, op = "pruef", seit = m }) >= 1)
    amKabel(arp(98, 77))
    warte(1)
    T.check("Port-Sicherheit: MAC nur durch Anmeldung bekannt",
      zaehle({ wo = "luft", quelle = "ap_a", an = 77, seit = m }) == 0)

    funkRoh({ ccfunk = 1, typ = "anmelden", ap = apA, mac = 88 })
    r = antwortVon(apA, 88)
    T.check("Offener Zugangspunkt nimmt eine neue MAC an", r ~= nil and r.typ == "angenommen", zeige(r))
    m = marke()
    amKabel(arp(88, 98))
    r = antwortVon(apA, 88)
    T.check("Port-Sicherheit: MAC sendet am Kabel -> Anmeldung entfernt",
      r ~= nil and r.typ == "abgelehnt" and r.grund == "kabel", zeige(r))
    amKabel(arp(98, 88))
    warte(1)
    T.check("Port-Sicherheit: danach keine Frames an sie in der Luft",
      zaehle({ wo = "luft", quelle = "ap_a", an = 88, seit = m }) == 0)

    -- ===== TLS-Pflicht am Zugangspunkt (fremder Pocket mit altem Programm) =====
    funkRoh({ ccfunk = 1, typ = "anmelden", ap = apA, mac = 55 })
    r = antwortVon(apA, 55)
    T.check("Nur TLS: fremder Pocket (MAC 55) angemeldet", r ~= nil and r.typ == "angenommen", zeige(r))
    local function tcp(von, an, ziel, zport, daten, ap)
      return { cceth = 1, von = von, an = an, typ = "ip", ap = ap,
               daten = { quelle = ip.ipZahl("10.0.0.252"), ziel = ip.ipZahl(ziel), proto = "tcp", ttl = 64,
                         daten = { qport = 4100, zport = zport, seq = 1, ack = 1, daten = daten } } }
    end
    m = marke()
    funkRoh(tcp(55, 97, "10.0.0.250", 4711, "GET /geheim\n", apA))
    funkRoh(tcp(55, 97, "10.0.0.250", 4712, '{pub="00",rand="00",v="cctls1",}\n', apA))
    funkRoh({ cceth = 1, von = 55, an = 97, typ = "ip", ap = apA,
              daten = { quelle = ip.ipZahl("10.0.0.252"), ziel = ip.ipZahl("10.0.0.250"), proto = "udp", ttl = 64,
                        daten = { qport = 4100, zport = 4713, daten = "x" } } })
    funkRoh({ cceth = 1, von = 55, an = 97, typ = "pruef", ap = apA })
    warte(1)
    T.check("Nur TLS: Klartext vom Pocket nicht am Kabel",
      zaehle({ wo = "kabel", von = 55, port = 4711, seit = m }) == 0)
    T.check("Nur TLS: UDP ausser DNS/DHCP nicht am Kabel",
      zaehle({ wo = "kabel", von = 55, port = 4713, seit = m }) == 0)
    T.check("Nur TLS: unbekannter Frame-Typ nicht am Kabel",
      zaehle({ wo = "kabel", von = 55, typ = "pruef", seit = m }) == 0)
    T.check("Nur TLS: Gegenprobe TLS-Handshake am Kabel",
      zaehle({ wo = "kabel", von = 55, port = 4712, seit = m }) >= 1)
    m = marke()
    amKabel(tcp(98, MAC, "10.0.0.251", 4714, '{"token":"abc"}\n'))
    amKabel(tcp(98, MAC, "10.0.0.251", 4715, "0a1b2c3d\n"))
    warte(1)
    T.check("Nur TLS: Klartext an den Pocket nicht in der Luft",
      zaehle({ wo = "luft", quelle = "ap_a", an = MAC, port = 4714, seit = m }) == 0)
    T.check("Nur TLS: Gegenprobe TLS-Datensatz an den Pocket in der Luft",
      zaehle({ wo = "luft", quelle = "ap_a", an = MAC, port = 4715, seit = m }) >= 1)

    -- ===== Halle: Zugangspunkt mit Schluessel, Kabel der Zentrale =====
    gehe(-80)
    T.check("Halle: ohne Schluessel keine Anmeldung", warteBis(function()
      return netz().phase == "schluessel" end, 20), tostring(netz().phase) .. " " .. tostring(netz().meldung))
    local apC, halle
    for _, e in ipairs(_G.__mobilnetz.liste()) do if e.name == "Halle" then apC, halle = e.id, e end end
    T.check("Halle: als geschuetzt erkannt", halle ~= nil and halle.schutz == true, hoerbar())
    funkRoh({ ccfunk = 1, typ = "anmelden", ap = apC, mac = 66 })
    r = antwortVon(apC, 66)
    T.check("Halle: Anmeldung ohne Beweis abgelehnt",
      r ~= nil and r.typ == "abgelehnt" and r.grund == "schluessel", zeige(r))
    local n = netz().aps[apC] and netz().aps[apC].n
    local krypto = require("ent_krypto")
    local function beweis(s) return krypto.hmacSha256(s, "anmelden:" .. tostring(n) .. ":66:" .. tostring(apC)) end
    funkRoh({ ccfunk = 1, typ = "anmelden", ap = apC, mac = 66, n = n, beweis = beweis("falsch") })
    r = antwortVon(apC, 66)
    T.check("Halle: falscher Schluessel abgelehnt",
      r ~= nil and r.typ == "abgelehnt" and r.grund == "schluessel", zeige(r))
    funkRoh({ ccfunk = 1, typ = "anmelden", ap = apC, mac = 66, n = n, beweis = beweis("hallenschluessel") })
    r = antwortVon(apC, 66)
    T.check("Halle: Gegenprobe richtiger Schluessel angenommen", r ~= nil and r.typ == "angenommen", zeige(r))

    mobilCfg("schluessel", "falsch")
    T.check("Halle: Pocket mit falschem Schluessel abgelehnt", warteBis(function()
      return netz().phase == "abgelehnt" end, 15), netz().phase)
    T.check("Halle: Grund wird angezeigt", tostring(netz().meldung):find("Schluessel", 1, true) ~= nil,
      netz().meldung)
    mobilCfg("schluessel", { Halle = "hallenschluessel" })
    T.check("Halle: mit Schluessel verbunden", warteBis(verbundenMit("Halle"), 30), netz().meldung)
    z = netz()
    T.check("Halle: Adresse im Netz der Zentrale", tostring(z.ip):match("^10%.0%.0%.1[0-4]%d$") ~= nil, z.ip)
    T.check("Halle: Anmeldung bleibt erhalten", sitzung() ~= nil and sitzung().token == token)
    inhalt, ferr = dateiLesen()
    T.check("Halle: Netzlaufwerk lesen", inhalt == "Hallo aus dem Netzlaufwerk", inhalt or ferr)
    T.check("Funk: Schluessel nie im Klartext", gesehen("hallenschluessel") == false)

    -- Zurueck: die Zentrale hat den Pocket ueber Halle am Kabel gesehen, aber
    -- als Funk-Station (nicht als Geraet am Kabel) - Anmeldung klappt
    gehe(0)
    T.check("Zurueck bei der Zentrale (nicht als Kabel-MAC gesperrt)",
      warteBis(verbundenMit("Zentrale"), 30), netz().meldung)

    -- ===== Ueberlappung: beide hoerbar, kein unnoetiger Wechsel =====
    local w0 = netz().wechsel
    gehe(55)
    T.check("Ueberlappung: beide hoerbar", warteBis(function() return hoerbar():find("Aussenposten") ~= nil end, 8),
      hoerbar())
    warte(9)
    z = netz()
    T.check("Ueberlappung: bleibt bei Zentrale", z.phase == "verbunden" and z.apName == "Zentrale" and z.wechsel == w0,
      tostring(z.apName) .. "/" .. tostring(z.wechsel))

    -- ===== Roaming zum Aussenposten =====
    gehe(150)
    T.check("Roaming: verbunden mit Aussenposten", warteBis(verbundenMit("Aussenposten"), 30), netz().meldung)
    z = netz()
    T.check("Roaming: neue Adresse am Aussenposten", tostring(z.ip):match("^10%.1%.0%.1[0-4]%d$") ~= nil, z.ip)
    T.check("Roaming: ein Wechsel", z.wechsel == w0 + 1, z.wechsel)
    T.check("Roaming: Anmeldung bleibt erhalten", sitzung() ~= nil and sitzung().token == token)
    T.check("Roaming: Server ueber den Router erreichbar", ip.ping("10.0.0.10", 3) == "echo_antwort")
    inhalt, ferr = dateiLesen()
    T.check("Roaming: Netzlaufwerk lesen (Aussenposten)", inhalt == "Hallo aus dem Netzlaufwerk", inhalt or ferr)
    kerr = kiFragen()
    T.check("Roaming: KI-Gateway erreichbar (Aussenposten)", kerr ~= nil and (kerr:find("API%-Key") ~= nil or kerr:find("Echo", 1, true) ~= nil), kerr)

    -- ===== Ausser Reichweite =====
    gehe(400)
    T.check("Kein Empfang erkannt", warteBis(function() return netz().phase == "kein_netz" end, 15), netz().phase)
    T.check("Kein Empfang: Server nicht erreichbar", ip.ping("10.0.0.10", 2) == nil)

    -- ===== Endermodem: ueberall Empfang =====
    A.meldung = nil
    zeichen("5")
    T.check("Modem tauschen", warteBis(function() return A.meldung == "Modem getauscht" end, 5), A.meldung)
    taste(keys.enter)
    T.check("Endermodem: wieder verbunden", warteBis(function() return netz().phase == "verbunden" end, 30),
      netz().meldung)
    T.check("Endermodem: alle Zugangspunkte hoerbar", warteBis(function()
      return hoerbar() == "Zentrale,Aussenposten,Halle" end, 6), hoerbar())
    T.check("Endermodem: Server erreichbar", ip.ping("10.0.0.10", 3) == "echo_antwort")
    T.check("Endermodem: Anmeldung bleibt erhalten", sitzung() ~= nil and sitzung().token == token)

    -- ===== Zugangspunkt bevorzugen (Menuepunkt 4) =====
    local vorher = netz().apName
    local ziel = vorher == "Zentrale" and "Aussenposten" or "Zentrale"
    A.liste = nil
    zeichen("4")
    warteBis(function() return A.seite == "zugangspunkte" and A.liste ~= nil end, 5)
    local nr
    for i, e in ipairs(A.liste or {}) do if e:find(ziel, 1, true) then nr = i end end
    for _ = 2, nr or 1 do taste(keys.down) end
    taste(keys.enter)
    T.check("Bevorzugt: wechselt zu " .. ziel, warteBis(verbundenMit(ziel), 20), netz().apName)
    local cfg = _G.__mobilnetz.ladeCfg()
    T.check("Bevorzugt: in /etc/mobil.cfg gespeichert", cfg.bevorzugt == ziel, cfg.bevorzugt)
    warteBis(amStart, 5)
    zeichen("4")
    warteBis(function() return A.seite == "zugangspunkte" end, 5)
    zeichen("a")
    warteBis(amStart, 5)
    T.check("Automatisch: Vorgabe geloescht", _G.__mobilnetz.ladeCfg().bevorzugt == nil)

    -- ===== CA-Datei weg oder kaputt: sofort wieder gesperrt =====
    fs.delete("/etc/tls_ca.pub")
    T.check("CA-Datei geloescht: Startseite zeigt TLS fehlt",
      warteBis(function() return A.tlsFehlt == "TLS fehlt: tls_ca.pub" end, 5), A.tlsFehlt)
    text = gesperrt("3")
    T.check("CA-Datei geloescht: KI gesperrt mit Hinweis", text:find("tls_ca.pub", 1, true) ~= nil, text)
    T.datei("/etc/tls_ca.pub", "nur fuer den Test")
    T.check("Kaputte CA-Datei: Startseite meldet sie",
      warteBis(function() return A.tlsFehlt == "tls_ca.pub ungueltig" end, 5), A.tlsFehlt)
    local s1, e1 = proto.verbinde(ip, "10.0.0.10", 389, 3)
    T.check("Kaputte CA-Datei: keine Verbindung", s1 == nil and tostring(e1):find("CA", 1, true) ~= nil, e1)
    fs.delete("/etc/tls_ca.pub")

    -- ===== Beenden =====
    T.check("Passwort auch am Ende nie in der Luft", gesehen("alicepw") == false)
    zeichen("0")
    T.check("Beenden mit 0", warteBis(function() return beendet end, 5))
    T.check("Beenden gibt den IP-Stack frei", _G.__ipstack == nil)
  end)
  warte(3600)
end)
