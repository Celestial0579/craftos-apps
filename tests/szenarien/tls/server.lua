-- TLS-Testserver 10.0.0.10: erzeugt zur Laufzeit CA + Zertifikat (keine
-- festen Schluessel im Repo), legt die CA-Datei auf Diskette 1 fuer den Client.
local T = require("t")
periphemu.create("top", "modem")
periphemu.create("left", "drive")
peripheral.call("left", "insertDisk", 1)
T.netz("10.0.0.10")
shell.run("/Apps/tls_ca.lua", "init")
shell.run("/Apps/tls_ca.lua", "ausstellen", "/etc/tls_server.key", "srv.test", "10.0.0.10")
-- zweite, fremde CA fuer den Faelschungstest
local ed = require("ccryptolib.ed25519")
local tls = require("tls")
local fsk = tls.zufall(32)
local fpk = ed.publicKey(fsk)
local z = tls.zertAusstellen(fsk, fpk, { "srv.test" }, tls.hex(ed.publicKey(fsk)), 1)
local f = fs.open("/disk/falsch.key", "w"); f.write(textutils.serialize({ sk = tls.hex(fsk), zert = z })); f.close()

-- Sperrlisten mit 500 und 501 Eintraegen, von der echten CA unterschrieben
-- (501 = eins ueber der Grenze, mit hoeherer Nummer: abgelehnt nur wegen der Groesse)
local caSk = tls.unhex(textutils.unserialize(tls.lies("/etc/tls_ca.key")).sk)
local caPk = tls.unhex(tls.lies("/etc/tls_ca.pub"):match("%x+"))
local function sperrliste(anzahl, nr, datei)
  local g = {}
  for i = 1, anzahl do
    g[i] = { pub = string.rep("0", 60) .. string.format("%04x", i), zeit = 1, bis = 0, grund = "T" }
  end
  local l = tls.sperrlisteSignieren(caSk, caPk, { nr = nr, zeit = os.epoch("utc"), gesperrt = g })
  -- kompakt: beide Listen zusammen bleiben unter dem Platz einer Diskette
  local d = fs.open(datei, "w"); d.write(textutils.serialize(l, { compact = true })); d.close()
end
sperrliste(500, 1, "/disk/crl500")
sperrliste(501, 2, "/disk/crl501")

-- zuletzt: die CA-Datei ist das Startsignal fuer den Client
fs.copy("/etc/tls_ca.pub", "/disk/tls_ca.pub")

local ip = require("ipstack")
local proto = require("ent_proto")
ip.starte(function()
  -- Echo-Server: echter Schluessel auf 443, falscher auf 444, Klartext auf 80
  local function echo(lauscher)
    while true do
      local s = lauscher:annehmen()
      if s then ip.prozess(function()
        local t = proto.serverSocket(lauscher, s)
        if not t then return end
        while true do
          local zeile = t:zeile(30)
          if not zeile then break end
          t:senden("echo:" .. zeile .. "\n")
        end
        t:schliessen()
      end, "echo") end
    end
  end
  ip.prozess(function() echo(proto.lausche(ip, 443)) end, "tls443")
  ip.prozess(function()
    local l = tls.lausche(ip, 444, "/disk/falsch.key")
    echo({ annehmen = function(_, s) return l:annehmenRoh(s) end, tls = l.schluessel })
  end, "tls444")
  echo(ip.tcpLausche(80))
end)
