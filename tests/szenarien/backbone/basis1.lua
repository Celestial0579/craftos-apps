-- Basis-Router 1 (AS 65001): Transfer (Ender) + Haus-Netz 10.1.0.0/24 (Kabel)
local T = require("t")
periphemu.create("top", "modem", 1)
periphemu.create("left", "modem", 1)     -- Zweitanbindung an Core 1 (Multihoming)
periphemu.create("bottom", "modem", 11)
T.router({
  { modem = "top", ip = "100.64.1.2", maske = "255.255.255.252" },
  { modem = "left", ip = "100.65.1.2", maske = "255.255.255.252" },
  { modem = "bottom", ip = "10.1.0.1", maske = "255.255.255.0" },
}, 65001, { dns = "10.0.0.53" })
T.datei("/etc/firewall.cfg", table.concat({
  "standard ein sperren",
  "standard weiter sperren",
  "erlauben ein von 10.1.0.0/24",
  "erlauben ein icmp",
  "erlauben ein udp port 179",
  "erlauben ein tcp port 179",
  "erlauben weiter von 10.1.0.0/24",
  "erlauben weiter icmp",
}, "\n") .. "\n")
shell.run("/Apps/router.lua")
