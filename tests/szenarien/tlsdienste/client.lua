-- Test-Client 10.0.0.100 fuer TLS bei Web und Mail, mit Mitleser im Netz.
--   web.mc   10.0.0.20  Webserver mit TLS, zugleich CA
--   post.mc  10.0.0.25  Mailserver mit TLS (SMTPS 465, POP3S 995)
--   bahn.mc  10.0.0.26  Mail- und Webserver ohne Zertifikat (nur Klartext)
-- Prueft Handshake-Dauer, CTTPS mit gehaltenen Verbindungen, Merkliste der
-- TLS-Server (kein Herabstufen), Rueckfall auf Klartext, SMTPS/POP3S,
-- Zustellung zwischen den Mailservern, mail.lua und browser.lua sowie die
-- Sperrliste (Verteilung per Handshake, Sperre greift, Faelschungen).
local T = require("t")
local H = require("netzhilfe")
periphemu.create("top", "modem")
periphemu.create("left", "drive")
peripheral.call("left", "insertDisk", 1)
T.netz("10.0.0.100")

local ip = require("ipstack")
ip.dienst()            -- gemeinsamer Stack: mail.lua und browser.lua laufen mit
local sp = H.spion("right")
local tls = require("tls")
local cttp = require("cttp")
local ed = require("ccryptolib.ed25519")

local HASH_ANNA, HASH_BERT = "testhash-anna", "testhash-bert"
local function marke(n) return "GEHEIM" .. n .. "x" .. math.random(100000, 999999) end

-- ================= Hilfen fuer Mail =================
-- Verbindung mit Gruss; mitTls: verschluesselt, Zertifikat muss zu host passen
local function oeffne(host, port, mitTls)
  local s, err
  if mitTls then s, err = tls.verbinde(ip, host, port, 15)
  else s, err = ip.tcpVerbinde(host, port, 8) end
  if not s then return nil, err end
  if not s:zeile(10) then s:schliessen(); return nil, "kein Gruss" end
  return s
end

local function befehl(s, text)
  s:senden(text .. "\n")
  return s:zeile(15) or ""
end

