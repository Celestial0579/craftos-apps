-- tests/lib/mock_fackeln.lua - Testwelt fuer fackeln.lua (nur fuer Tests)
--
-- Eine kleine Voxelwelt mit eigener, Minecraft-naher Licht- und
-- Spawnrechnung (unabhaengig vom Rechenkern der App), dazu eine Turtle
-- nach den Regeln von CC:Tweaked 1.120 (Bewegen, Setzen, Inspect,
-- Inventar, Sprit), Truhen als Peripherie, Environment Detector und
-- Geo Scanner wie in Advanced Peripherals 0.8.2a.
--
-- Koordinaten: absolute Weltkoordinaten. Blickrichtung 0 = Norden (-z),
-- 1 = Osten (+x), 2 = Sueden (+z), 3 = Westen (-x).

local M = {}

-- ================= Bloecke (Wahrheit fuer die Tests) =================
-- dicht: haelt Licht auf; licht: Leuchtkraft; fest: volle Kollision
-- oben/seite/unten: diese Flaeche traegt Fackel oder Laterne
-- boden: Monster koennen darauf spawnen; frei: Monster koennen darin stehen
-- ersetzbar: Turtle zerstoert es beim Hineinfahren
local function voll(extra)
  local t = { dicht = true, fest = true, oben = true, seite = true, unten = true, boden = true }
  for k, v in pairs(extra or {}) do t[k] = v end
  return t
end

M.ARTEN = {
  ["minecraft:stone"] = voll(),
  ["minecraft:dirt"] = voll(),
  ["minecraft:grass_block"] = voll(),
  ["minecraft:cobblestone"] = voll(),
  ["minecraft:oak_planks"] = voll(),
  ["minecraft:packed_ice"] = voll(),
  ["minecraft:bedrock"] = voll({ boden = false }),
  ["minecraft:glowstone"] = voll({ licht = 15, boden = false }),
  ["minecraft:redstone_lamp"] = voll({ boden = true }),       -- licht je nach state.lit
  ["minecraft:glass"] = voll({ dicht = false, boden = false }),
  ["minecraft:oak_leaves"] = { fest = true, tags = { ["minecraft:leaves"] = true } },
  ["minecraft:water"] = { fluessig = true, ersetzbar = true },
  ["minecraft:lava"] = { fluessig = true, ersetzbar = true, licht = 15 },
  ["minecraft:short_grass"] = { ersetzbar = true, frei = true, tags = { ["minecraft:replaceable"] = true } },
  ["minecraft:poppy"] = { frei = true, tags = { ["minecraft:small_flowers"] = true } },
  ["minecraft:snow"] = { ersetzbar = true, frei = true },
  ["minecraft:torch"] = { licht = 14 },
  ["minecraft:wall_torch"] = { licht = 14 },
  ["minecraft:soul_torch"] = { licht = 10 },
  ["minecraft:soul_wall_torch"] = { licht = 10 },
  ["minecraft:lantern"] = { licht = 15 },
  ["minecraft:soul_lantern"] = { licht = 10 },
  ["minecraft:oak_fence"] = { oben = true, unten = true },
  ["minecraft:chest"] = {},
}

local LICHT_ITEM = {
  ["minecraft:torch"] = { block = "minecraft:torch", wand = "minecraft:wall_torch", art = "fackel" },
  ["minecraft:soul_torch"] = { block = "minecraft:soul_torch", wand = "minecraft:soul_wall_torch", art = "fackel" },
  ["minecraft:lantern"] = { block = "minecraft:lantern", art = "laterne" },
  ["minecraft:soul_lantern"] = { block = "minecraft:soul_lantern", art = "laterne" },
}

local BRENNWERT = { ["minecraft:coal"] = 80, ["minecraft:charcoal"] = 80 }

local DIR = { [0] = { 0, -1 }, { 1, 0 }, { 0, 1 }, { -1, 0 } }

