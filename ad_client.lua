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
  _G.__ad_session = {
    token = resp.token,
    expiresAt = resp.expiresAt,
    user = resp.user,
    gpo = resp.gpo or {},
    authMode = "password",
  }
  return true, _G.__ad_session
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
  _G.__ad_session = {
    token = resp.token,
    expiresAt = resp.expiresAt,
    user = resp.user,
    gpo = resp.gpo or {},
    authMode = "smartcard",
    cardPub = pubHex,
    reader = leserName,
  }
  return true, _G.__ad_session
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
  _G.__ad_session = {
    token = resp.token,
    expiresAt = resp.expiresAt,
    user = resp.user,
    gpo = resp.gpo or {},
    authMode = "service",
  }
  return true, _G.__ad_session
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


function A.logout()
  local s = _G.__ad_session
  _G.__ad_session = nil
  if s and s.token then
    pcall(dcCall, { op = "token_revoke", token = s.token }, 5)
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
