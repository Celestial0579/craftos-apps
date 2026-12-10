-- Zugangspunkt "Aussenposten": Kabel ins Netz des Aussenpostens (10.1.0.0/24)
local T = require("t")
periphemu.create("bottom", "modem", 2)    -- Kabel, Netz Aussenposten
periphemu.create("top", "modem", 32)      -- Funk (Luft)
T.datei("/etc/zugangspunkt.cfg", { name = "Aussenposten", kabel = "bottom", funk = "top" })
shell.run("/Apps/zugangspunkt.lua")
