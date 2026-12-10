-- DNS-Server 10.0.0.53 mit festen Eintraegen: Die Domains selbst zeigen auf
-- einen Webserver (10.0.0.80, hier nicht vorhanden). Post fuer die Domains
-- erreicht ihren Mailserver also nur ueber den MX-Eintrag.
local T = require("t")
periphemu.create("top", "modem")
T.netz("10.0.0.53", "10.0.0.53")
T.datei("/etc/dns_fest", "alpha.test A 10.0.0.80\nbeta.test A 10.0.0.80\n")
shell.run("/Apps/dnsserver.lua")