local OFF = 2048
local function key(x, y, z) return ((x + OFF) * 4096 + (y + OFF)) * 4096 + (z + OFF) end
local function koord(k)
  local z = k % 4096
  k = (k - z) / 4096
  local y = k % 4096
  local x = (k - y) / 4096
  return x - OFF, y - OFF, z - OFF
end
M.key, M.koord = key, koord

local function kopie(t)
  if type(t) ~= "table" then return t end
  local r = {}
  for k, v in pairs(t) do r[k] = kopie(v) end
  return r
end

local atemZaehler = 0
local function atme(n)
  atemZaehler = atemZaehler + (n or 1)
  if atemZaehler > 20000 then
    atemZaehler = 0
    os.queueEvent("mock_atme")
    os.pullEvent("mock_atme")
  end
end

-- ================= Welt =================
local W = {}
W.__index = W

-- Neue Welt: Kasten x1..x2, y1..y2, z1..z2 (ausserhalb: Grundgestein)
function M.welt(x1, y1, z1, x2, y2, z2)
  local w = setmetatable({
    x1 = x1, y1 = y1, z1 = z1, x2 = x2, y2 = y2, z2 = z2,
    b = {}, version = 0,
    zerstoert = {}, ersetzt = {}, gesetzt = {},
    claim = {}, spawnschutz = {}, kein_zutritt = {},
    upgrades = {}, dimension = "minecraft:overworld",
    truhen = {},
    befehle = 0, absturz = nil,
    scanSperre = 1, scanSperreRest = 0, scans = 0,
    warten = 0, beiWarten = nil,
  }, W)
  w.turtle = M.turtle(w)
  w.peripheral = M.peripherie(w)
  return w
end

function W:drin(x, y, z)
  return x >= self.x1 and x <= self.x2 and y >= self.y1 and y <= self.y2 and z >= self.z1 and z <= self.z2
end

function W:block(x, y, z)
  if not self:drin(x, y, z) then return { name = "minecraft:bedrock", state = {} } end
  return self.b[key(x, y, z)]
end

function W:setze(x, y, z, name, state)
  local k = key(x, y, z)
  if name == nil then
    self.b[k] = nil
  else
    assert(M.ARTEN[name], "unbekannter Block " .. tostring(name))
    self.b[k] = { name = name, state = state or {} }
    if name == "minecraft:chest" then self.truhen[k] = self.truhen[k] or { slots = {}, groesse = 27 } end
  end
  self.version = self.version + 1
end

function W:fuelle(x1, y1, z1, x2, y2, z2, name, state)
  for x = math.min(x1, x2), math.max(x1, x2) do
    for y = math.min(y1, y2), math.max(y1, y2) do
      for z = math.min(z1, z2), math.max(z1, z2) do
        self:setze(x, y, z, name, state and kopie(state))
      end
    end
  end
end

function W:art(x, y, z)
  local b = self:block(x, y, z)
  if not b then return nil end
  return M.ARTEN[b.name], b
end

local function emission(a, b)
  if not a then return 0 end
  if b.name == "minecraft:redstone_lamp" then return b.state.lit and 15 or 0 end
  return a.licht or 0
end

-- Blocklicht ueberall im Kasten (Breitensuche von den Quellen, -1 je Schritt
-- durch alles, was nicht dicht ist). Zwischengespeichert je Weltversion.
function W:licht()
  if self.lichtVersion == self.version then return self.lichtCache end
  local L = {}
  local eimer = {}
  for i = 1, 15 do eimer[i] = {} end
  for k, b in pairs(self.b) do
    local e = emission(M.ARTEN[b.name], b)
    if e > 0 then
      L[k] = math.max(L[k] or 0, e)
      table.insert(eimer[e], k)
    end
  end
  local n = 0
  for lvl = 15, 2, -1 do
    for _, k in ipairs(eimer[lvl]) do
      if L[k] == lvl then
        local x, y, z = koord(k)
        for _, d in ipairs({ { 1, 0, 0 }, { -1, 0, 0 }, { 0, 1, 0 }, { 0, -1, 0 }, { 0, 0, 1 }, { 0, 0, -1 } }) do
          local nx, ny, nz = x + d[1], y + d[2], z + d[3]
          if self:drin(nx, ny, nz) then
            local a = self:art(nx, ny, nz)
            local m = key(nx, ny, nz)
            if (not a or not a.dicht) and (L[m] or 0) < lvl - 1 then
              L[m] = lvl - 1
              table.insert(eimer[lvl - 1], m)
            end
          end
        end
        n = n + 1
        if n % 500 == 0 then atme(500) end
      end
    end
  end
  self.lichtCache, self.lichtVersion = L, self.version
  return L
