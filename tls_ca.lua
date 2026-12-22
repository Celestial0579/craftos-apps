-- tls_ca.lua - Root-CA fuer tls.lua verwalten
--
--   tls_ca init                         - neue CA anlegen (nur EINMAL, auf einem
--                                         geschuetzten Computer ohne Netzdienste)
--   tls_ca ausstellen <datei> <name..>  - Server-Schluessel + Zertifikat erzeugen,
--                                         z. B. tls_ca ausstellen /disk/dc.key dc.ad.local
--   tls_ca liste                        - ausgestellte Zertifikate (Nr., Namen, Status)
--   tls_ca sperren <was> [grund..]      - Zertifikat sperren; <was> = Nr. aus der
--                                         Liste, Name, Schluesseldatei oder Schluessel (hex)
--   tls_ca sperrliste [datei]           - Sperrliste anzeigen bzw. nach <datei> kopieren
--   tls_ca zeigen                       - oeffentlichen CA-Schluessel anzeigen
--
-- Ohne CA (Vertrauen beim ersten Kontakt, TOFU - siehe tls.lua):
--   tls_ca selbst <datei> <name..>      - Server-Schluessel mit selbst unter-
--                                         schriebenem Zertifikat (10 Jahre)
--   tls_ca tofu                         - gemerkte Server-Schluessel (Fingerabdruck)
--   tls_ca vergessen <name>             - gemerkten Schluessel loeschen (nur wenn
--                                         der Server wirklich neu eingerichtet ist)
--
-- Verteilen:
--   /etc/tls_ca.pub (oeffentlich) auf ALLE Computer kopieren (Diskette).
--   Die erzeugte Server-Datei als /etc/tls_server.key auf den jeweiligen Server.
--   /etc/tls_ca.key bleibt auf dem CA-Computer - wer ihn hat, kann jeden
--   Server faelschen.
--   Nach dem Sperren: /etc/tls_sperrliste auf einen oder mehrere Server kopieren,
--   die viele besuchen (Domain Controller, Git-Spiegel). Die Clients bekommen
--   sie dort beim naechsten Verbindungsaufbau mitgeschickt und reichen sie als
--   Server selbst weiter.
--   /etc/tls_ca.sperrliste ist die Hauptkopie der CA (mit tls_ca.key und
--   tls_ca.register sichern). Die Nummer der Liste steigt immer weiter: eine
--   neue Liste mit kleinerer Nummer wuerden die Clients nicht uebernehmen.

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local tls = require("tls")
local ed25519 = require("ccryptolib.ed25519")

local CA_KEY = "/etc/tls_ca.key"
local REGISTER = "/etc/tls_ca.register"
local CA_SPERRLISTE = "/etc/tls_ca.sperrliste"
local args = { ... }

local function schreibe(pfad, text)
  local dir = fs.getDir(pfad)
  if dir ~= "" and not fs.exists(dir) then fs.makeDir(dir) end
  local f = fs.open(pfad, "w"); f.write(text); f.close()
end

local function ladeCa()
  local t = tls.lies(CA_KEY)
  local d = t and textutils.unserialize(t)
  local sk = d and tls.unhex(d.sk or "")
  if not sk then return nil end
  return sk, ed25519.publicKey(sk)
end

-- Register der ausgestellten Zertifikate:
-- { naechste = n, sperrNr = n, zert = { {nr, namen, pub, bis, zeit}, ... } }
local function ladeRegister()
  local t = tls.lies(REGISTER)
  local r = t and textutils.unserialize(t)
  if type(r) ~= "table" or type(r.zert) ~= "table" then r = { naechste = 1, zert = {} } end
  return r
end

local function datum(ms)
  if not tonumber(ms) or tonumber(ms) <= 0 then return "-" end
  return os.date("!%d.%m.%Y", math.floor(tonumber(ms) / 1000))
end

-- Sperrliste der CA: die neueste gueltige aus Hauptkopie und verteilter
-- Datei (falls eine davon fehlt oder aelter ist), sonst eine leere
local function ladeSperrliste(caPk)
  local beste = { nr = 0, zeit = 0, gesperrt = {} }
  for _, pfad in ipairs({ CA_SPERRLISTE, tls.SPERRLISTE }) do
    local t = tls.lies(pfad)
    local l = t and textutils.unserialize(t)
    if type(l) == "table" and tls.sperrlistePruefen(l, caPk) and tonumber(l.nr) > beste.nr then beste = l end
  end
  return beste
end

local function istGesperrt(l, pub)
  for _, s in ipairs(l.gesperrt) do if s.pub == pub then return s end end
end

