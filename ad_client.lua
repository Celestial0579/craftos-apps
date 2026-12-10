-- ad_client.lua - Client-Bibliothek fuer AD-Authentifizierung, SSO-Tokens & GPOs
--
-- Teilt die aktive Sitzung ueber _G.__ad_session zwischen Desktop und Fenstern.

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local ip = require("ipstack")
local krypto = require("ent_krypto")
local proto = require("ent_proto")

local A = {}
local CFG_PATH = "/etc/ad.cfg"

function A.ladeCfg()
  return proto.ladeCfg(CFG_PATH, {
    domain = "ad.local",
    dcHost = "dc.ad.local",
    dcPort = 389,
  })
end

function A.istKonfiguriert()
  return fs.exists(CFG_PATH)
end

local function dcZiel()
  local cfg = A.ladeCfg()
  return proto.resolveService(ip, "_ldap._tcp." .. cfg.domain, cfg.dcHost, cfg.dcPort)
end

local function dcCall(req, timeout)
  local host, port = dcZiel()
  return proto.rpcCall(ip, host, port, req, timeout)
end

function A.getSession()
  local s = _G.__ad_session
  if not s then return nil end
  if s.expiresAt and os.epoch("utc") > s.expiresAt then
    _G.__ad_session = nil
    return nil
  end
  return s
end

function A.isLoggedIn() return A.getSession() ~= nil end

function A.getToken()
  local s = A.getSession()
  return s and s.token or nil
end

function A.getGPO()
  local s = A.getSession()
  return s and s.gpo or {}
end

function A.isAdmin()
  local s = A.getSession()
  if not s or not s.user then return false end
  for _, g in ipairs(s.user.groups or {}) do
    if g == "Domain Admins" then return true end
  end
  return false
end

-- Neue Sitzung aus der Antwort von auth_verify. "seit" = Beginn der
-- aktuellen Laufzeit (fuer die Erneuerung bei 80 %), "sitzungBis" = Ende
-- der Sitzung trotz Erneuerung (Hoechstdauer am DC, nil = unbegrenzt).
local function neueSitzung(resp, authMode, extra)
  local s = {
    token = resp.token,
    expiresAt = resp.expiresAt,
    renewSecret = resp.renewSecret,
    sitzungBis = resp.sitzungBis,
    seit = os.epoch("utc"),
    user = resp.user,
    gpo = resp.gpo or {},
    authMode = authMode,
  }
  for k, v in pairs(extra or {}) do s[k] = v end
  _G.__ad_session = s
  return s
end

local function doAuth(uid, mode, extra, calcProof)
  uid = tostring(uid or ""):lower()
  if uid == "" then return nil, "Benutzername fehlt" end
  local cid = os.getComputerID()
  local chResp, chErr = dcCall({
    op = "auth_challenge",
    uid = uid,
    computerId = cid,
  }, 10)
  if not chResp then return nil, chErr end
  if not chResp.ok then return nil, chResp.err or "Challenge fehlgeschlagen" end

  local proof = calcProof(chResp)
  local req = {
    op = "auth_verify",
    uid = uid,
    computerId = cid,
    mode = mode,
    challenge = chResp.challenge,
    proof = proof,
  }
  if extra then
    for k, v in pairs(extra) do req[k] = v end
  end

  local vResp, vErr = dcCall(req, 12)
  if not vResp then return nil, vErr end
  if not vResp.ok then return nil, vResp.err or "Anmeldung fehlgeschlagen" end
  return vResp
end

function A.login(uid, password)
  local resp, err = doAuth(uid, "password", nil, function(ch)
    local passHash = krypto.kdf(password, ch.salt, ch.iter)
    return krypto.hmacSha256(passHash, ch.challenge)
  end)
  if not resp then return false, err end
  return true, neueSitzung(resp, "password")
end

-- Smartcard-Anmeldung (NFC). Zweistufig, damit die Oberflaeche zwischen
-- "Karte durchziehen" und "PIN eingeben" eigene Masken zeigen kann:
--   local ch = A.scChallenge()
--   local sig, pub = smartcard.signiere(proto.scLoginNachricht(ch.domain, ch.challenge))
--   A.scVerify(ch, sig, pub, pin)
function A.scChallenge()
  local resp, err = dcCall({ op = "sc_challenge", computerId = os.getComputerID() }, 10)
  if not resp then return nil, err end
  if not resp.ok then return nil, resp.err or "Challenge fehlgeschlagen" end
  return resp
