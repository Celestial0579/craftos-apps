-- fackeln.lua (App) gegen Mock-Turtle, Voxelwelt und Mock-Peripherie.
-- Prueft: Abdeckung (jede Spawnstelle hell), Anzahl gegen Untergrenze,
-- Raeume, Hoehle, vorhandenes Licht, Sprit/Fackeln knapp, Neustart,
-- nichts abgebaut, Trockenlauf, Messung = Rechnung, Nether, Laternen.
local T = require("t")
local M = require("mock_fackeln")
local K = require("fackeln_kern")

local logf = fs.open("/test/fackeln_app.log", "w")
local function log(text)
  logf.writeLine(tostring(text))
  logf.flush()
end

local function sauber()
  for _, p in ipairs({ "/var/fackeln", "/startup/60_fackeln.lua" }) do
    if fs.exists(p) then fs.delete(p) end
  end
end

-- App in eigener Umgebung starten (Turtle und Peripherie aus der Testwelt)
local function app(w, ...)
  local env = setmetatable({}, { __index = _G })
  env.turtle = w.turtle
  env.peripheral = w.peripheral
  env.require = require
  env.package = package
  env.shell = shell
  env.sleep = function() end
  env.read = function() return "j" end
  env.os = setmetatable({
    startTimer = function() return 1 end,
    pullEvent = function() return w:ereignis() end,
  }, { __index = os })
  env.write = function(s) logf.write(tostring(s)) end
  env.print = function(...)
    local t = {}
    for i = 1, select("#", ...) do t[#t + 1] = tostring(select(i, ...)) end
    logf.writeLine("  | " .. table.concat(t, " "))
  end
  local fn, err = loadfile("/Apps/fackeln.lua", nil, env)
  if not fn then return false, err end
  log("> fackeln " .. table.concat({ ... }, " "))
  local ok, res = pcall(fn, ...)
  logf.flush()
  return ok, res
end

local function bericht()
  local r = {}
  if not fs.exists("/var/fackeln/bericht.txt") then return r end
  local f = fs.open("/var/fackeln/bericht.txt", "r")
  local t = f.readAll()
  f.close()
  log(t)
  r.text = t
  r.gesetzt = tonumber(t:match("Gesetzt: (%d+)"))
  r.plan = tonumber(t:match("Plan: (%d+)"))
  r.untergrenze = tonumber(t:match("Untergrenze (%d+)"))
  r.dunkelVorher = tonumber(t:match("Dunkel vorher: (%d+)"))
  r.noch = tonumber(t:match("Noch dunkel: (%d+)"))
  r.status = t:match("Status: ([^\n]+)")
  r.scans = tonumber(t:match("(%d+) Scans"))
  r.fehl = tonumber(t:match("Fehlgeschlagen: (%d+)"))
  local g, h, d = t:match("Messung: (%d+) gleich, (%d+) heller, (%d+) dunkler")
  r.mess = { tonumber(g), tonumber(h), tonumber(d) }
  g, h, d = t:match("Messung danach: (%d+) gleich, (%d+) heller, (%d+) dunkler")
  r.messEnde = { tonumber(g), tonumber(h), tonumber(d) }
  return r
end

local function planLesen()
  if not fs.exists("/var/fackeln/plan") then return nil end
  local f = fs.open("/var/fackeln/plan", "r")
  local t = f.readAll()
  f.close()
  t = t:gsub("\n#ende\n$", "")
  return textutils.unserialize(t)
end

-- ================= Gebiet in Weltkoordinaten =================
local DIR = { [0] = { 0, -1 }, { 1, 0 }, { 0, 1 }, { -1, 0 } }

local function welt(home, lx, ly, lz)
  local fw, rt = DIR[home[4]], DIR[(home[4] + 1) % 4]
  return home[1] + lx * fw[1] + lz * rt[1], home[2] + ly, home[3] + lx * fw[2] + lz * rt[2]
end

-- dunkle Spawnstellen im Gebiet (wie die App es versteht)
local function dunkelImGebiet(w, home, g, ziel)
  local liste = {}
  for lx = g.x1, g.x2 do
    for ly = g.y1, g.y2 do
      for lz = g.z1, g.z2 do
        if not g.r2 or lx * lx + ly * ly + lz * lz <= g.r2 then
          local x, y, z = welt(home, lx, ly, lz)
          if w:spawnplatz(x, y, z) and w:lichtBei(x, y, z) < ziel then
            liste[#liste + 1] = x .. "," .. y .. "," .. z
          end
        end
      end
    end
  end
  return liste
end

local function flaeche(breite, laenge, hoehe)
  hoehe = hoehe or 3
  return { x1 = 0, x2 = laenge - 1, z1 = 0, z2 = breite - 1, y1 = -hoehe, y2 = hoehe }
end

local function kugel(r)
  return { x1 = -r, x2 = r, y1 = -r, y2 = r, z1 = -r, z2 = r, r2 = r * r }
end

-- nichts abgebaut: jeder alte Block steht noch, neu sind nur Lichter
local function unveraendert(vorher, w, erlaubtErsetzt)
  local nachher = w:abbild()
  local fehlt, fremd = 0, 0
  for k, name in pairs(vorher) do
    if nachher[k] ~= name then
      if not (erlaubtErsetzt and (nachher[k] or ""):find("torch")) then fehlt = fehlt + 1 end
    end
  end
  for k, name in pairs(nachher) do
    if vorher[k] == nil and not (name:find("torch") or name:find("lantern")) then fremd = fremd + 1 end
  end
  return fehlt == 0 and fremd == 0, "fehlt " .. fehlt .. ", fremd " .. fremd
end

local function pruefeEnde(name, w, home, g, ziel, vorher, opt)
  opt = opt or {}
  local dunkel = dunkelImGebiet(w, home, g, ziel)
  T.check(name .. ": jede Spawnstelle hell (>= " .. ziel .. ")", #dunkel == 0,
    #dunkel .. " dunkel " .. table.concat(dunkel, " ", 1, math.min(5, #dunkel)))
  T.check(name .. ": nichts zerstoert", #w.zerstoert == 0 and (opt.ersetzen or #w.ersetzt == 0),
    #w.zerstoert .. " zerstoert, " .. #w.ersetzt .. " ersetzt")
  local ok, info = unveraendert(vorher, w, opt.ersetzen)
  T.check(name .. ": kein Block abgebaut", ok, info)
  T.check(name .. ": zurueck am Start", w.t.x == home[1] and w.t.y == home[2] and w.t.z == home[3]
    and w.t.f == home[4], w.t.x .. "," .. w.t.y .. "," .. w.t.z .. " f" .. w.t.f)
  T.check(name .. ": Autostart entfernt", not fs.exists("/startup/60_fackeln.lua"))
  T.check(name .. ": Zustand aufgeraeumt", not fs.exists("/var/fackeln/auftrag")
    and not fs.exists("/var/fackeln/pos") and fs.exists("/var/fackeln/bericht.txt"))
  local r = bericht()
  T.check(name .. ": Bericht zaehlt richtig", r.gesetzt == #w.gesetzt, tostring(r.gesetzt) .. " vs " .. #w.gesetzt)
  T.check(name .. ": Status fertig", r.status == "fertig", r.status)
  return r
end

-- ================= Welten =================
local function wiese(gx, gz)
  local w = M.welt(0, 0, 0, gx + 4, 8, gz + 4)
  w:fuelle(0, 0, 0, gx + 4, 0, gz + 4, "minecraft:stone")
  w:fuelle(0, 1, 0, gx + 4, 1, gz + 4, "minecraft:grass_block")
  return w
end

local function startAuf(w, home, fackeln, kohle)
  w:stelle(home[1], home[2], home[3], home[4])
  local d = DIR[(home[4] + 2) % 4]
  w:setze(home[1] + d[1], home[2], home[3] + d[2], "minecraft:chest")
  if fackeln and fackeln > 0 then w:gib("minecraft:torch", fackeln, 1) end
  if kohle and kohle > 0 then w:gib("minecraft:coal", kohle, 5) end
  return home[1] + d[1], home[2], home[3] + d[2]
end

-- ================= Tests =================
T.lauf(function()
  -- Laufzeit je Teil (fuer die CI-Grenze von 300 s)
  local uhr, zeiten = os.clock(), {}
  local function zeit(name)
    local jetzt = os.clock()
    zeiten[#zeiten + 1] = string.format("%s %.0f", name, jetzt - uhr)
    uhr = jetzt
  end

  -- ---------- Rechenkern ----------
  do
    local ok = true
    for _, p in ipairs({ { 0, 0, 0 }, { -5, 3, 7 }, { 100, -60, -2000 }, { -2047, 2047, 0 } }) do
      local x, y, z = K.koord(K.schluessel(p[1], p[2], p[3]))
      if x ~= p[1] or y ~= p[2] or z ~= p[3] then ok = false end
    end
    T.check("Kern: Schluessel hin und zurueck", ok)

    -- Rautengitter: Radius 13 -> 365 Zellen je Raute, lueckenlos
    local R = 13
    local N, m = 2 * R * R + 2 * R + 1, 2 * R + 1
    local deck, doppelt, luecke = {}, 0, 0
    for x = -60, 60 do
      for z = -60, 60 do
        if (z + m * x) % N == 0 then
          for dx = -R, R do
            for dz = -(R - math.abs(dx)), R - math.abs(dx) do
              local k = (x + dx) .. "," .. (z + dz)
              deck[k] = (deck[k] or 0) + 1
            end
          end
        end
      end
    end
    for x = -20, 20 do
      for z = -20, 20 do
        local n = deck[x .. "," .. z] or 0
        if n == 0 then luecke = luecke + 1 elseif n > 1 then doppelt = doppelt + 1 end
      end
    end
    T.check("Kern: Raute hat 365 Zellen (R=13)", N == 365, N)
    T.check("Kern: Rautengitter pflastert lueckenlos", luecke == 0 and doppelt == 0,
      luecke .. " Luecken, " .. doppelt .. " doppelt")

    -- Klassen
    local function kl(n, st, tags) return K.KL[K.klasse(n, st or {}, tags or {})] end
    local fa = kl("minecraft:torch")
    T.check("Kern: Fackel leuchtet 14, Licht geht durch", fa.licht == 14 and fa.durch and fa.eigen and not fa.voll)
    local gl = kl("minecraft:glass")
    T.check("Kern: Glas laesst Licht durch, kein Spawnboden, haelt Fackel",
      gl.durch and gl.voll and not gl.boden and gl.haelt and gl.wand)
    local lb = kl("minecraft:oak_leaves", {}, { ["minecraft:leaves"] = true })
    T.check("Kern: Laub - Licht durch, kein Halt, kein Spawn", lb.durch and not lb.haelt and not lb.wand
      and not lb.boden)
    local gr = kl("minecraft:short_grass", {}, { ["minecraft:replaceable"] = true })
    T.check("Kern: Gras - Spawnzelle, ersetzbar", gr.spawnzelle and gr.ersetzbar and gr.durch and not gr.luft)
    local st = kl("minecraft:stone")
    T.check("Kern: Stein - dicht, Boden, haelt", st.voll and not st.durch and st.boden and st.haelt and st.wand)
    local sb = kl("minecraft:oak_slab", { type = "bottom" })
    local so = kl("minecraft:oak_slab", { type = "top" })
    T.check("Kern: Stufe unten kein Spawnboden, oben schon", not sb.boden and so.boden and not sb.haelt)
    T.check("Kern: Packeis ist Spawnboden", kl("minecraft:packed_ice").boden)
    T.check("Kern: Eis ist kein Spawnboden", not kl("minecraft:ice").boden and kl("minecraft:ice").durch)
    T.check("Kern: Wasser fluessig, keine Spawnzelle", kl("minecraft:water").fluessig
      and not kl("minecraft:water").spawnzelle)
    local rl = kl("minecraft:redstone_lamp", { lit = true })
    T.check("Kern: an/aus-Lichter zaehlen 0 (sicher)", rl.licht == 0)
    T.check("Kern: Seelaterne 15, Glowstone 15", kl("minecraft:sea_lantern").licht == 15
      and kl("minecraft:glowstone").licht == 15)
    T.check("Kern: unbekannter Mod-Block dicht", kl("irgendeinmod:ding").voll
      and not kl("irgendeinmod:ding").durch)
    local z8 = K.zielFuerDimension("minecraft:the_nether")
    T.check("Kern: Nether braucht Licht 8", z8 == 8)

    -- Lichtfeld: Fackel im Freien
    local wl = {}
    for x = -16, 16 do
      for z = -16, 16 do
        wl[K.schluessel(x, 0, z)] = K.LUFT
        wl[K.schluessel(x, -1, z)] = K.klasse("minecraft:stone")
      end
    end
    wl[K.schluessel(0, 0, 0)] = K.klasse("minecraft:torch")
    local L = K.lichtfeld(wl)
    T.check("Kern: Licht faellt je Block um 1", L[K.schluessel(5, 0, 0)] == 9 and L[K.schluessel(3, 0, 4)] == 7
      and L[K.schluessel(13, 0, 0)] == 1 and (L[K.schluessel(14, 0, 0)] or 0) == 0)

    -- Karte speichern und lesen
    local txt = K.karteText(wl)
    local w2 = K.karteLesen(txt)
    local gleich = true
    for k, id in pairs(wl) do
      if w2[k] ~= id then gleich = false end
    end
    for k in pairs(w2) do
      if not wl[k] then gleich = false end
    end
    T.check("Kern: Karte hin und zurueck", gleich, #txt .. " Zeichen")

    -- Optimierung gegen Brute Force (kleine Zufallsfaelle)
    local rnd = K.zufall(4242)
    local gleichOpt, schlechter, schlimmst = 0, 0, 0
    for fall = 1, 25 do
      local nC, nD = 10, 24
      local cov, covBy, C, D = {}, {}, {}, {}
      for si = 1, nD do covBy[si] = {}; D[si] = K.schluessel(si, 0, 0) end
      for ci = 1, nC do
        C[ci] = { k = K.schluessel(ci, 1, 0), stellen = {} }
        cov[ci] = {}
        for si = 1, nD do
          if rnd(100) <= 22 then
            cov[ci][#cov[ci] + 1] = si
            covBy[si][#covBy[si] + 1] = ci
          end
        end
      end
      local wahl = K.optimiere(D, C, cov, covBy, 3, { gitter = false, seed = fall })
      local deckt = K.deckt(wahl, cov, covBy)
      -- bestes Ergebnis durch Ausprobieren aller Teilmengen
      local best = math.huge
      for maske = 0, 2 ^ nC - 1 do
        local n, sel, mm = 0, {}, maske
        for ci = 1, nC do
          if mm % 2 == 1 then n = n + 1; sel[#sel + 1] = ci end
          mm = math.floor(mm / 2)
        end
        if n < best and K.deckt(sel, cov, covBy) then best = n end
      end
      if not deckt then schlimmst = 99 end
      if #wahl == best then gleichOpt = gleichOpt + 1 else schlechter = schlechter + 1 end
      schlimmst = math.max(schlimmst, #wahl - best)
      if fall % 5 == 0 then os.queueEvent("x"); os.pullEvent("x") end
    end
    T.check("Kern: Optimierung deckt alles, hoechstens 1 ueber Optimum", schlimmst <= 1,
      gleichOpt .. " optimal, " .. schlechter .. " schlechter")
    T.check("Kern: Optimierung meist optimal (>= 80 %)", gleichOpt >= 20, gleichOpt .. "/25")

    -- Freie Flaeche 41x41: Anzahl gegen Untergrenze
    local wf = {}
    local G = 40
    for x = -1, G + 1 do
      for z = -1, G + 1 do
        wf[K.schluessel(x, -1, z)] = K.klasse("minecraft:grass_block")
        for y = 0, 2 do wf[K.schluessel(x, y, z)] = K.LUFT end
      end
    end
    local b = { x1 = 0, x2 = G, z1 = 0, z2 = G, y1 = 0, y2 = 2 }
    local S = K.spawnstellen(wf, b)
    local erreichbar = K.wege(wf, K.schluessel(0, 0, 0), nil, nil, b)
    local Ck = K.kandidaten(wf, b, "fackel", erreichbar, {})
    local covF, covByF = K.abdeckungen(wf, Ck, S, 13, { x1 = -1, x2 = G + 1, z1 = -1, z2 = G + 1, y1 = -1, y2 = 3 })
    local wahlF, info = K.optimiere(S, Ck, covF, covByF, 13, {})
    T.log(string.format("Flaeche 41x41: %d Stellen, Plan %d, Untergrenze %d, gierig %d, gitter %s",
      #S, info.ergebnis, info.untergrenze, info.gierig, tostring(info.gitter)))
    T.check("Kern: Flaeche 41x41 voll gedeckt", K.deckt(wahlF, covF, covByF))
    T.check("Kern: Flaeche 41x41 nah an Untergrenze (<= 1.6x)", info.ergebnis <= math.ceil(info.untergrenze * 1.6),
      info.ergebnis .. " vs " .. info.untergrenze)
    T.check("Kern: Flaeche nicht schlechter als gierig", info.ergebnis <= info.gierig)
  end

  zeit("Kern")

  -- ---------- 1. Freie Flaeche, ohne Scanner (inspect) ----------
  do
    sauber()
    local w = wiese(18, 16)
    local home = { 2, 2, 2, 1 }   -- Blick nach Osten
    startAuf(w, home, 64, 0)
    for _, p in ipairs({ { 5, 4 }, { 9, 12 }, { 14, 6 }, { 17, 15 } }) do
      w:setze(p[1], 2, p[2], "minecraft:short_grass")
    end
    w:setze(11, 2, 9, "minecraft:poppy")
    local vorher = w:abbild()
    local ok, err = app(w, "flaeche", "16", "18", "ja")
    T.check("Wiese: App laeuft ohne Fehler", ok, err)
    local r = pruefeEnde("Wiese", w, home, flaeche(16, 18), 1, vorher)
    T.check("Wiese: Fackeln nahe Untergrenze", r.plan and r.untergrenze and r.plan <= r.untergrenze + 2,
      tostring(r.plan) .. " vs " .. tostring(r.untergrenze))
    T.log("Wiese: " .. #w.gesetzt .. " Fackeln, " .. (w.schritte or 0) .. " Schritte, "
      .. (w.drehungen or 0) .. " Drehungen, Sprit " .. w.fuel)
  end

  zeit("Wiese")

  -- ---------- 2. Raeume mit Waenden (inspect) ----------
  do
    sauber()
    local w = M.welt(0, 0, 0, 20, 9, 20)
    w:fuelle(0, 0, 0, 20, 1, 20, "minecraft:stone")
    w:fuelle(6, 2, 4, 14, 4, 14, "minecraft:oak_planks")
    w:fuelle(7, 2, 5, 13, 4, 13, nil)
    w:fuelle(6, 5, 4, 14, 5, 14, "minecraft:oak_planks")
    w:fuelle(10, 2, 5, 10, 4, 13, "minecraft:oak_planks")
    w:setze(10, 2, 9, nil); w:setze(10, 3, 9, nil)       -- Tuer innen
    w:setze(6, 2, 9, nil); w:setze(6, 3, 9, nil)         -- Haustuer
    w:setze(14, 3, 7, "minecraft:glass")                 -- Fenster
    local home = { 2, 2, 2, 1 }
    startAuf(w, home, 64, 0)
    local function dunkelImHaus()
      local n = 0
      for x = 7, 13 do
        for z = 5, 13 do
          if w:spawnplatz(x, 2, z) and w:lichtBei(x, 2, z) < 1 then n = n + 1 end
        end
      end
      return n
    end
    local hausVorher = dunkelImHaus()
    local vorher = w:abbild()
    local ok, err = app(w, "flaeche", "16", "16", "ja")
    T.check("Raeume: App laeuft ohne Fehler", ok, err)
    local r = pruefeEnde("Raeume", w, home, flaeche(16, 16), 1, vorher)
    T.check("Raeume: beide Raeume waren dunkel, jetzt hell", hausVorher > 0 and dunkelImHaus() == 0,
      hausVorher .. " -> " .. dunkelImHaus())
    T.check("Raeume: Plan klein", (r.plan or 99) <= 8, r.plan)
  end

  zeit("Raeume")

  -- ---------- 3. Hoehle (inspect, Kugel) ----------
  do
    sauber()
    local w = M.welt(0, 0, 0, 30, 14, 30)
    w:fuelle(0, 0, 0, 30, 14, 30, "minecraft:stone")
    local function gang(x1, y1, z1, x2, y2, z2) w:fuelle(x1, y1, z1, x2, y2, z2, nil) end
    gang(5, 5, 15, 25, 6, 15)        -- Hauptgang, 2 hoch
    gang(15, 5, 5, 15, 7, 14)        -- Seitengang nach Norden, 3 hoch
    w:fuelle(20, 5, 15, 25, 5, 15, "minecraft:stone")
    gang(20, 6, 15, 25, 7, 15)       -- Stufe hoch
    gang(8, 3, 15, 10, 6, 15)        -- Grube
    gang(10, 5, 16, 14, 7, 20)       -- Kammer
    gang(16, 5, 18, 22, 5, 18)       -- Kriechgang (1 hoch, kein Spawn)
    gang(14, 5, 18, 15, 5, 18)
    local home = { 15, 5, 15, 0 }    -- Blick nach Norden, Truhe darunter
    w:stelle(15, 5, 15, 0)
    w:setze(15, 4, 15, "minecraft:chest")
    w:gib("minecraft:torch", 64, 1)
    local vorher = w:abbild()
    local ok, err = app(w, "hoehle", "10", "ja")
    T.check("Hoehle: App laeuft ohne Fehler", ok, err)
    pruefeEnde("Hoehle", w, home, kugel(10), 1, vorher)
  end

  zeit("Hoehle")

  -- ---------- 4. Vorhandenes Licht wird mitgerechnet ----------
  do
    sauber()
    local w = wiese(18, 16)
    local home = { 2, 2, 2, 1 }
    startAuf(w, home, 64, 0)
    w:setze(8, 2, 6, "minecraft:torch")
    w:setze(16, 1, 12, "minecraft:glowstone")
    w:fuelle(4, 1, 14, 5, 1, 15, "minecraft:lava")
    local vorher = w:abbild()
    local dunkelVorher = #dunkelImGebiet(w, home, flaeche(16, 18), 1)
    local ok, err = app(w, "flaeche", "16", "18", "ja")
    T.check("Licht da: App laeuft ohne Fehler", ok, err)
    local r = pruefeEnde("Licht da", w, home, flaeche(16, 18), 1, vorher)
    T.check("Licht da: nur dunkle Stellen gezaehlt", r.dunkelVorher == dunkelVorher,
      tostring(r.dunkelVorher) .. " vs " .. dunkelVorher)
    T.check("Licht da: weniger Fackeln als ohne", #w.gesetzt <= 2, #w.gesetzt)
  end

  zeit("Licht")

  -- ---------- 5. Geo Scanner + Detector: Messung = Rechnung ----------
  do
    sauber()
    local w = wiese(18, 16)
    local home = { 19, 2, 2, 2 }  -- Blick nach Sueden, rechts = Westen
    w.upgrades = { left = "geo_scanner", right = "environment_detector" }
    startAuf(w, home, 64, 0)
    w:setze(6, 2, 10, "minecraft:torch")
    w:setze(12, 1, 5, "minecraft:glowstone")
    w:fuelle(9, 2, 14, 9, 4, 18, "minecraft:glass")
    w:fuelle(12, 2, 12, 13, 3, 13, "minecraft:oak_leaves")
    w:setze(5, 2, 16, "minecraft:water")
    local vorher = w:abbild()
    local ok, err = app(w, "flaeche", "16", "18", "ja")
    T.check("Scanner: App laeuft ohne Fehler", ok, err)
    local r = pruefeEnde("Scanner", w, home, flaeche(16, 18), 1, vorher)
    T.check("Scanner: Scans benutzt", (r.scans or 0) > 0 and w.scans > 0, w.scans)
    T.check("Scanner: Messung = Rechnung (vorher)", r.mess[1] and r.mess[1] > 0 and r.mess[2] == 0
      and r.mess[3] == 0, table.concat(r.mess, "/"))
    T.check("Scanner: Messung = Rechnung (nachher)", r.messEnde[1] and r.messEnde[1] > 0
      and r.messEnde[3] == 0, table.concat(r.messEnde, "/"))
  end

  zeit("Scanner")

  -- ---------- 6. Sprit und Fackeln knapp ----------
  do
    sauber()
    local w = wiese(14, 14)
    local home = { 2, 2, 2, 1 }
    local tx, ty, tz = startAuf(w, home, 0, 0)
    w.fuel = 60
    w:inTruhe(tx, ty, tz, "minecraft:coal", 20)
    w:inTruhe(tx, ty, tz, "minecraft:torch", 1)
    local nachgelegt = false
    w.beiWarten = function(wl)
      if not nachgelegt then
        nachgelegt = true
        wl:inTruhe(tx, ty, tz, "minecraft:torch", 16)
        return true
      end
      return false
    end
    local vorher = w:abbild()
    local ok, err = app(w, "flaeche", "14", "14", "ja")
    T.check("Knapp: App laeuft ohne Fehler", ok, err)
    pruefeEnde("Knapp", w, home, flaeche(14, 14), 1, vorher)
    T.check("Knapp: Kohle aus der Truhe getankt", w:zaehleTruhe(tx, ty, tz, "minecraft:coal") < 20,
      w:zaehleTruhe(tx, ty, tz, "minecraft:coal"))
    T.check("Knapp: hat auf Fackeln gewartet", nachgelegt and w.warten >= 1, w.warten)
  end

  zeit("Knapp")

  -- ---------- 7. Nichts abbauen: Gras, Schnee, Wasser, Schutzgebiete ----------
  do
    sauber()
    local w = wiese(14, 14)
    local home = { 2, 2, 2, 1 }
    startAuf(w, home, 64, 0)
    for x = 4, 12, 2 do w:setze(x, 2, 6, "minecraft:short_grass") end
    for z = 3, 12 do w:setze(9, 2, z, "minecraft:snow") end
    w:fuelle(12, 1, 10, 13, 1, 11, "minecraft:water")
    -- ein Feld darf man nicht betreten
    w.kein_zutritt[M.key(5, 2, 5)] = true
    local vorher = w:abbild()
    -- erst planen, dann genau die geplanten Plaetze sperren: Claim (Setzen
    -- geht nicht) und Spawnschutz (abwechselnd)
    local ok, err = app(w, "plan", "flaeche", "14", "14", "ja")
    T.check("Schutz: Plan laeuft", ok, err)
    local plan = planLesen()
    local n = 0
    for i, a in ipairs(plan and plan.aufgaben or {}) do
      local x, y, z = welt(home, K.koord(a.k))
      if i % 2 == 1 then w.claim[M.key(x, y, z)] = true else w.spawnschutz[M.key(x, y, z)] = true end
      n = n + 1
    end
    T.check("Schutz: geplante Plaetze gesperrt", n >= 1, n)
    ok, err = app(w, "setzen", "ja")
    T.check("Schutz: App laeuft ohne Fehler", ok, err)
    local r = pruefeEnde("Schutz", w, home, flaeche(14, 14), 1, vorher)
    T.check("Schutz: Fehlschlaege gemeldet", (r.fehl or 0) >= 1, r.fehl)
  end

  zeit("Schutz")

  -- ---------- 8. Trockenlauf, dann setzen ----------
  do
    sauber()
    local w = wiese(14, 14)
    local home = { 2, 2, 2, 3 }   -- Blick nach Westen
    w:stelle(16, 2, 16, 3)
    home = { 16, 2, 16, 3 }
    w:setze(17, 2, 16, "minecraft:chest")
    w:gib("minecraft:torch", 64, 1)
    local vorher = w:abbild()
    local ok, err = app(w, "plan", "flaeche", "12", "13", "ja")
    T.check("Plan: App laeuft ohne Fehler", ok, err)
    T.check("Plan: nichts gesetzt", #w.gesetzt == 0, #w.gesetzt)
    T.check("Plan: zurueck am Start", w.t.x == 16 and w.t.y == 2 and w.t.z == 16 and w.t.f == 3)
    T.check("Plan: Plan gespeichert", fs.exists("/var/fackeln/plan"))
    local r = bericht()
    T.check("Plan: Bericht 'geplant'", r.status == "geplant", r.status)
    T.check("Plan: kein Autostart", not fs.exists("/startup/60_fackeln.lua"))
    ok, err = app(w, "setzen", "ja")
    T.check("Plan: setzen laeuft", ok, err)
    local r2 = pruefeEnde("Plan", w, home, flaeche(12, 13), 1, vorher)
    T.check("Plan: genau der Plan gesetzt", r.plan == #w.gesetzt or (r2.gesetzt or 0) >= (r.plan or 0),
      tostring(r.plan) .. " geplant, " .. #w.gesetzt .. " gesetzt")
  end

  zeit("Plan")

  -- ---------- 9. Neustart mitten in der Arbeit ----------
  local function neustartFall(name, opt)
    sauber()
    local w = wiese(12, 12)
    local home = opt.home or { 2, 2, 2, 1 }
    if opt.scanner then w.upgrades = { left = "geo_scanner" } end
    if opt.unbegrenzt then w.unbegrenzt = true end
    startAuf(w, home, 64, 0)
    -- Merkmale, damit die Umgebung eindeutig ist
    w:setze(4, 2, 3, "minecraft:cobblestone")
    w:setze(7, 2, 8, "minecraft:cobblestone")
    w:setze(3, 2, 10, "minecraft:cobblestone")
    w:setze(11, 2, 4, "minecraft:cobblestone")
    local vorher = w:abbild()
    local args = { "flaeche", "12", "12", "ja" }
    local abstuerze, laeufe = 0, 0
    for i, a in ipairs(opt.absturz) do
      w.befehle = 0
      w.absturz = { nach = a, wann = opt.wann or "nach" }
      local ok, err = app(w, table.unpack(args))
      laeufe = laeufe + 1
      if not ok and tostring(err):find("MOCK_ABSTURZ") then abstuerze = abstuerze + 1 end
      args = { "weiter", "ja" }
      if i == 1 then
        T.check(name .. ": Autostart angelegt", fs.exists("/startup/60_fackeln.lua"))
      end
    end
    w.absturz = nil
    local ok, err = app(w, table.unpack(args))
    T.check(name .. ": nach Neustart fertig", ok, err)
    T.check(name .. ": Abstuerze passiert", abstuerze == #opt.absturz, abstuerze)
    local r = pruefeEnde(name, w, home, flaeche(12, 12), 1, vorher)
    T.check(name .. ": nicht mehr als geplant gesetzt", #w.gesetzt <= (r.plan or 0) + 2,
      #w.gesetzt .. " vs Plan " .. tostring(r.plan))
  end
  neustartFall("Neustart Bewegung", { absturz = { 60, 50, 80, 40 }, wann = "nach" })
  neustartFall("Neustart vorher", { absturz = { 45, 70, 30 }, wann = "vor" })
  neustartFall("Neustart Scanner", { absturz = { 3, 6, 4 }, wann = "nach", scanner = true,
    home = { 14, 2, 2, 2 } })
  neustartFall("Neustart ohne Sprit", { absturz = { 50, 60 }, wann = "nach", unbegrenzt = true })

  zeit("Neustart")

  -- ---------- 10. Unklare Richtung -> anhalten, 'zuhause' hilft ----------
  -- Freie Wiese ohne jedes Merkmal (auch keine Truhe): nach einem Absturz
  -- beim Drehen unterwegs ist die Blickrichtung nicht zu klaeren. Die
  -- Turtle darf dann nicht raten, sondern haelt an.
  do
    sauber()
    local w = wiese(12, 12)
    local home = { 2, 2, 2, 1 }
    w:stelle(home[1], home[2], home[3], home[4])
    w:gib("minecraft:torch", 64, 1)
    local vorher = w:abbild()
    -- Absturz direkt nach der ersten Rechtsdrehung abseits vom Start
    local orig = w.turtle.turnRight
    local scharf = true
    w.turtle.turnRight = function()
      if scharf and (w.t.x ~= home[1] or w.t.z ~= home[3]) then
        scharf = false
        w.absturz = { nach = w.befehle + 1, wann = "nach" }
      end
      return orig()
    end
    w.befehle = 0
    local ok, err = app(w, "flaeche", "12", "12", "ja")
    w.turtle.turnRight = orig
    w.absturz = nil
    T.check("Zuhause: Absturz beim Drehen", not ok and tostring(err):find("MOCK_ABSTURZ") ~= nil, err)
    local x0, z0, f0 = w.t.x, w.t.z, w.t.f
    ok, err = app(w, "weiter", "ja")
    T.check("Zuhause: haelt an statt zu raten", ok and err == false and fs.exists("/var/fackeln/auftrag"),
      tostring(ok) .. " " .. tostring(err))
    T.check("Zuhause: bleibt dabei stehen", w.t.x == x0 and w.t.z == z0,
      w.t.x .. "," .. w.t.z .. " f" .. w.t.f .. " statt " .. x0 .. "," .. z0 .. " f" .. f0)
    -- Turtle von Hand zum Start, dann 'zuhause' und weiter
    w:stelle(home[1], home[2], home[3], home[4])
    app(w, "zuhause")
    ok, err = app(w, "weiter", "ja")
    T.check("Zuhause: Auftrag beendet", ok and not fs.exists("/var/fackeln/auftrag"), err)
    pruefeEnde("Zuhause", w, home, flaeche(12, 12), 1, vorher)
  end

  zeit("Zuhause")

  -- ---------- 11. Nether: Ziel 8 (Detector erkennt Dimension) ----------
  do
    sauber()
    local w = M.welt(0, 0, 0, 16, 8, 16)
    w:fuelle(0, 0, 0, 16, 1, 16, "minecraft:cobblestone")
    w.upgrades = { right = "environment_detector" }
    w.dimension = "minecraft:the_nether"
    local home = { 2, 2, 2, 1 }
    startAuf(w, home, 64, 0)
    local vorher = w:abbild()
    local ok, err = app(w, "flaeche", "12", "12", "ja")
    T.check("Nether: App laeuft ohne Fehler", ok, err)
    local r = pruefeEnde("Nether", w, home, flaeche(12, 12), 8, vorher)
    T.check("Nether: Ziel 8 erkannt", r.text and r.text:find("Ziel: Blocklicht 8", 1, true) ~= nil)
  end

  zeit("Nether")

  -- ---------- 12. Laternen ----------
  do
    sauber()
    local w = wiese(14, 14)
    local home = { 2, 2, 2, 1 }
    w:stelle(2, 2, 2, 1)
    w:setze(1, 2, 2, "minecraft:chest")
    w:gib("minecraft:lantern", 32, 1)
    local vorher = w:abbild()
    local ok, err = app(w, "flaeche", "14", "14", "licht=laterne", "ja")
    T.check("Laterne: App laeuft ohne Fehler", ok, err)
    pruefeEnde("Laterne", w, home, flaeche(14, 14), 1, vorher)
    local alle = #w.gesetzt > 0
    for _, g in ipairs(w.gesetzt) do
      if g[4] ~= "minecraft:lantern" then alle = false end
    end
    T.check("Laterne: nur Laternen gesetzt", alle)
  end

  zeit("Laterne")

  -- ---------- 13. ersetzen: Gras darf weichen ----------
  do
    sauber()
    local w = wiese(12, 12)
    local home = { 2, 2, 2, 1 }
    startAuf(w, home, 64, 0)
    for x = 2, 13 do
      for z = 2, 13 do
        if (x + z) % 2 == 0 and not (x == 2 and z == 2) then w:setze(x, 2, z, "minecraft:short_grass") end
      end
    end
    local vorher = w:abbild()
    local ok, err = app(w, "flaeche", "12", "12", "ersetzen", "ja")
    T.check("Ersetzen: App laeuft ohne Fehler", ok, err)
    pruefeEnde("Ersetzen", w, home, flaeche(12, 12), 1, vorher, { ersetzen = true })
    local nurGras = true
    for _, e in ipairs(w.ersetzt) do
      if e[4] ~= "minecraft:short_grass" then nurGras = false end
    end
    T.check("Ersetzen: nur Gras ersetzt", nurGras)
  end

  zeit("Ersetzen")
  T.log("Laufzeit (s): " .. table.concat(zeiten, ", "))
  sauber()
  logf.close()
end)
