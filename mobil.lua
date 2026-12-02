-- mobil.lua - Startseite fuer Pocket-Computer: Funknetz, Anmeldung, Dateien, KI
--
--   mobil
--
-- Fuer den Pocket-Computer mit Funk- oder Endermodem (eins genuegt). Sucht
-- Funk-Zugangspunkte (Programm "zugangspunkt"), verbindet sich mit dem
-- naechsten und wechselt unterwegs selbst. Bedienung mit den Zifferntasten
-- oder durch Antippen (erweiterter Pocket-Computer):
--
--   1 Anmelden / Abmelden   AD-Konto, wie am Desktop
--   2 Dateien               Netzlaufwerke unter /net, Textdateien ansehen
--   3 KI fragen             AI-Gateway
--   4 Zugangspunkte         hoerbare Zugangspunkte, einen bevorzugen
--   5 Modem tauschen        Funk- gegen Endermodem aus dem Inventar
--   0 Beenden
--
-- Der IP-Stack laeuft als gemeinsamer Dienst: Programme, die von hier aus
-- gestartet werden (browser, mail, ai_chat), benutzen dieselbe Verbindung.
-- Funk kann jeder in Reichweite mithoeren, deshalb ist TLS Pflicht: ohne
-- /etc/tls_ca.pub (oeffentlicher Schluessel der CA, siehe Wiki) gibt es
-- keine Anmeldung, keine Dateien und keine KI, die Startseite sagt, was
-- fehlt. Klartext anderer Programme laesst der Funk-Filter nicht in die
-- Luft (tlsfilter.lua, auf dem Pocket und am Zugangspunkt).

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local ip = require("ipstack")
local mobilnetz = require("mobilnetz")
local ui = require("ui")

-- Zustand der Oberflaeche (auch fuer Tests sichtbar)
local A = { seite = "start", fehlt = {} }
_G.__mobil = A

-- Optionale Pakete (ad-basis, smb-client, ai-client)
local function optional(name)
  local ok, m = pcall(require, name)
  if ok then return m end
  A.fehlt[name] = tostring(m)
end
local ad = optional("ad_client")
local smb = optional("smb_client")
local ai = optional("ai_client")
local proto = optional("ent_proto")

-- TLS-Pflicht: nil, wenn der CA-Schluessel da und gueltig ist; sonst Text
-- (was fehlt, wie man es bekommt) und Kurzfassung fuer die Startseite.
-- Dieselbe Pruefung macht ent_proto.verbinde fuer jedes Programm.
local function tlsFehlt()
  if not proto then return "ent_proto fehlt (/Apps/update, Paket mobil)", "ent_proto fehlt" end
  return proto.tlsFehlt()
end

local F = ui.F

local PHASE = {
  start = "startet ...",
  kein_modem = "kein Modem",
  suche = "suche ...",
  verbinde = "verbinde ...",
  kein_netz = "kein Empfang",
  keine_adresse = "keine Adresse",
  schluessel = "Schluessel fehlt",
  abgelehnt = "abgelehnt",
}

local function angemeldet() return ad ~= nil and ad.isLoggedIn() end

local function verbunden() return mobilnetz.zustand.phase == "verbunden" end

