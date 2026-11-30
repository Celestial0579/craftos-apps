-- Core 1 (AS 64513): Peering-LAN, Transfer zu Basis 0, Zweitanbindung Basis 1
local T = require("t")
periphemu.create("left", "modem", 1)    -- Ender-Netz (alle Ender-Modems hoeren sich)
periphemu.create("right", "modem", 1)
periphemu.create("back", "modem", 1)
T.router({
  { modem = "left", ip = "100.100.0.1", maske = "255.255.255.0" },
  { modem = "right", ip = "100.64.0.1", maske = "255.255.255.252" },
  { modem = "back", ip = "100.65.1.1", maske = "255.255.255.252" },
}, 64513, { dns = "10.0.0.53" })
shell.run("/Apps/router.lua")