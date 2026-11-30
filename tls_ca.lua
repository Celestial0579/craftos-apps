-- tls_ca.lua - Root-CA fuer tls.lua verwalten
--
--   tls_ca init                         - neue CA anlegen (nur EINMAL, auf einem
--                                         geschuetzten Computer ohne Netzdienste)
--   tls_ca ausstellen <datei> <name..>  - Server-Schluessel + Zertifikat erzeugen,
--                                         z. B. tls_ca ausstellen /disk/dc.key dc.ad.local
--   tls_ca zeigen                       - oeffentlichen CA-Schluessel anzeigen
--
-- Verteilen:
--   /etc/tls_ca.pub (oeffentlich) auf ALLE Computer kopieren (Diskette).
--   Die erzeugte Server-Datei als /etc/tls_server.key auf den jeweiligen Server.
--   /etc/tls_ca.key bleibt auf dem CA-Computer - wer ihn hat, kann jeden
--   Server faelschen.

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local tls = require("tls")
local ed25519 = require("ccryptolib.ed25519")

local CA_KEY = "/etc/tls_ca.key"
local args = { ... }

local function schreibe(pfad, text)
  local dir = fs.getDir(pfad)
  if dir ~= "" and not fs.exists(dir) then fs.makeDir(dir) end
  local f = fs.open(pfad, "w"); f.write(text); f.close()
end

local function ladeCa()
  local t = tls.lies(CA_KEY)
  local d = t and textutils.unserialize(t)
  local sk = d and tls.unhex(d.sk or "")
  if not sk then return nil end
  return sk, ed25519.publicKey(sk)
end

local cmd = args[1]
if cmd == "init" then
  if fs.exists(CA_KEY) then
    printError("CA existiert schon (" .. CA_KEY .. "). Zum Ersetzen erst loeschen.")
    return
  end
  local sk = tls.zufall(32)
  local pk = ed25519.publicKey(sk)
  schreibe(CA_KEY, textutils.serialize({ sk = tls.hex(sk) }))
  schreibe(tls.CA_PUB, tls.hex(pk) .. "\n")
  print("CA angelegt. Oeffentlicher Schluessel (" .. tls.CA_PUB .. "):")
  print(tls.hex(pk))
  print("Diese Datei auf alle Computer kopieren. " .. CA_KEY .. " NIE weitergeben.")
elseif cmd == "ausstellen" and args[2] and args[3] then
  local caSk, caPk = ladeCa()
  if not caSk then printError("Keine CA. Erst: tls_ca init"); return end
  local namen = {}
  for i = 3, #args do namen[#namen + 1] = args[i]:lower() end
  local sk = tls.zufall(32)
  local z = tls.zertAusstellen(caSk, caPk, namen, tls.hex(ed25519.publicKey(sk)), 365)
  schreibe(args[2], textutils.serialize({ sk = tls.hex(sk), zert = z }))
  print("Zertifikat fuer " .. table.concat(namen, ", ") .. " (1 Jahr) in " .. args[2])
  print("Auf dem Server als " .. tls.SERVER_KEY .. " ablegen.")
elseif cmd == "zeigen" then
  local _, pk = ladeCa()
  print(pk and tls.hex(pk) or (tls.lies(tls.CA_PUB) or "Keine CA."))
else
  print("tls_ca init | ausstellen <datei> <name..> | zeigen")
end
