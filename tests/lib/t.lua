-- tests/lib/t.lua - kleine Test-Hilfen fuer die CraftOS-PC-Szenarien
--
-- Ergebnis landet in /result.txt (eine Zeile je Pruefung, am Ende "DONE").
-- Der Runner (tests/run.py) liest die Datei von aussen.
-- Einbinden (der Runner setzt package.path vorher):
--   local T = require("t")

local T = {}
local out
local fehler = 0

local function schreibe(zeile)
  if not out then out = fs.open("/result.txt", "w") end
  out.writeLine(zeile)
  out.flush()
end

function T.log(text) schreibe("#    " .. tostring(text)) end

function T.check(name, bedingung, info)
  if not bedingung then fehler = fehler + 1 end
  -- Zusatzinfo auf eine Zeile bringen (der Runner wertet zeilenweise aus)
  local zusatz = ""
  if info ~= nil then zusatz = "  [" .. (tostring(info):gsub("\r?\n", " | ")) .. "]" end
  schreibe((bedingung and "OK   " or "FAIL ") .. name .. zusatz)
  return bedingung
end

function T.fertig()
  schreibe(fehler == 0 and "DONE" or ("DONE " .. fehler .. " Fehler"))
  if out then out.close(); out = nil end
end

-- Laeuft fn in einem geschuetzten Rahmen; ein Lua-Fehler zaehlt als FAIL
function T.lauf(fn)
  local ok, err = pcall(fn)
  if not ok then T.check("Testskript ohne Lua-Fehler", false, err) end
  T.fertig()
end

-- Statische Netzwerk-Konfiguration fuer diesen Computer schreiben.
-- Gateway wie im Netzplan: Router .1 im eigenen /24 (gibt es im Szenario
-- keinen Router, bleibt es wirkungslos).
function T.netz(ip, dns, gateway)
  if not fs.exists("/etc") then fs.makeDir("/etc") end
  local f = fs.open("/etc/netz.cfg", "w")
  f.write(textutils.serialize({
    schnittstellen = { { modem = "auto", ip = ip, maske = "255.255.255.0" } },
    gateway = gateway or (ip:match("^(%d+%.%d+%.%d+)%.") .. ".1"),
    dns = dns or "10.0.0.53",
    routen = {},
  }))
  f.close()
end

-- Router-Konfiguration: schnittstellen = { { modem, ip, maske }, ... }
function T.router(schnittstellen, as, extra)
  local cfg = { schnittstellen = schnittstellen, routen = {}, weiterleiten = true,
                bgp = as and { as = as, auto = true } or nil }
  for k, v in pairs(extra or {}) do cfg[k] = v end
  T.datei("/etc/netz.cfg", cfg)
end

function T.datei(pfad, tabelle)
  local dir = fs.getDir(pfad)
  if dir ~= "" and not fs.exists(dir) then fs.makeDir(dir) end
  local f = fs.open(pfad, "w")
  f.write(type(tabelle) == "string" and tabelle or textutils.serialize(tabelle))
  f.close()
end

-- Wartet, bis bedingung() wahr ist (prueft alle 0,2 s). Die Frist zaehlt
-- nach Uhr, nicht per Timer-Ereignis: bedingung() darf selbst Ereignisse
-- abholen (z. B. DNS-Anfragen), ohne dass das Warten haengen bleibt.
function T.warteBis(bedingung, sekunden)
  local ende = os.clock() + (sekunden or 10)
  while true do
    local r = bedingung()
    if r then return r end
    if os.clock() >= ende then return false end
    sleep(0.2)
  end
end

-- Ausgabe einer Funktion mitschneiden (unsichtbares Fenster).
-- Rueckgabe: { pcall-Ergebnisse }, Text (Zeilen mit " | " verbunden)
function T.mitAusgabe(fn, breite, hoehe)
  local w = window.create(term.current(), 1, 1, breite or 80, hoehe or 60, false)
  local alt = term.redirect(w)
  local erg = table.pack(pcall(fn))
  term.redirect(alt)
  return erg, T.fensterText(w, " | ")
end

-- Sichtbarer Text eines Fensters (leere Zeilen weggelassen)
function T.fensterText(w, trenner)
  local _, h = w.getSize()
  local zeilen = {}
  for y = 1, h do
    local z = (w.getLine(y) or ""):gsub("%s+$", "")
    if z ~= "" then zeilen[#zeilen + 1] = z end
  end
  return table.concat(zeilen, trenner or "\n")
end

-- Netzausfall simulieren: ausgehende Pakete an die genannten Adressen
-- werden still verworfen (wie ein Rechner, der nicht mehr antwortet).
-- ip = gemeinsamer IP-Stack. Rueckgabe: Funktion, die die Sperre aufhebt.
function T.netzSperre(ip, ...)
  local gesperrt = {}
  for _, a in ipairs({ ... }) do gesperrt[ip.ipZahl(a)] = true end
  local original = ip.sendeIp
  ip.sendeIp = function(ziel, proto, daten, opt)
    local z = ip.ipZahl(ziel)
    if z and gesperrt[z] then return true end
    return original(ziel, proto, daten, opt)
  end
  return function() ip.sendeIp = original end
end

-- Tastatur simulieren: Text tippen und Enter druecken
function T.tippe(text)
  for c in tostring(text):gmatch(".") do os.queueEvent("char", c) end
  os.queueEvent("key", keys.enter, false)
end

return T
