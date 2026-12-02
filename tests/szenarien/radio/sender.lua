-- Radio-Sender 10.0.0.10 (Szenario "radio"): erzeugt eine lokale DFPWM-
-- Quelle, ersetzt die Bruecke durch eine WebSocket-Attrappe und startet das
-- echte Programm "radio sender". Ablauf (t0 = erste Verbindung zur Bruecke):
--   t0 + 7 s   radio durchsage --datei eins.dfpwm ... (am Sender selbst, relativer
--              Pfad im Arbeitsverzeichnis /ansagen der Shell)
--   t0 + 10 s  Bruecke trennt; der Sender verbindet neu, der Strom laeuft weiter
-- Bericht fuer den Test-Client auf Diskette 1: /disk/sender.txt
local T = require("t")
local mock = require("mock_radio")
local kern = require("radio_kern")

periphemu.create("top", "modem")
periphemu.create("left", "drive")
peripheral.call("left", "insertDisk", 1)
T.netz("10.0.0.10")

local URL, TOKEN = "ws://bruecke.test:8080/radio", "test-token-123"
T.datei("/etc/radio.cfg", {
  rolle = "sender", kanal = 1, name = "Testfunk", bruecke = URL, token = TOKEN,
  schluessel = "test-schluessel-456", durchsageLautstaerke = 1.5,
  ziele = { "255.255.255.255" },
})

