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
  schreibe((bedingung and "OK   " or "FAIL ") .. name .. (info ~= nil and ("  [" .. tostring(info) .. "]") or ""))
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

-- Wartet (mit Ereignis-Durchlauf), bis bedingung() wahr ist
function T.warteBis(bedingung, sekunden)
  local t = os.startTimer(sekunden or 10)
  while not bedingung() do
    local e, a = os.pullEvent()
    if e == "timer" and a == t then return bedingung() end
  end
  return true
end

return T
