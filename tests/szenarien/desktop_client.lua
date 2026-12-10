-- Desktop-Client 10.0.0.105: echter desktop.lua mit simulierter Tastatur
local T = require("t")
periphemu.create("top", "modem")
T.netz("10.0.0.105")
T.datei("/etc/ad.cfg", { domain = "ad.local", dcHost = "dc.ad.local", dcPort = 389 })

local cp = require("mock_cp")
cp.accelerator()
local leser, leserName = cp.nfcReader()

local function warte(s)
  local t = os.startTimer(s)
  repeat local e, a = os.pullEventRaw() until e == "timer" and a == t
end

local function tippe(text)
  for c in text:gmatch(".") do os.queueEvent("char", c) end
  os.queueEvent("key", keys.enter, false)
end

local function warteBis(fn, s)
  for _ = 1, (s or 10) * 4 do
    if fn() then return true end
    warte(0.25)
  end
  return fn()
end

local function sitzung() return _G.__ad_session end

-- Der Desktop zeichnet in ein Fenster, damit der Test den Bildschirm lesen kann
local W, H = term.getSize()
local bild = window.create(term.current(), 1, 1, W, H, true)
term.redirect(bild)

local function zeile(y) return (bild.getLine(y)) or "" end
local function bildText() return T.fensterText(bild) end
local function taskleiste() return zeile(H) end

