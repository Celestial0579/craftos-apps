-- DHCP-Server 10.0.0.2: vergibt 10.0.0.150-159, Gateway 10.0.0.1, DNS 10.0.0.53
local T = require("t")
periphemu.create("top", "modem")
T.netz("10.0.0.2")
shell.run("/Apps/dhcpserver.lua", "10.0.0.150", "10.0.0.159", "10.0.0.1", "10.0.0.53")
