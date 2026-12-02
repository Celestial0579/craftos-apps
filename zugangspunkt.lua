-- zugangspunkt.lua - Funk-Zugangspunkt fuer Pocket-Computer
--
--   zugangspunkt [name]
--
-- Arbeitet wie ein WLAN-Access-Point: ein Computer mit einem Kabelmodem ins
-- Haus-Netz und einem Funk- oder Endermodem fuer die Pocket-Computer. Er
-- reicht die Netzwerk-Frames (Kanal 6500) unveraendert zwischen beiden
-- Seiten durch und braucht selbst keine IP-Adresse. Die Pocket-Computer
-- holen sich ihre Adresse beim DHCP-Server des Haus-Netzes (Programm
-- "mobil", Bibliothek mobilnetz.lua).
--
-- Alle 2 Sekunden sendet er eine Bake mit seinem Namen. Daran erkennt ein
-- Pocket-Computer, welche Zugangspunkte er hoert, und meldet sich bei einem
-- an. Weitergereicht werden nur Frames angemeldeter Pocket-Computer, deshalb
-- stoeren sich mehrere Zugangspunkte im selben Haus-Netz nicht.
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
-- Autostart: in startup.lua  shell.run("zugangspunkt")

local KANAL = 6500       -- wie ipstack.lua
local BAKE = 2           -- Sekunden zwischen zwei Baken
local HALTEZEIT = 30     -- Sekunden ohne Lebenszeichen: Pocket gilt als abgemeldet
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
local zugeordnet = {}    -- Computer-ID des Pocket -> Zeit des letzten Lebenszeichens
local stat = { hoch = 0, runter = 0 }

local function oeffnen()
  kabel, funk = findeModems()
  for _, s in ipairs({ kabel, funk }) do
    if s then pcall(peripheral.call, s, "open", KANAL) end
  end
end

local function senden(seite, msg)
  if seite then pcall(peripheral.call, seite, "transmit", KANAL, KANAL, msg) end
end

local function anzahl()
  local n = 0
  for _ in pairs(zugeordnet) do n = n + 1 end
  return n
end

-- Frame aus der Funkzelle: nur von hier angemeldeten Pocket-Computern
local function vonFunk(msg)
  if type(msg) ~= "table" then return end
  if msg.ccfunk then
    local mac = msg.mac
    if type(mac) ~= "number" then return end
    if msg.typ == "anmelden" or msg.typ == "da" then
      -- bei einem anderen Zugangspunkt angemeldet: hier austragen
      zugeordnet[mac] = (msg.ap == ID) and os.clock() or nil
    elseif msg.typ == "abmelden" and msg.ap == ID then
      zugeordnet[mac] = nil
    end
    return
  end
  if not msg.cceth or msg.ap ~= ID then return end
  if type(msg.von) == "number" then zugeordnet[msg.von] = os.clock() end
  msg.ap = nil           -- Kennzeichnung nur in der Funkzelle (keine Schleifen)
  stat.hoch = stat.hoch + 1
  senden(kabel, msg)
end

-- Frame aus dem Haus-Netz: Rundrufe und Frames an angemeldete Pocket-Computer
local function vonKabel(msg)
  if type(msg) ~= "table" or not msg.cceth or msg.ccfunk then return end
  if msg.an == "*" or zugeordnet[msg.an] then
    msg.ap = nil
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
  zeile(3, "Angemeldet: " .. anzahl() .. " Pocket-Computer")
  local y = 4
  for mac in pairs(zugeordnet) do
    if y > 10 then break end
    zeile(y, "  Computer " .. tostring(mac)); y = y + 1
  end
  zeile(y, "Frames hoch: " .. stat.hoch .. "  runter: " .. stat.runter)
  zeile(y + 1, "Strg+T beendet")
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
    senden(funk, { ccfunk = 1, typ = "bake", ap = ID, name = cfg.name })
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
