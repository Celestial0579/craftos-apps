-- Test-Client 10.0.0.100 fuer den Git-Spiegel, ohne HTTP (wie im Spiel).
--   git.mc  10.0.0.80  Git-Spiegel mit nachgebautem GitHub, zugleich CA
-- Prueft: Abgleich nur bei neuem Commit (ETag/304), Ablage gepackt nach SHA,
-- update.lua ueber den Spiegel (nur mit TLS, ohne CA per TOFU: Schluessel nur
-- von Hand gemerkt, beim Start nur mit gemerktem; Klartext nur auf Wunsch,
-- ohne CA und nie beim Start), Pruefung von Commit und Pfaden, Aenderungen zwischen
-- Staenden, Festhalten einer alten Version, kein Rueckschritt ohne Festhalten,
-- Rueckfall auf GitHub, Browserseiten, Aufraeumen alter Versionen und das
-- GitHub-Limit.
local T = require("t")
local H = require("netzhilfe")
local G = require("githubmock")
periphemu.create("top", "modem")
periphemu.create("left", "drive")
peripheral.call("left", "insertDisk", 1)
T.netz("10.0.0.100")

-- dasselbe Repo wie auf dem Spiegel (fuer den Rueckfall auf GitHub)
local gh = G.beispiel()
G.mitB(gh)
_G.http = nil                  -- wie ein Computer ohne Internet

local ip = require("ipstack")
ip.dienst()                    -- gemeinsamer Stack: update.lua laeuft mit
local sp = H.spion("right")
local cttp = require("cttp")
local tls = require("tls")

local function lies(pfad)
  -- Der Spiegel schreibt seine Dateien laufend neu; genau dann liefert
  -- fs.open kurz nil. Dann kurz warten und noch einmal lesen.
  for _ = 1, 40 do
    if not fs.exists(pfad) then return nil end
    local f = fs.open(pfad, "rb")
    if f then
      local t = f.readAll()
      f.close()
      return t
    end
    sleep(0.05)
  end
  return nil
end

local function tabelle(pfad) return textutils.unserialize(lies(pfad) or "") or {} end
local function zaehler() return tabelle("/disk/spiegel_zaehler") end
-- Der Spiegel schreibt seine Zaehler alle 0,3 s: kurz warten, bis sie passen
local function zaehlerBis(bedingung)
  return H.warte(function()
    local t = zaehler()
    return t.api and bedingung(t) and t
  end, 10) or zaehler()
end
-- Der Mitleser bekommt jedes Paket als eigenes Ereignis: erst abarbeiten lassen
local function gesehen(marke)
  sleep(0.5)
  return sp:gesehen(marke)
end
-- Fingerabdruecke koennen im Fenster umbrechen: ohne Leerraum vergleichen
local function ohneLeer(text) return (tostring(text):gsub("%s", "")) end
local function kurz(text) return (tostring(text):gsub("\n", " | "):sub(1, 300)) end

local function enthaelt(text, ...)
  for _, s in ipairs({ ... }) do
    if not tostring(text):find(s, 1, true) then return false end
  end
  return true
end

