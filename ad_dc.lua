-- ad_dc.lua - Domain Controller (LDAP-Verzeichnis, Challenge-Response, SSO, GPOs)
--
--   ad_dc [port]
--
-- Konfiguration: /etc/ad_dc.cfg
-- Datenbank:     /var/ad/db.dat
-- Lauscht standardmaessig auf TCP-Port 389 und registriert dc.ad.local + _ldap._tcp.ad.local.

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local ip = require("ipstack")
local krypto = require("ent_krypto")
local proto = require("ent_proto")

local args = { ... }
local CFG_PATH = "/etc/ad_dc.cfg"
local DB_PATH  = "/var/ad/db.dat"

local cfg = proto.ladeCfg(CFG_PATH, {
  domain = "ad.local",
  host = "dc.ad.local",
  port = tonumber(args[1]) or 389,
  tokenTtl = 3600,
  -- Hoechstdauer einer Sitzung trotz Erneuerung (Stunden, 0 = unbegrenzt)
  maxSitzungStunden = 12,
  -- Erneuerungs-Geheimnis auch ohne TLS ausgeben (abhoerbar, siehe PROTOCOL.md)
  erneuerungOhneTls = false,
  iter = 200,
  serviceSecret = "",
  maxSmartcardFails = 5,
  maxPasswordFails = 5,
  pinIter = 400,
})
if not fs.exists(CFG_PATH) then proto.speichereCfg(CFG_PATH, cfg) end

local function nowMs() return os.epoch("utc") end

-- ================= Datenbank =================
local db
local function speichereDb()
  local dir = fs.getDir(DB_PATH)
  if dir ~= "" and not fs.exists(dir) then fs.makeDir(dir) end
  local f = fs.open(DB_PATH, "w")
  f.write(textutils.serialize(db))
  f.close()
end

local function ladeOderInitDb()
  if fs.exists(DB_PATH) then
    local f = fs.open(DB_PATH, "r")
    local t = textutils.unserialize(f.readAll() or "")
    f.close()
    if type(t) == "table" and t.users then return t end
  end
  local initPass = krypto.randomHex(6)
  local salt = krypto.randomHex(8)
  local passHash = krypto.kdf(initPass, salt, cfg.iter)
  db = {
    dcSecret = krypto.randomHex(32),
    users = {
      admin = {
        uid = "admin",
        dn = "CN=admin,OU=Users,DC=ad,DC=local",
        displayName = "Administrator",
        salt = salt,
        iter = cfg.iter,
        passHash = passHash,
        groups = { "Domain Admins", "Domain Users" },
        disabled = false,
        smartcard = nil,
      },
    },
    computers = {},
    groups = {
      ["Domain Admins"] = { cn = "Domain Admins", dn = "CN=Domain Admins,OU=Groups,DC=ad,DC=local", members = { "admin" } },
      ["Domain Users"]  = { cn = "Domain Users",  dn = "CN=Domain Users,OU=Groups,DC=ad,DC=local",  members = { "admin" } },
      ["Turtles"]       = { cn = "Turtles",       dn = "CN=Turtles,OU=Groups,DC=ad,DC=local",       members = {} },
    },
    gpos = {
      {
        id = "default_domain",
        name = "Default Domain Policy",
        target = "all",
        priority = 10,
        settings = {
          netDrives = {
            { share = "public", label = "Public" },
            { share = "profiles", label = "Home" },
          },
          pathExtra = { "/net/apps" },
          roamingProfile = true,
          lockdown = {
            disableTerminate = false,
            disableRun = false,
            disableLua = false,
            disableShell = false,
            allowedApps = nil,
          },
        },
      },
    },
  }
  speichereDb()
  print("Neue AD-Datenbank angelegt.")
  print("Initial-Admin: Benutzer = admin | Passwort = " .. initPass)
  return db
end

db = ladeOderInitDb()

-- Alte Floppy-Smartcards (ohne oeffentlichen Schluessel) sind nicht mehr gueltig
do
  local geaendert = false
  for _, u in pairs(db.users) do
    if type(u.smartcard) == "table" and not u.smartcard.pub then
      u.smartcard = nil
      geaendert = true
      print("Alte Floppy-Smartcard entfernt: " .. tostring(u.uid))
    end
  end
  if geaendert then speichereDb() end
