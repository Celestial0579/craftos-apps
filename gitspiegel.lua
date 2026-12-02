-- gitspiegel.lua - Git-Spiegel fuer das CC-Netz
--
--   gitspiegel [name]            z. B.  gitspiegel git.mc
--
-- Holt regelmaessig den Stand eines GitHub-Repos (Standard: craftos-apps,
-- Zweig main) und liefert ihn an alle Computer im Netz aus - auch an solche
-- ohne HTTP. update.lua fragt zuerst hier (Name git.mc), erst dann GitHub.
-- So geht pro Takt nur eine Abfrage an GitHub statt eine pro Computer (ohne
-- Anmeldung erlaubt GitHub 60 Abfragen pro Stunde und Server-IP).
--
-- Ablauf je Takt (Standard 5 Minuten):
--   1. Zweig abfragen (git/ref, mit ETag; unveraendert = Antwort 304)
--   2. nur bei neuem Commit: Commit und Dateibaum (2 Abfragen), dann die
--      geaenderten Dateien ueber raw.githubusercontent.com (kein API-Limit)
-- Gespiegelt werden pakete.lua und alle Dateien darin (das, was update.lua
-- braucht). Jeder Inhalt liegt einmal gepackt unter seiner Git-SHA, die
-- Versionen teilen sich also unveraenderte Dateien.
--
-- Ausliefern (TCP 80, mit /etc/tls_server.key zusaetzlich CTTPS auf 443):
--   /                    Uebersicht fuer den Browser (Versionen, Dateien)
--   /stand               aktueller Stand als JSON (?stand=<commit>, ?repo=, ?zweig=)
--   /staende             gespeicherte Versionen als JSON
--   /objekt/<sha>        Dateiinhalt nach Git-SHA
--   /datei/<pfad>        Dateiinhalt nach Pfad (?stand=<commit>)
--   /commit/<sha>        Dateiliste eines Stands fuer den Browser
--
-- Einstellungen: /etc/gitspiegel.cfg (wird beim ersten Start angelegt)
--   name      DNS-Name (Standard git.mc)
--   takt      Sekunden zwischen zwei Abfragen (Standard 300)
--   versionen wie viele Staende aufgehoben werden (Standard 5)
--   repos     { { repo = "besitzer/name", zweig = "main" }, ... }
--   pakete    nil = alle Pakete spiegeln, sonst Liste der Paketnamen
-- Daten: /gitspiegel/<besitzer>_<name>_<zweig>/ (staende, etag, objekte/)
-- Ein anderes Programm auf diesem Rechner kann mit
-- os.queueEvent("gitspiegel_jetzt") sofort einen Abgleich ausloesen.

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local ip = require("ipstack")
local cttp = require("cttp")
local args = { ... }

local CFG = "/etc/gitspiegel.cfg"
local DATEN = "/gitspiegel"
local API = "https://api.github.com"
local ROH = "https://raw.githubusercontent.com"
local KOPF = { ["User-Agent"] = "craftos-apps-gitspiegel", ["Accept"] = "application/vnd.github+json" }

-- ================= Dateien =================
local function lies(pfad, binaer)
  if not fs.exists(pfad) or fs.isDir(pfad) then return nil end
  local f = fs.open(pfad, binaer and "rb" or "r")
  if not f then return nil end
  local t = f.readAll()
  f.close()
  return t
end

-- erst Nebendatei, dann tauschen: ein Absturz hinterlaesst keine halbe Datei
local function schreibe(pfad, text, binaer)
  local dir = fs.getDir(pfad)
  if dir ~= "" and not fs.exists(dir) then fs.makeDir(dir) end
  local neu = pfad .. ".neu"
  local f = fs.open(neu, binaer and "wb" or "w")
  f.write(text)
  f.close()
  if fs.exists(pfad) then fs.delete(pfad) end
  fs.move(neu, pfad)
end

