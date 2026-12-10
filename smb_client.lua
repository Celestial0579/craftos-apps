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
    -- Sekunden ohne Zugriff, nach denen ein offenes Handle aufgegeben wird
    -- (sein Lock wird nicht mehr verlaengert; 0 = nie)
    handleLeerlauf = 600,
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

-- ================= Offene Handles =================
-- Der Client verlaengert nur die Locks seiner offenen Handles (Daemon,
-- C.wartung). Ein Handle gilt nicht mehr als offen, wenn
--   * das Programm es geschlossen hat,
--   * kein Programm es mehr referenziert (Strg+T, vergessenes close: die
--     Garbage Collection raeumt es weg, hier nur schwach referenziert),
--   * es laenger als handleLeerlauf Sekunden (/etc/smb.cfg) unbenutzt war,
--   * ein Zugriff darauf gescheitert ist.
-- Dann soll der Server es verwerfen (smb_close mit verwerfen = true; beim
-- Schreiben bleibt die alte Datei). Das geht vor dem naechsten Oeffnen,
-- Loeschen oder Verschieben bzw. bei der naechsten Wartung raus; klappt es
-- nicht, laeuft der Lock am Server nach lockTtl ab. Ein abgebrochenes
-- smb_open (keine Antwort, Strg+T) wird ueber seine Kennung "ref" verworfen.
-- Der Zustand ist global, damit auch eine zweite Instanz des Moduls (eigenes
-- require eines Programms) vom Daemon des Desktops mitversorgt wird.
local zustand = _G.__smb_handles
if not zustand then
  zustand = { offene = {}, verwerfen = {}, naechsteWartung = 0 }
  _G.__smb_handles = zustand
end
local zustaende = setmetatable({}, { __mode = "k" }) -- Handle-Tabelle -> st
local LEERLAUF = 600 -- s, Standard fuer handleLeerlauf

local function bald()
  zustand.naechsteWartung = math.min(zustand.naechsteWartung, os.clock() + 1)
end