end

-- ================= Laufzeit-Zustand =================
local challenges = {} -- challenge -> { uid | zweck, computerId, expiresAt }
local tokens = {}     -- token -> { uid, groups, computerId, expiresAt }
local pwFehler = {}   -- uid -> { n, bis } (Bremse gegen Passwort-Raten)

local function bereinigeLaufzeit()
  local t = nowMs()
  for k, c in pairs(challenges) do
    if t > c.expiresAt then challenges[k] = nil end
  end
  for k, tok in pairs(tokens) do
    if t > tok.expiresAt then tokens[k] = nil end
  end
  for k, f in pairs(pwFehler) do
    if t > (f.bis or 0) + 3600000 then pwFehler[k] = nil end
  end
end

-- Nach maxPasswordFails Fehlversuchen wird das Konto voruebergehend
-- gebremst: 30 s, dann jeweils doppelt so lange, hoechstens 15 min.
local function pwGesperrt(uid)
  local f = pwFehler[uid]
  return f and f.bis and nowMs() < f.bis
end

local function pwFehlschlag(uid)
  local f = pwFehler[uid] or { n = 0 }
  f.n = f.n + 1
  local grenze = cfg.maxPasswordFails or 5
  if f.n >= grenze then
    f.bis = nowMs() + math.min(30000 * 2 ^ (f.n - grenze), 900000)
  end
  pwFehler[uid] = f
end

-- Ed25519-Pruefung ueber den Cryptographic Accelerator
local function pruefeSignatur(nachricht, sigHex, pubHex)
  if not krypto.istHex(sigHex, 128) or not krypto.istHex(pubHex, 64) then return false end
  local acc = krypto.beschleuniger()
  if not acc then return nil, "DC hat keinen Cryptographic Accelerator" end
  local ok, res = pcall(acc.verify, nachricht, krypto.fromHex(sigHex), krypto.fromHex(pubHex))
  return ok and res == true
end

local function userMitKarte(pubHex)
  for _, u in pairs(db.users) do
    if u.smartcard and u.smartcard.pub == pubHex then return u end
  end
end

-- Gleichbleibendes Pseudo-Salt fuer unbekannte Benutzer (gegen Ausprobieren,
-- welche Namen es gibt: ein echtes Salt aendert sich auch nicht)
local function dummySalt(uid)
  return krypto.hmacSha256(db.dcSecret, "dummy-salt:" .. uid):sub(1, 16)
end

local function istInGruppe(user, gruppe)
  for _, g in ipairs(user.groups or {}) do
    if g == gruppe then return true end
  end
  return false
end

local function istAdmin(user)
  return user and istInGruppe(user, "Domain Admins")
end

-- Ende der Sitzung (epoch-ms) fuer eine Anmeldung zum Zeitpunkt loginAt;
-- nil = unbegrenzt
local function sitzungsGrenze(loginAt)
  local h = tonumber(cfg.maxSitzungStunden) or 0
  if h <= 0 or not loginAt then return nil end
  return loginAt + math.floor(h * 3600000)
end

-- Alle Tokens eines Kontos verwerfen (ausser `ausser`, z. B. dem Token,
-- mit dem ein Benutzer gerade sein eigenes Passwort aendert)
local function verwirfTokens(uid, ausser)
  for k, tok in pairs(tokens) do
    if tok.uid == uid and k ~= ausser then tokens[k] = nil end
  end
end

local function validiereToken(tokenStr)
  if type(tokenStr) ~= "string" or tokenStr == "" then return nil end
  local t = tokens[tokenStr]
  if not t then return nil end
  if nowMs() > t.expiresAt then tokens[tokenStr] = nil; return nil end
  local u = db.users[t.uid]
  if not u or u.disabled then return nil end
  return t, u
end

local function mergeTabelle(ziel, quelle)
  for k, v in pairs(quelle) do
    if type(v) == "table" and type(ziel[k]) == "table" and #v == 0 and #ziel[k] == 0 then
      mergeTabelle(ziel[k], v)
    else
      ziel[k] = v
    end
  end
