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
  end)
  warte(3600)
end)
