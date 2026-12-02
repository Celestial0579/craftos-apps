-- Radio-Testclient 10.0.0.100 (Szenario "radio"): Pult fuer Durchsagen ueber
-- das Netz und Pruefer. Ablauf (t0 = erste Verbindung Sender -> Bruecke):
--   vorab      Einzelpruefungen ohne Netz (Gong, Auftraege, Kanal, Anzeige, CLI)
--   t0 + 16 s  Netz-Durchsage mit Schluessel; Wiederholung, falscher Schluessel,
--              falscher Kanal werden abgelehnt
--   t0 + 32 s  "radio durchsage" per Rundsendung, nachdem die Musik zu Ende ist
--   t0 + 40 s  Protokolle von Sender und Empfaengern lesen (Diskette 1), pruefen
local T = require("t")
local mock = require("mock_radio")
local kern = require("radio_kern")

periphemu.create("top", "modem")
periphemu.create("left", "drive")
peripheral.call("left", "insertDisk", 1)
T.netz("10.0.0.100")

local SCHLUESSEL = "test-schluessel-456"
T.datei("/etc/radio.cfg", { kanal = 1, schluessel = SCHLUESSEL, token = "pult-token-geheim" })

local function nah(a, b) return type(a) == "number" and math.abs(a - b) < 0.001 end

