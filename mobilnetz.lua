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
-- Anmeldung: der Zugangspunkt sagt zu oder ab; die Anmeldung wird alle 10 s
-- als Lebenszeichen wiederholt. Geschuetzte Zugangspunkte (Bake mit
-- "schutz") verlangen einen Schluessel aus /etc/mobil.cfg:
--   schluessel = "..."                    fuer alle geschuetzten
--   schluessel = { ["Halle"] = "..." }    je Zugangspunkt (Name)
-- Der Schluessel geht nie ueber Funk, nur ein Beweis (HMAC mit der
-- Zufallszahl aus der Bake). Nach einer Absage bleibt der Zugangspunkt 30 s
-- gesperrt, eine geaenderte mobil.cfg (Ereignis "mobil_cfg") hebt das auf.
--
-- Die AD-Anmeldung bleibt beim Wechsel erhalten (Token haengen nicht an der
-- Adresse), Netzlaufwerke verbinden sich beim naechsten Zugriff neu.
--
-- TLS ist Pflicht: in die Luft gehen nur ARP, ping, DNS, DHCP und
-- TLS-Verbindungen (tlsfilter.lua, derselbe Filter wie am Zugangspunkt).
-- Klartext anderer Programme (browser, mail) bleibt auf dem Pocket-Computer;
-- zustand.klartext zaehlt solche Frames. Ausserdem setzt mobilnetz
-- ip.funknetz = true, damit ent_proto ohne CA-Datei gleich mit einer
-- klaren Meldung ablehnt (ent_proto.tlsPflicht).
-- Ereignis bei jeder Aenderung: "mobil_netz", phase, Zugangspunkt, Adresse.
-- Nach dem Aendern von /etc/mobil.cfg: os.queueEvent("mobil_cfg").

local tlsfilter = require("tlsfilter")

local M = {}

M.KANAL = 6500            -- wie ipstack.lua
M.VERLUST = 7             -- s ohne Bake: Zugangspunkt ausser Reichweite
M.SUCHZEIT = 2.5          -- s Baken sammeln vor der ersten Wahl
M.DA = 10                 -- s zwischen zwei Anmeldungen (Lebenszeichen)
M.ANTWORT = 2             -- s auf Zu- oder Absage warten
M.SPERRE = 30             -- s nach einer Absage diesen Zugangspunkt meiden
M.WECHSEL_ABSTAND = 16    -- Bloecke: so viel naeher muss ein anderer sein
M.CFG = "/etc/mobil.cfg"

-- phase: kein_modem, suche, verbinde, verbunden, kein_netz, keine_adresse,
--        schluessel (geschuetzt, kein Schluessel), abgelehnt
M.zustand = { phase = "start", aps = {}, wechsel = 0, gesperrt = {}, klartext = 0 }

local MAC = os.getComputerID()
local cfg = {}

local GRUND = { schluessel = "Schluessel falsch", kabel = "ID am Kabel belegt" }

-- Computer-ID aus einer Funknachricht: nur endliche Zahlen (NaN als
-- Tabellenschluessel wuerde den Ablauf abstuerzen lassen)
local function istId(x)
  return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end

local function grundText(g) return GRUND[g] or tostring(g or "?") end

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

-- Schluessel aus /etc/mobil.cfg: ein Text fuer alle geschuetzten
-- Zugangspunkte oder eine Tabelle nach Namen
local function schluesselFuer(name)
  local s = cfg.schluessel
  if type(s) == "table" then s = s[name] end
  if type(s) == "string" and s ~= "" then return s end
end

-- Verwaltungsnachricht an Zugangspunkte (Anmelden, auch als Lebenszeichen,
-- Abmelden); an geschuetzte mit Beweis HMAC(schluessel, "typ:zufall:mac:ap")
local function verwaltung(typ, ap)
  local Z = M.zustand
  if not Z.modem then return end
  local msg = { ccfunk = 1, typ = typ, ap = ap, mac = MAC }
  local a = Z.aps[ap]
  local s = a and a.schutz and a.n and schluesselFuer(a.name)
  if s then
    local ok, krypto = pcall(require, "ent_krypto")
    if ok then
      msg.n = a.n
      msg.beweis = krypto.hmacSha256(s, typ .. ":" .. a.n .. ":" .. MAC .. ":" .. ap)
    end
  end
  pcall(peripheral.call, Z.modem, "transmit", M.KANAL, M.KANAL, msg)
end

-- Kommen in Frage: nicht gesperrt (Absage) und, wenn geschuetzt, mit Schluessel
local function waehlbar(jetzt)
  local Z, t = M.zustand, {}
  for id, a in pairs(Z.aps) do
    local g = Z.gesperrt[id]
    if not (g and g.bis > jetzt) and not (a.schutz and not schluesselFuer(a.name)) then t[id] = a end
  end
  return t
end

