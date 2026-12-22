-- mail.lua - E-Mail-Programm (SMTP zum Senden, POP3 zum Abrufen)
--
--   mail          - Posteingang (beim ersten Start: Konto einrichten)
--
-- Im Posteingang: Enter = lesen, N = neue Mail, R = aktualisieren,
-- G = gesendete Mails, K = Konto aendern, B = beenden.
-- Beim Lesen: Strg -> Antworten, Weiterleiten, Loeschen, Zurueck.
-- Braucht ipstack.lua und ui.lua im selben Ordner.
--
-- Ist als Server die Domain der eigenen Adresse eingetragen, wird der
-- Mailserver ueber deren MX-Eintrag gefunden (sonst gilt der eingetragene
-- Name). Mit /etc/tls_ca.pub verbindet sich das Programm verschluesselt
-- (SMTPS 465, POP3S 995) und prueft das Zertifikat des Servers. Klartext
-- nur, wenn der Server kein TLS anbietet und noch nie verschluesselt
-- geantwortet hat. Im Titel steht dann [TLS] bzw. [offen].

local ip = require("ipstack")
local ui = require("ui")
local okTls, tls = pcall(require, "tls")
if not okTls then tls = nil end
local TLS_PORT = { [25] = 465, [110] = 995 }

local KONTO, GELESEN, GESENDET = "/.mail_konto", "/.mail_gelesen", "/.mail_gesendet"

local function lade(datei, standard)
  if not fs.exists(datei) then return standard end
  local f = fs.open(datei, "r"); local t = textutils.unserialize(f.readAll() or ""); f.close()
  if t == nil then return standard end
  return t
end

local function speichere(datei, t)
  local f = fs.open(datei, "w"); f.write(textutils.serialize(t)); f.close()
end

-- gleicher Hash wie im Mailserver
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

local konto = lade(KONTO, nil)

-- ================= Protokolle =================
local verschluesselt     -- nil = noch nicht verbunden, sonst true/false