-- ================= Einzelpruefungen ohne Netz =================
local function einzeln()
  local g = kern.gongPcm()
  local gut = #g == 120000
  for i = 1, #g do
    local v = g[i]
    if v % 1 ~= 0 or v < -128 or v > 127 then gut = false; break end
  end
  T.check("Gong: 2,5 s, ganzzahlig -128..127", gut, #g)

  local cfg = { kanal = 1, schluessel = SCHLUESSEL }
  local gesehen = {}
  local m = kern.auftrag(cfg, "Probe")
  T.check("Durchsage-Auftrag mit Schluessel gueltig", m ~= nil and kern.pruefeAuftrag(cfg, m, gesehen) == true)
  local ok, f = kern.pruefeAuftrag(cfg, m, gesehen)
  T.check("Auftrag: Wiederholung erkannt", ok == false and f == "Wiederholung", f)
  local m2 = kern.auftrag(cfg, "Probe")
  m2.text = "Faelschung"
  ok, f = kern.pruefeAuftrag(cfg, m2, {})
  T.check("Auftrag: veraenderter Text abgelehnt", ok == false and f == "Signatur falsch", f)
  local m3 = kern.auftrag(cfg, "Probe")
  m3.zeit = m3.zeit - 60000
  ok, f = kern.pruefeAuftrag(cfg, m3, {})
  T.check("Auftrag: alter Zeitstempel abgelehnt", ok == false and f == "Zeitstempel ungueltig", f)
  ok, f = kern.pruefeAuftrag({ kanal = 1 }, kern.auftrag(cfg, "Probe"), {})
  T.check("Sender ohne Schluessel nimmt keine Netz-Durchsagen", ok == false, f)

  -- Pruefbefund q38-3: Felder des signierten Texts eindeutig (richtig signiert,
  -- trotzdem abgelehnt)
  local kr = require("ent_krypto")
  local function signiere(sk, a)
    a.mac = kr.hmacSha256(sk, kern.auftragsText(a))
    return a
  end
  local m4 = kern.auftrag(cfg, "Probe")
  m4.text = "Zeile eins\nZeile zwei"
  ok, f = kern.pruefeAuftrag(cfg, signiere(SCHLUESSEL, m4), {})
  T.check("Auftrag: Text mit Zeilenumbruch abgelehnt", ok == false and f == "Text ungueltig", f)
  local m5 = kern.auftrag(cfg, "Probe")
  m5.nonce, m5.text = m5.nonce .. "\nProbe", "x"
  ok, f = kern.pruefeAuftrag(cfg, signiere(SCHLUESSEL, m5), {})
  T.check("Auftrag: Einmalwert nur hexadezimal", ok == false and f == "Einmalwert ungueltig", f)
  local m6 = kern.auftrag(cfg, "Zeile\neins\tzwei")
  T.check("Auftrag: Steuerzeichen beim Erstellen ersetzt",
    m6 ~= nil and m6.text == "Zeile eins zwei" and kern.pruefeAuftrag(cfg, m6, {}) == true, m6 and m6.text)

  -- Pruefbefund q38-4: Schluessel mind. 16 Zeichen
  local kurz = { kanal = 1, schluessel = string.rep("k", 15) }
  local genau = { kanal = 1, schluessel = string.rep("k", 16) }
  local mk, fk = kern.auftrag(kurz, "Probe")
  ok, f = kern.pruefeAuftrag(kurz, signiere(kurz.schluessel, kern.auftrag(cfg, "Probe")), {})
  T.check("Schluessel mit 15 Zeichen: kein Auftrag, keine Annahme; 16 gehen",
    mk == nil and ok == false and kern.pruefeAuftrag(genau, kern.auftrag(genau, "Probe"), {}) == true,
    tostring(fk) .. " / " .. tostring(f))

  -- Pruefbefund q38-2: eingespeiste Bloecke belegen nur begrenzt Speicher
  local function anzahl(t)
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    return n
  end
  local e2 = kern.empfaenger({}, { kanal = 1, lautstaerke = 1 }, { lokal = true })
  e2.lautsprecher = { probe = { obj = { playAudio = function() return true end } } }
  local d = string.rep("U", kern.BLOCK_BYTES)
  local tb = kern.jetzt()
  local function blk(lauf, seq, zeit)
    e2:paket({ radio = 1, k = 1, typ = "block", lauf = lauf, seq = seq, zeit = zeit, daten = d })
  end
  blk(1, 0, tb + 1500)
  for i = 1, 3000 do blk(1, 1000000 + i, tb) end
  T.check("Empfaenger weist 3000 Bloecke weit voraus ab",
    anzahl(e2.bloecke) == 1 and e2.statistik.abgewiesen == 3000 and e2.hoechste == 0,
    anzahl(e2.bloecke) .. " gespeichert, " .. e2.statistik.abgewiesen .. " abgewiesen")
  local altVoraus = kern.ANNAHME_VORAUS_MS
  kern.ANNAHME_VORAUS_MS = 10 ^ 9
  for i = 1, 100 do blk(1, i, tb) end
  kern.ANNAHME_VORAUS_MS = altVoraus
  T.check("Empfaenger haelt hoechstens 64 Bloecke vor",
    anzahl(e2.bloecke) == kern.MAX_GESPEICHERT and e2.statistik.abgewiesen == 3037,
    anzahl(e2.bloecke) .. " gespeichert, " .. e2.statistik.abgewiesen .. " abgewiesen")
  local vorher = e2.statistik.abgewiesen
  blk(2, 0, kern.jetzt() + 60000)
  T.check("Empfaenger: neuer Lauf weit voraus uebernimmt nicht",
    e2.lauf == 1 and e2.statistik.abgewiesen == vorher + 1, tostring(e2.lauf))

  -- Pruefbefund q38-2: auch beendete Laeufe nur begrenzt merken, aelteste zuerst vergessen
  local e3 = kern.empfaenger({}, { kanal = 1, lautstaerke = 1 }, { lokal = true })
  e3.lautsprecher = {}
  local t3 = kern.jetzt()
  local function blk3(lauf)
    e3:paket({ radio = 1, k = 1, typ = "block", lauf = lauf, seq = 0, zeit = t3 + 1000, daten = d })
  end
  for i = 1, 200 do blk3(1000 + i) end  -- 199 beendete Laeufe: 64 bleiben, 135 vergessen
  local gemerkt, vergessen = anzahl(e3.alteLaeufe), e3.statistik.abgewiesen
  local vorBloecke = e3.statistik.bloecke
  blk3(1199)                            -- gemerkter alter Lauf: weiter ignoriert
  T.check("Empfaenger merkt sich hoechstens 64 beendete Laeufe, aelteste zuerst vergessen",
    kern.MAX_ALTE_LAEUFE == 64 and gemerkt == 64 and vergessen == 135 and e3.lauf == 1200
      and e3.alteLaeufe[1135] == nil and e3.alteLaeufe[1136] ~= nil and e3.alteLaeufe[1199] ~= nil
      and e3.statistik.bloecke == vorBloecke,
    gemerkt .. " gemerkt, " .. vergessen .. " vergessen, Lauf " .. tostring(e3.lauf))

  local e = kern.empfaenger({}, { kanal = 2, lautstaerke = 1 }, { lokal = true })
  e:paket({ radio = 1, k = 1, typ = "info", name = "Fremd" })
  e:paket({ radio = 99, k = 2, typ = "info", name = "Zukunft" })
  T.check("Empfaenger ignoriert fremden Kanal und fremde Version", e.info == nil)
  e:paket({ radio = 1, k = 2, typ = "info", name = "Eigen" })
  T.check("Empfaenger nimmt eigenen Kanal an", e.info ~= nil and e.info.name == "Eigen")

  -- Monitor-Anzeige (Fenster statt Monitor)
  local win = window.create(term.current(), 1, 1, 29, 12, false)
  local mon = setmetatable({ setTextScale = function() end }, { __index = win })
  local function text()
    local t = {}
    for y = 1, 12 do t[#t + 1] = win.getLine(y) end
    return table.concat(t, "\n")
  end
  local jetzt = kern.jetzt()
  kern.zeichneMonitor(mon, { name = "Testfunk", titel = "Lied" },
    { text = "Bitte alle zum Ausgang", ab = jetzt - 1000, bis = jetzt + 5000 }, "spielt")
  local t1 = text()
  T.check("Monitor: Durchsage gross mit Text", t1:find("DURCHSAGE", 1, true) and t1:find("Ausgang", 1, true))
  kern.zeichneMonitor(mon, { name = "Testfunk", titel = "Lied", kuenstler = "Band" }, nil, "spielt")
  local t2 = text()
  T.check("Monitor: Sender, Titel, Kuenstler, Zustand",
    t2:find("Testfunk", 1, true) and t2:find("Lied", 1, true) and t2:find("Band", 1, true) and t2:find("spielt", 1, true))

  local z = mock.ausgabe(function() shell.run("/Apps/radio.lua", "status") end)
  local alles = table.concat(z, "\n")
  T.check("radio status verdeckt Schluessel",
    not alles:find(SCHLUESSEL, 1, true) and not alles:find("geheim", 1, true) and alles:find("gesetzt", 1, true) ~= nil,
    table.concat(z, " / "))
  local z2 = mock.ausgabe(function() shell.run("/Apps/radio.lua", "durchsage") end)
  T.check("radio durchsage ohne Text zeigt den Aufruf", mock.enthaelt(z2, "Aufruf: radio durchsage"))

  -- Pruefbefund q38-4: Assistent lehnt zu kurze Schluessel ab, "neu" erzeugt
  -- einen und zeigt ihn genau einmal (danach ist der Bildschirm leer)
  local h = fs.open(kern.KONFIG, "r")
  local cfgText = h.readAll()
  h.close()
  local gedruckt = {}
  local altPrint = _G.print
  _G.print = function(...)
    local t = {}
    for i = 1, select("#", ...) do t[#t + 1] = tostring((select(i, ...))) end
    gedruckt[#gedruckt + 1] = table.concat(t, " ")
    return altPrint(...)
  end
  sleep(0)   -- wartende Ereignisse abholen, bevor die Eingaben eingereiht werden
  for _, eingabe in ipairs({ "empfaenger", "", "", "zu-kurz", "neu", "", "n" }) do
    for c in eingabe:gmatch(".") do os.queueEvent("char", c) end
    os.queueEvent("key", keys.enter, false)
  end
  local schirm = {}
  parallel.waitForAny(function()
    schirm = mock.ausgabe(function() shell.run("/Apps/radio.lua", "einrichten") end)
  end, function() sleep(20) end)
  _G.print = altPrint
  local neu = kern.ladeKonfig().schluessel
  h = fs.open(kern.KONFIG, "w")
  h.write(cfgText)
  h.close()
  local gezeigt, zuKurz = 0, false
  for _, z in ipairs(gedruckt) do
    if type(neu) == "string" and z:find(neu, 1, true) then gezeigt = gezeigt + 1 end
    if z:find("Zu kurz", 1, true) then zuKurz = true end
  end
  T.check("Assistent: zu kurzer Schluessel abgelehnt, neu = 32 Hex-Zeichen, einmal gezeigt",
    zuKurz and type(neu) == "string" and #neu == 32 and neu:find("^%x+$") ~= nil and gezeigt == 1
      and not table.concat(schirm, "\n"):find(neu, 1, true) and mock.enthaelt(schirm, "Gespeichert"),
    (zuKurz and "zu kurz erkannt" or "zu kurz fehlt") .. ", " .. (type(neu) == "string" and #neu or "-")
      .. " Zeichen, " .. gezeigt .. "x gezeigt")
end

-- ================= Durchsagen ueber das Netz =================
local function anfrage(sock, ziel, m)
  sock:senden(ziel, kern.STEUERPORT, m)
  local ende = kern.jetzt() + 5000
  while kern.jetzt() < ende do
    local a = sock:empfangen((ende - kern.jetzt()) / 1000)
    if type(a) == "table" and a.typ == "quittung" and a.nonce == m.nonce then return a end
  end
end

local function quittung(a)
  if not a then return "keine Quittung" end
  return a.ok and "ok" or tostring(a.fehler)
end

local function netz(t0)
  mock.warteBisZeit(t0 + 15000)
  local ip = require("ipstack")
  ip.starte(function()
    local sock = ip.udp()
    -- Kaputte Pakete mitten im Strom: Empfaenger und Sender muessen weiterlaufen
    local B = "255.255.255.255"
    local daten = string.rep("U", kern.BLOCK_BYTES)
    sock:senden(B, kern.PORT, "kein Paket")
    sock:senden(B, kern.PORT, { radio = 1, k = 1, typ = "info", name = {}, titel = 5, lst = "laut" })
    sock:senden(B, kern.PORT, { radio = 1, k = 1, typ = "block", lauf = 0 / 0, seq = 1, zeit = 1, daten = daten })
    sock:senden(B, kern.PORT, { radio = 1, k = 1, typ = "block", lauf = 7, seq = 1.5, zeit = 1, daten = daten })
    sock:senden(B, kern.PORT, { radio = 1, k = 1, typ = "block", lauf = 7, seq = 1, zeit = 1 / 0, daten = daten })
    sock:senden(B, kern.PORT, { radio = 1, k = 1, typ = "durchsage", text = "x", zeit = 0 / 0 })
    sock:senden(B, kern.PORT, { radio = 1, k = 1, typ = "ende", lauf = {}, seq = "x" })
    sock:senden("10.0.0.10", kern.STEUERPORT, { radio = 1, typ = "auftrag", k = 1, text = {}, zeit = 0 / 0 })
    sleep(0.5)
    -- gueltige Info kurz danach: die Anzeige soll wieder stimmen
    mock.warteBisZeit(t0 + 16000)
    local cfg = { kanal = 1, schluessel = SCHLUESSEL }
    local m = kern.auftrag(cfg, "Achtung Test zwei")
    local a = anfrage(sock, "10.0.0.10", m)
    T.check("Netz-Durchsage mit Schluessel angenommen", a ~= nil and a.ok == true, quittung(a))
    local w = anfrage(sock, "10.0.0.10", m)
    T.check("Wiederholter Auftrag abgelehnt", w ~= nil and w.ok == false and w.fehler == "Wiederholung", quittung(w))
    local f = anfrage(sock, "10.0.0.10", kern.auftrag({ kanal = 1, schluessel = "falscher-schluessel" }, "Gefaelscht"))
    T.check("Falscher Schluessel abgelehnt", f ~= nil and f.ok == false and f.fehler == "Signatur falsch", quittung(f))
    local k = anfrage(sock, "10.0.0.10", kern.auftrag({ kanal = 2, schluessel = SCHLUESSEL }, "Anderer Kanal"))
    T.check("Auftrag fuer anderen Kanal abgelehnt", k ~= nil and k.ok == false and k.fehler == "falscher Kanal",
      quittung(k))
    sock:schliessen()
  end)
  mock.warteBisZeit(t0 + 32000)
  local z = mock.ausgabe(function() shell.run("/Apps/radio.lua", "durchsage", "Achtung", "Test", "drei") end)
  T.check("radio durchsage per Rundsendung angenommen", mock.enthaelt(z, "Durchsage angenommen"),
    table.concat(z, " / "))
end

-- ================= Auswertung =================
local function pruefeSender(s)
  T.check("Sender ohne Fehler", #s.fehler == 0, table.concat(s.fehler, " | "))
  T.check("Falscher Bruecken-Schluessel: Ablehnung gemeldet", type(s.falsch) == "string" and s.falsch:find("401", 1, true) ~= nil,
    s.falsch)
  local mm = s.meldungen or {}
  T.check("Fehlermeldung der Bruecke bis status spielt=true, andere Meldung bleibt",
    mm[1] == "Bruecke: snapserver nicht erreichbar" and mm[2] == mm[1] and mm[3] == "nil"
      and mm[4] == "Bruecke liefert ogg" and mm[5] == "Bruecke liefert ogg",
    table.concat(mm, " | "))
  -- Pruefbefunde q38-1 und q38-6 (Proben am Sender, sender.lua)
  local q = s.q38 or {}
  T.check("Bruecke: Kuenstler-Liste mit anderen Eintraegen bricht nichts ab, nur Texte",
    q.listeOk == true and q.kuenstler == "B" and q.listeLeerOk == true and q.kuenstlerLeer == "nil",
    tostring(q.kuenstler) .. " / " .. tostring(q.kuenstlerLeer))
  T.check("Bruecke: kaputte Nachricht verworfen, Audio danach angenommen",
    q.lesenOk == true and q.ungueltig == 1 and q.empfangen == 3000,
    tostring(q.ungueltig) .. " ungueltig, " .. tostring(q.empfangen) .. " Byte")
  local nf = q.nachFehler or {}
  T.check("Bruecke: Fehler beim Lesen trennt (Anzeige getrennt) und verbindet neu",
    q.quelleEnde == nil and nf.verbunden == false
      and nf.meldung == "Bruecke: Verbindung nach Fehler getrennt (kaputt)"
      and (q.geschlossen or 0) >= 1 and (q.verbindungen or 0) >= 2,
    tostring(nf.meldung) .. ", " .. tostring(q.verbindungen) .. " Verbindungen, Quelle endete: "
      .. tostring(q.quelleEnde))
  local w = q.wache or {}
  T.check("Bruecke: Wache startet abgestuerzte Quelle neu, Anzeige getrennt",
    q.wacheOk == true and q.wacheStarts == 2 and w.verbunden == false
      and w.meldung == "Bruecke: Quelle neu gestartet (absturz)" and w.neustarts == 1,
    tostring(w.meldung))
  T.check("Bruecke: Texte gekuerzt, nur Texte uebernommen",
    q.texteOk == true and q.fehlerLaenge == #"Bruecke: " + 120 and q.format == "Bruecke liefert unbekanntes Format"
      and q.name == "nil" and q.nameLaenge == 40,
    tostring(q.fehlerLaenge) .. " / " .. tostring(q.format) .. " / " .. tostring(q.nameLaenge))
  T.check("radio durchsage --datei am Sender eingereiht",
    type(s.ortsDurchsage) == "string" and s.ortsDurchsage:find("Durchsage eingereiht", 1, true) ~= nil, s.ortsDurchsage)
  local br, st = s.bruecke, s.statistik
  if not br or not st then
    T.check("Sender-Bericht vollstaendig", false)
    return false
  end
  local richtig, falsch = 0, 0
  for _, k in ipairs(br.kopf) do
    if k == "Bearer test-token-123" then richtig = richtig + 1 elseif k == "Bearer falsch" then falsch = falsch + 1 end
  end
  T.check("Bruecken-Schluessel als Bearer-Kopf", richtig == 2 and falsch == 1 and br.abgelehnt == 1,
    richtig .. " richtig, " .. falsch .. " falsch")
  T.check("Nach Trennung neu verbunden", br.verbindungen == 2, br.verbindungen)
  local hallo, stand = 0, 0
  for _, m in ipairs(br.empfangen) do
    if m.typ == "hallo" and m.rolle == "sender" and m.name == "Testfunk" and m.protokoll == 1 then hallo = hallo + 1 end
    if m.typ == "stand" and type(m.puffer) == "number" then stand = stand + 1 end
  end
  T.check("Sender meldet sich je Verbindung (hallo)", hallo == 2, hallo)
  T.check("Sender meldet den Pufferstand", stand >= 5, stand)
  T.check("Ganze Quelle von der Bruecke uebernommen", br.gesendet == br.bloecke and st.empfangen == br.bloecke * 3000,
    br.gesendet .. "/" .. br.bloecke .. " Bloecke")
  T.check("Kein Abriss beim Neuverbinden (2 Laeufe, 2 Unterlaeufe)", st.laeufe == 2 and st.unterlaeufe == 2,
    "Laeufe " .. st.laeufe .. ", Unterlaeufe " .. st.unterlaeufe)
  T.check("Drei Durchsagen gesendet", st.durchsagen == 3, st.durchsagen)
  T.check("Musik unter Durchsagen verworfen (13 Bloecke)", st.verworfen == 13, st.verworfen)
  return true
end

local function pruefeWiedergabe(s, empf)
  local br, st = s.bruecke, s.statistik
  -- Bloecke aus Sicht von Empfaenger 1; Empfaenger 2 muss dasselbe haben
  local meta, laeufe, reihe = {}, {}, {}
  for _, z in ipairs(empf[1].bloecke) do
    local t = mock.teile(z)
    local key = t[1] .. ":" .. t[2]
    meta[key] = { lauf = t[1], seq = t[2], zeit = t[3], lst = t[4], hash = t[5] }
    if not laeufe[t[1]] then
      laeufe[t[1]] = { von = t[2], bis = t[2] }
      reihe[#reihe + 1] = t[1]
    end
    local l = laeufe[t[1]]
    if t[2] < l.von then l.von = t[2] end
    if t[2] > l.bis then l.bis = t[2] end
  end
  local gleich = #empf[2].bloecke == #empf[1].bloecke
  for _, z in ipairs(empf[2].bloecke) do
    local t = mock.teile(z)
    local m = meta[t[1] .. ":" .. t[2]]
    if not m or m.hash ~= t[5] or m.zeit ~= t[3] then gleich = false end
  end
  T.check("Alle gesendeten Bloecke angekommen", #empf[1].bloecke == st.gesendet,
    #empf[1].bloecke .. "/" .. st.gesendet)
  T.check("Beide Empfaenger erhalten dieselben Daten", gleich)
  T.check("Zwei Laeufe: Musik mit Durchsagen, dann Durchsage allein", #reihe == 2, #reihe)

  local endeVon = {}
  for _, en in ipairs(empf[1].enden) do endeVon[en.lauf] = en.seq end

  -- Wiedergabe aller Lautsprecher
  local ls, anzahl = {}, 0
  for _, e in ipairs(empf) do
    for name, liste in pairs(e.lautsprecher or {}) do
      local l = {}
      for _, z in ipairs(liste) do
        local t = mock.teile(z)
        l[#l + 1] = { lauf = t[1], seq = t[2], start = t[3], vol = t[4], pruef = t[5], spitze = t[6] }
      end
      ls[name] = l
      anzahl = anzahl + 1
    end
  end
  T.check("Drei Lautsprecher an zwei Empfaengern", anzahl == 3, anzahl)

  local vollstaendig, abstand, info = true, 0, ""
  for name, l in pairs(ls) do
    for _, lauf in ipairs(reihe) do
      local bis = endeVon[lauf] and (endeVon[lauf] - 1) or laeufe[lauf].bis
      local liste = {}
      for _, x in ipairs(l) do if x.lauf == lauf then liste[#liste + 1] = x end end
      table.sort(liste, function(a, b) return a.seq < b.seq end)
      if #liste ~= bis - laeufe[lauf].von + 1 or not liste[1] or liste[1].seq ~= laeufe[lauf].von
        or bis ~= laeufe[lauf].bis then
        vollstaendig = false
        info = info .. name .. ": " .. #liste .. " statt " .. (bis - laeufe[lauf].von + 1) .. "; "
      end
      for i = 2, #liste do
        if liste[i].seq ~= liste[i - 1].seq + 1 then vollstaendig = false end
        abstand = math.max(abstand, math.abs(liste[i].start - liste[i - 1].start - 500))
      end
    end
  end
  T.check("Jeder Lautsprecher spielt jeden Block bis zum Laufende", vollstaendig, info)
  T.check("Lueckenlos: Bloecke folgen genau im 500-ms-Abstand", abstand <= 1, "max. Abweichung " .. abstand .. " ms")

  local proBlock = {}
  for _, l in pairs(ls) do
    for _, x in ipairs(l) do
      local k = x.lauf .. ":" .. x.seq
      proBlock[k] = proBlock[k] or {}
      table.insert(proBlock[k], x)
    end
  end
  local spreizung, plan, aufAllen, gleicherTon, volOk = 0, 0, 0, true, true
  for k, liste in pairs(proBlock) do
    local mn, mx = math.huge, -math.huge
    local m = meta[k]
    for _, x in ipairs(liste) do
      mn, mx = math.min(mn, x.start), math.max(mx, x.start)
      if x.pruef ~= liste[1].pruef then gleicherTon = false end
      if m then
        plan = math.max(plan, math.abs(x.start - m.zeit))
        if not nah(x.vol, m.lst) then volOk = false end
      else
        volOk = false
      end
    end
    if #liste == anzahl then aufAllen = aufAllen + 1 end
    spreizung = math.max(spreizung, mx - mn)
  end
  T.check("Gleichlauf: alle Lautsprecher starten jeden Block gleichzeitig (<= 100 ms)",
    spreizung <= 100 and aufAllen >= 50, "max. " .. spreizung .. " ms, " .. aufAllen .. " Bloecke auf allen")
  T.check("Zeitplan des Senders eingehalten (<= 150 ms)", plan <= 150, "max. " .. plan .. " ms")
  T.check("Gleicher Ton auf allen Lautsprechern (Pruefsumme je Block)", gleicherTon)
  T.check("Lautstaerke wie vom Sender vorgegeben", volOk)

  -- Durchsagen
  local ds = empf[1].durchsagen
  local texte = {}
  for _, d in ipairs(ds) do texte[#texte + 1] = tostring(d.text) .. " (" .. tostring(d.dauer) .. " ms)" end
  T.check("Drei Durchsagen mit Text an beide Empfaenger", #ds == 3 and #empf[2].durchsagen == 3
    and ds[1].text == "Achtung Test eins" and ds[2].text == "Achtung Test zwei" and ds[3].text == "Achtung Test drei",
    table.concat(texte, ", "))
  if #ds ~= 3 then return end
  local function inDurchsage(zeit)
    for i, d in ipairs(ds) do
      if zeit >= d.zeit and zeit < d.zeit + d.dauer then return i end
    end
  end
  local zaehler, proDs, lstOk = { 0, 0, 0 }, { {}, {}, {} }, true
  local musik = {}
  for _, m in pairs(meta) do
    local i = inDurchsage(m.zeit)
    if i then
      zaehler[i] = zaehler[i] + 1
      proDs[i][#proDs[i] + 1] = m
      if not nah(m.lst, 1.5) then lstOk = false end
    else
      musik[#musik + 1] = m
      if not nah(m.lst, 0.8) then lstOk = false end
    end
  end
  T.check("Durchsage-Laengen: Gong + Ansage 8, Gong 5, Gong 5 Bloecke",
    zaehler[1] == 8 and zaehler[2] == 5 and zaehler[3] == 5 and ds[1].dauer == 4000 and ds[2].dauer == 2500,
    table.concat(zaehler, "/"))
  T.check("Lautstaerke im Strom: Musik 0.8 (Bruecke 80 %), Durchsage 1.5", lstOk)
  local gongOk, ansageOk = true, true
  for i = 1, 3 do
    table.sort(proDs[i], function(a, b) return a.zeit < b.zeit end)
    for j, h in ipairs(s.gong) do
      if not proDs[i][j] or proDs[i][j].hash ~= h then gongOk = false end
    end
  end
  for j, h in ipairs(s.ansage) do
    local m = proDs[1][#s.gong + j]
    if not m or m.hash ~= h then ansageOk = false end
  end
  T.check("Gong und Ansage-Datei unveraendert im Strom", gongOk and ansageOk)
  local leise = 0
  for k, liste in pairs(proBlock) do
    if meta[k] and inDurchsage(meta[k].zeit) then
      for _, x in ipairs(liste) do if x.spitze < 8 then leise = leise + 1 end end
    end
  end
  T.check("Gong und Ansage hoerbar", leise == 0, leise .. " Bloecke zu leise")
  local weiter = true
  for i = 1, 2 do
    local naechste = false
    for _, m in ipairs(musik) do
      if m.zeit == ds[i].zeit + ds[i].dauer then naechste = true end
    end
    if not naechste then weiter = false end
  end
  T.check("Musik laeuft nach den Durchsagen nahtlos weiter", weiter)
  table.sort(musik, function(a, b) return a.zeit < b.zeit end)
  local pos, inReihe = 0, true
  for _, m in ipairs(musik) do
    local gefunden = false
    for j = pos + 1, #br.hashes do
      if br.hashes[j] == m.hash then pos = j; gefunden = true; break end
    end
    if not gefunden then inReihe = false; break end
  end
  T.check("Musik in der Reihenfolge der Bruecke, nichts doppelt",
    inReihe and #musik == br.gesendet - st.verworfen, #musik .. " Musikbloecke")
end

local function pruefeEmpfaenger(i, e)
  T.check("Empfaenger " .. i .. " ohne Fehler", #e.fehler == 0, table.concat(e.fehler, " | "))
  local inf = e.info or {}
  T.check("Empfaenger " .. i .. ": Sender, Titel, Kuenstler, Album",
    inf.name == "Testfunk" and inf.titel == "Testlied" and inf.kuenstler == "Interpret A, Interpret B"
      and inf.album == "Testalbum",
    tostring(inf.name) .. " / " .. tostring(inf.titel) .. " / " .. tostring(inf.kuenstler))
  local st = e.statistik or {}
  T.check("Empfaenger " .. i .. ": keine Stille-Fuellung, kein Neuansetzen", st.stille == 0 and st.neuSync == 0,
    "Stille " .. tostring(st.stille) .. ", neu " .. tostring(st.neuSync))
  T.check("Empfaenger " .. i .. ": kaputte Pakete ohne Fehler verworfen", st.fehler == 0,
    tostring(st.fehler) .. " " .. tostring(e.letzterFehler or ""))
  T.check("Empfaenger " .. i .. ": am Ende still", e.zustand == "aus", e.zustand)
end

T.lauf(function()
  einzeln()
  mock.warteAufDatei("/disk/plan.txt", 180)
  local plan = mock.lies("/disk/plan.txt")
  T.check("Sender streamt (Plan auf Diskette)", plan ~= nil and plan.start ~= nil)
  if not plan or not plan.start then return end
  netz(plan.start)
  mock.warteBisZeit(plan.start + 40000)
  mock.schreibe("/disk/stopp", "ja")
  mock.warteAufDatei({ "/disk/sender.txt", "/disk/empf1.txt", "/disk/empf2.txt" }, 60)
  local s = mock.lies("/disk/sender.txt")
  local empf = { mock.lies("/disk/empf1.txt"), mock.lies("/disk/empf2.txt") }
  T.check("Berichte von Sender und Empfaengern", s ~= nil and empf[1] ~= nil and empf[2] ~= nil)
  if not (s and empf[1] and empf[2]) then return end
  local senderOk = pruefeSender(s)
  pruefeEmpfaenger(1, empf[1])
  pruefeEmpfaenger(2, empf[2])
  if senderOk then pruefeWiedergabe(s, empf) end
end)
