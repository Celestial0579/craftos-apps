-- Auswahlliste des Updaters, ohne Netz: GitHub ist nachgebildet und liefert
-- den Repo-Stand aus /quelle aus. Geprueft werden der erste Start ueber
-- install (51x19), update liste auf Pocket-Groesse (26x20), eine Turtle ohne
-- Farbe (39x13), sehr kleine Fenster, update leise und Strg+T. Dazu: install
-- <paket> und update installiere/entferne/test auf einem neuen Geraet zeigen
-- keine Liste, ein Tippfehler aendert nichts, update liste text gibt nur aus.
-- Tastatur und Maus kommen per os.queueEvent, geprueft wird der Fensterinhalt.
local T = require("t")

local REPO = "Celestial0579/craftos-apps"
local SHA = string.rep("ab", 20)
local QUELLE = "/quelle"
local API = "https://api.github.com/repos/" .. REPO
local RAW = "https://raw.githubusercontent.com/" .. REPO .. "/"
local ABGLEICH = "Update " .. SHA:sub(1, 7)   -- Schlusszeile nach dem Abgleich

local function lies(pfad)
  if not fs.exists(pfad) or fs.isDir(pfad) then return nil end
  local f = fs.open(pfad, "r")
  local t = f.readAll()
  f.close()
  return t
end

-- ---------- nachgebildetes GitHub ----------
-- Stand per commits/<zweig> oder git/ref/heads/<zweig>, Baum, Rohdateien
local function antwort(text)
  return { readAll = function() return text end, close = function() end,
           getResponseCode = function() return 200 end }
end

