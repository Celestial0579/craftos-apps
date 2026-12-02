-- Zugangspunkt "Zentrale": Kabel ins Netz der Zentrale (10.0.0.0/24), Funk an der Luft
local T = require("t")
periphemu.create("bottom", "modem")       -- Kabel, Netz der Server
periphemu.create("top", "modem", 31)      -- Funk (Luft)
T.datei("/etc/zugangspunkt.cfg", { name = "Zentrale", kabel = "bottom", funk = "top" })
shell.run("/Apps/zugangspunkt.lua")
