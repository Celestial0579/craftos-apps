-- bgp.lua - automatisches Routing zwischen Routern (angelehnt an BGP)
-- Wird von router.lua gestartet, wenn /etc/netz.cfg einen Abschnitt "bgp" hat:
--
--   bgp = {
--     as = 65001,                 -- Nummer dieses Netzes ("autonomes System")
--     auto = true,                -- Nachbarn selbst finden (Hello im Backbone)
--     nachbarn = { { ip = "100.64.0.1", as = 65000 } },   -- feste Nachbarn (optional)
--     netze = { { netz = "10.1.0.0", maske = "255.255.255.0" } }, -- optional
--   }
--
-- So funktioniert es:
--   * Hello: alle 10 s eine Rundsendung (UDP 179) in jedes angeschlossene
--     Netz: "Ich bin Router X mit AS Y". So finden sich die Router selbst.
--   * Sitzung: TCP 179 zu jedem Nachbarn (die kleinere IP baut auf), OPEN
--     mit AS-Nummer, danach KEEPALIVE alle 10 s, Haltezeit 35 s.
--   * UPDATE: jeder Router meldet seine Netze mit dem AS-Pfad (Liste der
--     Netze, durch die der Weg fuehrt). Gelernte Wege gibt er mit seiner
--     AS-Nummer vorn an die anderen Nachbarn weiter.
--   * Schleifenschutz: Wege, in deren Pfad die eigene AS-Nummer steht,
--     werden verworfen.
--   * Bester Weg: kuerzester AS-Pfad, bei Gleichstand die kleinere
--     Nachbar-IP. Faellt ein Nachbar weg, werden seine Wege zurueckgezogen.
-- Ohne Angabe von "netze" meldet der Router alle eigenen Netze ausser denen,
-- in denen er Nachbarn hat (Backbone).
-- Mit NAT (nat = { aussen = ... } in /etc/netz.cfg) bleiben die inneren Netze
-- verborgen: der Router meldet nur seine aeussere Adresse als /32, damit die
-- Antworten auf uebersetzte Pakete zu ihm finden. "netze" gilt zusaetzlich.

local B = {}

local PORT = 179
local HELLO_ALLE, KEEPALIVE, HALTEZEIT = 10, 10, 35

B.nachbarn = {}          -- ip -> {ip, as, zustand, rein, seit, fest}
B.beste = {}             -- "netz/maske" -> {netz, maske, pfad, via, von, eigen}
B.protokoll = {}

local function log(text)
  table.insert(B.protokoll, 1, os.date("%H:%M:%S") .. " " .. text)
  while #B.protokoll > 50 do table.remove(B.protokoll) end
end

local function text(t) return textutils.serialize(t, { compact = true }) end

