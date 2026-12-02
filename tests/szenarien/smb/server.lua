-- SMB-Fileserver 10.0.0.11 mit kurzer Lock-Zeit (3 s), damit der Test
-- Ablauf und Verlaengerung der Locks in Sekunden statt Minuten sieht
local T = require("t")
periphemu.create("top", "modem")
T.netz("10.0.0.11")
T.datei("/etc/smb_server.cfg", { serviceSecret = "test-secret", lockTtl = 3 })
-- Rest einer abgebrochenen Uebertragung von "vorher": Der Server raeumt
-- ihn beim Start weg (hier nur: Start klappt trotzdem)
T.datei("/srv/smb/public/.~smb-h_7-rest.txt", "halb")
shell.run("/Apps/smb_server.lua")
