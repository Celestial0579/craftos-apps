-- radio_kern.lua - Kern des Ingame-Radios (CraftOS 1.9 / CC: Tweaked)
--
-- Sender:      holt Audio (DFPWM 48 kHz mono) von der Radio-Bruecke per
--              WebSocket, aus einer Datei oder als Testton und verteilt es in
--              Bloecken von 0,5 s per UDP-Rundsendung ueber ipstack.
-- Empfaenger:  spielt die Bloecke auf allen angeschlossenen Lautsprechern,
--              zeitgleich mit allen anderen Empfaengern. Gemeinsame Uhr ist
--              os.epoch("utc") - alle Computer eines Servers sehen dieselbe.
-- Durchsagen:  Gong (im Sender erzeugt, laeuft als Audio im Strom mit) und
--              Text auf den Bildschirmen der Empfaenger. Ausloesen am Sender
--              selbst oder von einem Pult ueber das Netz (HMAC-Schluessel).
--
-- Benutzt von radio.lua:  local kern = require("radio_kern")
-- Protokoll und Einrichtung: docs/radio.md

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local dfpwm = require("cc.audio.dfpwm")

local K = {}

K.VERSION      = "1.0"
K.PROTOKOLL    = 1
K.PORT         = 5300     -- UDP: Bloecke, Info, Durchsagen (Rundsendung)
K.STEUERPORT   = 5301     -- UDP: Durchsage-Auftraege an den Sender
K.RATE         = 48000
K.BLOCK        = 24000    -- Abtastwerte je Block (0,5 s)
K.BLOCK_BYTES  = 3000     -- DFPWM: 1 Bit je Abtastwert
K.BLOCK_MS     = 500
K.VORLAUF_MS   = 1500     -- so frueh geht ein Block vor seiner Spielzeit raus
K.START_BLOECKE = 4       -- so viel Eingang (2 s), bevor ein Lauf startet
K.MAX_BLOECKE  = 16       -- mehr Eingang (8 s): aelteste Bloecke verwerfen
K.SPAET_MS     = 100      -- spaetester Zeitpunkt vor Spielzeit fuer playAudio
K.FRIST_MS     = 250      -- fehlt ein Block so kurz vor seiner Spielzeit: Stille
K.MAX_VORAUS_MS = 1600    -- so weit im Voraus nimmt ein Lautsprecher Bloecke
K.LUECKE_BLOECKE = 3      -- so viele fehlende Bloecke werden mit Stille ueberbrueckt
-- Der Strom ist nicht signiert (docs/radio.md "Grenzen"): Empfaenger halten
-- den Speicher fuer Bloecke klein, auch wenn jemand Bloecke einspeist.
K.ANNAHME_VORAUS_MS = 5000 -- Bloecke, die spaeter spielen wuerden, werden abgewiesen
K.MAX_GESPEICHERT = 64    -- so viele Bloecke wartet ein Empfaenger hoechstens
K.MAX_ALTE_LAEUFE = 64    -- so viele beendete Laeufe merkt er sich hoechstens (60 s)
K.MIN_SCHLUESSEL = 16     -- Durchsage-Schluessel: Mindestlaenge
K.INFO_MS      = 2000     -- Info-Rundsendung (Titel, Status)
K.KONFIG       = "/etc/radio.cfg"
K.DFPWM_STILLE = string.char(0x55)   -- abwechselnde Bits = Ruhelage

local function jetzt() return os.epoch("utc") end
K.jetzt = jetzt

-- Kurz abgeben, damit lange Rechnungen nicht "Too long without yielding" ausloesen
local function luft()
  os.queueEvent("radio_luft")
  os.pullEvent("radio_luft")
end

local function klemme(v, a, b)
  if v < a then return a elseif v > b then return b end
  return v
end

-- Zahl aus dem Netz: endlich und kein NaN (sonst nil)
local function zahl(v)
  if type(v) == "number" and v == v and v > -math.huge and v < math.huge then return v end
  return nil
end
K.zahl = zahl

local function kurztext(v, n)
  if type(v) ~= "string" then return nil end
  return v:sub(1, n or 120)
end

-- ================= Konfiguration =================
-- /etc/radio.cfg (nie ins Repo!), z. B.:
--   { rolle = "sender", kanal = 1, name = "Radio Nord",
--     bruecke = "ws://<adresse>:<port>/radio", token = "<geheim>",
--     ziele = { "255.255.255.255" }, schluessel = "<geheim>" }
function K.ladeKonfig(pfad)
  pfad = pfad or K.KONFIG
  local cfg
  if fs.exists(pfad) then
    local f = fs.open(pfad, "r")
    cfg = textutils.unserialize(f.readAll() or "")
    f.close()
  end
  if type(cfg) ~= "table" then cfg = {} end
  cfg.kanal = math.floor(tonumber(cfg.kanal) or 1)
  cfg.name = cfg.name or ("Radio " .. os.getComputerID())
  cfg.lautstaerke = klemme(tonumber(cfg.lautstaerke) or 1, 0, 3)
  cfg.durchsageLautstaerke = klemme(tonumber(cfg.durchsageLautstaerke) or 1, 0, 3)
  if type(cfg.ziele) ~= "table" or #cfg.ziele == 0 then cfg.ziele = { "255.255.255.255" } end
  return cfg
end

function K.speichereKonfig(cfg, pfad)
  pfad = pfad or K.KONFIG
  local dir = fs.getDir(pfad)
  if dir ~= "" and not fs.exists(dir) then fs.makeDir(dir) end
  local f = fs.open(pfad, "w")
  f.write(textutils.serialize(cfg))
  f.close()
end

-- ================= Klang =================
local STILLE = {}
for i = 1, K.BLOCK do STILLE[i] = 0 end
K.STILLE = STILLE