function B.starte(ip, cfg)
  local meinAs = tonumber(cfg.as)
  if not meinAs then error("bgp: keine AS-Nummer in /etc/netz.cfg", 0) end

  local function schluessel(n, m) return n .. "/" .. m end

  local function meineIpZu(nachbarIp)
    local z = ip.ipZahl(nachbarIp)
    for _, i in ipairs(ip.ifs) do
      if i.ip and ip.imNetz(z, i.ip, i.maske) then return ip.ipText(i.ip) end
    end
  end

  local function direktErreichbar(adresse)
    local z = ip.ipZahl(adresse)
    if not z then return false end
    for _, i in ipairs(ip.ifs) do
      if i.ip and ip.imNetz(z, i.ip, i.maske) then return true end
    end
    return false
  end

  local function nachbar(adresse, as, fest)
    local n = B.nachbarn[adresse]
    if not n then
      n = { ip = adresse, as = as, zustand = "aus", rein = {}, fest = fest }
      B.nachbarn[adresse] = n
      log("Nachbar " .. adresse .. " (AS " .. tostring(as) .. ")")
    end
    if as then n.as = as end
    n.gesehen = os.clock()
    return n
  end

  for _, e in ipairs(cfg.nachbarn or {}) do nachbar(e.ip, tonumber(e.as), true) end

  -- eigene Netze
  local function eigeneNetze()
    local t = {}
    if ip.nat and ip.nat.aussen.ip then
      local a = ip.ipText(ip.nat.aussen.ip)
      t[schluessel(a, "255.255.255.255")] = { netz = a, maske = "255.255.255.255" }
      for _, e in ipairs(cfg.netze or {}) do t[schluessel(e.netz, e.maske)] = { netz = e.netz, maske = e.maske } end
      return t
    end
    if cfg.netze then
      for _, e in ipairs(cfg.netze) do t[schluessel(e.netz, e.maske)] = { netz = e.netz, maske = e.maske } end
      return t
    end
    for _, i in ipairs(ip.ifs) do
      if i.ip then
        local backbone = false
        for a in pairs(B.nachbarn) do
          if ip.imNetz(ip.ipZahl(a), i.ip, i.maske) then backbone = true end
        end
        if not backbone then
          local g = 4294967296 - i.maske
          local netz = ip.ipText(math.floor(i.ip / g) * g)
          local maske = ip.ipText(i.maske)
          t[schluessel(netz, maske)] = { netz = netz, maske = maske }
        end
      end
    end
    return t
  end

  local function senden(n, nachricht)
    if n.sock and n.zustand == "aktiv" then n.sock:senden(text(nachricht) .. "\n") end
  end

  -- Mit NAT: Wege, die von Nachbarn im inneren Netz stammen, nie nach
  -- draussen melden (sonst waeren die inneren Netze doch bekannt)
  local function draussen(adresse)
    local a = ip.nat and ip.nat.aussen
    return a ~= nil and a.ip ~= nil and ip.imNetz(ip.ipZahl(adresse), a.ip, a.maske)
  end
  local function versteckt(r, n)
    return ip.nat ~= nil and r.von ~= nil and draussen(n.ip) and not draussen(r.von)
  end

  -- Wege an einen Nachbarn melden (neu/geaendert) bzw. zurueckziehen
  local function melde(n, schluesselListe, wegListe)
    if n.zustand ~= "aktiv" then return end
    local neu, weg = {}, {}
    for _, k in ipairs(schluesselListe) do
      local r = B.beste[k]
      if r then
        if r.von == n.ip or versteckt(r, n) then
          weg[#weg + 1] = { netz = r.netz, maske = r.maske }      -- nicht zurueckspielen
        else
          local pfad = { meinAs }
          for _, a in ipairs(r.pfad) do pfad[#pfad + 1] = a end
          neu[#neu + 1] = { netz = r.netz, maske = r.maske, pfad = pfad, via = meineIpZu(n.ip) }
        end
      end
    end
    for _, k in ipairs(wegListe) do
      local netz, maske = k:match("^(.-)/(.*)$")
      weg[#weg + 1] = { netz = netz, maske = maske }
    end
    if #neu + #weg > 0 then senden(n, { typ = "update", neu = neu, weg = weg }) end
  end

  local function neuBerechnen()
    local neu = {}
    for k, e in pairs(eigeneNetze()) do
      neu[k] = { netz = e.netz, maske = e.maske, pfad = {}, eigen = true }
    end
    for adresse, n in pairs(B.nachbarn) do
      if n.zustand == "aktiv" then
        for k, r in pairs(n.rein) do
          local alt = neu[k]
          if not alt or (not alt.eigen and (#r.pfad < #alt.pfad
            or (#r.pfad == #alt.pfad and ip.ipZahl(adresse) < ip.ipZahl(alt.von)))) then
            neu[k] = { netz = r.netz, maske = r.maske, pfad = r.pfad, via = r.via, von = adresse }
          end
        end
      end
    end
    local geaendert, entfernt = {}, {}
    for k, r in pairs(neu) do
      local a = B.beste[k]
      if not a or a.von ~= r.von or a.via ~= r.via or #a.pfad ~= #r.pfad then geaendert[#geaendert + 1] = k end
    end
    for k in pairs(B.beste) do if not neu[k] then entfernt[#entfernt + 1] = k end end
    B.beste = neu
    local dyn = {}
    for _, r in pairs(B.beste) do
      if not r.eigen then dyn[#dyn + 1] = { netz = r.netz, maske = r.maske, via = r.via } end
    end
    ip.dynRouten = dyn
    if #geaendert + #entfernt > 0 then
      for _, n in pairs(B.nachbarn) do melde(n, geaendert, entfernt) end
    end
  end
  B.neuBerechnen = neuBerechnen

  local function update(n, m)
    for _, r in ipairs(m.neu or {}) do
      local k = schluessel(r.netz, r.maske)
      local schleife = false
      for _, a in ipairs(r.pfad or {}) do if a == meinAs then schleife = true end end
      if schleife or not direktErreichbar(r.via) then
        n.rein[k] = nil
      else
        n.rein[k] = { netz = r.netz, maske = r.maske, pfad = r.pfad, via = r.via }
      end
    end
    for _, r in ipairs(m.weg or {}) do n.rein[schluessel(r.netz, r.maske)] = nil end
    neuBerechnen()
  end

  local function sitzung(n, sock)
    n.sock, n.zustand = sock, "oeffnen"
    sock:senden(text({ typ = "open", as = meinAs, halten = HALTEZEIT }) .. "\n")
    local z = sock:zeile(15)
    local m = z and textutils.unserialize(z)
    if type(m) ~= "table" or m.typ ~= "open" or (n.as and m.as ~= n.as) then
      sock:senden(text({ typ = "fehler", grund = "falsche AS" }) .. "\n")
      sock:schliessen()
      n.sock, n.zustand = nil, "aus"
      log("Sitzung mit " .. n.ip .. " abgelehnt")
      return
    end
    n.as = m.as
    n.zustand, n.seit, n.letzte, n.rein = "aktiv", os.clock(), os.clock(), {}
    log("Sitzung mit " .. n.ip .. " (AS " .. n.as .. ") steht")
    local alle = {}
    for k in pairs(B.beste) do alle[#alle + 1] = k end
    neuBerechnen()
    alle = {}
    for k in pairs(B.beste) do alle[#alle + 1] = k end
    melde(n, alle, {})
    ip.prozess(function()
      while n.sock == sock and n.zustand == "aktiv" do
        sleep(KEEPALIVE)
        senden(n, { typ = "keepalive" })
      end
    end, "bgp-keepalive")
    while true do
      local zeile = sock:zeile(HALTEZEIT)
      if not zeile then break end
      n.letzte = os.clock()
      local nachricht = textutils.unserialize(zeile)
      if type(nachricht) == "table" then
        if nachricht.typ == "update" then update(n, nachricht)
        elseif nachricht.typ == "fehler" then break end
      end
    end
    n.zustand, n.sock, n.rein = "aus", nil, {}
    sock:schliessen()
    log("Sitzung mit " .. n.ip .. " beendet")
    neuBerechnen()
  end

  -- passive Seite: Sitzungen annehmen
  local lauscher = ip.tcpLausche(PORT)
  ip.prozess(function()
    while true do
      local s = lauscher:annehmen()
      if s then
        local von = s:partner()
        local n = B.nachbarn[von]
        if n and n.zustand == "aus" then
          ip.prozess(function() sitzung(n, s) end, "bgp-sitzung")
        else
          s:schliessen()
        end
      end
    end
  end, "bgp-lauscher")

  -- aktive Seite: die kleinere IP baut die Sitzung auf
  ip.prozess(function()
    local laeuft = {}
    while true do
      for adresse, n in pairs(B.nachbarn) do
        local ich = meineIpZu(adresse)
        if ich and n.zustand == "aus" and not laeuft[adresse]
          and ip.ipZahl(ich) < ip.ipZahl(adresse) then
          laeuft[adresse] = true
          ip.prozess(function()
            local s = ip.tcpVerbinde(adresse, PORT, 5)
            if s and n.zustand == "aus" then sitzung(n, s) elseif s then s:schliessen() end
            laeuft[adresse] = nil
          end, "bgp-aufbau")
        end
      end
      sleep(5)
    end
  end, "bgp-aufbau")

  -- Hello: sich bekannt machen und Nachbarn finden
  if cfg.auto ~= false then
    local hello = ip.udp(PORT)
    ip.prozess(function()
      while true do
        for _, i in ipairs(ip.ifs) do
          if i.ip then
            local g = 4294967296 - i.maske
            local bc = math.floor(i.ip / g) * g + g - 1
            hello:senden(bc, PORT, { typ = "hello", as = meinAs, ip = ip.ipText(i.ip) })
          end
        end
        sleep(HELLO_ALLE)
      end
    end, "bgp-hello")
    ip.prozess(function()
      while true do
        local d, von = hello:empfangen()
        if type(d) == "table" and d.typ == "hello" and tonumber(d.as) and von and von == d.ip
          and direktErreichbar(von) and meineIpZu(von) ~= von then
          nachbar(von, tonumber(d.as), false)
        end
      end
    end, "bgp-hello-empfang")
    -- Nachbarn, die sich lange nicht melden und keine Sitzung haben, vergessen
    ip.prozess(function()
      while true do
        sleep(30)
        for adresse, n in pairs(B.nachbarn) do
          if not n.fest and n.zustand == "aus" and os.clock() - (n.gesehen or 0) > 60 then
            B.nachbarn[adresse] = nil
            log("Nachbar " .. adresse .. " verschwunden")
          end
        end
      end
    end, "bgp-pflege")
  end

  neuBerechnen()
  log("BGP gestartet, AS " .. meinAs)
end

return B
