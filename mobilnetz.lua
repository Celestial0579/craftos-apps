-- mobilnetz.lua - Funknetz fuer Pocket-Computer (Funk- und Endermodem)
--
-- Waehlt einen Funk-Zugangspunkt (Programm "zugangspunkt"), meldet sich dort
-- an, holt per DHCP eine Adresse im Haus-Netz dahinter und wechselt
-- unterwegs selbst zum naechsten Zugangspunkt (Roaming).
--
-- Benutzung (siehe mobil.lua): der IP-Stack laeuft als gemeinsamer Dienst,
-- daneben laufen die Netzschleife und mobilnetz.lauf als Hintergrundablaeufe:
--   local ip = require("ipstack")
--   local mobilnetz = require("mobilnetz")
--   parallel.waitForAny(function() mobilnetz.netz(ip) end,
--                       function() mobilnetz.lauf(ip) end, oberflaeche)
-- Programme, die danach require("ipstack") aufrufen, teilen sich den Stack.
--
-- Funkmodem: nur Zugangspunkte in Reichweite (64 Bloecke) sind hoerbar.
-- Bleibt die Bake des aktuellen Zugangspunkts aus, kommt der naechste dran;
-- an einem anderen Standort gibt es dort eine neue Adresse.
-- Endermodem: alle Zugangspunkte sind ueberall hoerbar, es bleibt beim
-- gewaehlten (oder beim bevorzugten aus /etc/mobil.cfg: bevorzugt = "Name").
--
-- Die AD-Anmeldung bleibt beim Wechsel erhalten (Token haengen nicht an der
-- Adresse), Netzlaufwerke verbinden sich beim naechsten Zugriff neu.
-- Ereignis bei jeder Aenderung: "mobil_netz", phase, Zugangspunkt, Adresse.

local M = {}

M.KANAL = 6500            -- wie ipstack.lua
M.VERLUST = 7             -- s ohne Bake: Zugangspunkt ausser Reichweite
M.SUCHZEIT = 2.5          -- s Baken sammeln vor der ersten Wahl
M.DA = 10                 -- s zwischen zwei Lebenszeichen an den Zugangspunkt
M.WECHSEL_ABSTAND = 16    -- Bloecke: so viel naeher muss ein anderer sein
M.CFG = "/etc/mobil.cfg"

-- phase: kein_modem, suche, verbinde, verbunden, kein_netz, keine_adresse
M.zustand = { phase = "start", aps = {}, wechsel = 0 }

local MAC = os.getComputerID()

function M.ladeCfg()
  if not fs.exists(M.CFG) then return {} end
  local f = fs.open(M.CFG, "r")
  local t = textutils.unserialize(f.readAll() or "")
  f.close()
  return type(t) == "table" and t or {}
end

function M.speichereCfg(t)
  if not fs.exists("/etc") then fs.makeDir("/etc") end
  local f = fs.open(M.CFG, "w")
  f.write(textutils.serialize(t))
  f.close()
end

-- Welcher Zugangspunkt? aps = { [id] = { name, zuletzt, abstand } }
-- 1. bevorzugter (Name oder ID), wenn hoerbar
-- 2. der aktuelle, solange hoerbar - ausser ein anderer ist deutlich naeher
-- 3. sonst der naechste (Abstand unbekannt = ganz hinten), bei Gleichstand kleinste ID
function M.waehle(aps, aktuell, jetzt, bevorzugt)
  local lebend = {}
  for id, a in pairs(aps) do
    if jetzt - a.zuletzt <= M.VERLUST then lebend[id] = a end
  end
  if bevorzugt ~= nil then
    for id, a in pairs(lebend) do
      if id == bevorzugt or a.name == bevorzugt then return id end
    end
  end
  local function abst(a) return type(a.abstand) == "number" and a.abstand or math.huge end
  local bester
  for id, a in pairs(lebend) do
    if not bester then bester = id
    else
      local b = lebend[bester]
      if abst(a) < abst(b) or (abst(a) == abst(b) and id < bester) then bester = id end
    end
  end
  local cur = aktuell ~= nil and lebend[aktuell]
  if cur then
    if bester ~= aktuell and abst(lebend[bester]) + M.WECHSEL_ABSTAND <= abst(cur) then
      return bester
    end
    return aktuell
  end
  return bester
