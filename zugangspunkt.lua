-- zugangspunkt.lua - Funk-Zugangspunkt fuer Pocket-Computer
--
--   zugangspunkt [name]
--
-- Arbeitet wie ein WLAN-Access-Point: ein Computer mit einem Kabelmodem ins
-- Haus-Netz und einem Funk- oder Endermodem fuer die Pocket-Computer. Er
-- reicht die Netzwerk-Frames (Kanal 6500) zwischen beiden Seiten durch und
-- braucht selbst keine IP-Adresse. Die Pocket-Computer holen sich ihre
-- Adresse beim DHCP-Server des Haus-Netzes (Programm "mobil", Bibliothek
-- mobilnetz.lua).
--
-- Alle 2 Sekunden sendet er eine Bake mit seinem Namen. Daran erkennt ein
-- Pocket-Computer, welche Zugangspunkte er hoert, und meldet sich bei einem
-- an (danach alle 10 Sekunden erneut als Lebenszeichen). Weitergereicht
-- werden nur Frames angemeldeter Pocket-Computer, deshalb stoeren sich
-- mehrere Zugangspunkte im selben Haus-Netz nicht.
--
-- Schutz (Port-Sicherheit):
--   - Ein Pocket-Computer wird nur durch seine Anmeldung bekannt, Frames
--     nicht angemeldeter Computer verwirft der Zugangspunkt.
--   - Computer-IDs, die er am Kabel hat senden sehen, nimmt er nie per Funk
--     an (sonst koennte sich jemand als Server ausgeben und dessen Frames
--     mitlesen). Taucht eine angemeldete ID spaeter am Kabel auf, fliegt sie
--     raus. Luecke: eine ID, die seit seinem Start noch nie am Kabel
--     gesendet hat, kennt er nicht. Alle Zugangspunkte an einem Kabel
--     gemeinsam aktualisieren (aeltere markieren Funk-Frames nicht mit
--     "ueber" und sehen fuer diesen hier wie Geraete am Kabel aus).
--   - Optional ein Schluessel: dann meldet sich nur neu an, wer ihn kennt.
--     Frames schon angemeldeter Pocket-Computer prueft er nicht, und gegen
--     Stoerungen (gefaelschte Absagen, falsche Zugangspunkte) hilft er
--     nicht. Der Schluessel geht nie ueber Funk (Beweis per HMAC mit einer
--     Zufallszahl aus der Bake), eine mitgehoerte Anmeldung laesst sich aber
--     offline durchprobieren: mindestens 16 zufaellige Zeichen, kein Wort.
--     Mithoeren kann man trotzdem - dafuer TLS.
--   - TLS ist fuer Pocket-Computer Pflicht: weitergereicht werden nur ARP,
--     ping, DNS, DHCP und TLS-Verbindungen (tlsfilter.lua, derselbe Filter
--     wie auf dem Pocket-Computer). Klartext - vom Pocket ins Haus-Netz oder
--     von einem Server an einen Pocket - verwirft er, in beiden Richtungen.
--
-- Reichweite (CC: Tweaked): Funkmodem 64 Bloecke, in grosser Hoehe mehr.
-- Endermodem: ueberall, auch in anderen Dimensionen. Weil Sender und
-- Empfaenger die groessere der beiden Reichweiten nutzen, erreicht ein
-- Zugangspunkt mit Endermodem auch Pocket-Computer mit einfachem Funkmodem
-- ueberall - ein teures Endermodem genuegt dann fuer alle.
--
-- Einstellungen in /etc/zugangspunkt.cfg (beim ersten Start angelegt):
--   name  = "Basis 1 Halle"   Anzeigename auf dem Pocket-Computer
--   kabel = "bottom"          Seite des Kabelmodems  (fehlt: automatisch)
--   funk  = "top"             Seite des Funk-/Endermodems (fehlt: automatisch)
--   schluessel = "..."        optional, Text in Anfuehrungszeichen; derselbe
--                             in /etc/mobil.cfg auf den Pocket-Computern
--                             (fehlt: offen; kein Text, etwa eine Zahl:
--                             startet nicht)
-- Autostart: in startup.lua  shell.run("zugangspunkt")

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local KANAL = 6500       -- wie ipstack.lua
local BAKE = 2           -- Sekunden zwischen zwei Baken
local HALTEZEIT = 30     -- Sekunden ohne Anmeldung: Pocket gilt als abgemeldet
local ZUFALL_NEU = 30    -- Sekunden bis zur naechsten Zufallszahl (mit Schluessel)
local CFG = "/etc/zugangspunkt.cfg"
local ID = os.getComputerID()

local args = { ... }

local function ladeCfg()
  if not fs.exists(CFG) then return {} end
  local f = fs.open(CFG, "r")
  local t = textutils.unserialize(f.readAll() or "")
  f.close()
  return type(t) == "table" and t or {}
end

local function speichereCfg(t)
  if not fs.exists("/etc") then fs.makeDir("/etc") end
  local f = fs.open(CFG, "w")
  f.write(textutils.serialize(t))
  f.close()