local cmd = args[1]
if cmd == "init" then
  if fs.exists(CA_KEY) then
    printError("CA existiert schon (" .. CA_KEY .. "). Zum Ersetzen erst loeschen.")
    return
  end
  local sk = tls.zufall(32)
  local pk = ed25519.publicKey(sk)
  schreibe(CA_KEY, textutils.serialize({ sk = tls.hex(sk) }))
  schreibe(tls.CA_PUB, tls.hex(pk) .. "\n")
  print("CA angelegt. Oeffentlicher Schluessel (" .. tls.CA_PUB .. "):")
  print(tls.hex(pk))
  print("Diese Datei auf alle Computer kopieren. " .. CA_KEY .. " NIE weitergeben.")
elseif cmd == "ausstellen" and args[2] and args[3] then
  local caSk, caPk = ladeCa()
  if not caSk then printError("Keine CA. Erst: tls_ca init"); return end
  local namen = {}
  for i = 3, #args do namen[#namen + 1] = args[i]:lower() end
  local sk = tls.zufall(32)
  local z = tls.zertAusstellen(caSk, caPk, namen, tls.hex(ed25519.publicKey(sk)), 365)
  schreibe(args[2], textutils.serialize({ sk = tls.hex(sk), zert = z }))
  local r = ladeRegister()
  local nr = r.naechste or (#r.zert + 1)
  r.zert[#r.zert + 1] = { nr = nr, namen = namen, pub = z.pub, bis = z.bis, zeit = os.epoch("utc") }
  r.naechste = nr + 1
  schreibe(REGISTER, textutils.serialize(r))
  print("Zertifikat Nr. " .. nr .. " fuer " .. table.concat(namen, ", ") .. " (1 Jahr) in " .. args[2])
  print("Auf dem Server als " .. tls.SERVER_KEY .. " ablegen.")
elseif cmd == "liste" then
  local _, caPk = ladeCa()
  if not caPk then printError("Keine CA. Erst: tls_ca init"); return end
  local r = ladeRegister()
  local l = ladeSperrliste(caPk)
  if #r.zert == 0 then print("Noch keine Zertifikate ausgestellt."); return end
  local jetzt = os.epoch("utc")
  for _, z in ipairs(r.zert) do
    local status = istGesperrt(l, z.pub) and "GESPERRT" or (jetzt > (z.bis or 0) and "abgelaufen" or "gueltig")
    print(string.format("%3d  %-10s bis %s  %s", z.nr, status, datum(z.bis), table.concat(z.namen, ", ")))
  end
elseif cmd == "sperren" and args[2] then
  local caSk, caPk = ladeCa()
  if not caSk then printError("Keine CA. Erst: tls_ca init"); return end
  local r = ladeRegister()
  local was = args[2]
  local grundTeile = {}
  for i = 3, #args do grundTeile[#grundTeile + 1] = args[i] end
  local grund = tls.sperrGrund(table.concat(grundTeile, " "))

  -- Was ist gemeint? Nr., Schluessel (hex), Schluesseldatei oder Name
  local treffer = {}
  if was:match("^%d+$") then
    for _, z in ipairs(r.zert) do if z.nr == tonumber(was) then treffer[1] = z end end
  elseif #was == 64 and was:match("^%x+$") then
    treffer[1] = { pub = was:lower(), namen = { "(Schluessel)" } }
  elseif fs.exists(was) and not fs.isDir(was) then
    local d = textutils.unserialize(tls.lies(was) or "")
    if type(d) == "table" and type(d.zert) == "table" and type(d.zert.pub) == "string" then
      treffer[1] = { pub = d.zert.pub:lower(), namen = d.zert.namen or {}, bis = d.zert.bis }
    end
  else
    local jetzt = os.epoch("utc")
    for _, z in ipairs(r.zert) do
      for _, n in ipairs(z.namen) do
        if n == was:lower() and jetzt <= (z.bis or 0) then treffer[#treffer + 1] = z; break end
      end
    end
  end
  if #treffer == 0 then printError("Nichts gefunden: " .. was .. " (tls_ca liste)"); return end
  if #treffer > 1 then
    printError("Mehrere Zertifikate passen - bitte die Nr. angeben:")
    for _, z in ipairs(treffer) do print(string.format("%3d  bis %s  %s", z.nr, datum(z.bis), table.concat(z.namen, ", "))) end
    return
  end
  local z = treffer[1]
  local l = ladeSperrliste(caPk)
  if istGesperrt(l, z.pub) then print("Schon gesperrt: " .. table.concat(z.namen, ", ")); return end
  local jetzt = os.epoch("utc")
  -- abgelaufene Zertifikate fallen raus, die lehnt jeder Client ohnehin ab
  local neu = {}
  for _, s in ipairs(l.gesperrt) do
    if (s.bis or 0) == 0 or s.bis > jetzt then neu[#neu + 1] = s end
  end
  -- Eine laengere Liste als tls.MAX_SPERREN nimmt kein Client an: dann lieber
  -- hier ablehnen, als eine Liste zu verteilen, die alle verwerfen
  if #neu >= tls.MAX_SPERREN then
    printError("Sperrliste voll: " .. #neu .. " gueltige Sperren, mehr als " .. tls.MAX_SPERREN
      .. " nimmt kein Client an. Nicht gesperrt: " .. table.concat(z.namen, ", "))
    printError("Abgelaufene Zertifikate fallen beim naechsten Sperren von selbst heraus.")
    return
  end
  neu[#neu + 1] = { pub = z.pub, zeit = jetzt, bis = tonumber(z.bis) or 0, grund = grund }
  -- Nummer auch im Register merken: geht die Liste verloren, faengt sie
  -- trotzdem nicht wieder bei 1 an
  local nr = math.max(tonumber(l.nr) or 0, tonumber(r.sperrNr) or 0) + 1
  local liste = tls.sperrlisteSignieren(caSk, caPk, { nr = nr, zeit = jetzt, gesperrt = neu })
  tls.schreibe(CA_SPERRLISTE, textutils.serialize(liste))
  tls.schreibe(tls.SPERRLISTE, textutils.serialize(liste))
  r.sperrNr = nr
  schreibe(REGISTER, textutils.serialize(r))
  print("Gesperrt: " .. table.concat(z.namen, ", ") .. (grund ~= "" and (" (" .. grund .. ")") or ""))
  print("Sperrliste Nr. " .. liste.nr .. " in " .. tls.SPERRLISTE)
  if fs.isDir("/disk") and not fs.isReadOnly("/disk") then
    tls.schreibe("/disk/tls_sperrliste", textutils.serialize(liste))
    print("Kopie auf Diskette: /disk/tls_sperrliste")
  end
  print("Auf einen viel besuchten Server (DC, Git-Spiegel) als " .. tls.SPERRLISTE
    .. " kopieren - die Clients holen sie sich dort.")
elseif cmd == "sperrliste" then
  local _, caPk = ladeCa()
  local l
  if caPk then
    l = ladeSperrliste(caPk)
  else
    l = tls.sperrliste() or { nr = 0, gesperrt = {} }
  end
  if (l.nr or 0) == 0 then print("Keine Sperrliste."); return end
  print("Sperrliste Nr. " .. l.nr .. " vom " .. datum(l.zeit) .. ", " .. #l.gesperrt .. " Eintraege")
  local r = ladeRegister()
  for _, s in ipairs(l.gesperrt) do
    local namen = s.pub:sub(1, 16) .. "..."
    for _, z in ipairs(r.zert) do if z.pub == s.pub then namen = table.concat(z.namen, ", ") end end
    print("  " .. datum(s.zeit) .. "  " .. namen .. ((s.grund or "") ~= "" and (" - " .. s.grund) or ""))
  end
  if args[2] then
    tls.schreibe(args[2], textutils.serialize(l))
    print("Kopie in " .. args[2])
  end
elseif cmd == "selbst" and args[2] and args[3] then
  local namen = {}
  for i = 3, #args do namen[#namen + 1] = args[i]:lower() end
  local sk, z = tls.selbstAusstellen(namen, 3650)
  schreibe(args[2], textutils.serialize({ sk = tls.hex(sk), zert = z }))
  print("Selbst unterschrieben fuer " .. table.concat(namen, ", ") .. " (10 Jahre) in " .. args[2])
  print("Fingerabdruck: " .. tls.fingerabdruck(z.pub))
  print("Auf dem Server als " .. tls.SERVER_KEY .. " ablegen. Clients ohne CA merken sich")
  print("den Schluessel beim ersten Kontakt (Fingerabdruck dort vergleichen).")
elseif cmd == "tofu" then
  local t = tls.tofuListe()
  local namen = {}
  for n in pairs(t) do namen[#namen + 1] = n end
  table.sort(namen)
  if tls.caPub() then print("CA vorhanden: TOFU ist aus, es gilt nur die CA.") end
  if #namen == 0 then print("Keine gemerkten Schluessel (" .. tls.TOFU .. ").") end
  for _, n in ipairs(namen) do print(n .. "  " .. tls.fingerabdruck(t[n])) end
elseif cmd == "vergessen" and args[2] then
  if tls.tofuVergessen(args[2]) then
    print("Schluessel von " .. args[2]:lower() .. " vergessen. Beim naechsten Kontakt wird neu gemerkt.")
  else
    printError("Kein gemerkter Schluessel fuer " .. args[2])
  end
elseif cmd == "zeigen" then
  local _, pk = ladeCa()
  print(pk and tls.hex(pk) or (tls.lies(tls.CA_PUB) or "Keine CA."))
else
  print("tls_ca init | ausstellen <datei> <name..> | liste")
  print("       sperren <nr|name|datei> [grund] | sperrliste [datei] | zeigen")
  print("       selbst <datei> <name..> | tofu | vergessen <name>")
end
