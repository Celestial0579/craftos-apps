-- netzassistent.lua - richtet einen Computer fuers Netz ein (Schritt fuer Schritt)
--
--   netzassistent
--
-- Waehle eine Rolle, beantworte ein paar Fragen - der Assistent schreibt die
-- Netzwerk-Konfiguration (/etc/netz.cfg) und traegt Server in den Autostart
-- ein (/startup/50_netz.lua), damit sie nach jedem Neustart wieder laufen.
--
-- Rollen:
--   Benutzer-Computer  Browser, Mail ... (Adresse per DHCP oder fest)
--   DNS-Server         Namen aufloesen
--   DHCP-Server        Adressen vergeben
--   Webserver          Webseiten aus /www
--   Mailserver         E-Mail fuer eine Domain
--   Router             mehrere Netze verbinden (ein Modem pro Netz)
-- Ausserdem: Verbindung testen, Autostart anzeigen/entfernen.
--
-- Pro Computer laeuft immer nur ein Server. Braucht ipstack.lua und ui.lua.

local ip = require("ipstack")
local ui = require("ui")
local F = ui.F

local AUTOSTART = "/startup/50_netz.lua"

-- ================= Hilfen =================
local function titel(text)
  ui.leeren()
  ui.leiste("Netz-Assistent: " .. text)
end

local zeile = 3
local function hinweis(text)
  for _, z in ipairs(ui.umbrechen(text, ui.W - 2)) do
    ui.schreibe(2, zeile, z, F.grau, F.hinter)
    zeile = zeile + 1
  end
  zeile = zeile + 1
end

local function neueSeite(text)
  titel(text)
  zeile = 3
end

-- Fragt nach einer IP. pflicht = true: leer ist nicht erlaubt.
local function frageIp(frage, vorgabe, pflicht)
  while true do
    local a = ui.eingabe(frage, vorgabe)
    if not a and not pflicht then return nil end
    if a and ip.ipZahl(a) then return a end
    ui.meldung("Bitte eine IP wie 10.0.0.5 eingeben.")
  end
end

local function frageText(frage, vorgabe, muster, fehler)
  while true do
    local a = ui.eingabe(frage, vorgabe)
    if a and (not muster or a:match(muster)) then return a end
    ui.meldung(fehler or "Bitte etwas eingeben.")
  end
end

local function alteKonfig()
  if not fs.exists(ip.KONFIG) then return {} end
  local f = fs.open(ip.KONFIG, "r")
  local t = textutils.unserialize(f.readAll() or "")
  f.close()
  return type(t) == "table" and t or {}
end

