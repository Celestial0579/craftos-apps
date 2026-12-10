-- Test-Client ohne feste Adresse: DHCP, DNS (MX) und Mail zwischen zwei Domains.
-- Der Stack laeuft als gemeinsamer Dienst (wie im Desktop), damit mail.lua
-- im selben Rechner mitlaufen kann.
local T = require("t")
periphemu.create("top", "modem")
T.datei("/etc/netz.cfg", { dhcp = true, schnittstellen = { { modem = "auto" } } })

local ip = require("ipstack")

-- Testkonten (Mailserver im Modus "offen": Konto per POP3 REG, Hash ist frei waehlbar)
local HASH_ANNA = "testhash-anna"
local HASH_BERND = "testhash-bernd"

-- Unter Last kann der erste Versuch scheitern (Name noch nicht im DNS,
-- Server antwortet spaet): bis zu 30 s lang neu versuchen
local function verbinde(host, port)
  local ende, err = os.clock() + 30, nil
  repeat
    local s
    s, err = ip.tcpVerbinde(host, port, 8)
    if s then
      if s:zeile(10) then return s end
      s:schliessen(); err = "kein Gruss"
    end
    sleep(1)
  until os.clock() >= ende
  return nil, err
end

local function befehl(s, text)
  s:senden(text .. "\n")
  return s:zeile(15) or ""
end

