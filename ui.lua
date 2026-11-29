-- ui.lua - gemeinsame Bildschirm-Bausteine (CraftOS 1.9)
-- Benutzt von browser und mail:  local ui = require("ui")

local U = {}

U.farbig = term.isColor()
U.W, U.H = term.getSize()

local function f(farbe, grau) if U.farbig then return farbe end return grau end

U.F = {
  hinter     = colors.black,
  text       = colors.white,
  leiste     = f(colors.blue, colors.gray),
  leisteText = colors.white,
  fuss       = colors.gray,
  fussText   = colors.white,
  auswahl    = f(colors.yellow, colors.white),
  auswahlTxt = colors.black,
  taste      = f(colors.yellow, colors.white),
  link       = f(colors.lightBlue, colors.lightGray),
  feld       = colors.lightGray,
  feldText   = colors.black,
  fehler     = f(colors.red, colors.lightGray),
  grau       = colors.lightGray,
}
local F = U.F

function U.groesse() U.W, U.H = term.getSize(); return U.W, U.H end

function U.farbe(vorne, hinten)
  term.setTextColor(vorne)
  term.setBackgroundColor(hinten)
end

function U.schreibe(x, y, text, vorne, hinten)
  term.setCursorPos(x, y)
  if vorne then U.farbe(vorne, hinten or F.hinter) end
  term.write(text)
end

function U.zeile(y, text, vorne, hinten)
  text = text or ""
  if #text < U.W then text = text .. string.rep(" ", U.W - #text) else text = text:sub(1, U.W) end
  U.schreibe(1, y, text, vorne, hinten)
end

function U.leiste(text) U.zeile(1, " " .. text, F.leisteText, F.leiste) end
function U.fuss(text) U.zeile(U.H, " " .. text, F.fussText, F.fuss) end

function U.leeren()
  U.farbe(F.text, F.hinter)
  term.clear()
end

function U.warteTaste()
  while true do
    local e = os.pullEvent()
    if e == "key" or e == "mouse_click" then return end
  end
end

function U.meldung(text)
  term.setCursorBlink(false)
  U.fuss(text .. "  (Taste)")
  U.warteTaste()
end