end

local cfg = ladeCfg()
if args[1] then cfg.name = table.concat(args, " ") end
cfg.name = cfg.name or ("Zugangspunkt " .. ID)
if not fs.exists(CFG) or args[1] then speichereCfg(cfg) end

-- Schluessel: fehlt er, ist der Zugangspunkt offen. Steht etwas anderes als
-- ein Text da (etwa schluessel = 1234 ohne Anfuehrungszeichen), startet er
-- nicht - sonst liefe er unbemerkt offen.
if cfg.schluessel ~= nil and (type(cfg.schluessel) ~= "string" or cfg.schluessel == "") then
  printError("schluessel in " .. CFG .. " muss ein Text in Anfuehrungszeichen sein (nicht leer),")
  printError('z. B. schluessel = "..." - der Zugangspunkt startet so nicht.')
  return
end
local schluessel = cfg.schluessel

-- Ohne Krypto-Bibliothek lehnt der Zugangspunkt mit Schluessel alle ab
local krypto
if schluessel then
  local ok, k = pcall(require, "ent_krypto")
  if ok then krypto = k
  else printError("Schluessel gesetzt, aber ent_krypto fehlt (Paket ent-krypto) - niemand kommt rein.") end
end

-- TLS-Pflicht (tlsfilter.lua). Ohne Filter startet der Zugangspunkt nicht,
-- sonst ginge Klartext in die Luft.
local okFilter, tlsfilter = pcall(require, "tlsfilter")
if not okFilter then
  printError("tlsfilter.lua fehlt - /Apps/update ausfuehren (Paket zugangspunkt).")
  return
end
local filter = tlsfilter.neu()

-- Computer-ID aus einer Funknachricht: nur endliche Zahlen (NaN als
-- Tabellenschluessel wuerde den Zugangspunkt abstuerzen lassen)
local function istId(x)
  return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end

-- Kabel = Modem ohne Funk, Funk = Funk- oder Endermodem (isWireless)
local function findeModems()
  local kabel, funk = cfg.kabel, cfg.funk
  if kabel and not peripheral.hasType(kabel, "modem") then kabel = nil end
  if funk and not peripheral.hasType(funk, "modem") then funk = nil end
  for _, n in ipairs(peripheral.getNames()) do
    if peripheral.hasType(n, "modem") and n ~= kabel and n ~= funk then
      local ok, drahtlos = pcall(peripheral.call, n, "isWireless")
      if ok and drahtlos and not funk and not cfg.funk then funk = n
      elseif ok and not drahtlos and not kabel and not cfg.kabel then kabel = n end
    end
  end
  return kabel, funk
end

local kabel, funk
local zugeordnet = {}    -- Computer-ID des Pocket -> Zeit der letzten Anmeldung
local amKabel = {}       -- Computer-IDs, die am Kabel gesendet haben
local stat = { hoch = 0, runter = 0, abgelehnt = 0, verworfen = 0, klartext = 0 }
local zufall, zufallVorher, zufallBis = nil, nil, 0

local function oeffnen()
  kabel, funk = findeModems()
  for _, s in ipairs({ kabel, funk }) do
    if s then pcall(peripheral.call, s, "open", KANAL) end
  end
end

local function senden(seite, msg)
  if seite then pcall(peripheral.call, seite, "transmit", KANAL, KANAL, msg) end
end

local function antworten(typ, mac, grund)
  senden(funk, { ccfunk = 1, typ = typ, ap = ID, mac = mac, grund = grund })
end

local function anzahl()
  local n = 0
  for _ in pairs(zugeordnet) do n = n + 1 end
  return n
end

-- Zufallszahl fuer die Bake; die vorige bleibt noch eine Runde gueltig
local function neueZufallszahl()
  if not krypto then return end
  zufallVorher = zufall
  zufall = krypto.randomHex(8)
  zufallBis = os.clock() + ZUFALL_NEU
end

-- Beweis des Pocket-Computers: HMAC(schluessel, "typ:zufall:mac:ap")
local function beweisOk(msg)
  if not krypto or type(msg.beweis) ~= "string" or type(msg.n) ~= "string" then return false end
  if msg.n ~= zufall and msg.n ~= zufallVorher then return false end
  local soll = krypto.hmacSha256(schluessel, msg.typ .. ":" .. msg.n .. ":" .. msg.mac .. ":" .. ID)
  return krypto.constEq(soll, msg.beweis)
end

-- Verwaltung aus der Funkzelle: anmelden (auch als Lebenszeichen), abmelden
local function verwaltung(msg)
  local mac = msg.mac
  if not istId(mac) then return end
  if msg.typ == "anmelden" and msg.ap == ID then
    local grund
    if schluessel and not beweisOk(msg) then grund = "schluessel"
    elseif amKabel[mac] then grund = "kabel" end
    if grund then
      zugeordnet[mac] = nil
      stat.abgelehnt = stat.abgelehnt + 1
      antworten("abgelehnt", mac, grund)
    else
      zugeordnet[mac] = os.clock()
      antworten("angenommen", mac)
    end
  elseif msg.typ == "anmelden" and not schluessel then
    zugeordnet[mac] = nil              -- jetzt bei einem anderen Zugangspunkt
  elseif msg.typ == "abmelden" and msg.ap == ID and (not schluessel or beweisOk(msg)) then
    zugeordnet[mac] = nil
  end