end

local function scVerifyRoh(ch, sigHex, pubHex, pin)
  local sc = require("smartcard")
  local resp, err = dcCall({
    op = "auth_verify",
    mode = "smartcard",
    computerId = os.getComputerID(),
    challenge = ch.challenge,
    pub = pubHex,
    signature = sigHex,
    pinProof = sc.pinProof(pin, pubHex, ch.pinIter, ch.challenge),
  }, 12)
  if not resp then return nil, err end
  if not resp.ok then return nil, resp.err or "Anmeldung fehlgeschlagen", resp.code end
  return resp
end

function A.scVerify(ch, sigHex, pubHex, pin, leserName)
  local resp, err, code = scVerifyRoh(ch, sigHex, pubHex, pin)
  if not resp then return false, err, code end
  return true, neueSitzung(resp, "smartcard", { cardPub = pubHex, reader = leserName })
end

-- UAC mit Smartcard: prueft, ohne die aktive Sitzung zu ersetzen
function A.scPruefen(ch, sigHex, pubHex, pin)
  local resp, err, code = scVerifyRoh(ch, sigHex, pubHex, pin)
  if not resp then return false, err, code end
  pcall(dcCall, { op = "token_revoke", token = resp.token }, 5)
  return true, resp.user
end

-- Headless Service-Login fuer Turtles (z. B. /etc/ad_machine.key)
function A.loginService(keyPath)
  keyPath = keyPath or "/etc/ad_machine.key"
  if not fs.exists(keyPath) then return false, "Key-Datei fehlt: " .. keyPath end
  local f = fs.open(keyPath, "r")
  local kd = textutils.unserialize(f.readAll() or "")
  f.close()
  if type(kd) ~= "table" or not kd.uid or not kd.passHash then
    return false, "Ungueltige Key-Datei"
  end
  local resp, err = doAuth(kd.uid, "service", nil, function(ch)
    return krypto.hmacSha256(kd.passHash, ch.challenge)
  end)
  if not resp then return false, err end
  return true, neueSitzung(resp, "service")
end

-- UAC / Sudo-Pruefung ohne bestehende Session zu ueberschreiben
function A.verifyPassword(uid, password)
  local resp, err = doAuth(uid, "password", nil, function(ch)
    local passHash = krypto.kdf(password, ch.salt, ch.iter)
    return krypto.hmacSha256(passHash, ch.challenge)
  end)
  if not resp then return false, err end
  -- Nur Pruefung: das dabei ausgestellte Token sofort wieder verwerfen
  pcall(dcCall, { op = "token_revoke", token = resp.token }, 5)
  return true, resp.user
end


-- Nur lokal abmelden (sofort, ohne Netz) und die bisherige Sitzung
-- zurueckgeben. Das Token widerruft der Aufrufer danach mit A.widerrufen -
-- z. B. im Hintergrund, damit ein nicht erreichbarer DC nichts aufhaelt.
function A.abmeldenLokal()
  local s = _G.__ad_session
  _G.__ad_session = nil
  return s
end

function A.widerrufen(token, timeout)
  if type(token) ~= "string" then return false end
  local ok, resp = pcall(dcCall, { op = "token_revoke", token = token }, timeout or 5)
  return ok and type(resp) == "table" and resp.ok == true
end

function A.logout()
  local s = A.abmeldenLokal()
  if s and s.token then A.widerrufen(s.token) end
end

-- ================= Token-Erneuerung =================
-- Faellig bei 80 % der Laufzeit (nur Sitzungen mit Erneuerungs-Geheimnis,
-- das der DC nur ueber TLS ausgibt, und nur bis zur Hoechstdauer)
function A.erneuerungFaellig(s)
  s = s or A.getSession()
  if not s or not s.renewSecret or not s.expiresAt then return false end
  if s.sitzungBis and s.expiresAt >= s.sitzungBis then return false end
  local seit = s.seit or os.epoch("utc")
  return os.epoch("utc") >= seit + (s.expiresAt - seit) * 0.8
end

