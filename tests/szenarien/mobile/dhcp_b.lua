-- DHCP-Server des Aussenpostens 10.1.0.3
local T = require("t")
periphemu.create("top", "modem", 2)
T.netz("10.1.0.3")
shell.run("/Apps/dhcpserver.lua", "10.1.0.100", "10.1.0.149", "10.1.0.1", "10.0.0.53")
