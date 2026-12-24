-- browser.lua - Webbrowser fuer das CraftOS-Netz (CTTP ueber TCP-Port 80)
--
--   browser [adresse]       z. B.  browser shop.mc/gaestebuch
--
-- Verschluesselung (CTTPS, Port 443): Der Browser laedt Seiten verschluesselt,
-- wenn der Server es kann. Mit /etc/tls_ca.pub prueft er das Zertifikat gegen
-- die CA, ohne CA merkt er sich den Server-Schluessel beim ersten Besuch
-- (TOFU, siehe tls.lua) und zeigt dann oben auf der Seite den Fingerabdruck.
-- Die Adresszeile zeigt cttps://, sonst cttp://.
--   cttps://name/pfad   nur verschluesselt
--   cttp://name/pfad    Klartext (ausser der Name hatte schon einmal TLS)
--
-- Bedienung:
--   Tab / Pfeil runter+hoch   naechster/voriger Link bzw. Feld
--   Enter                     Link oeffnen / Feld ausfuellen / Knopf druecken
--   Bild auf/ab, Mausrad      blaettern
--   Ruecktaste                zurueck
--   Strg                      Menue: Adresse, Zurueck, Neu laden, Lesezeichen ...
--   Maus: Links/Felder anklicken, Adresszeile anklicken
-- Braucht ipstack.lua und ui.lua im selben Ordner.

local ip = require("ipstack")
local ui = require("ui")
local cttp = require("cttp")
local F = ui.F
local args = { ... }

local LESEZEICHEN = "/.browser_lesezeichen"
local START = "start"

local FARBEN = {
  weiss = colors.white, orange = colors.orange, magenta = colors.magenta,
  hellblau = colors.lightBlue, gelb = colors.yellow, hellgruen = colors.lime,
  rosa = colors.pink, grau = colors.gray, hellgrau = colors.lightGray, cyan = colors.cyan,
  lila = colors.purple, blau = colors.blue, braun = colors.brown, gruen = colors.green,
  rot = colors.red, schwarz = colors.black,
}
local function farbe(name)
  local c = FARBEN[name]
  if not c then return nil end
  if ui.farbig then return c end
  if c == colors.black or c == colors.gray or c == colors.lightGray then return c end
  return colors.white
end

-- ================= Lesezeichen =================
local function ladeLesezeichen()
  if not fs.exists(LESEZEICHEN) then return {} end
  local f = fs.open(LESEZEICHEN, "r"); local t = textutils.unserialize(f.readAll() or ""); f.close()
  return type(t) == "table" and t or {}
end

local function speichereLesezeichen(t)
  local f = fs.open(LESEZEICHEN, "w"); f.write(textutils.serialize(t)); f.close()
end

