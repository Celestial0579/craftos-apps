-- office.lua - kleine Buero-Suite fuer CraftOS 1.9 (CC: Tweaked)
--
--   * Textverarbeitung: schreiben, suchen, Woerter zaehlen, drucken
--   * Tabellenkalkulation: Zahlen, Texte, Formeln (=A1+B2, =SUMME(A1:A9) ...),
--     Spaltenbreite, CSV-Export, drucken
--   * Dateien: oeffnen, umbenennen, loeschen
--
-- Laeuft auf normalen und erweiterten Computern (Farbe + Maus) und auf
-- Pocket Computern. Drucken geht mit einem angeschlossenen Drucker.
-- Dokumente liegen in /dokumente (.txt = Text, .tab = Tabelle).
--
-- Bedienung: F1, Strg (druecken und loslassen) oder Klick auf [Menue] oben
-- rechts oeffnet das Menue. Darin: Pfeile + Enter, Buchstabe oder Mausklick.
-- Direkt: Strg+S speichern, Strg+P drucken, Strg+F suchen (Text),
-- Strg+G gehe zu, Strg+Q beenden.

local ORDNER = "/dokumente"
local W, H = term.getSize()
local farbig = term.isColor()

local F = {
  hinter     = colors.black,
  text       = colors.white,
  leiste     = farbig and colors.blue or colors.gray,
  leisteText = colors.white,
  fuss       = farbig and colors.gray or colors.gray,
  fussText   = colors.white,
  auswahl    = farbig and colors.yellow or colors.white,
  auswahlTxt = colors.black,
  kopf       = colors.lightGray,
  kopfText   = colors.black,
  formel     = farbig and colors.cyan or colors.lightGray,
  fehler     = farbig and colors.red or colors.lightGray,
  taste      = farbig and colors.yellow or colors.white,
}

if not fs.exists(ORDNER) then fs.makeDir(ORDNER) end

-- ================= Bildschirm-Hilfen =================
local function farbe(vorne, hinten)
  term.setTextColor(vorne)
  term.setBackgroundColor(hinten)
end

local function schreibe(x, y, text, vorne, hinten)
  term.setCursorPos(x, y)
  if vorne then farbe(vorne, hinten or F.hinter) end
  term.write(text)
end

local function zeileFuellen(y, text, vorne, hinten)
  text = text or ""
  if #text < W then text = text .. string.rep(" ", W - #text) else text = text:sub(1, W) end
  schreibe(1, y, text, vorne, hinten)
end

