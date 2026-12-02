-- mailserver.lua - E-Mail-Server fuer eine Domain
--
--   mailserver <domain> [offen|zu]     z. B.  mailserver post.mc
--     offen = jeder darf sich selbst ein Konto anlegen (Standard)
--     zu    = Konten nur am Server: "mailserver <domain> konto <name> <passwort>"
--
-- Dienste:
--   SMTP  TCP 25   Mails annehmen (von Nutzern und anderen Mailservern)
--                  HELO, AUTH, MAIL FROM, RCPT TO, DATA, QUIT
--   POP3  TCP 110  Postfach abrufen: USER, PASS, STAT, LIST, TOP, RETR,
--                  DELE, QUIT, dazu REG (Konto anlegen)
-- Mails an fremde Domains stellt er selbst dem Mailserver der Domain zu
-- (per DNS gefunden). Absender fremder Domains werden geprueft: die Mail
-- muss von der IP kommen, auf die der Domainname im DNS zeigt.
--
-- Verschluesselung: Mit TLS-Zertifikat (/etc/tls_server.key, ausgestellt fuer
-- mail.<domain> und <domain>) zusaetzlich
--   SMTPS TCP 465  wie SMTP, aber ueber TLS
--   POP3S TCP 995  wie POP3, aber ueber TLS
-- Das Mailprogramm nimmt dann automatisch die verschluesselten Ports. Beim
-- Zustellen an fremde Server versucht er zuerst SMTPS (Zertifikat muss zum
-- MX-Namen passen) und nimmt Klartext nur, wenn der andere Server kein TLS
-- anbietet und noch nie TLS hatte.

local ip = require("ipstack")
local okTls, tls = pcall(require, "tls")
if not okTls then tls = nil end
local args = { ... }
local SMTPS, POP3S = 465, 995

local ORDNER = "/mail"
local MAX_GROESSE, MAX_MAILS = 20000, 300

local domain = args[1] and args[1]:lower()
if not domain then
  print("Aufruf: mailserver <domain> [offen|zu]")
  print("        mailserver <domain> konto <name> <passwort>")
  return
end

-- ================= Speicher =================
local function lade(datei)
  if not fs.exists(datei) then return nil end
  local f = fs.open(datei, "r"); local t = textutils.unserialize(f.readAll() or ""); f.close()
  return t
end

local function speichere(datei, t)
  local f = fs.open(datei, "w"); f.write(textutils.serialize(t)); f.close()
end

if not fs.exists(ORDNER) then fs.makeDir(ORDNER) end
local KONTEN = fs.combine(ORDNER, "konten")
local konten = lade(KONTEN) or {}

local function gueltigerName(n) return type(n) == "string" and n:match("^[%w%-_%.]+$") and #n <= 24 end

-- gleicher Hash wie im Mailprogramm (Passwort nie im Klartext)
local function mul32(a, b)
  local lo, hi = a % 65536, math.floor(a / 65536)
  return (lo * b + ((hi * b) % 65536) * 65536) % 4294967296
end
local function hash(passwort, salz)
  local teile = {}
  for runde = 1, 4 do
    local h = 2166136261 + runde * 7919
    local text = salz:lower() .. ":" .. passwort .. ":" .. runde
    for _ = 1, 50 do
      for i = 1, #text do h = mul32(bit32.bxor(h, text:byte(i)), 16777619) end
      text = tostring(h) .. text:sub(1, 24)
    end
    teile[runde] = string.format("%08x", h)
  end
  return table.concat(teile)
end

if args[2] == "konto" then
  local n, p = args[3], args[4]
  if not gueltigerName(n) or not p then print("Aufruf: mailserver <domain> konto <name> <passwort>"); return end
  konten[n:lower()] = { hash = hash(p, n:lower() .. "@" .. domain) }
  speichere(KONTEN, konten)
  print("Konto " .. n:lower() .. "@" .. domain .. " angelegt.")
  return
end
local offen = args[2] ~= "zu"

local function postfachDatei(n) return fs.combine(ORDNER, "box_" .. n) end
local function postfach(n) return lade(postfachDatei(n)) or { naechste = 1, mails = {} } end