local function baum()
  local t = {}
  local function sammle(dir, vor)
    for _, name in ipairs(fs.list(dir)) do
      local p = fs.combine(dir, name)
      if fs.isDir(p) then sammle(p, vor .. name .. "/")
      else t[#t + 1] = { path = vor .. name, type = "blob", sha = "blob-" .. vor .. name } end
    end
  end
  sammle(QUELLE, "")
  return t
end

local downloads = 0   -- geladene Dateien ausser pakete.lua
local falschesHttp = {
  get = function(url)
    if type(url) == "table" then url = url.url end
    if url == API .. "/commits/main" then
      return antwort(textutils.serializeJSON({ sha = SHA }))
    elseif url == API .. "/git/ref/heads/main" then
      return antwort(textutils.serializeJSON({ ref = "refs/heads/main", object = { sha = SHA, type = "commit" } }))
    elseif url == API .. "/git/trees/" .. SHA .. "?recursive=1" then
      return antwort(textutils.serializeJSON({ tree = baum() }))
    elseif url:sub(1, #RAW) == RAW then
      local pfad = url:sub(#RAW + 1):match("^[^/]+/([^?]+)")
      local text = pfad and lies(fs.combine(QUELLE, pfad))
      if text then
        if pfad ~= "pakete.lua" then downloads = downloads + 1 end
        return antwort(text)
      end
    end
    return nil, "Not Found"
  end,
}

-- ---------- Pakete, wie der Updater sie sieht ----------
local pakete, namen, N

local function vorschlag(geraet)
  local t = {}
  for _, n in ipairs(namen) do
    local g = pakete[n].geraet
    if g == geraet or (geraet == "erweitert" and g == "computer") then t[n] = true end
  end
  return t
end

local function menge(liste)
  local m = {}
  for _, n in ipairs(liste or {}) do m[n] = true end
  return m
end

local function gleicheMenge(a, b)
  if type(a) ~= "table" or type(b) ~= "table" or #a ~= #b then return false end
  local m = menge(a)
  for _, x in ipairs(b) do if not m[x] then return false end end
  return true
end

local function alsText(t) return type(t) == "table" and table.concat(t, ",") or tostring(t) end

local function gespeichert()
  local t = lies("/Apps/.update_pakete")
  return t and textutils.unserialize(t)
end

-- Neues Geraet: /Apps leer, auf Wunsch nur mit dem Updater (wie nach wget)
local function neuesGeraet(mitUpdater)
  for _, n in ipairs(fs.list("/Apps")) do fs.delete(fs.combine("/Apps", n)) end
  if mitUpdater then fs.copy(fs.combine(QUELLE, "update.lua"), "/Apps/update.lua") end
end

local function vergessen()   -- Auswahl und Stand weg: naechster Start fragt neu
  fs.delete("/Apps/.update_pakete")
  fs.delete("/Apps/.update_stand")
end

-- In /Apps liegen genau die .lua-Dateien der gewaehlten Pakete samt Abhaengigkeiten
local function pruefeDateien(name, auswahl)
  local gewollt, gesehen = {}, {}
  local function nimm(p)
    if gesehen[p] or not pakete[p] then return end
    gesehen[p] = true
    for _, d in ipairs(pakete[p].dateien or {}) do gewollt[d] = true end
    for _, b in ipairs(pakete[p].braucht or {}) do nimm(b) end
  end
  nimm("basis")
  for _, p in ipairs(auswahl) do nimm(p) end
  local falsch = {}
  for _, e in ipairs(baum()) do
    if e.path:match("%.lua$") and fs.exists(fs.combine("/Apps", e.path)) ~= (gewollt[e.path] == true) then
      falsch[#falsch + 1] = e.path
    end
  end
  T.check(name, #falsch == 0, table.concat(falsch, ", "))
end

-- ---------- Fenster, Zeit, Eingaben ----------
-- Unsichtbares Fenster; ohne Farbe meldet es isColor() = false
local function fenster(w, h, farbig)
  local eltern = term.current()
  if not farbig then
    local p = {}
    for k, v in pairs(eltern) do p[k] = v end
    p.isColor = function() return false end
    p.isColour = p.isColor
    eltern = p
  end
  return window.create(eltern, 1, 1, w, h, false)
end

local function warte(s)
  local t = os.startTimer(s or 0.05)
  repeat local e, a = os.pullEventRaw() until e == "timer" and a == t
end

local function warteBis(fn, s)
  for _ = 1, math.floor((s or 10) / 0.05) do
    if fn() then return true end
    warte(0.05)
  end
  return fn() and true or false
end

local function taste(k, anzahl)
  for _ = 1, anzahl or 1 do os.queueEvent("key", k, false) end
  warte()
end

-- wie im Spiel: Taste und Zeichen
local function leertaste() os.queueEvent("key", keys.space, false); os.queueEvent("char", " "); warte() end
local function tasteA() os.queueEvent("key", keys.a, false); os.queueEvent("char", "a"); warte() end

local function rad(richtung, anzahl)
  for _ = 1, anzahl or 1 do os.queueEvent("mouse_scroll", richtung, 2, 5) end
  warte()
end

local function klick(x, y)
  os.queueEvent("mouse_click", 1, x, y)
  os.queueEvent("mouse_up", 1, x, y)
  warte()
end

-- Programm im Fenster starten; fahrer() bedient es nebenher.
-- Rueckgabe: Ergebnis von shell.run, nil wenn es nicht von selbst endete
local function lauf(win, fahrer, programm, ...)
  local args = table.pack(...)
  local ergebnis
  local alt = term.redirect(win)
  local ok, err = pcall(parallel.waitForAny, function()
    ergebnis = shell.run(programm, table.unpack(args, 1, args.n))
  end, function()
    fahrer()
    warte(20)
  end)
  term.redirect(alt)
  if not ok then error(err, 0) end
  return ergebnis
end

-- ---------- Bildschirm lesen ----------
local function text(win, y) return (win.getLine(y)) end

local function bildText(win)
  local _, h = win.getSize()
  local t = {}
  for y = 1, h do
    local z = text(win, y):gsub("%s+$", "")
    if z ~= "" then t[#t + 1] = z end
  end
  return table.concat(t, " | ")
end

-- Listenzeile: Name, angekreuzt, Cursorzeile (heller Hintergrund); nil sonst
local function eintrag(win, y)
  local t, _, hinten = win.getLine(y)
  local x, name = t:match("^%[([x ])%] (%S+)")
  if not x then return nil end
  return name, x == "x", hinten:sub(1, 1) ~= "f"
end

-- Zeilen y0.. zeigen namen[erster..] der Reihe nach, angekreuzt wie soll
-- (nil = nicht pruefen), Cursor auf namen[cursor]
local function ausschnitt(win, y0, zeilen, erster, soll, cursor)
  local fehler = {}
  for r = 0, zeilen - 1 do
    local name, x, cur = eintrag(win, y0 + r)
    local i = erster + r
    if name ~= namen[i] then
      fehler[#fehler + 1] = "Zeile " .. (y0 + r) .. ": " .. tostring(name) .. " statt " .. tostring(namen[i])
    elseif name and soll and x ~= (soll[name] == true) then
      fehler[#fehler + 1] = name .. (x and " angekreuzt" or " nicht angekreuzt")
    elseif name and cur ~= (i == cursor) then
      fehler[#fehler + 1] = name .. (cur and " hat" or " ohne") .. " Cursor"
    end
  end
  return #fehler == 0, table.concat(fehler, "; ")
end

-- Bildlaufleiste in der rechten Spalte: Lage des Schiebers (0 = oben),
-- seine Laenge, Bahnfelder, zusammenhaengend?
local function leiste(win, y0, zeilen, farbig)
  local w = win.getSize()
  local lage, laenge, bahn, letzte = nil, 0, 0, nil
  for r = 0, zeilen - 1 do
    local t, _, hinten = win.getLine(y0 + r)
    local z, h = t:sub(w, w), hinten:sub(w, w)
    if h == (farbig and "8" or "0") then
      lage = lage or r
      laenge, letzte = laenge + 1, r
    elseif (farbig and h == "7") or (not farbig and h == "f" and z == "|") then
      bahn = bahn + 1
    end
  end
  return lage, laenge, bahn, lage ~= nil and letzte - lage + 1 == laenge
end

local function pruefeLeiste(name, win, y0, zeilen, farbig, unten)
  local lage, laenge, bahn, ganz = leiste(win, y0, zeilen, farbig)
  local ok = lage ~= nil and ganz and laenge + bahn == zeilen
    and math.abs(laenge - zeilen * zeilen / N) <= 1
    and (unten and lage + laenge == zeilen or (not unten and lage == 0))
  T.check(name, ok, "Lage " .. tostring(lage) .. ", Laenge " .. laenge .. ", Bahn " .. bahn)
end

-- Nach der Liste: keine Listenzeilen mehr, ueberall schwarzer Hintergrund
local function sauber(win)
  local _, h = win.getSize()
  for y = 1, h do
    local t, _, hinten = win.getLine(y)
    if t:match("^%[[x ]%] ") or hinten:find("[^f]") then return false, "Zeile " .. y .. ": " .. t end
  end
  return true
end

-- Ausgabe von "update liste text": je Paket eine Zeile "[x] name - text",
-- angekreuzt wie soll, dazu die Hinweiszeile (Fenster breit genug, kein Umbruch)
local function textListe(win, soll)
  local _, h = win.getSize()
  local da = {}
  for y = 1, h do da[(text(win, y):gsub("%s+$", ""))] = true end
  local fehlt = {}
  for _, n in ipairs(namen) do
    local z = ((soll[n] and "[x] " or "[ ] ") .. n .. " - " .. (pakete[n].text or "")):gsub("%s+$", "")
    if not da[z] then fehlt[#fehlt + 1] = z end
  end
  if not da["Dazunehmen: update installiere <paket>, entfernen: update entferne <paket>"] then
    fehlt[#fehlt + 1] = "Hinweiszeile fehlt"
  end
  return #fehlt == 0, table.concat(fehlt, "; ")
end

local function nurSchwarzWeiss(win)
  local _, h = win.getSize()
  for y = 1, h do
    local _, vorne, hinten = win.getLine(y)
    if (vorne .. hinten):find("[^0f]") then return false, "Zeile " .. y end
  end
  return true
end

-- Bildschirm ins Protokoll: > = Cursorzeile, # = Schieber, | = Bahn
local function zeige(win, titel, y0, zeilen, farbig)
  T.log(titel)
  local w, h = win.getSize()
  for y = 1, h do
    local t, _, hinten = win.getLine(y)
    local vor = " "
    if y >= y0 and y < y0 + zeilen then
      local hl = hinten:sub(w, w)
      if hl == (farbig and "8" or "0") then t = t:sub(1, w - 1) .. "#"
      elseif farbig and hl == "7" then t = t:sub(1, w - 1) .. "|" end
      if hinten:sub(1, 1) ~= "f" then vor = ">" end
    end
    T.log(vor .. t .. "|")
  end
end

-- ---------- Faelle ----------
-- 1) Neues Geraet, install, erweiterter Computer 51x19 mit Maus
local function ersterStart()
  neuesGeraet(false)
  local W, H, Z = 51, 19, 17
  local win = fenster(W, H, true)
  local vor = vorschlag("erweitert")
  local unten = N - Z + 1
  local erg = lauf(win, function()
    T.check("51x19: Auswahl erscheint nach install", warteBis(function()
      return text(win, 1):find("Welche Pakete braucht dieser Computer?", 1, true) ~= nil
    end), text(win, 1))
    zeige(win, "Bildschirm 51x19 nach install:", 2, Z, true)
    T.check("51x19: Fusszeile mit Tastenhilfe",
      text(win, H):find("Leertaste=an/aus  A=alle/keine  Enter=installieren", 1, true) ~= nil, text(win, H))
    T.check("51x19: eine Zeile je Paket, Vorschlag angekreuzt, Cursor oben", ausschnitt(win, 2, Z, 1, vor, 1))
    pruefeLeiste("51x19: Leiste oben, Laenge nach sichtbarem Anteil", win, 2, Z, true, false)

    taste(keys.down, 3)
    T.check("Pfeil runter", ausschnitt(win, 2, Z, 1, vor, 4))
    taste(keys.up)
    T.check("Pfeil hoch", ausschnitt(win, 2, Z, 1, vor, 3))
    taste(keys["end"])
    T.check("Ende: letztes Paket unten", ausschnitt(win, 2, Z, unten, vor, N))
    pruefeLeiste("Ende: Leiste unten", win, 2, Z, true, true)
    taste(keys.home)
    T.check("Pos1: erstes Paket", ausschnitt(win, 2, Z, 1, vor, 1))
    pruefeLeiste("Pos1: Leiste oben", win, 2, Z, true, false)
    taste(keys.pageDown, 2)
    local ziel = math.min(N, 1 + 2 * (Z - 1))
    T.check("Bild runter", ausschnitt(win, 2, Z, math.max(1, ziel - Z + 1), vor, ziel))
    taste(keys.pageUp)
    T.check("Bild hoch", ausschnitt(win, 2, Z, math.max(1, ziel - Z + 1), vor, math.max(1, ziel - Z + 1)))

    taste(keys.home)
    rad(1, 2)
    T.check("Mausrad runter: Liste rollt, Cursor bleibt im Bild", ausschnitt(win, 2, Z, 3, vor, 3))
    rad(-1, 5)
    T.check("Mausrad hoch", ausschnitt(win, 2, Z, 1, vor, 3))

    local soll = {}
    for n in pairs(vor) do soll[n] = true end
    soll[namen[3]] = not soll[namen[3]]
    leertaste()
    T.check("Leertaste schaltet um", ausschnitt(win, 2, Z, 1, soll, 3))
    tasteA()
    T.check("A: alle angekreuzt", ausschnitt(win, 2, Z, 1, menge(namen), 3))
    tasteA()
    T.check("A noch einmal: keins angekreuzt", ausschnitt(win, 2, Z, 1, {}, 3))

    klick(10, 2)
    klick(10, 3)
    soll = { [namen[1]] = true, [namen[2]] = true }
    T.check("Klick auf Zeilen schaltet um, Cursor folgt", ausschnitt(win, 2, Z, 1, soll, 2))
    klick(W, 2 + Z - 1)
    T.check("Klick unten auf die Leiste: Ende der Liste", ausschnitt(win, 2, Z, unten, soll, unten))
    pruefeLeiste("Klick auf die Leiste: Schieber unten", win, 2, Z, true, true)
    os.queueEvent("mouse_click", 1, W, 2)
    warte()
    T.check("Klick oben auf die Leiste: Anfang der Liste", ausschnitt(win, 2, Z, 1, soll, unten))
    os.queueEvent("mouse_drag", 1, W, 9)
    os.queueEvent("mouse_drag", 1, W, 2 + Z + 3)   -- ueber die Leiste hinaus
    os.queueEvent("mouse_up", 1, W, 2 + Z + 3)
    warte()
    T.check("Ziehen an der Leiste rollt mit, schaltet nichts um", ausschnitt(win, 2, Z, unten, soll, unten))

    taste(keys["end"])
    leertaste()
    soll[namen[N]] = true
    T.check("Ende + Leertaste", ausschnitt(win, 2, Z, unten, soll, N))
    taste(keys.enter)
  end, fs.combine(QUELLE, "install.lua"))

  local erwartet = { namen[1], namen[2], namen[N] }
  T.check("51x19: install endet nach Enter", erg == true, tostring(erg))
  T.check("51x19: Auswahl gespeichert", gleicheMenge(gespeichert(), erwartet), alsText(gespeichert()))
  pruefeDateien("51x19: genau die gewaehlten Pakete geladen", erwartet)
  T.check("51x19: Bildschirm nach Enter sauber", sauber(win))
  local bt = bildText(win)
  T.check("51x19: danach Abgleich wie bisher", bt:find(ABGLEICH, 1, true) ~= nil
    and bt:find("Kuenftig reicht ueberall", 1, true) ~= nil, bt)
  return erwartet
end

-- 2) update liste auf Pocket-Groesse 26x20: abwaehlen per Klick, Enter speichert
local function listeAendern(vorher)
  local W, H, Z = 26, 20, 17
  local win = fenster(W, H, true)
  local erwartet = {}
  for _, n in ipairs(vorher) do if n ~= namen[1] then erwartet[#erwartet + 1] = n end end
  local erg = lauf(win, function()
    T.check("26x20: update liste zeigt die Liste", warteBis(function()
      return text(win, 1):find("Pakete ([x] = installiert)", 1, true) ~= nil
    end), text(win, 1))
    zeige(win, "Bildschirm 26x20 bei update liste:", 2, Z, true)
    T.check("26x20: Fusszeile umgebrochen", text(win, H - 1):find("Leer=an/aus A=alle", 1, true) ~= nil
      and text(win, H):find("Enter=uebernehmen", 1, true) ~= nil, text(win, H - 1) .. " / " .. text(win, H))
    T.check("26x20: eine Zeile je Paket, [x] = installiert", ausschnitt(win, 2, Z, 1, menge(vorher), 1))
    pruefeLeiste("26x20: Bildlaufleiste", win, 2, Z, true, false)
    klick(5, 2)
    T.check("26x20: Klick waehlt ab", ausschnitt(win, 2, Z, 1, menge(erwartet), 1))
    taste(keys.enter)
  end, "/Apps/update.lua", "liste")
  T.check("26x20: update liste endet nach Enter", erg == true, tostring(erg))
  T.check("26x20: Aenderung gespeichert", gleicheMenge(gespeichert(), erwartet), alsText(gespeichert()))
  pruefeDateien("26x20: abgewaehltes Paket entfernt", erwartet)
  T.check("26x20: Bildschirm sauber", sauber(win))
  T.check("26x20: danach Abgleich", bildText(win):find(ABGLEICH, 1, true) ~= nil,
    bildText(win))
  return erwartet
end

-- 3) update liste, nur ansehen: Enter ohne Aenderung laedt nichts
local function listeAnsehen(vorher)
  local win = fenster(51, 19, true)
  win.setCursorBlink(true)   -- blinkt vorher: nach der Liste wieder blinkend
  local d0 = downloads
  local erg = lauf(win, function()
    warteBis(function() return text(win, 1):find("Pakete ([x] = installiert)", 1, true) ~= nil end)
    taste(keys.enter)
  end, "/Apps/update.lua", "liste")
  T.check("update liste ohne Aenderung: kein Abgleich", erg == true and downloads == d0
    and bildText(win):find("Keine Aenderung.", 1, true) ~= nil, bildText(win))
  T.check("update liste ohne Aenderung: Auswahl bleibt", gleicheMenge(gespeichert(), vorher), alsText(gespeichert()))
  T.check("update liste: Cursor blinkt danach wie vorher", win.getCursorBlink() == true)
end

-- 3b) update liste text: nur ausgeben, angekreuzt wie gespeichert, ohne Eingabe
local function listeAlsText(vorher)
  local win = fenster(200, 60, true)
  local d0 = downloads
  local erg = lauf(win, function() end, "/Apps/update.lua", "liste", "text")
  local ok, fehlt = textListe(win, menge(vorher))
  T.check("update liste text: wartet nicht, [x] = gespeicherte Auswahl", erg == true and ok,
    tostring(erg) .. " " .. fehlt)
  T.check("update liste text: nichts geladen, Auswahl bleibt", downloads == d0
    and gleicheMenge(gespeichert(), vorher), alsText(gespeichert()))
end

-- 4) Turtle 39x13 ohne Farbe, nur Tastatur
local function turtleOhneFarbe()
  neuesGeraet(true)
  local W, H, Z = 39, 13, 11
  local win = fenster(W, H, false)
  local soll = vorschlag("turtle")
  _G.turtle = {}
  local erg = lauf(win, function()
    T.check("39x13: Frage fuer die Turtle", warteBis(function()
      return text(win, 1):find("Welche Pakete braucht diese Turtle?", 1, true) ~= nil
    end), text(win, 1))
    zeige(win, "Bildschirm 39x13 (Turtle, ohne Farbe):", 2, Z, false)
    T.check("39x13: kurze Tastenhilfe", text(win, H):find("Leer=an/aus A=alle Enter=installieren", 1, true) ~= nil,
      text(win, H))
    T.check("39x13: Turtle-Pakete vorgeschlagen", ausschnitt(win, 2, Z, 1, soll, 1))
    T.check("39x13: nur Schwarz und Weiss", nurSchwarzWeiss(win))
    T.check("39x13: Cursorzeile invertiert", select(3, win.getLine(2)):sub(1, 1) == "0")
    pruefeLeiste("39x13: Leiste aus Zeichen", win, 2, Z, false, false)
    taste(keys.down)
    leertaste()
    soll[namen[2]] = not soll[namen[2]]
    taste(keys["end"])
    leertaste()
    soll[namen[N]] = not soll[namen[N]]
    T.check("39x13: Tastatur reicht", ausschnitt(win, 2, Z, N - Z + 1, soll, N))
    pruefeLeiste("39x13: Leiste unten", win, 2, Z, false, true)
    T.check("39x13: weiter nur Schwarz und Weiss", nurSchwarzWeiss(win))
    taste(keys.enter)
  end, "/Apps/update.lua")
  _G.turtle = nil
  local erwartet = {}
  for _, n in ipairs(namen) do if soll[n] then erwartet[#erwartet + 1] = n end end
  T.check("39x13: Auswahl gespeichert", erg == true and gleicheMenge(gespeichert(), erwartet), alsText(gespeichert()))
  pruefeDateien("39x13: genau die gewaehlten Pakete geladen", erwartet)
  T.check("39x13: Bildschirm sauber", sauber(win))
end

-- 5) update leise beim ersten Start: keine Liste, kein Warten
local function leise()
  vergessen()
  local win = fenster(51, 19, true)
  local erg = lauf(win, function() end, "/Apps/update.lua", "leise")
  T.check("update leise wartet auf keine Eingabe", erg == true, bildText(win))
  T.check("update leise: keine Liste, leere Auswahl", gleicheMenge(gespeichert(), {})
    and bildText(win):find("Welche Pakete", 1, true) == nil, alsText(gespeichert()))
end

-- 5b) Neues Geraet mit Befehl: install <paket>, update installiere/entferne/test
-- fragen nicht, warten auf nichts und beginnen mit leerer Auswahl
local function ohneListe()
  local function keineListe(name, win, erg)
    local bt = bildText(win)
    T.check(name .. ": keine Liste, kein Warten", erg == true and sauber(win)
      and bt:find("Welche Pakete", 1, true) == nil, tostring(erg) .. ": " .. bt)
  end

  -- install <paket>: Updater holen, genau dieses Paket samt Abhaengigkeiten
  local p = namen[1]
  for _, n in ipairs(namen) do
    if pakete[n].braucht and #pakete[n].braucht > 0 then p = n; break end
  end
  neuesGeraet(false)
  local win = fenster(51, 19, true)
  local erg = lauf(win, function() end, fs.combine(QUELLE, "install.lua"), p)
  keineListe("install " .. p, win, erg)
  T.check("install " .. p .. ": Auswahl = " .. p, gleicheMenge(gespeichert(), { p }), alsText(gespeichert()))
  pruefeDateien("install " .. p .. ": Paket samt Abhaengigkeiten geladen", { p })

  -- update installiere a b
  neuesGeraet(true)
  win = fenster(51, 19, true)
  erg = lauf(win, function() end, "/Apps/update.lua", "installiere", namen[N], namen[1])
  keineListe("update installiere", win, erg)
  T.check("update installiere: Auswahl = genannte Pakete", gleicheMenge(gespeichert(), { namen[1], namen[N] }),
    alsText(gespeichert()))
  pruefeDateien("update installiere: genau diese Pakete geladen", { namen[1], namen[N] })

  -- update entferne a: leere Auswahl, nur die Basis
  neuesGeraet(true)
  win = fenster(51, 19, true)
  erg = lauf(win, function() end, "/Apps/update.lua", "entferne", namen[1])
  keineListe("update entferne", win, erg)
  T.check("update entferne: leere Auswahl", gleicheMenge(gespeichert(), {}), alsText(gespeichert()))
  pruefeDateien("update entferne: nur die Basis", {})

  -- Tippfehler, liste text und test auf neuem Geraet: nichts geladen, nichts
  -- gemerkt; danach fragt update ohne Befehl noch wie beim ersten Start
  neuesGeraet(true)
  local d0 = downloads
  local function nichtsGemerkt(name)
    T.check(name .. ": nichts geladen, nichts gespeichert", downloads == d0 and gespeichert() == nil
      and not fs.exists("/Apps/.update_stand"), (downloads - d0) .. " geladen, Auswahl " .. alsText(gespeichert()))
  end

  win = fenster(51, 19, true)
  erg = lauf(win, function() end, "/Apps/update.lua", "instaliere", namen[1])
  keineListe("Tippfehler instaliere", win, erg)
  T.check("Tippfehler: Unbekannter Befehl", bildText(win):find("Unbekannter Befehl: instaliere", 1, true) ~= nil,
    bildText(win))
  nichtsGemerkt("Tippfehler")

  -- update version aktuell: beim Updater mit Git-Spiegel ein Befehl (Stand
  -- merken, ohne Auswahl noch kein Abgleich), hier sonst unbekannt
  win = fenster(51, 19, true)
  erg = lauf(win, function() end, "/Apps/update.lua", "version", "aktuell")
  keineListe("update version aktuell", win, erg)
  nichtsGemerkt("update version aktuell")

  win = fenster(200, 60, true)
  erg = lauf(win, function() end, "/Apps/update.lua", "liste", "text")
  local ok, fehlt = textListe(win, {})
  T.check("update liste text auf neuem Geraet: wartet nicht, kein Paket angekreuzt", erg == true and ok,
    tostring(erg) .. " " .. fehlt)
  nichtsGemerkt("update liste text")

  -- update test zeigt nur an (hohes Fenster: ganze Ausgabe)
  win = fenster(51, 60, true)
  erg = lauf(win, function() end, "/Apps/update.lua", "test")
  keineListe("update test", win, erg)
  nichtsGemerkt("update test")
  -- Wortlaut je nach Updater-Stand ("Stand im Repo: abc..." oder "Stand abc... von GitHub")
  local bt = bildText(win)
  T.check("update test: zeigt Stand und Pakete", bt:find(SHA:sub(1, 7), 1, true) ~= nil
    and bt:find("Pakete:", 1, true) ~= nil and bt:find("neu:", 1, true) ~= nil, bt)

  -- danach fragt update ohne Befehl wie beim ersten Start
  win = fenster(51, 19, true)
  local listen = 0
  erg = lauf(win, function()
    if warteBis(function() return text(win, 1):find("Welche Pakete braucht dieser Computer?", 1, true) ~= nil end) then
      listen = listen + 1
      taste(keys.enter)
    end
  end, "/Apps/update.lua")
  local vor, soll = vorschlag("erweitert"), {}
  for _, n in ipairs(namen) do if vor[n] then soll[#soll + 1] = n end end
  T.check("danach fragt update noch wie beim ersten Start", erg == true and listen == 1
    and gleicheMenge(gespeichert(), soll), listen .. " Listen, " .. alsText(gespeichert()))
  pruefeDateien("nach update test: Vorschlag geladen", soll)
end

-- 6) Strg+T in der Liste: nichts gespeichert, Bildschirm sauber
local function abbruch()
  vergessen()
  local win = fenster(51, 19, true)
  local erg = lauf(win, function()
    warteBis(function() return text(win, 1):find("Welche Pakete", 1, true) ~= nil end)
    os.queueEvent("terminate")
    warte()
  end, "/Apps/update.lua")
  T.check("Strg+T bricht ab, speichert nichts", erg == false and gespeichert() == nil, tostring(erg))
  T.check("Strg+T: Bildschirm sauber", sauber(win))
end

-- 7) update liste beim ersten Start: nur eine Liste, danach gleich Abgleich
local function listeBeimErstenStart()
  vergessen()
  local win = fenster(51, 19, true)
  local listen = 0
  local erg = lauf(win, function()
    for _ = 1, 2 do
      if warteBis(function() return text(win, 1):find("Pakete", 1, true) ~= nil and eintrag(win, 2) ~= nil end, 3) then
        listen = listen + 1
        taste(keys.enter)
      end
    end
  end, "/Apps/update.lua", "liste")
  T.check("update liste beim ersten Start: eine Liste, dann Abgleich", erg == true and listen == 1
    and bildText(win):find(ABGLEICH, 1, true) ~= nil, listen .. " Listen: " .. bildText(win))
end

-- 8) Fenstergroesse aendert sich bei offener Liste: Cursor bleibt sichtbar
local function groesseAendern()
  vergessen()
  local win = fenster(51, 19, true)
  local erg = lauf(win, function()
    warteBis(function() return text(win, 1):find("Welche Pakete", 1, true) ~= nil end)
    taste(keys["end"])
    win.reposition(1, 1, 39, 13)
    os.queueEvent("term_resize")
    warte()
    T.check("Groesse 51x19 -> 39x13: Cursor bleibt sichtbar", ausschnitt(win, 2, 11, N - 10, nil, N))
    T.check("Groesse 51x19 -> 39x13: kurze Tastenhilfe", text(win, 13):find("Leer=an/aus", 1, true) == 1, text(win, 13))
    taste(keys.enter)
  end, "/Apps/update.lua")
  T.check("Groesse aendern: endet nach Enter", erg == true, tostring(erg))
end

-- 9) Sehr kleine Fenster: bedienbar, kein Absturz
local function kleineFenster()
  for _, g in ipairs({ { 20, 6, true }, { 12, 4, false }, { 8, 3, true }, { 5, 2, false }, { 1, 1, true } }) do
    local w, h = g[1], g[2]
    vergessen()
    local win = fenster(w, h, g[3])
    local erg = lauf(win, function()
      warte(0.2)
      taste(keys.down)
      taste(keys.pageDown)
      rad(1, 3)
      klick(w, h)
      klick(1, 1)
      os.queueEvent("mouse_drag", 1, w, h + 5)
      leertaste()
      tasteA()
      taste(keys["end"])
      taste(keys.home)
      taste(keys.enter)
    end, "/Apps/update.lua")
    T.check(w .. "x" .. h .. ": laeuft ohne Absturz", erg == true and type(gespeichert()) == "table", bildText(win))
  end
end

T.lauf(function()
  fs.copy("/Apps", QUELLE)
  pakete = dofile(fs.combine(QUELLE, "pakete.lua"))
  namen = {}
  for n, p in pairs(pakete) do if not p.intern then namen[#namen + 1] = n end end
  table.sort(namen)
  N = #namen
  T.check("Paketliste laenger als 17 Zeilen (sonst gibt es nichts zu rollen)", N > 17, N)

  local echtesHttp = http
  _G.http = falschesHttp
  local ok, err = pcall(function()
    local auswahl = ersterStart()
    auswahl = listeAendern(auswahl)
    listeAnsehen(auswahl)
    listeAlsText(auswahl)
    turtleOhneFarbe()
    leise()
    ohneListe()
    abbruch()
    listeBeimErstenStart()
    groesseAendern()
    kleineFenster()
  end)
  _G.http = echtesHttp
  _G.turtle = nil
  if not ok then error(err, 0) end
end)
