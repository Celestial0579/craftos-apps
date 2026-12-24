-- TOFU-Szenario: Faelscher 10.0.0.11, alle Server sprechen TLS ohne CA:
--   443  eigener, selbst unterschriebener Schluessel fuer tofu.test
--   444  echtes Zertifikat von tofu.test (kopiert), aber ohne dessen
--        privaten Schluessel: kann den Handshake nicht unterschreiben
--   445  selbst unterschrieben fuer alt.test, abgelaufen
--   446  selbst unterschrieben fuer x.test, Namen danach auf kaputt.test
--        geaendert (Unterschrift passt nicht mehr)
local T = require("t")
periphemu.create("top", "modem")
periphemu.create("left", "drive")
peripheral.call("left", "insertDisk", 1)
T.netz("10.0.0.11")
local tls = require("tls")
local ed = require("ccryptolib.ed25519")
T.warteBis(function() return fs.exists("/disk/tofu_zert") end, 60)

local sk1, z1 = tls.selbstAusstellen({ "tofu.test" }, 30)
T.datei("/etc/k443", { sk = tls.hex(sk1), zert = z1 })
local echt = textutils.unserialize(tls.lies("/disk/tofu_zert"))
T.datei("/etc/k444", { sk = tls.hex(tls.zufall(32)), zert = echt })
local sk3, z3 = tls.selbstAusstellen({ "alt.test" }, -1)
T.datei("/etc/k445", { sk = tls.hex(sk3), zert = z3 })
local sk4, z4 = tls.selbstAusstellen({ "x.test" }, 30)
z4.namen = { "kaputt.test" }
T.datei("/etc/k446", { sk = tls.hex(sk4), zert = z4 })
T.datei("/disk/falsch_fp", tls.fingerabdruck(z1.pub))
assert(ed)

local ip = require("ipstack")
ip.starte(function()
  local function echo(port)
    local l = assert(tls.lausche(ip, port, "/etc/k" .. port))
    ip.prozess(function()
      while true do
        local roh = l:annehmenRoh()
        if roh then ip.prozess(function()
          local t = tls.annehmen(roh, l.schluessel)
          if not t then return end
          while true do
            local zeile = t:zeile(30)
            if not zeile then break end
            t:senden("falsch:" .. zeile .. "\n")
          end
          t:schliessen()
        end, "echo") end
      end
    end, "tls" .. port)
  end
  echo(443); echo(444); echo(445); echo(446)
  T.datei("/disk/falsch_bereit", "ja")
  while true do os.pullEvent("ende") end
end)
