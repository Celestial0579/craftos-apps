-- Zugangspunkt "Halle": zweiter Zugangspunkt am Kabel der Zentrale, mit Schluessel
local T = require("t")
periphemu.create("bottom", "modem")       -- Kabel, Netz der Server
periphemu.create("top", "modem", 34)      -- Funk (Luft)
T.datei("/etc/zugangspunkt.cfg", { name = "Halle", kabel = "bottom", funk = "top",
  schluessel = "hallenschluessel" })
shell.run("/Apps/zugangspunkt.lua")