-- Warum keiner in Frage kommt: Absage, Schluessel fehlt oder kein Empfang
local function ohneZugang(jetzt)
  local Z = M.zustand
  local schutzName
  for id, a in pairs(Z.aps) do
    if jetzt - a.zuletzt <= M.VERLUST then
      local g = Z.gesperrt[id]
      if g and g.bis > jetzt then return "abgelehnt", "Abgelehnt von " .. a.name .. ": " .. grundText(g.grund) end
      if a.schutz and not schluesselFuer(a.name) then schutzName = a.name end
    end
  end
  if schutzName then return "schluessel", schutzName .. " braucht Schluessel (/etc/mobil.cfg)" end
  return "kein_netz", "Kein Zugangspunkt in Reichweite"
end

-- Klartext bleibt hier (TLS-Pflicht): zaehlen und unten auf der Startseite
-- melden
local funkFilter = tlsfilter.neu()
local function klartextGesperrt()
  local Z = M.zustand
  Z.klartext = Z.klartext + 1
  Z.meldung = "Klartext gesperrt: nur TLS"
  os.queueEvent("mobil_netz", Z.phase, Z.apName, Z.ip)
end

-- Modem-Huelle: kennzeichnet jeden Netzwerk-Frame mit dem Zugangspunkt und
-- verwirft ihn, solange keiner gewaehlt ist oder er nicht durch den
-- TLS-Filter kommt. Fehler beim Senden (Modem gerade abgenommen) duerfen den
-- Netzablauf nicht abbrechen.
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
      if not funkFilter.pruefe(msg) then return klartextGesperrt() end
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
  -- Pocket: Adresse immer per DHCP ueber den Zugangspunkt, TLS Pflicht
  ip.cfg.dhcp = true
  ip.funknetz = true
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
  -- Zu- oder Absage abwarten (traegt der Hoerer ein)
  Z.antwort = nil
  verwaltung("anmelden", id)
  local frist = os.startTimer(M.ANTWORT)
  while Z.ap == id and not (Z.antwort and Z.antwort.ap == id) do
    local e, a = os.pullEventRaw()       -- Hoerer laeuft vorher und traegt die Antwort ein
    if e == "timer" and a == frist then break end
  end
  if Z.ap ~= id then return end
  local r = Z.antwort
  if r and r.ap == id and r.typ == "abgelehnt" then
    local name = Z.apName
    Z.ap, Z.apName, Z.ip = nil, nil, nil
    melde("abgelehnt", "Abgelehnt von " .. name .. ": " .. grundText(r.grund))
    return
  end
  -- ohne Antwort trotzdem weiter: ohne Anmeldung bleibt DHCP erfolglos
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
  cfg = M.ladeCfg()
  local suchBis = os.clock() + M.SUCHZEIT
  local naechsteDa = 0
  local neuWaehlen = false

  -- Baken, Zu- und Absagen, Modemwechsel; laeuft parallel zur Steuerung,
  -- damit waehrend einer DHCP-Anfrage keine Bake verloren geht
  local function hoerer()
    while true do
      local e, a, b, _, d, f = os.pullEventRaw()
      if e == "modem_message" and a == Z.modem and b == M.KANAL and type(d) == "table"
        and d.ccfunk and istId(d.ap) then
        if d.typ == "bake" then
          local eintrag = Z.aps[d.ap] or {}
          eintrag.name = tostring(d.name or ("Zugangspunkt " .. d.ap))
          eintrag.zuletzt = os.clock()
          eintrag.abstand = type(f) == "number" and f or nil
          eintrag.schutz = d.schutz == true
          eintrag.n = type(d.n) == "string" and d.n or nil
          Z.aps[d.ap] = eintrag
        elseif (d.typ == "angenommen" or d.typ == "abgelehnt") and d.mac == MAC then
          Z.antwort = { ap = d.ap, typ = d.typ, grund = d.grund }
          if d.typ == "abgelehnt" then
            Z.gesperrt[d.ap] = { bis = os.clock() + M.SPERRE, grund = d.grund }
            neuWaehlen = true
          end
        end
      elseif (e == "peripheral" or e == "peripheral_detach")
        and (a == Z.modem or peripheral.hasType(a, "modem") or not Z.modem) then
        if oeffne(ip) then suchBis = os.clock() + M.SUCHZEIT end
        neuWaehlen = true
      elseif e == "mobil_cfg" then
        cfg = M.ladeCfg()
        Z.gesperrt = {}                    -- neuer Schluessel: gleich wieder versuchen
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
          local wahl = M.waehle(waehlbar(jetzt), Z.ap, jetzt, cfg.bevorzugt)
          if wahl == nil then
            local phase, text = ohneZugang(jetzt)
            if Z.ap ~= nil or Z.phase ~= phase then
              Z.ap, Z.apName = nil, nil
              melde(phase, text)
            end
          elseif wahl ~= Z.ap then
            anmelden(ip, wahl)
            naechsteDa = os.clock() + M.DA
          elseif Z.phase == "keine_adresse" and jetzt - (Z.versuch or 0) > 10 then
            Z.versuch = jetzt
            anmelden(ip, wahl)
          elseif jetzt >= naechsteDa then
            verwaltung("anmelden", Z.ap)   -- Lebenszeichen; eine Absage kommt beim Hoerer an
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
      local g = Z.gesperrt[id]
      t[#t + 1] = { id = id, name = a.name, abstand = a.abstand, aktuell = id == Z.ap,
                    schutz = a.schutz, gesperrt = g ~= nil and g.bis > jetzt }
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
