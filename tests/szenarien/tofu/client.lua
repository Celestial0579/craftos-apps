-- TOFU-Szenario: Test-Client 10.0.0.100 ohne CA, mit Mitleser im Netz.
--   tofu.test  10.0.0.10  Webserver, Schluessel per "tls_ca selbst"
--   10.0.0.11             Faelscher (443 eigener Schluessel, 444 kopiertes
--                         Zertifikat ohne Schluessel, 445 abgelaufen)
-- Prueft: erster Kontakt merkt den Schluessel (erst nach dem Beweis), zweiter
-- erkennt ihn wieder, anderer Schluessel wird abgelehnt, Name im Zertifikat,
-- Ablauf, CTTPS ueber TOFU, kein Herabstufen, Funknetz mit TOFU und nie
-- Klartext, mit CA gilt
-- nur die CA, tls_ca tofu/vergessen, Handshake-Dauer.
local T = require("t")
local H = require("netzhilfe")
periphemu.create("top", "modem")
periphemu.create("left", "drive")
peripheral.call("left", "insertDisk", 1)
T.netz("10.0.0.100")

local ip = require("ipstack")
ip.dienst()
local sp = H.spion("right")
local tls = require("tls")
local cttp = require("cttp")

local function zeile(s, text)
  s:senden(text .. "\n")
  return s:zeile(10)
end

local function tofuDatei() return tls.lies(tls.TOFU) or "" end

local function mitFenster(programm, argumente, pruefe, sekunden)
  local w = H.fenster(51, 19)
  local alt = term.redirect(w)
  local erg = false
  parallel.waitForAny(function()
    shell.run(programm, table.unpack(argumente))
    sleep(3600)
  end, function()
    erg = H.warte(function() return pruefe(w) end, sekunden)
  end)
  term.redirect(alt)
  return erg, w
end

local function ausgabe(...)
  local args = { ... }
  local _, text = T.mitAusgabe(function() shell.run(table.unpack(args)) end)
  return text
end