local function mehrzeilig(s)
  local zeilen = {}
  while true do
    local z = s:zeile(10)
    if not z or z == "." then break end
    if z:sub(1, 2) == ".." then z = z:sub(2) end
    zeilen[#zeilen + 1] = z
  end
  return zeilen
end

local function registriere(s, name, hash)
  if not s then return "keine Verbindung" end
  local a = befehl(s, "REG " .. name .. " " .. hash)
  befehl(s, "QUIT"); s:schliessen()
  return a
end

-- Mail einliefern (mit AUTH); liefert die letzte Antwort des Servers
local function einliefern(host, port, mitTls, name, hash, von, an, text)
  local s, err = oeffne(host, port, mitTls)
  if not s then return tostring(err) end
  befehl(s, "HELO test")
  local a = befehl(s, "AUTH " .. name .. " " .. hash)
  if a:sub(1, 1) == "2" then a = befehl(s, "MAIL FROM:<" .. von .. ">") end
  if a:sub(1, 1) == "2" then a = befehl(s, "RCPT TO:<" .. an .. ">") end
  if a:sub(1, 1) == "2" then a = befehl(s, "DATA") end
  if a:sub(1, 1) == "3" then
    s:senden("Betreff: Test\n\n" .. text .. "\n")
    a = befehl(s, ".")
  end
  befehl(s, "QUIT"); s:schliessen()
  return a
end

-- Alle Mails eines Postfachs als ein Text
local function postfach(host, port, mitTls, name, hash)
  local s = oeffne(host, port, mitTls)
  if not s then return "" end
  local teile = {}
  befehl(s, "USER " .. name)
  if befehl(s, "PASS " .. hash):sub(1, 3) == "+OK" and befehl(s, "LIST"):sub(1, 3) == "+OK" then
    local ids = {}
    for _, z in ipairs(mehrzeilig(s)) do ids[#ids + 1] = z:match("^(%d+)") end
    for _, id in ipairs(ids) do
      if befehl(s, "RETR " .. id):sub(1, 3) == "+OK" then teile[#teile + 1] = table.concat(mehrzeilig(s), "\n") end
    end
  end
  befehl(s, "QUIT"); s:schliessen()
  return table.concat(teile, "\n")
end

-- Programm mit Oberflaeche in einem unsichtbaren Fenster, bis pruefe(fenster)
-- wahr ist; ende() beendet es danach (sonst wird es einfach verlassen)
local function mitFenster(programm, argumente, pruefe, sekunden, ende)
  local w = H.fenster()
  local alt = term.redirect(w)
  local erg = false
  parallel.waitForAny(function()
    shell.run(programm, table.unpack(argumente))
    sleep(3600)
  end, function()
    erg = H.warte(function() return pruefe(w) end, sekunden)
    if ende then ende(); sleep(2) end
  end)
  term.redirect(alt)
  return erg
end

local function test()
  -- ================= Start =================
  T.check("CA hat die Zertifikate ausgestellt", H.warte(function() return fs.exists("/disk/ca_bereit") end, 60))
  fs.copy("/disk/tls_ca.pub", "/etc/tls_ca.pub")
  T.check("DNS: web.mc, post.mc und bahn.mc eingetragen", H.warte(function()
    return ip.aufloesen("web.mc") == "10.0.0.20" and ip.aufloesen("bahn.mc") == "10.0.0.26"
      and type(ip.aufloesen("post.mc", "MX")) == "table" and type(ip.aufloesen("bahn.mc", "MX")) == "table"
  end, 60))

  -- ================= Handshake-Dauer =================
  local ms1, s1, e1 = H.ms(tls.verbinde, ip, "web.mc", 443, 15)
  T.check("TLS: Handshake mit web.mc", s1 ~= nil,
    s1 and (ms1 .. " ms beim ersten Mal, mit Start des Zufallsgenerators") or e1)
  if s1 then s1:schliessen() end
  local summe, n = 0, 0
  for _ = 1, 3 do
    local ms, s = H.ms(tls.verbinde, ip, "web.mc", 443, 15)
    if s then summe, n = summe + ms, n + 1; s:schliessen() end
  end
  local mittel = n > 0 and math.floor(summe / n) or -1
  T.check("TLS: drei weitere Handshakes", n == 3, "im Mittel " .. mittel .. " ms")
  T.log("Messung Emulator: Handshake " .. ms1 .. " ms (erster), " .. mittel .. " ms (Mittel)")

  -- ================= CTTPS =================
  local a, err = cttp.hole(ip, "web.mc/")
  T.check("CTTPS: Startseite verschluesselt geladen", a ~= nil and a.status == 200 and a.tls == true
    and a.adresse == "cttps://web.mc/", a and (a.status .. " " .. a.adresse) or err)
  T.check("CTTPS: web.mc als TLS-Server gemerkt", tls.bekannt("web.mc"))

  local neu0, wieder0 = cttp.statistik.neu, cttp.statistik.wieder
  local msHalten = H.ms(function() for _ = 1, 3 do cttp.hole(ip, "web.mc/") end end)
  T.check("CTTPS: gehaltene Verbindung, kein neuer Handshake",
    cttp.statistik.neu == neu0 and cttp.statistik.wieder == wieder0 + 3,
    string.format("3 Seiten in %d ms, neu %d, wieder %d", msHalten,
      cttp.statistik.neu - neu0, cttp.statistik.wieder - wieder0))

  local g1, g2, g3 = marke(1), marke(2), marke(3)
  sp:suche(g1); sp:suche(g2); sp:suche(g3)
  local p1, pe1 = cttp.hole(ip, "web.mc/echo", { methode = "POST", felder = { geheim = g1 } })
  T.check("CTTPS: Formular (POST) kommt verschluesselt an", p1 ~= nil and p1.inhalt == "tls=true geheim=" .. g1,
    p1 and p1.inhalt or pe1)
  -- cttp:// zu einem gemerkten TLS-Server wird hochgestuft (wie HSTS)
  local p2, pe2 = cttp.hole(ip, "cttp://web.mc/echo", { methode = "POST", felder = { geheim = g2 } })
  T.check("CTTPS: cttp:// zu gemerktem TLS-Server wird verschluesselt", p2 ~= nil and p2.tls == true
    and p2.adresse == "cttps://web.mc/echo" and p2.inhalt == "tls=true geheim=" .. g2,
    p2 and (p2.adresse .. " " .. p2.inhalt) or pe2)

  local msTls, gt = H.ms(cttp.hole, ip, "cttps://web.mc/gross.txt")
  T.check("CTTPS: 8000 Zeichen verschluesselt", gt ~= nil and #gt.inhalt == 8000 and gt.tls == true,
    msTls .. " ms")

  -- Klartext zum Vergleich: ohne Merkeintrag bleibt cttp:// Klartext
  cttp.schliesseAlle()
  T.check("Merkliste: Eintrag fuer web.mc loeschen", tls.vergiss("web.mc") and not tls.bekannt("web.mc"))
  local p3, pe3 = cttp.hole(ip, "cttp://web.mc/echo", { methode = "POST", felder = { geheim = g3 } })
  T.check("CTTP: cttp:// zu nicht gemerktem Server bleibt Klartext", p3 ~= nil and p3.tls == false
    and p3.inhalt == "tls=false geheim=" .. g3, p3 and p3.inhalt or pe3)
  local msKlar, gk = H.ms(cttp.hole, ip, "cttp://web.mc/gross.txt")
  T.check("CTTP: 8000 Zeichen im Klartext", gk ~= nil and #gk.inhalt == 8000 and gk.tls == false, msKlar .. " ms")
  T.log("Messung Emulator: 8000 Zeichen ueber gehaltene Verbindung: TLS " .. msTls .. " ms, Klartext " .. msKlar .. " ms")
  -- Adresse ohne Schema: TLS, auch wenn eine Klartext-Verbindung gehalten wird
  local a4, e4 = cttp.hole(ip, "web.mc/")
  T.check("CTTP: Adresse ohne Schema nimmt wieder TLS (nicht die Klartext-Verbindung)",
    a4 ~= nil and a4.tls == true and tls.bekannt("web.mc"), a4 and a4.adresse or e4)

  sleep(1)
  T.check("Mitleser: Formularinhalt ueber TLS nicht lesbar", not sp:gesehen(g1) and not sp:gesehen(g2),
    sp.frames .. " Frames")
  T.check("Gegenprobe: im Klartext ist er lesbar", sp:gesehen(g3))

  -- ================= Server ohne TLS (bahn.mc) =================
  local b1, be1 = cttp.hole(ip, "bahn.mc/")
  T.check("CTTP: Server ohne TLS wird im Klartext geladen (Rueckfall)", b1 ~= nil and b1.tls == false
    and b1.adresse == "cttp://bahn.mc/", b1 and b1.adresse or be1)
  local b2, be2 = cttp.hole(ip, "cttps://bahn.mc/")
  T.check("CTTP: cttps:// faellt nie auf Klartext zurueck", b2 == nil, be2)
  tls.merke("bahn.mc")
  cttp.schliesseAlle()
  local b3, be3 = cttp.hole(ip, "bahn.mc/")
  T.check("Merkliste: gemerkter TLS-Server ohne TLS wird abgelehnt (kein Herabstufen)",
    b3 == nil and tostring(be3):find("Kein Rueckfall", 1, true) ~= nil, be3)
  tls.vergiss("bahn.mc")

  -- ================= Mail =================
  T.check("POP3S: Konto bei post.mc angelegt",
    registriere(oeffne("mail.post.mc", 995, true), "anna", HASH_ANNA):sub(1, 3) == "+OK")
  local s, info = tls.verbindeAuto(ip, "mail.bahn.mc", 110, 995, 8, { host = "mail.bahn.mc" })
  T.check("POP3: bahn.mc ohne TLS - Rueckfall auf Klartext", s ~= nil and info.tls == false and info.rueckfall ~= nil,
    s and tostring(info.rueckfall) or info)
  if s then
    s:zeile(10)
    T.check("POP3: Konto bei bahn.mc angelegt", registriere(s, "bert", HASH_BERT):sub(1, 3) == "+OK")
  end
  tls.merke("mail.bahn.mc")
  local s2, e2 = tls.verbindeAuto(ip, "mail.bahn.mc", 110, 995, 8, { host = "mail.bahn.mc" })
  T.check("Merkliste: Mailserver, der schon TLS hatte, nie im Klartext",
    s2 == nil and tostring(e2):find("Kein Rueckfall", 1, true) ~= nil, e2)
  if s2 then s2:schliessen() end
  tls.vergiss("mail.bahn.mc")

  local m1, m2, m3 = marke(4), marke(5), marke(6)
  sp:suche(m1); sp:suche(m2)
  local r1 = einliefern("mail.post.mc", 465, true, "anna", HASH_ANNA, "anna@post.mc", "anna@post.mc", m1)
  T.check("SMTPS: Mail an post.mc eingeliefert", r1:sub(1, 3) == "250", r1)
  T.check("POP3S: Mail abgeholt", postfach("mail.post.mc", 995, true, "anna", HASH_ANNA):find(m1, 1, true) ~= nil)
  sleep(1)
  T.check("Mitleser: Mailtext ueber SMTPS/POP3S nicht lesbar", not sp:gesehen(m1))

  -- post.mc -> bahn.mc: SMTPS geht nicht, also Klartext
  local r2 = einliefern("mail.post.mc", 465, true, "anna", HASH_ANNA, "anna@post.mc", "bert@bahn.mc", m2)
  T.check("SMTPS: Mail an fremde Domain angenommen", r2:sub(1, 3) == "250", r2)
  T.check("Zustellung post.mc -> bahn.mc (Server ohne TLS)", H.warte(function()
    return postfach("mail.bahn.mc", 110, false, "bert", HASH_BERT):find(m2, 1, true) ~= nil
  end, 45))
  T.check("Zustellung post.mc -> bahn.mc: erst SMTPS versucht, dann SMTP",
    sp:tcp("10.0.0.25", "10.0.0.26", 465) and sp:tcp("10.0.0.25", "10.0.0.26", 25))
  T.check("Gegenprobe: Zustellung ohne TLS ist lesbar", sp:gesehen(m2))

  -- bahn.mc -> post.mc: bahn hat kein Zertifikat, stellt aber per SMTPS zu
  local r3 = einliefern("mail.bahn.mc", 25, false, "bert", HASH_BERT, "bert@bahn.mc", "anna@post.mc", m3)
  T.check("SMTP: Mail bei bahn.mc eingeliefert", r3:sub(1, 3) == "250", r3)
  T.check("Zustellung bahn.mc -> post.mc", H.warte(function()
    return postfach("mail.post.mc", 995, true, "anna", HASH_ANNA):find(m3, 1, true) ~= nil
  end, 45))
  T.check("Zustellung bahn.mc -> post.mc nur ueber SMTPS (465)",
    sp:tcp("10.0.0.26", "10.0.0.25", 465) and not sp:tcp("10.0.0.26", "10.0.0.25", 25))

  -- ================= Programme =================
  T.datei("/.mail_konto", { adresse = "anna@post.mc", server = "post.mc", hash = HASH_ANNA })
  local titel = ""
  mitFenster("/Apps/mail.lua", {}, function(w)
    titel = H.zeile(w, 1)
    return titel:find("anna@post.mc - ", 1, true) ~= nil
  end, 30, function() os.queueEvent("char", "b") end)
  T.check("mail.lua: Postfach ueber TLS (Titel mit [TLS])",
    titel:find("2 Mails", 1, true) ~= nil and titel:find("[TLS]", 1, true) ~= nil, titel)

  local leiste = ""
  mitFenster("/Apps/browser.lua", { "web.mc/" }, function(w)
    leiste = H.zeile(w, 1)
    return leiste:find("://web.mc/", 1, true) ~= nil
  end, 30)
  T.check("browser.lua: web.mc verschluesselt (Adresszeile cttps://)",
    leiste:find("cttps://web.mc/", 1, true) ~= nil, leiste)

  -- ================= Sperrliste =================
  T.datei("/disk/signal_sperren", "los")
  T.check("Sperrliste: CA sperrt web.mc, Admin kopiert die Liste auf post.mc",
    H.warte(function() return fs.exists("/disk/signal_verteilt") end, 40))
  T.check("Sperrliste: CA behaelt ihre Hauptkopie", tls.lies("/disk/signal_gesperrt") == "hauptkopie",
    tls.lies("/disk/signal_gesperrt"))
  cttp.schliesseAlle()
  local v0, ve0 = tls.verbinde(ip, "web.mc", 443, 15)
  T.check("Sperrliste: ohne neue Liste kennt der Client die Sperre noch nicht",
    v0 ~= nil and tls.sperrlisteNr() == 0, v0 and ("Nr. " .. tls.sperrlisteNr()) or ve0)
  if v0 then v0:schliessen() end
  local v1, ve1 = tls.verbinde(ip, "mail.post.mc", 995, 15)
  T.check("Sperrliste: post.mc schickt die neue Liste beim Handshake mit",
    v1 ~= nil and tls.sperrlisteNr() == 1, v1 and ("Nr. " .. tls.sperrlisteNr()) or ve1)
  if v1 then v1:schliessen() end
  local v2, ve2 = tls.verbinde(ip, "web.mc", 443, 15)
  T.check("Sperrliste: gesperrtes Zertifikat von web.mc wird abgelehnt",
    v2 == nil and tostring(ve2):find("gesperrt", 1, true) ~= nil, v2 and "angenommen" or ve2)
  if v2 then v2:schliessen() end
  local a5, e5 = cttp.hole(ip, "web.mc/")
  T.check("Sperrliste: kein Rueckfall auf Klartext bei gesperrtem Zertifikat",
    a5 == nil and tostring(e5):find("gesperrt", 1, true) ~= nil, a5 and a5.adresse or e5)

  local fsk = tls.zufall(32)
  local falsch = tls.sperrlisteSignieren(fsk, ed.publicKey(fsk), { nr = 9, zeit = os.epoch("utc"), gesperrt = {} })
  local ok1, f1 = tls.sperrlisteUebernehmen(falsch)
  T.check("Sperrliste: Liste einer fremden CA wird abgelehnt", ok1 == false and tls.sperrlisteNr() == 1, f1)
  local echt = textutils.unserialize(tls.lies(tls.SPERRLISTE) or "") or {}
  local ok2, f2 = tls.sperrlisteUebernehmen(echt)
  T.check("Sperrliste: Liste mit gleicher Nummer wird nicht noch einmal uebernommen", ok2 == false, f2)
  echt.nr, echt.gesperrt = 2, {}
  local ok3, f3 = tls.sperrlisteUebernehmen(echt)
  T.check("Sperrliste: veraenderte Liste (Sperre entfernt) wird abgelehnt",
    ok3 == false and tls.sperrlisteNr() == 1, f3)
end

parallel.waitForAny(ip.netzSchleife, function() sp:lauf() end, function()
  ip.starte(function() T.lauf(test) end)
end)
