-- smb_client.lua - Transparenter /net VFS-Overlay & SMB-Client-Daemon
--
-- Haengt sich ueber die globale fs-API fuer alle Pfade unter /net.
-- Haelt eine persistente TCP-Verbindung mit kurzem Metadaten-Cache.

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local ip = require("ipstack")
local krypto = require("ent_krypto")
local proto = require("ent_proto")
local ad = require("ad_client")

local C = {}
local CFG_PATH = "/etc/smb.cfg"
local CACHE_TTL = 2500 -- ms
local CHUNK_SIZE = 2048

local function ladeCfg()
  return proto.ladeCfg(CFG_PATH, {
    domain = "ad.local",
    host = "smb.ad.local",
    port = 445,
  })
end

local origFs = _G.__smb_orig_fs
if not origFs then
  origFs = {}
  for k, v in pairs(fs) do
    if type(v) == "function" then origFs[k] = v end
  end
  _G.__smb_orig_fs = origFs
end

-- ================= Verbindung & Cache =================
local sock = nil
local statCache = {} -- netPath -> { data, ts }
local listCache = {} -- netPath -> { entries, ts }
local busy = false

local function nowMs() return os.epoch("utc") end

local function normPfad(p)
  local c = origFs.combine("", tostring(p or ""))
  return c
end

local function istNetPfad(p)
  local n = normPfad(p)
  return n == "net" or n:sub(1, 4) == "net/"
end

local function netRelativ(p)
  local n = normPfad(p)
  if n == "net" then return "" end
  return n:sub(5) -- nach "net/"
end

function C.clearCache()
  statCache = {}
  listCache = {}
end

local function invalidierePfad(p)
  local rel = netRelativ(p)
  statCache[rel] = nil
  listCache[rel] = nil
  local parent = origFs.getDir(rel)
  if parent == "." then parent = "" end
  listCache[parent] = nil
end

-- ================= Zeitlimit =================
-- Zeitbudget je Coroutine (z. B. Profil sichern beim Sperren): Netz-
-- Wartezeiten werden darauf gekuerzt, danach scheitern Aufrufe sofort.
-- Ohne Limit gelten die normalen Zeiten (Verbinden 6 s, Antwort 15 s).
local fristen = setmetatable({}, { __mode = "k" })

local function restzeit()
  local f = fristen[coroutine.running()]
  return f and (f - os.clock()) or nil
end

local function abgelaufen()
  local rest = restzeit()
  return rest ~= nil and rest <= 0
end

local function wartezeit(normal)
  local rest = restzeit()
  if not rest then return normal end
  return math.max(0.1, math.min(normal, rest))
end

-- fn(...) mit hoechstens `sekunden` fuer alle SMB-Zugriffe ausfuehren.
-- Rueckgabe wie pcall: ok, Ergebnisse bzw. Fehler.
function C.mitZeitlimit(sekunden, fn, ...)
  local co = coroutine.running()
  local vorher = fristen[co]
  local neu = os.clock() + sekunden
  if vorher and vorher < neu then neu = vorher end   -- verschachtelt: engeres Limit
  fristen[co] = neu
  local erg = table.pack(pcall(fn, ...))
  fristen[co] = vorher
  return table.unpack(erg, 1, erg.n)
end

local function verbindung()
  if sock and sock:offen() then return sock end
  local cfg = ladeCfg()
  local host, port = proto.resolveService(ip, "_smb._tcp." .. cfg.domain, cfg.host, cfg.port)
  local s, err = proto.verbinde(ip, host, port, wartezeit(6))
  if not s then return nil, err end
  sock = s
  return sock
end

local function rpc(req)
  local tok = ad.getToken()
  if not tok then return nil, "Nicht angemeldet" end
  -- Ein Aufruf zur Zeit (eine Verbindung); mit Zeitlimit nur begrenzt warten
  while busy do
    if abgelaufen() then return nil, "Zeitlimit ueberschritten" end
    krypto.yield()
  end
  if abgelaufen() then return nil, "Zeitlimit ueberschritten" end
  busy = true
  req.id = proto.nextReqId()
  req.token = tok

  local function versuch()
    local s, err = verbindung()
    if not s then return nil, err end
    local ok, sErr = proto.sendMsg(s, req)
    if not ok then
      s:schliessen(true); sock = nil
      return nil, sErr
    end
    while true do
      local resp, rErr = proto.recvMsg(s, wartezeit(15))
      if not resp then
        -- Keine Antwort: Verbindung verwerfen (eine spaete Antwort darf nicht
        -- beim naechsten Aufruf ankommen), ohne auf die Gegenseite zu warten
        s:schliessen(true); sock = nil
        return nil, rErr
      end
      -- Antwort auf eine fruehere, abgebrochene Anfrage: ueberspringen
      if resp.id == req.id then return resp end
    end
  end

  -- Bricht der Aufruf mit einem Fehler ab (z. B. Strg+T im Programm), busy
  -- freigeben - sonst haengt danach jeder Zugriff auf /net - und die
  -- Verbindung verwerfen, auf der die Antwort noch aussteht
  local ok, resp, err = pcall(function()
    local r, e = versuch()
    if not r and not abgelaufen() then
      r, e = versuch()   -- einmaliger Reconnect-Versuch
    end
    return r, e
  end)
  busy = false
  if not ok then
    if sock then sock:schliessen(true); sock = nil end
    error(resp, 0)
  end
  return resp, err
