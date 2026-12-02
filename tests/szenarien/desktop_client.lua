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

-- Desktop mit Accelerator/Leser-Attrappen; Ausstellen erledigt der Test selbst
-- am DC, deshalb hier eine bereits beschriebene Karte mit bekanntem Schluessel.
local karte = {}

parallel.waitForAny(function()
  shell.run("/Apps/desktop.lua")
  T.check("Desktop laeuft weiter", false, "desktop.lua hat sich beendet")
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
    warte(3)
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

    -- Sperren; am Sperrbildschirm setzt ein Admin (eigene Sitzung im
    -- Hintergrund) per ad_admin eine Kiosk-GPO fuer bob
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
  end)
  warte(3600)
end)