-- Handle aus der Liste der offenen nehmen; verwerfenLassen = der Server
-- soll es ohne Speichern schliessen
local function vergiss(st, verwerfenLassen)
  zustand.offene[st] = nil
  st.geschlossen = true
  if verwerfenLassen and st.token then
    zustand.verwerfen[#zustand.verwerfen + 1] = { token = st.token, handle = st.handle, ref = st.ref }
    bald()
  end
end

-- Liegengebliebene Handles beim Server verwerfen lassen (nur die der
-- aktuellen Sitzung; die einer alten Sitzung raeumt der Server selbst ab)
local function meldeVerworfene()
  local liste = zustand.verwerfen
  while true do
    local tok = ad.getToken()
    for i = #liste, 1, -1 do
      if liste[i].token ~= tok then table.remove(liste, i) end
    end
    local v = liste[1]
    if not v then return end
    local req = { op = "smb_close", verwerfen = true }
    if v.handle then req.handle = v.handle else req.ref = v.ref end
    local ok, resp = pcall(rpc, req)
    if not ok then error(resp, 0) end -- Abbruch (Strg+T): Eintrag bleibt
    if not resp then return end        -- keine Antwort: spaeter noch einmal
    for i = 1, #liste do
      if liste[i] == v then table.remove(liste, i); break end
    end
  end
end

local function fehlerText(ok, a, b)
  if not ok then return tostring(a) end
  return tostring((a and a.err) or b or "keine Antwort")
end

-- ================= Remote File-Handles =================
local function oeffneRemote(rel, mode)
  local bin = mode:find("b", 1, true) ~= nil
  local baseMode = mode:sub(1, 1)
  meldeVerworfene()
  local tok = ad.getToken()
  local ref = krypto.randomHex(8)
  local okR, resp, err = pcall(rpc, { op = "smb_open", path = rel, mode = mode, ref = ref })
  if not okR or not resp then
    -- Abgebrochen oder keine Antwort: Der Server hat das Handle vielleicht
    -- trotzdem angelegt (samt Lock) - verwerfen lassen
    if tok then vergiss({ token = tok, ref = ref }, true) end
    if not okR then error(resp, 0) end
    return nil, err or "Oeffnen fehlgeschlagen"
  end
  if not resp.ok then
    return nil, resp.err or "Oeffnen fehlgeschlagen"
  end

  local ttl = tonumber(resp.lockTtl) or 60
  local st = {
    handle = resp.handle, lockToken = resp.lockToken, token = tok, ttl = ttl,
    zuletzt = os.clock(), anker = setmetatable({}, { __mode = "v" }),
  }
  -- Vor jedem Zugriff: noch offen? (sonst Fehler wie bei fs-Handles)
  local function pruefe()
    if st.geschlossen then error(st.fehler or "Handle geschlossen", 0) end
    st.zuletzt = os.clock()
  end
  -- Gescheiterter Zugriff: Handle aufgeben (Server verwirft es) und melden
  local function scheitert(was, ok, a, b)
    st.fehler = was .. " fehlgeschlagen: " .. fehlerText(ok, a, b)
    vergiss(st, true)
    if not ok then error(a, 0) end -- z. B. Strg+T unveraendert weitergeben
    error(st.fehler, 0)
  end

  local h = {}
  if baseMode == "r" then
    local buf = ""
    local pos = 1
    local offset = 0
    local eof = false

    -- Lesefehler melden (nicht als Dateiende: sonst saehe ein Programm nur
    -- einen Teil der Datei und hielte ihn fuer vollstaendig)
    local function ladeMehr()
      if eof then return false end
      local ok, r, rErr = pcall(rpc, { op = "smb_read_chunk", handle = st.handle, offset = offset, length = CHUNK_SIZE })
      if not (ok and r and r.ok) then scheitert("Lesen", ok, r, rErr) end
      local raw = krypto.b64Decode(r.data_b64 or "")
      offset = offset + #raw
      if #raw > 0 then buf = buf:sub(pos) .. raw; pos = 1 end
      if r.eof or #raw == 0 then eof = true end
      return #raw > 0
    end

    function h.read(n)
      pruefe()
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
      pruefe()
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
      pruefe()
      while not eof do ladeMehr() end
      local rest = buf:sub(pos)
      pos = #buf + 1
      return rest
    end
    function h.close()
      if st.geschlossen then return end
      -- Lesen: nichts zu speichern. Ohne Antwort soll der Server verwerfen.
      local ok, r = pcall(rpc, { op = "smb_close", handle = st.handle })
      vergiss(st, not (ok and r))
    end
  else
    local writeBuf = {}
    local function leerePuffer()
      if #writeBuf == 0 then return end
      local data = table.concat(writeBuf)
      writeBuf = {}
      local p = 1
      while p <= #data do
        local chunk = data:sub(p, p + CHUNK_SIZE - 1)
        local ok, r, wErr = pcall(rpc, { op = "smb_write_chunk", handle = st.handle, data_b64 = krypto.b64Encode(chunk) })
        if not (ok and r and r.ok) then scheitert("Schreiben", ok, r, wErr) end
        p = p + CHUNK_SIZE
      end
    end
    function h.write(v)
      pruefe()
      local s = type(v) == "number" and bin and string.char(v) or tostring(v)
      writeBuf[#writeBuf + 1] = s
      if #writeBuf >= 8 then leerePuffer() end
    end
    function h.writeLine(v)
      h.write(tostring(v) .. "\n")
    end
    function h.flush()
      pruefe()
      leerePuffer()
    end
    -- Erst smb_close speichert die Datei am Server; scheitert es, bleibt
    -- dort die alte Datei und close meldet einen Fehler
    function h.close()
      if st.geschlossen then return end
      leerePuffer()
      local ok, r, cErr = pcall(rpc, { op = "smb_close", handle = st.handle })
      invalidierePfad("net/" .. rel)
      if not (ok and r and r.ok) then scheitert("Speichern", ok, r, cErr) end
      vergiss(st, false)
    end
  end

  st.anker.h = h
  zustaende[h] = st
  zustand.offene[st] = true
  -- kurze Lock-Zeit am Server: rechtzeitig verlaengern
  zustand.naechsteWartung = math.min(zustand.naechsteWartung, os.clock() + math.max(1, ttl / 3))
  return h
end

-- Schreib-Handle ohne Speichern aufgeben (z. B. Kopieren gescheitert)
local function verwirf(h)
  local st = h and zustaende[h]
  if st and not st.geschlossen then
    st.fehler = "Handle verworfen"
    vergiss(st, true)
  end
end

-- Wartung (Daemon, alle 25 s bzw. ein Drittel der Lock-Zeit): verwaiste
-- Handles verwerfen, die Locks der offenen verlaengern
function C.wartung()
  local jetzt = os.clock()
  local leerlauf = tonumber(ladeCfg().handleLeerlauf) or LEERLAUF
  local tok = ad.getToken()
  local lts, kuerzeste = {}, nil
  for st in pairs(zustand.offene) do
    if st.anker.h == nil then
      vergiss(st, true)
    elseif st.token ~= tok then
      st.fehler = "Sitzung beendet"
      vergiss(st, false)
    elseif leerlauf > 0 and jetzt - st.zuletzt > leerlauf then
      st.fehler = "Handle war laenger als " .. leerlauf .. " s unbenutzt - Datei wieder freigegeben"
      vergiss(st, true)
    else
      lts[#lts + 1] = st.lockToken
      kuerzeste = math.min(kuerzeste or st.ttl, st.ttl)
    end
  end
  zustand.naechsteWartung = jetzt + (kuerzeste and math.max(1, math.min(25, kuerzeste / 3)) or 25)
  if not tok then return end
  meldeVerworfene()
  -- Leere Liste = nur Lebenszeichen (haelt die Verbindung offen)
  local ok, resp = pcall(rpc, { op = "smb_lock_renew", lockTokens = lts })
  if not ok then error(resp, 0) end
  if resp and resp.ok and type(resp.fehlend) == "table" then
    -- Locks, die der Server nicht mehr kennt (abgelaufen): Handles sind zu
    local weg = {}
    for _, lt in pairs(resp.fehlend) do weg[lt] = true end
    for st in pairs(zustand.offene) do
      if weg[st.lockToken] then
        st.fehler = "Datei-Sperre abgelaufen - Handle geschlossen"
        vergiss(st, false)
      end
    end
  end
end

-- Abmelden/Sperren: alle Handles und Locks dieser Sitzung beim Server
-- freigeben (nicht gespeichertes Schreiben verwirft der Server)
function C.releaseAllLocks()
  for st in pairs(zustand.offene) do
    st.fehler = "Netzlaufwerk getrennt (abgemeldet oder gesperrt)"
    vergiss(st, false)
  end
  local liste = zustand.verwerfen
  for i = #liste, 1, -1 do liste[i] = nil end
  if ad.getToken() then
    pcall(rpc, { op = "smb_release_locks" })
  end
  C.clearCache()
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
    meldeVerworfene()   -- eigene liegengebliebene Locks zuerst freigeben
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
    local ok, fehler = pcall(function()
      while true do
        local chunk = r.read(CHUNK_SIZE)
        if not chunk then break end
        w.write(chunk)
        krypto.yield()
      end
    end)
    pcall(r.close)
    if not ok then
      -- Abbruch: das Ziel nicht halb speichern
      verwirf(w)
      pcall(w.close)
      error(fehler, 0)
    end
    w.close()
  end

  fs.move = function(src, dst)
    if not istNetPfad(src) and not istNetPfad(dst) then return origFs.move(src, dst) end
    if istNetPfad(src) and istNetPfad(dst) then
      meldeVerworfene()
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

-- Hintergrund-Daemon: Wartung (Locks der offenen Handles verlaengern,
-- verwaiste verwerfen), sobald faellig - Takt 1 s, damit auch eine kurze
-- Lock-Zeit am Server rechtzeitig verlaengert wird
function C.daemon()
  C.install()
  local takt = os.startTimer(1)
  while true do
    local e, a = os.pullEvent()
    if e == "timer" and a == takt then
      takt = os.startTimer(1)
      if ad.getToken() and not busy and os.clock() >= zustand.naechsteWartung then
        pcall(C.wartung)
      end
    elseif e == "ad_logout" or e == "smb_release_locks" then
      C.releaseAllLocks()
    end
  end
end

return C
