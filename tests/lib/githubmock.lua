-- tests/lib/githubmock.lua - nachgebautes GitHub fuer die Tests (kein Internet)
--
--   local G = require("githubmock")
--   local gh = G.neu("test/apps", "main")
--   gh:commit({ ["pfad"] = "inhalt", ... }, "Nachricht", "2026-12-01T10:00:00Z")
--   _G.http = gh:http()           -- ersetzt http.get
--   gh.zaehler                    -- { api, roh, nichtGeaendert }
--   gh.rest = 1                   -- Limit vortaeuschen (sonst 60 minus Abfragen)
--
-- Nachgebaut: git/ref/heads/<zweig> (mit ETag, 304 bei If-None-Match),
-- git/commits/<sha>, git/trees/<sha>?recursive=1 (Baum- oder Commit-SHA),
-- raw.githubusercontent.com/<repo>/<commit>/<pfad> und die Kopfzeilen
-- X-RateLimit-Remaining/-Reset in gemischter Schreibweise.
-- SHAs: 40 Hex-Zeichen aus BLAKE3 statt SHA-1. Gleiche Inhalte ergeben auf
-- jedem Rechner dieselben SHAs (Spiegel und Client bauen dasselbe Repo).
local blake3 = require("ccryptolib.blake3")

local G = {}

local function hex(s)
  return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

