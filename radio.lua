-- radio.lua - Ingame-Radio: Sender, Empfaenger und Durchsagen (CraftOS 1.9)
--
--   radio                       laeuft als Sender oder Empfaenger (/etc/radio.cfg),
--                               ohne Einstellungen startet der Assistent
--   radio sender [quelle]       Quelle: bruecke (Standard, wenn eingerichtet),
--                               datei <pfad.dfpwm>, ton (Testton), keine
--   radio empfaenger [kanal]    spielt auf allen angeschlossenen Lautsprechern
--   radio durchsage [--datei <pfad.dfpwm>] <text>
--                               Gong (+ Ansage) und Text auf allen Empfaengern
--   radio einrichten            Rolle, Kanal, Name, Bruecke, Schluessel
--   radio status                Einstellungen anzeigen (Geheimnisse verdeckt)
--
-- Audio: DFPWM 48 kHz mono in Bloecken zu 0,5 s per UDP-Rundsendung (Port 5300).
-- Alle Empfaenger spielen zeitgleich. Die Bruecke (Music Assistant / Internet-
-- radio) liefert per WebSocket; ihre Adresse und alle Schluessel stehen nur in
-- /etc/radio.cfg auf dem Computer - nie im Repo. Mehr: docs/radio.md

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local kern = require("radio_kern")
local args = { ... }
local befehl = args[1]
local cfg = kern.ladeKonfig()
local farbig = term.isColor()

local function farbe(f) if farbig then term.setTextColor(f) end end

local function hilfe()
  print("Ingame-Radio " .. kern.VERSION)
  print("  radio sender [bruecke|datei <pfad>|ton|keine]")
  print("  radio empfaenger [kanal]")
  print("  radio durchsage [--datei <pfad>] <text>")
  print("  radio einrichten")
  print("  radio status")
end

local function verdeckt(s)
  if type(s) ~= "string" or s == "" then return "-" end
  return "gesetzt (" .. #s .. " Zeichen)"
end

