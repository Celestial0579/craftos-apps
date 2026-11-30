-- Core 2 (AS 64514): Peering-LAN + Transfernetz zu Basis 1 (beides Ender).
-- Faellt nach 75 s aus (Ausfall-Test: Basis 1 muss ueber Core 1 weiter).
local T = require("t")
periphemu.create("left", "modem", 1)
periphemu.create("right", "modem", 1)
T.router({
  { modem = "left", ip = "100.100.0.2", maske = "255.255.255.0" },
  { modem = "right", ip = "100.64.1.1", maske = "255.255.255.252" },
}, 64514, { dns = "10.0.0.53" })
parallel.waitForAny(function() shell.run("/Apps/router.lua") end, function() sleep(75) end)
periphemu.remove("left")
periphemu.remove("right")
os.shutdown()