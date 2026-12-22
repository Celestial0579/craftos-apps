-- NAT-Router Basis B (AS 65002): aussen 100.64.0.3 (Netz 20), innen 10.0.0.1 (Netz 22)
-- Gleicher innerer Adressbereich wie Basis A. Ohne Grundschutz (weiter frei),
-- damit nur NAT das innere Netz verbirgt. Der Kern ist ausdruecklich gesperrt.
local T = require("t")
periphemu.create("top", "modem", 20)
periphemu.create("bottom", "modem", 22)
T.router({
  { modem = "top", ip = "100.64.0.3", maske = "255.255.255.0" },
  { modem = "bottom", ip = "10.0.0.1", maske = "255.255.255.0" },
}, 65002, { gateway = "100.64.0.1", dns = "100.65.0.53", nat = { aussen = "100.64.0.3" } })
T.datei("/etc/firewall.cfg", table.concat({
  "sperren weiter tcp von 100.64.0.1 nach 10.0.0.80",
  "weiterleiten tcp 80 nach 10.0.0.80",
  "weiterleiten tcp 8080 nach 10.0.0.80 port 80",
  "weiterleiten udp 70000 nach 10.0.0.80          # ungueltig: Port",
  "weiterleiten tcp 80 nach 10.0.0.81             # ungueltig: doppelt",
}, "\n") .. "\n")
shell.run("/Apps/router.lua")
