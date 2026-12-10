-- Mailserver post.mc 10.0.0.25 mit TLS (Zertifikat von der CA auf Diskette).
-- Spielt ausserdem den Admin, der die neue Sperrliste auf den Server kopiert.
local T = require("t")
periphemu.create("top", "modem")
periphemu.create("left", "drive")
peripheral.call("left", "insertDisk", 1)
T.netz("10.0.0.25")

while not fs.exists("/disk/ca_bereit") do sleep(0.5) end
fs.copy("/disk/post.key", "/etc/tls_server.key")
fs.copy("/disk/tls_ca.pub", "/etc/tls_ca.pub")

local function kontrolle()
  while not fs.exists("/disk/signal_gesperrt") do sleep(0.5) end
  if fs.exists("/disk/tls_sperrliste") then
    fs.copy("/disk/tls_sperrliste", "/etc/tls_sperrliste")
    T.datei("/disk/signal_verteilt", "ok")
  end
  while true do sleep(60) end
end

parallel.waitForAny(function() shell.run("/Apps/mailserver.lua", "post.mc") end, kontrolle)
