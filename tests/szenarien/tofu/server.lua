-- TOFU-Szenario: Webserver tofu.test 10.0.0.10 OHNE CA, Schluessel per
-- "tls_ca selbst" (zur Laufzeit erzeugt, keine festen Schluessel im Repo).
-- Legt das oeffentliche Zertifikat und den Fingerabdruck auf Diskette 1.
local T = require("t")
periphemu.create("top", "modem")
periphemu.create("left", "drive")
peripheral.call("left", "insertDisk", 1)
T.netz("10.0.0.10")
local w = window.create(term.current(), 1, 1, 80, 10, false)
local alt = term.redirect(w)
shell.run("/Apps/tls_ca.lua", "selbst", "/etc/tls_server.key", "tofu.test")
term.redirect(alt)
local ausgabe = {}
for y = 1, 10 do
  local z = (w.getLine(y) or ""):gsub("%s+$", "")
  if z ~= "" then ausgabe[#ausgabe + 1] = z end
end
local tls = require("tls")
local d = textutils.unserialize(tls.lies("/etc/tls_server.key"))
T.datei("/disk/tofu_zert", d.zert)               -- nur der oeffentliche Teil
T.datei("/disk/tofu_fp", tls.fingerabdruck(d.zert.pub))
T.datei("/disk/tofu_ausgabe", table.concat(ausgabe, " | "))
fs.makeDir("/www")
T.datei("/www/index.ccml", "@titel TOFU\n# Hallo TOFU\nSeite-ueber-TOFU\n")
T.datei("/www/geheim.txt", "INHALT-NUR-VERSCHLUESSELT\n")
shell.run("/Apps/webserver.lua", "tofu.test")
