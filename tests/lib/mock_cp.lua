-- tests/lib/mock_cp.lua - Ersatz fuer die Classic-Peripherals-Geraete
--
-- CraftOS-PC kennt weder NFC Reader noch Cryptographic Accelerator. Diese
-- Attrappen bilden deren Lua-Schnittstelle und Ereignisse nach (Stand
-- Classic Peripherals 0.6.6), damit Protokoll und Sperrlogik testbar sind.
--
-- ACHTUNG: Die "Signatur" hier ist KEIN Ed25519 und nicht sicher. Sie ist
-- nur deterministisch, damit DC und Client unabhaengig zum selben Ergebnis
-- kommen. Ob die echte Mod sich so verhaelt, muss im Spiel geprueft werden.

local krypto = require("ent_krypto")

local M = {}

-- ================= Pseudo-Krypto =================
local function pubVon(privat)
  return krypto.sha256Raw("mock-pub:" .. privat, 0)
end

local function sigMitPub(nachricht, pub)
  return krypto.sha256Raw("mock-sig1:" .. pub .. nachricht, 0)
      .. krypto.sha256Raw("mock-sig2:" .. pub .. nachricht, 0)
end

local function signiere(nachricht, privat)
  return sigMitPub(nachricht, pubVon(privat))
end

local function zufall(n)
  local t = {}
  for i = 1, n do t[i] = string.char(math.random(0, 255)) end
  return table.concat(t)
end

-- ================= Geraete =================
local geraete = {}

local function accelerator()
  return {
    randomBytes = function(n) return zufall(n) end,
    generatePrivateKey = function() return zufall(32) end,
    derivePublicKey = function(privat)
      if #privat ~= 32 then error("Invalid key length, expected 32 bytes.", 0) end
      return pubVon(privat)
    end,
    sign = function(nachricht, privat) return signiere(nachricht, privat) end,
    verify = function(nachricht, sig, pub)
      if #pub ~= 32 then error("Invalid key length, expected 32 bytes.", 0) end
      if #sig ~= 64 then error("Invalid signature length, expected 64 bytes.", 0) end
      return sigMitPub(nachricht, pub) == sig
    end,
  }
end

-- Ein NFC Reader. Karten sind Tabellen { data, privat, readonly }.
local function nfcReader(name)
  local zustand = { modus = nil }
  local r = {}
  function r.write(data, label, readonly, privat)
    if privat ~= nil and #privat ~= 32 then error("Invalid key length, expected 32 bytes.", 0) end
    zustand.modus = "write"
    zustand.write = { data = data, label = label, readonly = readonly == true, privat = privat }
  end
  function r.cancelWrite()
    local war = zustand.modus == "write"
    if war then zustand.modus = nil end
    return war
  end
  function r.sign(data)
    zustand.modus = "sign"
    zustand.sign = data
  end
  function r.cancelSign()
    local war = zustand.modus == "sign"
    if war then zustand.modus = nil end
    return war
  end

  -- Test-Steuerung -------------------------------------------------------
  local st = {}
  function st.modus() return zustand.modus end

  -- Karte durchziehen (wie NfcReaderBlockEntity.onUse)
  function st.durchziehen(karte)
    if zustand.modus == "write" then
      local w = zustand.write
      zustand.modus = nil
      if karte.readonly then
        os.queueEvent("nfc_write", name, false, "read_only")
        return
      end
      karte.data = w.data
      karte.readonly = w.readonly
      if w.privat then karte.privat = w.privat end
      os.queueEvent("nfc_write", name, true, "success")
    elseif zustand.modus == "sign" then
      karte.privat = karte.privat or zufall(32)
      zustand.modus = nil
      os.queueEvent("nfc_sign", name, signiere(zustand.sign, karte.privat), pubVon(karte.privat))
    elseif karte.data then
      local pub = karte.privat and pubVon(karte.privat) or nil
      os.queueEvent("nfc_data", name, karte.data, pub)
    end
  end

  -- Pocket Computer an den Leser halten (wie onPocketUse): bekommt einen
  -- offenen Schreibauftrag samt Schluessel; der Auftrag verfaellt OHNE
  -- nfc_write-Ereignis.
  function st.pocket()
    if zustand.modus == "write" then
      zustand.modus = nil
      return zustand.write
    end
  end

  -- Pollt alle 0,1 s (der Moduswechsel selbst loest kein Ereignis aus)
  function st.warteAufModus(modus, sekunden)
    local ende = os.clock() + (sekunden or 10)
    while zustand.modus ~= modus do
      if os.clock() > ende then return false end
      local t = os.startTimer(0.1)
      repeat local e, a = os.pullEvent("timer") until a == t
    end
    return true
  end

  return r, st
end

-- ================= peripheral-API umbiegen =================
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
    return t
  end
  peripheral.isPresent = function(n) return geraete[n] ~= nil or orig.isPresent(n) end
  peripheral.getType = function(n)
    if geraete[n] then return geraete[n].typ end
    return orig.getType(n)
  end
  peripheral.hasType = function(n, typ)
    if geraete[n] then return geraete[n].typ == typ end
    return orig.hasType(n, typ)
  end
  peripheral.wrap = function(n)
    if geraete[n] then return geraete[n].obj end
    return orig.wrap(n)
  end
  peripheral.call = function(n, methode, ...)
    if geraete[n] then return geraete[n].obj[methode](...) end
    return orig.call(n, methode, ...)
  end
  peripheral.getMethods = function(n)
    if geraete[n] then
      local t = {}
      for k in pairs(geraete[n].obj) do t[#t + 1] = k end
      return t
    end
    return orig.getMethods(n)
  end
end

function M.accelerator(name)
  installiere()
  name = name or "cryptographic_accelerator_0"
  geraete[name] = { typ = "cryptographic_accelerator", obj = accelerator() }
  return geraete[name].obj
end

function M.nfcReader(name)
  installiere()
  name = name or "nfc_reader_0"
  local r, st = nfcReader(name)
  geraete[name] = { typ = "nfc_reader", obj = r }
  return st, name
end

function M.entferne(name)
  geraete[name] = nil
  os.queueEvent("peripheral_detach", name)
end

M.signiere = signiere
M.pubVon = pubVon
M.sigMitPub = sigMitPub

return M