local function ladeTabelle(pfad)
  local t = lies(pfad)
  local d = t and textutils.unserialize(t)
  return type(d) == "table" and d or nil
end

-- ================= Einstellungen =================
local cfg = ladeTabelle(CFG) or {}
local neuAngelegt = not fs.exists(CFG)
if args[1] then cfg.name = args[1]:lower() end
cfg.name = cfg.name or "git.mc"
cfg.takt = tonumber(cfg.takt) or 300
cfg.versionen = math.max(1, tonumber(cfg.versionen) or 5)
if type(cfg.repos) ~= "table" or #cfg.repos == 0 then
  cfg.repos = { { repo = "Celestial0579/craftos-apps", zweig = "main" } }
end
if neuAngelegt or args[1] then schreibe(CFG, textutils.serialize(cfg)) end
local TAKT = math.max(5, cfg.takt)

-- ================= Packen (LZ77) =================
-- Format: "r" .. Inhalt (ungepackt) oder "z" .. Bausteine:
--   Byte < 128:  (Byte+1) Zeichen folgen unveraendert
--   Byte >= 128: Wiederholung, Laenge Byte-125 (3..130), dann 2 Byte Abstand
local function atme()
  os.queueEvent("gitspiegel_atmen")
  os.pullEvent("gitspiegel_atmen")
end

local function packe(s)
  local n = #s
  local aus, an = {}, 0
  local kopf, vorher = {}, {}
  local litStart = 1
  local function literale(bis)
    local i = litStart
    while i <= bis do
      local j = math.min(bis, i + 127)
      an = an + 1
      aus[an] = string.char(j - i) .. s:sub(i, j)
      i = j + 1
    end
  end
  local function merke(i)
    if i + 2 <= n then
      local a, b, c = s:byte(i, i + 2)
      local k = a * 65536 + b * 256 + c
      vorher[i] = kopf[k]
      kopf[k] = i
    end
  end
  -- 'arbeit' zaehlt Vergleiche: regelmaessig abgeben, sonst bricht CC das
  -- Programm ab ("Too long without yielding")
  local i, arbeit = 1, 0
  while i <= n do
    local bestL, bestD = 0, 0
    if i + 2 <= n then
      local a, b, c = s:byte(i, i + 2)
      local p = kopf[a * 65536 + b * 256 + c]
      local maxL = math.min(130, n - i + 1)
      local versuche = 0
      while p and versuche < 16 do
        local d = i - p
        if d > 65535 then break end
        local l = 3
        while l < maxL and s:byte(p + l) == s:byte(i + l) do l = l + 1 end
        arbeit = arbeit + l
        if l > bestL then
          bestL, bestD = l, d
          if l >= maxL then break end
        end
        p = vorher[p]
        versuche = versuche + 1
      end
    end
    if bestL >= 3 then
      literale(i - 1)
      an = an + 1
      aus[an] = string.char(125 + bestL, math.floor(bestD / 256), bestD % 256)
      for j = i, i + bestL - 1 do merke(j) end
      i = i + bestL
      litStart = i
    else
      merke(i)
      i = i + 1
    end
    arbeit = arbeit + 4
    if arbeit > 100000 then
      atme()
      arbeit = 0
    end
  end
  literale(n)
  local z = table.concat(aus)
  if #z >= n then return "r" .. s end
  return "z" .. z
end

local function entpacke(z)
  local art = z:sub(1, 1)
  if art == "r" then return z:sub(2) end
  if art ~= "z" then return nil end
  local aus, an = {}, 0
  local i, n = 2, #z
  while i <= n do
    local c = z:byte(i)
    if c < 128 then
      for k = i + 1, i + c + 1 do
        an = an + 1
        aus[an] = z:sub(k, k)
      end
      i = i + c + 2
    else
      local d = z:byte(i + 1) * 256 + z:byte(i + 2)
      if d < 1 or d > an then return nil end
      for _ = 1, c - 125 do
        an = an + 1
        aus[an] = aus[an - d]
      end
      i = i + 3
    end
  end
  return table.concat(aus)
