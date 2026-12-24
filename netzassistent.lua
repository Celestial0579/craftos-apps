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
--   AD Domain Controller  Zentrales Verzeichnis, SSO, GPOs
--   SMB-Fileserver        Netzlaufwerke fuer /net
--   AI-Gateway            KI-Anfragen per AD-Token
--   Enterprise-Client     AD-Login, /net, AI-Chat auf einem Desktop-PC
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
        local port = tonumber(frageText("  Port (80 Web, 25 Mail, 110 Abruf, 389 AD, 445 SMB, 8080 AI):", "80", "^%d+$", "Bitte eine Zahl."))
        regeln[#regeln + 1] = "erlauben weiter tcp nach " .. zielIp .. " port " .. port
      end
      local f = fs.open(ip.FIREWALL, "w")
      f.write(table.concat(regeln, "\n") .. "\n")
      f.close()
    end
  end

  -- NAT (Standard aus)
  if #cfg.schnittstellen >= 2 then
    neueSeite("Router: NAT")
    hinweis("NAT: Die Computer der Basis erscheinen draussen unter der Adresse dieses Routers. So koennen mehrere Basen denselben Adressbereich nutzen (z. B. jede 10.0.0.0/24), und der Aufbau der Basis bleibt verborgen. Server in der Basis macht eine Portweiterleitung von draussen erreichbar; beim DNS draussen tragen sie sich mit der Router-Adresse ein.")
    if ui.jaNein("NAT einschalten?") then
      local namen = {}
      for _, s in ipairs(cfg.schnittstellen) do namen[#namen + 1] = s.modem .. "  " .. s.ip end
      local aussen = ui.auswahl("Welches Modem fuehrt nach draussen?", namen, "Enter waehlen")
      if aussen then
        cfg.nat = { aussen = cfg.schnittstellen[aussen].modem }
        local neu = {}
        while ui.jaNein("Eine Portweiterleitung hinzufuegen?") do
          local proto = ui.jaNein("  TCP (Nein = UDP)?") and "tcp" or "udp"
          local port = tonumber(frageText("  Port aussen (80 Web, 25 Mail, 443 CTTPS):", "80", "^%d+$", "Bitte eine Zahl."))
          local zielIp = frageIp("  IP des Servers in der Basis:", nil, true)
          local zport = tonumber(frageText("  Port am Server:", tostring(port), "^%d+$", "Bitte eine Zahl."))
          neu[#neu + 1] = "weiterleiten " .. proto .. " " .. port .. " nach " .. zielIp
            .. (zport ~= port and (" port " .. zport) or "")
        end
        -- vorhandene Weiterleitungen ersetzen, alle anderen Regeln behalten
        local zeilen = {}
        if fs.exists(ip.FIREWALL) then
          local f = fs.open(ip.FIREWALL, "r")
          for z in ((f.readAll() or "") .. "\n"):gmatch("([^\n]*)\n") do
            if not z:lower():match("^%s*weiterleiten%s") then zeilen[#zeilen + 1] = z end
          end
          f.close()
          while #zeilen > 0 and zeilen[#zeilen] == "" do zeilen[#zeilen] = nil end
        end
        if #neu > 0 then
          zeilen[#zeilen + 1] = "# Portweiterleitungen (NAT)"
          for _, z in ipairs(neu) do zeilen[#zeilen + 1] = z end
        end
        if #zeilen > 0 then
          local f = fs.open(ip.FIREWALL, "w")
          f.write(table.concat(zeilen, "\n") .. "\n")
          f.close()
        end
      end
    end
  end
  fertig(cfg, "router", {}, "Die Computer in jedem Netz tragen die Router-Adresse ihres Netzes als Gateway ein.")
end

-- ================= Hilfsfunktion: /etc/*.cfg schreiben =================
local function cfgSchreiben(pfad, tbl)
  if not fs.exists("/etc") then fs.makeDir("/etc") end
  local f = fs.open(pfad, "w")
  f.write(textutils.serialize(tbl))
  f.close()
end

-- Feste DNS-Eintraege in /etc/dns_fest anheften (optional, nur fuer DNS-Server-PC)
local function dnsAnheften(eintraege)
  if #eintraege == 0 then return end
  hinweis("Optional: Eintrag in /etc/dns_fest schreiben (nur noetig, falls auf diesem Computer auch 'dnsserver' laeuft).")
  if ui.jaNein("DNS-Eintrag in /etc/dns_fest schreiben?") then
    if not fs.exists("/etc") then fs.makeDir("/etc") end
    local alt = ""
    if fs.exists("/etc/dns_fest") then
      local f = fs.open("/etc/dns_fest", "r")
      alt = f.readAll() or ""
      f.close()
    end
    local neu = {}
    for _, zeile in ipairs(eintraege) do
      -- nur eintragen, wenn nicht bereits vorhanden
      if not alt:find(zeile, 1, true) then
        neu[#neu + 1] = zeile
      end
    end
    if #neu > 0 then
      local f = fs.open("/etc/dns_fest", "a")
      for _, z in ipairs(neu) do f.write(z .. "\n") end
      f.close()
    end
  end
end

-- ================= Enterprise-Rollen =================

local function adDomainController()
  neueSeite("AD Domain Controller")
  hinweis("Der Domain Controller verwaltet Benutzer, Gruppen, SSO-Tokens und GPOs. Er braucht eine feste IP und ist der zentrale Authentifizierungsdienst fuer alle Enterprise-Funktionen.")
  local cfg = adresse("Domain Controller", false)

  neueSeite("AD Domain Controller: Einstellungen")
  local domain = frageText("AD-Domain (z. B. ad.local):", "ad.local", "^[%w%-%.]+$", "Nur Buchstaben, Ziffern, - und .")
  local eigenIp = cfg.schnittstellen[1].ip
  local hostName = frageText("Hostname des DC (z. B. dc." .. domain .. "):", "dc." .. domain, "^[%w%-%.]+$", "Nur Buchstaben, Ziffern, - und .")

  hinweis("Service-Secret: ein Geheimnis, das Server (SMB, AI-Gateway) beim Einloggen am DC mitschicken muessen. Leer lassen = kein Extra-Schutz.")
  local serviceSecret = ui.eingabe("Service-Secret (leer = keins):")

  local dcCfg = {
    domain = domain,
    host = hostName,
    port = 389,
    tokenTtl = 3600,
    iter = 200,
    maxSmartcardFails = 5,
    maxPasswordFails = 5,
    pinIter = 400,
  }
  if serviceSecret and serviceSecret ~= "" then
    dcCfg.serviceSecret = serviceSecret
  end
  cfgSchreiben("/etc/ad_dc.cfg", dcCfg)

  dnsAnheften({
    hostName .. " A " .. eigenIp,
  })

  fertig(cfg, "ad_dc", {},
    "Beim ersten Start wird ein Admin-Passwort angezeigt. DNS-Eintraege (" .. hostName .. " + _ldap._tcp." .. domain .. ") werden automatisch registriert.")
end

local function smbFileserver()
  neueSeite("SMB-Fileserver")
  hinweis("Der SMB-Fileserver stellt Netzlaufwerke (/net) bereit. Er braucht eine feste IP und mindestens ein Disk Drive (angeschlossener Laufwerksblock). Die Clients sehen /net/public, /net/profiles und /net/apps.")
  local cfg = adresse("SMB-Fileserver", false)

  neueSeite("SMB-Fileserver: Einstellungen")
  local domain = frageText("AD-Domain:", "ad.local", "^[%w%-%.]+$", "Nur Buchstaben, Ziffern, - und .")
  local eigenIp = cfg.schnittstellen[1].ip
  local hostName = frageText("Hostname des SMB-Servers:", "smb." .. domain, "^[%w%-%.]+$", "Nur Buchstaben, Ziffern, - und .")
  local dcHost = frageText("DC-Hostname:", "dc." .. domain, "^[%w%-%.]+$", "Nur Buchstaben, Ziffern, - und .")

  hinweis("Service-Secret: muss mit dem Wert uebereinstimmen, der im Domain Controller konfiguriert ist.")
  local serviceSecret = ui.eingabe("Service-Secret (leer = keins):")

  local smbCfg = {
    domain = domain,
    host = hostName,
    port = 445,
    dcHost = dcHost,
    dcPort = 389,
    lockTtl = 60,
  }
  if serviceSecret and serviceSecret ~= "" then
    smbCfg.serviceSecret = serviceSecret
  end
  cfgSchreiben("/etc/smb_server.cfg", smbCfg)

  dnsAnheften({
    hostName .. " A " .. eigenIp,
  })

  fertig(cfg, "smb_server", {},
    "Freigaben (public, profiles, apps) werden beim ersten Start automatisch auf dem erkannten Disk Drive angelegt.")
end

local function aiGateway()
  neueSeite("AI-Gateway")
  hinweis("Das AI-Gateway kapselt den API-Key und leitet Anfragen an die OpenAI API (oder kompatible Endpunkte) weiter. Clients und Turtles authentifizieren sich mit ihrem AD-Token.")
  local cfg = adresse("AI-Gateway", false)

  neueSeite("AI-Gateway: Einstellungen")
  local domain = frageText("AD-Domain:", "ad.local", "^[%w%-%.]+$", "Nur Buchstaben, Ziffern, - und .")
  local eigenIp = cfg.schnittstellen[1].ip
  local hostName = frageText("Hostname des AI-Gateways:", "ai." .. domain, "^[%w%-%.]+$", "Nur Buchstaben, Ziffern, - und .")
  local dcHost = frageText("DC-Hostname:", "dc." .. domain, "^[%w%-%.]+$", "Nur Buchstaben, Ziffern, - und .")

  hinweis("Service-Secret: muss mit dem Wert uebereinstimmen, der im Domain Controller konfiguriert ist.")
  local serviceSecret = ui.eingabe("Service-Secret (leer = keins):")

  neueSeite("AI-Gateway: API-Zugang")
  hinweis("Der API-Key bleibt nur auf diesem Server und wird nie an Clients geschickt.")
  local baseUrl = frageText("API-URL:", "https://api.openai.com/v1/responses", nil, "Bitte eine URL eingeben.")
  local apiKey = frageText("API-Key:", nil, nil, "Bitte den API-Key eingeben.")
  local model = frageText("Standard-Modell:", "gpt-5-mini", nil, "Bitte einen Modellnamen eingeben.")

  hinweis("Rate-Limit: maximale Anfragen pro Benutzer pro Minute.")
  local rateLimit = tonumber(frageText("Rate-Limit (Anfragen/Minute):", "20", "^%d+$", "Bitte eine Zahl."))

  local aiCfg = {
    domain = domain,
    host = hostName,
    port = 8080,
    dcHost = dcHost,
    dcPort = 389,
    baseUrl = baseUrl,
    apiKey = apiKey,
    model = model,
    rateLimitPerMin = rateLimit,
    maxOutputTokens = 1024,
  }
  if serviceSecret and serviceSecret ~= "" then
    aiCfg.serviceSecret = serviceSecret
  end
  cfgSchreiben("/etc/ai_gateway.cfg", aiCfg)

  dnsAnheften({
    hostName .. " A " .. eigenIp,
  })

  fertig(cfg, "ai_gateway", {},
    "Das Gateway lauscht auf Port 8080. Clients nutzen ai_chat oder ai_client.")
end

local function enterpriseClient()
  neueSeite("Enterprise-Client")
  hinweis("Richtet einen Desktop-Computer mit AD-Login, Netzlaufwerken (/net) und optionalem AI-Chat ein. Der Computer braucht dafuer einen Domain Controller im Netz.")
  local cfg = adresse("Enterprise-Client", true)

  neueSeite("Enterprise-Client: AD-Anbindung")
  hinweis("Gib Hostnamen (mit DNS) oder direkt IP-Adressen (ohne DNS) der Enterprise-Server an.")
  local domain = frageText("AD-Domain:", "ad.local", "^[%w%-%.]+$", "Nur Buchstaben, Ziffern, - und .")
  local dcHost = frageText("DC-Hostname oder IP:", "dc." .. domain, "^[%w%-%.]+$", "Nur Buchstaben, Ziffern, - und .")

  -- /etc/ad.cfg - Pflicht fuer Enterprise
  cfgSchreiben("/etc/ad.cfg", {
    domain = domain,
    dcHost = dcHost,
    dcPort = 389,
  })

  -- SMB-Client optional
  neueSeite("Enterprise-Client: Netzlaufwerke")
  hinweis("Mit den Netzlaufwerken erscheint /net im Dateimanager und in allen Apps.")
  local smbAktiv = ui.jaNein("Netzlaufwerke (/net) einrichten?")
  if smbAktiv then
    local smbHost = frageText("SMB-Hostname oder IP:", "smb." .. domain, "^[%w%-%.]+$", "Nur Buchstaben, Ziffern, - und .")
    cfgSchreiben("/etc/smb.cfg", {
      domain = domain,
      host = smbHost,
      port = 445,
    })
  end

  -- AI-Client optional
  neueSeite("Enterprise-Client: AI-Chat")
  hinweis("Mit dem AI-Gateway koennen Desktop-Apps und Turtles KI-Anfragen stellen.")
  local aiAktiv = ui.jaNein("AI-Client einrichten?")
  if aiAktiv then
    local aiHost = frageText("AI-Gateway-Hostname oder IP:", "ai." .. domain, "^[%w%-%.]+$", "Nur Buchstaben, Ziffern, - und .")
    cfgSchreiben("/etc/ai.cfg", {
      domain = domain,
      host = aiHost,
      port = 8080,
    })
  end

  local teile = { "AD-Login" }
  if smbAktiv then teile[#teile + 1] = "Netzlaufwerke (/net)" end
  if aiAktiv then teile[#teile + 1] = "AI-Chat" end
  fertig(cfg, nil, nil,
    "Eingerichtet: " .. table.concat(teile, ", ") .. ". Starte den Desktop mit 'desktop'.")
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
  { "Enterprise-Client (AD-Login, /net, AI)", enterpriseClient },
  { "DNS-Server", dnsServer },
  { "DHCP-Server", dhcpServer },
  { "Webserver", webServer },
  { "Mailserver", mailServer },
  { "Router", router },
  { "AD Domain Controller", adDomainController },
  { "SMB-Fileserver (/net)", smbFileserver },
  { "AI-Gateway", aiGateway },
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