-- Mailserver: Ist als Server die Domain der eigenen Adresse eingetragen
-- (Standard, z. B. "post.mc" fuer steve@post.mc), dann die Rechner aus dem
-- MX dieser Domain (wie mailserver.lua). So klappt es auch, wenn die Domain
-- per A-Record auf einen Webserver zeigt. Ein anderer Name (z. B.
-- "mail.post.mc") oder eine IP wird direkt verbunden: MX-Eintraege kann
-- jeder Rechner im Netz anlegen - fuer einen Namen ohne MX koennte ein
-- Fremder sonst einen eintragen und bekaeme den Konto-Hash (wirkt wie das
-- Passwort). name = Name fuer die Zertifikatspruefung (TLS).
local function serverListe()
  local liste = {}
  local domain = konto.adresse and konto.adresse:lower():match("@(.+)$")
  if not ip.ipZahl(konto.server) and domain and tostring(konto.server):lower() == domain then
    local mx = ip.aufloesen(konto.server, "MX")
    if type(mx) == "table" then
      for _, e in ipairs(mx) do
        if type(e) == "table" and (e.ip or e.host) then
          liste[#liste + 1] = { ziel = e.ip or e.host, name = e.host or e.ip }
        end
      end
    end
  end
  if #liste == 0 then liste[1] = { ziel = konto.server, name = konto.server } end
  return liste
end

local function verbinde(port)
  local s, fehler, info
  for _, z in ipairs(serverListe()) do
    if tls then
      s, info = tls.verbindeAuto(ip, z.ziel, port, TLS_PORT[port], 8, { host = z.name })
      if not s then fehler = info end
    else
      s, fehler = ip.tcpVerbinde(z.ziel, port, 8)
      info = { tls = false }
    end
    if s then break end
  end
  if not s then return nil, fehler end
  verschluesselt = info.tls
  local gruss = s:zeile(10)
  if not gruss then s:schliessen(); return nil, "Server antwortet nicht." end
  return s
end

local function befehl(s, text)
  s:senden(text .. "\n")
  return s:zeile(15) or "-ERR keine Antwort"
end

local function mehrzeilig(s)
  local zeilen = {}
  while true do
    local z = s:zeile(15)
    if not z or z == "." then break end
    if z:sub(1, 2) == ".." then z = z:sub(2) end
    zeilen[#zeilen + 1] = z
  end
  return zeilen
end

local function nutzer() return konto.adresse:match("^([^@]+)") end

-- POP3-Sitzung: arbeit(s) bekommt eine angemeldete Verbindung
local function pop(arbeit)
  local s, fehler = verbinde(110)
  if not s then return nil, fehler end
  befehl(s, "USER " .. nutzer())
  local a = befehl(s, "PASS " .. konto.hash)
  if a:sub(1, 3) ~= "+OK" then befehl(s, "QUIT"); s:schliessen(); return nil, a end
  local ok, erg = pcall(arbeit, s)
  befehl(s, "QUIT")
  s:schliessen()
  if not ok then return nil, erg end
  return erg
end

local function kopfFelder(zeilen)
  local k = {}
  for _, z in ipairs(zeilen) do
    if z == "" then break end
    local n, w = z:match("^([%w%-]+):%s*(.*)$")
    if n then k[n:lower()] = w end
  end
  return k
end

local function holeListe()
  return pop(function(s)
    local a = befehl(s, "LIST")
    if a:sub(1, 3) ~= "+OK" then error(a, 0) end
    local liste = {}
    for _, z in ipairs(mehrzeilig(s)) do
      local id = tonumber(z:match("^(%d+)"))
      if id then liste[#liste + 1] = { id = id } end
    end
    for _, m in ipairs(liste) do
      if befehl(s, "TOP " .. m.id .. " 0"):sub(1, 3) == "+OK" then m.kopf = kopfFelder(mehrzeilig(s)) end
    end
    return liste
  end)
end

local function holeMail(id)
  return pop(function(s)
    local a = befehl(s, "RETR " .. id)
    if a:sub(1, 3) ~= "+OK" then error(a, 0) end
    return mehrzeilig(s)
  end)
end

local function loesche(id)
  return pop(function(s) return befehl(s, "DELE " .. id) end)
end

local function senden(an, betreff, zeilen)
  local s, fehler = verbinde(25)
  if not s then return false, fehler end
  local function schritt(text, erwartet)
    local a = befehl(s, text)
    if a:sub(1, 1) ~= erwartet then error(a, 0) end
  end
  local ok, f = pcall(function()
    schritt("HELO " .. tostring(ip.meineIp()), "2")
    schritt("AUTH " .. nutzer() .. " " .. konto.hash, "2")
    schritt("MAIL FROM:<" .. konto.adresse .. ">", "2")
    for _, a in ipairs(an) do schritt("RCPT TO:<" .. a .. ">", "2") end
    schritt("DATA", "3")
    local text = { "Von: " .. konto.adresse, "An: " .. table.concat(an, ", "),
                   "Betreff: " .. betreff, "Datum: " .. os.date("%d.%m.%Y %H:%M"), "" }
    for _, z in ipairs(zeilen) do
      if z:sub(1, 1) == "." then z = "." .. z end
      text[#text + 1] = z
    end
    s:senden(table.concat(text, "\n") .. "\n")    -- in einem Stueck (ueber TLS ein Datensatz)
    schritt(".", "2")
  end)
  befehl(s, "QUIT")
  s:schliessen()
  return ok, f
end

-- ================= Konto =================
local function kontoEinrichten()
  ui.leeren()
  ui.leiste("Mail-Konto einrichten")
  ui.schreibe(2, 3, "Adresse z. B. steve@post.mc", ui.F.grau, ui.F.hinter)
  local adr = ui.eingabe("Adresse:", konto and konto.adresse)
  if not adr or not adr:match("^[%w%-_%.]+@[%w%-_%.]+$") then return false end
  adr = adr:lower()
  local domain = adr:match("@(.+)$")
  local server = ui.eingabe("Mailserver:", domain) or domain
  local pw = ui.eingabe("Passwort:", nil, nil, "*")
  if not pw then return false end
  konto = { adresse = adr, server = server, hash = hash(pw, adr) }
  if ui.jaNein("Neues Konto auf dem Server anlegen?") then
    ui.fuss("Lege Konto an ...")
    local s, fehler = verbinde(110)
    if not s then ui.meldung(tostring(fehler)); return false end
    local a = befehl(s, "REG " .. nutzer() .. " " .. konto.hash)
    befehl(s, "QUIT"); s:schliessen()
    ui.meldung(a)
    if a:sub(1, 3) ~= "+OK" then return false end
  end
  speichere(KONTO, konto)
  return true
end

-- ================= Ansichten =================
local function textZeilen(zeilen)
  local aus = {}
  for _, z in ipairs(zeilen) do
    for _, t in ipairs(ui.umbrechen(z, ui.W)) do aus[#aus + 1] = t end
  end
  return aus
end

local function schreiben(an, betreff, zeilen)
  ui.leeren()
  ui.leiste("Neue Mail")
  an = ui.eingabe("An:", an, 2)
  if not an then return end
  betreff = ui.eingabe("Betreff:", betreff, 3) or "(kein Betreff)"
  local empfaenger = {}
  for a in an:gmatch("[^,%s]+") do empfaenger[#empfaenger + 1] = a:lower() end
  local text = ui.textfeld("Neue Mail", { "An: " .. table.concat(empfaenger, ", "), "Betreff: " .. betreff }, zeilen)
  if not text then return end
  ui.fuss("Sende ...")
  local ok, fehler = senden(empfaenger, betreff, text)
  if ok then
    local g = lade(GESENDET, {})
    table.insert(g, 1, { an = table.concat(empfaenger, ", "), betreff = betreff,
                         datum = os.date("%d.%m.%Y %H:%M"), text = text })
    while #g > 50 do table.remove(g) end
    speichere(GESENDET, g)
    ui.meldung("Gesendet.")
  else
    ui.meldung("Fehler: " .. tostring(fehler))
  end
end

local function zitat(zeilen)
  local aus = { "", "" }
  local imText = false
  for _, z in ipairs(zeilen) do
    if imText then aus[#aus + 1] = "> " .. z elseif z == "" then imText = true end
  end
  return aus
end

local function lesen(m, gelesen)
  ui.fuss("Lade Mail ...")
  local zeilen, fehler = holeMail(m.id)
  if not zeilen then ui.meldung(tostring(fehler)); return false end
  gelesen[tostring(m.id)] = true
  speichere(GELESEN, gelesen)
  local k = kopfFelder(zeilen)
  local text, imText = {}, false
  for _, z in ipairs(zeilen) do
    if imText then text[#text + 1] = z elseif z == "" then imText = true end
  end
  local kopf = { "Von: " .. (k.von or "?"), "An: " .. (k.an or "?"), "Datum: " .. (k.datum or "?") }
  while true do
    local t = ui.anzeigen(k.betreff or "(kein Betreff)", kopf, textZeilen(text),
      { { "A", "Antworten" }, { "W", "Weiterleiten" }, { "L", "Loeschen" }, { "Z", "Zurueck" } })
    if t == "A" then
      local b = k.betreff or ""
      if not b:match("^AW:") then b = "AW: " .. b end
      schreiben(k.von, b, zitat(zeilen))
    elseif t == "W" then
      local b = "WG: " .. (k.betreff or "")
      local w = { "", "--- Weitergeleitet ---", "Von: " .. (k.von or "?"), "Datum: " .. (k.datum or "?"), "" }
      for _, z in ipairs(text) do w[#w + 1] = z end
      schreiben(nil, b, w)
    elseif t == "L" then
      if ui.jaNein("Mail wirklich loeschen?") then
        local _, f = loesche(m.id)
        if f then ui.meldung(tostring(f)) end
        return true
      end
    else
      return false
    end
  end
end

local function gesendetAnsicht()
  while true do
    local g = lade(GESENDET, {})
    local eintraege = {}
    for _, m in ipairs(g) do eintraege[#eintraege + 1] = m.datum:sub(1, 10) .. "  " .. m.an .. "  " .. m.betreff end
    local n = ui.auswahl("Gesendet", eintraege)
    if not n then return end
    local m = g[n]
    ui.anzeigen(m.betreff, { "An: " .. m.an, "Datum: " .. m.datum }, textZeilen(m.text), { { "Z", "Zurueck" } })
  end
end

local function posteingang()
  local liste, fehler = nil, nil
  local function laden()
    ui.fuss("Rufe Mails ab ...")
    liste, fehler = holeListe()
  end
  laden()
  local wahl = 1
  while true do
    local gelesen = lade(GELESEN, {})
    local eintraege = {}
    if liste then
      for i = #liste, 1, -1 do                       -- neueste oben
        local m = liste[i]
        local k = m.kopf or {}
        local marke = gelesen[tostring(m.id)] and " " or "*"
        eintraege[#eintraege + 1] = marke .. " " .. (k.datum or ""):sub(1, 10) .. "  "
          .. (k.von or "?"):sub(1, 18) .. "  " .. (k.betreff or "")
      end
    end
    local titel = konto.adresse .. (liste and (" - " .. #liste .. " Mails") or (" - " .. tostring(fehler)))
    if verschluesselt then
      titel = titel .. " [TLS]"
    elseif verschluesselt == false and tls then
      titel = titel .. " [offen]"      -- TLS moeglich (CA oder TOFU), aber Server ohne TLS
    end
    local n, w = ui.auswahl(titel, eintraege, "Enter lesen  N neu  R neu laden  G gesendet  K Konto  B Ende",
      { n = "neu", r = "laden", g = "gesendet", k = "konto", b = "ende" }, wahl)
    if type(n) == "number" then
      wahl = n
      local m = liste[#liste - n + 1]
      if lesen(m, gelesen) then laden() end
    else
      wahl = w or wahl
      if n == "neu" then schreiben()
      elseif n == "laden" then laden()
      elseif n == "gesendet" then gesendetAnsicht()
      elseif n == "konto" then if kontoEinrichten() then laden() end
      elseif n == "ende" or n == nil then return end
    end
  end
end

ip.starte(function()
  local ok, fehler = pcall(function()
    if not konto and not kontoEinrichten() then return end
    posteingang()
  end)
  ui.farbe(colors.white, colors.black)
  term.clear()
  term.setCursorPos(1, 1)
  if not ok then printError(fehler) end
end)
