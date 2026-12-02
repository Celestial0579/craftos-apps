-- tests/lib/mock_radio.lua - Attrappen und Hilfen fuer das Radio-Szenario
--
-- Lautsprecher: bildet die Puffer-Logik von CC: Tweaked nach (DfpwmState,
--   Stand v1.122.0): ein wartender Block; er geht "zum Spieler", sobald dem
--   weniger als 0,5 s Audio bleiben; danach speaker_audio_empty. Jeder
--   gesendete Block wird mit seiner Startzeit beim Spieler protokolliert.
--   Der Spieltakt (50 ms) liegt auf dem gemeinsamen Zeitraster wie auf einem
--   Server, auf dem alle Computer im selben Tick laufen.
--   (CraftOS-PC spielt Audio anders ab und stuerzt headless bei stop() ab.)
-- Bruecke: ersetzt http.websocket. Liefert Text-Nachrichten und DFPWM-Bloecke
--   aus einer lokalen Datei im Echtzeit-Takt, prueft den Schluessel im
--   Authorization-Kopf und kann die Verbindung gezielt trennen.

local M = {}

-- ================= kleine Hilfen =================
-- Pruefsumme fuer Byte-Strings (DFPWM-Bloecke)
function M.hash(s)
  local h = 0
  for i = 1, #s, 64 do
    local t = { s:byte(i, math.min(#s, i + 63)) }
    for j = 1, #t do h = (h * 31 + t[j]) % 2147483647 end
  end
  return h
end

-- Pruefsumme fuer PCM-Tabellen (Werte -128..127)
local function pruefsumme(audio)
  local s = 0
  for i = 1, #audio, 7 do s = (s * 31 + audio[i] + 129) % 1000000007 end
  return s
end
M.pruefsumme = pruefsumme

-- Bericht auf die gemeinsame Diskette: erst unter anderem Namen schreiben,
-- dann umbenennen - die anderen Computer laufen in eigenen Threads und
-- sollen nie eine halb geschriebene Datei lesen.
function M.schreibe(pfad, tabelle)
  local tmp = pfad .. ".tmp"
  local f = fs.open(tmp, "w")
  f.write(type(tabelle) == "string" and tabelle or textutils.serialize(tabelle))
  f.close()
  if fs.exists(pfad) then fs.delete(pfad) end
  fs.move(tmp, pfad)
end

function M.lies(pfad)
  for _ = 1, 5 do
    if fs.exists(pfad) then
      local f = fs.open(pfad, "r")
      local t = textutils.unserialize(f.readAll() or "")
      f.close()
      if t ~= nil then return t end
    end
    sleep(0.5)
  end
  return nil
end

-- "a;b;c" -> { a, b, c } (Zahlen, wo moeglich)
function M.teile(s)
  local t = {}
  for teil in (s .. ";"):gmatch("([^;]*);") do t[#t + 1] = tonumber(teil) or teil end
  return t
end

function M.warteBisZeit(ziel)
  while os.epoch("utc") < ziel do
    sleep(math.min(1, (ziel - os.epoch("utc")) / 1000))
  end
end

-- Wartet mit Abfrage alle 0,2 s (T.warteBis prueft nur bei Ereignissen -
-- auf einem stillen Computer kommt dann bis zum Zeitablauf keins)
function M.warte(bedingung, sekunden)
  local ende = os.epoch("utc") + (sekunden or 60) * 1000
  while not bedingung() do
    if os.epoch("utc") >= ende then return false end
    sleep(0.2)
  end
  return true
end

function M.warteAufDatei(pfade, sekunden)
  if type(pfade) == "string" then pfade = { pfade } end
  return M.warte(function()
    for _, p in ipairs(pfade) do
      if not fs.exists(p) then return false end
    end
    return true
  end, sekunden)
end

-- Fuehrt fn aus und liefert die Bildschirmausgabe als Zeilen
function M.ausgabe(fn)
  local alt = term.current()
  local h = 40
  local win = window.create(alt, 1, 1, 51, h, false)
  term.redirect(win)
  local ok, err = pcall(fn)
  term.redirect(alt)
  local zeilen = {}
  for y = 1, h do
    local z = win.getLine(y)
    z = z and z:gsub("%s+$", "") or ""
    if z ~= "" then zeilen[#zeilen + 1] = z end
  end
  if not ok then zeilen[#zeilen + 1] = "FEHLER: " .. tostring(err) end
  return zeilen
end

function M.enthaelt(zeilen, text)
  for _, z in ipairs(zeilen) do
    if z:find(text, 1, true) then return true end
  end
  return false
end

-- ================= peripheral-API umbiegen =================
local geraete = {}
local installiert = false
local function installiere()
  if installiert then return end
  installiert = true
  local orig = {}
  for _, k in ipairs({ "getNames", "isPresent", "getType", "hasType", "wrap", "call" }) do
    orig[k] = peripheral[k]
  end
  peripheral.getNames = function()
    local t = orig.getNames()
    for n in pairs(geraete) do t[#t + 1] = n end
    return t
  end
  peripheral.isPresent = function(n) return geraete[n] ~= nil or orig.isPresent(n) end
  peripheral.getType = function(n)
    if geraete[n] then return geraete[n].typ end
    return orig.getType(n)
  end
  peripheral.hasType = function(n, typ)
    if geraete[n] then return geraete[n].typ == typ end
    return orig.hasType(n, typ)
  end
  peripheral.wrap = function(n)
    if geraete[n] then return geraete[n].obj end
    return orig.wrap(n)
  end
  peripheral.call = function(n, methode, ...)
    if geraete[n] then return geraete[n].obj[methode](...) end
    return orig.call(n, methode, ...)
  end
end

-- ================= Lautsprecher =================
function M.lautsprecher(name)
  installiere()
  local z = { pending = nil, clientEnde = 0, nr = 0 }
  local protokoll = {}       -- { nr, start, n, vol, pruef, spitze } je gesendetem Block
  local stopps = {}
  local obj = {}
  function obj.playAudio(audio, volume)
    if type(audio) ~= "table" then error("bad argument #1 (table expected)", 2) end
    local n = #audio
    if n <= 0 then error("Cannot play empty audio", 2) end
    if n > 128 * 1024 then error("Audio data is too large", 2) end
    if volume ~= nil and (type(volume) ~= "number" or volume ~= volume) then
      error("bad argument #2 (number expected)", 2)
    end
    if z.pending then return false end
    local spitze = 0
    for i = 1, n do
      local v = audio[i]
      if type(v) ~= "number" or v < -128 or v > 127 or v % 1 ~= 0 then
        error("table item #" .. i .. " must be between -128 and 127", 2)
      end
      if v > spitze then spitze = v elseif -v > spitze then spitze = -v end
    end
    z.nr = z.nr + 1
    z.pending = { nr = z.nr, n = n - n % 8, vol = math.max(0, math.min(3, volume or 1)),
                  pruef = pruefsumme(audio), spitze = spitze }
    return true
  end
  function obj.stop()
    z.pending = nil
    z.clientEnde = 0
    stopps[#stopps + 1] = os.epoch("utc")
  end
  function obj.playNote() return true end
  function obj.playSound() return true end

  local st = { protokoll = protokoll, stopps = stopps }
  -- wie SpeakerPeripheral.update() einmal pro Spieltick
  function st.tick(t)
    if z.pending and t >= z.clientEnde - 500 then
      local p = z.pending
      z.pending = nil
      local start = math.max(t, z.clientEnde)
      z.clientEnde = start + p.n / 48
      protokoll[#protokoll + 1] = { nr = p.nr, start = start, n = p.n, vol = p.vol,
                                    pruef = p.pruef, spitze = p.spitze }
      os.queueEvent("speaker_audio_empty", name)
    end
  end
  geraete[name] = { typ = "speaker", obj = obj, st = st }
  return st
end

-- Spieltakt fuer alle Lautsprecher-Attrappen, auf dem 50-ms-Raster der
-- gemeinsamen Uhr; parallel laufen lassen
function M.takt()
  while true do
    local t = os.epoch("utc")
    for _, g in pairs(geraete) do
      if g.st and g.st.tick then g.st.tick(t) end
    end
    local naechste = (math.floor(t / 50) + 1) * 50
    local id = os.startTimer(math.max(0, (naechste - os.epoch("utc")) / 1000))
    repeat local _, a = os.pullEvent("timer") until a == id
  end
end

-- ================= Bruecke (WebSocket-Gegenstelle) =================
-- plan = { url, token, datei, vorlauf (Bloecke sofort), takt_ms,
--          nachrichten = { { nach_ms, text }, ... },   -- je Verbindung
--          trennen = { [verbindungsNr] = nach_ms } }
-- Ohne Audio und Text schickt sie alle 5 s {"typ":"status"} (Lebenszeichen).
function M.bruecke(plan)
  local z = { verbindungen = 0, abgelehnt = 0, empfangen = {}, gesendet = 0, kopf = {},
              hashes = {}, zeiten = {} }
  local f = fs.open(plan.datei, "rb")
  local bloecke = {}
  while true do
    local d = f.read(3000)
    if not d then break end
    bloecke[#bloecke + 1] = d
  end
  f.close()
  z.bloecke = #bloecke
  local pos = 1                -- Position im Strom (laeuft ueber Verbindungen weiter)
  local TAKT = plan.takt_ms or 500

  if type(_G.http) ~= "table" then _G.http = {} end
  http.websocket = function(url, kopf)
    if url ~= plan.url then return false, "Unknown host" end
    local auth = type(kopf) == "table" and (kopf.Authorization or kopf.authorization) or nil
    z.kopf[#z.kopf + 1] = tostring(auth)
    if auth ~= "Bearer " .. plan.token then
      z.abgelehnt = z.abgelehnt + 1
      return false, "Status 401 Unauthorized"
    end
    z.verbindungen = z.verbindungen + 1
    local nr = z.verbindungen
    local start = os.epoch("utc")
    z.zeiten[nr] = start
    local texte = {}
    for _, n in ipairs(plan.nachrichten or {}) do
      texte[#texte + 1] = { faellig = start + n[1], text = n[2] }
    end
    local audioNr = 0          -- Bloecke dieser Verbindung
    local trennen = plan.trennen and plan.trennen[nr] and (start + plan.trennen[nr]) or nil
    local zu = false
    local letzte = start

    local function audioFaellig()
      local vor = plan.vorlauf or 0
      if audioNr < vor then return start end
      return start + (audioNr - vor + 1) * TAKT
    end

    local h = {}
    function h.receive(timeout)
      if zu then error("attempt to use a closed file", 2) end
      local ende = timeout and (os.epoch("utc") + timeout * 1000) or nil
      while true do
        local t = os.epoch("utc")
        if trennen and t >= trennen then
          zu = true
          return nil, "Connection closed"
        end
        if texte[1] and texte[1].faellig <= t then
          letzte = t
          return table.remove(texte, 1).text, false
        end
        if pos <= #bloecke and audioFaellig() <= t then
          local b = bloecke[pos]
          pos = pos + 1
          audioNr = audioNr + 1
          z.gesendet = z.gesendet + 1
          z.hashes[#z.hashes + 1] = M.hash(b)
          letzte = t
          return b, true
        end
        if t - letzte >= 5000 then
          letzte = t
          return '{"typ":"status","spielt":' .. tostring(pos <= #bloecke) .. '}', false
        end
        if ende and t >= ende then return nil, "Timed out" end
        local warte = math.min(1000, letzte + 5000 - t)
        if texte[1] then warte = math.min(warte, texte[1].faellig - t) end
        if pos <= #bloecke then warte = math.min(warte, audioFaellig() - t) end
        if trennen then warte = math.min(warte, trennen - t) end
        if ende then warte = math.min(warte, ende - t) end
        local id = os.startTimer(math.max(0, warte / 1000))
        repeat local _, a = os.pullEvent("timer") until a == id
      end
    end
    function h.send(text, binaer)
      if zu then error("attempt to use a closed file", 2) end
      local ok, m = pcall(textutils.unserializeJSON, text)
      z.empfangen[#z.empfangen + 1] = (ok and type(m) == "table") and m or { roh = tostring(text) }
    end
    function h.close() zu = true end
    return h
  end
  return z
end

return M