end

-- ================= Ablage je Repo =================
-- Die Liste der Staende liegt gepackt: die Versionen aehneln sich stark.
local function ladeStaende(ordner)
  local z = lies(fs.combine(ordner, "staende"), true)
  if not z then return {} end
  local ok, t = pcall(entpacke, z)
  local d = ok and t and textutils.unserialize(t)
  return type(d) == "table" and d or {}
end

local function speichereStaende(r)
  schreibe(fs.combine(r.ordner, "staende"), packe(textutils.serialize(r.staende, { compact = true })), true)
end

local repos = {}
for _, e in ipairs(cfg.repos) do
  if type(e) == "table" and type(e.repo) == "string" and e.repo:match("^[%w%-_%.]+/[%w%-_%.]+$") then
    local zweig = type(e.zweig) == "string" and e.zweig ~= "" and e.zweig or "main"
    local ordner = fs.combine(DATEN, ((e.repo .. "_" .. zweig):gsub("[^%w%-_%.]", "_")))
    local r = { repo = e.repo, zweig = zweig, ordner = ordner, objekte = fs.combine(ordner, "objekte") }
    r.staende = ladeStaende(ordner)
    r.etag = lies(fs.combine(ordner, "etag"))
    repos[#repos + 1] = r
  else
    printError("gitspiegel.cfg: ungueltiges Repo " .. textutils.serialize(e))
  end
end
if #repos == 0 then printError("Kein Repo eingestellt (" .. CFG .. ")."); return end

local function objektPfad(r, sha) return fs.combine(r.objekte, sha) end

local function leseObjekt(r, sha)
  if type(sha) ~= "string" or not sha:match("^%x+$") then return nil end
  local z = lies(objektPfad(r, sha), true)
  if not z then return nil end
  local ok, t = pcall(entpacke, z)
  return ok and t or nil
end

-- behaelt die neuesten 'anzahl' Staende und loescht Objekte, die keiner mehr
-- braucht (ausser denen in 'behalte': der Stand, der gerade entsteht)
local function aufraeumen(r, anzahl, behalte)
  while #r.staende > anzahl do table.remove(r.staende) end
  speichereStaende(r)
  local gebraucht = {}
  for sha in pairs(behalte or {}) do gebraucht[sha] = true end
  for _, s in ipairs(r.staende) do
    for _, d in pairs(s.dateien) do gebraucht[d.sha] = true end
  end
  if fs.exists(r.objekte) then
    for _, name in ipairs(fs.list(r.objekte)) do
      if not gebraucht[name] then fs.delete(fs.combine(r.objekte, name)) end
    end
  end
end

-- ================= GitHub =================
local status = { api = 0, rest = nil, reset = nil, abfragen = 0 }

local function kopfKlein(h)
  local t = {}
  for k, v in pairs(h or {}) do t[tostring(k):lower()] = v end
  return t
end

-- liefert code, text, kopf - oder nil, fehler
local function httpHole(url, extra)
  local kopf = {}
  for k, v in pairs(KOPF) do kopf[k] = v end
  for k, v in pairs(extra or {}) do kopf[k] = v end
  local r, fehler, antwort = http.get({ url = url, headers = kopf, binary = true, timeout = 30 })
  local h = r or antwort
  if not h then return nil, tostring(fehler) end
  local code = h.getResponseCode and h.getResponseCode() or 200
  local k = kopfKlein(h.getResponseHeaders and h.getResponseHeaders())
  local text = h.readAll() or ""
  h.close()
  return code, text, k
end

-- GitHub-API mit Blick aufs Limit. Liefert 200, json, kopf | 304 | nil, fehler
local function apiHole(pfad, etag)
  local jetzt = os.epoch("utc") / 1000
  if status.rest and status.rest < 2 and status.reset and status.reset > jetzt then
    return nil, "GitHub-Limit erreicht, wieder in " .. math.ceil((status.reset - jetzt) / 60) .. " min"
  end
  status.api = status.api + 1
  local code, text, k = httpHole(API .. pfad, etag and { ["If-None-Match"] = etag } or nil)
  if not code then return nil, text end
  status.rest = tonumber(k["x-ratelimit-remaining"]) or status.rest
  status.reset = tonumber(k["x-ratelimit-reset"]) or status.reset
  if code == 304 then return 304 end
  if code ~= 200 then
    return nil, "GitHub antwortet " .. code .. ((code == 403 or code == 429) and " (Limit erreicht?)" or "")
  end
  local json = textutils.unserializeJSON(text)
  if type(json) ~= "table" then return nil, "Antwort ist kein JSON" end
  return 200, json, k
end

local function urlPfad(pfad)
  return (pfad:gsub("[^/]+", function(teil) return cttp.kodiere(teil) end))
end

-- Datei laden (oder aus der Ablage nehmen), pruefen, gepackt ablegen
local function holeDatei(r, commit, pfad, b)
  local vorhanden = leseObjekt(r, b.sha)
  if vorhanden then return vorhanden end
  local code, inhalt = httpHole(ROH .. "/" .. r.repo .. "/" .. commit .. "/" .. urlPfad(pfad))
  if code ~= 200 then return nil, code and ("HTTP " .. code) or inhalt end
  if b.groesse and #inhalt ~= b.groesse then
    return nil, "unvollstaendig (" .. #inhalt .. " von " .. b.groesse .. " Byte)"
  end
  schreibe(objektPfad(r, b.sha), packe(inhalt), true)
  return inhalt
end

-- Dateien laut pakete.lua. Liefert wahl (wird gespiegelt: alle Pakete oder nur
-- die eingestellten samt Abhaengigkeiten) und jede (Dateien aller Pakete).
local function dateienAusPaketen(text)
  local fn = load(text, "=pakete", "t", {})
  local ok, p = pcall(fn or error)
  if not ok or type(p) ~= "table" then return nil end
  local function dateienVon(paket)
    return type(paket) == "table" and type(paket.dateien) == "table" and paket.dateien or {}
  end
  local jede = { ["pakete.lua"] = true }
  for _, paket in pairs(p) do
    for _, d in ipairs(dateienVon(paket)) do jede[d] = true end
  end
  if type(cfg.pakete) ~= "table" then return jede, jede end
  local wahl, gesehen = { ["pakete.lua"] = true }, {}
  local function nimm(n)
    if gesehen[n] or type(p[n]) ~= "table" then return end
    gesehen[n] = true
    for _, d in ipairs(dateienVon(p[n])) do wahl[d] = true end
    for _, b in ipairs(type(p[n].braucht) == "table" and p[n].braucht or {}) do nimm(b) end
  end
  nimm("basis")
  for _, n in ipairs(cfg.pakete) do nimm(n) end
  return wahl, jede
end

local function abgleich(r)
  if not http then return false, "HTTP ist aus - liefere nur den gespeicherten Stand" end
  local code, ref, k = apiHole("/repos/" .. r.repo .. "/git/ref/heads/" .. r.zweig, r.staende[1] and r.etag or nil)
  if not code then return false, ref end
  if code == 304 then return true, "unveraendert" end
  local sha = type(ref.object) == "table" and ref.object.sha
  if type(sha) ~= "string" or not sha:match("^%x+$") then return false, "Zweig " .. r.zweig .. " nicht gefunden" end
  local etag = k["etag"]
  if r.staende[1] and r.staende[1].commit == sha then
    r.etag = etag
    if etag then schreibe(fs.combine(r.ordner, "etag"), etag) end
    return true, "unveraendert"
  end

  local c2, commit = apiHole("/repos/" .. r.repo .. "/git/commits/" .. sha)
  if not c2 then return false, commit end
  local baumSha = type(commit.tree) == "table" and commit.tree.sha or sha
  local c3, baum = apiHole("/repos/" .. r.repo .. "/git/trees/" .. baumSha .. "?recursive=1")
  if not c3 then return false, baum end
  if baum.truncated then printError("Dateibaum von GitHub gekuerzt - es fehlen Dateien.") end

  local blobs = {}
  for _, e in ipairs(baum.tree or {}) do
    if e.type == "blob" and type(e.path) == "string" and type(e.sha) == "string" and e.sha:match("^%x+$") then
      blobs[e.path] = { sha = e.sha, groesse = tonumber(e.size) }
    end
  end
  if not blobs["pakete.lua"] then return false, "pakete.lua fehlt im Repo" end
  local paketText, perr = holeDatei(r, sha, "pakete.lua", blobs["pakete.lua"])
  if not paketText then return false, "pakete.lua: " .. tostring(perr) end
  local wahl, jede = dateienAusPaketen(paketText)
  if not wahl then
    printError("pakete.lua fehlerhaft - spiegle alle .lua-Dateien.")
    wahl = { ["pakete.lua"] = true }
    for pfad in pairs(blobs) do if pfad:match("%.lua$") then wahl[pfad] = true end end
    jede = wahl
  end
  -- Dateiliste fuer update.lua: alle .lua-Dateien und alles aus pakete.lua
  local alle = {}
  for pfad, b in pairs(blobs) do
    if pfad:match("%.lua$") or jede[pfad] then alle[pfad] = b.sha end
  end

  local dateien, fehlend, bedarf, neu = {}, {}, 0, {}
  for pfad in pairs(wahl) do
    local b = blobs[pfad]
    if b then
      dateien[pfad] = b
      neu[b.sha] = true
      if not fs.exists(objektPfad(r, b.sha)) then
        fehlend[#fehlend + 1] = pfad
        bedarf = bedarf + (b.groesse or 0)
      end
    end
  end
  -- Platz: ungepackt gerechnet, je Datei mindestens 500 Byte (so zaehlt CC)
  local noetig = bedarf + #fehlend * 500 + 8192
  if noetig > fs.getFreeSpace(DATEN) then aufraeumen(r, 1, neu) end
  if noetig > fs.getFreeSpace(DATEN) then
    return false, "Zu wenig Platz: " .. math.ceil(noetig / 1024) .. " KB noetig, "
      .. math.floor(fs.getFreeSpace(DATEN) / 1024) .. " KB frei (gitspiegel.cfg: pakete)"
  end
  table.sort(fehlend)
  for _, pfad in ipairs(fehlend) do
    local ok, err = holeDatei(r, sha, pfad, dateien[pfad])
    if not ok then return false, pfad .. ": " .. tostring(err) end
  end

  -- datum = Commit-Zeit (committer), nicht die Autorzeit: Die bleibt bei
  -- Rebase und Cherry-Pick alt, update.lua haelt so einen neuen Commit fuer
  -- einen Rueckschritt
  local autor = type(commit.author) == "table" and commit.author or {}
  local committer = type(commit.committer) == "table" and commit.committer or autor
  table.insert(r.staende, 1, {
    commit = sha, zeit = os.epoch("utc"), datum = committer.date, autor = autor.name,
    nachricht = (tostring(commit.message or "")):match("^[^\n]*"), dateien = dateien, alle = alle,
  })
  aufraeumen(r, cfg.versionen)
  r.etag = etag
  if etag then schreibe(fs.combine(r.ordner, "etag"), etag) end
  return true, "neuer Stand " .. sha:sub(1, 7) .. " (" .. #fehlend .. " Dateien geladen)"
end

local function abgleichSchleife()
  while true do
    status.abfragen = status.abfragen + 1
    for _, r in ipairs(repos) do
      local ok, erg, text = pcall(abgleich, r)
      if not ok then erg, text = false, erg end
      local vorher = r.letzter
      r.letzter = { zeit = os.epoch("utc"), ok = erg, text = text }
      -- gleiche Fehlermeldung nicht jeden Takt wiederholen
      if (not erg or text ~= "unveraendert") and not (vorher and not erg and vorher.text == text) then
        local zeile = os.date("%H:%M") .. "  " .. r.repo .. ": " .. tostring(text)
        if erg then print(zeile) else printError(zeile) end
      end
    end
    local t = os.startTimer(TAKT)
    while true do
      local e, a = os.pullEvent()
      if (e == "timer" and a == t) or e == "gitspiegel_jetzt" then break end
    end
  end
end

-- ================= Ausliefern =================
local function sicher(t)
  t = tostring(t or ""):gsub("[%[%]{}]", ""):gsub("\n", " ")
  return (t:gsub("^[#%?@>%*%-]+", ""))
end

local function datum(ms) return ms and os.date("%d.%m. %H:%M", math.floor(ms / 1000)) or "-" end

local function waehleRepo(f)
  for _, r in ipairs(repos) do
    if (not f.repo or f.repo:lower() == r.repo:lower()) and (not f.zweig or f.zweig == r.zweig) then return r end
  end
end

local function waehleStand(r, wunsch)
  if not wunsch or wunsch == "" then return r.staende[1] end
  wunsch = wunsch:lower()
  if #wunsch < 4 or not wunsch:match("^%x+$") then return nil end
  for _, s in ipairs(r.staende) do
    if s.commit:sub(1, #wunsch) == wunsch then return s end
  end
end

local function json(t) return 200, "json", textutils.serializeJSON(t) end

local function startseite()
  local z = { "@titel Git-Spiegel " .. cfg.name, "# Git-Spiegel " .. cfg.name }
  for _, r in ipairs(repos) do
    z[#z + 1] = "## " .. r.repo .. " (" .. r.zweig .. ")"
    local l = r.letzter
    z[#z + 1] = "Letzter Abgleich: " .. (l and (datum(l.zeit) .. " - " .. sicher(l.text)) or "noch keiner")
    if #r.staende == 0 then z[#z + 1] = "Noch kein Stand gespeichert." end
    for i, s in ipairs(r.staende) do
      local n = 0
      for _ in pairs(s.dateien) do n = n + 1 end
      z[#z + 1] = "* [" .. s.commit:sub(1, 7) .. "](/commit/" .. s.commit .. ") " .. sicher(s.nachricht)
        .. " {grau}" .. sicher(s.autor or "") .. ", " .. n .. " Dateien" .. (i == 1 and ", aktuell" or "") .. "{}"
    end
  end
  z[#z + 1] = ""
  z[#z + 1] = "---"
  z[#z + 1] = "{grau}GitHub-Abfragen: " .. status.api .. (status.rest and (", noch " .. status.rest .. " frei") or "")
    .. ". Fuer update.lua: /stand, /staende, /objekt/<sha>, /datei/<pfad>{}"
  return 200, "ccml", table.concat(z, "\n")
end

local function commitSeite(r, s)
  local z = { "@titel Stand " .. s.commit:sub(1, 7), "# Stand " .. s.commit:sub(1, 7),
    sicher(s.nachricht), "{grau}" .. sicher(s.autor or "") .. " " .. sicher(s.datum or "") .. "{}", "", "## Dateien" }
  local namen = {}
  for pfad in pairs(s.dateien) do namen[#namen + 1] = pfad end
  table.sort(namen)
  for _, pfad in ipairs(namen) do
    z[#z + 1] = "* [" .. sicher(pfad) .. "](/datei/" .. urlPfad(pfad) .. "?stand=" .. s.commit .. ") {grau}"
      .. tostring(s.dateien[pfad].groesse or "?") .. " Byte{}"
  end
  z[#z + 1] = ""
  z[#z + 1] = "[Zurueck](/)"
  return 200, "ccml", table.concat(z, "\n")
end

local function antwort(a)
  local pfad = a.nurPfad
  local f = a.felder
  local r = waehleRepo(f)
  if pfad == "/" or pfad == "" then return startseite() end
  if not r then return 404, "text", "Repo wird hier nicht gespiegelt." end
  if pfad == "/stand" then
    local s = waehleStand(r, f.stand)
    if not s then
      return #r.staende == 0 and 503 or 404, "text", #r.staende == 0 and "Noch kein Stand." or "Stand unbekannt."
    end
    local gespiegelt = {}
    for p, d in pairs(s.dateien) do gespiegelt[p] = d.groesse or -1 end
    return json({ repo = r.repo, zweig = r.zweig, commit = s.commit, datum = s.datum, autor = s.autor,
                  nachricht = s.nachricht, alle = s.alle, gespiegelt = gespiegelt })
  elseif pfad == "/staende" then
    local l = {}
    for i, s in ipairs(r.staende) do
      l[i] = { commit = s.commit, datum = s.datum, autor = s.autor, nachricht = s.nachricht }
    end
    return json(l)
  end
  local sha = pfad:match("^/objekt/(%x+)$")
  if sha then
    local inhalt = leseObjekt(r, sha:lower())
    if not inhalt then return 404, "text", "Objekt unbekannt." end
    return 200, "text", inhalt
  end
  local dpfad = pfad:match("^/datei/(.+)$")
  if dpfad then
    local s = waehleStand(r, f.stand)
    local d = s and s.dateien[cttp.dekodiere(dpfad)]
    local inhalt = d and leseObjekt(r, d.sha)
    if not inhalt then return 404, "text", "Datei unbekannt." end
    return 200, "text", inhalt
  end
  local csha = pfad:match("^/commit/(%x+)$")
  local s = csha and waehleStand(r, csha)
  if s then return commitSeite(r, s) end
  return 404, "ccml", "@titel Nicht gefunden\n# 404\n[Zur Startseite](/)"
end

-- ================= Start =================
ip.starte(function()
  if ip.cfg.dhcp and not ip.meineIp() then printError("Keine IP-Adresse."); return end
  for _, r in ipairs(repos) do
    if not fs.exists(r.objekte) then fs.makeDir(r.objekte) end
  end
  ip.prozess(function()
    local ok, fehler
    for _ = 1, 30 do          -- bis zu 60 s wiederholen
      ok, fehler = ip.dnsEintragen(cfg.name)
      if ok then print("Im DNS eingetragen: " .. cfg.name); return end
      sleep(2)
    end
    printError("DNS: " .. tostring(fehler))
  end, "dns-reg")
  local info = cttp.server(ip, antwort)
  print("Git-Spiegel " .. cfg.name .. " auf " .. tostring(ip.meineIp())
    .. (info.tls and ", verschluesselt auf " .. info.tls or "") .. " (Strg+T beendet)")
  if not info.tls then
    printError("Ohne TLS nehmen Clients den Spiegel nur mit 'update quelle klartext an'.")
    print("Zertifikat: tls_ca ausstellen ... " .. cfg.name .. ", als /etc/tls_server.key ablegen.")
  end
  if info.warnung then printError(info.warnung) end
  if info.fehler then printError("TLS: " .. info.fehler) end
  if not http then printError("HTTP ist aus - es wird nur der gespeicherte Stand ausgeliefert.") end
  for _, r in ipairs(repos) do
    print(r.repo .. " (" .. r.zweig .. "): " .. (r.staende[1] and ("Stand " .. r.staende[1].commit:sub(1, 7))
      or "noch kein Stand") .. ", Takt " .. TAKT .. " s")
  end
  ip.prozess(abgleichSchleife, "abgleich")
  os.pullEvent("gitspiegel_ende")
end)