-- Desktop-Symbol suchen: Beschriftung steht ab Spalte 5
local function symbolZeile(name)
  for y = 1, H - 1 do
    local z = zeile(y)
    if z:sub(5, 4 + #name) == name and z:sub(5 + #name, 5 + #name):match("^%s?$") then return y end
  end
end

local function klick(x, y)
  os.queueEvent("mouse_click", 1, x, y)
  os.queueEvent("mouse_up", 1, x, y)
end

local function taste(k) os.queueEvent("key", k, false) end

-- Startmenue oeffnen, Text lesen, wieder schliessen
local function startmenue()
  klick(2, H)
  warteBis(function() return bildText():find("Sperren / Abmelden", 1, true) ~= nil end, 5)
  local text = bildText()
  taste(keys.backspace)
  warteBis(function() return not bildText():find("Sperren / Abmelden", 1, true) end, 5)
  return text
end

-- Titelleiste eines offenen Fensters: " <Titel> ... _ + x"
-- Rueckgabe: Zeile und Spalte des Schliessen-Knopfs
local function fenster(name)
  for y = 1, H - 1 do
    local _, ende = zeile(y):find(name .. "%s+_ %+ x")
    if ende then return y, ende end
  end
end

-- Desktop-Symbol anklicken und warten, bis das Fenster offen ist
local function oeffne(name)
  local y = symbolZeile(name)
  if not y then return false end
  klick(3, y)
  return warteBis(function() return fenster(name) ~= nil end, 5)
end

-- Fenster ueber seinen x-Knopf schliessen
local function schliesse(name)
  local y, x = fenster(name)
  if y then klick(x, y) end
  return y ~= nil and warteBis(function() return fenster(name) == nil end, 5)
end

-- Eintrag im Startmenue anklicken. Das Menue steht unten links; von unten
-- suchen, damit eine gleichnamige Titelleiste weiter oben nicht stoert.
local function menuePunkt(text)
  klick(2, H)
  local y
  warteBis(function()
    for i = H - 1, 1, -1 do
      if zeile(i):sub(1, #text + 1) == " " .. text then y = i; return true end
    end
  end, 5)
  if y then klick(2, y) end
  return y ~= nil
end

-- Ueber das Startmenue sperren. Rueckgabe: Sekunden bis zum Sperrdialog
local function sperren(maxSek)
  local t0 = os.clock()
  if not menuePunkt("Sperren / Abmelden") then return nil end
  if warteBis(function() return bildText():find("Desktop gesperrt", 1, true) ~= nil end, maxSek or 15) then
    return os.clock() - t0
  end
end

local function anmelden(uid, pw)
  tippe(uid); warte(0.5); tippe(pw)
  return warteBis(function()
    local s = sitzung()
    return s ~= nil and s.user.uid == uid
  end, 20)
end

-- Anzahl Bildschirmzellen (ohne Taskleiste) mit dieser Hintergrundfarbe
local function zellen(farbe)
  local i, f = 1, farbe
  while f > 1 do f = f / 2; i = i + 1 end
  local zeichen = ("0123456789abcdef"):sub(i, i)
  local n = 0
  for y = 1, H - 1 do
    local _, _, hg = bild.getLine(y)
    for _ in (hg or ""):gmatch(zeichen) do n = n + 1 end
  end
  return n
end
-- Desktop-Hintergrund in dieser Farbe (Fenster und Symbole decken einen Teil ab)
local function hintergrund(farbe) return zellen(farbe) >= 200 end

local function liesTabelle(pfad)
  if not fs.exists(pfad) then return nil end
  local f = fs.open(pfad, "r")
  if not f then return nil end
  local t = textutils.unserialize(f.readAll() or "")
  f.close()
  return t
end
-- lokale Kopie des Roaming-Profils: { stand, cfg = {...}, offen = bool }
local function lokalesProfil(uid) return liesTabelle("/.profile/" .. uid .. ".cfg") or {} end
-- Profil auf dem Fileserver (mit der gerade aktiven Sitzung gelesen): { stand, cfg }
local function serverProfil(uid) return liesTabelle("/net/profiles/" .. uid .. "/desktop.cfg") end
local function serverWert(sp, k) return type(sp) == "table" and type(sp.cfg) == "table" and sp.cfg[k] or nil end

-- Einstellungsfenster: Farbe Nr. i (Reihenfolge wie in desktop.lua) anklicken.
-- Die Beschriftung "Hintergrundfarbe:" steht im Fenster bei (2, 2).
local LILA, HELLGRUEN = 11, 6
local function waehleFarbe(i)
  for y = 1, H - 1 do
    local x = zeile(y):find("Hintergrundfarbe:", 1, true)
    if x then
      klick(x + ((i - 1) % 8) * 3, y + 1 + math.floor((i - 1) / 8))
      return true
    end
  end
  return false
end

-- Desktop mit Accelerator/Leser-Attrappen; Ausstellen erledigt der Test selbst
-- am DC, deshalb hier eine bereits beschriebene Karte mit bekanntem Schluessel.
local karte = {}

-- Der Desktop darf sich nur so oft beenden, wie der Test es erwartet
-- (siehe "Fehler beim Start"); bis dahin startet er neu, danach bleibt er aus.
local erlaubteEnden, desktopEnden = 0, 0

parallel.waitForAny(function()
  while true do
    shell.run("/Apps/desktop.lua")
    desktopEnden = desktopEnden + 1
    if desktopEnden > erlaubteEnden then
      T.check("Desktop laeuft weiter", false, "desktop.lua hat sich beendet")
      return
    end
    if desktopEnden == erlaubteEnden then
      while true do os.pullEventRaw() end
    end
  end
end, function()
  T.lauf(function()
    -- Server und DNS hochfahren lassen
    warte(15)
    T.check("Enterprise-Module geladen (smb_client aktiv)", warteBis(function() return _G.__smb_orig_fs ~= nil end, 30))
    T.check("Vor dem Login keine Sitzung", sitzung() == nil)

    -- Strg+T am Login-Bildschirm darf nichts bewirken
    os.queueEvent("terminate")
    warte(1)
    T.check("Strg+T beendet den Login nicht", sitzung() == nil)

    -- Falsches Passwort, dann richtiges
    tippe("alice"); warte(0.5); tippe("falsch")
    -- Erst weiter, wenn der Login die Absage zeigt: solange er auf den DC
    -- wartet, gehen getippte Zeichen verloren (auf langsamen Runnern > 3 s)
    T.check("Falsches Passwort: Absage angezeigt", warteBis(function()
      return bildText():find("ungueltig", 1, true) ~= nil
    end, 30), bildText())
    warte(0.5)
    T.check("Falsches Passwort: keine Sitzung", sitzung() == nil)
    tippe("alice"); warte(0.5); tippe("alicepw")
    T.check("Passwort-Login am Desktop", warteBis(function() return sitzung() ~= nil end, 15)
      and sitzung().user.uid == "alice")
    T.check("/net nach dem Login sichtbar", warteBis(function()
      for _, n in ipairs(fs.list("/")) do if n == "net" then return true end end
    end, 10))

    -- ===== Token-Erneuerung (Token gilt in diesem Szenario nur 30 s) =====
    local s0 = sitzung()
    local tok0, ablauf0 = s0.token, s0.expiresAt
    local ueberAblauf = warteBis(function() return os.epoch("utc") > ablauf0 + 2000 end, 45)
    local s1 = sitzung()
    T.check("Erneuerung: Desktop bleibt ueber die Token-Laufzeit hinaus angemeldet",
      ueberAblauf and s1 ~= nil and s1.token == tok0 and s1.expiresAt > ablauf0
      and not bildText():find("gesperrt", 1, true), bildText())
    -- DC nicht erreichbar: keine Erneuerung, beim Ablauf sperrt der Desktop
    local netzFrei = T.netzSperre(require("ipstack"), "10.0.0.10")
    local ablauf1 = s1 and s1.expiresAt or 0
    local gesperrt = warteBis(function() return bildText():find("Desktop gesperrt", 1, true) ~= nil end, 45)
    T.check("Ablauf: ohne DC keine Erneuerung, Desktop sperrt beim Ablauf",
      gesperrt and sitzung() == nil and os.epoch("utc") >= ablauf1, bildText())
    netzFrei()
    -- Sperrdialog wie im echten Betrieb laenger als 1 s offen lassen: Er holt
    -- dabei den Sekundentakt der Hauptschleife ab. Ohne neuen Takt nach dem
    -- Dialog bliebe die Uhr stehen, und ein abgelaufenes Token sperrte den
    -- Desktop nie wieder (siehe "Abgelaufene Sitzung sperrt den Desktop").
    warte(2)
    tippe("alice"); warte(0.5); tippe("alicepw")
    T.check("Ablauf: danach wieder Anmeldung", warteBis(function() return sitzung() ~= nil end, 15))

    -- Smartcard fuer alice am DC registrieren (als Admin, ohne Desktop-UI)
    local ip = require("ipstack")
    local proto = require("ent_proto")
    local sc = require("smartcard")
    local krypto = require("ent_krypto")
    karte.privat = string.rep("k", 32)
    karte.data = proto.scKartenDaten("ad.local", "alice")
    karte.readonly = true
    local pub = krypto.toHex(cp.pubVon(karte.privat))
    local function call(req)
      local r, e = proto.rpcCall(ip, "dc.ad.local", 389, req, 10)
      if not r then T.log(req.op .. ": " .. tostring(e)) end
      return r
    end
    local ch = call({ op = "auth_challenge", uid = "admin" })
    local ph = krypto.kdf("admin123", ch.salt, ch.iter)
    local login = call({ op = "auth_verify", uid = "admin", mode = "password", challenge = ch.challenge,
      proof = krypto.hmacSha256(ph, ch.challenge) })
    local b = call({ op = "sc_enroll_begin", token = login.token, uid = "alice" })
    local sig = krypto.toHex(cp.signiere(proto.scEnrollNachricht(b.domain, "alice", b.nonce), karte.privat))
    local reg = call({ op = "user_set_smartcard", token = login.token, uid = "alice", nonce = b.nonce,
      pub = pub, signature = sig, pinVerifier = sc.pinVerifier("4321", pub, b.pinIter) })
    T.check("Karte fuer alice registriert", reg and reg.ok, reg and reg.err)

    -- Sperren ueber das Menue-Kommando simulieren: Sitzung abmelden
    local adMod = require("ad_client")
    adMod.logout()
    T.check("Abgelaufene Sitzung sperrt den Desktop", warteBis(function()
      return leser.modus() == "sign"
    end, 15))

    -- Smartcard am Sperrbildschirm durchziehen, dann PIN
    leser.durchziehen(karte)
    warte(2)
    tippe("4321")
    T.check("Smartcard-Login am Desktop", warteBis(function()
      local s = sitzung()
      return s and s.authMode == "smartcard" and s.user.uid == "alice"
    end, 15))

    -- Karte erneut durchziehen = sperren (kurz warten: Desktop laedt
    -- nach dem Login noch das Roaming-Profil)
    warte(3)
    -- Fremde Karte durchziehen sperrt nicht
    leser.durchziehen({ data = proto.scKartenDaten("ad.local", "bob"), privat = string.rep("x", 32) })
    warte(1)
    T.check("Fremde Karte sperrt nicht", sitzung() ~= nil)
    leser.durchziehen(karte)
    T.check("Karte erneut durchziehen sperrt", warteBis(function() return sitzung() == nil end, 10))

    -- Wieder per Smartcard anmelden, dann Leser abbauen -> sperren
    T.check("Sperrbildschirm wartet wieder auf Karte", warteBis(function() return leser.modus() == "sign" end, 15))
    leser.durchziehen(karte)
    warte(2)
    tippe("4321")
    T.check("Erneuter Smartcard-Login", warteBis(function() return sitzung() ~= nil end, 15))
    warte(3)
    cp.entferne(leserName)
    T.check("Leser entfernen sperrt", warteBis(function() return sitzung() == nil end, 10))

    -- Ohne Leser: nur Passwort
    warte(2)
    tippe("alice"); warte(0.5); tippe("alicepw")
    T.check("Passwort-Login ohne Leser", warteBis(function() return sitzung() ~= nil end, 15))

    -- ===== GPO-Lockdown: per ad_admin gesetzt, wirkt am Desktop =====
    -- Kontrolle: alice hat keinen Lockdown
    T.check("alice: Symbole Terminal und Dateien sichtbar", warteBis(function()
      return symbolZeile("Terminal") ~= nil and symbolZeile("Dateien") ~= nil
    end, 10), bildText())
    local menue = startmenue()
    T.check("alice: Startmenue mit Ausfuehren", menue:find("Ausfuehren...", 1, true) ~= nil, menue)
    T.check("alice: Dateien geoeffnet", oeffne("Dateien"), bildText())
    os.queueEvent("terminate")
    T.check("alice: Strg+T beendet das Programm im Fenster",
      warteBis(function() return bildText():find("Beendet", 1, true) ~= nil end, 5), bildText())
    T.check("alice: Fenster schliessen", schliesse("Dateien"), bildText())
    T.check("alice: Terminal geoeffnet", oeffne("Terminal"), bildText())

    -- ===== Sperren, waehrend ein Fenster auf den Fileserver wartet =====
    -- Der Fileserver antwortet nicht, ein Programm im Terminal haengt in
    -- einem /net-Zugriff. Sichern und Lock-Freigabe beim Sperren muessen
    -- trotzdem nach ihrem Zeitlimit aufgeben (frueher: Verklemmung, der
    -- Desktop blieb fuer immer stehen).
    local f = fs.open("/netwarte.lua", "w")
    f.write('print(fs.exists("/net/public/warte-' .. os.epoch("utc") .. '.txt"))')
    f.close()
    warte(1)
    local smbFrei = T.netzSperre(ip, "10.0.0.11")
    tippe("/netwarte.lua")
    warte(1)
    local dauer = sperren(30)
    smbFrei()
    T.check("Sperren haengt nicht, waehrend ein Fenster auf den Fileserver wartet",
      dauer ~= nil and dauer < 10, dauer and string.format("%.1f s", dauer) or bildText())

    -- Am Sperrbildschirm setzt ein Admin (eigene Sitzung im Hintergrund)
    -- per ad_admin eine Kiosk-GPO fuer bob
    adMod.logout()
    T.check("Sperrbildschirm erscheint", warteBis(function()
      return bildText():find("Desktop gesperrt", 1, true) ~= nil
    end, 10), bildText())
    local okAdmin = adMod.login("admin", "admin123")
    local erg, aus = T.mitAusgabe(function()
      return shell.run("/Apps/ad_admin.lua", "gpo", "set", "kiosk", "user:bob", "50",
        "lockdown.disableTerminate=true", "lockdown.disableRun=true", "lockdown.disableShell=true",
        "lockdown.disableLua=true", "lockdown.allowedApps=Dateien,Mail")
    end)
    local gpos = okAdmin and adMod.listGpos()
    local kiosk
    for _, g in ipairs(gpos and gpos.gpos or {}) do
      if g.id == "kiosk" then kiosk = g end
    end
    local ld = kiosk and kiosk.settings and kiosk.settings.lockdown or {}
    T.check("ad_admin gpo set: Kiosk-GPO am DC gespeichert",
      erg[2] == true and kiosk ~= nil and kiosk.target == "user:bob" and kiosk.priority == 50
      and ld.disableTerminate == true and ld.disableShell == true
      and type(ld.allowedApps) == "table" and ld.allowedApps[1] == "Dateien" and ld.allowedApps[2] == "Mail", aus)
    erg, aus = T.mitAusgabe(function() return shell.run("/Apps/ad_admin.lua", "gpo", "set", "kiosk", "lockdown.foo=1") end)
    T.check("ad_admin gpo set: unbekannte Einstellung abgelehnt", aus:find("Unbekannte Einstellung", 1, true) ~= nil, aus)
    erg, aus = T.mitAusgabe(function() return shell.run("/Apps/ad_admin.lua", "gpo") end)
    T.check("ad_admin gpo: Liste zeigt die Einstellungen",
      aus:find("[kiosk]", 1, true) ~= nil and aus:find("lockdown.allowedApps=Dateien,Mail", 1, true) ~= nil, aus)
    adMod.logout()

    -- bob meldet sich am gesperrten Desktop an
    tippe("bob"); warte(0.5); tippe("bobpw")
    T.check("bob: Anmeldung am gesperrten Desktop", warteBis(function()
      local s = sitzung()
      return s ~= nil and s.user.uid == "bob"
    end, 15))
    local s = sitzung()
    T.check("bob: Sitzung hat die Kiosk-GPO", s and s.gpo and s.gpo.lockdown and s.gpo.lockdown.disableTerminate == true)
    warteBis(function() return symbolZeile("Mail") ~= nil end, 10)
    T.check("Benutzerwechsel: Fenster von alice sind zu",
      fenster("Terminal") == nil and not taskleiste():find("Terminal", 1, true), bildText())
    T.check("bob: nur erlaubte Symbole (Dateien, Mail)",
      symbolZeile("Dateien") ~= nil and symbolZeile("Mail") ~= nil and symbolZeile("Terminal") == nil
      and symbolZeile("Lua") == nil and symbolZeile("AD-Admin") == nil, bildText())
    menue = startmenue()
    T.check("bob: kein Ausfuehren und kein Desktop beenden im Startmenue",
      menue:find("Sperren / Abmelden", 1, true) ~= nil and not menue:find("Ausfuehren", 1, true)
      and not menue:find("Desktop beenden", 1, true), menue)
    T.check("bob: Dateien geoeffnet", oeffne("Dateien"), bildText())
    os.queueEvent("terminate")
    warte(1.5)
    T.check("bob: Strg+T beendet das Programm nicht",
      not bildText():find("Beendet", 1, true) and fenster("Dateien") ~= nil, bildText())

    -- ===== Roaming-Profil (GPO roamingProfile) =====
    -- Speichern: sofort lokal und auf dem Fileserver
    schliesse("Dateien")
    T.check("Profil: Einstellungen ueber das Startmenue geoeffnet", menuePunkt("Einstellungen")
      and warteBis(function() return bildText():find("Hintergrundfarbe:", 1, true) ~= nil end, 5), bildText())
    waehleFarbe(LILA)
    T.check("Profil: Aenderung lokal gespeichert und hochgeladen", warteBis(function()
      local l = lokalesProfil("bob")
      return l.cfg and l.cfg.hintergrund == colors.purple and l.offen == false
    end, 10), textutils.serialize(lokalesProfil("bob")))
    local sp = serverProfil("bob")
    T.check("Profil: Fileserver hat die neue Farbe", serverWert(sp, "hintergrund") == colors.purple, textutils.serialize(sp))
    T.check("Profil: Desktop zeigt die neue Farbe", warteBis(function() return hintergrund(colors.purple) end, 5), bildText())

    -- Fileserver weg: Aenderung bleibt lokal als "offen" stehen
    smbFrei = T.netzSperre(ip, "10.0.0.11")
    waehleFarbe(HELLGRUEN)
    local zeigtNeu = warteBis(function() return hintergrund(colors.lime) end, 12)
    local l = lokalesProfil("bob")
    T.check("Profil: ohne Fileserver Aenderung lokal und als offen markiert",
      zeigtNeu and l.cfg and l.cfg.hintergrund == colors.lime and l.offen == true, textutils.serialize(l))
    smbFrei()
    -- Fileserver wieder da (hat noch lila); Sperren holt das Hochladen nach
    sp = nil
    warteBis(function() sp = serverProfil("bob"); return sp ~= nil end, 20)
    T.check("Profil: Fileserver hat noch den alten Stand", serverWert(sp, "hintergrund") == colors.purple, textutils.serialize(sp))
    dauer = sperren(20)
    l = lokalesProfil("bob")
    T.check("Profil: beim Sperren hochgeladen", dauer ~= nil and l.offen == false,
      (dauer and string.format("%.1f s ", dauer) or "") .. textutils.serialize(l))
    okAdmin = adMod.login("admin", "admin123")
    sp = okAdmin and serverProfil("bob")
    T.check("Profil: Fileserver hat nach dem Sperren die neue Farbe (als Admin gelesen)",
      serverWert(sp, "hintergrund") == colors.lime, textutils.serialize(sp))
    adMod.logout()

    -- Benutzerwechsel: alice bekommt nicht bobs Einstellungen. Danach bob
    -- ohne lokale Kopie: Profil kommt vom Fileserver.
    fs.delete("/.profile/bob.cfg")
    T.check("Profil: alice angemeldet", anmelden("alice", "alicepw"))
    T.check("Profil: alice hat die Einstellungen des Rechners, nicht die von bob",
      warteBis(function() return hintergrund(colors.cyan) end, 10) and zellen(colors.lime) < 100, bildText())
    sperren(20)
    T.check("Profil: bob wieder angemeldet", anmelden("bob", "bobpw"))
    T.check("Profil: bob bekommt sein Profil vom Fileserver", warteBis(function()
      return hintergrund(colors.lime)
    end, 10) and (lokalesProfil("bob").cfg or {}).hintergrund == colors.lime, bildText())

    -- Fileserver beim Sperren nicht erreichbar: Sperren nach Zeitlimit,
    -- Anmelden mit der lokalen Kopie
    smbFrei = T.netzSperre(ip, "10.0.0.11")
    dauer = sperren(30)
    T.check("Sperren ohne Fileserver: Sperrbildschirm nach Zeitlimit",
      dauer ~= nil and dauer < 10 and sitzung() == nil, dauer and string.format("%.1f s", dauer) or bildText())
    T.check("Anmelden ohne Fileserver", anmelden("bob", "bobpw"))
    T.check("Profil: ohne Fileserver gilt die lokale Kopie",
      warteBis(function() return hintergrund(colors.lime) end, 15), bildText())
    smbFrei()

    -- DC beim Sperren nicht erreichbar: sofort gesperrt, das Token
    -- widerruft ein Hintergrunddienst
    local dcFrei = T.netzSperre(ip, "10.0.0.10")
    dauer = sperren(20)
    T.check("Sperren ohne DC: sofort gesperrt", dauer ~= nil and dauer < 4 and sitzung() == nil,
      dauer and string.format("%.1f s", dauer) or bildText())
    dcFrei()
    -- Auch nach dem Sperren ueber das Menue muss der Sekundentakt weiterlaufen,
    -- wenn der Sperrdialog laenger als 1 s offen war
    warte(2)
    T.check("Nach dem DC-Ausfall wieder Anmeldung", anmelden("bob", "bobpw"))
    local uhr0 = taskleiste()
    T.check("Nach dem Sperren ueber das Menue laeuft die Uhr weiter",
      warteBis(function() return taskleiste() ~= uhr0 end, 5), uhr0)
    adMod.logout()
    T.check("Nach dem Sperren ueber das Menue sperrt ein Sitzungsende den Desktop",
      warteBis(function() return bildText():find("Desktop gesperrt", 1, true) ~= nil end, 10), bildText())

    -- ===== Roaming-Profil: Stand, nur Benutzerwerte, kaputte Kopien =====
    -- (Desktop ist gesperrt.) Serverprofil von bob als Admin lesen
    adMod.login("admin", "admin123")
    sp = serverProfil("bob")
    adMod.logout()
    local stand = type(sp) == "table" and tonumber(sp.stand) or nil
    T.check("Profil: Fileserver speichert Stand und nur Hintergrund und Uhr",
      stand ~= nil and stand > 0 and serverWert(sp, "hintergrund") == colors.lime
      and serverWert(sp, "programme") == nil, textutils.serialize(sp))

    -- Aeltere Aenderung offline (lokal offen) gegen neueren Stand am
    -- Server: Der Server gewinnt, die lokale Kopie wird ersetzt
    T.datei("/.profile/bob.cfg", { stand = (stand or 0) - 60000, offen = true,
      cfg = { hintergrund = colors.red, uhr = "spiel" } })
    T.check("Profil: bob angemeldet (aeltere offene Aenderung lokal)", anmelden("bob", "bobpw"))
    local zeigt = warteBis(function() return hintergrund(colors.lime) end, 10)
    l = lokalesProfil("bob")
    T.check("Profil: neuerer Stand vom Fileserver gewinnt gegen aeltere lokale Aenderung",
      zeigt and l.offen == false and (l.cfg or {}).hintergrund == colors.lime,
      textutils.serialize(l) .. " " .. bildText())

    -- Neuere Aenderung lokal: wird bei der Anmeldung hochgeladen. Fremde
    -- Schluessel (Programmliste) zaehlen nicht - alice hat keine Kiosk-GPO,
    -- ein fremdes Symbol waere bei ihr also sichtbar.
    sperren(20)
    T.datei("/.profile/alice.cfg", { stand = os.epoch("utc"), offen = true,
      cfg = { hintergrund = colors.red, uhr = "echt",
        programme = { { name = "Fremd", pfad = "/net/public/fremd.lua", farbe = colors.red } } } })
    T.check("Profil: alice angemeldet (neuere offene Aenderung lokal)", anmelden("alice", "alicepw"))
    zeigt = warteBis(function() return hintergrund(colors.red) end, 10)
    T.check("Profil: neuere lokale Aenderung gilt, fremde Programmliste nicht",
      zeigt and symbolZeile("Fremd") == nil and not startmenue():find("Fremd", 1, true), bildText())
    l = lokalesProfil("alice")
    T.check("Profil: neuere lokale Aenderung bei der Anmeldung hochgeladen", l.offen == false,
      textutils.serialize(l))
    sperren(20)
    adMod.login("admin", "admin123")
    sp = serverProfil("alice")
    adMod.logout()
    T.check("Profil: hochgeladen nur Hintergrund und Uhr",
      serverWert(sp, "hintergrund") == colors.red and serverWert(sp, "uhr") == "echt"
      and serverWert(sp, "programme") == nil, textutils.serialize(sp))

    -- Kaputte lokale Kopie (falscher Typ, Funktionswert), angeblich neuer
    -- und offen: Sie gilt nicht und ueberschreibt das Profil am Server nicht
    T.datei("/.profile/alice.cfg", "{ stand = " .. os.epoch("utc") .. ", offen = true, "
      .. "cfg = { hintergrund = \"x\", uhr = function() return \"echt\" end } }")
    T.check("Profil: alice angemeldet (kaputte lokale Kopie)", anmelden("alice", "alicepw"))
    zeigt = warteBis(function() return hintergrund(colors.red) end, 10)
    l = lokalesProfil("alice")
    T.check("Profil: kaputte lokale Kopie ignoriert - Profil vom Server gilt und ersetzt sie",
      zeigt and taskleiste():find("[alice]", 1, true) ~= nil and l.offen == false
      and (l.cfg or {}).hintergrund == colors.red, textutils.serialize(l) .. " " .. bildText())

    -- Lokale Kopie nicht schreibbar (hier ein Ordner an ihrer Stelle, wie
    -- bei voller Platte): Desktop laeuft weiter, das Profil kommt vom Server
    sperren(20)
    fs.delete("/.profile/bob.cfg")
    fs.makeDir("/.profile/bob.cfg")
    T.check("Profil: bob angemeldet (lokale Kopie nicht schreibbar)", anmelden("bob", "bobpw"))
    zeigt = warteBis(function() return hintergrund(colors.lime) end, 10)
    T.check("Profil: lokale Kopie nicht schreibbar - Desktop laeuft mit dem Profil vom Server",
      zeigt and taskleiste():find("[bob]", 1, true) ~= nil, bildText())
    fs.delete("/.profile/bob.cfg")

    -- ===== Fehler beim Start: Die Sitzung darf nicht in der Shell bleiben =====
    -- alice beendet den Desktop (letzter Eintrag im Startmenue), der Test
    -- startet ihn neu. Dort scheitert nach der ersten Anmeldung die
    -- GPO-Anwendung (Suchpfad nicht setzbar): Der Desktop endet - vorher muss
    -- er abmelden, sonst stuende die Shell mit Token und Erneuerungs-Geheimnis
    -- von alice da.
    sperren(20)
    T.check("Start-Fehler: alice angemeldet", anmelden("alice", "alicepw"))
    local setPath = shell.setPath
    shell.setPath = function() error("Testfehler: Suchpfad", 0) end
    erlaubteEnden = 2
    klick(2, H)
    warteBis(function() return bildText():find("Sperren / Abmelden", 1, true) ~= nil end, 5)
    taste(keys.up)
    taste(keys.enter)
    T.check("Start-Fehler: Desktop beendet und neu gestartet", warteBis(function()
      return desktopEnden == 1 and sitzung() == nil and bildText():find("Enterprise Login", 1, true) ~= nil
    end, 20), bildText())
    tippe("alice"); warte(0.5); tippe("alicepw")
    local ende = warteBis(function() return desktopEnden == 2 end, 20)
    T.check("Start-Fehler: Desktop endet mit Fehlermeldung, Sitzung ist beendet",
      ende and sitzung() == nil and bildText():find("Desktop-Fehler", 1, true) ~= nil, bildText())
    shell.setPath = setPath
  end)
  warte(3600)
end)
