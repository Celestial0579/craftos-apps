-- Basis-Router 0 (AS 65000, Dienste): Transfer (Ender) + Haus-Netz 10.0.0.0/24 (Kabel)
local T = require("t")
periphemu.create("top", "modem", 1)      -- Ender
periphemu.create("bottom", "modem", 10)  -- Kabelnetz Basis 0
T.router({
  { modem = "top", ip = "100.64.0.2", maske = "255.255.255.252" },
  { modem = "bottom", ip = "10.0.0.1", maske = "255.255.255.0" },
}, 65000, { dns = "10.0.0.53" })
-- Grundschutz wie vom Netz-Assistenten, DNS + Web von aussen frei
T.datei("/etc/firewall.cfg", table.concat({
  "standard ein sperren",
  "standard weiter sperren",
  "erlauben ein von 10.0.0.0/24",
  "erlauben ein icmp",
  "erlauben ein udp port 179",
  "erlauben ein tcp port 179",
  "erlauben weiter von 10.0.0.0/24",
  "erlauben weiter icmp",
  "erlauben weiter udp nach 10.0.0.53 port 53",
  "erlauben weiter tcp nach 10.0.0.80 port 80",
}, "\n") .. "\n")
shell.run("/Apps/router.lua")
