-- Basis 0: Webserver 10.0.0.80 (web.mc)
local T = require("t")
periphemu.create("top", "modem", 10)
T.datei("/etc/netz.cfg", {
  schnittstellen = { { modem = "top", ip = "10.0.0.80", maske = "255.255.255.0" } },
  gateway = "10.0.0.1", dns = "10.0.0.53", routen = {},
})
shell.run("/Apps/webserver.lua", "web.mc")
