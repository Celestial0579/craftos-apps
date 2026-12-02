-- desktop.lua - grafische Oberflaeche mit Fenstern und Maus (CraftOS 1.9)
--
--   * Fenster: verschieben (Titelleiste ziehen), Groesse aendern (untere
--     rechte Ecke ziehen), minimieren _, maximieren +, schliessen x,
--     Doppelklick auf die Titelleiste = maximieren
--   * Taskleiste mit Start-Knopf, offenen Fenstern und Uhr
--   * Startmenue (Klick auf Start oder Alt-Taste antippen)
--   * Desktop-Symbole zum Starten der Programme
--   * Jedes Programm laeuft in seinem eigenen Fenster mit eigener Shell
--   * Eingebaut: Dateien (Dateimanager), Einstellungen, Ausfuehren
--
-- Braucht einen ERWEITERTEN Computer (Farbe + Maus).
-- Aufruf:  desktop            - auf dem Bildschirm
--          desktop monitor    - auf einem angeschlossenen erweiterten Monitor
--                               (Touch statt Maus, Tastatur vom Computer)
-- Autostart: edit startup.lua  ->  shell.run("desktop")

local args = { ... }
local KONFIG = "/.desktop.cfg"

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

-- ================= Bildschirm =================
local native = term.current()
local monitorName
if args[1] == "monitor" then
  local m = peripheral.find("monitor", function(_, mon) return mon.isColor() end)
  if not m then printError("Kein erweiterter Monitor gefunden."); return end
  m.setTextScale(0.5)
  native = m
  monitorName = peripheral.getName(m)
end
if not native.isColor() then
  printError("Der Desktop braucht einen erweiterten Computer (Farbe + Maus).")
  return
end
local W, H = native.getSize()

-- ================= Einstellungen =================
-- Gueltige Werte: Hintergrund eine der 16 Farben, Uhr "echt" oder "spiel".
-- Was nicht passt, wird ignoriert (sonst stuerzt das Zeichnen ab).
local FARBEN = {}
for _, v in pairs(colors) do
  if type(v) == "number" then FARBEN[v] = true end
end
local PROFIL_WERTE = {
  hintergrund = function(v) return FARBEN[v] == true end,
  uhr = function(v) return v == "echt" or v == "spiel" end,
}
-- Nur die gueltigen Benutzerwerte aus t (Rest, z. B. "programme", faellt weg)
local function profilWerte(t)
  local w = {}
  if type(t) ~= "table" then return w end
  for k, gueltig in pairs(PROFIL_WERTE) do
    if gueltig(t[k]) then w[k] = t[k] end
  end
  return w
end