-- Eingabe in einer Zeile. ersatz = "*" fuer Passwoerter.
function U.eingabe(frage, vorgabe, zeile, ersatz)
  zeile = zeile or U.H
  U.zeile(zeile, " " .. frage, F.fussText, F.fuss)
  term.setCursorPos(#frage + 3, zeile)
  U.farbe(F.fussText, F.fuss)
  term.setCursorBlink(true)
  local s = read(ersatz, nil, nil, vorgabe)
  term.setCursorBlink(false)
  if s == nil or s == "" then return nil end
  return s
end

function U.jaNein(frage)
  U.fuss(frage .. " (j/n)")
  while true do
    local e, c = os.pullEvent()
    if e == "char" then
      c = c:lower()
      if c == "j" or c == "y" then return true end
      if c == "n" then return false end
    end
  end
end

-- Menue in der Fusszeile. optionen = { {"S", "Senden"}, ... }
function U.fussMenue(optionen)
  term.setCursorBlink(false)
  U.zeile(U.H, "", F.fussText, F.fuss)
  local x, bereiche = 2, {}
  for _, o in ipairs(optionen) do
    if x + #o[2] + 1 > U.W then break end
    U.schreibe(x, U.H, o[2]:sub(1, 1), F.taste, F.fuss)
    U.schreibe(x + 1, U.H, o[2]:sub(2), F.fussText, F.fuss)
    bereiche[#bereiche + 1] = { von = x, bis = x + #o[2] - 1, taste = o[1] }
    x = x + #o[2] + 2
  end
  while true do
    local e, a, b, c = os.pullEvent()
    if e == "char" then
      for _, o in ipairs(optionen) do
        if o[1]:lower() == a:lower() then return o[1] end
      end
    elseif e == "key" then
      if a ~= keys.leftCtrl and a ~= keys.rightCtrl then return nil end
    elseif e == "mouse_click" then
      if c == U.H then
        for _, br in ipairs(bereiche) do
          if b >= br.von and b <= br.bis then return br.taste end
        end
      end
      return nil
    end
  end
end

-- Auswahlliste. Gibt den Index zurueck oder nil (Ruecktaste).
-- extra = Tabelle Zeichen -> Rueckgabewert fuer Schnelltasten (z. B. {n="neu"})
function U.auswahl(titel, eintraege, hinweis, extra, start)
  local wahl, oben = start or 1, 0
  while true do
    local sichtbar = U.H - 3
    term.setCursorBlink(false)
    U.leeren()
    U.leiste(titel)
    if #eintraege == 0 then
      U.schreibe(3, 3, "(leer)", F.grau, F.hinter)
    end
    wahl = math.max(1, math.min(wahl, #eintraege))
    if wahl - oben > sichtbar then oben = wahl - sichtbar end
    if wahl <= oben then oben = wahl - 1 end
    for i = 1, sichtbar do
      local n = oben + i
      local e = eintraege[n]
      if e then
        if n == wahl then U.zeile(i + 1, " " .. e, F.auswahlTxt, F.auswahl)
        else U.zeile(i + 1, " " .. e, F.text, F.hinter) end
      end
    end
    U.fuss(hinweis or "Pfeile + Enter, Ruecktaste = zurueck")
    local e, a, b, c = os.pullEvent()
    if e == "key" then
      if a == keys.up then wahl = wahl - 1
      elseif a == keys.down then wahl = wahl + 1
      elseif a == keys.pageUp then wahl = wahl - sichtbar
      elseif a == keys.pageDown then wahl = wahl + sichtbar
      elseif (a == keys.enter or a == keys.numPadEnter) and #eintraege > 0 then return wahl
      elseif a == keys.backspace then return nil end
    elseif e == "char" and extra and extra[a:lower()] then
      return extra[a:lower()], wahl
    elseif e == "mouse_click" then
      local n = oben + c - 1
      if c >= 2 and c < U.H and eintraege[n] then return n end
    elseif e == "mouse_scroll" then
      wahl = wahl + a
    elseif e == "auswahl_neu" then
      return "neu_laden", wahl
    end
  end
end

-- Zeilenumbruch an Wortgrenzen
function U.umbrechen(text, breite)
  local aus = {}
  if not text:find("%S") then return { "" } end
  local zeile = ""
  for wort in text:gmatch("%S+") do
    while #wort > breite do
      if zeile ~= "" then aus[#aus + 1] = zeile; zeile = "" end
      aus[#aus + 1] = wort:sub(1, breite)
      wort = wort:sub(breite + 1)
    end
    if zeile == "" then zeile = wort
    elseif #zeile + 1 + #wort <= breite then zeile = zeile .. " " .. wort
    else aus[#aus + 1] = zeile; zeile = wort end
  end
  if zeile ~= "" then aus[#aus + 1] = zeile end
  return aus
end

-- Text mit Scrollen anzeigen. kopf = Zeilen oben (fest), zeilen = Inhalt.
-- optionen fuer das Strg-Menue; gibt den gewaehlten Buchstaben zurueck.
function U.anzeigen(titel, kopf, zeilen, optionen)
  local oben = 0
  local strg = false
  while true do
    local start = 2 + #kopf
    local hoehe = U.H - start
    U.leeren()
    U.leiste(titel)
    for i, k in ipairs(kopf) do U.zeile(1 + i, k, F.grau, F.hinter) end
    for i = 1, hoehe do
      local z = zeilen[oben + i]
      if z then U.schreibe(1, start + i - 1, z, F.text, F.hinter) end
    end
    U.fuss("Pfeile = blaettern | Strg = Menue")
    local e, a = os.pullEvent()
    if e == "key" then
      if a == keys.up then oben = math.max(0, oben - 1)
      elseif a == keys.down then oben = math.min(math.max(0, #zeilen - hoehe), oben + 1)
      elseif a == keys.pageUp then oben = math.max(0, oben - hoehe)
      elseif a == keys.pageDown then oben = math.min(math.max(0, #zeilen - hoehe), oben + hoehe)
      elseif a == keys.backspace then return nil
      elseif a == keys.leftCtrl or a == keys.rightCtrl then strg = true end
    elseif e == "key_up" and (a == keys.leftCtrl or a == keys.rightCtrl) and strg then
      strg = false
      local t = U.fussMenue(optionen)
      if t then return t end
    elseif e == "mouse_scroll" then
      oben = math.max(0, math.min(math.max(0, #zeilen - hoehe), oben + a))
    end
  end
end

-- Mehrzeiliges Textfeld. Gibt die Zeilen zurueck, oder nil bei Abbruch.
-- Strg oeffnet das Menue: Fertig / Abbrechen.
function U.textfeld(titel, kopf, zeilen)
  zeilen = zeilen or { "" }
  if #zeilen == 0 then zeilen = { "" } end
  local cx, cy, sx, sy = 1, 1, 0, 0
  local strg, benutzt = false, false
  while true do
    local start = 2 + #kopf
    local hoehe = U.H - start
    if cy - sy > hoehe then sy = cy - hoehe end
    if cy <= sy then sy = cy - 1 end
    if cx - sx > U.W then sx = cx - U.W end
    if cx <= sx then sx = cx - 1 end
    term.setCursorBlink(false)
    U.leiste(titel)
    for i, k in ipairs(kopf) do U.zeile(1 + i, k, F.grau, F.hinter) end
    for i = 1, hoehe do
      local l = zeilen[sy + i]
      U.zeile(start + i - 1, l and l:sub(sx + 1, sx + U.W) or "", F.text, F.hinter)
    end
    U.fuss("Strg = Fertig/Abbrechen | Z " .. cy)
    U.farbe(F.text, F.hinter)
    term.setCursorPos(cx - sx, cy - sy + start - 1)
    term.setCursorBlink(true)
    local e, a = os.pullEvent()
    local l = zeilen[cy]
    if (e == "char" and not strg) or e == "paste" then
      zeilen[cy] = l:sub(1, cx - 1) .. a .. l:sub(cx)
      cx = cx + #a
    elseif e == "key_up" and (a == keys.leftCtrl or a == keys.rightCtrl) then
      local menue = strg and not benutzt
      strg = false
      if menue then
        local t = U.fussMenue({ { "F", "Fertig" }, { "A", "Abbrechen" } })
        if t == "F" then term.setCursorBlink(false); return zeilen end
        if t == "A" then term.setCursorBlink(false); return nil end
      end
    elseif e == "key" then
      if a == keys.leftCtrl or a == keys.rightCtrl then strg, benutzt = true, false
      elseif strg then benutzt = true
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
      elseif a == keys.enter or a == keys.numPadEnter then
        zeilen[cy] = l:sub(1, cx - 1)
        table.insert(zeilen, cy + 1, l:sub(cx))
        cy, cx = cy + 1, 1
      elseif a == keys.backspace then
        if cx > 1 then zeilen[cy] = l:sub(1, cx - 2) .. l:sub(cx); cx = cx - 1
        elseif cy > 1 then
          cx = #zeilen[cy - 1] + 1
          zeilen[cy - 1] = zeilen[cy - 1] .. l
          table.remove(zeilen, cy); cy = cy - 1
        end
      elseif a == keys.delete then
        if cx <= #l then zeilen[cy] = l:sub(1, cx - 1) .. l:sub(cx + 1)
        elseif cy < #zeilen then zeilen[cy] = l .. zeilen[cy + 1]; table.remove(zeilen, cy + 1) end
      end
    end
  end
end

return U
