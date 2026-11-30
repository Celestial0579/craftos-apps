-- DNS-Server 10.0.0.53
local T = require("t")
periphemu.create("top", "modem")
T.netz("10.0.0.53", "10.0.0.53")
shell.run("/Apps/dnsserver.lua")