-- Programmliste des Rechners: nur Eintraege mit Name und Pfad (Text)
local function programmeAus(liste)
  local erg = {}
  if type(liste) ~= "table" then return erg end
  for _, p in ipairs(liste) do
    if type(p) == "table" and type(p.name) == "string" and type(p.pfad) == "string" then
      erg[#erg + 1] = { name = p.name, pfad = p.pfad, farbe = FARBEN[p.farbe] and p.farbe or nil }
    end
  end
  return erg
end

local cfg = { hintergrund = colors.cyan, uhr = "spiel", programme = {} }
pcall(function()
  local f = fs.open(KONFIG, "r")
  if not f then return end
  local t = textutils.unserialize(f.readAll() or "")
  f.close()
  if type(t) ~= "table" then return end
  for k, v in pairs(profilWerte(t)) do cfg[k] = v end
  cfg.programme = programmeAus(t.programme)
end)

local function kopie(t) return textutils.unserialize(textutils.serialize(t)) end
-- Einstellungen des Rechners. Mit Roaming-Profil (GPO) kommen die des
-- Benutzers darueber; bei jeder Anmeldung geht es von hier aus los.
local basisCfg = kopie(cfg)

local adMod, smbMod, scMod, proto = nil, nil, nil, nil
local mitDiensten   -- weiter unten: Netzwerkzugriff ohne Verklemmung
local profil = {}   -- weiter unten: Roaming-Profil (laden, speichern, sichern)

local function speichereKonfig()
  -- Mit Roaming-Profil gehoeren die Einstellungen dem Benutzer
  if profil.speichern and profil.speichern() then return end
  local f = fs.open(KONFIG, "w")
  f.write(textutils.serialize(cfg))
  f.close()
  basisCfg = kopie(cfg)
end

local C = {
  taskleiste = colors.gray, taskText = colors.white,
  start = colors.green, startText = colors.white,
  taskAktiv = colors.lightGray, taskAktivText = colors.black,
  titelAktiv = colors.blue, titelInaktiv = colors.lightGray,
  titelText = colors.white, titelTextInaktiv = colors.gray,
  schliessen = colors.red,
  menue = colors.white, menueText = colors.black,
  menueAuswahl = colors.lightBlue, trenner = colors.lightGray,
  symbolText = colors.white,
}

-- ================= Zustand =================
local apps = {}            -- Reihenfolge = Stapel, letztes = ganz oben
local menueOffen = false
local menueWahl = 1
local ziehen = nil         -- {app, art = "bewegen"/"groesse", dx}
local mausZiel = nil       -- App, die den letzten Klick bekam
local letzterKlick = { zeit = 0, x = 0, y = 0 }
local taskKnoepfe = {}
local symbole = {}
local laeuft = true
local neuZeichnen = true
local zeichenTimer = nil
local naechsteNr = 0
local netz = nil           -- gemeinsamer IP-Stack (falls vorhanden)
local netzFehler = nil
local profilFehler = nil   -- Roaming-Profil liess sich nicht laden (Taskleiste)
local angemeldetAls = nil  -- Benutzer der Desktop-Sitzung (bleibt beim Sperren bekannt)
local uhrTimer = nil       -- Sekundentakt der Hauptschleife (Uhr, Ablauf-Pruefung)

-- ================= Programme =================
local starteProgramm, starteFunktion   -- weiter unten
local eingebaut = {}                   -- Name -> Funktion

-- Apps liegen in /Apps (vom Updater) oder im Hauptverzeichnis
local APPS = "/Apps"
local function findeApp(datei)
  for _, ordner in ipairs({ APPS, "/" }) do
    local p = "/" .. fs.combine(ordner, datei)
    if fs.exists(p) and not fs.isDir(p) then return p end
  end
end

local function istErlaubt(name)
  if not adMod or not adMod.isLoggedIn() or adMod.isAdmin() then return true end
  local ld = (adMod.getGPO().lockdown) or {}
  if name == "Terminal" and ld.disableShell then return false end
  if name == "Lua" and ld.disableLua then return false end
  if type(ld.allowedApps) == "table" then
    for _, a in ipairs(ld.allowedApps) do
      if a == name then return true end
    end
    return false
  end
  return true
end

local function programmListe()
  local liste = {}
  if istErlaubt("Terminal") then
    liste[#liste + 1] = { name = "Terminal", farbe = colors.black, programm = "" }
  end
  if istErlaubt("Dateien") then
    liste[#liste + 1] = { name = "Dateien", farbe = colors.yellow, intern = "dateien" }
  end
  local bekannt = {
    { "office.lua", "Office", colors.blue },
    { "browser.lua", "Browser", colors.orange },
    { "mail.lua", "Mail", colors.purple },
    { "ai_chat.lua", "AI-Chat", colors.cyan },
    { "ad_admin.lua", "AD-Admin", colors.red },
    { "netzwerk.lua", "Netzwerk", colors.green },
    { "netzassistent.lua", "Netz-Assistent", colors.lime },
    { "radio.lua", "Radio", colors.pink },
  }
  for _, b in ipairs(bekannt) do
    local pfad = findeApp(b[1])
    if pfad and istErlaubt(b[2]) then
      liste[#liste + 1] = { name = b[2], farbe = b[3], programm = pfad }
    end
  end
  if fs.isDir(APPS) and istErlaubt("Apps") then
    liste[#liste + 1] = { name = "Apps", farbe = colors.brown, intern = "apps" }
  end
  if istErlaubt("Lua") then
    liste[#liste + 1] = { name = "Lua", farbe = colors.lightBlue, programm = "lua" }
  end
  for _, p in ipairs(cfg.programme or {}) do
    if type(p) == "table" and type(p.name) == "string" and type(p.pfad) == "string" and istErlaubt(p.name) then
      liste[#liste + 1] = { name = p.name, farbe = FARBEN[p.farbe] and p.farbe or colors.white, programm = p.pfad }
    end
  end
  return liste
end

local function startEintrag(e)
  if e.intern then starteFunktion(e.name, eingebaut[e.intern], true)
  else starteProgramm(e.name, e.programm) end
end

local adSperren, adAbmelden -- weiter unten definiert

local function menueEintraege()
  local liste = {}
  for _, p in ipairs(programmListe()) do
    liste[#liste + 1] = { text = p.name, aktion = function() startEintrag(p) end }
  end
  liste[#liste + 1] = { trenner = true }
  local ld = (adMod and adMod.isLoggedIn() and not adMod.isAdmin() and adMod.getGPO().lockdown) or {}
  if not ld.disableRun then
    liste[#liste + 1] = { text = "Ausfuehren...", aktion = function() starteFunktion("Ausfuehren", eingebaut.ausfuehren, true, 30, 4) end }
  end
  liste[#liste + 1] = { text = "Einstellungen", aktion = function() starteFunktion("Einstellungen", eingebaut.einstellungen, true, 30, 10) end }
  liste[#liste + 1] = { trenner = true }
  if adMod then
    liste[#liste + 1] = { text = "Sperren / Abmelden", aktion = function() if adSperren then adSperren() end end }
  end
  liste[#liste + 1] = { text = "Neu starten", aktion = function() if adAbmelden then adAbmelden() end os.reboot() end }
  liste[#liste + 1] = { text = "Herunterfahren", aktion = function() if adAbmelden then adAbmelden() end os.shutdown() end }
  if not ld.disableShell then
    liste[#liste + 1] = { text = "Desktop beenden", aktion = function() laeuft = false end }
  end
  return liste
end

-- ================= Fenster =================
local function fokus()
  for i = #apps, 1, -1 do
    if not apps[i].minimiert then return apps[i] end
  end
end

local function sichtbarkeit()
  local f = fokus()
  for _, a in ipairs(apps) do a.win.setVisible(a == f) end
end

local function nachVorne(app)
  for i, a in ipairs(apps) do
    if a == app then table.remove(apps, i); break end
  end
  apps[#apps + 1] = app
  app.minimiert = false
  sichtbarkeit()
  neuZeichnen = true
end

local function entferne(app)
  for i, a in ipairs(apps) do
    if a == app then table.remove(apps, i); break end
  end
  if mausZiel == app then mausZiel = nil end
  sichtbarkeit()
  neuZeichnen = true
end

local function platziere(app)
  app.w = math.max(12, math.min(app.w, W))
  app.h = math.max(2, math.min(app.h, H - 2))
  app.y = math.max(1, math.min(app.y, H - 2))
  app.x = math.max(2 - app.w + 6, math.min(app.x, W - 5))
  app.win.reposition(app.x, app.y + 1, app.w, app.h)
end

local function maximieren(app)
  if app.vorher then
    app.x, app.y, app.w, app.h = app.vorher.x, app.vorher.y, app.vorher.w, app.vorher.h
    app.vorher = nil
  else
    app.vorher = { x = app.x, y = app.y, w = app.w, h = app.h }
    app.x, app.y, app.w, app.h = 1, 1, W, H - 2
  end
  platziere(app)
  app.ereignisse[#app.ereignisse + 1] = { "term_resize", n = 1 }
  neuZeichnen = true
end

-- App mit einem Ereignis weiterlaufen lassen
-- Gibt true zurueck, wenn die App wirklich gelaufen ist
local function fortsetzen(app, e)
  if app.beendet then return false end
  if app.filter and e[1] ~= app.filter and e[1] ~= "terminate" then return false end
  local vorher = term.redirect(app.term)
  local ok, filter = coroutine.resume(app.co, table.unpack(e, 1, e.n or #e))
  app.term = term.current()
  term.redirect(vorher)
  if not ok then
    app.fehler = tostring(filter)
  end
  if not ok or coroutine.status(app.co) == "dead" then
    app.beendet = true
    if app.sofortZu and not app.fehler then
      entferne(app)
    else
      -- Ausgabe stehen lassen, Hinweis unten
      local w, h = app.win.getSize()
      app.win.setCursorBlink(false)
      if app.fehler then
        app.win.setCursorPos(1, math.max(1, h - 1))
        app.win.setTextColor(colors.red)
        app.win.setBackgroundColor(colors.black)
        app.win.write(app.fehler:sub(1, w))
      end
      app.win.setCursorPos(1, h)
      app.win.setTextColor(colors.black)
      app.win.setBackgroundColor(colors.lightGray)
      app.win.write((" Beendet - x schliesst das Fenster" .. string.rep(" ", w)):sub(1, w))
    end
    neuZeichnen = true
  else
    app.filter = filter
  end
  return true
end

local function neueApp(titel, funktion, sofortZu, w, h)
  naechsteNr = naechsteNr + 1
  local versatz = (#apps % 5) * 2
  local app = {
    nr = naechsteNr, titel = titel, sofortZu = sofortZu,
    x = 3 + versatz, y = 2 + versatz,
    w = w or math.min(W - 4, 45), h = h or math.min(H - 5, 14),
    ereignisse = {},
  }
  app.win = window.create(native, app.x, app.y + 1, app.w, app.h, false)
  app.term = app.win
  platziere(app)
  app.co = coroutine.create(funktion)
  apps[#apps + 1] = app
  nachVorne(app)
  menueOffen = false
  fortsetzen(app, { n = 0 })
  return app
end

-- Laeuft ein Programm in eigener Shell. programm = "" -> nur Terminal
starteProgramm = function(titel, programm, ...)
  local zusatz = { ... }
  return neueApp(titel, function()
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)
    -- Die Shell des Desktops als Eltern-Shell mitgeben: sonst haelt sich die
    -- Fenster-Shell fuer die erste Shell des Rechners, fuehrt /startup.lua
    -- erneut aus (z. B. einen zweiten Desktop im Terminal-Fenster) und kennt
    -- den Suchpfad aus der GPO (pathExtra) nicht.
    local env = { shell = shell }
    if adMod and adMod.isLoggedIn() and not adMod.isAdmin() then
      local ld = adMod.getGPO().lockdown or {}
      if ld.disableTerminate then
        env.os = setmetatable({ pullEventRaw = os.pullEvent }, { __index = os })
      end
    end
    if programm == "" then
      os.run(env, "/rom/programs/shell.lua")
    else
      os.run(env, "/rom/programs/shell.lua", programm, table.unpack(zusatz))
    end
  end, programm == "")
end

starteFunktion = function(titel, funktion, sofortZu, w, h)
  return neueApp(titel, funktion, sofortZu, w, h)
end

-- ================= Zeichnen =================
local function schreibe(x, y, text, vorne, hinten)
  native.setCursorPos(x, y)
  native.setTextColor(vorne)
  native.setBackgroundColor(hinten)
  native.write(text)
end

local function uhrText()
  if cfg.uhr == "echt" then return os.date("%H:%M") end
  return textutils.formatTime(os.time(), true)
end

local function zeichneDesktop()
  native.setBackgroundColor(cfg.hintergrund)
  native.clear()
  symbole = {}
  local y = 2
  for _, p in ipairs(programmListe()) do
    if y > H - 2 then break end
    schreibe(2, y, "  ", p.farbe, p.farbe)
    schreibe(5, y, p.name, C.symbolText, cfg.hintergrund)
    symbole[#symbole + 1] = { y = y, von = 2, bis = 4 + #p.name, eintrag = p }
    y = y + 2
  end
end

local function zeichneTitel(app, aktiv)
  local hinten = aktiv and C.titelAktiv or C.titelInaktiv
  local vorne = aktiv and C.titelText or C.titelTextInaktiv
  local platz = app.w - 7
  local text = (" " .. app.titel):sub(1, math.max(0, platz))
  schreibe(app.x, app.y, text .. string.rep(" ", app.w - #text), vorne, hinten)
  if app.w >= 7 then
    schreibe(app.x + app.w - 6, app.y, " _ ", vorne, hinten)
    schreibe(app.x + app.w - 3, app.y, "+", vorne, hinten)
    schreibe(app.x + app.w - 2, app.y, " x", colors.white, C.schliessen)
  end
end

local function zeichneTaskleiste()
  taskKnoepfe = {}
  schreibe(1, H, string.rep(" ", W), C.taskText, C.taskleiste)
  schreibe(1, H, " Start ", C.startText, menueOffen and colors.lime or C.start)
  local uhr = " " .. uhrText() .. " "
  if netz then
    uhr = " " .. (netz.meineIp() or "kein Netz") .. " |" .. uhr
  elseif netzFehler then
    uhr = " Netzfehler |" .. uhr
  end
  if profilFehler then uhr = " Profilfehler |" .. uhr end
  local s = adMod and adMod.getSession()
  if s and s.user then
    uhr = " [" .. tostring(s.user.uid) .. "] |" .. uhr
  end
  local x = 9
  local f = fokus()
  for _, a in ipairs(apps) do
    local t = " " .. a.titel:sub(1, 9) .. " "
    if x + #t > W - #uhr then break end
    local aktiv = (a == f)
    schreibe(x, H, t, aktiv and C.taskAktivText or C.taskText, aktiv and C.taskAktiv or C.taskleiste)
    taskKnoepfe[#taskKnoepfe + 1] = { von = x, bis = x + #t - 1, app = a }
    x = x + #t + 1
  end
  schreibe(W - #uhr + 1, H, uhr, C.taskText, C.taskleiste)
end

local function menueMasse()
  local liste = menueEintraege()
  local breite = 12
  for _, e in ipairs(liste) do
    if e.text then breite = math.max(breite, #e.text + 2) end
  end
  local hoehe = #liste
  local oben = math.max(1, H - hoehe)
  return liste, breite, oben
end

local function zeichneMenue()
  local liste, breite, oben = menueMasse()
  for i, e in ipairs(liste) do
    local y = oben + i - 1
    if y >= H then break end
    if e.trenner then
      schreibe(1, y, string.rep("-", breite), C.trenner, C.menue)
    else
      local hinten = (i == menueWahl) and C.menueAuswahl or C.menue
      schreibe(1, y, (" " .. e.text .. string.rep(" ", breite)):sub(1, breite), C.menueText, hinten)
    end
  end
end

local function zeichneAlles()
  local f = fokus()
  zeichneDesktop()
  for _, a in ipairs(apps) do
    if not a.minimiert then
      zeichneTitel(a, a == f)
      a.win.setVisible(true)
      a.win.redraw()
      if a ~= f then a.win.setVisible(false) end
    end
  end
  zeichneTaskleiste()
  if menueOffen then zeichneMenue() end
  if f and not menueOffen and not f.beendet then
    f.win.restoreCursor()
  else
    native.setCursorBlink(false)
  end
  neuZeichnen = false
end

-- ================= Eingebaute Apps =================
local function fragen(text, vorgabe)
  local w, h = term.getSize()
  term.setCursorPos(1, h)
  term.setBackgroundColor(colors.gray)
  term.setTextColor(colors.white)
  term.clearLine()
  term.write(text)
  term.setCursorBlink(true)
  local s = read(nil, nil, nil, vorgabe)
  term.setCursorBlink(false)
  if s == "" then return nil end
  return s
end

eingebaut.dateien = function(start)
  local pfad = start or "/"
  local wahl, oben = 1, 0
  local klick = { zeit = 0, n = 0 }
  local knoepfe = {}
  local function liste()
    local l = {}
    if pfad ~= "/" and pfad ~= "" then l[1] = { name = "..", ordner = true } end
    local namen = fs.list(pfad)
    table.sort(namen, function(a, b)
      local da, db = fs.isDir(fs.combine(pfad, a)), fs.isDir(fs.combine(pfad, b))
      if da ~= db then return da end
      return a:lower() < b:lower()
    end)
    for _, n in ipairs(namen) do
      l[#l + 1] = { name = n, ordner = fs.isDir(fs.combine(pfad, n)) }
    end
    return l
  end
  local function oeffne(e, bearbeiten)
    if not e then return end
    if e.name == ".." then
      pfad = fs.getDir(pfad); wahl, oben = 1, 0
    elseif e.ordner then
      pfad = fs.combine(pfad, e.name); wahl, oben = 1, 0
    else
      local voll = "/" .. fs.combine(pfad, e.name)
      if voll:sub(-4) == ".lua" and not bearbeiten then
        starteProgramm(e.name, voll)
      else
        starteProgramm(e.name, "edit", voll)
      end
    end
  end
  while true do
    local w, h = term.getSize()
    local l = liste()
    wahl = math.max(1, math.min(wahl, math.max(1, #l)))
    local sichtbar = h - 2
    if wahl - oben > sichtbar then oben = wahl - sichtbar end
    if wahl <= oben then oben = wahl - 1 end
    term.setBackgroundColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)
    term.setBackgroundColor(colors.lightGray)
    term.setTextColor(colors.black)
    term.clearLine()
    term.write(" /" .. pfad)
    for i = 1, sichtbar do
      local e = l[oben + i]
      if e then
        term.setCursorPos(1, i + 1)
        local aus = (oben + i == wahl)
        term.setBackgroundColor(aus and colors.lightBlue or colors.white)
        term.clearLine()
        term.setTextColor(e.ordner and colors.orange or colors.black)
        term.write((e.ordner and " [] " or "    ") .. e.name)
        if not e.ordner then
          local groesse = fs.getSize(fs.combine(pfad, e.name))
          local t = tostring(groesse) .. " B "
          term.setCursorPos(w - #t + 1, i + 1)
          term.setTextColor(colors.gray)
          term.write(t)
        end
      end
    end
    -- Knoepfe unten
    knoepfe = {}
    term.setCursorPos(1, h)
    term.setBackgroundColor(colors.gray)
    term.clearLine()
    local x = 1
    for _, k in ipairs({ { "Oeffnen", "o" }, { "Bearb.", "b" }, { "Neu", "n" },
                         { "Ordner", "d" }, { "Loeschen", "l" } }) do
      local t = " " .. k[1] .. " "
      if x + #t - 1 > w then break end
      term.setCursorPos(x, h)
      term.setTextColor(colors.white)
      term.write(t)
      knoepfe[#knoepfe + 1] = { von = x, bis = x + #t - 1, taste = k[2] }
      x = x + #t + 1
    end

    local e, a, b, c = os.pullEvent()
    local taste
    if e == "mouse_click" then
      if c >= 2 and c <= h - 1 then
        local n = oben + c - 1
        if l[n] then
          local jetzt = os.clock()
          if n == klick.n and jetzt - klick.zeit < 0.5 then
            oeffne(l[n])
            klick.zeit = 0
          else
            wahl = n
            klick.n, klick.zeit = n, jetzt
          end
        end
      elseif c == h then
        for _, k in ipairs(knoepfe) do
          if b >= k.von and b <= k.bis then taste = k.taste end
        end
      end
    elseif e == "mouse_scroll" then
      oben = math.max(0, math.min(math.max(0, #l - sichtbar), oben + a))
    elseif e == "key" then
      if a == keys.up then wahl = wahl - 1
      elseif a == keys.down then wahl = wahl + 1
      elseif a == keys.enter then taste = "o"
      elseif a == keys.backspace then oeffne({ name = ".." })
      elseif a == keys.delete then taste = "l" end
    end
    local sel = l[wahl]
    if taste == "o" then oeffne(sel)
    elseif taste == "b" and sel and not sel.ordner then oeffne(sel, true)
    elseif taste == "n" then
      local name = fragen("Neue Datei: ")
      if name then starteProgramm(name, "edit", "/" .. fs.combine(pfad, name)) end
    elseif taste == "d" then
      local name = fragen("Neuer Ordner: ")
      if name then pcall(fs.makeDir, fs.combine(pfad, name)) end
    elseif taste == "l" and sel and sel.name ~= ".." then
      local ziel = fs.combine(pfad, sel.name)
      if fs.isReadOnly(ziel) then
        fragen("Schreibgeschuetzt. (Enter) ")
      elseif (fragen(sel.name .. " loeschen? (j/n) ") or ""):lower() == "j" then
        fs.delete(ziel)
      end
    end
  end
end

-- Dateimanager direkt im Apps-Ordner (dort startet ein Doppelklick die App)
eingebaut.apps = function() return eingebaut.dateien(APPS) end

eingebaut.einstellungen = function()
  local farben = {
    colors.white, colors.orange, colors.magenta, colors.lightBlue, colors.yellow,
    colors.lime, colors.pink, colors.gray, colors.lightGray, colors.cyan,
    colors.purple, colors.blue, colors.brown, colors.green, colors.red, colors.black,
  }
  while true do
    term.setBackgroundColor(colors.white)
    term.clear()
    term.setTextColor(colors.black)
    term.setCursorPos(2, 2)
    term.write("Hintergrundfarbe:")
    for i, f in ipairs(farben) do
      local x = 2 + ((i - 1) % 8) * 3
      local y = 3 + math.floor((i - 1) / 8)
      term.setCursorPos(x, y)
      term.setBackgroundColor(f)
      term.write(f == cfg.hintergrund and "[]" or "  ")
    end
    term.setBackgroundColor(colors.white)
    term.setCursorPos(2, 6)
    term.write("Uhr: ")
    term.setBackgroundColor(colors.lightGray)
    term.write(cfg.uhr == "echt" and " Echtzeit " or " Spielzeit ")
    term.setBackgroundColor(colors.white)
    term.setCursorPos(2, 8)
    term.setTextColor(colors.gray)
    term.write("Klicken zum Aendern")
    local e, _, x, y = os.pullEvent()
    if e == "mouse_click" then
      if y == 3 or y == 4 then
        local spalte = math.floor((x - 2) / 3)
        local i = (y - 3) * 8 + spalte + 1
        if x >= 2 and spalte < 8 and farben[i] then
          cfg.hintergrund = farben[i]
          speichereKonfig()
          os.queueEvent("desktop_neu")
        end
      elseif y == 6 and x >= 7 then
        cfg.uhr = (cfg.uhr == "echt") and "spiel" or "echt"
        speichereKonfig()
        os.queueEvent("desktop_neu")
      end
    end
  end
end

eingebaut.ausfuehren = function()
  term.setBackgroundColor(colors.white)
  term.clear()
  term.setTextColor(colors.black)
  term.setCursorPos(2, 1)
  term.write("Befehl (z. B. edit test):")
  term.setCursorPos(2, 3)
  term.setBackgroundColor(colors.lightGray)
  term.clearLine()
  term.setCursorBlink(true)
  local befehl = read()
  term.setCursorBlink(false)
  local teile = {}
  for wort in (befehl or ""):gmatch("%S+") do teile[#teile + 1] = wort end
  if #teile > 0 then starteProgramm(teile[1], table.unpack(teile)) end
end

-- ================= Hintergrunddienste (IP-Stack) =================
-- Laeuft /ipstack.lua mit /etc/netz.cfg, startet der Desktop den Stack
-- einmal; alle Netzwerkprogramme in den Fenstern teilen sich ihn.
local dienste = {}

local function fortsetzenDienst(d, e)
  if d.tot then return end
  -- Strg+T gilt dem Programm im Fenster, nie den Hintergrunddiensten (sonst
  -- beendete Strg+T am Anmeldedialog z. B. die Lock-Verlaengerung von SMB)
  if e[1] == "terminate" then return end
  if d.filter and e[1] ~= d.filter then return end
  local vorher = term.redirect(d.term)
  local ok, filter = coroutine.resume(d.co, table.unpack(e, 1, e.n or #e))
  d.term = term.current()
  term.redirect(vorher)
  if not ok then
    d.tot = true
    netzFehler = d.name .. ": " .. tostring(filter)
    neuZeichnen = true
  elseif coroutine.status(d.co) == "dead" then
    d.tot = true
  else
    d.filter = filter
  end
end

local function starteDienst(name, fn)
  -- beendete Dienste (z. B. erledigte Token-Widerrufe) aufraeumen
  for i = #dienste, 1, -1 do
    if dienste[i].tot then table.remove(dienste, i) end
  end
  local d = { name = name, co = coroutine.create(fn) }
  d.term = window.create(native, 1, 1, W, H - 1, false)   -- Ausgaben unsichtbar
  dienste[#dienste + 1] = d
  fortsetzenDienst(d, { n = 0 })
end

-- Fuehrt fn aus und pumpt dabei die Hintergrunddienste weiter. Noetig, wenn
-- der Desktop selbst (nicht ein Fenster) aufs Netz zugreift: Der IP-Stack
-- bekommt seine Ereignisse nur ueber die Dienste - ohne Pumpen stuende das
-- Netz bis zum Timeout still. In Fenstern (eigene Coroutine) pumpt schon die
-- Hauptschleife, dort wird fn direkt ausgefuehrt.
--   sperreTerminate = true: Strg+T erreicht fn nicht (Login-Bildschirm)
--   maxSekunden: danach wird fn liegen gelassen (Rueckgabe nil). Nur fuer
--     Aufrufe ohne geteilten Zustand (z. B. Token widerrufen beim Beenden),
--     SMB begrenzt seine Zugriffe selbst (smb_client.mitZeitlimit).
local hauptCo = coroutine.running()
mitDiensten = function(fn, sperreTerminate, maxSekunden)
  if coroutine.running() ~= hauptCo then return fn() end
  local co = coroutine.create(fn)
  local frist = maxSekunden and os.startTimer(maxSekunden)
  local erg = table.pack(coroutine.resume(co))
  while erg[1] and coroutine.status(co) ~= "dead" do
    local filter = erg[2]
    local e = table.pack(os.pullEventRaw())
    local typ = e[1]
    if frist and typ == "timer" and e[2] == frist then return nil end
    if typ ~= "key" and typ ~= "char" and typ ~= "key_up" and typ ~= "paste"
      and typ:sub(1, 6) ~= "mouse_" then
      for _, d in ipairs(dienste) do fortsetzenDienst(d, e) end
    end
    if typ == "terminate" and sperreTerminate then
      -- ignorieren
    elseif filter == nil or typ == filter or typ == "terminate" then
      erg = table.pack(coroutine.resume(co, table.unpack(e, 1, e.n)))
    end
  end
  if not erg[1] then error(erg[2], 0) end
  return table.unpack(erg, 2, erg.n)
end

local function netzStarten()
  local stackPfad = findeApp("ipstack.lua")
  if not (stackPfad and fs.exists("/etc/netz.cfg")) then return end
  -- direkt aus der Datei laden: klappt egal, ob der Desktop in / oder
  -- /Apps liegt. Die Programme bekommen per require dieselbe Instanz.
  local okR, modul = pcall(dofile, stackPfad)
  if not okR or type(modul) ~= "table" or not modul.dienst then
    netzFehler = "ipstack: " .. tostring(modul)
    return
  end
  local okD, fehler = pcall(modul.dienst)
  if not okD then netzFehler = tostring(fehler); return end
  netz = modul
  starteDienst("netz", modul.netzSchleife)
  starteDienst("dhcp", function() modul.dhcpWennNoetig() end)
end

-- ================= Roaming-Profil =================
-- Mit GPO roamingProfile gehoeren die Desktop-Einstellungen dem Benutzer.
-- Sie liegen auf dem Server (/net/profiles/<uid>/desktop.cfg) und als Kopie
-- lokal (/.profile/<uid>.cfg) fuer den Fall, dass der Server nicht erreichbar
-- ist. Zum Profil gehoeren nur Hintergrund und Uhr (profilWerte, geprueft);
-- die Programmliste bleibt Sache des Rechners.
--   Server: { stand, cfg }    lokal: { stand, cfg, offen }
-- "stand" = Zeitpunkt der letzten Aenderung (os.epoch "utc"). Der neuere
-- Stand gewinnt: Eine offline gemachte Aenderung ("offen" = noch nicht auf
-- dem Server) wird beim naechsten Speichern, Sperren, Abmelden oder Anmelden
-- nur hochgeladen, wenn der Server nichts Neueres hat.
-- Jeder Serverzugriff hat ein Zeitlimit: Fehlt SMB oder der DC, haengt nichts.
local PROFIL_ZEIT = 5      -- Sekunden fuer Laden bzw. Speichern
local ABMELDE_ZEIT = 5     -- Sekunden fuer Profil + Datei-Locks beim Sperren/Abmelden
local PROFIL_LOKAL = "/.profile"
local profilStand = 0      -- Stand der Profilwerte, die gerade in cfg stehen

local function roamingBenutzer()
  local s = adMod and smbMod and adMod.getSession()
  if s and s.user and type(s.gpo) == "table" and s.gpo.roamingProfile then
    return s.user.uid
  end
end

local function lokalerPfad(uid) return PROFIL_LOKAL .. "/" .. uid .. ".cfg" end

-- Stand pruefen: Zahl, nicht in der Zukunft (sonst gewaenne eine
-- manipulierte Kopie fuer immer)
local function gueltigerStand(v)
  v = tonumber(v)
  if v and v >= 0 and v <= os.epoch("utc") + 60000 then return v end
  return 0
end

-- Profil aus Text (Server oder lokale Kopie); nil, wenn unbrauchbar: nicht
-- lesbar oder ein Wert ungueltig. Eine solche Kopie gilt nicht und
-- ueberschreibt auch keine gute (egal, welchen Stand sie angibt).
-- Alte Form ohne Stand: nur die Werte (Server) bzw. { cfg, offen } (lokal)
-- - eine alte offene lokale Kopie gilt als neuer als ein altes Serverprofil.
local function profilAusText(text)
  local ok, t = pcall(textutils.unserialize, text or "")
  if not ok or type(t) ~= "table" then return nil end
  local werte = type(t.cfg) == "table" and t.cfg or t
  for k, gueltig in pairs(PROFIL_WERTE) do
    if werte[k] ~= nil and not gueltig(werte[k]) then return nil end
  end
  if werte == t then
    return { stand = 0, cfg = profilWerte(t), offen = false }
  end
  local offen = t.offen == true
  local stand = t.stand == nil and (offen and 1 or 0) or gueltigerStand(t.stand)
  return { stand = stand, cfg = profilWerte(t.cfg), offen = offen }
end

-- Lokale Kopie lesen (nil, wenn keine oder kaputt)
local function lokalesProfil(uid)
  local ok, p = pcall(function()
    local f = fs.open(lokalerPfad(uid), "r")
    if not f then return nil end
    local text = f.readAll()
    f.close()
    return profilAusText(text)
  end)
  return ok and p or nil
end

-- Lokale Kopie schreiben. Rueckgabe false, wenn das nicht geht (z. B.
-- Platte voll) - der Desktop laeuft trotzdem weiter.
local function lokalSpeichern(uid, p)
  return (pcall(function()
    if not fs.exists(PROFIL_LOKAL) then fs.makeDir(PROFIL_LOKAL) end
    local f = fs.open(lokalerPfad(uid), "w")
    if not f then error("nicht schreibbar", 0) end
    f.write(textutils.serialize({ stand = p.stand, cfg = profilWerte(p.cfg), offen = p.offen == true }))
    f.close()
  end))
end

-- Laufen im aktuellen Kontext, das Zeitlimit setzt der Aufrufer.
-- Speichern erst mit close: Scheitert es, meldet close einen Fehler und
-- auf dem Server bleibt das alte Profil.
local function aufServer(uid, p)
  local dir = "/net/profiles/" .. uid
  if not fs.exists(dir) then fs.makeDir(dir) end
  local text = textutils.serialize({ stand = p.stand, cfg = profilWerte(p.cfg) })
  local f, err = fs.open(dir .. "/desktop.cfg", "w")
  if not f then error(err or "Profil nicht schreibbar", 0) end
  f.write(text)
  f.close()
end

-- Profil vom Server; nil = keins vorhanden. Nicht lesbar: Fehler
local function vomServer(uid)
  local p = "/net/profiles/" .. uid .. "/desktop.cfg"
  if not fs.exists(p) then return nil end
  local f, err = fs.open(p, "r")
  if not f then error(err or "Profil nicht lesbar", 0) end
  local text = f.readAll()
  f.close()
  return profilAusText(text)
end

-- Abgleich mit dem Server (im Zeitlimit): Ist die lokale Kopie offen und
-- neuer als der Server (oder hat der Server keins), wird sie hochgeladen,
-- sonst gilt der Server. Rueckgabe: das gueltige Profil (offen = false)
-- oder nil, wenn es weder auf dem Server noch offen lokal eins gibt.
local function abgleichen(uid, lokal)
  local server = vomServer(uid)
  if lokal and lokal.offen and (not server or lokal.stand > server.stand) then
    aufServer(uid, lokal)
    return { stand = lokal.stand, cfg = lokal.cfg, offen = false }
  end
  if server then server.offen = false end
  return server
end

-- fn mit Zeitlimit; im Hauptprogramm laufen die Dienste (IP-Stack) weiter
local function netzAufgabe(sekunden, fn)
  local ok, ok2, erg = pcall(mitDiensten, function()
    return smbMod.mitZeitlimit(sekunden, fn)
  end, true)
  if ok and ok2 then return true, erg end
  return false, ok and erg or ok2
end

-- Einstellungen geaendert. Rueckgabe false = kein Roaming (lokal speichern)
function profil.speichern()
  local uid = roamingBenutzer()
  if not uid then return false end
  local stand = math.max(os.epoch("utc"), profilStand + 1)
  profilStand = stand
  local p = { stand = stand, cfg = profilWerte(cfg), offen = true }
  lokalSpeichern(uid, p)
  if netzAufgabe(PROFIL_ZEIT, function() aufServer(uid, p) end) then
    -- Nur als hochgeladen vermerken, wenn inzwischen keine neuere
    -- Aenderung kam (z. B. aus einem zweiten Einstellungsfenster)
    if profilStand == stand then
      p.offen = false
      lokalSpeichern(uid, p)
    end
  end
  return true
end

-- Nach jeder Anmeldung: Einstellungen des Rechners, darueber das Profil
function profil.laden()
  cfg = kopie(basisCfg)
  profilStand = 0
  profilFehler = nil
  local uid = roamingBenutzer()
  if not uid then return end
  local lokal = lokalesProfil(uid)
  local ok, p = netzAufgabe(PROFIL_ZEIT, function() return abgleichen(uid, lokal) end)
  if ok and p then lokalSpeichern(uid, p) end
  -- Ohne Server (oder ohne Profil dort) gilt die lokale Kopie
  local quelle = (ok and p) or lokal
  if quelle then
    for k, v in pairs(profilWerte(quelle.cfg)) do cfg[k] = v end
    profilStand = quelle.stand
  end
end

-- Beim Sperren und Abmelden: offene Aenderungen sichern (nur, wenn der
-- Server nichts Neueres hat) und die Datei-Locks freigeben - zusammen
-- hoechstens ABMELDE_ZEIT Sekunden
function profil.sichern()
  if not (adMod and smbMod and adMod.getSession()) then return end
  local uid = roamingBenutzer()
  local lokal = uid and lokalesProfil(uid)
  netzAufgabe(ABMELDE_ZEIT, function()
    if lokal and lokal.offen then
      local ok, p = pcall(abgleichen, uid, lokal)
      if ok and p then lokalSpeichern(uid, p) end
    end
    smbMod.releaseAllLocks()
  end)
end

local function wendeGpoAn()
  if not adMod or not adMod.isLoggedIn() then return end
  local gpo = adMod.getGPO()
  if shell and type(gpo.pathExtra) == "table" then
    local p = shell.path()
    for _, extra in ipairs(gpo.pathExtra) do
      if type(extra) == "string" and not (":" .. p .. ":"):find(":" .. extra .. ":", 1, true) then
        p = p .. ":" .. extra
      end
    end
    shell.setPath(p)
  end
  -- Ein Fehler beim Profil darf den Desktop nicht beenden (die Sitzung
  -- bliebe sonst in der Shell aktiv): dann gelten die Rechner-Einstellungen
  local ok, fehler = pcall(profil.laden)
  if not ok then
    cfg = kopie(basisCfg)
    profilStand = 0
    profilFehler = tostring(fehler)
    netzFehler = "Profil: " .. tostring(fehler)
  end
  neuZeichnen = true
end

-- Modaler Login-/Lock-/UAC-Dialog, der Hintergrunddienste (ipstack) weiterpumpt.
--   nurPruefen = false: Anmeldung (laesst sich nicht abbrechen, auch nicht mit Strg+T)
--   nurPruefen = true:  UAC - gueltig sind der angemeldete Benutzer oder ein Domain Admin
local function adDialog(titel, nurPruefen, grund)
  if not adMod then return true end
  local scAktiv = scMod and proto and scMod.verfuegbar()
  local leserName = scAktiv and select(2, scMod.leser()) or nil

  local function rahmen(fehler)
    term.setBackgroundColor(colors.blue)
    term.clear()
    local bw = math.min(W - 4, 40)
    local bx = math.floor((W - bw) / 2) + 1
    local by = math.max(2, math.floor((H - 11) / 2))
    for y = by, by + 10 do
      term.setCursorPos(bx, y)
      term.setBackgroundColor(y == by and colors.gray or colors.white)
      term.setTextColor(y == by and colors.white or colors.black)
      term.write(y == by and (" " .. titel .. string.rep(" ", bw)):sub(1, bw) or string.rep(" ", bw))
    end
    term.setBackgroundColor(colors.white)
    term.setTextColor(colors.black)
    if grund then
      term.setCursorPos(bx + 2, by + 2)
      term.write(tostring(grund):sub(1, bw - 4))
    end
    if fehler then
      term.setCursorPos(bx + 2, by + 9)
      term.setTextColor(colors.red)
      term.write(tostring(fehler):sub(1, bw - 4))
      term.setTextColor(colors.black)
    end
    return bx, by, bw
  end

  local function hinweisZeile(bx, y, bw, text)
    term.setCursorPos(bx + 2, y)
    term.setBackgroundColor(colors.white)
    term.setTextColor(colors.gray)
    term.write(text:sub(1, bw - 4))
    term.setTextColor(colors.black)
  end

  local function feld(bx, y, bw, label, verdeckt, vorgabe)
    term.setBackgroundColor(colors.white)
    term.setCursorPos(bx + 2, y)
    term.write(label)
    term.setBackgroundColor(colors.lightGray)
    term.write(string.rep(" ", bw - 4 - #label))
    term.setCursorPos(bx + 2 + #label, y)
    term.setCursorBlink(true)
    local wert = read(verdeckt and "*" or nil, nil, nil, vorgabe)
    term.setCursorBlink(false)
    term.setBackgroundColor(colors.white)
    return wert
  end

  -- Wartet, bis eine Karte am Leser unterschrieben hat. Die Challenge wird
  -- vor ihrem Ablauf erneuert, solange niemand eine Karte durchzieht.
  local function warteAufKarte()
    while true do
      local ch = adMod.scChallenge()
      if not ch then
        os.sleep(5)
      else
        local sig, pub = scMod.signiere(proto.scLoginNachricht(ch.domain, ch.challenge), { timeout = 50 })
        if sig then return { ch = ch, sig = sig, pub = pub } end
        if pub ~= "zeit" then os.sleep(2) end
      end
    end
  end

  local function berechtigt(user)
    if not nurPruefen then return true end
    local s = adMod.getSession()
    if s and s.user and user and user.uid == s.user.uid then return true end
    for _, g in ipairs((user and user.groups) or {}) do
      if g == "Domain Admins" then return true end
    end
    return false
  end

  local s = adMod.getSession()
  local defUid = nurPruefen and s and s.user and s.user.uid or nil
  local fehler = nil

  -- Ein Versuch. Rueckgabe: true = ok, false = abgebrochen, nil = nochmal
  local function versuch()
    local bx, by, bw = rahmen(fehler)
    if scAktiv then hinweisZeile(bx, by + 7, bw, "oder Smartcard an den Leser halten") end
    if nurPruefen then hinweisZeile(bx, by + 8, bw, "Leerer Benutzer = Abbrechen") end

    local uid, pw, karte
    local function eingabe()
      uid = feld(bx, by + 3, bw, "Benutzer: ", false, defUid)
      if nurPruefen and (uid == nil or uid == "") then return end
      pw = feld(bx, by + 5, bw, "Passwort: ", true)
    end
    if scAktiv then
      parallel.waitForAny(eingabe, function() karte = warteAufKarte() end)
      scMod.abbrechen()
    else
      eingabe()
    end

    if karte then
      bx, by, bw = rahmen(nil)
      term.setCursorPos(bx + 2, by + 3)
      term.write(("Smartcard " .. karte.pub:sub(1, 12)):sub(1, bw - 4))
      local pin = feld(bx, by + 5, bw, "PIN: ", true)
      if pin == "" then fehler = nil; return nil end
      local ok, res
      if nurPruefen then
        ok, res = adMod.scPruefen(karte.ch, karte.sig, karte.pub, pin)
      else
        ok, res = adMod.scVerify(karte.ch, karte.sig, karte.pub, pin, leserName)
      end
      if ok and berechtigt(nurPruefen and res or nil) then return true end
      fehler = ok and "Keine Berechtigung" or res
      return nil
    end
    if nurPruefen and (uid == nil or uid == "") then return false end
    if not uid or uid == "" then return nil end
    local ok, res
    if nurPruefen then
      ok, res = adMod.verifyPassword(uid, pw)
    else
      ok, res = adMod.login(uid, pw)
    end
    if ok and berechtigt(nurPruefen and res or nil) then return true end
    fehler = ok and "Keine Berechtigung" or res
    return nil
  end

  local co = coroutine.create(function()
    while true do
      local r = versuch()
      if r ~= nil then return r end
    end
  end)

  local vorher = term.redirect(native)
  local okC, filter = coroutine.resume(co)
  while okC and coroutine.status(co) ~= "dead" do
    local e = table.pack(os.pullEventRaw())
    local typ = e[1]
    for _, d in ipairs(dienste) do
      if typ ~= "key" and typ ~= "char" and typ ~= "key_up" and typ ~= "paste"
        and typ:sub(1, 6) ~= "mouse_" then
        fortsetzenDienst(d, e)
      end
    end
    -- Strg+T darf die Anmeldung nicht beenden (sonst Desktop ohne Login)
    if typ == "terminate" and not nurPruefen then
      -- ignorieren
    elseif not filter or typ == filter or typ == "terminate" then
      okC, filter = coroutine.resume(co, table.unpack(e, 1, e.n))
    end
  end
  term.redirect(vorher)
  term.setCursorBlink(false)
  neuZeichnen = true
  if scAktiv then scMod.abbrechen() end
  return okC and filter == true
end

-- Anmeldung erzwingen: wiederholen, bis jemand angemeldet ist
local function anmeldungErzwingen(titel, grund)
  repeat
    adDialog(titel, false, grund)
  until adMod.isLoggedIn()
end

-- Bildschirm sofort abdecken, auch wenn das Sichern noch ein paar Sekunden
-- dauert (z. B. weil der Fileserver nicht antwortet)
local function sperrBild(text)
  native.setBackgroundColor(colors.blue)
  native.clear()
  native.setTextColor(colors.white)
  native.setCursorPos(math.max(1, math.floor((W - #text) / 2) + 1), math.max(1, math.floor(H / 2)))
  native.write(text)
end

-- Abmelden: Roaming-Profil sichern und SMB-Locks freigeben (zusammen
-- hoechstens ABMELDE_ZEIT Sekunden), dann sofort lokal abmelden. Das Token
-- widerruft beim Sperren ein Hintergrunddienst, damit ein nicht erreichbarer
-- DC den Sperrbildschirm nicht aufhaelt. endgueltig = Desktop beenden, Neustart
-- oder Herunterfahren: Widerruf sofort, aber hoechstens WIDERRUF_ZEIT Sekunden.
local WIDERRUF_ZEIT = 3
local function abmelden(endgueltig)
  pcall(profil.sichern)
  local alt = adMod.abmeldenLokal()
  _G.__ad_session = nil
  local token = alt and alt.token
  if not token then return end
  if endgueltig then
    pcall(mitDiensten, function() adMod.widerrufen(token, WIDERRUF_ZEIT) end, true, WIDERRUF_ZEIT + 1)
  else
    starteDienst("widerruf", function() adMod.widerrufen(token) end)
  end
end

local function sitzungsBenutzer()
  local s = adMod and adMod.getSession()
  return s and s.user and s.user.uid or nil
end

-- Alle Fenster beenden (wie der Schliessen-Knopf). Ohne Sitzung: der
-- Aufraeumcode der Programme soll nicht mit den Rechten des Neuen laufen.
local function alleFensterSchliessen()
  local sitzung = _G.__ad_session
  _G.__ad_session = nil
  local liste = {}
  for _, a in ipairs(apps) do liste[#liste + 1] = a end
  for _, a in ipairs(liste) do
    for _ = 1, 3 do
      if a.beendet then break end
      fortsetzen(a, { "terminate", n = 1 })
    end
    entferne(a)
  end
  _G.__ad_session = sitzung
  menueOffen, ziehen, mausZiel = false, nil, nil
end

adSperren = function()
  if not adMod then return end
  sperrBild("Desktop wird gesperrt ...")
  abmelden()
  anmeldungErzwingen("Desktop gesperrt", "Bitte neu anmelden")
  local neu = sitzungsBenutzer()
  if neu ~= angemeldetAls then
    -- Benutzerwechsel: Fenster des Vorgaengers schliessen. Sonst saehe der
    -- Neue dessen Daten und koennte z. B. ein offenes Terminal trotz
    -- Lockdown-GPO weiterbenutzen.
    alleFensterSchliessen()
  end
  angemeldetAls = neu
  wendeGpoAn()
  neuZeichnen = true
  -- Der Sperrdialog hat alle Ereignisse abgeholt, auch den Sekundentakt.
  -- Ohne neuen Timer bliebe die Uhr stehen und ein abgelaufenes Token
  -- wuerde den Desktop nie wieder sperren.
  if uhrTimer then uhrTimer = os.startTimer(1) end
end

-- Vor Neustart und Herunterfahren: Profil sichern, Token widerrufen
adAbmelden = function()
  if adMod and adMod.getSession() then
    sperrBild("Abmelden ...")
    abmelden(true)
  end
end

_G.__ad_sudo = function(grund)
  if not adMod then return true end
  return adDialog("UAC / Berechtigung", true, grund or "Aktion bestaetigen")
end

-- Module per require laden: dofile hat keine package/require-Umgebung,
-- die Module brauchen aber beides.
local function ladeModul(name)
  if not findeApp(name .. ".lua") then return nil end
  local ok, m = pcall(require, name)
  if ok and type(m) == "table" then return m end
  netzFehler = name .. ": " .. tostring(m)
  neuZeichnen = true
end

local function enterpriseStarten()
  if not netz then return end
  if not fs.exists("/etc/ad.cfg") then return end
  adMod = ladeModul("ad_client")
  if not adMod then return end
  proto = ladeModul("ent_proto")
  scMod = ladeModul("smartcard")

  smbMod = ladeModul("smb_client")
  if smbMod then starteDienst("smb", smbMod.daemon) end
  -- Token vor Ablauf erneuern (bei 80 % der Laufzeit); klappt das nicht,
  -- sperrt der Sekundentakt den Desktop wie bisher beim Ablauf
  if adMod.daemon then starteDienst("ad", adMod.daemon) end

  -- Auf DHCP warten (max 3s), falls noch keine IP vorhanden
  if netz.cfg and netz.cfg.dhcp and not netz.meineIp() then
    local t = os.startTimer(3)
    while not netz.meineIp() do
      local e = table.pack(os.pullEventRaw())
      for _, d in ipairs(dienste) do fortsetzenDienst(d, e) end
      if e[1] == "timer" and e[2] == t then break end
    end
  end

  anmeldungErzwingen("Enterprise Login", "Anmeldung an " .. adMod.ladeCfg().domain)
  angemeldetAls = sitzungsBenutzer()
  wendeGpoAn()
end

-- ================= Eingaben verteilen =================
local function anAlle(e)
  for _, d in ipairs(dienste) do fortsetzenDienst(d, e) end
  local f = fokus()
  local liste = {}
  for _, a in ipairs(apps) do liste[#liste + 1] = a end
  local hintergrund = false
  for _, a in ipairs(liste) do
    if fortsetzen(a, e) and a ~= f and not a.minimiert then hintergrund = true end
  end
  -- Ausgaben unsichtbarer Fenster gesammelt nachzeichnen
  if hintergrund and not zeichenTimer then zeichenTimer = os.startTimer(0.2) end
end

local function appUnter(x, y)
  for i = #apps, 1, -1 do
    local a = apps[i]
    if not a.minimiert and x >= a.x and x < a.x + a.w and y >= a.y and y <= a.y + a.h then
      return a
    end
  end
end

local function sendeMaus(app, typ, knopf, x, y)
  if not app or app.beendet then return end
  fortsetzen(app, { typ, knopf, x - app.x + 1, y - app.y, n = 4 })
end

local function menueKlick(y)
  local liste, breite, oben = menueMasse()
  local i = y - oben + 1
  local e = liste[i]
  menueOffen = false
  neuZeichnen = true
  if e and e.aktion then e.aktion() end
end

local function mausKlick(knopf, x, y)
  -- Startmenue
  if menueOffen then
    local _, breite, oben = menueMasse()
    if x <= breite and y >= oben and y < H then menueKlick(y); return end
    menueOffen = false
    neuZeichnen = true
    if y ~= H then return end
  end
  -- Taskleiste
  if y == H then
    if x <= 7 then
      menueOffen = not menueOffen
      menueWahl = 1
      neuZeichnen = true
      return
    end
    for _, k in ipairs(taskKnoepfe) do
      if x >= k.von and x <= k.bis then
        if k.app == fokus() then
          k.app.minimiert = true
          sichtbarkeit()
        else
          nachVorne(k.app)
        end
        neuZeichnen = true
        return
      end
    end
    return
  end
  -- Fenster
  local app = appUnter(x, y)
  if app then
    if app ~= fokus() then nachVorne(app) end
    if y == app.y then
      -- Titelleiste
      if x >= app.x + app.w - 2 then
        -- erst sauber beenden lassen (gibt z. B. Netzwerk-Ports frei)
        for _ = 1, 3 do
          if app.beendet then break end
          fortsetzen(app, { "terminate", n = 1 })
        end
        entferne(app)
        return
      end
      if x == app.x + app.w - 3 then maximieren(app); return end
      if x >= app.x + app.w - 6 and x <= app.x + app.w - 4 then
        app.minimiert = true; sichtbarkeit(); neuZeichnen = true; return
      end
      local jetzt = os.clock()
      if jetzt - letzterKlick.zeit < 0.4 and letzterKlick.y == y then
        maximieren(app)
        letzterKlick.zeit = 0
        return
      end
      letzterKlick = { zeit = jetzt, x = x, y = y }
      ziehen = { app = app, art = "bewegen", dx = x - app.x }
      return
    end
    -- rechte untere Ecke: Groesse aendern
    if x == app.x + app.w - 1 and y == app.y + app.h then
      ziehen = { app = app, art = "groesse" }
      return
    end
    mausZiel = app
    sendeMaus(app, "mouse_click", knopf, x, y)
    return
  end
  -- Desktop-Symbole
  for _, s in ipairs(symbole) do
    if y == s.y and x >= s.von and x <= s.bis then startEintrag(s.eintrag); return end
  end
end

local function mausZiehen(knopf, x, y)
  if ziehen then
    local a = ziehen.app
    if ziehen.art == "bewegen" then
      a.x = x - ziehen.dx
      a.y = y
      a.vorher = nil
    else
      a.w = x - a.x + 1
      a.h = y - a.y
    end
    platziere(a)
    neuZeichnen = true
  elseif mausZiel then
    sendeMaus(mausZiel, "mouse_drag", knopf, x, y)
  end
end

local function mausLos(knopf, x, y)
  if ziehen then
    if ziehen.art == "groesse" then
      local a = ziehen.app
      a.ereignisse[#a.ereignisse + 1] = { "term_resize", n = 1 }
    end
    ziehen = nil
    neuZeichnen = true
  elseif mausZiel then
    sendeMaus(mausZiel, "mouse_up", knopf, x, y)
  end
end

local function menueTaste(k)
  local liste = menueEintraege()
  local function schritt(d)
    repeat
      menueWahl = (menueWahl - 1 + d) % #liste + 1
    until not liste[menueWahl].trenner
  end
  if k == keys.up then schritt(-1)
  elseif k == keys.down then schritt(1)
  elseif k == keys.enter or k == keys.numPadEnter then
    local e = liste[menueWahl]
    menueOffen = false
    if e and e.aktion then e.aktion() end
  elseif k == keys.backspace then
    menueOffen = false
  end
  neuZeichnen = true
end

-- ================= Hauptschleife =================
local alt = { gedrueckt = false, allein = false }

local function hauptschleife()
  -- erst hier starten: der Login-Dialog davor verbraucht sonst den Timer
  uhrTimer = os.startTimer(1)
  zeichneAlles()
  while laeuft do
    local e = table.pack(os.pullEventRaw())
    local typ = e[1]

    if typ == "monitor_touch" and e[2] == monitorName then
      mausKlick(1, e[3], e[4])
      mausLos(1, e[3], e[4])
    elseif typ == "mouse_click" and not monitorName then
      mausKlick(e[2], e[3], e[4])
    elseif typ == "mouse_drag" and not monitorName then
      mausZiehen(e[2], e[3], e[4])
    elseif typ == "mouse_up" and not monitorName then
      mausLos(e[2], e[3], e[4])
    elseif typ == "mouse_scroll" and not monitorName then
      local app = appUnter(e[3], e[4])
      if app and app == fokus() then sendeMaus(app, "mouse_scroll", e[2], e[3], e[4]) end
    elseif typ == "key" or typ == "key_up" or typ == "char" or typ == "paste" then
      -- Alt antippen = Startmenue
      if typ == "key" and (e[2] == keys.leftAlt or e[2] == keys.rightAlt) then
        alt.gedrueckt, alt.allein = true, true
      elseif typ == "key_up" and (e[2] == keys.leftAlt or e[2] == keys.rightAlt) then
        if alt.gedrueckt and alt.allein then
          menueOffen = not menueOffen
          menueWahl = 1
          neuZeichnen = true
        end
        alt.gedrueckt = false
      elseif typ == "key" then
        alt.allein = false
      end
      if menueOffen then
        if typ == "key" and e[2] ~= keys.leftAlt and e[2] ~= keys.rightAlt then menueTaste(e[2]) end
      else
        local f = fokus()
        if f then fortsetzen(f, e) end
      end
    elseif typ == "terminate" then
      local ld = (adMod and adMod.isLoggedIn() and not adMod.isAdmin() and adMod.getGPO().lockdown) or {}
      if not ld.disableTerminate then
        local f = fokus()
        if f then fortsetzen(f, e) end
      end
    elseif typ == "nfc_data" or typ == "peripheral_detach" then
      anAlle(e)
      -- Smartcard-Sitzung: eigene Karte erneut durchziehen oder Leser
      -- entfernen = sofort sperren
      local s = adMod and adMod.getSession()
      if s and s.authMode == "smartcard" and e[2] == s.reader and scMod then
        local _, _, pub = scMod.leseEreignis(e, s.reader)
        if typ == "peripheral_detach" or (pub and pub == s.cardPub) then
          adSperren()
        end
      end
    elseif typ == "timer" and e[2] == uhrTimer then
      uhrTimer = os.startTimer(1)
      -- Token abgelaufen: Desktop sperren statt ohne Sitzung weiterzulaufen
      if adMod and not adMod.isLoggedIn() then adSperren() end
      if not menueOffen then
        zeichneTaskleiste()
        local f = fokus()
        if f and not f.beendet then f.win.restoreCursor() end
      end
      anAlle(e)
    elseif typ == "timer" and e[2] == zeichenTimer then
      zeichenTimer = nil
      neuZeichnen = true
    elseif typ:sub(1, 6) == "mouse_" then
      -- Monitor-Betrieb: Maus des Computers ignorieren
    elseif typ == "desktop_neu" then
      neuZeichnen = true
    elseif typ == "ad_sitzung_erneuert" then
      -- GPO und Gruppen kommen bei der Erneuerung frisch vom DC
      neuZeichnen = true
      anAlle(e)
    elseif typ == "term_resize" or (typ == "monitor_resize" and e[2] == monitorName) then
      W, H = native.getSize()
      for _, a in ipairs(apps) do platziere(a) end
      neuZeichnen = true
      anAlle({ "term_resize", n = 1 })
    else
      anAlle(e)
    end

    -- aufgestaute Ereignisse (z. B. Groessenaenderung) zustellen
    for _, a in ipairs(apps) do
      while #a.ereignisse > 0 do
        fortsetzen(a, table.remove(a.ereignisse, 1))
      end
    end

    if neuZeichnen then zeichneAlles() end
  end
end

netzStarten()
-- Fehler beim Start (auch nach der ersten Anmeldung) wie Fehler in der
-- Hauptschleife: Desktop endet, die Sitzung wird vorher beendet - sonst
-- stuende die Shell mit Token und Erneuerungs-Geheimnis des Benutzers da
local ok, fehler = pcall(enterpriseStarten)
if ok then ok, fehler = pcall(hauptschleife) end
if adAbmelden then pcall(adAbmelden) end
-- Scheiterte schon das Abmelden: wenigstens lokal (das Token laeuft ab, das
-- Erneuerungs-Geheimnis steht nur in der Sitzung)
_G.__ad_session = nil
if netz then netz.dienstStoppen() end
term.redirect(native)
native.setBackgroundColor(colors.black)
native.setTextColor(colors.white)
native.clear()
native.setCursorPos(1, 1)
if not ok then printError("Desktop-Fehler: " .. tostring(fehler)) end
