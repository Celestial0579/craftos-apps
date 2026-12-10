-- Test-Client 10.0.0.100: AD-Login, Smartcard (NFC-Attrappe), Angriffe, SMB, AI,
-- Dienstkonto (/etc/ad_machine.key) und ai_chat
local T = require("t")
periphemu.create("top", "modem")
T.netz("10.0.0.100")
T.datei("/etc/ad.cfg", { domain = "ad.local", dcHost = "dc.ad.local", dcPort = 389 })

local cp = require("mock_cp")
cp.accelerator()
local leser, leserName = cp.nfcReader()

local ip = require("ipstack")
local ad = require("ad_client")
local proto = require("ent_proto")
local krypto = require("ent_krypto")
local sc = require("smartcard")

local function dc(req)
  return proto.rpcCall(ip, "dc.ad.local", 389, req, 10)
end

-- Benutzer fuehrt die Karte durch, sobald der Leser im gewuenschten Modus ist
local function benutzerZieht(karte, modus)
  ip.prozess(function()
    if leser.warteAufModus(modus, 15) then leser.durchziehen(karte) end
  end, "benutzer")
end

local function hatGruppe(user, gruppe)
  for _, g in ipairs((user and user.groups) or {}) do
    if g == gruppe then return true end
  end
  return false
end