local function textZeilen(text)
  local zeilen = {}
  for z in (tostring(text) .. "\n"):gmatch("(.-)\r?\n") do
    for _, u in ipairs(ui.umbrechen(z, ui.W)) do zeilen[#zeilen + 1] = u end
  end
  return zeilen
end

local function hinweis(text)
  A.meldung = text
  ui.meldung(text)
end

-- Langer Hinweis als eigene Seite (Ruecktaste = zurueck)
local function tlsHinweis(text)
  A.meldung = text
  ui.anzeigen("TLS fehlt", {}, textZeilen(text), {})
end

-- ================= Seiten =================
local function anmelden()
  A.seite = "anmelden"
  if not ad then return hinweis("AD-Client fehlt") end
  if angemeldet() then
    if ui.jaNein("Abmelden?") then
      ad.logout()
      os.queueEvent("ad_logout")
      A.meldung = "Abgemeldet"
    end
    return
  end
  local fehlt = tlsFehlt()
  if fehlt then return tlsHinweis(fehlt) end
  if not verbunden() then return hinweis("Kein Netz") end
  ui.leeren()
  ui.leiste("Anmelden")
  local benutzer = ui.eingabe("Benutzer:", nil, 3)
  if not benutzer then return end
  local passwort = ui.eingabe("Passwort:", nil, 4, "*")
  if not passwort then return end
  ui.fuss("Anmelden ...")
  local ok, err = ad.login(benutzer, passwort)
  hinweis(ok and ("Angemeldet: " .. benutzer) or ("Fehler: " .. tostring(err)))
end

local function datei(pfad)
  local f = fs.open(pfad, "r")
  local text = f and f.readAll() or "(nicht lesbar)"
  if f then f.close() end
  A.inhalt = text
  ui.anzeigen(fs.getName(pfad), {}, textZeilen(text), {})
end

local function dateien()
  A.seite = "dateien"
  if not smb then return hinweis("SMB-Client fehlt") end
  local fehlt = tlsFehlt()
  if fehlt then return tlsHinweis(fehlt) end
  if not angemeldet() then return hinweis("Erst anmelden") end
  smb.install()
  local pfad = "net"
  while true do
    local namen = fs.list("/" .. pfad)
    table.sort(namen)
    local eintraege = {}
    for _, n in ipairs(namen) do
      eintraege[#eintraege + 1] = fs.isDir("/" .. fs.combine(pfad, n)) and ("[" .. n .. "]") or n
    end
    A.pfad, A.liste = pfad, namen
    local wahl = ui.auswahl("/" .. pfad, eintraege, "Enter=oeffnen Ruecktaste=zurueck")
    if type(wahl) ~= "number" then
      if pfad == "net" then return end
      pfad = fs.getDir(pfad)
    else
      local ziel = fs.combine(pfad, namen[wahl])
      if fs.isDir("/" .. ziel) then pfad = ziel else datei("/" .. ziel) end
    end
  end
end

local function kiFragen()
  A.seite = "ki"
  if not ai then return hinweis("KI-Client fehlt") end
  local fehlt = tlsFehlt()
  if fehlt then return tlsHinweis(fehlt) end
  if not angemeldet() then return hinweis("Erst anmelden") end
  ui.leeren()
  ui.leiste("KI fragen")
  local frage = ui.eingabe("Frage:", nil, 3)
  if not frage then return end
  ui.fuss("Warte auf Antwort ...")
  local antwort, err = ai.ask(frage)
  A.antwort, A.fehler = antwort, (not antwort) and tostring(err) or nil
  ui.anzeigen("Antwort", { frage:sub(1, ui.W) },
    textZeilen(antwort or ("Fehler: " .. tostring(err))), {})
end

local function zugangspunkte()
  A.seite = "zugangspunkte"
  local liste = mobilnetz.liste()
  local cfg = mobilnetz.ladeCfg()
  local eintraege = {}
  for _, z in ipairs(liste) do
    local markierung = z.aktuell and "* " or "  "
    local weite = z.abstand and (" " .. math.floor(z.abstand) .. "m") or ""
    local bevorzugt = (cfg.bevorzugt == z.name) and " (bevorzugt)" or ""
    local schutz = (z.gesperrt and " (abgelehnt)") or (z.schutz and " (Schluessel)") or ""
    eintraege[#eintraege + 1] = markierung .. z.name .. weite .. schutz .. bevorzugt
  end
  A.liste = eintraege
  local wahl = ui.auswahl("Zugangspunkte", eintraege, "Enter=bevorzugen A=automatisch",
    { a = "automatisch" })
  if wahl == "automatisch" then
    cfg.bevorzugt = nil
  elseif type(wahl) == "number" then
    cfg.bevorzugt = liste[wahl].name
  else
    return
  end
  mobilnetz.speichereCfg(cfg)
  os.queueEvent("mobil_cfg")
end

local function modemTauschen()
  A.seite = "modem"
  if not pocket then return hinweis("Nur auf dem Pocket-Computer") end
  local ok, err = pocket.equipBack()
  hinweis(ok and "Modem getauscht" or ("Kein Tausch: " .. tostring(err or "kein Modem im Inventar")))
end

local MENUE = {
  { taste = "1", text = function() return angemeldet() and "Abmelden" or "Anmelden" end, fn = anmelden },
  { taste = "2", text = "Dateien", fn = dateien },
  { taste = "3", text = "KI fragen", fn = kiFragen },
  { taste = "4", text = "Zugangspunkte", fn = zugangspunkte },
  { taste = "5", text = "Modem tauschen", fn = modemTauschen, nurPocket = true },
  { taste = "0", text = "Beenden" },
}

-- ================= Startseite =================
local zeilenMenue = {}

local function zeichne()
  ui.groesse()
  term.setCursorBlink(false)
  ui.leeren()
  ui.leiste("Mobil  " .. textutils.formatTime(os.time(), true))
  local Z = mobilnetz.zustand
  local netz = Z.phase == "verbunden" and Z.apName or PHASE[Z.phase] or Z.phase
  ui.schreibe(2, 3, "Netz:    " .. tostring(netz), verbunden() and F.text or F.fehler, F.hinter)
  ui.schreibe(2, 4, "Adresse: " .. tostring(Z.phase == "verbunden" and Z.ip or "-"), F.text, F.hinter)
  local s = angemeldet() and ad.getSession()
  ui.schreibe(2, 5, "Konto:   " .. (s and s.user.uid or "nicht angemeldet"), F.text, F.hinter)
  local _, kurz = tlsFehlt()
  A.tlsFehlt = kurz
  if kurz then ui.schreibe(2, 6, kurz, F.fehler, F.hinter) end
  zeilenMenue = {}
  local y = 7
  for _, m in ipairs(MENUE) do
    if not m.nurPocket or pocket then
      local text = type(m.text) == "function" and m.text() or m.text
      ui.schreibe(2, y, "[" .. m.taste .. "]", F.taste, F.hinter)
      ui.schreibe(6, y, text, F.text, F.hinter)
      zeilenMenue[y] = m
      y = y + 1
    end
  end
  ui.fuss(Z.meldung or "")
end

local function ausfuehren(m)
  if not m.fn then return true end      -- Beenden
  local ok, err = pcall(m.fn)
  A.seite = "start"
  if not ok and err ~= "Terminated" then A.meldung = "Fehler: " .. tostring(err) end
end

-- Neu zeichnen nur bei Uhr-Takt, Netzwechsel oder Eingabe (nicht bei
-- jedem Netzwerk-Frame)
local function oberflaeche()
  local takt = os.startTimer(1)
  zeichne()
  while true do
    local e, a, _, c = os.pullEventRaw()
    local gewaehlt, neu
    if e == "char" then
      for _, m in ipairs(MENUE) do
        if m.taste == a and (not m.nurPocket or pocket) then gewaehlt = m end
      end
    elseif e == "mouse_click" then
      gewaehlt = zeilenMenue[c]
    elseif e == "timer" and a == takt then
      takt = os.startTimer(1)
      neu = true
    elseif e == "mobil_netz" or e == "term_resize" then
      neu = true
    elseif e == "terminate" then
      return
    end
    if gewaehlt then
      if ausfuehren(gewaehlt) then return end
      takt = os.startTimer(1)
      neu = true
    end
    if neu then zeichne() end
  end
end

parallel.waitForAny(
  function() mobilnetz.netz(ip) end,
  function() mobilnetz.lauf(ip) end,
  oberflaeche)

ip.dienstStoppen()
ui.leeren()
term.setCursorPos(1, 1)
print("Mobil beendet.")
