-- tests/lib/mock_module.lua - Attrappen fuer Modpack-Peripherie
--
-- CraftOS-PC kennt die Bloecke der Mods nicht. Diese Attrappen bilden die
-- Lua-Schnittstelle nach, wie sie die Mods dokumentieren bzw. wie sie in
-- den JAR-Dateien steht (siehe docs/wiki/Modpack-Peripherie.md):
--   energy_storage   CC: Tweaked, generisch (getEnergy, getEnergyCapacity)
--   energy_detector  Advanced Peripherals 0.8
--   energymeter      Energy Meter 0.6
--   me_bridge / rs_bridge  Advanced Peripherals 0.8
--   inventory        CC: Tweaked, generisch (Kiste als Ziel)
-- Ein Geraet kann mehrere Typen haben (wie im Spiel: "mekanism:..." und
-- "energy_storage"). Rueckgabewerte im Spiel pruefen!

local M = {}
local geraete = {}

local function hat(g, typ)
  for _, t in ipairs(g.typen) do if t == typ then return true end end
  return false
end

local installiert = false
local function installiere()
  if installiert then return end
  installiert = true
  local orig = {}
  for _, k in ipairs({ "getNames", "isPresent", "getType", "hasType", "wrap", "call", "getMethods" }) do
    orig[k] = peripheral[k]
  end
  peripheral.getNames = function()
    local t = orig.getNames()
    for n in pairs(geraete) do t[#t + 1] = n end
    table.sort(t)
    return t
  end
  peripheral.isPresent = function(n) return geraete[n] ~= nil or orig.isPresent(n) end
  peripheral.getType = function(n)
    if geraete[n] then return table.unpack(geraete[n].typen) end
    return orig.getType(n)
  end
  peripheral.hasType = function(n, typ)
    if geraete[n] then return hat(geraete[n], typ) end
    return orig.hasType(n, typ)
  end
  peripheral.wrap = function(n)
    if geraete[n] then return geraete[n].obj end
    return orig.wrap(n)
  end
  peripheral.call = function(n, methode, ...)
    if geraete[n] then
      local f = geraete[n].obj[methode]
      if not f then error("No such method " .. tostring(methode), 2) end
      return f(...)
    end
    return orig.call(n, methode, ...)
  end
  peripheral.getMethods = function(n)
    if geraete[n] then
      local t = {}
      for k in pairs(geraete[n].obj) do t[#t + 1] = k end
      table.sort(t)
      return t
    end
    return orig.getMethods(n)
  end
end

local function neu(name, typen, obj)
  installiere()
  geraete[name] = { typen = typen, obj = obj }
  os.queueEvent("peripheral", name)
  return obj
end

function M.entferne(name)
  geraete[name] = nil
  os.queueEvent("peripheral_detach", name)
end

-- Energiespeicher (FE). Rueckgabe: Zustand { energie, kapazitaet }
function M.energiespeicher(name, modTyp, energie, kapazitaet)
  local z = { energie = energie, kapazitaet = kapazitaet }
  neu(name, { modTyp, "energy_storage" }, {
    getEnergy = function() return z.energie end,
    getEnergyCapacity = function() return z.kapazitaet end,
  })
  return z
end

-- Energy Detector (Advanced Peripherals): Durchsatz und Grenze in FE/t
function M.energieDetektor(name, rate, grenze)
  local z = { rate = rate, grenze = grenze, max = 2147483647 }
  neu(name, { "energy_detector" }, {
    getTransferRate = function() return z.rate end,
    getTransferRateLimit = function() return z.grenze end,
    setTransferRateLimit = function(n)
      if type(n) ~= "number" then error("bad argument #1 (number expected)", 0) end
      z.grenze = math.max(0, math.min(z.max, math.floor(n)))
    end,
    getMaxTransferRate = function() return z.max end,
  })
  return z
end

-- Energy Meter: gemessener Fluss in FE/t
function M.energieZaehler(name, rate)
  local z = { rate = rate }
  neu(name, { "energymeter" }, {
    getEnergyRate = function() return z.rate end,
    getTotalEnergy = function() return 0 end,
    getTransferLimit = function() return 0 end,
    getMeasureMode = function() return "TRANSFER" end,
  })
  return z
end

-- Kiste (generisches Inventar)
function M.kiste(name, groesse)
  local z = { inhalt = {} }
  neu(name, { "minecraft:chest", "inventory" }, {
    size = function() return groesse or 27 end,
    list = function()
      local t = {}
      for i, s in pairs(z.inhalt) do t[i] = { name = s.name, count = s.count } end
      return t
    end,
  })
  return z
end

-- ME- oder RS-Bridge. artikel = { { name, displayName, count, isCraftable }, ... }
-- Rueckgabe: Zustand mit Protokoll der Aufrufe (exporte, auftraege)
function M.speichersystem(name, typ, artikel, ziele)
  local z = { artikel = artikel, exporte = {}, auftraege = {}, max = 100000, online = true }
  local function finde(filter)
    if type(filter) ~= "table" then error("bad argument #1 (table expected)", 0) end
    for _, a in ipairs(z.artikel) do
      if a.name == filter.name or (filter.fingerprint and a.fingerprint == filter.fingerprint) then return a end
    end
  end
  local function kopie(a)
    return { name = a.name, displayName = a.displayName, count = a.count, isCraftable = a.isCraftable == true,
             fingerprint = a.fingerprint, tags = {} }
  end
  neu(name, { typ }, {
    isConnected = function() return z.online end,
    isOnline = function() return z.online end,
    getItems = function()
      local t = {}
      for _, a in ipairs(z.artikel) do if a.count > 0 or a.isCraftable then t[#t + 1] = kopie(a) end end
      return t
    end,
    getItem = function(filter)
      local a = finde(filter)
      if not a then return nil, "NOT_FOUND" end
      return kopie(a)
    end,
    exportItem = function(filter, ziel)
      local a = finde(filter)
      if not a then return 0, "NOT_FOUND" end
      if type(ziel) ~= "string" or not (ziele or {})[ziel] then return 0, "INVALID_TARGET" end
      local n = math.min(a.count, filter.count or 64)
      a.count = a.count - n
      z.exporte[#z.exporte + 1] = { name = a.name, count = n, ziel = ziel }
      return n
    end,
    isCraftable = function(filter)
      local a = finde(filter)
      return a ~= nil and a.isCraftable == true
    end,
    craftItem = function(filter)
      local a = finde(filter)
      if not a or not a.isCraftable then return nil, "NOT_CRAFTABLE" end
      z.auftraege[#z.auftraege + 1] = { name = a.name, count = filter.count or 1 }
      return { getId = function() return #z.auftraege end, isDone = function() return false end }
    end,
    isCrafting = function(filter)
      for _, j in ipairs(z.auftraege) do if j.name == filter.name then return true end end
      return false
    end,
    getUsedItemStorage = function()
      local n = 0
      for _, a in ipairs(z.artikel) do n = n + a.count end
      return n
    end,
    getMaxItemStorage = function() return z.max end,
    getEnergyUsage = function() return 12.5 end,
  })
  return z
end

return M