local function ablegen(nutzer, text)
  local pf = postfach(nutzer)
  if #pf.mails >= MAX_MAILS then return false, "Postfach voll" end
  pf.mails[#pf.mails + 1] = { id = pf.naechste, text = text }
  pf.naechste = pf.naechste + 1
  speichere(postfachDatei(nutzer), pf)
  return true
end

local function adresse(a)
  local n, d = tostring(a or ""):match("<?%s*([%w%-_%.]+)@([%w%-_%.]+)%s*>?")
  if n then return n:lower(), d:lower() end
end

-- ================= Zustellung an fremde Server =================
local warteschlange = {}

local function smtpSchritt(s, befehl, erwartet)
  if befehl then s:senden(befehl .. "\n") end
  local z = s:zeile(15)
  if not z or z:sub(1, 1) ~= erwartet then return false, z or "keine Antwort" end
  return true
end

-- Ziele fuer eine Domain: { ziel = IP oder Name, name = Name fuers Zertifikat }
local function zieleFuerDomain(d)
  local mx = ip.aufloesen(d, "MX")
  local liste = {}
  if type(mx) == "table" and #mx > 0 then
    for _, e in ipairs(mx) do
      if e.ip or e.host then liste[#liste + 1] = { ziel = e.ip or e.host, name = e.host or e.ip } end
    end
  end
  if #liste == 0 then liste[1] = { ziel = d, name = d } end
  return liste
end

local function zustellen(von, an, text)
  local _, ziel = adresse(an)
  local s, fehler, info
  for _, h in ipairs(zieleFuerDomain(ziel)) do
    if tls then
      s, info = tls.verbindeAuto(ip, h.ziel, 25, SMTPS, 10, { host = h.name })
      if not s then fehler = info end
    else
      s, fehler = ip.tcpVerbinde(h.ziel, 25, 10)
      info = { tls = false }
    end
    if s then break end
  end
  if not s then return false, fehler end
  local ok, f = smtpSchritt(s, nil, "2")
  if ok then ok, f = smtpSchritt(s, "HELO " .. domain, "2") end
  if ok then ok, f = smtpSchritt(s, "MAIL FROM:<" .. von .. ">", "2") end
  if ok then ok, f = smtpSchritt(s, "RCPT TO:<" .. an .. ">", "2") end
  if ok then ok, f = smtpSchritt(s, "DATA", "3") end
  if ok then
    local zeilen = {}
    for z in (text .. "\n"):gmatch("([^\n]*)\n") do
      if z:sub(1, 1) == "." then z = "." .. z end
      zeilen[#zeilen + 1] = z
    end
    s:senden(table.concat(zeilen, "\n") .. "\n")
    ok, f = smtpSchritt(s, ".", "2")
  end
  s:senden("QUIT\n")
  s:leeren(5)
  s:schliessen()
  return ok, f, info and info.tls
end

local function zustellerLoop()
  while true do
    local auftrag = table.remove(warteschlange, 1)
    if auftrag then
      local ok, fehler, mitTls = zustellen(auftrag.von, auftrag.an, auftrag.text)
      if ok then
        print(os.date("%H:%M") .. "  zugestellt an " .. auftrag.an .. (mitTls and " (TLS)" or ""))
      else
        auftrag.versuche = (auftrag.versuche or 0) + 1
        if auftrag.versuche < 5 then
          auftrag.spaeter = os.clock() + 30
          warteschlange[#warteschlange + 1] = auftrag
        else
          -- Fehlerbericht an den Absender
          local n = adresse(auftrag.von)
          if n and konten[n] then
            ablegen(n, "Von: postmaster@" .. domain .. "\nAn: " .. auftrag.von
              .. "\nBetreff: Unzustellbar: " .. auftrag.an .. "\nDatum: " .. os.date("%d.%m.%Y %H:%M")
              .. "\n\nDie Mail an " .. auftrag.an .. " konnte nicht zugestellt werden:\n"
              .. tostring(fehler) .. "\n\n--- Original ---\n" .. auftrag.text)
          end
          print(os.date("%H:%M") .. "  UNZUSTELLBAR an " .. auftrag.an .. ": " .. tostring(fehler))
        end
      end
      if auftrag.spaeter and #warteschlange > 0 then sleep(5) end
    else
      sleep(2)
    end
  end
end

-- ================= SMTP =================
local function smtp(s)
  local vonIp = s:partner()
  local ich, von, an, angemeldet = nil, nil, {}, nil
  local function sag(t) s:senden(t .. "\n") end
  sag("220 " .. domain .. " bereit")
  while true do
    local z = s:zeile(120)
    if not z then break end
    local befehl, rest = z:match("^(%a+)%s*(.*)$")
    befehl = (befehl or ""):upper()
    if befehl == "HELO" or befehl == "EHLO" then
      ich = rest
      sag("250 Hallo " .. rest)
    elseif befehl == "AUTH" then
      local n, h = rest:match("^(%S+)%s+(%S+)$")
      if n and konten[n:lower()] and konten[n:lower()].hash == h then
        angemeldet = n:lower()
        sag("235 Angemeldet")
      else
        sag("535 Anmeldung fehlgeschlagen")
      end
    elseif befehl == "MAIL" then
      local n, d = adresse(rest)
      if not n then sag("501 Ungueltige Adresse")
      elseif d == domain and angemeldet ~= n then
        sag("530 Fuer Absender von " .. domain .. " erst AUTH")
      elseif d ~= domain then
        local passt = (ip.aufloesen(d) == vonIp)
        if not passt then
          local mx = ip.aufloesen(d, "MX")
          if type(mx) == "table" then
            for _, e in ipairs(mx) do
              local mip = e.ip or (e.host and ip.aufloesen(e.host))
              if mip == vonIp then passt = true; break end
            end
          end
        end
        if not passt then sag("550 Absender " .. d .. " passt nicht zu " .. vonIp)
        else von = n .. "@" .. d; an = {}; sag("250 OK") end
      else
        von = n .. "@" .. d; an = {}
        sag("250 OK")
      end
    elseif befehl == "RCPT" then
      local n, d = adresse(rest)
      if not von then sag("503 Erst MAIL FROM")
      elseif not n then sag("501 Ungueltige Adresse")
      elseif d == domain then
        if konten[n] then an[#an + 1] = n .. "@" .. d; sag("250 OK")
        else sag("550 Unbekannter Empfaenger " .. n .. "@" .. d) end
      elseif angemeldet then
        an[#an + 1] = n .. "@" .. d; sag("250 OK (wird weitergeleitet)")
      else
        sag("554 Weiterleiten nur fuer angemeldete Nutzer")
      end
    elseif befehl == "DATA" then
      if not von or #an == 0 then sag("503 Erst MAIL FROM und RCPT TO")
      else
        sag("354 Text senden, Ende mit einer Zeile '.'")
        local teile, groesse = {}, 0
        while true do
          local l = s:zeile(60)
          if not l or l == "." then break end
          if l:sub(1, 2) == ".." then l = l:sub(2) end
          groesse = groesse + #l
          if groesse <= MAX_GROESSE then teile[#teile + 1] = l end
        end
        local text = table.concat(teile, "\n")
        if not text:match("^Von:") then
          text = "Von: " .. von .. "\nAn: " .. table.concat(an, ", ") .. "\nDatum: "
            .. os.date("%d.%m.%Y %H:%M") .. "\n\n" .. text
        end
        for _, ziel in ipairs(an) do
          local n, d = adresse(ziel)
          if d == domain then
            ablegen(n, text)
            print(os.date("%H:%M") .. "  " .. von .. " -> " .. ziel)
          else
            warteschlange[#warteschlange + 1] = { von = von, an = ziel, text = text }
          end
        end
        sag("250 Angenommen")
        von, an = nil, {}
      end
    elseif befehl == "QUIT" then
      sag("221 Tschuess")
      break
    else
      sag("500 Unbekannter Befehl")
    end
  end
  s:leeren(5)
  s:schliessen()
end

-- ================= POP3 =================
local function kopf(text)
  local k = text:match("^(.-)\n\n") or text
  return k
end

local function pop3(s)
  local function sag(t) s:senden(t .. "\n") end
  -- in einem Stueck senden (ueber TLS wird jedes senden ein eigener Datensatz)
  local function mehrzeilig(text)
    local zeilen = {}
    for z in (text .. "\n"):gmatch("([^\n]*)\n") do
      if z:sub(1, 1) == "." then z = "." .. z end
      zeilen[#zeilen + 1] = z
    end
    zeilen[#zeilen + 1] = "."
    sag(table.concat(zeilen, "\n"))
  end
  local nutzer, angemeldet = nil, nil
  sag("+OK " .. domain .. " POP3 bereit")
  while true do
    local z = s:zeile(300)
    if not z then break end
    local befehl, rest = z:match("^(%a+)%s*(.*)$")
    befehl = (befehl or ""):upper()
    if befehl == "REG" then
      local n, h = rest:match("^(%S+)%s+(%S+)$")
      if not offen then sag("-ERR Selbst anmelden ist abgeschaltet")
      elseif not n or not gueltigerName(n) then sag("-ERR Ungueltiger Name")
      elseif konten[n:lower()] then sag("-ERR Name schon vergeben")
      else
        konten[n:lower()] = { hash = h }
        speichere(KONTEN, konten)
        sag("+OK Konto angelegt")
        print(os.date("%H:%M") .. "  neues Konto " .. n:lower() .. "@" .. domain)
      end
    elseif befehl == "USER" then
      nutzer = rest:lower(); sag("+OK")
    elseif befehl == "PASS" then
      if nutzer and konten[nutzer] and konten[nutzer].hash == rest then
        angemeldet = nutzer; sag("+OK angemeldet")
      else
        sag("-ERR Name oder Passwort falsch")
      end
    elseif befehl == "QUIT" then
      sag("+OK Tschuess"); break
    elseif not angemeldet then
      sag("-ERR Erst anmelden")
    else
      local pf = postfach(angemeldet)
      local function finde(id)
        for i, m in ipairs(pf.mails) do if m.id == tonumber(id) then return m, i end end
      end
      if befehl == "STAT" then
        local summe = 0
        for _, m in ipairs(pf.mails) do summe = summe + #m.text end
        sag("+OK " .. #pf.mails .. " " .. summe)
      elseif befehl == "LIST" then
        local zeilen = { "+OK " .. #pf.mails .. " Mails" }
        for _, m in ipairs(pf.mails) do zeilen[#zeilen + 1] = m.id .. " " .. #m.text end
        zeilen[#zeilen + 1] = "."
        sag(table.concat(zeilen, "\n"))
      elseif befehl == "TOP" or befehl == "RETR" then
        local m = finde(rest:match("^(%d+)"))
        if not m then sag("-ERR Keine solche Mail")
        else
          sag("+OK")
          mehrzeilig(befehl == "TOP" and kopf(m.text) or m.text)
        end
      elseif befehl == "DELE" then
        local m, i = finde(rest)
        if not m then sag("-ERR Keine solche Mail")
        else
          table.remove(pf.mails, i)
          speichere(postfachDatei(angemeldet), pf)
          sag("+OK geloescht")
        end
      else
        sag("-ERR Unbekannter Befehl")
      end
    end
  end
  s:leeren(5)
  s:schliessen()
end

-- ================= Start =================
ip.starte(function()
  print("Mailserver " .. domain .. " auf " .. tostring(ip.meineIp())
    .. (offen and " (Anmeldung offen)" or " (Anmeldung zu)") .. " - Strg+T beendet")
  local mailHost = "mail." .. domain
  -- Im DNS eintragen; startet der DNS-Server spaeter, im Hintergrund
  -- weiter versuchen, bis es klappt
  local function dnsEintragen(meldeFehler)
    local okHost, fHost = ip.dnsEintragen(mailHost)
    local okMx, fMx = ip.dnsEintragen(domain, "MX", { pref = 10, host = mailHost })
    ip.dnsEintragen(domain) -- optionaler A-Fallback, falls nicht von Webserver belegt
    if okHost and okMx then
      print("Im DNS eingetragen: " .. domain .. " MX 10 -> " .. mailHost)
      return true
    end
    if meldeFehler then printError("DNS: " .. tostring(fHost or fMx) .. " - neuer Versuch alle 5 s") end
  end
  if not dnsEintragen(true) then
    ip.prozess(function() repeat os.sleep(5) until dnsEintragen() end, "mail-dns")
  end
  ip.prozess(zustellerLoop, "zusteller")
  -- Verschluesselte Ports, wenn ein Zertifikat da ist (Handshake im Prozess
  -- der Verbindung, damit der Lauscher nicht wartet)
  if tls and fs.exists(tls.SERVER_KEY) then
    local laeufe = 0
    for _, d in ipairs({ { SMTPS, smtp, "smtps" }, { POP3S, pop3, "pop3s" } }) do
      local l, err = tls.lausche(ip, d[1])
      if l then
        laeufe = laeufe + 1
        if laeufe == 1 and l.warnung then printError(l.warnung) end
        ip.prozess(function()
          while true do
            local s = l:annehmenRoh()
            if s then ip.prozess(function()
              local t = tls.annehmen(s, l.schluessel)
              if t then d[2](t) end
            end, d[3]) end
          end
        end, d[3] .. "-lauscher")
      else
        printError("TLS: " .. tostring(err))
      end
    end
    if laeufe == 2 then print("TLS aktiv: SMTPS " .. SMTPS .. ", POP3S " .. POP3S .. ".") end
  else
    print("Ohne TLS - fuer SMTPS/POP3S: tls_ca ausstellen ... " .. mailHost .. " " .. domain
      .. ", als " .. "/etc/tls_server.key ablegen.")
  end
  local l25, l110 = ip.tcpLausche(25), ip.tcpLausche(110)
  ip.prozess(function()
    while true do
      local s = l110:annehmen()
      if s then ip.prozess(function() pop3(s) end, "pop3") end
    end
  end, "pop3-lauscher")
  while true do
    local s = l25:annehmen()
    if s then ip.prozess(function() smtp(s) end, "smtp") end
  end
end)