local function mehrzeilig(s)
  local zeilen = {}
  while true do
    local z = s:zeile(10)
    if not z or z == "." then break end
    if z:sub(1, 2) == ".." then z = z:sub(2) end
    zeilen[#zeilen + 1] = z
  end
  return zeilen
end

local function registriere(host, name, hash)
  local s, err = verbinde(host, 110)
  if not s then return tostring(err) end
  local a = befehl(s, "REG " .. name .. " " .. hash)
  befehl(s, "QUIT"); s:schliessen()
  return a
end

-- Alle Mails eines Postfachs (POP3) als Liste von Texten
local function postfach(host, name, hash)
  local s = verbinde(host, 110)
  if not s then return nil end
  local mails = {}
  befehl(s, "USER " .. name)
  if befehl(s, "PASS " .. hash):sub(1, 3) == "+OK" and befehl(s, "LIST"):sub(1, 3) == "+OK" then
    local ids = {}
    for _, z in ipairs(mehrzeilig(s)) do ids[#ids + 1] = z:match("^(%d+)") end
    for _, id in ipairs(ids) do
      if befehl(s, "RETR " .. id):sub(1, 3) == "+OK" then
        mails[#mails + 1] = table.concat(mehrzeilig(s), "\n")
      end
    end
  end
  befehl(s, "QUIT"); s:schliessen()
  return mails
end

ip.dienst()
parallel.waitForAny(ip.netzSchleife, function()
  -- wie der Desktop: Adresse per DHCP holen, dann die Programme starten
  local dhcpOk = ip.dhcpWennNoetig()
  ip.starte(function()
    T.lauf(function()
      -- ===== DHCP =====
      local adr = ip.meineIp()
      local n = adr and ip.ipZahl(adr)
      T.check("DHCP: Adresse aus dem Bereich bezogen", dhcpOk and n ~= nil
        and n >= ip.ipZahl("10.0.0.150") and n <= ip.ipZahl("10.0.0.159"), adr)
      T.check("DHCP: Maske, Gateway und DNS-Server uebernommen",
        ip.ifs[1].maske == ip.maskeZahl("255.255.255.0") and ip.cfg.gateway == "10.0.0.1"
          and ip.cfg.dns == "10.0.0.53",
        tostring(ip.cfg.gateway) .. " / " .. tostring(ip.cfg.dns))
      local erneut = ip.dhcpHolen()
      T.check("DHCP: gleiche Adresse bei erneuter Anfrage", erneut and ip.meineIp() == adr, ip.meineIp())

      -- ===== DNS (Server kam per DHCP) =====
      T.check("DNS: Mailserver haben sich eingetragen", T.warteBis(function()
        return type(ip.aufloesen("alpha.test", "MX")) == "table" and type(ip.aufloesen("beta.test", "MX")) == "table"
          and ip.aufloesen("mail.alpha.test") ~= nil and ip.aufloesen("mail.beta.test") ~= nil
      end, 40))
      local mx = ip.aufloesen("beta.test", "MX")
      T.check("DNS: MX von beta.test zeigt auf mail.beta.test",
        type(mx) == "table" and mx[1] and mx[1].host == "mail.beta.test" and mx[1].ip == "10.0.0.26",
        type(mx) == "table" and mx[1] and (tostring(mx[1].host) .. " " .. tostring(mx[1].ip)) or tostring(mx))
      T.check("DNS: A-Record der Domain zeigt woanders hin (Post nur ueber MX)",
        ip.aufloesen("beta.test") == "10.0.0.80", ip.aufloesen("beta.test"))

      -- ===== Mail: anna@alpha.test -> bernd@beta.test =====
      T.check("Mail: Konto bei alpha.test angelegt", registriere("mail.alpha.test", "anna", HASH_ANNA):sub(1, 3) == "+OK")
      T.check("Mail: Konto bei beta.test angelegt", registriere("mail.beta.test", "bernd", HASH_BERND):sub(1, 3) == "+OK")

      local marke = "MX-Test " .. math.random(100000, 999999)
      local a = {}
      local s = verbinde("mail.alpha.test", 25)
      if s then
        befehl(s, "HELO test")
        a.auth = befehl(s, "AUTH anna " .. HASH_ANNA)
        a.von = befehl(s, "MAIL FROM:<anna@alpha.test>")
        a.an = befehl(s, "RCPT TO:<bernd@beta.test>")
        a.data = befehl(s, "DATA")
        s:senden("Betreff: Gruss\n\n" .. marke .. "\n")
        a.ende = befehl(s, ".")
        befehl(s, "QUIT"); s:schliessen()
      end
      T.check("Mail: alpha nimmt Mail fuer die fremde Domain an (mit AUTH)",
        (a.an or ""):sub(1, 3) == "250" and (a.ende or ""):sub(1, 3) == "250",
        tostring(a.auth) .. " / " .. tostring(a.an) .. " / " .. tostring(a.ende))

      -- alpha stellt per MX bei beta zu (A-Record von beta.test fuehrt ins Leere)
      local angekommen
      T.warteBis(function()
        for _, m in ipairs(postfach("mail.beta.test", "bernd", HASH_BERND) or {}) do
          if m:find(marke, 1, true) then angekommen = m; return true end
        end
      end, 45)
      T.check("Mail: Zustellung an die fremde Domain ueber MX", angekommen ~= nil)
      T.check("Mail: Kopf mit Absender von alpha", angekommen ~= nil
        and angekommen:find("Von: anna@alpha.test", 1, true) ~= nil)

      -- Schutz am Empfaenger: Absender fremder Domains muessen zur IP passen
      local s2 = verbinde("mail.beta.test", 25)
      local f1, f2 = "", ""
      if s2 then
        befehl(s2, "HELO test")
        f1 = befehl(s2, "MAIL FROM:<anna@alpha.test>")
        f2 = befehl(s2, "MAIL FROM:<bernd@beta.test>")
        befehl(s2, "QUIT"); s2:schliessen()
      end
      T.check("Mail: gefaelschter Absender einer fremden Domain abgelehnt", f1:sub(1, 3) == "550", f1)
      T.check("Mail: Absender der eigenen Domain nur mit AUTH", f2:sub(1, 3) == "530", f2)

      -- ===== mail.lua: Posteingang oeffnen, Titelzeile zurueckgeben =====
      local function mailTitel(konto)
        T.datei("/.mail_konto", konto)
        local fenster = window.create(term.current(), 1, 1, 51, 19, false)
        local alt = term.redirect(fenster)
        local titel
        parallel.waitForAny(function()
          shell.run("/Apps/mail.lua")
        end, function()
          T.warteBis(function()
            titel = (fenster.getLine(1) or ""):gsub("%s+$", "")
            return titel:find(konto.adresse .. " - ", 1, true) ~= nil
          end, 30)
          os.queueEvent("char", "b")   -- Posteingang beenden
          sleep(3)
        end)
        term.redirect(alt)
        return titel
      end

      -- Konto bernd@beta.test, Server = Domain -> MX
      local titel = mailTitel({ adresse = "bernd@beta.test", server = "beta.test", hash = HASH_BERND })
      T.check("mail.lua: Postfach der Domain ueber MX gefunden", titel ~= nil and titel:find("1 Mails", 1, true) ~= nil, titel)

      -- Server = Hostname: kein MX. Ein Fremder traegt fuer genau diesen
      -- Namen einen MX auf seinen Rechner ein (hier: mail.alpha.test, dort
      -- hat bernd kein Konto) - mail.lua darf ihm den Konto-Hash nicht schicken.
      ip.dnsEintragen("mail.beta.test", "MX", { pref = 5, host = "mail.alpha.test" })
      local fremd = ip.aufloesen("mail.beta.test", "MX")
      T.check("DNS: fremder MX fuer den Hostnamen mail.beta.test eingetragen",
        type(fremd) == "table" and fremd[1] and fremd[1].host == "mail.alpha.test", tostring(fremd))
      titel = mailTitel({ adresse = "bernd@beta.test", server = "mail.beta.test", hash = HASH_BERND })
      T.check("mail.lua: Hostname direkt verbunden, fremder MX ignoriert",
        titel ~= nil and titel:find("1 Mails", 1, true) ~= nil, titel)
    end)
  end)
end)
