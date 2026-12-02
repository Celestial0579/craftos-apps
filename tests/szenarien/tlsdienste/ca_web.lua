-- CA + Webserver web.mc 10.0.0.20 mit TLS. Erzeugt alle Schluessel zur
-- Laufzeit (keine festen Schluessel im Repo) und legt fuer die anderen
-- Rechner auf Diskette 1: CA-Schluessel, Zertifikat des Mailservers post.mc.
-- Auf Signal (/disk/signal_sperren) sperrt die CA das Zertifikat von web.mc.
local T = require("t")
periphemu.create("top", "modem")
periphemu.create("left", "drive")
peripheral.call("left", "insertDisk", 1)
T.netz("10.0.0.20")

shell.run("/Apps/tls_ca.lua", "init")
shell.run("/Apps/tls_ca.lua", "ausstellen", "/etc/tls_server.key", "web.mc", "10.0.0.20")
shell.run("/Apps/tls_ca.lua", "ausstellen", "/disk/post.key", "mail.post.mc", "post.mc")
fs.copy("/etc/tls_ca.pub", "/disk/tls_ca.pub")

-- Eigene Seiten (dann legt der Webserver keine Beispielseiten an)
T.datei("/www/index.ccml", "@titel web.mc\n# web.mc\nStartseite fuer den TLS-Test.")
-- 100 Zeilen zu 80 Zeichen (mit Zeilenende) = 8000 Zeichen fuer die Durchsatzmessung
local zeilen = {}
for i = 1, 100 do zeilen[i] = string.format("Zeile %03d ", i) .. string.rep("x", 69) .. "\n" end
T.datei("/www/gross.txt", table.concat(zeilen))
-- Server-Skript: zeigt, ob die Anfrage verschluesselt kam, und gibt das Feld zurueck
T.datei("/www/echo.lua", 'return { typ = "text", inhalt = "tls=" .. tostring(anfrage.verschluesselt)'
  .. ' .. " geheim=" .. tostring(anfrage.felder.geheim) }\n')
T.datei("/disk/ca_bereit", "ok")

local function kontrolle()
  while not fs.exists("/disk/signal_sperren") do sleep(0.5) end
  shell.run("/Apps/tls_ca.lua", "sperren", "web.mc", "Testsperre")
  -- Der Webserver auf diesem Rechner soll die neue Liste nicht selbst
  -- verteilen: so muss der Client sie ueber post.mc bekommen.
  fs.delete("/etc/tls_sperrliste")
  -- die Hauptkopie der CA bleibt (Nummerierung geht beim naechsten Sperren weiter)
  T.datei("/disk/signal_gesperrt", fs.exists("/etc/tls_ca.sperrliste") and "hauptkopie" or "ohne")
  while true do sleep(60) end
end

parallel.waitForAny(function() shell.run("/Apps/webserver.lua", "web.mc") end, kontrolle)
