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
  iter = 200,
  serviceSecret = "",
  maxSmartcardFails = 5,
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

-- ================= Laufzeit-Zustand =================
local challenges = {} -- challenge -> { uid, computerId, expiresAt }
local tokens = {}     -- token -> { uid, groups, computerId, expiresAt }

local function bereinigeLaufzeit()
  local t = nowMs()
  for k, c in pairs(challenges) do
    if t > c.expiresAt then challenges[k] = nil end
  end
  for k, tok in pairs(tokens) do
    if t > tok.expiresAt then tokens[k] = nil end
  end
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
      diskId = u.smartcard.diskId,
      enabled = u.smartcard.enabled,
      fails = u.smartcard.fails or 0,
    } or nil,
  }
end

-- ================= Request-Handler =================
local function verarbeite(req, clientIp)
  local id = req.id
  local op = req.op
  if type(op) ~= "string" then
    return proto.errResp(id, "ERR_BAD_REQUEST", "Fehlendes Feld 'op'")
  end

  if op == "auth_challenge" then
    local uid = type(req.uid) == "string" and req.uid:lower() or ""
    local u = db.users[uid]
    if not u or u.disabled then
      -- Dummy-Challenge gegen User-Enumeration
      return proto.okResp(id, {
        challenge = krypto.randomHex(16),
        salt = krypto.randomHex(8),
        iter = cfg.iter,
        smartcardAllowed = false,
      })
    end
    local ch = krypto.randomHex(16)
    challenges[ch] = { uid = uid, computerId = req.computerId, expiresAt = nowMs() + 30000 }
    return proto.okResp(id, {
      challenge = ch,
      salt = u.salt,
      iter = u.iter or cfg.iter,
      smartcardAllowed = (u.smartcard ~= nil and u.smartcard.enabled == true),
    })

  elseif op == "auth_verify" then
    local uid = type(req.uid) == "string" and req.uid:lower() or ""
    local ch = challenges[req.challenge]
    challenges[req.challenge] = nil -- Einmalverwendung
    if not ch or ch.uid ~= uid or nowMs() > ch.expiresAt then
      return proto.errResp(id, "ERR_AUTH", "Challenge ungueltig oder abgelaufen")
    end
    local u = db.users[uid]
    if not u or u.disabled then
      return proto.errResp(id, "ERR_AUTH", "Konto deaktiviert oder unbekannt")
    end
    local mode = req.mode or "password"
    local ok = false
    if mode == "password" or mode == "service" then
      local expected = krypto.hmacSha256(u.passHash, req.challenge)
      ok = krypto.constEq(expected, req.proof)
    elseif mode == "smartcard" then
      local sc = u.smartcard
      if not sc or not sc.enabled then
        return proto.errResp(id, "ERR_AUTH", "Keine aktive Smartcard hinterlegt")
      end
      if tonumber(req.diskId) ~= tonumber(sc.diskId) then
        sc.fails = (sc.fails or 0) + 1
        if sc.fails >= (cfg.maxSmartcardFails or 5) then sc.enabled = false end
        speichereDb()
        return proto.errResp(id, "ERR_AUTH", "Smartcard Disk-ID stimmt nicht")
      end
      local expected = krypto.hmacSha256(sc.cardPubHash, req.challenge)
      ok = krypto.constEq(expected, req.proof)
      if not ok then
        sc.fails = (sc.fails or 0) + 1
        if sc.fails >= (cfg.maxSmartcardFails or 5) then
          sc.enabled = false
          speichereDb()
          return proto.errResp(id, "ERR_AUTH", "Smartcard wegen Fehlversuchen gesperrt")
        end
        speichereDb()
      elseif (sc.fails or 0) > 0 then
        sc.fails = 0
        speichereDb()
      end
    else
      return proto.errResp(id, "ERR_BAD_REQUEST", "Unbekannter Auth-Modus")
    end

    if not ok then
      return proto.errResp(id, "ERR_AUTH", "Anmeldedaten ungueltig")
    end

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

    local tokStr = krypto.randomHex(24) .. "." .. krypto.hmacSha256(db.dcSecret, uid .. ":" .. tostring(nowMs())):sub(1, 16)
    local expiresAt = nowMs() + (cfg.tokenTtl or 3600) * 1000
    tokens[tokStr] = {
      uid = uid,
      groups = u.groups,
      computerId = req.computerId,
      expiresAt = expiresAt,
    }
    return proto.okResp(id, {
      token = tokStr,
      expiresAt = expiresAt,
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
    speichereDb()
    return proto.okResp(id, { user = sichererUser(db.users[uid]) })

  elseif op == "ldap_delete_user" then
    if not istAdmin(caller) then return proto.errResp(id, "ERR_FORBIDDEN", "Nur Domain Admins") end
    local uid = type(req.uid) == "string" and req.uid:lower() or ""
    if uid == "admin" or not db.users[uid] then
      return proto.errResp(id, "ERR_BAD_REQUEST", "Benutzer kann nicht geloescht werden")
    end
    db.users[uid] = nil
    speichereDb()
    return proto.okResp(id)

  elseif op == "user_set_smartcard" then
    if not istAdmin(caller) then return proto.errResp(id, "ERR_FORBIDDEN", "Nur Domain Admins") end
    local uid = type(req.uid) == "string" and req.uid:lower() or ""
    local u = db.users[uid]
    if not u then return proto.errResp(id, "ERR_NOT_FOUND", "Benutzer unbekannt") end
    if req.remove then
      u.smartcard = nil
    elseif req.unlockOnly and u.smartcard then
      u.smartcard.enabled = true
      u.smartcard.fails = 0
    else
      if not tonumber(req.diskId) or type(req.cardPubHash) ~= "string" then
        return proto.errResp(id, "ERR_BAD_REQUEST", "diskId und cardPubHash erforderlich")
      end
      u.smartcard = {
        diskId = tonumber(req.diskId),
        cardPubHash = req.cardPubHash,
        enabled = req.enabled ~= false,
        fails = 0,
      }
    end
    speichereDb()
    return proto.okResp(id)

  elseif op == "gpo_list" then
    if not istAdmin(caller) then return proto.errResp(id, "ERR_FORBIDDEN", "Nur Domain Admins") end
    return proto.okResp(id, { gpos = db.gpos })

  elseif op == "gpo_set" then
    if not istAdmin(caller) then return proto.errResp(id, "ERR_FORBIDDEN", "Nur Domain Admins") end
    local pol = req.policy
    if type(pol) ~= "table" or type(pol.id) ~= "string" then
      return proto.errResp(id, "ERR_BAD_REQUEST", "Ungueltige Policy")
    end
    local ersetzt = false
    for i, g in ipairs(db.gpos) do
      if g.id == pol.id then db.gpos[i] = pol; ersetzt = true; break end
    end
    if not ersetzt then db.gpos[#db.gpos + 1] = pol end
    speichereDb()
    return proto.okResp(id)
  end

  return proto.errResp(id, "ERR_BAD_REQUEST", "Unbekannte Operation: " .. tostring(op))
end

-- ================= Server-Start =================
local function bediene(sock)
  local clientIp = sock:partner()
  while sock:offen() do
    local req, err = proto.recvMsg(sock, 30)
    if not req then break end
    local ok, resp = pcall(verarbeite, req, clientIp)
    if not ok then
      resp = proto.errResp(req.id, "ERR_INTERNAL", tostring(resp))
    end
    proto.sendMsg(sock, resp)
  end
  sock:schliessen()
end

ip.starte(function()
  print("AD Domain Controller (" .. cfg.domain .. ") auf " .. tostring(ip.meineIp()) .. ":" .. cfg.port)
  local okA, fA = ip.dnsEintragen(cfg.host)
  local okSrv, fSrv = ip.dnsEintragen("_ldap._tcp." .. cfg.domain, "SRV", {
    prio = 10, weight = 10, port = cfg.port, target = cfg.host
  })
  if okA and okSrv then
    print("DNS: " .. cfg.host .. " + _ldap._tcp." .. cfg.domain)
  else
    printError("DNS-Hinweis: " .. tostring(fA or fSrv))
  end

  ip.prozess(function()
    while true do
      os.sleep(15)
      bereinigeLaufzeit()
    end
  end, "ad-cleanup")

  local lauscher = ip.tcpLausche(cfg.port)
  print("Bereit (Strg+T beendet).")
  while true do
    local s = lauscher:annehmen()
    if s then ip.prozess(function() bediene(s) end, "ad-conn") end
  end
end)