end

local function melde(phase, text)
  local Z = M.zustand
  Z.phase = phase
  Z.meldung = text
  os.queueEvent("mobil_netz", phase, Z.apName, Z.ip)
end

-- Verwaltungsnachricht an Zugangspunkte (Anmelden, Lebenszeichen, Abmelden)
local function verwaltung(typ, ap)
  local Z = M.zustand
  if Z.modem then
    pcall(peripheral.call, Z.modem, "transmit", M.KANAL, M.KANAL,
      { ccfunk = 1, typ = typ, ap = ap, mac = MAC })
  end
end

-- Modem-Huelle: kennzeichnet jeden Netzwerk-Frame mit dem Zugangspunkt und
-- verwirft ihn, solange keiner gewaehlt ist. Fehler beim Senden (Modem
-- gerade abgenommen) duerfen den Netzablauf nicht abbrechen.
local function huelle(name)
  local echt = peripheral.wrap(name)
  local h = {}
  for k, f in pairs(echt or {}) do
    if type(f) == "function" then
      h[k] = function(...)
        local r = table.pack(pcall(f, ...))
        if r[1] then return table.unpack(r, 2, r.n) end
      end
    end
  end
  h.transmit = function(kanal, antwort, msg)
    if type(msg) == "table" and msg.cceth then
      if not M.zustand.ap then return end
      msg.ap = M.zustand.ap
    end
    if echt then pcall(echt.transmit, kanal, antwort, msg) end
  end
  return h
end

local function arpLeeren(ip)
  for k in pairs(ip.arp) do ip.arp[k] = nil end
end

-- Stack (neu) auf das angelegte Modem setzen. false, wenn keins da ist.
local function oeffne(ip)
  local Z = M.zustand
  Z.ap, Z.apName, Z.ip, Z.modem = nil, nil, nil, nil
  Z.aps = {}
  local ok, err
  if ip.istDienst then ok, err = pcall(ip.oeffneSchnittstellen)
  else ok, err = pcall(ip.dienst) end
  if not ok or not ip.ifs[1] then
    melde("kein_modem", "Kein Modem - Funk- oder Endermodem anlegen")
    return false, err
  end
  -- Pocket: Adresse immer per DHCP ueber den Zugangspunkt
  ip.cfg.dhcp = true
  local iface = ip.ifs[1]
  iface.ip, iface.maske = nil, nil
  iface.modem = huelle(iface.name)
  Z.modem = iface.name
  arpLeeren(ip)
  melde("suche", "Suche Zugangspunkt ...")
  return true
end

-- Beim Zugangspunkt anmelden und Adresse holen. Gleicher Standort: der
-- DHCP-Server gibt dieselbe Adresse wieder (nach Computer-ID).
local function anmelden(ip, id)
  local Z = M.zustand
  local alt = Z.ap
  if alt and alt ~= id then verwaltung("abmelden", alt) end
  Z.ap = id
  Z.apName = Z.aps[id] and Z.aps[id].name or ("Zugangspunkt " .. id)
  if alt and alt ~= id then Z.wechsel = Z.wechsel + 1 end
  melde("verbinde", "Verbinde mit " .. Z.apName .. " ...")
  verwaltung("anmelden", id)
  local altIp = ip.meineIp()
  local iface = ip.ifs[1]
  if not iface then return end
  iface.ip, iface.maske = nil, nil      -- alte Adresse wuerde am neuen Standort gefiltert
  local okP, ok = pcall(ip.dhcpHolen)
  ok = okP and ok
  if Z.ap ~= id then return end          -- waehrenddessen gewechselt oder Modem weg
  if ok then
    Z.ip = ip.meineIp()
    if Z.ip ~= altIp then arpLeeren(ip) end
    Z.seit = os.clock()
    melde("verbunden", "Verbunden mit " .. Z.apName)
  else
    Z.ip = nil
    melde("keine_adresse", "Keine Adresse ueber " .. Z.apName .. " (DHCP-Server?)")
  end
