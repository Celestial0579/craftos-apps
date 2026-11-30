-- smb_server.lua - Zentraler SMB-Fileserver (TCP-Port 445)
--
--   smb_server [port]
--
-- Bindet lokal angeschlossene Disk Drives (oder /srv/smb) als Freigaben ein,
-- prueft AD-Session-Tokens gegen den Domain Controller, erzwingt Share-ACLs
-- und verwaltet atomare File-Locks mit TTL.

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local ip = require("ipstack")
local krypto = require("ent_krypto")
local proto = require("ent_proto")

local args = { ... }
local CFG_PATH = "/etc/smb_server.cfg"

local function erkenneBasisPfad()
  for _, name in ipairs(peripheral.getNames()) do
    if peripheral.hasType(name, "drive") and disk.hasData(name) then
      local mp = disk.getMountPath(name)
      if mp then return "/" .. mp end
    end
  end
  return "/srv/smb"
end

local defaultRoot = erkenneBasisPfad()
local cfg = proto.ladeCfg(CFG_PATH, {
  domain = "ad.local",
  host = "smb.ad.local",
  port = tonumber(args[1]) or 445,
  dcHost = "dc.ad.local",
  dcPort = 389,
  serviceSecret = "",
  lockTtl = 60,
  shares = {
    public = {
      path = fs.combine(defaultRoot, "public"),
      read = { "Domain Users" },
      write = { "Domain Users" },
    },
    profiles = {
      path = fs.combine(defaultRoot, "profiles"),
      ownerHome = true,
      read = { "Domain Admins" },
      write = { "Domain Admins" },
    },
    apps = {
      path = fs.combine(defaultRoot, "apps"),
      read = { "Domain Users" },
      write = { "Domain Admins" },
    },
  },
})
if not fs.exists(CFG_PATH) then proto.speichereCfg(CFG_PATH, cfg) end

for _, sc in pairs(cfg.shares or {}) do
  if sc.path and not fs.exists(sc.path) then fs.makeDir(sc.path) end
end

local function nowMs() return os.epoch("utc") end

-- ================= Token-Validierung (mit 15s Cache) =================
local tokenCache = {} -- token -> { uid, groups, expiresAt, cachedUntil }

local function pruefeToken(tok)
  if type(tok) ~= "string" or tok == "" then return nil end
  local now = nowMs()
  local c = tokenCache[tok]
  if c then
    if now < c.cachedUntil and now < c.expiresAt then return c end
    tokenCache[tok] = nil
  end
  local dcHost, dcPort = proto.resolveService(ip, "_ldap._tcp." .. cfg.domain, cfg.dcHost, cfg.dcPort)
  local resp = proto.rpcCall(ip, dcHost, dcPort, {
    op = "token_introspect",
    token = tok,
    serviceSecret = cfg.serviceSecret,
  }, 8)
  if not resp or not resp.ok or not resp.valid then return nil end
  local info = {
    uid = resp.uid,
    groups = resp.groups or {},
    expiresAt = resp.expiresAt or (now + 60000),
    cachedUntil = now + 15000,
  }
  tokenCache[tok] = info
  return info
end

-- ================= Pfad & ACL =================
local function teilePfad(pfad)
  local norm = fs.combine("", tostring(pfad or ""))
  if norm == "" or norm == "." then return nil, "" end
  local slash = norm:find("/", 1, true)
  if not slash then return norm, "" end
  return norm:sub(1, slash - 1), norm:sub(slash + 1)
end

