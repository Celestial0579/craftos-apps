-- DHCP-Server der Zentrale 10.0.0.3
local T = require("t")
periphemu.create("top", "modem")
T.netz("10.0.0.3")
shell.run("/Apps/dhcpserver.lua", "10.0.0.100", "10.0.0.149", "10.0.0.1", "10.0.0.53")