end

-- Klartext verwerfen (TLS-Pflicht)
local function nurTls(msg)
  if filter.pruefe(msg) then return true end
  stat.klartext = stat.klartext + 1
  return false
end

-- Frame aus der Funkzelle: nur von hier angemeldeten Pocket-Computern
local function vonFunk(msg)
  if type(msg) ~= "table" then return end
  if msg.ccfunk then return verwaltung(msg) end
  if not msg.cceth or msg.ap ~= ID then return end
  if not istId(msg.von) or not zugeordnet[msg.von] then
    stat.verworfen = stat.verworfen + 1
    return
  end
  if not nurTls(msg) then return end
  msg.ap = nil           -- Kennzeichnung nur in der Funkzelle (keine Schleifen)
  msg.ueber = ID         -- fuer andere Zugangspunkte am selben Kabel: Funk, nicht Kabel
  stat.hoch = stat.hoch + 1
  senden(kabel, msg)
end

-- Frame aus dem Haus-Netz: Absender merken, dann Rundrufe und Frames an
-- angemeldete Pocket-Computer in die Funkzelle (nur ohne Klartext)
local function vonKabel(msg)
  if type(msg) ~= "table" or not msg.cceth or msg.ccfunk then return end
  local von = msg.von
  if istId(von) then
    if msg.ueber == nil then
      amKabel[von] = true
      if zugeordnet[von] then          -- gibt sich als Geraet am Kabel aus
        zugeordnet[von] = nil
        stat.abgelehnt = stat.abgelehnt + 1
        antworten("abgelehnt", von, "kabel")
      end
    elseif msg.ueber ~= ID then
      zugeordnet[von] = nil            -- jetzt ueber einen anderen Zugangspunkt
    end
  end
  local an = msg.an
  if ((an == "*" and next(zugeordnet) ~= nil) or (an ~= "*" and an ~= nil and zugeordnet[an]))
    and nurTls(msg) then
    msg.ap, msg.ueber = nil, nil
    stat.runter = stat.runter + 1
    senden(funk, msg)
  end
end

local function aufraeumen()
  local jetzt = os.clock()
  for mac, t in pairs(zugeordnet) do
    if jetzt - t > HALTEZEIT then zugeordnet[mac] = nil end
  end
end

local function anzeigen()
  local w = term.getSize()
  local function zeile(y, t)
    term.setCursorPos(1, y)
    term.clearLine()
    term.write(t:sub(1, w))
  end
  term.clear()
  zeile(1, "Zugangspunkt: " .. cfg.name)
  zeile(2, "Kabel: " .. tostring(kabel or "FEHLT") .. "   Funk: " .. tostring(funk or "FEHLT"))
  zeile(3, "Schluessel: " .. (schluessel and "an" or "aus (offen)"))
  zeile(4, "Angemeldet: " .. anzahl() .. " Pocket-Computer")
  local y = 5
  for mac in pairs(zugeordnet) do
    if y > 11 then break end
    zeile(y, "  Computer " .. tostring(mac)); y = y + 1
  end
  zeile(y, "Frames hoch: " .. stat.hoch .. "  runter: " .. stat.runter)
  zeile(y + 1, "Abgelehnt: " .. stat.abgelehnt .. "  verworfen: " .. stat.verworfen)
  zeile(y + 2, "Nur TLS - Klartext verworfen: " .. stat.klartext)
  zeile(y + 3, "Strg+T beendet")
end

oeffnen()
if not kabel or not funk then
  printError("Zwei Modems noetig: Kabelmodem ins Haus-Netz und Funk-/Endermodem.")
  print("Seiten koennen in " .. CFG .. " stehen (kabel = ..., funk = ...).")
end

local takt = os.startTimer(0)
while true do
  local e, a, b, _, d = os.pullEventRaw()
  if e == "modem_message" and b == KANAL then
    if a == funk then vonFunk(d) elseif a == kabel then vonKabel(d) end
  elseif e == "timer" and a == takt then
    if schluessel and os.clock() >= zufallBis then neueZufallszahl() end
    senden(funk, { ccfunk = 1, typ = "bake", ap = ID, name = cfg.name,
                   schutz = schluessel and true or nil, n = schluessel and zufall or nil })
    aufraeumen()
    anzeigen()
    takt = os.startTimer(BAKE)
  elseif e == "peripheral" or e == "peripheral_detach" then
    oeffnen()
  elseif e == "terminate" then
    term.clear()
    term.setCursorPos(1, 1)
    print("Zugangspunkt beendet.")
    break
  end
end
