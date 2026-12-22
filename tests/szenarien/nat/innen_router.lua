-- NAT-Szenario: innerer Router in Basis A (AS 65011) mit eigenem Netz
-- 10.9.0.0/24 (Kabelnetz 24). Router A lernt das Netz per BGP von innen und
-- darf es nicht nach draussen melden.
local T = require("t")
periphemu.create("top", "modem", 21)
periphemu.create("bottom", "modem", 24)
T.router({
  { modem = "top", ip = "10.0.0.2", maske = "255.255.255.0" },
  { modem = "bottom", ip = "10.9.0.1", maske = "255.255.255.0" },
}, 65011, { gateway = "10.0.0.1", dns = "100.65.0.53" })
shell.run("/Apps/router.lua")