local function test()
  T.check("Server und Faelscher bereit", H.warte(function()
    return fs.exists("/disk/falsch_bereit") and ip.aufloesen("tofu.test") == "10.0.0.10"
  end, 60))
  local fpEcht = tls.lies("/disk/tofu_fp")
  T.check("tls_ca selbst zeigt den Fingerabdruck", (tls.lies("/disk/tofu_ausgabe") or ""):find(fpEcht, 1, true) ~= nil,
    tls.lies("/disk/tofu_ausgabe"))
  T.check("Keine CA auf dem Client", tls.caPub() == nil)

  -- Bisherige API: ohne CA und ohne opt.tofu bleibt verbinde bei "ca"
  local s0, e0, a0 = tls.verbinde(ip, "tofu.test", 443, 5)
  T.check("verbinde ohne CA und ohne tofu: abgelehnt (art ca)", s0 == nil and a0 == "ca", e0)

  -- Faelschung ohne den privaten Schluessel: nichts wird gemerkt
  local s1, e1 = tls.verbinde(ip, "10.0.0.11", 444, 15, "tofu.test", { tofu = true })
  T.check("Kopiertes Zertifikat ohne Schluessel: abgelehnt", s1 == nil and tostring(e1):find("besitzt", 1, true) ~= nil, e1)
  T.check("... und nicht gemerkt", tls.tofuListe()["tofu.test"] == nil, tofuDatei())

  -- Erster Kontakt
  local ms, s2, z2, t2 = H.ms(tls.verbinde, ip, "tofu.test", 443, 15, nil, { tofu = true })
  T.check("Erster Kontakt: TOFU merkt den Schluessel", s2 ~= nil and t2 == "neu",
    s2 and (ms .. " ms beim ersten Mal, mit Start des Zufallsgenerators") or z2)
  T.check("Gemerkt unter tofu.test mit dem Fingerabdruck des Servers",
    tls.tofuListe()["tofu.test"] ~= nil and tls.fingerabdruck(tls.tofuListe()["tofu.test"]) == fpEcht, tofuDatei())
  if s2 then
    s2:senden("GET /geheim.txt CTTP/1.0\nHost: tofu.test\nLaenge: 0\n\n")
    local erste = s2:zeile(10)
    T.check("CTTP ueber TOFU-TLS", erste and erste:match("^CTTP/%S+%s+200") ~= nil, erste)
    s2:schliessen()
  end
  local summe = 0
  for _ = 1, 3 do
    local m, s3, _, t3 = H.ms(tls.verbinde, ip, "tofu.test", 443, 15, nil, { tofu = true })
    summe = summe + m
    if not (s3 and t3 == "bekannt") then summe = -1e9 end
    if s3 then s3:schliessen() end
  end
  T.check("Folgekontakte: Schluessel wiedererkannt", summe >= 0, string.format("Handshake im Schnitt %.0f ms", summe / 3))

  -- Mithoerer mit eigenem Schluessel unter demselben Namen
  local alt = tofuDatei()
  local s4, e4 = tls.verbinde(ip, "10.0.0.11", 443, 15, "tofu.test", { tofu = true })
  T.check("Anderer Schluessel fuer tofu.test: abgelehnt", s4 == nil and tostring(e4):find("geaendert", 1, true) ~= nil, e4)
  T.check("Meldung nennt beide Fingerabdruecke", tostring(e4):find(fpEcht, 1, true) ~= nil
    and tostring(e4):find(tls.lies("/disk/falsch_fp"), 1, true) ~= nil, e4)
  T.check("Merkliste unveraendert", tofuDatei() == alt)
  -- Name, fuer den das Zertifikat nicht gilt
  local s5, e5 = tls.verbinde(ip, "10.0.0.10", 443, 15, "anders.test", { tofu = true })
  T.check("Zertifikat fuer anderen Namen: abgelehnt", s5 == nil and tostring(e5):find("gilt nicht", 1, true) ~= nil, e5)
  T.check("... und nicht gemerkt", tls.tofuListe()["anders.test"] == nil)
  -- Abgelaufen
  local s6, e6 = tls.verbinde(ip, "10.0.0.11", 445, 15, "alt.test", { tofu = true })
  T.check("Abgelaufenes Zertifikat: abgelehnt", s6 == nil and tostring(e6):find("abgelaufen", 1, true) ~= nil, e6)
  -- Selbst-Unterschrift passt nicht zu den Namen
  local s6b, e6b = tls.verbinde(ip, "10.0.0.11", 446, 15, "kaputt.test", { tofu = true })
  T.check("Veraendertes Selbst-Zertifikat: abgelehnt", s6b == nil and tostring(e6b):find("beschaedigt", 1, true) ~= nil, e6b)
  T.check("... und nicht gemerkt", tls.tofuListe()["kaputt.test"] == nil)
  -- reine IP: gemerkt unter der IP
  local s7, _, t7 = tls.verbinde(ip, "10.0.0.11", 443, 15, nil, { tofu = true })
  T.check("Ohne Namen: gemerkt unter der IP", s7 ~= nil and t7 == "neu" and tls.tofuListe()["10.0.0.11"] ~= nil, tofuDatei())
  if s7 then T.check("Verbindung zur IP funktioniert", zeile(s7, "x") == "falsch:x"); s7:schliessen() end

  -- CTTPS ueber TOFU, Mitleser sieht nichts
  sp:suche("INHALT-NUR-VERSCHLUESSELT")
  sp:suche("Seite-ueber-TOFU")
  local a1, f1 = cttp.hole(ip, "tofu.test/geheim.txt")
  T.check("cttp.hole: verschluesselt ohne CA", a1 and a1.tls == true and a1.status == 200
    and a1.adresse == "cttps://tofu.test/geheim.txt", a1 and a1.adresse or f1)
  T.check("cttp.hole: Schluessel bekannt", a1 and a1.tofu == "bekannt", a1 and a1.tofu)
  cttp.schliesseAlle()
  sleep(0.5)
  T.check("Mitleser sieht den Inhalt nicht", sp.frames > 0 and not sp:gesehen("INHALT-NUR-VERSCHLUESSELT"),
    sp.frames .. " Frames")
  local a2 = cttp.hole(ip, "cttp://tofu.test/geheim.txt")
  T.check("Kein Herabstufen: cttp:// bleibt verschluesselt", a2 and a2.tls == true, a2 and a2.adresse)
  cttp.schliesseAlle()

  -- Neuer Schluessel nach Neueinrichtung: vergessen, dann neu gemerkt
  local text = ausgabe("/Apps/tls_ca.lua", "tofu")
  T.check("tls_ca tofu listet Namen und Fingerabdruck", text:find("tofu.test  " .. fpEcht, 1, true) ~= nil, text)
  text = ausgabe("/Apps/tls_ca.lua", "vergessen", "tofu.test")
  T.check("tls_ca vergessen", text:find("vergessen", 1, true) ~= nil and tls.tofuListe()["tofu.test"] == nil, text)
  text = ausgabe("/Apps/tls_ca.lua", "vergessen", "gibtsnicht.test")
  T.check("tls_ca vergessen: unbekannter Name", text:find("Kein gemerkter", 1, true) ~= nil, text)
  local a3 = cttp.hole(ip, "tofu.test/")
  T.check("cttp.hole nach dem Vergessen: neu gemerkt, mit Fingerabdruck", a3 and a3.tofu == "neu"
    and a3.fingerabdruck == fpEcht, a3 and tostring(a3.tofu) .. " " .. tostring(a3.fingerabdruck))
  local a4 = cttp.hole(ip, "tofu.test/")
  T.check("Gehaltene Verbindung meldet den Schluessel nur einmal", a4 and a4.tofu == "bekannt", a4 and a4.tofu)
  cttp.schliesseAlle()

  -- Browser: Hinweis mit Fingerabdruck beim ersten Besuch
  tls.tofuVergessen("tofu.test")
  local gesehen, w = mitFenster("/Apps/browser.lua", { "tofu.test/" }, function(fw)
    for y = 1, 19 do if H.zeile(fw, y):find("Fingerabdruck", 1, true) then return true end end
  end, 30)
  local alles = {}
  for y = 1, 19 do alles[#alles + 1] = H.zeile(w, y) end
  T.check("browser.lua: Hinweis beim ersten Besuch", gesehen and alles[1]:find("cttps://tofu.test/", 1, true) ~= nil,
    table.concat(alles, " | "))
  cttp.schliesseAlle()

  -- Funknetz/Pocket (ent_proto.tlsPflicht): TOFU auch dort, nie Klartext
  tls.tofuVergessen("tofu.test")
  ip.funknetz = true
  local s8, i8 = tls.verbindeAuto(ip, "tofu.test", 80, 443, 10)
  T.check("Funknetz: ohne CA per TOFU, Schluessel gemerkt", s8 ~= nil and type(i8) == "table" and i8.tls == true
    and i8.tofu == "neu" and tls.tofuListe()["tofu.test"] ~= nil, type(i8) == "table" and tostring(i8.tofu) or i8)
  if s8 then s8:schliessen() end
  local s8b, e8b = tls.verbindeAuto(ip, "10.0.0.11", 80, 443, 10, { host = "tofu.test" })
  T.check("Funknetz: anderer Schluessel abgelehnt", s8b == nil and tostring(e8b):find("geaendert", 1, true) ~= nil, e8b)
  local s8c, e8c = tls.verbindeAuto(ip, "10.0.0.10", 80, 4430, 5, { merken = false })
  ip.funknetz = nil
  T.check("Funknetz: ohne TLS-Port kein Rueckfall auf Klartext", s8c == nil, e8c)
  if s8c then s8c:schliessen() end
  local k8, i8k = tls.verbindeAuto(ip, "10.0.0.10", 80, 4430, 5, { merken = false })
  T.check("Gegenprobe ohne Funknetz: Rueckfall auf Klartext", k8 ~= nil and type(i8k) == "table" and i8k.tls == false,
    type(i8k) == "table" and tostring(i8k.rueckfall) or i8k)
  if k8 then k8:schliessen() end

  -- Mit CA gilt nur die CA (selbst unterschriebene Server werden abgelehnt)
  ausgabe("/Apps/tls_ca.lua", "init")
  T.check("CA angelegt", tls.caPub() ~= nil)
  local s9, e9 = tls.verbinde(ip, "tofu.test", 443, 15, nil, { tofu = true })
  T.check("Mit CA: selbst unterschriebener Server abgelehnt", s9 == nil and tostring(e9):find("CA", 1, true) ~= nil, e9)
  local a5, f5 = cttp.hole(ip, "tofu.test/")
  T.check("Mit CA: kein Rueckfall auf Klartext", a5 == nil, a5 and a5.adresse or f5)
  -- auch fuer einen Namen, der noch nie TLS hatte (nicht in tls_bekannt):
  -- ein TLS-Fehler (anders als "Port zu") fuehrt nie zu Klartext
  local frisch = not tls.bekannt("10.0.0.10")
  local k, ek = tls.verbindeAuto(ip, "10.0.0.10", 80, 443, 15, { modus = "klar" })
  T.check("Gegenprobe: Klartext-Port 80 ist offen", k ~= nil, ek)
  if k then k:schliessen() end
  local s10, e10 = tls.verbindeAuto(ip, "10.0.0.10", 80, 443, 15, { merken = false })
  T.check("Mit CA: TLS-Fehler fuehrt auch bei unbekanntem Namen nie zu Klartext", frisch and s10 == nil, e10)
  if s10 then s10:schliessen() end
  text = ausgabe("/Apps/tls_ca.lua", "tofu")
  T.check("tls_ca tofu meldet: CA vorhanden", text:find("CA vorhanden", 1, true) ~= nil, text)

  -- Merkliste: kaputte Zeilen werden ignoriert, Namen geprueft
  T.datei(tls.TOFU, "kaputt\n../x " .. string.rep("a", 64) .. "\nok.test " .. string.rep("b", 64) .. "\nkurz.test abc\n")
  local l = tls.tofuListe()
  local n = 0
  for _ in pairs(l) do n = n + 1 end
  T.check("Merkliste: nur gueltige Zeilen", n == 1 and l["ok.test"] == string.rep("b", 64), tofuDatei())
  local okN, eN = tls.tofuPruefen("boese\nname", string.rep("c", 64))
  T.check("Merkliste: Name mit Zeilenumbruch abgelehnt", okN == nil and tofuDatei():find("boese", 1, true) == nil, eN)
end

parallel.waitForAny(ip.netzSchleife, function() sp:lauf() end, function()
  ip.starte(function() T.lauf(test) end)
end)