-- Knopf oben rechts, der das Menue oeffnet
local MENUE_KNOPF = "[Menue]"
local function leiste(text, mitKnopf)
  zeileFuellen(1, " " .. text, F.leisteText, F.leiste)
  if mitKnopf then schreibe(W - #MENUE_KNOPF + 1, 1, MENUE_KNOPF, F.taste, F.leiste) end
end
local function istMenueKnopf(x, y) return y == 1 and x >= W - #MENUE_KNOPF + 1 end
local function fuss(text) zeileFuellen(H, " " .. text, F.fussText, F.fuss) end

local function warteTaste()
  while true do
    local e = os.pullEvent()
    if e == "key" or e == "mouse_click" then return end
  end
end

local function meldung(text)
  term.setCursorBlink(false)
  fuss(text .. "  (Taste)")
  warteTaste()
end

-- Eingabezeile unten. Gibt den Text zurueck oder nil bei leerer Eingabe.
local function eingabe(frage, vorgabe, zeile)
  zeile = zeile or H
  zeileFuellen(zeile, " " .. frage, F.fussText, F.fuss)
  term.setCursorPos(#frage + 3, zeile)
  farbe(F.fussText, F.fuss)
  term.setCursorBlink(true)
  local s = read(nil, nil, nil, vorgabe)
  term.setCursorBlink(false)
  if s == nil or s == "" then return nil end
  return s
end

local function jaNein(frage)
  fuss(frage .. " (j/n)")
  while true do
    local e, c = os.pullEvent()
    if e == "char" then
      c = c:lower()
      if c == "j" or c == "y" then return true end
      if c == "n" then return false end
    end
  end
end

-- Aufklappmenue oben rechts. optionen = { {"S", "Speichern", "Strg+S"}, ... }
-- Auswahl mit Pfeilen + Enter, mit dem Buchstaben oder per Mausklick.
-- Ruecktaste, Strg, F1 oder ein Klick daneben schliesst es.
-- Gibt den Buchstaben der Option zurueck oder nil.
local function menue(optionen)
  term.setCursorBlink(false)
  local breite = 0
  for _, o in ipairs(optionen) do
    breite = math.max(breite, #o[2] + #(o[3] or "") + 7)
  end
  breite = math.min(breite, W)
  local x0 = W - breite + 1
  local y0 = 2
  local anzahl = math.min(#optionen, H - 2)
  local wahl = 1

  local function zeichne()
    for i = 1, anzahl do
      local o = optionen[i]
      local rechts = o[3] or ""
      local links = " " .. o[1] .. "  " .. o[2]
      local luecke = math.max(1, breite - #links - #rechts - 1)
      local text = (links .. string.rep(" ", luecke) .. rechts .. " "):sub(1, breite)
      if i == wahl then
        schreibe(x0, y0 + i - 1, text, F.auswahlTxt, F.auswahl)
      else
        schreibe(x0, y0 + i - 1, text, F.kopfText, F.kopf)
        schreibe(x0 + 1, y0 + i - 1, o[1], F.leiste, F.kopf)   -- Buchstabe hervorheben
      end
    end
    fuss("Pfeile+Enter, Buchstabe oder Klick | Ruecktaste = zu")
  end

  while true do
    zeichne()
    local e, a, b, c = os.pullEvent()
    if e == "key" then
      if a == keys.up then wahl = (wahl - 2) % anzahl + 1
      elseif a == keys.down or a == keys.tab then wahl = wahl % anzahl + 1
      elseif a == keys.home then wahl = 1
      elseif a == keys["end"] then wahl = anzahl
      elseif a == keys.enter or a == keys.numPadEnter or a == keys.space then
        return optionen[wahl][1]
      elseif a == keys.backspace or a == keys.f1 or a == keys.leftCtrl
        or a == keys.rightCtrl then
        return nil
      end
      -- andere Tasten (Buchstaben) kommen gleich als "char"-Ereignis
    elseif e == "char" then
      for _, o in ipairs(optionen) do
        if o[1]:lower() == a:lower() then return o[1] end
      end
    elseif e == "mouse_click" then
      local i = c - y0 + 1
      if b >= x0 and i >= 1 and i <= anzahl then return optionen[i][1] end
      return nil
    elseif e == "mouse_scroll" then
      wahl = math.max(1, math.min(anzahl, wahl + a))
    end
  end
end

-- Auswahlliste in der Mitte. Gibt den Index zurueck oder nil.
local function auswahl(titel, eintraege, hinweis)
  local wahl, oben = 1, 0
  local sichtbar = H - 4
  while true do
    term.setCursorBlink(false)
    farbe(F.text, F.hinter); term.clear()
    leiste(titel)
    if wahl - oben > sichtbar then oben = wahl - sichtbar end
    if wahl <= oben then oben = wahl - 1 end
    for i = 1, sichtbar do
      local n = oben + i
      local e = eintraege[n]
      if e then
        local text = " " .. e .. " "
        if n == wahl then
          zeileFuellen(i + 2, "  " .. text, F.auswahlTxt, F.auswahl)
        else
          zeileFuellen(i + 2, "  " .. text, F.text, F.hinter)
        end
      end
    end
    fuss(hinweis or "Pfeile + Enter, Ruecktaste = zurueck")
    local e, a, b, c = os.pullEvent()
    if e == "key" then
      if a == keys.up then wahl = math.max(1, wahl - 1)
      elseif a == keys.down then wahl = math.min(#eintraege, wahl + 1)
      elseif a == keys.pageUp then wahl = math.max(1, wahl - sichtbar)
      elseif a == keys.pageDown then wahl = math.min(#eintraege, wahl + sichtbar)
      elseif a == keys.enter or a == keys.numPadEnter then return wahl
      elseif a == keys.backspace then return nil end
    elseif e == "char" and tonumber(a) then
      local n = tonumber(a)
      if n >= 1 and n <= #eintraege then return n end
    elseif e == "mouse_click" then
      local n = oben + c - 2
      if c >= 3 and eintraege[n] then return n end
    elseif e == "mouse_scroll" then
      wahl = math.max(1, math.min(#eintraege, wahl + a))
    end
  end
end

-- ================= Dateien =================
local function dateienMit(endung)
  local liste = {}
  for _, n in ipairs(fs.list(ORDNER)) do
    if not endung or n:sub(-#endung) == endung then liste[#liste + 1] = n end
  end
  table.sort(liste)
  return liste
end

-- Datei waehlen oder neu anlegen. Gibt den Pfad zurueck oder nil.
local function dateiWaehlen(endung, titel)
  local liste = dateienMit(endung)
  local eintraege = { "+ Neue Datei" }
  for _, n in ipairs(liste) do eintraege[#eintraege + 1] = n end
  local wahl = auswahl(titel, eintraege)
  if not wahl then return nil end
  if wahl == 1 then
    farbe(F.text, F.hinter)
    local name = eingabe("Name:")
    if not name then return nil end
    name = name:gsub("[^%w%-_ ]", "")
    if name == "" then return nil end
    if name:sub(-#endung) ~= endung then name = name .. endung end
    return fs.combine(ORDNER, name)
  end
  return fs.combine(ORDNER, liste[wahl - 1])
end

-- ================= Drucken =================
local function umbrechen(text, breite)
  local aus = {}
  if not text:find("%S") then return { "" } end
  local zeile = ""
  for wort in text:gmatch("%S+") do
    while #wort > breite do
      if zeile ~= "" then aus[#aus + 1] = zeile; zeile = "" end
      aus[#aus + 1] = wort:sub(1, breite)
      wort = wort:sub(breite + 1)
    end
    if zeile == "" then
      zeile = wort
    elseif #zeile + 1 + #wort <= breite then
      zeile = zeile .. " " .. wort
    else
      aus[#aus + 1] = zeile
      zeile = wort
    end
  end
  if zeile ~= "" then aus[#aus + 1] = zeile end
  return aus
end

-- zeilenFuer(breite) liefert die fertigen Druckzeilen fuer die Seitenbreite
local function drucken(titel, zeilenFuer)
  local drucker = peripheral.find("printer")
  if not drucker then meldung("Kein Drucker angeschlossen."); return end
  -- getPageSize geht erst, wenn eine Seite angefangen ist
  if not drucker.newPage() then
    meldung("Drucker: Papier oder Tinte fehlt.")
    return
  end
  local pw, ph = drucker.getPageSize()
  local zeilen = zeilenFuer(pw)
  local seiten = math.max(1, math.ceil(#zeilen / ph))
  fuss("Drucke " .. seiten .. " Seite(n) ...")
  for s = 1, seiten do
    if s > 1 and not drucker.newPage() then
      meldung("Drucker: Papier oder Tinte fehlt (Seite " .. s .. ").")
      return
    end
    drucker.setPageTitle(titel .. (seiten > 1 and (" " .. s .. "/" .. seiten) or ""))
    for i = 1, ph do
      local z = zeilen[(s - 1) * ph + i]
      if not z then break end
      drucker.setCursorPos(1, i)
      drucker.write(z:sub(1, pw))
    end
    if not drucker.endPage() then
      meldung("Ablage des Druckers ist voll.")
      return
    end
  end
  meldung("Gedruckt: " .. seiten .. " Seite(n).")
end

-- ================= Strg-Erkennung =================
-- Strg allein druecken+loslassen = Menue, Strg+Taste = Kuerzel
local function neueStrg()
  return { gedrueckt = false, benutzt = false }
end

local function istStrg(k) return k == keys.leftCtrl or k == keys.rightCtrl end

-- ================= Textverarbeitung =================
local function textEditor(pfad)
  local zeilen = {}
  if fs.exists(pfad) then
    local f = fs.open(pfad, "r")
    while true do
      local l = f.readLine()
      if not l then break end
      zeilen[#zeilen + 1] = l
    end
    f.close()
  end
  if #zeilen == 0 then zeilen = { "" } end
  local cx, cy, sx, sy = 1, 1, 0, 0
  local geaendert = false
  local name = fs.getName(pfad)
  local strg = neueStrg()
  local hoehe = H - 2

  local function woerter()
    local n = 0
    for _, l in ipairs(zeilen) do
      for _ in l:gmatch("%S+") do n = n + 1 end
    end
    return n
  end

  local function sichtbarMachen()
    if cy - sy > hoehe then sy = cy - hoehe end
    if cy <= sy then sy = cy - 1 end
    if cx - sx > W then sx = cx - W end
    if cx <= sx then sx = cx - 1 end
  end

  local function zeichne()
    sichtbarMachen()
    term.setCursorBlink(false)
    leiste("Text: " .. name .. (geaendert and " *" or ""), true)
    for i = 1, hoehe do
      local l = zeilen[sy + i]
      zeileFuellen(i + 1, l and l:sub(sx + 1, sx + W) or "", F.text, F.hinter)
    end
    fuss("Z " .. cy .. " S " .. cx .. " | " .. woerter() .. " Woerter | F1/Strg = Menue")
    farbe(F.text, F.hinter)
    term.setCursorPos(cx - sx, cy - sy + 1)
    term.setCursorBlink(true)
  end

  local function speichern()
    local f = fs.open(pfad, "w")
    for i, l in ipairs(zeilen) do
      f.write(l)
      if i < #zeilen then f.write("\n") end
    end
    f.close()
    geaendert = false
    meldung("Gespeichert: " .. pfad)
  end

  local function einfuegen(text)
    local l = zeilen[cy]
    zeilen[cy] = l:sub(1, cx - 1) .. text .. l:sub(cx)
    cx = cx + #text
    geaendert = true
  end

  local suchText
  local function suchen(neu)
    if neu or not suchText then
      suchText = eingabe("Suchen:", suchText)
      if not suchText then return end
    end
    local s = suchText:lower()
    for n = 0, #zeilen do
      local zy = (cy - 1 + n) % #zeilen + 1
      local ab = (n == 0) and cx + 1 or 1
      local fund = zeilen[zy]:lower():find(s, ab, true)
      if fund then cy, cx = zy, fund; return end
    end
    meldung("Nicht gefunden: " .. suchText)
  end

  local function druckzeilen(breite)
    local aus = {}
    for _, l in ipairs(zeilen) do
      for _, z in ipairs(umbrechen(l, breite)) do aus[#aus + 1] = z end
    end
    return aus
  end

  local function statistik()
    local zeichen = 0
    for _, l in ipairs(zeilen) do zeichen = zeichen + #l end
    meldung(#zeilen .. " Zeilen, " .. woerter() .. " Woerter, " .. zeichen .. " Zeichen")
  end

  -- true = Editor schliessen
  local function befehl(t)
    if t == "S" then speichern()
    elseif t == "P" then drucken(name, druckzeilen)
    elseif t == "F" then suchen(true)
    elseif t == "N" then suchen(false)
    elseif t == "G" then
      local n = tonumber(eingabe("Gehe zu Zeile:") or "")
      if n then cy = math.max(1, math.min(#zeilen, math.floor(n))); cx = 1 end
    elseif t == "W" then statistik()
    elseif t == "B" then
      if geaendert and jaNein("Aenderungen speichern?") then speichern() end
      return true
    end
    return false
  end

  local MENUE = {
    { "S", "Speichern", "Strg+S" }, { "P", "Drucken", "Strg+P" },
    { "F", "Suchen", "Strg+F" }, { "N", "Weitersuchen", "" },
    { "G", "Gehe zu Zeile", "Strg+G" }, { "W", "Woerter zaehlen", "" },
    { "B", "Beenden", "Strg+Q" },
  }
  local KUERZEL = { [keys.s] = "S", [keys.p] = "P", [keys.f] = "F", [keys.g] = "G",
                    [keys.q] = "B" }

  while true do
    zeichne()
    local e, a, b, c = os.pullEvent()
    if e == "char" and not strg.gedrueckt then
      einfuegen(a)
    elseif e == "paste" then
      einfuegen(a)
    elseif e == "key_up" and istStrg(a) then
      local oeffnen = strg.gedrueckt and not strg.benutzt
      strg.gedrueckt = false
      if oeffnen then
        local t = menue(MENUE)
        if t and befehl(t) then break end
      end
    elseif e == "key" then
      local l = zeilen[cy]
      if istStrg(a) then
        strg.gedrueckt, strg.benutzt = true, false
      elseif strg.gedrueckt then
        strg.benutzt = true
        if KUERZEL[a] and befehl(KUERZEL[a]) then break end
      elseif a == keys.f1 then
        local t = menue(MENUE)
        if t and befehl(t) then break end
      elseif a == keys.left then
        if cx > 1 then cx = cx - 1 elseif cy > 1 then cy = cy - 1; cx = #zeilen[cy] + 1 end
      elseif a == keys.right then
        if cx <= #l then cx = cx + 1 elseif cy < #zeilen then cy = cy + 1; cx = 1 end
      elseif a == keys.up then
        if cy > 1 then cy = cy - 1; cx = math.min(cx, #zeilen[cy] + 1) end
      elseif a == keys.down then
        if cy < #zeilen then cy = cy + 1; cx = math.min(cx, #zeilen[cy] + 1) end
      elseif a == keys.home then cx = 1
      elseif a == keys["end"] then cx = #l + 1
      elseif a == keys.pageUp then
        cy = math.max(1, cy - hoehe); cx = math.min(cx, #zeilen[cy] + 1)
      elseif a == keys.pageDown then
        cy = math.min(#zeilen, cy + hoehe); cx = math.min(cx, #zeilen[cy] + 1)
      elseif a == keys.enter or a == keys.numPadEnter then
        local einzug = l:match("^%s*")
        zeilen[cy] = l:sub(1, cx - 1)
        table.insert(zeilen, cy + 1, einzug .. l:sub(cx))
        cy = cy + 1; cx = #einzug + 1
        geaendert = true
      elseif a == keys.backspace then
        if cx > 1 then
          zeilen[cy] = l:sub(1, cx - 2) .. l:sub(cx); cx = cx - 1
        elseif cy > 1 then
          cx = #zeilen[cy - 1] + 1
          zeilen[cy - 1] = zeilen[cy - 1] .. l
          table.remove(zeilen, cy); cy = cy - 1
        end
        geaendert = true
      elseif a == keys.delete then
        if cx <= #l then
          zeilen[cy] = l:sub(1, cx - 1) .. l:sub(cx + 1)
        elseif cy < #zeilen then
          zeilen[cy] = l .. zeilen[cy + 1]
          table.remove(zeilen, cy + 1)
        end
        geaendert = true
      elseif a == keys.tab then
        einfuegen("  ")
      end
    elseif e == "mouse_click" and istMenueKnopf(b, c) then
      local t = menue(MENUE)
      if t and befehl(t) then break end
    elseif e == "mouse_click" then
      if c >= 2 and c <= H - 1 then
        cy = math.max(1, math.min(#zeilen, sy + c - 1))
        cx = math.max(1, math.min(#zeilen[cy] + 1, sx + b))
      end
    elseif e == "mouse_scroll" then
      sy = math.max(0, math.min(math.max(0, #zeilen - hoehe), sy + a * 3))
      cy = math.max(sy + 1, math.min(sy + hoehe, cy))
      cy = math.min(cy, #zeilen)
      cx = math.min(cx, #zeilen[cy] + 1)
    end
  end
  term.setCursorBlink(false)
end

-- ================= Tabellenkalkulation =================
local MAX_SPALTE, MAX_ZEILE = 26, 999
local STD_BREITE = 8

local function buchstabe(n) return string.char(64 + n) end
local function spalteNr(b) return b:byte() - 64 end

local function zahl(v)
  if type(v) == "number" then return v end
  return tonumber(v) or 0
end

-- Erzeugt eine Auswertefunktion wert("A1") fuer die aktuellen Zellen
local function auswerter(zellen)
  local cache, besuch = {}, {}
  local wert

  local function bereich(a, z1, b, z2)
    local t = {}
    for sp = math.min(spalteNr(a), spalteNr(b)), math.max(spalteNr(a), spalteNr(b)) do
      for z = math.min(z1, z2), math.max(z1, z2) do
        local v = wert(buchstabe(sp) .. z)
        if type(v) == "number" then t[#t + 1] = v end
      end
    end
    return t
  end

  local function flach(...)
    local t = {}
    for _, a in ipairs({ ... }) do
      if type(a) == "table" then
        for _, v in ipairs(a) do t[#t + 1] = v end
      elseif type(a) == "number" then
        t[#t + 1] = a
      end
    end
    return t
  end

  local env = {
    Z = function(ref) return zahl(wert(ref)) end,
    B = bereich,
    SUMME = function(...) local s = 0; for _, v in ipairs(flach(...)) do s = s + v end; return s end,
    MITTELWERT = function(...)
      local t = flach(...); if #t == 0 then return 0 end
      local s = 0; for _, v in ipairs(t) do s = s + v end; return s / #t
    end,
    MIN = function(...) local t = flach(...); return #t > 0 and math.min(table.unpack(t)) or 0 end,
    MAX = function(...) local t = flach(...); return #t > 0 and math.max(table.unpack(t)) or 0 end,
    ANZAHL = function(...) return #flach(...) end,
    RUNDEN = function(x, n) local m = 10 ^ (n or 0); return math.floor(x * m + 0.5) / m end,
    ABS = math.abs, WURZEL = math.sqrt, PI = math.pi,
    WENN = function(b, dann, sonst) if b then return dann end return sonst end,
  }

  wert = function(key)
    local c = cache[key]
    if c then return c[1] end
    local roh = zellen[key]
    local v
    if roh == nil or roh == "" then
      v = nil
    elseif roh:sub(1, 1) ~= "=" then
      v = tonumber((roh:gsub(",", "."))) or roh
    elseif besuch[key] then
      return "#ZYKLUS"
    else
      besuch[key] = true
      local ok, erg = pcall(function()
        local a = roh:sub(2):upper():gsub(";", ",")
        a = a:gsub("(%u)(%d+):(%u)(%d+)", 'B("%1",%2,"%3",%4)')
        a = a:gsub("%f[%w](%u)(%d+)%f[^%w]", 'Z("%1%2")')
        local f = load("return " .. a, "=formel", "t", env)
        if not f then error("Syntax") end
        return f()
      end)
      besuch[key] = nil
      if ok and type(erg) == "number" then
        v = (erg ~= erg or erg == math.huge or erg == -math.huge) and "#DIV/0" or erg
      elseif ok and type(erg) == "string" then v = erg
      elseif ok and type(erg) == "boolean" then v = erg and "WAHR" or "FALSCH"
      else v = "#FEHLER" end
    end
    cache[key] = { v }
    return v
  end
  return wert
end

local function zahlText(v)
  local s
  if v == math.floor(v) and math.abs(v) < 1e12 then s = string.format("%.0f", v)
  else s = string.format("%.2f", v) end
  return (s:gsub("%.", ","))
end

local function formatiere(v, breite)
  if v == nil then return string.rep(" ", breite) end
  local s, rechts
  if type(v) == "number" then
    s, rechts = zahlText(v), true
    if #s > breite then s = string.rep("#", breite) end
  else
    s = tostring(v):sub(1, breite)
  end
  if rechts then return string.rep(" ", breite - #s) .. s end
  return s .. string.rep(" ", breite - #s)
end

local function tabelle(pfad)
  local daten = { zellen = {}, breite = {} }
  if fs.exists(pfad) then
    local f = fs.open(pfad, "r")
    local t = textutils.unserialize(f.readAll() or "")
    f.close()
    if type(t) == "table" then
      daten.zellen = t.zellen or {}
      daten.breite = t.breite or {}
    end
  end
  local name = fs.getName(pfad)
  local sp, ze = 1, 1           -- ausgewaehlte Zelle
  local os_, oz = 0, 0          -- Verschiebung (Spalten, Zeilen)
  local geaendert = false
  local strg = neueStrg()
  local LABEL = 4
  local ERSTE = 4               -- erste Bildschirmzeile mit Daten
  local hoehe = H - ERSTE

  local function breiteVon(s) return daten.breite[s] or STD_BREITE end

  local function sichtbareSpalten()
    local liste, x = {}, LABEL + 1
    local s = os_ + 1
    while s <= MAX_SPALTE and x + breiteVon(s) - 1 <= W do
      liste[#liste + 1] = { s = s, x = x }
      x = x + breiteVon(s)
      s = s + 1
    end
    if #liste == 0 then liste[1] = { s = os_ + 1, x = LABEL + 1 } end
    return liste
  end

  local function sichtbarMachen()
    if ze - oz > hoehe then oz = ze - hoehe end
    if ze <= oz then oz = ze - 1 end
    if sp <= os_ then os_ = sp - 1 end
    while true do
      local liste = sichtbareSpalten()
      if sp <= liste[#liste].s then break end
      os_ = os_ + 1
    end
  end

  local function zeichne()
    sichtbarMachen()
    term.setCursorBlink(false)
    local wert = auswerter(daten.zellen)
    leiste("Tabelle: " .. name .. (geaendert and " *" or ""), true)
    local key = buchstabe(sp) .. ze
    zeileFuellen(2, " " .. key .. ": " .. (daten.zellen[key] or ""), F.formel, F.hinter)
    local spalten = sichtbareSpalten()
    zeileFuellen(3, "", F.kopfText, F.kopf)
    for _, s in ipairs(spalten) do
      local b = breiteVon(s.s)
      local t = buchstabe(s.s)
      local links = math.floor((b - 1) / 2)
      schreibe(s.x, 3, (string.rep(" ", links) .. t .. string.rep(" ", b)):sub(1, b),
        F.kopfText, sp == s.s and F.auswahl or F.kopf)
    end
    for i = 1, hoehe do
      local z = oz + i
      local y = ERSTE + i - 1
      zeileFuellen(y, "", F.text, F.hinter)
      schreibe(1, y, formatiere(z, LABEL - 1) .. " ", F.kopfText, ze == z and F.auswahl or F.kopf)
      for _, s in ipairs(spalten) do
        local k = buchstabe(s.s) .. z
        local v = wert(k)
        local vorne = F.text
        if type(v) == "string" and v:sub(1, 1) == "#" then vorne = F.fehler end
        local hinten = F.hinter
        if s.s == sp and z == ze then vorne, hinten = F.auswahlTxt, F.auswahl end
        schreibe(s.x, y, formatiere(v, breiteVon(s.s)), vorne, hinten)
      end
    end
    fuss("Enter = bearbeiten | Entf = leeren | F1/Strg = Menue")
  end

  local function speichern()
    local f = fs.open(pfad, "w")
    f.write(textutils.serialize({ zellen = daten.zellen, breite = daten.breite }))
    f.close()
    geaendert = false
    meldung("Gespeichert: " .. pfad)
  end

  local function bearbeite(vorgabe)
    local key = buchstabe(sp) .. ze
    local s = eingabe(key .. ":", vorgabe or daten.zellen[key], 2)
    if s ~= nil then
      daten.zellen[key] = s
      geaendert = true
    elseif vorgabe == nil and daten.zellen[key] then
      -- leere Eingabe bei vorhandenem Inhalt: nichts aendern
    end
    if ze < MAX_ZEILE then ze = ze + 1 end
  end

  local function benutzterBereich()
    local ms, mz = 0, 0
    for k in pairs(daten.zellen) do
      local b, z = k:match("^(%u)(%d+)$")
      if b then
        ms = math.max(ms, spalteNr(b)); mz = math.max(mz, tonumber(z))
      end
    end
    return ms, mz
  end

  local function druckzeilen(breite)
    local wert = auswerter(daten.zellen)
    local ms, mz = benutzterBereich()
    local aus = {}
    local s = 1
    while s <= ms do
      -- so viele Spalten, wie auf die Seite passen
      local gruppe, x = {}, LABEL
      while s <= ms and x + math.min(breiteVon(s), breite - LABEL) <= breite do
        local b = math.min(breiteVon(s), breite - LABEL)
        gruppe[#gruppe + 1] = { s = s, b = b }
        x = x + b
        s = s + 1
      end
      local kopf = string.rep(" ", LABEL)
      for _, g in ipairs(gruppe) do kopf = kopf .. formatiere(buchstabe(g.s), g.b) end
      aus[#aus + 1] = kopf
      for z = 1, mz do
        local zeile = formatiere(z, LABEL - 1) .. " "
        for _, g in ipairs(gruppe) do zeile = zeile .. formatiere(wert(buchstabe(g.s) .. z), g.b) end
        aus[#aus + 1] = zeile
      end
      aus[#aus + 1] = ""
    end
    if #aus == 0 then aus[1] = "(leer)" end
    return aus
  end

  local function csvExport()
    local wert = auswerter(daten.zellen)
    local ms, mz = benutzterBereich()
    local ziel = pfad:gsub("%.tab$", "") .. ".csv"
    local f = fs.open(ziel, "w")
    for z = 1, mz do
      local teile = {}
      for s = 1, ms do
        local v = wert(buchstabe(s) .. z)
        if v == nil then teile[s] = ""
        elseif type(v) == "number" then teile[s] = zahlText(v)
        else teile[s] = '"' .. tostring(v):gsub('"', '""') .. '"' end
      end
      f.writeLine(table.concat(teile, ";"))
    end
    f.close()
    meldung("Exportiert: " .. ziel)
  end

  local function befehl(t)
    if t == "S" then speichern()
    elseif t == "P" then drucken(name, druckzeilen)
    elseif t == "C" then csvExport()
    elseif t == "R" then
      local n = tonumber(eingabe("Breite Spalte " .. buchstabe(sp) .. ":", tostring(breiteVon(sp))) or "")
      if n then daten.breite[sp] = math.max(3, math.min(W - LABEL, math.floor(n))); geaendert = true end
    elseif t == "G" then
      local ziel = (eingabe("Gehe zu Zelle (z. B. C12):") or ""):upper()
      local b, z = ziel:match("^(%u)(%d+)$")
      if b and spalteNr(b) <= MAX_SPALTE then sp, ze = spalteNr(b), math.min(MAX_ZEILE, tonumber(z)) end
    elseif t == "H" then
      meldung("Formeln: =A1+B2*2  =SUMME(A1:A9)  MITTELWERT MIN MAX ANZAHL RUNDEN(x;2) WENN(A1>5;1;0)")
    elseif t == "B" then
      if geaendert and jaNein("Aenderungen speichern?") then speichern() end
      return true
    end
    return false
  end

  local MENUE = {
    { "S", "Speichern", "Strg+S" }, { "P", "Drucken", "Strg+P" },
    { "C", "Als CSV exportieren", "" }, { "R", "Spaltenbreite", "" },
    { "G", "Gehe zu Zelle", "Strg+G" }, { "H", "Formel-Hilfe", "" },
    { "B", "Beenden", "Strg+Q" },
  }
  local KUERZEL = { [keys.s] = "S", [keys.p] = "P", [keys.g] = "G", [keys.q] = "B" }

  while true do
    zeichne()
    local e, a, b, c = os.pullEvent()
    if e == "char" and not strg.gedrueckt then
      bearbeite(a)
    elseif e == "paste" then
      bearbeite(a)
    elseif e == "key_up" and istStrg(a) then
      local oeffnen = strg.gedrueckt and not strg.benutzt
      strg.gedrueckt = false
      if oeffnen then
        local t = menue(MENUE)
        if t and befehl(t) then break end
      end
    elseif e == "key" then
      if istStrg(a) then
        strg.gedrueckt, strg.benutzt = true, false
      elseif strg.gedrueckt then
        strg.benutzt = true
        if KUERZEL[a] and befehl(KUERZEL[a]) then break end
      elseif a == keys.f1 then
        local t = menue(MENUE)
        if t and befehl(t) then break end
      elseif a == keys.left then sp = math.max(1, sp - 1)
      elseif a == keys.right or a == keys.tab then sp = math.min(MAX_SPALTE, sp + 1)
      elseif a == keys.up then ze = math.max(1, ze - 1)
      elseif a == keys.down then ze = math.min(MAX_ZEILE, ze + 1)
      elseif a == keys.pageUp then ze = math.max(1, ze - hoehe)
      elseif a == keys.pageDown then ze = math.min(MAX_ZEILE, ze + hoehe)
      elseif a == keys.home then sp = 1
      elseif a == keys.enter or a == keys.numPadEnter or a == keys.f2 then
        bearbeite(nil)
      elseif a == keys.delete or a == keys.backspace then
        local key = buchstabe(sp) .. ze
        if daten.zellen[key] then daten.zellen[key] = nil; geaendert = true end
      end
    elseif e == "mouse_click" and istMenueKnopf(b, c) then
      local t = menue(MENUE)
      if t and befehl(t) then break end
    elseif e == "mouse_click" then
      if c >= ERSTE and b > LABEL then
        for _, s in ipairs(sichtbareSpalten()) do
          if b >= s.x and b < s.x + breiteVon(s.s) then sp = s.s end
        end
        ze = math.min(MAX_ZEILE, oz + c - ERSTE + 1)
      end
    elseif e == "mouse_scroll" then
      oz = math.max(0, math.min(MAX_ZEILE - hoehe, oz + a * 3))
      ze = math.max(oz + 1, math.min(oz + hoehe, ze))
    end
  end
  term.setCursorBlink(false)
end

-- ================= Dateiverwaltung =================
local function dateiVerwaltung()
  while true do
    local liste = dateienMit(nil)
    if #liste == 0 then meldung("Noch keine Dokumente in " .. ORDNER); return end
    local wahl = auswahl("Dateien in " .. ORDNER, liste)
    if not wahl then return end
    local datei = fs.combine(ORDNER, liste[wahl])
    local was = auswahl(liste[wahl], { "Oeffnen", "Umbenennen", "Loeschen", "Zurueck" })
    if was == 1 then
      if datei:sub(-4) == ".tab" then tabelle(datei) else textEditor(datei) end
    elseif was == 2 then
      farbe(F.text, F.hinter)
      local neu = eingabe("Neuer Name:", liste[wahl])
      if neu then
        neu = neu:gsub("[^%w%-_%. ]", "")
        local ziel = fs.combine(ORDNER, neu)
        if fs.exists(ziel) then meldung("Name gibt es schon.") else fs.move(datei, ziel) end
      end
    elseif was == 3 then
      if jaNein(liste[wahl] .. " wirklich loeschen?") then fs.delete(datei) end
    end
  end
end

-- ================= Hauptmenue =================
local function hauptmenue()
  while true do
    local wahl = auswahl("Office fuer CraftOS", {
      "Textverarbeitung", "Tabellenkalkulation", "Dateien", "Beenden",
    }, "Pfeile + Enter oder Ziffer")
    if wahl == 1 then
      local p = dateiWaehlen(".txt", "Text oeffnen")
      if p then textEditor(p) end
    elseif wahl == 2 then
      local p = dateiWaehlen(".tab", "Tabelle oeffnen")
      if p then tabelle(p) end
    elseif wahl == 3 then
      dateiVerwaltung()
    elseif wahl == 4 or wahl == nil then
      return
    end
  end
end

local ok, fehler = pcall(hauptmenue)
farbe(colors.white, colors.black)
term.clear()
term.setCursorPos(1, 1)
term.setCursorBlink(false)
if not ok then printError("Office-Fehler: " .. tostring(fehler)) end
