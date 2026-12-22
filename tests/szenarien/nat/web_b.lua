-- Webserver b.mc in Basis B (10.0.0.80), traegt sich beim DNS draussen ein
local T = require("t")
periphemu.create("top", "modem", 22)
T.datei("/etc/netz.cfg", {
  schnittstellen = { { modem = "top", ip = "10.0.0.80", maske = "255.255.255.0" } },
  gateway = "10.0.0.1", dns = "100.65.0.53", routen = {},
})
shell.run("/Apps/webserver.lua", "b.mc")
