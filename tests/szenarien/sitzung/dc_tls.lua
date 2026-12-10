-- Domain Controller 10.0.0.10 mit TLS. CA und Server-Schluessel entstehen
-- zur Laufzeit (keine festen Schluessel im Repo); die CA-Datei kommt per
-- Diskette 1 zum Client. Token gilt 8 s, eine Sitzung hoechstens 20 s
-- (der Client prueft jede Sekunde, ob die Erneuerung faellig ist: das
-- Fenster ab 80 % der Laufzeit muss laenger als 1 s sein).
periphemu.create("left", "drive")
peripheral.call("left", "insertDisk", 1)
shell.run("/Apps/tls_ca.lua", "init")
shell.run("/Apps/tls_ca.lua", "ausstellen", "/etc/tls_server.key", "dc.ad.local", "10.0.0.10")
fs.copy("/etc/tls_ca.pub", "/disk/tls_ca.pub")
require("testdc").starte(8, { cfg = { maxSitzungStunden = 20 / 3600, erneuerungOhneTls = false } })