local function zeile(y, links, rechts, f)
  term.setCursorPos(1, y)
  term.clearLine()
  farbe(colors.lightGray)
  write(links)
  farbe(f or colors.white)
  local w = term.getSize()
  write(tostring(rechts or ""):sub(1, math.max(0, w - #links)))
end

local function monitore()
  local liste = {}
  for _, n in ipairs(peripheral.getNames()) do
    if peripheral.hasType(n, "monitor") then liste[#liste + 1] = peripheral.wrap(n) end
  end
  return liste
end

local function zeichneMonitore(e)
  if not e then return end
  for _, m in ipairs(monitore()) do
    pcall(kern.zeichneMonitor, m, e.info, e.durchsage, e:zustand())
  end
end

-- ================= Sender =================
local function zeichneSender(s)
  local w, h = term.getSize()
  term.setBackgroundColor(colors.black)
  term.clear()
  term.setCursorPos(1, 1)
  farbe(colors.yellow)
  write(("Radio-Sender: " .. s.cfg.name):sub(1, w))
  local q = s.quelle
  if q == "bruecke" then
    q = "Bruecke (" .. (s.verbunden and "verbunden" or "getrennt") .. ")"
  elseif q == "datei" then
    q = "Datei " .. tostring(s.opt.datei)
  elseif q == "ton" then
    q = "Testton"
  end
  zeile(2, "Kanal:    ", s.cfg.kanal .. "   Port " .. kern.PORT)
  zeile(3, "Quelle:   ", q, s.verbunden and colors.lime or colors.white)
  zeile(4, "Status:   ", s.status, s.status == "spielt" and colors.lime or colors.orange)
  zeile(5, "Titel:    ", s.titel or "-")
  zeile(6, "Kuenstler:", " " .. (s.kuenstler or "-"))
  zeile(7, "Lautst.:  ", math.floor(s.lst * 100 + 0.5) .. " %" .. (s.stumm and " (stumm)" or ""))
  local st = s.statistik
  zeile(8, "Eingang:  ", #s.eingang .. " Bloecke   gesendet " .. st.gesendet)
  zeile(9, "Verloren: ", "verworfen " .. st.verworfen .. "   Unterlaeufe " .. st.unterlaeufe)
  zeile(10, "Durchsag.:", " " .. st.durchsagen .. (#s.durchsagen > 0 and "  (laeuft)" or ""))
  if s.lokal then
    zeile(11, "Hier:     ", s.lokal:anzahlLautsprecher() .. " Lautsprecher, " .. s.lokal:zustand())
  end
  if s.meldung then zeile(12, "Meldung:  ", s.meldung, colors.red) end
  term.setCursorPos(1, h)
  farbe(colors.gray)
  write("[D] Durchsage  [Q] Beenden")
  farbe(colors.white)
end

local function senderOberflaeche(s)
  local _, h = term.getSize()
  local timer = os.startTimer(0)
  while true do
    local e, a = os.pullEvent()
    if e == "timer" and a == timer then
      zeichneSender(s)
      if s.lokal then zeichneMonitore(s.lokal) end
      timer = os.startTimer(0.5)
    elseif e == "radio_anzeige" and s.lokal then
      zeichneMonitore(s.lokal)
    elseif e == "char" and (a == "q" or a == "Q") then
      return
    elseif e == "char" and (a == "d" or a == "D") then
      term.setCursorPos(1, h)
      term.clearLine()
      farbe(colors.yellow)
      write("Durchsage: ")
      farbe(colors.white)
      local text = read()
      if text and text:match("%S") then s:durchsage(text) end
      timer = os.startTimer(0)
    end
  end
end

local function laufSender(quelle, datei)
  local ip = require("ipstack")
  ip.starte(function()
    print("Radio-Sender startet, Gong wird vorbereitet ...")
    local s = kern.sender(ip, cfg, { quelle = quelle, datei = datei })
    s:starte()
    local ok, err = pcall(senderOberflaeche, s)
    s:stoppe()
    term.setCursorPos(1, select(2, term.getSize()))
    term.clearLine()
    if not ok and err ~= "Terminated" then error(err, 0) end
  end)
end

-- ================= Empfaenger =================
local function zeichneEmpfaenger(e)
  local w, h = term.getSize()
  term.setBackgroundColor(colors.black)
  term.clear()
  term.setCursorPos(1, 1)
  farbe(colors.yellow)
  write(("Radio-Empfaenger  Kanal " .. e.kanal):sub(1, w))
  local info = e.info
  local alter = info and math.floor((kern.jetzt() - e.infoZeit) / 1000)
  zeile(2, "Sender:   ", info and (tostring(info.name) .. (alter > 10 and ("  (still seit " .. alter .. " s)") or ""))
    or "noch nichts gehoert")
  zeile(3, "Titel:    ", info and info.titel or "-")
  zeile(4, "Kuenstler:", " " .. (info and info.kuenstler or "-"))
  local z = e:zustand()
  zeile(5, "Status:   ", z, z == "spielt" and colors.lime or colors.orange)
  zeile(6, "Lautspr.: ", e:anzahlLautsprecher())
  zeile(7, "Lautst.:  ", math.floor(e.lst * 100 + 0.5) .. " % (hier)"
    .. (info and info.lst and ("  x " .. math.floor(info.lst * 100 + 0.5) .. " % (Sender)") or ""))
  local st = e.statistik
  zeile(8, "Bloecke:  ", st.bloecke .. " empfangen, " .. st.gespielt .. " gespielt")
  zeile(9, "Luecken:  ", st.stille .. " Stille, " .. st.neuSync .. " neu angesetzt")
  local d = e.durchsage
  local t = kern.jetzt()
  if d and t >= d.ab and t <= d.bis then
    term.setCursorPos(1, 11)
    farbe(colors.red)
    print("DURCHSAGE:")
    farbe(colors.white)
    print(d.text)
  end
  term.setCursorPos(1, h)
  farbe(colors.gray)
  write("[+/-] Lautstaerke  [Q] Beenden")
  farbe(colors.white)
end

local function empfaengerOberflaeche(e)
  local timer = os.startTimer(0)
  while true do
    local ev, a = os.pullEvent()
    if ev == "timer" and a == timer then
      zeichneEmpfaenger(e)
      zeichneMonitore(e)
      timer = os.startTimer(1)
    elseif ev == "radio_anzeige" then
      zeichneEmpfaenger(e)
      zeichneMonitore(e)
    elseif ev == "char" then
      if a == "q" or a == "Q" then return end
      if a == "+" or a == "-" then
        e.lst = math.max(0, math.min(3, e.lst + (a == "+" and 0.1 or -0.1)))
        cfg.lautstaerke = math.floor(e.lst * 10 + 0.5) / 10
        kern.speichereKonfig(cfg)
        zeichneEmpfaenger(e)
      end
    end
  end
end

local function laufEmpfaenger()
  local ip = require("ipstack")
  ip.starte(function()
    local e = kern.empfaenger(ip, cfg)
    e:starte()
    local ok, err = pcall(empfaengerOberflaeche, e)
    e:stoppe()
    term.setCursorPos(1, select(2, term.getSize()))
    term.clearLine()
    if not ok and err ~= "Terminated" then error(err, 0) end
  end)
end

-- ================= Durchsage =================
local function durchsage()
  local datei, von = nil, 2
  if args[2] == "--datei" then datei, von = args[3] and shell.resolve(args[3]), 4 end
  local text = table.concat(args, " ", von)
  if text == "" then
    print("Aufruf: radio durchsage [--datei <pfad.dfpwm>] <text>")
    return
  end
  -- Laeuft der Sender auf diesem Computer (anderer Tab, Desktop-Fenster)?
  local s = _G.__radio_sender
  if s and s.aktiv then
    local ok, err = s:durchsage(text, datei)
    if ok then print("Durchsage eingereiht.") else printError(err) end
    return
  end
  if datei then
    printError("--datei geht nur am Sender selbst.")
    return
  end
  local ip = require("ipstack")
  ip.starte(function()
    local ok, err = kern.durchsageAnfordern(ip, cfg, text)
    if ok then print("Durchsage angenommen.") else printError("Abgelehnt: " .. tostring(err)) end
  end)
end

-- ================= Einrichten =================
-- Zeitpunkte der Eingaben: zusaetzlicher Zufall fuer einen neuen Schluessel
local tippzeiten = {}

local function frage(text, vorgabe, ersatz)
  farbe(colors.yellow)
  write(text)
  farbe(colors.lightGray)
  if vorgabe ~= nil and vorgabe ~= "" and not ersatz then write(" [" .. tostring(vorgabe) .. "]") end
  if vorgabe ~= nil and vorgabe ~= "" and ersatz then write(" [unveraendert]") end
  farbe(colors.white)
  write(": ")
  local a = read(ersatz)
  tippzeiten[#tippzeiten + 1] = os.epoch("utc") .. "/" .. os.clock()
  if a == "" then return vorgabe end
  return a
end

-- Neuer Durchsage-Schluessel: 32 Hex-Zeichen aus ent_krypto (sicherer Zufall
-- mit Cryptographic Accelerator, sonst Zeit, Zaehler und math.random), dazu
-- die Zeitpunkte der Eingaben im Assistenten
local function neuerSchluessel()
  local ok, kr = pcall(require, "ent_krypto")
  if not (ok and type(kr) == "table" and kr.randomHex and kr.sha256) then return nil end
  return kr.sha256(kr.randomHex(32) .. ":" .. table.concat(tippzeiten, ":"), 0):sub(1, 32)
end

-- Fragt bis zu einer gueltigen Antwort: mind. kern.MIN_SCHLUESSEL Zeichen,
-- "neu" erzeugt einen Schluessel und zeigt ihn genau einmal, "-" = aus
local function frageSchluessel()
  print("Durchsagen ueber das Netz brauchen auf Sender und Pult")
  print("denselben Schluessel, mind. " .. kern.MIN_SCHLUESSEL .. " Zeichen.")
  print("neu = zufaellig erzeugen, - = aus, leer = "
    .. (cfg.schluessel and "unveraendert" or "aus"))
  while true do
    local sk = frage("Durchsage-Schluessel", cfg.schluessel, "*")
    if sk == nil or sk == "-" then return nil end
    if sk == "neu" then
      sk = neuerSchluessel()
      if sk then
        print("Neuer Schluessel (nur jetzt sichtbar, am Pult")
        print("bei radio einrichten genauso eingeben):")
        farbe(colors.lime)
        print(sk)
        farbe(colors.white)
        write("Notiert? Enter leert den Bildschirm.")
        read()
        term.clear()
        term.setCursorPos(1, 1)
        return sk
      end
      printError("Paket ent-krypto fehlt (update installiere ent-krypto).")
    elseif #sk >= kern.MIN_SCHLUESSEL then
      return sk
    else
      printError("Zu kurz: mind. " .. kern.MIN_SCHLUESSEL .. " Zeichen.")
    end
  end
end

local function einrichten()
  term.clear()
  term.setCursorPos(1, 1)
  farbe(colors.yellow)
  print("Radio einrichten")
  farbe(colors.white)
  print("Leere Eingabe = Vorgabe behalten.")
  local rolle
  repeat
    rolle = frage("Rolle (sender/empfaenger)", cfg.rolle or "empfaenger")
  until rolle == "sender" or rolle == "empfaenger"
  cfg.rolle = rolle
  cfg.kanal = math.floor(tonumber(frage("Kanal", cfg.kanal)) or cfg.kanal)
  if rolle == "sender" then
    cfg.name = frage("Sendername", cfg.name)
    print("Bruecke: z. B. ws://<adresse>:<port>/radio (leer = keine)")
    local b = frage("Bruecken-Adresse", cfg.bruecke)
    cfg.bruecke = (b and b ~= "") and b or nil
    if cfg.bruecke then cfg.token = frage("Bruecken-Schluessel", cfg.token, "*") end
    local z = frage("Rundsendeziele (Komma)", table.concat(cfg.ziele, ","))
    local ziele = {}
    for teil in tostring(z):gmatch("[^,%s]+") do ziele[#ziele + 1] = teil end
    if #ziele > 0 then cfg.ziele = ziele end
  else
    cfg.lautstaerke = math.max(0, math.min(3, tonumber(frage("Lautstaerke 0..3", cfg.lautstaerke)) or 1))
  end
  cfg.schluessel = frageSchluessel()
  kern.speichereKonfig(cfg)
  print("Gespeichert in " .. kern.KONFIG)
  local auto = frage("Beim Start automatisch starten? (j/n)", "n")
  if auto == "j" or auto == "ja" then
    if not fs.exists("/startup") then fs.makeDir("/startup") end
    local f = fs.open("/startup/50_radio.lua", "w")
    f.write('shell.run("radio")\n')
    f.close()
    print("Autostart: /startup/50_radio.lua")
  end
end

local function status()
  print("Radio " .. kern.VERSION .. "  (" .. kern.KONFIG .. ")")
  print("Rolle:      " .. tostring(cfg.rolle or "-"))
  print("Kanal:      " .. cfg.kanal)
  print("Name:       " .. cfg.name)
  print("Bruecke:    " .. (cfg.bruecke and "eingerichtet" or "-"))
  print("Schluessel: Bruecke " .. verdeckt(cfg.token) .. ", Durchsage " .. verdeckt(cfg.schluessel))
  print("Ziele:      " .. table.concat(cfg.ziele, ", "))
  print("Lautstaerke " .. cfg.lautstaerke)
  print("Sender hier aktiv: " .. ((_G.__radio_sender and _G.__radio_sender.aktiv) and "ja" or "nein")
    .. ", Empfaenger: " .. (_G.__radio_empfaenger and "ja" or "nein"))
end

-- ================= Start =================
if befehl == "sender" then
  local q = args[2]
  if q == "datei" then
    if not args[3] then print("Aufruf: radio sender datei <pfad.dfpwm>"); return end
    laufSender("datei", shell.resolve(args[3]))
  elseif q == nil or q == "bruecke" or q == "ton" or q == "keine" then
    if (q == nil or q == "bruecke") and not cfg.bruecke then
      if q == "bruecke" then printError("Keine Bruecke eingerichtet (radio einrichten)."); return end
      q = "keine"
    end
    laufSender(q or "bruecke")
  else
    hilfe()
  end
elseif befehl == "empfaenger" then
  if args[2] then cfg.kanal = math.floor(tonumber(args[2]) or cfg.kanal) end
  laufEmpfaenger()
elseif befehl == "durchsage" then
  durchsage()
elseif befehl == "einrichten" then
  einrichten()
elseif befehl == "status" then
  status()
elseif befehl == nil then
  if not cfg.rolle then einrichten(); cfg = kern.ladeKonfig() end
  if cfg.rolle == "sender" then
    laufSender(cfg.bruecke and "bruecke" or "keine")
  elseif cfg.rolle == "empfaenger" then
    laufEmpfaenger()
  end
else
  hilfe()
end