local function startseite()
  local s = {
    "@titel Startseite",
    "# CraftOS-Browser",
    "Gib oben eine Adresse ein (Strg, dann A), z. B. {gelb}shop.mc{} oder {gelb}10.0.0.20/hilfe{}.",
    "",
    "## Lesezeichen",
  }
  local tls = cttp.tls()
  if tls and tls.caPub() then
    table.insert(s, 4, "{grau}Verschluesselung: an (cttps), Seiten ohne TLS zeigen cttp://{}")
  elseif tls then
    table.insert(s, 4, "{grau}Verschluesselung: an ohne CA - Server-Schluessel werden beim ersten Besuch gemerkt (tls_ca tofu){}")
  end
  local lz = ladeLesezeichen()
  if #lz == 0 then s[#s + 1] = "{grau}Noch keine - Strg, dann M merkt die aktuelle Seite.{}" end
  for _, a in ipairs(lz) do s[#s + 1] = "* [" .. a .. "](" .. a .. ")" end
  s[#s + 1] = ""
  s[#s + 1] = "{grau}Eigene IP: " .. tostring(ip.meineIp()) .. "  DNS: " .. tostring(ip.cfg.dns or "-") .. "{}"
  return table.concat(s, "\n")
end

-- ================= Laden =================
-- Holt eine Seite (Verbindungsaufbau, TLS und gehaltene Verbindungen: cttp.lua).
-- Gibt die Antwort zurueck oder nil, fehler.
local function hole(ziel, methode, felder)
  return cttp.hole(ip, ziel, { methode = methode, felder = felder, sekunden = 20 })
end

-- ================= Seitenaufbau =================
local function segmente(text, grund)
  local aus, f, pos = {}, grund, 1
  while pos <= #text do
    local a1, e1, ltext, lziel = text:find("%[([^%]]*)%]%(([^%)]*)%)", pos)
    local a2, e2, fname = text:find("{(%a*)}", pos)
    local a = math.min(a1 or math.huge, a2 or math.huge)
    if a == math.huge then aus[#aus + 1] = { text = text:sub(pos), farbe = f }; break end
    if a > pos then aus[#aus + 1] = { text = text:sub(pos, a - 1), farbe = f } end
    if a == a1 then
      aus[#aus + 1] = { text = ltext, farbe = F.link, link = lziel }
      pos = e1 + 1
    else
      f = (fname == "" and grund) or farbe(fname) or grund
      pos = e2 + 1
    end
  end
  return aus
end

local function aufbauen(quelle, typ, breite)
  local zeilen, elemente, titel = {}, {}, nil
  local akt, x = {}, 1
  local function neueZeile() zeilen[#zeilen + 1] = akt; akt = {}; x = 1 end
  local function setze(text, vorne, el, hinten)
    akt[#akt + 1] = { x = x, text = text, farbe = vorne, hinter = hinten, el = el }
    if el then
      local b = elemente[el].bereiche
      b[#b + 1] = { zeile = #zeilen + 1, x1 = x, x2 = x + #text - 1 }
    end
    x = x + #text
  end
  local function neuesElement(e)
    e.bereiche = {}
    elemente[#elemente + 1] = e
    return #elemente
  end
  local function fliess(segs, einzug)
    local links = 1 + einzug
    if x < links then x = links end
    local leerOffen = false
    for _, seg in ipairs(segs) do
      if seg.link and not seg.el then seg.el = neuesElement({ typ = "link", ziel = seg.link }) end
      for leer, wort in seg.text:gmatch("(%s*)(%S+)") do
        local platz = (x > links and (#leer > 0 or leerOffen)) and 1 or 0
        leerOffen = false
        if x + platz + #wort - 1 > breite and x > links then neueZeile(); x = links; platz = 0 end
        while #wort > breite - einzug do
          if x > links then neueZeile(); x = links end
          setze(wort:sub(1, breite - einzug), seg.farbe, seg.el)
          wort = wort:sub(breite - einzug + 1)
          neueZeile(); x = links
        end
        if platz == 1 then setze(" ", seg.farbe) end
        if #wort > 0 then setze(wort, seg.farbe, seg.el) end
      end
      if seg.text:match("%s$") then leerOffen = true end
    end
    neueZeile()
  end

  if typ ~= "ccml" then
    for z in (quelle .. "\n"):gmatch("([^\n]*)\n") do fliess({ { text = z, farbe = F.text } }, 0) end
    return zeilen, elemente, titel
  end

  for z in (quelle .. "\n"):gmatch("([^\n]*)\n") do
    z = z:gsub("\r$", "")
    local t
    if z:match("^@titel%s") then
      titel = z:sub(8)
    elseif z:match("^##%s") then
      fliess(segmente(z:sub(4), farbe("orange")), 0)
    elseif z:match("^#%s") then
      fliess(segmente(z:sub(3), farbe("gelb")), 0)
    elseif z:match("^%*%s") then
      setze("- ", F.grau)
      fliess(segmente(z:sub(3), F.text), 2)
    elseif z:match("^>%s") then
      setze("| ", F.grau)
      fliess(segmente(z:sub(3), F.grau), 2)
    elseif z:match("^%-%-%-") then
      setze(string.rep("-", breite), F.grau)
      neueZeile()
    elseif z:match("^%?feld%s") or z:match("^%?passwort%s") then
      local art, name, text = z:match("^%?(%a+)%s+(%S+)%s*(.*)$")
      if name then
        local el = neuesElement({ typ = "feld", name = name, passwort = (art == "passwort") })
        if text ~= "" then setze(text .. ": ", F.text) end
        local w = math.min(20, breite - x + 1)
        if w < 8 then neueZeile(); w = math.min(20, breite) end
        setze(string.rep(" ", w), F.feldText, el, F.feld)
        neueZeile()
      end
    elseif z:match("^%?knopf%s") then
      local ziel, text = z:match("^%?knopf%s+(%S+)%s*(.*)$")
      if ziel then
        local el = neuesElement({ typ = "knopf", ziel = ziel })
        setze("[ " .. (text ~= "" and text or "Senden") .. " ]", F.auswahlTxt, el, F.feld)
        neueZeile()
      end
    elseif z == "" then
      neueZeile()
    else
      t = segmente(z, F.text)
      fliess(t, 0)
    end
  end
  return zeilen, elemente, titel
end

-- ================= Browser =================
local function browser()
  local W, H = ui.groesse()
  local adresse = START
  local basis = nil           -- Ziel der aktuellen Seite (fuer relative Links)
  local verlauf = {}
  local zeilen, elemente, titel = {}, {}, nil
  local werte = {}            -- Formularfelder
  local oben, aktiv = 0, 0
  local quelle, typ = "", "ccml"
  local hoehe = H - 2

  local function zeige()
    term.setCursorBlink(false)
    ui.zeile(1, " " .. adresse, F.leisteText, F.leiste)
    for i = 1, hoehe do
      local y = i + 1
      ui.zeile(y, "", F.text, F.hinter)
      local z = zeilen[oben + i]
      if z then
        for _, c in ipairs(z) do
          local text, vorne, hinten = c.text, c.farbe or F.text, c.hinter or F.hinter
          local e = c.el and elemente[c.el]
          if e and e.typ == "feld" then
            local v = werte[e.name] or ""
            if e.passwort then v = string.rep("*", #v) end
            text = (v .. string.rep(" ", #c.text)):sub(1, #c.text)
          end
          if c.el and c.el == aktiv then vorne, hinten = F.auswahlTxt, F.auswahl end
          if c.x <= W then ui.schreibe(c.x, y, text:sub(1, W - c.x + 1), vorne, hinten) end
        end
      end
    end
    ui.fuss((titel or "") .. " | Tab, Enter, Strg = Menue")
  end

  local function zeigeElement()
    local e = elemente[aktiv]
    if not e or not e.bereiche[1] then return end
    local z = e.bereiche[1].zeile
    if z <= oben then oben = z - 1 end
    if z > oben + hoehe then oben = z - hoehe end
  end

  local function neuAufbauen()
    zeilen, elemente, titel = aufbauen(quelle, typ, W)
    aktiv = 0
  end

  local function oeffne(ziel, methode, felder, ohneVerlauf)
    if ziel == START or ziel == "" then
      if not ohneVerlauf and adresse ~= START then verlauf[#verlauf + 1] = adresse end
      adresse, basis, quelle, typ = START, nil, startseite(), "ccml"
      werte, oben = {}, 0
      neuAufbauen()
      return
    end
    local z, zerr = cttp.zerlege(ziel, basis)
    if not z then ui.meldung(zerr or "Ungueltige Adresse."); return end
    local anzeige = cttp.adresse(z)
    ui.fuss("Lade " .. anzeige .. " ...")
    local a, fehler = hole(z, methode or "GET", felder)
    local t, inhalt
    if not ohneVerlauf then verlauf[#verlauf + 1] = adresse end
    if a then
      t, inhalt = a.typ, a.inhalt
      adresse, basis = a.adresse, a.ziel
      if a.tofu == "neu" then
        -- erster Besuch ohne CA: Schluessel gemerkt, Fingerabdruck zum Vergleichen
        local hinweis = "Neuer Server-Schluessel gemerkt (TOFU), Fingerabdruck "
          .. tostring(a.fingerabdruck) .. ". Am Server mit tls_ca selbst/tofu vergleichen."
        if t == "ccml" then
          local kopf, rest = "", tostring(inhalt)
          while rest:sub(1, 1) == "@" do        -- Kopfzeilen (@titel ...) bleiben oben
            local z, r = rest:match("^([^\n]*\n)(.*)$")
            if not z then break end
            kopf, rest = kopf .. z, r
          end
          inhalt = kopf .. "{gelb}" .. hinweis .. "{}\n\n" .. rest
        else
          inhalt = hinweis .. "\n\n" .. tostring(inhalt)
        end
      end
    else
      fehler = tostring(fehler):gsub("[%[%]{}]", "")
      t, inhalt = "ccml", "@titel Fehler\n# Seite nicht erreichbar\n{rot}" .. fehler .. "{}\n\n"
        .. (fehler:find("^TLS") and "Die Verbindung ist nicht vertrauenswuerdig. Die Seite wird nicht angezeigt.\n\n" or "")
        .. "Adresse: " .. anzeige .. "\n\n[Zur Startseite](start)"
      adresse, basis = anzeige, z
    end
    quelle, typ = inhalt, (t == "ccml") and "ccml" or "text"
    if methode ~= "POST" then werte = {} end
    oben = 0
    neuAufbauen()
  end

  local function aktiviere(n)
    local e = elemente[n]
    if not e then return end
    aktiv = n
    if e.typ == "link" then
      oeffne(e.ziel)
    elseif e.typ == "knopf" then
      local felder = {}
      for k, v in pairs(werte) do felder[k] = v end
      oeffne(e.ziel, "POST", felder)
      werte = {}
    elseif e.typ == "feld" then
      local b = e.bereiche[1]
      local y = b.zeile - oben + 1
      if y < 2 or y > H - 1 then zeigeElement(); zeige(); b = e.bereiche[1]; y = b.zeile - oben + 1 end
      term.setCursorPos(b.x1, y)
      ui.farbe(F.feldText, F.feld)
      write(string.rep(" ", b.x2 - b.x1 + 1))
      term.setCursorPos(b.x1, y)
      term.setCursorBlink(true)
      local s = read(e.passwort and "*" or nil, nil, nil, werte[e.name])
      term.setCursorBlink(false)
      werte[e.name] = s
    end
  end

  local function zurueck()
    local a = table.remove(verlauf)
    if a then oeffne(a, "GET", nil, true) end
  end

  local MENUE = {
    { "A", "Adresse" }, { "Z", "Zurueck" }, { "N", "Neu laden" }, { "S", "Start" },
    { "M", "Merken" }, { "L", "Loeschen LZ" }, { "Q", "Quelltext" }, { "B", "Beenden" },
  }

  oeffne(args[1] or START, "GET", nil, true)
  local strg, benutzt = false, false
  while true do
    zeige()
    local e, a, b, c = os.pullEvent()
    if e == "key" then
      if a == keys.leftCtrl or a == keys.rightCtrl then strg, benutzt = true, false
      elseif strg then benutzt = true
      elseif a == keys.tab or a == keys.down then
        if #elemente > 0 then aktiv = aktiv % #elemente + 1; zeigeElement()
        else oben = math.min(math.max(0, #zeilen - hoehe), oben + 1) end
      elseif a == keys.up then
        if #elemente > 0 then aktiv = (aktiv - 2) % #elemente + 1; zeigeElement()
        else oben = math.max(0, oben - 1) end
      elseif a == keys.pageDown then oben = math.min(math.max(0, #zeilen - hoehe), oben + hoehe)
      elseif a == keys.pageUp then oben = math.max(0, oben - hoehe)
      elseif a == keys.enter or a == keys.numPadEnter then
        if aktiv > 0 then aktiviere(aktiv) end
      elseif a == keys.backspace then zurueck()
      end
    elseif e == "key_up" and (a == keys.leftCtrl or a == keys.rightCtrl) then
      local menue = strg and not benutzt
      strg = false
      if menue then
        local t = ui.fussMenue(MENUE)
        if t == "A" then
          local neu = ui.eingabe("Adresse:", adresse ~= START and adresse or "", 1)
          if neu then oeffne(neu) end
        elseif t == "Z" then zurueck()
        elseif t == "N" then oeffne(adresse, "GET", nil, true)
        elseif t == "S" then oeffne(START)
        elseif t == "M" and adresse ~= START then
          local lz = ladeLesezeichen()
          lz[#lz + 1] = adresse
          speichereLesezeichen(lz)
          ui.meldung("Gemerkt: " .. adresse)
        elseif t == "L" then
          local lz = ladeLesezeichen()
          local n = ui.auswahl("Lesezeichen loeschen", lz)
          if n then table.remove(lz, n); speichereLesezeichen(lz) end
          if adresse == START then oeffne(START, nil, nil, true) end
        elseif t == "Q" then
          ui.anzeigen("Quelltext: " .. adresse, {}, (function()
            local l = {}
            for z in (quelle .. "\n"):gmatch("([^\n]*)\n") do l[#l + 1] = z:sub(1, W) end
            return l
          end)(), { { "Z", "Zurueck" } })
        elseif t == "B" then
          return
        end
      end
    elseif e == "mouse_click" then
      if c == 1 then
        local neu = ui.eingabe("Adresse:", adresse ~= START and adresse or "", 1)
        if neu then oeffne(neu) end
      elseif c >= 2 and c <= H - 1 then
        local z = oben + c - 1
        for n, el in ipairs(elemente) do
          for _, br in ipairs(el.bereiche) do
            if br.zeile == z and b >= br.x1 and b <= br.x2 then aktiviere(n); break end
          end
        end
      end
    elseif e == "mouse_scroll" then
      oben = math.max(0, math.min(math.max(0, #zeilen - hoehe), oben + a * 2))
    end
  end
end

ip.starte(function()
  local ok, fehler = pcall(browser)
  cttp.schliesseAlle()
  ui.farbe(colors.white, colors.black)
  term.clear()
  term.setCursorPos(1, 1)
  if not ok then printError(fehler) end
end)
