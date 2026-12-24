-- NAT-Router Basis A (AS 65001): aussen 100.64.0.2 (Netz 20), innen 10.0.0.1 (Netz 21)
-- Grundschutz wie vom Netz-Assistenten (weiter standardmaessig gesperrt),
-- Portweiterleitung 80 zum Webserver a.mc.
local T = require("t")
periphemu.create("top", "modem", 20)
periphemu.create("bottom", "modem", 21)
T.router({
  { modem = "top", ip = "100.64.0.2", maske = "255.255.255.0" },
  { modem = "bottom", ip = "10.0.0.1", maske = "255.255.255.0" },
}, 65001, { gateway = "100.64.0.1", dns = "100.65.0.53", nat = { aussen = "top" } })
T.datei("/etc/firewall.cfg", table.concat({
  "standard ein sperren",
  "standard weiter sperren",
  "erlauben ein von 10.0.0.0/24",
  "erlauben ein icmp",
  "erlauben ein udp port 179",
  "erlauben ein tcp port 179",
  "erlauben weiter von 10.0.0.0/24",
  "erlauben weiter icmp",
  "# Portweiterleitungen (NAT)",
  "weiterleiten tcp 80 nach 10.0.0.80",
}, "\n") .. "\n")
shell.run("/Apps/router.lua")