end

function C.releaseAllLocks()
  if ad.getToken() then
    pcall(rpc, { op = "smb_release_locks" })
  end
  C.clearCache()
end

local function holeStat(rel)
  if rel == "" then
    return { exists = true, isDir = true, size = 0, readOnly = true }
  end
  local now = nowMs()
  local c = statCache[rel]
  if c and (now - c.ts) < CACHE_TTL then return c.data end
  local resp = rpc({ op = "smb_stat", path = rel })
  if not resp or not resp.ok then return nil end
  statCache[rel] = { data = resp, ts = now }
  return resp
end

local function holeListe(rel)
  local now = nowMs()
  local c = listCache[rel]
  if c and (now - c.ts) < CACHE_TTL then return c.entries end
  if rel == "" then
    local resp = rpc({ op = "smb_list_shares" })
    if not resp or not resp.ok then return {} end
    local names = resp.shares or {}
    listCache[""] = { entries = names, ts = now }
    for _, s in ipairs(names) do
      statCache[s] = { data = { exists = true, isDir = true, size = 0, readOnly = false }, ts = now }
    end
    return names
  end
  local resp = rpc({ op = "smb_list", path = rel })
  if not resp or not resp.ok then return {} end
  local names = {}
  for _, e in ipairs(resp.entries or {}) do
    names[#names + 1] = e.name
    local childRel = rel .. "/" .. e.name
    statCache[childRel] = {
      data = { exists = true, isDir = e.isDir, size = e.size or 0, readOnly = e.readOnly == true },
      ts = now,
    }
  end
  listCache[rel] = { entries = names, ts = now }
  return names
end

-- ================= Remote File-Handles =================
local function oeffneRemote(rel, mode)
  local bin = mode:find("b", 1, true) ~= nil
  local baseMode = mode:sub(1, 1)
  local resp, err = rpc({ op = "smb_open", path = rel, mode = mode })
  if not resp or not resp.ok then
    return nil, (resp and resp.err) or err or "Oeffnen fehlgeschlagen"
  end
  local handleId = resp.handle

  if baseMode == "r" then
    local buf = ""
    local pos = 1
    local offset = 0
    local eof = false
    local closed = false

    local function ladeMehr()
      if eof or closed then return false end
      local r = rpc({ op = "smb_read_chunk", handle = handleId, offset = offset, length = CHUNK_SIZE })
      if not r or not r.ok then eof = true; return false end
      local raw = krypto.b64Decode(r.data_b64 or "")
      offset = offset + #raw
      if #raw > 0 then buf = buf:sub(pos) .. raw; pos = 1 end
      if r.eof or #raw == 0 then eof = true end
      return #raw > 0
    end

    local h = {}
    function h.read(n)
      if closed then error("Handle geschlossen", 0) end
      if bin and not n then n = 1 end
      if not n then
        if pos > #buf and not ladeMehr() then return nil end
        local ch = buf:sub(pos, pos)
        pos = pos + 1
        return bin and ch:byte(1) or ch
      end
      while (#buf - pos + 1) < n and not eof do ladeMehr() end
      if pos > #buf then return nil end
      local out = buf:sub(pos, pos + n - 1)
      pos = pos + #out
      return out
    end
    function h.readLine(withTrailing)
      if closed then error("Handle geschlossen", 0) end
      while true do
        local nl = buf:find("\n", pos, true)
        if nl then
          local line = buf:sub(pos, withTrailing and nl or (nl - 1))
          pos = nl + 1
          return (line:gsub("\r$", ""))
        end
        if not ladeMehr() then
          if pos <= #buf then
            local rest = buf:sub(pos)
            pos = #buf + 1
            return rest
          end
          return nil
        end
      end
    end
    function h.readAll()
      if closed then error("Handle geschlossen", 0) end
      while not eof do ladeMehr() end
      local rest = buf:sub(pos)
      pos = #buf + 1
      return rest
    end
    function h.close()
      if not closed then
        closed = true
        pcall(rpc, { op = "smb_close", handle = handleId })
      end
    end
    return h
  else
    local writeBuf = {}
    local closed = false
    local function leerePuffer()
      if #writeBuf == 0 then return end
      local data = table.concat(writeBuf)
      writeBuf = {}
      local p = 1
      while p <= #data do
        local chunk = data:sub(p, p + CHUNK_SIZE - 1)
        rpc({ op = "smb_write_chunk", handle = handleId, data_b64 = krypto.b64Encode(chunk) })
        p = p + CHUNK_SIZE
      end
      invalidierePfad("net/" .. rel)
    end
    local h = {}
    function h.write(v)
      if closed then error("Handle geschlossen", 0) end
      local s = type(v) == "number" and bin and string.char(v) or tostring(v)
      writeBuf[#writeBuf + 1] = s
      if #writeBuf >= 8 then leerePuffer() end
    end
    function h.writeLine(v)
      h.write(tostring(v) .. "\n")
    end
    function h.flush()
      if not closed then leerePuffer() end
    end
    function h.close()
      if not closed then
        leerePuffer()
        closed = true
        pcall(rpc, { op = "smb_close", handle = handleId })
        invalidierePfad("net/" .. rel)
      end
    end
    return h
  end
end

-- ================= VFS-Overlay =================
local installiert = false
function C.install()
  if installiert then return end
  installiert = true

  fs.exists = function(p)
    if not istNetPfad(p) then return origFs.exists(p) end
    local st = holeStat(netRelativ(p))
    return st ~= nil and st.exists == true
  end

  fs.isDir = function(p)
    if not istNetPfad(p) then return origFs.isDir(p) end
    local st = holeStat(netRelativ(p))
    return st ~= nil and st.isDir == true
  end

  fs.isReadOnly = function(p)
    if not istNetPfad(p) then return origFs.isReadOnly(p) end
    local st = holeStat(netRelativ(p))
    return st == nil or st.readOnly == true
  end

  fs.getSize = function(p)
    if not istNetPfad(p) then return origFs.getSize(p) end
    local st = holeStat(netRelativ(p))
    return (st and st.size) or 0
  end

  fs.list = function(p)
    if not istNetPfad(p) then
      local res = origFs.list(p)
      if normPfad(p) == "" and ad.isLoggedIn() then
        local hatNet = false
        for _, n in ipairs(res) do if n == "net" then hatNet = true; break end end
        if not hatNet then res[#res + 1] = "net" end
      end
      return res
    end
    return holeListe(netRelativ(p))
  end

  fs.makeDir = function(p)
    if not istNetPfad(p) then return origFs.makeDir(p) end
    local rel = netRelativ(p)
    if rel == "" then return end
    local resp, err = rpc({ op = "smb_mkdir", path = rel })
    if not resp or not resp.ok then error((resp and resp.err) or err or "mkdir fehlgeschlagen", 0) end
    invalidierePfad(p)
  end

  fs.delete = function(p)
    if not istNetPfad(p) then return origFs.delete(p) end
    local rel = netRelativ(p)
    if rel == "" then error("Kann /net nicht loeschen", 0) end
    local resp, err = rpc({ op = "smb_delete", path = rel })
    if not resp or not resp.ok then error((resp and resp.err) or err or "delete fehlgeschlagen", 0) end
    invalidierePfad(p)
  end

  fs.open = function(p, mode)
    if not istNetPfad(p) then return origFs.open(p, mode) end
    return oeffneRemote(netRelativ(p), mode or "r")
  end

  fs.copy = function(src, dst)
    if not istNetPfad(src) and not istNetPfad(dst) then return origFs.copy(src, dst) end
    if fs.isDir(src) then
      fs.makeDir(dst)
      for _, name in ipairs(fs.list(src)) do
        fs.copy(fs.combine(src, name), fs.combine(dst, name))
      end
      return
    end
    local r, rErr = fs.open(src, "rb")
    if not r then error(rErr or "Quelle nicht lesbar", 0) end
    local w, wErr = fs.open(dst, "wb")
    if not w then r.close(); error(wErr or "Ziel nicht schreibbar", 0) end
    while true do
      local chunk = r.read(CHUNK_SIZE)
      if not chunk then break end
      w.write(chunk)
      krypto.yield()
    end
    r.close()
    w.close()
  end

  fs.move = function(src, dst)
    if not istNetPfad(src) and not istNetPfad(dst) then return origFs.move(src, dst) end
    if istNetPfad(src) and istNetPfad(dst) then
      local resp, err = rpc({ op = "smb_move", src = netRelativ(src), dst = netRelativ(dst) })
      if not resp or not resp.ok then error((resp and resp.err) or err or "move fehlgeschlagen", 0) end
      invalidierePfad(src)
      invalidierePfad(dst)
      return
    end
    fs.copy(src, dst)
    fs.delete(src)
  end

  fs.attributes = function(p)
    if not istNetPfad(p) then return origFs.attributes(p) end
    local st = holeStat(netRelativ(p))
    if not st or not st.exists then error("Datei nicht gefunden: " .. tostring(p), 0) end
    return {
      size = st.size or 0,
      isDir = st.isDir == true,
      isReadOnly = st.readOnly == true,
      created = 0,
      modification = 0,
    }
  end
end

-- Hintergrund-Daemon fuer Lock-Verlaengerung und Event-Reaktion
function C.daemon()
  C.install()
  local renewTimer = os.startTimer(25)
  while true do
    local e, a = os.pullEvent()
    if e == "timer" and a == renewTimer then
      renewTimer = os.startTimer(25)
      if ad.getToken() and not busy then
        pcall(rpc, { op = "smb_lock_renew" })
      end
    elseif e == "ad_logout" or e == "smb_release_locks" then
      C.releaseAllLocks()
    end
  end
end

return C
