-- NAT-Szenario: DNS-Server draussen 100.65.0.53 (Kabelnetz 23, hinter dem Kern)
local T = require("t")
periphemu.create("top", "modem", 23)
T.datei("/etc/netz.cfg", {
  schnittstellen = { { modem = "top", ip = "100.65.0.53", maske = "255.255.255.0" } },
  gateway = "100.65.0.1", dns = "100.65.0.53", routen = {},
})
shell.run("/Apps/dnsserver.lua")
