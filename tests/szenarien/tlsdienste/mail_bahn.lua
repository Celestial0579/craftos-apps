-- bahn.mc 10.0.0.26: Mailserver und Webserver OHNE eigenes Zertifikat, der
-- Rechner vertraut aber der CA. Nimmt also nur Klartext an, stellt an post.mc
-- aber per SMTPS zu. Beide Programme teilen sich den Netzstack (wie im Desktop).
local T = require("t")
periphemu.create("top", "modem")
periphemu.create("left", "drive")
peripheral.call("left", "insertDisk", 1)
T.netz("10.0.0.26")

while not fs.exists("/disk/ca_bereit") do sleep(0.5) end
fs.copy("/disk/tls_ca.pub", "/etc/tls_ca.pub")

local ip = require("ipstack")
ip.dienst()
parallel.waitForAny(ip.netzSchleife,
  function() shell.run("/Apps/mailserver.lua", "bahn.mc") end,
  function() shell.run("/Apps/webserver.lua", "bahn.mc") end)