-- Stack als gemeinsamer Dienst (wie im Desktop): So laufen Programme wie
-- ad_admin und ai_chat im selben Rechner mit und teilen sich den Stack.
ip.dienst()
parallel.waitForAny(ip.netzSchleife, function()
ip.starte(function()
  T.lauf(function()
    -- Server hochfahren lassen (DNS-Eintraege der Server)
    -- Unter Last tragen sich die Server spaeter ein: auf alle Eintraege warten
    for _, e in ipairs({ { "_ldap._tcp.ad.local", "SRV" }, { "dc.ad.local" },
        { "_smb._tcp.ad.local", "SRV" }, { "_ai._tcp.ad.local", "SRV" } }) do
      T.check("DNS: " .. e[1] .. " eingetragen",
        T.warteBis(function() return ip.aufloesen(e[1], e[2]) ~= nil end, 60))
    end

    -- ===== Passwort-Login =====
    local ok, err = ad.login("alice", "falsch")
    T.check("Passwort: falsches Passwort abgelehnt", not ok, err)
    ok, err = ad.login("alice", "alicepw")
    T.check("Passwort: Login alice", ok, err)
    T.check("Passwort: Sitzung hat Token", ad.getToken() ~= nil)
    ad.logout()
    T.check("Logout beendet Sitzung", not ad.isLoggedIn())

    -- Unbekannte und echte Benutzer sehen gleich aus
    local a = dc({ op = "auth_challenge", uid = "gibtsnicht" })
    local b = dc({ op = "auth_challenge", uid = "gibtsnicht" })
    T.check("Enumeration: unbekannter Benutzer bekommt stabiles Salt", a and b and a.salt == b.salt and #a.salt == 16)

    -- Bremse gegen Passwort-Raten (maxPasswordFails = 3)
    for _ = 1, 3 do ad.login("bob", "rate") end
    ok, err = ad.login("bob", "bobpw")
    T.check("Bremse: nach 3 Fehlversuchen auch richtiges Passwort gesperrt", not ok, err)

    -- Replay: dieselbe Challenge zweimal
    local ch = dc({ op = "auth_challenge", uid = "alice" })
    local ph = krypto.kdf("alicepw", ch.salt, ch.iter)
    local v = { op = "auth_verify", uid = "alice", mode = "password", challenge = ch.challenge,
                proof = krypto.hmacSha256(ph, ch.challenge) }
    local r1 = dc(v)
    local r2 = dc(v)
    T.check("Replay: erster Login ok", r1 and r1.ok, r1 and r1.err)
    T.check("Replay: zweiter Login mit gleicher Challenge abgelehnt", r2 and not r2.ok, r2 and r2.err)
    -- Smartcard-Challenge darf nicht fuer Passwort-Modus gelten
    local sch = dc({ op = "sc_challenge" })
    local r3 = dc({ op = "auth_verify", uid = "alice", mode = "password", challenge = sch.challenge,
                    proof = krypto.hmacSha256(ph, sch.challenge) })
    T.check("Challenge-Zweck: sc_challenge im Passwort-Modus abgelehnt", r3 and not r3.ok)

    -- Alte Floppy-Smartcard wurde beim DC-Start entfernt
    ok = ad.login("admin", "admin123")
    T.check("Admin-Login", ok)
    local such = ad.search("legacy")
    T.check("Migration: alte Floppy-Smartcard entfernt", such and such.entries[1] and such.entries[1].smartcard == nil)

    -- ===== Smartcard ausstellen =====
    local karte = {}
    local beginn, berr = ad.scEnrollBegin("alice")
    T.check("Ausstellen: Nonce vom DC", beginn and beginn.nonce, berr)
    benutzerZieht(karte, "write")
    local erwartet, aerr = sc.ausstellen(beginn.domain, "alice")
    T.check("Ausstellen: Karte beschrieben", erwartet ~= nil, aerr)
    T.check("Ausstellen: Karte schreibgeschuetzt", karte.readonly == true)
    T.check("Ausstellen: Schluessel stammt vom Ausstellenden", karte.privat and krypto.toHex(cp.pubVon(karte.privat)) == erwartet)
    benutzerZieht(karte, "sign")
    local sig, pub = sc.signiere(proto.scEnrollNachricht(beginn.domain, "alice", beginn.nonce))
    T.check("Ausstellen: Karte unterschreibt Nonce", sig ~= nil and pub == erwartet, pub)
    local res, rerr = ad.setSmartcard("alice", beginn.nonce, pub, sig, sc.pinVerifier("1234", pub, beginn.pinIter))
    T.check("Ausstellen: am DC registriert", res ~= nil, rerr)
    res = ad.setSmartcard("alice", beginn.nonce, pub, sig, sc.pinVerifier("1234", pub, beginn.pinIter))
    T.check("Ausstellen: Nonce nur einmal nutzbar", res == nil)

    -- Bereits ausgestellte Karte laesst sich nicht neu beschreiben
    local b2 = ad.scEnrollBegin("bob")
    benutzerZieht(karte, "write")
    local e2, a2 = sc.ausstellen(b2.domain, "bob")
    T.check("Ausstellen: schreibgeschuetzte Karte nicht ueberschreibbar", e2 == nil and a2 == "readonly", a2)

    -- Gleiche Karte fuer zweiten Benutzer registrieren -> Konflikt
    local b3 = ad.scEnrollBegin("bob")
    benutzerZieht(karte, "sign")
    local s3, p3 = sc.signiere(proto.scEnrollNachricht(b3.domain, "bob", b3.nonce))
    local r4, e4 = ad.setSmartcard("bob", b3.nonce, p3, s3, sc.pinVerifier("9999", p3, b3.pinIter))
    T.check("Ausstellen: Karte nicht doppelt vergebbar", r4 == nil, e4)

    -- Nicht-Admin darf nicht ausstellen
    ad.logout()
    ad.login("alice", "alicepw")
    local r5 = ad.scEnrollBegin("alice")
    T.check("Ausstellen: nur Domain Admins", r5 == nil)
    ad.logout()

    -- ===== Smartcard-Login =====
    local function scLogin(k, pin)
      local c = ad.scChallenge()
      if not c then return false, "keine Challenge" end
      benutzerZieht(k, "sign")
      local s, p = sc.signiere(proto.scLoginNachricht(c.domain, c.challenge))
      if not s then return false, p end
      return ad.scVerify(c, s, p, pin, leserName)
    end

    ok, err = scLogin(karte, "1234")
    T.check("Smartcard: Login mit Karte + PIN", ok and ad.getSession().user.uid == "alice", err)
    T.check("Smartcard: Sitzung merkt Karte und Leser", ok and ad.getSession().cardPub == erwartet and ad.getSession().reader == leserName)
    ad.logout()

    -- Fremde Karte (eigener Schluessel, nicht registriert)
    ok, err = scLogin({}, "1234")
    T.check("Smartcard: unbekannte Karte abgelehnt", not ok, err)

    -- Klon-Versuch: Kartendaten kopiert, aber anderer Schluessel
    ok, err = scLogin({ data = karte.data }, "1234")
    T.check("Smartcard: kopierte Kartendaten ohne Schluessel nutzlos", not ok, err)

    -- Manipulierter Client: oeffentlichen Schluessel kennen, Signatur faelschen
    local c = ad.scChallenge()
    local falsch = dc({ op = "auth_verify", mode = "smartcard", challenge = c.challenge, pub = erwartet,
      signature = string.rep("ab", 64), pinProof = sc.pinProof("1234", erwartet, c.pinIter, c.challenge) })
    T.check("Smartcard: gefaelschte Signatur abgelehnt", falsch and not falsch.ok, falsch and falsch.err)

    -- Unterschrift fuer andere Challenge (Replay einer alten Unterschrift)
    local c1 = ad.scChallenge()
    benutzerZieht(karte, "sign")
    local s1, p1 = sc.signiere(proto.scLoginNachricht(c1.domain, c1.challenge))
    local c2 = ad.scChallenge()
    ok = ad.scVerify(c2, s1, p1, "1234", leserName)
    T.check("Smartcard: Unterschrift gilt nur fuer ihre Challenge", not ok)

    -- Falsche PIN -> Zaehler, nach 3 Fehlversuchen Sperre am DC
    ok, err = scLogin(karte, "0000")
    T.check("Smartcard: falsche PIN abgelehnt", not ok, err)
    scLogin(karte, "0001")
    ok, err = scLogin(karte, "0002")
    T.check("Smartcard: nach 3 falschen PINs gesperrt", not ok and tostring(err):find("gesperrt") ~= nil, err)
    ok, err = scLogin(karte, "1234")
    T.check("Smartcard: gesperrt auch mit richtiger PIN", not ok, err)

    -- Admin entsperrt
    ad.login("admin", "admin123")
    T.check("Smartcard: Admin entsperrt", ad.unlockSmartcard("alice") ~= nil)
    ad.logout()
    ok, err = scLogin(karte, "1234")
    T.check("Smartcard: nach Entsperren wieder Login", ok, err)

    -- UAC-Pruefung ersetzt die Sitzung nicht
    local tokVorher = ad.getToken()
    local cU = ad.scChallenge()
    benutzerZieht(karte, "sign")
    local sU, pU = sc.signiere(proto.scLoginNachricht(cU.domain, cU.challenge))
    local okU, userU = ad.scPruefen(cU, sU, pU, "1234")
    T.check("UAC: Smartcard-Pruefung ok", okU and userU.uid == "alice")
    T.check("UAC: Sitzung unveraendert", ad.getToken() == tokVorher)
    okU = ad.verifyPassword("alice", "alicepw")
    T.check("UAC: Passwort-Pruefung ok", okU and ad.getToken() == tokVorher)

    -- Smartcard-Sitzung verlaengern klappt, solange die Karte gilt. Die
    -- Sitzung bleibt am DC gueltig (kein Logout): Nach dem Widerruf der
    -- Karte darf sie nicht mehr verlaengert werden (siehe Widerruf).
    local scSitzung = ad.getSession()
    local okR, errR = ad.erneuern()
    T.check("Erneuerung: Smartcard-Sitzung mit gueltiger Karte", okR, errR)
    _G.__ad_session = nil

    -- Pocket-Computer faengt Ausstellung ab -> nichts wird registriert
    ad.login("admin", "admin123")
    local bP = ad.scEnrollBegin("bob")
    local abgefangen
    ip.prozess(function()
      if leser.warteAufModus("write", 15) then abgefangen = leser.pocket() end
    end, "angreifer")
    local eP, aP = sc.ausstellen(bP.domain, "bob", { timeout = 3 })
    T.check("Pocket-Abfangen: Ausstellung bricht ab", eP == nil and aP == "zeit", aP)
    T.check("Pocket-Abfangen: Angreifer sah Schluessel (bekannte Mod-Grenze)", abgefangen and abgefangen.privat ~= nil)
    local such2 = ad.search("bob")
    T.check("Pocket-Abfangen: bob hat keine Karte", such2 and such2.entries[1].smartcard == nil)

    -- Widerruf
    T.check("Widerruf: Admin entfernt Karte", ad.removeSmartcard("alice") ~= nil)
    ad.logout()
    ok = scLogin(karte, "1234")
    T.check("Widerruf: Karte danach ungueltig", not ok)
    _G.__ad_session = scSitzung
    okR, errR = ad.erneuern()
    T.check("Erneuerung: Smartcard-Sitzung nach Widerruf der Karte abgelehnt",
      not okR and tostring(errR):find("Smartcard", 1, true) ~= nil, errR)
    ad.logout()

    -- ===== SMB =====
    ok = ad.login("alice", "alicepw")
    local smb = require("smb_client")
    smb.install()
    T.check("SMB: /net/public sichtbar", fs.exists("/net/public"))
    local f = fs.open("/net/public/willkommen.txt", "r")
    T.check("SMB: Datei lesen", f and f.readAll() == "Hallo aus dem Netzlaufwerk")
    if f then f.close() end
    f = fs.open("/net/public/neu.txt", "w")
    if f then f.write("von alice"); f.close() end
    f = fs.open("/net/public/neu.txt", "r")
    T.check("SMB: Datei schreiben + lesen", f and f.readAll() == "von alice")
    if f then f.close() end
    local raus = proto.rpcCall(ip, "smb.ad.local", 445, { op = "smb_stat", token = ad.getToken(),
      path = "public/../../../etc/smb_server.cfg" }, 10)
    T.check("SMB: Pfad-Ausbruch verhindert", raus and not (raus.ok and raus.exists), raus and (raus.err or tostring(raus.exists)))
    ok = pcall(fs.makeDir, "/net/apps/boese")
    T.check("SMB: Schreiben in apps fuer Nutzer verboten", not ok)
    -- Abgebrochener Zugriff (Strg+T, waehrend ein Programm auf die Antwort
    -- wartet): Danach darf /net weder haengen noch die verspaetete Antwort
    -- an einen anderen Aufruf ausliefern
    local abbruch = coroutine.create(function() return fs.exists("/net/public/abbruch.txt") end)
    coroutine.resume(abbruch)                         -- Anfrage ist raus
    local okA, errA = coroutine.resume(abbruch, "terminate")
    T.check("SMB: Zugriff mit Strg+T abgebrochen", not okA and tostring(errA):find("Terminated", 1, true) ~= nil, errA)
    sleep(0.5)                                        -- Antwort dazu kommt an
    smb.clearCache()
    local inhalt
    parallel.waitForAny(function()
      local g = fs.open("/net/public/willkommen.txt", "r")
      inhalt = g and g.readAll()
      if g then g.close() end
    end, function() sleep(20) end)
    T.check("SMB: nach dem Abbruch richtige Antworten, kein Haengen",
      inhalt == "Hallo aus dem Netzlaufwerk", tostring(inhalt))

    -- ===== Token-Erneuerung (Sitzung verlaengern, solange sie aktiv ist) =====
    local s0 = ad.getSession()
    local tok0, ablauf0 = s0.token, s0.expiresAt
    T.check("Erneuerung: Sitzung hat ein Erneuerungs-Geheimnis", krypto.istHex(s0.renewSecret, 64))
    T.check("Erneuerung: frische Sitzung noch nicht faellig", not ad.erneuerungFaellig())
    sleep(0.1)
    ok, err = ad.erneuern()
    local s1 = ad.getSession()
    T.check("Erneuerung: klappt (gleiches Token, spaeterer Ablauf)",
      ok and s1 ~= nil and s1.token == tok0 and s1.expiresAt > ablauf0, err)
    local intro = dc({ op = "token_introspect", token = tok0, serviceSecret = "test-secret" })
    T.check("Erneuerung: Dienste sehen die neue Ablaufzeit, nicht das Geheimnis",
      intro and intro.valid and s1 and intro.expiresAt == s1.expiresAt and intro.renewSecret == nil)
    smb.clearCache()
    f = fs.open("/net/public/willkommen.txt", "r")
    T.check("Erneuerung: Netzlaufwerk geht mit demselben Token weiter",
      f ~= nil and f.readAll() == "Hallo aus dem Netzlaufwerk")
    if f then f.close() end
    -- Faellig erst ab 80 % der Laufzeit
    local seit, rest = s1.seit, s1.expiresAt - os.epoch("utc")
    s1.seit = os.epoch("utc") - 3 * rest   -- 75 % vorbei
    local bei75 = ad.erneuerungFaellig()
    s1.seit = os.epoch("utc") - 5 * rest   -- 83 % vorbei
    local bei83 = ad.erneuerungFaellig()
    s1.seit = seit
    T.check("Erneuerung: faellig erst ab 80 % der Laufzeit", not bei75 and bei83)

    local function erneuerung(token, challenge, geheimnis, cid)
      return { op = "token_renew", token = token, computerId = cid or os.getComputerID(),
        challenge = challenge, proof = krypto.hmacSha256(geheimnis, proto.renewNachricht(challenge)) }
    end
    -- Wer nur das Token kennt (z. B. ein Dienst), kann nicht verlaengern
    local chR = dc({ op = "token_renew_challenge", token = tok0 })
    local rR = dc(erneuerung(tok0, chR.challenge, string.rep("0", 64)))
    T.check("Erneuerung: ohne Erneuerungs-Geheimnis abgelehnt", rR and not rR.ok, rR and rR.err)
    -- Replay: dieselbe Nachricht zweimal
    chR = dc({ op = "token_renew_challenge", token = tok0 })
    local nachricht = erneuerung(tok0, chR.challenge, s1.renewSecret)
    local rA, rB = dc(nachricht), dc(nachricht)
    T.check("Erneuerung: Replay derselben Nachricht abgelehnt", rA and rA.ok and rB and not rB.ok, rB and rB.err)
    -- Anderer Rechner (Computer-ID passt nicht zur Anmeldung)
    chR = dc({ op = "token_renew_challenge", token = tok0 })
    rR = dc(erneuerung(tok0, chR.challenge, s1.renewSecret, os.getComputerID() + 100))
    T.check("Erneuerung: nur vom angemeldeten Rechner", rR and not rR.ok, rR and rR.err)
    -- Challenge eines anderen Tokens (r1 von oben)
    chR = dc({ op = "token_renew_challenge", token = r1.token })
    rR = dc(erneuerung(tok0, chR and chR.challenge, s1.renewSecret))
    T.check("Erneuerung: Challenge gilt nur fuer ihr Token", chR and chR.ok and rR and not rR.ok, rR and rR.err)
    -- Abgemeldet: widerrufenes Token wird nicht verlaengert
    ad.logout()
    _G.__ad_session = s1
    ok, err = ad.erneuern()
    T.check("Erneuerung: widerrufenes Token abgelehnt", not ok, err)
    _G.__ad_session = nil
    -- Deaktiviertes Konto: keine Verlaengerung
    ad.login("alice", "alicepw")
    local aliceSitzung = ad.getSession()
    _G.__ad_session = nil
    ad.login("admin", "admin123")
    local aus1 = ad.upsertUser({ uid = "alice", disabled = true })
    ad.logout()
    _G.__ad_session = aliceSitzung
    ok, err = ad.erneuern()
    T.check("Erneuerung: deaktiviertes Konto wird nicht verlaengert", aus1 ~= nil and not ok, err)
    _G.__ad_session = nil
    ad.login("admin", "admin123")
    ad.upsertUser({ uid = "alice", disabled = false })
    ad.logout()
    intro = dc({ op = "token_introspect", token = aliceSitzung.token, serviceSecret = "test-secret" })
    T.check("Erneuerung: Deaktivieren widerruft die Sitzungen des Kontos", intro and intro.valid == false)
    ok, err = ad.login("alice", "alicepw")
    T.check("Erneuerung: nach Reaktivierung neue Anmeldung moeglich", ok, err)

    -- Neues Passwort beendet die laufenden Sitzungen des Kontos (sonst liesse
    -- sich eine Sitzung mit Token und Erneuerungs-Geheimnis weiter verlaengern)
    local aliceAlt = ad.getSession()
    _G.__ad_session = nil
    ad.login("admin", "admin123")
    local pwNeu = ad.upsertUser({ uid = "alice", password = "alicepw2" })
    intro = dc({ op = "token_introspect", token = aliceAlt.token, serviceSecret = "test-secret" })
    T.check("Passwortwechsel: laufende Sitzungen des Kontos enden", pwNeu ~= nil and intro and intro.valid == false)
    _G.__ad_session = aliceAlt
    ok = ad.erneuern()
    T.check("Passwortwechsel: alte Sitzung laesst sich nicht verlaengern", not ok)
    _G.__ad_session = nil
    -- Eigenes Passwort aendern: die eigene Sitzung bleibt, andere enden
    ad.login("admin", "admin123")
    local adminZweit = ad.getSession()
    _G.__ad_session = nil
    ad.login("admin", "admin123")
    local eigen = ad.upsertUser({ uid = "admin", password = "admin123" })
    local introEigen = dc({ op = "token_introspect", token = ad.getToken(), serviceSecret = "test-secret" })
    local introZweit = dc({ op = "token_introspect", token = adminZweit.token, serviceSecret = "test-secret" })
    T.check("Passwortwechsel: eigene Sitzung bleibt, andere Sitzungen enden",
      eigen ~= nil and introEigen and introEigen.valid == true and introZweit and introZweit.valid == false)
    ad.upsertUser({ uid = "alice", password = "alicepw" })
    ad.logout()
    ok, err = ad.login("alice", "alicepw")
    T.check("Passwortwechsel: Anmeldung mit dem neuen Passwort", ok, err)

    -- ===== AI-Gateway (Backend-Attrappe statt OpenAI, kein Internet) =====
    local ai = require("ai_client")
    local antwort, voll = ai.ask("Hallo")
    T.check("AI: Antwort ueber das Gateway (Backend-Attrappe)",
      antwort ~= nil and antwort:find("Echo: Hallo [test-modell]", 1, true) == 1, antwort or voll)
    T.check("AI: API-Key bleibt auf dem Gateway",
      type(voll) == "table" and not textutils.serialize(voll):find("test-key", 1, true))
    local rid = type(voll) == "table" and voll.response_id or "?"
    local a2 = ai.ask("Weiter", { previous_response_id = rid })
    T.check("AI: Verlauf (previous_response_id) erreicht das Backend",
      a2 ~= nil and a2:find("Echo: Weiter nach " .. rid, 1, true) ~= nil, a2)
    local a3, e3 = ai.ask("Hallo", { model = "kaputt" })
    T.check("AI: Fehler des Backends wird gemeldet", a3 == nil and tostring(e3):find("500", 1, true) ~= nil, e3)
    local aufruf
    local werkzeuge = { { type = "function", name = "graben", description = "Bloecke abbauen",
      parameters = { type = "object", properties = { anzahl = { type = "integer" } } } } }
    local a4, e4 = ai.runWithTools("Grabe zwei Bloecke", werkzeuge, function(name, argumente)
      aufruf = { name = name, anzahl = type(argumente) == "table" and argumente.anzahl or nil }
      return "2 Bloecke abgebaut"
    end)
    T.check("AI: Werkzeug-Aufruf wird ausgefuehrt", aufruf ~= nil and aufruf.name == "graben" and aufruf.anzahl == 2,
      aufruf and (tostring(aufruf.name) .. " " .. tostring(aufruf.anzahl)) or e4)
    T.check("AI: Werkzeug-Ergebnis geht zurueck ans Backend",
      a4 ~= nil and a4:find("Werkzeug meldet: 2 Bloecke abgebaut (nach resp_tool_1)", 1, true) ~= nil, a4 or e4)
    -- Gateway erlaubt 8 Anfragen pro Minute und Benutzer (5 sind schon verbraucht)
    local begrenzt
    for _ = 1, 6 do
      local a, e = ai.ask("Noch eine")
      if not a then begrenzt = e; break end
    end
    T.check("AI: Rate-Limit greift", begrenzt ~= nil and tostring(begrenzt):find("Rate", 1, true) ~= nil, begrenzt)
    ad.logout()
    antwort, voll = ai.ask("Hallo")
    T.check("AI: ohne Anmeldung abgelehnt", antwort == nil, voll)

    -- ===== Dienstkonto per /etc/ad_machine.key (Turtle/Rechner ohne Benutzer) =====
    ad.login("admin", "admin123")
    local erg, aus = T.mitAusgabe(function()
      return shell.run("/Apps/ad_admin.lua", "service", "turtle1", "/etc/ad_machine.key")
    end)
    T.check("Dienstkonto: ad_admin legt Konto und Schluesseldatei an",
      erg[1] and erg[2] == true and fs.exists("/etc/ad_machine.key"), aus)
    local kd
    if fs.exists("/etc/ad_machine.key") then
      local kf = fs.open("/etc/ad_machine.key", "r")
      kd = textutils.unserialize(kf.readAll() or "")
      kf.close()
    end
    local felder = 0
    for _ in pairs(type(kd) == "table" and kd or {}) do felder = felder + 1 end
    T.check("Dienstkonto: Datei enthaelt nur Name und Hash (kein Klartext-Geheimnis)",
      type(kd) == "table" and kd.uid == "turtle1" and krypto.istHex(kd.passHash, 64) and felder == 2)
    ad.logout()
    ok, err = ad.loginService()
    local sd = ad.getSession()
    T.check("Dienstkonto: Anmeldung per /etc/ad_machine.key",
      ok and sd.authMode == "service" and sd.user.uid == "turtle1", err)
    T.check("Dienstkonto: in Gruppe Turtles und als Dienst markiert",
      ok and hatGruppe(sd.user, "Turtles") and sd.user.isService == true)
    smb.clearCache()
    local nf = fs.open("/net/public/willkommen.txt", "r")
    T.check("Dienstkonto: Netzlaufwerk nutzbar", nf ~= nil and nf.readAll() == "Hallo aus dem Netzlaufwerk")
    if nf then nf.close() end
    -- Neuer Schluessel (ad_admin service noch einmal): alte Sitzungen enden
    _G.__ad_session = nil
    ad.login("admin", "admin123")
    T.mitAusgabe(function() return shell.run("/Apps/ad_admin.lua", "service", "turtle1", "/etc/ad_machine.key") end)
    ad.logout()
    intro = sd and dc({ op = "token_introspect", token = sd.token, serviceSecret = "test-secret" })
    T.check("Dienstkonto: neuer Schluessel beendet die alte Sitzung", intro and intro.valid == false)

    -- ===== ai_chat: meldet sich selbst mit dem Maschinenschluessel an =====
    local fenster = window.create(term.current(), 1, 1, 80, 60, false)
    local alt = term.redirect(fenster)
    local chatOk
    local function text() return T.fensterText(fenster) end
    local function anzahl(muster) local _, n = text():gsub(muster, "") return n end
    parallel.waitForAll(function()
      chatOk = shell.run("/Apps/ai_chat.lua")
    end, function()
      -- fensterText kuerzt Leerzeichen am Zeilenende, daher "Du>" statt "Du> "
      if T.warteBis(function() return text():find("Du>", 1, true) end, 20) then
        T.tippe("Hallo KI")
        T.warteBis(function() return anzahl("AI> ") >= 1 end, 20)
        T.tippe("Und weiter")
        T.warteBis(function() return anzahl("AI> ") >= 2 end, 20)
      end
      T.tippe("/quit")
    end)
    term.redirect(alt)
    local chat = text()
    T.check("ai_chat: Anmeldung mit dem Maschinenschluessel", chat:find("AI-Chat (turtle1)", 1, true) ~= nil, chat)
    T.check("ai_chat: Antwort ueber das Gateway", chat:find("AI> Echo: Hallo KI [test-modell]", 1, true) ~= nil)
    T.check("ai_chat: Gespraech wird fortgesetzt", chat:find("AI> Echo: Und weiter nach resp_", 1, true) ~= nil)
    T.check("ai_chat: endet sauber mit /quit", chatOk == true)
    ad.logout()

    -- Falscher Schluessel: Anmeldung scheitert, ai_chat meldet das sauber
    T.datei("/etc/ad_machine.key", { uid = "turtle1", passHash = string.rep("0", 64) })
    ok, err = ad.loginService()
    T.check("Dienstkonto: falscher Schluessel abgelehnt", not ok and not ad.isLoggedIn(), err)
    erg, aus = T.mitAusgabe(function() return shell.run("/Apps/ai_chat.lua") end)
    T.check("ai_chat: gescheiterte Anmeldung wird gemeldet (kein Absturz)",
      erg[1] and erg[2] == true and aus:find("Anmeldung", 1, true) ~= nil and not aus:find("attempt to", 1, true), aus)
  end)
end)
end)
