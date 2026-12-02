-- tests/lib/testca.lua - feste Test-CA fuer Szenarien mit mehreren TLS-Servern
--
-- NUR FUER TESTS. Der CA-Schluessel wird aus einem festen Text abgeleitet,
-- damit alle Computer eines Szenarios ohne Austausch derselben CA vertrauen.
-- Echte CAs legt "tls_ca init" mit Zufall an, ihr Schluessel verlaesst nie
-- den CA-Computer.
--
--   local ca = require("testca")
--   ca.server("dc.ad.local", "10.0.0.10")   -- /etc/tls_server.key + tls_ca.pub
--   ca.vertrauen()                          -- nur /etc/tls_ca.pub
--   ca.fremd()                              -- Schluessel einer anderen CA (hex)

local tls = require("tls")
local ed25519 = require("ccryptolib.ed25519")
local blake3 = require("ccryptolib.blake3")

local C = {}

local SK = blake3.digest("nur-fuer-tests: ccnet-test-ca", 32)
local PK = ed25519.publicKey(SK)

local function schreibe(pfad, text)
  local dir = fs.getDir(pfad)
  if dir ~= "" and not fs.exists(dir) then fs.makeDir(dir) end
  local f = fs.open(pfad, "w")
  f.write(text)
  f.close()
end

function C.pub() return tls.hex(PK) end

-- Diesem Computer die Test-CA bekannt machen (wie tls_ca.pub kopieren)
function C.vertrauen()
  schreibe(tls.CA_PUB, C.pub() .. "\n")
end

-- Oeffentlicher Schluessel einer anderen CA (fuer "falsche CA")
function C.fremd()
  return tls.hex(ed25519.publicKey(blake3.digest("nur-fuer-tests: fremde-ca", 32)))
end

-- Server-Schluessel mit Zertifikat (wie tls_ca ausstellen), dazu tls_ca.pub:
-- der Server spricht dann nur noch TLS und ruft andere Server ueber TLS an
function C.server(...)
  local namen = {}
  for _, n in ipairs({ ... }) do namen[#namen + 1] = n:lower() end
  local sk = tls.zufall(32)
  local z = tls.zertAusstellen(SK, PK, namen, tls.hex(ed25519.publicKey(sk)), 365)
  schreibe(tls.SERVER_KEY, textutils.serialize({ sk = tls.hex(sk), zert = z }))
  C.vertrauen()
end

return C