local function sha(art, inhalt)
  return hex(blake3.digest(art .. " " .. #inhalt .. "\0" .. inhalt, 20))
end

local function kopie(t)
  local k = {}
  for a, b in pairs(t) do k[a] = b end
  return k
end

-- Antwort-Objekt wie bei CC-http
local function antwort(code, text, kopf)
  local gelesen = false
  return {
    readAll = function()
      if gelesen then return nil end
      gelesen = true
      return text or ""
    end,
    close = function() end,
    getResponseCode = function() return code end,
    getResponseHeaders = function() return kopf end,
  }
end

local Repo = {}
Repo.__index = Repo

function G.neu(repo, zweig)
  return setmetatable({
    repo = repo, zweig = zweig or "main", commits = {}, baeume = {}, kopf = nil,
    zaehler = { api = 0, roh = 0, nichtGeaendert = 0 }, rest = nil, protokoll = {},
  }, Repo)
end

-- datum = Commit-Zeit (committer), autorDatum = Autorzeit (Standard: datum)
function Repo:commit(dateien, nachricht, datum, autorDatum)
  local blobs, namen = {}, {}
  for p, inhalt in pairs(dateien) do
    blobs[p] = sha("blob", inhalt)
    namen[#namen + 1] = p
  end
  table.sort(namen)
  local teile = {}
  for _, p in ipairs(namen) do teile[#teile + 1] = p .. "=" .. blobs[p] end
  local baum = sha("tree", table.concat(teile, "\n"))
  local c = sha("commit", baum .. "\n" .. tostring(self.kopf) .. "\n" .. nachricht .. "\n" .. datum)
  self.commits[c] = { sha = c, baum = baum, dateien = kopie(dateien), blobs = blobs, namen = namen,
                      nachricht = nachricht, datum = datum, autorDatum = autorDatum or datum,
                      eltern = self.kopf }
  self.baeume[baum] = c
  self.kopf = c
  return c
end

local function etag(c) return '"' .. c:sub(1, 24) .. '"' end

function Repo:limitKopf(extra)
  local k = kopie(extra or {})
  local rest = self.rest or math.max(0, 60 - (self.zaehler.api - self.zaehler.nichtGeaendert))
  k["X-RateLimit-Limit"] = "60"
  k["X-RateLimit-Remaining"] = tostring(rest)
  k["X-RateLimit-Reset"] = tostring(math.floor(os.epoch("utc") / 1000) + 3600)
  return k
end

local function nichtGefunden(kopf)
  return nil, "Not Found", antwort(404, '{"message":"Not Found"}', kopf)
end

function Repo:api(rest, anfrageKopf)
  self.zaehler.api = self.zaehler.api + 1
  local ref = rest:match("^/git/ref/heads/(.+)$")
  if ref then
    local c = ref == self.zweig and self.kopf
    if not c then return nichtGefunden(self:limitKopf()) end
    local kopf = self:limitKopf({ ETag = etag(c) })
    local wenn
    for k, v in pairs(anfrageKopf) do if tostring(k):lower() == "if-none-match" then wenn = v end end
    if wenn == etag(c) then
      self.zaehler.nichtGeaendert = self.zaehler.nichtGeaendert + 1
      return antwort(304, "", kopf)
    end
    return antwort(200, textutils.serializeJSON({
      ref = "refs/heads/" .. self.zweig, object = { sha = c, type = "commit" },
    }), kopf)
  end
  local csha = rest:match("^/git/commits/(%x+)$")
  if csha then
    local c = self.commits[csha]
    if not c then return nichtGefunden(self:limitKopf()) end
    return antwort(200, textutils.serializeJSON({
      sha = c.sha, message = c.nachricht, tree = { sha = c.baum },
      author = { name = "Test", date = c.autorDatum }, committer = { name = "Test", date = c.datum },
      parents = c.eltern and { { sha = c.eltern } } or nil,
    }), self:limitKopf())
  end
  local tsha = rest:match("^/git/trees/(%x+)%?recursive=1$")
  if tsha then
    local c = self.commits[tsha] or self.commits[self.baeume[tsha] or ""]
    if not c then return nichtGefunden(self:limitKopf()) end
    local eintraege, ordner = {}, {}
    for _, p in ipairs(c.namen) do
      local teil = ""
      for name in p:gmatch("([^/]+)/") do
        teil = teil == "" and name or (teil .. "/" .. name)
        if not ordner[teil] then
          ordner[teil] = true
          eintraege[#eintraege + 1] = { path = teil, mode = "040000", type = "tree", sha = sha("tree", teil) }
        end
      end
      eintraege[#eintraege + 1] = { path = p, mode = "100644", type = "blob", sha = c.blobs[p],
                                    size = #c.dateien[p] }
    end
    return antwort(200, textutils.serializeJSON({ sha = c.baum, tree = eintraege, truncated = false }),
      self:limitKopf())
  end
  return nichtGefunden(self:limitKopf())
end

function Repo:roh(rest)
  self.zaehler.roh = self.zaehler.roh + 1
  local csha, pfad = rest:match("^(%x+)/(.+)$")
  local c = csha and self.commits[csha]
  if not c then return nichtGefunden({}) end
  pfad = pfad:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
  local inhalt = c.dateien[pfad]
  if not inhalt then return nichtGefunden({}) end
  -- kurz[pfad]: einmal ein Byte zu wenig liefern (abgebrochene Uebertragung)
  if self.kurz and self.kurz[pfad] then
    self.kurz[pfad] = nil
    return antwort(200, inhalt:sub(1, -2), {})
  end
  return antwort(200, inhalt, {})
end

function Repo:bearbeite(url, kopf)
  self.protokoll[#self.protokoll + 1] = url
  local apiPraefix = "https://api.github.com/repos/" .. self.repo
  local rohPraefix = "https://raw.githubusercontent.com/" .. self.repo .. "/"
  if url:sub(1, #apiPraefix) == apiPraefix then return self:api(url:sub(#apiPraefix + 1), kopf) end
  if url:sub(1, #rohPraefix) == rohPraefix then return self:roh(url:sub(#rohPraefix + 1)) end
  return nil, "Unbekannte Adresse", antwort(404, "", {})
end

-- Ersatz fuer die http-API (nur get, wie es update.lua und gitspiegel.lua brauchen)
function Repo:http()
  local selbst = self
  return {
    get = function(anfrage, kopfzeilen)
      local url, kopf = anfrage, kopfzeilen
      if type(anfrage) == "table" then url, kopf = anfrage.url, anfrage.headers end
      -- wie echtes HTTP: einmal abgeben, waehrend die Antwort "unterwegs" ist
      os.queueEvent("githubmock")
      os.pullEvent("githubmock")
      return selbst:bearbeite(tostring(url), kopf or {})
    end,
    checkURL = function() return true end,
  }
end

-- ================= Beispiel-Repo fuer das Szenario gitspiegel =================
local function lies(pfad)
  local f = fs.open(pfad, "rb")
  local t = f.readAll()
  f.close()
  return t
end

local PAKETE_A = [[
return {
  basis = { text = "Updater", intern = true, dateien = { "update.lua" } },
  hallo = { text = "Hallo-Programm", geraet = "computer",
            dateien = { "hallo.lua", "lib/gruss.lua", "lizenz.txt", "alt.lua" }, braucht = { "gross" } },
  gross = { text = "Grosse Datei", intern = true, dateien = { "gross.lua" } },
  netz = { text = "Echte Netzdateien (Pack-Test)", dateien = { "ipstack.lua", "cttp.lua", "tls.lua" } },
}
]]

local PAKETE_B = PAKETE_A:gsub('"alt%.lua"', '"neu.lua"')

-- Stand A: echte Dateien (update.lua, ipstack.lua, ...) und Testdateien mit
-- Umlauten, allen 256 Bytewerten und viel Wiederholung
function G.beispiel()
  local gh = G.neu("test/apps", "main")
  local bytes = {}
  for i = 0, 255 do bytes[#bytes + 1] = string.char(i) end
  local zeilen = {}
  for i = 1, 400 do zeilen[i] = string.format("-- Zeile %03d: immer wieder derselbe Text zum Packen\n", i) end
  gh.a = {
    ["pakete.lua"] = PAKETE_A,
    ["update.lua"] = lies("/Apps/update.lua"),
    ["hallo.lua"] = 'print("Hallo vom Stand A")\n',
    ["lib/gruss.lua"] = 'return "Gruss"\n',
    ["lizenz.txt"] = "Lizenz: Gr\195\188\195\159e und \226\130\172, dazu alle Bytes:\n" .. table.concat(bytes) .. "\n",
    ["gross.lua"] = table.concat(zeilen),
    ["alt.lua"] = "-- wird mit Stand B entfernt\n",
    ["ipstack.lua"] = lies("/Apps/ipstack.lua"),
    ["cttp.lua"] = lies("/Apps/cttp.lua"),
    ["tls.lua"] = lies("/Apps/tls.lua"),
    ["README.md"] = "# Test\nNicht in pakete.lua, wird nicht gespiegelt.\n",
    ["tests/probe.lua"] = "-- nicht in pakete.lua\n",
  }
  gh.commitA = gh:commit(gh.a, "Stand A", "2026-12-01T10:00:00Z")
  return gh
end

-- Stand B: hallo.lua geaendert, alt.lua entfernt, neu.lua dazu
function G.mitB(gh)
  gh.b = kopie(gh.a)
  gh.b["pakete.lua"] = PAKETE_B
  gh.b["hallo.lua"] = 'print("Hallo vom Stand B")\n'
  gh.b["alt.lua"] = nil
  gh.b["neu.lua"] = 'print("neu in Stand B")\n'
  gh.commitB = gh:commit(gh.b, "Stand B: hallo geaendert, alt raus, neu dazu", "2026-12-01T11:00:00Z")
  return gh.commitB
end

-- Stand C: nur lib/gruss.lua geaendert. Wie nach einem Rebase: Autorzeit vor
-- A und B, Commit-Zeit danach (update darf C nicht fuer aelter halten)
function G.mitC(gh)
  gh.c = kopie(gh.b)
  gh.c["lib/gruss.lua"] = 'return "Gruss aus Stand C"\n'
  gh.commitC = gh:commit(gh.c, "Stand C", "2026-12-01T12:00:00Z", "2026-12-01T09:00:00Z")
  return gh.commitC
end

-- Stand D folgt auf B (nach dem Force-Push zurueck auf B), mit einer
-- Commit-Zeit weit in der Zukunft (die Uhr des Committers geht vor)
function G.mitD(gh)
  gh.kopf = gh.commitB
  gh.d = kopie(gh.b)
  gh.d["lib/gruss.lua"] = 'return "Gruss aus Stand D"\n'
  gh.commitD = gh:commit(gh.d, "Stand D", "2099-01-01T00:00:00Z")
  return gh.commitD
end

-- Stand E: wieder mit richtiger Zeit, spaeter als B
function G.mitE(gh)
  gh.e = kopie(gh.d)
  gh.e["lib/gruss.lua"] = 'return "Gruss aus Stand E"\n'
  gh.commitE = gh:commit(gh.e, "Stand E", "2026-12-01T13:00:00Z")
  return gh.commitE
end

-- Stand F: hallo.lua geaendert (fuer abgebrochene Uebertragungen)
function G.mitF(gh)
  gh.f = kopie(gh.e)
  gh.f["hallo.lua"] = 'print("Hallo vom Stand F")\n'
  gh.commitF = gh:commit(gh.f, "Stand F", "2026-12-01T14:30:00Z")
  return gh.commitF
end

G.sha = sha
return G