local function sichererRealPfad(shareCfg, rel)
  local base = fs.combine("", shareCfg.path)
  local voll = fs.combine(base, rel or "")
  if voll ~= base and voll:sub(1, #base + 1) ~= (base .. "/") then
    return nil
  end
  return "/" .. voll
end

local function hatRolle(user, liste)
  for _, entry in ipairs(liste or {}) do
    if entry == "uid:" .. user.uid then return true end
    for _, g in ipairs(user.groups or {}) do
      if g == entry then return true end
    end
  end
  return false
end

local function istAdmin(user)
  for _, g in ipairs(user.groups or {}) do
    if g == "Domain Admins" then return true end
  end
  return false
end

local function darf(shareCfg, rel, user, schreiben)
  if istAdmin(user) then return true end
  if shareCfg.ownerHome then
    if rel == "" then return not schreiben end
    local erst = rel:match("^([^/]+)")
    if erst == user.uid then return true end
  end
  local liste = schreiben and shareCfg.write or shareCfg.read
  return hatRolle(user, liste)
end

-- ================= Atomares File-Locking =================
local locks = {}   -- realPath -> { [lockToken] = { uid, mode, expiresAt, token } }
local handles = {} -- handleId -> { f, mode, path, lockToken, token, uid, offset }
local nextHandle = 0

local function bereinigeLocks(realPath)
  local now = nowMs()
  local function pruefePfad(p)
    local m = locks[p]
    if not m then return end
    for lt, info in pairs(m) do
      if now > info.expiresAt then m[lt] = nil end
    end
    if not next(m) then locks[p] = nil end
  end
  if realPath then
    pruefePfad(realPath)
  else
    for p in pairs(locks) do pruefePfad(p) end
  end
end

local function kannSperren(realPath, mode, ignoreLockToken)
  bereinigeLocks(realPath)
  local m = locks[realPath]
  if not m then return true end
  for lt, info in pairs(m) do
    if lt ~= ignoreLockToken then
      if mode == "exclusive" or info.mode == "exclusive" then
        return false
      end
    end
  end
  return true
end

local function setzeLock(realPath, mode, uid, tok)
  local lt = "lk_" .. krypto.randomHex(8)
  local exp = nowMs() + (cfg.lockTtl or 60) * 1000
  locks[realPath] = locks[realPath] or {}
  locks[realPath][lt] = { uid = uid, mode = mode, expiresAt = exp, token = tok }
  return lt, exp
end

local function loeseLock(realPath, lt)
  if realPath and lt and locks[realPath] then
    locks[realPath][lt] = nil
    if not next(locks[realPath]) then locks[realPath] = nil end
  end
end

-- ================= Request-Handler =================
local function verarbeite(req)
  local id = req.id
  local op = req.op
  local user = pruefeToken(req.token)
  if not user then
    return proto.errResp(id, "ERR_AUTH", "Ungueltiges oder abgelaufenes AD-Token")
  end

  if op == "smb_list_shares" then
    local list = {}
    for name, sc in pairs(cfg.shares or {}) do
      if darf(sc, "", user, false) then list[#list + 1] = name end
    end
    table.sort(list)
    return proto.okResp(id, { shares = list })

  elseif op == "smb_lock_renew" then
    local now = nowMs()
    local exp = now + (cfg.lockTtl or 60) * 1000
    local count = 0
    for _, m in pairs(locks) do
      for lt, info in pairs(m) do
        if info.token == req.token and (not req.lockToken or req.lockToken == lt) then
          info.expiresAt = exp
          count = count + 1
        end
      end
    end
    return proto.okResp(id, { renewed = count, expiresAt = exp })

  elseif op == "smb_release_locks" then
    local count = 0
    for hid, h in pairs(handles) do
      if h.token == req.token then
        pcall(function() h.f.close() end)
        loeseLock(h.path, h.lockToken)
        handles[hid] = nil
        count = count + 1
      end
    end
    for p, m in pairs(locks) do
      for lt, info in pairs(m) do
        if info.token == req.token then m[lt] = nil; count = count + 1 end
      end
      if not next(m) then locks[p] = nil end
    end
    return proto.okResp(id, { released = count })
  end

  -- Pfad-bezogene Operationen
  local function resolvePath(rawPath, writeNeed)
    local shareName, rel = teilePfad(rawPath)
    local sc = shareName and cfg.shares[shareName]
    if not sc then return nil, nil, nil, "ERR_NOT_FOUND", "Unbekannte Freigabe" end
    if not darf(sc, rel, user, writeNeed) then
      return nil, nil, nil, "ERR_FORBIDDEN", "Zugriff verweigert"
    end
    local real = sichererRealPfad(sc, rel)
    if not real then return nil, nil, nil, "ERR_FORBIDDEN", "Ungueltiger Pfad" end
    return real, sc, rel
  end

  if op == "smb_stat" then
    local real, sc, rel, code, err = resolvePath(req.path, false)
    if not real then return proto.errResp(id, code, err) end
    local ex = fs.exists(real)
    local isDir = ex and fs.isDir(real) or false
    local size = (ex and not isDir) and fs.getSize(real) or 0
    local ro = not darf(sc, rel, user, true)
    bereinigeLocks(real)
    return proto.okResp(id, {
      exists = ex,
      isDir = isDir,
      size = size,
      readOnly = ro,
      locked = locks[real] ~= nil,
    })

  elseif op == "smb_list" then
    local real, sc, rel, code, err = resolvePath(req.path, false)
    if not real then return proto.errResp(id, code, err) end
    if not fs.exists(real) or not fs.isDir(real) then
      return proto.errResp(id, "ERR_NOT_FOUND", "Verzeichnis existiert nicht")
    end
    local entries = {}
    local names = fs.list(real)
    for _, name in ipairs(names) do
      local childRel = rel == "" and name or (rel .. "/" .. name)
      if darf(sc, childRel, user, false) then
        local cp = fs.combine(real, name)
        local isDir = fs.isDir(cp)
        entries[#entries + 1] = {
          name = name,
          isDir = isDir,
          size = isDir and 0 or fs.getSize(cp),
          readOnly = not darf(sc, childRel, user, true),
        }
      end
    end
    return proto.okResp(id, { entries = entries })

  elseif op == "smb_mkdir" then
    local real, _, _, code, err = resolvePath(req.path, true)
    if not real then return proto.errResp(id, code, err) end
    fs.makeDir(real)
    return proto.okResp(id)

  elseif op == "smb_delete" then
    local real, _, _, code, err = resolvePath(req.path, true)
    if not real then return proto.errResp(id, code, err) end
    if not fs.exists(real) then return proto.okResp(id) end
    if not kannSperren(real, "exclusive") then
      return proto.errResp(id, "ERR_LOCKED", "Datei ist gesperrt")
    end
    fs.delete(real)
    return proto.okResp(id)

  elseif op == "smb_move" then
    local srcReal, _, _, c1, e1 = resolvePath(req.src, true)
    if not srcReal then return proto.errResp(id, c1, e1) end
    local dstReal, _, _, c2, e2 = resolvePath(req.dst, true)
    if not dstReal then return proto.errResp(id, c2, e2) end
    if not fs.exists(srcReal) then return proto.errResp(id, "ERR_NOT_FOUND", "Quelle fehlt") end
    if fs.exists(dstReal) then return proto.errResp(id, "ERR_EXISTS", "Ziel existiert bereits") end
    if not kannSperren(srcReal, "exclusive") then
      return proto.errResp(id, "ERR_LOCKED", "Quelle ist gesperrt")
    end
    fs.move(srcReal, dstReal)
    return proto.okResp(id)

  elseif op == "smb_open" then
    local mode = req.mode or "r"
    local isWrite = (mode == "w" or mode == "wb" or mode == "a" or mode == "ab")
    local real, _, _, code, err = resolvePath(req.path, isWrite)
    if not real then return proto.errResp(id, code, err) end
    if not isWrite and (not fs.exists(real) or fs.isDir(real)) then
      return proto.errResp(id, "ERR_NOT_FOUND", "Datei nicht gefunden")
    end
    local lockMode = isWrite and "exclusive" or "shared"
    if not kannSperren(real, lockMode) then
      return proto.errResp(id, "ERR_LOCKED", "Datei wird gerade verwendet")
    end
    if isWrite then
      local dir = fs.getDir(real)
      if dir ~= "" and not fs.exists(dir) then fs.makeDir(dir) end
    end
    local binMode = (mode == "r" or mode == "rb") and "rb"
      or ((mode == "a" or mode == "ab") and "ab" or "wb")
    local f, ferr = fs.open(real, binMode)
    if not f then return proto.errResp(id, "ERR_INTERNAL", ferr or "Konnte Datei nicht oeffnen") end
    local lt, exp = setzeLock(real, lockMode, user.uid, req.token)
    nextHandle = nextHandle + 1
    local hid = "h_" .. tostring(nextHandle)
    local size = (not isWrite) and fs.getSize(real) or 0
    handles[hid] = { f = f, mode = binMode, path = real, lockToken = lt, token = req.token, uid = user.uid, offset = 0 }
    return proto.okResp(id, { handle = hid, lockToken = lt, size = size, expiresAt = exp })

  elseif op == "smb_read_chunk" then
    local h = handles[req.handle]
    if not h or h.token ~= req.token then return proto.errResp(id, "ERR_NOT_FOUND", "Ungueltiges Handle") end
    local len = math.min(tonumber(req.length) or 2048, cfg.chunkMax or 4096)
    if req.offset and h.f.seek and req.offset ~= h.offset then
      h.f.seek("set", req.offset)
      h.offset = req.offset
    end
    local data = h.f.read(len) or ""
    h.offset = h.offset + #data
    return proto.okResp(id, { data_b64 = krypto.b64Encode(data), eof = (#data < len) })

  elseif op == "smb_write_chunk" then
    local h = handles[req.handle]
    if not h or h.token ~= req.token then return proto.errResp(id, "ERR_NOT_FOUND", "Ungueltiges Handle") end
    local raw = krypto.b64Decode(req.data_b64 or "")
    h.f.write(raw)
    h.f.flush()
    return proto.okResp(id, { written = #raw })

  elseif op == "smb_close" then
    local h = handles[req.handle]
    if not h or h.token ~= req.token then return proto.okResp(id) end
    pcall(function() h.f.close() end)
    loeseLock(h.path, h.lockToken)
    handles[req.handle] = nil
    return proto.okResp(id)
  end

  return proto.errResp(id, "ERR_BAD_REQUEST", "Unbekannte Operation: " .. tostring(op))
end

local function bediene(sock)
  while sock:offen() do
    local req = proto.recvMsg(sock, 45)
    if not req then break end
    local ok, resp = pcall(verarbeite, req)
    if not ok then resp = proto.errResp(req.id, "ERR_INTERNAL", tostring(resp)) end
    proto.sendMsg(sock, resp)
  end
  sock:schliessen()
end

ip.starte(function()
  print("SMB-Fileserver auf " .. tostring(ip.meineIp()) .. ":" .. cfg.port)
  local okA = ip.dnsEintragen(cfg.host)
  local okSrv = ip.dnsEintragen("_smb._tcp." .. cfg.domain, "SRV", {
    prio = 10, weight = 10, port = cfg.port, target = cfg.host
  })
  if okA and okSrv then
    print("DNS: " .. cfg.host .. " + _smb._tcp." .. cfg.domain)
  end

  ip.prozess(function()
    while true do
      os.sleep(15)
      bereinigeLocks()
    end
  end, "smb-lock-gc")

  local lauscher = proto.lausche(ip, cfg.port)
  print(lauscher.tls and "TLS aktiv (verschluesselt)." or "WARNUNG: ohne TLS - Verkehr ist abhoerbar (tls_ca ausstellen).")
  print("Bereit (Strg+T beendet).")
  while true do
    local s = lauscher:annehmen()
    if s then ip.prozess(function()
      local t = proto.serverSocket(lauscher, s)
      if t then bediene(t) end
    end, "smb-conn") end
  end
end)