local fehler = {}
local bericht = { fehler = fehler }
local altPrintError = printError
_G.printError = function(...)
  local t = {}
  for i = 1, select("#", ...) do t[#t + 1] = tostring((select(i, ...))) end
  fehler[#fehler + 1] = table.concat(t, " ")
  return altPrintError(...)
end

local function ablauf()
  -- Lokale DFPWM-Quelle: Tonleiter, 52 Bloecke (26 s) und eine kurze Ansage
  -- (2 Bloecke + 1000 Byte) fuer die Durchsage mit Datei
  local ton = kern.tonQuelle()
  local f = fs.open("/quelle.dfpwm", "wb")
  for _ = 1, 52 do f.write(ton()); sleep(0) end
  f.close()
  fs.makeDir("/ansagen")
  local a = fs.open("/ansagen/eins.dfpwm", "wb")
  a.write(ton()); a.write(ton()); a.write(ton():sub(1, 1000))
  a.close()

  -- Sollwerte fuer den Client: Gong- und Ansage-Bloecke, wie sie im Strom sein muessen
  bericht.gong = {}
  for _, b in ipairs(kern.inBloecke(kern.gongPcm())) do bericht.gong[#bericht.gong + 1] = mock.hash(b) end
  bericht.ansage = {}
  local fa = fs.open("/ansagen/eins.dfpwm", "rb")
  while true do
    local d = fa.read(kern.BLOCK_BYTES)
    if not d then break end
    if #d < kern.BLOCK_BYTES then d = d .. kern.DFPWM_STILLE:rep(kern.BLOCK_BYTES - #d) end
    bericht.ansage[#bericht.ansage + 1] = mock.hash(d)
  end
  fa.close()

  local bruecke = mock.bruecke({
    url = URL, token = TOKEN, datei = "/quelle.dfpwm", vorlauf = 8, takt_ms = 500,
    nachrichten = {
      { 0, textutils.serializeJSON({ typ = "hallo", name = "Testbruecke", format = "dfpwm", protokoll = 1 }) },
      { 0, textutils.serializeJSON({ typ = "lautstaerke", prozent = 80, stumm = false }) },
      { 300, textutils.serializeJSON({ typ = "titel", titel = "Testlied",
        kuenstler = { "Interpret A", "Interpret B" }, album = "Testalbum" }) },
    },
    trennen = { [1] = 10000 },
  })

  -- Falscher Bruecken-Schluessel: Sender meldet die Ablehnung
  local probe = setmetatable({ cfg = { bruecke = URL, token = "falsch", name = "Probe" },
                               aktiv = true, eingang = {} }, kern.Sender)
  parallel.waitForAny(function() probe:brueckeQuelle() end, function() sleep(0.5) end)
  bericht.falsch = probe.meldung

  -- Fehlermeldung der Bruecke: bleibt bei spielt=false, verschwindet bei
  -- spielt=true; andere Meldungen bleiben stehen
  local s2 = setmetatable({ cfg = { name = "Probe" }, aktiv = true, eingang = {} }, kern.Sender)
  local function nach(nachricht)
    s2:steuerung(textutils.serializeJSON(nachricht))
    return tostring(s2.meldung)
  end
  bericht.meldungen = {
    nach({ typ = "fehler", text = "snapserver nicht erreichbar" }),
    nach({ typ = "status", spielt = false }),
    nach({ typ = "status", spielt = true }),
    nach({ typ = "hallo", name = "Testbruecke", format = "ogg", protokoll = 1 }),
    nach({ typ = "status", spielt = true }),
  }

  -- Pruefbefunde q38 an der Bruecken-Quelle, ohne Netz (vor dem echten Sender)
  local q = {}
  bericht.q38 = q
  local function probeSender(cfg)
    return setmetatable({ cfg = cfg or { name = "Probe" }, aktiv = true, eingang = {}, rest = "",
      statistik = { empfangen = 0, verworfen = 0, ungueltig = 0, neustarts = 0 } }, kern.Sender)
  end
  -- WebSocket-Attrappe: liefert die Nachrichten der Liste, danach "geschlossen"
  local function wsAttrappe(liste, beimSchliessen)
    local i = 0
    return {
      receive = function()
        i = i + 1
        local n = liste[i]
        if not n then return nil, "Verbindung geschlossen" end
        return n[1], n[2]
      end,
      send = function() end,
      close = function() if beimSchliessen then beimSchliessen() end end,
    }
  end
  local block = string.rep("U", kern.BLOCK_BYTES)

  -- 1: Kuenstler-Liste mit Eintraegen, die kein Text sind
  local s3 = probeSender()
  q.listeOk = pcall(s3.steuerung, s3, '{"typ":"titel","titel":"T","kuenstler":[true,"B",{"a":1}]}')
  q.kuenstler = tostring(s3.kuenstler)
  q.listeLeerOk = pcall(s3.steuerung, s3, '{"typ":"titel","titel":"T","kuenstler":[true]}')
  q.kuenstlerLeer = tostring(s3.kuenstler)

  -- 1: eine Nachricht, an der die Auswertung scheitert, beendet das Lesen nicht
  local s4 = probeSender()
  s4.steuerung = function(self, msg)
    if msg == "BOOM" then error("boom", 0) end
    return kern.Sender.steuerung(self, msg)
  end
  q.lesenOk = pcall(s4.brueckeLesen, s4, wsAttrappe({ { "BOOM", false }, { block, true } }))
  q.ungueltig, q.empfangen = s4.statistik.ungueltig, s4.statistik.empfangen

  -- 1: Fehler beim Lesen: Verbindung zu, als getrennt angezeigt, neu verbunden
  local echtWs = http.websocket
  local verbindungen, geschlossen = 0, 0
  http.websocket = function()
    verbindungen = verbindungen + 1
    return wsAttrappe({ { block, true } }, function() geschlossen = geschlossen + 1 end)
  end
  local s5 = probeSender({ bruecke = URL, name = "Probe" })
  s5.audio = function() error("kaputt", 0) end
  -- pcall: ein Fehler, der aus der Quelle entkommt, laesst nur diese Probe
  -- scheitern, nicht das ganze Szenario
  parallel.waitForAny(function()
    local ok, err = pcall(s5.brueckeQuelle, s5)
    q.quelleEnde = ok and "beendet" or tostring(err)
  end, function()
    mock.warte(function() return geschlossen >= 1 end, 5)
    q.nachFehler = { verbunden = s5.verbunden, meldung = tostring(s5.meldung) }
    mock.warte(function() return verbindungen >= 2 end, 10)
  end)
  s5.aktiv = false
  http.websocket = echtWs
  q.verbindungen, q.geschlossen = verbindungen, geschlossen

  -- 1: die Wache startet eine abgestuerzte Quelle neu
  local s6 = probeSender({ bruecke = URL, name = "Probe" })
  local starts = 0
  s6.brueckeQuelle = function(self)
    starts = starts + 1
    if starts == 1 then self.verbunden = true; error("absturz", 0) end
    q.wache = { verbunden = self.verbunden, meldung = tostring(self.meldung), neustarts = self.statistik.neustarts }
  end
  q.wacheOk = pcall(s6.brueckeWache, s6, 0.1)
  q.wacheStarts = starts

  -- 6: Texte der Bruecke gekuerzt, nur Texte uebernommen
  local s7 = probeSender()
  local ok1 = pcall(s7.steuerung, s7, textutils.serializeJSON({ typ = "fehler", text = string.rep("x", 100000) }))
  q.fehlerLaenge = #tostring(s7.meldung)
  local ok2 = pcall(s7.steuerung, s7, '{"typ":"hallo","name":{},"format":{"a":1}}')
  q.format, q.name = tostring(s7.meldung), tostring(s7.brueckeName)
  local ok3 = pcall(s7.steuerung, s7,
    textutils.serializeJSON({ typ = "hallo", name = string.rep("n", 100), format = "dfpwm" }))
  q.nameLaenge = #tostring(s7.brueckeName)
  q.texteOk = ok1 and ok2 and ok3

  -- erst senden, wenn beide Empfaenger lauschen
  mock.warteAufDatei({ "/disk/bereit1", "/disk/bereit2" }, 120)

  local function regie()
    mock.warte(function() return bruecke.verbindungen >= 1 end, 60)
    local t0 = bruecke.zeiten[1]
    if not t0 then
      fehler[#fehler + 1] = "Sender hat die Bruecke nicht erreicht"
      t0 = os.epoch("utc")
    end
    mock.schreibe("/disk/plan.txt", { start = t0 })
    mock.warteBisZeit(t0 + 7000)
    -- relativer Pfad: radio durchsage loest ihn im Arbeitsverzeichnis der Shell auf
    shell.setDir("ansagen")
    local zeilen = mock.ausgabe(function()
      shell.run("/Apps/radio.lua", "durchsage", "--datei", "eins.dfpwm", "Achtung", "Test", "eins")
    end)
    shell.setDir("")
    bericht.ortsDurchsage = table.concat(zeilen, " / ")
    mock.warteAufDatei("/disk/stopp", 300)
    local s = _G.__radio_sender
    bericht.aktiv = s ~= nil and s.aktiv == true
    if s then
      bericht.statistik = s.statistik
      bericht.status = s.status
      bericht.meldung = s.meldung
    end
    bericht.bruecke = { verbindungen = bruecke.verbindungen, abgelehnt = bruecke.abgelehnt,
      gesendet = bruecke.gesendet, bloecke = bruecke.bloecke, kopf = bruecke.kopf,
      empfangen = bruecke.empfangen, hashes = bruecke.hashes }
  end

  parallel.waitForAny(function()
    shell.run("/Apps/radio.lua", "sender")
    fehler[#fehler + 1] = "radio sender hat sich beendet"
    while true do os.pullEvent() end
  end, regie)
end

local ok, err = pcall(ablauf)
if not ok then fehler[#fehler + 1] = "Testskript: " .. tostring(err) end
mock.schreibe("/disk/sender.txt", bericht)
