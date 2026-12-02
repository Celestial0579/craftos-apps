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
-- Jeder Handle hat genau einen Lock. Laeuft der Lock ab (der Client
-- verlaengert ihn nicht mehr, z. B. weil das Programm den Handle liegen
-- gelassen hat oder der Rechner weg ist), schliesst der Server auch den
-- Handle; nicht abgeschlossenes Schreiben wird dabei verworfen.
local locks = {}   -- realPath -> { [lockToken] = { uid, mode, expiresAt, token, handle } }
local handles = {} -- handleId -> { f, mode, path, tmp, lockToken, token, uid, offset, ref }
local nextHandle = 0

-- Schreiben ("w") geht in eine temporaere Datei neben dem Ziel; erst
-- smb_close ersetzt die Zieldatei. Bricht der Client vorher ab, bleibt die
-- alte Datei unveraendert (nie leer oder halb geschrieben). Diese Dateien
-- tauchen in keiner Liste auf und sind per Pfad nicht erreichbar.
local TEMP = ".~smb-"
local function istTemp(name) return name:sub(1, #TEMP) == TEMP end

-- Abgebrochenes Oeffnen: Der Client kennt das Handle nicht, nur seine
-- Kennung "ref" aus smb_open. smb_close mit ref + verwerfen merkt sie sich
-- hier (token|ref -> Ablauf), damit ein verspaetetes smb_open danach nicht
-- doch noch ein Handle anlegt.
local verworfeneRefs = {}
local REF_FRIST = 120000

local schliesseHandle -- weiter unten

local function bereinigeLocks(realPath)
  local now = nowMs()
  local verfallen = {}
  local function pruefePfad(p)
    local m = locks[p]
    if not m then return end
    for lt, info in pairs(m) do
      if now > info.expiresAt then
        m[lt] = nil
        if info.handle then verfallen[#verfallen + 1] = info.handle end
      end
    end
    if not next(m) then locks[p] = nil end
  end
  if realPath then
    pruefePfad(realPath)
  else
    for p in pairs(locks) do pruefePfad(p) end
  end
  for _, hid in ipairs(verfallen) do schliesseHandle(hid, false) end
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

local function setzeLock(realPath, mode, uid, tok, hid)
  local lt = "lk_" .. krypto.randomHex(8)
  local exp = nowMs() + (cfg.lockTtl or 60) * 1000
  locks[realPath] = locks[realPath] or {}
  locks[realPath][lt] = { uid = uid, mode = mode, expiresAt = exp, token = tok, handle = hid }
  return lt, exp
end

local function loeseLock(realPath, lt)
  if realPath and lt and locks[realPath] then
    locks[realPath][lt] = nil
    if not next(locks[realPath]) then locks[realPath] = nil end
  end
end

-- Zugriff ueber den Handle verlaengert seinen Lock (laufende Uebertragungen
-- verfallen nicht, auch ohne smb_lock_renew)
local function benutzt(h)
  local m = locks[h.path]
  local info = m and m[h.lockToken]
  if info then info.expiresAt = math.max(info.expiresAt, nowMs() + (cfg.lockTtl or 60) * 1000) end
end

-- Handle schliessen und seinen Lock freigeben. uebernehmen = true: ein
-- Schreib-Handle ("w") ersetzt jetzt die Zieldatei, sonst wird verworfen.
-- Rueckgabe: true oder nil, Fehler
schliesseHandle = function(hid, uebernehmen)
  local h = handles[hid]
  if not h then return true end
  handles[hid] = nil
  pcall(function() h.f.close() end)
  loeseLock(h.path, h.lockToken)
  if not h.tmp then return true end
  if not uebernehmen then
    pcall(fs.delete, h.tmp)
    return true
  end
  local ok, err = pcall(function()
    -- Inzwischen ein Verzeichnis an dieser Stelle: nicht ueberschreiben
    if fs.isDir(h.path) then error("Ziel ist ein Verzeichnis", 0) end
    if fs.exists(h.path) then fs.delete(h.path) end
    fs.move(h.tmp, h.path)
  end)
  if not ok then
    pcall(fs.delete, h.tmp)
    return nil, tostring(err)
  end
  return true
end

-- Reste nach einem Absturz des Servers: temporaere Dateien loeschen
local function entferneReste(pfad)
  for _, name in ipairs(fs.list(pfad)) do
    local p = fs.combine(pfad, name)
    if istTemp(name) then pcall(fs.delete, p)
    elseif fs.isDir(p) then entferneReste(p) end
  end
end
for _, sc in pairs(cfg.shares or {}) do
  if sc.path and fs.isDir(sc.path) then pcall(entferneReste, sc.path) end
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
    -- Nur die genannten Locks (lockTokens = Liste, leer = nur Lebenszeichen).
    -- Abgelaufene Locks werden nicht wiederbelebt: Ihre Handles sind schon
    -- zu, der Client erfaehrt das ueber "fehlend". Ohne Liste (alte Clients):
    -- alle Locks des Tokens.
    bereinigeLocks()
    local exp = nowMs() + (cfg.lockTtl or 60) * 1000
    local wahl
    if type(req.lockTokens) == "table" then
      wahl = {}
      for _, lt in pairs(req.lockTokens) do wahl[tostring(lt)] = true end
    elseif req.lockToken ~= nil then
      wahl = { [tostring(req.lockToken)] = true }
    end
    local count, gefunden = 0, {}
    for _, m in pairs(locks) do
      for lt, info in pairs(m) do
        if info.token == req.token and (not wahl or wahl[lt]) then
          info.expiresAt = exp
          count = count + 1
          gefunden[lt] = true
        end
      end
    end
    local fehlend = {}
    for lt in pairs(wahl or {}) do
      if not gefunden[lt] then fehlend[#fehlend + 1] = lt end
    end
    return proto.okResp(id, { renewed = count, expiresAt = exp, fehlend = fehlend })

  elseif op == "smb_release_locks" then
    -- Abmelden/Sperren: alle Handles des Tokens schliessen, nicht
    -- abgeschlossenes Schreiben verwerfen
    local count = 0
    for hid, h in pairs(handles) do
      if h.token == req.token then
        schliesseHandle(hid, false)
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
    -- Temporaere Dateien offener Schreib-Handles sind nicht erreichbar
    for teil in rel:gmatch("[^/]+") do
      if istTemp(teil) then return nil, nil, nil, "ERR_FORBIDDEN", "Ungueltiger Pfad" end
    end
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
      if not istTemp(name) and darf(sc, childRel, user, false) then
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
    -- ref: Kennung des Clients, um ein abgebrochenes Oeffnen zu verwerfen
    local ref = type(req.ref) == "string" and req.ref:sub(1, 64) or nil
    if ref and verworfeneRefs[req.token .. "|" .. ref] then
      return proto.errResp(id, "ERR_BAD_REQUEST", "Oeffnen wurde schon abgebrochen")
    end
    if not isWrite and (not fs.exists(real) or fs.isDir(real)) then
      return proto.errResp(id, "ERR_NOT_FOUND", "Datei nicht gefunden")
    end
    if isWrite and fs.isDir(real) then
      return proto.errResp(id, "ERR_BAD_REQUEST", "Ziel ist ein Verzeichnis")
    end
    local lockMode = isWrite and "exclusive" or "shared"
    if not kannSperren(real, lockMode) then
      return proto.errResp(id, "ERR_LOCKED", "Datei wird gerade verwendet")
    end
    nextHandle = nextHandle + 1
    local hid = "h_" .. tostring(nextHandle)
    local f, ferr, tmp
    if isWrite then
      -- Schreiben in eine temporaere Datei; smb_close ersetzt das Ziel
      local dir = fs.getDir(real)
      if dir ~= "" and not fs.exists(dir) then fs.makeDir(dir) end
      tmp = "/" .. fs.combine(dir, TEMP .. hid .. "-" .. fs.getName(real))
      local anhaengen = (mode == "a" or mode == "ab")
      local okK, kErr = true, nil
      if anhaengen and fs.exists(real) then okK, kErr = pcall(fs.copy, real, tmp) end
      if okK then
        f, ferr = fs.open(tmp, anhaengen and "ab" or "wb")
      else
        ferr = tostring(kErr)
      end
    else
      f, ferr = fs.open(real, "rb")
    end
    if not f then
      if tmp then pcall(fs.delete, tmp) end
      return proto.errResp(id, "ERR_INTERNAL", ferr or "Konnte Datei nicht oeffnen")
    end
    local lt, exp = setzeLock(real, lockMode, user.uid, req.token, hid)
    local size = (not isWrite) and fs.getSize(real) or 0
    handles[hid] = { f = f, schreiben = isWrite, path = real, tmp = tmp, lockToken = lt,
      token = req.token, uid = user.uid, offset = 0, ref = ref }
    return proto.okResp(id, { handle = hid, lockToken = lt, size = size, expiresAt = exp,
      lockTtl = cfg.lockTtl or 60 })

  elseif op == "smb_read_chunk" or op == "smb_write_chunk" then
    -- Abgelaufener Lock: Handle ist zu (bereinigeLocks), Zugriff scheitert
    local h = handles[req.handle]
    if h then bereinigeLocks(h.path); h = handles[req.handle] end
    if not h or h.token ~= req.token then return proto.errResp(id, "ERR_NOT_FOUND", "Ungueltiges Handle") end
    benutzt(h)
    if op == "smb_read_chunk" then
      if h.schreiben then return proto.errResp(id, "ERR_BAD_REQUEST", "Handle nur zum Schreiben") end
      local len = math.min(tonumber(req.length) or 2048, cfg.chunkMax or 4096)
      if req.offset and h.f.seek and req.offset ~= h.offset then
        h.f.seek("set", req.offset)
        h.offset = req.offset
      end
      local data = h.f.read(len) or ""
      h.offset = h.offset + #data
      return proto.okResp(id, { data_b64 = krypto.b64Encode(data), eof = (#data < len) })
    end
    if not h.schreiben then return proto.errResp(id, "ERR_BAD_REQUEST", "Handle nur zum Lesen") end
    local raw = krypto.b64Decode(req.data_b64 or "")
    h.f.write(raw)
    h.f.flush()
    return proto.okResp(id, { written = #raw })

  elseif op == "smb_close" then
    -- handle oder ref (abgebrochenes Oeffnen); verwerfen = true: nicht
    -- speichern. Ein unbekanntes Handle (z. B. Lock abgelaufen) ist kein
    -- Erfolg - beim Schreiben ist dann nichts gespeichert.
    local hid = type(req.handle) == "string" and req.handle or nil
    local ref = type(req.ref) == "string" and req.ref:sub(1, 64) or nil
    if not hid and ref then
      for k, h in pairs(handles) do
        if h.ref == ref and h.token == req.token then hid = k; break end
      end
    end
    if req.verwerfen == true and ref then
      verworfeneRefs[req.token .. "|" .. ref] = nowMs() + REF_FRIST
    end
    local h = hid and handles[hid]
    if h then bereinigeLocks(h.path); h = handles[hid] end
    if not h or h.token ~= req.token then
      if req.verwerfen == true then return proto.okResp(id, { verworfen = false }) end
      return proto.errResp(id, "ERR_NOT_FOUND", "Handle unbekannt oder abgelaufen")
    end
    local ok, ferr = schliesseHandle(hid, req.verwerfen ~= true)
    if not ok then return proto.errResp(id, "ERR_INTERNAL", "Speichern fehlgeschlagen: " .. tostring(ferr)) end
    return proto.okResp(id, { verworfen = req.verwerfen == true })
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
  -- Im DNS eintragen; startet der DNS-Server spaeter, im Hintergrund
  -- weiter versuchen, bis es klappt
  local function dnsEintragen()
    local okA = ip.dnsEintragen(cfg.host)
    local okSrv = ip.dnsEintragen("_smb._tcp." .. cfg.domain, "SRV", {
      prio = 10, weight = 10, port = cfg.port, target = cfg.host
    })
    if okA and okSrv then
      print("DNS: " .. cfg.host .. " + _smb._tcp." .. cfg.domain)
      return true
    end
  end
  if not dnsEintragen() then
    ip.prozess(function() repeat os.sleep(5) until dnsEintragen() end, "smb-dns")
  end

  ip.prozess(function()
    while true do
      os.sleep(15)
      bereinigeLocks()
      local jetzt = nowMs()
      for k, bis in pairs(verworfeneRefs) do
        if jetzt > bis then verworfeneRefs[k] = nil end
      end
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