-- Verlaengert die laufende Sitzung am DC (gleiches Token, neue Ablaufzeit;
-- Benutzerdaten und GPO kommen frisch mit). Rueckgabe: ok, fehler, code
function A.erneuern()
  local s = A.getSession()
  if not s then return false, "Nicht angemeldet" end
  if not s.renewSecret then return false, "Sitzung ohne Erneuerungs-Geheimnis" end
  local ch, err = dcCall({ op = "token_renew_challenge", token = s.token }, 10)
  if not ch then return false, err end
  if not ch.ok then return false, ch.err or "Erneuerung abgelehnt", ch.code end
  local resp, err2 = dcCall({
    op = "token_renew",
    token = s.token,
    computerId = os.getComputerID(),
    challenge = ch.challenge,
    proof = krypto.hmacSha256(s.renewSecret, proto.renewNachricht(ch.challenge)),
  }, 10)
  if not resp then return false, err2 end
  if not resp.ok then return false, resp.err or "Erneuerung abgelehnt", resp.code end
  -- Inzwischen abgemeldet oder anderer Benutzer: nichts uebernehmen
  if _G.__ad_session ~= s then return false, "Sitzung hat gewechselt" end
  s.expiresAt = resp.expiresAt
  s.sitzungBis = resp.sitzungBis or s.sitzungBis
  s.seit = os.epoch("utc")
  s.user = resp.user or s.user
  s.gpo = resp.gpo or s.gpo
  os.queueEvent("ad_sitzung_erneuert")
  return true, s
end

-- Hintergrunddienst (z. B. im Desktop): erneuert die Sitzung bei 80 % der
-- Laufzeit. Ist der DC nicht erreichbar, wird bis zum Ablauf mehrmals neu
-- versucht. Lehnt der DC ab (Konto deaktiviert, Token widerrufen, Passwort
-- geaendert, Karte gesperrt, Hoechstdauer erreicht), bleibt es dabei: Die
-- Sitzung laeuft dann normal ab.
function A.daemon()
  while true do
    local s = A.getSession()
    local pause = 1
    if s and not s.erneuerungAbgelehnt and A.erneuerungFaellig(s) then
      local ok, err, code = A.erneuern()
      if not ok and _G.__ad_session == s then
        if code == "ERR_AUTH" or code == "ERR_LOCKED" or code == "ERR_FORBIDDEN" then
          s.erneuerungAbgelehnt = err or true
        else
          pause = math.max(1, math.min(30, (s.expiresAt - os.epoch("utc")) / 4000))
        end
      end
    end
    sleep(pause)
  end
end

-- ================= Admin-Operationen =================
local function adminCall(req)
  local tok = A.getToken()
  if not tok then return nil, "Nicht angemeldet" end
  req.token = tok
  local resp, err = dcCall(req, 15)
  if not resp then return nil, err end
  if not resp.ok then return nil, resp.err or "Fehler" end
  return resp
end

function A.search(filter)
  return adminCall({ op = "ldap_search", filter = filter or "" })
end

function A.upsertUser(userTbl)
  return adminCall({ op = "ldap_upsert_user", user = userTbl })
end

function A.deleteUser(uid)
  return adminCall({ op = "ldap_delete_user", uid = uid })
end

-- Ausstellen in zwei Schritten: Nonce holen, Karte unterschreiben lassen,
-- dann oeffentlichen Schluessel + PIN-Verifier registrieren.
function A.scEnrollBegin(uid)
  return adminCall({ op = "sc_enroll_begin", uid = uid })
end

function A.setSmartcard(uid, nonce, pubHex, sigHex, pinVerifier)
  return adminCall({
    op = "user_set_smartcard", uid = uid, nonce = nonce,
    pub = pubHex, signature = sigHex, pinVerifier = pinVerifier,
  })
end

function A.unlockSmartcard(uid)
  return adminCall({ op = "user_set_smartcard", uid = uid, unlockOnly = true })
end

function A.removeSmartcard(uid)
  return adminCall({ op = "user_set_smartcard", uid = uid, remove = true })
end

function A.listGpos()
  return adminCall({ op = "gpo_list" })
end

function A.setGpo(policy)
  return adminCall({ op = "gpo_set", policy = policy })
end

function A.deleteGpo(gpoId)
  return adminCall({ op = "gpo_delete", gpoId = gpoId })
end

return A