-- Toene mit Anschlag und Abklingen mischen.
--   toene = { { frequenz, beginn_s, lautheit, abklingen_s }, ... }
-- Ergebnis: Tabelle ganzzahliger Werte -128..127, Laenge Vielfaches von 8.
function K.klang(toene, dauer)
  local n = math.floor(dauer * K.RATE / 8) * 8
  local summe = {}
  for i = 1, n do summe[i] = 0 end
  local sin, exp, min = math.sin, math.exp, math.min
  for _, t in ipairs(toene) do
    local f, beginn, amp, tau = t[1], t[2], t[3], t[4]
    local von = math.floor(beginn * K.RATE) + 1
    local bis = math.min(n, von + math.floor(tau * 6 * K.RATE))
    local w = 2 * math.pi * f / K.RATE
    for i = von, bis do
      local k = i - von
      local s = k / K.RATE
      local huelle = exp(-s / tau) * min(1, s / 0.004)
      -- Grundton + leiser Oberton: klingt nach Glocke
      summe[i] = summe[i] + amp * huelle * (sin(w * k) + 0.3 * sin(2.76 * w * k) * exp(-s / (tau * 0.3)))
      if k % 24000 == 0 then luft() end
    end
  end
  for i = 1, n do
    summe[i] = klemme(math.floor(summe[i] + 0.5), -128, 127)
  end
  return summe
end

-- Gong vor Durchsagen: Dreiklang aufwaerts, 2,5 s
function K.gongPcm()
  return K.klang({
    { 523.25, 0.00, 52, 0.70 },   -- c''
    { 659.25, 0.45, 52, 0.70 },   -- e''
    { 783.99, 0.90, 56, 0.90 },   -- g''
  }, 2.5)
end