end

function W:lichtBei(x, y, z)
  return self:licht()[key(x, y, z)] or 0
end

-- Kann hier ein Monster spawnen (ohne Licht betrachtet)?
function W:spawnplatz(x, y, z)
  local a = self:art(x, y, z)
  if a and not a.frei then return false end
  local o = self:art(x, y + 1, z)
  if o and o.fest then return false end
  if o and o.fluessig then return false end
  local u, ub = self:art(x, y - 1, z)
  if not u or not u.boden then return false end
  if emission(u, ub) >= 14 then return false end
  return true
end

-- Liste dunkler Spawnplaetze in einem Kasten
function W:dunkleStellen(x1, y1, z1, x2, y2, z2, ziel)
  local liste = {}
  for x = math.min(x1, x2), math.max(x1, x2) do
    for y = math.min(y1, y2), math.max(y1, y2) do
      for z = math.min(z1, z2), math.max(z1, z2) do
        if self:spawnplatz(x, y, z) and self:lichtBei(x, y, z) < ziel then
          liste[#liste + 1] = { x, y, z }
        end
      end
    end
    atme(50)
  end
  return liste
end

-- Abbild aller Bloecke (zum Vergleich: nichts abgebaut?)
function W:abbild()
  local t = {}
  for k, b in pairs(self.b) do t[k] = b.name end
  return t
end

-- Turtle hinstellen (absolute Lage)
function W:stelle(x, y, z, f)
  self.t = { x = x, y = y, z = z, f = f }
end

function W:truhe(x, y, z)
  local k = key(x, y, z)
  local b = self.b[k]
  if b and b.name == "minecraft:chest" then return self.truhen[k] end
end

function W:inTruhe(x, y, z, name, anzahl)
  local t = assert(self:truhe(x, y, z), "keine Truhe")
  while anzahl > 0 do
    local n = math.min(64, anzahl)
    for s = 1, t.groesse do
      if not t.slots[s] then
        t.slots[s] = { name = name, count = n }
        break
      end
    end
    anzahl = anzahl - n
  end
end

function W:zaehleTruhe(x, y, z, name)
  local t = self:truhe(x, y, z)
  local n = 0
  if t then
    for _, it in pairs(t.slots) do
      if it.name == name then n = n + it.count end
    end
  end
  return n
end

-- App wartet auf Ereignisse (Nachschub, Countdown)
function W:ereignis()
  self.warten = self.warten + 1
  if self.beiWarten then
    local weiter = self.beiWarten(self)
    if weiter ~= false then return "turtle_inventory" end
  end
  if self.warten > 20 then return "char", "q" end
  return "timer", 1
end

-- Absturz-Simulation: nach 'nach' Bewegungs-/Drehbefehlen
local function absturzPruefen(w, phase)
  if not w.absturz then return end
  if w.befehle == w.absturz.nach and w.absturz.wann == phase then
    w.absturz = nil
    error("MOCK_ABSTURZ", 0)
  end
end

-- ================= Turtle =================
function M.turtle(w)
  local tt = {}
  local slots = {}
  local sel = 1
  w.slots = slots
  w.fuel = 1000
  w.unbegrenzt = false

  local function richtungsZiel(r)
    local t = w.t
    if r == "hoch" then return t.x, t.y + 1, t.z end
    if r == "runter" then return t.x, t.y - 1, t.z end
    local d = DIR[t.f]
    return t.x + d[1], t.y, t.z + d[2]
  end

  local function bewege(r)
    w.befehle = w.befehle + 1
    absturzPruefen(w, "vor")
    local x, y, z = richtungsZiel(r)
    local function ergebnis(ok, err)
      absturzPruefen(w, "nach")
      if ok then return true end
      return false, err
    end
    if not w.unbegrenzt and w.fuel <= 0 then return ergebnis(false, "Out of fuel") end
    if w.kein_zutritt[key(x, y, z)] then return ergebnis(false, "Cannot enter protected area") end
    if not w:drin(x, y, z) then return ergebnis(false, "Movement obstructed") end
    local a, b = w:art(x, y, z)
    if a and not a.ersetzbar then return ergebnis(false, "Movement obstructed") end
    if b then
      -- CC:Tweaked: ersetzbare Bloecke (Gras, Wasser, Schnee) werden zerstoert
      w.zerstoert[#w.zerstoert + 1] = { x, y, z, b.name }
      w:setze(x, y, z, nil)
    end
    w.t.x, w.t.y, w.t.z = x, y, z
    if not w.unbegrenzt then w.fuel = w.fuel - 1 end
    w.schritte = (w.schritte or 0) + 1
    return ergebnis(true)
  end

  local function drehe(d)
    w.befehle = w.befehle + 1
    absturzPruefen(w, "vor")
    w.t.f = (w.t.f + d) % 4
    w.drehungen = (w.drehungen or 0) + 1
    absturzPruefen(w, "nach")
    return true
  end

  function tt.forward() return bewege("vor") end
  function tt.up() return bewege("hoch") end
  function tt.down() return bewege("runter") end
  function tt.back() return false, "nicht im Test" end
  function tt.turnLeft() return drehe(3) end
  function tt.turnRight() return drehe(1) end

  local function inspect(r)
    local x, y, z = richtungsZiel(r)
    local a, b = w:art(x, y, z)
    if not b then return false, "No block to inspect" end
    return true, { name = b.name, state = kopie(b.state), tags = kopie(a.tags or {}) }
  end
  function tt.inspect() return inspect("vor") end
  function tt.inspectUp() return inspect("hoch") end
  function tt.inspectDown() return inspect("runter") end

  -- Setzen nach TurtlePlaceCommand: das Licht landet in der Nachbarzelle,
  -- wenn Boden oder eine Wand (bei Laternen: Boden oder Decke) traegt.
  local function setze(r)
    local it = slots[sel]
    if not it then return false, "No items to place" end
    local info = LICHT_ITEM[it.name]
    if not info then return false, "Cannot place item here" end
    local x, y, z = richtungsZiel(r)
    local k = key(x, y, z)
    if w.spawnschutz[k] then return false, "Cannot place in protected area" end
    if w.claim[k] then return false, "Cannot place block here" end
    if not w:drin(x, y, z) then return false, "Cannot place block here" end
    local a, b = w:art(x, y, z)
    if a and not a.ersetzbar then return false, "Cannot place block here" end
    if a and a.fluessig then return false, "Cannot place block here" end
    local u = w:art(x, y - 1, z)
    local name
    if info.art == "fackel" then
      if u and u.oben then
        name = info.block
      else
        for f = 0, 3 do
          local d = DIR[f]
          local nx, nz = x + d[1], z + d[2]
          local istTurtle = (nx == w.t.x and y == w.t.y and nz == w.t.z)
          local s = w:art(nx, y, nz)
          if not istTurtle and s and s.seite then name = info.wand; break end
        end
      end
    else
      local o = w:art(x, y + 1, z)
      local obenTurtle = (x == w.t.x and y + 1 == w.t.y and z == w.t.z)
      if u and u.oben then name = info.block
      elseif o and o.unten and not obenTurtle then name = info.block end
    end
    if not name then return false, "Cannot place block here" end
    if b then w.ersetzt[#w.ersetzt + 1] = { x, y, z, b.name } end
    w:setze(x, y, z, name)
    w.gesetzt[#w.gesetzt + 1] = { x, y, z, name }
    it.count = it.count - 1
    if it.count <= 0 then slots[sel] = nil end
    return true
  end
  function tt.place() return setze("vor") end
  function tt.placeDown() return setze("runter") end
  function tt.placeUp() return setze("hoch") end

  function tt.select(n) sel = n; return true end
  function tt.getSelectedSlot() return sel end
  function tt.getItemCount(n) local s = slots[n or sel]; return s and s.count or 0 end
  function tt.getItemSpace(n) local s = slots[n or sel]; return s and (64 - s.count) or 64 end
  function tt.getItemDetail(n)
    local s = slots[n or sel]
    if not s then return nil end
    return { name = s.name, count = s.count }
  end
  function tt.getFuelLevel() return w.unbegrenzt and "unlimited" or w.fuel end
  function tt.getFuelLimit() return w.unbegrenzt and "unlimited" or 20000 end
  function tt.refuel(n)
    local s = slots[sel]
    if not s or not BRENNWERT[s.name] then return false, "Items not combustible" end
    n = n or s.count
    if n == 0 then return true end
    n = math.min(n, s.count)
    w.fuel = w.fuel + n * BRENNWERT[s.name]
    s.count = s.count - n
    if s.count == 0 then slots[sel] = nil end
    return true
  end

  local function truheBei(r)
    local x, y, z = richtungsZiel(r)
    return w:truhe(x, y, z)
  end
  local function nimm(r, anzahl)
    local t = truheBei(r)
    if not t then return false, "No items to take" end
    local von
    for s = 1, t.groesse do
      if t.slots[s] then von = s; break end
    end
    if not von then return false, "No items to take" end
    local it = t.slots[von]
    local n = math.min(anzahl or 64, it.count)
    local ziel
    if not slots[sel] or (slots[sel].name == it.name and slots[sel].count < 64) then ziel = sel
    else
      for s = 1, 16 do
        if not slots[s] then ziel = s; break end
      end
    end
    if not ziel then return false, "No space for items" end
    if slots[ziel] then
      n = math.min(n, 64 - slots[ziel].count)
      slots[ziel].count = slots[ziel].count + n
    else
      slots[ziel] = { name = it.name, count = n }
    end
    it.count = it.count - n
    if it.count == 0 then t.slots[von] = nil end
    return true
  end
  local function gib(r, anzahl)
    local t = truheBei(r)
    local s = slots[sel]
    if not t then return false, "No space for items" end
    if not s then return false, "No items to drop" end
    local n = math.min(anzahl or s.count, s.count)
    for i = 1, t.groesse do
      if not t.slots[i] then
        t.slots[i] = { name = s.name, count = n }
        s.count = s.count - n
        if s.count == 0 then slots[sel] = nil end
        return true
      end
    end
    return false, "No space for items"
  end
  function tt.suck(n) return nimm("vor", n) end
  function tt.suckUp(n) return nimm("hoch", n) end
  function tt.suckDown(n) return nimm("runter", n) end
  function tt.drop(n) return gib("vor", n) end
  function tt.dropUp(n) return gib("hoch", n) end
  function tt.dropDown(n) return gib("runter", n) end

  return tt
end

-- Gegenstaende in die Turtle legen
function W:gib(name, anzahl, slot)
  slot = slot or 1
  while anzahl > 0 and slot <= 16 do
    if not self.slots[slot] then
      local n = math.min(64, anzahl)
      self.slots[slot] = { name = name, count = n }
      anzahl = anzahl - n
    end
    slot = slot + 1
  end
end

function W:zaehleTurtle(name)
  local n = 0
  for _, s in pairs(self.slots) do
    if s.name == name then n = n + s.count end
  end
  return n
end

-- ================= Peripherie =================
local SEITEN = { front = 0, right = 1, back = 2, left = 3 }

local function seitenZelle(w, seite)
  local t = w.t
  if seite == "top" then return t.x, t.y + 1, t.z end
  if seite == "bottom" then return t.x, t.y - 1, t.z end
  local d = DIR[(t.f + SEITEN[seite]) % 4]
  return t.x + d[1], t.y, t.z + d[2]
end

local function detektor(w)
  return {
    getBlockLightLevel = function() return w:lichtBei(w.t.x, w.t.y + 1, w.t.z) end,
    getSkyLightLevel = function() return 0 end,
    getDimension = function() return w.dimension end,
  }
end

local function scanner(w)
  return {
    scanBlocks = function(r)
      r = tonumber(r) or 0
      if r > 16 then return nil, "Radius is exceed max value" end
      if w.scanSperreRest > 0 then
        w.scanSperreRest = w.scanSperreRest - 1
        return nil, "scanBlocks is on cooldown"
      end
      w.scanSperreRest = w.scanSperre
      w.scans = w.scans + 1
      local t = w.t
      local fr, rr = DIR[t.f], DIR[(t.f + 1) % 4]
      local liste = {}
      local function eintrag(dx, dy, dz, name, state, tags)
        liste[#liste + 1] = {
          name = name, state = kopie(state or {}), tags = kopie(tags or {}),
          x = dx, y = dy, z = dz,
          f = fr[1] * dx + fr[2] * dz, r = rr[1] * dx + rr[2] * dz, u = dy,
        }
      end
      for dx = -r, r do
        for dy = -r, r do
          for dz = -r, r do
            if dx == 0 and dy == 0 and dz == 0 then
              eintrag(0, 0, 0, "computercraft:turtle_normal", {}, {})
            else
              local a, b = w:art(t.x + dx, t.y + dy, t.z + dz)
              if b then eintrag(dx, dy, dz, b.name, b.state, a.tags) end
            end
          end
        end
        atme(200)
      end
      return liste
    end,
  }
end

local function truhenMethoden(w, seite)
  local function truhe()
    return w:truhe(seitenZelle(w, seite))
  end
  return {
    list = function()
      local t = truhe()
      local r = {}
      for s, it in pairs(t.slots) do r[s] = { name = it.name, count = it.count } end
      return r
    end,
    size = function() return truhe().groesse end,
    pushItems = function(nach, von, limit, zu)
      if nach ~= seite then error("pushItems nur in dieselbe Truhe im Test") end
      local t = truhe()
      local it = t.slots[von]
      if not it then return 0 end
      if zu and t.slots[zu] then return 0 end
      if not zu then
        for s = 1, t.groesse do
          if not t.slots[s] then zu = s; break end
        end
      end
      local n = math.min(limit or 64, it.count)
      t.slots[zu] = { name = it.name, count = n }
      it.count = it.count - n
      if it.count == 0 then t.slots[von] = nil end
      return n
    end,
  }
end

function M.peripherie(w)
  local p = {}
  local function geraet(seite)
    if w.upgrades[seite] == "environment_detector" then return "environment_detector", detektor(w) end
    if w.upgrades[seite] == "geo_scanner" then return "geo_scanner", scanner(w) end
    if seite == "left" or seite == "right" then
      if w.upgrades[seite] then return nil end
    end
    if w.t and w:truhe(seitenZelle(w, seite)) then
      return "minecraft:chest", truhenMethoden(w, seite), "inventory"
    end
    return nil
  end
  function p.getType(seite)
    local typ, _, extra = geraet(seite)
    if extra then return typ, extra end
    return typ
  end
  function p.hasType(seite, typ)
    local t1, _, t2 = geraet(seite)
    if not t1 then return nil end
    return t1 == typ or t2 == typ
  end
  function p.isPresent(seite) return (geraet(seite)) ~= nil end
  function p.getNames()
    local r = {}
    for _, s in ipairs({ "top", "bottom", "left", "right", "front", "back" }) do
      if geraet(s) then r[#r + 1] = s end
    end
    return r
  end
  function p.wrap(seite)
    local _, m = geraet(seite)
    return m
  end
  function p.call(seite, methode, ...)
    local _, m = geraet(seite)
    if not m then error("No peripheral attached", 2) end
    if not m[methode] then error("No such method " .. tostring(methode), 2) end
    return m[methode](...)
  end
  function p.find() return nil end
  return p
end

return M
