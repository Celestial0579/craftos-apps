-- Router zwischen Zentrale (10.0.0.0/24) und Aussenposten (10.1.0.0/24)
local T = require("t")
periphemu.create("left", "modem")         -- Netz der Server
periphemu.create("right", "modem", 2)     -- Netz Aussenposten
T.router({
  { modem = "left", ip = "10.0.0.1", maske = "255.255.255.0" },
  { modem = "right", ip = "10.1.0.1", maske = "255.255.255.0" },
}, nil, { dns = "10.0.0.53" })
shell.run("/Apps/router.lua")