local function autostartSchreiben(programm, argumente)
  if not fs.exists("/startup") then fs.makeDir("/startup") end
  local teile = { string.format("%q", programm) }
  for _, a in ipairs(argumente or {}) do teile[#teile + 1] = string.format("%q", tostring(a)) end
  local f = fs.open(AUTOSTART, "w")
  f.write("-- vom Netz-Assistenten angelegt (netzassistent)\n")
  f.write("shell.run(" .. table.concat(teile, ", ") .. ")\n")
  f.close()
end

local function autostartLesen()
  if not fs.exists(AUTOSTART) then return nil end
  local f = fs.open(AUTOSTART, "r")
  local t = f.readAll() or ""
  f.close()
  return t:match("shell%.run%((.-)%)")
end

local function programmDa(name)
  return shell.resolveProgram(name) ~= nil
end

-- Adresse dieses Computers: DHCP (nur fuer Rollen, die das vertragen) oder fest
local function adresse(rolle, dhcpErlaubt)
  local alt = alteKonfig()
  local altIf = (alt.schnittstellen or {})[1] or {}
  if dhcpErlaubt then
    hinweis("Mit DHCP bekommt der Computer seine Adresse automatisch (es muss ein DHCP-Server im Netz laufen). Er behaelt dann immer dieselbe.")
    if ui.jaNein("Adresse per DHCP holen?") then
      return { dhcp = true, schnittstellen = { { modem = "auto" } }, routen = {} }
    end
  else
    hinweis("Ein " .. rolle .. " braucht eine feste Adresse, damit die anderen ihn finden.")
  end
  local a = frageIp("IP-Adresse:", altIf.ip, true)
  local m = frageText("Maske:", altIf.maske or "255.255.255.0")
  local gw = frageIp("Gateway (leer = keins):", alt.gateway)
  local dns = frageIp("DNS-Server (leer = keiner):", alt.dns)
  return { schnittstellen = { { modem = "auto", ip = a, maske = m } }, gateway = gw, dns = dns, routen = {} }
end

local function fertig(cfg, programm, argumente, text)
  ip.speichereKonfig(cfg)
  if programm then
    autostartSchreiben(programm, argumente)
  elseif fs.exists(AUTOSTART) then
    fs.delete(AUTOSTART)                       -- Benutzer-Computer: kein Server
  end
  neueSeite("Fertig")
  hinweis("Konfiguration gespeichert in " .. ip.KONFIG .. ".")
  if programm then
    hinweis("Autostart: " .. programm .. " " .. table.concat(argumente or {}, " ")
      .. " (in " .. AUTOSTART .. ").")
    if not programmDa(programm) then
      hinweis("Achtung: das Programm '" .. programm .. "' ist noch nicht installiert (update).")
    end
  end
  if text then hinweis(text) end
  if programm and ui.jaNein("Jetzt neu starten, damit es losgeht?") then os.reboot() end
  ui.meldung("Zurueck zum Menue.")
end

-- ================= Rollen =================
local function benutzer()
  neueSeite("Benutzer-Computer")
  hinweis("Fuer Computer, auf denen Browser, Mail oder der Desktop laufen.")
  local cfg = adresse("Benutzer-Computer", true)
  fertig(cfg, nil, nil, "Starte z. B. 'browser' oder 'mail'. Pruefen: Menuepunkt 'Verbindung testen'.")
end

local function dnsServer()
  neueSeite("DNS-Server")
  local cfg = adresse("DNS-Server", false)
  hinweis("Optional: ein uebergeordneter DNS-Server, den dieser fragt, wenn er einen Namen nicht kennt (fuer ein Internet aus mehreren Netzen).")
  local weiter = frageIp("Weiter-DNS (leer = keiner):")
  cfg.dns = cfg.dns or cfg.schnittstellen[1].ip
  fertig(cfg, "dnsserver", weiter and { weiter } or {},
    "Trage diese Adresse (" .. cfg.schnittstellen[1].ip .. ") bei den anderen Computern als DNS ein.")
end

local function dhcpServer()
  neueSeite("DHCP-Server")
  local cfg = adresse("DHCP-Server", false)
  local eigen = cfg.schnittstellen[1].ip
  local basis = eigen:match("^(%d+%.%d+%.%d+)%.")
  hinweis("Welche Adressen soll er verteilen? Nimm einen Bereich, in dem keine festen Adressen liegen.")
  local von = frageIp("Erste Adresse:", basis .. ".100", true)
  local bis = frageIp("Letzte Adresse:", basis .. ".199", true)
  if ip.ipZahl(bis) < ip.ipZahl(von) then von, bis = bis, von end
  local gw = frageIp("Gateway fuer die Clients (leer = keins):", cfg.gateway)
  local dns = frageIp("DNS fuer die Clients (leer = keiner):", cfg.dns)
  local args = { von, bis }
  if gw or dns then args[3] = gw or "" end
  if dns then args[4] = dns end
  fertig(cfg, "dhcpserver", args)
end

local function webServer()
  neueSeite("Webserver")
  local cfg = adresse("Webserver", true)
  if not cfg.dns and not cfg.dhcp then
    hinweis("Ohne DNS-Server finden andere den Webserver nur ueber seine IP.")
  end
  local name = frageText("Name der Seite, z. B. shop.mc:", nil, "^[%w%-%.]+$", "Nur Buchstaben, Ziffern, - und .")
  fertig(cfg, "webserver", { name:lower() },
    "Die Seiten liegen in /www. Beim ersten Start legt der Server eine Beispielseite an.")
end

local function mailServer()
  neueSeite("Mailserver")
  local cfg = adresse("Mailserver", true)
  local domain = frageText("Domain, z. B. post.mc:", nil, "^[%w%-%.]+$", "Nur Buchstaben, Ziffern, - und .")
  hinweis("Offen: jeder darf sich im Mailprogramm selbst ein Konto anlegen. Zu: Konten nur am Server mit 'mailserver <domain> konto <name> <passwort>'.")
  local offen = ui.jaNein("Anmeldung offen lassen?")
  fertig(cfg, "mailserver", { domain:lower(), offen and "offen" or "zu" },
    "Adressen lauten dann name@" .. domain:lower() .. ".")
end

local function router()
  neueSeite("Router")
  hinweis("Jedes Modem ist ein eigenes Netz und bekommt dort eine Adresse (meist .1). Modems ohne Adresse werden nicht benutzt.")
  local cfg = { schnittstellen = {}, routen = {}, weiterleiten = true }
  for _, n in ipairs(peripheral.getNames()) do
    if peripheral.hasType(n, "modem") then
      local art = peripheral.call(n, "isWireless") and "Funk/Ender" or "Kabel"
      local a = frageIp("Modem " .. n .. " (" .. art .. ") IP:")
      if a then
        local m = frageText("  Maske fuer " .. n .. ":", "255.255.255.0")
        cfg.schnittstellen[#cfg.schnittstellen + 1] = { modem = n, ip = a, maske = m }
      end
    end
  end
  if #cfg.schnittstellen == 0 then
    ui.meldung("Kein Modem mit Adresse - abgebrochen.")
    return
  end

  neueSeite("Router: Wege")
  hinweis("Automatisches Routing (wie BGP): Die Router im Backbone finden sich selbst und melden sich gegenseitig ihre Netze. Eine neue Basis ist dann ohne Eingriff ueberall erreichbar. Jede Basis bekommt dafuer eine eigene AS-Nummer (z. B. 65001, 65002 ...).")
  if ui.jaNein("Automatisches Routing benutzen?") then
    local as = tonumber(frageText("AS-Nummer dieser Basis:", "65001", "^%d+$", "Bitte eine Zahl."))
    cfg.bgp = { as = as, auto = true }
  elseif #cfg.schnittstellen < 2 then
    ui.meldung("Ohne automatisches Routing braucht ein Router mindestens zwei Modems.")
    return
  end
  cfg.gateway = frageIp("Standard-Gateway (leer = keins):")
  cfg.dns = frageIp("DNS-Server (leer = keiner):")
  if not cfg.bgp then
    while ui.jaNein("Eine statische Route hinzufuegen?") do
      local netz = frageIp("  Zielnetz, z. B. 10.2.0.0:", nil, true)
      local maske = frageText("  Maske:", "255.255.255.0")
      local via = frageIp("  ueber Router-IP:", nil, true)
      cfg.routen[#cfg.routen + 1] = { netz = netz, maske = maske, via = via }
    end
  end

  -- Firewall mit Grundschutz
  neueSeite("Router: Firewall")
  hinweis("Grundschutz: Aus der Basis darf alles nach draussen, von draussen kommen nur Antworten herein - und die Server, die du freigibst. Ping und das automatische Routing bleiben erlaubt. Die Regeln stehen danach in /etc/firewall.cfg.")
  if ui.jaNein("Firewall mit Grundschutz einrichten?") then
    local namen = {}
    for _, s in ipairs(cfg.schnittstellen) do namen[#namen + 1] = s.modem .. "  " .. s.ip end
    local innen = ui.auswahl("Welches Modem ist das Basis-Netz (innen)?", namen, "Enter waehlen")
    if innen then
      local s = cfg.schnittstellen[innen]
      local m = ip.maskeZahl(s.maske)
      local g = 4294967296 - m
      local netz = ip.ipText(math.floor(ip.ipZahl(s.ip) / g) * g)
      local bits = 32 - math.floor(math.log(g) / math.log(2) + 0.5)
      local cidr = netz .. "/" .. bits
      local regeln = {
        "# vom Netz-Assistenten angelegt - Syntax siehe ipstack.lua (Firewall)",
        "standard ein sperren",
        "standard weiter sperren",
        "erlauben ein von " .. cidr .. "          # Verwaltung aus der Basis",
        "erlauben ein icmp                         # Ping",
        "erlauben ein udp port 179                 # Routing: Hello",
        "erlauben ein tcp port 179                 # Routing: Sitzungen",
        "erlauben weiter von " .. cidr .. "       # Basis darf nach draussen",
        "erlauben weiter icmp                      # Ping und Traceroute",
      }
      while ui.jaNein("Einen Server in der Basis von draussen erreichbar machen?") do
        local zielIp = frageIp("  IP des Servers:", nil, true)
        local port = tonumber(frageText("  Port (80 Web, 25 Mail, 110 Abruf):", "80", "^%d+$", "Bitte eine Zahl."))
        regeln[#regeln + 1] = "erlauben weiter tcp nach " .. zielIp .. " port " .. port
      end
      local f = fs.open(ip.FIREWALL, "w")
      f.write(table.concat(regeln, "\n") .. "\n")
      f.close()
    end
  end
  fertig(cfg, "router", {}, "Die Computer in jedem Netz tragen die Router-Adresse ihres Netzes als Gateway ein.")
end

-- ================= Test =================
local function testen()
  neueSeite("Verbindung testen")
  if not fs.exists(ip.KONFIG) then hinweis("Noch keine Konfiguration - es wird DHCP versucht.") end
  ui.farbe(F.text, F.hinter)
  term.setCursorPos(1, zeile)
  local ok, fehler = pcall(ip.starte, function()
    local function zeigen(text, gut)
      term.setTextColor(gut and (ui.farbig and colors.lime or colors.white) or F.fehler)
      print(text)
      term.setTextColor(F.text)
    end
    local eigen = ip.meineIp()
    zeigen("Eigene Adresse: " .. tostring(eigen or "keine"), eigen ~= nil)
    if not eigen then return end
    for _, ziel in ipairs({ { "Gateway", ip.cfg.gateway }, { "DNS-Server", ip.cfg.dns } }) do
      if ziel[2] then
        local typ, _, ms = ip.ping(ziel[2], 2)
        zeigen(ziel[1] .. " " .. ziel[2] .. ": " .. (typ == "echo_antwort" and (ms .. " ms") or "keine Antwort"),
          typ == "echo_antwort")
      else
        print(ziel[1] .. ": nicht eingestellt")
      end
    end
    if ip.cfg.dns then
      write("Namen pruefen (leer = ueberspringen): ")
      local n = read()
      if n ~= "" then
        local a, f = ip.aufloesen(n)
        zeigen(n .. " -> " .. tostring(a or f), a ~= nil)
      end
    end
  end)
  if not ok then printError(tostring(fehler)) end
  print("")
  print("Taste druecken ...")
  ui.warteTaste()
end

local function autostartMenue()
  neueSeite("Autostart")
  local a = autostartLesen()
  if not a then
    ui.meldung("Kein Server im Autostart.")
    return
  end
  hinweis("Beim Start laeuft: " .. a)
  if ui.jaNein("Autostart entfernen?") then
    fs.delete(AUTOSTART)
    ui.meldung("Entfernt.")
  end
end

-- ================= Hauptmenue =================
local MENUE = {
  { "Benutzer-Computer (Browser, Mail ...)", benutzer },
  { "DNS-Server", dnsServer },
  { "DHCP-Server", dhcpServer },
  { "Webserver", webServer },
  { "Mailserver", mailServer },
  { "Router", router },
  { "Verbindung testen", testen },
  { "Autostart anzeigen/entfernen", autostartMenue },
  { "Beenden", nil },
}

local function hauptmenue()
  while true do
    local namen = {}
    for _, m in ipairs(MENUE) do namen[#namen + 1] = m[1] end
    local a = autostartLesen()
    local n = ui.auswahl("Netz-Assistent" .. (a and (" - Autostart: " .. a) or ""), namen,
      "Rolle waehlen, Enter; Ruecktaste = Ende")
    if not n or not MENUE[n][2] then return end
    MENUE[n][2]()
  end
end

local ok, fehler = pcall(hauptmenue)
ui.farbe(colors.white, colors.black)
term.clear()
term.setCursorPos(1, 1)
if not ok then printError(fehler) end