-- update.lua in einem unsichtbaren Fenster; liefert die Ausgabe als Text
local function update(...)
  local w = H.fenster(80, 60)
  local alt = term.redirect(w)
  local ok, err = pcall(shell.run, "/Apps/update.lua", ...)
  term.redirect(alt)
  local zeilen = {}
  for y = 1, 60 do
    local z = H.zeile(w, y)
    if z ~= "" then zeilen[#zeilen + 1] = z end
  end
  if not ok then zeilen[#zeilen + 1] = "Lua-Fehler: " .. tostring(err) end
  return table.concat(zeilen, "\n")
end

-- Programm mit Oberflaeche in einem unsichtbaren Fenster, bis pruefe(fenster)
local function mitFenster(programm, argumente, pruefe, sekunden)
  local w = H.fenster()
  local alt = term.redirect(w)
  local erg = false
  parallel.waitForAny(function()
    shell.run(programm, table.unpack(argumente))
    sleep(3600)
  end, function()
    erg = H.warte(function() return pruefe(w) end, sekunden)
  end)
  term.redirect(alt)
  return erg
end

-- Anfrage an den Spiegel; cttp:// wird verschluesselt, sobald git.mc als
-- TLS-Server bekannt ist
local function hole(pfad, schema)
  local a, err = cttp.hole(ip, (schema or "cttp") .. "://git.mc" .. pfad, { sekunden = 15 })
  if not a then return nil, err end
  return a
end

local function standJson(extra)
  local a = hole("/stand" .. (extra or ""))
  if not a or a.status ~= 200 then return nil end
  return textutils.unserializeJSON(a.inhalt)
end

local function warteAufStand(commit, sekunden)
  return H.warte(function()
    local st = standJson()
    return st and st.commit == commit and st
  end, sekunden or 30)
end

local function test()
  T.check("Testaufbau: Spiegel bereit", H.warte(function() return fs.exists("/disk/spiegel_bereit") end, 60))
  local c = tabelle("/disk/commits")
  T.check("Testaufbau: Spiegel und Client bauen dasselbe Repo", c.a == gh.commitA, tostring(c.a))

  -- ================= Abgleich mit GitHub =================
  local stA = warteAufStand(gh.commitA, 60)
  T.check("Spiegel: erster Abgleich liefert Stand A", stA ~= false)
  if not stA then return end
  -- api und roh zusammen abwarten: die Zaehler werden alle 0,3 s geschrieben,
  -- die API-Abfragen sind vor den raw-Downloads fertig
  local z = zaehlerBis(function(t) return t.api >= 3 and (t.roh or 0) >= 10 end)
  T.log("Erster Abgleich (Start bis Stand gespeichert): " .. tostring(z.ersterAbgleichMs) .. " ms")
  T.check("Spiegel: erster Abgleich mit 3 API-Abfragen (Zweig, Commit, Baum)", z.api == 3, z.api)
  T.check("Spiegel: 10 Dateien ueber raw geladen (pakete.lua und die Paketdateien)", z.roh == 10, z.roh)
  T.check("Spiegel: nur pakete.lua und ihre Dateien gespiegelt",
    stA.gespiegelt["lizenz.txt"] ~= nil and stA.gespiegelt["README.md"] == nil
    and stA.gespiegelt["tests/probe.lua"] == nil)
  T.check("Spiegel: Dateiliste fuer update.lua (alle .lua-Dateien, ohne README.md)",
    stA.alle["tests/probe.lua"] ~= nil and stA.alle["README.md"] == nil
    and stA.alle["lizenz.txt"] == G.sha("blob", gh.a["lizenz.txt"]))
  local roh = 0
  for _, g in pairs(stA.gespiegelt) do roh = roh + g end
  T.check("Spiegel: Ablage gepackt kleiner als die Dateien", z.objektBytes > 0 and z.objektBytes < roh,
    tostring(z.objektBytes) .. " von " .. roh .. " Byte")
  T.log("Ablage: " .. tostring(z.objekte) .. " Objekte, " .. tostring(z.objektBytes) .. " Byte gepackt, Dateien "
    .. roh .. " Byte, frei " .. tostring(z.frei) .. " Byte")

  T.datei("/disk/signal_abgleich", "los")
  local z2 = H.warte(function()
    local t = zaehler()
    return t.api and t.api > z.api and t
  end, 20)
  T.check("Spiegel: ohne neuen Commit nur eine Abfrage, GitHub antwortet 304 (ETag)",
    z2 and z2.api == z.api + 1 and z2.nichtGeaendert == 1 and z2.roh == z.roh,
    z2 and (z2.api .. " API, " .. z2.nichtGeaendert .. "x 304, " .. z2.roh .. " raw") or "kein Abgleich")
  z2 = z2 or zaehler()
  local start = hole("/")
  T.check("Startseite: Abgleich mit 304 gilt als unveraendert (kein Fehler)",
    start and enthaelt(start.inhalt, "Letzter Abgleich: ", " - unveraendert"), start and kurz(start.inhalt))

  local gleich = true
  for _, pfad in ipairs({ "ipstack.lua", "tls.lua", "cttp.lua", "update.lua", "lizenz.txt", "gross.lua" }) do
    local a = hole("/datei/" .. pfad)
    if not a or a.status ~= 200 or a.inhalt ~= gh.a[pfad] then
      gleich = false
      T.log("anders: " .. pfad .. " " .. tostring(a and #a.inhalt))
    end
  end
  T.check("Spiegel: Dateien kommen nach dem Packen Byte fuer Byte zurueck (echte .lua, alle Bytewerte)", gleich)
  local msK = H.ms(hole, "/datei/ipstack.lua")
  T.log("ipstack.lua (" .. #gh.a["ipstack.lua"] .. " Zeichen) im Klartext: " .. msK .. " ms")

  -- ================= update.lua: nur mit TLS =================
  T.datei("/Apps/.update_pakete", {})
  T.datei("/etc/update.cfg", { repo = "test/apps" })
  local aus = update("leise")
  T.check("update ohne CA beim Start: Spiegel nur mit gemerktem Schluessel, nichts gemerkt",
    enthaelt(aus, "beim Start nur mit gemerktem Schluessel") and not fs.exists("/Apps/hallo.lua")
    and tls.tofuListe()["git.mc"] == nil, kurz(aus))

  sp:suche("Hallo-Programm")
  update("quelle", "klartext", "an")
  aus = update("liste", "text")   -- update liste ist eine Auswahlliste; "text" gibt nur aus
  T.check("update quelle klartext an: Paketliste vom Spiegel ohne TLS", enthaelt(aus, "hallo - Hallo-Programm"),
    kurz(aus))
  T.check("Klartext: Warnzeile, sobald der Spiegel ohne TLS antwortet",
    enthaelt(aus, "Warnung: git.mc antwortet ohne TLS"), kurz(aus))
  T.check("Mitleser liest im Klartext mit (deshalb sonst nur TLS)", gesehen("Hallo-Programm"))
  aus = update("leise")
  T.check("Klartext: beim Abgleich beim Start (leise) nie ueber den Spiegel",
    enthaelt(aus, "beim Start nicht im Klartext") and not fs.exists("/Apps/hallo.lua"), kurz(aus))

  -- klartext bleibt an: mit CA gilt es nicht mehr, update nimmt nur TLS
  fs.copy("/disk/tls_ca.pub", "/etc/tls_ca.pub")
  aus = update("quelle")
  T.check("Klartext gilt nur ohne CA: mit /etc/tls_ca.pub immer TLS",
    enthaelt(aus, "nur verschluesselt (TLS)", "gilt nur ohne CA"), kurz(aus))
  sp:suche("Hallo vom Stand")
  local msT
  msT, aus = H.ms(update, "installiere", "hallo")
  T.check("update ueber den Spiegel mit TLS, ohne HTTP", enthaelt(aus, "von git.mc (TLS)", "6 geladen, 0 entfernt"),
    kurz(aus))
  update("quelle", "klartext", "aus")
  T.log("update installiere hallo ueber TLS: " .. msT .. " ms (6 Dateien, mit Start des Zufallsgenerators)")
  local exakt = true
  for _, pfad in ipairs({ "update.lua", "hallo.lua", "lib/gruss.lua", "lizenz.txt", "gross.lua", "alt.lua" }) do
    if lies("/Apps/" .. pfad) ~= gh.a[pfad] then
      exakt = false
      T.log("anders: " .. pfad)
    end
  end
  T.check("update: Dateien Byte fuer Byte (Unterordner, Umlaute, alle Bytewerte)", exakt)
  T.check("update: Stand merkt sich die Git-SHAs",
    tabelle("/Apps/.update_stand")["hallo.lua"] == G.sha("blob", gh.a["hallo.lua"]))
  T.check("Mitleser sieht keinen Dateiinhalt (TLS)", not gesehen("Hallo vom Stand"))

  aus = update("test")
  T.check("update test: alles aktuell, Hinweis auf .lua ausserhalb von pakete.lua",
    enthaelt(aus, "Alles aktuell.", "nicht in pakete.lua: tests/probe.lua") and not aus:find("README", 1, true),
    kurz(aus))

  -- ================= Eingaben pruefen =================
  -- festgehaltener Stand gilt nur als Commit aus 40 Hex-Zeichen
  T.datei("/Apps/.update_version", { commit = "../../startup/x" })
  aus = update()
  T.check("update: ungueltiger festgehaltener Stand wird ignoriert",
    enthaelt(aus, "von git.mc (TLS)") and not enthaelt(aus, "festgehalten"), kurz(aus))
  fs.delete("/Apps/.update_version")
  -- Pfade mit ".." im Stand: update loescht nichts ausserhalb von /Apps. CC
  -- entfernt beim Oeffnen Zeichen wie : ? | * und Leerzeichen am Rand, aus
  -- ".:." und " .." wird dort ".."; "Entfernt:" hiesse, update haette es versucht
  T.datei("/startup/opfer.lua", "-- darf nicht geloescht werden\n")
  local boese = { "../startup/opfer.lua", ".:./startup/opfer.lua", " ../startup/opfer.lua" }
  local stand = tabelle("/Apps/.update_stand")
  for _, p in ipairs(boese) do stand[p] = string.rep("0", 40) end
  T.datei("/Apps/.update_stand", stand)
  aus = update()
  stand = tabelle("/Apps/.update_stand")
  T.check("update: loescht nichts ausserhalb von /Apps (.., .:., Leerzeichen)",
    fs.exists("/startup/opfer.lua") and not enthaelt(aus, "Entfernt:") and enthaelt(aus, "0 entfernt")
    and stand[boese[1]] == nil and stand[boese[2]] == nil and stand[boese[3]] == nil, kurz(aus))
  fs.delete("/startup/opfer.lua")

  -- ================= Neuer Stand B =================
  T.datei("/disk/signal_b", "los")
  local stB = warteAufStand(gh.commitB, 30)
  T.check("Spiegel: neuer Commit B wird uebernommen", stB ~= false)
  z = zaehlerBis(function(t) return t.api >= z2.api + 3 and t.roh >= z2.roh + 3 end)
  T.check("Spiegel: Stand B mit 3 API-Abfragen, raw nur fuer pakete.lua, hallo.lua und neu.lua",
    z.api == z2.api + 3 and z.roh == z2.roh + 3, z.api .. " API, " .. z.roh .. " raw")
  aus = update()
  T.check("update auf Stand B: 2 geladen, 1 entfernt", enthaelt(aus, "2 geladen, 1 entfernt"), kurz(aus))
  T.check("Stand B: hallo.lua neu, neu.lua da, alt.lua weg",
    lies("/Apps/hallo.lua") == gh.b["hallo.lua"] and lies("/Apps/neu.lua") == gh.b["neu.lua"]
    and not fs.exists("/Apps/alt.lua"))

  -- ================= Alte Version festhalten =================
  aus = update("version")
  T.check("update version: zeigt die Staende vom Spiegel",
    enthaelt(aus, gh.commitA:sub(1, 7), gh.commitB:sub(1, 7), "Stand B"), kurz(aus))
  aus = update("version", gh.commitA:sub(1, 7))
  T.check("update version <commit>: zurueck auf Stand A",
    enthaelt(aus, "Halte Stand " .. gh.commitA:sub(1, 7), "(festgehalten)", "2 geladen, 1 entfernt"), kurz(aus))
  T.check("Stand A wieder da: hallo.lua alt, alt.lua zurueck, neu.lua weg",
    lies("/Apps/hallo.lua") == gh.a["hallo.lua"] and fs.exists("/Apps/alt.lua") and not fs.exists("/Apps/neu.lua"))
  aus = update()
  T.check("update bleibt beim festgehaltenen Stand",
    enthaelt(aus, gh.commitA:sub(1, 7) .. " (festgehalten)", "0 geladen, 0 entfernt"), kurz(aus))

  -- ================= Rueckfall auf GitHub =================
  _G.http = gh:http()
  update("quelle", "spiegel", "nichtda.mc")
  update("quelle", "auto")
  aus = update("version", "aktuell")
  T.check("Rueckfall auf GitHub, wenn der Spiegel nicht erreichbar ist",
    enthaelt(aus, "Folge wieder dem neuesten Stand", "nichtda.mc", "von GitHub", "2 geladen, 1 entfernt"), kurz(aus))
  T.check("GitHub: 2 API-Abfragen (Zweig, Baum), raw nur fuer pakete.lua und 2 Dateien",
    gh.zaehler.api == 2 and gh.zaehler.roh == 3, gh.zaehler.api .. " API, " .. gh.zaehler.roh .. " raw")
  T.check("nach dem Rueckfall wieder Stand B", lies("/Apps/hallo.lua") == gh.b["hallo.lua"])
  update("quelle", "spiegel", "git.mc")
  update("quelle", "auto")
  aus = update()
  T.check("mit HTTP trotzdem zuerst der Spiegel (keine Abfrage bei GitHub)",
    enthaelt(aus, "von git.mc (TLS)") and gh.zaehler.api == 2, kurz(aus))
  _G.http = nil

  -- ================= Seiten fuer den Browser =================
  local a = hole("/", "cttps")
  T.check("Startseite: Versionen, GitHub-Abfragen und freies Limit",
    a and a.status == 200 and a.typ == "ccml"
    and enthaelt(a.inhalt, "Git-Spiegel git.mc", gh.commitB:sub(1, 7), "Stand B", "GitHub-Abfragen", ", noch "),
    a and kurz(a.inhalt) or "keine Antwort")
  a = hole("/commit/" .. gh.commitA, "cttps")
  T.check("Seite eines Stands mit Dateiliste und Links",
    a and a.status == 200 and enthaelt(a.inhalt, "lizenz.txt", "/datei/lib/gruss.lua?stand=" .. gh.commitA),
    a and kurz(a.inhalt) or "keine Antwort")
  a = hole("/datei/hallo.lua?stand=" .. gh.commitA:sub(1, 7), "cttps")
  T.check("Datei eines aelteren Stands ueber /datei/<pfad>?stand=",
    a and a.status == 200 and a.inhalt == gh.a["hallo.lua"])
  local leiste = ""
  mitFenster("/Apps/browser.lua", { "git.mc/" }, function(w)
    leiste = H.zeile(w, 1)
    return leiste:find("://git.mc/", 1, true) ~= nil
  end, 30)
  T.check("browser.lua: Git-Spiegel verschluesselt (Adresszeile cttps://)",
    leiste:find("cttps://git.mc/", 1, true) ~= nil, leiste)

  -- ================= Alte Versionen aufraeumen =================
  local altSha = stA.alle["alt.lua"]
  G.mitC(gh)
  T.datei("/disk/signal_c", "los")
  local stC = warteAufStand(gh.commitC, 30)
  T.check("Spiegel: Stand C uebernommen", stC ~= false and tabelle("/disk/commits").c == gh.commitC)
  local l = hole("/staende")
  local liste = l and l.status == 200 and textutils.unserializeJSON(l.inhalt) or {}
  T.check("Spiegel haelt nur 2 Versionen (C, B)",
    #liste == 2 and liste[1].commit == gh.commitC and liste[2].commit == gh.commitB, #liste)
  local o = hole("/objekt/" .. tostring(altSha))
  T.check("Aufraeumen: Datei, die nur Stand A hatte, ist geloescht", o ~= nil and o.status == 404, o and o.status)
  o = hole("/stand?stand=" .. gh.commitA)
  T.check("Aufraeumen: Stand A nicht mehr abrufbar", o ~= nil and o.status == 404, o and o.status)
  aus = update()
  T.check("update auf Stand C: nur lib/gruss.lua",
    enthaelt(aus, "1 geladen, 0 entfernt") and lies("/Apps/lib/gruss.lua") == gh.c["lib/gruss.lua"], kurz(aus))

  -- ================= Kein Rueckschritt ohne Festhalten =================
  -- Force-Push: der Zweig zeigt wieder auf B, der Spiegel liefert B als neuesten Stand
  T.datei("/disk/signal_zurueck", "los")
  T.check("Spiegel: Zweig zurueck auf B (Force-Push)", warteAufStand(gh.commitB, 30) ~= false)
  aus = update()
  T.check("update bleibt bei C, wenn der Spiegel den aelteren Stand B liefert",
    enthaelt(aus, "liefert " .. gh.commitB:sub(1, 7), "aelter als der installierte", gh.commitC:sub(1, 7),
      "bleibe dabei")
    and lies("/Apps/lib/gruss.lua") == gh.c["lib/gruss.lua"], kurz(aus))
  aus = update("version", gh.commitB:sub(1, 7))
  T.check("update version <commit> holt den aelteren Stand trotzdem",
    enthaelt(aus, gh.commitB:sub(1, 7) .. " (festgehalten)", "1 geladen")
    and lies("/Apps/lib/gruss.lua") == gh.b["lib/gruss.lua"], kurz(aus))
  update("version", "aktuell")

  -- Commit mit Zeit weit in der Zukunft (Uhr des Committers geht vor): wird
  -- installiert, darf aber spaetere Commits nicht blockieren
  G.mitD(gh)
  T.datei("/disk/signal_d", "los")
  T.check("Spiegel: Stand D (Commit-Zeit 2099) auf B", warteAufStand(gh.commitD, 30) ~= false)
  aus = update()
  T.check("update auf Stand D", enthaelt(aus, "Update " .. gh.commitD:sub(1, 7), "1 geladen"), kurz(aus))
  G.mitE(gh)
  T.datei("/disk/signal_e", "los")
  T.check("Spiegel: Stand E", warteAufStand(gh.commitE, 30) ~= false)
  aus = update()
  T.check("Zeit aus der Zukunft blockiert spaetere Updates nicht (Stand E)",
    enthaelt(aus, "Update " .. gh.commitE:sub(1, 7), "1 geladen")
    and lies("/Apps/lib/gruss.lua") == gh.e["lib/gruss.lua"], kurz(aus))

  -- Ein anderes Repo oder ein anderer Zweig ist kein Rueckschritt: gemerkt ist
  -- ein Stand, der juenger ist als E
  local function gemerkt(repo, zweig)
    T.datei("/Apps/.update_info", { commit = string.rep("a", 40), datum = "2026-12-01T14:00:00Z",
      repo = repo, zweig = zweig })
    return update()
  end
  aus = gemerkt("test/apps", "main")
  T.check("Gegenprobe: juengerer Stand im selben Repo und Zweig, update bleibt dabei",
    enthaelt(aus, "bleibe dabei"), kurz(aus))
  aus = gemerkt("test/anders", "main")
  T.check("Anderes Repo: kein Rueckschritt", enthaelt(aus, "Update " .. gh.commitE:sub(1, 7))
    and not enthaelt(aus, "bleibe dabei"), kurz(aus))
  aus = gemerkt("test/apps", "anders")
  T.check("Anderer Zweig: kein Rueckschritt", enthaelt(aus, "Update " .. gh.commitE:sub(1, 7))
    and not enthaelt(aus, "bleibe dabei"), kurz(aus))

  -- ================= Abgebrochene Uebertragungen =================
  -- raw liefert hallo.lua einmal ein Byte zu kurz: der Spiegel uebernimmt
  -- Stand F nicht und holt ihn beim naechsten Abgleich vollstaendig
  G.mitF(gh)
  T.datei("/disk/signal_f_kurz", "los")
  local seiteF = ""
  local abgelehnt = H.warte(function()
    local s = hole("/")
    seiteF = s and s.inhalt or ""
    return seiteF:find("unvollstaendig", 1, true) ~= nil
  end, 30)
  local stE = standJson()
  T.check("Spiegel: zu kurze Datei von raw abgelehnt, Stand bleibt E",
    abgelehnt and stE and stE.commit == gh.commitE, kurz(seiteF))
  T.datei("/disk/signal_abgleich", "los")
  local stF = warteAufStand(gh.commitF, 30)
  T.check("Spiegel: naechster Abgleich holt Stand F vollstaendig", stF ~= false
    and stF.gespiegelt["hallo.lua"] == #gh.f["hallo.lua"])
  -- Objekt in der Ablage des Spiegels zu kurz: update nimmt es nicht
  local shaF = G.sha("blob", gh.f["hallo.lua"])
  local vorherHallo = lies("/Apps/hallo.lua")
  T.datei("/disk/signal_objekt_kurz", shaF)
  H.warte(function() return not fs.exists("/disk/signal_objekt_kurz") end, 10)
  aus = update()
  T.check("update: zu kurzes Objekt vom Spiegel abgelehnt", enthaelt(aus, "unvollstaendig")
    and lies("/Apps/hallo.lua") == vorherHallo, kurz(aus))
  T.datei("/disk/signal_objekt_heil", shaF)
  H.warte(function() return not fs.exists("/disk/signal_objekt_heil") end, 10)
  aus = update()
  T.check("update: mit heilem Objekt Stand F", lies("/Apps/hallo.lua") == gh.f["hallo.lua"], kurz(aus))

  -- ================= Ohne CA: Spiegel per TOFU =================
  local altHttp = _G.http
  _G.http = nil
  fs.delete("/etc/tls_ca.pub")
  -- wie ein neuer Computer: git.mc noch nie mit TLS gesehen (sonst wuerde
  -- cttp:// ohnehin auf TLS gehoben)
  tls.vergiss("git.mc")
  sp.gefunden["Hallo-Programm"] = nil
  aus = update("liste", "text")
  local gemerkt = tls.tofuListe()["git.mc"]
  T.check("Ohne CA von Hand: Spiegel per TOFU, Schluessel gemerkt, Fingerabdruck angezeigt",
    gemerkt ~= nil and enthaelt(aus, "hallo - Hallo-Programm", "Neuer Schluessel fuer git.mc gemerkt")
      and enthaelt(ohneLeer(aus), ohneLeer(tls.fingerabdruck(gemerkt))), kurz(aus))
  T.check("TOFU: verschluesselt, keine Klartext-Warnung, Mitleser sieht nichts",
    not enthaelt(aus, "ohne TLS") and not gesehen("Hallo-Programm"), kurz(aus))
  aus = update("quelle")
  T.check("update quelle: ohne CA per TOFU, mit Fingerabdruck",
    enthaelt(aus, "verschluesselt ohne CA (TOFU)") and gemerkt ~= nil
      and enthaelt(ohneLeer(aus), ohneLeer(tls.fingerabdruck(gemerkt))), kurz(aus))
  sp.ports = {}
  aus = update("leise")
  sleep(0.5)
  T.check("Beim Start mit gemerktem Schluessel: ueber den Spiegel (TLS)",
    not enthaelt(aus, "gemerktem Schluessel") and sp:tcp("10.0.0.100", "10.0.0.80", 443), kurz(aus))
  T.datei(tls.TOFU, "git.mc " .. string.rep("ab", 32) .. "\n")
  aus = update("liste", "text")
  T.check("TOFU: anderer Schluessel fuer git.mc abgelehnt, keine Pakete",
    enthaelt(aus, "hat sich geaendert") and not enthaelt(aus, "hallo - Hallo-Programm"), kurz(aus))
  T.datei(tls.TOFU, "git.mc " .. tostring(gemerkt) .. "\n")
  fs.copy("/disk/tls_ca.pub", "/etc/tls_ca.pub")
  _G.http = altHttp

  -- ================= GitHub-Limit =================
  local vorher = zaehler().api
  T.datei("/disk/signal_limit", "los")
  local zl = H.warte(function()
    local t = zaehler()
    return t.api and t.api > vorher and t
  end, 20)
  T.datei("/disk/signal_abgleich", "los")
  local seite = ""
  local gebremst = H.warte(function()
    local s = hole("/", "cttps")
    seite = s and s.inhalt or ""
    return seite:find("GitHub-Limit erreicht", 1, true) ~= nil
  end, 20)
  T.check("GitHub-Limit: Spiegel fragt erst nach dem Zuruecksetzen wieder",
    gebremst and zl and zaehler().api == zl.api, kurz(seite))
  T.check("Mitleser hat keinen Dateiinhalt gesehen (alles ueber TLS)", not gesehen("Hallo vom Stand"))
end

parallel.waitForAny(ip.netzSchleife, function() sp:lauf() end, function()
  ip.starte(function() T.lauf(test) end)
end)