-- PCM-Tabelle -> Liste von DFPWM-Bloecken (K.BLOCK_BYTES), Rest mit Stille
function K.inBloecke(pcm, encoder)
  encoder = encoder or dfpwm.make_encoder()
  local bloecke = {}
  local i = 1
  while i <= #pcm do
    local teil = {}
    for j = 0, K.BLOCK - 1 do teil[j + 1] = pcm[i + j] or 0 end
    bloecke[#bloecke + 1] = encoder(teil)
    i = i + K.BLOCK
    luft()
  end
  return bloecke
end

-- Testton: Tonleiter auf und ab, endlos. Jeder Aufruf liefert einen Block.
function K.tonQuelle(lautheit)
  local enc = dfpwm.make_encoder()
  local noten = { 523.25, 587.33, 659.25, 698.46, 783.99, 698.46, 659.25, 587.33 }
  local amp = lautheit or 60
  local n, phase = 0, 0
  return function()
    n = n + 1
    local w = 2 * math.pi * noten[(n - 1) % #noten + 1] / K.RATE
    local pcm = {}
    local sin, min = math.sin, math.min
    for i = 1, K.BLOCK do
      phase = phase + w
      local huelle = min(1, i / 480, (K.BLOCK - i) / 480)   -- 10 ms weich ein/aus
      pcm[i] = math.floor(amp * huelle * sin(phase) + 0.5)
    end
    return enc(pcm)
  end
end

-- ================= Durchsage-Auftraege (Pult -> Sender) =================
-- Geschuetzt mit HMAC-SHA256 ueber einen gemeinsamen Schluessel (cfg.schluessel),
-- Zeitstempel (+-30 s) und Einmalwert gegen Wiederholung. Braucht ent_krypto
-- (Paket "ent-krypto") auf Sender und Pult.
local function krypto()
  local ok, m = pcall(require, "ent_krypto")
  if ok and type(m) == "table" and m.hmacSha256 then return m end
  return nil
end

-- Die Felder werden mit "\n" verbunden. Eindeutig ist das nur, weil kein Feld
-- einen Zeilenumbruch enthalten kann: Kanal und Zeit sind Zahlen, der
-- Einmalwert ist hexadezimal, der Text ohne Steuerzeichen (pruefeAuftrag).
function K.auftragsText(m)
  return table.concat({ "radio-durchsage", tostring(K.PROTOKOLL), tostring(m.k), tostring(m.zeit),
    tostring(m.nonce), tostring(m.text) }, "\n")
end

function K.schluesselOk(cfg)
  return type(cfg.schluessel) == "string" and #cfg.schluessel >= K.MIN_SCHLUESSEL
end

function K.auftrag(cfg, text)
  local kr = krypto()
  if not kr then return nil, "Paket ent-krypto fehlt (update installiere ent-krypto)" end
  if not K.schluesselOk(cfg) then
    return nil, "Kein Durchsage-Schluessel (mind. " .. K.MIN_SCHLUESSEL .. " Zeichen) in " .. K.KONFIG
  end
  local m = { radio = K.PROTOKOLL, typ = "auftrag", k = cfg.kanal, zeit = jetzt(),
              nonce = kr.randomHex(8), text = (tostring(text):gsub("%c", " ")):sub(1, 200) }
  m.mac = kr.hmacSha256(cfg.schluessel, K.auftragsText(m))
  return m
end

-- gesehen = Tabelle nonce -> Zeit (Wiederholschutz, vom Aufrufer gehalten)
function K.pruefeAuftrag(cfg, m, gesehen)
  if type(m) ~= "table" or m.typ ~= "auftrag" then return false, "kein Auftrag" end
  if not K.schluesselOk(cfg) then
    return false, "Sender nimmt keine Netz-Durchsagen an"
  end
  local kr = krypto()
  if not kr then return false, "ent_krypto fehlt am Sender" end
  if m.k ~= cfg.kanal then return false, "falscher Kanal" end
  if type(m.text) ~= "string" or #m.text == 0 or #m.text > 200 or m.text:find("%c") then
    return false, "Text ungueltig"
  end
  if not zahl(m.zeit) or math.abs(jetzt() - m.zeit) > 30000 then return false, "Zeitstempel ungueltig" end
  if type(m.nonce) ~= "string" or #m.nonce < 8 or #m.nonce > 64 or not m.nonce:find("^%x+$") then
    return false, "Einmalwert ungueltig"
  end
  if gesehen[m.nonce] then return false, "Wiederholung" end
  if type(m.mac) ~= "string" or not kr.constEq(m.mac, kr.hmacSha256(cfg.schluessel, K.auftragsText(m))) then
    return false, "Signatur falsch"
  end
  gesehen[m.nonce] = jetzt()
  for n, t in pairs(gesehen) do
    if jetzt() - t > 120000 then gesehen[n] = nil end
  end
  return true
end

-- Vom Pult aus: Auftrag schicken und auf Quittung warten.
-- ziel = IP oder Name des Senders (nil: Rundsendung im eigenen Netz)
function K.durchsageAnfordern(ip, cfg, text, ziel)
  local m, err = K.auftrag(cfg, text)
  if not m then return false, err end
  local sock = ip.udp()
  local ok, fehler = false, "Sender antwortet nicht"
  for _ = 1, 3 do
    sock:senden(ziel or cfg.sender or "255.255.255.255", K.STEUERPORT, m)
    local ende = jetzt() + 2000
    while jetzt() < ende do
      local a = sock:empfangen((ende - jetzt()) / 1000)
      if type(a) == "table" and a.typ == "quittung" and a.nonce == m.nonce then
        ok, fehler = a.ok == true, a.fehler
        sock:schliessen()
        return ok, fehler
      end
    end
  end
  sock:schliessen()
  return ok, fehler
end

-- ================= JSON (Bruecke) =================
local function jsonLesen(text)
  if not textutils.unserializeJSON then return nil end
  local ok, t = pcall(textutils.unserializeJSON, text)
  if ok and type(t) == "table" then return t end
end

local function jsonText(t)
  return textutils.serializeJSON(t)
end

-- ================= Sender =================
local Sender = {}
Sender.__index = Sender

-- Vorsilbe fuer Fehlermeldungen der Bruecke ({"typ":"fehler"})
local BRUECKE_FEHLER = "Bruecke: "

-- opt.quelle = "bruecke" | "datei" | "ton" | "keine", opt.datei = Pfad
-- opt.mithoeren = false: angeschlossene Lautsprecher am Sender nicht benutzen
function K.sender(ip, cfg, opt)
  opt = opt or {}
  local S = setmetatable({
    ip = ip, cfg = cfg, opt = opt,
    quelle = opt.quelle or (cfg.bruecke and "bruecke" or "keine"),
    eingang = {}, rest = "", durchsagen = {},
    lauf = nil, seq = 0, s0 = 0, T0 = 0,
    titel = nil, kuenstler = nil, album = nil,
    lst = 1, stumm = false, spielt = nil,
    status = "aus", verbunden = false, meldung = nil, brueckeName = nil,
    statistik = { gesendet = 0, verworfen = 0, unterlaeufe = 0, laeufe = 0, empfangen = 0, durchsagen = 0,
                  ungueltig = 0, neustarts = 0 },
    aktiv = true, infoNeu = true,
  }, Sender)
  S.udp = ip.udp()
  -- Gong einmal vorberechnen (dauert einen Moment)
  S.gong = K.inBloecke(K.gongPcm())
  if opt.mithoeren ~= false then
    local hatLautsprecher = false
    for _, n in ipairs(peripheral.getNames()) do
      if peripheral.hasType(n, "speaker") then hatLautsprecher = true end
    end
    if hatLautsprecher then S.lokal = K.empfaenger(ip, cfg, { lokal = true, verlauf = opt.verlauf }) end
  end
  return S
end

function Sender:sende(m)
  m.radio = K.PROTOKOLL
  m.k = self.cfg.kanal
  for _, ziel in ipairs(self.cfg.ziele) do
    self.udp:senden(ziel, K.PORT, m)
  end
  if self.lokal then self.lokal:paket(m) end
end

function Sender:info()
  self:sende({ typ = "info", name = self.cfg.name, titel = self.titel, kuenstler = self.kuenstler,
               album = self.album, status = self.status, lst = self.lst, stumm = self.stumm,
               verbunden = self.verbunden, zeit = jetzt() })
end

-- Audio von der Quelle annehmen (beliebig lange DFPWM-Stuecke)
function Sender:audio(daten)
  self.statistik.empfangen = self.statistik.empfangen + #daten
  self.rest = self.rest .. daten
  while #self.rest >= K.BLOCK_BYTES do
    self.eingang[#self.eingang + 1] = self.rest:sub(1, K.BLOCK_BYTES)
    self.rest = self.rest:sub(K.BLOCK_BYTES + 1)
  end
  while #self.eingang > K.MAX_BLOECKE do
    table.remove(self.eingang, 1)
    self.statistik.verworfen = self.statistik.verworfen + 1
  end
  os.queueEvent("radio_wecken")
end

-- Textnachricht der Bruecke (JSON). Texte daraus nur gekuerzt uebernehmen,
-- Felder mit unerwartetem Typ zaehlen als fehlend.
function Sender:steuerung(text)
  local m = jsonLesen(text)
  if not m then return end
  if m.typ == "hallo" then
    self.brueckeName = kurztext(m.name, 40)
    if m.format ~= nil and m.format ~= "dfpwm" then
      self.meldung = "Bruecke liefert " .. (kurztext(m.format, 20) or "unbekanntes Format")
    end
  elseif m.typ == "titel" then
    -- Text oder Liste von Texten (mehrere Kuenstler); andere Eintraege fallen weg
    local function txt(v)
      if type(v) == "table" then
        local teile = {}
        for _, w in ipairs(v) do
          if type(w) == "string" and w ~= "" then teile[#teile + 1] = w end
          if #teile >= 8 then break end
        end
        v = table.concat(teile, ", ")
      end
      if type(v) ~= "string" or v == "" then return nil end
      return v:sub(1, 120)
    end
    self.titel, self.kuenstler, self.album = txt(m.titel), txt(m.kuenstler), txt(m.album)
    self.infoNeu = true
  elseif m.typ == "lautstaerke" then
    local p = tonumber(m.prozent)
    if p then self.lst = klemme(p, 0, 100) / 100 end
    self.stumm = m.stumm == true
    self.infoNeu = true
  elseif m.typ == "status" then
    self.spielt = m.spielt == true
    -- Spielt die Bruecke wieder, ist ihre letzte Fehlermeldung erledigt.
    -- Andere Meldungen bleiben stehen.
    if self.spielt and type(self.meldung) == "string"
       and self.meldung:sub(1, #BRUECKE_FEHLER) == BRUECKE_FEHLER then
      self.meldung = nil
    end
    self.infoNeu = true
  elseif m.typ == "fehler" then
    self.meldung = BRUECKE_FEHLER .. (kurztext(m.text, 120) or "unbekannter Fehler")
  end
  os.queueEvent("radio_wecken")
end

-- Durchsage einreihen: Gong + optional DFPWM-Datei, Text fuer die Bildschirme
function Sender:durchsage(text, datei)
  text = tostring(text or ""):sub(1, 200)
  local bloecke = {}
  for _, b in ipairs(self.gong) do bloecke[#bloecke + 1] = b end
  if datei then
    local f = fs.open(datei, "rb")
    if not f then return false, "Datei fehlt: " .. tostring(datei) end
    while true do
      local d = f.read(K.BLOCK_BYTES)
      if not d then break end
      if #d < K.BLOCK_BYTES then d = d .. K.DFPWM_STILLE:rep(K.BLOCK_BYTES - #d) end
      bloecke[#bloecke + 1] = d
      if #bloecke > 240 then break end   -- hoechstens 2 Minuten
    end
    f.close()
  end
  self.durchsagen[#self.durchsagen + 1] = { text = text, bloecke = bloecke,
    dauer = #bloecke * K.BLOCK_MS, lst = self.cfg.durchsageLautstaerke }
  self.statistik.durchsagen = self.statistik.durchsagen + 1
  os.queueEvent("radio_wecken")
  return true
end

function Sender:sendeZeit() return self.T0 + (self.seq - self.s0) * K.BLOCK_MS - K.VORLAUF_MS end
function Sender:spielZeit(seq) return self.T0 + (seq - self.s0) * K.BLOCK_MS end

function Sender:naechsterBlock()
  local d = self.durchsagen[1]
  if d then
    local b = table.remove(d.bloecke, 1)
    local erst = not d.begonnen
    d.begonnen = true
    if #d.bloecke == 0 then table.remove(self.durchsagen, 1) end
    -- Live-Quelle laeuft unter der Durchsage weiter: Musik nicht stauen
    if self.quelle == "bruecke" and #self.eingang > 0 then
      table.remove(self.eingang, 1)
      self.statistik.verworfen = self.statistik.verworfen + 1
    end
    return b, d.lst, erst and d or nil
  end
  local m = table.remove(self.eingang, 1)
  if m then return m, (self.stumm and 0 or self.lst) end
end

function Sender:starteLauf()
  self.lauf = math.random(1, 2000000000)
  self.s0 = self.seq
  self.T0 = jetzt() + K.VORLAUF_MS
  self.status = "spielt"
  self.statistik.laeufe = self.statistik.laeufe + 1
  self.infoNeu = true
end

-- Taktgeber: verschickt jeden Block K.VORLAUF_MS vor seiner Spielzeit
function Sender:takt()
  local naechsteInfo = 0
  while self.aktiv do
    local t = jetzt()
    while self.lauf and self:sendeZeit() <= t do
      local block, lst, durchsage = self:naechsterBlock()
      if not block then
        -- Unterlauf: Lauf beenden, Empfaenger spielen ihren Rest und warten
        self:sende({ typ = "ende", lauf = self.lauf, seq = self.seq })
        self.lauf = nil
        self.status = (self.quelle == "keine") and "aus" or "puffert"
        self.statistik.unterlaeufe = self.statistik.unterlaeufe + 1
        self.infoNeu = true
        break
      end
      local zeit = self:spielZeit(self.seq)
      if durchsage then
        self:sende({ typ = "durchsage", text = durchsage.text, zeit = zeit, dauer = durchsage.dauer })
      end
      self:sende({ typ = "block", lauf = self.lauf, seq = self.seq, zeit = zeit, daten = block, lst = lst })
      self.seq = self.seq + 1
      self.statistik.gesendet = self.statistik.gesendet + 1
      os.queueEvent("radio_takt")
    end
    if not self.lauf and (#self.durchsagen > 0 or #self.eingang >= K.START_BLOECKE) then
      self:starteLauf()
    else
      if self.infoNeu or t >= naechsteInfo then
        self.infoNeu = false
        self:info()
        naechsteInfo = t + K.INFO_MS
      end
      local bis = naechsteInfo
      if self.lauf then bis = math.min(bis, self:sendeZeit()) end
      local timer = os.startTimer(math.max(0.05, (bis - jetzt()) / 1000))
      while true do
        local e, a = os.pullEvent()
        if (e == "timer" and a == timer) or e == "radio_wecken" then break end
      end
    end
  end
end

-- Von der Bruecke lesen, bis die Verbindung endet oder haengt. Eine
-- Nachricht, an der die Auswertung scheitert, wird gezaehlt und verworfen.
function Sender:brueckeLesen(ws)
  local letzte, letzterStand = jetzt(), 0
  while self.aktiv do
    local ok, msg, zusatz = pcall(ws.receive, 1)
    if not ok then return end                          -- Zugriff auf geschlossene Verbindung
    if msg == nil then
      if zusatz ~= nil and zusatz ~= "Timed out" then return end   -- geschlossen
      if jetzt() - letzte > 20000 then return end     -- haengt: neu verbinden
    else
      letzte = jetzt()
      if zusatz == true then
        self:audio(msg)
      elseif not pcall(self.steuerung, self, msg) then
        self.statistik.ungueltig = self.statistik.ungueltig + 1
      end
    end
    if jetzt() - letzterStand >= 2000 then
      letzterStand = jetzt()
      pcall(ws.send, jsonText({ typ = "stand", puffer = #self.eingang }))
    end
  end
end

-- Quelle: Radio-Bruecke per WebSocket (Adresse + Schluessel nur aus /etc/radio.cfg)
function Sender:brueckeQuelle()
  local pause = 2
  while self.aktiv do
    local url = self.cfg.bruecke
    if type(url) ~= "string" or not url:match("^wss?://") then
      self.meldung = "Keine Bruecken-Adresse in " .. K.KONFIG
      return
    end
    if not (http and http.websocket) then
      self.meldung = "HTTP/WebSocket ist im Spiel abgeschaltet"
      return
    end
    local kopf = nil
    if type(self.cfg.token) == "string" and self.cfg.token ~= "" then
      kopf = { ["Authorization"] = "Bearer " .. self.cfg.token }
    end
    local ws, err = http.websocket(url, kopf)
    if not ws then
      self.meldung = "Bruecke nicht erreichbar: " .. tostring(err)
    else
      pause = 2
      self.verbunden = true
      self.meldung = nil
      self.infoNeu = true
      pcall(ws.send, jsonText({ typ = "hallo", protokoll = K.PROTOKOLL, rolle = "sender",
                                name = self.cfg.name, version = K.VERSION }))
      -- Auch nach einem Fehler beim Lesen: Verbindung schliessen, als getrennt
      -- anzeigen und neu verbinden
      local ok, fehler = pcall(self.brueckeLesen, self, ws)
      pcall(ws.close)
      self.verbunden = false
      self.infoNeu = true
      if ok then
        self.meldung = "Verbindung zur Bruecke getrennt"
      elseif fehler == "Terminated" then
        error(fehler, 0)
      else
        self.meldung = BRUECKE_FEHLER .. "Verbindung nach Fehler getrennt (" .. tostring(fehler):sub(1, 60) .. ")"
      end
    end
    sleep(pause)
    pause = math.min(60, pause * 2)
  end
end

-- Wache um die Bruecken-Quelle: endet sie mit einem Fehler, gilt die Bruecke
-- als getrennt und die Quelle startet nach einer Pause neu, statt still zu
-- stehen, waehrend die Anzeige noch "verbunden" sagt.
function Sender:brueckeWache(pause_s)
  while self.aktiv do
    local ok, fehler = pcall(self.brueckeQuelle, self)
    self.verbunden = false
    self.infoNeu = true
    if ok then return end            -- keine Adresse / kein HTTP: Meldung steht schon
    if fehler == "Terminated" then error(fehler, 0) end
    self.meldung = BRUECKE_FEHLER .. "Quelle neu gestartet (" .. tostring(fehler):sub(1, 60) .. ")"
    self.statistik.neustarts = self.statistik.neustarts + 1
    sleep(pause_s or 5)
  end
end

-- Quellen ohne eigenen Takt (Datei, Testton): Eingang nur nachfuellen
function Sender:fuellen(holeBlock)
  while self.aktiv do
    while #self.eingang < K.START_BLOECKE + 2 do
      local b = holeBlock()
      if not b then return end
      self:audio(b)
    end
    os.pullEvent("radio_takt")
  end
end

function Sender:dateiQuelle(pfad)
  local f
  self:fuellen(function()
    for _ = 1, 2 do
      if not f then
        f = fs.open(pfad, "rb")
        if not f then self.meldung = "Datei fehlt: " .. tostring(pfad); return nil end
      end
      local d = f.read(K.BLOCK_BYTES)
      if d then return d end
      f.close(); f = nil     -- Dateiende: von vorn (Schleife)
    end
  end)
end

-- Netz-Durchsagen vom Pult (nur mit Schluessel)
function Sender:steuerDienst()
  local sock = self.ip.udp(K.STEUERPORT)
  local gesehen = {}
  while self.aktiv do
    local m, absIp, absPort = sock:empfangen(5)
    if type(m) == "table" and m.radio == K.PROTOKOLL and m.typ == "auftrag" then
      -- ein kaputtes Paket darf den Dienst nicht beenden
      local okP, ok, fehler = pcall(K.pruefeAuftrag, self.cfg, m, gesehen)
      if not okP then ok, fehler = false, "Auftrag ungueltig" end
      if ok then ok, fehler = self:durchsage(m.text) end
      sock:senden(absIp, absPort, { radio = K.PROTOKOLL, typ = "quittung", nonce = kurztext(m.nonce, 64),
                                    ok = ok == true, fehler = fehler })
    end
  end
end

-- Alle Ablaeufe starten (innerhalb von ip.starte)
function Sender:starte()
  local ip = self.ip
  ip.prozess(function() self:takt() end, "radio-takt")
  if self.quelle == "bruecke" then
    ip.prozess(function() self:brueckeWache() end, "radio-bruecke")
  elseif self.quelle == "datei" then
    ip.prozess(function() self:dateiQuelle(self.opt.datei) end, "radio-datei")
  elseif self.quelle == "ton" then
    local ton = K.tonQuelle()
    ip.prozess(function() self:fuellen(ton) end, "radio-ton")
  end
  ip.prozess(function() self:steuerDienst() end, "radio-steuer")
  if self.lokal then self.lokal:starte(true) end
  self.status = (self.quelle == "keine") and "aus" or "puffert"
  _G.__radio_sender = self
end

function Sender:stoppe()
  self.aktiv = false
  if _G.__radio_sender == self then _G.__radio_sender = nil end
  if self.lauf then self:sende({ typ = "ende", lauf = self.lauf, seq = self.seq }) end
  os.queueEvent("radio_wecken")
end

-- ================= Empfaenger =================
local Empfaenger = {}
Empfaenger.__index = Empfaenger

-- opt.lokal = true: kein eigener UDP-Port (Pakete kommen direkt vom Sender)
-- opt.verlauf = Tabelle: jede Wiedergabe wird eingetragen (fuer Tests)
function K.empfaenger(ip, cfg, opt)
  opt = opt or {}
  local E = setmetatable({
    ip = ip, cfg = cfg, opt = opt, kanal = cfg.kanal, lst = cfg.lautstaerke,
    lauf = nil, alteLaeufe = {}, alteNr = 0, anker = nil, bloecke = {}, pcm = {}, lstVon = {},
    hoechste = nil, endeSeq = nil, dekoder = nil, dekodiertBis = nil,
    lautsprecher = {}, timer = {}, wecker = {},
    info = nil, infoZeit = 0, durchsage = nil,
    statistik = { bloecke = 0, gespielt = 0, stille = 0, neuSync = 0, verworfen = 0, fehler = 0, abgewiesen = 0 },
    verlauf = opt.verlauf,
  }, Empfaenger)
  E:lautsprecherSuchen()
  return E
end

function Empfaenger:lautsprecherSuchen()
  local neu = {}
  for _, n in ipairs(peripheral.getNames()) do
    if peripheral.hasType(n, "speaker") then
      neu[n] = self.lautsprecher[n] or { obj = peripheral.wrap(n) }
    end
  end
  self.lautsprecher = neu
end

function Empfaenger:anzahlLautsprecher()
  local n = 0
  for _ in pairs(self.lautsprecher) do n = n + 1 end
  return n
end

function Empfaenger:zustand()
  if self:anzahlLautsprecher() == 0 then return "kein Lautsprecher" end
  for _, ls in pairs(self.lautsprecher) do
    if ls.naechste then return "spielt" end
  end
  if self.lauf and not self.endeSeq then return "wartet" end
  return "aus"
end

function Empfaenger:zeitVon(seq)
  return self.anker.zeit + (seq - self.anker.seq) * K.BLOCK_MS
end

-- kleinste Folgenummer, die noch gebraucht wird
function Empfaenger:untergrenze()
  local u
  for _, ls in pairs(self.lautsprecher) do
    if ls.naechste and (not u or ls.naechste < u) then u = ls.naechste end
  end
  return u
end

function Empfaenger:aufraeumen()
  local u = self:untergrenze()
  if not u then return end
  for seq in pairs(self.bloecke) do if seq < u then self.bloecke[seq] = nil end end
  for seq in pairs(self.pcm) do if seq < u then self.pcm[seq] = nil; self.lstVon[seq] = nil end end
end

function Empfaenger:neuerLauf(lauf, seq, zeit)
  local t = jetzt()
  -- Beendete Laeufe 60 s lang ignorieren (verspaetete Bloecke). nr = Reihenfolge,
  -- die Uhr allein trennt Laeufe in derselben Millisekunde nicht.
  if self.lauf then
    self.alteNr = self.alteNr + 1
    self.alteLaeufe[self.lauf] = { zeit = t, nr = self.alteNr }
  end
  local n = 0
  for l, a in pairs(self.alteLaeufe) do
    if t - a.zeit > 60000 then self.alteLaeufe[l] = nil else n = n + 1 end
  end
  -- Speichergrenze (der Strom ist nicht signiert): die aeltesten vergessen
  while n > K.MAX_ALTE_LAEUFE do
    local weg
    for l, a in pairs(self.alteLaeufe) do
      if not weg or a.nr < self.alteLaeufe[weg].nr then weg = l end
    end
    self.alteLaeufe[weg] = nil
    n = n - 1
    self.statistik.abgewiesen = self.statistik.abgewiesen + 1
  end
  self.lauf = lauf
  self.anker = { seq = seq, zeit = zeit }
  self.bloecke, self.pcm, self.lstVon = {}, {}, {}
  self.hoechste, self.endeSeq = nil, nil
  self.dekoder = dfpwm.make_decoder()
  self.dekodiertBis = nil
  for _, ls in pairs(self.lautsprecher) do
    ls.naechste, ls.start = nil, nil
  end
  self.timer = {}
end

-- Ein Paket vom Sender verarbeiten
function Empfaenger:paket(m)
  if type(m) ~= "table" or m.radio ~= K.PROTOKOLL or m.k ~= self.kanal then return end
  if m.typ == "block" then
    -- Lauf-Kennung: Zahl oder Text (Zahl ohne NaN, sonst taugt sie nicht als Schluessel)
    local lauf = m.lauf
    if type(lauf) == "number" then lauf = zahl(lauf) elseif type(lauf) ~= "string" then lauf = nil end
    if type(m.daten) ~= "string" or #m.daten ~= K.BLOCK_BYTES or not zahl(m.seq) or m.seq % 1 ~= 0
      or not zahl(m.zeit) or lauf == nil or self.alteLaeufe[lauf] then return end
    -- Spielzeit zu weit voraus (neuer Lauf: sein Anker): abweisen, damit
    -- eingespeiste Bloecke weder Speicher belegen noch einen Lauf uebernehmen
    local neu = lauf ~= self.lauf
    if (neu and m.zeit or self:zeitVon(m.seq)) - jetzt() > K.ANNAHME_VORAUS_MS then
      self.statistik.abgewiesen = self.statistik.abgewiesen + 1
      return
    end
    if neu then self:neuerLauf(lauf, m.seq, m.zeit) end
    self.statistik.bloecke = self.statistik.bloecke + 1
    if not self.hoechste or m.seq > self.hoechste then self.hoechste = m.seq end
    if self:anzahlLautsprecher() == 0 then return end      -- nur Anzeige
    if self.dekodiertBis and m.seq <= self.dekodiertBis then
      self.statistik.verworfen = self.statistik.verworfen + 1
      return
    end
    -- Liegengebliebenes wegwerfen (Spielzeit vorbei, nie gebraucht)
    local grenze = jetzt() - 2000
    local anzahl = 0
    for s in pairs(self.bloecke) do
      if self:zeitVon(s) < grenze then self.bloecke[s] = nil else anzahl = anzahl + 1 end
    end
    for s in pairs(self.pcm) do
      if self:zeitVon(s) < grenze then self.pcm[s], self.lstVon[s] = nil, nil end
    end
    if self.bloecke[m.seq] == nil and anzahl >= K.MAX_GESPEICHERT then
      self.statistik.abgewiesen = self.statistik.abgewiesen + 1
      return
    end
    if self:zeitVon(m.seq) >= grenze then
      self.bloecke[m.seq] = { daten = m.daten, lst = klemme(zahl(m.lst) or 1, 0, 3) }
    end
    os.queueEvent("radio_paket")
  elseif m.typ == "ende" then
    if self.lauf ~= nil and m.lauf == self.lauf and zahl(m.seq) then self.endeSeq = m.seq end
    os.queueEvent("radio_paket")
  elseif m.typ == "info" then
    -- nur bekannte Felder mit passendem Typ uebernehmen (Anzeige rechnet damit)
    local lst = zahl(m.lst)
    self.info = { name = kurztext(m.name, 60), titel = kurztext(m.titel), kuenstler = kurztext(m.kuenstler),
                  album = kurztext(m.album), status = kurztext(m.status, 20),
                  lst = lst and klemme(lst, 0, 3), stumm = m.stumm == true, verbunden = m.verbunden == true }
    self.infoZeit = jetzt()
    os.queueEvent("radio_anzeige")
  elseif m.typ == "durchsage" then
    if type(m.text) == "string" and zahl(m.zeit) then
      self.durchsage = { text = m.text:sub(1, 200), ab = m.zeit,
                         bis = m.zeit + klemme(zahl(m.dauer) or 2500, 0, 180000) + 5000 }
      os.queueEvent("radio_anzeige")
    end
  end
end

-- PCM fuer einen Block. Der DFPWM-Dekoder hat Zustand: Bloecke werden
-- streng der Reihe nach und genau einmal dekodiert. Fehlt ein Block, wird
-- erst kurz vor seiner Spielzeit (K.FRIST_MS) Stille eingesetzt - vorher
-- kann er noch unterwegs sein.
-- Rueckgabe: pcm, lst | nil, "warten" (Block kann noch kommen)
--                     | nil, "ende"   (Lauf zu Ende oder Strom abgerissen)
function Empfaenger:pcmVon(seq)
  if self.pcm[seq] then return self.pcm[seq], self.lstVon[seq] end
  if self.dekodiertBis and seq <= self.dekodiertBis then return nil, "ende" end
  local von = self.dekodiertBis and (self.dekodiertBis + 1) or seq
  for s = von, seq do
    local b = self.bloecke[s]
    if b then
      self.pcm[s], self.lstVon[s] = self.dekoder(b.daten), b.lst
      self.bloecke[s] = nil
    else
      if self.endeSeq and s >= self.endeSeq then return nil, "ende" end
      if not (self.hoechste and s <= self.hoechste + K.LUECKE_BLOECKE) then return nil, "ende" end
      if self:zeitVon(s) - jetzt() > K.FRIST_MS then return nil, "warten" end
      self.pcm[s], self.lstVon[s] = STILLE, 0
      self.statistik.stille = self.statistik.stille + 1
    end
    self.dekodiertBis = s
  end
  return self.pcm[seq], self.lstVon[seq]
end

-- Einen Block auf einen Lautsprecher geben. true = angenommen,
-- sonst false und "warten" / "ende" / "voll"
function Empfaenger:spiele(name, ls, seq)
  local pcm, lst = self:pcmVon(seq)
  if not pcm then
    if lst == "ende" then ls.naechste = nil end
    return false, lst
  end
  local vol = klemme((lst or 1) * self.lst, 0, 3)
  if not ls.obj.playAudio(pcm, vol) then
    ls.voll = true
    return false, "voll"
  end
  ls.voll = true          -- CC: nur ein Block wartet; frei erst nach speaker_audio_empty
  ls.naechste = seq + 1
  ls.ende = self:zeitVon(seq) + K.BLOCK_MS
  self.statistik.gespielt = self.statistik.gespielt + 1
  if self.verlauf then
    self.verlauf[#self.verlauf + 1] = { ls = name, seq = seq, zeit = jetzt(), lauf = self.lauf }
  end
  return true
end

-- Weckt die Wiedergabe kurz vor der Frist eines fehlenden Blocks
function Empfaenger:weckeVor(seq)
  local wann = self:zeitVon(seq) - K.FRIST_MS
  local id = os.startTimer(math.max(0, (wann - jetzt()) / 1000))
  self.wecker[id] = true
end

-- Naechsten Block auf einen Lautsprecher geben, sobald sein Puffer frei ist
-- (CC: ein Block wartet, er geht zum Spieler, wenn dem weniger als 0,5 s
-- bleiben; danach kommt speaker_audio_empty)
function Empfaenger:fuettern(name)
  local ls = self.lautsprecher[name]
  if not ls or not ls.naechste then return end
  local seq = ls.naechste
  local rest = self:zeitVon(seq) - jetzt()
  if rest < K.SPAET_MS then
    -- leergelaufen (Rechner hing, Ereignis verloren): neu ansetzen
    ls.naechste, ls.voll = nil, false
    self.statistik.neuSync = self.statistik.neuSync + 1
    self:planen()
  elseif not ls.voll and rest <= K.MAX_VORAUS_MS then
    local _, grund = self:spiele(name, ls, seq)
    if grund == "warten" then self:weckeVor(seq) end
  end
  self:aufraeumen()
end

-- Freie Lautsprecher gemeinsam auf den naechsten Block mit genug Vorlauf
-- ansetzen (ein Zeitgeber fuer alle: sie starten im selben Moment)
function Empfaenger:planen()
  if not self.anker then return end
  local t = jetzt()
  local frei = {}
  for name, ls in pairs(self.lautsprecher) do
    if not ls.naechste and not ls.start then frei[#frei + 1] = name end
  end
  if #frei == 0 then return end
  local beste
  for seq in pairs(self.bloecke) do
    if self:zeitVon(seq) - t >= 60 and (not beste or seq < beste) then beste = seq end
  end
  if not beste then return end
  local id = os.startTimer(math.max(0, (self:zeitVon(beste) - t) / 1000))
  self.timer[id] = beste
  for _, name in ipairs(frei) do
    self.lautsprecher[name].start = { seq = beste, timer = id }
  end
end

-- Startzeit erreicht: ersten Block auf alle dafuer angesetzten Lautsprecher
function Empfaenger:startTimer(id)
  local seq = self.timer[id]
  if not seq then return false end
  self.timer[id] = nil
  local liste = {}
  for name, ls in pairs(self.lautsprecher) do
    if ls.start and ls.start.timer == id then
      ls.start = nil
      liste[#liste + 1] = name
    end
  end
  if #liste == 0 then return true end
  if self.dekodiertBis and seq > self.dekodiertBis + 1 and not self:untergrenze() then
    -- niemand spielt gerade: Bloecke davor muessen nicht dekodiert werden
    for s in pairs(self.bloecke) do
      if s < seq then self.bloecke[s] = nil end
    end
    self.dekodiertBis = seq - 1
  end
  -- vorher dekodieren, damit alle Lautsprecher direkt nacheinander starten
  if not self:pcmVon(seq) then return true end
  for _, name in ipairs(liste) do
    local ls = self.lautsprecher[name]
    -- spielt noch Altes (z. B. Sender neu gestartet)? Dann erst anhalten.
    if ls.ende and ls.ende > jetzt() + 50 and ls.obj.stop then
      pcall(ls.obj.stop)
      ls.voll = false
    end
    self:spiele(name, ls, seq)
  end
  return true
end

-- Wiedergabe-Ablauf: Startzeiten, Lautsprecher-Ereignisse, Geraetewechsel
function Empfaenger:wiedergabe()
  while true do
    local e, a = os.pullEvent()
    if e == "timer" then
      if self.wecker[a] then
        self.wecker[a] = nil
        for name in pairs(self.lautsprecher) do self:fuettern(name) end
      else
        self:startTimer(a)
      end
    elseif e == "speaker_audio_empty" then
      local ls = self.lautsprecher[a]
      if ls then
        ls.voll = false
        self:fuettern(a)
      end
    elseif e == "radio_paket" then
      self:planen()
      for name, ls in pairs(self.lautsprecher) do
        if ls.naechste then self:fuettern(name) end
      end
    elseif e == "peripheral" or e == "peripheral_detach" then
      self:lautsprecherSuchen()
      self:planen()
    end
  end
end

function Empfaenger:netz()
  local sock = self.ip.udp(K.PORT)
  while true do
    local m = sock:empfangen()
    if m then
      -- ein kaputtes Paket darf den Empfang nicht beenden
      local ok, err = pcall(self.paket, self, m)
      if not ok then
        self.statistik.fehler = (self.statistik.fehler or 0) + 1
        self.letzterFehler = tostring(err)
      end
    end
  end
end

function Empfaenger:starte(lokal)
  if not lokal and not self.opt.lokal then
    self.ip.prozess(function() self:netz() end, "radio-netz")
    _G.__radio_empfaenger = self      -- fuer "radio status" (und Tests)
  end
  self.ip.prozess(function() self:wiedergabe() end, "radio-wiedergabe")
end

function Empfaenger:stoppe()
  if _G.__radio_empfaenger == self then _G.__radio_empfaenger = nil end
end

-- ================= Anzeige auf Monitoren =================
-- Zeigt Sender, Titel und Durchsagen gross auf einem Monitor.
function K.zeichneMonitor(mon, info, durchsage, zustand)
  local t = jetzt()
  local aktiv = durchsage and t >= durchsage.ab and t <= durchsage.bis
  mon.setTextScale(aktiv and 2 or 1)
  local w, h = mon.getSize()
  local farbig = mon.isColor()
  mon.setBackgroundColor(aktiv and (farbig and colors.red or colors.white) or colors.black)
  mon.setTextColor(aktiv and (farbig and colors.white or colors.black) or colors.white)
  mon.clear()
  local function mitte(y, text)
    text = text:sub(1, w)
    mon.setCursorPos(math.max(1, math.floor((w - #text) / 2) + 1), y)
    mon.write(text)
  end
  if aktiv then
    mitte(1, "DURCHSAGE")
    local zeilen = {}
    local zeile = ""
    for wort in durchsage.text:gmatch("%S+") do
      if #zeile + #wort + 1 > w then zeilen[#zeilen + 1] = zeile; zeile = wort
      else zeile = (zeile == "" and wort) or (zeile .. " " .. wort) end
    end
    if zeile ~= "" then zeilen[#zeilen + 1] = zeile end
    local y0 = math.max(2, math.floor((h - #zeilen) / 2) + 1)
    for i, z in ipairs(zeilen) do if y0 + i - 1 <= h then mitte(y0 + i - 1, z) end end
    return
  end
  if farbig then mon.setTextColor(colors.yellow) end
  mitte(1, (info and info.name) or "Radio")
  mon.setTextColor(colors.white)
  if info and info.titel then
    mitte(math.max(2, math.floor(h / 2)), info.titel)
    if info.kuenstler then
      if farbig then mon.setTextColor(colors.lightGray) end
      mitte(math.max(3, math.floor(h / 2) + 1), info.kuenstler)
    end
  end
  if farbig then mon.setTextColor(colors.gray) end
  mitte(h, zustand or "")
end

K.Sender, K.Empfaenger = Sender, Empfaenger
return K