end

-- Netzschleife des Stacks; startet nach einem Fehler neu
function M.netz(ip)
  while true do
    local ok, err = pcall(ip.netzSchleife)
    if not ok then
      M.zustand.fehler = tostring(err)
      os.sleep(0.1)
    end
  end
end

-- Hauptablauf: Baken hoeren, Zugangspunkt waehlen, wechseln. Endet nie.
function M.lauf(ip)
  local Z = M.zustand
  local cfg = M.ladeCfg()
  local suchBis = os.clock() + M.SUCHZEIT
  local naechsteDa = 0
  local neuWaehlen = false

  -- Baken und Modemwechsel; laeuft parallel zur Steuerung, damit waehrend
  -- einer DHCP-Anfrage keine Bake verloren geht
  local function hoerer()
    while true do
      local e, a, b, _, d, f = os.pullEventRaw()
      if e == "modem_message" and a == Z.modem and b == M.KANAL and type(d) == "table"
        and d.ccfunk and d.typ == "bake" and type(d.ap) == "number" then
        local eintrag = Z.aps[d.ap] or {}
        eintrag.name = tostring(d.name or ("Zugangspunkt " .. d.ap))
        eintrag.zuletzt = os.clock()
        eintrag.abstand = type(f) == "number" and f or nil
        Z.aps[d.ap] = eintrag
      elseif (e == "peripheral" or e == "peripheral_detach")
        and (a == Z.modem or peripheral.hasType(a, "modem") or not Z.modem) then
        if oeffne(ip) then suchBis = os.clock() + M.SUCHZEIT end
        neuWaehlen = true
      elseif e == "mobil_bevorzugt" then
        cfg = M.ladeCfg()
        neuWaehlen = true
      end
    end
  end

  local function steuerung()
    if not oeffne(ip) then Z.phase = "kein_modem" end
    local takt = os.startTimer(0.5)
    while true do
      local e, a = os.pullEventRaw()
      if (e == "timer" and a == takt) or neuWaehlen then
        neuWaehlen = false
        if Z.modem and os.clock() >= suchBis then
          local jetzt = os.clock()
          local wahl = M.waehle(Z.aps, Z.ap, jetzt, cfg.bevorzugt)
          if wahl == nil then
            if Z.ap ~= nil or Z.phase ~= "kein_netz" then
              Z.ap, Z.apName = nil, nil
              melde("kein_netz", "Kein Zugangspunkt in Reichweite")
            end
          elseif wahl ~= Z.ap then
            anmelden(ip, wahl)
            naechsteDa = os.clock() + M.DA
          elseif Z.phase == "keine_adresse" and jetzt - (Z.versuch or 0) > 10 then
            Z.versuch = jetzt
            anmelden(ip, wahl)
          elseif jetzt >= naechsteDa then
            verwaltung("da", Z.ap)
            naechsteDa = jetzt + M.DA
          end
        end
        -- Takt erst danach neu stellen: waehrend einer DHCP-Anfrage hat
        -- dhcpHolen den alten Timer schon verbraucht
        takt = os.startTimer(0.5)
      end
    end
  end

  parallel.waitForAny(hoerer, steuerung)
end

-- Fuer die Oberflaeche: hoerbare Zugangspunkte, naechster zuerst
function M.liste()
  local Z, t, jetzt = M.zustand, {}, os.clock()
  for id, a in pairs(Z.aps) do
    if jetzt - a.zuletzt <= M.VERLUST then
      t[#t + 1] = { id = id, name = a.name, abstand = a.abstand, aktuell = id == Z.ap }
    end
  end
  table.sort(t, function(x, y)
    local ax, ay = x.abstand or math.huge, y.abstand or math.huge
    if ax ~= ay then return ax < ay end
    return x.id < y.id
  end)
  return t
end

_G.__mobilnetz = M
return M