end

local function effektiveGpo(user, computerId)
  local passend = {}
  for _, gpo in ipairs(db.gpos or {}) do
    local t = gpo.target or "all"
    local ok = false
    if t == "all" then ok = true
    elseif user and t == ("user:" .. user.uid) then ok = true
    elseif computerId and t == ("computer:" .. tostring(computerId)) then ok = true
    elseif user and t:sub(1, 6) == "group:" and istInGruppe(user, t:sub(7)) then ok = true
    end
    if ok then passend[#passend + 1] = gpo end
  end
  table.sort(passend, function(a, b) return (a.priority or 100) < (b.priority or 100) end)
  local res = { netDrives = {}, pathExtra = {}, roamingProfile = false, lockdown = {} }
  for _, gpo in ipairs(passend) do
    if type(gpo.settings) == "table" then mergeTabelle(res, gpo.settings) end
  end
  return res
end

local function sichererUser(u)
  return {
    uid = u.uid,
    dn = u.dn,
    displayName = u.displayName,
    groups = u.groups,
    disabled = u.disabled,
    isService = u.isService or false,
    smartcard = u.smartcard and {
      fingerprint = tostring(u.smartcard.pub):sub(1, 16),
      enabled = u.smartcard.enabled,
      fails = u.smartcard.fails or 0,
    } or nil,
  }
end

-- ================= Request-Handler =================
-- verschluesselt = Anfrage kam ueber TLS
local function verarbeite(req, clientIp, verschluesselt)
  local id = req.id
  local op = req.op
  if type(op) ~= "string" then
    return proto.errResp(id, "ERR_BAD_REQUEST", "Fehlendes Feld 'op'")
  end

  if op == "auth_challenge" then
    local uid = type(req.uid) == "string" and req.uid:lower() or ""
    local u = db.users[uid]
    local ch = krypto.randomHex(16)
    challenges[ch] = { uid = uid, computerId = req.computerId, expiresAt = nowMs() + 30000 }
    if not u or u.disabled then
      -- Gleiche Antwort wie bei echten Konten (gegen Ausprobieren von Namen)
      return proto.okResp(id, {
        challenge = ch,
        salt = dummySalt(uid),
        iter = cfg.iter,
        smartcardAllowed = false,
      })
    end
    return proto.okResp(id, {
      challenge = ch,
      salt = u.salt,
      iter = u.iter or cfg.iter,
      smartcardAllowed = (u.smartcard ~= nil and u.smartcard.enabled == true),
    })

  elseif op == "sc_challenge" then
    -- Challenge fuer Smartcard-Login (Benutzer ergibt sich aus der Karte)
    local ch = krypto.randomHex(16)
    challenges[ch] = { zweck = "sc", computerId = req.computerId, expiresAt = nowMs() + 60000 }
    return proto.okResp(id, { challenge = ch, domain = cfg.domain, pinIter = cfg.pinIter or 400 })

  elseif op == "auth_verify" then
    local mode = req.mode or "password"
    local ch = type(req.challenge) == "string" and challenges[req.challenge] or nil
    challenges[req.challenge or ""] = nil -- Einmalverwendung
    if not ch or nowMs() > ch.expiresAt then
      return proto.errResp(id, "ERR_AUTH", "Challenge ungueltig oder abgelaufen")
    end

    local u
    if mode == "password" or mode == "service" then
      local uid = type(req.uid) == "string" and req.uid:lower() or ""
      if ch.zweck or ch.uid ~= uid then
        return proto.errResp(id, "ERR_AUTH", "Challenge ungueltig oder abgelaufen")
      end
      if pwGesperrt(uid) then
        return proto.errResp(id, "ERR_LOCKED", "Zu viele Fehlversuche, bitte spaeter erneut")
      end
      u = db.users[uid]
      if not u or u.disabled then
        pwFehlschlag(uid)
        return proto.errResp(id, "ERR_AUTH", "Anmeldedaten ungueltig")
      end
      if not krypto.constEq(krypto.hmacSha256(u.passHash, req.challenge), req.proof) then
        pwFehlschlag(uid)
        return proto.errResp(id, "ERR_AUTH", "Anmeldedaten ungueltig")
      end
      pwFehler[uid] = nil

    elseif mode == "smartcard" then
      if ch.zweck ~= "sc" then
        return proto.errResp(id, "ERR_AUTH", "Challenge ungueltig oder abgelaufen")
      end
      local pub = type(req.pub) == "string" and req.pub:lower() or ""
      u = userMitKarte(pub)
      if not u or u.disabled then
        return proto.errResp(id, "ERR_AUTH", "Karte ist keinem Konto zugeordnet")
      end
      local sc = u.smartcard
      if not sc.enabled then
        return proto.errResp(id, "ERR_LOCKED", "Smartcard gesperrt - Administrator kontaktieren")
      end
      -- 1. Besitz: Unterschrift der Karte ueber genau diese Challenge
      local sigOk, sigErr = pruefeSignatur(proto.scLoginNachricht(cfg.domain, req.challenge), req.signature, pub)
      if sigOk == nil then return proto.errResp(id, "ERR_INTERNAL", sigErr) end
      if not sigOk then
        return proto.errResp(id, "ERR_AUTH", "Unterschrift der Karte ungueltig")
      end
      -- 2. Wissen: PIN, geprueft hier am DC (Sperre greift wirklich)
      local erwartet = krypto.hmacSha256(sc.pinVerifier, "ad-pin-proof:" .. req.challenge)
      if not krypto.constEq(erwartet, req.pinProof) then
        sc.fails = (sc.fails or 0) + 1
        local gesperrt = sc.fails >= (cfg.maxSmartcardFails or 5)
        if gesperrt then sc.enabled = false end
        speichereDb()
        return proto.errResp(id, gesperrt and "ERR_LOCKED" or "ERR_AUTH",
          gesperrt and "Smartcard wegen Fehlversuchen gesperrt" or "Falsche PIN")
      end
      if (sc.fails or 0) > 0 then sc.fails = 0; speichereDb() end
    else
      return proto.errResp(id, "ERR_BAD_REQUEST", "Unbekannter Auth-Modus")
    end
    local uid = u.uid

    -- Computer-Objekt mitfuehren
    if req.computerId then
      local cid = tostring(req.computerId)
      db.computers[cid] = {
        cn = "PC-" .. cid,
        dn = "CN=PC-" .. cid .. ",OU=Computers,DC=ad,DC=local",
        computerId = tonumber(req.computerId),
        ip = clientIp,
        lastSeen = nowMs(),
      }
      speichereDb()
    end

    local jetzt = nowMs()
    local tokStr = krypto.randomHex(24) .. "." .. krypto.hmacSha256(db.dcSecret, uid .. ":" .. tostring(jetzt)):sub(1, 16)
    local grenze = sitzungsGrenze(jetzt)
    local expiresAt = jetzt + (cfg.tokenTtl or 3600) * 1000
    if grenze and expiresAt > grenze then expiresAt = grenze end
    -- Erneuerungs-Geheimnis: nur der anmeldende Rechner bekommt es. Dienste
    -- (SMB, AI) sehen nur das Token und koennen es deshalb nicht verlaengern.
    -- Ohne TLS nur, wenn der Admin es erlaubt: Ein Mithoerer koennte die
    -- Sitzung sonst bis zur Hoechstdauer selbst verlaengern.
    local renewSecret
    if verschluesselt or cfg.erneuerungOhneTls == true then renewSecret = krypto.randomHex(32) end
    tokens[tokStr] = {
      uid = uid,
      groups = u.groups,
      computerId = req.computerId,
      expiresAt = expiresAt,
      loginAt = jetzt,
      ip = clientIp,
      authMode = mode,
      cardPub = (mode == "smartcard") and u.smartcard.pub or nil,
      renewSecret = renewSecret,
    }
    return proto.okResp(id, {
      token = tokStr,
      expiresAt = expiresAt,
      renewSecret = renewSecret,
      sitzungBis = grenze,
      user = sichererUser(u),
      gpo = effektiveGpo(u, req.computerId),
    })

  elseif op == "token_introspect" then
    if cfg.serviceSecret and cfg.serviceSecret ~= "" then
      if not krypto.constEq(cfg.serviceSecret, tostring(req.serviceSecret or "")) then
        return proto.errResp(id, "ERR_FORBIDDEN", "Ungueltiges Service-Secret")
      end
    end
    local t, u = validiereToken(req.token)
    if not t then
      return proto.okResp(id, { valid = false })
    end
    return proto.okResp(id, {
      valid = true,
      uid = u.uid,
      groups = u.groups,
      computerId = t.computerId,
      expiresAt = t.expiresAt,
    })

  elseif op == "token_revoke" then
    if type(req.token) == "string" then tokens[req.token] = nil end
    return proto.okResp(id)

  elseif op == "token_renew_challenge" then
    -- Erneuerung, Schritt 1: Einmal-Challenge fuer genau dieses Token
    local t = validiereToken(req.token)
    if not t or not t.renewSecret then
      return proto.errResp(id, "ERR_AUTH", "Token ungueltig oder abgelaufen")
    end
    local ch = krypto.randomHex(16)
    challenges[ch] = { zweck = "renew", token = req.token, expiresAt = nowMs() + 30000 }
    return proto.okResp(id, { challenge = ch })

  elseif op == "token_renew" then
    -- Erneuerung, Schritt 2: Nachweis mit dem Erneuerungs-Geheimnis
    local ch = type(req.challenge) == "string" and challenges[req.challenge] or nil
    challenges[req.challenge or ""] = nil -- Einmalverwendung
    if not ch or ch.zweck ~= "renew" or ch.token ~= req.token or nowMs() > ch.expiresAt then
      return proto.errResp(id, "ERR_AUTH", "Challenge ungueltig oder abgelaufen")
    end
    -- Token muss noch gelten, das Konto existieren und aktiv sein
    local t, u = validiereToken(req.token)
    if not t or not t.renewSecret then
      return proto.errResp(id, "ERR_AUTH", "Token ungueltig oder abgelaufen")
    end
    -- Nur der Rechner, der sich angemeldet hat
    if t.ip ~= clientIp or tostring(t.computerId) ~= tostring(req.computerId) then
      return proto.errResp(id, "ERR_AUTH", "Erneuerung nur vom angemeldeten Rechner")
    end
    if not krypto.constEq(krypto.hmacSha256(t.renewSecret, proto.renewNachricht(req.challenge)), req.proof) then
      return proto.errResp(id, "ERR_AUTH", "Nachweis ungueltig")
    end
    -- Smartcard-Sitzung: die Karte muss noch zum Konto gehoeren und frei sein
    if t.authMode == "smartcard" then
      local sc = u.smartcard
      if not sc or sc.pub ~= t.cardPub or not sc.enabled then
        return proto.errResp(id, "ERR_LOCKED", "Smartcard gesperrt oder widerrufen")
      end
    end
    -- Hoechstdauer: hoechstens bis loginAt + maxSitzungStunden verlaengern
    local grenze = sitzungsGrenze(t.loginAt)
    if grenze and t.expiresAt >= grenze then
      return proto.errResp(id, "ERR_AUTH", "Hoechstdauer der Sitzung erreicht - bitte neu anmelden")
    end
    local neu = nowMs() + (cfg.tokenTtl or 3600) * 1000
    if grenze and neu > grenze then neu = grenze end
    t.expiresAt = neu
    t.groups = u.groups
    return proto.okResp(id, {
      expiresAt = t.expiresAt,
      sitzungBis = grenze,
      user = sichererUser(u),
      gpo = effektiveGpo(u, t.computerId),
    })

  elseif op == "gpo_get" then
    local t, u = validiereToken(req.token)
    if not t then return proto.errResp(id, "ERR_AUTH", "Token ungueltig") end
    return proto.okResp(id, { gpo = effektiveGpo(u, req.computerId or t.computerId) })
  end

  -- Ab hier: authentifizierte Operationen (Admin fuer Schreibzugriffe)
  local t, caller = validiereToken(req.token)
  if not t then return proto.errResp(id, "ERR_AUTH", "Token ungueltig oder abgelaufen") end

  if op == "ldap_search" then
    local entries = {}
    local filter = type(req.filter) == "string" and req.filter:lower() or ""
    for _, u in pairs(db.users) do
      if filter == "" or u.uid:find(filter, 1, true) or (u.displayName or ""):lower():find(filter, 1, true) then
        entries[#entries + 1] = sichererUser(u)
      end
    end
    table.sort(entries, function(a, b) return a.uid < b.uid end)
    return proto.okResp(id, { entries = entries, groups = db.groups, computers = db.computers })

  elseif op == "ldap_upsert_user" then
    if not istAdmin(caller) then return proto.errResp(id, "ERR_FORBIDDEN", "Nur Domain Admins") end
    local uin = req.user
    if type(uin) ~= "table" or type(uin.uid) ~= "string" or not uin.uid:match("^[%w_%-]+$") then
      return proto.errResp(id, "ERR_BAD_REQUEST", "Ungueltige UID")
    end
    local uid = uin.uid:lower()
    local alt = db.users[uid]
    local salt = (alt and alt.salt) or krypto.randomHex(8)
    local iter = cfg.iter
    local passHash = alt and alt.passHash
    if type(uin.passHash) == "string" and #uin.passHash == 64 then
      salt = uin.salt or salt
      passHash = uin.passHash
    elseif type(uin.password) == "string" and uin.password ~= "" then
      salt = krypto.randomHex(8)
      passHash = krypto.kdf(uin.password, salt, iter)
    elseif not passHash then
      return proto.errResp(id, "ERR_BAD_REQUEST", "Passwort oder passHash erforderlich")
    end
    local groups = uin.groups or (alt and alt.groups) or { "Domain Users" }
    db.users[uid] = {
      uid = uid,
      dn = "CN=" .. uid .. ",OU=Users,DC=ad,DC=local",
      displayName = uin.displayName or (alt and alt.displayName) or uid,
      salt = salt,
      iter = iter,
      passHash = passHash,
      groups = groups,
      disabled = uin.disabled == true,
      isService = uin.isService == true,
      smartcard = alt and alt.smartcard or nil,
    }
    -- Gruppen-Mitgliedschaft abgleichen
    for _, grp in pairs(db.groups) do
      local neu = {}
      for _, m in ipairs(grp.members or {}) do
        if m ~= uid then neu[#neu + 1] = m end
      end
      grp.members = neu
    end
    for _, gName in ipairs(groups) do
      if not db.groups[gName] then
        db.groups[gName] = { cn = gName, dn = "CN=" .. gName .. ",OU=Groups,DC=ad,DC=local", members = {} }
      end
      db.groups[gName].members[#db.groups[gName].members + 1] = uid
    end
    -- Deaktiviertes Konto: laufende Sitzungen enden (keine Erneuerung, auch
    -- nicht, wenn das Konto spaeter wieder aktiviert wird). Neues Passwort
    -- bzw. neuer Dienstschluessel: ebenso, nur die Sitzung, mit der ein
    -- Benutzer sein eigenes Passwort aendert, bleibt.
    if db.users[uid].disabled then
      verwirfTokens(uid)
    elseif alt and (alt.passHash ~= passHash or alt.salt ~= salt) then
      verwirfTokens(uid, req.token)
    end
    speichereDb()
    return proto.okResp(id, { user = sichererUser(db.users[uid]) })

  elseif op == "ldap_delete_user" then
    if not istAdmin(caller) then return proto.errResp(id, "ERR_FORBIDDEN", "Nur Domain Admins") end
    local uid = type(req.uid) == "string" and req.uid:lower() or ""
    if uid == "admin" or not db.users[uid] then
      return proto.errResp(id, "ERR_BAD_REQUEST", "Benutzer kann nicht geloescht werden")
    end
    db.users[uid] = nil
    for _, grp in pairs(db.groups) do
      local neu = {}
      for _, m in ipairs(grp.members or {}) do
        if m ~= uid then neu[#neu + 1] = m end
      end
      grp.members = neu
    end
    verwirfTokens(uid)
    speichereDb()
    return proto.okResp(id)

  elseif op == "sc_enroll_begin" then
    -- Einmal-Nonce, die die neue Karte beim Ausstellen unterschreiben muss
    if not istAdmin(caller) then return proto.errResp(id, "ERR_FORBIDDEN", "Nur Domain Admins") end
    local uid = type(req.uid) == "string" and req.uid:lower() or ""
    if not db.users[uid] then return proto.errResp(id, "ERR_NOT_FOUND", "Benutzer unbekannt") end
    local nonce = krypto.randomHex(16)
    challenges[nonce] = { zweck = "enroll", uid = uid, admin = caller.uid, expiresAt = nowMs() + 120000 }
    return proto.okResp(id, { nonce = nonce, domain = cfg.domain, pinIter = cfg.pinIter or 400 })

  elseif op == "user_set_smartcard" then
    if not istAdmin(caller) then return proto.errResp(id, "ERR_FORBIDDEN", "Nur Domain Admins") end
    local uid = type(req.uid) == "string" and req.uid:lower() or ""
    local u = db.users[uid]
    if not u then return proto.errResp(id, "ERR_NOT_FOUND", "Benutzer unbekannt") end
    if req.remove then
      u.smartcard = nil
    elseif req.unlockOnly then
      if not u.smartcard then return proto.errResp(id, "ERR_NOT_FOUND", "Keine Smartcard hinterlegt") end
      u.smartcard.enabled = true
      u.smartcard.fails = 0
    else
      local ch = type(req.nonce) == "string" and challenges[req.nonce] or nil
      challenges[req.nonce or ""] = nil
      if not ch or ch.zweck ~= "enroll" or ch.uid ~= uid or ch.admin ~= caller.uid or nowMs() > ch.expiresAt then
        return proto.errResp(id, "ERR_AUTH", "Ausstellung abgelaufen, bitte neu starten")
      end
      local pub = type(req.pub) == "string" and req.pub:lower() or ""
      if not krypto.istHex(req.pinVerifier, 64) then
        return proto.errResp(id, "ERR_BAD_REQUEST", "pinVerifier fehlt")
      end
      -- Die Karte muss beweisen, dass sie den Schluessel wirklich besitzt
      local sigOk, sigErr = pruefeSignatur(proto.scEnrollNachricht(cfg.domain, uid, req.nonce), req.signature, pub)
      if sigOk == nil then return proto.errResp(id, "ERR_INTERNAL", sigErr) end
      if not sigOk then return proto.errResp(id, "ERR_AUTH", "Unterschrift der Karte ungueltig") end
      local besitzer = userMitKarte(pub)
      if besitzer and besitzer.uid ~= uid then
        return proto.errResp(id, "ERR_CONFLICT", "Karte gehoert schon zu '" .. besitzer.uid .. "'")
      end
      u.smartcard = {
        pub = pub,
        pinVerifier = req.pinVerifier:lower(),
        enabled = true,
        fails = 0,
        issuedAt = nowMs(),
        issuedBy = caller.uid,
      }
    end
    speichereDb()
    return proto.okResp(id, { user = sichererUser(u) })

  elseif op == "gpo_list" then
    if not istAdmin(caller) then return proto.errResp(id, "ERR_FORBIDDEN", "Nur Domain Admins") end
    return proto.okResp(id, { gpos = db.gpos })

  elseif op == "gpo_set" then
    if not istAdmin(caller) then return proto.errResp(id, "ERR_FORBIDDEN", "Nur Domain Admins") end
    local pol = req.policy
    -- Grob pruefen: eine kaputte GPO wuerde sonst jede Anmeldung scheitern lassen
    if type(pol) ~= "table" or type(pol.id) ~= "string" or not pol.id:match("^[%w_%-]+$")
      or (pol.target ~= nil and type(pol.target) ~= "string")
      or (pol.priority ~= nil and type(pol.priority) ~= "number")
      or (pol.settings ~= nil and type(pol.settings) ~= "table") then
      return proto.errResp(id, "ERR_BAD_REQUEST", "Ungueltige Policy")
    end
    local ersetzt = false
    for i, g in ipairs(db.gpos) do
      if g.id == pol.id then db.gpos[i] = pol; ersetzt = true; break end
    end
    if not ersetzt then db.gpos[#db.gpos + 1] = pol end
    speichereDb()
    return proto.okResp(id)

  elseif op == "gpo_delete" then
    if not istAdmin(caller) then return proto.errResp(id, "ERR_FORBIDDEN", "Nur Domain Admins") end
    local gid = type(req.gpoId) == "string" and req.gpoId or ""
    if gid == "default_domain" then
      return proto.errResp(id, "ERR_BAD_REQUEST", "Die Default Domain Policy bleibt (Werte mit gpo_set aendern)")
    end
    for i, g in ipairs(db.gpos) do
      if g.id == gid then
        table.remove(db.gpos, i)
        speichereDb()
        return proto.okResp(id)
      end
    end
    return proto.errResp(id, "ERR_NOT_FOUND", "GPO unbekannt")
  end

  return proto.errResp(id, "ERR_BAD_REQUEST", "Unbekannte Operation: " .. tostring(op))
end

-- ================= Server-Start =================
local function bediene(sock)
  local clientIp = sock:partner()
  -- TLS-Sockets melden sich mit verschluesselt(); rohe TCP-Sockets nicht
  local verschluesselt = type(sock.verschluesselt) == "function" and sock:verschluesselt() == true
  while sock:offen() do
    local req, err = proto.recvMsg(sock, 30)
    if not req then break end
    local ok, resp = pcall(verarbeite, req, clientIp, verschluesselt)
    if not ok then
      resp = proto.errResp(req.id, "ERR_INTERNAL", tostring(resp))
    end
    proto.sendMsg(sock, resp)
  end
  sock:schliessen()
end

ip.starte(function()
  print("AD Domain Controller (" .. cfg.domain .. ") auf " .. tostring(ip.meineIp()) .. ":" .. cfg.port)
  if not krypto.beschleuniger() then
    printError("Kein Cryptographic Accelerator: Smartcard-Login nicht moeglich.")
  end
  -- Im DNS eintragen. Startet der DNS-Server spaeter als der DC (Neustart
  -- des Servers, Chunk laedt spaeter), im Hintergrund weiter versuchen,
  -- bis es klappt - sonst findet kein Client den DC.
  local function dnsEintragen()
    local okA, fA = ip.dnsEintragen(cfg.host)
    local okSrv, fSrv = ip.dnsEintragen("_ldap._tcp." .. cfg.domain, "SRV", {
      prio = 10, weight = 10, port = cfg.port, target = cfg.host
    })
    if okA and okSrv then
      print("DNS: " .. cfg.host .. " + _ldap._tcp." .. cfg.domain)
      return true
    end
    return false, fA or fSrv
  end
  local dnsOk, dnsFehler = dnsEintragen()
  if not dnsOk then
    printError("DNS-Hinweis: " .. tostring(dnsFehler) .. " - neuer Versuch alle 5 s")
    ip.prozess(function()
      repeat os.sleep(5) until dnsEintragen()
    end, "ad-dns")
  end

  ip.prozess(function()
    while true do
      os.sleep(15)
      bereinigeLaufzeit()
    end
  end, "ad-cleanup")

  local lauscher = proto.lausche(ip, cfg.port)
  print(lauscher.tls and "TLS aktiv (verschluesselt)." or "WARNUNG: ohne TLS - Verkehr ist abhoerbar (tls_ca ausstellen).")
  if not lauscher.tls and cfg.erneuerungOhneTls ~= true then
    print("Ohne TLS keine Token-Erneuerung: Sitzungen enden nach tokenTtl.")
  end
  print("Bereit (Strg+T beendet).")
  while true do
    local s = lauscher:annehmen()
    if s then ip.prozess(function()
      local t = proto.serverSocket(lauscher, s)
      if t then bediene(t) end
    end, "ad-conn") end
  end
end)
